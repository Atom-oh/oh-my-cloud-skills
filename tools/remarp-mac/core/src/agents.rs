//! Suggestions from a provider CLI. Tools are off (Claude), read-only (Codex) or untrusted
//! (Kiro); each run happens in an empty temporary folder and is stopped after 180 s.
use std::path::Path;
use std::time::Duration;

use serde_json::json;

use crate::build::Scratch;
use crate::python::run_process;

pub const TIMEOUT: Duration = Duration::from_secs(180);

pub fn suggest(provider: &str, executable: &str, model: &str, instruction: &str, text: &str, target: &str) -> Result<String, String> {
    let path = Path::new(executable);
    let runnable = path.is_absolute()
        && std::fs::metadata(path).map_or(false, |m| m.is_file())
        // SAFETY: access(2) on a NUL-terminated copy of the path.
        && std::ffi::CString::new(executable).map_or(false, |c| unsafe { libc::access(c.as_ptr(), libc::X_OK) } == 0);
    if !runnable {
        return Err("설치한 CLI의 절대 경로를 입력하세요.".into());
    }
    let task = if target == "notes" {
        "Return only the revised speaker notes."
    } else {
        "Return only replacement Remarp Markdown for one slide body, without notes or enclosing code fences."
    };
    let prompt = format!("{task}\n{}", json!({"instruction": instruction, "slide": text}));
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
            Some(prompt.as_str())
        }
        "Kiro" => {
            args.push(prompt.clone());
            Some("")
        }
        _ => Some(prompt.as_str()),
    };
    let done = run_process(executable, &args, stdin, TIMEOUT, Some(&folder.0))?;
    if !done.success {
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
