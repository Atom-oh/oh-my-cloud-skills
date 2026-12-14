mod common;

use common::*;
use serde_json::json;
use std::fs;

#[test]
fn v1_edit_preserves_framework_and_customer_logos_without_publishing_notes() {
    let source = manifest().join("../../../tests/fixtures/remarp-v1/basic");
    let folder = temp_dir("v1");
    fs::create_dir(folder.join("assets")).unwrap();
    for path in ["deck.css", "assets/pixel.svg"] {
        fs::copy(source.join(path), folder.join(path)).unwrap();
    }
    let logo = r##"<svg xmlns="http://www.w3.org/2000/svg" width="240" height="64" viewBox="0 0 240 64">
      <rect width="240" height="64" rx="10" fill="#112240"/>
      <circle cx="32" cy="32" r="20" fill="#00e9cb"/>
      <text x="64" y="44" fill="#ffffff" font-size="34" font-family="sans-serif" font-weight="bold">Example</text>
    </svg>"##;
    fs::write(folder.join("assets/logo.svg"), logo).unwrap();
    let page = read(&source.join("index.html")).replace("</head>", r#"<meta name="rp:logo" content="assets/logo.svg"></head>"#);
    let page = page.replace("</head>", "</HEAD>").replacen("</aside>", r#"</aside><aside class="notes">Second note</aside>"#, 1);
    fs::write(folder.join("index.html"), page).unwrap();
    let lib = library("v1");
    let draft = lib.import_path(&folder).unwrap();
    assert_eq!(draft["editable"], true);
    assert!(draft["slides"][0]["notes"].as_str().unwrap().ends_with("\nSecond note"));
    let body = draft["slides"][0]["body"].as_str().unwrap().replace("포맷 소개", "New title");
    fs::remove_dir_all(folder).unwrap();
    let updated = save(&lib, &draft, 0, Some(&body), Some("Private notes"), "22", false).unwrap();
    let reopened = lib.open(updated["id"].as_str().unwrap()).unwrap();
    assert_eq!(reopened["slides"][0]["title"], "New title");
    assert_eq!(reopened["slides"][0]["notes"], "Private notes");
    let page = entry(&reopened);
    assert!(!read(&page).contains("Private notes"));
    assert!(read(&page).contains("font-size:22px!important"));
    let public = page.parent().unwrap();
    assert_eq!(read(&public.join("assets/logo.svg")), logo);
    for file in ["_fw/4.0/remarp.js", "_fw/4.0/theme.css", "assets/pixel.svg", "deck.css"] {
        assert!(public.join(file).is_file(), "{file}");
    }
}

#[test]
fn rebuilt_draft_survives_edits_and_keeps_images() {
    let lib = library("rebuild");
    let image = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a0RUAAAAASUVORK5CYII=";
    let draft = lib.rebuild(&json!({"title":"Example","pages":[
        {"lines":["Title", "Body"],"images":[image]}, {"lines":["Second", "More"]}
    ]})).unwrap();
    assert_eq!(draft["slides"].as_array().unwrap().len(), 2);
    let saved = save(&lib, &draft, 1, Some("## Edited\n\nDetails"), None, "", false).unwrap();
    let opened = lib.open(saved["id"].as_str().unwrap()).unwrap();
    assert_eq!(opened["slides"][1]["title"], "Edited");
    let images = entry(&opened).parent().unwrap().join("images");
    assert_eq!(fs::read_dir(images).unwrap().count(), 1);
}
