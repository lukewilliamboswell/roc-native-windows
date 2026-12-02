use crate::layout::scale;
use crate::rooted::read_asset;
use std::cell::RefCell;
use std::collections::HashMap;
use std::io::Read;
use std::path::{Path, PathBuf};
use windows_sys::Win32::Foundation::{HWND, RECT};
use windows_sys::Win32::Graphics::Gdi::HFONT;
use windows_sys::Win32::UI::Controls::{
    BCM_SETIMAGELIST, BUTTON_IMAGELIST, BUTTON_IMAGELIST_ALIGN_LEFT, HIMAGELIST, ILC_COLOR32,
    ILC_MASK, ImageList_Create, ImageList_Destroy, ImageList_GetImageCount, ImageList_ReplaceIcon,
    ImageList_SetImageCount,
};
use windows_sys::Win32::UI::WindowsAndMessaging::{
    CreateIconFromResourceEx, DestroyIcon, HICON, LookupIconIdFromDirectoryEx, SendMessageW,
};

/// Parsed wire representation of a `CommandIcon` attribute (`""`, `"glyph:E710"`,
/// `"asset:foo.ico"`, or legacy `"foo.ico"`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum CommandIconSpec<'a> {
    None,
    Asset(&'a str),
    Glyph(char),
}

/// Parse an uppercase/lowercase hexadecimal codepoint (e.g. `"E710"`) into a
/// printable non-NUL Unicode scalar value.
pub(crate) fn parse_glyph_hex(hex: &str) -> Option<char> {
    let hex = hex.trim();
    if hex.is_empty() || hex.len() > 8 {
        return None;
    }
    let code = u32::from_str_radix(hex, 16).ok()?;
    if code < 0x20 {
        return None;
    }
    char::from_u32(code)
}

/// Decode a `command-icon` wire attribute while keeping legacy `.ico` paths 100% compatible.
pub(crate) fn parse_command_icon(raw: &str) -> CommandIconSpec<'_> {
    if raw.is_empty() {
        return CommandIconSpec::None;
    }
    if let Some(hex) = raw.strip_prefix("glyph:") {
        return parse_glyph_hex(hex).map_or(CommandIconSpec::None, CommandIconSpec::Glyph);
    }
    if let Some(path) = raw.strip_prefix("asset:") {
        return if path.is_empty() {
            CommandIconSpec::None
        } else {
            CommandIconSpec::Asset(path)
        };
    }
    CommandIconSpec::Asset(raw)
}

pub(crate) struct Images(HIMAGELIST);

/// A decoded icon for one asset at one edge length, owned by the cache.
struct Icon(HICON);

impl Drop for Icon {
    fn drop(&mut self) {
        // SAFETY: The cache owns the icon; image lists hold their own copies.
        unsafe { DestroyIcon(self.0) };
    }
}

/// Distinct (assets root, asset, edge) pairs this many before the cache
/// starts over, so a long session cannot grow it without bound.
const MAX_ICONS: usize = 256;

thread_local! {
    /// Icons decoded on this UI thread, shared by every button and toolbar.
    /// A failed load is remembered too, so a missing asset is read once.
    static ICONS: RefCell<HashMap<(PathBuf, String, i32), Option<Icon>>> =
        RefCell::new(HashMap::new());
}

/// Read and decode an `.ico` asset once per (asset, edge) on this thread.
fn cached_icon<T>(
    root: &Path,
    name: &str,
    edge: i32,
    use_icon: impl FnOnce(HICON) -> T,
) -> Option<T> {
    ICONS.with(|icons| {
        let mut icons = icons.borrow_mut();
        let key = (root.to_owned(), name.to_owned(), edge);
        if !icons.contains_key(&key) {
            if icons.len() >= MAX_ICONS {
                icons.clear();
            }
            crate::work::count(crate::work::Op::IconDecode);
            icons.insert(key.clone(), load_icon(root, name, edge).map(Icon));
        }
        icons[&key].as_ref().map(|icon| use_icon(icon.0))
    })
}

fn load_icon(root: &Path, name: &str, edge: i32) -> Option<HICON> {
    const MAX_ENCODED: u64 = 16 * 1024 * 1024;
    let mut bytes = Vec::new();
    read_asset(root, name)
        .ok()?
        .take(MAX_ENCODED + 1)
        .read_to_end(&mut bytes)
        .ok()?;
    if bytes.len() as u64 > MAX_ENCODED {
        return None;
    }
    native_icon(&bytes, edge)
}

impl Images {
    pub(crate) fn new(dpi: u32, capacity: i32) -> Option<Self> {
        let edge = scale(dpi, 16).max(1);
        // SAFETY: Create a private list owning copies of the loaded images.
        let list = unsafe { ImageList_Create(edge, edge, ILC_COLOR32 | ILC_MASK, capacity, 1) };
        (list != 0).then_some(Self(list))
    }

