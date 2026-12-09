//! Startup & second-instance command-line classification, custom URL scheme
//! validation, single-instance IPC naming, and `WM_COPYDATA` payload framing.
//!
//! Enforces Proposal 05 §5 launch provenance invariants:
//! - Only explicitly allowlisted custom URI schemes become `Boot.url` (max 16
//!   schemes, 2..=32 ASCII `[a-z][a-z0-9+.-]*`, excluding built-in and
//!   dangerous OS/web schemes such as `http`, `https`, `file`, `javascript`,
//!   `cmd`, `powershell`).
//! - Windows drive-letter paths (`C:\...`, `D:/...`) are never mistaken for
//!   URI schemes because valid schemes require at least 2 characters before `:`.
//! - Launch file paths are accepted only when `accept_launch_files` is enabled,
//!   capped at `max_launch_files` (default 64) with excess counted in
//!   `refused_count`.
//! - Single-instance `WM_COPYDATA` frames carry an explicit magic tag
//!   (`0x524F_4331`), version byte (`1`), strict size cap (`65_536` bytes),
//!   and exact round-trip decoding with zero trailing garbage.

use crate::hash::{hex_lower, sha256};
use std::collections::BTreeSet;
use std::fmt;

/// Maximum number of distinct custom URL schemes permitted per application.
pub const MAX_URL_SCHEMES: usize = 16;

/// Minimum byte length of a custom URL scheme (also distinguishes schemes from
/// single-letter Windows drive prefixes like `C:\`).
pub const MIN_SCHEME_LEN: usize = 2;

/// Maximum byte length of a custom URL scheme.
pub const MAX_SCHEME_LEN: usize = 32;

/// Maximum UTF-8 byte length of a launch URL (`Boot.url` / `LaunchActivation.url`).
pub const MAX_LAUNCH_URL_BYTES: usize = 4096;

/// Default maximum number of Explorer launch files accepted per launch.
pub const MAX_LAUNCH_FILES: usize = 64;

/// `COPYDATASTRUCT.dwData` discriminator (`"ROC1"` in ASCII).
pub const COPYDATA_MAGIC: usize = 0x524F_4331;

/// Wire format version byte for `WM_COPYDATA` single-instance payloads.
pub const COPYDATA_VERSION: u8 = 1;

/// Maximum encoded size in bytes of a `WM_COPYDATA` payload.
pub const MAX_COPYDATA_BYTES: usize = 65_536;

/// Built-in and dangerous URI schemes that apps are forbidden from claiming in
/// `ProgramProps.url_schemes`.
pub const FORBIDDEN_SCHEMES: &[&str] = &[
    "http",
    "https",
    "file",
    "ftp",
    "ws",
    "wss",
    "data",
    "javascript",
    "vbscript",
    "mailto",
    "tel",
    "ms-settings",
    "ms-windows-store",
    "shell",
    "cmd",
    "powershell",
];

/// Errors returned while validating custom URL scheme declarations.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum SchemeError {
    Empty,
    TooShort { len: usize, min: usize },
    TooLong { len: usize, max: usize },
    InvalidStartChar(char),
    InvalidChar(char),
    ForbiddenScheme(String),
    TooManySchemes { count: usize, max: usize },
    DuplicateScheme(String),
}

impl fmt::Display for SchemeError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Empty => f.write_str("URL scheme must not be empty"),
            Self::TooShort { len, min } => {
                write!(f, "URL scheme length {len} is shorter than minimum {min}")
            }
            Self::TooLong { len, max } => {
                write!(f, "URL scheme length {len} exceeds maximum {max}")
            }
            Self::InvalidStartChar(ch) => {
                write!(f, "URL scheme must start with an ASCII letter, got {ch:?}")
            }
            Self::InvalidChar(ch) => {
                write!(f, "URL scheme contains invalid character {ch:?}")
            }
            Self::ForbiddenScheme(s) => {
                write!(f, "URL scheme {s:?} is forbidden as a custom app scheme")
            }
            Self::TooManySchemes { count, max } => {
                write!(f, "declared {count} URL schemes, exceeding maximum {max}")
            }
            Self::DuplicateScheme(s) => write!(f, "duplicate URL scheme {s:?}"),
        }
    }
}

