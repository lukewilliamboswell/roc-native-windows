# Development environment and tasks for roc-native-windows, realised by roc-blueprint.
#
#     blueprint run check                  # the pull-request gate
#     blueprint run check -- --smoke       # a quick subset for work in flight
#     blueprint run build                  # Rust host, runtime inputs, examples and fixture apps
#     blueprint run example -- counter     # start one example
#     blueprint run test-star              # roc-star suites (tea, ui, viz, services, examples)
#     blueprint run bench-star             # roc-star scaling benchmarks
#     blueprint run test-models            # Quint model simulations and capture validation
#     blueprint run bundle                 # the platform bundle in dist/platform/<hash>.tar.zst
#     blueprint tasks                      # list every task
#     blueprint update                     # refresh Blueprint.lock
app [config] { pf: platform "https://github.com/lukewilliamboswell/roc-blueprint/releases/download/0.16.0/AaHvGQD7YiPWwCoFP2yodtMvyXCX7paXPngb6gCFCtG3.tar.zst" }

import pf.Recipes

tooling = { compiler: "0.1.0" }

roc_stable_program = Fetch("roc-stable", Recipes.roc_release(tooling.compiler))

roc_program = Fetch("roc", Recipes.roc_release(tooling.compiler))

docs_tool = Recipes.file("https://github.com/lukewilliamboswell/roc-automation/releases/download/tools-0.14.0/roc-docs-{system}")

policy_tool = Recipes.file("https://github.com/lukewilliamboswell/roc-automation/releases/download/tools-0.14.0/roc-policy-{system}")

release_package_tool = Recipes.file("https://github.com/lukewilliamboswell/roc-automation/releases/download/tools-0.14.0/release-package-{system}")

quint_evaluator_tool = |system|
	match system {
		"aarch64-darwin" => Archive("https://github.com/quint-co/quint/releases/download/evaluator/v0.8.0/quint_evaluator-aarch64-apple-darwin.tar.gz", TarGz, "quint_evaluator")
		"aarch64-linux" => Archive("https://github.com/quint-co/quint/releases/download/evaluator/v0.8.0/quint_evaluator-aarch64-unknown-linux-gnu.tar.gz", TarGz, "quint_evaluator")
		"x86_64-linux" => Archive("https://github.com/quint-co/quint/releases/download/evaluator/v0.8.0/quint_evaluator-x86_64-unknown-linux-gnu.tar.gz", TarGz, "quint_evaluator")
		"x86_64-windows" => Archive("https://github.com/quint-co/quint/releases/download/evaluator/v0.8.0/quint_evaluator-x86_64-pc-windows-msvc.zip", Zip, "quint_evaluator.exe")
		_ => Unavailable
	}

# The compiler-pin rules `check`'s `pins` stage enforces with roc-policy,
# roc-automation's source-policy utility: every script under scripts/ pins
# `roc-stable`, nothing the package compiler builds pins a compiler, and every
# example and fixture names the platform by its checkout path, rewritten to the
# release URL in each app archive.
repository_policy = {
	schema_version: 2,
	roots: ["platform", "examples", "bench", "host/glue", "cli", "scripts", "tests"],
	exclude: ["**/.windows/**", "**/node_modules/**", "build/**", "host/target/**", "packaging/target/**"],
	profiles: [{ name: "repository", path: "scripts/repository-policy.roc.txt", definition: "profile", sha256: "890255cf8c8e80d4949f808802236ff65ec47490554bb66c7cb92ff67380c647" }],
	rules: [{ id: "tooling/pin", kind: CompilerPin, include: ["scripts/**/*.roc"], value: tooling.compiler }],
	overrides: [],
}

