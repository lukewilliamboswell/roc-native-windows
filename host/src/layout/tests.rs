//! Property tests: the optimised layout must place every node exactly as
//! the reference model does, for random trees, widths and DPIs, and its
//! frames must keep the layout invariants. Set `ROC_HOST_SEED` to replay a
//! failure and `ROC_HOST_ITERS` to run more cases.

use super::*;
use crate::oracle::rng::{self, Rng};
use crate::oracle::shrink::ddmin;
use std::collections::BTreeMap;

/// A fixed-pitch measurer. Widths and heights depend only on the font,
/// the text and the width, as an HDC's do.
#[derive(Default)]
struct Fake {
    texts: u64,
}

fn pitch(font: Font) -> i32 {
    5 + (font.0 % 4) as i32
}

impl Measure for Fake {
    fn text_width(&mut self, _: TextId, font: Font, text: &str) -> i32 {
        self.texts += 1;
        text.chars().count() as i32 * pitch(font)
    }

    fn wrap_height(&mut self, _: TextId, font: Font, text: &str, width: i32) -> i32 {
        self.texts += 1;
        if text.is_empty() {
            return 0;
        }
        let space = pitch(font);
        let mut lines = 0;
        for paragraph in text.split('\n') {
            lines += 1;
            let mut used = 0;
            for word in paragraph.split(' ') {
                let word = word.chars().count() as i32 * pitch(font);
                if used > 0 && used + space + word > width {
                    lines += 1;
                    used = word;
                } else if used > 0 {
                    used += space + word;
                } else {
                    used = word;
                }
            }
        }
        lines * self.line_height_uncounted(font)
    }

    fn line_height(&mut self, font: Font) -> i32 {
        self.texts += 1;
        self.line_height_uncounted(font)
    }

    fn tab_page(&mut self, key: Key, width: i32, _height: i32) -> (i32, i32, i32) {
        (2, 20 + (key % 5) as i32, (width - 2).max(2))
    }

    fn list_row_height(&mut self, key: Key) -> Option<i32> {
        (!key.is_multiple_of(3)).then_some(14 + (key % 4) as i32)
    }

    fn tree_row_height(&mut self, key: Key) -> i32 {
        10 + (key % 9) as i32
    }

    fn toolbar_height(&mut self, _key: Key, width: i32, dpi: u32) -> i32 {
        scale(dpi, 28) + if width < 300 { scale(dpi, 28) } else { 0 }
    }

    fn report_height(&mut self, _key: Key, rows: i32, dpi: u32) -> i32 {
        rows.clamp(1, 50) * scale(dpi, 20) + 26
    }
}

impl Fake {
    fn line_height_uncounted(&self, font: Font) -> i32 {
        12 + (font.0 % 5) as i32 * 2
    }
}

#[derive(Clone, Debug)]
enum Shape {
    Skip,
    Spacer,
    Flex {
        weight: u32,
    },
    Stack {
        row: bool,
        padding: Edges,
        spacing: i32,
        stack_below: i32,
        align: Align,
        justify: Justify,
    },
    Panel {
        padding: Edges,
        width: SizeSpec,
        min_width: i32,
        max_width: i32,
        height: SizeSpec,
        min_height: i32,
    },
    ScrollView {
        axis: ScrollAxis,
        width: SizeSpec,
        height: SizeSpec,
        padding: Edges,
    },
    Wrap {
        padding: Edges,
        spacing_x: i32,
        spacing_y: i32,
    },
    Grid {
        columns: GridColumns,
        column_gap: i32,
        row_gap: i32,
        padding: Edges,
    },
    SplitPane {
        vertical: bool,
        primary_dip: i32,
        min_primary: i32,
        min_secondary: i32,
        height: SizeSpec,
    },
    DropTarget {
        borderless: bool,
        show_label: bool,
    },
    Tabs {
        label: Option<String>,
    },
    Leaf {
        natural: Natural,
        caption: String,
        label: Option<String>,
        detail: Detail,
        civil: Option<(String, bool)>,
        flex: bool,
        font: Font,
    },
}

/// One generated node: its key, its parent and how it lays out. A case is
/// a list of these in preorder, so shrinking can drop any of them; a node
/// whose parent is gone is dropped too.
#[derive(Clone, Debug)]
struct Spec {
    key: Key,
    parent: Option<Key>,
    shape: Shape,
}

#[derive(Default)]
struct Tree {
    shapes: BTreeMap<Key, Shape>,
    children: BTreeMap<Key, Vec<Key>>,
    root: Option<Key>,
}

impl Tree {
    fn build(specs: &[Spec]) -> Self {
        let mut tree = Tree::default();
        for spec in specs {
            match spec.parent {
                None if tree.root.is_none() => tree.root = Some(spec.key),
                Some(parent) if tree.shapes.contains_key(&parent) => {
                    tree.children.entry(parent).or_default().push(spec.key)
                }
                _ => continue,
            }
            tree.shapes.insert(spec.key, spec.shape.clone());
            tree.children.entry(spec.key).or_default();
        }
        tree
    }

    fn len(&self) -> u64 {
        self.shapes.len() as u64
    }
}

static NONE: Vec<Key> = Vec::new();

impl Source for Tree {
    fn item(&self, key: Key) -> Item<'_> {
        let children = self.children.get(&key).unwrap_or(&NONE);
        match &self.shapes[&key] {
            Shape::Skip => Item::Skip,
            Shape::Spacer => Item::Spacer,
            &Shape::Flex { weight } => Item::Flex {
                weight,
                child: children.first().copied(),
            },
            &Shape::Stack {
                row,
                padding,
                spacing,
                stack_below,
                align,
                justify,
            } => Item::Stack {
                row,
                padding,
                spacing,
                stack_below,
                align,
                justify,
                children,
            },
            &Shape::Panel {
                padding,
                width,
                min_width,
                max_width,
                height,
                min_height,
            } => Item::Panel {
                padding,
                width,
                min_width,
                max_width,
                height,
                min_height,
                child: children.first().copied(),
            },
            &Shape::ScrollView {
                axis,
                width,
                height,
                padding,
            } => Item::ScrollView {
                axis,
                width,
                height,
                padding,
                child: children.first().copied(),
            },
            &Shape::Wrap {
                padding,
                spacing_x,
                spacing_y,
            } => Item::Wrap {
                padding,
                spacing_x,
                spacing_y,
                children,
            },
            &Shape::Grid {
                columns,
                column_gap,
                row_gap,
                padding,
            } => Item::Grid {
                columns,
                column_gap,
                row_gap,
                padding,
                children,
            },
            &Shape::SplitPane {
                vertical,
                primary_dip,
                min_primary,
                min_secondary,
                height,
            } => Item::SplitPane {
                vertical,
                primary_dip,
                min_primary,
                min_secondary,
                height,
                primary: children.first().copied(),
                secondary: children.get(1).copied(),
            },
            &Shape::DropTarget {
                borderless,
                show_label,
            } => Item::DropTarget {
                font: Font(0),
                borderless,
                show_label,
                children,
            },
            Shape::Tabs { label } => match children.first() {
                Some(&panel) => Item::Tabs {
                    font: Font(0),
                    label: label.as_deref().map(Cow::Borrowed),
                    panel,
                },
                None => Item::Skip,
            },
            Shape::Leaf {
                natural,
                caption,
                label,
                detail,
                civil,
                font,
                ..
            } => Item::Leaf(Leaf {
                font: *font,
                natural: *natural,
                caption,
                label: label.as_deref().map(Cow::Borrowed),
                detail: detail.clone(),
                civil: civil.as_ref().map(|(help, chooser)| Civil {
                    help,
                    chooser: *chooser,
                }),
            }),
        }
    }

    fn flex(&self, key: Key) -> bool {
        matches!(
            &self.shapes[&key],
            Shape::Spacer | Shape::Flex { .. } | Shape::Leaf { flex: true, .. }
        )
    }
}

const WORDS: &[&str] = &[
    "a",
    "Save",
    "Theme",
    "accent",
    "Notifications",
    "wrapped",
    "long-word-without-breaks",
    "x",
    "Choose",
    "the",
    "palette",
    "ok",
];

fn sentence(rng: &mut Rng) -> String {
    let words = rng.range(0, 7);
    let mut text = String::new();
    for i in 0..words {
        if i > 0 {
            text.push(if rng.chance(10) { '\n' } else { ' ' });
        }
        text.push_str(rng.pick(WORDS));
    }
    text
}

fn height_spec(rng: &mut Rng) -> HeightSpec {
    match rng.below(5) {
        0 => HeightSpec::Fixed(rng.range(40, 240)),
        1 => HeightSpec::Fill,
        _ => HeightSpec::Auto,
    }
}

fn leaf(rng: &mut Rng) -> Shape {
    let natural = match rng.below(17) {
        0 | 1 => Natural::Text {
            ellipsize: rng.chance(20),
        },
        2 | 3 => Natural::Button {
            icon: if rng.chance(30) { 24 } else { 0 },
        },
        4 => Natural::Checkbox,
        5 => Natural::Toggle,
        6 => Natural::Field,
        7 => Natural::Slider,
        16 => Natural::RangeSlider {
            has_bins: rng.chance(50),
        },
        8 => Natural::Progress {
            steady: rng.chance(30),
            height: rng.range(0, 40),
        },
        9 => Natural::ListBox {
            rows: rng.range(0, 25),
            height: height_spec(rng),
        },
        10 => Natural::Radio {
            choices: rng.range(0, 5),
        },
        11 => Natural::TextArea {
            rows: rng.range(0, 8),
            height: height_spec(rng),
        },
        12 => Natural::Toolbar,
        13 => {
            if rng.chance(50) {
                Natural::Report {
                    rows: rng.range(0, 12),
                    height: height_spec(rng),
                }
            } else {
                Natural::Tree {
                    rows: rng.range(0, 12),
                    height: height_spec(rng),
                }
            }
        }
        14 => Natural::Divider {
            vertical: rng.chance(50),
        },
        _ => Natural::Fixed {
            width: rng.chance(70).then(|| rng.range(0, 300)),
            height: rng.range(0, 200),
        },
    };
    let detail = match natural {
        Natural::Radio { .. } => Detail::Radio,
        Natural::Report { .. } if rng.chance(50) => Detail::Grid(sentence(rng)),
        _ => Detail::None,
    };
    let civil =
        (natural == Natural::Field && rng.chance(30)).then(|| (sentence(rng), rng.chance(60)));
    let flex = match natural {
        Natural::Field => rng.chance(80),
        Natural::Fixed { width: None, .. } => true,
        _ => rng.chance(10),
    };
    Shape::Leaf {
        natural,
        caption: sentence(rng),
        label: rng
            .chance(25)
            .then(|| sentence(rng))
            .filter(|t| !t.is_empty()),
        detail,
        civil,
        flex,
        font: Font(rng.below(3) as usize + 1),
    }
}

