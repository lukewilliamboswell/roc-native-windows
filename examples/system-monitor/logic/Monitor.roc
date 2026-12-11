## Chart history and process ordering shared by the dashboard and its tests.
Monitor :: [].{

	## Keep the newest 60 readings, oldest first.
	append_sample : List(a), a -> List(a)
	append_sample = |history, sample| history.take_last(59).append(sample)

	## Stable sort keys let each grid query specify its own columns.
	Order :: List(U64).{
		order_relative_to : Order, Order -> [Before, Same, After]
		order_relative_to = |Order.(left), Order.(right)| {
			for index in 0.U64..<left.len().min(right.len()) {
				a = left.get(index) ?? crash "Monitor.Order: missing left key"
				b = right.get(index) ?? crash "Monitor.Order: missing right key"
				if (a < b) return Before
				if (a > b) return After
			}
			left.len().order_relative_to(right.len())
		}
	}

	## Percentages are nonnegative, so their bit patterns preserve order.
	## Break ties by PID to keep equal rows steady as processes come and go.
	sort_key : { process_id : U32, cpu_percent : F32, working_set_bytes : U64, private_bytes : U64, thread_count : U32, handle_count : U32, .. }, List({ column : Str, direction : [Asc, Desc] }) -> Order
	sort_key = |process, terms| {
		keys = terms.map(
			|term| {
				value = match term.column {
					"cpu" => process.cpu_percent.to_bits().to_u64()
					"working" => process.working_set_bytes
					"private" => process.private_bytes
					"threads" => process.thread_count.to_u64()
					"handles" => process.handle_count.to_u64()
					"pid" => process.process_id.to_u64()
					_ => crash "Monitor.sort_key: unknown sortable column"
				}
				match term.direction {
					Asc => value
					Desc => U64.highest - value
				}
			},
		)
		Order.(keys.append(process.process_id.to_u64()))
	}

	## Match an ASCII-insensitive executable name or a decimal PID.
	matches : { name : Str, process_id : U32, .. }, Str -> Bool
	matches = |process, query| {
		needle = lower(query.trim())
		needle.is_empty() or lower(process.name).contains(needle) or process.process_id.to_str() == needle
	}
}

lower : Str -> Str
lower = |value| Str.from_utf8(value.to_utf8().map(|byte| if (byte >= 'A' and byte <= 'Z') byte + 32 else byte)) ?? crash "Monitor.lower: ASCII conversion preserves UTF-8"

## The 61st reading removes exactly the oldest sample.
expect Monitor.append_sample(List.repeat(0, 1).concat(List.repeat(1, 59)), 2) == List.repeat(1, 59).append(2)

## A trimmed fragment or the entire PID matches an executable.
expect {
	row = { name: "Roc.EXE", process_id: 23.U32 }
	["  rOc ", "23", "2", "missing", ""].map(|query| Monitor.matches(row, query)) == [Bool.True, Bool.True, Bool.False, Bool.False, Bool.True]
}

## Secondary ordering selects larger working sets first for a CPU tie.
expect {
	row = { process_id: 4.U32, cpu_percent: 2.5.F32, working_set_bytes: 20.U64, private_bytes: 40.U64, thread_count: 2.U32, handle_count: 17.U32 }
	terms = [{ column: "cpu", direction: Asc }, { column: "working", direction: Desc }]
	first = Monitor.sort_key(row, terms)
	second = Monitor.sort_key({ ..row, working_set_bytes: 21 }, terms)
	first.order_relative_to(second) == After
}
