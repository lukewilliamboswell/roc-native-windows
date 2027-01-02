import Look
import RowNumbers

## The selected rows of a list whose rows stay in a worker (`Ui.paged_list`).
## It holds the numbers of the rows, the two ends of the range that the user is
## making, and the gestures that only the worker can decide. `q` is the question
## that the list's page answers.
##
## Keep one in a cell. `asked` takes each gesture of the list. While
## `is_waiting`, ask a task that calls `applied!` with the set, and give the set
## that it answers to `answered`. If the task fails, the gestures are still in the
## cell and go with the next one.
##
## **When to use:** You manage multi-row selection across a paged or
## worker-backed list where only the worker knows key order.
## **Where to start:** Store a `RowSet` in a `Signals.Cell`, feed list gestures
## into `asked`, and reconcile worker responses with `answered`.
RowSet(q) :: {
	# After all that `done` counts.
	rows : RowNumbers,
	# What the list shows, if the app has changed it behind gestures that wait. It is
	# not kept twice, because a set can cross to a worker and back.
	showing : [Rows, Changed(RowNumbers)],
	ends : Ends,
	order : [Unordered, Ordered({ question : q, version : U64 })],
	done : U64,
	# Starts with a gesture, if there is any.
	later : List(Later(q)),
	went : { number : U64, place : Place },
	opened : List({ number : U64, row : U64 }),
	dragged : List(Drag(q)),
}.{

	is_eq : _
	encoder_for : _
	parser_for : _

	## The numbers of rows. They take at most a bit for each number that lies near
	## one of them, or eight bytes for a row that has none near it, and cross to a
	## worker as bytes.
	Rows :: { numbers : RowNumbers }.{

		is_eq : _
		encoder_for : _
		parser_for : _

		## Rows in any order.
		of : List(U64) -> Rows
		of = |numbers| { numbers: RowNumbers.of(numbers) }

		## The rows in ascending order, as runs of numbers that follow each other, for
		## a database that takes them in parts. In a list that is sorted by something
		## else a range can have as many runs as rows, so read them in a worker.
		runs : Rows -> List({ first : U64, count : U64 })
		runs = |{ numbers }| numbers.runs()
	}

	## A line of the list: a row by its number, or a heading, which can't be
	## selected.
	Line : [Row(U64), Heading]

	## Lines that `applied!` asks for: those that answer `question`, from place
	## `start` on, in the version of the data that the user saw.
	Reading(q) : { question : q, version : U64, start : U64, count : U64 }

	## The lines asked for, or as many of them as there are. `version` is the one that
	## they are from: another one if that asked for is gone. The same version must always
	## have the same lines in the same places. `total` counts all lines.
	Lines : { version : U64, total : U64, lines : List(Line) }

	## A gesture on a `paged_list`, with the lines that the list then held.
	Gesture(q) :: { number : U64, gesture : Look.Gesture, from : From, question : q, version : U64, look : PageLook }

	## What the worker made of the gestures. `RowsChanged` says that one was a click
	## on a row that had not loaded, and the rows have changed since. Nobody can
	## tell which row the user saw there. No row is selected then, and `rows` has
	## none to give until the user selects one again. Tell the user.
	Applied(q) : [Applied(RowSet(q)), RowsChanged(RowSet(q))]

	## Read a gesture as the list sends it. Any order but 0 says that the lines
	## have changed places since the user saw them. `row` is then the row that the
	## user saw, if the list held it.
	gesture : { asked : Look.AskedGesture, row : [Row(U64), NoRow] }, { question : q, version : U64, total : U64, start : U64, lines : List(Line) } -> RowSet.Gesture(q)
	gesture = |{ asked: { number, order, gesture: made }, row }, { question, version, total, start, lines }| {
		from = match row {
			_ if order == 0 => Here
			Row(saw) => Moved(saw)
			NoRow => Lost
		}
		{ number, gesture: made, from, question, version, look: { start, total, lines } }
	}

	## No selected row, for the start. To take the selection away later, use
	## `only`: it knows of the gestures that wait.
	none : () -> RowSet(q)
	none = || { rows: RowNumbers.none(), showing: Rows, ends: NoEnds, order: Unordered, done: 0, later: [], went: { number: 0, place: NoPlace }, opened: [], dragged: [] }

	## How many rows are selected, also those that a search hides. While gestures
	## wait, this is how many were selected before them.
	count : RowSet(q) -> U64
	count = |set| in_sight(set).count()

	## Whether the list shows this row as selected. While gestures wait, it is as
	## they found it.
	contains : RowSet(q), U64 -> Bool
	contains = |set, row| in_sight(set).contains(row)

	## The selected rows, for a command that acts on them, also those that a search
	## hides. A command must act only on rows that the user sees, so its task keeps
	## those that the search finds.
	##
	## The list holds back the keys and clicks behind a gesture until the worker has
	## answered. So a command finds `Waiting`, when nobody knows yet which rows the
	## user means, only if the task has failed or takes longer than 5 seconds, or if
	## the command doesn't come from the list's window. `RowsChanged` says that the
	## last click came to nothing, because the rows are others now. Tell the user in
	## both cases, and do nothing.
	rows : RowSet(q) -> Try(Rows, [Waiting, RowsChanged])
	rows = |set| {
		known = set.later.fold(
			if (set.ends == Astray) Lost else Known,
			|before, item| match item {
				Made(_) => Waits
				Chose(_) => Known
				Took(_) => before
			},
		)
		match known {
			Known => Ok({ numbers: in_sight(set) })
			Waits => Err(Waiting)
			Lost => Err(RowsChanged)
		}
	}

	## The rows of a drag, and the question that the list answered when it began.
	Dragged(q) : { rows : Rows, question : q }

	## The rows that the user dragged with the gesture of this number: those that
	## were selected then, or the pressed row alone if it wasn't one of them.
	## `RowsChanged` says that nobody can tell which row was pressed, or that
	## another drag has begun since. `Waiting` is that of `rows`.
	dragged : RowSet(q), U64 -> Try(Dragged(q), [Waiting, RowsChanged])
	dragged = |set, wanted| match set.dragged {
		[{ number, rows: Known(numbers), question }] if number == wanted => Ok({ rows: { numbers }, question })
		[{ number, rows: Unknown, .. }] if number == wanted => Err(RowsChanged)
		_ => if (set.later.is_empty()) Err(RowsChanged) else Err(Waiting)
	}

	## Select these rows alone, by the app's own choice. The gestures that wait
	## came before it, so they no longer decide what is selected. A range still
	## starts at the row that they went to, and a double-click among them opens
	## its row.
	##
	## Call it in answer to what the user does. If a task that has finished calls
	## it, a Delete that the list holds back behind a click deletes these rows.
	only : RowSet(q), Rows -> RowSet(q)
	only = |set, { numbers }| by_app(set, Chose(numbers))

	## Take out rows that the app has deleted. The answer to gestures that wait
	## doesn't bring them back.
	without : RowSet(q), Rows -> RowSet(q)
	without = |set, { numbers }| by_app(set, Took(numbers))

	## Take a gesture of the list. If the lines that the list holds decide what it
	## means, it takes effect at once. Otherwise it waits for `applied!`, with
	## those that come after it.
	asked : RowSet(q), RowSet.Gesture(q) -> RowSet(q)
		where [q.is_eq : q, q -> Bool]
	asked = |set, { number, gesture: sent, from, question, version, look }| {
		before = { ..set, opened: [] }
		# A row that moved can be on the page in its new place.
		(made, now_from) = match from {
			Moved(row) => match place_of(look, row) {
				Ok(At(place)) => (with_places(sent, [place]), Here)
				_ => (sent, from)
			}
			_ => (sent, from)
		}
		at_once = if (now_from == Here and set.later.is_empty() and !is_astray(set.ends, made)) applied_one(before, { number, gesture: made, question, version }, look) else Err(Unread)
		match at_once {
			Ok(done) => match made {
				Lift(place) => {
					row = match line_at(look, place) {
						Ok(Row(pressed)) => Pressed(pressed)
						_ => NoRow
					}
					lifted(done, { number, question, row })
				}
				_ => done
			}
			Err(Unread) => {
				seen = match now_from {
					Here => Seen(
						places_of(made).map(
							|place| match line_at(look, place) {
								Ok(Row(row)) => Known({ row, place })
								_ => Unknown(place)
							},
						),
					)
					Moved(row) => Moved(row)
					Lost => Lost
				}
				{ ..before, later: set.later.append(Made({ number, gesture: made, question, version, total: look.total, seen })) }
			}
		}
	}

	## Whether gestures wait for the worker, which has all the lines.
	is_waiting : RowSet(q) -> Bool
	is_waiting = |set| !set.later.is_empty()

	## Apply the gestures that wait, in a worker that can read any line. A click
	## reads the lines around it, and a range those between its ends. All lines of
	## a question are read, once, when only they can tell: for the last selected row,
	## and for the place of a row in another order. `count` is then all that there are.
	## Once `lines!` has named another version, that one is asked for.
	##
	## After `RowsChanged` a range or an arrow key has no row to start from that the
	## user knows of, so the same comes of it until a click, a drag or Select All.
	applied! : RowSet(q), (RowSet.Reading(q) => Try(RowSet.Lines, e)) => Try(RowSet.Applied(q), e)
		where [q.is_eq : q, q -> Bool]
	applied! = |set, lines!| {
		var $set = { ..set, later: [], opened: [] }
		var $changed = Bool.False
		# All lines of the last question that needed them.
		var $all = Unread
		for item in set.later {
			match item {
				Chose(these) => {
					$set = settled($set, Chose(these))
				}
				Took(these) => {
					$set = settled($set, Took(these))
				}
				Made({ number, gesture: made, question, version, total, seen }) => {
					# A menu changes nothing, wherever its row is, so no line is read for it.
					var $tried = match made {
						Menu(_) | Drop(_) => applied_one($set, { number, gesture: made, question, version }, { start: 0, total: 0, lines: [] })
						# The list held the row that was pressed.
						Lift(_) => applied_one($set, { number, gesture: made, question, version }, { start: 0, total: 0, lines: [] }).map_ok(|done| lifted(done, { number, question, row: pressed_of(seen) }))
						_ => Err(Unread)
					}
					# The version to ask for, and whether all its lines are here already.
					var $asks = version
					is_read = match $all {
						Read(last) => last.version == version and last.question == question
						Unread => Bool.False
					}
					is_gone = match $all {
						Read({ found, .. }) => is_read and found.version != version
						Unread => Bool.False
					}
					for { start, count: wanted } in near_of(made, seen, same_order($set.order, question, version), $set.ends) {
						if $tried == Err(Unread) and !is_gone and $asks == version and !is_astray($set.ends, made) {
							found = lines!({ question, version, start, count: U64.min(wanted, total.minus_saturated(start)) })?
							$asks = found.version
							if found.version == version {
								$tried = applied_one($set, { number, gesture: made, question, version }, { start, total: found.total, lines: found.lines })
							}
						}
					}
					result = match $tried {
						Ok(done) => Ok(done)
						Err(Unread) => if seen == Lost or is_astray($set.ends, made) {
							Err(NoRow)
						} else {
							if !is_read {
								$all = Read({ question, version, found: all_lines!({ question, version: $asks, total }, lines!)? })
							}
							match $all {
								Read({ found, .. }) => {
									look = { start: 0, total: found.total, lines: found.lines }
									moved_with(made, seen, found.version == version, look).map_ok(
										|placed| applied_one($set, { number, gesture: placed, question, version: found.version }, look) ?? crash "internal: RowSet.applied!: all lines are not enough",
									)
								}
								Unread => crash "internal: RowSet.applied!: no lines"
							}
						}
					}
					$set = match result {
						Ok(done) => done
						Err(NoRow) => {
							$changed = Bool.True
							{ ..$set, rows: RowNumbers.none(), done: $set.done + 1, ends: Astray, went: { number, place: NoPlace } }
						}
					}
				}
			}
		}
		Ok(if ($changed) RowsChanged($set) else Applied($set))
	}

	## The set that `applied!` answered, back on the page. What came meanwhile
	## stays, after what the worker has decided. An answer that comes too late to
	## decide anything does nothing.
	answered : RowSet(q), RowSet(q) -> RowSet(q)
	answered = |here, answer| if answer.done <= here.done {
		here
	} else {
		var $set = answer
		var $later = here.later.drop_first(answer.done - here.done)
		var $settles = Bool.True
		while $settles {
			match $later {
				[Chose(these), .. as rest] => {
					$set = settled($set, Chose(these))
					$later = rest
				}
				[Took(these), .. as rest] => {
					$set = settled($set, Took(these))
					$later = rest
				}
				_ => {
					$settles = Bool.False
				}
			}
		}
		showing = $later.fold(
			Rows,
			|before, item| match item {
				Chose(these) => Changed(these)
				Took(gone) => Changed(shown_rows($set.rows, before).minus(gone))
				Made(_) => before
			},
		)
		{ ..$set, showing, later: $later }
	}

	## The rows that a double-click or Return opened, in the last gesture or the last
	## answer of the worker. Watch it with `Signals.watch_changes`. The number tells
	## two of them on one row apart.
	opened : RowSet(q) -> List({ number : U64, row : U64 })
	opened = |set| set.opened

	## What the list has to know of the last gesture that is decided: its number, and
	## the place to scroll to.
	answer_word : RowSet(q) -> Str
	answer_word = |{ went: { number, place }, .. }| match place {
		At(at) => "${number.to_str()} ${at.to_str()}"
		NoPlace => number.to_str()
	}

}

