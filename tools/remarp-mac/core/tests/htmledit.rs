//! A built Remarp HTML is its own original: its text nodes are edited in place and written
//! back, and every other byte of the page stays as it was. The fixture (tests/fixtures/page)
//! has nested tags, notes in a template, an aside and a script, inline and relative assets,
//! a comment, a quoted `>`, a legacy character reference and CRLF line endings.
mod common;
use std::fs;
use std::path::{Path, PathBuf};

use common::*;
use remarp_core::library::{Library, BACKUPS_KEPT, ORIGIN_CHANGED, ORIGIN_METADATA, STALE};
use serde_json::{json, Value};

fn fixture(label: &str) -> PathBuf {
    let dir = temp_dir(label).join("deck");
    let from = manifest().join("../tests/fixtures/page");
    for rel in ["deck.html", "css/look.css", "img/dot.svg"] {
        let to = dir.join(rel);
        fs::create_dir_all(to.parent().unwrap()).unwrap();
        fs::copy(from.join(rel), &to).unwrap();
    }
    dir.join("deck.html")
}

fn texts(deck: &Value, index: usize) -> Vec<String> {
    deck["slides"][index]["texts"].as_array().unwrap().iter().map(|t| t["text"].as_str().unwrap().to_string()).collect()
}

fn edit(lib: &Library, deck: &Value, index: usize, node: usize, text: &str) -> Result<Value, String> {
    let was = &deck["slides"][index]["texts"][node]["text"];
    lib.save(&json!({"id": deck["id"], "generation": deck["generation"], "index": index,
                     "texts": [{"node": node, "text": text, "was": was}]}))
}

fn write(lib: &Library, deck: &Value, force: bool) -> Result<Value, String> {
    lib.write_origin(&json!({"id": deck["id"], "generation": deck["generation"], "force": force}))
}

/// The page with one text replaced: the only difference an edit may make.
fn replaced(page: &str, old: &str, new: &str) -> String {
    assert_eq!(page.matches(old).count(), 1, "fixture text {old:?} is unique");
    page.replacen(old, new, 1)
}

#[test]
fn a_remarp_page_opens_editable_without_its_markdown() {
    let lib = library("page-open");
    let html = fixture("page-open");
    let deck = lib.import_path(&html).unwrap();
    assert_eq!(deck["editable"], true);
    assert_eq!(deck["kind"], "page");
    assert!(deck.get("notice").map_or(true, Value::is_null), "{}", deck["notice"]);
    assert_eq!(deck["slides"].as_array().unwrap().len(), 2);
    assert_eq!(deck["slides"][0]["title"], "First & nested title");
    assert_eq!(deck["slides"][0]["notes"], "First slide note");
    assert_eq!(texts(&deck, 0), ["First &", "nested", "title", "Hello", "bold", "deep", "tail", "하나 One", "Two → three",
                                 "&copy 2026 legacy reference"]);
    let labels: Vec<&str> = deck["slides"][0]["texts"].as_array().unwrap().iter().map(|t| t["label"].as_str().unwrap()).collect();
    assert_eq!(&labels[..6], ["h2", "em", "h2", "p.lead", "strong", "em"]);
    // Comments, scripts, notes and templates are not offered as slide text.
    for hidden in ["author comment", "runtime", "Template note", "Aside note"] {
        assert!(!texts(&deck, 0).iter().any(|t| t.contains(hidden)), "{hidden}");
    }
    let legacy = &deck["slides"][0]["texts"][9];
    assert_eq!(legacy["editable"], false, "a legacy reference is shown, not rewritten");
    assert_eq!(texts(&deck, 1), ["Second slide", "K1", "Text one", "line one\r\n  line two"]);
    // The audience copy is the page with the offline policy, and its relative assets.
    let public = read(&entry(&deck));
    assert!(public.contains("Content-Security-Policy"));
    assert!(entry(&deck).with_file_name("img").join("dot.svg").is_file());
    assert!(entry(&deck).with_file_name("css").join("look.css").is_file());
}

