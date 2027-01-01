import FluentControls
import Primitive
import Program
import Signals exposing [Elem, HandlerOf, Signal]

## Platform-private form history & multi-step workflows:
## opaque `UndoStack(s)` with bounded capacity, edit coalescing, and
## revision-based `is_dirty` tracking; `undo_accelerators` (`Ctrl+Z` / `Ctrl+Y` /
## `Ctrl+Shift+Z` via `Signals.on_document_key`); and Fluent 2 `wizard` / `stepper`
## controls with validation gating and `a11y-pos-in-set` / `a11y-set-size`.
FormsHistory := [].{

	## Configuration for `UndoStack.with_config`.
	UndoConfig := {
		limit : U64 ?? 100,
		coalesce_ms : I64 ?? 750,
	}

	## One recorded history checkpoint inside an `UndoStack`.
	UndoEntry(s) : {
		state : s,
		label : Str,
		revision : U64,
	}

	## Opaque bounded undo/redo stack backed by a fixed-capacity ring buffer,
	## with edit coalescing and `saved_revision` dirty tracking.
	UndoStack(s) :: {
		snapshots : List(UndoEntry(s)),
		start : U64,
		past_len : U64,
		present : UndoEntry(s),
		future : List(UndoEntry(s)),
		limit : U64,
		coalesce_ms : I64,
		last_group : Str,
		last_at_ms : I64,
		has_coalesce_window : Bool,
		next_revision : U64,
		saved_revision : U64,
	}.{

		## Create an `UndoStack` with default bounds (`limit = 100`, `coalesce_ms = 750`).
		## Initial state is considered clean (`is_dirty == False`).
		init : s -> UndoStack(s)
		init = |initial| UndoStack.with_config(initial, {})

		## Create an `UndoStack` with explicit `limit` (clamped `>= 1`) and `coalesce_ms` (clamped `>= 0`).
		with_config : s, UndoConfig -> UndoStack(s)
		with_config = |initial, cfg| UndoStack.(
			{
				snapshots: [],
				start: 0,
				past_len: 0,
				present: { state: initial, label: "", revision: 0 },
				future: [],
				limit: cfg.limit.max(1),
				coalesce_ms: cfg.coalesce_ms.max(0),
				last_group: "",
				last_at_ms: 0,
				has_coalesce_window: Bool.False,
				next_revision: 1,
				saved_revision: 0,
			},
		)

		## The active state at the top of the stack.
		current : UndoStack(s) -> s
		current = |stack| stack.present.state

		## Push a discrete state checkpoint with a human-readable `label` (e.g. `"Change address"`).
		## Clears the redo stack and evicts the oldest undo entry in `O(1)` when `limit` is reached.
		push : UndoStack(s), Str, s -> UndoStack(s)
		push = |UndoStack.({ snapshots, start, past_len, present, limit, coalesce_ms, next_revision, saved_revision, .. }), label, next_state| {
			(next_snapshots, next_start, next_past_len) = ring_push(snapshots, start, past_len, limit, present)
			UndoStack.(
				{
					snapshots: next_snapshots,
					start: next_start,
					past_len: next_past_len,
					present: { state: next_state, label, revision: next_revision },
					future: [],
					limit,
					coalesce_ms,
					last_group: "",
					last_at_ms: 0,
					has_coalesce_window: Bool.False,
					next_revision: next_revision + 1,
					saved_revision,
				},
			)
		}

		## Push an edit that coalesces with the active revision when `group` is non-empty,
		## matches the previous coalesced edit's `group`, `future` is empty, and
		## `0 <= at_ms - last_at_ms <= coalesce_ms`.
		push_coalesced : UndoStack(s), { group : Str, label : Str, at_ms : I64 }, s -> UndoStack(s)
		push_coalesced = |UndoStack.({ snapshots, start, past_len, present, future, limit, coalesce_ms, last_group, last_at_ms, has_coalesce_window, next_revision, saved_revision }), meta, next_state| {
			elapsed = meta.at_ms - last_at_ms
			can_merge =
				!meta.group.is_empty()
					and has_coalesce_window
					and last_group == meta.group
					and future.is_empty()
					and elapsed >= 0
					and elapsed <= coalesce_ms
			if can_merge {
				UndoStack.(
					{
						snapshots,
						start,
						past_len,
						present: { state: next_state, label: meta.label, revision: next_revision },
						future,
						limit,
						coalesce_ms,
						last_group,
						last_at_ms: meta.at_ms,
						has_coalesce_window,
						next_revision: next_revision + 1,
						saved_revision,
					},
				)
			} else {
				(next_snapshots, next_start, next_past_len) = ring_push(snapshots, start, past_len, limit, present)
				UndoStack.(
					{
						snapshots: next_snapshots,
						start: next_start,
						past_len: next_past_len,
						present: { state: next_state, label: meta.label, revision: next_revision },
						future: [],
						limit,
						coalesce_ms,
						last_group: meta.group,
						last_at_ms: meta.at_ms,
						has_coalesce_window: !meta.group.is_empty(),
						next_revision: next_revision + 1,
						saved_revision,
					},
				)
			}
		}

		## Step one checkpoint backward. Returns the stack unchanged when `past` is empty.
		undo : UndoStack(s) -> UndoStack(s)
		undo = |UndoStack.({ snapshots, start, past_len, present, future, limit, coalesce_ms, last_group, last_at_ms, has_coalesce_window, next_revision, saved_revision })| {
			match ring_pop(snapshots, start, past_len, limit) {
				Err(Empty) => UndoStack.(
					{
						snapshots,
						start,
						past_len,
						present,
						future,
						limit,
						coalesce_ms,
						last_group,
						last_at_ms,
						has_coalesce_window,
						next_revision,
						saved_revision,
					},
				)
				Ok((prev, next_past_len)) => UndoStack.(
					{
						snapshots,
						start,
						past_len: next_past_len,
						present: prev,
						future: future.append(present),
						limit,
						coalesce_ms,
						last_group: "",
						last_at_ms,
						has_coalesce_window: Bool.False,
						next_revision,
						saved_revision,
					},
				)
			}
		}

		## Step one checkpoint forward. Returns the stack unchanged when `future` is empty.
		redo : UndoStack(s) -> UndoStack(s)
		redo = |UndoStack.({ snapshots, start, past_len, present, future, limit, coalesce_ms, last_group, last_at_ms, has_coalesce_window, next_revision, saved_revision })| {
			match future.last() {
				Err(_) => UndoStack.(
					{
						snapshots,
						start,
						past_len,
						present,
						future,
						limit,
						coalesce_ms,
						last_group,
						last_at_ms,
						has_coalesce_window,
						next_revision,
						saved_revision,
					},
				)
				Ok(next) => {
					(next_snapshots, next_start, next_past_len) = ring_push(snapshots, start, past_len, limit, present)
					UndoStack.(
						{
							snapshots: next_snapshots,
							start: next_start,
							past_len: next_past_len,
							present: next,
							future: future.drop_last(1),
							limit,
							coalesce_ms,
							last_group: "",
							last_at_ms,
							has_coalesce_window: Bool.False,
							next_revision,
							saved_revision,
						},
					)
				}
			}
		}

		## True when at least one undo checkpoint is available.
		can_undo : UndoStack(s) -> Bool
		can_undo = |stack| stack.past_len > 0

		## True when at least one redo checkpoint is available.
		can_redo : UndoStack(s) -> Bool
		can_redo = |stack| !stack.future.is_empty()

		## Label of the action that `undo` will revert (`None` when `can_undo` is false).
		undo_label : UndoStack(s) -> [None, Label(Str)]
		undo_label = |stack|
			if stack.past_len == 0 {
				None
			} else {
				Label(stack.present.label)
			}

		## Label of the action that `redo` will reapply (`None` when `can_redo` is false).
		redo_label : UndoStack(s) -> [None, Label(Str)]
		redo_label = |stack| match stack.future.last() {
			Ok(entry) => Label(entry.label)
			Err(_) => None
		}

		## Mark the current revision as saved (`is_dirty` becomes `False`).
		## Undoing back to this exact revision later also clears `is_dirty`.
		mark_saved : UndoStack(s) -> UndoStack(s)
		mark_saved = |UndoStack.({ snapshots, start, past_len, present, future, limit, coalesce_ms, last_group, last_at_ms, has_coalesce_window, next_revision, .. })| UndoStack.(
			{
				snapshots,
				start,
				past_len,
				present,
				future,
				limit,
				coalesce_ms,
				last_group,
				last_at_ms,
				has_coalesce_window,
				next_revision,
				saved_revision: present.revision,
			},
		)

		## True when the current revision differs from the last saved revision.
		is_dirty : UndoStack(s) -> Bool
		is_dirty = |stack| stack.present.revision != stack.saved_revision

		## Number of available undo steps.
		history_len : UndoStack(s) -> U64
		history_len = |stack| stack.past_len

		## Number of available redo steps.
		future_len : UndoStack(s) -> U64
		future_len = |stack| stack.future.len()

		## Drop past and future checkpoints while keeping the current state and dirty status.
		clear_history : UndoStack(s) -> UndoStack(s)
		clear_history = |UndoStack.({ present, limit, coalesce_ms, last_at_ms, next_revision, saved_revision, .. })| UndoStack.(
			{
				snapshots: [],
				start: 0,
				past_len: 0,
				present,
				future: [],
				limit,
				coalesce_ms,
				last_group: "",
				last_at_ms,
				has_coalesce_window: Bool.False,
				next_revision,
				saved_revision,
			},
		)

		is_eq : UndoStack(s), UndoStack(s) -> Bool
			where [s.is_eq : s, s -> Bool]
		is_eq = |a, b|
			a.present.revision == b.present.revision
				and a.saved_revision == b.saved_revision
				and a.past_len == b.past_len
				and a.future.len() == b.future.len()
				and a.present.state == b.present.state
	}

	## Document shortcut action emitted by `undo_accelerators`.
	UndoAction : [Undo, Redo]

	## Props for `FormsHistory.undo_accelerators`.
	UndoAcceleratorsProps(ctx) := {
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		outside_text : Bool ?? Bool.False,
		on_action : HandlerOf(ctx, UndoAction),
	}

	## Visual and validation state of one wizard / stepper step.
	StepStatus : [Upcoming, Active, Completed, Error, Skipped]

	## Step-jumping policy for `wizard` and `stepper`.
	WizardNavigation : [
		## Steps can only be traversed sequentially via Back / Next.
		Linear,

		## Users may click previously visited/completed steps and the active step.
		FreeJumpVisited,

		## Users may jump directly to any step in the rail.
		FreeJumpAll,
	]

	## One step definition for `FormsHistory.wizard`.
	WizardStep(ctx) := {
		key : Str,
		title : Str,
		subtitle : Str ?? "",
		status : Signal(ctx, StepStatus),
		optional : Bool ?? Bool.False,
		body : () -> Elem(ctx),
	}

	## Lightweight header item for standalone `FormsHistory.stepper`.
	StepperItem := {
		key : Str,
		title : Str,
		subtitle : Str ?? "",
		status : StepStatus,
		optional : Bool ?? Bool.False,
	}

	## Props for `FormsHistory.wizard`.
	WizardProps(ctx) := {
		steps : List(WizardStep(ctx)),
		active_step : Signal(ctx, U64),
		navigation : WizardNavigation ?? FreeJumpVisited,
		can_advance : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		on_step_change : HandlerOf(ctx, U64),
		on_step_blocked : [NoHandler, Handle(HandlerOf(ctx, U64))] ?? NoHandler,
		on_finish : HandlerOf(ctx, {}),
		on_cancel : [NoHandler, Handle(HandlerOf(ctx, {}))] ?? NoHandler,
		finish_label : Str ?? "Finish",
		next_label : Str ?? "Next",
		back_label : Str ?? "Back",
		cancel_label : Str ?? "Cancel",
		width : FluentControls.SizeSpec ?? Fill,
	}

	## Props for standalone `FormsHistory.stepper`.
	StepperProps(ctx) := {
		items : Signal(ctx, List(StepperItem)),
		active_step : Signal(ctx, U64),
		navigation : WizardNavigation ?? FreeJumpVisited,
		on_step_select : [NoHandler, Handle(HandlerOf(ctx, U64))] ?? NoHandler,
		width : FluentControls.SizeSpec ?? Fill,
	}

	# --- Pure Keyboard & Wizard Helpers ---

	## The standard undo/redo chords (`Ctrl+Z`, `Ctrl+Y`, `Ctrl+Shift+Z`).
	undo_chord : Signals.Chord
	undo_chord = Signals.Chord.plain("z").with_ctrl()

	redo_chord_y : Signals.Chord
	redo_chord_y = Signals.Chord.plain("y").with_ctrl()

	redo_chord_shift_z : Signals.Chord
	redo_chord_shift_z = Signals.Chord.plain("z").with_ctrl().with_shift()

	## Classify an `Signals.Key` payload against the standard undo/redo chords.
	classify_undo_key : Signals.Key -> [Ignore, Undo, Redo]
	classify_undo_key = |ev|
		if ev.heard == undo_chord {
			Undo
		} else if ev.heard == redo_chord_y or ev.heard == redo_chord_shift_z {
			Redo
		} else {
			Ignore
		}

	## True when jumping from `active_idx` to `target_idx` is permitted by `navigation` and `target_status`.
	can_jump_to_step : WizardNavigation, U64, U64, StepStatus -> Bool
	can_jump_to_step = |navigation, active_idx, target_idx, target_status|
		if target_idx == active_idx {
			Bool.True
		} else {
			match navigation {
				Linear => Bool.False
				FreeJumpAll => Bool.True
				FreeJumpVisited =>
					target_idx < active_idx
						or target_status == Completed
						or target_status == Active
						or target_status == Error
			}
		}

	## Compute the next step index when advancing from `active_idx` across `step_count` steps.
	wizard_next_step : U64, U64, Bool -> [Advance(U64), Finish, Blocked(U64)]
	wizard_next_step = |active_idx, step_count, can_advance|
		if !can_advance {
			Blocked(active_idx)
		} else if step_count == 0 or active_idx + 1 >= step_count {
			Finish
		} else {
			Advance(active_idx + 1)
		}

	## Compute the previous step index (clamped at `0`).
	wizard_prev_step : U64 -> U64
	wizard_prev_step = |active_idx| if (active_idx == 0) 0 else active_idx - 1

	## Human-readable badge text or Fluent glyph for a step indicator circle.
	step_badge_text : U64, StepStatus -> Str
	step_badge_text = |index, status| match status {
		Completed => "\u(E73E)"
		Error => "\u(E783)"
		Skipped => "–"
		Upcoming | Active => (index + 1).to_str()
	}

	## True when `step_badge_text` is a Segoe Fluent Icons glyph (`Completed` or `Error`).
	step_badge_is_glyph : StepStatus -> Bool
	step_badge_is_glyph = |status| status == Completed or status == Error

	# --- Interactive Controls ---

	## Zero-visual document shortcut listener for `Ctrl+Z` (`Undo`), `Ctrl+Y` (`Redo`),
	## and `Ctrl+Shift+Z` (`Redo`) wired through `Signals.on_document_key`.
	undo_accelerators : UndoAcceleratorsProps(ctx) -> Elem(ctx)
		where [ctx.outside_rows : () -> Signals.OutsideRows(ctx)]
	undo_accelerators = |props| {
		base_map = Signals.Keymap.prevent([undo_chord, redo_chord_y, redo_chord_shift_z])
		active_map = if (props.outside_text) base_map.outside_text() else base_map
		empty_map = Signals.Keymap.prevent([])
		keymap_sig = props.enabled.map(|en| if (en) active_map else empty_map)
		on_key = props.on_action.from_payload_by(
			Signals.const({}),
			|_, ev| match FormsHistory.classify_undo_key(ev) {
				Redo => Redo
				Undo | Ignore => Undo
			},
		)
		Primitive.static_box(
			{
				layout: { w: Px(0.0), h: Px(0.0) },
				a11y: { hidden: Bool.True },
				extra_attrs: [
					Signals.attr("spec-kind", "undo-accelerators"),
					Signals.on_document_key({ keymap: keymap_sig, on: Down }, on_key),
				],
			},
			[],
		)
	}

	## Fluent 2 multi-step `Wizard` with a numbered progress header,
	## `a11y-pos-in-set`/`a11y-set-size`, keyboard step navigation, validation-gated
	## `Next`/`Finish` footer, and `Signals.switch` step body rendering.
	wizard : WizardProps(ctx) -> Elem(ctx)
	wizard = |props| {
		step_count = props.steps.len()
		active = props.active_step
		can_adv = props.can_advance
		reading = { active, can_adv }.Signals.Signal

		on_back = props.on_step_change.from_payload_by(
			active,
			|idx, _| FormsHistory.wizard_prev_step(idx),
		)

		on_next = props.on_step_change.from_payload_by(
			reading,
			|r, _| match FormsHistory.wizard_next_step(r.active, step_count, r.can_adv) {
				Advance(next_idx) => next_idx
				Finish | Blocked(_) => r.active
			},
		)

		is_first = active.map(|idx| idx == 0)
		is_last = active.map(|idx| step_count == 0 or idx + 1 >= step_count)

		header_items = build_wizard_header_items(props.steps, active, props.navigation, props.on_step_change)

		step_indices = {
			var $idxs = List.with_capacity(step_count)
			var $k = 0.U64
			while $k < step_count {
				$idxs = $idxs.append($k)
				$k = $k + 1
			}
			$idxs
		}
		body_elem = if step_count == 0 {
			empty_box({})
		} else {
			Signals.switch(
				active,
				step_indices,
				|idx| match props.steps.get(idx) {
					Ok(step) => (step.body)()
					Err(_) =>
						match props.steps.first() {
							Ok(first_step) => (first_step.body)()
							Err(_) => empty_box({})
						}
				},
			)
		}

		cancel_btn = match props.on_cancel {
			NoHandler => empty_box({})
			Handle(h) => FluentControls.hosted_button(
				Signals.const(props.cancel_label),
				{
					on_press: h.from_payload_by(Signals.const({}), |_, _| {}),
					emphasis: Subtle,
				},
			)
		}

		on_next_guarded = match props.on_step_blocked {
			NoHandler => on_next
			Handle(blocked_h) =>
				on_next.also(blocked_h.from_payload_by(active, |idx, _| idx))
		}

		on_finish_only = props.on_finish.from_payload_by(Signals.const({}), |_, _| {})

		Primitive.static_box(
			{
				layout: FluentControls.control_width_layout(props.width),
				a11y: { role: Role(Group), name: "Wizard" },
				extra_attrs: [Signals.attr("spec-kind", "wizard")],
			},
			[
				# Step progress rail
				Primitive.static_box(
					{
						layout: {
							dir: Row,
							align: Center,
							gap: 8.0,
							w: Pct(100.0),
							pad: Primitive.edges_xy(4.0, 8.0),
							layout_margin: Primitive.Edges.{ bottom: 12.0 },
						},
						a11y: { role: Role(List), name: "Steps" },
					},
					header_items,
				),
				# Active step body
				Primitive.static_box(
					{
						layout: { dir: Column, w: Pct(100.0), grow: 1.0, pad: Primitive.edges_xy(0.0, 4.0) },
						a11y: { role: Role(Region) },
					},
					[body_elem],
				),
				# Footer divider
				Primitive.static_box(
					{
						layout: { h: Px(1.0), w: Pct(100.0), layout_margin: Primitive.Edges.{ top: 16.0 } },
						paint: { fill_token: "@stroke.divider" },
						a11y: { hidden: Bool.True },
					},
					[],
				),
				# Footer navigation bar
				Primitive.static_box(
					{
						layout: {
							dir: Row,
							justify: Between,
							align: Center,
							gap: 8.0,
							w: Pct(100.0),
							pad: Primitive.Edges.{ top: 12.0 },
						},
					},
					[
						cancel_btn,
						Primitive.static_box(
							{ layout: { dir: Row, align: Center, gap: 8.0 } },
							[
								Signals.when(
									is_first,
									|| empty_box({}),
									|| FluentControls.hosted_button(
										Signals.const(props.back_label),
										{ on_press: on_back, emphasis: Standard },
									),
								),
								Signals.when(
									is_last,
									|| FluentControls.hosted_button(
										Signals.const(props.finish_label),
										{
											enabled: can_adv,
											on_press: on_finish_only,
											emphasis: Accent,
										},
									),
									|| Signals.when(
										can_adv,
										|| FluentControls.hosted_button(
											Signals.const(props.next_label),
											{ on_press: on_next, emphasis: Accent },
										),
										|| FluentControls.hosted_button(
											Signals.const(props.next_label),
											{
												enabled: Signals.const(
													match props.on_step_blocked {
														NoHandler => Bool.False
														Handle(_) => Bool.True
													},
												),
												on_press: on_next_guarded,
												emphasis: Accent,
											},
										),
									),
								),
							],
						),
					],
				),
			],
		)
	}

	## Standalone Fluent 2 horizontal `Stepper` progress indicator with
	## `a11y-pos-in-set` / `a11y-set-size` and optional step-jump selection.
	stepper : StepperProps(ctx) -> Elem(ctx)
	stepper = |props| {
		indexed = { items: props.items, active: props.active_step }.Signals.Signal.map(
			|{ items, active }| {
				total = items.len()
				var $out = List.with_capacity(total)
				var $i = 0.U64
				for item in items {
					clickable = FormsHistory.can_jump_to_step(props.navigation, active, $i, item.status)
					$out = $out.append({
						idx: $i,
						total,
						key: item.key,
						title: item.title,
						subtitle: item.subtitle,
						status: item.status,
						optional: item.optional,
						is_active: $i == active,
						clickable,
						has_connector: $i + 1 < total,
					})
					$i = $i + 1
				}
				$out
			},
		)

		Primitive.static_box(
			{
				layout: FluentControls.control_width_layout(props.width),
				a11y: { role: Role(List), name: "Progress steps" },
				extra_attrs: [Signals.attr("spec-kind", "stepper")],
			},
			[
				Primitive.static_box(
					{ layout: { dir: Row, align: Center, gap: 8.0, w: Pct(100.0), pad: Primitive.edges_xy(4.0, 6.0) } },
					[
						Signals.each(
							indexed.map(|items| Signals.Rows.distinct(items, |r| "${r.idx.to_str()}-${r.key}")),
							|row| {
								entry = row.item()
								click_attrs = match props.on_step_select {
									NoHandler => []
									Handle(h) => [
										Signals.on_click(
											h.lift_row().from_payload_by(entry, |e, _| e.idx),
										),
									]
								}
								Primitive.static_box(
									{
										layout: { dir: Row, align: Center, gap: 8.0, grow: 1.0 },
										a11y: { role: Role(ListItem) },
										extra_attrs: [
											Signals.attr_s("a11y-pos-in-set", entry.map(|e| (e.idx + 1).to_str())),
											Signals.attr_s("a11y-set-size", entry.map(|e| e.total.to_str())),
											Signals.attr_s("a11y-name", entry.map(|e| e.title)),
											Signals.attr_s("a11y-selected", entry.map(|e| if (e.is_active) "true" else "false")),
											Signals.attr_presence("cursor", entry.map(|e| if (e.clickable) Present("pointer") else Absent)),
										].concat(click_attrs),
									},
									[
										Primitive.static_box(
											{
												layout: { dir: Stack, align: Center, justify: Center, w: Px(28.0), h: Px(28.0), shrink: 0.0 },
												paint: { radius: 14.0, border_width: Uniform(1.0) },
												extra_attrs: [
													Signals.attr_s("fill", entry.map(|e| step_circle_fill(e.status, e.is_active))),
													Signals.attr_s("border-color", entry.map(|e| step_circle_border(e.status, e.is_active))),
												],
											},
											[
												Primitive.static_text(
													entry.map(|e| FormsHistory.step_badge_text(e.idx, e.status)),
													{
														style: { align: Center, wrap: NoWrap },
														extra_attrs: [
															Signals.attr_s("font-family", entry.map(|e| if (FormsHistory.step_badge_is_glyph(e.status)) "Segoe Fluent Icons" else "Segoe UI Variable")),
															Signals.attr_s("font-size", entry.map(|e| if (FormsHistory.step_badge_is_glyph(e.status)) "12" else "12")),
															Signals.attr_s("color", entry.map(|e| step_circle_text(e.status, e.is_active))),
														],
													},
												),
											],
										),
										Primitive.static_box(
											{ layout: { dir: Column, gap: 1.0, shrink: 0.0 } },
											[
												Primitive.static_text(
													entry.map(|e| e.title),
													{
														style: { text_style: "body-strong", wrap: NoWrap },
														extra_attrs: [
															Signals.attr_s("color", entry.map(|e| if (e.is_active) "@text.primary" else "@text.secondary")),
														],
													},
												),
												Signals.when(
													entry.map(|e| !e.subtitle.is_empty()),
													|| Primitive.static_text(
														entry.map(|e| e.subtitle),
														{ style: { text_style: "caption", text_tone: "secondary", wrap: NoWrap } },
													),
													|| empty_box({}),
												),
											],
										),
										Signals.when(
											entry.map(|e| e.has_connector),
											|| Primitive.static_box(
												{
													layout: { h: Px(1.0), grow: 1.0, min_w: Px(16.0) },
													paint: { fill_token: "@stroke.divider" },
													a11y: { hidden: Bool.True },
												},
												[],
											),
											|| empty_box({}),
										),
									],
								)
							},
						),
					],
				),
			],
		)
	}
}

