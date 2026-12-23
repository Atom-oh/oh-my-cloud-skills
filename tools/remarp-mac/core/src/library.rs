//! Working copies. Each lives in `<root>/<id>/`: `head.json` names the current generation;
//! a generation `<gen>/` holds `data.json` (private sources, assets, sizes and the editor map)
//! and `public/` (the audience bundle). Generations are immutable; one previous generation is
//! kept, and older ones are removed only when no presentation holds a read lease on them.
use std::collections::BTreeSet;
use std::fs::{self, File, OpenOptions};
use std::os::unix::io::AsRawFd;
use std::path::{Path, PathBuf};
use std::time::UNIX_EPOCH;

use regex::Regex;
use serde_json::{json, Map, Value};
use sha2::{Digest, Sha256};

use crate::build::{self, encode, Files, Scratch, COMPILE_TIMEOUT};
use crate::htmldeck;
use crate::filemeta;
use crate::htmledit;
use crate::htmlpage;
use crate::python;

pub const STALE: &str = "작업본이 변경되었습니다. 다시 열어 확인하세요.";
pub const READ_ONLY: &str = "발표 전용 덱입니다. 원본을 가져오면 편집할 수 있습니다.";
/// A page Remarp did not build has no slide runtime that would skip a hidden slide.
pub const NOT_HIDEABLE: &str = "Remarp로 만들지 않은 HTML은 슬라이드를 숨길 수 없습니다.";
/// A page built before the slide runtime could skip a hidden slide (or without a runtime) carries
/// its own, so a mark on the slide would leave it in the presentation and the published copy.
pub const OLD_RUNTIME: &str = "이 HTML에 들어 있는 재생기는 숨긴 슬라이드를 건너뛰지 못합니다. Markdown 원본을 가져오거나 최신 Remarp로 다시 빌드한 HTML에서 숨기세요.";
/// Hiding the only slide still shown would leave nothing to present.
pub const LAST_SHOWN: &str = "모든 슬라이드를 숨길 수는 없습니다. 적어도 한 장은 보여야 합니다.";
/// The original HTML changed since it was imported or last written; the app asks before replacing it.
pub const ORIGIN_CHANGED: &str = "원본 HTML이 가져온 뒤 다른 곳에서 바뀌었습니다.";
/// The original's ACL or extended attributes could not be kept on a replacement, so it was not
/// replaced; the app offers to save the page under another name instead.
pub const ORIGIN_METADATA: &str = "원본 HTML의 파일 속성을 그대로 보존할 수 없어 원본에 쓰지 않았습니다.";
pub const NO_ORIGIN: &str = "원본 위치가 기록되지 않은 작업본입니다. 원본 파일을 다시 가져오세요.";
/// The longest working-copy name the app accepts, in characters.
pub const NAME_LIMIT: usize = 120;
/// A working copy fetched from a web address has no file to write back to or read again.
pub const REMOTE_ORIGIN: &str = "웹 주소에서 가져온 작업본은 원본 HTML에 쓸 수 없습니다. 고친 내용은 이 Mac의 작업본에 저장됩니다.";
pub const REMOTE_RELOAD: &str = "웹 주소에서 가져온 작업본은 원본에서 새로고침하지 않습니다. 새로 가져오려면 URL을 다시 열고 편집 가능한 사본을 만드세요.";
/// The largest page or file one web-address import accepts (the app's page limit, 20 MB).
pub const URL_FILE_LIMIT: usize = 20 << 20;
/// All files of one web-address import together, the page included.
pub const URL_TOTAL_LIMIT: usize = 200 << 20;
/// How many files one web-address import may fetch besides the page.
pub const URL_FILES: usize = 400;
/// A staging folder older than this is left over from an import that never finished.
const URL_STAGING_AGE: std::time::Duration = std::time::Duration::from_secs(3600);
/// How long the pre-publish check may take before the confirmation opens without a score.
pub const PUBLISH_CHECK_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(20);

pub struct Library {
    pub root: PathBuf,
    pub compile_py: PathBuf,
}

fn io(e: std::io::Error) -> String {
    e.to_string()
}

fn read_json(path: &Path) -> Result<Value, String> {
    serde_json::from_str(&fs::read_to_string(path).map_err(io)?).map_err(|e| e.to_string())
}

fn write_json(path: &Path, value: &Value) -> Result<(), String> {
    let tmp = path.with_extension("tmp");
    fs::write(&tmp, value.to_string()).map_err(io)?;
    fs::rename(&tmp, path).map_err(io)
}

/// The name a working copy shows: the one the user gave it (`name`), else the title its import
/// or its source gave it (`title`). Imports, reloads and saves rewrite `title` only.
fn shown_title(meta: &Value) -> Value {
    meta["name"].as_str().filter(|n| !n.is_empty()).map_or_else(|| meta["title"].clone(), |n| json!(n))
}

/// A working-copy name as typed: trimmed, one line, at most `NAME_LIMIT` characters.
fn clean_name(raw: &str) -> Result<String, String> {
    let name = raw.trim();
    if name.is_empty() {
        return Err("작업본 이름을 입력하세요.".into());
    }
    // Controls (Cc, which holds U+0085) and the line and paragraph separators: the same set
    // the app refuses (Rename.swift, CharacterSet.newlines plus Cc).
    if name.chars().any(|c| c.is_control() || c == '\u{2028}' || c == '\u{2029}') {
        return Err("작업본 이름에는 줄바꿈이나 제어 문자를 넣을 수 없습니다.".into());
    }
    if name.chars().count() > NAME_LIMIT {
        return Err(format!("작업본 이름은 {NAME_LIMIT}자 이내로 입력하세요."));
    }
    Ok(name.to_string())
}

fn is_generation(name: &str) -> bool {
    name.len() == 32 && name.bytes().all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase())
}

fn sha256_hex(bytes: &[u8]) -> String {
    Sha256::digest(bytes).iter().map(|b| format!("{b:02x}")).collect()
}

/// An address the app may fetch: https anywhere, http only to this Mac (as `URLInspector.allowed`).
fn allowed_url(url: &str) -> bool {
    let lower = url.to_ascii_lowercase();
    if let Some(rest) = lower.strip_prefix("https://") {
        return !rest.is_empty() && !rest.starts_with('/');
    }
    let Some(rest) = lower.strip_prefix("http://") else { return false };
    let authority = rest.split(['/', '?', '#']).next().unwrap_or("");
    let host = if authority.starts_with('[') {
        authority.split(']').next().map(|h| format!("{h}]")).unwrap_or_default()
    } else {
        authority.rsplit_once(':').map_or(authority, |(h, _)| h).to_string()
    };
    ["localhost", "127.0.0.1", "[::1]"].contains(&host.as_str())
}

/// Create `path` (which must not exist yet) readable by this user only.
fn write_private(path: &Path, data: &[u8]) -> Result<(), String> {
    use std::io::Write;
    use std::os::unix::fs::OpenOptionsExt;
    let mut file = OpenOptions::new().write(true).create_new(true).mode(0o600).open(path)
        .map_err(|e| if e.kind() == std::io::ErrorKind::AlreadyExists { "이미 받은 리소스입니다.".to_string() } else { e.to_string() })?;
    file.write_all(data).map_err(io)
}

/// Whether `path` resolves inside `folder`.
fn inside_dir(folder: &Path, path: &Path) -> bool {
    match (folder.canonicalize(), path.canonicalize()) {
        (Ok(f), Ok(p)) => p.starts_with(f),
        _ => false,
    }
}

/// The number of files in a staging folder besides the page, and their size with the page.
fn usage(dir: &Path) -> Result<(usize, u64), String> {
    let (mut count, mut total) = (0usize, 0u64);
    let mut stack = vec![dir.to_path_buf()];
    while let Some(next) = stack.pop() {
        for entry in fs::read_dir(&next).map_err(io)?.flatten() {
            let info = entry.metadata().map_err(io)?;
            if info.is_dir() {
                stack.push(entry.path());
            } else {
                total += info.len();
                if entry.path() != dir.join("index.html") {
                    count += 1;
                }
            }
        }
    }
    Ok((count, total))
}

fn digest(files: &Files) -> String {
    let mut hash = Sha256::new();
    for (name, data) in files {
        hash.update(name.as_bytes());
        hash.update([0]);
        hash.update(Sha256::digest(data));
    }
    format!("{:x}", hash.finalize())
}

