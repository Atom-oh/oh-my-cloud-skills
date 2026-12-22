//! A deck opened by web address, imported as an editable copy that keeps its design: the page
//! and its same-origin files are fetched into a private staging folder and staged like a local
//! HTML page Remarp did not build. The app fetches with URLSession (`URLImport.swift`); here a
//! loopback HTTP server serves the fixture and a small client drives the same core calls.
mod common;
use std::collections::BTreeMap;
use std::fs;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::thread;

use common::*;
use remarp_core::build;
use remarp_core::htmlpage;
use remarp_core::server::{self, Server};
use remarp_core::library::{Library, REMOTE_ORIGIN, REMOTE_RELOAD, URL_FILES, URL_FILE_LIMIT};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};

const ETAG: &str = "\"fixture-etag-1\"";
const MODIFIED: &str = "Wed, 09 Dec 2026 23:24:35 GMT";

fn fixture() -> PathBuf {
    manifest().join("../tests/fixtures/fetched")
}

/// Serve `root` on 127.0.0.1 (HTTP/1.0, one request per connection). Every answer carries the
/// fixture's ETag and Last-Modified; a missing file is a 404.
fn serve(root: PathBuf) -> String {
    let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
    let port = listener.local_addr().unwrap().port();
    thread::spawn(move || {
        for stream in listener.incoming().flatten() {
            let root = root.clone();
            thread::spawn(move || answer(stream, &root));
        }
    });
    format!("http://127.0.0.1:{port}")
}

fn answer(mut stream: TcpStream, root: &Path) {
    let mut reader = BufReader::new(stream.try_clone().unwrap());
    let mut line = String::new();
    if reader.read_line(&mut line).is_err() {
        return;
    }
    loop {
        let mut header = String::new();
        if reader.read_line(&mut header).map_or(true, |n| n == 0) || header == "\r\n" {
            break;
        }
    }
    let path = line.split_whitespace().nth(1).unwrap_or("/").split('?').next().unwrap_or("/").to_string();
    let file = root.join(path.trim_start_matches('/'));
    let (status, body, kind) = match fs::read(&file) {
        Ok(body) if file.is_file() => ("200 OK", body, if path.ends_with(".html") { "text/html; charset=utf-8" } else { "application/octet-stream" }),
        _ => ("404 Not Found", b"missing".to_vec(), "text/plain"),
    };
    let head = format!("HTTP/1.0 {status}\r\nContent-Type: {kind}\r\nContent-Length: {}\r\nETag: {ETAG}\r\nLast-Modified: {MODIFIED}\r\nConnection: close\r\n\r\n", body.len());
    let _ = stream.write_all(head.as_bytes());
    let _ = stream.write_all(&body);
}

/// GET `url` (http://127.0.0.1:port/path): status, headers by lowercase name, body.
fn get(url: &str) -> (u16, BTreeMap<String, String>, Vec<u8>) {
    let rest = url.strip_prefix("http://").unwrap();
    let (host, path) = rest.split_once('/').map_or((rest, "/".to_string()), |(h, p)| (h, format!("/{p}")));
    let mut stream = TcpStream::connect(host).unwrap();
    write!(stream, "GET {path} HTTP/1.0\r\nHost: {host}\r\n\r\n").unwrap();
    let mut reply = Vec::new();
    stream.read_to_end(&mut reply).unwrap();
    let split = reply.windows(4).position(|w| w == b"\r\n\r\n").unwrap();
    let head = String::from_utf8_lossy(&reply[..split]).into_owned();
    let mut lines = head.lines();
    let status = lines.next().unwrap().split_whitespace().nth(1).unwrap().parse().unwrap();
    let headers = lines.filter_map(|l| l.split_once(':')).map(|(k, v)| (k.trim().to_ascii_lowercase(), v.trim().to_string())).collect();
    (status, headers, reply[split + 4..].to_vec())
}