# --- Private Helpers ---

ring_push : List(FormsHistory.UndoEntry(s)), U64, U64, U64, FormsHistory.UndoEntry(s) -> (List(FormsHistory.UndoEntry(s)), U64, U64)
ring_push = |snapshots, start, past_len, limit, entry| {
	if past_len == limit {
		next_snapshots = snapshots.set(start, entry) ?? crash "FormsHistory.ring_push: eviction index out of bounds"
		(next_snapshots, (start + 1) % limit, past_len)
	} else {
		write_idx = (start + past_len) % limit
		if write_idx < snapshots.len() {
			next_snapshots = snapshots.set(write_idx, entry) ?? crash "FormsHistory.ring_push: overwrite index out of bounds"
			(next_snapshots, start, past_len + 1)
		} else {
			(snapshots.append(entry), start, past_len + 1)
		}
	}
}

ring_pop : List(FormsHistory.UndoEntry(s)), U64, U64, U64 -> Try((FormsHistory.UndoEntry(s), U64), [Empty])
ring_pop = |snapshots, start, past_len, limit| {
	if past_len == 0 {
		return Err(Empty)
	}
	newest_idx = (start + past_len - 1) % limit
	match snapshots.get(newest_idx) {
		Ok(entry) => Ok((entry, past_len - 1))
		Err(_) => crash "FormsHistory.ring_pop: ring index out of bounds"
	}
}

