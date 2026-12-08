//! Simulated connections, processes and job-side inputs for a spec run.
//!
//! The spec's setup forms reach the host as plan steps:
//! `setup-tcp-fixture HOST PORT PATH`, `setup-process-fixture named|asset
//! NAME PATH`, `setup-job-inputs PATH`, and `setup-live-effects tcp|cmd`.
//! [`SpecIo::setup`] reads each fixture with the `host-spec-io` parser
//! before the app mounts, so a bad fixture fails the spec at its setup
//! form, and [`install`] puts the result in one process-wide place.
//!
//! The TCP and `Cmd` hosted functions read it from there (T2), on worker
//! threads, which is why it is process-wide and not a window-thread local.
//! Each of them runs its grant check first and only then, if its effect is
//! not live, asks the simulation, passing the check's proof
//! (`host_spec_io::net::Admitted`, `host_spec_io::process::CmdAdmitted`).
//! Nothing here touches grants, so a fixture cannot grant anything.
//!
//! By default a spec opens no real socket and starts no real process: a
//! granted target with no fixture answers `host_spec_io::codes::NO_FIXTURE`.
//! Unlike HTTP, time and entropy, TCP and `Cmd` stay simulated in a `demo`
//! and under a bare `(live-effects)`; only `(live-effects tcp)` and
//! `(live-effects cmd)` make them real.
//!
//! T2 also passes endpoint names through the TCP policy's canonical form
//! (case, trailing dot) when it binds a fixture and when it connects, so
//! the two agree; until then names are kept as the spec writes them.

use crate::Result;
use host_spec_io::fixture::{JobInputs, ProcessFixture, TcpFixture};
use host_spec_io::inputs::Inputs;
use host_spec_io::net::Network;
use host_spec_io::process::{Program, Programs};
use std::sync::{Mutex, OnceLock};

/// What a spec scripted for its connections, processes and job inputs.
#[derive(Debug, Default)]
pub(crate) struct SpecIo {
    pub(crate) live_tcp: bool,
    pub(crate) live_cmd: bool,
    pub(crate) network: Network,
    pub(crate) programs: Programs,
    pub(crate) inputs: Inputs,
    scripted_tcp: bool,
    scripted_cmd: bool,
}

impl SpecIo {
    /// Applies one setup step if it is one of these. `read` reads a fixture
    /// by its path relative to the app. Returns whether the step was one.
    pub(crate) fn setup(
        &mut self,
        command: &str,
        args: &[&str],
        read: impl Fn(&str) -> Result<String>,
    ) -> Result<bool> {
        match (command, args) {
            ("setup-live-effects", ["tcp"]) => self.live_tcp = true,
            ("setup-live-effects", ["cmd"]) => self.live_cmd = true,
            ("setup-tcp-fixture", [host, port, path]) => {
                let port = port
                    .parse::<u16>()
                    .ok()
                    .filter(|&port| port != 0)
                    .ok_or("tcp-fixture needs a port from 1 through 65535")?;
                let fixture =
                    TcpFixture::parse(&read(path)?).map_err(|e| format!("{path}: {e}"))?;
                self.network
                    .script(host, port, path, fixture)
                    .map_err(|_| format!("{host}:{port} already has a fixture"))?;
                self.scripted_tcp = true;
            }
            ("setup-process-fixture", [kind, name, path]) => {
                let program = match *kind {
                    "named" => Program::Named((*name).into()),
                    "asset" => Program::Asset((*name).into()),
                    _ => return Err("process-fixture names a program or an asset".into()),
                };
                let fixture =
                    ProcessFixture::parse(&read(path)?).map_err(|e| format!("{path}: {e}"))?;
                self.programs
                    .script(program.clone(), path, fixture)
                    .map_err(|_| format!("{program} already has a fixture"))?;
                self.scripted_cmd = true;
            }
            ("setup-job-inputs", [path]) => {
                let fixture = JobInputs::parse(&read(path)?).map_err(|e| format!("{path}: {e}"))?;
                self.inputs = Inputs::new(fixture);
            }
            _ => return Ok(false),
        }
        if (self.live_tcp && self.scripted_tcp) || (self.live_cmd && self.scripted_cmd) {
            return Err("a live effect cannot also be scripted with a fixture".into());
        }
        Ok(true)
    }
}

