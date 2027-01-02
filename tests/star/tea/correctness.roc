app [target] {
	pf: "../../../build/star/platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import pf.Look
import pf.Program
import pf.ProgramCore
import pf.ServiceWire
import pf.Signals
import pf.Tea
import pf.TeaRuntime
import pf.TeaUi
import star.Fuzz
import star.Star

target = Star.suite([
	Fuzz.target_with({
		name: "tea-keyed-diff",
		generator: Fuzz.map2(
			keyed_list_gen,
			keyed_list_gen,
			|initial, next| (initial, next),
		),
		test: |pair| if (keyed_diff_ok(pair.0, pair.1)) Fuzz.keep else crash "TEA keyed diff violated minimal-move, remove, elem, settext, or idempotence invariants.",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "empty-to-empty", revision: "1", make: || ([], []) }),
			Fuzz.example({ name: "empty-to-many", revision: "1", make: || ([], [(0, 1), (1, 2), (2, 3)]) }),
			Fuzz.example({ name: "many-to-empty", revision: "1", make: || ([(0, 1), (1, 2), (2, 3)], []) }),
			Fuzz.example({ name: "rotate-1", revision: "1", make: || ([(0, 0), (1, 1), (2, 2), (3, 3)], [(3, 3), (0, 0), (1, 1), (2, 2)]) }),
			Fuzz.example({ name: "middle-reorder", revision: "1", make: || ([(0, 0), (1, 1), (2, 2), (3, 3), (4, 4)], [(0, 0), (3, 9), (1, 1), (2, 8), (4, 4)]) }),
			Fuzz.example({ name: "reverse", revision: "1", make: || ([(0, 0), (1, 1), (2, 2), (3, 3), (4, 4), (5, 5)], [(5, 5), (4, 4), (3, 3), (2, 2), (1, 1), (0, 0)]) }),
			Fuzz.example({ name: "prefix-suffix-insert", revision: "1", make: || ([(0, 0), (1, 1), (2, 2)], [(0, 0), (9, 9), (1, 1), (2, 2)]) }),
			Fuzz.example({ name: "duplicate-keys", revision: "1", make: || ([(1, 0), (1, 1), (2, 0), (1, 2)], [(2, 9), (1, 2), (1, 0), (3, 0)]) }),
		],
	}),
	Fuzz.target_with({
		name: "tea-lazy-memo",
		generator: Fuzz.list(
			Fuzz.map2(Fuzz.u8_in(0, 1), Fuzz.u8_in(0, 5), |kind, key_id| (kind, key_id)),
			24,
		),
		test: |steps| if (lazy_memo_ok(steps)) Fuzz.keep else crash "TEA lazy memoization either ran a thunk on an unchanged key, emitted unexpected commands, or broke event dispatch inside the skipped subtree.",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "empty", revision: "1", make: || [] }),
			Fuzz.example({ name: "bumps-only", revision: "1", make: || [(0, 0), (0, 0), (0, 0)] }),
			Fuzz.example({ name: "same-key-relabel", revision: "1", make: || [(1, 0), (0, 0), (1, 0)] }),
			Fuzz.example({ name: "alternating", revision: "1", make: || [(0, 0), (1, 1), (0, 1), (1, 2), (0, 2), (1, 0)] }),
		],
	}),
	Fuzz.target_with({
		name: "tea-listeners-unlisten",
		generator: Fuzz.list(Fuzz.u8_in(0, 7), 20),
		test: |masks| if (listeners_unlisten_ok(masks)) Fuzz.keep else crash "TEA listener reconciliation failed LISTEN/UNLISTEN, closure-swap, or stale-dispatch invariants.",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "empty", revision: "1", make: || [] }),
			Fuzz.example({ name: "same-shape-swap", revision: "1", make: || [7, 7, 7] }),
			Fuzz.example({ name: "remove-and-readd", revision: "1", make: || [7, 0, 7, 5, 2, 0] }),
			Fuzz.example({ name: "single-toggles", revision: "1", make: || [1, 0, 2, 0, 4, 0, 1, 3, 7, 6, 4, 0] }),
		],
	}),
	Fuzz.target_with({
		name: "tea-fragment-splice",
		generator: Fuzz.map2(
			frag_ops_gen,
			frag_ops_gen,
			|initial_ops, next_ops| (initial_ops, next_ops),
		),
		test: |pair| if (fragment_splice_ok(pair.0, pair.1)) Fuzz.keep else crash "TEA fragment splicing added wrapper nodes or diverged from the flattened sibling wire stream.",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "empty-fragments", revision: "1", make: || ([(0, 0), (0, 0), (1, 0), (1, 0)], [(0, 0), (1, 0)]) }),
			Fuzz.example({ name: "single-nested", revision: "1", make: || ([(0, 0), (0, 0), (2, 1), (1, 0), (1, 0)], [(0, 0), (2, 1), (1, 0)]) }),
			Fuzz.example({ name: "reorder-across-frags", revision: "1", make: || ([(0, 0), (2, 1), (2, 2), (1, 0), (2, 3), (0, 0), (2, 4), (1, 0)], [(2, 4), (0, 0), (2, 2), (1, 0), (2, 1)]) }),
		],
	}),
	Fuzz.target_with({
		name: "tea-shortcut-wire-parity",
		generator: Fuzz.list(Fuzz.u8, 24),
		test: |sample| if (shortcut_parity_ok(sample)) Fuzz.keep else crash "Look.Chord diverged from Signals.Chord or canonical Protocol 28 wire bytes.",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "empty", revision: "1", make: || [] }),
			Fuzz.example({ name: "plain", revision: "1", make: || [0] }),
			Fuzz.example({ name: "all-modifiers", revision: "1", make: || [15, 16, 9, 3, 4, 8, 1, 2, 4] }),
			Fuzz.example({ name: "multibyte", revision: "1", make: || [63, 32, 47, 32] }),
		],
	}),
])

