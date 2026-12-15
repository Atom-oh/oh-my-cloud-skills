//! Writing back to an original keeps its macOS metadata: quarantine, Finder tags, other
//! extended attributes and the ACL. When they cannot be kept, the original is not replaced.
mod common;
use std::fs;
use std::path::Path;
use std::process::Command;

use common::*;
use remarp_core::filemeta;
use remarp_core::library::{replace_file, ORIGIN_CHANGED, ORIGIN_METADATA};
use serde_json::json;

const QUARANTINE: &str = "0083;6759a1b2;Safari;0E3C3C3C-0000-4000-8000-000000000000";
/// A binary property list holding the Finder tags ["Red\n6", "Work"].
const TAGS_HEX: &str = "62706c6973743030a20102555265640a3654576f726b080b110000000000000101000000000000000300000000000000000000000000000016";

fn run(program: &str, args: &[&str]) {
    let status = Command::new(program).args(args).status().expect(program);
    assert!(status.success(), "{program} {args:?}");
}

/// A file with quarantine, Finder tags, a custom attribute and an ACL entry.
fn decorated(path: &Path) {
    let p = path.to_str().unwrap();
    run("/usr/bin/xattr", &["-w", "com.apple.quarantine", QUARANTINE, p]);
    run("/usr/bin/xattr", &["-wx", "com.apple.metadata:_kMDItemUserTags", TAGS_HEX, p]);
    run("/usr/bin/xattr", &["-w", "org.example.note", "keep me", p]);
    run("/bin/chmod", &["+a", "everyone allow readattr,readextattr", p]);
}

fn no_temp_files(dir: &Path) -> bool {
    !dir.read_dir().unwrap().flatten().any(|e| e.file_name().to_string_lossy().ends_with(".tmp"))
}

#[test]
fn a_replacement_keeps_quarantine_tags_attributes_and_acl() {
    let dir = temp_dir("meta-keep");
    let file = dir.join("deck.html");
    fs::write(&file, "old").unwrap();
    decorated(&file);
    let before = filemeta::read(&file).unwrap();
    assert!(before.xattrs.contains_key("com.apple.quarantine") && before.xattrs.contains_key("com.apple.metadata:_kMDItemUserTags"));
    assert!(before.acl.as_deref().is_some_and(|a| a.contains("everyone") && a.contains("readextattr")), "{:?}", before.acl);
    replace_file(&file, b"new", b"old", filemeta::copy).unwrap();
    assert_eq!(fs::read(&file).unwrap(), b"new");
    let after = filemeta::read(&file).unwrap();
    let rewritten = filemeta::same(&before, &after, &Default::default()).unwrap();
    assert!(rewritten.iter().all(|n| !filemeta::protected(n)), "{rewritten:?}");
    assert_eq!(after.xattrs["com.apple.quarantine"], QUARANTINE.as_bytes());
    assert_eq!(after.xattrs["org.example.note"], b"keep me");
    assert_eq!(after.acl, before.acl);
    assert!(no_temp_files(&dir));
}

#[test]
fn metadata_that_cannot_be_kept_leaves_the_original() {
    let dir = temp_dir("meta-refuse");
    let file = dir.join("deck.html");
    fs::write(&file, "old").unwrap();
    decorated(&file);
    let before = filemeta::read(&file).unwrap();
    // A copier that copies nothing, and one that fails: both refuse the replacement.
    let skipped = replace_file(&file, b"new", b"old", |_, _, _| Ok(())).unwrap_err();
    let failed = replace_file(&file, b"new", b"old", |_, _, _| Err("copyfile refused".into())).unwrap_err();
    for err in [skipped, failed] {
        assert!(err.starts_with(ORIGIN_METADATA), "{err}");
    }
    assert_eq!(fs::read(&file).unwrap(), b"old");
    assert_eq!(filemeta::read(&file).unwrap(), before);
    assert!(no_temp_files(&dir));
}

#[test]
fn an_extra_attribute_on_the_copy_is_a_change() {
    let mut original = filemeta::Metadata::default();
    original.xattrs.insert("a".into(), b"1".to_vec());
    let mut copy = original.clone();
    copy.xattrs.insert("com.apple.provenance".into(), b"x".to_vec());
    assert!(filemeta::same(&original, &copy, &Default::default()).unwrap().is_empty());
    // A protected attribute the original did not have is a change.
    let mut tagged = copy.clone();
    tagged.xattrs.insert("com.apple.quarantine".into(), b"0083;".to_vec());
    assert!(filemeta::same(&original, &tagged, &Default::default()).is_err());
    // A protected attribute must keep its value; another one rewritten by the system is reported.
    let mut quarantined = original.clone();
    quarantined.xattrs.insert("com.apple.quarantine".into(), b"0083;a".to_vec());
    let mut requarantined = quarantined.clone();
    requarantined.xattrs.insert("com.apple.quarantine".into(), b"0283;b".to_vec());
    assert!(filemeta::same(&quarantined, &requarantined, &Default::default()).is_err());
    let mut changed = original.clone();
    changed.xattrs.insert("a".into(), b"2".to_vec());
    assert_eq!(filemeta::same(&original, &changed, &Default::default()).unwrap(), ["a"]);
    // A missing attribute is never kept.
    assert!(filemeta::same(&original, &filemeta::Metadata::default(), &Default::default()).is_err());
    let mut acl = original.clone();
    acl.acl = Some("!#acl 1\n".into());
    assert!(filemeta::same(&original, &acl, &Default::default()).is_err());
}

