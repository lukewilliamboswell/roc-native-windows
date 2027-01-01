import pf.FluentDataGrid
import pf.Forms
import pf.SignalsUi as Ui

Stock := [].{
	Item : { name : Str, expected : U64, counted : U64, feedback : Forms.Feedback }
	Count : { expected : U64, counted : U64 }
	Summary : { matched : U64, short : U64, surplus : U64 }
	CountError : [OutOfRange]
	PasteError : [WrongColumn, RowOutOfRange, MissingCell, BadCount(CountError)]

	format_count_error : CountError -> Str
	format_count_error = |OutOfRange| "Enter a whole number from 0 to 1,000,000."

	format_paste_error : PasteError -> Str
	format_paste_error = |err| match err {
		WrongColumn => "Only the Counted column can be pasted."
		RowOutOfRange => "The pasted rows no longer fit the mounted page."
		MissingCell => "Each line needs one count."
		BadCount(count_err) => Stock.format_count_error(count_err)
	}

	new : Str, U64 -> Item
	new = |name, expected| { name, expected, counted: expected, feedback: Clear }

	parse_count : Str -> Try(U64, CountError)
	parse_count = |draft| match U64.from_str(draft.trim()) {
		Ok(counted) if counted <= 1_000_000 => Ok(counted)
		_ => Err(OutOfRange)
	}

	recount : Item, { draft : Str } -> Item
	recount = |item, { draft }| match parse_count(draft) {
		Ok(counted) => { ..item, counted, feedback: Clear }
		Err(err) => { ..item, feedback: Invalid(Stock.format_count_error(err)) }
	}

	paste : List({ key : U64, row : Item }), FluentDataGrid.GridPaste -> Try(List({ key : U64, row : Item }), PasteError)
	paste = |visible, batch| {
		if (batch.columns != ["counted"]) return Err(WrongColumn)
		var $changes = []
		var $index = batch.first_row - 1
		for line in batch.rows {
			held = visible.get($index) ? |_| RowOutOfRange
			draft = line.get(0) ? |_| MissingCell
			counted = parse_count(draft) ? |err| BadCount(err)
			$changes = $changes.append({ key: held.key, row: { ..held.row, counted, feedback: Clear } })
			$index = $index + 1
		}
		Ok($changes)
	}

	count : Item -> Count
	count = |item| { expected: item.expected, counted: item.counted }

	variance_tone : Item -> Ui.SemanticTone
	variance_tone = |item|
		if item.counted == item.expected {
			Positive
		} else if item.counted < item.expected {
			Warning
		} else {
			Critical
		}

	variance_presentation : Item -> FluentDataGrid.CellPresentation
	variance_presentation = |item|
		if item.counted == item.expected {
			Plain
		} else {
			Pill
		}

	status_label : Item -> Str
	status_label = |item|
		if item.counted == item.expected {
			"Matched"
		} else if item.counted < item.expected {
			"Short"
		} else {
			"Surplus"
		}

	variance_delta : Item -> I64
	variance_delta = |item| item.counted.to_i64_wrap() - item.expected.to_i64_wrap()

	trend_points : Item -> List(F64)
	trend_points = |item| {
		exp = item.expected.to_f64()
		cnt = item.counted.to_f64()
		[
			(exp - 1.0).max(0.0),
			exp,
			(exp + cnt) / 2.0,
			cnt,
		]
	}

	reconcile : List(Count) -> Summary
	reconcile = |snapshot|
		snapshot.fold(
			{ matched: 0, short: 0, surplus: 0 },
			|total, item|
				if item.counted == item.expected {
					{ ..total, matched: total.matched + 1 }
				} else if item.counted < item.expected {
					{ ..total, short: total.short + item.expected - item.counted }
				} else {
					{ ..total, surplus: total.surplus + item.counted - item.expected }
				},
		)
}

expect Stock.recount(Stock.new("Paper", 4), { draft: " 08 " }).counted == 8
expect Stock.recount(Stock.new("Paper", 4), { draft: "-1" }).counted == 4
expect match Stock.recount(Stock.new("Paper", 4), { draft: "1000001" }).feedback {
	Invalid("Enter a whole number from 0 to 1,000,000.") => Bool.True
	_ => Bool.False
}
expect Stock.reconcile([{ expected: 4, counted: 7 }, { expected: 8, counted: 2 }, { expected: 3, counted: 3 }]) == { matched: 1, short: 6, surplus: 3 }
expect Stock.variance_tone(Stock.new("Paper", 4)) == Positive
expect Stock.variance_tone({ ..Stock.new("Paper", 4), counted: 2 }) == Warning
expect Stock.variance_tone({ ..Stock.new("Paper", 4), counted: 7 }) == Critical
expect Stock.variance_presentation(Stock.new("Paper", 4)) == Plain
expect Stock.variance_presentation({ ..Stock.new("Paper", 4), counted: 7 }) == Pill