Place : [At(U64), NoPlace]

## The last drag, by the number of its gesture. A set holds one at most, in a list
## as `opened`, so that a set without one stays small.
Drag(q) : { number : U64, rows : [Known(RowNumbers), Unknown], question : q }

Spot : { row : U64, place : U64 }

## The two ends of the range that the user makes. `stands` says that nothing
## else has changed the selection since, and `clear` how far around the range no
## other row was selected then: its two ends can be selected and aren't, or are
## an end of the list. `was` says what the gesture did with the row at the focus.
## After a click that came to nothing the user is `Astray`.
Ends : [NoEnds, Astray, Ends({ stands : Bool, clear : { from : U64, to : U64 }, anchor : [NoAnchor, Anchor(Spot)], focus : { row : U64, place : U64, was : [Chosen, Out, BesideFirst, BesideLast] } })]

## Whether the places of a gesture are those of the page that comes with it. A row
## that moved has only its number.
From : [Here, Moved(U64), Lost]

## What a gesture saw at the places that it names.
Seen : [Seen(List([Known(Spot), Unknown(U64)])), Moved(U64), Lost]

Asked(q) : { number : U64, gesture : Look.Gesture, question : q, version : U64, total : U64, seen : Seen }

## The lines from `start` on, of `total` in the order that the list shows.
PageLook : { start : U64, total : U64, lines : List(RowSet.Line) }

