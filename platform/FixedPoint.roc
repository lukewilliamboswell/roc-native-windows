## The shared decimal arithmetic behind Forms and Evidence.
FixedPoint := [].{

	## Rounding strategy for exact `Decimal` rescaling, multiplication, and division.
	RoundingMode : [HalfEven, HalfUp, Truncate]

	## Exact fixed-point decimal stored as `unscaled * 10^(-scale)` with `scale` in `0..=18`.
	Decimal := { unscaled : I128, scale : U8 }.{

		## Construct a `Decimal` from an `I64` integer scaled to `scale` decimal places (`0..=18`).
		from_i64 : I64, U8 -> Decimal
		from_i64 = |n, scale| {
			s = scale.min(18)
			Decimal.{ unscaled: n.to_i128() * pow10_i128(s), scale: s }
		}

		## Construct a `Decimal` from raw `unscaled` mantissa and `scale` (`0..=18`).
		from_parts : { unscaled : I128, scale : U8 } -> Try(Decimal, [ScaleOutOfRange])
		from_parts = |{ unscaled, scale }|
			if scale > 18 {
				Err(ScaleOutOfRange)
			} else {
				Ok(Decimal.{ unscaled, scale })
			}

		## Rescale a `Decimal` to `target_scale` (`0..=18`) with checked overflow and rounding.
		rescale : Decimal, U8, RoundingMode -> Try(Decimal, [Overflow, ScaleOutOfRange])
		rescale = |d, target_scale, mode| {
			if target_scale > 18 {
				return Err(ScaleOutOfRange)
			}
			if target_scale == d.scale {
				return Ok(d)
			}
			if target_scale > d.scale {
				factor = pow10_i128(target_scale - d.scale)
				scaled = checked_mul_i128(d.unscaled, factor) ? |_| Overflow
				Ok(Decimal.{ unscaled: scaled, scale: target_scale })
			} else {
				divisor = pow10_i128(d.scale - target_scale)
				rounded = div_round_i128(d.unscaled, divisor, mode)
				Ok(Decimal.{ unscaled: rounded, scale: target_scale })
			}
		}

		## Exact checked addition, aligning to `max(a.scale, b.scale)`.
		add : Decimal, Decimal -> Try(Decimal, [Overflow])
		add = |a, b| {
			target = a.scale.max(b.scale)
			(ua, ub) = align_pair(a, b, target)?
			sum = checked_add_i128(ua, ub)?
			Ok(Decimal.{ unscaled: sum, scale: target })
		}

		## Exact checked subtraction, aligning to `max(a.scale, b.scale)`.
		sub : Decimal, Decimal -> Try(Decimal, [Overflow])
		sub = |a, b| {
			target = a.scale.max(b.scale)
			(ua, ub) = align_pair(a, b, target)?
			diff = checked_sub_i128(ua, ub)?
			Ok(Decimal.{ unscaled: diff, scale: target })
		}

		## Exact checked multiplication, rounding to 18 places if the combined scale exceeds 18.
		mul : Decimal, Decimal, RoundingMode -> Try(Decimal, [Overflow])
		mul = |a, b, mode| {
			prod = checked_mul_i128(a.unscaled, b.unscaled)?
			combined_u16 = a.scale.to_u16() + b.scale.to_u16()
			if combined_u16 <= 18 {
				Ok(Decimal.{ unscaled: prod, scale: combined_u16.to_u8_wrap() })
			} else {
				drop = (combined_u16 - 18).to_u8_wrap()
				divisor = pow10_i128(drop)
				Ok(Decimal.{ unscaled: div_round_i128(prod, divisor, mode), scale: 18 })
			}
		}

		## Exact checked division producing `target_scale` decimal places (`0..=18`).
		div : Decimal, Decimal, U8, RoundingMode -> Try(Decimal, [DivisionByZero, Overflow, ScaleOutOfRange])
		div = |a, b, target_scale, mode| {
			if target_scale > 18 {
				return Err(ScaleOutOfRange)
			}
			if b.unscaled == 0 {
				return Err(DivisionByZero)
			}
			# Result mantissa = a.unscaled * 10^(target_scale + b.scale - a.scale) / b.unscaled
			shift = target_scale.to_i32() + b.scale.to_i32() - a.scale.to_i32()
			if shift >= 0 {
				if shift > 36 {
					return Err(Overflow)
				}
				num = scale_up_i128(a.unscaled, shift.to_u8_wrap()) ? |_| Overflow
				if num == i128_min and b.unscaled == -1 {
					return Err(Overflow)
				}
				Ok(Decimal.{ unscaled: div_round_i128(num, b.unscaled, mode), scale: target_scale })
			} else {
				den_shift = (0 - shift).to_u8_wrap()
				if den_shift > 36 {
					return Ok(Decimal.{ unscaled: 0, scale: target_scale })
				}
				den = scale_up_i128(b.unscaled, den_shift) ? |_| Overflow
				Ok(Decimal.{ unscaled: div_round_i128(a.unscaled, den, mode), scale: target_scale })
			}
		}

		## Numerical comparison aligning scales safely.
		compare : Decimal, Decimal -> [Lt, Eq, Gt]
		compare = |a, b| {
			target = a.scale.max(b.scale)
			match align_pair(a, b, target) {
				Ok((ua, ub)) =>
					if ua < ub {
						Lt
					} else if ua > ub {
						Gt
					} else {
						Eq
					}
				# Only the lower-scale operand needed multiplication. Its scaled
				# value now lies beyond the entire range of the other operand.
				Err(Overflow) =>
					if a.scale < b.scale {
						if (a.unscaled < 0) Lt else Gt
					} else if b.unscaled < 0 {
						Gt
					} else {
						Lt
					}
			}
		}

		## Canonical ASCII decimal string (e.g. `"-1234.50"`).
		to_canonical_str : Decimal -> Str
		to_canonical_str = |d| format_canonical_decimal(d.unscaled, d.scale)

		## Approximate conversion to `F64` for UIA `RangeValue` attributes.
		to_f64 : Decimal -> F64
		to_f64 = |d| {
			# Convert via canonical string or safe division to preserve full F64 precision.
			F64.from_str(d.to_canonical_str()) ?? 0.0
		}

		is_eq : Decimal, Decimal -> Bool
		is_eq = |a, b| a.unscaled == b.unscaled and a.scale == b.scale
	}

}

