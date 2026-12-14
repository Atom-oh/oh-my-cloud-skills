//! Working copies: import, open, save, recent, delete (ported from the Python workspace tests).
mod common;
use std::fs;

use common::*;
use serde_json::{json, Value};

#[test]
fn import_keeps_notes_out_of_the_audience_html() {
    let lib = library("import");
    let deck = lib.import_path(&example()).unwrap();
    assert_eq!(deck["slides"].as_array().unwrap().len(), 2);
    assert_eq!(deck["slides"][0]["notes"], NOTE);
    assert_eq!(deck["editable"], true);
    let html = read(&entry(&deck));
    assert!(!html.contains("발표자 전용 메모"));
    assert!(html.contains("Content-Security-Policy"));
}

#[test]
fn notes_only_save_changes_notes_and_keeps_the_body() {
    let lib = library("notes");
    let deck = lib.import_path(&example()).unwrap();
    let saved = save(&lib, &deck, 0, None, Some("발표자만 보는 원고"), "", false).unwrap();
    assert_eq!(saved["slides"][0]["notes"], "발표자만 보는 원고");
    assert_eq!(saved["slides"][0]["body"], deck["slides"][0]["body"]);
    assert_ne!(saved["generation"], deck["generation"]);
    assert!(!read(&entry(&saved)).contains("발표자만 보는 원고"));
}

#[test]
fn notes_cannot_hold_block_or_slide_separators() {
    let lib = library("separators");
    let deck = lib.import_path(&example()).unwrap();
    let err = save(&lib, &deck, 1, None, Some("비공개\n:::\n노트의 나머지"), "", false).unwrap_err();
    assert!(err.contains("구분자"), "{err}");
}

