//! An HTML page Remarp did not build, edited in place: staged, committed with the text WebKit
//! showed, saved into the working copy and written back, every other byte kept.
mod common;
use std::fs;
use std::path::{Path, PathBuf};

use common::*;
use remarp_core::htmlpage;
use serde_json::{json, Value};

fn fixtures() -> PathBuf {
    manifest().join("../tests/fixtures/general")
}

/// Copy a fixture (file or folder) into a fresh directory and return the page to import.
fn copy(name: &str, label: &str) -> PathBuf {
    let dir = temp_dir(label);
    let from = fixtures().join(name);
    if from.is_dir() {
        copy_dir(&from, &dir.join(name));
        dir.join(name).join("index.html")
    } else {
        fs::copy(&from, dir.join(name)).unwrap();
        dir.join(name)
    }
}

fn copy_dir(from: &Path, to: &Path) {
    fs::create_dir_all(to).unwrap();
    for item in fs::read_dir(from).unwrap().flatten() {
        let target = to.join(item.file_name());
        if item.path().is_dir() { copy_dir(&item.path(), &target) } else { fs::copy(item.path(), target).unwrap(); }
    }
}

/// What WebKit would show for a page whose scripts leave its text alone: every static node, the
/// slide given by `slide_of`.
fn shown_static(page: &str, slide_of: impl Fn(usize, &htmlpage::Node) -> i64) -> Value {
    let nodes = htmlpage::nodes(page).unwrap();
    Value::Array(nodes.iter().enumerate().map(|(k, n)| json!({
        "slide": slide_of(k, n), "text": n.text.clone().unwrap_or_default().replace("\r\n", "\n"), "dynamic": false,
    })).collect())
}

fn stage_and_commit(lib: &remarp_core::library::Library, html: &Path, slides: usize, shown: &Value) -> Value {
    let staged = lib.import_path(html).unwrap();
    let probe = &staged["probe"];
    let rows: Vec<Value> = (0..slides).map(|i| json!({"title": format!("s{i}"), "notes": ""})).collect();
    lib.commit_probe(probe["id"].as_str().unwrap(), probe["generation"].as_str().unwrap(), &Value::Array(rows), shown).unwrap()
}

fn edit(lib: &remarp_core::library::Library, deck: &Value, index: usize, row: usize, text: &str) -> Result<Value, String> {
    let was = deck["slides"][index]["texts"][row]["text"].as_str().unwrap().to_string();
    lib.save(&json!({"id": deck["id"], "generation": deck["generation"], "index": index,
                     "texts": [{"node": row, "text": text, "was": was}]}))
}

#[test]
fn a_foreign_page_is_edited_in_place_and_written_back_byte_for_byte() {
    let lib = library("general-scroll");
    let html = copy("scroll.html", "general-scroll");
    let original = fs::read(&html).unwrap();
    let page = String::from_utf8(original.clone()).unwrap();
    // Nav links outside the slides; four blocks: header and three sections.
    let shown = shown_static(&page, |k, _| if k < 3 { -1 } else { ((k - 3) / 3).min(3) as i64 });
    let deck = stage_and_commit(&lib, &html, 4, &shown);
    assert_eq!(deck["kind"], "html");
    assert_eq!(deck["editable"], true);
    assert!(deck["notice"].as_str().unwrap().contains("원본 그대로"), "{}", deck["notice"]);
    let first = deck["slides"][0]["texts"].as_array().unwrap();
    assert_eq!(first[0]["text"], "Serverless 도입 리뷰");
    assert_eq!(first[1]["text"], "2026년 하반기 아키텍처 점검 & 제안");

    // No Remarp runtime would skip a hidden slide of this page, so hiding is refused.
    assert_eq!((deck["hide_refusal"].as_str(), deck["slides"][0]["hidden"].as_bool()), (Some(remarp_core::library::NOT_HIDEABLE), Some(false)));
    let hide = json!({"id": deck["id"], "generation": deck["generation"], "index": 0, "hidden": true});
    assert_eq!(lib.set_hidden(&hide).unwrap_err(), remarp_core::library::NOT_HIDEABLE);

    // A save changes the working copy only.
    let saved = edit(&lib, &deck, 0, 1, "2027년 <계획> & 제안").unwrap();
    assert_eq!(saved["slides"][0]["texts"][1]["text"], "2027년 <계획> & 제안");
    assert_eq!(fs::read(&html).unwrap(), original, "saving leaves the original");

    // Writing back replaces exactly that node.
    let written = lib.write_origin(&json!({"id": saved["id"], "generation": saved["generation"]})).unwrap();
    assert_eq!(written["written"], true);
    let after = fs::read_to_string(&html).unwrap();
    let old = "2026년 하반기 아키텍처 점검 &amp; 제안";
    let new = "2027년 &lt;계획&gt; &amp; 제안";
    let at = page.find(old).unwrap();
    assert_eq!(&after[..at], &page[..at], "bytes before the node are kept");
    assert_eq!(&after[at + new.len()..], &page[at + old.len()..], "bytes after the node are kept");
    assert_eq!(&after[at..at + new.len()], new);
    let backup = written["backup"].as_str().unwrap();
    assert_eq!(fs::read(backup).unwrap(), original, "the backup holds the original bytes");
}

