app [target] {
	logic: "../../logic/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import logic.Protocol
import star.Fuzz

test : List(U8) -> Fuzz.Outcome
test = |bytes| {
	hex = Protocol.hex(bytes)
	match Protocol.parse(hex, Hex) {
		Ok(decoded) if decoded == bytes => {}
		Err(Empty) if bytes.is_empty() => {}
		_ => crash "hex output did not round-trip"
	}
	if Protocol.parse("${hex}0", Hex) != Err(IncompleteByte) {
		crash "accepted a partial last byte"
	}
	ascii = Protocol.ascii(bytes)
	if ascii.count_utf8_bytes() != bytes.len() or ascii.to_utf8().any(|b| b < 32 or b > 126) {
		crash "ASCII preview changed width or leaked a control byte"
	}
	match bytes {
		[high, low, ..] => {
			id = high.to_u16() * 256 + low.to_u16()
			if Protocol.parse(Protocol.id(id), Hex) != Ok([high, low]) {
				crash "USB ID lost a digit or reversed byte order"
			}
		}
		_ => {}
	}
	Fuzz.keep
}

target = Fuzz.target_with({
	name: "console-round-trip",
	generator: Fuzz.list(Fuzz.u8, 256),
	test,
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "binary", revision: "1", make: || [0, 255, 32, 10, 13, 97, 127] }),
		Fuzz.example({ name: "empty", revision: "1", make: || [] }),
	],
})
