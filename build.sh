#!/bin/bash
# Maakt het pakket voor de Plugin Manager van DirectAdmin.
set -euo pipefail
cd "$(dirname "$0")"
v=$(sed -n 's/^version=//p' plugin.conf)
grep -qx "DAPG_VERSION=$v" lib/common.sh || { echo "versie in plugin.conf en lib/common.sh verschilt"; exit 1; }
mkdir -p dist
files=(LICENSE NOTICE README.md CHANGELOG.md plugin.conf admin bin hooks images keys lib scripts systemd user web)
# Eigenaar root: het nummer van de bouwer kan op een server van een klant zijn.
if tar --version | grep -q bsdtar; then opts=(--no-xattrs --no-mac-metadata --uid 0 --gid 0 --uname root --gname root)
else opts=(--owner=0 --group=0); fi
COPYFILE_DISABLE=1 tar "${opts[@]}" -czf "dist/dapg-$v.tar.gz" "${files[@]}"
echo "dist/dapg-$v.tar.gz"
