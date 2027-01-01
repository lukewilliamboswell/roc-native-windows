import Icon

## Pure PE32+ transformations, resource packing, asset catalog, and RGEO v1 validation.
Build := [].{

	asset_manifest : Str
	asset_manifest = "assets.json"

	AssetCatalog : Dict(Str, Str)

	AssetCatalogError : [InvalidJsonObject, TooManyAssets, InvalidAlias(Str), UnsafePath(Str)]

	format_asset_catalog_error : AssetCatalogError -> Str
	format_asset_catalog_error = |err| match err {
		InvalidJsonObject => "expected a JSON object mapping asset names to paths relative to assets/"
		TooManyAssets => "declare at most 64 named assets"
		InvalidAlias(name) => "invalid name ${Str.inspect(name)}"
		UnsafePath(name) => "${name} must use a Windows-safe path relative to assets/"
	}

	parse_asset_catalog : Str -> Try(AssetCatalog, AssetCatalogError)
	parse_asset_catalog = |source| {
		catalog : AssetCatalog
		catalog = Json.parse(source) ? |_| InvalidJsonObject
		if (catalog.keys().len() > 64) return Err(TooManyAssets)
		for name in catalog.keys() {
			path = catalog.get(name) ?? ""
			if (!valid_asset_alias(name)) return Err(InvalidAlias(name))
			if path.count_utf8_bytes() > 240 or !path.split_on("/").all(Icon.valid_asset_name) {
				return Err(UnsafePath(name))
			}
		}
		Ok(catalog)
	}

	valid_asset_alias : Str -> Bool
	valid_asset_alias = |name| {
		bytes = name.to_utf8()
		!bytes.is_empty() and bytes.len() <= 64 and bytes.all(|byte| (byte >= 'a' and byte <= 'z') or (byte >= '0' and byte <= '9') or ['-', '_'].contains(byte))
	}

	asset_header : Str, U64, List(U8) -> Bool
	asset_header = |extension, size, header| match extension {
		"png" => size >= 33 and header.take_first(8) == [137, 80, 78, 71, 13, 10, 26, 10] and header.sublist({ start: 12, len: 4 }) == "IHDR".to_utf8()
		"bmp" => size >= 26 and header.take_first(2) == "BM".to_utf8() and little_endian(header, 10, 4) < size
		"jpg" | "jpeg" => size >= 4 and header.take_first(3) == [255, 216, 255]
		"ico" => size >= 22 and header.take_first(4) == [0, 0, 1, 0] and little_endian(header, 4, 2) > 0 and 6 + 16 * little_endian(header, 4, 2) < size
		"ttf" => size >= 28 and header.take_first(4) == [0, 1, 0, 0]
		"cso" => size >= 32 and header.take_first(4) == "DXBC".to_utf8() and little_endian(header, 24, 4) == size
		"rgeo" => Build.rgeo_header_valid(size, header)
		_ => Bool.False
	}

	rgeo_header_valid : U64, List(U8) -> Bool
	rgeo_header_valid = |size, header| {
		if size < 72 or header.len() < 60 {
			return Bool.False
		}
		magic_ok = header.take_first(4) == "RGEO".to_utf8()
		version = header.get(4) ?? 0
		coord_kind = header.get(5) ?? 255
		lod_count = header.get(6) ?? 0
		flags = header.get(7) ?? 255
		index_len = little_endian(header, 52, 4)
		reserved = little_endian(header, 56, 4)
		has_index_flag = flags.bitwise_and(1) == 1
		magic_ok
			and version == 1
			and coord_kind <= 1
			and lod_count >= 1
			and lod_count <= 8
			and flags.bitwise_and(0xFE) == 0
			and reserved == 0
			and has_index_flag == (index_len > 0)
	}

	gui_executable : List(U8), Str -> Try(List(U8), [BadExecutable(Str)])
	gui_executable = |bytes, target| {
		bad = |reason| Err(BadExecutable(reason))
		pe = little_endian(bytes, 0x3c, 4)
		if bytes.take_first(2) != "MZ".to_utf8() or pe < 64 or bytes.len() < pe + 24 or bytes.sublist({ start: pe, len: 4 }) != [80, 69, 0, 0] {
			return bad("missing PE header")
		}
		machine = if (target == "arm64mingw") 0xaa64 else 0x8664
		if little_endian(bytes, pe + 4, 2) != machine {
			return bad("unexpected architecture")
		}
		characteristics = little_endian(bytes, pe + 22, 2)
		if characteristics.bitwise_and(0x2002) != 2 {
			return bad("expected an executable image")
		}
		header = pe + 24
		size = little_endian(bytes, pe + 20, 2)
		if size < 112 or bytes.len() < header + size or little_endian(bytes, header, 2) != 0x20b {
			return bad("invalid PE32+ optional header")
		}
		subsystem = little_endian(bytes, header + 68, 2)
		if subsystem == 2 {
			return Ok(bytes)
		}
		if subsystem != 3 {
			return bad("unsupported Windows subsystem")
		}
		if little_endian(bytes, header + 108, 4) >= 5 {
			if size < 152 {
				return bad("truncated data directories")
			}
			if little_endian(bytes, header + 144, 8) != 0 {
				return bad("refusing to modify a signed image")
			}
		}
		Ok(bytes.take_first(header + 64).concat([0, 0, 0, 0, 2, 0]).concat(bytes.drop_first(header + 70)))
	}

	PeStripError : [
		InvalidSectionsOrDirectories,
		SignedImage,
		InvalidSymbolOrStringTable,
		UnsupportedAlignment,
		TrailingDataAfterSymbols,
		SectionOutsideImage,
		InvalidLongSectionName,
		ExpectedDiscardableDwarf,
		LiveSectionAfterDebug,
		InvalidImageSize,
		DirectoryReferencesDiscarded,
	]

	format_pe_strip_error : PeStripError -> Str
	format_pe_strip_error = |err| match err {
		InvalidSectionsOrDirectories => "invalid PE sections or data directories"
		SignedImage => "refusing to strip a signed image"
		InvalidSymbolOrStringTable => "invalid PE symbol or string table"
		UnsupportedAlignment => "the executable's alignment is unsupported"
		TrailingDataAfterSymbols => "unexpected data after the PE symbol table"
		SectionOutsideImage => "a PE section extends outside the linked image"
		InvalidLongSectionName => "invalid PE long section name"
		ExpectedDiscardableDwarf => "expected a discardable DWARF section"
		LiveSectionAfterDebug => "live section follows PE debug data"
		InvalidImageSize => "invalid PE image size"
		DirectoryReferencesDiscarded => "a PE data directory references discarded data"
	}

	strip_link_metadata : List(U8) -> Try(List(U8), PeStripError)
	strip_link_metadata = |bytes| {
		pe = little_endian(bytes, 60, 4)
		header = pe + 24
		header_size = little_endian(bytes, pe + 20, 2)
		count = little_endian(bytes, pe + 6, 2)
		table = header + header_size
		headers_end = little_endian(bytes, header + 60, 4)
		directories = little_endian(bytes, header + 108, 4)
		if count == 0 or count > 96 or directories < 5 or 112 + 8 * directories > header_size or table + 40 * count > headers_end or headers_end > bytes.len() {
			return Err(InvalidSectionsOrDirectories)
		}
		if (little_endian(bytes, header + 144, 8) != 0) return Err(SignedImage)
		symbols_at = little_endian(bytes, pe + 12, 4)
		symbols_count = little_endian(bytes, pe + 16, 4)
		if (symbols_at == 0 and symbols_count == 0) return Ok(bytes)
		strings_at = symbols_at + 18 * symbols_count
		strings_size = little_endian(bytes, strings_at, 4)
		if symbols_at < headers_end or strings_size < 4 or strings_at + strings_size > bytes.len() {
			return Err(InvalidSymbolOrStringTable)
		}
		file_align = little_endian(bytes, header + 36, 4)
		mem_align = little_endian(bytes, header + 32, 4)
		if file_align < 512 or file_align > 65536 or mem_align < file_align or mem_align > 65536 {
			return Err(UnsupportedAlignment)
		}
		symbols_end = strings_at + strings_size
		if bytes.len() > align_to(symbols_end, file_align) or bytes.drop_first(symbols_end).any(|byte| byte != 0) {
			return Err(TrailingDataAfterSymbols)
		}
		strings = bytes.sublist({ start: strings_at, len: strings_size })
		var $live_count = 0
		var $live_file_end = headers_end
		var $live_memory_end = headers_end
		var $debug_size = 0
		for index in (0.U64).until(count) {
			section = table + 40 * index
			name = bytes.sublist({ start: section, len: 8 })
			memory_size = little_endian(bytes, section + 8, 4)
			rva = little_endian(bytes, section + 12, 4)
			raw_size = little_endian(bytes, section + 16, 4)
			raw_at = little_endian(bytes, section + 20, 4)
			flags = little_endian(bytes, section + 36, 4)
			if raw_size != 0 and (raw_at < headers_end or raw_at + raw_size > symbols_at) {
				return Err(SectionOutsideImage)
			}
			if name.first() == Ok('/') {
				offset = U64.from_str(Str.from_utf8_lossy(name.drop_first(1).split_on(0).first() ?? [])) ? |_| InvalidLongSectionName
				is_debug = offset >= 4 and offset < strings_size and strings.sublist({ start: offset, len: 7 }) == ".debug_".to_utf8()
				if !is_debug or flags != 0x42000040 or raw_at < $live_file_end or rva < $live_memory_end {
					return Err(ExpectedDiscardableDwarf)
				}
				$debug_size = $debug_size + raw_size
			} else {
				if ($live_count != index) return Err(LiveSectionAfterDebug)
				$live_count = $live_count + 1
				$live_file_end = $live_file_end.max(raw_at + raw_size)
				$live_memory_end = $live_memory_end.max(rva + memory_size.max(raw_size))
			}
		}
		init_size = little_endian(bytes, header + 8, 4)
		if $live_count == 0 or $debug_size > init_size or align_to($live_memory_end, mem_align) > 0xffffffff {
			return Err(InvalidImageSize)
		}
		for index in (0.U64).until(directories) {
			dir = header + 112 + 8 * index
			if little_endian(bytes, dir, 4) + little_endian(bytes, dir + 4, 4) > $live_memory_end {
				return Err(DirectoryReferencesDiscarded)
			}
		}
		Ok(
			bytes.take_first($live_file_end)
				|> patch_bytes(pe + 6, u16_bytes($live_count))
				|> patch_bytes(pe + 12, List.repeat(0, 8))
				|> patch_bytes(header + 8, u32_bytes(init_size - $debug_size))
				|> patch_bytes(header + 56, u32_bytes(align_to($live_memory_end, mem_align)))
				|> patch_bytes(header + 64, List.repeat(0, 4))
				|> patch_bytes(table + 40 * $live_count, List.repeat(0, 40 * (count - $live_count))),
		)
	}

	PeResourceError : [
		UnsupportedResourceDirectory,
		InvalidResourceIdentifier,
		ResourceBytesOutsideDirectory,
		ExistingResourcesTooLarge,
		ResourceCollision,
		NoSpaceForResourceSection,
		UnsupportedDirectoriesOrCertificate,
		SectionHeaderAreaOccupied,
		UnsupportedAlignment,
		MissingPlatformResourceSection,
		ResourceDirectoryOutsideExecutable,
		SectionOutsideExecutable,
		MissingPlatformManifest,
		ResourcesExceedPe32Plus,
	]

	format_pe_resource_error : PeResourceError -> Str
	format_pe_resource_error = |err| match err {
		UnsupportedResourceDirectory => "unsupported executable resource directory"
		InvalidResourceIdentifier => "invalid executable resource identifier"
		ResourceBytesOutsideDirectory => "resource bytes are outside the input resource directory"
		ExistingResourcesTooLarge => "existing resources exceed the supported size"
		ResourceCollision => "application resource collides with an existing resource"
		NoSpaceForResourceSection => "the linked PE has no space for an application resource section"
		UnsupportedDirectoriesOrCertificate => "the linked PE has unsupported data directories or a certificate"
		SectionHeaderAreaOccupied => "the linked PE section header area is occupied"
		UnsupportedAlignment => "the executable's alignment is unsupported"
		MissingPlatformResourceSection => "expected the platform's existing resource section"
		ResourceDirectoryOutsideExecutable => "resource directory is outside the executable"
		SectionOutsideExecutable => "a PE section extends outside the linked executable"
		MissingPlatformManifest => "expected the platform's Windows manifest"
		ResourcesExceedPe32Plus => "application resources exceed the size of a PE32+ image"
	}

	display_name_resource : Str -> Icon.ResourceType
	display_name_resource = |title|
		{ id: 10, names: [{ id: 501, languages: [{ id: 0, code_page: 65001, bytes: title.to_utf8() }] }] }

	asset_catalog_resource : AssetCatalog -> Icon.ResourceType
	asset_catalog_resource = |catalog| {
		lines = catalog.keys().sort_with(compare_name_text).map(|name| "${name}\t${catalog.get(name) ?? ""}")
		bytes = Str.join_with(["roc-windows-assets 1"].concat(lines), "\n").to_utf8()
		{ id: 10, names: [{ id: 502, languages: [{ id: 0, code_page: 65001, bytes }] }] }
	}

	execution_resource : Str -> Icon.ResourceType
	execution_resource = |marker|
		{ id: 10, names: [{ id: 504, languages: [{ id: 0, code_page: 0, bytes: marker.to_utf8() }] }] }

	pe_with_resources : List(U8), List(Icon.ResourceType) -> Try(List(U8), PeResourceError)
	pe_with_resources = |bytes, added| {
		pe = little_endian(bytes, 60, 4)
		header = pe + 24
		header_size = little_endian(bytes, pe + 20, 2)
		count = little_endian(bytes, pe + 6, 2)
		table = header + header_size
		new_header = table + 40 * count
		headers_end = little_endian(bytes, header + 60, 4)
		if bytes.take_first(2) != [77, 90] or bytes.sublist({ start: pe, len: 4 }) != [80, 69, 0, 0] or little_endian(bytes, header, 2) != 0x20b or count == 0 or count >= 96 or header_size < 152 or new_header + 40 > headers_end or headers_end > bytes.len() {
			return Err(NoSpaceForResourceSection)
		}
		if little_endian(bytes, header + 108, 4) < 5 or little_endian(bytes, header + 144, 8) != 0 {
			return Err(UnsupportedDirectoriesOrCertificate)
		}
		if bytes.sublist({ start: new_header, len: 40 }).any(|byte| byte != 0) {
			return Err(SectionHeaderAreaOccupied)
		}
		file_align = little_endian(bytes, header + 36, 4)
		mem_align = little_endian(bytes, header + 32, 4)
		if file_align < 512 or file_align > 65536 or mem_align < file_align or mem_align > 65536 {
			return Err(UnsupportedAlignment)
		}
		resource_rva = little_endian(bytes, header + 128, 4)
		resource_len = little_endian(bytes, header + 132, 4)
		if resource_rva == 0 or resource_len == 0 or resource_len > 4_194_304 {
			return Err(MissingPlatformResourceSection)
		}
		var $original = Err(ResourceDirectoryOutsideExecutable)
		var $memory_end = 0
		for index in (0.U64).until(count) {
			s = table + 40 * index
			rva = little_endian(bytes, s + 12, 4)
			memory_size = little_endian(bytes, s + 8, 4)
			raw_size = little_endian(bytes, s + 16, 4)
			raw_at = little_endian(bytes, s + 20, 4)
			if raw_size != 0 and (raw_at < headers_end or raw_at + raw_size > bytes.len()) {
				return Err(SectionOutsideExecutable)
			}
			$memory_end = $memory_end.max(rva + memory_size.max(raw_size))
			if resource_rva >= rva and resource_rva - rva + resource_len <= raw_size {
				$original = Ok(bytes.sublist({ start: raw_at + resource_rva - rva, len: resource_len }))
			}
		}
		original = pe_input_resources($original?, resource_rva)?
		if !original.any(|item| item.id == 24) {
			return Err(MissingPlatformManifest)
		}
		resources = merge_resources(original, added) ? |ResourceCollision| ResourceCollision
		rva = align_to($memory_end, mem_align)
		data = pack_resource_tree(resources, rva)
		raw_size = align_to(data.len(), file_align)
		raw_at = align_to(bytes.len(), file_align)
		image_size = align_to(rva + data.len(), mem_align)
		init_size = little_endian(bytes, header + 8, 4) + raw_size
		if image_size > 0xffffffff or raw_at + raw_size > 0xffffffff or init_size > 0xffffffff {
			return Err(ResourcesExceedPe32Plus)
		}
		entry = ".winres\u(0000)".to_utf8().concat(u32_bytes(data.len())).concat(u32_bytes(rva)).concat(u32_bytes(raw_size)).concat(u32_bytes(raw_at)).concat(List.repeat(0, 12)).concat(u32_bytes(0x40000040))
		updated = patch_bytes(bytes, pe + 6, u16_bytes(count + 1))
			|> patch_bytes(header + 8, u32_bytes(init_size))
			|> patch_bytes(header + 56, u32_bytes(image_size))
			|> patch_bytes(header + 64, [0, 0, 0, 0])
			|> patch_bytes(header + 128, u32_bytes(rva).concat(u32_bytes(data.len())))
			|> patch_bytes(new_header, entry)
		Ok(updated.concat(List.repeat(0, raw_at - bytes.len())).concat(data).concat(List.repeat(0, raw_size - data.len())))
	}

	little_endian : List(U8), U64, U64 -> U64
	little_endian = |bytes, start, len|
		bytes.sublist({ start, len }).fold({ number: 0, shift: 0 }, |acc, byte| { number: acc.number + byte.to_u64().shl_wrap(acc.shift), shift: acc.shift + 8 }).number

	ascii_lower : Str -> Str
	ascii_lower = |value|
		Str.from_utf8_lossy(value.to_utf8().map(|byte| if (byte >= 'A' and byte <= 'Z') byte + 32 else byte))

	compare_name_text : Str, Str -> [Before, Same, After]
	compare_name_text = |left, right| Build.compare_name(left.to_utf8(), right.to_utf8())

	compare_name : List(U8), List(U8) -> [Before, Same, After]
	compare_name = |a, b|
		match (a, b) {
			([], []) => Same
			([], _) => Before
			(_, []) => After
			([x, .. as xs], [y, .. as ys]) => if (x < y) Before else if (x > y) After else Build.compare_name(xs, ys)
		}

	components : Str -> List(Str)
	components = |path| {
		var $parts = []
		for part in path.replace_each("\\", "/").split_on("/") {
			if part == ".." {
				$parts = $parts.drop_last(1)
			} else if part != "." and part != "" {
				$parts = $parts.append(part)
			}
		}
		$parts
	}

	relative_to : Str, Str -> Try(Str, [DifferentDrive])
	relative_to = |base, file| {
		first = Build.components(base)
		second = Build.components(file)
		if first.first() != second.first() and (base.starts_with("\\") or file.starts_with("\\") or base.to_utf8().get(1) == Ok(':') or file.to_utf8().get(1) == Ok(':')) {
			return Err(DifferentDrive)
		}
		Ok(relative_parts(first, second))
	}
}

