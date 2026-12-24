#!/bin/bash
# Testreeks voor bewaking en beheer: PHP, meldingen, schijf, limieten, back-up,
# hernoemen, geheugen. Gebruik: tests/all.sh (deel b)
. /root/hulp.sh

basis
if [ -f /etc/yum.repos.d/dapg.repo ]; then dnf -y -q install php-pgsql >/dev/null 2>&1; else DEBIAN_FRONTEND=noninteractive apt-get -y -qq install php-pgsql >/dev/null 2>&1; fi

section "PHP-controle"
t  "dagelijkse controle: in orde" ok "$(dapg maintain >/dev/null 2>&1; st PHP_STATUS)"; t "zonder melding" "" "$(alerts)"
has "php-check: verbinding werkt" "verbinding met 127.0.0.1:$(port): werkt" "$(dapg php-check 2>&1)"
oc=$DA/custombuild/options.conf; cp $oc /root/options.conf
mkdir -p /usr/local/php74/bin /usr/local/php84/bin; printf '#!/bin/bash\n[ "$1" = -m ] && echo Core\n' | tee /usr/local/php74/bin/php > /usr/local/php84/bin/php; chmod 755 /usr/local/php[78]4/bin/php
r=$(dapg php-check 2>&1); has "PHP die niet meer in CustomBuild staat, telt niet mee" "PHP 7.4 (/usr/local/php74): staat niet meer in CustomBuild" "$r"
has "dus valt er niets te bouwen" "al aanwezig" "$(dapg php-extensions 2>&1)"
sed -i '/^php2_release=/d' $oc; echo php2_release=8.4 >> $oc; dapg maintain >/dev/null 2>&1
has "nieuwe PHP-versie zonder extensies: melding" "ontbreekt in: php84." "$(alerts)"
t  "en de toestand klopt" ontbreekt "$(st PHP_STATUS)"; has "beheerpagina ook" "ontbreekt in een PHP-versie" "$(page admin admin "")"; has "met knop om te bouwen" "PHP-koppeling bouwen" "$(page admin admin "")"
cp /root/options.conf $oc; rm -rf /usr/local/php74 /usr/local/php84; dapg alerts-clear
# PHP-FPM die al draaide voordat de extensies er waren (hier: PHP zonder php.ini).
fpm() { printf '[Service]\nExecStart=%s %s -r "sleep(9999);"\n' "$(readlink -f /usr/bin/php)" "$1" > /etc/systemd/system/php-fpm83.service; systemctl daemon-reload; systemctl restart php-fpm83; sleep 1; }
fpm -n; dapg maintain >/dev/null 2>&1; has "PHP-FPM zonder de extensies: melding" "systemctl restart php-fpm83" "$(alerts)"
has "php-check meldt het ook" "php-fpm83 draait nog zonder de extensies" "$(dapg php-check 2>&1)"; t "toestand" herstart "$(st PHP_STATUS)"
fpm ""; dapg alerts-clear; dapg maintain >/dev/null 2>&1; t "na een herstart van PHP-FPM weer in orde" "ok|" "$(st PHP_STATUS)|$(alerts)"
systemctl stop php-fpm83; rm -f /etc/systemd/system/php-fpm83.service; systemctl daemon-reload

