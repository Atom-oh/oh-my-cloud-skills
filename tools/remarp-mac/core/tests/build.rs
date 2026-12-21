//! Resource rules of the audience bundle (ported from the Python render tests).
mod common;
use std::collections::BTreeSet;
use std::fs;

use common::temp_dir;
use remarp_core::build::{resource_files, strip_remote_imports, with_policy, POLICY};

#[test]
fn dynamically_loaded_scene_resources_are_collected() {
    let folder = temp_dir("scene");
    fs::write(folder.join("scene.js"),
              "/* import('./example-only.js') */\nimport { paint } from './ink.js';\nnew URL('./layout.css', import.meta.url);\n").unwrap();
    for name in ["ink.js", "layout.css", "icon.svg"] {
        fs::write(folder.join(name), "").unwrap();
    }
    let html = "<script>import('./scene.js'); const item = {icon:'./icon.svg'};</script>";
    let names: BTreeSet<String> = resource_files(&folder, &folder, html, false).unwrap().into_keys().collect();
    let want: BTreeSet<String> = ["index.html", "scene.js", "ink.js", "layout.css", "icon.svg"].map(String::from).into();
    assert_eq!(names, want);
}

#[test]
fn embedded_notes_are_refused_unless_allowed() {
    let folder = temp_dir("notes");
    let html = r#"<template class="notes">private</template>"#;
    let err = resource_files(&folder, &folder, html, false).unwrap_err();
    assert!(err.contains(":::notes"), "{err}");
    assert!(resource_files(&folder, &folder, html, true).is_ok());
}

#[test]
fn remote_and_absolute_references_are_refused() {
    let folder = temp_dir("remote");
    for html in [r#"<img src="https://example.com/a.png">"#, r#"<link rel="stylesheet" href="/abs.css">"#] {
        let err = resource_files(&folder, &folder, html, false).unwrap_err();
        assert!(err.starts_with("오프라인 재생을 위해 리소스를 프로젝트 안에 저장하세요: "), "{err}");
    }
}