#[test]
fn script_text_is_listed_read_only_and_refused() {
    let lib = library("general-dynamic");
    let html = copy("dynamic.html", "general-dynamic");
    let page = fs::read_to_string(&html).unwrap();
    // As WebKit shows it: the clock and the greeting changed, the list was generated.
    let shown = json!([
        {"slide": 0, "text": "실시간 운영 현황", "dynamic": false},
        {"slide": 0, "text": "12:00:01", "dynamic": true},
        {"slide": 0, "text": "안녕하세요", "dynamic": false},
        {"slide": 0, "text": "이 문장은 파일에 그대로 있습니다.", "dynamic": false},
        {"slide": 1, "text": "장애 목록", "dynamic": false},
        {"slide": 1, "text": "결제 API 지연 (해결)", "dynamic": false},
        {"slide": 1, "text": "로그 수집 누락 (진행 중)", "dynamic": false},
        {"slide": 1, "text": "목록은 스크립트가 데이터에서 만듭니다.", "dynamic": false},
        {"slide": 2, "text": "정리", "dynamic": false},
        {"slide": 2, "text": "다음 점검은 금요일입니다.", "dynamic": false},
    ]);
    let deck = stage_and_commit(&lib, &html, 3, &shown);
    let rows = deck["slides"][0]["texts"].as_array().unwrap();
    let summary: Vec<(String, bool)> = rows.iter().map(|r| (r["text"].as_str().unwrap().to_string(), r["editable"].as_bool().unwrap())).collect();
    assert_eq!(summary.iter().filter(|r| r.1).map(|r| r.0.as_str()).collect::<Vec<_>>(), ["실시간 운영 현황", "이 문장은 파일에 그대로 있습니다."]);
    let reasons: Vec<&str> = rows.iter().filter(|r| r["editable"] == false).map(|r| r["reason"].as_str().unwrap()).collect();
    assert!(reasons.contains(&htmlpage::HIDDEN) && reasons.contains(&htmlpage::GENERATED), "{reasons:?}");
    let generated = &deck["slides"][1]["texts"][1];
    assert_eq!((generated["editable"].as_bool(), generated["reason"].as_str()), (Some(false), Some(htmlpage::GENERATED)));
    // A read-only row is refused by the core too, whatever the app sends.
    let hidden = rows.iter().position(|r| r["text"] == "Hello").unwrap();
    let err = edit(&lib, &deck, 0, hidden, "Bye").unwrap_err();
    assert!(err.contains("고칠 수 없습니다"), "{err}");
    assert_eq!(fs::read_to_string(&html).unwrap(), page);
}

#[test]
fn a_page_without_safe_text_stays_presenting_only() {
    let lib = library("general-none");
    let html = copy("jsdeck.html", "general-none");
    let shown = json!([{"slide": 0, "text": "made by a script", "dynamic": false}]);
    let deck = stage_and_commit(&lib, &html, 4, &shown);
    assert_eq!(deck["kind"], "foreign");
    assert_eq!(deck["editable"], false);
    // Without texts (an older probe) as before.
    let deck = stage_and_commit(&lib, &html, 4, &Value::Null);
    assert_eq!(deck["kind"], "foreign");
}

