//! Execute a checked spec on the app's own UI thread.

use super::{APP, App, FAILURE, SpecSurface, last_error, mount};
use crate::Result;
use crate::capture::{self, Recorder};
use crate::civil::{Kind as CivilKind, Value as CivilValue};
use crate::controls::progress::Progress;
use crate::effects::SpecOptions;
use crate::spec::plan::{
    Locator, MAX_PLAN_BYTES, Mode, PROTOCOL, Plan, SizesSpec, SpecRuleDef, Step,
    format_growth_expectation, valid_file_name,
};
use crate::surface_input::Phase;
use crate::surfaces::{OwnedWindow, SurfaceRegistry};
use crate::wire::{Key, Kind};
use std::cell::RefCell;
use std::collections::BTreeMap;
use std::fmt::Debug;
use std::fs::File;
use std::io::Read;
use std::path::{Component, Path, PathBuf};
use std::rc::Rc;
use std::str::FromStr;
use std::time::{Duration, Instant};
use windows_sys::Win32::Foundation::{HWND, RECT};
use windows_sys::Win32::Graphics::Gdi::UpdateWindow;
use windows_sys::Win32::UI::Controls::{WM_MOUSEHOVER, WM_MOUSELEAVE};
use windows_sys::Win32::UI::HiDpi::{AdjustWindowRectExForDpi, GetDpiForWindow};
use windows_sys::Win32::UI::WindowsAndMessaging::*;

const SAMPLE_RATE: u32 = 10;
const WORK_LIMIT: Duration = Duration::from_secs(30);
const EXIT_LIMIT: Duration = Duration::from_secs(5);

pub(super) fn run(window: OwnedWindow, plan_path: &Path) -> Result<()> {
    let mut text = String::new();
    File::open(plan_path)
        .and_then(|file| file.take(MAX_PLAN_BYTES + 1).read_to_string(&mut text))
        .map_err(|err| format!("cannot read spec plan: {err}"))?;
    let plan = Plan::read(&text)?;
    let output = read_path("ROC_WINDOWS_SPEC_OUT")?;
    let workspace = plan_path
        .parent()
        .ok_or("spec plan needs a parent directory")?;
    let SetupConfig {
        options,
        size,
        io,
        spec_source,
        rules,
    } = read_setup(&plan, workspace, &output)?;
    crate::spec::io::install(io)?;
    let failure_picture =
        std::env::var("ROC_WINDOWS_SPEC_FAILURE_SCREENSHOT").is_ok_and(|value| value == "1");
    let recording = std::env::var("ROC_WINDOWS_SPEC_RECORD").unwrap_or_default();
    let verify = match std::env::var("ROC_WINDOWS_SPEC_VERIFY").as_deref() {
        Ok("fresh") => true,
        Ok("") | Err(_) => false,
        Ok(other) => {
            return Err(format!(
                "unknown ROC_WINDOWS_SPEC_VERIFY mode {other:?}; use fresh"
            ));
        }
    };
    let mut capture = Capture::new(&recording, &plan.mode, output)?;
    if crate::observe::on() {
        for rule in &rules {
            crate::observe::emit(crate::observe::Record::SpecRule(crate::observe::SpecRule {
                rule: rule.rule.clone(),
                place: rule.place.clone(),
                measure: rule.measure.clone(),
                most_bits: rule.most.to_bits(),
                fix: rule.fix.clone(),
            }));
        }
    }
    capture.ledger.spec = spec_source
        .as_ref()
        .map(|(file, _)| file.clone())
        .or_else(|| {
            std::env::var("ROC_WINDOWS_SPEC_FILE")
                .ok()
                .filter(|file| !file.is_empty())
        })
        .unwrap_or_else(|| plan.name.to_owned());
    capture.ledger.test = spec_source
        .map(|(_, test)| test)
        .unwrap_or_else(|| plan.name.to_owned());
    hide_initial_scrollbar(window.0);
    size_window(window.0, size)?;
    mount(window, Some(options))?;
    let visible = plan.mode == Mode::Demo
        || failure_picture
        || plan.steps.iter().any(|step| step.command == "screenshot");
    let mut windows = Windows::new(size, visible);
    windows.refresh()?;
    crate::work::begin_tracing();

    let started = Instant::now();
    if let Some(window) = windows.recording_window() {
        capture.checkpoint(window, started, 0)?;
    }
    let mut steps = plan
        .steps
        .iter()
        .filter(|step| !step.command.starts_with("setup-"))
        .peekable();
    let mut index = 0;
    let mut measuring = false;
    while let Some(step) = steps.next() {
        index += 1;
        // The close request in the preceding step can post WM_QUIT before
        // the explicit terminal assertion runs.
        windows.expect_exit = step.command == "expect-exit"
            || steps
                .peek()
                .is_some_and(|next| next.command == "expect-exit");
        // An expect-work step reads the work done since the previous
        // step began: its input, sync and the pump that followed. An
        // await-work right after another step extends that step, so the
        // reading covers the input and all the work it started, however
        // worker timing splits it between the two steps.
        let is_expectation = matches!(step.command, "expect-work" | "expect-growth");
        let extends = step.command == "await-work" && measuring;
        if !is_expectation && !extends {
            crate::work::mark();
            capture.ledger.mark(step);
        }
        measuring = !is_expectation;
        let result = perform(&mut windows, step, &mut capture, started)
            .and_then(|()| pump(&mut windows, &mut capture, started))
            .and_then(|()| crate::spec::io::check_failure())
            .and_then(|()| match verify {
                true => {
                    let spans = crate::work::Spans::now();
                    let verified = verify_fresh(&windows);
                    capture.ledger.exclude(spans);
                    verified
                }
                false => Ok(()),
            })
            .and_then(|()| match windows.recording_window() {
                Some(window) => capture.checkpoint(window, started, index),
                None => Ok(()),
            });
        if let Err(problem) = result {
            if failure_picture && let Some(window) = windows.failure_window(step) {
                let path = capture.output.join("failure.png");
                match capture::screenshot(window, &path) {
                    Ok(()) => eprintln!("Failure screenshot: {}", path.display()),
                    Err(error) => eprintln!("could not take failure screenshot: {error}"),
                }
            }
            return Err(step.problem(problem));
        }
    }
    crate::spec::io::check_failure()?;
    if crate::spec::io::recording_requested() {
        let out = capture.output.join("fixtures");
        let (written, unused) = crate::spec::io::with(|io| io.write_recordings(&out))
            .unwrap_or(Ok(Default::default()))?;
        for path in written {
            println!("recorded {path}");
        }
        for path in unused {
            println!("not run {path}");
        }
    }
    capture.finish(started.elapsed())?;
    println!("PASS {}", plan.name);
    println!("{PROTOCOL} done");
    Ok(())
}

fn read_path(var: &str) -> Result<PathBuf> {
    std::env::var_os(var)
        .map(PathBuf::from)
        .filter(|path| path.is_absolute())
        .ok_or_else(|| format!("{var} must be an absolute path"))
}

struct SetupConfig {
    options: SpecOptions,
    size: (i32, i32),
    io: crate::spec::io::SpecIo,
    spec_source: Option<(String, String)>,
    rules: Vec<SpecRuleDef>,
}

fn read_setup(plan: &Plan<'_>, workspace: &Path, output: &Path) -> Result<SetupConfig> {
    let demo = plan.mode == Mode::Demo;
    let mut io = crate::spec::io::SpecIo::new(crate::spec::io::recording_requested());
    io.allow_recording(crate::spec::io::recording_allowed_hosts());
    let mut options = SpecOptions {
        storage: workspace.join("storage"),
        output: output.to_owned(),
        local: Vec::new(),
        session: Vec::new(),
        env: Vec::new(),
        initial_time: 0,
        live_time: demo,
        live_http: demo,
        live_entropy: demo,
        regional: crate::spec::regional::Regional::default(),
        machine_id: None,
        worker_limit: 32,
        launch_url: None,
        launch_files: Vec::new(),
    };
    let mut size = (640, 520);
    let mut spec_source: Option<(String, String)> = None;
    let mut rules: Vec<SpecRuleDef> = Vec::new();
    for step in plan
        .steps
        .iter()
        .take_while(|step| step.command.starts_with("setup-"))
    {
        let parse = |problem| step.problem(problem);
        if io
            .setup(step.command, &step.args, read_io_fixture)
            .map_err(parse)?
        {
            continue;
        }
        if let Some(rule) = SpecRuleDef::from_setup(step.command, &step.args).map_err(parse)? {
            rules.push(rule);
            continue;
        }
        match (step.command, step.args.as_slice()) {
            ("setup-spec-source", [file, test_name]) => {
                spec_source = Some(((*file).to_owned(), (*test_name).to_owned()));
            }
            ("setup-size", [key, value]) => {
                if key.is_empty() || value.parse::<u64>().is_err() {
                    return Err(step.problem("setup-size expects a key and numeric size"));
                }
                options.local.push(((*key).into(), (*value).into()));
            }
            ("setup-sizes", args) => {
                let parsed = SizesSpec::parse(args).map_err(parse)?;
                options
                    .local
                    .push((parsed.key.into(), parsed.small.to_string()));
            }
            ("setup-initial-time", [value]) => {
                options.initial_time = number(value).map_err(parse)?
            }
            ("setup-live-effects", []) => {
                options.live_time = true;
                options.live_http = true;
                options.live_entropy = true;
            }
            ("setup-live-effects", ["time"]) => options.live_time = true,
            ("setup-live-effects", ["http"]) => options.live_http = true,
            ("setup-live-effects", ["entropy"]) => options.live_entropy = true,
            ("setup-regional-fixture", [path]) => {
                let bytes = read_regional_fixture(path).map_err(parse)?;
                let text = std::str::from_utf8(&bytes)
                    .map_err(|_| step.problem("expected a UTF-8 regional fixture"))?;
                options.regional = crate::spec::regional::Regional::read(text).map_err(parse)?;
            }
            ("setup-machine-id", [value]) => {
                if value.is_empty() {
                    return Err(step.problem("machine-id must not be empty"));
                }
                options.machine_id = Some((*value).into());
            }
            ("setup-local-storage", [key, value]) => {
                options.local.push(((*key).into(), (*value).into()))
            }
            ("setup-session-storage", [key, value]) => {
                options.session.push(((*key).into(), (*value).into()))
            }
            ("setup-env", [key, value]) => {
                if key.is_empty() || key.contains('=') || key.contains('\0') {
                    return Err(step.problem("env name must be nonempty and contain no '=' or NUL"));
                }
                options.env.push(((*key).into(), (*value).into()));
            }
            ("setup-launch-url", [url]) => {
                options.launch_url = Some((*url).to_owned());
            }
            ("setup-launch-file", [path]) => {
                let resolved = fixture_path(path).map_err(parse)?;
                options.launch_files.push(resolved);
            }
            ("setup-worker-pool", [count]) => {
                options.worker_limit = number(count).map_err(parse)?;
                if !(1..=32).contains(&options.worker_limit) {
                    return Err(step.problem("worker-pool needs a count from 1 through 32"));
                }
            }
            ("setup-window-size", [width, height]) => {
                size = (
                    number(width).map_err(parse)?,
                    number(height).map_err(parse)?,
                );
                if !(1..=4096).contains(&size.0) || !(1..=4096).contains(&size.1) {
                    return Err(step.problem("window dimensions must be from 1 through 4096"));
                }
            }
            _ => return Err(step.problem("unknown setup or invalid arguments")),
        }
    }
    Ok(SetupConfig {
        options,
        size,
        io,
        spec_source,
        rules,
    })
}

/// A new WS_VSCROLL window shows its scrollbar until a range is set. Give
/// the unmounted spec window an empty range, so its first layout sees the
/// size the spec asked for and shows the scrollbar only if content
/// overflows.
fn hide_initial_scrollbar(window: HWND) {
    let empty = SCROLLINFO {
        cbSize: std::mem::size_of::<SCROLLINFO>() as u32,
        fMask: SIF_RANGE | SIF_PAGE | SIF_POS,
        ..SCROLLINFO::default()
    };
    crate::native::set_scroll_info(window, SB_VERT, &empty, false);
}

fn size_window(window: HWND, (width, height): (i32, i32)) -> Result<()> {
    // Size the frame from the window's style, leaving out the standard
    // vertical scrollbar. Measuring the live frame would count the
    // scrollbar whenever it happened to be showing, and the client area
    // would widen as soon as a later layout hid it.
    // SAFETY: The HWND is owned by the UI thread and the rectangle is writable.
    unsafe {
        let dpi = GetDpiForWindow(window).max(96);
        let dip = |value: i32| ((i64::from(value) * i64::from(dpi) + 48) / 96) as i32;
        let mut frame = RECT {
            left: 0,
            top: 0,
            right: dip(width),
            bottom: dip(height),
        };
        let style = GetWindowLongPtrW(window, GWL_STYLE) as u32;
        let extended = GetWindowLongPtrW(window, GWL_EXSTYLE) as u32;
        if AdjustWindowRectExForDpi(&mut frame, style & !WS_VSCROLL, 0, extended, dpi) == 0 {
            return Err(last_error("measure the spec window frame"));
        }
        if !crate::native::set_window_pos(
            window,
            std::ptr::null_mut(),
            0,
            0,
            frame.right - frame.left,
            frame.bottom - frame.top,
            SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE,
        ) {
            return Err(last_error("size the spec window"));
        }
    }
    Ok(())
}

