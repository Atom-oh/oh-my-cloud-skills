//! Edit the text of an HTML page Remarp did not build (a deck or a scrolling page written by
//! hand or by an AI tool) in place. The page stays the original: no theme, no conversion. Only
//! the bytes of the text nodes the user changed are replaced, as for a built Remarp page
//! (`htmledit`), so markup, CSS, scripts, layout, images and animations keep every byte.
//!
//! Such a page has no slide markup the core can rely on: its slides are whatever the adapter
//! (app/compat.js) finds in WebKit, and its scripts may write text of their own. So the core
//! lists the page's static text nodes (outside scripts, styles, templates, SVG, MathML, notes
//! and attributes) and aligns them, in document order, with the text nodes WebKit shows, each
//! tagged with its slide and with whether a script changed it while the page moved. Only a node
//! found in both, left alone by the scripts and placed with certainty is editable; every other
//! row is listed read-only with the reason.
use std::collections::HashMap;

use serde_json::{json, Value};

use crate::htmledit::{self, Kind, RAW_TEXT, VOID};

/// Subtrees whose text is never edited: template content, foreign markup (SVG and MathML,
/// where CDATA and other parsing rules apply), and speaker notes.
const EXCLUDED: [&str; 3] = ["template", "svg", "math"];

pub const DYNAMIC: &str = "스크립트가 바꾸는 텍스트라 파일에 쓸 수 없습니다.";
pub const GENERATED: &str = "스크립트가 만든 텍스트라 파일에 없습니다.";
pub const AMBIGUOUS: &str = "같은 텍스트가 여러 곳에 있고 그중 일부를 스크립트가 바꿔 위치를 확정할 수 없습니다.";
pub const HIDDEN: &str = "페이지가 이 텍스트를 보여 주지 않습니다(스크립트가 지우거나 바꿈).";
pub const REFERENCE: &str = "문자 참조 때문에 앱에서 고칠 수 없습니다.";

/// One static text node of the page: its byte range (surrounding ASCII whitespace excluded, so
/// indentation stays), the decoded text (None for a reference the app cannot write back), the
/// text as written, and the element it sits in.
#[derive(Debug, Clone)]
pub struct Node {
    pub start: usize,
    pub end: usize,
    pub text: Option<String>,
    pub raw: String,
    pub label: String,
}

fn ascii_trim(s: &str) -> &str {
    s.trim_matches(|c: char| matches!(c, '\t' | '\n' | '\u{c}' | '\r' | ' '))
}

/// The page's static text nodes in document order, from its `<body>` on (from the start when
/// it has no body tag).
pub fn nodes(page: &str) -> Result<Vec<Node>, String> {
    let tokens = htmledit::tokenize(page)?;
    let body = tokens.iter().position(|t| matches!(&t.kind, Kind::Start { name, .. } if name == "body"));
    let mut stack: Vec<(String, String, bool)> = Vec::new();
    let mut out = Vec::new();
    for t in &tokens[body.map_or(0, |b| b + 1)..] {
        match &t.kind {
            Kind::Start { name, self_closing } => {
                let inside = stack.last().map_or(false, |s| s.2);
                // HTML ignores `/>` on its own elements. Foreign content honours it, so a
                // self-closed `svg` or `math` root is closed. Inside an excluded subtree (SVG,
                // MathML, a template, notes) a self-closed element is also taken as closed, so it
                // never leaves the subtree open; nothing in that subtree is listed either way.
                let foreign_root = matches!(name.as_str(), "svg" | "math");
                if VOID.contains(&name.as_str()) || (*self_closing && (inside || foreign_root)) {
                    continue;
                }
                let tag = &page[t.start..t.end];
                let cls = htmledit::classes(tag);
                let excluded = inside
                    || EXCLUDED.contains(&name.as_str())
                    || RAW_TEXT.contains(&name.as_str())
                    || cls.iter().any(|c| c == "notes" || c.starts_with("notes-"));
                // The app's line-break span keeps its element's label (see htmledit).
                let label = match (htmledit::is_breaks_marker(tag), stack.last(), cls.first()) {
                    (true, Some(s), _) => s.1.clone(),
                    (true, None, _) => "body".to_string(),
                    (_, _, Some(c)) => format!("{name}.{c}"),
                    _ => name.clone(),
                };
                stack.push((name.clone(), label, excluded));
            }
            Kind::End { name } => {
                if let Some(at) = stack.iter().rposition(|s| &s.0 == name) {
                    stack.truncate(at);
                }
            }
            Kind::Text => {
                let raw = &page[t.start..t.end];
                let trimmed = ascii_trim(raw);
                if trimmed.is_empty() || stack.last().map_or(false, |s| s.2) {
                    continue;
                }
                let lead = raw.len() - raw.trim_start_matches(|c: char| matches!(c, '\t' | '\n' | '\u{c}' | '\r' | ' ')).len();
                let start = t.start + lead;
                let label = stack.last().map_or_else(|| "body".to_string(), |s| s.1.clone());
                out.push(Node { start, end: start + trimmed.len(), text: htmledit::decode(trimmed), raw: trimmed.to_string(), label });
            }
            Kind::Opaque => {}
        }
    }
    Ok(out)
}