empty_box : {} -> Elem(ctx)
empty_box = |{}| Primitive.static_box({ layout: { w: Px(0.0), h: Px(0.0) } }, [])

step_circle_fill : FormsHistory.StepStatus, Bool -> Str
step_circle_fill = |status, is_active| match status {
	Error => "@badge.critical.fill"
	Completed => "@accent.default"
	Active => "@accent.default"
	Upcoming | Skipped => if (is_active) "@accent.default" else "@control.default"
}

step_circle_border : FormsHistory.StepStatus, Bool -> Str
step_circle_border = |status, is_active| match status {
	Error => "@badge.critical.text"
	Completed | Active => "@accent.default"
	Upcoming | Skipped => if (is_active) "@accent.default" else "@stroke.control.default"
}

step_circle_text : FormsHistory.StepStatus, Bool -> Str
step_circle_text = |status, is_active| match status {
	Error => "@badge.critical.text"
	Completed | Active => "@text.on-accent"
	Upcoming | Skipped => if (is_active) "@text.on-accent" else "@text.secondary"
}

build_wizard_header_items : List(FormsHistory.WizardStep(ctx)), Signal(ctx, U64), FormsHistory.WizardNavigation, HandlerOf(ctx, U64) -> List(Elem(ctx))
build_wizard_header_items = |steps, active_sig, navigation, on_step_change| {
	total = steps.len()
	var $elems = List.with_capacity(total * 2)
	var $i = 0.U64
	for step in steps {
		idx = $i
		info = { active: active_sig, st: step.status }.Signals.Signal.map(
			|{ active, st }| {
				is_active = active == idx
				clickable = FormsHistory.can_jump_to_step(navigation, active, idx, st)
				{ status: st, is_active, clickable }
			},
		)
		on_click = on_step_change.from_payload_by(
			{ active: active_sig, st: step.status }.Signals.Signal,
			|{ active, st }, _|
				if FormsHistory.can_jump_to_step(navigation, active, idx, st) {
					idx
				} else {
					active
				},
		)
		on_key = on_step_change.from_payload_by(
			active_sig,
			|active, ev| match ev {
				Ok(key_ev) =>
					match key_ev.key {
						"ArrowLeft" => if (active > 0) active - 1 else 0
						"ArrowRight" => if (active + 1 < total) active + 1 else active
						"Home" => 0
						"End" => if (total > 0) total - 1 else 0
						_ => active
					}
				Err(_) => active
			},
		)
		title_text = if (step.optional) "${step.title} (Optional)" else step.title
		step_node = Primitive.static_box(
			{
				layout: { dir: Row, align: Center, gap: 8.0, pad: Primitive.edges_xy(6.0, 4.0), shrink: 0.0 },
				paint: { fill_token: "@subtle.transparent", hover_fill: "@subtle.secondary", radius: 4.0 },
				a11y: { role: Role(ListItem), name: title_text },
				input: {
					focusable: Focusable,
					capture_pointer: CaptureOnPress,
					on_click: OnClick(on_click),
					on_key_down: Handle(on_key),
				},
				extra_attrs: [
					Signals.attr("a11y-pos-in-set", (idx + 1).to_str()),
					Signals.attr("a11y-set-size", total.to_str()),
					Signals.attr_s("a11y-selected", info.map(|inf| if (inf.is_active) "true" else "false")),
					Signals.attr_presence("cursor", info.map(|inf| if (inf.clickable) Present("pointer") else Absent)),
				],
			},
			[
				Primitive.static_box(
					{
						layout: { dir: Stack, align: Center, justify: Center, w: Px(28.0), h: Px(28.0), shrink: 0.0 },
						paint: { radius: 14.0, border_width: Uniform(1.0) },
						extra_attrs: [
							Signals.attr_s("fill", info.map(|inf| step_circle_fill(inf.status, inf.is_active))),
							Signals.attr_s("border-color", info.map(|inf| step_circle_border(inf.status, inf.is_active))),
						],
					},
					[
						Primitive.static_text(
							info.map(|inf| FormsHistory.step_badge_text(idx, inf.status)),
							{
								style: { align: Center, wrap: NoWrap },
								extra_attrs: [
									Signals.attr_s("font-family", info.map(|inf| if (FormsHistory.step_badge_is_glyph(inf.status)) "Segoe Fluent Icons" else "Segoe UI Variable")),
									Signals.attr("font-size", "12"),
									Signals.attr_s("color", info.map(|inf| step_circle_text(inf.status, inf.is_active))),
								],
							},
						),
					],
				),
				Primitive.static_box(
					{ layout: { dir: Column, gap: 1.0 } },
					[
						Primitive.static_text_literal(
							title_text,
							{
								style: { text_style: "body-strong", wrap: NoWrap },
								extra_attrs: [Signals.attr_s("color", info.map(|inf| if (inf.is_active) "@text.primary" else "@text.secondary"))],
							},
						),
						if step.subtitle.is_empty() {
							empty_box({})
						} else {
							Primitive.static_text_literal(
								step.subtitle,
								{ style: { text_style: "caption", text_tone: "secondary", wrap: NoWrap } },
							)
						},
					],
				),
			],
		)
		$elems = $elems.append(step_node)
		if idx + 1 < total {
			$elems = $elems.append(
				Primitive.static_box(
					{
						layout: { h: Px(1.0), grow: 1.0, min_w: Px(16.0) },
						paint: { fill_token: "@stroke.divider" },
						a11y: { hidden: Bool.True },
					},
					[],
				),
			)
		}
		$i = $i + 1
	}
	$elems
}

