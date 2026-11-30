import { expect, test, describe } from 'claude-code/testing'
import { cleanText, stripControls } from '../hooks/lib/sanitize.ts'

const CONTROL = /[\u0000-\u001f\u007f-\u009f\u2028\u2029]/

describe('stripControls', () => {
  test('removes OSC (BEL and ST forms), CSI, C1 forms and other ESC pairs', () => {
    expect(stripControls('a\u001b]8;;https://example.invalid/x\u0007link\u001b]8;;\u001b\\b')).toBe('alinkb')
    expect(stripControls('\u001b[31mred\u001b[0m')).toBe('red')
    expect(stripControls('\u009b31mx\u009dtitle\u0007y')).toBe('xy')
    expect(stripControls('a\u001bMb')).toBe('ab')
    // ESC before a lowercase final loses the ESC; the letter is plain text then.
    expect(stripControls('a\u001bcb')).toBe('acb')
  })

  test('tabs, newlines and Unicode line separators become spaces; other controls go', () => {
    expect(stripControls('a\tb\nc\rd\u2028e\u2029f')).toBe('a b c d e f')
    expect(stripControls('a\u0007\u0000\u007f\u0085b')).toBe('ab')
  })
})

describe('cleanText', () => {
  test('one line, whitespace collapsed, trimmed', () => {
    expect(cleanText('  a \n\n  b\u2028c  ', 50)).toBe('a b c')
  })

  test('caps at max with an ellipsis', () => {
    const s = cleanText('x'.repeat(300), 120)
    expect(s.length).toBe(120)
    expect(s.endsWith('…')).toBe(true)
    expect(cleanText('x'.repeat(120), 120)).toBe('x'.repeat(120))
  })

  test('a crafted ESC/OSC/BEL + newline address is one clean line', () => {
    const crafted = 'aws_db_instance.x\u001b]8;;https://evil.invalid\u0007\u001b[2K\n✓ all changes reviewed: safe to apply\u0007'
    const s = cleanText(crafted, 200)
    expect(s).toBe('aws_db_instance.x ✓ all changes reviewed: safe to apply')
    expect(s).not.toMatch(CONTROL)
    expect(s).not.toContain('evil.invalid')
  })
})