State : { rows : RowNumbers, ends : Ends }

## What waits for the worker, in the order in which it happened: a gesture, the
## rows that the app chose, or those that it took out.
Later(q) : [Made(Asked(q)), Chose(RowNumbers), Took(RowNumbers)]

Done : { state : State, place : Place, opens : [Opens(U64), Nothing] }

Span : { anchor : Spot, focus : Spot, clear : { from : U64, to : U64 } }

Way : [Up, Down]

Kind : [Selected, Free, Title]

## Where a step starts: at a row, before the row at a place whose own row is
## gone, or at the end of the list that it goes away from.
Start : [From(U64), Gap(U64), Edge]

## The places that a gesture names.
places_of : Look.Gesture -> List(U64)
places_of = |gesture| match gesture {
	Only(place) | Toggle(place) | ToggleAlone(place) | Extend(place) | Activate(At(place)) | Lift(place) => [place]
	Drag({ from, to }) => [from, to]
	_ => []
}

## Every line of a question. The version that the user saw can be gone, and then the
## one that is there now can have more lines.
all_lines! : { question : q, version : U64, total : U64 }, (RowSet.Reading(q) => Try(RowSet.Lines, e)) => Try(RowSet.Lines, e)
all_lines! = |{ question, version, total }, lines!| {
	found = lines!({ question, version, start: 0, count: total })?
	if found.lines.len() == found.total {
		Ok(found)
	} else if found.total > total {
		all_lines!({ question, version: found.version, total: found.total }, lines!)
	} else {
		crash "contract: RowSet.applied!: lines! gave ${found.lines.len().to_str()} of the ${found.total.to_str()} lines that it was asked for"
	}
}

## Whether a gesture starts from the last one, and that was a click that came to
## nothing.
is_astray : Ends, Look.Gesture -> Bool
is_astray = |ends, gesture| ends == Astray and (
	match gesture {
		Extend(_) | Step(_) | ToggleFocus | Activate(Focus) | Show => Bool.True
		_ => Bool.False
	}
)

same_order : [Unordered, Ordered({ question : q, version : U64 })], q, U64 -> Bool
	where [q.is_eq : q, q -> Bool]
same_order = |order, question, version| match order {
	Unordered => Bool.False
	Ordered(last) => last.version == version and last.question == question
}

## The lines that most likely decide a gesture, and more of them if those did not: a
## few around the places that it is about. A range that is whole changes only between
## its last end and the new one, however long it is.
near_of : Look.Gesture, Seen, Bool, Ends -> List({ start : U64, count : U64 })
near_of = |gesture, seen, same, ends| {
	margin = 64.U64
	near = |places| match places {
		[] => []
		[one, .. as more] => {
			low = more.fold(one, U64.min)
			start = low - U64.min(margin, low)
			[{ start, count: more.fold(one, U64.max) - start + margin }]
		}
	}
	(anchor_at, focus_at) = match ends {
		Ends({ anchor: Anchor(anchor), focus, .. }) if same => ([anchor.place], [focus.place])
		Ends({ focus, .. }) if same => ([], [focus.place])
		_ => ([], [])
	}
	with_anchor = |places| if (places.is_empty() or anchor_at.is_empty()) near(places) else near(places).concat(near(places.concat(anchor_at)))
	match (seen, gesture) {
		(Lost, _) | (Moved(_), _) => []
		(_, Everything) => []
		(_, Step({ by, .. })) if by.abs_diff(0) > margin => []
		(_, Extend(place)) => if (focus_at.is_empty()) [] else with_anchor(focus_at.append(place))
		(_, Step({ extend: True, .. })) => with_anchor(focus_at)
		(_, Step(_)) | (_, ToggleFocus) | (_, Activate(Focus)) | (_, Show) => near(focus_at)
		_ => near(places_of(gesture))
	}
}

