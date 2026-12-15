//! The grant table: which native capabilities the app's `grants` registrations
//! link, and what they may reach.
//!
//! The startup pass opens a [`Startup`] table; each registration adds one
//! entry to it, in list order; and [`Startup::seal`] closes it into
//! [`Grants`], which nothing changes afterwards. A registration that is
//! repeated or carries a bad grant stops startup instead of being ignored,
//! so list order never decides a grant.

use crate::devices;
use crate::http::{self, Policy};
use crate::notifications;
use crate::single_instance;
use crate::tcp;
use std::collections::BTreeSet;
use std::fmt;

/// What a registration answers when it registered its feature.
pub const REGISTERED: u8 = 0;
/// The feature was already registered in this startup pass.
pub const REPEATED: u8 = 1;
/// The registration's grant is invalid.
pub const BAD_GRANT: u8 = 2;

/// What a registration grants beyond linking its feature, as the platform
/// sends it. The host validates and canonicalises it.
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum Grant {
    /// The feature reaches nothing outside the app on its own.
    None,
    /// The encoded origins of `Grants.http({ origins })`.
    Http(Vec<u8>),
    /// The encoded endpoints of `Grants.tcp({ endpoints })`.
    Tcp(Vec<u8>),
    Serial(Vec<u8>),
    Hid(Vec<u8>),
    /// The encoded AUMID of `Grants.notifications({ app_id })`.
    Notifications(Vec<u8>),
    /// The encoded app identity of `Grants.single_instance({ app_id })`.
    SingleInstance(Vec<u8>),
}

/// A native capability an app can register through `Grants`. The
/// numbers are stable (`docs/allocations.adoc`).
#[derive(Clone, Copy, Debug, Eq, Hash, Ord, PartialEq, PartialOrd)]
#[repr(u8)]
pub enum Feature {
    Clipboard = 1,
    Direct3d = 2,
    Files = 3,
    // 4 (`Grid`) retired in 0.4.0 when DataGrid moved to pure Roc.
    Http = 5,
    ImageCodecs = 6,
    Taskbar = 7,
    Workers = 8,
    Tcp = 16,
    /// Run other programs (`Cmd`). It carries no grant: with it the app,
    /// and every dependency it has, may run any program (D16).
    Cmd = 24,
    /// System tray (notification area) icon and Fluent tray menu.
    Tray = 44,
    /// Native Windows 11 toast notifications under a validated AUMID.
    Notifications = 45,
    /// User-confirmed native Windows printing via `PrintDlgExW`.
    Print = 46,
    /// Single-instance per-session coordination and activation forwarding.
    SingleInstance = 47,
    /// Shared output and media playback.
    Audio = 48,
    /// Local Media Foundation playback.
    Video = 49,
    Serial = 50,
    Hid = 51,
    /// SQLite for worker tasks.
    Sqlite = 52,
    /// Interactive shells with the same execution authority as Cmd.
    Pty = 53,
    /// Read resource counters and the names of other running programs.
    Telemetry = 54,
    /// Opt-in clipboard watching and reading (`Clipboard.watch_changes`, `read_text`, `read_image`).
    ClipboardRead = 55,
}

impl Feature {
    pub const ALL: [Self; 21] = [
        Self::Clipboard,
        Self::Direct3d,
        Self::Files,
        Self::Http,
        Self::ImageCodecs,
        Self::Taskbar,
        Self::Workers,
        Self::Tcp,
        Self::Cmd,
        Self::Tray,
        Self::Notifications,
        Self::Print,
        Self::SingleInstance,
        Self::Audio,
        Self::Video,
        Self::Serial,
        Self::Hid,
        Self::Sqlite,
        Self::Pty,
        Self::Telemetry,
        Self::ClipboardRead,
    ];

    /// The name after `Grants.` in the app's `grants` list.
    pub const fn name(self) -> &'static str {
        match self {
            Self::Clipboard => "clipboard",
            Self::Direct3d => "direct3d",
            Self::Files => "files",
            Self::Http => "http",
            Self::ImageCodecs => "image_codecs",
            Self::Taskbar => "taskbar",
            Self::Workers => "workers",
            Self::Tcp => "tcp",
            Self::Cmd => "cmd",
            Self::Tray => "tray",
            Self::Notifications => "notifications",
            Self::Print => "print",
            Self::SingleInstance => "single_instance",
            Self::Audio => "audio",
            Self::Video => "video",
            Self::Serial => "serial",
            Self::Hid => "hid",
            Self::Sqlite => "sqlite",
            Self::Pty => "pty",
            Self::Telemetry => "telemetry",
            Self::ClipboardRead => "clipboard_read",
        }
    }
}

