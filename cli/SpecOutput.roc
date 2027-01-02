import cli.Env
import cli.Path
import App

## Serialize test and demo commands that write to the same spec directory.
SpecOutput := [].{
	ensure_directory! : Path.Path => Try({}, _)
	ensure_directory! = |path| {
		match Path.create_dir!(path) {
			Ok({}) => Ok({})
			Err(PathErr(AlreadyExists, _)) =>
				if Path.is_dir!(path)? {
					Ok({})
				} else {
					Err(RecordingDirectory(path.display()))
				}
			Err(problem) => Err(problem)
		}
	}

	with_lock! : Str, Str, (Str => Try(a, _)) => Try(a, _)
	with_lock! = |root, relative, run!| {
		work = "${root}/${App.work}"
		directory = "${root}/${relative}"
		for component in [work, "${work}/specs", directory] {
			SpecOutput.ensure_directory!(Path.utf8(component))?
		}
		Env.set_cwd!(Path.utf8(directory)) ? |_| RecordingDirectory(directory)
		result = if Env.cwd!().map_ok(Path.display) == Ok(directory) {
			locked!(directory, run!)
		} else {
			Err(RecordingDirectory(directory))
		}
		Env.set_cwd!(Path.utf8(root)) ? |_| RecordingDirectory(root)
		result
	}
}

locked! : Str, (Str => Try(a, _)) => Try(a, _)
locked! = |directory, run!| {
	lock = Path.utf8(".observe.lock")
	match Path.create_dir!(lock) {
		Err(PathErr(AlreadyExists, _)) => return Err(RecordingBusy(directory))
		Err(problem) => return Err(problem)
		Ok({}) => {}
	}
	ran = run!(directory)
	unlocked = Path.delete_empty!(lock)
	recorded = ran?
	unlocked?
	Ok(recorded)
}
