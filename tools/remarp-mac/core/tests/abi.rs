//! The call contract, panic safety and the Python runner.
use std::ffi::{CStr, CString};
use std::time::{Duration, Instant};

use remarp_core::{call, guarded, python, remarp_call, remarp_free};
use serde_json::{json, Value};

fn reply(request: &str) -> Value {
    serde_json::from_str(&call(request)).expect("every reply is JSON")
}

#[test]
fn ping_answers_ok() {
    let r = reply(r#"{"op":"ping"}"#);
    assert_eq!(r["ok"], true);
}

#[test]
fn unknown_op_and_bad_json_are_errors_not_crashes() {
    assert_eq!(reply(r#"{"op":"nope"}"#)["ok"], false);
    let bad = reply("{not json");
    assert_eq!(bad["ok"], false);
    assert!(bad["error"].as_str().unwrap().len() > 0);
}

#[test]
fn a_panic_becomes_an_error_reply() {
    let r: Value = serde_json::from_str(&guarded(|| -> Result<Value, String> { panic!("boom") })).unwrap();
    assert_eq!(r["ok"], false);
    assert!(r["error"].as_str().unwrap().starts_with("내부 오류"), "{r}");
}

#[test]
fn c_interface_round_trips_and_frees() {
    let request = CString::new(r#"{"op":"ping"}"#).unwrap();
    let out = remarp_call(request.as_ptr());
    assert!(!out.is_null());
    let text = unsafe { CStr::from_ptr(out) }.to_str().unwrap().to_owned();
    remarp_free(out);
    assert_eq!(serde_json::from_str::<Value>(&text).unwrap(), json!({"ok": true, "result": "pong"}));
}

#[test]
fn python_returns_the_last_stdout_line_and_reads_stdin() {
    let out = python::run(&["-c", "import sys; print('noise'); print(sys.stdin.read().upper())"],
                          Some("ab"), Duration::from_secs(20)).unwrap();
    assert_eq!(out, "AB");
}

#[test]
fn python_error_json_becomes_err() {
    let err = python::run(&["-c", "import json, sys; print(json.dumps({'error': '원본 없음'})); sys.exit(1)"],
                          None, Duration::from_secs(20)).unwrap_err();
    assert_eq!(err, "원본 없음");
}

#[test]
fn python_is_killed_at_the_timeout() {
    let start = Instant::now();
    let err = python::run(&["-c", "import time; time.sleep(30)"], None, Duration::from_secs(1)).unwrap_err();
    // Only that the sleep was cut short: a loaded runner may need more than a second to start Python.
    assert!(start.elapsed() < Duration::from_secs(15), "took {:?}", start.elapsed());
    assert!(err.contains("시간"), "{err}");
}

#[test]
fn a_descendant_holding_the_pipe_does_not_outlive_the_timeout() {
    let start = Instant::now();
    // The direct child exits at once; its grandchild keeps the inherited stdout open for 30 s.
    let script = "import subprocess, sys; subprocess.Popen(['sleep', '30']); print('{}')";
    let _ = python::run(&["-c", script], None, Duration::from_secs(2));
    assert!(start.elapsed() < Duration::from_secs(10), "took {:?}", start.elapsed());
}