impl fmt::Display for Feature {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "Grants.{}", self.name())
    }
}

/// Why one registration was refused.
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum Refusal {
    /// The feature was already registered in this pass.
    Repeated,
    /// The grant is invalid, for this reason.
    BadGrant(String),
}

impl Refusal {
    /// The byte the registration answers Roc.
    pub const fn code(&self) -> u8 {
        match self {
            Self::Repeated => REPEATED,
            Self::BadGrant(_) => BAD_GRANT,
        }
    }
}

impl fmt::Display for Refusal {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Repeated => f.write_str("it is listed more than once; list each feature once"),
            Self::BadGrant(reason) => f.write_str(reason),
        }
    }
}

/// The table the startup pass fills, one entry per registration in list
/// order.
#[derive(Debug, Default)]
pub struct Startup {
    entries: Vec<(Feature, Result<(), Refusal>)>,
    features: BTreeSet<Feature>,
    http: Policy,
    tcp: tcp::Policy,
    serial: devices::Serial,
    hid: devices::Hid,
    notifications: notifications::Policy,
    single_instance: single_instance::Policy,
}

impl Startup {
    /// Add the next registration. A refused one changes nothing but the
    /// record of what the pass saw.
    pub fn register(&mut self, feature: Feature, grant: Grant) -> Result<(), Refusal> {
        let result = self.admit(feature, grant);
        self.entries.push((feature, result.clone()));
        result
    }

    fn admit(&mut self, feature: Feature, grant: Grant) -> Result<(), Refusal> {
        if self.features.contains(&feature) {
            return Err(Refusal::Repeated);
        }
        match (feature, grant) {
            (Feature::Http, Grant::Http(bytes)) => {
                self.http = Policy::from_grant(&bytes)
                    .map_err(|error: http::GrantError| Refusal::BadGrant(error.to_string()))?;
            }
            (Feature::Tcp, Grant::Tcp(bytes)) => {
                self.tcp = tcp::Policy::from_grant(&bytes)
                    .map_err(|error: tcp::GrantError| Refusal::BadGrant(error.to_string()))?;
            }
            (Feature::Serial, Grant::Serial(bytes)) => {
                self.serial = devices::Serial::parse(&bytes).map_err(Refusal::BadGrant)?;
            }
            (Feature::Hid, Grant::Hid(bytes)) => {
                self.hid = devices::Hid::parse(&bytes).map_err(Refusal::BadGrant)?;
            }
            (Feature::Notifications, Grant::Notifications(bytes)) => {
                self.notifications = notifications::Policy::from_grant(&bytes).map_err(
                    |error: notifications::GrantError| Refusal::BadGrant(error.to_string()),
                )?;
            }
            (Feature::SingleInstance, Grant::SingleInstance(bytes)) => {
                self.single_instance = single_instance::Policy::from_grant(&bytes).map_err(
                    |error: single_instance::GrantError| Refusal::BadGrant(error.to_string()),
                )?;
            }
            (
                Feature::Http
                | Feature::Tcp
                | Feature::Serial
                | Feature::Hid
                | Feature::Notifications
                | Feature::SingleInstance,
                Grant::None,
            )
            | (_, Grant::Http(_))
            | (_, Grant::Serial(_) | Grant::Hid(_))
            | (_, Grant::Tcp(_))
            | (_, Grant::Notifications(_))
            | (_, Grant::SingleInstance(_)) => {
                return Err(Refusal::BadGrant(
                    "the platform sent the wrong kind of grant".into(),
                ));
            }
            (_, Grant::None) => {}
        }
        self.features.insert(feature);
        Ok(())
    }

    /// Close the pass. `codes` are the bytes the registrations answered
    /// Roc, in list order, as the platform reports them. The first refused
    /// or inconsistent entry stops startup, naming that entry.
    pub fn seal(self, codes: &[u8]) -> Result<Grants, StartupError> {
        for (index, (feature, result)) in self.entries.iter().enumerate() {
            let entry = index + 1;
            if let Err(refusal) = result {
                return Err(StartupError::Refused {
                    entry,
                    feature: *feature,
                    refusal: refusal.clone(),
                });
            }
            if codes.get(index) != Some(&REGISTERED) {
                return Err(StartupError::Mismatch {
                    entry,
                    reported: codes.get(index).copied(),
                });
            }
        }
        if codes.len() != self.entries.len() {
            return Err(StartupError::Mismatch {
                entry: self.entries.len() + 1,
                reported: codes.get(self.entries.len()).copied(),
            });
        }
        Ok(Grants {
            features: self.features,
            http: self.http,
            tcp: self.tcp,
            serial: self.serial,
            hid: self.hid,
            notifications: self.notifications,
            single_instance: self.single_instance,
        })
    }
}

