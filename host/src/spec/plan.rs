//! Framing shared by the released CLI and the app's Windows host.

use crate::Result;

pub(crate) const PROTOCOL: &str = "roc-windows-spec 1";
pub(crate) const MAX_PLAN_BYTES: u64 = 4 * 1024 * 1024;

#[derive(Debug, PartialEq, Eq)]
pub(crate) enum Mode {
    Test,
    Demo,
}

#[derive(Debug)]
pub(crate) struct Step<'a> {
    pub(crate) line: usize,
    pub(crate) column: usize,
    pub(crate) command: &'a str,
    pub(crate) args: Vec<&'a str>,
}

impl Step<'_> {
    pub(crate) fn problem(&self, detail: impl std::fmt::Display) -> String {
        format!("{}:{}: {}: {detail}", self.line, self.column, self.command)
    }
}

pub(crate) struct Plan<'a> {
    pub(crate) mode: Mode,
    pub(crate) name: &'a str,
    pub(crate) steps: Vec<Step<'a>>,
}

impl<'a> Plan<'a> {
    pub(crate) fn read(text: &'a str) -> Result<Self> {
        if text.len() as u64 > MAX_PLAN_BYTES || !text.ends_with('\0') {
            return Err("invalid or oversized spec plan".into());
        }
        let mut fields = text.split_terminator('\0');
        if fields.next() != Some(PROTOCOL) {
            return Err(format!("expected protocol {PROTOCOL}"));
        }
        let mode = match fields.next() {
            Some("test") => Mode::Test,
            Some("demo") => Mode::Demo,
            _ => return Err("spec plan has an invalid mode".into()),
        };
        let name = fields
            .next()
            .filter(|name| !name.is_empty())
            .ok_or("spec plan lacks a name")?;
        let mut steps = Vec::new();
        let mut setup_ended = false;
        while let Some(line) = fields.next() {
            let line = positive(Some(line)).ok_or("invalid spec plan line")?;
            let column = positive(fields.next()).ok_or("invalid spec plan column")?;
            let count = positive(fields.next()).ok_or("invalid spec plan field count")?;
            let command = fields
                .next()
                .filter(|name| !name.is_empty())
                .ok_or("missing spec plan command")?;
            let args: Vec<_> = fields.by_ref().take(count - 1).collect();
            let step = Step {
                line,
                column,
                command,
                args,
            };
            if step.args.len() != count - 1 {
                return Err(step.problem("truncated arguments"));
            }
            if command == "expect-exit"
                && (!step.args.is_empty() || fields.clone().next().is_some())
            {
                return Err(step.problem(
                    "expect-exit takes no arguments and must be the final scenario step",
                ));
            }
            if command.starts_with("setup-") {
                if setup_ended {
                    return Err(step.problem("setup must precede scenario steps"));
                }
            } else {
                setup_ended = true;
            }
            steps.push(step);
        }
        if !setup_ended {
            return Err("spec plan lacks scenario steps".into());
        }
        Ok(Self { mode, name, steps })
    }
}

/// The first locator components can name native surfaces. The remaining
/// pairs describe ordinary Win32 controls in one surface's content tree.
#[derive(Clone, Default)]
pub(crate) struct Locator<'a> {
    pub(crate) window: Option<&'a str>,
    pub(crate) dialog: Option<&'a str>,
    pub(crate) controls: Vec<(&'a str, &'a str)>,
}

