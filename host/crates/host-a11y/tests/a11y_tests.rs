//! Unit and property tests for `host-a11y`.

use accesskit::{
    Action, ActionData, ActionRequest, Live, Role, SortDirection, TextSelection, Toggled, TreeId,
};
use host_a11y::{
    A11yTree, CUSTOM_ACTION_ADD_TO_SELECTION, CUSTOM_ACTION_REALIZE_ROW,
    CUSTOM_ACTION_REMOVE_FROM_SELECTION, CUSTOM_ACTION_SCROLL_BY_AMOUNT,
    CUSTOM_ACTION_SCROLL_TO_PERCENT, CUSTOM_ACTION_SELECT, OverlayTargetKey, ParleyAccessBridge,
    SceneAction, ScrollAmount, VirtualCollectionSnapshot, VirtualRowEntry, WINDOW_NODE_ID,
    a11y_to_mark_id, a11y_to_scene_id, encode_custom_action_request, encode_realize_row_request,
    encode_scroll_by_amount_request, encode_scroll_to_percent_request, mark_node_id,
    scene_to_a11y_id, stable_key_hash,
};
use host_scene::{
    AnnouncementKind, AnnouncementPoliteness, ColorBrush, DefaultWordBreaker, Key, Modifiers,
    NodeId, NodeKind, Scene, SceneEvent, WordBreaker,
};
use parley::{FontContext, LayoutContext, PlainEditor};
use proptest::prelude::*;

fn build_demo_scene() -> (Scene, NodeId, NodeId, NodeId, NodeId, NodeId, NodeId) {
    let mut scene = Scene::new();
    let root = NodeId(1);
    scene.create_node(root, NodeKind::Box);
    scene.set_attr(root, "layout-w", "600");
    scene.set_attr(root, "layout-h", "400");
    scene.set_attr(root, "layout-dir", "column");
    scene.set_attr(root, "layout-gap", "12");

    // Status InfoBar with polite live region + Retry button
    let status = NodeId(2);
    scene.create_node(status, NodeKind::Box);
    scene.set_attr(status, "layout-w", "100%");
    scene.set_attr(status, "layout-h", "48");
    scene.set_attr(status, "a11y-role", "status");
    scene.set_attr(status, "a11y-name", "Connection lost");
    scene.set_attr(status, "a11y-live", "polite");

    let retry = NodeId(3);
    scene.create_node(retry, NodeKind::Box);
    scene.set_attr(retry, "layout-w", "88");
    scene.set_attr(retry, "layout-h", "32");
    scene.set_attr(retry, "focusable", "true");
    scene.set_attr(retry, "a11y-role", "button");
    scene.set_attr(retry, "a11y-name", "Retry");
    scene.set_attr(retry, "a11y-description", "Reconnect to LDAP directory");
    scene.set_attr(retry, "a11y-actions", "click,focus");
    scene.set_children(status, &[retry]);

    // Label + Description nodes referenced via `a11y-id`
    let label = NodeId(4);
    scene.create_node(label, NodeKind::Text);
    scene.set_text(label, "Base DN");
    scene.set_attr(label, "a11y-id", "dn-label");

    let hint = NodeId(5);
    scene.create_node(hint, NodeKind::Text);
    scene.set_text(hint, "Example: dc=example,dc=com");
    scene.set_attr(hint, "a11y-id", "dn-hint");

    // Slider
    let slider = NodeId(6);
    scene.create_node(slider, NodeKind::Box);
    scene.set_attr(slider, "layout-w", "100%");
    scene.set_attr(slider, "layout-h", "32");
    scene.set_attr(slider, "focusable", "true");
    scene.set_attr(slider, "a11y-role", "slider");
    scene.set_attr(slider, "a11y-name", "Price ceiling");
    scene.set_attr(slider, "a11y-value-now", "250");
    scene.set_attr(slider, "a11y-value-min", "0");
    scene.set_attr(slider, "a11y-value-max", "500");
    scene.set_attr(slider, "a11y-value-step", "10");
    scene.set_attr(slider, "a11y-value-text", "$250");
    scene.set_attr(
        slider,
        "a11y-actions",
        "focus,set-value,increment,decrement",
    );

    // TextInput referencing label & hint via `a11y-labelled-by` / `a11y-described-by`
    let input = NodeId(7);
    scene.create_node(input, NodeKind::TextEdit);
    scene.set_attr(input, "layout-w", "100%");
    scene.set_attr(input, "layout-h", "36");
    scene.set_attr(input, "placeholder", "Enter distinguished name");
    scene.set_attr(input, "a11y-labelled-by", "dn-label");
    scene.set_attr(input, "a11y-described-by", "dn-hint");

    scene.set_children(root, &[status, label, hint, slider, input]);
    scene.set_root(Some(root));
    scene.layout(600.0, 400.0, 1.0);

    (scene, status, retry, label, hint, slider, input)
}

#[test]
fn all_control_roles_cross_refs_and_empty_text_input() {
    let (mut scene, status, retry, label, hint, slider, input) = build_demo_scene();
    let mut tree = A11yTree::new();
    let update = tree.build_initial_update(&mut scene, "Test Window");

    assert_eq!(update.tree.as_ref().map(|t| t.root), Some(WINDOW_NODE_ID));
    assert_eq!(update.focus, WINDOW_NODE_ID);

    // Status role + Live::Polite
    let ak_status = tree.emitted_node(scene_to_a11y_id(status)).unwrap();
    assert_eq!(ak_status.role(), Role::Status);
    assert_eq!(ak_status.label(), Some("Connection lost"));
    assert_eq!(ak_status.live(), Some(Live::Polite));

    // Button role + description + actions
    let ak_retry = tree.emitted_node(scene_to_a11y_id(retry)).unwrap();
    assert_eq!(ak_retry.role(), Role::Button);
    assert_eq!(ak_retry.label(), Some("Retry"));
    assert_eq!(ak_retry.description(), Some("Reconnect to LDAP directory"));
    assert!(ak_retry.supports_action(Action::Click));
    assert!(ak_retry.supports_action(Action::Focus));

    // Slider role + numeric value range + actions
    let ak_slider = tree.emitted_node(scene_to_a11y_id(slider)).unwrap();
    assert_eq!(ak_slider.role(), Role::Slider);
    assert_eq!(ak_slider.numeric_value(), Some(250.0));
    assert_eq!(ak_slider.min_numeric_value(), Some(0.0));
    assert_eq!(ak_slider.max_numeric_value(), Some(500.0));
    assert_eq!(ak_slider.numeric_value_step(), Some(10.0));
    assert_eq!(ak_slider.value(), Some("$250"));
    assert!(ak_slider.supports_action(Action::SetValue));
    assert!(ak_slider.supports_action(Action::Increment));
    assert!(ak_slider.supports_action(Action::Decrement));

    // Empty TextInput: placeholder mapped to HelpText, emits 1 empty TextRun child,
    // and resolves `a11y-labelled-by` / `a11y-described-by`.
    let ak_input = tree.emitted_node(scene_to_a11y_id(input)).unwrap();
    assert_eq!(ak_input.role(), Role::TextInput);
    assert_eq!(ak_input.placeholder(), Some("Enter distinguished name"));
    assert_eq!(ak_input.labelled_by(), &[scene_to_a11y_id(label)]);
    assert_eq!(ak_input.described_by(), &[scene_to_a11y_id(hint)]);
    assert_eq!(ak_input.children().len(), 1);
    let run_node = tree.emitted_node(ak_input.children()[0]).unwrap();
    assert_eq!(run_node.role(), Role::TextRun);
    assert_eq!(run_node.value(), Some(""));
    assert_eq!(a11y_to_scene_id(ak_input.children()[0]), None);
    assert_eq!(a11y_to_scene_id(scene_to_a11y_id(input)), Some(input));
}

fn ak_node(tree: &A11yTree, id: NodeId) -> &accesskit::Node {
    tree.emitted_node(scene_to_a11y_id(id))
        .expect("node emitted")
}

fn add_node(scene: &mut Scene, id: u64, attrs: &[(&str, &str)]) -> NodeId {
    let nid = NodeId(id);
    scene.create_node(nid, NodeKind::Box);
    scene.set_attr(nid, "layout-w", "40");
    scene.set_attr(nid, "layout-h", "20");
    for (key, value) in attrs {
        scene.set_attr(nid, key, value);
    }
    nid
}

