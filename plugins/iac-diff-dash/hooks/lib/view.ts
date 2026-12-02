// Pure pane view for iac-diff-dash: builds an element tree from the element functions
// passed in. No `$`, no Claude Code imports, no Node APIs. It renders only address,
// type, action and reasons (already sanitized by buildPlan) and the plan's fixed-text
// warnings; before/after values never reach this file's inputs.

import { SOURCE_KIND, summaryLine } from './model.ts'
import type { Change, Plan } from './model.ts'
import { cleanText } from './sanitize.ts'

const MAX_ROWS = 8
const MAX_FILE = 60

/** The file name as one clean line; a long one keeps its end, where the name is. */
function shortFile(file: string): string {
  const s = cleanText(file, 4096)
  return s.length > MAX_FILE ? '…' + s.slice(s.length - (MAX_FILE - 1)) : s
}

/** Local wall-clock time of `t` as HH:MM:SS. */
function clockTime(t: number): string {
  const d = new Date(t)
  return [d.getHours(), d.getMinutes(), d.getSeconds()].map((n) => String(n).padStart(2, '0')).join(':')
}

/** Which plan is shown and when it was loaded: `<file> · loaded HH:MM:SS · <kind>`. */
function infoLine(plan: Plan, planFile: string | null | undefined, fetchedAt: number | null): string {
  const parts: string[] = []
  if (planFile) parts.push(shortFile(planFile))
  if (fetchedAt !== null) parts.push('loaded ' + clockTime(fetchedAt))
  parts.push(SOURCE_KIND[plan.source])
  return parts.join(' · ')
}

function changeRow(els: any, c: Change): unknown {
  const high = c.risk === 'high'
  const children: unknown[] = [
    els.Text({ children: [high ? '✗' : '!'], color: high ? 'red' : 'yellow' }),
    els.Text({ children: [`${c.action} ${c.type} ${c.address}`], wrap: 'truncate-end' }),
  ]
  if (c.reasons.length > 0) {
    children.push(els.Text({ children: [c.reasons[0]], dimColor: true, wrap: 'truncate-end' }))
  }
  return els.Box({ flexDirection: 'row', columnGap: 1, children })
}

export function buildPane(
  els: any,
  plan: Plan | null,
  // `planFile` names the file the shown plan came from, which a failed later load
  // does not change.
  state: { error: string | null; notice: string | null; fetchedAt: number | null; planFile?: string | null },
  actions: { onRefresh: () => void; onReview: (() => void) | null },
): unknown {
  const refreshButton = els.Button({
    key: 'refresh',
    label: 'Refresh',
    hotkey: 'r',
    plain: true,
    onPress: () => actions.onRefresh(),
  })

  if (plan === null) {
    // A notice is newer than any error still set, so it comes first.
    const children: unknown[] = []
    if (state.notice) children.push(els.Text({ children: [state.notice], dimColor: true }))
    if (state.error !== null) children.push(els.Text({ children: [state.error], color: 'red' }))
    if (children.length === 0) children.push(els.Text({ children: ['no plan loaded — run /iac-diff <file>'], dimColor: true }))
    if (state.error !== null) children.push(els.Box({ flexDirection: 'row', columnGap: 2, children: [refreshButton] }))
    return els.Box({ flexDirection: 'column', children })
  }

  const children: unknown[] = []
  // A failed refresh keeps the last plan on screen with the error above it.
  if (state.error !== null) {
    children.push(els.Text({ children: ['previous plan kept — ' + state.error], color: 'red', wrap: 'truncate-end' }))
  }
  children.push(els.Text({ children: [summaryLine(plan)], bold: true }))
  children.push(els.Text({ children: [infoLine(plan, state.planFile, state.fetchedAt)], dimColor: true, wrap: 'truncate-end' }))
  if (state.notice) children.push(els.Text({ children: [state.notice], dimColor: true, wrap: 'truncate-end' }))
  for (const w of plan.warnings ?? []) {
    children.push(els.Text({ children: ['⚠ ' + w], color: 'yellow', wrap: 'truncate-end' }))
  }

  const risky = plan.changes.filter((c) => c.risk === 'high' || c.risk === 'medium')
  for (const c of risky.slice(0, MAX_ROWS)) children.push(changeRow(els, c))
  if (risky.length > MAX_ROWS) {
    children.push(els.Text({ children: [`+${risky.length - MAX_ROWS} more`], dimColor: true }))
  }

  const buttons: unknown[] = [refreshButton]
  if (actions.onReview !== null) {
    const onReview = actions.onReview
    buttons.push(els.Button({
      key: 'review',
      label: 'Review high-risk changes',
      hotkey: 'v',
      plain: true,
      onPress: () => onReview(),
    }))
  }
  children.push(els.Box({ flexDirection: 'row', columnGap: 2, children: buttons }))
  return els.Box({ flexDirection: 'column', children })
}
