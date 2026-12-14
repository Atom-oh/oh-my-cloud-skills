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
    let deck = lib.import_path(&compile(&dir.join("deck.md"), &dir)).unwrap();
    assert_eq!(deck["editable"], true);
    assert_eq!(deck["slides"][0]["notes"], NOTE);
    assert!(deck.get("notice").map_or(true, |n| n.is_null()));
}

#[test]
fn source_in_the_parent_of_the_default_slides_folder_opens_editable() {
    let lib = library("html-parent");
    let dir = project("html-parent");
    let deck = lib.import_path(&compile(&dir.join("deck.md"), &dir.join("slides"))).unwrap();
    assert_eq!(deck["editable"], true);
}

#[test]
fn html_without_its_source_opens_for_presenting_only() {
    let lib = library("html-only");
    let dir = project("html-only");
    let html = compile(&dir.join("deck.md"), &dir.join("out/share"));
    fs::remove_file(dir.join("deck.md")).unwrap();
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
    let mut text = read(&dir.join("deck.md"));
    text.push_str("\n![없는 그림](missing.png)\n");
    fs::write(dir.join("deck.md"), text).unwrap();
    let deck = lib.import_path(&html).unwrap();
    assert_eq!(deck["editable"], false);
    assert!(deck["notice"].as_str().unwrap().contains("missing.png"), "{}", deck["notice"]);
    assert_eq!(deck["slides"].as_array().unwrap().len(), 2);
}

#[test]
fn html_not_made_by_remarp_is_refused() {
    let lib = library("html-plain");
    let page = temp_dir("html-plain").join("page.html");
    fs::write(&page, "<!doctype html><html><head><title>x</title></head><body>hi</body></html>").unwrap();
    let err = lib.import_path(&page).unwrap_err();
    assert!(err.contains("Remarp로 만든 HTML"), "{err}");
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
}

#[test]
fn reload_of_a_presenting_only_html_picks_up_the_changed_page() {
    let lib = library("html-reload");
    let dir = project("html-reload");
    let html = compile(&dir.join("deck.md"), &dir.join("out/share"));
    fs::remove_file(dir.join("deck.md")).unwrap();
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
    fs::copy(&html, dir.join("out/page.html")).unwrap();
    std::os::unix::fs::symlink(dir.join("out/page.html"), dir.join("out/deck.md")).unwrap();
    let deck = lib.import_path(&dir.join("out/page.html")).unwrap();
    assert_eq!(deck["editable"], false);
    assert!(deck["notice"].as_str().is_some_and(|n| !n.is_empty()));
}
