//! Core value types, wire enums, events, and damage tracking for `host-scene`.

use kurbo::{Affine, Rect};
use peniko::Color;

/// Stable node identifier within a `Scene`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct NodeId(pub u64);

impl NodeId {
    /// Returns the raw numeric identifier.
    #[must_use]
    pub const fn raw(self) -> u64 {
        self.0
    }
}

/// Minimal Parley brush wrapping `peniko::Color`.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct ColorBrush(pub Color);

impl Default for ColorBrush {
    fn default() -> Self {
        Self(Color::from_rgba8(255, 255, 255, 255))
    }
}

/// Composable UI primitive element kinds matching `platform/Primitive.roc`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum NodeKind {
    /// `prim-box`
    Box,
    /// `prim-text`
    Text,
    /// `prim-shape`
    Shape,
    /// `prim-scroll`
    Scroll,
    /// `prim-text-edit`
    TextEdit,
    /// `prim-canvas`: a world coordinate space drawn by its layers.
    Canvas,
    /// `prim-layer`: columnar marks inside a `prim-canvas`.
    Layer,
    /// `prim-image`: retained premultiplied RGBA8 bitmap.
    Image,
}

impl NodeKind {
    /// Parse a wire element tag name into a `NodeKind`.
    #[must_use]
    pub fn from_tag(tag: &str) -> Option<Self> {
        match tag {
            "prim-box" => Some(Self::Box),
            "prim-text" => Some(Self::Text),
            "prim-shape" => Some(Self::Shape),
            "prim-scroll" => Some(Self::Scroll),
            "prim-text-edit" => Some(Self::TextEdit),
            "prim-canvas" => Some(Self::Canvas),
            "prim-layer" => Some(Self::Layer),
            "prim-image" => Some(Self::Image),
            _ => None,
        }
    }

    /// Return the wire element tag name.
    #[must_use]
    pub const fn as_tag(self) -> &'static str {
        match self {
            Self::Box => "prim-box",
            Self::Text => "prim-text",
            Self::Shape => "prim-shape",
            Self::Scroll => "prim-scroll",
            Self::TextEdit => "prim-text-edit",
            Self::Canvas => "prim-canvas",
            Self::Layer => "prim-layer",
            Self::Image => "prim-image",
        }
    }
}

/// Mouse/pointer button identifier.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum PointerButton {
    #[default]
    None,
    Primary,
    Secondary,
    Middle,
}

/// Device that produced a pointer event.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum PointerKind {
    #[default]
    Mouse,
    Pen,
    Touch,
}

impl PointerKind {
    /// Wire word (`mouse`, `pen`, `touch`).
    #[must_use]
    pub const fn word(self) -> &'static str {
        match self {
            Self::Mouse => "mouse",
            Self::Pen => "pen",
            Self::Touch => "touch",
        }
    }
}

/// What happened to a canvas mark.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum MarkEventKind {
    Enter,
    Leave,
    Press,
    Click,
    Context,
    Focus,
}

impl MarkEventKind {
    /// Wire event name (`mark-enter`, ...).
    #[must_use]
    pub const fn event_name(self) -> &'static str {
        match self {
            Self::Enter => "mark-enter",
            Self::Leave => "mark-leave",
            Self::Press => "mark-press",
            Self::Click => "mark-click",
            Self::Context => "mark-context",
            Self::Focus => "mark-focus",
        }
    }
}

/// Keyboard modifier state.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub struct Modifiers {
    pub shift: bool,
    pub ctrl: bool,
    pub alt: bool,
    pub meta: bool,
}

/// Logical key codes handled by `Scene`.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub enum Key {
    Tab,
    Enter,
    Escape,
    Space,
    Backspace,
    Delete,
    ArrowLeft,
    ArrowRight,
    ArrowUp,
    ArrowDown,
    Home,
    End,
    PageUp,
    PageDown,
    Character(String),
    Named(String),
}

/// Cursor icon hint (`cursor` wire attr).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum CursorKind {
    #[default]
    Default,
    Pointer,
    Text,
    EwResize,
    NsResize,
}

