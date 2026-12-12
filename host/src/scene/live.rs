use super::*;
use crate::shader::Live;
use std::sync::Arc;
use windows_core::Interface;
use windows_sys::Win32::UI::WindowsAndMessaging::{
    GA_ROOT, GetAncestor, IsIconic, IsWindowVisible,
};

// The client rectangle excludes non-client chrome. A window region can
// further restrict it. Both must contain the clipped shader in screen space.
fn covers_shader(hwnd: HWND, shader: RECT) -> bool {
    use windows_sys::Win32::Foundation::{ERROR_SUCCESS, GetLastError, SetLastError};
    use windows_sys::Win32::Graphics::Gdi::{
        ClientToScreen, GetWindowRgnBox, RGN_ERROR, SIMPLEREGION,
    };
    use windows_sys::Win32::UI::WindowsAndMessaging::GetWindowRect;

    let covers = |area: RECT, x: i32, y: i32| {
        x + area.left <= shader.left
            && y + area.top <= shader.top
            && x + area.right >= shader.right
            && y + area.bottom >= shader.bottom
    };
    // SAFETY: Each query validates the HWND and writes to a local output.
    unsafe {
        let mut client = RECT::default();
        let mut top = POINT::default();
        if GetClientRect(hwnd, &mut client) == 0
            || ClientToScreen(hwnd, &mut top) == 0
            || !covers(client, top.x, top.y)
        {
            return false;
        }

        // GetWindowRgnBox needs no GDI allocation. The normal case with no
        // explicit region returns RGN_ERROR too. Reject reported failures.
        let mut region = RECT::default();
        SetLastError(ERROR_SUCCESS);
        match GetWindowRgnBox(hwnd, &mut region) {
            RGN_ERROR => GetLastError() == ERROR_SUCCESS,
            SIMPLEREGION => {
                // The region's origin includes the non-client border.
                let mut window = RECT::default();
                GetWindowRect(hwnd, &mut window) != 0 && covers(region, window.left, window.top)
            }
            // Empty windows and complex shapes such as LICEcap's hollow
            // frame cannot establish full coverage from their bounds.
            _ => false,
        }
    }
}

// Only opaque, rectangular windows above this surface can rule out
// visibility. Ignore irregular and translucent windows rather than stop a
// shader the user might still see.
fn occluded(hwnd: HWND, bounds: [i32; 6]) -> bool {
    use windows_sys::Win32::Graphics::Dwm::{DWMWA_CLOAKED, DwmGetWindowAttribute};
    use windows_sys::Win32::Graphics::Gdi::ClientToScreen;
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        GW_HWNDPREV, GWL_EXSTYLE, GetWindow, GetWindowLongW, WS_EX_LAYERED, WS_EX_TRANSPARENT,
    };
    // SAFETY: Only query window geometry and styles. A window destroyed
    // during enumeration no longer contributes to the occlusion check.
    unsafe {
        let mut origin = POINT::default();
        if ClientToScreen(hwnd, &mut origin) == 0 {
            return false;
        }
        let [_, _, l, t, r, b] = bounds;
        let shader = RECT {
            left: origin.x + l,
            top: origin.y + t,
            right: origin.x + r,
            bottom: origin.y + b,
        };
        let mut above = GetAncestor(hwnd, GA_ROOT);
        for _ in 0..64 {
            above = GetWindow(above, GW_HWNDPREV);
            if above.is_null() {
                break;
            }
            if IsWindowVisible(above) == 0
                || IsIconic(above) != 0
                || GetWindowLongW(above, GWL_EXSTYLE) as u32 & (WS_EX_LAYERED | WS_EX_TRANSPARENT)
                    != 0
            {
                continue;
            }
            if covers_shader(above, shader) {
                let mut cloaked = 0u32;
                if DwmGetWindowAttribute(above, DWMWA_CLOAKED as u32, (&raw mut cloaked).cast(), 4)
                    >= 0
                    && cloaked == 0
                {
                    return true;
                }
            }
        }
    }
    false
}

impl SceneHost {
    pub(super) fn watch_visibility(&mut self, active: bool) {
        if self.hwnd.is_null() || self.visibility_timer == active {
            return;
        }
        // SAFETY: This scene owns the timer on its own HWND.
        unsafe {
            if active {
                self.visibility_timer = SetTimer(self.hwnd, VISIBILITY_TIMER, 500, None) != 0;
            } else {
                KillTimer(self.hwnd, VISIBILITY_TIMER);
                self.visibility_timer = false;
            }
        }
    }

