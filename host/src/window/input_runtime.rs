use super::turn_executor::PumpState;
use super::{APP, App};
use crate::surface_input::{
    self, CAPTURE, Packet, PacketPayload, Phase, Queue, Target, ZoneSample, native,
};
use crate::view::Control;
use crate::wire::Key;
use crate::{Event, Result};
use windows_sys::Win32::Foundation::{HWND, LPARAM, WPARAM};
use windows_sys::Win32::UI::Input::KeyboardAndMouse::{
    GetCapture, ReleaseCapture, SetCapture, SetFocus, VK_DOWN, VK_END, VK_HOME, VK_LEFT, VK_NEXT,
    VK_PRIOR, VK_RIGHT, VK_UP,
};
use windows_sys::Win32::UI::WindowsAndMessaging::*;

const KEYS: [(u16, &str); 8] = [
    (VK_LEFT, "ArrowLeft"),
    (VK_RIGHT, "ArrowRight"),
    (VK_UP, "ArrowUp"),
    (VK_DOWN, "ArrowDown"),
    (VK_HOME, "Home"),
    (VK_END, "End"),
    (VK_PRIOR, "PageUp"),
    (VK_NEXT, "PageDown"),
];

#[derive(Clone, Copy)]
struct Drag {
    key: Key,
    hwnd: HWND,
    native: bool,
}

#[derive(Default)]
pub(super) struct InputState {
    queue: Queue,
    captured: Option<Drag>,
    spec_pressed: bool,
}

impl App {
    fn input_handle(&self, key: Key) -> Option<HWND> {
        self.surface
            .at(self.surface.for_key(&self.tree, key)?)?
            .spec_handle(key)
    }

    fn input_target(&self, key: Key, phase: Phase) -> Option<Target> {
        let hwnd = self.input_handle(key)? as usize;
        let (node, listener) = self.tree.mounted_event(key, phase.event())?;
        let kind = if matches!(phase, Phase::KeyDown | Phase::KeyUp) {
            4
        } else {
            3
        };
        (listener.kind == kind).then_some(Target {
            key,
            hwnd,
            node,
            listener,
        })
    }

    fn input_open(&self, key: Key) -> bool {
        let Some(owner) = self.surface.for_key(&self.tree, key) else {
            return false;
        };
        if self.window_blocked(owner) {
            return false;
        }
        self.surface.at(owner).is_some_and(|surface| {
            surface
                .spec_handle(key)
                .is_some_and(|hwnd| surface.input_eligible(hwnd))
        })
    }

    pub(super) fn input_pending(&self) -> bool {
        !self.input.queue.is_empty()
    }

    pub(super) fn reconcile_input(&mut self) {
        if let Some(drag) = self.input.captured {
            // SAFETY: GetCapture queries this UI thread's capture state.
            let native_lost = drag.native && unsafe { GetCapture() } != drag.hwnd;
            if self.input_handle(drag.key) != Some(drag.hwnd)
                || !self.input_open(drag.key)
                || native_lost
            {
                self.cancel_drag();
            }
        }
    }

    pub(super) fn clear_input(&mut self) {
        self.release_drag();
        self.input.queue.clear();
        self.input.spec_pressed = false;
    }

    pub(super) fn cancel_surface_drag(&mut self, surface_id: Key) {
        if let Some(drag) = self.input.captured
            && self.surface.for_key(&self.tree, drag.key) == Some(surface_id)
        {
            self.cancel_drag();
        }
    }

    #[cfg(test)]
    pub(super) fn has_captured_drag(&self) -> bool {
        self.input.captured.is_some()
    }

    #[cfg(test)]
    pub(super) fn pointer_for_test(
        &mut self,
        key: Key,
        phase: Phase,
        location: Option<(Key, u16, u16)>,
    ) {
        let buttons = u16::from(matches!(phase, Phase::Down | Phase::Move));
        self.pointer(key, phase, location, buttons, 0, false);
    }

    fn fresh_sample(&self, sample: &ZoneSample) -> bool {
        self.input_handle(sample.key) == Some(sample.hwnd as HWND)
            && self.input_open(sample.key)
            && self.tree.node(sample.key).attr("pointer-zone") == Some(sample.zone.as_str())
    }

