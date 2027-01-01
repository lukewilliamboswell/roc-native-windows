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
import src/GithubWorkflow
import src/Release

## The `workflow` task: helpers for GitHub Actions workflows.
##
##     blueprint run workflow -- validate
##     blueprint run workflow -- select
##     blueprint run workflow -- download TAG DIR
##     blueprint run workflow -- files VERSION DIR
##     blueprint run workflow -- summary VERSION DIR NOTES
main! : List(OsStr) => Try({}, _)
main! = |raw_args| {
	args = raw_args.map(OsStr.display).drop_if(|arg| arg == "--")
	result = match args {
		["validate"] => validate!()
		["select"] => select!()
		["download", tag, dir] => download!(tag, dir)
		["files", version, dir] => files!(version, dir)
		["summary", version, dir, notes] => summary!(version, dir, notes)
		_ => Err("usage: workflow validate | select | download TAG DIR | files VERSION DIR | summary VERSION DIR NOTES")
	}
	match result {
		Ok({}) => Ok({})
		Err(problem) => {
			Stderr.line!("::error::${problem}") ?? {}
			Err(Exit(1))
		}
	}
}

validate! : () => Try({}, Str)
validate! = || {
	repository = env!("GITHUB_REPOSITORY")
	requested = env!("REQUESTED")
	tag_exists = if (requested.is_empty()) Bool.False else succeeds!("gh", ["api", "repos/${repository}/git/ref/tags/${requested}"])
	notes_exist = !requested.is_empty() and (Path.is_file!(Path.utf8("docs/releases/${requested}.adoc")) ?? Bool.False)
	chosen = GithubWorkflow.release_version({ event: env!("EVENT"), requested, default_branch: env!("DEFAULT_BRANCH"), ref_type: env!("GITHUB_REF_TYPE"), ref_name: env!("GITHUB_REF_NAME"), tag_exists, notes_exist })?
	latest = latest_release!(repository)?
	url = if latest.is_empty() {
		""
	} else {
		names = capture!("gh", ["release", "view", latest, "-R", repository, "--json", "assets", "--jq", ".assets[].name"])?.replace_each("\r\n", "\n").split_on("\n")
		bundle = Release.platform_bundle(names) ? |NotOne(count)| "release ${latest} holds ${count.to_str()} platform bundles, not one"
		"https://github.com/${repository}/releases/download/${latest}/${bundle}"
	}
	compiler = capture!("roc-stable", ["version"])?.trim().drop_prefix("Roc compiler version ")
	if !GithubWorkflow.semver(compiler) or compiler.contains("-") {
		return Err("Expected a numbered Roc release, got ${compiler}.")
	}
	output!([("version", chosen.version), ("prerelease", if (chosen.prerelease) "true" else "false"), ("compiler", compiler), ("latest-tag", latest), ("latest-url", url)])
}

select! : () => Try({}, Str)
select! = || {
	nightly_input = env!("NIGHTLY")
	release_input = env!("RELEASE")
	latest_nightly = if (nightly_input.is_empty()) latest_nightly!()? else ""
	latest_release = if (release_input.is_empty()) latest_release!(env!("GITHUB_REPOSITORY"))? else ""
	chosen = GithubWorkflow.selection({ nightly_input, release_input, latest_nightly, latest_release })?
	Stdout.line!("Testing release ${chosen.release} on ${chosen.nightly} (reporting: ${if (chosen.report) "yes" else "no"})") ?? {}
	output!([("nightly-tag", chosen.nightly), ("release-tag", chosen.release), ("report", if (chosen.report) "true" else "no")])
}

download! : Str, Str => Try({}, Str)
download! = |tag, dir| {
	step!("gh", ["release", "download", tag, "-R", env!("GITHUB_REPOSITORY"), "-D", dir, "-p", "*.tar.zst", "-p", "${Release.examples_name(tag)}.zip"])?
	Stdout.line!("downloaded ${tag} into ${dir}") ?? {}
	Ok({})
}