/// The folder of a page address: what relative references resolve against.
fn folder_of(url: &str) -> &str {
    &url[..url.rfind('/').unwrap() + 1]
}

/// Do what the app's URLImport does: fetch the page, start the import, fetch each file the core
/// asks for (same origin only, a failed one reported with its status) until it asks for none,
/// then import with the response's provenance. Returns the staged import and the page bytes.
fn fetch(lib: &Library, page_url: &str) -> (Value, Vec<u8>) {
    let (status, headers, page) = get(page_url);
    assert_eq!(status, 200);
    let mut plan = lib.url_begin(&json!({"url": page_url, "page": build::encode(&page)})).unwrap();
    let staging = plan["staging"].as_str().unwrap().to_string();
    let mut failed: Vec<Value> = Vec::new();
    for _round in 0..8 {
        let wanted: Vec<String> = plan["fetch"].as_array().unwrap().iter().map(|p| p.as_str().unwrap().to_string()).collect();
        if wanted.is_empty() {
            break;
        }
        for path in wanted {
            let (status, _, body) = get(&format!("{}{path}", folder_of(page_url)));
            if status == 200 {
                lib.url_put(&json!({"staging": staging, "path": path, "data": build::encode(&body)})).unwrap();
            } else {
                failed.push(json!({"path": path, "reason": format!("HTTP {status}")}));
            }
        }
        let names: Vec<&Value> = failed.iter().map(|f| &f["path"]).collect();
        plan = lib.url_plan(&json!({"staging": staging, "failed": names})).unwrap();
    }
    assert!(plan["fetch"].as_array().unwrap().is_empty(), "the plan settles: {plan}");
    let staged = lib.import_url(&json!({
        "staging": staging, "url": page_url, "title": "가져온 덱", "fetched_at": "2026-12-21T22:15:00Z",
        "etag": headers.get("etag"), "last_modified": headers.get("last-modified"), "failed": failed,
    })).unwrap();
    (staged, page)
}

/// What WebKit would show for the fixture: every static node, on the slide its markup puts it.
fn shown(page: &str) -> Value {
    let nodes = htmlpage::nodes(page).unwrap();
    let starts: Vec<usize> = page.match_indices("<div class=\"slide").map(|(i, _)| i).collect();
    Value::Array(nodes.iter().map(|n| {
        let slide = starts.iter().rposition(|s| *s <= n.start).map_or(-1, |i| i as i64);
        json!({"slide": slide, "text": n.text.clone().unwrap_or_default(), "dynamic": false})
    }).collect())
}

fn rows() -> Value {
    json!([{"title": "첫 장", "notes": ""}, {"title": "둘째 장", "notes": ""}, {"title": "셋째 장", "notes": ""}])
}

fn public_files(entry: &Path) -> Vec<String> {
    let root = entry.parent().unwrap();
    let mut found = Vec::new();
    let mut stack = vec![root.to_path_buf()];
    while let Some(dir) = stack.pop() {
        for item in fs::read_dir(&dir).unwrap().flatten() {
            if item.path().is_dir() { stack.push(item.path()) } else {
                found.push(item.path().strip_prefix(root).unwrap().to_string_lossy().into_owned());
            }
        }
    }
    found.sort();
    found
}