fn align(rng: &mut Rng) -> Align {
    *rng.pick(&[Align::Start, Align::Center, Align::End, Align::Stretch])
}

fn justify(rng: &mut Rng) -> Justify {
    *rng.pick(&[
        Justify::Start,
        Justify::Center,
        Justify::End,
        Justify::SpaceBetween,
    ])
}

fn rand_edges(rng: &mut Rng, max: i32) -> Edges {
    if rng.chance(60) {
        Edges::uniform(rng.range(0, max))
    } else {
        Edges {
            top: rng.range(0, max),
            right: rng.range(0, max),
            bottom: rng.range(0, max),
            left: rng.range(0, max),
        }
    }
}

fn generate(rng: &mut Rng) -> Vec<Spec> {
    let mut specs = Vec::new();
    let mut next = 0;
    let root = Shape::Stack {
        row: rng.chance(30),
        padding: rand_edges(rng, 16),
        spacing: rng.range(0, 12),
        stack_below: 0,
        align: align(rng),
        justify: justify(rng),
    };
    grow(rng, &mut specs, &mut next, None, root, 0);
    specs
}

fn grow(
    rng: &mut Rng,
    specs: &mut Vec<Spec>,
    next: &mut Key,
    parent: Option<Key>,
    shape: Shape,
    depth: u32,
) {
    let key = *next;
    *next += 1;
    let fanout = match &shape {
        Shape::Stack { .. }
        | Shape::DropTarget { .. }
        | Shape::Wrap { .. }
        | Shape::Grid { .. } => rng.range(0, 5),
        Shape::Panel { .. } | Shape::Flex { .. } => rng.range(0, 2),
        Shape::Tabs { .. } => 1,
        Shape::SplitPane { .. } => 2,
        _ => 0,
    };
    let tabs = matches!(shape, Shape::Tabs { .. });
    specs.push(Spec { key, parent, shape });
    for _ in 0..fanout {
        let child = if tabs {
            Shape::Stack {
                row: false,
                padding: Edges::uniform(0),
                spacing: 0,
                stack_below: 0,
                align: Align::Start,
                justify: Justify::Start,
            }
        } else if depth >= 5 {
            leaf(rng)
        } else {
            match rng.below(25) {
                0..=5 => Shape::Stack {
                    row: true,
                    padding: rand_edges(rng, 12),
                    spacing: rng.range(0, 12),
                    stack_below: if rng.chance(30) {
                        rng.range(100, 900)
                    } else {
                        0
                    },
                    align: align(rng),
                    justify: justify(rng),
                },
                6..=8 => Shape::Stack {
                    row: false,
                    padding: rand_edges(rng, 12),
                    spacing: rng.range(0, 12),
                    stack_below: 0,
                    align: align(rng),
                    justify: justify(rng),
                },
                9 | 10 => Shape::Panel {
                    padding: rand_edges(rng, 24),
                    width: if rng.chance(30) {
                        SizeSpec::Fill
                    } else if rng.chance(25) {
                        SizeSpec::Fixed(rng.range(60, 280))
                    } else {
                        SizeSpec::Natural
                    },
                    min_width: if rng.chance(20) {
                        rng.range(20, 120)
                    } else {
                        0
                    },
                    max_width: if rng.chance(20) {
                        rng.range(120, 400)
                    } else {
                        0
                    },
                    height: if rng.chance(20) {
                        SizeSpec::Fixed(rng.range(40, 200))
                    } else if rng.chance(20) {
                        SizeSpec::Fill
                    } else {
                        SizeSpec::Natural
                    },
                    min_height: if rng.chance(20) {
                        rng.range(20, 100)
                    } else {
                        0
                    },
                },
                11 => Shape::Tabs {
                    label: rng.chance(40).then(|| sentence(rng)),
                },
                12 => Shape::DropTarget {
                    borderless: rng.chance(40),
                    show_label: rng.chance(60),
                },
                13 => Shape::Skip,
                14 => Shape::Spacer,
                15 => Shape::Flex {
                    weight: rng.range(1, 4) as u32,
                },
                16 => Shape::Wrap {
                    padding: rand_edges(rng, 12),
                    spacing_x: rng.range(0, 12),
                    spacing_y: rng.range(0, 12),
                },
                17 => Shape::Grid {
                    columns: if rng.chance(50) {
                        GridColumns::Fixed(rng.range(1, 4) as u32)
                    } else {
                        GridColumns::AutoFill {
                            min_width: rng.range(80, 220),
                        }
                    },
                    column_gap: rng.range(0, 16),
                    row_gap: rng.range(0, 16),
                    padding: rand_edges(rng, 12),
                },
                18 => Shape::SplitPane {
                    vertical: rng.chance(50),
                    primary_dip: rng.range(80, 300),
                    min_primary: rng.range(40, 120),
                    min_secondary: rng.range(40, 140),
                    height: if rng.chance(50) {
                        SizeSpec::Fixed(rng.range(120, 320))
                    } else {
                        SizeSpec::Natural
                    },
                },
                _ => leaf(rng),
            }
        };
        grow(rng, specs, next, Some(key), child, depth + 1);
    }
}

#[derive(Clone, Copy, Debug)]
struct Case {
    width: i32,
    dpi: u32,
}

fn optimised(tree: &Tree, case: Case) -> ((i32, i32), Vec<Placement>, Vec<Frame>, u64) {
    let mut fake = Fake::default();
    let mut out = Vec::new();
    let mut layout = Layout::new(tree, &mut fake, case.dpi);
    let size = layout.place_root(tree.root.unwrap(), case.width, &mut out);
    let frames = std::mem::take(&mut layout.frames);
    (size, out, frames, fake.texts)
}

/// Every failure the optimised layout can show on one tree, or none.
fn check(tree: &Tree, case: Case) -> Result<Coverage, String> {
    let Some(root) = tree.root else {
        return Ok(Coverage::default());
    };
    let (expected_size, expected) =
        reference::layout(tree, &mut Fake::default(), case.dpi, root, case.width);
    let (size, placements, frames, _) = optimised(tree, case);
    if (size, &placements) != (expected_size, &expected) {
        let first = placements
            .iter()
            .zip(&expected)
            .position(|(a, b)| a != b)
            .unwrap_or(placements.len().min(expected.len()));
        return Err(format!(
            "placements differ from the reference at index {first}:\n  optimised {:?}\n  reference {:?}\n  sizes {size:?} vs {expected_size:?}, counts {} vs {}",
            placements.get(first),
            expected.get(first),
            placements.len(),
            expected.len(),
        ));
    }
    // Measuring alone gives the same size.
    let measured = Layout::new(tree, &mut Fake::default(), case.dpi).measure_root(root, case.width);
    if measured != size {
        return Err(format!("measure_root {measured:?} but place_root {size:?}"));
    }
    // A cached measurer, cold and then warm, changes nothing.
    let mut cache = TextCache::default();
    for pass in 0..2 {
        cache.begin(0);
        let mut cached = Cached {
            inner: Fake::default(),
            cache: &mut cache,
        };
        let mut out = Vec::new();
        let cached_size =
            Layout::new(tree, &mut cached, case.dpi).place_root(root, case.width, &mut out);
        if (cached_size, &out) != (size, &placements) {
            return Err(format!("cached layout differs on pass {pass}"));
        }
        if pass == 1 && cached.inner.texts != 0 {
            return Err(format!(
                "a warm cache still measured {} texts",
                cached.inner.texts
            ));
        }
        cache.sweep();
    }
    labels_fit(tree, case, &placements)?;
    Ok(Coverage {
        contained: invariants(&frames)?,
        collapsed: collapses(tree, case, &frames)?,
    })
}

/// Every control's label gets the height its text wraps to at the
/// control's width, where the window positions the label, so none clips.
fn labels_fit(tree: &Tree, case: Case, placements: &[Placement]) -> Result<(), String> {
    for placement in placements {
        let Some(Shape::Leaf {
            label: Some(label),
            font,
            ..
        }) = tree.shapes.get(&placement.key)
        else {
            continue;
        };
        let needed = Fake::default().wrap_height(
            TextId::new(placement.key, Slot::Label),
            *font,
            label,
            placement.width,
        ) + scale(case.dpi, 3);
        if placement.label_height < needed {
            return Err(format!(
                "{placement:?} gives its label {} pixels, but {label:?} needs {needed} at width {}",
                placement.label_height, placement.width
            ));
        }
    }
    Ok(())
}

#[derive(Default)]
struct Coverage {
    /// The containment invariant applied.
    contained: bool,
    /// Rows that stacked below their breakpoint.
    collapsed: u64,
}

