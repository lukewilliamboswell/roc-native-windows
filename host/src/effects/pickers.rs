//! Bind Common Item Dialog choices to file handles before returning to Roc.

use std::cell::RefCell;
use std::ffi::OsString;
use std::fs::File;
use std::io;
use std::os::windows::ffi::OsStringExt;
use std::path::{Path, PathBuf};
use std::rc::Rc;
use windows::Win32::Foundation::{HWND as ComWindow, S_FALSE};
use windows::Win32::System::Com::{CLSCTX_INPROC_SERVER, CoCreateInstance, CoTaskMemFree};
use windows::Win32::System::Ole::IOleWindow;
use windows::Win32::UI::Shell::Common::COMDLG_FILTERSPEC;
use windows::Win32::UI::Shell::{
    FDE_OVERWRITE_RESPONSE, FDE_SHAREVIOLATION_RESPONSE, FDEOR_DEFAULT, FDESVR_DEFAULT,
    FILEOPENDIALOGOPTIONS, FOS_ALLOWMULTISELECT, FOS_FORCEFILESYSTEM, FOS_NOCHANGEDIR,
    FOS_NODEREFERENCELINKS, FOS_NOTESTFILECREATE, FOS_OVERWRITEPROMPT, FOS_PICKFOLDERS,
    FileOpenDialog, FileSaveDialog, IFileDialog, IFileDialogEvents, IFileDialogEvents_Impl,
    IFileOpenDialog, IShellItem, SIGDN_FILESYSPATH,
};
use windows::core::{Error, HRESULT, Interface, PCWSTR, Ref, implement};
use windows_sys::Win32::Foundation::{ERROR_CANCELLED, HWND};
use windows_sys::Win32::UI::WindowsAndMessaging::{
    IDYES, MB_DEFBUTTON2, MB_ICONERROR, MB_ICONWARNING, MB_OK, MB_YESNO, MessageBoxW,
};

use super::files::{Entry, MAX_HANDLES, Selection, remaining_handles};
use crate::rooted::{Directory, single_link};

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct FileFilter {
    pub(crate) label: String,
    pub(crate) extensions: Vec<String>,
}

pub(crate) fn sanitize_label(raw: &str) -> String {
    raw.replace(['\0', '\r', '\n', '\t'], " ").trim().to_owned()
}

pub(crate) fn sanitize_extension(raw: &str) -> Option<String> {
    let ext = raw.trim().trim_start_matches('.');
    (!ext.is_empty()
        && ext
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || byte == b'-' || byte == b'_'))
    .then(|| ext.to_owned())
}

pub(crate) fn parse_filters(attr: &str) -> Vec<FileFilter> {
    let mut filters = Vec::new();
    for line in attr.split('\n') {
        let line = line.trim_end_matches('\r');
        let Some((raw_label, raw_exts)) = line.split_once('\t') else {
            continue;
        };
        let label = sanitize_label(raw_label);
        if label.is_empty() {
            continue;
        }
        let extensions: Vec<String> = raw_exts.split(',').filter_map(sanitize_extension).collect();
        if !extensions.is_empty() {
            filters.push(FileFilter { label, extensions });
        }
    }
    filters
}

fn filter_specs(filters: &[FileFilter]) -> Vec<(String, String)> {
    filters
        .iter()
        .filter_map(|filter| {
            let label = sanitize_label(&filter.label);
            if label.is_empty() {
                return None;
            }
            let pattern = filter
                .extensions
                .iter()
                .filter_map(|ext| sanitize_extension(ext))
                .map(|ext| format!("*.{ext}"))
                .collect::<Vec<_>>()
                .join(";");
            (!pattern.is_empty()).then_some((label, pattern))
        })
        .collect()
}

pub(super) fn open(
    owner: HWND,
    multiple: bool,
    filters: &[FileFilter],
) -> crate::Result<Option<Selection>> {
    let flags = if multiple {
        FOS_ALLOWMULTISELECT
    } else {
        FILEOPENDIALOGOPTIONS::default()
    };
    match show_open(owner, Kind::Open, flags, filters)? {
        Some(Choice::Open(selection)) => Ok(Some(selection)),
        None => Ok(None),
        _ => unreachable!("an Open dialog always binds an open selection"),
    }
}

pub(super) enum FolderChoice {
    Chosen(Entry),
    Refused,
    Canceled,
}

pub(super) fn folder(owner: HWND) -> FolderChoice {
    match show_open(owner, Kind::Folder, FOS_PICKFOLDERS, &[]) {
        Ok(Some(Choice::Folder(Some(entry)))) => FolderChoice::Chosen(entry),
        Ok(Some(Choice::Folder(None))) | Err(_) => FolderChoice::Refused,
        Ok(None) => FolderChoice::Canceled,
        _ => unreachable!("a folder dialog always binds a folder selection"),
    }
}

