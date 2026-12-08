//! The environment block a child starts with: the app's startup
//! environment, with the variables `Cmd.env` set on top.
//!
//! `env` merges. It adds a variable or replaces one of the same name, and
//! never removes the rest, so `SystemRoot`, `PATH` and the others a Windows
//! program expects survive. Windows compares variable names without regard
//! to case; so does the merge. The block is sorted by name, as
//! `CreateProcessW` documents, and its strings are UTF-16.

/// Why a variable could not be set. Nothing was started.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum EnvRefusal {
    /// The name is empty, `"="`, holds a `=` after its first character, or
    /// holds a NUL. Windows could not read it back.
    BadName { index: usize },
    /// The value holds a NUL, which would end it early.
    BadValue { index: usize },
}

/// A name's key for comparison: Windows folds case.
fn fold(name: &[u16]) -> Vec<u16> {
    let mut out = Vec::with_capacity(name.len());
    let mut buf = [0u16; 2];
    for decoded in char::decode_utf16(name.iter().copied()) {
        match decoded {
            Ok(c) => {
                for upper in c.to_uppercase() {
                    out.extend_from_slice(upper.encode_utf16(&mut buf));
                }
            }
            Err(e) => out.push(e.unpaired_surrogate()),
        }
    }
    out
}

fn check_name(name: &str) -> bool {
    !name.is_empty()
        && name != "="
        && !name.contains('\0')
        && !name.chars().skip(1).any(|c| c == '=')
}

/// The block for `CreateProcessW` with `CREATE_UNICODE_ENVIRONMENT`:
/// `name=value\0` for each variable, sorted by folded name, then a final
/// `\0`. `inherited` is the app's startup environment, as Windows gives
/// it; `set` are the app's variables, later ones winning.
pub fn block(
    inherited: &[(Vec<u16>, Vec<u16>)],
    set: &[(String, String)],
) -> Result<Vec<u16>, EnvRefusal> {
    for (index, (name, value)) in set.iter().enumerate() {
        if !check_name(name) {
            return Err(EnvRefusal::BadName { index });
        }
        if value.contains('\0') {
            return Err(EnvRefusal::BadValue { index });
        }
    }
    let mut merged: std::collections::BTreeMap<Vec<u16>, (Vec<u16>, Vec<u16>)> =
        std::collections::BTreeMap::new();
    for (name, value) in inherited {
        merged.insert(fold(name), (name.clone(), value.clone()));
    }
    for (name, value) in set {
        let name: Vec<u16> = name.encode_utf16().collect();
        let value: Vec<u16> = value.encode_utf16().collect();
        // A replaced variable keeps the name the app wrote.
        merged.insert(fold(&name), (name, value));
    }
    let mut out = Vec::new();
    for (name, value) in merged.into_values() {
        out.extend(name);
        out.push(u16::from(b'='));
        out.extend(value);
        out.push(0);
    }
    if out.is_empty() {
        // An empty block is two NULs.
        out.push(0);
    }
    out.push(0);
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn wide(s: &str) -> Vec<u16> {
        s.encode_utf16().collect()
    }

    fn pairs(block: &[u16]) -> Vec<String> {
        String::from_utf16(block)
            .unwrap()
            .split('\0')
            .filter(|s| !s.is_empty())
            .map(str::to_owned)
            .collect()
    }

    #[test]
    fn set_variables_add_and_replace_and_keep_the_rest() {
        let inherited = vec![
            (wide("SystemRoot"), wide(r"C:\Windows")),
            (wide("Path"), wide(r"C:\bin")),
            (wide("TEMP"), wide(r"C:\t")),
        ];
        let set = vec![
            ("path".to_owned(), r"D:\tools".to_owned()),
            ("ROC_MODE".to_owned(), "fast".to_owned()),
            ("roc_mode".to_owned(), "slow".to_owned()),
        ];
        let got = block(&inherited, &set).unwrap();
        assert_eq!(*got.last().unwrap(), 0);
        assert_eq!(got[got.len() - 2], 0);
        assert_eq!(
            pairs(&got),
            [
                r"path=D:\tools",
                "roc_mode=slow",
                r"SystemRoot=C:\Windows",
                r"TEMP=C:\t"
            ]
        );
    }

    #[test]
    fn hidden_drive_variables_survive() {
        // Windows keeps per-drive working folders as `=C:=C:\...`.
        let inherited = vec![(wide("=C:"), wide(r"C:\work"))];
        let got = block(&inherited, &[]).unwrap();
        assert_eq!(pairs(&got), [r"=C:=C:\work"]);
    }

    #[test]
    fn bad_names_and_values_are_refused() {
        for (name, value, refusal) in [
            ("", "x", EnvRefusal::BadName { index: 0 }),
            ("=", "x", EnvRefusal::BadName { index: 0 }),
            ("A=B", "x", EnvRefusal::BadName { index: 0 }),
            ("A\0", "x", EnvRefusal::BadName { index: 0 }),
            ("A", "x\0y", EnvRefusal::BadValue { index: 0 }),
        ] {
            assert_eq!(
                block(&[], &[(name.into(), value.into())]),
                Err(refusal),
                "{name:?}"
            );
        }
        // A leading `=` is how Windows names its hidden variables.
        assert!(block(&[], &[("=X".into(), "y".into())]).is_ok());
    }

    #[test]
    fn an_empty_block_is_two_nuls() {
        assert_eq!(block(&[], &[]).unwrap(), [0, 0]);
    }
}