/// Pointer capture policy (`capture-pointer` wire attr).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum CapturePolicy {
    #[default]
    None,
    OnPress,
}

/// Wheel routing policy (`wheel-policy` wire attr).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum WheelPolicy {
    #[default]
    Default,
    /// When the focused node (or a descendant) is hit by the pointer, capture
    /// wheel input as `SceneEvent::Wheel` instead of scrolling ancestor scroll
    /// containers.
    CaptureWhenFocused,
}

/// Layout container direction (`layout-dir` wire attr).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum LayoutDir {
    Row,
    #[default]
    Column,
    Stack,
}

/// Sticky positioning edges within the nearest enclosing `prim-scroll` (`layout-sticky`).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub struct StickyEdges {
    pub top: bool,
    pub bottom: bool,
    pub left: bool,
    pub right: bool,
}

impl StickyEdges {
    /// Returns `true` if at least one sticky edge is enabled.
    #[must_use]
    pub const fn is_sticky(self) -> bool {
        self.top || self.bottom || self.left || self.right
    }

    /// Stacking tier for paint order (`0 -> 1 -> 2 -> 3`) and reverse hit-test
    /// order (`3 -> 2 -> 1 -> 0`).
    #[must_use]
    pub const fn paint_rank(self) -> u8 {
        let v = self.top || self.bottom;
        let h = self.left || self.right;
        match (v, h) {
            (false, false) => 0, // normal flow
            (false, true) => 1,  // pinned column cell (left/right)
            (true, false) => 2,  // pinned header/footer row (top/bottom)
            (true, true) => 3,   // pinned corner cell (top-left/top-right/bottom-left/bottom-right)
        }
    }
}

/// Visual policy for built-in Fluent 2 scrollbars on `prim-scroll` (`scrollbar-mode`).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum ScrollbarMode {
    #[default]
    Overlay,
    Gutter,
    Hidden,
}

/// Vertical alignment when jumping to a row index via `scroll_to_index`.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum ScrollAlign {
    #[default]
    Nearest,
    Start,
    Center,
    End,
}

/// Motion policy for programmatic scroll commands.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum ScrollBehavior {
    #[default]
    Instant,
    Smooth,
}

/// Movement constraint for the floating drag ghost (`drag-axis`).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum DragAxis {
    #[default]
    Both,
    Horizontal,
    Vertical,
}

/// Visual representation drawn by `host-scene` while dragging (`drag-ghost`).
#[derive(Clone, Debug, Default, PartialEq, Eq, Hash)]
pub enum DragGhost {
    #[default]
    Clone,
    Pill(String),
    None,
}

/// Discrete drop slot relative to the hovered `drop-zone`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum DropPlacement {
    Before,
    After,
    Inside,
}

impl DropPlacement {
    /// Wire word (`before` | `after` | `inside`).
    #[must_use]
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Before => "before",
            Self::After => "after",
            Self::Inside => "inside",
        }
    }
}

/// Allowed drop placements on a `drop-zone` (`drop-modes`).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct DropModes {
    pub before: bool,
    pub after: bool,
    pub inside: bool,
}

impl Default for DropModes {
    fn default() -> Self {
        Self {
            before: true,
            after: true,
            inside: false,
        }
    }
}

impl DropModes {
    /// True if no drop placement mode is enabled.
    #[must_use]
    pub const fn is_empty(self) -> bool {
        !self.before && !self.after && !self.inside
    }

    /// Resolve a normalized pointer position `t` in `[0.0, 1.0]` along the drop axis
    /// into a discrete `DropPlacement`.
    #[must_use]
    pub fn resolve(self, t: f64) -> Option<DropPlacement> {
        let t = t.clamp(0.0, 1.0);
        match (self.before, self.after, self.inside) {
            (true, true, true) => {
                if t < 0.25 {
                    Some(DropPlacement::Before)
                } else if t <= 0.75 {
                    Some(DropPlacement::Inside)
                } else {
                    Some(DropPlacement::After)
                }
            }
            (true, true, false) => {
                if t < 0.5 {
                    Some(DropPlacement::Before)
                } else {
                    Some(DropPlacement::After)
                }
            }
            (true, false, true) => {
                if t < 0.35 {
                    Some(DropPlacement::Before)
                } else {
                    Some(DropPlacement::Inside)
                }
            }
            (false, true, true) => {
                if t <= 0.65 {
                    Some(DropPlacement::Inside)
                } else {
                    Some(DropPlacement::After)
                }
            }
            (true, false, false) => Some(DropPlacement::Before),
            (false, true, false) => Some(DropPlacement::After),
            (false, false, true) => Some(DropPlacement::Inside),
            (false, false, false) => None,
        }
    }
}

