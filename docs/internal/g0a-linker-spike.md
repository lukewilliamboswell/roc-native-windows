# Stage 0, G0a: linker spike for registrations that capture a grant

Date: 2026-12-08. Branch `stage0-grants`, on top of the workspace commit
and the `host-policy` move. Toolchain: Roc `nightly-2026-11-26-890d6c8`,
Rust 1.98.1, Zig 0.17.1.

## Question

Does a registration that is a closure capturing grant data, inside the
compile-time constant `native`, still let the linker drop the host code of
the features an app does not list (D11)?

## What was built

The shape G1 and G7 then committed:

- `Win.Features.Registration` is an opaque type from an internal module
  (`platform/FeatureHost.roc`) wrapping one feature's own hosted function:
  `Registration :: { register! : () => U8 }`.
- `Win.Features.http({ origins })` encodes the origins to bytes and returns
  `registration(|| FeatureHost.http!(grant))`, a closure capturing them.
  Every other feature wraps its hosted function directly.
- `examples/http` lists
  `Win.Features.http({ origins: ["https://example.com", "https://example.test", "http://127.0.0.1:48393"] })`
  with `image_codecs`, `taskbar` and `clipboard`.
- The host calls the new provided `roc_engine_register` before mount, so
  the registration code is reachable from the host and the linker cannot
  drop it for being unreferenced.

## Method

`cargo build --release --target x86_64-pc-windows-gnullvm` for the host,
staged as `platform/targets/x64mingw/libhost.a`; then each example built
with `build --target x64mingw --profile size` (optimised, as the gate's
linked-feature assertion uses) and its imports read with
`dumpbin -imports`.

## Result: the linker still drops unlisted features

Profile: `--profile size`, target `x64mingw`.

| Example | Lists | `winhttp.dll` | `d3d11.dll` |
|---|---|---|---|
| starter | `image_codecs` | no | no |
| http | `http({ origins })` (capturing closure), `image_codecs`, `taskbar`, `clipboard` | yes | no |
| files | `direct3d`, `files`, `clipboard` | no | yes |

The same three rows held before the change (workspace commit plus the
`host-policy` move). The capturing closure links its own feature and no
other. No compiler problem was found, so nothing was escalated.

Not checked here: ARM64 (cross-built only by the `build` gate, which runs
the same assertion on x64 only), and the `dev` profile, which links every
feature by design.
