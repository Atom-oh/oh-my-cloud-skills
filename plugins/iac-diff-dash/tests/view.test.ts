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

const idle = { error: null, notice: null, fetchedAt: null }
const noop = () => {}

function change(i: number, risk: Risk, action: Action = 'delete'): Change {
  return { source: 'terraform', address: `res.r${i}`, type: 'aws_thing', action, risk, reasons: [`reason ${i}`] }
}
function mk(changes: Change[]): Plan {
  const counts: Record<Action, number> = { create: 0, update: 0, delete: 0, replace: 0, 'replace?': 0 }
  for (const c of changes) counts[c.action]++
  return { source: 'terraform', changes, counts }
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

  test('no changes plan shows only the header, no rows', () => {
    const lines = texts(buildPane(els, mk([]), idle, { onRefresh: noop, onReview: null }))
    expect(lines).toEqual(['iac: no changes'])
  })

  test('low-risk-only plan has a header with counts and no rows', () => {
    const plan = mk([change(0, 'low', 'create'), change(1, 'low', 'create')])
    const lines = texts(buildPane(els, plan, idle, { onRefresh: noop, onReview: null }))
    expect(lines).toEqual(['iac: 2 create'])
  })

  test('error with previous plan keeps rows and adds a red error line', () => {
    const plan = mk([change(0, 'high')])
    const tree = buildPane(els, plan, { error: 'plan file unreadable', notice: null, fetchedAt: 1 }, { onRefresh: noop, onReview: noop })
    const lines = texts(tree)
    expect(lines).toContain('plan file unreadable')
    expect(lines).toContain('delete aws_thing res.r0')
    const err = walk(tree).find((e) => e.type === 'Text' && e.children[0] === 'plan file unreadable')
    expect(err?.color).toBe('red')
  })

  test('error with no plan shows just the error and a refresh button', () => {
    const tree = buildPane(els, null, { error: 'boom', notice: null, fetchedAt: null }, { onRefresh: noop, onReview: null })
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