impl<'a> Locator<'a> {
    pub(crate) fn read<'fields>(fields: &'fields [&'a str]) -> Result<(Self, &'fields [&'a str])> {
        let (count, rest) = fields.split_first().ok_or("step needs a locator")?;
        let width = positive(Some(count))
            .and_then(|count| count.checked_mul(2))
            .ok_or("invalid locator size")?;
        let (encoded, args) = rest.split_at_checked(width).ok_or("truncated locator")?;
        let mut selectors = encoded.as_chunks::<2>().0;
        let mut locator = Self::default();
        if let [["window", title], rest @ ..] = selectors {
            locator.window = Some(*title);
            selectors = rest;
        }
        if let [["dialog", title], rest @ ..] = selectors {
            locator.dialog = Some(*title);
            selectors = rest;
        }
        if [locator.window, locator.dialog]
            .into_iter()
            .flatten()
            .any(str::is_empty)
        {
            return Err("window and dialog locators need a title".into());
        }
        for &[kind, label] in selectors {
            if matches!(kind, "window" | "dialog") {
                return Err("a window or dialog scope must precede control locators".into());
            }
            locator.controls.push((kind, label));
        }
        Ok((locator, args))
    }

    pub(crate) fn names_surface(&self) -> bool {
        self.window.is_some() || self.dialog.is_some()
    }
}

/// Growth expectation rule parsed from `(expect-growth constant|linear ...)` steps.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum GrowthOrder {
    Constant,
    Linear,
}

impl GrowthOrder {
    pub(crate) fn parse(raw: &str) -> Result<Self> {
        match raw {
            "constant" => Ok(Self::Constant),
            "linear" => Ok(Self::Linear),
            other => Err(format!(
                "expect-growth order must be constant or linear, got {other:?}"
            )),
        }
    }

    pub(crate) fn as_str(&self) -> &'static str {
        match self {
            Self::Constant => "constant",
            Self::Linear => "linear",
        }
    }
}

/// Parsed `(sizes "key" SMALL MEDIUM LARGE)` declaration.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct SizesSpec<'a> {
    pub(crate) key: &'a str,
    pub(crate) small: u64,
    pub(crate) medium: u64,
    pub(crate) large: u64,
}