#[test]
fn writing_a_page_back_keeps_the_html_files_metadata() {
    let lib = library("meta-page");
    let dir = temp_dir("meta-page");
    let html = dir.join("deck.html");
    fs::copy(manifest().join("../tests/fixtures/page/deck.html"), &html).unwrap();
    for rel in ["css/look.css", "img/dot.svg"] {
        fs::create_dir_all(dir.join(rel).parent().unwrap()).unwrap();
        fs::copy(manifest().join("../tests/fixtures/page").join(rel), dir.join(rel)).unwrap();
    }
    decorated(&html);
    let before = filemeta::read(&html).unwrap();
    let deck = lib.import_path(&html).unwrap();
    let was = deck["slides"][1]["texts"][0]["text"].clone();
    let saved = lib.save(&json!({"id": deck["id"], "generation": deck["generation"], "index": 1,
                                 "texts": [{"node": 0, "text": "Kept tags", "was": was}]})).unwrap();
    let reply = lib.write_origin(&json!({"id": saved["id"], "generation": saved["generation"], "force": false})).unwrap();
    assert_eq!(reply["written"], true);
    assert!(read(&html).contains("Kept tags"));
    filemeta::same(&before, &filemeta::read(&html).unwrap(), &Default::default()).unwrap();
    assert_eq!(filemeta::read(&html).unwrap().acl, before.acl);
    assert_eq!(filemeta::read(&html).unwrap().xattrs["com.apple.quarantine"], QUARANTINE.as_bytes());
}

#[test]
fn an_acl_that_forbids_replacing_the_file_leaves_it() {
    let dir = temp_dir("meta-deny");
    let file = dir.join("deck.html");
    fs::write(&file, "old").unwrap();
    decorated(&file);
    run("/bin/chmod", &["+a", "everyone deny delete", file.to_str().unwrap()]);
    let before = filemeta::read(&file).unwrap();
    let err = replace_file(&file, b"new", b"old", filemeta::copy).unwrap_err();
    assert!(err.contains("원본은 바뀌지 않았습니다"), "{err}");
    assert_eq!(fs::read(&file).unwrap(), b"old");
    assert_eq!(filemeta::read(&file).unwrap().acl, before.acl);
    assert!(no_temp_files(&dir));
    run("/bin/chmod", &["-N", file.to_str().unwrap()]);
}

#[test]
fn a_file_changed_since_it_was_read_is_not_replaced() {
    let dir = temp_dir("meta-changed");
    let file = dir.join("deck.html");
    fs::write(&file, "theirs").unwrap();
    let err = replace_file(&file, b"new", b"old", filemeta::copy).unwrap_err();
    assert_eq!(err, ORIGIN_CHANGED);
    assert_eq!(fs::read(&file).unwrap(), b"theirs");
    assert!(no_temp_files(&dir));
}

#[test]
fn attributes_the_system_keeps_are_not_written_to_the_copy() {
    let dir = temp_dir("meta-system");
    let (from, to) = (dir.join("from.html"), dir.join("to.html"));
    fs::write(&from, "old").unwrap();
    fs::write(&to, "new").unwrap();
    run("/usr/bin/xattr", &["-w", "org.example.note", "keep me", from.to_str().unwrap()]);
    run("/usr/bin/xattr", &["-w", "org.example.stamp", "agent value", from.to_str().unwrap()]);
    // A name the system stamped on the new file by itself is left to the system.
    let managed = ["org.example.stamp".to_string()].into_iter().collect();
    filemeta::copy(&from, &to, &managed).unwrap();
    let copied = filemeta::read(&to).unwrap();
    assert_eq!(copied.xattrs["org.example.note"], b"keep me");
    assert!(!copied.xattrs.contains_key("org.example.stamp"), "{:?}", copied.xattrs.keys());
    // Neither is the sandbox access list or provenance, which same() does not compare either.
    let mut original = filemeta::read(&from).unwrap();
    original.xattrs.insert("com.apple.macl".into(), vec![1, 2]);
    original.xattrs.insert("com.apple.provenance".into(), vec![3]);
    filemeta::same(&original, &copied, &managed).unwrap();
    // A protected attribute is still compared when the system also stamped it on the new file.
    run("/usr/bin/xattr", &["-w", "com.apple.quarantine", QUARANTINE, from.to_str().unwrap()]);
    let stamped = ["com.apple.quarantine".to_string()].into_iter().collect();
    filemeta::copy(&from, &to, &stamped).unwrap();
    assert_eq!(filemeta::read(&to).unwrap().xattrs["com.apple.quarantine"], QUARANTINE.as_bytes());
    let mut changed = filemeta::read(&to).unwrap();
    changed.xattrs.insert("com.apple.quarantine".into(), b"0083;00000000;Other;".to_vec());
    assert!(filemeta::same(&filemeta::read(&from).unwrap(), &changed, &stamped).is_err());
}