section "meldingen en schijfruimte"
t  "klant kan geen beheeractie tegenhouden" "" "$(for l in /var/lib/dapg/locks/* /run/lock/dapg-*; do [ -e "$l" ] && runuser -u jan -- flock -n "$l" true 2>/dev/null && echo "$l"; done)"
t  "en die sloten zijn er wel" yes "$([ -e /var/lib/dapg/locks/server ] && echo yes)"
t  "onderdelen actief" "active active active active active" "$(systemctl is-active dapg-worker.path dapg-notify.path dapg-maintenance.timer dapg-watch.timer dapg-backup.timer | paste -sd' ')"
systemctl stop dapg-watch.timer        # hier bepalen wij wanneer er gekeken wordt
mkdir -p /etc/systemd/system/dapg-notify.service.d; printf '[Service]\nExecStartPre=\nExecStartPre=/bin/sleep 1\n' > /etc/systemd/system/dapg-notify.service.d/test.conf; systemctl daemon-reload
systemctl stop dapg-notify.service; rm -f /var/lib/dapg/notif* /var/lib/dapg/watch /root/taskq.log; dapg alerts-clear
sent() { /usr/local/bin/php -n -r 'echo rawurldecode((string)@file_get_contents("/root/taskq.log"));'; }
dapg watch; t "ruimte genoeg: geen melding" "" "$(alerts)"
echo "92 20000" > /root/df; dapg watch; r=$(alerts)
has "schijf bijna vol: melding" "bijna vol: 92% gebruikt, nog 20 GB vrij" "$r"; has "met de grootste accounts" "Grootste accounts: jan" "$r"
dapg watch; t "niet elk kwartier opnieuw" 1 "$(alerts | grep -c .)"
t  "melding is als bericht verstuurd" 0 "$(rc x until_true '[ -s /root/taskq.log ]')"
t  "in de vorm die DirectAdmin verwacht" 1 "$(grep -cE '^taskq --run action=notify&value=admin&subject=(%[0-9a-f]{2})+&message=(%[0-9a-f]{2})+$' /root/taskq.log)"
has "met de tekst van de melding" "bijna vol: 92% gebruikt" "$(sent)"; has "en de naam van de server" "PostgreSQL op test.local" "$(sent)"
echo "88 30000" > /root/df; dapg watch; t "net eronder is nog niet in orde" vol "$(wv DISK)"
echo "80 40000" > /root/df; dapg watch; t "daarna wel" ok "$(wv DISK)"
dapg alerts-clear; rm -f /root/taskq.log; echo "92 20000" > /root/df; dapg watch; has "opnieuw vol: weer op de pagina" "bijna vol" "$(alerts)"
t  "maar niet twee keer dezelfde mail in een week" "" "$(ls /var/lib/dapg/notify 2>/dev/null)"
touch /root/taskq-kapot; echo "99 500" > /root/df; dapg watch; has "bijna geen ruimte meer: dringende melding" "dan stopt PostgreSQL voor alle klanten" "$(alerts)"
t  "bericht niet aangenomen: het blijft bewaard" 0 "$(rc x until_true '[ -s /var/lib/dapg/notify.wacht ] && [ ! -e /var/lib/dapg/notify ]')"
rm -f /root/taskq-kapot; dapg maintain >/dev/null 2>&1; rc x until_true '[ -s /root/taskq.log ]' >/dev/null; has "en gaat later alsnog" "zo goed als vol" "$(sent)"
has "beheerpagina toont de schijf" "99% gebruikt, 500 MB vrij; zo goed als vol" "$(page admin admin "")"; has "dapg status ook" "Schijf     : 99% gebruikt" "$(dapg status)"
echo "40 60000" > /root/df; dapg watch; dapg alerts-clear; rm -f /root/taskq.log
has "testbericht vanaf de beheerpagina" "testbericht is verstuurd" "$(page admin admin "" "key=$(key admin admin)&do=notify")"; has "komt aan" "testbericht" "$(sent)"
dapg set NOTIFY no >/dev/null; echo "95 9000" > /root/df; dapg watch; has "berichten uit: wel op de pagina" "95% gebruikt" "$(alerts)"; t "maar geen bericht" "" "$(ls /var/lib/dapg/notify 2>/dev/null)"
dapg set NOTIFY yes >/dev/null; echo "40 60000" > /root/df; dapg watch; dapg alerts-clear

section "schijfruimte per pakket"
newacc lies 5 20; dapg db-create lies lies_a; echo $PW1 | dapg user-create lies lies_web; dapg grant lies lies_web lies_a
t  "limiet uit het pakket" 20 "$(sed -n 's/^size=//p' /var/lib/dapg/accounts/lies)"
has "klantpagina toont het gebruik" "van 20 MB" "$(page user lies "")"
sql lies_web $PW1 lies_a "create table vol as select i, md5(i::text) || md5((i + 1)::text) as v from generate_series(1, 200000) i" >/dev/null
has "vol: geen nieuwe database" "limiet van 20 MB schijfruimte voor PostgreSQL is bereikt" "$(dapg db-create lies lies_b 2>&1)"
has "vol: geen import" "limiet van 20 MB" "$(dapg job-submit lies import lies_a x.sql 2>&1)"
t  "maar de website werkt door" 200001 "$(sql lies_web $PW1 lies_a "insert into vol values (0, 'nieuw'); select count(*) from vol")"
r=$(page user lies ""); has "klantpagina legt het uit" "Uw websites blijven werken" "$r"; no "en biedt geen nieuwe database aan" 'value="create"' "$r"; no "geen PHP-fouten" "Er ging iets mis" "$r"
has "databasepagina: importeren kan niet" "Importeren kan niet zolang" "$(page user lies "db=lies_a")"
has "export kan nog wel" "klaar|" "$(job lies export lies_a)"
dapg watch; has "beheerder krijgt een melding" "account lies zit aan de PostgreSQL-limiet van 20 MB" "$(alerts)"
dapg alerts-clear; dapg watch; t "één keer, niet elk kwartier" "" "$(alerts)"
has "beheerpagina toont wie erover is" "20 MB, <strong>bereikt</strong>" "$(page admin admin "")"
sed -i 's/^postgresql_size=.*/postgresql_size=unlimited/' $DA/data/users/lies/user.conf; hook user_modify_post username=lies
t  "groter pakket: kan weer" 0 "$(rc x dapg db-create lies lies_b)"; dapg watch; t "en van de lijst" "" "$(cat /var/lib/dapg/over 2>/dev/null)"
dapg set DEFAULT_SIZE 1 >/dev/null; has "standaard voor pakketten zonder waarde" "limiet van 1 MB" "$(dapg db-create janine janine_b 2>&1)"; dapg set DEFAULT_SIZE unlimited >/dev/null
t  "onzin als limiet geweigerd" 1 "$(rc x dapg set DEFAULT_SIZE veel)"; dapg alerts-clear