config = [
	Name("roc-native-windows"),
	Systems(["aarch64-darwin", "aarch64-linux", "x86_64-linux", "x86_64-windows"]),
	# Repository scripts run with roc-stable. Their child processes use
	# roc to build apps and generate bindings. Both use the same release.
	Environment(
		"release",
		[
			Programs([
				roc_stable_program,
				roc_program,
			]),
		],
	),
	Environment(
		"dev",
		[
			Extend("release"),
			Programs([
				Fetch("roc-policy", policy_tool),
				Fetch("release-package", release_package_tool),
				Fetch("quint_evaluator", quint_evaluator_tool),
			]),
			RocPackages([
				"https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
				"https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
				"https://github.com/lukewilliamboswell/roc-zip/releases/download/0.3.0-rc4/7KtXa6LGYfVGZK5kDMtkHeumUJywvSR15YdQoRvfzxg1.tar.zst",
				"https://github.com/niclas-ahden/roc-crc32/releases/download/2.0.1/GVgp4MNmCBjdtJg8j2gBdsrdsKKyx4huzRz7ZtbRaYvJ.tar.zst",
				"https://github.com/lukewilliamboswell/roc-deflate/releases/download/0.6.0-rc1/2VEuxTntQvoRYzwwhGU22yHUiiC3cAgR1XyKajLw2Gpy.tar.zst",
				"https://github.com/lukewilliamboswell/weaver/releases/download/0.10.0/7CdYzjBAJmprmnK45oTpmH6BXt76ZASN2Ck5uZQEoWsK.tar.zst",
				"https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
				"https://github.com/lukewilliamboswell/rocsat/releases/download/0.0.2/3vAUWAXKSUvBxELd63BG4FjmGjgrJoHscu2GVFQTHhu.tar.zst",
				"https://github.com/lukewilliamboswell/roc-fuzz/releases/download/0.7.0/HBigHQhVZWEF2EkLxpYK35u8P6UNsAmPYxpNFTxXK1Br.tar.zst",
				"https://github.com/lukewilliamboswell/roc-ansi/releases/download/0.13.3/BioPdu7WjVhTB2j1HaomKMi8htxsuwqwr79GbXY5nAUf.tar.zst",
				"https://github.com/roc-lang/path/releases/download/4.0.0/7YfABZPwJAXtLBY2vm8FqMyGAtNxncCJ65HdNKHFGNnE.tar.zst",
				"https://github.com/lukewilliamboswell/roc-graph-layout/releases/download/0.4.0/layout-21Hp5xxSFLU3WN25NxREEzxZ8JHqEBTt9j3VNRJkLCL4.tar.zst",
				"https://github.com/lukewilliamboswell/roc-cbor/releases/download/0.6.4-rc.1/32L5k5DXadhmQePQrTHxBbc2hnjPCMgB8mHp7xEDvcX.tar.zst",
				"https://github.com/lukewilliamboswell/roc-parser/releases/download/8.0.0/QPjv6NUUjYwRwr35Xfj1pjfTLRMre7ZnWq2zyQpxs7M.tar.zst",
				"https://github.com/roc-lang/unicode/releases/download/4.3.3/AJfFMmhvmbgn7THAF1E1sofC3dZaVWPFmVV7GH8Bc7k7.tar.zst",
			]),
			Expect(["cargo", "rustc", "zig"]),
		],
	),
	Environment("docs", [Programs([Fetch("roc-docs", docs_tool)])]),
	Environment(
		"github",
		[
			Programs([roc_stable_program]),
			RocPackages([
				"https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
				"https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
			]),
			Expect(["gh"]),
		],
	),
	Environment("nightly", [Expect(["roc-nightly"])]),
	Shell("default", [Use("dev")]),
	Task("check", [Use("dev"), Run(["roc-stable", "scripts/check_all.roc", "--"])]),
	Task("captures", [Use("dev"), Run(["roc-stable", "scripts/captures.roc", "--"])]),
	Task("test-star", [Use("dev"), Run(["roc-stable", "scripts/star.roc", "--", "test"])]),
	Task("bench-star", [Use("dev"), Run(["roc-stable", "scripts/star.roc", "--", "bench"])]),
	Task("bench-viz", [Use("dev"), Run(["roc-stable", "scripts/build.roc", "--", "bench-viz"])]),
	Task("prepare-star", [Use("dev"), Run(["roc-stable", "scripts/star.roc", "--", "prepare"])]),
	Task("test-host", [Use("dev"), Run(["roc-stable", "scripts/host_tests.roc", "--"])]),
	Task("test-native", [Use("dev"), Run(["roc-stable", "scripts/build.roc", "--", "test-native"])]),
	Task("test-native-verify", [Use("dev"), Run(["roc-stable", "scripts/build.roc", "--", "test-native-verify"])]),
	Task("viz-dce", [Use("dev"), Run(["python", "scripts/check-viz-dce.py"])]),
	Task("bench", [Use("release"), Run(["roc-stable", "scripts/bench.roc", "--"])]),
	Task("test-accessibility", [Use("release"), Run(["roc-stable", "scripts/build.roc", "--", "test-accessibility"])]),
	Task("test-models", [Use("dev"), Run(["roc-stable", "scripts/models.roc", "--"])]),
	Task("build", [Use("dev"), Run(["roc-stable", "scripts/build.roc", "--"])]),
	Task("example", [Use("dev"), Run(["roc-stable", "scripts/build.roc", "--", "run"])]),
	Task("bundle", [Use("dev"), Run(["roc-stable", "scripts/bundle.roc", "--"])]),
	Task("packager", [Use("dev"), Run(["cargo", "build", "--locked", "--release", "--manifest-path", "packaging/Cargo.toml"])]),
	Task("release", [Use("dev"), Run(["roc-stable", "scripts/release.roc", "--"])]),
	Task("serve", [Use("release"), Run(["roc-stable", "scripts/serve.roc", "--"])]),
	Task("workflow", [Use("github"), Run(["roc-stable", "scripts/workflow.roc", "--"])]),
	Task("docs", [Use("docs"), Run(["roc-docs", "build", "--workspace", ".", "--pdf-filename", "roc-native-windows.pdf", "--site-url", "https://lukewilliamboswell.github.io/roc-native-windows/", "--repository-url", "https://github.com/lukewilliamboswell/roc-native-windows"])]),
	Task("docs-api", [Use("release"), Run(["roc", "docs", "--output=.docs-out/site/api", "--search-config=docs/search-config.tsv", "platform/main.roc"])]),
	Task("docs-path", [Use("docs"), Run(["sh", "-c", "realpath \"$(command -v roc-docs)\""])]),
]
