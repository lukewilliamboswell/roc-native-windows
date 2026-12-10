//! Binary wire adapters for Windows system services (clocks, regional settings,
//! timestamp formatting, CNG entropy, and machine identity).

use crate::Result;
use crate::regional::{self, FormatError, TimeZone};
use crate::wire::{Reader, put_str, service_answer};

pub(super) const MACHINE_ID_KIND: u16 = 61;
const MACHINE_ID_TAG: u16 = 86;
pub(super) const LOCALE_INFO_KIND: u16 = 62;
const LOCALE_INFO_TAG: u16 = 87;
const SPEC_DEFAULT_MACHINE_ID_SEED: &str = "roc-native-windows-spec-machine";
const MAX_FORMATTED: usize = 64;
pub(super) const TIMEOUT_MS: u32 = 15_000;

// Result codes in the first byte of regional (45), timestamp (46), machine id (86),
// or locale info (87) answers.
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

pub(super) fn locale_info() -> Vec<u8> {
    match regional::locale_info() {
        Ok(info) => locale_info_answer(OK, Some(&info)),
        Err(_) => locale_info_failure(UNAVAILABLE),
    }
}

pub(super) fn locale_info_failure(code: u8) -> Vec<u8> {
    locale_info_answer(code, None)
}

pub(super) fn locale_info_answer(code: u8, info: Option<&regional::LocaleInfo>) -> Vec<u8> {
    if code == OK
        && let Some(info) = info
    {
        let mut body = vec![OK];
        put_str(&mut body, &info.locale_tag);
        put_str(&mut body, &info.decimal_separator);
        put_str(&mut body, &info.grouping_separator);
        put_str(&mut body, &info.grouping);
        put_str(&mut body, &info.currency_symbol);
        body.push(info.currency_decimals);
        body.push(info.currency_positive_format);
        body.push(info.currency_negative_format);
        put_str(&mut body, &info.negative_sign);
        put_str(&mut body, &info.list_separator);
        put_str(&mut body, &info.short_date_pattern);
        put_str(&mut body, &info.short_time_pattern);
        put_str(&mut body, &info.percent_symbol);
        body.push(info.first_day_of_week);
        service_answer(true, LOCALE_INFO_TAG, 0, &body)
    } else {
        service_answer(true, LOCALE_INFO_TAG, 0, &[code])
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

pub(super) fn machine_id() -> Vec<u8> {
    match read_machine_guid().and_then(|guid| fingerprint_from_guid(&guid)) {
        Some(fingerprint) => machine_id_answer(OK, &fingerprint),
        None => machine_id_failure(UNAVAILABLE),
    }
}

pub(super) fn spec_default_machine_id() -> String {
    hex_sha256(SPEC_DEFAULT_MACHINE_ID_SEED.as_bytes())
        .expect("Windows CNG SHA-256 must be available for spec machine id")
}

pub(super) fn machine_id_failure(code: u8) -> Vec<u8> {
    machine_id_answer(code, "")
}

pub(super) fn machine_id_answer(code: u8, fingerprint: &str) -> Vec<u8> {
    if code == OK {
        let mut body = vec![OK];
        put_str(&mut body, fingerprint);
        service_answer(true, MACHINE_ID_TAG, 0, &body)
    } else {
        service_answer(true, MACHINE_ID_TAG, 0, &[code])
    }
}

fn fingerprint_from_guid(guid: &str) -> Option<String> {
    let trimmed = guid.trim();
    if trimmed.is_empty() {
        return None;
    }
    hex_sha256(trimmed.as_bytes())
}

fn hex_sha256(bytes: &[u8]) -> Option<String> {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let digest = crate::win32::crypto::sha256(bytes)?;
    let mut out = String::with_capacity(64);
    for byte in digest {
        out.push(HEX[(byte >> 4) as usize] as char);
        out.push(HEX[(byte & 0x0f) as usize] as char);
    }
    Some(out)
}

fn read_machine_guid() -> Option<String> {
    use std::ptr::{null, null_mut};
    use windows_sys::Win32::Foundation::{ERROR_MORE_DATA, ERROR_SUCCESS};
    use windows_sys::Win32::System::Registry::{
        HKEY, HKEY_LOCAL_MACHINE, KEY_READ, KEY_WOW64_64KEY, RRF_RT_REG_SZ, RegCloseKey,
        RegGetValueW, RegOpenKeyExW,
    };
    use windows_sys::core::w;

    struct RegKey(HKEY);
    impl Drop for RegKey {
        fn drop(&mut self) {
            // SAFETY: `self.0` is an open registry key handle owned by this guard.
            unsafe {
                RegCloseKey(self.0);
            }
        }
    }

    let mut handle: HKEY = null_mut();
    // SAFETY: The subkey path is NUL-terminated UTF-16 and `handle` is writable.
    let open_status = unsafe {
        RegOpenKeyExW(
            HKEY_LOCAL_MACHINE,
            w!("SOFTWARE\\Microsoft\\Cryptography"),
            0,
            KEY_READ | KEY_WOW64_64KEY,
            &mut handle,
        )
    };
    if open_status != ERROR_SUCCESS || handle.is_null() {
        return None;
    }
    let key = RegKey(handle);
    let value_name = w!("MachineGuid");

    let mut stack_buf = [0u16; 128];
    let mut bytes = size_of_val(&stack_buf) as u32;
    // SAFETY: `key.0` is an open registry key, `value_name` is NUL-terminated UTF-16,
    // and `bytes` matches `stack_buf`'s byte capacity.
    let status = unsafe {
        RegGetValueW(
            key.0,
            null(),
            value_name,
            RRF_RT_REG_SZ,
            null_mut(),
            stack_buf.as_mut_ptr().cast(),
            &mut bytes,
        )
    };
    let raw = if status == ERROR_SUCCESS {
        decode_utf16_reg_sz(&stack_buf, bytes)?
    } else if status == ERROR_MORE_DATA && bytes > 0 {
        let units = (bytes as usize).div_ceil(size_of::<u16>());
        let mut heap_buf = vec![0u16; units];
        let mut heap_bytes = (heap_buf.len() * size_of::<u16>()) as u32;
        // SAFETY: `key.0` is open, `value_name` is NUL-terminated UTF-16, and
        // `heap_bytes` matches `heap_buf`'s byte capacity.
        let retry = unsafe {
            RegGetValueW(
                key.0,
                null(),
                value_name,
                RRF_RT_REG_SZ,
                null_mut(),
                heap_buf.as_mut_ptr().cast(),
                &mut heap_bytes,
            )
        };
        if retry != ERROR_SUCCESS {
            return None;
        }
        decode_utf16_reg_sz(&heap_buf, heap_bytes)?
    } else {
        return None;
    };

    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }
    Some(trimmed.to_owned())
}

fn decode_utf16_reg_sz(buf: &[u16], bytes: u32) -> Option<String> {
    let units = ((bytes as usize) / size_of::<u16>()).min(buf.len());
    let slice = &buf[..units];
    let len = slice.iter().position(|&c| c == 0).unwrap_or(slice.len());
    String::from_utf16(&slice[..len]).ok()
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

    #[test]
    fn machine_id_hashes_trimmed_guid_and_frames_tag_86() {
        // SHA-256("abc") = ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad
        assert_eq!(
            fingerprint_from_guid("  abc \r\n").as_deref(),
            Some("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        );
        assert_eq!(fingerprint_from_guid("   \t\n"), None);

        let default_spec = spec_default_machine_id();
        assert_eq!(default_spec.len(), 64);
        assert!(
            default_spec
                .bytes()
                .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
        );
        assert_eq!(default_spec, spec_default_machine_id());

        let ok = machine_id_answer(OK, &default_spec);
        assert!(ok.starts_with(&[32, 1, 86, 0]));
        assert_eq!(ok[12], OK);
        let mut reader = Reader::new(&ok[13..]);
        assert_eq!(reader.string().unwrap(), default_spec);
        assert!(reader.done());

        assert_eq!(
            machine_id_failure(UNAVAILABLE),
            service_answer(true, 86, 0, &[1])
        );
        assert_eq!(
            machine_id_failure(REFUSED),
            service_answer(true, 86, 0, &[2])
        );
    }

    #[test]
    fn live_machine_id_returns_stable_64_char_lowercase_hex() {
        let first = machine_id();
        let second = machine_id();
        assert_eq!(first, second);
        assert!(first.starts_with(&[32, 1, 86, 0]));
        assert_eq!(first[12], OK);
        let mut reader = Reader::new(&first[13..]);
        let fingerprint = reader.string().unwrap();
        assert!(reader.done());
        assert_eq!(fingerprint.len(), 64);
        assert!(
            fingerprint
                .bytes()
                .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
        );
    }

    #[test]
    fn locale_info_round_trips_all_fields_and_frames_tag_87() {
        let sample = regional::LocaleInfo {
            locale_tag: "de-DE".into(),
            decimal_separator: ",".into(),
            grouping_separator: ".".into(),
            grouping: "3;0".into(),
            currency_symbol: "€".into(),
            currency_decimals: 2,
            currency_positive_format: 3,
            currency_negative_format: 8,
            negative_sign: "-".into(),
            list_separator: ";".into(),
            short_date_pattern: "dd.MM.yyyy".into(),
            short_time_pattern: "HH:mm".into(),
            percent_symbol: "%".into(),
            first_day_of_week: 0,
        };
        let encoded = locale_info_answer(OK, Some(&sample));
        assert!(encoded.starts_with(&[32, 1, 87, 0]));
        assert_eq!(encoded[12], OK);

        let mut reader = Reader::new(&encoded[13..]);
        let decoded = regional::LocaleInfo {
            locale_tag: reader.string().unwrap().to_owned(),
            decimal_separator: reader.string().unwrap().to_owned(),
            grouping_separator: reader.string().unwrap().to_owned(),
            grouping: reader.string().unwrap().to_owned(),
            currency_symbol: reader.string().unwrap().to_owned(),
            currency_decimals: reader.u8().unwrap(),
            currency_positive_format: reader.u8().unwrap(),
            currency_negative_format: reader.u8().unwrap(),
            negative_sign: reader.string().unwrap().to_owned(),
            list_separator: reader.string().unwrap().to_owned(),
            short_date_pattern: reader.string().unwrap().to_owned(),
            short_time_pattern: reader.string().unwrap().to_owned(),
            percent_symbol: reader.string().unwrap().to_owned(),
            first_day_of_week: reader.u8().unwrap(),
        };
        assert!(reader.done());
        assert_eq!(decoded, sample);

        assert_eq!(
            locale_info_failure(UNAVAILABLE),
            service_answer(true, 87, 0, &[1])
        );
        assert_eq!(
            locale_info_failure(REFUSED),
            service_answer(true, 87, 0, &[2])
        );
        assert_eq!(
            locale_info_failure(TIMED_OUT),
            service_answer(true, 87, 0, &[5])
        );

        let live = locale_info();
        assert!(live.starts_with(&[32, 1, 87, 0]));
        assert_eq!(live[12], OK);
        let mut live_reader = Reader::new(&live[13..]);
        let live_tag = live_reader.string().unwrap();
        assert!(!live_tag.is_empty());
        let _decimal = live_reader.string().unwrap();
        let _grouping_sep = live_reader.string().unwrap();
        let _grouping = live_reader.string().unwrap();
        let _currency = live_reader.string().unwrap();
        let _decimals = live_reader.u8().unwrap();
        let _pos_fmt = live_reader.u8().unwrap();
        let _neg_fmt = live_reader.u8().unwrap();
        let _neg_sign = live_reader.string().unwrap();
        let _list_sep = live_reader.string().unwrap();
        let _short_date = live_reader.string().unwrap();
        let _short_time = live_reader.string().unwrap();
        assert!(!live_reader.string().unwrap().is_empty());
        assert!(live_reader.u8().unwrap() <= 6);
        assert!(live_reader.done());
    }
}
