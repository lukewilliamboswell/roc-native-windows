## Pure checks shared by the gate, its examples and the roc-star suites.
CaptureCheck := [].{

	## Whether a Markdown file has a second-level heading with GitHub's anchor.
	has_section : Str, Str -> Bool
	has_section = |markdown, anchor|
		markdown.split_on("\n").keep_if(|line| line.starts_with("## ")).any(
			|line| {
				kept = line.drop_prefix("## ").trim().with_ascii_lowercased().to_utf8().keep_if(|b| (b >= 'a' and b <= 'z') or (b >= '0' and b <= '9') or b == ' ' or b == '-' or b == '_')
				Str.from_utf8_lossy(kept).replace_each(" ", "-") == anchor
			},
		)

	## A stale file or two runs targeting the same path must not satisfy a
	## missing recording. Report each path once, including duplicate paths.
	verify_capture_set : { ran : List(Str), found : List(Str) } -> List(Str)
	verify_capture_set = |{ ran, found }| {
		var $problems = []
		var $expected = Dict.empty()
		var $actual = Dict.empty()
		for path in ran {
			$expected = $expected.insert(path, ($expected.get(path) ?? 0.U64) + 1)
		}
		for path in found {
			$actual = $actual.insert(path, ($actual.get(path) ?? 0.U64) + 1)
		}
		var $seen = Set.empty()
		for path in ran.concat(found) {
			if !$seen.contains(path) {
				$seen = $seen.insert(path)
				expected = $expected.get(path) ?? 0
				actual = $actual.get(path) ?? 0
				if expected == 0 {
					$problems = $problems.append("Unexpected capture ${path}.")
				} else if actual == 0 {
					$problems = $problems.append("Missing capture ${path}.")
				} else if expected != 1 or actual != 1 {
					$problems = $problems.append("Duplicate capture path ${path}.")
				}
			}
		}
		$problems
	}
}

expect CaptureCheck.has_section("# T\n## Rows `copy`, twice!\n", "rows-copy-twice") and !CaptureCheck.has_section("# T\n### Rows\n", "rows")
expect CaptureCheck.verify_capture_set({ ran: ["b", "a"], found: ["a", "b"] }) == []
expect CaptureCheck.verify_capture_set({ ran: ["b", "b", "a"], found: ["c", "b"] }) == ["Duplicate capture path b.", "Missing capture a.", "Unexpected capture c."]
