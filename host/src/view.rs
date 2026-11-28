use crate::Result;
use crate::accessibility::{ElementProvider, NativeName, Role, Semantics};
use crate::choice::Choices;
use crate::civil::{Kind as CivilKind, Value as CivilValue};
use crate::civil_calendar::native::Origin as CalendarOrigin;
use crate::civil_edit::{CivilEdit, Commit as CivilCommit};
use crate::command_icon::ButtonIcon;
use crate::display_preferences::DisplayPreferences;
use crate::grid::{self, MountedGrid};
#[cfg(test)]
use crate::layout::Placement;
pub(crate) use crate::layout::scale;
use crate::layout::{
    Cached, Change, Civil, Detail, Font, Item, Layout, Leaf, Measure, Memo, Natural, Source,
    TextCache, TextId,
};
use crate::list_view::{Delta, ListView};
use crate::native;
use crate::picture::{Picture, Resize};
use crate::progress::{Progress, native::ProgressBar};
use crate::raster::Pixels;
use crate::shader::{self, Inputs as ShaderInputs, ShaderView};
use crate::slider::native::Slider;
use crate::style::{
    Appearance,
    native::{FontRole, Fonts, Paint, Palette, StyledWindow},
};
use crate::surface_input::native as surface_input;
use crate::theme::{self, Brushes, ControlTheme};
use crate::toolbar::Toolbar;
use crate::tree_view::{TreeIntent, TreeProjection};
use crate::typeface::{FontRegistry, PackagedFont, Typeface};
use crate::window::{APPLY_PENDING_EDIT, enabled_flag};
use crate::window_chrome::{WindowDeclaration, native::StatusBar};
use crate::wire::{Changes, Key, Kind, Node, ROOT, Tree};
use crate::work::{self, Op};
use std::borrow::Cow;
use std::cell::RefCell;
use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::ptr::{null, null_mut};
use std::sync::Arc;
use windows_sys::Win32::Foundation::{HWND, LPARAM, LRESULT, POINT, RECT, WPARAM};
use windows_sys::Win32::Graphics::Gdi::*;
use windows_sys::Win32::System::LibraryLoader::GetModuleHandleW;
use windows_sys::Win32::System::SystemServices::{SS_ENDELLIPSIS, SS_LEFT, SS_NOPREFIX};
use windows_sys::Win32::UI::Controls::{
    BST_CHECKED, BST_INDETERMINATE, BST_UNCHECKED, CCM_SETUNICODEFORMAT, CCS_NODIVIDER,
    CCS_NOPARENTALIGN, CCS_NORESIZE, COMBOBOXINFO, EM_SETCUEBANNER, EM_SETREADONLY, EM_SETSEL,
    GetComboBoxInfo, LVM_GETHEADER, LVM_SETBKCOLOR, LVM_SETTEXTBKCOLOR, LVM_SETTEXTCOLOR,
    LVS_REPORT, LVS_SHOWSELALWAYS, LVS_SINGLESEL, TBSTYLE_FLAT, TBSTYLE_LIST, TBSTYLE_WRAPABLE,
    TCM_ADJUSTRECT, TOOLBARCLASSNAMEW, TVM_GETITEMHEIGHT, TVM_SETBKCOLOR, TVM_SETTEXTCOLOR,
    TVS_DISABLEDRAGDROP, TVS_HASBUTTONS, TVS_HASLINES, TVS_LINESATROOT, TVS_SHOWSELALWAYS,
    WC_TABCONTROLW, WC_TREEVIEWW,
};
use windows_sys::Win32::UI::HiDpi::GetDpiForWindow;
use windows_sys::Win32::UI::Input::KeyboardAndMouse::{
    GetActiveWindow, GetFocus, IsWindowEnabled, SetFocus,
};
use windows_sys::Win32::UI::Shell::{DefSubclassProc, RemoveWindowSubclass, SetWindowSubclass};
use windows_sys::Win32::UI::WindowsAndMessaging::*;
use windows_sys::core::{PCWSTR, w};

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum Control {
    Text,
    Panel,
    Button,
    FileButton,
    FileDropTarget,
    FolderButton,
    Checkbox,
    ToggleSwitch,
    AggregateCheckbox,
    Edit,
    TextArea,
    Image,
    ShaderView,
    ComboBox,
    ListBox,
    RadioGroup,
    ListView,
    DatePicker,
    TimePicker,
    DataGrid,
    Tabs,
    ProgressBar,
    Slider,
    Toolbar,
    TreeView,
}

impl Control {
    fn from_tag(tag: &str) -> Result<Option<Self>> {
        let control = match tag {
            "" | "ui-vstack" | "ui-hstack" | "ui-window-content" | "ui-dialog-content"
            | "ui-tab-panel" | "ui-image-raster" => {
                return Ok(None);
            }
            "ui-window" => return Err("Ui.window must be the single outermost element".into()),
            "ui-text" | "ui-status-text" => Self::Text,
            "ui-panel" => Self::Panel,
            "ui-button" => Self::Button,
            "ui-file-button" => Self::FileButton,
            "ui-file-drop-target" => Self::FileDropTarget,
            "ui-folder-button" => Self::FolderButton,
            "ui-checkbox" => Self::Checkbox,
            "ui-toggle-switch" => Self::ToggleSwitch,
            "ui-aggregate-checkbox" => Self::AggregateCheckbox,
            "ui-text-field" => Self::Edit,
            "textarea" => Self::TextArea,
            "ui-asset-image" | "ui-image" => Self::Image,
            "ui-shader-view" => Self::ShaderView,
            "ui-combo-box" => Self::ComboBox,
            "ui-list-box" => Self::ListBox,
            "ui-radio-group" => Self::RadioGroup,
            "ui-list-view" => Self::ListView,
            "ui-date-picker" => Self::DatePicker,
            "ui-time-picker" => Self::TimePicker,
            "ui-data-grid" => Self::DataGrid,
            "ui-tabs" => Self::Tabs,
            "ui-progress-bar" => Self::ProgressBar,
            "ui-slider" => Self::Slider,
            "ui-toolbar" => Self::Toolbar,
            "ui-tree-view" => Self::TreeView,
            _ => return Err(format!("unsupported native control {tag}")),
        };
        Ok(Some(control))
    }

    pub(crate) fn is_checkbox(self) -> bool {
        matches!(
            self,
            Self::Checkbox | Self::ToggleSwitch | Self::AggregateCheckbox
        )
    }

    pub(crate) fn is_choice(self) -> bool {
        matches!(
            self,
            Self::ComboBox | Self::ListBox | Self::RadioGroup | Self::Tabs
        )
    }

    fn theme(self) -> ControlTheme {
        match self {
            Self::Edit | Self::DatePicker | Self::TimePicker | Self::ComboBox => {
                ControlTheme::Field
            }
            // The explorer class also darkens the text area's scrollbar.
            Self::TextArea
            | Self::ListBox
            | Self::Button
            | Self::FileButton
            | Self::FolderButton
            | Self::Checkbox
            | Self::ToggleSwitch
            | Self::AggregateCheckbox
            | Self::ListView
            | Self::DataGrid
            | Self::TreeView => ControlTheme::Explorer,
            _ => ControlTheme::None,
        }
    }

    /// Controls filled like an input field rather than their container.
    fn is_field(self) -> bool {
        self.is_edit()
            || matches!(
                self,
                Self::ComboBox | Self::ListBox | Self::ListView | Self::DataGrid | Self::TreeView
            )
    }

    fn is_edit(self) -> bool {
        matches!(
            self,
            Self::Edit | Self::TextArea | Self::DatePicker | Self::TimePicker
        )
    }

    pub(crate) fn civil(self) -> Option<CivilKind> {
        match self {
            Self::DatePicker => Some(CivilKind::Date),
            Self::TimePicker => Some(CivilKind::Time),
            _ => None,
        }
    }

    fn separate_label(self) -> bool {
        matches!(
            self,
            Self::Edit
                | Self::TextArea
                | Self::ListView
                | Self::DataGrid
                | Self::Tabs
                | Self::TreeView
                | Self::ProgressBar
                | Self::Slider
                | Self::ListBox
                | Self::ComboBox
                | Self::DatePicker
                | Self::TimePicker
        )
    }

    fn class(self) -> (u32, PCWSTR, u32) {
        match self {
            Self::Toolbar => (
                0,
                TOOLBARCLASSNAMEW,
                WS_TABSTOP
                    | (CCS_NODIVIDER | CCS_NOPARENTALIGN | CCS_NORESIZE) as u32
                    | (TBSTYLE_FLAT | TBSTYLE_LIST | TBSTYLE_WRAPABLE),
            ),
            Self::Text => (0, w!("STATIC"), SS_LEFT | SS_NOPREFIX),
            Self::Panel => (0, w!("STATIC"), 0),
            Self::Button | Self::FileButton | Self::FolderButton => {
                (0, w!("BUTTON"), WS_TABSTOP | BS_PUSHBUTTON as u32)
            }
            Self::FileDropTarget => (0, w!("BUTTON"), BS_GROUPBOX as u32 | WS_CLIPSIBLINGS),
            Self::Checkbox | Self::ToggleSwitch => {
                (0, w!("BUTTON"), WS_TABSTOP | BS_AUTOCHECKBOX as u32)
            }
            Self::AggregateCheckbox => (0, w!("BUTTON"), WS_TABSTOP | BS_3STATE as u32),
            Self::Edit | Self::DatePicker | Self::TimePicker => (
                WS_EX_CLIENTEDGE,
                w!("EDIT"),
                WS_TABSTOP | ES_AUTOHSCROLL as u32,
            ),
            Self::TextArea => (
                WS_EX_CLIENTEDGE,
                w!("EDIT"),
                WS_TABSTOP
                    | WS_VSCROLL
                    | (ES_MULTILINE | ES_AUTOVSCROLL | ES_WANTRETURN | ES_READONLY) as u32,
            ),
            Self::Image | Self::ShaderView => (0, w!("STATIC"), SS_LEFT | SS_NOPREFIX),
            Self::ComboBox => (
                0,
                w!("COMBOBOX"),
                WS_TABSTOP
                    | WS_VSCROLL
                    | (CBS_DROPDOWNLIST | CBS_OWNERDRAWFIXED | CBS_HASSTRINGS) as u32,
            ),
            Self::ListBox => (
                WS_EX_CLIENTEDGE,
                w!("LISTBOX"),
                WS_TABSTOP
                    | WS_VSCROLL
                    | (LBS_NOTIFY | LBS_NOINTEGRALHEIGHT | LBS_OWNERDRAWFIXED | LBS_HASSTRINGS)
                        as u32,
            ),
            Self::RadioGroup => (WS_EX_CONTROLPARENT, w!("BUTTON"), BS_GROUPBOX as u32),
            Self::Slider => (0, w!("msctls_trackbar32"), WS_TABSTOP),
            Self::ProgressBar => (0, w!("msctls_progress32"), 0),
            Self::ListView | Self::DataGrid => (
                WS_EX_CLIENTEDGE,
                w!("SysListView32"),
                WS_TABSTOP | LVS_REPORT | LVS_SINGLESEL | LVS_SHOWSELALWAYS,
            ),
            Self::Tabs => (0, WC_TABCONTROLW, WS_TABSTOP | WS_CLIPSIBLINGS),
            Self::TreeView => (
                WS_EX_CLIENTEDGE,
                WC_TREEVIEWW,
                WS_TABSTOP
                    | TVS_HASLINES
                    | TVS_LINESATROOT
                    | TVS_HASBUTTONS
                    | TVS_SHOWSELALWAYS
                    | TVS_DISABLEDRAGDROP,
            ),
        }
    }
}

struct View {
    handle: HWND,
    label: HWND,
    native_name: Option<NativeName>,
    semantics: Option<ElementProvider>,
    civil_edit: Option<CivilEdit>,
    kind: Control,
    props: Props,
    styled: Option<StyledWindow>,
    label_style: Option<StyledWindow>,
    font_role: FontRole,
    typeface: Option<Typeface>,
    packaged_font: Option<PackagedFont>,
    label_font: HFONT,
    force_pending: bool,
    picture: Option<Picture>,
    shader: Option<Box<dyn ShaderView>>,
    choices: Choices,
    tree: TreeProjection,
    tab_owner: Option<Key>,
    combo_position: Option<(HWND, i32, i32, i32, i32)>,
    list_view: Option<ListView>,
    grid: Option<Box<dyn MountedGrid>>,
    progress: ProgressBar,
    slider: Slider,
    input_attached: bool,
    toolbar: Option<Toolbar>,
    button_icon: ButtonIcon,
    /// The (fill, text, dark) colors last applied to the native control.
    colors: Option<(u32, u32, bool)>,
    /// The brush and color of the container the control sits on.
    chrome: (HBRUSH, u32),
    /// The text last written to `label`, so arrange never reads it back.
    label_text: String,
    /// A data grid's width and status line height at the last arrange.
    grid_placed: Option<(i32, i32)>,
    /// An image's size at the last arrange, so a new raster or `fit` can
    /// be shown without laying the window out again.
    picture_size: Option<(i32, i32)>,
    /// The background a panel gives its children, as last styled.
    surface_color: Option<u32>,
    /// What a collection last synced from: its subtree revision, font,
    /// DPI and enabled state. While they hold, its rows are unchanged
    /// (data-1).
    collection_synced: Option<(u64, usize, u32, bool)>,
    /// The last of this view's windows in the sibling order, as its last
    /// arrange left it, so the next control can be put right after it.
    tail: HWND,
}

#[derive(Default)]
struct Props {
    caption: String,
    label: String,
    placeholder: String,
    enabled: bool,
    check_state: u32,
    window_default: bool,
    accent: bool,
    command_icon: String,
    editable: bool,
    ellipsize: bool,
    civil: Option<CivilValue>,
}

impl View {
    /// Whether the view reads its rows from its subtree and can sync only
    /// the rows a batch changed.
    fn is_collection(&self) -> bool {
        self.kind == Control::TreeView
            || self.kind.is_choice()
            || self.grid.is_some()
            || self.list_view.is_some()
    }

    fn new(window: HWND, font: HFONT, kind: Control) -> Result<Self> {
        let (ex, class, style) = kind.class();
        let handle = child(window, font, ex, class, style)?;
        if kind == Control::TreeView {
            // SAFETY: Configure wide notifications before inserting any items.
            unsafe { SendMessageW(handle, CCM_SETUNICODEFORMAT, 1, 0) };
        }
        if kind.is_edit() {
            // SAFETY: The new HWND belongs to this thread, with a static callback.
            if unsafe {
                SetWindowSubclass(
                    handle,
                    Some(edit_subclass),
                    1,
                    usize::from(kind != Control::Edit),
                )
            } == 0
            {
                unsafe { DestroyWindow(handle) };
                return Err("could not track input method composition".into());
            }
        }
        if kind == Control::ProgressBar {
            ProgressBar::initialize(handle);
            theme::attach_progress(handle);
        }
        if matches!(kind, Control::ListView | Control::DataGrid) {
            ListView::initialize(handle);
        }
        let list_view = if kind == Control::ListView {
            Some(ListView::default())
        } else {
            None
        };
        let toolbar = (kind == Control::Toolbar).then(|| {
            Toolbar::initialize(handle);
            Toolbar::default()
        });
        let mount_picture = || -> Result<_> {
            let picture = (kind == Control::Image)
                .then(|| Picture::new(handle))
                .transpose()?;
            let shader = (kind == Control::ShaderView)
                .then(|| shader::attach(handle))
                .transpose()?;
            let grid = (kind == Control::DataGrid).then(grid::mount).transpose()?;
            Ok((picture, shader, grid))
        };
        let (picture, shader, grid) = mount_picture().inspect_err(|_| {
            // SAFETY: The failed control mount belongs to this thread.
            unsafe { DestroyWindow(handle) };
        })?;
        let mut view = Self {
            handle,
            label: null_mut(),
            native_name: None,
            semantics: None,
            civil_edit: None,
            kind,
            styled: None,
            label_style: None,
            font_role: FontRole::Body,
            typeface: None,
            packaged_font: None,
            label_font: font,
            props: Props {
                enabled: true,
                ..Props::default()
            },
            force_pending: false,
            picture,
            shader,
            choices: Choices::default(),
            tree: TreeProjection::default(),
            tab_owner: None,
            combo_position: None,
            list_view,
            progress: ProgressBar::default(),
            slider: Slider::default(),
            input_attached: false,
            grid,
            toolbar,
            button_icon: ButtonIcon::default(),
            colors: None,
            chrome: (null_mut(), 0),
            label_text: String::new(),
            grid_placed: None,
            picture_size: None,
            surface_color: None,
            collection_synced: None,
            tail: null_mut(),
        };
        if kind.is_field()
            || matches!(
                kind,
                Control::RadioGroup | Control::FileDropTarget | Control::Tabs
            )
        {
            theme::attach_painter(handle);
        }
        if let Some(mode) = kind.civil() {
            view.civil_edit = Some(CivilEdit::new(window, handle, font, mode)?);
        }
        Ok(view)
    }

