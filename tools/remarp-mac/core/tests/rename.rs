//! Renaming a working copy: only its name changes. The original file keeps its name, place and
//! bytes; the generation, edits and history stay; saves, reloads and reopening keep the name.
mod common;
use std::fs;
use std::os::unix::io::AsRawFd;
use std::path::{Path, PathBuf};
use std::time::Duration;

use common::*;
use remarp_core::library::{Library, NAME_LIMIT};
use serde_json::{json, Value};

/// A copy of the example deck in its own folder, so the test can watch the original.
fn example_copy(label: &str) -> PathBuf {
    let dir = temp_dir(label);
    let file = dir.join("example.remarp.md");
    fs::copy(example(), &file).unwrap();
    file
}

fn head(lib: &Library, id: &str) -> Value {
    serde_json::from_str(&fs::read_to_string(lib.root.join(id).join("head.json")).unwrap()).unwrap()
}

fn listed(lib: &Library, id: &str) -> Value {
    lib.recent().unwrap().as_array().unwrap().iter().find(|item| item["id"] == id).cloned().unwrap()
}

fn id(deck: &Value) -> String {
    deck["id"].as_str().unwrap().to_string()
}

/// Every file name in `dir` (sorted), to show nothing was moved, added or renamed there.
fn names(dir: &Path) -> Vec<String> {
    let mut all: Vec<String> = fs::read_dir(dir).unwrap().flatten().map(|e| e.file_name().to_string_lossy().into_owned()).collect();
    all.sort();
    all
}

#[test]
fn renaming_changes_only_the_name_and_keeps_the_original_file() {
    let lib = library("rename-md");
    let origin = example_copy("rename-md-src");
    let bytes = fs::read(&origin).unwrap();
    let before_names = names(origin.parent().unwrap());
    let deck = lib.import_path(&origin).unwrap();
    let edited = save(&lib, &deck, 0, None, Some("저장한 노트"), "", false).unwrap();
    let before = head(&lib, &id(&deck));
    let source_title = edited["title"].clone();

    let renamed = lib.rename(&id(&deck), "  고객 발표 – 1차  ").unwrap();
    assert_eq!(renamed["title"], "고객 발표 – 1차", "the name is trimmed");
    assert_eq!(renamed["source_title"], source_title, "the title the import gave stays apart from the name");
    assert_eq!(renamed["named"], true);
    assert_eq!(renamed["generation"], edited["generation"], "no new generation");
    assert_eq!(renamed["edited"], true, "the edited mark stays");
    assert_eq!(renamed["slides"][0]["notes"], "저장한 노트", "saved edits stay");
    assert_eq!(renamed["origin"], edited["origin"]);
    let after = head(&lib, &id(&deck));
    for key in ["gen", "hash", "origin", "edited", "version", "title"] {
        assert_eq!(after[key], before[key], "head.json keeps {key}");
    }
    assert_eq!(after["name"], "고객 발표 – 1차");
    assert_eq!(fs::read(&origin).unwrap(), bytes, "the original's bytes are untouched");
    assert_eq!(names(origin.parent().unwrap()), before_names, "nothing is moved or renamed beside the original");

    let item = listed(&lib, &id(&deck));
    assert_eq!(item["title"], "고객 발표 – 1차");
    assert_eq!(item["source_title"], source_title);
    assert_eq!(item["origin"], origin.to_string_lossy().as_ref());

    // Saving, reopening and reloading from the original keep the name.
    let saved = save(&lib, &renamed, 1, None, Some("다른 노트"), "", false).unwrap();
    assert_eq!(saved["title"], "고객 발표 – 1차");
    assert_eq!(lib.open(&id(&deck)).unwrap()["title"], "고객 발표 – 1차");
    let reloaded = lib.reload(&id(&deck)).unwrap();
    assert_eq!(reloaded["title"], "고객 발표 – 1차");
    assert_eq!(reloaded["source_title"], "example.remarp.md", "a reload refreshes the source title only");
    assert_eq!(listed(&lib, &id(&deck))["title"], "고객 발표 – 1차");
    assert_eq!(fs::read(&origin).unwrap(), bytes);

    // The same name again writes nothing.
    let stamp = fs::metadata(lib.root.join(id(&deck)).join("head.json")).unwrap().modified().unwrap();
    std::thread::sleep(Duration::from_millis(20));
    lib.rename(&id(&deck), "고객 발표 – 1차").unwrap();
    assert_eq!(fs::metadata(lib.root.join(id(&deck)).join("head.json")).unwrap().modified().unwrap(), stamp);
}

