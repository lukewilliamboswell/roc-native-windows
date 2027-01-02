# Roc compiler bugs and local workarounds

This file collects compiler defects that affect the Windows platform. Each
section has the failing command or reproducer, the Roc versions it was seen
with, the active workaround, and what removes it.

Each section starts with its `Name`, `Seen with`, and `Marked in` lines listing
every file that holds a `TODO(name)` mark (with `x2`, `x3`, etc. when a file
holds more than one). The `TODO(name)` comment is only a pointer: keep all
explanation here. The `pins` stage of `scripts/check_all.roc` compares this file
against `git grep --untracked -niI todo` and requires every compiler section to
include the Roc version pinned by `Blueprint.roc`.

## Large stores compile slowly with specialization

- Name: `slow-lambda-sets`
- Seen with: 0.1.0
- Marked in: `cli/BuildProfile.roc`, `scripts/build.roc`,
  `scripts/src/BuildProfile.roc`, `scripts/src/Repo.roc`
- Upstream: [roc#13412](https://github.com/roc-lang/roc/issues/13412),
  [roc#13413](https://github.com/roc-lang/roc/issues/13413).

`BuildProfile.specialization` passes `--specialize=no` in `--profile speed` to
avoid severe compile-time blowups in shared lambda-set solving and quadratic
`OrderedTable` copies under specialized speed builds on Roc 0.1.0.

Remove `--specialize=no` once a released Roc version builds the app and
fixture suite quickly and passes all allocation and growth bounds under
`--opt=speed --specialize=yes`.

## Specialized builds of some apps crash

- Name: `specialized-crashes`
- Seen with: 0.1.0
- Marked in: `cli/BuildProfile.roc`, `scripts/src/BuildProfile.roc`,
  `scripts/src/Repo.roc`
- Upstream: none found.

Some apps crash or run out of virtual memory in the Roc 0.1.0 compiler
(`post-check lambda_solve` / `post-check lir_gen` / `OutOfMemory` on
`examples/counter` and `tests/workers-fixture`) when built with `--specialize=yes`.
The `speed` build profile uses `--specialize=no` and `Repo.matrix_apps` omits
the specialized `examples/counter` and `tests/workers-fixture` builds until fixed.

## Specialized optimized builds can write the wrong cell

- Name: `specialized-wrong-write`
- Seen with: 0.1.0
- Marked in: `cli/BuildProfile.roc`, `scripts/src/BuildProfile.roc`
- Upstream: [roc#13391](https://github.com/roc-lang/roc/issues/13391),
  [roc#13663](https://github.com/roc-lang/roc/pull/13663) (merged after 0.1.0).

Under `--opt=speed` or `--opt=size` with `--specialize=yes` on Roc 0.1.0, a
specialized `List.map` writing through cell handles can corrupt sibling cells
without crashing. Keeping `--specialize=no` in `BuildProfile.specialization`
avoids the miscompilation until the fix lands in a release.

## An unspecialized build copies a list written through a generic record

- Name: `generic-record-write`
- Seen with: 0.1.0
- Marked in: `bench/tea/tests/specs/island.scm`, `platform/TeaRuntime.roc`
- Upstream: none found.

With `--specialize=no`, writing a field inside a generic record or tuple copies
that collection because the enclosing record is counted as holding another
reference. Boxing the store or annotating concrete record update paths limits
extra allocations; `bench/tea/tests/specs/island.scm` marks the tolerance while
`--specialize=no` remains active.

## `Dict.remove` copies the dictionary and retains removed values under `--specialize=no`

- Name: `dict-remove-retains-values`
- Seen with: 0.1.0
- Marked in: `platform/StreamRemap.roc`, `platform/TeaRuntime.roc`
- Upstream: [roc#13087](https://github.com/roc-lang/roc/issues/13087).

Under `--opt=speed --specialize=no`, calling `Dict.remove` in a loop copies
the backing dictionary and retains removed handler/resource values until a
later mutation replaces the backing array. Using `dict.update(key, |_| Err(Missing))`
keeps unique ownership so file/resource handles drop immediately. Restore direct
`.remove` calls once `roc#13087` is resolved in the pinned compiler.

## Formatting can move a rigid requirement into a parser ambiguity

- Name: `fmt-requires`
- Seen with: 0.1.0
- Marked in: `platform/main.roc`
- Upstream: none found.

`roc fmt` sorts the entries of a platform `requires` block alphabetically.
Moving `[Store : st] for main : ...` below `grants : ...` triggers a parser
ambiguity on `unexpected type syntax, expected function arrow` in Roc 0.1.0.
Keep the `[Store : st]` alias first until `roc fmt` preserves or parses that
form in any order.

## Open top-level records and functions re-evaluate per use

- Name: `open-top-level`
- Seen with: 0.1.0
- Marked in: `tests/star/tea/perf.roc`
- Upstream: [roc#13549](https://github.com/roc-lang/roc/pull/13549) (merged
  after 0.1.0).

Unannotated open top-level records in Roc 0.1.0 behave as polymorphic
thunks and re-evaluate for each call site. Add explicit concrete annotations or
remove the workaround once a compiler containing `roc#13549` is pinned.

## `roc glue` diverges in memory on the expanded platform graph

- Name: `glue-memory-divergence`
- Seen with: 0.1.0
- Marked in: `scripts/build.roc`, `scripts/check_all.roc`
- Upstream: none found.

Invoking `roc glue host/glue/RustGlue.roc <dir> platform/main.roc` on Roc
`0.1.0` diverges in memory (~1.9 GB in 15s, ~24 GB in 54s) inside the compiler
frontend before `make_glue` runs across the expanded `tea-peer` `platform/main.roc`
graph (confirmed across `inlined Step`, `separated grants`, and no-op
`make_glue` probes, whereas minimal platforms finish in `<2s`).

Until a compiler release fixes `roc glue` on the full platform graph, the
default `glue --check` path verifies deterministic bidirectional ABI symbol
parity between every `provides` and `hosted` entry in `platform/main.roc` and
`host/src/roc_platform_abi.rs`, and invokes `scripts/check_glue.roc` (with a
60s timeout) only when `--run-roc-glue` (or `ROC_WINDOWS_RUN_GLUE=1`) is passed.

## Interpreter builds on Windows fail in `lld-link` with duplicate `dllimport` symbols

- Name: `interpreter-dllimport`
- Seen with: 0.1.0
- Marked in: `scripts/src/Repo.roc`
- Upstream: none found.

Building Windows apps with `--opt=interpreter` on `x64mingw` fails in `lld-link`
with `duplicate symbol: __declspec(dllimport) ... defined at libhost.a(kernel32.dll)`
when linking the interpreter runtime against `libhost.a` and Zig's MinGW CRT
(failing command: `roc build examples/counter/src/main.roc --target=x64mingw --opt=interpreter --specialize=no`).

`Repo.matrix_apps` marks `interpreter` builds on `examples/counter` and
`tests/workers-fixture` as broken until the `0.1.0` interpreter Windows link
line avoids duplicating `dllimport` entries already present in `libhost.a`.