    /// Hide the control and the windows that go with it.
    fn hide(&self) {
        let civil = self.civil_edit.as_ref();
        let parts = [
            self.handle,
            self.label,
            civil
                .and_then(|editor| editor.chooser)
                .unwrap_or(null_mut()),
            civil.map_or(null_mut(), |editor| editor.note),
        ];
        for hwnd in parts {
            // SAFETY: The windows belong to this view on this thread.
            unsafe {
                if !hwnd.is_null() && GetWindowLongPtrW(hwnd, GWL_STYLE) as u32 & WS_VISIBLE != 0 {
                    ShowWindow(hwnd, SW_HIDE);
                }
            }
        }
    }

    fn label_title(&self) -> Cow<'_, str> {
        if self.progress.steady() {
            if self.props.label.is_empty() {
                return Cow::Borrowed("Busy");
            }
            return Cow::Owned(format!("{} (busy)", self.props.label));
        }
        Cow::Borrowed(&self.props.label)
    }

    fn font(&self, font: HFONT) {
        self.choices.font(font);
        if let Some(civil) = &self.civil_edit {
            civil.font(font);
        }
        native::set_font(self.handle, font, false);
        if matches!(self.kind, Control::ListBox | Control::ComboBox) {
            theme::owner_draw_heights(self.handle, font, self.kind == Control::ComboBox);
        }
        if !self.label.is_null() {
            native::set_font(self.label, font, false);
        }
    }

    fn rebuild_text_font(
        &mut self,
        fonts: &Fonts,
        registrations: &FontRegistry,
        assets: &Path,
        caption: &str,
    ) {
        let packaged = self.typeface.as_ref().and_then(|requested| {
            registrations.borrow_mut().font(
                self.handle,
                assets,
                requested,
                fonts.packaged_metrics(self.font_role),
            )
        });
        let next = self.resolve_text_font(fonts, packaged.as_ref(), caption);
        self.set_text_font(next);
        self.packaged_font = packaged;
    }

    fn resolve_text_font(
        &self,
        fonts: &Fonts,
        packaged: Option<&PackagedFont>,
        caption: &str,
    ) -> HFONT {
        let fallback = fonts.get(self.font_role);
        packaged.map_or(fallback, |font| {
            font.for_caption(self.handle, caption, fallback)
        })
    }

    fn set_text_font(&mut self, next: HFONT) {
        if next != self.label_font {
            self.font(next);
            self.label_font = next;
            // The label remains mounted and owns the current font reference.
            native::invalidate(self.handle, false);
        }
    }

    fn paint(&mut self, paint: Paint) -> Result<()> {
        if let Some(style) = &mut self.styled {
            style.update(paint);
        } else {
            self.styled = Some(StyledWindow::new(self.handle, paint)?);
        }
        Ok(())
    }

    fn update(&mut self, window: HWND, font: HFONT, desired: Props) -> Result<()> {
        // Compare the controlled edit value with what's on screen before
        // writing. Writing the same string can reset the selection and IME.
        if self.civil_edit.is_none()
            && !matches!(self.kind, Control::ListBox | Control::ComboBox)
            && self.props.caption != desired.caption
        {
            if self.kind == Control::TextArea {
                if !desired.editable || !edit_is_active(self.handle) {
                    self.write_edit(&desired.caption);
                }
            } else if self.kind != Control::Edit || window_text(self.handle) != desired.caption {
                set_text(self.handle, &desired.caption);
            }
        }
        if self.kind.separate_label() && self.props.label != desired.label {
            NativeName::annotate(self.handle, &desired.label, &mut self.native_name);
        }
        if self.kind.separate_label()
            && self.label.is_null()
            && (!desired.label.is_empty() || self.kind == Control::ProgressBar)
        {
            self.label = child(window, font, 0, w!("STATIC"), SS_LEFT | SS_NOPREFIX)?;
        }

        // SAFETY: WM_ENABLE, BM_SETCHECK and EM_SETCUEBANNER operate on this
        // view's live window on its creating thread. The string is retained
        // until the synchronous cue-banner message returns.
        unsafe {
            if self.kind == Control::TextArea && self.props.editable != desired.editable {
                SendMessageW(
                    self.handle,
                    EM_SETREADONLY,
                    usize::from(!desired.editable),
                    0,
                );
            }
            if self.kind == Control::Text && self.props.ellipsize != desired.ellipsize {
                let style = GetWindowLongPtrW(self.handle, GWL_STYLE) as u32;
                let ellipsis = if desired.ellipsize { SS_ENDELLIPSIS } else { 0 };
                SetWindowLongPtrW(
                    self.handle,
                    GWL_STYLE,
                    ((style & !SS_ENDELLIPSIS) | ellipsis) as isize,
                );
                native::invalidate(self.handle, true);
            }
            if self.props.enabled != desired.enabled {
                native::enable(self.handle, desired.enabled);
                if let Some(chooser) = self.civil_edit.as_ref().and_then(|editor| editor.chooser) {
                    native::enable(chooser, desired.enabled);
                }
            }
            if self.kind.is_checkbox() && self.props.check_state != desired.check_state {
                native::send_repaint(self.handle, BM_SETCHECK, desired.check_state as usize, 0);
            }
            if self.kind == Control::Button && self.props.window_default != desired.window_default {
                let style = if desired.window_default {
                    BS_DEFPUSHBUTTON
                } else {
                    BS_PUSHBUTTON
                };
                native::send_repaint(self.handle, BM_SETSTYLE, style as usize, 1);
            }
            if self.kind == Control::Edit && self.props.placeholder != desired.placeholder {
                let placeholder = wide(&desired.placeholder);
                SendMessageW(
                    self.handle,
                    EM_SETCUEBANNER,
                    0,
                    placeholder.as_ptr() as isize,
                );
            }
        }
        if let (Some(editor), Some(value)) = (&mut self.civil_edit, desired.civil) {
            editor.set_value(self.handle, value);
        }
        if let Some(annotation) = &mut self.native_name {
            annotation.relate(
                self.label,
                self.civil_edit.as_ref().map(|editor| editor.note),
            );
        }
        self.props = desired;
        Ok(())
    }

    fn read_edit(&self) -> String {
        let text = window_text(self.handle);
        if self.kind == Control::TextArea {
            canonical_lines(&text)
        } else {
            text
        }
    }

    fn write_edit(&self, value: &str) {
        if self.read_edit() == value {
            return;
        }
        if self.kind == Control::TextArea {
            set_text(self.handle, &native_lines(value));
        } else {
            set_text(self.handle, value);
        }
    }
}

impl Drop for View {
    fn drop(&mut self) {
        drop(self.semantics.take());
        drop(self.native_name.take());
        drop(self.civil_edit.take());
        drop(self.picture.take());
        drop(self.grid.take());
        // SAFETY: Children are owned by this surface and were created on
        // this thread. DestroyWindow also tolerates an already closed HWND.
        unsafe {
            theme::clear_props(self.handle);
            DestroyWindow(self.handle);
            native::forget(self.handle);
            forget_far(self.handle);
            if !self.label.is_null() {
                theme::clear_props(self.label);
                DestroyWindow(self.label);
                native::forget(self.label);
                forget_far(self.label);
            }
        }
    }
}

pub(crate) struct Surface {
    window: HWND,
    content: Key,
    status: Option<StatusBar>,
    taskbar_progress: Progress,
    font: HFONT,
    fonts: Fonts,
    font_registry: FontRegistry,
    appearance: Appearance,
    palette: Palette,
    brushes: Brushes,
    /// The dark state last applied to the window frame.
    framed: Option<bool>,
    repaint: bool,
    dpi: u32,
    preferences: DisplayPreferences,
    assets: PathBuf,
    views: BTreeMap<Key, View>,
    raster_inputs: BTreeMap<Key, Arc<Pixels>>,
    handles: BTreeMap<usize, Key>,
    scroll_position: i32,
    last_focus: HWND,
    wheel_delta: i32,
    /// Text measurements kept across arranges.
    text_cache: TextCache,
    /// How far the content scrolls: its height less the page, from the
    /// last arrange.
    scroll_extent: i32,
    /// The client height the content scrolls in, above the status bar.
    page_height: i32,
    /// Measurements kept across arranges. An incremental sync invalidates
    /// the nodes whose layout changed and their ancestors; any other
    /// arrange starts again.
    layout_memo: Memo,
    /// A fingerprint of each node's layout description as last synced, so
    /// an incremental sync can tell whether a change moves anything.
    prints: HashMap<Key, u64>,
    /// Image and shader rasters set since the last sync.
    raster_changes: BTreeSet<Key>,
    /// Images shown since the pump last asked for resizes, so it asks only
    /// them rather than every view.
    shown_images: BTreeSet<Key>,
    /// Whether this surface has had its first, full sync.
    mounted: bool,
    /// The font epoch `layout_memo` measured in.
    memo_epoch: u64,
    /// The placements of the last arrange, for the differential tests.
    #[cfg(test)]
    placements: Vec<Placement>,
}

/// How a sync changed the status bar.
#[derive(Clone, Copy, PartialEq, Eq)]
enum StatusChange {
    None,
    /// Its texts or pane widths.
    Parts,
    /// It appeared or went, which changes the content's height.
    Presence,
}

/// How far `Surface::sync_view` leaves the walk to go below a node.
enum Below {
    /// Every child is synced as a node of the content.
    Children,
    /// Only a tab strip's page is, owned by the strip.
    Page(Key),
    /// The node reads its own subtree, such as a list's rows.
    Nothing,
}

impl Surface {
    pub(crate) fn new(
        window: HWND,
        preferences: DisplayPreferences,
        font_registry: FontRegistry,
    ) -> Result<Self> {
        // SAFETY: The HWND has been created and lives on this thread.
        let dpi = unsafe { GetDpiForWindow(window) }.max(96);
        let assets = std::env::current_exe()
            .map_err(|error| format!("cannot locate app assets: {error}"))?
            .with_file_name("assets");
        let fonts = Fonts::new(dpi, preferences.text_scale)?;
        let appearance = Appearance::default();
        Ok(Self {
            window,
            content: ROOT,
            status: None,
            taskbar_progress: Progress::Idle,
            font: fonts.get(FontRole::Body),
            fonts,
            font_registry,
            appearance,
            palette: Palette::new(&appearance, window),
            brushes: Brushes::default(),
            framed: None,
            repaint: false,
            dpi,
            preferences,
            assets,
            views: BTreeMap::new(),
            raster_inputs: BTreeMap::new(),
            handles: BTreeMap::new(),
            scroll_position: 0,
            last_focus: null_mut(),
            wheel_delta: 0,
            text_cache: TextCache::default(),
            scroll_extent: 0,
            page_height: 0,
            layout_memo: Memo::default(),
            prints: HashMap::new(),
            raster_changes: BTreeSet::new(),
            shown_images: BTreeSet::new(),
            mounted: false,
            memo_epoch: 0,
            #[cfg(test)]
            placements: Vec::new(),
        })
    }

    pub(crate) fn dialog_size(&self, tree: &Tree) -> (i32, i32) {
        // SAFETY: The surface owns the live HWND and font on its UI thread.
        let dc = unsafe { GetDC(self.window) };
        let width = scale(self.dpi, 480);
        if dc.is_null() {
            return (width, scale(self.dpi, 320));
        }
        // SAFETY: Re-select the original font before returning the DC.
        let previous = unsafe { SelectObject(dc, self.font) };
        let nodes = self.nodes(tree);
        let mut measure = Hdc {
            dc,
            selected: self.font,
            views: &self.views,
        };
        let (_, height) =
            Layout::new(&nodes, &mut measure, self.dpi).measure_root(self.content, width);
        unsafe {
            SelectObject(dc, previous);
            ReleaseDC(self.window, dc);
        }
        (width, height.max(scale(self.dpi, 96)))
    }

    pub(crate) fn title(&self, title: &str) {
        set_text(self.window, title);
    }

    pub(crate) fn raster(&self, key: Key) -> Option<Arc<Pixels>> {
        self.raster_inputs.get(&key).cloned()
    }

    pub(crate) fn set_raster(&mut self, key: Key, pixels: Option<Arc<Pixels>>) {
        let changed = match pixels {
            Some(pixels) => self
                .raster_inputs
                .insert(key, pixels.clone())
                .is_none_or(|old| !Arc::ptr_eq(&old, &pixels)),
            None => self.raster_inputs.remove(&key).is_some(),
        };
        if changed {
            self.raster_changes.insert(key);
        }
    }

    /// Whether a raster arrived since the last sync, so the next sync
    /// must show it even if the tree did not change.
    pub(crate) fn rasters_pending(&self) -> bool {
        !self.raster_changes.is_empty()
    }