files! : Str, Str => Try({}, Str)
files! = |version, dir| {
	names = list!(dir)?
	bundle = Release.platform_bundle(names) ? |NotOne(count)| "${dir} holds ${count.to_str()} platform bundles, not one"
	tool = Release.find_tool_bundle(names) ? |NotOne(count)| "${dir} holds ${count.to_str()} tool bundles, not one"
	archive = "${Release.examples_name(version)}.zip"
	if !names.contains(archive) {
		return Err("${dir} holds no ${archive}")
	}
	output!([("file", "${dir}/${bundle}"), ("name", bundle), ("tool", "${dir}/${tool}"), ("tool-name", tool)])
}

summary! : Str, Str, Str => Try({}, Str)
summary! = |version, dir, notes| {
	bundle = Release.platform_bundle(list!(dir)?) ? |NotOne(count)| "${dir} holds ${count.to_str()} platform bundles, not one"
	text = Path.read_utf8!(Path.utf8(notes)) ? |error| "could not read ${notes}: ${Str.inspect(error)}"
	append!("GITHUB_STEP_SUMMARY", GithubWorkflow.summary(env!("GITHUB_REPOSITORY"), version, bundle, text))
}

latest_nightly! : () => Try(Str, Str)
latest_nightly! = || Ok(capture!("gh", ["api", "repos/roc-lang/nightlies/releases/latest", "--jq", ".tag_name"])?.trim())

latest_release! : Str => Try(Str, Str)
latest_release! = |repository| {
	tags = capture!("gh", ["api", "repos/${repository}/releases", "--paginate", "--jq", ".[] | select(.draft == false and .prerelease == false) | .tag_name"])?
	Ok(GithubWorkflow.latest_final(tags.replace_each("\r\n", "\n").split_on("\n")))
}

output! : List((Str, Str)) => Try({}, Str)
output! = |pairs| {
	Stdout.line!(GithubWorkflow.outputs(pairs).trim()) ?? {}
	append!("GITHUB_OUTPUT", GithubWorkflow.outputs(pairs))
}

append! : Str, Str => Try({}, Str)
append! = |variable, text| {
	path = env!(variable)
	if path.is_empty() {
		return Err("${variable} is not set: run this in a workflow")
	}
	before = Path.read_utf8!(Path.utf8(path)) ?? ""
	Path.write_utf8!(Path.utf8(path), "${before}${text}").map_err(|error| "could not write ${variable}: ${Str.inspect(error)}")
}

list! : Str => Try(List(Str), Str)
list! = |dir| {
	entries = Path.list!(Path.utf8(dir)) ? |error| "could not list ${dir}: ${Str.inspect(error)}"
	Ok(entries.keep_oks(|path| Path.filename(path).map_ok(Path.display)))
}

env! : Str => Str
env! = |name| Env.var_str!(OsStr.from_str(name)) ?? ""

succeeds! : Str, List(Str) => Bool
succeeds! = |program, args|
	match Cmd.new(OsStr.from_str(program)).args(args.map(OsStr.from_str)).run!() {
		Ok(output) => output.status == Exited(0)
		Err(_) => Bool.False
	}

capture! : Str, List(Str) => Try(Str, Str)
capture! = |program, args|
	Cmd.new(OsStr.from_str(program)).args(args.map(OsStr.from_str)).capture!().map_err(|error| "${program} ${Str.join_with(args, " ")} failed: ${Str.inspect(error)}")

step! : Str, List(Str) => Try({}, Str)
step! = |program, args| {
	output = Cmd.new(OsStr.from_str(program)).args(args.map(OsStr.from_str)).inherit_stdio().run!() ? |error| "${program} did not run: ${Str.inspect(error)}"
	if (output.status == Exited(0)) Ok({}) else Err("${program} ${Str.join_with(args, " ")} failed: ${Str.inspect(output.status)}")
}

expect GithubWorkflow.semver("0.1.0")
