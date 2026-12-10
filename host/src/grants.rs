//! The startup pass and the sealed, process-wide grant table: the shell of
//! `host_policy::grants`.
//!
//! The window thread opens a [`Startup`] table, runs the app's `grants`
//! registrations through `roc_engine_register`, and seals the result into
//! one write-once table for the life of the process. Each
//! `roc_windows_register_*` function goes through [`register`]: outside an
//! open pass on its own thread it changes nothing and answers
//! [`WRONG_CONTEXT`], so a late or off-thread registration cannot add a
//! feature or a grant.

use crate::Result;
use host_policy::context::{Effect, WrongContext};
use host_policy::grants::{Feature, Grant, Grants, REGISTERED, Startup};
use host_policy::http::Policy;
use std::cell::RefCell;
use std::sync::OnceLock;

/// Answered to a registration made outside the startup pass, including any
/// made after the table was sealed.
pub(crate) const WRONG_CONTEXT: u8 = WrongContext::CODE;

thread_local! {
    /// The table of the startup pass running on this thread, if any.
    static STARTUP: RefCell<Option<Startup>> = const { RefCell::new(None) };
}

static SEALED: OnceLock<Grants> = OnceLock::new();

/// Register `feature`, which carries no grant, in the open startup pass
/// and, if it is admitted, run `install`, which stores the feature's native
/// implementation. Answers the byte the registration returns to Roc.
pub(crate) fn register(feature: Feature, install: impl FnOnce()) -> u8 {
    register_with(feature, Grant::None, install)
}

/// Register `feature` with its `grant`, as [`register`] does. The host
/// validates the grant; a bad one installs nothing and stops startup.
pub(crate) fn register_with(feature: Feature, grant: Grant, install: impl FnOnce()) -> u8 {
    if crate::context::check(Effect::Registration).is_err() {
        return WRONG_CONTEXT;
    }
    let admitted = STARTUP.with_borrow_mut(|open| {
        open.as_mut()
            .map(|startup| startup.register(feature, grant))
    });
    match admitted {
        None => WRONG_CONTEXT,
        Some(Err(refusal)) => refusal.code(),
        Some(Ok(())) => {
            install();
            REGISTERED
        }
    }
}

/// Whether a startup pass is open on this thread.
pub(crate) fn in_startup() -> bool {
    STARTUP.with_borrow(Option::is_some)
}

/// Run `registrations` as a startup pass on this thread, then close it.
/// `registrations` answers the bytes the platform reports, one per entry
/// of `grants`.
pub(crate) fn run_pass(registrations: impl FnOnce() -> Vec<u8>) -> Result<Grants> {
    struct StartupGuard;
    impl Drop for StartupGuard {
        fn drop(&mut self) {
            let _ = STARTUP.take();
        }
    }

    STARTUP.with_borrow_mut(|open| {
        if open.is_some() {
            return Err("a startup pass is already running".to_string());
        }
        *open = Some(Startup::default());
        Ok(())
    })?;
    let _guard = StartupGuard;
    let codes = registrations();
    let startup = STARTUP.take().ok_or("the startup pass lost its table")?;
    startup.seal(&codes).map_err(|error| error.to_string())
}

/// The startup pass: run the app's registrations on the window thread and
/// seal what they registered for the life of the process. A bad or
/// repeated registration stops startup with a message naming its entry.
pub(crate) fn startup(registrations: impl FnOnce() -> Vec<u8>) -> Result<()> {
    if SEALED.get().is_some() {
        return Err("the startup pass already ran".into());
    }
    let grants = run_pass(registrations)?;
    SEALED
        .set(grants)
        .map_err(|_| "the startup pass already ran".into())
}

/// The sealed table, once the startup pass has run.
pub(crate) fn sealed() -> Option<&'static Grants> {
    SEALED.get()
}

/// The HTTP origins the app granted. Before the startup pass, and in host
/// tests that run none, it admits nothing.
pub(crate) fn http_policy() -> Policy {
    sealed()
        .map(|grants| grants.http().clone())
        .unwrap_or_default()
}

/// Whether the sealed grant table contains `feature`.
#[cfg(test)]
pub(crate) fn has(feature: Feature) -> bool {
    sealed().is_some_and(|grants| grants.has(feature))
}

/// The notifications AppUserModelID granted by `Grants.notifications`, if any.
pub(crate) fn notifications_app_id() -> Option<String> {
    sealed()
        .and_then(|grants| grants.notifications().app_id())
        .map(str::to_owned)
}

/// The single-instance application identifier granted by `Grants.single_instance`, if any.
pub(crate) fn single_instance_app_id() -> Option<String> {
    sealed()
        .and_then(|grants| grants.single_instance().app_id())
        .map(str::to_owned)
}

#[cfg(test)]
mod tests {
    use super::*;
    use host_policy::grants::REPEATED;
    use std::cell::Cell;

    thread_local! {
        static INSTALLED: Cell<u32> = const { Cell::new(0) };
    }

    fn install() {
        INSTALLED.set(INSTALLED.get() + 1);
    }

    #[test]
    fn a_pass_registers_each_listed_feature_once() {
        let grants = run_pass(|| {
            vec![
                register(Feature::Clipboard, install),
                register(Feature::Taskbar, install),
            ]
        })
        .unwrap();
        assert!(grants.has(Feature::Clipboard) && grants.has(Feature::Taskbar));
        assert!(!grants.has(Feature::Http));
        assert_eq!(INSTALLED.get(), 2);
    }

    #[test]
    fn a_repeated_registration_stops_startup_and_installs_nothing_twice() {
        let error = run_pass(|| {
            let codes = vec![
                register(Feature::Files, install),
                register(Feature::Files, install),
            ];
            assert_eq!(codes, [REGISTERED, REPEATED]);
            codes
        })
        .unwrap_err();
        assert_eq!(
            error,
            "grants entry 2, Grants.files, cannot be registered: it is listed more than once; list each feature once"
        );
        assert_eq!(INSTALLED.get(), 1);
    }

    #[test]
    fn after_the_pass_a_registration_changes_nothing() {
        run_pass(|| vec![register(Feature::Workers, install)]).unwrap();
        assert_eq!(register(Feature::Taskbar, install), WRONG_CONTEXT);
        assert_eq!(register(Feature::Workers, install), WRONG_CONTEXT);
        assert_eq!(INSTALLED.get(), 1);
    }

    #[test]
    fn a_registration_from_a_worker_thread_is_refused() {
        // A pass is open on this thread; the worker thread has none.
        run_pass(|| {
            let code = std::thread::spawn(|| {
                crate::abi::register_thread_role(crate::abi::ThreadRole::Worker);
                let code = register(Feature::Http, install);
                assert_eq!(INSTALLED.get(), 0);
                code
            })
            .join()
            .unwrap();
            assert_eq!(code, WRONG_CONTEXT);
            Vec::new()
        })
        .unwrap();
    }

    #[test]
    fn an_unwinding_registration_clears_startup_state() {
        let panicked = std::panic::catch_unwind(|| {
            let _ = run_pass(|| {
                assert!(in_startup());
                panic!("boom during registration");
            });
        });
        assert!(panicked.is_err());
        assert!(!in_startup());
        assert_eq!(register(Feature::Clipboard, install), WRONG_CONTEXT);
        let grants = run_pass(|| vec![register(Feature::Clipboard, install)]).unwrap();
        assert!(grants.has(Feature::Clipboard));
    }
}