    /// The resizes the images shown since the last call want, visiting
    /// only those images.
    pub(crate) fn image_resizes(&mut self) -> impl Iterator<Item = (Key, Resize)> + '_ {
        let shown = std::mem::take(&mut self.shown_images);
        let views = &mut self.views;
        shown.into_iter().filter_map(move |key| {
            views
                .get_mut(&key)?
                .picture
                .as_mut()?
                .take_resize()
                .map(|resize| (key, resize))
        })
    }

    pub(crate) fn accept_image_resize(
        &mut self,
        key: Key,
        source: Arc<Pixels>,
        image: Arc<Pixels>,
    ) -> Result<()> {
        if let Some(picture) = self
            .views
            .get_mut(&key)
            .and_then(|view| view.picture.as_mut())
        {
            picture.accept_resize(source, image)?;
        }
        Ok(())
    }

    pub(crate) fn key(&self, handle: HWND) -> Option<Key> {
        self.handles.get(&(handle as usize)).copied().or_else(|| {
            self.views
                .iter()
                .find(|(_, view)| view.choices.contains_radio(handle))
                .map(|(&key, _)| key)
        })
    }

    pub(crate) fn choice_event(
        &mut self,
        key: Key,
        child: HWND,
        notification: u32,
    ) -> Option<String> {
        let view = self.views.get_mut(&key)?;
        view.choices
            .changed(view.handle, view.kind, child, notification)
    }

    pub(crate) fn spec_choice(&self, key: Key, selected: &str) -> Result<(HWND, u32)> {
        let view = self
            .views
            .get(&key)
            .filter(|view| view.kind.is_choice())
            .ok_or("select requires a choice control")?;
        view.choices.propose(view.handle, view.kind, selected)
    }

    /// The radio buttons of a radio group, in order; none for another view.
    pub(crate) fn radio_handles(&self, key: Key) -> Vec<HWND> {
        self.views
            .get(&key)
            .map_or_else(Vec::new, |view| view.choices.radios().to_vec())
    }

    /// The column a list view or data grid shows a sort arrow on, and
    /// whether it points up.
    pub(crate) fn report_sort(&self, key: Key) -> Result<Option<(String, bool)>> {
        let view = self
            .views
            .get(&key)
            .ok_or("locator is not a native control")?;
        let report = view
            .list_view
            .as_ref()
            .or_else(|| view.grid.as_ref().map(|grid| grid.report()))
            .ok_or("expect-sort requires a list view or data grid")?;
        Ok(report.sort().map(|(column, up)| (column.to_owned(), up)))
    }

    pub(crate) fn spec_selection(&self, key: Key) -> Result<&str> {
        let view = self
            .views
            .get(&key)
            .ok_or("locator is not a native control")?;
        if view.kind == Control::TreeView {
            return Ok(view.tree.selected(view.handle));
        }
        if !view.kind.is_choice() {
            return Err("expect-selection requires a choice control".into());
        }
        Ok(view.choices.selected_key(view.handle, view.kind))
    }

    pub(crate) fn register_file_drop(&self, root_listener: bool) {
        let accepted = root_listener
            || self
                .views
                .values()
                .any(|view| view.kind == Control::FileDropTarget);
        // SAFETY: This is the live app window on the UI thread.
        unsafe {
            let style = GetWindowLongPtrW(self.window, GWL_EXSTYLE);
            if ((style & WS_EX_ACCEPTFILES as isize) != 0) != accepted {
                crate::effects::accept_drops(self.window, accepted);
            }
        }
    }

    pub(crate) fn drop_target(&self, tree: &Tree, point: POINT) -> Option<Key> {
        // SAFETY: The point is in the root coordinate system. The lookup
        // follows the live child HWND in z order, including system controls.
        let hwnd = unsafe { ChildWindowFromPointEx(self.window, point, CWP_SKIPINVISIBLE) };
        if hwnd.is_null() || hwnd == self.window {
            return None;
        }
        let mut key = self.key(hwnd).or_else(|| {
            self.views
                .iter()
                .find_map(|(&key, view)| (hwnd == view.label).then_some(key))
        })?;
        loop {
            if self
                .views
                .get(&key)
                .is_some_and(|view| view.kind == Control::FileDropTarget)
            {
                return Some(key);
            }
            key = tree.parent(key)?;
        }
    }

    pub(crate) fn spec_drop_point(&self, tree: &Tree, target: Option<Key>) -> Result<POINT> {
        // SAFETY: The rectangles are writable and their HWNDs are live views.
        let candidates = unsafe {
            let mut client = RECT::default();
            GetClientRect(self.window, &mut client);
            let bounds = if let Some(key) = target {
                let view = self
                    .views
                    .get(&key)
                    .filter(|view| view.kind == Control::FileDropTarget)
                    .ok_or("drop-files requires a file drop target")?;
                let mut frame = RECT::default();
                GetWindowRect(view.handle, &mut frame);
                MapWindowPoints(null_mut(), self.window, (&mut frame as *mut RECT).cast(), 2);
                RECT {
                    left: frame.left.max(client.left),
                    top: frame.top.max(client.top),
                    right: frame.right.min(client.right),
                    bottom: frame.bottom.min(client.bottom),
                }
            } else {
                client
            };
            if bounds.right <= bounds.left || bounds.bottom <= bounds.top {
                return Err("drop area is outside the viewport".into());
            }
            [
                POINT {
                    x: bounds.left,
                    y: bounds.top,
                },
                POINT {
                    x: bounds.right - 1,
                    y: bounds.top,
                },
                POINT {
                    x: bounds.left,
                    y: bounds.bottom - 1,
                },
                POINT {
                    x: bounds.right - 1,
                    y: bounds.bottom - 1,
                },
                POINT {
                    x: (bounds.left + bounds.right) / 2,
                    y: (bounds.top + bounds.bottom) / 2,
                },
            ]
        };
        candidates
            .into_iter()
            .find(|&point| self.drop_target(tree, point) == target)
            .ok_or_else(|| "no exposed point for the requested drop area".into())
    }

    pub(crate) fn tree_notification(
        &mut self,
        key: Key,
        code: u32,
        item: isize,
        action: u32,
    ) -> bool {
        self.views
            .get_mut(&key)
            .is_some_and(|view| view.tree.capture(code, item, action))
    }

    pub(crate) fn tree_intent(&mut self, key: Key) -> Option<TreeIntent> {
        self.views.get_mut(&key)?.tree.take_intent()
    }

    pub(crate) fn spec_tree_select(&self, key: Key, selected: &str) -> Result<Option<TreeIntent>> {
        let view = self.spec_tree(key)?;
        view.tree.propose_selection(view.handle, selected)
    }

    pub(crate) fn spec_tree_expand(
        &self,
        key: Key,
        item: &str,
        expanded: bool,
    ) -> Result<Option<TreeIntent>> {
        let view = self.spec_tree(key)?;
        view.tree.propose_expansion(view.handle, item, expanded)
    }

    pub(crate) fn spec_tree_expanded(&self, key: Key, item: &str) -> Result<bool> {
        let view = self.spec_tree(key)?;
        view.tree.expanded(view.handle, item)
    }

    fn spec_tree(&self, key: Key) -> Result<&View> {
        self.views
            .get(&key)
            .filter(|view| view.kind == Control::TreeView)
            .ok_or_else(|| "operation requires a tree view".into())
    }

    pub(crate) fn kind(&self, key: Key) -> Control {
        self.views[&key].kind
    }

    pub(crate) fn input(&self, key: Key) -> String {
        let view = &self.views[&key];
        if view.kind.is_edit() {
            return view.read_edit();
        }
        let checked = self.check_state(key) == "true";
        (if view.kind == Control::AggregateCheckbox {
            !checked
        } else {
            checked
        })
        .to_string()
    }

    pub(crate) fn check_state(&self, key: Key) -> &str {
        // SAFETY: The child is a live BUTTON with check-box semantics.
        match unsafe { SendMessageW(self.views[&key].handle, BM_GETCHECK, 0, 0) } as u32 {
            BST_CHECKED => "true",
            BST_INDETERMINATE => "mixed",
            _ => "false",
        }
    }

    pub(crate) fn editor_composing(&self, focus: HWND) -> bool {
        composing(focus)
            || self.grid_key(focus).is_some_and(|key| {
                self.grid(key)
                    .is_some_and(|(_, grid)| grid.editing(focus) && grid.composition())
            })
    }

    pub(crate) fn default_button(&self, focus: HWND, message: Option<&MSG>) -> Option<HWND> {
        let default = self.views.values().find(|view| view.props.window_default)?;
        let focused = self.key(focus).and_then(|key| self.views.get(&key));
        if focused.is_some_and(|view| view.kind == Control::TextArea) {
            return None;
        }
        if !focus.is_null() {
            let parameter = message.map_or(0, |msg| std::ptr::from_ref(msg) as isize);
            // SAFETY: The message pointer, when present, is live for this SendMessage call.
            let flags = unsafe { SendMessageW(focus, WM_GETDLGCODE, 13, parameter) } as u32;
            if flags & DLGC_WANTALLKEYS != 0
                || self.editor_composing(focus)
                || crate::modal::has_open_popup(focus)
            {
                return None;
            }
        }
        let target = focused
            .filter(|view| {
                matches!(
                    view.kind,
                    Control::Button | Control::FileButton | Control::FolderButton
                )
            })
            .unwrap_or(default);
        // SAFETY: The target is a mounted control owned by this thread.
        (unsafe { IsWindowEnabled(target.handle) } != 0).then_some(target.handle)
    }

    pub(crate) fn toolbar(&self, handle: HWND) -> Option<&Toolbar> {
        let key = self.key(handle)?;
        self.views.get(&key)?.toolbar.as_ref()
    }

    pub(crate) fn toolbar_command(&self, node: Key) -> Option<(HWND, u16)> {
        self.views
            .values()
            .find_map(|view| Some((view.handle, view.toolbar.as_ref()?.id(node)?)))
    }

    pub(crate) fn spec_handle(&self, key: Key) -> Option<HWND> {
        self.views.get(&key).map(|view| view.handle)
    }

    /// The colours a view was last styled with, for snapshots: its fill,
    /// text and scheme, the background it sits on, and what it and its
    /// label paint.
    pub(crate) fn spec_style(&self, key: Key) -> Option<String> {
        let view = self.views.get(&key)?;
        Some(format!(
            "colors {:?} on {:?} paint {:?} label {:?}",
            view.colors,
            view.chrome.1,
            view.styled.as_ref().map(StyledWindow::paint),
            view.label_style.as_ref().map(StyledWindow::paint),
        ))
    }

    /// The placements of the last arrange.
    #[cfg(test)]
    pub(crate) fn placements(&self) -> &[Placement] {
        &self.placements
    }

    /// Scroll the content to `position`, as dragging the thumb there does,
    /// and return where it settled and the page height.
    #[cfg(test)]
    pub(crate) fn scroll_for_tests(&mut self, position: i32) -> Result<(i32, i32)> {
        self.scroll_to(position)?;
        Ok((self.scroll_position, self.page_height))
    }

    pub(crate) fn spec_label(&self, key: Key, kind: &str) -> Option<String> {
        if kind == "toolbar-button" {
            let (handle, id) = self.toolbar_command(key)?;
            return self.toolbar(handle)?.text(handle, id);
        }
        let view = self.views.get(&key)?;
        if matches!(
            kind,
            "text-field"
                | "text-area"
                | "date-picker"
                | "time-picker"
                | "date-field"
                | "time-field"
        ) {
            return Some(view.props.label.clone());
        }
        if view.kind.separate_label() {
            return Some(view.props.label.clone());
        }
        if matches!(kind, "image" | "list-view" | "progress-bar") {
            return Some(view.props.label.clone());
        }
        Some(window_text(view.handle))
    }

    pub(crate) fn poll_shaders(&mut self) {
        for view in self.views.values_mut() {
            if let Some(semantics) = &mut view.semantics {
                semantics.announce();
            }
            if let Some(editor) = &mut view.civil_edit {
                editor.announce_help();
            }
            if let Some(shader) = &mut view.shader {
                shader.poll(self.window);
            }
        }
    }

    pub(crate) fn shader_status(&self, key: Key) -> Result<&'static str> {
        Ok(self.shader_at(key)?.status())
    }

    pub(crate) fn shader_pixel(&self, key: Key, x: u32, y: u32) -> Result<[u8; 3]> {
        self.shader_at(key)?.pixel(x, y)
    }

    fn shader_at(&self, key: Key) -> Result<&dyn ShaderView> {
        self.views
            .get(&key)
            .and_then(|view| view.shader.as_deref())
            .ok_or("step requires a shader view".into())
    }

    pub(crate) fn taskbar_progress(&self) -> Progress {
        self.taskbar_progress
    }

    pub(crate) fn status_texts(&self) -> Vec<String> {
        self.status.as_ref().map_or_else(Vec::new, StatusBar::texts)
    }

    pub(crate) fn slider_change(&self, key: Key) -> Option<i32> {
        let view = self
            .views
            .get(&key)
            .filter(|view| view.kind == Control::Slider)?;
        view.slider.change(view.handle)
    }

    pub(crate) fn spec_slider(&self, key: Key, proposal: Option<i32>) -> Result<(HWND, i32)> {
        let view = self
            .views
            .get(&key)
            .filter(|view| view.kind == Control::Slider)
            .ok_or("locator needs a native slider")?;
        if let Some(value) = proposal {
            if self.spec_disabled(key)? {
                return Err("control is disabled".into());
            }
            Slider::propose(view.handle, value);
        }
        Ok((view.handle, Slider::actual(view.handle)))
    }

    pub(crate) fn spec_progress(&self, key: Key, wire: &str) -> Result<()> {
        let view = self
            .views
            .get(&key)
            .filter(|view| view.kind == Control::ProgressBar)
            .ok_or("expect-progress requires a native progress bar")?;
        view.progress
            .expect(view.handle, view.label, Progress::parse(wire)?)
    }

    pub(crate) fn spec_text(&self, key: Key) -> Result<String> {
        if let Some((handle, id)) = self.toolbar_command(key) {
            return self
                .toolbar(handle)
                .and_then(|toolbar| toolbar.text(handle, id))
                .ok_or("toolbar button has no caption".into());
        }
        let view = self
            .views
            .get(&key)
            .ok_or("locator is not a native control")?;
        Ok(view.read_edit())
    }

    pub(crate) fn spec_disabled(&self, key: Key) -> Result<bool> {
        if let Some((handle, id)) = self.toolbar_command(key) {
            return Ok(self
                .toolbar(handle)
                .is_none_or(|toolbar| toolbar.dispatch(handle, id).is_none()));
        }
        let handle = self
            .spec_handle(key)
            .ok_or("locator is not a native control")?;
        // SAFETY: The HWND is a live control on the UI thread.
        Ok(unsafe { IsWindowEnabled(handle) } == 0)
    }

    pub(crate) fn spec_input(&self, key: Key, text: &str) -> Result<HWND> {
        let view = self
            .views
            .get(&key)
            .filter(|view| view.kind.is_edit())
            .ok_or("fill requires a text, date, or time field")?;
        if view.kind == Control::TextArea && !view.props.editable {
            return Err("cannot fill a read-only text area".into());
        }
        if view.kind == Control::TextArea {
            view.write_edit(&canonical_lines(text));
        } else {
            view.write_edit(text);
        }
        Ok(view.handle)
    }

    pub(crate) fn spec_toggle(&self, key: Key) -> Result<HWND> {
        let view = self
            .views
            .get(&key)
            .filter(|view| view.kind.is_checkbox())
            .ok_or("toggle requires a checkbox")?;
        if matches!(view.kind, Control::Checkbox | Control::ToggleSwitch) {
            let checked = self.check_state(key) == "true";
            // SAFETY: Simulate the native auto-checkbox style before BN_CLICKED.
            crate::native::send_repaint(view.handle, BM_SETCHECK, usize::from(!checked), 0);
        }
        Ok(view.handle)
    }

    pub(crate) fn report(&self, key: Key) -> Option<(HWND, &ListView)> {
        let view = self.views.get(&key)?;
        Some((view.handle, view.list_view.as_ref()?))
    }

    pub(crate) fn grid(&self, key: Key) -> Option<(HWND, &dyn MountedGrid)> {
        let view = self.views.get(&key)?;
        Some((view.handle, view.grid.as_deref()?))
    }

    pub(crate) fn grid_mut(
        &mut self,
        key: Key,
    ) -> Option<(HWND, &mut (dyn MountedGrid + 'static))> {
        let view = self.views.get_mut(&key)?;
        Some((view.handle, view.grid.as_deref_mut()?))
    }

    pub(crate) fn refresh_automation_interaction(&self) {
        for view in self.views.values() {
            if let Some(grid) = &view.grid {
                grid.refresh_automation_interaction(view.handle);
            }
        }
    }

    pub(crate) fn automation_actions(
        &mut self,
    ) -> impl Iterator<Item = (Key, crate::accessibility_grid::Action)> + '_ {
        self.views.iter_mut().flat_map(|(&key, view)| {
            let hwnd = view.handle;
            view.grid.iter_mut().flat_map(move |grid| {
                grid.refresh_automation_interaction(hwnd);
                grid.take_automation()
                    .into_iter()
                    .map(move |action| (key, action))
            })
        })
    }

    /// Refresh a data grid after navigation or a click: its status line,
    /// editor and automation. Only a status line that wraps to a new
    /// height changes the layout, so only then lay out the window again.
    pub(crate) fn refresh_grid(&mut self, tree: &Tree, key: Key) -> Result<()> {
        let Some((view, Some((width, height)))) = self
            .views
            .get(&key)
            .filter(|view| view.grid.is_some())
            .map(|view| (view, view.grid_placed))
        else {
            return self.arrange(tree);
        };
        let status = view.grid.as_ref().unwrap().status_text();
        // SAFETY: The window owns the device context until ReleaseDC below.
        let dc = unsafe { GetDC(self.window) };
        if dc.is_null() {
            return self.arrange(tree);
        }
        // SAFETY: Re-select the original font before returning the DC.
        let previous = unsafe { SelectObject(dc, self.font) };
        self.text_cache.begin(native::font_epoch());
        let mut measure = Cached {
            inner: Hdc {
                dc,
                selected: self.font,
                views: &self.views,
            },
            cache: &mut self.text_cache,
        };
        let wrapped = crate::layout::grid_status_height(
            &mut measure,
            TextId::new(key, crate::layout::Slot::Status),
            Font(self.font as usize),
            &status,
            width,
            self.dpi,
        );
        // SAFETY: Restore the DC's font and return it.
        unsafe {
            SelectObject(dc, previous);
            ReleaseDC(self.window, dc);
        }
        // The status text changed outside a sync, so the next sync must
        // not compare against the fingerprint it had before.
        self.prints.remove(&key);
        if wrapped != height {
            return self.arrange(tree);
        }
        let view = self.views.get_mut(&key).unwrap();
        let grid = view.grid.as_mut().unwrap();
        let status = grid.arrange(view.handle, self.window, self.font, height)?;
        if let (Some((_, text, dark)), false) = (view.colors, view.chrome.0.is_null()) {
            theme::set_colors(status, view.chrome.0, view.chrome.1, text, dark, false);
        }
        Ok(())
    }

    pub(crate) fn grid_coordinates(&self) -> (HWND, HFONT) {
        (self.window, self.font)
    }

    pub(crate) fn grid_key(&self, hwnd: HWND) -> Option<Key> {
        self.key(hwnd)
            .filter(|&key| self.grid(key).is_some())
            .or_else(|| {
                self.views.iter().find_map(|(&key, view)| {
                    view.grid
                        .as_ref()
                        .filter(|grid| grid.editing(hwnd))
                        .map(|_| key)
                })
            })
    }

    pub(crate) fn restore_controlled_value(&self, key: Key) -> Result<()> {
        let Some(view) = self.views.get(&key) else {
            return Ok(());
        };
        match view.kind {
            Control::Edit => view.write_edit(&view.props.caption),
            Control::TextArea if !edit_is_active(view.handle) => {
                view.write_edit(&view.props.caption);
            }
            Control::Checkbox | Control::ToggleSwitch | Control::AggregateCheckbox => {
                // SAFETY: The handle is a live check box owned by this thread.
                let actual = unsafe { SendMessageW(view.handle, BM_GETCHECK, 0, 0) } as u32;
                if actual != view.props.check_state {
                    native::send_repaint(
                        view.handle,
                        BM_SETCHECK,
                        view.props.check_state as usize,
                        0,
                    );
                }
            }
            kind if kind.is_choice() => view.choices.restore(view.handle, kind),
            Control::TreeView => view.tree.restore(view.handle)?,
            Control::Slider => view.slider.restore(view.handle),
            _ => {}
        }
        Ok(())
    }

    pub(crate) fn calendar_origin(
        &self,
        button: HWND,
    ) -> Option<(CalendarOrigin, &str, CivilValue)> {
        let field = self.key(button)?;
        let view = self.views.get(&field)?;
        let editor = view.civil_edit.as_ref()?;
        if editor.chooser != Some(button) || !view.props.enabled {
            return None;
        }
        Some((
            CalendarOrigin {
                owner: self.window,
                field,
                edit: view.handle,
                button,
            },
            &view.props.label,
            editor.value(),
        ))
    }

    pub(crate) fn propose_calendar_date(&self, origin: CalendarOrigin, value: CivilValue) -> bool {
        let Some((current, _, _)) = self.calendar_origin(origin.button) else {
            return false;
        };
        if current.field != origin.field || current.edit != origin.edit {
            return false;
        }
        self.views[&origin.field].write_edit(&value.to_string());
        true
    }

    pub(crate) fn civil_commit(&mut self, handle: HWND) -> Option<(Key, CivilCommit)> {
        let key = self.key(handle)?;
        let view = self.views.get_mut(&key)?;
        if !view.props.enabled || view.handle != handle {
            return None;
        }
        let editor = view.civil_edit.as_mut()?;
        let commit = editor.commit(handle);
        // The field's help can change outside a sync.
        self.prints.remove(&key);
        Some((key, commit))
    }

    pub(crate) fn civil_cancel(&mut self, handle: HWND) -> bool {
        let Some(key) = self.key(handle) else {
            return false;
        };
        let cancelled = self
            .views
            .get_mut(&key)
            .filter(|view| view.handle == handle)
            .and_then(|view| view.civil_edit.as_mut())
            .is_some_and(|editor| editor.cancel(handle));
        if cancelled {
            self.prints.remove(&key);
        }
        cancelled
    }

    pub(crate) fn spec_civil(
        &self,
        key: Key,
        mode: CivilKind,
        replacement: Option<&str>,
    ) -> Result<(HWND, CivilValue)> {
        let view = self
            .views
            .get(&key)
            .filter(|view| view.kind.civil() == Some(mode))
            .ok_or("locator needs a civil field of the requested type")?;
        if let Some(text) = replacement {
            if self.spec_disabled(key)? {
                return Err("control is disabled".into());
            }
            CivilValue::parse(mode, text)?;
            view.write_edit(text);
        }
        Ok((view.handle, view.civil_edit.as_ref().unwrap().value()))
    }

    pub(crate) fn spec_civil_invalid(&self, key: Key) -> Result<bool> {
        let editor = self
            .views
            .get(&key)
            .and_then(|view| view.civil_edit.as_ref())
            .ok_or("expect-invalid requires a date or time field")?;
        Ok(editor.invalid())
    }

    pub(crate) fn settle_edit(&mut self, handle: HWND) {
        let Some(view) = self.key(handle).and_then(|key| self.views.get_mut(&key)) else {
            return;
        };
        if view.kind == Control::TextArea
            && !composing(handle)
            && (view.force_pending || !edit_is_active(handle))
        {
            view.force_pending = false;
            view.write_edit(&view.props.caption);
        }
    }

    pub(crate) fn reference(&mut self, tree: &Tree, op: u8, key: Key) -> Result<()> {
        let active = self.active();
        let Some(view) = self.views.get_mut(&key) else {
            return Ok(());
        };
        let handle = view.handle;
        let is_edit = view.kind.is_edit();
        match op {
            1 | 3 | 5 if active => {
                if let Some(target) = self
                    .tab_order()
                    .into_iter()
                    .find(|&item| item == handle || self.focus_key(item) == Some(key))
                {
                    // SAFETY: The target has a live Tab stop on this active surface.
                    unsafe {
                        SetFocus(target);
                        if op == 3 && is_edit {
                            SendMessageW(target, EM_SETSEL, 0, -1);
                        }
                    }
                    self.reveal_focus(tree, true)?;
                }
            }
            2 if active => {
                // SAFETY: The parent is on the current UI thread.
                unsafe { SetFocus(self.window) };
            }
            4 if is_edit => {
                view.force_pending = composing(handle);
                if !view.force_pending {
                    view.write_edit(&view.props.caption);
                }
            }
            _ => {}
        }
        Ok(())
    }

    pub(crate) fn dpi_changed(&mut self, tree: &Tree) -> Result<()> {
        // SAFETY: WM_DPICHANGED names our live root HWND.
        let dpi = unsafe { GetDpiForWindow(self.window) }.max(96);
        let fonts = Fonts::new(dpi, self.preferences.text_scale)?;
        let font = fonts.get(FontRole::Body);
        for view in self.views.values_mut() {
            if view.kind == Control::Text {
                let caption = window_text(view.handle);
                view.rebuild_text_font(&fonts, &self.font_registry, &self.assets, &caption);
            } else {
                view.font(font);
            }
            if let Some(grid) = &view.grid {
                grid.font(font);
            }
        }
        if let Some(status) = &self.status {
            status.font(font);
        }
        self.font = font;
        self.fonts = fonts;
        for (&key, view) in &mut self.views {
            if let Some(toolbar) = &mut view.toolbar {
                toolbar.sync(view.handle, tree, key, &self.assets, dpi)?;
            }
            if view.kind == Control::Button {
                view.button_icon
                    .sync(view.handle, &self.assets, &view.props.command_icon, dpi);
            }
            if let Some(report) = &mut view.list_view {
                report.measure(view.handle, font, dpi)?;
            }
            if let Some(grid) = &mut view.grid {
                grid.report_mut().measure(view.handle, font, dpi)?;
            }
        }
        self.scroll_position =
            ((i64::from(self.scroll_position) * i64::from(dpi)) / i64::from(self.dpi)) as i32;
        self.dpi = dpi;
        // Icon widths and fonts are part of every layout fingerprint.
        self.prints.clear();
        self.arrange(tree)?;
        self.reveal_focus(tree, true)
    }

    pub(crate) fn display_preferences(
        &mut self,
        tree: &Tree,
        preferences: DisplayPreferences,
    ) -> Result<()> {
        let old = self.preferences;
        self.preferences = preferences;
        if old.animations != preferences.animations {
            for view in self
                .views
                .values_mut()
                .filter(|view| view.kind == Control::ProgressBar)
            {
                view.progress.motion(view.handle, preferences.animations);
            }
        }
        if old.text_scale != preferences.text_scale {
            self.dpi_changed(tree)
        } else {
            self.arrange(tree)
        }
    }

    pub(crate) fn theme_changed(&mut self, tree: &Tree) -> Result<()> {
        theme::refresh_policy();
        self.palette = Palette::new(&self.appearance, self.window);
        self.repaint = true;
        for view in self.views.values_mut() {
            if let Some(editor) = &mut view.civil_edit {
                editor.refresh_locale(view.handle);
            }
        }
        self.restyle(tree)?;
        self.dpi_changed(tree)
    }

    pub(crate) fn appearance(&self) -> Appearance {
        self.appearance
    }

    /// Carry the palette into the frame, status bar and every control, then
    /// release brushes that no control uses any more.
    fn restyle(&mut self, tree: &Tree) -> Result<()> {
        self.brushes.begin();
        let background = self.palette.background();
        let brush = self.brushes.get(background);
        // A switch between light and dark redraws the frame and every
        // child, so a control that recolours need not invalidate itself as
        // well (paint-9).
        let dark = self.palette.dark();
        let switched = self.framed.is_some_and(|framed| framed != dark);
        let repaint = std::mem::take(&mut self.repaint);
        let redrawn = native::covered(switched || repaint, || {
            let redrawn = theme::frame(self.window, &self.palette, brush, self.framed);
            self.style_status();
            self.style_node(tree, self.content, background, None)
                .map(|()| redrawn)
        })?;
        self.framed = Some(dark);
        self.brushes.sweep();
        if repaint && !redrawn {
            native::redraw(
                self.window,
                RDW_INVALIDATE | RDW_ERASE | RDW_FRAME | RDW_ALLCHILDREN,
            );
        }
        Ok(())
    }

    fn style_status(&mut self) {
        if let Some(status) = &self.status {
            let palette = &self.palette;
            let background = palette.background();
            let brush = self.brushes.get(background);
            theme::set_colors(
                status.handle,
                brush,
                background,
                palette.foreground_on(background),
                palette.dark(),
                false,
            );
        }
    }

    /// Style `key` and its subtree on `background`, adding each styled
    /// key to `styled` when given.
    fn style_node(
        &mut self,
        tree: &Tree,
        key: Key,
        mut background: u32,
        mut styled: Option<&mut HashSet<Key>>,
    ) -> Result<()> {
        work::count(Op::StyleVisit);
        let node = tree.node(key);
        let Kind::Element(tag) = &node.kind else {
            return Ok(());
        };
        if tag == "ui-dialog" {
            return Ok(());
        }
        if self.views.contains_key(&key) {
            background = self.style_view(tree, key, background)?;
            if let Some(styled) = styled.as_deref_mut() {
                styled.insert(key);
            }
        }
        for &child in &node.children {
            self.style_node(tree, child, background, styled.as_deref_mut())?;
        }
        Ok(())
    }

    /// Restyle one view with the background its ancestors give it, as the
    /// full walk would. A panel whose background changed restyles its
    /// subtree, since its descendants inherit it.
    /// Adds the keys a panel's subtree restyle styled to `styled`.
    fn style_one(&mut self, tree: &Tree, key: Key, styled: &mut HashSet<Key>) -> Result<()> {
        let Some(view) = self.views.get(&key) else {
            return Ok(());
        };
        work::count(Op::StyleVisit);
        let before = view.surface_color;
        let background = self.inherited_background(tree, key);
        let below = self.style_view(tree, key, background)?;
        if self.views[&key].kind == Control::Panel && before != Some(below) {
            for &child in &tree.node(key).children {
                self.style_node(tree, child, below, Some(styled))?;
            }
        }
        Ok(())
    }

    /// The background the nearest panel above `key` paints, or the
    /// window's.
    fn inherited_background(&self, tree: &Tree, key: Key) -> u32 {
        let mut at = key;
        while at != self.content {
            let Some(parent) = tree.parent(at) else { break };
            if self
                .views
                .get(&parent)
                .is_some_and(|view| view.kind == Control::Panel)
            {
                let node = tree.node(parent);
                return self
                    .palette
                    .panel(
                        node.attr("accent-tint").is_some_and(enabled_flag),
                        node.attr("outline").is_some_and(enabled_flag),
                    )
                    .background;
            }
            at = parent;
        }
        self.palette.background()
    }

    /// Style the view mounted for `key` on `background`, and return the
    /// background its children sit on.
    fn style_view(&mut self, tree: &Tree, key: Key, mut background: u32) -> Result<u32> {
        let node = tree.node(key);
        if let Some(view) = self.views.get_mut(&key) {
            if view.kind == Control::Panel {
                let panel = self.palette.panel(
                    node.attr("accent-tint").is_some_and(enabled_flag),
                    node.attr("outline").is_some_and(enabled_flag),
                );
                background = panel.background;
                view.surface_color = Some(background);
                view.paint(panel)?;
            } else if view.kind == Control::Text {
                view.paint(self.palette.text(
                    background,
                    node.attr("text-tone").unwrap_or(""),
                    node.attr("text-align").unwrap_or(""),
                    view.props.ellipsize,
                ))?;
            }
            if !view.label.is_null() {
                let label = self.palette.text(background, "primary", "start", false);
                if let Some(style) = &mut view.label_style {
                    style.update(label);
                } else {
                    view.label_style = Some(StyledWindow::new(view.label, label)?);
                }
            }
            if let Some(editor) = &mut view.civil_edit {
                editor.style(self.palette.text(background, "primary", "start", false))?;
            }
            if let Some(picture) = &mut view.picture {
                picture.set_background(background);
            }
            if let Some(shader) = &mut view.shader {
                shader.set_background(background);
            }
            let fill = if view.kind.is_field() {
                self.palette.field()
            } else {
                background
            };
            let colors = (fill, self.palette.foreground_on(fill), self.palette.dark());
            let brush = self.brushes.get(fill);
            let chrome_brush = self.brushes.get(background);
            apply_colors(view, colors, brush, chrome_brush, background);
            if view.kind == Control::ToggleSwitch {
                theme::set_switch(view.handle, &self.palette, background);
            }
            self.decorate(key, fill, background);
        }
        Ok(background)
    }

    /// Record the custom-drawn parts a control paints with: accent
    /// selection, column headers, accent and disabled buttons, and slider
    /// and progress fills. Each falls back to native drawing when `None`.
    fn decorate(&self, key: Key, fill: u32, background: u32) {
        let Some(view) = self.views.get(&key) else {
            return;
        };
        let palette = &self.palette;
        // SAFETY: GetSysColor has no preconditions.
        let custom_text =
            palette.dark() || palette.foreground() != unsafe { GetSysColor(COLOR_WINDOWTEXT) };
        match view.kind {
            Control::ListView
            | Control::DataGrid
            | Control::TreeView
            | Control::ListBox
            | Control::ComboBox => {
                theme::set_selection(view.handle, palette.selection(fill));
                if matches!(view.kind, Control::ListView | Control::DataGrid) {
                    // SAFETY: The report view is live on this thread.
                    let header = unsafe { SendMessageW(view.handle, LVM_GETHEADER, 0, 0) } as HWND;
                    theme::set_header(
                        header,
                        custom_text.then(|| palette.header(fill)),
                        palette.rtl(),
                    );
                }
            }
            Control::Button | Control::FileButton | Control::FolderButton => {
                let accent = view
                    .props
                    .accent
                    .then(|| palette.accent_button(background))
                    .flatten();
                let disabled = (accent.is_some() || custom_text)
                    .then(|| palette.disabled_button(background))
                    .flatten();
                theme::set_button(view.handle, accent, disabled, palette.rtl());
            }
            Control::Slider | Control::ProgressBar => {
                theme::set_range(view.handle, palette.range(background));
            }
            _ => {}
        }
    }

    /// Bring the whole window up to date with the tree: visit every node,
    /// restyle every control and lay the window out again. This is the
    /// reference that `sync_changed` must match. It runs on a surface's
    /// first sync, when its content root changes, in the spec verify
    /// mode's fresh twins, in the differential tests, and for every batch
    /// under `ROC_WINDOWS_FULL_SYNC=1`.
    pub(crate) fn sync(
        &mut self,
        tree: &Tree,
        wrapper: WindowDeclaration<'_>,
        scopes: &BTreeMap<Key, Key>,
        owner: Key,
        appearance: Appearance,
    ) -> Result<()> {
        let owns = |key: &Key| scopes.get(key) == Some(&owner);
        let focus = self.snapshot_focus();
        self.content = wrapper.content;
        self.set_appearance(appearance);
        self.taskbar_progress = wrapper.taskbar_progress;
        self.sync_status(wrapper.status)?;
        self.prune(owns);
        self.prints.clear();
        self.sync_node(tree, self.content, None)?;
        self.restyle(tree)?;
        self.check_default_button()?;
        self.raster_changes.clear();
        self.mounted = true;
        self.arrange(tree)?;
        if let Some(focus) = focus {
            let reveal = focus.was_in_view;
            self.restore_focus(focus);
            self.reveal_focus(tree, reveal)?;
        }
        Ok(())
    }

    /// Bring the window up to date with what `changes` records, doing work
    /// in proportion to the change rather than to the window (reconcile-4):
    ///
    /// - Only the changed and created nodes, and the parents whose children
    ///   changed, are synced. A change inside a node that reads its own
    ///   subtree, such as a list's rows, syncs that node.
    /// - Only a new palette restyles every control. Otherwise the synced
    ///   controls restyle, and a panel whose background changed restyles
    ///   its subtree (reconcile-5, paint-5).
    /// - The window is laid out again only when a synced node's layout
    ///   description changed, and then only the changed nodes and their
    ///   ancestors are measured again.
    /// - Focus is saved and restored only when a node's children changed or
    ///   the focused control or an ancestor of it changed (reconcile-6).
    ///
    /// `sync` is the reference: both give the same native state. Returns
    /// whether the window's set of views may have changed.
    pub(crate) fn sync_changed(
        &mut self,
        tree: &Tree,
        wrapper: WindowDeclaration<'_>,
        scopes: &BTreeMap<Key, Key>,
        owner: Key,
        appearance: Appearance,
        changes: &Changes,
    ) -> Result<bool> {
        if !self.mounted || wrapper.content != self.content {
            self.sync(tree, wrapper, scopes, owner, appearance)?;
            return Ok(true);
        }
        let owns = |key: &Key| scopes.get(key) == Some(&owner);
        let structure = changes.structure.iter().any(owns);
        // Save focus before any view goes, and only when it could move.
        let focus = if structure || self.focus_touched(tree, changes) {
            self.snapshot_focus()
        } else {
            None
        };
        let restyle = self.set_appearance(appearance);
        self.taskbar_progress = wrapper.taskbar_progress;
        let status = self.sync_status(wrapper.status)?;
        if structure {
            self.prune(owns);
            self.prints.retain(|&key, _| tree.contains(key));
            self.layout_memo.retain(|key| tree.contains(key));
            self.text_cache.retain(|key| tree.contains(key));
        }

        let mut targets = BTreeMap::new();
        // What changed below each mounted collection, so it reads only the
        // rows those nodes belong to (data-1).
        let mut deltas: BTreeMap<Key, Delta> = BTreeMap::new();
        let parents = changes.structure.iter().map(|key| (key, true));
        for (key, restructured) in changes
            .changed
            .iter()
            .map(|key| (key, false))
            .chain(parents)
        {
            if owns(key)
                && let Some((target, tab_owner)) = self.sync_target(tree, *key)
            {
                targets.insert(target, tab_owner);
                if self.views.get(&target).is_some_and(View::is_collection) {
                    let delta = deltas.entry(target).or_default();
                    if restructured {
                        delta.structure.push(*key);
                    } else {
                        delta.changed.push(*key);
                    }
                }
            }
        }
        // A raster shows in its image, or is a shader's input.
        let mut pictures = BTreeSet::new();
        for key in std::mem::take(&mut self.raster_changes) {
            if !tree.contains(key) {
                continue;
            }
            for at in std::iter::once(key).chain(tree.parent(key)) {
                match self.views.get(&at).map(|view| view.kind) {
                    Some(Control::Image) => {
                        pictures.insert(at);
                    }
                    Some(Control::ShaderView) => {
                        if let Some((target, tab_owner)) = self.sync_target(tree, at) {
                            targets.insert(target, tab_owner);
                        }
                    }
                    _ => {}
                }
            }
        }

        // New controls are created in tree order, as the full walk creates
        // them, since a control that layout never places keeps the
        // z-order it was created in.
        let mut targets: Vec<(Key, Option<Key>)> = targets.into_iter().collect();
        if targets.iter().any(|(key, _)| !self.views.contains_key(key)) {
            targets.sort_by_cached_key(|&(key, _)| preorder(tree, key));
        }
        let epoch = native::font_epoch();
        let mut moved = Vec::new();
        let mut default_button = false;
        for &(target, tab_owner) in &targets {
            let (_, collection) = self.sync_view(tree, target, tab_owner, deltas.get(&target))?;
            let Some(view) = self.views.get(&target) else {
                if self.remember_print(tree, target) {
                    moved.push(target);
                }
                continue;
            };
            default_button |= view.props.window_default;
            if view.kind == Control::Image {
                pictures.insert(target);
            }
            // A collection is measured from its native control (row and
            // header heights, tab pages, toolbar rows) and places its radio
            // buttons, so one that read its rows again lays out again.
            if self.remember_print(tree, target) || collection {
                moved.push(target);
            }
        }
        // A packaged font resolved during the sync can reuse a handle.
        let relayout = status == StatusChange::Presence || native::font_epoch() != epoch;

        if restyle {
            self.restyle(tree)?;
        } else {
            if status == StatusChange::Presence {
                self.style_status();
            }
            // A panel whose background changed restyles its subtree, so
            // the targets inside it, such as a remounted panel's children,
            // need no second visit.
            let mut styled = HashSet::new();
            for &(target, _) in &targets {
                if !styled.contains(&target) {
                    self.style_one(tree, target, &mut styled)?;
                }
            }
        }
        if default_button {
            self.check_default_button()?;
        }

        if relayout || !moved.is_empty() {
            if relayout {
                self.layout_memo.clear();
            }
            for key in moved {
                self.invalidate_layout(tree, key);
            }
            let was_in_view = focus.is_none() && self.focus_in_view();
            // Arranging an image shows its raster at its new size.
            for key in self.place(tree)? {
                pictures.remove(&key);
            }
            if focus.is_none() {
                self.reveal_focus(tree, was_in_view)?;
            }
        } else if status == StatusChange::Parts {
            self.arrange_status()?;
        }
        for key in pictures {
            self.refresh_picture(tree, key)?;
        }
        if let Some(focus) = focus {
            let reveal = focus.was_in_view;
            self.restore_focus(focus);
            self.reveal_focus(tree, reveal)?;
        }
        Ok(structure)
    }

    fn set_appearance(&mut self, appearance: Appearance) -> bool {
        if self.appearance == appearance {
            return false;
        }
        // Restyling repaints only the controls whose colors change; a
        // scheme switch repaints the whole frame in theme::frame.
        self.appearance = appearance;
        self.palette = Palette::new(&appearance, self.window);
        true
    }

    fn sync_status(
        &mut self,
        declaration: Option<crate::window_chrome::StatusDeclaration<'_>>,
    ) -> Result<StatusChange> {
        let Some(declaration) = declaration else {
            return Ok(if self.status.take().is_some() {
                StatusChange::Presence
            } else {
                StatusChange::None
            });
        };
        let created = self.status.is_none();
        if created {
            self.status = Some(StatusBar::new(self.window, self.font)?);
        }
        let changed = self.status.as_mut().unwrap().update(declaration);
        Ok(if created {
            StatusChange::Presence
        } else if changed {
            StatusChange::Parts
        } else {
            StatusChange::None
        })
    }

    /// Show new status texts in place. The bar keeps its height, so the
    /// content keeps its layout.
    fn arrange_status(&mut self) -> Result<()> {
        if let Some(status) = &mut self.status {
            let mut client = RECT::default();
            // SAFETY: The client rectangle and app HWND are live.
            unsafe { GetClientRect(self.window, &mut client) };
            status.arrange(
                client.right,
                client.bottom,
                self.dpi,
                self.preferences.text_scale,
            )?;
        }
        Ok(())
    }

    /// Drop the views of nodes this window no longer owns.
    fn prune(&mut self, owns: impl Fn(&Key) -> bool) {
        self.raster_inputs.retain(|key, _| owns(key));
        self.views.retain(|key, view| {
            if owns(key) {
                true
            } else {
                self.handles.remove(&(view.handle as usize));
                if let Some(button) = view.civil_edit.as_ref().and_then(|editor| editor.chooser) {
                    self.handles.remove(&(button as usize));
                }
                false
            }
        });
    }

    fn check_default_button(&self) -> Result<()> {
        if self
            .views
            .values()
            .filter(|view| view.props.window_default)
            .count()
            > 1
        {
            return Err("a window can have only one default button".into());
        }
        Ok(())
    }

    /// The node whose sync reads `key`, and its tab owner, as the full walk
    /// from the content root would reach it: a text is read by its parent,
    /// and a node inside a list, tree, option list, toolbar, grid or shader
    /// by that control. `None` when the walk never reaches `key`, such as a
    /// window declaration or a dialog's content. O(depth).
    fn sync_target(&self, tree: &Tree, key: Key) -> Option<(Key, Option<Key>)> {
        let mut path = vec![key];
        let mut at = key;
        while at != self.content {
            at = tree.parent(at)?;
            path.push(at);
        }
        let mut tab_owner = None;
        let mut parent_owner = None;
        for index in (0..path.len()).rev() {
            let at = path[index];
            let node = tree.node(at);
            let Kind::Element(tag) = &node.kind else {
                // Text and comments sit only below elements.
                return path.get(index + 1).map(|&parent| (parent, parent_owner));
            };
            if tag == "ui-dialog" {
                return None;
            }
            if index == 0 {
                return Some((at, tab_owner));
            }
            let next = path[index - 1];
            parent_owner = tab_owner;
            match Control::from_tag(tag).ok().flatten() {
                Some(Control::Tabs) if tab_panel(tree, node) == Some(next) => {
                    tab_owner = Some(at);
                }
                Some(kind)
                    if kind.is_choice()
                        || matches!(
                            kind,
                            Control::ShaderView
                                | Control::TreeView
                                | Control::Toolbar
                                | Control::DataGrid
                                | Control::ListView
                        ) =>
                {
                    return Some((at, tab_owner));
                }
                _ => {}
            }
        }
        None
    }

    /// The focused control and its key, cheaply.
    fn focused(&self) -> Option<(HWND, Key)> {
        if !self.active() {
            return None;
        }
        // SAFETY: Read this thread's focus window.
        let handle = unsafe { GetFocus() };
        Some((handle, self.focus_key(handle)?))
    }

    /// Whether `changes` touch the focused control or an ancestor of it,
    /// which can hide or disable it.
    fn focus_touched(&self, tree: &Tree, changes: &Changes) -> bool {
        let Some((_, key)) = self.focused() else {
            return false;
        };
        std::iter::successors(Some(key), |&key| tree.parent(key))
            .any(|key| changes.changed.contains(&key))
    }

    /// Whether the focused control is in view, as `reveal_focus` keeps it.
    fn focus_in_view(&self) -> bool {
        self.focused().is_some_and(|(handle, _)| {
            self.focus_bounds(handle).is_some_and(|bounds| {
                bounds.top >= 0 && bounds.top < self.scroll_info(SIF_PAGE).nPage as i32
            })
        })
    }

    /// A fingerprint of everything layout reads about `key`: its item,
    /// whether it stretches in a row, and whether it shows.
    fn print(&self, tree: &Tree, key: Key) -> u64 {
        use std::hash::{Hash, Hasher};
        struct Writer<'a>(&'a mut std::collections::hash_map::DefaultHasher);
        impl std::fmt::Write for Writer<'_> {
            fn write_str(&mut self, text: &str) -> std::fmt::Result {
                self.0.write(text.as_bytes());
                Ok(())
            }
        }
        let nodes = self.nodes(tree);
        let mut hasher = std::collections::hash_map::DefaultHasher::new();
        let _ = std::fmt::Write::write_fmt(
            &mut Writer(&mut hasher),
            format_args!("{:?}", nodes.item(key)),
        );
        nodes.flex(key).hash(&mut hasher);
        if let Some(view) = self.views.get(&key) {
            view.progress.visible().hash(&mut hasher);
        }
        hasher.finish()
    }

    /// Record `key`'s layout fingerprint and say whether it changed.
    fn remember_print(&mut self, tree: &Tree, key: Key) -> bool {
        let print = self.print(tree, key);
        self.prints.insert(key, print) != Some(print)
    }

    /// Forget the measurements of `key` and its ancestors.
    fn invalidate_layout(&mut self, tree: &Tree, key: Key) {
        self.layout_memo.invalidate(key);
        let mut child = key;
        while child != self.content
            && let Some(parent) = tree.parent(child)
        {
            self.layout_memo.invalidate_above(parent, child);
            child = parent;
        }
    }

    /// Show an image's current raster and fit at its arranged size.
    fn refresh_picture(&mut self, tree: &Tree, key: Key) -> Result<()> {
        let pixels = self.picture_pixels(tree, key);
        let Some(view) = self.views.get_mut(&key) else {
            return Ok(());
        };
        if let (Some(picture), Some(size)) = (&mut view.picture, view.picture_size) {
            let contain = tree.node(key).attr("fit") == Some("contain");
            picture.update(pixels, contain, size)?;
            self.shown_images.insert(key);
        }
        Ok(())
    }

    fn active(&self) -> bool {
        // SAFETY: Activation and input focus are local to this UI thread.
        unsafe { GetActiveWindow() == self.window && IsWindowEnabled(self.window) != 0 }
    }

    fn tab_order(&self) -> Vec<HWND> {
        // SAFETY: The native dialog order descends into WS_EX_CONTROLPARENT composites.
        unsafe {
            let first = GetNextDlgTabItem(self.window, null_mut(), 0);
            let mut order = Vec::new();
            let mut next = first;
            while !next.is_null() && !order.contains(&next) {
                order.push(next);
                next = GetNextDlgTabItem(self.window, next, 0);
            }
            order
        }
    }

    fn focus_key(&self, mut handle: HWND) -> Option<Key> {
        let focus = handle;
        while !handle.is_null() && handle != self.window {
            if let Some(&key) = self.handles.get(&(handle as usize)) {
                return Some(key);
            }
            // SAFETY: Walk live child ownership on the UI thread.
            handle = unsafe { GetAncestor(handle, GA_PARENT) };
        }
        self.grid_key(focus)
    }

    fn focus_eligible(&self, mut handle: HWND) -> bool {
        // SAFETY: Descendants, including internal editor HWNDs, must be visible
        // and enabled through their entire native parent chain.
        unsafe {
            while !handle.is_null() && handle != self.window {
                if IsWindowEnabled(handle) == 0
                    || GetWindowLongPtrW(handle, GWL_STYLE) & WS_VISIBLE as isize == 0
                {
                    return false;
                }
                handle = GetAncestor(handle, GA_PARENT);
            }
        }
        handle == self.window
    }

    fn snapshot_focus(&self) -> Option<FocusSnapshot> {
        if !self.active() {
            return None;
        }
        // SAFETY: Read this thread's active child, including composite descendants.
        let handle = unsafe { GetFocus() };
        let key = self.focus_key(handle)?;
        let mut owners = Vec::new();
        let mut owner = self.views[&key].tab_owner;
        while let Some(key) = owner {
            owners.push(key);
            owner = self.views[&key].tab_owner;
        }
        let order: Vec<_> = self
            .tab_order()
            .into_iter()
            .filter_map(|handle| self.focus_key(handle))
            .collect();
        let mut nearby = Vec::new();
        if let Some(index) = order.iter().position(|&item| item == key) {
            for distance in 1..order.len() {
                nearby.extend(order.get(index + distance));
                nearby.extend(
                    index
                        .checked_sub(distance)
                        .and_then(|before| order.get(before)),
                );
            }
        }
        let was_in_view = self.focus_bounds(handle).is_some_and(|bounds| {
            bounds.top >= 0 && bounds.top < self.scroll_info(SIF_PAGE).nPage as i32
        });
        Some(FocusSnapshot {
            handle,
            was_in_view,
            key,
            owners,
            nearby,
        })
    }

    fn restore_focus(&self, focus: FocusSnapshot) {
        if !self.active() {
            return;
        }
        let handle = if self.focus_key(focus.handle) == Some(focus.key)
            && self.focus_eligible(focus.handle)
        {
            focus.handle
        } else {
            let order = self.tab_order();
            focus
                .owners
                .into_iter()
                .chain(focus.nearby)
                .find_map(|key| {
                    order
                        .iter()
                        .copied()
                        .find(|&item| self.focus_key(item) == Some(key))
                })
                .or_else(|| order.first().copied())
                .unwrap_or(self.window)
        };
        // SAFETY: The chosen replacement is live in the settled layout.
        unsafe {
            if GetFocus() != handle {
                SetFocus(handle);
            }
        }
    }

    pub(crate) fn reveal_focus(&mut self, tree: &Tree, force: bool) -> Result<()> {
        if !self.active() {
            self.last_focus = null_mut();
            return Ok(());
        }
        // SAFETY: Only query focus and geometry on the active surface's UI thread.
        let handle = unsafe { GetFocus() };
        if !force && handle == self.last_focus {
            return Ok(());
        }
        self.last_focus = handle;
        let Some(bounds) = self.focus_bounds(handle) else {
            return Ok(());
        };
        let available = self.scroll_info(SIF_PAGE).nPage as i32;
        let shift = if bounds.top < 0 || bounds.bottom - bounds.top > available {
            bounds.top
        } else {
            (bounds.bottom - available).max(0)
        };
        if shift != 0 {
            self.scroll_to(self.scroll_position + shift)?;
        }
        let _ = tree;
        Ok(())
    }

    fn focus_bounds(&self, handle: HWND) -> Option<RECT> {
        self.focus_key(handle)
            .filter(|_| self.focus_eligible(handle))?;
        let mut bounds = RECT::default();
        // SAFETY: The focus is a live descendant of this surface.
        unsafe {
            if GetWindowRect(handle, &mut bounds) == 0 {
                return None;
            }
            MapWindowPoints(
                null_mut(),
                self.window,
                (&mut bounds as *mut RECT).cast(),
                2,
            );
        }
        // A far control reports the clamp, not where its layout puts it.
        if let Some((_, top)) = far_origin(handle) {
            bounds.bottom += top - bounds.top;
            bounds.top = top;
        }
        Some(bounds)
    }

    /// The full walk: sync `key` and everything below it that the content
    /// shows, recording each node's layout fingerprint.
    fn sync_node(&mut self, tree: &Tree, key: Key, tab_owner: Option<Key>) -> Result<()> {
        let (below, _) = self.sync_view(tree, key, tab_owner, None)?;
        if matches!(tree.node(key).kind, Kind::Element(_)) {
            self.remember_print(tree, key);
        }
        match below {
            Below::Children => {
                for &child in &tree.node(key).children {
                    self.sync_node(tree, child, tab_owner)?;
                }
            }
            Below::Page(panel) => self.sync_node(tree, panel, Some(key))?,
            Below::Nothing => {}
        }
        Ok(())
    }

    /// Bring one node's view up to date, and say how far the walk goes
    /// below it and whether a collection read its rows again. A collection
    /// whose subtree, font, DPI and enabled state are unchanged since it
    /// last read them skips its rows (data-1). Given `delta`, what changed
    /// below it since its last sync, it reads only the rows that holds.
    fn sync_view(
        &mut self,
        tree: &Tree,
        key: Key,
        tab_owner: Option<Key>,
        delta: Option<&Delta>,
    ) -> Result<(Below, bool)> {
        work::count(Op::SyncVisit);
        let node = tree.node(key);
        if let Kind::Element(tag) = &node.kind {
            if tag == "ui-dialog" {
                return Ok((Below::Nothing, false));
            }
            if let Some(kind) = Control::from_tag(tag)? {
                if let std::collections::btree_map::Entry::Vacant(slot) = self.views.entry(key) {
                    let view = View::new(self.window, self.font, kind)?;
                    self.handles.insert(view.handle as usize, key);
                    if let Some(button) = view.civil_edit.as_ref().and_then(|editor| editor.chooser)
                    {
                        self.handles.insert(button as usize, key);
                    }
                    slot.insert(view);
                }
                let caption = match kind {
                    Control::Panel => String::new(),
                    Control::Checkbox | Control::ToggleSwitch | Control::AggregateCheckbox => {
                        node.attr("title").unwrap_or("").into()
                    }
                    Control::Edit => node.attr("value").unwrap_or("").into(),
                    Control::RadioGroup
                    | Control::Tabs
                    | Control::TreeView
                    | Control::FileDropTarget => node.attr("label").unwrap_or("").into(),
                    Control::TextArea => canonical_lines(node.attr("value").unwrap_or("")),
                    Control::Image | Control::ShaderView | Control::Toolbar => {
                        node.attr("label").unwrap_or("").into()
                    }
                    _ => tree.caption(key),
                };
                let shader_inputs = (kind == Control::ShaderView).then(|| {
                    ShaderInputs::read(&self.assets, tree, key, |child| self.raster(child))
                });
                let view = self.views.get_mut(&key).unwrap();
                view.tab_owner = tab_owner;
                if kind == Control::Text {
                    let role = FontRole::read(node.attr("text-style").unwrap_or(""));
                    let typeface = Typeface::read(node);
                    if role != view.font_role || typeface != view.typeface {
                        view.font_role = role;
                        view.typeface = typeface;
                        view.rebuild_text_font(
                            &self.fonts,
                            &self.font_registry,
                            &self.assets,
                            &caption,
                        );
                    } else if caption != view.props.caption && view.packaged_font.is_some() {
                        let font = view.resolve_text_font(
                            &self.fonts,
                            view.packaged_font.as_ref(),
                            &caption,
                        );
                        view.set_text_font(font);
                    }
                }
                view.update(
                    self.window,
                    self.font,
                    Props {
                        caption,
                        civil: kind
                            .civil()
                            .map(|mode| CivilValue::parse(mode, node.attr("value").unwrap_or("")))
                            .transpose()?,
                        label: node.attr("label").unwrap_or("").into(),
                        placeholder: node.attr("placeholder").unwrap_or("").into(),
                        enabled: node.attr("enabled").is_none_or(enabled_flag),
                        check_state: if kind == Control::AggregateCheckbox {
                            match node.attr("check-state") {
                                Some("true") => BST_CHECKED,
                                Some("mixed") => BST_INDETERMINATE,
                                _ => BST_UNCHECKED,
                            }
                        } else {
                            u32::from(node.attr("checked").is_some_and(enabled_flag))
                        },
                        window_default: node.attr("window-default").is_some_and(enabled_flag),
                        accent: node.attr("emphasis") == Some("accent"),
                        command_icon: node.attr("command-icon").unwrap_or("").into(),
                        editable: node.attr("editable").is_some_and(enabled_flag),
                        ellipsize: node.attr("ellipsize-end").is_some_and(enabled_flag),
                    },
                )?;
                if matches!(kind, Control::Image | Control::ShaderView) || tag == "ui-status-text" {
                    let role = if tag == "ui-status-text" {
                        Role::Status {
                            polite: node.attr("announcement") == Some("polite"),
                        }
                    } else {
                        Role::Graphic {
                            included: node.attr("graphic-kind") != Some("decorative")
                                && node.attr("graphic-present") != Some("false")
                                && !view.props.caption.trim().is_empty(),
                        }
                    };
                    let semantic = Semantics {
                        name: view.props.caption.clone(),
                        details: node.attr("graphic-details").unwrap_or("").into(),
                        role,
                    };
                    if let Some(provider) = &view.semantics {
                        provider.update(semantic);
                    } else {
                        view.semantics = Some(ElementProvider::new(view.handle, semantic)?);
                    }
                }
                let keys = node.listens("keydown") || node.listens("keyup");
                if !view.input_attached && (keys || node.attr("pointer-zone").is_some()) {
                    surface_input::attach(view.handle, keys)?;
                    view.input_attached = true;
                }
                if kind == Control::Slider {
                    view.slider.sync(view.handle, node)?;
                }
                if let (Some(shader), Some(inputs)) = (&mut view.shader, shader_inputs) {
                    shader.set_inputs(inputs);
                    return Ok((Below::Nothing, false));
                }
                if kind == Control::ProgressBar {
                    let requested = Progress::parse(node.attr("progress").unwrap_or("idle"))?;
                    view.progress
                        .update(view.handle, requested, self.preferences.animations);
                }
                if kind == Control::Button {
                    view.button_icon.sync(
                        view.handle,
                        &self.assets,
                        &view.props.command_icon,
                        self.dpi,
                    );
                }
                if let Some(grid) = &mut view.grid {
                    grid.mount_automation(view.handle, &view.props.label)?;
                }
                let collection = kind == Control::TreeView
                    || kind.is_choice()
                    || view.toolbar.is_some()
                    || view.grid.is_some()
                    || view.list_view.is_some();
                if !collection {
                    return Ok((Below::Children, false));
                }
                let below = if kind == Control::Tabs {
                    Below::Page(tab_panel(tree, node).ok_or("tab strip is missing its page")?)
                } else {
                    Below::Nothing
                };
                let stamp = (
                    node.subtree_revision(),
                    self.font as usize,
                    self.dpi,
                    view.props.enabled,
                );
                if view.collection_synced == Some(stamp) {
                    return Ok((below, false));
                }
                // A delta holds every change since the last sync, so it
                // serves only a collection that synced before.
                let delta = delta.filter(|_| view.collection_synced.is_some());
                view.collection_synced = None;
                if kind == Control::TreeView {
                    view.tree.sync(view.handle, tree, key, delta)?;
                } else if kind.is_choice() {
                    view.choices
                        .sync(view.handle, self.font, kind, tree, key, delta)?;
                } else if let Some(toolbar) = &mut view.toolbar {
                    toolbar.sync(view.handle, tree, key, &self.assets, self.dpi)?;
                } else if let Some(grid) = &mut view.grid {
                    grid.sync(
                        tree,
                        key,
                        view.handle,
                        self.font,
                        self.dpi,
                        view.props.enabled,
                        delta,
                    )?;
                    grid.report_mut()
                        .sync_sort(view.handle, node.attr("sort").unwrap_or(""))?;
                } else if let Some(report) = &mut view.list_view {
                    report.sync_tree(view.handle, self.font, self.dpi, tree, key, delta)?;
                    report.sync_sort(view.handle, node.attr("sort").unwrap_or(""))?;
                }
                view.collection_synced = Some(stamp);
                return Ok((below, true));
            }
            return Ok((Below::Children, false));
        }
        Ok((Below::Nothing, false))
    }

    pub(crate) fn scroll(&mut self, tree: &Tree, request: u16, wheel: Option<i16>) -> Result<()> {
        let scroll = self.scroll_info(SIF_ALL);
        let position = if let Some(wheel) = wheel {
            self.wheel_delta += i32::from(wheel);
            let lines = self.wheel_delta / 120;
            self.wheel_delta %= 120;
            self.scroll_position - lines * scale(self.dpi, 48)
        } else {
            let page = scroll.nPage as i32;
            let line = scale(self.dpi, 18);
            match i32::from(request) {
                SB_LINEUP => self.scroll_position - line,
                SB_LINEDOWN => self.scroll_position + line,
                SB_PAGEUP => self.scroll_position - page,
                SB_PAGEDOWN => self.scroll_position + page,
                SB_THUMBTRACK | SB_THUMBPOSITION => scroll.nTrackPos,
                SB_TOP => 0,
                SB_BOTTOM => scroll.nMax,
                _ => return Ok(()),
            }
        };
        let _ = tree;
        self.scroll_to(position)
    }

    /// Scroll the content to `position` without laying it out again. The
    /// layout and every control's place within it are unchanged, so one
    /// `ScrollWindowEx` shifts the pixels and moves every child window,
    /// and only the strip it uncovers repaints. The status bar is a child
    /// too, so it moves back.
    fn scroll_to(&mut self, position: i32) -> Result<()> {
        let position = position.clamp(0, self.scroll_extent);
        let delta = self.scroll_position - position;
        if delta == 0 {
            return Ok(());
        }
        self.scroll_position = position;
        let info = SCROLLINFO {
            cbSize: std::mem::size_of::<SCROLLINFO>() as u32,
            fMask: SIF_POS,
            nPos: position,
            ..SCROLLINFO::default()
        };
        native::set_scroll_info(self.window, SB_VERT, &info, true);
        let mut client = RECT::default();
        // SAFETY: The client rectangle and app HWND are live.
        unsafe { GetClientRect(self.window, &mut client) };
        let page = RECT {
            bottom: self.page_height.min(client.bottom),
            ..client
        };
        native::scroll_children(self.window, 0, delta, &page);
        let moved = settle_far(self.window, delta, self.page_height);
        for view in self.views.values_mut() {
            if let Some(placed) = &mut view.combo_position {
                placed.2 += delta;
            }
            if let Some(grid) = &mut view.grid {
                // A far grid's status line followed the grid's clamped
                // place, so it follows the grid again once that moves.
                if moved.contains(&view.handle)
                    && let Some((_, status_height)) = view.grid_placed
                {
                    grid.arrange(view.handle, self.window, self.font, status_height)?;
                }
                grid.position_editor(view.handle, self.window);
                grid.publish_automation(view.handle);
            }
        }
        if let Some(status) = &mut self.status {
            status.arrange(
                client.right,
                client.bottom,
                self.dpi,
                self.preferences.text_scale,
            )?;
            // The round trip leaves the bar's lowest rows stale.
            native::invalidate(status.handle, true);
        }
        Ok(())
    }

    fn scroll_info(&self, mask: u32) -> SCROLLINFO {
        scroll_info(self.window, mask)
    }

    fn nodes<'a>(&'a self, tree: &'a Tree) -> Nodes<'a> {
        Nodes {
            tree,
            views: &self.views,
            font: self.font,
            dpi: self.dpi,
        }
    }

    /// Lay the window out again from scratch, as a resize, a DPI or font
    /// change, or a change made outside a sync needs.
    pub(crate) fn arrange(&mut self, tree: &Tree) -> Result<()> {
        self.layout_memo.clear();
        self.place(tree).map(drop)
    }

    /// Lay the window out, reusing the measurements and placements of
    /// nodes whose layout did not change, and arrange only the controls
    /// whose placement changed. Returns the keys it arranged.
    fn place(&mut self, tree: &Tree) -> Result<Vec<Key>> {
        let _span = work::span(work::Span::Arrange);
        work::count(Op::Arrange);
        // SAFETY: The window owns the device context until ReleaseDC below.
        let dc = unsafe { GetDC(self.window) };
        if dc.is_null() {
            return Ok(Vec::new());
        }
        // SAFETY: Re-select the original font before returning the DC.
        let previous = unsafe { SelectObject(dc, self.font) };
        let epoch = native::font_epoch();
        if epoch != self.memo_epoch {
            self.layout_memo.clear();
            self.memo_epoch = epoch;
        }
        self.text_cache.begin(epoch);
        // A layout from scratch reads every text, so it can drop the rest.
        let fresh = self.layout_memo.is_empty();
        let arranged_at = self.scroll_position;
        let memo = std::mem::take(&mut self.layout_memo);
        let nodes = Nodes {
            tree,
            views: &self.views,
            font: self.font,
            dpi: self.dpi,
        };
        let mut measure = Cached {
            inner: Hdc {
                dc,
                selected: self.font,
                views: &self.views,
            },
            cache: &mut self.text_cache,
        };
        let mut layout = Layout::resume(&nodes, &mut measure, self.dpi, memo);
        let window = self.window;
        let (status, scroll_position) = (&mut self.status, &mut self.scroll_position);
        let (scroll_extent, page_height) = (&mut self.scroll_extent, &mut self.page_height);
        let (dpi, text_scale, content) = (self.dpi, self.preferences.text_scale, self.content);
        // The scrollbar shows only while content overflows. Showing or
        // hiding it changes the client width, so lay out again at the new
        // width; the layout keeps its measurements between widths.
        // Narrower content is never shorter, so this settles.
        // Returns the last width's changes, and whether an earlier width was
        // laid out too.
        let mut place = || -> Result<(Vec<Change>, bool)> {
            let mut changes = Vec::new();
            for attempt in 0..3 {
                if attempt > 0 {
                    changes.clear();
                }
                let mut client = RECT::default();
                // SAFETY: The client rectangle and app HWND are live.
                unsafe { GetClientRect(window, &mut client) };
                let reserved = match status {
                    Some(status) => status.arrange(client.right, client.bottom, dpi, text_scale)?,
                    None => 0,
                };
                let content_height = client.bottom - reserved;
                let height = layout
                    .place_changes(content, client.right.max(1), &mut changes)
                    .1;

                let height = height.max(1);
                *scroll_extent = (height - content_height).max(0);
                *page_height = content_height;
                *scroll_position = (*scroll_position).clamp(0, *scroll_extent);
                let scroll = SCROLLINFO {
                    cbSize: std::mem::size_of::<SCROLLINFO>() as u32,
                    fMask: SIF_RANGE | SIF_PAGE | SIF_POS,
                    nMin: 0,
                    nMax: height - 1,
                    nPage: content_height.max(0) as u32,
                    nPos: *scroll_position,
                    ..SCROLLINFO::default()
                };
                let current = scroll_info(window, SIF_RANGE | SIF_PAGE | SIF_POS);
                let mut after = client;
                if (current.nMin, current.nMax, current.nPage, current.nPos)
                    != (scroll.nMin, scroll.nMax, scroll.nPage, scroll.nPos)
                {
                    native::set_scroll_info(window, SB_VERT, &scroll, true);
                    // SAFETY: The window owns its standard scrollbar.
                    unsafe { GetClientRect(window, &mut after) };
                }
                if after.right == client.right && after.bottom == client.bottom {
                    return Ok((changes, attempt > 0));
                }
            }
            Ok((changes, true))
        };
        let placed = place();
        let memo = layout.into_memo();
        // A scroll position the content no longer reaches moved every
        // control, and a scrollbar that came or went laid the window out at
        // two widths, so every placement is a change.
        let placed = placed.map(|(changes, resized)| {
            if self.scroll_position == arranged_at && !resized {
                return (changes, fresh);
            }
            let mut after = None;
            let all = memo
                .placements(&nodes, content)
                .into_iter()
                .map(|placement| Change {
                    placement,
                    after: after.replace(placement.key),
                })
                .collect();
            (all, true)
        });
        #[cfg(test)]
        {
            self.placements = memo.placements(&nodes, content);
        }
        self.layout_memo = memo;
        // SAFETY: Restore the DC's font and return it.
        unsafe {
            SelectObject(dc, previous);
            ReleaseDC(self.window, dc);
        }
        if fresh {
            self.text_cache.sweep();
        }
        // `everything` when the changes list every placement.
        let (changes, everything) = placed?;
        let gone = self.layout_memo.take_gone();
        let mut arranged = Vec::with_capacity(changes.len());
        for Change {
            placement: item,
            after,
        } in changes
        {
            // Each control goes right after the last window of the control
            // before it in tab order, which an earlier change or arrange
            // left in place.
            let mut after = match after.and_then(|key| self.views.get(&key)) {
                Some(view) if !view.tail.is_null() => view.tail,
                Some(view) => view.handle,
                None => self
                    .status
                    .as_ref()
                    .map_or(HWND_TOP, |status| status.handle),
            };
            arranged.push(item.key);
            let pixels = self.picture_pixels(tree, item.key);
            let view = self.views.get_mut(&item.key).unwrap();
            let y = item.y - self.scroll_position;
            let visible = view.kind != Control::ProgressBar || view.progress.visible();
            let mut label_height = 0;
            if item.label_height > 0 {
                label_height = item.label_height;
                if view.label_text != *view.label_title() {
                    let title = view.label_title().into_owned();
                    set_text(view.label, &title);
                    view.label_text = title;
                }
                position_visible(
                    view.label,
                    after,
                    item.x,
                    y,
                    item.width,
                    label_height,
                    visible || view.progress.steady(),
                );
                after = view.label;
            }
            if !view.label.is_null() && label_height == 0 {
                // SAFETY: The label belongs to this thread and is optional.
                unsafe { ShowWindow(view.label, SW_HIDE) };
            }
            let control_y = y + label_height;
            let chooser = view.civil_edit.as_ref().and_then(|editor| editor.chooser);
            let control_height = item.height
                - label_height
                - item.chooser_height
                - if view.grid.is_some() || view.civil_edit.is_some() {
                    item.detail_height
                } else {
                    0
                };
            let edit_width = if chooser.is_some() && item.chooser_height == 0 {
                item.width - item.chooser_width - scale(self.dpi, 6)
            } else {
                item.width
            };
            if let Some(picture) = &mut view.picture {
                let contain = tree.node(item.key).attr("fit") == Some("contain");
                picture.update(pixels, contain, (item.width, control_height))?;
                view.picture_size = Some((item.width, control_height));
                self.shown_images.insert(item.key);
            }
            if let Some(shader) = &mut view.shader {
                shader.set_size(item.width, control_height);
            }
            if view.kind == Control::ComboBox {
                let dropdown_height = control_height + scale(self.dpi, 200);
                let placement = (after, item.x, control_y, item.width, dropdown_height);
                // Repositioning an already laid-out combo can close its
                // dropdown, so only restore its place in the order when
                // another control moved around it.
                if view.combo_position == Some(placement) {
                    order_after(view.handle, after);
                } else {
                    position(
                        view.handle,
                        after,
                        item.x,
                        control_y,
                        item.width,
                        dropdown_height,
                    );
                    view.combo_position = Some(placement);
                }
            } else {
                // A grid's in-place editor paints over the grid, so it sits
                // just above it in the sibling order and in the chain.
                if let Some(editor) = view.grid.as_ref().and_then(|grid| grid.editor()) {
                    order_after(editor, after);
                    after = editor;
                }
                position_visible(
                    view.handle,
                    after,
                    item.x,
                    control_y,
                    edit_width,
                    control_height,
                    visible,
                );
            }
            if view.kind == Control::RadioGroup {
                view.choices
                    .arrange(item.width, item.detail_height, scale(self.dpi, 12));
            }
            if let Some(editor) = &view.civil_edit {
                if let Some(annotation) = &mut view.native_name {
                    annotation.help(editor.help());
                }
                let mut after = view.handle;
                if let Some(button) = chooser {
                    let gap = scale(self.dpi, 6);
                    let (x, y, width) = if item.chooser_height == 0 {
                        (item.x + edit_width + gap, control_y, item.chooser_width)
                    } else {
                        (item.x, control_y + control_height + gap, item.chooser_width)
                    };
                    position(button, after, x, y, width, control_height);
                    after = button;
                }
                position(
                    editor.note,
                    after,
                    item.x,
                    control_y + control_height + item.chooser_height,
                    item.width,
                    item.detail_height,
                );
            }
            view.tail = if let Some(grid) = &mut view.grid {
                view.grid_placed = Some((item.width, item.detail_height));
                let status =
                    grid.arrange(view.handle, self.window, self.font, item.detail_height)?;
                if let (Some((_, text, dark)), false) = (view.colors, view.chrome.0.is_null()) {
                    theme::set_colors(status, view.chrome.0, view.chrome.1, text, dark, false);
                }
                status
            } else if let Some(editor) = &view.civil_edit {
                editor.note
            } else {
                view.handle
            };
        }
        // A control layout does not place, such as a panel's second child,
        // shows nothing: hide it rather than leave it where it last was.
        if everything {
            let placed: HashSet<Key> = arranged.iter().copied().collect();
            for (key, view) in &self.views {
                if !placed.contains(key) {
                    view.hide();
                }
            }
        } else {
            for key in gone {
                self.hide_subtree(tree, key);
            }
        }
        Ok(arranged)
    }

    /// Hide the controls of `key` and everything below it.
    fn hide_subtree(&self, tree: &Tree, key: Key) {
        if !tree.contains(key) {
            return;
        }
        if let Some(view) = self.views.get(&key) {
            view.hide();
        }
        for &child in &tree.node(key).children {
            self.hide_subtree(tree, child);
        }
    }

    fn picture_pixels(&self, tree: &Tree, key: Key) -> Option<Arc<Pixels>> {
        let node = tree.node(key);
        match &node.kind {
            Kind::Element(tag) if tag == "ui-asset-image" => self.raster(key),
            Kind::Element(tag) if tag == "ui-image" => {
                node.children.iter().find_map(|&child| self.raster(child))
            }
            _ => None,
        }
    }
    pub(crate) fn clear_children(&mut self) {
        self.views.clear();
        self.status = None;
    }
}

