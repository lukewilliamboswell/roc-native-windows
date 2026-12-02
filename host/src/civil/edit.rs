use crate::Result;
use crate::accessibility::NativeHelp;
use crate::civil::{self, CivilFormat, Kind, Value};
use crate::style::native::{Paint, StyledWindow};
use crate::view::composing;
use crate::win32::{child, set_text, wide, window_text};
use windows_sys::Win32::Foundation::HWND;
use windows_sys::Win32::Graphics::Gdi::HFONT;
use windows_sys::Win32::System::SystemServices::{SS_LEFT, SS_NOPREFIX};
use windows_sys::Win32::UI::Controls::EM_SETCUEBANNER;
use windows_sys::Win32::UI::WindowsAndMessaging::{
    BS_PUSHBUTTON, DestroyWindow, SendMessageW, WS_TABSTOP,
};
use windows_sys::core::w;

pub(crate) enum Commit {
    Clean,
    Edited,
    Changed(Value),
}

pub(crate) struct CivilEdit {
    kind: Kind,
    format: CivilFormat,
    committed: Value,
    invalid: bool,
    pending_restore: bool,
    help: String,
    native_help: NativeHelp,
    pub(crate) note: HWND,
    pub(crate) chooser: Option<HWND>,
    note_style: Option<StyledWindow>,
}

impl CivilEdit {
    pub(crate) fn new(parent: HWND, edit: HWND, font: HFONT, kind: Kind) -> Result<Self> {
        let mut entry = Self {
            kind,
            format: civil::native::format(kind),
            committed: Value::Unset,
            invalid: false,
            pending_restore: false,
            help: String::new(),
            native_help: NativeHelp::new(edit)?,
            note: child(parent, font, 0, w!("STATIC"), SS_LEFT | SS_NOPREFIX)?,
            note_style: None,
            chooser: None,
        };
        if kind == Kind::Date {
            let button = child(
                parent,
                font,
                0,
                w!("BUTTON"),
                WS_TABSTOP | BS_PUSHBUTTON as u32,
            )?;
            set_text(button, "Choose date");
            entry.chooser = Some(button);
        }
        entry.refresh_note(edit);
        Ok(entry)
    }

    pub(crate) fn font(&self, font: HFONT) {
        crate::native::set_font(self.note, font, false);
        if let Some(button) = self.chooser {
            crate::native::set_font(button, font, false);
        }
    }

    pub(crate) fn style(&mut self, paint: Paint) -> Result<()> {
        if let Some(style) = &mut self.note_style {
            style.update(paint);
        } else {
            self.note_style = Some(StyledWindow::new(self.note, paint)?);
        }
        Ok(())
    }

    pub(crate) fn refresh_locale(&mut self, hwnd: HWND) {
        let previous = self.format.format(self.committed);
        let clean = !self.invalid && window_text(hwnd) == previous && !composing(hwnd);
        self.format = civil::native::format(self.kind);
        if clean {
            self.restore(hwnd);
        } else {
            self.refresh_note(hwnd);
        }
    }

    pub(crate) fn value(&self) -> Value {
        self.committed
    }

    pub(crate) fn set_value(&mut self, hwnd: HWND, value: Value) {
        if value != self.committed {
            self.committed = value;
            if composing(hwnd) {
                self.pending_restore = true;
            } else {
                self.restore(hwnd);
            }
        }
    }

    pub(crate) fn apply_value(&mut self, hwnd: HWND) {
        if composing(hwnd) {
            self.pending_restore = true;
        } else {
            self.restore(hwnd);
        }
    }

    pub(crate) fn settle(&mut self, hwnd: HWND) {
        if self.pending_restore && !composing(hwnd) {
            self.restore(hwnd);
        }
    }

    pub(crate) fn needs_commit(&self, hwnd: HWND) -> bool {
        self.invalid || window_text(hwnd) != self.format.format(self.committed)
    }

    pub(crate) fn commit(&mut self, hwnd: HWND) -> Commit {
        if !self.needs_commit(hwnd) {
            return Commit::Clean;
        }
        match self.format.parse(&window_text(hwnd)) {
            Ok(value) => {
                if value == self.committed {
                    // Enter still belongs to the editor after reconciling an edited draft.
                    self.restore(hwnd);
                    Commit::Edited
                } else {
                    Commit::Changed(value)
                }
            }
            Err(_) => {
                self.invalid = true;
                self.refresh_note(hwnd);
                Commit::Edited
            }
        }
    }