static SPEC_IO: OnceLock<Mutex<SpecIo>> = OnceLock::new();

/// Makes the spec's simulation the process's, once, before the app mounts.
pub(crate) fn install(io: SpecIo) -> Result<()> {
    SPEC_IO
        .set(Mutex::new(io))
        .map_err(|_| "the spec's simulated effects were already installed".into())
}

/// Runs `f` on the spec's simulation, if this process runs a spec.
#[cfg_attr(
    not(test),
    expect(dead_code, reason = "T2's TCP and Cmd hosted functions call this")
)]
pub(crate) fn with<R>(f: impl FnOnce(&mut SpecIo) -> R) -> Option<R> {
    let io = SPEC_IO.get()?;
    let mut io = io.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
    Some(f(&mut io))
}

#[cfg(test)]
mod tests {
    use super::*;
    use host_spec_io::net::{Admitted, Connected, Mode, Opening};

    struct Granted;

    impl Admitted for Granted {
        fn endpoint(&self) -> (&str, u16) {
            ("ldap.test", 389)
        }
    }

    fn files(path: &str) -> Result<String> {
        match path {
            "bind.tcp" => Ok("roc-spec-io 1 tcp\nconnection\nrecv text \"hi\"\n".into()),
            "tool.run" => Ok("roc-spec-io 1 process\nprocess\nexit 0\n".into()),
            "job.inputs" => Ok("roc-spec-io 1 job-inputs\njob 1\nrandom hex 01\n".into()),
            "broken.tcp" => Ok("roc-spec-io 1 tcp\nsend text \"x\"\n".into()),
            _ => Err(format!("cannot read fixture {path}")),
        }
    }

    #[test]
    fn setup_steps_bind_fixtures() {
        let mut io = SpecIo::default();
        assert!(
            io.setup(
                "setup-tcp-fixture",
                &["ldap.test", "389", "bind.tcp"],
                files
            )
            .unwrap()
        );
        assert!(
            io.setup(
                "setup-process-fixture",
                &["asset", "tool", "tool.run"],
                files
            )
            .unwrap()
        );
        assert!(
            io.setup("setup-job-inputs", &["job.inputs"], files)
                .unwrap()
        );
        assert!(
            !io.setup("setup-window-size", &["640", "480"], files)
                .unwrap()
        );
        assert!(!io.setup("setup-live-effects", &[], files).unwrap());
        assert!(
            !io.live_tcp && !io.live_cmd,
            "a bare live-effects leaves TCP and Cmd simulated"
        );
        assert!(matches!(
            io.network.connect(&Granted, Mode::Plain, 0),
            Opening::At {
                outcome: Connected::Ok(_),
                ..
            }
        ));
        assert_eq!(io.inputs.for_job(1).random(1).unwrap(), [1]);
    }

    #[test]
    fn setup_errors_name_the_fixture() {
        let mut io = SpecIo::default();
        assert_eq!(
            io.setup("setup-tcp-fixture", &["h", "1", "broken.tcp"], files)
                .unwrap_err(),
            "broken.tcp: line 2: start the transcript with connection"
        );
        assert!(
            io.setup("setup-tcp-fixture", &["h", "0", "bind.tcp"], files)
                .is_err()
        );
        assert!(
            io.setup("setup-job-inputs", &["missing.inputs"], files)
                .is_err()
        );
        io.setup("setup-tcp-fixture", &["h", "1", "bind.tcp"], files)
            .unwrap();
        assert_eq!(
            io.setup("setup-tcp-fixture", &["h", "1", "bind.tcp"], files)
                .unwrap_err(),
            "h:1 already has a fixture"
        );
        assert!(io.setup("setup-live-effects", &["tcp"], files).is_err());
        assert!(
            io.setup("setup-process-fixture", &["path", "t", "tool.run"], files)
                .is_err()
        );
    }
}
