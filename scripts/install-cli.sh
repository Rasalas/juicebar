#!/bin/bash
# Keep the CLI and its SwiftPM resources in the signed app across updates.
set -euo pipefail
app="${1:-/Applications/Juicebar.app}"
bin="${2:-$HOME/.local/bin}"
if [[ ! -x "$app/Contents/MacOS/juicebars" ]]; then
    echo "Install a Juicebars build that includes the CLI first." >&2
    exit 1
fi
target="$(cd "$app/Contents/MacOS" && pwd -P)/juicebars"
mkdir -p "$bin"
if [[ ! "$bin/juicebars" -ef "$target" ]]; then
    if [[ -e "$bin/juicebars" || -L "$bin/juicebars" ]]; then
        echo "An existing juicebars command already occupies $bin/juicebars." >&2
        exit 1
    fi
    ln -s "$target" "$bin/juicebars"
fi
printf 'Installed %s/juicebars\n' "$bin"
