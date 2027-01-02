use super::{MAX_TIMEOUT, Result, Stop, put_string};
use crate::wire::{Reader, service_answer};
use host_policy::grants::{Feature, Grant};
use host_policy::http::{Policy, Target};
use std::cell::Cell;
use std::collections::BTreeMap;
use std::ffi::c_void;
use std::io;
use std::ptr::{null, null_mut};
use std::sync::atomic::Ordering;
use std::time::{Duration, Instant};
use windows_sys::Win32::Networking::WinHttp::*;
use windows_sys::Win32::UI::Shell::UrlCombineW;

const MAX_BODY: usize = 16 << 20;
const MAX_HEADERS: usize = 256 << 10;
const MAX_REDIRECTS: usize = 20;
/// Find the proxy as the system does. Tests talk only to loopback servers
/// and skip proxy discovery, which can stall or route loopback through a
/// proxy on machines configured for one.
const ACCESS_TYPE: u32 = if cfg!(test) {
    WINHTTP_ACCESS_TYPE_NO_PROXY
} else {
    WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY
};

pub(super) type Transport = fn(Request, Target, &Policy, &Stop, &dyn Fn(Vec<u8>)) -> Vec<u8>;

thread_local! {
    static TRANSPORT: Cell<Option<Transport>> = const { Cell::new(None) };
}

#[unsafe(no_mangle)]
extern "C" fn roc_windows_register_http(origins: crate::abi::RocList) -> u8 {
    let grant = Grant::Http(origins.bytes().to_vec());
    // SAFETY: Roc transferred one reference to the encoded origins.
    unsafe { origins.release_bytes() };
    crate::grants::register_with(Feature::Http, grant, || {
        TRANSPORT.set(Some(Request::run));
    })
}

pub(super) fn transport() -> Option<Transport> {
    TRANSPORT.get()
}

enum Hop {
    Response(Vec<u8>),
    Redirect(u16, Target),
    Denied,
}

pub(super) struct Request {
    method: String,
    url: String,
    headers: Vec<(String, String)>,
    body: String,
    pub(super) timeout: u32,
    cache: u8,
    credentials: u8,
    progress: Duration,
}

impl Request {
    pub(super) fn read(progress_ms: u32, reader: &mut Reader<'_>) -> Result<Self> {
        let method = reader.string()?.to_owned();
        let url = reader.string()?.to_owned();
        let mut headers = Vec::new();
        for _ in 0..reader.u32()? {
            headers.push((reader.string()?.to_owned(), reader.string()?.to_owned()));
        }
        let body = reader.string()?.to_owned();
        let timeout = reader.u32()?.min(MAX_TIMEOUT);
        let cache = reader.u8()?;
        let credentials = reader.u8()?;
        if !(1..=5).contains(&cache) || !(1..=2).contains(&credentials) {
            return Err("invalid HTTP cache or credentials policy".into());
        }
        Ok(Self {
            method,
            url,
            headers,
            body,
            timeout,
            cache,
            credentials,
            progress: Duration::from_millis(u64::from(progress_ms)),
        })
    }

    pub(super) fn spec_request(&self) -> crate::spec::effects::Request {
        crate::spec::effects::Request {
            method: self.method.clone(),
            url: self.url.clone(),
            body: self.body.clone(),
            timeout: self.timeout,
        }
    }

    pub(super) fn target(&self) -> io::Result<Target> {
        if self.method.is_empty() || !self.method.bytes().all(http_token) {
            return Err(invalid("invalid HTTP method"));
        }
        let mut header_bytes = 0usize;
        for (name, value) in &self.headers {
            if name.is_empty()
                || !name.bytes().all(http_token)
                || name.eq_ignore_ascii_case("host")
                || name.eq_ignore_ascii_case("proxy-authorization")
                || value.contains(['\r', '\n', '\0'])
            {
                return Err(invalid("invalid or restricted HTTP header"));
            }
            let line_units = name
                .encode_utf16()
                .count()
                .saturating_add(value.encode_utf16().count())
                .saturating_add(4);
            header_bytes = header_bytes.saturating_add(line_units.saturating_mul(2));
            if header_bytes > MAX_HEADERS {
                return Err(invalid("HTTP request headers exceed 256 KiB"));
            }
        }
        Target::parse(&self.url)
    }

    pub(super) fn run(
        self,
        target: Target,
        policy: &Policy,
        stop: &Stop,
        report: &dyn Fn(Vec<u8>),
    ) -> Vec<u8> {
        match self.fetch(target, policy, stop, report) {
            Ok(payload) => payload,
            Err(error)
                if error.kind() == io::ErrorKind::TimedOut
                    || error.raw_os_error() == Some(ERROR_WINHTTP_TIMEOUT as i32) =>
            {
                service_answer(true, 7, 0, &[])
            }
            Err(error) => failure(&format_winhttp_error(&error)),
        }
    }