#[test]
fn grid_tree_menu_dialog_tooltip_and_splitter_patterns() {
    let mut scene = Scene::new();
    let root = add_node(&mut scene, 1, &[("layout-w", "800"), ("layout-h", "600")]);

    // DataGrid: grid > row > column-header / cell, with indices and counts.
    let grid = add_node(
        &mut scene,
        10,
        &[
            ("a11y-role", "data-grid"),
            ("a11y-name", "Users"),
            ("a11y-row-count", "250"),
            ("a11y-col-count", "3"),
        ],
    );
    let header_row = add_node(
        &mut scene,
        11,
        &[("a11y-role", "row"), ("a11y-row-index", "0")],
    );
    let name_header = add_node(
        &mut scene,
        12,
        &[
            ("a11y-role", "column-header"),
            ("a11y-name", "Name"),
            ("a11y-col-index", "0"),
            ("a11y-sort", "ascending"),
        ],
    );
    let mail_header = add_node(
        &mut scene,
        13,
        &[
            ("a11y-role", "column-header"),
            ("a11y-name", "Mail"),
            ("a11y-col-index", "1"),
            ("a11y-sort", "descending"),
        ],
    );
    let data_row = add_node(
        &mut scene,
        14,
        &[("a11y-role", "row"), ("a11y-row-index", "42")],
    );
    let cell = add_node(
        &mut scene,
        15,
        &[
            ("a11y-role", "cell"),
            ("a11y-col-index", "1"),
            ("a11y-row-index", "42"),
        ],
    );
    scene.set_children(header_row, &[name_header, mail_header]);
    scene.set_children(data_row, &[cell]);
    scene.set_children(grid, &[header_row, data_row]);
    let table = add_node(&mut scene, 16, &[("a11y-role", "table")]);

    // TreeView: tree > tree-item (expanded, level 1) > tree-item (collapsed, level 2).
    let tree_view = add_node(&mut scene, 20, &[("a11y-role", "tree")]);
    let folder = add_node(
        &mut scene,
        21,
        &[
            ("a11y-role", "tree-item"),
            ("a11y-name", "Documents"),
            ("a11y-level", "1"),
            ("a11y-expanded", "true"),
        ],
    );
    let sub = add_node(
        &mut scene,
        22,
        &[
            ("a11y-role", "tree-item"),
            ("a11y-name", "Reports"),
            ("a11y-level", "2"),
            ("a11y-expanded", "false"),
        ],
    );
    let leaf = add_node(
        &mut scene,
        23,
        &[("a11y-role", "tree-item"), ("a11y-level", "0")],
    );
    scene.set_children(folder, &[sub, leaf]);
    scene.set_children(tree_view, &[folder]);

    let menu = add_node(&mut scene, 30, &[("a11y-role", "menu")]);
    let menu_item = add_node(
        &mut scene,
        31,
        &[
            ("a11y-role", "menu-item"),
            ("a11y-name", "Open"),
            ("a11y-actions", "click"),
        ],
    );
    scene.set_children(menu, &[menu_item]);
    let dialog = add_node(
        &mut scene,
        40,
        &[
            ("a11y-role", "dialog"),
            ("a11y-name", "Delete user?"),
            ("a11y-modal", "true"),
        ],
    );
    let tooltip = add_node(
        &mut scene,
        41,
        &[("a11y-role", "tooltip"), ("a11y-name", "Copy")],
    );
    let splitter = add_node(
        &mut scene,
        42,
        &[
            ("a11y-role", "splitter"),
            ("cursor", "ew-resize"),
            ("a11y-value-now", "30"),
        ],
    );
    scene.set_children(
        root,
        &[grid, table, tree_view, menu, dialog, tooltip, splitter],
    );
    scene.set_root(Some(root));
    scene.layout(800.0, 600.0, 1.0);

    let mut tree = A11yTree::new();
    let _ = tree.build_initial_update(&mut scene, "Patterns");

    let ak_grid = ak_node(&tree, grid);
    assert_eq!(ak_grid.role(), Role::Grid);
    assert_eq!(ak_grid.row_count(), Some(250));
    assert_eq!(ak_grid.column_count(), Some(3));
    assert_eq!(ak_grid.children().len(), 2);
    assert_eq!(ak_node(&tree, table).role(), Role::Table);
    assert_eq!(ak_node(&tree, header_row).role(), Role::Row);
    assert_eq!(ak_node(&tree, header_row).row_index(), Some(0));
    let ak_name = ak_node(&tree, name_header);
    assert_eq!(ak_name.role(), Role::ColumnHeader);
    assert_eq!(ak_name.column_index(), Some(0));
    assert_eq!(ak_name.sort_direction(), Some(SortDirection::Ascending));
    assert_eq!(
        ak_node(&tree, mail_header).sort_direction(),
        Some(SortDirection::Descending)
    );
    assert_eq!(ak_node(&tree, data_row).row_index(), Some(42));
    let ak_cell = ak_node(&tree, cell);
    assert_eq!(ak_cell.role(), Role::Cell);
    assert_eq!(ak_cell.column_index(), Some(1));
    assert_eq!(ak_cell.row_index(), Some(42));
    assert_eq!(ak_cell.sort_direction(), None);
    assert_eq!(ak_cell.row_count(), None);

    assert_eq!(ak_node(&tree, tree_view).role(), Role::Tree);
    let ak_folder = ak_node(&tree, folder);
    assert_eq!(ak_folder.role(), Role::TreeItem);
    assert_eq!(ak_folder.level(), Some(1));
    assert_eq!(ak_folder.is_expanded(), Some(true));
    assert!(ak_folder.supports_action(Action::Collapse));
    assert!(!ak_folder.supports_action(Action::Expand));
    let ak_sub = ak_node(&tree, sub);
    assert_eq!(ak_sub.level(), Some(2));
    assert_eq!(ak_sub.is_expanded(), Some(false));
    assert!(ak_sub.supports_action(Action::Expand));
    assert!(!ak_sub.supports_action(Action::Collapse));
    // Levels are 1-based: `0` is rejected; leaves expose no expand state.
    let ak_leaf = ak_node(&tree, leaf);
    assert_eq!(ak_leaf.level(), None);
    assert!(!ak_leaf.supports_action(Action::Expand));
    assert!(!ak_leaf.supports_action(Action::Collapse));

    assert_eq!(ak_node(&tree, menu).role(), Role::Menu);
    let ak_item = ak_node(&tree, menu_item);
    assert_eq!(ak_item.role(), Role::MenuItem);
    assert!(ak_item.supports_action(Action::Click));
    let ak_dialog = ak_node(&tree, dialog);
    assert_eq!(ak_dialog.role(), Role::Dialog);
    assert!(ak_dialog.is_modal());
    assert_eq!(ak_dialog.label(), Some("Delete user?"));
    assert!(!ak_node(&tree, tooltip).is_modal());
    assert_eq!(ak_node(&tree, tooltip).role(), Role::Tooltip);
    assert_eq!(ak_node(&tree, splitter).role(), Role::Splitter);
    assert_eq!(ak_node(&tree, splitter).numeric_value(), Some(30.0));

    // Clearing attributes clears the AccessKit properties on the next diff.
    scene.set_attr(dialog, "a11y-modal", "false");
    scene.set_attr(name_header, "a11y-sort", "none");
    scene.set_attr(grid, "a11y-row-count", "");
    let update = tree.diff(&mut scene, "Patterns").expect("changes emitted");
    assert_eq!(update.nodes.len(), 3);
    assert!(!ak_node(&tree, dialog).is_modal());
    assert_eq!(ak_node(&tree, name_header).sort_direction(), None);
    assert_eq!(ak_node(&tree, grid).row_count(), None);
}

#[test]
fn expand_and_collapse_actions_translate_and_apply() {
    let mut scene = Scene::new();
    let root = add_node(&mut scene, 1, &[("layout-w", "400"), ("layout-h", "300")]);
    let item = add_node(
        &mut scene,
        2,
        &[("a11y-role", "tree-item"), ("a11y-expanded", "false")],
    );
    let expander = add_node(
        &mut scene,
        3,
        &[
            ("a11y-role", "disclosure"),
            ("a11y-expanded", "true"),
            ("a11y-disabled", "true"),
        ],
    );
    scene.set_children(root, &[item, expander]);
    scene.set_root(Some(root));
    scene.layout(400.0, 300.0, 1.0);

    let mut tree = A11yTree::new();
    let _ = tree.build_initial_update(&mut scene, "Expand");
    // Disabled nodes keep their state but offer no toggle action.
    let ak_expander = ak_node(&tree, expander);
    assert_eq!(ak_expander.is_expanded(), Some(true));
    assert!(!ak_expander.supports_action(Action::Collapse));

    let request = |action, node| ActionRequest {
        action,
        target_tree: TreeId::ROOT,
        target_node: scene_to_a11y_id(node),
        data: None,
    };
    let expand = tree
        .translate_action(&request(Action::Expand, item))
        .expect("expand translates");
    assert_eq!(expand, SceneAction::Expand { node: item });
    let collapse = tree
        .translate_action(&request(Action::Collapse, item))
        .expect("collapse translates");
    assert_eq!(collapse, SceneAction::Collapse { node: item });
    let mut window_request = request(Action::Expand, item);
    window_request.target_node = WINDOW_NODE_ID;
    assert_eq!(tree.translate_action(&window_request), None);

    tree.apply_action(&mut scene, &expand);
    tree.apply_action(&mut scene, &collapse);
    // Disabled and detached targets are ignored.
    tree.apply_action(&mut scene, &SceneAction::Collapse { node: expander });
    tree.apply_action(&mut scene, &SceneAction::Expand { node: NodeId(99) });
    let payloads: Vec<(NodeId, String)> = scene
        .drain_events()
        .into_iter()
        .filter_map(|e| match e {
            SceneEvent::A11yAction { node, payload } => Some((node, payload)),
            _ => None,
        })
        .collect();
    assert_eq!(
        payloads,
        vec![(item, "expand".to_owned()), (item, "collapse".to_owned())]
    );
}

#[test]
fn minimal_diff_emits_only_changed_nodes() {
    let (mut scene, _status, retry, _label, _hint, slider, _input) = build_demo_scene();
    let mut tree = A11yTree::new();
    let _initial = tree.build_initial_update(&mut scene, "Test Window");

    // No changes -> None.
    assert!(tree.diff(&mut scene, "Test Window").is_none());

    // Mutate only the slider's value -> diff emits ONLY the slider node.
    scene.set_attr(slider, "a11y-value-now", "310");
    scene.set_attr(slider, "a11y-value-text", "$310");
    let diff = tree
        .diff(&mut scene, "Test Window")
        .expect("slider change should emit a minimal diff");
    assert!(diff.tree.is_none());
    assert_eq!(diff.nodes.len(), 1);
    assert_eq!(diff.nodes[0].0, scene_to_a11y_id(slider));
    assert_eq!(diff.nodes[0].1.numeric_value(), Some(310.0));

    // Change focus only -> emits focus update with 0 changed nodes.
    assert!(scene.set_focus(Some(retry)));
    let focus_diff = tree
        .diff(&mut scene, "Test Window")
        .expect("focus change should emit update");
    assert_eq!(focus_diff.focus, scene_to_a11y_id(retry));
    assert!(focus_diff.nodes.is_empty());
}

#[test]
fn text_input_ascii_cjk_emoji_and_password_roles() {
    for (sample, sel_start, sel_end, expected_slice) in [
        ("dc=example,dc=com", 3usize, 10usize, "example"),
        ("dc=日本,dc=com", 3, 9, "日本"),
        ("Hi 👨‍👩‍👧‍👦🎉 ok", 3, 28, "👨‍👩‍👧‍👦"),
    ] {
        let mut scene = Scene::new();
        let input = NodeId(10);
        scene.create_node(input, NodeKind::TextEdit);
        scene.set_attr(input, "layout-w", "320");
        scene.set_attr(input, "layout-h", "36");
        scene.set_attr(input, "value", sample);
        scene.set_root(Some(input));
        scene.layout(320.0, 36.0, 1.0);

        let mut tree = A11yTree::new();
        let _ = tree.build_initial_update(&mut scene, "Text Test");

        let bridge = tree.text_bridge(input).expect("text bridge exists");
        let anchor = bridge.byte_to_text_position(sel_start).unwrap();
        let focus = bridge.byte_to_text_position(sel_end).unwrap();

        let req = ActionRequest {
            action: Action::SetTextSelection,
            target_tree: TreeId::ROOT,
            target_node: scene_to_a11y_id(input),
            data: Some(ActionData::SetTextSelection(TextSelection {
                anchor,
                focus,
            })),
        };
        let action = tree.translate_action(&req).expect("translate selection");
        assert_eq!(
            action,
            SceneAction::SetTextSelection {
                node: input,
                anchor_byte: sel_start,
                focus_byte: sel_end,
            }
        );
        tree.apply_action(&mut scene, &action);
        assert_eq!(&sample[sel_start..sel_end], expected_slice);

        // Replace selected text via Action::ReplaceSelectedText
        let rep = ActionRequest {
            action: Action::ReplaceSelectedText,
            target_tree: TreeId::ROOT,
            target_node: scene_to_a11y_id(input),
            data: Some(ActionData::Value("OK".into())),
        };
        let rep_action = tree.translate_action(&rep).expect("translate replace");
        tree.apply_action(&mut scene, &rep_action);
        let events = scene.drain_events();
        assert!(events.iter().any(|e| matches!(
            e,
            SceneEvent::TextInput { node, text } if *node == input && text.contains("OK")
        )));
    }

    // Password input exposes Role::PasswordInput and masked bullets, never the secret!
    let mut scene = Scene::new();
    let pw = NodeId(20);
    scene.create_node(pw, NodeKind::TextEdit);
    scene.set_attr(pw, "input-mode", "password");
    scene.set_attr(pw, "value", "top-secret");
    scene.set_attr(pw, "a11y-checked", "mixed");
    scene.set_root(Some(pw));
    scene.layout(200.0, 36.0, 1.0);

    let mut tree = A11yTree::new();
    let _ = tree.build_initial_update(&mut scene, "PW");
    let ak_pw = tree.emitted_node(scene_to_a11y_id(pw)).unwrap();
    assert_eq!(ak_pw.role(), Role::PasswordInput);
    assert_eq!(ak_pw.value(), Some("••••••••••"));
    assert_eq!(ak_pw.toggled(), Some(Toggled::Mixed));
}

