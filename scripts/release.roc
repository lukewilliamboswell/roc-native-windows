#!/usr/bin/env roc-stable
app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	roc: "0.1.0",
	weaver: "https://github.com/lukewilliamboswell/weaver/releases/download/0.10.0/7CdYzjBAJmprmnK45oTpmH6BXt76ZASN2Ck5uZQEoWsK.tar.zst",
}

import cli.Cmd
import cli.Env
import cli.OsStr
import cli.Path
import cli.Stderr
import cli.Stdout
import cli.System
import src/Release
import weaver.Cli
import weaver.Opt
import weaver.Param

release_targets = [
	{ system: "macos-arm64", rust: "aarch64-apple-darwin", zig: "", linker: "", ext: "" },
	{ system: "macos-x64", rust: "x86_64-apple-darwin", zig: "", linker: "", ext: "" },
	{ system: "windows-arm64", rust: "aarch64-pc-windows-gnullvm", zig: "aarch64-windows-gnu", linker: "CARGO_TARGET_AARCH64_PC_WINDOWS_GNULLVM_LINKER", ext: ".exe" },
	{ system: "windows-x64", rust: "x86_64-pc-windows-gnullvm", zig: "x86_64-windows-gnu", linker: "CARGO_TARGET_X86_64_PC_WINDOWS_GNULLVM_LINKER", ext: ".exe" },
	{ system: "linux-arm64", rust: "aarch64-unknown-linux-musl", zig: "", linker: "CARGO_TARGET_AARCH64_UNKNOWN_LINUX_MUSL_LINKER", ext: "" },
	{ system: "linux-x64", rust: "x86_64-unknown-linux-musl", zig: "", linker: "CARGO_TARGET_X86_64_UNKNOWN_LINUX_MUSL_LINKER", ext: "" },
]

release_parser : Cli.CliParser({ local : Bool, packagers : Str, args : List(Str) })
release_parser =
	Cli.assert_valid(
		Cli.finish(
			{
				local: Opt.flag({ short: "", long: "local", help: "Stage for HTTP testing at http://127.0.0.1:8000." }),
				packagers: Opt.str({ short: "", long: "packagers", help: "Directory holding the six roc-windows-msi files pinned in packaging/msi-release.sha256. Required unless --local builds them from source.", default: Value("") }),
				args: Param.str_list({ name: "release", help: "VERSION PLATFORM_BUNDLE BASE_URL OUTPUT_DIR, VERSION PLATFORM_BUNDLE OUTPUT_DIR with --local, or packager VERSION OUTPUT_DIR." }),
			}.Cli,
			{
				name: "release",
				description: "Assemble the complete release into a local directory.",
				version: "development",
				authors: [],
				text_style: Plain,
			},
		),
	)

PinError : [
	BadSha256(Str),
	BadLineFormat(Str),
	MissingMacosArm64,
	BadPackagerVersion,
	WrongPackagerSet(Str),
]

format_pin_error : PinError -> Str
format_pin_error = |err| match err {
	BadSha256(line) => "Expected a lowercase SHA-256 in: ${line}"
	BadLineFormat(line) => "Expected SHA256  NAME in: ${line}"
	MissingMacosArm64 => "Expected one macos-arm64 packager"
	BadPackagerVersion => "Expected a packager version such as 0.1.0"
	WrongPackagerSet(version) => "Expected exactly the six roc-windows-msi-${version} packagers"
}

BaseUrlError : [BaseUrlMissingVersion({ version : Str, packager_version : Str })]

ReleaseError : [
	Usage,
	PackagersNotAllowedForPackagerRelease,
	InvalidReleaseVersion,
	InvalidBaseUrl,
	MissingPackagersFlag,
	PackagersRequireMacOs,
	MissingArchiveName,
	InvalidBundleName,
	OutputAlreadyExists(Str),
	MissingOutputParent,
	CreateStagingFailed({ kind : Str, detail : Str }),
	InvalidPackagerVersion,
	PackagerVersionMismatch({ crate : Str, version : Str }),
	PackagerReleaseRequiresMacOs,
	PublishDirFailed({ kind : Str, detail : Str }),
	StdoutFailed(Str),
	ReadFileFailed({ what : Str, detail : Str }),
	CargoManifestMissingVersion,
	StampAssetsFailed,
	ListAssetsFailed(Str),
	ExpectedSingleCliBundle,
	RenameCliBundleFailed(Str),
	PinnedHashMismatch(Str),
	PinFile(PinError),
	PackagerBase(BaseUrlError),
	EmptyScaffoldManifest,
	RustHostLibFailed(Str),
	StepRunFailed({ label : Str, detail : Str }),
	StepExited({ label : Str, status : Str }),
	FsFailed({ action : Str, detail : Str }),
]

