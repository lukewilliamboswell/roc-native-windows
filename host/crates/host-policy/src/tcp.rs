//! An app grants TCP endpoints in `Win.Features.tcp({ endpoints })`, in
//! three forms, narrowest first: an exact host and port, any host on one
//! port, and any endpoint (D10).
//!
//! The check is on the name as the app wrote it, before the name is
//! resolved, before any socket exists and before a spec's simulation: a
//! grant names hosts, not the addresses a resolver happens to return.
//!
//! # Normalisation
//!
//! Grant entries and connect targets are canonicalised by one function,
//! [`Host::parse`], so they meet in one form:
//!
//! - **Case.** A DNS name is compared in lower case (ASCII only; a name
//!   with any other letter is refused: write its `xn--` form).
//! - **A trailing dot.** One trailing dot is dropped: `example.com.` is
//!   `example.com`.
//! - **`localhost`.** The name `localhost` is a name like any other for
//!   matching: it admits neither `127.0.0.1` nor `::1`, and neither of those
//!   admits it. The host never asks DNS for it: it connects to the loopback
//!   addresses (RFC 6761, section 6.3), so a resolver cannot send a
//!   `localhost` grant elsewhere.
//! - **IPv4.** Four decimal parts with no leading zeros, as `Ipv4Addr`
//!   parses them; `127.0.0.1.`, `127.1`, `0177.0.0.1`, `0x7f000001`, and
//!   any DNS name whose rightmost label is numeric or `0x...` hex are refused.
//! - **IPv6.** Written bare (`::1`) or in brackets (`[::1]`), compared as
//!   the address (so `[0:0::1]` is `::1`). A zone (`fe80::1%3`) is refused.
//!
//! Anything else (spaces, `user@host`, a path, an empty label, a label
//! over 63 bytes) is not a host: no grant admits it.

use std::collections::BTreeSet;
use std::fmt;
use std::net::{Ipv4Addr, Ipv6Addr};
use std::sync::Arc;

/// The most endpoints one grant may list.
pub const MAX_ENDPOINTS: usize = 64;

/// A host as a grant or a connect target names it, in canonical form.
#[derive(Clone, Debug, Eq, Hash, Ord, PartialEq, PartialOrd)]
pub enum Host {
    /// A DNS name: lower case, no trailing dot. `localhost` included.
    Name(String),
    V4(Ipv4Addr),
    V6(Ipv6Addr),
}

impl Host {
    /// Canonicalise a host as written. `None` when it is not a host.
    pub fn parse(written: &str) -> Option<Self> {
        if written.is_empty()
            || written.len() > 255
            || written
                .bytes()
                .any(|b| b <= b' ' || b >= 127 || b == b'%' || b == b'/' || b == b'@')
        {
            return None;
        }
        if let Some(inner) = written.strip_prefix('[') {
            return inner
                .strip_suffix(']')?
                .parse::<Ipv6Addr>()
                .ok()
                .map(Host::V6);
        }
        if written.contains(':') {
            return written.parse::<Ipv6Addr>().ok().map(Host::V6);
        }
        // Check strict IPv4 before stripping any trailing dot so `"127.0.0.1."`
        // is refused rather than accepted as an IPv4 address.
        if let Ok(ip) = written.parse::<Ipv4Addr>() {
            return Some(Host::V4(ip));
        }
        let name = written.strip_suffix('.').unwrap_or(written);
        let name = name.to_ascii_lowercase();
        valid_dns_name(&name).then_some(Host::Name(name))
    }

    /// The canonical text: what a TLS handshake names (SNI and the name
    /// validation checks), what a spec's fixture is bound to, and what a
    /// diagnostic shows. An IPv6 address is written bare.
    pub fn text(&self) -> String {
        match self {
            Host::Name(name) => name.clone(),
            Host::V4(address) => address.to_string(),
            Host::V6(address) => address.to_string(),
        }
    }

