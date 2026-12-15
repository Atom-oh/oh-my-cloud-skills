//! The macOS metadata a file carries besides its bytes: extended attributes (quarantine, Finder
//! tags and any other) and the access control list. Replacing a file by renaming a new one over it
//! would drop both, so the replacement copies them first and checks that they arrived.
use std::collections::{BTreeMap, BTreeSet};
use std::ffi::{CStr, CString};
use std::os::raw::{c_char, c_int, c_void};
use std::os::unix::ffi::OsStrExt;
use std::path::Path;

/// `ACL_TYPE_EXTENDED` from `<sys/acl.h>`: the only ACL type macOS uses.
const ACL_TYPE_EXTENDED: c_int = 0x0000_0100;

extern "C" {
    fn acl_get_file(path: *const c_char, kind: c_int) -> *mut c_void;
    fn acl_to_text(acl: *mut c_void, len: *mut isize) -> *mut c_char;
    fn acl_free(object: *mut c_void) -> c_int;
    fn acl_init(count: c_int) -> *mut c_void;
    fn acl_set_file(path: *const c_char, kind: c_int, acl: *mut c_void) -> c_int;
}

/// Remove a file's ACL (for a temporary copy that took the original's, so it can be removed).
pub fn clear_acl(path: &Path) -> Result<(), String> {
    let p = c_path(path)?;
    // SAFETY: an empty ACL from acl_init is set on a NUL-terminated path, then freed.
    unsafe {
        let empty = acl_init(0);
        if empty.is_null() {
            return Err(last_error());
        }
        let rc = acl_set_file(p.as_ptr(), ACL_TYPE_EXTENDED, empty);
        acl_free(empty);
        if rc != 0 {
            return Err(last_error());
        }
    }
    Ok(())
}

/// Attributes the system keeps for itself: provenance it adds to files a process creates, and the
/// sandbox access list (`com.apple.macl`) an open panel grants. A copy neither writes nor matches them.
const SYSTEM_ADDED: [&str; 2] = ["com.apple.provenance", "com.apple.macl"];