impl<'a> SizesSpec<'a> {
    pub(crate) fn parse(args: &[&'a str]) -> Result<Self> {
        let [key, s, m, l] = args else {
            return Err("sizes expects (sizes \"key\" SMALL MEDIUM LARGE)".into());
        };
        if key.is_empty() {
            return Err("sizes storage key must not be empty".into());
        }
        let small = s
            .parse::<u64>()
            .ok()
            .filter(|&v| v > 0)
            .ok_or("sizes SMALL must be a positive integer")?;
        let medium = m
            .parse::<u64>()
            .ok()
            .filter(|&v| v > 0)
            .ok_or("sizes MEDIUM must be a positive integer")?;
        let large = l
            .parse::<u64>()
            .ok()
            .filter(|&v| v > 0)
            .ok_or("sizes LARGE must be a positive integer")?;
        if !(small < medium && medium < large) {
            return Err("sizes must satisfy SMALL < MEDIUM < LARGE".into());
        }
        Ok(Self {
            key,
            small,
            medium,
            large,
        })
    }
}

/// A rule line declared in spec setup and recorded in `spec_rules`.
#[derive(Clone, Debug, PartialEq)]
pub(crate) struct SpecRuleDef {
    pub(crate) rule: String,
    pub(crate) place: String,
    pub(crate) measure: String,
    pub(crate) most: f64,
    pub(crate) fix: String,
}

impl SpecRuleDef {
    pub(crate) fn from_setup(command: &str, args: &[&str]) -> Result<Option<Self>> {
        match (command, args) {
            ("setup-limit", [place, measure, most_str, fix]) => {
                let most = most_str
                    .parse::<f64>()
                    .ok()
                    .filter(|&v| v.is_finite() && v > 0.0)
                    .ok_or("setup-limit expects a positive number")?;
                Ok(Some(Self {
                    rule: "limit".into(),
                    place: (*place).into(),
                    measure: (*measure).into(),
                    most,
                    fix: (*fix).into(),
                }))
            }
            ("setup-most-for-each", [place, measure, most_str]) => {
                let count = most_str
                    .parse::<u64>()
                    .ok()
                    .filter(|&v| v > 0)
                    .ok_or("setup-most-for-each expects a positive integer")?;
                Ok(Some(Self {
                    rule: "most-for-each".into(),
                    place: (*place).into(),
                    measure: (*measure).into(),
                    most: count as f64,
                    fix: String::new(),
                }))
            }
            ("setup-spec-digest", [digest]) => {
                if digest.is_empty() {
                    return Err("setup-spec-digest expects a non-empty digest".into());
                }
                Ok(Some(Self {
                    rule: "digest".into(),
                    place: String::new(),
                    measure: (*digest).into(),
                    most: 1.0,
                    fix: String::new(),
                }))
            }
            ("setup-expect-jobs", [outcome, count_str]) => {
                let count = count_str
                    .parse::<u64>()
                    .ok()
                    .filter(|&v| v > 0)
                    .ok_or("setup-expect-jobs expects a positive count")?;
                Ok(Some(Self {
                    rule: "jobs".into(),
                    place: String::new(),
                    measure: (*outcome).into(),
                    most: count as f64,
                    fix: String::new(),
                }))
            }
            (
                "setup-limit" | "setup-most-for-each" | "setup-spec-digest" | "setup-expect-jobs",
                _,
            ) => Err(format!("{command}: invalid arguments")),
            _ => Ok(None),
        }
    }
}

/// Format an `expect-growth` step expectation string as `(expect-growth ...)`.
pub(crate) fn format_growth_expectation(args: &[&str]) -> Result<String> {
    if args.is_empty() {
        return Err("expect-growth expects an order (constant or linear)".into());
    }
    if args.len() == 1 && args[0].starts_with("(expect-growth ") {
        return Ok(args[0].to_owned());
    }
    let order = GrowthOrder::parse(args[0])?;
    if args.len() == 1 {
        return Ok(format!("(expect-growth {})", order.as_str()));
    }
    Ok(format!(
        "(expect-growth {} {})",
        order.as_str(),
        args[1..].join(" ")
    ))
}

fn positive(field: Option<&str>) -> Option<usize> {
    field?.parse().ok().filter(|&n| n != 0)
}

pub(crate) fn valid_file_name(name: &str) -> bool {
    if name.is_empty()
        || name.ends_with(['.', ' '])
        || name
            .chars()
            .any(|c| c < ' ' || [':', '/', '\\', '<', '>', '"', '|', '?', '*'].contains(&c))
    {
        return false;
    }
    let stem = name.split('.').next().unwrap_or("").to_ascii_uppercase();
    !["CON", "NUL", "PRN", "AUX", "CONIN$", "CONOUT$"].contains(&stem.as_str())
        && !["COM", "LPT"].iter().any(|prefix| {
            stem.strip_prefix(prefix).is_some_and(|suffix| {
                matches!(
                    suffix,
                    "1" | "2" | "3" | "4" | "5" | "6" | "7" | "8" | "9" | "¹" | "²" | "³"
                )
            })
        })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn plan(fields: &[&str]) -> String {
        let mut text = fields.join("\0");
        text.push('\0');
        text
    }

    #[test]
    fn reads_source_locations_and_empty_arguments() {
        let source = plan(&[
            PROTOCOL,
            "test",
            "fill",
            "1",
            "2",
            "1",
            "setup-live-effects",
            "3",
            "4",
            "5",
            "fill",
            "1",
            "text-field",
            "Title",
            "",
        ]);
        let parsed = Plan::read(&source).unwrap();
        assert_eq!(parsed.mode, Mode::Test);
        assert_eq!(parsed.name, "fill");
        assert_eq!(parsed.steps[1].args, ["1", "text-field", "Title", ""]);
        assert_eq!(parsed.steps[1].problem("failure"), "3:4: fill: failure");
    }

    #[test]
    fn artifacts_require_a_windows_file_name() {
        for name in ["..", "not/a/name", "aux.bmp", "COM¹", "photo."] {
            assert!(!valid_file_name(name));
        }
        for name in ["Welcome screen", "approved.v2", "résumé"] {
            assert!(valid_file_name(name));
        }
    }

    #[test]
    fn separates_surface_scopes_from_controls_and_arguments() {
        let (locator, args) = Locator::read(&[
            "3",
            "window",
            "Main",
            "dialog",
            "Notes",
            "text-area",
            "Notes",
            "draft",
        ])
        .unwrap();
        assert_eq!(locator.window, Some("Main"));
        assert_eq!(locator.dialog, Some("Notes"));
        assert_eq!(locator.controls, [("text-area", "Notes")]);
        assert_eq!(args, ["draft"]);
        assert!(locator.names_surface());
        assert!(Locator::read(&["2", "button", "Open", "window", "Main"]).is_err());
        assert!(Locator::read(&["1", "window", ""]).is_err());
        assert!(Locator::read(&["2", "dialog", "Unfinished"]).is_err());
        let (legacy, _) = Locator::read(&["1", "button", "dialog"]).unwrap();
        assert!(!legacy.names_surface());
        assert_eq!(legacy.controls, [("button", "dialog")]);
    }

    #[test]
    fn canvas_gestures_carry_a_locator_then_positions() {
        let source = plan(&[
            PROTOCOL, "test", "chart", "1", "2", "7", "pinch", "1", "test-id", "chart", "500",
            "250", "1.5", "2", "2", "9", "drag", "1", "test-id", "chart", "100", "500", "900",
            "500", "10",
        ]);
        let parsed = Plan::read(&source).unwrap();
        let (locator, args) = Locator::read(&parsed.steps[0].args).unwrap();
        assert_eq!(locator.controls, [("test-id", "chart")]);
        assert_eq!(args, ["500", "250", "1.5"]);
        let (_, args) = Locator::read(&parsed.steps[1].args).unwrap();
        assert_eq!(args, ["100", "500", "900", "500", "10"]);
    }

    #[test]
    fn accepts_exit_only_as_a_final_argument_free_step() {
        let terminal = plan(&[PROTOCOL, "test", "close", "1", "2", "1", "expect-exit"]);
        assert!(Plan::read(&terminal).is_ok());
        let early = plan(&[
            PROTOCOL,
            "test",
            "close",
            "1",
            "2",
            "1",
            "expect-exit",
            "2",
            "2",
            "1",
            "await-work",
        ]);
        assert!(Plan::read(&early).is_err());
        let extra = plan(&[
            PROTOCOL,
            "test",
            "close",
            "1",
            "2",
            "2",
            "expect-exit",
            "later",
        ]);
        assert!(Plan::read(&extra).is_err());
    }

    #[test]
    fn reads_resize_window_step() {
        let source = plan(&[
            PROTOCOL,
            "test",
            "responsive",
            "1",
            "2",
            "3",
            "resize-window",
            "800",
            "700",
        ]);
        let parsed = Plan::read(&source).unwrap();
        assert_eq!(parsed.steps.len(), 1);
        assert_eq!(parsed.steps[0].command, "resize-window");
        assert_eq!(parsed.steps[0].args, ["800", "700"]);
    }

    #[test]
    fn reads_virtual_scroll_and_drag_drop_steps() {
        let source = plan(&[
            PROTOCOL,
            "test",
            "virtual-dnd",
            "1",
            "2",
            "5",
            "scroll-to-index",
            "1",
            "test-id",
            "grid",
            "5000",
            "2",
            "2",
            "7",
            "expect-window",
            "1",
            "test-id",
            "grid",
            "4994",
            "22",
            "100000",
            "3",
            "2",
            "8",
            "drag-drop",
            "1",
            "test-id",
            "row-a",
            "1",
            "test-id",
            "row-b",
            "before",
        ]);
        let parsed = Plan::read(&source).unwrap();
        assert_eq!(parsed.steps.len(), 3);
        let (loc0, args0) = Locator::read(&parsed.steps[0].args).unwrap();
        assert_eq!(loc0.controls, [("test-id", "grid")]);
        assert_eq!(args0, ["5000"]);
        let (loc1, args1) = Locator::read(&parsed.steps[1].args).unwrap();
        assert_eq!(loc1.controls, [("test-id", "grid")]);
        assert_eq!(args1, ["4994", "22", "100000"]);
        let (src, rest) = Locator::read(&parsed.steps[2].args).unwrap();
        let (dst, rest) = Locator::read(rest).unwrap();
        assert_eq!(src.controls, [("test-id", "row-a")]);
        assert_eq!(dst.controls, [("test-id", "row-b")]);
        assert_eq!(rest, ["before"]);
    }

    #[test]
    fn rejects_incompatible_and_incomplete_plans() {
        for fields in [
            &["v0", "test", "bad"][..],
            &[PROTOCOL, "test", "no-steps"],
            &[PROTOCOL, "test", "truncated", "1", "2", "2", "wait"],
            &[
                PROTOCOL,
                "test",
                "late-setup",
                "1",
                "2",
                "1",
                "await-work",
                "1",
                "2",
                "1",
                "setup-live-effects",
            ],
        ] {
            assert!(Plan::read(&plan(fields)).is_err());
        }
    }

    #[test]
    fn parses_sizes_expect_growth_and_spec_rules() {
        let sizes = SizesSpec::parse(&["count", "16", "64", "256"]).unwrap();
        assert_eq!(sizes.key, "count");
        assert_eq!((sizes.small, sizes.medium, sizes.large), (16, 64, 256));
        assert!(SizesSpec::parse(&["count", "64", "64", "256"]).is_err());
        assert!(SizesSpec::parse(&["", "16", "64", "256"]).is_err());

        let limit = SpecRuleDef::from_setup(
            "setup-limit",
            &["growth 1", "alloc-calls", "1.3", "fixed-work"],
        )
        .unwrap()
        .unwrap();
        assert_eq!(limit.rule, "limit");
        assert_eq!(limit.place, "growth 1");
        assert_eq!(limit.measure, "alloc-calls");
        assert!((limit.most - 1.3).abs() < f64::EPSILON);
        assert_eq!(limit.fix, "fixed-work");

        let most = SpecRuleDef::from_setup("setup-most-for-each", &["growth 2", "set-text", "4"])
            .unwrap()
            .unwrap();
        assert_eq!(most.rule, "most-for-each");
        assert_eq!(most.most as u64, 4);

        let digest = SpecRuleDef::from_setup("setup-spec-digest", &["sha256:abc"])
            .unwrap()
            .unwrap();
        assert_eq!(digest.rule, "digest");
        assert_eq!(digest.measure, "sha256:abc");

        let jobs = SpecRuleDef::from_setup("setup-expect-jobs", &["cancelled", "2"])
            .unwrap()
            .unwrap();
        assert_eq!(jobs.rule, "jobs");
        assert_eq!(jobs.measure, "cancelled");
        assert_eq!(jobs.most as u64, 2);

        assert!(SpecRuleDef::from_setup("setup-limit", &["growth 1"]).is_err());
        assert_eq!(
            format_growth_expectation(&["constant"]).unwrap(),
            "(expect-growth constant)"
        );
        assert_eq!(
            format_growth_expectation(&["linear", "(view-create <= 2 :times size)"]).unwrap(),
            "(expect-growth linear (view-create <= 2 :times size))"
        );
        assert!(format_growth_expectation(&["quadratic"]).is_err());

        let source = plan(&[
            PROTOCOL,
            "test",
            "growth",
            "1",
            "2",
            "3",
            "setup-spec-source",
            "tests/specs/list.scm",
            "scrolls",
            "2",
            "2",
            "5",
            "setup-limit",
            "growth 1",
            "alloc-calls",
            "1.25",
            "list.md",
            "3",
            "2",
            "2",
            "expect-growth",
            "constant",
        ]);
        let parsed = Plan::read(&source).unwrap();
        assert_eq!(parsed.steps.len(), 3);
        assert_eq!(parsed.steps[2].command, "expect-growth");
    }
}