format_release_error : ReleaseError -> Str
format_release_error = |err| match err {
	Usage => "Usage: blueprint run release -- [--packagers DIR] VERSION PLATFORM_BUNDLE BASE_URL OUTPUT_DIR\n       blueprint run release -- --local [--packagers DIR] VERSION PLATFORM_BUNDLE OUTPUT_DIR\n       blueprint run release -- packager VERSION OUTPUT_DIR\n       blueprint run release -- bump VERSION [LATEST URL]\n       blueprint run release -- versions"
	PackagersNotAllowedForPackagerRelease => "A packager release builds its own binaries. Leave out --packagers."
	InvalidReleaseVersion => "Use a release version such as 0.1.0 or 0.1.0-rc.1"
	InvalidBaseUrl => "Use an HTTPS base URL or an HTTP loopback URL for testing"
	MissingPackagersFlag => "Pass --packagers DIR with the roc-windows-msi release pinned in ${pin_path}. See Stage a release in docs/contributing.adoc."
	PackagersRequireMacOs => "Use --packagers DIR with the pinned packagers, or build them from source on macOS"
	MissingArchiveName => "Missing platform archive file name"
	InvalidBundleName => "Use the content-addressed platform archive produced by roc bundle"
	OutputAlreadyExists(out) => "Release output already exists: ${out}"
	MissingOutputParent => "Release output must have a parent directory"
	CreateStagingFailed({ kind, detail }) => "Could not create the ${kind} staging directory: ${detail}"
	InvalidPackagerVersion => "Use a packager version such as 0.1.0, without a v prefix"
	PackagerVersionMismatch({ crate, version }) => "packaging/Cargo.toml is at ${crate}. Set its version to ${version} before staging that packager release."
	PackagerReleaseRequiresMacOs => "Stage packager releases on macOS, which cross-builds all six hosts"
	PublishDirFailed({ kind, detail }) => "Could not publish the local ${kind} directory: ${detail}"
	StdoutFailed(detail) => detail
	ReadFileFailed({ what, detail }) => "Could not read ${what}: ${detail}"
	CargoManifestMissingVersion => "packaging/Cargo.toml has no version"
	StampAssetsFailed => "Could not stamp the release assets into cli/Bundle.roc or cli/Msi.roc"
	ListAssetsFailed(detail) => "Could not list staged release assets: ${detail}"
	ExpectedSingleCliBundle => "Expected one content-addressed CLI archive from roc bundle"
	RenameCliBundleFailed(detail) => "Could not name the CLI bundle: ${detail}"
	PinnedHashMismatch(file) => "${file} does not match its SHA-256 in ${pin_path}"
	PinFile(pin_err) => "${pin_path}: ${format_pin_error(pin_err)}"
	PackagerBase(BaseUrlMissingVersion({ version, packager_version })) => "The base URL must end with /${version} so the packager URLs can point to msi-${packager_version} beside it"
	EmptyScaffoldManifest => "The scaffold manifest is empty"
	RustHostLibFailed(detail) => "Could not find the Rust host libraries: ${detail}"
	StepRunFailed({ label, detail }) => "${label}: ${detail}"
	StepExited({ label, status }) => "${label}: ${status}"
	FsFailed({ action, detail }) => "${action}: ${detail}"
}

