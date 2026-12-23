//! Built Remarp HTML: find its source, or read titles and notes from the page itself.
use std::path::Path;
use std::sync::OnceLock;

use regex::Regex;
use serde_json::{json, Value};

use crate::build::{fetched_files, html_attributes, page_references, resource_files, strip_remote_font_links, strip_remote_imports, unescape_html, with_policy,
                   Files, Skipped};
use crate::htmledit::start_tag_end;

macro_rules! regex {
    ($pattern:expr) => {{
        static CELL: OnceLock<Regex> = OnceLock::new();
        CELL.get_or_init(|| Regex::new($pattern).expect("valid pattern"))
    }};
}

pub const NOT_REMARP: &str = "Remarp로 만든 HTML이 아닙니다. Remarp 원본(.md)이나 빌드한 Remarp HTML을 선택하세요.";

pub fn is_v1(text: &str) -> bool {
    regex!(r#"(?i)<html\b[^>]*\bdata-rp-format\s*=\s*["']?1\b"#).is_match(text)
}

pub fn is_remarp_html(text: &str) -> bool {
    regex!(r#"<meta name="generator" content="remarp""#).is_match(text)
}

/// The `remarp-source` file name the compiler wrote into the page, if any.
pub fn source_name(text: &str) -> Option<String> {
    regex!(r#"<meta name="remarp-source" content="([^"/\\]+\.md)""#).captures(text).map(|c| c[1].to_string())
}

/// A project build writes beside its sources; a single-file build defaults to <source dir>/slides.
pub fn find_source(html: &Path, name: &str) -> Option<std::path::PathBuf> {
    let dir = html.parent()?;
    // A name that resolves to an HTML file would import that page again, possibly forever.
    let is_page = |p: &Path| p.canonicalize().ok().and_then(|c| c.extension().map(|e| e.to_ascii_lowercase()))
        .map_or(false, |e| e == "html" || e == "htm");
    [Some(dir), dir.parent()].into_iter().flatten().map(|d| d.join(name)).find(|p| p.is_file() && !is_page(p))
}

/// Titles and the compiler's 1-based `presenterNotes` of a built deck.
pub fn html_slides(text: &str) -> Result<Value, String> {
    let starts: Vec<regex::Match> = regex!(r#"<div class="slide(?:\s[^"]*)?"[^>]*\bdata-remarp-id="s(\d+)""#).find_iter(text).collect();
    if starts.is_empty() {
        return Err("발표할 슬라이드가 없습니다.".into());
    }
    let mut notes = std::collections::HashMap::new();
    if let Some(block) = regex!(r"(?s)const presenterNotes = \{(.*?)\n\s*\};").captures(text) {
        for c in regex!(r#"(?m)^\s*(\d+):\s*("(?:[^"\\]|\\.)*")\s*,?\s*$"#).captures_iter(&block[1]) {
            if let (Ok(n), Ok(Value::String(note))) = (c[1].parse::<usize>(), serde_json::from_str(&c[2])) {
                notes.insert(n.saturating_sub(1), note);
            }
        }
    }
    let mut slides = Vec::new();
    for (i, start) in starts.iter().enumerate() {
        let end = starts.get(i + 1).map_or(text.len(), |m| m.start());
        let title = regex!(r"(?s)<h[1-3]\b[^>]*>(.*?)</h[1-3]>")
            .captures(&text[start.end()..end])
            .map(|c| unescape_html(&regex!(r"<[^>]+>").replace_all(&c[1], "")).trim().to_string())
            .filter(|t| !t.is_empty())
            .unwrap_or_else(|| format!("슬라이드 {}", i + 1));
        let tag = &text[start.start()..start_tag_end(text.as_bytes(), start.start() + 1).map_or(start.end(), |(end, _)| end)];
        let hidden = html_attributes(&tag["<div".len()..]).get("data-hidden").is_some_and(|v| v == "true");
        let note = notes.get(&i).map(|n: &String| n.trim().to_string()).unwrap_or_default();
        slides.push(json!({"title": title, "body": "", "notes": note, "file": "", "span": null, "eol": "\n", "hidden": hidden}));
    }
    Ok(Value::Array(slides))
}

/// Whether each slide of a page is hidden, in page order, with its v1 ID if it has one. Hidden is
/// what the slide runtime reads: `data-hidden="true"` on the slide's own element. Markup written
/// in a script, a style or a comment is no slide.
fn hidden_slides(page: &str) -> Vec<(Option<String>, bool)> {
    let page = regex!(r"(?is)<script\b.*?</script\s*>|<style\b.*?</style\s*>|<!--.*?-->").replace_all(page, "");
    regex!(r#"<[a-zA-Z][a-zA-Z0-9]*\s(?:[^>"']|"[^"]*"|'[^']*')*>"#)
        .find_iter(&page)
        .filter(|tag| tag.as_str().contains("data-rp-id") || tag.as_str().contains("data-remarp-id"))
        .filter_map(|tag| {
            let text = tag.as_str();
            let name = text.find(|c: char| c.is_ascii_whitespace())?;
            let attrs = html_attributes(&text[name..]);
            let slide = attrs.get("class").is_some_and(|c| c.split_ascii_whitespace().any(|c| c == "slide"));
            (slide && (attrs.contains_key("data-rp-id") || attrs.contains_key("data-remarp-id")))
                .then(|| (attrs.get("data-rp-id").cloned(), attrs.get("data-hidden").is_some_and(|v| v == "true")))
        })
        .collect()
}

/// Give every slide row without one a `hidden` flag, read from the built `page`: a v1 row by its
/// slide ID, any other by its place. Rows the page cannot be matched to count as shown.
pub fn flag_hidden(slides: &mut Value, page: &str) {
    let Some(rows) = slides.as_array_mut().filter(|rows| rows.iter().any(|r| !r["hidden"].is_boolean())) else { return };
    let found = hidden_slides(page);
    let placed = found.len() == rows.len();
    for (index, row) in rows.iter_mut().enumerate().filter(|(_, r)| r.is_object() && !r["hidden"].is_boolean()) {
        let hidden = match row["id"].as_str() {
            Some(id) => found.iter().find(|(own, _)| own.as_deref() == Some(id)).is_some_and(|(_, hidden)| *hidden),
            None => placed && found[index].1,
        };
        row["hidden"] = Value::Bool(hidden);
    }
}

/// Compiler indexes contain links, not slides. Keep each block's runtime in its own
/// document and flatten only the speaker metadata in the order used by the viewer.
pub fn block_package(path: &Path, text: &str, strict_paths: bool) -> Result<Option<(Files, Value)>, String> {
    use crate::build;
    use crate::htmledit::{tokenize, Kind};

    if !text.contains("block-card") || is_remarp_html(text) {
        return Ok(None);
    }
    let mut blocks = Vec::new();
    let mut seen = std::collections::HashSet::new();
    for token in tokenize(text)? {
        if !matches!(token.kind, Kind::Start { ref name, .. } if name == "a") {
            continue;
        }
        let attrs = build::html_attributes(&text[token.start + 2..token.end]);
        if !attrs.get("class").is_some_and(|classes| classes.split_whitespace().any(|c| c == "block-card" || c == "block-link")) {
            continue;
        }
        let Some(href) = attrs.get("href") else { continue };
        // Other HTML decks also use card links. Leave those to the ordinary probe
        // unless the anchors form a compiler-style index of local HTML files.
        if href.starts_with('/') || href.contains(':') || !href.ends_with(".html") {
            return Ok(None);
        }
        let link = href.strip_prefix("./").unwrap_or(href);
        let name = build::percent_decode(link);
        if build::safe(&name).is_err() || name == "index.html" || name.contains(['?', '#', '%']) {
            // Card links alone do not identify a block index. Reject a bad reload,
            // but let the ordinary probe inspect a new page without following the link.
            if strict_paths { return Err("블록 HTML 주소를 확인하세요.".into()); }
            return Ok(None);
        }
        if seen.insert(name) { blocks.push(link.to_string()); }
    }
    if blocks.is_empty() { return Ok(None); }
    let folder = path.parent().ok_or("폴더를 찾을 수 없습니다.")?;
    let page = with_policy(&strip_remote_imports(text));
    // A foreign page can also have local HTML cards. If the linked pages cannot
    // form an offline slide deck, let the existing probe inspect the page itself.
    let Ok(mut files) = build::resource_files_with_blocks(folder, folder, &page, true, &blocks) else {
        return Ok(None);
    };
    let mut slides = Vec::new();
    let mut manifest = Vec::new();
    for link in blocks {
        let name = build::percent_decode(&link);
        let bytes = files.get_mut(&name).ok_or("블록 파일을 찾을 수 없습니다.")?;
        let html = std::str::from_utf8(bytes).map_err(|_| "블록 파일 인코딩을 확인하세요.")?;
        let Ok(mut rows) = html_slides(html) else { return Ok(None) };
        let rows = rows.as_array_mut().ok_or("블록 슬라이드를 확인하세요.")?;
        manifest.push(json!({"path": link, "count": rows.len()}));
        slides.append(rows);
        *bytes = with_policy(&strip_remote_imports(html)).into_bytes();
    }
    let data = json!(manifest).to_string().replace('<', "\\u003c");
    let page = format!(r#"{page}<script type="application/json" id="remarp-local-blocks">{data}</script>"#);
    files.insert("index.html".into(), page.into_bytes());
    Ok(Some((files, Value::Array(slides))))
}

/// Package a built deck as it is, for presenting without its source.
pub fn static_package(path: &Path, text: &str) -> Result<(Files, Value), String> {
    let folder = path.parent().ok_or("폴더를 찾을 수 없습니다.")?;
    Ok((page_package(folder, text)?, html_slides(text)?))
}

/// The audience bundle of a built page: remote font imports dropped, the offline policy added,
/// and the local files it refers to, read from `folder`.
pub fn page_package(folder: &Path, text: &str) -> Result<Files, String> {
    let page = with_policy(&strip_remote_imports(text));
    resource_files(folder, folder, &page, true)
}

/// Package a page Remarp did not build, as it is: remote font links dropped (the copy stays
/// offline), the security policy added, and the local files it references.
pub fn foreign_package(path: &Path, text: &str) -> Result<Files, String> {
    foreign_page_package(path.parent().ok_or("폴더를 찾을 수 없습니다.")?, text)
}

/// The audience bundle of a page Remarp did not build, with its local files read from `folder`.
pub fn foreign_page_package(folder: &Path, text: &str) -> Result<Files, String> {
    let page = with_policy(&strip_font_stylesheets(&strip_remote_font_links(text)));
    // The page's own notes stay as written (a <template class="notes"> included): the original is
    // only read, so asking for Remarp :::notes blocks would ask the user to change it.
    resource_files(folder, folder, &page, true)
}

/// The audience bundle of a page fetched from a web address, with the files fetched beside it in
/// `folder`. Like [`foreign_page_package`], but a reference the folder cannot supply (another
/// site, outside the page's folder, not fetched) stays in the markup and is left out of the
/// bundle; the policy keeps the copy offline. Saves of such a copy package it the same way.
pub fn fetched_page_package(folder: &Path, text: &str) -> Result<Files, String> {
    let page = with_policy(&strip_font_stylesheets(&strip_remote_font_links(text)));
    Ok(fetched_files(folder, &page)?.0)
}

/// What the page as fetched (its web-font links included) refers to that `folder` does not hold.
pub fn fetched_report(folder: &Path, text: &str) -> Result<Skipped, String> {
    Ok(fetched_files(folder, text)?.1)
}

/// Drop remote `<link>`s to web fonts other than Google's: a known font host, or an address that
/// names a font (Pretendard on a CDN). Any other remote stylesheet still refuses the import.
fn strip_font_stylesheets(html: &str) -> String {
    regex!(r#"(?i)<link\b[^>]*>\s*"#)
        .replace_all(html, |tag: &regex::Captures| {
            let text = &tag[0];
            let href = regex!(r#"(?i)\bhref\s*=\s*["']((?:https?:)?//[^"']+)["']"#).captures(text).map(|c| c[1].to_ascii_lowercase());
            let font = href.map_or(false, |href| {
                let host = href.trim_start_matches("https:").trim_start_matches("http:").trim_start_matches("//");
                let host = host.split(['/', '?', '#']).next().unwrap_or("");
                ["fonts.googleapis.com", "fonts.gstatic.com", "use.typekit.net", "p.typekit.net", "fonts.bunny.net", "rsms.me"]
                    .contains(&host)
                    || regex!(r"(?i)font|pretendard").is_match(&href[href.find(host).map_or(0, |i| i + host.len())..])
            });
            if font { String::new() } else { text.to_string() }
        })
        .into_owned()
}

/// What the app needs to check and show a fetched page: is it Remarp, its slides and notes,
/// and the files it refers to.
pub fn read_html(text: &str) -> Result<Value, String> {
    let v1 = is_v1(text);
    let remarp = v1 || is_remarp_html(text);
    let slides = if v1 {
        let request = json!({"html": text}).to_string();
        let mut parsed = crate::library::Library::from_env().python(&["v1"], Some(&request))?;
        flag_hidden(&mut parsed["slides"], text);
        parsed["slides"].take()
    } else if remarp {
        html_slides(text).unwrap_or_else(|_| json!([]))
    } else {
        json!([])
    };
    let (local, remote) = page_references(text);
    Ok(json!({"remarp": remarp, "v1": v1, "slides": slides, "local": local, "remote": remote}))
}
