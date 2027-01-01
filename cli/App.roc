import cli.Cmd
import cli.Env
import cli.File
import cli.OsStr
import cli.Path
import cli.Stdout
import cli.Stderr
import cli.System
import Build
import BuildProfile
import Command
import Dev
import Icon
import Meta
import Observing
import PlatformOverride
import VariantFiles

## Windows app build, launch, asset validation, dev reload, and RGEO inspection.
App := [].{

	work : Str
	work = "build"

	ExecProfile : [Shipping(BuildProfile.Profile), Development, ScenarioRunner(BuildProfile.Profile)]

	Asset : { path : Str, source : Path.Path, directory : Bool }

	entry! : () => Try(Str, _)
	entry! = || {
		if Path.is_file!(Path.utf8("src/main.roc"))? {
			Ok("src/main.roc")
		} else if Path.is_file!(Path.utf8("main.roc"))? {
			Ok("main.roc")
		} else {
			Err(MissingEntry)
		}
	}

	windows_target! : () => Str
	windows_target! = || {
		target = System.target!()
		match (target.os(), target.arch()) {
			(Windows(_), X64) => "x64mingw"
			(Windows(_), Arm64) => "arm64mingw"
			_ => ""
		}
	}

	metadata! : () => Try(Meta.AppMetadata, _)
	metadata! = || {
		path = Path.utf8(Meta.file)
		if Path.exists!(path)? {
			source = Path.read_utf8!(path)?
			Meta.parse_metadata(source).map_err(|problem| InvalidManifest(Meta.format_metadata_error(problem)))
		} else {
			Ok(Meta.empty_app_metadata)
		}
	}

	ensure_dir! : Str => Try({}, _)
	ensure_dir! = |dir| {
		path = Path.utf8(dir)
		if Path.exists!(path)? {
			if (Path.is_dir!(path)?) Ok({}) else Err(ExpectedDirectory(dir))
		} else {
			Path.create_all!(path)
		}
	}

	replacement_args! : Str, PlatformOverride.Choice => Try(List(Str), _)
	replacement_args! = |entry, override|
		match override {
			DefaultPlatform => {
				bundle = env!("ROC_WINDOWS_PLATFORM_BUNDLE")
				source = env!("ROC_WINDOWS_PLATFORM_SOURCE")
				Ok(if (bundle.is_empty() or source.is_empty()) [] else ["--replace-dep", source, bundle])
			}
			ReplacePlatform(replacement) => {
				path = Path.utf8(entry)
				header = Path.read_utf8!(path)?
				declared = PlatformOverride.source(header)?
				old = if PlatformOverride.is_url(declared) {
					declared
				} else {
					parent = Path.parent(path) ? |_| NoPlatformInHeader
					absolute = Path.absolute!(parent.join(declared))?
					PlatformOverride.lexical_path(absolute.display(), path_style(absolute))
				}
				new = if (PlatformOverride.is_url(replacement)) replacement else Path.absolute!(Path.utf8(replacement))?.display()
				Ok(["--replace-dep", old, new])
			}
		}

	roc_compiler! : () => Try(Str, _)
	roc_compiler! = || {
		override = env!("ROC_WINDOWS_ROC")
		compiler = if (override.is_empty()) "roc" else override
		if !Cmd.check_available!(compiler) {
			Err(CompilerMissing(compiler))
		} else {
			Ok(compiler)
		}
	}

	roc! : List(Str), Str, List(Str), VariantFiles.Selection => Try({}, _)
	roc! = |args, step, replacements, selection| {
		compiler = App.roc_compiler!()?
		VariantFiles.verify!(selection)?
		outcome = Cmd.new(OsStr.from_str(compiler)).args(args.concat(replacements).map(OsStr.from_str)).inherit_stdio().run!()?
		VariantFiles.verify!(selection)?
		if outcome.status == Exited(0) or (outcome.status == Exited(2) and env!("ROC_WINDOWS_STRICT") != "1") {
			Ok({})
		} else {
			Err(ChildFailed(step, Str.inspect(outcome.status)))
		}
	}

	build! : Command.Built, VariantFiles.Selection => Try({ dir : Str, name : Str, target : Str }, _)
	build! = |{ fields, target, profile, override, .. }, selection| {
		settings = App.metadata!()?
		merged = { ..settings, installer: Meta.merge_metadata(fields, settings.installer) }
		App.build_with_metadata!(target, merged, Shipping(profile), override, selection)
	}

	build_with_metadata! : Str, Meta.AppMetadata, ExecProfile, PlatformOverride.Choice, VariantFiles.Selection => Try({ dir : Str, name : Str, target : Str }, _)
	build_with_metadata! = |requested, settings, profile, override, selection| {
		own = App.windows_target!()
		target = if (!requested.is_empty()) requested else if (own.is_empty()) "x64mingw" else own
		parent = match profile {
			ScenarioRunner(_) => "build/spec-executables"
			Shipping(_) | Development => "build"
		}
		build_in!(target, settings, profile, override, selection, parent)
	}

	run! : Command.Built, VariantFiles.Selection, Observing.Observing => Try({}, _)
	run! = |chosen, selection, observing| {
		own = App.windows_target!()
		if (own.is_empty()) return Err(RunRequiresWindows)
		built = App.build!(chosen, selection)?
		resolved = match observing {
			Recorded({ to: At(path), .. } as settings) =>
				Recorded({ ..settings, to: At(Path.absolute!(Path.utf8(path))?.display()) })
			other => other
		}
		observe_val = match Observing.host_variable(resolved) {
			Set(v) => v
			Cleared => ""
		}
		Stdout.line!("Running ${built.dir}/${built.name}.exe. Close the window to return here.")?
		status = launch!(built, observe_val)?
		if status == Exited(0) {
			Ok({})
		} else {
			Err(ChildFailed("run", Str.inspect(status)))
		}
	}

	dev! : Command.Developed, VariantFiles.Selection => Try({}, _)
	dev! = |{ target: requested, override, observing, .. }, selection| {
		own = App.windows_target!()
		if (own.is_empty()) return Err(DevRequiresWindows)
		target = if (requested.is_empty()) own else requested
		resolved = match observing {
			Recorded({ to: At(path), .. } as settings) =>
				Recorded({ ..settings, to: At(Path.absolute!(Path.utf8(path))?.display()) })
			other => other
		}
		observe_val = match Observing.host_variable(resolved) {
			Set(v) => v
			Cleared => ""
		}
		App.ensure_dir!("build/dev")?
		session = Env.create_temp_dir_in!(Path.utf8("build/dev"), ".windows-")?
		outcome = dev_session!(target, override, selection, session.display(), observe_val)
		match outcome {
			Err(BuildRecovery(_)) => {}
			_ => Path.delete_all!(session) ?? {}
		}
		outcome
	}

	validate_app_inputs! : () => Try({}, _)
	validate_app_inputs! = || {
		catalog = App.asset_catalog!()?
		entries = App.collect_assets!("assets", catalog)?
		for entry in entries {
			if !entry.directory {
				validate_asset_file!(entry.source, entry.path)?
			}
		}
		settings = App.metadata!()?
		match settings.icon {
			Ok(icon) => {
				_ = read_icon!(".", catalog.get(icon) ?? icon)?
			}
			Err(Missing) => {}
		}
		Ok({})
	}

	asset_catalog! : () => Try(Build.AssetCatalog, _)
	asset_catalog! = || {
		path = Path.utf8(Build.asset_manifest)
		if (!Path.exists!(path)?) return Ok(Dict.empty())
		source = Path.read_utf8!(path)?
		Build.parse_asset_catalog(source).map_err(|detail| InvalidAssetCatalog(Build.format_asset_catalog_error(detail)))
	}

	collect_assets! : Str, Build.AssetCatalog => Try(List(Asset), _)
	collect_assets! = |root, catalog| {
		folder = Path.utf8(root)
		entries = if (Path.exists!(folder)?) App.assets!(folder, "assets")? else []
		for name in catalog.keys() {
			relative = catalog.get(name) ?? ""
			if !entries.any(|entry| !entry.directory and entry.path == "assets/${relative}") {
				return Err(InvalidAssetCatalog("${name} requires assets/${relative}"))
			}
		}
		Ok(entries)
	}

	assets! : Path.Path, Str => Try(List(Asset), _)
	assets! = |source, relative| {
		if Path.type!(source)? != IsDir {
			return Err(ExpectedDirectory(source.display()))
		}
		var $entries = [{ path: relative, source, directory: Bool.True }]
		var $names = Set.empty()
		for entry in Path.list!(source)? {
			part = Path.filename(entry)?.to_str().map_err(|_| InvalidAsset(entry.display()))?
			if !Icon.valid_asset_name(part) {
				return Err(InvalidAsset(entry.display()))
			}
			path = "${relative}/${part}"
			folded = Build.ascii_lower(part)
			if $names.contains(folded) {
				return Err(InvalidAssetData(path, "name collides with another Windows asset"))
			}
			$names = $names.insert(folded)
			match Path.type!(entry)? {
				IsDir => {
					$entries = $entries.concat(App.assets!(entry, path)?)
				}
				IsFile => {
					$entries = $entries.append({ path, source: entry, directory: Bool.False })
				}
				_ => return Err(InvalidAsset(entry.display()))
			}
		}
		Ok($entries)
	}

	observe_path : Str, U64 -> Str
	observe_path = |observe, launch|
		if observe == "" or observe == "1" or launch < 2 {
			observe
		} else {
			match observe.split_first("to=") {
				Ok({ before, after }) => {
					at = if (after.ends_with(".db")) "${after.drop_suffix(".db")}-${launch.to_str()}.db" else "${after}-${launch.to_str()}"
					"${before}to=${at}"
				}
				Err(_) =>
					if (observe.ends_with(".db")) "${observe.drop_suffix(".db")}-${launch.to_str()}.db" else observe
			}
		}

	rgeo_info! : Str => Try({}, _)
	rgeo_info! = |raw_path| {
		path = Path.utf8(raw_path)
		reader = File.open_reader!(path)?
		size = reader.seek!(End(0)) ? |error| InvalidAssetData(raw_path, Str.inspect(error))
		if size > 33_554_432 {
			return Err(InvalidAssetData(raw_path, "exceeds the 33554432 byte limit for .rgeo"))
		}
		_ = reader.seek!(Start(0)) ? |error| InvalidAssetData(raw_path, Str.inspect(error))
		bytes = reader.read_exactly!(size.min(60)) ? |error| InvalidAssetData(raw_path, Str.inspect(error))
		if !Build.rgeo_header_valid(size, bytes) {
			return Err(InvalidAssetData(raw_path, "does not have a valid RGEO v1 header"))
		}
		coord_kind = bytes.get(5) ?? 0
		coord_label = if (coord_kind == 0) "raw-f32" else "zigzag-varint"
		lod_count = (bytes.get(6) ?? 0).to_u64()
		feature_count = Build.little_endian(bytes, 40, 4)
		verb_count = Build.little_endian(bytes, 44, 4)
		vertex_count = Build.little_endian(bytes, 48, 4)
		index_len = Build.little_endian(bytes, 52, 4)
		Stdout.line!("RGEO v1: ${raw_path}")?
		Stdout.line!("  size: ${size.to_str()} bytes")?
		Stdout.line!("  coord_kind: ${coord_label} (${coord_kind.to_str()})")?
		Stdout.line!("  features: ${feature_count.to_str()}")?
		Stdout.line!("  verbs: ${verb_count.to_str()}")?
		Stdout.line!("  vertices: ${vertex_count.to_str()}")?
		Stdout.line!("  index: ${if (index_len > 0) "embedded (${index_len.to_str()} bytes)" else "none"}")?
		Stdout.line!("  lods: ${lod_count.to_str()}")?
		var $level = 0.U64
		while $level < lod_count {
			at = 60 + $level * 12
			if at + 12 <= size {
				thresh_bits = Build.little_endian(bytes, at, 4).to_u32_wrap()
				thresh = F32.from_bits(thresh_bits)
				start = Build.little_endian(bytes, at + 4, 4)
				len = Build.little_endian(bytes, at + 8, 4)
				Stdout.line!("    lod ${$level.to_str()}: max_world_per_px=${thresh.to_str()} start=${start.to_str()} count=${len.to_str()}")?
			}
			$level = $level + 1
		}
		table_start = 60 + lod_count * 12
		if feature_count > 0 and table_start + feature_count * 32 <= size {
			var $min_x = F32.highest
			var $min_y = F32.highest
			var $max_x = F32.lowest
			var $max_y = F32.lowest
			var $idx = 0.U64
			while $idx < feature_count {
				fat = table_start + $idx * 32
				fx0 = F32.from_bits(Build.little_endian(bytes, fat + 16, 4).to_u32_wrap())
				fy0 = F32.from_bits(Build.little_endian(bytes, fat + 20, 4).to_u32_wrap())
				fx1 = F32.from_bits(Build.little_endian(bytes, fat + 24, 4).to_u32_wrap())
				fy1 = F32.from_bits(Build.little_endian(bytes, fat + 28, 4).to_u32_wrap())
				$min_x = $min_x.min(fx0)
				$min_y = $min_y.min(fy0)
				$max_x = $max_x.max(fx1)
				$max_y = $max_y.max(fy1)
				$idx = $idx + 1
			}
			Stdout.line!("  bounds: x=${$min_x.to_str()} y=${$min_y.to_str()} w=${($max_x - $min_x).to_str()} h=${($max_y - $min_y).to_str()}")?
		} else {
			Stdout.line!("  bounds: empty")?
		}
		Ok({})
	}
}

