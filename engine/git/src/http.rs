//! Git's "smart HTTP" on the host's own network stack: on iOS that is NSURLSession, with the system's TLS and
//! certificates. libgit2 would need OpenSSL for this.
use crate::credentials;
use git2::transport::{register, Service, SmartSubtransport, SmartSubtransportStream, Transport};
use git2::Error;
use std::cell::{Cell, RefCell};
use std::fs::File;
use std::io::{self, Read, Write};
use std::sync::{Arc, Mutex, Once};

thread_local! {
    /// Whether the running operation came from the `git` command, which may not use every sign-in.
    static COMMAND: Cell<bool> = const { Cell::new(false) };
    /// The clearest description of what went wrong; libgit2 keeps only a generic one.
    static FAILURE: RefCell<Option<String>> = const { RefCell::new(None) };
}

pub(crate) fn begin(command: bool) { COMMAND.set(command); FAILURE.take(); }
pub(crate) fn failure() -> Option<String> { FAILURE.take() }
pub(crate) fn fail(why: String) -> String { FAILURE.set(Some(why.clone())); why }

pub(crate) fn install() {
    static ONCE: Once = Once::new();
    ONCE.call_once(|| {
        for scheme in ["https", "http"] {
            unsafe { let _ = register(scheme, |remote| Transport::smart(remote, true, Http::default())); }
        }
    });
}

/// The address to use from now on (a server may redirect the first request) and the sign-in once one was needed.
#[derive(Default)]
struct Session { base: String, authorization: Option<String> }

#[derive(Default)]
struct Http { session: Arc<Mutex<Session>> }

impl SmartSubtransport for Http {
    fn action(&self, url: &str, action: Service) -> Result<Box<dyn SmartSubtransportStream>, Error> {
        let (path, service, post) = match action {
            Service::UploadPackLs => ("/info/refs?service=git-upload-pack", "git-upload-pack", false),
            Service::UploadPack => ("/git-upload-pack", "git-upload-pack", true),
            Service::ReceivePackLs => ("/info/refs?service=git-receive-pack", "git-receive-pack", false),
            Service::ReceivePack => ("/git-receive-pack", "git-receive-pack", true),
        };
        let mut session = self.session.lock().unwrap_or_else(|e| e.into_inner());
        if session.base.is_empty() { session.base = url.trim_end_matches('/').to_string() }
        Ok(Box::new(Stream { session: self.session.clone(), path, service, post, body: Vec::new(), answer: None }))
    }
    fn close(&self) -> Result<(), Error> { Ok(()) }
}

struct Stream { session: Arc<Mutex<Session>>, path: &'static str, service: &'static str, post: bool, body: Vec<u8>, answer: Option<File> }

impl Stream {
    fn send(&mut self) -> Result<File, String> {
        let mut session = self.session.lock().unwrap_or_else(|e| e.into_inner());
        let url = format!("{}{}", session.base, self.path);
        let body = std::mem::take(&mut self.body);
        let kind = if self.post { format!("application/x-{}-request", self.service) } else { String::new() };
        let mut refused = false;
        loop {
            let used = session.authorization.clone();
            let answer = request(&url, if self.post { Some(&body) } else { None }, &kind, used.as_deref().unwrap_or(""))?;
            match answer.status {
                200 => {
                    if !self.post { if let Some((base, _)) = answer.url.split_once("/info/refs") { session.base = base.to_string() } }
                    return Ok(answer.body);
                }
                401 if !refused && used.is_none() => {
                    // Only for the host the user named, also after a redirect.
                    let found = credentials(&session.base, COMMAND.get())?;
                    let user = if found.user.is_empty() { "x-access-token" } else { &found.user };
                    session.authorization = Some(format!("Basic {}", base64(format!("{user}:{}", found.token).as_bytes())));
                    refused = true;
                }
                401 | 403 => return Err("Anmeldung abgelehnt (authentication failed). Stimmen Token und Rechte?".into()),
                404 => return Err("Repository nicht gefunden, oder das Token darf es nicht sehen (repository not found).".into()),
                other => return Err(format!("Der Server antwortet mit Status {other}.")),
            }
        }
    }
}

