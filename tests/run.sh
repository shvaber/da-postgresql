#!/bin/bash
# Testreeks; draait in de container van tests/start.sh. Gebruik: tests/all.sh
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

PW1=TestAlleen-aaaa1111; PW2=TestAlleen-bbbb2222
section() { echo; echo "--- $*"; }

section "naast bestaande software"
if [ -s /root/oud-start ]; then
	t "bestaande PostgreSQL onaangeroerd" "van de beheerder" "$(old -d bestaand -c 'select v from t')"
	t "bestaande PostgreSQL niet herstart" "$(cat /root/oud-start)" "$(old -d postgres -c 'select pg_postmaster_start_time()')"
else t "zonder andere PostgreSQL de standaardpoort" 5432 "$(port)"; fi
t  "eigen CustomBuild-hook staat er nog" 'echo "eigen CustomBuild-hook"' "$(cat $DA/custombuild/custom/hooks/updates/post/eigen.sh)"
has "bestaand pakketveld intact" 'homedir=type=listbox&string=Schijf&default=/home' "$(cat $DA/data/admin/custom_package_items.conf)"
t  "pakketveld één keer aanwezig" 1 "$(grep -c '^postgresql=' $DA/data/admin/custom_package_items.conf)"
if [ -f /etc/yum.repos.d/dapg.repo ]; then
	t "libpq-devel komt nog van het systeem (nodig voor PHP)" 0 "$(rc x dnf -y -q install libpq-devel)"
	no "pakketbron biedt geen -devel" devel "$(dnf -q --disablerepo='*' --enablerepo='dapg-*' list available 2>/dev/null)"
else
	t "libpq-dev installeerbaar (nodig voor PHP)" 0 "$(DEBIAN_FRONTEND=noninteractive rc x apt-get -y -qq install libpq-dev)"
	no "andere PostgreSQL-pakketten blijven van Debian" pgdg "$(apt-cache policy pgbouncer | grep Candidate)"
fi

t  "geen pluginbestand van een ander dan root of diradmin" "" "$(find $P ! -user root ! -user diradmin)"
t  "niets door iedereen te beschrijven" "" "$(find $P /etc/dapg /var/lib/dapg /var/log/dapg /var/spool/dapg ! -type l -perm -o+w)"

section "databases en gebruikers"
t  "database aanmaken" 0 "$(rc x dapg db-create jan jan_shop)"
t  "gebruiker aanmaken" 0 "$(echo $PW1 | dapg user-create jan jan_web >/dev/null 2>&1; echo $?)"
has "zonder toegang geen verbinding" "permission denied" "$(sql jan_web $PW1 jan_shop 'select 1')"
t  "toegang geven" 0 "$(rc x dapg grant jan jan_web jan_shop)"
t  "inloggen werkt, eigendom bij de database" "own.jan_shop|jan_web" "$(sql jan_web $PW1 jan_shop 'select current_user, session_user')"
has "fout wachtwoord geweigerd" "password authentication failed" "$(sql jan_web verkeerd-wachtwoord jan_shop 'select 1')"
t  "pgvector direct bruikbaar" "1" "$(sql jan_web $PW1 jan_shop "create table items(id int, v vector(3)); insert into items values (1,'[1,2,3]'),(2,'[9,9,9]'); create index on items using hnsw (v vector_l2_ops); select id from items order by v <-> '[1,2,4]' limit 1")"
t  "gewone extensie door de klant zelf" "" "$(sql jan_web $PW1 jan_shop 'create extension pg_trgm')"
t  "extensie via dapg" 0 "$(rc x dapg ext-enable jan jan_shop hstore)"
has "extensielijst" '"name" : "hstore", "installed" : "1' "$(dapg ext-list jan jan_shop)"
t  "tweede database" 0 "$(rc x dapg db-create jan jan_blog)"
has "limiet van het pakket (2)" "maximum van 2" "$(dapg db-create jan jan_derde 2>&1)"
has "pakket met 0" "maximum van 0" "$(dapg db-create piet piet_a 2>&1)"
t  "onbeperkt pakket" "unlimited" "$(dapg account-info admin | /usr/local/bin/php -n -r 'echo json_decode(stream_get_contents(STDIN),true)["limit"];')"
t  "standaard zonder pakketwaarde" "5" "$(dapg account-info janine | /usr/local/bin/php -n -r 'echo json_decode(stream_get_contents(STDIN),true)["limit"];')"
for n in "jan_Hoofd" "jan_a b" "janine_x" "jan_" "jan_x;y" "shop" "jan_$(printf 'a%.0s' {1..60})"; do t "ongeldige naam geweigerd: ${n:0:14}" 1 "$(rc x dapg db-create jan "$n")"; done
has "te kort wachtwoord geweigerd" "12 tot 128" "$(echo kort | dapg user-create jan jan_kort 2>&1)"

