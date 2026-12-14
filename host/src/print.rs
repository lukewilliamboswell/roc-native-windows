//! Opt-in user-confirmed native Windows printing (`PrintDlgExW` + off-UI-thread
//! banded `vello_cpu` spooling) and deterministic `SpecPrinter` for `--test`.
//!
//! All `comdlg32.dll` (`PrintDlgExW`) and GDI document spooling (`StartDocW`,
//! `StartPage`, `EndPage`, `EndDoc`, `AbortDoc`) calls live strictly behind
//! `PrintVtable`, installed exclusively by `roc_windows_register_print`, so
//! apps without `Grants.print` never import `comdlg32.dll` or `StartDocW` (D11).

use std::cell::Cell;
use std::ptr::{null, null_mut};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

use host_desktop::print_layout::{
    DEFAULT_BAND_HEIGHT_PX, MAX_PRINT_PAGES, MarginsDip, Orientation, PageLayout, PageRange,
    PaperSizeDip, PrintQuality, PrinterMetrics, ScaleMode, compute_page_layout, merge_page_ranges,
    parse_page_ranges, slice_bands,
};
use host_policy::grants::Feature;
use host_scene::scene::SceneImage;
use host_scene::{NodeId, NodeKind, PreparedBuffer, Scene};
use windows_sys::Win32::Foundation::{GlobalFree, HWND, S_OK};
use windows_sys::Win32::Graphics::Gdi::{
    DeleteDC, GetDeviceCaps, HDC, HORZRES, LOGPIXELSX, LOGPIXELSY, PHYSICALHEIGHT, PHYSICALOFFSETX,
    PHYSICALOFFSETY, PHYSICALWIDTH, VERTRES,
};
use windows_sys::Win32::Storage::Xps::{AbortDoc, DOCINFOW, EndDoc, EndPage, StartDocW, StartPage};
use windows_sys::Win32::UI::Controls::Dialogs::{
    PD_ALLPAGES, PD_NOPAGENUMS, PD_NOSELECTION, PD_PAGENUMS, PD_RESULT_APPLY, PD_RESULT_CANCEL,
    PD_RESULT_PRINT, PD_RETURNDC, PD_USEDEVMODECOPIESANDCOLLATE, PRINTDLGEXW, PRINTPAGERANGE,
    PrintDlgExW, START_PAGE_GENERAL,
};

use crate::Result;
use crate::scene::compositor::{
    blit_print_band_to_dc, paint_scene_to_printer_dc, render_scene_page_white_bgra,
};
use crate::scene::tokens::SceneTokens;
use crate::win32::wide;
use crate::wire::{Key as WireKey, Reader, Tree as WireTree, service_answer};

/// Service request kinds matching `platform/Print.roc`.
pub(crate) const KIND_SCENE: u16 = 216;
pub(crate) const KIND_PAGES: u16 = 217;
pub(crate) const KIND_PREVIEW_SCENE: u16 = 218;
pub(crate) const KIND_PREVIEW_PAGES: u16 = 219;

/// Return `true` if `kind` is any `Print.scene` or `Print.pages` service kind.
pub(crate) const fn is_print_service_kind(kind: u16) -> bool {
    matches!(
        kind,
        KIND_SCENE | KIND_PAGES | KIND_PREVIEW_SCENE | KIND_PREVIEW_PAGES
    )
}

/// Service answer tags matching `platform/Print.roc`.
pub(crate) const TAG_OK: u16 = 248;
pub(crate) const TAG_ERR: u16 = 249;

