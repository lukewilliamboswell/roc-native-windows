## Pure clipboard history state: bounded retention, deduplication by content
## and sequence number, pinning, pause/resume, and search/format filtering.
History := [].{

	## Format filter applied to the history list.
	Filter : [All, TextOnly, ImagesOnly]

	## Source application that owned the clipboard when an item was captured.
	OwnerApp : [Unknown, App(Str)]

	## Captured clipboard payload, polymorphic over the image representation so
	## pure tests do not depend on native raster handles.
	Content(img) : [Text(Str), Image(img)]

	## One captured clipboard entry.
	Entry(img) : {
		id : Str,
		sequence : U32,
		content : Content(img),
		owner_app : OwnerApp,
		pinned : Bool,
		format_label : Str,
	}

	## Pending self-copy suppression so re-copying a text entry from the history
	## pane does not duplicate it or trigger a capture loop.
	CopySuppression : [NoSuppression, SuppressText(Str)]

	## Bounded clipboard history store.
	State(img) : {
		entries : List(Entry(img)),
		max_items : U64,
		next_id : U64,
		paused : Bool,
		last_sequence : U32,
		suppressed : CopySuppression,
	}

	## Create an empty clipboard history capped at `max_items` entries (clamped to
	## at least 1).
	empty : { max_items : U64 } -> State(img)
	empty = |{ max_items }| {
		entries: [],
		max_items: if (max_items == 0) 1 else max_items,
		next_id: 1,
		paused: Bool.False,
		last_sequence: 0,
		suppressed: NoSuppression,
	}

	## Record a captured text item, ignoring duplicates by sequence or suppressed
	## self-copy, promoting matching text content instead of duplicating it, and
	## evicting the oldest unpinned items when over `max_items`.
	record_text :
		State(img),
		{ sequence : U32, text : Str, owner_app : OwnerApp, format_label : Str }
		-> State(img)
	record_text = |state, incoming| {
		if state.paused or incoming.text.is_empty() {
			return state
		}
		if incoming.sequence != 0 and incoming.sequence == state.last_sequence {
			return state
		}
		match state.suppressed {
			SuppressText(expected) if expected == incoming.text =>
				return { ..state, last_sequence: incoming.sequence, suppressed: NoSuppression }
			_ => {}
		}
		cleared = { ..state, suppressed: NoSuppression }
		existing_match = cleared.entries.find_first(
			|entry| match entry.content {
				Text(t) => t == incoming.text
				Image(_) => Bool.False
			},
		)
		match existing_match {
			Ok(found) => {
				promoted = {
					..found,
					sequence: incoming.sequence,
					owner_app: incoming.owner_app,
					format_label: incoming.format_label,
				}
				rest = cleared.entries.drop_if(|entry| entry.id == found.id)
				{
					..cleared,
					entries: enforce_bound([promoted].concat(rest), cleared.max_items),
					last_sequence: incoming.sequence,
				}
			}
			Err(_) => {
				entry : Entry(img)
				entry = {
					id: "clip-${cleared.next_id.to_str()}",
					sequence: incoming.sequence,
					content: Text(incoming.text),
					owner_app: incoming.owner_app,
					pinned: Bool.False,
					format_label: incoming.format_label,
				}
				{
					..cleared,
					entries: enforce_bound([entry].concat(cleared.entries), cleared.max_items),
					next_id: cleared.next_id + 1,
					last_sequence: incoming.sequence,
				}
			}
		}
	}

	## Record a captured image item, deduplicating by clipboard sequence number
	## and evicting the oldest unpinned items when over `max_items`.
	record_image :
		State(img),
		{ sequence : U32, image : img, owner_app : OwnerApp, format_label : Str }
		-> State(img)
	record_image = |state, incoming| {
		if state.paused {
			return state
		}
		if incoming.sequence != 0 and incoming.sequence == state.last_sequence {
			return state
		}
		entry : Entry(img)
		entry = {
			id: "clip-${state.next_id.to_str()}",
			sequence: incoming.sequence,
			content: Image(incoming.image),
			owner_app: incoming.owner_app,
			pinned: Bool.False,
			format_label: incoming.format_label,
		}
		{
			..state,
			entries: enforce_bound([entry].concat(state.entries), state.max_items),
			next_id: state.next_id + 1,
			last_sequence: incoming.sequence,
			suppressed: NoSuppression,
		}
	}

	## Arm single-shot suppression for text that this app is about to copy back
	## to the clipboard, preventing re-copy feedback loops.
	suppress_next_text : State(img), Str -> State(img)
	suppress_next_text = |state, text| { ..state, suppressed: SuppressText(text) }

	## Toggle the pinned status of the entry matching `id`.
	toggle_pin : State(img), Str -> State(img)
	toggle_pin = |state, id| {
		..state,
		entries: state.entries.map(
			|entry|
				if (entry.id == id) { ..entry, pinned: !entry.pinned } else entry,
		),
	}

	## Remove a single entry by `id`.
	remove : State(img), Str -> State(img)
	remove = |state, id| { ..state, entries: state.entries.drop_if(|entry| entry.id == id) }

	## Drop every unpinned entry while keeping all pinned entries intact.
	clear_unpinned : State(img) -> State(img)
	clear_unpinned = |state| { ..state, entries: state.entries.keep_if(|entry| entry.pinned) }

	## Toggle whether incoming clipboard changes are recorded.
	toggle_paused : State(img) -> State(img)
	toggle_paused = |state| { ..state, paused: !state.paused }

	## Return entries matching `filter` and case-insensitive `query`, ordered
	## with pinned entries first and newest first within each group.
	visible : State(img), { query : Str, filter : Filter } -> List(Entry(img))
	visible = |state, { query, filter }| {
		needle = ascii_lower(query.trim())
		matched = state.entries.keep_if(
			|entry| matches_filter(entry, filter) and matches_query(entry, needle),
		)
		pinned = matched.keep_if(|entry| entry.pinned)
		unpinned = matched.keep_if(|entry| !entry.pinned)
		pinned.concat(unpinned)
	}

	## Look up an entry by `id`.
	find : State(img), Str -> Try(Entry(img), [NotFound])
	find = |state, id| state.entries.find_first(|entry| entry.id == id).map_err(|_| NotFound)

	## Count how many entries are currently pinned.
	pinned_count : State(img) -> U64
	pinned_count = |state| state.entries.keep_if(|entry| entry.pinned).len()

	## Count how many entries are currently unpinned.
	unpinned_count : State(img) -> U64
	unpinned_count = |state| state.entries.keep_if(|entry| !entry.pinned).len()

	## Human-readable owner application label.
	owner_label : OwnerApp -> Str
	owner_label = |owner| match owner {
		Unknown => "Unknown app"
		App(name) => name
	}

	## Short single-line preview suitable for a list row.
	preview_snippet : Entry(img) -> Str
	preview_snippet = |entry| match entry.content {
		Image(_) => "Captured image (${entry.format_label})"
		Text(raw) => {
			single_line = collapse_whitespace(raw)
			truncate_ascii_safe(single_line, 72)
		}
	}
}

