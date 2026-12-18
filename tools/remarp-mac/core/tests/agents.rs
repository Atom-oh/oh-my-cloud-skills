//! AI CLI adapters with a fake executable (ported from the baseline test_agents.py).
mod common;
use std::ffi::{OsStr, OsString};
use std::fs;
use std::os::unix::fs::{symlink, PermissionsExt};
use std::process::Command;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard};
use std::time::Duration;

use common::temp_dir;
use remarp_core::agents::{animate, child_path, handoff, node_version, nvm_bins, nvm_node_bin, path_from, strip_outer_fence, suggest, timeout_for,
                          AnimateRequest, CLAUDE_LOGIN, NO_EXECUTABLE, is_claude_login_line};
use remarp_core::python::{run_process, run_process_env};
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
        assert_eq!(err, NO_EXECUTABLE, "{path}");
        assert!(err.contains("실행 파일을 선택"), "{err}");
    }
}

/// A `node` that says it ran and which PATH it was found on.
const FAKE_NODE: &str = "#!/bin/sh\n/bin/cat >/dev/null\nprintf 'fake-node %s\\n' \"$PATH\"\n";

fn executable(path: &Path, text: &str) {
    fs::create_dir_all(path.parent().unwrap()).unwrap();
    fs::write(path, text).unwrap();
    fs::set_permissions(path, fs::Permissions::from_mode(0o700)).unwrap();
}

/// An npm install as Finder leaves it: `bin/claude` links to a `#!/usr/bin/env node` script and
/// `node` sits beside the link, in a folder this test process's PATH does not name. The host's
/// own `node`, if any, comes later in the child's PATH than the fake one.
#[test]
fn an_npm_cli_finds_node_beside_its_link() {
    let _serial = serial();
    let root = temp_dir("agents-node");
    let bin = root.join("nvm/bin");
    executable(&root.join("nvm/lib/node_modules/cli/cli.js"), "#!/usr/bin/env node\n");
    executable(&bin.join("node"), FAKE_NODE);
    symlink("../lib/node_modules/cli/cli.js", bin.join("claude")).unwrap();
    // A link the user keeps in another folder, pointing at the npm link.
    fs::create_dir_all(root.join("home-bin")).unwrap();
    symlink(bin.join("claude"), root.join("home-bin/claude")).unwrap();
    let before = std::env::var_os("PATH");
    let home = std::env::var_os("HOME").map(PathBuf::from);
    for (chosen, first) in [(bin.join("claude"), vec![bin.clone()]), (root.join("home-bin/claude"), vec![root.join("home-bin"), bin.clone()])] {
        let reply = suggest("Claude", &chosen.to_string_lossy(), "", "x", "y", "notes").unwrap();
        let path = reply.strip_prefix("fake-node ").unwrap_or_else(|| panic!("{}: {reply}", chosen.display()));
        assert_eq!(OsStr::new(path), child_path(&chosen, before.as_deref(), home.as_deref()), "{}", chosen.display());
        let dirs: Vec<PathBuf> = std::env::split_paths(path).collect();
        assert_eq!(dirs[..first.len()], first[..], "{path}");
        for dir in ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"] {
            assert!(dirs.contains(&PathBuf::from(dir)), "{dir} missing from {path}");
        }
    }
    assert_eq!(std::env::var_os("PATH"), before, "the app's own PATH changed");
}

#[test]
fn a_finder_path_gains_the_cli_folder_and_homebrew() {
    let cli = Path::new("/Users/u/.npm-global/bin/claude");
    assert_eq!(child_path(cli, Some(OsStr::new("/usr/bin:/bin:/usr/sbin:/sbin")), None),
               OsStr::new("/Users/u/.npm-global/bin:/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"));
    assert_eq!(child_path(cli, None, None),
               OsStr::new("/Users/u/.npm-global/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"));
    // A relative HOME is not used.
    assert_eq!(child_path(cli, None, Some(Path::new("home"))), child_path(cli, None, None));
}

#[test]
fn relative_repeated_and_colon_entries_are_left_out() {
    let inherited = OsStr::new("bin::.:/opt/x:/usr/local/bin:/opt/x:/Users/u/.npm-global/bin");
    assert_eq!(child_path(Path::new("/Users/u/.npm-global/bin/codex"), Some(inherited), None),
               OsStr::new("/Users/u/.npm-global/bin:/opt/x:/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"));
    assert_eq!(child_path(Path::new("/Volumes/a:b/claude"), Some(OsStr::new("/usr/bin")), None),
               OsStr::new("/usr/bin:/opt/homebrew/bin:/usr/local/bin:/bin:/usr/sbin:/sbin"));
}