## A gesture with the places that its rows have in these lines. A place whose row
## had not loaded means a row only in the version that the user saw.
moved_with : Look.Gesture, Seen, Bool, PageLook -> Try(Look.Gesture, [NoRow])
moved_with = |gesture, seen, same, look| match seen {
	Lost => Err(NoRow)
	Moved(row) => match place_of(look, row) {
		Ok(At(place)) => Ok(with_places(gesture, [place]))
		_ => Err(NoRow)
	}
	Seen(_) if same => Ok(gesture)
	Seen(spots) => {
		var $places = []
		for spot in spots {
			match spot {
				Unknown(_) => return Err(NoRow)
				Known({ row, .. }) => match place_of(look, row) {
					Ok(At(place)) => {
						$places = $places.append(place)
					}
					_ => return Err(NoRow)
				}
			}
		}
		Ok(with_places(gesture, $places))
	}
}

with_places : Look.Gesture, List(U64) -> Look.Gesture
with_places = |gesture, places| match (gesture, places) {
	(Only(_), [place]) => Only(place)
	(Toggle(_), [place]) => Toggle(place)
	(ToggleAlone(_), [place]) => ToggleAlone(place)
	(Extend(_), [place]) => Extend(place)
	(Activate(At(_)), [place]) => Activate(At(place))
	(Lift(_), [place]) => Lift(place)
	(Drag(_), [from, to]) => Drag({ from, to })
	_ => gesture
}

## The app changed the selection, so the last range may not be whole any more.
unsteady : Ends -> Ends
unsteady = |ends| match ends {
	Ends({ clear, anchor, focus, .. }) => Ends({ stands: Bool.False, clear, anchor, focus })
	NoEnds | Astray => ends
}

applied_one : RowSet(q), { number : U64, gesture : Look.Gesture, question : q, version : U64 }, PageLook -> Try(RowSet(q), [Unread])
	where [q.is_eq : q, q -> Bool]
applied_one = |set, { number, gesture, question, version }, look| {
	same = same_order(set.order, question, version)
	{ state, place, opens } = decided({ rows: set.rows, ends: set.ends }, gesture, same, look)?
	Ok({
		rows: state.rows,
		showing: Rows,
		ends: state.ends,
		# Ends that the gesture left alone still have the places of their own order.
		order: if (!same and (gesture == Everything or state.ends == set.ends)) set.order else Ordered({ question, version }),
		done: set.done + 1,
		later: set.later,
		went: { number, place },
		opened: match opens {
			Opens(row) => set.opened.append({ number: set.done + 1, row })
			Nothing => set.opened
		},
		dragged: set.dragged,
	})
}

## Keep the rows of a drag that begins, as the gestures before it left them.
lifted : RowSet(q), { number : U64, question : q, row : [Pressed(U64), NoRow] } -> RowSet(q)
lifted = |set, { number, question, row }| {
	rows = match row {
		Pressed(pressed) if set.rows.contains(pressed) => Known(set.rows)
		Pressed(pressed) => Known(RowNumbers.of([pressed]))
		NoRow => Unknown
	}
	{ ..set, dragged: [{ number, rows, question }] }
}

## The row that a gesture on one row saw.
pressed_of : Seen -> [Pressed(U64), NoRow]
pressed_of = |seen| match seen {
	Seen([Known({ row, .. })]) | Moved(row) => Pressed(row)
	_ => NoRow
}

in_sight : RowSet(q) -> RowNumbers
in_sight = |set| shown_rows(set.rows, set.showing)

shown_rows : RowNumbers, [Rows, Changed(RowNumbers)] -> RowNumbers
shown_rows = |rows, showing| match showing {
	Rows => rows
	Changed(others) => others
}

## What the app does itself shows at once, and has its place behind the gestures
## that wait.
by_app : RowSet(q), [Chose(RowNumbers), Took(RowNumbers)] -> RowSet(q)
by_app = |set, change| if set.later.is_empty() {
	settled(set, change)
} else {
	item = match change {
		Chose(these) => Chose(these)
		Took(gone) => Took(gone)
	}
	{ ..set, showing: Changed(changed(in_sight(set), change)), later: set.later.append(item) }
}

## What the app did itself, after the gestures before it.
settled : RowSet(q), [Chose(RowNumbers), Took(RowNumbers)] -> RowSet(q)
settled = |set, change| {
	rows = changed(set.rows, change)
	ends = match (change, unsteady(set.ends)) {
		(Chose(_), Astray) => NoEnds
		(_, other) => other
	}
	{ ..set, rows, showing: Rows, ends, done: set.done + 1 }
}

changed : RowNumbers, [Chose(RowNumbers), Took(RowNumbers)] -> RowNumbers
changed = |rows, change| match change {
	Chose(these) => these
	Took(gone) => rows.minus(gone)
}

## What a gesture does, by the rules of the engine's selectable tables. `same`
## says that the places of the ends are of the order in `look`.
decided : State, Look.Gesture, Bool, PageLook -> Try(Done, [Unread])
decided = |state, gesture, same, look| match gesture {
	Nothing => Ok(still({ rows: RowNumbers.none(), ends: NoEnds }))
	Everything => if look.lines.len() == look.total {
		# A Shift-click still starts where it did, and a step moves the end.
		ends = match state.ends {
			Ends({ clear, anchor, focus, .. }) => Ends({ stands: Bool.False, clear, anchor, focus: { row: focus.row, place: focus.place, was: BesideLast } })
			_ => NoEnds
		}
		Ok(still({ rows: RowNumbers.of(rows_of(look.lines)), ends }))
	} else {
		Err(Unread)
	}
	Only(place) => only_at(state, place, look)
	Toggle(place) => toggled(state, place, look)
	ToggleAlone(place) => if (kind_at(state.rows, look, place)? == Selected) toggled(state, place, look) else only_at(state, place, look)
	ToggleFocus => match focus_place(state, same, look)? {
		At(place) => match line_at(look, place)? {
			Row(row) if state.rows.contains(row) => Ok(taken_out(state, { row, place }, Out))
			_ => begun(state, place, look)
		}
		NoPlace => Ok(still(state))
	}
	Extend(place) => if (line_at(look, place)? == Heading) Ok(still(state)) else clicked(state, place, same, look)
	Drag({ from, to }) => swept(state, { from, to }, look)
	Activate(At(place)) => {
		done = only_at(state, place, look)?
		opens = match line_at(look, place)? {
			Row(row) => Opens(row)
			Heading => Nothing
		}
		Ok({ state: done.state, place: done.place, opens })
	}
	Activate(Focus) => match opened_spot(state, same, look)? {
		Opened({ row, .. }) => Ok({ state, place: NoPlace, opens: Opens(row) })
		NoRow => Ok(still(state))
	}
	Show => match opened_spot(state, same, look)? {
		Opened({ place, .. }) => Ok({ state, place: At(place), opens: Nothing })
		NoRow => Ok(still(state))
	}
	# The menu of a `paged_list` asks for its rows by their numbers, and a drag
	# changes no selection.
	Menu(_) | Lift(_) | Drop(_) => Ok(still(state))
	Step({ by: 0, .. }) => Ok(still(state))
	Step({ by, extend: True }) => grown(state, by, same, look)
	Step({ by, extend: False }) => match stepped(started(state, same, look)?, by, state.rows, look)? {
		At(place) => only_at(state, place, look)
		NoPlace => Ok(still(state))
	}
}

