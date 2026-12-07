//! Cards with their own shader backdrop (`Ui.PanelSurface.ShaderSurface`).
//!
//! Each card bakes its shader for its own size on the shader worker, as a
//! window backdrop does for the window. The card's fill is a key color of
//! its own, near its elevated tone, so the controls on it are keyed on that
//! color and show the card's backdrop through, and texts and images on it
//! paint the backdrop under them.

use crate::Result;
use crate::backdrop::{Backdrop, Material};
use crate::shader::{self, BackdropBake, Inputs};
use crate::style::native::{Paint, PanelSurface};
use crate::theme;
use crate::wire::{Key, Node};
use std::collections::BTreeMap;
use std::path::Path;
use std::sync::Arc;
use windows_sys::Win32::Foundation::{COLORREF, HWND, RECT};
use windows_sys::Win32::UI::WindowsAndMessaging::GetClientRect;

struct Card {
    hwnd: HWND,
    /// The fill the card's controls sit on, which keys its backdrop.
    key: COLORREF,
    /// The card's elevated tone the key was made from.
    tone: COLORREF,
    backdrop: Backdrop,
    bake: Option<Box<dyn BackdropBake>>,
}

impl Drop for Card {
    fn drop(&mut self) {
        theme::ground::apply_card(self.hwnd, None);
    }
}

#[derive(Default)]
pub(super) struct CardBackdrops {
    cards: BTreeMap<Key, Card>,
}

impl CardBackdrops {
    /// The panel paint for `key`: a card with its own backdrop fills with
    /// its key; any other panel is as the palette paints it.
    pub(super) fn style(
        &mut self,
        key: Key,
        hwnd: HWND,
        node: &Node,
        surface: PanelSurface,
        mut paint: Paint,
        high_contrast: bool,
    ) -> Result<Paint> {
        if surface != PanelSurface::Shader || high_contrast {
            self.cards.remove(&key);
            return Ok(paint);
        }
        let backdrop = Backdrop::parse(node.attr("backdrop").unwrap_or(""))?;
        if backdrop.material != Material::Shader {
            return Err("a shader surface needs a shader backdrop".into());
        }
        let tone = paint.background;
        let fresh = self
            .cards
            .get(&key)
            .is_none_or(|card| card.tone != tone || card.hwnd != hwnd);
        if fresh {
            self.cards.remove(&key);
            let taken: Vec<COLORREF> = self.cards.values().map(|card| card.key).collect();
            let key_color = (2..)
                .map(|step| card_key(tone, step))
                .find(|candidate| !taken.contains(candidate))
                .unwrap();
            theme::ground::apply_card(hwnd, Some(key_color));
            self.cards.insert(
                key,
                Card {
                    hwnd,
                    key: key_color,
                    tone,
                    backdrop: Backdrop::default(),
                    bake: None,
                },
            );
        }
        let card = self.cards.get_mut(&key).unwrap();
        card.backdrop = backdrop;
        paint.background = card.key;
        Ok(paint)
    }

    /// The fill the controls on `key`'s card sit on, if it has a backdrop.
    pub(super) fn fill(&self, key: Key) -> Option<COLORREF> {
        self.cards.get(&key).map(|card| card.key)
    }

    /// Whether `fill` is the key color of any active `ShaderSurface` card.
    pub(super) fn contains_fill(&self, fill: COLORREF) -> bool {
        self.cards.values().any(|card| card.key == fill)
    }

    /// Drop the cards that are gone, and give the others their inputs and
    /// size; each bakes again only when they changed.
    pub(super) fn sync(
        &mut self,
        alive: impl Fn(Key) -> bool,
        assets: &Path,
        dark: bool,
        dpi: u32,
    ) -> Result<()> {
        self.cards.retain(|&key, _| alive(key));
        for card in self.cards.values_mut() {
            if card.bake.is_none() {
                card.bake = Some(shader::backdrop()?);
            }
            let bake = card.bake.as_mut().unwrap();
            bake.set_inputs(Inputs::backdrop(
                assets,
                &card.backdrop.shader,
                &card.backdrop.parameters,
                dark,
                dpi as f32 / 96.0,
            ));
            let mut client = RECT::default();
            // SAFETY: The card's panel is live on this thread.
            unsafe { GetClientRect(card.hwnd, &mut client) };
            bake.set_size(client.right, client.bottom);
        }
        Ok(())
    }

    /// Size the bakes of cards that layout placed.
    pub(super) fn placed(&mut self, keys: &[Key]) {
        for key in keys {
            if let Some(card) = self.cards.get_mut(key)
                && let Some(bake) = &mut card.bake
            {
                let mut client = RECT::default();
                // SAFETY: The card's panel is live on this thread.
                unsafe { GetClientRect(card.hwnd, &mut client) };
                bake.set_size(client.right, client.bottom);
            }
        }
    }

    /// Show the bakes that finished.
    pub(super) fn poll(&mut self) {
        for card in self.cards.values_mut() {
            if let Some(bake) = &mut card.bake
                && let Some(baked) = bake.poll()
            {
                let baked: Option<Arc<_>> = baked;
                theme::ground::set_image(card.hwnd, baked.as_deref());
            }
        }
    }

    pub(super) fn is_empty(&self) -> bool {
        self.cards.is_empty()
    }
}

/// A card's key: its tone a few steps less blue, so it differs from the
/// window's key (one step) and from every other card's.
fn card_key(tone: COLORREF, step: u32) -> COLORREF {
    if tone & 0x00ff_0000 >= 0x0020_0000 {
        tone - (step << 16)
    } else {
        tone + (step << 16)
    }
}

#[cfg(test)]
mod tests {
    use super::card_key;

    #[test]
    fn card_keys_step_away_from_the_tone_and_the_window_key() {
        assert_eq!(card_key(0x00ff_ffff, 2), 0x00fd_ffff);
        assert_eq!(card_key(0x00ff_ffff, 3), 0x00fc_ffff);
        assert_eq!(card_key(0x0000_2020, 2), 0x0002_2020);
    }
}
