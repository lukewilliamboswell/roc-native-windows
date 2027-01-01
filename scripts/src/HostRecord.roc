import cli.Path

## The fingerprint kept beside a built library, which says what it was made
## from. Without one the library is of unknown origin, and nothing uses it.
HostRecord := [].{

	## The fingerprint of the library, or an empty string.
	read! : { library : Str, record : Str } => Str
	read! = |{ library, record }| {
		present = Path.is_file!(Path.utf8(library)) ?? Bool.False
		if (present) (Path.read_utf8!(Path.utf8(record)) ?? "").trim() else ""
	}

	## Make the library again. The old record goes first and the new one comes
	## last and whole, so a build that stops in between leaves none.
	replace! : Str, Str, (() => Try({}, Str)) => Try({}, Str)
	replace! = |record, fingerprint, make!| {
		path = Path.utf8(record)
		if Path.exists!(path) ?? Bool.True {
			Path.delete!(path) ? |error| "could not delete ${record}: ${Str.inspect(error)}"
		}
		make!()?
		partial = "${record}.partial"
		Path.write_utf8!(Path.utf8(partial), "${fingerprint}\n") ? |error| "could not write ${partial}: ${Str.inspect(error)}"
		Path.rename!(Path.utf8(partial), path).map_err(|error| "could not write ${record}: ${Str.inspect(error)}")
	}

	## Self-check: a build that stops after writing the library leaves no record.
	check! : Str => Try(List(Str), Str)
	check! = |dir| {
		Path.create_all!(Path.utf8(dir)) ? |error| "could not create ${dir}: ${Str.inspect(error)}"
		library = "${dir}/libhost.a"
		record = "${dir}/libhost.fingerprint"
		write! = |text| Path.write_utf8!(Path.utf8(library), text).map_err(|error| "could not write ${library}: ${Str.inspect(error)}")
		HostRecord.replace!(record, "old", || write!("old"))?
		kept = HostRecord.read!({ library, record })
		stopped = HostRecord.replace!(
			record,
			"new",
			|| {
				write!("new")?
				Err("stopped")
			},
		)
		left = HostRecord.read!({ library, record })
		HostRecord.replace!(record, "new", || write!("new"))?
		made = HostRecord.read!({ library, record })
		Path.delete_all!(Path.utf8(dir)) ? |error| "could not delete ${dir}: ${Str.inspect(error)}"
		if kept == "old" and stopped == Err("stopped") and left == "" and made == "new" {
			Ok([])
		} else {
			Ok(["A host build that stops after its library was written leaves the record ${Str.inspect(left)}, and there must be none. Finished builds left ${Str.inspect(kept)} and ${Str.inspect(made)}."])
		}
	}
}