section "verbinden vanuit PHP"
if [ -f /etc/yum.repos.d/dapg.repo ]; then dnf -y -q install php-pgsql >/dev/null 2>&1; else DEBIAN_FRONTEND=noninteractive apt-get -y -qq install php-pgsql >/dev/null 2>&1; fi
t  "PDO met SCRAM en pgvector, zonder waarschuwingen" "1" "$(php -r '$d = new PDO("pgsql:host=127.0.0.1;port='"$(port)"';dbname=jan_shop", "jan_web", "'$PW1'", [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION]); $q = $d->prepare("select id from items order by v <-> cast(? as vector) limit 1"); $q->execute(["[1,2,4]"]); echo $q->fetchColumn();' 2>&1)"
if [ -f /etc/yum.repos.d/dapg.repo ]; then
	t "systeem houdt zijn eigen libpq" "" "$(ldconfig -p | grep -E 'libpq\.so' | grep pgsql-)"
	dnf -y -q reinstall "postgresql$(sed -n 's/^MAJOR=//p' /var/lib/dapg/server.state)-libs" >/dev/null 2>&1
	dapg maintain; t "ook nadat het pakket opnieuw is geplaatst" "" "$(ldconfig -p | grep -E 'libpq\.so' | grep pgsql-)"
fi

has "php-check toont elke PHP-versie" "PHP 8.3 (/usr/local/php83)" "$(dapg php-check 2>&1)"

section "scheiding tussen klanten"
dapg db-create janine janine_crm; echo $PW2 | dapg user-create janine janine_crm; dapg grant janine janine_crm janine_crm
no "jan ziet niets van janine" janine "$(dapg account-info jan)"
has "jan kan niet bij de database van janine" "permission denied" "$(sql jan_web $PW1 janine_crm 'select 1')"
has "jan kan niet bij de systeemdatabase" "permission denied" "$(sql jan_web $PW1 postgres 'select 1')"
has "jan kan niet bij het sjabloon" "permission denied" "$(sql jan_web $PW1 dapg_template 'select 1')"
has "andermans database niet te verwijderen" "bestaat niet binnen dit account" "$(dapg db-drop jan janine_crm 2>&1)"
has "andermans gebruiker niet te wijzigen" "bestaat niet binnen dit account" "$(echo $PW1 | dapg user-password jan janine_crm 2>&1)"
has "andermans database niet te koppelen" "bestaat niet binnen dit account" "$(dapg grant jan jan_web janine_crm 2>&1)"
has "klant kan geen rollen maken" "permission denied" "$(sql jan_web $PW1 jan_shop 'create role x')"
has "klant kan geen serverbestanden lezen" "permission denied" "$(sql jan_web $PW1 jan_shop "select pg_read_file('PG_VERSION')")"
t  "beheerrol is geen superuser" "f" "$(cd / && runuser -u dapg -- "$(bin)/psql" -X -qAt -h /run/postgresql -p "$(port)" -d postgres -c 'select rolsuper from pg_roles where rolname=current_user')"
has "beheerrol alleen lokaal" "password authentication failed" "$(sql dapg x postgres 'select 1')"
t  "alleen lokaal bereikbaar" "localhost" "$(cd / && runuser -u postgres -- "$(bin)/psql" -X -qAt -p "$(port)" -c 'show listen_addresses')"
has "klantgebruiker dapg heeft geen beheertoegang" "alleen als root" "$(cd / && runuser -u dapg -- $P/bin/dapg upgrade-cleanup 2>&1)"

section "tweede gebruiker en intrekken"
echo $PW2 | dapg user-create jan jan_lees; dapg grant jan jan_lees jan_shop
t  "deelt tabellen met de eerste" "2" "$(sql jan_lees $PW2 jan_shop 'select count(*) from items')"
sql jan_lees $PW2 jan_shop 'reset role; create table los(i int)' >/dev/null
t  "toegang intrekken" 0 "$(rc x dapg revoke jan jan_lees jan_shop)"
has "geen toegang meer" "permission denied" "$(sql jan_lees $PW2 jan_shop 'select 1')"
t  "tabel bleef en is van de database" "own.jan_shop" "$(sql jan_web $PW1 jan_shop "select tableowner from pg_tables where tablename='los'")"
t  "gebruiker verwijderen" 0 "$(rc x dapg user-drop jan jan_lees)"
t  "nieuw wachtwoord werkt" "1" "$(echo $PW2 | dapg user-password jan jan_web; sql jan_web $PW2 jan_shop 'select 1')"
echo $PW1 | dapg user-password jan jan_web

section "verbindingen verdelen"
adm() { (cd / && runuser -u postgres -- "$(bin)/psql" -X -qAt -p "$(port)" "$@" 2>&1); }
for i in 1 2 3 4; do echo $PW2 | dapg user-create jan jan_c$i; done
t  "account samen binnen het maximum van 40" "5|40" "$(adm -c "select count(*), sum(rolconnlimit) from pg_roles where rolname ~ '^jan_(web|c[0-9])$'")"
for i in 1 2 3 4; do dapg user-drop jan jan_c$i; done
t  "daarna weer het maximum per gebruiker" "20" "$(adm -c "select rolconnlimit from pg_roles where rolname = 'jan_web'")"
t  "beheer houdt eigen verbindingen over" "10|t" "$(adm -c 'show reserved_connections')|$(adm -c "select pg_has_role('dapg', 'pg_use_reserved_connections', 'member')")"
dapg db-create janine janine_sjabloon; echo $PW2 | dapg user-create janine janine_s; dapg grant janine janine_s janine_sjabloon
sql janine_s $PW2 janine_sjabloon 'alter database janine_sjabloon is_template true' >/dev/null
t  "als sjabloon gemarkeerde database is te verwijderen" 0 "$(rc x dapg db-drop janine janine_sjabloon)"; dapg user-drop janine janine_s