const MAX_PRINT_DIALOG_RANGES: usize = 16;
const MAX_RASTER_DIM_PX: u32 = 16_384;
const MAX_RASTER_BYTES: usize = 64 * 1024 * 1024;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum DialogMode {
    NativePreview,
    DirectDialog,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum ThemeMode {
    LightPaper,
    PreserveScreenTheme,
}

#[derive(Clone, Debug)]
pub(crate) struct PrintOptions {
    pub(crate) doc_name: String,
    pub(crate) orientation: Orientation,
    pub(crate) scale: ScaleMode,
    pub(crate) quality: PrintQuality,
    pub(crate) margins: MarginsDip,
    pub(crate) theme: ThemeMode,
}

/// Decoded print page specification (before UI-thread scene snapshotting).
#[derive(Clone, Debug)]
pub(crate) enum PageSpec {
    SceneRef(String),
    RasterRgba {
        width: u32,
        height: u32,
        rgba: Vec<u8>,
    },
}

/// Decoded `Print.scene` or `Print.pages` request.
#[derive(Clone, Debug)]
pub(crate) struct PrintRequest {
    pub(crate) options: PrintOptions,
    pub(crate) pages: Vec<PageSpec>,
    pub(crate) single_scene: bool,
    pub(crate) dialog: DialogMode,
}

/// Retain immutable, already decoded pixels and prepared drawing buffers.
/// A preview may outlive the mounted subtree or even the original file.
enum PrintResource {
    Image(NodeId, SceneImage),
    Background(NodeId, SceneImage),
    LayerImage(NodeId, u32, SceneImage),
    Buffer(NodeId, u16, Arc<PreparedBuffer>),
}

pub(crate) struct ScenePageSnapshot {
    root: WireKey,
    content_size_dip: (f32, f32),
    // The wire child lists use lazy flattening. Serialize only projection,
    // allowing simultaneous preview and document rasterization afterwards.
    tree: Mutex<WireTree>,
    tokens: SceneTokens,
    resources: Vec<PrintResource>,
}

#[derive(Clone)]
pub(crate) enum PreparedPage {
    Scene(Arc<ScenePageSnapshot>),
    RasterRgba {
        width: u32,
        height: u32,
        rgba: Vec<u8>,
    },
}

/// Complete prepared print job ready for WinRT Print Preview or modal
/// `PrintDlgExW` + background spooling.
#[derive(Clone)]
pub(crate) struct PreparedPrintJob {
    pub(crate) options: PrintOptions,
    pub(crate) pages: Vec<PreparedPage>,
    pub(crate) single_scene: bool,
    pub(crate) dialog: DialogMode,
}

/// RAII wrapper around a printer `HDC` returned by `PrintDlgExW`.
///
/// SAFETY: A printer DC returned by `PrintDlgExW` is not bound to a thread and
/// is transferred once from the UI thread (dialog) to the background spooling
/// worker thread, which owns and destroys it via `DeleteDC`.
pub(crate) struct PrinterDc(HDC);

// SAFETY: `PrinterDc` exclusively owns the GDI printer DC handle and transfers
// it to a single spooling thread where it is used and deleted.
unsafe impl Send for PrinterDc {}

impl PrinterDc {
    pub(crate) fn raw(&self) -> HDC {
        self.0
    }
}

impl Drop for PrinterDc {
    fn drop(&mut self) {
        if !self.0.is_null() {
            // SAFETY: Exclusively owned printer DC created by `PrintDlgExW`.
            unsafe {
                DeleteDC(self.0);
            }
            self.0 = null_mut();
        }
    }
}

/// Confirmed printer configuration returned by `PrintDlgExW`.
pub(crate) struct DialogChoice {
    pub(crate) dc: PrinterDc,
    pub(crate) metrics: PrinterMetrics,
    pub(crate) selected_pages: Vec<u32>,
    pub(crate) copies: u32,
}

/// Structured outcome of running the modal Print dialog.
pub(crate) enum DialogOutcome {
    /// Classic `PrintDlgExW` returned an owned printer DC for background GDI spooling.
    Print(DialogChoice),
    /// Modern WinRT Print Preview completed both preview and `ID2D1PrintControl`
    /// spooling and produced the final wire answer.
    Completed(Vec<u8>),
    Cancelled,
    PrinterUnavailable,
    PageRangeInvalid,
}

type PreparePrint = fn(
    PrintRequest,
    &WireTree,
    &SceneTokens,
    (f32, f32),
    HWND,
) -> std::result::Result<PreparedPrintJob, Vec<u8>>;

#[derive(Clone, Copy)]
pub(crate) struct PrintVtable {
    pub(crate) prepare: PreparePrint,
    pub(crate) run_spec: fn(&mut SpecPrinter, PreparedPrintJob) -> Vec<u8>,
    open_dialog: fn(HWND, &PreparedPrintJob) -> DialogOutcome,
    spool_job: fn(PreparedPrintJob, DialogChoice, &AtomicBool) -> Vec<u8>,
}

thread_local! {
    static PRINT_VTABLE: Cell<Option<PrintVtable>> = const { Cell::new(None) };
}

/// Hosted registration entrypoint called by `Grants.print` during startup.
#[unsafe(no_mangle)]
extern "C" fn roc_windows_register_print() -> u8 {
    crate::grants::register(Feature::Print, install_print)
}

fn install_print() {
    PRINT_VTABLE.set(Some(PrintVtable {
        prepare: prepare_mounted_job,
        run_spec: SpecPrinter::run,
        open_dialog: live_open_print_dialog,
        spool_job: live_spool_job,
    }));
}

pub(crate) fn installed() -> Option<PrintVtable> {
    PRINT_VTABLE.get()
}

pub(crate) fn ok_answer(pages_printed: u32, copies: u32) -> Vec<u8> {
    let mut body = Vec::with_capacity(8);
    body.extend_from_slice(&pages_printed.to_le_bytes());
    body.extend_from_slice(&copies.to_le_bytes());
    service_answer(true, TAG_OK, 0, &body)
}

pub(crate) fn err_answer(code: u8) -> Vec<u8> {
    service_answer(true, TAG_ERR, 0, &[code])
}

pub(crate) fn err_u32_answer(code: u8, value: u32) -> Vec<u8> {
    let mut body = Vec::with_capacity(5);
    body.push(code);
    body.extend_from_slice(&value.to_le_bytes());
    service_answer(true, TAG_ERR, 0, &body)
}

pub(crate) fn not_granted_answer() -> Vec<u8> {
    err_answer(1)
}

pub(crate) fn cancelled_answer() -> Vec<u8> {
    err_answer(2)
}

pub(crate) fn unavailable_answer() -> Vec<u8> {
    err_answer(3)
}

pub(crate) fn invalid_target_answer() -> Vec<u8> {
    err_answer(4)
}

pub(crate) fn page_range_invalid_answer() -> Vec<u8> {
    err_answer(5)
}

pub(crate) fn spool_failed_answer(win32_code: u32) -> Vec<u8> {
    err_u32_answer(6, win32_code)
}

pub(crate) fn aborted_answer() -> Vec<u8> {
    err_answer(7)
}

pub(crate) fn too_many_pages_answer(limit: u32) -> Vec<u8> {
    err_u32_answer(8, limit)
}

pub(crate) fn refused_answer() -> Vec<u8> {
    err_answer(9)
}

/// Run the modal `PrintDlgExW` through the vtable (returns `None` if not granted).
pub(crate) fn open_dialog_via_vtable(owner: HWND, job: &PreparedPrintJob) -> Option<DialogOutcome> {
    let vtable = PRINT_VTABLE.get()?;
    Some((vtable.open_dialog)(owner, job))
}

/// Background print spooling task closure.
pub(crate) type SpoolJob = Box<dyn FnOnce(&AtomicBool) -> Vec<u8> + Send>;

/// Build the background spooling closure through the vtable.
pub(crate) fn make_spool_job_via_vtable(
    job: PreparedPrintJob,
    choice: DialogChoice,
) -> Option<SpoolJob> {
    let vtable = PRINT_VTABLE.get()?;
    let spool_fn = vtable.spool_job;
    Some(Box::new(move |stop| spool_fn(job, choice, stop)))
}

// -----------------------------------------------------------------------------
// Wire decoding & UI-thread scene snapshotting
// -----------------------------------------------------------------------------

fn decode_options(r: &mut Reader<'_>) -> Result<PrintOptions> {
    let doc_name = r.str()?;
    let orientation = match r.u8()? {
        0 => Orientation::Portrait,
        1 => Orientation::Landscape,
        other => return Err(format!("unknown print orientation {other}")),
    };
    let scale = match r.u8()? {
        0 => ScaleMode::FitToPage,
        1 => ScaleMode::FillPage,
        2 => ScaleMode::ActualSize,
        other => return Err(format!("unknown print scale {other}")),
    };
    let quality = match r.u8()? {
        0 => PrintQuality::Draft,
        1 => PrintQuality::Standard,
        2 => PrintQuality::High,
        other => return Err(format!("unknown print quality {other}")),
    };
    let top = f64::from(r.u32()?);
    let right = f64::from(r.u32()?);
    let bottom = f64::from(r.u32()?);
    let left = f64::from(r.u32()?);
    let theme = match r.u8()? {
        0 => ThemeMode::LightPaper,
        1 => ThemeMode::PreserveScreenTheme,
        other => return Err(format!("unknown print theme mode {other}")),
    };
    Ok(PrintOptions {
        doc_name,
        orientation,
        scale,
        quality,
        margins: MarginsDip {
            top,
            right,
            bottom,
            left,
        },
        theme,
    })
}

pub(crate) fn decode_print_request(kind: u16, bytes: &[u8]) -> Result<PrintRequest> {
    match kind {
        KIND_SCENE => decode_scene_request_with_dialog(bytes, DialogMode::DirectDialog),
        KIND_PAGES => decode_pages_request_with_dialog(bytes, DialogMode::DirectDialog),
        KIND_PREVIEW_SCENE => decode_scene_request_with_dialog(bytes, DialogMode::NativePreview),
        KIND_PREVIEW_PAGES => decode_pages_request_with_dialog(bytes, DialogMode::NativePreview),
        _ => Err(format!("unsupported print effect kind {kind}")),
    }
}

fn decode_scene_request_with_dialog(bytes: &[u8], dialog: DialogMode) -> Result<PrintRequest> {
    let mut r = Reader::new(bytes);
    let options = decode_options(&mut r)?;
    let target_ref = r.str()?;
    if !r.done() {
        return Err("trailing bytes in print scene request".to_owned());
    }
    Ok(PrintRequest {
        options,
        pages: vec![PageSpec::SceneRef(target_ref)],
        single_scene: true,
        dialog,
    })
}

fn decode_pages_request_with_dialog(bytes: &[u8], dialog: DialogMode) -> Result<PrintRequest> {
    let mut r = Reader::new(bytes);
    let options = decode_options(&mut r)?;
    let count = r.u32()?;
    if count > MAX_PRINT_PAGES {
        return Err(format!("too_many_pages:{MAX_PRINT_PAGES}"));
    }
    let mut pages = Vec::with_capacity(count as usize);
    for _ in 0..count {
        match r.u8()? {
            0 => {
                let target_ref = r.str()?;
                pages.push(PageSpec::SceneRef(target_ref));
            }
            1 => {
                let width = r.u32()?;
                let height = r.u32()?;
                let byte_len = r.u32()? as usize;
                let expected = (width as usize)
                    .checked_mul(height as usize)
                    .and_then(|p| p.checked_mul(4));
                if width == 0
                    || height == 0
                    || width > MAX_RASTER_DIM_PX
                    || height > MAX_RASTER_DIM_PX
                    || byte_len > MAX_RASTER_BYTES
                    || expected != Some(byte_len)
                {
                    return Err("invalid_target".to_owned());
                }
                let rgba = r.raw(byte_len)?.to_vec();
                pages.push(PageSpec::RasterRgba {
                    width,
                    height,
                    rgba,
                });
            }
            other => return Err(format!("unknown print page tag {other}")),
        }
    }
    if !r.done() {
        return Err("trailing bytes in print pages request".to_owned());
    }
    Ok(PrintRequest {
        options,
        pages,
        single_scene: false,
        dialog,
    })
}

/// Hold the UI-thread borrow only until the job owns all of its resources.
fn prepare_mounted_job(
    request: PrintRequest,
    tree: &WireTree,
    tokens: &SceneTokens,
    viewport: (f32, f32),
    owner: HWND,
) -> std::result::Result<PreparedPrintJob, Vec<u8>> {
    let host = crate::scene::lookup_host(owner);
    let mounted = host
        .as_ref()
        .map(|host| host.try_borrow())
        .transpose()
        .map_err(|_| refused_answer())?;
    prepare_print_job(
        request,
        tree,
        tokens,
        viewport,
        mounted.as_deref().map(|host| host.scene()),
    )
}

/// Resolve a `PrintRequest` against the live `WireTree` on the UI thread into
/// a `Send`-able `PreparedPrintJob`. Returns `Err(wire_error_answer)` when any
/// target reference is missing or invalid.
fn prepare_print_job(
    request: PrintRequest,
    tree: &WireTree,
    screen_tokens: &SceneTokens,
    default_viewport_dip: (f32, f32),
    mounted: Option<&Scene>,
) -> std::result::Result<PreparedPrintJob, Vec<u8>> {
    if request.pages.is_empty() {
        return Err(invalid_target_answer());
    }
    if request.pages.len() > MAX_PRINT_PAGES as usize {
        return Err(too_many_pages_answer(MAX_PRINT_PAGES));
    }
    let tokens = match request.options.theme {
        ThemeMode::LightPaper => {
            let mut paper = SceneTokens::default_light();
            paper.density = screen_tokens.density;
            paper
        }
        ThemeMode::PreserveScreenTheme => screen_tokens.clone(),
    };
    let mut prepared = Vec::with_capacity(request.pages.len());
    for page in request.pages {
        match page {
            PageSpec::SceneRef(target_ref) => {
                let Some(key) = find_target_key(tree, &target_ref) else {
                    return Err(invalid_target_answer());
                };
                let snapshot =
                    snapshot_wire_subtree(tree, key, &tokens, default_viewport_dip, mounted);
                prepared.push(PreparedPage::Scene(Arc::new(snapshot)));
            }
            PageSpec::RasterRgba {
                width,
                height,
                rgba,
            } => {
                prepared.push(PreparedPage::RasterRgba {
                    width,
                    height,
                    rgba,
                });
            }
        }
    }
    Ok(PreparedPrintJob {
        options: request.options,
        pages: prepared,
        single_scene: request.single_scene,
        dialog: request.dialog,
    })
}

fn find_target_key(tree: &WireTree, target_ref: &str) -> Option<WireKey> {
    if target_ref.is_empty() {
        return None;
    }
    for (key, node) in tree.nodes() {
        if node.attr("print-ref") == Some(target_ref)
            || node.attr("canvas-ref") == Some(target_ref)
            || node.attr("data-testid") == Some(target_ref)
            || node.attr("id") == Some(target_ref)
            || node.attr("ref") == Some(target_ref)
        {
            return Some(key);
        }
    }
    if let Ok(id) = target_ref.parse::<u32>() {
        return tree.reference(id);
    }
    None
}

fn parse_dim_px(raw: Option<&str>) -> Option<f32> {
    let s = raw?.trim();
    if s.is_empty() || s.eq_ignore_ascii_case("auto") || s.ends_with('%') {
        return None;
    }
    s.strip_suffix("px")
        .unwrap_or(s)
        .trim()
        .parse::<f32>()
        .ok()
        .filter(|v| v.is_finite() && *v > 0.0)
}

fn snapshot_wire_subtree(
    tree: &WireTree,
    root: WireKey,
    tokens: &SceneTokens,
    default_viewport_dip: (f32, f32),
    mounted: Option<&Scene>,
) -> ScenePageSnapshot {
    let root_node = tree.node(root);
    let bounds = mounted
        .and_then(|s| s.node(NodeId(root as u64)))
        .map(|n| n.abs_rect);
    let dimension = |measured: Option<f64>, attr: &str, alias: &str, fallback: f32| {
        measured
            .map(|v| v as f32)
            .filter(|v| v.is_finite() && *v > 0.0)
            .or_else(|| parse_dim_px(root_node.attr(attr)))
            .or_else(|| parse_dim_px(root_node.attr(alias)))
            .unwrap_or(fallback)
    };
    let content_size_dip = (
        dimension(
            bounds.map(|b| b.width()),
            "layout-w",
            "width",
            default_viewport_dip.0.max(320.0),
        ),
        dimension(
            bounds.map(|b| b.height()),
            "layout-h",
            "height",
            default_viewport_dip.1.max(240.0),
        ),
    );

    let mut tokens = tokens.clone();
    if let Some(density) = std::iter::successors(tree.parent(root), |&key| tree.parent(key))
        .find_map(|key| crate::scene::parse_density_attr(tree.node(key).attr("density")))
    {
        tokens.density = density;
    }
    let tree = tree.snapshot_subtree(root);
    let mut resources = Vec::new();
    if let Some(scene) = mounted {
        for (key, _) in tree.nodes() {
            let id = NodeId(key as u64);
            let Some(node) = scene.node(id) else { continue };
            if let Some(image) = &node.image {
                resources.push(PrintResource::Image(id, image.clone()));
            }
            if let Some(bg) = &node.bg_image {
                resources.push(PrintResource::Background(id, bg.clone()));
            }
            if let Some(layer) = &node.layer_props {
                for (&key, image) in &layer.images {
                    resources.push(PrintResource::LayerImage(id, key, image.clone()));
                }
                for (slot, buffer) in layer.slots.iter().enumerate() {
                    if let Some(buffer) = buffer {
                        resources.push(PrintResource::Buffer(id, slot as u16, buffer.clone()));
                    }
                }
            }
        }
    }
    ScenePageSnapshot {
        root,
        content_size_dip,
        tree: Mutex::new(tree),
        tokens,
        resources,
    }
}

fn materialize_scene(snapshot: &ScenePageSnapshot) -> Result<(Scene, NodeId)> {
    let tree = snapshot
        .tree
        .lock()
        .map_err(|_| "print scene unavailable")?;
    let mut scene =
        crate::scene::SceneHost::materialize_print_scene(&tree, snapshot.root, &snapshot.tokens)?;
    drop(tree);
    for resource in &snapshot.resources {
        match resource {
            PrintResource::Image(id, image) => {
                if let Some(node) = scene.node_mut(*id) {
                    node.image = Some(image.clone());
                }
            }
            PrintResource::Background(id, bg) => {
                if let Some(node) = scene.node_mut(*id) {
                    node.bg_image = Some(bg.clone());
                }
            }
            PrintResource::LayerImage(id, key, image) => {
                if let Some(layer) = scene.node_mut(*id).and_then(|n| n.layer_props.as_mut()) {
                    layer.images.insert(*key, image.clone());
                }
            }
            PrintResource::Buffer(id, slot, buffer) => {
                scene
                    .attach_buffer(*id, *slot, Some(buffer.clone()))
                    .map_err(|_| "invalid print layer buffer")?;
            }
        }
    }
    // This target no longer has its original parent. Resolve percentages and
    // flex sizing exactly once, using the measured border box on screen.
    let root = NodeId(snapshot.root as u64);
    let wrapper = NodeId(0);
    scene.create_node(wrapper, NodeKind::Box);
    for id in [wrapper, root] {
        scene.set_attr(id, "layout-w", &snapshot.content_size_dip.0.to_string());
        scene.set_attr(id, "layout-h", &snapshot.content_size_dip.1.to_string());
    }
    if snapshot.tokens.dark
        && let Some(color) = snapshot.tokens.resolve_color("@bg.solid")
    {
        scene.set_attr(wrapper, "fill", &color);
    }
    scene.set_children(wrapper, &[root]);
    scene.set_root(Some(wrapper));
    Ok((scene, wrapper))
}

/// Render a straight-alpha RGBA8 page into horizontal white-paper BGRA8 strips
/// and blit each strip to `hdc` via `blit_print_band_to_dc`.
fn paint_rgba_to_printer_dc(
    hdc: HDC,
    width: u32,
    height: u32,
    rgba: &[u8],
    layout: &PageLayout,
    stop: &AtomicBool,
) -> Result<bool> {
    let bands = slice_bands(layout, DEFAULT_BAND_HEIGHT_PX).map_err(|e| e.to_string())?;
    let mut premul_strip = Vec::new();
    let mut scratch = Vec::new();
    for band in &bands {
        if stop.load(Ordering::Acquire) {
            return Ok(false);
        }
        render_rgba_band_premul_bgra(
            width,
            height,
            rgba,
            layout,
            band.src_y_px,
            band.height_px,
            &mut premul_strip,
        );
        blit_print_band_to_dc(hdc, layout, band, &premul_strip, &mut scratch)?;
    }
    Ok(true)
}

fn render_rgba_band_premul_bgra(
    src_w: u32,
    src_h: u32,
    src_rgba: &[u8],
    layout: &PageLayout,
    band_src_y: u32,
    band_h: u32,
    out_premul_bgra: &mut Vec<u8>,
) {
    let dst_w = layout.target_width_px as usize;
    let dst_h = band_h as usize;
    out_premul_bgra.clear();
    out_premul_bgra.resize(dst_w.saturating_mul(dst_h).saturating_mul(4), 0);

    let dpi_x = f64::from(layout.render_dpi_x) / 96.0;
    let dpi_y = f64::from(layout.render_dpi_y) / 96.0;
    let content_x0 = layout.offset_x_dip * dpi_x;
    let content_y0 = layout.offset_y_dip * dpi_y;
    let content_w_px = (layout.content_rect_dip.width * dpi_x).max(1.0);
    let content_h_px = (layout.content_rect_dip.height * dpi_y).max(1.0);

    for row in 0..dst_h {
        let page_y = f64::from(band_src_y) + row as f64 + 0.5;
        let rel_y = (page_y - content_y0) / content_h_px;
        if !(0.0..1.0).contains(&rel_y) {
            continue;
        }
        let sy = ((rel_y * f64::from(src_h)).floor() as u32).min(src_h.saturating_sub(1));
        for col in 0..dst_w {
            let page_x = col as f64 + 0.5;
            let rel_x = (page_x - content_x0) / content_w_px;
            if !(0.0..1.0).contains(&rel_x) {
                continue;
            }
            let sx = ((rel_x * f64::from(src_w)).floor() as u32).min(src_w.saturating_sub(1));
            let s_idx = (sy as usize * src_w as usize + sx as usize) * 4;
            let d_idx = (row * dst_w + col) * 4;
            let r = u16::from(src_rgba[s_idx]);
            let g = u16::from(src_rgba[s_idx + 1]);
            let b = u16::from(src_rgba[s_idx + 2]);
            let a = u16::from(src_rgba[s_idx + 3]);
            out_premul_bgra[d_idx] = ((b * a + 127) / 255) as u8;
            out_premul_bgra[d_idx + 1] = ((g * a + 127) / 255) as u8;
            out_premul_bgra[d_idx + 2] = ((r * a + 127) / 255) as u8;
            out_premul_bgra[d_idx + 3] = a as u8;
        }
    }
}

// -----------------------------------------------------------------------------
// Deterministic SpecPrinter for `--test` / spec runs
// -----------------------------------------------------------------------------

#[derive(Clone, Debug)]
pub(crate) enum StubPrintOutcome {
    Ok {
        copies: u32,
        page_range: Option<String>,
        dpi: u32,
    },
    Cancelled,
    PrinterUnavailable,
    SpoolFailed(u32),
}

impl Default for StubPrintOutcome {
    fn default() -> Self {
        Self::Ok {
            copies: 1,
            page_range: None,
            dpi: 150,
        }
    }
}

#[derive(Clone, Debug)]
pub(crate) struct RecordedPrintPage {
    pub(crate) page_number: u32,
    pub(crate) width: u32,
    pub(crate) height: u32,
    pub(crate) bgra: Vec<u8>,
}

#[derive(Clone, Debug)]
pub(crate) struct RecordedPrintJob {
    pub(crate) doc_name: String,
    pub(crate) pages_printed: u32,
    pub(crate) copies: u32,
    pub(crate) pages: Vec<RecordedPrintPage>,
}

/// Deterministic stub printer used in `--test` mode. Never opens `PrintDlgExW`
/// or touches the Windows Print Spooler, while executing the real layout, page
/// range, and banded white-paper `vello_cpu` rasterization pipeline.
#[derive(Default)]
pub(crate) struct SpecPrinter {
    pub(crate) next_outcome: StubPrintOutcome,
    pub(crate) history: Vec<RecordedPrintJob>,
}

impl SpecPrinter {
    pub(crate) fn stub(&mut self, outcome: StubPrintOutcome) {
        self.next_outcome = outcome;
    }

    pub(crate) fn run(&mut self, job: PreparedPrintJob) -> Vec<u8> {
        let outcome = self.next_outcome.clone();
        match outcome {
            StubPrintOutcome::Cancelled => cancelled_answer(),
            StubPrintOutcome::PrinterUnavailable => unavailable_answer(),
            StubPrintOutcome::SpoolFailed(code) => spool_failed_answer(code),
            StubPrintOutcome::Ok {
                copies,
                page_range,
                dpi,
            } => {
                let total_pages = job.pages.len() as u32;
                let selected_pages = match page_range {
                    None => (1..=total_pages).collect::<Vec<_>>(),
                    Some(ref expr) => match parse_page_ranges(expr, total_pages) {
                        Ok(list) => list,
                        Err(_) => return page_range_invalid_answer(),
                    },
                };
                let metrics = PaperSizeDip::LETTER
                    .oriented(job.options.orientation)
                    .pipe(|paper| PrinterMetrics::from_paper(paper, dpi, 18.0))
                    .unwrap_or(PrinterMetrics {
                        dpi_x: dpi.max(96),
                        dpi_y: dpi.max(96),
                        physical_width_px: 1275,
                        physical_height_px: 1650,
                        printable_width_px: 1200,
                        printable_height_px: 1575,
                        physical_offset_x_px: 36,
                        physical_offset_y_px: 36,
                    });

                let mut rendered_pages = Vec::with_capacity(selected_pages.len());
                for &page_num in &selected_pages {
                    let page = &job.pages[(page_num - 1) as usize];
                    match render_page_for_spec(page, &job.options, &metrics) {
                        Ok((w, h, bgra)) => rendered_pages.push(RecordedPrintPage {
                            page_number: page_num,
                            width: w,
                            height: h,
                            bgra,
                        }),
                        Err(_) => return spool_failed_answer(1),
                    }
                }
                let copies = copies.max(1);
                let pages_printed = rendered_pages.len() as u32;
                self.history.push(RecordedPrintJob {
                    doc_name: job.options.doc_name,
                    pages_printed,
                    copies,
                    pages: rendered_pages,
                });
                ok_answer(pages_printed, copies)
            }
        }
    }

    pub(crate) fn last_job(&self) -> Option<&RecordedPrintJob> {
        self.history.last()
    }
}

trait PipeExt: Sized {
    fn pipe<T>(self, f: impl FnOnce(Self) -> T) -> T {
        f(self)
    }
}

impl<T> PipeExt for T {}

/// Rasterize one prepared print page onto opaque white-paper BGRA8 pixels at
/// `(layout.target_width_px, layout.target_height_px)`. Shared by deterministic
/// `SpecPrinter` and WinRT Print Preview (`MakePage` / `MakeDocument`).
pub(crate) fn render_prepared_page_white_bgra(
    page: &PreparedPage,
    options: &PrintOptions,
    metrics: &PrinterMetrics,
    orientation_override: Option<Orientation>,
) -> Result<(PageLayout, Vec<u8>)> {
    let orientation = orientation_override.unwrap_or(options.orientation);
    match page {
        PreparedPage::Scene(snapshot) => {
            let layout = compute_page_layout(
                metrics,
                (
                    f64::from(snapshot.content_size_dip.0.max(1.0)),
                    f64::from(snapshot.content_size_dip.1.max(1.0)),
                ),
                orientation,
                options.margins,
                options.scale,
                options.quality,
            )
            .map_err(|e| e.to_string())?;
            let (mut scene, wrapper_id) = materialize_scene(snapshot)?;
            let bgra = render_scene_page_white_bgra(
                &mut scene,
                wrapper_id,
                snapshot.content_size_dip,
                &layout,
                DEFAULT_BAND_HEIGHT_PX,
            )?;
            Ok((layout, bgra))
        }
        PreparedPage::RasterRgba {
            width,
            height,
            rgba,
        } => {
            let layout = compute_page_layout(
                metrics,
                (f64::from(*width), f64::from(*height)),
                orientation,
                options.margins,
                options.scale,
                options.quality,
            )
            .map_err(|e| e.to_string())?;
            let mut premul = Vec::new();
            render_rgba_band_premul_bgra(
                *width,
                *height,
                rgba,
                &layout,
                0,
                layout.target_height_px,
                &mut premul,
            );
            // Composite onto opaque white paper.
            for px in premul.as_chunks_mut::<4>().0 {
                let inv_a = 255 - u16::from(px[3]);
                px[0] = (u16::from(px[0]) + inv_a).min(255) as u8;
                px[1] = (u16::from(px[1]) + inv_a).min(255) as u8;
                px[2] = (u16::from(px[2]) + inv_a).min(255) as u8;
                px[3] = 255;
            }
            Ok((layout, premul))
        }
    }
}

fn render_page_for_spec(
    page: &PreparedPage,
    options: &PrintOptions,
    metrics: &PrinterMetrics,
) -> Result<(u32, u32, Vec<u8>)> {
    let (layout, bgra) = render_prepared_page_white_bgra(page, options, metrics, None)?;
    Ok((layout.target_width_px, layout.target_height_px, bgra))
}

// -----------------------------------------------------------------------------
// Live WinRT Print Preview + Win32 PrintDlgExW + GDI Spooler (D11-gated)
// -----------------------------------------------------------------------------

fn live_open_print_dialog(owner: HWND, job: &PreparedPrintJob) -> DialogOutcome {
    if job.dialog == DialogMode::NativePreview {
        match crate::print_winrt::run_native_print_preview(owner, job) {
            crate::print_winrt::WinRtPreviewOutcome::Completed(answer) => {
                return DialogOutcome::Completed(answer);
            }
            crate::print_winrt::WinRtPreviewOutcome::FallbackToDirectDialog => {}
        }
    }
    live_open_print_dlg_ex(owner, job)
}

fn live_open_print_dlg_ex(owner: HWND, job: &PreparedPrintJob) -> DialogOutcome {
    let total_pages = (job.pages.len() as u32).max(1);
    let mut ranges = [PRINTPAGERANGE {
        nFromPage: 1,
        nToPage: total_pages,
    }; MAX_PRINT_DIALOG_RANGES];

    let mut flags = PD_RETURNDC | PD_USEDEVMODECOPIESANDCOLLATE | PD_NOSELECTION | PD_ALLPAGES;
    if job.single_scene || total_pages <= 1 {
        flags |= PD_NOPAGENUMS;
    }

    let mut pd = PRINTDLGEXW {
        lStructSize: std::mem::size_of::<PRINTDLGEXW>() as u32,
        hwndOwner: owner,
        Flags: flags,
        nPageRanges: 1,
        nMaxPageRanges: MAX_PRINT_DIALOG_RANGES as u32,
        lpPageRanges: ranges.as_mut_ptr(),
        nMinPage: 1,
        nMaxPage: total_pages,
        nCopies: 1,
        nStartPage: START_PAGE_GENERAL,
        ..Default::default()
    };

    // SAFETY: `pd` has exact `lStructSize`, live `hwndOwner`, and valid `ranges` buffer.
    let hr = unsafe { PrintDlgExW(&mut pd) };
    // Always free global handles returned by the common dialog before returning.
    if !pd.hDevMode.is_null() {
        // SAFETY: `hDevMode` was allocated by `PrintDlgExW` via GlobalAlloc.
        unsafe {
            GlobalFree(pd.hDevMode);
        }
    }
    if !pd.hDevNames.is_null() {
        // SAFETY: `hDevNames` was allocated by `PrintDlgExW` via GlobalAlloc.
        unsafe {
            GlobalFree(pd.hDevNames);
        }
    }

    if hr != S_OK {
        if !pd.hDC.is_null() {
            let _ = PrinterDc(pd.hDC);
        }
        return DialogOutcome::PrinterUnavailable;
    }

    if pd.dwResultAction == PD_RESULT_CANCEL || pd.dwResultAction == PD_RESULT_APPLY {
        if !pd.hDC.is_null() {
            let _ = PrinterDc(pd.hDC);
        }
        return DialogOutcome::Cancelled;
    }

    if pd.dwResultAction != PD_RESULT_PRINT || pd.hDC.is_null() {
        if !pd.hDC.is_null() {
            let _ = PrinterDc(pd.hDC);
        }
        return DialogOutcome::PrinterUnavailable;
    }

    let dc = PrinterDc(pd.hDC);
    let metrics = query_printer_metrics(dc.raw());
    let copies = pd.nCopies.max(1);

    let selected_pages = if (pd.Flags & PD_PAGENUMS) != 0 && pd.nPageRanges > 0 {
        let count = (pd.nPageRanges as usize).min(MAX_PRINT_DIALOG_RANGES);
        let parsed: Vec<PageRange> = ranges[..count]
            .iter()
            .map(|r| PageRange {
                start: r.nFromPage,
                end: r.nToPage,
            })
            .collect();
        match merge_page_ranges(&parsed, total_pages) {
            Ok(list) => list,
            Err(_) => return DialogOutcome::PageRangeInvalid,
        }
    } else {
        (1..=total_pages).collect()
    };

    DialogOutcome::Print(DialogChoice {
        dc,
        metrics,
        selected_pages,
        copies,
    })
}

fn query_printer_metrics(hdc: HDC) -> PrinterMetrics {
    // SAFETY: `hdc` is a live GDI printer or compatible memory DC.
    unsafe {
        let dpi_x = (GetDeviceCaps(hdc, LOGPIXELSX as i32) as u32).max(72);
        let dpi_y = (GetDeviceCaps(hdc, LOGPIXELSY as i32) as u32).max(72);
        let printable_width_px = (GetDeviceCaps(hdc, HORZRES as i32) as u32).max(1);
        let printable_height_px = (GetDeviceCaps(hdc, VERTRES as i32) as u32).max(1);
        let physical_offset_x_px = GetDeviceCaps(hdc, PHYSICALOFFSETX as i32).max(0) as u32;
        let physical_offset_y_px = GetDeviceCaps(hdc, PHYSICALOFFSETY as i32).max(0) as u32;
        let physical_width_px = (GetDeviceCaps(hdc, PHYSICALWIDTH as i32).max(0) as u32)
            .max(physical_offset_x_px.saturating_add(printable_width_px));
        let physical_height_px = (GetDeviceCaps(hdc, PHYSICALHEIGHT as i32).max(0) as u32)
            .max(physical_offset_y_px.saturating_add(printable_height_px));
        PrinterMetrics {
            dpi_x,
            dpi_y,
            physical_width_px,
            physical_height_px,
            printable_width_px,
            printable_height_px,
            physical_offset_x_px,
            physical_offset_y_px,
        }
    }
}

fn live_spool_job(job: PreparedPrintJob, choice: DialogChoice, stop: &AtomicBool) -> Vec<u8> {
    let hdc = choice.dc.raw();
    let doc_name_w = wide(if job.options.doc_name.trim().is_empty() {
        "Document"
    } else {
        &job.options.doc_name
    });
    let doc_info = DOCINFOW {
        cbSize: std::mem::size_of::<DOCINFOW>() as i32,
        lpszDocName: doc_name_w.as_ptr(),
        lpszOutput: null(),
        lpszDatatype: null(),
        fwType: 0,
    };

    // SAFETY: `hdc` is owned exclusively by `choice.dc` on this spooling thread.
    let job_id = unsafe { StartDocW(hdc, &doc_info) };
    if job_id <= 0 {
        let err = std::io::Error::last_os_error().raw_os_error().unwrap_or(1) as u32;
        return spool_failed_answer(err);
    }

    let mut pages_printed = 0u32;
    for &page_num in &choice.selected_pages {
        if stop.load(Ordering::Acquire) {
            // SAFETY: Aborts the active document cleanly before `choice.dc` drops.
            unsafe {
                AbortDoc(hdc);
            }
            return aborted_answer();
        }
        let Some(page) = job.pages.get((page_num - 1) as usize) else {
            continue;
        };
        // SAFETY: Begins one physical page in the active spool document.
        if unsafe { StartPage(hdc) } <= 0 {
            let err = std::io::Error::last_os_error().raw_os_error().unwrap_or(1) as u32;
            unsafe {
                AbortDoc(hdc);
            }
            return spool_failed_answer(err);
        }

        let painted = match page {
            PreparedPage::Scene(snapshot) => {
                let layout = match compute_page_layout(
                    &choice.metrics,
                    (
                        f64::from(snapshot.content_size_dip.0.max(1.0)),
                        f64::from(snapshot.content_size_dip.1.max(1.0)),
                    ),
                    job.options.orientation,
                    job.options.margins,
                    job.options.scale,
                    job.options.quality,
                ) {
                    Ok(l) => l,
                    Err(_) => {
                        unsafe {
                            AbortDoc(hdc);
                        }
                        return spool_failed_answer(87);
                    }
                };
                materialize_scene(snapshot).and_then(|(mut scene, wrapper_id)| {
                    paint_scene_to_printer_dc(
                        hdc,
                        &mut scene,
                        wrapper_id,
                        snapshot.content_size_dip,
                        &layout,
                        DEFAULT_BAND_HEIGHT_PX,
                        || stop.load(Ordering::Acquire),
                    )
                })
            }
            PreparedPage::RasterRgba {
                width,
                height,
                rgba,
            } => {
                let layout = match compute_page_layout(
                    &choice.metrics,
                    (f64::from(*width), f64::from(*height)),
                    job.options.orientation,
                    job.options.margins,
                    job.options.scale,
                    job.options.quality,
                ) {
                    Ok(l) => l,
                    Err(_) => {
                        unsafe {
                            AbortDoc(hdc);
                        }
                        return spool_failed_answer(87);
                    }
                };
                paint_rgba_to_printer_dc(hdc, *width, *height, rgba, &layout, stop)
            }
        };

        match painted {
            Ok(false) => {
                unsafe {
                    AbortDoc(hdc);
                }
                return aborted_answer();
            }
            Err(_) => {
                let err = std::io::Error::last_os_error().raw_os_error().unwrap_or(1) as u32;
                unsafe {
                    AbortDoc(hdc);
                }
                return spool_failed_answer(err);
            }
            Ok(true) => {}
        }

        // SAFETY: Finishes the current page.
        if unsafe { EndPage(hdc) } <= 0 {
            let err = std::io::Error::last_os_error().raw_os_error().unwrap_or(1) as u32;
            unsafe {
                AbortDoc(hdc);
            }
            return spool_failed_answer(err);
        }
        pages_printed += 1;
    }

    // SAFETY: Finishes and submits the spooled document.
    if unsafe { EndDoc(hdc) } <= 0 {
        let err = std::io::Error::last_os_error().raw_os_error().unwrap_or(1) as u32;
        return spool_failed_answer(err);
    }

    ok_answer(pages_printed, choice.copies)
}

#[cfg(test)]
mod tests {
    use super::*;
    use windows_sys::Win32::Graphics::Gdi::{
        BI_RGB, BITMAPINFO, BITMAPINFOHEADER, CreateCompatibleDC, CreateDIBSection, DIB_RGB_COLORS,
        SelectObject,
    };
    use windows_sys::Win32::System::Threading::{
        GR_GDIOBJECTS, GetCurrentProcess, GetGuiResources,
    };

    fn test_box_tree(test_id: &str, w: &str, h: &str, fill: &str) -> WireTree {
        let mut cmds = crate::wire_builder::Commands::new();
        cmds.element(1, 0, 0, "prim-box");
        cmds.attr(1, "data-testid", Some(test_id));
        cmds.attr(1, "layout-w", Some(w));
        cmds.attr(1, "layout-h", Some(h));
        cmds.attr(1, "fill", Some(fill));
        let mut tree = WireTree::new();
        let mut reader = Reader::new(cmds.bytes());
        while !reader.done() {
            let op = reader.u8().unwrap();
            assert!(tree.command(op, &mut reader).unwrap());
        }
        tree
    }

    #[test]
    fn preview_keeps_mounted_jpeg_and_projects_text_in_the_requested_theme() {
        let mut cmd = crate::wire_builder::Commands::new();
        cmd.element(1, 0, 0, "prim-box")
            .attr(1, "layout-w", Some("640"))
            .attr(1, "layout-h", Some("400"))
            .element(2, 1, 0, "prim-box")
            .attr(2, "print-ref", Some("inspection"))
            .attr(2, "layout-w", Some("50%"))
            .attr(2, "layout-h", Some("50%"))
            .attr(2, "layout-dir", Some("column"))
            .element(3, 2, 0, "prim-text")
            .attr(3, "text-style", Some("title"))
            .attr(3, "text-tone", Some("primary"))
            .attr(3, "layout-h", Some("40"))
            .text(4, 3, 0, "inspection.jpg")
            .element(5, 2, 0, "prim-image")
            .attr(5, "layout-w", Some("100%"))
            .attr(5, "layout-h", Some("160"))
            .attr(5, "image-fit", Some("contain"));
        let mut tree = WireTree::new();
        cmd.apply(&mut tree).unwrap();
        let handle = crate::scene::SceneHandle::new(null_mut(), false, "");
        let mut mounted = handle.borrow_mut();
        let dark = SceneTokens::default_dark();
        mounted.set_tokens(dark.clone());
        mounted.sync_wire_tree(&tree, 1).unwrap();
        let photo = crate::raster::decode_bytes(include_bytes!(
            "../../examples/files/tests/fixtures/inspection.jpg"
        ))
        .unwrap();
        let rgba = crate::scene::surface_bridge::bgra_to_rgba(&photo.bgra);
        assert!(mounted.scene_mut().set_image_premul_rgba(
            NodeId(5),
            photo.width,
            photo.height,
            rgba
        ));
        mounted.scene_mut().layout(640.0, 400.0, 1.0);
        drop(mounted);
        let request = |theme| PrintRequest {
            options: PrintOptions {
                doc_name: "File Inspection".to_owned(),
                orientation: Orientation::Portrait,
                scale: ScaleMode::FitToPage,
                quality: PrintQuality::Standard,
                margins: MarginsDip::uniform(0.0),
                theme,
            },
            pages: vec![PageSpec::SceneRef("inspection".to_owned())],
            single_scene: true,
            dialog: DialogMode::NativePreview,
        };
        let prepare = |theme| {
            prepare_mounted_job(request(theme), &tree, &dark, (1400.0, 900.0), null_mut()).unwrap()
        };
        let paper = prepare(ThemeMode::LightPaper);
        let screen = prepare(ThemeMode::PreserveScreenTheme);
        drop(handle);
        drop(tree);
        let metrics = PrinterMetrics {
            dpi_x: 96,
            dpi_y: 96,
            physical_width_px: 640,
            physical_height_px: 800,
            printable_width_px: 640,
            printable_height_px: 800,
            physical_offset_x_px: 0,
            physical_offset_y_px: 0,
        };
        let [(layout, pixels), (_, dark_pixels)] = std::thread::spawn(move || {
            [paper, screen].map(|job| {
                render_prepared_page_white_bgra(&job.pages[0], &job.options, &metrics, None)
                    .unwrap()
            })
        })
        .join()
        .unwrap();
        assert_eq!(layout.scale, 2.0);
        assert_eq!(layout.offset_y_dip, 200.0);
        let at = |x: usize, y: usize| &pixels[(y * 640 + x) * 4..][..4];
        assert_eq!(at(600, 250), &[255; 4]);
        let title = 200 * 640 * 4..280 * 640 * 4;
        let ink = pixels[title.clone()]
            .as_chunks::<4>()
            .0
            .iter()
            .filter(|p| p[..3].iter().all(|&v| v < 80))
            .count();
        assert!(
            ink > 500,
            "expected dark title text on white paper, got {ink} pixels"
        );
        let light_ink = dark_pixels[title]
            .as_chunks::<4>()
            .0
            .iter()
            .filter(|p| p[..3].iter().all(|&v| v > 200))
            .count();
        assert!(
            (500..10_000).contains(&light_ink),
            "expected light title text on dark background, got {light_ink} pixels"
        );
        // Orange disc and teal stripe, in different print bands, in BGRA order.
        let orange = at(490, 450);
        assert!(orange[2] > 200 && orange[0] < 150, "{orange:?}");
        let teal = at(120, 550);
        assert!(teal[0] > 110 && teal[1] > 100 && teal[2] < 70, "{teal:?}");
    }

    #[test]
    fn banded_print_to_memory_dc_renders_nonwhite_pixels_with_zero_gdi_leaks() {
        let tree = test_box_tree("report-card", "200", "200", "#108020FF");

        let snapshot = snapshot_wire_subtree(
            &tree,
            1,
            &SceneTokens::default_light(),
            (200.0, 200.0),
            None,
        );
        // Simulate a 300-DPI printable bitmap (300x300 px) with 64-px bands so
        // multiple strips run through `paint_scene_to_printer_dc`.
        let metrics = PrinterMetrics {
            dpi_x: 300,
            dpi_y: 300,
            physical_width_px: 300,
            physical_height_px: 300,
            printable_width_px: 300,
            printable_height_px: 300,
            physical_offset_x_px: 0,
            physical_offset_y_px: 0,
        };
        let layout = compute_page_layout(
            &metrics,
            (200.0, 200.0),
            Orientation::Portrait,
            MarginsDip::uniform(0.0),
            ScaleMode::FitToPage,
            PrintQuality::Standard,
        )
        .unwrap();

        let gdi_before = unsafe { GetGuiResources(GetCurrentProcess(), GR_GDIOBJECTS) };
        for _ in 0..16 {
            let bmi = BITMAPINFO {
                bmiHeader: BITMAPINFOHEADER {
                    biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
                    biWidth: 300,
                    biHeight: -300,
                    biPlanes: 1,
                    biBitCount: 32,
                    biCompression: BI_RGB,
                    ..BITMAPINFOHEADER::default()
                },
                bmiColors: Default::default(),
            };
            let mut bits: *mut std::ffi::c_void = null_mut();
            // SAFETY: Creates a memory DC + top-down 32bpp DIBSection, blits
            // banded print output into it, inspects pixels, and frees all GDI handles.
            unsafe {
                let hdc = CreateCompatibleDC(null_mut());
                assert!(!hdc.is_null());
                let hbm = CreateDIBSection(hdc, &bmi, DIB_RGB_COLORS, &mut bits, null_mut(), 0);
                assert!(!hbm.is_null() && !bits.is_null());
                let old = SelectObject(hdc, hbm);

                let (mut scene, wrapper) = materialize_scene(&snapshot).unwrap();
                let ok = paint_scene_to_printer_dc(
                    hdc,
                    &mut scene,
                    wrapper,
                    snapshot.content_size_dip,
                    &layout,
                    64,
                    || false,
                )
                .unwrap();
                assert!(ok);

                let slice = std::slice::from_raw_parts(bits.cast::<u8>(), 300 * 300 * 4);
                let center = (150 * 300 + 150) * 4;
                // Green fill `#108020` -> BGRA `[0x20, 0x80, 0x10, _]`.
                assert_eq!(slice[center], 0x20);
                assert_eq!(slice[center + 1], 0x80);
                assert_eq!(slice[center + 2], 0x10);

                SelectObject(hdc, old);
                crate::native::delete_object(hbm);
                DeleteDC(hdc);
            }
        }
        let gdi_after = unsafe { GetGuiResources(GetCurrentProcess(), GR_GDIOBJECTS) };
        assert!(
            gdi_after.saturating_sub(gdi_before) < 16,
            "GDI object leak in print path: before={gdi_before} after={gdi_after}"
        );
    }

    #[test]
    fn spec_printer_renders_pixels_and_respects_page_ranges() {
        let tree = test_box_tree("chart", "100", "100", "#FF0000FF");

        let req = PrintRequest {
            options: PrintOptions {
                doc_name: "Quarterly".to_owned(),
                orientation: Orientation::Portrait,
                scale: ScaleMode::FitToPage,
                quality: PrintQuality::Draft,
                margins: MarginsDip::uniform(18.0),
                theme: ThemeMode::LightPaper,
            },
            pages: vec![PageSpec::SceneRef("chart".to_owned())],
            single_scene: true,
            dialog: DialogMode::NativePreview,
        };
        let job = prepare_print_job(
            req,
            &tree,
            &SceneTokens::default_dark(),
            (100.0, 100.0),
            None,
        )
        .expect("valid target");
        let mut printer = SpecPrinter::default();
        printer.stub(StubPrintOutcome::Ok {
            copies: 2,
            page_range: None,
            dpi: 96,
        });
        let answer = printer.run(job);
        assert_eq!(answer, ok_answer(1, 2));
        let recorded = printer.last_job().expect("recorded job");
        assert_eq!(recorded.doc_name, "Quarterly");
        assert_eq!(recorded.pages.len(), 1);
        let page = &recorded.pages[0];
        let cx = page.width / 2;
        let cy = page.height / 2;
        let idx = (cy as usize * page.width as usize + cx as usize) * 4;
        // Red fill `#FF0000` -> BGRA `[0x00, 0x00, 0xFF, 0xFF]`.
        assert_eq!(&page.bgra[idx..idx + 4], &[0x00, 0x00, 0xFF, 0xFF]);
        // Top-left corner outside centered square is white paper `#FFFFFF`.
        assert_eq!(&page.bgra[0..4], &[0xFF, 0xFF, 0xFF, 0xFF]);
    }

    fn encode_test_header(doc_name: &str) -> Vec<u8> {
        let mut buf = Vec::new();
        buf.extend_from_slice(&(doc_name.len() as u32).to_le_bytes());
        buf.extend_from_slice(doc_name.as_bytes());
        buf.push(1); // Landscape
        buf.push(0); // FitToPage
        buf.push(1); // Standard
        for m in [36u32, 36, 36, 36] {
            buf.extend_from_slice(&m.to_le_bytes());
        }
        buf.push(0); // LightPaper
        buf
    }

    #[test]
    fn wire_decoding_routes_direct_and_preview_kinds_identically() {
        let mut scene_bytes = encode_test_header("Chart");
        scene_bytes.extend_from_slice(&5u32.to_le_bytes());
        scene_bytes.extend_from_slice(b"chart");

        let direct_scene = decode_print_request(KIND_SCENE, &scene_bytes).expect("216");
        let preview_scene = decode_print_request(KIND_PREVIEW_SCENE, &scene_bytes).expect("218");
        assert_eq!(direct_scene.dialog, DialogMode::DirectDialog);
        assert_eq!(preview_scene.dialog, DialogMode::NativePreview);
        assert!(direct_scene.single_scene && preview_scene.single_scene);
        assert_eq!(direct_scene.options.doc_name, "Chart");
        assert_eq!(preview_scene.options.orientation, Orientation::Landscape);

        let mut pages_bytes = encode_test_header("Report");
        pages_bytes.extend_from_slice(&2u32.to_le_bytes());
        pages_bytes.push(0); // SceneRef
        pages_bytes.extend_from_slice(&2u32.to_le_bytes());
        pages_bytes.extend_from_slice(b"p1");
        pages_bytes.push(1); // RasterRgba
        pages_bytes.extend_from_slice(&1u32.to_le_bytes());
        pages_bytes.extend_from_slice(&1u32.to_le_bytes());
        pages_bytes.extend_from_slice(&4u32.to_le_bytes());
        pages_bytes.extend_from_slice(&[0x10, 0x20, 0x30, 0xFF]);

        let direct_pages = decode_print_request(KIND_PAGES, &pages_bytes).expect("217");
        let preview_pages = decode_print_request(KIND_PREVIEW_PAGES, &pages_bytes).expect("219");
        assert_eq!(direct_pages.dialog, DialogMode::DirectDialog);
        assert_eq!(preview_pages.dialog, DialogMode::NativePreview);
        assert!(!direct_pages.single_scene && !preview_pages.single_scene);
        assert_eq!(direct_pages.pages.len(), 2);
        assert_eq!(preview_pages.pages.len(), 2);
        assert!(is_print_service_kind(216));
        assert!(is_print_service_kind(217));
        assert!(is_print_service_kind(218));
        assert!(is_print_service_kind(219));
        assert!(!is_print_service_kind(220));
    }

    #[test]
    fn spec_printer_handles_preview_multi_page_requests_deterministically() {
        let tree = test_box_tree("p1", "120", "80", "#0040C0FF");
        let mut pages_bytes = encode_test_header("Analytics Report");
        pages_bytes.extend_from_slice(&2u32.to_le_bytes());
        pages_bytes.push(0); // SceneRef("p1")
        pages_bytes.extend_from_slice(&2u32.to_le_bytes());
        pages_bytes.extend_from_slice(b"p1");
        pages_bytes.push(1); // RasterRgba 2x2
        pages_bytes.extend_from_slice(&2u32.to_le_bytes());
        pages_bytes.extend_from_slice(&2u32.to_le_bytes());
        pages_bytes.extend_from_slice(&16u32.to_le_bytes());
        pages_bytes.extend_from_slice(&[0x20, 0x90, 0x40, 0xFF].repeat(4));

        let req = decode_print_request(KIND_PREVIEW_PAGES, &pages_bytes).expect("219");
        assert_eq!(req.dialog, DialogMode::NativePreview);
        let job = prepare_print_job(
            req,
            &tree,
            &SceneTokens::default_light(),
            (120.0, 80.0),
            None,
        )
        .expect("prepared preview pages");
        assert_eq!(job.dialog, DialogMode::NativePreview);

        let mut printer = SpecPrinter::default();
        printer.stub(StubPrintOutcome::Ok {
            copies: 1,
            page_range: Some("1-2".to_owned()),
            dpi: 96,
        });
        let answer = printer.run(job);
        assert_eq!(answer, ok_answer(2, 1));
        let recorded = printer.last_job().expect("recorded multi-page job");
        assert_eq!(recorded.doc_name, "Analytics Report");
        assert_eq!(recorded.pages_printed, 2);
        assert_eq!(recorded.pages.len(), 2);
    }
}
