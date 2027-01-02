//! When and where to record, from the app's command line or environment.
//!
//! Roc apps never see argv (`main` ignores it), so the host owns the
//! `--host-*` flags. Each setting comes from its flag when given, else
//! from the environment:
//!
//! - `--host-observe` or `ROC_HOST_OBSERVE=1`: record to the default path,
//!   `%LOCALAPPDATA%\<app>\observatory\<UTC stamp>-<pid>.db`, since the
//!   app may be installed where it cannot write.
//! - `--host-observe=PATH` or `ROC_HOST_OBSERVE=PATH`: record to PATH.
//! - `--host-observe-detail=summary|standard|full` or
//!   `ROC_HOST_OBSERVE_DETAIL`: default `standard`.
//! - `--host-observe-buffer-mib=N`: the most memory the chunk pool may
//!   use, default 16 MiB, or 256 MiB at `full` detail, whose allocator
//!   records arrive in bursts of hundreds of thousands a second. The pool
//!   grows only as a burst fills it.
//! - `--host-observe-max-mib=N`: capture size cap, default 2048.
//! - `--host-observe-alloc-sample=N`: at `full` detail, record one in
//!   about N Roc allocator calls as an `allocations` row, chosen by
//!   address; default 64. 1 records every call. Every call still counts
//!   in `alloc_totals`.
//!
//! A capture never overwrites an existing file.

use super::Detail;
use std::path::{Path, PathBuf};

const DEFAULT_BUFFER_MIB: u32 = 16;
const FULL_BUFFER_MIB: u32 = 256;
const DEFAULT_MAX_MIB: u64 = 2048;
const MAX_BUFFER_MIB: u32 = 1024;
/// A busy app makes millions of allocator calls a second, and the writer
/// keeps up with a few hundred thousand rows: one in 64 keeps the rows
/// within reach of the writer while every block of 64 KiB or more is
/// still recorded. See docs/observatory.adoc.
pub(crate) const DEFAULT_ALLOC_SAMPLE: u32 = 64;
const MAX_ALLOC_SAMPLE: u64 = 1 << 20;

/// Buffer backpressure policy recorded in capture `metadata.pressure`.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) enum Pressure {
    #[default]
    Drop,
    Wait,
}

impl Pressure {
    pub(crate) fn as_str(self) -> &'static str {
        match self {
            Pressure::Drop => "drop",
            Pressure::Wait => "wait",
        }
    }
}

/// A session's settings.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Config {
    pub(crate) path: PathBuf,
    pub(crate) detail: Detail,
    pub(crate) pressure: Pressure,
    pub(crate) buffer_mib: u32,
    pub(crate) max_bytes: u64,
    /// Allocator calls per sampled `allocations` row.
    pub(crate) alloc_sample: u32,
}

impl Config {
    /// A config for `path` with the default sizes.
    pub(crate) fn new(path: PathBuf, detail: Detail) -> Config {
        Config {
            path,
            detail,
            pressure: Pressure::Drop,
            buffer_mib: default_buffer_mib(detail),
            max_bytes: DEFAULT_MAX_MIB << 20,
            alloc_sample: DEFAULT_ALLOC_SAMPLE,
        }
    }

    /// The most 64 KiB chunks the pool may hold.
    pub(crate) fn chunks(&self) -> usize {
        self.buffer_mib as usize * (1 << 20) / super::buffer::CHUNK_BYTES
    }
}

/// Where the command line or environment asks to record.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum Target {
    Default,
    Path(PathBuf),
}

/// The parsed request, before the default path is resolved.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Request {
    pub(crate) target: Target,
    pub(crate) detail: Detail,
    pub(crate) pressure: Pressure,
    /// `None` for the detail level's default.
    pub(crate) buffer_mib: Option<u32>,
    pub(crate) max_mib: u64,
    pub(crate) alloc_sample: u32,
}

/// The pool cap when none is given.
pub(crate) fn default_buffer_mib(detail: Detail) -> u32 {
    if detail == Detail::Full {
        FULL_BUFFER_MIB
    } else {
        DEFAULT_BUFFER_MIB
    }
}

