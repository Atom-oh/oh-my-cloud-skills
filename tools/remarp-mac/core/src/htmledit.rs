//! Edit the text of a built Remarp HTML deck in place. The page stays the original: only the
//! bytes of the text nodes the user changed are replaced, so markup, nested tags, layout, CSS,
//! scripts, inline assets and notes keep every byte.
//!
//! The scanner follows the HTML tokenizer closely enough for pages the Remarp compiler wrote:
//! comments, raw-text elements (`script`, `style`, `textarea`, ...), quoted attributes that
//! contain `>`, and `div` nesting for slide boundaries. A page it cannot read with certainty is
//! refused with a reason, and the app opens it for presenting only.
use std::collections::HashMap;
use std::sync::OnceLock;

use regex::Regex;
use serde_json::{json, Value};

macro_rules! regex {
    ($pattern:expr) => {{
        static CELL: OnceLock<Regex> = OnceLock::new();
        CELL.get_or_init(|| Regex::new($pattern).expect("valid pattern"))
    }};
}

/// Elements whose content is not markup: their text is never offered for editing.
pub(crate) const RAW_TEXT: [&str; 9] = ["script", "style", "textarea", "title", "xmp", "iframe", "noembed", "noframes", "noscript"];
pub(crate) const VOID: [&str; 14] = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"];

#[derive(Debug, Clone, PartialEq)]
pub(crate) enum Kind {
    Text,
    Start { name: String, self_closing: bool },
    End { name: String },
    /// A comment, doctype, processing instruction or raw-text element body.
    Opaque,
}

#[derive(Debug, Clone)]
pub(crate) struct Token {
    pub(crate) kind: Kind,
    pub(crate) start: usize,
    pub(crate) end: usize,
}

fn tag_name(bytes: &[u8], from: usize) -> (String, usize) {
    let mut i = from;
    while i < bytes.len() && !bytes[i].is_ascii_whitespace() && bytes[i] != b'>' && bytes[i] != b'/' {
        i += 1;
    }
    (String::from_utf8_lossy(&bytes[from..i]).to_ascii_lowercase(), i)
}

/// The end of a start tag beginning at `from` (just after `<`): the index after its `>`.
pub(crate) fn start_tag_end(bytes: &[u8], from: usize) -> Option<(usize, bool)> {
    let mut i = from;
    let mut quote: Option<u8> = None;
    while i < bytes.len() {
        let b = bytes[i];
        match quote {
            Some(q) if b == q => quote = None,
            Some(_) => {}
            None if b == b'"' || b == b'\'' => {
                // A quote only opens a value right after `=` (allowing spaces).
                let mut j = i;
                while j > from && bytes[j - 1].is_ascii_whitespace() {
                    j -= 1;
                }
                if j > from && bytes[j - 1] == b'=' {
                    quote = Some(b);
                }
            }
            None if b == b'>' => return Some((i + 1, i > from && bytes[i - 1] == b'/')),
            None => {}
        }
        i += 1;
    }
    None
}

fn find_ci(bytes: &[u8], from: usize, needle: &[u8]) -> Option<usize> {
    if needle.is_empty() || bytes.len() < needle.len() {
        return None;
    }
    (from..=bytes.len() - needle.len()).find(|&i| bytes[i..i + needle.len()].eq_ignore_ascii_case(needle))
}

/// Elements whose content is foreign (SVG, MathML), where `<![CDATA[ ... ]]>` is a CDATA section.
const FOREIGN: [&str; 2] = ["svg", "math"];
/// SVG elements that hold no HTML, so a CDATA directly in one is a CDATA section in a browser.
const CDATA_PARENTS: [&str; 7] = ["svg", "math", "g", "defs", "text", "tspan", "textpath"];
/// Elements inside <svg>/<math> whose content a browser reads as HTML (integration points).
const INTEGRATION: [&str; 9] = ["foreignobject", "desc", "title", "mi", "mo", "mn", "ms", "mtext", "annotation-xml"];
/// HTML start tags that end foreign content in a browser (`font` only with color, face or size).
const BREAKOUT: [&str; 45] = [
    "b", "big", "blockquote", "body", "br", "center", "code", "dd", "div", "dl", "dt", "em", "embed", "font",
    "h1", "h2", "h3", "h4", "h5", "h6", "head", "hr", "i", "img", "li", "listing", "menu", "meta", "nobr",
    "ol", "p", "pre", "ruby", "s", "small", "span", "strong", "strike", "sub", "sup", "table", "tt", "u",
    "ul", "var",
];

