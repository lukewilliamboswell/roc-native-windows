//! Trace payloads: a JSON object built field by field.
//!
//! A payload has two kinds of field. Facts the host made (ids, counts,
//! sizes, names from a fixed set) are always written. Data that came from
//! the app or its user (event payloads, effect requests and answers, the
//! values of app events) follows the session's payload setting:
//!
//! - `full`: the data itself. Bytes are a string of lowercase hexadecimal
//!   digits.
//! - `hashed`: `{"len": N, "hash": "…"}`, the data's length in bytes and a
//!   hash keyed with a secret that lives only in this process, so equal
//!   data in one capture has equal hashes and nothing can be guessed from
//!   a hash after the app has exited.
//! - `none`: the field is left out.
//!
//! Data longer than `DATA_LIMIT` is written as `hashed` writes it, with
//! `"truncated": true`, at every setting.

use std::fmt::Write as _;
use std::hash::{BuildHasher, Hasher};
use std::sync::OnceLock;
use std::sync::atomic::{AtomicU8, Ordering};

/// What a payload holds of the app's and the user's data.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub(crate) enum Payloads {
    None = 0,
    Hashed = 1,
    Full = 2,
}

impl Payloads {
    pub(crate) fn name(self) -> &'static str {
        match self {
            Payloads::None => "none",
            Payloads::Hashed => "hashed",
            Payloads::Full => "full",
        }
    }

    pub(crate) fn parse(text: &str) -> Option<Payloads> {
        match text {
            "none" => Some(Payloads::None),
            "hashed" => Some(Payloads::Hashed),
            "full" => Some(Payloads::Full),
            _ => None,
        }
    }
}

static PAYLOADS: AtomicU8 = AtomicU8::new(Payloads::None as u8);

/// The running session's payload setting.
pub(crate) fn payloads() -> Payloads {
    match PAYLOADS.load(Ordering::Relaxed) {
        2 => Payloads::Full,
        1 => Payloads::Hashed,
        _ => Payloads::None,
    }
}

pub(super) fn set_payloads(payloads: Payloads) {
    PAYLOADS.store(payloads as u8, Ordering::Relaxed);
}

/// The most bytes of one data field a payload holds in full.
pub(crate) const DATA_LIMIT: usize = 256 * 1024;

/// A hash of `bytes` under this process's secret key.
fn keyed_hash(bytes: &[u8]) -> u64 {
    static KEY: OnceLock<std::collections::hash_map::RandomState> = OnceLock::new();
    let mut hasher = KEY
        .get_or_init(std::collections::hash_map::RandomState::new)
        .build_hasher();
    hasher.write(bytes);
    hasher.finish()
}

/// A JSON object under construction.
pub(crate) struct Object {
    text: String,
    payloads: Payloads,
}

impl Default for Object {
    fn default() -> Self {
        Object::new()
    }
}

impl Object {
    pub(crate) fn new() -> Object {
        Object::with(payloads())
    }

    pub(crate) fn with(payloads: Payloads) -> Object {
        Object {
            text: String::new(),
            payloads,
        }
    }

    fn key(&mut self, key: &str) {
        self.text.push(if self.text.is_empty() { '{' } else { ',' });
        string(&mut self.text, key);
        self.text.push(':');
    }

    /// A number the host made.
    pub(crate) fn num(mut self, key: &str, value: u64) -> Object {
        self.key(key);
        let _ = write!(self.text, "{value}");
        self
    }

    /// A signed number the host made.
    pub(crate) fn int(mut self, key: &str, value: i64) -> Object {
        self.key(key);
        let _ = write!(self.text, "{value}");
        self
    }

    pub(crate) fn bool(mut self, key: &str, value: bool) -> Object {
        self.key(key);
        self.text.push_str(if value { "true" } else { "false" });
        self
    }

    /// Text the host made: a name from a fixed set, never user data.
    pub(crate) fn text(mut self, key: &str, value: &str) -> Object {
        self.key(key);
        string(&mut self.text, value);
        self
    }

    /// A list of texts the host made.
    pub(crate) fn texts(mut self, key: &str, values: &[String]) -> Object {
        self.key(key);
        self.text.push('[');
        for (i, value) in values.iter().enumerate() {
            if i > 0 {
                self.text.push(',');
            }
            string(&mut self.text, value);
        }
        self.text.push(']');
        self
    }

    fn hashed(&mut self, key: &str, bytes: &[u8], truncated: bool) {
        self.key(key);
        let _ = write!(
            self.text,
            "{{\"len\":{},\"hash\":\"{:016x}\"",
            bytes.len(),
            keyed_hash(bytes)
        );
        if truncated {
            self.text.push_str(",\"truncated\":true");
        }
        self.text.push('}');
    }

