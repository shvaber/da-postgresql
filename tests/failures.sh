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
has() { if grep -qF -- "$2" <<< "$3"; then echo "ok    $1"; else bad=$((bad+1)); printf 'FOUT  %s\n      zocht: %s\n      in:    %s\n' "$1" "$2" "$(head -c 300 <<< "$3")"; fi; }
no()  { if grep -qF -- "$2" <<< "$3"; then bad=$((bad+1)); printf 'FOUT  %s (gevonden: %s)\n' "$1" "$2"; else echo "ok    $1"; fi; }
page() { local as=dapg; [ "$1" = admin ] && as=root
	(cd / && runuser -u $as -- env -i PATH=/usr/bin:/bin USER="$2" USERNAME="$2" SESSION_ID=s1 QUERY_STRING="$3" REQUEST_METHOD="$([ $# -gt 3 ] && echo POST || echo GET)" POST="${4:-}" $P/$1/index.html 2>&1); }
key() { page "$1" "$2" "" | grep -oE 'name="key" value="[0-9a-f]+"' | head -1 | grep -oE '[0-9a-f]{64}'; }
waittask() { while systemctl list-units --no-legend --state=activating 'dapg-task@*' | grep -q . || [ "$(sed -n 's/^STATE=//p' /var/lib/dapg/task)" = bezig ]; do sleep 0.3; done; sed -n 's/^STATE=//p' /var/lib/dapg/task; }
inst() { local p; for p in "$@"; do if [ $FAM = rhel ]; then rpm -q "$p" >/dev/null 2>&1 && echo "$p"; else [ "$(dpkg-query -W -f='${Status}' "$p" 2>/dev/null)" = "install ok installed" ] && echo "$p"; fi; done; }
srvpkg() { [ $FAM = rhel ] && echo "postgresql$1-server" || echo "postgresql-$1"; }
sq() { (cd / && runuser -u postgres -- "$(st BIN_DIR)/psql" -X -qAt -p "$(st PORT)" "$@" 2>&1); }
v=$(sed -n 's/^PG_MAJOR=//p' /etc/dapg/dapg.conf)