pub(crate) fn tokenize(text: &str) -> Result<Vec<Token>, String> {
    let bytes = text.as_bytes();
    let mut tokens = Vec::new();
    let mut i = 0;
    let mut text_start = 0;
    // Elements open inside <svg>/<math>, by name: only foreign content has CDATA sections. How a
    // browser reads one depends on the elements around it (integration points such as
    // <foreignObject>, <desc> or <mtext> hold HTML), which is not modelled. So a CDATA is read only
    // directly in <svg>, <math> or a plain SVG container (`CDATA_PARENTS`); anywhere else in
    // foreign content, after an HTML tag that ends it (`BREAKOUT`) or when the tags do not nest, it
    // is refused and the page opens as built rather than being misread. An <svg> left unclosed
    // keeps the rest foreign; a CDATA there that never closes is refused too.
    let mut context: Vec<String> = Vec::new();
    let mut uncertain = false;
    // Set by an end tag that closes several elements at once while HTML may be open among them
    // (an integration point, or after a breakout tag): whether a browser closed them or ignored
    // the tag is not modelled, so no later CDATA in the page is trusted. Without HTML open, a
    // browser closes up to the named element, as here.
    let mut tainted = false;
    let flush = |tokens: &mut Vec<Token>, a: usize, b: usize| {
        if b > a {
            tokens.push(Token { kind: Kind::Text, start: a, end: b });
        }
    };
    while i < bytes.len() {
        if bytes[i] != b'<' {
            i += 1;
            continue;
        }
        let next = bytes.get(i + 1).copied().unwrap_or(0);
        if bytes[i..].starts_with(b"<!--") {
            flush(&mut tokens, text_start, i);
            // `<!-->` and `<!--->` are complete (empty) comments.
            let end = if bytes[i..].starts_with(b"<!-->") {
                i + 5
            } else if bytes[i..].starts_with(b"<!--->") {
                i + 6
            } else {
                find_ci(bytes, i + 4, b"-->").ok_or("닫히지 않은 HTML 주석이 있습니다.")? + 3
            };
            tokens.push(Token { kind: Kind::Opaque, start: i, end });
            i = end;
            text_start = i;
        } else if tainted && bytes[i..].starts_with(b"<![CDATA[") {
            return Err("앞에서 SVG나 MathML 요소 여럿을 한 번에 닫는 태그가 있어, 그 뒤의 CDATA 구간은 브라우저가 어떻게 읽을지 확실하지 않아 앱에서 읽지 않습니다.".into());
        } else if !context.is_empty()
            && (uncertain || !context.last().is_some_and(|c| CDATA_PARENTS.contains(&c.as_str())))
            && bytes[i..].starts_with(b"<![CDATA[") {
            return Err("SVG나 MathML 안의 이 CDATA 구간은 브라우저가 어떻게 읽을지 확실하지 않아 앱에서 읽지 않습니다.".into());
        } else if !context.is_empty() && bytes[i..].starts_with(b"<![CDATA[") {
            // CDATA inside inline SVG or MathML runs to `]]>`; a `>` inside it is not its end.
            // In HTML content the browser reads `<![CDATA[` as a bogus comment ending at the first
            // `>`, which the declaration branch below does the same way.
            flush(&mut tokens, text_start, i);
            let end = find_ci(bytes, i + 9, b"]]>").ok_or("닫히지 않은 CDATA 구간이 있습니다.")? + 3;
            tokens.push(Token { kind: Kind::Opaque, start: i, end });
            i = end;
            text_start = i;
        } else if next == b'!' || next == b'?' {
            flush(&mut tokens, text_start, i);
            let close = bytes[i..].iter().position(|&b| b == b'>').ok_or("닫히지 않은 HTML 선언이 있습니다.")? + i;
            tokens.push(Token { kind: Kind::Opaque, start: i, end: close + 1 });
            i = close + 1;
            text_start = i;
        } else if next == b'/' && bytes.get(i + 2).map_or(false, |b| b.is_ascii_alphabetic()) {
            flush(&mut tokens, text_start, i);
            let (name, _) = tag_name(bytes, i + 2);
            if !context.is_empty() {
                if context.last() == Some(&name) {
                    context.pop();
                } else if context.contains(&name) {
                    // Mismatched nesting: close up to it. With HTML possibly open among the closed
                    // elements, stop trusting CDATA in the page.
                    if uncertain || context.iter().any(|c| INTEGRATION.contains(&c.as_str())) {
                        tainted = true;
                    }
                    while context.pop().is_some_and(|c| c != name) {}
                } else {
                    uncertain = true;
                }
                if context.is_empty() {
                    uncertain = false;
                }
            }
            let close = bytes[i..].iter().position(|&b| b == b'>').ok_or("닫히지 않은 HTML 태그가 있습니다.")? + i;
            tokens.push(Token { kind: Kind::End { name }, start: i, end: close + 1 });
            i = close + 1;
            text_start = i;
        } else if next.is_ascii_alphabetic() {
            flush(&mut tokens, text_start, i);
            let (name, _) = tag_name(bytes, i + 1);
            let (end, self_closing) = start_tag_end(bytes, i + 1).ok_or("닫히지 않은 HTML 태그가 있습니다.")?;
            let breakout = BREAKOUT.contains(&name.as_str())
                && (name != "font" || regex!(r"(?i)\s(color|face|size)\s*=").is_match(&text[i..end]));
            if !context.is_empty() && breakout {
                uncertain = true;
            }
            // Void HTML elements (<br>, <img>) have no end tag, so they are not tracked as open.
            let void = VOID.contains(&name.as_str()) && !FOREIGN.contains(&name.as_str());
            if !self_closing && !void && (!context.is_empty() || FOREIGN.contains(&name.as_str())) {
                context.push(name.clone());
            }
            tokens.push(Token { kind: Kind::Start { name: name.clone(), self_closing }, start: i, end });
            i = end;
            text_start = i;
            // HTML ignores `/>` on these: `<script src=x />` still runs to `</script>`.
            if RAW_TEXT.contains(&name.as_str()) {
                let closing = format!("</{name}");
                let close = find_ci(bytes, i, closing.as_bytes()).ok_or_else(|| format!("닫히지 않은 <{name}> 요소가 있습니다."))?;
                tokens.push(Token { kind: Kind::Opaque, start: i, end: close });
                i = close;
                text_start = i;
            }
        } else {
            // A literal `<` in text.
            i += 1;
        }
    }
    flush(&mut tokens, text_start, bytes.len());
    Ok(tokens)
}