/// An nvm folder for each name, with a fake `node` that prints its version unless `node` is false.
fn nvm_home(label: &str, versions: &[(&str, bool)]) -> PathBuf {
    let home = temp_dir(label);
    for (name, node) in versions {
        let bin = home.join(".nvm/versions/node").join(name).join("bin");
        fs::create_dir_all(&bin).unwrap();
        if *node {
            executable(&bin.join("node"), &format!("#!/bin/sh\n/bin/cat >/dev/null\nprintf 'nvm-node {name}\\n'\n"));
        }
    }
    home
}

#[test]
fn node_versions_compare_as_numbers() {
    assert_eq!(node_version("v20.11.1"), Some((20, 11, 1)));
    assert_eq!(node_version("18.2.0"), Some((18, 2, 0)));
    for name in ["system", "v20", "v20.1", "v1.2.3.4", "v1.2.3-rc.1", "v1..3", "vv1.2.3", "v99999999999999999999.0.0", "v-1.2.3", ""] {
        assert_eq!(node_version(name), None, "{name}");
    }
}

#[test]
fn nvm_folders_are_newest_first_and_need_a_node() {
    let _serial = serial();
    let home = nvm_home("agents-nvm-order", &[
        ("v9.11.2", true), ("v20.9.0", true), ("v18.2.0", true), ("v20.11.1", true),
        ("v22.1.0", false), ("system", true), ("v20", true),
    ]);
    let names = |bins: Vec<PathBuf>| -> Vec<String> {
        bins.iter().map(|bin| bin.parent().unwrap().file_name().unwrap().to_string_lossy().into_owned()).collect()
    };
    assert_eq!(names(nvm_bins(&home)), ["v22.1.0", "v20.11.1", "v20.9.0", "v18.2.0", "v9.11.2"]);
    // v22.1.0 has no node, so the next version stands in.
    assert_eq!(names(nvm_node_bin(&home).into_iter().collect()), ["v20.11.1"]);
    assert!(nvm_bins(&home.join("no-such-home")).is_empty());
    // Finder's PATH, then Homebrew, then one nvm folder, then the system folders it lacks.
    let cli = Path::new("/Users/u/.npm-global/bin/claude");
    let nvm = |v: &str| home.join(".nvm/versions/node").join(v).join("bin").to_string_lossy().into_owned();
    assert_eq!(child_path(cli, Some(OsStr::new("/usr/bin:/bin")), Some(&home)).to_string_lossy(),
               format!("/Users/u/.npm-global/bin:/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin:{}:/usr/sbin:/sbin", nvm("v20.11.1")));
}

/// More entries than any cap would keep, valid and not, in whatever order the folder lists them:
/// every valid version is kept and sorted, and the only `node` (in the oldest) is still found.
#[test]
fn every_nvm_entry_counts_however_many_there_are() {
    let _serial = serial();
    let mut versions: Vec<(String, bool)> = (0..260).map(|i| (format!("v{}.{}.{}", i % 13, i / 13, i % 7), false)).collect();
    versions.extend((0..120).map(|i| (format!("not-a-version-{i}"), true)));
    versions.push(("v0.0.1".into(), true));
    let borrowed: Vec<(&str, bool)> = versions.iter().map(|(n, node)| (n.as_str(), *node)).collect();
    let home = nvm_home("agents-nvm-many", &borrowed);
    let mut expected: Vec<(u64, u64, u64)> = versions.iter().filter_map(|(n, _)| node_version(n)).collect();
    expected.sort_by(|a, b| b.cmp(a));
    expected.dedup();
    let found: Vec<(u64, u64, u64)> = nvm_bins(&home).iter()
        .map(|bin| node_version(&bin.parent().unwrap().file_name().unwrap().to_string_lossy()).unwrap()).collect();
    assert_eq!(found.len(), 261);
    assert_eq!(found, expected);
    assert_eq!(nvm_node_bin(&home), Some(home.join(".nvm/versions/node/v0.0.1/bin")));
}