# --- Unit tests ---

## `UndoStack` supports push/undo/redo, clears redo on new push, evicts oldest past `limit`,
## and clears `is_dirty` when undoing back to `saved_revision`.
expect {
	s0 = FormsHistory.UndoStack.with_config("v0", { limit: 3, coalesce_ms: 500 })
	s1 = s0.push("Edit 1", "v1")
	s2 = s1.push("Edit 2", "v2")
	s3 = s2.push("Edit 3", "v3")
	s4 = s3.push("Edit 4", "v4") # evicts v0 because limit == 3

	u1 = s4.undo()
	u2 = u1.undo()
	r1 = u2.redo()
	branched = u2.push("Branch", "v2b")

	saved = s1.mark_saved()
	after_edit = saved.push("Edit 2", "v2")
	back_to_saved = after_edit.undo()

	!s0.is_dirty()
		and !s0.can_undo()
		and s4.history_len() == 3
		and s4.current() == "v4"
		and s4.undo_label() == Label("Edit 4")
		and u1.current() == "v3"
		and u1.redo_label() == Label("Edit 4")
		and u2.current() == "v2"
		and r1.current() == "v3"
		and !branched.can_redo()
		and branched.current() == "v2b"
		and !saved.is_dirty()
		and after_edit.is_dirty()
		and !back_to_saved.is_dirty()
}