# --- Work-record & Protocol 28 command-batch inspection ---

# Offsets from platform/TeaRuntime.roc `write_work_record` (4-byte header + 8 * index).
ctr_moves : U64
ctr_moves = 4

ctr_removes : U64
ctr_removes = 5

ctr_elems : U64
ctr_elems = 8

ctr_attrs : U64
ctr_attrs = 9

ctr_textnodes : U64
ctr_textnodes = 10

ctr_listens : U64
ctr_listens = 11

ctr_settexts : U64
ctr_settexts = 12

read_counter : List(U8), U64 -> U64
read_counter = |work, idx| ServiceWire.get_u64(work, 4 + 8 * idx) ?? 0

delta_counter : List(U8), List(U8), U64 -> U64
delta_counter = |before, after, idx| read_counter(after, idx) - read_counter(before, idx)

ListenOp : { node_id : U32, handler_id : U32, event : Str, kind : U8, policies : U32 }

UnlistenOp : { node_id : U32, event : Str }

SetTextOp : { node_id : U32, text : Str }

BatchOps : {
	listens : List(ListenOp),
	unlistens : List(UnlistenOp),
	settexts : List(SetTextOp),
}

parse_batch_ops : List(U8) -> Try(BatchOps, [MalformedBatch])
parse_batch_ops = |bytes| {
	if bytes.is_empty() {
		return Ok({ listens: [], unlistens: [], settexts: [] })
	}
	var $at = 1.U64
	var $listens = []
	var $unlistens = []
	var $settexts = []
	while $at < bytes.len() {
		op = bytes.get($at) ? |_| MalformedBatch
		$at = $at + 1
		match op {
			4 => {
				# MOVE: u32 id, u32 before
				$at = $at + 8
			}
			5 => {
				# REMOVE: u32 id
				$at = $at + 4
			}
			8 => {
				# ELEM: u32 id, u32 parent, u32 before, expanded_name (5 + str), u8 0
				(_, next) = ServiceWire.get_str(bytes, $at + 12 + 5) ? |_| MalformedBatch
				$at = next + 1
			}
			9 => {
				# ATTR: u32 id, expanded_name (5 + str), u8 present, [str value]
				(_, next) = ServiceWire.get_str(bytes, $at + 4 + 5) ? |_| MalformedBatch
				present = bytes.get(next) ? |_| MalformedBatch
				if present == 1 {
					(_, after_val) = ServiceWire.get_str(bytes, next + 1) ? |_| MalformedBatch
					$at = after_val
				} else if present == 0 {
					$at = next + 1
				} else {
					return Err(MalformedBatch)
				}
			}
			10 => {
				# TEXTNODE: u32 id, u32 parent, u32 before, str text
				(_, next) = ServiceWire.get_str(bytes, $at + 12) ? |_| MalformedBatch
				$at = next
			}
			11 => {
				# LISTEN: u32 id, u32 handler_id, str event, u8 kind, u32 policies
				node_id = ServiceWire.get_u32(bytes, $at) ? |_| MalformedBatch
				handler_id = ServiceWire.get_u32(bytes, $at + 4) ? |_| MalformedBatch
				(event, next) = ServiceWire.get_str(bytes, $at + 8) ? |_| MalformedBatch
				kind = bytes.get(next) ? |_| MalformedBatch
				policies = ServiceWire.get_u32(bytes, next + 1) ? |_| MalformedBatch
				$listens = $listens.append({ node_id, handler_id, event, kind, policies })
				$at = next + 5
			}
			12 => {
				# SETTEXT: u32 id, str text
				node_id = ServiceWire.get_u32(bytes, $at) ? |_| MalformedBatch
				(text, next) = ServiceWire.get_str(bytes, $at + 4) ? |_| MalformedBatch
				$settexts = $settexts.append({ node_id, text })
				$at = next
			}
			21 => {
				# PROP: u32 id, u8 prop_id, str value
				(_, next) = ServiceWire.get_str(bytes, $at + 5) ? |_| MalformedBatch
				$at = next
			}
			26 => {
				# COMMENT: u32 id, u32 parent, u32 before, str ""
				(_, next) = ServiceWire.get_str(bytes, $at + 12) ? |_| MalformedBatch
				$at = next
			}
			38 => {
				# UNLISTEN: u32 id, str event
				node_id = ServiceWire.get_u32(bytes, $at) ? |_| MalformedBatch
				(event, next) = ServiceWire.get_str(bytes, $at + 4) ? |_| MalformedBatch
				$unlistens = $unlistens.append({ node_id, event })
				$at = next
			}
			_ => return Err(MalformedBatch)
		}
	}
	if $at != bytes.len() {
		return Err(MalformedBatch)
	}
	Ok({ listens: $listens, unlistens: $unlistens, settexts: $settexts })
}

