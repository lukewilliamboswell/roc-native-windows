## The checkout and release bundles both import the starter as source.
## Hide manual listing boundaries and the platform's own `TODO(name)` marks
## when writing a project, preserving all other text including indentation,
## line endings and a final newline.
Scaffold := [].{
	source : Str, Str -> Str
	source = |text, comment| {
		lines = text.split_on("\n").drop_if(
			|line| {
				marker = line.trim()
				if marker.starts_with("${comment} TODO(") and marker.ends_with(")") {
					return Bool.True
				}
				if !marker.ends_with("[]") {
					return Bool.False
				}
				match marker.split_first("::") {
					Ok({ before, after }) if before == "${comment} tag" or before == "${comment} end" => {
						name = after.drop_suffix("[]")
						!name.is_empty() and name.to_utf8().all(|b| b > ' ' and b != '[' and b != ']')
					}
					_ => Bool.False
				}
			},
		)
		Str.join_with(lines, "\n")
	}
}

## Remove only entire tag lines, including nested tags and indented ones.
expect Scaffold.source("# tag::outer[]\n\t# tag::a-b[]\n\tbody\n\t# end::a-b[]\n# end::outer[]\n", "#") == "\tbody\n"

## An app author gets no mark for a workaround they cannot look up.
expect Scaffold.source("# TODO(omitted-signals)\n\t# TODO(a-b)\nbody\n# TODO: mine\n", "#") == "body\n# TODO: mine\n"

## The marker must use the right comment prefix and contain just a tag.
expect {
	original = "x # tag::inline[]\n# tag::[]\n# tag::two words[]\n# end::foo[] trailing\n; tag::spec[]\n"
	Scaffold.source(original, "#") == original
}

## A spec can supply a listing too, including in a CRLF checkout.
expect Scaffold.source("; tag::steps[]\r\n(steps)\r\n; end::steps[]\r\nlast", ";") == "(steps)\r\nlast"
