import cli.Cmd
import cli.OsStr
import cli.Stdout
import tool.VariantFiles
import Jobs
import Programs
import Repo

## Build what is about to run, in dev and incrementally: the Windows host, then
## each app where a smoke run keeps its programs.
SmokeBuild := [].{

	## The problems of what failed.
	apps! : List({ dir : Str, entry : Str }) => Try(List(Str), _)
	apps! = |wanted| {
		args = ["scripts/build.roc", "--", "--platform", "--native"]
		shown = Str.join_with(args.drop_first(2), " ")
		Stdout.line!("RUN scripts/build.roc -- ${shown}")?
		built = Cmd.new("roc-stable").args(args.map(OsStr.from_str)).env("ROC", "roc").inherit_stdio().run!()?
		if built.status != Exited(0) {
			return Ok(["scripts/build.roc -- ${shown} failed: ${Str.inspect(built.status)}"])
		}
		var $programs = []
		var $selections = []
		for { dir, entry } in wanted {
			$selections = $selections.append(VariantFiles.select_in!(dir, BuildCmd, DefaultVariant)?)
			$programs = $programs.append(Repo.app_program(Smoke, dir, entry))
		}
		problems = Programs.apps!("roc", Jobs.machine!().heavy, $programs).map_err(|problem| BuildFailed(problem))?
		for selection in $selections {
			VariantFiles.verify!(selection)?
		}
		Ok(problems)
	}
}