#[test]
fn a_fetched_deck_keeps_its_same_origin_files_and_counts_what_it_left() {
    let lib = library("url-fetch");
    let base = serve(fixture());
    let (staged, _) = fetch(&lib, &format!("{base}/index.html"));
    let entry = PathBuf::from(staged["probe"]["entry"].as_str().unwrap());
    // Same-origin files, followed through <style> @import, CSS url() and a nested @import.
    assert_eq!(public_files(&entry), [
        "css/deck.css", "css/parts.css", "css/theme.css", "img/a.svg", "img/bg.svg", "img/bg2.svg", "img/dot.gif",
        "img/lead.svg", "img/nested.svg", "index.html",
    ]);
    assert_eq!(fs::read(entry.parent().unwrap().join("img/dot.gif")).unwrap(), fs::read(fixture().join("img/dot.gif")).unwrap(),
               "binary files arrive byte for byte");
    // Two remote references (the CDN image and the Google Fonts stylesheet), one rooted path,
    // one file the server does not have.
    assert_eq!(staged["skipped"], json!({"remote": 2, "outside": 1, "unsupported": 0, "failed": 1}));
    let warnings: Vec<&str> = staged["warnings"].as_array().unwrap().iter().map(|w| w.as_str().unwrap()).collect();
    assert!(warnings.iter().any(|w| w.starts_with("원격 리소스 2개는 가져오지 않았습니다")), "{warnings:?}");
    assert!(warnings.iter().any(|w| w.contains("img/missing.png (HTTP 404)")), "{warnings:?}");
    // The page keeps its remote references in the markup (the policy blocks them when shown),
    // its font link is dropped from the audience copy, and the policy is unchanged.
    let page = read(&entry);
    assert!(page.contains("https://cdn.example.com/remote.png") && page.contains("/rooted.svg"));
    assert!(!page.contains("fonts.googleapis.com"));
    assert!(page.contains(build::POLICY));
    // The staging folder is gone; nothing else was left in the library.
    assert_eq!(fs::read_dir(lib.root.join(".url-imports")).unwrap().count(), 0);
}

#[test]
fn a_fetched_copy_records_its_provenance_and_edits_in_place_but_never_writes_back() {
    let lib = library("url-provenance");
    let base = serve(fixture());
    let url = format!("{base}/index.html");
    let (staged, page) = fetch(&lib, &url);
    let probe = &staged["probe"];
    let text = String::from_utf8(page.clone()).unwrap();
    let deck = lib.commit_probe(probe["id"].as_str().unwrap(), probe["generation"].as_str().unwrap(), &rows(), &shown(&text)).unwrap();
    assert_eq!(deck["kind"], "html", "{}", deck["notice"]);
    assert_eq!(deck["editable"], true);
    assert_eq!(deck["origin"], "", "a fetched copy has no file to read again or write to");
    assert_eq!(deck["title"], "가져온 덱");
    let sha: String = Sha256::digest(&page).iter().map(|b| format!("{b:02x}")).collect();
    assert_eq!(deck["source"], json!({"url": url, "fetched_at": "2026-12-21T22:15:00Z", "etag": ETAG,
                                       "last_modified": MODIFIED, "page_sha256": sha}));
    let head: Value = serde_json::from_str(&read(&lib.root.join(deck["id"].as_str().unwrap()).join("head.json"))).unwrap();
    assert_eq!(head["origin_url"], url.as_str());
    assert_eq!(head["page_sha256"], sha.as_str());
    assert!(deck["notice"].as_str().unwrap().contains("HTML을 원본 그대로 열었습니다"), "{}", deck["notice"]);

    // A save keeps the fetched files and the references it could not bring along.
    let row = deck["slides"][0]["texts"].as_array().unwrap().iter().position(|t| t["text"] == "첫 장").unwrap();
    let saved = lib.save(&json!({"id": deck["id"], "generation": deck["generation"], "index": 0,
                                 "texts": [{"node": row, "text": "고친 첫 장", "was": "첫 장"}]})).unwrap();
    let entry = PathBuf::from(saved["entry"].as_str().unwrap());
    let edited = read(&entry);
    assert!(edited.contains("고친 첫 장") && edited.contains("https://cdn.example.com/remote.png"));
    assert!(public_files(&entry).contains(&"img/nested.svg".to_string()));
    assert_eq!(saved["source"]["url"], url.as_str(), "the provenance stays after a save");

    // No original file: writing back and reading again are refused with the reason.
    let write = lib.write_origin(&json!({"id": saved["id"], "generation": saved["generation"]}));
    assert_eq!(write.unwrap_err(), REMOTE_ORIGIN);
    assert_eq!(lib.reload(saved["id"].as_str().unwrap()).unwrap_err(), REMOTE_RELOAD);
}

