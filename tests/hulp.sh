# shellcheck shell=bash
# Hulpfuncties voor tests/run.sh, tests/beheer.sh en tests/versies.sh.
set -u
DA=/usr/local/directadmin; P=$DA/plugins/dapg; ok=0; bad=0
t()   { if [ "$2" = "$3" ]; then ok=$((ok+1)); echo "ok    $1"; else bad=$((bad+1)); printf 'FOUT  %s\n      verwacht: %s\n      kreeg:    %s\n' "$1" "$2" "$3"; fi; }
has() { if grep -qF -- "$2" <<< "$3"; then ok=$((ok+1)); echo "ok    $1"; else bad=$((bad+1)); printf 'FOUT  %s\n      zocht: %s\n      in:    %s\n' "$1" "$2" "$(head -c 300 <<< "$3")"; fi; }
no()  { if grep -qF -- "$2" <<< "$3"; then bad=$((bad+1)); printf 'FOUT  %s (gevonden: %s)\n' "$1" "$2"; else ok=$((ok+1)); echo "ok    $1"; fi; }
rc()  { "${@:2}" >/dev/null 2>&1; echo $?; }
port()  { sed -n 's/^PORT=//p' /var/lib/dapg/server.state; }
bin()   { sed -n 's/^BIN_DIR=//p' /var/lib/dapg/server.state; }
sql()   { PGPASSWORD=$2 "$(bin)/psql" -X -qAt -h 127.0.0.1 -p "$(port)" -U "$1" -d "$3" -c "$4" 2>&1; }
old()   { (cd / && runuser -u postgres -- psql -X -p 5432 -qAt "$@" 2>&1); }
waittask() { while systemctl list-units --no-legend --state=activating 'dapg-task@*' | grep -q . || [ "$(sed -n 's/^STATE=//p' /var/lib/dapg/task)" = bezig ]; do sleep 0.3; done; sed -n 's/^STATE=//p' /var/lib/dapg/task; }
task()  { dapg task-start "$1" >/dev/null && waittask; }
job()   { # wacht op precies deze taak
	local id i; id=$(dapg job-submit "$@") || return 1
	for ((i = 0; i < 300; i++)); do
		grep -qE '^state=(klaar|mislukt)' "/var/spool/dapg/jobs/$id.job" 2>/dev/null && break; sleep 0.1
	done
	printf '%s|%s' "$(sed -n 's/^state=//p' "/var/spool/dapg/jobs/$id.job")" "$(cat "/var/spool/dapg/jobs/$id.log")"
}
# Net als DirectAdmin: eerst de eigen hooks, dan die van plugins.
hook()  { local n=$1 f; shift; for f in $DA/scripts/custom/$n/* $DA/scripts/custom/$n.sh $DA/plugins/*/hooks/$n.sh; do [ -x "$f" ] && { env -i PATH=/usr/bin:/bin "$@" "$f" || return $?; }; done; return 0; }
# Pagina opvragen zoals DirectAdmin: als de gebruiker uit plugin.conf.
page()  { # admin|user account querystring [post]
	local as=dapg; [ "$1" = admin ] && as=root
	(cd / && runuser -u $as -- env -i PATH=/usr/bin:/bin USER="$2" USERNAME="$2" SESSION_ID=s1 QUERY_STRING="$3" REQUEST_METHOD="$([ $# -gt 3 ] && echo POST || echo GET)" POST="${4:-}" $P/$1/index.html 2>&1); }
key()   { page "$1" "$2" "" | grep -oE 'name="key" value="[0-9a-f]+"' | head -1 | grep -oE '[0-9a-f]{64}'; }

# Schijf nabootsen: "<percentage> <MB vrij>" in /root/df; leeg = de echte.
mkdir -p /usr/local/sbin; cat > /usr/local/sbin/df <<'DF'
#!/bin/bash
[ -s /root/df ] || exec /usr/bin/df "$@"
read -r p f < /root/df; printf 'kop\n/dev/proef 100000 1 %s %s%% /\n' "$f" "$p"
DF
chmod 755 /usr/local/sbin/df; echo "40 60000" > /root/df
alerts() { cat /var/lib/dapg/alerts 2>/dev/null; }
wv() { sed -n "s/^$1=//p" /var/lib/dapg/watch 2>/dev/null; }
until_true() { local i; for ((i = 0; i < 100; i++)); do eval "$1" && return 0; sleep 0.2; done; return 1; }

PW1=TestAlleen-aaaa1111; PW2=TestAlleen-bbbb2222
section() { echo; echo "--- $*"; }
adm() { (cd / && runuser -u postgres -- "$(bin)/psql" -X -qAt -p "$(port)" "$@" 2>&1); }
st()  { sed -n "s/^$1=//p" /var/lib/dapg/server.state; }
sso() { (cd / && runuser -u dapg -- $P/bin/dapg sso "$@" 2>&1); }
jv()  { php -r 'echo json_decode($argv[1], true)[$argv[2]] ?? "";' "$1" "$2"; }
hasdb() { adm -c "select count(*) from pg_database where datname = '$1'"; }
newacc() { useradd -m "$1" 2>/dev/null; mkdir -p "$DA/data/users/$1"; printf 'username=%s\nsuspended=no\npostgresql=%s\n%s' "$1" "${2:-2}" "${3:+postgresql_size=$3
}" > "$DA/data/users/$1/user.conf"; hook user_create_post username="$1"; }
delacc() { rm -rf "${DA:?}/data/users/${1:?}"; userdel -r "$1" 2>/dev/null; }
# Twee klanten met een database, voor de delen die daar niet zelf op testen.
basis() {
	dapg db-create jan jan_shop; echo $PW1 | dapg user-create jan jan_web; dapg grant jan jan_web jan_shop
	dapg db-create janine janine_crm; echo $PW2 | dapg user-create janine janine_crm; dapg grant janine janine_crm janine_crm
}