fn show_open(
    owner: HWND,
    kind: Kind,
    flags: FILEOPENDIALOGOPTIONS,
    filters: &[FileFilter],
) -> crate::Result<Option<Choice>> {
    let _apartment = Apartment::sta().map_err(dialog_error)?;
    let wide_filters: Vec<(Vec<u16>, Vec<u16>)> = filter_specs(filters)
        .into_iter()
        .map(|(label, pattern)| {
            (
                label.encode_utf16().chain([0]).collect(),
                pattern.encode_utf16().chain([0]).collect(),
            )
        })
        .collect();
    let specs: Vec<COMDLG_FILTERSPEC> = wide_filters
        .iter()
        .map(|(label, pattern)| COMDLG_FILTERSPEC {
            pszName: PCWSTR(label.as_ptr()),
            pszSpec: PCWSTR(pattern.as_ptr()),
        })
        .collect();
    // SAFETY: The owning UI thread has entered its COM apartment, and
    // `wide_filters` and `specs` remain live through SetFileTypes and Show.
    unsafe {
        let dialog: IFileOpenDialog =
            CoCreateInstance(&FileOpenDialog, None, CLSCTX_INPROC_SERVER).map_err(dialog_error)?;
        let options = dialog.GetOptions().map_err(dialog_error)? | COMMON_OPTIONS | flags;
        dialog.SetOptions(options).map_err(dialog_error)?;
        if !specs.is_empty() {
            dialog.SetFileTypes(&specs).map_err(dialog_error)?;
        }
        show(owner, &dialog, kind)
    }
}

pub(super) fn save(
    owner: HWND,
    suggested_name: &str,
    filters: &[FileFilter],
    default_extension: Option<&str>,
) -> crate::Result<Option<Destination>> {
    let _apartment = Apartment::sta().map_err(dialog_error)?;
    // Keep the same suggested-name limit as the previous Win32 dialog.
    let name = suggested_name
        .encode_utf16()
        .take_while(|&unit| unit != 0)
        .take(260)
        .chain([0])
        .collect::<Vec<_>>();
    let wide_filters: Vec<(Vec<u16>, Vec<u16>)> = filter_specs(filters)
        .into_iter()
        .map(|(label, pattern)| {
            (
                label.encode_utf16().chain([0]).collect(),
                pattern.encode_utf16().chain([0]).collect(),
            )
        })
        .collect();
    let specs: Vec<COMDLG_FILTERSPEC> = wide_filters
        .iter()
        .map(|(label, pattern)| COMDLG_FILTERSPEC {
            pszName: PCWSTR(label.as_ptr()),
            pszSpec: PCWSTR(pattern.as_ptr()),
        })
        .collect();
    let wide_ext: Option<Vec<u16>> = default_extension
        .and_then(sanitize_extension)
        .map(|ext| ext.encode_utf16().chain([0]).collect());
    // SAFETY: COM is initialized and `name`, `wide_filters`, `specs`, and
    // `wide_ext` remain live through SetFileTypes, SetDefaultExtension,
    // SetFileName, and Show.
    let result = unsafe {
        let dialog: IFileDialog =
            CoCreateInstance(&FileSaveDialog, None, CLSCTX_INPROC_SERVER).map_err(dialog_error)?;
        let options = dialog.GetOptions().map_err(dialog_error)?;
        dialog
            .SetOptions(
                (options | COMMON_OPTIONS | FOS_NOTESTFILECREATE | FOS_NODEREFERENCELINKS)
                    & !FOS_OVERWRITEPROMPT,
            )
            .map_err(dialog_error)?;
        if !specs.is_empty() {
            dialog.SetFileTypes(&specs).map_err(dialog_error)?;
            dialog.SetFileTypeIndex(1).map_err(dialog_error)?;
        }
        if let Some(ref ext) = wide_ext {
            dialog
                .SetDefaultExtension(PCWSTR(ext.as_ptr()))
                .map_err(dialog_error)?;
        }
        dialog
            .SetFileName(PCWSTR(name.as_ptr()))
            .map_err(dialog_error)?;
        show(owner, &dialog, Kind::Save)
    }?;
    match result {
        Some(Choice::Save(destination)) => Ok(Some(destination)),
        None => Ok(None),
        _ => unreachable!("a Save As dialog always binds an export destination"),
    }
}

const COMMON_OPTIONS: FILEOPENDIALOGOPTIONS =
    FILEOPENDIALOGOPTIONS(FOS_FORCEFILESYSTEM.0 | FOS_NOCHANGEDIR.0);

use crate::win32::com::Apartment;

#[derive(Clone, Copy)]
enum Kind {
    Open,
    Folder,
    Save,
}

enum Choice {
    Open(Selection),
    Folder(Option<Entry>),
    Save(Destination),
}

