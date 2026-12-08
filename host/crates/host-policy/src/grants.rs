//! The grant table: which native features the app's `native` registrations
//! link, and what they may reach.
//!
//! The startup pass opens a [`Startup`] table; each registration adds one
//! entry to it, in list order; and [`Startup::seal`] closes it into
//! [`Grants`], which nothing changes afterwards. A registration that is
//! repeated stops startup instead of being ignored, so list order never
//! decides a grant.

use std::collections::BTreeSet;
use std::fmt;

/// What a registration answers when it registered its feature.
pub const REGISTERED: u8 = 0;
/// The feature was already registered in this startup pass.
pub const REPEATED: u8 = 1;

/// A native feature an app can register through `Win.Features`. The
/// numbers are stable (`docs/internal/allocations.adoc`).
#[derive(Clone, Copy, Debug, Eq, Hash, Ord, PartialEq, PartialOrd)]
#[repr(u8)]
pub enum Feature {
    Clipboard = 1,
    Direct3d = 2,
    Files = 3,
    Grid = 4,
    Http = 5,
    ImageCodecs = 6,
    Taskbar = 7,
    Workers = 8,
}

impl Feature {
    pub const ALL: [Self; 8] = [
        Self::Clipboard,
        Self::Direct3d,
        Self::Files,
        Self::Grid,
        Self::Http,
        Self::ImageCodecs,
        Self::Taskbar,
        Self::Workers,
    ];

    /// The name after `Win.Features.` in the app's `native` list.
    pub const fn name(self) -> &'static str {
        match self {
            Self::Clipboard => "clipboard",
            Self::Direct3d => "direct3d",
            Self::Files => "files",
            Self::Grid => "grid",
            Self::Http => "http",
            Self::ImageCodecs => "image_codecs",
            Self::Taskbar => "taskbar",
            Self::Workers => "workers",
        }
    }
}

impl fmt::Display for Feature {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "Win.Features.{}", self.name())
    }
}

/// Why one registration was refused.
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum Refusal {
    /// The feature was already registered in this pass.
    Repeated,
}

impl Refusal {
    /// The byte the registration answers Roc.
    pub const fn code(&self) -> u8 {
        match self {
            Self::Repeated => REPEATED,
        }
    }
}

impl fmt::Display for Refusal {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Repeated => f.write_str("it is listed more than once; list each feature once"),
        }
    }
}

/// The table the startup pass fills, one entry per registration in list
/// order.
#[derive(Debug, Default)]
pub struct Startup {
    entries: Vec<(Feature, Result<(), Refusal>)>,
    features: BTreeSet<Feature>,
}

impl Startup {
    /// Add the next registration. A refused one changes nothing but the
    /// record of what the pass saw.
    pub fn register(&mut self, feature: Feature) -> Result<(), Refusal> {
        let result = if self.features.insert(feature) {
            Ok(())
        } else {
            Err(Refusal::Repeated)
        };
        self.entries.push((feature, result.clone()));
        result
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
        })
    }
}

/// Why the startup pass stopped the app.
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum StartupError {
    /// The registration at `entry` (1-based) of `native` was refused.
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
                "native entry {entry}, {feature}, cannot be registered: {refusal}"
            ),
            Self::Mismatch {
                entry,
                reported: Some(code),
            } => write!(
                f,
                "native entry {entry} reported code {code} for a registration the host did not refuse"
            ),
            Self::Mismatch {
                entry,
                reported: None,
            } => write!(
                f,
                "native entry {entry} reached the host but the platform reported no result for it"
            ),
        }
    }
}

/// The sealed grant table: what the startup pass registered. Nothing
/// changes it after the pass.
#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct Grants {
    features: BTreeSet<Feature>,
}

impl Grants {
    /// Whether the app registered `feature`.
    pub fn has(&self, feature: Feature) -> bool {
        self.features.contains(&feature)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn pass(features: &[Feature]) -> (Startup, Vec<u8>) {
        let mut startup = Startup::default();
        let codes = features
            .iter()
            .map(|feature| match startup.register(*feature) {
                Ok(()) => REGISTERED,
                Err(refusal) => refusal.code(),
            })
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
            "native entry 3, Win.Features.files, cannot be registered: it is listed more than once; list each feature once"
        );
    }

    #[test]
    fn the_platform_and_host_must_agree_on_every_entry() {
        let (startup, _) = pass(&[Feature::Grid]);
        assert!(matches!(
            startup.seal(&[REPEATED]),
            Err(StartupError::Mismatch {
                entry: 1,
                reported: Some(REPEATED)
            })
        ));
        let (startup, _) = pass(&[Feature::Grid]);
        assert!(matches!(
            startup.seal(&[]),
            Err(StartupError::Mismatch {
                entry: 1,
                reported: None
            })
        ));
        let (startup, _) = pass(&[Feature::Grid]);
        assert!(matches!(
            startup.seal(&[REGISTERED, REGISTERED]),
            Err(StartupError::Mismatch {
                entry: 2,
                reported: Some(REGISTERED)
            })
        ));
    }

    #[test]
    fn feature_numbers_and_names_are_stable() {
        let numbers: Vec<u8> = Feature::ALL.iter().map(|feature| *feature as u8).collect();
        assert_eq!(numbers, [1, 2, 3, 4, 5, 6, 7, 8]);
        assert_eq!(
            Feature::ImageCodecs.to_string(),
            "Win.Features.image_codecs"
        );
    }
}
