//! PEM certificate lists, for an app's extra trusted roots.
//!
//! `connect_tls!` and `start_tls!` take extra roots as PEM bytes, which an
//! app can build in at compile time. This turns them into DER certificates
//! for the shell to put in an in-memory store. It reads only
//! `CERTIFICATE` blocks (RFC 7468, section 5) and refuses anything it does
//! not understand rather than skip it: a root list that silently lost an
//! entry would fail later, far from the cause.

/// Why a PEM root list was refused.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PemError {
    /// No `CERTIFICATE` block at all.
    NoCertificates,
    /// A block other than `CERTIFICATE`, such as a private key. The
    /// ordinal is the block's position, counting from 1.
    UnexpectedBlock { block: usize },
    /// A `BEGIN` with no matching `END`.
    Unterminated { block: usize },
    /// The block's body is not base64.
    BadBase64 { block: usize },
}

/// The most certificates one list may hold.
pub const MAX_ROOTS: usize = 64;

const BEGIN: &str = "-----BEGIN ";
const END: &str = "-----END ";
const DASHES: &str = "-----";

/// The DER bytes of each `CERTIFICATE` block, in order. Text outside
/// blocks (comments, a bundle's headings) is ignored, as RFC 7468 allows.
pub fn certificates(pem: &[u8]) -> Result<Vec<Vec<u8>>, PemError> {
    let text = String::from_utf8_lossy(pem);
    let mut found = Vec::new();
    let mut lines = text.lines().map(str::trim);
    let mut block = 0;
    while let Some(line) = lines.next() {
        let Some(label) = line
            .strip_prefix(BEGIN)
            .and_then(|rest| rest.strip_suffix(DASHES))
        else {
            continue;
        };
        block += 1;
        if label != "CERTIFICATE" || found.len() == MAX_ROOTS {
            return Err(PemError::UnexpectedBlock { block });
        }
        let end = format!("{END}{label}{DASHES}");
        let mut body = String::new();
        let mut closed = false;
        for line in lines.by_ref() {
            if line == end {
                closed = true;
                break;
            }
            if line.starts_with(BEGIN) {
                break;
            }
            body.push_str(line);
        }
        if !closed {
            return Err(PemError::Unterminated { block });
        }
        let der = base64(&body).ok_or(PemError::BadBase64 { block })?;
        if der.is_empty() {
            return Err(PemError::BadBase64 { block });
        }
        found.push(der);
    }
    if found.is_empty() {
        return Err(PemError::NoCertificates);
    }
    Ok(found)
}

fn sextet(c: u8) -> Option<u32> {
    Some(match c {
        b'A'..=b'Z' => c - b'A',
        b'a'..=b'z' => c - b'a' + 26,
        b'0'..=b'9' => c - b'0' + 52,
        b'+' => 62,
        b'/' => 63,
        _ => return None,
    } as u32)
}

/// Standard base64 with padding, whitespace already removed from line
/// ends; any other whitespace is refused.
fn base64(text: &str) -> Option<Vec<u8>> {
    let bytes = text.as_bytes();
    if !bytes.len().is_multiple_of(4) {
        return None;
    }
    let mut out = Vec::with_capacity(bytes.len() / 4 * 3);
    for (index, quad) in bytes.chunks(4).enumerate() {
        let last = index == bytes.len() / 4 - 1;
        let pad = quad.iter().rev().take_while(|&&c| c == b'=').count();
        if pad > 2 || (pad > 0 && !last) {
            return None;
        }
        let mut acc = 0u32;
        for &c in &quad[..4 - pad] {
            acc = (acc << 6) | sextet(c)?;
        }
        acc <<= 6 * pad as u32;
        let three = [(acc >> 16) as u8, (acc >> 8) as u8, acc as u8];
        out.extend_from_slice(&three[..3 - pad]);
    }
    Some(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn wrap(label: &str, body: &str) -> String {
        format!("-----BEGIN {label}-----\n{body}\n-----END {label}-----\n")
    }

    #[test]
    fn decodes_each_certificate_in_order() {
        let pem = format!(
            "a bundle heading\n{}\r\n{}",
            wrap("CERTIFICATE", "AQID"),
            wrap("CERTIFICATE", "BAUG\nBw==")
        );
        assert_eq!(
            certificates(pem.as_bytes()),
            Ok(vec![vec![1, 2, 3], vec![4, 5, 6, 7]])
        );
    }

    #[test]
    fn refuses_what_it_does_not_understand() {
        assert_eq!(certificates(b"nothing here"), Err(PemError::NoCertificates));
        let key = format!(
            "{}{}",
            wrap("CERTIFICATE", "AQID"),
            wrap("PRIVATE KEY", "AQID")
        );
        assert_eq!(
            certificates(key.as_bytes()),
            Err(PemError::UnexpectedBlock { block: 2 })
        );
        assert_eq!(
            certificates(b"-----BEGIN CERTIFICATE-----\nAQID\n"),
            Err(PemError::Unterminated { block: 1 })
        );
        for body in ["AQI", "A=ID", "AQ==AQID", "AQ I D", "A==="] {
            assert_eq!(
                certificates(wrap("CERTIFICATE", body).as_bytes()),
                Err(PemError::BadBase64 { block: 1 }),
                "{body}"
            );
        }
    }

    #[test]
    fn bounds_the_list() {
        let many = wrap("CERTIFICATE", "AQID").repeat(MAX_ROOTS + 1);
        assert_eq!(
            certificates(many.as_bytes()),
            Err(PemError::UnexpectedBlock {
                block: MAX_ROOTS + 1
            })
        );
    }

    #[test]
    fn base64_round_trips() {
        let alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
        for len in 0..40usize {
            let data: Vec<u8> = (0..len).map(|i| (i * 37 + 11) as u8).collect();
            let mut text = String::new();
            for chunk in data.chunks(3) {
                let mut acc = 0u32;
                for (i, b) in chunk.iter().enumerate() {
                    acc |= (*b as u32) << (16 - 8 * i);
                }
                for i in 0..4 {
                    if i <= chunk.len() {
                        text.push(alphabet.as_bytes()[(acc >> (18 - 6 * i)) as usize & 63] as char);
                    } else {
                        text.push('=');
                    }
                }
            }
            assert_eq!(base64(&text), Some(data));
        }
    }
}