pub(crate) fn classes(tag: &str) -> Vec<String> {
    regex!(r#"(?is)\sclass\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#)
        .captures(tag)
        .and_then(|c| c.get(1).or(c.get(2)).or(c.get(3)))
        .map(|m| m.as_str().split_whitespace().map(String::from).collect())
        .unwrap_or_default()
}

/// Named references the editor decodes. A text node with any other reference stays read-only,
/// because re-encoding it could change what the page shows.
fn named(name: &str) -> Option<char> {
    Some(match name {
        "amp" => '&', "lt" => '<', "gt" => '>', "quot" => '"', "apos" => '\'', "nbsp" => '\u{a0}',
        "middot" => '·', "bull" => '•', "hellip" => '…', "mdash" => '—', "ndash" => '–',
        "lsquo" => '‘', "rsquo" => '’', "ldquo" => '“', "rdquo" => '”', "laquo" => '«', "raquo" => '»',
        "copy" => '©', "reg" => '®', "trade" => '™', "times" => '×', "divide" => '÷', "deg" => '°',
        "plusmn" => '±', "rarr" => '→', "larr" => '←', "uarr" => '↑', "darr" => '↓', "harr" => '↔',
        "rArr" => '⇒', "lArr" => '⇐', "le" => '≤', "ge" => '≥', "ne" => '≠', "check" => '✓',
        "zwj" => '\u{200d}', "zwnj" => '\u{200c}', "ensp" => '\u{2002}', "emsp" => '\u{2003}', "thinsp" => '\u{2009}',
        _ => return None,
    })
}

/// Names the HTML parser reads as references even without a closing `;`.
const LEGACY: [&str; 106] = [
    "AElig", "AMP", "Aacute", "Acirc", "Agrave", "Aring", "Atilde", "Auml", "COPY", "Ccedil", "ETH", "Eacute",
    "Ecirc", "Egrave", "Euml", "GT", "Iacute", "Icirc", "Igrave", "Iuml", "LT", "Ntilde", "Oacute", "Ocirc",
    "Ograve", "Oslash", "Otilde", "Ouml", "QUOT", "REG", "THORN", "Uacute", "Ucirc", "Ugrave", "Uuml", "Yacute",
    "aacute", "acirc", "acute", "aelig", "agrave", "amp", "aring", "atilde", "auml", "brvbar", "ccedil", "cedil",
    "cent", "copy", "curren", "deg", "divide", "eacute", "ecirc", "egrave", "eth", "euml", "frac12", "frac14",
    "frac34", "gt", "iacute", "icirc", "iexcl", "igrave", "iquest", "iuml", "laquo", "lt", "macr", "micro",
    "middot", "nbsp", "not", "ntilde", "oacute", "ocirc", "ograve", "ordf", "ordm", "oslash", "otilde", "ouml",
    "para", "plusmn", "pound", "quot", "raquo", "reg", "sect", "shy", "sup1", "sup2", "sup3", "szlig", "thorn",
    "times", "uacute", "ucirc", "ugrave", "uml", "uuml", "yacute", "yen", "yuml",
];

/// Decode a text node, or None if it holds a reference the editor does not know.
pub fn decode(raw: &str) -> Option<String> {
    let mut out = String::with_capacity(raw.len());
    let mut rest = raw;
    while let Some(at) = rest.find('&') {
        out.push_str(&rest[..at]);
        rest = &rest[at..];
        let m = regex!(r"^&(#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[A-Za-z][A-Za-z0-9]{0,31});").find(rest);
        match m {
            Some(m) => {
                let body = &rest[1..m.end() - 1];
                let ch = if let Some(hex) = body.strip_prefix("#x").or_else(|| body.strip_prefix("#X")) {
                    u32::from_str_radix(hex, 16).ok().and_then(char::from_u32)
                } else if let Some(dec) = body.strip_prefix('#') {
                    dec.parse::<u32>().ok().and_then(char::from_u32)
                } else {
                    named(body)
                };
                // NUL and the C1 range (browsers show Windows-1252 there) are not decoded.
                out.push(ch.filter(|c| *c != '\0' && !('\u{80}'..='\u{9f}').contains(c))?);
                rest = &rest[m.end()..];
            }
            None => {
                // A few names are references even without `;` (`&copy 2026`), as is `&#`.
                let after = &rest[1..];
                if after.starts_with('#') || LEGACY.iter().any(|name| after.starts_with(name)) {
                    return None;
                }
                out.push('&');
                rest = &rest[1..];
            }
        }
    }
    out.push_str(rest);
    Some(out)
}

/// Encode edited text for a text node: the three characters that could start markup or a
/// reference become references; everything else is written as UTF-8.
pub fn encode(text: &str) -> String {
    text.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;")
}

/// One editable text node: its byte range in the page (leading and trailing whitespace
/// excluded, so indentation is kept), the decoded text, and where it sits.
#[derive(Debug, Clone)]
pub struct TextNode {
    pub start: usize,
    pub end: usize,
    pub text: Option<String>,
    /// The node as written, shown for a node the app cannot decode.
    pub raw: String,
    pub label: String,
}

/// A slide: the byte range of its element and its text nodes.
#[derive(Debug, Clone)]
pub struct PageSlide {
    pub start: usize,
    pub end: usize,
    pub nodes: Vec<TextNode>,
}

fn is_slide(tag: &str) -> bool {
    regex!(r#"^<div class="slide(?:\s[^"]*)?"[^>]*\bdata-remarp-id="s(\d+)""#).is_match(tag)
}

/// Find the slides of a built Remarp page and their text nodes, or say why the page cannot be
/// edited safely.
pub fn analyze(text: &str) -> Result<Vec<PageSlide>, String> {
    let tokens = tokenize(text)?;
    let mut slides: Vec<PageSlide> = Vec::new();
    let mut i = 0;
    while i < tokens.len() {
        let token = &tokens[i];
        let tag = &text[token.start..token.end];
        if !(matches!(&token.kind, Kind::Start { name, .. } if name == "div") && is_slide(tag)) {
            i += 1;
            continue;
        }
        let start = token.start;
        let mut depth = 1usize;
        // Open elements inside the slide, for labels and for excluded subtrees (templates, notes).
        let mut stack: Vec<(String, String, bool)> = Vec::new();
        let mut nodes = Vec::new();
        let mut j = i + 1;
        let mut end = None;
        while j < tokens.len() {
            let t = &tokens[j];
            match &t.kind {
                Kind::Start { name, self_closing } => {
                    let tag = &text[t.start..t.end];
                    if name == "div" && is_slide(tag) {
                        return Err("슬라이드 안에 다른 슬라이드가 있습니다.".into());
                    }
                    // HTML ignores `/>` on a div: `<div/>` opens one.
                    if name == "div" {
                        depth += 1;
                    }
                    if !VOID.contains(&name.as_str()) && !self_closing {
                        let cls = classes(tag);
                        let excluded = name == "template"
                            || cls.iter().any(|c| c == "notes" || c.starts_with("notes-"))
                            || stack.last().map_or(false, |s| s.2);
                        // The app's line-break span keeps its element's label, so a row keeps
                        // its name after a saved line break.
                        let label = match (is_breaks_marker(tag), stack.last(), cls.first()) {
                            (true, Some(s), _) => s.1.clone(),
                            (true, None, _) => "div".to_string(),
                            (_, _, Some(c)) => format!("{name}.{c}"),
                            _ => name.clone(),
                        };
                        stack.push((name.clone(), label, excluded));
                    }
                }
                Kind::End { name } => {
                    if name == "div" {
                        depth -= 1;
                        if depth == 0 {
                            end = Some(t.end);
                            break;
                        }
                    }
                    if let Some(at) = stack.iter().rposition(|s| &s.0 == name) {
                        stack.truncate(at);
                    }
                }
                Kind::Text => {
                    let raw = &text[t.start..t.end];
                    let trimmed = raw.trim_matches(|c: char| c.is_ascii_whitespace());
                    if !trimmed.is_empty() && !stack.last().map_or(false, |s| s.2) {
                        let lead = raw.len() - raw.trim_start_matches(|c: char| c.is_ascii_whitespace()).len();
                        let a = t.start + lead;
                        let b = a + trimmed.len();
                        let label = stack.last().map_or_else(|| "div".to_string(), |s| s.1.clone());
                        nodes.push(TextNode { start: a, end: b, text: decode(trimmed), raw: trimmed.to_string(), label });
                    }
                }
                Kind::Opaque => {}
            }
            j += 1;
        }
        let end = end.ok_or("닫히지 않은 슬라이드가 있습니다.")?;
        slides.push(PageSlide { start, end, nodes });
        i = j + 1;
    }
    if slides.is_empty() {
        return Err("편집할 슬라이드를 찾지 못했습니다.".into());
    }
    // The titles and notes come from `htmldeck::html_slides`; both must see the same slides.
    let counted = regex!(r#"<div class="slide(?:\s[^"]*)?"[^>]*\bdata-remarp-id="s(\d+)""#).find_iter(text).count();
    if counted != slides.len() {
        return Err("슬라이드 수를 확인할 수 없습니다. 스크립트 안에 슬라이드 마크업이 있을 수 있습니다.".into());
    }
    Ok(slides)
}

/// The text rows the app shows for each slide.
pub fn texts(slides: &[PageSlide]) -> Vec<Value> {
    slides
        .iter()
        .map(|s| {
            Value::Array(s.nodes.iter().map(|n| json!({
                "text": n.text.clone().unwrap_or_else(|| n.raw.clone()), "editable": n.text.is_some(), "label": n.label,
            })).collect())
        })
        .collect()
}

/// The line ending a node at `start..end` uses: its own breaks, else the end of its line (or of
/// the line before, at the end of the file), else LF.
pub(crate) fn eol(page: &str, start: usize, end: usize) -> &'static str {
    let bytes = page.as_bytes();
    let crlf_at = |n: usize| n > 0 && bytes[n - 1] == b'\r';
    if let Some(n) = bytes[start..end].iter().position(|&b| b == b'\n') {
        return if crlf_at(start + n) { "\r\n" } else { "\n" };
    }
    let around = bytes[end..].iter().position(|&b| b == b'\n').map(|n| end + n)
        .or_else(|| bytes[..start].iter().rposition(|&b| b == b'\n'));
    match around {
        Some(n) if crlf_at(n) => "\r\n",
        _ => "\n",
    }
}

/// The element the app wraps around an edited text whose line breaks must show: only that text,
/// so the page's other text, indentation and styles keep their own white-space rules. `all:unset`
/// keeps the deck's own `span` rules (`.agenda-label span`, ...) from restyling the text: it
/// inherits its element's font and colour as before. `text-wrap-mode:inherit` keeps a `nowrap`
/// element from wrapping; an engine without it falls back to plain `pre-line`.
pub(crate) const BREAKS_OPEN: &str = r#"<span data-remarp-breaks style="all:unset;white-space:pre-line;text-wrap-mode:inherit">"#;
pub(crate) const BREAKS_CLOSE: &str = "</span>";

/// Whether an open tag is the app's line-break span (`BREAKS_OPEN`, however its style was written).
pub(crate) fn is_breaks_marker(tag: &str) -> bool {
    tag.strip_prefix("<span data-remarp-breaks")
        .and_then(|rest| rest.chars().next())
        .map_or(false, |c| c.is_ascii_whitespace() || c == '=' || c == '>' || c == '/')
}

/// The bytes that replace node `start..end` with `new` (decoded text). With `breaks` (the app saw
/// that the node's element collapses line breaks) and a line break in `new`, the text goes into a
/// `BREAKS_OPEN` span, unless the node already sits in one, so the breaks show as typed.
pub(crate) fn replacement(page: &str, start: usize, end: usize, new: &str, breaks: bool) -> String {
    // The node's range excludes its surrounding whitespace, so whitespace may sit between it and
    // the span's tags (a hand-indented file); the stage treats that as inside the span too.
    let ws = |c: char| c.is_ascii_whitespace();
    let before = page[..start].trim_end_matches(ws);
    // The open tag right before the text, however its style was written (another version, by hand).
    let open = before.ends_with('>').then(|| before.rfind('<')).flatten().map(|at| &before[at..]);
    let wrapped = open.map_or(false, is_breaks_marker) && page[end..].trim_start_matches(ws).starts_with(BREAKS_CLOSE);
    // Only a break the edit added asks for the span: a file that wraps its source text across
    // lines inside a collapsing element (soft wraps) keeps them soft when another word changes.
    let added = new.matches('\n').count() > page[start..end].matches('\n').count();
    if breaks && added && !wrapped {
        format!("{BREAKS_OPEN}{}{BREAKS_CLOSE}", encode(new))
    } else {
        encode(new)
    }
}

/// Replace the text nodes of slide `index` named in `edits` (`{"node", "text", "was"}`). Each
/// edit must still match the node's current text (`was`), so an edit made against another
/// version of the page is refused rather than applied to the wrong text.
pub fn apply(page: &str, index: usize, edits: &[Value]) -> Result<String, String> {
    let slides = analyze(page)?;
    let slide = slides.get(index).ok_or("슬라이드를 찾을 수 없습니다.")?;
    let mut changes: HashMap<usize, (String, bool)> = HashMap::new();
    for edit in edits {
        let node = edit["node"].as_u64().ok_or("바꿀 텍스트를 확인하세요.")? as usize;
        // The node's range excludes its surrounding whitespace, which stays as written; so does
        // the edit's. An empty node would vanish from the page and from the list for good.
        let new = edit["text"].as_str().ok_or("바꿀 텍스트를 확인하세요.")?.trim_matches(|c: char| c.is_ascii_whitespace());
        if new.is_empty() {
            return Err("텍스트를 비울 수 없습니다. 빈 칸이 필요하면 다른 글자를 남기세요.".into());
        }
        let target = slide.nodes.get(node).ok_or("바꿀 텍스트를 찾을 수 없습니다.")?;
        let current = target.text.as_ref().ok_or("이 텍스트는 문자 참조 때문에 앱에서 고칠 수 없습니다.")?;
        if edit["was"].as_str() != Some(current.as_str()) {
            return Err("편집하는 동안 슬라이드 텍스트가 바뀌었습니다. 다시 열어 확인하세요.".into());
        }
        if new.contains('\0') {
            return Err("텍스트에 NUL 문자를 넣을 수 없습니다.".into());
        }
        // Line breaks typed into a node follow the node's own (or else its line's) line ending.
        let new = new.replace("\r\n", "\n").replace('\r', "\n");
        let new = if eol(page, target.start, target.end) == "\r\n" { new.replace('\n', "\r\n") } else { new };
        if &new != current {
            changes.insert(node, (new, edit["breaks"].as_bool() == Some(true)));
        }
    }
    let mut out = String::with_capacity(page.len());
    let mut at = 0;
    for (k, node) in slide.nodes.iter().enumerate() {
        if let Some((new, breaks)) = changes.get(&k) {
            out.push_str(&page[at..node.start]);
            out.push_str(&replacement(page, node.start, node.end, new, *breaks));
            at = node.end;
        }
    }
    out.push_str(&page[at..]);
    // The edit changed text only: the page must still have the same slides.
    let check = analyze(&out)?;
    if check.len() != slides.len() {
        return Err("편집 후 슬라이드 구조가 달라졌습니다.".into());
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn page(body: &str) -> String {
        format!("<body><div class=\"slide\" data-remarp-id=\"s0\">\n  {body}\n</div></body>")
    }
    fn edit(page: &str, node: usize, was: &str, text: &str, breaks: bool) -> Result<String, String> {
        apply(page, 0, &[serde_json::json!({"node": node, "text": text, "was": was, "breaks": breaks})])
    }

    #[test]
    fn typed_line_breaks_wrap_only_the_edited_text() {
        let p = page("<p>  Hello <em>deep</em> tail</p>");
        let out = edit(&p, 1, "deep", "one\ntwo <b>", true).unwrap();
        assert_eq!(out, page(&format!("<p>  Hello <em>{BREAKS_OPEN}one\ntwo &lt;b&gt;{BREAKS_CLOSE}</em> tail</p>")));
        // Edited again (more breaks, or none): the span is not doubled, and stays harmlessly.
        let again = edit(&out, 1, "one\ntwo <b>", "one\ntwo\nthree", true).unwrap();
        assert_eq!(again.matches(BREAKS_OPEN).count(), 1);
        let flat = edit(&again, 1, "one\ntwo\nthree", "one two three", true).unwrap();
        assert_eq!(flat, page(&format!("<p>  Hello <em>{BREAKS_OPEN}one two three{BREAKS_CLOSE}</em> tail</p>")));
        // Without the app's flag (an element that keeps breaks, such as <pre>) nothing is wrapped.
        let pre = page("<pre>a</pre>");
        assert_eq!(edit(&pre, 0, "a", "a\nb", false).unwrap(), page("<pre>a\nb</pre>"));
        // No break typed: no span, whatever the flag.
        assert_eq!(edit(&p, 0, "Hello", "Hi", true).unwrap(), page("<p>  Hi <em>deep</em> tail</p>"));
        // The row keeps its element's label after the span is written.
        assert_eq!(analyze(&out).unwrap()[0].nodes[1].label, "em");
        // A hand-indented span is recognised: whitespace between it and the text, no second span.
        let indented = page(&format!("<p><em>{BREAKS_OPEN}\n  one\ntwo\n{BREAKS_CLOSE}</em></p>"));
        let kept = edit(&indented, 0, "one\ntwo", "one\ntwo\nthree", true).unwrap();
        assert_eq!(kept.matches(BREAKS_OPEN).count(), 1);
        // A span written by another version (another style) is recognised too: no nested span.
        let other = page("<p><em><span data-remarp-breaks style=\"white-space:pre-line\">a\nb</span></em></p>");
        let kept = edit(&other, 0, "a\nb", "a\nb\nc", true).unwrap();
        assert_eq!(kept.matches("data-remarp-breaks").count(), 1);
        assert!(!is_breaks_marker("<span data-remarp-breaks-x>") && is_breaks_marker("<span data-remarp-breaks>"));
        // Text directly in the slide keeps the slide's fallback label after the span is written.
        let bare = page("loose");
        let wrapped = edit(&bare, 0, "loose", "lo\nose", true).unwrap();
        assert_eq!(analyze(&wrapped).unwrap()[0].nodes[0].label, "div");
        // Source text soft-wrapped across lines: another word changing adds no span (the wrap
        // stays soft); a break the user adds does.
        let soft = page("<p>Hello\n  world</p>");
        assert_eq!(edit(&soft, 0, "Hello\n  world", "Hi\n  world", true).unwrap(), page("<p>Hi\n  world</p>"));
        let added = edit(&soft, 0, "Hello\n  world", "Hello\n  world\nagain", true).unwrap();
        assert_eq!(added, page(&format!("<p>{BREAKS_OPEN}Hello\n  world\nagain{BREAKS_CLOSE}</p>")));
    }

    #[test]
    fn decodes_known_and_refuses_unknown_references() {
        assert_eq!(decode("a &amp; b &lt;c&gt; &#8594; &#x2192; &nbsp;").as_deref(), Some("a & b <c> → → \u{a0}"));
        assert_eq!(decode("Q&A").as_deref(), Some("Q&A"));
        assert_eq!(decode("&copy 2026"), None);
        assert_eq!(decode("A & B").as_deref(), Some("A & B"));
        assert_eq!(decode("&unknownthing;"), None);
        assert_eq!(decode("&#150;"), None);
    }

    #[test]
    fn empty_comments_close_themselves() {
        let page = r#"<div class="slide" data-remarp-id="s0"><p>a<!-->b<!--->c</p></div>"#;
        let texts: Vec<_> = analyze(page).unwrap()[0].nodes.iter().map(|n| n.text.clone().unwrap()).collect();
        assert_eq!(texts, ["a", "b", "c"]);
    }

    #[test]
    fn cdata_runs_to_its_close_only_in_svg_or_math() {
        let texts = |page: &str| -> Vec<String> {
            analyze(page).unwrap()[0].nodes.iter().map(|n| n.text.clone().unwrap()).collect()
        };
        // Inside <svg> and <math> a `>` does not end the section; text after the element is text again.
        for (open, close) in [("<svg><text>", "</text></svg>"), ("<svg><g>", "</g></svg>"), ("<math>", "</math>")] {
            let page = format!(r#"<div class="slide" data-remarp-id="s0"><p>a{open}<![CDATA[x > y <b>z</b>]]>{close}b</p></div>"#);
            assert_eq!(texts(&page), ["a", "b"], "{open}");
        }
        // A self-closing <svg/> opens no foreign content.
        let page = r#"<div class="slide" data-remarp-id="s0"><p>a<svg/><![CDATA[x > y]]></p></div>"#;
        assert_eq!(texts(page), ["a", "y]]>"]);
        // In HTML content, after </svg>, it ends at the first `>` as in a browser.
        let page = r#"<div class="slide" data-remarp-id="s0"><p>a<svg></svg><![CDATA[x > y]]></p></div>"#;
        assert_eq!(texts(page), ["a", "y]]>"]);
        // Where a browser's reading is uncertain a CDATA is refused: under <foreignObject> and other
        // integration points, and after a breakout tag such as <p> in <svg>.
        let refused = "SVG나 MathML 안의 이 CDATA 구간은 브라우저가 어떻게 읽을지 확실하지 않아 앱에서 읽지 않습니다.";
        for inner in ["<foreignObject><div><![CDATA[x > y]]></div></foreignObject>", "<p>c</p><![CDATA[x > y]]>",
                      "<foreignObject><![CDATA[x > y]]></foreignObject>",
                      "<desc><abbr><![CDATA[x > y]]></abbr></desc>", "<math><mtext><![CDATA[x > y]]></mtext></math>"] {
            let page = format!(r#"<div class="slide" data-remarp-id="s0"><p>a<svg>{inner}</svg>b</p></div>"#);
            assert_eq!(analyze(&page).unwrap_err(), refused, "{inner}");
        }
        // An end tag closing several foreign elements at once (a browser may close them, or ignore
        // it when an HTML element is open) leaves any later CDATA in the page refused.
        for page in [r#"<div class="slide" data-remarp-id="s0"><p>a<svg><foreignObject><div></svg></div><![CDATA[x > y]]></p></div>"#,
                     r#"<div class="slide" data-remarp-id="s0"><p>a<svg><desc><g></desc><![CDATA[x > y]]></svg></p></div>"#,
                     r#"<div class="slide" data-remarp-id="s0"><p>a<svg><p>c<g></svg><![CDATA[x > y]]></p></div>"#] {
            assert!(analyze(page).unwrap_err().starts_with("앞에서 SVG나 MathML 요소 여럿을 한 번에 닫는 태그가 있어"), "{page}");
        }
        // Without HTML open, an end tag closing several foreign elements closes up to its element,
        // as in a browser: a CDATA directly in <svg> after it is a section, after </svg> a comment.
        let page = r#"<div class="slide" data-remarp-id="s0"><p>a<svg><g><text></g><![CDATA[x > y]]></svg>b</p></div>"#;
        assert_eq!(texts(page), ["a", "b"]);
        let page = r#"<div class="slide" data-remarp-id="s0"><p>a<svg><math></svg><![CDATA[x > y]]></p></div>"#;
        assert_eq!(texts(page), ["a", "y]]>"]);
        // A void element under <foreignObject> is not left open: the page stays well formed.
        let page = r#"<div class="slide" data-remarp-id="s0"><p>a<svg><foreignObject><div>c<br>d</div></foreignObject></svg><![CDATA[x > y]]></p></div>"#;
        assert_eq!(texts(page), ["a", "c", "d", "y]]>"]);
        // A plain <font> does not end foreign content; one with color, face or size does.
        let page = r#"<div class="slide" data-remarp-id="s0"><p>a<svg><font><![CDATA[x > y]]></font></svg>b</p></div>"#;
        assert_eq!(analyze(page).unwrap_err(), refused, "a CDATA in a <font> is not in a plain SVG container");
        let page = r#"<div class="slide" data-remarp-id="s0"><p>a<svg><font></font><![CDATA[x > y]]></svg>b</p></div>"#;
        assert_eq!(texts(page), ["a", "b"]);
        let page = r#"<div class="slide" data-remarp-id="s0"><p>a<svg><font color="red"></font><![CDATA[x > y]]></svg>b</p></div>"#;
        assert_eq!(analyze(page).unwrap_err(), refused);
        // After the foreign element closes, HTML rules apply again.
        let page = r#"<div class="slide" data-remarp-id="s0"><p>a<svg><p>c</p></svg><![CDATA[x > y]]></p></div>"#;
        assert_eq!(texts(page), ["a", "c", "y]]>"]);
        // HTML inside an <svg> makes the rest of that <svg> uncertain, even after </foreignObject>;
        // without a CDATA the page reads as usual.
        let page = r#"<div class="slide" data-remarp-id="s0"><p>a<svg><foreignObject><div>c</div></foreignObject><![CDATA[q > r]]></svg>b</p></div>"#;
        assert_eq!(analyze(page).unwrap_err(), refused);
        let page = r#"<div class="slide" data-remarp-id="s0"><p>a<svg><foreignObject><div>c</div></foreignObject></svg>b</p></div>"#;
        assert_eq!(texts(page), ["a", "c", "b"]);
        let unclosed = r#"<div class="slide" data-remarp-id="s0"><p>a<svg><![CDATA[x > y</svg></p></div>"#;
        assert_eq!(analyze(unclosed).unwrap_err(), "닫히지 않은 CDATA 구간이 있습니다.");
    }

    #[test]
    fn quoted_greater_than_does_not_end_a_tag() {
        let page = r#"<div class="slide" data-remarp-id="s0"><p title="a > b">x</p></div>"#;
        let s = analyze(page).unwrap();
        assert_eq!(s[0].nodes.len(), 1);
        assert_eq!(s[0].nodes[0].text.as_deref(), Some("x"));
    }
}