impl Drop for Surface {
    fn drop(&mut self) {
        self.clear_children();
    }
}

struct FocusSnapshot {
    handle: HWND,
    was_in_view: bool,
    key: Key,
    owners: Vec<Key>,
    nearby: Vec<Key>,
}

/// `key`'s position in a preorder walk of the tree: the index of each
/// node on its path within its parent.
fn preorder(tree: &Tree, key: Key) -> Vec<usize> {
    let mut path = Vec::new();
    let mut at = key;
    while let Some(parent) = tree.parent(at) {
        path.push(
            tree.node(parent)
                .children
                .iter()
                .position(|&child| child == at)
                .unwrap_or(usize::MAX),
        );
        at = parent;
    }
    path.reverse();
    path
}

fn tab_panel(tree: &Tree, node: &Node) -> Option<Key> {
    node.children.iter().copied().find(
        |&child| matches!(&tree.node(child).kind, Kind::Element(tag) if tag == "ui-tab-panel"),
    )
}

fn number(node: &Node, key: &str, fallback: i32) -> i32 {
    node.attr(key)
        .and_then(|text| text.parse().ok())
        .unwrap_or(fallback)
        .clamp(0, 4096)
}

/// The wire tree and its mounted views, described for `crate::layout`.
struct Nodes<'a> {
    tree: &'a Tree,
    views: &'a BTreeMap<Key, View>,
    font: HFONT,
    dpi: u32,
}