/// Axis used to split a `drop-zone` into `Before` / `Inside` / `After` (`drop-axis`).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum DropAxis {
    #[default]
    Auto,
    Horizontal,
    Vertical,
}

/// Host-supplied theme chrome colors for built-in scrollbars, sticky edge shadows,
/// and drag-and-drop indicators/ghosts (updated in 0 Roc turns on theme change).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct SceneChromeColors {
    pub scroll_thumb: Color,
    pub scroll_thumb_hover: Color,
    pub scroll_thumb_pressed: Color,
    pub scroll_track: Color,
    pub sticky_shadow: Color,
    /// When true (High Contrast), draw a crisp 1 DIP solid hairline instead of a soft gradient.
    pub sticky_hairline: bool,
    pub dnd_indicator: Color,
    pub dnd_target_fill: Color,
    pub dnd_ghost_border: Color,
    pub dnd_ghost_bg: Color,
    pub dnd_ghost_text: Color,
}

impl SceneChromeColors {
    /// Construct a `peniko::Color` from straight-alpha RGBA8 bytes (convenience
    /// helper for hosts without a direct `peniko` dependency).
    #[must_use]
    pub const fn rgba8(r: u8, g: u8, b: u8, a: u8) -> Color {
        Color::from_rgba8(r, g, b, a)
    }
}

impl Default for SceneChromeColors {
    fn default() -> Self {
        Self {
            scroll_thumb: Color::from_rgba8(0x00, 0x00, 0x00, 0x72),
            scroll_thumb_hover: Color::from_rgba8(0x00, 0x00, 0x00, 0x99),
            scroll_thumb_pressed: Color::from_rgba8(0x00, 0x00, 0x00, 0xBD),
            scroll_track: Color::from_rgba8(0x00, 0x00, 0x00, 0x0A),
            sticky_shadow: Color::from_rgba8(0x00, 0x00, 0x00, 0x18),
            sticky_hairline: false,
            dnd_indicator: Color::from_rgba8(0x00, 0x5F, 0xB8, 0xFF),
            dnd_target_fill: Color::from_rgba8(0x00, 0x5F, 0xB8, 0x1A),
            dnd_ghost_border: Color::from_rgba8(0x00, 0x00, 0x00, 0x24),
            dnd_ghost_bg: Color::from_rgba8(0xF9, 0xF9, 0xF9, 0xF0),
            dnd_ghost_text: Color::from_rgba8(0x00, 0x00, 0x00, 0xE4),
        }
    }
}

/// Horizontal alignment for `prim-text` (`text-align` wire attr).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum TextAlign {
    #[default]
    Start,
    Center,
    End,
}

/// Wrapping mode for `prim-text` (`text-wrap` wire attr).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum TextWrap {
    #[default]
    Wrap,
    Nowrap,
    Ellipsis,
}

/// Vector shape mode for `prim-shape` (`shape-kind` wire attr).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum ShapeKind {
    #[default]
    Path,
    Bars,
    Circle,
}

/// Stroke corner join (`stroke-join`).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum StrokeJoin {
    Miter,
    #[default]
    Round,
    Bevel,
}

/// Stroke end cap (`stroke-cap`).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum StrokeCap {
    Butt,
    #[default]
    Round,
    Square,
}

/// Fill rule for paths (`fill-rule`), shared by painting and picking.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum FillRule {
    #[default]
    NonZero,
    EvenOdd,
}

/// Whether stroke width follows the node's transforms (`world`) or stays a
/// constant DIP width on screen (`screen`) (`stroke-scaling`).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum StrokeScaling {
    #[default]
    World,
    Screen,
}

