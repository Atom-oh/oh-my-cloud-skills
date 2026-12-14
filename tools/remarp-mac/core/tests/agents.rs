//! AI CLI adapters with a fake executable (ported from the baseline test_agents.py).
mod common;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::process::Command;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard};
use std::time::Duration;

use common::temp_dir;
use remarp_core::agents::{animate, handoff, strip_outer_fence, suggest, timeout_for, AnimateRequest};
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

/// A provider CLI that saves the prompt it got beside itself as `prompt` and answers with the
/// text of `reply` in the same folder.
const CAPTURE: &str = r#"#!/usr/bin/env python3
import sys
from pathlib import Path
here = Path(sys.argv[0]).parent
args = sys.argv[1:]
prompt = args[-1] if args[0] == 'chat' else sys.stdin.read()
(here / 'prompt').write_text(prompt)
reply = (here / 'reply').read_text()
if args[0] == 'exec':
    Path(args[args.index('--output-last-message') + 1]).write_text(reply)
else:
    print(reply)
"#;

fn capture_cli(label: &str, reply: &str) -> PathBuf {
    let dir = temp_dir(label);
    let cli = dir.join("provider");
    fs::write(&cli, CAPTURE).unwrap();
    fs::write(dir.join("reply"), reply).unwrap();
    fs::set_permissions(&cli, fs::Permissions::from_mode(0o700)).unwrap();
    cli
}

fn app_dir() -> PathBuf {
    common::manifest().join("../app")
}

fn request(provider: &str, cli: &Path, technique: &str, notes: &str) -> AnimateRequest {
    AnimateRequest {
        provider: provider.into(),
        executable: cli.to_string_lossy().into_owned(),
        model: String::new(),
        technique: technique.into(),
        instruction: "단계로 보여줘".into(),
        body: "## 배포 흐름\n\n- 빌드\n- 배포".into(),
        notes: notes.into(),
        index: 2,
        previous_title: "앞".into(),
        next_title: "뒤".into(),
    }
}

#[test]
fn animate_sends_the_contract_and_the_slide() {
    let _serial = serial();
    for provider in ["Claude", "Codex", "Kiro"] {
        let cli = capture_cli("animate-prompt", "## 배포 흐름\n\n- 빌드 {.click}");
        animate(&request(provider, &cli, "fragments", ""), &app_dir()).unwrap();
        let prompt = fs::read_to_string(cli.with_file_name("prompt")).unwrap();
        for needle in ["{.click}", "<contract>", "- 빌드\\n- 배포", "\"slide_number\":3", "scene-s<N>"] {
            assert!(prompt.contains(needle), "{provider}: {needle}");
        }
    }
}

#[test]
fn a_fenced_reply_with_notes_is_split() {
    let _serial = serial();
    let cli = capture_cli("animate-split", "```markdown\n## T\n\n- a {.click}\n\n:::notes\n하나↓\n:::\n```\n");
    let out = animate(&request("Claude", &cli, "fragments", "옛 노트"), &app_dir()).unwrap();
    assert_eq!(out["notes"], "하나↓");
    let body = out["body"].as_str().unwrap();
    assert!(!body.contains("```") && !body.contains(":::notes"), "{body}");
    assert!(body.starts_with("## T") && body.contains("- a {.click}"), "{body}");
}

#[test]
fn a_code_sample_inside_the_body_survives() {
    let _serial = serial();
    let reply = "## T\n\n```python\nprint(1)\n```\n\n- a {.click}";
    let cli = capture_cli("animate-inner", reply);
    let out = animate(&request("Claude", &cli, "fragments", ""), &app_dir()).unwrap();
    assert_eq!(out["body"].as_str().unwrap().trim(), reply);
    assert!(out["notes"].is_null());
}

#[test]
fn unchanged_notes_come_back_null() {
    let _serial = serial();
    let cli = capture_cli("animate-same", "## T\n\n:::notes\n같은 노트↓\n:::");
    let out = animate(&request("Claude", &cli, "fragments", "같은 노트↓\n"), &app_dir()).unwrap();
    assert!(out["notes"].is_null(), "{}", out["notes"]);
}