#[test]
fn a_script_rendered_deck_opens_for_presenting_with_the_reason() {
    let lib = library("url-spa");
    let base = serve(fixture());
    let (staged, page) = fetch(&lib, &format!("{base}/index.html"));
    let probe = &staged["probe"];
    // WebKit showed only text the page's scripts made.
    let text = String::from_utf8(page).unwrap();
    let dynamic: Vec<Value> = shown(&text).as_array().unwrap().iter().map(|r| {
        let mut r = r.clone();
        r["dynamic"] = json!(true);
        r
    }).collect();
    let deck = lib.commit_probe(probe["id"].as_str().unwrap(), probe["generation"].as_str().unwrap(), &rows(), &Value::Array(dynamic)).unwrap();
    assert_eq!(deck["kind"], "foreign");
    assert_eq!(deck["editable"], false);
    assert!(deck["notice"].as_str().unwrap().contains("스크립트"), "{}", deck["notice"]);
    assert_eq!(deck["source"]["url"], format!("{base}/index.html").as_str());
}

#[test]
fn staging_is_private_and_bounded() {
    let lib = library("url-caps");
    let page = fs::read(fixture().join("index.html")).unwrap();
    let plan = lib.url_begin(&json!({"url": "https://example.com/deck/", "page": build::encode(&page)})).unwrap();
    let staging = plan["staging"].as_str().unwrap().to_string();
    let dir = lib.root.join(".url-imports").join(&staging);
    assert_eq!(fs::metadata(&dir).unwrap().permissions().mode() & 0o777, 0o700);
    assert_eq!(fs::metadata(lib.root.join(".url-imports")).unwrap().permissions().mode() & 0o777, 0o700);
    assert_eq!(plan["remote"], 2);
    assert_eq!(plan["outside"], 1);
    assert_eq!(plan["limits"]["file"], URL_FILE_LIMIT);
    let put = |path: &str, data: &[u8]| lib.url_put(&json!({"staging": staging, "path": path, "data": build::encode(data)}));
    put("img/a.svg", b"<svg/>").unwrap();
    assert_eq!(fs::metadata(dir.join("img")).unwrap().permissions().mode() & 0o777, 0o700);
    assert_eq!(fs::metadata(dir.join("img/a.svg")).unwrap().permissions().mode() & 0o777, 0o600);
    // One file over the size cap is refused and not written.
    let err = put("img/big.png", &vec![0u8; URL_FILE_LIMIT + 1]).unwrap_err();
    assert!(err.contains("너무 큽니다"), "{err}");
    assert!(!dir.join("img/big.png").exists());
    // Paths the bundle would not carry, the page itself and a second copy are refused.
    for bad in ["../x.png", "/etc/passwd.png", "img/.hidden.png", "notes.txt", "index.html"] {
        assert!(put(bad, b"x").is_err(), "{bad}");
    }
    // The same file again is fine; a different one under a taken name is reported, not stored.
    assert_eq!(put("img/a.svg", b"<svg/>").unwrap(), json!(true));
    assert_eq!(put("img/a.svg", b"<svg id=\"2\"/>").unwrap(), json!(false));
    assert_eq!(fs::read(dir.join("img/a.svg")).unwrap(), b"<svg/>");
    // The count cap.
    for k in 1..URL_FILES {
        put(&format!("many/{k}.png"), b"x").unwrap();
    }
    let err = put("many/last.png", b"x").unwrap_err();
    assert!(err.contains(&format!("최대 {URL_FILES}개")), "{err}");
    // Discarding removes the folder; no working copy was made.
    lib.url_discard(&staging).unwrap();
    assert!(!dir.exists());
    assert_eq!(lib.recent().unwrap(), json!([]));
}

