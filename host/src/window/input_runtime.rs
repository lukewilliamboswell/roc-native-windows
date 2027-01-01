#[cfg(test)]
use super::APP;
use super::App;
use super::turn_executor::PumpState;
use crate::surface_input::{
    self, CAPTURE, Packet, PacketPayload, Phase, Queue, Target, ZoneSample, native,
};
use crate::wire::{DOCUMENT_KEY_POLICY, KEY_LISTENER_KIND, Key, put_str};
use crate::{Event, Result};
#[cfg(test)]
use windows_sys::Win32::Foundation::WPARAM;
use windows_sys::Win32::Foundation::{HWND, LPARAM};
use windows_sys::Win32::UI::Input::KeyboardAndMouse::{
    GetCapture, GetFocus, ReleaseCapture, SetCapture, SetFocus, VK_ADD, VK_APPS, VK_BACK,
    VK_CAPITAL, VK_CONTROL, VK_DECIMAL, VK_DELETE, VK_DIVIDE, VK_DOWN, VK_END, VK_ESCAPE, VK_F1,
    VK_F24, VK_HOME, VK_INSERT, VK_LCONTROL, VK_LEFT, VK_LMENU, VK_LSHIFT, VK_LWIN, VK_MENU,
    VK_MULTIPLY, VK_NEXT, VK_NUMPAD0, VK_NUMPAD9, VK_OEM_1, VK_OEM_2, VK_OEM_3, VK_OEM_4, VK_OEM_5,
    VK_OEM_6, VK_OEM_7, VK_OEM_102, VK_OEM_COMMA, VK_OEM_MINUS, VK_OEM_PERIOD, VK_OEM_PLUS,
    VK_PRIOR, VK_PROCESSKEY, VK_RCONTROL, VK_RETURN, VK_RIGHT, VK_RMENU, VK_RSHIFT, VK_RWIN,
    VK_SHIFT, VK_SPACE, VK_SUBTRACT, VK_TAB, VK_UP,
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
        if !self.tree.contains(key) {
            return None;
        }
        self.surface
            .at(self.surface.for_key(&self.tree, key)?)?
            .surface_input_handle(key)
    }

    fn input_target(&self, key: Key, phase: Phase) -> Option<Target> {
        let hwnd = self.input_handle(key)? as usize;
        let (node, listener) = self.tree.mounted_event(key, phase.event())?;
        let kind = if matches!(phase, Phase::KeyDown | Phase::KeyUp) {
            KEY_LISTENER_KIND
        } else {
            3
        };
        (listener.kind == kind && (listener.policies & DOCUMENT_KEY_POLICY) == 0).then_some(
            Target {
                key,
                hwnd,
                node,
                listener,
            },
        )
    }

    fn input_open(&self, key: Key) -> bool {
        if !self.tree.contains(key) {
            return false;
        }
        let Some(owner) = self.surface.for_key(&self.tree, key) else {
            return false;
        };
        if self.window_blocked(owner) {
            return false;
        }
        self.surface
            .at(owner)
            .is_some_and(|surface| surface.surface_input_eligible(&self.tree, key))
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

    pub(super) fn release_drag_for_unlisten(&mut self, key: Key) {
        if self.input.captured.is_some_and(|drag| drag.key == key) {
            self.release_drag();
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
        let &(_, _) = KEYS
            .iter()
            .find(|(_, key_name)| *key_name == name)
            .ok_or("custom surfaces take only navigation keys")?;
        let _hwnd = self
            .input_handle(key)
            .ok_or("key input needs a mounted control")?;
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
        let Some(key) = self
            .surface
            .current()
            .and_then(|s| s.focus_key(message.hwnd))
        else {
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

    pub(super) fn document_key(&mut self, surface_id: Key, message: &MSG) -> Result<bool> {
        let phase = match message.message {
            WM_KEYDOWN | WM_SYSKEYDOWN => Phase::KeyDown,
            WM_KEYUP | WM_SYSKEYUP => Phase::KeyUp,
            _ => return Ok(false),
        };
        if !self.tree.has_document_keys() && message.wParam != usize::from(b'C') {
            return Ok(false);
        }
        // SAFETY: Query focus on this UI thread before matching document shortcuts.
        let focus = unsafe { GetFocus() };
        if self.window_blocked(surface_id)
            || self
                .surface
                .at(surface_id)
                .is_some_and(|s| s.editor_composing(focus) || s.has_modal_overlay(&self.tree))
            || crate::modal::has_open_popup(focus)
        {
            return Ok(false);
        }
        let in_text_edit = self
            .surface
            .at(surface_id)
            .is_some_and(|s| s.focused_is_text_edit(&self.tree, focus));
        let mut modifiers = native::modifiers();
        if matches!(message.message, WM_SYSKEYDOWN | WM_SYSKEYUP) && message.lParam & (1 << 29) != 0
        {
            modifiers |= 2;
        }
        let repeat = phase == Phase::KeyDown && message.lParam & (1 << 30) != 0;
        self.dispatch_document_key(
            surface_id,
            phase,
            message.wParam as u16,
            message.lParam,
            modifiers,
            repeat,
            in_text_edit,
        )
    }

    #[allow(clippy::too_many_arguments)]
    pub(super) fn dispatch_document_key(
        &mut self,
        surface_id: Key,
        phase: Phase,
        vk: u16,
        lparam: LPARAM,
        modifiers: u8,
        repeat: bool,
        in_text_edit: bool,
    ) -> Result<bool> {
        if self.exited()
            || self.window_blocked(surface_id)
            || self
                .surface
                .at(surface_id)
                .is_some_and(|s| s.has_modal_overlay(&self.tree))
        {
            return Ok(false);
        }
        let modifiers = modifiers & 0x0F;
        // Preserve the native Copy gesture and its committed text. A raw
        // service request never acquires clipboard authority this way.
        if phase == Phase::KeyDown && modifiers == 5 && vk == u16::from(b'C') && !in_text_edit {
            let target = {
                let mut buttons = self.tree.nodes().filter_map(|(key, node)| {
                    (node.attr("host-copy-shortcut") == Some("ctrl-shift-c")
                        && node.attr("host-copy").is_some()
                        && self.surface.for_key(&self.tree, key) == Some(surface_id))
                    .then_some(key)
                });
                buttons.next().filter(|_| buttons.next().is_none())
            };
            if let Some(key) = target {
                if !repeat {
                    self.invoke_scene_click(key)?;
                }
                return Ok(true);
            }
        }
        if !self.tree.has_document_keys() {
            return Ok(false);
        }
        let shift = (modifiers & 4) != 0;
        let Some(translated) = translate_vk(vk, lparam, shift) else {
            return Ok(false);
        };
        let event_name = phase.event();
        let prop = if phase == Phase::KeyDown {
            "keymap-down"
        } else {
            "keymap-up"
        };
        let is_dialog = self.surface.is_dialog(surface_id);
        let matched =
            self.tree
                .document_key_listeners(event_name)
                .find_map(|(key, node, listener)| {
                    let in_scope = match self.surface.for_key(&self.tree, key) {
                        Some(owner_id) => owner_id == surface_id,
                        None => !is_dialog,
                    };
                    if !in_scope {
                        return None;
                    }
                    let map = self.tree.node(key).attr(prop).unwrap_or("");
                    let (prevent, payload) =
                        match_document_keymap(map, &translated, modifiers, repeat, in_text_edit)?;
                    Some((node, listener.handler, prevent, payload))
                });
        let Some((node, handler, prevent, payload)) = matched else {
            return Ok(false);
        };
        self.deliver(Event::Turn {
            node,
            handler,
            payload,
        })?;
        self.drain_private()?;
        Ok(prevent)
    }
}

/// Translated Win32 virtual key in DOM `KeyboardEvent.key` / `code` form.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(super) struct TranslatedKey {
    pub(super) key: String,
    pub(super) unshifted: Option<&'static str>,
    pub(super) code: String,
}

/// Translate a Win32 `WM_KEYDOWN` / `WM_SYSKEYDOWN` / `WM_KEYUP` / `WM_SYSKEYUP`
/// virtual-key code into the DOM `KeyboardEvent.key` and `code` strings expected
/// by `roc-signals` (`Engine.on_document_key`).
pub(super) fn translate_vk(vk: u16, lparam: LPARAM, shift: bool) -> Option<TranslatedKey> {
    if vk == VK_PROCESSKEY {
        return None;
    }
    let extended = lparam & (1 << 24) != 0;
    let pair = |key: &str, code: &str| {
        Some(TranslatedKey {
            key: key.to_owned(),
            unshifted: None,
            code: code.to_owned(),
        })
    };
    let shifted_pair = |unshifted: &'static str, shifted: &'static str, code: &'static str| {
        Some(TranslatedKey {
            key: if shift { shifted } else { unshifted }.to_owned(),
            unshifted: shift.then_some(unshifted),
            code: code.to_owned(),
        })
    };
    match vk {
        0x41..=0x5A => {
            let upper = vk as u8 as char;
            let lower = (vk as u8).to_ascii_lowercase() as char;
            Some(TranslatedKey {
                key: if shift { upper } else { lower }.to_string(),
                unshifted: None,
                code: format!("Key{upper}"),
            })
        }
        0x30 => shifted_pair("0", ")", "Digit0"),
        0x31 => shifted_pair("1", "!", "Digit1"),
        0x32 => shifted_pair("2", "@", "Digit2"),
        0x33 => shifted_pair("3", "#", "Digit3"),
        0x34 => shifted_pair("4", "$", "Digit4"),
        0x35 => shifted_pair("5", "%", "Digit5"),
        0x36 => shifted_pair("6", "^", "Digit6"),
        0x37 => shifted_pair("7", "&", "Digit7"),
        0x38 => shifted_pair("8", "*", "Digit8"),
        0x39 => shifted_pair("9", "(", "Digit9"),
        vk if (VK_F1..=VK_F24).contains(&vk) => {
            let name = format!("F{}", vk - VK_F1 + 1);
            Some(TranslatedKey {
                code: name.clone(),
                key: name,
                unshifted: None,
            })
        }
        VK_RETURN => pair("Enter", if extended { "NumpadEnter" } else { "Enter" }),
        VK_ESCAPE => pair("Escape", "Escape"),
        VK_TAB => pair("Tab", "Tab"),
        VK_BACK => pair("Backspace", "Backspace"),
        VK_DELETE => pair("Delete", "Delete"),
        VK_INSERT => pair("Insert", "Insert"),
        VK_SPACE => pair(" ", "Space"),
        VK_LEFT => pair("ArrowLeft", "ArrowLeft"),
        VK_RIGHT => pair("ArrowRight", "ArrowRight"),
        VK_UP => pair("ArrowUp", "ArrowUp"),
        VK_DOWN => pair("ArrowDown", "ArrowDown"),
        VK_HOME => pair("Home", "Home"),
        VK_END => pair("End", "End"),
        VK_PRIOR => pair("PageUp", "PageUp"),
        VK_NEXT => pair("PageDown", "PageDown"),
        vk if (VK_NUMPAD0..=VK_NUMPAD9).contains(&vk) => {
            let digit = vk - VK_NUMPAD0;
            Some(TranslatedKey {
                key: digit.to_string(),
                unshifted: None,
                code: format!("Numpad{digit}"),
            })
        }
        VK_MULTIPLY => pair("*", "NumpadMultiply"),
        VK_ADD => pair("+", "NumpadAdd"),
        VK_SUBTRACT => pair("-", "NumpadSubtract"),
        VK_DECIMAL => pair(".", "NumpadDecimal"),
        VK_DIVIDE => pair("/", "NumpadDivide"),
        VK_OEM_1 => shifted_pair(";", ":", "Semicolon"),
        VK_OEM_PLUS => shifted_pair("=", "+", "Equal"),
        VK_OEM_COMMA => shifted_pair(",", "<", "Comma"),
        VK_OEM_MINUS => shifted_pair("-", "_", "Minus"),
        VK_OEM_PERIOD => shifted_pair(".", ">", "Period"),
        VK_OEM_2 => shifted_pair("/", "?", "Slash"),
        VK_OEM_3 => shifted_pair("`", "~", "Backquote"),
        VK_OEM_4 => shifted_pair("[", "{", "BracketLeft"),
        VK_OEM_5 => shifted_pair("\\", "|", "Backslash"),
        VK_OEM_6 => shifted_pair("]", "}", "BracketRight"),
        VK_OEM_7 => shifted_pair("'", "\"", "Quote"),
        VK_OEM_102 => shifted_pair("\\", "|", "IntlBackslash"),
        VK_SHIFT | VK_LSHIFT | VK_RSHIFT => pair(
            "Shift",
            if vk == VK_RSHIFT {
                "ShiftRight"
            } else {
                "ShiftLeft"
            },
        ),
        VK_CONTROL | VK_LCONTROL | VK_RCONTROL => pair(
            "Control",
            if vk == VK_RCONTROL || extended {
                "ControlRight"
            } else {
                "ControlLeft"
            },
        ),
        VK_MENU | VK_LMENU | VK_RMENU => pair(
            "Alt",
            if vk == VK_RMENU || extended {
                "AltRight"
            } else {
                "AltLeft"
            },
        ),
        VK_LWIN => pair("Meta", "MetaLeft"),
        VK_RWIN => pair("Meta", "MetaRight"),
        VK_CAPITAL => pair("CapsLock", "CapsLock"),
        VK_APPS => pair("ContextMenu", "ContextMenu"),
        _ => None,
    }
}

fn chord_matches(chord: &str, translated: &TranslatedKey) -> bool {
    if chord.is_empty() {
        return false;
    }
    if let Some(code) = chord.strip_prefix("code:") {
        return code == translated.code;
    }
    if chord == translated.key {
        return true;
    }
    if chord.len() == 1
        && translated.key.len() == 1
        && chord.as_bytes()[0].is_ascii_alphabetic()
        && chord.eq_ignore_ascii_case(&translated.key)
    {
        return true;
    }
    translated.unshifted.is_some_and(|base| chord == base)
}

/// Match `translated` against a `roc-signals` encoded keymap string
/// (`Core.encode_keymap`), honoring per-entry `outside_text` (`'o'` / `'a'`),
/// `prevent` (`'p'` / `'k'`), Windows `primary == Ctrl` resolution, and trailing
/// `a*` / `o*` catch-alls.
pub(super) fn match_document_keymap(
    mut map: &str,
    translated: &TranslatedKey,
    modifiers: u8,
    repeat: bool,
    in_text_edit: bool,
) -> Option<(bool, Vec<u8>)> {
    let modifiers = modifiers & 0x0F;
    while !map.is_empty() {
        if map == "a*" {
            return Some((
                false,
                encode_document_key(
                    &translated.key,
                    &translated.code,
                    modifiers,
                    modifiers,
                    &translated.key,
                    repeat,
                ),
            ));
        }
        if map == "o*" {
            if in_text_edit {
                return None;
            }
            return Some((
                false,
                encode_document_key(
                    &translated.key,
                    &translated.code,
                    modifiers,
                    modifiers,
                    &translated.key,
                    repeat,
                ),
            ));
        }
        let (header, rest) = map.split_at_checked(7)?;
        let [prevent, site, ctrl, alt, shift, meta, primary] = *header.as_bytes() else {
            return None;
        };
        if !matches!(prevent, b'p' | b'k') || !matches!(site, b'a' | b'o') {
            return None;
        }
        let declared = [
            (ctrl, b'C'),
            (alt, b'A'),
            (shift, b'S'),
            (meta, b'M'),
            (primary, b'P'),
        ]
        .into_iter()
        .enumerate()
        .try_fold(0u8, |bits, (bit, (mark, expected))| match mark {
            b'-' => Some(bits),
            actual if actual == expected => Some(bits | 1 << bit),
            _ => None,
        })?;
        // Windows shortcut modifier is Ctrl, so `primary` (bit 4) resolves to Ctrl (bit 0).
        let mask = (declared & 0x0F) | ((declared & 0x10) >> 4);
        let colon = rest.find(':')?;
        let length = rest[..colon].parse::<usize>().ok()?;
        let (chord, following) = rest[colon + 1..].split_at_checked(length)?;
        if !(site == b'o' && in_text_edit) && mask == modifiers && chord_matches(chord, translated)
        {
            return Some((
                prevent == b'p',
                encode_document_key(
                    &translated.key,
                    &translated.code,
                    modifiers,
                    declared,
                    chord,
                    repeat,
                ),
            ));
        }
        map = following;
    }
    None
}

/// Encode a `Core.Key` wire payload matching `Core.read_key` in `roc-signals`.
fn encode_document_key(
    key: &str,
    code: &str,
    modifiers: u8,
    heard: u8,
    heard_key: &str,
    repeat: bool,
) -> Vec<u8> {
    let mut payload = vec![(modifiers & 0x0F) | (u8::from(repeat) << 4)];
    put_str(&mut payload, key);
    put_str(&mut payload, code);
    payload.push(heard & 0x1F);
    put_str(&mut payload, heard_key);
    payload
}

#[cfg(test)]
pub(crate) fn queue_surface_mouse(hwnd: HWND, message: u32, wparam: WPARAM, _lparam: LPARAM) {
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
        let Some(key) = app.surface.current().and_then(|s| s.focus_key(hwnd)) else {
            return;
        };
        app.pointer(
            key,
            phase,
            None,
            native::mouse_buttons(wparam),
            native::modifiers(),
            true,
        );
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::wire::Reader;
    use windows_sys::Win32::UI::Input::KeyboardAndMouse::{VK_F5, VK_F12};

    fn decode_key_payload(bytes: &[u8]) -> (u8, String, String, u8, String) {
        let mut reader = Reader::new(bytes);
        let flags = reader.u8().unwrap();
        let key = reader.str().unwrap();
        let code = reader.str().unwrap();
        let heard = reader.u8().unwrap();
        let heard_key = reader.str().unwrap();
        assert!(reader.done(), "trailing bytes in key payload");
        (flags, key, code, heard, heard_key)
    }

    #[test]
    fn translates_full_win32_vk_set_to_dom_key_and_code() {
        // Letters A-Z (unshifted and shifted)
        let k = translate_vk(u16::from(b'K'), 0, false).unwrap();
        assert_eq!((k.key.as_str(), k.code.as_str()), ("k", "KeyK"));
        let k_shift = translate_vk(u16::from(b'K'), 0, true).unwrap();
        assert_eq!((k_shift.key.as_str(), k_shift.code.as_str()), ("K", "KeyK"));

        // Digits 0-9 (unshifted and shifted)
        let d5 = translate_vk(u16::from(b'5'), 0, false).unwrap();
        assert_eq!(
            (d5.key.as_str(), d5.code.as_str(), d5.unshifted),
            ("5", "Digit5", None)
        );
        let d5_shift = translate_vk(u16::from(b'5'), 0, true).unwrap();
        assert_eq!(
            (
                d5_shift.key.as_str(),
                d5_shift.code.as_str(),
                d5_shift.unshifted
            ),
            ("%", "Digit5", Some("5"))
        );

        // Function keys F1-F12
        let f1 = translate_vk(VK_F1, 0, false).unwrap();
        let f5 = translate_vk(VK_F5, 0, false).unwrap();
        let f12 = translate_vk(VK_F12, 0, false).unwrap();
        assert_eq!((f1.key.as_str(), f1.code.as_str()), ("F1", "F1"));
        assert_eq!((f5.key.as_str(), f5.code.as_str()), ("F5", "F5"));
        assert_eq!((f12.key.as_str(), f12.code.as_str()), ("F12", "F12"));

        // Control, editing, navigation, space
        assert_eq!(translate_vk(VK_RETURN, 0, false).unwrap().code, "Enter");
        assert_eq!(
            translate_vk(VK_RETURN, 1 << 24, false).unwrap().code,
            "NumpadEnter"
        );
        for (vk, expected_key, expected_code) in [
            (VK_ESCAPE, "Escape", "Escape"),
            (VK_TAB, "Tab", "Tab"),
            (VK_BACK, "Backspace", "Backspace"),
            (VK_DELETE, "Delete", "Delete"),
            (VK_SPACE, " ", "Space"),
            (VK_LEFT, "ArrowLeft", "ArrowLeft"),
            (VK_RIGHT, "ArrowRight", "ArrowRight"),
            (VK_UP, "ArrowUp", "ArrowUp"),
            (VK_DOWN, "ArrowDown", "ArrowDown"),
            (VK_HOME, "Home", "Home"),
            (VK_END, "End", "End"),
            (VK_PRIOR, "PageUp", "PageUp"),
            (VK_NEXT, "PageDown", "PageDown"),
        ] {
            let t = translate_vk(vk, 0, false).unwrap();
            assert_eq!(
                (t.key.as_str(), t.code.as_str()),
                (expected_key, expected_code)
            );
        }

        // Punctuation
        let slash = translate_vk(VK_OEM_2, 0, false).unwrap();
        assert_eq!((slash.key.as_str(), slash.code.as_str()), ("/", "Slash"));
        let qmark = translate_vk(VK_OEM_2, 0, true).unwrap();
        assert_eq!(
            (qmark.key.as_str(), qmark.code.as_str(), qmark.unshifted),
            ("?", "Slash", Some("/"))
        );
        let plus = translate_vk(VK_OEM_PLUS, 0, true).unwrap();
        assert_eq!(
            (plus.key.as_str(), plus.code.as_str(), plus.unshifted),
            ("+", "Equal", Some("="))
        );

        // IME process key is never translated.
        assert_eq!(translate_vk(VK_PROCESSKEY, 0, false), None);
    }

    #[test]
    fn matches_shortcuts_primary_modifiers_codes_and_encodes_core_key_payload() {
        // Primary Ctrl+K, Ctrl+Shift+Z, F5, and code:KeyS.
        let map = "pa----P1:kpa--S-P1:zka-----2:F5paC----9:code:KeyS";

        // Ctrl+K matches primary chord: flags=1 (ctrl), heard=16 (primary), heard_key="k".
        let k = translate_vk(u16::from(b'K'), 0, false).unwrap();
        let (prevent, payload) = match_document_keymap(map, &k, 1, false, false).unwrap();
        assert!(prevent);
        assert_eq!(
            decode_key_payload(&payload),
            (1, "k".into(), "KeyK".into(), 16, "k".into())
        );

        // Ctrl+Shift+Z matches lowercase declared "z" with shift + primary:
        // flags = ctrl(1) | shift(4) | repeat(16) = 21, heard = shift(4) | primary(16) = 20.
        let z = translate_vk(u16::from(b'Z'), 0, true).unwrap();
        let (prevent, payload) = match_document_keymap(map, &z, 1 | 4, true, false).unwrap();
        assert!(prevent);
        assert_eq!(
            decode_key_payload(&payload),
            (21, "Z".into(), "KeyZ".into(), 20, "z".into())
        );

        // Plain Z does not match Ctrl+Shift+Z.
        assert!(match_document_keymap(map, &z, 0, false, false).is_none());

        // F5 matches with prevent=false (keep).
        let f5 = translate_vk(VK_F5, 0, false).unwrap();
        let (prevent, payload) = match_document_keymap(map, &f5, 0, false, false).unwrap();
        assert!(!prevent);
        assert_eq!(
            decode_key_payload(&payload),
            (0, "F5".into(), "F5".into(), 0, "F5".into())
        );

        // Physical code:KeyS with Ctrl.
        let s = translate_vk(u16::from(b'S'), 0, false).unwrap();
        let (prevent, payload) = match_document_keymap(map, &s, 1, false, false).unwrap();
        assert!(prevent);
        assert_eq!(
            decode_key_payload(&payload),
            (1, "s".into(), "KeyS".into(), 1, "code:KeyS".into())
        );

        // Empty declared chord is skipped without aborting trailing `a*` (Core.roc invariant).
        let esc = translate_vk(VK_ESCAPE, 0, false).unwrap();
        let (prevent, payload) =
            match_document_keymap("pa-----0:a*", &esc, 0, false, false).unwrap();
        assert!(!prevent);
        assert_eq!(
            decode_key_payload(&payload),
            (0, "Escape".into(), "Escape".into(), 0, "Escape".into())
        );
    }

    #[test]
    fn outside_text_entries_respect_focused_text_edit_while_anywhere_shortcuts_still_fire() {
        // Ctrl+K anywhere (prevent), `/` outside_text (prevent), `o*` outside_text catch-all.
        let map = "pa----P1:kpo-----1:/o*";
        let slash = translate_vk(VK_OEM_2, 0, false).unwrap();
        let k = translate_vk(u16::from(b'K'), 0, false).unwrap();
        let a = translate_vk(u16::from(b'A'), 0, false).unwrap();

        // Outside text edit: `/` matches and prevents; plain `a` hits `o*` without preventing.
        assert_eq!(
            match_document_keymap(map, &slash, 0, false, false).map(|(p, _)| p),
            Some(true)
        );
        assert_eq!(
            match_document_keymap(map, &a, 0, false, false).map(|(p, _)| p),
            Some(false)
        );

        // Inside `prim-text-edit`: `/` and `o*` are skipped so typing and Ctrl+A/C/X/V stay native.
        assert!(match_document_keymap(map, &slash, 0, false, true).is_none());
        assert!(match_document_keymap(map, &a, 0, false, true).is_none());
        assert!(match_document_keymap(map, &a, 1, false, true).is_none());

        // Inside `prim-text-edit`: `anywhere` Ctrl+K (`pa----P1:k`) still fires and prevents.
        let (prevent, payload) = match_document_keymap(map, &k, 1, false, true).unwrap();
        assert!(prevent);
        assert_eq!(
            decode_key_payload(&payload),
            (1, "k".into(), "KeyK".into(), 16, "k".into())
        );

        // `a*` inside text edit delivers with prevent=false so native typing is preserved.
        let (prevent, _) = match_document_keymap("a*", &a, 0, false, true).unwrap();
        assert!(!prevent);
    }
}
