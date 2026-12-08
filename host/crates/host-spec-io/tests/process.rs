//! Simulated runs driven by arbitrary jobs: output arrives in order on the
//! stream the `stderr` setting sends it to, `Discard` and `MergeStdout`
//! never stall a job that reads only stdout, `output!` collects or fails at
//! its limit exactly, and process fixtures survive a write and a read.

use host_cmd::{Consumer, Stderr, Stream};
use host_spec_io::fixture::{ArgsRule, Line, ProcEvent, ProcessFixture, RunScript, SimArg};
use host_spec_io::process::{
    CmdAdmitted, Exit, Launch, Output, ProcAnswer, Program, Programs, SimProcess, Until,
};
use proptest::prelude::*;

struct Granted;
impl CmdAdmitted for Granted {}

#[derive(Clone, Debug)]
enum Step {
    Out(Vec<u8>),
    Err(Vec<u8>),
    Wait(u64),
}

fn step() -> impl Strategy<Value = Step> {
    let bytes = || prop::collection::vec(any::<u8>(), 1..40);
    prop_oneof![
        3 => bytes().prop_map(Step::Out),
        3 => bytes().prop_map(Step::Err),
        1 => (0u64..300).prop_map(Step::Wait),
    ]
}

fn run(steps: &[Step], exit: i32) -> RunScript {
    let mut script = RunScript::new(1);
    for step in steps {
        let event = match step {
            Step::Out(b) => ProcEvent::Stdout(b.clone()),
            Step::Err(b) => ProcEvent::Stderr(b.clone()),
            Step::Wait(ms) => ProcEvent::Wait(*ms),
        };
        script.events.push(Line { line: 0, event });
    }
    script.events.push(Line {
        line: 0,
        event: ProcEvent::Exit(exit),
    });
    script
}

fn launch(script: RunScript, stderr: Stderr, consumer: Consumer) -> SimProcess {
    let mut programs = Programs::new();
    let program = Program::Asset("tool".into());
    programs
        .script(
            program.clone(),
            "tool.run",
            ProcessFixture { runs: vec![script] },
        )
        .unwrap();
    programs
        .launch(
            &Granted,
            Launch {
                program: &program,
                args: &[],
                stderr,
                consumer,
            },
            0,
        )
        .unwrap()
}

fn streams(steps: &[Step]) -> (Vec<u8>, Vec<u8>, Vec<u8>) {
    let (mut out, mut err, mut merged) = (Vec::new(), Vec::new(), Vec::new());
    for step in steps {
        match step {
            Step::Out(b) => {
                out.extend(b);
                merged.extend(b);
            }
            Step::Err(b) => {
                err.extend(b);
                merged.extend(b);
            }
            Step::Wait(_) => {}
        }
    }
    (out, err, merged)
}

