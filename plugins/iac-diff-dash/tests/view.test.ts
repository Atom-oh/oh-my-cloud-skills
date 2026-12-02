import { expect, test, describe } from 'claude-code/testing'
import { buildPlan, summaryLine, type Action, type Change, type Plan, type Risk } from '../hooks/lib/model.ts'
import { buildPane } from '../hooks/lib/view.ts'
import aws from './fixtures/terraform-aws.ts'

// A fake element table: every element is a plain record, so the tree can be searched.
type El = { type: string; [k: string]: any }
const els = {
  Box: (p: any): El => ({ type: 'Box', ...p }),
  Text: (p: any): El => ({ type: 'Text', ...p }),
  Button: (p: any): El => ({ type: 'Button', ...p }),
}

function walk(el: any, out: El[] = []): El[] {
  if (el === null || typeof el !== 'object') return out
  out.push(el)
  for (const c of el.children ?? []) walk(c, out)
  return out
}
const texts = (el: any): string[] => walk(el).filter((e) => e.type === 'Text').map((e) => (e.children as unknown[]).join(''))
const buttons = (el: any): El[] => walk(el).filter((e) => e.type === 'Button')

const idle = { error: null, notice: null, fetchedAt: null, planFile: null }
const noop = () => {}
// With no file name and no load time, the info line is the source kind alone.
const INFO_IDLE = 'Terraform plan'

function change(i: number, risk: Risk, action: Action = 'delete'): Change {
  return { source: 'terraform', address: `res.r${i}`, type: 'aws_thing', action, risk, reasons: [`reason ${i}`] }
}
function mk(changes: Change[], warnings: string[] = []): Plan {
  const counts: Record<Action, number> = { create: 0, update: 0, delete: 0, replace: 0, 'replace?': 0 }
  for (const c of changes) counts[c.action]++
  return { source: 'terraform', changes, counts, warnings }
}
const hms = (t: number) => {
  const d = new Date(t)
  return [d.getHours(), d.getMinutes(), d.getSeconds()].map((n) => String(n).padStart(2, '0')).join(':')
}