section "export en import"
r=$(job jan export jan_shop); has "export" "klaar|Export staat klaar" "$r"
f=$(ls /home/jan/pgsql_backups); t "bestand is van de klant en afgeschermd" "jan 600" "$(stat -c '%U %a' "/home/jan/pgsql_backups/$f")"
has "bestandenlijst" "$f" "$(dapg files jan)"
has "import in lege database" "klaar|Import voltooid zonder fouten" "$(job jan import jan_blog "$f" yes)"
t  "gegevens overgekomen, vector werkt" "2" "$(dapg grant jan jan_web jan_blog; sql jan_web $PW1 jan_blog "select id from items order by v <-> '[9,9,8]' limit 1")"
runuser -u jan -- sh -c 'printf "create table goed(i int);\n\\\\echo hallo\ncreate table ook(i int);\n" > ~/pgsql_backups/opdracht.sql'
r=$(job jan import jan_blog opdracht.sql no); has "psql-opdrachten in een import staan uit" "restricted" "$r"
runuser -u jan -- "$(bin)/psql" --version >/dev/null
PGPASSWORD=$PW1 "$(bin)/pg_dump" -h 127.0.0.1 -p "$(port)" -U jan_web -Fc jan_shop > /home/jan/pgsql_backups/eigen.dump; chown jan: /home/jan/pgsql_backups/eigen.dump
has "import van een .dump" "klaar|Import voltooid zonder fouten" "$(job jan import jan_blog eigen.dump yes)"
t  "gebruiker houdt toegang na leegmaken" "own.jan_blog" "$(sql jan_web $PW1 jan_blog 'select current_user')"
r=$(job jan export jan_shop)
sql jan_web $PW1 jan_shop "create table tekst as select 'COMMENT ON EXTENSION vector IS iets'::text as v" >/dev/null; sleep 1
r=$(job jan export jan_shop); f=$(ls -t /home/jan/pgsql_backups/*.gz | head -1); r=$(job jan import jan_blog "${f##*/}" yes)
t  "tekst die op een opdracht lijkt blijft in de data" "COMMENT ON EXTENSION vector IS iets" "$(sql jan_web $PW1 jan_blog 'select v from tekst')"
has "volgorde van taken klopt" "import" "$(dapg jobs jan | cut -c1-40)"
has "onbekend bestand" "niet gevonden" "$(job jan import jan_blog bestaatniet.sql no)"
has "pad buiten de map geweigerd" "ongeldige bestandsnaam" "$(dapg job-submit jan import jan_blog ../../x.sql no 2>&1)"
runuser -u jan -- sh -c 'cd ~/pgsql_backups; printf "create table van_elders(i int);\ninsert into van_elders values (7);\nalter table van_elders owner to iemand;\n" > elders.sql; mkfifo wacht.sql; echo "select pg_sleep(8);" > traag.sql'
cp "/home/jan/pgsql_backups/$f" /root/heel.gz 2>/dev/null || cp "$f" /root/heel.gz; head -c 600 /root/heel.gz > /home/jan/pgsql_backups/kapot.sql.gz; chown jan: /home/jan/pgsql_backups/kapot.sql.gz
r=$(job jan import jan_blog kapot.sql.gz yes); has "kapot bestand: import mislukt" "mislukt|" "$r"; has "en de huidige database blijft" "is niet gewijzigd" "$r"
t  "met alle gegevens" "2" "$(sql jan_web $PW1 jan_blog 'select count(*) from items')"
r=$(job jan import jan_blog elders.sql yes); has "onbekende eigenaren zijn geen fout" "klaar|" "$r"; has "maar worden wel gemeld" "rollen die hier niet bestaan" "$r"
t  "inhoud vervangen" "7|0" "$(sql jan_web $PW1 jan_blog "select i, (select count(*) from pg_tables where tablename='items') from van_elders")"
has "bestand dat nooit eindigt wordt geweigerd" "niet gevonden" "$(job jan import jan_blog wacht.sql no)"; rm -f /home/jan/pgsql_backups/wacht.sql
dapg job-submit jan import jan_blog traag.sql no >/dev/null; sleep 1; t0=$(date +%s)
has "trage taak houdt een andere klant niet op" "klaar|Export staat klaar" "$(job janine export janine_crm)"; has "en de bestandenlijst ook niet" "janine_crm" "$(dapg files janine)"
t  "binnen enkele seconden" ja "$([ $(($(date +%s) - t0)) -lt 6 ] && echo ja || echo nee)"
while grep -lq '^state=bezig' /var/spool/dapg/jobs/*.job; do sleep 0.3; done
while [ "$(systemctl is-active dapg-worker.service)" = activating ]; do sleep 0.2; done
for x in /var/spool/dapg/jobs/*.job; do l=$x; done; sed -i 's/^state=.*/state=bezig/' "$l"; job janine export janine_crm >/dev/null
t  "blijven liggen bij een herstart: afgebroken" afgebroken "$(sed -n 's/^state=//p' "$l")"
t  "geen tijdelijke inlog achtergebleven" "0" "$(cd / && runuser -u postgres -- "$(bin)/psql" -X -qAt -p "$(port)" -c "select count(*) from pg_roles where rolname like 'imp.%'")"