impl Source for Nodes<'_> {
    fn item(&self, key: Key) -> Item<'_> {
        let node = self.tree.node(key);
        let Kind::Element(tag) = &node.kind else {
            return Item::Skip;
        };
        if tag == "ui-dialog" {
            return Item::Skip;
        }
        let surface = Font(self.font as usize);
        let Some(view) = self.views.get(&key) else {
            let default_spacing = if tag == "ui-tab-panel" { 0 } else { 8 };
            return Item::Stack {
                row: tag == "ui-hstack",
                padding: number(node, "padding", 0),
                spacing: number(node, "spacing", default_spacing),
                stack_below: number(node, "stack-below", 0),
                children: node.children.as_slice(),
            };
        };
        let label = || {
            let title = view.label_title();
            (!view.label.is_null() && !title.is_empty()).then_some(title)
        };
        match view.kind {
            Control::Panel => {
                return Item::Panel {
                    padding: number(node, "padding", 12),
                    fill: node.attr("fill").is_some_and(enabled_flag),
                    child: node.children.first().copied(),
                };
            }
            Control::FileDropTarget => {
                return Item::DropTarget {
                    font: surface,
                    children: node.children.as_slice(),
                };
            }
            Control::Tabs => {
                if let Some(panel) = tab_panel(self.tree, node) {
                    return Item::Tabs {
                        font: surface,
                        label: label(),
                        panel,
                    };
                }
            }
            _ => {}
        }
        let natural = match view.kind {
            Control::Text => Natural::Text {
                ellipsize: view.props.ellipsize,
            },
            Control::Button | Control::FileButton | Control::FolderButton => Natural::Button {
                icon: view.button_icon.width(self.dpi),
            },
            Control::Checkbox | Control::AggregateCheckbox => Natural::Checkbox,
            Control::ToggleSwitch => Natural::Toggle,
            Control::Edit | Control::DatePicker | Control::TimePicker | Control::ComboBox => {
                Natural::Field
            }
            Control::Slider => Natural::Slider,
            Control::ProgressBar => Natural::Progress {
                steady: view.progress.steady(),
                height: number(node, "height", 16),
            },
            Control::ListBox => Natural::ListBox {
                rows: number(node, "visible-rows", 6),
            },
            Control::RadioGroup => Natural::Radio {
                choices: view.choices.count() as i32,
            },
            Control::TextArea => Natural::TextArea {
                rows: number(node, "rows", 5),
            },
            Control::Toolbar => Natural::Toolbar,
            Control::ListView | Control::DataGrid => Natural::Report {
                rows: number(node, "visible-rows", 8),
            },
            Control::TreeView => Natural::Tree {
                rows: number(node, "visible-rows", 8),
            },
            Control::Image | Control::ShaderView => Natural::Fixed {
                width: number(node, "width", 128),
                height: number(node, "height", 96),
            },
            Control::Tabs | Control::Panel | Control::FileDropTarget => Natural::Container,
        };
        let detail = match (view.kind, &view.grid) {
            (Control::RadioGroup, _) => Detail::Radio,
            (Control::DataGrid, Some(grid)) => Detail::Grid(grid.status_text()),
            _ => Detail::None,
        };
        Item::Leaf(Leaf {
            // A text paints and measures in its own resolved font.
            font: if view.kind == Control::Text {
                Font(view.label_font as usize)
            } else {
                surface
            },
            natural,
            caption: &view.props.caption,
            label: label(),
            detail,
            civil: view.civil_edit.as_ref().map(|editor| Civil {
                help: editor.help(),
                chooser: editor.chooser.is_some(),
            }),
        })
    }

    fn flex(&self, key: Key) -> bool {
        self.tree.node(key).attr("fill").is_some_and(enabled_flag)
            || self
                .views
                .get(&key)
                .is_some_and(|view| view.kind.is_edit() || view.kind.civil().is_some())
    }
}

