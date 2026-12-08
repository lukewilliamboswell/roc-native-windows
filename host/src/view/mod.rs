mod backdrops;
mod focus;
mod layout_bridge;
mod spec;
mod sync;

pub(crate) use focus::composing;
use focus::{canonical_lines, edit_is_active, edit_subclass, native_lines, sort_by_preorder};
#[cfg(test)]
use layout_bridge::Hdc;
use layout_bridge::tab_panel;
pub(crate) use layout_bridge::{far_origin, forget_far, position};

use crate::Result;
use crate::accessibility::{ElementProvider, NativeName, Role, Semantics};
use crate::backdrop::{Backdrop, Material};
use crate::civil::calendar::native::Origin as CalendarOrigin;
use crate::civil::edit::{CivilEdit, Commit as CivilCommit};
use crate::civil::{Kind as CivilKind, Value as CivilValue};
use crate::controls::choice::Choices;
use crate::controls::collection::Delta;
use crate::controls::command_icon::{ButtonIcon, parse_glyph_hex};
use crate::controls::expander::ExpanderView;
use crate::controls::grid::{self, MountedGrid};
use crate::controls::info_bar::InfoBarView;
use crate::controls::list_view::{CellTone, ListView};
use crate::controls::menu;
use crate::controls::picture::{Picture, Resize};
use crate::controls::progress::{Progress, native::ProgressBar};
use crate::controls::range_slider::native::RangeSlider;
use crate::controls::scroll_view::{self, ScrollView};
use crate::controls::search_box::SearchBoxView;
use crate::controls::slider::native::Slider;
use crate::controls::split_pane::SplitPane;
use crate::controls::toolbar::Toolbar;
use crate::controls::tooltip::TooltipHost;
use crate::controls::tree_view::{TreeIntent, TreeProjection};
use crate::display_preferences::DisplayPreferences;
#[cfg(test)]
use crate::layout::Placement;
use crate::layout::{
    Align, Cached, Change, Civil, Detail, Edges, Font, GridColumns, HeightSpec, Item, Justify,
    Layout, Leaf, Measure, Memo, Natural, ScrollAxis, SizeSpec, Source, TextCache, TextId, scale,
};
use crate::native;
use crate::raster::Pixels;
use crate::shader::{self, BackdropBake, Inputs as ShaderInputs, ShaderView};
use crate::style::{
    Appearance, AppearanceFont, ButtonEmphasis, InfoBarSeverity,
    native::{FontRole, Fonts, Paint, Palette, PanelBorder, PanelSurface, StyledWindow},
};
use crate::surface_input::native as surface_input;
use crate::theme::{self, Brushes, ControlTheme};
use crate::typeface::{FontRegistry, PackagedFont, Typeface};
use crate::win32::{
    APPLY_PENDING_EDIT, child, escape_mnemonic, set_text, text_width, wide, window_text,
};
use crate::window_chrome::{WindowDeclaration, native::StatusBar};
use crate::wire::{Changes, Key, Kind, Node, ROOT, Tree, enabled_flag};
use crate::work::{self, Op};
use std::borrow::Cow;
use std::cell::RefCell;
use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::ptr::null_mut;
use std::sync::Arc;
use windows_sys::Win32::Foundation::{HWND, LPARAM, LRESULT, POINT, RECT, WPARAM};
use windows_sys::Win32::Graphics::Gdi::*;
use windows_sys::Win32::System::SystemServices::{SS_ENDELLIPSIS, SS_LEFT, SS_NOPREFIX};
use windows_sys::Win32::UI::Controls::{
    BST_CHECKED, BST_INDETERMINATE, BST_UNCHECKED, CCM_SETUNICODEFORMAT, CCS_NODIVIDER,
    CCS_NOPARENTALIGN, CCS_NORESIZE, COMBOBOXINFO, EM_SETCUEBANNER, EM_SETPASSWORDCHAR,
    EM_SETREADONLY, EM_SETSEL, GetComboBoxInfo, LVM_GETHEADER, LVM_SETBKCOLOR, LVM_SETTEXTBKCOLOR,
    LVM_SETTEXTCOLOR, LVS_REPORT, LVS_SHAREIMAGELISTS, LVS_SHOWSELALWAYS, LVS_SINGLESEL,
    TB_AUTOSIZE, TB_GETTOOLTIPS, TBSTYLE_FLAT, TBSTYLE_LIST, TBSTYLE_TOOLTIPS, TBSTYLE_WRAPABLE,
    TCM_ADJUSTRECT, TOOLBARCLASSNAMEW, TVM_GETITEMHEIGHT, TVM_SETBKCOLOR, TVM_SETITEMHEIGHT,
    TVM_SETTEXTCOLOR, TVS_DISABLEDRAGDROP, TVS_FULLROWSELECT, TVS_HASBUTTONS, TVS_HASLINES,
    TVS_LINESATROOT, TVS_SHOWSELALWAYS, WC_TABCONTROLW, WC_TREEVIEWW,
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
    Icon,
    Panel,
    Divider,
    ScrollView,
    SplitPane,
    Button,
    MenuButton,
    FileButton,
    FileDropTarget,
    FolderButton,
    Badge,
    InfoBar,
    Link,
    Expander,
    SearchBox,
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
    RangeSlider,
    Toolbar,
    TreeView,
    /// Embedded `prim-*` composable UI scene subtree (`SceneHost` on a child HWND).
    Scene,
}

impl Control {
    fn from_tag(tag: &str) -> Result<Option<Self>> {
        let control = match tag {
            "" | "ui-vstack" | "ui-hstack" | "ui-spacer" | "ui-flex" | "ui-wrap" | "ui-grid"
            | "ui-window-content" | "ui-dialog-content" | "ui-tab-panel" | "ui-image-raster"
            | "ui-context-menu" | "ui-menu-item" | "ui-menu-separator" => {
                return Ok(None);
            }
            "ui-window" => return Err("Ui.window must be the single outermost element".into()),
            "ui-text" | "ui-status-text" => Self::Text,
            "ui-icon" => Self::Icon,
            "ui-panel" => Self::Panel,
            "ui-divider" => Self::Divider,
            "ui-scroll-view" => Self::ScrollView,
            "ui-split-pane" => Self::SplitPane,
            "ui-button" => Self::Button,
            "ui-menu-button" => Self::MenuButton,
            "ui-file-button" => Self::FileButton,
            "ui-file-drop-target" => Self::FileDropTarget,
            "ui-folder-button" => Self::FolderButton,
            "ui-badge" => Self::Badge,
            "ui-info-bar" => Self::InfoBar,
            "ui-link" => Self::Link,
            "ui-expander" => Self::Expander,
            "ui-search-box" => Self::SearchBox,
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
            "ui-range-slider" => Self::RangeSlider,
            "ui-toolbar" => Self::Toolbar,
            "ui-tree-view" => Self::TreeView,
            "prim-box" | "prim-text" | "prim-shape" | "prim-scroll" | "prim-text-edit" => {
                Self::Scene
            }
            _ => return Err(format!("unsupported native control {tag}")),
        };
        Ok(Some(control))
    }

