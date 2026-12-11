//! Caller context (D8): who may call which effect.
//!
//! The host knows four contexts an app's Roc code runs in: the startup
//! pass, a page turn, a worker preparation and a worker task. Each effect
//! the host serves belongs to a class with a fixed set of permitted
//! contexts. An effect called anywhere else does nothing and answers
//! [`WrongContext`], the same error with the same code everywhere on the
//! platform.

use std::fmt;

/// Where the calling Roc code runs.
#[derive(Clone, Copy, Debug, Eq, Hash, PartialEq)]
pub enum Context {
    /// `roc_engine_register`, before mount, on the window thread.
    Startup,
    /// A page turn on the window or engine thread.
    PageTurn,
    /// A worker job running a preparation's `prepare!`.
    Preparation,
    /// A worker job running a task's `run!`, or a prepared task's `ask!`.
    Task,
    /// Anywhere else: a host thread that runs no app code.
    Elsewhere,
}

impl Context {
    pub const ALL: [Self; 5] = [
        Self::Startup,
        Self::PageTurn,
        Self::Preparation,
        Self::Task,
        Self::Elsewhere,
    ];
}

impl fmt::Display for Context {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Self::Startup => "the startup pass",
            Self::PageTurn => "a page turn",
            Self::Preparation => "a worker preparation",
            Self::Task => "a worker task",
            Self::Elsewhere => "a host thread that runs no app code",
        })
    }
}

/// A class of effects that share their permitted contexts.
#[derive(Clone, Copy, Debug, Eq, Hash, PartialEq)]
pub enum Effect {
    /// `roc_windows_register_*`: only the startup pass.
    Registration,
    /// The job file effects, `roc_task_*`: a preparation or a task.
    JobFile,
    /// A job's label widths, clocks and random bytes, `roc_job_label_widths`, `roc_job_clock_*` and
    /// `roc_job_random_*` (N5): a task only. A preparation's state must be a
    /// function of its input, which a clock or random bytes would break.
    JobInput,
    /// A waiting effect, `roc_wait_*` (`System.sleep!`): a task only. A
    /// preparation may be cached and re-run, and its answer must depend on
    /// its input alone, so it may not wait on the outside world.
    Wait,
    /// A TCP connection's effects, `roc_tcp_*` (`Tcp`): a task only.
    /// Each waits on the outside world, as [`Effect::Wait`] does; the page
    /// may hold a connection and send it to a task, but not use it.
    Tcp,
    /// Database operations can block and change persistent state.
    Sqlite,
    /// PCM output waits on the consumer and can make sound.
    Audio,
    /// Serial and HID operations in a worker task.
    Device,
}

impl Effect {
    pub const ALL: [Self; 8] = [
        Self::Registration,
        Self::JobFile,
        Self::JobInput,
        Self::Wait,
        Self::Tcp,
        Self::Sqlite,
        Self::Audio,
        Self::Device,
    ];

    /// Whether code running in `context` may call this effect.
    pub const fn permits(self, context: Context) -> bool {
        matches!(
            (self, context),
            (Self::Registration, Context::Startup)
                | (Self::JobFile, Context::Preparation | Context::Task)
                | (
                    Self::JobInput
                        | Self::Wait
                        | Self::Tcp
                        | Self::Sqlite
                        | Self::Device
                        | Self::Audio,
                    Context::Task
                )
        )
    }

    /// Admit a call from `context`, or refuse it with [`WrongContext`].
    pub const fn check(self, context: Context) -> Result<(), WrongContext> {
        if self.permits(context) {
            Ok(())
        } else {
            Err(WrongContext {
                effect: self,
                context,
            })
        }
    }
}

impl fmt::Display for Effect {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Self::Registration => "a feature registration",
            Self::JobFile => "a job file effect",
            Self::JobInput => "a job clock or random effect",
            Self::Wait => "a waiting effect",
            Self::Audio => "a PCM output effect",
            Self::Device => "a device effect",
            Self::Sqlite => "a SQLite effect",
            Self::Tcp => "a TCP connection effect",
        })
    }
}

/// An effect was called in a context that may not call it. Nothing
/// happened.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct WrongContext {
    pub effect: Effect,
    pub context: Context,
}

impl WrongContext {
    /// The code byte every effect answers for this error
    /// (`docs/allocations.adoc`).
    pub const CODE: u8 = 254;
    /// The Roc tag every platform module decodes it to.
    pub const TAG: &'static str = "WrongContext";
}

impl fmt::Display for WrongContext {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(
            f,
            "{}: {} cannot be called from {}",
            Self::TAG,
            self.effect,
            self.context
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn each_effect_class_is_permitted_in_exactly_its_contexts() {
        let permitted = |effect: Effect| -> Vec<Context> {
            Context::ALL
                .into_iter()
                .filter(|context| effect.permits(*context))
                .collect()
        };
        assert_eq!(permitted(Effect::Registration), [Context::Startup]);
        assert_eq!(
            permitted(Effect::JobFile),
            [Context::Preparation, Context::Task]
        );
        assert_eq!(permitted(Effect::JobInput), [Context::Task]);
        assert_eq!(permitted(Effect::Wait), [Context::Task]);
        assert_eq!(permitted(Effect::Audio), [Context::Task]);
        assert_eq!(permitted(Effect::Device), [Context::Task]);
        assert_eq!(permitted(Effect::Sqlite), [Context::Task]);
        assert_eq!(permitted(Effect::Tcp), [Context::Task]);
        for effect in Effect::ALL {
            assert!(!effect.permits(Context::Elsewhere));
        }
    }

    #[test]
    fn a_refusal_names_the_effect_and_the_context() {
        let refusal = Effect::Registration.check(Context::Task).unwrap_err();
        assert_eq!(
            refusal,
            WrongContext {
                effect: Effect::Registration,
                context: Context::Task
            }
        );
        assert_eq!(
            refusal.to_string(),
            "WrongContext: a feature registration cannot be called from a worker task"
        );
        assert_eq!(Effect::JobFile.check(Context::Preparation), Ok(()));
        assert_eq!(WrongContext::CODE, 254);
    }
}