find_listen : BatchOps, Str -> Try(ListenOp, [NotFound])
find_listen = |ops, event| {
	var $i = 0.U64
	while $i < ops.listens.len() {
		match ops.listens.get($i) {
			Ok(l) if l.event == event => return Ok(l)
			_ => {}
		}
		$i = $i + 1
	}
	Err(NotFound)
}

has_unlisten : BatchOps, U32, Str -> Bool
has_unlisten = |ops, node_id, event|
	ops.unlistens.any(|u| u.node_id == node_id and u.event == event)

# --- 1. tea-keyed-diff ---

KeyedRow : (U8, U8)

keyed_list_gen : Fuzz.Generator(List(KeyedRow))
keyed_list_gen = Fuzz.list(
	Fuzz.map2(Fuzz.u8_in(0, 15), Fuzz.u8_in(0, 15), |k, v| (k, v)),
	24,
)

encode_rows : List(KeyedRow) -> Str
encode_rows = |rows|
	Str.join_with(rows.map(|(k, v)| "${k.to_str()}=${v.to_str()}"), "\n")

decode_rows : Str -> List(KeyedRow)
decode_rows = |raw|
	if raw.is_empty() {
		[]
	} else {
		raw.split_on("\n").map(
			|line| match line.split_on("=") {
				[ks, vs] => (U8.from_str(ks) ?? 0, U8.from_str(vs) ?? 0)
				_ => crash "tea-keyed-diff: malformed row encoding: ${line}"
			},
		)
	}

all_keys_distinct : List(KeyedRow) -> Bool
all_keys_distinct = |rows| {
	var $seen = Set.empty()
	for (k, _) in rows {
		if $seen.contains(k) {
			return Bool.False
		}
		$seen = $seen.insert(k)
	}
	Bool.True
}

lis_len : List(U64) -> U64
lis_len = |seq| {
	var $tails = []
	for val in seq {
		var $lo = 0.U64
		var $hi = $tails.len()
		while $lo < $hi {
			mid = $lo + ($hi - $lo) // 2
			if ($tails.get(mid) ?? 0) < val {
				$lo = mid + 1
			} else {
				$hi = mid
			}
		}
		if $lo == $tails.len() {
			$tails = $tails.append(val)
		} else {
			$tails = $tails.set($lo, val) ?? $tails
		}
	}
	$tails.len()
}