    fn fetch(
        &self,
        mut target: Target,
        policy: &Policy,
        stop: &Stop,
        report: &dyn Fn(Vec<u8>),
    ) -> io::Result<Vec<u8>> {
        if !policy.admits(&target) {
            return Ok(policy_denied());
        }
        let timeout = if self.timeout == 0 {
            MAX_TIMEOUT
        } else {
            self.timeout
        };
        let deadline = Instant::now() + Duration::from_millis(u64::from(timeout));
        // SAFETY: The session stays on this worker and owns its native handle.
        let session = unsafe {
            Handle::new(WinHttpOpen(
                wide("roc-native-windows")?.as_ptr(),
                ACCESS_TYPE,
                null(),
                null(),
                0,
            ))?
        };
        let mut method = self.method.as_str();
        for redirects in 0..=MAX_REDIRECTS {
            match self.hop(&session, &target, method, deadline, policy, stop, report)? {
                Hop::Response(payload) => return Ok(payload),
                Hop::Denied => return Ok(policy_denied()),
                Hop::Redirect(_, _) if redirects == MAX_REDIRECTS => {
                    return Err(invalid("too many HTTP redirects"));
                }
                Hop::Redirect(status, next) => {
                    method = redirect_method(status, method);
                    target = next;
                }
            }
        }
        unreachable!("the redirect loop stops on its last hop")
    }

    #[allow(clippy::too_many_arguments)] // Each hop shares the parent's deadline and worker.
    fn hop(
        &self,
        session: &Handle,
        target: &Target,
        method: &str,
        deadline: Instant,
        policy: &Policy,
        stop: &Stop,
        report: &dyn Fn(Vec<u8>),
    ) -> io::Result<Hop> {
        let hostname = wide(&target.origin.host)?;
        let path = wide(&target.path)?;
        let wire_method = wide(method)?;
        let secure = if target.origin.secure {
            WINHTTP_FLAG_SECURE
        } else {
            0
        };
        // SAFETY: Handles and UTF-16 buffers belong to this worker and stay live.
        unsafe {
            let timeout = remaining(deadline, stop)?;
            check(WinHttpSetTimeouts(
                session.0, timeout, timeout, timeout, timeout,
            ))?;
            let connection = Handle::new(WinHttpConnect(
                session.0,
                hostname.as_ptr(),
                target.origin.port,
                0,
            ))?;
            let refresh = if (2..=4).contains(&self.cache) {
                WINHTTP_FLAG_REFRESH
            } else {
                0
            };
            let request = Handle::new(WinHttpOpenRequest(
                connection.0,
                wire_method.as_ptr(),
                path.as_ptr(),
                null(),
                null(),
                null(),
                secure | refresh,
            ))?;
            let mut disabled = WINHTTP_DISABLE_REDIRECTS | WINHTTP_DISABLE_AUTHENTICATION;
            if self.credentials == 1 {
                disabled |= WINHTTP_DISABLE_COOKIES;
            }
            set_option(&request, WINHTTP_OPTION_DISABLE_FEATURE, disabled)?;
            let decompress = match set_option(
                &request,
                WINHTTP_OPTION_DECOMPRESSION,
                WINHTTP_DECOMPRESSION_FLAG_GZIP | WINHTTP_DECOMPRESSION_FLAG_DEFLATE,
            ) {
                Ok(()) => true,
                // A WinHTTP implementation without this option can still
                // deliver responses when we request the identity encoding.
                Err(error) if error.raw_os_error() == Some(ERROR_WINHTTP_INVALID_OPTION as i32) => {
                    false
                }
                Err(error) => return Err(error),
            };
            let mut text_headers = String::new();
            for (name, value) in &self.headers {
                if !decompress && name.eq_ignore_ascii_case("accept-encoding") {
                    continue;
                }
                if method != self.method && name.eq_ignore_ascii_case("content-length") {
                    continue;
                }
                text_headers.push_str(name);
                text_headers.push_str(": ");
                text_headers.push_str(value);
                text_headers.push_str("\r\n");
            }
            if !decompress {
                text_headers.push_str("Accept-Encoding: identity\r\n");
            }
            let headers = wide(&text_headers)?;
            let header_len = u32::try_from(headers.len() - 1)
                .map_err(|_| invalid("HTTP request headers exceed 256 KiB"))?;
            let body = if matches!(method, "GET" | "HEAD") {
                &[]
            } else {
                self.body.as_bytes()
            };
            let size =
                u32::try_from(body.len()).map_err(|_| invalid("HTTP request body is too large"))?;
            let data = if body.is_empty() {
                null()
            } else {
                body.as_ptr().cast()
            };
            remaining(deadline, stop)?;
            let request = Guarded::new(request, stop)?;
            check(WinHttpSendRequest(
                request.0,
                headers.as_ptr(),
                header_len,
                data,
                size,
                size,
                0,
            ))?;
            if !self.progress.is_zero() && size != 0 {
                report(encode_progress(1, u64::from(size), Some(u64::from(size))));
            }
            remaining(deadline, stop)?;
            check(WinHttpReceiveResponse(request.0, null_mut()))?;
            remaining(deadline, stop)?;
            let mut status = 0u32;
            let mut status_len = std::mem::size_of::<u32>() as u32;
            check(WinHttpQueryHeaders(
                request.0,
                WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                null(),
                (&mut status as *mut u32).cast(),
                &mut status_len,
                null_mut(),
            ))?;
            remaining(deadline, stop)?;
            let headers = response_headers(&request)?;
            if let Some(next) = redirect_target(status as u16, target, &headers)? {
                if !policy.admits(&next) {
                    return Ok(Hop::Denied);
                }
                if next.origin == target.origin {
                    return Ok(Hop::Redirect(status as u16, next));
                }
            }
            if !decompress
                && headers.lines().skip(1).any(|line| {
                    line.split_once(':').is_some_and(|(name, value)| {
                        name.eq_ignore_ascii_case("content-encoding")
                            && !value.trim().eq_ignore_ascii_case("identity")
                    })
                })
            {
                return Err(invalid(
                    "server sent an unsupported compressed HTTP response",
                ));
            }
            let mut last_report = Instant::now();
            let mut body = Vec::new();
            let mut buffer = [0u8; 16 << 10];
            loop {
                remaining(deadline, stop)?;
                let mut count = 0u32;
                check(WinHttpReadData(
                    request.0,
                    buffer.as_mut_ptr().cast(),
                    buffer.len() as u32,
                    &mut count,
                ))?;
                if count == 0 {
                    break;
                }
                if MAX_BODY - body.len() < count as usize {
                    return Err(invalid("HTTP response exceeds 16 MiB"));
                }
                body.extend(&buffer[..count as usize]);
                if !self.progress.is_zero() && last_report.elapsed() >= self.progress {
                    report(encode_progress(2, body.len() as u64, None));
                    last_report = Instant::now();
                }
            }
            drop(request);
            if !self.progress.is_zero() {
                report(encode_progress(
                    2,
                    body.len() as u64,
                    Some(body.len() as u64),
                ));
            }
            Ok(Hop::Response(encode_response(
                status as u16,
                headers
                    .lines()
                    .skip(1)
                    .filter_map(|line| line.split_once(':')),
                &body,
            )))
        }
    }
}

