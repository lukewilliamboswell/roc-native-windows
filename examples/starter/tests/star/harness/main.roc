## Minimal local suite platform for `tests/star/` correctness and performance
## suites. Runs with `roc check` and `roc test` with no network access.
platform ""
	requires {
		suite : Star.Suite
	}
	exposes [Star]
	packages {}
	provides {}
	targets: {}

import Star