keyed_diff_expect : List(KeyedRow), List(KeyedRow) -> { dropped : U64, inserted : U64, matched : U64, min_moves : U64, changed_vals : U64, distinct : Bool }
keyed_diff_expect = |old_rows, new_rows| {
	var $claimed = List.repeat(Bool.False, new_rows.len())
	var $dropped = 0.U64
	var $matched = 0.U64
	var $changed_vals = 0.U64
	var $new_to_old = List.repeat(old_rows.len(), new_rows.len())
	for (oi, (ok, ov)) in old_rows.map_with_index(|r, i| (i, r)) {
		var $found = Bool.False
		var $nj = 0.U64
		while $nj < new_rows.len() and !$found {
			if !($claimed.get($nj) ?? Bool.True) {
				match new_rows.get($nj) {
					Ok((nk, nv)) if nk == ok => {
						$claimed = $claimed.set($nj, Bool.True) ?? $claimed
						$new_to_old = $new_to_old.set($nj, oi) ?? $new_to_old
						$matched = $matched + 1
						if nv != ov {
							$changed_vals = $changed_vals + 1
						}
						$found = Bool.True
					}
					_ => {}
				}
			}
			$nj = $nj + 1
		}
		if !$found {
			$dropped = $dropped + 1
		}
	}
	var $matched_old_indices = []
	for old_pos in $new_to_old {
		if old_pos < old_rows.len() {
			$matched_old_indices = $matched_old_indices.append(old_pos)
		}
	}
	distinct = all_keys_distinct(old_rows) and all_keys_distinct(new_rows)
	inserted = new_rows.len() - $matched
	min_moves = $matched - lis_len($matched_old_indices)
	{ dropped: $dropped, inserted, matched: $matched, min_moves, changed_vals: $changed_vals, distinct }
}

keyed_diff_ok : List(KeyedRow), List(KeyedRow) -> Bool
keyed_diff_ok = |initial, next| {
	prog = Tea.program({
		init: || (initial, Tea.none()),
		update: |_, Set(rows)| (rows, Tea.none()),
		view: |rows|
			TeaUi.vstack(
				{},
				[
					TeaUi.text_field("", { label: "rows", on_input: Handled(|raw| Set(decode_rows(raw))) }),
					TeaUi.vstack(
						{},
						rows.map(|(k, v)| Tea.keyed(k.to_str(), TeaUi.text(v.to_str()))),
					),
				],
			),
	})
	d = Program.driver(prog)
	(s0, b0, w0) = (d.init)([], [])
	ops0 = match parse_batch_ops(b0) {
		Ok(o) => o
		Err(_) => return Bool.False
	}
	input_l = match find_listen(ops0, "input") {
		Ok(l) => l
		Err(_) => return Bool.False
	}
	# Repeating the identical render must emit 0 command bytes.
	(s_same, b_same, w_same) = (d.event)(s0, [], w0, input_l.node_id, input_l.handler_id, encode_rows(initial).to_utf8())
	if !b_same.is_empty()
		or delta_counter(w0, w_same, ctr_moves) != 0
		or delta_counter(w0, w_same, ctr_removes) != 0
		or delta_counter(w0, w_same, ctr_elems) != 0
		or delta_counter(w0, w_same, ctr_settexts) != 0
		or delta_counter(w0, w_same, ctr_attrs) != 0 {
		return Bool.False
	}
	# Apply transition initial -> next.
	(s1, b1, w1) = (d.event)(s_same, [], w_same, input_l.node_id, input_l.handler_id, encode_rows(next).to_utf8())
	if parse_batch_ops(b1).is_err() {
		return Bool.False
	}
	exp = keyed_diff_expect(initial, next)
	moves = delta_counter(w_same, w1, ctr_moves)
	removes = delta_counter(w_same, w1, ctr_removes)
	elems = delta_counter(w_same, w1, ctr_elems)
	settexts = delta_counter(w_same, w1, ctr_settexts)
	attrs = delta_counter(w_same, w1, ctr_attrs)
	if removes != exp.dropped or elems != exp.inserted or attrs != exp.inserted * text_mount_attrs or moves > exp.matched {
		return Bool.False
	}
	if exp.distinct and (moves != exp.min_moves or settexts != exp.changed_vals) {
		return Bool.False
	}
	# Repeating `next` after the diff must also emit 0 command bytes.
	(_, b_repeat, _) = (d.event)(s1, [], w1, input_l.node_id, input_l.handler_id, encode_rows(next).to_utf8())
	b_repeat.is_empty()
}

text_mount_attrs : U64
text_mount_attrs = {
	d = Program.driver(Tea.program({ init: || ({}, Tea.none()), update: |m, _| (m, Tea.none()), view: |_| TeaUi.text("0") }))
	(_, _, wt) = (d.init)([], [])
	read_counter(wt, ctr_attrs)
}

# --- 2. tea-lazy-memo ---