case $1 in
before)
	echo "--- plugin installeren"
	# Pakket met versienummer in de naam: DirectAdmin zet het in plugins/dapg-2.
	cp -a $P $DA/plugins/dapg-2
	$DA/plugins/dapg-2/scripts/install.sh > /root/f00.log 2>&1; t "verkeerde map: installatie weigert" 1 $?
	has "met uitleg" "Upload het pakket als dapg.tar.gz" "$(cat /root/f00.log)"
	t "en laat niets achter" "" "$(getent passwd dapg; ls /etc/systemd/system | grep dapg; ls /var/lib/dapg /var/spool/dapg 2>/dev/null; find $DA/custombuild/custom -name 'dapg*'; ls /usr/local/bin/dapg 2>/dev/null)"
	$DA/plugins/dapg-2/scripts/uninstall.sh > /root/f00.log 2>&1; t "die kopie verwijderen kan" 0 $?
	has "zonder iets te veranderen" "niets veranderd" "$(cat /root/f00.log)"
	rm -rf $DA/plugins/dapg-2
	echo plugins_allowed_run_as=0 >> $DA/conf/directadmin.conf
	$P/scripts/install.sh > /root/f0.log 2>&1; t "plugins zonder eigen rechten: installatie weigert" 1 $?
	has "met uitleg" "plugins_allowed_run_as staat uit" "$(cat /root/f0.log)"
	t "en laat niets achter" "" "$(getent passwd dapg; ls /etc/systemd/system | grep dapg; find $DA/custombuild/custom -name 'dapg*'; ls /usr/local/bin/dapg 2>/dev/null)"
	sed -i '/^plugins_allowed_run_as=/d' $DA/conf/directadmin.conf
	cp /etc/hosts /root/hosts; printf '127.0.0.1 download.postgresql.org apt.postgresql.org\n' >> /etc/hosts
	$P/scripts/install.sh > /root/f1.log 2>&1; t "plugin installeren lukt ook zonder internet" 0 $?
	has "uitvoer toont de controle" "FOUT   Pakketbron" "$(cat /root/f1.log)"
	has "en wat de volgende stap is" "Activeer PostgreSQL op de beheerpagina" "$(cat /root/f1.log)"
	t "PostgreSQL zelf is nog niet geïnstalleerd" "" "$(st MAJOR)$(ls /etc/yum.repos.d/dapg.repo /etc/apt/sources.list.d/dapg.list 2>/dev/null)$(inst "$(srvpkg "$v")")"
	r=$(page admin admin ""); has "beheerpagina toont de checklist" "Pakketbron" "$r"
	has "met het probleem" '<li class="fout">' "$r"; has "en Activeren uitgeschakeld" "<button disabled>" "$r"; no "geen PHP-fouten" "Fatal" "$r"
	has "activeren wordt geweigerd" "Niet alle controles zijn in orde" "$(page admin admin "" "key=$(key admin admin)&do=activate&major=$v")"
	t "er is niets gestart" "" "$(cat /var/lib/dapg/task 2>/dev/null)"
	has "klantpagina: niet beschikbaar" "niet beschikbaar" "$(page user jan "")"
	cat /root/hosts > /etc/hosts
	r=$(page admin admin ""); has "met internet alles in orde" "Alles in orde" "$r"; no "geen rode punten" '<li class="fout">' "$r"
	has "bestaande PostgreSQL wordt genoemd" "blijft onaangeroerd" "$([ -s /root/oud-start ] && echo "$r" || echo blijft onaangeroerd)"
	has "andere versie kiezen en controleren" '<option value="16" selected>' "$(page admin admin "" "key=$(key admin admin)&do=check&major=16")"
	page admin admin "" "key=$(key admin admin)&do=check&major=$v" > /dev/null

	echo "--- activeren dat misgaat"
	block "$v"
	has "activeren start de installatie" "Installatie is gestart" "$(page admin admin "" "key=$(key admin admin)&do=activate&major=$v")"
	t "dienst start niet: installatie mislukt" mislukt "$(waittask)"
	t "telt niet als geïnstalleerd" "" "$(st MAJOR)"
	r=$(page admin admin ""); has "beheerpagina toont de fout" "Installatie is mislukt" "$r"; has "en weer de checklist" "activeren</button>" "$r"
	$P/hooks/user_create_post.sh; t "hooks blijven stil zonder database" 0 $?
	unblock "$v"

	echo "--- activeren"
	has "opnieuw activeren" "Installatie is gestart" "$(page admin admin "" "key=$(key admin admin)&do=activate&major=$v")"
	r=$(waittask); t "PostgreSQL $v is actief" "klaar|$v" "$r|$(st MAJOR)"; [ "$r" = klaar ] || tail -40 /var/log/dapg/task.log
	;;
upgrade)
	echo "--- instelling waarmee PostgreSQL niet start"
	c=$(find /etc/postgresql /var/lib/pgsql -name dapg.conf 2>/dev/null | head -1); cp "$c" /root/dapg.conf.oud
	mkdir -p "/etc/systemd/system/$(svc "$v").service.d"; printf '[Service]\nExecStartPre=/bin/sh -c "! grep -q max_connections.*77 %s"\n' "$c" > "/etc/systemd/system/$(svc "$v").service.d/test.conf"; systemctl daemon-reload
	dapg set MAX_CONNECTIONS 77 >/dev/null; dapg apply > /root/f2.log 2>&1; t "toepassen mislukt" 1 $?
	has "met uitleg" "PostgreSQL draait weer met de vorige" "$(cat /root/f2.log)"
	t "en PostgreSQL draait met de oude instellingen" "200|" "$(sq -d postgres -c 'show max_connections')|$(diff "$c" /root/dapg.conf.oud)"
	unblock "$v"; dapg set MAX_CONNECTIONS 200 >/dev/null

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