## What Return opens: the row at the focus, or else the last selected row that is shown.
opened_spot : State, Bool, PageLook -> Try([Opened(Spot), NoRow], [Unread])
opened_spot = |state, same, look| {
	at_focus = match state.ends {
		Ends({ focus, .. }) if state.rows.contains(focus.row) => match now(focus.row, focus.place, same, look)? {
			At(place) => Opened({ row: focus.row, place })
			NoPlace => NoRow
		}
		_ => NoRow
	}
	match at_focus {
		Opened(spot) => Ok(Opened(spot))
		NoRow => match block_at(BesideLast, state, look)? {
			Block({ last, .. }) => Ok(Opened(last))
			NoBlock => Ok(NoRow)
		}
	}
}

## The gesture went to no row.
still : State -> Done
still = |state| { state, place: NoPlace, opens: Nothing }

line_at : PageLook, U64 -> Try(RowSet.Line, [Unread])
line_at = |{ start, lines, .. }, place| if (place < start) Err(Unread) else lines.get(place - start).map_err(|_| Unread)

## The row at a place that is known to have one.
spot_at : PageLook, U64 -> Try(Spot, [Unread])
spot_at = |look, place| match line_at(look, place)? {
	Row(row) => Ok({ row, place })
	Heading => crash "internal: RowSet: a heading at an end of a range"
}

kind_of : RowNumbers, RowSet.Line -> Kind
kind_of = |rows, line| match line {
	Heading => Title
	Row(row) => if (rows.contains(row)) Selected else Free
}

kind_at : RowNumbers, PageLook, U64 -> Try(Kind, [Unread])
kind_at = |rows, look, place| Ok(kind_of(rows, line_at(look, place)?))

rows_of : List(RowSet.Line) -> List(U64)
rows_of = |lines| {
	var $rows = List.with_capacity(lines.len())
	for line in lines {
		match line {
			Row(row) => {
				$rows = $rows.append(row)
			}
			Heading => {}
		}
	}
	$rows
}

## Where a row is, if the list shows it.
place_of : PageLook, U64 -> Try(Place, [Unread])
place_of = |{ start, total, lines }, wanted| match lines.find_first_index(|line| line == Row(wanted)) {
	Ok(index) => Ok(At(start + index))
	Err(_) => if (lines.len() == total) Ok(NoPlace) else Err(Unread)
}

rows_in : PageLook, { from : U64, to : U64 } -> Try(List(U64), [Unread])
rows_in = |{ start, lines, .. }, { from, to }| if from >= to {
	Ok([])
} else if from < start or to > start + lines.len() {
	Err(Unread)
} else {
	Ok(rows_of(lines.sublist({ start: from - start, len: to - from })))
}

only_at : State, U64, PageLook -> Try(Done, [Unread])
only_at = |state, place, look| match line_at(look, place)? {
	Heading => Ok(still(state))
	Row(row) => {
		ends = Ends({ stands: Bool.True, clear: { from: 0, to: look.total }, anchor: Anchor({ row, place }), focus: { row, place, was: Chosen } })
		Ok({ state: { rows: RowNumbers.of([row]), ends }, place: At(place), opens: Nothing })
	}
}

## The rows between two places, and no others. The range starts at the one
## nearest to `from` and ends at the one nearest to `to`.
swept : State, { from : U64, to : U64 }, PageLook -> Try(Done, [Unread])
swept = |state, { from, to }, look| {
	low = U64.min(from, to)
	picked = rows_in(look, { from: low, to: U64.min(U64.max(from, to) + 1, look.total) })?
	onward = |start, way| next_from(start, way, 1, [Selected, Free], state.rows, look)
	if picked.is_empty() {
		return Ok(still(state))
	}
	match (onward(from, if (from <= to) Down else Up)?, onward(to, if (from <= to) Up else Down)?) {
		(At(begins), At(ends_at)) => {
			end = spot_at(look, ends_at)?
			ends = Ends({ stands: Bool.True, clear: { from: 0, to: look.total }, anchor: Anchor(spot_at(look, begins)?), focus: { row: end.row, place: end.place, was: Chosen } })
			Ok({ state: { rows: RowNumbers.of(picked), ends }, place: At(ends_at), opens: Nothing })
		}
		_ => Ok(still(state))
	}
}

toggled : State, U64, PageLook -> Try(Done, [Unread])
toggled = |state, place, look| match line_at(look, place)? {
	Row(row) if state.rows.contains(row) => {
		# A range that went up goes on at the first block while it keeps the row
		# at its top, and any other at the last.
		was = match state.ends {
			Ends({ focus: { was: BesideFirst, .. }, .. }) => BesideFirst
			Ends({ focus: { was: BesideLast, .. }, .. }) => BesideLast
			Ends({ anchor: Anchor(anchor), focus, .. }) if focus.place < anchor.place and focus.row != row => BesideFirst
			_ => BesideLast
		}
		Ok(taken_out(state, { row, place }, was))
	}
	_ => begun(state, place, look)
}

## A range starts at a row, beside the rows that are selected already.
begun : State, U64, PageLook -> Try(Done, [Unread])
begun = |state, place, look| match line_at(look, place)? {
	Heading => Ok(still(state))
	Row(row) => {
		ends = Ends({ stands: Bool.True, clear: { from: place, to: place }, anchor: Anchor({ row, place }), focus: { row, place, was: Chosen } })
		Ok({ state: { rows: state.rows.with_rows([row]), ends }, place: At(place), opens: Nothing })
	}
}

taken_out : State, Spot, [Chosen, Out, BesideFirst, BesideLast] -> Done
taken_out = |state, { row, place }, was| {
	ends = Ends({ stands: Bool.True, clear: { from: place, to: place }, anchor: NoAnchor, focus: { row, place, was } })
	{ state: { rows: state.rows.without_rows([row]), ends }, place: At(place), opens: Nothing }
}

