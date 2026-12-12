# Rust glue generator

`blueprint run check` uses the vendored `RustGlue.roc` to verify the
bindings in `host/src/roc_platform_abi.rs`. The generator comes from
the following Roc revision.

- Revision `ee835686f9eae076bee7422c26e7cf8deb20aa0e`
- SHA-256 `0cf6734bde5abafac369ddd178641cfb74a94555aadf23a50ffb931c2e9b5252`
- [Upstream source](https://github.com/roc-lang/roc/blob/ee835686f9eae076bee7422c26e7cf8deb20aa0e/src/glue/src/RustGlue.roc)
- [UPL 1.0 license](LICENSE)

When changing compilers, review the upstream generator at the new
revision and update the file, revision and digest together. From the
repository root, put the selected compiler on your path and check the
bindings.

```sh
roc scripts/check_glue.roc -- --roc roc --spec host/glue/RustGlue.roc
```

If the ABI change is intentional, add `--update` before `--roc` and
review the generated diff. See the [contributor guide](../../docs/contributing.adoc#build-the-platform).