/// `ROC_WINDOWS_SPEC_VERIFY=fresh`: mount the app's current tree fresh in
/// hidden twin windows and require the same native state as the windows
/// the spec has been syncing incrementally. Its work is left out of the
/// step's `expect-work` counts.
fn verify_fresh(windows: &Windows) -> Result<()> {
    if windows.exited {
        return Ok(());
    }
    let start = crate::work::Work::now();
    // The twin creates and deletes only its own fonts. Keep the synced
    // window's text measurements, which the font epoch would discard.
    let epoch = crate::native::font_epoch();
    let result = with_app(|app| {
        let window = crate::window::create_window("verify")?;
        let mut twin =
            SurfaceRegistry::new(window, "verify".into(), true, app.display_settings.read());
        twin.sync(&app.tree)?;
        // Client size and decoded images come from outside the tree.
        let surfaces = app.surface.all();
        for surface in &surfaces {
            if let (Some(source), Some(target)) =
                (app.surface.at(surface.id), twin.at_mut(surface.id))
            {
                for (key, _) in app.tree.nodes() {
                    if let Some(pixels) = source.raster(key) {
                        target.set_raster(key, Some(pixels));
                    }
                }
            }
        }
        // A scroll bar that appears or goes changes the frame, so size and
        // re-sync until the client areas agree.
        for _ in 0..3 {
            let mut resized = false;
            for surface in surfaces.iter().filter(|surface| !surface.is_dialog) {
                if let Some(fresh) = twin.handle(surface.id)
                    && match_client(fresh, surface.handle)?
                {
                    resized = true;
                    if let Some(target) = twin.at_mut(surface.id) {
                        target.resize(&app.tree)?;
                    }
                }
            }
            twin.sync(&app.tree)?;
            if !resized {
                break;
            }
        }
        let mut problems = Vec::new();
        for surface in &surfaces {
            match (app.surface.at(surface.id), twin.at(surface.id)) {
                (Some(incremental), Some(fresh)) => {
                    let lines = incremental.verify_matches(fresh, &app.tree);
                    problems.extend(
                        lines
                            .into_iter()
                            .map(|line| format!("window {}: {line}", surface.id)),
                    );
                }
                _ => problems.push(format!("window {} does not mount fresh", surface.id)),
            }
        }
        if twin.all().len() != surfaces.len() {
            problems.push(format!(
                "{} windows mount fresh but {} are open",
                twin.all().len(),
                surfaces.len()
            ));
        }
        twin.shutdown();
        Ok(problems)
    });
    crate::work::exclude_since(start);
    crate::native::restore_font_epoch(epoch);
    let problems = result?;
    if problems.is_empty() {
        Ok(())
    } else {
        Err(format!(
            "ROC_WINDOWS_SPEC_VERIFY=fresh: the synced window differs from a fresh mount of the same tree:\n  {}",
            problems.join("\n  ")
        ))
    }
}

/// Give `window` the client size of `like`, saying whether it had to.
fn match_client(window: HWND, like: HWND) -> Result<bool> {
    // SAFETY: Both HWNDs are live on the UI thread and the rects are writable.
    unsafe {
        let (mut outer, mut client, mut target) =
            (RECT::default(), RECT::default(), RECT::default());
        if GetWindowRect(window, &mut outer) == 0
            || GetClientRect(window, &mut client) == 0
            || GetClientRect(like, &mut target) == 0
        {
            return Err(last_error("measure the verify window"));
        }
        if (client.right, client.bottom) == (target.right, target.bottom) {
            return Ok(false);
        }
        let width = outer.right - outer.left - client.right + target.right;
        let height = outer.bottom - outer.top - client.bottom + target.bottom;
        if !crate::native::set_window_pos(
            window,
            std::ptr::null_mut(),
            0,
            0,
            width,
            height,
            SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE,
        ) {
            return Err(last_error("size the verify window"));
        }
    }
    Ok(true)
}

fn with_app<T>(run: impl FnOnce(&mut App) -> Result<T>) -> Result<T> {
    APP.with(|slot| {
        run(slot
            .borrow_mut()
            .as_mut()
            .ok_or("spec app stopped before completion")?)
    })
}

struct Windows {
    size: (i32, i32),
    visible: bool,
    mounted: BTreeMap<Key, HWND>,
    first: Option<(Key, HWND)>,
    default: Option<HWND>,
    expect_exit: bool,
    exited: bool,
}

impl Windows {
    fn new(size: (i32, i32), visible: bool) -> Self {
        Self {
            size,
            visible,
            mounted: BTreeMap::new(),
            first: None,
            default: None,
            expect_exit: false,
            exited: false,
        }
    }

    fn refresh(&mut self) -> Result<()> {
        let surfaces = with_app(|app| Ok(app.spec_surfaces()))?;
        let first = surfaces.iter().find(|surface| !surface.is_dialog);
        self.default = first.map(|surface| surface.handle);
        if self.first.is_none() {
            self.first = first.map(|surface| (surface.id, surface.handle));
        }

        let mut mounted = BTreeMap::new();
        for surface in surfaces {
            let handle = surface.handle;
            if self.mounted.get(&surface.id) != Some(&handle) {
                if !surface.is_dialog {
                    let (w, h) = with_app(|app| {
                        Ok(app
                            .surface
                            .bounds(surface.id)
                            .clamp_dip(self.size.0 as u32, self.size.1 as u32))
                    })?;
                    size_window(handle, (w as i32, h as i32))?;
                }
                if self.visible {
                    // Showing a window can synchronously send its window
                    // procedure a message. No App borrow is held here.
                    unsafe {
                        ShowWindow(handle, SW_SHOWNOACTIVATE);
                        UpdateWindow(handle);
                    }
                }
            }
            mounted.insert(surface.id, handle);
        }
        self.mounted = mounted;
        Ok(())
    }

    fn recording_window(&self) -> Option<HWND> {
        let (id, handle) = self.first?;
        // Automatic recordings keep their original window and frame size.
        (!self.exited && self.mounted.get(&id) == Some(&handle)).then_some(handle)
    }

    fn failure_window(&self, step: &Step<'_>) -> Option<HWND> {
        if self.exited {
            return None;
        }
        let scoped = Locator::read(&step.args).ok().and_then(|(locator, _)| {
            if !locator.names_surface() {
                return None;
            }
            with_app(|app| app.one_surface(&locator).map(|surface| surface.handle)).ok()
        });
        scoped.or(self.default).filter(|&window| {
            // SAFETY: IsWindow accepts a possibly destroyed HWND.
            (unsafe { IsWindow(window) }) != 0
        })
    }

    fn messages(&mut self) -> Result<()> {
        let mut message = MSG::default();
        // SAFETY: We are on the UI thread with an initialized message record.
        unsafe {
            while PeekMessageW(&mut message, std::ptr::null_mut(), 0, 0, PM_REMOVE) != 0 {
                if message.message == WM_QUIT {
                    if let Some(error) = FAILURE.with(|slot| slot.borrow_mut().take()) {
                        return Err(error);
                    }
                    if message.wParam != 0 {
                        return Err(format!("application exited with status {}", message.wParam));
                    }
                    if !self.expect_exit || !with_app(|app| Ok(app.exited()))? {
                        return Err("spec window closed before completion".into());
                    }
                    self.exited = true;
                    return Ok(());
                }
                // Spec steps deliver input directly. Keep system and app
                // messages flowing without applying queued desktop input.
                if !desktop_input(message.message) {
                    let _paint = (message.message == WM_PAINT).then(|| {
                        (
                            crate::work::paint(message.hwnd as usize),
                            crate::work::span(crate::work::Span::Paint),
                        )
                    });
                    DispatchMessageW(&message);
                }
            }
        }
        Ok(())
    }
}

/// Real keyboard, mouse, pen, touch and raw input, client or non-client.
/// A spec run drops it so a person using the machine can't steer a test.
fn desktop_input(message: u32) -> bool {
    /// `WM_NCPOINTERUPDATE..=WM_NCPOINTERUP`.
    const WM_NCPOINTER: std::ops::RangeInclusive<u32> = 0x0241..=0x0243;
    super::turn_executor::is_client_input(message)
        || WM_NCPOINTER.contains(&message)
        || matches!(
            message,
            WM_NCMOUSEMOVE
                ..=WM_NCXBUTTONDBLCLK
                    | WM_MOUSEHOVER
                    | WM_MOUSELEAVE
                    | WM_NCMOUSEHOVER
                    | WM_NCMOUSELEAVE
        )
}

/// Wait for the next message, such as the wake-up an effect thread posts
/// when it finishes, for at most 10 ms. A fixed sleep made every step that
/// waits on work at least 10 ms slower and hid how soon answers arrive.
fn settle() {
    // SAFETY: No handles are passed; this only waits on the thread's queue.
    unsafe {
        MsgWaitForMultipleObjectsEx(0, std::ptr::null(), 10, QS_ALLINPUT, MWMO_INPUTAVAILABLE)
    };
}

fn pump(windows: &mut Windows, capture: &mut Capture, started: Instant) -> Result<()> {
    if windows.exited {
        return Ok(());
    }
    windows.messages()?;
    if !windows.exited {
        with_app(App::poll)?;
        windows.messages()?;
    }
    if !windows.exited {
        windows.refresh()?;
        if let Some(window) = windows.recording_window() {
            capture.sample(window, started)?;
        }
    }
    Ok(())
}

fn perform(
    windows: &mut Windows,
    step: &Step<'_>,
    capture: &mut Capture,
    started: Instant,
) -> Result<()> {
    match (step.command, step.args.as_slice()) {
        ("wait", [value]) => {
            let duration = Duration::from_millis(number(value)?);
            if duration > capture::MAX_RECORDING_DURATION {
                return Err("wait exceeds 60 seconds".into());
            }
            let begin = Instant::now();
            while begin.elapsed() < duration && !windows.exited {
                pump(windows, capture, started)?;
                settle();
            }
            Ok(())
        }
        ("await-work", []) => {
            let begin = Instant::now();
            loop {
                pump(windows, capture, started)?;
                if windows.exited {
                    return Ok(());
                }
                if with_app(|app| Ok(app.work_done()))? {
                    // The worker publishes its answer before lowering running;
                    // this drain catches racing completions and follow-up work.
                    pump(windows, capture, started)?;
                    if windows.exited || with_app(|app| Ok(app.work_done()))? {
                        return Ok(());
                    }
                }
                if begin.elapsed() >= WORK_LIMIT {
                    return Err("work did not finish within 30 seconds".into());
                }
                settle();
            }
        }
        ("expect-exit", []) => {
            let begin = Instant::now();
            while !windows.exited {
                pump(windows, capture, started)?;
                if windows.exited {
                    break;
                }
                if begin.elapsed() >= EXIT_LIMIT {
                    return Err("the application did not exit within five seconds".into());
                }
                settle();
            }
            Ok(())
        }
        ("expect-work", triples) => {
            // Let the previous step's work settle before reading it. Images
            // and buffers the step queued count as its work, so wait for
            // them: when the worker finishes is timing, what it does is not.
            pump(windows, capture, started)?;
            let begin = Instant::now();
            while !windows.exited
                && !with_app(|app| Ok(app.rasters.ready() && app.buffers.ready()))?
                && begin.elapsed() < WORK_LIMIT
            {
                settle();
                pump(windows, capture, started)?;
            }
            let work = crate::work::since_mark();
            let checked = crate::work::check(&work, triples);
            // While the observatory records, each measured step is a
            // spec_steps row. See docs/spec-runner.adoc#work-report.
            if crate::observe::on() {
                capture.ledger.record(&work, triples, checked.is_ok());
            }
            checked
        }
        ("expect-growth", args) => {
            pump(windows, capture, started)?;
            let begin = Instant::now();
            while !windows.exited
                && !with_app(|app| Ok(app.rasters.ready() && app.buffers.ready()))?
                && begin.elapsed() < WORK_LIMIT
            {
                settle();
                pump(windows, capture, started)?;
            }
            let expectation = format_growth_expectation(args)?;
            let work = crate::work::since_mark();
            if crate::observe::on() {
                capture.ledger.record(&work, &[expectation.as_str()], true);
            }
            Ok(())
        }
        ("screenshot", [stem]) => {
            capture.screenshot(windows.default.ok_or("no live window to capture")?, stem)
        }
        ("screenshot", _) => {
            let (locator, args) = Locator::read(&step.args)?;
            let [stem] = args else {
                return Err("screenshot needs a surface and filename stem".into());
            };
            let surface = with_app(|app| app.one_surface(&locator))?;
            capture.screenshot(surface.handle, stem)
        }
        _ => with_app(|app| app.spec_step(step)),
    }
}

struct Capture {
    output: PathBuf,
    recorder: Option<Recorder>,
    png_sequence: bool,
    ledger: Ledger,
}

/// What a spec_steps row needs beyond the counters: the step being
/// measured, and the clock, handles and spans as that step began.
struct Ledger {
    spec: String,
    test: String,
    /// Line, column, command and arguments of the step since the mark.
    step: Option<(usize, usize, String, Vec<String>)>,
    start: u64,
    handles: (u32, u32),
    spans: crate::work::Spans,
    /// Spans the verify mode spent since the mark.
    excluded: crate::work::Spans,
}

impl Ledger {
    fn new() -> Self {
        Self {
            spec: String::new(),
            test: String::new(),
            step: None,
            // The mount's row counts from before the app started.
            start: crate::work::ticks(),
            handles: crate::native::gui_handles(),
            spans: crate::work::Spans::default(),
            excluded: crate::work::Spans::default(),
        }
    }

    fn mark(&mut self, step: &Step<'_>) {
        self.step = Some((
            step.line,
            step.column,
            step.command.to_owned(),
            step.args.iter().map(|arg| (*arg).to_owned()).collect(),
        ));
        self.start = crate::work::ticks();
        self.handles = crate::native::gui_handles();
        self.spans = crate::work::Spans::now();
        self.excluded = crate::work::Spans::default();
    }

    fn exclude(&mut self, start: crate::work::Spans) {
        self.excluded = self.excluded.plus(&crate::work::Spans::since(start));
    }