impl std::error::Error for SchemeError {}

/// Normalize a custom URL scheme to lowercase ASCII and validate it against
/// Proposal 05 §5.1 rules (`2..=32` bytes, `^[a-z][a-z0-9+.-]*$`, not in
/// [`FORBIDDEN_SCHEMES`]).
pub fn normalize_and_validate_scheme(raw: &str) -> Result<String, SchemeError> {
    if raw.is_empty() {
        return Err(SchemeError::Empty);
    }
    let normalized = raw.to_ascii_lowercase();
    if normalized.len() < MIN_SCHEME_LEN {
        return Err(SchemeError::TooShort {
            len: normalized.len(),
            min: MIN_SCHEME_LEN,
        });
    }
    if normalized.len() > MAX_SCHEME_LEN {
        return Err(SchemeError::TooLong {
            len: normalized.len(),
            max: MAX_SCHEME_LEN,
        });
    }
    let mut chars = normalized.chars();
    let Some(first) = chars.next() else {
        return Err(SchemeError::Empty);
    };
    if !first.is_ascii_lowercase() {
        return Err(SchemeError::InvalidStartChar(first));
    }
    for ch in chars {
        if !(ch.is_ascii_lowercase() || ch.is_ascii_digit() || matches!(ch, '+' | '.' | '-')) {
            return Err(SchemeError::InvalidChar(ch));
        }
    }
    if FORBIDDEN_SCHEMES.contains(&normalized.as_str()) {
        return Err(SchemeError::ForbiddenScheme(normalized));
    }
    Ok(normalized)
}

/// Validated, deduplicated allowlist of normalized custom URL schemes.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct SchemeAllowlist {
    schemes: BTreeSet<String>,
}

impl SchemeAllowlist {
    /// Build an empty allowlist (no custom URL schemes permitted).
    #[must_use]
    pub fn empty() -> Self {
        Self {
            schemes: BTreeSet::new(),
        }
    }

    /// Normalize and validate a list of declared schemes (at most
    /// [`MAX_URL_SCHEMES`], no duplicates).
    pub fn from_declared<I, S>(declared: I) -> Result<Self, SchemeError>
    where
        I: IntoIterator<Item = S>,
        S: AsRef<str>,
    {
        let mut schemes = BTreeSet::new();
        for raw in declared {
            let norm = normalize_and_validate_scheme(raw.as_ref())?;
            if !schemes.insert(norm.clone()) {
                return Err(SchemeError::DuplicateScheme(norm));
            }
            if schemes.len() > MAX_URL_SCHEMES {
                return Err(SchemeError::TooManySchemes {
                    count: schemes.len(),
                    max: MAX_URL_SCHEMES,
                });
            }
        }
        Ok(Self { schemes })
    }

    /// Return `true` if the ASCII-lowercased `scheme` is in this allowlist.
    #[must_use]
    pub fn contains(&self, scheme: &str) -> bool {
        self.schemes.contains(&scheme.to_ascii_lowercase())
    }

    /// Return the number of allowlisted schemes.
    #[must_use]
    pub fn len(&self) -> usize {
        self.schemes.len()
    }

    /// Return `true` if no schemes are allowlisted.
    #[must_use]
    pub fn is_empty(&self) -> bool {
        self.schemes.is_empty()
    }

    /// Iterate over the normalized allowlisted schemes in sorted order.
    pub fn iter(&self) -> impl Iterator<Item = &str> {
        self.schemes.iter().map(String::as_str)
    }
}

/// Policy controlling how command-line arguments are classified at cold start
/// or when forwarded from a second instance.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LaunchPolicy {
    pub url_schemes: SchemeAllowlist,
    pub accept_launch_files: bool,
    pub max_launch_files: usize,
}

