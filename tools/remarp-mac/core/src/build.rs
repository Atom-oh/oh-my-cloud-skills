//! Audience bundle rules: compile with `app/compile.py`, then collect every local resource
//! the HTML reaches, refuse remote ones, add the content security policy and text sizes.
use std::collections::{BTreeMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::OnceLock;
use std::time::Duration;

use base64::engine::general_purpose::STANDARD as B64;
use base64::Engine;
use regex::Regex;
use serde_json::{json, Map, Value};

use crate::python;

pub const POLICY: &str = "default-src 'self' data: blob:; script-src 'self' 'unsafe-inline' 'unsafe-eval'; \
style-src 'self' 'unsafe-inline'; connect-src 'self'; object-src 'none'; base-uri 'none'";

pub const PUBLIC_TYPES: &[&str] = &[
    "html", "css", "js", "mjs", "svg", "png", "gif", "webp", "jpg", "jpeg", "avif", "woff", "woff2", "ttf", "otf",
    "ico", "mp4", "mov", "webm", "mp3", "wav", "vtt",
];

pub const COMPILE_TIMEOUT: Duration = Duration::from_secs(120);

/// Files of an audience bundle by relative path.
pub type Files = BTreeMap<String, Vec<u8>>;

macro_rules! regex {
    ($pattern:expr) => {{
        static CELL: OnceLock<Regex> = OnceLock::new();
        CELL.get_or_init(|| Regex::new($pattern).expect("valid pattern"))
    }};
}

/// Publish the app policy once, before any scripts. Ignore examples in comments,
/// raw text, templates and the body, and keep every other byte of the page.
pub fn with_policy(html: &str) -> String {
    use crate::htmledit::{tokenize, Kind};
    let meta = format!(r#"<meta http-equiv="Content-Security-Policy" content="{POLICY}">"#);
    let Ok(tokens) = tokenize(html) else {
        // Read-only imports can have malformed markup. Keep the original insertion
        // rule and recognize its own exact output on the next pass.
        let at = regex!(r"(?i)<head\b[^>]*>").find(html).map(|head| head.end());
        if at.is_some_and(|at| html[at..].starts_with(&meta)) {
            return html.to_owned();
        }
        return legacy_with_policy(html);
    };
    let mut at = 0;
    let mut has_head = false;
    let mut remove = Vec::new();
    let mut templates = 0;
    for token in tokens {
        match token.kind {
            Kind::Start { name, .. } if name == "template" => templates += 1,
            Kind::End { name } if name == "template" && templates > 0 => templates -= 1,
            _ if templates > 0 => continue,
            Kind::Start { name, .. } if name == "html" && at == 0 && remove.is_empty() => at = token.end,
            Kind::Start { name, .. } if name == "head" && !has_head && remove.is_empty() => {
                at = token.end;
                has_head = true;
            }
            Kind::Start { name, .. } if name == "meta" => {
                let attrs = html_attributes(&html[token.start..token.end]);
                if attrs.get("http-equiv").is_some_and(|s| s.trim().eq_ignore_ascii_case("Content-Security-Policy")) {
                    remove.push(token.start..token.end);
                }
            }
            Kind::Start { name, .. } if !matches!(name.as_str(),
                "base" | "link" | "title" | "style" | "script" | "noscript" | "noframes") => break,
            Kind::End { name } if name == "head" => break,
            Kind::Text if !html[token.start..token.end].trim_start_matches('\u{feff}').trim().is_empty() => break,
            _ => {}
        }
    }
    let mut out = String::with_capacity(html.len() + meta.len());
    out.push_str(&html[..at]);
    if !has_head { out.push_str("<head>"); }
    out.push_str(&meta);
    if !has_head { out.push_str("</head>"); }
    for range in remove {
        out.push_str(&html[at..range.start]);
        at = range.end;
    }
    out.push_str(&html[at..]);
    out
}

/// Reproduce the exact bytes stored by earlier releases for legacy copy comparisons.
pub(crate) fn legacy_with_policy(html: &str) -> String {
    let meta = format!(r#"<meta http-equiv="Content-Security-Policy" content="{POLICY}">"#);
    // Any head tag, with or without attributes; a page without one gets a head of its own.
    if let Some(head) = regex!(r"(?i)<head\b[^>]*>").find(html) {
        return format!("{}{meta}{}", &html[..head.end()], &html[head.end()..]);
    }
    let at = regex!(r"(?i)<html\b[^>]*>").find(html).map_or(0, |m| m.end());
    format!("{}<head>{meta}</head>{}", &html[..at], &html[at..])
}

/// Drop the theme's web-font `@import url('https://…')` lines. The policy blocks them anyway.
pub fn strip_remote_imports(text: &str) -> String {
    regex!(r#"(?m)^[ \t]*@import url\(['"]https?://[^\n]+\n"#).replace_all(text, "").into_owned()
}

/// Drop the web-font `<link>`s (Google Fonts stylesheet and preconnect) an Archify page adds; the
/// offline bundle keeps no remote files, and the page falls back to a local monospace font.
pub fn strip_remote_font_links(html: &str) -> String {
    regex!(r#"(?i)<link\b[^>]*\bhref\s*=\s*["']https://fonts\.(?:googleapis|gstatic)\.com[^"']*["'][^>]*>\s*"#)
        .replace_all(html, "")
        .into_owned()
}

pub fn ext_allowed(path: &str) -> bool {
    path.rsplit_once('.').map(|(_, ext)| PUBLIC_TYPES.contains(&ext.to_ascii_lowercase().as_str())).unwrap_or(false)
}

/// A relative path made of plain names: no empty, dot-led, drive or backslash parts.
pub fn safe(path: &str) -> Result<&str, String> {
    let bad = path.split('/').any(|part| {
        part.is_empty() || part.starts_with('.') || part.contains(':') || part.contains('\\') || part.chars().any(|c| (c as u32) < 32)
    });
    if bad { Err("허용되지 않는 상대 파일 경로".into()) } else { Ok(path) }
}

/// posixpath.normpath(posixpath.join(dirname(base), rel)) for relative paths.
fn join_normalized(base: &str, rel: &str) -> String {
    let dir = base.rsplit_once('/').map(|(d, _)| d).unwrap_or("");
    let mut parts: Vec<&str> = Vec::new();
    for part in dir.split('/').chain(rel.split('/')) {
        match part {
            "" | "." => {}
            ".." if parts.last().map_or(false, |p| *p != "..") => {
                parts.pop();
            }
            _ => parts.push(part),
        }
    }
    if parts.is_empty() { ".".into() } else { parts.join("/") }
}

pub(crate) fn percent_decode(text: &str) -> String {
    let bytes = text.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            let hex = std::str::from_utf8(&bytes[i + 1..i + 3]).unwrap_or("");
            if let Ok(v) = u8::from_str_radix(hex, 16) {
                out.push(v);
                i += 3;
                continue;
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

pub fn unescape_html(value: &str) -> String {
    regex!(r"&(#[0-9]+|#[xX][0-9a-fA-F]+|amp|lt|gt|quot|apos|#39);")
        .replace_all(value, |c: &regex::Captures| match &c[1] {
            "amp" => "&".to_string(),
            "lt" => "<".to_string(),
            "gt" => ">".to_string(),
            "quot" => "\"".to_string(),
            "apos" | "#39" => "'".to_string(),
            n if n.starts_with("#x") || n.starts_with("#X") => {
                u32::from_str_radix(&n[2..], 16).ok().and_then(char::from_u32).map(String::from).unwrap_or_default()
            }
            n => n[1..].parse::<u32>().ok().and_then(char::from_u32).map(String::from).unwrap_or_default(),
        })
        .into_owned()
}

pub(crate) fn html_attributes(text: &str) -> BTreeMap<String, String> {
    let attr_re = regex!(r#"([^\s=/>]+)(?:\s*=\s*("([^"]*)"|'([^']*)'|([^\s>]+)))?"#);
    let mut attrs: BTreeMap<String, String> = BTreeMap::new();
    for a in attr_re.captures_iter(text) {
        let value = a.get(3).or(a.get(4)).or(a.get(5)).map(|m| unescape_html(m.as_str())).unwrap_or_default();
        attrs.entry(a[1].to_ascii_lowercase()).or_insert(value);
    }
    attrs
}

/// Only an actual author meta tag in the document head supplies a byline. Ignore examples,
/// scripts and template contents, including when the imported page is read-only.
pub fn html_author(page: &str) -> Option<String> {
    use crate::htmledit::{tokenize, Kind};
    if !regex!(r"(?i)\bauthor\b").is_match(page) {
        return None;
    }
    for token in tokenize(page).ok()? {
        match token.kind {
            Kind::Start { name, .. } if name == "meta" => {
                let attrs = html_attributes(&page[token.start..token.end]);
                if attrs.get("name").is_some_and(|s| s.eq_ignore_ascii_case("author")) {
                    return attrs.get("content").map(|s| s.trim().to_string()).filter(|s| !s.is_empty());
                }
            }
            Kind::Start { name, .. } if !matches!(name.as_str(),
                "html" | "head" | "base" | "link" | "title" | "style" | "script" | "noscript") => break,
            Kind::Text if !page[token.start..token.end].trim().is_empty() => break,
            Kind::End { name } if name == "head" => break,
            _ => {}
        }
    }
    None
}

/// The page without comments and script bodies, whose tags are not tags; script start tags stay
/// for their `src`.
fn markup_only(html: &str) -> String {
    let without = regex!(r"(?is)<script\b([^>]*)>(.*?)</script\s*>").replace_all(html, |c: &regex::Captures| format!("<script{}>", &c[1]));
    regex!(r"(?s)<!--.*?-->").replace_all(&without, "").into_owned()
}

/// The CSS of the `<style>` elements in `markup` (see [`markup_only`]).
fn style_bodies(markup: &str) -> Vec<String> {
    regex!(r"(?is)<style\b[^>]*>(.*?)</style\s*>").captures_iter(markup).map(|c| c[1].to_string()).collect()
}

/// References an HTML page makes to other files, plus the text of its inline scripts.
fn html_references(text: &str, allow_notes: bool) -> Result<(Vec<String>, String), String> {
    let mut links = Vec::new();
    let mut scripts = Vec::new();
    let script_re = regex!(r"(?is)<script\b([^>]*)>(.*?)</script\s*>");
    for c in script_re.captures_iter(text) {
        // The compiler's presenterNotes constant is note text as JSON, not code that loads files.
        scripts.push(regex!(r"(?s)const presenterNotes = (?:\{\s*\};|\{.*?\n\s*\};)").replace_all(&c[2], "").into_owned());
    }
    let without = markup_only(text);
    // CSS lives in <style> bodies and style attributes; displayed text (inline code) is not CSS.
    for css in style_bodies(&without) {
        links.extend(css_urls(&css));
    }
    let tag_re = regex!(r#"(?s)<([a-zA-Z][a-zA-Z0-9:-]*)((?:\s+[^\s=/>]+(?:\s*=\s*(?:"[^"]*"|'[^']*'|[^\s>]+))?)*)\s*/?>"#);
    for tag in tag_re.captures_iter(&without) {
        let name = tag[1].to_ascii_lowercase();
        let attrs = html_attributes(&tag[2]);
        if name == "template" && attrs.get("class").map_or(false, |c| c.split_whitespace().any(|w| w == "notes")) && !allow_notes {
            return Err("발표자 노트를 Remarp :::notes 블록으로 옮겨 주세요.".into());
        }
        if ["img", "video", "audio", "source", "script", "iframe", "track", "embed"].contains(&name.as_str()) {
            for key in ["src", "poster"] {
                if let Some(v) = attrs.get(key).filter(|v| !v.is_empty()) {
                    links.push(v.clone());
                }
            }
        }
        if name == "meta" && matches!(attrs.get("name").map(String::as_str), Some("rp:logo" | "rp:logo-dark")) {
            if let Some(path) = attrs.get("content") {
                links.push(path.clone());
            }
        }
        if name == "link" {
            if let (Some(rel), Some(href)) = (attrs.get("rel"), attrs.get("href")) {
                // `rel` is a token list: "shortcut icon", "preload stylesheet", "alternate stylesheet".
                let bundled = rel.split_whitespace().any(|t| ["stylesheet", "icon", "preload"].contains(&t.to_ascii_lowercase().as_str()));
                if bundled && !href.is_empty() {
                    links.push(href.clone());
                }
            }
        }
        if let Some(style) = attrs.get("style") {
            links.extend(css_urls(style));
        }
        if let Some(set) = attrs.get("srcset").filter(|s| !s.is_empty() && !s.contains("data:")) {
            links.extend(set.split(',').filter_map(|item| item.split_whitespace().next()).map(String::from));
        }
    }
    for c in regex!(r#"\b(?:logoSrc|logoDarkSrc):\s*("(?:[^"\\]|\\.)*")"#).captures_iter(text) {
        if let Ok(Value::String(s)) = serde_json::from_str(&c[1]) {
            links.push(s);
        }
    }
    Ok((links, scripts.join("\n")))
}

/// Files a script reaches, each with whether it resolves against the page (true) or the script.
fn script_references(script: &str) -> Vec<(String, bool)> {
    let script = regex!(r"(?s)/\*.*?\*/").replace_all(script, "");
    let script = regex!(r"(?m)^\s*//[^\n]*").replace_all(&script, "");
    let mut links = Vec::new();
    for (re, page) in [
        (regex!(r#"(?:\.src\s*=|\b(?:src|icon|poster)\s*:)\s*['"](\.{1,2}/[^'"]+)['"]"#), false),
        (regex!(r#"new URL\(\s*['"](\.{1,2}/[^'"]+)['"],\s*import\.meta\.url"#), false),
        // The same assignments with a bare relative file path (images/logo.png): a name with an
        // extension, no scheme and no leading slash. A browser resolves an assigned src against
        // the document; `import.meta.url` keeps it relative to the script. Bare module imports
        // are packages, not files.
        (regex!(r#"(?:\.src\s*=|\b(?:src|icon|poster)\s*:)\s*['"]([A-Za-z0-9_][A-Za-z0-9_./-]*\.[A-Za-z0-9]{1,8})['"]"#), true),
        (regex!(r#"new URL\(\s*['"]([A-Za-z0-9_][A-Za-z0-9_./-]*\.[A-Za-z0-9]{1,8})['"],\s*import\.meta\.url"#), false),
        (regex!(r#"(?:\bfrom\s+|\bimport\s*\(?\s*)['"](\.{1,2}/[^'"]+)['"]"#), false),
    ] {
        links.extend(re.captures_iter(&script).map(|c| (c[1].to_string(), page)));
    }
    links
}

/// The string form of CSS `@import "x.css"` / `@import 'x.css'` (the `url()` form is in `css_urls`).
fn css_imports(text: &str) -> Vec<String> {
    let text = regex!(r"(?s)/\*.*?\*/").replace_all(text, "");
    regex!(r#"@import\s+["']([^"']+)["']"#).captures_iter(&text).map(|c| c[1].to_string()).collect()
}

fn css_urls(text: &str) -> Vec<String> {
    regex!(r#"url\(\s*['"]?([^'"()]+?)['"]?\s*\)"#).captures_iter(text).map(|c| c[1].to_string()).collect()
}

fn inside(folder: &Path, path: &Path) -> bool {
    match (folder.canonicalize(), path.canonicalize()) {
        (Ok(f), Ok(p)) => p.starts_with(f),
        _ => false,
    }
}

/// The v1 source folder deliberately omits the shared framework. Resolve only the six
/// files in its pinned release, including when the app is run outside a checkout.
fn framework_file(name: &str) -> Option<Vec<u8>> {
    macro_rules! asset {
        ($file:literal) => {
            include_bytes!(concat!("../../../../plugins/aws-content-plugin/skills/reactive-presentation/framework/4.0/", $file)).to_vec()
        }
    }
    Some(match name.strip_prefix("_fw/4.0/")? {
        "remarp.js" => asset!("remarp.js"),
        "theme.css" => asset!("theme.css"),
        "slide-renderer.js" => asset!("slide-renderer.js"),
        "export-utils.js" => asset!("export-utils.js"),
        "parts.html" => asset!("parts.html"),
        "contract.json" => asset!("contract.json"),
        _ => return None,
    })
}

/// Every file the page reaches, looked up in `output` then `source`. `index.html` is the page.
pub fn resource_files(output: &Path, source: &Path, html: &str, allow_notes: bool) -> Result<Files, String> {
    resource_files_with_blocks(output, source, html, allow_notes, &[])
}

pub(crate) fn resource_files_with_blocks(output: &Path, source: &Path, html: &str, allow_notes: bool,
                                         blocks: &[String]) -> Result<Files, String> {
    collect(output, source, html, allow_notes, blocks, None)
}

/// References a page fetched from a web address could not bring along. A fetched copy keeps
/// them in its markup as they were; the offline policy blocks the remote ones when it is shown.
#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub struct Skipped {
    /// On another site (a scheme or `//`): never fetched.
    pub remote: Vec<String>,
    /// Same site but outside the page's folder: root-relative (`/img/a.png`) or above it (`../`).
    pub outside: Vec<String>,
    /// A local reference of a type or name (such as a leading dot) the bundle does not carry.
    pub unsupported: Vec<String>,
    /// A local reference that is not in the folder (not fetched, or its fetch failed).
    pub missing: Vec<String>,
}

impl Skipped {
    fn add(list: &mut Vec<String>, item: &str) {
        if !list.iter().any(|known| known == item) {
            list.push(item.to_string());
        }
    }
}

/// Every file a fetched page reaches in `folder`, like [`resource_files`], but a reference the
/// folder cannot supply is listed in the returned [`Skipped`] instead of refusing the page.
/// CSS `@import "x.css"` (the string form) is followed as well.
pub fn fetched_files(folder: &Path, html: &str) -> Result<(Files, Skipped), String> {
    let mut skipped = Skipped::default();
    let files = collect(folder, folder, html, true, &[], Some(&mut skipped))?;
    Ok((files, skipped))
}

fn collect(output: &Path, source: &Path, html: &str, allow_notes: bool, blocks: &[String],
           mut lenient: Option<&mut Skipped>) -> Result<Files, String> {
    let mut files = Files::new();
    // Each pending file carries the HTML page that loads it, for page-relative script paths.
    let mut pending: Vec<(String, Vec<u8>, String)> = vec![("index.html".into(), html.as_bytes().to_vec(), "index.html".into())];
    // A script's bare paths resolve against the page that loads it, so a script loaded by two
    // pages is scanned once per page; every other file once.
    let mut scanned: HashSet<(String, String)> = HashSet::new();
    let is_script = |name: &str| {
        let ext = name.rsplit_once('.').map(|(_, e)| e.to_ascii_lowercase()).unwrap_or_default();
        ext == "js" || ext == "mjs"
    };
    while let Some((name, data, loader)) = pending.pop() {
        let ext = name.rsplit_once('.').map(|(_, e)| e.to_ascii_lowercase()).unwrap_or_default();
        let page = if ext == "html" { name.clone() } else { loader };
        let key = (name.clone(), if is_script(&name) { page.clone() } else { String::new() });
        if !scanned.insert(key) {
            continue;
        }
        let mut links: Vec<(String, bool)> = Vec::new();
        if name == "index.html" {
            links.extend(blocks.iter().map(|path| (path.clone(), false)));
        }
        if ["html", "css", "svg", "js", "mjs"].contains(&ext.as_str()) {
            // A fetched site's stylesheet or script in another encoding is still carried as it is;
            // its references are read from the UTF-8 that decodes.
            let lossy;
            let text = match std::str::from_utf8(&data) {
                Ok(text) => text,
                Err(_) if lenient.is_some() => {
                    lossy = String::from_utf8_lossy(&data).into_owned();
                    lossy.as_str()
                }
                Err(_) => return Err(format!("UTF-8 텍스트가 아닙니다: {name}")),
            };
            if ext == "html" {
                let (found, scripts) = html_references(text, allow_notes)?;
                links.extend(found.into_iter().map(|l| (l, false)));
                links.extend(script_references(&scripts));
                if lenient.is_some() {
                    for css in style_bodies(&markup_only(text)) {
                        links.extend(css_imports(&css).into_iter().map(|l| (l, false)));
                    }
                }
            }
            if ["css", "svg"].contains(&ext.as_str()) {
                links.extend(css_urls(text).into_iter().map(|l| (l, false)));
                if lenient.is_some() {
                    links.extend(css_imports(text).into_iter().map(|l| (l, false)));
                }
            }
            if ext == "js" || ext == "mjs" {
                links.extend(script_references(text));
            }
        }
        files.insert(name.clone(), data);
        for (link, page_relative) in links {
            let link = link.trim();
            if link.starts_with("data:") {
                continue;
            }
            let has_scheme = regex!(r"^[a-zA-Z][a-zA-Z0-9+.-]*:").is_match(link);
            let path = link.split(['?', '#']).next().unwrap_or("");
            if !has_scheme && !link.starts_with("//") && path.is_empty() {
                continue;
            }
            if let Some(skipped) = lenient.as_deref_mut() {
                if has_scheme || link.starts_with("//") {
                    Skipped::add(&mut skipped.remote, link);
                    continue;
                }
                if path.starts_with('/') {
                    Skipped::add(&mut skipped.outside, link);
                    continue;
                }
            }
            if has_scheme || link.starts_with("//") || path.starts_with('/') {
                return Err(format!("오프라인 재생을 위해 리소스를 프로젝트 안에 저장하세요: {link}"));
            }
            let normalized = join_normalized(if page_relative { &page } else { &name }, &percent_decode(path));
            if let Some(skipped) = lenient.as_deref_mut() {
                if normalized == ".." || normalized.starts_with("../") {
                    Skipped::add(&mut skipped.outside, link);
                    continue;
                }
                if safe(&normalized).is_err() || !ext_allowed(&normalized) {
                    Skipped::add(&mut skipped.unsupported, &normalized);
                    continue;
                }
            }
            let reference = safe(&normalized)?.to_string();
            if !ext_allowed(&reference) && reference != "_fw/4.0/contract.json" {
                return Err(format!("지원하지 않는 공개 리소스: {reference}"));
            }
            let key = (reference.clone(), if is_script(&reference) { page.clone() } else { String::new() });
            let queued = pending.iter().any(|(n, _, p)| n == &reference && (!is_script(n) || p == &page));
            if scanned.contains(&key) || queued {
                continue;
            }
            // A fetched page's own `_fw/` folder is its own; only a build uses the pinned framework.
            let found = if reference.starts_with("_fw/") && lenient.is_none() {
                framework_file(&reference)
            } else {
                [output, source].into_iter().find_map(|folder| {
                    let path = folder.join(&reference);
                    (path.is_file() && inside(folder, &path)).then(|| fs::read(&path).ok()).flatten()
                })
            };
            match found {
                Some(mut payload) => {
                    if reference == "common/theme.css" || reference == "_fw/4.0/theme.css" {
                        payload = strip_remote_imports(&String::from_utf8_lossy(&payload)).into_bytes();
                    } else if reference.starts_with("archify/") && reference.ends_with(".html") {
                        payload = strip_remote_font_links(&String::from_utf8_lossy(&payload)).into_bytes();
                    }
                    pending.push((reference, payload, page.clone()));
                }
                None => match lenient.as_deref_mut() {
                    Some(skipped) => Skipped::add(&mut skipped.missing, &reference),
                    None => return Err(format!("리소스를 찾을 수 없습니다: {reference}")),
                },
            }
        }
    }
    Ok(files)
}

/// A cover needs one block, the first slide's static artwork and shared styles/runtime.
/// Return relative names only. The caller resolves them against the verified manifest.
pub fn cover_references(path: &str, text: &str, allow_block: bool) -> Result<Vec<String>, String> {
    use crate::htmledit::{tokenize, Kind};

    let mut links = Vec::new();
    let mut first_block = None;
    let mut index = false;
    if path.to_ascii_lowercase().ends_with(".css") {
        links = css_urls(text);
    } else {
        let sections = text.contains("data-rp-web-slides") || text.contains("data-rp-format");
        let mut slides = 0;
        let mut end = text.len();
        for token in tokenize(text)? {
            let Kind::Start { name, .. } = token.kind else { continue };
            let attrs = html_attributes(&text[token.start + 1 + name.len()..token.end]);
            let class = |value| attrs.get("class").is_some_and(|s| s.split_whitespace().any(|c| c == value));
            if class("slide") || (name == "section" && sections) {
                slides += 1;
                if slides == 2 { end = token.start; }
            }
            if allow_block && name == "a" && first_block.is_none() && (class("block-card") || class("block-link")) {
                first_block = attrs.get("href").cloned();
            }
            if name == "script" && slides >= 2 {
                links.extend(attrs.get("src").cloned());
            }
        }
        if let Some(block) = first_block.filter(|_| slides == 0) {
            index = true;
            links = vec![block];
        } else {
            links.extend(html_references(&text[..end], true)?.0);
        }
    }
    let mut paths = Vec::new();
    for link in links {
        let raw = link.trim().split(['?', '#']).next().unwrap_or("");
        if raw.is_empty() || raw.starts_with('/') || raw.contains(':') { continue; }
        let relative = join_normalized(path, &percent_decode(raw));
        let ext = relative.rsplit('.').next().unwrap_or("").to_ascii_lowercase();
        if safe(&relative).is_ok() && (matches!(ext.as_str(), "css" | "js" | "mjs" | "svg" | "png" | "jpg" | "jpeg" |
            "gif" | "webp" | "avif" | "woff" | "woff2" | "ttf" | "otf") || (index && matches!(ext.as_str(), "html" | "htm"))) {
            paths.push(relative);
        }
    }
    Ok(paths)
}

/// Files a fetched page refers to: local references (relative to the page, or root-relative)
/// and remote ones (another origin), with the same scanners as the bundle build.
pub fn page_references(html: &str) -> (Vec<String>, Vec<String>) {
    let (mut links, scripts) = html_references(html, true).unwrap_or_default();
    links.extend(script_references(&scripts).into_iter().map(|(l, _)| l));
    let (mut local, mut remote) = (Vec::new(), Vec::new());
    for link in links {
        let link = link.trim();
        let path = link.split(['?', '#']).next().unwrap_or("");
        if link.starts_with("data:") || link.starts_with("blob:") || (path.is_empty() && !link.starts_with("//")) {
            continue;
        }
        if regex!(r"^[a-zA-Z][a-zA-Z0-9+.-]*:").is_match(link) || link.starts_with("//") {
            if link.starts_with("http") || link.starts_with("//") { remote.push(link.to_string()); }
        } else if path.starts_with('/') {
            local.push(percent_decode(path));
        } else {
            // Decoded, as in the bundle build: the caller encodes each reference once.
            local.push(join_normalized("", &percent_decode(path)));
        }
    }
    for list in [&mut local, &mut remote] {
        list.sort();
        list.dedup();
    }
    (local, remote)
}

pub fn encode(bytes: &[u8]) -> String {
    B64.encode(bytes)
}

pub fn decode(text: &str) -> Result<Vec<u8>, String> {
    B64.decode(text).map_err(|e| format!("잘못된 리소스 인코딩: {e}"))
}

/// Write base64 files under `folder`, refusing unsafe names.
pub fn unpack(files: &Map<String, Value>, folder: &Path) -> Result<(), String> {
    for (name, value) in files {
        let path = folder.join(safe(name)?);
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent).map_err(|e| e.to_string())?;
        }
        fs::write(&path, decode(value.as_str().unwrap_or(""))?).map_err(|e| e.to_string())?;
    }
    Ok(())
}

pub fn size_styles(sizes: &Map<String, Value>) -> Result<String, String> {
    let mut keys: Vec<&String> = sizes.keys().collect();
    keys.sort_by_key(|k| (k.as_str() != "all", (*k).clone()));
    let mut css = String::new();
    for key in keys {
        let size = sizes[key].as_i64().filter(|n| (10..=96).contains(n)).ok_or("글자 크기는 10~96px입니다.")?;
        let selector = if key == "all" {
            ".slide".to_string()
        } else {
            let n: u64 = key.parse().map_err(|_| "글자 크기는 10~96px입니다.".to_string())?;
            format!(r#"[data-remarp-id="s{n}"]"#)
        };
        css.push_str(&format!("{selector} :is(.slide-body,p,li,.card){{font-size:{size}px!important}}"));
    }
    Ok(css)
}

/// Compile `private` (sources, assets, sizes, entry) in `staging` into an audience bundle.
/// Referenced source assets are carried forward into `private["assets"]`.
pub fn build(private: &mut Value, staging: &Path, imported: Option<&Path>, compile_py: &Path) -> Result<(Files, Value), String> {
    let source = staging.join("source");
    let output = staging.join("output");
    fs::create_dir_all(&source).map_err(|e| e.to_string())?;
    fs::create_dir_all(&output).map_err(|e| e.to_string())?;
    unpack(private["assets"].as_object().unwrap_or(&Map::new()), &source)?;
    for (name, text) in private["sources"].as_object().ok_or("원본이 없습니다.")? {
        if name.contains('/') || !name.ends_with(".md") || safe(name).is_err() {
            return Err("잘못된 Remarp 원본 이름".into());
        }
        fs::write(source.join(name), text.as_str().unwrap_or("")).map_err(|e| e.to_string())?;
    }
    let entry = private["entry"].as_str().unwrap_or("").to_string();
    let (src, out) = (source.to_string_lossy().into_owned(), output.to_string_lossy().into_owned());
    let script = compile_py.to_string_lossy().into_owned();
    let mut args = vec!["-B", script.as_str(), "build", src.as_str(), out.as_str()];
    if !entry.is_empty() {
        args.push(safe(&entry)?);
    }
    let reply: Value = serde_json::from_str(&python::run(&args, None, COMPILE_TIMEOUT)?)
        .map_err(|_| "컴파일 결과를 읽지 못했습니다.".to_string())?;
    let html_name = reply["html"].as_str().ok_or("컴파일 결과에 HTML이 없습니다.")?;
    let mut html = fs::read_to_string(output.join(safe(html_name)?)).map_err(|e| e.to_string())?;
    let styles = size_styles(private["sizes"].as_object().unwrap_or(&Map::new()))?;
    html = with_policy(&html).replacen("</head>", &format!("<style>{styles}</style></head>"), 1);
    let theme = "common/pptx-theme/theme-override.css";
    if private["assets"].get(theme).is_some() && !html.contains(theme) {
        html = html.replacen("</head>", &format!(r#"<link rel="stylesheet" href="./{theme}"></head>"#), 1);
    }
    let files = resource_files(&output, imported.unwrap_or(&source), &html, false)?;
    // Only referenced source assets are carried forward. Built-in JS/CSS is regenerated.
    let assets = private["assets"].as_object_mut().ok_or("잘못된 작업본입니다.")?;
    for (name, data) in &files {
        if name != "index.html" && !output.join(name).is_file() {
            assets.insert(name.clone(), json!(encode(data)));
        }
    }
    private["author"] = reply["author"].clone();
    Ok((files, reply["slides"].clone()))
}

/// A directory removed when dropped (staging areas inside a working copy).
pub struct Scratch(pub PathBuf);

impl Drop for Scratch {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}