main! = |raw_args| {
	args = if (raw_args.first() == Ok(OsStr.from_str("--"))) raw_args.drop_first(1) else raw_args
	sub = args.map(OsStr.display)
	match sub {
		["bump", version] => return bump_cmd!(version, "", "")
		["bump", version, latest, url] => return bump_cmd!(version, latest, url)
		["versions"] => return versions_cmd!()
		_ => {}
	}
	options = match Cli.parse_or_display_message(release_parser, args, OsStr.to_raw) {
		Ok(parsed) => parsed
		Err(Help(message)) | Err(Version(message)) => return Stdout.line!(message)
		Err(InvalidUsage(message)) => {
			Stderr.line!(message)?
			return Err(Exit(2))
		}
	}
	result : Try({}, ReleaseError)
	result = match (options.local, options.args) {
		(Bool.False, ["packager", version, out]) => if (options.packagers.is_empty()) packager_release!(version, out) else Err(PackagersNotAllowedForPackagerRelease)
		(Bool.True, [version, archive, out]) => release!(version, archive, "http://127.0.0.1:8000", out, options.packagers, Bool.True)
		(Bool.False, [version, archive, base, out]) => release!(version, archive, base.drop_suffix("/"), out, options.packagers, Bool.False)
		_ => Err(Usage)
	}
	match result {
		Ok({}) => Ok({})
		Err(problem) => {
			Stderr.line!(format_release_error(problem))?
			Err(Exit(1))
		}
	}
}

release! = |version, archive, base, output, packagers, local| {
	if (!valid_version(version)) return Err(InvalidReleaseVersion)
	if (!valid_url(base)) return Err(InvalidBaseUrl)
	if packagers.is_empty() {
		if (!local) return Err(MissingPackagersFlag)
		target = System.target!()
		match target.os() {
			MacOS(_) => {}
			_ => return Err(PackagersRequireMacOs)
		}
	}
	archive_name = Path.filename(Path.utf8(archive)).map_ok(Path.display) ? |_| MissingArchiveName
	if (!bundle_name(archive_name)) return Err(InvalidBundleName)
	out = absolute!(output)?
	if (Path.exists!(Path.utf8(out)) ?? Bool.False) return Err(OutputAlreadyExists(out))
	parent = Path.parent(Path.utf8(out)) ? |_| MissingOutputParent
	mkdir!(parent.display())?
	staging = Env.create_temp_dir_in!(parent, ".windows-release-") ? |error| CreateStagingFailed({ kind: "release", detail: Str.inspect(error) })
	result = assemble!(staging, version, base, archive, archive_name, out, packagers, local)
	Path.delete_all!(staging) ?? {}
	result
}

# Stage the six roc-windows-msi binaries for their own release, tagged
# msi-VERSION. Platform releases pin these files instead of rebuilding them.
packager_release! = |version, output| {
	if (!valid_version(version) or version.starts_with("v")) return Err(InvalidPackagerVersion)
	crate = cargo_version!()?
	if (version != crate) return Err(PackagerVersionMismatch({ crate, version }))
	target = System.target!()
	match target.os() {
		MacOS(_) => {}
		_ => return Err(PackagerReleaseRequiresMacOs)
	}
	out = absolute!(output)?
	if (Path.exists!(Path.utf8(out)) ?? Bool.False) return Err(OutputAlreadyExists(out))
	parent = Path.parent(Path.utf8(out)) ? |_| MissingOutputParent
	mkdir!(parent.display())?
	staging = Env.create_temp_dir_in!(parent, ".windows-msi-release-") ? |error| CreateStagingFailed({ kind: "packager", detail: Str.inspect(error) })
	result = stage_packagers!(staging.display(), version, out)
	Path.delete_all!(staging) ?? {}
	result
}

stage_packagers! = |work, version, out| {
	assets = "${work}/assets"
	mkdir!(assets)?
	for target in release_targets {
		build_packager!(target, work)?
		copy!("packaging/target/${target.rust}/release/roc-windows-msi${target.ext}", "${assets}/${packager_name(version, target)}")?
	}
	copy!("LICENSE", "${assets}/LICENSE-${version}.txt")?
	copy!("THIRD_PARTY_LICENSES.md", "${assets}/THIRD_PARTY_LICENSES-${version}.md")?
	Path.rename!(Path.utf8(assets), Path.utf8(out)) ? |error| PublishDirFailed({ kind: "packager", detail: Str.inspect(error) })
	Stdout.line!("Packager ${version} staged in ${out} for the msi-${version} release.").map_err(|error| StdoutFailed(Str.inspect(error)))
}

packager_name = |version, target| "roc-windows-msi-${version}-${target.system}${target.ext}"

cargo_version! = || {
	manifest = Path.read_utf8!(Path.utf8("packaging/Cargo.toml")) ? |error| ReadFileFailed({ what: "packaging/Cargo.toml", detail: Str.inspect(error) })
	match manifest.split_on("\n").keep_if(|line| line.starts_with("version = \"")) {
		[line, ..] => Ok(line.drop_prefix("version = \"").drop_suffix("\""))
		[] => Err(CargoManifestMissingVersion)
	}
}