i128_max : I128
i128_max = 170141183460469231731687303715884105727

i128_min : I128
i128_min = -170141183460469231731687303715884105728

pow10_i128 : U8 -> I128
pow10_i128 = |exp| {
	var $acc = 1.I128
	var $i = 0.U8
	while $i < exp {
		$acc = $acc * 10
		$i = $i + 1
	}
	$acc
}

checked_add_i128 : I128, I128 -> Try(I128, [Overflow])
checked_add_i128 = |a, b|
	if b > 0 and a > i128_max - b {
		Err(Overflow)
	} else if b < 0 and a < i128_min - b {
		Err(Overflow)
	} else {
		Ok(a + b)
	}

checked_sub_i128 : I128, I128 -> Try(I128, [Overflow])
checked_sub_i128 = |a, b|
	if b < 0 and a > i128_max + b {
		Err(Overflow)
	} else if b > 0 and a < i128_min + b {
		Err(Overflow)
	} else {
		Ok(a - b)
	}

checked_mul_i128 : I128, I128 -> Try(I128, [Overflow])
checked_mul_i128 = |a, b| {
	if a == 0 or b == 0 {
		return Ok(0)
	}
	if (a == -1 and b == i128_min) or (b == -1 and a == i128_min) {
		return Err(Overflow)
	}
	if a == i128_min or b == i128_min {
		if (a == 1) return Ok(b)
		if (b == 1) return Ok(a)
		return Err(Overflow)
	}
	abs_a = if (a < 0) 0 - a else a
	abs_b = if (b < 0) 0 - b else b
	if abs_a > i128_max // abs_b {
		Err(Overflow)
	} else {
		Ok(a * b)
	}
}

scale_up_i128 : I128, U8 -> Try(I128, [Overflow])
scale_up_i128 = |x, digits| {
	var $val = x
	var $i = 0.U8
	while $i < digits {
		$val = checked_mul_i128($val, 10)?
		$i = $i + 1
	}
	Ok($val)
}

