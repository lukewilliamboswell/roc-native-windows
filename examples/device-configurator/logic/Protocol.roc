## Validate typed payloads and format the console's byte and ID columns.
Protocol :: [].{
	Format : [Ascii, Hex]
	Problem : [Empty, IncompleteByte, InvalidDigit, NonAscii, TooLong]

	## A short command may contain spaces between whole hex bytes.
	parse : Str, Format -> Try(List(U8), Problem)
	parse = |text, format| {
		bytes = text.to_utf8()
		if (bytes.len() > 12288) return Err(TooLong)
		payload = match format {
			Ascii => {
				if (bytes.any(|b| b > 127)) return Err(NonAscii)
				bytes
			}
			Hex => {
				var $out = []
				var $half = Start
				for byte in bytes {
					$half = match ($half, byte) {
						(Start, ' ') => Start
						(High(_), ' ') => return Err(IncompleteByte)
						(Start, _) => High(digit(byte)?)
						(High(value), _) => {
							$out = $out.append(value * 16 + digit(byte)?)
							Start
						}
					}
				}
				if ($half != Start) return Err(IncompleteByte)
				$out
			}
		}
		if (payload.is_empty()) return Err(Empty)
		if (payload.len() > 4096) return Err(TooLong)
		Ok(payload)
	}

	## Display controls and non-ASCII bytes as dots.
	ascii : List(U8) -> Str
	ascii = |bytes| Str.from_utf8_lossy(bytes.map(|b| if (b >= 32 and b <= 126) b else '.'))

	## Preserve every byte including leading zeros.
	hex : List(U8) -> Str
	hex = |bytes| {
		var $out = []
		for byte in bytes {
			if !$out.is_empty() {
				$out = $out.append(' ')
			}
			$out = $out.append(symbol(byte // 16)).append(symbol(byte.rem_by(16)))
		}
		Str.from_utf8_lossy($out)
	}

	## A USB vendor or product identifier, four uppercase hexadecimal digits.
	id : U16 -> Str
	id = |n| {
		hi = (n // 256).to_u8_wrap()
		lo = n.to_u8_wrap()
		Str.from_utf8_lossy([symbol(hi // 16), symbol(hi.rem_by(16)), symbol(lo // 16), symbol(lo.rem_by(16))])
	}

	## Hold the last 256 rows, newest first, independently of the total count.
	record : List(row), row -> List(row)
	record = |rows, row| [row].concat(rows.take_first(255))
}

digit : U8 -> Try(U8, Protocol.Problem)
digit = |byte| {
	if (byte >= '0' and byte <= '9') return Ok(byte - '0')
	if (byte >= 'a' and byte <= 'f') return Ok(byte - 'a' + 10)
	if (byte >= 'A' and byte <= 'F') return Ok(byte - 'A' + 10)
	Err(InvalidDigit)
}

symbol : U8 -> U8
symbol = |n| if (n < 10) '0' + n else 'A' + (n - 10)

## Whitespace separates whole bytes and mixed case is valid.
expect Protocol.parse(" 00 fF 410D ", Hex) == Ok([0, 255, 65, 13])

## Accept only complete bytes.
expect Protocol.parse("0 1", Hex) == Err(IncompleteByte)

## Invalid digits cannot silently change a command.
expect Protocol.parse("0G", Hex) == Err(InvalidDigit)

## ASCII input never silently sends multibyte UTF-8.
expect Protocol.parse("café", Ascii) == Err(NonAscii)

## Empty sends are refused.
expect Protocol.parse(" ", Hex) == Err(Empty)

## Hex output preserves leading zeroes.
expect Protocol.hex([0, 10, 255]) == "00 0A FF"

## Binary controls never alter the console layout.
expect Protocol.ascii([0, 10, 'R', 255]) == "..R."

## Pad the VID and PID individually.
expect Protocol.id(0xA0) == "00A0"

## Keep only the newest rows.
expect Protocol.record(List.repeat(1, 256), 2) == [2].concat(List.repeat(1, 255))