#[test]
fn crlf_pages_and_relative_assets_keep_their_bytes() {
    let lib = library("general-relative");
    let html = copy("relative", "general-relative");
    let crlf = fs::read_to_string(&html).unwrap().replace("\r\n", "\n").replace('\n', "\r\n");
    fs::write(&html, &crlf).unwrap();
    let assets: Vec<(PathBuf, Vec<u8>)> = ["css/deck.css", "js/deck.js", "img/logo.svg"].iter()
        .map(|f| { let p = html.parent().unwrap().join(f); let b = fs::read(&p).unwrap(); (p, b) }).collect();
    let nodes = htmlpage::nodes(&crlf).unwrap();
    let shown = shown_static(&crlf, |_, n| match n.label.as_str() { "button.nav" => -1, _ => 0 });
    let deck = stage_and_commit(&lib, &html, 3, &shown);
    assert_eq!(deck["kind"], "html");
    // The bundle carries the relative files the page links.
    let public = PathBuf::from(deck["entry"].as_str().unwrap()).parent().unwrap().to_path_buf();
    assert!(public.join("css/deck.css").is_file() && public.join("img/logo.svg").is_file() && public.join("js/deck.js").is_file());
    let row = deck["slides"][0]["texts"].as_array().unwrap().iter().position(|r| r["text"] == "Twelve teams write to").unwrap();
    let saved = edit(&lib, &deck, 0, row, "Thirteen teams\nwrite to").unwrap();
    lib.write_origin(&json!({"id": saved["id"], "generation": saved["generation"]})).unwrap();
    let after = fs::read_to_string(&html).unwrap();
    assert_eq!(after, crlf.replacen("Twelve teams write to", "Thirteen teams\r\nwrite to", 1), "a typed line break follows CRLF");
    assert_eq!(htmlpage::nodes(&after).unwrap().len(), nodes.len());
    for (path, bytes) in assets {
        assert_eq!(fs::read(&path).unwrap(), bytes, "{} is untouched", path.display());
    }
}

#[test]
fn a_changed_original_is_a_conflict() {
    let lib = library("general-conflict");
    let html = copy("snap.html", "general-conflict");
    let page = fs::read_to_string(&html).unwrap();
    let shown = shown_static(&page, |k, _| (k / 3).min(3) as i64);
    let deck = stage_and_commit(&lib, &html, 4, &shown);
    let saved = edit(&lib, &deck, 0, 0, "QBR").unwrap();
    let theirs = page.replace("Two headcount", "Three headcount");
    fs::write(&html, &theirs).unwrap();
    let err = lib.write_origin(&json!({"id": saved["id"], "generation": saved["generation"]})).unwrap_err();
    assert_eq!(err, remarp_core::library::ORIGIN_CHANGED);
    assert_eq!(fs::read_to_string(&html).unwrap(), theirs, "the other change is kept");
}

#[test]
fn a_title_tidied_by_the_adapter_follows_its_edited_heading() {
    let lib = library("general-title");
    let dir = temp_dir("general-title");
    let html = dir.join("title.html");
    fs::write(&html, "<body><section><h1>Quarterly\n   review</h1><p>Body text.</p></section>\
        <section><h2>Next</h2><p>More.</p></section></body>").unwrap();
    let page = fs::read_to_string(&html).unwrap();
    let shown = shown_static(&page, |k, _| (k / 2) as i64);
    let staged = lib.import_path(&html).unwrap();
    let probe = &staged["probe"];
    // The adapter collapses the heading's line break and spaces into one space.
    let rows = json!([{"title": "Quarterly review", "notes": ""}, {"title": "Next", "notes": ""}]);
    let deck = lib.commit_probe(probe["id"].as_str().unwrap(), probe["generation"].as_str().unwrap(), &rows, &shown).unwrap();
    assert_eq!(deck["kind"], "html");
    let saved = edit(&lib, &deck, 0, 0, "Annual review").unwrap();
    assert_eq!(saved["slides"][0]["title"], "Annual review");
}
