//! Opt-in simulator for low-powered machines and slow network-backed/cloud-synced
//! folders, controlled by `ROC_WIN_POTATO` and optional per-dimension overrides.
//!
//! When unset or disabled, a single `OnceLock` check returns `None` with no
//! stderr output and no sleep overhead.

use std::sync::OnceLock;
use std::sync::atomic::{AtomicU64, Ordering};
use std::thread;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

const MAX_JITTER_PCT: u32 = 90;
const FALLBACK_SEED: u64 = 0x9e37_79b9_7f4a_7c15;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct PotatoConfig {
    preset: &'static str,
    worker_ms: u64,
    file_ms: u64,
    file_bps: u64,
    max_file_ms: u64,
    folder_ms: u64,
    jitter_pct: u32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct ParsedConfig {
    config: Option<PotatoConfig>,
    warning: Option<String>,
}

const PRESET_POTATO: PotatoConfig = PotatoConfig {
    preset: "potato",
    worker_ms: 450,
    file_ms: 180,
    file_bps: 256_000,
    max_file_ms: 3000,
    folder_ms: 350,
    jitter_pct: 30,
};

const PRESET_MILD: PotatoConfig = PotatoConfig {
    preset: "mild",
    worker_ms: 150,
    file_ms: 60,
    file_bps: 1_000_000,
    max_file_ms: 1500,
    folder_ms: 100,
    jitter_pct: 20,
};

const PRESET_SHAREPOINT: PotatoConfig = PotatoConfig {
    preset: "sharepoint",
    worker_ms: 50,
    file_ms: 600,
    file_bps: 128_000,
    max_file_ms: 5000,
    folder_ms: 800,
    jitter_pct: 35,
};

const PRESET_BRUTAL: PotatoConfig = PotatoConfig {
    preset: "brutal",
    worker_ms: 1200,
    file_ms: 500,
    file_bps: 64_000,
    max_file_ms: 6000,
    folder_ms: 1000,
    jitter_pct: 40,
};

static CONFIG: OnceLock<Option<PotatoConfig>> = OnceLock::new();
static RNG_STATE: AtomicU64 = AtomicU64::new(0);

fn config() -> Option<&'static PotatoConfig> {
    CONFIG
        .get_or_init(|| {
            let parsed = parse_config(|name| std::env::var(name).ok());
            if let Some(warning) = parsed.warning {
                eprintln!("{warning}");
            }
            if let Some(cfg) = parsed.config {
                eprintln!("{}", format_banner(&cfg));
            }
            parsed.config
        })
        .as_ref()
}

fn parse_config(get_env: impl Fn(&str) -> Option<String>) -> ParsedConfig {
    let raw = match get_env("ROC_WIN_POTATO") {
        Some(value) => value,
        None => {
            return ParsedConfig {
                config: None,
                warning: None,
            };
        }
    };
    let normalized = raw.trim().to_ascii_lowercase();
    let (mut cfg, warning) = match normalized.as_str() {
        "" | "0" | "off" => {
            return ParsedConfig {
                config: None,
                warning: None,
            };
        }
        "1" | "true" | "potato" => (PRESET_POTATO, None),
        "mild" => (PRESET_MILD, None),
        "sharepoint" => (PRESET_SHAREPOINT, None),
        "brutal" => (PRESET_BRUTAL, None),
        other => (
            PRESET_POTATO,
            Some(format!(
                "[potato] unknown ROC_WIN_POTATO value {:?}; falling back to preset=potato",
                other
            )),
        ),
    };

    if let Some(value) = parse_u64_env(&get_env, "ROC_WIN_POTATO_WORKER_MS") {
        cfg.worker_ms = value;
    }
    if let Some(value) = parse_u64_env(&get_env, "ROC_WIN_POTATO_FILE_MS") {
        cfg.file_ms = value;
    }
    if let Some(value) = parse_u64_env(&get_env, "ROC_WIN_POTATO_FILE_BPS") {
        cfg.file_bps = value;
    }
    if let Some(value) = parse_u64_env(&get_env, "ROC_WIN_POTATO_MAX_FILE_MS") {
        cfg.max_file_ms = value;
    }
    if let Some(value) = parse_u64_env(&get_env, "ROC_WIN_POTATO_FOLDER_MS") {
        cfg.folder_ms = value;
    }
    if let Some(value) = parse_u64_env(&get_env, "ROC_WIN_POTATO_JITTER_PCT") {
        cfg.jitter_pct = value.min(u64::from(MAX_JITTER_PCT)) as u32;
    }

    ParsedConfig {
        config: Some(cfg),
        warning,
    }
}

