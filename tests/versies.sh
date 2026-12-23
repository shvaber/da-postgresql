#!/bin/bash
# Testreeks voor de server zelf: updates via CustomBuild, een nieuwe hoofdversie,
# de plugin verwijderen en PostgreSQL verwijderen. Gebruik: tests/all.sh (deel c)
. /root/hulp.sh
basis
sql jan_web $PW1 jan_shop "create table items(id int, v vector(3)); insert into items values (1,'[1,2,3]'),(2,'[9,9,9]'); create index on items using hnsw (v vector_l2_ops)" >/dev/null

section "CustomBuild"
r=$(da build postgresql 2>&1); t "da build postgresql: exitcode" 0 "$?"; has "uitkomst staat onderaan" "Klaar: PostgreSQL" "$(tail -2 <<< "$r")"
r=$(da build pgvector 2>&1); has "da build pgvector" "Klaar: PostgreSQL" "$(tail -2 <<< "$r")"
has "da build show_updates: bij" "pgvector zijn bijgewerkt" "$(da build show_updates 2>&1 | tail -8)"
# Oudere pakketten neerzetten en echt laten bijwerken. Een pgvector-pakket eist
# soms de PostgreSQL waartegen het gebouwd is. Daarom: liefst allebei ouder, en
# anders alleen pgvector.
m=$(sed -n 's/^MAJOR=//p' /var/lib/dapg/server.state); sv=$(sed -n 's/^SERVICE=//p' /var/lib/dapg/server.state)
srv() { adm -c 'show server_version' | cut -d' ' -f1; }
now=$(srv); nowvec=$(adm -d dapg_template -c "select extversion from pg_extension where extname='vector'")
if [ -f /etc/yum.repos.d/dapg.repo ]; then
	versions() { dnf -q --disablerepo='*' --enablerepo='dapg-*' --showduplicates list "$1" 2>/dev/null | awk -v p="$1." 'index($1, p) == 1 { print $2 }' | sort -Vur; }
	sp=postgresql$m-server; vp=pgvector_$m; cur=$(rpm -q --qf '%{VERSION}-%{RELEASE}' $sp)
	place() { local l=(); [ "$1" = "$cur" ] || l=(postgresql$m{,-libs,-server,-contrib}-$1); dnf -y -q downgrade "${l[@]}" pgvector_$m-$2; }
else
	versions() { apt-cache madison "$1" | awk -F'|' '{ gsub(/ /, "", $2); print $2 }' | grep pgdg | sort -Vur; }
	sp=postgresql-$m; vp=postgresql-$m-pgvector; cur=$(dpkg-query -W -f '${Version}' $sp)
	place() { DEBIAN_FRONTEND=noninteractive apt-get -y -qq --no-remove install --allow-downgrades postgresql-$m=$1 postgresql-client-$m=$1 $vp=$2; }
fi
placed=no
for a in $(versions $sp | grep -v "^$now-" | head -1) $cur; do
	for b in $(versions $vp | grep -v "^$nowvec-"); do place $a $b >/root/downgrade.log 2>&1 && { placed=yes; break 2; }; done
done
t  "proefopstelling met oudere pakketten ($a, pgvector $b)" yes $placed
systemctl restart "$sv"; was=$(srv)
adm -c 'create database oudvec template template0' ; adm -d oudvec -c 'create extension vector'
t  "database met oude pgvector" "${b%%-*}" "$(adm -d oudvec -c "select extversion from pg_extension where extname='vector'")"
r=$(da build show_updates 2>&1 | tail -12); has "da build show_updates meldt pgvector" "Update voor pgvector: ${b%%-*}" "$r"
[ "$was" = "$now" ] || has "da build show_updates meldt PostgreSQL" "Update voor PostgreSQL: $was" "$r"
has "beheerpagina meldt de update" "Er is een update: PostgreSQL $now, pgvector $nowvec" "$(page admin admin "")"
da build postgresql >/root/update.log 2>&1; t "da build postgresql werkt alles bij ($was naar $now)" "$now" "$(srv)"
t  "pgvector in bestaande database bijgewerkt" "$nowvec" "$(adm -d oudvec -c "select extversion from pg_extension where extname='vector'")"; adm -c 'drop database oudvec'
has "daarna is alles bij" "pgvector zijn bijgewerkt" "$(da build show_updates 2>&1 | tail -8)"
r=$(da build postgresql_upgrade 2>&1); t "upgrade zonder hogere versie stopt met fout" 1 "$?"; has "met uitleg" "kies eerst een hogere versie" "$r"
no "lijst voor de CustomBuild-pagina blijft schoon" "dapg" "$(da build dump_versions 2>&1)"
(flock 5; sleep 4) 5> /var/lib/dapg/locks/server & sleep 0.5
(. $DA/custombuild/custom/hooks/updates/post/dapg.sh) </dev/null >/dev/null 2>&1; t "storing bij ons breekt CustomBuild niet af" 0 $?
has "maar wordt wel gemeld" "niet gelukt" "$(cat /var/lib/dapg/alerts)"; dapg alerts-clear; wait
if [ -f /etc/apt/sources.list.d/dapg.list ]; then
	cp /etc/apt/sources.list.d/dapg.list /etc/apt/sources.list.d/pgdg.list.save; dapg update >/dev/null 2>&1
	t "kopie van een bronbestand telt niet als andere bron" ja "$([ -f /etc/apt/sources.list.d/dapg.list ] && echo ja)"; rm -f /etc/apt/sources.list.d/pgdg.list.save