lazy_memo_ok : List((U8, U8)) -> Bool
lazy_memo_ok = |steps| {
	prog = Tea.program({
		init: || ({ count: 0.U64, heavy_key: "k0" }, Tea.none()),
		update: |m, msg| match msg {
			Bump => ({ ..m, count: m.count + 1 }, Tea.none())
			SetKey(k) => ({ ..m, heavy_key: k }, Tea.none())
		},
		view: |m|
			TeaUi.vstack(
				{},
				[
					TeaUi.text_field("", { label: "key", on_input: Handled(|k| SetKey(k)) }),
					TeaUi.text(m.count.to_str()),
					Tea.lazy(
						m.heavy_key,
						|| TeaUi.vstack(
							{},
							[
								TeaUi.text("h:${m.heavy_key}"),
								TeaUi.button("inc", { on_press: Handled(|_| Bump) }),
							],
						),
					),
				],
			),
	})
	d = Program.driver(prog)
	(s0, b0, w0) = (d.init)([], [])
	ops0 = match parse_batch_ops(b0) {
		Ok(o) => o
		Err(_) => return Bool.False
	}
	input_l = match find_listen(ops0, "input") {
		Ok(l) => l
		Err(_) => return Bool.False
	}
	click_l = match find_listen(ops0, "click") {
		Ok(l) => l
		Err(_) => return Bool.False
	}
	var $state = s0
	var $work = w0
	var $count = 0.U64
	var $key = "k0"
	for (kind, key_id) in steps {
		if kind == 0 {
			# Dispatch the button inside the skipped lazy subtree!
			(ns, nb, nw) = (d.event)($state, [], $work, click_l.node_id, click_l.handler_id, [0, 0])
			$count = $count + 1
			ops = match parse_batch_ops(nb) {
				Ok(o) => o
				Err(_) => return Bool.False
			}
			if delta_counter($work, nw, ctr_settexts) != 1
				or delta_counter($work, nw, ctr_elems) != 0
				or delta_counter($work, nw, ctr_attrs) != 0
				or delta_counter($work, nw, ctr_removes) != 0
				or delta_counter($work, nw, ctr_listens) != 0
				or delta_counter($work, nw, ctr_moves) != 0
				or !ops.unlistens.is_empty()
				or ops.settexts.map(|s| s.text) != [$count.to_str()] {
				return Bool.False
			}
			$state = ns
			$work = nw
		} else {
			next_key = "k${key_id.to_str()}"
			(ns, nb, nw) = (d.event)($state, [], $work, input_l.node_id, input_l.handler_id, next_key.to_utf8())
			if next_key == $key {
				if !nb.is_empty() {
					return Bool.False
				}
			} else {
				ops = match parse_batch_ops(nb) {
					Ok(o) => o
					Err(_) => return Bool.False
				}
				if delta_counter($work, nw, ctr_elems) != 0
					or delta_counter($work, nw, ctr_removes) != 0
					or delta_counter($work, nw, ctr_listens) != 0
					or delta_counter($work, nw, ctr_moves) != 0
					or !ops.unlistens.is_empty()
					or ops.settexts.map(|s| s.text) != ["h:${next_key}"] {
					return Bool.False
				}
				$key = next_key
			}
			$state = ns
			$work = nw
		}
	}
	Bool.True
}

# --- 3. tea-listeners-unlisten ---

bit_on : U8, U8 -> Bool
bit_on = |mask, bit| mask.bitwise_and(bit) != 0

