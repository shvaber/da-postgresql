#!/bin/bash
# Testreeks voor klanten en DirectAdmin: databases, rechten, import, pagina's,
# Adminer, hooks en accountback-up. Gebruik: tests/all.sh (deel a)
. /root/hulp.sh

section "naast bestaande software"
if [ -s /root/oud-start ]; then
	t "bestaande PostgreSQL onaangeroerd" "van de beheerder" "$(old -d bestaand -c 'select v from t')"
	t "bestaande PostgreSQL niet herstart" "$(cat /root/oud-start)" "$(old -d postgres -c 'select pg_postmaster_start_time()')"
else t "zonder andere PostgreSQL de standaardpoort" 5432 "$(port)"; fi
t  "eigen CustomBuild-hook staat er nog" 'echo "eigen CustomBuild-hook"' "$(cat $DA/custombuild/custom/hooks/updates/post/eigen.sh)"
has "bestaand pakketveld intact" 'homedir=type=listbox&string=Schijf&default=/home' "$(cat $DA/data/admin/custom_package_items.conf)"
t  "pakketveld voor schijfruimte" 'postgresql_size=type=text&string=PostgreSQL schijfruimte (MB)&desc=Alle databases samen, of unlimited&default=unlimited' "$(grep '^postgresql_size=' $DA/data/admin/custom_package_items.conf)"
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
has "instellingen opslaan" "opgeslagen" "$(page admin admin "" "key=$(key admin admin)&do=settings&DEFAULT_LIMIT=3&DEFAULT_SIZE=unlimited&CONNECTIONS_PER_USER=15&CONNECTIONS_PER_ACCOUNT=40&DISK_WARN=90&MEMORY_PERCENT=10&BACKUP_DAYS=7&FOLLOW_DA_UPDATES=yes&ACCOUNT_BACKUP=yes&NOTIFY=yes")"
t  "instelling actief" "3" "$(sed -n 's/^DEFAULT_LIMIT=//p' /etc/dapg/dapg.conf)"
has "ongeldige instelling geweigerd" "ongeldige waarde" "$(page admin admin "" "key=$(key admin admin)&do=settings&DEFAULT_LIMIT=veel&CONNECTIONS_PER_USER=15" | tr 'O' 'o')"

section "Adminer"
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

echo; echo "RESULTAAT: $ok goed, $bad fout"; [ $bad -eq 0 ]
