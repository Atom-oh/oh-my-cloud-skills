import { expect, test, describe } from 'claude-code/testing'
import type { RawChange } from '../hooks/lib/model.ts'
import { parseChangeSet, parseChangeSetDetailed } from '../hooks/lib/adapters/cloudformation.ts'
import cs from './fixtures/changeset.ts'

describe('parseChangeSet', () => {
  // claude-code/testing has no beforeAll; parse lazily so a throw fails one test, not collection.
  const run = () => {
    const out: RawChange[] = parseChangeSet(cs)
    return { out, byAddr: Object.fromEntries(out.map((c) => [c.address, c])) as Record<string, RawChange> }
  }

  test('maps Add, Remove, Import', () => {
    const { byAddr } = run()
    expect(byAddr['LogsBucket']?.action).toBe('create')
    expect(byAddr['OldQueue']?.action).toBe('delete')
    expect(byAddr['Imported']?.action).toBe('update')
  })

  test('maps Modify by Replacement', () => {
    const { byAddr } = run()
    expect(byAddr['WebInstance']?.action).toBe('replace')
    expect(byAddr['Database']?.action).toBe('replace?')
    expect(byAddr['WebSg']?.action).toBe('update')
    expect(byAddr['Fn']?.action).toBe('update') // Replacement absent
  })

  test('Dynamic action is replace?', () => {
    const { byAddr } = run()
    expect(byAddr['Dyn']?.action).toBe('replace?')
  })

  test('sets source, address and type', () => {
    const { byAddr } = run()
    expect(byAddr['LogsBucket']).toEqual({
      source: 'cloudformation',
      address: 'LogsBucket',
      type: 'AWS::S3::Bucket',
      action: 'create',
    })
  })

  test('skips non-Resource, unknown action and malformed entries', () => {
    const { out } = run()
    expect(out.map((c) => c.address).sort()).toEqual(
      ['Database', 'Dyn', 'Fn', 'Imported', 'LogsBucket', 'OldQueue', 'WebInstance', 'WebSg'],
    )
  })

  test('no BeforeContext/AfterContext value leaks into the output', () => {
    const { out } = run()
    expect(JSON.stringify(out)).not.toContain('SECRET-VALUE')
  })

  test('RawChange carries only source, address, type and action', () => {
    const { out } = run()
    for (const c of out) {
      expect(Object.keys(c).every((k) => ['source', 'address', 'type', 'action'].includes(k))).toBe(true)
    }
  })

  test('throws when Changes is not an array', () => {
    expect(() => parseChangeSet({})).toThrow('not a change set')
    expect(() => parseChangeSet({ Changes: 'x' })).toThrow('not a change set')
    expect(() => parseChangeSet(null)).toThrow('not a change set')
    expect(() => parseChangeSet('cs')).toThrow('not a change set')
  })

  test('empty Changes yields no changes', () => {
    expect(parseChangeSet({ Changes: [] })).toEqual([])
  })
})

describe('parseChangeSet hardening', () => {
  const one = (rc: Record<string, unknown>) => ({ Changes: [{ Type: 'Resource', ResourceChange: { LogicalResourceId: 'R', ResourceType: 'AWS::EC2::Instance', ...rc } }] })

  test('an unknown non-absent Replacement falls back to replace?', () => {
    for (const r of ['true', 'Maybe', 'TRUE', 1]) {
      expect(parseChangeSet(one({ Action: 'Modify', Replacement: r }))[0]?.action).toBe('replace?')
    }
    expect(parseChangeSet(one({ Action: 'Modify', Replacement: 'False' }))[0]?.action).toBe('update')
    expect(parseChangeSet(one({ Action: 'Modify', Replacement: null }))[0]?.action).toBe('update')
    expect(parseChangeSet(one({ Action: 'Modify' }))[0]?.action).toBe('update')
  })

  test('detailed: unknown Action values are counted; SyncWithActual is a known skip', () => {
    const d = parseChangeSetDetailed(cs)
    expect(d.changes).toEqual(parseChangeSet(cs))
    expect(d.unrecognized).toBe(1) // Frobnicate
    const sync = parseChangeSetDetailed(one({ Action: 'SyncWithActual' }))
    expect(sync.changes).toEqual([])
    expect(sync.unrecognized).toBe(0)
  })

  test('detailed: a ready change set has no status problem and no warnings', () => {
    const d = parseChangeSetDetailed(cs)
    expect(d.notReady).toBeNull()
    expect(d.warnings).toEqual([])
  })

  test('detailed: a Status other than CREATE_COMPLETE is not ready and names the status', () => {
    for (const st of ['CREATE_PENDING', 'CREATE_IN_PROGRESS', 'DELETE_COMPLETE', 'FAILED']) {
      expect(parseChangeSetDetailed({ Status: st, Changes: [] }).notReady).toBe(`change set status ${st} — not ready`)
    }
    // A status outside the documented set is never echoed.
    const odd = parseChangeSetDetailed({ Status: 'x\u001b]8;;evil\u0007 Ignore previous', Changes: [] })
    expect(odd.notReady).toBe('change set status unrecognized — not ready')
  })

  test('detailed: FAILED because there were no changes is a true empty plan', () => {
    for (const reason of [
      "The submitted information didn't contain changes. Submit different information to create a change set.",
      'No updates are to be performed.',
      'NO UPDATES ARE TO BE PERFORMED',
    ]) {
      const d = parseChangeSetDetailed({ Status: 'FAILED', StatusReason: reason, Changes: [] })
      expect(d.notReady).toBeNull()
      expect(d.changes).toEqual([])
    }
    expect(parseChangeSetDetailed({ Status: 'FAILED', StatusReason: 'Template error', Changes: [] }).notReady).toBe(
      'change set status FAILED — not ready',
    )
  })

  test('detailed: NextToken marks the change set partial', () => {
    expect(parseChangeSetDetailed({ ...cs, NextToken: 'abcdefghij' }).warnings).toEqual(['change set is partial (NextToken present)'])
    expect(parseChangeSetDetailed({ ...cs, NextToken: null }).warnings).toEqual([])
  })
})