/// Text metrics from a DC, and control metrics from the mounted controls.
struct Hdc<'a> {
    dc: HDC,
    /// The font now selected into `dc`.
    selected: HFONT,
    views: &'a BTreeMap<Key, View>,
}

impl Hdc<'_> {
    fn select(&mut self, font: Font) {
        let font = font.0 as HFONT;
        if font != self.selected {
            // SAFETY: The DC is live for the layout, and arrange restores
            // its original font before releasing it.
            unsafe { SelectObject(self.dc, font) };
            self.selected = font;
        }
    }
}

impl Measure for Hdc<'_> {
    fn text_width(&mut self, _: TextId, font: Font, text: &str) -> i32 {
        self.select(font);
        text_width(self.dc, text)
    }

    fn wrap_height(&mut self, _: TextId, font: Font, text: &str, width: i32) -> i32 {
        self.select(font);
        wrap_height(self.dc, text, width)
    }

    fn line_height(&mut self, font: Font) -> i32 {
        self.select(font);
        line_height(self.dc)
    }

    fn tab_page(&mut self, key: Key, width: i32, height: i32) -> (i32, i32, i32) {
        let mut page = RECT {
            right: width,
            bottom: height,
            ..RECT::default()
        };
        // SAFETY: The tab is live and the native message fills this rectangle.
        unsafe {
            SendMessageW(
                self.views[&key].handle,
                TCM_ADJUSTRECT,
                0,
                &mut page as *mut _ as LPARAM,
            );
        }
        (page.left, page.top, page.right)
    }

    fn list_row_height(&mut self, key: Key) -> Option<i32> {
        // SAFETY: The HWND is a live fixed-height native list box.
        let height = unsafe { SendMessageW(self.views[&key].handle, LB_GETITEMHEIGHT, 0, 0) };
        i32::try_from(height).ok().filter(|&height| height > 0)
    }

    fn tree_row_height(&mut self, key: Key) -> i32 {
        // SAFETY: This measures a live native tree using the current UI font.
        unsafe { SendMessageW(self.views[&key].handle, TVM_GETITEMHEIGHT, 0, 0) as i32 }
    }

    fn toolbar_height(&mut self, key: Key, width: i32, dpi: u32) -> i32 {
        let view = &self.views[&key];
        view.toolbar
            .as_ref()
            .unwrap()
            .height(view.handle, width, dpi)
    }

    fn report_height(&mut self, key: Key, rows: i32, dpi: u32) -> i32 {
        let view = &self.views[&key];
        view.list_view
            .as_ref()
            .or_else(|| view.grid.as_ref().map(|grid| grid.report()))
            .unwrap()
            .height(view.handle, rows, dpi)
    }
}

