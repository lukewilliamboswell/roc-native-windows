import Radix

## Validate, order and reconcile financial observations before formatting.
Comparisons := [].{
	Error : [InvalidFrame, InvalidKey(Str), DuplicateKey(Str), InvalidNumber(Str), MissingOpening, MissingClosing, UnexpectedStep(Str), Overflow(Str), Mismatch({ key : Str, expected : I64, actual : I64 }), NoRows, InvalidPrecision, InvalidColumns, InvalidRating(Str)]
	Value : [Value(F64), Missing(Str), Suppressed]
	Pair := { key : Str, label : Str, left : Value, right : Value }.{
		is_eq : _
	}
	Step := { key : Str, label : Str, kind : [Opening(I64), Change(I64), Subtotal(I64), Closing(I64)] }.{
		is_eq : _
	}

	Mode : [Dots, Stems, Slopes, Ranks, Deltas]
	Order : [LargestGapFirst, InputOrder, HighestFirst]
	Baseline : [Automatic, IncludeZero]
	Target : [NoTarget, Target(F64)]
	Input : { width : F32, height : F32, rows : List(Pair), order : Order, target : Target, baseline : Baseline }
	Output : { rows : List(Pair), values : List(F64) }

	## Validate both observations, preserve withheld values and collect the
	## numeric domain only for marks that the selected comparison will draw.
	prepare : Input, Mode -> Try(Output, Error)
	prepare = |p, mode| {
		Comparisons.check(p.width, p.height, p.rows.map(|row| row.key))?
		var $values = if (p.baseline == IncludeZero) [0.0.F64] else []
		match p.target {
			Target(t) if !t.is_finite() => return Err(InvalidNumber("target"))
			Target(t) => {
				$values = $values.append(t)
			}
			NoTarget => {}
		}
		for row in p.rows {
			for cell in [row.left, row.right, Comparisons.gap(row)] {
				match cell {
					Value(v) if !v.is_finite() => return Err(InvalidNumber(row.key))
					_ => {}
				}
			}
			points = match mode {
				Deltas => [Comparisons.gap(row)]
				Stems | Ranks => [row.right]
				_ => [row.left, row.right]
			}
			for point in points {
				match point {
					Value(v) => {
						$values = $values.append(v)
					}
					_ => {}
				}
			}
		}
		data = if p.order == InputOrder {
			p.rows
		} else {
			highest = p.order == HighestFirst
			# Numeric keys descend. Unavailable values retain their original order at the end.
			Radix.order(
				p.rows,
				|row| match score(row, highest) {
					Value(x) => U64.highest - Radix.float(x)
					_ => U64.highest
				},
			)
		}

		Ok({ rows: data, values: $values })
	}

	gap : Pair -> Value
	gap = |row| match (row.left, row.right) {
		(Value(a), Value(b)) => Value(b - a)
		(Suppressed, _) | (_, Suppressed) => Suppressed
		_ => Missing("—")
	}

	check : F32, F32, List(Str) -> Try({}, Error)
	check = |width, height, keys| {
		if !width.is_finite() or !height.is_finite() or width < 240 or height < 120 or width > 100000 or height > 100000 {
			return Err(InvalidFrame)
		}
		if keys.is_empty() {
			return Err(NoRows)
		}
		var $seen = Set.empty()
		for k in keys {
			if k.trim().is_empty() {
				return Err(InvalidKey(k))
			}
			if $seen.contains(k) {
				return Err(DuplicateKey(k))
			}
			$seen = $seen.insert(k)
		}
		Ok({})
	}

	Balance : { key : Str, label : Str, start : I64, end : I64, amount : I64, delta : Bool }

	reconcile : List(Step) -> Try(List(Balance), Error)
	reconcile = |steps| {
		var $running = 0.I64
		var $out = []
		var $closed = Bool.False
		for s in steps {
			if $closed {
				return Err(UnexpectedStep(s.key))
			}
			first = $out.is_empty()
			amount = match s.kind {
				Opening(v) | Change(v) | Closing(v) | Subtotal(v) => v
			}
			start = $running
			delta = match s.kind {
				Opening(v) if first => {
					$running = v
					Bool.False
				}
				_ if first => return Err(MissingOpening)
				Opening(_) => return Err(UnexpectedStep(s.key))
				Change(v) => {
					next = $running.to_i128() + v.to_i128()
					if next < -9223372036854775808 or next > 9223372036854775807 {
						return Err(Overflow(s.key))
					}
					$running = next.to_i64_wrap()
					Bool.True
				}
				Closing(v) | Subtotal(v) => {
					if v != $running {
						return Err(Mismatch({ key: s.key, expected: $running, actual: v }))
					}
					$closed = match s.kind {
						Closing(_) => Bool.True
						_ => Bool.False
					}
					Bool.False
				}
			}
			$out = $out.append({ key: s.key, label: s.label, start: if (delta) start else 0, end: $running, amount, delta })
		}
		if ($closed) Ok($out) else Err(MissingClosing)
	}

}

score : Comparisons.Pair, Bool -> Comparisons.Value
score = |row, highest| if highest {
	row.right
} else {
	match Comparisons.gap(row) {
		Value(v) => Value(v.abs())
		other => other
	}
}