/// Children of a row or column are spaced by exactly its spacing, and
/// every container's children sit inside its content box, which fits in
/// the container's maximum width.
///
/// Containment holds only when every container gets at least its floor:
/// its padding, and for a grid its gaps and a pixel per track. Padding
/// and gaps are fixed, as in XAML and CSS, so a container given less
/// grows past its maximum and its children overflow the ancestors too.
/// Such cases check spacing only, and return false.
fn invariants(frames: &[Frame]) -> Result<bool, String> {
    for frame in frames {
        for pair in frame.children.windows(2) {
            let ((ax, ay, aw, ah), (bx, by, _, _)) = (pair[0], pair[1]);
            let cross_same = matches!(frame.align, Align::Start | Align::Stretch);
            let spaced = match (frame.mode, frame.justify) {
                (Mode::Row, Justify::SpaceBetween) => {
                    bx >= ax + aw + frame.spacing && (!cross_same || by == ay)
                }
                (Mode::Row, _) => bx == ax + aw + frame.spacing && (!cross_same || by == ay),
                (Mode::Column, Justify::SpaceBetween) => {
                    by >= ay + ah + frame.spacing && (!cross_same || bx == ax)
                }
                (Mode::Column, _) => by == ay + ah + frame.spacing && (!cross_same || bx == ax),
                (Mode::Single, _) => true,
            };
            if !spaced {
                return Err(format!(
                    "children of {frame:?} are not spaced by {}",
                    frame.spacing
                ));
            }
        }
    }
    if frames.iter().any(|frame| frame.max_width < frame.floor) {
        return Ok(false);
    }
    for frame in frames {
        let (x, y, width, height) = frame.size;
        let padding = frame.padding;
        let (left, top) = (x + padding.left, y + padding.top);
        let (right, bottom) = (x + width - padding.right, y + height - padding.bottom);
        for &(cx, cy, cw, ch) in &frame.children {
            // Fixed-height panels may clip overflowing children vertically when explicitly sized.
            if cx < left
                || cy < top
                || cx + cw > right
                || (frame.mode != Mode::Single && cy + ch > bottom)
            {
                return Err(format!(
                    "child {:?} leaves the content box ({left}, {top})-({right}, {bottom}) of {frame:?}",
                    (cx, cy, cw, ch)
                ));
            }
        }
        if width > frame.max_width {
            return Err(format!("{frame:?} is wider than its maximum"));
        }
    }
    Ok(true)
}

/// Check that a row narrower than its `stack-below` width stacks as a
/// column. Frames carry the mode, so compare it with the shape.
fn collapses(tree: &Tree, case: Case, frames: &[Frame]) -> Result<u64, String> {
    let mut collapsed = 0;
    for frame in frames {
        if let Some(&Shape::Stack {
            row: true,
            stack_below,
            ..
        }) = tree.shapes.get(&frame.key)
            && frame.max_width < scale(case.dpi, stack_below)
            && frame.mode != Mode::Column
        {
            return Err(format!(
                "{frame:?} is below stack-below {stack_below} but is a row"
            ));
        }
        if let Some(&Shape::Stack {
            row: true,
            stack_below,
            ..
        }) = tree.shapes.get(&frame.key)
            && frame.max_width < scale(case.dpi, stack_below)
        {
            collapsed += 1;
        }
    }
    Ok(collapsed)
}

fn case(rng: &mut Rng) -> (Vec<Spec>, Case) {
    let specs = generate(rng);
    let width = match rng.below(4) {
        0 => rng.range(1, 120),
        1 => rng.range(120, 600),
        _ => rng.range(600, 1800),
    };
    let dpi = *rng.pick(&[96, 120, 144, 168, 192]);
    (specs, Case { width, dpi })
}

fn run(specs: &[Spec], case: Case) -> Result<Coverage, String> {
    let tree = Tree::build(specs);
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| check(&tree, case)))
        .unwrap_or_else(|_| Err("panicked".into()))
}

fn failure(specs: &[Spec], case: Case) -> Option<String> {
    run(specs, case).err()
}

#[test]
fn optimised_layout_matches_the_reference_model() {
    let seed = rng::seed();
    let iterations = rng::iterations(2000);
    let mut rng = Rng::new(seed);
    let (mut nodes, mut rows, mut deepest) = (0u64, 0u64, 0usize);
    let (mut contained, mut collapsed) = (0u64, 0u64);
    for iteration in 0..iterations {
        let case_seed = rng.split();
        let (specs, case) = self::case(&mut Rng::new(case_seed));
        nodes += specs.len() as u64;
        rows += specs
            .iter()
            .filter(|spec| matches!(spec.shape, Shape::Stack { row: true, .. }))
            .count() as u64;
        deepest = deepest.max(depth(&specs));
        let error = match run(&specs, case) {
            Ok(coverage) => {
                contained += u64::from(coverage.contained);
                collapsed += coverage.collapsed;
                None
            }
            Err(error) => Some(error),
        };
        if let Some(error) = error {
            let shrunk = ddmin(specs.clone(), |list| failure(list, case).is_some());
            let error = failure(&shrunk, case).unwrap_or(error);
            panic!(
                "layout property failed on iteration {iteration} (ROC_HOST_SEED={seed:#x}, case seed {case_seed:#x})\n{error}\n{case:?}\nshrunk to {} of {} nodes:\n{shrunk:#?}",
                shrunk.len(),
                specs.len()
            );
        }
    }
    if std::env::var_os("ROC_HOST_TEST_REPORT").is_some() {
        eprintln!(
            "layout property: seed {seed:#x}, {iterations} trees, {nodes} nodes, {rows} rows, depth up to {deepest}, containment checked on {contained} trees, {collapsed} rows stacked below their breakpoint"
        );
    }
}

fn depth(specs: &[Spec]) -> usize {
    let mut depths = BTreeMap::new();
    for spec in specs {
        let depth = spec
            .parent
            .map_or(0, |parent| depths.get(&parent).map_or(0, |d| d + 1));
        depths.insert(spec.key, depth);
    }
    depths.values().copied().max().unwrap_or(0)
}

#[test]
fn layout_is_deterministic_and_idempotent() {
    let mut rng = Rng::new(rng::seed() ^ 0xd5);
    for _ in 0..rng::iterations(2000) / 10 {
        let (specs, case) = case(&mut rng);
        let tree = Tree::build(&specs);
        let first = optimised(&tree, case);
        let second = optimised(&tree, case);
        assert_eq!((first.0, &first.1), (second.0, &second.1));
        // Reusing one layout for a second pass at the same width, as the
        // scrollbar loop does, places the same.
        let mut fake = Fake::default();
        let mut layout = Layout::new(&tree, &mut fake, case.dpi);
        let (mut a, mut b) = (Vec::new(), Vec::new());
        let root = tree.root.unwrap();
        let size_a = layout.place_root(root, case.width, &mut a);
        let size_b = layout.place_root(root, case.width, &mut b);
        assert_eq!((size_a, &a), (size_b, &b));
    }
}

/// Rows nested `depth` deep, each with a text, a button and the next row.
fn nested_rows(depth: usize) -> Vec<Spec> {
    let mut specs = vec![Spec {
        key: 0,
        parent: None,
        shape: Shape::Stack {
            row: false,
            padding: Edges::uniform(0),
            spacing: 8,
            stack_below: 0,
            align: Align::Start,
            justify: Justify::Start,
        },
    }];
    let mut parent = 0;
    for level in 0..depth {
        let row = 1 + 3 * level;
        let button = |caption: &str| Shape::Leaf {
            natural: Natural::Button { icon: 0 },
            caption: caption.into(),
            label: None,
            detail: Detail::None,
            civil: None,
            flex: false,
            font: Font(1),
        };
        specs.push(Spec {
            key: row,
            parent: Some(parent),
            shape: Shape::Stack {
                row: true,
                padding: Edges::uniform(0),
                spacing: 8,
                stack_below: 0,
                align: Align::Start,
                justify: Justify::Start,
            },
        });
        specs.push(Spec {
            key: row + 1,
            parent: Some(row),
            shape: Shape::Leaf {
                natural: Natural::Text { ellipsize: false },
                caption: "Cell".into(),
                label: None,
                detail: Detail::None,
                civil: None,
                flex: false,
                font: Font(1),
            },
        });
        specs.push(Spec {
            key: row + 2,
            parent: Some(row),
            shape: button("Go"),
        });
        parent = row;
    }
    specs
}

/// (nodes, layout visits, text measurements) for one cold layout.
fn cost(specs: &[Spec], width: i32) -> (u64, u64, u64) {
    let tree = Tree::build(specs);
    let ((_, _, _, texts), work) =
        crate::work::measure(|| optimised(&tree, Case { width, dpi: 96 }));
    (tree.len(), work.get(crate::work::Op::LayoutVisit), texts)
}

#[test]
fn nested_rows_layout_is_linear() {
    let mut series = Vec::new();
    for depth in 1..=12 {
        series.push(cost(&nested_rows(depth), 100_000));
    }
    // Each level adds three nodes and exactly four visits: the row is
    // measured and placed, the button measured once (its rigid result
    // answers the narrower placing query) and the text placed.
    for (depth, &(nodes, visits, texts)) in series.iter().enumerate() {
        let depth = depth as u64 + 1;
        assert!(
            nodes == 3 * depth + 1 && visits == 4 * depth && texts <= 2 * nodes,
            "(nodes, layout-visit, measurements): {series:?}"
        );
    }
    // The reference doubles per level.
    let tree = Tree::build(&nested_rows(12));
    let mut fake = Fake::default();
    reference::layout(&tree, &mut fake, 96, 0, 100_000);
    assert!(fake.texts > 1000, "{}", fake.texts);
}

#[test]
fn wide_column_layout_is_linear() {
    for n in [64, 512, 4096] {
        let mut specs = vec![Spec {
            key: 0,
            parent: None,
            shape: Shape::Stack {
                row: false,
                padding: Edges::uniform(4),
                spacing: 8,
                stack_below: 0,
                align: Align::Start,
                justify: Justify::Start,
            },
        }];
        let mut rng = Rng::new(n as u64);
        for key in 1..=n {
            specs.push(Spec {
                key,
                parent: Some(0),
                shape: leaf(&mut rng),
            });
        }
        let (nodes, visits, _) = cost(&specs, 800);
        assert!(visits <= nodes, "{visits} visits for {nodes} nodes");
    }
}

