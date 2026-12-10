#!/usr/bin/env python3
"""Unit tests for .github/actions/setup-blueprint/setup_blueprint.py."""

from __future__ import annotations

import hashlib
import importlib.util
import tempfile
import unittest
from pathlib import Path

_SCRIPT_PATH = Path(__file__).with_name("setup_blueprint.py")
_SPEC = importlib.util.spec_from_file_location("setup_blueprint", _SCRIPT_PATH)
assert _SPEC is not None and _SPEC.loader is not None
setup_blueprint = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(setup_blueprint)


class SetupBlueprintTests(unittest.TestCase):
    def test_resolve_all_supported_systems_and_urls(self) -> None:
        expected_urls = {
            ("Linux", "X64"): (
                "x86_64-linux",
                "https://github.com/lukewilliamboswell/roc-blueprint/releases/download/0.15.0/blueprint-x86_64-linux-0.15.0",
            ),
            ("Linux", "ARM64"): (
                "aarch64-linux",
                "https://github.com/lukewilliamboswell/roc-blueprint/releases/download/0.15.0/blueprint-aarch64-linux-0.15.0",
            ),
            ("macOS", "ARM64"): (
                "aarch64-darwin",
                "https://github.com/lukewilliamboswell/roc-blueprint/releases/download/0.15.0/blueprint-aarch64-darwin-0.15.0",
            ),
            ("macOS", "X64"): (
                "x86_64-darwin",
                "https://github.com/lukewilliamboswell/roc-blueprint/releases/download/0.15.0/blueprint-x86_64-darwin-0.15.0",
            ),
            ("Windows", "X64"): (
                "x86_64-windows",
                "https://github.com/lukewilliamboswell/roc-blueprint/releases/download/0.15.0/blueprint-x86_64-windows-0.15.0.exe",
            ),
        }
        for (runner_os, runner_arch), (system, url) in expected_urls.items():
            resolved = setup_blueprint.resolve_system(runner_os, runner_arch)
            self.assertEqual(resolved, system)
            self.assertEqual(setup_blueprint.asset_url(resolved), url)
            digest = setup_blueprint.expected_sha256(resolved)
            self.assertEqual(len(digest), 64)

    def test_unsupported_platform_rejected(self) -> None:
        with self.assertRaises(ValueError):
            setup_blueprint.resolve_system("Windows", "ARM64")

    def test_install_verifies_sha256_and_rejects_mismatch(self) -> None:
        payload = b"verified-blueprint-binary"
        payload_hash = hashlib.sha256(payload).hexdigest()

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            original = setup_blueprint.SHA256_BY_SYSTEM["x86_64-linux"]
            setup_blueprint.SHA256_BY_SYSTEM["x86_64-linux"] = payload_hash
            try:
                # Valid payload succeeds.
                installed, digest, size = setup_blueprint.install_blueprint(
                    "x86_64-linux",
                    root / "ok",
                    downloader=lambda _url, dest: dest.write_bytes(payload),
                )
                self.assertEqual(installed, root / "ok" / "blueprint")
                self.assertEqual(digest, payload_hash)
                self.assertEqual(size, len(payload))
                self.assertEqual(installed.read_bytes(), payload)

                # Tampered payload fails and does not leave binary behind.
                bad_dir = root / "bad"
                with self.assertRaisesRegex(ValueError, "SHA-256 mismatch"):
                    setup_blueprint.install_blueprint(
                        "x86_64-linux",
                        bad_dir,
                        downloader=lambda _url, dest: dest.write_bytes(b"tampered"),
                    )
                self.assertFalse((bad_dir / "blueprint").exists())
                self.assertEqual(list(bad_dir.iterdir()), [])
            finally:
                setup_blueprint.SHA256_BY_SYSTEM["x86_64-linux"] = original

    def test_main_writes_path_outputs_and_cache_key(self) -> None:
        payload = b"windows-blueprint-exe"
        payload_hash = hashlib.sha256(payload).hexdigest()

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            workspace = root / "workspace"
            workspace.mkdir()
            lock_file = workspace / "Blueprint.lock"
            lock_file.write_text("((format ((major 2) (minor 0))))\n", encoding="utf-8")

            runner_temp = root / "temp"
            runner_temp.mkdir()
            local_app_data = root / "localappdata"
            local_app_data.mkdir()
            github_path = root / "github_path"
            github_output = root / "github_output"

            original = setup_blueprint.SHA256_BY_SYSTEM["x86_64-windows"]
            setup_blueprint.SHA256_BY_SYSTEM["x86_64-windows"] = payload_hash
            try:
                env = {
                    "RUNNER_OS": "Windows",
                    "RUNNER_ARCH": "X64",
                    "RUNNER_TEMP": str(runner_temp),
                    "GITHUB_WORKSPACE": str(workspace),
                    "GITHUB_WORKFLOW": "CI",
                    "GITHUB_PATH": str(github_path),
                    "GITHUB_OUTPUT": str(github_output),
                    "LOCALAPPDATA": str(local_app_data),
                    "INPUT_CACHE": "true",
                    "INPUT_CACHE_WORKLOAD": "windows-platform",
                }
                exit_code = setup_blueprint.main(
                    env=env,
                    downloader=lambda _url, dest: dest.write_bytes(payload),
                )
                self.assertEqual(exit_code, 0)

                expected_dir = runner_temp / "blueprint-0.15.0"
                expected_bin = expected_dir / "blueprint.exe"
                self.assertTrue(expected_bin.is_file())
                self.assertEqual(
                    github_path.read_text(encoding="utf-8").strip(),
                    str(expected_dir),
                )

                outputs = dict(
                    line.split("=", 1)
                    for line in github_output.read_text(encoding="utf-8").splitlines()
                    if line
                )
                self.assertEqual(outputs["blueprint-path"], str(expected_bin))
                self.assertEqual(outputs["system"], "x86_64-windows")
                self.assertEqual(outputs["version"], "0.15.0")
                self.assertEqual(outputs["sha256"], payload_hash)
                self.assertEqual(
                    outputs["artifacts-directory"],
                    str(local_app_data / "blueprint" / "v1" / "artifacts"),
                )
                self.assertIn("windows-platform", outputs["cache-key"])
                self.assertIn("x86_64-windows-0.15.0", outputs["cache-key"])
            finally:
                setup_blueprint.SHA256_BY_SYSTEM["x86_64-windows"] = original

    def test_cache_requires_valid_workload(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "Blueprint.lock").write_text("()", encoding="utf-8")
            with self.assertRaises(ValueError):
                setup_blueprint.cache_settings(
                    {
                        "INPUT_CACHE": "true",
                        "INPUT_CACHE_WORKLOAD": "",
                        "GITHUB_WORKSPACE": str(root),
                    },
                    "x86_64-linux",
                )


if __name__ == "__main__":
    unittest.main()
