//! Importing a built Remarp HTML (ported from the baseline test_html_import.py).
mod common;
use std::fs;
use std::path::{Path, PathBuf};
use std::time::Duration;

use common::*;
use remarp_core::library::READ_ONLY;
use remarp_core::python;
use serde_json::json;

/// Run the plugin compiler's ordinary build, which keeps notes in the HTML.
fn compile(source: &Path, output: &Path) -> PathBuf {
    let compiler = manifest().join("../../../plugins/aws-content-plugin/skills/reactive-presentation/scripts/remarp_to_slides.py");
    let (c, s, o) = (compiler.to_string_lossy().into_owned(), source.to_string_lossy().into_owned(), output.to_string_lossy().into_owned());
    python::run(&["-B", &c, "build", &s, "-o", &o], None, Duration::from_secs(120)).expect("compiler build");
    output.join("default.html")
}

/// Make a built page one the app cannot edit in place (a comment that never closes), so it
/// opens through its source or for presenting only, as before.
fn not_editable(html: &Path) {
    let page = read(html).replacen("</body>", "<!-- never closed </body>", 1);
    fs::write(html, page).unwrap();
}

fn project(label: &str) -> PathBuf {
    let dir = temp_dir(label).join("project");
    fs::create_dir_all(&dir).unwrap();
    fs::copy(example(), dir.join("deck.md")).unwrap();
    dir
}