impl Read for Stream {
    fn read(&mut self, buffer: &mut [u8]) -> io::Result<usize> {
        if self.answer.is_none() { self.answer = Some(self.send().map_err(|why| io::Error::other(fail(why)))?) }
        self.answer.as_mut().unwrap().read(buffer)
    }
}
impl Write for Stream {
    fn write(&mut self, data: &[u8]) -> io::Result<usize> { self.body.extend_from_slice(data); Ok(data.len()) }
    fn flush(&mut self) -> io::Result<()> { Ok(()) }
}

struct Answer { status: i32, url: String, body: File }

/// A file without a name: a clone can be far larger than what the app should hold in memory.
fn scratch() -> Result<(File, std::path::PathBuf), String> {
    static COUNT: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);
    let path = std::env::temp_dir().join(format!("codexdev-git-{}-{}", std::process::id(), COUNT.fetch_add(1, std::sync::atomic::Ordering::Relaxed)));
    let file = File::options().read(true).write(true).create_new(true).open(&path).map_err(|e| e.to_string())?;
    Ok((file, path))
}

#[cfg(target_vendor = "apple")]
fn request(url: &str, body: Option<&[u8]>, kind: &str, authorization: &str) -> Result<Answer, String> {
    use std::ffi::{c_char, c_int, CStr, CString};
    use std::os::fd::AsRawFd;
    extern "C" {
        /// GitHost.m: one request; the answer's body goes to `out`. Returns the HTTP status, or a negative value with a message in `text`.
        fn codexdev_git_http(url: *const c_char, body: *const u8, length: usize, kind: *const c_char, authorization: *const c_char, out: c_int, text: *mut c_char, capacity: usize) -> c_int;
    }
    let (file, path) = scratch()?;
    let _ = std::fs::remove_file(path);
    let c = |s: &str| CString::new(s).map_err(|e| e.to_string());
    let (url, kind, authorization) = (c(url)?, c(kind)?, c(authorization)?);
    let mut text = vec![0u8; 4096];
    let status = unsafe {
        codexdev_git_http(url.as_ptr(), body.map_or(std::ptr::null(), |b| b.as_ptr()), body.map_or(0, |b| b.len()), kind.as_ptr(), authorization.as_ptr(), file.as_raw_fd(), text.as_mut_ptr().cast(), text.len())
    };
    let text = unsafe { CStr::from_ptr(text.as_ptr().cast()) }.to_string_lossy().into_owned();
    if status < 0 { return Err(text) }
    let mut body = file;
    io::Seek::rewind(&mut body).map_err(|e| e.to_string())?;
    Ok(Answer { status, url: text, body })
}

/// For the tests on a desktop: the same request with the curl program.
#[cfg(not(target_vendor = "apple"))]
fn request(url: &str, body: Option<&[u8]>, kind: &str, authorization: &str) -> Result<Answer, String> {
    use std::process::{Command, Stdio};
    let (file, path) = scratch()?;
    let mut c = Command::new("curl");
    c.args(["-sSL", "-A", "git/2.0 (CodexDEV)", "-w", "%{http_code} %{url_effective}", "-o"]).arg(&path);
    if !authorization.is_empty() { c.args(["-H", &format!("Authorization: {authorization}")]); }
    if body.is_some() { c.args(["--data-binary", "@-", "-H", &format!("Content-Type: {kind}"), "-H", "Expect:"]); }
    let mut child = c.arg(url).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped()).spawn().map_err(|e| e.to_string())?;
    child.stdin.take().unwrap().write_all(body.unwrap_or(&[])).map_err(|e| e.to_string())?;
    let out = child.wait_with_output().map_err(|e| e.to_string())?;
    let _ = std::fs::remove_file(path);
    if !out.status.success() { return Err(String::from_utf8_lossy(&out.stderr).into_owned()) }
    let text = String::from_utf8_lossy(&out.stdout).into_owned();
    let (status, url) = text.split_once(' ').ok_or("curl")?;
    Ok(Answer { status: status.parse().map_err(|_| "curl")?, url: url.into(), body: file })
}

fn base64(data: &[u8]) -> String {
    const T: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    data.chunks(3).flat_map(|c| {
        let n = (c[0] as u32) << 16 | (*c.get(1).unwrap_or(&0) as u32) << 8 | *c.get(2).unwrap_or(&0) as u32;
        (0..4).map(move |i| if i <= c.len() { T[(n >> (18 - 6 * i) & 63) as usize] as char } else { '=' })
    }).collect()
}
