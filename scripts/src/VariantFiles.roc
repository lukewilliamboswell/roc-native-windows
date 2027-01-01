import cli.Path
import cli.Random
import cli.Stderr
import Build
import Variant

## Publish a complete config/selected tree and identify the publishing build.
VariantFiles := [].{

	Selection : [NoSelection, Selected({ root : Str, name : Str, stamp : Str, nonce : Str })]

	select! : Variant.CommandKind, Variant.Option => Try(Selection, _)
	select! = |command, option| VariantFiles.select_in!(".", command, option)

	select_in! : Str, Variant.CommandKind, Variant.Option => Try(Selection, _)
	select_in! = |dir, command, option| match select_at!(dir, command, option) {
		Ok(selection) => Ok(selection)
		Err(PathErr(error, path)) => Err(VariantIo("could not use ${path.display()}: ${error.to_str()}"))
		Err(CopyErr({ source, destination, error, .. })) => Err(VariantIo("could not copy ${source.display()} to ${destination.display()}: ${error.to_str()}"))
		Err(RandomErr(error)) => Err(VariantIo("could not obtain a selection nonce: ${error.to_str()}"))
		Err(other) => Err(other)
	}

	verify! : Selection => Try({}, [VariantReplaced(Str)])
	verify! = |selection| match selection {
		NoSelection => Ok({})
		Selected({ root, name, stamp, .. }) =>
			if (read_stamp!(Path.utf8(root)) == Ok(stamp)) Ok({}) else Err(VariantReplaced(name))
	}
}

stamp_file = ".windows-variant"

legacy_stamp_file = ".variant"

select_at! : Str, Variant.CommandKind, Variant.Option => Try(VariantFiles.Selection, _)
select_at! = |dir, command, option| {
	config = Path.utf8("${dir}/config")
	listed = match Path.type!(config) {
		Err(PathErr(NotFound, _)) if option == DefaultVariant => return Ok(NoSelection)
		Err(PathErr(NotFound, _)) => []
		Err(problem) => return Err(problem)
		Ok(IsDir) => Path.list!(config)?
		Ok(_) => return Err(UnsafeVariantFile("config"))
	}
	var $available = []
	for entry in listed {
		match Path.filename(entry).map_ok(Path.to_str) {
			Ok(Ok(name)) if Variant.VariantName.from_str(name).is_ok() and Path.is_dir!(entry)? => {
				$available = $available.append(name)
			}
			_ => {}
		}
	}
	available = $available.sort_with(Build.compare_name_text)
	requested = match option {
		DefaultVariant if available.is_empty() => return Err(UnknownVariant({ name: "release", available }))
		DefaultVariant => DefaultVariant
		ConfigName(name) => Named(Variant.VariantName.from_str(name) ? |_| InvalidVariant({ name, available }))
	}
	variant = match Variant.choose(command, requested, available)? {
		NoConfig => return Ok(NoSelection)
		Chosen(name) => name
	}
	name = variant.to_str()
	source = config.join(name)
	located = Path.canonicalize!(source)?
	if !Path.is_dir!(source)? or Path.parent(located) != Ok(Path.canonicalize!(config)?) {
		return Err(UnsafeVariantFile("config/${name}"))
	}
	files = inventory!(located, source, "")?
	plan = match Variant.plan({ command, requested, available, files })? {
		NoConfig => return Ok(NoSelection)
		Selected(chosen) => chosen
	}
	nonce = Random.seed_u64!()?.to_str()
	stamp = "${plan.stamp}${nonce}"
	temp = config.join(".selected.tmp-${nonce}")
	Path.create_dir!(temp)?
	outcome = stage_and_publish!(dir, config, located, temp, plan.files, stamp)
	if Path.is_dir!(temp) ?? Bool.False {
		_ = Path.delete_all!(temp)
	}
	outcome?
	Stderr.line!("Using config ${name}")?
	Ok(Selected({ root: "${dir}/config/selected", name, stamp, nonce }))
}

inventory! : Path.Path, Path.Path, Str => Try(List(Str), _)
inventory! = |root, dir, rel| {
	var $files = []
	entries = Path.list!(dir)?.sort_with(|a, b| Build.compare_name_text(a.display(), b.display()))
	for entry in entries {
		leaf = Path.filename(entry).map_ok(Path.to_str) ? |_| UnsafeVariantFile(entry.display())
		name = leaf ? |_| UnsafeVariantFile(entry.display())
		if name != ".DS_Store" {
			file = if (rel.is_empty()) name else "${rel}/${name}"
			match Path.type!(entry)? {
				IsDir => {
					$files = $files.concat(inventory!(root, entry, file)?)
				}
				IsFile => {
					$files = $files.append(file)
				}
				IsSymLink => {
					_ = local_file!(root, entry)?
					$files = $files.append(file)
				}
				IsOther => return Err(UnsafeVariantFile(entry.display()))
			}
		}
	}
	Ok($files)
}

