//! Precision touchpad pinch and pan through DirectManipulation.
//!
//! Uses the "fake viewport" pattern: one `IDirectManipulationViewport` per
//! scene window is configured for panning and zooming but drawn nowhere.
//! When a touchpad contact starts over an interactive canvas
//! (`DM_POINTERHITTEST`), the shell hands the contact to the viewport, pumps
//! `IDirectManipulationUpdateManager::Update` on the animation timer, and
//! turns each change of the content transform into a `(dx, dy, dscale)`
//! step for that canvas. When the manipulation is over (`READY`) the
//! transform is reset with `ZoomToRect`, so it never drifts far from
//! identity.
//!
//! The manager comes from `CoCreateInstance`, so the host gains no static
//! DLL import. It is never created in spec mode, and a window whose COM
//! creation fails keeps the legacy touchpad path (`WM_MOUSEWHEEL`).

use std::sync::{Arc, Mutex, PoisonError};

use windows::Win32::Foundation::{HWND as WinHwnd, RECT};
use windows::Win32::Graphics::DirectManipulation::{
    DIRECTMANIPULATION_CONFIGURATION_INTERACTION, DIRECTMANIPULATION_CONFIGURATION_SCALING,
    DIRECTMANIPULATION_CONFIGURATION_TRANSLATION_INERTIA,
    DIRECTMANIPULATION_CONFIGURATION_TRANSLATION_X, DIRECTMANIPULATION_CONFIGURATION_TRANSLATION_Y,
    DIRECTMANIPULATION_INERTIA, DIRECTMANIPULATION_READY, DIRECTMANIPULATION_RUNNING,
    DIRECTMANIPULATION_STATUS, DIRECTMANIPULATION_VIEWPORT_OPTIONS_MANUALUPDATE,
    DirectManipulationManager, IDirectManipulationContent, IDirectManipulationFrameInfoProvider,
    IDirectManipulationManager, IDirectManipulationUpdateManager, IDirectManipulationViewport,
    IDirectManipulationViewportEventHandler, IDirectManipulationViewportEventHandler_Impl,
};
use windows::Win32::System::Com::{CLSCTX_INPROC_SERVER, CoCreateInstance};
use windows::core::{Ref, implement};
use windows_sys::Win32::Foundation::HWND;

use host_scene::{GestureSource, NodeId, ViewportGesture, ViewportPhase};

/// Side of the square fake viewport, in DirectManipulation units. Content
/// offsets are read as device pixels, as touchpad deltas are reported.
const FAKE_VIEWPORT: f32 = 1000.0;

/// Smaller content offset changes (device px) are jitter: they accumulate
/// until they pass it.
const PAN_JITTER_PX: f32 = 0.5;

/// Smaller relative scale changes are jitter.
const SCALE_JITTER: f32 = 1e-3;

/// Pumps with no running manipulation after a contact before the shell
/// gives up waiting for one (a tap, or a gesture DirectManipulation
/// declined), so the animation timer can stop.
const IDLE_PUMPS: u32 = 30;

/// DirectManipulation status, as far as gestures care.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum PadStatus {
    /// The user is manipulating.
    Running,
    /// The OS coasts after the fingers lifted.
    Inertia,
    /// The manipulation is over and the viewport is idle.
    Ready,
    /// Disabled, suspended or not yet built: anything running is cancelled.
    Other,
}

impl PadStatus {
    fn from_raw(status: DIRECTMANIPULATION_STATUS) -> Self {
        match status {
            DIRECTMANIPULATION_RUNNING => Self::Running,
            DIRECTMANIPULATION_INERTIA => Self::Inertia,
            DIRECTMANIPULATION_READY => Self::Ready,
            _ => Self::Other,
        }
    }
}

/// One touchpad gesture step in device pixels: zoom by `scale_factor` about
/// the gesture anchor, then pan by `delta_px`.
#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) struct PadStep {
    pub(crate) phase: ViewportPhase,
    pub(crate) delta_px: (f32, f32),
    pub(crate) scale_factor: f32,
    pub(crate) momentum: bool,
}