    /// Bytes from the app or its user.
    pub(crate) fn data_bytes(mut self, key: &str, bytes: &[u8]) -> Object {
        match self.payloads {
            Payloads::None => {}
            Payloads::Hashed => self.hashed(key, bytes, false),
            Payloads::Full if bytes.len() > DATA_LIMIT => self.hashed(key, bytes, true),
            Payloads::Full => {
                self.key(key);
                self.text.reserve(bytes.len() * 2 + 2);
                self.text.push('"');
                for byte in bytes {
                    const HEX: &[u8; 16] = b"0123456789abcdef";
                    self.text.push(HEX[usize::from(byte >> 4)] as char);
                    self.text.push(HEX[usize::from(byte & 15)] as char);
                }
                self.text.push('"');
            }
        }
        self
    }

    /// Text from the app or its user.
    pub(crate) fn data_text(mut self, key: &str, value: &str) -> Object {
        match self.payloads {
            Payloads::None => {}
            Payloads::Hashed => self.hashed(key, value.as_bytes(), false),
            Payloads::Full if value.len() > DATA_LIMIT => self.hashed(key, value.as_bytes(), true),
            Payloads::Full => {
                self.key(key);
                string(&mut self.text, value);
            }
        }
        self
    }

    /// The object's text, or an empty string when it has no field.
    pub(crate) fn finish(mut self) -> String {
        if !self.text.is_empty() {
            self.text.push('}');
        }
        self.text
    }
}

/// The value of an app's own record, as the app's platform module encoded
/// it, kept as the record's whole payload. The encoding is JSON
/// (`trace_meta.payload_encoding`). CBOR, with the roc-cbor package, is
/// the intended encoding once the Roc compiler bug that affects that
/// package is fixed: this function and its callers are where the stored
/// form changes.
///
/// `full` keeps the value itself, `hashed` keeps `{"len": N, "hash": "…"}`
/// in its place and `none` keeps nothing, which is an empty string. A
/// value longer than `DATA_LIMIT` is kept hashed with `"truncated": true`,
/// and text that is not one JSON value is kept as a JSON string, so the
/// payload always parses.
pub(crate) fn app_value(json: &str) -> String {
    app_value_with(payloads(), json)
}

fn app_value_with(payloads: Payloads, json: &str) -> String {
    let hashed = |truncated: bool| {
        let mut text = format!(
            "{{\"len\":{},\"hash\":\"{:016x}\"",
            json.len(),
            keyed_hash(json.as_bytes())
        );
        if truncated {
            text.push_str(",\"truncated\":true");
        }
        text.push('}');
        text
    };
    match payloads {
        Payloads::None => String::new(),
        Payloads::Hashed => hashed(false),
        Payloads::Full if json.len() > DATA_LIMIT => hashed(true),
        Payloads::Full if is_value(json) => json.to_owned(),
        Payloads::Full => {
            let mut text = String::new();
            string(&mut text, json);
            text
        }
    }
}

/// Append `value` as a JSON string.
pub(crate) fn string(out: &mut String, value: &str) {
    out.push('"');
    for c in value.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if u32::from(c) < 0x20 => {
                let _ = write!(out, "\\u{:04x}", u32::from(c));
            }
            c => out.push(c),
        }
    }
    out.push('"');
}

/// Whether `text` is exactly one JSON value. A structural check: strings,
/// numbers, literals, arrays and objects nest correctly and nothing
/// follows. It is what lets an app's own JSON sit inside a payload without
/// being able to break the row.
pub(crate) fn is_value(text: &str) -> bool {
    let bytes = text.as_bytes();
    let mut at = 0;
    skip_space(bytes, &mut at);
    if !value(bytes, &mut at, 0) {
        return false;
    }
    skip_space(bytes, &mut at);
    at == bytes.len()
}

fn skip_space(bytes: &[u8], at: &mut usize) {
    while matches!(bytes.get(*at), Some(b' ' | b'\n' | b'\r' | b'\t')) {
        *at += 1;
    }
}

fn value(bytes: &[u8], at: &mut usize, depth: usize) -> bool {
    if depth > 128 {
        return false;
    }
    match bytes.get(*at) {
        Some(b'"') => quoted(bytes, at),
        Some(b'{') => {
            *at += 1;
            skip_space(bytes, at);
            if bytes.get(*at) == Some(&b'}') {
                *at += 1;
                return true;
            }
            loop {
                skip_space(bytes, at);
                if !quoted(bytes, at) {
                    return false;
                }
                skip_space(bytes, at);
                if bytes.get(*at) != Some(&b':') {
                    return false;
                }
                *at += 1;
                skip_space(bytes, at);
                if !value(bytes, at, depth + 1) {
                    return false;
                }
                skip_space(bytes, at);
                match bytes.get(*at) {
                    Some(b',') => *at += 1,
                    Some(b'}') => {
                        *at += 1;
                        return true;
                    }
                    _ => return false,
                }
            }
        }
        Some(b'[') => {
            *at += 1;
            skip_space(bytes, at);
            if bytes.get(*at) == Some(&b']') {
                *at += 1;
                return true;
            }
            loop {
                skip_space(bytes, at);
                if !value(bytes, at, depth + 1) {
                    return false;
                }
                skip_space(bytes, at);
                match bytes.get(*at) {
                    Some(b',') => *at += 1,
                    Some(b']') => {
                        *at += 1;
                        return true;
                    }
                    _ => return false,
                }
            }
        }
        Some(b't') => literal(bytes, at, b"true"),
        Some(b'f') => literal(bytes, at, b"false"),
        Some(b'n') => literal(bytes, at, b"null"),
        Some(b'-' | b'0'..=b'9') => {
            let start = *at;
            while matches!(
                bytes.get(*at),
                Some(b'-' | b'+' | b'.' | b'e' | b'E' | b'0'..=b'9')
            ) {
                *at += 1;
            }
            std::str::from_utf8(&bytes[start..*at])
                .ok()
                .is_some_and(|number| number.parse::<f64>().is_ok())
        }
        _ => false,
    }
}

