## The display state for a file selection and its asynchronous results.
Inspector := [].{
	Display : { name : Str, size : Str, status : Str, preview : Str, digest : Str }
	ReadOutcome : [Bytes(List(U8)), Failed(Str)]
	Action : [Choose(Str, U64), Refused, Clear, Preview(ReadOutcome), Digest(ReadOutcome)]

	preview_limit : U64
	preview_limit = 256

	idle : Display
	idle = { name: "", size: "", status: "Choose a file to preview its contents.", preview: "", digest: "" }

	update : Display, Action -> Display
	update = |display, action|
		match action {
			Choose(name, size) => { name, size: "${size.to_str()} bytes", status: "", preview: "Reading…", digest: "Hashing…" }
			Refused => { ..Inspector.idle, status: "Could not open the selected file." }
			Clear => Inspector.idle
			Preview(Bytes(bytes)) => { ..display, preview: Inspector.preview(bytes) }
			Preview(Failed(problem)) => { ..display, preview: "Read failed: ${problem}" }
			Digest(Bytes(bytes)) => { ..display, digest: "SHA-256: ${Inspector.hex(bytes)}" }
			Digest(Failed(problem)) => { ..display, digest: "Digest failed: ${problem}" }
		}

	extension : Str -> Str
	extension = |name| {
		parts = name.split_on(".")
		if parts.len() < 2 or (parts.len() == 2 and name.starts_with(".")) {
			""
		} else {
			extension_bytes = (parts.last() ?? "").to_utf8()
			Str.from_utf8_lossy(extension_bytes.map(|byte| if (byte >= 'A' and byte <= 'Z') byte + 32 else byte))
		}
	}

	preview : List(U8) -> Str
	preview = |bytes|
		if bytes.is_empty() {
			"The file is empty."
		} else {
			decoded = Str.from_utf8_lossy(bytes)
			lines = Str.join_with(decoded.split_on("\r\n"), "\n")
			normalized = Str.join_with(lines.split_on("\r"), "\n")
			Str.join_with(normalized.split_on("\u(0000)"), "␀")
		}

	hex : List(U8) -> Str
	hex = |bytes| {
		digits = "0123456789abcdef".to_utf8()
		Str.from_utf8_lossy(
			bytes.fold([], |out, byte| out.append(digits.get((byte // 16).to_u64()) ?? '0').append(digits.get((byte % 16).to_u64()) ?? '0')),
		)
	}
}

expect Inspector.hex([0, 15, 255]) == "000fff"
expect Inspector.preview("hello\n world".to_utf8()) == "hello\n world"
expect Inspector.preview("a\r\nb\rc\u(0000)".to_utf8()) == "a\nb\nc␀"

expect Inspector.extension("User.Guide.TxT") == "txt"
expect Inspector.extension(".profile") == ""