/// Finder with a split install: `~/.npm-global/bin/claude` is a `#!/usr/bin/env node` script
/// (no link to follow) and `node` exists only under `~/.nvm`. The child PATH names no host folder,
/// so a `node` installed on this machine cannot stand in for the fake one.
#[test]
fn an_npm_global_cli_runs_with_node_only_under_nvm() {
    let _serial = serial();
    let home = nvm_home("agents-split", &[("v18.2.0", true), ("v20.11.1", true), ("v22.1.0", false)]);
    let cli = home.join(".npm-global/bin/claude");
    executable(&cli, "#!/usr/bin/env node\n");
    let before = std::env::var_os("PATH");
    let run = |path: OsString| run_process_env(&cli.to_string_lossy(), &[], Some("x"), Duration::from_secs(10), None, &[("PATH", path)]).unwrap();
    let found = run(path_from(&cli, None, Some(&home), &[], &[]));
    assert!(found.success, "{}", found.stderr);
    assert_eq!(found.stdout.trim(), "nvm-node v20.11.1");
    let missing = run(path_from(&cli, None, None, &[], &[]));
    assert!(!missing.success && !missing.stdout.contains("node"), "node was found without nvm: {}", missing.stdout);
    assert_eq!(std::env::var_os("PATH"), before, "the app's own PATH changed");
}

/// A Claude CLI that is not signed in prints why, with text that must not reach the app.
const SIGNED_OUT: &str = "#!/bin/sh\n/bin/cat >/dev/null\necho 'Invalid API key · Please run /login'\necho 'token sk-ant-secret-0000' >&2\nexit 1\n";

#[test]
fn claude_sign_in_diagnostics_are_told_apart_from_quotes() {
    for line in [
        "Invalid API key · Please run /login", "Not logged in · Please run /login", "Login expired · Please run /login",
        "OAuth token revoked · Please run /login", "Not logged in. Run claude auth login to authenticate.",
        "Your session has expired. Please run /login to sign in again.",
        "API Error: 401 {\"type\":\"error\",\"error\":{\"type\":\"authentication_error\"}} · Please run /login",
        "  OAuth token has expired. Please obtain a new token or refresh your existing token.  ",
    ] {
        assert!(is_claude_login_line(line), "{line}");
    }
    for line in [
        "Error: request failed: the slide says \"not logged in\"",
        "API Error: 500 the prompt quoted 'Please run /login' in the middle",
        "Error: rate limited", "", "/login",
    ] {
        assert!(!is_claude_login_line(line), "{line}");
    }
}

#[test]
fn a_signed_out_claude_says_to_log_in_without_its_output() {
    let _serial = serial();
    let dir = temp_dir("agents-login");
    let cli = dir.join("claude");
    executable(&cli, SIGNED_OUT);
    let err = suggest("Claude", &cli.to_string_lossy(), "", "x", "y", "body").unwrap_err();
    assert_eq!(err, CLAUDE_LOGIN);
    for raw in ["sk-ant", "Invalid API key", "/login"] {
        assert!(!err.contains(raw), "{err}");
    }
    // A diagnostic that only reaches stderr counts as well.
    let stderr = dir.join("stderr");
    executable(&stderr, "#!/bin/sh\n/bin/cat >/dev/null\necho 'Not logged in · Please run /login' >&2\nexit 1\n");
    assert_eq!(suggest("Claude", &stderr.to_string_lossy(), "", "x", "y", "body").unwrap_err(), CLAUDE_LOGIN);
    // Other providers, a plain failure, and a phrase quoted after a general error keep the plain message.
    let err = suggest("Codex", &cli.to_string_lossy(), "", "x", "y", "body").unwrap_err();
    assert!(err.starts_with("Codex CLI 실패") && !err.contains("sk-ant"), "{err}");
    for (name, script) in [
        ("plain", "echo 'rate limited sk-ant-secret-0000' >&2\nexit 2"),
        ("quoted", "echo 'Error: the slide says \"not logged in\"'\nexit 1"),
        ("later", "echo 'Error: request failed'\necho 'Not logged in · Please run /login'\necho 'Error: failed' >&2\necho 'not logged in' >&2\nexit 1"),
    ] {
        let failing = dir.join(name);
        executable(&failing, &format!("#!/bin/sh\n/bin/cat >/dev/null\n{script}\n"));
        let err = suggest("Claude", &failing.to_string_lossy(), "", "x", "y", "body").unwrap_err();
        assert!(err.starts_with("Claude CLI 실패") && !err.contains("sk-ant") && !err.contains("logged"), "{name}: {err}");
    }
}

/// Python helpers and every other child keep the app's PATH as it is.
#[test]
fn other_children_inherit_the_app_path_unchanged() {
    let _serial = serial();
    let done = run_process("/bin/sh", &["-c".into(), "printf %s \"$PATH\"".into()], None, Duration::from_secs(10), None).unwrap();
    assert_eq!(OsStr::new(&done.stdout), std::env::var_os("PATH").unwrap_or_default());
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