/// How a node's text compares with what WebKit shows: the parser turns CR and CRLF into LF.
fn key(text: &str) -> String {
    text.replace("\r\n", "\n").replace('\r', "\n")
}

/// A text node WebKit showed while the page was probed.
#[derive(Debug, Clone)]
pub struct Shown {
    /// The slide it sat in, or None outside every slide.
    pub slide: Option<usize>,
    pub text: String,
    /// A script changed or removed it while the page moved.
    pub dynamic: bool,
}

pub fn shown_from(value: &Value) -> Vec<Shown> {
    value.as_array().map(|rows| rows.iter().map(|r| Shown {
        slide: r["slide"].as_i64().filter(|s| *s >= 0).map(|s| s as usize),
        text: r["text"].as_str().unwrap_or("").to_string(),
        dynamic: r["dynamic"].as_bool() == Some(true),
    }).collect()).unwrap_or_default()
}

/// The longest common subsequence of the two key lists, as matched index pairs in order.
fn common(a: &[String], b: &[String]) -> Vec<(usize, usize)> {
    let (n, m) = (a.len(), b.len());
    // Common head and tail first: most of a page matches as it is.
    let mut head = 0;
    while head < n && head < m && a[head] == b[head] {
        head += 1;
    }
    let mut tail = 0;
    while tail < n - head && tail < m - head && a[n - 1 - tail] == b[m - 1 - tail] {
        tail += 1;
    }
    let (a_mid, b_mid) = (&a[head..n - tail], &b[head..m - tail]);
    let mut pairs: Vec<(usize, usize)> = (0..head).map(|i| (i, i)).collect();
    let (p, q) = (a_mid.len(), b_mid.len());
    if p > 0 && q > 0 {
        if p.saturating_mul(q) <= 12_000_000 {
            let w = q + 1;
            let mut table = vec![0u16; (p + 1) * w];
            for i in (0..p).rev() {
                for j in (0..q).rev() {
                    table[i * w + j] = if a_mid[i] == b_mid[j] {
                        table[(i + 1) * w + j + 1].saturating_add(1)
                    } else {
                        table[(i + 1) * w + j].max(table[i * w + j + 1])
                    };
                }
            }
            let (mut i, mut j) = (0, 0);
            while i < p && j < q {
                if a_mid[i] == b_mid[j] {
                    pairs.push((head + i, head + j));
                    i += 1;
                    j += 1;
                } else if table[(i + 1) * w + j] >= table[i * w + j + 1] {
                    i += 1;
                } else {
                    j += 1;
                }
            }
        } else {
            // A very large page: match in order, looking a bounded distance ahead.
            let mut j = 0;
            for (i, k) in a_mid.iter().enumerate() {
                if let Some(off) = b_mid[j..].iter().take(400).position(|x| x == k) {
                    pairs.push((head + i, head + j + off));
                    j += off + 1;
                }
            }
        }
    }
    pairs.extend((0..tail).map(|t| (n - tail + t, m - tail + t)));
    pairs
}

/// One row of a slide's text list: a static node (`node`) or text only a script made.
#[derive(Debug, Clone, PartialEq)]
pub enum Row {
    Node { node: usize, editable: bool, reason: String },
    Generated { text: String },
}

