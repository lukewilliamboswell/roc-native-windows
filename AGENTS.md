# Working in this repository

`roc-native-windows` is a Roc platform for native Windows desktop apps: a Rust
Win32, Direct2D, Direct3D 11, and UI Automation host (`host/`), driven by the
`roc-signals` engine (`platform/`), with a modular app CLI (`cli/main.roc`) and
MSI packager (`packaging/`).

## The gate

Pull-request CI runs `blueprint run check -- --smoke` on Windows (`windows-2025`),
compiling the native `x64mingw` host and running fast checks across every
script and package pin. The full gate is `blueprint run check` with Roc `0.1.0`
and Zig `0.17.1` pinned in `Blueprint.roc`, which CI runs in `.github/workflows/deep.yml`:

- `pins`: `roc-policy check` and `roc-policy check-pins`, stray pin bans, package
  pin consistency across `platform/main.roc` and apps, `UPSTREAM_COMPILER_BUGS.md`
  `TODO(name)` audit, and `roc-star` pins.
- `engine`: `Signals` / `Layout` facades (`scripts/build.roc -- engine --check`)
  and `SignalsUi` / `TeaUi` parity (`scripts/ui_gen.roc -- --check`).
- `fmt`: `roc fmt --check` over platform, examples, benches, CLI, and fixtures,
  plus `roc-stable fmt --check` over `scripts/`.
- `scripts`: `roc-stable test` on `scripts/src/test.roc` and all `scripts/*.roc`,
  `HostRecord` checks, and `scripts/test_check_observatory.py`.
- `specs`: scenario spec syntax validation (`Spec.spec_parse` / `SpecFile.parse`).
- `manual`: platform documentation and `roc docs` hygiene (`scripts/build.roc -- check-docs`).
- `glue`: committed ABI check (`scripts/check_glue.roc`).
- `build`: host libraries (`x64mingw`, `arm64mingw`), Zig CRT/runtime staging,
  examples, benches, fixtures, and optimized shipping PE dead-code-elimination
  checks (`check_linked_features!`).
- `tool`: `cli/Bundle.roc`, `cli/Queries.roc`, `cli/HostName.roc`, and byte-identical
  parity of the 11 shared modules between `cli/` and `scripts/src/`, plus `roc test cli/main.roc`.
- `host-tests`: `cargo fmt`, `cargo clippy`, and `cargo test` across `host/`,
  `packaging/`, and `tests/cmd-fixtures/` (with `loom` tests outside smoke).
- `test`, `star`, `examples`, `fixtures`, `bench`, `models`, `matrix`, `bundle`:
  full Roc tests, `roc-star` suites, native scenarios with Observatory checks,
  `bench/app` and `bench/tea`, Quint model simulations/validation, target matrix
  builds, and platform bundling.

## Routine work

- Run `blueprint run test-host` while iterating on Rust host or workspace crates.
- Run `blueprint run build -- --platform --native` to rebuild only the local
  target's `libhost.a` and staged Zig inputs when its fingerprint changes.
- Run `blueprint run check -- --smoke` or a named stage such as
  `blueprint run check -- pins tool scripts specs` before handing off changes.
- Run `blueprint run check -- --bench` when touching scheduler, allocation, or
  scaling-critical paths.

## Invariants

- **Keep pure workspace crates free of Windows bindings.** Crates in
  `pure_crates` (`host-a11y`, `host-cmd`, `host-desktop`, `host-handles`,
  `host-net`, `host-policy`, `host-reactor`, `host-scene`, `host-scheduler`,
  `host-spec-io`) must never depend on `windows` or `windows-sys` (`scripts/build.roc`
  verifies this via `cargo tree`).
- **Keep optional host capabilities gated behind `Grants.*`.** Shipping PE
  binaries built with `--profile size` are audited by `check_linked_features!` in
  `scripts/build.roc` and `scripts/check-viz-dce.py` to confirm ungranted
  subsystems (WinHTTP, Direct3D, Winsock, SetupAPI/HID, Media Foundation, ConPTY,
  Tray, Toast notifications, Print, SingleInstance) are dead-stripped.
- **Maintain byte parity for shared modules.** The 11 shared modules in
  `Repo.shared_modules` (including `HostName.roc`) must stay byte-identical
  between `cli/` and `scripts/src/`.
- **Keep workarounds tracked.** Compiler defects belong in
  `UPSTREAM_COMPILER_BUGS.md`, marked at each workaround site with a standalone
  `TODO(name)` comment verified by the `pins` stage.
- **Pinned compiler policy.** `Blueprint.roc` `0.16.0` and `roc-policy` enforce
  that only `scripts/` may pin `roc-stable`, and apps link platform modules cleanly.
