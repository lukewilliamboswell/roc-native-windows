use crate::Result;
use crate::rooted::{Identity, identity, read_asset};
use crate::win32::wide;
use crate::wire::Node;
use std::cell::RefCell;
use std::collections::{BTreeMap, BTreeSet};
use std::fs::File;
use std::io::Read;
use std::path::Path;
use std::ptr::{null, null_mut};
use std::rc::{Rc, Weak};
use windows_sys::Win32::Foundation::{HANDLE, HWND, S_FALSE};
use windows_sys::Win32::Globalization::{
    CSTR_EQUAL, CompareStringOrdinal, SIC_COMPLEX, ScriptIsComplex,
};
use windows_sys::Win32::Graphics::Gdi::*;

const MAX_FONT_BYTES: u64 = 16 * 1024 * 1024;

#[derive(Clone, Debug, Eq, Ord, PartialEq, PartialOrd)]
pub(crate) struct Typeface {
    asset: String,
    family: String,
    face: String,
}

impl Typeface {
    pub(crate) fn new(asset: String, family: String, face: String) -> Self {
        Self {
            asset,
            family,
            face,
        }
    }

    pub(crate) fn read(node: &Node) -> Option<Self> {
        Some(Self {
            asset: node.attr("font-asset")?.into(),
            family: node.attr("font-family").unwrap_or("").into(),
            face: node.attr("font-face").unwrap_or("").into(),
        })
    }

    fn selection(&self) -> Result<Selection> {
        let name = wide(&self.family);
        if self.family.trim().is_empty()
            || self.family.contains('\0')
            || name.len() > LF_FACESIZE as usize
        {
            return Err("font family must be 1 to 31 UTF-16 units".into());
        }
        let (bold, italic) = match self.face.as_str() {
            "regular" => (false, false),
            "bold" => (true, false),
            "italic" => (false, true),
            "bold-italic" => (true, true),
            _ => return Err("unknown packaged face".into()),
        };
        Ok(Selection { name, bold, italic })
    }
}

struct Selection {
    name: Vec<u16>,
    bold: bool,
    italic: bool,
}

/// The lightest declared weight a bold face may use: semibold.
const BOLD_WEIGHT: u16 = 600;

impl Selection {
    fn metrics(&self, mut base: LOGFONTW, weight: i32) -> LOGFONTW {
        base.lfWeight = weight;
        base.lfItalic = u8::from(self.italic);
        base.lfCharSet = DEFAULT_CHARSET;
        base.lfPitchAndFamily = DEFAULT_PITCH;
        base.lfOutPrecision = OUT_OUTLINE_PRECIS;
        base.lfFaceName = [0; LF_FACESIZE as usize];
        base.lfFaceName[..self.name.len()].copy_from_slice(&self.name);
        base
    }

    /// Accept the weight the file declares. A regular face is any static
    /// file without the bold style bit, such as a Medium or SemiBold family;
    /// a bold face sets the bit or declares at least semibold.
    fn check(&self, bytes: &[u8]) -> Result<i32> {
        let os2 = table(bytes, b"OS/2").ok_or("font has no OS/2 metrics")?;
        let weight = u16_at(os2, 4).ok_or("font has invalid OS/2 weight")?;
        let flags = u16_at(os2, 62).ok_or("font has invalid OS/2 style")?;
        let bold = flags & 0x0020 != 0;
        if !(1..=1000).contains(&weight)
            || (flags & 0x0001 != 0) != self.italic
            || (self.bold && !bold && weight < BOLD_WEIGHT)
            || (!self.bold && bold)
        {
            return Err("file does not contain the requested weight and slant".into());
        }
        Ok(i32::from(weight))
    }

    fn matches(&self, dc: HDC, bytes: &[u8], weight: i32) -> bool {
        let mut metrics = TEXTMETRICW::default();
        let mut family = [0_u16; LF_FACESIZE as usize];
        // SAFETY: The selected HFONT is live and both buffers are valid.
        unsafe {
            GetTextMetricsW(dc, &mut metrics) != 0
                && metrics.tmWeight == weight
                && (metrics.tmItalic != 0) == self.italic
                && GetTextFaceW(dc, family.len() as i32, family.as_mut_ptr()) > 0
                && CompareStringOrdinal(family.as_ptr(), -1, self.name.as_ptr(), -1, 1)
                    == CSTR_EQUAL
                && selected_data_matches(dc, bytes)
        }
    }
}