#[test]
fn an_edit_changes_only_that_text_node() {
    let lib = library("page-edit");
    let html = fixture("page-edit");
    let original = read(&html);
    let deck = lib.import_path(&html).unwrap();
    let saved = edit(&lib, &deck, 0, 4, "굵게 <b>A&B</b>").unwrap();
    assert_ne!(saved["generation"], deck["generation"]);
    assert_eq!(saved["edited"], true);
    assert_eq!(texts(&saved, 0)[4], "굵게 <b>A&B</b>");
    let expected = replaced(&original, "<strong>bold <em>", "<strong>굵게 &lt;b&gt;A&amp;B&lt;/b&gt; <em>");
    // The working copy holds the page; written back, it is the original with that one change.
    let written = write(&lib, &saved, false).unwrap();
    assert_eq!(written["written"], true);
    assert_eq!(fs::read(&html).unwrap(), expected.as_bytes(), "every other byte kept, CRLF included");
    assert_eq!(fs::read(written["backup"].as_str().unwrap()).unwrap(), original.as_bytes());
    // Reopened from the file, the edit is there and the structure is the same.
    let again = lib.import_path(&html).unwrap();
    assert_eq!(texts(&again, 0)[4], "굵게 <b>A&B</b>");
    assert_eq!(texts(&again, 1), texts(&deck, 1));
    assert_eq!(again["slides"][0]["notes"], "First slide note");
}

#[test]
fn a_multiline_edit_on_a_crlf_slide_keeps_the_rest() {
    let lib = library("page-crlf");
    let html = fixture("page-crlf");
    let original = read(&html);
    let deck = lib.import_path(&html).unwrap();
    // Whitespace typed around the text is dropped; the node's own surroundings stay.
    let saved = edit(&lib, &deck, 1, 2, " Text\none \n").unwrap();
    write(&lib, &saved, false).unwrap();
    // The typed line break follows the file's CRLF.
    assert_eq!(read(&html), replaced(&original, ">Text one<", ">Text\r\none<"));
}

#[test]
fn an_unchanged_save_or_write_does_nothing() {
    let lib = library("page-noop");
    let html = fixture("page-noop");
    let deck = lib.import_path(&html).unwrap();
    let same = edit(&lib, &deck, 0, 3, "Hello").unwrap();
    assert_eq!(same["generation"], deck["generation"]);
    let reply = write(&lib, &deck, false).unwrap();
    assert_eq!(reply["written"], false);
    assert!(reply["backup"].is_null());
}

#[test]
fn edits_against_other_text_or_a_read_only_node_are_refused() {
    let lib = library("page-refuse");
    let html = fixture("page-refuse");
    let deck = lib.import_path(&html).unwrap();
    let stale = lib.save(&json!({"id": deck["id"], "generation": deck["generation"], "index": 0,
                                 "texts": [{"node": 3, "text": "x", "was": "not what it says"}]})).unwrap_err();
    assert!(stale.contains("바뀌었습니다"), "{stale}");
    let legacy = edit(&lib, &deck, 0, 9, "(c) 2026").unwrap_err();
    assert!(legacy.contains("문자 참조"), "{legacy}");
    assert!(edit(&lib, &deck, 0, 99, "x").is_err());
    let empty = edit(&lib, &deck, 0, 3, "  \n ").unwrap_err();
    assert!(empty.contains("비울 수 없습니다"), "{empty}");
    let saved = edit(&lib, &deck, 0, 3, "Hi").unwrap();
    // The old generation can no longer be saved or written.
    assert_eq!(edit(&lib, &deck, 0, 3, "Hey").unwrap_err(), STALE);
    assert_eq!(write(&lib, &deck, false).unwrap_err(), STALE);
    assert_eq!(texts(&lib.open(saved["id"].as_str().unwrap()).unwrap(), 0)[3], "Hi");
}

