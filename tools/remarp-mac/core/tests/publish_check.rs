//! The pre-publish check runs `compile.py publish-check` on a working copy's audience folder.
mod common;

use common::*;
use serde_json::{json, Value};

#[test]
fn checks_the_audience_folder_of_an_imported_deck() {
    let lib = library("publish-check");
    let deck = lib.import_path(&example()).unwrap();
    let folder = entry(&deck).parent().unwrap().to_string_lossy().into_owned();
    let result = lib.publish_check(&json!({"folder": folder, "slides": deck["slides"]})).unwrap();
    assert_eq!(result["slides"], 2);
    assert_eq!(result["max"], 100);
    let score = result["score"].as_u64().unwrap();
    assert!(score < 85, "a two-slide deck with a missing note is not good: {score}");
    let rules: Vec<&str> = result["findings"].as_array().unwrap().iter().filter_map(|f| f["rule"].as_str()).collect();
    assert!(rules.contains(&"thin_deck"), "{rules:?}");
    assert!(rules.contains(&"missing_notes"), "{rules:?}");
    let notes = result["categories"].as_array().unwrap().iter().find(|c| c["id"] == "notes").unwrap();
    assert_eq!(notes["measured"], true);
}

#[test]
fn unknown_slides_leave_notes_unmeasured() {
    let lib = library("publish-check-unknown");
    let deck = lib.import_path(&example()).unwrap();
    let folder = entry(&deck).parent().unwrap().to_string_lossy().into_owned();
    let result = lib.publish_check(&json!({"folder": folder})).unwrap();
    let notes = result["categories"].as_array().unwrap().iter().find(|c| c["id"] == "notes").unwrap();
    assert_eq!(notes["measured"], false);
    assert_eq!(result["partial"], true);
}

#[test]
fn a_missing_folder_is_refused() {
    let lib = library("publish-check-missing");
    let error = lib.publish_check(&json!({"folder": temp_dir("gone").join("nope").to_string_lossy()})).unwrap_err();
    assert!(error.contains("폴더"), "{error}");
    let reply: Value = serde_json::from_str(&remarp_core::call(&json!({"op": "publish_check", "folder": ""}).to_string())).unwrap();
    assert_eq!(reply["ok"], false);
}
