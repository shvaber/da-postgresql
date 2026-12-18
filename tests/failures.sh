#!/bin/bash
# Wat er misgaat op echte servers: geen internet, een dienst die niet start, een
# upgrade die halverwege stopt. Na afloop moet alles weer kloppen.
set -u
DA=/usr/local/directadmin; P=$DA/plugins/dapg; bad=0
t() { if [ "$2" = "$3" ]; then echo "ok    $1"; else bad=$((bad+1)); printf 'FOUT  %s\n      verwacht: %s\n      kreeg:    %s\n' "$1" "$2" "$3"; fi; }
st() { sed -n "s/^$1=//p" /var/lib/dapg/server.state 2>/dev/null; }
. /etc/os-release; case " $ID ${ID_LIKE:-} " in *debian*) FAM=debian;; *) FAM=rhel;; esac
svc() { [ $FAM = rhel ] && echo "postgresql-$1" || echo "postgresql@$1-dapg"; }
# Debian start een cluster via pg_ctlcluster; een kapotte binary werkt op beide.
block()   { mkdir -p "/etc/systemd/system/$(svc "$1").service.d"; printf '[Service]\nExecStartPre=/bin/false\n' > "/etc/systemd/system/$(svc "$1").service.d/test.conf"; systemctl daemon-reload; }
unblock() { rm -rf "/etc/systemd/system/$(svc "$1").service.d"; systemctl daemon-reload; systemctl reset-failed "$(svc "$1")" 2>/dev/null; }
sq() { (cd / && runuser -u postgres -- "$(st BIN_DIR)/psql" -X -qAt -p "$(st PORT)" "$@" 2>&1); }
v=$(sed -n 's/^PG_MAJOR=//p' /etc/dapg/dapg.conf)

case $1 in
before)
	echo "--- installatie die misgaat"
	cp /etc/hosts /root/hosts; printf '127.0.0.1 download.postgresql.org apt.postgresql.org\n' >> /etc/hosts
	DAPG_WAIT=yes $P/scripts/install.sh > /root/f1.log 2>&1; t "geen internet: installatie weigert" 1 $?
	t "en laat niets achter" "" "$(getent passwd dapg; ls /etc/systemd/system | grep dapg; find $DA/custombuild/custom -name 'dapg*'; ls /usr/local/bin/dapg 2>/dev/null; ls /etc/yum.repos.d 2>/dev/null | grep dapg)"
	cat /root/hosts > /etc/hosts
	block "$v"
	DAPG_WAIT=yes $P/scripts/install.sh > /root/f2.log 2>&1; t "dienst start niet: installatie mislukt" 1 $?
	t "telt niet als geïnstalleerd" "" "$(st MAJOR)"
	t "toestand op de beheerpagina" mislukt "$(sed -n 's/^STATE=//p' /var/lib/dapg/task)"
	$P/hooks/user_create_post.sh; t "hooks blijven stil zonder database" 0 $?
	unblock "$v"
	# De echte installatie hierna moet dit zelf oplossen.
	;;
upgrade)
	echo "--- upgrade die misgaat"
	n=$((v + 1)); port=$(st PORT)
	dapg db-create admin admin_proef; sq -d admin_proef -c 'create table p as select 42 as x'
	dapg set PG_MAJOR $n >/dev/null
	block $n; dapg upgrade > /root/f3.log 2>&1; t "nieuwe versie start niet: upgrade mislukt" 1 $?; unblock $n
	t "oude versie draait weer op dezelfde poort" "$v|42" "$(st MAJOR)|$(sq -d admin_proef -c 'select x from p')"
	t "poort ongewijzigd" "$port" "$(sq -d postgres -c 'show port')"
	t "melding klopt" 1 "$(grep -c "PostgreSQL $v draait weer zoals daarvoor" /root/f3.log)"
	sq -d postgres -c 'create database dicht allow_connections false'; was=$(sq -d postgres -c 'select pg_postmaster_start_time()')
	dapg upgrade > /root/f4.log 2>&1; t "database zonder verbindingen: upgrade geweigerd" 1 $?
	t "met naam, en zonder PostgreSQL te stoppen" "1|$was" "$(grep -c 'geen verbindingen toe.*dicht' /root/f4.log)|$(sq -d postgres -c 'select pg_postmaster_start_time()')"
	sq -d postgres -c 'drop database dicht'
	# Een kolomtype dat pg_upgrade zelf afkeurt.
	sq -d admin_proef -c 'create table r(x regproc)'
	dapg upgrade > /root/f5.log 2>&1; t "afgekeurd door pg_upgrade: upgrade mislukt" 1 $?
	t "oude versie draait nog steeds" "$v|42" "$(st MAJOR)|$(sq -d admin_proef -c 'select x from p')"
	if [ $FAM = rhel ]; then t "verslag van pg_upgrade is bewaard" 1 "$(find /var/lib/pgsql/dapg-upgrade.* -name 'tables_using_reg*' | head -1 | grep -c .)"; fi
	t "nieuwe datamap is weer weg" "" "$(ls -d /var/lib/pgsql/$n/data /var/lib/postgresql/$n/dapg 2>/dev/null)"
	dapg db-drop admin admin_proef; dapg set PG_MAJOR "$v" >/dev/null
	;;
esac
[ $bad -eq 0 ]