/// The page's slides as text rows, and the number of static nodes listed outside every slide.
#[derive(Debug, Clone)]
pub struct Layout {
    pub slides: Vec<Vec<Row>>,
    pub outside: usize,
    pub nodes: usize,
}

impl Layout {
    pub fn editable(&self) -> usize {
        self.slides.iter().flatten().filter(|r| matches!(r, Row::Node { editable: true, .. })).count()
    }

    pub fn to_json(&self) -> Value {
        json!({
            "nodes": self.nodes,
            "slides": self.slides.iter().map(|rows| rows.iter().map(|r| match r {
                Row::Node { node, editable, reason } => json!({"n": node, "e": editable, "r": reason}),
                Row::Generated { text } => json!({"t": text, "r": GENERATED}),
            }).collect::<Vec<_>>()).collect::<Vec<_>>(),
        })
    }

    pub fn from_json(value: &Value) -> Result<Layout, String> {
        let bad = || "작업본의 편집 정보를 읽지 못했습니다. 원본에서 새로고침하세요.".to_string();
        let slides = value["slides"].as_array().ok_or_else(bad)?.iter().map(|rows| {
            rows.as_array().ok_or_else(bad)?.iter().map(|r| Ok(match r["n"].as_u64() {
                Some(n) => Row::Node { node: n as usize, editable: r["e"].as_bool() == Some(true), reason: r["r"].as_str().unwrap_or("").to_string() },
                None => Row::Generated { text: r["t"].as_str().unwrap_or("").to_string() },
            })).collect::<Result<Vec<_>, String>>()
        }).collect::<Result<Vec<_>, String>>()?;
        let nodes = value["nodes"].as_u64().ok_or_else(bad)? as usize;
        // Every row names a node of the page; `apply` checks the page still has `nodes` nodes.
        if slides.iter().flatten().any(|r| matches!(r, Row::Node { node, .. } if *node >= nodes)) {
            return Err(bad());
        }
        Ok(Layout { slides, outside: 0, nodes })
    }
}

