#!/usr/bin/env roc-stable
app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	roc: "0.1.0",
}

import cli.Cmd
import cli.OsStr
import cli.Path
import cli.Stderr
import cli.Stdout
import src/HostTestLock

## Run Rust host workspace tests, clippy checks, formatting checks, and
## optionally loom concurrency model tests.
##
##     blueprint run test-host            # fmt, clippy, unit tests across workspaces
##     blueprint run test-host -- --bench # also run loom concurrency model tests
main! : List(OsStr) => Try({}, _)
main! = |raw| {
	args = raw.map(OsStr.display).drop_if(|arg| arg == "--")
	if !HostTestLock.held!() {
		return HostTestLock.run!("scripts/host_tests.roc", raw.drop_if(|arg| OsStr.display(arg) == "--"))
	}
	match run!(args) {
		Ok({}) => Ok({})
		Err(problem) => {
			Stderr.line!("host-tests: ${problem}") ?? {}
			Err(Exit(1))
		}
	}
}

parse_bench : List(Str) -> Try(Bool, Str)
parse_bench = |args|
	match args {
		[] => Ok(Bool.False)
		["--bench"] => Ok(Bool.True)
		[other, ..] => Err("Unknown option ${Str.inspect(other)}; use --bench or no flags.")
	}

run! : List(Str) => Try({}, Str)
run! = |args| {
	bench = parse_bench(args)?
	step!("cargo", ["fmt", "--manifest-path", "host/Cargo.toml", "--all", "--check"])?
	step!("cargo", ["clippy", "--manifest-path", "host/Cargo.toml", "--locked", "--workspace", "--all-targets", "--", "-D", "warnings"])?
	step!("cargo", ["test", "--manifest-path", "host/Cargo.toml", "--locked", "--workspace"])?
	if bench {
		loom_args = ["test", "--manifest-path", "host/Cargo.toml", "--locked", "--release", "--target-dir", "host/target/loom", "-p", "host-handles", "--test", "loom"]
		step_with!(Cmd.new("cargo").args(loom_args.map(OsStr.from_str)).env("RUSTFLAGS", OsStr.from_str("--cfg loom")), "loom: host-handles")?
		reactor_manifest = Path.read_utf8!(Path.utf8("host/crates/host-reactor/Cargo.toml")) ?? ""
		reactor_scope = if (reactor_manifest.contains("[target.'cfg(loom)'.dependencies]")) [] else ["--lib"]
		reactor_loom = ["test", "--manifest-path", "host/Cargo.toml", "--locked", "--release", "--target-dir", "host/target/loom", "-p", "host-reactor"].concat(reactor_scope)
		step_with!(Cmd.new("cargo").args(reactor_loom.map(OsStr.from_str)).env("RUSTFLAGS", OsStr.from_str("--cfg loom")), "loom: host-reactor")?
	}
	step!("cargo", ["fmt", "--manifest-path", "packaging/Cargo.toml", "--check"])?
	step!("cargo", ["clippy", "--manifest-path", "packaging/Cargo.toml", "--locked", "--all-targets", "--", "-D", "warnings"])?
	step!("cargo", ["test", "--manifest-path", "packaging/Cargo.toml", "--locked"])?
	step!("cargo", ["fmt", "--manifest-path", "tests/cmd-fixtures/Cargo.toml", "--check"])?
	step!("cargo", ["clippy", "--manifest-path", "tests/cmd-fixtures/Cargo.toml", "--locked", "--all-targets", "--target-dir", "host/target/cmd-fixtures", "--", "-D", "warnings"])?
	for target in ["x86_64-pc-windows-gnullvm", "aarch64-pc-windows-gnullvm"] {
		step!("cargo", ["clippy", "--manifest-path", "host/Cargo.toml", "--locked", "--workspace", "--target", target, "--", "-D", "warnings"])?
	}
	Ok({})
}

step! : Str, List(Str) => Try({}, Str)
step! = |program, args| step_with!(Cmd.new(OsStr.from_str(program)).args(args.map(OsStr.from_str)), "${program} ${Str.join_with(args, " ")}")

step_with! : Cmd.Command, Str => Try({}, Str)
step_with! = |cmd, label| {
	Stdout.line!("+ ${label}") ?? {}
	output = cmd.inherit_stdio().run!() ? |err| "${label}: ${Str.inspect(err)}"
	if (output.status == Exited(0)) Ok({}) else Err("${label} exited with ${Str.inspect(output.status)}")
}

expect parse_bench([]) == Ok(Bool.False)
expect parse_bench(["--bench"]) == Ok(Bool.True)
expect parse_bench(["--bad"]).is_err()