valid_url = |base|
	(base.starts_with("https://") or base.starts_with("http://127.0.0.1:") or base.starts_with("http://localhost:")) and
		base.to_utf8().all(|byte| byte > 32 and byte < 127 and !['"', '\\', '$', '{', '}', '?', '#'].contains(byte))

valid_version = |version| {
	parts = version.drop_prefix("v").split_on("-")
	core = parts.first() ?? ""
	tail = Str.join_with(parts.drop_first(1), "-")
	match core.split_on(".") {
		[major, minor, patch] =>
			[major, minor, patch].all(|field| !field.is_empty() and field.to_utf8().all(is_digit)) and
				[major, minor, patch].any(|field| field.to_utf8().any(|byte| byte != '0')) and
					(parts.len() == 1 or tail.split_on(".").all(|field| !field.is_empty() and field.to_utf8().all(|byte| is_alphanumeric(byte) or byte == '-')))
		_ => Bool.False
	}
}

is_digit = |byte| byte >= '0' and byte <= '9'

is_alphanumeric = |byte| is_digit(byte) or (byte >= 'a' and byte <= 'z') or (byte >= 'A' and byte <= 'Z')

bundle_name = |name|
	name.ends_with(".tar.zst") and [43, 44].contains(name.drop_suffix(".tar.zst").count_utf8_bytes()) and
		name.drop_suffix(".tar.zst").to_utf8().all(is_alphanumeric)

assemble! = |staging, version, base, archive, archive_name, out, packagers, local| {
	work = staging.display()
	assets = "${work}/assets"
	mkdir!(assets)?
	# The release tag can already be a dotted version. Roc accepts one
	# MAJOR.MINOR.PATCH occurrence before the content hash in a URL.
	bundle_version = version.replace_each(".", "_")
	platform_name = "roc-native-windows-${bundle_version}-${archive_name}"
	copy!(archive, "${assets}/${platform_name}")?
	packager_entries = if (packagers.is_empty()) built_packagers!(work, assets, base)? else pinned_packagers!(assets, base, version, packagers, local)?
	copy!("LICENSE", "${assets}/LICENSE-${version}.txt")?
	copy!("THIRD_PARTY_LICENSES.md", "${assets}/THIRD_PARTY_LICENSES-${version}.md")?
	platform_url = "${base}/${platform_name}"
	target = System.target!()
	python = match target.os() {
		Windows(_) => "python"
		_ => "python3"
	}
	step!(cmd(python, ["scripts/release-examples.py", "--platform-url", platform_url, "--output", "${assets}/roc-windows-examples-${version}.zip"]), "stage the release examples")?
	cli_dir = "${work}/cli"
	mkdir!(cli_dir)?
	cli_entries = Path.list!(Path.utf8("cli")) ? |error| ReadFileFailed({ what: "cli/", detail: Str.inspect(error) })
	for file in cli_entries {
		name = Path.filename(file).map_ok(Path.display) ? |_| StampAssetsFailed
		if name.ends_with(".roc") and name != "test.roc" and name != "development.roc" {
			copy!("cli/${name}", "${cli_dir}/${name}")?
		}
	}
	copy!("LICENSE", "${cli_dir}/LICENSE")?
	copy!("THIRD_PARTY_LICENSES.md", "${cli_dir}/THIRD_PARTY_LICENSES.md")?
	var $scaffold_tracked = []
	for { example, .. } in Release.templates {
		manifest_path = "${example}/scaffold.txt"
		manifest_text = Path.read_utf8!(Path.utf8(manifest_path)) ? |error| ReadFileFailed({ what: manifest_path, detail: Str.inspect(error) })
		for raw_line in manifest_text.replace_each("\r\n", "\n").split_on("\n") {
			rel = raw_line.trim()
			if !rel.is_empty() and !rel.starts_with("#") {
				$scaffold_tracked = $scaffold_tracked.append("${example}/${rel}")
			}
		}
	}
	for file in Release.scaffold($scaffold_tracked) {
		dest = "${cli_dir}/${Release.staged(file)}"
		parent_dir = Path.parent(Path.utf8(dest)) ? |_| StampAssetsFailed
		mkdir!(parent_dir.display())?
		copy!(file.source, dest)?
	}
	roc = Env.var_str!("ROC_WINDOWS_ROC") ?? "roc"
	roc_version = (cmd(roc, ["version"]).capture!() ? |_| StampAssetsFailed).trim().drop_prefix("Roc compiler version ")
	bundle_source = Release.release_bundle({ version, platform_url, roc_version }, $scaffold_tracked)
	write!("${cli_dir}/Bundle.roc", bundle_source)?
	msi_source = Path.read_utf8!(Path.utf8("cli/Msi.roc")) ? |error| ReadFileFailed({ what: "cli/Msi.roc", detail: Str.inspect(error) })
	packager_source = "\trelease_packagers = [${Str.join_with(packager_entries, ", ")}]"
	patched_msi = msi_source.replace_each("\trelease_packagers = []", packager_source)
	if !patched_msi.contains(packager_source) {
		return Err(StampAssetsFailed)
	}
	write!("${cli_dir}/Msi.roc", patched_msi)?
	entry = "${cli_dir}/main.roc"
	# Test the stamped manifests and bundle CLI against platform/path rules.
	step!(cmd(roc, ["test", entry]), "check the release CLI and both scaffold manifests")?
	step!(cmd(roc, ["bundle", "--output-dir", assets, "main.roc"]).cwd(Path.utf8(cli_dir)), "bundle the installable release tool")?
	entries = Path.list!(Path.utf8(assets)) ? |error| ListAssetsFailed(Str.inspect(error))
	bundles = entries.keep_oks(|path| Path.filename(path).map_ok(Path.display)).keep_if(bundle_name)
	hashed_name = match bundles {
		[hashed] => hashed
		_ => return Err(ExpectedSingleCliBundle)
	}
	tool_name = "windows-${bundle_version}-${hashed_name}"
	Path.rename!(Path.utf8("${assets}/${hashed_name}"), Path.utf8("${assets}/${tool_name}")) ? |error| RenameCliBundleFailed(Str.inspect(error))
	Path.rename!(Path.utf8(assets), Path.utf8(out)) ? |error| PublishDirFailed({ kind: "release", detail: Str.inspect(error) })
	Stdout.line!("Release assets staged in ${out} with URLs under ${base}.").map_err(|error| StdoutFailed(Str.inspect(error)))
}