    /// Whether this is the name `localhost`, which the host resolves to the
    /// loopback addresses itself.
    pub fn is_localhost(&self) -> bool {
        matches!(self, Host::Name(name) if name == "localhost")
    }
}

impl fmt::Display for Host {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Host::V6(address) => write!(f, "[{address}]"),
            other => f.write_str(&other.text()),
        }
    }
}

/// Whether `name` (already lowercased, trailing dot removed if allowed) is a
/// valid ASCII DNS name whose rightmost label cannot be interpreted as a
/// numeric/hex IPv4 part under WHATWG URL / BSD `inet_aton` rules.
pub(crate) fn valid_dns_name(name: &str) -> bool {
    if name.is_empty() || name.len() > 253 {
        return false;
    }
    let mut last = "";
    for label in name.split('.') {
        if !(1..=63).contains(&label.len())
            || label.starts_with('-')
            || label.ends_with('-')
            || !label
                .bytes()
                .all(|byte| byte.is_ascii_alphanumeric() || byte == b'-')
        {
            return false;
        }
        last = label;
    }
    !is_numeric_or_hex_label(last)
}

fn is_numeric_or_hex_label(label: &str) -> bool {
    !label.is_empty()
        && (label.bytes().all(|b| b.is_ascii_digit())
            || label
                .strip_prefix("0x")
                .is_some_and(|rest| rest.bytes().all(|b| b.is_ascii_hexdigit())))
}

/// One entry of a TCP grant, in canonical form.
#[derive(Clone, Debug, Eq, Hash, Ord, PartialEq, PartialOrd)]
pub enum Endpoint {
    /// `Exact(host, port)`: this host, as written after normalisation, on
    /// this port.
    Exact(Host, u16),
    /// `AnyHostOn(port)`: any host on this port.
    AnyHostOn(u16),
    /// `AnyEndpoint`: any host on any port.
    AnyEndpoint,
}

impl Endpoint {
    /// Whether this entry admits `target`.
    pub fn admits(&self, target: &Target) -> bool {
        match self {
            Endpoint::Exact(host, port) => *host == target.host && *port == target.port,
            Endpoint::AnyHostOn(port) => *port == target.port,
            Endpoint::AnyEndpoint => true,
        }
    }
}

impl fmt::Display for Endpoint {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Endpoint::Exact(host, port) => write!(f, "Exact({host}:{port})"),
            Endpoint::AnyHostOn(port) => write!(f, "AnyHostOn({port})"),
            Endpoint::AnyEndpoint => f.write_str("AnyEndpoint"),
        }
    }
}

/// A connect target, canonicalised: what the policy checks, what the host
/// resolves, and what a TLS handshake names.
#[derive(Clone, Debug, Eq, Hash, PartialEq)]
pub struct Target {
    pub host: Host,
    pub port: u16,
}

impl Target {
    /// The target of `connect!(host, port)`. `None` when `host` is not a
    /// host or `port` is zero: no grant admits it.
    pub fn parse(host: &str, port: u16) -> Option<Self> {
        (port != 0).then_some(())?;
        Some(Target {
            host: Host::parse(host)?,
            port,
        })
    }
}

/// The endpoints an app may reach over TCP. The default admits none.
#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct Policy(Arc<BTreeSet<Endpoint>>);

/// An entry as the platform sends it, before validation.
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum Written {
    Exact(String, u32),
    AnyHostOn(u32),
    AnyEndpoint,
}

impl fmt::Display for Written {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Written::Exact(host, port) => write!(f, "Exact({host:?}, {port})"),
            Written::AnyHostOn(port) => write!(f, "AnyHostOn({port})"),
            Written::AnyEndpoint => f.write_str("AnyEndpoint"),
        }
    }
}