path_style : Path.Path -> PlatformOverride.PathStyle
path_style = |path| match Path.to_raw(path) {
	WindowsU16s(_) => Windows
	_ => Posix
}

env! : Str => Str
env! = |name| Env.var!(OsStr.from_str(name)).map_ok(OsStr.display) ?? ""

compiler_flags : App.ExecProfile -> List(Str)
compiler_flags = |profile| match profile {
	Shipping(p) | ScenarioRunner(p) => BuildProfile.flags(p)
	Development => BuildProfile.flags(Dev)
}

build_in! : Str, Meta.AppMetadata, App.ExecProfile, PlatformOverride.Choice, VariantFiles.Selection, Str => Try({ dir : Str, name : Str, target : Str }, _)
build_in! = |target, settings, profile, override, selection, parent| {
	entry = App.entry!()?
	replacements = App.replacement_args!(entry, override)?
	dir = "${parent}/${target}"
	name = Meta.app_name(Env.cwd!()?.display())
	App.ensure_dir!(parent)?
	stage = Env.create_temp_dir_in!(Path.utf8(parent), ".windows-")?.display()
	outcome = stage_build!(entry, name, target, stage, dir, settings, profile, replacements, selection)
	match outcome {
		Err(BuildRecovery(_)) => {}
		_ => Path.delete_all!(Path.utf8(stage)) ?? {}
	}
	outcome?
	Stdout.line!("Built ${dir}/${name}.exe")?
	Ok({ dir, name, target })
}