impl Default for LaunchPolicy {
    fn default() -> Self {
        Self {
            url_schemes: SchemeAllowlist::empty(),
            accept_launch_files: false,
            max_launch_files: MAX_LAUNCH_FILES,
        }
    }
}

/// Result of classifying process arguments (excluding `argv[0]`).
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct LaunchClassification {
    /// First valid allowlisted custom-scheme URI, if any.
    pub url: Option<String>,
    /// Positional launch file paths accepted up to `policy.max_launch_files`.
    pub launch_files: Vec<String>,
    /// Number of positional launch file arguments refused due to exceeding
    /// `policy.max_launch_files`.
    pub refused_count: u64,
    /// Number of URI-like arguments dropped because their scheme was not
    /// allowlisted or the URI failed length/control-character validation.
    pub rejected_urls: u64,
}

/// Extract a syntactically valid RFC 3986 scheme prefix from `arg` if `arg`
/// looks like `<scheme>:<rest>` with `scheme.len() >= 2`.
///
/// Single-letter prefixes like `C:\foo` return `None` so Windows drive paths
/// are classified as file paths rather than URIs.
fn extract_uri_scheme(arg: &str) -> Option<&str> {
    let colon = arg.find(':')?;
    if colon < MIN_SCHEME_LEN {
        return None;
    }
    let scheme = &arg[..colon];
    let bytes = scheme.as_bytes();
    if !bytes[0].is_ascii_alphabetic() {
        return None;
    }
    if bytes[1..]
        .iter()
        .all(|&b| b.is_ascii_alphanumeric() || matches!(b, b'+' | b'.' | b'-'))
    {
        Some(scheme)
    } else {
        None
    }
}

fn is_valid_launch_url(arg: &str) -> bool {
    !arg.is_empty()
        && arg.len() <= MAX_LAUNCH_URL_BYTES
        && !arg.bytes().any(|b| b < 0x20 || b == 0x7F)
}

/// Classify raw command-line arguments (typically `args.skip(1)`) into an
/// optional allowlisted custom-scheme URL (`Boot.url`) and bounded launch file
/// paths (`Boot.launch_files`).
///
/// Rules:
/// - Empty arguments and arguments containing NUL are ignored.
/// - URI arguments (`<scheme>:...`, scheme length >= 2) are checked against
///   `policy.url_schemes`: allowlisted, control-free, `<= 4096`-byte URIs
///   populate `url` (first wins); non-allowlisted or invalid URIs are rejected
///   and never fall through into `launch_files`.
/// - Flag arguments starting with `'-'` are ignored.
/// - Remaining positional arguments are collected into `launch_files` when
///   `policy.accept_launch_files` is `true`, up to `policy.max_launch_files`;
///   excess file arguments increment `refused_count`.
#[must_use]
pub fn classify_launch_args<I, S>(args: I, policy: &LaunchPolicy) -> LaunchClassification
where
    I: IntoIterator<Item = S>,
    S: AsRef<str>,
{
    let mut out = LaunchClassification::default();

    for raw in args {
        let arg = raw.as_ref();
        if arg.is_empty() || arg.contains('\0') {
            continue;
        }

        if let Some(scheme) = extract_uri_scheme(arg) {
            if policy.url_schemes.contains(scheme) && is_valid_launch_url(arg) {
                if out.url.is_none() {
                    out.url = Some(arg.to_owned());
                }
            } else {
                out.rejected_urls = out.rejected_urls.saturating_add(1);
            }
            continue;
        }

        if arg.starts_with('-') {
            continue;
        }

        if !policy.accept_launch_files {
            continue;
        }

        if out.launch_files.len() < policy.max_launch_files {
            out.launch_files.push(arg.to_owned());
        } else {
            out.refused_count = out.refused_count.saturating_add(1);
        }
    }

    out
}

