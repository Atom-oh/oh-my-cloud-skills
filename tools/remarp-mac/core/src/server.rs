//! Loopback server for deck files, so ES modules have a real origin. It serves only
//! `<root>/<id>/<gen>/public/…`, behind a random path segment and a Host check. A working copy
//! fetched from a web address runs someone else's scripts, so it gets a server of its own: another
//! port is another origin, and the page shares no storage or readable address with other decks.
use std::collections::HashMap;
use std::io::{BufRead, BufReader, Write};
use std::net::{TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::sync::{Mutex, OnceLock};
use std::thread;
use std::time::Duration;

use serde_json::Value;

use crate::build::POLICY;

/// How long a connection may take to send its request headers.
const READ_TIMEOUT: Duration = Duration::from_secs(10);

pub struct Server {
    pub base: String,
    pub port: u16,
    pub root: PathBuf,
}

fn is_id(part: &str) -> bool {
    part.len() == 32 && part.bytes().all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase())
}

fn mime(path: &str) -> &'static str {
    match path.rsplit_once('.').map(|(_, e)| e.to_ascii_lowercase()).as_deref() {
        Some("html" | "htm") => "text/html; charset=utf-8",
        Some("css") => "text/css; charset=utf-8",
        Some("js") | Some("mjs") => "text/javascript; charset=utf-8",
        Some("json") => "application/json",
        Some("svg") => "image/svg+xml",
        Some("png") => "image/png",
        Some("gif") => "image/gif",
        Some("webp") => "image/webp",
        Some("jpg") | Some("jpeg") => "image/jpeg",
        Some("avif") => "image/avif",
        Some("ico") => "image/x-icon",
        Some("woff") => "font/woff",
        Some("woff2") => "font/woff2",
        Some("ttf") => "font/ttf",
        Some("otf") => "font/otf",
        Some("mp4") => "video/mp4",
        Some("mov") => "video/quicktime",
        Some("webm") => "video/webm",
        Some("mp3") => "audio/mpeg",
        Some("wav") => "audio/wav",
        Some("vtt") => "text/vtt",
        _ => "application/octet-stream",
    }
}

