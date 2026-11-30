// Text sanitizing for iac-diff-dash: plan-derived text and error text become one plain
// line before any surface sees it. Pure functions; no Claude Code APIs, no Node APIs.

/**
 * Removes terminal escape sequences (OSC, CSI, their C1 forms, any other ESC pair) and
 * every other C0/C1 control character and bidi override. Tabs, CR/LF and the Unicode
 * line and paragraph separators (U+2028, U+2029) become spaces.
 */
export function stripControls(text: string): string {
  return text
    .replace(/\u001b\][^\u0007\u001b]*(?:\u0007|\u001b\\)?/g, '')
    .replace(/\u009d[^\u0007\u009c]*(?:\u0007|\u009c)?/g, '')
    .replace(/\u001b\[[0-?]*[ -/]*[@-~]/g, '')
    .replace(/\u009b[0-?]*[ -/]*[@-~]/g, '')
    .replace(/\u001b[@-_]?/g, '')
    .replace(/[\t\n\r\u2028\u2029]/g, ' ')
    .replace(/[\u0000-\u001f\u007f-\u009f\u202a-\u202e\u2066-\u2069]/g, '')
}

/** One line: controls removed, whitespace collapsed, trimmed, cut to `max` with `…`. */
export function cleanText(text: string, max: number): string {
  const s = stripControls(text).replace(/\s+/g, ' ').trim()
  return s.length > max ? s.slice(0, max - 1) + '…' : s
}