#[test]
fn a_reply_with_a_broken_notes_block_is_refused() {
    let _serial = serial();
    for reply in ["## T\n\n- a\n\n:::notes\nA↓\nB↓", "## T\n\n:::notes\nA↓\n:::script\nx\n:::\nB↓\n:::",
                  "## T\n\n- a {.click}\n  :::notes\n  하나↓\n  :::\n", "## T\n\n:::notes\nA↓\n  :::script\n  x\n:::"] {
        let cli = capture_cli("animate-stray", reply);
        let err = animate(&request("Claude", &cli, "fragments", ""), &app_dir()).unwrap_err();
        assert!(err.contains("노트 블록"), "{reply}: {err}");
    }
}

#[test]
fn a_reply_whose_notes_hold_a_separator_is_refused() {
    let _serial = serial();
    let cli = capture_cli("animate-separator", "## T\n\n:::notes\nA↓\n---\nB↓\n:::");
    let err = animate(&request("Claude", &cli, "fragments", ""), &app_dir()).unwrap_err();
    assert!(err.contains("노트 블록"), "{err}");
}

#[test]
fn timeouts_by_technique() {
    for technique in ["fragments", "canvas"] {
        assert_eq!(timeout_for(technique), Duration::from_secs(180), "{technique}");
    }
    for technique in ["auto", "line-art", "sketch", "smil"] {
        assert_eq!(timeout_for(technique), Duration::from_secs(360), "{technique}");
    }
}

#[test]
fn an_unknown_technique_is_refused_before_the_cli_runs() {
    let _serial = serial();
    let cli = capture_cli("animate-unknown", "## T");
    assert!(animate(&request("Claude", &cli, "nope", ""), &app_dir()).is_err());
    assert!(!cli.with_file_name("prompt").exists(), "the CLI ran for an unknown technique");
}

#[test]
fn only_a_whole_reply_fence_is_stripped() {
    assert_eq!(strip_outer_fence("```md\n## T\n```"), "## T");
    assert_eq!(strip_outer_fence("## T\n\n```\ncode\n```"), "## T\n\n```\ncode\n```");
}

#[test]
fn the_colour_rule_leaves_canvas_hex_alone() {
    let _serial = serial();
    let cli = capture_cli("animate-canvas-prompt", "## 배포 흐름");
    animate(&request("Claude", &cli, "canvas", ""), &app_dir()).unwrap();
    let prompt = fs::read_to_string(cli.with_file_name("prompt")).unwrap();
    assert!(prompt.contains("Inside a :::canvas block, write colours as the hex values the contract shows"), "{prompt}");
    assert!(!prompt.contains("\nUse theme variables"), "an unscoped colour rule turns canvas colours into var(--...)");
}

#[test]
fn a_canvas_reply_keeps_its_steps_through_the_compiler() {
    let _serial = serial();
    let reply = "## 배포 흐름\n\n:::canvas\nbox a \"Build\" at 30,210 size 90,30 color #FF9900 step 1\nbox b \"Deploy\" at 180,210 size 90,30 color #3B48CC step 2\n:::";
    let cli = capture_cli("animate-canvas-build", reply);
    let out = animate(&request("Claude", &cli, "canvas", ""), &app_dir()).unwrap();
    let dir = temp_dir("animate-canvas-deck");
    fs::write(dir.join("deck.remarp.md"), format!("---\n{}\n", out["body"].as_str().unwrap())).unwrap();
    let target = dir.join("out");
    let built = Command::new("python3").arg("-B").arg(app_dir().join("compile.py"))
        .arg("build").arg(&dir).arg(&target).arg("deck.remarp.md").output().unwrap();
    assert!(built.status.success(), "{}", String::from_utf8_lossy(&built.stdout));
    let reply: serde_json::Value = serde_json::from_slice(built.stdout.trim_ascii_end().rsplit(|b| *b == b'\n').next().unwrap()).unwrap();
    let html = fs::read_to_string(target.join(reply["html"].as_str().unwrap())).unwrap();
    for step in ["if (step >= 1) { drawBox(ctx, 30, 210, 90, 30, 'Build', '#FF9900')", "if (step >= 2)"] {
        assert!(html.contains(step), "missing {step}");
    }
}
