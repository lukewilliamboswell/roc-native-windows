import cli.Cmd
import cli.Env
import cli.OsStr
import cli.Path
import cli.Random
import Validate

CaptureChecks := [].{
	run! : [Gate, Full], List(Str) => Try({}, Str)
	run! = |mode, recorded| {
		if recorded.is_empty() {
			return Validate.check!()
		}
		root = Env.cwd!().map_ok(Path.display) ? |_| "Could not find the checkout directory."
		nonce = Random.seed_u64!() ? |_| "Could not choose a capture test directory."
		dir = "${root}/${Validate.output_dir}/run-${nonce.to_str()}"
		Validate.create_dir!(dir)?
		cap = if (mode == Gate) Capped(2000) else Uncapped
		result = Validate.run!({ ..Validate.defaults, paths: recorded }, cap)
		_ = Path.delete_all!(Path.utf8(dir))
		result
	}

	check_rows! : Str, Str => Try({}, Str)
	check_rows! = |path, sql| {
		problem = Validate.sqlite!(path, sql)?.trim()
		if (problem.is_empty()) Ok({}) else Err("${path}: ${problem}.")
	}

	change! : Str, Str, Str => Try({}, Str)
	change! = |source, dest, sql| {
		Path.copy!(Path.utf8(source), Path.utf8(dest)) ? |_| "Could not copy ${source} to ${dest}."
		_ = Validate.sql!(dest, sql, [])?
		Ok({})
	}

	refused! : Str, List(Str) => Try({}, Str)
	refused! = |path, diagnostics| match Validate.run!({ ..Validate.defaults, paths: [path] }, Uncapped) {
		Ok({}) => Err("Corrupted capture ${path} passed validation.")
		Err(message) if diagnostics.all(|expected| message.contains(expected)) => {
			Validate.note!(message.split_on("\n").first() ?? message)
		}
		Err(message) => Err("Corrupted capture ${path} failed at the wrong step.\n${message}")
	}
}
