//! Collection control budget and randomized differential tests.

use super::*;
use windows_sys::Win32::UI::Input::KeyboardAndMouse::VK_RIGHT;

const LIGHT: &str = "light;0,120,215;system;system";
const STACK: u32 = 3;
const SLIDER: u32 = 4;

/// Wire ids handed out in order, above the fixed ones.
#[derive(Default)]
struct Ids(u32);

impl Ids {
    fn next(&mut self) -> u32 {
        self.0 += 1;
        self.0
    }
}

/// A mounted list view or data grid and the wire ids of its parts.
#[derive(Default)]
struct Report {
    id: u32,
    rows: Vec<u32>,
    /// The text node of each cell, by row then column.
    texts: Vec<Vec<u32>>,
}

fn report(c: &mut Commands, ids: &mut Ids, tag: &str, rows: usize, columns: usize) -> Report {
    let grid = tag == "ui-data-grid";
    let id = ids.next();
    c.element(id, STACK, 0, tag)
        .attr(id, "label", Some("Items"));
    for column in 0..columns {
        let node = ids.next();
        c.element(node, id, 0, "ui-list-column")
            .attr(node, "list-key", Some(&format!("c{column}")))
            .text(ids.next(), node, 0, &format!("Column {column}"));
    }
    let mut mounted = Report {
        id,
        ..Report::default()
    };
    for row in 0..rows {
        let (node, texts) = report_row(c, ids, id, grid, row, columns);
        if !grid {
            c.attr(node, "list-key", Some(&format!("r{row}")));
        }
        mounted.rows.push(node);
        mounted.texts.push(texts);
    }
    mounted
}

fn report_row(
    c: &mut Commands,
    ids: &mut Ids,
    parent: u32,
    grid: bool,
    row: usize,
    columns: usize,
) -> (u32, Vec<u32>) {
    let (row_tag, cell_tag) = if grid {
        ("ui-grid-row", "ui-grid-cell")
    } else {
        ("ui-list-row", "ui-list-cell")
    };
    let node = ids.next();
    c.element(node, parent, 0, row_tag);
    let texts = (0..columns)
        .map(|column| {
            let cell = ids.next();
            c.element(cell, node, 0, cell_tag)
                .attr(cell, "list-key", Some(&format!("c{column}")));
            if grid {
                c.listen(cell, 7, "grid-commit");
            }
            let text = ids.next();
            let value = format!("Item {row} {}", "w".repeat(column + row % 7));
            c.text(text, cell, 0, &value);
            text
        })
        .collect();
    (node, texts)
}

/// `branches` collapsed branches, each with one leaf. Returns the
/// branch ids.
fn tree(c: &mut Commands, ids: &mut Ids, branches: usize) -> (u32, Vec<u32>) {
    let id = ids.next();
    c.element(id, STACK, 0, "ui-tree-view")
        .attr(id, "label", Some("Folders"));
    let mut nodes = Vec::new();
    for branch in 0..branches {
        for (key, parent) in [
            (format!("b{branch}"), String::new()),
            (format!("l{branch}"), format!("1b{branch}")),
        ] {
            let node = ids.next();
            c.element(node, id, 0, "ui-tree-node")
                .attr(node, "key", Some(&key))
                .attr(node, "label", Some(&format!("Node {key}")))
                .attr(node, "parent", Some(&parent))
                .attr(node, "expanded", Some("false"));
            if parent.is_empty() {
                nodes.push(node);
            }
        }
    }
    (id, nodes)
}

/// An option list or tab strip with `n` choices. Returns the choice ids.
fn choices(c: &mut Commands, ids: &mut Ids, tag: &str, n: usize) -> (u32, Vec<u32>) {
    let id = ids.next();
    c.element(id, STACK, 0, tag)
        .attr(id, "label", Some("Pick"))
        .attr(id, "selected", Some("k0"));
    let choices = (0..n)
        .map(|index| {
            let node = ids.next();
            c.element(node, id, 0, "ui-choice")
                .attr(node, "key", Some(&format!("k{index}")))
                .attr(node, "label", Some(&format!("Option {index}")));
            node
        })
        .collect();
    if tag == "ui-tabs" {
        let panel = ids.next();
        c.element(panel, id, 0, "ui-tab-panel");
    }
    (id, choices)
}

/// Mount a slider and whatever `build` adds below it, and sync once more.
fn mount(build: impl FnOnce(&mut Commands, &mut Ids)) -> TestHost {
    crate::controls::grid::enable_for_tests();
    let mut ids = Ids(100);
    let mut host = TestHost::mount(LIGHT, |c| {
        c.element(STACK, CONTENT, 0, "ui-vstack")
            .element(SLIDER, STACK, 0, "ui-slider")
            .attr(SLIDER, "label", Some("Hue"))
            .attr(SLIDER, "value", Some("10"));
        build(c, &mut ids);
    });
    host.resync();
    host
}

/// Every counter of list, option list, tree and grid automation work.
const COLLECTION_WORK: [Op; 15] = [
    Op::ListRead,
    Op::ListInsert,
    Op::ListDelete,
    Op::ListSetText,
    Op::ChoiceRead,
    Op::ChoiceInsert,
    Op::ChoiceDelete,
    Op::ChoiceSet,
    Op::ChoiceMessage,
    Op::TreeRead,
    Op::TreeQuery,
    Op::TreeEdit,
    Op::UiaSnapshot,
    Op::UiaEvent,
    Op::InvalidateRect,
];

fn none(ops: &[Op]) -> Vec<(Op, u64)> {
    ops.iter().map(|&op| (op, 0)).collect()
}

fn messages_to(host: &TestHost, op: Op, id: u32) -> u64 {
    let hwnd = host.handle(id) as usize;
    host.trace
        .iter()
        .filter(|&&(traced, at)| traced == op && at == hwnd)
        .count() as u64
}

// data-1 / data-8: a slider tick re-read and re-diffed every
// collection. Measured (1000x3 list, 100x4 grid, 200-branch tree, two
// 50-option lists, 5 tabs): list-read=3407 choice-read=105
// choice-message=3 tree-read=400 tree-query=201 uia-snapshot=400, and
// 5 messages to the list view. Budget: none.
#[test]
fn unrelated_change_does_no_collection_work() {
    let mut list = Report::default();
    let mut host = mount(|c, ids| {
        list = report(c, ids, "ui-list-view", 1000, 3);
        report(c, ids, "ui-data-grid", 100, 4);
        tree(c, ids, 200);
        choices(c, ids, "ui-combo-box", 50);
        choices(c, ids, "ui-list-box", 50);
        choices(c, ids, "ui-tabs", 5);
    });
    let work = host.apply(|c| {
        c.attr(SLIDER, "value", Some("11"));
    });
    work.at_most(&none(&COLLECTION_WORK));
    // Layout still asks the list for its row and header height
    // (LVM_GETITEMRECT, LVM_GETHEADER); the sync itself sends nothing.
    let messages = messages_to(&host, Op::ListMessage, list.id);
    assert!(
        messages <= 2,
        "the list view was sent {messages} messages\n{work}"
    );
}

// data-1 (fixed): deciding that nothing changed hashed every node of
// each collection, because sync read no changed nodes (wire-2).
// Measured before with a 1000x3 list: collection-scan=7007. Now an
// unrelated change never reaches the list, and a collection whose
// subtree revision is unchanged skips its rows: collection-scan=0.
#[test]
fn unrelated_change_scans_no_collection() {
    let mut host = mount(|c, ids| {
        report(c, ids, "ui-list-view", 1000, 3);
    });
    host.apply(|c| {
        c.attr(SLIDER, "value", Some("11"));
    })
    .at_most(&[(Op::CollectionScan, 0)]);
}

// data-2: one changed cell re-measured every cell of every auto column.
// Measured with 400x3: 1203 texts beyond a re-sync. Budget: one.
#[test]
fn one_cell_change_measures_one_cell() {
    let mut list = Report::default();
    let mut host = mount(|c, ids| list = report(c, ids, "ui-list-view", 400, 3));
    let base = host.resync().get(Op::MeasureText);
    let work = host.apply(|c| {
        c.set_text(list.texts[7][1], "Item 7 changed");
    });
    let extra = work.get(Op::MeasureText).saturating_sub(base);
    assert!(
        extra <= 1,
        "measured {extra} texts beyond a re-sync\n{work}"
    );
    work.at_most(&[
        (Op::ListSetText, 1),
        (Op::ListInsert, 0),
        (Op::ListDelete, 0),
    ]);
}

// observatory: rewriting many cells of an auto column with a few
// repeated values (a status, a date) measured every written cell.
// Measured rewriting 200 cells cycling three strings: 200 texts beyond
// a re-sync. Budget: one per distinct string.
#[test]
fn repeated_cell_values_are_measured_once() {
    const VALUES: [&str; 3] = ["Pending", "Shipped", "Delivered"];
    let mut list = Report::default();
    let mut host = mount(|c, ids| list = report(c, ids, "ui-list-view", 200, 3));
    host.apply(|c| {
        for (row, texts) in list.texts.iter().enumerate() {
            c.set_text(texts[1], VALUES[row % 3]);
        }
    });
    let base = host.resync().get(Op::MeasureText);
    let work = host.apply(|c| {
        for (row, texts) in list.texts.iter().enumerate() {
            c.set_text(texts[1], VALUES[(row + 1) % 3]);
        }
    });
    let extra = work.get(Op::MeasureText).saturating_sub(base);
    assert!(
        extra <= 3,
        "measured {extra} texts beyond a re-sync\n{work}"
    );
    work.at_most(&[
        (Op::ListSetText, 200),
        (Op::ListInsert, 0),
        (Op::ListDelete, 0),
    ]);
}

// observatory: hundreds of cell rewrites with a few inserts never
// suspended redraw, because only inserts and deletes counted towards a
// bulk change, so each LVM_SETITEMTEXTW repainted its row. Measured
// with 150x3, every cell rewritten and five rows inserted: set-redraw=0.
// Budget: redraw off and on once, one whole invalidation and no
// per-row invalidation.
#[test]
fn many_cell_rewrites_suspend_redraw() {
    let mut list = Report::default();
    let mut ids = Ids::default();
    let mut host = mount(|c, more| {
        list = report(c, more, "ui-list-view", 150, 3);
        ids = Ids(more.0);
    });
    let work = host.apply(|c| {
        for (row, texts) in list.texts.iter().enumerate() {
            for (column, &text) in texts.iter().enumerate() {
                c.set_text(text, &format!("Rewritten {row} {column}"));
            }
        }
        for extra in 0..5 {
            let (row, _) = report_row(c, &mut ids, list.id, false, 900 + extra, 3);
            c.attr(row, "list-key", Some(&format!("new{extra}")))
                .move_before(row, list.rows[extra * 20]);
        }
    });
    work.at_most(&[(Op::ListInsert, 5), (Op::ListDelete, 0)]);
    assert!(work.get(Op::ListSetText) >= 450, "{work}");
    let redraws = messages_to(&host, Op::SetRedraw, list.id);
    assert_eq!(redraws, 2, "redraw was toggled {redraws} times\n{work}");
    let partial = messages_to(&host, Op::InvalidateRect, list.id);
    assert_eq!(partial, 0, "{work}");
    let whole = messages_to(&host, Op::Invalidate, list.id);
    assert!(whole <= 1, "the list was invalidated {whole} times\n{work}");
}

// data-2: remounting a row with the same key and text re-measured
// everything, because row equality included the wire mount keys.
// Measured with 400x3: 1203 texts beyond a re-sync. Budget: none.
#[test]
fn remounted_row_with_the_same_text_measures_nothing() {
    let mut list = Report::default();
    let mut ids = Ids::default();
    let mut host = mount(|c, more| {
        list = report(c, more, "ui-list-view", 400, 3);
        ids = Ids(more.0);
    });
    let base = host.resync().get(Op::MeasureText);
    let work = host.apply(|c| {
        c.remove(list.rows[5]);
        let (row, _) = report_row(c, &mut ids, list.id, false, 5, 3);
        c.attr(row, "list-key", Some("r5"))
            .move_before(row, list.rows[6]);
    });
    let extra = work.get(Op::MeasureText).saturating_sub(base);
    assert_eq!(extra, 0, "{work}");
    work.at_most(&[
        (Op::ListSetText, 0),
        (Op::ListInsert, 0),
        (Op::ListDelete, 0),
    ]);
}

