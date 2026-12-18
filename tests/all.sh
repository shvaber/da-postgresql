#!/bin/bash
# Volledige testreeks op meerdere systemen tegelijk.
#   tests/all.sh                         alle combinaties hieronder
#   tests/all.sh alma9:17 debian12:18    alleen deze (systeem:beginversie[:geen])
# ":geen" = server zonder bestaande PostgreSQL. Met CB_REAL=<map> draait het
# echte CustomBuild-script mee. Uitvoer per systeem in ${OUT}.
set -u
cd "$(dirname "$0")/.."
[ $# -gt 0 ] || set -- alma8:16 alma9:17 alma10:18:geen debian12:17 debian13:18 ubuntu22:16 ubuntu24:17
OUT=${OUT:-$(mktemp -d)}; mkdir -p "$OUT"
./build.sh >/dev/null || exit 1
one() { # systeem versie [geen]
	local n=dapg-$1
	EXISTING_PG=$([ "${3:-}" = geen ] && echo no || echo yes) tests/start.sh "$1" &&
	docker cp -q tests/run.sh "$n:/root/run.sh" && docker cp -q tests/failures.sh "$n:/root/failures.sh" &&
	docker exec -e FROM="$2" "$n" bash -c '
		mkdir -p /etc/dapg; echo "PG_MAJOR=$FROM" > /etc/dapg/dapg.conf
		(cd / && runuser -u postgres -- psql -p 5432 -qAtc "select pg_postmaster_start_time()") > /root/oud-start 2>/dev/null
		bash /root/failures.sh before &&
		{ DAPG_WAIT=yes /usr/local/directadmin/plugins/dapg/scripts/install.sh > /root/install.log 2>&1 || { cat /root/install.log; exit 1; }; } &&
		bash /root/failures.sh upgrade; a=$?; bash /root/run.sh; b=$?; exit $((a + b))'
}
for c in "$@"; do IFS=: read -r s v e <<< "$c"; { one "$s" "$v" "$e" > "$OUT/$s.log" 2>&1; echo $? > "$OUT/$s.rc"; } & done; wait
r=0
for c in "$@"; do s=${c%%:*}
	echo "######## $c (exitcode $(cat "$OUT/$s.rc"))"; grep -E -A3 '^(FOUT|RESULTAAT)' "$OUT/$s.log" || tail -15 "$OUT/$s.log"
	[ "$(cat "$OUT/$s.rc")" = 0 ] || r=1
done
exit $r
