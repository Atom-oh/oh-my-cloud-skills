// iac-diff-dash hooks module: the `/iac-diff` command, the Bash plan observer and the
// pane render. This is the only file that touches `$`. It never applies, deploys or
// denies anything and registers no `tool.check`; the only process it runs is
// `terraform show -json <file>`, and only for a file that is not already JSON.

import { buildPlan, observedPlanFile, summaryLine, toastText } from './lib/model.ts'
import type { Plan } from './lib/model.ts'
import { buildPane } from './lib/view.ts'

const PANE_ID = 'iac-diff-dash'
const SHOW_TIMEOUT_MS = 20_000
// `$.fs.read` refuses an answer over 4 MiB; a range read keeps a large binary plan
// readable (it only has to fail JSON.parse to go to `terraform show`).
const READ_LIMIT = 4 * 1024 * 1024
// Caps for text that reaches the model or the person: errors and notices, and a
// plan path named in the review prompt.
const MAX_TEXT = 200
const MAX_PATH = 300
const KIND = { terraform: 'Terraform plan', cloudformation: 'CloudFormation change set' } as const
const USAGE = 'usage: /iac-diff <plan file> | /iac-diff stop'
const DASH_ERROR = 'iac-diff: a file name may not start with "-"'
const DIR_DASH_ERROR = 'plan directory may not start with "-"'

// Where the plan came from: `file` as given (relative to `cwd`), `readPath` the path
// `$.fs.read` uses, `cwd` an absolute directory, or undefined for the session's.
type Source = { file: string; readPath: string; cwd?: string }

// Module state. `planFrom`/`planVia` describe where the shown plan came from (a failed
// load keeps the plan, so they can differ from `source`, the last load requested).
let plan: Plan | null = null
let planFrom: Source | null = null
let planVia: 'json' | 'show' = 'json'
let source: Source | null = null
let error: string | null = null
let notice: string | null = null
let fetchedAt: number | null = null
let generation = 0

// Pure helpers (never take `$`)

const isAbs = (p: string) => p.startsWith('/')
const joinDir = (base: string, rel: string) => base.replace(/\/+$/, '') + '/' + rel