#[test]
fn action_translation_covers_click_focus_set_value_inc_dec() {
    let (mut scene, _status, retry, _label, _hint, slider, input) = build_demo_scene();
    let mut tree = A11yTree::new();
    let _ = tree.build_initial_update(&mut scene, "Actions");

    let cases = [
        (
            ActionRequest {
                action: Action::Click,
                target_tree: TreeId::ROOT,
                target_node: scene_to_a11y_id(retry),
                data: None,
            },
            SceneAction::Click { node: retry },
        ),
        (
            ActionRequest {
                action: Action::Focus,
                target_tree: TreeId::ROOT,
                target_node: scene_to_a11y_id(slider),
                data: None,
            },
            SceneAction::Focus { node: slider },
        ),
        (
            ActionRequest {
                action: Action::Increment,
                target_tree: TreeId::ROOT,
                target_node: scene_to_a11y_id(slider),
                data: None,
            },
            SceneAction::Increment { node: slider },
        ),
        (
            ActionRequest {
                action: Action::Decrement,
                target_tree: TreeId::ROOT,
                target_node: scene_to_a11y_id(slider),
                data: None,
            },
            SceneAction::Decrement { node: slider },
        ),
        (
            ActionRequest {
                action: Action::SetValue,
                target_tree: TreeId::ROOT,
                target_node: scene_to_a11y_id(slider),
                data: Some(ActionData::NumericValue(400.0)),
            },
            SceneAction::SetValue {
                node: slider,
                value: "400".to_owned(),
            },
        ),
        (
            ActionRequest {
                action: Action::SetValue,
                target_tree: TreeId::ROOT,
                target_node: scene_to_a11y_id(input),
                data: Some(ActionData::Value("dc=corp,dc=local".into())),
            },
            SceneAction::SetValue {
                node: input,
                value: "dc=corp,dc=local".to_owned(),
            },
        ),
    ];

    for (req, expected) in cases {
        let translated = tree.translate_action(&req).expect("must translate");
        assert_eq!(translated, expected);
        tree.apply_action(&mut scene, &translated);
    }

    let events = scene.drain_events();
    assert!(events.contains(&SceneEvent::Click { node: retry }));
    assert!(events.contains(&SceneEvent::A11yAction {
        node: slider,
        payload: "increment".to_owned()
    }));
    assert!(events.contains(&SceneEvent::A11yAction {
        node: slider,
        payload: "decrement".to_owned()
    }));
    assert!(events.contains(&SceneEvent::A11yAction {
        node: slider,
        payload: "set-value:400".to_owned()
    }));
    assert!(events.contains(&SceneEvent::TextInput {
        node: input,
        text: "dc=corp,dc=local".to_owned()
    }));
}

#[test]
fn progress_indicator_exposes_read_only_and_numeric_bounds() {
    let mut scene = Scene::new();
    let root = NodeId(1);
    scene.create_node(root, NodeKind::Box);
    scene.set_attr(root, "layout-w", "320");
    scene.set_attr(root, "layout-h", "40");

    let progress = NodeId(2);
    scene.create_node(progress, NodeKind::Box);
    scene.set_attr(progress, "layout-w", "280");
    scene.set_attr(progress, "layout-h", "4");
    scene.set_attr(progress, "a11y-role", "progress");
    scene.set_attr(progress, "a11y-name", "Transfer progress");
    scene.set_attr(progress, "a11y-read-only", "true");
    scene.set_attr(progress, "a11y-min", "0");
    scene.set_attr(progress, "a11y-max", "4");
    scene.set_attr(progress, "a11y-value", "1");

    scene.set_children(root, &[progress]);
    scene.set_root(Some(root));
    scene.layout(320.0, 40.0, 1.0);

    let mut tree = A11yTree::new();
    let _ = tree.build_initial_update(&mut scene, "Progress Window");
    let ak_progress = tree.emitted_node(scene_to_a11y_id(progress)).unwrap();
    assert_eq!(ak_progress.role(), Role::ProgressIndicator);
    assert_eq!(ak_progress.label(), Some("Transfer progress"));
    assert!(ak_progress.is_read_only());
    assert_eq!(ak_progress.min_numeric_value(), Some(0.0));
    assert_eq!(ak_progress.max_numeric_value(), Some(4.0));
    assert_eq!(ak_progress.numeric_value(), Some(1.0));
}

#[test]
fn reduced_motion_exposes_indeterminate_progress_as_busy_text() {
    let build = |reduced_motion: bool, value: Option<&str>| {
        let mut scene = Scene::new();
        let root = NodeId(1);
        scene.create_node(root, NodeKind::Box);
        scene.set_attr(root, "layout-w", "320");
        scene.set_attr(root, "layout-h", "40");
        let progress = NodeId(2);
        scene.create_node(progress, NodeKind::Box);
        scene.set_attr(progress, "layout-w", "280");
        scene.set_attr(progress, "layout-h", "4");
        scene.set_attr(progress, "a11y-role", "progress");
        scene.set_attr(progress, "a11y-name", "Request progress");
        if let Some(value) = value {
            scene.set_attr(progress, "a11y-min", "0");
            scene.set_attr(progress, "a11y-max", "4");
            scene.set_attr(progress, "a11y-value", value);
        }
        scene.set_children(root, &[progress]);
        scene.set_root(Some(root));
        scene.set_reduced_motion(reduced_motion);
        scene.layout(320.0, 40.0, 1.0);
        let mut tree = A11yTree::new();
        let _ = tree.build_initial_update(&mut scene, "Progress Window");
        let node = tree.emitted_node(scene_to_a11y_id(progress)).unwrap();
        (
            node.role(),
            node.label().map(str::to_owned),
            node.value().map(str::to_owned),
        )
    };

    // UIA names a label from its value, so the busy text is both.
    let busy = Some("Request progress (busy)".to_owned());
    assert_eq!(build(true, None), (Role::Label, busy.clone(), busy));
    assert_eq!(
        build(false, None),
        (
            Role::ProgressIndicator,
            Some("Request progress".to_owned()),
            None
        )
    );
    // Determinate progress keeps its range under reduced motion.
    assert_eq!(
        build(true, Some("1")),
        (
            Role::ProgressIndicator,
            Some("Request progress".to_owned()),
            None
        )
    );
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(128))]

    #[test]
    fn parley_bridge_roundtrips_arbitrary_utf8_selections(
        text in "([a-zA-Z0-9 ,.=!]{0,20}|[日本語テスト]{0,8}|[a-z 🎉👍]{0,12})",
        raw_a in 0usize..40,
        raw_b in 0usize..40,
    ) {
        let char_boundaries: Vec<usize> = text
            .char_indices()
            .map(|(i, _)| i)
            .chain(std::iter::once(text.len()))
            .collect();
        let a = char_boundaries[raw_a % char_boundaries.len()];
        let b = char_boundaries[raw_b % char_boundaries.len()];

        let mut font_cx = FontContext::new();
        let mut layout_cx = LayoutContext::<ColorBrush>::new();
        let mut editor = PlainEditor::<ColorBrush>::new(14.0);
        editor.set_width(Some(320.0));
        editor.set_text(&text);
        editor.driver(&mut font_cx, &mut layout_cx).select_byte_range(a, b);

        let mut bridge = ParleyAccessBridge::default();
        let mut input = accesskit::Node::new(Role::TextInput);
        let mut out_nodes = Vec::new();
        bridge.build_text_runs(
            &mut out_nodes,
            &mut input,
            &mut editor,
            &mut font_cx,
            &mut layout_cx,
            (4.0, 4.0),
            &DefaultWordBreaker,
            |idx| accesskit::NodeId(1000 + u64::from(idx)),
        );

        // Always emits at least one TextRun child (even for empty text).
        prop_assert!(!out_nodes.is_empty());
        prop_assert_eq!(input.children().len(), out_nodes.len());

        let anchor = bridge.byte_to_text_position(a).unwrap();
        let focus = bridge.byte_to_text_position(b).unwrap();
        let (ra, rb) = bridge
            .text_selection_to_bytes(&TextSelection { anchor, focus })
            .unwrap();
        prop_assert_eq!((ra, rb), (a, b));
    }
}