/// Place the static nodes in `count` slides by aligning them with what WebKit showed.
pub fn align(nodes: &[Node], shown: &[Shown], count: usize) -> Layout {
    let a: Vec<String> = nodes.iter().map(|n| n.text.as_deref().map(key).unwrap_or_else(|| format!("\u{0}{}", n.raw))).collect();
    let b: Vec<String> = shown.iter().map(|s| key(&s.text)).collect();
    let pairs = common(&a, &b);
    // A text written more than once is placed only when the page shows it as often, unchanged.
    let mut in_file: HashMap<&str, usize> = HashMap::new();
    for k in &a {
        *in_file.entry(k.as_str()).or_default() += 1;
    }
    let mut on_screen: HashMap<&str, (usize, bool)> = HashMap::new();
    for (k, s) in b.iter().zip(shown) {
        let e = on_screen.entry(k.as_str()).or_default();
        e.0 += 1;
        e.1 |= s.dynamic;
    }
    let mut slides: Vec<Vec<Row>> = vec![Vec::new(); count];
    let mut outside = 0;
    let slide_of = |j: usize| shown[j].slide.filter(|s| *s < count);
    // Walk the alignment: matched pairs, then nodes only in the file and text only on screen.
    let (mut i, mut j) = (0, 0);
    let mut pending: Vec<usize> = Vec::new(); // file-only nodes waiting for their neighbours
    let mut last: Option<Option<usize>> = None; // the slide of the previous matched pair
    let place_pending = |pending: &mut Vec<usize>, before: Option<Option<usize>>, after: Option<Option<usize>>,
                             slides: &mut Vec<Vec<Row>>, outside: &mut usize| {
        for node in pending.drain(..) {
            // Between two matched nodes on slides it belongs to the slide before (at a boundary
            // too, so text a script removed there is listed); read-only either way. Before the
            // first match or after the last it is outside the slides (menus, footers).
            match (before, after) {
                (Some(Some(x)), Some(Some(_))) => {
                    let reason = if nodes[node].text.is_none() { REFERENCE } else { HIDDEN };
                    slides[x].push(Row::Node { node, editable: false, reason: reason.into() });
                }
                _ => *outside += 1,
            }
        }
    };
    for &(pi, pj) in pairs.iter().chain(std::iter::once(&(nodes.len(), shown.len()))) {
        while i < pi {
            pending.push(i);
            i += 1;
        }
        // A node with a reference the app cannot decode never matches its shown text; between
        // the same matched neighbours it pairs, in order, with text found only on screen. It is
        // listed read-only as a reference, in place of a row that claims a script made it.
        let mut undecodable = pending.iter().copied().filter(|&n| nodes[n].text.is_none()).collect::<Vec<_>>().into_iter();
        // Text found only on screen is listed after the gap's file rows, in screen order.
        let mut generated: Vec<(usize, Row)> = Vec::new();
        while j < pj {
            match (undecodable.next(), slide_of(j)) {
                (Some(node), Some(s)) => {
                    pending.retain(|&p| p != node);
                    slides[s].push(Row::Node { node, editable: false, reason: REFERENCE.into() });
                }
                (Some(node), None) => {
                    pending.retain(|&p| p != node);
                    outside += 1;
                }
                (None, Some(s)) => generated.push((s, Row::Generated { text: shown[j].text.clone() })),
                (None, None) => {}
            }
            j += 1;
        }
        let here = if pi == nodes.len() { None } else { Some(slide_of(pj)) };
        place_pending(&mut pending, last, here, &mut slides, &mut outside);
        for (s, row) in generated {
            slides[s].push(row);
        }
        let Some(here) = here else { break };
        let node = &nodes[pi];
        let k = a[pi].as_str();
        let (seen, dynamic) = on_screen.get(k).copied().unwrap_or((0, false));
        let reason = if node.text.is_none() {
            REFERENCE
        } else if shown[pj].dynamic {
            DYNAMIC
        } else if (in_file[k] > 1 || seen > 1) && (in_file[k] != seen || dynamic) {
            AMBIGUOUS
        } else {
            ""
        };
        match here {
            Some(s) => slides[s].push(Row::Node { node: pi, editable: reason.is_empty(), reason: reason.into() }),
            None => outside += 1,
        }
        last = Some(here);
        i += 1;
        j += 1;
    }
    Layout { slides, outside, nodes: nodes.len() }
}

/// The text rows the app shows for each slide.
pub fn texts(layout: &Layout, nodes: &[Node]) -> Vec<Value> {
    layout.slides.iter().map(|rows| Value::Array(rows.iter().map(|r| match r {
        Row::Node { node, editable, reason } => {
            let n = &nodes[*node];
            json!({"text": n.text.clone().unwrap_or_else(|| n.raw.clone()), "editable": *editable && n.text.is_some(),
                   "label": n.label, "reason": reason})
        }
        Row::Generated { text } => json!({"text": text, "editable": false, "label": "스크립트", "reason": GENERATED}),
    }).collect())).collect()
}

