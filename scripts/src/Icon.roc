## Windows application icon validation and ICO frame parsing.
Icon := [].{

	IconFrame : { directory : List(U8), bytes : List(U8) }

	Checked : [NoIcon, Ico(List(IconFrame))]

	IconPathError : [InvalidIconPath]

	IconFrameError : [InvalidHeaderOrCount, InvalidOrOverlappingImage, InvalidImageFormatOrDimensions]

	format_icon_path_error : IconPathError -> Str
	format_icon_path_error = |InvalidIconPath| "expected a Windows-safe path to an .ico file under assets"

	format_icon_frame_error : IconFrameError -> Str
	format_icon_frame_error = |err| match err {
		InvalidHeaderOrCount => "expected an ICO with 1 through 16 images and at most 2 MiB"
		InvalidOrOverlappingImage => "invalid or overlapping ICO image"
		InvalidImageFormatOrDimensions => "ICO image format or dimensions are invalid"
	}

	icon_path : Str -> Try(Str, IconPathError)
	icon_path = |name|
		if name.ends_with(".ico") and name.split_on("/").all(valid_asset_name) {
			Ok("assets/${name}")
		} else {
			Err(InvalidIconPath)
		}

	icon_frames : List(U8) -> Try(List(IconFrame), IconFrameError)
	icon_frames = |source| {
		count = little_endian(source, 4, 2)
		end = 6 + 16 * count
		if source.take_first(4) != [0, 0, 1, 0] or count < 1 or count > 16 or source.len() < end or source.len() > 2_097_152 {
			return Err(InvalidHeaderOrCount)
		}
		var $frames = []
		var $ranges = []
		for i in (0.U64).until(count) {
			at = 6 + 16 * i
			size = little_endian(source, at + 8, 4)
			start = little_endian(source, at + 12, 4)
			if size < 16 or start < end or start + size > source.len() or (source.get(at + 3) ?? 1) != 0 or $ranges.any(|(first, last)| start < last and start + size > first) {
				return Err(InvalidOrOverlappingImage)
			}
			frame = source.sublist({ start, len: size })
			width = icon_dimension(source.get(at) ?? 0)
			height = icon_dimension(source.get(at + 1) ?? 0)
			png = frame.take_first(8) == [137, 80, 78, 71, 13, 10, 26, 10]
			valid = if png {
				frame.len() >= 33 and frame.sublist({ start: 12, len: 4 }) == [73, 72, 68, 82] and big_endian(frame, 16) == width and big_endian(frame, 20) == height and valid_icon_png(frame)
			} else {
				header = little_endian(frame, 0, 4)
				header >= 40 and header <= frame.len() and little_endian(frame, 4, 4) == width and little_endian(frame, 8, 4) == height * 2 and little_endian(frame, 12, 2) == 1 and valid_icon_dib(frame, header, width, height)
			}
			if (!valid) return Err(InvalidImageFormatOrDimensions)
			$frames = $frames.append({ directory: source.sublist({ start: at, len: 12 }), bytes: frame })
			$ranges = $ranges.append((start, start + size))
		}
		Ok($frames)
	}

	ResourceLanguage : { id : U64, code_page : U64, bytes : List(U8) }
	ResourceName : { id : U64, languages : List(ResourceLanguage) }
	ResourceType : { id : U64, names : List(ResourceName) }

	icon_resource_types : List(IconFrame) -> List(ResourceType)
	icon_resource_types = |frames| {
		group = frames.map_with_index(|frame, i| frame.directory.concat(u16_bytes(i + 1))).fold([0, 0, 1, 0].concat(u16_bytes(frames.len())), |bytes, part| bytes.concat(part))
		[
			{ id: 3, names: frames.map_with_index(|frame, i| { id: i + 1, languages: [{ id: 0, code_page: 0, bytes: frame.bytes }] }) },
			{ id: 14, names: [{ id: 1, languages: [{ id: 0, code_page: 0, bytes: group }] }] },
		]
	}

	valid_asset_name : Str -> Bool
	valid_asset_name = |part|
		!part.is_empty()
			and !part.ends_with(".")
			and !part.ends_with(" ")
			and !reserved_name(part)
			and !part.to_utf8().any(|byte| byte < 32 or ['<', '>', ':', '"', '/', '\\', '|', '?', '*'].contains(byte))

	reserved_name : Str -> Bool
	reserved_name = |name| {
		base = name.split_on(".").first() ?? ""
		lower = ascii_lower(base)
		["aux", "con", "nul", "prn", "com1", "com2", "com3", "com4", "com5", "com6", "com7", "com8", "com9", "com¹", "com²", "com³", "lpt1", "lpt2", "lpt3", "lpt4", "lpt5", "lpt6", "lpt7", "lpt8", "lpt9", "lpt¹", "lpt²", "lpt³"].contains(lower)
	}
}

ascii_lower : Str -> Str
ascii_lower = |value|
	Str.from_utf8_lossy(value.to_utf8().map(|byte| if (byte >= 'A' and byte <= 'Z') byte + 32 else byte))

little_endian : List(U8), U64, U64 -> U64
little_endian = |bytes, start, len|
	bytes.sublist({ start, len }).fold({ number: 0, shift: 0 }, |acc, byte| { number: acc.number + byte.to_u64().shl_wrap(acc.shift), shift: acc.shift + 8 }).number

big_endian : List(U8), U64 -> U64
big_endian = |bytes, start| bytes.sublist({ start, len: 4 }).fold(0.U64, |value, byte| value * 256 + byte.to_u64())

u16_bytes : U64 -> List(U8)
u16_bytes = |value| [value.to_u8_wrap(), value.shr_wrap(8).to_u8_wrap()]

align_to : U64, U64 -> U64
align_to = |value, unit| ((value + unit - 1) // unit) * unit

icon_dimension : U8 -> U64
icon_dimension = |byte| if (byte == 0) 256.U64 else byte.to_u64()

valid_icon_png : List(U8) -> Bool
valid_icon_png = |frame| {
	var $at = 8
	var $image = Bool.False
	while $at + 12 <= frame.len() {
		count = big_endian(frame, $at)
		end = $at + 12 + count
		if (end > frame.len()) return Bool.False
		kind = frame.sublist({ start: $at + 4, len: 4 })
		if kind == [73, 68, 65, 84] and count > 0 {
			$image = Bool.True
		}
		if (kind == [73, 69, 78, 68]) return count == 0 and $image and end == frame.len()
		$at = end
	}
	Bool.False
}

valid_icon_dib : List(U8), U64, U64, U64 -> Bool
valid_icon_dib = |frame, header, width, height| {
	bits = little_endian(frame, 14, 2)
	if ![1, 4, 8, 16, 24, 32].contains(bits) or little_endian(frame, 16, 4) != 0 {
		return Bool.False
	}
	colors = little_endian(frame, 32, 4)
	palette = if (bits > 8) 0 else if (colors == 0) (1.U64).shl_wrap(bits.to_u8_wrap()) else colors
	image = (align_to(width * bits, 32) // 8) * height
	mask = (align_to(width, 32) // 8) * height
	minimum = header + 4 * palette + image
	frame.len() >= minimum + mask or (bits == 32 and frame.len() == minimum)
}

expect Icon.icon_path("icons/checklist.ico") == Ok("assets/icons/checklist.ico")
expect ["", "../check.ico", "/check.ico", "C:\\check.ico", "check.png"].all(|path| Icon.icon_path(path).is_err())
expect Icon.icon_frames([]).is_err()
expect Icon.icon_frames([0, 0, 1, 0, 1, 0]).is_err()