/// Pointer hit policy (`pick`, SVG `pointer-events` semantics).
///
/// `Auto` hits the painted geometry of `prim-shape` paths and the layout box
/// of everything else. `None` makes the node itself transparent to the
/// pointer while its children still receive hits.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum PickMode {
    #[default]
    Auto,
    None,
    Fill,
    Stroke,
    Bounds,
    VisiblePainted,
}

/// One normalized bar entry parsed from `shape-bars` (`x,y,w,h,r,#RRGGBBAA`).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct ShapeBar {
    pub x: f32,
    pub y: f32,
    pub w: f32,
    pub h: f32,
    pub r: f32,
    pub color: Color,
}

/// Scroll axis constraint (`scroll-axis` wire attr).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum ScrollAxis {
    #[default]
    Y,
    X,
    Both,
}

/// Bitmap scaling mode for `prim-image` (`image-fit` wire attr).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum ImageFit {
    #[default]
    Contain,
    Cover,
    Fill,
}

/// Input masking mode for `prim-text-edit` (`input-mode` wire attr).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum InputMode {
    #[default]
    Plain,
    Password,
}

/// Decomposed 2D node transform (`transform` wire attr): translate, rotate
/// and scale about an origin given as fractions of the node's layout box.
///
/// Applied after layout (Taffy never sees it), like CSS `transform`.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Transform2D {
    pub tx: f32,
    pub ty: f32,
    pub rotate_rad: f32,
    pub sx: f32,
    pub sy: f32,
    pub origin_x_frac: f32,
    pub origin_y_frac: f32,
}

impl Default for Transform2D {
    fn default() -> Self {
        Self::IDENTITY
    }
}

impl Transform2D {
    /// The identity transform with a centred origin.
    pub const IDENTITY: Self = Self {
        tx: 0.0,
        ty: 0.0,
        rotate_rad: 0.0,
        sx: 1.0,
        sy: 1.0,
        origin_x_frac: 0.5,
        origin_y_frac: 0.5,
    };

    /// True when the transform moves no point (the origin is irrelevant).
    #[must_use]
    pub fn is_identity(&self) -> bool {
        self.tx == 0.0
            && self.ty == 0.0
            && self.rotate_rad == 0.0
            && self.sx == 1.0
            && self.sy == 1.0
    }

    /// The affine mapping of this transform for a node laid out at `rect`:
    /// `T(origin) * T(tx, ty) * R(rotate) * S(sx, sy) * T(-origin)`.
    #[must_use]
    pub fn to_affine(&self, rect: Rect) -> Affine {
        if self.is_identity() {
            return Affine::IDENTITY;
        }
        let ox = rect.x0 + rect.width() * f64::from(self.origin_x_frac);
        let oy = rect.y0 + rect.height() * f64::from(self.origin_y_frac);
        Affine::translate((ox, oy))
            * Affine::translate((f64::from(self.tx), f64::from(self.ty)))
            * Affine::rotate(f64::from(self.rotate_rad))
            * Affine::scale_non_uniform(f64::from(self.sx), f64::from(self.sy))
            * Affine::translate((-ox, -oy))
    }

    /// Interpolate each decomposed component linearly (the origin snaps to
    /// `other`).
    #[must_use]
    pub fn lerp(self, other: Self, t: f32) -> Self {
        let mix = |a: f32, b: f32| a + (b - a) * t;
        Self {
            tx: mix(self.tx, other.tx),
            ty: mix(self.ty, other.ty),
            rotate_rad: mix(self.rotate_rad, other.rotate_rad),
            sx: mix(self.sx, other.sx),
            sy: mix(self.sy, other.sy),
            origin_x_frac: other.origin_x_frac,
            origin_y_frac: other.origin_y_frac,
        }
    }
}

/// Four-sided edge widths in DIPs (`top, right, bottom, left`).
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct EdgeWidths {
    pub top: f32,
    pub right: f32,
    pub bottom: f32,
    pub left: f32,
}

impl EdgeWidths {
    /// Uniform edge widths on all four sides.
    #[must_use]
    pub const fn uniform(v: f32) -> Self {
        Self {
            top: v,
            right: v,
            bottom: v,
            left: v,
        }
    }

