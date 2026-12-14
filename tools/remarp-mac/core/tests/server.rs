//! The loopback deck server: real origin for ES modules, nothing outside a generation's public files.
mod common;
use std::io::{Read, Write};
use std::net::TcpStream;
use std::path::Path;

use common::*;
use remarp_core::server::Server;

fn get(port: u16, path: &str, host: &str) -> (u16, String, String) {
    let mut stream = TcpStream::connect(("127.0.0.1", port)).unwrap();
    write!(stream, "GET {path} HTTP/1.1\r\nHost: {host}\r\nConnection: close\r\n\r\n").unwrap();
    let mut raw = Vec::new();
    stream.read_to_end(&mut raw).unwrap();
    let text = String::from_utf8_lossy(&raw).into_owned();
    let status = text.split_whitespace().nth(1).and_then(|s| s.parse().ok()).unwrap_or(0);
    let (head, body) = text.split_once("\r\n\r\n").unwrap_or((&text, ""));
    (status, head.to_string(), body.to_string())
}

#[test]
fn serves_a_generation_and_nothing_else() {
    let lib = library("server");
    let deck = lib.import_path(&example()).unwrap();
    let server = Server::start(lib.root.clone()).unwrap();
    assert!(server.base.starts_with("http://127.0.0.1:"));
    let nonce = server.base.rsplit('/').next().unwrap().to_string();
    assert_eq!(nonce.len(), 48);
    let address = server.address(Path::new(deck["entry"].as_str().unwrap())).unwrap();
    let path = address.trim_start_matches(&format!("http://127.0.0.1:{}", server.port));
    let host = format!("127.0.0.1:{}", server.port);

    let (status, head, body) = get(server.port, path, &host);
    assert_eq!(status, 200);
    assert!(head.to_ascii_lowercase().contains("content-type: text/html"));
    assert!(body.contains("<html"));
    let script = path.replace("index.html", "common/slide-framework.js");
    let (status, head, _) = get(server.port, &script, &host);
    assert_eq!(status, 200);
    assert!(head.to_ascii_lowercase().contains("content-type: text/javascript"));

    let generation = deck["generation"].as_str().unwrap();
    for bad in [
        path.replace(&nonce, &"0".repeat(48)),
        path.replace("index.html", "../data.json"),
        path.replace("index.html", "%2e%2e/data.json"),
        path.replace("index.html", ".hidden"),
        path.replace(generation, "not-a-generation"),
    ] {
        assert_eq!(get(server.port, &bad, &host).0, 404, "{bad}");
    }
    assert_eq!(get(server.port, path, "localhost").0, 403);
}

#[test]
fn a_client_that_stalls_is_disconnected() {
    let lib = library("server-stall");
    let server = Server::start(lib.root.clone()).unwrap();
    let mut stream = TcpStream::connect(("127.0.0.1", server.port)).unwrap();
    stream.set_read_timeout(Some(std::time::Duration::from_secs(30))).unwrap();
    write!(stream, "GET / HTTP/1.1\r\n").unwrap(); // and never finish the headers
    let start = std::time::Instant::now();
    let mut rest = Vec::new();
    let _ = stream.read_to_end(&mut rest);
    assert!(start.elapsed() < std::time::Duration::from_secs(20), "held for {:?}", start.elapsed());
}
