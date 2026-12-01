//! Decode a selected file while its original file capability is retained.

use super::files::{self, Entry};
use crate::Result;
use crate::raster::{BytesDecoder, MAX_ENCODED_BYTES, Pixels, supports};
use crate::wire::{Reader, service_answer};
use std::sync::Arc;

pub(super) const TIMEOUT_MS: u32 = 15_000;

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
            return Err(3);
        }
        let file = self.file.ok_or(1)?;
        let data = file.read_range(self.start, self.len).map_err(|_| 1)?;
        if !supports(&data) {
            return Err(2);
        }
        decode_bytes(&data).map_err(|error| {
            if error.contains("dimensions exceed") {
                3
            } else {
                4
            }
        })
    }
}

pub(super) fn error(code: u8) -> Vec<u8> {
    service_answer(true, 43, 0, &[code])
}