    /// True when all four sides are zero.
    #[must_use]
    pub fn is_zero(self) -> bool {
        self.top == 0.0 && self.right == 0.0 && self.bottom == 0.0 && self.left == 0.0
    }

    /// Maximum edge width across all four sides.
    #[must_use]
    pub fn max_side(self) -> f32 {
        self.top.max(self.right).max(self.bottom).max(self.left)
    }

    /// Linearly interpolate between two `EdgeWidths`.
    #[must_use]
    pub fn lerp(self, other: Self, t: f32) -> Self {
        Self {
            top: self.top + (other.top - self.top) * t,
            right: self.right + (other.right - self.right) * t,
            bottom: self.bottom + (other.bottom - self.bottom) * t,
            left: self.left + (other.left - self.left) * t,
        }
    }
}

/// Vertical edge of the border box an absolute elevation-border band is
/// measured from.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum ElevationAnchor {
    Top,
    Bottom,
}

/// How elevation-border stop positions map onto the border box.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum ElevationMapping {
    /// Stop positions are DIPs measured from the `anchor` edge, so the band is
    /// the same size on every control (WinUI `MappingMode=Absolute`).
    Absolute(ElevationAnchor),
    /// Stop positions are fractions of the border-box height from the top
    /// (WinUI `MappingMode=RelativeToBoundingBox`).
    Relative,
}

/// One elevation-border gradient stop: `position` is DIPs (absolute mapping)
/// or a `0.0..=1.0` fraction (relative mapping).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct ElevationStop {
    pub position: f32,
    pub color: Color,
}

/// Fluent 2 control elevation border (`paint-elevation-border` wire attr): a
/// vertical linear gradient painted over the node's border stroke instead of
/// the solid `border-color`.
///
/// The gradient pads: the first colour holds before the first stop and the
/// last colour after the last stop; equal positions make a hard edge.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct ElevationBorder {
    pub mapping: ElevationMapping,
    /// Two stops in ascending `position` order.
    pub stops: [ElevationStop; 2],
}

/// One drop-shadow layer (`paint-shadow` wire attr), painted behind the
/// node's border box.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct ShadowLayer {
    pub offset_x: f32,
    pub offset_y: f32,
    /// Figma blur radius in DIPs (`2 * sigma` of the Gaussian).
    pub blur: f32,
    pub color: Color,
}

impl ShadowLayer {
    /// Gaussian standard deviation (`sigma`) in DIPs.
    #[must_use]
    pub fn std_dev(self) -> f32 {
        (self.blur * 0.5).max(0.0)
    }

    /// Distance beyond the offset border box that this layer can paint into.
    #[must_use]
    pub fn extent(self) -> f32 {
        // `vello_cpu` cuts the Gaussian off at 2.5 sigma; 3 sigma keeps damage
        // rects conservative.
        self.std_dev() * 3.0
    }
}

/// Accessibility sort direction for table / grid column headers
/// (`a11y-sort` wire attr).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum A11ySort {
    Ascending,
    Descending,
}

/// Accessibility role (`a11y-role` wire attr).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum A11yRole {
    Table,
    Grid,
    TreeGrid,
    Header,
    Row,
    Cell,
    ColumnHeader,
    RowHeader,
    RowGroup,
    Tree,
    TreeItem,
    MenuBar,
    Menu,
    MenuItem,
    Dialog,
    Tooltip,
    Splitter,
    Status,
    Alert,
    Navigation,
    Button,
    Link,
    CheckBox,
    Switch,
    Radio,
    RadioGroup,
    Slider,
    SpinButton,
    TextInput,
    MultilineTextInput,
    Search,
    Group,
    Region,
    Heading,
    Progress,
    Disclosure,
    Separator,
    Image,
    Label,
    TabList,
    Tab,
    TabPanel,
    ComboBox,
    ListBox,
    ListBoxOption,
    Toolbar,
    /// WAI-ARIA `graphics-document`: an interactive canvas.
    GraphicsDocument,
    /// WAI-ARIA `graphics-object`: a labelled group inside a graphic.
    GraphicsObject,
    /// WAI-ARIA `graphics-symbol`: one meaningful mark.
    GraphicsSymbol,
    Figure,
    List,
    ListItem,
    Generic,
}