# A local preview built from the packager source, served beside the
# platform. Name the files by the version in packaging/Cargo.toml.
built_packagers! = |work, assets, base| {
	version = cargo_version!()?
	var $entries = []
	for target in release_targets {
		name = packager_name(version, target)
		destination = "${assets}/${name}"
		build_packager!(target, work)?
		copy!("packaging/target/${target.rust}/release/roc-windows-msi${target.ext}", destination)?
		bytes = Path.read_bytes!(Path.utf8(destination)) ? |error| ReadFileFailed({ what: destination, detail: Str.inspect(error) })
		$entries = $entries.append(packager_entry(target, "${base}/${name}", Crypto.SHA256.hash(bytes).to_hex()))
	}
	Ok($entries)
}

# The packager release pinned by SHA-256 in packaging/msi-release.sha256.
# A public release links to msi-VERSION beside its own tag. A local
# preview serves the same files beside the platform.
pinned_packagers! = |assets, base, version, packagers, local| {
	pin = read_pin!()?
	packager_base = if (local) base else packager_release_base(base, version, pin.version) ? |err| PackagerBase(err)
	var $entries = []
	for target in release_targets {
		name = packager_name(pin.version, target)
		file = "${packagers}/${name}"
		bytes = Path.read_bytes!(Path.utf8(file)) ? |error| ReadFileFailed({ what: "the pinned packager ${file}", detail: Str.inspect(error) })
		sha256 = Crypto.SHA256.hash(bytes).to_hex()
		if (!pin.files.any(|pinned| pinned.name == name and pinned.sha256 == sha256)) return Err(PinnedHashMismatch(file))
		if (local) copy!(file, "${assets}/${name}")?
		$entries = $entries.append(packager_entry(target, "${packager_base}/${name}", sha256))
	}
	Ok($entries)
}

packager_entry = |target, url, sha256| "{ system: \"${target.system}\", url: \"${url}\", sha256: \"${sha256}\" }"

pin_path = "packaging/msi-release.sha256"