#[test]
fn a_fetched_copy_runs_on_an_origin_of_its_own() {
    let lib = library("url-origin");
    let site = serve(fixture());
    let url = format!("{site}/index.html");
    let origin = |address: &str| address.splitn(4, '/').take(3).collect::<Vec<_>>().join("/");
    let path = |address: &str| address.splitn(4, '/').nth(3).unwrap().to_string();
    let address = |entry: &Value| server::address(lib.root.clone(), Path::new(entry.as_str().unwrap())).unwrap();

    let local = lib.import_path(&example()).unwrap();
    let local = address(&local["entry"]);
    // The page's scripts first run while the app looks for slides, before the copy is committed.
    let (first, page) = fetch(&lib, &url);
    let probe = address(&first["probe"]["entry"]);
    let (second, _) = fetch(&lib, &url);
    let other = address(&second["probe"]["entry"]);
    assert!(origin(&probe) != origin(&local) && origin(&other) != origin(&local) && origin(&probe) != origin(&other));

    let text = String::from_utf8(page).unwrap();
    let id = first["probe"]["id"].as_str().unwrap();
    let deck = lib.commit_probe(id, first["probe"]["generation"].as_str().unwrap(), &rows(), &shown(&text)).unwrap();
    let copy = address(&deck["entry"]);
    assert_eq!(origin(&copy), origin(&probe), "one server per copy");
    for own in [&local, &copy, &other] {
        assert_eq!(get(own).0, 200, "{own}");
    }
    // Knowing another deck's whole path is not enough: each server answers only for its own.
    let below = |address: &str| path(address).split_once('/').unwrap().1.to_string();
    let base = |address: &str| format!("{}/{}", origin(address), path(address).split_once('/').unwrap().0);
    for (from, to) in [(&copy, &local), (&copy, &other), (&other, &copy), (&local, &copy), (&local, &other)] {
        assert_eq!(get(&format!("{}/{}", base(from), below(to))).0, 404, "{from} reads {to}");
    }
    // The policy also arrives as a header, ahead of any script in the page; it is the same policy.
    assert_eq!(get(&copy).1.get("content-security-policy").map(String::as_str), Some(build::POLICY));
    assert_eq!(get(&local).1.get("content-security-policy"), None);
    // A server started for every deck does not serve a fetched copy either.
    let all = Server::start(lib.root.clone()).unwrap();
    assert_eq!(get(&all.address(Path::new(deck["entry"].as_str().unwrap())).unwrap()).0, 404);
}

#[test]
fn a_slow_import_outlives_the_cleanup_and_a_refused_path_leaves_nothing() {
    let lib = library("url-slow");
    let page = build::encode(b"<html><body><div class=\"slide\"><img src=\"img/a.svg\"></div></body></html>");
    let begin = || {
        let plan = lib.url_begin(&json!({"url": "https://example.com/deck/", "page": page})).unwrap();
        lib.root.join(".url-imports").join(plan["staging"].as_str().unwrap())
    };
    let age = |dir: &Path| {
        let old = std::time::SystemTime::now() - std::time::Duration::from_secs(2 * 3600);
        fs::File::open(dir).unwrap().set_modified(old).unwrap();
    };
    let put = |dir: &Path, path: &str| lib.url_put(&json!({
        "staging": dir.file_name().unwrap().to_str().unwrap(), "path": path, "data": build::encode(b"<svg/>")}));
    let (slow, abandoned) = (begin(), begin());
    // A file in a folder that already exists does not change the staging folder's own time.
    put(&slow, "img/a.svg").unwrap();
    age(&slow);
    age(&abandoned);
    put(&slow, "img/b.svg").unwrap();
    begin();
    assert!(slow.join("img/b.svg").is_file(), "an import that is still fetching is kept");
    assert!(!abandoned.exists(), "one that stopped over an hour ago is removed");

    // A path that leaves the staging folder through a link is refused before a folder is made.
    let outside = temp_dir("url-slow-outside");
    fs::create_dir_all(&outside).unwrap();
    std::os::unix::fs::symlink(&outside, slow.join("link")).unwrap();
    assert!(put(&slow, "link/deep/a.svg").is_err());
    assert_eq!(fs::read_dir(&outside).unwrap().count(), 0);
}