proptest! {
    #![proptest_config(ProptestConfig {
        cases: 1024,
        failure_persistence: None,
        ..ProptestConfig::default()
    })]

    /// A job reading only stdout gets everything the child wrote there,
    /// and sees it exit, with `Discard` or `MergeStdout` at any buffer size.
    #[test]
    fn discard_and_merge_never_stall_a_stdout_reader(
        steps in prop::collection::vec(step(), 0..16),
        merge in any::<bool>(),
        capacity in 1usize..32,
        bounds in prop::collection::vec(1usize..64, 32),
        code in any::<i32>(),
    ) {
        let mode = if merge { Stderr::MergeStdout } else { Stderr::Discard };
        let mut child = launch(run(&steps, code), mode, Consumer::Stream { capacity });
        let (out, _, merged) = streams(&steps);
        let mut got = Vec::new();
        let mut now = 0;
        for i in 0.. {
            prop_assert!(i < 10_000, "no progress");
            match child.read(Stream::Stdout, bounds[i % bounds.len()], now) {
                ProcAnswer::Ready(bytes) => got.extend(bytes),
                ProcAnswer::End => break,
                ProcAnswer::Pending(Until::Time(at)) => now = at,
                other => prop_assert!(false, "stalled: {:?}", other),
            }
        }
        prop_assert_eq!(got, if merge { merged } else { out });
        prop_assert_eq!(child.wait(now), ProcAnswer::Ready(Exit::Code(code)));
        prop_assert!(child.finished());
    }

    /// With `Pipe`, a job that reads both streams in turn gets each stream
    /// in order; a job reading only stdout stalls exactly when the child
    /// writes more error output than the buffer holds.
    #[test]
    fn piped_streams_arrive_in_order_and_stall_as_documented(
        steps in prop::collection::vec(step(), 0..16),
        capacity in 1usize..32,
    ) {
        let (out, err, _) = streams(&steps);
        let mut child = launch(run(&steps, 0), Stderr::Pipe, Consumer::Stream { capacity });
        let (mut got_out, mut got_err) = (Vec::new(), Vec::new());
        let (mut out_done, mut err_done) = (false, false);
        let mut now = 0;
        for i in 0.. {
            prop_assert!(i < 10_000, "no progress");
            if out_done && err_done { break; }
            let stream = if i % 2 == 0 { Stream::Stdout } else { Stream::Stderr };
            match child.read(stream, 7, now) {
                ProcAnswer::Ready(bytes) => match stream {
                    Stream::Stdout => got_out.extend(bytes),
                    Stream::Stderr => got_err.extend(bytes),
                },
                ProcAnswer::End => match stream {
                    Stream::Stdout => out_done = true,
                    Stream::Stderr => err_done = true,
                },
                ProcAnswer::Pending(Until::Time(at)) => now = now.max(at),
                ProcAnswer::Pending(Until::Stalled(_)) => {}
                other => prop_assert!(false, "{:?}", other),
            }
        }
        prop_assert_eq!(got_out, out);
        prop_assert_eq!(&got_err, &err);

        // Reading only stdout, the child blocks for good at the first
        // stderr write that does not fit, which is before its exit.
        let should_stall = err.len() > capacity;
        let mut child = launch(run(&steps, 0), Stderr::Pipe, Consumer::Stream { capacity });
        let mut stalled = false;
        let mut now = 0;
        for i in 0.. {
            prop_assert!(i < 10_000, "no progress");
            match child.read(Stream::Stdout, 64, now) {
                ProcAnswer::Ready(_) => {}
                ProcAnswer::End => break,
                ProcAnswer::Pending(Until::Time(at)) => now = at,
                ProcAnswer::Pending(Until::Stalled(Stream::Stderr)) => { stalled = true; break; }
                other => prop_assert!(false, "{:?}", other),
            }
        }
        prop_assert_eq!(stalled, should_stall);
    }

    /// `output!` returns both streams whole, or `TooLarge` exactly when one
    /// passes the limit.
    #[test]
    fn output_collects_up_to_the_limit(
        steps in prop::collection::vec(step(), 0..12),
        limit in 0usize..120,
        code in any::<i32>(),
    ) {
        let (out, err, _) = streams(&steps);
        let mut child = launch(run(&steps, code), Stderr::Pipe, Consumer::Collect { limit });
        let mut now = 0;
        let answer = loop {
            match child.output(now) {
                ProcAnswer::Pending(Until::Time(at)) => now = at,
                answer => break answer,
            }
        };
        if out.len() > limit || err.len() > limit {
            prop_assert_eq!(answer, ProcAnswer::TooLarge { limit });
        } else {
            prop_assert_eq!(answer, ProcAnswer::Ready(Output { exit: Exit::Code(code), stdout: out, stderr: err }));
        }
    }

    #[test]
    fn process_fixtures_round_trip(
        runs in prop::collection::vec((prop::collection::vec(step(), 0..8), any::<i32>(), prop::collection::vec("[ -~]{0,8}", 0..3)), 0..4),
    ) {
        let fixture = ProcessFixture {
            runs: runs.iter().map(|(steps, code, args)| {
                let mut r = run(steps, *code);
                r.line = 0;
                // Text, packaged and held arguments, by the index's remainder.
                r.args = ArgsRule::Exactly(args.iter().enumerate().map(|(i, a)| match i % 3 {
                    0 => SimArg::Text(a.clone()),
                    1 => SimArg::Asset(a.clone()),
                    _ => SimArg::File(a.clone()),
                }).collect());
                r
            }).collect(),
        };
        let mut again = ProcessFixture::parse(&fixture.to_text()).unwrap();
        again.forget_lines();
        prop_assert_eq!(again, fixture);
    }
}