stage_build! : Str, Str, Str, Str, Str, Meta.AppMetadata, App.ExecProfile, List(Str), VariantFiles.Selection => Try({}, _)
stage_build! = |entry, name, target, stage, dir, settings, profile, replacements, selection| {
	fresh = "${stage}/candidate"
	backup = "${stage}/previous"
	App.ensure_dir!(fresh)?
	catalog = App.asset_catalog!()?
	assets = App.collect_assets!("assets", catalog)?
	copy_assets!(assets, fresh)?
	icon_resources = match settings.icon {
		Err(Missing) => []
		Ok(asset) => Icon.icon_resource_types(read_icon!(fresh, catalog.get(asset) ?? asset)?)
	}
	program = "${fresh}/${name}.exe"
	App.roc!(["build", entry, "--target=${target}"].concat(compiler_flags(profile)).append("--output=${program}"), "build", replacements, selection)?
	image = Path.utf8(program)
	if !Path.is_file!(image)? {
		return Err(MissingExecutable(program))
	}
	linked = Build.gui_executable(Path.read_bytes!(image)?, target)?
	binary = match profile {
		Shipping(_) => Build.strip_link_metadata(linked) ? |detail| BadExecutable(Build.format_pe_strip_error(detail))
		_ => linked
	}
	app_resources = match settings.display_name {
		Err(Missing) => icon_resources
		Ok(title) => icon_resources.append(Build.display_name_resource(title))
	}
	asset_resources = if (catalog.keys().is_empty()) app_resources else app_resources.append(Build.asset_catalog_resource(catalog))
	resources = match profile {
		ScenarioRunner(_) => asset_resources.append(Build.execution_resource("roc-windows-scenario-1"))
		Development => asset_resources.append(Build.execution_resource("roc-windows-development-1"))
		Shipping(_) => asset_resources
	}
	updated = if resources.is_empty() {
		binary
	} else {
		Build.pe_with_resources(binary, resources) ? |detail| BadExecutable(Build.format_pe_resource_error(detail))
	}
	Path.write_bytes!(image, updated)?
	for notice in ["LICENSE", "THIRD_PARTY_LICENSES.md"] {
		path = Path.utf8(notice)
		if Path.exists!(path)? {
			if (!Path.is_file!(path)?) return Err(InvalidAsset(notice))
			Path.copy!(path, Path.utf8("${fresh}/${notice}"))?
		}
	}
	if Path.exists!(Path.utf8(dir))? {
		if !Path.is_dir!(Path.utf8(dir))? {
			return Err(ExpectedDirectory(dir))
		}
		Path.rename!(Path.utf8(dir), Path.utf8(backup))?
		match Path.rename!(Path.utf8(fresh), Path.utf8(dir)) {
			Ok({}) => Ok({})
			Err(problem) => {
				match Path.rename!(Path.utf8(backup), Path.utf8(dir)) {
					Ok({}) => Err(problem)
					Err(_) => Err(BuildRecovery(backup))
				}
			}
		}
	} else {
		Path.rename!(Path.utf8(fresh), Path.utf8(dir))
	}
}