#[test]
fn checkbox_switch_radio_and_separator_roles_and_selection_state() {
    let mut scene = Scene::new();
    let root = NodeId(1);
    scene.create_node(root, NodeKind::Box);

    let cb = NodeId(2);
    scene.create_node(cb, NodeKind::Box);
    scene.set_attr(cb, "a11y-role", "checkbox");
    scene.set_attr(cb, "a11y-name", "Complete all");
    scene.set_attr(cb, "a11y-checked", "mixed");

    let sw = NodeId(3);
    scene.create_node(sw, NodeKind::Box);
    scene.set_attr(sw, "a11y-role", "switch");
    scene.set_attr(sw, "a11y-name", "Dark mode");
    scene.set_attr(sw, "a11y-checked", "true");

    let group = NodeId(4);
    scene.create_node(group, NodeKind::Box);
    scene.set_attr(group, "a11y-role", "radio-group");
    scene.set_attr(group, "a11y-name", "Mode");

    let r1 = NodeId(5);
    scene.create_node(r1, NodeKind::Box);
    scene.set_attr(r1, "a11y-role", "radio");
    scene.set_attr(r1, "a11y-name", "Light");
    scene.set_attr(r1, "a11y-checked", "false");

    let r2 = NodeId(6);
    scene.create_node(r2, NodeKind::Box);
    scene.set_attr(r2, "a11y-role", "radio");
    scene.set_attr(r2, "a11y-name", "Dark");
    scene.set_attr(r2, "a11y-checked", "true");
    scene.set_children(group, &[r1, r2]);

    let sep = NodeId(7);
    scene.create_node(sep, NodeKind::Box);
    scene.set_attr(sep, "a11y-role", "separator");

    scene.set_children(root, &[cb, sw, group, sep]);
    scene.set_root(Some(root));
    scene.layout(400.0, 200.0, 1.0);

    let mut tree = A11yTree::new();
    let _ = tree.build_initial_update(&mut scene, "Controls");

    let cb_ak = tree.emitted_node(scene_to_a11y_id(cb)).unwrap();
    assert_eq!(cb_ak.role(), Role::CheckBox);
    assert_eq!(cb_ak.toggled(), Some(Toggled::Mixed));
    assert_eq!(cb_ak.is_selected(), None);

    let sw_ak = tree.emitted_node(scene_to_a11y_id(sw)).unwrap();
    assert_eq!(sw_ak.role(), Role::Switch);
    assert_eq!(sw_ak.toggled(), Some(Toggled::True));

    let group_ak = tree.emitted_node(scene_to_a11y_id(group)).unwrap();
    assert_eq!(group_ak.role(), Role::RadioGroup);

    let r1_ak = tree.emitted_node(scene_to_a11y_id(r1)).unwrap();
    assert_eq!(r1_ak.role(), Role::RadioButton);
    assert_eq!(r1_ak.toggled(), Some(Toggled::False));
    assert_eq!(r1_ak.is_selected(), Some(false));

    let r2_ak = tree.emitted_node(scene_to_a11y_id(r2)).unwrap();
    assert_eq!(r2_ak.role(), Role::RadioButton);
    assert_eq!(r2_ak.toggled(), Some(Toggled::True));
    assert_eq!(r2_ak.is_selected(), Some(true));

    let sep_ak = tree.emitted_node(scene_to_a11y_id(sep)).unwrap();
    assert_eq!(sep_ak.role(), Role::Splitter);
}

#[test]
fn image_role_read_only_multiline_and_password_text_edit_mapping() {
    let mut scene = Scene::new();
    let root = NodeId(1);
    scene.create_node(root, NodeKind::Box);

    let icon = NodeId(2);
    scene.create_node(icon, NodeKind::Text);
    scene.set_attr(icon, "a11y-role", "image");
    scene.set_attr(icon, "a11y-name", "Warning badge");

    let ro_area = NodeId(3);
    scene.create_node(ro_area, NodeKind::TextEdit);
    scene.set_attr(ro_area, "multiline", "true");
    scene.set_attr(ro_area, "edit-read-only", "true");
    scene.set_attr(ro_area, "a11y-name", "Log Output");
    scene.set_attr(ro_area, "edit-value", "first\nsecond");

    let pwd = NodeId(4);
    scene.create_node(pwd, NodeKind::TextEdit);
    scene.set_attr(pwd, "edit-input-mode", "password");
    scene.set_attr(pwd, "a11y-name", "Secret Key");
    scene.set_attr(pwd, "edit-value", "hunter2");

    scene.set_children(root, &[icon, ro_area, pwd]);
    scene.set_root(Some(root));
    scene.layout(400.0, 200.0, 1.0);

    let mut tree = A11yTree::new();
    let _ = tree.build_initial_update(&mut scene, "Wave2B");

    let icon_ak = tree.emitted_node(scene_to_a11y_id(icon)).unwrap();
    assert_eq!(icon_ak.role(), Role::Image);
    assert_eq!(icon_ak.label(), Some("Warning badge"));

    let ro_ak = tree.emitted_node(scene_to_a11y_id(ro_area)).unwrap();
    assert_eq!(ro_ak.role(), Role::MultilineTextInput);
    assert!(ro_ak.is_read_only());
    assert_eq!(ro_ak.value(), Some("first\nsecond"));
    assert!(!ro_ak.supports_action(Action::SetValue));
    assert!(ro_ak.supports_action(Action::SetTextSelection));

    let pwd_ak = tree.emitted_node(scene_to_a11y_id(pwd)).unwrap();
    assert_eq!(pwd_ak.role(), Role::PasswordInput);
    assert!(!pwd_ak.is_read_only());
    assert!(pwd_ak.supports_action(Action::SetValue));
    // Value exposed to a11y must be masked bullets, never the plaintext secret.
    assert_eq!(pwd_ak.value(), Some("•••••••"));

    // Applying SetValue on a read-only text edit must be ignored.
    tree.apply_action(
        &mut scene,
        &SceneAction::SetValue {
            node: ro_area,
            value: "tampered".to_owned(),
        },
    );
    assert_eq!(
        scene
            .node(ro_area)
            .unwrap()
            .text_edit
            .as_ref()
            .unwrap()
            .committed_text(),
        "first\nsecond"
    );
    assert!(scene.drain_events().is_empty());
}

#[test]
fn tab_combo_listbox_and_toolbar_roles_and_selected_state() {
    let mut scene = Scene::new();
    let root = NodeId(1);
    scene.create_node(root, NodeKind::Box);

    let tab_list = NodeId(2);
    scene.create_node(tab_list, NodeKind::Box);
    scene.set_attr(tab_list, "a11y-role", "tab-list");
    scene.set_attr(tab_list, "a11y-name", "File details");

    let tab_a = NodeId(3);
    scene.create_node(tab_a, NodeKind::Box);
    scene.set_attr(tab_a, "a11y-role", "tab");
    scene.set_attr(tab_a, "a11y-name", "Preview");
    scene.set_attr(tab_a, "a11y-selected", "true");
    scene.set_attr(tab_a, "a11y-actions", "click,focus");

    let tab_b = NodeId(4);
    scene.create_node(tab_b, NodeKind::Box);
    scene.set_attr(tab_b, "a11y-role", "tab");
    scene.set_attr(tab_b, "a11y-name", "Fingerprint");
    scene.set_attr(tab_b, "a11y-selected", "false");
    scene.set_attr(tab_b, "a11y-actions", "click,focus");
    scene.set_children(tab_list, &[tab_a, tab_b]);

    let combo = NodeId(5);
    scene.create_node(combo, NodeKind::Box);
    scene.set_attr(combo, "a11y-role", "combo-box");
    scene.set_attr(combo, "a11y-name", "Theme");
    scene.set_attr(combo, "a11y-expanded", "false");

    let list_box = NodeId(6);
    scene.create_node(list_box, NodeKind::Box);
    scene.set_attr(list_box, "a11y-role", "list-box");
    scene.set_attr(list_box, "a11y-name", "Picked files");

    let opt_1 = NodeId(7);
    scene.create_node(opt_1, NodeKind::Box);
    scene.set_attr(opt_1, "a11y-role", "list-box-option");
    scene.set_attr(opt_1, "a11y-name", "Report");
    scene.set_attr(opt_1, "a11y-selected", "true");
    scene.set_attr(opt_1, "a11y-actions", "click");

    let opt_2 = NodeId(8);
    scene.create_node(opt_2, NodeKind::Box);
    scene.set_attr(opt_2, "a11y-role", "list-box-option");
    scene.set_attr(opt_2, "a11y-name", "Budget");
    scene.set_attr(opt_2, "a11y-selected", "false");
    scene.set_attr(opt_2, "a11y-actions", "click");
    scene.set_children(list_box, &[opt_1, opt_2]);

    let toolbar = NodeId(9);
    scene.create_node(toolbar, NodeKind::Box);
    scene.set_attr(toolbar, "a11y-role", "toolbar");
    scene.set_attr(toolbar, "a11y-name", "Reading list actions");

    scene.set_children(root, &[tab_list, combo, list_box, toolbar]);
    scene.set_root(Some(root));
    scene.layout(400.0, 240.0, 1.0);

    let mut tree = A11yTree::new();
    let _ = tree.build_initial_update(&mut scene, "Wave2C");

    assert_eq!(
        tree.emitted_node(scene_to_a11y_id(tab_list))
            .unwrap()
            .role(),
        Role::TabList
    );
    let ak_tab_a = tree.emitted_node(scene_to_a11y_id(tab_a)).unwrap();
    assert_eq!(ak_tab_a.role(), Role::Tab);
    assert_eq!(ak_tab_a.is_selected(), Some(true));
    let ak_tab_b = tree.emitted_node(scene_to_a11y_id(tab_b)).unwrap();
    assert_eq!(ak_tab_b.role(), Role::Tab);
    assert_eq!(ak_tab_b.is_selected(), Some(false));

    let ak_combo = tree.emitted_node(scene_to_a11y_id(combo)).unwrap();
    assert_eq!(ak_combo.role(), Role::ComboBox);
    assert_eq!(ak_combo.is_expanded(), Some(false));

    assert_eq!(
        tree.emitted_node(scene_to_a11y_id(list_box))
            .unwrap()
            .role(),
        Role::ListBox
    );
    let ak_opt_1 = tree.emitted_node(scene_to_a11y_id(opt_1)).unwrap();
    assert_eq!(ak_opt_1.role(), Role::ListBoxOption);
    assert_eq!(ak_opt_1.is_selected(), Some(true));
    let ak_opt_2 = tree.emitted_node(scene_to_a11y_id(opt_2)).unwrap();
    assert_eq!(ak_opt_2.role(), Role::ListBoxOption);
    assert_eq!(ak_opt_2.is_selected(), Some(false));

    assert_eq!(
        tree.emitted_node(scene_to_a11y_id(toolbar)).unwrap().role(),
        Role::Toolbar
    );
}

#[test]
fn bounds_are_absolute_and_transforms_reach_accesskit() {
    let mut scene = Scene::new();
    let root = add_node(&mut scene, 1, &[("layout-w", "400"), ("layout-h", "200")]);
    scene.set_attr(root, "layout-pad", "10");
    let inner = add_node(&mut scene, 2, &[("layout-pad", "5")]);
    let leaf = add_node(&mut scene, 3, &[("layout-w", "10"), ("layout-h", "10")]);
    scene.set_children(root, &[inner]);
    scene.set_children(inner, &[leaf]);
    scene.set_root(Some(root));
    scene.layout(400.0, 200.0, 1.5);
    let mut tree = A11yTree::new();
    let _initial = tree.build_initial_update(&mut scene, "Test Window");

    // DIPs scale to physical pixels at the window root only.
    let window = tree.emitted_node(WINDOW_NODE_ID).expect("window");
    assert_eq!(window.transform().map(|t| t.as_coeffs()[0]), Some(1.5));
    // Nested nodes report rects relative to the window, not their parent.
    let leaf_bounds = ak_node(&tree, leaf).bounds().expect("bounds");
    assert_eq!((leaf_bounds.x0, leaf_bounds.y0), (15.0, 15.0));
    assert!(ak_node(&tree, leaf).transform().is_none());

    scene.set_attr(inner, "transform", "translate(30,0)");
    let diff = tree
        .diff(&mut scene, "Test Window")
        .expect("transform diff");
    let inner_node = diff
        .nodes
        .iter()
        .find(|(id, _)| *id == scene_to_a11y_id(inner))
        .map(|(_, node)| node)
        .expect("inner re-emitted");
    let coeffs = inner_node.transform().expect("transform").as_coeffs();
    assert_eq!(coeffs[4], 30.0);
    assert_eq!(coeffs[5], 0.0);
}