listeners_unlisten_ok : List(U8) -> Bool
listeners_unlisten_ok = |masks| {
	prog = Tea.program({
		init: || ({ mask: 0.U8, epoch: 0.U64, heard: "" }, Tea.none()),
		update: |m, msg| match msg {
			Configure(raw) => match raw.split_on(":") {
				[ms, es] => ({ ..m, mask: U8.from_str(ms) ?? 0, epoch: U64.from_str(es) ?? 0 }, Tea.none())
				_ => crash "tea-listeners-unlisten: malformed configure payload: ${raw}"
			}
			CloseEvt(ep) => ({ ..m, heard: "close:${ep.to_str()}" }, Tea.none())
			MinEvt(ep) => ({ ..m, heard: "min:${ep.to_str()}" }, Tea.none())
			PlaceEvt(ep) => ({ ..m, heard: "place:${ep.to_str()}" }, Tea.none())
		},
		view: |m|
			TeaUi.window(
				{
					title: Title(m.heard),
					close: if (bit_on(m.mask, 1)) Handle(CloseEvt(m.epoch)) else UseDefaultClose,
					on_minimize: if (bit_on(m.mask, 2)) Handle(MinEvt(m.epoch)) else UseDefaultMinimize,
					on_placement_change: if (bit_on(m.mask, 4)) Handle(|_| PlaceEvt(m.epoch)) else IgnorePlacement,
				},
				TeaUi.text_field("", { label: "cfg", on_input: Handled(|s| Configure(s)) }),
			),
	})
	d = Program.driver(prog)
	(s0, b0, w0) = (d.init)([], [])
	ops0 = match parse_batch_ops(b0) {
		Ok(o) => o
		Err(_) => return Bool.False
	}
	input_l = match find_listen(ops0, "input") {
		Ok(l) => l
		Err(_) => return Bool.False
	}
	var $state = s0
	var $work = w0
	var $mask = 0.U8
	var $epoch = 0.U64
	var $close_hid = 0.U32
	var $min_hid = 0.U32
	var $place_hid = 0.U32
	var $stale_close_hid = 0.U32
	var $stale_min_hid = 0.U32
	var $stale_place_hid = 0.U32
	var $last_heard = ""
	for next_mask in masks {
		$epoch = $epoch + 1
		payload = "${next_mask.to_str()}:${$epoch.to_str()}".to_utf8()
		(ns, nb, nw) = (d.event)($state, [], $work, input_l.node_id, input_l.handler_id, payload)
		ops = match parse_batch_ops(nb) {
			Ok(o) => o
			Err(_) => return Bool.False
		}
		if next_mask == $mask {
			# Same listener shape emits 0 bytes and 0 LISTEN/UNLISTEN commands.
			if !nb.is_empty() or !ops.listens.is_empty() or !ops.unlistens.is_empty() {
				return Bool.False
			}
		} else {
			# Check each optional listener event (ui-window is always node 1).
			events = [
				(1.U8, "close-request"),
				(2.U8, "minimize-request"),
				(4.U8, "window-placement"),
			]
			for (bit, ev_name) in events {
				was_on = bit_on($mask, bit)
				now_on = bit_on(next_mask, bit)
				if was_on and !now_on {
					if !has_unlisten(ops, 1, ev_name) or find_listen(ops, ev_name).is_ok() {
						return Bool.False
					}
				} else if !was_on and now_on {
					if find_listen(ops, ev_name).is_err() or has_unlisten(ops, 1, ev_name) {
						return Bool.False
					}
				} else {
					if find_listen(ops, ev_name).is_ok() or has_unlisten(ops, 1, ev_name) {
						return Bool.False
					}
				}
			}
		}
		# Track live & stale handler IDs.
		if bit_on($mask, 1) and !bit_on(next_mask, 1) {
			$stale_close_hid = $close_hid
			$close_hid = 0
		} else if !bit_on($mask, 1) and bit_on(next_mask, 1) {
			$close_hid = match find_listen(ops, "close-request") {
				Ok(l) => l.handler_id
				Err(_) => return Bool.False
			}
		}
		if bit_on($mask, 2) and !bit_on(next_mask, 2) {
			$stale_min_hid = $min_hid
			$min_hid = 0
		} else if !bit_on($mask, 2) and bit_on(next_mask, 2) {
			$min_hid = match find_listen(ops, "minimize-request") {
				Ok(l) => l.handler_id
				Err(_) => return Bool.False
			}
		}
		if bit_on($mask, 4) and !bit_on(next_mask, 4) {
			$stale_place_hid = $place_hid
			$place_hid = 0
		} else if !bit_on($mask, 4) and bit_on(next_mask, 4) {
			$place_hid = match find_listen(ops, "window-placement") {
				Ok(l) => l.handler_id
				Err(_) => return Bool.False
			}
		}
		$state = ns
		$work = nw
		$mask = next_mask
		# Verify stale handlers never dispatch.
		if $stale_close_hid != 0 and !bit_on($mask, 1) {
			(ss, sb, sw) = (d.event)($state, [], $work, 1, $stale_close_hid, [0, 0])
			if !sb.is_empty() {
				return Bool.False
			}
			$state = ss
			$work = sw
		}
		if $stale_min_hid != 0 and !bit_on($mask, 2) {
			(ss, sb, sw) = (d.event)($state, [], $work, 1, $stale_min_hid, [0, 0])
			if !sb.is_empty() {
				return Bool.False
			}
			$state = ss
			$work = sw
		}
		if $stale_place_hid != 0 and !bit_on($mask, 4) {
			(ss, sb, sw) = (d.event)($state, [], $work, 1, $stale_place_hid, "0,0,800,600,normal,96".to_utf8())
			if !sb.is_empty() {
				return Bool.False
			}
			$state = ss
			$work = sw
		}
		# Verify active handlers dispatch with the CURRENT epoch!
		if $close_hid != 0 {
			expected = "close:${$epoch.to_str()}"
			(ss, sb, sw) = (d.event)($state, [], $work, 1, $close_hid, [0, 0])
			if expected != $last_heard and !Str.from_utf8_lossy(sb).contains(expected) {
				return Bool.False
			}
			$last_heard = expected
			$state = ss
			$work = sw
		}
		if $min_hid != 0 {
			expected = "min:${$epoch.to_str()}"
			(ss, sb, sw) = (d.event)($state, [], $work, 1, $min_hid, [0, 0])
			if expected != $last_heard and !Str.from_utf8_lossy(sb).contains(expected) {
				return Bool.False
			}
			$last_heard = expected
			$state = ss
			$work = sw
		}
		if $place_hid != 0 {
			expected = "place:${$epoch.to_str()}"
			(ss, sb, sw) = (d.event)($state, [], $work, 1, $place_hid, "0,0,800,600,normal,96".to_utf8())
			if expected != $last_heard and !Str.from_utf8_lossy(sb).contains(expected) {
				return Bool.False
			}
			$last_heard = expected
			$state = ss
			$work = sw
		}
	}
	Bool.True
}