// data-6: a reorder deleted and re-inserted every row it moved.
// Measured reversing 120x3: list-insert=119 list-delete=119
// list-set-text=238. Budget: no inserts or deletes, at most one text
// per cell.
#[test]
fn reversing_rows_inserts_and_deletes_nothing() {
    let (n, columns) = (120, 3);
    let mut list = Report::default();
    let mut host = mount(|c, ids| list = report(c, ids, "ui-list-view", n, columns));
    let work = host.apply(|c| {
        for pair in list.rows.windows(2) {
            c.move_before(pair[1], pair[0]);
        }
    });
    work.at_most(&[
        (Op::ListInsert, 0),
        (Op::ListDelete, 0),
        (Op::ListSetText, (n * columns) as u64),
    ]);
}

// data-6: an insert at the top stays one insert.
#[test]
fn inserting_one_row_inserts_one_row() {
    let mut list = Report::default();
    let mut ids = Ids::default();
    let mut host = mount(|c, more| {
        list = report(c, more, "ui-list-view", 120, 3);
        ids = Ids(more.0);
    });
    let work = host.apply(|c| {
        let (row, _) = report_row(c, &mut ids, list.id, false, 999, 3);
        c.attr(row, "list-key", Some("new"))
            .move_before(row, list.rows[0]);
    });
    work.at_most(&[
        (Op::ListInsert, 1),
        (Op::ListDelete, 0),
        (Op::ListSetText, 2),
    ]);
}

// observatory: a bulk option change turns redraw off and on once, and
// a small one leaves it alone.
#[test]
fn bulk_option_edits_suspend_redraw_once() {
    let mut options = (0, Vec::new());
    let mut host = mount(|c, ids| options = choices(c, ids, "ui-combo-box", 40));
    host.apply(|c| {
        for (index, &node) in options.1.iter().enumerate() {
            c.attr(node, "label", Some(&format!("Renamed {index}")));
        }
    });
    assert_eq!(messages_to(&host, Op::SetRedraw, options.0), 2);
    host.apply(|c| {
        c.attr(options.1[3], "label", Some("Once more"));
    });
    assert_eq!(messages_to(&host, Op::SetRedraw, options.0), 0);
}

// data-7: moving the first option to the end deleted and re-inserted
// every option. Measured with 100: choice-insert=99 choice-delete=99.
// Budget: one move.
#[test]
fn rotating_options_moves_one_option() {
    for tag in ["ui-list-box", "ui-combo-box"] {
        let mut options = (0, Vec::new());
        let mut host = mount(|c, ids| options = choices(c, ids, tag, 100));
        let work = host.apply(|c| {
            c.move_before(options.1[0], 0);
        });
        work.at_most(&[(Op::ChoiceInsert, 1), (Op::ChoiceDelete, 1)]);
    }
}

#[test]
fn renaming_one_option_replaces_one_option() {
    for tag in ["ui-list-box", "ui-combo-box"] {
        let mut options = (0, Vec::new());
        let mut host = mount(|c, ids| options = choices(c, ids, tag, 100));
        let work = host.apply(|c| {
            c.attr(options.1[40], "label", Some("Renamed"));
        });
        work.at_most(&[(Op::ChoiceInsert, 1), (Op::ChoiceDelete, 1)]);
    }
}

// data-7: one tab label change cleared and rebuilt the strip.
// Measured with 6 tabs: choice-delete=1 (all) choice-insert=6. Budget:
// one TCM_SETITEM.
#[test]
fn renaming_one_tab_sets_one_tab() {
    let mut tabs = (0, Vec::new());
    let mut host = mount(|c, ids| tabs = choices(c, ids, "ui-tabs", 6));
    let work = host.apply(|c| {
        c.attr(tabs.1[3], "label", Some("Renamed *"));
    });
    work.at_most(&[
        (Op::ChoiceSet, 1),
        (Op::ChoiceInsert, 0),
        (Op::ChoiceDelete, 0),
    ]);
}

// data-8: expanding one branch queried every branch's native state.
// Measured with 100 branches: tree-query=102. Budget: that branch
// before and after TVM_EXPAND, and the caret.
#[test]
fn expanding_one_branch_queries_one_branch() {
    let mut branches = (0, Vec::new());
    let mut host = mount(|c, ids| branches = tree(c, ids, 100));
    let work = host.apply(|c| {
        c.attr(branches.1[50], "expanded", Some("true"));
    });
    work.at_most(&[(Op::TreeQuery, 3), (Op::TreeEdit, 1)]);
}

// Per-row sync made one option's label cost one read. Budget: one
// option read, replaced in place, for a list of 400.
#[test]
fn one_option_label_reads_one_option() {
    for tag in ["ui-list-box", "ui-combo-box"] {
        let mut options = (0, Vec::new());
        let mut host = mount(|c, ids| options = choices(c, ids, tag, 400));
        let work = host.apply(|c| {
            c.attr(options.1[200], "label", Some("Relabelled"));
        });
        work.at_most(&[
            (Op::ChoiceRead, 1),
            (Op::ChoiceInsert, 1),
            (Op::ChoiceDelete, 1),
            (Op::CollectionScan, 0),
        ]);
    }
}

// One tree label reads one node and renames one item. Budget: one
// tree-read, one TVM_SETITEM, for 400 nodes.
#[test]
fn one_tree_label_reads_one_node() {
    let mut branches = (0, Vec::new());
    let mut host = mount(|c, ids| branches = tree(c, ids, 200));
    let work = host.apply(|c| {
        c.attr(branches.1[120], "label", Some("Renamed"));
    });
    work.at_most(&[
        (Op::TreeRead, 1),
        (Op::TreeEdit, 1),
        (Op::CollectionScan, 0),
    ]);
}

// A tree node's icon changes only its own item: one tree-read and one
// TVM_SETITEM, plus attaching the tree's image list for its first icon
// and detaching it with its last. Its label, the accessible name, stays.
#[test]
fn one_tree_icon_reads_one_node_and_edits_one_item() {
    use windows_sys::Win32::UI::Controls::*;
    use windows_sys::Win32::UI::WindowsAndMessaging::SendMessageW;
    let mut branches = (0, Vec::new());
    let mut host = mount(|c, ids| branches = tree(c, ids, 200));
    host.surface_mut().set_assets(
        std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .parent()
            .unwrap()
            .join("examples")
            .join("starter")
            .join("assets"),
    );
    let hwnd = host.handle(branches.0);
    // SAFETY: Plain queries of the live tree.
    let item = (0..120).fold(
        unsafe { SendMessageW(hwnd, TVM_GETNEXTITEM, TVGN_ROOT as usize, 0) },
        |item, _| unsafe { SendMessageW(hwnd, TVM_GETNEXTITEM, TVGN_NEXT as usize, item) },
    );
    let native = || {
        let mut buffer = [0u16; 64];
        let mut native = TVITEMW {
            mask: TVIF_TEXT | TVIF_IMAGE | TVIF_SELECTEDIMAGE,
            hItem: item,
            pszText: buffer.as_mut_ptr(),
            cchTextMax: buffer.len() as i32,
            ..TVITEMW::default()
        };
        // SAFETY: The tree writes within the buffer the item describes.
        unsafe {
            SendMessageW(hwnd, TVM_GETITEMW, 0, &mut native as *mut _ as isize);
            let list = SendMessageW(hwnd, TVM_GETIMAGELIST, TVSIL_NORMAL as usize, 0);
            let length = buffer.iter().position(|&unit| unit == 0).unwrap();
            assert_eq!(native.iImage, native.iSelectedImage);
            (
                String::from_utf16_lossy(&buffer[..length]),
                native.iImage,
                list != 0,
            )
        }
    };
    let glyph_slot = if crate::style::native::icon_font_family().is_some() {
        2
    } else {
        0
    };
    for (icon, edits, image, attached) in [
        ("reading-list.ico", 2, 1, true),
        ("glyph:E8B7", 1, glyph_slot, true),
        ("reading-list.ico", 1, 1, true),
        ("", 2, 0, false),
    ] {
        let work = host.apply(|c| {
            c.attr(branches.1[120], "command-icon", Some(icon));
        });
        work.at_most(&[
            (Op::TreeRead, 1),
            (Op::TreeEdit, edits),
            (Op::CollectionScan, 0),
            (Op::IconDecode, 1),
        ]);
        assert_eq!(
            native(),
            ("Node b120".into(), image, attached),
            "{icon:?}\n{work}"
        );
    }
}

/// A radio group with `n` radios, each with an `enabled` attribute.
fn radios(c: &mut Commands, ids: &mut Ids, n: usize) -> (u32, Vec<u32>) {
    let id = ids.next();
    c.element(id, STACK, 0, "ui-radio-group")
        .attr(id, "label", Some("Mode"))
        .attr(id, "selected", Some("k0"));
    let radios = (0..n)
        .map(|index| {
            let node = ids.next();
            c.element(node, id, 0, "ui-choice")
                .attr(node, "key", Some(&format!("k{index}")))
                .attr(node, "label", Some(&format!("Radio {index}")))
                .attr(node, "enabled", Some("true"));
            node
        })
        .collect();
    (id, radios)
}

/// The radio buttons of a mounted group, in order.
fn native_radios(host: &TestHost, group: u32) -> Vec<HWND> {
    let key = host.tree.key(group).unwrap();
    host.surface().radio_handles(key)
}

// A radio's label or availability touches that radio alone: one
// SetWindowText or one EnableWindow, and no other window.
#[test]
fn one_radio_change_touches_one_radio() {
    let mut group = (0, Vec::new());
    let mut host = mount(|c, ids| group = radios(c, ids, 6));
    let handles = native_radios(&host, group.0);
    for (attr, value, op) in [
        ("label", "Renamed", Op::SetText),
        ("enabled", "false", Op::EnableWindow),
        ("enabled", "true", Op::EnableWindow),
    ] {
        let work = host.apply(|c| {
            c.attr(group.1[3], attr, Some(value));
        });
        let touched = host.touched(op);
        assert_eq!(
            touched,
            BTreeSet::from([handles[3] as usize]),
            "{attr}={value}\n{work}"
        );
        for other in [Op::SetText, Op::EnableWindow, Op::RepaintMessage] {
            if other != op {
                assert!(host.touched(other).is_empty(), "{attr}: {other:?}\n{work}");
            }
        }
        work.at_most(&[(Op::ChoiceRead, 1), (Op::CollectionScan, 0)]);
    }
    // SAFETY: Plain queries of live radios.
    let label = unsafe {
        let mut buffer = [0u16; 32];
        let n = windows_sys::Win32::UI::WindowsAndMessaging::GetWindowTextW(
            handles[3],
            buffer.as_mut_ptr(),
            32,
        );
        String::from_utf16_lossy(&buffer[..n as usize])
    };
    assert_eq!(label, "Renamed");
}

#[test]
fn radio_keys_stay_static() {
    let mut group = (0, Vec::new());
    let mut host = mount(|c, ids| group = radios(c, ids, 3));
    let mut batch = Commands::default();
    batch.attr(group.1[1], "key", Some("other"));
    let error = host.try_apply(&batch).err().unwrap();
    assert!(error.contains("radio keys are static"), "{error}");
}