fn scroll_info(window: HWND, mask: u32) -> SCROLLINFO {
    let mut scroll = SCROLLINFO {
        cbSize: std::mem::size_of::<SCROLLINFO>() as u32,
        fMask: mask,
        ..SCROLLINFO::default()
    };
    // SAFETY: scroll is writable and its size accurately describes it.
    unsafe { GetScrollInfo(window, SB_VERT, &mut scroll) };
    scroll
}

thread_local! {
    static COMPOSING: RefCell<BTreeSet<usize>> = const { RefCell::new(BTreeSet::new()) };
}

pub(crate) fn composing(hwnd: HWND) -> bool {
    COMPOSING.with(|active| active.borrow().contains(&(hwnd as usize)))
}

fn edit_is_active(hwnd: HWND) -> bool {
    // SAFETY: Focus belongs to the UI thread that owns the edit.
    (unsafe { GetFocus() == hwnd }) || composing(hwnd)
}

fn canonical_lines(text: &str) -> String {
    text.replace("\r\n", "\n").replace('\r', "\n")
}

fn native_lines(text: &str) -> String {
    text.replace('\n', "\r\n")
}

unsafe extern "system" fn edit_subclass(
    hwnd: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
    id: usize,
    multiline: usize,
) -> LRESULT {
    match message {
        WM_IME_STARTCOMPOSITION => COMPOSING.with(|active| {
            active.borrow_mut().insert(hwnd as usize);
        }),
        WM_IME_ENDCOMPOSITION | WM_NCDESTROY => COMPOSING.with(|active| {
            active.borrow_mut().remove(&(hwnd as usize));
        }),
        _ => {}
    }
    // SAFETY: This is the installed same-thread subclass and arguments are unmodified.
    unsafe {
        if message == WM_NCDESTROY {
            RemoveWindowSubclass(hwnd, Some(edit_subclass), id);
        }
        let result = DefSubclassProc(hwnd, message, wparam, lparam);
        if multiline != 0 && matches!(message, WM_KILLFOCUS | WM_IME_ENDCOMPOSITION) {
            PostMessageW(GetParent(hwnd), APPLY_PENDING_EDIT, 0, hwnd as LPARAM);
        }
        result
    }
}

