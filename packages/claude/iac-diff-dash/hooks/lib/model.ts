// Normalized model for iac-diff-dash: one Change per planned resource, whichever tool
// produced it, plus plan building and command observation. Pure functions; no Claude
// Code APIs, no Node APIs. The adapters and risk.ts import only types from this file,
// and type imports are erased, so the value imports below form no runtime cycle.
import { assessRisk } from './risk.ts'
import { parseTerraformPlanDetailed } from './adapters/terraform.ts'
import { parseChangeSetDetailed } from './adapters/cloudformation.ts'
import { cleanText } from './sanitize.ts'

export type Source = 'terraform' | 'cloudformation'
export const SOURCE_KIND: Record<Source, string> = { terraform: 'Terraform plan', cloudformation: 'CloudFormation change set' }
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

// `warnings` are fixed strings built from enum-like facts and counts, never plan text.
export type Plan = { source: Source; changes: Change[]; counts: Record<Action, number>; warnings: string[] }

/** A plan that cannot be shown; its message is fixed text and safe to show. */
export class PlanError extends Error {}

function isRec(v: unknown): v is Record<string, unknown> {
  return typeof v === 'object' && v !== null && !Array.isArray(v)
}

/**
 * A Terraform plan has a `resource_changes` array, or (with no resources at all, where
 * Terraform omits that key) a string `format_version` plus `terraform_version` or
 * `planned_values`. `terraform show -json` of a state also has `format_version` and
 * `terraform_version`, but `values` instead of `planned_values`: that is not a plan.
 */
export function detectFormat(json: unknown): Source | null {
  if (!isRec(json)) return null
  if (Array.isArray(json.resource_changes)) return 'terraform'
  if (json.resource_changes === undefined && typeof json.format_version === 'string') {
    if (isRec(json.planned_values)) return 'terraform'
    if (typeof json.terraform_version === 'string' && !('values' in json)) return 'terraform'
  }
  if (Array.isArray(json.Changes)) return 'cloudformation'
  return null
}

const RISK_ORDER: Record<Risk, number> = { high: 0, medium: 1, low: 2 }
// Caps for plan-derived text, applied once here so every surface gets clean text.
const MAX_ADDRESS = 200
const MAX_TYPE = 120
const MAX_HINT = 120
const MAX_REASON = 200

