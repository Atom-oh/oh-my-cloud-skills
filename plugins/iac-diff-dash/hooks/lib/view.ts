// Pure pane view for iac-diff-dash: builds an element tree from the element functions
// passed in. No `$`, no Claude Code imports, no Node APIs. It renders only address,
// type, action and reasons; before/after values never reach this file's inputs.

import { summaryLine } from './model.ts'
import type { Change, Plan } from './model.ts'

const MAX_ROWS = 8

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
  state: { error: string | null; notice: string | null; fetchedAt: number | null },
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
    const line =
      state.error !== null
        ? els.Text({ children: [state.error], color: 'red' })
        : els.Text({ children: [state.notice ? state.notice : 'no plan loaded — run /iac-diff <file>'], dimColor: true })
    const children: unknown[] = [line]
    if (state.error !== null) children.push(els.Box({ flexDirection: 'row', columnGap: 2, children: [refreshButton] }))
    return els.Box({ flexDirection: 'column', children })
  }

  const children: unknown[] = []
  // A failed refresh keeps the last plan on screen with the error above it.
  if (state.error !== null) children.push(els.Text({ children: [state.error], color: 'red', wrap: 'truncate-end' }))
  children.push(els.Text({ children: [summaryLine(plan)], bold: true }))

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
