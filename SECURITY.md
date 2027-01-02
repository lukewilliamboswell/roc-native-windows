# Security policy

This repository is an early proof of concept. Only the latest release is
supported. Do not use it to handle untrusted input or sensitive data.

The manual explains [what the platform enforces and what it leaves to the application author](docs/security.adoc).

Report a vulnerability privately using GitHub's **Security -> Report a
vulnerability** for this repository. Do not post credentials, exploit details,
or private data in a public issue; ordinary bugs belong in the issue tracker.

Include the release or commit, the impact, steps to reproduce, and relevant logs
with any credentials removed. The maintainer assesses reports and coordinates
fixes and disclosure privately, aiming to respond within 14 days.

Fixes land on `main`. Releases are immutable: fixes ship in a new release rather
than modifying an existing tag. Release archives include SHA-256 checksums,
SPDX/CycloneDX SBOM metadata, and GitHub build-provenance attestations
(`gh attestation verify <file> --repo lukewilliamboswell/roc-native-windows`).
