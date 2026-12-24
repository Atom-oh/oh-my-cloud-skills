//! Hiding a slide: kept in each kind of deck's own source, read back from the page it builds.
mod common;

use std::fs;

use common::*;
use remarp_core::library::{Library, LAST_SHOWN, OLD_RUNTIME, READ_ONLY, STALE};
use serde_json::{json, Value};

const PNG: &str = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a0RUAAAAASUVORK5CYII=";

fn hide(lib: &Library, deck: &Value, index: usize, hidden: bool) -> Result<Value, String> {
    lib.set_hidden(&json!({"id": deck["id"], "generation": deck["generation"], "index": index, "hidden": hidden}))
}

fn flags(deck: &Value) -> Vec<bool> {
    deck["slides"].as_array().unwrap().iter().map(|s| s["hidden"].as_bool().expect("every slide has the flag")).collect()
}

fn data(deck: &Value) -> Value {
    serde_json::from_str(&read(&entry(deck).parent().unwrap().parent().unwrap().join("data.json"))).unwrap()
}

fn markdown(lib: &Library, label: &str, text: &str) -> Value {
    let file = temp_dir(label).join("deck.remarp.md");
    fs::write(&file, text).unwrap();
    lib.import_path(&file).unwrap()
}

/// The built-page fixture beside a runtime that skips hidden slides (`current`) or an older one.
fn built(label: &str, current: bool) -> std::path::PathBuf {
    let dir = temp_dir(label).join("deck");
    let from = manifest().join("../tests/fixtures/page");
    for rel in ["css/look.css", "img/dot.svg"] {
        fs::create_dir_all(dir.join(rel).parent().unwrap()).unwrap();
        fs::copy(from.join(rel), dir.join(rel)).unwrap();
    }
    fs::create_dir(dir.join("common")).unwrap();
    let runtime = if current { "class S { isHidden(s) { return s.dataset.hidden === 'true'; } }" } else { "class S {}" };
    fs::write(dir.join("common/slide-framework.js"), runtime).unwrap();
    let page = read(&from.join("deck.html")).replacen("</head>", "<script src=\"common/slide-framework.js\"></script></head>", 1);
    fs::write(dir.join("deck.html"), page).unwrap();
    dir.join("deck.html")
}

fn source(deck: &Value) -> String {
    data(deck)["private"]["sources"].as_object().unwrap().values().next().unwrap().as_str().unwrap().to_string()
}