## `UndoStack.push_coalesced` collapses rapid keystrokes in the same field within `coalesce_ms`
## and starts a new checkpoint on group change or after the window expires.
expect {
	s0 = FormsHistory.UndoStack.with_config("", { limit: 50, coalesce_ms: 750 })
	s1 = s0.push_coalesced({ group: "name", label: "Edit name", at_ms: 1000 }, "A")
	s2 = s1.push_coalesced({ group: "name", label: "Edit name", at_ms: 1200 }, "Al")
	s3 = s2.push_coalesced({ group: "name", label: "Edit name", at_ms: 1500 }, "Ali")
	# Past coalesce window -> new checkpoint
	s4 = s3.push_coalesced({ group: "name", label: "Edit name", at_ms: 2500 }, "Alice")
	# Group switch -> new checkpoint even within 100ms
	s5 = s4.push_coalesced({ group: "email", label: "Edit email", at_ms: 2600 }, "Alice@co")

	s3.history_len() == 1
		and s3.undo().current() == ""
		and s4.history_len() == 2
		and s4.undo().current() == "Ali"
		and s5.history_len() == 3
		and s5.undo().current() == "Alice"
}

## `UndoStack` with `limit` clamped to `1` evicts in place and supports undo/redo/push cycles.
expect {
	s0 = FormsHistory.UndoStack.with_config("v0", { limit: 0 })
	s1 = s0.push("e1", "v1")
	s2 = s1.push("e2", "v2")
	s3 = s2.push("e3", "v3")
	u1 = s3.undo()
	u2 = u1.undo()
	r1 = u1.redo()
	after_branch = u1.push("e4", "v4")

	s3.history_len() == 1
		and s3.current() == "v3"
		and s3.undo_label() == Label("e3")
		and u1.current() == "v2"
		and !u1.can_undo()
		and u1.undo_label() == None
		and u1.redo_label() == Label("e3")
		and u2.current() == "v2"
		and u2.future_len() == 1
		and r1.current() == "v3"
		and r1.history_len() == 1
		and !r1.can_redo()
		and after_branch.current() == "v4"
		and after_branch.history_len() == 1
		and !after_branch.can_redo()
		and after_branch.undo().current() == "v2"
}

