app [target] { logic: "../../logic/main.roc", star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst" }

import logic.VtGrid
import star.Fuzz

## A terminal sees the same screen however the pipe splits the data.
test : List(U8) -> Fuzz.Outcome
test = |bytes| {
	screen = VtGrid.new({ columns: 12, rows: 4 })
	at = bytes.len() // 2
	whole = screen.feed(bytes)
	chunks = screen.feed(bytes.take_first(at)).feed(bytes.drop_first(at))
	if whole != chunks {
		crash "a read boundary changed the terminal"
	}
	resized = whole.resize({ columns: 7, rows: 2 })
	if resized.lines().len() != 2 or resized.lines().any(|line| line.len() > 7) {
		crash "a row exceeded the resized terminal"
	}
	match resized.cursor() {
		At({ x, y }) if x >= 7 or y >= 2 => crash "cursor outside screen"
		_ => Fuzz.keep
	}
}

target = Fuzz.target_with({
	examples: [
		Fuzz.example({ name: "sgr and utf8", revision: "1", make: || [27, '[', '3', '2', 'm', 0xC3, 0xA9, 27, '[', 'm'] }),
		Fuzz.example({ name: "erase and scroll", revision: "1", make: || "one\r\ntwo\r\nthree\r\nfour\r\nfive".to_utf8().concat([27, '[', '1', 'J']) }),
		Fuzz.example({ name: "unterminated csi", revision: "1", make: || [27, '['].concat(List.repeat('9', 100)) }),
		Fuzz.example({ name: "control string", revision: "1", make: || [27, ']', '0', ';', 'x', 27, '\\', 'a'] }),
	],
	name: "terminal-vt-grid",
	generator: Fuzz.bytes,
	test,
	show: |bytes| Str.inspect(bytes),
})
