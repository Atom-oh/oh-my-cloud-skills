//! Suggestions from a provider CLI. Tools are off (Claude), read-only (Codex) or untrusted
//! (Kiro); each run happens in an empty temporary folder and is stopped after 180 s, or after
//! the technique's timeout for an animation request. The CLI's own PATH also names the
//! folders an npm install keeps `node` in, which an app opened from Finder does not inherit.
use std::ffi::{OsStr, OsString};
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::time::Duration;

use serde_json::{json, Value};

use crate::build::Scratch;
use crate::python::run_process_env;

pub const TIMEOUT: Duration = Duration::from_secs(180);
/// Scenes, sketches and SMIL diagrams take a longer reply than a reveal order.
pub const LONG_TIMEOUT: Duration = Duration::from_secs(360);
const HELPER_TIMEOUT: Duration = Duration::from_secs(60);
/// Where Homebrew links `node` (Apple silicon, then Intel and other installers).
const HOMEBREW_DIRS: [&str; 2] = ["/opt/homebrew/bin", "/usr/local/bin"];
/// The folders a Finder launch starts with.
const SYSTEM_DIRS: [&str; 4] = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"];
/// How many links of the chosen executable are followed for folders to add.
const MAX_LINKS: usize = 8;
pub const NO_EXECUTABLE: &str = "설정에서 에이전트 CLI 실행 파일을 선택하세요.";
pub const CLAUDE_LOGIN: &str = "Claude CLI에 로그인되어 있지 않습니다. 터미널에서 claude를 실행해 로그인한 뒤 다시 시도하세요.";
/// How Claude Code's sign-in diagnostics begin and end (lower case). Only the first non-empty
/// line of stdout and of stderr is classified, so a phrase quoted later in an error is not taken
/// for one. The CLI's output itself is never shown.
const CLAUDE_LOGIN_STARTS: [&str; 7] = [
    "not logged in", "invalid api key", "oauth token has expired", "oauth token revoked", "login expired",
    "session expired", "your session has expired",
];
const CLAUDE_LOGIN_ENDS: [&str; 3] = ["please run /login", "please run /login to sign in again", "run claude auth login to authenticate"];

/// `MAJOR.MINOR.PATCH` of an nvm folder name such as `v20.11.1`; anything else is not a version.
pub fn node_version(name: &str) -> Option<(u64, u64, u64)> {
    let mut parts = name.strip_prefix('v').unwrap_or(name).split('.');
    let mut next = || parts.next().filter(|p| !p.is_empty() && p.bytes().all(|b| b.is_ascii_digit()))?.parse::<u64>().ok();
    let version = (next()?, next()?, next()?);
    parts.next().is_none().then_some(version)
}

/// `bin` folders of every node version nvm installed under `home`, newest first. Every entry is
/// read before sorting, so neither the folder's order nor its size decides which version comes
/// first. Only the folder is read; nvm's scripts are not run.
pub fn nvm_bins(home: &Path) -> Vec<PathBuf> {
    let root = home.join(".nvm/versions/node");
    let mut versions: Vec<((u64, u64, u64), PathBuf)> = std::fs::read_dir(&root)
        .map(|entries| {
            entries.filter_map(|e| e.ok()?.file_name().into_string().ok())
                .filter_map(|name| Some((node_version(&name)?, root.join(name).join("bin"))))
                .collect()
        })
        .unwrap_or_default();
    versions.sort_by(|a, b| b.0.cmp(&a.0));
    versions.into_iter().map(|(_, bin)| bin).collect()
}

/// The newest nvm `bin` folder that holds an executable `node`; an older version stands in when
/// a newer folder has none. One folder, so the child's PATH does not list every version.
pub fn nvm_node_bin(home: &Path) -> Option<PathBuf> {
    nvm_bins(home).into_iter().find(|bin| is_runnable(&bin.join("node")))
}

fn is_runnable(path: &Path) -> bool {
    path.is_absolute()
        && std::fs::metadata(path).map_or(false, |m| m.is_file())
        // SAFETY: access(2) on a NUL-terminated copy of the path.
        && std::ffi::CString::new(path.as_os_str().as_bytes()).map_or(false, |c| unsafe { libc::access(c.as_ptr(), libc::X_OK) } == 0)
}