matches_filter : History.Entry(img), History.Filter -> Bool
matches_filter = |entry, filter| match (filter, entry.content) {
	(All, _) => Bool.True
	(TextOnly, Text(_)) => Bool.True
	(ImagesOnly, Image(_)) => Bool.True
	_ => Bool.False
}

matches_query : History.Entry(img), Str -> Bool
matches_query = |entry, lower_needle| {
	if lower_needle.is_empty() {
		return Bool.True
	}
	owner = ascii_lower(History.owner_label(entry.owner_app))
	fmt = ascii_lower(entry.format_label)
	body = match entry.content {
		Text(t) => ascii_lower(t)
		Image(_) => "image"
	}
	body.contains(lower_needle) or owner.contains(lower_needle) or fmt.contains(lower_needle)
}

enforce_bound : List(History.Entry(img)), U64 -> List(History.Entry(img))
enforce_bound = |entries, limit| {
	if entries.len() <= limit {
		return entries
	}
	var $keep = entries
	while $keep.len() > limit {
		# Evict the oldest unpinned entry first; if all are pinned, evict oldest.
		drop_idx = oldest_unpinned_index($keep) ?? ($keep.len() - 1)
		$keep = remove_at($keep, drop_idx)
	}
	$keep
}

oldest_unpinned_index : List(History.Entry(img)) -> Try(U64, [NoneFound])
oldest_unpinned_index = |entries| {
	var $idx = entries.len()
	while $idx > 0 {
		$idx = $idx - 1
		match entries.get($idx) {
			Ok(entry) if !entry.pinned => return Ok($idx)
			_ => {}
		}
	}
	Err(NoneFound)
}

remove_at : List(a), U64 -> List(a)
remove_at = |items, index| {
	head = items.sublist({ start: 0, len: index })
	tail_start = index + 1
	tail = if (tail_start < items.len()) items.sublist({ start: tail_start, len: items.len() - tail_start }) else []
	head.concat(tail)
}

ascii_lower : Str -> Str
ascii_lower = |value|
	Str.from_utf8_lossy(value.to_utf8().map(|byte| if (byte >= 'A' and byte <= 'Z') byte + 32 else byte))

collapse_whitespace : Str -> Str
collapse_whitespace = |value| {
	var $out = []
	var $prev_space = Bool.True
	for byte in value.to_utf8() {
		is_ws = byte == ' ' or byte == '\t' or byte == '\n' or byte == '\r'
		if is_ws {
			if !$prev_space {
				$out = $out.append(' ')
				$prev_space = Bool.True
			}
		} else {
			$out = $out.append(byte)
			$prev_space = Bool.False
		}
	}
	Str.from_utf8_lossy($out).trim()
}

