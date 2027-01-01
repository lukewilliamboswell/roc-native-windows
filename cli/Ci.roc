import cli.Cmd
import cli.Env
import cli.OsStr
import cli.Path
import cli.Stdout
import Build
import Command
import Package
import VariantFiles

## `ci package` and `ci release` for Windows apps.
Ci := [].{

	version : { flag : Str, input : Str, ref_type : Str, ref_name : Str } -> Try(Str, [NoReleaseVersion(Str)])
	version = |{ flag, input, ref_type, ref_name }|
		if !flag.is_empty() {
			Ok(flag)
		} else if !input.is_empty() {
			Ok(input)
		} else if ref_type == "tag" {
			Ok(ref_name.drop_prefix("v"))
		} else {
			Err(NoReleaseVersion(if (ref_name.is_empty()) "no tag" else "${ref_type} ${ref_name}"))
		}

	prerelease : Str -> Bool
	prerelease = |tag| tag.drop_prefix("v").contains("-")

	package! : Command.PackageOptions, VariantFiles.Selection => Try({}, _)
	package! = |options, selection| {
		chosen = Ci.version({
			flag: options.fields.version,
			input: env!("RELEASE_VERSION"),
			ref_type: env!("GITHUB_REF_TYPE"),
			ref_name: env!("GITHUB_REF_NAME"),
		})?
		_ = Package.run!({ ..options, fields: { ..options.fields, version: chosen }, override: DefaultPlatform }, selection)?
		Ok({})
	}

	release! : () => Try({}, _)
	release! = || {
		ref_type = env!("GITHUB_REF_TYPE")
		tag = env!("GITHUB_REF_NAME")
		if ref_type != "tag" {
			return Err(NotATag(if (tag.is_empty()) "no tag" else "${ref_type} ${tag}"))
		}
		repository = env!("GITHUB_REPOSITORY")
		if repository.is_empty() {
			return Err(NoRepository)
		}
		if !Cmd.check_available!("gh") {
			return Err(GhMissing)
		}
		listed = Path.list!(Path.utf8(Package.dist)) ?? []
		artifacts = listed.map(Path.display).keep_if(|path| path.ends_with(".msi") or path.ends_with(".zip")).sort_with(Build.compare_name_text)
		if artifacts.is_empty() {
			return Err(NoPackages)
		}
		viewed = Cmd.new("gh").args(["release", "view", tag, "--repo", repository].map(OsStr.from_str)).stdin(Null).stdout(Null).stderr(Null).run!()?
		flag = if (Ci.prerelease(tag)) ["--prerelease"] else []
		if viewed.status != Exited(0) {
			create_args = ["release", "create", tag, "--repo", repository, "--verify-tag", "--title", tag, "--generate-notes"].concat(flag)
			created = Cmd.new("gh").args(create_args.map(OsStr.from_str)).inherit_stdio().run!()?
			if created.status != Exited(0) {
				return Err(ChildFailed("gh release create", Str.inspect(created.status)))
			}
		}
		upload_args = ["release", "upload", tag].concat(artifacts).concat(["--repo", repository, "--clobber"])
		uploaded = Cmd.new("gh").args(upload_args.map(OsStr.from_str)).inherit_stdio().run!()?
		if uploaded.status != Exited(0) {
			return Err(ChildFailed("gh release upload", Str.inspect(uploaded.status)))
		}
		Stdout.line!("Attached ${Str.join_with(artifacts, ", ")} to the ${if (Ci.prerelease(tag)) "pre-release" else "release"} ${tag} of ${repository}.")
	}
}

env! : Str => Str
env! = |name| Env.var_str!(OsStr.from_str(name)) ?? ""

expect {
	actual = [
		Ci.version({ flag: "2.0.0", input: "1.5.0", ref_type: "tag", ref_name: "v1.0.0" }),
		Ci.version({ flag: "", input: "1.5.0", ref_type: "branch", ref_name: "main" }),
		Ci.version({ flag: "", input: "", ref_type: "tag", ref_name: "v1.0.0-beta.1" }),
		Ci.version({ flag: "", input: "", ref_type: "tag", ref_name: "1.0.0" }),
		Ci.version({ flag: "", input: "", ref_type: "branch", ref_name: "main" }),
		Ci.version({ flag: "", input: "", ref_type: "", ref_name: "" }),
	]
	actual == [Ok("2.0.0"), Ok("1.5.0"), Ok("1.0.0-beta.1"), Ok("1.0.0"), Err(NoReleaseVersion("branch main")), Err(NoReleaseVersion("no tag"))]
}
