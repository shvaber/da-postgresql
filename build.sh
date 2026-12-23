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
# De naam blijft dapg.tar.gz: DirectAdmin maakt de map van de bestandsnaam tot de
# eerste punt, dus dapg-2.1.0.tar.gz zou in plugins/dapg-2 belanden.
rm -f dist/dapg.tar.gz dist/dapg.zip
COPYFILE_DISABLE=1 tar "${opts[@]}" -czf dist/dapg.tar.gz "${files[@]}"
echo "dist/dapg.tar.gz (versie $v)"
# Dezelfde bestanden als zip, ook zonder map erom.
if command -v zip >/dev/null; then
	COPYFILE_DISABLE=1 zip -q -r -X dist/dapg.zip "${files[@]}" -x '*.DS_Store'
	echo "dist/dapg.zip (versie $v)"
fi
# Hier kijken DirectAdmin en de plugin zelf naar of er een nieuwe versie is
# (version_url in plugin.conf). Zet dit bestand dus bij elke release erbij.
printf '%s' "$v" > dist/version.txt
echo "dist/version.txt (versie $v)"