fi
t  "dagelijks onderhoud" 0 "$(rc x dapg maintain)"

section "naar een nieuwe hoofdversie"
from=$(sed -n 's/^MAJOR=//p' /var/lib/dapg/server.state); p0=$(port); to=$((from + 1))
(cd / && runuser -u postgres -- "$(bin)/psql" -X -q -p "$p0" -c "alter system set work_mem='7MB'")
dapg set PG_MAJOR $to >/dev/null
t  "upgrade $from -> $to" "klaar" "$(task upgrade)"; [ "$(sed -n 's/^STATE=//p' /var/lib/dapg/task)" = klaar ] || tail -40 /var/log/dapg/task.log
t  "zelfde poort" "$p0" "$(port)"
has "nieuwe versie draait" "$to." "$(sql jan_web $PW1 jan_shop 'show server_version')"
t  "gegevens en index mee" "1" "$(sql jan_web $PW1 jan_shop "set enable_seqscan=off; select id from items order by v <-> '[1,2,4]' limit 1")"
t  "instelling van de beheerder mee" "7MB" "$(sql jan_web $PW1 jan_shop 'show work_mem')"
# Afgebroken vlak nadat de nieuwe versie in gebruik kwam: niets weggooien.
sql jan_web $PW1 jan_shop "create table na_upgrade as select 1 as i" >/dev/null; cp /var/lib/dapg/server.state /root/state
sed -i "s/^MAJOR=.*/MAJOR=$from/; s/^OLD_MAJOR=.*/OLD_MAJOR=/; s/^UPGRADING=.*/UPGRADING=$to/; s#pgsql-$to/#pgsql-$from/#; s#postgresql/$to/#postgresql/$from/#; s/^SERVICE=postgresql-$to/SERVICE=postgresql-$from/; s/^SERVICE=postgresql@$to/SERVICE=postgresql@$from/; s#/var/lib/pgsql/$to/#/var/lib/pgsql/$from/#" /var/lib/dapg/server.state
has "afgebroken upgrade wordt afgerond" "was al overgegaan op PostgreSQL $to" "$(dapg upgrade 2>&1)"
t  "zonder gegevens te verliezen" 1 "$(sql jan_web $PW1 jan_shop 'select i from na_upgrade')"
t  "en met de juiste toestand" "$(sort /root/state)" "$(sort /var/lib/dapg/server.state)"
t  "nieuwe database na upgrade" 0 "$(rc x dapg db-create janine janine_na)"
! dapg set PG_MAJOR $((to + 1)) >/dev/null 2>&1 || has "tweede upgrade pas na opruimen" "ruim eerst" "$(dapg upgrade 2>&1)"
t  "oude data opruimen" "klaar" "$(task cleanup)"
t  "nog steeds bereikbaar" "1" "$(sql jan_web $PW1 jan_shop 'select 1')"
[ ! -s /root/oud-start ] || t "bestaande PostgreSQL nog steeds onaangeroerd" "$(cat /root/oud-start)" "$(old -d postgres -c 'select pg_postmaster_start_time()')"