// The sort arrow lives on the header: a change writes one or two
// header items and reads, inserts or rewrites no row.
#[test]
fn sort_change_touches_only_the_header() {
    use windows_sys::Win32::UI::Controls::LVM_GETHEADER;
    use windows_sys::Win32::UI::WindowsAndMessaging::SendMessageW;
    for tag in ["ui-list-view", "ui-data-grid"] {
        let mut list = Report::default();
        let mut host = mount(|c, ids| list = report(c, ids, tag, 200, 3));
        // SAFETY: A plain query of the live report.
        let header = unsafe { SendMessageW(host.handle(list.id), LVM_GETHEADER, 0, 0) } as usize;
        let header_messages = |host: &TestHost| {
            host.trace
                .iter()
                .filter(|&&(op, at)| op == Op::ListMessage && at == header)
                .count()
        };
        // An attribute the report ignores costs the same sync and arrange
        // (a grid queries its header's geometry), and no arrow.
        host.apply(|c| {
            c.attr(list.id, "data-probe", Some("1"));
        });
        let baseline = header_messages(&host);
        for sort in ["+c1", "-c1", "+c2", ""] {
            let work = host.apply(|c| {
                c.attr(list.id, "sort", Some(sort));
            });
            work.at_most(&[
                (Op::ListRead, 0),
                (Op::ListInsert, 0),
                (Op::ListDelete, 0),
                (Op::ListSetText, 0),
                (Op::UiaSnapshot, 0),
                (Op::CollectionScan, 0),
            ]);
            // Read and write the old and the new arrow's header item.
            let to_header = header_messages(&host).saturating_sub(baseline);
            assert!(
                to_header <= 4,
                "{tag} {sort}: {to_header} header messages\n{work}"
            );
            let key = host.tree.key(list.id).unwrap();
            let expected = sort
                .split_at_checked(1)
                .map(|(sign, column)| (column.to_owned(), sign == "+"));
            assert_eq!(
                host.surface().report_sort(key).unwrap(),
                expected,
                "{tag} {sort}"
            );
            assert_eq!(native_sort(header as HWND, 3), expected, "{tag} {sort}");
        }
    }
}

/// Each radio's label, whether it is enabled and whether it is checked.
fn native_radio_states(host: &TestHost, group: u32) -> Vec<(String, bool, bool)> {
    use windows_sys::Win32::UI::Input::KeyboardAndMouse::IsWindowEnabled;
    use windows_sys::Win32::UI::WindowsAndMessaging::*;
    native_radios(host, group)
        .into_iter()
        .map(|radio| {
            let mut buffer = [0u16; 64];
            // SAFETY: Plain queries of a live radio, within the buffer.
            unsafe {
                let n = GetWindowTextW(radio, buffer.as_mut_ptr(), 64);
                (
                    String::from_utf16_lossy(&buffer[..n as usize]),
                    IsWindowEnabled(radio) != 0,
                    SendMessageW(radio, BM_GETCHECK, 0, 0) == 1,
                )
            }
        })
        .collect()
}

// Radio labels and availability, the group's availability and the
// selection, changed in random batches, leave the same radios as a
// fresh mount, and each batch reads only the radios it touched.
#[test]
fn random_radio_changes_match_a_fresh_mount() {
    let labels = ["Light", "Dark", "", "Été", "Use Windows setting"];
    let mut random = Random::new(0x2545_F491_4F6C_DD1D);
    let n = 5;
    let mut group = (0, Vec::new());
    let mut host = mount(|c, ids| group = radios(c, ids, n));
    let mut state: Vec<(String, bool)> = (0..n).map(|i| (format!("Radio {i}"), true)).collect();
    let (mut group_enabled, mut selected) = (true, 0);
    for step in 0..200 {
        let mut touched = BTreeSet::new();
        let work = host.apply(|c| {
            for _ in 0..1 + random.below(3) {
                let at = random.below(n);
                match random.below(5) {
                    0 => {
                        state[at].1 = !state[at].1;
                        let value = if state[at].1 { "true" } else { "false" };
                        c.attr(group.1[at], "enabled", Some(value));
                        touched.insert(at);
                    }
                    1 => {
                        group_enabled = !group_enabled;
                        let value = if group_enabled { "true" } else { "false" };
                        c.attr(group.0, "enabled", Some(value));
                    }
                    2 => {
                        selected = at;
                        c.attr(group.0, "selected", Some(&format!("k{at}")));
                    }
                    _ => {
                        state[at].0 = labels[random.below(labels.len())].to_owned();
                        c.attr(group.1[at], "label", Some(&state[at].0));
                        touched.insert(at);
                    }
                }
            }
        });
        assert!(
            work.get(Op::ChoiceRead) <= touched.len() as u64,
            "step {step}: {work}"
        );
        let expected: Vec<_> = state
            .iter()
            .enumerate()
            .map(|(index, (label, enabled))| {
                (label.clone(), *enabled && group_enabled, index == selected)
            })
            .collect();
        let native = native_radio_states(&host, group.0);
        assert_eq!(native, expected, "step {step}");
        if step % 20 == 0 {
            let mut fresh_group = 0;
            let fresh = mount(|c, ids| {
                let (id, nodes) = radios(c, ids, n);
                for (node, (label, enabled)) in nodes.iter().zip(&state) {
                    c.attr(*node, "label", Some(label)).attr(
                        *node,
                        "enabled",
                        Some(if *enabled { "true" } else { "false" }),
                    );
                }
                c.attr(
                    id,
                    "enabled",
                    Some(if group_enabled { "true" } else { "false" }),
                )
                .attr(id, "selected", Some(&format!("k{selected}")));
                fresh_group = id;
            });
            assert_eq!(
                native_radio_states(&fresh, fresh_group),
                native,
                "step {step}"
            );
        }
    }
}

// Sort arrows changed between random row edits and column rewrites
// leave the same header as a fresh mount of the same report.
#[test]
fn random_sort_changes_match_a_fresh_mount() {
    use windows_sys::Win32::UI::Controls::LVM_GETHEADER;
    use windows_sys::Win32::UI::WindowsAndMessaging::SendMessageW;
    let header_of = |host: &TestHost, id: u32| {
        // SAFETY: A plain query of the live report.
        unsafe { SendMessageW(host.handle(id), LVM_GETHEADER, 0, 0) as HWND }
    };
    for tag in ["ui-list-view", "ui-data-grid"] {
        let mut random = Random::new(0x9E37_79B9_7F4A_7C15);
        let columns = 3;
        let mut list = Report::default();
        let mut host = mount(|c, more| list = report(c, more, tag, 6, columns));
        let mut sort = String::new();
        let mut headings: Vec<String> = (0..columns).map(|i| format!("Column {i}")).collect();
        // `report` gives each column an element and then its text.
        let heading_texts: Vec<u32> = (0..columns as u32).map(|i| list.id + 2 + 2 * i).collect();
        for step in 0..150 {
            host.apply(|c| {
                match random.below(4) {
                    0 => {
                        // Rename a heading: the report rewrites its columns.
                        let at = random.below(columns);
                        headings[at] = format!("Column {at} {step}");
                        c.set_text(heading_texts[at], &headings[at]);
                    }
                    1 => {
                        let row = random.below(list.texts.len());
                        c.set_text(list.texts[row][0], &format!("Edited {step}"));
                    }
                    _ => {
                        sort = match random.below(3) {
                            0 => String::new(),
                            1 => format!("+c{}", random.below(columns)),
                            _ => format!("-c{}", random.below(columns)),
                        };
                        c.attr(list.id, "sort", Some(&sort));
                    }
                }
            });
            let expected = sort
                .split_at_checked(1)
                .map(|(sign, column)| (column.to_owned(), sign == "+"));
            let native = native_sort(header_of(&host, list.id), columns);
            assert_eq!(native, expected, "{tag} step {step}");
            if step % 25 == 0 {
                let mut fresh_list = Report::default();
                let fresh = mount(|c, more| {
                    fresh_list = report(c, more, tag, 6, columns);
                    c.attr(fresh_list.id, "sort", Some(&sort));
                });
                assert_eq!(
                    native_sort(header_of(&fresh, fresh_list.id), columns),
                    native,
                    "{tag} step {step}"
                );
            }
        }
    }
}

/// The column whose native header item has a sort arrow, as `c{index}`.
fn native_sort(header: HWND, columns: usize) -> Option<(String, bool)> {
    use windows_sys::Win32::UI::Controls::*;
    use windows_sys::Win32::UI::WindowsAndMessaging::SendMessageW;
    let mut found = None;
    for index in 0..columns {
        let mut item = HDITEMW {
            mask: HDI_FORMAT,
            ..HDITEMW::default()
        };
        // SAFETY: A plain query of the live header.
        unsafe { SendMessageW(header, HDM_GETITEMW, index, &mut item as *mut _ as isize) };
        if item.fmt & (HDF_SORTUP | HDF_SORTDOWN) != 0 {
            assert!(found.is_none(), "two sorted columns");
            found = Some((format!("c{index}"), item.fmt & HDF_SORTUP != 0));
        }
    }
    found
}

// data-3: an arrange with no grid change copied every cell into a new
// automation snapshot and queried each visible cell's rectangle.
// Measured with 200x5: uia-snapshot=1000 list-message=113. Budget: no
// copies, two queries per column and five for the whole grid.
#[test]
fn unchanged_grid_arrange_rebuilds_no_automation_snapshot() {
    let columns = 5;
    let mut grid = Report::default();
    let mut host = mount(|c, ids| grid = report(c, ids, "ui-data-grid", 200, columns));
    let work = host.resync();
    let messages = messages_to(&host, Op::ListMessage, grid.id);
    work.at_most(&[(Op::UiaSnapshot, 0)]);
    assert!(
        messages <= 2 * columns as u64 + 5,
        "{messages} grid messages for an unchanged arrange\n{work}"
    );
}

// data-10: moving one cell invalidated the whole grid. Measured:
// invalidate=1. Budget: the old and the new focus rectangle.
#[test]
fn moving_one_cell_invalidates_two_focus_rects() {
    let mut grid = Report::default();
    let mut host = mount(|c, ids| grid = report(c, ids, "ui-data-grid", 20, 4));
    let key = host.tree.key(grid.id).unwrap();
    crate::native::take_invalidated();
    let work = host.measure(|host| {
        let (hwnd, grid) = host.surface_mut().grid_mut(key).unwrap();
        grid.navigate(hwnd, VK_RIGHT, false).unwrap();
    });
    work.at_most(&[
        (Op::Invalidate, 0),
        (Op::InvalidateErase, 0),
        (Op::InvalidateRect, 2),
    ]);
    let rects = crate::native::take_invalidated();
    assert!(!rects.is_empty(), "the focus rectangle was not repainted");
    // SAFETY: `host.window()` is a live window owned by `TestHost`.
    let dpi = unsafe { windows_sys::Win32::UI::HiDpi::GetDpiForWindow(host.window()) }.max(96);
    for (_, rect) in rects {
        let height = rect.bottom - rect.top;
        assert!(
            height <= crate::layout::scale(dpi, 40),
            "a {height} px invalidation is taller than one row"
        );
    }
}

/// Seeded via `oracle::rng::seed()` (so `ROC_HOST_SEED` replays or varies runs).
struct Random(crate::oracle::rng::Rng);

impl Random {
    fn new(salt: u64) -> Self {
        Self(crate::oracle::rng::Rng::seeded(salt))
    }

    fn below(&mut self, n: usize) -> usize {
        self.0.index(n)
    }
}