/// Deterministic session-local mutex name (`Local\roc-nw-si-<32 hex chars>`)
/// derived from `app_id` per Proposal 05 §5.3.
#[must_use]
pub fn single_instance_mutex_name(app_id: &str) -> String {
    let tag = single_instance_hash_prefix(app_id);
    format!("Local\\roc-nw-si-{tag}")
}

/// Deterministic `HWND_MESSAGE` IPC window class name
/// (`RocSingleInstance_<32 hex chars>`) derived from `app_id` per Proposal 05 §5.3.
#[must_use]
pub fn single_instance_ipc_class(app_id: &str) -> String {
    let tag = single_instance_hash_prefix(app_id);
    format!("RocSingleInstance_{tag}")
}

fn single_instance_hash_prefix(app_id: &str) -> String {
    let mut input = Vec::with_capacity(25 + app_id.len());
    input.extend_from_slice(b"roc-native-windows:si:v1:");
    input.extend_from_slice(app_id.as_bytes());
    let digest = sha256(&input);
    // 16 bytes -> 32 lowercase hex characters.
    hex_lower(&digest[..16])
}

/// Activation payload forwarded from a secondary process to the primary
/// instance over `WM_COPYDATA`.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct CopyDataPayload {
    pub url: Option<String>,
    pub files: Vec<String>,
}

/// Errors encountered while encoding or decoding a `WM_COPYDATA` frame.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum CopyDataError {
    InvalidMagic(usize),
    PayloadTooLarge { len: usize, max: usize },
    Truncated,
    UnsupportedVersion(u8),
    InvalidFlags(u8),
    InvalidUtf8,
    UrlTooLong { len: usize, max: usize },
    ControlCharInUrl,
    TooManyFiles { count: usize, max: usize },
    EmptyFilePath,
    NulInFilePath,
    FilePathTooLong { len: usize, max: usize },
    TrailingBytes { extra: usize },
}

impl fmt::Display for CopyDataError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::InvalidMagic(m) => write!(f, "invalid WM_COPYDATA magic 0x{m:x}"),
            Self::PayloadTooLarge { len, max } => {
                write!(f, "WM_COPYDATA payload {len} bytes exceeds maximum {max}")
            }
            Self::Truncated => f.write_str("WM_COPYDATA payload is truncated"),
            Self::UnsupportedVersion(v) => {
                write!(f, "unsupported WM_COPYDATA version {v}")
            }
            Self::InvalidFlags(fl) => write!(f, "invalid WM_COPYDATA flags 0x{fl:02x}"),
            Self::InvalidUtf8 => f.write_str("WM_COPYDATA string is not valid UTF-8"),
            Self::UrlTooLong { len, max } => {
                write!(f, "forwarded URL length {len} exceeds maximum {max}")
            }
            Self::ControlCharInUrl => f.write_str("forwarded URL contains control characters"),
            Self::TooManyFiles { count, max } => {
                write!(f, "forwarded {count} files exceeds maximum {max}")
            }
            Self::EmptyFilePath => f.write_str("forwarded file path must not be empty"),
            Self::NulInFilePath => f.write_str("forwarded file path contains NUL"),
            Self::FilePathTooLong { len, max } => {
                write!(f, "forwarded file path length {len} exceeds maximum {max}")
            }
            Self::TrailingBytes { extra } => {
                write!(
                    f,
                    "WM_COPYDATA payload has {extra} unexpected trailing bytes"
                )
            }
        }
    }
}

impl std::error::Error for CopyDataError {}

const FLAG_HAS_URL: u8 = 0x01;

