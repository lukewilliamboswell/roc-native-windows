## The most that one test may use in every run but `check -- --bench`:
## processor time, and the time in which a test waits and has nothing to run.
TestCost := [].{
	Limits : { cpu_ms : U64, waited_ms : U64 }

	spec : Limits
	spec = { cpu_ms: 5000, waited_ms: 5000 }

	## One `roc test`, which only computes and has nothing to wait for.
	suite_cpu_ms : U64
	suite_cpu_ms = 15000

	## When one `roc test` is stopped, so that one that never ends is named.
	suite_ends_after_s : U64
	suite_ends_after_s = 120

	## The problem of a test that used more than its limits, or none.
	problem : Limits, Limits -> Try({}, Str)
	problem = |limits, used| {
		TestCost.cpu_problem(limits.cpu_ms, used.cpu_ms)?
		over("waited ${tenths(used.waited_ms)} s with nothing to run", used.waited_ms, limits.waited_ms)
	}

	cpu_problem : U64, U64 -> Try({}, Str)
	cpu_problem = |limit, used| over("used ${tenths(used)} s of processor time", used, limit)

	## Read the processor time from what `time -p` prints after a program's own output.
	timed_cpu_ms : Str -> Try(U64, [NoTimes])
	timed_cpu_ms = |text| {
		read = |name| {
			line = text.split_on("\n").keep_if(|item| item.starts_with("${name} ")).last() ?? ""
			match line.drop_prefix("${name} ").trim().split_on(".") {
				[whole, part] if part.count_utf8_bytes() == 2 => match (U64.from_str(whole), U64.from_str(part)) {
					(Ok(seconds), Ok(hundredths)) => Ok(seconds * 1000 + hundredths * 10)
					_ => Err(NoTimes)
				}
				_ => Err(NoTimes)
			}
		}
		Ok(read("user")? + read("sys")?)
	}
}

over : Str, U64, U64 -> Try({}, Str)
over = |did, spent, limit|
	if spent > limit {
		Err("${did}, and the limit is ${(limit // 1000).to_str()} s. Make the test faster, or put it behind `check -- --bench`.")
	} else {
		Ok({})
	}

tenths : U64 -> Str
tenths = |ms| "${(ms // 1000).to_str()}.${(ms % 1000 // 100).to_str()}"

expect TestCost.problem(TestCost.spec, { cpu_ms: 5000, waited_ms: 5000 }) == Ok({})
expect TestCost.problem(TestCost.spec, { cpu_ms: 5340, waited_ms: 9000 }) == Err("used 5.3 s of processor time, and the limit is 5 s. Make the test faster, or put it behind `check -- --bench`.")
expect TestCost.problem(TestCost.spec, { cpu_ms: 40, waited_ms: 5100 }) == Err("waited 5.1 s with nothing to run, and the limit is 5 s. Make the test faster, or put it behind `check -- --bench`.")
expect TestCost.timed_cpu_ms("All (2) tests passed.\nreal 7.97\nuser 7.29\nsys 0.05\n") == Ok(7340)
expect TestCost.timed_cpu_ms("real 1.00\n") == Err(NoTimes)
