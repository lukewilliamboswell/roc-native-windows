//! Property tests for the HTTP grant, named for the invariants of
//! `models/http_policy.qnt` that the pure policy carries. The model checks
//! the design; these check that `host_policy::http` is that design when fed
//! hostile origins, host names, addresses and URLs.

use host_policy::http::{GrantError, MAX_ORIGINS, Origin, Policy, Target};
use proptest::prelude::*;

/// Text an attacker or a careless author might write as an origin or URL.
fn hostile_text() -> impl Strategy<Value = String> {
    let scheme = prop_oneof![
        Just("https"),
        Just("http"),
        Just("HTTPS"),
        Just("HtTp"),
        Just("ftp"),
        Just("file"),
        Just(""),
    ];
    let host = prop_oneof![
        Just("example.com".to_string()),
        Just("EXAMPLE.com.".to_string()),
        Just("api.example.com".to_string()),
        Just("127.0.0.1".to_string()),
        Just("127.0.0.1.".to_string()),
        Just("127.1".to_string()),
        Just("0177.0.0.1".to_string()),
        Just("0x7f000001".to_string()),
        Just("0x7f.0.0.1".to_string()),
        Just("127.0.0.0x1".to_string()),
        Just("0177.0x0.0.1".to_string()),
        Just("256.0.0.1".to_string()),
        Just("[::1]".to_string()),
        Just("user:pass@example.com".to_string()),
        Just("example.com@evil.test".to_string()),
        Just("evil.test\\example.com".to_string()),
        Just("ex ample.com".to_string()),
        Just("-bad-.example".to_string()),
        Just("xn--bcher-kva.example".to_string()),
        Just("bücher.example".to_string()),
        "[a-zA-Z0-9.-]{0,20}",
        "[a-z]{1,8}(\\.[a-z]{1,8}){0,3}",
        "[0-9]{1,4}(\\.[0-9]{1,4}){0,4}",
    ];
    let port = prop_oneof![
        Just(String::new()),
        Just(":443".to_string()),
        Just(":80".to_string()),
        Just(":0".to_string()),
        Just(":65536".to_string()),
        Just(":+80".to_string()),
        Just(":".to_string()),
        (1u16..=65535).prop_map(|port| format!(":{port}")),
    ];
    let tail = prop_oneof![
        Just(""),
        Just("/"),
        Just("/path"),
        Just("?q=1"),
        Just("#frag"),
        Just("/a/../b"),
    ];
    let structured = (scheme, host, port, tail)
        .prop_map(|(scheme, host, port, tail)| format!("{scheme}://{host}{port}{tail}"));
    prop_oneof![
        4 => structured,
        1 => "[ -~]{0,40}",
        1 => any::<String>().prop_map(|text| text.chars().take(40).collect()),
    ]
}

fn canonical(origins: &[String]) -> Vec<Origin> {
    let mut parsed: Vec<Origin> = origins
        .iter()
        .filter_map(|text| Origin::parse(text).ok())
        .collect();
    parsed.sort();
    parsed.dedup();
    parsed
}

proptest! {
    /// `invOriginAllowlistAndNoCredentialLeak`: a URL is admitted only if
    /// its exact `(scheme, host, port)` is one the app granted, and an
    /// admitted URL carries no user information.
    #[test]
    fn inv_origin_allowlist_and_no_credential_leak(
        granted in prop::collection::vec(hostile_text(), 0..6),
        url in hostile_text(),
    ) {
        let Ok(policy) = Policy::from_origins(&granted) else {
            return Ok(());
        };
        let Ok(target) = Target::parse(&url) else {
            return Ok(());
        };
        let exact = canonical(&granted).contains(&target.origin);
        prop_assert_eq!(policy.admits(&target), exact);
        if policy.admits(&target) {
            prop_assert!(!target.origin.host.contains('@'));
            prop_assert!(target.origin.port != 0);
            prop_assert_eq!(&target.origin.host, &target.origin.host.to_ascii_lowercase());
        }
    }

    /// `invFailClosedDenial`: text that is not an exact origin is never
    /// granted, so a malformed grant admits nothing, and with no grant no
    /// URL is admitted.
    #[test]
    fn inv_fail_closed_denial(text in hostile_text(), url in hostile_text()) {
        match Origin::parse(&text) {
            Ok(_) => prop_assert!(Policy::from_origins(&[&text]).is_ok()),
            Err(_) => prop_assert_eq!(
                Policy::from_origins(&[&text]),
                Err(GrantError::NotAnOrigin(text.clone()))
            ),
        }
        if let Ok(target) = Target::parse(&url) {
            prop_assert!(!Policy::default().admits(&target));
        }
    }

    /// A grant is canonical: an accepted origin round-trips through its
    /// canonical form, and the order the app lists origins in decides
    /// nothing.
    #[test]
    fn grants_are_canonical_and_independent_of_order(
        granted in prop::collection::vec(hostile_text(), 0..6),
    ) {
        for text in &granted {
            if let Ok(origin) = Origin::parse(text) {
                prop_assert_eq!(Origin::parse(&origin.absolute()).ok(), Some(origin));
            }
        }
        let mut reversed = granted.clone();
        reversed.reverse();
        prop_assert_eq!(
            Policy::from_origins(&granted).ok(),
            Policy::from_origins(&reversed).ok()
        );
    }

    /// The grant's bounds hold for any count: more than `MAX_ORIGINS` is
    /// refused however the origins are written.
    #[test]
    fn grants_are_bounded(extra in 1usize..8) {
        let many: Vec<String> = (0..MAX_ORIGINS + extra)
            .map(|port| format!("http://127.0.0.1:{}", port + 1))
            .collect();
        prop_assert_eq!(
            Policy::from_origins(&many),
            Err(GrantError::TooMany(MAX_ORIGINS + extra))
        );
    }

    /// Non-decimal / hex / octal / shorthand IPv4 forms and trailing-dot IPv4
    /// addresses are refused in HTTP URLs and origins.
    #[test]
    fn non_canonical_ipv4_hosts_are_rejected(
        a in 0u8..=255,
        b in 0u8..=255,
        c in 0u8..=255,
        d in 0u8..=255,
    ) {
        let ipv4 = (u32::from(a) << 24) | (u32::from(b) << 16) | (u32::from(c) << 8) | u32::from(d);
        for host in [
            format!("{a}.{b}.{c}.{d}."),
            format!("0x{ipv4:08x}"),
            format!("0x{a:x}.{b}.{c}.{d}"),
            format!("{a}.{b}.{c}.0x{d:x}"),
            format!("0{a:o}.0x{b:x}.{c}.{d}"),
            format!("{a}.{d}"),
            format!("example.{d}"),
            format!("example.0x{d:x}"),
        ] {
            let url = format!("http://{host}/");
            prop_assert!(Target::parse(&url).is_err(), "{}", url);
            let origin = format!("http://{host}");
            prop_assert!(Origin::parse(&origin).is_err(), "{}", origin);
        }
    }
}