#[test]
fn a_markdown_slide_hides_and_shows_again_with_the_rest_of_its_source_unchanged() {
    let lib = library("hide-md");
    let text = "---\nremarp: true\n---\n\n## One\n\nFirst\n\n:::notes\nSay 😀 one\n:::\n\n---\n\n@type: content\n\n## Two\n\n```md\n@hidden: true\n```\n\n---\n\n## Three\n\nLast\n";
    let deck = markdown(&lib, "hide-md", text);
    assert_eq!(flags(&deck), [false, false, false], "a directive shown in a code fence hides nothing");
    let original = source(&deck);

    let hidden = hide(&lib, &deck, 1, true).unwrap();
    assert_eq!(flags(&hidden), [false, true, false]);
    assert_eq!(hidden["edited"], true);
    assert_eq!(source(&hidden), original.replace("@type: content\n", "@type: content\n@hidden: true\n"));
    assert_eq!(read(&entry(&hidden)).matches(r#"data-hidden="true""#).count(), 1);
    // Its content stays in the page a publish would upload: hidden is not private.
    assert!(read(&entry(&hidden)).contains(">Two<"));
    // Kept by a later save of another slide and by reopening.
    let saved = save(&lib, &hidden, 0, None, Some("New note"), "", false).unwrap();
    let reopened = lib.open(saved["id"].as_str().unwrap()).unwrap();
    assert_eq!(flags(&reopened), [false, true, false]);
    assert_eq!(reopened["slides"][0]["notes"], "New note");

    let shown = hide(&lib, &hidden_again(&lib, &reopened), 1, false).unwrap();
    assert_eq!(flags(&shown), [false, false, false]);
    assert_eq!(source(&shown), original.replace("Say 😀 one", "New note"));
}

/// Hiding a slide that is hidden already changes nothing: the same generation comes back.
fn hidden_again(lib: &Library, deck: &Value) -> Value {
    let same = hide(lib, deck, 1, true).unwrap();
    assert_eq!(same["generation"], deck["generation"]);
    same
}

#[test]
fn a_slide_without_directives_keeps_its_heading_and_crlf_line_endings() {
    let lib = library("hide-crlf");
    let deck = markdown(&lib, "hide-crlf", "---\r\nremarp: true\r\n---\r\n\r\n## One\r\n\r\nFirst\r\n\r\n---\r\n\r\n## Two\r\n\r\nSecond\r\n");
    let original = source(&deck);
    let hidden = hide(&lib, &deck, 0, true).unwrap();
    assert_eq!(flags(&hidden), [true, false]);
    assert_eq!(hidden["slides"][0]["title"], "One");
    assert_eq!(source(&hidden), original.replace("## One", "@hidden: true\r\n\r\n## One"));
}

#[test]
fn every_hidden_directive_the_compiler_reads_is_replaced() {
    let lib = library("hide-dup");
    // The last one wins, on any line outside a fence and in any case.
    let deck = markdown(&lib, "hide-dup", "---\nremarp: true\n---\n\n@hidden: false\n## One\n\nBody\n@Hidden: yes\n\n---\n\n## Two\n\n@hidden: no\n");
    assert_eq!(flags(&deck), [true, false]);
    let shown = hide(&lib, &deck, 0, false).unwrap();
    assert_eq!(flags(&shown), [false, false]);
    let hidden = hide(&lib, &shown, 1, true).unwrap();
    assert_eq!(flags(&hidden), [false, true]);
    assert_eq!(source(&hidden).to_lowercase().matches("@hidden").count(), 1);
}

#[test]
fn the_last_shown_slide_a_stale_copy_and_a_missing_slide_are_refused() {
    let lib = library("hide-refuse");
    let deck = markdown(&lib, "hide-refuse", "---\nremarp: true\n---\n\n## One\n\nA\n\n---\n\n## Two\n\nB\n");
    let hidden = hide(&lib, &deck, 0, true).unwrap();
    assert_eq!(hide(&lib, &hidden, 1, true).unwrap_err(), LAST_SHOWN);
    assert_eq!(hide(&lib, &deck, 1, true).unwrap_err(), STALE);
    assert!(hide(&lib, &hidden, 2, true).is_err());
    assert!(lib.set_hidden(&json!({"id": hidden["id"], "generation": hidden["generation"], "index": 0})).is_err());
    let now = lib.open(hidden["id"].as_str().unwrap()).unwrap();
    assert_eq!((flags(&now), &now["generation"]), (vec![true, false], &hidden["generation"]), "a refusal commits nothing");
}

#[test]
fn a_document_copy_hides_on_its_element_and_keeps_notes_text_and_sizes() {
    let lib = library("hide-v1");
    let deck = lib.rebuild(&json!({"title": "Report.pdf", "format": "html", "pages": [
        {"lines": ["Quarterly report"], "images": [PNG], "width": 960, "height": 540},
        {"lines": ["Appendix"], "images": [PNG], "width": 960, "height": 540},
    ]})).unwrap();
    assert_eq!(flags(&deck), [false, false]);
    let noted = save(&lib, &deck, 0, None, Some("Private notes"), "22", false).unwrap();
    let hidden = hide(&lib, &noted, 1, true).unwrap();
    assert_eq!(flags(&hidden), [false, true]);
    assert_eq!(hidden["kind"], "document-html");
    assert_eq!(hidden["slides"][0]["notes"], "Private notes");
    assert_eq!(hidden["slides"][1]["document_text"], "Appendix");
    assert_eq!(hidden["sizes"], noted["sizes"]);
    assert_eq!(hidden["slides"][1]["body"], noted["slides"][1]["body"]);
    let page = read(&entry(&hidden));
    assert!(!page.contains("Private notes") && page.contains("font-size:22px!important"));
    let edited = save(&lib, &hidden, 1, Some("<h2>Edited</h2>"), None, "", false).unwrap();
    assert_eq!(flags(&edited), [false, true], "a body edit keeps the slide hidden");
    let shown = hide(&lib, &edited, 1, false).unwrap();
    assert_eq!(flags(&shown), [false, false]);
    assert!(!read(&entry(&shown)).contains("data-hidden=\"true\""));
}

#[test]
fn a_copy_saved_before_the_flag_existed_reads_it_from_its_page() {
    let lib = library("hide-old");
    let deck = lib.rebuild(&json!({"title": "Old.pdf", "format": "html", "pages": [
        {"lines": [], "images": [PNG], "width": 960, "height": 540}, {"lines": [], "images": [PNG], "width": 960, "height": 540},
    ]})).unwrap();
    for deck in [hide(&lib, &deck, 0, true).unwrap(),
                 markdown(&lib, "hide-old-md", "---\nremarp: true\n---\n\n@hidden: true\n## One\n\nA\n\n---\n\n## Two\n\nB\n")] {
        let file = entry(&deck).parent().unwrap().parent().unwrap().join("data.json");
        let mut old = data(&deck);
        for row in old["slides"].as_array_mut().unwrap() {
            row.as_object_mut().unwrap().remove("hidden");
        }
        fs::write(&file, old.to_string()).unwrap();
        let opened = lib.open(deck["id"].as_str().unwrap()).unwrap();
        assert_eq!(flags(&opened), [true, false]);
        assert_eq!(flags(&hide(&lib, &opened, 0, false).unwrap()), [false, false]);
    }
}

#[test]
fn a_built_page_changes_only_the_slides_start_tag_and_writes_it_back() {
    let html = built("hide-page", true);
    let lib = library("hide-page");
    let deck = lib.import_path(&html).unwrap();
    assert_eq!((deck["kind"].as_str(), flags(&deck)), (Some("page"), vec![false, false]));
    assert!(deck["hide_refusal"].is_null());
    let before = read(&html);
    let hidden = hide(&lib, &deck, 1, true).unwrap();
    assert_eq!(flags(&hidden), [false, true]);
    assert_eq!(hidden["slides"][1]["texts"], deck["slides"][1]["texts"]);
    assert_eq!(hidden["slides"][0]["notes"], deck["slides"][0]["notes"]);
    lib.write_origin(&json!({"id": hidden["id"], "generation": hidden["generation"], "force": false})).unwrap();
    let written = read(&html);
    assert_eq!(written.replacen(r#" data-hidden="true""#, "", 1), before, "nothing else in the file changes");
    assert_eq!(flags(&lib.reload(hidden["id"].as_str().unwrap()).unwrap()), [false, true]);
}

#[test]
fn an_existing_attribute_is_replaced_whatever_its_form() {
    for (at, form) in [r#" data-hidden="false""#, " data-hidden='false'", " data-hidden", " DATA-HIDDEN=no"].iter().enumerate() {
        let html = built(&format!("hide-attr-{at}"), true);
        let page = read(&html).replacen(r#" data-remarp-id="s1""#, &format!(r#"{form} data-remarp-id="s1""#), 1);
        fs::write(&html, page).unwrap();
        let lib = library(&format!("hide-attr-{at}"));
        let deck = lib.import_path(&html).unwrap();
        assert_eq!(flags(&deck), [false, false], "{form}");
        let hidden = hide(&lib, &deck, 1, true).unwrap();
        assert_eq!(flags(&hidden), [false, true], "{form}");
        assert_eq!(read(&entry(&hidden)).to_lowercase().matches("data-hidden").count(), 1, "{form}");
    }
}

#[test]
fn decks_that_cannot_hide_a_slide_say_so() {
    let dir = temp_dir("hide-built");
    fs::write(dir.join("deck.html"), r#"<html><head><meta name="generator" content="remarp"></head><body>
<div class="slide" data-remarp-id="s0"><h2>One</h2></div><div class="slide" data-hidden="true" data-remarp-id="s1"><h2>Two</h2>
<p>never closed</body></html>"#).unwrap();
    let lib = library("hide-built");
    let deck = lib.import_path(&dir.join("deck.html")).unwrap();
    assert_eq!((deck["editable"].as_bool(), flags(&deck)), (Some(false), vec![false, true]), "still listed as hidden");
    assert_eq!(hide(&lib, &deck, 0, true).unwrap_err(), READ_ONLY);
    assert_eq!(deck["hide_refusal"], READ_ONLY);

    // A page built before the runtime skipped hidden slides would still show the slide.
    let old = lib.import_path(&built("hide-old-runtime", false)).unwrap();
    assert_eq!((old["editable"].as_bool(), old["hide_refusal"].as_str()), (Some(true), Some(OLD_RUNTIME)));
    assert_eq!(hide(&lib, &old, 0, true).unwrap_err(), OLD_RUNTIME);
    assert_eq!(lib.open(old["id"].as_str().unwrap()).unwrap()["generation"], old["generation"]);
}

#[test]
fn slide_markup_written_in_a_script_is_not_counted_as_a_slide() {
    let lib = library("hide-script");
    let text = "---\nremarp: true\n---\n\n## One\n\n:::script\nconst t = '<div class=\"slide\" data-remarp-id=\"z\"></div>';\n:::\n\n---\n\n@hidden: true\n\n## Two\n\n---\n\n## Three\n";
    let deck = markdown(&lib, "hide-script", text);
    assert_eq!(flags(&deck), [false, true, false]);
    assert_eq!(flags(&hide(&lib, &deck, 2, true).unwrap()), [false, true, true]);
}