fn redirect_target(status: u16, current: &Target, headers: &str) -> io::Result<Option<Target>> {
    if !matches!(status, 301 | 302 | 303 | 307 | 308) {
        return Ok(None);
    }
    let mut locations = headers.lines().skip(1).filter_map(|line| {
        let (key, value) = line.split_once(':')?;
        key.eq_ignore_ascii_case("location").then(|| value.trim())
    });
    let Some(location) = locations.next() else {
        return Ok(None);
    };
    if location.is_empty()
        || location.len() > 16 * 1024
        || location
            .bytes()
            .any(|byte| byte <= b' ' || byte == 127 || byte == b'\\')
        || locations.next().is_some()
    {
        return Err(invalid("invalid or ambiguous HTTP redirect"));
    }
    let original = wide(&current.absolute())?;
    let location = wide(location)?;
    let mut combined = vec![0_u16; 16 * 1024 + 1];
    let mut len = combined.len() as u32;
    // SAFETY: Both inputs are terminated and the function writes into our bounded buffer.
    let result = unsafe {
        UrlCombineW(
            original.as_ptr(),
            location.as_ptr(),
            combined.as_mut_ptr(),
            &mut len,
            0,
        )
    };
    if result < 0 || len as usize >= combined.len() {
        return Err(invalid("could not resolve HTTP redirect"));
    }
    let url = String::from_utf16(&combined[..len as usize])
        .map_err(|_| invalid("redirect URL is not valid UTF-16"))?;
    Target::parse(&url).map(Some)
}

fn redirect_method(status: u16, method: &str) -> &str {
    match (status, method) {
        (301 | 302, "POST") => "GET",
        (303, method) if method != "HEAD" => "GET",
        _ => method,
    }
}

fn remaining(deadline: Instant, stop: &Stop) -> io::Result<i32> {
    if stop.load(Ordering::Acquire) {
        return Err(io::Error::new(
            io::ErrorKind::Interrupted,
            "HTTP request cancelled",
        ));
    }
    let now = Instant::now();
    if now >= deadline {
        return Err(io::Error::new(
            io::ErrorKind::TimedOut,
            "HTTP request timed out",
        ));
    }
    Ok((deadline - now).as_millis().max(1) as i32)
}