/// A checked logical font: the request and the role metrics it was made
/// from. Equal keys share one HFONT, so a font is opened, created and
/// verified once however many texts use it.
type FontKey = (Typeface, Vec<u8>);

#[derive(Default)]
pub(crate) struct Registrations {
    files: BTreeMap<Identity, Rc<Registration>>,
    claimed: BTreeMap<(String, String), Identity>,
    diagnostics: BTreeSet<Typeface>,
    /// Live fonts by request and metrics. A DPI or text-scale change asks
    /// with new metrics, and a font dies with the last view using it.
    fonts: BTreeMap<FontKey, Weak<Font>>,
}

/// The role metrics as bytes, which order and compare like the LOGFONTW.
fn metrics_key(base: &LOGFONTW) -> Vec<u8> {
    // SAFETY: LOGFONTW is plain old data with no padding; this reads it.
    unsafe {
        std::slice::from_raw_parts(
            std::ptr::from_ref(base).cast::<u8>(),
            std::mem::size_of::<LOGFONTW>(),
        )
    }
    .to_vec()
}

pub(crate) type FontRegistry = Rc<RefCell<Registrations>>;

impl Registrations {
    pub(crate) fn font(
        &mut self,
        window: HWND,
        assets: &Path,
        requested: &Typeface,
        base: LOGFONTW,
    ) -> Option<PackagedFont> {
        match self.open(window, assets, requested, base) {
            Ok(font) => Some(font),
            Err(error) => {
                if self.diagnostics.insert(requested.clone()) {
                    eprintln!(
                        "packaged font {:?} ({:?}, {}): {error}; using the system text role",
                        requested.asset, requested.family, requested.face
                    );
                }
                None
            }
        }
    }

    fn open(
        &mut self,
        window: HWND,
        assets: &Path,
        requested: &Typeface,
        base: LOGFONTW,
    ) -> Result<PackagedFont> {
        let key = (requested.clone(), metrics_key(&base));
        if let Some(font) = self.fonts.get(&key).and_then(Weak::upgrade) {
            return Ok(PackagedFont(font));
        }
        let font = Rc::new(self.create(window, assets, requested, base)?);
        self.fonts.retain(|_, font| font.strong_count() > 0);
        self.fonts.insert(key, Rc::downgrade(&font));
        Ok(PackagedFont(font))
    }

    fn create(
        &mut self,
        window: HWND,
        assets: &Path,
        requested: &Typeface,
        base: LOGFONTW,
    ) -> Result<Font> {
        let selection = requested.selection()?;
        let name = crate::asset_catalog::resolve(&requested.asset)?;
        let file = read_asset(assets, name)?;
        let asset = identity(&file).map_err(|error| format!("cannot identify font: {error}"))?;
        let claim = (requested.family.to_uppercase(), requested.face.clone());
        if self
            .claimed
            .get(&claim)
            .is_some_and(|owner| owner != &asset)
        {
            return Err("another app asset already supplied this family and face".into());
        }
        let registration = if let Some(registered) = self.files.get(&asset) {
            Rc::clone(registered)
        } else {
            Rc::new(Registration::open(file, &selection)?)
        };
        let weight = selection.check(&registration.bytes)?;
        // SAFETY: A complete initialized LOGFONTW is read synchronously.
        let handle = crate::native::create_font(&selection.metrics(base, weight));
        if handle.is_null() {
            return Err("Windows could not create the logical font".into());
        }
        let font = Font {
            handle,
            _registration: Rc::clone(&registration),
        };
        if !with_font(window, handle, |dc| {
            selection.matches(dc, &registration.bytes, weight)
        })
        .unwrap_or(false)
        {
            return Err("Windows did not select the requested asset face".into());
        }
        self.files.entry(asset).or_insert(registration);
        self.claimed.entry(claim).or_insert(asset);
        Ok(font)
    }
}

struct Registration {
    handle: HANDLE,
    bytes: Vec<u8>,
}

