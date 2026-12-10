#!/usr/bin/env python3
"""Download Blueprint 0.15.0 and admit it only after strict SHA-256 verification."""

from __future__ import annotations

import hashlib
import hmac
import os
import re
import sys
import tempfile
import urllib.request
from pathlib import Path
from typing import Callable, Mapping

VERSION = "0.15.0"
RELEASES_BASE_URL = (
    "https://github.com/lukewilliamboswell/roc-blueprint/releases/download"
)
MAX_BINARY_BYTES = 256 * 1024 * 1024
MAX_LOCK_BYTES = 16 * 1024 * 1024
WORKLOAD_PATTERN = re.compile(r"^[A-Za-z0-9._-]+$")

SYSTEMS: dict[tuple[str, str], str] = {
    ("Linux", "X64"): "x86_64-linux",
    ("Linux", "ARM64"): "aarch64-linux",
    ("macOS", "ARM64"): "aarch64-darwin",
    ("macOS", "X64"): "x86_64-darwin",
    ("Windows", "X64"): "x86_64-windows",
}

# Reviewed official blueprint.sha256 digests for roc-blueprint 0.15.0.
SHA256_BY_SYSTEM: dict[str, str] = {
    "x86_64-linux": "b9dcd346781e4937e8e77d21e485aeb1edd383589c045a14134c66b74da786b9",
    "aarch64-linux": "61b30a6959aa4b6688c2096ca3caf1dd1f855291cd4d0d3a0af203b0a03bac8c",
    "aarch64-darwin": "0bcfbf27d2d59589707cfb6e0e24b0ebea3eeb4e244f0fe9622fe1ce6235e553",
    "x86_64-darwin": "8b0182899377f10060c23844e47c9ebc3fbee7b5cebc2b4a42f61eb1299cc032",
    "x86_64-windows": "fc465946100e1eba54166d5f1b72d8c0d27e40337b5e768a08b820d9f93846a0",
}


def resolve_system(runner_os: str, runner_arch: str) -> str:
    key = (runner_os, runner_arch)
    system = SYSTEMS.get(key)
    if system is None:
        raise ValueError(
            f"Unsupported runner platform: RUNNER_OS={runner_os!r}, RUNNER_ARCH={runner_arch!r}"
        )
    return system


def is_windows(system: str) -> bool:
    return system.endswith("-windows")


def executable_name(system: str) -> str:
    return "blueprint.exe" if is_windows(system) else "blueprint"


def asset_name(system: str, version: str = VERSION) -> str:
    suffix = ".exe" if is_windows(system) else ""
    return f"blueprint-{system}-{version}{suffix}"


def asset_url(system: str, version: str = VERSION) -> str:
    return f"{RELEASES_BASE_URL}/{version}/{asset_name(system, version)}"


def expected_sha256(system: str) -> str:
    digest = SHA256_BY_SYSTEM.get(system)
    if digest is None:
        raise ValueError(f"No reviewed SHA-256 recorded for system {system!r}")
    return digest


def parse_bool(raw: str, name: str) -> bool:
    lowered = raw.strip().lower()
    if lowered == "true":
        return True
    if lowered == "false" or lowered == "":
        return False
    raise ValueError(f"Input {name!r} must be 'true' or 'false', got {raw!r}")


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        while True:
            chunk = handle.read(1024 * 1024)
            if not chunk:
                break
            digest.update(chunk)
    return digest.hexdigest()


def download_file(url: str, destination: Path) -> None:
    request = urllib.request.Request(
        url,
        headers={"User-Agent": f"roc-native-windows-setup-blueprint/{VERSION}"},
    )
    total = 0
    with urllib.request.urlopen(request, timeout=120) as response:
        with destination.open("wb") as output:
            while True:
                chunk = response.read(1024 * 1024)
                if not chunk:
                    break
                total += len(chunk)
                if total > MAX_BINARY_BYTES:
                    raise ValueError(
                        f"Downloaded file from {url} exceeds {MAX_BINARY_BYTES} bytes"
                    )
                output.write(chunk)


