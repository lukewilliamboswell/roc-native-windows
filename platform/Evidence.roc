import FormsNumber

## Record where a measure came from and calculate dependent amounts in fixed point.
##
## **When to use:** Explain a figure or check a calculation before plotting it.
## **Where to start:** Call `Evidence.evaluate` with keyed measures. Pass visible
## observations to a report only after applying disclosure rules.
Evidence := [].{

	## Shares the fixed-point representation used by the Forms module.
	Decimal : FormsNumber.Decimal

	## Reference to an app-owned source. The platform never fetches it.
	Source := {
		reference : Str ?? "",
		owner : Str ?? "",
		as_of : Str ?? "",
	}.{
		is_eq : _
	}

	## Sum and Difference preserve the input unit. Ratio divides like units
	## to give a dimensionless fraction in unit "ratio", rounded half to even.
	Origin : [
		Recorded(Decimal),
		Estimate(Decimal),
		Sum(List(Str)),
		Difference({ left : Str, right : Str }),
		Ratio({ numerator : Str, denominator : Str, scale : U8 }),
	]

	## Use a separate key for each period and scenario of a measure.
	## Bounds are inclusive and use the same unit as the measure.
	Measure := {
		key : Str,
		label : Str,
		unit : Str,
		period : Str,
		origin : Origin,
		source : Source ?? {},
		bounds : [Unbounded, Range({ low : Decimal, high : Decimal })] ?? Unbounded,
	}.{
		is_eq : _
	}

	## A derived amount remains an estimate when any input is estimated.
	Observation := {
		measure : Measure,
		amount : Decimal,
		basis : [Observed, Estimated],
	}.{
		is_eq : _
	}

	## Identifies a bad definition by key, without logging its value or source.
	Error : [
		EmptyKey,
		DuplicateKey(Str),
		MissingLabel(Str),
		MissingUnit(Str),
		MissingPeriod(Str),
		UnknownInput({ key : Str, input : Str }),
		Cycle(List(Str)),
		EmptySum(Str),
		MismatchedUnit(Str),
		ZeroDenominator(Str),
		InvalidScale(Str),
		Overflow(Str),
		OutsideRange(Str),
	]

	## The keys used by a calculation, in operand order.
	inputs : Origin -> List(Str)
	inputs = |origin| match origin {
		Recorded(_) | Estimate(_) => []
		Sum(keys) => keys
		Difference({ left, right }) => [left, right]
		Ratio({ numerator, denominator, scale: _ }) => [numerator, denominator]
	}

	## Evaluate each measure once, including forward references. Results
	## follow input order. A cycle reports a path ending at its first key.
	evaluate : List(Measure) -> Try(List(Observation), Error)
	evaluate = |measures| {
		var $by_key = Dict.empty()
		for measure in measures {
			key = measure.key
			if key.trim().is_empty() {
				return Err(EmptyKey)
			}
			if $by_key.contains(key) {
				return Err(DuplicateKey(key))
			}
			if measure.label.trim().is_empty() {
				return Err(MissingLabel(key))
			}
			if measure.unit.trim().is_empty() {
				return Err(MissingUnit(key))
			}
			if measure.period.trim().is_empty() {
				return Err(MissingPeriod(key))
			}
			$by_key = $by_key.insert(key, measure)
		}
		var $known = Dict.empty()
		var $result = List.with_capacity(measures.len())
		var $visiting = Dict.empty()
		var $path = []
		# An explicit stack keeps deep dependency chains off the call stack.
		for root in measures {
			var $work = [Visit(root.key)]
			while !$work.is_empty() {
				next = $work.last() ?? crash "Evidence.evaluate: empty work stack"
				$work = $work.drop_last(1)
				match next {
					Visit(key) => {
						if !$known.contains(key) {
							match $visiting.get(key) {
								Ok(start) => return Err(Cycle($path.drop_first(start).append(key)))
								Err(_) => {}
							}
							measure = $by_key.get(key) ?? crash "Evidence.evaluate: missing validated key"
							$visiting = $visiting.insert(key, $path.len())
							$path = $path.append(key)
							$work = $work.append(Finish(measure))
							for input in Evidence.inputs(measure.origin) {
								if !$by_key.contains(input) {
									return Err(UnknownInput({ key, input }))
								}
								$work = $work.append(Visit(input))
							}
						}
					}
					Finish(measure) => {
						observation = compute(measure, $known)?
						$known = $known.insert(measure.key, observation)
						$visiting = $visiting.remove(measure.key)
						$path = $path.drop_last(1)
					}
				}
			}
			$result = $result.append($known.get(root.key) ?? crash "Evidence.evaluate: unevaluated root")
		}
		Ok($result)
	}
}