/// Replace text rows of slide `index` (`{"node": row, "text", "was"}`, `node` counting the
/// slide's rows). Each edit must still match the node's current text, the row must be
/// editable, and the page must keep the same static nodes, every other one byte for byte.
pub fn apply(page: &str, layout: &Layout, index: usize, edits: &[Value]) -> Result<String, String> {
    let list = nodes(page)?;
    if list.len() != layout.nodes {
        return Err("작업본의 텍스트 목록이 페이지와 맞지 않습니다. 원본에서 새로고침하세요.".into());
    }
    let rows = layout.slides.get(index).ok_or("슬라이드를 찾을 수 없습니다.")?;
    let mut changes: HashMap<usize, String> = HashMap::new();
    let mut breaks: HashMap<usize, bool> = HashMap::new();
    for edit in edits {
        let row = edit["node"].as_u64().ok_or("바꿀 텍스트를 확인하세요.")? as usize;
        let new = ascii_trim(edit["text"].as_str().ok_or("바꿀 텍스트를 확인하세요.")?);
        let node = match rows.get(row).ok_or("바꿀 텍스트를 찾을 수 없습니다.")? {
            Row::Node { node, editable: true, .. } => *node,
            Row::Node { reason, .. } => return Err(format!("이 텍스트는 고칠 수 없습니다. {reason}")),
            Row::Generated { .. } => return Err(format!("이 텍스트는 고칠 수 없습니다. {GENERATED}")),
        };
        let target = list.get(node).ok_or("작업본의 편집 정보를 읽지 못했습니다. 원본에서 새로고침하세요.")?;
        let current = target.text.as_ref().ok_or(REFERENCE)?;
        if edit["was"].as_str() != Some(current.as_str()) {
            return Err("편집하는 동안 슬라이드 텍스트가 바뀌었습니다. 다시 열어 확인하세요.".into());
        }
        if new.is_empty() {
            return Err("텍스트를 비울 수 없습니다. 빈 칸이 필요하면 다른 글자를 남기세요.".into());
        }
        if new.contains('\0') {
            return Err("텍스트에 NUL 문자를 넣을 수 없습니다.".into());
        }
        let new = new.replace("\r\n", "\n").replace('\r', "\n");
        let new = if htmledit::eol(page, target.start, target.end) == "\r\n" { new.replace('\n', "\r\n") } else { new };
        if &new != current {
            changes.insert(node, new);
            breaks.insert(node, edit["breaks"].as_bool() == Some(true));
        }
    }
    if changes.is_empty() {
        return Ok(page.to_string());
    }
    let mut order: Vec<usize> = changes.keys().copied().collect();
    order.sort_unstable();
    let mut out = String::with_capacity(page.len());
    let mut at = 0;
    for k in &order {
        out.push_str(&page[at..list[*k].start]);
        out.push_str(&htmledit::replacement(page, list[*k].start, list[*k].end, &changes[k], breaks[k]));
        at = list[*k].end;
    }
    out.push_str(&page[at..]);
    // The edit changed text only: the same nodes, the untouched ones exactly as written.
    let check = nodes(&out)?;
    let same = check.len() == list.len()
        && check.iter().zip(&list).enumerate().all(|(k, (after, before))| match changes.get(&k) {
            Some(new) => after.text.as_deref() == Some(new.as_str()),
            None => after.raw == before.raw && after.label == before.label,
        });
    if !same {
        return Err("편집 후 페이지 구조가 달라졌습니다. 이 텍스트는 고칠 수 없습니다.".into());
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn shown(rows: &[(i64, &str, bool)]) -> Vec<Shown> {
        rows.iter().map(|(s, t, d)| Shown { slide: (*s >= 0).then_some(*s as usize), text: t.to_string(), dynamic: *d }).collect()
    }

    #[test]
    fn typed_line_breaks_wrap_only_the_edited_row() {
        let page = "<body><section><h2>One</h2><p>Same <b>bold</b></p></section><section><p>Two</p></section></body>";
        let list = nodes(page).unwrap();
        let layout = align(&list, &shown(&[(0, "One", false), (0, "Same", false), (0, "bold", false), (1, "Two", false)]), 2);
        let out = apply(page, &layout, 0, &[serde_json::json!({"node": 2, "text": "bo\nld", "was": "bold", "breaks": true})]).unwrap();
        assert_eq!(out, page.replace("<b>bold</b>", &format!("<b>{}bo\nld{}</b>", htmledit::BREAKS_OPEN, htmledit::BREAKS_CLOSE)));
        let again = apply(&out, &layout, 0, &[serde_json::json!({"node": 2, "text": "bold", "was": "bo\nld", "breaks": true})]).unwrap();
        assert_eq!(again.matches(htmledit::BREAKS_OPEN).count(), 1, "the span is kept, not doubled");
        assert_eq!(nodes(&out).unwrap()[2].label, "b", "the row keeps its element's label");
    }

    #[test]
    fn lists_body_text_outside_scripts_svg_and_notes() {
        let page = "<html><head><title>T</title><style>p{}</style></head><body>\n  <h1>A &amp; B</h1>\
            <script>var x='<p>no</p>'</script><svg><text>no</text></svg><template><p>no</p></template>\
            <aside class=\"notes\">no</aside><p title=\"attr\">c<b>d</b></p></body></html>";
        let texts: Vec<_> = nodes(page).unwrap().into_iter().map(|n| n.text.unwrap()).collect();
        assert_eq!(texts, ["A & B", "c", "d"]);
    }

    #[test]
    fn script_text_and_duplicates_are_read_only() {
        let page = "<body><section><h2>One</h2><p>Same</p><span class=c>1 / 2</span></section>\
            <section><h2>Two</h2><p>Same</p></section></body>";
        let list = nodes(page).unwrap();
        let screen = shown(&[(0, "One", false), (0, "Same", false), (0, "1 / 2", true), (0, "made", false),
                             (1, "Two", false), (1, "Same", false)]);
        let layout = align(&list, &screen, 2);
        let rows = texts(&layout, &list);
        let editable: Vec<bool> = rows[0].as_array().unwrap().iter().map(|r| r["editable"].as_bool().unwrap()).collect();
        assert_eq!(editable, [true, true, false, false]);
        assert_eq!(rows[0][2]["reason"], DYNAMIC);
        assert_eq!(rows[0][3]["reason"], GENERATED);
        assert_eq!(rows[1][1]["editable"], true);
    }

    #[test]
    fn an_undecodable_reference_is_listed_as_one() {
        let page = "<body><div><h2>Caf&eacute;</h2><p>Menu</p></div><footer>&copy 2026 Team</footer></body>";
        let list = nodes(page).unwrap();
        let screen = shown(&[(0, "Café", false), (0, "Menu", false), (-1, "© 2026 Team", false)]);
        let layout = align(&list, &screen, 1);
        let rows = texts(&layout, &list);
        assert_eq!(rows[0][0]["text"], "Caf&eacute;");
        assert_eq!((rows[0][0]["editable"].as_bool(), rows[0][0]["reason"].as_str()), (Some(false), Some(REFERENCE)));
        assert_eq!(rows[0][1]["editable"], true);
        assert_eq!(rows[0].as_array().unwrap().len(), 2, "no row claims a script made the reference text");
        assert_eq!(layout.outside, 1, "the footer counts once, outside the slides");
    }

    #[test]
    fn a_corrupt_layout_is_an_error_not_a_panic() {
        let page = "<body><p>a</p></body>";
        let layout = Layout { slides: vec![vec![Row::Node { node: 9, editable: true, reason: String::new() }]], outside: 0, nodes: 1 };
        assert!(apply(page, &layout, 0, &[json!({"node": 0, "text": "b", "was": "a"})]).is_err());
        assert!(Layout::from_json(&layout.to_json()).is_err(), "a stored row past the page's nodes is refused");
    }

    #[test]
    fn a_self_closed_svg_root_does_not_hide_later_text() {
        let page = "<body><p>Before</p><svg viewBox=\"0 0 1 1\"/><math/><p>After</p></body>";
        let texts: Vec<_> = nodes(page).unwrap().into_iter().map(|n| n.text.unwrap()).collect();
        assert_eq!(texts, ["Before", "After"]);
    }

    #[test]
    fn a_gap_lists_file_rows_before_screen_only_rows() {
        let page = "<body><section><h2>Clock</h2><span>--:--</span><p>End</p></section></body>";
        let list = nodes(page).unwrap();
        let screen = shown(&[(0, "Clock", false), (0, "12:00", true), (0, "End", false)]);
        let rows = texts(&align(&list, &screen, 1), &list);
        let order: Vec<_> = rows[0].as_array().unwrap().iter().map(|r| r["text"].as_str().unwrap().to_string()).collect();
        assert_eq!(order, ["Clock", "--:--", "12:00", "End"]);
        assert_eq!(rows[0][1]["reason"], HIDDEN);
        assert_eq!(rows[0][2]["reason"], GENERATED);
    }

    #[test]
    fn removed_text_at_a_slide_boundary_is_listed_on_the_slide_before() {
        let page = "<body><section><h2>One</h2><p>Gone</p></section><section><h2>Two</h2></section></body>";
        let list = nodes(page).unwrap();
        let screen = shown(&[(0, "One", false), (1, "Two", false)]);
        let layout = align(&list, &screen, 2);
        let rows = texts(&layout, &list);
        assert_eq!(rows[0][1]["text"], "Gone");
        assert_eq!(rows[0][1]["reason"], HIDDEN);
        assert_eq!(layout.outside, 0);
    }
}
