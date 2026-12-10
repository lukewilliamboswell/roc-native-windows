//! An app grants native Windows toast notifications in
//! `Grants.notifications({ app_id })`.
//!
//! `app_id` is the AppUserModelID (AUMID) bound to the process and registered
//! under `HKCU\Software\Classes\AppUserModelId\<app_id>`.

use std::fmt;

/// Minimum length in ASCII bytes of an AUMID (`app_id`).
pub const MIN_APP_ID_LEN: usize = 3;

/// Maximum length in ASCII bytes of an AUMID (`app_id`).
pub const MAX_APP_ID_LEN: usize = 128;

/// Minimum number of dot-separated segments in an AUMID.
pub const MIN_SEGMENTS: usize = 2;

/// Maximum number of dot-separated segments in an AUMID.
pub const MAX_SEGMENTS: usize = 4;

/// The validated notifications AUMID granted by `Grants.notifications`.
/// The default holds no AUMID and admits no notifications.
#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct Policy {
    app_id: Option<String>,
}

impl Policy {
    /// Validate `app_id` and build a notifications policy.
    pub fn from_app_id(app_id: &str) -> Result<Self, GrantError> {
        validate_app_id(app_id)?;
        Ok(Self {
            app_id: Some(app_id.to_owned()),
        })
    }

    /// Decode the grant `Grants.notifications` sends the host (`ServiceWire.put_str`:
    /// a 32-bit little-endian byte length followed by UTF-8 bytes, with no trailing
    /// data) and validate it as [`Policy::from_app_id`] does.
    pub fn from_grant(bytes: &[u8]) -> Result<Self, GrantError> {
        let app_id = decode_str_grant(bytes).ok_or(GrantError::Malformed)?;
        Self::from_app_id(&app_id)
    }

    /// The granted AppUserModelID, if `Grants.notifications` was registered.
    #[must_use]
    pub fn app_id(&self) -> Option<&str> {
        self.app_id.as_deref()
    }
}

/// Validate a Windows AppUserModelID / application identifier:
/// - Length: 3..=128 ASCII bytes.
/// - Structure: 2 to 4 dot-separated non-empty segments (e.g. `"Acme.Ledger"` or
///   `"org.example.notes"`).
/// - Each segment starts with an ASCII letter (`A-Za-z`) and contains only
///   `[A-Za-z0-9_-]`.
pub fn validate_app_id(app_id: &str) -> Result<(), GrantError> {
    if app_id.len() < MIN_APP_ID_LEN || app_id.len() > MAX_APP_ID_LEN || !app_id.is_ascii() {
        return Err(GrantError::InvalidAppId(app_id.to_owned()));
    }
    let segments: Vec<&str> = app_id.split('.').collect();
    if !(MIN_SEGMENTS..=MAX_SEGMENTS).contains(&segments.len()) {
        return Err(GrantError::InvalidAppId(app_id.to_owned()));
    }
    for seg in segments {
        let mut bytes = seg.bytes();
        let Some(first) = bytes.next() else {
            return Err(GrantError::InvalidAppId(app_id.to_owned()));
        };
        if !first.is_ascii_alphabetic() {
            return Err(GrantError::InvalidAppId(app_id.to_owned()));
        }
        if !bytes.all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'-')) {
            return Err(GrantError::InvalidAppId(app_id.to_owned()));
        }
    }
    Ok(())
}

/// Decode a single length-prefixed UTF-8 string (`ServiceWire.put_str`) with
/// zero trailing bytes.
pub(crate) fn decode_str_grant(bytes: &[u8]) -> Option<String> {
    let (len_bytes, rest) = bytes.split_at_checked(4)?;
    let len = usize::try_from(u32::from_le_bytes(len_bytes.try_into().ok()?)).ok()?;
    let (text, tail) = rest.split_at_checked(len)?;
    if !tail.is_empty() {
        return None;
    }
    std::str::from_utf8(text).ok().map(str::to_owned)
}

/// Why a notifications grant was refused.
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum GrantError {
    /// The grant's bytes are not the encoding `Grants.notifications` sends.
    Malformed,
    /// `app_id` did not satisfy the AUMID syntax and length bounds.
    InvalidAppId(String),
}

impl fmt::Display for GrantError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Malformed => f.write_str("the platform sent a malformed notifications grant"),
            Self::InvalidAppId(text) => write!(
                f,
                "{text:?} is not a valid AppUserModelID; use 2 to 4 dot-separated ASCII segments (3 to 128 bytes) starting with a letter, such as \"Acme.Notebook\""
            ),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use proptest::prelude::*;

    fn encode(app_id: &str) -> Vec<u8> {
        let mut bytes = (app_id.len() as u32).to_le_bytes().to_vec();
        bytes.extend_from_slice(app_id.as_bytes());
        bytes
    }

    #[test]
    fn valid_aumids_are_accepted() {
        for ok in [
            "a.b",
            "Acme.Ledger",
            "org.example.notes",
            "com.acme.suite.app_2-beta",
            "A1.B_2.C-3.D4",
        ] {
            let policy = Policy::from_grant(&encode(ok)).unwrap();
            assert_eq!(policy.app_id(), Some(ok));
        }
        assert_eq!(Policy::default().app_id(), None);
    }

    #[test]
    fn invalid_aumids_and_malformed_grants_are_refused() {
        let too_long = format!("A.{}", "b".repeat(127));
        for bad in [
            "",
            "a",
            "ab",
            "SingleSegment",
            "a.b.c.d.e",
            "a..b",
            ".a.b",
            "a.b.",
            "1a.b",
            "a.2b",
            "_a.b",
            "-a.b",
            "Acme.My App",
            "Acme/App",
            "Acme\\App",
            "Acme:App",
            "Acme.App\0",
            "Acme.App\n",
            "Acme.Café",
            too_long.as_str(),
        ] {
            assert_eq!(
                Policy::from_app_id(bad),
                Err(GrantError::InvalidAppId(bad.to_owned())),
                "{bad:?}"
            );
        }

        let valid = encode("Acme.Ledger");
        for cut in 0..valid.len() {
            assert_eq!(
                Policy::from_grant(&valid[..cut]),
                Err(GrantError::Malformed)
            );
        }
        let mut trailing = valid;
        trailing.push(0);
        assert_eq!(Policy::from_grant(&trailing), Err(GrantError::Malformed));
        assert_eq!(
            Policy::from_grant(&[2, 0, 0, 0, 0xff, 0xfe]),
            Err(GrantError::Malformed)
        );
    }

    proptest! {
        #[test]
        fn valid_generated_aumids_always_pass(
            segs in prop::collection::vec("[A-Za-z][A-Za-z0-9_-]{0,15}", 2..=4)
        ) {
            let id = segs.join(".");
            prop_assume!((MIN_APP_ID_LEN..=MAX_APP_ID_LEN).contains(&id.len()));
            let policy = Policy::from_grant(&encode(&id)).unwrap();
            prop_assert_eq!(policy.app_id(), Some(id.as_str()));
        }

        #[test]
        fn arbitrary_strings_with_disallowed_chars_fail(
            prefix in "[A-Za-z]{1,6}",
            bad in prop::sample::select(vec![' ', '/', '\\', ':', '\0', '\n', '\r', '\t', '!', '@', '#']),
            suffix in "[A-Za-z]{1,6}",
        ) {
            let id = format!("{prefix}.{bad}{suffix}");
            prop_assert!(Policy::from_app_id(&id).is_err());
        }
    }
}