section "pagina's"
r=$(page user jan ""); has "klantpagina toont database" "jan_shop" "$r"; no "geen namen van anderen" janine "$r"; no "geen PHP-fouten" "Fatal" "$r"
r=$(page user jan "db=jan_shop"); has "databasepagina" "Toegang intrekken" "$r"; has "extensies zichtbaar" "pgvector" "$r"
r=$(page user jan "db=janine_crm"); no "andermans database niet op te vragen" "janine_crm" "$r"
has "formulier zonder kenmerk geweigerd" "verlopen" "$(page user jan "" "do=drop&db=jan_blog&confirm=jan_blog")"
has "kenmerk van een ander account geweigerd" "verlopen" "$(page user jan "" "key=$(key user janine)&do=drop&db=jan_blog&confirm=jan_blog")"
has "verwijderen vraagt de naam" "er is niets verwijderd" "$(page user jan "" "key=$(key user jan)&do=drop&db=jan_blog&confirm=fout")"
has "verwijderen met naam" "De database is verwijderd" "$(page user jan "" "key=$(key user jan)&do=drop&db=jan_blog&confirm=jan_blog")"
r=$(page user jan "" "key=$(key user jan)&do=create&name=Wiki&withuser=yes"); has "database met gebruiker aanmaken" "DB_DATABASE=jan_wiki" "$r"
pw=$(sed -n 's/^DB_PASSWORD=\([A-Za-z0-9]*\).*/\1/p' <<< "$r"); t "getoonde gegevens werken" "own.jan_wiki" "$(sql jan_wiki "$pw" jan_wiki 'select current_user')"
has "limiet op de pagina" "maximum van dit pakket" "$(page user jan "")"
has "pakket zonder PostgreSQL" "zit niet in dit pakket" "$(page user piet "")"
has "onbekend account" "niet bekend" "$(page user vreemd "")"
r=$(page admin admin ""); has "beheerpagina toont versie" "pgvector" "$r"; has "accounts in overzicht" "janine" "$r"; no "geen PHP-fouten" "Fatal" "$r"
has "instellingen opslaan" "opgeslagen" "$(page admin admin "" "key=$(key admin admin)&do=settings&DEFAULT_LIMIT=3&CONNECTIONS_PER_USER=15&CONNECTIONS_PER_ACCOUNT=40&FOLLOW_DA_UPDATES=yes&ACCOUNT_BACKUP=yes")"
t  "instelling actief" "3" "$(sed -n 's/^DEFAULT_LIMIT=//p' /etc/dapg/dapg.conf)"
has "ongeldige instelling geweigerd" "ongeldige waarde" "$(page admin admin "" "key=$(key admin admin)&do=settings&DEFAULT_LIMIT=veel&CONNECTIONS_PER_USER=15" | tr 'O' 'o')"

section "Adminer"
st()  { sed -n "s/^$1=//p" /var/lib/dapg/server.state; }
sso() { (cd / && runuser -u dapg -- $P/bin/dapg sso "$@" 2>&1); }
jv()  { php -r 'echo json_decode($argv[1], true)[$argv[2]] ?? "";' "$1" "$2"; }
t  "geïnstalleerd met de activering" "6.3.3" "$(st ADMINER)"
t  "in de webmap alleen het startbestand" "index.php" "$(ls /var/www/html/dapg-adminer)"
t  "Adminer zelf ongewijzigd, buiten de webmap" "3ee6992bb46e04472c8f1d6e9282791a753b9db5c01182145fc763720795b24b" "$(sha256sum < /var/lib/dapg/adminer/adminer.php | cut -d' ' -f1)"
t  "regels met de juiste poort" 1 "$(grep -c "'127.0.0.1:$(port)'" /var/lib/dapg/adminer/adminer-plugins.php)"
t  "in webapps.list, eigen regel van de beheerder blijft" "eigenapp=eigenapp|dapg-adminer=dapg-adminer" "$(paste -sd'|' $DA/custombuild/custom/webapps.list)"
t  "webserver één keer bijgewerkt via CustomBuild" "eigenapp=eigenapp|dapg-adminer=dapg-adminer" "$(cat /root/rewrite_confs.log)"
t  "adres op de hostnaam" "https://test.local/dapg-adminer/" "$(st ADMINER_URL)"
has "status noemt Adminer" "Adminer    : 6.3.3" "$(dapg status)"
t  "nog een keer installeren verandert niets" "0|1" "$(rc x dapg adminer)|$(grep -c . /root/rewrite_confs.log)"