#[test]
fn source_beside_the_html_opens_editable() {
    let lib = library("html-beside");
    let dir = project("html-beside");
    let html = compile(&dir.join("deck.md"), &dir);
    let page = read(&html).replacen("</head>", r#"<!-- <meta name="author" content="comment"> -->
        <meta content="Ada &amp; Lin" name="author"></head>"#, 1);
    fs::write(&html, page).unwrap();
    let deck = lib.import_path(&html).unwrap();
    assert_eq!(lib.recent().unwrap()[0]["author"], "Ada & Lin");
    assert_eq!(deck["editable"], true);
    assert_eq!(deck["kind"], "page", "the HTML is the original");
    assert_eq!(deck["slides"][0]["notes"], NOTE);
    assert!(deck["notice"].as_str().unwrap().contains("deck.md"), "the Markdown beside it does not follow the edits");
}

#[test]
fn source_in_the_parent_of_the_default_slides_folder_opens_editable() {
    let lib = library("html-parent");
    let dir = project("html-parent");
    let deck = lib.import_path(&compile(&dir.join("deck.md"), &dir.join("slides"))).unwrap();
    assert_eq!(deck["editable"], true);
}

#[test]
fn html_without_its_source_opens_as_an_editable_page() {
    let lib = library("html-page");
    let dir = project("html-page");
    let html = compile(&dir.join("deck.md"), &dir.join("out/share"));
    fs::remove_file(dir.join("deck.md")).unwrap();
    let deck = lib.import_path(&html).unwrap();
    assert_eq!(deck["editable"], true);
    assert_eq!(deck["kind"], "page");
    assert_eq!(deck["slides"][0]["notes"], NOTE);
    assert!(deck["slides"][0]["texts"].as_array().unwrap().iter().any(|t| t["text"] == "발표 리허설"));
}

#[test]
fn an_unsafe_html_without_its_source_opens_for_presenting_only() {
    let lib = library("html-only");
    let dir = project("html-only");
    let html = compile(&dir.join("deck.md"), &dir.join("out/share"));
    fs::remove_file(dir.join("deck.md")).unwrap();
    not_editable(&html);
    // Self-contained builds inline theme.css, including its web-font imports.
    let font = "@import url('https://fonts.example/pretendard.css');";
    fs::write(&html, read(&html).replacen("</head>", &format!("<style>\n{font}\nbody{{}}\n</style></head>"), 1)).unwrap();
    let deck = lib.import_path(&html).unwrap();
    assert_eq!(deck["editable"], false);
    assert!(deck["notice"].as_str().unwrap().contains("deck.md"));
    let titles: Vec<&str> = deck["slides"].as_array().unwrap().iter().map(|s| s["title"].as_str().unwrap()).collect();
    assert_eq!(titles, ["발표 리허설", "공유와 편집"]);
    assert_eq!(deck["slides"][0]["notes"], NOTE);
    assert_eq!(deck["slides"][1]["notes"], "");
    let page = read(&entry(&deck));
    assert!(page.contains("Content-Security-Policy"));
    assert!(!page.contains("fonts.example"));
    assert!(entry(&deck).with_file_name("common").join("slide-framework.js").is_file());
    let err = lib.save(&json!({"id": deck["id"], "generation": deck["generation"], "index": 0,
                               "body": "## 바꿈", "notes": "", "size": "", "all": false})).unwrap_err();
    assert_eq!(err, READ_ONLY);
}

#[test]
fn a_presenting_only_deck_names_the_html_it_came_from() {
    let lib = library("html-origin");
    let dir = project("html-origin");
    let html = compile(&dir.join("deck.md"), &dir.join("out"));
    fs::remove_file(dir.join("deck.md")).unwrap();
    not_editable(&html);
    let first = lib.import_path(&html).unwrap();
    let again = lib.import_path(&html).unwrap();
    let origin = html.canonicalize().unwrap().to_string_lossy().into_owned();
    assert_ne!(first["id"], again["id"], "each import is its own working copy");
    assert_eq!(first["origin"], json!(origin));
    assert_eq!(again["origin"], json!(origin));
    // Reopened from the library (recent decks), it still names its HTML.
    assert_eq!(lib.open(first["id"].as_str().unwrap()).unwrap()["origin"], json!(origin));
}

#[test]
fn a_broken_source_falls_back_to_presenting_with_the_reason() {
    let lib = library("html-broken");
    let dir = project("html-broken");
    let html = compile(&dir.join("deck.md"), &dir);
    not_editable(&html);
    let mut text = read(&dir.join("deck.md"));
    text.push_str("\n![없는 그림](missing.png)\n");
    fs::write(dir.join("deck.md"), text).unwrap();
    let deck = lib.import_path(&html).unwrap();
    assert_eq!(deck["editable"], false);
    assert!(deck["notice"].as_str().unwrap().contains("missing.png"), "{}", deck["notice"]);
    assert_eq!(deck["slides"].as_array().unwrap().len(), 2);
}

/// A page not made by Remarp: two slides, a local image, notes in an aside.
fn foreign_page(label: &str, extra_head: &str) -> PathBuf {
    let dir = temp_dir(label).join("deck");
    fs::create_dir_all(dir.join("img")).unwrap();
    fs::write(dir.join("img/a.png"), b"png").unwrap();
    let page = dir.join("page.html");
    fs::write(&page, format!("<!doctype html><html><head><title>x</title>{extra_head}</head><body>\
        <div class=\"slide on\"><h1>One</h1><img src=\"img/a.png\"><aside class=\"notes\">n1</aside></div>\
        <div class=\"slide\"><h1>Two</h1></div></body></html>")).unwrap();
    page
}

fn slides() -> serde_json::Value {
    json!([{"title": "One", "notes": "n1"}, {"title": "Two", "notes": ""}])
}

#[test]
fn foreign_html_stages_a_probe_and_leaves_the_original() {
    let lib = library("foreign-stage");
    let page = foreign_page("foreign-stage", "");
    let before = fs::read(&page).unwrap();
    let staged = lib.import_path(&page).unwrap();
    let probe = &staged["probe"];
    let entry = PathBuf::from(probe["entry"].as_str().unwrap());
    assert!(entry.is_file() && entry.ends_with("public/index.html"), "{staged}");
    assert!(entry.parent().unwrap().join("img/a.png").is_file());
    let folder = lib.folder(probe["id"].as_str().unwrap()).unwrap();
    assert!(!folder.join("head.json").exists(), "a probe is not yet a working copy");
    assert!(probe["generation"].as_str().is_some());
    assert_eq!(fs::read(&page).unwrap(), before, "the original is only read");
}

#[test]
fn commit_probe_makes_a_presenting_only_deck() {
    let lib = library("foreign-commit");
    let staged = lib.import_path(&foreign_page("foreign-commit", "")).unwrap();
    let (id, generation) = (staged["probe"]["id"].as_str().unwrap(), staged["probe"]["generation"].as_str().unwrap());
    let deck = lib.commit_probe(id, generation, &slides(), &serde_json::Value::Null).unwrap();
    assert_eq!(deck["editable"], false);
    assert_eq!(deck["slides"][0]["title"], "One");
    assert_eq!(deck["slides"][0]["notes"], "n1");
    assert_eq!(deck["notice"], "Remarp로 만든 HTML이 아니라 발표 전용으로 열었습니다. 슬라이드 2장을 찾았습니다.");
    assert!(!lib.folder(id).unwrap().join(generation).join("pending.json").exists());
    assert_eq!(lib.open(id).unwrap()["generation"], generation);
}

#[test]
fn discard_probe_of_a_fresh_import_leaves_nothing() {
    let lib = library("foreign-discard");
    let before = lib.recent().unwrap();
    let staged = lib.import_path(&foreign_page("foreign-discard", "")).unwrap();
    let id = staged["probe"]["id"].as_str().unwrap();
    let folder = lib.folder(id).unwrap();
    lib.discard_probe(id, staged["probe"]["generation"].as_str().unwrap()).unwrap();
    assert!(!folder.exists());
    assert_eq!(lib.recent().unwrap(), before);
}

#[test]
fn reload_of_a_foreign_copy_keeps_the_current_generation_until_commit() {
    let lib = library("foreign-reload");
    let staged = lib.import_path(&foreign_page("foreign-reload", "")).unwrap();
    let id = staged["probe"]["id"].as_str().unwrap().to_string();
    let first = lib.commit_probe(&id, staged["probe"]["generation"].as_str().unwrap(), &slides(), &serde_json::Value::Null).unwrap();
    let again = lib.reload(&id).unwrap();
    assert_eq!(again["probe"]["id"], id.as_str());
    assert_ne!(again["probe"]["generation"], first["generation"]);
    assert_eq!(lib.open(&id).unwrap()["generation"], first["generation"]);
    lib.discard_probe(&id, again["probe"]["generation"].as_str().unwrap()).unwrap();
    assert_eq!(lib.open(&id).unwrap()["generation"], first["generation"], "discarding a reload keeps the copy");
}

#[test]
fn foreign_copy_strips_remote_fonts_and_refuses_remote_scripts() {
    let lib = library("foreign-remote");
    let fonts = r#"<link href="https://fonts.googleapis.com/css2?family=Noto+Sans+KR&display=swap" rel="stylesheet">"#;
    let staged = lib.import_path(&foreign_page("foreign-fonts", fonts)).unwrap();
    let page = fs::read_to_string(staged["probe"]["entry"].as_str().unwrap()).unwrap();
    assert!(!page.contains("fonts.googleapis.com"), "{page}");
    assert!(page.contains("Content-Security-Policy"));
    let err = lib.import_path(&foreign_page("foreign-script", r#"<script src="https://cdn.example/x.js"></script>"#)).unwrap_err();
    assert!(err.contains("https://cdn.example/x.js"), "{err}");
}

#[test]
fn foreign_copy_strips_other_font_stylesheets() {
    let lib = library("foreign-font-cdns");
    let fonts = concat!(
        r#"<link rel="stylesheet" href="https://cdn.jsdelivr.net/gh/orioncactus/pretendard/dist/web/static/pretendard.css">"#,
        r#"<link rel="stylesheet" href="https://use.typekit.net/abc1234.css">"#,
        r#"<link href="//fonts.googleapis.com/css2?family=Inter" rel="stylesheet">"#,
        r#"<link rel="preconnect" href="http://fonts.gstatic.com">"#,
    );
    let staged = lib.import_path(&foreign_page("foreign-font-cdns", fonts)).unwrap();
    let page = fs::read_to_string(staged["probe"]["entry"].as_str().unwrap()).unwrap();
    for gone in ["pretendard", "typekit", "fonts.googleapis.com", "fonts.gstatic.com"] {
        assert!(!page.contains(gone), "{gone} left in {page}");
    }
    let err = lib.import_path(&foreign_page("foreign-css", r#"<link rel="stylesheet" href="https://cdn.example/theme.css">"#)).unwrap_err();
    assert!(err.contains("https://cdn.example/theme.css"), "{err}");
}

#[test]
fn foreign_copy_keeps_template_notes() {
    let lib = library("foreign-template-notes");
    let notes = r#"<template class="notes"><p>표지 노트</p></template>"#;
    let staged = lib.import_path(&foreign_page("foreign-template-notes", notes)).unwrap();
    let page = fs::read_to_string(staged["probe"]["entry"].as_str().unwrap()).unwrap();
    assert!(page.contains("표지 노트"), "{page}");
}

#[test]
fn foreign_copy_keeps_inline_data_images() {
    let lib = library("foreign-data");
    let page = foreign_page("foreign-data", "");
    let text = fs::read_to_string(&page).unwrap().replace("img/a.png", "data:image/png;base64,iVBORw0KGgo=");
    fs::write(&page, text).unwrap();
    assert!(lib.import_path(&page).unwrap()["probe"]["entry"].is_string());
}

#[test]
fn read_html_lists_slides_and_references() {
    let dir = project("read-html");
    let html = read(&compile(&dir.join("deck.md"), &dir.join("out")));
    let page = remarp_core::htmldeck::read_html(&html).unwrap();
    assert_eq!(page["remarp"], true);
    assert_eq!(page["slides"].as_array().unwrap().len(), 2);
    assert_eq!(page["slides"][0]["notes"], NOTE);
    let local: Vec<&str> = page["local"].as_array().unwrap().iter().filter_map(|v| v.as_str()).collect();
    assert!(local.contains(&"common/slide-framework.js"), "{local:?}");
    let with_cdn = html.replacen("</head>", r#"<link rel="stylesheet" href="https://cdn.example/a.css"></head>"#, 1);
    let page = remarp_core::htmldeck::read_html(&with_cdn).unwrap();
    assert!(page["remote"].as_array().unwrap().iter().any(|v| v == "https://cdn.example/a.css"));
    let plain = remarp_core::htmldeck::read_html("<html><head></head><body>x</body></html>").unwrap();
    assert_eq!(plain["remarp"], false);
    assert_eq!(plain["v1"], false, "a URL deck is remarp-url only when it is a built page, not v1");
}

#[test]
fn reload_of_a_presenting_only_html_picks_up_the_changed_page() {
    let lib = library("html-reload");
    let dir = project("html-reload");
    let html = compile(&dir.join("deck.md"), &dir.join("out/share"));
    fs::remove_file(dir.join("deck.md")).unwrap();
    not_editable(&html);
    let deck = lib.import_path(&html).unwrap();
    assert_eq!(deck["editable"], false);
    assert_eq!(deck["origin"], html.to_string_lossy().as_ref());
    fs::write(&html, read(&html).replace("로컬에서 편집", "HTML에서 바꾼 항목")).unwrap();
    let reloaded = lib.reload(deck["id"].as_str().unwrap()).unwrap();
    assert_eq!(reloaded["id"], deck["id"]);
    assert_eq!(reloaded["editable"], false);
    assert!(read(&entry(&reloaded)).contains("HTML에서 바꾼 항목"));
    assert!(reloaded["notice"].as_str().unwrap().contains("deck.md"));
}

#[test]
fn reload_whose_new_source_fails_to_build_keeps_the_current_generation() {
    let lib = library("html-reload-broken");
    let dir = project("html-reload-broken");
    let html = compile(&dir.join("deck.md"), &dir.join("out/share"));
    let source = read(&dir.join("deck.md"));
    fs::remove_file(dir.join("deck.md")).unwrap();
    not_editable(&html);
    let deck = lib.import_path(&html).unwrap();
    assert_eq!(deck["editable"], false);
    // A source turns up where the HTML looks for it (its parent folder), but it does not build.
    fs::write(dir.join("out/deck.md"), format!("{source}\n\n---\n\n## 누락\n\n![img](missing.png)\n")).unwrap();
    let err = lib.reload(deck["id"].as_str().unwrap()).unwrap_err();
    assert!(err.contains("빌드하지 못했습니다"), "{err}");
    assert_eq!(lib.open(deck["id"].as_str().unwrap()).unwrap()["generation"], deck["generation"]);
}

#[test]
fn a_source_name_that_leads_back_to_the_html_opens_for_presenting_only() {
    let lib = library("html-cycle");
    let dir = project("html-cycle");
    let html = compile(&dir.join("deck.md"), &dir.join("out"));
    // The `remarp-source` name now resolves to the HTML itself; importing it must not recurse.
    fs::remove_file(dir.join("deck.md")).unwrap();
    not_editable(&html);
    fs::copy(&html, dir.join("out/page.html")).unwrap();
    std::os::unix::fs::symlink(dir.join("out/page.html"), dir.join("out/deck.md")).unwrap();
    let deck = lib.import_path(&dir.join("out/page.html")).unwrap();
    assert_eq!(deck["editable"], false);
    assert!(deck["notice"].as_str().is_some_and(|n| !n.is_empty()));
}

#[test]
fn reload_of_a_page_that_falls_back_to_its_source_is_a_markdown_deck() {
    let lib = library("html-page-fallback");
    let dir = project("html-page-fallback");
    let html = compile(&dir.join("deck.md"), &dir);
    let page = lib.import_path(&html).unwrap();
    assert_eq!(page["kind"], "page");
    // The page can no longer be edited in place; its source sits beside it.
    not_editable(&html);
    let reloaded = lib.reload(page["id"].as_str().unwrap()).unwrap();
    assert_eq!(reloaded["id"], page["id"]);
    assert_eq!(reloaded["kind"], "", "the page's kind does not survive the fallback");
    assert_eq!(reloaded["editable"], true);
    assert!(reloaded["slides"][0]["body"].as_str().is_some_and(|b| !b.is_empty()), "a Markdown body to edit");
    let err = lib.write_origin(&json!({"id": reloaded["id"], "generation": reloaded["generation"], "force": false})).unwrap_err();
    assert!(err.contains("원본 HTML에 쓸 수 있는 덱이 아닙니다"), "{err}");
}

#[test]
fn published_block_index_keeps_order_notes_and_nested_assets() {
    let lib = library("published-index");
    let root = temp_dir("published-files");
    fs::create_dir(root.join("assets")).unwrap();
    fs::write(root.join("assets/chart.png"), b"chart").unwrap();
    let index = root.join("index.html");
    fs::write(&index, r#"<a class="block-card" href="second.html">Two</a>
        <div class="block-card"><a href="./first.html" class="block-link">One</a></div>
        <a class="block-card" href="first.html">Duplicate</a>"#).unwrap();
    for name in ["first", "second"] {
        fs::write(root.join(format!("{name}.html")), format!(r#"<html><head></head>
            <body><div class="slide" data-remarp-id="s1"><h1>{name}</h1><img src="assets/chart.png"></div>
            <script>const presenterNotes = {{
              1: "script {name}"
            }};</script></body></html>"#)).unwrap();
    }
    let deck = lib.import_path(&index).unwrap();
    let reopened = lib.open(deck["id"].as_str().unwrap()).unwrap();
    assert_eq!(reopened["slides"][0]["notes"], "script second");
    assert_eq!(reopened["slides"][1]["notes"], "script first");
    assert_eq!(reopened["slides"].as_array().unwrap().len(), 2);
    let page = entry(&reopened);
    assert!(read(&page).contains("remarp-local-blocks"));
    assert_eq!(read(&page.parent().unwrap().join("assets/chart.png")), "chart");
    assert!(read(&page.parent().unwrap().join("first.html")).contains("Content-Security-Policy"));
    for link in ["../other.html", "index.html", "100%.html", "%2e%2e/other.html"] {
        fs::write(&index, format!(r#"<a class="block-card" href="{link}">Bad</a>"#)).unwrap();
        assert!(lib.reload(deck["id"].as_str().unwrap()).is_err(), "{link}");
        assert_eq!(lib.open(deck["id"].as_str().unwrap()).unwrap(), reopened);
    }
}

#[test]
fn cover_follows_only_the_first_block_and_its_static_artwork() {
    use remarp_core::build::cover_references;
    let index = r#"<a class="block-card" href="parts/one.html">One</a>
        <a class="block-card" href="parts/two.html">Two</a>"#;
    assert_eq!(cover_references("index.html", index, true).unwrap(), ["parts/one.html"]);
    let page = r#"<link rel="stylesheet" href="../css/theme.css">
        <div class="slide active"><img src="hero.png"><video src="clip.mp4"></video>
        <img src="https://other.example/img.png"><iframe src="other.html"></iframe></div>
        <div class="slide"><img src="later.png"></div><script src="deck.js"></script>"#;
    let mut paths = cover_references("parts/one.html", page, false).unwrap();
    paths.sort();
    assert_eq!(paths, ["css/theme.css", "parts/deck.js", "parts/hero.png"]);
    assert_eq!(cover_references("css/theme.css", "body{background:url(../bg.webp)}", false).unwrap(), ["bg.webp"]);
}

#[test]
fn foreign_card_links_still_use_the_page_probe() {
    let page = foreign_page("foreign-card-link", "");
    let html = read(&page).replace("</body>", r#"<a class="block-card" href="https://example.com">Site</a></body>"#);
    fs::write(page.with_file_name("details.html"), "<h1>More information</h1>").unwrap();
    for link in ["https://example.com", "details.html", "missing.html", "../other.html", "index.html", "100%.html", "%2e%2e/other.html"] {
        fs::write(&page, html.replace("https://example.com", link)).unwrap();
        let deck = library("foreign-card").import_path(&page).unwrap();
        assert!(deck["probe"].is_object());
    }
}