## Ring-buffer wrap-around evicts oldest entries across multiple revolutions and preserves exact undo/redo order.
expect {
	s0 = FormsHistory.UndoStack.with_config("v0", { limit: 3 })
	s8 = s0
		.push("e1", "v1")
		.push("e2", "v2")
		.push("e3", "v3")
		.push("e4", "v4")
		.push("e5", "v5")
		.push("e6", "v6")
		.push("e7", "v7")
		.push("e8", "v8")

	u1 = s8.undo()
	u2 = u1.undo()
	u3 = u2.undo()
	u4 = u3.undo()

	r1 = u3.redo()
	r2 = r1.redo()
	r3 = r2.redo()

	# Undo twice after wrap-around, branch with new pushes, and wrap around again.
	b = u2
		.push("b1", "vb1")
		.push("b2", "vb2")
		.push("b3", "vb3")
		.push("b4", "vb4")
	bu1 = b.undo()
	bu2 = bu1.undo()
	bu3 = bu2.undo()

	s8.history_len() == 3
		and u1.current() == "v7"
		and u1.redo_label() == Label("e8")
		and u1.undo_label() == Label("e7")
		and u2.current() == "v6"
		and u2.redo_label() == Label("e7")
		and u2.undo_label() == Label("e6")
		and u3.current() == "v5"
		and u3.redo_label() == Label("e6")
		and u3.undo_label() == None
		and !u3.can_undo()
		and u4.current() == "v5"
		and u4.future_len() == 3
		and r1.current() == "v6"
		and r2.current() == "v7"
		and r3.current() == "v8"
		and r3.history_len() == 3
		and !r3.can_redo()
		and b.history_len() == 3
		and bu1.current() == "vb3"
		and bu2.current() == "vb2"
		and bu3.current() == "vb1"
		and !bu3.can_undo()
}