    pub(crate) fn handle(&self) -> HIMAGELIST {
        self.0
    }

    pub(crate) fn add(&self, root: &Path, name: &str, dpi: u32) -> Option<i32> {
        let name = crate::asset_catalog::resolve(name).ok()?;
        let ext = Path::new(name).extension()?.to_str()?;
        if !ext.eq_ignore_ascii_case("ico") {
            return None;
        }
        // SAFETY: ImageList_ReplaceIcon copies the cached icon.
        let index = cached_icon(root, name, scale(dpi, 16).max(1), |icon| unsafe {
            ImageList_ReplaceIcon(self.0, -1, icon)
        })?;
        (index >= 0).then_some(index)
    }

    /// Reserve one transparent placeholder slot in the image list so ComCtl32
    /// controls (`ToolbarWindow32`, `SysTabControl32`) allocate icon width for
    /// custom-painted vector glyphs without creating extra GDI bitmaps.
    pub(crate) fn add_blank(&self) -> Option<i32> {
        // SAFETY: `self.0` is an owned live HIMAGELIST on this thread.
        unsafe {
            let count = ImageList_GetImageCount(self.0);
            if count < 0 {
                return None;
            }
            let next = u32::try_from(count + 1).ok()?;
            (ImageList_SetImageCount(self.0, next) != 0).then_some(count)
        }
    }
}

fn native_icon(bytes: &[u8], edge: i32) -> Option<HICON> {
    if !bytes.starts_with(&[0, 0, 1, 0]) {
        return None;
    }
    let count = u16::from_le_bytes(bytes.get(4..6)?.try_into().ok()?);
    if !(1..=256).contains(&count) {
        return None;
    }
    let directory = bytes.get(6..6 + usize::from(count) * 16)?;
    let mut group = vec![0u16, 1, count];
    let mut images = Vec::with_capacity(count.into());
    for (index, entry) in directory.as_chunks::<16>().0.iter().enumerate() {
        let length = u32::from_le_bytes(entry[8..12].try_into().ok()?) as usize;
        let offset = u32::from_le_bytes(entry[12..16].try_into().ok()?) as usize;
        if length == 0 || offset < 6 + directory.len() {
            return None;
        }
        images.push(bytes.get(offset..offset.checked_add(length)?)?);
        group.extend(
            entry[..12]
                .as_chunks::<2>()
                .0
                .iter()
                .copied()
                .map(u16::from_le_bytes),
        );
        group.push(index as u16 + 1);
    }
    // SAFETY: The group header and bounded GRPICONDIRENTRY fields are aligned and complete.
    let index = unsafe { LookupIconIdFromDirectoryEx(group.as_ptr().cast(), 1, edge, edge, 0) };
    let image = images.get(usize::try_from(index).ok()?.checked_sub(1)?)?;
    let mut aligned = vec![0u32; image.len().div_ceil(4)];
    // SAFETY: The output holds at least image.len() initialized writable bytes.
    let icon = unsafe {
        std::ptr::copy_nonoverlapping(image.as_ptr(), aligned.as_mut_ptr().cast(), image.len());
        CreateIconFromResourceEx(
            aligned.as_ptr().cast(),
            image.len() as u32,
            1,
            0x00030000,
            edge,
            edge,
            0,
        )
    };
    (!icon.is_null()).then_some(icon)
}

impl Drop for Images {
    fn drop(&mut self) {
        // SAFETY: The list has been detached or its control has been destroyed.
        unsafe { ImageList_Destroy(self.0) };
    }
}

#[derive(Default)]
pub(crate) struct ButtonIcon {
    requested: Option<(String, u32, usize)>,
    list: Option<Images>,
    glyph: Option<char>,
}