#[test]
fn a_caption_or_font_change_remeasures_only_that_text() {
    let mut cache = TextCache::default();
    let id = TextId::new(1, Slot::Caption);
    let measure = |cache: &mut TextCache, font, text: &str| {
        let mut cached = Cached {
            inner: Fake::default(),
            cache,
        };
        let height = cached.wrap_height(id, font, text, 50);
        (height, cached.inner.texts)
    };
    cache.begin(0);
    assert_eq!(measure(&mut cache, Font(1), "one two three").1, 1);
    assert_eq!(measure(&mut cache, Font(1), "one two three").1, 0);
    assert_eq!(measure(&mut cache, Font(1), "one two four").1, 1);
    assert_eq!(measure(&mut cache, Font(2), "one two four").1, 1);
    // A new font epoch drops everything.
    cache.begin(1);
    assert_eq!(measure(&mut cache, Font(2), "one two four").1, 1);
    // Unused entries go at the sweep.
    cache.begin(1);
    cache.sweep();
    assert_eq!(measure(&mut cache, Font(2), "one two four").1, 1);
}

#[test]
fn shrinking_reduces_a_planted_failure() {
    // A planted bug: report a failure whenever the tree has a toggle under
    // a row. The shrinker must cut a big tree down to the row and toggle.
    let mut rng = Rng::new(3);
    let specs = loop {
        let specs = generate(&mut rng);
        if planted(&specs) && specs.len() > 10 {
            break specs;
        }
    };
    let before = specs.len();
    let shrunk = ddmin(specs, planted);
    assert!(planted(&shrunk));
    // 1-minimal: dropping any one remaining node loses the failure.
    for skip in 0..shrunk.len() {
        let mut fewer = shrunk.clone();
        fewer.remove(skip);
        assert!(!planted(&fewer), "{shrunk:#?}");
    }
    assert!(shrunk.len() < before);
}

fn planted(specs: &[Spec]) -> bool {
    let tree = Tree::build(specs);
    tree.shapes.iter().any(|(key, shape)| {
        matches!(shape, Shape::Stack { row: true, .. })
            && tree.children[key].iter().any(|child| {
                matches!(
                    tree.shapes[child],
                    Shape::Leaf {
                        natural: Natural::Toggle,
                        ..
                    }
                )
            })
    })
}

/// One change to a generated tree for the memo test: a node's shape
/// replaced, a leaf inserted, a node moved among its siblings, or a node
/// and its subtree removed. Returns the node whose own item changed.
fn mutate(rng: &mut Rng, specs: &mut Vec<Spec>, next: &mut Key) -> Key {
    let index = rng.index(specs.len());
    let key = specs[index].key;
    let parent = specs[index].parent;
    let holds = matches!(
        specs[index].shape,
        Shape::Stack { .. } | Shape::DropTarget { .. }
    );
    match rng.below(10) {
        // A new leaf, first or after the node's last descendant.
        0 if holds => {
            let first = rng.chance(50);
            let at = if first {
                index + 1
            } else {
                subtree_end(specs, index)
            };
            let new = *next;
            *next += 1;
            specs.insert(
                at,
                Spec {
                    key: new,
                    parent: Some(key),
                    shape: leaf(rng),
                },
            );
            return key;
        }
        // Move the node's subtree before its parent's first child.
        1 if parent.is_some() => {
            let parent = parent.unwrap();
            let parent_index = specs.iter().position(|spec| spec.key == parent).unwrap();
            let end = subtree_end(specs, index);
            let moved: Vec<Spec> = specs.drain(index..end).collect();
            for (offset, spec) in moved.into_iter().enumerate() {
                specs.insert(parent_index + 1 + offset, spec);
            }
            return parent;
        }
        // A caption of the same shape, as a counter that ticks over does.
        2..=4 => {
            if let Shape::Leaf { caption, .. } = &mut specs[index].shape {
                *caption = caption
                    .chars()
                    .map(|c| if c.is_whitespace() { c } else { 'o' })
                    .collect();
                return key;
            }
        }
        _ => {}
    }
    match &mut specs[index].shape {
        Shape::Leaf { .. } => specs[index].shape = leaf(rng),
        Shape::Stack {
            padding,
            spacing,
            align,
            justify,
            ..
        } => {
            *padding = rand_edges(rng, 16);
            *spacing = rng.range(0, 12);
            *align = self::align(rng);
            *justify = self::justify(rng);
        }
        Shape::Panel { padding, width, .. } => {
            *padding = rand_edges(rng, 24);
            *width = if rng.chance(30) {
                SizeSpec::Fill
            } else {
                SizeSpec::Natural
            };
        }
        _ if index > 0 => {
            let end = subtree_end(specs, index);
            specs.drain(index..end);
            return parent.unwrap();
        }
        _ => {}
    }
    key
}

/// The index just past the subtree of `specs[index]`, which preorder keeps
/// contiguous.
fn subtree_end(specs: &[Spec], index: usize) -> usize {
    let mut inside = vec![specs[index].key];
    let mut end = index + 1;
    while end < specs.len()
        && specs[end]
            .parent
            .is_some_and(|parent| inside.contains(&parent))
    {
        inside.push(specs[end].key);
        end += 1;
    }
    end
}

/// Apply a layout's changes to `native`, a model of the controls in their
/// sibling order: each control moves to its placement, right after the
/// control its change names. Then drop the controls the layout no longer
/// places, as a removed node's window is destroyed.
fn apply(
    native: &mut Vec<Placement>,
    changes: &[Change],
    live: &[Placement],
) -> Result<(), String> {
    for change in changes {
        native.retain(|placed| placed.key != change.placement.key);
        let at = match change.after {
            None => 0,
            Some(after) => {
                1 + native
                    .iter()
                    .position(|placed| placed.key == after)
                    .ok_or_else(|| format!("{change:?} follows a control not placed"))?
            }
        };
        native.insert(at, change.placement);
    }
    native.retain(|placed| live.iter().any(|live| live.key == placed.key));
    Ok(())
}

// The memo a sync keeps across arranges must give exactly a fresh
// layout's placements once the changed node and its ancestors are
// invalidated, at the same width or a new one, as Surface::arrange relies
// on after an incremental sync. Its changes, applied in order to the
// controls the last layout left, must leave them in exactly the fresh
// layout's order and places.
#[test]
fn resumed_memo_matches_a_fresh_layout() {
    let seed = rng::seed() ^ 0x3e30;
    let mut rng = Rng::new(seed);
    let (mut skipped, mut visits, mut fresh_visits) = (0u64, 0u64, 0u64);
    for iteration in 0..rng::iterations(2000) / 4 {
        let (mut specs, case) = case(&mut rng);
        let mut next = specs.iter().map(|spec| spec.key).max().unwrap_or(0) + 1;
        let mut memo = Memo::default();
        let mut native = Vec::new();
        let mut width = case.width;
        // Some cases invalidate every ancestor as changed in itself, the
        // way a full re-placement treats them.
        let coarse = rng.chance(15);
        for step in 0..8 {
            let tree = Tree::build(&specs);
            let Some(root) = tree.root else { break };
            let mut fake = Fake::default();
            let mut changes = Vec::new();
            let (size, work) = crate::work::measure(|| {
                let mut layout =
                    Layout::resume(&tree, &mut fake, case.dpi, std::mem::take(&mut memo));
                let size = layout.place_changes(root, width, &mut changes);
                memo = layout.into_memo();
                size
            });
            let (fresh_size, fresh, _, _) = optimised(&tree, Case { width, ..case });
            let all = memo.placements(&tree, root);
            let context = format!(
                "iteration {iteration} step {step} (ROC_HOST_SEED={:#x})",
                seed ^ 0x3e30
            );
            assert_eq!(
                (size, &all),
                (fresh_size, &fresh),
                "{context}: a resumed memo placed differently",
            );
            let before: Vec<Key> = native.iter().map(|placed: &Placement| placed.key).collect();
            if let Err(problem) = apply(&mut native, &changes, &fresh) {
                let keys: Vec<(Key, Option<Key>)> = changes
                    .iter()
                    .map(|change| (change.placement.key, change.after))
                    .collect();
                let order: Vec<Key> = fresh.iter().map(|placed| placed.key).collect();
                panic!(
                    "{context}: {problem}\n  controls before {before:?}\n  changes {keys:?}\n  fresh {order:?}\n  specs {specs:#?}"
                );
            }
            assert_eq!(
                native, fresh,
                "{context}: the changes {changes:#?} left the controls out of order or place",
            );
            if step > 0 {
                visits += work.get(crate::work::Op::LayoutVisit);
                skipped += (native.len() - changes.len().min(native.len())) as u64;
            } else {
                fresh_visits += work.get(crate::work::Op::LayoutVisit);
            }
            // Change one or a few nodes and invalidate each and its ancestors.
            for _ in 0..1 + rng.below(3) {
                let parents: BTreeMap<Key, Option<Key>> =
                    specs.iter().map(|spec| (spec.key, spec.parent)).collect();
                let changed = mutate(&mut rng, &mut specs, &mut next);
                memo.invalidate(changed);
                let mut child = changed;
                while let Some(&Some(parent)) = parents.get(&child) {
                    if coarse {
                        memo.invalidate(parent);
                    } else {
                        memo.invalidate_above(parent, child);
                    }
                    child = parent;
                }
                let live: Vec<Key> = specs.iter().map(|spec| spec.key).collect();
                memo.retain(|key| live.contains(&key));
            }
            if rng.chance(20) {
                width = (width + rng.range(-40, 40)).max(1);
            }
        }
    }
    if std::env::var_os("ROC_HOST_TEST_REPORT").is_some() {
        eprintln!(
            "resumed memo: {visits} layout visits after a change, {fresh_visits} for fresh layouts, {skipped} placements kept, {} layouts placed only their changed leaves",
            SETTLED.with(std::cell::Cell::get)
        );
    }
}