#[test]
fn hidden_subtrees_are_omitted_and_graphics_roles_map() {
    let mut scene = Scene::new();
    let root = add_node(&mut scene, 1, &[("layout-w", "200"), ("layout-h", "100")]);
    let chart = add_node(
        &mut scene,
        2,
        &[
            ("a11y-role", "graphics-document"),
            ("a11y-name", "Sales"),
            ("a11y-role-description", "chart"),
        ],
    );
    let series = add_node(&mut scene, 3, &[("a11y-role", "graphics-object")]);
    let point = add_node(&mut scene, 4, &[("a11y-role", "graphics-symbol")]);
    let decoration = add_node(
        &mut scene,
        5,
        &[("a11y-hidden", "true"), ("a11y-id", "deco")],
    );
    let inner = add_node(&mut scene, 6, &[("focusable", "true")]);
    let figure = add_node(&mut scene, 7, &[("a11y-role", "figure")]);
    let list = add_node(&mut scene, 8, &[("a11y-role", "list")]);
    let item = add_node(&mut scene, 9, &[("a11y-role", "list-item")]);
    scene.set_children(series, &[point]);
    scene.set_children(chart, &[series]);
    scene.set_children(decoration, &[inner]);
    scene.set_children(list, &[item]);
    scene.set_children(root, &[chart, decoration, figure, list]);
    scene.set_root(Some(root));
    scene.layout(200.0, 100.0, 1.0);
    let mut tree = A11yTree::new();
    let _initial = tree.build_initial_update(&mut scene, "Test Window");

    assert_eq!(ak_node(&tree, chart).role(), Role::GraphicsDocument);
    assert_eq!(ak_node(&tree, chart).role_description(), Some("chart"));
    assert_eq!(ak_node(&tree, series).role(), Role::GraphicsObject);
    assert_eq!(ak_node(&tree, point).role(), Role::GraphicsSymbol);
    assert_eq!(ak_node(&tree, figure).role(), Role::Figure);
    assert_eq!(ak_node(&tree, list).role(), Role::List);
    assert_eq!(ak_node(&tree, item).role(), Role::ListItem);
    assert!(tree.emitted_node(scene_to_a11y_id(decoration)).is_none());
    assert!(tree.emitted_node(scene_to_a11y_id(inner)).is_none());
    assert!(
        !ak_node(&tree, root)
            .children()
            .contains(&scene_to_a11y_id(decoration))
    );

    // Focus inside a hidden subtree falls back to the window.
    assert!(scene.set_focus(Some(inner)));
    let diff = tree.diff(&mut scene, "Test Window");
    assert!(diff.is_none_or(|d| d.focus == WINDOW_NODE_ID));

    // Un-hiding exposes the subtree again.
    scene.set_attr(decoration, "a11y-hidden", "false");
    let diff = tree.diff(&mut scene, "Test Window").expect("subtree shown");
    assert!(
        diff.nodes
            .iter()
            .any(|(id, _)| *id == scene_to_a11y_id(inner))
    );
}

#[test]
fn canvases_are_images_or_graphics_documents_and_only_labelled_layers_show() {
    let mut scene = Scene::new();
    let root = NodeId(1);
    scene.create_node(root, NodeKind::Box);
    scene.set_attr(root, "layout-w", "300");
    scene.set_attr(root, "layout-h", "100");
    scene.set_attr(root, "layout-dir", "row");
    let picture = NodeId(2);
    let chart = NodeId(3);
    for (id, name) in [(picture, "Logo"), (chart, "Sales")] {
        scene.create_node(id, NodeKind::Canvas);
        scene.set_attr(id, "layout-w", "100");
        scene.set_attr(id, "layout-h", "100");
        scene.set_attr(id, "a11y-name", name);
    }
    scene.set_attr(chart, "focusable", "true");
    let unlabelled = NodeId(4);
    let series = NodeId(5);
    for id in [unlabelled, series] {
        scene.create_node(id, NodeKind::Layer);
        scene.set_attr(id, "layer-kind", "rects");
    }
    scene.set_attr(series, "a11y-name", "Revenue");
    scene.set_children(chart, &[unlabelled, series]);
    scene.set_children(root, &[picture, chart]);
    scene.set_root(Some(root));
    scene.layout(300.0, 100.0, 1.0);
    let mut tree = A11yTree::new();
    let _initial = tree.build_initial_update(&mut scene, "Test Window");

    assert_eq!(ak_node(&tree, picture).role(), Role::Image);
    assert_eq!(ak_node(&tree, chart).role(), Role::GraphicsDocument);
    assert_eq!(ak_node(&tree, series).role(), Role::GraphicsObject);
    assert_eq!(ak_node(&tree, series).role_description(), Some("layer"));
    assert!(tree.emitted_node(scene_to_a11y_id(unlabelled)).is_none());
    assert_eq!(
        ak_node(&tree, chart).children(),
        [scene_to_a11y_id(series)],
        "unlabelled layers are not exposed"
    );
}

/// A focusable 300x100 chart (world 0..3 x 0..1) with a labelled layer of
/// three bars.
fn bar_chart(threshold: Option<&str>) -> (Scene, NodeId, NodeId) {
    let mut scene = Scene::new();
    let chart = NodeId(1);
    let bars = NodeId(2);
    scene.create_node(chart, NodeKind::Canvas);
    for (k, v) in [
        ("layout-w", "300"),
        ("layout-h", "100"),
        ("canvas-world", "0,0,3,1"),
        ("canvas-fit", "fill"),
        ("focusable", "true"),
        ("a11y-name", "Sales"),
    ] {
        scene.set_attr(chart, k, v);
    }
    if let Some(t) = threshold {
        scene.set_attr(chart, "canvas-a11y-threshold", t);
    }
    scene.create_node(bars, NodeKind::Layer);
    for (k, v) in [
        ("layer-key", "q"),
        ("layer-kind", "rects"),
        ("layer-x", "0,1,2"),
        ("layer-y", "0"),
        ("layer-w", "1"),
        ("layer-h", "1"),
        ("layer-ids", "10,11,12"),
        ("layer-fill", "#FF0000FF"),
        ("layer-a11y-labels", "Q1\nQ2\nQ3"),
        ("a11y-name", "Revenue"),
    ] {
        scene.set_attr(bars, k, v);
    }
    scene.set_children(chart, &[bars]);
    scene.set_root(Some(chart));
    scene.layout(300.0, 100.0, 1.0);
    (scene, chart, bars)
}

#[test]
fn labelled_marks_are_graphics_symbols_with_bounds_and_set_positions() {
    let (mut scene, _, bars) = bar_chart(None);
    let mut tree = A11yTree::new();
    let _ = tree.build_initial_update(&mut scene, "Test Window");
    assert_eq!(
        ak_node(&tree, bars).children(),
        [
            mark_node_id(bars, 10),
            mark_node_id(bars, 11),
            mark_node_id(bars, 12)
        ]
    );
    let q2 = tree.emitted_node(mark_node_id(bars, 11)).unwrap();
    assert_eq!(q2.role(), Role::GraphicsSymbol);
    assert_eq!(q2.label(), Some("Q2"));
    assert_eq!(q2.position_in_set(), Some(2));
    assert_eq!(q2.size_of_set(), Some(3));
    let b = q2.bounds().unwrap();
    assert_eq!((b.x0, b.y0, b.x1, b.y1), (100.0, 0.0, 200.0, 100.0));
    assert_eq!(a11y_to_mark_id(mark_node_id(bars, 11)), Some((bars, 11)));
    assert_eq!(a11y_to_scene_id(mark_node_id(bars, 11)), None);
}

/// `RGEO` v1 bytes of a unit square centred on the origin.
fn unit_square_rgeo() -> Vec<u8> {
    let mut out = Vec::new();
    out.extend(b"RGEO");
    out.extend([1, 0, 1, 0]);
    for v in [1.0f64, 1.0, 0.0, 0.0] {
        out.extend(v.to_le_bytes());
    }
    for v in [1u32, 5, 4, 0, 0] {
        out.extend(v.to_le_bytes());
    }
    out.extend(0.0f32.to_le_bytes());
    out.extend(0u32.to_le_bytes());
    out.extend(1u32.to_le_bytes());
    for v in [0u32, 0, 5, 0] {
        out.extend(v.to_le_bytes());
    }
    for v in [-0.5f32, -0.5, 0.5, 0.5] {
        out.extend(v.to_le_bytes());
    }
    out.extend([0, 1, 1, 1, 4]);
    for (x, y) in [(-0.5f32, -0.5f32), (0.5, -0.5), (0.5, 0.5), (-0.5, 0.5)] {
        out.extend(x.to_le_bytes());
        out.extend(y.to_le_bytes());
    }
    out
}