    /// Record the measured step's work as a spec_steps row. A probe
    /// before any other step measures the mount, as line 0.
    fn record(&self, work: &crate::work::Work, triples: &[&str], passed: bool) {
        use crate::work::{Op, Span};
        let spans = crate::work::Spans::since(self.spans).minus(&self.excluded);
        let (gdi, user) = crate::native::gui_handles();
        let (line, column, step, args) = match &self.step {
            Some((line, column, name, args)) => (*line, *column, name.as_str(), args.clone()),
            None => (0, 0, "mount", Vec::new()),
        };
        crate::observe::emit(crate::observe::Record::SpecStep(Box::new(
            crate::observe::SpecStep {
                spec: self.spec.clone(),
                test: self.test.clone(),
                step: step.to_owned(),
                args,
                line: line as u32,
                column: column as u32,
                start: self.start,
                end: crate::work::ticks(),
                work: Op::ALL
                    .iter()
                    .map(|&op| (op, work.get(op)))
                    .filter(|&(_, count)| count != 0)
                    .collect(),
                spans: Span::ALL
                    .iter()
                    .map(|&span| (span, spans.ticks(span), spans.calls(span)))
                    .filter(|&(_, _, calls)| calls != 0)
                    .collect(),
                gdi_before: self.handles.0,
                gdi_after: gdi,
                user_before: self.handles.1,
                user_after: user,
                peak_working_set: crate::native::peak_working_set(),
                expectation: triples.join(" "),
                passed,
            },
        )));
    }
}

impl Capture {
    fn new(format: &str, mode: &Mode, output: PathBuf) -> Result<Self> {
        let (recorder, png_sequence) = match (format, mode) {
            ("", _) => (None, false),
            ("gif", Mode::Demo) => (
                Some(Recorder::new(&output.join("demo.gif"), SAMPLE_RATE)?),
                false,
            ),
            ("png", Mode::Demo) => (None, true),
            _ => return Err("recording requires a demo and gif or png output".into()),
        };
        Ok(Self {
            output,
            recorder,
            png_sequence,
            ledger: Ledger::new(),
        })
    }

    fn sample(&mut self, window: HWND, started: Instant) -> Result<()> {
        if let Some(recorder) = &mut self.recorder {
            recorder.record_sample(window, started.elapsed())?;
        }
        Ok(())
    }

    fn checkpoint(&mut self, window: HWND, started: Instant, index: usize) -> Result<()> {
        if self.png_sequence {
            if index > 600 {
                return Err("PNG recording exceeds 600 steps".into());
            }
            capture::screenshot(window, &self.output.join(format!("frame-{index:04}.png")))?;
        }
        self.sample(window, started)
    }

    fn screenshot(&self, window: HWND, stem: &str) -> Result<()> {
        if !valid_file_name(stem) {
            return Err("screenshot needs an ordinary filename stem".into());
        }
        flush_screenshot_transitions(window)?;
        capture::screenshot(window, &self.output.join(format!("{stem}.png")))
    }

    fn finish(self, elapsed: Duration) -> Result<()> {
        if let Some(recorder) = self.recorder {
            recorder.finish(elapsed)?;
        }
        Ok(())
    }
}

impl App {
    pub(super) fn spec_step(&mut self, step: &Step<'_>) -> Result<()> {
        match (step.command, step.args.as_slice()) {
            ("files", _) => self.spec_files(&step.args),
            ("drop-files-outside", _) => {
                let surface = self.default_spec_surface()?;
                self.prepare_surface(&surface, true)?;
                self.spec_drop(None, &step.args)
            }
            ("close-window" | "dismiss", _) => {
                let (locator, args) = Locator::read(&step.args)?;
                if !args.is_empty() {
                    return Err("close gestures take one surface locator".into());
                }
                let surface = self.one_surface(&locator)?;
                if surface.is_dialog != (step.command == "dismiss") {
                    return Err("close-window needs a window and dismiss needs a dialog".into());
                }
                self.prepare_surface(&surface, true)?;
                if self.surface.at(surface.id).is_some() {
                    self.request_close(surface.id)
                } else if self.tree.event(surface.id, "overlay-dismiss").is_some() {
                    self.deliver_control_event(surface.id, "overlay-dismiss", "close".to_owned())
                } else {
                    self.deliver_control_event(surface.id, "close-request", String::new())
                }
            }
            ("expect-dialog", [title]) => {
                let locator = Locator {
                    dialog: Some(*title),
                    ..Locator::default()
                };
                self.one_surface(&locator).map(|_| ())
            }
            ("expect-dialog", _) => {
                let (locator, args) = Locator::read(&step.args)?;
                if !args.is_empty() || locator.dialog.is_none() || !locator.controls.is_empty() {
                    return Err("expect-dialog needs a dialog title or locator".into());
                }
                self.one_surface(&locator).map(|_| ())
            }
            ("tab" | "shift-tab", []) => self.spec_tab(step.command == "shift-tab"),
            ("resize-window", [width, height]) => {
                self.spec_resize_window(number(width)?, number(height)?)
            }
            ("move-window", [x, y]) => self.spec_move_window(number(x)?, number(y)?),
            ("set-window-mode", [mode]) => self.spec_set_window_mode(mode),
            ("tray-click", []) => self.spec_tray_event(crate::tray::TrayEventKind::Click),
            ("tray-double-click", []) => {
                self.spec_tray_event(crate::tray::TrayEventKind::DoubleClick)
            }
            ("tray-middle-click", []) => {
                self.spec_tray_event(crate::tray::TrayEventKind::MiddleClick)
            }
            ("tray-context-menu", []) => {
                self.spec_tray_event(crate::tray::TrayEventKind::ContextMenu)
            }
            ("tray-restart-explorer", []) => {
                let tray = self
                    .tray
                    .as_mut()
                    .ok_or("tray-restart-explorer requires Grants.tray")?;
                tray.inject_taskbar_created();
                self.poll()
            }
            ("expect-tray-tooltip", [want]) => {
                let tray = self
                    .tray
                    .as_ref()
                    .ok_or("expect-tray-tooltip requires Grants.tray")?;
                let got = tray.current_tooltip().unwrap_or_default();
                expect(got.as_str(), *want)
            }
            ("expect-window-hidden", []) => {
                if !self.surface.is_primary_hidden_to_tray() {
                    return Err("expected primary window to be hidden to tray".into());
                }
                Ok(())
            }
            ("expect-window-visible", []) => {
                if self.surface.is_primary_hidden_to_tray() {
                    return Err(
                        "expected primary window to be visible, but it is hidden to tray".into(),
                    );
                }
                Ok(())
            }
            ("expect-toast", [tag, title_sub]) => {
                let tag_filter = (!tag.is_empty()).then_some(*tag);
                let title_filter = (!title_sub.is_empty()).then_some(*title_sub);
                let spec = self.effects.spec()?;
                if spec.notifications.find(tag_filter, title_filter).is_none() {
                    return Err(format!(
                        "no pending toast matching tag={tag:?} title_contains={title_sub:?} (pending count: {})",
                        spec.notifications.count()
                    ));
                }
                Ok(())
            }
            ("expect-toast-count", [count]) => {
                let want: usize = number(count)?;
                expect(self.effects.spec()?.notifications.count(), want)
            }
            ("activate-toast", [tag, action_id]) => {
                let action = (!action_id.is_empty()).then_some(*action_id);
                self.effects
                    .spec_mut()?
                    .notifications
                    .activate(tag, action)?;
                self.poll()
            }
            ("dismiss-toast", [tag, reason]) => {
                let parsed = crate::notifications::DismissReason::parse_spec(reason)
                    .ok_or_else(|| format!("unknown toast dismiss reason {reason:?}"))?;
                self.effects
                    .spec_mut()?
                    .notifications
                    .dismiss_from_spec(tag, parsed)?;
                self.poll()
            }
            ("set-notification-status", [status]) => {
                let parsed = crate::notifications::NotificationStatus::parse_spec(status)
                    .ok_or_else(|| format!("unknown notification status {status:?}"))?;
                self.effects.spec_mut()?.notifications.set_status(parsed);
                Ok(())
            }
            ("stub-print", ["ok", copies, range]) => {
                let copies: u32 = number(copies)?;
                let page_range = (!range.is_empty()).then(|| (*range).to_owned());
                self.effects
                    .spec_mut()?
                    .printer
                    .stub(crate::print::StubPrintOutcome::Ok {
                        copies,
                        page_range,
                        dpi: 150,
                    });
                Ok(())
            }
            ("stub-print", ["cancelled"]) => {
                self.effects
                    .spec_mut()?
                    .printer
                    .stub(crate::print::StubPrintOutcome::Cancelled);
                Ok(())
            }
            ("stub-print", ["unavailable"]) => {
                self.effects
                    .spec_mut()?
                    .printer
                    .stub(crate::print::StubPrintOutcome::PrinterUnavailable);
                Ok(())
            }
            ("stub-print", ["spool-failed", code]) => {
                let code: u32 = number(code)?;
                self.effects
                    .spec_mut()?
                    .printer
                    .stub(crate::print::StubPrintOutcome::SpoolFailed(code));
                Ok(())
            }
            ("expect-printed", [doc_name, pages, copies]) => {
                let spec = self.effects.spec()?;
                let job = spec
                    .printer
                    .last_job()
                    .ok_or("no print job has completed yet")?;
                expect(job.doc_name.as_str(), *doc_name)?;
                let want_pages: u32 = number(pages)?;
                expect(job.pages_printed, want_pages)?;
                if !copies.is_empty() {
                    let want_copies: u32 = number(copies)?;
                    expect(job.copies, want_copies)?;
                }
                Ok(())
            }
            ("expect-print-pixel", [page, x, y, hex]) => {
                let page_num: u32 = number(page)?;
                let px: u32 = number(x)?;
                let py: u32 = number(y)?;
                let (wr, wg, wb) = parse_spec_hex_rgb(hex)?;
                let spec = self.effects.spec()?;
                let job = spec
                    .printer
                    .last_job()
                    .ok_or("no print job has completed yet")?;
                let recorded = job
                    .pages
                    .iter()
                    .find(|p| p.page_number == page_num)
                    .ok_or_else(|| format!("printed job has no page {page_num}"))?;
                if px >= recorded.width || py >= recorded.height {
                    return Err(format!(
                        "pixel ({px}, {py}) out of bounds for printed page {}x{}",
                        recorded.width, recorded.height
                    ));
                }
                let idx = (py as usize * recorded.width as usize + px as usize) * 4;
                let (gb, gg, gr) = (
                    recorded.bgra[idx],
                    recorded.bgra[idx + 1],
                    recorded.bgra[idx + 2],
                );
                if (gr, gg, gb) != (wr, wg, wb) {
                    return Err(format!(
                        "printed pixel at ({px}, {py}) was #{gr:02X}{gg:02X}{gb:02X}, expected #{wr:02X}{wg:02X}{wb:02X}"
                    ));
                }
                Ok(())
            }
            ("second-instance", args) => self.spec_second_instance(args),
            ("save-file-at", [path]) => {
                self.effects.spec_mut()?.save_file_queue.push_back(
                    crate::effects::StubSaveFileOutcome::SaveAt((*path).to_owned()),
                );
                Ok(())
            }
            ("cancel-save-file", []) => {
                self.effects
                    .spec_mut()?
                    .save_file_queue
                    .push_back(crate::effects::StubSaveFileOutcome::Cancel);
                Ok(())
            }
            ("folder", []) => Ok(()),
            ("folder", [name]) => self.spec_folder(name),
            ("clipboard-busy", []) => {
                self.effects.spec_mut()?.clipboard_busy = true;
                Ok(())
            }
            ("device-change", [kind, path, action]) => {
                self.effects.simulate_device(kind, path, action)?;
                self.poll()
            }
            ("set-clipboard-text", [text]) => {
                self.effects.spec_set_clipboard_text(text)?;
                self.poll()
            }
            ("set-clipboard-image", [path]) => {
                let bytes = read_clipboard_image_fixture(path)?;
                let pixels = crate::raster::decode_bytes(&bytes)?;
                self.effects.spec_set_clipboard_image(pixels)?;
                self.poll()
            }
            ("expect-clipboard", [count, text]) => {
                let spec = self.effects.spec()?;
                expect(spec.clipboard_writes, number(count)?)?;
                expect(spec.clipboard_text.as_str(), *text)
            }
            ("expect-clipboard-html", [count, html, text]) => {
                let spec = self.effects.spec()?;
                expect(spec.clipboard_html_writes, number(count)?)?;
                expect(spec.clipboard_html.as_str(), *html)?;
                expect(spec.clipboard_text.as_str(), *text)
            }
            ("file-changed", [path]) => {
                self.effects.simulate_file_watch(path, 0)?;
                self.poll()
            }
            ("file-removed", [path]) => {
                self.effects.simulate_file_watch(path, 1)?;
                self.poll()
            }
            ("stub-http", [url, status, body, count, headers @ ..]) => {
                let count: usize = number(count)?;
                if count.checked_mul(2) != Some(headers.len()) {
                    return Err("invalid header count".into());
                }
                self.effects.http_stub(url, number(status)?, headers, body)
            }
            ("fail-http", [kind @ ("timeout" | "network"), detail]) => {
                self.effects.http_failure(*kind == "timeout", detail)
            }
            ("run-effect", [count]) => self.run_simulated(number(count)?),
            ("set-wall-time", [value]) => {
                self.effects
                    .spec_mut()?
                    .simulated
                    .set_wall_time(number(value)?);
                Ok(())
            }
            ("random-bytes", [count, path]) => {
                let bytes = read_regional_fixture(path)?;
                let answer = self
                    .effects
                    .spec_mut()?
                    .simulated
                    .answer_random(number(count)?, Ok(bytes))?;
                self.effects.send_simulated(answer);
                self.poll()
            }
            ("fail-random", [count, reason]) => {
                let code = match *reason {
                    "unavailable" => 1,
                    "refused" => 5,
                    "failed" => 6,
                    _ => return Err("unknown random refusal".into()),
                };
                let answer = self
                    .effects
                    .spec_mut()?
                    .simulated
                    .answer_random(number(count)?, Err(code))?;
                self.effects.send_simulated(answer);
                self.poll()
            }
            ("expect-random-cancelled", [count]) => expect(
                self.effects
                    .spec()?
                    .simulated
                    .random_cancelled(number(count)?)?,
                true,
            ),
            ("step-shader-clock", [milliseconds]) => {
                let delta: u32 = number(milliseconds)?;
                for surface in self.surface.surfaces_mut() {
                    surface.step_shader_clock(delta);
                }
                Ok(())
            }
            ("advance-time", [milliseconds]) => {
                let delta: i64 = number(milliseconds)?;
                let now_ms = {
                    let spec = self.effects.spec_mut()?;
                    spec.simulated.advance(delta)?;
                    if let Ok(delta_u64) = u64::try_from(delta) {
                        spec.notifications.advance_time_ms(delta_u64);
                        self.videos.advance(delta_u64);
                    }
                    spec.simulated.mono
                };
                let timers = self.effects.spec_mut()?.simulated.take_due_timers();
                for reply in timers {
                    self.effects.send_simulated(reply);
                }
                while self.effects.expire_simulated_http() {
                    self.poll()?;
                }
                let placements = self.surface.spec_advance_placement_timers(now_ms);
                for (id, placement) in placements {
                    self.deliver_window_placement(id, placement)?;
                }
                self.poll()
            }
            // Deliver every live interval's tick, then pump once, as
            // production does when completions queue between ticks.
            ("tick-interval", [ms, "coalesced"]) => {
                let effects = self.effects.spec()?.simulated.timers(number(ms)?, true);
                if effects.is_empty() {
                    return Err(format!("no {ms} ms interval is live"));
                }
                for number in effects {
                    if let Some(response) = self.effects.spec()?.simulated.tick_interval(number) {
                        self.effects.send_simulated(response);
                    }
                }
                self.poll()
            }
            ("tick-interval", [ms]) => {
                let effects = self.effects.spec()?.simulated.timers(number(ms)?, true);
                if effects.is_empty() {
                    return Err(format!("no {ms} ms interval is live"));
                }
                for number in effects {
                    if let Some(response) = self.effects.spec()?.simulated.tick_interval(number) {
                        self.effects.send_simulated(response);
                        self.poll()?;
                    }
                }
                Ok(())
            }
            ("fire-timer", [ms]) => {
                let effects = self.effects.spec()?.simulated.timers(number(ms)?, false);
                self.run_simulated(
                    *effects
                        .first()
                        .ok_or_else(|| format!("no {ms} ms timer is pending"))?,
                )
            }
            ("expect-cancelled", [count]) => expect(self.effects.cancelled(number(count)?)?, true),
            ("expect-taskbar-progress", [wanted]) => {
                let surface = self.default_spec_surface()?;
                self.prepare_surface(&surface, false)?;
                expect(
                    self.surface.active()?.taskbar_progress(),
                    Progress::parse(wanted)?,
                )
            }
            ("expect-status", panes) => {
                let surface = self.default_spec_surface()?;
                self.prepare_surface(&surface, false)?;
                let texts = self.surface.active()?.status_texts(&self.tree);
                expect(
                    texts
                        .iter()
                        .map(String::as_str)
                        .collect::<Vec<_>>()
                        .as_slice(),
                    panes,
                )
            }
            ("expect-pending-effects", [count]) => expect(self.effects.pending(), number(count)?),
            ("expect-interval", [ms, count]) => {
                expect(self.effects.interval_count(number(ms)?), number(count)?)
            }
            ("expect-request", [index, count, fields @ ..]) => {
                let expected_count: usize = number(count)?;
                if expected_count.checked_mul(2) != Some(fields.len()) {
                    return Err("invalid request field count".into());
                }
                let req = self.effects.spec()?.simulated.request(number(index)?)?;
                for pair in fields.as_chunks::<2>().0 {
                    let wanted = pair[1];
                    match pair[0] {
                        "method" => expect(req.method.as_str(), wanted)?,
                        "url" => expect(req.url.as_str(), wanted)?,
                        "body" => expect(req.body.as_str(), wanted)?,
                        "timeout" => expect(req.timeout, number(wanted)?)?,
                        name => return Err(format!("cannot inspect request field {name:?}")),
                    }
                }
                Ok(())
            }
            (
                "pointer-down" | "pointer-move" | "pointer-up" | "pointer-cancel" | "key-press"
                | "set-slider" | "expect-slider" | "set-range" | "expect-range",
                _,
            ) => self.control_step(step),
            (
                "click" | "fill" | "toggle" | "press-enter" | "expect-visible" | "expect-absent"
                | "expect-text" | "expect-checked" | "expect-disabled" | "select"
                | "expect-selection" | "set-date" | "expect-date" | "set-time" | "expect-time"
                | "press-escape" | "expect-invalid" | "expect-progress" | "expand" | "collapse"
                | "expect-expanded" | "drop-files" | "files-at" | "folder-at" | "focus"
                | "expect-focus",
                _,
            ) => self.control_step(step),
            (
                "select-row"
                | "activate-row"
                | "press-column"
                | "expect-row-selected"
                | "expect-list-rows"
                | "expect-sort",
                _,
            ) => self.control_step(step),
            (
                "focus-cell"
                | "begin-cell"
                | "fill-cell"
                | "commit-cell"
                | "cancel-cell"
                | "expect-cell-focused"
                | "expect-cell-text"
                | "expect-cell-feedback"
                | "select-cell-range"
                | "paste-grid",
                _,
            ) => self.control_step(step),
            ("expect-shader" | "expect-shader-pixel", _) => self.control_step(step),
            (
                "wheel"
                | "ctrl-wheel"
                | "pinch"
                | "drag"
                | "shift-drag"
                | "alt-lasso"
                | "click-mark"
                | "expect-canvas-pixel"
                | "expect-mark-count"
                | "expect-a11y-label"
                | "scroll-to-index"
                | "expect-window",
                _,
            ) => self.control_step(step),
            ("drag-drop", _) => self.spec_drag_drop_step(step),
            _ => Err("unknown step or invalid arguments".into()),
        }
    }