#[test]
fn a_read_only_original_is_replaced_with_its_attributes_and_mode() {
    use std::os::unix::fs::PermissionsExt;
    let dir = temp_dir("meta-readonly");
    let file = dir.join("deck.html");
    fs::write(&file, "old").unwrap();
    decorated(&file);
    fs::set_permissions(&file, fs::Permissions::from_mode(0o444)).unwrap();
    let before = filemeta::read(&file).unwrap();
    replace_file(&file, b"new", b"old", filemeta::copy).unwrap();
    assert_eq!(fs::read(&file).unwrap(), b"new");
    assert_eq!(fs::metadata(&file).unwrap().permissions().mode() & 0o777, 0o444);
    filemeta::same(&before, &filemeta::read(&file).unwrap(), &Default::default()).unwrap();
    assert!(no_temp_files(&dir));
}

#[test]
fn hidden_flag_and_group_are_kept_on_the_replacement() {
    let dir = temp_dir("meta-flags");
    let file = dir.join("deck.html");
    fs::write(&file, "old").unwrap();
    decorated(&file);
    // `everyone` (gid 12) is a group every macOS user belongs to, unlike the folder's default.
    run("/usr/bin/chgrp", &["everyone", file.to_str().unwrap()]);
    run("/usr/bin/chflags", &["hidden", file.to_str().unwrap()]);
    let before = filemeta::owner(&file).unwrap();
    assert_eq!(before.gid, 12);
    assert!(before.flags & 0x8000 != 0, "UF_HIDDEN set: {:x}", before.flags);
    replace_file(&file, b"new", b"old", filemeta::copy).unwrap();
    assert_eq!(fs::read(&file).unwrap(), b"new");
    filemeta::same_owner(&before, &filemeta::owner(&file).unwrap()).unwrap();
    assert!(no_temp_files(&dir));
}

#[test]
fn a_locked_original_is_not_replaced_or_unlocked() {
    let dir = temp_dir("meta-locked");
    let file = dir.join("deck.html");
    fs::write(&file, "old").unwrap();
    run("/usr/bin/chflags", &["uchg", file.to_str().unwrap()]);
    /// Unlocks the test's own file however the test ends, so the temp folder can be removed.
    struct Unlock<'a>(&'a Path);
    impl Drop for Unlock<'_> {
        fn drop(&mut self) {
            let _ = Command::new("/usr/bin/chflags").arg("nouchg").arg(self.0).status();
        }
    }
    let _unlock = Unlock(&file);
    let before = filemeta::owner(&file).unwrap();
    let err = replace_file(&file, b"new", b"old", filemeta::copy).unwrap_err();
    assert!(err.starts_with(ORIGIN_METADATA) && err.contains("잠겨"), "{err}");
    assert_eq!(fs::read(&file).unwrap(), b"old");
    assert_eq!(filemeta::owner(&file).unwrap(), before, "still locked");
    assert!(no_temp_files(&dir));
}

#[test]
fn another_owner_or_a_system_flag_is_refused_before_writing() {
    let me = filemeta::euid();
    let mine = filemeta::Owner { uid: me, gid: 20, flags: 0 };
    assert_eq!(filemeta::owner_refusal(&mine, me), None);
    assert_eq!(filemeta::owner_refusal(&filemeta::Owner { flags: 0x8000 | 0x20 | 0x40, ..mine }, me), None,
               "hidden, compressed and tracked are fine");
    let other = filemeta::owner_refusal(&filemeta::Owner { uid: me + 1, ..mine }, me).unwrap();
    assert!(other.contains("소유자") && other.contains("관리자 권한"), "{other}");
    for locked in [0x2, 0x4, 0x20000, 0x40000] {
        assert!(filemeta::owner_refusal(&filemeta::Owner { flags: locked, ..mine }, me).unwrap().contains("잠겨"));
    }
    let restricted = filemeta::owner_refusal(&filemeta::Owner { flags: 0x80000, ..mine }, me).unwrap();
    assert!(restricted.contains("시스템만"), "{restricted}");
    // A difference after the fact is reported, flags included.
    assert!(filemeta::same_owner(&mine, &filemeta::Owner { flags: 0x8000, ..mine }).is_err());
    assert!(filemeta::same_owner(&mine, &filemeta::Owner { gid: 12, ..mine }).is_err());
}