j=$(sso jan jan_shop); spw=$(jv "$j" password)
t  "tijdelijke login" "sso.jan|jan_shop|32" "$(jv "$j" user)|$(jv "$j" db)|${#spw}"
t  "werkt als eigenaar van de database" "own.jan_shop|sso.jan" "$(sql sso.jan "$spw" jan_shop 'select current_user, session_user')"
t  "ook in de andere databases van jan" "own.jan_wiki" "$(sql sso.jan "$spw" jan_wiki 'select current_user')"
has "niet bij janine" "permission denied" "$(sql sso.jan "$spw" janine_crm 'select 1')"
has "niet bij het sjabloon" "permission denied" "$(sql sso.jan "$spw" dapg_template 'select 1')"
has "in postgres alleen kijken" "permission denied" "$(sql sso.jan "$spw" postgres 'create table x(i int)')"
has "kan zijn geldigheid niet verlengen" "permission denied" "$(sql sso.jan "$spw" jan_shop "alter role \"sso.jan\" valid until 'infinity'")"
t  "geldig voor 4 uur, 3 verbindingen" "t|3" "$(adm -c "select rolvaliduntil between now() + interval '239 minutes' and now() + interval '241 minutes', rolconnlimit from pg_roles where rolname = 'sso.jan'")"
t  "geen gewone gebruiker op de klantpagina" "" "$(cd / && runuser -u dapg -- $P/bin/dapg account-info jan | grep -o 'sso\.jan')"
t  "telt niet mee bij de verbindingen van jan" "15" "$(dapg maintain >/dev/null 2>&1; adm -c "select rolconnlimit from pg_roles where rolname = 'jan_web'")"
has "andermans database geweigerd" "bestaat niet binnen dit account" "$(sso jan janine_crm)"
has "zonder database: uitleg" "maak eerst een database aan" "$(sso admin)"
has "alleen voor de klantpagina en root" "geen toegang" "$(cd / && runuser -u jan -- $P/bin/dapg sso jan 2>&1)"
j2=$(sso jan); spw2=$(jv "$j2" password)
has "nieuwe klik: vorig wachtwoord vervalt" "password authentication failed" "$(sql sso.jan "$spw" jan_shop 'select 1')"
t  "nieuwe werkt, eerste database als standaard" "1|jan_shop" "$(sql sso.jan "$spw2" jan_shop 'select 1')|$(jv "$j2" db)"

# De knop in DirectAdmin: RAW-modus, het script maakt het hele antwoord.
raw() { (cd / && runuser -u dapg -- env -i PATH=/usr/bin:/bin USER=jan USERNAME=jan SESSION_ID=s1 QUERY_STRING= REQUEST_METHOD=POST POST="$1" $P/user/adminer.raw 2>&1); }
has "knop op de klantpagina" "adminer.raw" "$(page user jan "")"
has "knop op de databasepagina" 'name="db" value="jan_wiki"' "$(page user jan "db=jan_wiki")"
r=$(raw "key=$(key user jan)&db=jan_wiki")
t  "antwoord begint met de statusregel" "HTTP/1.1 200 OK" "$(head -1 <<< "$r")"
has "formulier naar Adminer" 'action="https://test.local/dapg-adminer/"' "$r"
has "met de tijdelijke login" 'name="auth[username]" value="sso.jan"' "$r"
has "voor de gekozen database" 'name="auth[db]" value="jan_wiki"' "$r"
has "formulier mag alleen daarheen" "form-action https://test.local;" "$r"
has "niet bewaard door de browser" "Cache-Control: no-store" "$r"
has "zonder kenmerk geweigerd" "verlopen" "$(raw "db=jan_wiki")"
has "kenmerk van een ander account geweigerd" "verlopen" "$(raw "key=$(key user janine)")"
has "knop draagt het kenmerk ook in het adres" "adminer.raw?key=" "$(page user jan "")"
r=$(cd / && runuser -u dapg -- env -i PATH=/usr/bin:/bin USER=jan USERNAME=jan SESSION_ID=s1 QUERY_STRING="key=$(key user jan)&db=jan_wiki" REQUEST_METHOD=GET $P/user/adminer.raw 2>&1)
has "werkt ook zonder formuliergegevens" 'name="auth[username]" value="sso.jan"' "$r"
spw3=$(grep -o 'name="auth\[password\]" value="[A-Za-z0-9]*"' <<< "$r" | grep -oE '[A-Za-z0-9]{32}')

# Adminer zelf, met PHP als de gebruiker webapps, zoals de webapps van CustomBuild.
(cd / && runuser -u webapps -- php -d session.save_path=/var/www/tmp -d upload_tmp_dir=/var/www/tmp -d display_errors=0 \
	-d log_errors=1 -d error_log=/var/www/tmp/php-fouten.log -S 127.0.0.1:8099 -t /var/www/html > /dev/null 2>&1 &)