/// Encode a [`CopyDataPayload`] into the versioned binary frame sent in
/// `COPYDATASTRUCT.lpData` (with `dwData = COPYDATA_MAGIC`).
pub fn encode_copydata_payload(payload: &CopyDataPayload) -> Result<Vec<u8>, CopyDataError> {
    if payload.files.len() > MAX_LAUNCH_FILES {
        return Err(CopyDataError::TooManyFiles {
            count: payload.files.len(),
            max: MAX_LAUNCH_FILES,
        });
    }

    let mut total_len = 4usize; // version (1) + flags (1) + file_count (2)
    if let Some(url) = &payload.url {
        if url.len() > MAX_LAUNCH_URL_BYTES {
            return Err(CopyDataError::UrlTooLong {
                len: url.len(),
                max: MAX_LAUNCH_URL_BYTES,
            });
        }
        if !is_valid_launch_url(url) {
            return Err(CopyDataError::ControlCharInUrl);
        }
        total_len = total_len
            .checked_add(2)
            .and_then(|n| n.checked_add(url.len()))
            .ok_or(CopyDataError::PayloadTooLarge {
                len: usize::MAX,
                max: MAX_COPYDATA_BYTES,
            })?;
    }

    for path in &payload.files {
        if path.is_empty() {
            return Err(CopyDataError::EmptyFilePath);
        }
        if path.contains('\0') {
            return Err(CopyDataError::NulInFilePath);
        }
        if path.len() > usize::from(u16::MAX) {
            return Err(CopyDataError::FilePathTooLong {
                len: path.len(),
                max: usize::from(u16::MAX),
            });
        }
        total_len = total_len
            .checked_add(2)
            .and_then(|n| n.checked_add(path.len()))
            .ok_or(CopyDataError::PayloadTooLarge {
                len: usize::MAX,
                max: MAX_COPYDATA_BYTES,
            })?;
    }

    if total_len > MAX_COPYDATA_BYTES {
        return Err(CopyDataError::PayloadTooLarge {
            len: total_len,
            max: MAX_COPYDATA_BYTES,
        });
    }

    let mut out = Vec::with_capacity(total_len);
    let flags = if payload.url.is_some() {
        FLAG_HAS_URL
    } else {
        0
    };
    out.push(COPYDATA_VERSION);
    out.push(flags);
    out.extend_from_slice(&(payload.files.len() as u16).to_le_bytes());

    if let Some(url) = &payload.url {
        out.extend_from_slice(&(url.len() as u16).to_le_bytes());
        out.extend_from_slice(url.as_bytes());
    }

    for path in &payload.files {
        out.extend_from_slice(&(path.len() as u16).to_le_bytes());
        out.extend_from_slice(path.as_bytes());
    }

    Ok(out)
}

/// Strictly decode a `WM_COPYDATA` frame after verifying `dw_data == COPYDATA_MAGIC`
/// and `bytes.len() <= MAX_COPYDATA_BYTES`.
pub fn decode_copydata_payload(
    dw_data: usize,
    bytes: &[u8],
) -> Result<CopyDataPayload, CopyDataError> {
    if dw_data != COPYDATA_MAGIC {
        return Err(CopyDataError::InvalidMagic(dw_data));
    }
    if bytes.len() > MAX_COPYDATA_BYTES {
        return Err(CopyDataError::PayloadTooLarge {
            len: bytes.len(),
            max: MAX_COPYDATA_BYTES,
        });
    }
    if bytes.len() < 4 {
        return Err(CopyDataError::Truncated);
    }

    let version = bytes[0];
    if version != COPYDATA_VERSION {
        return Err(CopyDataError::UnsupportedVersion(version));
    }
    let flags = bytes[1];
    if (flags & !FLAG_HAS_URL) != 0 {
        return Err(CopyDataError::InvalidFlags(flags));
    }

    let file_count = usize::from(u16::from_le_bytes([bytes[2], bytes[3]]));
    if file_count > MAX_LAUNCH_FILES {
        return Err(CopyDataError::TooManyFiles {
            count: file_count,
            max: MAX_LAUNCH_FILES,
        });
    }

    let mut cursor = 4usize;

    let read_str = |cursor: &mut usize| -> Result<String, CopyDataError> {
        let len_slice = bytes
            .get(*cursor..*cursor + 2)
            .ok_or(CopyDataError::Truncated)?;
        *cursor += 2;
        let len = usize::from(u16::from_le_bytes([len_slice[0], len_slice[1]]));
        let data = bytes
            .get(*cursor..*cursor + len)
            .ok_or(CopyDataError::Truncated)?;
        *cursor += len;
        let s = std::str::from_utf8(data).map_err(|_| CopyDataError::InvalidUtf8)?;
        Ok(s.to_owned())
    };

    let url = if (flags & FLAG_HAS_URL) != 0 {
        let u = read_str(&mut cursor)?;
        if u.len() > MAX_LAUNCH_URL_BYTES {
            return Err(CopyDataError::UrlTooLong {
                len: u.len(),
                max: MAX_LAUNCH_URL_BYTES,
            });
        }
        if !is_valid_launch_url(&u) {
            return Err(CopyDataError::ControlCharInUrl);
        }
        Some(u)
    } else {
        None
    };

    let mut files = Vec::with_capacity(file_count);
    for _ in 0..file_count {
        let path = read_str(&mut cursor)?;
        if path.is_empty() {
            return Err(CopyDataError::EmptyFilePath);
        }
        if path.contains('\0') {
            return Err(CopyDataError::NulInFilePath);
        }
        files.push(path);
    }

    if cursor != bytes.len() {
        return Err(CopyDataError::TrailingBytes {
            extra: bytes.len() - cursor,
        });
    }

    Ok(CopyDataPayload { url, files })
}

