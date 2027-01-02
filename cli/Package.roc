import cli.Env
import cli.Path
import cli.Stdout
import zip.Zip
import App
import Build
import Command
import Meta
import Msi
import Variant
import VariantFiles

## Build a Windows app and create an MSI installer or portable ZIP in `dist/`.
Package := [].{

	dist : Str
	dist = "dist"

	run! : Command.PackageOptions, VariantFiles.Selection => Try(Str, _)
	run! = |options, selection| {
		settings = App.metadata!()?
		metadata = Meta.merge_metadata({ id: options.fields.id, version: options.fields.version, publisher: options.fields.publisher }, settings.installer)
		match selection {
			Selected({ name, .. }) if Variant.development_variant(name) => return Err(PackageDevelopmentVariant(name))
			_ => {}
		}
		built = App.build_with_metadata!(options.target, settings, Shipping(options.profile), options.override, selection)?
		extension = if (options.format == Msi) "msi" else "zip"
		App.ensure_dir!(Package.dist)?
		output = "${Package.dist}/${built.name}-${built.target}.${extension}"
		path = Path.utf8(output)
		if Path.exists!(path)? and !Path.is_file!(path)? {
			return Err(InvalidOutput(output))
		}
		stage = Env.create_temp_dir_in!(Path.utf8(Package.dist), ".windows-")?
		file = stage.join("candidate.${extension}")
		saved = match write_package!(built, options.format, metadata, settings.display_name, settings.aumid, stage, file) {
			Ok({}) => Path.rename!(file, path)
			Err(problem) => Err(problem)
		}
		Path.delete_all!(stage) ?? {}
		saved?
		Stdout.line!("Packaged ${output}")?
		Ok(output)
	}
}

write_package! = |built, format, metadata, display_name, aumid, stage, file| {
	if format == Msi {
		Msi.write!(built, metadata, display_name, aumid, stage, file)
	} else {
		Path.write_bytes!(file, zip_bytes!(built)?)
	}
}

zip_bytes! = |built| {
	name = "${built.name}.exe"
	binary = { path: name, source: Path.utf8("${built.dir}/${name}"), directory: Bool.False }
	asset_dir = Path.utf8("${built.dir}/assets")
	files = if (Path.is_dir!(asset_dir)?) App.assets!(asset_dir, "assets")? else []
	stamp = Zip.dos_time(315532800)
	var $payload = files.append(binary)
	for notice in ["LICENSE", "THIRD_PARTY_LICENSES.md"] {
		source = Path.utf8("${built.dir}/${notice}")
		if Path.is_file!(source)? {
			$payload = $payload.append({ path: notice, source, directory: Bool.False })
		}
	}
	sorted = $payload.sort_with(|a, b| Build.compare_name(a.path.to_utf8(), b.path.to_utf8()))
	var $items = []
	for item in sorted {
		entry = if item.directory {
			Directory({ path: "${item.path}/", modified: stamp, mode: Unix(0o755) })
		} else {
			File({ path: item.path, content: Path.read_bytes!(item.source)?, modified: stamp, mode: Unix(0o644) })
		}
		$items = $items.append(entry)
	}
	Zip.create_items($items, Balanced).map_err(|err| ArchiveFailed(Str.inspect(err)))
}