/// The PATH a provider CLI runs with: the folder of the executable as chosen, the folder of each
/// further link it goes through, the absolute entries of `inherited`, Homebrew, the newest nvm
/// node folder under `home` that holds `node`, then the system folders. An npm-installed CLI starts with
/// `#!/usr/bin/env node`, and an app opened from Finder inherits only the system folders, where
/// `node` is not. No shell profile is read.
pub fn child_path(executable: &Path, inherited: Option<&OsStr>, home: Option<&Path>) -> OsString {
    path_from(executable, inherited, home, &HOMEBREW_DIRS, &SYSTEM_DIRS)
}

/// `child_path` with its fixed folders given: `before_nvm` come before the nvm folder and
/// `after_nvm` after them.
pub fn path_from(executable: &Path, inherited: Option<&OsStr>, home: Option<&Path>,
                 before_nvm: &[&str], after_nvm: &[&str]) -> OsString {
    let mut dirs: Vec<PathBuf> = executable.parent().into_iter().map(Path::to_path_buf).collect();
    let mut link = executable.to_path_buf();
    for _ in 0..MAX_LINKS {
        let Ok(target) = std::fs::read_link(&link) else { break };
        link = match link.parent() { Some(parent) => parent.join(target), None => target };
        if !std::fs::symlink_metadata(&link).map_or(false, |m| m.file_type().is_symlink()) {
            break;
        }
        dirs.extend(link.parent().map(Path::to_path_buf));
    }
    dirs.extend(inherited.map(|path| std::env::split_paths(path).collect::<Vec<_>>()).unwrap_or_default());
    dirs.extend(before_nvm.iter().map(PathBuf::from));
    dirs.extend(home.filter(|home| home.is_absolute()).and_then(nvm_node_bin));
    dirs.extend(after_nvm.iter().map(PathBuf::from));
    let mut kept: Vec<PathBuf> = Vec::new();
    for dir in dirs {
        // A relative entry would depend on the scratch folder; a colon cannot be written in PATH.
        if dir.is_absolute() && !dir.as_os_str().as_bytes().contains(&b':') && !kept.contains(&dir) {
            kept.push(dir);
        }
    }
    std::env::join_paths(kept).unwrap_or_else(|_| SYSTEM_DIRS.join(":").into())
}

/// Whether `line` is one of Claude Code's sign-in diagnostics.
pub fn is_claude_login_line(line: &str) -> bool {
    let line = line.trim().to_lowercase();
    let line = line.trim_end_matches(['.', '!', ' ']);
    CLAUDE_LOGIN_STARTS.iter().any(|start| line.starts_with(start)) || CLAUDE_LOGIN_ENDS.iter().any(|end| line.ends_with(end))
}

/// Whether a failed Claude run's first stdout or stderr line says it is not signed in.
fn needs_claude_login(done: &crate::python::Finished) -> bool {
    [&done.stdout, &done.stderr].iter()
        .any(|text| text.lines().map(str::trim).find(|line| !line.is_empty()).is_some_and(is_claude_login_line))
}

pub fn suggest(provider: &str, executable: &str, model: &str, instruction: &str, text: &str, target: &str) -> Result<String, String> {
    let task = if target == "notes" {
        "Return only the revised speaker notes."
    } else {
        "Return only replacement Remarp Markdown for one slide body, without notes or enclosing code fences."
    };
    let prompt = format!("{task}\n{}", json!({"instruction": instruction, "slide": text}));
    run_cli(provider, executable, model, &prompt, TIMEOUT)
}