def install_blueprint(
    system: str,
    install_dir: Path,
    downloader: Callable[[str, Path], None] = download_file,
) -> tuple[Path, str, int]:
    if install_dir.is_symlink():
        raise ValueError(f"Install directory must not be a symlink: {install_dir}")
    install_dir.mkdir(parents=True, exist_ok=True)
    if not install_dir.is_dir():
        raise ValueError(f"Install path is not a directory: {install_dir}")

    expected = expected_sha256(system)
    url = asset_url(system)
    target = install_dir / executable_name(system)
    if target.is_symlink():
        raise ValueError(f"Target executable path must not be a symlink: {target}")

    fd, temp_name = tempfile.mkstemp(
        prefix="blueprint-", suffix=".download", dir=install_dir
    )
    os.close(fd)
    candidate = Path(temp_name)
    try:
        downloader(url, candidate)
        actual = sha256_file(candidate)
        if not hmac.compare_digest(actual, expected):
            raise ValueError(
                f"SHA-256 mismatch for {asset_name(system)}: "
                f"expected {expected}, got {actual}"
            )
        size = candidate.stat().st_size
        if not is_windows(system):
            candidate.chmod(0o755)
        candidate.replace(target)
        return target, expected, size
    finally:
        candidate.unlink(missing_ok=True)


def cache_settings(env: Mapping[str, str], system: str) -> tuple[str, str]:
    if not parse_bool(env.get("INPUT_CACHE", "false"), "cache"):
        return "", ""

    workload = env.get("INPUT_CACHE_WORKLOAD", "").strip()
    if not workload or not WORKLOAD_PATTERN.fullmatch(workload):
        raise ValueError(
            "cache-workload must be set to an identifier matching [A-Za-z0-9._-]+ when cache is true"
        )

    workspace = Path(env["GITHUB_WORKSPACE"])
    lock_path = workspace / "Blueprint.lock"
    if lock_path.is_symlink() or not lock_path.is_file():
        raise ValueError(f"Artifact caching requires a regular Blueprint.lock at {lock_path}")
    lock_bytes = lock_path.read_bytes()
    if len(lock_bytes) > MAX_LOCK_BYTES:
        raise ValueError(f"Blueprint.lock exceeds {MAX_LOCK_BYTES} bytes")
    lock_digest = hashlib.sha256(lock_bytes).hexdigest()

    cache_home = (
        env.get("XDG_CACHE_HOME")
        or (env.get("LOCALAPPDATA") if is_windows(system) else None)
        or str(Path.home() / ".cache")
    )
    if not Path(cache_home).is_absolute() or any(
        ord(ch) < 32 or ord(ch) == 127 for ch in cache_home
    ):
        raise ValueError(
            f"Blueprint cache home must be an absolute path without control characters: {cache_home!r}"
        )

    artifacts_dir = str(Path(cache_home) / "blueprint" / "v1" / "artifacts")
    workflow_hash = hashlib.sha256(
        env.get("GITHUB_WORKFLOW", "local").encode("utf-8")
    ).hexdigest()[:16]
    key = (
        f"blueprint-artifacts-v1-{system}-{VERSION}-"
        f"{workflow_hash}-{workload}-{lock_digest}"
    )
    return artifacts_dir, key


def main(
    env: Mapping[str, str] | None = None,
    downloader: Callable[[str, Path], None] = download_file,
) -> int:
    active_env = os.environ if env is None else env
    system = resolve_system(active_env["RUNNER_OS"], active_env["RUNNER_ARCH"])
    install_dir = Path(active_env["RUNNER_TEMP"]) / f"blueprint-{VERSION}"
    installed, digest, size = install_blueprint(system, install_dir, downloader=downloader)
    artifacts_dir, cache_key = cache_settings(active_env, system)

    github_path = active_env.get("GITHUB_PATH")
    if github_path:
        with open(github_path, "a", encoding="utf-8") as handle:
            handle.write(f"{install_dir}\n")

    github_output = active_env.get("GITHUB_OUTPUT")
    if github_output:
        with open(github_output, "a", encoding="utf-8") as handle:
            handle.write(f"blueprint-path={installed}\n")
            handle.write(f"system={system}\n")
            handle.write(f"version={VERSION}\n")
            handle.write(f"sha256={digest}\n")
            handle.write(f"artifacts-directory={artifacts_dir}\n")
            handle.write(f"cache-key={cache_key}\n")

    print(
        f"Installed Blueprint {VERSION} for {system} ({size} bytes, SHA-256 {digest}) at {installed}"
    )
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as exc:
        print(f"setup-blueprint error: {exc}", file=sys.stderr)
        raise SystemExit(1)
