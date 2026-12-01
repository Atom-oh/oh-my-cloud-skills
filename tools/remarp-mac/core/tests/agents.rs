//! AI CLI adapters with a fake executable (ported from the baseline test_agents.py).
mod common;
use std::fs;
use std::os::unix::fs::PermissionsExt;

use common::temp_dir;
use remarp_core::agents::suggest;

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
    let cli = temp_dir("agents-fail").join("provider");
    fs::write(&cli, "#!/bin/sh\nexit 3\n").unwrap();
    fs::set_permissions(&cli, fs::Permissions::from_mode(0o700)).unwrap();
    let err = suggest("Codex", &cli.to_string_lossy(), "", "x", "y", "body").unwrap_err();
    assert!(err.starts_with("Codex CLI 실패"), "{err}");
}