#[test]
fn symbols_and_labels_marks_expose_their_drawn_bounds() {
    let mut scene = Scene::new();
    let chart = NodeId(1);
    let dots = NodeId(2);
    let names = NodeId(3);
    scene.create_node(chart, NodeKind::Canvas);
    for (k, v) in [
        ("layout-w", "200"),
        ("layout-h", "100"),
        ("canvas-world", "0,0,2,1"),
        ("canvas-fit", "fill"),
        ("canvas-viewport", "0,0,2,2"),
        ("a11y-name", "Map"),
    ] {
        scene.set_attr(chart, k, v);
    }
    scene.create_node(dots, NodeKind::Layer);
    for (k, v) in [
        ("layer-kind", "symbols"),
        ("layer-x", "0.25,0.5"),
        ("layer-y", "0.25"),
        ("layer-size", "10,6"),
        ("layer-fill", "#FF0000FF"),
        ("layer-a11y-labels", "Depot\nYard"),
        ("a11y-name", "Sites"),
    ] {
        scene.set_attr(dots, k, v);
    }
    let square = host_scene::prepare_layer_buffer(0, &unit_square_rgeo()).unwrap();
    scene
        .attach_buffer(dots, 0, Some(std::sync::Arc::new(square)))
        .unwrap();
    scene.create_node(names, NodeKind::Layer);
    for (k, v) in [
        ("layer-kind", "labels"),
        ("layer-x", "0.25"),
        ("layer-y", "0.375"),
        ("layer-text", "Ab"),
        ("layer-font-size", "10"),
        ("a11y-name", "Names"),
    ] {
        scene.set_attr(names, k, v);
    }
    scene.set_children(chart, &[dots, names]);
    scene.set_root(Some(chart));
    scene.layout(200.0, 100.0, 1.0);
    let mut tree = A11yTree::new();
    let _ = tree.build_initial_update(&mut scene, "Test Window");

    // Zoomed 2x: world (0.25, 0.25) is DIP (50, 50); symbols stay 10 DIPs.
    let depot = tree.emitted_node(mark_node_id(dots, 0)).unwrap();
    assert_eq!(depot.role(), Role::GraphicsSymbol);
    assert_eq!(depot.label(), Some("Depot"));
    let b = depot.bounds().unwrap();
    assert_eq!((b.x0, b.y0, b.x1, b.y1), (45.0, 45.0, 55.0, 55.0));
    let yard = tree
        .emitted_node(mark_node_id(dots, 1))
        .unwrap()
        .bounds()
        .unwrap();
    assert_eq!(
        (yard.x0, yard.y0, yard.x1, yard.y1),
        (97.0, 47.0, 103.0, 53.0)
    );

    // A label's text is its accessible label; its box centres on its point
    // (no fonts here, so the size is the 0.55 em / 1.25 em estimate).
    let ab = tree.emitted_node(mark_node_id(names, 0)).unwrap();
    assert_eq!(ab.label(), Some("Ab"));
    let b = ab.bounds().unwrap();
    assert_eq!((b.x0, b.y0, b.x1, b.y1), (44.5, 68.75, 55.5, 81.25));
}

#[test]
fn mark_actions_focus_and_click_through_the_scene_and_report_mark_payloads() {
    let (mut scene, chart, bars) = bar_chart(None);
    let mut tree = A11yTree::new();
    let _ = tree.build_initial_update(&mut scene, "Test Window");
    let request = |action| ActionRequest {
        action,
        target_tree: TreeId::ROOT,
        target_node: mark_node_id(bars, 12),
        data: None,
    };
    let focus = tree.translate_action(&request(Action::Focus)).unwrap();
    assert_eq!(
        focus,
        SceneAction::MarkFocus {
            layer: bars,
            mark_id: 12
        }
    );
    tree.apply_action(&mut scene, &focus);
    assert_eq!(scene.focused_mark(), Some((bars, 12)));
    let update = tree.diff(&mut scene, "Test Window").unwrap();
    assert_eq!(
        update.focus,
        mark_node_id(bars, 12),
        "UIA focus is on the mark"
    );
    let click = tree.translate_action(&request(Action::Click)).unwrap();
    tree.apply_action(&mut scene, &click);
    let payloads: Vec<String> = scene
        .drain_events()
        .into_iter()
        .filter_map(|e| match e {
            SceneEvent::A11yAction { node, payload } if node == chart => Some(payload),
            _ => None,
        })
        .collect();
    assert_eq!(payloads, ["mark:q:12:focus", "mark:q:12:click"]);
}

#[test]
fn large_layers_expose_a_window_around_the_focused_mark() {
    let (mut scene, chart, bars) = bar_chart(Some("2"));
    let mut tree = A11yTree::new();
    let _ = tree.build_initial_update(&mut scene, "Test Window");
    assert_eq!(
        ak_node(&tree, bars).children(),
        [mark_node_id(bars, 10), mark_node_id(bars, 11)]
    );
    assert_eq!(
        ak_node(&tree, bars).description(),
        Some("3 items; use arrow keys or companion data table")
    );
    scene.set_focus(Some(chart));
    scene.key_down(Key::End, Modifiers::default());
    let _ = tree.diff(&mut scene, "Test Window");
    assert_eq!(
        ak_node(&tree, bars).children(),
        [mark_node_id(bars, 11), mark_node_id(bars, 12)]
    );
}

#[test]
fn prim_image_defaults_to_image_role_and_honors_override_and_hidden() {
    let mut scene = Scene::new();
    let root = add_node(&mut scene, 1, &[("layout-w", "200"), ("layout-h", "100")]);

    let photo = NodeId(2);
    scene.create_node(photo, NodeKind::Image);
    scene.set_attr(photo, "layout-w", "48");
    scene.set_attr(photo, "layout-h", "48");
    scene.set_attr(photo, "a11y-name", "Company logo");

    let overridden = NodeId(3);
    scene.create_node(overridden, NodeKind::Image);
    scene.set_attr(overridden, "layout-w", "48");
    scene.set_attr(overridden, "layout-h", "48");
    scene.set_attr(overridden, "a11y-role", "figure");
    scene.set_attr(overridden, "a11y-name", "Hero figure");

    let decorative = NodeId(4);
    scene.create_node(decorative, NodeKind::Image);
    scene.set_attr(decorative, "layout-w", "48");
    scene.set_attr(decorative, "layout-h", "48");
    scene.set_attr(decorative, "a11y-hidden", "true");

    scene.set_children(root, &[photo, overridden, decorative]);
    scene.set_root(Some(root));
    scene.layout(200.0, 100.0, 1.0);

    let mut tree = A11yTree::new();
    let _ = tree.build_initial_update(&mut scene, "Images");

    let ak_photo = ak_node(&tree, photo);
    assert_eq!(ak_photo.role(), Role::Image);
    assert_eq!(ak_photo.label(), Some("Company logo"));

    let ak_overridden = ak_node(&tree, overridden);
    assert_eq!(ak_overridden.role(), Role::Figure);
    assert_eq!(ak_overridden.label(), Some("Hero figure"));

    assert!(
        tree.emitted_node(scene_to_a11y_id(decorative)).is_none(),
        "decorative a11y-hidden image must be omitted from the accessibility tree"
    );
    assert_eq!(
        ak_node(&tree, root).children(),
        [scene_to_a11y_id(photo), scene_to_a11y_id(overridden)]
    );
}

#[test]
fn flat_tree_items_nest_under_ancestor_by_a11y_level() {
    let mut scene = Scene::new();
    let tree_box = add_node(
        &mut scene,
        1,
        &[
            ("a11y-role", "tree"),
            ("a11y-name", "Picked files"),
            ("layout-w", "240"),
            ("layout-h", "180"),
        ],
    );
    let scroll = NodeId(2);
    scene.create_node(scroll, NodeKind::Scroll);
    scene.set_attr(scroll, "a11y-role", "generic");
    scene.set_attr(scroll, "layout-w", "240");
    scene.set_attr(scroll, "layout-h", "180");

    let group_txt = add_node(
        &mut scene,
        10,
        &[
            ("a11y-role", "tree-item"),
            ("a11y-name", ".txt (1)"),
            ("a11y-level", "1"),
            ("a11y-expanded", "true"),
        ],
    );
    let child_hello = add_node(
        &mut scene,
        11,
        &[
            ("a11y-role", "tree-item"),
            ("a11y-name", "hello.txt"),
            ("a11y-level", "2"),
        ],
    );
    let group_md = add_node(
        &mut scene,
        12,
        &[
            ("a11y-role", "tree-item"),
            ("a11y-name", ".md (1)"),
            ("a11y-level", "1"),
            ("a11y-expanded", "false"),
        ],
    );

    scene.set_children(scroll, &[group_txt, child_hello, group_md]);
    scene.set_children(tree_box, &[scroll]);
    scene.set_root(Some(tree_box));
    scene.layout(240.0, 180.0, 1.0);

    let mut tree = A11yTree::new();
    let _ = tree.build_initial_update(&mut scene, "Files");

    assert_eq!(
        ak_node(&tree, scroll).children(),
        [scene_to_a11y_id(group_txt), scene_to_a11y_id(group_md)],
        "level-2 TreeItem must not remain a direct sibling of its level-1 group"
    );
    assert_eq!(
        ak_node(&tree, group_txt).children(),
        [scene_to_a11y_id(child_hello)],
        "level-2 TreeItem must be nested under its preceding level-1 TreeItem"
    );
    assert!(ak_node(&tree, group_md).children().is_empty());
}

#[test]
fn new_roles_multiselectable_spans_and_status_text_label_propagation() {
    let mut scene = Scene::new();
    let root = add_node(&mut scene, 1, &[("layout-w", "600"), ("layout-h", "400")]);

    let tree_grid = add_node(
        &mut scene,
        10,
        &[
            ("a11y-role", "tree-grid"),
            ("a11y-name", "Inventory"),
            ("a11y-multiselectable", "true"),
            ("a11y-row-count", "10"),
            ("a11y-col-count", "3"),
        ],
    );
    let header_bar = add_node(&mut scene, 11, &[("a11y-role", "header")]);
    let row_hdr = add_node(
        &mut scene,
        12,
        &[
            ("a11y-role", "row-header"),
            ("a11y-name", "Group A"),
            ("a11y-row-span", "2"),
            ("a11y-col-span", "3"),
        ],
    );

    // Live-region Status text without explicit `a11y-name` propagates text_content to label.
    let http_status = NodeId(20);
    scene.create_node(http_status, NodeKind::Text);
    scene.set_text(http_status, "HTTP 200 OK");
    scene.set_attr(http_status, "a11y-role", "status");
    scene.set_attr(http_status, "a11y-live", "polite");

    // Plain Text (Role::Label) without explicit `a11y-name` also propagates text_content to label.
    let plain_label = NodeId(21);
    scene.create_node(plain_label, NodeKind::Text);
    scene.set_text(plain_label, "Count: 1");

    // Explicit `a11y-name` takes precedence over text_content.
    let named_status = NodeId(22);
    scene.create_node(named_status, NodeKind::Text);
    scene.set_text(named_status, "42%");
    scene.set_attr(named_status, "a11y-role", "status");
    scene.set_attr(named_status, "a11y-name", "Sync status");

    scene.set_children(tree_grid, &[header_bar, row_hdr]);
    scene.set_children(root, &[tree_grid, http_status, plain_label, named_status]);
    scene.set_root(Some(root));
    scene.layout(600.0, 400.0, 1.0);

    let mut tree = A11yTree::new();
    let _ = tree.build_initial_update(&mut scene, "Phase1");

    let ak_tg = ak_node(&tree, tree_grid);
    assert_eq!(ak_tg.role(), Role::TreeGrid);
    assert!(ak_tg.is_multiselectable());

    assert_eq!(ak_node(&tree, header_bar).role(), Role::Header);

    let ak_rh = ak_node(&tree, row_hdr);
    assert_eq!(ak_rh.role(), Role::RowHeader);
    assert_eq!(ak_rh.row_span(), Some(2));
    assert_eq!(ak_rh.column_span(), Some(3));

    let ak_http = ak_node(&tree, http_status);
    assert_eq!(ak_http.role(), Role::Status);
    assert_eq!(ak_http.label(), Some("HTTP 200 OK"));
    assert_eq!(ak_http.value(), Some("HTTP 200 OK"));

    let ak_plain = ak_node(&tree, plain_label);
    assert_eq!(ak_plain.role(), Role::Label);
    assert_eq!(ak_plain.label(), Some("Count: 1"));

    let ak_named = ak_node(&tree, named_status);
    assert_eq!(ak_named.label(), Some("Sync status"));
    assert_eq!(ak_named.value(), Some("42%"));
}

