## Pure reading-list domain logic shared by the desktop UI, behaviour specs,
## and `tests/star/` suites.
ReadingList := [].{

	## A reading-list entry with its trimmed title and completion state.
	Item : { title : Str, read : Bool }

	## Rows keep insertion order. The title index lets each edit find its row.
	## `count` excludes vacant rows.
	Model : { count : U64, rows : List([Entry(Item), Vacant]), positions : Dict(Str, U64) }

	## State transitions handled by `ReadingList.update`.
	Action : [Add(Str), Toggle(Str), Remove(Str)]

	## Empty initial reading list.
	empty : Model
	empty = { count: 0, rows: [], positions: Dict.empty() }

	## Return the current entries in insertion order.
	entries : Model -> List(Item)
	entries = |model| model.rows.keep_oks(
		|row| match row {
			Entry(item) => Ok(item)
			Vacant => Err({})
		},
	)

	append : Model, Item -> Model
	append = |{ count, rows, positions }, item| {
		count: count + 1,
		positions: positions.insert(item.title, rows.len()),
		rows: rows.append(Entry(item)),
	}

	## A title can still point at a vacant slot until the next compaction.
	find : Model, Str -> Try((U64, Item), [Missing])
	find = |model, title| {
		index = model.positions.get(title) ?? return Err(Missing)
		match model.rows.get(index) {
			Ok(Entry(item)) => Ok((index, item))
			_ => Err(Missing)
		}
	}

	## Apply `Add`, `Toggle`, or `Remove` to `items`.
	## `Add` trims leading and trailing whitespace and ignores empty or duplicate titles.
	## `Toggle` flips `read` on the matching title; `Remove` deletes the matching title.
	update : Model, Action -> Model
	update = |model, action| match action {
		Add(raw) => {
			title = raw.trim()
			if title.is_empty() or find(model, title).is_ok() {
				model
			} else {
				append(model, { title, read: Bool.False })
			}
		}
		Toggle(title) => {
			(index, item) = find(model, title) ?? return model
			rows = model.rows.set(index, Entry({ ..item, read: !item.read })) ?? crash "Missing indexed row"
			{ ..model, rows }
		}
		Remove(title) => {
			(index, _) = find(model, title) ?? return model
			rows = model.rows.set(index, Vacant) ?? crash "Missing indexed row"
			next = { ..model, count: model.count - 1, rows }
			# Rebuild only after at least half the rows have been removed.
			# A full drain copies at most n/2 + n/4 + ... entries.
			if next.count * 2 <= rows.len() {
				entries(next).fold(empty, append)
			} else {
				next
			}
		}
	}

	## Count entries whose `read` flag is `Bool.False`.
	remaining : Model -> U64
	remaining = |model| model.rows.fold(
		0.U64,
		|count, row| match row {
			Entry(item) if !item.read => count + 1
			_ => count
		},
	)
}

## `Add` trims surrounding whitespace and starts the entry unread.
expect ReadingList.entries(ReadingList.update(ReadingList.empty, Add("  Roc guide  "))) == [{ title: "Roc guide", read: Bool.False }]

## `Add` ignores blank and duplicate titles after trimming.
expect {
	one = ReadingList.update(ReadingList.empty, Add("Roc guide"))
	after_blank = ReadingList.update(one, Add("   "))
	after_dup = ReadingList.update(after_blank, Add("  Roc guide "))
	after_dup == one
}

## `Toggle` flips an entry's `read` state and updates `remaining`.
expect {
	added = ReadingList.update(ReadingList.empty, Add("Roc guide"))
	marked = ReadingList.update(added, Toggle("Roc guide"))
	ReadingList.remaining(added) == 1 and ReadingList.remaining(marked) == 0
}

## `Remove` deletes the matching title and leaves unknown titles unchanged.
expect {
	added = ReadingList.update(ReadingList.empty, Add("Roc guide"))
	still_there = ReadingList.update(added, Remove("Other"))
	emptied = ReadingList.update(still_there, Remove("Roc guide"))
	still_there == added and emptied == ReadingList.empty
}

## Removing and adding the same title puts it last. Compacting later keeps
## the new index and the read state of surviving entries.
expect {
	actions = [Add("A"), Add("B"), Add("C"), Add("D"), Toggle("B"), Remove("B"), Toggle("B"), Add("B"), Toggle("D"), Remove("C"), Remove("A")]
	list = actions.fold(ReadingList.empty, ReadingList.update)
	ReadingList.entries(list) == [{ title: "D", read: Bool.True }, { title: "B", read: Bool.False }]
		and list.rows.len() == 2
		and ReadingList.remaining(ReadingList.update(list, Toggle("B"))) == 0
}
