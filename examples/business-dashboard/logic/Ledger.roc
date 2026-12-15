import Harbourline

## The weekly operating ledger uses whole US dollars. Capital purchases are separate.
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

	Review : { week : I32, baseline : I64, scenario : Scenario, rows : List(Row), profit : Amount, reported : Amount }

	review : Scenario -> Review
	review = |scenario| {
		game = Harbourline.start(Harbourline.default_seed)
		Ledger.for_week(game, Harbourline.forecast(game, Harbourline.default_plan), scenario)
	}

	for_week : Harbourline.Game, Harbourline.Report, Scenario -> Review
	for_week = |game, report, scenario| {
		base = Harbourline.baseline(game)
		cut = scenario.recovery.max(0).min(15)
		freight = if (scenario.source == MissingFreight) NotReceived else Known((report.handling + report.response_cost - 100 * cut).to_i64())
		rows : List(Row)
		rows = [
			{ key: "revenue", label: "Revenue", reference: "R01 · Delivered pallets at contracted rates", role: Income, plan: base.revenue.to_i64(), forecast: Known(report.revenue.to_i64()) },
			{ key: "losses", label: "Spoilage", reference: "C02 · Write-offs at $180 per lost pallet", role: Expense, plan: base.write_off.to_i64(), forecast: Known(report.write_off.to_i64()) },
			{ key: "operations", label: "Operations", reference: "O03 · Depot overheads and overtime", role: Expense, plan: (base.fixed_cost + base.overtime_cost).to_i64(), forecast: Known((report.fixed_cost + report.overtime_cost).to_i64()) },
			{ key: "freight", label: "Freight", reference: "F04 · Handling and incident response", role: Expense, plan: (base.handling + base.response_cost).to_i64(), forecast: freight },
		]
		profit = Ledger.total(rows)
		reported = match profit {
			Known(value) if scenario.source == BadTotal => Known(value + 200)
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
		{ week: report.week, baseline: base.profit.to_i64(), scenario: { ..scenario, recovery: cut }, rows: ordered, profit, reported }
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
		"${sign}$${group_digits(abs)}"
	}

	group_digits : I64 -> Str
	group_digits = |value| {
		if value < 1000 {
			return value.to_str()
		}
		end = value % 1000
		pad = if end < 10 {
			"00"
		} else if end < 100 {
			"0"
		} else {
			""
		}
		"${group_digits(value // 1000)},${pad}${end.to_str()}"
	}

	display : Amount -> Str
	display = |value| match value {
		Known(amount) => Ledger.money(amount)
		NotReceived => "Missing"
	}
}

expect {
	base = Ledger.review({})
	selected = Ledger.review({ recovery: 9, order: ImpactOrder })
	selected.profit == Known(base.baseline + 900)
		and Ledger.visible(selected, Only("freight")).map(|r| r.forecast) == Ledger.visible(base, Only("freight")).map(|r| Known(r.plan - 900))
		and Ledger.money(-900) == "−$900"
}
