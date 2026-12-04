//! A fuzz smoke test on stable Rust: real and generated command streams,
//! and SplitMix-mutated copies of them, go through the wire `Reader` and
//! `Tree::command`. Every command must apply or return an error, never
//! panic or read past its input, and a command that fails must leave the
//! tree exactly as it was. After every command the tree must pass
//! `check_invariants`.
//!
//! Seeds come from `host/fuzz/corpus/wire_commands/`, recorded from the
//! example specs with `ROC_HOST_WIRE_CORPUS` (see docs/contributing.adoc),
//! and from the model's generator. `ROC_HOST_ITERS` sets the number of
//! mutated inputs.

use super::model::random_stream;
use super::rng::{self, Rng};
use crate::wire::{Declarations, Reader, Tree};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::PathBuf;

/// Feed `data` to a fresh tree, one command at a time, until it ends or
/// a command is refused. Returns how many commands applied.
pub(crate) fn wire_commands(data: &[u8]) -> Result<usize, String> {
    let mut tree = Tree::new();
    let mut reader = Reader::new(data);
    let mut applied = 0;
    while !reader.done() {
        let before = reader.rest().len();
        let Ok(opcode) = reader.u8() else { break };
        let (canonical, changes) = (tree.canonical(), tree.changes().clone());
        let result = tree.command(opcode, &mut reader);
        if reader.rest().len() > before {
            return Err("the reader moved backwards".into());
        }
        tree.check_invariants()
            .map_err(|broken| format!("after opcode {opcode}: {broken}"))?;
        match result {
            Ok(true) => applied += 1,
            Ok(false) => break,
            Err(_) => {
                if tree.canonical() != canonical || *tree.changes() != changes {
                    return Err(format!("failed opcode {opcode} changed the tree"));
                }
                break;
            }
        }
    }
    Ok(applied)
}

fn corpus() -> Vec<(PathBuf, Vec<u8>)> {
    let dir = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("fuzz/corpus/wire_commands");
    let mut files: Vec<_> = std::fs::read_dir(&dir)
        .map(|entries| {
            entries
                .filter_map(|entry| entry.ok().map(|entry| entry.path()))
                .collect()
        })
        .unwrap_or_else(|error| panic!("read the wire corpus {}: {error}", dir.display()));
    assert!(
        !files.is_empty(),
        "the wire corpus {} is empty",
        dir.display()
    );
    files.sort();
    files
        .into_iter()
        .map(|path| {
            let bytes = std::fs::read(&path).unwrap();
            (path, bytes)
        })
        .collect()
}

/// Mutate `seed` once: flip bits, overwrite, insert or delete bytes,
/// corrupt a length-like word, truncate, or splice in part of `other`.
fn mutate(rng: &mut Rng, seed: &[u8], other: &[u8]) -> Vec<u8> {
    let mut data = seed.to_vec();
    for _ in 0..rng.index(4) + 1 {
        if data.is_empty() {
            data.push(rng.byte());
            continue;
        }
        let at = rng.index(data.len());
        match rng.index(7) {
            0 => data[at] ^= 1 << rng.index(8),
            1 => data[at] = rng.byte(),
            2 => data.insert(at, rng.byte()),
            3 => {
                data.remove(at);
            }
            4 => {
                let word: [u8; 4] = *rng.pick(&[
                    [0xff, 0xff, 0xff, 0xff],
                    [0, 0, 0, 0],
                    [1, 0, 0, 0],
                    [0, 1, 0, 0],
                    [0xff, 0xff, 0xff, 0x7f],
                ]);
                for (offset, byte) in word.into_iter().enumerate() {
                    if let Some(slot) = data.get_mut(at + offset) {
                        *slot = byte;
                    }
                }
            }
            5 => data.truncate(at),
            _ if !other.is_empty() => {
                let from = rng.index(other.len());
                let len = rng.index((other.len() - from).min(256)) + 1;
                data.splice(at..at, other[from..from + len].iter().copied());
            }
            _ => data.reverse(),
        }
    }
    data
}

