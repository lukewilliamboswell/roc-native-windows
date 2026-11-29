#!/usr/bin/env bash
# Serve the one platform bundle in DIRECTORY on loopback HTTP, or reuse the
# server an earlier call started, and print the environment that points
# windows.roc at it: the bundle then loads in place of this checkout's
# platform/main.roc, so apps build against its prebuilt hosts. Use it as
#   eval "$(tests/serve-bundle.sh dist/platform)"
# in the same step as the commands that build apps, since a runner may end a
# step's background processes with the step.
set -euo pipefail

directory=${1:?usage: eval "\$(tests/serve-bundle.sh DIRECTORY [PORT])"}
port=${2:-48400}

shopt -s nullglob
bundles=("$directory"/*.tar.zst)
if [[ ${#bundles[@]} -ne 1 ]]; then
  echo "expected one platform bundle in $directory, found ${#bundles[@]}" >&2
  exit 1
fi
name=$(basename "${bundles[0]}")
url="http://127.0.0.1:$port/$name"
log="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/serve-bundle.log"

serving() { curl --silent --fail --head "$url" >/dev/null; }

if ! serving; then
  nohup python3 -I -m http.server "$port" --bind 127.0.0.1 --directory "$directory" >"$log" 2>&1 &
  for _ in $(seq 1 50); do
    serving && break
    sleep 0.2
  done
fi
if ! serving; then
  echo "the bundle server did not start" >&2
  cat "$log" >&2 || true
  exit 1
fi

source_path="$(pwd)/platform/main.roc"
echo "Serving $name at $url in place of $source_path" >&2
printf 'export ROC_WINDOWS_PLATFORM_BUNDLE=%q\n' "$url"
printf 'export ROC_WINDOWS_PLATFORM_SOURCE=%q\n' "$source_path"