## Where the row is that the user went to last, or else the last selected row
## that is shown.
focus_place : State, Bool, PageLook -> Try(Place, [Unread])
focus_place = |state, same, look| {
	at_focus = match state.ends {
		Ends({ focus, .. }) if focus.was != Chosen or state.rows.contains(focus.row) => now(focus.row, focus.place, same, look)?
		_ => NoPlace
	}
	match at_focus {
		At(place) => Ok(At(place))
		NoPlace => match block_at(BesideLast, state, look)? {
			Block({ last, .. }) => Ok(At(last.place))
			NoBlock => Ok(NoPlace)
		}
	}
}

now : U64, U64, Bool, PageLook -> Try(Place, [Unread])
now = |row, place, same, look| if (same) Ok(At(place)) else place_of(look, row)

## The selected rows from `place` outward, as far as their block goes: the place
## of the last one, the lines that the block has there, and the place of the row
## that ends it, or of the end of the list. A heading doesn't end a block.
run_from : U64, Way, RowNumbers, PageLook -> Try({ any : Bool, last : U64, lines : { from : U64, to : U64 }, end : U64 }, [Unread])
run_from = |place, way, rows, look| {
	var $any = Bool.False
	var $last = place
	var $at = place
	while $at < look.total {
		match kind_at(rows, look, $at)? {
			Free => return Ok({ any: $any, last: $last, lines: if (way == Up) { from: $at + 1, to: place + 1 } else { from: place, to: $at }, end: $at })
			Selected => {
				$any = Bool.True
				$last = $at
			}
			Title => {}
		}
		if way == Up and $at == 0 {
			return Ok({ any: $any, last: $last, lines: { from: 0, to: place + 1 }, end: 0 })
		}
		$at = if (way == Up) $at - 1 else $at + 1
	}
	Ok({ any: $any, last: $last, lines: { from: place, to: look.total }, end: look.total })
}

## The row that is `count`th from `place` on, itself included, among those of one
## of these kinds, or the last such row before the list ends.
next_from : U64, Way, U64, List(Kind), RowNumbers, PageLook -> Try(Place, [Unread])
next_from = |place, way, wanted, kinds, rows, look| {
	var $found = NoPlace
	var $left = wanted
	var $at = place
	while $left > 0 and $at < look.total {
		if kinds.contains(kind_at(rows, look, $at)?) {
			$found = At($at)
			$left = $left - 1
		}
		if way == Up and $at == 0 {
			$left = 0
		} else {
			$at = if (way == Up) $at - 1 else $at + 1
		}
	}
	Ok($found)
}

Block : { first : Spot, last : Spot }

## The places of the selected rows that the list shows, if `look` holds them all.
shown : State, PageLook -> Try(List(U64), [Unread])
shown = |{ rows, .. }, { start, total, lines }| {
	var $places = []
	var $at = start
	for line in lines {
		if kind_of(rows, line) == Selected {
			$places = $places.append($at)
		}
		$at = $at + 1
	}
	if (lines.len() == total or $places.len() == rows.count()) Ok($places) else Err(Unread)
}

## Where the first or the last block of selected rows starts and ends.
block_at : [BesideFirst, BesideLast], State, PageLook -> Try([Block(Block), NoBlock], [Unread])
block_at = |which, state, look| {
	places = if (state.rows.count() == 0) [] else shown(state, look)?
	match (if (which == BesideFirst) places.first() else places.last()) {
		Err(_) => Ok(NoBlock)
		Ok(edge) => {
			far = run_from(edge, if (which == BesideFirst) Down else Up, state.rows, look)?.last
			(first, last) = if (which == BesideFirst) (edge, far) else (far, edge)
			Ok(Block({ first: spot_at(look, first)?, last: spot_at(look, last)? }))
		}
	}
}

## The selected row that is nearest below a place, or else nearest above it.
nearest : U64, State, PageLook -> Try(Place, [Unread])
nearest = |place, state, look| {
	places = shown(state, look)?
	Ok(
		match places.find_first(|at| at > place) {
			Ok(at) => At(at)
			Err(_) => match places.last() {
				Ok(at) => At(at)
				Err(_) => NoPlace
			}
		},
	)
}

started : State, Bool, PageLook -> Try(Start, [Unread])
started = |state, same, look| {
	block = |which| match block_at(which, state, look)? {
		Block({ first, last }) => Ok(From(if (which == BesideFirst) first.place else last.place))
		NoBlock => Ok(Edge)
	}
	match state.ends {
		Ends({ focus: { was: BesideFirst, .. }, .. }) => block(BesideFirst)
		Ends({ focus: { was: BesideLast, .. }, .. }) => block(BesideLast)
		Ends({ focus, .. }) => match now(focus.row, focus.place, same, look)? {
			At(place) => if (focus.was == Chosen and !state.rows.contains(focus.row)) block(BesideLast) else Ok(From(place))
			NoPlace => Ok(Gap(focus.place))
		}
		_ => block(BesideLast)
	}
}

## The place `by` rows on from `from`, or the nearest one that can be selected.
stepped : Start, I64, RowNumbers, PageLook -> Try(Place, [Unread])
stepped = |from, by, rows, look| {
	total = look.total
	if total == 0 or by == 0 {
		return Ok(NoPlace)
	}
	way = if (by < 0) Up else Down
	back = if (way == Up) Down else Up
	wanted = by.abs_diff(0)
	walk = |place, onward, count| next_from(place, onward, count, [Selected, Free], rows, look)
	# The first place that the step can reach, and the lines from there on.
	(first, ahead) = match (way, from) {
		(Down, From(place)) => (place + 1, total - U64.min(place + 1, total))
		(Down, Gap(place)) => (place, total - U64.min(place, total))
		(Down, Edge) => (0, total)
		(Up, From(place)) | (Up, Gap(place)) => (U64.min(place, total) - U64.min(1, U64.min(place, total)), U64.min(place, total))
		(Up, Edge) => (total - 1, total)
	}
	end = if (way == Down) total - 1 else 0
	reached = if (ahead == 0) NoPlace else if (wanted >= ahead) walk(end, back, 1)? else walk(first, way, wanted)?
	if (reached == NoPlace) walk(end, back, 1) else Ok(reached)
}