#[cfg(test)]
mod tests {
    use super::*;
    use proptest::prelude::*;

    #[test]
    fn scheme_validation_normalizes_and_blocks_forbidden() {
        assert_eq!(
            normalize_and_validate_scheme("MyApp+v2.1-beta"),
            Ok("myapp+v2.1-beta".to_owned())
        );
        assert_eq!(normalize_and_validate_scheme(""), Err(SchemeError::Empty));
        assert_eq!(
            normalize_and_validate_scheme("c"),
            Err(SchemeError::TooShort { len: 1, min: 2 })
        );
        assert!(matches!(
            normalize_and_validate_scheme(&"a".repeat(33)),
            Err(SchemeError::TooLong { len: 33, max: 32 })
        ));
        assert_eq!(
            normalize_and_validate_scheme("1app"),
            Err(SchemeError::InvalidStartChar('1'))
        );
        assert_eq!(
            normalize_and_validate_scheme("my_app"),
            Err(SchemeError::InvalidChar('_'))
        );

        for &forbidden in FORBIDDEN_SCHEMES {
            assert_eq!(
                normalize_and_validate_scheme(forbidden),
                Err(SchemeError::ForbiddenScheme(forbidden.to_owned()))
            );
            assert_eq!(
                normalize_and_validate_scheme(&forbidden.to_ascii_uppercase()),
                Err(SchemeError::ForbiddenScheme(forbidden.to_owned()))
            );
        }
    }

    #[test]
    fn scheme_allowlist_caps_count_and_rejects_duplicates() {
        let dup = SchemeAllowlist::from_declared(["myapp", "MYAPP"]);
        assert_eq!(dup, Err(SchemeError::DuplicateScheme("myapp".to_owned())));

        let too_many: Vec<String> = (0..=MAX_URL_SCHEMES).map(|i| format!("s{i:02}")).collect();
        assert!(matches!(
            SchemeAllowlist::from_declared(too_many),
            Err(SchemeError::TooManySchemes { count: 17, max: 16 })
        ));
    }

