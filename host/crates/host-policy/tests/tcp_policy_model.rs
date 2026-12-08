//! Property tests for the TCP grant, named for the invariants of
//! `models/tcp_policy.qnt` that the pure policy carries. The model checks
//! the design; these check that `host_policy::tcp` is that design when fed
//! hostile host names, addresses, ports and grant lists.
//!
//! `invDenialTouchesNothing` and `invContextFirst` are about the order of a
//! connect, which is the shell's (`host/src/net/tcp.rs`): its host tests
//! check them. Here the policy's half: the verdict is a pure function of
//! the sealed grant and the name as written.

use host_policy::tcp::{Endpoint, GrantError, Host, MAX_ENDPOINTS, Policy, Target, Written};
use proptest::prelude::*;

/// Text an attacker or a careless author might write as a host.
fn hostile_host() -> impl Strategy<Value = String> {
    prop_oneof![
        Just("ldap.example.com".to_string()),
        Just("LDAP.Example.COM.".to_string()),
        Just("ldap.example.com..".to_string()),
        Just("localhost".to_string()),
        Just("LocalHost.".to_string()),
        Just("localhost.localdomain".to_string()),
        Just("127.0.0.1".to_string()),
        Just("127.0.0.1.".to_string()),
        Just("127.1".to_string()),
        Just("0177.0.0.1".to_string()),
        Just("0x7f000001".to_string()),
        Just("0x7f.0.0.1".to_string()),
        Just("127.0.0.0x1".to_string()),
        Just("0177.0x0.0.1".to_string()),
        Just("256.0.0.1".to_string()),
        Just("::1".to_string()),
        Just("[::1]".to_string()),
        Just("[0:0::1]".to_string()),
        Just("::ffff:127.0.0.1".to_string()),
        Just("fe80::1%3".to_string()),
        Just("[::1".to_string()),
        Just("user@ldap.example.com".to_string()),
        Just("ldap.example.com/x".to_string()),
        Just("ldap.example.com:636".to_string()),
        Just("ld ap.example.com".to_string()),
        Just("-bad-.example".to_string()),
        Just("xn--bcher-kva.example".to_string()),
        Just("bücher.example".to_string()),
        Just(String::new()),
        Just(".".to_string()),
        "[a-zA-Z0-9.-]{0,20}",
        "[a-z]{1,8}(\\.[a-z]{1,8}){0,3}\\.?",
        "[0-9]{1,4}(\\.[0-9]{1,4}){0,4}",
        "\\[?[0-9a-f:]{0,12}\\]?",
    ]
}

/// Case and trailing-dot variants of a written host.
fn variant(host: &str, upper: bool, dot: bool) -> String {
    let mut text = if upper {
        host.to_ascii_uppercase()
    } else {
        host.to_string()
    };
    if dot && !text.ends_with('.') && !text.contains(':') {
        text.push('.');
    }
    text
}

