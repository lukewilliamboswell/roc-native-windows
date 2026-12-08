//! An app grants exact HTTP origins in `Win.Features.http({ origins })`.
//! The same parsed target is used for policy decisions and WinHTTP
//! connection parameters.

use std::collections::BTreeSet;
use std::fmt;
use std::io;
use std::net::Ipv4Addr;
use std::sync::Arc;

const MAX_URL_BYTES: usize = 16 * 1024;

/// The most origins one grant may list.
pub const MAX_ORIGINS: usize = 64;

/// The exact origins an app may reach over HTTP. The default admits none.
#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct Policy(Arc<BTreeSet<Origin>>);

impl Policy {
    /// Validate and canonicalise the origins an app wrote. An origin is a
    /// scheme, an ASCII DNS name or IPv4 address, and an optional port,
    /// with nothing after it. Two origins that canonicalise to one are
    /// refused, as is a list of more than [`MAX_ORIGINS`].
    pub fn from_origins<S: AsRef<str>>(origins: &[S]) -> Result<Self, GrantError> {
        if origins.len() > MAX_ORIGINS {
            return Err(GrantError::TooMany(origins.len()));
        }
        let mut canonical: BTreeSet<Origin> = BTreeSet::new();
        for written in origins {
            let written = written.as_ref();
            let origin =
                Origin::parse(written).map_err(|_| GrantError::NotAnOrigin(written.to_owned()))?;
            if let Some(earlier) = canonical.get(&origin) {
                return Err(GrantError::Repeated(earlier.absolute()));
            }
            canonical.insert(origin);
        }
        Ok(Self(Arc::new(canonical)))
    }

    /// Decode the grant `Win.Features.http` sends the host (a 32-bit
    /// little-endian count, then each origin as a 32-bit length and its
    /// UTF-8 bytes) and validate it as [`Policy::from_origins`] does.
    pub fn from_grant(bytes: &[u8]) -> Result<Self, GrantError> {
        Self::from_origins(&decode_origins(bytes).ok_or(GrantError::Malformed)?)
    }

    pub fn admits(&self, target: &Target) -> bool {
        self.0.contains(&target.origin)
    }
}

#[derive(Clone, Debug, Eq, Ord, PartialEq, PartialOrd)]
pub struct Origin {
    pub secure: bool,
    pub host: String,
    pub port: u16,
}

impl Origin {
    /// Parse an origin as written in a grant: `scheme://host` or
    /// `scheme://host:port`, with no user, path, query or fragment.
    pub fn parse(text: &str) -> io::Result<Self> {
        let target = Target::parse(text)?;
        match text.split_once("://") {
            Some((_, rest)) if !rest.contains(['/', '?', '#']) => Ok(target.origin),
            _ => Err(invalid("expected an origin with nothing after the port")),
        }
    }

    /// The canonical form: lower case, with the port written out.
    pub fn absolute(&self) -> String {
        let scheme = if self.secure { "https" } else { "http" };
        format!("{scheme}://{}:{}", self.host, self.port)
    }
}

pub struct Target {
    pub origin: Origin,
    pub path: String,
}

impl Target {
    pub fn parse(url: &str) -> io::Result<Self> {
        if url.len() > MAX_URL_BYTES
            || url
                .bytes()
                .any(|byte| byte <= b' ' || byte == 127 || byte == b'\\')
        {
            return Err(invalid("invalid HTTP URL"));
        }
        let (scheme, suffix) = url
            .split_once("://")
            .ok_or_else(|| invalid("expected an absolute HTTP or HTTPS URL"))?;
        let (secure, default_port) = if scheme.eq_ignore_ascii_case("https") {
            (true, 443)
        } else if scheme.eq_ignore_ascii_case("http") {
            (false, 80)
        } else {
            return Err(invalid("expected an absolute HTTP or HTTPS URL"));
        };
        let end = suffix.find(['/', '?', '#']).unwrap_or(suffix.len());
        let authority = &suffix[..end];
        let (host, port) = match authority.split_once(':') {
            Some((host, port)) if port.bytes().all(|byte| byte.is_ascii_digit()) => (
                host,
                port.parse::<u16>()
                    .map_err(|_| invalid("invalid HTTP port"))?,
            ),
            Some(_) => return Err(invalid("invalid HTTP authority")),
            None => (authority, default_port),
        };
        let host = host.to_ascii_lowercase();
        if port == 0 || !valid_host(&host) {
            return Err(invalid("expected a valid ASCII DNS name or IPv4 address"));
        }
        let path = suffix[end..].split('#').next().unwrap_or_default();
        let path = if path.starts_with('/') {
            path.to_owned()
        } else {
            format!("/{path}")
        };
        Ok(Self {
            origin: Origin { secure, host, port },
            path,
        })
    }

    pub fn absolute(&self) -> String {
        format!("{}{}", self.origin.absolute(), self.path)
    }
}

fn valid_host(host: &str) -> bool {
    if host
        .bytes()
        .all(|byte| byte.is_ascii_digit() || byte == b'.')
    {
        return host.parse::<Ipv4Addr>().is_ok();
    }
    host.len() <= 253
        && host.split('.').all(|label| {
            (1..=63).contains(&label.len())
                && !label.starts_with('-')
                && !label.ends_with('-')
                && label
                    .bytes()
                    .all(|byte| byte.is_ascii_alphanumeric() || byte == b'-')
        })
}