for _ in $(seq 50); do curl -s -o /dev/null http://127.0.0.1:8099/ && break; sleep 0.2; done
A=http://127.0.0.1:8099/dapg-adminer/; c=/root/adminer.jar; rm -f $c
web() { curl -s -i -c $c -b $c "$@" 2>&1; }
has "loginpagina verwijst naar DirectAdmin" "Open Adminer vanuit DirectAdmin" "$(web "$A")"
r=$(web --data-urlencode 'auth[driver]=pgsql' --data-urlencode 'auth[server]=' --data-urlencode 'auth[username]=sso.jan' --data-urlencode "auth[password]=$spw3" --data-urlencode 'auth[db]=jan_wiki' "$A")
loc=$(grep -i '^location:' <<< "$r" | tr -d '\r' | sed 's/^[^:]*: *//')
has "inloggen met de knop lukt" "username=sso.jan" "$loc"
case $loc in http*) ;; /*) loc=http://127.0.0.1:8099$loc;; *) loc=$A${loc#./};; esac
r=$(web "$loc"); has "database open in Adminer" "jan_wiki" "$r"; no "geen PHP-fouten" "Fatal error" "$r"
r=$(web "${A}?pgsql=&username=sso.jan")
has "eigen databases in de lijst" "jan_shop" "$r"; no "geen databases van anderen" "janine_crm" "$r"; no "postgres niet in de lijst" ">postgres<" "$r"
q="${A}?pgsql=&username=sso.jan&db=jan_shop&ns=public&sql="; tok=$(web "$q" | grep -oE "name=.token. value=.[^'\"]+" | head -1 | sed -E "s/.*value=.//")
has "SQL draait als eigenaar van de database" "own.jan_shop" "$(web "$q" --data-urlencode "query=select current_user" --data-urlencode "token=$tok")"
has "SQLite geweigerd (bestanden op de server)" "403" "$(curl -s -i "${A}?sqlite=&username=x&db=/etc/passwd" | head -1)"
has "MySQL geweigerd (andere servers)" "403" "$(curl -s -i "${A}?server=127.0.0.1&username=root" | head -1)"
r=$(curl -s -i -c /root/b.jar -b /root/b.jar --data-urlencode 'auth[driver]=pgsql' --data-urlencode 'auth[username]=jan_web' --data-urlencode "auth[password]=$PW1" --data-urlencode 'auth[db]=jan_shop' "$A")
no "gewone gebruiker kan hier niet in" "username=jan_web" "$r"; has "en ziet de uitleg" "Open Adminer vanuit DirectAdmin" "$r"
r=$(curl -s -i -c /root/b.jar -b /root/b.jar --data-urlencode 'auth[driver]=pgsql' --data-urlencode 'auth[server]=10.0.0.1:5432' --data-urlencode 'auth[username]=sso.jan' --data-urlencode "auth[password]=$spw3" --data-urlencode 'auth[db]=jan_wiki' "$A")
has "eigen server opgeven helpt niet" "pgsql=&username=sso.jan" "$r"
no "geen PHP-fouten in Adminer" "Fatal" "$(cat /var/www/tmp/php-fouten.log 2>/dev/null)"
sql sso.jan "$spw3" jan_shop 'reset role; create table van_adminer(i int)' >/dev/null

section "gebeurtenissen in DirectAdmin"
sed -i 's/^postgresql=.*/postgresql=7/' $DA/data/users/jan/user.conf; hook user_modify_post username=jan; t "pakketwijziging" "7" "$(sed -n 's/^limit=//p' /var/lib/dapg/accounts/jan)"
hook user_suspend_post username=jan; has "geblokkeerd: geen inlog" "not permitted to log in" "$(sql jan_web $PW1 jan_shop 'select 1')"
has "geblokkeerd: ook Adminer niet" "not permitted to log in" "$(sql sso.jan "$spw3" jan_shop 'select 1')"
has "geblokkeerd: geen nieuwe login" "geblokkeerd" "$(sso jan)"
has "geblokkeerd: pagina" "geblokkeerd" "$(page user jan "")"
hook user_activate_post username=jan; t "gedeblokkeerd: werkt weer" "1" "$(sql jan_web $PW1 jan_shop 'select 1')"
adm -c "alter role \"sso.jan\" valid until '2000-01-01'" >/dev/null; dapg maintain >/dev/null 2>&1
t  "verlopen Adminer-login opgeruimd" "0" "$(adm -c "select count(*) from pg_roles where rolname = 'sso.jan'")"
t  "wat die login maakte, hoort nu bij de database" "own.jan_shop" "$(sql jan_web $PW1 jan_shop "select tableowner from pg_tables where tablename = 'van_adminer'")"
t  "geen melding voor de beheerder" "" "$(cat /var/lib/dapg/alerts 2>/dev/null)"
backup() { # account map-met-bestand
	local d=/home/tmp/admin.$$; mkdir -p "$d/$1/backup" "$2"; cp $DA/data/users/$1/user.conf "$d/$1/backup/"; chown -R "$1:" "$d/$1"
	hook user_backup_compress_pre username=$1 reseller=admin file="$2/user.admin.$1.tar.gz"
	tar -C "$d/$1" -czf "$2/user.admin.$1.tar.gz" backup; rm -rf "/home/tmp/admin.$$"; }