    fn run_simulated(&mut self, number: usize) -> Result<()> {
        let response = self.effects.spec_mut()?.simulated.run(number)?;
        self.effects.send_simulated(response);
        self.poll()
    }

    fn spec_resize_window(&mut self, width_dip: u32, height_dip: u32) -> Result<()> {
        if !(1..=16_384).contains(&width_dip) || !(1..=16_384).contains(&height_dip) {
            return Err("resize-window dimensions must be in 1..=16384 DIPs".into());
        }
        let surface = self
            .surface
            .all()
            .into_iter()
            .find(|s| !s.is_dialog)
            .ok_or("resize-window requires an open top-level window")?;
        let (clamped_w, clamped_h) = self
            .surface
            .bounds(surface.id)
            .clamp_dip(width_dip, height_dip);
        size_window(surface.handle, (clamped_w as i32, clamped_h as i32))?;
        if let Some(target) = self.surface.at_mut(surface.id) {
            target.resize(&self.tree)?;
        }
        self.sync_media_snapshot();
        let now_ms = self.effects.spec()?.simulated.mono;
        if let Some(placement) = self.surface.spec_update_placement(
            surface.id,
            |mut p| {
                p.width = clamped_w;
                p.height = clamped_h;
                p
            },
            now_ms,
        ) {
            self.deliver_window_placement(surface.id, placement)?;
        }
        self.poll()
    }

    fn spec_move_window(&mut self, x: i32, y: i32) -> Result<()> {
        let surface = self
            .surface
            .all()
            .into_iter()
            .find(|s| !s.is_dialog)
            .ok_or("move-window requires an open top-level window")?;
        let now_ms = self.effects.spec()?.simulated.mono;
        if let Some(placement) = self.surface.spec_update_placement(
            surface.id,
            |mut p| {
                p.x = x;
                p.y = y;
                p
            },
            now_ms,
        ) {
            self.deliver_window_placement(surface.id, placement)?;
        }
        self.poll()
    }

    fn spec_set_window_mode(&mut self, mode: &str) -> Result<()> {
        let surface = self
            .surface
            .all()
            .into_iter()
            .find(|s| !s.is_dialog)
            .ok_or("set-window-mode requires an open top-level window")?;
        let parsed = match mode {
            "normal" => host_desktop::placement::WindowMode::Normal,
            "maximized" => host_desktop::placement::WindowMode::Maximized,
            "minimized" => host_desktop::placement::WindowMode::Minimized,
            "fullscreen" => host_desktop::placement::WindowMode::Fullscreen,
            _ => return Err(format!("unknown window mode {mode:?}")),
        };
        if parsed == host_desktop::placement::WindowMode::Minimized
            && let Some(wrapper) = self.surface.minimize_target(&self.tree, surface.id)
        {
            self.deliver_control_event(wrapper, "minimize-request", String::new())?;
            return self.poll();
        }
        let now_ms = self.effects.spec()?.simulated.mono;
        if let Some(placement) = self.surface.spec_update_placement(
            surface.id,
            |mut p| {
                p.mode = parsed;
                p
            },
            now_ms,
        ) {
            self.deliver_window_placement(surface.id, placement)?;
        }
        self.poll()
    }

    fn spec_tray_event(&mut self, kind: crate::tray::TrayEventKind) -> Result<()> {
        let tray = self
            .tray
            .as_mut()
            .ok_or("tray spec step requires Grants.tray")?;
        tray.inject_event(kind, Some((200, 200)));
        self.poll()
    }

    fn spec_second_instance(&mut self, raw_args: &[&str]) -> Result<()> {
        let policy = super::launch_policy_from_declarations(self.effects.declarations())?;
        let mut resolved_args = Vec::with_capacity(raw_args.len());
        for &arg in raw_args {
            // Leave URIs (scheme:...) untouched; resolve relative file fixtures to real paths.
            let is_uri = arg
                .find(':')
                .is_some_and(|i| i >= host_desktop::launch::MIN_SCHEME_LEN);
            if is_uri {
                resolved_args.push(arg.to_owned());
            } else if let Ok(path) = fixture_path(arg) {
                resolved_args.push(path.to_string_lossy().into_owned());
            } else {
                resolved_args.push(arg.to_owned());
            }
        }
        let classified = host_desktop::launch::classify_launch_args(&resolved_args, &policy);
        self.effects.deliver_single_instance_activation(
            classified.url.as_deref(),
            &classified.launch_files,
            classified.refused_count,
        )?;
        self.poll()
    }

    fn spec_files(&mut self, args: &[&str]) -> Result<()> {
        let key = self.spec_picker("file-button")?;
        self.spec_files_on(key, args)
    }

    fn spec_files_on(&mut self, key: Key, args: &[&str]) -> Result<()> {
        let picker = self.tree.node(key);
        if !matches!(&picker.kind, Kind::Element(tag) if crate::scene::is_primitive_tag(tag) && picker.attr("spec-kind") == Some("file-button"))
        {
            return Err("files requires a file-button".into());
        }
        if self.surface.active()?.spec_disabled(&self.tree, key)? {
            return Err("the file picker is disabled".into());
        }
        let (node, listener) = self
            .tree
            .event(key, "change")
            .ok_or("file picker has no handler")?;
        let paths = args
            .iter()
            .map(|name| fixture_path(name))
            .collect::<Result<Vec<_>>>()?;
        if paths.len() > 1
            && !self
                .tree
                .node(key)
                .attr("multiple")
                .is_some_and(super::enabled_flag)
        {
            return Err("the file picker accepts one file".into());
        }
        self.effects.deliver_paths(node, listener.handler, paths)?;
        self.poll()
    }

    fn spec_drop(&mut self, target: Option<Key>, args: &[&str]) -> Result<()> {
        let point = self.surface.active()?.spec_drop_point(&self.tree, target)?;
        let files = args
            .iter()
            .map(|name| fixture_path(name))
            .collect::<Result<Vec<_>>>()?;
        self.dropped(Some(point), files)?;
        self.poll()
    }

    fn spec_folder(&mut self, fixture: &str) -> Result<()> {
        let key = self.spec_picker("folder-button")?;
        self.spec_folder_on(key, Some(fixture))
    }

    fn spec_folder_on(&mut self, key: Key, fixture: Option<&str>) -> Result<()> {
        let picker = self.tree.node(key);
        if !matches!(&picker.kind, Kind::Element(tag) if crate::scene::is_primitive_tag(tag) && picker.attr("spec-kind") == Some("folder-button"))
        {
            return Err("folder requires a folder-button".into());
        }
        if self.surface.active()?.spec_disabled(&self.tree, key)? {
            return Err("the folder picker is disabled".into());
        }
        let Some(fixture) = fixture else {
            return Ok(());
        };
        let (node, listener) = self
            .tree
            .event(key, "change")
            .ok_or("folder picker has no handler")?;
        self.effects
            .deliver_folder(node, listener.handler, Some(fixture_path(fixture)?))?;
        self.poll()
    }