/// Why the startup pass stopped the app.
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum StartupError {
    /// The registration at `entry` (1-based) of `grants` was refused.
    Refused {
        entry: usize,
        feature: Feature,
        refusal: Refusal,
    },
    /// The platform reported a result the host never gave, or none, for
    /// the registration at `entry`: the pass and the host disagree.
    Mismatch { entry: usize, reported: Option<u8> },
}

impl fmt::Display for StartupError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Refused {
                entry,
                feature,
                refusal,
            } => write!(
                f,
                "grants entry {entry}, {feature}, cannot be registered: {refusal}"
            ),
            Self::Mismatch {
                entry,
                reported: Some(code),
            } => write!(
                f,
                "grants entry {entry} reported code {code} for a registration the host did not refuse"
            ),
            Self::Mismatch {
                entry,
                reported: None,
            } => write!(
                f,
                "grants entry {entry} reached the host but the platform reported no result for it"
            ),
        }
    }
}

/// The sealed grant table: what the startup pass registered. Nothing
/// changes it after the pass.
#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct Grants {
    features: BTreeSet<Feature>,
    http: Policy,
    tcp: tcp::Policy,
    serial: devices::Serial,
    hid: devices::Hid,
    notifications: notifications::Policy,
    single_instance: single_instance::Policy,
}

impl Grants {
    /// Whether the app registered `feature`.
    pub fn has(&self, feature: Feature) -> bool {
        self.features.contains(&feature)
    }

    /// The HTTP origins the app granted; none without `Grants.http`.
    pub fn http(&self) -> &Policy {
        &self.http
    }

    pub fn serial(&self) -> &devices::Serial {
        &self.serial
    }
    pub fn hid(&self) -> &devices::Hid {
        &self.hid
    }

    /// The TCP endpoints the app granted; none without `Grants.tcp`.
    pub fn tcp(&self) -> &tcp::Policy {
        &self.tcp
    }

    /// The notifications AUMID policy the app granted; none without `Grants.notifications`.
    pub fn notifications(&self) -> &notifications::Policy {
        &self.notifications
    }