fn parse_u64_env(get_env: &impl Fn(&str) -> Option<String>, name: &str) -> Option<u64> {
    let raw = get_env(name)?;
    raw.trim().parse::<u64>().ok()
}

fn format_bps(bps: u64) -> String {
    if bps == 0 {
        "unlimited".to_owned()
    } else if bps.is_multiple_of(1000) {
        format!("{}KB/s", bps / 1000)
    } else {
        format!("{bps}B/s")
    }
}

fn format_banner(cfg: &PotatoConfig) -> String {
    format!(
        "[potato] enabled (preset={}, worker={}ms, file={}ms @ {} cap {}ms, folder={}ms, jitter={}%)",
        cfg.preset,
        cfg.worker_ms,
        cfg.file_ms,
        format_bps(cfg.file_bps),
        cfg.max_file_ms,
        cfg.folder_ms,
        cfg.jitter_pct,
    )
}

fn file_read_delay_ms(cfg: &PotatoConfig, byte_len: usize) -> u64 {
    let transfer_ms = if cfg.file_bps == 0 {
        0
    } else {
        let raw = (byte_len as u128).saturating_mul(1000) / u128::from(cfg.file_bps);
        raw.min(u128::from(cfg.max_file_ms)) as u64
    };
    cfg.file_ms.saturating_add(transfer_ms)
}

fn apply_jitter(base_ms: u64, jitter_pct: u32, rand: u64) -> u64 {
    if base_ms == 0 || jitter_pct == 0 {
        return base_ms;
    }
    let j = u64::from(jitter_pct.min(MAX_JITTER_PCT));
    let low = (u128::from(base_ms) * u128::from(100 - j) / 100) as u64;
    let high = (u128::from(base_ms) * u128::from(100 + j) / 100) as u64;
    let span = high.saturating_sub(low);
    if span == 0 {
        return low;
    }
    low + (rand % (span + 1))
}

fn next_random() -> u64 {
    let mut current = RNG_STATE.load(Ordering::Relaxed);
    if current == 0 {
        let seed = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_or(FALLBACK_SEED, |elapsed| elapsed.as_nanos() as u64);
        current = if seed == 0 { FALLBACK_SEED } else { seed };
        RNG_STATE.store(current, Ordering::Relaxed);
    }
    loop {
        let mut x = current;
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        let next = if x == 0 { FALLBACK_SEED } else { x };
        match RNG_STATE.compare_exchange_weak(current, next, Ordering::Relaxed, Ordering::Relaxed) {
            Ok(_) => return next,
            Err(observed) => {
                current = if observed == 0 {
                    FALLBACK_SEED
                } else {
                    observed
                }
            }
        }
    }
}

fn sleep_with_jitter(base_ms: u64, jitter_pct: u32) {
    let ms = apply_jitter(base_ms, jitter_pct, next_random());
    if ms > 0 {
        thread::sleep(Duration::from_millis(ms));
    }
}

pub(crate) fn delay_worker() {
    if let Some(cfg) = config() {
        sleep_with_jitter(cfg.worker_ms, cfg.jitter_pct);
    }
}

pub(crate) fn delay_file_read(byte_len: usize) {
    if let Some(cfg) = config() {
        let base_ms = file_read_delay_ms(cfg, byte_len);
        sleep_with_jitter(base_ms, cfg.jitter_pct);
    }
}