#[test]
fn ancestor_scoped_labelled_by_prevents_cross_section_collision() {
    let mut scene = Scene::new();
    let root = add_node(&mut scene, 1, &[("layout-w", "600"), ("layout-h", "400")]);

    let global_hint = NodeId(2);
    scene.create_node(global_hint, NodeKind::Text);
    scene.set_text(global_hint, "Global guidance");
    scene.set_attr(global_hint, "a11y-id", "shared-hint");

    let section_a = add_node(&mut scene, 10, &[]);
    let label_a = NodeId(11);
    scene.create_node(label_a, NodeKind::Text);
    scene.set_text(label_a, "Work Notes");
    scene.set_attr(label_a, "a11y-id", "notes-label");
    let wrapper_a = add_node(&mut scene, 12, &[]);
    let input_a = NodeId(13);
    scene.create_node(input_a, NodeKind::TextEdit);
    scene.set_attr(input_a, "a11y-labelled-by", "notes-label");
    scene.set_attr(input_a, "a11y-described-by", "shared-hint");
    scene.set_children(wrapper_a, &[input_a]);
    scene.set_children(section_a, &[label_a, wrapper_a]);

    let section_b = add_node(&mut scene, 20, &[]);
    let label_b = NodeId(21);
    scene.create_node(label_b, NodeKind::Text);
    scene.set_text(label_b, "Personal Notes");
    scene.set_attr(label_b, "a11y-id", "notes-label");
    let input_b = NodeId(22);
    scene.create_node(input_b, NodeKind::TextEdit);
    scene.set_attr(input_b, "a11y-labelled-by", "notes-label");
    scene.set_children(section_b, &[label_b, input_b]);

    scene.set_children(root, &[global_hint, section_a, section_b]);
    scene.set_root(Some(root));
    scene.layout(600.0, 400.0, 1.0);

    let mut tree = A11yTree::new();
    let _ = tree.build_initial_update(&mut scene, "ScopedLabels");

    assert_eq!(
        ak_node(&tree, input_a).labelled_by(),
        &[scene_to_a11y_id(label_a)],
        "input_a must resolve to its nearest ancestor-scoped label_a"
    );
    assert_eq!(
        ak_node(&tree, input_b).labelled_by(),
        &[scene_to_a11y_id(label_b)],
        "input_b must resolve to its nearest ancestor-scoped label_b"
    );
    assert_eq!(
        ak_node(&tree, input_a).described_by(),
        &[scene_to_a11y_id(global_hint)],
        "unique window-global id must resolve via fallback"
    );
}

#[test]
fn diff_with_sidecar_populates_announcements_stable_ids_and_scroll_metrics() {
    let mut scene = Scene::new();
    let root = add_node(&mut scene, 1, &[("layout-w", "400"), ("layout-h", "200")]);

    let scroll = NodeId(2);
    scene.create_node(scroll, NodeKind::Scroll);
    scene.set_attr(scroll, "scroll-axis", "y");
    scene.set_attr(scroll, "layout-w", "200");
    scene.set_attr(scroll, "layout-h", "100");

    let tall_row = add_node(
        &mut scene,
        3,
        &[
            ("layout-w", "200"),
            ("layout-h", "400"),
            ("a11y-role", "row"),
            ("a11y-stable-key", "row:paper"),
        ],
    );
    scene.set_children(scroll, &[tall_row]);
    scene.set_children(root, &[scroll]);
    scene.set_root(Some(root));
    scene.layout(400.0, 200.0, 1.0);
    scene.scroll_to(scroll, 0.0, 150.0);

    scene.set_attr(
        tall_row,
        "a11y-announce",
        "1|assertive|action-aborted|roc.validation|Enter a whole number.",
    );

    let mut tree = A11yTree::new();
    let (_, sidecar) =
        tree.build_initial_update_with_sidecar(&mut scene, "Sidecar", &DefaultWordBreaker);

    assert_eq!(sidecar.announcements.len(), 1);
    assert_eq!(
        sidecar.announcements[0].politeness,
        AnnouncementPoliteness::Assertive
    );
    assert_eq!(
        sidecar.announcements[0].kind,
        AnnouncementKind::ActionAborted
    );
    assert_eq!(sidecar.announcements[0].text, "Enter a whole number.");

    assert_eq!(
        sidecar.stable_ids.get(&scene_to_a11y_id(tall_row)),
        Some(&stable_key_hash("row:paper"))
    );

    let metrics = sidecar
        .scroll_metrics
        .get(&scene_to_a11y_id(scroll))
        .expect("scroll metrics populated");
    assert!(!metrics.horizontally_scrollable());
    assert!(metrics.vertically_scrollable());
    assert_eq!(metrics.view_h, 100.0);
    assert_eq!(metrics.content_h, 400.0);
    assert!((metrics.vertical_view_size() - 25.0).abs() < 0.01);
    assert!((metrics.vertical_scroll_percent().unwrap() - 50.0).abs() < 0.01);
    assert_eq!(metrics.horizontal_scroll_percent(), None);

    // Unchanged frame with no new announcement -> None.
    assert!(
        tree.diff_with_sidecar(&mut scene, "Sidecar", &DefaultWordBreaker)
            .is_none()
    );

    // Same text with bumped seq emits a sidecar even with zero node diffs.
    scene.set_attr(
        tall_row,
        "a11y-announce",
        "2|assertive|action-aborted|roc.validation|Enter a whole number.",
    );
    let (update, sidecar2) = tree
        .diff_with_sidecar(&mut scene, "Sidecar", &DefaultWordBreaker)
        .expect("announcement-only diff must emit");
    assert!(update.nodes.is_empty());
    assert_eq!(sidecar2.announcements.len(), 1);
    assert_eq!(sidecar2.announcements[0].seq, 2);

    // Verify VirtualCollectionSnapshot & OverlayTargetKey pure sidecar structs.
    let snap = VirtualCollectionSnapshot {
        generation: 1,
        total_rows: 100_000,
        column_count: 4,
        rows: vec![VirtualRowEntry {
            row_index: 75_000,
            stable_slot: 42,
            stable_key: None,
            key: "row-75000".to_owned(),
            name: "Row 75000".to_owned(),
            cell_values: vec!["Row 75000".to_owned(), "Active".to_owned()],
            selected: false,
        }],
    };
    assert_eq!(snap.total_rows, 100_000);
    let overlay_key = OverlayTargetKey {
        surface_id: 0x1234,
        root_node: WINDOW_NODE_ID,
    };
    assert_eq!(overlay_key.root_node, WINDOW_NODE_ID);
}

#[test]
fn custom_actions_one_through_six_translate_and_apply() {
    let mut scene = Scene::new();
    let root = add_node(&mut scene, 1, &[("layout-w", "400"), ("layout-h", "200")]);

    let cell = add_node(
        &mut scene,
        10,
        &[
            ("a11y-role", "cell"),
            ("a11y-name", "Paper"),
            (
                "a11y-actions",
                "expand,collapse,select,add-to-selection,remove-from-selection",
            ),
        ],
    );
    let grid = add_node(&mut scene, 11, &[("a11y-role", "grid")]);
    let scroll = NodeId(12);
    scene.create_node(scroll, NodeKind::Scroll);
    scene.set_attr(scroll, "scroll-axis", "both");
    scene.set_attr(scroll, "layout-w", "100");
    scene.set_attr(scroll, "layout-h", "100");
    let big_child = add_node(&mut scene, 13, &[("layout-w", "500"), ("layout-h", "500")]);
    scene.set_children(scroll, &[big_child]);
    scene.set_children(root, &[cell, grid, scroll]);
    scene.set_root(Some(root));
    scene.layout(400.0, 200.0, 1.0);

    let mut tree = A11yTree::new();
    let _ = tree.build_initial_update(&mut scene, "CustomActions");

    // Verify exposed actions on `cell`.
    let ak_cell = ak_node(&tree, cell);
    assert!(ak_cell.supports_action(Action::Expand));
    assert!(ak_cell.supports_action(Action::Collapse));
    assert!(ak_cell.supports_action(Action::CustomAction));
    let custom_ids: Vec<i32> = ak_cell.custom_actions().iter().map(|c| c.id).collect();
    assert_eq!(
        custom_ids,
        vec![
            CUSTOM_ACTION_SELECT,
            CUSTOM_ACTION_ADD_TO_SELECTION,
            CUSTOM_ACTION_REMOVE_FROM_SELECTION,
        ]
    );

    // 1..=3 Selection actions.
    let req1 = encode_custom_action_request(scene_to_a11y_id(cell), CUSTOM_ACTION_SELECT);
    let req2 = encode_custom_action_request(scene_to_a11y_id(cell), CUSTOM_ACTION_ADD_TO_SELECTION);
    let req3 =
        encode_custom_action_request(scene_to_a11y_id(cell), CUSTOM_ACTION_REMOVE_FROM_SELECTION);
    let act1 = tree.translate_action(&req1).unwrap();
    let act2 = tree.translate_action(&req2).unwrap();
    let act3 = tree.translate_action(&req3).unwrap();
    assert_eq!(act1, SceneAction::Select { node: cell });
    assert_eq!(act2, SceneAction::AddToSelection { node: cell });
    assert_eq!(act3, SceneAction::RemoveFromSelection { node: cell });

    // 4 RealizeRow action.
    let req4 = encode_realize_row_request(scene_to_a11y_id(grid), 75_000);
    let act4 = tree.translate_action(&req4).unwrap();
    assert_eq!(
        act4,
        SceneAction::RealizeRow {
            node: grid,
            row_index: 75_000,
        }
    );
    // Bare CustomAction(4) also translates cleanly.
    let bare4 = encode_custom_action_request(scene_to_a11y_id(grid), CUSTOM_ACTION_REALIZE_ROW);
    assert_eq!(
        tree.translate_action(&bare4),
        Some(SceneAction::RealizeRow {
            node: grid,
            row_index: 0,
        })
    );

    // 5 ScrollToPercent action.
    let req5 = encode_scroll_to_percent_request(scene_to_a11y_id(scroll), Some(25.0), Some(50.0));
    let act5 = tree.translate_action(&req5).unwrap();
    assert_eq!(
        act5,
        SceneAction::ScrollToPercent {
            node: scroll,
            horizontal: Some(25.0),
            vertical: Some(50.0),
        }
    );
    let bare5 =
        encode_custom_action_request(scene_to_a11y_id(scroll), CUSTOM_ACTION_SCROLL_TO_PERCENT);
    assert_eq!(
        tree.translate_action(&bare5),
        Some(SceneAction::ScrollToPercent {
            node: scroll,
            horizontal: None,
            vertical: None,
        })
    );

    // 6 ScrollByAmount action.
    let req6 = encode_scroll_by_amount_request(
        scene_to_a11y_id(scroll),
        ScrollAmount::SmallIncrement,
        ScrollAmount::LargeIncrement,
    );
    let act6 = tree.translate_action(&req6).unwrap();
    assert_eq!(
        act6,
        SceneAction::ScrollByAmount {
            node: scroll,
            horizontal: ScrollAmount::SmallIncrement,
            vertical: ScrollAmount::LargeIncrement,
        }
    );
    let bare6 =
        encode_custom_action_request(scene_to_a11y_id(scroll), CUSTOM_ACTION_SCROLL_BY_AMOUNT);
    assert_eq!(
        tree.translate_action(&bare6),
        Some(SceneAction::ScrollByAmount {
            node: scroll,
            horizontal: ScrollAmount::NoAmount,
            vertical: ScrollAmount::NoAmount,
        })
    );

    // Unknown custom action ID returns None.
    let bad = encode_custom_action_request(scene_to_a11y_id(cell), 99);
    assert_eq!(tree.translate_action(&bad), None);

    // Apply all 6 actions and verify wire payloads + direct scroll mutation.
    for action in [&act1, &act2, &act3, &act4, &act5, &act6] {
        tree.apply_action(&mut scene, action);
    }

    let scroll_node = scene.node(scroll).unwrap();
    assert!(
        scroll_node.scroll_x > 100.0 && scroll_node.scroll_y > 200.0,
        "ScrollToPercent + ScrollByAmount must advance scroll offsets: ({}, {})",
        scroll_node.scroll_x,
        scroll_node.scroll_y
    );

    let payloads: Vec<(NodeId, String)> = scene
        .drain_events()
        .into_iter()
        .filter_map(|e| match e {
            SceneEvent::A11yAction { node, payload } => Some((node, payload)),
            _ => None,
        })
        .collect();
    assert_eq!(
        payloads,
        vec![
            (cell, "select".to_owned()),
            (cell, "add-to-selection".to_owned()),
            (cell, "remove-from-selection".to_owned()),
            (grid, "realize-row:75000".to_owned()),
            (scroll, "scroll-to-percent:25,50".to_owned()),
            (
                scroll,
                "scroll-by-amount:small-increment,large-increment".to_owned()
            ),
        ]
    );
}