sql jan_web $PW1 jan_shop "create table los2 as select 'mét accent, \\ en '';' as v" >/dev/null
sql jan_web $PW1 jan_shop "create table geheim(i int); insert into geheim values (5); alter table geheim enable row level security; alter table geheim force row level security" >/dev/null
backup jan /home/admin/admin_backups
r=$(tar tzf /home/admin/admin_backups/user.admin.jan.tar.gz); has "databases zitten in de back-up" "backup/postgresql/jan_shop.dump" "$r"
no "geen mapnaam met een punt (zou een domein worden)" "x" "$(tar tzf /home/admin/admin_backups/user.admin.jan.tar.gz | grep -E '^backup/[^/]*\.[^/]*/' | sed 's/.*/x/')"
t  "geen meldingen voor de beheerder" "" "$(cat /var/lib/dapg/alerts 2>/dev/null)"
# Herstel over een bestaand account: wat er is, blijft.
sql jan_web $PW1 jan_shop "drop table items; create table na_backup(i int)" >/dev/null
for h in user_restore_post_pre_cleanup user_restore_post; do hook $h username=jan reseller=admin filename=/home/admin/admin_backups/user.admin.jan.tar.gz success=1; done
t  "herstel overschrijft een bestaande database niet" "0|1" "$(sql jan_web $PW1 jan_shop "select (select count(*) from pg_tables where tablename='items'), (select count(*) from pg_tables where tablename='na_backup')")"
has "beheerder krijgt uitleg" "is niet overschreven" "$(cat /var/lib/dapg/alerts)"; dapg alerts-clear
f=$(ls /home/jan/pgsql_backups | grep '^jan_shop-uit-backup'); t "versie uit de back-up staat één keer klaar" 1 "$(grep -c . <<< "$f")"
has "en is te importeren" "klaar|Import voltooid" "$(job jan import jan_shop "$f" yes)"
t  "daarna is de oude inhoud terug" "2|0" "$(sql jan_web $PW1 jan_shop "select (select count(*) from items), (select count(*) from pg_tables where tablename='na_backup')")"
# Werkmap die niet van DirectAdmin is: daar komt niets in.
w=/home/tmp/vreemd.$$; mkdir -p $w/jan/backup; cp $DA/data/users/jan/user.conf $w/jan/backup/; chown -R janine: $w; chmod -R 777 $w
hook user_backup_compress_pre username=jan file=/home/admin/leeg/user.admin.jan.tar.gz
t  "werkmap van een andere klant wordt niet gebruikt" "" "$(ls $w/jan/backup/postgresql 2>/dev/null)"
has "en dat wordt gemeld" "werkmap van DirectAdmin is niet gevonden" "$(cat /var/lib/dapg/alerts)"; dapg alerts-clear; rm -rf "$w"
# Volledig verwijderen en terugzetten.
sso jan >/dev/null
hook user_destroy_post username=jan; rm -rf $DA/data/users/jan
t  "account weg: Adminer-login ook" "0" "$(adm -c "select count(*) from pg_roles where rolname = 'sso.jan'")"
t  "verwijderd account laat niets achter" "0" "$(cd / && runuser -u postgres -- "$(bin)/psql" -X -qAt -p "$(port)" -c "select (select count(*) from pg_database where datname like 'jan\_%') + (select count(*) from pg_roles where rolname ~ '^((acct|own)\.)?jan(_|$)')")"
t  "database van janine staat er nog" "1" "$(sql janine_crm $PW2 janine_crm 'select 1')"
has "eigen hook van de beheerder liep ook" "eigen hook jan" "$(cat /root/eigen-hooks.log)"
mkdir -p $DA/data/users/jan; printf 'username=jan\nsuspended=no\npostgresql=7\n' > $DA/data/users/jan/user.conf; hook user_create_post username=jan
hook user_restore_post username=jan reseller=admin filename=/home/admin/admin_backups/user.admin.jan.tar.gz success=1
t  "na herstel werkt het oude wachtwoord" "own.jan_shop|2" "$(sql jan_web $PW1 jan_shop 'select current_user, count(*) from items')"
t  "bijzondere tekens ongeschonden" "mét accent, \\ en ';" "$(sql jan_web $PW1 jan_shop 'select v from los2')"
t  "tweede database en gebruiker terug" "own.jan_wiki" "$(sql jan_wiki "$pw" jan_wiki 'select current_user')"
t  "schijfgebruik voor DirectAdmin" "ja" "$(hook other_disk_usage username=jan | grep -qE '^other_quota=[1-9][0-9]+$' && echo ja)"
t  "rij achter row level security zit in de back-up" 5 "$(adm -d jan_shop -c 'select i from geheim')"
printf 'kapot' > /home/admin/admin_backups/kapot.tar.gz; hook user_restore_post username=jan filename=/home/admin/admin_backups/kapot.tar.gz success=1
has "onleesbare back-up wordt gemeld" "niet te lezen" "$(cat /var/lib/dapg/alerts)"; dapg alerts-clear
mkdir -p /root/y/backup; echo x > /root/y/backup/user.conf; tar -C /root/y -czf /home/admin/admin_backups/zonder.tar.gz backup; hook user_restore_post username=jan filename=/home/admin/admin_backups/zonder.tar.gz success=1
t  "back-up zonder PostgreSQL geeft geen melding" "" "$(cat /var/lib/dapg/alerts 2>/dev/null)"
# Een back-up van een ander account mag niets raken.
mkdir -p /root/x/backup/postgresql; printf 'format\t1\nuser\tjanine_crm\tSCRAM-SHA-256$4096:YWFh$YmJi:Y2Nj\ndb\tjanine_crm\n' > /root/x/backup/postgresql/manifest; echo x > /root/x/backup/postgresql/janine_crm.dump
tar -C /root/x -czf /home/admin/admin_backups/user.admin.vreemd.tar.gz backup
hook user_restore_post username=jan filename=/home/admin/admin_backups/user.admin.vreemd.tar.gz success=1
t  "herstel raakt geen ander account" "1" "$(sql janine_crm $PW2 janine_crm 'select 1')"
has "en de beheerder krijgt een melding" "gaf fouten" "$(cat /var/lib/dapg/alerts)"; dapg alerts-clear
systemctl stop "$(sed -n 's/^SERVICE=//p' /var/lib/dapg/server.state)"
t  "hook stoort DirectAdmin niet als PostgreSQL stilstaat" 0 "$(hook user_destroy_post username=piet; echo $?)"
has "pagina meldt dat netjes" "niet bereikbaar" "$(page user jan "")"
dapg alerts-clear; hook user_backup_compress_pre username=jan file=/home/admin/admin_backups/user.admin.jan.tar.gz
has "back-up zonder databases wordt gemeld" "ontbreken de databases" "$(cat /var/lib/dapg/alerts)"
systemctl start "$(sed -n 's/^SERVICE=//p' /var/lib/dapg/server.state)"; rm -f /var/lib/dapg/pending; dapg alerts-clear