impl ButtonIcon {
    pub(crate) fn sync(
        &mut self,
        hwnd: HWND,
        root: &Path,
        name: &str,
        dpi: u32,
        icon_font: Option<HFONT>,
    ) {
        let font_key = icon_font.map_or(0, |font| font as usize);
        if self
            .requested
            .as_ref()
            .is_some_and(|(current, scale, font)| {
                current == name && *scale == dpi && *font == font_key
            })
        {
            return;
        }
        self.requested = Some((name.into(), dpi, font_key));
        let (next_list, next_glyph) = match parse_command_icon(name) {
            CommandIconSpec::None => (None, None),
            CommandIconSpec::Glyph(ch) => (None, icon_font.map(|_| ch)),
            CommandIconSpec::Asset(path) => (
                Images::new(dpi, 1).filter(|list| list.add(root, path, dpi).is_some()),
                None,
            ),
        };
        let glyph_prop = next_glyph.zip(icon_font);
        crate::theme::set_button_glyph(hwnd, glyph_prop);
        let glyph_changed = self.glyph != next_glyph;
        self.glyph = next_glyph;

        if self.list.is_none() && next_list.is_none() {
            if glyph_changed {
                crate::native::invalidate(hwnd, false);
            }
            return;
        }
        let padding = scale(dpi, 4);
        let mut info = BUTTON_IMAGELIST {
            himl: next_list.as_ref().map_or(0, Images::handle),
            margin: RECT {
                left: padding,
                right: padding,
                top: 0,
                bottom: 0,
            },
            uAlign: BUTTON_IMAGELIST_ALIGN_LEFT,
        };
        let apply = |info: &BUTTON_IMAGELIST| {
            // SAFETY: The live button copies this structure synchronously.
            unsafe {
                SendMessageW(hwnd, BCM_SETIMAGELIST, 0, std::ptr::from_ref(info) as isize) != 0
            }
        };
        // Clear with a null list when accepted. Older Wine treats the Vista
        // BCCL_NOGLYPH sentinel as an image-list pointer during paint.
        let applied = apply(&info)
            || (next_list.is_none() && {
                info.himl = -1;
                apply(&info)
            });
        if applied {
            self.list = next_list;
            // SAFETY: The live button now refers to the new list or no list.
            crate::native::invalidate(hwnd, true);
        }
    }

    pub(crate) fn width(&self, dpi: u32) -> i32 {
        if self.list.is_some() || self.glyph.is_some() {
            scale(dpi, 24)
        } else {
            0
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_command_icon_wire_assets_glyphs_and_rejects_invalid() {
        assert_eq!(parse_command_icon(""), CommandIconSpec::None);
        assert_eq!(
            parse_command_icon("save.ico"),
            CommandIconSpec::Asset("save.ico")
        );
        assert_eq!(
            parse_command_icon("asset:icons/save.ico"),
            CommandIconSpec::Asset("icons/save.ico")
        );
        assert_eq!(parse_command_icon("asset:"), CommandIconSpec::None);
        assert_eq!(
            parse_command_icon("glyph:E710"),
            CommandIconSpec::Glyph('\u{E710}')
        );
        assert_eq!(
            parse_command_icon("glyph:e74e"),
            CommandIconSpec::Glyph('\u{E74E}')
        );
        assert_eq!(parse_command_icon("glyph:"), CommandIconSpec::None);
        assert_eq!(parse_command_icon("glyph:ZZZZ"), CommandIconSpec::None);
        assert_eq!(parse_command_icon("glyph:0"), CommandIconSpec::None);
        assert_eq!(parse_command_icon("glyph:1F"), CommandIconSpec::None);
        assert_eq!(parse_command_icon("glyph:D800"), CommandIconSpec::None);
    }

    #[test]
    fn creates_a_native_icon_from_the_packaged_frames() {
        let sample = include_bytes!("../../../examples/starter/assets/reading-list.ico");
        for edge in [16, 24, 32] {
            let icon = native_icon(sample, edge).unwrap();
            // SAFETY: The test owns the native icon.
            assert_ne!(unsafe { DestroyIcon(icon) }, 0);
        }
        assert!(native_icon(&sample[..14], 16).is_none());
    }

    // effects-10: every button and toolbar re-read and re-decoded its icon
    // file. Before: 50 buttons sharing one icon cost 50 file reads and
    // decodes. Now one per (asset, DPI).
    #[test]
    fn buttons_sharing_an_icon_decode_it_once_per_dpi() {
        let root = &Path::new(env!("CARGO_MANIFEST_DIR"))
            .parent()
            .unwrap()
            .join("examples")
            .join("starter")
            .join("assets");
        let lists: Vec<_> = (0..50).map(|_| Images::new(96, 1).unwrap()).collect();
        let ((), work) = crate::work::measure(|| {
            for list in &lists {
                assert_eq!(list.add(root, "reading-list.ico", 96), Some(0));
            }
        });
        assert_eq!(work.get(crate::work::Op::IconDecode), 1);
        let scaled = Images::new(144, 1).unwrap();
        let ((), work) =
            crate::work::measure(|| assert_eq!(scaled.add(root, "reading-list.ico", 144), Some(0)));
        assert_eq!(work.get(crate::work::Op::IconDecode), 1);
        let ((), work) = crate::work::measure(|| {
            assert_eq!(lists[0].add(root, "absent.ico", 96), None);
            assert_eq!(lists[0].add(root, "absent.ico", 96), None);
        });
        assert_eq!(work.get(crate::work::Op::IconDecode), 1);
    }
}