// A block of zero-height controls that moves in tab order keeps every
// placement, so only its place after its new predecessor changes. Every
// control in it must still be listed, or only the first would move.
#[test]
fn a_moved_block_of_zero_height_controls_relinks_every_control() {
    let column = |key, parent| Spec {
        key,
        parent,
        shape: Shape::Stack {
            row: false,
            padding: Edges::uniform(0),
            spacing: 0,
            stack_below: 0,
            align: Align::Start,
            justify: Justify::Start,
        },
    };
    let steady = |key, parent| Spec {
        key,
        parent: Some(parent),
        shape: Shape::Leaf {
            natural: Natural::Progress {
                steady: true,
                height: 0,
            },
            caption: String::new(),
            label: None,
            detail: Detail::None,
            civil: None,
            flex: false,
            font: Font(1),
        },
    };
    // Two blocks of two swap places.
    let before = vec![
        column(0, None),
        column(1, Some(0)),
        steady(2, 1),
        steady(3, 1),
        column(4, Some(0)),
        steady(5, 4),
        steady(6, 4),
    ];
    let after = vec![
        column(0, None),
        column(4, Some(0)),
        steady(5, 4),
        steady(6, 4),
        column(1, Some(0)),
        steady(2, 1),
        steady(3, 1),
    ];
    let mut memo = Memo::default();
    let mut native = Vec::new();
    for (step, specs) in [before, after].iter().enumerate() {
        let tree = Tree::build(specs);
        let mut fake = Fake::default();
        let mut changes = Vec::new();
        let mut layout = Layout::resume(&tree, &mut fake, 96, std::mem::take(&mut memo));
        layout.place_changes(0, 300, &mut changes);
        memo = layout.into_memo();
        let (_, fresh, _, _) = optimised(
            &tree,
            Case {
                width: 300,
                dpi: 96,
            },
        );
        apply(&mut native, &changes, &fresh).unwrap();
        assert_eq!(native, fresh, "step {step}: {changes:#?}");
        memo.invalidate(0);
    }
}

#[test]
fn row_align_positions_children_and_stretches_panels() {
    let fixed = |key, parent, w, h| Spec {
        key,
        parent: Some(parent),
        shape: Shape::Leaf {
            natural: Natural::Fixed {
                width: Some(w),
                height: h,
            },
            caption: String::new(),
            label: None,
            detail: Detail::None,
            civil: None,
            flex: false,
            font: Font(1),
        },
    };
    for (align, expected_y, expected_panel_h) in [
        (Align::Start, 0, 20),
        (Align::Center, 30, 20),
        (Align::End, 60, 20),
        (Align::Stretch, 0, 80),
    ] {
        let specs = vec![
            Spec {
                key: 0,
                parent: None,
                shape: Shape::Stack {
                    row: true,
                    padding: Edges::uniform(0),
                    spacing: 8,
                    stack_below: 0,
                    align,
                    justify: Justify::Start,
                },
            },
            fixed(1, 0, 50, 80),
            Spec {
                key: 2,
                parent: Some(0),
                shape: Shape::Panel {
                    padding: Edges::uniform(0),
                    width: SizeSpec::Natural,
                    min_width: 0,
                    max_width: 0,
                    height: SizeSpec::Natural,
                    min_height: 0,
                },
            },
            fixed(3, 2, 40, 20),
        ];
        let tree = Tree::build(&specs);
        let (_, placements, _, _) = optimised(
            &tree,
            Case {
                width: 300,
                dpi: 96,
            },
        );
        let tall = placements.iter().find(|p| p.key == 1).unwrap();
        let panel = placements.iter().find(|p| p.key == 2).unwrap();
        assert_eq!(tall.y, 0, "{align:?}");
        assert_eq!(panel.y, expected_y, "{align:?}");
        assert_eq!(panel.height, expected_panel_h, "{align:?}");
    }
}

#[test]
fn column_align_positions_and_stretches_children() {
    let button = |key, parent| Spec {
        key,
        parent: Some(parent),
        shape: Shape::Leaf {
            natural: Natural::Button { icon: 0 },
            caption: "OK".into(),
            label: None,
            detail: Detail::None,
            civil: None,
            flex: false,
            font: Font(1),
        },
    };
    for (align, expected_x, expected_w) in [
        (Align::Start, 10, 80),
        (Align::Center, 110, 80),
        (Align::End, 210, 80),
        (Align::Stretch, 10, 280),
    ] {
        let specs = vec![
            Spec {
                key: 0,
                parent: None,
                shape: Shape::Stack {
                    row: false,
                    padding: Edges::uniform(10),
                    spacing: 8,
                    stack_below: 0,
                    align,
                    justify: Justify::Start,
                },
            },
            button(1, 0),
        ];
        let tree = Tree::build(&specs);
        let (_, placements, _, _) = optimised(
            &tree,
            Case {
                width: 300,
                dpi: 96,
            },
        );
        let b = placements.iter().find(|p| p.key == 1).unwrap();
        assert_eq!((b.x, b.width), (expected_x, expected_w), "{align:?}");
    }
}

// A row's container child that fills whatever width it gets, such as a
// column of texts beside an icon or a row around a stretched field, used
// to reserve the row's whole width, so the row always stacked as a
// column, even with `stack_below` 0 and plenty of room. It now shares the
// leftover width like a flex control, and the row stacks only when that
// leftover would be narrower than a flex control's minimum.
#[test]
fn a_row_keeps_a_filling_container_beside_its_siblings() {
    let stack = |key, parent, row| Spec {
        key,
        parent,
        shape: Shape::Stack {
            row,
            padding: Edges::uniform(0),
            spacing: 8,
            stack_below: 0,
            align: Align::Start,
            justify: Justify::Start,
        },
    };
    let leaf = |key, parent, natural, caption: &str, flex| Spec {
        key,
        parent: Some(parent),
        shape: Shape::Leaf {
            natural,
            caption: caption.into(),
            label: None,
            detail: Detail::None,
            civil: None,
            flex,
            font: Font(1),
        },
    };
    let text = Natural::Text { ellipsize: false };
    let titles = vec![
        stack(0, None, true),
        leaf(1, 0, text, "Name", false),
        stack(2, Some(0), false),
        leaf(3, 2, text, "Title", false),
        leaf(4, 2, text, "Subtitle", false),
    ];
    let field = vec![
        stack(0, None, true),
        leaf(1, 0, text, "Name", false),
        stack(2, Some(0), true),
        leaf(3, 2, Natural::Field, "", true),
        leaf(4, 2, Natural::Button { icon: 0 }, "Browse", false),
    ];
    // "Name" is 24 pixels wide in the fixed-pitch font, then 8 of spacing.
    for (specs, last_right) in [(titles, 600), (field, 600)] {
        let tree = Tree::build(&specs);
        let case = Case {
            width: 600,
            dpi: 96,
        };
        let (_, placements, frames, _) = optimised(&tree, case);
        let mode = |key| frames.iter().find(|f| f.key == key).unwrap().mode;
        assert_eq!(mode(0), Mode::Row, "{placements:?}");
        let at = |key| placements.iter().find(|p| p.key == key).unwrap();
        assert_eq!((at(1).x, at(1).y), (0, 0));
        assert_eq!((at(3).x, at(3).y), (32, 0), "{placements:?}");
        assert_eq!(at(4).x + at(4).width, last_right, "{placements:?}");
        check(&tree, case).unwrap();
        // Too narrow for "Name" beside a 44-pixel share, it still stacks.
        let narrow = Case { width: 60, dpi: 96 };
        let (_, _, frames, _) = optimised(&tree, narrow);
        let mode = |key| frames.iter().find(|f| f.key == key).unwrap().mode;
        assert_eq!(mode(0), Mode::Column);
        check(&tree, narrow).unwrap();
    }
}

// A column whose flex child grows into the available height was first
// measured without one, and that measurement claimed its height held at
// any available height. Measured again inside a split pane's row, the
// stale height came back, so the row was sized for 48 pixels while the
// column placed itself at 142 and spilled out of it.
#[test]
fn a_measurement_without_an_available_height_does_not_answer_for_one() {
    let stack = |key, parent, row, padding, spacing, align, justify| Spec {
        key,
        parent,
        shape: Shape::Stack {
            row,
            padding,
            spacing,
            stack_below: 0,
            align,
            justify,
        },
    };
    let specs = vec![
        stack(
            0,
            None,
            false,
            Edges::uniform(6),
            1,
            Align::End,
            Justify::Center,
        ),
        Spec {
            key: 1,
            parent: Some(0),
            shape: Shape::SplitPane {
                vertical: true,
                primary_dip: 161,
                min_primary: 62,
                min_secondary: 95,
                height: SizeSpec::Natural,
            },
        },
        stack(
            2,
            Some(1),
            true,
            Edges::uniform(1),
            6,
            Align::End,
            Justify::End,
        ),
        stack(
            3,
            Some(1),
            true,
            Edges {
                top: 11,
                right: 9,
                bottom: 11,
                left: 2,
            },
            9,
            Align::Center,
            Justify::Start,
        ),
        stack(
            4,
            Some(3),
            true,
            Edges::uniform(1),
            10,
            Align::Center,
            Justify::Center,
        ),
        stack(
            5,
            Some(4),
            false,
            Edges::uniform(12),
            6,
            Align::Center,
            Justify::SpaceBetween,
        ),
        Spec {
            key: 6,
            parent: Some(5),
            shape: Shape::Flex { weight: 3 },
        },
    ];
    let tree = Tree::build(&specs);
    let case = Case {
        width: 1419,
        dpi: 192,
    };
    check(&tree, case).unwrap();
    let (_, _, frames, _) = optimised(&tree, case);
    let frame = |key| frames.iter().find(|f| f.key == key).unwrap();
    let (row, column) = (frame(4), frame(5));
    assert_eq!(
        row.size.3,
        column.size.3 + row.padding.vertical(),
        "{row:?} {column:?}"
    );
}