div_round_i128 : I128, I128, FixedPoint.RoundingMode -> I128
div_round_i128 = |num, den, mode| {
	q = num // den
	r = num % den
	if r == 0 or mode == Truncate {
		return q
	}
	neg_res = (num < 0) != (den < 0)
	# Keep both magnitudes negative so the minimum I128 is representable.
	# Compare |r| to |den| - |r| without doubling the remainder.
	neg_r = if (r > 0) 0 - r else r
	neg_d = if (den > 0) 0 - den else den
	cmp = if neg_r < neg_d - neg_r {
		Gt
	} else if neg_r > neg_d - neg_r {
		Lt
	} else {
		Eq
	}
	bump = match (mode, cmp) {
		(_, Gt) => Bool.True
		(_, Lt) => Bool.False
		(HalfUp, Eq) => Bool.True
		(HalfEven, Eq) => q % 2 != 0
		(Truncate, Eq) => Bool.False
	}
	if !bump {
		q
	} else if neg_res {
		q - 1
	} else {
		q + 1
	}
}

align_pair : FixedPoint.Decimal, FixedPoint.Decimal, U8 -> Try((I128, I128), [Overflow])
align_pair = |a, b, target| {
	ua = if (target > a.scale) scale_up_i128(a.unscaled, target - a.scale)? else a.unscaled
	ub = if (target > b.scale) scale_up_i128(b.unscaled, target - b.scale)? else b.unscaled
	Ok((ua, ub))
}

format_canonical_decimal : I128, U8 -> Str
format_canonical_decimal = |unscaled, scale| {
	neg = unscaled < 0
	digits = abs_i128_digits(unscaled)
	sign = if (neg) "-" else ""
	if scale == 0 {
		"${sign}${digits}"
	} else {
		s_u64 = scale.to_u64()
		len = digits.count_utf8_bytes()
		if len <= s_u64 {
			zeros = Str.repeat("0", s_u64 - len)
			"${sign}0.${zeros}${digits}"
		} else {
			split_at = len - s_u64
			bytes = digits.to_utf8()
			int_str = Str.from_utf8(bytes.sublist({ start: 0, len: split_at })) ?? "0"
			frac_str = Str.from_utf8(bytes.sublist({ start: split_at, len: s_u64 })) ?? ""
			"${sign}${int_str}.${frac_str}"
		}
	}
}

abs_i128_digits : I128 -> Str
abs_i128_digits = |n| {
	if n == 0 {
		return "0"
	}
	# Handle i128_min safely by peeling last digit before negating.
	if n == i128_min {
		return "170141183460469231731687303715884105728"
	}
	var $v = if (n < 0) 0 - n else n
	var $rev = List.with_capacity(40)
	while $v > 0 {
		d = ($v % 10).to_u8_wrap()
		$rev = $rev.append('0' + d)
		$v = $v // 10
	}
	var $out = List.with_capacity($rev.len())
	var $idx = $rev.len()
	while $idx > 0 {
		$idx = $idx - 1
		$out = $out.append($rev.get($idx) ?? '0')
	}
	Str.from_utf8($out) ?? "0"
}

## Division reports an unrepresentable quotient and rounds tiny negative ratios to zero.
expect {
	minimum = FixedPoint.Decimal.from_parts({ unscaled: i128_min, scale: 0 })?
	one = FixedPoint.Decimal.from_i64(1, 0)
	tiny = one.div(minimum, 0, HalfEven)?
	tiny.unscaled == 0 and minimum.div(FixedPoint.Decimal.from_i64(-1, 0), 0, HalfEven) == Err(Overflow)
}

## Scale alignment preserves the ordering of adjacent values on both sides of zero.
expect {
	a = FixedPoint.Decimal.from_parts({ unscaled: 17014118346046923173168730371588410573, scale: 0 })?
	b = FixedPoint.Decimal.from_parts({ unscaled: i128_max, scale: 1 })?
	c = FixedPoint.Decimal.from_parts({ unscaled: 0 - a.unscaled, scale: 0 })?
	d = FixedPoint.Decimal.from_parts({ unscaled: i128_min, scale: 1 })?
	[a.compare(b), b.compare(a), c.compare(d), d.compare(c)] == [Gt, Lt, Lt, Gt]
}