// data-3: automation bounds now follow from one geometry read per
// arrange. After random scrolls and resizes, every cell's derived
// rectangle equals the one the grid used to query cell by cell.
#[test]
fn derived_grid_bounds_match_per_cell_queries() {
    use windows_sys::Win32::UI::Controls::{LVM_ENSUREVISIBLE, LVM_SCROLL};
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        SWP_NOACTIVATE, SWP_NOMOVE, SWP_NOZORDER, SendMessageW,
    };
    let (rows, columns) = (60, 6);
    let mut grid = Report::default();
    let host = mount(|c, ids| grid = report(c, ids, "ui-data-grid", rows, columns));
    let hwnd = host.handle(grid.id);
    let mut random = Random::new(0x5DEE_CE66_D1CE_4E5B);
    let mut seen = 0;
    for step in 0..300 {
        // SAFETY: The list view is live on this thread and takes scalar arguments.
        unsafe {
            match random.below(4) {
                0 => {
                    let (dx, dy) = (
                        random.below(400) as isize - 200,
                        random.below(600) as isize - 300,
                    );
                    SendMessageW(hwnd, LVM_SCROLL, dx as usize, dy);
                }
                1 => {
                    SendMessageW(hwnd, LVM_ENSUREVISIBLE, random.below(rows), 0);
                }
                _ => {
                    let (width, height) = (60 + random.below(500), 40 + random.below(400));
                    crate::native::set_window_pos(
                        hwnd,
                        std::ptr::null_mut(),
                        0,
                        0,
                        width as i32,
                        height as i32,
                        SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE,
                    );
                }
            }
        }
        seen += crate::controls::grid::derived_bounds_match_queried(hwnd, rows, columns)
            .unwrap_or_else(|error| panic!("step {step}: {error}"));
    }
    assert!(seen > 1000, "only {seen} visible cells were compared");
}

const TEXTS: [&str; 5] = ["", "a", "bb", "Été 東京", "a longer cell"];

/// Distinct keys from a pool of 16 in a random order, each with a
/// random text per column.
fn random_rows(random: &mut Random, columns: usize) -> Vec<(String, Vec<&'static str>)> {
    let mut keys: Vec<usize> = (0..16).filter(|_| random.below(3) != 0).collect();
    for index in (1..keys.len()).rev() {
        keys.swap(index, random.below(index + 1));
    }
    keys.into_iter()
        .map(|key| {
            let texts = (0..columns)
                .map(|_| TEXTS[random.below(TEXTS.len())])
                .collect();
            (format!("r{key}"), texts)
        })
        .collect()
}

/// Every cell text the native list view holds, row by row.
fn native_rows(hwnd: HWND, columns: usize) -> Vec<Vec<String>> {
    use windows_sys::Win32::UI::Controls::{LVITEMW, LVM_GETITEMCOUNT, LVM_GETITEMTEXTW};
    use windows_sys::Win32::UI::WindowsAndMessaging::SendMessageW;
    // SAFETY: The list view is live on this thread and writes within
    // the buffer each LVITEMW describes.
    unsafe {
        let count = SendMessageW(hwnd, LVM_GETITEMCOUNT, 0, 0) as usize;
        (0..count)
            .map(|row| {
                (0..columns)
                    .map(|column| {
                        let mut buffer = [0u16; 128];
                        let mut item = LVITEMW {
                            iSubItem: column as i32,
                            pszText: buffer.as_mut_ptr(),
                            cchTextMax: buffer.len() as i32,
                            ..LVITEMW::default()
                        };
                        let length =
                            SendMessageW(hwnd, LVM_GETITEMTEXTW, row, &mut item as *mut _ as isize)
                                as usize;
                        String::from_utf16_lossy(&buffer[..length])
                    })
                    .collect()
            })
            .collect()
    }
}

fn native_selection(hwnd: HWND) -> isize {
    use windows_sys::Win32::UI::Controls::{LVM_GETNEXTITEM, LVNI_SELECTED};
    // SAFETY: A plain query of the live list view.
    unsafe {
        windows_sys::Win32::UI::WindowsAndMessaging::SendMessageW(
            hwnd,
            LVM_GETNEXTITEM,
            usize::MAX,
            LVNI_SELECTED as isize,
        )
    }
}

fn list_messages(work: &Work) -> u64 {
    work.get(Op::ListInsert) + work.get(Op::ListDelete) + work.get(Op::ListSetText)
}

// The native model test for data-6: random reports synced one after
// another hold the same native rows and selection as a fresh mount of
// each, and never send more insert, delete and text messages than
// clearing the list and inserting every row.
#[test]
fn random_list_changes_match_a_fresh_mount() {
    let columns = 3;
    let mut random = Random::new(0x0123_4567_89AB_CDEF);
    let mut list = Report::default();
    let mut ids = Ids::default();
    let mut host = mount(|c, more| {
        list = report(c, more, "ui-list-view", 0, columns);
        ids = Ids(more.0 + 100_000);
    });
    let hwnd = host.handle(list.id);
    let mut mounted: Vec<u32> = Vec::new();
    let mut old_len = 0;
    let (mut saved, mut steps) = (0, 0);
    for step in 0..150 {
        let rows = random_rows(&mut random, columns);
        let selected = (!rows.is_empty() && random.below(3) != 0)
            .then(|| rows[random.below(rows.len())].0.clone());
        let build = |c: &mut Commands, ids: &mut Ids, parent: u32| {
            rows.iter()
                .map(|(key, texts)| {
                    let row = ids.next();
                    c.element(row, parent, 0, "ui-list-row")
                        .attr(row, "list-key", Some(key));
                    for (column, text) in texts.iter().enumerate() {
                        let cell = ids.next();
                        c.element(cell, row, 0, "ui-list-cell")
                            .attr(cell, "list-key", Some(&format!("c{column}")))
                            .text(ids.next(), cell, 0, text);
                    }
                    row
                })
                .collect::<Vec<_>>()
        };
        let work = host.apply(|c| {
            for &row in &mounted {
                c.remove(row);
            }
            mounted = build(c, &mut ids, list.id);
            c.attr(list.id, "selected", selected.as_deref());
        });
        let expected: Vec<Vec<String>> = rows
            .iter()
            .map(|(_, texts)| texts.iter().map(|text| (*text).to_owned()).collect())
            .collect();
        let native = native_rows(hwnd, columns);
        assert_eq!(native, expected, "step {step}");
        let selection = selected
            .as_ref()
            .and_then(|key| rows.iter().position(|(row, _)| row == key))
            .map_or(-1, |index| index as isize);
        assert_eq!(native_selection(hwnd), selection, "step {step}");
        let rebuild = u64::from(old_len > 0)
            + rows
                .iter()
                .map(|(_, texts)| {
                    1 + texts[1..].iter().filter(|text| !text.is_empty()).count() as u64
                })
                .sum::<u64>();
        let messages = list_messages(&work);
        assert!(
            messages <= rebuild,
            "step {step}: {messages} > {rebuild}\n{work}"
        );
        saved += rebuild - messages;
        old_len = rows.len();
        if step % 15 == 0 {
            let mut fresh_list = Report::default();
            let mut fresh_ids = Ids::default();
            let fresh = mount(|c, more| {
                fresh_list = report(c, more, "ui-list-view", 0, columns);
                fresh_ids = Ids(more.0);
                build(c, &mut fresh_ids, fresh_list.id);
                c.attr(fresh_list.id, "selected", selected.as_deref());
            });
            let fresh_hwnd = fresh.handle(fresh_list.id);
            assert_eq!(native_rows(fresh_hwnd, columns), native, "step {step}");
            assert_eq!(native_selection(fresh_hwnd), selection, "step {step}");
        }
        steps += 1;
    }
    assert!(steps == 150 && saved > 0);
}

/// The labels and selected index a native option list or tab strip holds.
fn native_choices(hwnd: HWND, tag: &str) -> (Vec<String>, isize) {
    use windows_sys::Win32::UI::Controls::{
        TCIF_TEXT, TCITEMW, TCM_GETCURSEL, TCM_GETITEMCOUNT, TCM_GETITEMW,
    };
    use windows_sys::Win32::UI::WindowsAndMessaging::*;
    // SAFETY: The control is live on this thread and writes within the
    // buffers it is given.
    unsafe {
        let (count, cursel) = match tag {
            "ui-list-box" => (LB_GETCOUNT, LB_GETCURSEL),
            "ui-combo-box" => (CB_GETCOUNT, CB_GETCURSEL),
            _ => (TCM_GETITEMCOUNT, TCM_GETCURSEL),
        };
        let labels = (0..SendMessageW(hwnd, count, 0, 0) as usize)
            .map(|index| {
                let mut buffer = [0u16; 128];
                let length = match tag {
                    "ui-list-box" => {
                        SendMessageW(hwnd, LB_GETTEXT, index, buffer.as_mut_ptr() as isize)
                    }
                    "ui-combo-box" => {
                        SendMessageW(hwnd, CB_GETLBTEXT, index, buffer.as_mut_ptr() as isize)
                    }
                    _ => {
                        let mut item = TCITEMW {
                            mask: TCIF_TEXT,
                            pszText: buffer.as_mut_ptr(),
                            cchTextMax: buffer.len() as i32,
                            ..TCITEMW::default()
                        };
                        SendMessageW(hwnd, TCM_GETITEMW, index, &mut item as *mut _ as isize);
                        buffer.iter().position(|&unit| unit == 0).unwrap() as isize
                    }
                };
                String::from_utf16_lossy(&buffer[..length.max(0) as usize])
            })
            .collect();
        (labels, SendMessageW(hwnd, cursel, 0, 0))
    }
}

// The native model test for data-7: random option lists and tab
// strips synced one after another hold the same labels and selection
// as a fresh mount, with no more messages than clearing and inserting.
#[test]
fn random_choice_changes_match_a_fresh_mount() {
    let labels = ["Alpha", "Beta", "", "Été", "Option"];
    for tag in ["ui-list-box", "ui-combo-box", "ui-tabs"] {
        let mut random = Random::new(0xA076_1D64_78BD_642F);
        let mut owner = (0, Vec::new());
        let mut ids = Ids::default();
        let mut host = mount(|c, more| {
            owner = choices(c, more, tag, 1);
            ids = Ids(more.0 + 100_000);
        });
        let hwnd = host.handle(owner.0);
        let mut mounted = owner.1.clone();
        let mut old_len = 1;
        for step in 0..120 {
            let mut keys: Vec<usize> = (0..12).filter(|_| random.below(3) != 0).collect();
            for index in (1..keys.len()).rev() {
                keys.swap(index, random.below(index + 1));
            }
            if keys.is_empty() {
                keys.push(0);
            }
            let options: Vec<_> = keys
                .iter()
                .map(|key| (format!("k{key}"), labels[random.below(labels.len())]))
                .collect();
            let selected = if tag == "ui-tabs" || random.below(3) != 0 {
                Some(options[random.below(options.len())].0.clone())
            } else {
                None
            };
            let build = |c: &mut Commands, ids: &mut Ids, parent: u32| {
                options
                    .iter()
                    .map(|(key, label)| {
                        let node = ids.next();
                        c.element(node, parent, 0, "ui-choice")
                            .attr(node, "key", Some(key))
                            .attr(node, "label", Some(label));
                        node
                    })
                    .collect::<Vec<_>>()
            };
            let work = host.apply(|c| {
                for &node in &mounted {
                    c.remove(node);
                }
                mounted = build(c, &mut ids, owner.0);
                c.attr(owner.0, "selected", selected.as_deref());
            });
            let expected: Vec<String> = options
                .iter()
                .map(|(_, label)| (*label).to_owned())
                .collect();
            let selection = selected
                .as_ref()
                .and_then(|key| options.iter().position(|(option, _)| option == key))
                .map_or(-1, |index| index as isize);
            let native = native_choices(hwnd, tag);
            assert_eq!(native, (expected, selection), "{tag} step {step}");
            let rebuild = u64::from(old_len > 0) + options.len() as u64;
            let messages =
                work.get(Op::ChoiceInsert) + work.get(Op::ChoiceDelete) + work.get(Op::ChoiceSet);
            assert!(
                messages <= rebuild,
                "{tag} step {step}: {messages} > {rebuild}\n{work}"
            );
            old_len = options.len();
            if step % 20 == 0 {
                let mut fresh_owner = 0;
                let fresh = mount(|c, more| {
                    let id = more.next();
                    c.element(id, STACK, 0, tag)
                        .attr(id, "label", Some("Pick"))
                        .attr(id, "selected", selected.as_deref());
                    build(c, more, id);
                    if tag == "ui-tabs" {
                        let panel = more.next();
                        c.element(panel, id, 0, "ui-tab-panel");
                    }
                    fresh_owner = id;
                });
                assert_eq!(
                    native_choices(fresh.handle(fresh_owner), tag),
                    native,
                    "{tag} step {step}"
                );
            }
        }
    }
}