copy_assets! : List(App.Asset), Str => Try({}, _)
copy_assets! = |entries, destination| {
	for asset in entries {
		next = "${destination}/${asset.path}"
		if asset.directory {
			App.ensure_dir!(next)?
		} else {
			Path.copy!(asset.source, Path.utf8(next))?
			validate_asset_file!(Path.utf8(next), asset.path)?
		}
	}
	Ok({})
}

validate_asset_file! : Path.Path, Str => Try({}, _)
validate_asset_file! = |path, name| {
	extension = name.split_on(".").last().map_ok(Build.ascii_lower) ?? ""
	limit = match extension {
		"cso" => 1_048_576
		"ico" => 2_097_152
		"ttf" => 16_777_216
		"png" | "bmp" | "jpg" | "jpeg" => 33_554_432
		"rgeo" => 33_554_432
		_ => return Ok({})
	}
	reader = File.open_reader!(path)?
	size = reader.seek!(End(0)) ? |error| InvalidAssetData(name, Str.inspect(error))
	if (size > limit) return Err(InvalidAssetData(name, "exceeds the ${limit.to_str()} byte limit for .${extension}"))
	_ = reader.seek!(Start(0)) ? |error| InvalidAssetData(name, Str.inspect(error))
	header = reader.read_exactly!(size.min(60)) ? |error| InvalidAssetData(name, Str.inspect(error))
	if (!Build.asset_header(extension, size, header)) return Err(InvalidAssetData(name, "does not have a supported .${extension} header"))
	Ok({})
}