impl PadStep {
    const fn edge(phase: ViewportPhase, momentum: bool) -> Self {
        Self {
            phase,
            delta_px: (0.0, 0.0),
            scale_factor: 1.0,
            momentum,
        }
    }
}

/// Pure mapping from DirectManipulation status changes and content
/// transforms to gesture steps.
///
/// A step that changes the scale zooms only (about the pointer, as the
/// touchpad has no finger positions on screen); otherwise the translation
/// pans. Changes under the jitter thresholds are held back, not dropped, so
/// slow motion still adds up.
#[derive(Clone, Copy, Debug)]
pub(crate) struct PadCore {
    running: Option<bool>,
    scale: f32,
    x: f32,
    y: f32,
}

impl Default for PadCore {
    fn default() -> Self {
        Self {
            running: None,
            scale: 1.0,
            x: 0.0,
            y: 0.0,
        }
    }
}

impl PadCore {
    /// Whether a manipulation is running or coasting.
    pub(crate) const fn running(&self) -> bool {
        self.running.is_some()
    }

    /// The viewport's status changed. Returns the step to report, and
    /// whether the content transform must be reset to identity.
    pub(crate) fn status(&mut self, status: PadStatus) -> (Option<PadStep>, bool) {
        match (status, self.running) {
            (PadStatus::Running, None) => {
                self.running = Some(false);
                (Some(PadStep::edge(ViewportPhase::Begin, false)), false)
            }
            // Touching again during inertia takes the gesture back.
            (PadStatus::Running, Some(_)) => {
                self.running = Some(false);
                (None, false)
            }
            (PadStatus::Inertia, Some(_)) => {
                self.running = Some(true);
                (None, false)
            }
            (PadStatus::Inertia, None) => (None, false),
            (PadStatus::Ready, running) => {
                *self = Self::default();
                let end = running.map(|momentum| PadStep::edge(ViewportPhase::End, momentum));
                (end, true)
            }
            (PadStatus::Other, running) => {
                *self = Self::default();
                let cancel = running.map(|momentum| PadStep::edge(ViewportPhase::Cancel, momentum));
                (cancel, false)
            }
        }
    }

    /// The content transform is now `matrix` (`[m11, m12, m21, m22, dx,
    /// dy]`). Returns an `Update` once the change passes the jitter
    /// thresholds.
    pub(crate) fn content(&mut self, matrix: [f32; 6]) -> Option<PadStep> {
        let [scale, _, _, _, x, y] = matrix;
        if !(scale.is_finite() && scale > 0.0 && x.is_finite() && y.is_finite()) {
            return None;
        }
        let Some(momentum) = self.running else {
            // Idle: the transform is a baseline (such as the reset), not motion.
            *self = Self {
                running: None,
                scale,
                x,
                y,
            };
            return None;
        };
        let factor = scale / self.scale;
        if (factor - 1.0).abs() >= SCALE_JITTER {
            *self = Self {
                running: Some(momentum),
                scale,
                x,
                y,
            };
            return Some(PadStep {
                phase: ViewportPhase::Update,
                delta_px: (0.0, 0.0),
                scale_factor: factor,
                momentum,
            });
        }
        let (dx, dy) = (x - self.x, y - self.y);
        if dx.abs() < PAN_JITTER_PX && dy.abs() < PAN_JITTER_PX {
            return None;
        }
        self.x = x;
        self.y = y;
        Some(PadStep {
            phase: ViewportPhase::Update,
            delta_px: (dx, dy),
            scale_factor: 1.0,
            momentum,
        })
    }
}

/// State shared between the shell and the viewport event handler, which
/// DirectManipulation calls on the window's thread during `Update`.
#[derive(Debug, Default)]
struct Shared {
    core: PadCore,
    steps: Vec<PadStep>,
}

fn lock(shared: &Mutex<Shared>) -> std::sync::MutexGuard<'_, Shared> {
    shared.lock().unwrap_or_else(PoisonError::into_inner)
}

#[implement(IDirectManipulationViewportEventHandler)]
struct Handler {
    shared: Arc<Mutex<Shared>>,
}

