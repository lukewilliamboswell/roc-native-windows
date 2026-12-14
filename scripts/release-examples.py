"""Build or verify the standalone examples ZIP from staged Git blobs, offline."""

import argparse
import io
import json
from pathlib import Path
import posixpath
import re
import subprocess
from zipfile import BadZipFile, ZipFile, ZipInfo

ROOT = Path(__file__).resolve().parents[1]
REPO = "https://github.com/lukewilliamboswell/roc-native-windows"
LICENSES = ("LICENSE", "THIRD_PARTY_LICENSES.md")
LOCAL_PLATFORM = b'platform "../../../platform/main.roc"'

# These benchmarks and the internal roc-star campaign depend on a repository
# build or private modules from platform/test.roc. Keep the native scenarios.
CONTRIBUTOR_ONLY = {
    "examples/business-dashboard/src/probe.roc",
    "examples/business-dashboard/tests/README.md",
    "examples/business-dashboard/tests/layout-probe.roc",
    "examples/business-dashboard/tests/probe.py",
    "examples/business-dashboard/tests/star/correctness.roc",
}


def git(*args, data=None):
    return subprocess.check_output(["git", *args], input=data, cwd=ROOT)


def sources():
    # Read the index, never walk a working tree full of build outputs. Git
    # blobs also avoid checkout-specific newline or Unicode normalization.
    records = git("ls-files", "--stage", "-z", "--", "examples", *LICENSES)
    objects = {}
    for record in records.rstrip(b"\0").split(b"\0"):
        meta, name = record.split(b"\t", 1)
        mode, oid, stage = meta.split()
        path = name.decode("utf-8")
        if mode not in (b"100644", b"100755") or stage != b"0":
            raise ValueError(f"Expected a regular staged file at {path}")
        if path in CONTRIBUTOR_ONLY or posixpath.basename(path) in (".gitignore", "scaffold.txt"):
            continue
        if path not in LICENSES and not re.fullmatch(
            r"examples/[a-z0-9-]+/(?:windows\.json|assets\.json|README\.md|LICENSE|"
            r"THIRD_PARTY_LICENSES\.md|(?:logic|src)/\w+\.roc|config/(?:dev|release)/\w+\.txt|"
            r"shaders/[\w-]+\.hlsli?|tools/[\w-]+\.(?:py|sql)|tests/[\w-]+\.py|"
            r"tests/(?:star|fuzz)/\w+\.roc|tests/(?:dev|live|specs|reduced-motion)/[\w-]+\.scm|"
            r"(?:assets|tests/fixtures)/(?:[\w-]+/)*[^./\\]+\."
            r"(?:bin|cso|db|device|ico|jpg|md|mp3|mp4|png|tcp|ttf|txt|wav))", path
        ):
            raise ValueError(f"Unexpected example file {path}")
        objects[path] = oid
    blobs = io.BytesIO(git("cat-file", "--batch", data=b"\n".join(objects.values()) + b"\n"))
    for path, oid in objects.items():
        actual, kind, size = blobs.readline().split()
        content = blobs.read(int(size))
        if actual != oid or kind != b"blob" or blobs.read(1) != b"\n":
            raise ValueError(f"Invalid Git data for {path}")
        yield path, content


def introduction(url, version, names):
    shorthand = "windows_" + version.replace("-", "_")
    listing = "\n".join(f"- [`{name}`](examples/{name}/src/main.roc)" for name in names)
    return f"""# Roc Windows examples

Extract the whole ZIP to a writable folder. Install Roc and the Windows tool
from the matching [release]({REPO}/releases/tag/{version.replace('_', '.')})
with `roc install windows <tool-bundle-url>`. Use the **tool** URL from the
release notes. The [platform bundle]({url}) is already pinned in each app.

From the extracted folder on Windows, try Counter in PowerShell.

```powershell
cd examples/counter
roc run windows test --check
roc run windows test
roc run windows dev
```

The first build needs internet access to download Roc dependencies.
Run the same commands in any example folder containing `windows.json`.
For multiple versions, install with `roc install {shorthand} <tool-bundle-url>`
and replace `roc run windows` with `roc run {shorthand}`.

## Example entry points

{listing}

Each app includes its native scenarios under `tests/specs`. The Harbourline
performance probes and its test of private platform modules require the
[platform checkout]({REPO}) and are omitted.

See [LICENSE](LICENSE), [third-party notices](THIRD_PARTY_LICENSES.md) and the
additional notices and font licenses in individual examples.
""".encode()


def standalone_readme(content, version):
    text = content.decode().partition("\n## In the platform checkout\n")[0]
    text = text.replace("(../../docs/images/", f"({REPO}/raw/{version}/docs/images/")
    text = text.replace("(../../observatory/queries)", f"({REPO}/tree/{version}/observatory/queries)")
    return text.encode()