impl Policy {
    /// Validate and canonicalise the entries an app wrote. A host that is
    /// not a host, a port of zero, two entries that canonicalise to one,
    /// and a list of more than [`MAX_ENDPOINTS`] are refused.
    pub fn from_entries(entries: &[Written]) -> Result<Self, GrantError> {
        if entries.len() > MAX_ENDPOINTS {
            return Err(GrantError::TooMany(entries.len()));
        }
        let mut canonical = BTreeSet::new();
        for written in entries {
            let port = |port: u32| {
                u16::try_from(port)
                    .ok()
                    .filter(|&port| port != 0)
                    .ok_or_else(|| GrantError::BadPort(written.to_string()))
            };
            let endpoint = match written {
                Written::Exact(host, p) => Endpoint::Exact(
                    Host::parse(host).ok_or_else(|| GrantError::NotAHost(host.clone()))?,
                    port(*p)?,
                ),
                Written::AnyHostOn(p) => Endpoint::AnyHostOn(port(*p)?),
                Written::AnyEndpoint => Endpoint::AnyEndpoint,
            };
            if canonical.contains(&endpoint) {
                return Err(GrantError::Repeated(endpoint.to_string()));
            }
            canonical.insert(endpoint);
        }
        Ok(Policy(Arc::new(canonical)))
    }

    /// Decode the grant `Win.Features.tcp` sends the host and validate it
    /// as [`Policy::from_entries`] does. The encoding: a 32-bit count, then
    /// per entry a tag byte, 1 `Exact` (the host as a 32-bit length and its
    /// UTF-8 bytes, then the port as 32 bits), 2 `AnyHostOn` (the port as 32
    /// bits) or 3 `AnyEndpoint`. Every number is little-endian.
    pub fn from_grant(bytes: &[u8]) -> Result<Self, GrantError> {
        Self::from_entries(&decode(bytes).ok_or(GrantError::Malformed)?)
    }

    /// Whether any entry admits `target`.
    pub fn admits(&self, target: &Target) -> bool {
        self.0.iter().any(|endpoint| endpoint.admits(target))
    }

    /// The canonical entries.
    pub fn endpoints(&self) -> impl Iterator<Item = &Endpoint> {
        self.0.iter()
    }
}

fn decode(bytes: &[u8]) -> Option<Vec<Written>> {
    fn take<'a>(bytes: &mut &'a [u8], count: usize) -> Option<&'a [u8]> {
        let (head, tail) = bytes.split_at_checked(count)?;
        *bytes = tail;
        Some(head)
    }
    fn word(bytes: &mut &[u8]) -> Option<u32> {
        Some(u32::from_le_bytes(take(bytes, 4)?.try_into().ok()?))
    }
    let mut rest = bytes;
    let count = usize::try_from(word(&mut rest)?).ok()?;
    let mut entries = Vec::with_capacity(count.min(MAX_ENDPOINTS + 1));
    for _ in 0..count {
        let tag = take(&mut rest, 1)?[0];
        entries.push(match tag {
            1 => {
                let len = usize::try_from(word(&mut rest)?).ok()?;
                let host = String::from_utf8(take(&mut rest, len)?.to_vec()).ok()?;
                Written::Exact(host, word(&mut rest)?)
            }
            2 => Written::AnyHostOn(word(&mut rest)?),
            3 => Written::AnyEndpoint,
            _ => return None,
        });
    }
    rest.is_empty().then_some(entries)
}

/// Why a TCP grant was refused.
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum GrantError {
    /// The grant's bytes are not the encoding `Win.Features.tcp` sends.
    Malformed,
    /// More entries than [`MAX_ENDPOINTS`].
    TooMany(usize),
    /// This text is not a host name or address.
    NotAHost(String),
    /// This entry's port is zero or above 65535.
    BadPort(String),
    /// Two entries name this endpoint, perhaps written differently.
    Repeated(String),
}

