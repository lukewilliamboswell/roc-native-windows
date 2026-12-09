//! Decode a selected file while its original file capability is retained.

use super::files::{self, Entry};
use crate::Result;
use crate::raster::{BytesDecoder, MAX_ENCODED_BYTES, Pixels, supports};
use crate::wire::{Reader, service_answer};
use std::sync::Arc;

pub(super) const TIMEOUT_MS: u32 = 15_000;

// Failure codes in a decode error answer (43).
const UNREADABLE: u8 = 1;
const UNSUPPORTED_FORMAT: u8 = 2;
const TOO_LARGE: u8 = 3;
const DECODE_FAILED: u8 = 4;
/// No decoder is registered, or the decoded raster could not be handed out.
pub(super) const UNAVAILABLE: u8 = 5;
/// The decode outlived `TIMEOUT_MS`.
pub(super) const TIMED_OUT: u8 = 6;
/// The host could not run the decode: its work queue was full or the
/// decoder ended without an answer.
pub(super) const REFUSED: u8 = 7;

pub(super) struct Request {
    file: Option<Entry>,
    start: u64,
    len: u64,
}

impl Request {
    pub(super) fn read(handles: &[u64], reader: &mut Reader<'_>) -> Result<Self> {
        if handles.len() != 1 {
            return Err("decode-image expects exactly one file handle".into());
        }
        let file = files::resolve(handles[0]).ok();
        let start = reader.u64()?;
        let len = reader.u64()?;
        Ok(Self { file, start, len })
    }

    pub(super) fn decode(self, decode_bytes: BytesDecoder) -> std::result::Result<Arc<Pixels>, u8> {
        if self.len > MAX_ENCODED_BYTES as u64 {
            return Err(TOO_LARGE);
        }
        let file = self.file.ok_or(UNREADABLE)?;
        let data = file
            .read_range(self.start, self.len)
            .map_err(|_| UNREADABLE)?;
        if !supports(&data) {
            return Err(UNSUPPORTED_FORMAT);
        }
        decode_bytes(&data).map_err(|error| {
            if error.contains("dimensions exceed") {
                TOO_LARGE
            } else {
                DECODE_FAILED
            }
        })
    }
}

pub(super) fn error(code: u8) -> Vec<u8> {
    service_answer(true, 43, 0, &[code])
}

#[cfg(test)]
mod tests {
    use super::*;

    // A decode that timed out once answered the empty generic tag 7, which
    // the Roc reader's catch-all reported as Unavailable.
    #[test]
    fn decode_failures_share_the_error_tag_with_distinct_codes() {
        let codes = [
            UNREADABLE,
            UNSUPPORTED_FORMAT,
            TOO_LARGE,
            DECODE_FAILED,
            UNAVAILABLE,
            TIMED_OUT,
            REFUSED,
        ];
        assert_eq!(codes, [1, 2, 3, 4, 5, 6, 7]);
        assert_eq!(error(TIMED_OUT), service_answer(true, 43, 0, &[6]));
        let oversized = Request {
            file: None,
            start: 0,
            len: MAX_ENCODED_BYTES as u64 + 1,
        };
        assert!(matches!(
            oversized.decode(|_| unreachable!()),
            Err(TOO_LARGE)
        ));
        let missing = Request {
            file: None,
            start: 0,
            len: 1,
        };
        assert!(matches!(
            missing.decode(|_| unreachable!()),
            Err(UNREADABLE)
        ));
    }
}