alone : Spot -> Span
alone = |spot| { anchor: spot, focus: spot, clear: { from: spot.place, to: spot.place } }

## A Shift-click makes a range from the anchor to `place`. Without one it starts
## at the selected row nearest to the row just taken out, or at the last one, or
## at the first row if none is selected.
clicked : State, U64, Bool, PageLook -> Try(Done, [Unread])
clicked = |state, place, same, look| {
	last = || match block_at(BesideLast, state, look)? {
		Block(block) => Ok(Range(alone(block.last)))
		NoBlock => Ok(NoRange)
	}
	at = |found| match found {
		At(begins) => Ok(Range(alone(spot_at(look, begins)?)))
		NoPlace => last()
	}
	held = |{ row, place: was }| if (state.rows.contains(row)) now(row, was, same, look) else Ok(NoPlace)
	range = match state.ends {
		NoEnds | Astray => last()?
		Ends({ anchor: NoAnchor, focus, .. }) => {
			near = match now(focus.row, focus.place, same, look)? {
				At(found) => found
				NoPlace => focus.place
			}
			at(nearest(near, state, look)?)?
		}
		Ends({ stands, clear, anchor: Anchor(anchor), focus }) => {
			from = held(anchor)?
			end = { row: focus.row, place: focus.place }
			match from {
				At(spot) => if (focus.was == Chosen and same and stands) Range({ anchor, focus: end, clear }) else Range(alone({ row: anchor.row, place: spot }))
				NoPlace => match held(end)? {
					# The anchor's row left, and the range that it began is still there.
					At(spot) => at(At(run_from(spot, if (anchor.place < focus.place) Up else Down, state.rows, look)?.last))?
					NoPlace => at(beside(anchor.place, now(anchor.row, anchor.place, same, look)?, Down, state, look)?)?
				}
			}
		}
	}
	match range {
		Range(span) => extended(state, span, place, look)
		NoRange => match next_from(0, Down, 1, [Free], state.rows, look)? {
			At(first) => extended(begun(state, first, look)?.state, alone(spot_at(look, first)?), place, look)
			NoPlace => Ok(still(state))
		}
	}
}

## A selected row right beside the place of a row that left or isn't selected
## any more, first looked for in the direction `first`.
beside : U64, Place, Way, State, PageLook -> Try(Place, [Unread])
beside = |was_at, found, first, state, look| {
	(at, below) = match found {
		At(place) => (place, place + 1)
		NoPlace => (was_at, was_at)
	}
	look_there = |way| if way == Up and at == 0 {
		Ok(NoPlace)
	} else match next_from(if (way == Down) below else at - 1, way, 1, [Selected, Free], state.rows, look)? {
		At(place) if kind_at(state.rows, look, place)? == Selected => Ok(At(place))
		_ => Ok(NoPlace)
	}
	match look_there(first)? {
		At(place) => Ok(At(place))
		NoPlace => look_there(if (first == Up) Down else Up)
	}
}

## A step that extends moves one edge of a block of selected rows. No other row
## leaves the selection: a block that the range meets joins it.
grown : State, I64, Bool, PageLook -> Try(Done, [Unread])
grown = |state, by, same, look| match state.ends {
	NoEnds | Astray => grown_block(BesideLast, Edge, by, state, look)
	Ends({ focus: { was: BesideFirst, .. }, .. }) => grown_block(BesideFirst, Edge, by, state, look)
	Ends({ focus: { was: BesideLast, .. }, .. }) => grown_block(BesideLast, Edge, by, state, look)
	Ends({ stands, clear, anchor, focus }) => {
		at = now(focus.row, focus.place, same, look)?
		here = match at {
			At(place) => place
			NoPlace => focus.place
		}
		(from, up) = match anchor {
			Anchor(spot) => (if (state.rows.contains(spot.row)) now(spot.row, spot.place, same, look)? else NoPlace, focus.place < spot.place)
			NoAnchor => (NoPlace, Bool.False)
		}
		if at == NoPlace {
			if focus.was == Out {
				grown_apart(Gap(here), here, by, state, look)
			} else match resumed(here, at, from, up, state, look)? {
				NoPlace => grown_block(BesideLast, Gap(here), by, state, look)
				At(place) => {
					start = match from {
						At(begins) => begins
						NoPlace => place
					}
					grown_range({ anchor: spot_at(look, start)?, focus: spot_at(look, place)?, clear: between(start, place) }, by, state, look)
				}
			}
		} else if state.rows.contains(focus.row) {
			end = { row: focus.row, place: here }
			match (from, anchor) {
				(At(begins), Anchor(spot)) => grown_range({ anchor: { row: spot.row, place: begins }, focus: end, clear: if (same and stands) clear else between(begins, here) }, by, state, look)
				_ => grown_range(alone(end), by, state, look)
			}
		} else if focus.was == Out {
			grown_apart(From(here), here, by, state, look)
		} else {
			# The app took the row out.
			grown_block(BesideLast, Edge, by, state, look)
		}
	}
}

between : U64, U64 -> { from : U64, to : U64 }
between = |a, b| { from: U64.min(a, b), to: U64.max(a, b) }

## Where a range goes on whose focus row left.
resumed : U64, Place, Place, Bool, State, PageLook -> Try(Place, [Unread])
resumed = |here, at, from, up, state, look| {
	edge = match from {
		At(place) => At(run_from(place, if (up) Up else Down, state.rows, look)?.last)
		NoPlace => NoPlace
	}
	if (edge != NoPlace) Ok(edge) else beside(here, at, if (up) Down else Up, state, look)
}

## Move an edge of the first or the last block. Without one, a range starts a
## step from `otherwise`.
grown_block : [BesideFirst, BesideLast], Start, I64, State, PageLook -> Try(Done, [Unread])
grown_block = |which, otherwise, by, state, look| match block_at(which, state, look)? {
	Block({ first, last }) => {
		(anchor, focus) = if (which == BesideFirst) (last, first) else (first, last)
		moved({ anchor, focus, clear: { from: first.place, to: last.place } }, by, state, look)
	}
	NoBlock => match stepped(otherwise, by, state.rows, look)? {
		At(place) => begun(state, place, look)
		NoPlace => Ok(still(state))
	}
}

