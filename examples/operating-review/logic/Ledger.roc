## Quarterly ledger values are integer tenths of a million USD.
Ledger := [].{
	Scenario := {
		recovery : I32 ?? 0,
		source : [Posted, MissingFreight, BadTotal] ?? Posted,
		order : [LedgerOrder, ImpactOrder] ?? LedgerOrder,
		revision : U64 ?? 1,
	}.{
		is_eq : _
	}

	Amount : [Known(I64), NotReceived]

	Row := {
		key : Str,
		label : Str,
		reference : Str,
		role : [Income, Expense],
		plan : I64,
		forecast : Amount,
	}.{
		is_eq : _
	}

	Review : { scenario : Scenario, rows : List(Row), profit : Amount, reported : Amount }

	## The exercise includes an invoice that has yet to arrive and a
	## closing figure overstated by $200,000.
	review : Scenario -> Review
	review = |scenario| {
		cut = scenario.recovery.max(0).min(15)
		freight = if (scenario.source == MissingFreight) NotReceived else Known(75 - cut.to_i64())
		rows : List(Row)
		rows = [
			{ key: "revenue", label: "Revenue", reference: "R01 · Revenue plan", role: Income, plan: 600, forecast: Known(660) },
			{ key: "goods", label: "Cost of goods", reference: "C02 · Purchasing budget", role: Expense, plan: 320, forecast: Known(375) },
			{ key: "operations", label: "Operations", reference: "O03 · Operating costs", role: Expense, plan: 100, forecast: Known(110) },
			{ key: "freight", label: "Freight", reference: "F04 · Freight forecast", role: Expense, plan: 60, forecast: freight },
		]
		profit = Ledger.total(rows)
		reported = match profit {
			Known(value) if scenario.source == BadTotal => Known(value + 2)
			_ => profit
		}
		ordered = match scenario.order {
			LedgerOrder => rows
			ImpactOrder => rows.sort_with(
				|left, right| match (Ledger.impact(left), Ledger.impact(right)) {
					(Known(a), Known(b)) if a.abs() > b.abs() => Before
					(Known(a), Known(b)) if a.abs() < b.abs() => After
					(Known(_), NotReceived) => Before
					(NotReceived, Known(_)) => After
					_ => Same
				},
			)
		}
		{ scenario: { ..scenario, recovery: cut }, rows: ordered, profit, reported }
	}

	## An expense increase reduces profit.
	impact : Row -> Amount
	impact = |row| match row.forecast {
		Known(value) => Known(if (row.role == Expense) row.plan - value else value - row.plan)
		NotReceived => NotReceived
	}

	## Keep missing observations out of the reconciliation.
	total : List(Row) -> Amount
	total = |rows| {
		var $result = 0.I64
		for row in rows {
			match row.forecast {
				NotReceived => return NotReceived
				Known(value) => {
					$result = if (row.role == Income) $result + value else $result - value
				}
			}
		}
		Known($result)
	}

	## The observations shown on a filtered report stay in display order.
	visible : Review, [All, Only(Str)] -> List(Row)
	visible = |state, filter| match filter {
		All => state.rows
		Only(key) => state.rows.keep_if(|row| row.key == key)
	}

	money : I64 -> Str
	money = |amount| {
		abs = amount.abs()
		sign = if (amount < 0) "−" else ""
		"${sign}$${(abs // 10).to_str()}.${(abs % 10).to_str()}m"
	}

	display : Amount -> Str
	display = |value| match value {
		Known(amount) => Ledger.money(amount)
		NotReceived => "Missing"
	}
}

## After recovering $0.9m freight falls below operations in impact and profit reaches $10.9m.
expect {
	selected = Ledger.review({ recovery: 9, order: ImpactOrder })
	selected.rows.map(|row| row.key) == ["revenue", "goods", "operations", "freight"]
		and selected.profit == Known(109)
		and Ledger.visible(selected, Only("freight")).map(|r| r.forecast) == [Known(66)]
		and Ledger.money(109) == "$10.9m"
}