/// One native tree item: its depth, label, and expansion if a branch.
type NativeTreeItem = (usize, String, Option<bool>);

/// The native tree as (depth, label, expanded) in display order, with
/// expansion reported for branches only, and the caret's label.
fn native_tree(hwnd: HWND) -> (Vec<NativeTreeItem>, Option<String>) {
    use windows_sys::Win32::UI::Controls::*;
    use windows_sys::Win32::UI::WindowsAndMessaging::SendMessageW;
    let next = |relation: u32, item: isize| {
        // SAFETY: A plain query of the live tree.
        unsafe { SendMessageW(hwnd, TVM_GETNEXTITEM, relation as usize, item) }
    };
    let label = |item: isize| {
        let mut buffer = [0u16; 128];
        let mut native = TVITEMW {
            mask: TVIF_TEXT | TVIF_STATE,
            hItem: item,
            stateMask: TVIS_EXPANDED,
            pszText: buffer.as_mut_ptr(),
            cchTextMax: buffer.len() as i32,
            ..TVITEMW::default()
        };
        // SAFETY: The tree writes within the buffer the item describes.
        unsafe { SendMessageW(hwnd, TVM_GETITEMW, 0, &mut native as *mut _ as isize) };
        let length = buffer.iter().position(|&unit| unit == 0).unwrap();
        (
            String::from_utf16_lossy(&buffer[..length]),
            native.state & TVIS_EXPANDED != 0,
        )
    };
    let mut items = Vec::new();
    let mut pending = vec![(0, next(TVGN_ROOT, 0))];
    while let Some((depth, item)) = pending.pop() {
        if item == 0 {
            continue;
        }
        let (text, expanded) = label(item);
        let child = next(TVGN_CHILD, item);
        items.push((depth, text, (child != 0).then_some(expanded)));
        pending.push((depth, next(TVGN_NEXT, item)));
        pending.push((depth + 1, child));
    }
    let caret = next(TVGN_CARET, 0);
    (items, (caret != 0).then(|| label(caret).0))
}

// data-8: the tree now restores only branches whose expansion could
// differ. After random trees, expansions and selections, the native
// tree's structure, labels, branch expansion and caret equal a fresh
// mount of the same tree.
#[test]
fn random_tree_changes_match_a_fresh_mount() {
    let mut random = Random::new(0x94D0_49BB_1331_11EB);
    let mut owner = 0;
    let mut ids = Ids::default();
    let mut host = mount(|c, more| {
        owner = tree(c, more, 0).0;
        ids = Ids(more.0 + 100_000);
    });
    let hwnd = host.handle(owner);
    let mut mounted: Vec<u32> = Vec::new();
    let mut expanded = [false; 10];
    for step in 0..200 {
        // Keep most of the shape between steps so handles are retained.
        let count = 1 + random.below(10);
        let nodes: Vec<(usize, Option<usize>)> = (0..count)
            .map(|node| {
                (
                    node,
                    (node > 0 && random.below(3) != 0).then(|| random.below(node)),
                )
            })
            .collect();
        for flag in &mut expanded {
            if random.below(3) == 0 {
                *flag = !*flag;
            }
        }
        let selected = (random.below(3) != 0).then(|| format!("n{}", random.below(count)));
        let build = |c: &mut Commands, ids: &mut Ids, parent: u32| {
            nodes
                .iter()
                .map(|&(node, of)| {
                    let id = ids.next();
                    c.element(id, parent, 0, "ui-tree-node")
                        .attr(id, "key", Some(&format!("n{node}")))
                        .attr(id, "label", Some(&format!("Node {node} {}", step % 3)))
                        .attr(
                            id,
                            "parent",
                            Some(&of.map_or(String::new(), |of| format!("1n{of}"))),
                        )
                        .attr(
                            id,
                            "expanded",
                            Some(if expanded[node] { "true" } else { "false" }),
                        );
                    id
                })
                .collect::<Vec<_>>()
        };
        host.apply(|c| {
            for &node in &mounted {
                c.remove(node);
            }
            mounted = build(c, &mut ids, owner);
            c.attr(owner, "selected", selected.as_deref());
        });
        let native = native_tree(hwnd);
        let mut fresh_owner = 0;
        let fresh = mount(|c, more| {
            fresh_owner = tree(c, more, 0).0;
            build(c, more, fresh_owner);
            c.attr(fresh_owner, "selected", selected.as_deref());
        });
        assert_eq!(
            native,
            native_tree(fresh.handle(fresh_owner)),
            "step {step}"
        );
        assert_eq!(native.0.len(), count, "step {step}");
    }
}

/// A column of `n` buttons, ids from 10, about 38 pixels apart.
fn tall(c: &mut Commands, n: u32) {
    c.element(3, CONTENT, 0, "ui-vstack");
    for i in 0..n {
        let id = 10 + 2 * i;
        c.element(id, 3, 0, "ui-button").text(id + 1, id, 0, "Act");
    }
}

/// Every control of the last arrange sits where its layout puts it at
/// scroll position `at`, or, where SetWindowPos cannot put it, off the
/// page with its wanted place recorded. Returns how many are far.
fn assert_in_place(host: &TestHost, at: i32, page: i32, context: &str) -> usize {
    use windows_sys::Win32::Foundation::RECT;
    use windows_sys::Win32::Graphics::Gdi::MapWindowPoints;
    use windows_sys::Win32::UI::WindowsAndMessaging::GetWindowRect;
    let mut far = 0;
    for placement in host.surface().placements() {
        let handle = host.surface().spec_handle(placement.key).unwrap();
        let mut rect = RECT::default();
        // SAFETY: The control is live on this thread; a RECT is two POINTs.
        unsafe {
            GetWindowRect(handle, &mut rect);
            MapWindowPoints(
                std::ptr::null_mut(),
                host.window(),
                (&mut rect as *mut RECT).cast(),
                2,
            );
        }
        let wanted = placement.y - at;
        let size = (rect.right - rect.left, rect.bottom - rect.top);
        assert_eq!(
            (rect.left, size),
            (placement.x, (placement.width, placement.height)),
            "{context}: {placement:?}"
        );
        // A scroll can carry a control beyond the clamp exactly.
        if (-32_768..=32_767).contains(&wanted) || rect.top == wanted {
            assert_eq!(rect.top, wanted, "{context}: {placement:?}");
        } else {
            far += 1;
            assert!(
                rect.top >= page || rect.bottom <= 0,
                "{context}: far {placement:?} shows at {}",
                rect.top
            );
            assert_eq!(
                crate::view::far_origin(handle),
                Some((placement.x, wanted)),
                "{context}: {placement:?}"
            );
        }
    }
    far
}

// layout-6 (fixed): SetWindowPos clamps a child's top to 32,767, so in
// content taller than that every control below the clamp sat at it.
// Arrange read the clamped place back, saw it differ and moved every
// one of them again on every change (breadth at 4,000 rows:
// set-window-pos=6515, all redundant), and a scroll then carried them
// all to the same wrong place, leaving the bottom of the window empty.
// Now a far control is parked at the clamp, a change moves only the
// controls whose placement changed, and a scroll moves each far control
// that comes within reach to its place.
#[test]
fn content_taller_than_the_native_limit_stays_in_place() {
    let n = 2700;
    let mut host = TestHost::mount(LIGHT, |c| tall(c, n));
    host.resync();
    let bottom = host
        .surface()
        .placements()
        .iter()
        .map(|placement| placement.y + placement.height)
        .max()
        .unwrap();
    assert!(bottom > 100_000, "the column is {bottom} pixels tall");
    let (_, page) = host.surface_mut().scroll_for_tests(0).unwrap();
    assert!(assert_in_place(&host, 0, page, "mounted") > 1000);
    // A wider caption on the first button moves only that button.
    let work = host.apply(|c| {
        c.set_text(11, "Act at once");
    });
    work.at_most(&[
        (Op::SetWindowPos, 1),
        (Op::SetWindowPosRedundant, 0),
        (Op::LayoutVisit, 4),
    ]);
    for position in [18, 40_000, 99_000, i32::MAX, 50_123, 0, 70_000, 33_000] {
        let (at, page) = host.surface_mut().scroll_for_tests(position).unwrap();
        assert_in_place(&host, at, page, &format!("scrolled to {position}"));
    }
    // A change while scrolled far down places what it changed exactly.
    let last = 10 + 2 * (n - 1);
    let (_, page) = host.surface_mut().scroll_for_tests(i32::MAX).unwrap();
    host.apply(|c| {
        c.set_text(last + 1, "Act at the end");
    })
    .at_most(&[(Op::SetWindowPos, 1), (Op::SetWindowPosRedundant, 0)]);
    let (at, _) = host.surface_mut().scroll_for_tests(i32::MAX).unwrap();
    assert_in_place(&host, at, page, "changed at the bottom");
    // Removing the first rows pulls every control up.
    host.apply(|c| {
        for i in 0..200 {
            c.remove(10 + 2 * i);
        }
    });
    let (at, page) = host.surface_mut().scroll_for_tests(at).unwrap();
    assert_in_place(&host, at, page, "after removing rows");
    // A full arrange agrees and moves nothing.
    host.arrange().at_most(&[(Op::SetWindowPos, 0)]);
}

// data-1 / data-3: one cell change re-read and re-scanned the whole
// collection. Measured with the bench's 100k-row list: collection-scan
// 500,006 and list-read 200,002 for one changed row, and a grid's
// uia-snapshot grew with its rows (512 at 128 rows, 4096 at 1024).
// Now a cell change reads its row, scans nothing and copies one cell
// into the grid's automation table, at every size.
#[test]
fn one_cell_change_does_constant_collection_work() {
    let ops = [Op::ListRead, Op::CollectionScan, Op::UiaSnapshot];
    let columns = 3;
    // A list of n rows beside a grid of n / 4, up to the grid's limit.
    let measure = |n: usize| {
        let (mut list, mut grid) = (Report::default(), Report::default());
        let grid_rows = (n / 4).min(1024);
        let mut host = mount(|c, ids| {
            list = report(c, ids, "ui-list-view", n, columns);
            grid = report(c, ids, "ui-data-grid", grid_rows, columns);
        });
        host.apply(|c| {
            c.set_text(list.texts[n / 2][1], "Changed")
                .set_text(grid.texts[grid_rows / 2][1], "Changed");
        })
    };
    let works: BTreeMap<usize, Work> = [1000, 2000, 4000]
        .into_iter()
        .map(|n| (n, measure(n)))
        .collect();
    for op in ops {
        crate::oracle::scale::assert_scales(
            &format!("one cell change: {}", op.name()),
            1000,
            crate::oracle::scale::CONSTANT,
            |n| works[&n].get(op),
        );
    }
    // A 10k-row list and a full grid: two rows read, one cell copied.
    let work = measure(10_000);
    work.at_most(&[
        (Op::ListRead, 2 * columns as u64),
        (Op::CollectionScan, 0),
        (Op::UiaSnapshot, 1),
        (Op::ListSetText, 2),
        (Op::ListInsert, 0),
        (Op::ListDelete, 0),
    ]);
}