impl fmt::Display for GrantError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Malformed => f.write_str("the platform sent a malformed TCP grant"),
            Self::TooMany(count) => {
                write!(
                    f,
                    "it lists {count} endpoints; list at most {MAX_ENDPOINTS}"
                )
            }
            Self::NotAHost(text) => write!(
                f,
                "{text:?} is not a host; write an ASCII DNS name, an IPv4 address or an IPv6 address, such as \"ldap.example.com\" or \"::1\""
            ),
            Self::BadPort(entry) => write!(f, "{entry} needs a port from 1 through 65535"),
            Self::Repeated(entry) => write!(f, "it lists the endpoint {entry} more than once"),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn exact(host: &str, port: u32) -> Written {
        Written::Exact(host.into(), port)
    }

    fn target(host: &str, port: u16) -> Target {
        Target::parse(host, port).unwrap()
    }

    #[test]
    fn names_are_normalised_for_case_and_a_trailing_dot() {
        assert_eq!(
            Host::parse("LDAP.Example.COM."),
            Some(Host::Name("ldap.example.com".into()))
        );
        assert_eq!(Host::parse("example.com.."), None);
        assert_eq!(Host::parse("."), None);
        assert_eq!(Host::parse("bücher.example"), None);
        assert_eq!(Host::parse("a b"), None);
        assert_eq!(Host::parse("user@example.com"), None);
        assert_eq!(Host::parse("example.com/x"), None);
        assert_eq!(Host::parse("-bad.example"), None);
        assert_eq!(Host::parse(&"a".repeat(64)), None);
    }

    #[test]
    fn addresses_are_canonical() {
        assert_eq!(
            Host::parse("127.0.0.1"),
            Some(Host::V4(Ipv4Addr::LOCALHOST))
        );
        assert_eq!(Host::parse("127.0.0.1."), None);
        assert_eq!(Host::parse("127.1"), None);
        assert_eq!(Host::parse("127.1."), None);
        assert_eq!(Host::parse("0177.0.0.1"), None);
        assert_eq!(Host::parse("0x7f000001"), None);
        assert_eq!(Host::parse("0X7F000001"), None);
        assert_eq!(Host::parse("0x7f.0.0.1"), None);
        assert_eq!(Host::parse("127.0.0.0x1"), None);
        assert_eq!(Host::parse("0177.0x0.0.1"), None);
        assert_eq!(Host::parse("0x7f.0x0.0x0.0x1."), None);
        assert_eq!(Host::parse("2130706433"), None);
        assert_eq!(Host::parse("example.123"), None);
        assert_eq!(Host::parse("example.0x1"), None);
        assert_eq!(Host::parse("example.0x"), None);
        assert_eq!(
            Host::parse("123.example.com"),
            Some(Host::Name("123.example.com".into()))
        );
        assert_eq!(
            Host::parse("0x1.example.com"),
            Some(Host::Name("0x1.example.com".into()))
        );
        assert_eq!(Host::parse("::1"), Some(Host::V6(Ipv6Addr::LOCALHOST)));
        assert_eq!(Host::parse("[::1]"), Some(Host::V6(Ipv6Addr::LOCALHOST)));
        assert_eq!(Host::parse("[0:0::1]"), Some(Host::V6(Ipv6Addr::LOCALHOST)));
        assert_eq!(Host::parse("[::1"), None);
        assert_eq!(Host::parse("fe80::1%3"), None);
        assert_eq!(Host::V6(Ipv6Addr::LOCALHOST).text(), "::1");
        assert_eq!(Host::V6(Ipv6Addr::LOCALHOST).to_string(), "[::1]");
    }

    #[test]
    fn localhost_is_only_itself() {
        let policy = Policy::from_entries(&[exact("LocalHost.", 389)]).unwrap();
        assert!(target("localhost", 389).host.is_localhost());
        assert!(policy.admits(&target("localhost", 389)));
        assert!(!policy.admits(&target("127.0.0.1", 389)));
        assert!(!policy.admits(&target("::1", 389)));
        assert!(!policy.admits(&target("localhost", 636)));
        let loopback = Policy::from_entries(&[exact("127.0.0.1", 389)]).unwrap();
        assert!(!loopback.admits(&target("localhost", 389)));
    }

    #[test]
    fn each_form_admits_exactly_what_it_names() {
        let exact_only = Policy::from_entries(&[exact("ldap.example.com", 636)]).unwrap();
        assert!(exact_only.admits(&target("LDAP.example.com.", 636)));
        assert!(!exact_only.admits(&target("ldap.example.com", 389)));
        assert!(!exact_only.admits(&target("evil.example.com", 636)));
        assert!(!exact_only.admits(&target("ldap.example.com.evil.test", 636)));

        let on_port = Policy::from_entries(&[Written::AnyHostOn(636)]).unwrap();
        assert!(on_port.admits(&target("anything.example", 636)));
        assert!(on_port.admits(&target("::1", 636)));
        assert!(!on_port.admits(&target("anything.example", 637)));

        let any = Policy::from_entries(&[Written::AnyEndpoint]).unwrap();
        assert!(any.admits(&target("a.example", 1)));
        assert!(any.admits(&target("[::1]", 65535)));

        assert!(!Policy::default().admits(&target("a.example", 1)));
        assert!(Target::parse("a.example", 0).is_none());
        assert!(Target::parse("not a host", 80).is_none());
    }

    #[test]
    fn bad_and_repeated_entries_are_refused() {
        assert_eq!(
            Policy::from_entries(&[exact("a.example", 0)]),
            Err(GrantError::BadPort("Exact(\"a.example\", 0)".into()))
        );
        assert_eq!(
            Policy::from_entries(&[Written::AnyHostOn(65536)]),
            Err(GrantError::BadPort("AnyHostOn(65536)".into()))
        );
        assert_eq!(
            Policy::from_entries(&[exact("a b", 1)]),
            Err(GrantError::NotAHost("a b".into()))
        );
        assert_eq!(
            Policy::from_entries(&[exact("A.example.", 1), exact("a.example", 1)]),
            Err(GrantError::Repeated("Exact(a.example:1)".into()))
        );
        assert_eq!(
            Policy::from_entries(&[exact("::1", 1), exact("[0::1]", 1)]),
            Err(GrantError::Repeated("Exact([::1]:1)".into()))
        );
        assert_eq!(
            Policy::from_entries(&[Written::AnyEndpoint, Written::AnyEndpoint]),
            Err(GrantError::Repeated("AnyEndpoint".into()))
        );
        let many: Vec<Written> = (1..=65).map(Written::AnyHostOn).collect();
        assert_eq!(Policy::from_entries(&many), Err(GrantError::TooMany(65)));
        assert!(Policy::from_entries(&many[..64]).is_ok());
    }

    #[test]
    fn the_grant_encoding_round_trips_and_refuses_garbage() {
        let mut bytes = 3u32.to_le_bytes().to_vec();
        bytes.push(1);
        bytes.extend(9u32.to_le_bytes());
        bytes.extend(b"localhost");
        bytes.extend(389u32.to_le_bytes());
        bytes.push(2);
        bytes.extend(636u32.to_le_bytes());
        bytes.push(3);
        let policy = Policy::from_grant(&bytes).unwrap();
        assert_eq!(policy.endpoints().count(), 3);
        assert!(policy.admits(&target("localhost", 389)));
        assert_eq!(
            Policy::from_grant(&bytes[..bytes.len() - 1]),
            Err(GrantError::Malformed)
        );
        let mut trailing = bytes.clone();
        trailing.push(0);
        assert_eq!(Policy::from_grant(&trailing), Err(GrantError::Malformed));
        assert_eq!(
            Policy::from_grant(&[1, 0, 0, 0, 9]),
            Err(GrantError::Malformed)
        );
        assert_eq!(
            Policy::from_grant(&0u32.to_le_bytes()),
            Ok(Policy::default())
        );
    }
}