section "serverback-up"
B=/var/lib/dapg-backup; bs() { sed -n "s/^$1=//p" /var/lib/dapg/backup 2>/dev/null; }; last() { ls $B | grep -E '^20' | tail -1; }
systemctl start dapg-backup.service; t "staat standaard uit" "0|" "$?|$(ls -d $B 2>/dev/null)"; has "status zegt dat ook" "serverback-up staat uit" "$(dapg status)"
dapg set BACKUP yes >/dev/null; systemctl start dapg-backup.service; t "aan: de nachtelijke taak maakt er een" "volledig" "$(bs RESULT)"
n=$(last); t "alleen voor root" "700|root|700" "$(stat -c '%a|%U' $B)|$(stat -c %a "$B/$n")"
t  "elk account met zijn databases" "PGDMP PGDMP" "$(head -c 5 "$B/$n/jan/postgresql/jan_shop.dump") $(head -c 5 "$B/$n/janine/postgresql/janine_crm.dump")"
has "overzicht" "$n  volledig" "$(dapg backup-list)"; has "overzicht per account" "$n" "$(dapg backup-list lies)"; has "beheerpagina" "Laatste back-up: $(bs LAST), volledig" "$(page admin admin "")"
t  "geen melding" "" "$(alerts)"
dapg user-drop lies lies_web; dapg db-drop lies lies_a;
t  "database en gebruiker kwijt" 0 "$(hasdb lies_a)"; r=$(dapg backup-restore lies 2>&1); has "terugzetten uit de nieuwste back-up" "lies: teruggezet" "$r"
t  "met gegevens en het oude wachtwoord" "own.lies_a|200001" "$(sql lies_web $PW1 lies_a 'select current_user, count(*) from vol')"
has "wat er nog was, is niet overschreven" "lies_b bestond al en is niet overschreven" "$r"; has "maar staat klaar voor de klant" "lies_b-uit-backup" "$(ls /home/lies/pgsql_backups)"
# Tijdens een back-up mag PostgreSQL niet opnieuw starten.
mv "$B/$n" "$B/2020-01-01_021500"; mkdir -p "$B/2020-01-02_021500" "$B/van-de-beheerder"; echo RESULT=onvolledig > "$B/2020-01-02_021500/status"
(cd / && runuser -u postgres -- "$(bin)/psql" -X -q -p "$(port)" -d lies_a -c "begin; lock table vol in access exclusive mode; select pg_sleep(60)") >/dev/null 2>&1 &
sleep 1; dapg backup > /root/b1.log 2>&1 & b=$!
until_true 'ls -d /var/lib/dapg-backup/.bezig-*/lies >/dev/null 2>&1'
has "herstarten tijdens een back-up geweigerd" "er loopt nu een serverback-up" "$(dapg apply 2>&1)"; has "tweede back-up ook" "er loopt al een serverback-up" "$(dapg backup 2>&1)"
adm -c "select pg_terminate_backend(pid) from pg_stat_activity where query like '%pg_sleep(60)%' and pid <> pg_backend_pid()" >/dev/null
wait $b; t "de back-up zelf gaat gewoon door" "0|volledig" "$?|$(bs RESULT)"; n=$(last)
t  "oude back-ups opgeruimd, de rest niet aangeraakt" "$n van-de-beheerder" "$(ls $B | paste -sd' ')"
# Te weinig ruimte: niets vullen, wel melden, en de laatste goede bewaren.
mv "$B/$n" "$B/2020-01-01_021500"; echo "60 2049" > /root/df
dapg backup >/dev/null 2>&1; t "te weinig ruimte: niet volledig" "1|onvolledig" "$?|$(bs RESULT)"; n=$(last)
t  "alleen de grote ontbreekt" "lies" "$(sed -n 's/^FAILED=//p' "$B/$n/status")"; t "geen halve dump" "" "$(ls "$B/$n/lies/postgresql/lies_a.dump" 2>/dev/null)"
has "reden in het logboek" "serverback-up lies: FOUT: back-up van lies_a mislukt" "$(cat /var/log/dapg/dapg.log)"; has "met melding" "niet volledig; er ontbreekt iets van: lies" "$(alerts)"; t "laatste volledige blijft, ook al is die oud" "$B/2020-01-01_021500" "$(ls -d $B/2020-01-01_021500)"
r=$(dapg backup-restore lies "$n" 2>&1); has "onvolledige back-up terugzetten: wat ontbreekt, wordt genoemd" "$n" "$(dapg backup-list | grep 'mist iets van: lies')"
echo "40 60000" > /root/df; dapg alerts-clear
# Een map die niet deugt.
mkdir -p /home/jan/back; chown jan: /home/jan/back; dapg set BACKUP_DIR /home/jan/back >/dev/null; has "map van een klant geweigerd" "niet alleen root schrijven" "$(dapg backup 2>&1)"; rmdir /home/jan/back
mkdir -p /srv/vol; touch /srv/vol/iets; dapg set BACKUP_DIR /srv/vol >/dev/null; has "map met andere bestanden geweigerd" "staan al andere bestanden" "$(dapg backup 2>&1)"
rm /srv/vol/iets; t "lege map mag" 0 "$(rc x dapg backup)"; find /srv/vol -mindepth 1 -delete; has "schijf niet gekoppeld: niet ongemerkt op /" "is de schijf gekoppeld" "$(dapg backup 2>&1)"
t  "en er is niets geschreven" "" "$(ls -A /srv/vol)"; for x in 'x' '/x' '/a/../b' '/a b/c'; do t "ongeldige map geweigerd: $x" 1 "$(rc x dapg set BACKUP_DIR "$x")"; done
dapg set BACKUP_DIR $B >/dev/null; t "vanaf de beheerpagina" "klaar|volledig" "$(page admin admin "" "key=$(key admin admin)&do=task&task=backup" >/dev/null; waittask)|$(bs RESULT)"
sed -i "s/^LAST_OK=.*/LAST_OK=2020-01-01 02:15/" /var/lib/dapg/backup; dapg alerts-clear; dapg maintain >/dev/null 2>&1; has "al dagen geen volledige back-up: melding" "meer dan drie dagen geen volledige serverback-up" "$(alerts)"
dapg set BACKUP no >/dev/null; hook user_destroy_post username=lies; delacc lies; dapg alerts-clear