fn http_token(byte: u8) -> bool {
    byte.is_ascii_alphanumeric() || b"!#$%&'*+-.^_`|~".contains(&byte)
}

fn encode_progress(direction: u8, received: u64, total: Option<u64>) -> Vec<u8> {
    let mut body = Vec::with_capacity(18);
    body.push(direction);
    body.extend(received.to_le_bytes());
    body.push(u8::from(total.is_some()));
    body.extend(total.unwrap_or_default().to_le_bytes());
    crate::wire::service_answer(false, 26, 0, &body)
}

struct Handle(*mut c_void);
impl Handle {
    fn new(handle: *mut c_void) -> io::Result<Self> {
        if handle.is_null() {
            Err(io::Error::last_os_error())
        } else {
            Ok(Self(handle))
        }
    }
}
impl Drop for Handle {
    fn drop(&mut self) {
        unsafe {
            WinHttpCloseHandle(self.0);
        }
    }
}

/// A request handle that `Stop::cancel` may close from the UI thread to
/// abort the blocking call using it. Whoever takes the handle back from the
/// stop closes it, exactly once.
struct Guarded<'a> {
    request: std::mem::ManuallyDrop<Handle>,
    stop: &'a Stop,
}

impl<'a> Guarded<'a> {
    fn new(request: Handle, stop: &'a Stop) -> io::Result<Self> {
        if !stop.guard(request.0 as usize, close_request) {
            return Err(io::Error::new(
                io::ErrorKind::Interrupted,
                "HTTP request cancelled",
            ));
        }
        Ok(Self {
            request: std::mem::ManuallyDrop::new(request),
            stop,
        })
    }
}

impl std::ops::Deref for Guarded<'_> {
    type Target = Handle;

    fn deref(&self) -> &Handle {
        &self.request
    }
}

impl Drop for Guarded<'_> {
    fn drop(&mut self) {
        if self.stop.unguard() {
            // SAFETY: The stop gave the handle back, so nothing else closes it.
            unsafe { std::mem::ManuallyDrop::drop(&mut self.request) };
        }
    }
}

fn close_request(handle: usize) {
    // SAFETY: WinHTTP documents closing a request handle from another thread
    // as the way to cancel a synchronous call blocked on it.
    unsafe { WinHttpCloseHandle(handle as *mut c_void) };
}

fn response_headers(request: &Handle) -> io::Result<String> {
    let mut bytes = 0;
    // Query the required buffer size, then fill a UTF-16 buffer of that size.
    unsafe {
        WinHttpQueryHeaders(
            request.0,
            WINHTTP_QUERY_RAW_HEADERS_CRLF,
            null(),
            null_mut(),
            &mut bytes,
            null_mut(),
        );
        if bytes == 0 {
            return Err(io::Error::last_os_error());
        }
        if bytes as usize > MAX_HEADERS {
            return Err(invalid("HTTP response headers exceed 256 KiB"));
        }
        let mut units = vec![0u16; (bytes as usize).div_ceil(2)];
        check(WinHttpQueryHeaders(
            request.0,
            WINHTTP_QUERY_RAW_HEADERS_CRLF,
            null(),
            units.as_mut_ptr().cast(),
            &mut bytes,
            null_mut(),
        ))?;
        Ok(String::from_utf16_lossy(&units[..bytes as usize / 2]))
    }
}

fn set_option(request: &Handle, option: u32, value: u32) -> io::Result<()> {
    unsafe {
        check(WinHttpSetOption(
            request.0,
            option,
            (&value as *const u32).cast(),
            4,
        ))
    }
}

fn format_winhttp_error(error: &io::Error) -> String {
    let Some(code) = error.raw_os_error() else {
        return error.to_string();
    };
    if !(12_000..=12_199).contains(&code) {
        return error.to_string();
    }
    if let Some(msg) = format_winhttp_module_message(code as u32) {
        return format!("{msg} (WinHTTP error {code})");
    }
    let fallback = match code as u32 {
        ERROR_WINHTTP_TIMEOUT => "The request timed out",
        ERROR_WINHTTP_NAME_NOT_RESOLVED => "Server name could not be resolved",
        ERROR_WINHTTP_CANNOT_CONNECT => "Could not connect to the server",
        ERROR_WINHTTP_CONNECTION_ERROR => "The connection with the server was reset or terminated",
        ERROR_WINHTTP_SECURE_FAILURE => "A secure TLS/SSL connection could not be established",
        ERROR_WINHTTP_INVALID_URL => "The request URL is invalid",
        ERROR_WINHTTP_UNRECOGNIZED_SCHEME => "The URL scheme is not supported",
        ERROR_WINHTTP_OPERATION_CANCELLED => "The HTTP operation was cancelled",
        ERROR_WINHTTP_INVALID_SERVER_RESPONSE => "The server returned an invalid HTTP response",
        ERROR_WINHTTP_REDIRECT_FAILED => "The HTTP redirect failed",
        _ => "HTTP request failed",
    };
    format!("{fallback} (WinHTTP error {code})")
}