/// Whether the system, not the owner, keeps this attribute: `SYSTEM_ADDED`, or one the system
/// stamped on the new file by itself (`managed`). A protected attribute is always the owner's,
/// even when the system also stamped it on the new file.
fn system_kept(name: &str, managed: &BTreeSet<String>) -> bool {
    !protected(name) && (SYSTEM_ADDED.contains(&name) || managed.contains(name))
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Metadata {
    pub xattrs: BTreeMap<String, Vec<u8>>,
    /// The ACL in its text form, or None when the file has none.
    pub acl: Option<String>,
}

fn c_path(path: &Path) -> Result<CString, String> {
    CString::new(path.as_os_str().as_bytes()).map_err(|_| "파일 경로를 확인하세요.".to_string())
}

fn last_error() -> String {
    std::io::Error::last_os_error().to_string()
}

/// Read a file's extended attributes and ACL (without following a symlink).
pub fn read(path: &Path) -> Result<Metadata, String> {
    let p = c_path(path)?;
    let mut meta = Metadata::default();
    // SAFETY: `p` is NUL-terminated; a null buffer with size 0 asks for the needed size.
    let size = unsafe { libc::listxattr(p.as_ptr(), std::ptr::null_mut(), 0, libc::XATTR_NOFOLLOW) };
    if size < 0 {
        return Err(format!("확장 속성을 읽지 못했습니다: {}", last_error()));
    }
    let mut names = vec![0u8; size as usize];
    if size > 0 {
        // SAFETY: `names` has `size` writable bytes.
        let got = unsafe { libc::listxattr(p.as_ptr(), names.as_mut_ptr() as *mut c_char, names.len(), libc::XATTR_NOFOLLOW) };
        if got < 0 {
            return Err(format!("확장 속성을 읽지 못했습니다: {}", last_error()));
        }
        names.truncate(got as usize);
    }
    for name in names.split(|b| *b == 0).filter(|n| !n.is_empty()) {
        let c_name = CString::new(name).map_err(|_| "확장 속성 이름을 확인하세요.".to_string())?;
        // SAFETY: as above, first the size, then into a buffer of that size.
        let len = unsafe { libc::getxattr(p.as_ptr(), c_name.as_ptr(), std::ptr::null_mut(), 0, 0, libc::XATTR_NOFOLLOW) };
        if len < 0 {
            return Err(format!("확장 속성을 읽지 못했습니다: {}", last_error()));
        }
        let mut value = vec![0u8; len as usize];
        if len > 0 {
            let got = unsafe {
                libc::getxattr(p.as_ptr(), c_name.as_ptr(), value.as_mut_ptr() as *mut c_void, value.len(), 0, libc::XATTR_NOFOLLOW)
            };
            if got < 0 {
                return Err(format!("확장 속성을 읽지 못했습니다: {}", last_error()));
            }
            value.truncate(got as usize);
        }
        meta.xattrs.insert(String::from_utf8_lossy(name).into_owned(), value);
    }
    // SAFETY: acl_get_file returns an ACL we free, or null with errno set. Only "no ACL" (ENOENT,
    // or ENOATTR on some file systems) means none; any other error means it could not be read.
    let acl = unsafe { acl_get_file(p.as_ptr(), ACL_TYPE_EXTENDED) };
    if acl.is_null() {
        let error = std::io::Error::last_os_error();
        if !matches!(error.raw_os_error(), Some(libc::ENOENT) | Some(libc::ENOATTR)) {
            return Err(format!("접근 제어 목록(ACL)을 읽지 못했습니다: {error}"));
        }
    } else {
        let mut len: isize = 0;
        let text = unsafe { acl_to_text(acl, &mut len) };
        if text.is_null() {
            unsafe { acl_free(acl) };
            return Err("접근 제어 목록(ACL)을 읽지 못했습니다.".into());
        }
        meta.acl = Some(unsafe { CStr::from_ptr(text) }.to_string_lossy().into_owned());
        unsafe {
            acl_free(text as *mut c_void);
            acl_free(acl);
        }
    }
    Ok(meta)
}

/// Copy the ACL (with `copyfile`) and the owner's extended attributes of `from` onto `to`.
/// Attributes are written byte for byte with `setxattr`: `copyfile` rewrites a quarantine value
/// (its flags, time and agent) instead of keeping it. Attributes the system keeps for itself (see
/// [`system_kept`]) are not written: the kernel may refuse them, and they are the system's record.
pub fn copy(from: &Path, to: &Path, managed: &BTreeSet<String>) -> Result<(), String> {
    let (a, b) = (c_path(from)?, c_path(to)?);
    // The ACL first: copyfile also rewrites the quarantine value, which the loop below then
    // writes back byte for byte.
    // SAFETY: both paths are NUL-terminated; a null state is allowed.
    let rc = unsafe { libc::copyfile(a.as_ptr(), b.as_ptr(), std::ptr::null_mut(), libc::COPYFILE_ACL) };
    if rc != 0 {
        return Err(format!("접근 제어 목록(ACL)을 복사하지 못했습니다: {}", last_error()));
    }
    for (name, value) in read(from)?.xattrs.into_iter().filter(|(n, _)| !system_kept(n, managed)) {
        let c_name = CString::new(name.as_str()).map_err(|_| "확장 속성 이름을 확인하세요.".to_string())?;
        // SAFETY: the path and name are NUL-terminated and `value` is readable for its length.
        let rc = unsafe {
            libc::setxattr(b.as_ptr(), c_name.as_ptr(), value.as_ptr() as *const c_void, value.len(), 0, libc::XATTR_NOFOLLOW)
        };
        if rc != 0 {
            return Err(format!("확장 속성 {name}을(를) 복사하지 못했습니다: {}", last_error()));
        }
    }
    Ok(())
}

/// Attributes that carry the owner's meaning (download quarantine, Finder tags and other
/// Spotlight metadata, Finder info, resource forks, text encoding): they must arrive unchanged.
pub fn protected(name: &str) -> bool {
    name == "com.apple.quarantine" || name.starts_with("com.apple.metadata:") || name == "com.apple.FinderInfo"
        || name == "com.apple.ResourceFork" || name == "com.apple.TextEncoding"
}

/// Whether `copy` carries what `original` had. Every attribute must be there; a protected one
/// with the same value, and the ACL the same. `managed` names attributes the system stamped on
/// the new file by itself (such as provenance); they are neither compared nor reported. Another
/// attribute whose value the system rewrote after it was copied (a security agent's file id, for
/// example), or that the system added, is returned by name: it is the system's record of this
/// file, not the owner's metadata.
pub fn same(original: &Metadata, copy: &Metadata, managed: &BTreeSet<String>) -> Result<Vec<String>, String> {
    let managed = |name: &str| system_kept(name, managed);
    let mut rewritten = Vec::new();
    for (name, value) in original.xattrs.iter().filter(|(n, _)| !managed(n)) {
        match copy.xattrs.get(name) {
            None => return Err(format!("확장 속성 {name}을(를) 보존하지 못했습니다.")),
            Some(v) if v != value && protected(name) => return Err(format!("확장 속성 {name}을(를) 보존하지 못했습니다.")),
            Some(v) if v != value => rewritten.push(name.clone()),
            Some(_) => {}
        }
    }
    for extra in copy.xattrs.keys().filter(|n| !original.xattrs.contains_key(*n) && !managed(n)) {
        if protected(extra) {
            return Err(format!("원본에 없던 확장 속성 {extra}이(가) 생깁니다."));
        }
        rewritten.push(extra.clone());
    }
    if original.acl != copy.acl {
        return Err("접근 제어 목록(ACL)을 보존하지 못했습니다.".into());
    }
    Ok(rewritten)
}

/// The owner, group and BSD flags (`chflags`) of a file.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Owner {
    pub uid: u32,
    pub gid: u32,
    pub flags: u32,
}