impl IDirectManipulationViewportEventHandler_Impl for Handler_Impl {
    fn OnViewportStatusChanged(
        &self,
        viewport: Ref<'_, IDirectManipulationViewport>,
        current: DIRECTMANIPULATION_STATUS,
        previous: DIRECTMANIPULATION_STATUS,
    ) -> windows::core::Result<()> {
        if current == previous {
            return Ok(());
        }
        let reset = {
            let mut shared = lock(&self.shared);
            let (step, reset) = shared.core.status(PadStatus::from_raw(current));
            shared.steps.extend(step);
            reset
        };
        // Outside the lock: the reset reports its own content update.
        if reset && let Some(viewport) = viewport.as_ref() {
            // SAFETY: `viewport` is the live viewport DirectManipulation is
            // reporting on, called on its owning thread.
            unsafe { viewport.ZoomToRect(0.0, 0.0, FAKE_VIEWPORT, FAKE_VIEWPORT, false)? };
        }
        Ok(())
    }

    fn OnViewportUpdated(
        &self,
        _viewport: Ref<'_, IDirectManipulationViewport>,
    ) -> windows::core::Result<()> {
        Ok(())
    }

    fn OnContentUpdated(
        &self,
        _viewport: Ref<'_, IDirectManipulationViewport>,
        content: Ref<'_, IDirectManipulationContent>,
    ) -> windows::core::Result<()> {
        let mut matrix = [0.0_f32; 6];
        // SAFETY: `content` is the live content DirectManipulation is
        // reporting on, and `matrix` holds the six floats it writes.
        unsafe { content.ok()?.GetContentTransform(&mut matrix)? };
        let mut shared = lock(&self.shared);
        if let Some(step) = shared.core.content(matrix) {
            shared.steps.push(step);
        }
        Ok(())
    }
}

/// The canvas a touchpad contact went to, and where the pointer was (DIPs).
#[derive(Clone, Copy, Debug)]
struct Target {
    canvas: NodeId,
    anchor: (f64, f64),
}

/// One window's DirectManipulation fake viewport.
pub(crate) struct Manipulation {
    hwnd: HWND,
    manager: IDirectManipulationManager,
    updates: IDirectManipulationUpdateManager,
    viewport: IDirectManipulationViewport,
    cookie: u32,
    shared: Arc<Mutex<Shared>>,
    target: Option<Target>,
    idle_pumps: u32,
}

impl Manipulation {
    /// Activate DirectManipulation on `hwnd`. `None` in spec mode, for a
    /// window-less host, or when COM refuses: the touchpad then keeps
    /// sending wheel messages.
    pub(crate) fn new(hwnd: HWND) -> Option<Self> {
        if hwnd.is_null() || crate::spec_active() {
            return None;
        }
        Self::create(hwnd).ok()
    }

    fn create(hwnd: HWND) -> windows::core::Result<Self> {
        let window = WinHwnd(hwnd);
        // SAFETY: The UI thread is in an STA (OLE is initialized before any
        // window exists), `hwnd` is a live window it owns, and every
        // interface stays owned by `Self` until `Drop` unregisters it.
        unsafe {
            let manager: IDirectManipulationManager =
                CoCreateInstance(&DirectManipulationManager, None, CLSCTX_INPROC_SERVER)?;
            let updates: IDirectManipulationUpdateManager = manager.GetUpdateManager()?;
            let viewport: IDirectManipulationViewport =
                manager.CreateViewport(None::<&IDirectManipulationFrameInfoProvider>, window)?;
            viewport.ActivateConfiguration(
                DIRECTMANIPULATION_CONFIGURATION_INTERACTION
                    | DIRECTMANIPULATION_CONFIGURATION_TRANSLATION_X
                    | DIRECTMANIPULATION_CONFIGURATION_TRANSLATION_Y
                    | DIRECTMANIPULATION_CONFIGURATION_TRANSLATION_INERTIA
                    | DIRECTMANIPULATION_CONFIGURATION_SCALING,
            )?;
            viewport.SetViewportOptions(DIRECTMANIPULATION_VIEWPORT_OPTIONS_MANUALUPDATE)?;
            let shared = Arc::new(Mutex::new(Shared::default()));
            let handler: IDirectManipulationViewportEventHandler = Handler {
                shared: Arc::clone(&shared),
            }
            .into();
            let cookie = viewport.AddEventHandler(Some(window), &handler)?;
            let rect = RECT {
                left: 0,
                top: 0,
                right: FAKE_VIEWPORT as i32,
                bottom: FAKE_VIEWPORT as i32,
            };
            let ready = viewport
                .SetViewportRect(&rect)
                .and_then(|()| manager.Activate(window))
                .and_then(|()| viewport.Enable())
                .and_then(|()| updates.Update(None::<&IDirectManipulationFrameInfoProvider>));
            if let Err(error) = ready {
                let _ = viewport.RemoveEventHandler(cookie);
                let _ = viewport.Abandon();
                let _ = manager.Deactivate(window);
                return Err(error);
            }
            Ok(Self {
                hwnd,
                manager,
                updates,
                viewport,
                cookie,
                shared,
                target: None,
                idle_pumps: 0,
            })
        }
    }