# --- 4. tea-fragment-splice ---

FragOp : (U8, U8)

frag_ops_gen : Fuzz.Generator(List(FragOp))
frag_ops_gen = Fuzz.list(
	Fuzz.map2(Fuzz.u8_in(0, 3), Fuzz.u8_in(0, 15), |kind, val| (kind, val)),
	24,
)

FragTree :: [FLeaf(Bool, U8), FFrag(List(FragTree))]

build_frag_tree : List(FragOp) -> List(FragTree)
build_frag_tree = |ops| {
	init_stack : List(List(FragTree))
	init_stack = [[]]
	var $stack = init_stack
	for (kind, val) in ops {
		match kind {
			0 => {
				if $stack.len() < 6 {
					$stack = $stack.append([])
				}
			}
			1 => {
				if $stack.len() > 1 {
					top_idx = $stack.len() - 1
					top = $stack.get(top_idx) ?? []
					$stack = $stack.take_first(top_idx)
					parent_idx = $stack.len() - 1
					parent = $stack.get(parent_idx) ?? []
					$stack = $stack.set(parent_idx, parent.append(FFrag(top))) ?? $stack
				}
			}
			2 => {
				top_idx = $stack.len() - 1
				top = $stack.get(top_idx) ?? []
				$stack = $stack.set(top_idx, top.append(FLeaf(Bool.True, val))) ?? $stack
			}
			_ => {
				top_idx = $stack.len() - 1
				top = $stack.get(top_idx) ?? []
				$stack = $stack.set(top_idx, top.append(FLeaf(Bool.False, val))) ?? $stack
			}
		}
	}
	while $stack.len() > 1 {
		top_idx = $stack.len() - 1
		top = $stack.get(top_idx) ?? []
		$stack = $stack.take_first(top_idx)
		parent_idx = $stack.len() - 1
		parent = $stack.get(parent_idx) ?? []
		$stack = $stack.set(parent_idx, parent.append(FFrag(top))) ?? $stack
	}
	$stack.get(0) ?? []
}

render_frag_tree : List(FragTree) -> List(Tea.View(msg))
render_frag_tree = |nodes|
	nodes.map(
		|node| match node {
			FLeaf(Bool.True, k) => Tea.keyed("k${k.to_str()}", TeaUi.text("v${k.to_str()}"))
			FLeaf(Bool.False, k) => TeaUi.text("u${k.to_str()}")
			FFrag(kids) => Tea.fragment(render_frag_tree(kids))
		},
	)

flatten_frag_tree : List(FragTree) -> List(FragTree)
flatten_frag_tree = |nodes| {
	var $out = []
	for node in nodes {
		match node {
			FLeaf(keyed, val) => {
				$out = $out.append(FLeaf(keyed, val))
			}
			FFrag(kids) => {
				$out = $out.concat(flatten_frag_tree(kids))
			}
		}
	}
	$out
}

