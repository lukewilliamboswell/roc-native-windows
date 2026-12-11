# Rust glue generator

`RustGlue.roc` is the unmodified generator from the Roc revision used by the Blueprint tooling compiler.

- Revision `ee835686f9eae076bee7422c26e7cf8deb20aa0e`
- SHA-256 `0cf6734bde5abafac369ddd178641cfb74a94555aadf23a50ffb931c2e9b5252`
- [Upstream source](https://github.com/roc-lang/roc/blob/ee835686f9eae076bee7422c26e7cf8deb20aa0e/src/glue/src/RustGlue.roc)
- [UPL 1.0 license](LICENSE)

Update the generator from the selected compiler revision when changing the tooling compiler. Regenerate `host/src/roc_platform_abi.rs` only after reviewing the generator and ABI changes. See the [contributor guide](../../docs/contributing.adoc#build-the-platform).
