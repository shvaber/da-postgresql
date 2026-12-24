#!/bin/bash
# Volledige testreeks op meerdere systemen tegelijk.
#   tests/all.sh                         alle combinaties hieronder
#   tests/all.sh alma9:17 debian12:18    alleen deze (systeem:beginversie[:geen])
#   PARTS="b" tests/all.sh alma9:17      alleen deel a (run.sh), b (beheer.sh) of c (versies.sh)
# ":geen" = server zonder bestaande PostgreSQL. Met CB_REAL=<map> draait het
# echte CustomBuild-script mee. Uitvoer per systeem in ${OUT}.
set -u
cd "$(dirname "$0")/.."
[ $# -gt 0 ] || set -- alma8:16 alma9:17 alma10:18:geen debian12:17 debian13:18 ubuntu22:16 ubuntu24:17
OUT=${OUT:-$(mktemp -d)}; mkdir -p "$OUT"
./build.sh >/dev/null || exit 1
# Drie delen per systeem, elk in een eigen container, die niets van elkaar nodig hebben.
one() { # systeem versie bestaande-PostgreSQL(yes|no) deel(a|b|c)
	local n=dapg-$1$4 f
	EXISTING_PG=$3 tests/start.sh "$1" "$n" || return 1
	for f in hulp run beheer versies failures; do docker cp -q "tests/$f.sh" "$n:/root/$f.sh" || return 1; done
	docker exec -e FROM="$2" -e PART="$4" "$n" bash -c '
		mkdir -p /etc/dapg; echo "PG_MAJOR=$FROM" > /etc/dapg/dapg.conf
		(cd / && runuser -u postgres -- psql -p 5432 -qAtc "select pg_postmaster_start_time()") > /root/oud-start 2>/dev/null
		if [ "$PART" = a ]; then
			bash /root/failures.sh before; a=$?
			grep -q "^MAJOR=" /var/lib/dapg/server.state 2>/dev/null || exit 1
			bash /root/run.sh; b=$?
		else
			/usr/local/directadmin/plugins/dapg/scripts/install.sh && dapg install || exit 1
			if [ "$PART" = b ]; then bash /root/failures.sh upgrade; a=$?; bash /root/beheer.sh; b=$?
			else a=0; bash /root/versies.sh; b=$?; fi
		fi
		exit $((a + b))'
}
for c in "$@"; do IFS=: read -r s v e <<< "$c"; e=$([ "${e:-}" = geen ] && echo no || echo yes)
	for d in ${PARTS:-a b c}; do { one "$s" "$v" "$e" "$d" > "$OUT/$s$d.log" 2>&1; echo $? > "$OUT/$s$d.rc"; } & done
done; wait
r=0
for c in "$@"; do for d in ${PARTS:-a b c}; do s=${c%%:*}$d
	echo "######## $c deel $d (exitcode $(cat "$OUT/$s.rc"))"; grep -E -A3 '^(FOUT|RESULTAAT)' "$OUT/$s.log" || tail -15 "$OUT/$s.log"
	[ "$(cat "$OUT/$s.rc")" = 0 ] || r=1
done; done
exit $r