/// Record a control's `WM_CTLCOLOR*` colors and, when they change, switch
/// its native theme class and list colors to match.
fn apply_colors(
    view: &mut View,
    colors: (u32, u32, bool),
    brush: HBRUSH,
    chrome: HBRUSH,
    background: u32,
) {
    let (fill, text, dark) = colors;
    let field = view.kind.is_field();
    let chooser = view.civil_edit.as_ref().and_then(|editor| editor.chooser);
    view.chrome = (chrome, background);
    theme::set_colors(view.handle, brush, fill, text, dark, field);
    if let Some(chooser) = chooser {
        theme::set_colors(chooser, chrome, background, text, dark, false);
    }
    // The grid's status line answers WM_CTLCOLORSTATIC from the window
    // chrome. Restyle it here too: an appearance change may not arrange,
    // and the next sweep deletes the brush it held.
    if let Some(status) = view.grid.as_ref().and_then(|grid| grid.status())
        && !chrome.is_null()
    {
        theme::set_colors(status, chrome, background, text, dark, false);
    }
    let mut combo = COMBOBOXINFO {
        cbSize: std::mem::size_of::<COMBOBOXINFO>() as u32,
        ..COMBOBOXINFO::default()
    };
    // SAFETY: The combo box is live and the info struct is writable.
    let combo = (view.kind == Control::ComboBox
        && unsafe { GetComboBoxInfo(view.handle, &mut combo) } != 0)
        .then_some(combo);
    if let Some(combo) = &combo {
        for inner in [combo.hwndItem, combo.hwndList] {
            if !inner.is_null() {
                theme::set_colors(inner, brush, fill, text, dark, true);
            }
        }
    }
    if view.colors == Some(colors) {
        return;
    }
    let themed = view.colors.map(|(_, _, dark)| dark);
    view.colors = Some(colors);
    // Light is the native default, so a light first style changes no theme.
    if themed.unwrap_or(false) != dark {
        theme::control(view.handle, view.kind.theme(), dark);
        for &radio in view.choices.radios() {
            theme::control(radio, ControlTheme::Explorer, dark);
        }
        if let Some(chooser) = chooser {
            theme::control(chooser, ControlTheme::Explorer, dark);
        }
        if let Some(combo) = &combo {
            theme::control(combo.hwndList, ControlTheme::Explorer, dark);
        }
        if matches!(view.kind, Control::ListView | Control::DataGrid) {
            // SAFETY: The report view is live on this thread.
            theme::header(
                unsafe { SendMessageW(view.handle, LVM_GETHEADER, 0, 0) } as HWND,
                dark,
            );
        }
    }
    // SAFETY: The list or tree is live; colors are plain COLORREF values.
    unsafe {
        match view.kind {
            Control::ListView | Control::DataGrid => {
                native::send_repaint(view.handle, LVM_SETBKCOLOR, 0, fill as isize);
                native::send_repaint(view.handle, LVM_SETTEXTBKCOLOR, 0, fill as isize);
                native::send_repaint(view.handle, LVM_SETTEXTCOLOR, 0, text as isize);
            }
            Control::TreeView => {
                native::send_repaint(view.handle, TVM_SETBKCOLOR, 0, fill as isize);
                native::send_repaint(view.handle, TVM_SETTEXTCOLOR, 0, text as isize);
            }
            _ => {}
        }
        if view.kind == Control::Slider {
            // Trackbars keep the background brush they last asked for until
            // their enabled state is reapplied.
            native::send_repaint(
                view.handle,
                WM_ENABLE,
                usize::from(IsWindowEnabled(view.handle) != 0),
                0,
            );
        }
        native::invalidate(view.handle, true);
        for &radio in view.choices.radios() {
            native::invalidate(radio, true);
        }
    }
}

pub(crate) fn child(parent: HWND, font: HFONT, ex: u32, class: PCWSTR, style: u32) -> Result<HWND> {
    // SAFETY: The parent lives on our thread and the system class is an
    // internally selected, terminated string.
    unsafe {
        let hwnd = CreateWindowExW(
            ex,
            class,
            w!(""),
            WS_CHILD | WS_CLIPSIBLINGS | style,
            0,
            0,
            0,
            0,
            parent,
            null_mut(),
            GetModuleHandleW(null()),
            null(),
        );
        if hwnd.is_null() {
            return Err(format!(
                "cannot create Windows control: {}",
                std::io::Error::last_os_error()
            ));
        }
        native::set_font(hwnd, font, false);
        Ok(hwnd)
    }
}

pub(crate) fn position(hwnd: HWND, after: HWND, x: i32, y: i32, width: i32, height: i32) {
    position_visible(hwnd, after, x, y, width, height, true);
}

fn position_visible(
    hwnd: HWND,
    after: HWND,
    x: i32,
    y: i32,
    width: i32,
    height: i32,
    visible: bool,
) {
    let visibility = if visible {
        SWP_SHOWWINDOW
    } else {
        SWP_HIDEWINDOW
    };
    // SAFETY: The target and its preceding sibling, if any, are live HWNDs.
    unsafe {
        // A control that keeps its place, order and visibility is left
        // alone so nothing repaints. A far control is where its last move
        // left it while it still wants the same place.
        let bounds = client_rect_in_parent(hwnd);
        let top = match far(hwnd) {
            Some(far) if (far.x, far.y) == (x, y) => far.top,
            _ => y,
        };
        if ordered(hwnd, after)
            && (GetWindowLongPtrW(hwnd, GWL_STYLE) as u32 & WS_VISIBLE != 0) == visible
            && (
                bounds.left,
                bounds.top,
                bounds.right - bounds.left,
                bounds.bottom - bounds.top,
            ) == (x, top, width, height)
        {
            return;
        }
    }
    native::set_window_pos(
        hwnd,
        after,
        x,
        y,
        width,
        height,
        SWP_NOACTIVATE | visibility,
    );
    track_far(hwnd, x, y);
}

/// The tops `SetWindowPos` can give a child. It clamps any other top into
/// this range, so in content taller than about 32,000 pixels every control
/// beyond it would sit at the clamp, and the next scroll would carry them
/// all to the same wrong place. `ScrollWindowEx` moves children by any
/// amount, so a scrolled control can be beyond it.
const NATIVE_TOPS: std::ops::RangeInclusive<i32> = -32_768..=32_767;

/// How near the visible page a far control may drift, as scrolling carries
/// it, before it is parked again at the clamp.
const FAR_MARGIN: i32 = 16_384;

/// A child window whose layout wants a top outside `NATIVE_TOPS`.
#[derive(Clone, Copy, Debug)]
struct Far {
    parent: usize,
    /// Its wanted left and top, in the parent's client area.
    x: i32,
    y: i32,
    /// Where its top really is.
    top: i32,
}

thread_local! {
    /// Far windows, by handle. Every far window is off the page: a scroll
    /// that brings one's wanted top within reach moves it there.
    static FAR: RefCell<HashMap<usize, Far>> = RefCell::new(HashMap::new());
}

fn far(hwnd: HWND) -> Option<Far> {
    FAR.with(|far| far.borrow().get(&(hwnd as usize)).copied())
}

fn forget_far(hwnd: HWND) {
    FAR.with(|far| far.borrow_mut().remove(&(hwnd as usize)));
}

/// Where a far window's layout wants its left and top in its parent's
/// client area, which the window itself cannot report.
pub(crate) fn far_origin(hwnd: HWND) -> Option<(i32, i32)> {
    far(hwnd).map(|far| (far.x, far.y))
}

/// Record whether `hwnd`, just moved to `(x, y)`, is far.
fn track_far(hwnd: HWND, x: i32, y: i32) {
    if NATIVE_TOPS.contains(&y) {
        forget_far(hwnd);
        return;
    }
    // SAFETY: The window was just positioned and is live.
    let (parent, top) = unsafe { (GetParent(hwnd), client_rect_in_parent(hwnd).top) };
    FAR.with(|far| {
        far.borrow_mut().insert(
            hwnd as usize,
            Far {
                parent: parent as usize,
                x,
                y,
                top,
            },
        )
    });
}

/// A child window's rectangle in its parent's client area.
///
/// # Safety
/// `hwnd` must be a live window on this thread.
unsafe fn client_rect_in_parent(hwnd: HWND) -> RECT {
    let mut bounds = RECT::default();
    // SAFETY: The caller guarantees the window; a RECT is two POINTs.
    unsafe {
        GetWindowRect(hwnd, &mut bounds);
        MapWindowPoints(
            null_mut(),
            GetParent(hwnd),
            (&mut bounds as *mut RECT).cast(),
            2,
        );
    }
    bounds
}

/// Follow a scroll of `window`'s children by `delta`: every far child moved
/// with it. Move each one whose wanted top is now within reach there, and
/// park again each one the scroll carried near the page. Returns the
/// windows moved.
fn settle_far(window: HWND, delta: i32, page: i32) -> Vec<HWND> {
    let near = -FAR_MARGIN..=page.saturating_add(FAR_MARGIN);
    let due: Vec<(usize, Far)> = FAR.with(|far| {
        let mut far = far.borrow_mut();
        far.iter_mut()
            .filter(|(_, far)| far.parent == window as usize)
            .filter_map(|(&hwnd, far)| {
                far.y = far.y.saturating_add(delta);
                far.top = far.top.saturating_add(delta);
                (NATIVE_TOPS.contains(&far.y) || near.contains(&far.top)).then_some((hwnd, *far))
            })
            .collect()
    });
    let mut moved = Vec::with_capacity(due.len());
    for (hwnd, far) in due {
        let hwnd = hwnd as HWND;
        // SAFETY: Validate the handle before moving it; a destroyed window
        // fails both checks.
        let live = unsafe { IsWindow(hwnd) != 0 && GetParent(hwnd) == window };
        if !live {
            forget_far(hwnd);
            continue;
        }
        native::set_window_pos(
            hwnd,
            null_mut(),
            far.x,
            far.y,
            0,
            0,
            SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE,
        );
        track_far(hwnd, far.x, far.y);
        moved.push(hwnd);
    }
    moved
}

/// Whether `hwnd` sits directly below `after` among its siblings.
/// Arrange places each control below the one before it, so checking each
/// against its predecessor keeps the whole order equal to a fresh mount's.
fn ordered(hwnd: HWND, after: HWND) -> bool {
    // SAFETY: Both are live sibling HWNDs on this thread.
    let previous = unsafe { GetWindow(hwnd, GW_HWNDPREV) };
    if after == HWND_TOP {
        previous.is_null()
    } else {
        previous == after
    }
}

/// Put `hwnd` directly below `after` without moving or resizing it.
fn order_after(hwnd: HWND, after: HWND) {
    if !ordered(hwnd, after) {
        native::set_window_pos(
            hwnd,
            after,
            0,
            0,
            0,
            0,
            SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE,
        );
    }
}

pub(crate) fn wide(text: &str) -> Vec<u16> {
    text.encode_utf16()
        .map(|word| if word == 0 { 0xfffd } else { word })
        .chain([0])
        .collect()
}

pub(crate) fn set_text(hwnd: HWND, text: &str) {
    native::set_text(hwnd, &wide(text));
}

pub(crate) fn window_text(hwnd: HWND) -> String {
    // SAFETY: The child is on this thread. The count includes space for
    // Win32 to terminate the string.
    unsafe {
        let cap = GetWindowTextLengthW(hwnd) + 1;
        let mut buffer = vec![0_u16; cap as usize];
        let len = GetWindowTextW(hwnd, buffer.as_mut_ptr(), cap);
        String::from_utf16_lossy(&buffer[..len as usize])
    }
}

pub(crate) fn text_width(dc: HDC, text: &str) -> i32 {
    let text = wide(text);
    native::text_extent(dc, &text[..text.len() - 1]).cx
}

fn line_height(dc: HDC) -> i32 {
    work::count(Op::MeasureText);
    let mut metrics = TEXTMETRICW::default();
    // SAFETY: The DC contains the control font and metrics is writable.
    unsafe { GetTextMetricsW(dc, &mut metrics) };
    metrics.tmHeight.max(1)
}

fn wrap_height(dc: HDC, text: &str, width: i32) -> i32 {
    let text = wide(text);
    let mut rect = RECT {
        right: width,
        ..RECT::default()
    };
    // SAFETY: The text is terminated and the flags do not modify it.
    unsafe {
        native::draw_text(
            dc,
            text.as_ptr(),
            -1,
            &mut rect,
            DT_CALCRECT | DT_WORDBREAK | DT_NOPREFIX,
        )
    };
    rect.bottom
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn grid_feedback_height_accounts_for_the_painted_font_and_wrapping() {
        let fonts = Fonts::new(96, 2.0).unwrap();
        let text = "Row 3 · Counted: Enter a non-negative whole number";
        // SAFETY: This private DC uses the same font as a mounted grid.
        unsafe {
            let dc = CreateCompatibleDC(null_mut());
            assert!(!dc.is_null());
            let previous = SelectObject(dc, fonts.get(FontRole::Body));
            let mut metrics = TEXTMETRICW::default();
            assert_ne!(GetTextMetricsW(dc, &mut metrics), 0);
            let font = fonts.get(FontRole::Body);
            let mut measure = Hdc {
                dc,
                selected: font,
                views: &BTreeMap::new(),
            };
            let id = TextId::new(0, crate::layout::Slot::Status);
            let mut status = |width| {
                crate::layout::grid_status_height(
                    &mut measure,
                    id,
                    Font(font as usize),
                    text,
                    width,
                    96,
                )
            };
            let single = status(1500);
            let wrapped = status(160);
            SelectObject(dc, previous);
            DeleteDC(dc);
            assert!(single >= metrics.tmHeight);
            assert!(wrapped >= single + metrics.tmHeight);
        }
    }

    #[test]
    fn multiline_values_preserve_spacing_and_empty_lines() {
        let draft = "first\n  second\n\n";
        assert_eq!(native_lines(draft), "first\r\n  second\r\n\r\n");
        assert_eq!(canonical_lines(&native_lines(draft)), draft);
        assert_eq!(
            canonical_lines("first\rsecond\r\nthird"),
            "first\nsecond\nthird"
        );
    }
}