/// Accessibility live-region politeness (`a11y-live` wire attr).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum A11yLive {
    #[default]
    Off,
    Polite,
    Assertive,
}

/// Accessibility checked / toggled state (`a11y-checked` wire attr).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum A11yChecked {
    True,
    False,
    Mixed,
}

/// Politeness level for an imperative screen-reader announcement (`a11y-announce`).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum AnnouncementPoliteness {
    Polite,
    Assertive,
}

/// Semantic category for an imperative screen-reader announcement (`a11y-announce`),
/// matching Win32 UIA `NotificationKind`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum AnnouncementKind {
    ActionCompleted,
    ActionAborted,
    ItemAdded,
    ItemRemoved,
    Other,
}

/// Imperative screen-reader announcement parsed from `a11y-announce`
/// (`<seq>|<politeness>|<kind>|<activity_id>|<display_text>`).
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct A11yAnnouncement {
    pub node: NodeId,
    pub seq: u64,
    pub politeness: AnnouncementPoliteness,
    pub kind: AnnouncementKind,
    pub activity_id: String,
    pub text: String,
}

/// Supported accessibility action flags (`a11y-actions` wire attr).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub struct A11yActions {
    pub click: bool,
    pub focus: bool,
    pub set_value: bool,
    pub increment: bool,
    pub decrement: bool,
    pub expand: bool,
    pub collapse: bool,
    pub select: bool,
    pub add_to_selection: bool,
    pub remove_from_selection: bool,
}

impl A11yActions {
    /// True if no explicit actions are set.
    #[must_use]
    pub const fn is_empty(self) -> bool {
        !self.click
            && !self.focus
            && !self.set_value
            && !self.increment
            && !self.decrement
            && !self.expand
            && !self.collapse
            && !self.select
            && !self.add_to_selection
            && !self.remove_from_selection
    }
}

/// Accessibility properties parsed from `a11y-*` wire attributes.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct A11yProps {
    pub id: Option<String>,
    pub role: Option<A11yRole>,
    pub name: Option<String>,
    pub description: Option<String>,
    pub live: A11yLive,
    pub disabled: bool,
    pub read_only: bool,
    pub expanded: Option<bool>,
    pub checked: Option<A11yChecked>,
    pub selected: Option<bool>,
    pub invalid: bool,
    pub value_now: Option<f64>,
    pub value_min: Option<f64>,
    pub value_max: Option<f64>,
    pub value_step: Option<f64>,
    pub value_text: Option<String>,
    pub labelled_by: Option<String>,
    pub described_by: Option<String>,
    /// Space/comma-separated `a11y-id` references to controlled elements (`a11y-controls`).
    pub controls: Option<String>,
    /// `a11y-id` reference to the active descendant within a composite widget (`a11y-active-descendant`).
    pub active_descendant: Option<String>,
    pub actions: A11yActions,
    /// 0-based row index within a table / grid / tree (`a11y-row-index`).
    pub row_index: Option<usize>,
    /// 0-based column index within a table / grid row (`a11y-col-index`).
    pub col_index: Option<usize>,
    /// Total row count of a table / grid (`a11y-row-count`).
    pub row_count: Option<usize>,
    /// Total column count of a table / grid (`a11y-col-count`).
    pub col_count: Option<usize>,
    /// Row span for merged grid/table cells (`a11y-row-span`, >= 1).
    pub row_span: Option<usize>,
    /// Column span for merged grid/table cells (`a11y-col-span`, >= 1).
    pub col_span: Option<usize>,
    /// 1-based position in set (`a11y-pos-in-set`, >= 1).
    pub pos_in_set: Option<usize>,
    /// Total set size (`a11y-set-size`, >= 1).
    pub set_size: Option<usize>,
    /// 1-based hierarchical level for tree items and headings (`a11y-level`).
    pub level: Option<usize>,
    /// Whether this region participates in `F6` / `Shift+F6` landmark cycling (`a11y-landmark`).
    pub landmark: bool,
    /// Whether this form input is required (`a11y-required`).
    pub required: bool,
    /// Whether a dialog is modal (`a11y-modal`).
    pub modal: bool,
    /// Whether a collection/grid allows multiple selected items (`a11y-multiselectable`).
    pub multiselectable: bool,
    /// Stable identity key for collection rows/cells across sort/reorder (`a11y-stable-key`).
    pub stable_key: Option<String>,
    /// Column-header sort direction (`a11y-sort`).
    pub sort: Option<A11ySort>,
    /// Decorative: the node and its subtree are omitted from the
    /// accessibility tree (`a11y-hidden`).
    pub hidden: bool,
    /// Localized role name announced instead of the default
    /// (`a11y-role-description`).
    pub role_description: Option<String>,
}