// A flex wrapper stretched across a column took exactly the column's
// width, even when its child was wider: here a column whose padding alone
// is wider than the 3 pixels it gets. Measuring ignores stretching and so
// reported the overflow, while placing hid it, so `measure_root` and
// `place_root` disagreed, and a wrap measuring the column laid out its
// lines for the wrong width. Stretching now widens but never narrows.
#[test]
fn a_stretched_flex_keeps_its_overflowing_childs_width() {
    let stack = |key, parent, padding, align, justify| Spec {
        key,
        parent,
        shape: Shape::Stack {
            row: false,
            padding,
            spacing: 2,
            stack_below: 0,
            align,
            justify,
        },
    };
    let padding = Edges {
        top: 15,
        right: 1,
        bottom: 14,
        left: 13,
    };
    let specs = vec![
        stack(0, None, padding, Align::Stretch, Justify::Start),
        Spec {
            key: 1,
            parent: Some(0),
            shape: Shape::Flex { weight: 2 },
        },
        stack(
            2,
            Some(1),
            Edges::uniform(12),
            Align::Center,
            Justify::SpaceBetween,
        ),
    ];
    let tree = Tree::build(&specs);
    let case = Case {
        width: 28,
        dpi: 168,
    };
    check(&tree, case).unwrap();
    // The inner column's padding is 21 + 21 pixels at 168 DPI, and the
    // outer column's 23 + 2.
    let (size, _, _, _) = optimised(&tree, case);
    assert_eq!(size.0, 42 + 25);
    let measured = Layout::new(&tree, &mut Fake::default(), case.dpi).measure_root(0, case.width);
    assert_eq!(measured, size);
}

// A control narrower than its column used to wrap its label at the
// column's width, but the window positions the label at the control's
// width, so a long label got too few lines and was clipped.
#[test]
fn a_label_wraps_at_its_controls_width() {
    let label = "Choose the folder where exported reports are saved";
    let specs = vec![
        Spec {
            key: 0,
            parent: None,
            shape: Shape::Stack {
                row: false,
                padding: Edges::uniform(10),
                spacing: 8,
                stack_below: 0,
                align: Align::Start,
                justify: Justify::Start,
            },
        },
        Spec {
            key: 1,
            parent: Some(0),
            shape: Shape::Leaf {
                natural: Natural::Button { icon: 0 },
                caption: "Go".into(),
                label: Some(label.into()),
                detail: Detail::None,
                civil: None,
                flex: false,
                font: Font(1),
            },
        },
    ];
    let tree = Tree::build(&specs);
    let case = Case {
        width: 400,
        dpi: 96,
    };
    let (_, placements, _, _) = optimised(&tree, case);
    let button = placements.iter().find(|p| p.key == 1).unwrap();
    // The button keeps its natural width, far narrower than the column.
    assert_eq!(button.width, 80);
    let mut fake = Fake::default();
    let id = TextId::new(1, Slot::Label);
    let lines = |fake: &mut Fake, width| fake.wrap_height(id, Font(1), label, width) / 14;
    assert_eq!((lines(&mut fake, 380), lines(&mut fake, 80)), (1, 5));
    assert_eq!(button.label_height, 5 * 14 + 3, "{button:?}");
    labels_fit(&tree, case, &placements).unwrap();
    check(&tree, case).unwrap();
}

#[test]
fn spacer_pushes_trailing_item_right_without_premature_wrap() {
    let fixed = |key, parent, w| Spec {
        key,
        parent: Some(parent),
        shape: Shape::Leaf {
            natural: Natural::Fixed {
                width: Some(w),
                height: 20,
            },
            caption: String::new(),
            label: None,
            detail: Detail::None,
            civil: None,
            flex: false,
            font: Font(1),
        },
    };
    let specs = vec![
        Spec {
            key: 0,
            parent: None,
            shape: Shape::Stack {
                row: true,
                padding: Edges::uniform(0),
                spacing: 8,
                stack_below: 0,
                align: Align::Start,
                justify: Justify::Start,
            },
        },
        fixed(1, 0, 80),
        Spec {
            key: 2,
            parent: Some(0),
            shape: Shape::Spacer,
        },
        fixed(3, 0, 80),
    ];
    let tree = Tree::build(&specs);
    // Wide row: trailing item flushes to right edge (300 - 80 = 220).
    let (size, placements, _, _) = optimised(
        &tree,
        Case {
            width: 300,
            dpi: 96,
        },
    );
    assert_eq!(size, (300, 20));
    assert_eq!(placements.len(), 2);
    assert_eq!(placements[0].x, 0);
    assert_eq!(placements[1].x, 220);
    assert_eq!(placements[1].y, 0);

    // Tight row (80 + 8 + 0 + 8 + 80 = 176): spacer collapses to 0 and row stays horizontal!
    let (tight_size, tight, _, _) = optimised(
        &tree,
        Case {
            width: 176,
            dpi: 96,
        },
    );
    assert_eq!(tight_size, (176, 20));
    assert_eq!(tight[0].x, 0);
    assert_eq!(tight[1].x, 96);
    assert_eq!(tight[1].y, 0);
}

#[test]
fn fill_width_shader_fills_column_and_flex_row() {
    let shader = |key, parent, flex| Spec {
        key,
        parent: Some(parent),
        shape: Shape::Leaf {
            natural: Natural::Fixed {
                width: None,
                height: 40,
            },
            caption: String::new(),
            label: None,
            detail: Detail::None,
            civil: None,
            flex,
            font: Font(1),
        },
    };
    // In a column, Fill shader expands to inner width.
    let col = vec![
        Spec {
            key: 0,
            parent: None,
            shape: Shape::Stack {
                row: false,
                padding: Edges::uniform(12),
                spacing: 0,
                stack_below: 0,
                align: Align::Start,
                justify: Justify::Start,
            },
        },
        shader(1, 0, true),
    ];
    let (_, placements, _, _) = optimised(
        &Tree::build(&col),
        Case {
            width: 400,
            dpi: 96,
        },
    );
    assert_eq!((placements[0].width, placements[0].height), (376, 40));

    // In a row alongside an 80px fixed control, Fill shader absorbs remaining space.
    let row = vec![
        Spec {
            key: 0,
            parent: None,
            shape: Shape::Stack {
                row: true,
                padding: Edges::uniform(0),
                spacing: 8,
                stack_below: 0,
                align: Align::Start,
                justify: Justify::Start,
            },
        },
        shader(1, 0, true),
        Spec {
            key: 2,
            parent: Some(0),
            shape: Shape::Leaf {
                natural: Natural::Fixed {
                    width: Some(80),
                    height: 20,
                },
                caption: String::new(),
                label: None,
                detail: Detail::None,
                civil: None,
                flex: false,
                font: Font(1),
            },
        },
    ];
    let (_, placements, _, _) = optimised(
        &Tree::build(&row),
        Case {
            width: 300,
            dpi: 96,
        },
    );
    assert_eq!((placements[0].width, placements[0].height), (212, 40));
    assert_eq!(placements[1].x, 220);
}

#[test]
fn asymmetric_padding_parses_scales_and_offsets_children() {
    assert_eq!(Edges::parse(None, 12), Edges::uniform(12));
    assert_eq!(Edges::parse(Some("16"), 0), Edges::uniform(16));
    assert_eq!(
        Edges::parse(Some("8,20"), 0),
        Edges {
            top: 8,
            right: 20,
            bottom: 8,
            left: 20,
        }
    );
    assert_eq!(
        Edges::parse(Some("4,8,12,16"), 0),
        Edges {
            top: 4,
            right: 8,
            bottom: 12,
            left: 16,
        }
    );
    assert_eq!(
        Edges::parse(Some("99999,-5,10,0"), 0),
        Edges {
            top: 4096,
            right: 0,
            bottom: 10,
            left: 0,
        }
    );
    let specs = vec![
        Spec {
            key: 0,
            parent: None,
            shape: Shape::Panel {
                padding: Edges {
                    top: 6,
                    right: 14,
                    bottom: 10,
                    left: 20,
                },
                width: SizeSpec::Natural,
                min_width: 0,
                max_width: 0,
                height: SizeSpec::Natural,
                min_height: 0,
            },
        },
        Spec {
            key: 1,
            parent: Some(0),
            shape: Shape::Leaf {
                natural: Natural::Fixed {
                    width: Some(100),
                    height: 30,
                },
                caption: String::new(),
                label: None,
                detail: Detail::None,
                civil: None,
                flex: false,
                font: Font(1),
            },
        },
    ];
    let tree = Tree::build(&specs);
    let (size, placements, _, _) = optimised(
        &tree,
        Case {
            width: 400,
            dpi: 96,
        },
    );
    assert_eq!(size, (134, 46));
    let child = placements.iter().find(|p| p.key == 1).unwrap();
    let panel = placements.iter().find(|p| p.key == 0).unwrap();
    assert_eq!(
        (child.x, child.y, child.width, child.height),
        (20, 6, 100, 30)
    );
    assert_eq!(
        (panel.x, panel.y, panel.width, panel.height),
        (0, 0, 134, 46)
    );
}

