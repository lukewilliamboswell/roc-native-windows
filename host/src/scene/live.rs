use super::*;
use crate::shader::Live;
use std::sync::Arc;
use windows_core::Interface;
use windows_sys::Win32::UI::WindowsAndMessaging::{
    GA_ROOT, GetAncestor, IsIconic, IsWindowVisible,
};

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
            let mut area = RECT::default();
            let mut top = POINT::default();
            if GetClientRect(above, &mut area) == 0 || ClientToScreen(above, &mut top) == 0 {
                continue;
            }
            if top.x <= origin.x + l
                && top.y <= origin.y + t
                && top.x + area.right >= origin.x + r
                && top.y + area.bottom >= origin.y + b
            {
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
                && let Some(content) = player.layer(size)
            {
                layers.push((id, content, bounds));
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