struct FixedTwoByteWordBreaker;

impl WordBreaker for FixedTwoByteWordBreaker {
    fn prev_word_boundary(&self, _text: &str, byte_index: usize) -> usize {
        byte_index.saturating_sub(2)
    }

    fn next_word_boundary(&self, text: &str, byte_index: usize) -> usize {
        (byte_index + 2).min(text.len())
    }
}

#[test]
fn word_breaker_blink_independent_selection_and_multiline_newlines() {
    // 1. Custom WordBreaker drives `word_starts` on generated TextRuns.
    let mut scene = Scene::new();
    let root = add_node(&mut scene, 1, &[("layout-w", "320"), ("layout-h", "240")]);

    let empty_edit = NodeId(2);
    scene.create_node(empty_edit, NodeKind::TextEdit);
    scene.set_attr(empty_edit, "layout-w", "280");
    scene.set_attr(empty_edit, "layout-h", "32");

    let multi_edit = NodeId(3);
    scene.create_node(multi_edit, NodeKind::TextEdit);
    scene.set_attr(multi_edit, "layout-w", "280");
    scene.set_attr(multi_edit, "layout-h", "120");
    scene.set_attr(multi_edit, "multiline", "true");
    scene.set_attr(multi_edit, "edit-read-only", "true");
    scene.set_attr(multi_edit, "value", "abcdef\nline two\n\nlast\n");

    scene.set_children(root, &[empty_edit, multi_edit]);
    scene.set_root(Some(root));
    scene.layout(320.0, 240.0, 1.0);

    // Focus empty edit — collapsed caret at byte 0 is always emitted.
    assert!(scene.set_focus(Some(empty_edit)));

    // Also verify selection emission when `PlainEditor::is_cursor_visible()` is false
    // (e.g. during IME composition with hidden cursor).
    let hidden_cursor_edit = NodeId(4);
    scene.create_node(hidden_cursor_edit, NodeKind::TextEdit);
    scene.set_attr(hidden_cursor_edit, "layout-w", "280");
    scene.set_attr(hidden_cursor_edit, "layout-h", "32");
    scene.set_attr(hidden_cursor_edit, "value", "hello");
    scene.set_children(root, &[empty_edit, multi_edit, hidden_cursor_edit]);
    scene.layout(320.0, 240.0, 1.0);
    {
        let mut edit = scene
            .node_mut(hidden_cursor_edit)
            .unwrap()
            .text_edit
            .take()
            .unwrap();
        let (font_cx, layout_cx) = scene.text_contexts_mut();
        edit.ime_preedit("x", None, font_cx, layout_cx);
        assert!(
            !edit.editor().is_cursor_visible(),
            "IME preedit with cursor=None hides visual cursor"
        );
        let mut bridge = ParleyAccessBridge::default();
        let mut node = accesskit::Node::new(Role::TextInput);
        let mut runs = Vec::new();
        bridge.build_text_runs(
            &mut runs,
            &mut node,
            edit.editor_mut(),
            font_cx,
            layout_cx,
            (0.0, 0.0),
            &FixedTwoByteWordBreaker,
            |idx| accesskit::NodeId(5000 + u64::from(idx)),
        );
        assert!(
            node.text_selection().is_some(),
            "TextSelection must be emitted even when editor.is_cursor_visible() is false"
        );
        scene.node_mut(hidden_cursor_edit).unwrap().text_edit = Some(edit);
    }

    // Select "line" (bytes 7..11) on unfocused read-only multiline editor.
    let mut multi_state = scene
        .node_mut(multi_edit)
        .unwrap()
        .text_edit
        .take()
        .unwrap();
    {
        let (font_cx, layout_cx) = scene.text_contexts_mut();
        multi_state.select_byte_range(7, 11, font_cx, layout_cx);
    }
    scene.node_mut(multi_edit).unwrap().text_edit = Some(multi_state);

    let mut tree = A11yTree::new();
    let _ = tree.build_initial_update_with_sidecar(&mut scene, "Text", &FixedTwoByteWordBreaker);

    // Focused empty edit emits collapsed caret at (run0, 0).
    let ak_empty = ak_node(&tree, empty_edit);
    let empty_sel = ak_empty
        .text_selection()
        .expect("focused empty edit must emit collapsed caret at byte 0");
    assert_eq!(empty_sel.anchor.character_index, 0);
    assert_eq!(empty_sel.focus.character_index, 0);
    assert_eq!(empty_sel.anchor.node, ak_empty.children()[0]);

    // Unfocused read-only multiline edit with selection emits exact TextSelection.
    let ak_multi = ak_node(&tree, multi_edit);
    let multi_sel = ak_multi
        .text_selection()
        .expect("unfocused read-only edit with selection must emit TextSelection");
    let bridge = tree.text_bridge(multi_edit).unwrap();
    assert_eq!(bridge.text_selection_to_bytes(multi_sel), Some((7, 11)));

    // Concatenating all TextRun values round-trips exact multiline text with `\n`.
    let mut joined = String::new();
    for &cid in ak_multi.children() {
        let run = tree.emitted_node(cid).unwrap();
        joined.push_str(run.value().unwrap_or(""));
    }
    assert_eq!(joined, "abcdef\nline two\n\nlast\n");

    // First run (`"abcdef\n"`) must have `word_starts` computed via FixedTwoByteWordBreaker (`[0, 2, 4]`)
    // and must NOT link `next_on_line` across the hard `\n` into line 2.
    let first_run = tree.emitted_node(ak_multi.children()[0]).unwrap();
    assert_eq!(first_run.word_starts(), &[0, 2, 4]);
    assert_eq!(first_run.next_on_line(), None);
}

#[test]
fn collection_containers_propagate_child_scroll_metrics_to_sidecar() {
    let mut scene = Scene::new();
    let root = add_node(&mut scene, 1, &[("layout-w", "400"), ("layout-h", "300")]);

    let grid = add_node(
        &mut scene,
        10,
        &[
            ("a11y-role", "grid"),
            ("a11y-name", "Inventory"),
            ("layout-w", "360"),
            ("layout-h", "120"),
        ],
    );
    let scroll = NodeId(11);
    scene.create_node(scroll, NodeKind::Scroll);
    scene.set_attr(scroll, "layout-w", "360");
    scene.set_attr(scroll, "layout-h", "120");
    scene.set_attr(scroll, "scroll-axis", "y");

    let row = add_node(
        &mut scene,
        12,
        &[
            ("a11y-role", "row"),
            ("a11y-name", "Row 1"),
            ("layout-w", "360"),
            ("layout-h", "600"),
        ],
    );

    scene.set_children(scroll, &[row]);
    scene.set_children(grid, &[scroll]);
    scene.set_children(root, &[grid]);
    scene.set_root(Some(root));
    scene.layout(400.0, 300.0, 1.0);
    scene.scroll_to(scroll, 0.0, 240.0);

    let mut tree = A11yTree::new();
    let (_, sidecar) =
        tree.build_initial_update_with_sidecar(&mut scene, "GridScroll", &DefaultWordBreaker);

    let scroll_metrics = sidecar
        .scroll_metrics
        .get(&scene_to_a11y_id(scroll))
        .expect("child scroll metrics present");
    let grid_metrics = sidecar
        .scroll_metrics
        .get(&scene_to_a11y_id(grid))
        .expect("enclosing Grid container must inherit child ScrollA11yMetrics");

    assert_eq!(grid_metrics, scroll_metrics);
    assert!(grid_metrics.vertically_scrollable());
    assert!(!grid_metrics.horizontally_scrollable());
    assert!((grid_metrics.vertical_view_size() - 20.0).abs() < 0.01);
    assert!((grid_metrics.vertical_scroll_percent().unwrap() - 50.0).abs() < 0.01);
}