    fn control_step(&mut self, step: &Step<'_>) -> Result<()> {
        let (locator, args) = Locator::read(&step.args)?;
        if locator.controls.is_empty() {
            if step.command == "expect-absent" && args.is_empty() {
                return expect(self.located_surfaces(&locator)?.len(), 0);
            }
            let surface = self.one_surface(&locator)?;
            return match (step.command, args) {
                ("expect-visible", []) => Ok(()),
                ("expect-disabled", [value]) => expect(surface.blocked, number(value)?),
                _ => Err("this step needs a control within its window or dialog scope".into()),
            };
        }
        if step.command == "expect-absent" && args.is_empty() {
            return expect(self.controls(&locator)?.len(), 0);
        }
        let (surface, key) = self.one_control(&locator)?;
        self.prepare_surface(&surface, !step.command.starts_with("expect-"))?;
        match (step.command, args) {
            ("pointer-down" | "pointer-move" | "pointer-up" | "pointer-cancel", _) => {
                let phase = match step.command {
                    "pointer-down" => Phase::Down,
                    "pointer-move" => Phase::Move,
                    "pointer-up" => Phase::Up,
                    _ => Phase::Cancel,
                };
                if phase == Phase::Cancel && args.is_empty() {
                    return self.spec_pointer(key, phase, None);
                }
                if args.is_empty() || phase == Phase::Cancel {
                    return Err("this pointer gesture needs position arguments".into());
                }
                let mut remaining = args;
                while !remaining.is_empty() {
                    let position = match remaining {
                        ["outside", rest @ ..] => {
                            remaining = rest;
                            None
                        }
                        [x, y, rest @ ..] => {
                            remaining = rest;
                            let (x, y): (u16, u16) = (number(x)?, number(y)?);
                            if x > 10_000 || y > 10_000 {
                                return Err("pointer positions must be in 0â€“10000".into());
                            }
                            Some((x, y))
                        }
                        _ => return Err("a pointer position needs x and y or outside".into()),
                    };
                    if phase == Phase::Down && position.is_none() {
                        return Err("pointer-down needs an in-zone position".into());
                    }
                    if phase != Phase::Move && !remaining.is_empty() {
                        return Err("this pointer gesture takes one position".into());
                    }
                    self.spec_pointer(key, phase, position)?;
                }
                Ok(())
            }
            ("key-press", [name]) => {
                let node = self.tree.node(key);
                if node.listens("keydown") || node.listens("keyup") {
                    self.spec_key(key, name)
                } else if matches!(&node.kind, Kind::Element(tag) if crate::scene::is_primitive_tag(tag))
                {
                    self.spec_scene_key(&surface, key, name)
                } else {
                    self.spec_key(key, name)
                }
            }
            ("expect-slider", [value]) => {
                let (_, actual) = self.surface.active()?.spec_slider(&self.tree, key)?;
                expect(actual, number(value)?)
            }
            ("set-slider", [value]) => {
                let wanted: i32 = number(value)?;
                let active = self.surface.active()?;
                if active.spec_disabled(&self.tree, key)? {
                    return Err("control is disabled".into());
                }
                let (target, _) = active.spec_slider(&self.tree, key)?;
                self.deliver_control_event(target, "a11y-action", format!("set-value:{wanted}"))
            }
            ("expect-range", [low, high]) => {
                let (_, actual) = self.surface.active()?.spec_range_slider(&self.tree, key)?;
                expect(actual, (number(low)?, number(high)?))
            }
            ("set-range", [low, high]) => {
                let (new_low, new_high): (i32, i32) = (number(low)?, number(high)?);
                let active = self.surface.active()?;
                if active.spec_disabled(&self.tree, key)? {
                    return Err("control is disabled".into());
                }
                let ((low_key, high_key), (_, old_high)) =
                    active.spec_range_slider(&self.tree, key)?;
                let steps = if new_low > old_high {
                    [(high_key, new_high), (low_key, new_low)]
                } else {
                    [(low_key, new_low), (high_key, new_high)]
                };
                for (thumb_key, value) in steps {
                    self.deliver_control_event(
                        thumb_key,
                        "a11y-action",
                        format!("set-value:{value}"),
                    )?;
                }
                Ok(())
            }
            ("expect-shader", [status]) => {
                expect(self.surface.active()?.shader_status(key)?, *status)
            }
            ("expect-shader-pixel", [x, y, hex, tolerance]) => {
                let pixel = self
                    .surface
                    .active()?
                    .shader_pixel(key, number(x)?, number(y)?)?;
                expect_pixel("shader", pixel, hex, tolerance)
            }
            (
                "wheel" | "ctrl-wheel" | "pinch" | "drag" | "shift-drag" | "alt-lasso"
                | "click-mark",
                _,
            ) => self.spec_canvas_gesture(&surface, key, step.command, args),
            ("scroll-to-index", [index]) => {
                let idx: u64 = number(index)?;
                let host = self.spec_scene_host(&surface, key)?;
                let events = {
                    let mut host = host.try_borrow_mut().map_err(|_| "the scene is busy")?;
                    host.spec_scroll_to_index(host_scene::NodeId(key as u64), idx)?;
                    host.drain_wire_events()
                };
                self.deliver_scene_events(events)
            }
            ("expect-window", [start, count, total]) => {
                let expected: (u64, u64, u64) = (number(start)?, number(count)?, number(total)?);
                let host = self.spec_scene_host(&surface, key)?;
                let actual = host
                    .try_borrow_mut()
                    .map_err(|_| "the scene is busy")?
                    .spec_virtual_window(host_scene::NodeId(key as u64))?;
                expect(actual, expected)
            }
            ("expect-canvas-pixel", [x, y, hex, tolerance]) => {
                let host = self.spec_scene_host(&surface, key)?;
                let pixel = host
                    .try_borrow_mut()
                    .map_err(|_| "the scene is busy")?
                    .spec_pixel(host_scene::NodeId(key as u64), number(x)?, number(y)?)?;
                expect_pixel("canvas", pixel, hex, tolerance)
            }
            ("expect-mark-count", [layer_key, expected]) => {
                let host = self.spec_scene_host(&surface, key)?;
                let expected: usize = number(expected)?;
                let actual = host
                    .try_borrow_mut()
                    .map_err(|_| "the scene is busy")?
                    .canvas_layer_visible_mark_count(key, layer_key)
                    .ok_or_else(|| format!("canvas layer {layer_key:?} not found"))?;
                if actual == expected {
                    Ok(())
                } else {
                    Err(format!(
                        "expected {expected} visible marks on layer {layer_key:?}, found {actual}"
                    ))
                }
            }
            ("expect-a11y-label", [layer_key, mark_id, expected]) => {
                let host = self.spec_scene_host(&surface, key)?;
                let id: u32 = number(mark_id)?;
                let actual = host
                    .try_borrow_mut()
                    .map_err(|_| "the scene is busy")?
                    .canvas_mark_a11y_label(key, layer_key, id)
                    .ok_or_else(|| {
                        format!("a11y label for mark {id} on layer {layer_key:?} not found")
                    })?;
                expect(actual.as_str(), *expected)
            }
            ("expect-visible", []) => Ok(()),
            ("focus", []) => self.spec_focus(&surface, key),
            ("expect-focus", []) => self.spec_expect_focus(&surface, key),
            ("drop-files", files) => self.spec_drop(Some(key), files),
            ("files-at", files) => self.spec_files_on(key, files),
            ("folder-at", []) => self.spec_folder_on(key, None),
            ("folder-at", [name]) => self.spec_folder_on(key, Some(name)),
            ("expect-text", [expected]) => expect(
                self.surface.active()?.spec_text(&self.tree, key)?.as_str(),
                *expected,
            ),
            ("expect-checked", [value]) => expect(
                self.surface.active()?.spec_checked(&self.tree, key)?,
                *value,
            ),
            ("press-enter", []) => {
                if !matches!(
                    &self.tree.node(key).kind,
                    Kind::Element(tag) if crate::scene::is_primitive_tag(tag)
                ) {
                    return Err("locator is not a primitive control".into());
                }
                if self.surface.active()?.spec_disabled(&self.tree, key)? {
                    return Err("control is disabled".into());
                }
                match self.tree.node(key).attr("spec-kind") {
                    Some("text-field") => {
                        self.enter(surface.handle, None)?;
                        Ok(())
                    }
                    Some("button" | "file-button" | "folder-button" | "save-file-button") => {
                        let target =
                            crate::view::spec_scene_click_target(&self.tree, key).unwrap_or(key);
                        self.invoke_scene_click(target)
                    }
                    _ => {
                        let target =
                            crate::view::spec_scene_text_edit(&self.tree, key).unwrap_or(key);
                        self.deliver_control_event(target, "key-down", "Enter|".to_owned())
                    }
                }
            }
            ("expect-disabled", [value]) => expect(
                self.surface.active()?.spec_disabled(&self.tree, key)?,
                number(value)?,
            ),
            ("expect-progress", [wanted]) => self
                .surface
                .active()?
                .spec_progress(&self.tree, key, wanted),
            ("expect-selection", [wanted]) => expect(
                self.surface
                    .active()?
                    .spec_selection(&self.tree, key)?
                    .as_str(),
                *wanted,
            ),
            ("press-escape", []) => {
                if matches!(
                    &self.tree.node(key).kind,
                    Kind::Element(tag) if crate::scene::is_primitive_tag(tag)
                ) {
                    if self.surface.active()?.spec_disabled(&self.tree, key)? {
                        return Err("control is disabled".into());
                    }
                    let target = crate::view::spec_scene_text_edit(&self.tree, key).unwrap_or(key);
                    return self.deliver_control_event(target, "key-down", "Escape|".to_owned());
                }
                Err("press-escape requires a date, time, or text control".into())
            }
            ("expect-invalid", [wanted]) => expect(
                self.surface.active()?.spec_civil_invalid(&self.tree, key)?,
                number(wanted)?,
            ),
            ("set-date" | "set-time" | "expect-date" | "expect-time", [value]) => {
                let mode = if step.command.ends_with("date") {
                    CivilKind::Date
                } else {
                    CivilKind::Time
                };
                let expected_kind = match mode {
                    CivilKind::Date => "date-picker",
                    CivilKind::Time => "time-picker",
                };
                let node = self.tree.node(key);
                if !matches!(&node.kind, Kind::Element(tag) if crate::scene::is_primitive_tag(tag))
                    || node.attr("spec-kind") != Some(expected_kind)
                {
                    return Err("locator needs a civil field of the requested type".into());
                }
                if step.command.starts_with("set-") {
                    if self.surface.active()?.spec_disabled(&self.tree, key)? {
                        return Err("control is disabled".into());
                    }
                    let canonical = CivilValue::parse(mode, value)?.to_string();
                    let edit_key = crate::view::spec_scene_text_edit(&self.tree, key)
                        .ok_or("locator needs a civil field of the requested type")?;
                    self.surface
                        .active()?
                        .set_scene_text_edit(&self.tree, key, edit_key, &canonical);
                    self.deliver_control_event(edit_key, "input", canonical)?;
                    self.deliver_control_event(edit_key, "key-down", "Enter|".to_owned())
                } else {
                    let actual = CivilValue::parse(mode, node.attr("spec-value").unwrap_or(""))?;
                    expect(actual, CivilValue::parse(mode, value)?)
                }
            }
            ("expect-expanded", [item, value]) => {
                let host = self.spec_scene_host(&surface, key)?;
                let expanded = host
                    .try_borrow()
                    .map_err(|_| "the scene is busy")?
                    .collection_tree_is_expanded(host_scene::NodeId(key as u64), item)?;
                expect(expanded, number(value)?)
            }
            ("expand" | "collapse", [item]) => {
                if self.surface.active()?.spec_disabled(&self.tree, key)? {
                    return Err("control is disabled".into());
                }
                let host = self.spec_scene_host(&surface, key)?;
                let ev = host
                    .try_borrow_mut()
                    .map_err(|_| "the scene is busy")?
                    .collection_tree_expand(
                        host_scene::NodeId(key as u64),
                        item,
                        step.command == "expand",
                    )?;
                self.deliver_scene_events(ev.into_iter().collect())
            }
            ("click" | "fill" | "toggle" | "select", _) => {
                if self.surface.active()?.spec_disabled(&self.tree, key)? {
                    return Err("control is disabled".into());
                }
                match (step.command, args) {
                    ("click", []) => {
                        if matches!(
                            &self.tree.node(key).kind,
                            Kind::Element(tag) if crate::scene::is_primitive_tag(tag)
                        ) {
                            let target = crate::view::spec_scene_click_target(&self.tree, key)
                                .unwrap_or(key);
                            if self.surface.active()?.spec_disabled(&self.tree, target)? {
                                return Err("control is disabled".into());
                            }
                            return self.invoke_scene_click(target);
                        }
                        Err("click requires a push button".into())
                    }
                    ("fill", [value]) => {
                        if matches!(
                            &self.tree.node(key).kind,
                            Kind::Element(tag) if crate::scene::is_primitive_tag(tag)
                        ) {
                            let is_text_area =
                                self.tree.node(key).attr("spec-kind") == Some("text-area");
                            if is_text_area && self.tree.node(key).attr("editable") != Some("true")
                            {
                                return Err("cannot fill a read-only text area".into());
                            }
                            let edit_key = crate::view::spec_scene_text_edit(&self.tree, key)
                                .ok_or("fill requires a text, date, or time field")?;
                            if self.surface.active()?.spec_disabled(&self.tree, edit_key)? {
                                return Err("control is disabled".into());
                            }
                            let next = if is_text_area {
                                crate::view::canonical_lines(value)
                            } else {
                                (*value).to_owned()
                            };
                            self.surface
                                .active()?
                                .set_scene_text_edit(&self.tree, key, edit_key, &next);
                            return self.deliver_control_event(edit_key, "input", next);
                        }
                        Err("fill requires a text, date, or time field".into())
                    }
                    ("select", [value]) => match self.tree.node(key).attr("spec-kind") {
                        Some("tabs") => {
                            let target =
                                crate::view::spec_tabs_choice_target(&self.tree, key, value)?;
                            self.deliver_control_event(target, "click", String::new())
                        }
                        Some("radio-group")
                            if matches!(
                                &self.tree.node(key).kind,
                                Kind::Element(tag) if crate::scene::is_primitive_tag(tag)
                            ) =>
                        {
                            let target =
                                crate::view::spec_radio_choice_target(&self.tree, key, value)?;
                            self.deliver_control_event(target, "click", String::new())
                        }
                        Some("list-box" | "combo-box")
                            if matches!(
                                &self.tree.node(key).kind,
                                Kind::Element(tag) if crate::scene::is_primitive_tag(tag)
                            ) =>
                        {
                            if !value.is_empty()
                                && !crate::scene::choice::wire_choice_has_key(
                                    &self.tree, key, value,
                                )
                            {
                                return Err(format!("no option has key {value:?}"));
                            }
                            self.deliver_control_event(key, "select", (*value).to_owned())
                        }
                        Some("tree-view" | "tree-grid")
                            if matches!(
                                &self.tree.node(key).kind,
                                Kind::Element(tag) if crate::scene::is_primitive_tag(tag)
                            ) =>
                        {
                            let host = self.spec_scene_host(&surface, key)?;
                            let ev = host
                                .try_borrow_mut()
                                .map_err(|_| "the scene is busy")?
                                .collection_tree_select(host_scene::NodeId(key as u64), value)?;
                            self.deliver_scene_events(ev.into_iter().collect())
                        }
                        _ => Err("select requires a choice control".into()),
                    },
                    ("toggle", []) => {
                        if matches!(
                            &self.tree.node(key).kind,
                            Kind::Element(tag) if crate::scene::is_primitive_tag(tag)
                        ) {
                            if !matches!(
                                self.tree.node(key).attr("spec-kind"),
                                Some("checkbox" | "toggle-switch")
                            ) {
                                return Err("toggle requires a checkbox".into());
                            }
                            let target = crate::view::spec_scene_click_target(&self.tree, key)
                                .unwrap_or(key);
                            if self.surface.active()?.spec_disabled(&self.tree, target)? {
                                return Err("control is disabled".into());
                            }
                            return self.deliver_control_event(target, "click", String::new());
                        }
                        Err("toggle requires a checkbox".into())
                    }
                    _ => Err("invalid control arguments".into()),
                }
            }
            ("expect-sort", [expected]) => {
                let host = self.spec_scene_host(&surface, key)?;
                let observed = host
                    .try_borrow()
                    .map_err(|_| "the scene is busy")?
                    .collection_sort(host_scene::NodeId(key as u64))?;
                expect(observed.as_str(), *expected)
            }
            (
                "select-row"
                | "activate-row"
                | "press-column"
                | "expect-row-selected"
                | "expect-list-rows",
                _,
            ) => self.report_step(&surface, key, step.command, args),
            (
                "focus-cell"
                | "begin-cell"
                | "fill-cell"
                | "commit-cell"
                | "cancel-cell"
                | "expect-cell-focused"
                | "expect-cell-text"
                | "expect-cell-feedback"
                | "select-cell-range"
                | "paste-grid",
                _,
            ) => self.grid_step(&surface, key, step.command, args),
            _ => Err("invalid control arguments".into()),
        }
    }