fn show(owner: HWND, dialog: &IFileDialog, kind: Kind) -> crate::Result<Option<Choice>> {
    crate::effects::modal_ui_allowed("shell file dialog")?;
    let selection = Rc::new(RefCell::new(None));
    let events: IFileDialogEvents = DialogEvents {
        owner,
        kind,
        selection: Rc::clone(&selection),
    }
    .into();
    // SAFETY: The dialog and sink live through Show. Unadvise runs both on
    // success and when the user cancels or the dialog fails.
    let shown = unsafe {
        let cookie = dialog.Advise(&events).map_err(dialog_error)?;
        let shown = dialog.Show(Some(ComWindow(owner)));
        let unadvised = dialog.Unadvise(cookie);
        if shown.is_ok() {
            unadvised.map_err(dialog_error)?;
        }
        shown
    };
    match shown {
        Ok(()) => selection
            .borrow_mut()
            .take()
            .map(Some)
            .ok_or_else(|| "Windows dialog returned without confirming a file choice".into()),
        Err(error) if error.code() == HRESULT::from_win32(ERROR_CANCELLED) => Ok(None),
        Err(error) => Err(dialog_error(error)),
    }
}

fn bound_open(dialog: &IFileDialog) -> windows::core::Result<Selection> {
    // SAFETY: The Shell documents GetResults during OnFileOk.
    unsafe {
        let result = dialog.cast::<IFileOpenDialog>()?.GetResults()?;
        let requested = result.GetCount()?;
        let available = remaining_handles();
        let entries = (0..requested.min(MAX_HANDLES as u32))
            .filter_map(|index| {
                let path = shell_path(&result.GetItemAt(index).ok()?).ok()?;
                Entry::open_picked(&path).ok()
            })
            .take(available)
            .collect();
        Ok(Selection { requested, entries })
    }
}

fn bound_folder(dialog: &IFileDialog) -> Option<Entry> {
    // SAFETY: The Shell documents GetResult during OnFileOk.
    let item = unsafe { dialog.GetResult() }.ok()?;
    let path = shell_path(&item).ok()?;
    Entry::for_folder(path).ok()
}

pub(super) struct Destination {
    parent: Directory,
    parent_path: PathBuf,
    name: String,
    target: Target,
}

enum Target {
    Existing(File),
    New(OsString),
}

impl Destination {
    pub(super) fn bind(path: &Path) -> io::Result<Self> {
        let parent_path = path.parent().ok_or(io::ErrorKind::InvalidInput)?;
        let leaf = path.file_name().ok_or(io::ErrorKind::InvalidInput)?;
        let name = leaf.to_string_lossy().into_owned();
        let parent = Directory::open(parent_path)?;
        let target = match parent.open_for_export(leaf) {
            Ok(file) => {
                single_link(&file)?;
                Target::Existing(file)
            }
            Err(error) if error.kind() == io::ErrorKind::NotFound => Target::New(leaf.to_owned()),
            Err(error) => return Err(error),
        };
        Ok(Self {
            parent,
            parent_path: parent_path.to_owned(),
            name,
            target,
        })
    }

    pub(super) fn name(&self) -> &str {
        &self.name
    }

    pub(super) fn path(&self) -> PathBuf {
        self.parent_path.join(&self.name)
    }

    pub(super) fn open(&self) -> io::Result<File> {
        // This comparison is only an extra refusal. Opening a new file still
        // uses the held parent, never the directory reached by this lookup.
        if Directory::open(&self.parent_path)?.id()? != self.parent.id()? {
            return Err(io::Error::other(
                "the destination folder changed; choose Save As again to confirm it",
            ));
        }
        match &self.target {
            Target::Existing(file) => {
                single_link(file)?;
                file.try_clone()
            }
            Target::New(leaf) => self.parent.create_file(leaf).map_err(|error| {
                if error.kind() == io::ErrorKind::AlreadyExists {
                    io::Error::new(
                        error.kind(),
                        "a file appeared at this destination; choose Save As again to confirm it",
                    )
                } else {
                    error
                }
            }),
        }
    }
}

fn bound_save(dialog: &IFileDialog, owner: HWND) -> crate::Result<Option<Destination>> {
    // SAFETY: The Shell documents GetResult during OnFileOk.
    let path =
        shell_path(&unsafe { dialog.GetResult() }.map_err(dialog_error)?).map_err(dialog_error)?;
    let choice = Destination::bind(&path).map_err(|error| format!("Cannot save here: {error}"))?;
    if matches!(choice.target, Target::Existing(_)) {
        let name = path.file_name().unwrap().to_string_lossy();
        let accepted = message_box(
            owner,
            "Confirm Save As",
            &format!("A file named “{name}” already exists. Do you want to replace its contents?"),
            MB_YESNO | MB_ICONWARNING | MB_DEFBUTTON2,
        );
        if accepted != IDYES {
            return Ok(None);
        }
    }
    Ok(Some(choice))
}

fn shell_path(item: &IShellItem) -> windows::core::Result<PathBuf> {
    // SAFETY: The Shell allocates the display name in COM task memory. Copy
    // the complete UTF-16 path before freeing the allocation.
    unsafe {
        let raw = item.GetDisplayName(SIGDN_FILESYSPATH)?;
        let path = PathBuf::from(OsString::from_wide(raw.as_wide()));
        CoTaskMemFree(Some(raw.0.cast()));
        Ok(path)
    }
}