read_icon! : Str, Str => Try(List(Icon.IconFrame), _)
read_icon! = |root, asset| {
	name = Icon.icon_path(asset) ? |detail| InvalidIcon(asset, Icon.format_icon_path_error(detail))
	path = Path.utf8(root).join(name)
	if (!Path.is_file!(path)?) return Err(InvalidIcon(name, "file is missing"))
	Icon.icon_frames(Path.read_bytes!(path)?).map_err(|detail| InvalidIcon(name, Icon.format_icon_frame_error(detail)))
}

launch! : { dir : Str, name : Str, target : Str }, Str => Try(Cmd.ExitStatus, _)
launch! = |{ dir, name, .. }, observe| {
	program = Path.absolute!(Path.utf8("${dir}/${name}.exe"))?
	chosen = env!("ROC_HOST_BUDGET_SENTRY")
	sentry = if (chosen.is_empty()) "1" else chosen
	base = Cmd.new(program.to_os_str()).cwd(Path.utf8(dir)).env("ROC_HOST_BUDGET_SENTRY", OsStr.from_str(sentry))
	recording = if (observe == "1" and !env!("ROC_HOST_OBSERVE").is_empty()) "" else observe
	cmd = if (recording.is_empty()) base else base.env("ROC_HOST_OBSERVE", OsStr.from_str(recording))
	ran = cmd.inherit_stdio().run!()?
	Ok(ran.status)
}