#[test]
fn a_v1_save_that_rewrites_the_title_keeps_the_name() {
    let source = manifest().join("../../../tests/fixtures/remarp-v1/basic");
    let folder = temp_dir("rename-v1");
    fs::create_dir(folder.join("assets")).unwrap();
    for path in ["index.html", "deck.css", "assets/pixel.svg"] {
        fs::copy(source.join(path), folder.join(path)).unwrap();
    }
    let page = fs::read(folder.join("index.html")).unwrap();
    let lib = library("rename-v1");
    let draft = lib.import_path(&folder).unwrap();
    let renamed = lib.rename(&id(&draft), "v1 이름").unwrap();
    let body = renamed["slides"][0]["body"].as_str().unwrap().replace("포맷 소개", "New title");
    let saved = save(&lib, &renamed, 0, Some(&body), None, "", false).unwrap();
    assert_eq!(saved["title"], "v1 이름", "commit_v1 rewrites the source title, not the name");
    assert_eq!(saved["slides"][0]["title"], "New title");
    assert_eq!(fs::read(folder.join("index.html")).unwrap(), page, "the original page is untouched");
}

#[test]
fn a_page_deck_keeps_its_name_through_a_text_save_and_a_reload() {
    let lib = library("rename-page");
    let dir = temp_dir("rename-page-src");
    let html = dir.join("deck.html");
    fs::copy(manifest().join("../tests/fixtures/page/deck.html"), &html).unwrap();
    for rel in ["css/look.css", "img/dot.svg"] {
        fs::create_dir_all(dir.join(rel).parent().unwrap()).unwrap();
        fs::copy(manifest().join("../tests/fixtures/page").join(rel), dir.join(rel)).unwrap();
    }
    let bytes = fs::read(&html).unwrap();
    let deck = lib.import_path(&html).unwrap();
    assert_eq!(deck["kind"], "page");
    let renamed = lib.rename(&id(&deck), "페이지 덱").unwrap();
    assert_eq!(renamed["kind"], "page");
    let was = renamed["slides"][1]["texts"][0]["text"].clone();
    let saved = lib.save(&json!({"id": renamed["id"], "generation": renamed["generation"], "index": 1,
                                 "texts": [{"node": 0, "text": "Renamed page", "was": was}]})).unwrap();
    assert_eq!(saved["title"], "페이지 덱");
    assert_eq!(fs::read(&html).unwrap(), bytes, "renaming and saving never write the original page");
    assert_eq!(lib.reload(&id(&deck)).unwrap()["title"], "페이지 덱");
}