/// Flags the file system keeps for itself (transparent compression, document tracking): a new file
/// gets its own, so they are neither copied nor compared.
const SYSTEM_FLAGS: u32 = libc::UF_COMPRESSED | libc::UF_TRACKED;
/// Flags that lock a file against change. The app never clears them, so a locked original is not
/// replaced.
const LOCK_FLAGS: u32 = libc::UF_IMMUTABLE | libc::UF_APPEND | libc::SF_IMMUTABLE | libc::SF_APPEND;

pub fn owner(path: &Path) -> Result<Owner, String> {
    use std::os::macos::fs::MetadataExt;
    let meta = std::fs::symlink_metadata(path).map_err(|e| format!("파일 정보를 읽지 못했습니다: {e}"))?;
    Ok(Owner { uid: meta.st_uid(), gid: meta.st_gid(), flags: meta.st_flags() })
}

/// Why `original`'s owner and flags cannot be carried onto a new file, if they cannot. `uid` is
/// the owner a file newly made beside the original gets, so a volume that ignores ownership
/// reports both the same way. Refused: another owner (changing it needs administrator rights,
/// which the app never asks for), a locked file (the app never unlocks it), or a flag only the
/// system can set.
pub fn owner_refusal(original: &Owner, uid: u32) -> Option<String> {
    if original.uid != uid {
        return Some(format!("원본 HTML의 소유자(uid {})가 이 폴더에 새로 만든 파일의 소유자(uid {uid})와 다릅니다. 소유자를 바꾸려면 관리자 권한이 필요하므로 쓰지 않았습니다.", original.uid));
    }
    if original.flags & LOCK_FLAGS != 0 {
        return Some("원본 HTML이 잠겨 있습니다(변경 불가 또는 추가 전용 플래그). 앱은 잠금을 풀지 않으므로 쓰지 않았습니다.".into());
    }
    let system = original.flags & !libc::UF_SETTABLE & !SYSTEM_FLAGS;
    if system != 0 {
        return Some(format!("원본 HTML에 시스템만 설정할 수 있는 플래그(0x{system:x})가 있어 보존할 수 없으므로 쓰지 않았습니다."));
    }
    None
}

/// Give `to` the group and user-settable flags of `original` (the owner must already match, see
/// [`owner_refusal`]), then check that they arrived.
pub fn copy_owner(original: &Owner, to: &Path) -> Result<(), String> {
    let p = c_path(to)?;
    let now = owner(to)?;
    if now.gid != original.gid {
        // SAFETY: a NUL-terminated path; uid -1 leaves the owner as it is.
        if unsafe { libc::chown(p.as_ptr(), u32::MAX, original.gid) } != 0 {
            return Err(format!("원본 HTML의 그룹(gid {})을 보존하지 못했습니다: {}", original.gid, last_error()));
        }
    }
    let flags = original.flags & libc::UF_SETTABLE & !SYSTEM_FLAGS;
    if (now.flags & !SYSTEM_FLAGS) != flags {
        // SAFETY: a NUL-terminated path; the flags are ones the owner may set.
        // Only the owner's user flags are set; a system bit already on the new file (compressed,
        // tracked) is not reapplied, which the system may do itself, and the comparison masks them.
        if unsafe { libc::chflags(p.as_ptr(), flags) } != 0 {
            return Err(format!("원본 HTML의 파일 플래그를 보존하지 못했습니다: {}", last_error()));
        }
    }
    same_owner(original, &owner(to)?)
}

/// Whether `now` has the owner, group and flags of `original` (system-kept flags aside).
pub fn same_owner(original: &Owner, now: &Owner) -> Result<(), String> {
    if (original.uid, original.gid) != (now.uid, now.gid) {
        return Err("원본 HTML의 소유자나 그룹을 보존하지 못했습니다.".into());
    }
    if original.flags & !SYSTEM_FLAGS != now.flags & !SYSTEM_FLAGS {
        return Err("원본 HTML의 파일 플래그(숨김 등)를 보존하지 못했습니다.".into());
    }
    Ok(())
}

/// The effective user id of this process.
pub fn euid() -> u32 {
    // SAFETY: geteuid has no preconditions.
    unsafe { libc::geteuid() }
}