fn percent_decode(text: &str) -> String {
    let bytes = text.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            if let Ok(v) = u8::from_str_radix(std::str::from_utf8(&bytes[i + 1..i + 3]).unwrap_or(""), 16) {
                out.push(v);
                i += 3;
                continue;
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// Whether generation `gen` of working copy `id` came from a web address. A staged page is not
/// current yet, and its scripts already run while the app looks for its slides, so its own
/// `pending.json` counts as well as the copy's `head.json`.
fn is_fetched(root: &Path, id: &str, gen: &str) -> bool {
    let folder = root.join(id);
    [folder.join("head.json"), folder.join(gen).join("pending.json")].iter().any(|path| {
        std::fs::read_to_string(path).ok().and_then(|text| serde_json::from_str::<Value>(&text).ok())
            .is_some_and(|meta| meta["origin_url"].is_string())
    })
}

impl Server {
    /// A server for every deck under `root` except copies fetched from a web address.
    pub fn start(root: PathBuf) -> Result<Server, String> {
        Self::launch(root, None)
    }

    /// A server for the one working copy `id`. It also sends the page's policy as a header, which
    /// covers a script placed before the `<head>` that holds the policy's `<meta>`.
    pub fn start_for(root: PathBuf, id: &str) -> Result<Server, String> {
        Self::launch(root, Some(id.to_string()))
    }

    fn launch(root: PathBuf, only: Option<String>) -> Result<Server, String> {
        let listener = TcpListener::bind(("127.0.0.1", 0)).map_err(|e| format!("로컬 재생 서버를 시작하지 못했습니다: {e}"))?;
        let port = listener.local_addr().map_err(|e| e.to_string())?.port();
        let nonce = format!("{}{}", uuid::Uuid::new_v4().simple(), &uuid::Uuid::new_v4().simple().to_string()[..16]);
        let (accept_root, accept_nonce, accept_only) = (root.clone(), nonce.clone(), only);
        thread::spawn(move || {
            for stream in listener.incoming().flatten() {
                let (root, nonce, only) = (accept_root.clone(), accept_nonce.clone(), accept_only.clone());
                thread::spawn(move || {
                    let _ = handle(stream, &root, &nonce, port, only.as_deref());
                });
            }
        });
        Ok(Server { base: format!("http://127.0.0.1:{port}/{nonce}"), port, root })
    }

    /// `<root>/<id>/<gen>/public/index.html` → `<base>/<id>/<gen>/index.html`.
    pub fn address(&self, entry: &Path) -> Result<String, String> {
        let generation = entry.parent().and_then(Path::parent).ok_or("잘못된 덱 위치입니다.")?;
        let id = generation.parent().ok_or("잘못된 덱 위치입니다.")?;
        let (gen, id) = (generation.file_name().unwrap_or_default().to_string_lossy(), id.file_name().unwrap_or_default().to_string_lossy());
        if !is_id(&gen) || !is_id(&id) {
            return Err("잘못된 덱 위치입니다.".into());
        }
        Ok(format!("{}/{id}/{gen}/index.html", self.base))
    }

}

fn resolve(root: &Path, nonce: &str, raw: &str, only: Option<&str>) -> Option<PathBuf> {
    let decoded = percent_decode(raw.split(['?', '#']).next().unwrap_or(""));
    let parts: Vec<&str> = decoded.trim_matches('/').split('/').collect();
    if parts.len() < 4 || parts[0] != nonce || !is_id(parts[1]) || !is_id(parts[2]) {
        return None;
    }
    let allowed = match only {
        Some(id) => parts[1] == id,
        None => !is_fetched(root, parts[1], parts[2]),
    };
    if !allowed {
        return None;
    }
    if parts[3..].iter().any(|p| p.is_empty() || p.starts_with('.') || p.contains('\\')) {
        return None;
    }
    let folder = root.join(parts[1]).join(parts[2]).join("public").canonicalize().ok()?;
    let path = parts[3..].iter().fold(folder.clone(), |p, part| p.join(part)).canonicalize().ok()?;
    (path.starts_with(&folder) && path.is_file()).then_some(path)
}

fn handle(mut stream: TcpStream, root: &Path, nonce: &str, port: u16, only: Option<&str>) -> std::io::Result<()> {
    // A client that connects and stalls must not pin this thread for the app's lifetime.
    stream.set_read_timeout(Some(READ_TIMEOUT))?;
    let mut reader = BufReader::new(stream.try_clone()?);
    let mut request = String::new();
    reader.read_line(&mut request)?;
    let mut host = String::new();
    loop {
        let mut line = String::new();
        if reader.read_line(&mut line)? == 0 || line == "\r\n" || line == "\n" {
            break;
        }
        if let Some((name, value)) = line.split_once(':') {
            if name.trim().eq_ignore_ascii_case("host") {
                host = value.trim().to_string();
            }
        }
    }
    let mut words = request.split_whitespace();
    let (method, target) = (words.next().unwrap_or(""), words.next().unwrap_or(""));
    let policy = if only.is_some() { format!("Content-Security-Policy: {POLICY}\r\n") } else { String::new() };
    let reply = |stream: &mut TcpStream, code: &str, kind: &str, body: &[u8], head_only: bool| -> std::io::Result<()> {
        write!(stream, "HTTP/1.1 {code}\r\nContent-Type: {kind}\r\nContent-Length: {}\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n{policy}Connection: close\r\n\r\n", body.len())?;
        if !head_only {
            stream.write_all(body)?;
        }
        stream.flush()
    };
    if method != "GET" && method != "HEAD" {
        return reply(&mut stream, "405 Method Not Allowed", "text/plain", b"", false);
    }
    if host != format!("127.0.0.1:{port}") {
        return reply(&mut stream, "403 Forbidden", "text/plain", b"", method == "HEAD");
    }
    match resolve(root, nonce, target, only).and_then(|p| std::fs::read(&p).ok().map(|b| (p, b))) {
        Some((path, body)) => reply(&mut stream, "200 OK", mime(&path.to_string_lossy()), &body, method == "HEAD"),
        None => reply(&mut stream, "404 Not Found", "text/plain", b"", method == "HEAD"),
    }
}

static SHARED: OnceLock<Result<Server, String>> = OnceLock::new();

/// The app's one server over the library root, started on first use.
pub fn shared(root: PathBuf) -> Result<&'static Server, String> {
    SHARED.get_or_init(|| Server::start(root)).as_ref().map_err(Clone::clone)
}

/// The address of a deck's page in the app: on the shared server, or for a copy fetched from a
/// web address on that copy's own server (started on first use, kept until the app quits).
pub fn address(root: PathBuf, entry: &Path) -> Result<String, String> {
    static OWN: OnceLock<Mutex<HashMap<(PathBuf, String), Server>>> = OnceLock::new();
    let name = |path: Option<&Path>| path.and_then(Path::file_name).map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    let generation = entry.parent().and_then(Path::parent);
    let (id, gen) = (name(generation.and_then(Path::parent)), name(generation));
    if !is_id(&id) || !is_id(&gen) || !is_fetched(&root, &id, &gen) {
        return shared(root)?.address(entry);
    }
    let mut servers = OWN.get_or_init(Default::default).lock().unwrap_or_else(|e| e.into_inner());
    let key = (root.clone(), id.clone());
    if !servers.contains_key(&key) {
        servers.insert(key.clone(), Server::start_for(root, &id)?);
    }
    servers[&key].address(entry)
}

#[cfg(test)]
mod tests {
    #[test]
    fn mime_types_cover_deck_files() {
        assert_eq!(super::mime("a/b.JS"), "text/javascript; charset=utf-8");
        assert_eq!(super::mime("x.woff2"), "font/woff2");
    }
}
