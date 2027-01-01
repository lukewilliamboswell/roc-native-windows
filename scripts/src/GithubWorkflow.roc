## The pure decisions of the workflows' steps (scripts/workflow.roc): which
## release a run is for, which release is the latest, and what a step writes
## for later steps to read.
GithubWorkflow := [].{

	Request : { event : Str, requested : Str, default_branch : Str, ref_type : Str, ref_name : Str, tag_exists : Bool, notes_exist : Bool }

	release_version : Request -> Try({ version : Str, prerelease : Bool }, Str)
	release_version = |r| {
		chosen = if r.event == "workflow_dispatch" {
			if r.ref_type != "branch" or r.ref_name != r.default_branch {
				return Err("release from ${r.default_branch} only, not ${r.ref_type} ${r.ref_name}")
			}
			if r.tag_exists {
				return Err("tag ${r.requested} already exists")
			}
			if !r.notes_exist {
				return Err("write docs/releases/${r.requested}.adoc first")
			}
			r.requested
		} else {
			"0.0.1-dryrun"
		}
		if !GithubWorkflow.semver(chosen) {
			return Err("version must be SemVer without a v prefix: ${chosen}")
		}
		Ok({ version: chosen, prerelease: chosen.contains("-") })
	}

	semver : Str -> Bool
	semver = |text| {
		(core, suffix) = match text.split_on("-") {
			[only] => (only, "")
			[first, .. as rest] => (first, Str.join_with(rest, "-"))
			[] => ("", "")
		}
		number = |part| {
			bytes = part.to_utf8()
			!bytes.is_empty() and bytes.all(|byte| byte >= '0' and byte <= '9') and (bytes.len() == 1 or !part.starts_with("0"))
		}
		suffix_ok = text.split_on("-").len() == 1 or (!suffix.is_empty() and suffix.to_utf8().all(|byte| (byte >= '0' and byte <= '9') or (byte >= 'a' and byte <= 'z') or (byte >= 'A' and byte <= 'Z') or byte == '.' or byte == '-'))
		match core.split_on(".") {
			[a, b, c] => number(a) and number(b) and number(c) and suffix_ok
			_ => Bool.False
		}
	}

	latest_final : List(Str) -> Str
	latest_final = |tags| {
		finals = tags.map(Str.trim).keep_if(|tag| GithubWorkflow.semver(tag) and !tag.contains("-"))
		finals.fold("", |best, tag| if (best.is_empty() or GithubWorkflow.later(GithubWorkflow.numbers(tag), GithubWorkflow.numbers(best))) tag else best)
	}

	numbers : Str -> List(U64)
	numbers = |version| version.split_on(".").map(|part| U64.from_str(part) ?? 0)

	later : List(U64), List(U64) -> Bool
	later = |a, b|
		match (a, b) {
			([x, .. as xs], [y, .. as ys]) => if (x != y) x > y else GithubWorkflow.later(xs, ys)
			_ => Bool.False
		}

	selection : { nightly_input : Str, release_input : Str, latest_nightly : Str, latest_release : Str } -> Try({ nightly : Str, release : Str, report : Bool }, Str)
	selection = |s| {
		release = if (s.release_input.is_empty()) s.latest_release else s.release_input
		if release.is_empty() {
			return Err("no final release has been published, so there is no release to test")
		}
		Ok({ nightly: if (s.nightly_input.is_empty()) s.latest_nightly else s.nightly_input, release, report: s.nightly_input.is_empty() and s.release_input.is_empty() })
	}

	outputs : List((Str, Str)) -> Str
	outputs = |pairs| Str.join_with(pairs.map(|(name, value)| "${name}=${value}\n"), "")

	summary : Str, Str, Str, Str -> Str
	summary = |repository, version, bundle, notes| "Platform URL: `https://github.com/${repository}/releases/download/${version}/${bundle}`\n\n${notes}\n"
}

dispatch : GithubWorkflow.Request
dispatch = { event: "workflow_dispatch", requested: "0.2.0", default_branch: "main", ref_type: "branch", ref_name: "main", tag_exists: Bool.False, notes_exist: Bool.True }

expect GithubWorkflow.release_version(dispatch) == Ok({ version: "0.2.0", prerelease: Bool.False })
expect GithubWorkflow.release_version({ ..dispatch, requested: "0.2.0-rc1" }) == Ok({ version: "0.2.0-rc1", prerelease: Bool.True })
expect GithubWorkflow.release_version({ ..dispatch, ref_name: "topic" }) == Err("release from main only, not branch topic")
expect GithubWorkflow.release_version({ ..dispatch, event: "pull_request", ref_name: "topic" }) == Ok({ version: "0.0.1-dryrun", prerelease: Bool.True })
expect GithubWorkflow.latest_final(["0.2.0", "0.10.0", "0.11.0-rc1", "msi-0.1.0", "0.9.3", ""]) == "0.10.0"
expect GithubWorkflow.selection({ nightly_input: "", release_input: "", latest_nightly: "n", latest_release: "0.1.0" }) == Ok({ nightly: "n", release: "0.1.0", report: Bool.True })