local_file! : Path.Path, Path.Path => Try(Path.Path, _)
local_file! = |root, entry| {
	target = Path.canonicalize!(entry) ? |_| UnsafeVariantFile(entry.display())
	ancestors : List(Path.Path)
	ancestors = target.ancestors().collect()
	if !Variant.contained_by(root, ancestors.drop_first(1)) or !Path.is_file!(target)? {
		return Err(UnsafeVariantFile(entry.display()))
	}
	Ok(target)
}

stage_and_publish! = |dir, config, root, temp, files, stamp| {
	for { source, destination } in files {
		to = temp.join(destination.drop_prefix("config/selected/"))
		parent = Path.parent(to) ? |_| UnsafeVariantFile(destination)
		Path.create_all!(parent)?
		from = local_file!(root, Path.utf8("${dir}/${source}"))?
		Path.copy!(from, to)?
	}
	Path.write_utf8!(temp.join(stamp_file), stamp)?
	lock = config.join(".selected.lock")
	match Path.create_dir!(lock) {
		Err(PathErr(AlreadyExists, _)) => return Err(VariantBusy)
		Err(problem) => return Err(problem)
		Ok({}) => {}
	}
	outcome = replace!(config.join("selected"), temp, lock.join("previous"))
	unlocked = Path.delete_empty!(lock)
	outcome?
	unlocked
}

replace! : Path.Path, Path.Path, Path.Path => Try({}, _)
replace! = |selected, temp, backup| {
	present = Path.exists!(selected)?
	if present {
		check_managed!(selected)?
		Path.rename!(selected, backup)?
	}
	match Path.rename!(temp, selected) {
		Ok({}) => {
			if present {
				Path.delete_all!(backup)?
			}
			Ok({})
		}
		Err(problem) => {
			if present and Path.rename!(backup, selected).is_err() {
				return Err(VariantRestoreFailed)
			}
			Err(problem)
		}
	}
}

check_managed! : Path.Path => Try({}, _)
check_managed! = |selected| {
	if !Path.is_dir!(selected)? {
		return Err(UnmanagedSelection)
	}
	current = read_optional!(selected.join(stamp_file))?
	legacy = read_optional!(selected.join(legacy_stamp_file))?
	managed_stamp(current, legacy).map_ok(|_| {})
}

read_optional! : Path.Path => Try([Present(Str), Missing], _)
read_optional! = |path|
	if Path.is_file!(path)? {
		match Path.read_utf8!(path) {
			Ok(text) => Ok(Present(text))
			Err(_) => Ok(Present(""))
		}
	} else {
		Ok(Missing)
	}

read_stamp! = |selected| {
	stamp = selected.join(stamp_file)
	if !Path.is_dir!(selected)? or !Path.is_file!(stamp)? {
		return Err(UnmanagedSelection)
	}
	Path.read_utf8!(stamp)
}

valid_stamp = |text|
	match text.split_on("\t") {
		[name, nonce] => Variant.VariantName.from_str(name).is_ok() and U64.from_str(nonce).is_ok()
		_ => Bool.False
	}

valid_legacy_stamp = |text|
	match text.split_on("\n") {
		[name, stage] | [name, stage, ""] => Variant.VariantName.from_str(name).is_ok() and !stage.trim().is_empty()
		_ => Bool.False
	}

managed_stamp : [Present(Str), Missing], [Present(Str), Missing] -> Try([Current, Legacy], [UnmanagedSelection])
managed_stamp = |current, legacy|
	match current {
		Present(text) => if (valid_stamp(text)) Ok(Current) else Err(UnmanagedSelection)
		Missing =>
			match legacy {
				Present(text) => if (valid_legacy_stamp(text)) Ok(Legacy) else Err(UnmanagedSelection)
				Missing => Err(UnmanagedSelection)
			}
	}

expect valid_stamp("release\t12345") and !valid_stamp("release\nbuild")
expect valid_legacy_stamp("dev\nC:\\repo\\examples\\tcp\\build/spec-executables\\.windows-HHGpa7\n")
	and valid_legacy_stamp("release\nbuild/stage")
	and !valid_legacy_stamp("selected\nbuild/stage\n")
	and !valid_legacy_stamp("release\n\n")
	and !valid_legacy_stamp("release")
expect managed_stamp(Present("release\t42"), Missing) == Ok(Current)
expect managed_stamp(Missing, Present("dev\nC:\\stage\n")) == Ok(Legacy)
expect managed_stamp(Present("bad"), Present("dev\nC:\\stage\n")) == Err(UnmanagedSelection)
expect managed_stamp(Missing, Missing) == Err(UnmanagedSelection)