#[test]
fn a_file_changed_elsewhere_is_replaced_only_when_forced() {
    let lib = library("page-conflict");
    let html = fixture("page-conflict");
    let deck = lib.import_path(&html).unwrap();
    let saved = edit(&lib, &deck, 1, 0, "Edited in the app").unwrap();
    let theirs = read(&html).replace("Text one", "Changed elsewhere");
    fs::write(&html, &theirs).unwrap();
    assert_eq!(write(&lib, &saved, false).unwrap_err(), ORIGIN_CHANGED);
    assert_eq!(read(&html), theirs, "a refused write leaves the file as it is");
    assert!(!html.parent().unwrap().read_dir().unwrap().flatten().any(|e| e.file_name().to_string_lossy().ends_with(".tmp")));
    let forced = write(&lib, &saved, true).unwrap();
    assert_eq!(forced["written"], true);
    assert_eq!(read(Path::new(forced["backup"].as_str().unwrap())), theirs, "the replaced version is backed up");
    assert!(read(&html).contains("Edited in the app") && !read(&html).contains("Changed elsewhere"));
    // After a write the working copy matches the file again.
    let head = lib.open(saved["id"].as_str().unwrap()).unwrap();
    assert_eq!(head["edited"], false);
    assert_eq!(write(&lib, &head, false).unwrap()["written"], false);
}

#[test]
fn reload_replaces_app_edits_with_the_file() {
    let lib = library("page-reload");
    let html = fixture("page-reload");
    let deck = lib.import_path(&html).unwrap();
    let saved = edit(&lib, &deck, 1, 0, "Not written").unwrap();
    let reloaded = lib.reload(saved["id"].as_str().unwrap()).unwrap();
    assert_eq!(reloaded["id"], deck["id"]);
    assert_eq!(reloaded["edited"], false);
    assert_eq!(texts(&reloaded, 1)[0], "Second slide");
}

#[test]
fn a_page_that_cannot_be_read_safely_opens_for_presenting_with_the_reason() {
    for (label, change) in [
        // Slide markup inside a script: the slide count is not certain.
        ("page-script", ("</body>", "<script>var t = '<div class=\"slide\" data-remarp-id=\"s9\">';</script></body>")),
        // A slide that never closes.
        ("page-open-slide", ("</code></pre></div>\r\n</div>\r\n</div>", "</code></pre></div>\r\n")),
        // A comment that never closes.
        ("page-comment", ("<p>not text</p> -->", "<p>not text</p>")),
    ] {
        let lib = library(label);
        let html = fixture(label);
        let page = replaced(&read(&html), change.0, change.1);
        fs::write(&html, &page).unwrap();
        let deck = lib.import_path(&html).unwrap();
        assert_eq!(deck["editable"], false, "{label}");
        assert_eq!(deck["kind"], "remarp-html", "{label}");
        let notice = deck["notice"].as_str().unwrap();
        assert!(notice.contains("그대로 편집할 수 없어") && notice.contains("이유"), "{label}: {notice}");
        assert_eq!(read(&html), page, "{label}: the original is only read");
        assert!(write(&lib, &deck, false).is_err());
    }
}

#[test]
fn a_file_changed_elsewhere_to_the_saved_page_needs_no_write() {
    let lib = library("page-same");
    let html = fixture("page-same");
    let deck = lib.import_path(&html).unwrap();
    let saved = edit(&lib, &deck, 1, 0, "Same edit").unwrap();
    fs::write(&html, read(&html).replacen("Second slide", "Same edit", 1)).unwrap();
    let reply = write(&lib, &saved, false).unwrap();
    assert_eq!(reply["written"], false);
    assert_eq!(reply["deck"]["edited"], false);
}

/// Turn a page working copy into one made before page editing: a presenting-only copy of the
/// built page, with no recorded kind or base and no text rows.
fn make_legacy(lib: &Library, deck: &Value) -> PathBuf {
    let folder = lib.folder(deck["id"].as_str().unwrap()).unwrap();
    let head = folder.join("head.json");
    let mut meta: Value = serde_json::from_str(&read(&head)).unwrap();
    let fields = meta.as_object_mut().unwrap();
    fields.remove("kind");
    fields.remove("base");
    fs::write(&head, meta.to_string()).unwrap();
    let data = folder.join(meta["gen"].as_str().unwrap()).join("data.json");
    let mut stored: Value = serde_json::from_str(&read(&data)).unwrap();
    stored["private"] = Value::Null;
    for slide in stored["slides"].as_array_mut().unwrap() {
        slide.as_object_mut().unwrap().remove("texts");
    }
    fs::write(&data, stored.to_string()).unwrap();
    folder
}