#[test]
fn a_missing_or_escaping_reference_is_refused() {
    let folder = temp_dir("escape");
    let err = resource_files(&folder, &folder, r#"<img src="missing.png">"#, false).unwrap_err();
    assert_eq!(err, "리소스를 찾을 수 없습니다: missing.png");
    assert!(resource_files(&folder, &folder, r#"<img src="../outside.png">"#, false).is_err());
}

#[test]
fn css_urls_and_srcset_are_followed() {
    let folder = temp_dir("css");
    fs::create_dir_all(folder.join("img")).unwrap();
    fs::write(folder.join("deck.css"), "body{background:url('img/bg.png')}").unwrap();
    fs::write(folder.join("img/bg.png"), "x").unwrap();
    fs::write(folder.join("small.png"), "x").unwrap();
    fs::write(folder.join("big.png"), "x").unwrap();
    let html = r#"<link rel="stylesheet" href="deck.css"><img srcset="small.png 1x, big.png 2x">"#;
    let names: BTreeSet<String> = resource_files(&folder, &folder, html, false).unwrap().into_keys().collect();
    assert!(names.contains("img/bg.png") && names.contains("small.png") && names.contains("big.png"), "{names:?}");
}

#[test]
fn theme_css_web_font_imports_are_dropped() {
    let folder = temp_dir("theme");
    fs::create_dir_all(folder.join("common")).unwrap();
    fs::write(folder.join("common/theme.css"),
              "@import url('https://fonts.example/a.css');\n:root{--x:1}\n").unwrap();
    let files = resource_files(&folder, &folder, r#"<link rel="stylesheet" href="./common/theme.css">"#, false).unwrap();
    let css = String::from_utf8(files["common/theme.css"].clone()).unwrap();
    assert!(!css.contains("fonts.example") && css.contains("--x"), "{css}");
    assert_eq!(strip_remote_imports("<style>\n  @import url(\"http://x/y.css\");\nbody{}\n</style>"), "<style>\nbody{}\n</style>");
}

#[test]
fn the_policy_goes_first_in_head() {
    let html = with_policy("<html><head><title>t</title></head></html>");
    assert!(html.starts_with(&format!(r#"<html><head><meta http-equiv="Content-Security-Policy" content="{POLICY}">"#)));
}

#[test]
fn link_rel_is_matched_by_token() {
    let folder = temp_dir("rel-tokens");
    for name in ["favicon.ico", "a.css", "b.css"] {
        fs::write(folder.join(name), "x").unwrap();
    }
    let html = r#"<link rel="shortcut icon" href="favicon.ico"><link rel="preload stylesheet" href="a.css"><link rel="Alternate Stylesheet" href="b.css">"#;
    let names: BTreeSet<String> = resource_files(&folder, &folder, html, false).unwrap().into_keys().collect();
    for name in ["favicon.ico", "a.css", "b.css"] {
        assert!(names.contains(name), "{name} missing from {names:?}");
    }
}

#[test]
fn page_references_are_percent_decoded_once() {
    let (local, _) = remarp_core::build::page_references(r#"<img src="img/my%20logo.png"><img src="/abs/a%2Bb.png">"#);
    assert!(local.contains(&"img/my logo.png".to_string()), "{local:?}");
    assert!(local.contains(&"/abs/a+b.png".to_string()), "{local:?}");
}

#[test]
fn css_urls_come_from_styles_not_from_displayed_code() {
    let folder = temp_dir("css-scope");
    fs::write(folder.join("bg.png"), "x").unwrap();
    fs::write(folder.join("inline.png"), "x").unwrap();
    // Inline code renders with quotes kept, so it reads like CSS but is slide text.
    let html = r#"<style>.a{background:url('bg.png')}</style><div style="background:url(inline.png)"></div><p><code>background: url('example.png');</code></p>"#;
    let names: BTreeSet<String> = resource_files(&folder, &folder, html, false).unwrap().into_keys().collect();
    assert!(names.contains("bg.png") && names.contains("inline.png"), "{names:?}");
    assert!(!names.contains("example.png"), "{names:?}");
}

#[test]
fn archify_pages_lose_their_web_font_links() {
    let folder = temp_dir("archify-fonts");
    fs::create_dir_all(folder.join("archify")).unwrap();
    fs::write(folder.join("archify/web.html"), concat!(
        "<html><head><link rel=\"preconnect\" href=\"https://fonts.gstatic.com\" crossorigin>\n",
        "<link href=\"https://fonts.googleapis.com/css2?family=JetBrains+Mono&display=swap\" rel=\"stylesheet\">\n",
        "</head><body>diagram</body></html>")).unwrap();
    let files = resource_files(&folder, &folder, r#"<iframe src="archify/web.html"></iframe>"#, false).unwrap();
    let page = String::from_utf8(files["archify/web.html"].clone()).unwrap();
    assert!(!page.contains("fonts.g") && page.contains("diagram"), "{page}");
}

#[test]
fn bare_relative_paths_assigned_in_scripts_are_collected() {
    let folder = temp_dir("bare");
    fs::create_dir_all(folder.join("images")).unwrap();
    fs::create_dir_all(folder.join("media")).unwrap();
    for name in ["images/logo.png", "media/poster.jpg", "layout.css"] {
        fs::write(folder.join(name), "").unwrap();
    }
    // A bare package import and strings that are not file paths stay out.
    let html = "<script>img.src = 'images/logo.png'; const v = {poster: \"media/poster.jpg\", src: 'none'};\
                new URL('layout.css', import.meta.url); frame.src = 'about:blank';</script>";
    let names: BTreeSet<String> = resource_files(&folder, &folder, html, false).unwrap().into_keys().collect();
    let want: BTreeSet<String> = ["index.html", "images/logo.png", "media/poster.jpg", "layout.css"].map(String::from).into();
    assert_eq!(names, want);
}

#[test]
fn bare_paths_assigned_in_a_script_file_resolve_against_the_page() {
    // A browser resolves img.src = 'images/logo.png' inside scripts/load.js against the document;
    // the module import beside it stays relative to the script.
    let folder = temp_dir("bare-page");
    fs::create_dir_all(folder.join("images")).unwrap();
    fs::create_dir_all(folder.join("scripts")).unwrap();
    fs::write(folder.join("images/logo.png"), "").unwrap();
    fs::write(folder.join("scripts/util.js"), "").unwrap();
    fs::write(folder.join("scripts/load.js"), "import './util.js';\nimg.src = 'images/logo.png';\n").unwrap();
    let html = r#"<script type="module" src="scripts/load.js"></script>"#;
    let names: BTreeSet<String> = resource_files(&folder, &folder, html, false).unwrap().into_keys().collect();
    let want: BTreeSet<String> = ["index.html", "scripts/load.js", "scripts/util.js", "images/logo.png"].map(String::from).into();
    assert_eq!(names, want);
}

#[test]
fn a_script_shared_by_two_pages_resolves_bare_paths_against_each_page() {
    // index.html and deck/page.html both load scripts/load.js; its img.src = 'images/logo.png'
    // means images/logo.png for one page and deck/images/logo.png for the other.
    let folder = temp_dir("bare-shared");
    for dir in ["images", "scripts", "deck/images"] {
        fs::create_dir_all(folder.join(dir)).unwrap();
    }
    fs::write(folder.join("images/logo.png"), "").unwrap();
    fs::write(folder.join("deck/images/logo.png"), "").unwrap();
    fs::write(folder.join("scripts/load.js"), "img.src = 'images/logo.png';\n").unwrap();
    fs::write(folder.join("deck/page.html"), r#"<script src="../scripts/load.js"></script>"#).unwrap();
    let html = r#"<script src="scripts/load.js"></script><iframe src="deck/page.html"></iframe>"#;
    let names: BTreeSet<String> = resource_files(&folder, &folder, html, false).unwrap().into_keys().collect();
    let want: BTreeSet<String> = ["index.html", "deck/page.html", "scripts/load.js", "images/logo.png", "deck/images/logo.png"]
        .map(String::from).into();
    assert_eq!(names, want);
}

#[test]
fn note_text_in_the_presenter_notes_block_is_not_a_resource() {
    // A built deck keeps notes as JSON in a script; a note quoting code is text, not a reference.
    let folder = temp_dir("notes-code");
    let html = "<script>\n  const presenterNotes = {\n    1: \"img.src = 'images/logo.png' 라고 씁니다\",\n  };\n</script>";
    let names: BTreeSet<String> = resource_files(&folder, &folder, html, true).unwrap().into_keys().collect();
    assert_eq!(names, BTreeSet::from(["index.html".to_string()]));
}

#[test]
fn an_empty_presenter_notes_block_strips_nothing_after_it() {
    // The compiler writes `{};` on one line when there are no notes; code after it still counts.
    let folder = temp_dir("notes-empty");
    fs::write(folder.join("scene.js"), "").unwrap();
    let html = "<script>\nconst presenterNotes = {};\nimport('./scene.js');\nif (x) {\n  };\n</script>";
    let names: BTreeSet<String> = resource_files(&folder, &folder, html, true).unwrap().into_keys().collect();
    assert_eq!(names, BTreeSet::from(["index.html".to_string(), "scene.js".to_string()]));
}

#[test]
fn policy_goes_into_any_head_tag() {
    for page in ["<html><head lang=\"ko\"><title>t</title></head></html>", "<html><body>x</body></html>", "<p>bare</p>"] {
        let out = with_policy(page);
        assert_eq!(with_policy(&out), out);
        assert_eq!(out.matches("Content-Security-Policy").count(), 1, "{out}");
        assert!(out.find("Content-Security-Policy").unwrap() < out.find("</head>").unwrap_or(usize::MAX).min(out.len()), "{out}");
    }
}

#[test]
fn republishing_replaces_existing_policy_once() {
    let meta = format!(r#"<meta http-equiv="Content-Security-Policy" content="{POLICY}">"#);
    let head = r#"<HTML><HEAD data-label="a > b">"#;
    let other = r#"<meta charset="utf-8"><meta http-equiv="Content-Security-Policy-Report-Only" content="report">"#;
    let old = r#"<META content="old > value" HTTP-EQUIV = 'content-security-policy' />"#;
    let tail = r#"</HEAD><body>발표</body></HTML>"#;
    for existing in [old.to_string(), format!("{meta}{meta}"), "<meta http-equiv=Content-Security-Policy content=old>".into()] {
        let once = with_policy(&format!("{head}{other}{existing}{tail}"));
        assert_eq!(once, format!("{head}{meta}{other}{tail}"));
        assert_eq!(with_policy(&once), once);
    }
}

#[test]
fn policy_examples_are_preserved() {
    let example = r#"<meta http-equiv="Content-Security-Policy" content="sample">"#;
    let examples = format!("<!--{example}--><script>let text = '{example}'</script><template>{example}</template>");
    let page = format!("<head>{examples}</head><body>{example}</body>");
    let once = with_policy(&page);
    assert!(once.contains(&examples));
    assert!(once.contains(&format!("<body>{example}</body>")));
    assert_eq!(once.matches(POLICY).count(), 1);
    assert_eq!(with_policy(&once), once);
}