    /// The primitive scene holding located element `key`: the surface's own
    /// top-level `SceneHost` or an open `OverlayBridge` dialog host.
    fn spec_scene_host(
        &self,
        surface: &SpecSurface,
        key: Key,
    ) -> Result<Rc<RefCell<crate::scene::SceneHost>>> {
        let node = host_scene::NodeId(key as u64);
        let holds = |host: &Rc<RefCell<crate::scene::SceneHost>>| {
            host.try_borrow().is_ok_and(|host| host.contains_node(node))
        };
        crate::scene::lookup_host(surface.handle)
            .filter(holds)
            .or_else(|| crate::scene::surface_bridge::find_host_containing_node(node))
            .ok_or_else(|| "the locator does not name a primitive in a scene".into())
    }

    /// `(drag-drop SRC_LOCATOR DST_LOCATOR PLACEMENT)` (`before | after | inside`):
    /// drives the deterministic `host-scene` in-scene drag-and-drop sequence.
    fn spec_drag_drop_step(&mut self, step: &Step<'_>) -> Result<()> {
        let (src_loc, rest) = Locator::read(&step.args)?;
        let (dst_loc, rest) = Locator::read(rest)?;
        let [placement_word] = rest else {
            return Err(
                "drag-drop expects source locator, destination locator, and placement".into(),
            );
        };
        let placement = match *placement_word {
            "before" => host_scene::DropPlacement::Before,
            "after" => host_scene::DropPlacement::After,
            "inside" => host_scene::DropPlacement::Inside,
            _ => return Err("drag-drop placement must be before, after, or inside".into()),
        };
        let (src_surface, src_key) = self.one_control(&src_loc)?;
        let (dst_surface, dst_key) = self.one_control(&dst_loc)?;
        self.prepare_surface(&src_surface, true)?;
        let src_host = self.spec_scene_host(&src_surface, src_key)?;
        let dst_host = self.spec_scene_host(&dst_surface, dst_key)?;
        if !Rc::ptr_eq(&src_host, &dst_host) {
            return Err("drag-drop source and destination must be in the same scene".into());
        }
        let events = {
            let mut host = src_host.try_borrow_mut().map_err(|_| "the scene is busy")?;
            host.spec_drag_drop(
                host_scene::NodeId(src_key as u64),
                host_scene::NodeId(dst_key as u64),
                placement,
            )?;
            host.drain_wire_events()
        };
        self.deliver_scene_events(events)
    }

    /// `wheel`, `ctrl-wheel`, `pinch` and `drag` on a primitive: drive its
    /// scene directly, as normalized input would, and deliver what it
    /// reports. Positions are permille of the element's box.
    fn spec_canvas_gesture(
        &mut self,
        surface: &SpecSurface,
        key: Key,
        command: &str,
        args: &[&str],
    ) -> Result<()> {
        let host = self.spec_scene_host(surface, key)?;
        let node = host_scene::NodeId(key as u64);
        let events = {
            let mut host = host.try_borrow_mut().map_err(|_| "the scene is busy")?;
            match (command, args) {
                ("wheel", [x, y, dx, dy]) => host.spec_wheel(
                    node,
                    (permille(x)?, permille(y)?),
                    (number(dx)?, number(dy)?),
                    false,
                )?,
                ("ctrl-wheel", [x, y, notches]) => {
                    // A notch away from the user scrolls up 48 DIPs.
                    let notches: i16 = number(notches)?;
                    let dy = -f32::from(notches) * crate::scene::input::DIPS_PER_NOTCH as f32;
                    host.spec_wheel(node, (permille(x)?, permille(y)?), (0.0, dy), true)?;
                }
                ("pinch", [x, y, factor]) => {
                    host.spec_pinch(node, (permille(x)?, permille(y)?), number(factor)?)?;
                }
                ("drag", [x0, y0, x1, y1, steps]) => {
                    let steps: u32 = number(steps)?;
                    if !(1..=1000).contains(&steps) {
                        return Err("a drag takes 1 to 1000 steps".into());
                    }
                    host.spec_drag(
                        node,
                        (permille(x0)?, permille(y0)?),
                        (permille(x1)?, permille(y1)?),
                        steps,
                    )?;
                }
                ("shift-drag", [x0, y0, x1, y1, steps]) => {
                    let steps: u32 = number(steps)?;
                    if !(1..=1000).contains(&steps) {
                        return Err("a shift-drag takes 1 to 1000 steps".into());
                    }
                    host.spec_shift_drag(
                        node,
                        (permille(x0)?, permille(y0)?),
                        (permille(x1)?, permille(y1)?),
                        steps,
                    )?;
                }
                ("alt-lasso", coords) if coords.len() >= 6 && coords.len().is_multiple_of(2) => {
                    let mut pts = Vec::with_capacity(coords.len() / 2);
                    for pair in coords.as_chunks::<2>().0 {
                        pts.push((permille(pair[0])?, permille(pair[1])?));
                    }
                    host.spec_alt_lasso(node, &pts)?;
                }
                ("click-mark", [layer_key, mark_id]) => {
                    host.spec_click_mark(node, layer_key, number(mark_id)?)?;
                }
                _ => return Err("unknown step or invalid arguments".into()),
            }
            host.drain_wire_events()
        };
        self.deliver_scene_events(events)
    }

    /// `key-press` on a primitive: focus it and press the key through its
    /// scene, as keyboard input would, so document shortcuts and the scene's
    /// own keys (mark navigation, canvas zoom and pan, Enter and Space
    /// activation) run before the app sees `key-down`.
    fn spec_scene_key(&mut self, surface: &SpecSurface, key: Key, name: &str) -> Result<()> {
        let (scene_key, mods) = scene_key(name)?;
        if self.surface.active()?.spec_disabled(&self.tree, key)? {
            return Err("control is disabled".into());
        }
        let in_text_edit = matches!(
            &self.tree.node(key).kind,
            Kind::Element(tag) if tag == "prim-text-edit"
        );
        let doc_vk = scene_key_to_vk(&scene_key);
        let doc_mods = u8::from(mods.ctrl)
            | (u8::from(mods.alt) << 1)
            | (u8::from(mods.shift) << 2)
            | (u8::from(mods.meta) << 3);
        let prevented_down = if let Some(vk) = doc_vk {
            self.dispatch_document_key(
                surface.id,
                Phase::KeyDown,
                vk,
                0,
                doc_mods,
                false,
                in_text_edit,
            )?
        } else {
            false
        };
        if !prevented_down && self.tree.contains(key) {
            let host = self.spec_scene_host(surface, key)?;
            let prefer = crate::view::spec_scene_key_target(&self.tree, key)
                .map(|listener| host_scene::NodeId(listener as u64));
            let events = {
                let mut host = host.try_borrow_mut().map_err(|_| "the scene is busy")?;
                host.spec_key(host_scene::NodeId(key as u64), prefer, scene_key, mods)?;
                host.drain_wire_events()
            };
            self.deliver_scene_events(events)?;
        }
        if let Some(vk) = doc_vk {
            let _ = self.dispatch_document_key(
                surface.id,
                Phase::KeyUp,
                vk,
                0,
                doc_mods,
                false,
                in_text_edit,
            )?;
        }
        Ok(())
    }

    fn spec_tab(&mut self, shift: bool) -> Result<()> {
        let surfaces = self.spec_surfaces();
        // Prefer an open dialog surface when present, otherwise the selected/default window.
        let target_handle = surfaces
            .iter()
            .rev()
            .find(|s| s.is_dialog)
            .or_else(|| surfaces.iter().find(|s| s.id == self.surface.selected()))
            .or_else(|| surfaces.first())
            .map(|s| s.handle)
            .ok_or("no live window for tab navigation")?;
        if let Some(host) = crate::scene::lookup_host(target_handle) {
            let (events, a11y) = {
                let mut host = host.try_borrow_mut().map_err(|_| "the scene is busy")?;
                host.spec_tab(shift)
            };
            if let Some(a11y) = a11y {
                a11y.raise();
            }
            return self.deliver_scene_events(events);
        }
        // Legacy HWND tab navigation fallback.
        // SAFETY: Query and advance native dialog tab stop on this UI thread.
        unsafe {
            let current = windows_sys::Win32::UI::Input::KeyboardAndMouse::GetFocus();
            let next = GetNextDlgTabItem(target_handle, current, i32::from(shift));
            if !next.is_null() {
                windows_sys::Win32::UI::Input::KeyboardAndMouse::SetFocus(next);
            }
        }
        Ok(())
    }

    fn spec_focus(&mut self, surface: &SpecSurface, key: Key) -> Result<()> {
        if self.surface.active()?.spec_disabled(&self.tree, key)? {
            return Err("control is disabled".into());
        }
        let host = self.spec_scene_host(surface, key)?;
        let (events, a11y) = {
            let mut host = host.try_borrow_mut().map_err(|_| "the scene is busy")?;
            host.spec_focus_node(host_scene::NodeId(key as u64))?
        };
        if let Some(a11y) = a11y {
            a11y.raise();
        }
        self.deliver_scene_events(events)
    }

    fn spec_expect_focus(&self, surface: &SpecSurface, key: Key) -> Result<()> {
        let host = self.spec_scene_host(surface, key)?;
        let focused = host
            .try_borrow()
            .map_err(|_| "the scene is busy")?
            .node_has_focus(host_scene::NodeId(key as u64));
        expect(focused, true)
    }