fn format_winhttp_module_message(code: u32) -> Option<String> {
    use windows_sys::Win32::System::Diagnostics::Debug::{
        FORMAT_MESSAGE_FROM_HMODULE, FORMAT_MESSAGE_IGNORE_INSERTS, FormatMessageW,
    };
    use windows_sys::Win32::System::LibraryLoader::GetModuleHandleW;

    // SAFETY: `winhttp.dll` is queried by static UTF-16 name without loading it;
    // when present, `FormatMessageW` writes at most `buf.len()` UTF-16 units.
    unsafe {
        let module = GetModuleHandleW(windows_sys::w!("winhttp.dll"));
        if module.is_null() {
            return None;
        }
        let mut buf = [0u16; 512];
        let len = FormatMessageW(
            FORMAT_MESSAGE_FROM_HMODULE | FORMAT_MESSAGE_IGNORE_INSERTS,
            module as *const c_void,
            code,
            0,
            buf.as_mut_ptr(),
            buf.len() as u32,
            null(),
        );
        if len == 0 {
            return None;
        }
        let text = String::from_utf16_lossy(&buf[..len as usize]);
        let trimmed = text.trim();
        (!trimmed.is_empty()).then(|| trimmed.to_owned())
    }
}

fn check(result: i32) -> io::Result<()> {
    if result == 0 {
        Err(io::Error::last_os_error())
    } else {
        Ok(())
    }
}
fn invalid(message: &'static str) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidInput, message)
}
fn wide(text: &str) -> io::Result<Vec<u16>> {
    if text.contains('\0') {
        return Err(invalid("unexpected NUL in HTTP request"));
    }
    Ok(text.encode_utf16().chain([0]).collect())
}
pub(super) fn failure(message: &str) -> Vec<u8> {
    service_answer(true, 2, 0, message.as_bytes())
}

pub(super) fn policy_denied() -> Vec<u8> {
    // TODO return the dedicated HTTP denial when the pinned Signals codec supports it.
    // https://gist.github.com/lukewilliamboswell/92c68a01222f8d36c1ddc893762d481d
    failure("HTTP origin is not granted in this app's Grants.http")
}

