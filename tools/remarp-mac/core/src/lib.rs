//! Core of the Remarp Mac app. Swift calls `remarp_call` with a JSON request and frees the
//! JSON reply with `remarp_free`. Replies are `{"ok": true, "result": …}` or
//! `{"ok": false, "error": "…"}`; a panic inside an operation becomes an error reply.
use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::Once;

use serde_json::{json, Value};

pub mod agents;
pub mod assist;
pub mod build;
pub mod filemeta;
pub mod htmldeck;
pub mod htmledit;
pub mod htmlpage;
pub mod library;
pub mod python;
pub mod server;

/// Run one operation and encode its outcome as a reply, catching panics.
pub fn guarded<F: FnOnce() -> Result<Value, String>>(operation: F) -> String {
    let reply = match catch_unwind(AssertUnwindSafe(operation)) {
        Ok(Ok(result)) => json!({"ok": true, "result": result}),
        Ok(Err(error)) => json!({"ok": false, "error": error}),
        Err(payload) => {
            let message = payload
                .downcast_ref::<&str>()
                .map(|s| s.to_string())
                .or_else(|| payload.downcast_ref::<String>().cloned())
                .unwrap_or_else(|| "알 수 없는 오류".to_string());
            json!({"ok": false, "error": format!("내부 오류: {message}")})
        }
    };
    reply.to_string()
}

/// Safe entry point: a JSON request in, a JSON reply out.
pub fn call(request: &str) -> String {
    guarded(|| {
        let request: Value = serde_json::from_str(request).map_err(|e| format!("잘못된 요청입니다: {e}"))?;
        dispatch(&request)
    })
}

fn dispatch(request: &Value) -> Result<Value, String> {
    let text = |key: &str| request[key].as_str().unwrap_or("").to_string();
    match request["op"].as_str().unwrap_or("") {
        "ping" => Ok(json!("pong")),
        "recent" => library::Library::from_env().recent(),
        "canonical_origin" => {
            let path = std::fs::canonicalize(text("path")).map_err(|_| "작업본 원본을 찾을 수 없습니다.")?;
            Ok(json!(path.to_string_lossy()))
        }
        "import" => library::Library::from_env().import_path(std::path::Path::new(&text("path"))),
        "rebuild" => library::Library::from_env().rebuild(request),
        "open" => library::Library::from_env().open(&text("id")),
        "reload" => library::Library::from_env().reload(&text("id")),
        "save" => library::Library::from_env().save(request),
        "set_hidden" => library::Library::from_env().set_hidden(request),
        "write_origin" => library::Library::from_env().write_origin(request),
        "write_copy" => library::Library::from_env().write_copy(request),
        "delete" => library::Library::from_env().delete(&text("id")),
        "rename" => library::Library::from_env().rename(&text("id"), &text("name")),
        "read_html" => htmldeck::read_html(&text("text")),
        "publish_check" => library::Library::from_env().publish_check(request),
        "commit_probe" => library::Library::from_env().commit_probe(&text("id"), &text("generation"), &request["slides"], &request["texts"]),
        "import_url_begin" => library::Library::from_env().url_begin(request),
        "import_url_put" => library::Library::from_env().url_put(request),
        "import_url_plan" => library::Library::from_env().url_plan(request),
        "import_url" => library::Library::from_env().import_url(request),
        "import_url_discard" => library::Library::from_env().url_discard(&text("staging")),
        "discard_probe" => library::Library::from_env().discard_probe(&text("id"), &text("generation")),
        "cover_references" => Ok(json!(build::cover_references(&text("path"), &text("text"), request["index"] == true)?)),
        "clean_viewers" => {
            library::Library::from_env().clean_viewers();
            Ok(Value::Null)
        }
        "viewer_root" => {
            let server = library::Library::from_env().viewer_server()?;
            Ok(json!({"root": server.root, "base": server.base}))
        }
        "serve" => Ok(json!(server::shared(library::Library::from_env().root)?.base)),
        "address" => Ok(json!(server::address(library::Library::from_env().root, std::path::Path::new(&text("entry")))?)),
        "agent" => {
            let slide = request.get("text").or(request.get("body")).and_then(Value::as_str).unwrap_or("");
            agents::suggest(&text("provider"), &text("executable"), &text("model"), &text("instruction"), slide, &text("target")).map(Value::from)
        }
        "animate" => {
            let app_dir = library::Library::from_env().compile_py.parent().map(std::path::Path::to_path_buf).unwrap_or_default();
            agents::animate(&agents::AnimateRequest::from_value(request), &app_dir)
        }
        "presentationAssist" => {
            let app_dir = library::Library::from_env().compile_py.parent().map(std::path::Path::to_path_buf).unwrap_or_default();
            assist::presentation_assist(request, &app_dir)
        }
        "handoff" => agents::handoff(
            &text("origin"), &text("file"), request["index"].as_u64().unwrap_or(0) as usize,
            &text("title"), &text("label"), &text("instruction"),
        ),
        op => Err(format!("알 수 없는 명령입니다: {op}")),
    }
}

/// Ignore SIGPIPE in the host process. Rust binaries do this at startup, but this library is
/// linked into the Swift app, so a write to a child's closed stdin pipe would otherwise kill it.
fn ignore_sigpipe() {
    static ONCE: Once = Once::new();
    // SAFETY: setting a signal disposition to SIG_IGN has no handler code and no shared state.
    ONCE.call_once(|| unsafe {
        libc::signal(libc::SIGPIPE, libc::SIG_IGN);
    });
}

/// C entry point. The caller owns the returned string and must pass it to `remarp_free`.
#[no_mangle]
pub extern "C" fn remarp_call(request: *const c_char) -> *mut c_char {
    ignore_sigpipe();
    let text = if request.is_null() {
        String::new()
    } else {
        // SAFETY: the caller passes a NUL-terminated string that outlives this call.
        unsafe { CStr::from_ptr(request) }.to_string_lossy().into_owned()
    };
    let reply = call(&text);
    CString::new(reply)
        .unwrap_or_else(|_| CString::new(r#"{"ok":false,"error":"응답에 NUL 문자가 있습니다."}"#).unwrap())
        .into_raw()
}

/// Free a reply returned by `remarp_call`.
#[no_mangle]
pub extern "C" fn remarp_free(reply: *mut c_char) {
    if !reply.is_null() {
        // SAFETY: `reply` came from `CString::into_raw` in `remarp_call` and is freed once.
        unsafe { drop(CString::from_raw(reply)) };
    }
}