section "account hernoemen"
newacc otto 5; dapg db-create otto otto_shop; dapg db-create otto otto_leeg; echo $PW1 | dapg user-create otto otto_web; echo $PW2 | dapg user-create otto otto_los; dapg grant otto otto_web otto_shop
sql otto_web $PW1 otto_shop "create table t as select 42 as i" >/dev/null; sso otto >/dev/null
has "account bestaat nog: geweigerd" "bestaat nog in DirectAdmin" "$(newacc otto2; dapg account-rename otto otto2 2>&1)"; delacc otto2; dapg account-purge otto2 >/dev/null 2>&1; rm -f /var/lib/dapg/accounts/otto2
usermod -l otto2 -d /home/otto2 -m otto; mv $DA/data/users/otto $DA/data/users/otto2; sed -i 's/^username=.*/username=otto2/' $DA/data/users/otto2/user.conf      # change_username.sh
t  "de website werkt nog op de oude naam" 42 "$(sql otto_web $PW1 otto_shop 'select i from t')"
dapg accounts-sync >/dev/null; has "beheerder krijgt de opdracht" "dapg account-rename otto otto2" "$(alerts)"; dapg alerts-clear
has "ander account geweigerd" "ander systeemnummer" "$(dapg account-rename otto janine 2>&1)"
dapg db-create otto2 otto2_nieuw; has "nieuwe naam heeft al databases: geweigerd" "heeft zelf al" "$(dapg account-rename otto otto2 2>&1)"; dapg db-drop otto2 otto2_nieuw
r=$(dapg account-rename otto otto2 2>&1); t "hernoemen lukt" 0 $?; has "met overzicht" "otto_shop -> otto2_shop" "$r"; has "en wat er in de website moet" "DB_DATABASE" "$r"
t  "zelfde wachtwoord, juiste eigenaar, zelfde gegevens" "own.otto2_shop|42" "$(sql otto2_web $PW1 otto2_shop 'select current_user, i from t')"
t  "gebruiker zonder database ook" 1 "$(adm -c "select count(*) from pg_roles where rolname = 'otto2_los'")"
t  "van de oude naam is niets over" 0 "$(adm -c "select (select count(*) from pg_database where datname like 'otto\_%') + (select count(*) from pg_roles where rolname ~ '^((acct|own|sso)\.)?otto(_|\$)')")"
r=$(page user otto2 ""); has "klantpagina werkt" "otto2_leeg" "$r"; t "nieuwe database kan" 0 "$(rc x dapg db-create otto2 otto2_c)"; t "oude aantekening weg" "" "$(ls /var/lib/dapg/accounts/otto 2>/dev/null)"
dapg accounts-sync >/dev/null; t "geen meldingen meer" "" "$(alerts)"
# Te lange naam: er mag niets half hernoemd zijn.
x=otto2_$(printf 'a%.0s' {1..41}); dapg db-create otto2 "$x"; y=ottonaamlang1234; usermod -l $y otto2; mv $DA/data/users/otto2 $DA/data/users/$y; sed -i "s/^username=.*/username=$y/" $DA/data/users/$y/user.conf
has "te lange naam geweigerd" "te lang of ongeldig" "$(dapg account-rename otto2 $y 2>&1)"; t "en alles werkt nog op de oude naam" 42 "$(sql otto2_web $PW1 otto2_shop 'select i from t')"
dapg db-drop otto2 "$x"; t "zonder die database lukt het" "0|42" "$(rc x dapg account-rename otto2 $y)|$(sql ${y}_web $PW1 ${y}_shop 'select i from t')"
hook user_destroy_post username=$y; delacc $y; rm -rf /home/otto2; dapg alerts-clear