    /// The single-instance identity policy the app granted; none without `Grants.single_instance`.
    pub fn single_instance(&self) -> &single_instance::Policy {
        &self.single_instance
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn grant(feature: Feature, origins: &[&str]) -> Grant {
        if feature != Feature::Http {
            return Grant::None;
        }
        let mut bytes = (origins.len() as u32).to_le_bytes().to_vec();
        for origin in origins {
            bytes.extend((origin.len() as u32).to_le_bytes());
            bytes.extend(origin.as_bytes());
        }
        Grant::Http(bytes)
    }

    fn pass(features: &[Feature]) -> (Startup, Vec<u8>) {
        let mut startup = Startup::default();
        let codes = features
            .iter()
            .map(
                |feature| match startup.register(*feature, grant(*feature, &[])) {
                    Ok(()) => REGISTERED,
                    Err(refusal) => refusal.code(),
                },
            )
            .collect();
        (startup, codes)
    }

    #[test]
    fn a_clean_pass_seals_the_listed_features_only() {
        let (startup, codes) = pass(&[Feature::Http, Feature::Clipboard]);
        let grants = startup.seal(&codes).unwrap();
        assert!(grants.has(Feature::Http) && grants.has(Feature::Clipboard));
        assert!(!grants.has(Feature::Files));
        assert_eq!(Startup::default().seal(&[]), Ok(Grants::default()));
    }

    #[test]
    fn a_repeated_registration_stops_startup_naming_the_entry() {
        let (startup, codes) = pass(&[Feature::Files, Feature::Http, Feature::Files]);
        assert_eq!(codes, [REGISTERED, REGISTERED, REPEATED]);
        let error = startup.seal(&codes).unwrap_err();
        assert_eq!(
            error,
            StartupError::Refused {
                entry: 3,
                feature: Feature::Files,
                refusal: Refusal::Repeated
            }
        );
        assert_eq!(
            error.to_string(),
            "grants entry 3, Grants.files, cannot be registered: it is listed more than once; list each feature once"
        );
    }

    #[test]
    fn the_platform_and_host_must_agree_on_every_entry() {
        let (startup, _) = pass(&[Feature::Taskbar]);
        assert!(matches!(
            startup.seal(&[REPEATED]),
            Err(StartupError::Mismatch {
                entry: 1,
                reported: Some(REPEATED)
            })
        ));
        let (startup, _) = pass(&[Feature::Taskbar]);
        assert!(matches!(
            startup.seal(&[]),
            Err(StartupError::Mismatch {
                entry: 1,
                reported: None
            })
        ));
        let (startup, _) = pass(&[Feature::Taskbar]);
        assert!(matches!(
            startup.seal(&[REGISTERED, REGISTERED]),
            Err(StartupError::Mismatch {
                entry: 2,
                reported: Some(REGISTERED)
            })
        ));
    }

    #[test]
    fn the_http_grant_is_validated_and_sealed_with_the_feature() {
        let mut startup = Startup::default();
        let origins = ["HTTPS://API.example.com", "http://127.0.0.1:8080"];
        assert_eq!(
            startup.register(Feature::Http, grant(Feature::Http, &origins)),
            Ok(())
        );
        let grants = startup.seal(&[REGISTERED]).unwrap();
        assert_eq!(grants.http(), &Policy::from_origins(&origins).unwrap());
        assert!(
            grants
                .http()
                .admits(&http::Target::parse("https://api.example.com/v1").unwrap())
        );
        assert_eq!(Grants::default().http(), &Policy::default());
    }

    #[test]
    fn a_bad_or_repeated_http_grant_stops_startup_naming_the_entry() {
        let mut startup = Startup::default();
        assert_eq!(startup.register(Feature::Clipboard, Grant::None), Ok(()));
        let refusal = startup
            .register(
                Feature::Http,
                grant(Feature::Http, &["https://a.test/path"]),
            )
            .unwrap_err();
        assert_eq!(refusal.code(), BAD_GRANT);
        let error = startup.seal(&[REGISTERED, BAD_GRANT]).unwrap_err();
        assert_eq!(
            error.to_string(),
            "grants entry 2, Grants.http, cannot be registered: \"https://a.test/path\" is not an exact origin; write a scheme, an ASCII DNS name or IPv4 address, and an optional port, such as \"https://api.example.com\""
        );

        // A second http entry is refused even when its origins differ, so
        // neither list wins by its position.
        let mut startup = Startup::default();
        let first = grant(Feature::Http, &["https://a.test"]);
        let second = grant(Feature::Http, &["https://b.test"]);
        assert_eq!(startup.register(Feature::Http, first), Ok(()));
        assert_eq!(
            startup.register(Feature::Http, second),
            Err(Refusal::Repeated)
        );
        assert!(matches!(
            startup.seal(&[REGISTERED, REPEATED]),
            Err(StartupError::Refused {
                entry: 2,
                feature: Feature::Http,
                refusal: Refusal::Repeated
            })
        ));

        let mut startup = Startup::default();
        assert!(startup.register(Feature::Http, Grant::None).is_err());
        assert!(
            startup
                .register(Feature::Taskbar, Grant::Http(Vec::new()))
                .is_err()
        );
    }

    #[test]
    fn the_tcp_grant_is_validated_and_sealed_with_the_feature() {
        let mut bytes = 1u32.to_le_bytes().to_vec();
        bytes.push(2);
        bytes.extend(636u32.to_le_bytes());
        let mut startup = Startup::default();
        assert_eq!(startup.register(Feature::Tcp, Grant::Tcp(bytes)), Ok(()));
        let grants = startup.seal(&[REGISTERED]).unwrap();
        assert!(grants.has(Feature::Tcp));
        assert!(
            grants
                .tcp()
                .admits(&tcp::Target::parse("ldap.example.com", 636).unwrap())
        );
        assert_eq!(Grants::default().tcp(), &tcp::Policy::default());

        let mut startup = Startup::default();
        let refusal = startup
            .register(Feature::Tcp, Grant::Tcp(vec![1, 0, 0, 0, 2, 0, 0, 0, 0]))
            .unwrap_err();
        assert_eq!(refusal.code(), BAD_GRANT);
        assert_eq!(
            startup.seal(&[BAD_GRANT]).unwrap_err().to_string(),
            "grants entry 1, Grants.tcp, cannot be registered: AnyHostOn(0) needs a port from 1 through 65535"
        );
        let mut startup = Startup::default();
        assert!(startup.register(Feature::Tcp, Grant::None).is_err());
        assert!(
            startup
                .register(Feature::Http, Grant::Tcp(Vec::new()))
                .is_err()
        );
    }

    #[test]
    fn desktop_feature_grants_are_validated_and_sealed() {
        let encode = |text: &str| {
            let mut bytes = (text.len() as u32).to_le_bytes().to_vec();
            bytes.extend_from_slice(text.as_bytes());
            bytes
        };

        let mut startup = Startup::default();
        assert_eq!(startup.register(Feature::Tray, Grant::None), Ok(()));
        assert_eq!(startup.register(Feature::Print, Grant::None), Ok(()));
        assert_eq!(
            startup.register(
                Feature::Notifications,
                Grant::Notifications(encode("Acme.Notebook"))
            ),
            Ok(())
        );
        assert_eq!(
            startup.register(
                Feature::SingleInstance,
                Grant::SingleInstance(encode("Acme.Notebook"))
            ),
            Ok(())
        );
        let grants = startup
            .seal(&[REGISTERED, REGISTERED, REGISTERED, REGISTERED])
            .unwrap();
        assert!(grants.has(Feature::Tray));
        assert!(grants.has(Feature::Print));
        assert!(grants.has(Feature::Notifications));
        assert!(grants.has(Feature::SingleInstance));
        assert_eq!(grants.notifications().app_id(), Some("Acme.Notebook"));
        assert_eq!(grants.single_instance().app_id(), Some("Acme.Notebook"));

        // Bad AUMID stops startup naming `Grants.notifications`.
        let mut startup = Startup::default();
        let refusal = startup
            .register(Feature::Notifications, Grant::Notifications(encode("bad")))
            .unwrap_err();
        assert_eq!(refusal.code(), BAD_GRANT);
        let msg = startup.seal(&[BAD_GRANT]).unwrap_err().to_string();
        assert!(msg.starts_with("grants entry 1, Grants.notifications, cannot be registered:"));

        // Bad app_id stops startup naming `Grants.single_instance`.
        let mut startup = Startup::default();
        let refusal = startup
            .register(
                Feature::SingleInstance,
                Grant::SingleInstance(encode("1invalid.id")),
            )
            .unwrap_err();
        assert_eq!(refusal.code(), BAD_GRANT);
        let msg = startup.seal(&[BAD_GRANT]).unwrap_err().to_string();
        assert!(msg.starts_with("grants entry 1, Grants.single_instance, cannot be registered:"));

        // Wrong grant kind is refused.
        let mut startup = Startup::default();
        assert!(
            startup
                .register(Feature::Notifications, Grant::None)
                .is_err()
        );
        assert!(
            startup
                .register(Feature::SingleInstance, Grant::None)
                .is_err()
        );
        assert!(
            startup
                .register(Feature::Tray, Grant::Notifications(encode("Acme.App")))
                .is_err()
        );
    }

    #[test]
    fn feature_numbers_and_names_are_stable() {
        let numbers: Vec<u8> = Feature::ALL.iter().map(|feature| *feature as u8).collect();
        assert_eq!(
            numbers,
            [
                1, 2, 3, 5, 6, 7, 8, 16, 24, 44, 45, 46, 47, 48, 49, 50, 51, 52, 53, 54, 55
            ]
        );
        assert_eq!(Feature::Cmd.to_string(), "Grants.cmd");
        assert_eq!(Feature::ImageCodecs.to_string(), "Grants.image_codecs");
        assert_eq!(Feature::Tray.to_string(), "Grants.tray");
        assert_eq!(Feature::Notifications.to_string(), "Grants.notifications");
        assert_eq!(Feature::Print.to_string(), "Grants.print");
        assert_eq!(
            Feature::SingleInstance.to_string(),
            "Grants.single_instance"
        );
        assert_eq!(Feature::Audio.to_string(), "Grants.audio");
        assert_eq!(Feature::Sqlite.to_string(), "Grants.sqlite");
        assert_eq!(Feature::Pty.to_string(), "Grants.pty");
        assert_eq!(Feature::Telemetry.to_string(), "Grants.telemetry");
        assert_eq!(Feature::ClipboardRead.to_string(), "Grants.clipboard_read");
    }

    #[test]
    fn clipboard_read_grant_seals_without_payload() {
        let mut startup = Startup::default();
        assert_eq!(
            startup.register(Feature::ClipboardRead, Grant::None),
            Ok(())
        );
        let grants = startup.seal(&[REGISTERED]).unwrap();
        assert!(grants.has(Feature::ClipboardRead));
        assert!(!grants.has(Feature::Clipboard));
    }
}