read_pin! = || {
	text = Path.read_utf8!(Path.utf8(pin_path)) ? |error| ReadFileFailed({ what: pin_path, detail: Str.inspect(error) })
	parse_pin(text).map_err(|problem| PinFile(problem))
}

# `sha256sum` lines for the six packagers of one msi-VERSION release.
parse_pin : Str -> Try({ version : Str, files : List({ name : Str, sha256 : Str }) }, PinError)
parse_pin = |text| {
	var $files = []
	for line in text.split_on("\n").map(Str.trim).drop_if(Str.is_empty) {
		match line.split_on("  ") {
			[sha256, name] => if sha256.count_utf8_bytes() == 64 and sha256.to_utf8().all(is_hex) {
				$files = $files.append({ name, sha256 })
			} else {
				return Err(BadSha256(line))
			}
			_ => return Err(BadLineFormat(line))
		}
	}
	version = match $files.keep_if(|file| file.name.ends_with("-macos-arm64")) {
		[file] => file.name.drop_prefix("roc-windows-msi-").drop_suffix("-macos-arm64")
		_ => return Err(MissingMacosArm64)
	}
	if (!valid_version(version) or version.starts_with("v")) return Err(BadPackagerVersion)
	names = $files.map(|file| file.name)
	expected = release_targets.map(|target| packager_name(version, target))
	if (names.len() != expected.len() or !expected.all(|name| names.contains(name))) return Err(WrongPackagerSet(version))
	Ok({ version, files: $files })
}

is_hex = |byte| is_digit(byte) or (byte >= 'a' and byte <= 'f')

# A public platform release at .../download/VERSION links to the packager
# release at .../download/msi-PACKAGER_VERSION in the same repository.
packager_release_base : Str, Str, Str -> Try(Str, BaseUrlError)
packager_release_base = |base, version, packager_version|
	if (base.ends_with("/${version}")) Ok("${base.drop_suffix(version)}msi-${packager_version}") else Err(BaseUrlMissingVersion({ version, packager_version }))

bump_cmd! : Str, Str, Str => Try({}, _)
bump_cmd! = |version, latest, url| {
	plan = Release.bump_plan(version, latest)
	match plan {
		Err(NotAfter) if version == Release.dry_run => {
			Stdout.line!("dry-run ${version}: skipped bump comparison against ${latest}") ?? {}
			Ok({})
		}
		Err(NotAfter) => {
			Stderr.line!("release: ${version} must come after ${latest}") ?? {}
			Err(Exit(1))
		}
		Ok(FirstRelease) => {
			Stdout.line!("first release ${version}: no prior release to bump from") ?? {}
			Ok({})
		}
		Ok(NewBoundary) => {
			Stdout.line!("${version} crosses a breaking boundary from ${latest}: roc bump skipped") ?? {}
			Ok({})
		}
		Ok(Compare) => {
			if url.is_empty() {
				Stderr.line!("release: missing prior release URL for ${latest}") ?? {}
				return Err(Exit(1))
			}
			roc = Env.var_str!("ROC_WINDOWS_ROC") ?? "roc"
			args = if (version == Release.dry_run) ["bump", "--old", url, "platform/main.roc"] else ["bump", "--old", url, "--expect", version, "platform/main.roc"]
			out = Cmd.new(OsStr.from_str(roc)).args(args.map(OsStr.from_str)).inherit_stdio().run!()?
			if out.status == Exited(0) or version == Release.dry_run {
				Ok({})
			} else {
				Err(Exit(1))
			}
		}
	}
}

versions_cmd! : () => Try({}, _)
versions_cmd! = || {
	roc = Env.var_str!("ROC_WINDOWS_ROC") ?? "roc"
	for (label, prog, args) in [("roc", roc, ["version"]), ("rustc", "rustc", ["--version"]), ("zig", "zig", ["version"])] {
		val = Cmd.new(OsStr.from_str(prog)).args(args.map(OsStr.from_str)).capture!() ?? "unknown"
		Stdout.line!("${label}: ${val.trim()}") ?? {}
	}
	Ok({})
}