fn decode_origins(bytes: &[u8]) -> Option<Vec<String>> {
    fn take<'a>(bytes: &mut &'a [u8], count: usize) -> Option<&'a [u8]> {
        let (head, tail) = bytes.split_at_checked(count)?;
        *bytes = tail;
        Some(head)
    }
    fn word(bytes: &mut &[u8]) -> Option<usize> {
        let word: [u8; 4] = take(bytes, 4)?.try_into().ok()?;
        usize::try_from(u32::from_le_bytes(word)).ok()
    }
    let mut rest = bytes;
    let count = word(&mut rest)?;
    let mut origins = Vec::with_capacity(count.min(MAX_ORIGINS + 1));
    for _ in 0..count {
        let len = word(&mut rest)?;
        origins.push(String::from_utf8(take(&mut rest, len)?.to_vec()).ok()?);
    }
    rest.is_empty().then_some(origins)
}

/// Why an HTTP grant was refused.
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum GrantError {
    /// The grant's bytes are not the encoding `Win.Features.http` sends.
    Malformed,
    /// More origins than [`MAX_ORIGINS`].
    TooMany(usize),
    /// This text is not an exact HTTP or HTTPS origin.
    NotAnOrigin(String),
    /// Two entries name this origin, perhaps written differently.
    Repeated(String),
}

impl fmt::Display for GrantError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Malformed => f.write_str("the platform sent a malformed HTTP grant"),
            Self::TooMany(count) => {
                write!(f, "it lists {count} origins; list at most {MAX_ORIGINS}")
            }
            Self::NotAnOrigin(text) => write!(
                f,
                "{text:?} is not an exact origin; write a scheme, an ASCII DNS name or IPv4 address, and an optional port, such as \"https://api.example.com\""
            ),
            Self::Repeated(origin) => write!(f, "it lists the origin {origin} more than once"),
        }
    }
}

fn invalid(message: &str) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidInput, message)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn encode(origins: &[&str]) -> Vec<u8> {
        let mut bytes = (origins.len() as u32).to_le_bytes().to_vec();
        for origin in origins {
            bytes.extend((origin.len() as u32).to_le_bytes());
            bytes.extend(origin.as_bytes());
        }
        bytes
    }

    #[test]
    fn admits_only_the_granted_scheme_host_and_effective_port() {
        let policy = Policy::from_origins(&["https://example.com"]).unwrap();
        assert!(policy.admits(&Target::parse("HTTPS://EXAMPLE.com/path?query").unwrap()));
        for denied in [
            "https://example.com:444/path",
            "http://example.com/path",
            "https://example.com.example.test",
        ] {
            assert!(!policy.admits(&Target::parse(denied).unwrap()));
        }
        assert!(!Policy::default().admits(&Target::parse("https://example.com").unwrap()));
        for invalid in [
            "https://example.com@attacker.test",
            "https://@example.com",
            "https://example.com\\attacker.test",
            "http://127.1",
        ] {
            assert!(Target::parse(invalid).is_err(), "{invalid}");
        }
    }

    #[test]
    fn a_grant_is_canonical_bounded_and_free_of_repeats() {
        let policy = Policy::from_origins(&["HTTPS://Example.COM", "http://127.0.0.1:8000"]);
        assert_eq!(
            policy.unwrap(),
            Policy::from_origins(&["http://127.0.0.1:8000", "https://example.com:443"]).unwrap()
        );
        assert_eq!(
            Policy::from_origins(&["https://example.com", "https://EXAMPLE.com:443"]),
            Err(GrantError::Repeated("https://example.com:443".into()))
        );
        for text in [
            "https://user@example.com",
            "http://example.com/a",
            "http://example.com/",
            "https://example.com?q",
            "https://example.com#f",
            "ftp://example.com",
            "http://127.1",
            "http://example.com:0",
            "http://[::1]:80",
            "example.com",
            "",
        ] {
            assert_eq!(
                Policy::from_origins(&[text]),
                Err(GrantError::NotAnOrigin(text.into())),
                "{text}"
            );
        }
        let many: Vec<String> = (0..=MAX_ORIGINS)
            .map(|port| format!("http://127.0.0.1:{}", port + 1))
            .collect();
        assert!(Policy::from_origins(&many[..MAX_ORIGINS]).is_ok());
        assert_eq!(
            Policy::from_origins(&many),
            Err(GrantError::TooMany(MAX_ORIGINS + 1))
        );
        let target = Target::parse("https://Example.com?hello#ignored").unwrap();
        assert_eq!(target.absolute(), "https://example.com:443/?hello");
    }

    #[test]
    fn a_grant_decodes_exactly_or_not_at_all() {
        let bytes = encode(&["https://example.com", "http://127.0.0.1:48393"]);
        assert_eq!(
            Policy::from_grant(&bytes).unwrap(),
            Policy::from_origins(&["https://example.com", "http://127.0.0.1:48393"]).unwrap()
        );
        assert_eq!(Policy::from_grant(&encode(&[])), Ok(Policy::default()));
        for cut in 0..bytes.len() {
            assert_eq!(
                Policy::from_grant(&bytes[..cut]),
                Err(GrantError::Malformed),
                "{cut}"
            );
        }
        let mut long = bytes.clone();
        long.push(0);
        assert_eq!(Policy::from_grant(&long), Err(GrantError::Malformed));
        let mut huge = bytes;
        huge[..4].copy_from_slice(&u32::MAX.to_le_bytes());
        assert_eq!(Policy::from_grant(&huge), Err(GrantError::Malformed));
        assert_eq!(
            Policy::from_grant(&[1, 0, 0, 0, 2, 0, 0, 0, 0xff, 0xfe]),
            Err(GrantError::Malformed)
        );
    }
}
