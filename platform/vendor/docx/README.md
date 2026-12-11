# roc-docx 0.4.0

The Roc files here come from the [0.4.0 source release](https://github.com/lukewilliamboswell/roc-docx/releases/tag/0.4.0) at commit `3f46a60926447a74706512f4fdd2ece81148f97f`. Blueprint pins the original archive. See LICENSE for the Universal Permissive License.

Only the `zip` URL in main.roc changed. It matches roc-xlsx's roc-zip 0.3.0-rc7. Roc 0.1.0 on Windows crashes during a cold check when it loads the original rc3 and rc7 together. The Word adapter and upstream round-trip tests run against rc7. Once upstream uses the same ZIP release, restore a URL dependency in the platform manifest and remove this directory and its staging step.

To verify a refresh, run `roc check --no-cache examples/counter/src/main.roc`, `roc test platform/vendor/docx/main.roc`, `roc test platform/main.roc` and the operating-review scenarios. Test the bundled platform from a clean app as well.