    fn grid_step(
        &mut self,
        surface: &SpecSurface,
        key: Key,
        command: &str,
        args: &[&str],
    ) -> Result<()> {
        let host = self.spec_scene_host(surface, key)?;
        let owner = host_scene::NodeId(key as u64);
        let row_index = |row: &str| -> Result<usize> {
            number::<usize>(row)?
                .checked_sub(1)
                .ok_or_else(|| "grid rows start at one".into())
        };
        match (command, args) {
            ("expect-cell-focused", [row, column]) => {
                let r = row_index(row)?;
                let active = host
                    .try_borrow()
                    .map_err(|_| "the scene is busy")?
                    .collection_grid_is_active_cell(owner, r, column)?;
                expect(active, true)
            }
            ("expect-cell-text", [row, column, value]) => {
                let r = row_index(row)?;
                let text = host
                    .try_borrow()
                    .map_err(|_| "the scene is busy")?
                    .collection_grid_cell_text(owner, r, column)
                    .ok_or_else(|| format!("grid cell ({row}, {column:?}) not found"))?;
                expect(text.as_str(), *value)
            }
            ("expect-cell-feedback", [row, column, value]) => {
                let r = row_index(row)?;
                let feedback = host
                    .try_borrow()
                    .map_err(|_| "the scene is busy")?
                    .collection_grid_cell_feedback(owner, r, column)
                    .ok_or_else(|| format!("grid cell ({row}, {column:?}) not found"))?;
                expect(feedback.as_str(), *value)
            }
            ("focus-cell", [row, column]) => {
                let r = row_index(row)?;
                let events = host
                    .try_borrow_mut()
                    .map_err(|_| "the scene is busy")?
                    .collection_grid_select_cell(owner, r, column)?;
                self.deliver_scene_events(events)
            }
            ("begin-cell", [row, column]) => {
                let r = row_index(row)?;
                let events = host
                    .try_borrow_mut()
                    .map_err(|_| "the scene is busy")?
                    .collection_grid_begin_cell(owner, r, column)?;
                self.deliver_scene_events(events)
            }
            ("select-cell-range", [first_row, first_column, last_row, last_column]) => {
                let r0 = row_index(first_row)?;
                let r1 = row_index(last_row)?;
                let events = host
                    .try_borrow_mut()
                    .map_err(|_| "the scene is busy")?
                    .collection_grid_select_range(owner, r0, first_column, r1, last_column)?;
                self.deliver_scene_events(events)
            }
            ("paste-grid", [text]) => {
                let events = host
                    .try_borrow_mut()
                    .map_err(|_| "the scene is busy")?
                    .collection_grid_paste(owner, text)?;
                self.deliver_scene_events(events)
            }
            ("fill-cell", [text]) => {
                let events = host
                    .try_borrow_mut()
                    .map_err(|_| "the scene is busy")?
                    .collection_grid_fill_cell(owner, text)?;
                self.deliver_scene_events(events)
            }
            ("commit-cell", []) => {
                let ev = host
                    .try_borrow_mut()
                    .map_err(|_| "the scene is busy")?
                    .collection_grid_commit_cell(owner)?;
                self.deliver_scene_events(ev.into_iter().collect())
            }
            ("cancel-cell", []) => {
                let events = host
                    .try_borrow_mut()
                    .map_err(|_| "the scene is busy")?
                    .collection_grid_cancel_cell(owner)?;
                self.deliver_scene_events(events)
            }
            _ => Err("invalid grid arguments".into()),
        }
    }

    fn report_step(
        &mut self,
        surface: &SpecSurface,
        key: Key,
        command: &str,
        args: &[&str],
    ) -> Result<()> {
        let host = self.spec_scene_host(surface, key)?;
        let owner = host_scene::NodeId(key as u64);
        match (command, args) {
            ("expect-row-selected", [expected]) => {
                let selected = host
                    .try_borrow()
                    .map_err(|_| "the scene is busy")?
                    .collection_list_selected(owner)?
                    .to_owned();
                return expect(selected.as_str(), *expected);
            }
            ("expect-list-rows", rows) => {
                let observed: Vec<String> = host
                    .try_borrow()
                    .map_err(|_| "the scene is busy")?
                    .collection_list_rows(owner)
                    .ok_or("step requires a list view")?
                    .into_iter()
                    .map(|(row_key, _)| row_key)
                    .collect();
                let observed_refs: Vec<&str> = observed.iter().map(String::as_str).collect();
                return expect(observed_refs.as_slice(), rows);
            }
            _ => {}
        }
        if self.surface.active()?.spec_disabled(&self.tree, key)? {
            return Err("control is disabled".into());
        }
        let ev = {
            let mut host = host.try_borrow_mut().map_err(|_| "the scene is busy")?;
            match (command, args) {
                ("select-row", [row]) => host.collection_list_select(owner, row)?,
                ("activate-row", [row]) => host.collection_list_activate(owner, row)?,
                ("press-column", [column]) => host.collection_list_column_press(owner, column)?,
                _ => return Err("invalid report arguments".into()),
            }
        };
        self.deliver_scene_events(ev.into_iter().collect())
    }

    fn default_spec_surface(&self) -> Result<SpecSurface> {
        self.spec_surfaces()
            .into_iter()
            .find(|surface| !surface.is_dialog)
            .ok_or_else(|| "no live application window".into())
    }

    fn prepare_surface(&mut self, surface: &SpecSurface, action: bool) -> Result<()> {
        if action && surface.blocked {
            return Err(format!(
                "window {:?} is blocked by its modal dialog",
                surface.title
            ));
        }
        let backing = if self.surface.at(surface.id).is_some() {
            surface.id
        } else {
            surface.owner.ok_or("dialog has no owning window")?
        };
        self.select_surface(backing)
    }

    fn spec_picker(&mut self, kind: &str) -> Result<Key> {
        let locator = Locator {
            controls: vec![(kind, "")],
            ..Locator::default()
        };
        let (surface, key) = self.one_control(&locator)?;
        self.prepare_surface(&surface, true)?;
        Ok(key)
    }

    fn located_surfaces(&self, locator: &Locator<'_>) -> Result<Vec<SpecSurface>> {
        let surfaces = self.spec_surfaces();
        if let Some(title) = locator.window {
            let mut windows = surfaces
                .iter()
                .filter(|surface| !surface.is_dialog && surface.title == title);
            if let Some(dialog_title) = locator.dialog {
                let window = windows.next().map(|surface| surface.id);
                if windows.next().is_some() {
                    return Err(format!("more than one window matches {title:?}"));
                }
                return Ok(surfaces
                    .into_iter()
                    .filter(|surface| {
                        window.is_some()
                            && surface.is_dialog
                            && surface.title == dialog_title
                            && surface.owner == window
                    })
                    .collect());
            }
            return Ok(surfaces
                .into_iter()
                .filter(|surface| !surface.is_dialog && surface.title == title)
                .collect());
        }
        Ok(surfaces
            .into_iter()
            .filter(|surface| {
                locator
                    .dialog
                    .is_none_or(|title| surface.is_dialog && surface.title == title)
            })
            .collect())
    }

    fn one_surface(&self, locator: &Locator<'_>) -> Result<SpecSurface> {
        if !locator.names_surface() || !locator.controls.is_empty() {
            return Err("expected a window or dialog locator".into());
        }
        let mut found = self.located_surfaces(locator)?.into_iter();
        let result = found.next().ok_or_else(|| {
            format!(
                "no live window or dialog matches {:?}",
                locator.dialog.or(locator.window)
            )
        })?;
        if found.next().is_some() {
            return Err(format!(
                "more than one window or dialog matches {:?}",
                locator.dialog.or(locator.window)
            ));
        }
        Ok(result)
    }

    fn one_control(&mut self, locator: &Locator<'_>) -> Result<(SpecSurface, Key)> {
        let matches = self.controls(locator)?;
        if let [(id, key)] = matches.as_slice() {
            let surface = self
                .spec_surfaces()
                .into_iter()
                .find(|surface| surface.id == *id)
                .ok_or("the selected surface is no longer mounted")?;
            return Ok((surface, *key));
        }
        let selectors = &locator.controls;
        if matches.is_empty() {
            if let [(kind, label)] = selectors.as_slice()
                && *kind != "test-id"
                && !label.is_empty()
            {
                let wild = Locator {
                    controls: vec![(*kind, "")],
                    ..locator.clone()
                };
                let mut seen = Vec::new();
                for (surface_id, key) in self.controls(&wild)?.into_iter().take(12) {
                    let backing = if self.surface.at(surface_id).is_some() {
                        surface_id
                    } else {
                        self.spec_surfaces()
                            .into_iter()
                            .find(|s| s.id == surface_id)
                            .and_then(|s| s.owner)
                            .unwrap_or(surface_id)
                    };
                    self.select_surface(backing)?;
                    seen.extend(
                        self.surface
                            .current()
                            .and_then(|s| s.spec_label(&self.tree, key, kind)),
                    );
                }
                return Err(format!(
                    "no control matches {selectors:?}, observed {seen:?}"
                ));
            }
            Err(format!("no control matches {selectors:?}"))
        } else {
            Err(format!(
                "{} controls match {selectors:?}; scope the locator to one window or dialog",
                matches.len()
            ))
        }
    }

    fn controls(&mut self, locator: &Locator<'_>) -> Result<Vec<(Key, Key)>> {
        let mut result = Vec::new();
        for surface in self.located_surfaces(locator)? {
            let backing = if self.surface.at(surface.id).is_some() {
                surface.id
            } else {
                surface.owner.unwrap_or(surface.id)
            };
            self.select_surface(backing)?;
            for key in self.controls_in(surface.root, &locator.controls)? {
                result.push((surface.id, key));
            }
        }
        Ok(result)
    }

    fn controls_in(&self, root: Key, selectors: &[(&str, &str)]) -> Result<Vec<Key>> {
        let mut origin = root;
        let mut found = Vec::new();
        for (index, &(kind, label)) in selectors.iter().enumerate() {
            let mut walk = if index == 0 {
                vec![origin]
            } else {
                self.tree.node(origin).children.to_vec()
            };
            found.clear();
            while let Some(key) = walk.pop() {
                let node = self.tree.node(key);
                if key != root
                    && (matches!(&node.kind, Kind::Element(tag) if matches!(tag.as_str(), "ui-window" | "ui-windows"))
                        || crate::scene::overlay::bridge::parse_overlay_spec(&self.tree, key)
                            .is_some_and(|spec| {
                                spec.kind == crate::scene::overlay::OverlayKind::Dialog
                                    || !spec.open
                            }))
                {
                    continue;
                }
                walk.extend(&node.children);
                let matches = if kind == "test-id" {
                    // `Engine.test_id` writes `data-testid`.
                    !label.is_empty() && node.attr("data-testid") == Some(label)
                } else {
                    let expected = match kind {
                        "image" => "asset-image",
                        "date-field" => "date-picker",
                        "time-field" => "time-picker",
                        _ => kind,
                    };
                    matches!(&node.kind, Kind::Element(tag) if tag.strip_prefix("ui-") == Some(expected)
                        || (kind == "image" && tag == "ui-image")
                        || (kind == "image"
                            && crate::scene::is_primitive_tag(tag)
                            && matches!(node.attr("spec-kind"), Some("image" | "asset-image")))
                        || (kind == "text"
                            && crate::scene::is_primitive_tag(tag)
                            && (matches!(
                                node.attr("spec-kind"),
                                Some("text" | "status-text" | "info-bar")
                            ) || (tag == "prim-box" && node.attr("a11y-role") == Some("status"))))
                        || (kind == "tabs"
                            && tag == "ui-vstack"
                            && node.attr("spec-kind") == Some("tabs"))
                        || (crate::scene::is_primitive_tag(tag)
                            && matches!(
                                expected,
                                "progress-bar"
                                    | "progress-ring"
                                    | "range-slider"
                                    | "link"
                                    | "expander"
                                    | "badge"
                                    | "checkbox"
                                    | "toggle-switch"
                                    | "radio-group"
                                    | "slider"
                                    | "search-box"
                                    | "divider"
                                    | "button"
                                    | "file-button"
                                    | "folder-button"
                                    | "save-file-button"
                                    | "file-drop-target"
                                    | "split-pane"
                                    | "scroll-view"
                                    | "shader-view"
                                    | "panel"
                                    | "text"
                                    | "status-text"
                                    | "text-field"
                                    | "text-area"
                                    | "icon"
                                    | "toolbar"
                                    | "toolbar-button"
                                    | "list-box"
                                    | "combo-box"
                                    | "list-view"
                                    | "tree-view"
                                    | "tree-grid"
                                    | "data-grid"
                                    | "tabs"
                                    | "date-picker"
                                    | "time-picker"
                            )
                            && node.attr("spec-kind") == Some(expected)))
                        && (label.is_empty()
                            || self.surface.current().is_some_and(|s| {
                                s.spec_label_matches(&self.tree, key, kind, label)
                            }))
                };
                if matches {
                    found.push(key);
                }
            }
            if index + 1 < selectors.len() {
                match found.as_slice() {
                    [parent] => origin = *parent,
                    [] => return Ok(Vec::new()),
                    _ => {
                        return Err(format!(
                            "within scope ({kind} {label:?}) matches {} controls",
                            found.len()
                        ));
                    }
                }
            }
        }
        Ok(found)
    }
}

fn fixture_path(name: &str) -> Result<std::path::PathBuf> {
    let path = Path::new(name);
    if name.is_empty()
        || path
            .components()
            .any(|part| !matches!(part, Component::Normal(_) | Component::CurDir))
    {
        return Err("fixtures must be relative to the app directory".into());
    }
    std::env::current_dir()
        .map(|root| root.join(path))
        .map_err(|error| format!("cannot resolve fixture directory: {error}"))
}

fn read_regional_fixture(path: &str) -> Result<Vec<u8>> {
    use std::io::Read;
    const MAX_BYTES: u64 = 65_536;
    let file = std::fs::File::open(fixture_path(path)?).map_err(|error| error.to_string())?;
    let mut data = Vec::new();
    file.take(MAX_BYTES + 1)
        .read_to_end(&mut data)
        .map_err(|error| error.to_string())?;
    if data.len() as u64 > MAX_BYTES {
        return Err("regional or random fixture exceeds 65,536 bytes".into());
    }
    Ok(data)
}

fn read_clipboard_image_fixture(path: &str) -> Result<Vec<u8>> {
    use std::io::Read;
    let max_bytes = crate::clipboard::MAX_READ_IMAGE_BYTES as u64;
    let file = std::fs::File::open(fixture_path(path)?).map_err(|error| error.to_string())?;
    let mut data = Vec::new();
    file.take(max_bytes + 1)
        .read_to_end(&mut data)
        .map_err(|error| error.to_string())?;
    if data.len() as u64 > max_bytes {
        return Err("clipboard image fixture exceeds 32 MiB".into());
    }
    Ok(data)
}