/// Validate that `bytes` holds a single static TrueType (`0x00010000` with
/// `glyf` + `loca`) or static OpenType CFF (`"OTTO"` with `CFF `) face,
/// rejecting variable fonts (`fvar`) and font collections (`ttcf`).
fn validate_static_font(bytes: &[u8]) -> Result<()> {
    let is_ttf = bytes.starts_with(&[0, 1, 0, 0])
        && table(bytes, b"glyf").is_some()
        && table(bytes, b"loca").is_some();
    let is_otf = bytes.starts_with(b"OTTO") && table(bytes, b"CFF ").is_some();
    if (!is_ttf && !is_otf) || table(bytes, b"fvar").is_some() {
        return Err("expected a single static TrueType or OpenType CFF face".into());
    }
    Ok(())
}

impl Registration {
    fn open(file: File, selection: &Selection) -> Result<Self> {
        let mut bytes = Vec::new();
        file.take(MAX_FONT_BYTES + 1)
            .read_to_end(&mut bytes)
            .map_err(|error| format!("cannot read font: {error}"))?;
        if bytes.len() as u64 > MAX_FONT_BYTES {
            return Err("font file exceeds 16 MiB".into());
        }
        validate_static_font(&bytes)?;
        selection.check(&bytes)?;
        let mut count = 0;
        // SAFETY: Windows copies the bounded buffer on success and writes the face
        // count through the last pointer, which windows-sys declares as const.
        let handle = unsafe {
            AddFontMemResourceEx(
                bytes.as_ptr().cast(),
                bytes.len() as u32,
                null(),
                &raw mut count,
            )
        };
        if handle.is_null() {
            return Err("Windows could not register the private font".into());
        }
        let resource = Self { handle, bytes };
        if count != 1 {
            return Err("expected exactly one private font face".into());
        }
        Ok(resource)
    }
}

impl Drop for Registration {
    fn drop(&mut self) {
        // SAFETY: This resource owns the registration and all dependent fonts have been dropped.
        unsafe { RemoveFontMemResourceEx(self.handle) };
    }
}

/// A packaged face at one size, shared by every view that asked for it.
#[derive(Clone)]
pub(crate) struct PackagedFont(Rc<Font>);

pub(crate) struct Font {
    handle: HFONT,
    /// Keeps the private face registered while the font lives.
    _registration: Rc<Registration>,
}

impl std::ops::Deref for PackagedFont {
    type Target = Font;

    fn deref(&self) -> &Font {
        &self.0
    }
}

impl PackagedFont {
    pub(crate) fn handle(&self) -> HFONT {
        self.handle
    }

    pub(crate) fn for_caption(&self, window: HWND, caption: &str, fallback: HFONT) -> HFONT {
        // Tabs and line breaks are handled by DrawText, independent of glyph coverage.
        let units = caption
            .encode_utf16()
            .filter(|unit| !matches!(unit, 9 | 10 | 13))
            .collect::<Vec<_>>();
        let Ok(count) = i32::try_from(units.len()) else {
            return fallback;
        };
        if units.is_empty() {
            return self.handle;
        }
        // Complex text, supplementary characters and U+0000 use the whole system run.
        // SAFETY: Windows reads the counted UTF-16 buffer synchronously.
        if unsafe { ScriptIsComplex(units.as_ptr(), count, SIC_COMPLEX) } != S_FALSE
            || caption
                .chars()
                .any(|scalar| scalar == '\0' || u32::from(scalar) > 0xffff)
        {
            return fallback;
        }
        let covers_text = with_font(window, self.handle, |dc| {
            let mut glyphs = vec![0_u16; units.len()];
            // SAFETY: Input and output buffers contain count entries.
            let mapped = unsafe {
                GetGlyphIndicesW(
                    dc,
                    units.as_ptr(),
                    count,
                    glyphs.as_mut_ptr(),
                    GGI_MARK_NONEXISTING_GLYPHS,
                ) == count as u32
            };
            mapped && !glyphs.contains(&u16::MAX)
        });
        if covers_text == Some(true) {
            self.handle
        } else {
            fallback
        }
    }
}

impl Drop for Font {
    fn drop(&mut self) {
        // SAFETY: All DC selections have been restored and the view detached or destroyed.
        crate::native::delete_object(self.handle);
    }
}

