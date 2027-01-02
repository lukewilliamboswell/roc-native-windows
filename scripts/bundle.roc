#!/usr/bin/env roc-stable
app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	roc: "0.1.0",
}

import cli.Cmd
import cli.Env
import cli.OsStr
import cli.Path
import cli.Stderr
import cli.Stdout
import src/Release

## The `bundle` task: build the platform bundle and optionally exercise
## an author's first steps against it.
##
##     blueprint run bundle
##     blueprint run bundle -- --output-dir DIR
##     blueprint run bundle -- --prebuilt --test
main! : List(OsStr) => Try({}, _)
main! = |raw_args| {
	options = match parse_options(raw_args.map(OsStr.display).drop_if(|arg| arg == "--")) {
		Ok(parsed) => parsed
		Err(problem) => {
			Stderr.line!("bundle: ${problem}") ?? {}
			return Err(Exit(2))
		}
	}
	roc = Env.var_str!("ROC") ?? "roc"
	result = run!(roc, options)
	match result {
		Ok({}) => Ok({})
		Err(problem) => {
			Stderr.line!("bundle: ${problem}") ?? {}
			Err(Exit(1))
		}
	}
}

Options : { output_dir : Str, prebuilt : Bool, test : Bool }

parse_options : List(Str) -> Try(Options, Str)
parse_options = |args| parse_loop(args, { output_dir: "dist/platform", prebuilt: Bool.False, test: Bool.False })

parse_loop : List(Str), Options -> Try(Options, Str)
parse_loop = |args, acc|
	match args {
		[] => Ok(acc)
		["--prebuilt", .. as rest] => parse_loop(rest, { ..acc, prebuilt: Bool.True })
		["--test", .. as rest] => parse_loop(rest, { ..acc, test: Bool.True })
		["--output-dir", dir, .. as rest] if !dir.is_empty() => parse_loop(rest, { ..acc, output_dir: dir })
		["--output-dir"] => Err("--output-dir needs a directory path")
		[other, ..] => Err("unknown option ${other}; use --output-dir DIR, --prebuilt, or --test")
	}

clear_bundles! : Str => Try({}, Str)
clear_bundles! = |dir| {
	if !(Path.is_dir!(Path.utf8(dir)) ?? Bool.False) {
		return Ok({})
	}
	entries = Path.list!(Path.utf8(dir)) ? |err| "could not list ${dir}: ${Str.inspect(err)}"
	for entry in entries {
		name = Path.filename(entry).map_ok(Path.display) ? |_| "bad filename"
		if name.ends_with(".tar.zst") {
			Path.delete!(entry) ? |err| "could not remove stale bundle ${name}: ${Str.inspect(err)}"
		}
	}
	Ok({})
}

run! : Str, Options => Try({}, Str)
run! = |roc, options| {
	if !options.prebuilt {
		step!(Cmd.new("roc-stable").args(["scripts/build.roc", "--", "--platform"]).env("ROC", OsStr.from_str(roc)), "scripts/build.roc -- --platform")?
	}
	for target in ["x64mingw", "arm64mingw"] {
		for file in ["crt2.obj", "libhost.a", "windows.res", "runtime.lib"] {
			path = "platform/targets/${target}/${file}"
			if !(Path.exists!(Path.utf8(path)) ?? Bool.False) {
				return Err("${path} is missing: run `blueprint run build -- --platform` first")
			}
		}
	}
	clear_bundles!("dist/platform")?
	step!(Cmd.new("roc-stable").args(["scripts/build.roc", "--", "bundle"]).env("ROC", OsStr.from_str(roc)), "scripts/build.roc -- bundle")?
	if options.output_dir != "dist/platform" {
		Path.create_all!(Path.utf8(options.output_dir)) ? |err| "could not create ${options.output_dir}: ${Str.inspect(err)}"
		clear_bundles!(options.output_dir)?
		entries = Path.list!(Path.utf8("dist/platform")) ? |err| "could not list dist/platform: ${Str.inspect(err)}"
		for entry in entries {
			name = Path.filename(entry).map_ok(Path.display) ? |_| "bad filename"
			if name.ends_with(".tar.zst") {
				Path.copy!(entry, Path.utf8("${options.output_dir}/${name}")) ? |err| "could not copy ${name}: ${Str.inspect(err)}"
			}
		}
	}
	names = (Path.list!(Path.utf8(options.output_dir)) ?? []).keep_oks(|p| Path.filename(p).map_ok(Path.display))
	bundle_file = Release.platform_bundle(names) ? |NotOne(count)| "${options.output_dir} holds ${count.to_str()} bundles, not one"
	Stdout.line!("Bundled platform: ${options.output_dir}/${bundle_file}") ?? {}
	if options.test {
		scratch = "build/bundle-test/counter"
		if Path.exists!(Path.utf8(scratch)) ?? Bool.False {
			Path.delete_all!(Path.utf8(scratch)) ? |err| "could not clean ${scratch}: ${Str.inspect(err)}"
		}
		Path.create_all!(Path.utf8("build/bundle-test")) ? |err| "could not create build/bundle-test: ${Str.inspect(err)}"
		step!(Cmd.new(OsStr.from_str(roc)).args(["cli/main.roc", "--", "init", "--simple", "--platform", "platform/main.roc", scratch].map(OsStr.from_str)), "cli/main.roc init --simple")?
		step!(Cmd.new(OsStr.from_str(roc)).cwd(Path.utf8(scratch)).args(["../../../cli/main.roc", "--", "test", "--check"].map(OsStr.from_str)), "scaffolded counter test --check")?
	}
	Ok({})
}

step! : Cmd.Command, Str => Try({}, Str)
step! = |cmd, label| {
	Stdout.line!("+ ${label}") ?? {}
	output = cmd.inherit_stdio().run!() ? |err| "${label}: ${Str.inspect(err)}"
	if (output.status == Exited(0)) Ok({}) else Err("${label} exited with ${Str.inspect(output.status)}")
}

expect parse_options([]) == Ok({ output_dir: "dist/platform", prebuilt: Bool.False, test: Bool.False })
expect parse_options(["--prebuilt", "--test", "--output-dir", "out"]) == Ok({ output_dir: "out", prebuilt: Bool.True, test: Bool.True })
expect parse_options(["--output-dir"]).is_err()