    /// Hand touchpad contact `pointer_id` to the viewport for a gesture on
    /// `canvas`, anchored at the pointer (`anchor`, DIPs). Returns whether
    /// DirectManipulation took it.
    pub(crate) fn set_contact(
        &mut self,
        pointer_id: u32,
        canvas: NodeId,
        anchor: (f64, f64),
    ) -> bool {
        // A new contact during a running gesture keeps the gesture's canvas.
        if !lock(&self.shared).core.running() {
            self.target = Some(Target { canvas, anchor });
        }
        self.idle_pumps = 0;
        // SAFETY: The viewport is live and owned by this window's thread.
        unsafe { self.viewport.SetContact(pointer_id) }.is_ok()
    }

    /// Whether the animation timer must keep pumping `Update`.
    pub(crate) fn active(&self) -> bool {
        self.target.is_some()
    }

    /// Pump one DirectManipulation frame and return the gestures it
    /// produced, as `(canvas, gesture)` with DIP deltas at DPI `scale`.
    pub(crate) fn pump(&mut self, scale: f32) -> Vec<(NodeId, ViewportGesture)> {
        let Some(target) = self.target else {
            return Vec::new();
        };
        // SAFETY: The update manager is live and owned by this window's
        // thread; it calls `Handler` synchronously.
        let _ = unsafe {
            self.updates
                .Update(None::<&IDirectManipulationFrameInfoProvider>)
        };
        let (steps, running) = {
            let mut shared = lock(&self.shared);
            (std::mem::take(&mut shared.steps), shared.core.running())
        };
        let finished = steps
            .iter()
            .any(|s| matches!(s.phase, ViewportPhase::End | ViewportPhase::Cancel));
        if finished {
            self.target = None;
        } else if !running && steps.is_empty() {
            self.idle_pumps += 1;
            if self.idle_pumps > IDLE_PUMPS {
                self.target = None;
            }
        } else {
            self.idle_pumps = 0;
        }
        steps
            .into_iter()
            .map(|step| (target.canvas, gesture(step, target.anchor, scale)))
            .collect()
    }
}

/// A touchpad step as a canvas gesture at `anchor` (DIPs).
fn gesture(step: PadStep, anchor: (f64, f64), scale: f32) -> ViewportGesture {
    let scale = f64::from(scale.max(0.25));
    ViewportGesture::Continuous {
        phase: step.phase,
        anchor: anchor.into(),
        delta: (
            f64::from(step.delta_px.0) / scale,
            f64::from(step.delta_px.1) / scale,
        )
            .into(),
        scale_factor: f64::from(step.scale_factor),
        source: GestureSource::Touchpad,
        momentum: step.momentum,
    }
}