fn with_font<T>(window: HWND, font: HFONT, use_dc: impl FnOnce(HDC) -> T) -> Option<T> {
    // SAFETY: The HWND is live on the calling UI thread and the font is owned by the caller.
    unsafe {
        let dc = GetDC(window);
        if dc.is_null() {
            return None;
        }
        let previous = SelectObject(dc, font);
        let result = (!previous.is_null() && previous as isize != -1).then(|| {
            let result = use_dc(dc);
            SelectObject(dc, previous);
            result
        });
        ReleaseDC(window, dc);
        result
    }
}

fn selected_data_matches(dc: HDC, bytes: &[u8]) -> bool {
    crate::work::count(crate::work::Op::FontVerify);
    // SAFETY: The DC holds the candidate font. A null buffer queries its file size.
    let len = unsafe { GetFontData(dc, 0, 0, null_mut(), 0) };
    if len as usize != bytes.len() {
        return false;
    }
    let mut block = [0; 8192];
    bytes
        .chunks(block.len())
        .enumerate()
        .all(|(index, expected)| {
            let offset = (index * block.len()) as u32;
            let size = expected.len() as u32;
            // SAFETY: The requested block is within the selected file and the writable buffer.
            let read = unsafe { GetFontData(dc, 0, offset, block.as_mut_ptr().cast(), size) };
            read == size && block[..expected.len()] == *expected
        })
}

fn table<'a>(bytes: &'a [u8], name: &[u8; 4]) -> Option<&'a [u8]> {
    let count = usize::from(u16_at(bytes, 4)?);
    let entry = bytes
        .get(12..12 + count * 16)?
        .as_chunks::<16>()
        .0
        .iter()
        .find(|entry| entry.starts_with(name))?;
    let offset = u32::from_be_bytes(entry[8..12].try_into().ok()?) as usize;
    let size = u32::from_be_bytes(entry[12..16].try_into().ok()?) as usize;
    bytes.get(offset..offset.checked_add(size)?)
}

fn u16_at(bytes: &[u8], offset: usize) -> Option<u16> {
    Some(u16::from_be_bytes(
        bytes.get(offset..offset + 2)?.try_into().ok()?,
    ))
}

#[cfg(test)]
mod tests {
    use super::*;
    use windows_sys::Win32::UI::WindowsAndMessaging::GetDesktopWindow;

    const SANS: &[u8] = include_bytes!("../tests/fixtures/fonts/IBMPlexSans-Bold.ttf");
    const MONO: &[u8] = include_bytes!("../../examples/http/assets/fonts/IBMPlexMono-Regular.ttf");

    fn request(asset: &str, family: &str, face: &str) -> Typeface {
        Typeface {
            asset: asset.into(),
            family: family.into(),
            face: face.into(),
        }
    }

    fn metrics(height: i32) -> LOGFONTW {
        LOGFONTW {
            lfHeight: height,
            ..LOGFONTW::default()
        }
    }

    /// A table directory holding only an OS/2 table with the given weight
    /// class and fsSelection flags.
    fn os2_only(weight: u16, flags: u16) -> Vec<u8> {
        let mut bytes = vec![0, 1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0];
        bytes.extend_from_slice(b"OS/2");
        bytes.extend_from_slice(&[0; 4]);
        bytes.extend_from_slice(&28_u32.to_be_bytes());
        bytes.extend_from_slice(&64_u32.to_be_bytes());
        let mut os2 = [0_u8; 64];
        os2[4..6].copy_from_slice(&weight.to_be_bytes());
        os2[62..64].copy_from_slice(&flags.to_be_bytes());
        bytes.extend_from_slice(&os2);
        bytes
    }

    /// Build a minimal SFNT container with `sfnt` tag and the listed table tags
    /// (plus an optional OS/2 table body).
    fn fake_sfnt(sfnt: [u8; 4], tables: &[(&[u8; 4], &[u8])]) -> Vec<u8> {
        let count = tables.len() as u16;
        let mut bytes = Vec::new();
        bytes.extend_from_slice(&sfnt);
        bytes.extend_from_slice(&count.to_be_bytes());
        bytes.extend_from_slice(&[0; 6]);
        let mut offset = 12 + tables.len() * 16;
        for (tag, body) in tables {
            bytes.extend_from_slice(*tag);
            bytes.extend_from_slice(&[0; 4]);
            bytes.extend_from_slice(&(offset as u32).to_be_bytes());
            bytes.extend_from_slice(&(body.len() as u32).to_be_bytes());
            offset += body.len();
        }
        for (_, body) in tables {
            bytes.extend_from_slice(body);
        }
        bytes
    }