export function buildPlan(json: unknown): Plan {
  const source = detectFormat(json)
  if (source === null) throw new PlanError('unrecognized plan format')
  let raw: RawChange[]
  let unrecognized: number
  const warnings: string[] = []
  if (source === 'terraform') {
    const t = parseTerraformPlanDetailed(json)
    raw = t.changes
    unrecognized = t.unrecognized
    warnings.push(...t.warnings)
  } else {
    const c = parseChangeSetDetailed(json)
    if (c.notReady !== null) throw new PlanError(c.notReady)
    raw = c.changes
    unrecognized = c.unrecognized
    warnings.push(...c.warnings)
  }
  if (unrecognized > 0) warnings.push(`${unrecognized} change(s) with unrecognized actions were not classified`)
  const counts: Record<Action, number> = { create: 0, update: 0, delete: 0, replace: 0, 'replace?': 0 }
  const changes: Change[] = raw.map((r) => {
    // Classify on the raw type, then sanitize every text field once.
    const a = assessRisk(r)
    counts[r.action]++
    const reasons = a.reasons.map((x) => cleanText(x, MAX_REASON))
    if (r.hint) reasons.push(cleanText(r.hint, MAX_HINT))
    return {
      source: r.source,
      address: cleanText(r.address, MAX_ADDRESS),
      type: cleanText(r.type, MAX_TYPE),
      action: r.action,
      risk: a.risk,
      reasons,
    }
  })
  // Array.prototype.sort is stable, so order inside a risk band is the adapter's order.
  changes.sort((x, y) => RISK_ORDER[x.risk] - RISK_ORDER[y.risk])
  return { source, changes, counts, warnings }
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
// that mentions it does not count (same boundary as pr-dash's PUSH_AT_RE). Matching runs
// on a masked copy of the command in which every quoted span is replaced by `Q`, so
// quoted text never reads as syntax (a `>` or `;` inside an argument); values are then
// read back from the original at the same offsets.
const TF_PLAN_RE = /(?:^|[;&|(\n])\s*terraform(?:\s+-chdir=(\S+?))?\s+plan(?=[\s;&|()]|$)/
const CFN_DESCRIBE_RE = /(?:^|[;&|(\n])\s*aws\s+cloudformation\s+describe-change-set(?=[\s;&|()]|$)/
// Runs on the masked command too, so a `cd` inside a quoted argument (a quoted `$(...)`)
// is never read as a directory change; a quoted target is a run of `Q`s here.
const CD_RE = /(?:^|[;&|(\n])\s*cd\s+([^\s;&|]+)(?=\s*(?:&&|;|\n))/g
// Shell syntax this parser does not model, outside quotes: a comment (`#` at the start
// or after whitespace or ; & | ( ) ), a heredoc or here-string (`<<`), `||`, a backtick,
// `$(`, process substitution `<(` / `>(`, or a backslash line continuation. A command
// with any of them is never auto-loaded (a safe miss; `/iac-diff <file>` still works).
const UNMODELED_RE = /(?:^|[\s;&|()])#|<<|\|\||`|\$\(|[<>]\(|\\(?:\r?\n|$)/
// Checked on the raw command as well: quote masking cannot follow nested quoting such
// as `"$(… "…" …)"`, `"${x:-"…"}"` or `$'…\'…'`, so any of these anywhere is a safe miss.
// So is a backslash-escaped operator (`\;`, `\|`, `\(`, …), which is literal text, not a
// command boundary, and an array assignment `=(`, whose words are not a command.
const RAW_UNMODELED_RE = /\$\(|`|\$\{|\$'|\$"|\\[;&|()<>]|=\(/

export type ObservedPlanFile = { file: string; kind: 'terraform-plan' | 'changeset-json'; dir?: string }

/** Replace each quoted span (quotes included) with `Q`, keeping every offset. */
function maskQuotes(command: string): string {
  let out = ''
  let i = 0
  while (i < command.length) {
    const c = command[i]
    if (c === '\\') {
      out += command.slice(i, i + 2)
      i += 2
    } else if (c === "'" || c === '"') {
      let j = i + 1
      while (j < command.length && command[j] !== c) j += c === '"' && command[j] === '\\' ? 2 : 1
      const end = Math.min(j + 1, command.length)
      out += 'Q'.repeat(end - i)
      i = end
    } else {
      out += c
      i++
    }
  }
  return out
}

type Tok = { text: string; start: number; end: number }

/** Words of the command segment after `from`, up to the next `;`, `|`, `&&` or newline. */
function segmentTokens(masked: string, from: number): Tok[] {
  const rest = masked.slice(from)
  const stop = rest.search(/[;|\n]|&&/)
  const seg = stop === -1 ? rest : rest.slice(0, stop)
  return [...seg.matchAll(/[^\s;|()]+/g)].map((m) => ({ text: m[0], start: from + m.index, end: from + m.index + m[0].length }))
}

/** A path is usable only when the shell would not have expanded or reinterpreted it. */
function literalFile(raw: string): string | null {
  if (raw.includes('\\')) return null
  const f = raw.replace(/'([^']*)'|"([^"]*)"/g, (_m, a: string | undefined, b: string | undefined) => a ?? b ?? '')
  if (f === '' || /['"]/.test(f)) return null
  if (f.startsWith('-') || f.startsWith('~') || f.includes('$') || f.includes('`')) return null
  if (f.startsWith('/dev/')) return null
  return f
}

/** A directory is usable only when the shell would not have expanded it (`~`, `$VAR`, backticks, `cd -`). */
function literalDir(d: string | undefined): string | undefined {
  if (d === undefined || d === '' || d === '-' || d.startsWith('~') || d.includes('$') || d.includes('`')) return undefined
  return d
}

/** One shell word with its quote pairs removed; undefined when it has an escape or a stray quote. */
function unquoteWord(raw: string): string | undefined {
  if (raw.includes('\\')) return undefined
  const w = raw.replace(/'([^']*)'|"([^"]*)"/g, (_m, a: string | undefined, b: string | undefined) => a ?? b ?? '')
  return /['"]/.test(w) ? undefined : w
}

const joinDir = (base: string, rel: string) => base.replace(/\/+$/, '') + '/' + rel

/**
 * The directory context of a command: the composed targets of the `cd X &&` segments
 * before `index` (as pr-dash's pushDir), then the optional `-chdir=` value. `ok: false`
 * means a directory needs shell expansion, so the result cannot be trusted.
 */
function dirContext(command: string, masked: string, index: number, chdir: string | undefined): { ok: boolean; dir?: string } {
  const prefix = masked.slice(0, index + (/[;&|(\n]/.test(masked[index] ?? '') ? 1 : 0))
  let cd: string | undefined
  let unknown = false
  for (const c of prefix.matchAll(CD_RE)) {
    // The target ends the match; read it back from the original and drop its quotes.
    const end = c.index + c[0].length
    const dir = literalDir(unquoteWord(command.slice(end - (c[1] ?? '').length, end)))
    if (dir === undefined) {
      cd = undefined
      unknown = true
    } else if (dir.startsWith('/')) {
      cd = dir
      unknown = false
    } else if (!unknown) {
      cd = cd === undefined ? dir : joinDir(cd, dir)
    }
  }
  if (unknown) return { ok: false }
  if (chdir === undefined) return cd === undefined ? { ok: true } : { ok: true, dir: cd }
  const raw = literalFile(chdir)
  const ch = raw === null ? undefined : literalDir(raw)
  if (ch === undefined) return { ok: false }
  return { ok: true, dir: cd !== undefined && !ch.startsWith('/') ? joinDir(cd, ch) : ch }
}

const REDIRECT_TOK_RE = /^\d*[<>]/
const BARE_OP_RE = /^\d*(?:>>?|<)&?$/

/** The last `-out=X` / `-out X` word that is not a redirect target. */
function terraformOut(toks: Tok[]): { s: number; e: number } | null {
  let cand: { s: number; e: number } | null = null
  for (let i = 0; i < toks.length; i++) {
    const t = toks[i]
    if (REDIRECT_TOK_RE.test(t.text)) {
      if (BARE_OP_RE.test(t.text)) i++
    } else if (t.text === '-out') {
      const next = toks[i + 1]
      cand = next ? { s: next.start, e: next.end } : { s: 0, e: 0 }
      i++
    } else if (t.text.startsWith('-out=')) {
      cand = { s: t.start + 5, e: t.end }
    }
  }
  return cand
}

/** The target of the last `>` / `1>` redirect (not `>>`, `2>`, or `>&N`). */
function stdoutRedirect(toks: Tok[]): { s: number; e: number } | null {
  let cand: { s: number; e: number } | null = null
  for (let i = 0; i < toks.length; i++) {
    const m = /^1?>(?!>)/.exec(toks[i].text)
    if (!m) continue
    const s = toks[i].start + m[0].length
    if (s < toks[i].end) {
      if (toks[i].text[m[0].length] !== '&') cand = { s, e: toks[i].end }
    } else if (toks[i + 1] && !toks[i + 1].text.startsWith('&')) {
      cand = { s: toks[i + 1].start, e: toks[i + 1].end }
      i++
    }
  }
  return cand
}

export function observedPlanFile(command: string): ObservedPlanFile | null {
  if (RAW_UNMODELED_RE.test(command)) return null
  const masked = maskQuotes(command)
  if (UNMODELED_RE.test(masked)) return null
  const tf = TF_PLAN_RE.exec(masked)
  const cf = tf ? null : CFN_DESCRIBE_RE.exec(masked)
  const m = tf ?? cf
  if (!m) return null
  const span = tf
    ? terraformOut(segmentTokens(masked, m.index + m[0].length))
    : stdoutRedirect(segmentTokens(masked, m.index + m[0].length))
  if (!span) return null
  const file = literalFile(command.slice(span.s, span.e))
  if (file === null) return null
  const chdir = tf && tf[1] !== undefined ? command.slice(m.index + m[0].indexOf('-chdir=') + 7, m.index + m[0].indexOf('-chdir=') + 7 + tf[1].length) : undefined
  const ctx = dirContext(command, masked, m.index, chdir)
  if (!ctx.ok) return null
  const kind = tf ? 'terraform-plan' : 'changeset-json'
  return ctx.dir === undefined ? { file, kind } : { file, kind, dir: ctx.dir }
}