    pub(crate) fn clear_shader_bindings(&mut self) {
        self.shader_views.clear();
    }

    pub(crate) fn register_shader(&mut self, id: NodeId, live: &Arc<Live>) {
        self.shader_views.insert(id, Arc::downgrade(live));
    }

    pub(crate) fn register_video(
        &mut self,
        id: NodeId,
        view: &std::rc::Rc<std::cell::RefCell<crate::video::View>>,
    ) {
        self.video_views.insert(id, std::rc::Rc::downgrade(view));
    }

    pub(crate) fn poll_video_frames(&mut self) {
        let mut changed = false;
        for (id, pixels) in self
            .video_views
            .iter()
            .filter_map(|(&id, weak)| {
                Some((
                    id,
                    weak.upgrade()?
                        .try_borrow_mut()
                        .ok()?
                        .placeholder_pixels()?,
                ))
            })
            .collect::<Vec<_>>()
        {
            changed |= self.set_node_image_premul_rgba(id, 160, 90, pixels);
        }
        if changed {
            let _ = self.present_with_inset_if_dirty();
        }
    }

    fn layer_bounds(&self, id: NodeId) -> Option<[i32; 6]> {
        let rect = self.node_client_rect(id)?;
        let (w, h) = self.client_size_px();
        let mut left = rect.left.max(0);
        let mut top = rect.top.max(0);
        let mut right = rect.right.min(w as i32);
        let mut bottom = rect
            .bottom
            .min(h.saturating_sub(self.compositor.bottom_inset_px()) as i32);
        let mut parent = self.scene.node(id)?.parent;
        while let Some(key) = parent {
            let node = self.scene.node(key)?;
            if node.paint_props.opacity <= 0.0 {
                return None;
            }
            if node.paint_props.clip || node.kind == NodeKind::Scroll {
                let clip = self.node_client_rect(key)?;
                left = left.max(clip.left);
                top = top.max(clip.top);
                right = right.min(clip.right);
                bottom = bottom.min(clip.bottom);
            }
            parent = node.parent;
        }
        (left < right && top < bottom).then_some([rect.left, rect.top, left, top, right, bottom])
    }

    pub(crate) fn sync_live_shaders(&mut self) {
        if self.shader_views.is_empty() && self.video_views.is_empty() {
            self.watch_visibility(false);
            let _ = self.compositor.sync_children(&[]);
            return;
        }
        let mut layers = Vec::new();
        let mut playing = false;
        // SAFETY: Both queries concern this scene's live HWND and its owner.
        let visible = unsafe {
            IsWindowVisible(self.hwnd) != 0 && IsIconic(GetAncestor(self.hwnd, GA_ROOT)) == 0
        };
        for (&id, weak) in &self.shader_views {
            let Some(live) = weak.upgrade() else { continue };
            let bounds = self.layer_bounds(id);
            let running = live.playing.load(std::sync::atomic::Ordering::Acquire);
            playing |= running;
            live.show(
                running
                    && visible
                    && self.compositor.is_direct_composition()
                    && bounds.is_some_and(|rect| !occluded(self.hwnd, rect)),
            );
            if let Some(bounds) = bounds
                && let Some(chain) = live.chain.lock().unwrap().clone()
                && let Ok(content) = chain.cast()
            {
                layers.push((id, content, bounds));
            }
        }
        self.video_views.retain(|_, weak| weak.strong_count() > 0);
        for (&id, weak) in &self.video_views {
            let Some(view) = weak.upgrade() else { continue };
            let Some(bounds) = self.layer_bounds(id) else {
                continue;
            };
            let Some(rect) = self.node_client_rect(id) else {
                continue;
            };
            let size = (
                (rect.right - rect.left) as u32,
                (rect.bottom - rect.top) as u32,
            );
            if let Ok(mut player) = view.try_borrow_mut()
                && let Some(layer) = player.layer(size)
            {
                let mut placed = bounds;
                placed[0] += layer.offset.0;
                placed[1] += layer.offset.1;
                layers.push((id, layer.surface, placed));
            }
        }
        self.watch_visibility(playing && visible);
        self.shader_views.retain(|_, weak| weak.strong_count() > 0);
        if let Err(error) = self.compositor.sync_children(&layers) {
            eprintln!("composing live views: {error}");
        }
    }