    #[test]
    fn validates_static_ttf_and_otf_headers_and_rejects_variable_fonts() {
        let mut os2 = [0_u8; 64];
        os2[4..6].copy_from_slice(&400_u16.to_be_bytes());
        os2[62..64].copy_from_slice(&0x0040_u16.to_be_bytes());

        let valid_ttf = fake_sfnt(
            [0, 1, 0, 0],
            &[(b"glyf", &[1]), (b"loca", &[1]), (b"OS/2", &os2)],
        );
        assert!(validate_static_font(&valid_ttf).is_ok());

        let valid_otf = fake_sfnt(*b"OTTO", &[(b"CFF ", &[1, 0, 4, 1]), (b"OS/2", &os2)]);
        assert!(validate_static_font(&valid_otf).is_ok());
        let regular = request("face.otf", "MyOTF", "regular").selection().unwrap();
        assert_eq!(regular.check(&valid_otf), Ok(400));

        // Reject variable OTF and variable TTF (containing `fvar`).
        let var_otf = fake_sfnt(
            *b"OTTO",
            &[(b"CFF ", &[1]), (b"fvar", &[1]), (b"OS/2", &os2)],
        );
        assert!(validate_static_font(&var_otf).is_err());
        let var_ttf = fake_sfnt(
            [0, 1, 0, 0],
            &[(b"glyf", &[1]), (b"loca", &[1]), (b"fvar", &[1])],
        );
        assert!(validate_static_font(&var_ttf).is_err());

        // Reject OTF without CFF, TTF without loca, and collections.
        let otf_no_cff = fake_sfnt(*b"OTTO", &[(b"OS/2", &os2)]);
        assert!(validate_static_font(&otf_no_cff).is_err());
        let ttf_no_loca = fake_sfnt([0, 1, 0, 0], &[(b"glyf", &[1])]);
        assert!(validate_static_font(&ttf_no_loca).is_err());
        assert!(validate_static_font(b"ttcf\0\x01\0\0").is_err());
    }

    #[test]
    fn faces_take_the_weight_their_file_declares() {
        let face = |face| request("x.ttf", "Family", face).selection().unwrap();
        let (regular, bold, italic) = (0x0040, 0x0020, 0x0001);
        // Medium and SemiBold families are regular in their own name.
        for weight in [300, 400, 500, 600] {
            assert_eq!(
                face("regular").check(&os2_only(weight, regular)),
                Ok(i32::from(weight))
            );
        }
        assert_eq!(face("bold").check(&os2_only(600, regular)), Ok(600));
        assert_eq!(face("bold").check(&os2_only(700, bold)), Ok(700));
        assert_eq!(
            face("bold-italic").check(&os2_only(800, bold | italic)),
            Ok(800)
        );
        assert_eq!(face("italic").check(&os2_only(500, italic)), Ok(500));
        for (requested, weight, flags) in [
            ("regular", 700, bold),
            ("bold", 500, regular),
            ("italic", 400, regular),
            ("regular", 400, italic),
            ("regular", 0, regular),
            ("regular", 1001, regular),
        ] {
            assert!(
                face(requested).check(&os2_only(weight, flags)).is_err(),
                "{requested} {weight}"
            );
        }
    }