    pub(crate) fn cancel(&mut self, hwnd: HWND) -> bool {
        if self.needs_commit(hwnd) {
            self.restore(hwnd);
            true
        } else {
            false
        }
    }

    fn restore(&mut self, hwnd: HWND) {
        self.pending_restore = false;
        let text = self.format.format(self.committed);
        if window_text(hwnd) != text {
            set_text(hwnd, &text);
        }
        self.invalid = false;
        self.refresh_note(hwnd);
    }

    pub(crate) fn help(&self) -> &str {
        &self.help
    }

    pub(crate) fn announce_help(&mut self) {
        self.native_help.announce();
    }

    pub(crate) fn invalid(&self) -> bool {
        self.invalid
    }

    fn refresh_note(&mut self, edit: HWND) {
        let example = self.format.example();
        let help = if self.invalid {
            let value = match self.kind {
                Kind::Date => "date",
                Kind::Time => "time",
            };
            format!("Enter a valid {value}. Example {example}")
        } else {
            format!("Example {example}")
        };
        if self.help != help {
            set_text(self.note, &help);
            self.native_help.update(&help);
            self.help = help;
        }
        let cue = wide(&example);
        // SAFETY: This message copies the live terminated UTF-16 caption synchronously.
        unsafe { SendMessageW(edit, EM_SETCUEBANNER, 0, cue.as_ptr() as isize) };
    }
}

impl Drop for CivilEdit {
    fn drop(&mut self) {
        // SAFETY: This child is owned by the editor and lives on its UI thread.
        unsafe {
            if let Some(button) = self.chooser {
                DestroyWindow(button);
            }
            DestroyWindow(self.note);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::test_host::{CONTENT, TestHost};
    use windows_sys::Win32::Graphics::Gdi::{DEFAULT_GUI_FONT, GetStockObject};
    use windows_sys::Win32::UI::WindowsAndMessaging::ES_AUTOHSCROLL;

    const LIGHT: &str = "light;0,120,215;system;system";

    #[test]
    fn civil_edit_commits_valid_drafts_flags_invalid_ones_and_cancels() {
        let host = TestHost::mount(LIGHT, |c| {
            c.element(3, CONTENT, 0, "ui-vstack");
        });
        // SAFETY: `DEFAULT_GUI_FONT` is a stock GDI object that needs no deletion.
        let font = unsafe { GetStockObject(DEFAULT_GUI_FONT) as HFONT };
        let edit = child(
            host.window(),
            font,
            0,
            w!("EDIT"),
            WS_TABSTOP | ES_AUTOHSCROLL as u32,
        )
        .unwrap();
        let mut civil = CivilEdit::new(host.window(), edit, font, Kind::Date).unwrap();
        assert!(civil.chooser.is_some());
        assert!(!civil.invalid());
        assert!(!civil.needs_commit(edit));
        assert!(matches!(civil.commit(edit), Commit::Clean));

        // Typing a valid ISO date produces Commit::Changed.
        set_text(edit, "2026-03-14");
        assert!(civil.needs_commit(edit));
        let committed = match civil.commit(edit) {
            Commit::Changed(value @ Value::Date { year, month, day }) => {
                assert_eq!((year, month, day), (2026, 3, 14));
                value
            }
            _ => panic!("expected Commit::Changed(Date)"),
        };
        civil.set_value(edit, committed);
        assert!(!civil.needs_commit(edit));

        // Typing an invalid draft flags invalid and updates the help note.
        set_text(edit, "not-a-date");
        assert!(matches!(civil.commit(edit), Commit::Edited));
        assert!(civil.invalid());
        assert!(civil.help().contains("Enter a valid date"));

        // Cancelling restores the committed value and clears the invalid state.
        assert!(civil.cancel(edit));
        assert!(!civil.invalid());
        assert!(!civil.needs_commit(edit));
        assert!(!civil.cancel(edit));

        // Time editors omit the date chooser button and accept ISO times.
        let time_edit = child(
            host.window(),
            font,
            0,
            w!("EDIT"),
            WS_TABSTOP | ES_AUTOHSCROLL as u32,
        )
        .unwrap();
        let mut time_civil = CivilEdit::new(host.window(), time_edit, font, Kind::Time).unwrap();
        assert!(time_civil.chooser.is_none());
        set_text(time_edit, "09:45");
        assert!(matches!(
            time_civil.commit(time_edit),
            Commit::Changed(Value::Time {
                hour: 9,
                minute: 45
            })
        ));

        // SAFETY: Test-owned child edit controls live on this thread.
        unsafe {
            DestroyWindow(edit);
            DestroyWindow(time_edit);
        }
    }
}