section "accountnaam opnieuw in gebruik"
newacc() { useradd -m "$1" 2>/dev/null; mkdir -p "$DA/data/users/$1"; printf 'username=%s\nsuspended=no\npostgresql=2\n' "$1" > "$DA/data/users/$1/user.conf"; hook user_create_post username="$1"; }
delacc() { rm -rf "${DA:?}/data/users/${1:?}"; userdel -r "$1" 2>/dev/null; }
hasdb() { adm -c "select count(*) from pg_database where datname = '$1'"; }
newacc kees; dapg db-create kees kees_a; svc=$(sed -n 's/^SERVICE=//p' /var/lib/dapg/server.state)
systemctl stop "$svc"; hook user_destroy_post username=kees; delacc kees; newacc kees; systemctl start "$svc"; sleep 2
t  "opruimen mislukt: nieuwe klant ziet oude database niet" 0 "$(page user kees "" | grep -c kees_a)"
has "maar een duidelijke melding" "nog niet vrijgegeven" "$(page user kees "")"
dapg maintain >/dev/null; t "onderhoud ruimt alsnog op" 0 "$(hasdb kees_a)"
t  "en geeft het account vrij" 0 "$(rc x dapg db-create kees kees_nieuw)"; dapg alerts-clear
echo $PW1 | dapg user-create kees kees_u; dapg grant kees kees_u kees_nieuw; delacc kees; dapg accounts-sync >/dev/null
has "account buiten de plugin om verdwenen: melding" "account kees bestaat niet meer" "$(cat /var/lib/dapg/alerts)"
newacc kees; has "zelfde naam opnieuw: dicht" "nog niet vrijgegeven" "$(dapg db-create kees kees_x 2>&1)"
t  "bestaande databases draaien door" 1 "$(sql kees_u $PW1 kees_nieuw 'select 1')"
t  "beheerder ruimt op" 0 "$(rc x dapg account-purge kees)"; t "alles is weg" 0 "$(hasdb kees_nieuw)"
t  "account is bruikbaar" 0 "$(rc x dapg db-create kees kees_x)"; hook user_destroy_post username=kees; delacc kees
has "account in gebruik is niet te wissen" "in gebruik" "$(dapg account-purge jan 2>&1)"; dapg alerts-clear

section "CustomBuild"
r=$(da build postgresql 2>&1); t "da build postgresql: exitcode" 0 "$?"; has "uitkomst staat onderaan" "Klaar: PostgreSQL" "$(tail -2 <<< "$r")"
r=$(da build pgvector 2>&1); has "da build pgvector" "Klaar: PostgreSQL" "$(tail -2 <<< "$r")"
has "da build show_updates: bij" "pgvector zijn bijgewerkt" "$(da build show_updates 2>&1 | tail -8)"
# Oudere pakketten neerzetten en echt laten bijwerken. Een pgvector-pakket eist
# soms de PostgreSQL waartegen het gebouwd is. Daarom: liefst allebei ouder, en
# anders alleen pgvector.
m=$(sed -n 's/^MAJOR=//p' /var/lib/dapg/server.state); sv=$(sed -n 's/^SERVICE=//p' /var/lib/dapg/server.state)
adm() { (cd / && runuser -u postgres -- "$(bin)/psql" -X -qAt -p "$(port)" "$@" 2>&1); }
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
has "beheerpagina meldt de update" "Er is een update: PostgreSQL $now, pgvector $nowvec" "$(page admin admin "" | tail -c 5000)"
da build postgresql >/root/update.log 2>&1; t "da build postgresql werkt alles bij ($was naar $now)" "$now" "$(srv)"
t  "pgvector in bestaande database bijgewerkt" "$nowvec" "$(adm -d oudvec -c "select extversion from pg_extension where extname='vector'")"; adm -c 'drop database oudvec'
has "daarna is alles bij" "pgvector zijn bijgewerkt" "$(da build show_updates 2>&1 | tail -8)"
r=$(da build postgresql_upgrade 2>&1); t "upgrade zonder hogere versie stopt met fout" 1 "$?"; has "met uitleg" "kies eerst een hogere versie" "$r"
no "lijst voor de CustomBuild-pagina blijft schoon" "dapg" "$(da build dump_versions 2>&1)"
(flock 5; sleep 4) 5> /run/lock/dapg-server.lock & sleep 0.5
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
install -o jan -g jan -m 0600 "$dir/jan_shop.dump" /home/jan/pgsql_backups/terug.dump
has "export is via de klantpagina te importeren" "klaar|" "$(job jan import jan_shop terug.dump yes)"
t  "met de gegevens van vlak voor het verwijderen" bewaard "$(sql jan_web $PW1 jan_shop 'select v from laatste')"

echo; echo "RESULTAAT: $ok goed, $bad fout"; [ $bad -eq 0 ]