relative_parts : List(Str), List(Str) -> Str
relative_parts = |base, file|
	match (base, file) {
		([a, .. as rest], [b, .. as other]) if a == b => relative_parts(rest, other)
		_ => Str.join_with(base.map(|_| "..").concat(file), "/")
	}

u16_bytes : U64 -> List(U8)
u16_bytes = |value| [value.to_u8_wrap(), value.shr_wrap(8).to_u8_wrap()]

u32_bytes : U64 -> List(U8)
u32_bytes = |value| u16_bytes(value).concat(u16_bytes(value.shr_wrap(16)))

patch_bytes : List(U8), U64, List(U8) -> List(U8)
patch_bytes = |bytes, offset, value| bytes.take_first(offset).concat(value).concat(bytes.drop_first(offset + value.len()))

align_to : U64, U64 -> U64
align_to = |value, unit| ((value + unit - 1) // unit) * unit

resource_entries : List(U8), U64, Bool -> Try(List((U64, U64)), [UnsupportedResourceDirectory, InvalidResourceIdentifier])
resource_entries = |bytes, dir, subdirectory| {
	count = Build.little_endian(bytes, dir + 14, 2)
	if dir + 16 + 8 * count > bytes.len() or count == 0 or count > 256 or Build.little_endian(bytes, dir + 12, 2) != 0 {
		return Err(UnsupportedResourceDirectory)
	}
	var $entries = []
	var $previous = 0
	for index in (0.U64).until(count) {
		at = dir + 16 + 8 * index
		id = Build.little_endian(bytes, at, 4)
		offset = Build.little_endian(bytes, at + 4, 4)
		is_directory = offset >= 0x80000000
		if id > 65535 or (index > 0 and id <= $previous) or is_directory != subdirectory {
			return Err(InvalidResourceIdentifier)
		}
		$entries = $entries.append((id, offset.bitwise_and(0x7fffffff)))
		$previous = id
	}
	Ok($entries)
}

lift_resource_entry_err : [UnsupportedResourceDirectory, InvalidResourceIdentifier] -> Build.PeResourceError
lift_resource_entry_err = |err| match err {
	UnsupportedResourceDirectory => UnsupportedResourceDirectory
	InvalidResourceIdentifier => InvalidResourceIdentifier
}

pe_input_resources : List(U8), U64 -> Try(List(Icon.ResourceType), Build.PeResourceError)
pe_input_resources = |bytes, base| {
	types = resource_entries(bytes, 0, Bool.True) ? lift_resource_entry_err
	var $resources = []
	var $budget = 0
	for (kind, name_dir) in types {
		names = resource_entries(bytes, name_dir, Bool.True) ? lift_resource_entry_err
		var $names = []
		for (name, lang_dir) in names {
			langs = resource_entries(bytes, lang_dir, Bool.False) ? lift_resource_entry_err
			var $langs = []
			for (lang, info) in langs {
				rva = Build.little_endian(bytes, info, 4)
				size = Build.little_endian(bytes, info + 4, 4)
				if info + 16 > bytes.len() or rva < base or rva - base + size > bytes.len() {
					return Err(ResourceBytesOutsideDirectory)
				}
				$budget = $budget + 64 + size
				if $budget > 4_194_304 {
					return Err(ExistingResourcesTooLarge)
				}
				$langs = $langs.append({ id: lang, code_page: Build.little_endian(bytes, info + 8, 4), bytes: bytes.sublist({ start: rva - base, len: size }) })
			}
			$names = $names.append({ id: name, languages: $langs })
		}
		$resources = $resources.append({ id: kind, names: $names })
	}
	Ok($resources)
}

merge_resources : List(Icon.ResourceType), List(Icon.ResourceType) -> Try(List(Icon.ResourceType), [ResourceCollision])
merge_resources = |original, added| {
	var $resources = original
	for resource in added {
		match $resources.find_first(|kind| kind.id == resource.id) {
			Ok(existing) => {
				if resource.names.any(|entry| existing.names.any(|old| old.id == entry.id)) {
					return Err(ResourceCollision)
				}
				names = existing.names.concat(resource.names).sort_with(|a, b| if (a.id < b.id) Before else if (a.id > b.id) After else Same)
				$resources = $resources.map(|kind| if (kind.id == resource.id) { ..kind, names } else kind)
			}
			Err(_) => {
				$resources = $resources.append(resource)
			}
		}
	}
	Ok($resources.sort_with(|a, b| if (a.id < b.id) Before else if (a.id > b.id) After else Same))
}

resource_dir : U64 -> List(U8)
resource_dir = |count| List.repeat(0.U8, 14).concat(u16_bytes(count))

pack_resource_tree : List(Icon.ResourceType), U64 -> List(U8)
pack_resource_tree = |types, rva| {
	var $root = resource_dir(types.len())
	var $body = []
	dir_size = 16 + 8 * types.len()
	for kind in types {
		start = dir_size + $body.len()
		$root = $root.concat(u32_bytes(kind.id)).concat(u32_bytes(0x80000000 + start))
		$body = $body.concat(pack_names(kind.names, start, rva))
	}
	$root.concat($body)
}

pack_names : List(Icon.ResourceName), U64, U64 -> List(U8)
pack_names = |names, offset, rva| {
	var $head = resource_dir(names.len())
	var $body = []
	dir_size = 16 + 8 * names.len()
	for name in names {
		start = offset + dir_size + $body.len()
		$head = $head.concat(u32_bytes(name.id)).concat(u32_bytes(0x80000000 + start))
		$body = $body.concat(pack_languages(name.languages, start, rva))
	}
	$head.concat($body)
}

pack_languages : List(Icon.ResourceLanguage), U64, U64 -> List(U8)
pack_languages = |langs, offset, rva| {
	var $head = resource_dir(langs.len())
	var $records = []
	var $body = []
	dir_size = 16 + 8 * langs.len()
	data_start = offset + dir_size + 16 * langs.len()
	for lang in langs {
		$head = $head.concat(u32_bytes(lang.id)).concat(u32_bytes(offset + dir_size + $records.len()))
		record = u32_bytes(rva + data_start + $body.len()).concat(u32_bytes(lang.bytes.len())).concat(u32_bytes(lang.code_page)).concat([0, 0, 0, 0])
		$records = $records.concat(record)
		padding = align_to(lang.bytes.len(), 4) - lang.bytes.len()
		$body = $body.concat(lang.bytes).concat(List.repeat(0, padding))
	}
	$head.concat($records).concat($body)
}

expect Build.relative_to("/dev/demo/src", "/dev/platform/main.roc") == Ok("../../platform/main.roc")
expect Build.relative_to("C:\\dev\\demo\\src", "D:\\platform\\main.roc") == Err(DifferentDrive)
expect Build.relative_to("C:\\dev\\demo\\src", "C:\\dev\\platform\\main.roc") == Ok("../../platform/main.roc")
expect Icon.valid_asset_name("photo.jpg")
expect !Icon.valid_asset_name("AUX.jpg") and !Icon.valid_asset_name("some:file") and !Icon.valid_asset_name("dot.")
expect Build.parse_asset_catalog("{\"logo\":\"icons/logo.png\"}").map_ok(|catalog| catalog.keys()) == Ok(["logo"])
expect [
	"{\"Logo\":\"logo.png\"}",
	"{\"logo\":\"../logo.png\"}",
	"{\"logo\":\"icons/CON.png\"}",
	"{\"logo\":\"C:logo.png\"}",
	"{\"logo\":null}",
].all(|source| Build.parse_asset_catalog(source).is_err())
expect !Build.asset_header("png", 60, "not a PNG".to_utf8())
expect !Build.asset_header("cso", 32, "DXBC".to_utf8().concat(List.repeat(0, 28)))

pe_fixture : List(U8), Bool -> List(U8)
pe_fixture = |machine, signed| {
	dos = "MZ".to_utf8().concat(List.repeat(0, 58)).concat([64, 0, 0, 0])
	coff = [80, 69, 0, 0].concat(machine).concat(List.repeat(0, 14)).concat([152, 0, 2, 0])
	optional = [11, 2].concat(List.repeat(0, 62)).concat([1, 0, 0, 0, 3, 0]).concat(List.repeat(0, 38)).concat([5, 0, 0, 0])
	directories = List.repeat(0.U8, 32).concat(if (signed) [0, 0, 0, 0, 1, 0, 0, 0] else List.repeat(0, 8))
	dos.concat(coff).concat(optional).concat(directories)
}

expect {
	x64 = pe_fixture([0x64, 0x86], Bool.False)
	arm64 = pe_fixture([0x64, 0xaa], Bool.False)
	gui_x64 = Build.gui_executable(x64, "x64mingw") ?? []
	gui_arm64 = Build.gui_executable(arm64, "arm64mingw") ?? []
	Build.little_endian(gui_x64, 156, 2) == 2 and Build.little_endian(gui_arm64, 156, 2) == 2
		and Build.little_endian(gui_x64, 152, 4) == 0
		and Build.gui_executable(gui_x64, "x64mingw") == Ok(gui_x64)
		and x64.drop_first(158) == gui_x64.drop_first(158)
}

expect Build.gui_executable(pe_fixture([0x64, 0xaa], Bool.False), "x64mingw") == Err(BadExecutable("unexpected architecture"))
expect Build.gui_executable(pe_fixture([0x64, 0x86], Bool.True), "x64mingw") == Err(BadExecutable("refusing to modify a signed image"))
expect Build.gui_executable([], "x64mingw") == Err(BadExecutable("missing PE header"))

expect {
	table = 240
	text = ".text\u(0000)\u(0000)\u(0000)".to_utf8()
	debug = "/4\u(0000)\u(0000)\u(0000)\u(0000)\u(0000)\u(0000)".to_utf8()
	section = |name, rva, raw, flags| name.concat(u32_bytes(4)).concat(u32_bytes(rva)).concat(u32_bytes(512)).concat(u32_bytes(raw)).concat(List.repeat(0, 12)).concat(u32_bytes(flags))
	strings = ".debug_info\u(0000)".to_utf8()
	image = pe_fixture([0x64, 0x86], Bool.False)
		.concat(section(text, 4096, 512, 0x60000020))
		.concat(section(debug, 8192, 1024, 0x42000040))
		.concat(List.repeat(0, 192))
		.concat(List.repeat(0xcc, 512))
		.concat(List.repeat(0xdd, 512))
		.concat(List.repeat(0, 18))
		.concat(u32_bytes(4 + strings.len()))
		.concat(strings)
		|> patch_bytes(70, u16_bytes(2))
		|> patch_bytes(76, u32_bytes(1536).concat(u32_bytes(1)))
		|> patch_bytes(96, u32_bytes(512))
		|> patch_bytes(120, u32_bytes(4096).concat(u32_bytes(512)))
		|> patch_bytes(144, u32_bytes(12288).concat(u32_bytes(512)))
	stripped = Build.strip_link_metadata(image) ?? []
	stripped.len() == 1024
		and stripped.drop_first(512) == List.repeat(0xcc, 512)
		and Build.little_endian(stripped, 70, 2) == 1
		and Build.little_endian(stripped, 76, 8) == 0
		and Build.little_endian(stripped, 144, 4) == 8192
		and stripped.sublist({ start: table + 40, len: 40 }) == List.repeat(0, 40)
		and Build.strip_link_metadata(stripped) == Ok(stripped)
		and Build.strip_link_metadata(patch_bytes(image, 200, u32_bytes(8192).concat(u32_bytes(1)))) == Err(DirectoryReferencesDiscarded)
		and Build.strip_link_metadata(image.append(1)) == Err(TrailingDataAfterSymbols)
}

expect {
	base = 0x3000
	manifest = { id: 24, names: [{ id: 1, languages: [{ id: 1033, code_page: 65001, bytes: "<manifest/>".to_utf8() }] }] }
	ico = { directory: [16, 16, 0, 0, 1, 0, 32, 0, 2, 0, 0, 0], bytes: [1, 2] }
	tables = Icon.icon_resource_types([ico]).append(manifest)
	pe_input_resources(pack_resource_tree(tables, base), base) == Ok(tables)
}

expect {
	old = { id: 10, names: [{ id: 1, languages: [{ id: 0, code_page: 0, bytes: [1, 2, 3] }] }] }
	title = Build.display_name_resource("Media Player")
	match merge_resources([old], [title]) {
		Ok(resources) => pe_input_resources(pack_resource_tree(resources, 4096), 4096) == Ok([{ id: 10, names: old.names.concat(title.names) }])
		Err(_) => Bool.False
	}
}

expect merge_resources([Build.display_name_resource("One")], [Build.display_name_resource("Two")]).is_err()

expect {
	mk_header = |ver, coord, lods, flags, idx_len, res|
		"RGEO".to_utf8()
			.concat([ver, coord, lods, flags])
			.concat(List.repeat(0.U8, 44))
			.concat([idx_len, 0, 0, 0, res, 0, 0, 0])
	valid_no_idx = mk_header(1, 0, 1, 0, 0, 0)
	valid_with_idx = mk_header(1, 1, 4, 1, 16, 0)
	bad_ver = mk_header(2, 0, 1, 0, 0, 0)
	bad_coord = mk_header(1, 2, 1, 0, 0, 0)
	bad_lods_0 = mk_header(1, 0, 0, 0, 0, 0)
	bad_lods_9 = mk_header(1, 0, 9, 0, 0, 0)
	bad_flags = mk_header(1, 0, 1, 2, 0, 0)
	bad_idx_mismatch = mk_header(1, 0, 1, 1, 0, 0)
	bad_reserved = mk_header(1, 0, 1, 0, 0, 1)
	Build.rgeo_header_valid(72, valid_no_idx)
		and Build.rgeo_header_valid(128, valid_with_idx)
		and !Build.rgeo_header_valid(71, valid_no_idx)
		and !Build.rgeo_header_valid(72, bad_ver)
		and !Build.rgeo_header_valid(72, bad_coord)
		and !Build.rgeo_header_valid(72, bad_lods_0)
		and !Build.rgeo_header_valid(72, bad_lods_9)
		and !Build.rgeo_header_valid(72, bad_flags)
		and !Build.rgeo_header_valid(72, bad_idx_mismatch)
		and !Build.rgeo_header_valid(72, bad_reserved)
		and Build.asset_header("rgeo", 72, valid_no_idx)
}