    pub(super) fn shader_pointer(&self, message: u32, wparam: WPARAM, lparam: LPARAM) {
        if !matches!(
            message,
            WM_MOUSEMOVE
                | WM_LBUTTONDOWN
                | WM_LBUTTONUP
                | WM_LBUTTONDBLCLK
                | WM_MOUSELEAVE
                | WM_CAPTURECHANGED
                | WM_CANCELMODE
        ) {
            return;
        }
        let x = lparam as i16 as i32;
        let y = (lparam >> 16) as i16 as i32;
        for (&id, weak) in &self.shader_views {
            let Some(live) = weak.upgrade() else { continue };
            if matches!(message, WM_MOUSELEAVE | WM_CAPTURECHANGED | WM_CANCELMODE) {
                live.release();
                continue;
            }
            if let Some([ox, oy, l, t, r, b]) = self.layer_bounds(id)
                && (l..r).contains(&x)
                && (t..b).contains(&y)
                && let Some(rect) = self.node_client_rect(id)
            {
                live.point(
                    (x - ox) as f32 / (rect.right - ox) as f32,
                    (y - oy) as f32 / (rect.bottom - oy) as f32,
                    wparam & 1 != 0,
                );
            } else {
                live.release();
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use windows_sys::Win32::Graphics::Gdi::{
        COMPLEXREGION, ClientToScreen, CombineRgn, CreateRectRgn, HRGN, RGN_DIFF, SetWindowRgn,
    };
    use windows_sys::Win32::UI::WindowsAndMessaging::{GetWindowRect, MoveWindow};

    fn set_region(hwnd: HWND, region: HRGN) {
        assert!(!region.is_null());
        // SAFETY: Windows takes ownership on success. Otherwise release our region.
        if unsafe { SetWindowRgn(hwnd, region, 0) } == 0 {
            crate::native::delete_object(region);
            panic!("SetWindowRgn failed");
        }
    }

    #[test]
    fn shader_visibility_under_capture_frame() {
        crate::window::register_test_class();
        let window = crate::window::create_window("capture frame").unwrap();
        let hwnd = window.0;
        let mut client = POINT::default();
        let mut outer = RECT::default();
        // SAFETY: This thread owns the hidden window. Query both origins so the
        // test includes the non-client border without depending on its size.
        unsafe {
            assert_ne!(MoveWindow(hwnd, 110, 120, 560, 420, 0), 0);
            assert_ne!(ClientToScreen(hwnd, &mut client), 0);
            assert_ne!(GetWindowRect(hwnd, &mut outer), 0);
        }
        let shader = RECT {
            left: client.x + 20,
            top: client.y + 20,
            right: client.x + 220,
            bottom: client.y + 120,
        };
        assert!(covers_shader(hwnd, shader));
        assert!(!covers_shader(
            hwnd,
            RECT {
                left: client.x - 1,
                ..shader
            }
        ));

        let l = shader.left - outer.left;
        let t = shader.top - outer.top;
        let r = shader.right - outer.left;
        let b = shader.bottom - outer.top;
        // SAFETY: Real GDI regions on the hidden test window. The recorder
        // leaves a hole large enough for the entire shader to show through.
        unsafe {
            let frame = CreateRectRgn(0, 0, outer.right - outer.left, outer.bottom - outer.top);
            let hole = CreateRectRgn(l, t, r, b);
            assert_eq!(CombineRgn(frame, frame, hole, RGN_DIFF), COMPLEXREGION);
            assert!(crate::native::delete_object(hole));
            set_region(hwnd, frame);
            assert!(!covers_shader(hwnd, shader));

            set_region(hwnd, CreateRectRgn(l, t, r, b));
            assert!(covers_shader(hwnd, shader));
            set_region(hwnd, CreateRectRgn(l, t, r - 1, b));
            assert!(!covers_shader(hwnd, shader));
            set_region(hwnd, CreateRectRgn(0, 0, 0, 0));
            assert!(!covers_shader(hwnd, shader));
        }
    }
}