/** First line with words in it, ANSI colours and Terraform's box-drawing gutter removed. */
function firstLine(text: string): string | undefined {
  return text
    .replace(/\u001b\[[0-9;]*[A-Za-z]/g, '')
    .split('\n')
    .map((l) => l.replace(/^[\s│╷╵|]+/, '').trim())
    .find((l) => /[A-Za-z0-9]/.test(l))
}

/** An fs/process rejection's first line, without the engine's `<plugin>: $.ns.method: ` prefix. */
function errText(err: unknown): string {
  const line = firstLine(String((err as { message?: unknown })?.message ?? err)) ?? 'unknown error'
  return line.replace(/^(?:[\w-]+: )?\$\.\w+\.\w+: /, '')
}

/**
 * The source for `file` seen from `base` (the session directory, absolute, or null when
 * it could not be read) and an optional `dir` relative to it. Null when `dir` would
 * parse as a flag or cannot be resolved.
 */
function sourceOf(file: string, base: string | null, dir?: string): Source | null {
  if (dir === undefined) {
    // Pin the run directory to the one the read used, so a later `cd` cannot make
    // Refresh read one file and show another.
    if (base === null) return { file, readPath: file }
    return { file, readPath: isAbs(file) ? file : joinDir(base, file), cwd: base }
  }
  if (dir.startsWith('-')) return null
  const cwd = isAbs(dir) ? dir : base === null ? null : joinDir(base, dir)
  if (cwd === null) return null
  return { file, readPath: isAbs(file) ? file : joinDir(cwd, file), cwd }
}

/**
 * Removes terminal escape sequences (OSC, CSI, their C1 forms, any other ESC pair) and
 * every C0/C1 control character; tabs and newlines become spaces.
 */
function stripControls(text: string): string {
  return text
    .replace(/\u001b\][^\u0007\u001b]*(?:\u0007|\u001b\\)?/g, '')
    .replace(/\u009d[^\u0007\u009c]*(?:\u0007|\u009c)?/g, '')
    .replace(/\u001b\[[0-?]*[ -/]*[@-~]/g, '')
    .replace(/\u009b[0-?]*[ -/]*[@-~]/g, '')
    .replace(/\u001b[@-_]?/g, '')
    .replace(/[\t\n\r]/g, ' ')
    .replace(/[\u0000-\u001f\u007f-\u009f]/g, '')
}

/** An error or notice as it may reach the model or a surface: controls removed, one line, capped. */
function clean(text: string): string {
  const s = stripControls(text).replace(/\s+/g, ' ').trim()
  return s.length > MAX_TEXT ? s.slice(0, MAX_TEXT - 1) + '…' : s
}

// Only these characters may appear in a path the prompt names: no spaces, quotes,
// shell metacharacters or controls, so a hostile file name can carry no prose or syntax.
const SAFE_PATH_RE = /^[A-Za-z0-9._\/@+-]+$/

/** The path as given when it is safe to name in the prompt, else null (never altered). */
function promptPath(p: string): string | null {
  return SAFE_PATH_RE.test(p) && !p.startsWith('-') && p.length <= MAX_PATH ? p : null
}

/**
 * The review prompt carries only counts, the plan kind and where the plan is. No
 * address, type or reason: those come from an untrusted file and would read as the
 * person's own words. The model inspects the plan itself, as tool output. A path is
 * named only when promptPath allows it, and never inside a command string.
 */
function reviewPrompt(p: Plan, from: Source | null, via: 'json' | 'show'): string | null {
  const n = p.changes.filter((c) => c.risk === 'high').length
  if (n === 0) return null
  let how = 'Open the loaded plan file yourself.'
  if (from !== null && via === 'json') {
    const f = promptPath(from.readPath)
    if (f !== null) how = `Read the plan at ${f} yourself.`
  } else if (from !== null) {
    const f = promptPath(from.file)
    if (f !== null) {
      const inspect = `inspect the plan file at ${f} yourself with \`terraform show -json\`.`
      if (from.cwd === undefined) how = 'I' + inspect.slice(1)
      else {
        const d = promptPath(from.cwd)
        how = `From the directory ${d ?? 'it was planned in'}, ${inspect}`
      }
    }
  }
  return `iac-diff-dash shows ${n} high-risk changes in a ${KIND[p.source]} (${summaryLine(p)}). ${how} Review each high-risk delete or replace against intent and tell me whether it is safe to apply; do not apply anything.`
}

/** A text-only command answer: for the person, kept out of model requests. */
function say(text: string) {
  return { text, isTextDisplayOnly: true as const }
}

function statusText(): string | undefined {
  if (plan && error) return summaryLine(plan) + ' · load failed: ' + error
  if (plan) return summaryLine(plan)
  return error ? 'iac: ' + error : undefined
}

function fallbackText(): string {
  return statusText() ?? 'no plan loaded'
}

/** Strips one pair of surrounding quotes from a command argument. */
function unquote(a: string): string {
  const m = /^(['"])(.*)\1$/.exec(a)
  return m ? (m[2] ?? a) : a
}

/** Turns a parsed plan into state; the error text is fixed or the parser's own, never file contents. */
function parsePlan(json: unknown): { plan: Plan } | { error: string } {
  try {
    return { plan: buildPlan(json) }
  } catch {
    return { error: 'unrecognized plan format' }
  }
}

// `$` helpers (module-local, so the validator sees every `$.ns.method`)

/** Records a failed load: the previous plan stays, the error goes above it. */
function fail($, message: string) {
  error = clean(message)
  notice = null
  $.ui.status(statusText())
}

/**
 * Loads one source: read via `$.fs`; JSON goes to buildPlan, anything else to
 * `terraform show -json <file>`. Never throws; a newer load or a stop wins.
 */
async function load($, src: Source) {
  const gen = ++generation
  source = src
  notice = clean('reading ' + src.file + '…')
  try {
    let text: string
    try {
      text = String(await $.fs.read(src.readPath, { length: READ_LIMIT }))
    } catch (err) {
      if (gen === generation) fail($, 'could not read ' + src.file + ': ' + errText(err))
      return
    }
    if (gen !== generation) return

    let json: unknown
    let isJson = true
    try {
      json = JSON.parse(text)
    } catch {
      isJson = false
    }

    if (!isJson) {
      let r
      try {
        const argv = ['terraform', 'show', '-json', src.file]
        r = await $.process.run(argv, src.cwd !== undefined ? { cwd: src.cwd, timeoutMs: SHOW_TIMEOUT_MS } : { timeoutMs: SHOW_TIMEOUT_MS })
      } catch (err) {
        const t = errText(err)
        if (gen === generation) fail($, /time ?out|timed out/i.test(t) ? 'terraform show timed out after 20s' : 'terraform could not run: ' + t)
        return
      }
      if (gen !== generation) return
      if (r.exitCode !== 0) {
        fail($, firstLine(String(r.stderr ?? '')) ?? 'terraform show exited ' + r.exitCode)
        return
      }
      if (r.isStdoutTruncated) {
        fail($, 'terraform show output is over 4 MiB')
        return
      }
      try {
        json = JSON.parse(String(r.stdout ?? ''))
      } catch {
        // Never surface the parser's message: it quotes the output.
        fail($, 'terraform show output was not JSON')
        return
      }
    }

    const parsed = parsePlan(json)
    if ('error' in parsed) {
      fail($, parsed.error)
      return
    }
    plan = parsed.plan
    planFrom = src
    planVia = isJson ? 'json' : 'show'
    error = null
    notice = null
    fetchedAt = Date.now()
    const toast = toastText(parsed.plan)
    if (toast !== null) $.ui.toast(toast)
    $.ui.status(summaryLine(parsed.plan))
  } catch (err) {
    if (gen === generation) fail($, 'load failed: ' + errText(err))
  } finally {
    if (gen === generation) notice = null
    try {
      $.ui.invalidate('ui.render')
    } catch {}
  }
}

/** Answers with the pane, or the one-line summary where no pane can be drawn. */
async function show($) {
  // Only the terminal and the Desktop app draw panes; -p runs and the VS Code chat
  // panel get the summary as command text instead.
  try {
    const surfaces = await $.session.surfaces()
    if (!surfaces.some((x) => x === 'terminal' || x === 'desktop')) return say(fallbackText())
    const placed = await $.ui.open({ id: PANE_ID, title: 'IaC diff', focus: true, closeOnEscape: true })
    if (placed && typeof placed === 'object' && placed.isPlaced === false) return say(fallbackText())
    return {}
  } catch {
    return say(fallbackText())
  }
}

export function register(on) {
  on('session.start', async ($, e, next) => {
    try {
      await $.command.register({
        name: 'iac-diff',
        description: 'Show a Terraform plan or CloudFormation change set ranked by destroy risk in a pane',
        argumentHint: '<file>|stop',
        immediate: true,
      })
    } catch {}
    return next(e)
  })

  on('command.run', { command: 'iac-diff' }, async ($, e) => {
    const a = unquote(String(e.args ?? '').trim())
    if (a === 'stop') {
      // Drop any in-flight load so it cannot restore the plan or the status line.
      generation += 1
      plan = null
      planFrom = null
      source = null
      error = null
      notice = null
      fetchedAt = null
      $.ui.status(undefined)
      try {
        await $.ui.close({ id: PANE_ID })
      } catch {}
      try {
        $.ui.invalidate('ui.render')
      } catch {}
      return say('iac-diff-dash stopped')
    }
    // A leading `-` would read as a flag to terraform: refuse before any read or run.
    if (a.startsWith('-')) return say(DASH_ERROR)
    if (a === '') {
      // Bare /iac-diff reloads the last source, or explains the command.
      if (source === null) return say(USAGE)
      await load($, source)
    } else {
      let base: string | null = null
      try {
        base = await $.session.cwd()
      } catch {}
      const src = sourceOf(a, base)
      if (src === null) return say(USAGE)
      await load($, src)
    }
    return show($)
  })

  // Observer only: returns whatever the chain produced, never denies.
  on('tool.call', { tool: 'Bash' }, async ($, e, next) => {
    const seen = typeof e.command === 'string' ? observedPlanFile(e.command) : null
    // `dir` is relative to the session directory as it was before the command ran
    // (a successful `cd` may move it), so read it first.
    let base: string | null = null
    if (seen && !seen.file.startsWith('-') && !(seen.dir ?? '').startsWith('-')) {
      try {
        base = await $.session.cwd()
      } catch {}
    }
    const result = await next(e)
    const ran = result?.result
    // Succeeded: not denied, not errored (a non-zero exit), not interrupted, not still
    // running in the background (its plan file is not written yet).
    const ok = !result?.deny && !result?.isError && !(ran && typeof ran === 'object' && (ran.interrupted || ran.backgroundTaskId))
    if (ok && seen && (seen.dir ?? '').startsWith('-')) {
      // It would parse as a flag: refuse it visibly, read and run nothing.
      fail($, DIR_DASH_ERROR)
      try {
        $.ui.invalidate('ui.render')
      } catch {}
      return result
    }
    const src = ok && seen && !seen.file.startsWith('-') ? sourceOf(seen.file, base, seen.dir) : null
    if (src !== null) void load($, src)
    return result
  }).catch(($, e, next) => next(e))

  on('ui.render', { component: 'Pane' }, async ($, e, next) => {
    if (e.requestId !== PANE_ID) return next(e)
    const p = plan
    const prompt = p ? reviewPrompt(p, planFrom, planVia) : null
    return buildPane($.ui.resolve(e), p, { error, notice, fetchedAt }, {
      onRefresh: () => {
        if (source) void load($, source)
      },
      onReview: prompt === null
        ? null
        : () => {
            $.prompt.submit({ text: prompt }).catch(() => {})
          },
    })
  })
}