fn run(label: &str, data: &[u8]) -> Result<usize, String> {
    catch_unwind(AssertUnwindSafe(|| wire_commands(data)))
        .unwrap_or_else(|_| Err("panicked".into()))
        .map_err(|error| format!("{label}: {error}"))
}

#[test]
fn recorded_streams_apply_in_full() {
    for (path, bytes) in corpus() {
        let mut tree = Tree::new();
        let mut reader = Reader::new(&bytes);
        while !reader.done() {
            let opcode = reader.u8().unwrap();
            let applied = tree.command(opcode, &mut reader);
            assert!(
                matches!(applied, Ok(true)),
                "{}: opcode {opcode}: {applied:?}",
                path.display()
            );
        }
        tree.check_invariants()
            .unwrap_or_else(|broken| panic!("{}: {broken}", path.display()));
    }
}

#[test]
fn mutated_streams_never_panic_or_corrupt_the_tree() {
    let seed = rng::seed();
    let iterations = rng::iterations(2000);
    let mut seeds: Vec<(String, Vec<u8>)> = corpus()
        .into_iter()
        .map(|(path, bytes)| (path.display().to_string(), bytes))
        .collect();
    let mut generated = Rng::new(seed);
    for index in 0..16 {
        seeds.push((
            format!("generated {index}"),
            random_stream(&mut generated, 80),
        ));
    }
    for (label, bytes) in &seeds {
        run(label, bytes).unwrap();
    }
    // Where each seed's commands start, so mutated inputs keep a prefix of
    // whole commands that build a tree before the damage.
    let boundaries: Vec<Vec<usize>> = seeds
        .iter()
        .map(|(_, bytes)| {
            let mut tree = Tree::new();
            let mut reader = Reader::new(bytes);
            let mut starts = vec![0];
            while let Ok(opcode) = reader.u8() {
                if !matches!(tree.command(opcode, &mut reader), Ok(true)) {
                    break;
                }
                starts.push(bytes.len() - reader.rest().len());
            }
            starts
        })
        .collect();
    let mut applied = 0;
    for case in 0..iterations as u64 {
        let mut rng = Rng::case(seed, case);
        let pick = rng.index(seeds.len());
        let (label, base) = &seeds[pick];
        let (_, other) = rng.pick(&seeds);
        // A window of whole commands from the start, up to 64 KiB so full
        // recorded corpus streams are exercised without truncation.
        let end = boundaries[pick]
            .iter()
            .copied()
            .take_while(|&end| end <= 65_536)
            .last()
            .unwrap_or(0);
        let base = &base[..end.max(base.len().min(64))];
        let data = mutate(&mut rng, base, other);
        applied += run(
            &format!("ROC_HOST_SEED={seed:#x} case {case} from {label}"),
            &data,
        )
        .unwrap_or_else(|error| panic!("{error}\ninput: {data:?}"));
    }
    if std::env::var_os("ROC_HOST_TEST_REPORT").is_some() {
        eprintln!(
            "fuzz: {} seeds, {iterations} mutated inputs, {applied} commands applied",
            seeds.len()
        );
    }
}

#[test]
fn random_bytes_never_panic() {
    let seed = rng::seed();
    for case in 0..rng::iterations(2000) as u64 {
        let mut rng = Rng::case(seed ^ 0xB17E5, case);
        let len = rng.index(64);
        let mut data: Vec<u8> = (0..len).map(|_| rng.byte()).collect();
        // Start most inputs on a real opcode.
        if let Some(first) = data.first_mut() {
            *first = *rng.pick(&[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 21, 22, 23, 26]);
        }
        run(
            &format!("ROC_HOST_SEED={seed:#x} random case {case}"),
            &data,
        )
        .unwrap_or_else(|error| panic!("{error}\ninput: {data:?}"));
        let _ = catch_unwind(|| Declarations::decode(&data))
            .unwrap_or_else(|_| panic!("Declarations::decode panicked on {data:?}"));
    }
}