/// Parse `args` (without the program name) and the environment. `None`
/// means recording was not asked for. Flags win over the environment.
pub(crate) fn parse(
    args: &[String],
    env: impl Fn(&str) -> Option<String>,
) -> Result<Option<Request>, String> {
    let mut target = None;
    let mut detail = None;
    let mut buffer_mib = None;
    let mut max_mib = None;
    let mut alloc_sample = None;
    for arg in args {
        let Some(rest) = arg.strip_prefix("--host-observe") else {
            continue;
        };
        let (name, value) = match rest.split_once('=') {
            Some((name, value)) => (name, Some(value)),
            None => (rest, None),
        };
        match (name, value) {
            ("", None) => target = Some(Target::Default),
            ("", Some("")) => return Err("--host-observe= needs a path".into()),
            ("", Some(path)) => target = Some(Target::Path(PathBuf::from(path))),
            ("-detail", Some(value)) => detail = Some(parse_detail(value)?),
            ("-buffer-mib", Some(value)) => {
                buffer_mib = Some(parse_number(
                    "--host-observe-buffer-mib",
                    value,
                    MAX_BUFFER_MIB.into(),
                )? as u32);
            }
            ("-max-mib", Some(value)) => {
                max_mib = Some(parse_number("--host-observe-max-mib", value, 1 << 30)?);
            }
            ("-alloc-sample", Some(value)) => {
                alloc_sample = Some(parse_number(
                    "--host-observe-alloc-sample",
                    value,
                    MAX_ALLOC_SAMPLE,
                )? as u32);
            }
            _ => return Err(format!("unknown flag {arg}")),
        }
    }
    let env_parsed = if target.is_none() {
        match env("ROC_HOST_OBSERVE").as_deref().map(str::trim) {
            None | Some("" | "0") => return Ok(None),
            Some("1") => EnvObserve::default(),
            Some(raw) => match parse_env_observe(raw)? {
                Some(parsed) => parsed,
                None => return Ok(None),
            },
        }
    } else {
        EnvObserve::default()
    };
    let target = target.unwrap_or(env_parsed.target);
    let detail = match detail.or(env_parsed.detail) {
        Some(detail) => detail,
        None => match env("ROC_HOST_OBSERVE_DETAIL") {
            Some(value) if !value.trim().is_empty() => parse_detail(value.trim())?,
            _ => Detail::Standard,
        },
    };
    Ok(Some(Request {
        target,
        detail,
        pressure: env_parsed.pressure.unwrap_or(Pressure::Drop),
        buffer_mib: buffer_mib.or(env_parsed.buffer_mib),
        max_mib: max_mib.or(env_parsed.max_mib).unwrap_or(DEFAULT_MAX_MIB),
        alloc_sample: alloc_sample
            .or(env_parsed.alloc_sample)
            .unwrap_or(DEFAULT_ALLOC_SAMPLE),
    }))
}

struct EnvObserve {
    target: Target,
    detail: Option<Detail>,
    pressure: Option<Pressure>,
    buffer_mib: Option<u32>,
    max_mib: Option<u64>,
    alloc_sample: Option<u32>,
}

impl Default for EnvObserve {
    fn default() -> Self {
        Self {
            target: Target::Default,
            detail: None,
            pressure: None,
            buffer_mib: None,
            max_mib: None,
            alloc_sample: None,
        }
    }
}

fn is_directive_token(word: &str) -> bool {
    matches!(
        word,
        "summary"
            | "brief"
            | "standard"
            | "full"
            | "lossless"
            | "wait"
            | "drop"
            | "sentry"
            | "signposts"
    ) || word.starts_with("detail=")
        || word.starts_with("max=")
        || word.starts_with("sample=")
        || word.starts_with("buffer=")
        || word.starts_with("to=")
}