section "plugin verwijderen en terugzetten"
# Een kopie in plugins/dapg-2 (pakket met versienummer in de naam) verwijderen
# mag niets van de echte plugin weghalen.
cp -a $P $DA/plugins/dapg-2
t  "verkeerde kopie verwijderen" 0 "$(rc x $DA/plugins/dapg-2/scripts/uninstall.sh)"
rm -rf $DA/plugins/dapg-2
t  "echte plugin blijft compleet" "dapg-maintenance.timer|$P/bin/dapg|yes" "$(ls /etc/systemd/system | grep -x dapg-maintenance.timer)|$(readlink /usr/local/bin/dapg)|$(find $DA/custombuild/custom -name 'dapg*' | grep -q . && echo yes)"
t  "en blijft draaien" "active" "$(systemctl is-active dapg-maintenance.timer)"
t  "verwijderen" 0 "$(rc x $P/scripts/uninstall.sh)"
t  "niets van dapg in CustomBuild" "" "$(find $DA/custombuild/custom -name 'dapg*')"
t  "Adminer weg, eigen webapp van de beheerder blijft" "eigenapp=eigenapp||" "$(paste -sd'|' $DA/custombuild/custom/webapps.list)|$(ls -d /var/www/html/dapg-adminer /var/lib/dapg/adminer 2>/dev/null)|$(adm -c "select rolname from pg_roles where rolname like '%adminer%' or rolname like 'sso.%'")"
t  "eigen hook van de beheerder blijft" "$DA/custombuild/custom/hooks/updates/post/eigen.sh" "$(find $DA/custombuild/custom/hooks -type f)"
t  "pakketvelden als vanouds" 'homedir=type=listbox&string=Schijf&default=/home' "$(cat $DA/data/admin/custom_package_items.conf)"
t  "geen systemd-onderdelen over" "" "$(ls /etc/systemd/system | grep dapg)"
t  "databases draaien door" "1" "$(sql jan_web $PW1 jan_shop 'select 1')"
has "opnieuw installeren pakt alles op" "blijft ongewijzigd" "$($P/scripts/install.sh 2>&1)"
has "klantpagina werkt weer" "jan_shop" "$(page user jan "")"
t  "Adminer is er ook weer" "6.3.3|index.php" "$(st ADMINER)|$(ls /var/www/html/dapg-adminer)"

section "PostgreSQL volledig verwijderen"
stv() { sed -n "s/^$1=//p" /var/lib/dapg/server.state 2>/dev/null; }
. /etc/os-release; case " $ID ${ID_LIKE:-} " in *debian*) FAM=debian;; *) FAM=rhel;; esac
inst() { local p; for p in "$@"; do if [ $FAM = rhel ]; then rpm -q "$p" >/dev/null 2>&1 && echo "$p"; else [ "$(dpkg-query -W -f='${Status}' "$p" 2>/dev/null)" = "install ok installed" ] && echo "$p"; fi; done; }
pkgs() { if [ $FAM = rhel ]; then echo "postgresql$1 postgresql$1-server pgvector_$1"; else echo "postgresql-$1 postgresql-client-$1 postgresql-$1-pgvector"; fi; }
maj=$(stv MAJOR); prev=$((maj - 1)); data=$(stv DATA_DIR); svc=$(stv SERVICE)
sql jan_web $PW1 jan_shop "create table laatste as select 'bewaard' as v" >/dev/null
has "zonder --confirm alleen uitleg" "dapg remove-server --confirm" "$(dapg remove-server 2>&1)"
t  "en verandert er niets" "1|$maj" "$(rc x dapg remove-server)|$(stv MAJOR)"
has "beheerpagina biedt verwijderen aan" "Alles verwijderen" "$(page admin admin "")"
has "verkeerde bevestiging geweigerd" "Er is niets verwijderd" "$(page admin admin "" "key=$(key admin admin)&do=remove&confirm=ja")"
# Een tabel die vastzit: de export mislukt en alles blijft zoals het was.
(cd / && runuser -u postgres -- "$(bin)/psql" -X -q -p "$(port)" -d jan_shop -c "begin; lock table items in access exclusive mode; select pg_sleep(120)") >/dev/null 2>&1 &
sleep 1
dapg remove-server --confirm > /root/rm1.log 2>&1; t "export lukt niet: verwijderen mislukt" 1 $?
has "met uitleg" "Er is niets verwijderd" "$(cat /root/rm1.log)"
t  "alles staat er nog" "$maj|1" "$(stv MAJOR)|$(sql jan_web $PW1 jan_shop 'select 1')"
t  "geen halve export achtergebleven" "" "$(ls -d /var/lib/dapg-export-* 2>/dev/null)"
# Onderbroken, bijvoorbeeld door een herstart: klanten blijven afgesloten tot de beheerder kiest.
timeout -s KILL 4 dapg remove-server --confirm >/dev/null 2>&1
adm -c "select pg_terminate_backend(pid) from pg_stat_activity where query like '%pg_sleep(120)%' and pid <> pg_backend_pid()" >/dev/null
while pgrep -x pg_dump >/dev/null; do sleep 0.2; done
has "beheerpagina meldt het onderbroken verwijderen" "niet afgerond" "$(page admin admin "")"
has "klantopdrachten worden geweigerd" "wordt van deze server verwijderd" "$(dapg db-create admin admin_tmp 2>&1)"
has "klantpagina ook" "wordt van deze server verwijderd" "$(page user jan "")"
t  "klant kan niet verbinden" "" "$(sql jan_web $PW1 jan_shop 'select 1' | grep -x 1)"
has "afbreken via de beheerpagina" "Verwijderen is afgebroken" "$(page admin admin "" "key=$(key admin admin)&do=remove_cancel")"
t  "klant kan weer verbinden" 1 "$(sql jan_web $PW1 jan_shop 'select 1')"
wait; rm -rf /var/lib/dapg-export-*
# En nu echt.
dapg backup > /root/b2.log 2>&1; t "serverback-up vlak voor het verwijderen" 0 $?
has "bevestigd: verwijderen gestart" "Verwijderen van PostgreSQL is gestart" "$(page admin admin "" "key=$(key admin admin)&do=remove&confirm=Verwijderen")"
r=$(waittask); t "verwijderen lukt" klaar "$r"; [ "$r" = klaar ] || tail -40 /var/log/dapg/task.log
dir=$(sed -n 's/^EXPORT=//p' /var/lib/dapg/removed)
t  "export alleen voor root" "700|root" "$(stat -c '%a|%U' "$dir")"
has "inhoudsopgave per account" "$(printf 'jan_shop\tjan\tjan_shop.dump')" "$(cat "$dir/inhoud.txt")"
t  "export is een echte dump" PGDMP "$(head -c 5 "$dir/jan_shop.dump")"
has "databasegebruikers gaan mee" "ROLE jan_web" "$(cat "$dir/rollen.sql")"
t  "Adminer ook weg" "eigenapp=eigenapp|" "$(paste -sd'|' $DA/custombuild/custom/webapps.list)|$(ls -d /var/www/html/dapg-adminer /var/lib/dapg/adminer 2>/dev/null)"
t  "dienst en data weg" "|" "$(systemctl is-enabled "$svc" 2>/dev/null | grep -x enabled)|$(ls -d "$data" 2>/dev/null)"
t  "pakketten van beide versies weg" "" "$(inst $(pkgs $prev) $(pkgs $maj))"
t  "geen resten van de clusters" "" "$(ls -d /etc/postgresql/$prev/dapg /etc/postgresql/$maj/dapg /var/lib/postgresql/$maj/dapg /var/lib/pgsql/$maj/data 2>/dev/null)"
t  "pakketbron weg" "" "$(ls /etc/yum.repos.d/dapg.repo /etc/apt/sources.list.d/dapg.list /etc/apt/preferences.d/dapg 2>/dev/null)"
if [ -s /root/oud-start ]; then
	t "bestaande PostgreSQL draait door, niet herstart" "$(cat /root/oud-start)|van de beheerder" "$(old -d postgres -c 'select pg_postmaster_start_time()')|$(old -d bestaand -c 'select v from t')"