fn dialog_owner(dialog: &IFileDialog, fallback: HWND) -> HWND {
    // SAFETY: GetWindow borrows a handle owned by the live Shell dialog.
    let window = dialog
        .cast::<IOleWindow>()
        .and_then(|window| unsafe { window.GetWindow() });
    window.map_or(fallback, |window| window.0)
}

fn dialog_error(error: Error) -> String {
    format!("Windows file dialog failed: {error}")
}

fn message_box(owner: HWND, title: &str, text: &str, style: u32) -> i32 {
    if crate::effects::modal_ui_allowed("message box").is_err() {
        return 0;
    }
    let title = title.encode_utf16().chain([0]).collect::<Vec<_>>();
    let text = text.encode_utf16().chain([0]).collect::<Vec<_>>();
    // SAFETY: Both UTF-16 strings stay live through the owned modal dialog.
    unsafe { MessageBoxW(owner, text.as_ptr(), title.as_ptr(), style) }
}

pub(super) fn save_error(owner: HWND, error: &str) {
    message_box(owner, "Save As", error, MB_OK | MB_ICONERROR);
}

#[implement(IFileDialogEvents)]
struct DialogEvents {
    owner: HWND,
    kind: Kind,
    selection: Rc<RefCell<Option<Choice>>>,
}

#[allow(non_snake_case)]
impl IFileDialogEvents_Impl for DialogEvents_Impl {
    fn OnFileOk(&self, dialog: Ref<IFileDialog>) -> windows::core::Result<()> {
        self.selection.borrow_mut().take();
        let dialog = dialog.ok()?;
        let owner = dialog_owner(dialog, self.owner);
        let result = match self.kind {
            Kind::Open => bound_open(dialog)
                .map(Choice::Open)
                .map(Some)
                .map_err(dialog_error),
            Kind::Folder => Ok(Some(Choice::Folder(bound_folder(dialog)))),
            Kind::Save => bound_save(dialog, owner).map(|choice| choice.map(Choice::Save)),
        };
        match result {
            Ok(Some(choice)) => {
                self.selection.replace(Some(choice));
                Ok(())
            }
            Ok(None) => Err(Error::from_hresult(S_FALSE)),
            Err(error) => {
                match self.kind {
                    Kind::Open => {
                        message_box(owner, "Open", &error, MB_OK | MB_ICONERROR);
                    }
                    Kind::Save => save_error(owner, &error),
                    Kind::Folder => unreachable!("a folder refusal is delivered to the app"),
                }
                Err(Error::from_hresult(S_FALSE))
            }
        }
    }

    fn OnFolderChanging(
        &self,
        _: Ref<IFileDialog>,
        _: Ref<IShellItem>,
    ) -> windows::core::Result<()> {
        Ok(())
    }

    fn OnFolderChange(&self, _: Ref<IFileDialog>) -> windows::core::Result<()> {
        Ok(())
    }

    fn OnSelectionChange(&self, _: Ref<IFileDialog>) -> windows::core::Result<()> {
        Ok(())
    }

    fn OnShareViolation(
        &self,
        _: Ref<IFileDialog>,
        _: Ref<IShellItem>,
    ) -> windows::core::Result<FDE_SHAREVIOLATION_RESPONSE> {
        Ok(FDESVR_DEFAULT)
    }

    fn OnTypeChange(&self, _: Ref<IFileDialog>) -> windows::core::Result<()> {
        Ok(())
    }