/// Run one provider CLI on `prompt` in an empty temporary folder and return its trimmed reply.
pub(crate) fn run_cli(provider: &str, executable: &str, model: &str, prompt: &str, timeout: Duration) -> Result<String, String> {
    let path = Path::new(executable);
    if !is_runnable(path) {
        return Err(NO_EXECUTABLE.into());
    }
    let folder = Scratch(std::env::temp_dir().join(format!("remarp-agent-{}", uuid::Uuid::new_v4().simple())));
    std::fs::create_dir_all(&folder.0).map_err(|e| e.to_string())?;
    let reply_file = folder.0.join("reply");
    let mut args: Vec<String> = match provider {
        "Claude" => vec!["--print".into(), "--tools".into(), String::new()],
        "Codex" => vec!["exec".into(), "--sandbox".into(), "read-only".into(), "--skip-git-repo-check".into()],
        "Kiro" => vec!["chat".into(), "--no-interactive".into(), "--trust-tools=".into(), "--wrap".into(), "never".into()],
        other => return Err(format!("지원하지 않는 에이전트입니다: {other}")),
    };
    if !model.is_empty() {
        args.extend(["--model".to_string(), model.to_string()]);
    }
    let stdin = match provider {
        "Codex" => {
            args.extend(["--output-last-message".to_string(), reply_file.to_string_lossy().into_owned(), "-".to_string()]);
            Some(prompt)
        }
        "Kiro" => {
            args.push(prompt.to_string());
            Some("")
        }
        _ => Some(prompt),
    };
    let home = std::env::var_os("HOME").map(PathBuf::from);
    let env = [("PATH", child_path(path, std::env::var_os("PATH").as_deref(), home.as_deref()))];
    let done = run_process_env(executable, &args, stdin, timeout, Some(&folder.0), &env)?;
    if !done.success {
        if provider == "Claude" && needs_claude_login(&done) {
            return Err(CLAUDE_LOGIN.into());
        }
        return Err(format!("{provider} CLI 실패 ({}). 로그인, 실행 경로, 모델을 확인하세요.", done.status));
    }
    let reply = if provider == "Codex" { std::fs::read_to_string(&reply_file).unwrap_or_default() } else { done.stdout };
    let reply = reply.trim();
    if reply.is_empty() {
        return Err("수정 제안이 비어 있습니다.".into());
    }
    Ok(reply.to_string())
}

/// A request for Claude Code: the app's edits stay in its working copy, so the text names the
/// imported file and carries a one-line `<!-- issue: -->` comment for `/slide-fix` to apply there.
pub fn handoff(origin: &str, file: &str, index: usize, title: &str, label: &str, instruction: &str) -> Result<serde_json::Value, String> {
    if origin.is_empty() {
        return Err(crate::library::NO_ORIGIN.into());
    }
    // The compiler reads an issue comment on one line and ends it at the first `-->`.
    let request = instruction.split_whitespace().collect::<Vec<_>>().join(" ").replace("-->", "→");
    if request.is_empty() {
        return Err("요청을 입력하세요.".into());
    }
    let path = if Path::new(origin).is_dir() { Path::new(origin).join(file) } else { Path::new(origin).to_path_buf() };
    let title = if title.trim().is_empty() { "(제목 없음)" } else { title };
    let issue = format!("<!-- issue: 애니메이션({label}): {request} -->");
    let text = format!(
        "{}에서 제목이 \"{title}\"인 슬라이드(앱 기준 {}번) 제목 바로 아래에 다음 주석을 넣고 /slide-fix로 반영해 줘.\n\n{issue}",
        path.display(),
        index + 1
    );
    Ok(json!({"issue": issue, "text": text}))
}

/// One "express this slide as an animation" request, as the app sends it.
pub struct AnimateRequest {
    pub provider: String,
    pub executable: String,
    pub model: String,
    pub technique: String,
    pub instruction: String,
    pub body: String,
    pub notes: String,
    pub index: usize,
    pub previous_title: String,
    pub next_title: String,
}

impl AnimateRequest {
    pub fn from_value(request: &Value) -> AnimateRequest {
        let text = |key: &str| request[key].as_str().unwrap_or("").to_string();
        AnimateRequest {
            provider: text("provider"),
            executable: text("executable"),
            model: text("model"),
            technique: text("technique"),
            instruction: text("instruction"),
            body: text("body"),
            notes: text("notes"),
            index: request["index"].as_u64().unwrap_or(0) as usize,
            previous_title: text("previous_title"),
            next_title: text("next_title"),
        }
    }
}

pub fn timeout_for(technique: &str) -> Duration {
    if matches!(technique, "fragments" | "canvas") { TIMEOUT } else { LONG_TIMEOUT }
}

