import cli.Cmd
import cli.OsStr
import cli.Path

## List the checkout's files and take their SHA-256 digests portably.
Files := [].{

	## The SHA-256 of each file, using pure Roc Crypto.SHA256.
	digests! : List(Str) => Try(Dict(Str, Str), Str)
	digests! = |paths| {
		var $digests = Dict.empty()
		for path in paths {
			bytes = Path.read_bytes!(Path.utf8(path)) ? |error| "Could not read ${path} for SHA-256: ${Str.inspect(error)}"
			$digests = $digests.insert(path, Crypto.SHA256.hash(bytes).to_hex())
		}
		Ok($digests)
	}

	## The files git tracks, or would track, below these paths.
	sources! : List(Str) => Try(List(Str), Str)
	sources! = |paths| {
		listed = Cmd.new("git").args(["ls-files", "--cached", "--others", "--exclude-standard", "--"].concat(paths).map(OsStr.from_str)).capture!() ? |_| "Could not list the files below ${Str.join_with(paths, ", ")}."
		present!(listed.split_on("\n").map(|line| line.drop_suffix("\r").replace_each("\\", "/")))
	}

	## The SHA-256 digest of each file that exists.
	file_digests! : List(Str) => Try(Dict(Str, Str), Str)
	file_digests! = |paths| Files.digests!(present!(paths)?)

	## Every file below a directory of generated inputs, or none when absent.
	generated! : Str => Try(List(Str), Str)
	generated! = |dir| {
		if !(Path.is_dir!(Path.utf8(dir)) ?? Bool.False) {
			return Ok([])
		}
		walk_files!(dir)
	}
}

walk_files! : Str => Try(List(Str), Str)
walk_files! = |dir| {
	entries = Path.list!(Path.utf8(dir)) ? |error| "Could not list ${dir}: ${Str.inspect(error)}"
	var $files = []
	for entry in entries {
		name = Path.filename(entry).map_ok(Path.display) ?? ""
		if !name.is_empty() {
			full = "${dir}/${name}"
			if Path.is_dir!(entry) ?? Bool.False {
				$files = $files.concat(walk_files!(full)?)
			} else if Path.is_file!(entry) ?? Bool.False {
				$files = $files.append(full)
			}
		}
	}
	Ok($files)
}

present! : List(Str) => Try(List(Str), Str)
present! = |paths| {
	var $found = []
	for path in paths {
		if !path.is_empty() and (Path.is_file!(Path.utf8(path)) ?? Bool.False) {
			$found = $found.append(path)
		}
	}
	Ok($found)
}