pub(super) fn encode_response<'a>(
    status: u16,
    headers: impl IntoIterator<Item = (&'a str, &'a str)>,
    body: &[u8],
) -> Vec<u8> {
    let mut fields = BTreeMap::<String, String>::new();
    for (name, value) in headers {
        let value = value.trim();
        fields
            .entry(name.to_ascii_lowercase())
            .and_modify(|current| {
                current.push_str(", ");
                current.push_str(value);
            })
            .or_insert_with(|| value.to_owned());
    }
    let mut payload = Vec::new();
    payload.extend(status.to_le_bytes());
    payload.extend((fields.len() as u32).to_le_bytes());
    for (name, value) in fields {
        put_string(&mut payload, &name);
        put_string(&mut payload, &value);
    }
    payload.extend(
        String::from_utf8_lossy(body.strip_prefix(&[0xef, 0xbb, 0xbf]).unwrap_or(body)).as_bytes(),
    );
    service_answer(true, 1, 0, &payload)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{BufRead, BufReader, Write};
    use std::net::TcpListener;
    use std::thread;

    fn grant(origins: &[&str]) -> crate::abi::RocList {
        let mut bytes = (origins.len() as u32).to_le_bytes().to_vec();
        for origin in origins {
            bytes.extend((origin.len() as u32).to_le_bytes());
            bytes.extend(origin.as_bytes());
        }
        crate::abi::RocList::owned_bytes(&bytes)
    }

    #[test]
    fn the_startup_pass_validates_the_http_grant_before_installing_http() {
        let error = crate::grants::run_pass(|| {
            vec![roc_windows_register_http(grant(&[
                "https://ok.test",
                "ftp://bad.test",
            ]))]
        })
        .unwrap_err();
        assert!(
            error.starts_with(
                "grants entry 1, Grants.http, cannot be registered: \"ftp://bad.test\""
            ),
            "{error}"
        );
        assert!(transport().is_none());

        let grants = crate::grants::run_pass(|| {
            vec![roc_windows_register_http(grant(&["HTTPS://OK.test"]))]
        })
        .unwrap();
        let admitted = Target::parse("https://ok.test/path").unwrap();
        assert!(grants.http().admits(&admitted));
        assert!(
            !grants
                .http()
                .admits(&Target::parse("https://other.test").unwrap())
        );
        assert!(transport().is_some());
    }

    #[test]
    fn registering_http_from_a_worker_thread_is_refused_and_changes_nothing() {
        let (code, transport) = thread::spawn(|| {
            crate::abi::register_thread_role(crate::abi::ThreadRole::Worker);
            let origins = crate::abi::RocList::owned_bytes(&[0, 0, 0, 0]);
            (roc_windows_register_http(origins), transport().is_some())
        })
        .join()
        .unwrap();
        assert_eq!(code, crate::grants::WRONG_CONTEXT);
        assert!(!transport);
    }

    /// Accept the next connection, failing after 5 seconds instead of
    /// hanging when the request never arrives.
    fn accept(listener: &TcpListener, path: &str) -> std::net::TcpStream {
        listener.set_nonblocking(true).unwrap();
        let deadline = Instant::now() + Duration::from_secs(5);
        let socket = loop {
            match listener.accept() {
                Ok((socket, _)) => break socket,
                Err(error)
                    if error.kind() == io::ErrorKind::WouldBlock && Instant::now() < deadline =>
                {
                    thread::sleep(Duration::from_millis(10));
                }
                Err(error) => panic!("waiting for {path}: {error}"),
            }
        };
        socket.set_nonblocking(false).unwrap();
        socket
    }

    fn serve(
        listener: TcpListener,
        exchanges: Vec<(&'static str, String)>,
    ) -> thread::JoinHandle<()> {
        thread::spawn(move || {
            for (path, response) in exchanges {
                let mut socket = accept(&listener, path);
                socket
                    .set_read_timeout(Some(Duration::from_secs(4)))
                    .unwrap();
                let mut line = String::new();
                let mut request = BufReader::new(&socket);
                request.read_line(&mut line).unwrap();
                assert_eq!(line.trim_end(), format!("GET {path} HTTP/1.1"));
                loop {
                    line.clear();
                    let size = request.read_line(&mut line).unwrap();
                    if size == 0 || line == "\r\n" {
                        break;
                    }
                }
                socket.write_all(response.as_bytes()).unwrap();
            }
        })
    }

    fn redirect(location: &str) -> String {
        format!(
            "HTTP/1.1 302 Found\r\nLocation: {location}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        )
    }

    fn get(origin: &str, policy: &Policy) -> Vec<u8> {
        let request = Request {
            method: "GET".into(),
            url: format!("{origin}/start"),
            headers: Vec::new(),
            body: String::new(),
            timeout: 4000,
            cache: 1,
            credentials: 1,
            progress: Duration::ZERO,
        };
        let target = request.target().unwrap();
        request.run(target, policy, &Stop::default(), &|_| {})
    }

    // effects-1: cancelling used to set a flag the worker checked only
    // between blocking WinHTTP calls, so a stalled server held the thread
    // for the whole request timeout. Closing the request handle wakes it.
    #[test]
    fn cancel_unblocks_a_request_the_server_never_answers() {
        let host = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let origin = format!("http://{}", host.local_addr().unwrap());
        let policy = Policy::from_origins(&[&origin]).unwrap();
        let stop = std::sync::Arc::new(Stop::default());
        let (done, finished) = std::sync::mpsc::channel();
        let worker = {
            let stop = std::sync::Arc::clone(&stop);
            thread::spawn(move || {
                let request = Request {
                    method: "GET".into(),
                    url: format!("{origin}/stall"),
                    headers: Vec::new(),
                    body: String::new(),
                    timeout: 20_000,
                    cache: 1,
                    credentials: 1,
                    progress: Duration::ZERO,
                };
                let target = request.target().unwrap();
                let started = Instant::now();
                let result = request.run(target, &policy, &stop, &|_| {});
                done.send(started.elapsed()).unwrap();
                result
            })
        };
        // Accept and read the request, then never answer.
        let socket = accept(&host, "/stall");
        socket
            .set_read_timeout(Some(Duration::from_secs(4)))
            .unwrap();
        let mut line = String::new();
        BufReader::new(&socket).read_line(&mut line).unwrap();
        thread::sleep(Duration::from_millis(100));
        stop.cancel();
        let elapsed = finished
            .recv_timeout(Duration::from_secs(5))
            .expect("the cancelled request kept blocking");
        assert!(elapsed < Duration::from_secs(5), "{elapsed:?}");
        let result = worker.join().unwrap();
        assert!(result.starts_with(&[32, 1, 2, 0]), "{result:?}");
        drop(socket);
    }

    #[test]
    fn follows_relative_redirect_within_the_granted_origin() {
        let host = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let origin = format!("http://{}", host.local_addr().unwrap());
        let policy = Policy::from_origins(&[&origin]).unwrap();
        let server = serve(
            host,
            vec![
                ("/start", redirect("next?part=1")),
                (
                    "/next?part=1",
                    "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok".into(),
                ),
            ],
        );
        let result = get(&origin, &policy);
        assert!(
            result.starts_with(&[32, 1, 1, 0])
                && result.get(12..14) == Some(&[200, 0])
                && result.ends_with(b"ok"),
            "{result:?}"
        );
        server.join().unwrap();
    }

    #[test]
    fn cross_origin_redirect_never_connects_even_if_the_other_origin_is_granted() {
        let second = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        second.set_nonblocking(true).unwrap();
        let other = format!("http://{}", second.local_addr().unwrap());
        for allowed in [false, true] {
            let first = TcpListener::bind(("127.0.0.1", 0)).unwrap();
            let origin = format!("http://{}", first.local_addr().unwrap());
            let granted = if allowed {
                vec![origin.clone(), other.clone()]
            } else {
                vec![origin.clone()]
            };
            let policy = Policy::from_origins(&granted).unwrap();
            let server = serve(first, vec![("/start", redirect(&format!("{other}/other")))]);
            let result = get(&origin, &policy);
            if allowed {
                assert!(
                    result.starts_with(&[32, 1, 1, 0]) && result.get(12..14) == Some(&[46, 1]),
                    "{result:?}"
                );
            } else {
                assert_eq!(result, policy_denied());
            }
            server.join().unwrap();
            assert!(
                matches!(second.accept(), Err(error) if error.kind() == io::ErrorKind::WouldBlock)
            );
        }
    }

    #[test]
    fn rejects_invalid_http_method_and_oversized_request_headers() {
        for bad_method in ["", "GET /evil", "GET\r\nX-Inject: 1", "GET\0", "G(T)"] {
            let request = Request {
                method: bad_method.into(),
                url: "https://example.com/path".into(),
                headers: Vec::new(),
                body: String::new(),
                timeout: 1000,
                cache: 1,
                credentials: 1,
                progress: Duration::ZERO,
            };
            assert!(
                request.target().is_err(),
                "method should fail: {bad_method:?}"
            );
        }

        let huge_value = "a".repeat(MAX_HEADERS / 2);
        let oversized = Request {
            method: "GET".into(),
            url: "https://example.com/path".into(),
            headers: vec![("X-Big".into(), huge_value)],
            body: String::new(),
            timeout: 1000,
            cache: 1,
            credentials: 1,
            progress: Duration::ZERO,
        };
        assert!(oversized.target().is_err());

        let within_limit = Request {
            method: "POST".into(),
            url: "https://example.com/path".into(),
            headers: vec![("X-Ok".into(), "value".into())],
            body: "payload".into(),
            timeout: 1000,
            cache: 1,
            credentials: 1,
            progress: Duration::ZERO,
        };
        assert!(within_limit.target().is_ok());
    }

    #[test]
    fn redirect_target_enforces_origin_resolution_and_rejects_malformed_locations() {
        let current = Target::parse("https://api.example/v1/start").unwrap();
        let policy = Policy::from_origins(&["https://api.example"]).unwrap();

        // Protocol-relative, scheme-downgrade, and port-mismatch redirects must resolve
        // to distinct origins denied by the policy.
        for location in [
            "//evil.example/steal",
            "http://api.example/downgrade",
            "https://api.example:8443/alt-port",
            "https://evil.example/other",
        ] {
            let headers = format!("HTTP/1.1 302 Found\r\nLocation: {location}\r\n\r\n");
            let next = redirect_target(302, &current, &headers)
                .expect(location)
                .expect(location);
            assert!(!policy.admits(&next), "should not admit {location}");
            assert_ne!(
                next.origin, current.origin,
                "origin must differ for {location}"
            );
        }

        // Triple-slash and scheme-relative edge cases must either fail closed or stay
        // strictly parsed with no disallowed origin bypass.
        for tricky in ["///evil.example/path", "https:relative"] {
            let headers = format!("HTTP/1.1 302 Found\r\nLocation: {tricky}\r\n\r\n");
            if let Ok(Some(next)) = redirect_target(302, &current, &headers) {
                assert!(
                    next.origin == current.origin || !policy.admits(&next),
                    "unexpected admission for {tricky}: {:?}",
                    next.origin
                );
            }
        }

        // Malformed, non-HTTP(S), userinfo, backslash, empty, or duplicate Location headers fail closed.
        for bad_headers in [
            "HTTP/1.1 302 Found\r\nLocation: \r\n\r\n",
            "HTTP/1.1 302 Found\r\nLocation: javascript:alert(1)\r\n\r\n",
            "HTTP/1.1 302 Found\r\nLocation: file:///C:/Windows/win.ini\r\n\r\n",
            "HTTP/1.1 302 Found\r\nLocation: https://user@api.example/next\r\n\r\n",
            "HTTP/1.1 302 Found\r\nLocation: /bad\\path\r\n\r\n",
            "HTTP/1.1 302 Found\r\nLocation: /a\r\nLocation: /b\r\n\r\n",
        ] {
            assert!(
                redirect_target(302, &current, bad_headers).is_err(),
                "expected error for {bad_headers:?}"
            );
        }
    }

    #[test]
    fn enforces_redirect_ceiling_and_body_ceiling_without_truncated_success() {
        // Redirect ceiling: 21 same-origin redirects exceed MAX_REDIRECTS (20).
        let host = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let origin = format!("http://{}", host.local_addr().unwrap());
        let policy = Policy::from_origins(&[&origin]).unwrap();
        let exchanges = (0..=MAX_REDIRECTS)
            .map(|_| ("/start", redirect("/start")))
            .collect();
        let server = serve(host, exchanges);
        let result = get(&origin, &policy);
        assert!(result.starts_with(&[32, 1, 2, 0]), "{result:?}");
        server.join().unwrap();

        // Body ceiling: server streams MAX_BODY + 1 bytes without Content-Length;
        // host fails closed and never reports streamed progress past MAX_BODY.
        let host = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let origin = format!("http://{}", host.local_addr().unwrap());
        let policy = Policy::from_origins(&[&origin]).unwrap();
        let body_server = thread::spawn(move || {
            let (mut socket, _) = host.accept().unwrap();
            let mut line = String::new();
            let mut reader = BufReader::new(&socket);
            loop {
                line.clear();
                let n = reader.read_line(&mut line).unwrap();
                if n == 0 || line == "\r\n" {
                    break;
                }
            }
            let _ = socket.write_all(b"HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n");
            let chunk = vec![b'x'; 64 << 10];
            let mut remaining_bytes = MAX_BODY + 1;
            while remaining_bytes > 0 {
                let to_write = remaining_bytes.min(chunk.len());
                if socket.write_all(&chunk[..to_write]).is_err() {
                    break;
                }
                remaining_bytes -= to_write;
            }
        });
        let request = Request {
            method: "GET".into(),
            url: format!("{origin}/huge"),
            headers: Vec::new(),
            body: String::new(),
            timeout: 10_000,
            cache: 1,
            credentials: 1,
            progress: Duration::from_millis(1),
        };
        let target = request.target().unwrap();
        let max_reported = std::sync::atomic::AtomicU64::new(0);
        let result = request.run(target, &policy, &Stop::default(), &|payload| {
            if payload.len() == 30
                && payload.starts_with(&[32, 0, 26, 0, 0, 0, 0, 0, 18, 0, 0, 0, 2])
            {
                let received = u64::from_le_bytes(payload[13..21].try_into().unwrap());
                max_reported.fetch_max(received, Ordering::Relaxed);
            }
        });
        assert!(result.starts_with(&[32, 1, 2, 0]), "{result:?}");
        assert!(max_reported.load(Ordering::Relaxed) <= MAX_BODY as u64);
        body_server.join().unwrap();
    }

    #[test]
    fn encode_progress_uses_non_final_service_envelope() {
        let known = encode_progress(2, 128, Some(512));
        assert_eq!(known.len(), 30);
        assert_eq!(&known[..12], &[32, 0, 26, 0, 0, 0, 0, 0, 18, 0, 0, 0]);
        assert_eq!(known[12], 2);
        assert_eq!(u64::from_le_bytes(known[13..21].try_into().unwrap()), 128);
        assert_eq!(known[21], 1);
        assert_eq!(u64::from_le_bytes(known[22..30].try_into().unwrap()), 512);

        let unknown = encode_progress(1, 64, None);
        assert_eq!(unknown.len(), 30);
        assert_eq!(unknown[12], 1);
        assert_eq!(u64::from_le_bytes(unknown[13..21].try_into().unwrap()), 64);
        assert_eq!(unknown[21], 0);
        assert_eq!(u64::from_le_bytes(unknown[22..30].try_into().unwrap()), 0);
    }

    #[test]
    fn formats_winhttp_errors_readably_without_format_message_317() {
        for code in [
            ERROR_WINHTTP_CANNOT_CONNECT as i32,
            ERROR_WINHTTP_NAME_NOT_RESOLVED as i32,
            ERROR_WINHTTP_TIMEOUT as i32,
            12_175, // ERROR_WINHTTP_SECURE_FAILURE
        ] {
            let err = io::Error::from_raw_os_error(code);
            let msg = format_winhttp_error(&err);
            assert!(
                !msg.contains("FormatMessageW") && !msg.contains("error 317"),
                "WinHTTP error {code} must not leak FormatMessageW error 317: {msg:?}"
            );
            assert!(
                msg.contains(&code.to_string()),
                "WinHTTP error message should preserve numeric code {code}: {msg:?}"
            );
        }
        let non_winhttp = io::Error::new(io::ErrorKind::InvalidInput, "bad url");
        assert_eq!(format_winhttp_error(&non_winhttp), "bad url");
    }
}