/// Drop a code fence that wraps the whole reply, as CLIs often add one around Markdown. A reply
/// that only contains fenced samples, or opens with a fence of another language, is kept.
pub fn strip_outer_fence(reply: &str) -> &str {
    let reply = reply.trim();
    let Some((first, rest)) = reply.split_once('\n') else { return reply };
    let Some((inner, last)) = rest.rsplit_once('\n') else { return reply };
    let marker: String = first.chars().take_while(|c| *c == '`' || *c == '~').collect();
    let info = first[marker.len()..].trim();
    let wrapper = marker.len() >= 3
        && marker.chars().all(|c| c == marker.chars().next().unwrap())
        && matches!(info, "" | "markdown" | "md" | "remarp")
        && last.trim().starts_with(&marker)
        && last.trim().chars().all(|c| Some(c) == marker.chars().next());
    if wrapper { inner.trim() } else { reply }
}

pub fn animation_prompt(contract: &str, request: &AnimateRequest) -> String {
    let facts = json!({
        "technique": request.technique, "instruction": request.instruction, "slide_number": request.index + 1,
        "slide": request.body, "notes": request.notes,
        "previous_title": request.previous_title, "next_title": request.next_title,
    });
    format!(
        "Rewrite one Remarp slide so it presents its content with the technique below.\n\
         Return the slide body as Remarp Markdown, without enclosing code fences. Keep the slide's title and directives unless the technique requires a directive.\n\
         If the number of steps changes, end with a :::notes block holding the revised speaker notes, one ↓ per step.\n\
         Name any scene or diagram host element scene-s<N>, where N is slide_number.\n\
         Outside :::canvas blocks, use theme variables (var(--...)) for colours, never hex values. \
         Inside a :::canvas block, write colours as the hex values the contract shows: the canvas DSL does not read var(--...) and drops the step of a line that uses it.\n\
         <contract>\n{}\n</contract>\n{facts}",
        contract.trim()
    )
}

fn helper(app_dir: &Path, script: &str, args: &[&str], stdin: Option<&str>) -> Result<Value, String> {
    let path = app_dir.join(script).to_string_lossy().into_owned();
    let mut all = vec!["-B", path.as_str()];
    all.extend_from_slice(args);
    let line = crate::python::run(&all, stdin, HELPER_TIMEOUT)?;
    serde_json::from_str(&line).map_err(|_| format!("{script}의 응답을 읽지 못했습니다."))
}

/// Ask a provider CLI to restyle one slide with a technique. `app_dir` holds `techniques.py`
/// and `compile.py`. Returns the new body and, when the reply carries changed notes, those notes.
pub fn animate(request: &AnimateRequest, app_dir: &Path) -> Result<Value, String> {
    let contract = helper(app_dir, "techniques.py", &["contract", &request.technique], None)?;
    let contract = contract["contract"].as_str().ok_or("기법 설명을 읽지 못했습니다.")?;
    let reply = run_cli(&request.provider, &request.executable, &request.model,
                        &animation_prompt(contract, request), timeout_for(&request.technique))?;
    let split = helper(app_dir, "compile.py", &["split-notes"],
                       Some(&json!({"source": strip_outer_fence(&reply)}).to_string()))?;
    let body = split["body"].as_str().unwrap_or("").trim().to_string();
    if body.is_empty() {
        return Err("수정 제안이 비어 있습니다.".into());
    }
    let notes = split["notes"].as_str().unwrap_or("").trim();
    // A notes block that is not one final closed block, or that holds a block or slide separator
    // line (which save refuses), would leave notes markup in the body: ask again instead.
    let separator = regex::Regex::new(r"(?m)^[ \t]*:::+|^---[ \t]*$").unwrap();
    if split["stray"].as_bool() != Some(false) || separator.is_match(notes) {
        return Err("제안의 노트 블록이 마지막에 하나로 닫혀 있지 않아 적용할 수 없습니다. 다시 요청하세요.".into());
    }
    let changed = !notes.is_empty() && notes != request.notes.trim();
    Ok(json!({"body": body, "notes": if changed { Value::from(notes) } else { Value::Null }}))
}