#[test]
fn a_legacy_presenting_copy_of_an_unchanged_page_becomes_editable_in_place() {
    let lib = library("page-legacy");
    let html = fixture("page-legacy");
    let original = read(&html);
    let deck = lib.import_path(&html).unwrap();
    make_legacy(&lib, &deck);
    let old = lib.view(&lib.folder(deck["id"].as_str().unwrap()).unwrap()).unwrap();
    assert_eq!((old["kind"].as_str(), old["editable"].as_bool()), (Some(""), Some(false)), "the legacy shape");
    let opened = lib.open(deck["id"].as_str().unwrap()).unwrap();
    assert_eq!(opened["id"], deck["id"], "the same working copy");
    assert_eq!(opened["kind"], "page");
    assert_eq!(opened["editable"], true);
    assert_eq!(opened["slides"][0]["notes"], "First slide note", "the authored notes, so notes kept on this Mac still apply");
    assert_eq!(opened["slides"][0]["title"], deck["slides"][0]["title"]);
    assert_eq!(texts(&opened, 1), texts(&deck, 1));
    assert_eq!(read(&html), original, "upgrading reads the original only");
    // It edits and writes back like a fresh import.
    let saved = edit(&lib, &opened, 1, 0, "Upgraded").unwrap();
    assert_eq!(write(&lib, &saved, false).unwrap()["written"], true);
    assert_eq!(read(&html), replaced(&original, "<h2>Second slide</h2>", "<h2>Upgraded</h2>"));
}

#[test]
fn a_legacy_copy_whose_original_changed_or_went_away_stays_presenting_with_the_reason() {
    for (label, change) in [("page-legacy-changed", "changed"), ("page-legacy-gone", "gone"), ("page-legacy-asset", "asset")] {
        let lib = library(label);
        let html = fixture(label);
        let deck = lib.import_path(&html).unwrap();
        make_legacy(&lib, &deck);
        match change {
            "changed" => fs::write(&html, read(&html).replace("Text one", "Changed since")).unwrap(),
            "gone" => fs::remove_file(&html).unwrap(),
            // The page is unchanged but a file it links has gone: it still opens, as built.
            _ => fs::remove_file(html.parent().unwrap().join("css/look.css")).unwrap(),
        }
        let opened = lib.open(deck["id"].as_str().unwrap()).unwrap();
        assert_eq!(opened["kind"], "remarp-html", "{label}: never rebuilt from plain text");
        assert_eq!(opened["editable"], false, "{label}");
        let reason = opened["reason"].as_str().unwrap();
        let expected = if change == "changed" { "바뀌었습니다" } else { "찾을 수 없습니다" };
        assert!(reason.contains(expected), "{label}: {reason}");
        assert_eq!(opened["generation"], deck["generation"], "{label}: the copy itself is unchanged");
        if change == "changed" {
            // Reading the original again is the way back to editing.
            let reloaded = lib.reload(deck["id"].as_str().unwrap()).unwrap();
            assert_eq!(reloaded["kind"], "page");
            assert!(texts(&reloaded, 1).contains(&"Changed since".to_string()));
        }
    }
}