    pub(super) fn next_surface_input_event(&mut self) -> Option<Event> {
        while !self.exited()
            && let Some(packet) = self.input.queue.pop()
        {
            if !self.input_open(packet.target.key) && packet.phase != Phase::Cancel {
                continue;
            }
            if self.input_target(packet.target.key, packet.phase) != Some(packet.target) {
                continue;
            }
            let payload = match packet.payload {
                PacketPayload::Key(bytes) => bytes,
                PacketPayload::Pointer {
                    location,
                    buttons,
                    modifiers,
                } => {
                    let located = match location {
                        Some(ref sample) if self.fresh_sample(sample) => {
                            Some((sample.zone.as_str(), sample.x, sample.y))
                        }
                        Some(_) if packet.phase == Phase::Move => continue,
                        _ => None,
                    };
                    surface_input::pointer_payload(packet.phase, located, buttons, modifiers)
                }
            };
            return Some(Event::Turn {
                node: packet.target.node,
                handler: packet.target.listener.handler,
                payload,
            });
        }
        None
    }

    pub(super) fn drain_input(&mut self) -> Result<()> {
        self.input.queue.frame();
        if self.exited() || self.pump_state != PumpState::Idle {
            return Ok(());
        }
        if !self.input.queue.is_empty() {
            self.open_batch();
            self.step_pump()?;
        }
        Ok(())
    }

    fn release_drag(&mut self) -> Option<Drag> {
        let drag = self.input.captured.take()?;
        if !drag.native {
            self.input.spec_pressed = false;
        }
        // SAFETY: Capture APIs belong to the app's UI thread.
        if drag.native && unsafe { GetCapture() } == drag.hwnd {
            unsafe { ReleaseCapture() };
        }
        Some(drag)
    }

    pub(super) fn cancel_drag(&mut self) {
        if let Some(drag) = self.release_drag() {
            if let Some(target) = self.input_target(drag.key, Phase::Cancel)
                && target.hwnd == drag.hwnd as usize
            {
                let modifiers = if drag.native { native::modifiers() } else { 0 };
                self.input.queue.push(Packet {
                    target,
                    phase: Phase::Cancel,
                    payload: PacketPayload::Pointer {
                        location: None,
                        buttons: 0,
                        modifiers,
                    },
                });
                self.wake();
            } else {
                // Gesture boundaries flush prior paced moves even without a cancel handler.
                self.input.queue.frame();
            }
        }
    }

    fn pointer(
        &mut self,
        key: Key,
        phase: Phase,
        location: Option<(Key, u16, u16)>,
        buttons: u16,
        modifiers: u8,
        real: bool,
    ) {
        let Some(hwnd) = self.input_handle(key) else {
            return;
        };
        if phase == Phase::Cancel {
            if self.input.captured.is_some_and(|drag| drag.hwnd == hwnd) {
                self.cancel_drag();
            }
            return;
        }
        if !self.input_open(key) {
            self.reconcile_input();
            return;
        }
        let target = self.input_target(key, phase);
        if phase == Phase::Down {
            self.cancel_drag();
            let node = self.tree.node(key);
            if real && (node.listens("keydown") || node.listens("keyup")) {
                // SAFETY: hwnd is the live opt-in control on this UI thread.
                unsafe { SetFocus(hwnd) };
            }
            if target.is_some_and(|target| target.listener.policies & CAPTURE != 0) {
                let captured = if real {
                    // SAFETY: SetCapture reports the previous HWND; GetCapture confirms success.
                    unsafe {
                        SetCapture(hwnd);
                        GetCapture() == hwnd
                    }
                } else {
                    true
                };
                if captured {
                    self.input.captured = Some(Drag {
                        key,
                        hwnd,
                        native: real,
                    });
                }
            }
        } else if phase == Phase::Up && self.input.captured.is_some_and(|drag| drag.hwnd == hwnd) {
            self.release_drag();
        }
        if let Some(target) = target {
            let located = location.and_then(|(hit, x, y)| {
                let hit_hwnd = self.input_handle(hit)? as usize;
                let zone = self
                    .tree
                    .node(hit)
                    .attr("pointer-zone")
                    .filter(|zone| !zone.is_empty())?;
                Some(ZoneSample {
                    key: hit,
                    hwnd: hit_hwnd,
                    zone: zone.to_owned(),
                    x,
                    y,
                })
            });
            self.input.queue.push(Packet {
                target,
                phase,
                payload: PacketPayload::Pointer {
                    location: located,
                    buttons,
                    modifiers,
                },
            });
            self.wake();
        } else if phase != Phase::Move {
            self.input.queue.frame(); // Gesture boundaries also order listeners without an up handler.
        }
    }

