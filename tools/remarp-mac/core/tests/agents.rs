//! AI CLI adapters with a fake executable (ported from the baseline test_agents.py).
mod common;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::process::Command;
use std::sync::{Mutex, MutexGuard};

use common::temp_dir;
use remarp_core::agents::{handoff, suggest};
use remarp_core::library::NO_ORIGIN;

/// Tests that write an executable or start a process run one at a time. A fork in another test
/// thread while a fake CLI is still open for writing makes its exec fail with ETXTBSY.
fn serial() -> MutexGuard<'static, ()> {
    static LOCK: Mutex<()> = Mutex::new(());
    LOCK.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

const FAKE: &str = r#"#!/usr/bin/env python3
import sys
from pathlib import Path
args = sys.argv[1:]
assert args[args.index('--model')+1] == 'local-test-model'
if args[0] == 'chat':
    assert '--no-interactive' in args and '발표' in args[-1]
elif args[0] == 'exec':
    assert '발표' in sys.stdin.read()
    Path(args[args.index('--output-last-message')+1]).write_text('changed')
    sys.exit(0)
else:
    assert '--print' in args and '발표' in sys.stdin.read()
print('changed')
"#;

#[test]
fn every_provider_returns_its_suggestion() {
    let _serial = serial();
    let cli = temp_dir("agents").join("provider");
    fs::write(&cli, FAKE).unwrap();
    fs::set_permissions(&cli, fs::Permissions::from_mode(0o700)).unwrap();
    for provider in ["Claude", "Codex", "Kiro"] {
        let out = suggest(provider, &cli.to_string_lossy(), "local-test-model", "발표 원고를 줄여줘", "발표 내용", "notes");
        assert_eq!(out.as_deref(), Ok("changed"), "{provider}");
    }
}

#[test]
fn a_relative_or_missing_executable_is_refused() {
    for path in ["claude", "/no/such/cli"] {
        let err = suggest("Claude", path, "", "x", "y", "body").unwrap_err();
        assert!(err.contains("절대 경로"), "{err}");
    }
}

#[test]
fn a_failing_cli_reports_its_provider() {
    let _serial = serial();
    let cli = temp_dir("agents-fail").join("provider");
    fs::write(&cli, "#!/bin/sh\nexit 3\n").unwrap();
    fs::set_permissions(&cli, fs::Permissions::from_mode(0o700)).unwrap();
    let err = suggest("Codex", &cli.to_string_lossy(), "", "x", "y", "body").unwrap_err();
    assert!(err.starts_with("Codex CLI 실패"), "{err}");
}

const REQUEST: &str = "흐름을\n단계로 -->";
const ISSUE: &str = "<!-- issue: 애니메이션(라인 아트 장면): 흐름을 단계로 → -->";

#[test]
fn handoff_text_names_the_file_slide_and_issue() {
    let out = handoff("/d/deck.md", "deck.md", 6, "제목", "라인 아트 장면", REQUEST).unwrap();
    assert_eq!(out["issue"], ISSUE);
    let text = out["text"].as_str().unwrap();
    assert!(text.starts_with("/d/deck.md에서 제목이 \"제목\"인 슬라이드(앱 기준 7번)"), "{text}");
    assert!(text.ends_with(ISSUE), "{text}");
}

#[test]
fn a_project_folder_origin_names_the_block_file() {
    let dir = temp_dir("handoff-folder");
    let out = handoff(&dir.to_string_lossy(), "02-intro.md", 0, "T", "순차 공개", "x").unwrap();
    let text = out["text"].as_str().unwrap();
    assert!(text.starts_with(&format!("{}에서", dir.join("02-intro.md").display())), "{text}");
}

#[test]
fn an_untitled_slide_says_so() {
    let out = handoff("/d/deck.md", "deck.md", 0, "", "순차 공개", "x").unwrap();
    assert!(out["text"].as_str().unwrap().contains("제목이 \"(제목 없음)\"인"), "{}", out["text"]);
}

#[test]
fn the_issue_survives_the_compiler() {
    let _serial = serial();
    let dir = temp_dir("handoff-compiler");
    let issue = handoff("/d/deck.md", "deck.md", 0, "T", "라인 아트 장면", REQUEST).unwrap()["issue"].as_str().unwrap().to_string();
    fs::write(dir.join("deck.remarp.md"), format!("---\n## T\n\n{issue}\n\n- a\n")).unwrap();
    let compiler = common::manifest().join("../../../plugins/aws-content-plugin/skills/reactive-presentation/scripts/remarp_to_slides.py");
    let listed = Command::new("python3").arg("-B").arg(&compiler).arg("issues").arg(dir.join("deck.remarp.md")).arg("--json").output().unwrap();
    assert!(listed.status.success(), "{}", String::from_utf8_lossy(&listed.stderr));
    let issues: serde_json::Value = serde_json::from_slice(&listed.stdout).unwrap();
    assert_eq!(issues[0]["issue"], "애니메이션(라인 아트 장면): 흐름을 단계로 →");
    let out = dir.join("out");
    let built = Command::new("python3").arg("-B").arg(common::manifest().join("../app/compile.py"))
        .arg("build").arg(&dir).arg(&out).arg("deck.remarp.md").output().unwrap();
    assert!(built.status.success(), "{}", String::from_utf8_lossy(&built.stdout));
    let reply: serde_json::Value = serde_json::from_slice(built.stdout.trim_ascii_end().rsplit(|b| *b == b'\n').next().unwrap()).unwrap();
    let html = fs::read_to_string(out.join(reply["html"].as_str().unwrap())).unwrap();
    assert!(!html.contains("issue:"), "the build keeps the issue comment");
}

#[test]
fn handoff_without_origin_or_request_is_refused() {
    assert_eq!(handoff("", "deck.md", 0, "T", "순차 공개", "x").unwrap_err(), NO_ORIGIN);
    assert_eq!(handoff("/d/deck.md", "deck.md", 0, "T", "순차 공개", " \n ").unwrap_err(), "요청을 입력하세요.");
}