fragment_splice_ok : List(FragOp), List(FragOp) -> Bool
fragment_splice_ok = |initial_ops, next_ops| {
	t0 = build_frag_tree(initial_ops)
	t1 = build_frag_tree(next_ops)
	flat0 = flatten_frag_tree(t0)
	flat1 = flatten_frag_tree(t1)
	nested_prog = Tea.program({
		init: || (Bool.False, Tea.none()),
		update: |_, _| (Bool.True, Tea.none()),
		view: |flipped|
			TeaUi.vstack(
				{},
				[
					TeaUi.button("flip", { on_press: Handled(|_| Flip) }),
					TeaUi.vstack({}, render_frag_tree(if (flipped) t1 else t0)),
				],
			),
	})
	flat_prog = Tea.program({
		init: || (Bool.False, Tea.none()),
		update: |_, _| (Bool.True, Tea.none()),
		view: |flipped|
			TeaUi.vstack(
				{},
				[
					TeaUi.button("flip", { on_press: Handled(|_| Flip) }),
					TeaUi.vstack({}, render_frag_tree(if (flipped) flat1 else flat0)),
				],
			),
	})
	dn = Program.driver(nested_prog)
	df = Program.driver(flat_prog)
	(sn0, bn0, wn0) = (dn.init)([], [])
	(sf0, bf0, wf0) = (df.init)([], [])
	# Root vstack + button + button prim-text + inner vstack = 4 fixed elems; zero wrapper elems for fragments.
	if bn0 != bf0 or read_counter(wn0, ctr_elems) != 4 + flat0.len() {
		return Bool.False
	}
	ops0 = match parse_batch_ops(bn0) {
		Ok(o) => o
		Err(_) => return Bool.False
	}
	btn = match find_listen(ops0, "click") {
		Ok(l) => l
		Err(_) => return Bool.False
	}
	(_sn1, bn1, wn1) = (dn.event)(sn0, [], wn0, btn.node_id, btn.handler_id, [0, 0])
	(_sf1, bf1, wf1) = (df.event)(sf0, [], wf0, btn.node_id, btn.handler_id, [0, 0])
	bn1 == bf1
		and delta_counter(wn0, wn1, ctr_elems) == delta_counter(wf0, wf1, ctr_elems)
		and delta_counter(wn0, wn1, ctr_removes) == delta_counter(wf0, wf1, ctr_removes)
		and delta_counter(wn0, wn1, ctr_moves) == delta_counter(wf0, wf1, ctr_moves)
}

# --- 5. tea-shortcut-wire-parity ---

shortcut_parity_ok : List(U8) -> Bool
shortcut_parity_ok = |sample| {
	signals_chords = sample.map(signals_chord)
	tea_chords = sample.map(tea_chord)
	signals_prog = ProgramCore.program(
		|| Signals.element(
			"ui-shortcut",
			[Signals.on_document_key({ keymap: Signals.const(Signals.Keymap.prevent(signals_chords)), on: Down }, Signals.handle(|_| []))],
			[],
		),
	)
	tea_prog = Tea.program({
		init: || ({}, Tea.none()),
		update: |m, _| (m, Tea.none()),
		view: |_|
			TeaRuntime.elem({
				tag: "ui-shortcut",
				key: NoKey,
				attrs: [],
				props: [{ id: 4, value: Look.Chord.keymap_word(tea_chords) }],
				listeners: [{ event: "keydown", kind: 4, policies: 16, handler: Key(|_| {}) }],
				focus_name: Unnamed,
				children: [],
			}),
	})
	(_, signals_cmds, _) = (Program.driver(signals_prog).init)([], [])
	(_, tea_cmds, _) = (Program.driver(tea_prog).init)([], [])
	word = Str.join_with(sample.map(chord_word), "")
	name = ServiceWire.put_str([0, 8, 1, 0, 0, 0].concat(List.repeat(0, 13)), "ui-shortcut").append(0)
	keymap = ServiceWire.put_str([21, 1, 0, 0, 0, 4], word)
	signals_listener = ServiceWire.put_str([11, 1, 0, 0, 0, 0, 0, 0, 0], "keydown").concat([4, 16, 0, 0, 0])
	# TeaRuntime allocates handler IDs starting at 1 rather than 0.
	tea_listener = ServiceWire.put_str([11, 1, 0, 0, 0, 1, 0, 0, 0], "keydown").concat([4, 16, 0, 0, 0])
	signals_expected = name.concat(keymap).concat(signals_listener)
	tea_expected = name.concat(keymap).concat(tea_listener)
	signals_cmds == signals_expected and tea_cmds == tea_expected
}

signals_chord : U8 -> Signals.Chord
signals_chord = |bits| tea_chord(bits).to_signals()

tea_chord : U8 -> Look.Chord
tea_chord = |bits| {
	key = chord_key(bits)
	base = if (bits % 2 == 1) Look.control(key) else Look.plain_key(key)
	alt = if (bits // 2 % 2 == 1) Look.with_alt(base) else base
	shift = if (bits // 4 % 2 == 1) Look.with_shift(alt) else alt
	if (bits // 8 % 2 == 1) shift.primary() else shift
}

chord_word : U8 -> Str
chord_word = |bits| {
	key = chord_key(bits)
	ctrl = if (bits % 2 == 1) "C" else "-"
	alt = if (bits // 2 % 2 == 1) "A" else "-"
	shift = if (bits // 4 % 2 == 1) "S" else "-"
	primary = if (bits // 8 % 2 == 1) "P" else "-"
	"pa${ctrl}${alt}${shift}-${primary}${key.count_utf8_bytes().to_str()}:${key}"
}

chord_key : U8 -> Str
chord_key = |bits| match bits // 16 % 5 {
	0 => "a"
	1 => "ArrowRight"
	2 => " "
	3 => "é"
	_ => "⇥"
}