    pub(super) fn spec_pointer(
        &mut self,
        key: Key,
        phase: Phase,
        position: Option<(u16, u16)>,
    ) -> Result<()> {
        if self.input_handle(key).is_none() || self.tree.node(key).attr("pointer-zone").is_none() {
            return Err("pointer input requires a mounted pointer-enabled surface".into());
        }
        let buttons =
            u16::from(phase == Phase::Down || (phase == Phase::Move && self.input.spec_pressed));
        self.pointer(
            key,
            phase,
            position.map(|(x, y)| (key, x, y)),
            buttons,
            0,
            false,
        );
        match phase {
            Phase::Down if self.input_open(key) => self.input.spec_pressed = true,
            Phase::Up | Phase::Cancel => self.input.spec_pressed = false,
            _ => {}
        }
        Ok(())
    }

    fn key_input(
        &mut self,
        key: Key,
        phase: Phase,
        name: &str,
        modifiers: u8,
        repeat: bool,
    ) -> Result<bool> {
        if !self.input_open(key) {
            return Ok(false);
        }
        let Some(target) = self.input_target(key, phase) else {
            return Ok(false);
        };
        let prop = if phase == Phase::KeyDown {
            "keymap-down"
        } else {
            "keymap-up"
        };
        let map = self.tree.node(key).attr(prop).unwrap_or("");
        let Some((prevent, payload)) = surface_input::key_payload(map, name, modifiers, repeat)
        else {
            return Ok(false);
        };
        self.input.queue.push(Packet {
            target,
            phase,
            payload: PacketPayload::Key(payload),
        });
        self.drain_input()?;
        Ok(prevent || !self.input_open(key) || self.input_target(key, phase) != Some(target))
    }

    pub(super) fn spec_key(&mut self, key: Key, name: &str) -> Result<()> {
        let &(code, _) = KEYS
            .iter()
            .find(|(_, key_name)| *key_name == name)
            .ok_or("unsupported navigation key")?;
        let hwnd = self
            .input_handle(key)
            .ok_or("key input needs a mounted control")?;
        let surface = self.surface.active()?;
        let kind = surface.kind(key);
        if matches!(kind, Control::Slider | Control::RangeSlider) {
            if surface.spec_disabled(key)? {
                return Err("control is disabled".into());
            }
            // SAFETY: The live slider handles standard keyboard messages.
            unsafe {
                SendMessageW(hwnd, WM_KEYDOWN, usize::from(code), 1);
                SendMessageW(
                    hwnd,
                    WM_KEYUP,
                    usize::from(code),
                    (1 | (3u32 << 30)) as isize,
                );
            }
            return if kind == Control::RangeSlider {
                self.range_slider_changed(hwnd)
            } else {
                self.slider_changed(hwnd)
            };
        }
        if self.input_target(key, Phase::KeyDown).is_none()
            && self.input_target(key, Phase::KeyUp).is_none()
        {
            return Err("key input requires an opted-in custom surface".into());
        }
        self.key_input(key, Phase::KeyDown, name, 0, false)?;
        self.key_input(key, Phase::KeyUp, name, 0, false)?;
        Ok(())
    }

    pub(super) fn surface_key(&mut self, message: &MSG) -> Result<bool> {
        let phase = match message.message {
            WM_KEYDOWN | WM_SYSKEYDOWN => Phase::KeyDown,
            WM_KEYUP | WM_SYSKEYUP => Phase::KeyUp,
            _ => return Ok(false),
        };
        let Some(&(_, name)) = KEYS.iter().find(|(code, _)| *code == message.wParam as u16) else {
            return Ok(false);
        };
        let Some(key) = self.surface.current().and_then(|s| s.key(message.hwnd)) else {
            return Ok(false);
        };
        self.key_input(
            key,
            phase,
            name,
            native::modifiers(),
            phase == Phase::KeyDown && message.lParam & (1 << 30) != 0,
        )
    }
}

pub(crate) fn queue_surface_mouse(hwnd: HWND, message: u32, wparam: WPARAM, lparam: LPARAM) {
    APP.with(|state| {
        let Ok(mut state) = state.try_borrow_mut() else {
            return;
        };
        let Some(app) = state.as_mut() else { return };
        if app.driven {
            return;
        }
        let phase = native::phase(message);
        if phase == Phase::Cancel {
            if app.input.captured.is_some_and(|drag| drag.hwnd == hwnd) {
                app.cancel_drag();
            }
            return;
        }
        if !app.select_message(hwnd) {
            return;
        }
        let Some(key) = app.surface.current().and_then(|s| s.key(hwnd)) else {
            return;
        };
        let location = native::hit(hwnd, lparam).and_then(|(hit, x, y)| {
            let owner = app.surface.for_handle(hit)?;
            Some((app.surface.at(owner)?.key(hit)?, x, y))
        });
        app.pointer(
            key,
            phase,
            location,
            native::mouse_buttons(wparam),
            native::modifiers(),
            true,
        );
    });
}