#[test]
fn stack_justify_distributes_leftover_space_in_rows_and_columns() {
    let fixed = |key, parent, w, h| Spec {
        key,
        parent: Some(parent),
        shape: Shape::Leaf {
            natural: Natural::Fixed {
                width: Some(w),
                height: h,
            },
            caption: String::new(),
            label: None,
            detail: Detail::None,
            civil: None,
            flex: false,
            font: Font(1),
        },
    };
    // Row justify: two 60px boxes, spacing 10, inside 300px => leftover = 170.
    for (justify, expected_x0, expected_x1) in [
        (Justify::Start, 0, 70),
        (Justify::Center, 85, 155),
        (Justify::End, 170, 240),
        (Justify::SpaceBetween, 0, 240),
    ] {
        let specs = vec![
            Spec {
                key: 0,
                parent: None,
                shape: Shape::Stack {
                    row: true,
                    padding: Edges::uniform(0),
                    spacing: 10,
                    stack_below: 0,
                    align: Align::Start,
                    justify,
                },
            },
            fixed(1, 0, 60, 20),
            fixed(2, 0, 60, 20),
        ];
        let tree = Tree::build(&specs);
        let (_, placements, _, _) = optimised(
            &tree,
            Case {
                width: 300,
                dpi: 96,
            },
        );
        assert_eq!(
            (placements[0].x, placements[1].x),
            (expected_x0, expected_x1),
            "{justify:?}"
        );
    }

    // Column justify with viewport height 200: two 30px boxes, spacing 10 => leftover = 130.
    for (justify, expected_y0, expected_y1) in [
        (Justify::Start, 0, 40),
        (Justify::Center, 65, 105),
        (Justify::End, 130, 170),
        (Justify::SpaceBetween, 0, 170),
    ] {
        let specs = vec![
            Spec {
                key: 0,
                parent: None,
                shape: Shape::Stack {
                    row: false,
                    padding: Edges::uniform(0),
                    spacing: 10,
                    stack_below: 0,
                    align: Align::Start,
                    justify,
                },
            },
            fixed(1, 0, 60, 30),
            fixed(2, 0, 60, 30),
        ];
        let tree = Tree::build(&specs);
        let mut placements = Vec::new();
        let size = Layout::new(&tree, &mut Fake::default(), 96).place_root_in(
            0,
            300,
            Some(200),
            &mut placements,
        );
        let (ref_size, ref_placements) =
            reference::layout_in(&tree, &mut Fake::default(), 96, 0, 300, Some(200));
        assert_eq!(
            (size, &placements),
            (ref_size, &ref_placements),
            "{justify:?}"
        );
        assert_eq!(
            (placements[0].y, placements[1].y),
            (expected_y0, expected_y1),
            "{justify:?}"
        );
    }
}

#[test]
fn weighted_flex_splits_rows_and_columns_proportionally() {
    let panel = |key, parent| Spec {
        key,
        parent: Some(parent),
        shape: Shape::Panel {
            padding: Edges::uniform(0),
            width: SizeSpec::Natural,
            min_width: 0,
            max_width: 0,
            height: SizeSpec::Natural,
            min_height: 0,
        },
    };
    // 2:1 columns inside 608px row (spacing 8 => 600px leftover => 400px + 200px).
    let specs = vec![
        Spec {
            key: 0,
            parent: None,
            shape: Shape::Stack {
                row: true,
                padding: Edges::uniform(0),
                spacing: 8,
                stack_below: 0,
                align: Align::Start,
                justify: Justify::Start,
            },
        },
        Spec {
            key: 1,
            parent: Some(0),
            shape: Shape::Flex { weight: 2 },
        },
        panel(2, 1),
        Spec {
            key: 3,
            parent: Some(0),
            shape: Shape::Flex { weight: 1 },
        },
        panel(4, 3),
    ];
    let tree = Tree::build(&specs);
    let (_, placements, _, _) = optimised(
        &tree,
        Case {
            width: 608,
            dpi: 96,
        },
    );
    let left = placements.iter().find(|p| p.key == 2).unwrap();
    let right = placements.iter().find(|p| p.key == 4).unwrap();
    assert_eq!((left.x, left.width), (0, 400));
    assert_eq!((right.x, right.width), (408, 200));
}

#[test]
fn divider_horizontal_fills_width_and_vertical_stretches_to_row_height() {
    let specs = vec![
        Spec {
            key: 0,
            parent: None,
            shape: Shape::Stack {
                row: false,
                padding: Edges::uniform(0),
                spacing: 8,
                stack_below: 0,
                align: Align::Start,
                justify: Justify::Start,
            },
        },
        Spec {
            key: 1,
            parent: Some(0),
            shape: Shape::Leaf {
                natural: Natural::Divider { vertical: false },
                caption: String::new(),
                label: None,
                detail: Detail::None,
                civil: None,
                flex: false,
                font: Font(1),
            },
        },
        Spec {
            key: 2,
            parent: Some(0),
            shape: Shape::Stack {
                row: true,
                padding: Edges::uniform(0),
                spacing: 8,
                stack_below: 0,
                align: Align::Start,
                justify: Justify::Start,
            },
        },
        Spec {
            key: 3,
            parent: Some(2),
            shape: Shape::Leaf {
                natural: Natural::Fixed {
                    width: Some(60),
                    height: 44,
                },
                caption: String::new(),
                label: None,
                detail: Detail::None,
                civil: None,
                flex: false,
                font: Font(1),
            },
        },
        Spec {
            key: 4,
            parent: Some(2),
            shape: Shape::Leaf {
                natural: Natural::Divider { vertical: true },
                caption: String::new(),
                label: None,
                detail: Detail::None,
                civil: None,
                flex: false,
                font: Font(1),
            },
        },
        Spec {
            key: 5,
            parent: Some(2),
            shape: Shape::Leaf {
                natural: Natural::Fixed {
                    width: Some(60),
                    height: 20,
                },
                caption: String::new(),
                label: None,
                detail: Detail::None,
                civil: None,
                flex: false,
                font: Font(1),
            },
        },
    ];
    let tree = Tree::build(&specs);
    let (_, placements, _, _) = optimised(
        &tree,
        Case {
            width: 300,
            dpi: 96,
        },
    );
    let hdiv = placements.iter().find(|p| p.key == 1).unwrap();
    let vdiv = placements.iter().find(|p| p.key == 4).unwrap();
    assert_eq!((hdiv.width, hdiv.height), (300, 1));
    assert_eq!((vdiv.width, vdiv.height), (1, 44));
}

#[test]
fn wrap_flows_items_across_lines_and_matches_reference() {
    let chip = |key, parent, w, h| Spec {
        key,
        parent: Some(parent),
        shape: Shape::Leaf {
            natural: Natural::Fixed {
                width: Some(w),
                height: h,
            },
            caption: String::new(),
            label: None,
            detail: Detail::None,
            civil: None,
            flex: false,
            font: Font(1),
        },
    };
    let specs = vec![
        Spec {
            key: 0,
            parent: None,
            shape: Shape::Wrap {
                padding: Edges {
                    top: 4,
                    right: 8,
                    bottom: 4,
                    left: 8,
                },
                spacing_x: 10,
                spacing_y: 6,
            },
        },
        chip(1, 0, 80, 24),
        chip(2, 0, 90, 24),
        chip(3, 0, 70, 30),
        chip(4, 0, 50, 24),
    ];
    let tree = Tree::build(&specs);
    // Inner width = 200 - 16 = 184: line 1 holds 80 + 10 + 90 = 180; line 2 holds 70 + 10 + 50 = 130.
    let (size, placements, _, _) = optimised(
        &tree,
        Case {
            width: 200,
            dpi: 96,
        },
    );
    let (ref_size, ref_p) = reference::layout(&tree, &mut Fake::default(), 96, 0, 200);
    assert_eq!((size, &placements), (ref_size, &ref_p));
    assert_eq!((placements[0].x, placements[0].y), (8, 4));
    assert_eq!((placements[1].x, placements[1].y), (98, 4));
    assert_eq!((placements[2].x, placements[2].y), (8, 34));
    assert_eq!((placements[3].x, placements[3].y), (88, 34));
    assert_eq!(size, (196, 68));
}

// Padding and gaps are fixed, as in XAML and CSS: a wrap or grid given
// less width than its padding, or a grid less than its gaps and a pixel
// per track, overflows its slot by the difference, and the overflow is
// part of the content size the window scrolls by. Wraps and grids kept no
// frames, so the containment check could not tell such a container from
// a broken one and failed on whatever ancestor the overflow reached.
#[test]
fn a_wrap_or_grid_narrower_than_its_padding_and_gaps_overflows() {
    let row = Spec {
        key: 0,
        parent: None,
        shape: Shape::Stack {
            row: true,
            padding: Edges::uniform(1),
            spacing: 5,
            stack_below: 0,
            align: Align::Center,
            justify: Justify::End,
        },
    };
    let wrap = Spec {
        key: 1,
        parent: Some(0),
        shape: Shape::Wrap {
            padding: Edges {
                top: 8,
                right: 5,
                bottom: 7,
                left: 1,
            },
            spacing_x: 1,
            spacing_y: 7,
        },
    };
    // At 120 DPI the row's padding is 1 + 1 pixels and the wrap's 1 + 6,
    // one more than the 6 pixels the row has inside.
    let tree = Tree::build(&[row.clone(), wrap]);
    let case = Case { width: 8, dpi: 120 };
    assert!(!check(&tree, case).unwrap().contained);
    assert_eq!(optimised(&tree, case).0.0, 9);

    let column = Spec {
        key: 0,
        parent: None,
        shape: Shape::Stack {
            row: false,
            padding: Edges::uniform(0),
            spacing: 0,
            stack_below: 0,
            align: Align::Start,
            justify: Justify::Start,
        },
    };
    let grid = Spec {
        key: 1,
        parent: Some(0),
        shape: Shape::Grid {
            columns: GridColumns::Fixed(4),
            column_gap: 16,
            row_gap: 0,
            padding: Edges::uniform(0),
        },
    };
    let cell = |key| Spec {
        key,
        parent: Some(1),
        shape: Shape::Leaf {
            natural: Natural::Fixed {
                width: None,
                height: 20,
            },
            caption: String::new(),
            label: None,
            detail: Detail::None,
            civil: None,
            flex: true,
            font: Font(1),
        },
    };
    let tree = Tree::build(&[column, grid, cell(2), cell(3), cell(4), cell(5)]);
    // Three 16-pixel gaps and four 1-pixel tracks need 52 pixels.
    let narrow = Case { width: 40, dpi: 96 };
    assert!(!check(&tree, narrow).unwrap().contained);
    let (size, placements, _, _) = optimised(&tree, narrow);
    assert_eq!(size.0, 52);
    let right = placements.iter().map(|p| p.x + p.width).max().unwrap();
    assert_eq!(right, 52, "{placements:?}");
    // With room for the gaps, the grid fits and its cells stay inside it.
    let wide = Case { width: 61, dpi: 96 };
    assert!(check(&tree, wide).unwrap().contained);
    assert_eq!(optimised(&tree, wide).0.0, 61);
}

