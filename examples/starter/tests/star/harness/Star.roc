## Lightweight `roc-star`-shaped harness for pure state-machine correctness
## suites and repeatable performance workloads over domain logic packages.
Star := [].{

	## Summary of a single named property or benchmark case inside a suite.
	Case : { name : Str, iterations : U64 }

	## Top-level suite descriptor exported by a `tests/star/` entry file.
	Suite : { name : Str, kind : [Correctness, Perf], cases : List(Case) }

	## Deterministic Lehmer PRNG state (modulus 2^31 - 1) used to generate
	## reproducible action streams and benchmark inputs without host randomness.
	Rng : { state : U64 }

	## Create a deterministic generator from any seed; zero maps to a non-zero seed.
	seed_rng : U64 -> Rng
	seed_rng = |value| {
		reduced = value % 2_147_483_647
		{ state: if (reduced == 0) 1 else reduced }
	}

	## Advance the generator and return the next state and pseudorandom U64.
	next_u64 : Rng -> (Rng, U64)
	next_u64 = |rng| {
		next = (rng.state * 48_271) % 2_147_483_647
		({ state: next }, next)
	}

	## Draw a uniform index in `[0, bound)`. Returns 0 when `bound` is 0.
	next_bound : Rng, U64 -> (Rng, U64)
	next_bound = |rng, bound|
		if bound == 0 {
			(rng, 0)
		} else {
			(next_rng, value) = next_u64(rng)
			(next_rng, value % bound)
		}

	## Outcome of running a state-machine transition trace against an oracle.
	TraceResult : [Passed({ steps : U64 }), Failed({ step : U64, reason : Str })]

	## Summary returned by a pure benchmark workload execution.
	BenchmarkRun : { name : Str, iterations : U64, checksum : U64 }

	## Execute `steps` transitions starting from `initial`, generating each
	## action with `choose_action`, advancing the system under test and oracle
	## with `step`, and checking `check` after every transition.
	run_state_machine :
		{
			seed : U64,
			steps : U64,
			initial : state,
			choose_action : Rng, state -> (Rng, action),
			step : state, action -> state,
			check : state -> Try({}, Str),
		} -> TraceResult
	run_state_machine = |config| {
		choose_fn = config.choose_action
		step_fn = config.step
		check_fn = config.check
		var $rng = seed_rng(config.seed)
		var $state = config.initial
		match check_fn($state) {
			Err(reason) => return Failed({ step: 0, reason })
			Ok({}) => {}
		}
		var $i = 0.U64
		while $i < config.steps {
			(next_rng, action) = choose_fn($rng, $state)
			$rng = next_rng
			$state = step_fn($state, action)
			match check_fn($state) {
				Err(reason) => return Failed({ step: $i + 1, reason })
				Ok({}) => {}
			}
			$i = $i + 1
		}
		Passed({ steps: config.steps })
	}

	## Run a named benchmark workload `iterations` times and sum the returned
	## scalar checksums so dead-code elimination cannot discard the work.
	run_benchmark : { name : Str, iterations : U64, run : U64 -> U64 } -> BenchmarkRun
	run_benchmark = |spec| {
		run_fn = spec.run
		var $checksum = 0.U64
		var $i = 0.U64
		while $i < spec.iterations {
			$checksum = $checksum + run_fn($i)
			$i = $i + 1
		}
		{ name: spec.name, iterations: spec.iterations, checksum: $checksum }
	}
}

## A zero seed is normalized so the generator produces non-zero values.
expect {
	(_, first) = Star.next_u64(Star.seed_rng(0))
	first != 0
}

## Bounded draws stay strictly below the requested upper bound.
expect {
	(_, value) = Star.next_bound(Star.seed_rng(42), 7)
	value < 7
}