fn literal(bytes: &[u8], at: &mut usize, word: &[u8]) -> bool {
    if bytes[*at..].starts_with(word) {
        *at += word.len();
        true
    } else {
        false
    }
}

fn quoted(bytes: &[u8], at: &mut usize) -> bool {
    if bytes.get(*at) != Some(&b'"') {
        return false;
    }
    *at += 1;
    loop {
        match bytes.get(*at) {
            Some(b'"') => {
                *at += 1;
                return true;
            }
            Some(b'\\') => *at += 2,
            Some(byte) if *byte >= 0x20 => *at += 1,
            _ => return false,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn host_facts_are_written_at_every_setting() {
        for payloads in [Payloads::None, Payloads::Hashed, Payloads::Full] {
            let text = Object::with(payloads)
                .num("node", 4)
                .int("delta", -2)
                .bool("ends", true)
                .text("kind", "ev\"ent")
                .texts("args", &["a".to_owned(), "b\\c".to_owned()])
                .finish();
            assert_eq!(
                text,
                r#"{"node":4,"delta":-2,"ends":true,"kind":"ev\"ent","args":["a","b\\c"]}"#
            );
            assert!(is_value(&text));
        }
        assert_eq!(Object::with(Payloads::Full).finish(), "");
    }

    #[test]
    fn data_follows_the_payload_setting() {
        let build = |payloads| {
            Object::with(payloads)
                .num("node", 4)
                .data_bytes("payload", &[0, 0xab, 0xff])
                .data_text("text", "typed\n")
                .finish()
        };
        assert_eq!(
            build(Payloads::Full),
            r#"{"node":4,"payload":"00abff","text":"typed\n"}"#
        );
        assert_eq!(build(Payloads::None), r#"{"node":4}"#);
        let hashed = build(Payloads::Hashed);
        assert!(is_value(&hashed), "{hashed}");
        assert!(
            hashed.contains(r#""payload":{"len":3,"hash":""#),
            "{hashed}"
        );
        assert!(
            !hashed.contains("typed") && !hashed.contains("abff"),
            "{hashed}"
        );
        // Equal data hashes equally within the process.
        assert_eq!(hashed, build(Payloads::Hashed));
        assert_eq!(
            Object::with(Payloads::None).data_text("a", "b").finish(),
            ""
        );
    }

    #[test]
    fn an_apps_value_is_the_whole_payload() {
        let value = r#"{"Add":"Roc"}"#;
        assert_eq!(app_value_with(Payloads::Full, value), value);
        // A tag without a payload is a JSON string, not an object.
        assert_eq!(
            app_value_with(Payloads::Full, "\"Checkout\""),
            "\"Checkout\""
        );
        assert_eq!(app_value_with(Payloads::None, value), "");
        let hashed = app_value_with(Payloads::Hashed, value);
        assert!(hashed.starts_with(r#"{"len":13,"hash":""#), "{hashed}");
        assert!(is_value(&hashed) && !hashed.contains("Roc"), "{hashed}");
        assert_eq!(hashed, app_value_with(Payloads::Hashed, value));
        let long = format!("\"{}\"", "x".repeat(DATA_LIMIT));
        let kept = app_value_with(Payloads::Full, &long);
        assert!(
            kept.len() < 200 && kept.ends_with(r#","truncated":true}"#),
            "{kept}"
        );
    }

    #[test]
    fn long_data_is_hashed_and_marked() {
        let long = vec![7u8; DATA_LIMIT + 1];
        let text = Object::with(Payloads::Full)
            .data_bytes("payload", &long)
            .finish();
        assert!(text.len() < 200, "{}", text.len());
        assert!(text.contains(r#""truncated":true"#), "{text}");
        assert!(
            text.contains(&format!("\"len\":{}", DATA_LIMIT + 1)),
            "{text}"
        );
    }

    #[test]
    fn an_apps_text_cannot_break_the_payload() {
        for bad in [
            "",
            "{",
            "{\"a\":1}}",
            "1 2",
            "{\"a\":}",
            "nul",
            "\"open",
            "[1,]",
        ] {
            assert!(!is_value(bad), "{bad:?} passed");
            let text = app_value_with(Payloads::Full, bad);
            assert!(is_value(&text), "{bad:?} made {text}");
        }
        for good in [
            "null",
            " -1.5e3 ",
            "\"a\\\"b\"",
            "[]",
            "{}",
            r#"{"Add":["x",{"n":1}],"ok":true}"#,
        ] {
            assert!(is_value(good), "{good:?} failed");
        }
    }
}