compute : Evidence.Measure, Dict(Str, Evidence.Observation) -> Try(Evidence.Observation, Evidence.Error)
compute = |measure, known| {
	key = measure.key
	get = |input| known.get(input) ?? crash "Evidence.evaluate: incomplete dependency"
	var $basis = Observed
	amount = match measure.origin {
		Recorded(value) => value
		Estimate(value) => {
			$basis = Estimated
			value
		}
		Sum(inputs) => {
			if inputs.is_empty() {
				return Err(EmptySum(key))
			}
			var $sum = FormsNumber.Decimal.from_i64(0, 0)
			for input in inputs {
				part = get(input)
				if part.measure.unit != measure.unit {
					return Err(MismatchedUnit(key))
				}
				if part.basis == Estimated {
					$basis = Estimated
				}
				$sum = $sum.add(part.amount) ? |_| Overflow(key)
			}
			$sum
		}
		Difference({ left, right }) => {
			a = get(left)
			b = get(right)
			if a.measure.unit != measure.unit or b.measure.unit != measure.unit {
				return Err(MismatchedUnit(key))
			}
			if a.basis == Estimated or b.basis == Estimated {
				$basis = Estimated
			}
			a.amount.sub(b.amount) ? |_| Overflow(key)
		}
		Ratio({ numerator, denominator, scale }) => {
			a = get(numerator)
			b = get(denominator)
			if a.measure.unit != b.measure.unit or measure.unit != "ratio" {
				return Err(MismatchedUnit(key))
			}
			if b.amount.unscaled == 0 {
				return Err(ZeroDenominator(key))
			}
			if scale > 18 {
				return Err(InvalidScale(key))
			}
			if a.basis == Estimated or b.basis == Estimated {
				$basis = Estimated
			}
			a.amount.div(b.amount, scale, HalfEven) ? |_| Overflow(key)
		}
	}
	if amount.scale > 18 {
		return Err(InvalidScale(key))
	}
	# The magnitude of the most negative I128 cannot be represented when rounding.
	if amount.unscaled == -170141183460469231731687303715884105728 {
		return Err(Overflow(key))
	}
	match measure.bounds {
		Unbounded => {}
		Range({ low, high }) => {
			if low.scale > 18 or high.scale > 18 {
				return Err(InvalidScale(key))
			}
			above = amount.sub(low) ? |_| Overflow(key)
			below = high.sub(amount) ? |_| Overflow(key)
			if above.unscaled < 0 or below.unscaled < 0 {
				return Err(OutsideRange(key))
			}
		}
	}
	Ok(Evidence.Observation.{ measure, amount, basis: $basis })
}

## A forward reference preserves cents and propagates an estimate through a shared input.
expect {
	actual = Evidence.evaluate([
		{ key: "profit", label: "Profit", unit: "USD", period: "Q2", origin: Difference({ left: "sales", right: "costs" }) },
		{ key: "costs", label: "Costs", unit: "USD", period: "Q2", origin: Sum(["goods", "freight"]) },
		{ key: "sales", label: "Sales", unit: "USD", period: "Q2", origin: Recorded({ unscaled: 66, scale: 0 }) },
		{ key: "goods", label: "Goods", unit: "USD", period: "Q2", origin: Recorded({ unscaled: 375, scale: 1 }) },
		{ key: "freight", label: "Freight", unit: "USD", period: "Q2", origin: Estimate({ unscaled: 660, scale: 2 }) },
		{ key: "share", label: "Share", unit: "ratio", period: "Q2", origin: Ratio({ numerator: "freight", denominator: "sales", scale: 3 }) },
	])
	match actual {
		Ok([profit, costs, _, _, _, share]) =>
			profit.amount.to_canonical_str() == "21.90" and profit.basis == Estimated and costs.basis == Estimated and share.amount.to_canonical_str() == "0.100" and share.basis == Estimated
		_ => Bool.False
	}
}

## A cycle excludes its acyclic caller. Input errors name keys, never values.
expect {
	a = Evidence.Measure.{ key: "a", label: "A", unit: "kg", period: "Q3", origin: Sum(["b"]) }
	b = { ..a, key: "b", origin: Sum(["a"]) }
	outer = { ..a, key: "outer", origin: Sum(["a"]) }
	Evidence.evaluate([outer, a, b]) == Err(Cycle(["a", "b", "a"]))
		and Evidence.evaluate([a]) == Err(UnknownInput({ key: "a", input: "b" }))
		and Evidence.evaluate([a, a]) == Err(DuplicateKey("a"))
		and Evidence.evaluate([{ ..a, origin: Sum([]) }]) == Err(EmptySum("a"))
}

## Reject division by zero, incompatible units, out-of-range values and unrepresentable amounts.
expect {
	a = Evidence.Measure.{ key: "a", label: "A", unit: "kg", period: "Q3", origin: Recorded({ unscaled: 0, scale: 0 }) }
	b = { ..a, key: "b", unit: "ratio", origin: Ratio({ numerator: "a", denominator: "a", scale: 2 }) }
	Evidence.evaluate([a, b]) == Err(ZeroDenominator("b"))
		and Evidence.evaluate([a, { ..b, origin: Sum(["a"]) }]) == Err(MismatchedUnit("b"))
		and Evidence.evaluate([{ ..a, bounds: Range({ low: { unscaled: 1, scale: 0 }, high: { unscaled: 3, scale: 0 } }) }]) == Err(OutsideRange("a"))
		and Evidence.evaluate([{ ..a, origin: Recorded({ unscaled: 1, scale: 19 }) }]) == Err(InvalidScale("a"))
		and Evidence.evaluate([{ ..a, origin: Recorded({ unscaled: 170141183460469231731687303715884105727, scale: 0 }) }, { ..b, unit: "kg", origin: Sum(["a", "a"]) }]) == Err(Overflow("b"))
}
