import Release

## Check the same headers that roc uses to resolve roc-star suite dependencies.
StarPins := [].{
	source : Str -> Str
	source = |text| Str.join_with(text.split_on("\n").drop_if(|line| line.trim().starts_with("#")), "\n")

	pinned : Str -> Try(Str, [MissingOrAmbiguous])
	pinned = |blueprint| {
		var $stars = []
		for block in StarPins.source(blueprint).split_on("RocPackages([").drop_first(1) {
			entries = block.split_on("])").first() ?? ""
			for value in entries.split_on("\"") {
				if value.starts_with("https://github.com/lukewilliamboswell/roc-star/releases/download/") and value.ends_with(".tar.zst") {
					$stars = $stars.append(value)
				}
			}
		}
		match $stars {
			[url] => Ok(url)
			_ => Err(MissingOrAmbiguous)
		}
	}

	suite : Str -> Bool
	suite = |path|
		match path.split_on("/") {
			["tests", "star", _, "fixed.roc"] => Bool.True
			["tests", "star", _, name] | ["examples", _, "tests", "star", name] => name == "correctness.roc" or name == "perf.roc"
			_ => Bool.False
		}

	matches : Str, Str -> Bool
	matches = |text, url| Release.platform_of(StarPins.source(text)) == Ok(url)
}

expect {
	url = "https://github.com/lukewilliamboswell/roc-star/releases/download/example/A.tar.zst"
	pin = "RocPackages([\"${url}\"])"
	StarPins.pinned(pin) == Ok(url) and StarPins.pinned("${pin}\n${pin}") == Err(MissingOrAmbiguous)
		and StarPins.matches("app [target] { star: platform \"${url}\" }", url)
		and !StarPins.matches("# star: platform \"${url}\"\napp [target] { star: platform \"old\" }", url)
}