// budget sentry: one option or tree node inserted, removed or moved
// flattened the whole collection and compared it end to end with the
// old one. Seen in a real app with ~255 items: collection-scan=514 for
// 11 changed nodes. Budget: a structural edit scans the items it
// touched and their nearest unchanged neighbours, at every size.
#[test]
fn structural_edits_scan_only_what_changed() {
    #[derive(Clone, Copy, Debug)]
    enum Shape {
        Options,
        Tree,
        Rows,
    }
    let measure = |shape: Shape, n: usize| {
        let mut items = Vec::new();
        let mut owner = 0;
        let mut ids = Ids::default();
        let mut host = mount(|c, more| {
            match shape {
                Shape::Options => (owner, items) = choices(c, more, "ui-list-box", n),
                Shape::Tree => (owner, items) = tree(c, more, n / 2),
                Shape::Rows => {
                    let list = report(c, more, "ui-list-view", n, 2);
                    (owner, items) = (list.id, list.rows);
                }
            }
            ids = Ids(more.0 + 100_000);
        });
        let mut total = 0;
        // An insert in the middle.
        total += host
            .apply(|c| {
                let node = ids.next();
                match shape {
                    Shape::Options => {
                        c.element(node, owner, items[n / 2], "ui-choice")
                            .attr(node, "key", Some("new"))
                            .attr(node, "label", Some("New"));
                    }
                    Shape::Tree => {
                        c.element(node, owner, items[n / 4], "ui-tree-node")
                            .attr(node, "key", Some("new"))
                            .attr(node, "label", Some("New"))
                            .attr(node, "parent", Some(""))
                            .attr(node, "expanded", Some("false"));
                    }
                    Shape::Rows => {
                        let (row, _) = report_row(c, &mut ids, owner, false, 999, 2);
                        c.attr(row, "list-key", Some("new"))
                            .move_before(row, items[n / 2]);
                    }
                }
            })
            .get(Op::CollectionScan);
        // A removal elsewhere: a leaf, so the tree keeps its shape.
        let doomed = match shape {
            Shape::Tree => items[n / 8] + 1,
            _ => items[n / 4],
        };
        total += host
            .apply(|c| {
                c.remove(doomed);
            })
            .get(Op::CollectionScan);
        // A move: a late item before an early one, or in the tree a
        // branch before the leaf of the branch above it.
        let (moved, before) = match shape {
            Shape::Tree => (items[n / 4], items[n / 4 - 1] + 1),
            _ => (items[3 * n / 4], items[n / 8]),
        };
        total += host
            .apply(|c| {
                c.move_before(moved, before);
            })
            .get(Op::CollectionScan);
        total
    };
    for shape in [Shape::Options, Shape::Tree, Shape::Rows] {
        let points = crate::oracle::scale::assert_scales(
            &format!("{shape:?}: one insert, removal and move: collection-scan"),
            400,
            crate::oracle::scale::CONSTANT,
            |n| measure(shape, n),
        );
        if std::env::var_os("ROC_HOST_TEST_REPORT").is_some() {
            eprintln!("{shape:?}: collection-scan {points:?}");
        }
    }
}

// A run of new rows must not place each row by walking back over every
// new row before it, which would scan 1,325 nodes for 50 rows. Budget:
// a step or two per new row, so a run of n / 8 grows linearly with n.
#[test]
fn a_run_of_inserts_scans_each_once() {
    let measure = |n: usize| {
        let mut list = Report::default();
        let mut ids = Ids::default();
        let mut host = mount(|c, more| {
            list = report(c, more, "ui-list-view", n, 2);
            ids = Ids(more.0 + 100_000);
        });
        host.apply(|c| {
            for row in 0..n / 8 {
                let (node, _) = report_row(c, &mut ids, list.id, false, n + row, 2);
                c.attr(node, "list-key", Some(&format!("new{row}")))
                    .move_before(node, list.rows[n / 2]);
            }
        })
        .get(Op::CollectionScan)
    };
    let points = crate::oracle::scale::assert_scales(
        "a run of n / 8 inserts: collection-scan",
        400,
        crate::oracle::scale::LINEAR,
        measure,
    );
    if std::env::var_os("ROC_HOST_TEST_REPORT").is_some() {
        eprintln!("run of inserts: collection-scan {points:?}");
    }
}

/// One mounted row of a random report: its element, key, cell and
/// text elements, texts and feedback.
#[derive(Clone)]
struct ModelRow {
    id: u32,
    key: String,
    cells: Vec<u32>,
    texts: Vec<u32>,
    values: Vec<&'static str>,
    feedback: Vec<&'static str>,
}

/// Add a report row before `before` (0 for the end).
fn add_row(c: &mut Commands, ids: &mut Ids, parent: u32, before: u32, row: &mut ModelRow) {
    let grid_row = row.key.is_empty();
    let (row_tag, cell_tag) = if grid_row {
        ("ui-grid-row", "ui-grid-cell")
    } else {
        ("ui-list-row", "ui-list-cell")
    };
    row.id = ids.next();
    c.element(row.id, parent, before, row_tag);
    if !grid_row {
        c.attr(row.id, "list-key", Some(&row.key));
    }
    row.cells.clear();
    row.texts.clear();
    for (column, value) in row.values.iter().enumerate() {
        let cell = ids.next();
        c.element(cell, row.id, 0, cell_tag)
            .attr(cell, "list-key", Some(&format!("c{column}")));
        if grid_row {
            c.listen(cell, 7, "grid-commit");
            if !row.feedback[column].is_empty() {
                c.attr(cell, "feedback", Some(row.feedback[column]));
            }
        }
        let text = ids.next();
        c.text(text, cell, 0, value);
        row.cells.push(cell);
        row.texts.push(text);
    }
}

// data-1: batches that edit cells, keys and feedback in place and
// insert, remove and move a few rows read only the rows they touch,
// and leave the same native rows, selection and grid automation table
// as a fresh mount of the same report.
#[test]
fn random_row_edits_match_a_fresh_mount() {
    let columns = 3;
    for tag in ["ui-list-view", "ui-data-grid"] {
        let grid = tag == "ui-data-grid";
        let mut random = Random::new(0x2F7B_1C3D_5E6F_7A8B);
        let mut list = Report::default();
        let mut ids = Ids::default();
        let mut host = mount(|c, more| {
            list = report(c, more, tag, 0, columns);
            ids = Ids(more.0 + 100_000);
        });
        let hwnd = host.handle(list.id);
        let key = host.tree.key(list.id).unwrap();
        let mut rows: Vec<ModelRow> = Vec::new();
        let mut next_key = 0;
        let fresh_row = |random: &mut Random, next_key: &mut usize| {
            *next_key += 1;
            ModelRow {
                id: 0,
                key: if grid {
                    String::new()
                } else {
                    format!("r{next_key}")
                },
                cells: Vec::new(),
                texts: Vec::new(),
                values: (0..columns)
                    .map(|_| TEXTS[random.below(TEXTS.len())])
                    .collect(),
                feedback: (0..columns)
                    .map(|_| ["", "", "Too long"][random.below(3)])
                    .collect(),
            }
        };
        let mut selected: Option<String> = None;
        for step in 0..240 {
            let mut in_place = true;
            let work = host.apply(|c| {
                if step == 0 {
                    for _ in 0..10 {
                        let mut row = fresh_row(&mut random, &mut next_key);
                        add_row(c, &mut ids, list.id, 0, &mut row);
                        rows.push(row);
                    }
                    in_place = false;
                }
                for _ in 0..1 + random.below(3) {
                    let operation = random.below(8);
                    if rows.is_empty() && operation >= 1 {
                        continue;
                    }
                    match operation {
                        0 => {
                            let at = random.below(rows.len() + 1);
                            let before = rows.get(at).map_or(0, |row| row.id);
                            let mut row = fresh_row(&mut random, &mut next_key);
                            add_row(c, &mut ids, list.id, before, &mut row);
                            rows.insert(at, row);
                            in_place = false;
                        }
                        1 => {
                            let row = rows.remove(random.below(rows.len()));
                            c.remove(row.id);
                            in_place = false;
                        }
                        2 => {
                            let row = rows.remove(random.below(rows.len()));
                            let at = random.below(rows.len() + 1);
                            c.move_before(row.id, rows.get(at).map_or(0, |row| row.id));
                            rows.insert(at, row);
                            in_place = false;
                        }
                        3 if !grid => {
                            next_key += 1;
                            let row = random.below(rows.len());
                            rows[row].key = format!("r{next_key}");
                            c.attr(rows[row].id, "list-key", Some(&rows[row].key));
                        }
                        3 | 4 if grid => {
                            let at = random.below(rows.len());
                            let row = &mut rows[at];
                            let column = random.below(columns);
                            row.feedback[column] = ["", "Invalid", "Too long"][random.below(3)];
                            let value = Some(row.feedback[column]).filter(|f| !f.is_empty());
                            c.attr(row.cells[column], "feedback", value);
                        }
                        5 if !grid => {
                            selected = (random.below(3) != 0)
                                .then(|| rows[random.below(rows.len())].key.clone());
                            c.attr(list.id, "selected", selected.as_deref());
                        }
                        _ => {
                            let at = random.below(rows.len());
                            let row = &mut rows[at];
                            let column = random.below(columns);
                            row.values[column] = TEXTS[random.below(TEXTS.len())];
                            c.set_text(row.texts[column], row.values[column]);
                        }
                    }
                }
            });
            if in_place {
                // At most three rows, each read once.
                assert!(
                    work.get(Op::ListRead) <= 3 * columns as u64,
                    "{tag} step {step}: {work}"
                );
                assert_eq!(work.get(Op::CollectionScan), 0, "{tag} step {step}");
            }
            if selected
                .as_ref()
                .is_some_and(|key| !rows.iter().any(|row| row.key == *key))
            {
                selected = None;
            }
            let expected: Vec<Vec<String>> = rows
                .iter()
                .map(|row| row.values.iter().map(|text| (*text).to_owned()).collect())
                .collect();
            let native = native_rows(hwnd, columns);
            assert_eq!(native, expected, "{tag} step {step}");
            if grid {
                let (_, mounted) = host.surface_mut().grid_mut(key).unwrap();
                mounted
                    .check_automation()
                    .unwrap_or_else(|error| panic!("{tag} step {step}: {error}"));
            } else {
                let selection = selected
                    .as_ref()
                    .and_then(|key| rows.iter().position(|row| row.key == *key))
                    .map_or(-1, |index| index as isize);
                assert_eq!(native_selection(hwnd), selection, "{tag} step {step}");
            }
            if step % 20 == 19 {
                let mut fresh_list = Report::default();
                let fresh = mount(|c, more| {
                    fresh_list = report(c, more, tag, 0, columns);
                    for row in &rows {
                        add_row(c, more, fresh_list.id, 0, &mut row.clone());
                    }
                    if !grid {
                        c.attr(fresh_list.id, "selected", selected.as_deref());
                    }
                });
                let fresh_hwnd = fresh.handle(fresh_list.id);
                assert_eq!(
                    native_rows(fresh_hwnd, columns),
                    native,
                    "{tag} step {step}"
                );
                // A grid keeps its active cell; a fresh one starts at
                // the first row.
                if !grid {
                    assert_eq!(
                        native_selection(fresh_hwnd),
                        native_selection(hwnd),
                        "{tag} step {step}"
                    );
                }
            }
        }
    }
}

/// One node of a random tree: its element, key, label, parent key and
/// expansion.
#[derive(Clone)]
struct ModelNode {
    id: u32,
    key: String,
    label: String,
    parent: Option<String>,
    expanded: bool,
}

fn add_node(c: &mut Commands, ids: &mut Ids, owner: u32, before: u32, node: &mut ModelNode) {
    node.id = ids.next();
    let parent = node
        .parent
        .as_ref()
        .map_or(String::new(), |key| format!("1{key}"));
    c.element(node.id, owner, before, "ui-tree-node")
        .attr(node.id, "key", Some(&node.key))
        .attr(node.id, "label", Some(&node.label))
        .attr(node.id, "parent", Some(&parent))
        .attr(
            node.id,
            "expanded",
            Some(if node.expanded { "true" } else { "false" }),
        );
}