fn written_entry() -> impl Strategy<Value = Written> {
    prop_oneof![
        (hostile_host(), 0u32..70_000).prop_map(|(host, port)| Written::Exact(host, port)),
        (prop_oneof![Just(389u32), Just(636), Just(0), Just(65_536), 1u32..65_536])
            .prop_map(Written::AnyHostOn),
        Just(Written::AnyEndpoint),
    ]
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(512))]

    /// `invCanonicalForms`: every written form of a host meets in one
    /// canonical form, which is a fixed point, and garbage meets none.
    #[test]
    fn inv_canonical_forms(host in hostile_host(), upper: bool, dot: bool) {
        let Some(canonical) = Host::parse(&host) else {
            return Ok(());
        };
        prop_assert_eq!(Host::parse(&canonical.text()), Some(canonical.clone()));
        prop_assert_eq!(Host::parse(&canonical.to_string()), Some(canonical.clone()));
        if let Host::Name(ref name) = canonical {
            prop_assert_eq!(Host::parse(&variant(&host, upper, dot)), Some(canonical.clone()));
            let last = name.rsplit('.').next().unwrap_or("");
            prop_assert!(!last.bytes().all(|b| b.is_ascii_digit()));
            prop_assert!(
                !last
                    .strip_prefix("0x")
                    .is_some_and(|rest| rest.bytes().all(|b| b.is_ascii_hexdigit()))
            );
        }
        if let Host::V4(ip) = canonical {
            prop_assert_eq!(Host::parse(&format!("{ip}.")), None);
        }
    }

    /// Non-decimal / hex / octal / shorthand IPv4 forms and trailing-dot IPv4
    /// addresses are never accepted as `Host::Name` or `Host::V4`.
    #[test]
    fn non_canonical_ipv4_forms_are_rejected(
        a in 0u8..=255,
        b in 0u8..=255,
        c in 0u8..=255,
        d in 0u8..=255,
    ) {
        let ipv4 = (u32::from(a) << 24) | (u32::from(b) << 16) | (u32::from(c) << 8) | u32::from(d);
        for bad in [
            format!("{a}.{b}.{c}.{d}."),
            format!("0x{ipv4:08x}"),
            format!("0X{ipv4:X}"),
            format!("{ipv4}"),
            format!("0x{a:x}.{b}.{c}.{d}"),
            format!("{a}.{b}.{c}.0x{d:x}"),
            format!("0{a:o}.0x{b:x}.{c}.{d}"),
            format!("{a}.{d}"),
            format!("example.{d}"),
            format!("example.0x{d:x}"),
        ] {
            prop_assert_eq!(Host::parse(&bad), None, "{}", bad);
        }
    }

    /// `invNameAsWritten` and `invAdmittedOnlyIfGranted`: the verdict is
    /// "some entry admits the canonical target", whatever the order of the
    /// grant's entries, and text that is no host is refused by every grant.
    #[test]
    fn inv_name_as_written(
        entries in prop::collection::vec(written_entry(), 0..6),
        host in hostile_host(),
        port in prop_oneof![Just(389u16), Just(636), 0u16..=u16::MAX],
    ) {
        let Ok(policy) = Policy::from_entries(&entries) else {
            return Ok(());
        };
        let mut reversed = entries.clone();
        reversed.reverse();
        let reversed = Policy::from_entries(&reversed).expect("order does not decide validity");
        match Target::parse(&host, port) {
            None => {
                // No target, so nothing to admit: the shell answers
                // `NotPermitted` for it under every grant.
                prop_assert!(Host::parse(&host).is_none() || port == 0);
            }
            Some(target) => {
                let expected = policy.endpoints().any(|endpoint| match endpoint {
                    Endpoint::Exact(h, p) => *h == target.host && *p == target.port,
                    Endpoint::AnyHostOn(p) => *p == target.port,
                    Endpoint::AnyEndpoint => true,
                });
                prop_assert_eq!(policy.admits(&target), expected);
                prop_assert_eq!(reversed.admits(&target), expected);
            }
        }
    }

    /// `invFormsAdmitWhatTheyName`: each form alone admits exactly what it
    /// names.
    #[test]
    fn inv_forms_admit_what_they_name(
        host in hostile_host(),
        other in hostile_host(),
        port in 1u16..=u16::MAX,
        other_port in 1u16..=u16::MAX,
    ) {
        let (Some(target), Some(elsewhere)) = (Target::parse(&host, port), Target::parse(&other, other_port)) else {
            return Ok(());
        };
        let exact = Policy::from_entries(&[Written::Exact(host.clone(), u32::from(port))]).unwrap();
        let on_port = Policy::from_entries(&[Written::AnyHostOn(u32::from(port))]).unwrap();
        let any = Policy::from_entries(&[Written::AnyEndpoint]).unwrap();
        prop_assert!(exact.admits(&target) && on_port.admits(&target) && any.admits(&target));
        prop_assert_eq!(exact.admits(&elsewhere), elsewhere == target);
        prop_assert_eq!(on_port.admits(&elsewhere), elsewhere.port == port);
        prop_assert!(any.admits(&elsewhere));
        prop_assert!(!Policy::default().admits(&target));
    }

    /// `invLocalhostIsOnlyItself`: `localhost` admits no address, and no
    /// address admits it.
    #[test]
    fn inv_localhost_is_only_itself(port in 1u16..=u16::MAX, upper: bool, dot: bool) {
        let written = variant("localhost", upper, dot);
        let target = Target::parse(&written, port).unwrap();
        prop_assert!(target.host.is_localhost());
        let loopback = Policy::from_entries(&[
            Written::Exact("127.0.0.1".into(), u32::from(port)),
            Written::Exact("::1".into(), u32::from(port)),
        ]).unwrap();
        prop_assert!(!loopback.admits(&target));
        let named = Policy::from_entries(&[Written::Exact(written, u32::from(port))]).unwrap();
        prop_assert!(!named.admits(&Target::parse("127.0.0.1", port).unwrap()));
        prop_assert!(!named.admits(&Target::parse("[::1]", port).unwrap()));
    }

    /// A grant's validation: too many entries, a bad host or port, and a
    /// repeat after normalisation are refused, whatever else the list holds.
    #[test]
    fn grants_are_validated(entries in prop::collection::vec(written_entry(), 0..70)) {
        match Policy::from_entries(&entries) {
            Ok(policy) => {
                prop_assert!(entries.len() <= MAX_ENDPOINTS);
                prop_assert_eq!(policy.endpoints().count(), entries.len());
            }
            Err(GrantError::TooMany(n)) => prop_assert!(n > MAX_ENDPOINTS),
            Err(GrantError::NotAHost(text)) => prop_assert!(Host::parse(&text).is_none()),
            Err(GrantError::BadPort(_)) => prop_assert!(entries.iter().any(|e| matches!(
                e,
                Written::Exact(_, 0) | Written::AnyHostOn(0)
            ) || matches!(e, Written::Exact(_, p) | Written::AnyHostOn(p) if *p > 65_535))),
            Err(GrantError::Repeated(_)) => prop_assert!(entries.len() >= 2),
            Err(GrantError::Malformed) => prop_assert!(false, "entries are never malformed"),
        }
    }
}