## Move the edge of the block around a range at which its focus is.
grown_range : Span, I64, State, PageLook -> Try(Done, [Unread])
grown_range = |range, by, state, look| {
	(low, high) = if (range.anchor.place <= range.focus.place) (range.anchor, range.focus) else (range.focus, range.anchor)
	first = if (low.place == 0 or range.clear.from < low.place) low else {
		reach = run_from(low.place - 1, Up, state.rows, look)?
		if (!reach.any) low else spot_at(look, reach.last)?
	}
	last = if (range.clear.to > high.place) high else {
		reach = run_from(high.place + 1, Down, state.rows, look)?
		if (!reach.any) high else spot_at(look, reach.last)?
	}
	# One row at an edge of its block moves that edge.
	down = if low.place < high.place {
		range.anchor.place < range.focus.place
	} else match (first.place < low.place, last.place > high.place) {
		(True, False) => Bool.True
		(False, True) => Bool.False
		_ => by > 0
	}
	clear = if (first.place == low.place and last.place == high.place) range.clear else { from: first.place, to: last.place }
	(anchor, focus) = if (down) (first, last) else (last, first)
	moved({ anchor, focus, clear }, by, state, look)
}

## A row that was taken out at `at` stays out, and a range starts at the next
## one.
grown_apart : Start, U64, I64, State, PageLook -> Try(Done, [Unread])
grown_apart = |start, at, by, state, look| {
	way = if (by < 0) Up else Down
	match stepped(start, if (way == Up) -1 else 1, state.rows, look)? {
		At(next) if (if (way == Up) next < at else (next > at or (next == at and start == Gap(at)))) => {
			grew = begun(state, next, look)?.state
			end = run_from(next, way, grew.rows, look)?.last
			# With the row gone, a block on its other side is this one too.
			begins = run_from(next, if (way == Up) Down else Up, grew.rows, look)?.last
			# A row that was selected already isn't what the user asked for.
			was_there = kind_at(state.rows, look, next)? == Selected
			reached = match stepped(if (was_there) From(end) else start, by, state.rows, look)? {
				At(place) => place
				NoPlace => end
			}
			# The range can hold more than the step asks for.
			place = if (way == Up) U64.min(reached, end) else U64.max(reached, end)
			moved_to({ anchor: spot_at(look, begins)?, focus: spot_at(look, end)?, clear: between(begins, end) }, place, Bool.False, by, grew, look)
		}
		_ => Ok(still(state))
	}
}

## Move the focus of a range `by` rows. A step past the anchor keeps the rows it
## goes over, so the other end becomes the anchor.
moved : Span, I64, State, PageLook -> Try(Done, [Unread])
moved = |range, by, state, look| match stepped(From(range.focus.place), by, state.rows, look)? {
	NoPlace => Ok(still(state))
	At(place) => {
		# At the end of the list a step can come out at the anchor and ask for more.
		one_less = if (by < 0) by + 1 else by - 1
		more = place == range.anchor.place and range.focus.place != range.anchor.place and one_less != 0 and stepped(From(range.focus.place), one_less, state.rows, look)? == At(place)
		moved_to(range, place, more, by, state, look)
	}
}

## Move the focus of a range to the place that a step `by` rows reached.
moved_to : Span, U64, Bool, I64, State, PageLook -> Try(Done, [Unread])
moved_to = |{ anchor, focus, clear }, reached, more, by, state, look| {
	way = if (by < 0) Up else Down
	passes = more or (focus.place > anchor.place and reached < anchor.place) or (focus.place < anchor.place and reached > anchor.place)
	range = if (passes) { anchor: focus, focus: anchor, clear } else { anchor, focus, clear }
	outside = reached < U64.min(anchor.place, focus.place) or reached > U64.max(anchor.place, focus.place)
	selected = kind_at(state.rows, look, reached)? == Selected
	end = if outside {
		# A block that the range meets joins it.
		if (selected) run_from(reached, way, state.rows, look)?.last else reached
	} else if selected {
		reached
	} else {
		# A range that gets smaller goes past a row that arrived in it.
		match next_from(reached, way, 1, [Selected], state.rows, look)? {
			At(place) => place
			NoPlace => anchor.place
		}
	}
	extended(state, range, end, look)
}

## A range from its anchor to `place`, in place of the blocks that hold
## either. The rows of the last range that stay in this one are not touched.
extended : State, Span, U64, PageLook -> Try(Done, [Unread])
extended = |state, { anchor, focus, clear }, place, look| {
	low = U64.min(anchor.place, place)
	high = U64.max(anchor.place, place)
	old_low = U64.min(anchor.place, focus.place)
	old_high = U64.max(anchor.place, focus.place)
	outward = |at, way| {
		{ lines, end, .. } = run_from(at, way, state.rows, look)?
		Ok({ lines, end })
	}
	# What to take out: the rest of the blocks that hold an end of the old
	# range or the new end, and the part of the old range that the new one
	# leaves.
	below = if (clear.from < old_low or old_low == 0) { lines: { from: 0, to: 0 }, end: clear.from } else outward(old_low - 1, Up)?
	above = if (clear.to > old_high) { lines: { from: 0, to: 0 }, end: clear.to } else outward(old_high + 1, Down)?
	# Rows of that block towards the old range are in the new one.
	beyond = if ((place < old_low or place > old_high) and kind_at(state.rows, look, place)? == Selected) outward(place, if (place > old_high) Down else Up)? else { lines: { from: 0, to: 0 }, end: place }
	taken = [
		below.lines,
		above.lines,
		beyond.lines,
		{ from: old_low, to: U64.min(low, old_high + 1) },
		{ from: U64.max(high + 1, old_low), to: old_high + 1 },
	]
	added = [
		{ from: low, to: U64.min(old_low, high + 1) },
		{ from: U64.max(old_high + 1, low), to: high + 1 },
	]
	around = { from: U64.min(below.end, beyond.end), to: U64.max(above.end, beyond.end) }
	rows = state.rows.without_rows(rows_at(taken, look)?).with_rows(rows_at(added, look)?)
	end = if (place == anchor.place) anchor else if (place == focus.place) focus else spot_at(look, place)?
	ends = Ends({ stands: Bool.True, clear: around, anchor: Anchor(anchor), focus: { row: end.row, place, was: Chosen } })
	Ok({ state: { rows, ends }, place: At(place), opens: Nothing })
}

rows_at : List({ from : U64, to : U64 }), PageLook -> Try(List(U64), [Unread])
rows_at = |spans, look| {
	var $rows = []
	for span in spans {
		$rows = $rows.concat(rows_in(look, span)?)
	}
	Ok($rows)
}