    pub(crate) fn is_push_button(self) -> bool {
        matches!(
            self,
            Self::Button | Self::MenuButton | Self::FileButton | Self::FolderButton
        )
    }

    pub(crate) fn is_button_class(self) -> bool {
        matches!(
            self,
            Self::Button
                | Self::MenuButton
                | Self::FileButton
                | Self::FolderButton
                | Self::Link
                | Self::Expander
                | Self::Checkbox
                | Self::ToggleSwitch
                | Self::AggregateCheckbox
                | Self::FileDropTarget
                | Self::RadioGroup
        )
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

    /// Whether this control projects rows, options, items, or commands from its subtree.
    pub(super) fn is_collection(self) -> bool {
        self.is_choice()
            || matches!(
                self,
                Self::TreeView | Self::Toolbar | Self::DataGrid | Self::ListView
            )
    }

    /// Whether changes inside this control's subtree are reconciled by the control itself
    /// rather than mounted as independent child views.
    pub(super) fn owns_subtree(self) -> bool {
        self.is_collection() || matches!(self, Self::ShaderView | Self::MenuButton | Self::Scene)
    }

    /// Whether incremental sync routes subtree `Delta`s to this control.
    pub(super) fn accepts_delta(self) -> bool {
        self.is_collection() && self != Self::Toolbar
    }

    fn theme(self) -> ControlTheme {
        match self {
            Self::Edit | Self::SearchBox | Self::DatePicker | Self::TimePicker | Self::ComboBox => {
                ControlTheme::Field
            }
            // The explorer class also darkens the text area's and scroll view's scrollbar.
            Self::TextArea
            | Self::ScrollView
            | Self::ListBox
            | Self::Button
            | Self::MenuButton
            | Self::FileButton
            | Self::FolderButton
            | Self::Link
            | Self::Expander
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
            Self::Edit | Self::SearchBox | Self::TextArea | Self::DatePicker | Self::TimePicker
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
                | Self::SearchBox
                | Self::TextArea
                | Self::ListView
                | Self::DataGrid
                | Self::Tabs
                | Self::TreeView
                | Self::ProgressBar
                | Self::Slider
                | Self::RangeSlider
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
                    | (TBSTYLE_FLAT | TBSTYLE_LIST | TBSTYLE_WRAPABLE | TBSTYLE_TOOLTIPS),
            ),
            Self::Text | Self::Icon | Self::Badge => (0, w!("STATIC"), SS_LEFT | SS_NOPREFIX),
            Self::Panel | Self::Divider | Self::ScrollView | Self::SplitPane | Self::InfoBar => {
                (0, w!("STATIC"), 0)
            }
            Self::Button
            | Self::MenuButton
            | Self::FileButton
            | Self::FolderButton
            | Self::Link
            | Self::Expander => (0, w!("BUTTON"), WS_TABSTOP | BS_PUSHBUTTON as u32),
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
            Self::SearchBox => (0, w!("EDIT"), WS_TABSTOP | ES_AUTOHSCROLL as u32),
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
                    | (CBS_DROPDOWNLIST
                        | CBS_NOINTEGRALHEIGHT
                        | CBS_OWNERDRAWFIXED
                        | CBS_HASSTRINGS) as u32,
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
            Self::RangeSlider => (0, w!("STATIC"), WS_TABSTOP),
            Self::ProgressBar => (0, w!("msctls_progress32"), 0),
            Self::ListView | Self::DataGrid => (
                WS_EX_CLIENTEDGE,
                w!("SysListView32"),
                WS_TABSTOP | LVS_REPORT | LVS_SINGLESEL | LVS_SHOWSELALWAYS | LVS_SHAREIMAGELISTS,
            ),
            Self::Tabs => (0, WC_TABCONTROLW, WS_TABSTOP | WS_CLIPSIBLINGS),
            Self::TreeView => (
                WS_EX_CLIENTEDGE,
                WC_TREEVIEWW,
                WS_TABSTOP
                    | TVS_HASBUTTONS
                    | TVS_FULLROWSELECT
                    | TVS_SHOWSELALWAYS
                    | TVS_DISABLEDRAGDROP,
            ),
            Self::Scene => (0, w!("STATIC"), WS_TABSTOP),
        }
    }
}

struct View {
    handle: HWND,
    parent: HWND,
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
    scene: Option<crate::scene::SceneHandle>,
    scroll_view: Option<ScrollView>,
    split_pane: Option<SplitPane>,
    choices: Choices,
    tree: TreeProjection,
    tab_owner: Option<Key>,
    combo_position: Option<(HWND, i32, i32, i32, i32)>,
    list_view: Option<ListView>,
    grid: Option<Box<dyn MountedGrid>>,
    progress: ProgressBar,
    slider: Slider,
    range_slider: Option<RangeSlider>,
    input_attached: bool,
    toolbar: Option<Toolbar>,
    info_bar: Option<InfoBarView>,
    expander: Option<ExpanderView>,
    search_box: Option<SearchBoxView>,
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
    hide_label: bool,
    placeholder: String,
    enabled: bool,
    check_state: u32,
    window_default: bool,
    emphasis: ButtonEmphasis,
    command_icon: String,
    editable: bool,
    password: bool,
    feedback: String,
    ellipsize: bool,
    tabular: bool,
    icon_size: u16,
    civil: Option<CivilValue>,
}

/// App-wide packaged font handles resolved for the seven UI text roles.
/// `FontRole::Monospace` intentionally stays Consolas.
pub(super) struct AppFonts {
    body: PackagedFont,
    body_strong: PackagedFont,
    caption: PackagedFont,
    heading: PackagedFont,
    subtitle: PackagedFont,
    title: PackagedFont,
    display: PackagedFont,
}

impl AppFonts {
    pub(super) fn resolve(
        window: HWND,
        assets: &Path,
        fonts: &Fonts,
        registry: &FontRegistry,
        requested: &AppearanceFont,
    ) -> Option<Self> {
        let typeface = Typeface::new(
            requested.asset.clone(),
            requested.family.clone(),
            requested.face.clone(),
        );
        let mut reg = registry.borrow_mut();
        let body = reg.font(
            window,
            assets,
            &typeface,
            fonts.packaged_metrics(FontRole::Body),
        )?;
        let body_strong = reg.font(
            window,
            assets,
            &typeface,
            fonts.packaged_metrics(FontRole::BodyStrong),
        )?;
        let caption = reg.font(
            window,
            assets,
            &typeface,
            fonts.packaged_metrics(FontRole::Caption),
        )?;
        let heading = reg.font(
            window,
            assets,
            &typeface,
            fonts.packaged_metrics(FontRole::Heading),
        )?;
        let subtitle = reg.font(
            window,
            assets,
            &typeface,
            fonts.packaged_metrics(FontRole::Subtitle),
        )?;
        let title = reg.font(
            window,
            assets,
            &typeface,
            fonts.packaged_metrics(FontRole::Title),
        )?;
        let display = reg.font(
            window,
            assets,
            &typeface,
            fonts.packaged_metrics(FontRole::Display),
        )?;
        Some(Self {
            body,
            body_strong,
            caption,
            heading,
            subtitle,
            title,
            display,
        })
    }