/// An advisory lock held until dropped.
struct Lock(#[allow(dead_code)] File); // released when dropped

impl Lock {
    fn exclusive(path: &Path) -> Result<Lock, String> {
        let file = OpenOptions::new().create(true).append(true).open(path).map_err(io)?;
        // SAFETY: flock on a file descriptor owned by `file`.
        if unsafe { libc::flock(file.as_raw_fd(), libc::LOCK_EX) } != 0 {
            return Err("작업본을 잠그지 못했습니다.".into());
        }
        Ok(Lock(file))
    }
    fn try_exclusive(path: &Path) -> Option<Lock> {
        let file = File::open(path).ok()?;
        // SAFETY: as above, non-blocking.
        (unsafe { libc::flock(file.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } == 0).then_some(Lock(file))
    }
}

impl Library {
    pub fn new(root: PathBuf, compile_py: PathBuf) -> Library {
        Library { root, compile_py }
    }

    /// `REMARP_LIBRARY` or `~/Library/Application Support/remarp`; `compile.py` from
    /// `REMARP_COMPILE_PY` or the app bundle's `Resources/app`.
    pub fn from_env() -> Library {
        let root = std::env::var_os("REMARP_LIBRARY").map(PathBuf::from).unwrap_or_else(|| {
            PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join("Library/Application Support/remarp")
        });
        let compile_py = std::env::var_os("REMARP_COMPILE_PY").map(PathBuf::from).unwrap_or_else(|| {
            std::env::current_exe()
                .ok()
                .and_then(|exe| exe.parent().map(|macos| macos.join("../Resources/app/compile.py")))
                .unwrap_or_default()
        });
        Library::new(root, compile_py)
    }

    pub fn folder(&self, id: &str) -> Result<PathBuf, String> {
        if is_generation(id) { Ok(self.root.join(id)) } else { Err("작업본을 선택하세요.".into()) }
    }

    /// Cover and playback files use a separate server, never a working-copy directory.
    /// A process holds its lease until termination. Only an abandoned, marked session
    /// in this app's dedicated cache can be reclaimed by another process.
    pub fn clean_viewers(&self) {
        let cache = self.root.join(".publication-viewers");
        if cache.is_symlink() { return; }
        for entry in fs::read_dir(&cache).into_iter().flatten().flatten() {
            let folder = entry.path();
            let name = entry.file_name();
            let Some(id) = name.to_str().filter(|s| is_generation(s)) else { continue };
            if !entry.file_type().is_ok_and(|t| t.is_dir()) || folder.join("head.json").exists() { continue; }
            let marker = folder.join(".viewer-lease");
            if !marker.symlink_metadata().is_ok_and(|m| m.is_file()) { continue; }
            let Some(_lock) = Lock::try_exclusive(&marker) else { continue };
            if fs::read_to_string(&marker).is_ok_and(|value| value == id) {
                let _ = fs::remove_dir_all(&folder);
            }
        }
    }

    fn viewer_session(&self) -> Result<(PathBuf, Lock), String> {
        use std::os::unix::fs::DirBuilderExt;
        let cache = self.root.join(".publication-viewers");
        fs::DirBuilder::new().recursive(true).mode(0o700).create(&cache).map_err(io)?;
        if cache.is_symlink() { return Err("미리보기 폴더를 확인하세요.".into()); }
        let id = uuid::Uuid::new_v4().simple().to_string();
        let folder = cache.join(&id);
        fs::DirBuilder::new().mode(0o700).create(&folder).map_err(io)?;
        let marker = folder.join(".viewer-lease");
        let lease = Lock::exclusive(&marker)?;
        fs::write(&marker, id).map_err(io)?;
        Ok((folder, lease))
    }

    pub fn viewer_server(&self) -> Result<&'static crate::server::Server, String> {
        use std::sync::OnceLock;
        static VIEWERS: OnceLock<Result<(crate::server::Server, Lock), String>> = OnceLock::new();
        VIEWERS.get_or_init(|| {
            let (root, lease) = self.viewer_session()?;
            Ok((crate::server::Server::start(root)?, lease))
        }).as_ref().map(|(server, _)| server).map_err(Clone::clone)
    }

    fn create_folder(&self) -> Result<PathBuf, String> {
        fs::create_dir_all(&self.root).map_err(io)?;
        let folder = self.root.join(uuid::Uuid::new_v4().simple().to_string());
        fs::create_dir(&folder).map_err(io)?;
        Ok(folder)
    }

    pub(crate) fn python(&self, args: &[&str], stdin: Option<&str>) -> Result<Value, String> {
        let script = self.compile_py.to_string_lossy().into_owned();
        let mut all = vec!["-B", script.as_str()];
        all.extend_from_slice(args);
        serde_json::from_str(&python::run(&all, stdin, COMPILE_TIMEOUT)?).map_err(|_| "컴파일 도구의 응답을 읽지 못했습니다.".into())
    }

    /// The pre-publish check of an audience folder (`app/publish_check.py`): a static score and
    /// findings, with matched sensitive values masked. Only the folder path, the slide titles,
    /// notes and texts and the notes that ship in the bundle reach the script, on stdin.
    pub fn publish_check(&self, request: &Value) -> Result<Value, String> {
        let folder = request["folder"].as_str().unwrap_or("");
        if folder.is_empty() || !Path::new(folder).is_dir() {
            return Err("게시할 폴더를 찾을 수 없습니다.".into());
        }
        // No `slides` (null) means the notes are unknown, not that every note is missing.
        let slides = request["slides"].as_array().map_or(Value::Null, |rows| rows.iter().map(|s| json!({
            "title": s["title"].as_str().unwrap_or(""),
            "notes": s["notes"].as_str().unwrap_or(""),
            "text": s["text"].as_str().unwrap_or(""),
        })).collect());
        let public_notes: Vec<&str> = request["public_notes"].as_array().into_iter().flatten().filter_map(Value::as_str).collect();
        // The app's offscreen browser measurement: only its known fields, as numbers.
        let render = &request["render"];
        let count = |key: &str| render[key].as_u64().map_or(Value::Null, |n| json!(n));
        let render = if render["measured"] == true {
            let hidden: Vec<u64> = render["hidden"].as_array().into_iter().flatten().filter_map(Value::as_u64).take(8).collect();
            let broken: Vec<u64> = render["broken_slides"].as_array().into_iter().flatten().filter_map(Value::as_u64).take(1000).collect();
            json!({"measured": true, "total": count("total"), "visible": count("visible"), "errors": count("errors"),
                   "broken_images": count("broken_images"), "hidden": hidden, "broken_slides": broken,
                   "broken_outside": count("broken_outside")})
        } else {
            json!({"measured": false, "reason": render["reason"].as_str().filter(|r| ["timeout", "load"].contains(r))})
        };
        let input = json!({"folder": folder, "slides": slides, "public_notes": public_notes, "render": render});
        // A short deadline of its own: the confirmation waits for this check, and a check that
        // takes longer is reported as not run rather than holding publishing back.
        let script = self.compile_py.to_string_lossy().into_owned();
        let reply = python::run(&["-B", script.as_str(), "publish-check"], Some(&input.to_string()), PUBLISH_CHECK_TIMEOUT)?;
        serde_json::from_str(&reply).map_err(|_| "점검 결과를 읽지 못했습니다.".into())
    }

    /// The private sources of an `.md` file or a block project folder.
    fn initial_source(&self, path: &Path) -> Result<Value, String> {
        let folder = if path.is_dir() { path.to_path_buf() } else { path.parent().ok_or("폴더를 찾을 수 없습니다.")?.to_path_buf() };
        let mut sources: Vec<PathBuf> = Vec::new();
        if path.is_dir() {
            let listed = self.python(&["discover", &folder.to_string_lossy()], None)?;
            for name in listed["sources"].as_array().into_iter().flatten().filter_map(Value::as_str) {
                sources.push(folder.join(name));
            }
            for name in ["_presentation.md", "_presentation.remarp.md"] {
                if folder.join(name).exists() {
                    sources.push(folder.join(name));
                }
            }
        } else {
            sources.push(path.to_path_buf());
        }
        if sources.is_empty() {
            return Err("Remarp 원본이 없습니다.".into());
        }
        let base = folder.canonicalize().map_err(io)?;
        let mut texts = Map::new();
        for source in &sources {
            if !source.canonicalize().map_err(io)?.starts_with(&base) {
                return Err("원본 파일이 프로젝트 밖에 있습니다.".into());
            }
            let name = source.file_name().unwrap_or_default().to_string_lossy().into_owned();
            texts.insert(name, json!(fs::read_to_string(source).map_err(io)?));
        }
        let mut assets = Map::new();
        let theme = folder.join("common/pptx-theme");
        if theme.is_dir() {
            let mut stack = vec![theme];
            while let Some(dir) = stack.pop() {
                for item in fs::read_dir(&dir).map_err(io)?.flatten() {
                    let p = item.path();
                    if p.is_dir() {
                        stack.push(p);
                    } else if p.canonicalize().map_or(false, |c| c.starts_with(&base)) {
                        let rel = p.strip_prefix(&folder).unwrap_or(&p).to_string_lossy().replace('\\', "/");
                        if build::ext_allowed(&rel) || rel.ends_with("theme-manifest.json") {
                            assets.insert(rel, json!(encode(&fs::read(&p).map_err(io)?)));
                        }
                    }
                }
            }
        }
        // Files the compiler reads from the source folder (archify specs, icon maps) are staged too.
        let folder_arg = folder.to_string_lossy().into_owned();
        let mut args = vec!["references", folder_arg.as_str()];
        args.extend(texts.keys().map(String::as_str));
        let referenced = self.python(&args, None)?;
        for rel in referenced["files"].as_array().into_iter().flatten().filter_map(Value::as_str) {
            let file = folder.join(build::safe(rel)?);
            if !file.canonicalize().map_or(false, |c| c.starts_with(&base)) {
                return Err(format!("빌드에 쓰는 파일을 찾을 수 없습니다: {rel}"));
            }
            assets.insert(rel.to_string(), json!(encode(&fs::read(&file).map_err(io)?)));
        }
        let entry = if path.is_dir() { String::new() } else { path.file_name().unwrap_or_default().to_string_lossy().into_owned() };
        Ok(json!({"entry": entry, "sources": texts, "assets": assets, "sizes": {}}))
    }

    pub fn import_path(&self, path: &Path) -> Result<Value, String> {
        self.import_into(path, None)
    }

    /// Rebuild a working copy from the file or folder it was imported from, as a new generation
    /// of the same working copy. Edits saved in the app since the import are replaced.
    pub fn reload(&self, id: &str) -> Result<Value, String> {
        let folder = self.folder(id)?;
        if !folder.join("head.json").is_file() {
            return Err("작업본을 찾을 수 없습니다.".into());
        }
        let _lock = Lock::exclusive(&folder.join("lock"))?;
        let meta = read_json(&folder.join("head.json"))?;
        if meta["origin_url"].is_string() {
            return Err(REMOTE_RELOAD.into());
        }
        let origin = meta["origin"].as_str().filter(|o| !o.is_empty()).ok_or(NO_ORIGIN)?.to_string();
        self.import_into(Path::new(&origin), Some((folder, meta)))
    }

    /// Import `path` into a new working copy, or into `existing` (its folder and current
    /// metadata) as a new generation. A failed new import leaves no folder behind.
    fn import_into(&self, path: &Path, existing: Option<(PathBuf, Value)>) -> Result<Value, String> {
        let path = path.canonicalize().map_err(|_| format!("파일을 찾을 수 없습니다: {}", path.display()))?;
        if path.is_dir() && path.join("index.html").is_file() {
            let index = path.join("index.html");
            if !index.is_symlink() && fs::read_to_string(&index).map_or(false, |s| htmldeck::is_v1(&s)) {
                return self.import_html(&index, existing);
            }
        }
        let html = path.extension().map_or(false, |e| e.eq_ignore_ascii_case("html") || e.eq_ignore_ascii_case("htm"));
        if path.is_file() && html {
            return self.import_html(&path, existing);
        }
        let mut private = self.initial_source(&path)?;
        let imported = if path.is_dir() { path.clone() } else { path.parent().unwrap().to_path_buf() };
        let (folder, meta, fresh) = self.target(&path, existing)?;
        let result = self.compile_generation(&folder, meta, &mut private, Some(&imported));
        if result.is_err() && fresh {
            let _ = fs::remove_dir_all(&folder);
        }
        result
    }

    /// The folder and metadata a (re)import writes: a new working copy, or the existing one with
    /// its title and origin refreshed and its edited mark cleared.
    fn target(&self, origin: &Path, existing: Option<(PathBuf, Value)>) -> Result<(PathBuf, Value, bool), String> {
        let title = origin.file_name().unwrap_or_default().to_string_lossy().into_owned();
        let (folder, mut meta, fresh) = match existing {
            Some((folder, meta)) => (folder, meta, false),
            None => (self.create_folder()?, json!({"version": 0}), true),
        };
        meta["title"] = json!(title);
        meta["origin"] = json!(origin.to_string_lossy());
        meta["edited"] = json!(false);
        // Each import path records its own kind (and a page its base hash): a reload that falls
        // back from a page to its source must not keep the page's.
        if let Some(fields) = meta.as_object_mut() {
            fields.remove("kind");
            fields.remove("base");
            fields.remove("reason");
        }
        Ok((folder, meta, fresh))
    }

    /// Converted documents have no editable source on disk. Start a separate working copy
    /// with a private source and embedded assets so closing the original is always safe.
    /// `format` picks the copy: "html" renders the PPTX or PDF straight into a v1 page
    /// ([`Library::rebuild_document`]); absent or "markdown" makes the Markdown draft used by
    /// the explicit draft conversion and by copies made before HTML imports.
    pub fn rebuild(&self, request: &Value) -> Result<Value, String> {
        match request.get("format").map(|f| f.as_str()) {
            None | Some(Some("markdown")) => {}
            Some(Some("html")) => return self.rebuild_document(request),
            _ => return Err("지원하지 않는 변환 형식입니다.".into()),
        }
        let mut private = self.python(&["rebuild"], Some(&request.to_string()))?;
        let folder = self.create_folder()?;
        let meta = json!({"version": 0, "title": request["title"], "origin": "", "edited": false});
        let result = self.compile_generation(&folder, meta, &mut private, None);
        if result.is_err() {
            let _ = fs::remove_dir_all(&folder);
        }
        result
    }

    /// A PPTX or PDF as a working copy that is itself a v1 page (kind "document-html"): the
    /// renderer's page and images are checked, staged inside the new folder and committed like
    /// an imported v1 deck, so later saves take the v1 path. The original document is only read,
    /// and a failure at any step leaves no folder behind.
    fn rebuild_document(&self, request: &Value) -> Result<Value, String> {
        let parsed = self.python(&["document"], Some(&request.to_string()))?;
        let assets = parsed["assets"].as_object().ok_or("문서 이미지 목록을 확인하세요.")?;
        let asset_name = Regex::new(r"^images/[A-Za-z0-9][A-Za-z0-9._-]{0,127}\.(?:png|jpe?g|gif|svg)$").unwrap();
        let mut total = parsed["html"].as_str().ok_or("HTML 원본이 없습니다.")?.len();
        if total > DOCUMENT_LIMIT {
            return Err("변환한 HTML이 너무 큽니다.".into());
        }
        total = 0;
        for (name, data) in assets {
            if !asset_name.is_match(name) || build::safe(name).is_err() || !data.is_string() {
                return Err(format!("허용되지 않는 문서 리소스: {name}"));
            }
            total += data.as_str().unwrap_or("").len() / 4 * 3;
        }
        if assets.len() > DOCUMENT_ASSETS || total > DOCUMENT_LIMIT {
            return Err("문서 이미지가 너무 큽니다.".into());
        }
        let folder = self.create_folder()?;
        let result = (|| -> Result<Value, String> {
            let staging = Scratch(folder.join(format!(".import-{}", uuid::Uuid::new_v4().simple())));
            fs::create_dir(&staging.0).map_err(io)?;
            build::unpack(assets, &staging.0)?;
            let meta = json!({"version": 0, "title": request["title"], "origin": "", "edited": false, "kind": DOCUMENT_HTML});
            let mut deck = self.commit_v1(&folder, meta, &staging.0, parsed.clone(), json!({}))?;
            if let Some(notice) = parsed["notice"].as_str().filter(|n| !n.trim().is_empty()) {
                deck["notice"] = json!(notice);
            }
            Ok(deck)
        })();
        if result.is_err() {
            let _ = fs::remove_dir_all(&folder);
        }
        result
    }

    fn commit_v1(&self, folder: &Path, mut meta: Value, source: &Path, mut parsed: Value, sizes: Value) -> Result<Value, String> {
        if let Some(title) = parsed["title"].as_str().filter(|t| !t.is_empty()) {
            meta["title"] = json!(title);
        }
        let html = parsed["html"].as_str().ok_or("HTML 원본이 없습니다.")?;
        let mut styles = build::size_styles(sizes.as_object().ok_or("글자 크기를 확인하세요.")?)?;
        for (index, slide) in parsed["slides"].as_array().ok_or("슬라이드를 확인하세요.")?.iter().enumerate() {
            let id = slide["id"].as_str().ok_or("슬라이드 ID가 없습니다.")?;
            if !id.chars().all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_') {
                return Err("슬라이드 ID를 확인하세요.".into());
            }
            styles = styles.replace(&format!(r#"[data-remarp-id="s{index}"]"#), &format!(r#"[data-rp-id="{id}"]"#));
        }
        let page = build::with_policy(html);
        let end = Regex::new(r"(?i)</head\s*>").unwrap().find(&page).ok_or("HTML head 태그를 닫아 주세요.")?.start();
        let page = format!("{}<style>{styles}</style>{}", &page[..end], &page[end..]);
        let files = build::resource_files(source, source, &page, false)?;
        for required in ["_fw/4.0/theme.css", "_fw/4.0/remarp.js"] {
            if !files.contains_key(required) {
                return Err(format!("프레임워크 파일을 확인하세요: {required}"));
            }
        }
        let mut private = json!({"html": html, "sizes": sizes});
        if let Some(texts) = document_texts(&mut parsed) {
            private["document_text"] = texts;
        }
        self.commit_generation(folder, meta, &files, Some(private), parsed["slides"].clone())
    }

    /// A built Remarp page edited in place: the audience bundle is the page with the offline
    /// policy, and each slide row carries its text nodes.
    fn commit_page(&self, folder: &Path, mut meta: Value, source: &Path, page: &str) -> Result<Value, String> {
        let analyzed = htmledit::analyze(page)?;
        let files = htmldeck::page_package(source, page)?;
        let mut rows = htmldeck::html_slides(page)?;
        for (row, texts) in rows.as_array_mut().ok_or("슬라이드를 확인하세요.")?.iter_mut().zip(htmledit::texts(&analyzed)) {
            row["texts"] = texts;
        }
        meta["kind"] = json!("page");
        self.commit_generation(folder, meta, &files, Some(json!({"page": page, "sizes": {}})), rows)
    }

    /// Write the edited page back to the HTML file it came from. The file must still be the one
    /// imported (or last written), unless `force` says the user chose to replace a changed file.
    /// The current file is copied into the working copy's `backups/` first, and the new page
    /// replaces it atomically (a temporary file in the same folder, then a rename).
    pub fn write_origin(&self, request: &Value) -> Result<Value, String> {
        let folder = self.folder(request["id"].as_str().unwrap_or(""))?;
        if !folder.join("head.json").is_file() {
            return Err("작업본을 찾을 수 없습니다.".into());
        }
        let _lock = Lock::exclusive(&folder.join("lock"))?;
        let mut meta = read_json(&folder.join("head.json"))?;
        let generation = meta["gen"].as_str().unwrap_or("").to_string();
        if request["generation"].as_str() != Some(generation.as_str()) {
            return Err(STALE.into());
        }
        if meta["origin_url"].is_string() {
            return Err(REMOTE_ORIGIN.into());
        }
        let data = read_json(&folder.join(&generation).join("data.json"))?;
        let page = data["private"]["page"].as_str().ok_or("원본 HTML에 쓸 수 있는 덱이 아닙니다.")?.to_string();
        let origin = PathBuf::from(meta["origin"].as_str().filter(|o| !o.is_empty()).ok_or(NO_ORIGIN)?);
        let base = meta["base"].as_str().ok_or("이 작업본에는 원본 HTML의 기준 내용이 기록되지 않았습니다. 원본에서 새로고침한 다음 다시 시도하세요.")?.to_string();
        let current = fs::read(&origin).map_err(|_| format!("원본 HTML을 찾을 수 없습니다: {}", origin.display()))?;
        // A file that already holds the page (written here, or changed elsewhere to the same
        // text) needs nothing; any other change since the base asks first.
        if current != page.as_bytes() && sha256_hex(&current) != base && request["force"].as_bool() != Some(true) {
            return Err(ORIGIN_CHANGED.into());
        }
        if current == page.as_bytes() {
            meta["base"] = json!(sha256_hex(&current));
            meta["edited"] = json!(false);
            write_json(&folder.join("head.json"), &meta)?;
            return Ok(json!({"written": false, "backup": null, "deck": self.view(&folder)?}));
        }
        let name = origin.file_name().ok_or("원본 파일 이름을 확인하세요.")?.to_string_lossy().into_owned();
        let backups = folder.join("backups");
        fs::create_dir_all(&backups).map_err(io)?;
        let mut stamp = std::time::SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_millis());
        // Two writes in the same millisecond keep two backups.
        while backups.join(format!("{stamp}-{name}")).exists() {
            stamp += 1;
        }
        let backup = backups.join(format!("{stamp}-{name}"));
        fs::write(&backup, &current).map_err(io)?;
        let replaced = replace_file(&origin, page.as_bytes(), &current, filemeta::copy)
            .map_err(|e| {
                if e == ORIGIN_CHANGED || e.starts_with(ORIGIN_METADATA) {
                    // Changed elsewhere just now (the backup no longer holds what the file had), or
                    // refused before the original was touched: this backup is not needed.
                    let _ = fs::remove_file(&backup);
                    return e;
                }
                prune_backups(&backups, &name);
                format!("{e}\n이전 파일의 백업: {}", backup.display())
            })?;
        meta["base"] = json!(sha256_hex(page.as_bytes()));
        meta["edited"] = json!(false);
        write_json(&folder.join("head.json"), &meta)?;
        prune_backups(&backups, &name);
        Ok(json!({"written": true, "backup": backup.to_string_lossy(), "system_attributes": replaced.system_attributes,
                  "warning": replaced.unverified, "deck": self.view(&folder)?}))
    }

    /// Save the working copy's page as a new file (`path`), leaving the original HTML alone: the
    /// way out when the original cannot be replaced with its metadata kept.
    pub fn write_copy(&self, request: &Value) -> Result<Value, String> {
        let folder = self.folder(request["id"].as_str().unwrap_or(""))?;
        let _lock = Lock::exclusive(&folder.join("lock"))?;
        let meta = read_json(&folder.join("head.json"))?;
        let generation = meta["gen"].as_str().unwrap_or("").to_string();
        if request["generation"].as_str() != Some(generation.as_str()) {
            return Err(STALE.into());
        }
        let data = read_json(&folder.join(&generation).join("data.json"))?;
        let page = data["private"]["page"].as_str().ok_or("원본 HTML에 쓸 수 있는 덱이 아닙니다.")?;
        let target = PathBuf::from(request["path"].as_str().filter(|p| p.starts_with('/')).ok_or("저장할 위치를 확인하세요.")?);
        if meta["origin"].as_str().map_or(false, |o| Path::new(o) == target || fs::canonicalize(&target).ok().as_deref() == Some(Path::new(o))) {
            return Err("다른 이름으로 저장할 때는 원본 HTML과 다른 파일을 고르세요.".into());
        }
        let dir = target.parent().ok_or("폴더를 찾을 수 없습니다.")?;
        let name = target.file_name().ok_or("파일 이름을 확인하세요.")?.to_string_lossy().into_owned();
        let temp = dir.join(format!(".{name}.remarp-{}.tmp", uuid::Uuid::new_v4().simple()));
        let written = (|| -> Result<(), String> {
            let mut file = OpenOptions::new().write(true).create_new(true).open(&temp).map_err(io)?;
            std::io::Write::write_all(&mut file, page.as_bytes()).map_err(io)?;
            file.sync_all().map_err(io)?;
            fs::rename(&temp, &target).map_err(io)
        })();
        if let Err(e) = written {
            let _ = fs::remove_file(&temp);
            return Err(format!("저장하지 못했습니다. {e}"));
        }
        Ok(json!({"path": target.to_string_lossy()}))
    }

    /// A built deck: edit the page itself when it can be read safely; else edit through its
    /// source when found next to it, else present it as built.
    fn import_html(&self, path: &Path, existing: Option<(PathBuf, Value)>) -> Result<Value, String> {
        let text = fs::read_to_string(path).map_err(io)?;
        if htmldeck::is_v1(&text) {
            let parsed = self.python(&["v1"], Some(&json!({"html": text}).to_string()))?;
            let (folder, meta, fresh) = self.target(path, existing)?;
            let result = self.commit_v1(&folder, meta, path.parent().unwrap(), parsed, json!({}));
            if fresh && result.is_err() {
                let _ = fs::remove_dir_all(&folder);
            }
            return result;
        }
        let strict_paths = existing.as_ref().is_some_and(|(_, meta)| meta["kind"] == "remarp-html");
        if let Some((files, slides)) = htmldeck::block_package(path, &text, strict_paths)? {
            let (folder, mut meta, fresh) = self.target(path, existing)?;
            meta["kind"] = json!("remarp-html");
            let result = self.commit_generation(&folder, meta, &files, None, slides);
            if fresh && result.is_err() {
                let _ = fs::remove_dir_all(&folder);
            }
            return result;
        }
        if !htmldeck::is_remarp_html(&text) {
            return self.stage_probe(path, &text, existing);
        }
        // The HTML itself is the original: its text is edited in place, whether or not the
        // Markdown it was once built from is still around (or still matches it).
        let reason = match htmledit::analyze(&text) {
            Ok(_) => {
                let (folder, mut meta, fresh) = self.target(path, existing.clone())?;
                meta["base"] = json!(sha256_hex(text.as_bytes()));
                let source = path.parent().ok_or("폴더를 찾을 수 없습니다.")?;
                match self.commit_page(&folder, meta, source, &text) {
                    Ok(mut deck) => {
                        // Its Markdown, if still beside it, does not follow edits made here.
                        let name = htmldeck::source_name(&text).unwrap_or_default();
                        if !name.is_empty() && htmldeck::find_source(path, &name).is_some() {
                            deck["notice"] = json!(format!("HTML을 원본으로 열었습니다. 옆의 {name}은(는) 여기서 고친 내용을 따라가지 않으므로, {name}으로 다시 빌드하면 HTML에 쓴 수정이 덮어써집니다. Markdown을 편집하려면 {name}을(를) 가져오세요."));
                        }
                        return Ok(deck);
                    }
                    Err(e) => {
                        if fresh {
                            let _ = fs::remove_dir_all(&folder);
                        }
                        e
                    }
                }
            }
            Err(e) => e,
        };
        let name = htmldeck::source_name(&text).unwrap_or_default();
        let notice = match htmldeck::find_source(path, &name).filter(|_| !name.is_empty()) {
            Some(found) => match self.import_into(&found, existing.clone()) {
                Ok(mut deck) => {
                    deck["notice"] = json!(format!("HTML을 그대로 편집할 수 없어 원본 {name}을(를) 열었습니다. 이유: {reason}"));
                    return Ok(deck);
                }
                // A reload keeps the current generation rather than committing a built-only copy.
                Err(e) if existing.is_some() => return Err(format!("원본 {name}을(를) 빌드하지 못했습니다. {e}")),
                Err(e) => format!("HTML을 그대로 편집할 수 없고({reason}) 원본 {name}을(를) 빌드하지 못해 발표 전용으로 열었습니다. {e}"),
            },
            None => format!("HTML을 그대로 편집할 수 없어 발표 전용으로 열었습니다. 이유: {reason} HTML 옆에서 원본({})도 찾지 못했습니다. 원본 HTML은 바뀌지 않았습니다.",
                            if name.is_empty() { "이름 없음" } else { &name }),
        };
        let (files, slides) = htmldeck::static_package(path, &text)?;
        let (folder, mut meta, fresh) = self.target(path, existing)?;
        meta["kind"] = json!("remarp-html");
        meta["reason"] = json!(notice);
        match self.commit_generation(&folder, meta, &files, None, slides) {
            Ok(mut deck) => {
                deck["notice"] = json!(notice);
                Ok(deck)
            }
            Err(e) => {
                if fresh {
                    let _ = fs::remove_dir_all(&folder);
                }
                Err(e)
            }
        }
    }

    /// Stage a page Remarp did not build as a generation that is not yet current. The app finds
    /// its slides in that copy, then commits it (`commit_probe`) or discards it (`discard_probe`).
    fn stage_probe(&self, path: &Path, text: &str, existing: Option<(PathBuf, Value)>) -> Result<Value, String> {
        let files = htmldeck::foreign_package(path, text)?;
        let (folder, meta, fresh) = self.target(path, existing)?;
        self.stage(&folder, meta, fresh, &files, text)
    }

    /// Write `files` as a pending generation of `folder` with `meta` and the original page.
    fn stage(&self, folder: &Path, mut meta: Value, fresh: bool, files: &Files, text: &str) -> Result<Value, String> {
        let folder = folder.to_path_buf();
        let generation = uuid::Uuid::new_v4().simple().to_string();
        let written = (|| -> Result<(), String> {
            let stage = folder.join(&generation);
            for (name, data) in files {
                let file = stage.join("public").join(build::safe(name)?);
                fs::create_dir_all(file.parent().unwrap()).map_err(io)?;
                fs::write(&file, data).map_err(io)?;
            }
            meta["hash"] = json!(digest(files));
            meta["base"] = json!(sha256_hex(text.as_bytes()));
            // The original page, read only: the text the app may edit in place after the probe.
            fs::write(stage.join("source.html"), text).map_err(io)?;
            write_json(&stage.join("pending.json"), &meta)
        })();
        if let Err(e) = written {
            let _ = fs::remove_dir_all(if fresh { folder.clone() } else { folder.join(&generation) });
            return Err(e);
        }
        let entry = folder.join(&generation).join("public").join("index.html");
        Ok(json!({"probe": {"id": folder.file_name().unwrap_or_default().to_string_lossy(),
                            "generation": generation, "entry": entry.to_string_lossy()}}))
    }

    /// Make a probed generation current with the slides the app found. When the app also sent
    /// the text nodes WebKit showed (`texts`), the page's static text that lines up with them is
    /// edited in place (kind "html"); without any, the deck is presenting-only (kind "foreign").
    pub fn commit_probe(&self, id: &str, generation: &str, slides: &Value, texts: &Value) -> Result<Value, String> {
        let folder = self.probe_folder(id, generation)?;
        let _lock = Lock::exclusive(&folder.join("lock"))?;
        let stage = folder.join(generation);
        let mut meta = read_json(&stage.join("pending.json"))?;
        let head = read_json(&folder.join("head.json")).ok();
        let previous = head.as_ref().and_then(|m| m["gen"].as_str().map(String::from));
        // A name given while the page was probed (the staged metadata predates it) stays.
        if let (Some(name), Some(fields)) = (head.as_ref().and_then(|m| m["name"].as_str()), meta.as_object_mut()) {
            fields.insert("name".into(), json!(name));
        }
        let mut rows: Vec<Value> = slides.as_array().cloned().unwrap_or_default().into_iter().map(|s| json!({
            "title": s["title"].as_str().unwrap_or(""), "body": "", "notes": s["notes"].as_str().unwrap_or(""),
            "file": "", "span": null, "eol": "\n"})).collect();
        if rows.is_empty() {
            return Err("발표할 슬라이드가 없습니다.".into());
        }
        let count = rows.len();
        let source = fs::read_to_string(stage.join("source.html")).ok();
        meta["author"] = json!(source.as_deref().and_then(build::html_author));
        let mut notice = format!("Remarp로 만든 HTML이 아니라 발표 전용으로 열었습니다. 슬라이드 {count}장을 찾았습니다.");
        let mut private = Value::Null;
        if let (Some(page), true) = (source, texts.is_array()) {
            match htmlpage::nodes(&page) {
                Ok(list) => {
                    let layout = htmlpage::align(&list, &htmlpage::shown_from(texts), count);
                    let editable = layout.editable();
                    if editable > 0 {
                        for (row, t) in rows.iter_mut().zip(htmlpage::texts(&layout, &list)) {
                            row["texts"] = t;
                        }
                        private = json!({"page": page, "sizes": {}, "layout": layout.to_json()});
                        let fixed = layout.slides.iter().flatten().count() - editable;
                        notice = format!("HTML을 원본 그대로 열었습니다. 슬라이드 {count}장에서 텍스트 {editable}개를 편집 패널(⌥⌘I)에서 고칠 수 있습니다.");
                        if fixed > 0 {
                            notice.push_str(&format!(" 스크립트가 만들거나 바꾸는 텍스트 등 {fixed}개는 이유와 함께 읽기 전용으로 표시합니다."));
                        }
                        if layout.outside > 0 {
                            notice.push_str(&format!(" 슬라이드 밖의 텍스트 {}개(메뉴, 머리글 등)는 목록에 없습니다.", layout.outside));
                        }
                    } else {
                        notice.push_str(" 앱이 파일에서 안전하게 고칠 수 있는 텍스트가 없습니다(모두 스크립트가 만들거나 바꿉니다).");
                        if meta["origin_url"].is_string() {
                            notice.push_str(" 스크립트가 화면을 그리는 덱이라 원본 디자인으로 발표할 수 있지만 글자는 읽기 전용입니다.");
                        }
                    }
                }
                Err(reason) => notice.push_str(&format!(" 이 HTML은 편집할 수 없습니다. 이유: {reason}")),
            }
        }
        write_json(&stage.join("data.json"), &json!({"private": private, "slides": rows}))?;
        fs::remove_file(stage.join("pending.json")).map_err(io)?;
        let _ = fs::remove_file(stage.join("source.html"));
        meta["gen"] = json!(generation);
        if private.is_null() {
            meta["kind"] = json!("foreign");
            if let Some(m) = meta.as_object_mut() {
                m.remove("base");
            }
        } else {
            meta["kind"] = json!("html");
            meta["edited"] = json!(false);
        }
        write_json(&folder.join("head.json"), &meta)?;
        self.prune(&folder, generation, previous.as_deref())?;
        let mut deck = self.view(&folder)?;
        deck["notice"] = json!(notice);
        Ok(deck)
    }

    /// A page Remarp did not build, edited in place: the slide rows keep their titles and notes
    /// and take the edited text; the bundle is the page with the offline policy.
    fn commit_html(&self, folder: &Path, meta: Value, resources: &Path, page: &str, layout_json: &Value, previous: &Value,
                   index: usize, edits: &[Value]) -> Result<Value, String> {
        let layout = htmlpage::Layout::from_json(layout_json)?;
        let list = htmlpage::nodes(page)?;
        // A copy fetched from a web address keeps the references it could not bring along.
        let files = if meta["origin_url"].is_string() {
            htmldeck::fetched_page_package(resources, page)?
        } else {
            htmldeck::foreign_page_package(resources, page)?
        };
        let mut rows = previous.as_array().cloned().ok_or("슬라이드를 확인하세요.")?;
        let fresh = htmlpage::texts(&layout, &list);
        for (k, (row, t)) in rows.iter_mut().zip(fresh).enumerate() {
            // A title that was the edited text follows it. The adapter tidies titles (runs of
            // white space, line breaks), so both sides are compared with white space collapsed.
            if k == index {
                let flat = |v: &Value| v.as_str().map(|t| t.split_whitespace().collect::<Vec<_>>().join(" "));
                for edit in edits {
                    if flat(&row["title"]).is_some() && flat(&row["title"]) == flat(&edit["was"]) && edit["text"].is_string() {
                        row["title"] = json!(flat(&edit["text"]).unwrap_or_default());
                    }
                }
            }
            row["texts"] = t;
        }
        self.commit_generation(folder, meta, &files, Some(json!({"page": page, "sizes": {}, "layout": layout_json})), Value::Array(rows))
    }

    /// Start importing a page fetched from `url` (`page`, base64 of the bytes the app received):
    /// a private staging folder (0700) holds the page as `index.html` and, as the app fetches
    /// them, the same-origin files it refers to under the same relative paths. The reply names
    /// the folder (`staging`) and the first files to fetch (see [`Library::url_plan`]).
    pub fn url_begin(&self, request: &Value) -> Result<Value, String> {
        let url = request["url"].as_str().unwrap_or("");
        if !allowed_url(url) {
            return Err("https 주소만 가져올 수 있습니다. http는 이 Mac 안의 주소(localhost)만 됩니다.".into());
        }
        let page = build::decode(request["page"].as_str().ok_or("페이지 내용이 없습니다.")?)?;
        if page.len() > URL_FILE_LIMIT {
            return Err("페이지가 너무 큽니다 (최대 20 MB).".into());
        }
        let text = std::str::from_utf8(&page).map_err(|_| "UTF-8로 된 HTML만 가져올 수 있습니다.".to_string())?;
        if htmldeck::is_v1(text) || htmldeck::is_remarp_html(text) {
            return Err("Remarp로 만든 HTML은 웹 주소에서 작업본으로 가져오지 않습니다. HTML 파일을 내려받아 가져오세요.".into());
        }
        let cache = self.url_cache()?;
        let id = uuid::Uuid::new_v4().simple().to_string();
        let dir = cache.join(&id);
        {
            use std::os::unix::fs::DirBuilderExt;
            fs::DirBuilder::new().mode(0o700).create(&dir).map_err(io)?;
        }
        let written = write_private(&dir.join("index.html"), &page).and_then(|_| self.url_plan_in(&dir, &[]));
        match written {
            Ok(mut plan) => {
                plan["staging"] = json!(id);
                Ok(plan)
            }
            Err(e) => {
                let _ = fs::remove_dir_all(&dir);
                Err(e)
            }
        }
    }

    /// Store one fetched file (`data`, base64) at its relative `path` in a staging folder. Only a
    /// plain relative path of a type the bundle carries is accepted, each file at most
    /// `URL_FILE_LIMIT`, at most `URL_FILES` files and `URL_TOTAL_LIMIT` bytes in all. The reply is
    /// false when another file already has that name, which happens on a volume that ignores case
    /// for names that differ only in case; the first file stays.
    pub fn url_put(&self, request: &Value) -> Result<Value, String> {
        let dir = self.url_staging(request["staging"].as_str().unwrap_or(""))?;
        let path = request["path"].as_str().unwrap_or("");
        let rel = build::safe(path).map_err(|_| format!("허용되지 않는 리소스 경로: {path}"))?;
        if !build::ext_allowed(rel) || rel == "index.html" {
            return Err(format!("허용되지 않는 리소스 경로: {path}"));
        }
        let data = build::decode(request["data"].as_str().unwrap_or(""))?;
        if data.len() > URL_FILE_LIMIT {
            return Err(format!("리소스가 너무 큽니다 (파일마다 최대 20 MB): {rel}"));
        }
        let target = dir.join(rel);
        if target.is_file() && inside_dir(&dir, &target) {
            return Ok(json!(fs::read(&target).map_err(io)? == data));
        }
        let (count, total) = usage(&dir)?;
        if count >= URL_FILES {
            return Err(format!("가져올 리소스가 너무 많습니다 (최대 {URL_FILES}개)."));
        }
        if total + data.len() as u64 > URL_TOTAL_LIMIT as u64 {
            return Err("가져올 리소스가 너무 큽니다 (페이지와 리소스를 합쳐 최대 200 MB).".into());
        }
        if let Some(parent) = target.parent() {
            use std::os::unix::fs::DirBuilderExt;
            // Checked on the nearest folder that exists, so a refused path leaves none behind.
            if !parent.ancestors().find(|p| p.exists()).is_some_and(|p| inside_dir(&dir, p)) {
                return Err(format!("허용되지 않는 리소스 경로: {path}"));
            }
            fs::DirBuilder::new().recursive(true).mode(0o700).create(parent).map_err(io)?;
        }
        write_private(&target, &data)?;
        // `url_cache` removes folders by age, and a file in a subfolder does not change this one's.
        fs::File::open(&dir).and_then(|d| d.set_modified(std::time::SystemTime::now())).map_err(io)?;
        Ok(json!(true))
    }

    /// The files the staged page and the files fetched so far still refer to, minus the ones
    /// the app could not fetch (`failed`); an empty `fetch` means the import can finish.
    pub fn url_plan(&self, request: &Value) -> Result<Value, String> {
        let dir = self.url_staging(request["staging"].as_str().unwrap_or(""))?;
        let failed: Vec<String> = request["failed"].as_array().into_iter().flatten().filter_map(Value::as_str).map(String::from).collect();
        self.url_plan_in(&dir, &failed)
    }

    fn url_plan_in(&self, dir: &Path, failed: &[String]) -> Result<Value, String> {
        let text = fs::read_to_string(dir.join("index.html")).map_err(io)?;
        let skipped = htmldeck::fetched_report(dir, &text)?;
        let fetch: Vec<&String> = skipped.missing.iter().filter(|m| !failed.contains(m)).collect();
        Ok(json!({"fetch": fetch, "remote": skipped.remote.len(), "outside": skipped.outside.len(),
                  "limits": {"file": URL_FILE_LIMIT, "total": URL_TOTAL_LIMIT, "files": URL_FILES}}))
    }

    /// Stage the fetched page as a new working copy, as [`Library::import_html`] stages a local
    /// page Remarp did not build (the app then probes and commits it, kind "html" or "foreign").
    /// Its metadata records where it came from: `origin_url`, `fetched_at`, the response's `etag`
    /// and `last_modified`, and the page's `page_sha256`; `origin` stays empty, so the copy is
    /// never written back or read again from a file. The staging folder is removed either way.
    /// `warnings` says what the copy does not carry: references to other sites, paths outside the
    /// page's folder, and files the app could not fetch (`failed`: path and reason).
    pub fn import_url(&self, request: &Value) -> Result<Value, String> {
        let dir = self.url_staging(request["staging"].as_str().unwrap_or(""))?;
        let _staging = Scratch(dir.clone());
        let url = request["url"].as_str().unwrap_or("");
        if !allowed_url(url) {
            return Err("https 주소만 가져올 수 있습니다. http는 이 Mac 안의 주소(localhost)만 됩니다.".into());
        }
        let raw = fs::read(dir.join("index.html")).map_err(io)?;
        let text = String::from_utf8(raw.clone()).map_err(|_| "UTF-8로 된 HTML만 가져올 수 있습니다.".to_string())?;
        let skipped = htmldeck::fetched_report(&dir, &text)?;
        let files = htmldeck::fetched_page_package(&dir, &text)?;
        let text_field = |key: &str| request[key].as_str().filter(|v| !v.trim().is_empty()).map(|v| json!(v.trim())).unwrap_or(Value::Null);
        let title = request["title"].as_str().map(str::trim).filter(|t| !t.is_empty()).unwrap_or(url);
        let meta = json!({"version": 0, "title": title, "origin": "", "edited": false, "origin_url": url,
                          "fetched_at": text_field("fetched_at"), "etag": text_field("etag"),
                          "last_modified": text_field("last_modified"), "page_sha256": sha256_hex(&raw)});
        let folder = self.create_folder()?;
        let mut staged = self.stage(&folder, meta, true, &files, &text)?;
        let mut failed: Vec<String> = request["failed"].as_array().into_iter().flatten().filter_map(|f| {
            let path = f["path"].as_str()?;
            Some(format!("{path} ({})", f["reason"].as_str().unwrap_or("받지 못함")))
        }).collect();
        let reported: Vec<&str> = request["failed"].as_array().into_iter().flatten().filter_map(|f| f["path"].as_str()).collect();
        failed.extend(skipped.missing.iter().filter(|m| !reported.contains(&m.as_str())).map(|m| format!("{m} (받지 않음)")));
        let mut warnings = Vec::new();
        if !skipped.remote.is_empty() {
            warnings.push(format!("원격 리소스 {}개는 가져오지 않았습니다. 다른 사이트의 CSS, 스크립트, 이미지, 글꼴은 이 작업본에서 보이지 않을 수 있습니다.", skipped.remote.len()));
        }
        if !skipped.outside.is_empty() {
            warnings.push(format!("페이지 폴더 밖의 경로(/ 또는 ../로 시작)를 가리키는 리소스 {}개는 가져오지 않았습니다.", skipped.outside.len()));
        }
        if !skipped.unsupported.is_empty() {
            warnings.push(format!("지원하지 않는 형식이나 이름의 리소스 {}개는 가져오지 않았습니다.", skipped.unsupported.len()));
        }
        if !failed.is_empty() {
            let mut line = format!("가져오지 못한 리소스 {}개: {}", failed.len(), failed.iter().take(5).cloned().collect::<Vec<_>>().join(", "));
            if failed.len() > 5 {
                line.push_str(&format!(" 외 {}개", failed.len() - 5));
            }
            warnings.push(line);
        }
        staged["warnings"] = json!(warnings);
        staged["skipped"] = json!({"remote": skipped.remote.len(), "outside": skipped.outside.len(),
                                   "unsupported": skipped.unsupported.len(), "failed": failed.len()});
        Ok(staged)
    }

    /// Remove a staging folder whose import was cancelled or failed.
    pub fn url_discard(&self, staging: &str) -> Result<Value, String> {
        if let Ok(dir) = self.url_staging(staging) {
            fs::remove_dir_all(&dir).map_err(io)?;
        }
        Ok(Value::Null)
    }

    /// `<root>/.url-imports`, private to this user, with staging folders of imports that never
    /// finished (no file received for an hour) removed.
    fn url_cache(&self) -> Result<PathBuf, String> {
        use std::os::unix::fs::{DirBuilderExt, PermissionsExt};
        fs::create_dir_all(&self.root).map_err(io)?;
        let cache = self.root.join(".url-imports");
        fs::DirBuilder::new().recursive(true).mode(0o700).create(&cache).map_err(io)?;
        let info = fs::symlink_metadata(&cache).map_err(io)?;
        if !info.is_dir() {
            return Err("가져오기 임시 폴더를 확인하세요.".into());
        }
        if info.permissions().mode() & 0o077 != 0 {
            fs::set_permissions(&cache, fs::Permissions::from_mode(0o700)).map_err(io)?;
        }
        for entry in fs::read_dir(&cache).into_iter().flatten().flatten() {
            let old = entry.metadata().and_then(|m| m.modified()).ok()
                .and_then(|t| t.elapsed().ok()).map_or(false, |age| age > URL_STAGING_AGE);
            if old && entry.file_name().to_str().is_some_and(is_generation) {
                let _ = fs::remove_dir_all(entry.path());
            }
        }
        Ok(cache)
    }

    fn url_staging(&self, id: &str) -> Result<PathBuf, String> {
        let dir = self.root.join(".url-imports").join(id);
        let real = fs::symlink_metadata(&dir).map(|m| m.is_dir()).unwrap_or(false);
        if !is_generation(id) || !real || !dir.join("index.html").is_file() {
            return Err("가져오는 중인 페이지를 찾을 수 없습니다.".into());
        }
        Ok(dir)
    }

    /// Drop a probed generation; a fresh import (no working copy yet) leaves no folder behind.
    pub fn discard_probe(&self, id: &str, generation: &str) -> Result<Value, String> {
        let folder = self.probe_folder(id, generation)?;
        if !folder.join("head.json").is_file() {
            fs::remove_dir_all(&folder).map_err(io)?;
            return Ok(Value::Null);
        }
        let _lock = Lock::exclusive(&folder.join("lock"))?;
        fs::remove_dir_all(folder.join(generation)).map_err(io)?;
        Ok(Value::Null)
    }

    /// The working-copy folder of a staged probe, refusing a generation that is not pending.
    fn probe_folder(&self, id: &str, generation: &str) -> Result<PathBuf, String> {
        let folder = self.folder(id)?;
        if !is_generation(generation) || !folder.join(generation).join("pending.json").is_file() {
            return Err("확인 중인 덱을 찾을 수 없습니다.".into());
        }
        Ok(folder)
    }

    /// Build `private` into a new generation of `folder` and make it current.
    pub fn compile_generation(&self, folder: &Path, meta: Value, private: &mut Value, imported: Option<&Path>) -> Result<Value, String> {
        let staging = Scratch(folder.join(format!(".build-{}", uuid::Uuid::new_v4().simple())));
        let (files, slides) = build::build(private, &staging.0, imported, &self.compile_py)?;
        self.commit_generation(folder, meta, &files, Some(private.clone()), slides)
    }

    pub fn commit_generation(&self, folder: &Path, mut meta: Value, files: &Files, private: Option<Value>, mut slides: Value) -> Result<Value, String> {
        if !files.contains_key("index.html") {
            return Err("공개 묶음에 index.html이 없습니다.".into());
        }
        let stage = Scratch(folder.join(format!(".stage-{}", uuid::Uuid::new_v4().simple())));
        for (name, data) in files {
            let path = stage.0.join("public").join(build::safe(name)?);
            fs::create_dir_all(path.parent().unwrap()).map_err(io)?;
            fs::write(&path, data).map_err(io)?;
        }
        meta["author"] = if let Some(source) = private.as_ref().filter(|s| s["sources"].is_object()) {
            source["author"].clone()
        } else {
            json!(std::str::from_utf8(&files["index.html"]).ok().and_then(build::html_author))
        };
        if let Ok(page) = std::str::from_utf8(&files["index.html"]) {
            htmldeck::flag_hidden(&mut slides, page);
        }
        write_json(&stage.0.join("data.json"), &json!({"private": private, "slides": slides}))?;
        let generation = uuid::Uuid::new_v4().simple().to_string();
        fs::rename(&stage.0, folder.join(&generation)).map_err(io)?;
        let previous = meta["gen"].as_str().map(String::from);
        meta["gen"] = json!(generation);
        meta["hash"] = json!(digest(files));
        write_json(&folder.join("head.json"), &meta)?;
        self.prune(folder, &generation, previous.as_deref())?;
        self.view(folder)
    }

    /// Keep one previous generation so a recently loaded view can finish reading. A generation
    /// still being probed (it has `pending.json`) is not this commit's to remove.
    fn prune(&self, folder: &Path, generation: &str, previous: Option<&str>) -> Result<(), String> {
        for item in fs::read_dir(folder).map_err(io)?.flatten() {
            let name = item.file_name().to_string_lossy().into_owned();
            if item.path().is_dir() && is_generation(&name) && name != generation && Some(name.as_str()) != previous
                && !item.path().join("pending.json").exists() {
                if let Some(_lease) = Lock::try_exclusive(&item.path().join("data.json")) {
                    let _ = fs::remove_dir_all(item.path());
                }
            }
        }
        Ok(())
    }

    pub fn view(&self, folder: &Path) -> Result<Value, String> {
        let meta = read_json(&folder.join("head.json")).map_err(|_| "작업본을 찾을 수 없습니다.".to_string())?;
        self.view_of(folder, &meta)
    }

    /// The deck as `meta` (a head.json, written or about to be) describes it.
    fn view_of(&self, folder: &Path, meta: &Value) -> Result<Value, String> {
        let generation = meta["gen"].as_str().ok_or("작업본을 찾을 수 없습니다.")?;
        let mut data = read_json(&folder.join(generation).join("data.json"))?;
        // A generation written before rows carried the flag: read it from the page it built.
        if data["slides"].as_array().is_some_and(|rows| rows.iter().any(|r| !r["hidden"].is_boolean())) {
            let page = fs::read_to_string(folder.join(generation).join("public/index.html")).unwrap_or_default();
            htmldeck::flag_hidden(&mut data["slides"], &page);
        }
        let private = &data["private"];
        let mut deck = json!({
            "id": folder.file_name().unwrap_or_default().to_string_lossy(),
            "title": shown_title(meta), "source_title": meta["title"], "named": meta["name"].as_str().is_some_and(|n| !n.is_empty()),
            "version": meta["version"].as_i64().unwrap_or(0), "generation": generation,
            "entry": folder.join(generation).join("public/index.html").to_string_lossy(),
            "slides": data["slides"], "sizes": private["sizes"].clone(), "editable": !private.is_null(),
            "origin": meta["origin"].as_str().unwrap_or(""), "edited": meta["edited"].as_bool() == Some(true),
            "kind": meta["kind"].as_str().unwrap_or(""),
            "reason": meta["reason"].as_str().unwrap_or(""),
            "source": if meta["origin_url"].is_string() {
                json!({"url": meta["origin_url"], "fetched_at": meta["fetched_at"], "etag": meta["etag"],
                       "last_modified": meta["last_modified"], "page_sha256": meta["page_sha256"]})
            } else { Value::Null },
        });
        if deck["sizes"].is_null() {
            deck["sizes"] = json!({});
        }
        // Why slides cannot be hidden, for the app to say; null when they can.
        deck["hide_refusal"] = json!(hide_refusal(private, &folder.join(generation).join("public")));
        Ok(deck)
    }

    pub fn open(&self, id: &str) -> Result<Value, String> {
        let folder = self.folder(id)?;
        self.upgrade_legacy(&folder)?;
        self.view(&folder)
    }

    /// A presenting-only copy of a built Remarp HTML made before page editing has no recorded
    /// kind. When its original is still the page it was made from and can be read safely, it
    /// becomes a page deck in place (same id; notes kept on this Mac still apply). Otherwise it is
    /// marked as a Remarp HTML with the reason, so it is never rebuilt from plain text. A copy
    /// that already has a kind, an editable source or another kind of page is left as it is.
    fn upgrade_legacy(&self, folder: &Path) -> Result<(), String> {
        let head = folder.join("head.json");
        let Ok(meta) = read_json(&head) else { return Ok(()) };
        if meta.get("kind").is_some() {
            return Ok(());
        }
        let origin = PathBuf::from(meta["origin"].as_str().unwrap_or(""));
        let html = origin.extension().map_or(false, |e| e.eq_ignore_ascii_case("html") || e.eq_ignore_ascii_case("htm"));
        let Some(generation) = meta["gen"].as_str().map(String::from) else { return Ok(()) };
        if !html || !read_json(&folder.join(&generation).join("data.json")).map_or(false, |d| d["private"].is_null()) {
            return Ok(());
        }
        let Ok(public) = fs::read_to_string(folder.join(&generation).join("public/index.html")) else { return Ok(()) };
        if !htmldeck::is_remarp_html(&public) || htmldeck::is_v1(&public) {
            return Ok(());
        }
        let _lock = Lock::exclusive(&folder.join("lock"))?;
        let mut meta = read_json(&head)?;
        if meta.get("kind").is_some() || meta["gen"].as_str() != Some(generation.as_str()) {
            return Ok(());
        }
        let page = (|| -> Result<String, String> {
            let text = fs::read_to_string(&origin).map_err(|_| format!("원본 HTML({})을 찾을 수 없습니다.", origin.display()))?;
            let stripped = build::strip_remote_imports(&text);
            if build::with_policy(&stripped) != public && build::legacy_with_policy(&stripped) != public {
                return Err("이 작업본을 만든 뒤 원본 HTML이 바뀌었습니다.".into());
            }
            htmledit::analyze(&text)?;
            Ok(text)
        })();
        // A copy that cannot become a page (its original changed, is gone, or now misses a file it
        // links) stays presenting-only with the reason, and still opens.
        let committed = page.and_then(|text| {
            let mut upgraded = meta.clone();
            upgraded["base"] = json!(sha256_hex(text.as_bytes()));
            let source = origin.parent().ok_or("폴더를 찾을 수 없습니다.")?.to_path_buf();
            self.commit_page(folder, upgraded, &source, &text).map(|_| ())
        });
        match committed {
            Ok(()) => Ok(()),
            Err(reason) => {
                meta["kind"] = json!("remarp-html");
                meta["reason"] = json!(reason);
                write_json(&head, &meta)
            }
        }
    }

    pub fn recent(&self) -> Result<Value, String> {
        let mut items = Vec::new();
        for item in fs::read_dir(&self.root).into_iter().flatten().flatten() {
            let head = item.path().join("head.json");
            let name = item.file_name().to_string_lossy().into_owned();
            if !is_generation(&name) || !head.is_file() {
                continue;
            }
            let touched = fs::metadata(&head).and_then(|m| m.modified()).ok()
                .and_then(|t| t.duration_since(UNIX_EPOCH).ok()).map_or(0.0, |d| d.as_secs_f64());
            let meta = read_json(&head).unwrap_or(Value::Null);
            items.push(json!({"id": name, "author": meta["author"], "title": shown_title(&meta), "source_title": meta["title"],
                              "origin": meta["origin"].as_str().unwrap_or(""), "touched": touched}));
        }
        items.sort_by(|a, b| b["touched"].as_f64().partial_cmp(&a["touched"].as_f64()).unwrap_or(std::cmp::Ordering::Equal));
        Ok(Value::Array(items))
    }

    /// Give a working copy its own name. Only `head.json` changes, under the copy's lock and
    /// replaced atomically: the generation, the sources, the edited mark, the published state
    /// and the original file (its name, place and bytes) stay as they were. The name is kept
    /// apart from the title an import or a save derives, so reloads and saves keep it.
    pub fn rename(&self, id: &str, name: &str) -> Result<Value, String> {
        let name = clean_name(name)?;
        let folder = self.folder(id)?;
        if !folder.join("head.json").is_file() {
            return Err("작업본을 찾을 수 없습니다.".into());
        }
        let _lock = Lock::exclusive(&folder.join("lock"))?;
        let mut meta = read_json(&folder.join("head.json"))?;
        if meta["gen"].as_str().is_none() {
            return Err("작업본을 찾을 수 없습니다.".into());
        }
        if meta["name"].as_str() == Some(name.as_str()) {
            return self.view_of(&folder, &meta);
        }
        meta["name"] = json!(name);
        // The reply is made before head.json changes: a copy whose generation cannot be read
        // (a damaged data.json) is refused without a write, never left renamed behind an error.
        let deck = self.view_of(&folder, &meta)?;
        write_json(&folder.join("head.json"), &meta)?;
        Ok(deck)
    }

    pub fn delete(&self, id: &str) -> Result<Value, String> {
        let folder = self.folder(id)?;
        if !folder.is_dir() {
            return Err("작업본을 찾을 수 없습니다.".into());
        }
        fs::remove_dir_all(&folder).map_err(io)?;
        Ok(Value::Null)
    }

    /// Change one slide's body or notes, or a text size, and rebuild.
    pub fn save(&self, request: &Value) -> Result<Value, String> {
        let folder = self.folder(request["id"].as_str().unwrap_or(""))?;
        if !folder.join("head.json").is_file() {
            return Err("작업본을 찾을 수 없습니다.".into());
        }
        let _lock = Lock::exclusive(&folder.join("lock"))?;
        let mut meta = read_json(&folder.join("head.json"))?;
        let generation = meta["gen"].as_str().unwrap_or("").to_string();
        meta["edited"] = json!(true);
        if request["generation"].as_str() != Some(generation.as_str()) {
            return Err(STALE.into());
        }
        let data = read_json(&folder.join(&generation).join("data.json"))?;
        let mut private = data["private"].clone();
        if private.is_null() {
            return Err(READ_ONLY.into());
        }
        let index = request["index"].as_u64().ok_or("슬라이드를 선택하세요.")? as usize;
        let slide = data["slides"].get(index).ok_or("슬라이드를 찾을 수 없습니다.")?;
        let (new_body, new_notes) = (request["body"].as_str().unwrap_or(""), request["notes"].as_str().unwrap_or(""));
        if let (Some(page), true) = (private["page"].as_str(), private["layout"].is_object()) {
            let edits = request["texts"].as_array().cloned().unwrap_or_default();
            let layout = htmlpage::Layout::from_json(&private["layout"])?;
            let edited = htmlpage::apply(page, &layout, index, &edits)?;
            if edited == page {
                return self.view(&folder);
            }
            let resources = folder.join(&generation).join("public");
            return self.commit_html(&folder, meta, &resources, &edited, &private["layout"], &data["slides"], index, &edits);
        }
        if let Some(page) = private["page"].as_str() {
            let edits = request["texts"].as_array().cloned().unwrap_or_default();
            let edited = htmledit::apply(page, index, &edits)?;
            if edited == page {
                return self.view(&folder);
            }
            return self.commit_page(&folder, meta, &folder.join(&generation).join("public"), &edited);
        }
        if private["html"].is_string() {
            let mut notes: Vec<Value> = data["slides"].as_array().unwrap().iter().map(|s| s["notes"].clone()).collect();
            notes[index] = json!(new_notes);
            let input = json!({"html": private["html"], "index": index, "body": new_body, "notes": notes});
            let mut parsed = self.python(&["v1"], Some(&input.to_string()))?;
            // A document's private page text follows the copy from save to save.
            if private["document_text"].is_object() {
                parsed["document_text"] = private["document_text"].clone();
            }
            let sizes = update_sizes(&mut private, request, index)?;
            return self.commit_v1(&folder, meta, &folder.join(generation).join("public"), parsed, sizes);
        }
        if new_body != slide["body"].as_str().unwrap_or("") || new_notes != slide["notes"].as_str().unwrap_or("") {
            let notes = new_notes.replace("\r\n", "\n").trim().to_string();
            if Regex::new(r"(?m)^:::+|^---[ \t]*$").unwrap().is_match(&notes) {
                return Err("노트에는 Remarp 블록 또는 슬라이드 구분자를 단독 행으로 넣을 수 없습니다.".into());
            }
            let file = slide["file"].as_str().ok_or("원본 위치를 찾을 수 없습니다.")?.to_string();
            let source = private["sources"][&file].as_str().ok_or("원본 위치를 찾을 수 없습니다.")?;
            let units: Vec<u16> = source.encode_utf16().collect();
            let (start, end) = (slide["span"]["start"].as_u64().unwrap_or(0) as usize, slide["span"]["end"].as_u64().unwrap_or(0) as usize);
            if start > end || end > units.len() {
                return Err("원본 위치가 맞지 않습니다.".into());
            }
            let replacement = if new_body == slide["body"].as_str().unwrap_or("") {
                // Notes only: keep the body byte for byte and swap the notes block.
                let old = String::from_utf16_lossy(&units[start..end]).replace("\r\n", "\n");
                let reply = self.python(&["splice-notes"], Some(&json!({"source": old, "notes": notes}).to_string()))?;
                reply["source"].as_str().unwrap_or("").to_string()
            } else {
                let mut body = new_body.replace("\r\n", "\n").trim_end().to_string();
                if !notes.is_empty() {
                    body.push_str(&format!("\n\n:::notes\n{notes}\n:::"));
                }
                body
            };
            let eol = slide["eol"].as_str().unwrap_or("\n");
            let mut out: Vec<u16> = units[..start].to_vec();
            out.extend(replacement.replace('\n', eol).encode_utf16());
            out.extend_from_slice(&units[end..]);
            private["sources"][&file] = json!(String::from_utf16(&out).map_err(|_| "원본을 저장하지 못했습니다.".to_string())?);
        }
        update_sizes(&mut private, request, index)?;
        self.compile_generation(&folder, meta, &mut private, None)
    }

    /// Hide slide `index` from the presentation, or show it again. The mark goes where the deck's
    /// own source keeps it (`@hidden` in Markdown, `data-hidden` on the slide's element in HTML),
    /// so the slide runtime, a published copy and exports all read the same one. It is not a
    /// secret: the slide's content stays in the built page.
    pub fn set_hidden(&self, request: &Value) -> Result<Value, String> {
        let folder = self.folder(request["id"].as_str().unwrap_or(""))?;
        if !folder.join("head.json").is_file() {
            return Err("작업본을 찾을 수 없습니다.".into());
        }
        let _lock = Lock::exclusive(&folder.join("lock"))?;
        let mut meta = read_json(&folder.join("head.json"))?;
        let generation = meta["gen"].as_str().unwrap_or("").to_string();
        if request["generation"].as_str() != Some(generation.as_str()) {
            return Err(STALE.into());
        }
        let data = read_json(&folder.join(&generation).join("data.json"))?;
        let mut private = data["private"].clone();
        if private.is_null() {
            return Err(READ_ONLY.into());
        }
        let public = folder.join(&generation).join("public");
        if let Some(reason) = hide_refusal(&private, &public) {
            return Err(reason.into());
        }
        let index = request["index"].as_u64().ok_or("슬라이드를 선택하세요.")? as usize;
        let hidden = request["hidden"].as_bool().ok_or("슬라이드를 선택하세요.")?;
        let deck = self.view_of(&folder, &meta)?;
        let before = deck["slides"].as_array().ok_or("슬라이드를 확인하세요.")?;
        let slide = before.get(index).ok_or("슬라이드를 찾을 수 없습니다.")?;
        if slide["hidden"] == json!(hidden) {
            return Ok(deck);
        }
        if hidden && before.iter().enumerate().all(|(i, s)| i == index || s["hidden"] == json!(true)) {
            return Err(LAST_SHOWN.into());
        }
        meta["edited"] = json!(true);
        // Every path compares the new slides with the old before anything is committed.
        let check = |rows: &Value, page: &str| -> Result<(), String> {
            let mut rows = rows.clone();
            htmldeck::flag_hidden(&mut rows, page);
            let rows = rows.as_array().ok_or("슬라이드를 확인하세요.")?;
            let expected = |i: usize| if i == index { json!(hidden) } else { before[i]["hidden"].clone() };
            let same = rows.len() == before.len()
                && rows.iter().enumerate().all(|(i, r)| r["hidden"] == expected(i) && r["title"] == before[i]["title"]);
            if same { Ok(()) } else { Err("이 슬라이드의 원본 형식에서는 숨김 상태를 바꾸지 못했습니다. 원본은 바뀌지 않았습니다.".into()) }
        };
        if let Some(page) = private["page"].as_str() {
            let start = htmledit::analyze(page)?.get(index).ok_or("슬라이드를 찾을 수 없습니다.")?.start;
            let end = htmledit::start_tag_end(page.as_bytes(), start + 1).ok_or("슬라이드를 찾을 수 없습니다.")?.0;
            let reply = self.python(&["hide-tag"], Some(&json!({"tag": &page[start..end], "hidden": hidden}).to_string()))?;
            let tag = reply["tag"].as_str().ok_or("슬라이드 태그를 읽지 못했습니다.")?;
            let edited = format!("{}{tag}{}", &page[..start], &page[end..]);
            check(&htmldeck::html_slides(&edited)?, &edited)?;
            return self.commit_page(&folder, meta, &public, &edited);
        }
        if private["html"].is_string() {
            let notes: Vec<Value> = before.iter().map(|s| s["notes"].clone()).collect();
            let input = json!({"html": private["html"], "index": index, "hidden": hidden, "notes": notes});
            let mut parsed = self.python(&["v1"], Some(&input.to_string()))?;
            check(&parsed["slides"], parsed["html"].as_str().unwrap_or(""))?;
            if private["document_text"].is_object() {
                parsed["document_text"] = private["document_text"].clone();
            }
            return self.commit_v1(&folder, meta, &public, parsed, private["sizes"].clone());
        }
        let file = slide["file"].as_str().ok_or("원본 위치를 찾을 수 없습니다.")?.to_string();
        let source = private["sources"][&file].as_str().ok_or("원본 위치를 찾을 수 없습니다.")?;
        let units: Vec<u16> = source.encode_utf16().collect();
        let (start, end) = (slide["span"]["start"].as_u64().unwrap_or(0) as usize, slide["span"]["end"].as_u64().unwrap_or(0) as usize);
        if start > end || end > units.len() {
            return Err("원본 위치가 맞지 않습니다.".into());
        }
        let old = String::from_utf16_lossy(&units[start..end]);
        let reply = self.python(&["hide-source"], Some(&json!({"source": old, "hidden": hidden}).to_string()))?;
        let replacement = reply["source"].as_str().ok_or("원본을 저장하지 못했습니다.")?;
        let mut out: Vec<u16> = units[..start].to_vec();
        out.extend(replacement.replace('\n', slide["eol"].as_str().unwrap_or("\n")).encode_utf16());
        out.extend_from_slice(&units[end..]);
        private["sources"][&file] = json!(String::from_utf16(&out).map_err(|_| "원본을 저장하지 못했습니다.".to_string())?);
        let staging = Scratch(folder.join(format!(".build-{}", uuid::Uuid::new_v4().simple())));
        let (files, slides) = build::build(&mut private, &staging.0, None, &self.compile_py)?;
        check(&slides, std::str::from_utf8(files.get("index.html").ok_or("공개 묶음에 index.html이 없습니다.")?).unwrap_or(""))?;
        self.commit_generation(&folder, meta, &files, Some(private), slides)
    }
}

/// Why no slide of this copy can be hidden, if so. Markdown and v1 decks are built with a
/// runtime that skips hidden slides; a built page (`public`) brings whichever one it was made with.
fn hide_refusal(private: &Value, public: &Path) -> Option<&'static str> {
    if private.is_null() {
        return Some(READ_ONLY);
    }
    if private["layout"].is_object() {
        return Some(NOT_HIDEABLE);
    }
    let page = private["page"].as_str()?;
    fn skips(dir: &Path) -> bool {
        fs::read_dir(dir).into_iter().flatten().flatten().any(|item| {
            let path = item.path();
            if item.file_type().is_ok_and(|kind| kind.is_dir()) {
                return skips(&path);
            }
            path.extension().is_some_and(|e| e == "js") && fs::read(&path).is_ok_and(|js| String::from_utf8_lossy(&js).contains(SKIPS_HIDDEN))
        })
    }
    (!page.contains(SKIPS_HIDDEN) && !skips(public)).then_some(OLD_RUNTIME)
}