/// Events emitted by `Scene` back to the host / Roc application.
#[derive(Clone, Debug, PartialEq)]
pub enum SceneEvent {
    Click {
        node: NodeId,
    },
    PointerDown {
        node: NodeId,
        x_frac: f32,
        y_frac: f32,
        x_dip: f32,
        y_dip: f32,
        button: PointerButton,
    },
    PointerMove {
        node: NodeId,
        x_frac: f32,
        y_frac: f32,
        x_dip: f32,
        y_dip: f32,
        button: PointerButton,
    },
    PointerUp {
        node: NodeId,
        x_frac: f32,
        y_frac: f32,
        x_dip: f32,
        y_dip: f32,
        button: PointerButton,
    },
    PointerCancel {
        node: NodeId,
    },
    HoverChange {
        node: NodeId,
        hovered: bool,
    },
    FocusChange {
        node: NodeId,
        focused: bool,
    },
    KeyDown {
        node: NodeId,
        key: Key,
        mods: Modifiers,
    },
    KeyUp {
        node: NodeId,
        key: Key,
        mods: Modifiers,
    },
    TextInput {
        node: NodeId,
        text: String,
    },
    /// Selection / caret change inside a `prim-text-edit` (`selection-change`,
    /// payload `<anchor>,<focus>` in Unicode scalar indices).
    SelectionChange {
        node: NodeId,
        anchor: usize,
        focus: usize,
    },
    /// Wheel input captured by a focused node opting into
    /// `wheel-policy="capture-when-focused"` (`wheel`, payload `<dx>,<dy>,<mods>`).
    Wheel {
        node: NodeId,
        dx: f32,
        dy: f32,
        mods: Modifiers,
    },
    Scroll {
        node: NodeId,
        x: f64,
        y: f64,
        view_w: f64,
        view_h: f64,
        content_w: f64,
        content_h: f64,
    },
    /// Discrete virtual viewport window update (`viewport-window`, comma-delimited).
    ViewportWindow {
        node: NodeId,
        start: u64,
        count: u64,
        total: u64,
        scroll_y: f64,
        view_height: f64,
    },
    /// In-scene drag initiated after crossing `drag-threshold` (`drag-start`).
    DragStart {
        node: NodeId,
        source_key: String,
        channel: String,
    },
    /// Discrete drop-zone hover slot change (`drag-over`).
    DragOver {
        node: NodeId,
        source_key: String,
        target_key: String,
        channel: String,
        placement: DropPlacement,
    },
    /// In-scene drop committed on a valid accepting drop-zone (`drop`).
    Drop {
        node: NodeId,
        source_key: String,
        target_key: String,
        channel: String,
        placement: DropPlacement,
    },
    /// Terminal drag completion paired 1:1 with `DragStart` (`drag-end`).
    DragEnd {
        node: NodeId,
        source_key: String,
        channel: String,
        accepted: bool,
    },
    A11yAction {
        node: NodeId,
        payload: String,
    },
    /// A pointer interaction with a mark of one of the canvas's layers.
    Mark {
        /// The `prim-canvas`.
        node: NodeId,
        kind: MarkEventKind,
        layer_key: String,
        mark_id: u32,
        world_x: f64,
        world_y: f64,
        x_dip: f32,
        y_dip: f32,
        button: PointerButton,
        mods: Modifiers,
        pointer: PointerKind,
    },
    /// A layer column was refused (`buffer-error`, payload `<slot>:<word>`).
    BufferError {
        /// The `prim-layer`.
        node: NodeId,
        slot: u16,
        code: crate::buffer::BufferErrorCode,
    },
    /// The live viewport of a `prim-canvas` moved (`viewport-change`,
    /// payload `<phase>,<tx>,<ty>,<scale_x>,<scale_y>,<source>,<momentum>`).
    ViewportChange {
        node: NodeId,
        change: crate::viewport::ViewportChange,
    },
    /// Host brush-drag selection changed (`brush-change`,
    /// payload `phase|axis|x0_w|y0_w|x1_w|y1_w|x0_d|y0_d|x1_d|y1_d|mods`).
    BrushChange {
        node: NodeId,
        phase: crate::viewport::ViewportPhase,
        rect: crate::viewport::BrushRect,
        mods: Modifiers,
    },
    /// Host freehand lasso selection changed (`lasso-change`,
    /// payload `phase|world_points|dip_points|mods`).
    LassoChange {
        node: NodeId,
        phase: crate::viewport::ViewportPhase,
        world_points: Vec<kurbo::Point>,
        dip_points: Vec<kurbo::Point>,
        mods: Modifiers,
    },
    /// The laid-out logical DIP size of a size-observing node changed (`size`,
    /// payload `<width>,<height>`).
    Size {
        node: NodeId,
        width: u32,
        height: u32,
    },
}

