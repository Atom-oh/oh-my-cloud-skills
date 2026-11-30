import { expect, test, describe } from 'claude-code/testing'
import type { RawChange } from '../hooks/lib/model.ts'
import { parseChangeSet } from '../hooks/lib/adapters/cloudformation.ts'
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