/// How the slide runtime reads `data-hidden`; no version without the feature contains it.
const SKIPS_HIDDEN: &str = "dataset.hidden";

/// The kind of a working copy rendered from a PPTX or PDF into a v1 page.
pub const DOCUMENT_HTML: &str = "document-html";
/// The most HTML, and separately the most decoded image bytes, a document import writes.
pub const DOCUMENT_LIMIT: usize = 96 << 20;
/// The most images a document import writes.
pub const DOCUMENT_ASSETS: usize = 10_000;

/// Give each slide row of `parsed` (a v1 reply) the document text kept for it, and return the
/// texts to keep: `{slide id: {"text", "image"}}`, from the document import or the previous
/// generation. A text stays only while its slide still shows the page image it describes, so a
/// text whose image the user removed (or whose slide is gone) is dropped for good.
fn document_texts(parsed: &mut Value) -> Option<Value> {
    let texts = parsed.get("document_text")?.as_object()?.clone();
    let mut kept = Map::new();
    for row in parsed["slides"].as_array_mut()? {
        let id = row["id"].as_str().unwrap_or("").to_string();
        let Some(entry) = texts.get(&id) else { continue };
        let (Some(text), Some(image)) = (entry["text"].as_str(), entry["image"].as_str()) else { continue };
        let shown = row["body"].as_str().unwrap_or("").contains(&format!(r#"src="{image}""#));
        if shown && !text.is_empty() {
            row["document_text"] = json!(text);
            kept.insert(id, entry.clone());
        }
    }
    Some(Value::Object(kept))
}

/// How many backups of the original a working copy keeps; older ones go after each write.
pub const BACKUPS_KEPT: usize = 10;

/// Keep the newest `BACKUPS_KEPT` backups of `name` (`<ms>-<name>`, oldest first by name).
fn prune_backups(backups: &Path, name: &str) {
    let suffix = format!("-{name}");
    let mut found: Vec<(u128, PathBuf)> = fs::read_dir(backups).into_iter().flatten().flatten()
        .filter_map(|e| {
            let file = e.file_name().to_string_lossy().into_owned();
            let stamp = file.strip_suffix(&suffix)?.parse::<u128>().ok()?;
            Some((stamp, e.path()))
        })
        .collect();
    found.sort();
    let excess = found.len().saturating_sub(BACKUPS_KEPT);
    for (_, old) in found.into_iter().take(excess) {
        let _ = fs::remove_file(old);
    }
}

/// What [`replace_file`] did once the new content is in place: the attributes the system rewrote on
/// its own, and why the metadata could not be confirmed after the rename (the file was written).
#[derive(Debug)]
pub struct Replaced {
    pub system_attributes: Vec<String>,
    pub unverified: Option<String>,
}

/// Replace `path` with `bytes` atomically while it still holds `expected`, keeping its
/// permissions, group, user-settable flags (such as hidden), extended attributes (quarantine,
/// Finder tags) and ACL. An original owned by someone other than the owner a new file there gets,
/// locked (immutable or append-only) or carrying a flag only the system sets is refused before the
/// original is touched: the temporary file is created first and its owner compared before any
/// byte is written to it (on a refusal it is removed); the owner is never changed and nothing is
/// unlocked. `copy_meta` copies the
/// extended attributes and ACL onto the new file, given the attributes the system stamped on it by
/// itself; the copy is checked before the rename and again after it. When the metadata cannot be
/// kept, nothing is replaced and the error starts with `ORIGIN_METADATA`; when the file changed
/// since it was read, the error is `ORIGIN_CHANGED`.
pub fn replace_file(path: &Path, bytes: &[u8], expected: &[u8],
                    copy_meta: impl Fn(&Path, &Path, &BTreeSet<String>) -> Result<(), String>) -> Result<Replaced, String> {
    let refused = |reason: String| format!("{ORIGIN_METADATA} {reason}");
    let before = filemeta::read(path).map_err(refused)?;
    let owner = filemeta::owner(path).map_err(refused)?;
    let name = path.file_name().ok_or("원본 파일 이름을 확인하세요.")?.to_string_lossy().into_owned();
    let dir = path.parent().ok_or("폴더를 찾을 수 없습니다.")?;
    let temp = dir.join(format!(".{name}.remarp-{}.tmp", uuid::Uuid::new_v4().simple()));
    let mut managed = BTreeSet::new();
    let mut staged = || -> Result<(), String> {
        let mut file = OpenOptions::new().write(true).create_new(true).open(&temp).map_err(io)?;
        // Compared with the owner a new file here gets, before anything is written to it.
        if let Some(reason) = filemeta::owner_refusal(&owner, filemeta::owner(&temp).map_err(refused)?.uid) {
            return Err(refused(reason));
        }
        std::io::Write::write_all(&mut file, bytes).map_err(io)?;
        file.sync_all().map_err(io)?;
        // What the system stamped on the new file by itself is not the owner's metadata.
        managed = filemeta::read(&temp).map_err(refused)?.xattrs.into_keys().collect();
        copy_meta(path, &temp, &managed).map_err(refused)?;
        filemeta::same(&before, &filemeta::read(&temp).map_err(refused)?, &managed).map_err(refused)?;
        filemeta::copy_owner(&owner, &temp).map_err(refused)?;
        // Last, so a read-only mode cannot stop the attributes from being written.
        fs::set_permissions(&temp, fs::metadata(path).map_err(io)?.permissions()).map_err(io)
    };
    let staged = staged();
    let discard = |temp: &Path| {
        // The copy may carry the original's ACL, which can forbid deleting it.
        let _ = filemeta::clear_acl(temp);
        let _ = fs::remove_file(temp);
    };
    if let Err(e) = staged {
        discard(&temp);
        return Err(if e.starts_with(ORIGIN_METADATA) { e } else { format!("원본 HTML에 쓰지 못했습니다. 원본은 바뀌지 않았습니다. {e}") });
    }
    // Narrow the window for a change made elsewhere since the conflict check to this rename.
    if fs::read(path).map_or(true, |now| now != expected) {
        discard(&temp);
        return Err(ORIGIN_CHANGED.into());
    }
    if let Err(e) = fs::rename(&temp, path) {
        discard(&temp);
        return Err(format!("원본 HTML에 쓰지 못했습니다. 원본은 바뀌지 않았습니다. {e}"));
    }
    // The file is replaced by now: a failed check afterwards is a warning, not a failed write.
    let after = filemeta::read(path).and_then(|m| filemeta::same(&before, &m, &managed))
        .and_then(|rewritten| filemeta::owner(path).and_then(|now| filemeta::same_owner(&owner, &now)).map(|_| rewritten));
    Ok(match after {
        Ok(system_attributes) => Replaced { system_attributes, unverified: None },
        Err(e) => Replaced { system_attributes: Vec::new(), unverified: Some(format!("원본 HTML에 썼지만 파일 속성을 확인하지 못했습니다. {e}")) },
    })
}

fn update_sizes(private: &mut Value, request: &Value, index: usize) -> Result<Value, String> {
    let scope = if request["all"].as_bool() == Some(true) { "all".to_string() } else { index.to_string() };
    let size = request["size"].as_str().unwrap_or("").trim();
    let sizes = private["sizes"].as_object_mut().ok_or("잘못된 작업본입니다.")?;
    if size.is_empty() {
        sizes.remove(&scope);
    } else {
        let n: i64 = size.parse().map_err(|_| "글자 크기는 10~96px 사이의 정수입니다.".to_string())?;
        sizes.insert(scope, json!(n));
    }
    Ok(private["sizes"].clone())
}

#[cfg(test)]
mod viewer_tests {
    use super::*;
    use std::os::unix::fs::symlink;

    #[test]
    fn cleanup_reclaims_only_abandoned_viewer_sessions() {
        let root = std::env::temp_dir().join(uuid::Uuid::new_v4().to_string());
        let lib = Library::new(root.clone(), PathBuf::new());
        let (active, _lease) = lib.viewer_session().unwrap();
        let (abandoned, old) = lib.viewer_session().unwrap();
        drop(old);
        let (working, protected) = lib.viewer_session().unwrap();
        fs::write(working.join("head.json"), "{}").unwrap();
        drop(protected);
        let cache = active.parent().unwrap();
        let unrelated = cache.join("1".repeat(32));
        fs::create_dir(&unrelated).unwrap();
        fs::write(unrelated.join(".viewer-lease"), "unrelated").unwrap();
        let link = cache.join("2".repeat(32));
        symlink(&working, &link).unwrap();
        lib.clean_viewers();
        assert!(!abandoned.exists());
        assert!(active.is_dir() && working.join("head.json").is_file());
        assert!(unrelated.exists() && link.is_symlink());
        fs::remove_dir_all(root).unwrap();
    }
}