// data-8: batches that relabel, expand and collapse nodes in place,
// and insert, remove, move and reparent a few, leave the same native
// tree as a fresh mount. The in-place batches read only the nodes
// they touch.
#[test]
fn random_tree_edits_match_a_fresh_mount() {
    let mut random = Random::new(0x7C15_9E37_79B9_4A7F);
    let mut owner = 0;
    let mut ids = Ids::default();
    let mut host = mount(|c, more| {
        owner = tree(c, more, 0).0;
        ids = Ids(more.0 + 100_000);
    });
    let hwnd = host.handle(owner);
    let mut nodes: Vec<ModelNode> = Vec::new();
    let mut next_key = 0;
    let mut selected: Option<String> = None;
    for step in 0..200 {
        let mut in_place = step > 0;
        let work = host.apply(|c| {
            if step == 0 {
                for _ in 0..12 {
                    next_key += 1;
                    let parent = (!nodes.is_empty() && random.below(3) != 0)
                        .then(|| nodes[random.below(nodes.len())].key.clone());
                    let mut node = ModelNode {
                        id: 0,
                        key: format!("n{next_key}"),
                        label: format!("Node {next_key}"),
                        parent,
                        expanded: random.below(2) == 0,
                    };
                    add_node(c, &mut ids, owner, 0, &mut node);
                    nodes.push(node);
                }
            }
            for _ in 0..1 + random.below(3) {
                if nodes.is_empty() {
                    break;
                }
                let at = random.below(nodes.len());
                match random.below(9) {
                    0 => {
                        next_key += 1;
                        let parent = (random.below(3) != 0)
                            .then(|| nodes[random.below(nodes.len())].key.clone());
                        let mut node = ModelNode {
                            id: 0,
                            key: format!("n{next_key}"),
                            label: format!("New {next_key}"),
                            parent,
                            expanded: random.below(2) == 0,
                        };
                        let before = nodes.get(at).map_or(0, |node| node.id);
                        add_node(c, &mut ids, owner, before, &mut node);
                        nodes.insert(at, node);
                        in_place = false;
                    }
                    1 => {
                        // Only a leaf can go without orphaning a child.
                        let key = nodes[at].key.clone();
                        if !nodes.iter().any(|node| node.parent.as_ref() == Some(&key)) {
                            c.remove(nodes.remove(at).id);
                            in_place = false;
                        }
                    }
                    2 => {
                        let node = nodes.remove(at);
                        let to = random.below(nodes.len() + 1);
                        c.move_before(node.id, nodes.get(to).map_or(0, |node| node.id));
                        nodes.insert(to, node);
                        in_place = false;
                    }
                    3 => {
                        // Reparent onto a node outside its own subtree.
                        let key = nodes[at].key.clone();
                        let target = nodes[random.below(nodes.len())].key.clone();
                        let mut inside = false;
                        let mut candidate = Some(target.clone());
                        while let Some(ancestor) = candidate {
                            if ancestor == key {
                                inside = true;
                                break;
                            }
                            candidate = nodes
                                .iter()
                                .find(|node| node.key == ancestor)
                                .and_then(|node| node.parent.clone());
                        }
                        let parent = (random.below(3) != 0 && !inside).then_some(target);
                        nodes[at].parent = parent.clone();
                        let value = parent.map_or(String::new(), |key| format!("1{key}"));
                        c.attr(nodes[at].id, "parent", Some(&value));
                        in_place = false;
                    }
                    4 | 5 => {
                        let node = &mut nodes[at];
                        node.expanded = !node.expanded;
                        let value = if node.expanded { "true" } else { "false" };
                        c.attr(node.id, "expanded", Some(value));
                    }
                    6 => {
                        selected = (random.below(3) != 0).then(|| nodes[at].key.clone());
                        c.attr(owner, "selected", selected.as_deref());
                    }
                    _ => {
                        let node = &mut nodes[at];
                        node.label = format!("Renamed {step} {}", random.below(5));
                        c.attr(node.id, "label", Some(&node.label));
                    }
                }
            }
        });
        if in_place {
            assert!(work.get(Op::TreeRead) <= 3, "step {step}: {work}");
            assert_eq!(work.get(Op::CollectionScan), 0, "step {step}: {work}");
        }
        let native = native_tree(hwnd);
        let mut fresh_owner = 0;
        let fresh = mount(|c, more| {
            fresh_owner = tree(c, more, 0).0;
            for node in &nodes {
                add_node(c, more, fresh_owner, 0, &mut node.clone());
            }
            c.attr(fresh_owner, "selected", selected.as_deref());
        });
        assert_eq!(
            native,
            native_tree(fresh.handle(fresh_owner)),
            "step {step}"
        );
        assert_eq!(native.0.len(), nodes.len(), "step {step}");
    }
}

// data-7: batches that relabel and rekey options in place, and
// insert, remove and move a few, leave the same native options and
// selection as a fresh mount, reading only the options they touch.
#[test]
fn random_option_edits_match_a_fresh_mount() {
    let labels = ["Alpha", "Beta", "", "Été", "Option"];
    for tag in ["ui-list-box", "ui-combo-box", "ui-tabs"] {
        let mut random = Random::new(0x1B87_3593_9E37_79B9);
        let mut owner = (0, Vec::new());
        let mut ids = Ids::default();
        let mut host = mount(|c, more| {
            owner = choices(c, more, tag, 8);
            ids = Ids(more.0 + 100_000);
        });
        let hwnd = host.handle(owner.0);
        // (element, key, label), as `choices` mounted them.
        let mut options: Vec<(u32, String, String)> = (owner.1.iter().enumerate())
            .map(|(index, &id)| (id, format!("k{index}"), format!("Option {index}")))
            .collect();
        let mut next_key = 100;
        let mut selected = Some("k0".to_owned());
        for step in 0..200 {
            let mut in_place = true;
            let work = host.apply(|c| {
                for _ in 0..1 + random.below(3) {
                    let at = random.below(options.len());
                    match random.below(7) {
                        0 => {
                            next_key += 1;
                            let id = ids.next();
                            let key = format!("k{next_key}");
                            let label = labels[random.below(labels.len())];
                            let before = options[at].0;
                            c.element(id, owner.0, before, "ui-choice")
                                .attr(id, "key", Some(&key))
                                .attr(id, "label", Some(label));
                            options.insert(at, (id, key, label.to_owned()));
                            in_place = false;
                        }
                        1 if options.len() > 1 => {
                            c.remove(options.remove(at).0);
                            in_place = false;
                        }
                        2 => {
                            let option = options.remove(at);
                            let to = random.below(options.len() + 1);
                            c.move_before(option.0, options.get(to).map_or(0, |o| o.0));
                            options.insert(to, option);
                            in_place = false;
                        }
                        3 => {
                            next_key += 1;
                            options[at].1 = format!("k{next_key}");
                            c.attr(options[at].0, "key", Some(&options[at].1));
                        }
                        4 => {
                            selected = Some(options[random.below(options.len())].1.clone());
                            c.attr(owner.0, "selected", selected.as_deref());
                        }
                        _ => {
                            options[at].2 = labels[random.below(labels.len())].to_owned();
                            c.attr(options[at].0, "label", Some(&options[at].2));
                        }
                    }
                }
                // A tab strip needs a selected key from its tabs.
                if tag == "ui-tabs"
                    && !selected
                        .as_ref()
                        .is_some_and(|key| options.iter().any(|o| o.1 == *key))
                {
                    selected = Some(options[0].1.clone());
                    c.attr(owner.0, "selected", selected.as_deref());
                }
            });
            if in_place {
                assert!(work.get(Op::ChoiceRead) <= 3, "{tag} step {step}: {work}");
                assert_eq!(work.get(Op::CollectionScan), 0, "{tag} step {step}");
            }
            let expected: Vec<String> = options.iter().map(|o| o.2.clone()).collect();
            let selection = selected
                .as_ref()
                .and_then(|key| options.iter().position(|o| o.1 == *key))
                .map_or(-1, |index| index as isize);
            let native = native_choices(hwnd, tag);
            assert_eq!(native, (expected, selection), "{tag} step {step}");
            if step % 20 == 0 {
                let mut fresh_owner = 0;
                let fresh = mount(|c, more| {
                    let id = more.next();
                    c.element(id, STACK, 0, tag)
                        .attr(id, "label", Some("Pick"))
                        .attr(id, "selected", selected.as_deref());
                    for (_, key, label) in &options {
                        let node = more.next();
                        c.element(node, id, 0, "ui-choice")
                            .attr(node, "key", Some(key.as_str()))
                            .attr(node, "label", Some(label.as_str()));
                    }
                    if tag == "ui-tabs" {
                        let panel = more.next();
                        c.element(panel, id, 0, "ui-tab-panel");
                    }
                    fresh_owner = id;
                });
                assert_eq!(
                    native_choices(fresh.handle(fresh_owner), tag),
                    native,
                    "{tag} step {step}"
                );
            }
        }
    }
}

// Each case: the rows, whether they overflow the list so it shows a
// vertical scroll bar, and whether the list is added to a shown window.
// A list held hidden through the arrange that first shows it has not
// fitted its scroll bars when its columns are laid out, so the client
// width they fill is worked out, not read from the window.
#[test]
fn flex_columns_fill_exact_client_width_on_list_view_and_data_grid() {
    use windows_sys::Win32::Foundation::RECT;
    use windows_sys::Win32::UI::Controls::LVM_GETCOLUMNWIDTH;
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        GWL_STYLE, GetClientRect, GetWindowLongPtrW, SendMessageW, WS_VSCROLL,
    };

    fn table(c: &mut Commands, ids: &mut Ids, tag: &str, rows: u32) -> u32 {
        let grid = tag == "ui-data-grid";
        let table_id = ids.next();
        c.element(table_id, STACK, 0, tag)
            .attr(table_id, "label", Some("Tasks"))
            .attr(table_id, "visible-rows", Some("4"));
        for (key, heading, width) in [
            ("id", "ID", "80"),
            ("title", "Title", "fill:2"),
            ("status", "Status", "fill"),
        ] {
            let col = ids.next();
            c.element(col, table_id, 0, "ui-list-column")
                .attr(col, "list-key", Some(key))
                .attr(col, "list-width", Some(width))
                .text(ids.next(), col, 0, heading);
        }
        for row in 0..rows {
            let row_node = ids.next();
            c.element(
                row_node,
                table_id,
                0,
                if grid { "ui-grid-row" } else { "ui-list-row" },
            );
            if !grid {
                c.attr(row_node, "list-key", Some(&format!("r{row}")));
            }
            for (key, value) in [
                ("id", format!("#{row}")),
                ("title", format!("Task {row}")),
                ("status", "Active".into()),
            ] {
                let cell = ids.next();
                c.element(
                    cell,
                    row_node,
                    0,
                    if grid { "ui-grid-cell" } else { "ui-list-cell" },
                )
                .attr(cell, "list-key", Some(key))
                .text(ids.next(), cell, 0, &value);
            }
        }
        table_id
    }

    for tag in ["ui-list-view", "ui-data-grid"] {
        for (rows, overflow, shown) in [(3, false, false), (30, true, false), (30, true, true)] {
            let case = format!(
                "{tag} with {rows} rows{}",
                if shown { ", shown" } else { "" }
            );
            let mut table_id = 0;
            let mut host = if shown {
                let mut host = mount(|_, _| {});
                host.show();
                host.apply(|c| table_id = table(c, &mut Ids(100), tag, rows));
                host
            } else {
                mount(|c, ids| table_id = table(c, ids, tag, rows))
            };
            host.pump();
            let hwnd = host.handle(table_id);
            let mut client = RECT::default();
            // SAFETY: Plain read-only queries against a live ListView on this thread.
            let (widths, scrolls): (Vec<i32>, bool) = unsafe {
                GetClientRect(hwnd, &mut client);
                (
                    (0..3)
                        .map(|col| SendMessageW(hwnd, LVM_GETCOLUMNWIDTH, col, 0) as i32)
                        .collect(),
                    GetWindowLongPtrW(hwnd, GWL_STYLE) as u32 & WS_VSCROLL != 0,
                )
            };
            assert_eq!(scrolls, overflow, "{case}: vertical scroll bar");
            let client_w = client.right - client.left;
            assert!(
                client_w > 200,
                "{case}: expected arranged width > 200, got {client_w}"
            );
            assert_eq!(
                widths.iter().sum::<i32>(),
                client_w,
                "{case}: columns {widths:?} must fill client width {client_w} with zero stub"
            );
            assert!(
                widths[1] > widths[2],
                "{case}: Weighted(2) column ({}) should be wider than Fill(1) ({})",
                widths[1],
                widths[2]
            );
            // Unchanged resync sends zero column-width messages.
            let work = host.resync();
            assert_eq!(
                messages_to(&host, Op::ListMessage, table_id),
                0,
                "{case}: {work}"
            );
        }
    }
}

