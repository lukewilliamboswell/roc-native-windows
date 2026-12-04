//! Binary wire adapters for Windows system services (clocks, regional settings,
//! timestamp formatting, and CNG entropy).

use crate::Result;
use crate::regional::{self, FormatError, TimeZone};
use crate::wire::{Reader, put_str, service_answer};

const MAX_FORMATTED: usize = 64;
pub(super) const TIMEOUT_MS: u32 = 15_000;

// Result codes in the first byte of a regional (45) or timestamp (46) answer.
const OK: u8 = 0;
const UNAVAILABLE: u8 = 1;
/// The host could not run the request: its work queue was full or the
/// service ended without an answer.
pub(super) const REFUSED: u8 = 2;
pub(super) const TOO_LARGE: u8 = 3;
const OUTSIDE_RANGE: u8 = 4;
/// The service outlived `TIMEOUT_MS`.
pub(super) const TIMED_OUT: u8 = 5;

pub(super) fn crypto_count(handles: &[u64], reader: &mut Reader<'_>) -> Result<Option<u64>> {
    match reader.u8()? {
        1 => {
            if !handles.is_empty() {
                return Err("random bytes takes no handles".into());
            }
            reader.u64().map(Some)
        }
        _ => Err("unknown crypto request".into()),
    }
}

pub(super) fn secure_random(count: u64) -> Vec<u8> {
    if count > regional::MAX_RANDOM {
        return service_answer(true, 30, 0, &[2]);
    }
    let mut bytes = vec![0; count as usize];
    if crate::win32::crypto::random(&mut bytes) {
        service_answer(true, 28, 0, &bytes)
    } else {
        service_answer(true, 30, 0, &[6])
    }
}

pub(super) fn monotonic(code: u8, ticks: u64) -> Vec<u8> {
    if code == 0 {
        let mut body = Vec::with_capacity(9);
        body.push(0);
        body.extend_from_slice(&ticks.to_le_bytes());
        service_answer(true, 44, 0, &body)
    } else {
        service_answer(true, 44, 0, &[code])
    }
}

pub(super) fn regional_settings() -> Vec<u8> {
    let locale = regional::format_locale().or_else(|_| {
        crate::win32::locale::locale_setting(windows_sys::Win32::Globalization::LOCALE_SNAME)
    });
    match (locale, TimeZone::read()) {
        (Ok(locale), Some(zone)) => regional_answer(OK, &locale, zone.name().as_deref()),
        _ => regional_failure(UNAVAILABLE),
    }
}

pub(super) fn regional_failure(code: u8) -> Vec<u8> {
    regional_answer(code, "", None)
}

pub(super) fn regional_answer(code: u8, locale: &str, zone: Option<&str>) -> Vec<u8> {
    if code == OK {
        let mut body = vec![0];
        put_str(&mut body, locale);
        put_str(&mut body, zone.unwrap_or_default());
        service_answer(true, 45, 0, &body)
    } else {
        service_answer(true, 45, 0, &[code])
    }
}

pub(super) struct FormatRequest {
    pub(super) instants: Vec<i64>,
    pub(super) long: bool,
    pub(super) local: bool,
}

impl FormatRequest {
    pub(super) fn read(reader: &mut Reader<'_>) -> Result<Option<Self>> {
        let local = match reader.u8()? {
            0 => true,
            1 => false,
            mode => return Err(format!("unknown time zone mode {mode}")),
        };
        let long = match reader.u8()? {
            0 => false,
            1 => true,
            style => return Err(format!("unknown date format {style}")),
        };
        let count = reader.u32()? as usize;
        if count > MAX_FORMATTED {
            reader.raw(
                count
                    .checked_mul(8)
                    .ok_or("timestamp request size overflow")?,
            )?;
            return Ok(None);
        }
        let mut instants = Vec::with_capacity(count);
        for _ in 0..count {
            instants.push(reader.i64()?);
        }
        Ok(Some(Self {
            instants,
            long,
            local,
        }))
    }

    pub(super) fn format(self) -> Vec<u8> {
        match regional::format_timestamps(&self.instants, self.long, self.local) {
            Ok(parts) => formatted_answer(OK, &parts),
            Err(FormatError::Unavailable) => formatted_failure(UNAVAILABLE),
            Err(FormatError::OutsideRange) => formatted_failure(OUTSIDE_RANGE),
        }
    }
}

pub(super) fn formatted_failure(code: u8) -> Vec<u8> {
    formatted_answer(code, &[])
}

pub(super) fn formatted_answer(code: u8, parts: &[(String, String)]) -> Vec<u8> {
    if code == OK {
        let mut body = vec![0];
        body.extend_from_slice(&(parts.len() as u32).to_le_bytes());
        for (date, time) in parts {
            put_str(&mut body, date);
            put_str(&mut body, time);
        }
        service_answer(true, 46, 0, &body)
    } else {
        service_answer(true, 46, 0, &[code])
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn random_size_and_result_are_framed() {
        assert_eq!(secure_random(0), service_answer(true, 28, 0, &[]));
        assert_eq!(secure_random(65_537), service_answer(true, 30, 0, &[2]));
        let first = secure_random(65_536);
        let second = secure_random(65_536);
        assert_eq!(first.len(), 65_536 + 12);
        assert!(first.starts_with(&[32, 1, 28, 0]));
        assert!(second.starts_with(&[32, 1, 28, 0]));
        assert_ne!(first, second);
    }

    #[test]
    fn formatting_preserves_signed_values_and_frames_binary_answers() {
        let mut bytes = vec![1, 1];
        bytes.extend_from_slice(&2u32.to_le_bytes());
        bytes.extend_from_slice(&(-1i64).to_le_bytes());
        bytes.extend_from_slice(&123i64.to_le_bytes());
        let mut reader = Reader::new(&bytes);
        let format = FormatRequest::read(&mut reader).unwrap().unwrap();
        assert!(reader.done());
        assert!(format.long && !format.local);
        assert_eq!(format.instants, [-1, 123]);

        let answer = formatted_answer(0, &[("2026-12-01".into(), "09:30".into())]);
        assert!(answer.starts_with(&[32, 1, 46, 0]));
        assert_eq!(monotonic(0, 42)[12..], [0, 42, 0, 0, 0, 0, 0, 0, 0]);
        assert!(regional_answer(0, "en-AU", Some("UTC")).starts_with(&[32, 1, 45, 0]));
    }
}
