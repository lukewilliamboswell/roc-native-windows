//! An app grants single-instance session coordination in
//! `Grants.single_instance({ app_id })`.
//!
//! `app_id` identifies the per-session named mutex and `HWND_MESSAGE` IPC
//! class used to forward subsequent launches to the primary instance.

use crate::notifications::{decode_str_grant, validate_app_id};
use std::fmt;

/// The validated single-instance application identifier granted by
/// `Grants.single_instance`. The default holds no ID and disables
/// single-instance coordination.
#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct Policy {
    app_id: Option<String>,
}

impl Policy {
    /// Validate `app_id` and build a single-instance policy.
    pub fn from_app_id(app_id: &str) -> Result<Self, GrantError> {
        validate_app_id(app_id).map_err(|_| GrantError::InvalidAppId(app_id.to_owned()))?;
        Ok(Self {
            app_id: Some(app_id.to_owned()),
        })
    }

    /// Decode the grant `Grants.single_instance` sends the host
    /// (`ServiceWire.put_str`: a 32-bit little-endian length followed by UTF-8
    /// bytes, with no trailing data) and validate it as [`Policy::from_app_id`]
    /// does.
    pub fn from_grant(bytes: &[u8]) -> Result<Self, GrantError> {
        let app_id = decode_str_grant(bytes).ok_or(GrantError::Malformed)?;
        Self::from_app_id(&app_id)
    }

    /// The granted application identifier, if `Grants.single_instance` was registered.
    #[must_use]
    pub fn app_id(&self) -> Option<&str> {
        self.app_id.as_deref()
    }
}

/// Why a single-instance grant was refused.
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum GrantError {
    /// The grant's bytes are not the encoding `Grants.single_instance` sends.
    Malformed,
    /// `app_id` did not satisfy the application identifier syntax and length bounds.
    InvalidAppId(String),
}

impl fmt::Display for GrantError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Malformed => f.write_str("the platform sent a malformed single_instance grant"),
            Self::InvalidAppId(text) => write!(
                f,
                "{text:?} is not a valid single_instance app_id; use 2 to 4 dot-separated ASCII segments (3 to 128 bytes) starting with a letter, such as \"Acme.Notebook\""
            ),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn encode(app_id: &str) -> Vec<u8> {
        let mut bytes = (app_id.len() as u32).to_le_bytes().to_vec();
        bytes.extend_from_slice(app_id.as_bytes());
        bytes
    }

    #[test]
    fn validates_and_decodes_single_instance_app_ids() {
        let policy = Policy::from_grant(&encode("Acme.Todos")).unwrap();
        assert_eq!(policy.app_id(), Some("Acme.Todos"));
        assert_eq!(Policy::default().app_id(), None);

        assert_eq!(
            Policy::from_app_id("bad id"),
            Err(GrantError::InvalidAppId("bad id".to_owned()))
        );
        assert_eq!(Policy::from_grant(&[1, 0, 0]), Err(GrantError::Malformed));
        let mut trailing = encode("Acme.Todos");
        trailing.push(0);
        assert_eq!(Policy::from_grant(&trailing), Err(GrantError::Malformed));
    }
}