/// Tracks dirty screen regions (in logical DIPs) since the last rasterization.
#[derive(Clone, Debug, Default)]
pub struct DamageTracker {
    full: bool,
    rects: Vec<Rect>,
}

impl DamageTracker {
    /// Maximum number of individual rects before coalescing into their union.
    const MAX_RECTS: usize = 16;

    /// Mark the entire viewport as damaged.
    pub fn mark_full(&mut self) {
        self.full = true;
        self.rects.clear();
    }

    /// Mark a single rectangle as damaged (ignoring empty or non-finite rects).
    pub fn mark_rect(&mut self, rect: Rect) {
        if self.full {
            return;
        }
        if !rect.x0.is_finite()
            || !rect.y0.is_finite()
            || !rect.x1.is_finite()
            || !rect.y1.is_finite()
            || rect.width() <= 0.0
            || rect.height() <= 0.0
        {
            return;
        }
        // Merge with an overlapping or touching rect if one exists.
        for existing in &mut self.rects {
            if rects_overlap_or_touch(*existing, rect) {
                *existing = existing.union(rect);
                return;
            }
        }
        self.rects.push(rect);
        if self.rects.len() > Self::MAX_RECTS
            && let Some(union) = self.rects.iter().copied().reduce(|a, b| a.union(b))
        {
            self.rects.clear();
            self.rects.push(union);
        }
    }

    /// True if any damage has been recorded.
    #[must_use]
    pub fn is_dirty(&self) -> bool {
        self.full || !self.rects.is_empty()
    }

    /// True if a full-viewport redraw is required.
    #[must_use]
    pub fn is_full(&self) -> bool {
        self.full
    }

    /// Return the current dirty rectangles (empty when `is_full()` or clean).
    #[must_use]
    pub fn rects(&self) -> &[Rect] {
        &self.rects
    }

    /// Return the bounding union of all damaged rects, or `viewport` if full damage.
    #[must_use]
    pub fn bounds(&self, viewport: Rect) -> Option<Rect> {
        if self.full {
            Some(viewport)
        } else {
            self.rects
                .iter()
                .copied()
                .reduce(|a, b| a.union(b))
                .map(|r| r.intersect(viewport))
                .filter(|r| r.width() > 0.0 && r.height() > 0.0)
        }
    }

    /// Clear all recorded damage after rendering.
    pub fn clear(&mut self) {
        self.full = false;
        self.rects.clear();
    }
}

fn rects_overlap_or_touch(a: Rect, b: Rect) -> bool {
    a.x0 <= b.x1 && b.x0 <= a.x1 && a.y0 <= b.y1 && b.y0 <= a.y1
}
