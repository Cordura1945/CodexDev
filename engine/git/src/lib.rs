//! Git for CodexDEV, on libgit2: the functions behind the app's Git view (`ops`) and a `git` command for
//! Codex and the terminal (`cli`). iOS cannot start a separate git program, so this runs inside the app.
mod cli;
mod http;
mod ops;

#[cfg(target_vendor = "apple")]
use std::ffi::c_int;
use std::ffi::{c_char, CStr, CString};
#[cfg(target_vendor = "apple")]
use std::io::Write;
use std::path::Path;
use std::sync::Mutex;

pub use cli::run as run_command;
pub use ops::call;

#[derive(Clone, Default)]
pub struct Credentials {
    pub host: String,
    pub user: String,
    pub token: String,
    /// Whether the `git` command may use them, or only the app's own Git view.
    pub commands: bool,
}

static CREDENTIALS: Mutex<Vec<Credentials>> = Mutex::new(Vec::new());

pub fn set_credentials(new: Vec<Credentials>) {
    *CREDENTIALS.lock().unwrap_or_else(|e| e.into_inner()) = new;
}

/// Only for exactly this host over https, so that a repository's remote cannot collect a token.
/// (Plain http only to this device itself, for the tests.)
pub(crate) fn credentials(url: &str, command: bool) -> Result<Credentials, String> {
    let local = url.strip_prefix("http://").filter(|r| r.starts_with("127.0.0.1:"));
    let rest = url.strip_prefix("https://").or(local).ok_or("Zugangsdaten werden nur über https gesendet.")?;
    let authority = rest.split('/').next().unwrap_or("");
    let host = authority.rsplit('@').next().unwrap_or("");
    let all = CREDENTIALS.lock().unwrap_or_else(|e| e.into_inner());
    match all.iter().find(|c| c.host.eq_ignore_ascii_case(host)) {
        Some(c) if command && !c.commands => Err(format!(
            "authentication required: the user has not allowed commands to use the sign-in for {host}; ask the user to push or pull in the app's Git view"
        )),
        Some(c) => Ok(c.clone()),
        None => Err(format!("authentication required: no sign-in for {host}")),
    }
}

/// `home` holds .gitconfig. Call once before anything else.
pub fn prepare(home: &Path) {
    http::install();
    unsafe {
        let _ = git2::opts::set_search_path(git2::ConfigLevel::Global, home);
        let _ = git2::opts::set_search_path(git2::ConfigLevel::XDG, home.join(".config/git"));
        let _ = git2::opts::set_search_path(git2::ConfigLevel::System, "/nonexistent");
        // Everything in the app's own container belongs to the user, whatever uid iOS reports for it.
        let _ = git2::opts::set_verify_owner_validation(false);
    }
}

// MARK: C interface

unsafe fn string(p: *const c_char) -> String {
    if p.is_null() { String::new() } else { CStr::from_ptr(p).to_string_lossy().into_owned() }
}

/// # Safety
/// `home` is a C string.
#[no_mangle]
pub unsafe extern "C" fn codexdev_git_prepare(home: *const c_char) {
    prepare(Path::new(&string(home)));
}

/// One operation for the Git view. `request` is a JSON object with `op`; the answer is JSON with either `ok` or `error`.
/// # Safety
/// Both are C strings; the result is released with `codexdev_git_free`.
#[no_mangle]
pub unsafe extern "C" fn codexdev_git_call(folder: *const c_char, request: *const c_char) -> *mut c_char {
    let (folder, request) = (string(folder), string(request));
    let answer = std::panic::catch_unwind(|| match serde_json::from_str(&request) {
        Ok(value) => match call(Path::new(&folder), &value) {
            Ok(ok) => serde_json::json!({ "ok": ok }),
            Err(error) => serde_json::json!({ "error": error }),
        },
        Err(error) => serde_json::json!({ "error": error.to_string() }),
    })
    .unwrap_or_else(|_| serde_json::json!({ "error": "Git ist intern fehlgeschlagen." }));
    CString::new(answer.to_string()).unwrap_or_default().into_raw()
}

/// # Safety
/// `p` came from `codexdev_git_call`.
#[no_mangle]
pub unsafe extern "C" fn codexdev_git_free(p: *mut c_char) {
    if !p.is_null() { drop(CString::from_raw(p)) }
}

/// Replaces all sign-ins. `json`: [{"host","user","token","commands"}]. Kept in memory only.
/// # Safety
/// `json` is a C string.
#[no_mangle]
pub unsafe extern "C" fn codexdev_git_set_credentials(json: *const c_char) {
    let value: serde_json::Value = serde_json::from_str(&string(json)).unwrap_or_default();
    let text = |v: &serde_json::Value, k: &str| v[k].as_str().unwrap_or("").to_string();
    set_credentials(value.as_array().map(|all| all.iter().map(|v| Credentials {
        host: text(v, "host"), user: text(v, "user"), token: text(v, "token"), commands: v["commands"].as_bool().unwrap_or(false),
    }).collect()).unwrap_or_default());
}

extern "C" {
    /// The command's own output streams, from the host (GitHost.m): descriptor 1 or 2. Negative when nobody reads any more.
    #[cfg(target_vendor = "apple")]
    fn codexdev_git_write(stream: c_int, bytes: *const u8, length: usize) -> c_int;
}

#[cfg(target_vendor = "apple")]
struct HostStream(c_int);
#[cfg(target_vendor = "apple")]
impl Write for HostStream {
    fn write(&mut self, data: &[u8]) -> std::io::Result<usize> {
        if unsafe { codexdev_git_write(self.0, data.as_ptr(), data.len()) } < 0 { return Err(std::io::ErrorKind::BrokenPipe.into()) }
        Ok(data.len())
    }
    fn flush(&mut self) -> std::io::Result<()> { Ok(()) }
}

/// The `git` command as ios_system calls it, in the current directory.
/// # Safety
/// Standard main arguments.
#[cfg(target_vendor = "apple")]
#[no_mangle]
pub unsafe extern "C" fn codexdev_git_main(argc: c_int, argv: *const *const c_char) -> c_int {
    let args: Vec<String> = (1..argc as usize).map(|i| string(*argv.add(i))).collect();
    std::panic::catch_unwind(|| {
        let folder = std::env::current_dir().unwrap_or_default();
        run_command(&folder, &args, &mut HostStream(1), &mut HostStream(2))
    })
    .unwrap_or(128)
}