def check_references(files):
    # Two intentionally absent fixtures exercise the Files error states.
    absent = {"examples/files/tests/fixtures/missing.txt", "examples/files/tests/fixtures/folders/missing"}
    folders = {str(parent).replace("\\", "/") for name in files for parent in Path(name).parents}
    for path, data in files.items():
        directory = posixpath.dirname(path)
        root = "/".join(path.split("/")[:2])
        if path.endswith(".roc"):
            for src in re.findall(r'"(\.\.?/[^"]+)"', data.decode()):
                source = posixpath.normpath(posixpath.join(directory, src))
                # The launcher copies the chosen variant to config/selected.
                source = source.replace("/config/selected/", "/config/release/")
                if not source.startswith(root + "/") or source not in files:
                    raise ValueError(f"Unresolved import {src} in {path}")
        elif path.endswith(".scm"):
            for src in re.findall(r'"(tests/fixtures/[^"]+)"', data.decode()):
                fixture = root + "/" + src
                if fixture not in files and fixture not in folders and fixture not in absent:
                    raise ValueError(f"Missing fixture {fixture} for {path}")
        elif path.endswith("README.md"):
            for link in re.findall(r"\]\(([^)]+)\)", data.decode()):
                if not link.startswith(("https://", "http://", "#")):
                    target = posixpath.normpath(posixpath.join(directory, link.partition("#")[0]))
                    if target not in files:
                        raise ValueError(f"Missing link {link} in {path}")


def contents(url):
    match = re.fullmatch(
        r"(?:https://[\w.-]+(?::\d+)?|http://(?:127\.0\.0\.1|localhost):\d+)(?:/[\w.%-]+)*"
        r"/roc-native-windows-(v?\d+_\d+_\d+(?:-[\w-]+)?)-[1-9A-HJ-NP-Za-km-z]{43,44}\.tar\.zst", url
    )
    if not match:
        raise ValueError("Expected a hashed roc-native-windows platform release URL")
    version = match[1]
    platform = f'platform "{url}"'.encode()
    files = {}
    for path, content in sources():
        if path.endswith("/src/main.roc"):
            if content.count(LOCAL_PLATFORM) != 1:
                raise ValueError(f"Expected exactly one platform import in {path}")
            content = content.replace(LOCAL_PLATFORM, platform)
        if path.endswith("/README.md"):
            content = standalone_readme(content, version.replace("_", "."))
        files[path] = content

    names = sorted({p.split("/")[1] for p in files if p.startswith("examples/")})
    if not names or not all(p in files for p in LICENSES):
        raise ValueError("Missing examples or license files")
    for name in names:
        root = f"examples/{name}"
        manifest = json.loads(files[root + "/windows.json"])
        if platform not in files[root + "/src/main.roc"]:
            raise ValueError(f"Missing release platform in {root}")
        if not any(p.startswith(root + "/tests/specs/") and p.endswith(".scm") for p in files):
            raise ValueError(f"No native specs in {root}")
        assets = json.loads(files.get(root + "/assets.json", b"{}"))
        if "icon" in manifest and manifest["icon"] not in assets:
            raise ValueError(f"Missing icon in {root}/assets.json")
        for asset in assets.values():
            if root + "/assets/" + asset not in files:
                raise ValueError(f"Missing asset {asset} in {root}")
    files["README.md"] = introduction(url, version, names)
    check_references(files)
    return files


def archive(files):
    # Stored entries keep output identical across zlib versions. Most bytes
    # are already compressed media. ZipInfo defaults to the DOS epoch.
    output = io.BytesIO()
    with ZipFile(output, "w") as package:
        for path, content in sorted(files.items()):
            entry = ZipInfo(path)
            entry.create_system = 3
            entry.external_attr = 0o100644 << 16
            package.writestr(entry, content)
    return output.getvalue()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--platform-url", required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--verify-only", action="store_true")
    args = parser.parse_args()
    try:
        files = contents(args.platform_url)
        expected = archive(files)
        if not args.verify_only:
            args.output.parent.mkdir(parents=True, exist_ok=True)
            args.output.write_bytes(expected)
        if args.output.read_bytes() != expected:
            raise ValueError("ZIP differs from the staged examples and supplied platform URL")
        with ZipFile(args.output) as package:
            if package.namelist() != sorted(files):
                raise ValueError("Incorrect ZIP entry list")
            for name in files:
                if package.read(name) != files[name]:
                    raise ValueError(f"Incorrect ZIP content for {name}")
        print(f"Verified {len(files)} files in {args.output}")
    except (BadZipFile, KeyError, OSError, ValueError, subprocess.CalledProcessError) as error:
        parser.error(str(error))


if __name__ == "__main__":
    main()