#[test]
fn an_import_in_a_comment_or_a_script_is_not_fetched() {
    let lib = library("url-comment");
    let page = br#"<html><head><!-- <style>@import "old.css";</style> --><script>var s = '<style>@import "js.css";</style>';</script>
<style>/* @import "off.css"; */ @import "new.css";</style></head><body><div class="slide">x</div></body></html>"#;
    let plan = lib.url_begin(&json!({"url": "https://example.com/deck/", "page": build::encode(page)})).unwrap();
    assert_eq!(plan["fetch"], json!(["new.css"]));
}

#[test]
fn a_skipped_reference_is_counted_under_its_real_reason() {
    let lib = library("url-reasons");
    let page = br#"<html><body><div class="slide"><img src="../up.png"><img src="a/../../up2.png"><img src="/root.png">
<img src=".hidden/a.png"><img src="a/b.tiff"><img src="a/../ok.png"></div></body></html>"#;
    let plan = lib.url_begin(&json!({"url": "https://example.com/deck/", "page": build::encode(page)})).unwrap();
    assert_eq!(plan["fetch"], json!(["ok.png"]));
    assert_eq!(plan["outside"], 3, "above or at the site root");
    let staged = lib.import_url(&json!({"staging": plan["staging"], "url": "https://example.com/deck/"})).unwrap();
    assert_eq!(staged["skipped"], json!({"remote": 0, "outside": 3, "unsupported": 2, "failed": 1}));
}

#[test]
fn only_allowed_addresses_and_foreign_pages_are_staged() {
    let lib = library("url-refuse");
    let page = build::encode(b"<html><body><div class=\"slide\">x</div></body></html>");
    for bad in ["http://example.com/deck.html", "ftp://example.com/x.html", "file:///tmp/x.html", "https:///x"] {
        assert!(lib.url_begin(&json!({"url": bad, "page": page})).is_err(), "{bad}");
    }
    assert!(lib.url_begin(&json!({"url": "http://127.0.0.1:8080/deck.html", "page": page})).is_ok());
    assert!(lib.url_begin(&json!({"url": "http://localhost/deck.html", "page": page})).is_ok());
    let remarp = build::encode(br#"<html><head><meta name="generator" content="remarp"></head><body></body></html>"#);
    let err = lib.url_begin(&json!({"url": "https://example.com/r.html", "page": remarp})).unwrap_err();
    assert!(err.contains("Remarp"), "{err}");
    assert!(lib.url_begin(&json!({"url": "https://example.com/big.html", "page": build::encode(&vec![b' '; URL_FILE_LIMIT + 1])})).is_err());
    assert!(lib.url_put(&json!({"staging": "../../etc", "path": "a.png", "data": ""})).is_err());
    assert!(lib.import_url(&json!({"staging": "0123456789abcdef0123456789abcdef", "url": "https://example.com/"})).is_err());
}

#[test]
fn a_local_page_with_a_remote_reference_is_still_refused() {
    // The lenient packaging is only for fetched copies: a local import keeps its strict rule.
    let lib = library("url-strict");
    let dir = temp_dir("url-strict-page");
    copy_dir(&fixture(), &dir);
    let err = lib.import_path(&dir.join("index.html")).unwrap_err();
    assert!(err.contains("https://cdn.example.com/remote.png") || err.contains("/rooted.svg"), "{err}");
}

fn copy_dir(from: &Path, to: &Path) {
    fs::create_dir_all(to).unwrap();
    for item in fs::read_dir(from).unwrap().flatten() {
        let target = to.join(item.file_name());
        if item.path().is_dir() { copy_dir(&item.path(), &target) } else { fs::copy(item.path(), target).unwrap(); }
    }
}