dev_session! : Str, PlatformOverride.Choice, VariantFiles.Selection, Str, Str => Try({}, _)
dev_session! = |target, override, selection, parent, observe| {
	var $built = dev_build!(target, override, selection, parent)?
	Stdout.line!("Press Ctrl+R in the app to rebuild and relaunch. Close the app to finish.")?
	var $launches = 0.U64
	while Bool.True {
		$launches = $launches + 1
		status = launch!($built, App.observe_path(observe, $launches))?
		action = match status {
			Exited(code) => Dev.step({ outcome: Exited(code), prior: HasPriorBuild })
			Signaled(sig) => Dev.step({ outcome: Signaled(sig), prior: HasPriorBuild })
		}
		match action {
			StopWith(0) => return Ok({})
			StopWith(code) => return Err(ChildFailed("dev", "Exited(${code.to_str()})"))
			BuildAndRelaunch | BuildAndRun => {
				match dev_build!(target, override, selection, parent) {
					Ok(next) => {
						$built = next
					}
					Err(BuildRecovery(path)) => return Err(BuildRecovery(path))
					Err(problem) => {
						Stderr.line!("windows: ${Str.inspect(problem)}. Reopening the last successful build.")?
						{}
					}
				}
			}
			RelaunchPrior => {}
		}
	}
}

dev_build! : Str, PlatformOverride.Choice, VariantFiles.Selection, Str => Try({ dir : Str, name : Str, target : Str }, _)
dev_build! = |target, override, selection, parent| {
	settings = App.metadata!()?
	build_in!(target, settings, Development, override, selection, parent)
}

expect App.observe_path("build/cap.db", 1) == "build/cap.db"
expect App.observe_path("build/cap.db", 3) == "build/cap-3.db"
expect App.observe_path("full,to=build/cap.db", 3) == "full,to=build/cap-3.db"
expect App.observe_path("1", 3) == "1"
