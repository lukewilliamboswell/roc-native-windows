//! Fast cached Windows system UI font loader for `parley` / `host_scene::Scene`.
//!
//! Reads Windows system UI font files from `%WINDIR%\Fonts` at most once per
//! process into shared `Arc<Vec<u8>>` buffers so registering them into a new
//! `Scene` is zero-copy and takes well under 15 ms.

use std::path::PathBuf;
use std::sync::{Arc, OnceLock};

use host_scene::Scene;

/// Primary Windows 11/10 UI fonts loaded eagerly into every `Scene`.
/// Total size is ~5 MiB and loads in a few milliseconds from OS page cache.
const CORE_UI_FONTS: &[&str] = &[
    // Windows 11 variable UI font (`Segoe UI Variable Small/Text/Display`).
    "SegUIVar.ttf",
    // Windows 10/11 classic UI family fallback + explicit weights.
    "segoeui.ttf",
    "segoeuib.ttf",
    "seguisb.ttf",
    "segoeuii.ttf",
    "segoeuiz.ttf",
    // Fluent 2 icons & monospace code font.
    "SegoeIcons.ttf",
    "consola.ttf",
    "consolab.ttf",
];

/// Large CJK and color-emoji fallback fonts loaded lazily on first use when
/// non-Latin / CJK / symbol / emoji glyphs appear in a scene.
const EXTENDED_FALLBACK_FONTS: &[&str] = &["seguiemj.ttf", "YuGothR.ttc", "msyh.ttc", "malgun.ttf"];

static CORE_CACHE: OnceLock<Vec<Arc<Vec<u8>>>> = OnceLock::new();
static EXTENDED_CACHE: OnceLock<Vec<Arc<Vec<u8>>>> = OnceLock::new();

fn fonts_dir() -> PathBuf {
    if let Some(windir) = std::env::var_os("WINDIR") {
        PathBuf::from(windir).join("Fonts")
    } else {
        PathBuf::from(r"C:\Windows\Fonts")
    }
}

fn load_font_list(names: &[&str]) -> Vec<Arc<Vec<u8>>> {
    let dir = fonts_dir();
    let mut loaded = Vec::with_capacity(names.len());
    for name in names {
        let path = dir.join(name);
        if let Ok(bytes) = std::fs::read(&path)
            && !bytes.is_empty()
        {
            loaded.push(Arc::new(bytes));
        }
    }
    loaded
}

/// Return the cached core Windows UI font blobs (loading them once per process).
pub(crate) fn core_ui_fonts() -> &'static [Arc<Vec<u8>>] {
    CORE_CACHE.get_or_init(|| load_font_list(CORE_UI_FONTS))
}

/// Return the cached extended CJK/Emoji Windows font blobs (loading them once per process).
pub(crate) fn extended_fallback_fonts() -> &'static [Arc<Vec<u8>>] {
    EXTENDED_CACHE.get_or_init(|| load_font_list(EXTENDED_FALLBACK_FONTS))
}

/// Register the cached core Windows UI fonts into `scene` (zero-copy `Arc` clone).
pub(crate) fn register_core_ui_fonts(scene: &mut Scene) {
    let _span = crate::work::span(crate::work::Span::FontLoad);
    for blob in core_ui_fonts() {
        scene.register_font_arc(Arc::clone(blob));
    }
}

/// Register the cached extended CJK/Emoji fallback fonts into `scene`.
pub(crate) fn register_extended_fallback_fonts(scene: &mut Scene) {
    let _span = crate::work::span(crate::work::Span::FontLoad);
    for blob in extended_fallback_fonts() {
        scene.register_font_arc(Arc::clone(blob));
    }
}

/// Returns `true` if `text` contains CJK, Hangul, Kana, or emoji/symbol scalars
/// that benefit from loading the extended Windows fallback font pack.
///
/// Excludes the Unicode Private Use Area (`U+E000..=U+F8FF`), which holds
/// `Segoe Fluent Icons` glyphs already registered in `CORE_UI_FONTS`
/// (`SegoeIcons.ttf`), so pure-Latin + Fluent icon UIs avoid loading ~45 MiB
/// of CJK/emoji font collections on cold startup.
pub(crate) fn needs_extended_fonts(text: &str) -> bool {
    text.chars().any(|ch| {
        let cp = ch as u32;
        cp >= 0x2600 && !(0xE000..=0xF8FF).contains(&cp)
    })
}

/// Return the preferred active Windows UI font family name for `SystemFacts`.
pub(crate) fn preferred_ui_font_family() -> &'static str {
    let dir = fonts_dir();
    if dir.join("SegUIVar.ttf").is_file() {
        "Segoe UI Variable Text"
    } else {
        "Segoe UI"
    }
}