    fn OnOverwrite(
        &self,
        _: Ref<IFileDialog>,
        _: Ref<IShellItem>,
    ) -> windows::core::Result<FDE_OVERWRITE_RESPONSE> {
        Ok(FDEOR_DEFAULT)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Scratch(PathBuf);

    impl Scratch {
        fn new() -> Self {
            let root = std::env::temp_dir().join(format!(
                "roc-picker-tests-{}-{}",
                std::process::id(),
                super::super::files::next_token()
            ));
            std::fs::create_dir(&root).unwrap();
            Self(root)
        }
    }

    impl Drop for Scratch {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    #[test]
    fn confirming_open_keeps_the_object_after_its_name_is_reused() {
        let scratch = Scratch::new();
        let path = scratch.0.join("chosen.txt");
        std::fs::write(&path, b"chosen").unwrap();
        let entry = Entry::open_picked(&path).unwrap();
        std::fs::rename(&path, scratch.0.join("moved.txt")).unwrap();
        std::fs::write(&path, b"replacement").unwrap();

        assert_eq!(entry.read_range(0, 6).unwrap(), b"chosen");
    }

    #[test]
    fn declining_overwrite_or_cancelling_save_leaves_no_changes() {
        let scratch = Scratch::new();
        let existing = scratch.0.join("existing.txt");
        let missing = scratch.0.join("missing.txt");
        std::fs::write(&existing, b"existing").unwrap();
        drop(Destination::bind(&existing).unwrap());
        drop(Destination::bind(&missing).unwrap());
        assert_eq!(std::fs::read(existing).unwrap(), b"existing");
        assert!(!missing.exists());
    }

    #[test]
    fn overwrite_uses_the_file_held_before_confirmation() {
        use std::io::Write;

        let scratch = Scratch::new();
        let path = scratch.0.join("chosen.txt");
        std::fs::write(&path, b"chosen").unwrap();
        let target = Destination::bind(&path).unwrap();
        assert!(std::fs::rename(&path, scratch.0.join("other.txt")).is_err());
        assert!(std::fs::write(&path, b"unconfirmed").is_err());

        let mut file = target.open().unwrap();
        file.set_len(0).unwrap();
        file.write_all(b"exported").unwrap();
        drop(file);
        drop(target);
        assert_eq!(std::fs::read(path).unwrap(), b"exported");
    }

    #[test]
    fn new_destination_uses_exclusive_create_and_leaves_a_late_arrival_intact() {
        use std::io::Write;

        let scratch = Scratch::new();
        let collision = scratch.0.join("late.txt");
        let target = Destination::bind(&collision).unwrap();
        assert!(!collision.exists());
        std::fs::write(&collision, b"late arrival").unwrap();
        assert_eq!(
            target.open().unwrap_err().kind(),
            io::ErrorKind::AlreadyExists
        );
        assert_eq!(std::fs::read(&collision).unwrap(), b"late arrival");

        let fresh = scratch.0.join("fresh.txt");
        let target = Destination::bind(&fresh).unwrap();
        target.open().unwrap().write_all(b"exported").unwrap();
        drop(target);
        assert_eq!(std::fs::read(&fresh).unwrap(), b"exported");
    }

    #[test]
    fn new_destination_refuses_a_replaced_parent() {
        let scratch = Scratch::new();
        let earlier = scratch.0.join("selected");
        let moved = scratch.0.join("previous");
        std::fs::create_dir(&earlier).unwrap();
        let target = Destination::bind(&earlier.join("new.txt")).unwrap();
        std::fs::rename(&earlier, &moved).unwrap();
        std::fs::create_dir(&earlier).unwrap();
        assert!(target.open().is_err());
        assert!(!moved.join("new.txt").exists());
        assert!(!earlier.join("new.txt").exists());
    }

    #[test]
    fn refuses_existing_hardlinks_and_ambiguous_leaf_names() {
        let scratch = Scratch::new();
        let real = scratch.0.join("real.txt");
        let other = scratch.0.join("hard-link.txt");
        std::fs::write(&real, b"original").unwrap();
        std::fs::hard_link(&real, &other).unwrap();

        assert!(Destination::bind(&other).is_err());
        for name in ["real.txt:stream", "NUL.txt", "file.txt.", "file.txt "] {
            assert!(Destination::bind(&scratch.0.join(name)).is_err(), "{name}");
        }
        assert_eq!(std::fs::read(real).unwrap(), b"original");
    }

    /// How the test's own event sink resolves one Show.
    #[derive(Clone, Copy)]
    enum Act {
        /// Press the dialog's OK button once it has opened its folder.
        Confirm,
        /// Press OK, then answer the overwrite confirmation it raises.
        ConfirmAnswering(i32),
        /// Close the dialog from inside its first event, as a user cancel.
        Cancel,
    }

    const CONFIRM_SAVE_AS: &str = "Confirm Save As";

    /// Drives a Common Item Dialog through its own event sink instead of a
    /// person: the first OnFolderChange means the dialog is live, so the sink
    /// either closes it as cancelled or posts OK to the window the dialog
    /// itself reports. A watchdog closes anything still open on this thread
    /// after a deadline, so the test fails rather than waiting for a human.
    #[implement(IFileDialogEvents)]
    struct Automation {
        act: Act,
        started: std::cell::Cell<bool>,
        window: std::sync::Arc<std::sync::atomic::AtomicIsize>,
    }

    #[allow(non_snake_case)]
    impl IFileDialogEvents_Impl for Automation_Impl {
        fn OnFileOk(&self, _: Ref<IFileDialog>) -> windows::core::Result<()> {
            Ok(())
        }

        fn OnFolderChanging(
            &self,
            _: Ref<IFileDialog>,
            _: Ref<IShellItem>,
        ) -> windows::core::Result<()> {
            Ok(())
        }

        fn OnFolderChange(&self, dialog: Ref<IFileDialog>) -> windows::core::Result<()> {
            use windows_sys::Win32::UI::WindowsAndMessaging::{IDOK, PostMessageW, WM_COMMAND};

            if self.started.replace(true) {
                return Ok(());
            }
            let dialog = dialog.ok()?;
            let window = dialog_owner(dialog, std::ptr::null_mut());
            self.window
                .store(window as isize, std::sync::atomic::Ordering::SeqCst);
            match self.act {
                // SAFETY: The Shell documents Close from inside event handlers.
                Act::Cancel => unsafe { dialog.Close(HRESULT::from_win32(ERROR_CANCELLED)) },
                Act::Confirm | Act::ConfirmAnswering(_) => {
                    // SAFETY: The window is the live dialog that raised this
                    // event; the posted OK runs after the handler returns.
                    unsafe { PostMessageW(window, WM_COMMAND, IDOK as usize, 0) };
                    Ok(())
                }
            }
        }

        fn OnSelectionChange(&self, _: Ref<IFileDialog>) -> windows::core::Result<()> {
            Ok(())
        }

        fn OnShareViolation(
            &self,
            _: Ref<IFileDialog>,
            _: Ref<IShellItem>,
        ) -> windows::core::Result<FDE_SHAREVIOLATION_RESPONSE> {
            Ok(FDESVR_DEFAULT)
        }

        fn OnTypeChange(&self, _: Ref<IFileDialog>) -> windows::core::Result<()> {
            Ok(())
        }

        fn OnOverwrite(
            &self,
            _: Ref<IFileDialog>,
            _: Ref<IShellItem>,
        ) -> windows::core::Result<FDE_OVERWRITE_RESPONSE> {
            Ok(FDEOR_DEFAULT)
        }
    }

    fn window_title(window: HWND) -> String {
        use windows_sys::Win32::UI::WindowsAndMessaging::GetWindowTextW;

        let mut buffer = [0u16; 128];
        // SAFETY: The buffer length is passed with the buffer.
        let count = unsafe { GetWindowTextW(window, buffer.as_mut_ptr(), buffer.len() as i32) };
        String::from_utf16_lossy(&buffer[..count.max(0) as usize])
    }

    /// Visible top-level windows of one thread, owned popups included.
    fn thread_windows(thread: u32) -> Vec<HWND> {
        use windows_sys::Win32::Foundation::LPARAM;
        use windows_sys::Win32::UI::WindowsAndMessaging::{EnumThreadWindows, IsWindowVisible};

        unsafe extern "system" fn collect(window: HWND, found: LPARAM) -> i32 {
            // SAFETY: `found` is the vector borrowed for this enumeration.
            unsafe {
                if IsWindowVisible(window) != 0 {
                    (*(found as *mut Vec<HWND>)).push(window);
                }
            }
            1
        }
        let mut found = Vec::new();
        // SAFETY: The callback only appends to `found`, which outlives the call.
        unsafe { EnumThreadWindows(thread, Some(collect), &mut found as *mut _ as LPARAM) };
        found
    }

    /// Shows `dialog` with the production sink and resolves it unattended.
    fn drive(dialog: &IFileDialog, kind: Kind, act: Act) -> Option<Choice> {
        use std::sync::atomic::{AtomicBool, AtomicIsize, Ordering};
        use std::sync::{Arc, mpsc};
        use std::time::{Duration, Instant};
        use windows_sys::Win32::System::Threading::GetCurrentThreadId;
        use windows_sys::Win32::UI::WindowsAndMessaging::{
            IDCANCEL, IDNO, IsWindow, PostMessageW, WM_CLOSE, WM_COMMAND,
        };

        const DEADLINE: Duration = Duration::from_secs(30);
        // SAFETY: GetCurrentThreadId has no preconditions.
        let thread = unsafe { GetCurrentThreadId() };
        let window = Arc::new(AtomicIsize::new(0));
        let sink: IFileDialogEvents = Automation {
            act,
            started: std::cell::Cell::new(false),
            window: Arc::clone(&window),
        }
        .into();
        let fired = Arc::new(AtomicBool::new(false));
        let (done, finished) = mpsc::channel::<()>();
        let helper = {
            let fired = Arc::clone(&fired);
            std::thread::spawn(move || {
                let deadline = Instant::now() + DEADLINE;
                let finished_by = |until: Instant| {
                    !matches!(
                        finished.recv_timeout(until.saturating_duration_since(Instant::now())),
                        Err(mpsc::RecvTimeoutError::Timeout)
                    )
                };
                if let Act::ConfirmAnswering(answer) = act {
                    // The overwrite prompt is a modal message box owned by the
                    // dialog on the test thread, titled by this module.
                    let confirm = loop {
                        if let Some(confirm) = thread_windows(thread)
                            .into_iter()
                            .find(|&found| window_title(found) == CONFIRM_SAVE_AS)
                        {
                            break Some(confirm);
                        }
                        if Instant::now() >= deadline
                            || finished_by(Instant::now() + Duration::from_millis(20))
                        {
                            break None;
                        }
                    };
                    if let Some(confirm) = confirm {
                        // SAFETY: The box belongs to this test's Save As flow.
                        unsafe { PostMessageW(confirm, WM_COMMAND, answer as usize, 0) };
                        if answer == IDNO {
                            // Declining keeps Save As open; cancel it once the
                            // prompt has returned to the dialog.
                            // SAFETY: IsWindow only inspects the handle.
                            while unsafe { IsWindow(confirm) } != 0 && Instant::now() < deadline {
                                std::thread::sleep(Duration::from_millis(20));
                            }
                            let dialog = window.load(Ordering::SeqCst) as HWND;
                            // SAFETY: The dialog window reported itself above.
                            unsafe { PostMessageW(dialog, WM_COMMAND, IDCANCEL as usize, 0) };
                        }
                    }
                }
                if finished_by(deadline) {
                    return;
                }
                fired.store(true, Ordering::SeqCst);
                loop {
                    for open in thread_windows(thread) {
                        // SAFETY: Only this test's dialogs live on its thread;
                        // an overwrite prompt has no Cancel, so it gets No.
                        unsafe {
                            if window_title(open) == CONFIRM_SAVE_AS {
                                PostMessageW(open, WM_COMMAND, IDNO as usize, 0);
                            } else {
                                PostMessageW(open, WM_COMMAND, IDCANCEL as usize, 0);
                                PostMessageW(open, WM_CLOSE, 0, 0);
                            }
                        }
                    }
                    if finished_by(Instant::now() + Duration::from_millis(500)) {
                        return;
                    }
                }
            })
        };
        // SAFETY: The test sink lives through Show and is unadvised after it.
        let cookie = unsafe { dialog.Advise(&sink) }.unwrap();
        let shown = show(std::ptr::null_mut(), dialog, kind);
        drop(done);
        helper.join().unwrap();
        // SAFETY: The cookie came from Advise on this dialog.
        unsafe { dialog.Unadvise(cookie) }.unwrap();
        assert!(
            !fired.load(Ordering::SeqCst),
            "the Common Item Dialog was still open after {DEADLINE:?}; the watchdog closed it"
        );
        shown.unwrap()
    }

    #[test]
    #[ignore = "opens real Shell dialogs, which need an interactive desktop session"]
    fn common_item_dialog_confirms_and_cancels_through_the_shell() {
        let _modal = crate::effects::allow_modal_ui_for_test();
        use std::io::Write;
        use std::os::windows::ffi::OsStrExt;
        use windows::Win32::UI::Shell::SHCreateItemFromParsingName;
        use windows::core::w;
        use windows_sys::Win32::UI::WindowsAndMessaging::IDNO;

        const TITLE: PCWSTR = w!("Roc native picker contract");
        let scratch = Scratch::new();
        let file = scratch.0.join("chosen.txt");
        std::fs::write(&file, b"chosen").unwrap();
        let directory = scratch
            .0
            .as_os_str()
            .encode_wide()
            .chain([0])
            .collect::<Vec<_>>();

        let _apartment = Apartment::sta().unwrap();
        // SAFETY: The test owns the COM apartment and all string parameters.
        unsafe {
            let folder: IShellItem =
                SHCreateItemFromParsingName(PCWSTR(directory.as_ptr()), None).unwrap();
            let native: IFileOpenDialog =
                CoCreateInstance(&FileOpenDialog, None, CLSCTX_INPROC_SERVER).unwrap();
            native
                .SetOptions(native.GetOptions().unwrap() | COMMON_OPTIONS)
                .unwrap();
            native.SetTitle(TITLE).unwrap();
            native.SetFolder(&folder).unwrap();
            native.SetFileName(w!("chosen.txt")).unwrap();
            let choice = drive(&native, Kind::Open, Act::Confirm);
            let Some(Choice::Open(opened)) = choice else {
                panic!("Open did not return the confirmed selection");
            };
            assert_eq!(opened.requested, 1);
            assert_eq!(opened.entries[0].read_range(0, 6).unwrap(), b"chosen");
            drop(opened);

            let selected = scratch.0.join("selected-folder");
            let moved = scratch.0.join("moved-folder");
            std::fs::create_dir(&selected).unwrap();
            std::fs::write(selected.join("proof.txt"), b"confirmed").unwrap();
            // OK with a subfolder name typed navigates into it instead of
            // choosing it, so open the dialog inside the folder to choose:
            // OK with an empty name then picks the current folder. Each Show
            // gets a fresh dialog, as in production.
            let wide = selected
                .as_os_str()
                .encode_wide()
                .chain([0])
                .collect::<Vec<_>>();
            let chosen: IShellItem =
                SHCreateItemFromParsingName(PCWSTR(wide.as_ptr()), None).unwrap();
            let folder_dialog = || -> IFileOpenDialog {
                let native: IFileOpenDialog =
                    CoCreateInstance(&FileOpenDialog, None, CLSCTX_INPROC_SERVER).unwrap();
                native
                    .SetOptions(native.GetOptions().unwrap() | COMMON_OPTIONS | FOS_PICKFOLDERS)
                    .unwrap();
                native
                    .SetTitle(w!("Roc native folder picker contract"))
                    .unwrap();
                native.SetFolder(&chosen).unwrap();
                native
            };
            assert!(drive(&folder_dialog(), Kind::Folder, Act::Cancel).is_none());

            let choice = drive(&folder_dialog(), Kind::Folder, Act::Confirm);
            let Some(Choice::Folder(Some(entry))) = choice else {
                panic!("Folder picker did not retain the confirmed directory");
            };
            std::fs::rename(&selected, &moved).unwrap();
            std::fs::create_dir(&selected).unwrap();
            std::fs::write(selected.join("proof.txt"), b"substitute").unwrap();
            // Bind the app token only after the confirmed path has been reused.
            let (record, tokens) = super::super::files::folder_record(Some(entry));
            assert_eq!(&record[..8], &[1, 0, 0, 0, 0, 0, 0, 0]);
            let entry = super::super::files::resolve(tokens[0]).unwrap();
            super::super::files::discard_entries(tokens);
            let (files, flags) = entry
                .folder
                .unwrap()
                .list(16, &[], &std::sync::atomic::AtomicBool::new(false))
                .unwrap();
            assert_eq!(flags, 0);
            assert_eq!(files.len(), 1);
            assert_eq!(files[0].read_range(0, 9).unwrap(), b"confirmed");

            let save_dialog = |name: PCWSTR| -> IFileDialog {
                let native: IFileDialog =
                    CoCreateInstance(&FileSaveDialog, None, CLSCTX_INPROC_SERVER).unwrap();
                native
                    .SetOptions(COMMON_OPTIONS | FOS_NOTESTFILECREATE)
                    .unwrap();
                native.SetTitle(TITLE).unwrap();
                native.SetFolder(&folder).unwrap();
                native.SetFileName(name).unwrap();
                native
            };
            assert!(drive(&save_dialog(w!("chosen.txt")), Kind::Save, Act::Cancel).is_none());
            assert_eq!(std::fs::read(&file).unwrap(), b"chosen");

            assert!(
                drive(
                    &save_dialog(w!("chosen.txt")),
                    Kind::Save,
                    Act::ConfirmAnswering(IDNO),
                )
                .is_none()
            );
            assert_eq!(std::fs::read(&file).unwrap(), b"chosen");

            let choice = drive(
                &save_dialog(w!("chosen.txt")),
                Kind::Save,
                Act::ConfirmAnswering(IDYES),
            );
            let Some(Choice::Save(destination)) = choice else {
                panic!("Save As did not return the confirmed destination");
            };
            let mut output = destination.open().unwrap();
            output.set_len(0).unwrap();
            output.write_all(b"updated").unwrap();
            drop(output);
            drop(destination);
            assert_eq!(std::fs::read(file).unwrap(), b"updated");
            let choice = drive(&save_dialog(w!("new.txt")), Kind::Save, Act::Confirm);
            let Some(Choice::Save(destination)) = choice else {
                panic!("Save As did not return the confirmed destination");
            };
            let new_file = scratch.0.join("new.txt");
            assert!(!new_file.exists());
            destination.open().unwrap().write_all(b"new").unwrap();
            assert_eq!(std::fs::read(new_file).unwrap(), b"new");
        }
    }

    #[test]
    fn native_callback_preserves_the_hresult_that_refuses_a_choice() {
        let error = Error::from_hresult(S_FALSE);
        let result: windows::core::Result<()> = Err(error);
        assert_eq!(HRESULT::from(result), S_FALSE);
    }

    #[test]
    fn parse_filters_accepts_valid_specs_and_skips_invalid_entries() {
        let attr = concat!(
            "Spreadsheets\t.xlsx,xls,csv\n",
            "Data\tjson-ld,my_ext\n",
            "MissingTab\n",
            "\tcsv\n",
            "BadExts\t*.csv,a;b,dir/ext,.,\n",
            "Mixed\t*.bad,.txt, \n",
        );
        let parsed = parse_filters(attr);
        assert_eq!(
            parsed,
            vec![
                FileFilter {
                    label: "Spreadsheets".into(),
                    extensions: vec!["xlsx".into(), "xls".into(), "csv".into()],
                },
                FileFilter {
                    label: "Data".into(),
                    extensions: vec!["json-ld".into(), "my_ext".into()],
                },
                FileFilter {
                    label: "Mixed".into(),
                    extensions: vec!["txt".into()],
                },
            ]
        );
        assert_eq!(
            filter_specs(&parsed),
            vec![
                ("Spreadsheets".into(), "*.xlsx;*.xls;*.csv".into()),
                ("Data".into(), "*.json-ld;*.my_ext".into()),
                ("Mixed".into(), "*.txt".into()),
            ]
        );
        assert!(parse_filters("").is_empty());
    }

    #[test]
    fn destination_retains_leaf_name_and_sanitizes_default_extensions() {
        let scratch = Scratch::new();
        let target = scratch.0.join("series-chart.png");
        let bound = Destination::bind(&target).unwrap();
        assert_eq!(bound.name(), "series-chart.png");
        assert_eq!(sanitize_extension(".png"), Some("png".into()));
        assert_eq!(sanitize_extension("svg"), Some("svg".into()));
        assert_eq!(sanitize_extension("..bad/ext"), None);
        assert_eq!(sanitize_extension(" "), None);
    }
}
