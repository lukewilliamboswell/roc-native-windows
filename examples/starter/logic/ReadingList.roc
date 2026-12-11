## Pure reading-list domain logic shared by the desktop UI, behaviour specs,
## and `tests/star/` suites.
ReadingList := [].{

	## A reading-list entry with its trimmed title and completion state.
	Item : { title : Str, read : Bool }

	## Ordered list of unique, trimmed reading-list entries.
	Model : List(Item)

	## State transitions handled by `ReadingList.update`.
	Action : [Add(Str), Toggle(Str), Remove(Str)]

	## Empty initial reading list.
	empty : Model
	empty = []

	## Apply `Add`, `Toggle`, or `Remove` to `items`.
	## `Add` trims leading and trailing whitespace and ignores empty or duplicate titles.
	## `Toggle` flips `read` on the matching title; `Remove` deletes the matching title.
	update : Model, Action -> Model
	update = |items, action|
		match action {
			Add(raw) => {
				title = raw.trim()
				if title.is_empty() or items.any(|item| item.title == title) {
					items
				} else {
					items.append({ title, read: Bool.False })
				}
			}
			Toggle(title) => items.map(|item| if (item.title == title) { ..item, read: !item.read } else item)
			Remove(title) => items.drop_if(|item| item.title == title)
		}

	## Count entries whose `read` flag is `Bool.False`.
	remaining : Model -> U64
	remaining = |items| items.keep_if(|item| !item.read).len()
}

## `Add` trims surrounding whitespace and starts the entry unread.
expect ReadingList.update(ReadingList.empty, Add("  Roc guide  ")) == [{ title: "Roc guide", read: Bool.False }]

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