    #[test]
    fn verifies_private_file_identity_across_logical_fonts_and_caption_fallback() {
        let assets = std::env::temp_dir().join(format!("roc-fonts-{}", std::process::id()));
        std::fs::create_dir_all(&assets).unwrap();
        for (name, bytes) in [
            ("sans.ttf", SANS),
            ("mono.ttf", MONO),
            ("collision.ttf", MONO),
            ("corrupt.ttf", b"not a font"),
            ("collection.ttf", b"ttcf"),
        ] {
            std::fs::write(assets.join(name), bytes).unwrap();
        }
        let window = unsafe { GetDesktopWindow() };
        let mut loaded = Registrations::default();
        let sans_request = request("sans.ttf", "IBM Plex Sans", "bold");
        let sans = loaded
            .open(window, &assets, &sans_request, metrics(-28))
            .unwrap();
        let larger = loaded
            .open(window, &assets, &sans_request, metrics(-44))
            .unwrap();
        assert!(Rc::ptr_eq(&sans._registration, &larger._registration));
        assert_ne!(sans.handle, larger.handle);
        let mono_request = request("mono.ttf", "IBM Plex Mono", "regular");
        let mono = loaded
            .open(window, &assets, &mono_request, metrics(-18))
            .unwrap();
        assert_eq!(
            mono.for_caption(window, "HTTP 200\nContent-Type", null_mut()),
            mono.handle
        );
        assert_eq!(
            mono.for_caption(window, "Été · ١٢३", null_mut()),
            null_mut()
        );
        assert_eq!(mono.for_caption(window, "Schwa 𐐀", null_mut()), null_mut());
        assert_eq!(
            mono.for_caption(window, "Cafe\u{301}", null_mut()),
            null_mut()
        );
        assert_eq!(
            mono.for_caption(window, "Hello שלום", null_mut()),
            null_mut()
        );
        assert_eq!(mono.for_caption(window, "漢字", null_mut()), null_mut());
        for invalid in [
            request("sans.ttf", "IBM Plex Sans", "italic"),
            request("sans.ttf", "IBM Plex Sans", "regular"),
            request("sans.ttf", "Arial", "bold"),
            request("collision.ttf", "IBM Plex Mono", "regular"),
            request("mono.ttf", &"𐐀".repeat(16), "regular"),
            request("corrupt.ttf", "IBM Plex Mono", "bold"),
            request("collection.ttf", "IBM Plex Mono", "bold"),
            request("absent.ttf", "IBM Plex Mono", "bold"),
            request("../mono.ttf", "IBM Plex Mono", "bold"),
        ] {
            assert!(
                loaded
                    .open(window, &assets, &invalid, metrics(-18))
                    .is_err(),
                "{invalid:?}"
            );
        }
        assert_eq!(loaded.files.len(), 2);
        let private_face = Rc::downgrade(&mono._registration);
        drop(mono);
        drop(sans);
        drop(larger);
        drop(loaded);
        assert!(private_face.upgrade().is_none());
        std::fs::remove_dir_all(assets).unwrap();
    }

    // paint-4 / reconcile-8: every Text with a packaged font reopened the
    // asset, created its own HFONT and read the whole font back through
    // GetFontData. Before: 50 texts cost create-font=50 font-verify=50.
    // Now one font per (asset, face, metrics), shared by all of them.
    #[test]
    fn texts_sharing_a_packaged_font_open_and_verify_it_once() {
        let assets = std::env::temp_dir().join(format!("roc-font-cache-{}", std::process::id()));
        std::fs::create_dir_all(&assets).unwrap();
        std::fs::write(assets.join("sans.ttf"), SANS).unwrap();
        let window = unsafe { GetDesktopWindow() };
        let mut loaded = Registrations::default();
        let wanted = request("sans.ttf", "IBM Plex Sans", "bold");
        let (fonts, work) = crate::work::measure(|| {
            (0..50)
                .map(|_| loaded.open(window, &assets, &wanted, metrics(-28)).unwrap())
                .collect::<Vec<_>>()
        });
        work.at_most(&[
            (crate::work::Op::CreateFont, 1),
            (crate::work::Op::FontVerify, 1),
        ]);
        assert!(fonts.iter().all(|font| font.handle == fonts[0].handle));

        // A new DPI asks with new metrics and gets its own checked font.
        let (scaled, work) =
            crate::work::measure(|| loaded.open(window, &assets, &wanted, metrics(-42)).unwrap());
        assert_eq!(work.get(crate::work::Op::CreateFont), 1);
        assert_ne!(scaled.handle, fonts[0].handle);

        // The last view to drop a font frees it; asking again recreates it.
        let deleted = crate::work::measure(|| drop(fonts)).1;
        assert_eq!(deleted.get(crate::work::Op::DeleteObject), 1);
        let again = crate::work::measure(|| loaded.open(window, &assets, &wanted, metrics(-28))).1;
        assert_eq!(again.get(crate::work::Op::CreateFont), 1);
        drop(scaled);
        drop(loaded);
        std::fs::remove_dir_all(assets).unwrap();
    }
}