#[test]
fn grid_auto_fill_and_fixed_columns_equalize_tracks_and_row_heights() {
    let card = |key, parent, h| Spec {
        key,
        parent: Some(parent),
        shape: Shape::Panel {
            padding: Edges::uniform(0),
            width: SizeSpec::Natural,
            min_width: 0,
            max_width: 0,
            height: SizeSpec::Fixed(h),
            min_height: 0,
        },
    };
    let specs = vec![
        Spec {
            key: 0,
            parent: None,
            shape: Shape::Grid {
                columns: GridColumns::AutoFill { min_width: 150 },
                column_gap: 10,
                row_gap: 12,
                padding: Edges::uniform(0),
            },
        },
        card(1, 0, 40),
        card(2, 0, 70),
        card(3, 0, 50),
        card(4, 0, 30),
    ];
    let tree = Tree::build(&specs);
    // Width 470, min_width 150, gap 10 => (470 + 10) / (150 + 10) = 3 columns, each 150px.
    let (size, placements, _, _) = optimised(
        &tree,
        Case {
            width: 470,
            dpi: 96,
        },
    );
    let (ref_size, ref_p) = reference::layout(&tree, &mut Fake::default(), 96, 0, 470);
    assert_eq!((size, &placements), (ref_size, &ref_p));
    assert_eq!(
        (
            placements[0].x,
            placements[0].y,
            placements[0].width,
            placements[0].height
        ),
        (0, 0, 150, 70)
    );
    assert_eq!(
        (
            placements[1].x,
            placements[1].y,
            placements[1].width,
            placements[1].height
        ),
        (160, 0, 150, 70)
    );
    assert_eq!(
        (
            placements[2].x,
            placements[2].y,
            placements[2].width,
            placements[2].height
        ),
        (320, 0, 150, 70)
    );
    assert_eq!(
        (
            placements[3].x,
            placements[3].y,
            placements[3].width,
            placements[3].height
        ),
        (0, 82, 150, 30)
    );
    assert_eq!(size, (470, 112));
}

#[test]
fn viewport_height_fill_grows_report_control_and_preserves_document_scroll() {
    let specs = vec![
        Spec {
            key: 0,
            parent: None,
            shape: Shape::Stack {
                row: false,
                padding: Edges::uniform(10),
                spacing: 10,
                stack_below: 0,
                align: Align::Start,
                justify: Justify::Start,
            },
        },
        Spec {
            key: 1,
            parent: Some(0),
            shape: Shape::Leaf {
                natural: Natural::Fixed {
                    width: Some(100),
                    height: 30,
                },
                caption: String::new(),
                label: None,
                detail: Detail::None,
                civil: None,
                flex: false,
                font: Font(1),
            },
        },
        Spec {
            key: 2,
            parent: Some(0),
            shape: Shape::Leaf {
                natural: Natural::Report {
                    rows: 4,
                    height: HeightSpec::Fill,
                },
                caption: String::new(),
                label: None,
                detail: Detail::None,
                civil: None,
                flex: false,
                font: Font(1),
            },
        },
        Spec {
            key: 3,
            parent: Some(0),
            shape: Shape::Leaf {
                natural: Natural::Fixed {
                    width: Some(100),
                    height: 20,
                },
                caption: String::new(),
                label: None,
                detail: Detail::None,
                civil: None,
                flex: false,
                font: Font(1),
            },
        },
    ];
    let tree = Tree::build(&specs);
    // Viewport height 600: padding 20, header 30, footer 20, gaps 20 => report gets 510!
    let mut placements = Vec::new();
    let size = Layout::new(&tree, &mut Fake::default(), 96).place_root_in(
        0,
        500,
        Some(600),
        &mut placements,
    );
    let (ref_size, ref_p) =
        reference::layout_in(&tree, &mut Fake::default(), 96, 0, 500, Some(600));
    assert_eq!((size, &placements), (ref_size, &ref_p));
    assert_eq!(size.1, 600);
    let report = placements.iter().find(|p| p.key == 2).unwrap();
    assert_eq!(report.height, 510);
    let footer = placements.iter().find(|p| p.key == 3).unwrap();
    assert_eq!(footer.y, 10 + 30 + 10 + 510 + 10);
}

#[test]
fn split_pane_and_scroll_view_match_reference_with_viewport_height() {
    let specs = vec![
        Spec {
            key: 0,
            parent: None,
            shape: Shape::SplitPane {
                vertical: false,
                primary_dip: 240,
                min_primary: 140,
                min_secondary: 180,
                height: SizeSpec::Fill,
            },
        },
        Spec {
            key: 1,
            parent: Some(0),
            shape: Shape::ScrollView {
                axis: ScrollAxis::Vertical,
                width: SizeSpec::Fill,
                height: SizeSpec::Fill,
                padding: Edges::uniform(8),
            },
        },
        Spec {
            key: 2,
            parent: Some(1),
            shape: Shape::Leaf {
                natural: Natural::Fixed {
                    width: Some(100),
                    height: 1200,
                },
                caption: String::new(),
                label: None,
                detail: Detail::None,
                civil: None,
                flex: false,
                font: Font(1),
            },
        },
        Spec {
            key: 3,
            parent: Some(0),
            shape: Shape::Leaf {
                natural: Natural::TextArea {
                    rows: 5,
                    height: HeightSpec::Fill,
                },
                caption: String::new(),
                label: None,
                detail: Detail::None,
                civil: None,
                flex: false,
                font: Font(1),
            },
        },
    ];
    let tree = Tree::build(&specs);
    let mut placements = Vec::new();
    let size = Layout::new(&tree, &mut Fake::default(), 96).place_root_in(
        0,
        806,
        Some(500),
        &mut placements,
    );
    let (ref_size, ref_p) =
        reference::layout_in(&tree, &mut Fake::default(), 96, 0, 806, Some(500));
    assert_eq!((size, &placements), (ref_size, &ref_p));
    assert_eq!(size, (806, 500));
    // Order: scroll_view (1), scrolled child (2), splitter bar (0), secondary textarea (3).
    assert_eq!(
        placements.iter().map(|p| p.key).collect::<Vec<_>>(),
        vec![1, 2, 0, 3]
    );
    let sv = &placements[0];
    let inner = &placements[1];
    let bar = &placements[2];
    let right = &placements[3];
    assert_eq!((sv.x, sv.y, sv.width, sv.height), (0, 0, 240, 500));
    assert_eq!(sv.content_height, 1216);
    // Child inside scroll_view sits at local padding origin (8, 8).
    assert_eq!((inner.x, inner.y), (8, 8));
    assert_eq!((bar.x, bar.y, bar.width, bar.height), (240, 0, 6, 500));
    assert_eq!(
        (right.x, right.y, right.width, right.height),
        (246, 0, 560, 500)
    );
}

// A column given a height shared it among its flexible children by
// weight alone, so a child whose content could not shrink to its share
// (a 45-pixel button given 40) overflowed the column while a sibling
// (an empty flex) still had room to give. Inside a fill-height panel in
// a stretched row, the panel came out taller than the height it was
// given; stretched to that height, it handed its column more room, which
// overflowed again by less, so the panel ended 3 pixels taller than the
// row that held it. A child that overflows its share now keeps its own
// height and the others share the rest, so the column fits exactly.
#[test]
fn a_column_shares_its_height_around_a_child_that_cannot_shrink() {
    let stack = |key, parent, row, padding: Edges, spacing, stack_below, align, justify| Spec {
        key,
        parent,
        shape: Shape::Stack {
            row,
            padding,
            spacing,
            stack_below,
            align,
            justify,
        },
    };
    let edges = |t, r, b, l| Edges {
        top: t,
        right: r,
        bottom: b,
        left: l,
    };
    let specs = vec![
        stack(
            0,
            None,
            false,
            Edges::uniform(3),
            12,
            0,
            Align::Center,
            Justify::Start,
        ),
        Spec {
            key: 2,
            parent: Some(0),
            shape: Shape::SplitPane {
                vertical: false,
                primary_dip: 215,
                min_primary: 96,
                min_secondary: 90,
                height: SizeSpec::Fixed(129),
            },
        },
        stack(
            3,
            Some(2),
            true,
            Edges::uniform(0),
            12,
            0,
            Align::Stretch,
            Justify::Start,
        ),
        Spec {
            key: 6,
            parent: Some(3),
            shape: Shape::Panel {
                padding: Edges::uniform(5),
                width: SizeSpec::Fill,
                min_width: 0,
                max_width: 0,
                height: SizeSpec::Fill,
                min_height: 41,
            },
        },
        stack(
            7,
            Some(6),
            true,
            edges(9, 8, 3, 5),
            4,
            721,
            Align::Stretch,
            Justify::Center,
        ),
        Spec {
            key: 8,
            parent: Some(7),
            shape: Shape::Tabs { label: None },
        },
        stack(
            9,
            Some(8),
            false,
            Edges::uniform(0),
            0,
            0,
            Align::Start,
            Justify::Start,
        ),
        Spec {
            key: 11,
            parent: Some(7),
            shape: Shape::Flex { weight: 3 },
        },
        Spec {
            key: 12,
            parent: Some(7),
            shape: Shape::Flex { weight: 2 },
        },
        Spec {
            key: 13,
            parent: Some(12),
            shape: Shape::Leaf {
                natural: Natural::Button { icon: 24 },
                caption: "Choose a ok a wrapped palette".into(),
                label: None,
                detail: Detail::None,
                civil: None,
                flex: false,
                font: Font(1),
            },
        },
    ];
    let tree = Tree::build(&specs);
    let case = Case {
        width: 1218,
        dpi: 144,
    };
    check(&tree, case).unwrap();
    let (_, placements, frames, _) = optimised(&tree, case);
    let frame = |key| frames.iter().find(|f| f.key == key).unwrap();
    let panel = placements.iter().find(|p| p.key == 6).unwrap();
    // The split pane is 129 DIPs tall, 194 pixels at 144 DPI, and the
    // row, the panel and its column (inside 8 + 8 of padding) fill it.
    assert_eq!(frame(3).size.3, 194);
    assert_eq!(panel.height, 194, "{placements:?}");
    assert_eq!(frame(7).size.3, 194 - 16);
}