#[test]
fn a_legacy_copy_of_a_page_not_made_with_remarp_is_left_alone() {
    let lib = library("page-legacy-foreign");
    let html = fixture("page-legacy-foreign");
    let deck = lib.import_path(&html).unwrap();
    let folder = make_legacy(&lib, &deck);
    let meta: Value = serde_json::from_str(&read(&folder.join("head.json"))).unwrap();
    let public = folder.join(meta["gen"].as_str().unwrap()).join("public/index.html");
    fs::write(&public, read(&public).replace(r#"<meta name="generator" content="remarp">"#, "")).unwrap();
    let opened = lib.open(deck["id"].as_str().unwrap()).unwrap();
    assert_eq!(opened["kind"], "");
    assert_eq!(opened["generation"], deck["generation"]);
}

#[test]
fn backups_keep_the_newest_writes_only() {
    let lib = library("page-backups");
    let html = fixture("page-backups");
    let mut deck = lib.import_path(&html).unwrap();
    for n in 0..BACKUPS_KEPT + 2 {
        deck = edit(&lib, &deck, 0, 3, &format!("Hello {n}")).unwrap();
        deck = write(&lib, &deck, false).unwrap()["deck"].clone();
    }
    let backups = lib.folder(deck["id"].as_str().unwrap()).unwrap().join("backups");
    let mut kept: Vec<_> = fs::read_dir(&backups).unwrap().flatten().map(|e| e.path()).collect();
    kept.sort();
    assert_eq!(kept.len(), BACKUPS_KEPT, "{kept:?}");
    // The newest backup holds the file as it was before the last write.
    assert!(read(kept.last().unwrap()).contains(&format!(">Hello {} <", BACKUPS_KEPT)));
    assert!(read(&html).contains(&format!(">Hello {} <", BACKUPS_KEPT + 1)));
}

#[test]
fn an_edit_in_a_mixed_eol_page_follows_each_nodes_own_line_ending() {
    let lib = library("page-mixed-eol");
    let html = fixture("page-mixed-eol");
    // Built from an all-CRLF copy, whatever the fixture's own line endings: slide 1 LF, the rest CRLF.
    let page = read(&html).replace("\r\n", "\n").replace('\n', "\r\n");
    let (head, rest) = page.split_at(page.find("<div class=\"slide active\"").unwrap());
    let (first, second) = rest.split_at(rest.find("<div class=\"slide\" data-remarp-id=\"s1\"").unwrap());
    let mixed = format!("{head}{}{second}", first.replace("\r\n", "\n"));
    fs::write(&html, &mixed).unwrap();
    let deck = lib.import_path(&html).unwrap();
    let saved = edit(&lib, &deck, 0, 3, "Hi\nthere").unwrap();
    let saved = edit(&lib, &saved, 1, 2, "Text\r\ntwo").unwrap();
    write(&lib, &saved, false).unwrap();
    let expected = replaced(&replaced(&mixed, ">Hello <", ">Hi\nthere <"), ">Text one<", ">Text\r\ntwo<");
    assert_eq!(fs::read(&html).unwrap(), expected.as_bytes(), "only the two nodes differ, each with its own line ending");
}

#[test]
fn a_cdata_section_is_neither_text_nor_markup_and_keeps_its_bytes() {
    let lib = library("page-cdata");
    let html = fixture("page-cdata");
    let cdata = "<svg><text><![CDATA[a > b <i>not markup</i> c]]></text></svg>";
    // In slide content (the first `</p>` of the fixture sits inside a comment).
    let page = replaced(&read(&html), " tail</p>", &format!(" tail{cdata}</p>"));
    fs::write(&html, &page).unwrap();
    let plain = lib.import_path(&fixture("page-cdata-plain")).unwrap();
    let deck = lib.import_path(&html).unwrap();
    assert_eq!(deck["kind"], "page");
    assert_eq!(texts(&deck, 0), texts(&plain, 0), "nothing inside the CDATA is offered as text");
    let saved = edit(&lib, &deck, 0, 3, "Hi").unwrap();
    write(&lib, &saved, false).unwrap();
    assert_eq!(fs::read(&html).unwrap(), replaced(&page, ">Hello <", ">Hi <").as_bytes());
    assert!(read(&html).contains(cdata));
}

#[test]
fn cdata_markup_in_html_content_is_a_bogus_comment_ending_at_the_first_gt() {
    // Outside <svg>/<math> the browser ends `<![CDATA[` at the first `>` and shows the rest as text,
    // so a missing `]]>` is no error and the text after the `>` stays editable.
    let lib = library("page-cdata-html");
    let html = fixture("page-cdata-html");
    let page = read(&html).replacen(" tail</p>", " tail<![CDATA[a > shown]]><![CDATA[never closed ></p>", 1);
    fs::write(&html, &page).unwrap();
    let deck = lib.import_path(&html).unwrap();
    assert_eq!(deck["kind"], "page", "{deck}");
    let shown = texts(&deck, 0);
    assert!(shown.iter().any(|t| t == "shown]]>"), "{shown:?}");
    assert!(!shown.iter().any(|t| t.contains("a >") || t.contains("never closed")), "{shown:?}");
    let saved = edit(&lib, &deck, 0, 3, "Hi").unwrap();
    write(&lib, &saved, false).unwrap();
    assert_eq!(fs::read(&html).unwrap(), replaced(&page, ">Hello <", ">Hi <").as_bytes());
}

#[test]
fn a_refused_write_leaves_no_backup_behind() {
    let lib = library("page-refused-backup");
    let html = fixture("page-refused-backup");
    let deck = lib.import_path(&html).unwrap();
    let saved = edit(&lib, &deck, 0, 3, "Locked").unwrap();
    let chflags = |flag: &str| std::process::Command::new("/usr/bin/chflags").arg(flag).arg(&html).status().unwrap();
    chflags("uchg");
    struct Unlock<'a>(&'a Path);
    impl Drop for Unlock<'_> {
        fn drop(&mut self) {
            let _ = std::process::Command::new("/usr/bin/chflags").arg("nouchg").arg(self.0).status();
        }
    }
    let _unlock = Unlock(&html);
    for _ in 0..3 {
        let err = write(&lib, &saved, false).unwrap_err();
        assert!(err.starts_with(ORIGIN_METADATA), "{err}");
    }
    let backups = lib.folder(deck["id"].as_str().unwrap()).unwrap().join("backups");
    let left = fs::read_dir(&backups).map(|d| d.count()).unwrap_or(0);
    assert_eq!(left, 0, "refusals before the original is touched keep no backup");
}

