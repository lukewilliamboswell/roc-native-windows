#!/usr/bin/env bash
# Serve the one platform bundle in DIRECTORY on loopback HTTP and point every
# later CI step at it: windows.roc then loads the bundle in place of this
# checkout's platform/main.roc, so apps build against its prebuilt hosts.
set -euo pipefail

directory=${1:?usage: tests/serve-bundle.sh DIRECTORY [PORT]}
port=${2:-48400}

shopt -s nullglob
bundles=("$directory"/*.tar.zst)
if [[ ${#bundles[@]} -ne 1 ]]; then
  echo "expected one platform bundle in $directory, found ${#bundles[@]}" >&2
  exit 1
fi
name=$(basename "${bundles[0]}")
url="http://127.0.0.1:$port/$name"

nohup python3 -I -m http.server "$port" --bind 127.0.0.1 --directory "$directory" \
  >"${RUNNER_TEMP:-/tmp}/serve-bundle.log" 2>&1 &

for _ in $(seq 1 50); do
  if curl --silent --fail --head "$url" >/dev/null; then
    source_path="$(pwd)/platform/main.roc"
    if [[ -n "${GITHUB_ENV:-}" ]]; then
      {
        echo "ROC_WINDOWS_PLATFORM_BUNDLE=$url"
        echo "ROC_WINDOWS_PLATFORM_SOURCE=$source_path"
      } >>"$GITHUB_ENV"
    fi
    echo "Serving $name at $url in place of $source_path"
    exit 0
  fi
  sleep 0.2
done
echo "the bundle server did not start" >&2
cat "${RUNNER_TEMP:-/tmp}/serve-bundle.log" >&2 || true
exit 1