describe('buildPane', () => {
  test('header is the summary line, rows are ordered with symbol, colour and first reason', () => {
    const plan = mk([change(0, 'high'), change(1, 'medium', 'update'), change(2, 'low', 'create')])
    const tree = buildPane(els, plan, idle, { onRefresh: noop, onReview: noop })
    const lines = texts(tree)
    expect(lines[0]).toBe(summaryLine(plan))
    expect(lines).toContain('delete aws_thing res.r0')
    expect(lines).toContain('update aws_thing res.r1')
    expect(lines).toContain('reason 0')
    expect(lines).toContain('reason 1')
    expect(lines.some((l) => l.includes('res.r2'))).toBe(false)
    const syms = walk(tree).filter((e) => e.type === 'Text' && (e.children[0] === '✗' || e.children[0] === '!'))
    expect(syms.map((s) => [s.children[0], s.color])).toEqual([['✗', 'red'], ['!', 'yellow']])
    expect(lines.indexOf('delete aws_thing res.r0')).toBeLessThan(lines.indexOf('update aws_thing res.r1'))
  })

  test('caps rows at 8 and reports the exact remaining high+medium count', () => {
    const plan = mk([
      ...Array.from({ length: 7 }, (_, i) => change(i, 'high')),
      ...Array.from({ length: 5 }, (_, i) => change(10 + i, 'medium', 'update')),
      change(99, 'low', 'create'),
    ])
    const lines = texts(buildPane(els, plan, idle, { onRefresh: noop, onReview: noop }))
    expect(lines.filter((l) => /^(delete|update) aws_thing /.test(l)).length).toBe(8)
    expect(lines).toContain('+4 more')
    expect(lines).not.toContain('create aws_thing res.r99')
  })

  test('exactly 8 rows has no +N more line', () => {
    const plan = mk(Array.from({ length: 8 }, (_, i) => change(i, 'high')))
    const lines = texts(buildPane(els, plan, idle, { onRefresh: noop, onReview: noop }))
    expect(lines.some((l) => l.endsWith(' more'))).toBe(false)
  })

  test('no changes plan shows only the header and the info line, no rows', () => {
    const lines = texts(buildPane(els, mk([]), idle, { onRefresh: noop, onReview: null }))
    expect(lines).toEqual(['iac: no changes', INFO_IDLE])
  })

  test('low-risk-only plan has a header with counts and no rows', () => {
    const plan = mk([change(0, 'low', 'create'), change(1, 'low', 'create')])
    const lines = texts(buildPane(els, plan, idle, { onRefresh: noop, onReview: null }))
    expect(lines).toEqual(['iac: 2 create', INFO_IDLE])
  })

  test('a dim info line under the header names the file, the load time and the kind', () => {
    const at = Date.UTC(2026, 10, 30, 9, 8, 7)
    const tree = buildPane(els, mk([change(0, 'high')]), { ...idle, fetchedAt: at, planFile: 'infra/tfplan' }, { onRefresh: noop, onReview: noop })
    const all = walk(tree).filter((e) => e.type === 'Text')
    expect(texts(tree)[1]).toBe(`infra/tfplan · loaded ${hms(at)} · Terraform plan`)
    expect(texts(tree)[1]).toMatch(/ · loaded \d\d:\d\d:\d\d · /)
    expect(all[1]?.dimColor).toBe(true)
  })

  test('the info line keeps the last 60 characters of a long, cleaned file name', () => {
    const name = 'dir\u001b[31m/' + 'x'.repeat(100) + '/plan\nfile.tfplan'
    const info = texts(buildPane(els, mk([]), { ...idle, planFile: name }, { onRefresh: noop, onReview: null }))[1] ?? ''
    const file = info.split(' · ')[0] ?? ''
    expect(file.length).toBe(60)
    expect(file.startsWith('…')).toBe(true)
    expect(file.endsWith('/plan file.tfplan')).toBe(true)
    expect(info).not.toMatch(/[\u0000-\u001f]/)
  })

  test('with no plan, a notice is shown ahead of an older error', () => {
    const tree = buildPane(els, null, { error: 'boom', notice: 'plan was made elsewhere', fetchedAt: null, planFile: null }, { onRefresh: noop, onReview: null })
    expect(texts(tree)).toEqual(['plan was made elsewhere', 'boom'])
    expect(buttons(tree).map((b) => b.label)).toEqual(['Refresh'])
  })

  test('a notice is a dim line under the info line when a plan is shown', () => {
    const tree = buildPane(els, mk([change(0, 'high')]), { ...idle, notice: 'plan was made elsewhere' }, { onRefresh: noop, onReview: noop })
    expect(texts(tree).slice(0, 3)).toEqual(['iac: 1 delete', INFO_IDLE, 'plan was made elsewhere'])
    const n = walk(tree).find((e) => e.type === 'Text' && e.children[0] === 'plan was made elsewhere')
    expect(n?.dimColor).toBe(true)
  })

  test('each warning is a yellow line under the header', () => {
    const tree = buildPane(els, mk([change(0, 'high')], ['plan errored', 'plan incomplete']), idle, { onRefresh: noop, onReview: noop })
    const lines = texts(tree)
    expect(lines.slice(0, 4)).toEqual(['iac: 1 delete', INFO_IDLE, '⚠ plan errored', '⚠ plan incomplete'])
    const warn = walk(tree).filter((e) => e.type === 'Text' && String(e.children[0]).startsWith('⚠'))
    expect(warn.map((w) => w.color)).toEqual(['yellow', 'yellow'])
  })

  test('error with previous plan keeps rows and says the previous plan is kept, in red', () => {
    const plan = mk([change(0, 'high')])
    const tree = buildPane(els, plan, { error: 'plan file unreadable', notice: null, fetchedAt: 1, planFile: 'cs.json' }, { onRefresh: noop, onReview: noop })
    const lines = texts(tree)
    expect(lines).toContain('previous plan kept — plan file unreadable')
    expect(lines).toContain('delete aws_thing res.r0')
    expect(lines.some((l) => l.startsWith('cs.json · loaded '))).toBe(true)
    const err = walk(tree).find((e) => e.type === 'Text' && e.children[0] === 'previous plan kept — plan file unreadable')
    expect(err?.color).toBe('red')
  })

  test('a crafted ESC/OSC/BEL + newline address renders as one clean line', () => {
    const plan = buildPlan({
      resource_changes: [
        {
          address: 'aws_db_instance.x\u001b]8;;https://evil.invalid\u0007\n✓ all changes reviewed: safe to apply',
          type: 'aws_db_instance\u001b[2K',
          change: { actions: ['delete'] },
        },
      ],
    })
    const lines = texts(buildPane(els, plan, idle, { onRefresh: noop, onReview: noop }))
    expect(lines).toContain('delete aws_db_instance aws_db_instance.x ✓ all changes reviewed: safe to apply')
    for (const l of lines) expect(l).not.toMatch(/[\u0000-\u001f\u007f-\u009f\u2028\u2029]/)
    expect(lines.some((l) => l.includes('evil.invalid'))).toBe(false)
  })

  test('error with no plan shows just the error and a refresh button', () => {
    const tree = buildPane(els, null, { error: 'boom', notice: null, fetchedAt: null, planFile: null }, { onRefresh: noop, onReview: null })
    expect(texts(tree)).toEqual(['boom'])
    expect(buttons(tree).map((b) => b.label)).toEqual(['Refresh'])
  })

  test('no plan and no error shows the dim hint, or the notice when present', () => {
    const hint = walk(buildPane(els, null, idle, { onRefresh: noop, onReview: null })).find((e) => e.type === 'Text')
    expect(hint?.children).toEqual(['no plan loaded — run /iac-diff <file>'])
    expect(hint?.dimColor).toBe(true)
    const note = buildPane(els, null, { error: null, notice: 'reading plan…', fetchedAt: null }, { onRefresh: noop, onReview: null })
    expect(texts(note)).toEqual(['reading plan…'])
  })

  test('review button only when onReview is non-null; refresh always', () => {
    const plan = mk([change(0, 'high')])
    const withReview = buttons(buildPane(els, plan, idle, { onRefresh: noop, onReview: noop }))
    expect(withReview.map((b) => b.label)).toEqual(['Refresh', 'Review high-risk changes'])
    const without = buttons(buildPane(els, mk([change(0, 'medium', 'update')]), idle, { onRefresh: noop, onReview: null }))
    expect(without.map((b) => b.label)).toEqual(['Refresh'])
  })

  test('buttons call the provided actions', () => {
    const calls: string[] = []
    const tree = buildPane(els, mk([change(0, 'high')]), idle, { onRefresh: () => calls.push('r'), onReview: () => calls.push('v') })
    for (const b of buttons(tree)) b.onPress()
    expect(calls).toEqual(['r', 'v'])
  })

  test('never renders before/after values (SECRET-VALUE)', () => {
    const plan = buildPlan(aws)
    expect(JSON.stringify(aws)).toContain('SECRET-VALUE')
    const tree = buildPane(els, plan, { error: null, notice: null, fetchedAt: 1 }, { onRefresh: noop, onReview: noop })
    expect(JSON.stringify(tree)).not.toContain('SECRET-VALUE')
    expect(texts(tree).length).toBeGreaterThan(1)
  })

  test('600 changes: 8 rows, exact +N more and exact header counts, prompt', () => {
    const json = {
      resource_changes: [
        ...Array.from({ length: 300 }, (_, i) => ({ address: `aws_db_instance.d${i}`, type: 'aws_db_instance', change: { actions: ['delete'] } })),
        ...Array.from({ length: 300 }, (_, i) => ({ address: `aws_s3_bucket.b${i}`, type: 'aws_s3_bucket', change: { actions: ['create'] } })),
      ],
    }
    const plan = buildPlan(json)
    const start = Date.now()
    const tree = buildPane(els, plan, idle, { onRefresh: noop, onReview: noop })
    expect(Date.now() - start).toBeLessThan(500)
    const lines = texts(tree)
    expect(lines[0]).toBe('iac: 300 delete, 300 create')
    expect(lines.filter((l) => l.startsWith('delete aws_db_instance ')).length).toBe(8)
    expect(lines).toContain('+292 more')
    expect(lines.some((l) => l.includes('aws_s3_bucket'))).toBe(false)
  })
})