fn parse_env_observe(raw: &str) -> Result<Option<EnvObserve>, String> {
    if !raw.contains(',') && !is_directive_token(raw) {
        return Ok(Some(EnvObserve {
            target: Target::Path(PathBuf::from(raw)),
            ..EnvObserve::default()
        }));
    }
    let mut parsed = EnvObserve::default();
    let mut tail = raw;
    loop {
        if let Some(path) = tail.strip_prefix("to=") {
            if path.is_empty() {
                return Err("ROC_HOST_OBSERVE `to=` requires a destination path".into());
            }
            if path == "none" {
                return Ok(None);
            }
            parsed.target = Target::Path(PathBuf::from(path));
            break;
        }
        let (word, rest) = match tail.split_once(',') {
            Some((word, rest)) => (word.trim(), Some(rest.trim_start())),
            None => (tail.trim(), None),
        };
        match word {
            "summary" | "brief" => parsed.detail = Some(Detail::Summary),
            "standard" => parsed.detail = Some(Detail::Standard),
            "full" => parsed.detail = Some(Detail::Full),
            "lossless" | "wait" => parsed.pressure = Some(Pressure::Wait),
            "drop" => parsed.pressure = Some(Pressure::Drop),
            "sentry" | "signposts" => {}
            _ if word.starts_with("detail=") => {
                parsed.detail = Some(parse_detail(&word["detail=".len()..])?);
            }
            _ if word.starts_with("max=") => {
                parsed.max_mib = Some(parse_number(
                    "ROC_HOST_OBSERVE max",
                    &word["max=".len()..],
                    1 << 20,
                )?);
            }
            _ if word.starts_with("sample=") => {
                parsed.alloc_sample = Some(parse_number(
                    "ROC_HOST_OBSERVE sample",
                    &word["sample=".len()..],
                    MAX_ALLOC_SAMPLE,
                )? as u32);
            }
            _ if word.starts_with("buffer=") => {
                parsed.buffer_mib = Some(parse_number(
                    "ROC_HOST_OBSERVE buffer",
                    &word["buffer=".len()..],
                    4096,
                )? as u32);
            }
            other => {
                return Err(format!("unknown ROC_HOST_OBSERVE setting {other:?}"));
            }
        }
        match rest {
            Some(next) if !next.is_empty() => tail = next,
            Some(_) => return Err("ROC_HOST_OBSERVE has a trailing comma".into()),
            None => break,
        }
    }
    Ok(Some(parsed))
}

fn parse_detail(value: &str) -> Result<Detail, String> {
    if value == "brief" {
        return Ok(Detail::Summary);
    }
    Detail::parse(value).ok_or_else(|| {
        format!("unknown observatory detail {value:?}; use summary, standard or full")
    })
}

fn parse_number(flag: &str, value: &str, max: u64) -> Result<u64, String> {
    match value.parse::<u64>() {
        Ok(n) if (1..=max).contains(&n) => Ok(n),
        _ => Err(format!("{flag} needs a whole number from 1 to {max}")),
    }
}

/// Turn a request into a config: pick the default path when asked, make
/// its directory, and refuse a path that already exists.
pub(crate) fn resolve(
    request: Request,
    default_dir: impl FnOnce() -> Result<PathBuf, String>,
) -> Result<Config, String> {
    let path = match request.target {
        Target::Path(path) => path,
        Target::Default => {
            let now = std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map_or(0, |since| since.as_secs());
            default_dir()?.join(file_name(now, std::process::id()))
        }
    };
    if path.exists() {
        return Err(format!(
            "{} already exists, and a capture never overwrites a file",
            path.display()
        ));
    }
    if let Some(parent) = path
        .parent()
        .filter(|parent| !parent.as_os_str().is_empty())
    {
        std::fs::create_dir_all(parent)
            .map_err(|error| format!("create {}: {error}", parent.display()))?;
    }
    Ok(Config {
        path,
        detail: request.detail,
        pressure: request.pressure,
        buffer_mib: request
            .buffer_mib
            .unwrap_or_else(|| default_buffer_mib(request.detail)),
        max_bytes: request.max_mib << 20,
        alloc_sample: request.alloc_sample,
    })
}

/// The session's config from the process command line and environment.
pub(crate) fn from_environment() -> Result<Option<Config>, String> {
    // std parses GetCommandLineW with the same rules as
    // CommandLineToArgvW, and works in a staticlib host.
    let args: Vec<String> = std::env::args_os()
        .skip(1)
        .map(|arg| arg.to_string_lossy().into_owned())
        .collect();
    let Some(request) = parse(&args, |name| std::env::var(name).ok())? else {
        return Ok(None);
    };
    resolve(request, default_dir).map(Some)
}

/// `%LOCALAPPDATA%\<app>\observatory`.
fn default_dir() -> Result<PathBuf, String> {
    let base = std::env::var_os("LOCALAPPDATA")
        .filter(|base| !base.is_empty())
        .ok_or("LOCALAPPDATA is not set")?;
    Ok(Path::new(&base)
        .join(folder_name(&app_name()))
        .join("observatory"))
}

/// `<UTC yyyymmddThhmmssZ>-<pid>.db`.
pub(crate) fn file_name(unix_secs: u64, pid: u32) -> String {
    format!("{}-{pid}.db", utc_stamp(unix_secs))
}

/// `yyyymmddThhmmssZ` for seconds since the Unix epoch.
pub(crate) fn utc_stamp(unix_secs: u64) -> String {
    let days = (unix_secs / 86_400) as i64;
    let secs = unix_secs % 86_400;
    // Howard Hinnant's civil_from_days.
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = doy - (153 * mp + 2) / 5 + 1;
    let month = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = yoe + era * 400 + i64::from(month <= 2);
    format!(
        "{year:04}{month:02}{day:02}T{:02}{:02}{:02}Z",
        secs / 3600,
        secs / 60 % 60,
        secs % 60
    )
}