fi
r=$(page admin admin ""); has "beheerpagina noemt de export" "$dir" "$r"; has "en biedt opnieuw activeren" "activeren</button>" "$r"
has "klantpagina: niet beschikbaar" "niet beschikbaar" "$(page user jan "")"
hook user_create_post username=jan; t "hooks blijven stil" 0 $?
t  "plugin werkt nog" 0 "$(rc x dapg status)"
# Opnieuw activeren en een database uit de export terugzetten.
dapg set PG_MAJOR "$maj" >/dev/null
t  "opnieuw activeren, met dezelfde versie" klaar "$(task install)"
dapg db-create jan jan_shop; echo $PW1 | dapg user-create jan jan_web; dapg grant jan jan_web jan_shop
install -d -o jan -g jan /home/jan/pgsql_backups; install -o jan -g jan -m 0600 "$dir/jan_shop.dump" /home/jan/pgsql_backups/terug.dump
has "export is via de klantpagina te importeren" "klaar|" "$(job jan import jan_shop terug.dump yes)"
t  "met de gegevens van vlak voor het verwijderen" bewaard "$(sql jan_web $PW1 jan_shop 'select v from laatste')"
t  "serverback-up staat er nog" "volledig" "$(sed -n 's/^RESULT=//p' "/var/lib/dapg-backup/$(ls /var/lib/dapg-backup | grep '^20' | tail -1)/status")"
r=$(dapg backup-restore --all 2>&1); has "alle accounts terug uit de serverback-up" "janine: teruggezet" "$r"
t  "met het oude wachtwoord" "own.janine_crm" "$(sql janine_crm $PW2 janine_crm 'select current_user')"; has "wat er al was, blijft" "jan_shop bestond al" "$r"

echo; echo "RESULTAAT: $ok goed, $bad fout"; [ $bad -eq 0 ]