    #[test]
    fn classify_separates_allowlisted_urls_rejects_bad_schemes_and_caps_files() {
        let policy = LaunchPolicy {
            url_schemes: SchemeAllowlist::from_declared(["roc-todos", "myapp"]).unwrap(),
            accept_launch_files: true,
            max_launch_files: 2,
        };

        let args = [
            "--verbose",
            "https://evil.example/x",
            "file:///C:/Windows/win.ini",
            "ROC-TODOS://task/42?view=detail",
            "myapp://ignored-second-url",
            r"C:\Users\alice\first.txt",
            r"D:\Docs\second.csv",
            r"E:\Extra\third.csv",
            r"\\server\share\fourth.csv",
        ];

        let classified = classify_launch_args(args, &policy);
        assert_eq!(
            classified.url.as_deref(),
            Some("ROC-TODOS://task/42?view=detail")
        );
        assert_eq!(
            classified.launch_files,
            vec![
                r"C:\Users\alice\first.txt".to_owned(),
                r"D:\Docs\second.csv".to_owned(),
            ]
        );
        assert_eq!(classified.refused_count, 2);
        assert_eq!(classified.rejected_urls, 2);
    }

    #[test]
    fn classify_ignores_files_when_disabled() {
        let policy = LaunchPolicy {
            url_schemes: SchemeAllowlist::from_declared(["myapp"]).unwrap(),
            accept_launch_files: false,
            max_launch_files: MAX_LAUNCH_FILES,
        };
        let classified = classify_launch_args([r"C:\a.txt", "myapp://open"], &policy);
        assert_eq!(classified.url.as_deref(), Some("myapp://open"));
        assert!(classified.launch_files.is_empty());
        assert_eq!(classified.refused_count, 0);
    }

    #[test]
    fn single_instance_names_are_deterministic_and_session_scoped() {
        let m1 = single_instance_mutex_name("Acme.Todos");
        let m2 = single_instance_mutex_name("Acme.Todos");
        let m3 = single_instance_mutex_name("Acme.Notes");
        assert_eq!(m1, m2);
        assert_ne!(m1, m3);
        assert!(m1.starts_with("Local\\roc-nw-si-"));
        assert_eq!(m1.len(), "Local\\roc-nw-si-".len() + 32);

        let c1 = single_instance_ipc_class("Acme.Todos");
        assert!(c1.starts_with("RocSingleInstance_"));
        assert_eq!(c1.len(), "RocSingleInstance_".len() + 32);
    }

    #[test]
    fn copydata_framing_roundtrips_and_enforces_caps() {
        let payload = CopyDataPayload {
            url: Some("myapp://doc/9".to_owned()),
            files: vec![
                r"C:\Users\alice\a.txt".to_owned(),
                r"C:\Users\alice\日本語.txt".to_owned(),
            ],
        };
        let encoded = encode_copydata_payload(&payload).unwrap();
        let decoded = decode_copydata_payload(COPYDATA_MAGIC, &encoded).unwrap();
        assert_eq!(decoded, payload);

        // Wrong magic
        assert_eq!(
            decode_copydata_payload(0x1234, &encoded),
            Err(CopyDataError::InvalidMagic(0x1234))
        );

        // Trailing bytes rejected
        let mut with_extra = encoded.clone();
        with_extra.push(0);
        assert_eq!(
            decode_copydata_payload(COPYDATA_MAGIC, &with_extra),
            Err(CopyDataError::TrailingBytes { extra: 1 })
        );

        // Truncated rejected
        assert_eq!(
            decode_copydata_payload(COPYDATA_MAGIC, &encoded[..encoded.len() - 1]),
            Err(CopyDataError::Truncated)
        );

        // Unsupported version rejected
        let mut bad_ver = encoded.clone();
        bad_ver[0] = 2;
        assert_eq!(
            decode_copydata_payload(COPYDATA_MAGIC, &bad_ver),
            Err(CopyDataError::UnsupportedVersion(2))
        );

        // Reserved flag bit rejected
        let mut bad_flags = encoded;
        bad_flags[1] = 0x02;
        assert_eq!(
            decode_copydata_payload(COPYDATA_MAGIC, &bad_flags),
            Err(CopyDataError::InvalidFlags(0x02))
        );

        // Oversized payload rejected on both encode and decode
        let huge = CopyDataPayload {
            url: None,
            files: vec!["x".repeat(2000); 40], // 80_000+ bytes > 65_536
        };
        assert!(matches!(
            encode_copydata_payload(&huge),
            Err(CopyDataError::PayloadTooLarge { .. })
        ));
        let oversized_raw = vec![0u8; MAX_COPYDATA_BYTES + 1];
        assert!(matches!(
            decode_copydata_payload(COPYDATA_MAGIC, &oversized_raw),
            Err(CopyDataError::PayloadTooLarge { .. })
        ));
    }