#[test]
fn write_copy_saves_the_page_elsewhere_and_never_over_the_original() {
    let lib = library("page-copy");
    let html = fixture("page-copy");
    let original = fs::read(&html).unwrap();
    let deck = lib.import_path(&html).unwrap();
    let saved = edit(&lib, &deck, 0, 3, "Copied").unwrap();
    let copy = |path: &Path| lib.write_copy(&json!({"id": saved["id"], "generation": saved["generation"], "path": path.to_str().unwrap()}));
    // The original itself, under its own path or another spelling of it, is refused.
    let dir = html.parent().unwrap();
    for same in [html.clone(), dir.join(".").join("deck.html")] {
        let err = copy(&same).unwrap_err();
        assert!(err.contains("원본 HTML과 다른 파일"), "{err}");
    }
    assert_eq!(fs::read(&html).unwrap(), original);
    // A new file holds the page; the original is unchanged.
    let elsewhere = dir.join("deck-copy.html");
    copy(&elsewhere).unwrap();
    assert_eq!(read(&elsewhere), replaced(&String::from_utf8(original.clone()).unwrap(), ">Hello <", ">Copied <"));
    assert_eq!(fs::read(&html).unwrap(), original);
    // A failed save (the target is a folder) leaves no temporary file behind.
    let folder = dir.join("a-folder");
    fs::create_dir(&folder).unwrap();
    fs::write(folder.join("keep"), "x").unwrap();
    assert!(copy(&folder).unwrap_err().starts_with("저장하지 못했습니다"));
    let stray = dir.read_dir().unwrap().flatten().any(|e| e.file_name().to_string_lossy().ends_with(".tmp"));
    assert!(!stray, "no temporary file left");
    // A stale generation is refused.
    let err = lib.write_copy(&json!({"id": deck["id"], "generation": deck["generation"], "path": dir.join("other.html").to_str().unwrap()})).unwrap_err();
    assert_eq!(err, STALE);
}

#[test]
fn published_page_round_trips_and_legacy_duplicate_still_upgrades() {
    let lib = library("page-policy");
    let html = fixture("page-policy");
    let first = remarp_core::build::with_policy(&read(&html));
    fs::write(&html, &first).unwrap();
    let deck = lib.import_path(&html).unwrap();
    let page = entry(&deck);
    let second = read(&page);
    assert_eq!(first, second);
    assert_eq!(second.matches("Content-Security-Policy").count(), 1);
    make_legacy(&lib, &deck);
    let tag = format!(r#"<meta http-equiv="Content-Security-Policy" content="{}">"#, remarp_core::build::POLICY);
    fs::write(&page, second.replacen("<head>", &format!("<head>{tag}"), 1)).unwrap();
    let upgraded = lib.open(deck["id"].as_str().unwrap()).unwrap();
    assert_eq!(upgraded["editable"], true);
    assert_eq!(read(&entry(&upgraded)), first);
}
