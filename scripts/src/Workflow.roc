import cli.Env
import cli.Path
import Bundle
import Command

## The GitHub Actions workflow `init` writes at `.github/workflows/release.yml`.
Workflow := [].{

	path : Str
	path = ".github/workflows/release.yml"

	nightly : Str -> Str
	nightly = |roc_version| if (roc_version == "development") "" else roc_version

	text! : () => Try(Str, [ToolInstallManifestMissing])
	text! = || {
		url = release_url!(Bundle.version)?
		Ok(Workflow.for_release(Bundle.version, Bundle.roc_version, url))
	}

	installed_hash : Str -> Try(Str, [ToolInstallManifestMissing])
	installed_hash = |manifest|
		match manifest.split_on("\n") {
			["roc-install-manifest 2", "kind executable", _, hash_line, _, ""] =>
				match hash_line.drop_prefix("hash ").split_on(":") {
					[length, hash] if hash_line.starts_with("hash ") and length == hash.count_utf8_bytes().to_str() and hash.count_utf8_bytes() >= 32 and hash.count_utf8_bytes() <= 44 and List.all(hash.to_utf8(), |byte| "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz".to_utf8().contains(byte)) => Ok(hash)
					_ => Err(ToolInstallManifestMissing)
				}
			_ => Err(ToolInstallManifestMissing)
		}

	for_release : Str, Str, Str -> Str
	for_release = |version, roc_version, tool_url| {
		tag = Workflow.nightly(roc_version)
		checkout = setup(if (tag.is_empty()) "''" else tag, tool_url)
		\\# Written by `${Command.tool_name} init` (roc-native-windows ${version}).
		\\name: Release
		\\
		\\on:
		\\  push:
		\\    tags: ['v*']
		\\  workflow_dispatch:
		\\    inputs:
		\\      version:
		\\        description: The version to package, such as 1.2.0
		\\        required: true
		\\        type: string
		\\
		\\permissions: {}
		\\
		\\concurrency:
		\\  group: release-\${{ github.ref }}
		\\  cancel-in-progress: false
		\\
		\\env:
		\\  APP_DIR: .
		\\
		\\jobs:
		\\  test:
		\\    name: Run the tests
		\\    runs-on: windows-2022
		\\    timeout-minutes: 30
		\\    permissions:
		\\      contents: read
		\\    steps:
		\\${checkout}
		\\      - name: Test
		\\        working-directory: \${{ env.APP_DIR }}
		\\        run: ${Command.tool_name} test --profile speed
		\\      - name: Check declared examples
		\\        if: hashFiles(format('{0}/tests/star/correctness.roc', env.APP_DIR)) != ''
		\\        working-directory: \${{ env.APP_DIR }}
		\\        run: ${Command.tool_name} star --check
		\\
		\\  package:
		\\    name: Package the app
		\\    needs: test
		\\    runs-on: ubuntu-24.04
		\\    timeout-minutes: 45
		\\    permissions:
		\\      contents: read
		\\    steps:
		\\${checkout}
		\\      - name: Check sources, app inputs and specs
		\\        working-directory: \${{ env.APP_DIR }}
		\\        run: ${Command.tool_name} test --check --skip-expects
		\\      - name: Package
		\\        working-directory: \${{ env.APP_DIR }}
		\\        env:
		\\          RELEASE_VERSION: \${{ inputs.version }}
		\\        run: ${Command.tool_name} ci package
		\\      - uses: actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9 # v7.0.2
		\\        with:
		\\          name: app
		\\          path: \${{ env.APP_DIR }}/dist/*
		\\          if-no-files-found: error
		\\
		\\  release:
		\\    name: Attach packages to the release
		\\    needs: package
		\\    if: github.event_name == 'push'
		\\    runs-on: ubuntu-24.04
		\\    timeout-minutes: 15
		\\    permissions:
		\\      contents: write
		\\    steps:
		\\${checkout}
		\\      - uses: actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333 # v8.0.2
		\\        with:
		\\          name: app
		\\          path: \${{ env.APP_DIR }}/dist
		\\      - name: Attach
		\\        working-directory: \${{ env.APP_DIR }}
		\\        env:
		\\          GH_TOKEN: \${{ github.token }}
		\\        run: ${Command.tool_name} ci release
		\\
	}
}

release_url! : Str => Try(Str, [ToolInstallManifestMissing])
release_url! = |version| {
	if version == "development" {
		return Ok("REPLACE_WITH_WINDOWS_TOOL_BUNDLE_URL")
	}
	exe = Env.exe_path!() ? |_| ToolInstallManifestMissing
	bin = Path.parent(exe) ? |_| ToolInstallManifestMissing
	entry = Path.parent(bin) ? |_| ToolInstallManifestMissing
	manifest = Path.read_utf8!(entry.join("install.manifest")) ? |_| ToolInstallManifestMissing
	hash = Workflow.installed_hash(manifest)?
	base_url = Str.join_with(Bundle.platform_url.split_on("/").drop_last(1), "/")
	Ok("${base_url}/${Bundle.tool_prefix}${hash}.tar.zst")
}

setup : Str, Str -> Str
setup = |nightly_tag, tool_url|
	\\      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
	\\        with:
	\\          persist-credentials: false
	\\      - uses: lukewilliamboswell/roc-automation/actions/setup-roc-nightly@c554614bc0fe370558c10845ba94e9ef355fe11e
	\\        with:
	\\          nightly-tag: ${nightly_tag}
	\\          cache: 'false'
	\\      - name: Install the app tool
	\\        run: roc install windows '${tool_url}'

expect [Workflow.nightly("nightly-2026-11-14-a87808d"), Workflow.nightly("development"), Workflow.nightly("0.1.0")] == ["nightly-2026-11-14-a87808d", "", "0.1.0"]

expect {
	text = Workflow.for_release("0.2.0", "0.1.0", "https://example.com/0.2.0/windows-0_2_0-Abc.tar.zst")
	lines = text.split_on("\n")
	text.starts_with("# Written by `${Command.tool_name} init` (roc-native-windows 0.2.0).\n")
		and lines.keep_if(|line| line == "          nightly-tag: 0.1.0").len() == 3
		and lines.keep_if(|line| line.trim().starts_with("- uses:")).all(|line| line.split_on("@").last().map_ok(|pin| (pin.split_on(" ").first() ?? "").count_utf8_bytes()) == Ok(40))
}

expect {
	hash = "FqYCq43UErpAJ4PRCQdgJvYRwSpQC5Tn5WHMPDzChPgV"
	manifest = "roc-install-manifest 2\nkind executable\nurl 9:localhost\nhash 44:${hash}\ncompiler_version 5:0.1.0\n"
	Workflow.installed_hash(manifest) == Ok(hash)
		and Workflow.installed_hash(manifest.replace_each("hash 44:", "hash 43:")) == Err(ToolInstallManifestMissing)
}