/// A `tcp`, `process` or `job-inputs` fixture, as UTF-8 text.
fn read_io_fixture(path: &str) -> Result<String> {
    use std::io::Read;
    let limit = host_spec_io::fixture::MAX_FIXTURE_BYTES as u64;
    let file = std::fs::File::open(fixture_path(path)?)
        .map_err(|error| format!("cannot read fixture {path}: {error}"))?;
    let mut text = String::new();
    file.take(limit + 1)
        .read_to_string(&mut text)
        .map_err(|error| format!("cannot read fixture {path}: {error}"))?;
    if text.len() as u64 > limit {
        return Err(format!("fixture {path} exceeds 4 MiB"));
    }
    Ok(text)
}

fn number<T: FromStr>(value: &str) -> Result<T> {
    value
        .parse()
        .map_err(|_| format!("invalid value {value:?}"))
}

/// A position along an element's box in permille (0 through 1000).
fn permille(value: &str) -> Result<f64> {
    let value: u16 = number(value)?;
    if value > 1000 {
        return Err("positions are permille of the element, 0 through 1000".into());
    }
    Ok(f64::from(value) / 1000.0)
}

/// Flush any active scene transitions to completion and present the settled
/// frame before capturing a spec screenshot.
fn flush_screenshot_transitions(window: HWND) -> Result<()> {
    if let Some(host) = crate::scene::lookup_host(window) {
        let mut host = host.try_borrow_mut().map_err(|_| "the scene is busy")?;
        if host.scene().has_active_transitions() {
            let real_now = host.now_ms();
            let _ = host.scene_mut().step_transitions(u64::MAX);
            host.scene_mut().set_now_ms(real_now);
            host.present_if_dirty()?;
        }
    }
    Ok(())
}

/// Map a parsed `host_scene::Key` to a Win32 virtual-key code for document
/// shortcut dispatch (`Engine.on_document_key`).
fn scene_key_to_vk(key: &host_scene::Key) -> Option<u16> {
    use host_scene::Key as K;
    use windows_sys::Win32::UI::Input::KeyboardAndMouse::{
        VK_ADD, VK_DOWN, VK_END, VK_ESCAPE, VK_F1, VK_HOME, VK_LEFT, VK_NEXT, VK_PRIOR, VK_RETURN,
        VK_RIGHT, VK_SPACE, VK_SUBTRACT, VK_UP,
    };
    match key {
        K::ArrowLeft => Some(VK_LEFT),
        K::ArrowRight => Some(VK_RIGHT),
        K::ArrowUp => Some(VK_UP),
        K::ArrowDown => Some(VK_DOWN),
        K::Home => Some(VK_HOME),
        K::End => Some(VK_END),
        K::PageUp => Some(VK_PRIOR),
        K::PageDown => Some(VK_NEXT),
        K::Enter => Some(VK_RETURN),
        K::Space => Some(VK_SPACE),
        K::Escape => Some(VK_ESCAPE),
        K::Named(name) => {
            let n: u16 = name.strip_prefix('F')?.parse().ok()?;
            (1..=24).contains(&n).then_some(VK_F1 + n - 1)
        }
        K::Character(ch) => match ch.as_str() {
            "+" => Some(VK_ADD),
            "-" => Some(VK_SUBTRACT),
            s if s.len() == 1 => {
                let b = s.as_bytes()[0];
                if b.is_ascii_digit() || b.is_ascii_uppercase() {
                    Some(u16::from(b))
                } else if b.is_ascii_lowercase() {
                    Some(u16::from(b.to_ascii_uppercase()))
                } else {
                    None
                }
            }
            _ => None,
        },
        _ => None,
    }
}

/// A `key-press` key name, after any `Ctrl+`, `Shift+` and `Alt+`
/// prefixes, as the key and modifiers a scene receives.
fn scene_key(name: &str) -> Result<(host_scene::Key, host_scene::Modifiers)> {
    use host_scene::Key as K;
    let mut mods = host_scene::Modifiers::default();
    let mut rest = name;
    loop {
        let key = match rest {
            "ArrowLeft" => K::ArrowLeft,
            "ArrowRight" => K::ArrowRight,
            "ArrowUp" => K::ArrowUp,
            "ArrowDown" => K::ArrowDown,
            "Home" => K::Home,
            "End" => K::End,
            "PageUp" => K::PageUp,
            "PageDown" => K::PageDown,
            "Enter" => K::Enter,
            "Space" => K::Space,
            "Escape" => K::Escape,
            "F6" => K::Named(rest.to_owned()),
            "+" | "-" | "0" => K::Character(rest.to_owned()),
            _ => {
                let (flag, tail) = if let Some(tail) = rest.strip_prefix("Ctrl+") {
                    (&mut mods.ctrl, tail)
                } else if let Some(tail) = rest.strip_prefix("Shift+") {
                    (&mut mods.shift, tail)
                } else if let Some(tail) = rest.strip_prefix("Alt+") {
                    (&mut mods.alt, tail)
                } else {
                    return Err(format!("unsupported key {name:?}"));
                };
                *flag = true;
                rest = tail;
                continue;
            }
        };
        return Ok((key, mods));
    }
}

/// Compare an RGB `pixel` with `#RRGGBB` within `tolerance` per channel.
fn expect_pixel(what: &str, pixel: [u8; 3], hex: &str, tolerance: &str) -> Result<()> {
    let hex = hex.strip_prefix('#').unwrap_or(hex);
    if hex.len() != 6 || !hex.bytes().all(|value| value.is_ascii_hexdigit()) {
        return Err(format!("{what} color must be six RGB hex digits"));
    }
    let wanted = [0, 2, 4].map(|at| u8::from_str_radix(&hex[at..at + 2], 16).unwrap());
    let tolerance: u8 = number(tolerance)?;
    if pixel
        .iter()
        .zip(wanted)
        .any(|(&actual, wanted)| actual.abs_diff(wanted) > tolerance)
    {
        return Err(format!(
            "expected {what} pixel {wanted:?} within {tolerance}, got {pixel:?}"
        ));
    }
    Ok(())
}

fn expect<T: PartialEq + Debug>(actual: T, expected: T) -> Result<()> {
    if actual == expected {
        Ok(())
    } else {
        Err(format!("expected {expected:?}, observed {actual:?}"))
    }
}

fn parse_spec_hex_rgb(raw: &str) -> Result<(u8, u8, u8)> {
    let hex = raw
        .trim()
        .strip_prefix('#')
        .ok_or_else(|| format!("expected #RRGGBB color hex, got {raw:?}"))?;
    if hex.len() != 6 && hex.len() != 8 {
        return Err(format!(
            "expected #RRGGBB or #RRGGBBAA color hex, got {raw:?}"
        ));
    }
    let r = u8::from_str_radix(&hex[0..2], 16)
        .map_err(|_| format!("invalid red hex component in {raw:?}"))?;
    let g = u8::from_str_radix(&hex[2..4], 16)
        .map_err(|_| format!("invalid green hex component in {raw:?}"))?;
    let b = u8::from_str_radix(&hex[4..6], 16)
        .map_err(|_| format!("invalid blue hex component in {raw:?}"))?;
    Ok((r, g, b))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::RefCell;
    use std::ptr::null_mut;
    use windows_sys::Win32::Foundation::{LPARAM, LRESULT, WPARAM};
    use windows_sys::Win32::UI::Shell::{DefSubclassProc, SetWindowSubclass};

    const CHECKPOINT: u32 = WM_APP + 1;

    unsafe extern "system" fn observe(
        window: HWND,
        message: u32,
        wparam: WPARAM,
        lparam: LPARAM,
        _: usize,
        data: usize,
    ) -> LRESULT {
        // SAFETY: The test owns the data until after the subclass window is destroyed.
        unsafe {
            if matches!(
                message,
                WM_KEYDOWN | WM_MOUSEWHEEL | WM_NCLBUTTONDOWN | CHECKPOINT
            ) {
                (*(data as *const RefCell<Vec<u32>>))
                    .borrow_mut()
                    .push(message);
                return 0;
            }
            DefSubclassProc(window, message, wparam, lparam)
        }
    }

    #[test]
    fn scenario_message_loop_ignores_queued_desktop_input() {
        let observed = RefCell::<Vec<u32>>::default();
        let window = unsafe {
            // SAFETY: STATIC is a system window class. Using a hidden window avoids
            // moving desktop focus while exercising the actual Win32 queue.
            OwnedWindow(CreateWindowExW(
                0,
                windows_sys::w!("STATIC"),
                std::ptr::null(),
                WS_POPUP,
                0,
                0,
                16,
                16,
                null_mut(),
                null_mut(),
                null_mut(),
                std::ptr::null(),
            ))
        };
        assert!(!window.0.is_null());
        // SAFETY: This test owns the window and observer on the current thread.
        unsafe {
            assert_ne!(
                SetWindowSubclass(window.0, Some(observe), 1, &raw const observed as usize),
                0
            );
            for message in [WM_KEYDOWN, WM_MOUSEWHEEL, WM_NCLBUTTONDOWN, CHECKPOINT] {
                assert_ne!(PostMessageW(window.0, message, 0, 0), 0);
            }
        }
        Windows::new((16, 16), false).messages().unwrap();
        assert_eq!(*observed.borrow(), [CHECKPOINT]);
    }

    #[test]
    fn scenario_ignores_pen_touch_and_raw_input() {
        // Windows won't post these, so classify them directly:
        // WM_TOUCH, WM_NCPOINTERUPDATE, WM_POINTERDOWN, WM_INPUT.
        for message in [0x0240, 0x0241, 0x0246, 0x00FF] {
            assert!(desktop_input(message), "{message:#06x}");
        }
        assert!(!desktop_input(WM_PAINT));
        assert!(!desktop_input(CHECKPOINT));
    }

    #[test]
    fn setup_machine_id_parses_override_and_rejects_empty() {
        let mut plan_text = [
            PROTOCOL,
            "test",
            "machine-id",
            "1",
            "2",
            "2",
            "setup-machine-id",
            "spec-machine-b",
            "2",
            "2",
            "1",
            "await-work",
        ]
        .join("\0");
        plan_text.push('\0');
        let plan = Plan::read(&plan_text).unwrap();
        let options = read_setup(&plan, Path::new("."), Path::new("."))
            .unwrap()
            .options;
        assert_eq!(options.machine_id.as_deref(), Some("spec-machine-b"));

        let mut empty_text = [
            PROTOCOL,
            "test",
            "empty-machine-id",
            "1",
            "2",
            "2",
            "setup-machine-id",
            "",
            "2",
            "2",
            "1",
            "await-work",
        ]
        .join("\0");
        empty_text.push('\0');
        let empty_plan = Plan::read(&empty_text).unwrap();
        assert!(read_setup(&empty_plan, Path::new("."), Path::new(".")).is_err());
    }

    #[test]
    fn canvas_positions_are_permille_and_pixels_compare_within_tolerance() {
        assert_eq!(permille("0").unwrap(), 0.0);
        assert_eq!(permille("250").unwrap(), 0.25);
        assert_eq!(permille("1000").unwrap(), 1.0);
        assert!(permille("1001").is_err());
        assert!(permille("-1").is_err());
        assert!(permille("0.5").is_err());

        assert!(expect_pixel("canvas", [0x10, 0x80, 0xF0], "#1080F0", "0").is_ok());
        assert!(expect_pixel("canvas", [0x12, 0x7E, 0xF0], "#1080f0", "2").is_ok());
        let error = expect_pixel("canvas", [0x13, 0x80, 0xF0], "#1080F0", "2").unwrap_err();
        assert!(error.starts_with("expected canvas pixel [16, 128, 240]"));
        assert!(expect_pixel("canvas", [0; 3], "#10800", "0").is_err());
        assert!(expect_pixel("canvas", [0; 3], "#10800G", "0").is_err());
        assert!(expect_pixel("canvas", [0; 3], "#000000", "256").is_err());
    }

    #[test]
    fn key_press_names_map_to_scene_keys_and_modifiers() {
        use host_scene::{Key as K, Modifiers};
        let ctrl = Modifiers {
            ctrl: true,
            ..Modifiers::default()
        };
        assert_eq!(
            scene_key("ArrowUp").unwrap(),
            (K::ArrowUp, Modifiers::default())
        );
        assert_eq!(
            scene_key("Enter").unwrap(),
            (K::Enter, Modifiers::default())
        );
        let (focus, modifiers) = scene_key("Shift+F6").unwrap();
        assert_eq!(focus, K::Named("F6".into()));
        assert!(modifiers.shift);
        assert_eq!(scene_key("Space").unwrap().0, K::Space);
        assert_eq!(scene_key("Escape").unwrap().0, K::Escape);
        assert_eq!(scene_key("+").unwrap().0, K::Character("+".into()));
        assert_eq!(
            scene_key("Ctrl++").unwrap(),
            (K::Character("+".into()), ctrl)
        );
        assert_eq!(scene_key("Ctrl+ArrowLeft").unwrap(), (K::ArrowLeft, ctrl));
        let (key, mods) = scene_key("Ctrl+Shift+Alt+0").unwrap();
        assert_eq!(key, K::Character("0".into()));
        assert!(mods.ctrl && mods.shift && mods.alt && !mods.meta);
        for bad in [
            "",
            "Ctrl+",
            "Tab",
            "ctrl+ArrowUp",
            "Meta+ArrowUp",
            "ArrowUp+Ctrl",
        ] {
            assert!(scene_key(bad).is_err(), "{bad:?}");
        }
        assert_eq!(
            scene_key_to_vk(&K::Escape),
            Some(windows_sys::Win32::UI::Input::KeyboardAndMouse::VK_ESCAPE)
        );
        assert_eq!(
            scene_key_to_vk(&K::Named("F6".into())),
            Some(windows_sys::Win32::UI::Input::KeyboardAndMouse::VK_F6)
        );
    }
}