#[test]
fn row_density_sets_row_height_and_drops_imagelist_without_leaking_handles() {
    use windows_sys::Win32::Foundation::RECT;
    use windows_sys::Win32::UI::Controls::{LVIR_BOUNDS, LVM_GETITEMRECT};
    use windows_sys::Win32::UI::WindowsAndMessaging::SendMessageW;

    let item_height = |hwnd: HWND| -> i32 {
        let mut rect = RECT {
            left: LVIR_BOUNDS as i32,
            ..RECT::default()
        };
        // SAFETY: Plain read-only query against a live ListView on this thread.
        let ok = unsafe { SendMessageW(hwnd, LVM_GETITEMRECT, 0, &mut rect as *mut _ as isize) };
        assert_ne!(ok, 0);
        rect.bottom - rect.top
    };

    let mut list = Report::default();
    let mut host = mount(|c, ids| {
        list = report(c, ids, "ui-list-view", 4, 2);
        c.attr(list.id, "row-density", Some("compact"));
    });
    let hwnd = host.handle(list.id);
    let compact = item_height(hwnd);

    host.apply(|c| {
        c.attr(list.id, "row-density", Some("standard"));
    });
    let standard = item_height(hwnd);

    host.apply(|c| {
        c.attr(list.id, "row-density", Some("comfortable"));
    });
    let comfortable = item_height(hwnd);

    assert!(
        compact < standard && standard < comfortable,
        "expected compact ({compact}) < standard ({standard}) < comfortable ({comfortable})"
    );
    assert!(standard >= 34, "standard row height {standard}");
    assert!(comfortable >= 42, "comfortable row height {comfortable}");

    // Creating, cycling density, and dropping many list views must destroy every
    // owned image list cleanly without leaking handles.
    let live_before = crate::controls::list_view::live_imagelist_count();
    for _ in 0..10 {
        let mut table = Report::default();
        let mut temp = mount(|c, ids| {
            table = report(c, ids, "ui-list-view", 2, 2);
            c.attr(table.id, "row-density", Some("compact"));
        });
        assert_eq!(
            crate::controls::list_view::live_imagelist_count(),
            live_before + 1
        );
        temp.apply(|c| {
            c.attr(table.id, "row-density", Some("comfortable"));
        });
        assert_eq!(
            crate::controls::list_view::live_imagelist_count(),
            live_before + 1
        );
        drop(temp);
        assert_eq!(
            crate::controls::list_view::live_imagelist_count(),
            live_before
        );
    }
    drop(host);
    assert_eq!(crate::controls::list_view::live_imagelist_count(), 0);
}

#[test]
fn cell_style_update_invalidates_only_changed_row_and_paints_cleanly() {
    use windows_sys::Win32::Graphics::Gdi::{
        CreateCompatibleBitmap, CreateCompatibleDC, DeleteDC, GetDC, ReleaseDC, SelectObject,
    };
    use windows_sys::Win32::UI::WindowsAndMessaging::{PRF_CLIENT, SendMessageW, WM_PRINTCLIENT};

    let mut table_id = 0;
    let mut status_cell = 0;
    let mut host = mount(|c, ids| {
        table_id = ids.next();
        c.element(table_id, STACK, 0, "ui-list-view")
            .attr(table_id, "label", Some("Builds"))
            .attr(table_id, "selected", Some("r0"));
        for (key, heading, width) in [("name", "Build", "fill"), ("state", "State", "120")] {
            let col = ids.next();
            c.element(col, table_id, 0, "ui-list-column")
                .attr(col, "list-key", Some(key))
                .attr(col, "list-width", Some(width))
                .text(ids.next(), col, 0, heading);
        }
        for row in 0..4 {
            let r = ids.next();
            c.element(r, table_id, 0, "ui-list-row")
                .attr(r, "list-key", Some(&format!("r{row}")));
            let c0 = ids.next();
            c.element(c0, r, 0, "ui-list-cell")
                .attr(c0, "list-key", Some("name"))
                .text(ids.next(), c0, 0, &format!("Release {row}"));
            let c1 = ids.next();
            c.element(c1, r, 0, "ui-list-cell")
                .attr(c1, "list-key", Some("state"))
                .attr(c1, "cell-tone", Some("positive"))
                .attr(c1, "cell-presentation", Some("pill"))
                .text(ids.next(), c1, 0, "Passed");
            if row == 2 {
                status_cell = c1;
            }
        }
    });

    // Changing only tone (text unchanged) updates styles, sends zero text edits,
    // and invalidates only that row's rectangle.
    let work = host.apply(|c| {
        c.attr(status_cell, "cell-tone", Some("critical"));
    });
    work.at_most(&[
        (Op::ListSetText, 0),
        (Op::ListInsert, 0),
        (Op::ListDelete, 0),
        (Op::InvalidateRect, 1),
    ]);
    assert_eq!(work.get(Op::InvalidateRect), 1, "{work}");

    // Verify custom draw renders cleanly in both Light and Dark modes without GDI leaks.
    let hwnd = host.handle(table_id);
    for appearance in [LIGHT, "dark;0,120,215;system;system"] {
        host.apply(|c| {
            c.attr(WINDOW, "appearance", Some(appearance));
        });
        // SAFETY: Offscreen compatible bitmap paint on the UI thread; all objects restored/freed.
        unsafe {
            let screen = GetDC(std::ptr::null_mut());
            let memory = CreateCompatibleDC(screen);
            let bitmap = CreateCompatibleBitmap(screen, 400, 240);
            let previous = SelectObject(memory, bitmap);
            SendMessageW(hwnd, WM_PRINTCLIENT, memory as usize, PRF_CLIENT as isize);
            SelectObject(memory, previous);
            crate::native::delete_object(bitmap);
            DeleteDC(memory);
            ReleaseDC(std::ptr::null_mut(), screen);
        }
    }
}

// perf: bulk-inserting and replacing 250x10 rows in a visible `ui-list-view`
// pre-sizes storage with `LVM_SETITEMCOUNT` (both on append and after
// `Change::Clear`), avoids painting inside the sync, and matches a fresh
// mount identically.
#[test]
fn bulk_list_view_250x10_insert_and_replace_matches_fresh_without_painting() {
    use crate::native_snapshot::NativeSnapshot;

    const ROWS: usize = 250;
    const COLS: usize = 10;

    let build_table =
        |c: &mut Commands, ids: &mut Ids, key_prefix: &str, rows: usize| -> (u32, Vec<u32>) {
            let table = ids.next();
            c.element(table, STACK, 0, "ui-list-view")
                .attr(table, "label", Some("Manifest"));
            for col in 0..COLS {
                let col_id = ids.next();
                c.element(col_id, table, 0, "ui-list-column")
                    .attr(col_id, "list-key", Some(&format!("c{col}")))
                    .text(ids.next(), col_id, 0, &format!("Col {col}"));
            }
            let mut row_ids = Vec::with_capacity(rows);
            for row in 0..rows {
                let row_id = ids.next();
                c.element(row_id, table, 0, "ui-list-row").attr(
                    row_id,
                    "list-key",
                    Some(&format!("{key_prefix}{row}")),
                );
                for col in 0..COLS {
                    let cell = ids.next();
                    c.element(cell, row_id, 0, "ui-list-cell")
                        .attr(cell, "list-key", Some(&format!("c{col}")))
                        .text(ids.next(), cell, 0, &format!("{key_prefix}-{row}-{col}"));
                }
                row_ids.push(row_id);
            }
            (table, row_ids)
        };

    let mut table_id = 0;
    let mut ids = Ids(100);
    let mut host = TestHost::mount(LIGHT, |c| {
        c.element(STACK, CONTENT, 0, "ui-vstack");
        let (table, _) = build_table(c, &mut ids, "r", 0);
        table_id = table;
    });
    host.show();
    host.repaint();

    // 1. Bulk insert 250 rows x 10 columns incrementally.
    let mut first_rows = Vec::with_capacity(ROWS);
    let insert_work = host.apply(|c| {
        for row in 0..ROWS {
            let row_id = ids.next();
            c.element(row_id, table_id, 0, "ui-list-row").attr(
                row_id,
                "list-key",
                Some(&format!("r{row}")),
            );
            for col in 0..COLS {
                let cell = ids.next();
                c.element(cell, row_id, 0, "ui-list-cell")
                    .attr(cell, "list-key", Some(&format!("c{col}")))
                    .text(ids.next(), cell, 0, &format!("r-{row}-{col}"));
            }
            first_rows.push(row_id);
        }
    });
    assert_eq!(
        insert_work.get(Op::ListInsert),
        ROWS as u64,
        "{insert_work}"
    );
    assert_eq!(
        insert_work.get(Op::ListSetText),
        (ROWS * (COLS - 1)) as u64,
        "{insert_work}"
    );
    insert_work.at_most(&[(Op::Paint, 0), (Op::Erase, 0), (Op::PlanVisit, 8)]);

    let fresh_first = TestHost::mount(LIGHT, |c| {
        c.element(STACK, CONTENT, 0, "ui-vstack");
        let mut fresh_ids = Ids(100);
        build_table(c, &mut fresh_ids, "r", ROWS);
    });
    let inc_snap = NativeSnapshot::take(host.window(), host.surface(), &host.tree);
    let fresh_snap = NativeSnapshot::take(
        fresh_first.window(),
        fresh_first.surface(),
        &fresh_first.tree,
    );
    let diffs = inc_snap.differences(&fresh_snap, &host.tree);
    assert!(diffs.is_empty(), "bulk insert mismatch: {diffs:#?}");

    // 2. Replace all 250 rows with 120 new rows (exercises Change::Clear + post-clear LVM_SETITEMCOUNT).
    const REPLACED_ROWS: usize = 120;
    host.repaint();
    let replace_work = host.apply(|c| {
        for row_id in first_rows {
            c.remove(row_id);
        }
        for row in 0..REPLACED_ROWS {
            let row_id = ids.next();
            c.element(row_id, table_id, 0, "ui-list-row").attr(
                row_id,
                "list-key",
                Some(&format!("n{row}")),
            );
            for col in 0..COLS {
                let cell = ids.next();
                c.element(cell, row_id, 0, "ui-list-cell")
                    .attr(cell, "list-key", Some(&format!("c{col}")))
                    .text(ids.next(), cell, 0, &format!("n-{row}-{col}"));
            }
        }
    });
    assert_eq!(
        replace_work.get(Op::ListInsert),
        REPLACED_ROWS as u64,
        "{replace_work}"
    );
    assert_eq!(
        replace_work.get(Op::ListSetText),
        (REPLACED_ROWS * (COLS - 1)) as u64,
        "{replace_work}"
    );
    replace_work.at_most(&[(Op::Paint, 0), (Op::Erase, 0), (Op::PlanVisit, 8)]);

    let fresh_second = TestHost::mount(LIGHT, |c| {
        c.element(STACK, CONTENT, 0, "ui-vstack");
        let mut fresh_ids = Ids(100);
        build_table(c, &mut fresh_ids, "n", REPLACED_ROWS);
    });
    let inc_snap2 = NativeSnapshot::take(host.window(), host.surface(), &host.tree);
    let fresh_snap2 = NativeSnapshot::take(
        fresh_second.window(),
        fresh_second.surface(),
        &fresh_second.tree,
    );
    let diffs2 = inc_snap2.differences(&fresh_snap2, &host.tree);
    assert!(diffs2.is_empty(), "bulk replace mismatch: {diffs2:#?}");
}