#[test]
fn body_and_size_save_rebuilds_the_deck() {
    let lib = library("body");
    let deck = lib.import_path(&example()).unwrap();
    let saved = save(&lib, &deck, 1, Some("## 수정된 제목\n\n- 현장에서 변경"), None, "30", false).unwrap();
    let html = read(&entry(&saved));
    assert!(html.contains("수정된 제목"));
    assert!(html.contains("font-size:30px"));
    // The size targets the edited slide: index 1 is the compiler's data-remarp-id "s1".
    let rule = html.find("font-size:30px").unwrap();
    assert!(html[..rule].rfind(r#"[data-remarp-id="s1"]"#).is_some_and(|at| rule - at < 200), "selector of the edited slide");
    assert!(html.contains(r#"data-remarp-id="s1""#) && html.contains("수정된 제목"));
    assert_eq!(saved["sizes"], json!({"1": 30}));
    assert_eq!(saved["slides"][1]["title"], "수정된 제목");
}

#[test]
fn size_outside_10_to_96_is_refused() {
    let lib = library("size");
    let deck = lib.import_path(&example()).unwrap();
    assert!(save(&lib, &deck, 1, None, None, "9", false).is_err());
    assert!(save(&lib, &deck, 1, None, None, "abc", false).is_err());
}

#[test]
fn a_stale_generation_is_a_conflict() {
    let lib = library("stale");
    let deck = lib.import_path(&example()).unwrap();
    save(&lib, &deck, 1, Some("## 첫 편집"), None, "", false).unwrap();
    let err = save(&lib, &deck, 1, Some("## 두 번째 편집"), None, "", false).unwrap_err();
    assert_eq!(err, "작업본이 변경되었습니다. 다시 열어 확인하세요.");
}

#[test]
fn a_missing_resource_keeps_the_previous_generation() {
    let lib = library("missing");
    let deck = lib.import_path(&example()).unwrap();
    let err = save(&lib, &deck, 1, Some("## 누락\n\n![img](missing.png)"), None, "", false).unwrap_err();
    assert!(err.contains("리소스"), "{err}");
    let again = lib.open(deck["id"].as_str().unwrap()).unwrap();
    assert_eq!(again["generation"], deck["generation"]);
}

#[test]
fn crlf_unicode_assets_and_deck_scope_survive_a_save() {
    let lib = library("crlf");
    let dir = temp_dir("crlf-src");
    fs::write(dir.join("image.png"), b"image fixture").unwrap();
    let original = read(&example()).replace("## 공유와 편집", "## 그림 🫐\n\n![로컬](image.png)").replace('\n', "\r\n");
    let source = dir.join("slides.remarp.md");
    fs::write(&source, &original).unwrap();
    let deck = lib.import_path(&source).unwrap();
    assert_eq!(fs::read(entry(&deck).with_file_name("image.png")).unwrap(), b"image fixture");
    let body = format!("{}\n\n문장 추가", deck["slides"][1]["body"].as_str().unwrap());
    let saved = save(&lib, &deck, 1, Some(&body), None, "27", true).unwrap();
    assert_eq!(saved["sizes"], json!({"all": 27}));
    assert_eq!(read(&source), original, "the original file is never written");
    assert_eq!(fs::read(entry(&saved).with_file_name("image.png")).unwrap(), b"image fixture");
    let data: Value = serde_json::from_str(&read(&entry(&saved).parent().unwrap().parent().unwrap().join("data.json"))).unwrap();
    let text = data["private"]["sources"]["slides.remarp.md"].as_str().unwrap();
    assert!(text.contains("문장 추가\r\n") || text.contains("\r\n문장 추가"), "line endings stay CRLF");
    assert!(text.contains("🫐"));
}

#[test]
fn recent_is_newest_first_and_survives_a_moved_source() {
    let lib = library("recent");
    let dir = temp_dir("recent-src");
    let first = dir.join("first.remarp.md");
    fs::copy(example(), &first).unwrap();
    let a = lib.import_path(&first).unwrap();
    std::thread::sleep(std::time::Duration::from_millis(20));
    let b = lib.import_path(&example()).unwrap();
    fs::remove_file(&first).unwrap();
    let items = lib.recent().unwrap();
    assert_eq!(items[0]["id"], b["id"]);
    assert_eq!(items[1]["id"], a["id"]);
    assert_eq!(lib.open(a["id"].as_str().unwrap()).unwrap()["slides"][0]["notes"], NOTE);
}

#[test]
fn a_folder_imports_every_block_and_the_presentation_file() {
    let lib = library("folder");
    let dir = temp_dir("folder-src");
    fs::copy(example(), dir.join("01-first.md")).unwrap();
    fs::copy(example(), dir.join("02-second.md")).unwrap();
    let deck = lib.import_path(&dir).unwrap();
    assert_eq!(deck["slides"].as_array().unwrap().len(), 4);
    assert_eq!(deck["editable"], true);
}

#[test]
fn delete_removes_the_working_copy() {
    let lib = library("delete");
    let deck = lib.import_path(&example()).unwrap();
    let id = deck["id"].as_str().unwrap();
    lib.delete(id).unwrap();
    assert!(lib.open(id).is_err());
    assert!(lib.recent().unwrap().as_array().unwrap().is_empty());
}

#[test]
fn ids_outside_the_library_are_refused() {
    let lib = library("ids");
    assert!(lib.open("../etc").is_err());
    assert!(lib.delete("..").is_err());
}

/// A copy of the example deck the test can change, in its own folder.
fn editable_source(label: &str) -> std::path::PathBuf {
    let dir = temp_dir(label).join("project");
    fs::create_dir_all(&dir).unwrap();
    fs::copy(example(), dir.join("deck.md")).unwrap();
    dir.join("deck.md")
}

#[test]
fn reload_rebuilds_from_the_changed_source_in_the_same_working_copy() {
    let lib = library("reload");
    let source = editable_source("reload");
    let deck = lib.import_path(&source).unwrap();
    assert_eq!(deck["origin"], source.to_string_lossy().as_ref());
    assert_eq!(deck["edited"], false);
    fs::write(&source, read(&source).replace("로컬에서 편집", "원본에서 바꾼 항목")).unwrap();
    let reloaded = lib.reload(deck["id"].as_str().unwrap()).unwrap();
    assert_eq!(reloaded["id"], deck["id"]);
    assert_ne!(reloaded["generation"], deck["generation"]);
    assert!(read(&entry(&reloaded)).contains("원본에서 바꾼 항목"));
    assert_eq!(lib.recent().unwrap().as_array().unwrap().len(), 1);
}

#[test]
fn a_save_marks_the_copy_edited_and_reload_replaces_the_edit() {
    let lib = library("reload-edited");
    let source = editable_source("reload-edited");
    let deck = lib.import_path(&source).unwrap();
    let saved = save(&lib, &deck, 0, None, Some("앱에서 고친 노트"), "", false).unwrap();
    assert_eq!(saved["edited"], true);
    let reloaded = lib.reload(saved["id"].as_str().unwrap()).unwrap();
    assert_eq!(reloaded["edited"], false);
    assert_eq!(reloaded["slides"][0]["notes"], NOTE);
}

#[test]
fn reload_without_a_recorded_origin_is_refused_and_keeps_the_copy() {
    let lib = library("reload-legacy");
    let deck = lib.import_path(&editable_source("reload-legacy")).unwrap();
    let folder = lib.folder(deck["id"].as_str().unwrap()).unwrap();
    let mut meta: Value = serde_json::from_str(&read(&folder.join("head.json"))).unwrap();
    meta.as_object_mut().unwrap().remove("origin");
    fs::write(folder.join("head.json"), meta.to_string()).unwrap();
    let err = lib.reload(deck["id"].as_str().unwrap()).unwrap_err();
    assert_eq!(err, remarp_core::library::NO_ORIGIN);
    assert_eq!(lib.open(deck["id"].as_str().unwrap()).unwrap()["generation"], deck["generation"]);
}

#[test]
fn a_failed_reload_keeps_the_current_generation() {
    let lib = library("reload-missing");
    let source = editable_source("reload-missing");
    let deck = lib.import_path(&source).unwrap();
    fs::remove_file(&source).unwrap();
    assert!(lib.reload(deck["id"].as_str().unwrap()).unwrap_err().contains("찾을 수 없습니다"));
    let current = lib.open(deck["id"].as_str().unwrap()).unwrap();
    assert_eq!(current["generation"], deck["generation"]);
    assert!(entry(&current).is_file());
}

#[test]
fn an_archify_spec_file_the_deck_names_is_staged_or_reported() {
    let lib = library("archify-missing");
    let source = editable_source("archify-missing");
    let text = read(&source) + "\n\n---\n\n# 다이어그램\n\n:::archify id=web\nspecs/web.json\n:::\n";
    fs::write(&source, text).unwrap();
    // The spec is looked up beside the source before the compiler runs, which would only see
    // the staged copy.
    let err = lib.import_path(&source).unwrap_err();
    assert!(err.contains("specs/web.json"), "{err}");
    assert!(lib.recent().unwrap().as_array().unwrap().is_empty(), "a failed import leaves no copy");
}

/// Every file under `dir`, as text where it is UTF-8.
fn all_text(dir: &std::path::Path) -> String {
    let mut text = String::new();
    for item in fs::read_dir(dir).unwrap().flatten() {
        let p = item.path();
        if p.is_dir() { text += &all_text(&p); } else if let Ok(t) = fs::read_to_string(&p) { text += &t; }
    }
    text
}

#[test]
fn a_theme_folder_the_front_matter_names_is_staged_and_kept_across_saves() {
    let lib = library("theme-folder");
    let source = editable_source("theme-folder");
    let dir = source.parent().unwrap();
    fs::create_dir_all(dir.join("brand")).unwrap();
    fs::write(dir.join("brand/theme-manifest.json"), r##"{"colors": {"accent": "#123456"}}"##).unwrap();
    fs::write(dir.join("brand/theme-override.css"), "/* brand-marker */\n").unwrap();
    let text = read(&source).replacen("---\n", "---\ntheme:\n  source: brand\n", 1);
    fs::write(&source, text).unwrap();
    let deck = lib.import_path(&source).unwrap();
    assert!(all_text(entry(&deck).parent().unwrap()).contains("brand-marker"), "the theme reaches the deck");
    let saved = save(&lib, &deck, 0, None, Some("새 노트"), "", false).unwrap();
    assert!(all_text(entry(&saved).parent().unwrap()).contains("brand-marker"), "and survives a save");
}
