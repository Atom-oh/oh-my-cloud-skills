// Normalized model for iac-diff-dash: one Change per planned resource, whichever tool
// produced it, plus plan building and command observation. Pure functions; no Claude
// Code APIs, no Node APIs. The adapters and risk.ts import only types from this file,
// and type imports are erased, so the value imports below form no runtime cycle.
import { assessRisk } from './risk.ts'
import { parseTerraformPlan } from './adapters/terraform.ts'
import { parseChangeSet } from './adapters/cloudformation.ts'

export type Source = 'terraform' | 'cloudformation'
// `replace?` is CloudFormation `Replacement: Conditional`.
export type Action = 'create' | 'update' | 'delete' | 'replace' | 'replace?'
export type Risk = 'high' | 'medium' | 'low'

export type Change = {
  source: Source
  address: string
  type: string
  action: Action
  risk: Risk
  reasons: string[]
}

// A change before risk assessment. `hint` is the source tool's own reason,
// e.g. Terraform `action_reason`.
export type RawChange = Omit<Change, 'risk' | 'reasons'> & { hint?: string }

export type Plan = { source: Source; changes: Change[]; counts: Record<Action, number> }

function isRec(v: unknown): v is Record<string, unknown> {
  return typeof v === 'object' && v !== null && !Array.isArray(v)
}

export function detectFormat(json: unknown): Source | null {
  if (!isRec(json)) return null
  if (Array.isArray(json.resource_changes)) return 'terraform'
  if (Array.isArray(json.Changes)) return 'cloudformation'
  return null
}

const RISK_ORDER: Record<Risk, number> = { high: 0, medium: 1, low: 2 }

export function buildPlan(json: unknown): Plan {
  const source = detectFormat(json)
  if (source === null) throw new Error('unrecognized plan format')
  const raw = source === 'terraform' ? parseTerraformPlan(json) : parseChangeSet(json)
  const counts: Record<Action, number> = { create: 0, update: 0, delete: 0, replace: 0, 'replace?': 0 }
  const changes: Change[] = raw.map((r) => {
    const { hint, ...rest } = r
    const a = assessRisk(r)
    counts[r.action]++
    return { ...rest, risk: a.risk, reasons: hint ? [...a.reasons, hint] : a.reasons }
  })
  // Array.prototype.sort is stable, so order inside a risk band is the adapter's order.
  changes.sort((x, y) => RISK_ORDER[x.risk] - RISK_ORDER[y.risk])
  return { source, changes, counts }
}

const SUMMARY_ORDER: Action[] = ['replace', 'replace?', 'delete', 'update', 'create']

function countList(plan: Plan, actions: Action[]): string {
  return actions
    .filter((a) => plan.counts[a] > 0)
    .map((a) => `${plan.counts[a]} ${a}`)
    .join(', ')
}

export function summaryLine(plan: Plan): string {
  const list = countList(plan, SUMMARY_ORDER)
  return list === '' ? 'iac: no changes' : `iac: ${list}`
}

export function toastText(plan: Plan): string | null {
  const list = countList(plan, ['replace', 'replace?', 'delete'])
  return list === '' ? null : `iac: ${list} — review before apply`
}

// A plan command starts a command or follows ; & | ( or a newline, so an echo or grep
// that mentions it does not count (same boundary as pr-dash's PUSH_AT_RE).
const TF_PLAN_RE = /(?:^|[;&|(\n])\s*terraform(?:\s+-chdir=(?:'[^']*'|"[^"]*"|\S+))?\s+plan(?=\s|$)/
const CFN_DESCRIBE_RE = /(?:^|[;&|(\n])\s*aws\s+cloudformation\s+describe-change-set(?=\s|$)/
const TF_OUT_RE = /(?:^|\s)-out(?:=|\s+)(?:'([^']*)'|"([^"]*)"|([^\s'"]+))/
const REDIRECT_RE = /(?:^|\s)1?>\s*(?:'([^']*)'|"([^"]*)"|([^\s;&|<>'"]+))/

/** The rest of the command after a match, up to the next `;`, `|`, `&&` or newline. */
function segment(command: string, from: number): string {
  const rest = command.slice(from)
  const end = rest.search(/[;|\n]|&&/)
  return end === -1 ? rest : rest.slice(0, end)
}

/** A path is usable only when the shell would not have expanded it (`~`, `$VAR`, backticks). */
function literalFile(f: string | undefined): string | null {
  if (f === undefined || f === '' || f.startsWith('~') || f.includes('$') || f.includes('`')) return null
  return f
}

export function observedPlanFile(command: string): { file: string; kind: 'terraform-plan' | 'changeset-json' } | null {
  const tf = TF_PLAN_RE.exec(command)
  if (tf) {
    const m = TF_OUT_RE.exec(segment(command, tf.index + tf[0].length))
    const file = m ? literalFile(m[1] ?? m[2] ?? m[3]) : null
    return file === null ? null : { file, kind: 'terraform-plan' }
  }
  const cf = CFN_DESCRIBE_RE.exec(command)
  if (cf) {
    const m = REDIRECT_RE.exec(segment(command, cf.index + cf[0].length))
    const file = m ? literalFile(m[1] ?? m[2] ?? m[3]) : null
    return file === null ? null : { file, kind: 'changeset-json' }
  }
  return null
}
