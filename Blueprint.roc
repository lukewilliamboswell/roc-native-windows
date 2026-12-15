app [config] { pf: platform "https://github.com/lukewilliamboswell/roc-blueprint/releases/download/0.15.0/5giAmGTfXJEHeG1gewGLv1fCGsF8cWowLJLkk7qij9di.tar.zst" }

import pf.Recipes

tooling = { compiler: "0.1.0" }

docs_tool = Recipes.file("https://github.com/lukewilliamboswell/roc-automation/releases/download/tools-0.14.0/roc-docs-{system}")

config = [
	Name("roc-native-windows"),
	Systems(["aarch64-darwin", "aarch64-linux", "x86_64-linux", "x86_64-windows"]),
	# Repository scripts run with roc-stable. Their child processes use
	# roc to build apps and generate bindings. Both use the same release.
	Environment(
		"release",
		[
			Programs([
				Fetch("roc-stable", Recipes.roc_release(tooling.compiler)),
				Fetch("roc", Recipes.roc_release(tooling.compiler)),
			]),
		],
	),
	Environment(
		"dev",
		[
			Extend("release"),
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
				"https://github.com/lukewilliamboswell/roc-cbor/releases/download/0.6.3/J3xX4n61WoMZKK3tdWTnZBdKaVbi8SvXvmtC5i3qDAER.tar.zst",
				"https://github.com/lukewilliamboswell/roc-parser/releases/download/6.0.0-rc.5/822J9njyNR1vgyX1KG4ck496dBx3AnLfvn2zHXn15Ksw.tar.zst",
				"https://github.com/roc-lang/unicode/releases/download/4.3.3/AJfFMmhvmbgn7THAF1E1sofC3dZaVWPFmVV7GH8Bc7k7.tar.zst",
			]),
			Expect(["cargo", "rustc", "zig"]),
		],
	),
	Environment("docs", [Programs([Fetch("roc-docs", docs_tool)])]),
	Shell("default", [Use("dev")]),
	Task("check", [Use("dev"), Run(["roc-stable", "scripts/build.roc", "--", "check"])]),
	Task("test-star", [Use("dev"), Run(["roc-stable", "scripts/build.roc", "--", "test-star"])]),
	Task("bench-viz", [Use("dev"), Run(["roc-stable", "scripts/build.roc", "--", "bench-viz"])]),
	Task("prepare-star", [Use("dev"), Run(["roc-stable", "scripts/build.roc", "--", "prepare-star"])]),
	Task("test-native", [Use("dev"), Run(["roc-stable", "scripts/build.roc", "--", "test-native"])]),
	Task("test-native-verify", [Use("dev"), Run(["roc-stable", "scripts/build.roc", "--", "test-native-verify"])]),
	Task("viz-dce", [Use("dev"), Run(["python", "scripts/check-viz-dce.py"])]),
	Task("bench", [Use("release"), Run(["roc-stable", "scripts/bench.roc", "--"])]),
	Task("test-accessibility", [Use("release"), Run(["roc-stable", "scripts/build.roc", "--", "test-accessibility"])]),
	Task("test-models", [Use("release"), Run(["roc-stable", "scripts/models.roc", "--"])]),
	Task("build", [Use("dev"), Run(["roc-stable", "scripts/build.roc", "--", "build"])]),
	Task("example", [Use("dev"), Run(["roc-stable", "scripts/build.roc", "--", "run"])]),
	Task("bundle", [Use("dev"), Run(["roc-stable", "scripts/build.roc", "--", "bundle"])]),
	Task("packager", [Use("dev"), Run(["cargo", "build", "--locked", "--release", "--manifest-path", "packaging/Cargo.toml"])]),
	Task("release", [Use("release"), Run(["roc-stable", "scripts/release.roc", "--"])]),
	Task("serve", [Use("release"), Run(["roc-stable", "scripts/serve.roc", "--"])]),
	Task("docs", [Use("docs"), Run(["roc-docs", "build", "--workspace", ".", "--pdf-filename", "roc-native-windows.pdf", "--site-url", "https://lukewilliamboswell.github.io/roc-native-windows/", "--repository-url", "https://github.com/lukewilliamboswell/roc-native-windows"])]),
	Task("docs-api", [Use("release"), Run(["roc", "docs", "--output=.docs-out/site/api", "--search-config=docs/search-config.tsv", "platform/main.roc"])]),
	Task("docs-path", [Use("docs"), Run(["sh", "-c", "realpath \"$(command -v roc-docs)\""])]),
]
