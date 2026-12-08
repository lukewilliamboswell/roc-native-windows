//! Hostile arguments and paths round-trip through the Windows parsing rules.
//!
//! The reference parser below is written from the documented rules, not
//! from the quoting code, so the two can disagree. It has both rule sets a
//! child might use: the Microsoft C runtime from 2008 on (and Rust's std),
//! and `CommandLineToArgvW` with the older runtime. They differ only on
//! `""` inside quotes, which the quoting never writes, so a command line
//! must parse back to the same arguments under both.
//!
//! Sources for the rules: "Parsing C command-line arguments" (Microsoft
//! Learn), and David Deley, "How Command Line Parameters Are Parsed"
//! (daviddeley.com), section 5.

use host_cmd::{QuoteError, command_line};
use proptest::prelude::*;

#[derive(Clone, Copy, Debug)]
enum Rules {
    /// The C runtime from 2008 on: `""` inside quotes is a literal quote
    /// and quoting continues.
    Msvcrt2008,
    /// `CommandLineToArgvW` and the older runtime: `""` inside quotes is a
    /// literal quote and quoting ends.
    CommandLineToArgvW,
}

/// Splits a command line into the program name and its arguments.
fn parse(line: &[u16], rules: Rules) -> Vec<String> {
    let chars: Vec<char> = char::decode_utf16(line.iter().copied())
        .map(|c| c.expect("the command line is valid UTF-16"))
        .collect();
    let mut out = Vec::new();
    let mut i = 0;

    // The program name: quotes toggle, nothing escapes, whitespace ends it.
    let mut program = String::new();
    let mut in_quotes = false;
    while i < chars.len() {
        let c = chars[i];
        i += 1;
        match c {
            '"' => in_quotes = !in_quotes,
            ' ' | '\t' if !in_quotes => break,
            _ => program.push(c),
        }
    }
    out.push(program);

    loop {
        while i < chars.len() && (chars[i] == ' ' || chars[i] == '\t') {
            i += 1;
        }
        if i >= chars.len() {
            break;
        }
        let mut arg = String::new();
        let mut in_quotes = false;
        while i < chars.len() {
            let c = chars[i];
            if (c == ' ' || c == '\t') && !in_quotes {
                break;
            }
            if c == '\\' {
                let start = i;
                while i < chars.len() && chars[i] == '\\' {
                    i += 1;
                }
                let n = i - start;
                if i < chars.len() && chars[i] == '"' {
                    arg.extend(std::iter::repeat_n('\\', n / 2));
                    if n % 2 == 1 {
                        arg.push('"');
                        i += 1;
                    }
                    // An even count leaves the quote to the next turn.
                } else {
                    arg.extend(std::iter::repeat_n('\\', n));
                }
                continue;
            }
            if c == '"' {
                i += 1;
                if in_quotes && i < chars.len() && chars[i] == '"' {
                    arg.push('"');
                    i += 1;
                    if let Rules::CommandLineToArgvW = rules {
                        in_quotes = false;
                    }
                } else {
                    in_quotes = !in_quotes;
                }
                continue;
            }
            arg.push(c);
            i += 1;
        }
        out.push(arg);
    }
    out
}

fn round_trip(program: &str, args: &[&str]) {
    let line = command_line(program, args).expect("quotable");
    let mut want = vec![program.to_owned()];
    want.extend(args.iter().map(|a| (*a).to_owned()));
    for rules in [Rules::Msvcrt2008, Rules::CommandLineToArgvW] {
        let got = parse(&line, rules);
        assert_eq!(
            got,
            want,
            "{rules:?} on {:?}",
            String::from_utf16_lossy(&line)
        );
    }
}

/// Characters chosen to break naive quoting, cmd.exe metacharacters, and
/// text outside the Basic Multilingual Plane (a surrogate pair in UTF-16).
fn hostile_char() -> impl Strategy<Value = char> {
    prop_oneof![
        4 => prop::sample::select(vec![
            ' ', '\t', '"', '\\', '%', '!', '^', '&', '|', '<', '>', '(', ')', '\'', '`',
            '*', '?', '\n', '\r', '\u{0b}', '\u{a0}', '\u{3000}', '\u{feff}', 'é', '日', '😀',
        ]),
        1 => any::<char>().prop_filter("no NUL", |c| *c != '\0'),
        2 => prop::char::range('a', 'z'),
    ]
}

fn hostile_arg() -> impl Strategy<Value = String> {
    prop::collection::vec(hostile_char(), 0..24).prop_map(|cs| cs.into_iter().collect())
}

/// A program path: anything a Windows path may hold, which excludes `"`
/// and NUL, including spaces, trailing backslashes and non-ASCII text.
fn program_path() -> impl Strategy<Value = String> {
    prop::collection::vec(
        hostile_char().prop_filter("not in a path", |c| *c != '"'),
        1..24,
    )
    .prop_map(|cs| format!("C:\\{}", cs.into_iter().collect::<String>()))
}

proptest! {
    #![proptest_config(ProptestConfig {
        cases: 2048,
        failure_persistence: None,
        ..ProptestConfig::default()
    })]

    #[test]
    fn hostile_arguments_round_trip(
        program in program_path(),
        args in prop::collection::vec(hostile_arg(), 0..8),
    ) {
        let args: Vec<&str> = args.iter().map(String::as_str).collect();
        round_trip(&program, &args);
    }

    #[test]
    fn backslash_and_quote_runs_round_trip(
        runs in prop::collection::vec((0usize..6, 0usize..4, any::<bool>()), 1..6),
    ) {
        // The edge the rules turn on: n backslashes then a quote, a space,
        // or the end of the argument.
        let arg: String = runs
            .iter()
            .map(|&(slashes, quotes, space)| {
                let mut s = "\\".repeat(slashes);
                s.push_str(&"\"".repeat(quotes));
                if space {
                    s.push(' ');
                }
                s
            })
            .collect();
        round_trip("C:\\tool.exe", &[&arg, &arg]);
    }

    #[test]
    fn a_nul_is_refused_not_truncated(
        before in hostile_arg(),
        after in hostile_arg(),
        index in 0usize..3,
    ) {
        let bad = format!("{before}\0{after}");
        let mut args = vec!["ok"; 3];
        args[index] = &bad;
        prop_assert_eq!(
            command_line("C:\\tool.exe", &args),
            Err(QuoteError::Nul { argument: Some(index) })
        );
    }
}

#[test]
fn known_hostile_arguments() {
    // From the BatBadBut write-up and the standard library's tests. Against
    // an executable these must arrive exactly as written.
    round_trip(
        r"C:\Program Files\tool.exe",
        &[
            "\"&calc.exe",
            "%CMDCMDLINE:~-1%&calc.exe",
            r#"\"&whoami"#,
            r"trailing\",
            r#"a\\"b"#,
            "",
            " ",
            "\"",
            "\"\"",
            r"\\server\share\",
            "two  spaces",
            "tab\there",
            "日本語 テキスト",
            "😀\\\"😀",
        ],
    );
}
