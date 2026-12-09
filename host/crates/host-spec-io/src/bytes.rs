//! How a fixture writes bytes: `text "..."` with escapes, or `hex ...`.
//!
//! A transcript holds arbitrary bytes (LDAP is BER, not text), so every
//! frame has an exact byte form. `text` is for frames a person reads:
//! printable ASCII, with `\r`, `\n`, `\t`, `\\`, `\"` and `\xHH` escapes.
//! `hex` is pairs of hexadecimal digits, with any spaces between pairs.
//! The recorder picks `text` when a frame is readable and `hex` otherwise;
//! both decode to the same bytes.

/// Why a byte field could not be read.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum BytesError {
    /// The field is neither `text "..."` nor `hex ...`.
    UnknownEncoding,
    /// A `text` field is not one quoted string.
    Unquoted,
    UnknownEscape,
    /// A `hex` field holds a non-hex character or an odd number of digits.
    BadHex,
}

impl std::fmt::Display for BytesError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(match self {
            BytesError::UnknownEncoding => "expected text \"...\" or hex ...",
            BytesError::Unquoted => "expected one quoted string after text",
            BytesError::UnknownEscape => "unknown escape; use \\r \\n \\t \\\\ \\\" or \\xHH",
            BytesError::BadHex => "expected pairs of hexadecimal digits",
        })
    }
}

/// Reads `text "..."` or `hex ...`.
pub fn decode(field: &str) -> Result<Vec<u8>, BytesError> {
    let field = field.trim();
    if let Some(rest) = field.strip_prefix("text")
        && rest.starts_with([' ', '\t'])
    {
        return decode_text(rest.trim());
    }
    if let Some(rest) = field.strip_prefix("hex")
        && (rest.is_empty() || rest.starts_with([' ', '\t']))
    {
        return decode_hex(rest);
    }
    Err(BytesError::UnknownEncoding)
}

fn decode_text(quoted: &str) -> Result<Vec<u8>, BytesError> {
    let inner = quoted
        .strip_prefix('"')
        .and_then(|s| s.strip_suffix('"'))
        .ok_or(BytesError::Unquoted)?;
    let mut out = Vec::with_capacity(inner.len());
    let mut bytes = inner.bytes();
    while let Some(b) = bytes.next() {
        match b {
            b'"' => return Err(BytesError::Unquoted),
            b'\\' => out.push(match bytes.next() {
                Some(b'r') => b'\r',
                Some(b'n') => b'\n',
                Some(b't') => b'\t',
                Some(b'\\') => b'\\',
                Some(b'"') => b'"',
                Some(b'x') => {
                    let hi = bytes.next().and_then(hex_digit);
                    let lo = bytes.next().and_then(hex_digit);
                    match (hi, lo) {
                        (Some(hi), Some(lo)) => (hi << 4) | lo,
                        _ => return Err(BytesError::UnknownEscape),
                    }
                }
                _ => return Err(BytesError::UnknownEscape),
            }),
            b => out.push(b),
        }
    }
    Ok(out)
}

fn decode_hex(digits: &str) -> Result<Vec<u8>, BytesError> {
    let mut out = Vec::new();
    for group in digits.split_ascii_whitespace() {
        let group = group.as_bytes();
        if group.len() % 2 != 0 {
            return Err(BytesError::BadHex);
        }
        for pair in group.chunks(2) {
            match (hex_digit(pair[0]), hex_digit(pair[1])) {
                (Some(hi), Some(lo)) => out.push((hi << 4) | lo),
                _ => return Err(BytesError::BadHex),
            }
        }
    }
    Ok(out)
}

fn hex_digit(b: u8) -> Option<u8> {
    match b {
        b'0'..=b'9' => Some(b - b'0'),
        b'a'..=b'f' => Some(b - b'a' + 10),
        b'A'..=b'F' => Some(b - b'A' + 10),
        _ => None,
    }
}

/// Whether a frame reads well as `text`: it is not empty, and every byte is
/// printable ASCII, a line break or a tab.
pub fn readable(bytes: &[u8]) -> bool {
    !bytes.is_empty()
        && bytes
            .iter()
            .all(|&b| matches!(b, b' '..=b'~' | b'\r' | b'\n' | b'\t'))
}

/// The field the recorder writes for these bytes: `text` when
/// [`readable`], otherwise `hex`.
pub fn encode(bytes: &[u8]) -> String {
    if readable(bytes) {
        encode_text(bytes)
    } else {
        encode_hex(bytes)
    }
}

/// `text "..."`, escaping what must be escaped.
pub fn encode_text(bytes: &[u8]) -> String {
    let mut out = String::from("text \"");
    for &b in bytes {
        match b {
            b'\r' => out.push_str("\\r"),
            b'\n' => out.push_str("\\n"),
            b'\t' => out.push_str("\\t"),
            b'\\' => out.push_str("\\\\"),
            b'"' => out.push_str("\\\""),
            b' '..=b'~' => out.push(b as char),
            _ => out.push_str(&format!("\\x{b:02x}")),
        }
    }
    out.push('"');
    out
}

/// `hex ...`, in groups of eight bytes.
pub fn encode_hex(bytes: &[u8]) -> String {
    let mut out = String::from("hex");
    for group in bytes.chunks(8) {
        out.push(' ');
        for b in group {
            out.push_str(&format!("{b:02x}"));
        }
    }
    out
}

/// Up to `limit` bytes as hex pairs, for a diagnostic.
pub fn preview(bytes: &[u8], limit: usize) -> String {
    let shown: Vec<String> = bytes
        .iter()
        .take(limit)
        .map(|b| format!("{b:02x}"))
        .collect();
    let more = if bytes.len() > limit { " ..." } else { "" };
    format!("{}{more}", shown.join(" "))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn text_escapes() {
        assert_eq!(
            decode(r#"text "a\r\n\t\\\"\x00\xff""#).unwrap(),
            b"a\r\n\t\\\"\x00\xff"
        );
        assert_eq!(decode(r#"text """#).unwrap(), b"");
        assert_eq!(decode(r#"text "a"b""#), Err(BytesError::Unquoted));
        assert_eq!(decode(r#"text "\q""#), Err(BytesError::UnknownEscape));
        assert_eq!(decode(r#"text "\x4""#), Err(BytesError::UnknownEscape));
        assert_eq!(decode("text abc"), Err(BytesError::Unquoted));
    }

    #[test]
    fn hex_groups() {
        assert_eq!(decode("hex 300c 02 01 01").unwrap(), [0x30, 0x0c, 2, 1, 1]);
        assert_eq!(decode("hex").unwrap(), b"");
        assert_eq!(decode("hex 3"), Err(BytesError::BadHex));
        assert_eq!(decode("hex zz"), Err(BytesError::BadHex));
        assert_eq!(decode("base64 AA=="), Err(BytesError::UnknownEncoding));
        assert_eq!(decode("textual \"a\""), Err(BytesError::UnknownEncoding));
    }

    #[test]
    fn encoding_picks_text_for_readable_frames() {
        assert_eq!(encode(b"OK\r\n"), r#"text "OK\r\n""#);
        assert_eq!(encode(&[0x30, 0x0c]), "hex 300c");
        assert_eq!(encode(b""), "hex");
        assert_eq!(preview(&[1, 2, 3], 2), "01 02 ...");
    }
}
