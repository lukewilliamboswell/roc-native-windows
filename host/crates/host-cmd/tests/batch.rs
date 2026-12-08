//! The batch-file decision: a batch file is refused before any quoting, in
//! every spelling Windows treats as one, whatever the arguments.
//! See `docs/architecture.adoc#security-cmd`.

use host_cmd::{LaunchError, ProgramRefusal, prepare};
use proptest::prelude::*;

/// Arguments from the BatBadBut research that break out of `cmd.exe`
/// quoting when a runtime quotes for the C runtime only.
const HOSTILE: &[&str] = &[
    "\"&calc.exe",
    "%CMDCMDLINE:~-1%&calc.exe",
    "\"^&calc",
    "x\" & whoami & \"",
    "!PATH!",
    "%PATH%",
    "a\r\nwhoami",
    "trailing\\",
];

fn spellings(ext: &'static str) -> impl Strategy<Value = String> {
    (
        "[A-Za-z0-9 _-]{1,12}",
        prop::collection::vec(any::<bool>(), 4),
        "[. ]{0,6}",
        prop::sample::select(vec![r"C:\scripts\", r"\\?\C:\a b\", "C:/s/", "", "C:"]),
    )
        .prop_map(move |(stem, upper, tail, dir)| {
            let ext: String = ext
                .chars()
                .zip(upper)
                .map(|(c, up)| if up { c.to_ascii_uppercase() } else { c })
                .collect();
            format!("{dir}{stem}{ext}{tail}")
        })
}

proptest! {
    #![proptest_config(ProptestConfig {
        cases: 1024,
        failure_persistence: None,
        ..ProptestConfig::default()
    })]

    #[test]
    fn every_batch_spelling_is_refused(
        name in prop_oneof![spellings(".bat"), spellings(".cmd")],
        args in prop::sample::subsequence(HOSTILE.to_vec(), 0..HOSTILE.len()),
    ) {
        prop_assert_eq!(
            prepare(&name, &args),
            Err(LaunchError::Program(ProgramRefusal::BatchFile))
        );
    }

    #[test]
    fn other_extensions_are_launched(
        name in spellings(".exe"),
        args in prop::sample::subsequence(HOSTILE.to_vec(), 0..HOSTILE.len()),
    ) {
        // Trailing dots and spaces make no batch file of an executable.
        prop_assert!(prepare(&name, &args).is_ok());
    }
}

#[test]
fn the_refusal_comes_before_quoting() {
    // An argument that quoting would refuse does not change the answer.
    assert_eq!(
        prepare(r"C:\s\run.bat. .", &["a\0b"]),
        Err(LaunchError::Program(ProgramRefusal::BatchFile))
    );
}