/// The app's display name (resource 501), else the executable's stem.
pub(crate) fn app_name() -> String {
    #[cfg(windows)]
    {
        use crate::win32::resources::{APP_NAME, embedded_app_data};
        if let Ok(Some(bytes)) = embedded_app_data(APP_NAME, 64)
            && let Ok(name) = std::str::from_utf8(bytes)
            && !name.trim().is_empty()
        {
            return name.trim().to_owned();
        }
    }
    std::env::current_exe()
        .ok()
        .and_then(|path| {
            path.file_stem()
                .map(|stem| stem.to_string_lossy().into_owned())
        })
        .unwrap_or_else(|| "Roc application".into())
}

/// `name` with the characters a Windows file name cannot hold replaced.
pub(crate) fn folder_name(name: &str) -> String {
    let cleaned: String = name
        .chars()
        .map(|c| match c {
            '<' | '>' | ':' | '"' | '/' | '\\' | '|' | '?' | '*' => '_',
            c if c.is_control() => '_',
            c => c,
        })
        .collect();
    let cleaned = cleaned.trim_matches([' ', '.']);
    if cleaned.is_empty() {
        "Roc application".into()
    } else {
        cleaned.to_owned()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn args(list: &[&str]) -> Vec<String> {
        list.iter().map(|arg| (*arg).to_owned()).collect()
    }

    fn no_env(_: &str) -> Option<String> {
        None
    }

    #[test]
    fn nothing_asked_means_no_recording() {
        assert_eq!(parse(&args(&["--other", "x"]), no_env), Ok(None));
        assert_eq!(
            parse(&args(&["--host-observe-detail=full"]), no_env),
            Ok(None)
        );
        let env = |name: &str| (name == "ROC_HOST_OBSERVE").then(|| "0".to_owned());
        assert_eq!(parse(&[], env), Ok(None));
    }

    #[test]
    fn flags_set_every_field() {
        let request = parse(
            &args(&[
                "--host-observe=C:\\caps\\a.db",
                "--host-observe-detail=full",
                "--host-observe-buffer-mib=4",
                "--host-observe-max-mib=64",
                "--host-observe-alloc-sample=1",
            ]),
            no_env,
        )
        .unwrap()
        .unwrap();
        assert_eq!(
            request,
            Request {
                target: Target::Path("C:\\caps\\a.db".into()),
                detail: Detail::Full,
                pressure: Pressure::Drop,
                buffer_mib: Some(4),
                max_mib: 64,
                alloc_sample: 1,
            }
        );
        let request = parse(&args(&["--host-observe"]), no_env).unwrap().unwrap();
        assert_eq!(request.target, Target::Default);
        assert_eq!(request.detail, Detail::Standard);
        assert_eq!(request.buffer_mib, None);
        assert_eq!(request.max_mib, 2048);
        assert_eq!(request.alloc_sample, DEFAULT_ALLOC_SAMPLE);
    }

    #[test]
    fn environment_applies_only_without_flags() {
        let env = |name: &str| match name {
            "ROC_HOST_OBSERVE" => Some("D:\\env.db".to_owned()),
            "ROC_HOST_OBSERVE_DETAIL" => Some("summary".to_owned()),
            _ => None,
        };
        let request = parse(&[], env).unwrap().unwrap();
        assert_eq!(request.target, Target::Path("D:\\env.db".into()));
        assert_eq!(request.detail, Detail::Summary);
        let request = parse(
            &args(&["--host-observe", "--host-observe-detail=full"]),
            env,
        )
        .unwrap()
        .unwrap();
        assert_eq!(request.target, Target::Default);
        assert_eq!(request.detail, Detail::Full);
        let one = |name: &str| (name == "ROC_HOST_OBSERVE").then(|| "1".to_owned());
        assert_eq!(parse(&[], one).unwrap().unwrap().target, Target::Default);
    }

    #[test]
    fn bad_values_are_errors() {
        for bad in [
            "--host-observe=",
            "--host-observe-detail=loud",
            "--host-observe-buffer-mib=0",
            "--host-observe-buffer-mib=lots",
            "--host-observe-buffer-mib=2000",
            "--host-observe-max-mib=-1",
            "--host-observe-alloc-sample=0",
            "--host-observe-detail",
            "--host-observe-colour=red",
        ] {
            assert!(parse(&args(&[bad]), no_env).is_err(), "{bad} was accepted");
        }
        let env = |name: &str| match name {
            "ROC_HOST_OBSERVE" => Some("1".to_owned()),
            _ => Some("verbose".to_owned()),
        };
        assert!(parse(&[], env).is_err());
    }

    #[test]
    fn default_names_are_utc_stamps() {
        assert_eq!(utc_stamp(0), "19700101T000000Z");
        assert_eq!(utc_stamp(951_782_400), "20000229T000000Z");
        assert_eq!(file_name(1_798_761_599, 42), "20261231T235959Z-42.db");
        assert_eq!(folder_name("My: App?"), "My_ App_");
        assert_eq!(folder_name(" .. "), "Roc application");
    }

    #[test]
    fn resolving_makes_the_folder_and_never_overwrites() {
        let dir = crate::observe::tests::Scratch::new("config");
        let request = Request {
            target: Target::Default,
            detail: Detail::Full,
            pressure: Pressure::Drop,
            buffer_mib: Some(2),
            max_mib: 3,
            alloc_sample: 8,
        };
        let config = resolve(request.clone(), || Ok(dir.join("nested"))).unwrap();
        assert!(dir.join("nested").is_dir());
        assert!(config.path.starts_with(dir.join("nested")));
        assert_eq!(config.chunks(), 32);
        assert_eq!(config.max_bytes, 3 << 20);
        assert_eq!(config.alloc_sample, 8);
        for (detail, mib) in [
            (Detail::Summary, 16),
            (Detail::Standard, 16),
            (Detail::Full, 256),
        ] {
            let config = resolve(
                Request {
                    buffer_mib: None,
                    detail,
                    ..request.clone()
                },
                || Ok(dir.join("defaults")),
            )
            .unwrap();
            assert_eq!(config.buffer_mib, mib, "{detail:?}");
        }

        let taken = dir.join("taken.db");
        std::fs::write(&taken, b"").unwrap();
        let error = resolve(
            Request {
                target: Target::Path(taken),
                ..request
            },
            || unreachable!(),
        )
        .unwrap_err();
        assert!(error.contains("never overwrites"), "{error}");
    }

    #[test]
    fn parses_comma_separated_observing_grammar() {
        let env_val = |v: &str| {
            let owned = v.to_owned();
            move |name: &str| (name == "ROC_HOST_OBSERVE").then(|| owned.clone())
        };

        let r1 = parse(&[], env_val("lossless,sentry,to=D:\\cap.db"))
            .unwrap()
            .unwrap();
        assert_eq!(r1.target, Target::Path("D:\\cap.db".into()));
        assert_eq!(r1.detail, Detail::Standard);
        assert_eq!(r1.pressure, Pressure::Wait);

        let r2 = parse(
            &[],
            env_val("full,lossless,max=512,sample=1,buffer=8,to=--a, b,"),
        )
        .unwrap()
        .unwrap();
        assert_eq!(r2.target, Target::Path("--a, b,".into()));
        assert_eq!(r2.detail, Detail::Full);
        assert_eq!(r2.pressure, Pressure::Wait);
        assert_eq!(r2.max_mib, 512);
        assert_eq!(r2.alloc_sample, 1);
        assert_eq!(r2.buffer_mib, Some(8));

        let r3 = parse(&[], env_val("brief")).unwrap().unwrap();
        assert_eq!(r3.target, Target::Default);
        assert_eq!(r3.detail, Detail::Summary);
        assert_eq!(r3.pressure, Pressure::Drop);

        let r4 = parse(&[], env_val("lossless,sentry")).unwrap().unwrap();
        assert_eq!(r4.target, Target::Default);
        assert_eq!(r4.pressure, Pressure::Wait);

        let r5 = parse(&[], env_val("detail=full,wait,to=out.db"))
            .unwrap()
            .unwrap();
        assert_eq!(r5.target, Target::Path("out.db".into()));
        assert_eq!(r5.detail, Detail::Full);
        assert_eq!(r5.pressure, Pressure::Wait);

        // `to=none` disables file capture cleanly.
        assert_eq!(parse(&[], env_val("sentry,to=none")).unwrap(), None);

        // Invalid grammar values are rejected rather than misinterpreted as filenames.
        assert!(parse(&[], env_val("to=")).is_err());
        assert!(parse(&[], env_val("full,bogus")).is_err());
        assert!(parse(&[], env_val("max=0,to=out.db")).is_err());
        assert!(parse(&[], env_val("full,")).is_err());
    }
}