    pub(super) fn body(&self) -> HFONT {
        self.body.handle()
    }

    pub(super) fn get(&self, role: FontRole) -> Option<&PackagedFont> {
        match role {
            FontRole::Body => Some(&self.body),
            FontRole::BodyStrong => Some(&self.body_strong),
            FontRole::Caption => Some(&self.caption),
            FontRole::Heading => Some(&self.heading),
            FontRole::Subtitle => Some(&self.subtitle),
            FontRole::Title => Some(&self.title),
            FontRole::Display => Some(&self.display),
            FontRole::Monospace => None,
        }
    }
}

impl View {
    /// Whether the view reads its rows from its subtree and can sync only
    /// the rows a batch changed.
    fn is_collection(&self) -> bool {
        self.kind.accepts_delta()
    }

    fn new(
        window: HWND,
        font: HFONT,
        strong_font: HFONT,
        caption_font: HFONT,
        kind: Control,
        initial_text_font: Option<HFONT>,
    ) -> Result<Self> {
        let initial_font = if let Some(override_font) = initial_text_font {
            override_font
        } else if kind == Control::Badge {
            caption_font
        } else if matches!(
            kind,
            Control::Panel
                | Control::Divider
                | Control::Image
                | Control::ShaderView
                | Control::ProgressBar
                | Control::Slider
                | Control::RangeSlider
                | Control::Scene
        ) {
            // None of these custom-painted or non-text controls read WM_GETFONT.
            null_mut()
        } else {
            font
        };
        let (handle, scroll_view, split_pane, range_slider, scene) = match kind {
            Control::ScrollView => {
                let (hwnd, sv) = ScrollView::create(window)?;
                (hwnd, Some(sv), None, None, None)
            }
            Control::SplitPane => {
                let (hwnd, sp) = SplitPane::create(window)?;
                (hwnd, None, Some(sp), None, None)
            }
            Control::RangeSlider => {
                let (hwnd, rs) = RangeSlider::create(window)?;
                (hwnd, None, None, Some(rs), None)
            }
            Control::Scene => {
                let hwnd = crate::scene::create_child_scene_hwnd(window)?;
                let host = crate::scene::SceneHandle::new(hwnd, false, "");
                (hwnd, None, None, None, Some(host))
            }
            _ => {
                let (ex, class, style) = kind.class();
                (
                    child(window, initial_font, ex, class, style)?,
                    None,
                    None,
                    None,
                    None,
                )
            }
        };
        if matches!(kind, Control::ListBox | Control::ComboBox) {
            theme::owner_draw_heights(handle, font, kind == Control::ComboBox);
        }
        if kind == Control::TreeView {
            // SAFETY: Configure wide notifications before inserting any items.
            unsafe { SendMessageW(handle, CCM_SETUNICODEFORMAT, 1, 0) };
            set_tree_row_height(handle, font);
        }
        if kind.is_edit() {
            // SAFETY: The new HWND belongs to this thread, with a static callback.
            if unsafe {
                SetWindowSubclass(
                    handle,
                    Some(edit_subclass),
                    1,
                    usize::from(!matches!(kind, Control::Edit | Control::SearchBox)),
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
        if kind == Control::Badge {
            theme::attach_badge(handle);
        }
        if kind == Control::Link {
            theme::attach_link(handle);
        }
        if kind == Control::MenuButton {
            theme::set_menu_chevron(handle, true);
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
        let mount_parts = || -> Result<_> {
            let picture = (kind == Control::Image)
                .then(|| Picture::new(handle))
                .transpose()?;
            let shader = (kind == Control::ShaderView)
                .then(|| shader::attach(handle))
                .transpose()?;
            let grid = (kind == Control::DataGrid).then(grid::mount).transpose()?;
            let info_bar = (kind == Control::InfoBar)
                .then(|| InfoBarView::new(handle, font, strong_font))
                .transpose()?;
            let expander = (kind == Control::Expander)
                .then(|| ExpanderView::new(window, font))
                .transpose()?;
            let search_box = (kind == Control::SearchBox)
                .then(|| SearchBoxView::new(window, handle, font))
                .transpose()?;
            Ok((picture, shader, grid, info_bar, expander, search_box))
        };
        let (picture, shader, grid, info_bar, expander, search_box) =
            mount_parts().inspect_err(|_| {
                // SAFETY: The failed control mount belongs to this thread.
                unsafe { DestroyWindow(handle) };
            })?;
        let mut view = Self {
            handle,
            parent: window,
            label: null_mut(),
            native_name: None,
            semantics: None,
            civil_edit: None,
            kind,
            styled: None,
            label_style: None,
            font_role: if kind == Control::Badge {
                FontRole::Caption
            } else {
                FontRole::Body
            },
            typeface: None,
            packaged_font: None,
            label_font: initial_font,
            props: Props {
                enabled: true,
                ..Props::default()
            },
            force_pending: false,
            picture,
            shader,
            scene,
            scroll_view,
            split_pane,
            choices: Choices::default(),
            tree: TreeProjection::default(),
            tab_owner: None,
            combo_position: None,
            list_view,
            progress: ProgressBar::default(),
            slider: Slider::default(),
            range_slider,
            input_attached: false,
            grid,
            toolbar,
            info_bar,
            expander,
            search_box,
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
        if (kind.is_field() && kind != Control::SearchBox)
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

    fn reparent(&mut self, parent: HWND) {
        if self.parent == parent {
            return;
        }
        // SAFETY: Both `self.handle` and `parent` are live HWNDs on this UI thread.
        unsafe {
            SetParent(self.handle, parent);
            theme::ground::reparented(self.handle, parent);
            if !self.label.is_null() {
                SetParent(self.label, parent);
                theme::ground::reparented(self.label, parent);
            }
            if let Some(editor) = &self.civil_edit {
                if let Some(chooser) = editor.chooser {
                    SetParent(chooser, parent);
                    theme::ground::reparented(chooser, parent);
                }
                if !editor.note.is_null() {
                    SetParent(editor.note, parent);
                    theme::ground::reparented(editor.note, parent);
                }
            }
        }
        self.parent = parent;
        self.combo_position = None;
    }

    /// Hide the control and the windows that go with it: collect the
    /// control's own windows for one `native::hide`, which erases nothing
    /// inside the sync. An info bar, expander or search box hides its own
    /// extra windows.
    fn hidden_parts(&self, hidden: &mut Vec<HWND>) {
        if let Some(bar) = &self.info_bar {
            bar.hidden_parts(hidden);
        }
        if let Some(expander) = &self.expander {
            expander.hidden_parts(hidden);
        }
        if let Some(search) = &self.search_box {
            search.hidden_parts(hidden);
        }
        let civil = self.civil_edit.as_ref();
        hidden.extend(
            [
                self.handle,
                self.label,
                self.grid
                    .as_ref()
                    .and_then(|grid| grid.status())
                    .unwrap_or(null_mut()),
                civil
                    .and_then(|editor| editor.chooser)
                    .unwrap_or(null_mut()),
                civil.map_or(null_mut(), |editor| editor.note),
            ]
            .into_iter()
            .filter(|hwnd| !hwnd.is_null()),
        );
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
        if let Some(search) = &self.search_box {
            search.set_font(font);
        }
        native::set_font(self.handle, font, false);
        if self.kind == Control::Toolbar {
            // SAFETY: The toolbar HWND is live on this thread.
            unsafe { SendMessageW(self.handle, TB_AUTOSIZE, 0, 0) };
        }
        if matches!(self.kind, Control::ListBox | Control::ComboBox) {
            theme::owner_draw_heights(self.handle, font, self.kind == Control::ComboBox);
        }
        if self.kind == Control::TreeView {
            set_tree_row_height(self.handle, font);
        }
        if !self.label.is_null() {
            native::set_font(self.label, font, false);
        }
    }

    fn rebuild_text_font(
        &mut self,
        fonts: &Fonts,
        app_fonts: Option<&AppFonts>,
        registrations: &FontRegistry,
        assets: &Path,
        caption: &str,
    ) {
        let packaged = match &self.typeface {
            Some(requested) => registrations.borrow_mut().font(
                self.handle,
                assets,
                requested,
                fonts.packaged_metrics(self.font_role),
            ),
            None => app_fonts.and_then(|app| app.get(self.font_role)).cloned(),
        };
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

    fn update(
        &mut self,
        window: HWND,
        font: HFONT,
        desired: Props,
        native_dirty: bool,
    ) -> Result<()> {
        // Compare the controlled edit value with what's on screen before
        // writing. Writing the same string can reset the selection and IME.
        if self.civil_edit.is_none()
            && !matches!(self.kind, Control::ListBox | Control::ComboBox)
            && self.props.caption != desired.caption
        {
            if self.kind == Control::TextArea {
                if native_dirty || composing(self.handle) {
                    if !desired.editable || native_dirty {
                        self.force_pending = true;
                    }
                } else if !desired.editable || !edit_is_active(self.handle) {
                    self.force_pending = false;
                    self.write_edit(&desired.caption);
                }
            } else if self.kind.is_button_class() {
                set_text(self.handle, &escape_mnemonic(&desired.caption));
            } else if matches!(self.kind, Control::Edit | Control::SearchBox) {
                if native_dirty || composing(self.handle) {
                    self.force_pending = true;
                } else {
                    self.force_pending = false;
                    if window_text(self.handle) != desired.caption {
                        set_text(self.handle, &desired.caption);
                    }
                }
            } else if self.kind != Control::InfoBar {
                set_text(self.handle, &desired.caption);
            }
        }
        if self.kind.separate_label() {
            if desired.hide_label && !self.label.is_null() {
                // Drop the visible label HWND while keeping the accessible name
                // annotated directly on the control.
                self.label_style = None;
                self.label_text.clear();
                let label = std::mem::replace(&mut self.label, null_mut());
                // SAFETY: `label` belongs to this view on this UI thread.
                unsafe {
                    theme::clear_props(label);
                    DestroyWindow(label);
                    native::forget(label);
                    forget_far(label);
                }
                self.native_name = None;
                NativeName::annotate(self.handle, &desired.label, &mut self.native_name);
            } else if self.props.label != desired.label {
                NativeName::annotate(self.handle, &desired.label, &mut self.native_name);
            }
            if !desired.hide_label
                && self.label.is_null()
                && (!desired.label.is_empty() || self.kind == Control::ProgressBar)
            {
                self.label = child(window, font, 0, w!("STATIC"), SS_LEFT | SS_NOPREFIX)?;
            }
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
                if let Some(search) = &mut self.search_box {
                    search.set_enabled(desired.enabled);
                }
            }
            if !native_dirty
                && self.kind.is_checkbox()
                && self.props.check_state != desired.check_state
            {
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
            if matches!(self.kind, Control::Edit | Control::SearchBox)
                && self.props.placeholder != desired.placeholder
            {
                let placeholder = wide(&desired.placeholder);
                SendMessageW(
                    self.handle,
                    EM_SETCUEBANNER,
                    0,
                    placeholder.as_ptr() as isize,
                );
            }
            if self.kind == Control::Edit && self.props.password != desired.password {
                let style = GetWindowLongPtrW(self.handle, GWL_STYLE) as u32;
                let next_style = if desired.password {
                    style | ES_PASSWORD as u32
                } else {
                    style & !(ES_PASSWORD as u32)
                };
                if next_style != style {
                    SetWindowLongPtrW(self.handle, GWL_STYLE, next_style as isize);
                }
                let mask: usize = if desired.password { 0x25CF } else { 0 };
                SendMessageW(self.handle, EM_SETPASSWORDCHAR, mask, 0);
                native::invalidate(self.handle, true);
            }
        }
        if let Some(search) = &mut self.search_box {
            search.set_enabled(desired.enabled);
            search.set_has_text(!window_text(self.handle).is_empty());
        }
        if !native_dirty && let (Some(editor), Some(value)) = (&mut self.civil_edit, desired.civil)
        {
            editor.set_value(self.handle, value);
            theme::set_field_invalid(self.handle, editor.invalid());
        }
        if let Some(annotation) = &mut self.native_name {
            annotation.relate(
                self.label,
                self.civil_edit.as_ref().map(|editor| editor.note),
            );
            if matches!(self.kind, Control::Edit | Control::TextArea)
                && self.props.feedback != desired.feedback
            {
                annotation.help(&desired.feedback);
            }
        }
        if matches!(self.kind, Control::Edit | Control::TextArea)
            && self.props.feedback != desired.feedback
        {
            theme::set_field_invalid(self.handle, !desired.feedback.is_empty());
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
        for &radio in self.choices.radios() {
            theme::clear_props(radio);
        }
        if let Some(chooser) = self.civil_edit.as_ref().and_then(|editor| editor.chooser) {
            theme::clear_props(chooser);
        }
        drop(self.semantics.take());
        drop(self.native_name.take());
        drop(self.civil_edit.take());
        drop(self.picture.take());
        drop(self.shader.take());
        drop(self.scene.take());
        drop(self.grid.take());
        drop(self.scroll_view.take());
        drop(self.split_pane.take());
        drop(self.info_bar.take());
        drop(self.expander.take());
        drop(self.search_box.take());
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

fn set_tree_row_height(hwnd: HWND, font: HFONT) {
    // SAFETY: `hwnd` is a live TreeView on this thread; DC and font are restored.
    unsafe {
        let dc = GetDC(hwnd);
        if dc.is_null() {
            return;
        }
        let previous = if font.is_null() {
            null_mut()
        } else {
            SelectObject(dc, font)
        };
        let mut metrics = TEXTMETRICW::default();
        GetTextMetricsW(dc, &mut metrics);
        if !font.is_null() {
            SelectObject(dc, previous);
        }
        ReleaseDC(hwnd, dc);
        let dpi = GetDpiForWindow(hwnd).max(96);
        let height = (metrics.tmHeight.max(1) + scale(dpi, 8)).max(scale(dpi, 28));
        SendMessageW(hwnd, TVM_SETITEMHEIGHT, height as usize, 0);
    }
}

pub(crate) struct Surface {
    window: HWND,
    content: Key,
    status: Option<StatusBar>,
    taskbar_progress: Progress,
    font: HFONT,
    fonts: Fonts,
    ui_fonts: Option<AppFonts>,
    font_registry: FontRegistry,
    appearance: Appearance,
    palette: Palette,
    /// The window's declared backdrop; the palette decides whether it shows.
    backdrop: Backdrop,
    /// The shader backdrop's bakes while one shows.
    bake: Option<Box<dyn BackdropBake>>,
    /// Cards with their own shader backdrop.
    cards: backdrops::CardBackdrops,
    brushes: Brushes,
    /// The dark state last applied to the window frame.
    framed: Option<bool>,
    /// Whether the controls are keyed over a backdrop.
    ground_layered: bool,
    repaint: bool,
    dpi: u32,
    preferences: DisplayPreferences,
    assets: PathBuf,
    views: BTreeMap<Key, View>,
    raster_inputs: BTreeMap<Key, Arc<Pixels>>,
    handles: BTreeMap<usize, Key>,
    /// Radio-button child HWNDs indexed to their owning radio-group `Key` for O(1) lookup.
    radio_handles: HashMap<usize, Key>,
    /// Views that need periodic polling (semantics, civil editors, or shader views).
    poll_views: BTreeSet<Key>,
    /// Mounted data-grid views, for O(G) automation/scroll/keyboard dispatch.
    grid_views: BTreeSet<Key>,
    /// Mounted combo-box views, for O(C) scroll tracking.
    combo_views: BTreeSet<Key>,
    /// Mounted buttons marked `window-default`, for O(1) lookup and uniqueness checks.
    default_buttons: BTreeSet<Key>,
    /// Mounted expanders, for z-ordering their lower body card backdrop cleanly.
    expander_views: BTreeSet<Key>,
    /// Lightweight per-window native tooltip host.
    tooltips: TooltipHost,
    /// Active OLE `IDropTarget` registration for live drag-over highlights.
    ole_drop: Option<crate::drop_target::RegisteredDropTarget>,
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
    /// Full-window composable primitive `SceneHost` when `content` is a `prim-*` root.
    scene_host: Option<crate::scene::SceneHandle>,
    /// Deferred AccessKit UIA events queued during `sync` to be raised outside `APP` borrows.
    pending_a11y: Vec<accesskit_windows::QueuedEvents>,
    /// The placements of the last arrange, for the differential tests.
    #[cfg(test)]
    placements: Vec<Placement>,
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
        let palette = Palette::new(&appearance, window);
        let tooltips = TooltipHost::new(window, palette.dark(), dpi);
        Ok(Self {
            window,
            content: ROOT,
            status: None,
            taskbar_progress: Progress::Idle,
            font: fonts.get(FontRole::Body),
            fonts,
            ui_fonts: None,
            font_registry,
            palette,
            appearance,
            backdrop: Backdrop::default(),
            bake: None,
            cards: backdrops::CardBackdrops::default(),
            brushes: Brushes::default(),
            framed: None,
            ground_layered: false,
            repaint: false,
            dpi,
            preferences,
            assets,
            views: BTreeMap::new(),
            raster_inputs: BTreeMap::new(),
            handles: BTreeMap::new(),
            radio_handles: HashMap::new(),
            poll_views: BTreeSet::new(),
            grid_views: BTreeSet::new(),
            combo_views: BTreeSet::new(),
            default_buttons: BTreeSet::new(),
            expander_views: BTreeSet::new(),
            tooltips,
            ole_drop: None,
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
            scene_host: None,
            pending_a11y: Vec::new(),
            #[cfg(test)]
            placements: Vec::new(),
        })
    }

    pub(crate) fn title(&self, title: &str) {
        set_text(self.window, title);
        if let Some(host) = &self.scene_host
            && let Ok(mut host) = host.inner().try_borrow_mut()
        {
            host.set_title(title);
        }
    }

    pub(crate) fn has_scene_host(&self) -> bool {
        self.scene_host.is_some()
    }

    pub(crate) fn take_pending_a11y(&mut self) -> Vec<accesskit_windows::QueuedEvents> {
        std::mem::take(&mut self.pending_a11y)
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
        let addr = handle as usize;
        self.handles
            .get(&addr)
            .copied()
            .or_else(|| self.radio_handles.get(&addr).copied())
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

    pub(crate) fn register_file_drop(&mut self, root_listener: bool) {
        let accepted = root_listener
            || self
                .views
                .values()
                .any(|view| view.kind == Control::FileDropTarget);
        if accepted {
            if self.ole_drop.is_none()
                && let Ok(registered) =
                    crate::drop_target::RegisteredDropTarget::register(self.window)
            {
                self.ole_drop = Some(registered);
            }
        } else {
            self.ole_drop = None;
        }
        // Keep WM_DROPFILES enabled only as a fallback when OLE RegisterDragDrop
        // is unavailable (e.g., if OLE was not initialized on this thread).
        let fallback_accept = accepted && self.ole_drop.is_none();
        // SAFETY: This is the live app window on the UI thread.
        unsafe {
            let style = GetWindowLongPtrW(self.window, GWL_EXSTYLE);
            if ((style & WS_EX_ACCEPTFILES as isize) != 0) != fallback_accept {
                crate::effects::accept_drops(self.window, fallback_accept);
            }
        }
    }

    pub(crate) fn is_split_bar(&self, handle: HWND) -> bool {
        self.key(handle)
            .and_then(|key| self.views.get(&key))
            .is_some_and(|view| view.kind == Control::SplitPane)
    }

    pub(crate) fn split_pane_changed(&mut self, tree: &Tree, bar: HWND) -> Result<()> {
        let Some(key) = self.key(bar) else {
            return Ok(());
        };
        self.prints.remove(&key);
        self.relayout_node(tree, key)?;
        // The relayout's moves leave erasing and painting to WM_PAINT,
        // which Windows makes only once the queue is empty. A captured drag
        // keeps mouse input queued, so the old bar and the panes' uncovered
        // strips stayed on screen until the pointer paused. A split change
        // is one user step, never part of a sync, so finish its frame now:
        // erase and paint only what the moves left pending.
        native::paint_pending(self.window);
        Ok(())
    }

    /// Route a mouse wheel event at screen coordinates `point` to the innermost
    /// scrollable `Ui.scroll_view` under the cursor, if any consumes it.
    pub(crate) fn wheel_at(&self, point: POINT, vertical: bool, delta: i16) -> bool {
        // SAFETY: WindowFromPoint and GetParent inspect live HWNDs on this thread.
        unsafe {
            let mut hwnd = WindowFromPoint(point);
            while !hwnd.is_null() && hwnd != self.window {
                if scroll_view::is_scroll_view(hwnd) && scroll_view::wheel(hwnd, vertical, delta) {
                    return true;
                }
                hwnd = GetParent(hwnd);
            }
        }
        false
    }

    pub(crate) fn drop_target(&self, tree: &Tree, mut point: POINT) -> Option<Key> {
        // SAFETY: The point is in the root coordinate system. Walk down through
        // nested scroll view containers until reaching the leaf child HWND.
        let mut container = self.window;
        let hwnd = loop {
            let hit = unsafe { ChildWindowFromPointEx(container, point, CWP_SKIPINVISIBLE) };
            if hit.is_null() || hit == container {
                return None;
            }
            if scroll_view::is_scroll_view(hit) {
                unsafe {
                    MapWindowPoints(container, hit, (&mut point as *mut POINT).cast(), 1);
                }
                container = hit;
                continue;
            }
            break hit;
        };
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

    pub(crate) fn toolbar(&self, handle: HWND) -> Option<&Toolbar> {
        let key = self.key(handle)?;
        self.views.get(&key)?.toolbar.as_ref()
    }

    pub(crate) fn toolbar_command(&self, node: Key) -> Option<(HWND, u16)> {
        self.views
            .values()
            .find_map(|view| Some((view.handle, view.toolbar.as_ref()?.id(node)?)))
    }

    pub(crate) fn toolbar_tooltip(&self, command_id: u16) -> Option<&str> {
        self.views
            .values()
            .find_map(|view| view.toolbar.as_ref()?.tooltip(command_id))
    }

    pub(crate) fn info_bar_button(&self, key: Key, hwnd: HWND) -> Option<&'static str> {
        let bar = self.views.get(&key)?.info_bar.as_ref()?;
        if bar.is_action(hwnd) {
            Some("click")
        } else if bar.is_dismiss(hwnd) {
            Some("dismiss")
        } else {
            None
        }
    }

    pub(crate) fn is_search_clear(&self, key: Key, hwnd: HWND) -> bool {
        self.views
            .get(&key)
            .and_then(|view| view.search_box.as_ref())
            .is_some_and(|search| search.clear == hwnd)
    }

    pub(crate) fn search_box_sync_ui(&mut self, key: Key) {
        if let Some(view) = self.views.get_mut(&key)
            && let Some(search) = &mut view.search_box
        {
            search.set_has_text(!window_text(view.handle).is_empty());
            search.invalidate_frame();
        }
    }

    pub(crate) fn search_box_clear(&mut self, key: Key) -> bool {
        let Some(view) = self.views.get_mut(&key) else {
            return false;
        };
        if view.kind != Control::SearchBox || !view.props.enabled {
            return false;
        }
        if window_text(view.handle).is_empty() {
            return false;
        }
        set_text(view.handle, "");
        if let Some(search) = &mut view.search_box {
            search.set_has_text(false);
            search.invalidate_frame();
        }
        // SAFETY: `view.handle` is a live edit control on this thread.
        unsafe {
            SetFocus(view.handle);
        }
        true
    }

    pub(crate) fn expander_expanded(&self, key: Key) -> Option<bool> {
        self.views
            .get(&key)?
            .expander
            .as_ref()
            .map(|expander| expander.expanded)
    }

    /// Compute the screen anchor directly beneath a `Ui.menu_button` and whether
    /// the popup should right-align (RTL).
    pub(crate) fn menu_button_anchor(&self, key: Key) -> Option<(POINT, bool)> {
        let view = self.views.get(&key)?;
        if view.kind != Control::MenuButton || !view.props.enabled {
            return None;
        }
        let mut rect = RECT::default();
        // SAFETY: `view.handle` is live on this thread.
        unsafe {
            if GetWindowRect(view.handle, &mut rect) == 0 {
                return None;
            }
        }
        let rtl = self.palette.rtl();
        let x = if rtl { rect.right } else { rect.left };
        Some((POINT { x, y: rect.bottom }, rtl))
    }

    /// Resolve a `"ui-context-menu"` ancestor and screen anchor point for a
    /// `WM_CONTEXTMENU` notification (mouse right-click or Shift+F10 keyboard).
    pub(crate) fn context_menu_target(
        &self,
        tree: &Tree,
        target_hwnd: HWND,
        screen_pt: POINT,
    ) -> Option<(Key, POINT, bool)> {
        let keyboard = screen_pt.x == -1 && screen_pt.y == -1;
        let start_key = if keyboard {
            // SAFETY: Reading this thread's focused window.
            let focus = unsafe { GetFocus() };
            self.focus_key(focus).or_else(|| self.key(target_hwnd))
        } else {
            let mut client_pt = screen_pt;
            // SAFETY: Converting screen coordinates to client coordinates of our window.
            unsafe { ScreenToClient(self.window, &mut client_pt) };
            let from_hwnd = (target_hwnd != self.window)
                .then(|| self.focus_key(target_hwnd))
                .flatten();
            from_hwnd.or_else(|| self.hit_view_at(tree, screen_pt))
        }?;
        let menu_key = menu::find_context_menu(tree, start_key)?;
        let anchor = if keyboard {
            let mut rect = RECT::default();
            let focus_hwnd = self
                .views
                .get(&start_key)
                .map(|v| v.handle)
                .unwrap_or(self.window);
            // SAFETY: `focus_hwnd` is live on this thread.
            unsafe { GetWindowRect(focus_hwnd, &mut rect) };
            POINT {
                x: if self.palette.rtl() {
                    rect.right
                } else {
                    rect.left
                },
                y: rect.bottom,
            }
        } else {
            screen_pt
        };
        Some((menu_key, anchor, self.palette.rtl()))
    }

    /// Find the deepest visible view whose screen rectangle contains `screen_pt`,
    /// including `HTTRANSPARENT` panels and banners.
    fn hit_view_at(&self, tree: &Tree, screen_pt: POINT) -> Option<Key> {
        let mut best: Option<(usize, Key)> = None;
        for (&key, view) in &self.views {
            // SAFETY: Querying visibility and bounds of a live child HWND.
            let contains = unsafe {
                if GetWindowLongPtrW(view.handle, GWL_STYLE) as u32 & WS_VISIBLE == 0 {
                    false
                } else {
                    let mut rect = RECT::default();
                    GetWindowRect(view.handle, &mut rect) != 0 && PtInRect(&rect, screen_pt) != 0
                }
            };
            if contains {
                let mut depth = 0usize;
                let mut at = key;
                while let Some(parent) = tree.parent(at) {
                    depth += 1;
                    at = parent;
                }
                if best.is_none_or(|(best_depth, _)| depth >= best_depth) {
                    best = Some((depth, key));
                }
            }
        }
        best.map(|(_, key)| key)
    }

    #[cfg(test)]
    pub(crate) fn tooltips(&self) -> &TooltipHost {
        &self.tooltips
    }

    #[cfg(test)]
    pub(crate) fn info_bar_handles(&self, key: Key) -> Option<(Option<HWND>, Option<HWND>)> {
        let bar = self.views.get(&key)?.info_bar.as_ref()?;
        Some((bar.action, bar.dismiss))
    }

    #[cfg(test)]
    pub(crate) fn expander_body_handle(&self, key: Key) -> Option<HWND> {
        Some(self.views.get(&key)?.expander.as_ref()?.body_bg)
    }

    #[cfg(test)]
    pub(crate) fn search_box_handles(&self, key: Key) -> Option<(HWND, HWND)> {
        let search = self.views.get(&key)?.search_box.as_ref()?;
        Some((search.frame, search.clear))
    }

    /// Apply the window ground and layer newly created controls while they are
    /// still hidden (before `place` shows them). Setting `WS_EX_LAYERED` and
    /// `SetLayeredWindowAttributes` on hidden `(0, 0)` HWNDs avoids synchronous
    /// DWM conversion stalls (~1 ms per visible child) and prevents visible
    /// controls such as `ComboBox` from painting synchronously inside
    /// `SetLayeredWindowAttributes`.
    pub(super) fn prepare_ground(&mut self, may_have_new_hwnds: bool) {
        let ground = self.palette.ground();
        let ground_changed = theme::ground::apply(self.window, ground);
        let layered = ground.is_some() || !self.cards.is_empty();
        if (layered || self.ground_layered)
            && (may_have_new_hwnds || ground_changed || layered != self.ground_layered)
        {
            theme::ground::layer_children(self.window, ground);
            self.ground_layered = layered;
        }
    }

    /// Finish ground synchronization after `place` has arranged card sizes:
    /// drive the window shader backdrop bake, sync shader cards, and refresh
    /// card-keyed layering only when shader cards are present or just cleared.
    pub(super) fn sync_ground(&mut self) -> Result<()> {
        let ground = self.palette.ground();
        let ground_changed = theme::ground::apply(self.window, ground);
        if ground.is_some_and(|(material, _)| material == Material::Shader) {
            if self.bake.is_none() {
                self.bake = Some(shader::backdrop()?);
            }
            self.feed_bake();
        } else if self.bake.take().is_some() {
            theme::ground::set_image(self.window, None);
        }
        let had_cards = !self.cards.is_empty();
        let views = &self.views;
        self.cards.sync(
            |key| views.contains_key(&key),
            &self.assets,
            self.palette.dark(),
            self.dpi,
        )?;
        let has_cards = !self.cards.is_empty();
        let layered = ground.is_some() || has_cards;
        if (layered || self.ground_layered)
            && (had_cards || has_cards || ground_changed || layered != self.ground_layered)
        {
            theme::ground::layer_children(self.window, ground);
            self.ground_layered = layered;
        }
        Ok(())
    }

    /// Give the shader backdrop its current inputs and the client size; it
    /// bakes again only when they changed.
    fn feed_bake(&mut self) {
        let Some(bake) = &mut self.bake else {
            return;
        };
        bake.set_inputs(ShaderInputs::backdrop(
            &self.assets,
            &self.backdrop.shader,
            &self.backdrop.parameters,
            self.palette.dark(),
            self.dpi as f32 / 96.0,
        ));
        let mut client = RECT::default();
        // SAFETY: The window is live on this thread.
        unsafe { GetClientRect(self.window, &mut client) };
        bake.set_size(client.right, client.bottom);
    }

    pub(crate) fn poll_shaders(&mut self) {
        if let Some(bake) = &mut self.bake
            && let Some(baked) = bake.poll()
        {
            theme::ground::set_image(self.window, baked.as_deref());
        }
        self.cards.poll();
        if self.poll_views.is_empty() {
            return;
        }
        let window = self.window;
        for &key in &self.poll_views {
            if let Some(view) = self.views.get_mut(&key) {
                if let Some(semantics) = &mut view.semantics {
                    semantics.announce();
                }
                if let Some(editor) = &mut view.civil_edit {
                    editor.announce_help();
                }
                if let Some(shader) = &mut view.shader {
                    shader.poll(window);
                }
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

    pub(crate) fn range_slider_change(&self, key: Key) -> Option<(i32, i32)> {
        let view = self
            .views
            .get(&key)
            .filter(|view| view.kind == Control::RangeSlider)?;
        view.range_slider.as_ref()?.change()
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
        for &key in &self.grid_views {
            if let Some(view) = self.views.get(&key)
                && let Some(grid) = &view.grid
            {
                grid.refresh_automation_interaction(view.handle);
            }
        }
    }

    pub(crate) fn automation_actions(
        &mut self,
    ) -> impl Iterator<Item = (Key, crate::accessibility::grid::Action)> + '_ {
        let mut actions = Vec::new();
        for &key in &self.grid_views {
            if let Some(view) = self.views.get_mut(&key) {
                let hwnd = view.handle;
                if let Some(grid) = &mut view.grid {
                    grid.refresh_automation_interaction(hwnd);
                    actions.extend(
                        grid.take_automation()
                            .into_iter()
                            .map(|action| (key, action)),
                    );
                }
            }
        }
        actions.into_iter()
    }

    pub(crate) fn grid_coordinates(&self) -> (HWND, HFONT) {
        (self.window, self.font)
    }

    pub(crate) fn grid_key(&self, hwnd: HWND) -> Option<Key> {
        if self.grid_views.is_empty() {
            return None;
        }
        self.key(hwnd)
            .filter(|key| self.grid_views.contains(key))
            .or_else(|| {
                self.grid_views.iter().copied().find(|key| {
                    self.views
                        .get(key)
                        .and_then(|view| view.grid.as_ref())
                        .is_some_and(|grid| grid.editing(hwnd))
                })
            })
    }

    pub(crate) fn restore_tree_value(&self, key: Key, branch: Option<&str>) -> Result<()> {
        if let Some(view) = self.views.get(&key)
            && view.kind == Control::TreeView
        {
            view.tree.restore_branch(view.handle, branch)?;
        }
        Ok(())
    }

    pub(crate) fn restore_controlled_value(&mut self, key: Key) -> Result<()> {
        let Some(view) = self.views.get_mut(&key) else {
            return Ok(());
        };
        match view.kind {
            Control::Edit | Control::SearchBox => {
                if composing(view.handle) {
                    view.force_pending = true;
                } else {
                    view.force_pending = false;
                    view.write_edit(&view.props.caption);
                    if let Some(search) = &mut view.search_box {
                        search.set_has_text(!window_text(view.handle).is_empty());
                    }
                }
            }
            Control::TextArea if !edit_is_active(view.handle) => {
                view.force_pending = false;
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
            Control::RangeSlider => {
                if let Some(rs) = &view.range_slider {
                    rs.restore();
                }
            }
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
        theme::set_field_invalid(handle, editor.invalid());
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
            .is_some_and(|editor| {
                let cancelled = editor.cancel(handle);
                theme::set_field_invalid(handle, editor.invalid());
                cancelled
            });
        if cancelled {
            self.prints.remove(&key);
        }
        cancelled
    }

    #[cfg(test)]
    pub(crate) fn reference(&mut self, tree: &Tree, op: u8, key: Key) -> Result<()> {
        self.reference_guarded(tree, op, key, false, false)
    }

    pub(crate) fn reference_guarded(
        &mut self,
        tree: &Tree,
        op: u8,
        key: Key,
        focus_changed: bool,
        native_dirty: bool,
    ) -> Result<()> {
        let active = self.active();
        let Some(view) = self.views.get_mut(&key) else {
            return Ok(());
        };
        let handle = view.handle;
        let is_edit = view.kind.is_edit();
        match op {
            1 | 3 | 5 if active && !focus_changed => {
                if let Some(target) = self
                    .tab_order()
                    .into_iter()
                    .find(|&item| item == handle || self.focus_key(item) == Some(key))
                {
                    // SAFETY: The target has a live Tab stop on this active surface.
                    unsafe {
                        SetFocus(target);
                        if op == 3 && is_edit && !native_dirty {
                            SendMessageW(target, EM_SETSEL, 0, -1);
                        }
                    }
                    self.reveal_focus(tree, true)?;
                }
            }
            2 if active && !focus_changed => {
                // SAFETY: The parent is on the current UI thread.
                unsafe { SetFocus(self.window) };
            }
            4 if is_edit && !native_dirty => {
                if let Some(editor) = &mut view.civil_edit {
                    editor.apply_value(handle);
                } else {
                    view.force_pending = composing(handle);
                    if !view.force_pending {
                        view.write_edit(&view.props.caption);
                    }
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
        let ui_fonts = self.appearance.font.as_ref().and_then(|requested| {
            AppFonts::resolve(
                self.window,
                &self.assets,
                &fonts,
                &self.font_registry,
                requested,
            )
        });
        let font = ui_fonts
            .as_ref()
            .map_or_else(|| fonts.get(FontRole::Body), AppFonts::body);
        let icon_16 = fonts.icon(16);
        let strong_font = fonts.body_strong();
        let caption_font = ui_fonts
            .as_ref()
            .and_then(|app| app.get(FontRole::Caption))
            .map_or_else(|| fonts.get(FontRole::Caption), PackagedFont::handle);
        for (&key, view) in &mut self.views {
            if view.kind == Control::Text {
                let caption = view.props.caption.clone();
                view.rebuild_text_font(
                    &fonts,
                    ui_fonts.as_ref(),
                    &self.font_registry,
                    &self.assets,
                    &caption,
                );
            } else if view.kind == Control::Icon {
                let icon_font = fonts.icon(view.props.icon_size).unwrap_or(null_mut());
                view.set_text_font(icon_font);
            } else if view.kind == Control::Badge {
                view.set_text_font(caption_font);
            } else {
                view.font(font);
            }
            if let Some(bar) = &mut view.info_bar {
                bar.set_fonts(font, strong_font);
            }
            if let Some(grid) = &view.grid {
                grid.font(font);
            }
            if let Some(toolbar) = &mut view.toolbar {
                toolbar.sync(view.handle, tree, key, &self.assets, dpi, icon_16)?;
            }
            if view.kind.is_push_button() {
                view.button_icon.sync(
                    view.handle,
                    &self.assets,
                    &view.props.command_icon,
                    dpi,
                    icon_16,
                );
            }
            if view.kind == Control::Tabs {
                view.choices
                    .sync_tab_metrics(view.handle, &self.assets, dpi, icon_16);
            }
            if view.kind == Control::TreeView {
                view.tree.refresh_icons(
                    view.handle,
                    crate::controls::tree_view::IconContext {
                        assets: &self.assets,
                        dpi,
                        icon_font: icon_16,
                    },
                );
            }
        }
        if let Some(status) = &self.status {
            status.font(font);
        }
        self.font = font;
        self.fonts = fonts;
        self.ui_fonts = ui_fonts;
        self.tooltips.set_theme(self.palette.dark(), dpi);
        for view in self.views.values_mut() {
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
        if let Some(host) = &self.scene_host
            && let Ok(mut host) = host.inner().try_borrow_mut()
        {
            host.set_dpi(self.dpi);
            host.set_backdrop_colorref(self.palette.background());
            let _ = host.present();
            if let Some(events) = host.sync_a11y() {
                self.pending_a11y.push(events);
            }
        }
        for view in self.views.values() {
            if let Some(scene) = &view.scene
                && let Ok(mut host) = scene.inner().try_borrow_mut()
            {
                host.set_dpi(self.dpi);
                let _ = host.present();
            }
        }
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
        self.sync_ground()?;
        self.dpi_changed(tree)
    }

    pub(crate) fn appearance(&self) -> &Appearance {
        &self.appearance
    }

    #[cfg(test)]
    pub(crate) fn set_assets(&mut self, assets: PathBuf) {
        self.assets = assets;
    }

    pub(crate) fn clear_children(&mut self) {
        self.cards = backdrops::CardBackdrops::default();
        self.ole_drop = None;
        self.tooltips.clear();
        self.views.clear();
        self.handles.clear();
        self.radio_handles.clear();
        self.poll_views.clear();
        self.grid_views.clear();
        self.combo_views.clear();
        self.default_buttons.clear();
        self.expander_views.clear();
        self.status = None;
    }
}

impl Drop for Surface {
    fn drop(&mut self) {
        self.clear_children();
        self.bake = None;
        theme::ground::forget(self.window);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn grid_feedback_height_accounts_for_the_painted_font_and_wrapping() {
        let fonts = Fonts::new(96, 2.0).unwrap();
        let text = "Row 3 Â· Counted: Enter a non-negative whole number";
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