pub(crate) fn delay_folder_op() {
    if let Some(cfg) = config() {
        sleep_with_jitter(cfg.folder_ms, cfg.jitter_pct);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashMap;

    fn parse_from(pairs: &[(&str, &str)]) -> ParsedConfig {
        let map: HashMap<&str, &str> = pairs.iter().copied().collect();
        parse_config(|name| map.get(name).map(|v| (*v).to_owned()))
    }

    #[test]
    fn disabled_when_unset_or_off() {
        assert_eq!(
            parse_from(&[]),
            ParsedConfig {
                config: None,
                warning: None
            }
        );
        for value in ["", "   ", "0", "off", "OFF", " off "] {
            assert_eq!(
                parse_from(&[("ROC_WIN_POTATO", value)]),
                ParsedConfig {
                    config: None,
                    warning: None
                },
                "value={value:?}"
            );
        }
    }

    #[test]
    fn parses_all_presets() {
        assert_eq!(
            parse_from(&[("ROC_WIN_POTATO", "1")]).config,
            Some(PRESET_POTATO)
        );
        assert_eq!(
            parse_from(&[("ROC_WIN_POTATO", "true")]).config,
            Some(PRESET_POTATO)
        );
        assert_eq!(
            parse_from(&[("ROC_WIN_POTATO", "potato")]).config,
            Some(PRESET_POTATO)
        );
        assert_eq!(
            parse_from(&[("ROC_WIN_POTATO", "mild")]).config,
            Some(PRESET_MILD)
        );
        assert_eq!(
            parse_from(&[("ROC_WIN_POTATO", "sharepoint")]).config,
            Some(PRESET_SHAREPOINT)
        );
        assert_eq!(
            parse_from(&[("ROC_WIN_POTATO", "brutal")]).config,
            Some(PRESET_BRUTAL)
        );
    }

    #[test]
    fn unknown_preset_warns_and_falls_back_to_potato() {
        let parsed = parse_from(&[("ROC_WIN_POTATO", "tater")]);
        assert_eq!(parsed.config, Some(PRESET_POTATO));
        assert!(parsed.warning.is_some());
    }

    #[test]
    fn granular_overrides_and_jitter_clamping() {
        let parsed = parse_from(&[
            ("ROC_WIN_POTATO", "mild"),
            ("ROC_WIN_POTATO_WORKER_MS", "999"),
            ("ROC_WIN_POTATO_FILE_MS", "250"),
            ("ROC_WIN_POTATO_FILE_BPS", "0"),
            ("ROC_WIN_POTATO_MAX_FILE_MS", "4000"),
            ("ROC_WIN_POTATO_FOLDER_MS", "77"),
            ("ROC_WIN_POTATO_JITTER_PCT", "150"),
        ]);
        assert_eq!(
            parsed.config,
            Some(PotatoConfig {
                preset: "mild",
                worker_ms: 999,
                file_ms: 250,
                file_bps: 0,
                max_file_ms: 4000,
                folder_ms: 77,
                jitter_pct: 90,
            })
        );

        let invalid = parse_from(&[
            ("ROC_WIN_POTATO", "potato"),
            ("ROC_WIN_POTATO_WORKER_MS", "nope"),
            ("ROC_WIN_POTATO_JITTER_PCT", "-5"),
        ]);
        assert_eq!(invalid.config, Some(PRESET_POTATO));
    }

    #[test]
    fn banner_matches_expected_format() {
        assert_eq!(
            format_banner(&PRESET_POTATO),
            "[potato] enabled (preset=potato, worker=450ms, file=180ms @ 256KB/s cap 3000ms, folder=350ms, jitter=30%)"
        );
    }

    #[test]
    fn file_read_delay_respects_cap_and_zero_bps() {
        assert_eq!(file_read_delay_ms(&PRESET_POTATO, 0), 180);
        assert_eq!(file_read_delay_ms(&PRESET_POTATO, 256_000), 1180);
        assert_eq!(file_read_delay_ms(&PRESET_POTATO, 50_000_000), 3180);

        let unlimited = PotatoConfig {
            file_bps: 0,
            ..PRESET_POTATO
        };
        assert_eq!(file_read_delay_ms(&unlimited, 50_000_000), 180);
    }

    #[test]
    fn jitter_stays_within_bounds() {
        assert_eq!(apply_jitter(0, 50, 12345), 0);
        assert_eq!(apply_jitter(400, 0, 12345), 400);

        for (base, jitter) in [(100u64, 30u32), (450, 40), (1, 90), (5000, 35)] {
            let low = base * u64::from(100 - jitter) / 100;
            let high = base * u64::from(100 + jitter) / 100;
            for sample in [0, 1, 7, 42, 999, u64::MAX / 2, u64::MAX] {
                let got = apply_jitter(base, jitter, sample);
                assert!(
                    (low..=high).contains(&got),
                    "base={base} jitter={jitter} sample={sample}: {got} not in {low}..={high}"
                );
            }
        }
    }
}
