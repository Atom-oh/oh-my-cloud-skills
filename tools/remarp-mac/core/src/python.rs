//! Short-lived Python runs (only `app/compile.py` in production). No Python stays resident.
use std::ffi::OsString;
use std::io::{Read, Write};
use std::os::unix::process::CommandExt;
use std::path::Path;
use std::process::{Child, Command, Stdio};
use std::sync::mpsc::{self, Receiver};
use std::thread;
use std::time::{Duration, Instant};

use serde_json::Value;

/// The interpreter the app uses, searched in the same order as before the rewrite.
pub fn interpreter() -> Option<String> {
    let mut candidates: Vec<String> = std::env::var("REACTIVE_PYTHON").into_iter().collect();
    candidates.extend(["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"].map(String::from));
    candidates.into_iter().find(|p| Path::new(p).is_file())
}

/// What a finished child process left behind.
pub struct Finished {
    pub success: bool,
    pub status: String,
    pub stdout: String,
    pub stderr: String,
}

/// Kill the child and everything it started: the child leads its own process group.
fn kill_group(child: &mut Child) {
    // SAFETY: kill(2) with a negative pid signals the process group the child leads.
    unsafe { libc::kill(-(child.id() as libc::pid_t), libc::SIGKILL) };
    let _ = child.kill();
    let _ = child.wait();
}

/// How long output may still take to arrive after a child that exited near its deadline.
const OUTPUT_GRACE: Duration = Duration::from_millis(500);

fn timed_out(timeout: Duration) -> String {
    format!("시간 초과: {}초 안에 끝나지 않았습니다.", timeout.as_secs())
}

/// Run `program` with `args` in `cwd`, feed `stdin`, and kill it when `timeout` passes. The
/// deadline also covers reading its output, which a process it started may keep open.
pub fn run_process(program: &str, args: &[String], stdin: Option<&str>, timeout: Duration, cwd: Option<&Path>) -> Result<Finished, String> {
    run_process_env(program, args, stdin, timeout, cwd, &[])
}

/// `run_process` with `env` set for the child only; this process's environment stays as it is.
pub fn run_process_env(program: &str, args: &[String], stdin: Option<&str>, timeout: Duration, cwd: Option<&Path>,
                       env: &[(&str, OsString)]) -> Result<Finished, String> {
    let mut command = Command::new(program);
    command.envs(env.iter().map(|(key, value)| (key, value)));
    command.args(args)
        .stdin(if stdin.is_some() { Stdio::piped() } else { Stdio::null() })
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .process_group(0);
    if let Some(dir) = cwd {
        command.current_dir(dir);
    }
    let mut child = command.spawn().map_err(|e| format!("실행하지 못했습니다: {e}"))?;
    if let (Some(text), Some(mut pipe)) = (stdin, child.stdin.take()) {
        let text = text.to_owned();
        thread::spawn(move || {
            let _ = pipe.write_all(text.as_bytes());
        });
    }
    let drain = |mut pipe: Box<dyn Read + Send>| -> Receiver<String> {
        let (sender, receiver) = mpsc::channel();
        thread::spawn(move || {
            let mut bytes = Vec::new();
            let _ = pipe.read_to_end(&mut bytes);
            let _ = sender.send(String::from_utf8_lossy(&bytes).into_owned());
        });
        receiver
    };
    let out = drain(Box::new(child.stdout.take().expect("piped stdout")));
    let err = drain(Box::new(child.stderr.take().expect("piped stderr")));
    let deadline = Instant::now() + timeout;
    let status = loop {
        match child.try_wait() {
            Ok(Some(status)) => break status,
            Ok(None) if Instant::now() >= deadline => {
                kill_group(&mut child);
                return Err(timed_out(timeout));
            }
            Ok(None) => thread::sleep(Duration::from_millis(20)),
            Err(e) => {
                kill_group(&mut child);
                return Err(format!("프로세스 상태를 확인하지 못했습니다: {e}"));
            }
        }
    };
    // A child that exited right at the deadline still gets a moment to have its output read.
    let collect = |pipe: &Receiver<String>| {
        pipe.recv_timeout(deadline.saturating_duration_since(Instant::now()).max(OUTPUT_GRACE))
    };
    let (stdout, stderr) = match (collect(&out), collect(&err)) {
        (Ok(stdout), Ok(stderr)) => (stdout, stderr),
        _ => {
            // A process the child started still holds its output open.
            // SAFETY: as in `kill_group`; the group outlives its exited leader while members remain.
            unsafe { libc::kill(-(child.id() as libc::pid_t), libc::SIGKILL) };
            return Err(timed_out(timeout));
        }
    };
    Ok(Finished {
        success: status.success(),
        status: status.code().map_or_else(|| "signal".to_string(), |c| c.to_string()),
        stdout,
        stderr,
    })
}

/// Run Python with `args`, feed `stdin`, and return the last non-empty stdout line.
/// A non-zero exit returns the `error` of a final `{"error": …}` line when there is one.
/// The child is killed when `timeout` passes.
pub fn run(args: &[&str], stdin: Option<&str>, timeout: Duration) -> Result<String, String> {
    let python = interpreter().ok_or_else(|| "Python 3.9 이상을 설치하세요.".to_string())?;
    let args: Vec<String> = args.iter().map(|a| a.to_string()).collect();
    let done = run_process(&python, &args, stdin, timeout, None)?;
    let last = done.stdout.lines().rev().find(|l| !l.trim().is_empty()).unwrap_or("").to_string();
    if done.success {
        return Ok(last);
    }
    if let Some(message) = serde_json::from_str::<Value>(&last).ok().and_then(|v| v["error"].as_str().map(String::from)) {
        return Err(message);
    }
    let tail: Vec<&str> = done.stderr.lines().rev().take(3).collect();
    Err(format!("Python 실행 실패 ({}): {}", done.status, tail.into_iter().rev().collect::<Vec<_>>().join(" / ")))
}