## `clear_history` resets ring offsets cleanly after wrap-around and `is_eq` ignores backing ring layout.
expect {
	wrapped = FormsHistory.UndoStack.with_config("v0", { limit: 2 })
		.push("e1", "v1")
		.push("e2", "v2")
		.push("e3", "v3")
		.push("e4", "v4")
	cleared = wrapped.clear_history()
	rebuilt = cleared.push("n1", "nv1").push("n2", "nv2").push("n3", "nv3")

	a = FormsHistory.UndoStack.with_config("a", { limit: 3 })
		.push("e1", "b")
		.push("e2", "c")
		.undo()
		.undo()
		.push("e3", "d")
	b = FormsHistory.UndoStack.with_config("a", { limit: 3 })
		.push_coalesced({ group: "g", label: "e1", at_ms: 100 }, "x")
		.push_coalesced({ group: "g", label: "e2", at_ms: 200 }, "y")
		.push_coalesced({ group: "g", label: "e3", at_ms: 300 }, "d")

	cleared.current() == "v4"
		and cleared.is_dirty()
		and cleared.history_len() == 0
		and cleared.future_len() == 0
		and !cleared.can_undo()
		and !cleared.can_redo()
		and rebuilt.history_len() == 2
		and rebuilt.undo().current() == "nv2"
		and rebuilt.undo().undo().current() == "nv1"
		and !rebuilt.undo().undo().can_undo()
		and a == b
}