build_packager! = |target, work| {
	build = cmd("cargo", ["build", "--release", "--locked", "--manifest-path", "packaging/Cargo.toml", "--target", target.rust])
	if target.rust.ends_with("-linux-musl") {
		host_lib = cmd("rustc", ["--print", "target-libdir"]).capture!() ? |error| RustHostLibFailed(Str.inspect(error))
		linker = "${host_lib.trim()}/../bin/rust-lld"
		linux = build.env(OsStr.from_str(target.linker), OsStr.from_str(linker)).env("RUSTFLAGS", "-C linker-flavor=ld.lld")
		step!(linux, "cross-build MSI packager for ${target.system}")
	} else if target.zig.is_empty() {
		step!(build, "build MSI packager for ${target.system}")
	} else {
		linker = "${work}/link-${target.system}"
		write!(linker, linker_script(target.zig))?
		step!(cmd("/bin/chmod", ["700", linker]), "prepare the linker for ${target.system}")?
		full = absolute!(linker)?
		step!(build.env(OsStr.from_str(target.linker), OsStr.from_str(full)), "cross-build MSI packager for ${target.system}")
	}
}

# Rust's Windows GNU driver names the system libraries as if Clang were
# invoking a separately installed MinGW. Let Zig provide its bundled CRT.
linker_script = |triple|
	\\#!/bin/bash
	\\args=()
	\\for arg in "$@"; do
	\\  case "$arg" in
	\\    -nolibc|-lmsvcrt|-lmingwex|-lmingw32|--unwindlib=none) ;;
	\\    *) args+=("$arg") ;;
	\\  esac
	\\done
	\\exec zig cc -target ${triple} -lunwind "${"$"}{args[@]}"
	\\

cmd = |program, args| Cmd.new(OsStr.from_str(program)).args(args.map(OsStr.from_str))

step! = |command, label| {
	_ = Stdout.line!("+ ${label}")
	ran = command.inherit_stdio().run!() ? |error| StepRunFailed({ label, detail: Str.inspect(error) })
	if (ran.status == Exited(0)) Ok({}) else Err(StepExited({ label, status: Str.inspect(ran.status) }))
}

absolute! = |path| Path.absolute!(Path.utf8(path)).map_ok(Path.display).map_err(|error| FsFailed({ action: "Could not resolve ${path}", detail: Str.inspect(error) }))

mkdir! = |path| Path.create_all!(Path.utf8(path)).map_err(|error| FsFailed({ action: "Could not create ${path}", detail: Str.inspect(error) }))

copy! = |src, dst| Path.copy!(Path.utf8(src), Path.utf8(dst)).map_ok(|_| {}).map_err(|error| FsFailed({ action: "Could not copy ${src}", detail: Str.inspect(error) }))

write! = |path, text| Path.write_utf8!(Path.utf8(path), text).map_err(|error| FsFailed({ action: "Could not write ${path}", detail: Str.inspect(error) }))

expect valid_url("https://example.com/releases/v0.1.0") and valid_url("http://127.0.0.1:8000") and !valid_url("http://example.com")
expect bundle_name("G8hs34dPmXNywQPetPRm6j25gtaAG7gDrZ1AUk7qefnX.tar.zst") and !bundle_name("platform.tar.zst")
expect ["0.1.0", "v1.2.3", "0.1.0-rc.1"].all(valid_version)
expect ["", "latest", "0.0.0", "0.1.0/rc", "0.1.0-", "0.1.0-rc..1"].all(|version| !valid_version(version))

pin_fixture =
	\\aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa  roc-windows-msi-0.1.0-macos-arm64
	\\bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb  roc-windows-msi-0.1.0-macos-x64
	\\cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc  roc-windows-msi-0.1.0-windows-arm64.exe
	\\dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd  roc-windows-msi-0.1.0-windows-x64.exe
	\\eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee  roc-windows-msi-0.1.0-linux-arm64
	\\ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff  roc-windows-msi-0.1.0-linux-x64
	\\

expect parse_pin(pin_fixture).map_ok(|pin| pin.version) == Ok("0.1.0")
expect parse_pin(pin_fixture.replace_each("linux-x64", "linux-riscv")).is_err()
expect parse_pin(pin_fixture.replace_each("ffff", "FFFF")).is_err()
expect parse_pin("").is_err()
expect packager_release_base("https://github.com/o/r/releases/download/0.1.1", "0.1.1", "0.1.0") == Ok("https://github.com/o/r/releases/download/msi-0.1.0")
expect packager_release_base("https://example.com/assets", "0.1.1", "0.1.0").is_err()