#[test]
fn bad_names_and_unknown_copies_are_refused_without_a_write() {
    let lib = library("rename-bad");
    let deck = lib.import_path(&example_copy("rename-bad-src")).unwrap();
    let before = fs::read(lib.root.join(id(&deck)).join("head.json")).unwrap();
    for (name, says) in [("", "입력"), ("   ", "입력"), ("첫 줄\n둘째 줄", "줄바꿈"), ("탭\t이름", "제어 문자"),
                         ("줄\u{2028}구분", "줄바꿈"), ("문단\u{2029}구분", "줄바꿈"), ("다음\u{85}줄", "줄바꿈")] {
        let err = lib.rename(&id(&deck), name).unwrap_err();
        assert!(err.contains(says), "{name:?}: {err}");
    }
    let long = "가".repeat(NAME_LIMIT + 1);
    assert!(lib.rename(&id(&deck), &long).unwrap_err().contains(&NAME_LIMIT.to_string()));
    assert_eq!(fs::read(lib.root.join(id(&deck)).join("head.json")).unwrap(), before, "a refused name writes nothing");
    assert_eq!(lib.rename(&id(&deck), &"가".repeat(NAME_LIMIT)).unwrap()["title"], "가".repeat(NAME_LIMIT));
    lib.rename(&id(&deck), "원래대로").unwrap();
    assert_ne!(fs::read(lib.root.join(id(&deck)).join("head.json")).unwrap(), before);

    assert!(lib.rename("url:https://example.com/deck/", "이름").is_err(), "an address is not a working copy");
    assert!(lib.rename("../escape", "이름").is_err());
    assert!(lib.rename(&"0".repeat(32), "이름").unwrap_err().contains("찾을 수 없습니다"));
    assert!(!lib.root.join("0".repeat(32)).exists(), "a rename never creates a copy");
}

#[test]
fn a_copy_that_cannot_be_read_is_not_renamed() {
    let lib = library("rename-damaged");
    let deck = lib.import_path(&example_copy("rename-damaged-src")).unwrap();
    let folder = lib.root.join(id(&deck));
    let data = folder.join(deck["generation"].as_str().unwrap()).join("data.json");
    fs::write(&data, b"{ not json").unwrap();
    let before = fs::read(folder.join("head.json")).unwrap();
    assert!(lib.rename(&id(&deck), "손상된 작업본").is_err(), "the reply cannot be made from a damaged generation");
    assert_eq!(fs::read(folder.join("head.json")).unwrap(), before, "head.json is not renamed behind the error");
    assert!(head(&lib, &id(&deck)).get("name").is_none());
    assert_eq!(names(&folder).iter().filter(|n| n.starts_with("head")).count(), 1, "no temporary head is left");
}

#[test]
fn a_rename_waits_for_the_copys_lock() {
    let lib = library("rename-lock");
    let deck = lib.import_path(&example_copy("rename-lock-src")).unwrap();
    let lock = fs::OpenOptions::new().create(true).append(true).open(lib.root.join(id(&deck)).join("lock")).unwrap();
    // SAFETY: flock on a descriptor this test owns; released below by LOCK_UN.
    assert_eq!(unsafe { libc::flock(lock.as_raw_fd(), libc::LOCK_EX) }, 0);
    let root = lib.root.clone();
    let copy = id(&deck);
    let renaming = std::thread::spawn(move || Library::new(root, PathBuf::new()).rename(&copy, "잠금 뒤 이름"));
    std::thread::sleep(Duration::from_millis(300));
    assert!(head(&lib, &id(&deck))["name"].is_null(), "nothing is written while another operation holds the lock");
    // SAFETY: as above.
    assert_eq!(unsafe { libc::flock(lock.as_raw_fd(), libc::LOCK_UN) }, 0);
    assert_eq!(renaming.join().unwrap().unwrap()["title"], "잠금 뒤 이름");
    assert_eq!(head(&lib, &id(&deck))["name"], "잠금 뒤 이름");
}

#[test]
fn the_core_call_renames_by_id() {
    let lib = library("rename-call");
    let deck = lib.import_path(&example_copy("rename-call-src")).unwrap();
    std::env::set_var("REMARP_LIBRARY", &lib.root);
    let reply: Value = serde_json::from_str(&remarp_core::call(&json!({"op": "rename", "id": deck["id"], "name": "호출 이름"}).to_string())).unwrap();
    assert_eq!(reply["ok"], true, "{reply}");
    assert_eq!(reply["result"]["title"], "호출 이름");
    let refused: Value = serde_json::from_str(&remarp_core::call(&json!({"op": "rename", "id": deck["id"], "name": ""}).to_string())).unwrap();
    assert_eq!(refused["ok"], false);
}
