//! Shared helpers for the integration tests.
#![allow(dead_code)]
use std::path::{Path, PathBuf};

use remarp_core::library::Library;
use serde_json::{json, Value};

pub const NOTE: &str = "발표자 전용 메모 🕒";

pub fn manifest() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
}

pub fn example() -> PathBuf {
    manifest().join("../tests/example.remarp.md")
}

/// A fresh directory under the system temporary folder (left for the OS to clean).
pub fn temp_dir(label: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("remarp-core-{label}-{}", uuid::Uuid::new_v4().simple()));
    std::fs::create_dir_all(&dir).unwrap();
    dir.canonicalize().unwrap()
}

pub fn library(label: &str) -> Library {
    Library::new(temp_dir(label).join("library"), manifest().join("../app/compile.py"))
}

pub fn save(lib: &Library, deck: &Value, index: usize, body: Option<&str>, notes: Option<&str>, size: &str, all: bool) -> Result<Value, String> {
    let slide = &deck["slides"][index];
    lib.save(&json!({
        "id": deck["id"], "generation": deck["generation"], "index": index,
        "body": body.unwrap_or(slide["body"].as_str().unwrap()),
        "notes": notes.unwrap_or(slide["notes"].as_str().unwrap()),
        "size": size, "all": all,
    }))
}

pub fn entry(deck: &Value) -> PathBuf {
    PathBuf::from(deck["entry"].as_str().unwrap())
}

pub fn read(path: &Path) -> String {
    std::fs::read_to_string(path).unwrap()
}
