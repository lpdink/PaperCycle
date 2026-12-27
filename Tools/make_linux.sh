#!/bin/bash
set -euo pipefail
cd "$(dirname -- "$0")/.."

mkdir -p build
stage=$(mktemp -d build/.linux-package.XXXXXX)
trap 'rm -rf -- "$stage"' EXIT

package=$stage/PaperCycle
install -d -m 0755 "$package/Linux" "$package/Resources" "$package/docs/screenshots"
install -m 0755 Linux/papercycle Linux/install.sh "$package/Linux/"
install -m 0644 Linux/app.py Linux/desktop.py Linux/engine.py "$package/Linux/"
if [[ -f Linux/bing.py ]]; then
    install -m 0644 Linux/bing.py "$package/Linux/"
fi
install -m 0644 Resources/ui.html "$package/Resources/"
install -m 0644 LICENSE README.md "$package/"
install -m 0644 docs/screenshots/*.png "$package/docs/screenshots/"

tar -czf "$stage/PaperCycle-Linux.tar.gz" -C "$stage" PaperCycle
mv -fT -- "$stage/PaperCycle-Linux.tar.gz" build/PaperCycle-Linux.tar.gz
printf '==> Created %s\n' build/PaperCycle-Linux.tar.gz