section "geheugen"
mem() { adm -c 'show shared_buffers'; }; want=$(awk '/^MemTotal:/ { m = int(int($2 / 1024) * 10 / 100 / 64) * 64; print m < 128 ? 128 : (m > 8192 ? 8192 : m) }' /proc/meminfo)
t  "buffers naar de grootte van de server" "$want" "$(adm -c "select setting::bigint * 8 / 1024 from pg_settings where name = 'shared_buffers'")"
no "niets te herstarten" "Toepassen en herstarten" "$(page admin admin "")"
dapg set MEMORY_PERCENT 0 >/dev/null; has "gewijzigd: beheerpagina biedt herstart aan" "Toepassen en herstarten" "$(page admin admin "")"; has "status ook" "pas na: dapg apply" "$(dapg status)"
page admin admin "" "key=$(key admin admin)&do=task&task=apply" >/dev/null; t "toegepast: standaard van PostgreSQL" "klaar|128MB" "$(waittask)|$(mem)"
dapg set MEMORY_PERCENT 10 >/dev/null; dapg apply >/dev/null; no "en weer terug" "Toepassen en herstarten" "$(page admin admin "")"

section "nieuwe versie van de plugin"
cp $P/plugin.conf /root/plugin.conf; sed -i 's#^version_url=.*#version_url=file:///root/version.txt#' $P/plugin.conf
sed -n 's/^version=//p' $P/plugin.conf > /root/version.txt; dapg maintain >/dev/null 2>&1; t "zelfde versie: geen melding" "" "$(alerts)"
echo '<html>niet gevonden</html>' > /root/version.txt; dapg maintain >/dev/null 2>&1; t "onzin van de server: genegeerd" "" "$(alerts)"
echo 9.10.2 > /root/version.txt; dapg maintain >/dev/null 2>&1; has "nieuwere versie: melding" "versie 9.10.2 van de plugin PostgreSQL is uit" "$(alerts)"; has "en op de beheerpagina" "Versie 9.10.2 van deze plugin is uit" "$(page admin admin "")"
dapg alerts-clear; dapg maintain >/dev/null 2>&1; t "één keer per versie" "" "$(alerts)"; cat /root/plugin.conf > $P/plugin.conf; rm -f /var/lib/dapg/plugin
rm -rf /etc/systemd/system/dapg-notify.service.d; systemctl daemon-reload

echo; echo "RESULTAAT: $ok goed, $bad fout"; [ $bad -eq 0 ]