impl Drop for Manipulation {
    fn drop(&mut self) {
        // SAFETY: Unregisters what `create` registered, on the owning
        // thread; failures (a window already destroyed) leave nothing to undo.
        unsafe {
            let _ = self.viewport.RemoveEventHandler(self.cookie);
            let _ = self.viewport.Abandon();
            let _ = self.manager.Deactivate(WinHwnd(self.hwnd));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn matrix(scale: f32, x: f32, y: f32) -> [f32; 6] {
        [scale, 0.0, 0.0, scale, x, y]
    }

    #[test]
    fn running_pans_and_zooms_then_ready_ends_and_resets() {
        let mut pad = PadCore::default();
        // Content updates while idle only set the baseline.
        assert_eq!(pad.content(matrix(1.0, 3.0, 4.0)), None);
        let (begin, reset) = pad.status(PadStatus::Running);
        assert_eq!(begin, Some(PadStep::edge(ViewportPhase::Begin, false)));
        assert!(!reset);

        // Jitter is held back until it adds up.
        assert_eq!(pad.content(matrix(1.0, 3.3, 4.0)), None);
        let pan = pad.content(matrix(1.0, 3.6, 4.0)).unwrap();
        assert_eq!(pan.phase, ViewportPhase::Update);
        assert!((pan.delta_px.0 - 0.6).abs() < 1e-6 && pan.delta_px.1 == 0.0);
        assert_eq!(pan.scale_factor, 1.0);

        // A scale change zooms only.
        let zoom = pad.content(matrix(1.5, 10.0, 20.0)).unwrap();
        assert_eq!(zoom.delta_px, (0.0, 0.0));
        assert!((zoom.scale_factor - 1.5).abs() < 1e-6);
        let pan = pad.content(matrix(1.5, 12.0, 20.0)).unwrap();
        assert_eq!(pan.delta_px, (2.0, 0.0));

        // Only the OS inertia phase reports momentum.
        assert_eq!(pad.status(PadStatus::Inertia), (None, false));
        assert!(pad.content(matrix(1.5, 20.0, 20.0)).unwrap().momentum);
        let (end, reset) = pad.status(PadStatus::Ready);
        assert_eq!(end, Some(PadStep::edge(ViewportPhase::End, true)));
        assert!(reset);
        assert!(!pad.running());
        // The reset's own content update is a baseline, not motion.
        assert_eq!(pad.content(matrix(1.0, 0.0, 0.0)), None);
        assert_eq!(pad.status(PadStatus::Ready), (None, true));
    }

    #[test]
    fn touching_during_inertia_resumes_and_suspension_cancels() {
        let mut pad = PadCore::default();
        pad.status(PadStatus::Running);
        pad.status(PadStatus::Inertia);
        assert_eq!(pad.status(PadStatus::Running), (None, false));
        assert!(!pad.content(matrix(1.0, 5.0, 0.0)).unwrap().momentum);
        let (cancel, reset) = pad.status(PadStatus::Other);
        assert_eq!(cancel, Some(PadStep::edge(ViewportPhase::Cancel, false)));
        assert!(!reset);
        assert_eq!(pad.status(PadStatus::Other), (None, false));
        // Garbage transforms are ignored.
        pad.status(PadStatus::Running);
        assert_eq!(pad.content(matrix(0.0, 1e9, 0.0)), None);
        assert_eq!(pad.content(matrix(f32::NAN, 0.0, 0.0)), None);
    }

    #[test]
    fn steps_become_touchpad_gestures_in_dips() {
        let step = PadStep {
            phase: ViewportPhase::Update,
            delta_px: (30.0, -15.0),
            scale_factor: 1.25,
            momentum: true,
        };
        let ViewportGesture::Continuous {
            phase,
            anchor,
            delta,
            scale_factor,
            source,
            momentum,
        } = gesture(step, (40.0, 50.0), 1.5)
        else {
            panic!("expected a continuous gesture");
        };
        assert_eq!(phase, ViewportPhase::Update);
        assert_eq!((anchor.x, anchor.y), (40.0, 50.0));
        assert_eq!((delta.x, delta.y), (20.0, -10.0));
        assert_eq!(scale_factor, 1.25);
        assert_eq!(source, GestureSource::Touchpad);
        assert!(momentum);
    }
}