truncate_ascii_safe : Str, U64 -> Str
truncate_ascii_safe = |value, max_bytes| {
	bytes = value.to_utf8()
	if bytes.len() <= max_bytes {
		return value
	}
	# Step back from any UTF-8 continuation byte (10xxxxxx) so we never split a codepoint.
	var $cut = max_bytes
	while $cut > 0 {
		b = bytes.get($cut) ?? 0
		if b < 0x80 or b >= 0xC0 {
			break
		}
		$cut = $cut - 1
	}
	prefix = Str.from_utf8_lossy(bytes.sublist({ start: 0, len: $cut })).trim_end()
	"${prefix}..."
}

## Recording text deduplicates identical content, promotes it to the top, and preserves pin state.
expect {
	s0 : History.State(U64)
	s0 = History.empty({ max_items: 10 })
	s1 = History.record_text(s0, { sequence: 1, text: "alpha", owner_app: App("notepad.exe"), format_label: "Text" })
	s2 = History.toggle_pin(s1, "clip-1")
	s3 = History.record_text(s2, { sequence: 2, text: "beta", owner_app: App("code.exe"), format_label: "Text" })
	s4 = History.record_text(s3, { sequence: 3, text: "alpha", owner_app: App("wt.exe"), format_label: "Text" })
	s4.entries.len() == 2
		and (s4.entries.get(0).map_ok(|e| (e.id, e.pinned, e.sequence, e.owner_app)) == Ok(("clip-1", Bool.True, 3, App("wt.exe"))))
}

## Duplicate clipboard sequence numbers and suppressed self-copies are ignored without looping.
expect {
	s0 : History.State(U64)
	s0 = History.empty({ max_items: 10 })
	s1 = History.record_text(s0, { sequence: 5, text: "hello", owner_app: Unknown, format_label: "Text" })
	s2 = History.record_text(s1, { sequence: 5, text: "different", owner_app: Unknown, format_label: "Text" })
	s3 = History.suppress_next_text(s2, "hello")
	s4 = History.record_text(s3, { sequence: 6, text: "hello", owner_app: App("self.exe"), format_label: "Text" })
	s4.entries.len() == 1 and s4.last_sequence == 6 and s4.suppressed == NoSuppression
}

## Bounded retention evicts oldest unpinned entries first and preserves pinned entries.
expect {
	s0 : History.State(U64)
	s0 = History.empty({ max_items: 2 })
	s1 = History.record_text(s0, { sequence: 1, text: "pinned-one", owner_app: Unknown, format_label: "Text" })
	s2 = History.toggle_pin(s1, "clip-1")
	s3 = History.record_text(s2, { sequence: 2, text: "ephemeral-two", owner_app: Unknown, format_label: "Text" })
	s4 = History.record_text(s3, { sequence: 3, text: "fresh-three", owner_app: Unknown, format_label: "Text" })
	ids = s4.entries.map(|e| e.id)
	ids == ["clip-3", "clip-1"]
}

## Pause stops recording new text and image entries until resumed.
expect {
	s0 : History.State(U64)
	s0 = History.empty({ max_items: 5 }) |> History.toggle_paused
	s1 = History.record_text(s0, { sequence: 1, text: "ignored", owner_app: Unknown, format_label: "Text" })
	s2 = History.record_image(s1, { sequence: 2, image: 99, owner_app: Unknown, format_label: "PNG" })
	s3 = History.toggle_paused(s2)
	s4 = History.record_image(s3, { sequence: 3, image: 42, owner_app: App("snip.exe"), format_label: "PNG" })
	s2.entries.is_empty() and s4.entries.len() == 1
}

## Clear unpinned retains pinned entries and search/format filtering orders pinned entries first.
expect {
	s0 : History.State(U64)
	s0 = History.empty({ max_items: 10 })
	s1 = History.record_text(s0, { sequence: 1, text: "Release checklist", owner_app: App("notepad.exe"), format_label: "Text" })
	s2 = History.toggle_pin(s1, "clip-1")
	s3 = History.record_image(s2, { sequence: 2, image: 7, owner_app: App("ScreenClippingHost.exe"), format_label: "PNG" })
	s4 = History.record_text(s3, { sequence: 3, text: "Second note", owner_app: App("code.exe"), format_label: "Text" })
	only_images = History.visible(s4, { query: "", filter: ImagesOnly }).map(|e| e.id)
	only_text = History.visible(s4, { query: "", filter: TextOnly }).map(|e| e.id)
	search_hit = History.visible(s4, { query: "NOTEPAD", filter: All }).map(|e| e.id)
	cleared = History.clear_unpinned(s4).entries.map(|e| e.id)
	only_images == ["clip-2"]
		and only_text == ["clip-1", "clip-3"]
		and search_hit == ["clip-1"]
		and cleared == ["clip-1"]
}

## Preview snippets collapse multiline whitespace and truncate safely.
expect {
	entry : History.Entry(U64)
	entry = {
		id: "clip-1",
		sequence: 1,
		content: Text("  line one\r\n\tline two   "),
		owner_app: Unknown,
		pinned: Bool.False,
		format_label: "Text",
	}
	History.preview_snippet(entry) == "line one line two"
}