## `wizard` navigation helpers enforce `Linear`, `FreeJumpVisited`, `FreeJumpAll`, and validation gating.
expect {
	FormsHistory.can_jump_to_step(Linear, 1, 0, Completed) == Bool.False
		and FormsHistory.can_jump_to_step(FreeJumpVisited, 2, 0, Completed) == Bool.True
		and FormsHistory.can_jump_to_step(FreeJumpVisited, 1, 2, Upcoming) == Bool.False
		and FormsHistory.can_jump_to_step(FreeJumpAll, 0, 3, Upcoming) == Bool.True
		and FormsHistory.wizard_next_step(0, 3, Bool.True) == Advance(1)
		and FormsHistory.wizard_next_step(0, 3, Bool.False) == Blocked(0)
		and FormsHistory.wizard_next_step(2, 3, Bool.True) == Finish
		and FormsHistory.wizard_prev_step(0) == 0
		and FormsHistory.wizard_prev_step(2) == 1
}

## `undo_accelerators`, `wizard`, and `stepper` mount cleanly via `Signals.mounts`.
expect {
	bytes = Program.mounts(
		Signals.program(
			|| Signals.state(
				{ step: 0.U64, stack: FormsHistory.UndoStack.init("start") },
				|local| Primitive.static_box(
					{ layout: { dir: Column, gap: 12.0 } },
					[
						FormsHistory.undo_accelerators({
							on_action: local.set_value(
								|s, act| match act {
									Undo => { ..s, stack: s.stack.undo() }
									Redo => { ..s, stack: s.stack.redo() }
								},
							),
						}),
						FormsHistory.stepper({
							items: Signals.const([
								FormsHistory.StepperItem.{ key: "account", title: "Account", status: Completed },
								FormsHistory.StepperItem.{ key: "billing", title: "Billing", status: Active },
								FormsHistory.StepperItem.{ key: "review", title: "Review", status: Upcoming },
							]),
							active_step: local.signal().map(|s| s.step),
						}),
						FormsHistory.wizard({
							steps: [
								FormsHistory.WizardStep.{
									key: "account",
									title: "Account",
									status: Signals.const(Completed),
									body: || Primitive.static_text_literal("Step 1 body", {}),
								},
								FormsHistory.WizardStep.{
									key: "billing",
									title: "Billing",
									status: Signals.const(Active),
									body: || Primitive.static_text_literal("Step 2 body", {}),
								},
							],
							active_step: local.signal().map(|s| s.step),
							on_step_change: local.set_value(|s, step| { ..s, step }),
							on_finish: local.set_value(|s, _| s),
						}),
					],
				),
			),
		),
	)
	bytes > 0
}