    #[test]
    fn classify_handles_opaque_uris_control_chars_and_focus_only_copydata() {
        let policy = LaunchPolicy {
            url_schemes: SchemeAllowlist::from_declared(["myapp"]).unwrap(),
            accept_launch_files: true,
            max_launch_files: MAX_LAUNCH_FILES,
        };

        // Opaque URI with control char is rejected; clean opaque URI is accepted
        let classified = classify_launch_args(
            [
                "myapp:bad\nurl",
                "myapp:invoice/42",
                "relative.txt",
                "c:/forward/slash.csv",
            ],
            &policy,
        );
        assert_eq!(classified.url.as_deref(), Some("myapp:invoice/42"));
        assert_eq!(classified.rejected_urls, 1);
        assert_eq!(
            classified.launch_files,
            vec!["relative.txt".to_owned(), "c:/forward/slash.csv".to_owned()]
        );

        // Focus-only empty CopyDataPayload encodes to exact 4-byte header
        let focus_only = CopyDataPayload::default();
        let bytes = encode_copydata_payload(&focus_only).unwrap();
        assert_eq!(bytes, vec![COPYDATA_VERSION, 0, 0, 0]);
        assert_eq!(
            decode_copydata_payload(COPYDATA_MAGIC, &bytes),
            Ok(focus_only)
        );
    }

    proptest! {
        #[test]
        fn prop_copydata_roundtrip(
            url in prop::option::of("[a-z]{2,8}://[A-Za-z0-9/_.?&=-]{1,128}"),
            files in prop::collection::vec("[^\\x00]{1,120}", 0..=16),
        ) {
            let payload = CopyDataPayload { url, files };
            let encoded = encode_copydata_payload(&payload);
            prop_assert!(encoded.is_ok());
            let Ok(bytes) = encoded else { return Ok(()); };
            prop_assert!(bytes.len() <= MAX_COPYDATA_BYTES);
            let decoded = decode_copydata_payload(COPYDATA_MAGIC, &bytes);
            prop_assert_eq!(decoded, Ok(payload));
        }

        #[test]
        fn prop_arbitrary_copydata_bytes_never_panic(data in prop::collection::vec(any::<u8>(), 0..=256)) {
            let _ = decode_copydata_payload(COPYDATA_MAGIC, &data);
        }

        #[test]
        fn prop_classify_never_accepts_non_allowlisted_scheme_as_url_or_file(
            scheme in prop::sample::select(FORBIDDEN_SCHEMES.to_vec()),
            rest in "[a-zA-Z0-9/_-]{1,32}",
            drive in "[A-Z]",
            file_tail in "[a-zA-Z0-9_.-]{1,24}",
        ) {
            let policy = LaunchPolicy {
                url_schemes: SchemeAllowlist::from_declared(["custom-app"]).unwrap(),
                accept_launch_files: true,
                max_launch_files: MAX_LAUNCH_FILES,
            };
            let forbidden_uri = format!("{scheme}://{rest}");
            let win_path = format!("{drive}:\\{file_tail}");
            let res = classify_launch_args([forbidden_uri.as_str(), win_path.as_str()], &policy);
            prop_assert!(res.url.is_none());
            prop_assert_eq!(res.rejected_urls, 1);
            prop_assert_eq!(res.launch_files, vec![win_path]);
            prop_assert_eq!(res.refused_count, 0);
        }
    }
}
