# shellcheck shell=bash
# dapg - back-up, herstel, import en export.

# --------------------------------------------------- afgeschermd uitvoeren ----
# Inlezen van dumps gebeurt als een aparte gebruiker zonder enige rechten, met
# een tijdelijke database-inlog die alleen bij die ene database kan.
sandbox() {
	setpriv --reuid="$DAPG_IMPORT_USER" --regid="$DAPG_IMPORT_USER" --clear-groups \
		--no-new-privs --inh-caps=-all --bounding-set=-all -- "$@"
}

import_login_create() { # database eigenaarsrol -> zet IMP_ROLE en IMP_PW
	local v
	IMP_ROLE="imp.$(random_token 12)"; IMP_PW=$(random_token 32)
	v=$(make_verifier <<< "$IMP_PW") || return 1
	PW=$v broker postgres -v u="$IMP_ROLE" -v own="$2" -v db="$1" <<-'SQL'
	\getenv pw PW
	SELECT now() + interval '1 day' AS until \gset
	BEGIN;
	CREATE ROLE :"u" LOGIN CONNECTION LIMIT 3 PASSWORD :'pw' VALID UNTIL :'until';
	GRANT :"own" TO :"u";
	ALTER ROLE :"u" IN DATABASE :"db" SET role = :'own';
	COMMIT;
	SQL
}

import_login_drop() { # database eigenaarsrol
	broker "$1" -v u="$IMP_ROLE" -v own="$2" <<-'SQL'
	REASSIGN OWNED BY :"u" TO :"own";
	DROP OWNED BY :"u";
	SQL
	broker postgres -v u="$IMP_ROLE" <<< 'DROP ROLE IF EXISTS :"u";'
}

as_import() { # opdracht...
	PGPASSWORD=$IMP_PW PGHOST=/run/postgresql PGPORT=$(state PORT) PGUSER=$IMP_ROLE \
		HOME=/nonexistent sandbox "$@"
}

# Platte SQL via stdin. \restrict zet alle psql-opdrachten uit die buiten de
# database kunnen komen.
load_sql() { # database
	local key; key=$(random_token 40)
	{
		printf '\\restrict %s\n' "$key"
		# pg_dump zet zelf ook \restrict in het bestand; die regels eruit. Ook de
		# omschrijving van pgvector: die staat er al en mag alleen een superuser
		# wijzigen. Alleen direct onder het kopje van pg_dump en vóór alle data.
		LC_ALL=C awk 'NR <= 60 && /^\\restrict [A-Za-z0-9]+$/ { k = $2; next }
			k != "" && $0 == "\\unrestrict " k { next }
			/^COPY / { data = 1 }
			!data && /^-- Name: EXTENSION vector; Type: COMMENT;/ { kop = NR }
			kop && NR - kop <= 4 && /^COMMENT ON EXTENSION vector IS / { next }
			{ print }'
	} | as_import "$(state BIN_DIR)/psql" -X -q -v ON_ERROR_STOP=0 -d "$1" -o /dev/null
}

# Archief van pg_dump -Fc. pgvector zit al in de database, dus die slaan we over.
#
# Het archief wordt twee keer gelezen: eerst de inhoudsopgave, dan de inhoud. De
# leesopdracht staat achteraan, zodat een bestand van de klant met zijn rechten
# gelezen wordt en er geen kopie nodig is.
load_archive() { # database leesopdracht...; uitkomst 3 = bestand onleesbaar
	local db=$1 list rc st; shift
	list=$(mktemp "$DAPG_VAR/tmp/list.XXXXXX") || return 1
	"$@" | as_import "$(state BIN_DIR)/pg_restore" -l |
		grep -vE '^[0-9]+; [0-9]+ [0-9]+ (EXTENSION - vector|COMMENT - EXTENSION vector) ' > "$list"
	if [ "${PIPESTATUS[1]}" -ne 0 ]; then rm -f -- "${list:?}"; return 3; fi
	chown "$DAPG_IMPORT_USER" "$list"
	"$@" | as_import "$(state BIN_DIR)/pg_restore" --no-owner --no-acl -L "$list" -d "$db"
	st=("${PIPESTATUS[@]}"); rc=${st[1]}; [ "${st[0]}" -eq 0 ] || rc=3
	rm -f -- "${list:?}"
	return "$rc"
}

dump_db() { # database pg_dump-opties... (naar stdout)
	local db=$1; shift
	(cd / && runuser -u "$DAPG_USER" -- "${DUMP_PRE[@]}" "$(state BIN_DIR)/pg_dump" -h /run/postgresql -p "$(state PORT)" \
		-U "$DAPG_USER" --no-owner --no-acl "$@" -d "$db")
}

# ---------------------------------------------------- account in DA-back-up ----
# Zet alle databases en gebruikers van een account in map $2.
account_dump() { # account map
	local a=$1 dir=$2 x d rc=0 v dbs users grants
	install -d -m 0700 "$dir" || return 1
	dbs=$(list_dbs "$a") && users=$(list_users "$a") || { err "de lijst met databases van $a is niet te lezen"; return 1; }
	printf 'format\t1\nversion\t%s\n' "$(state MAJOR)" > "$dir/manifest"
	while IFS= read -r d; do
		[ -n "$d" ] || continue
		# shellcheck disable=SC2086
		if dump_limit "$dir" && dump_db "$d" -Fc ${DUMP_OPTIONS:-} > "$dir/$d.dump"; then
			printf 'db\t%s\n' "$d" >> "$dir/manifest"
		elif [ "$(broker postgres -v n="$d" <<< "SELECT count(*) FROM pg_database WHERE datname = :'n'")" = 0 ]; then
			rm -f -- "${dir:?}/${d:?}.dump"    # intussen door de klant verwijderd
		else
			rm -f -- "${dir:?}/${d:?}.dump"; err "back-up van $d mislukt"; rc=1
		fi
	done <<< "$dbs"
	detect_os; layout "$(state MAJOR)"
	while IFS= read -r x; do
		[ -n "$x" ] || continue
		v=$(pg_super postgres -v u="$x" <<< "SELECT rolpassword FROM pg_authid WHERE rolname = :'u'") && grants=$(user_dbs "$x") || { err "back-up van gebruiker $x mislukt"; rc=1; continue; }
		printf 'user\t%s\t%s\n' "$x" "$v" >> "$dir/manifest"
		while IFS= read -r d; do
			[ -z "$d" ] || printf 'grant\t%s\t%s\n' "$x" "$d" >> "$dir/manifest"
		done <<< "$grants"
	done <<< "$users"
	return $rc
}

# Voor de serverback-up: de dump stopt voordat hij de schijf vult. Met prlimit en
# niet met ulimit, want op Debian zet runuser (PAM) een ulimit weer terug.
DUMP_PRE=()
dump_limit() { # map
	local free
	[ -n "${DUMP_RESERVE:-}" ] || return 0
	read -r _ free < <(disk_usage "$1")
	[ "${free:-0}" -gt "$DUMP_RESERVE" ] || { err "te weinig schijfruimte: nog ${free:-?} MB vrij"; return 1; }
	DUMP_PRE=(prlimit --core=0 "--fsize=$(((free - DUMP_RESERVE) * 1048576))")
}

user_dbs() { # databases waar een gebruiker bij kan
	broker postgres -v u="$1" <<-'SQL'
	SELECT DISTINCT d.datname FROM pg_database d JOIN pg_auth_members m ON m.roleid = d.datdba
	JOIN pg_roles r ON r.oid = m.member WHERE r.rolname = :'u' ORDER BY 1
	SQL
}

# Gewoon bestand, geen link, en uitgepakt door onze eigen afgeschermde gebruiker.
is_plain_file() { [ -f "$1" ] && [ ! -L "$1" ] && [ "$(stat -c %h "$1")" = 1 ]; }

# Zet een account terug vanuit map $2. De inhoud komt uit een back-up die de klant
# kan hebben aangepast, dus alles wordt gecontroleerd.
#
# Wat er al is, blijft zoals het is. DirectAdmin vertelt namelijk niet wat er in
# het herstelvenster is aangevinkt: wie alleen zijn e-mail terugzet, mag geen
# oude database over de huidige heen krijgen. De versie uit de back-up komt dan
# als bestand bij de klant te staan; importeren is een bewuste keuze.
account_load() { # account map -> namen van overgeslagen databases op stdout
	local a=$1 dir=$2 kind x y rc=0 dbs users lim made=$'\n'
	is_plain_file "$dir/manifest" || return 1
	account_lock "$a"; account_ensure "$a" || return 1
	dbs=$(list_dbs "$a") && users=$(list_users "$a") || return 1
	lim=$(account_limit "$a"); [ "$lim" != unlimited ] || lim=1000000

	while IFS=$'\t' read -r kind x y; do
		case $kind in
			user)
				if ! is_owned_name "$a" "$x" || ! is_verifier "$y"; then err "een gebruiker is overgeslagen: ongeldige gegevens"; rc=1
				elif grep -qxF -- "$x" <<< "$users"; then :
				elif role_exists "$x"; then err "gebruiker $x hoort bij een ander account"; rc=1
				elif [ "$(grep -c . <<< "$users")" -ge "$MAX_USERS" ]; then err "gebruiker $x is overgeslagen: maximum bereikt"; rc=1
				elif user_make "$a" "$x" "$y"; then users+=$'\n'$x; made+="$x"$'\n'
				else rc=1; fi;;
			db)
				if ! is_owned_name "$a" "$x"; then err "een database is overgeslagen: ongeldige naam"; rc=1
				elif ! is_plain_file "$dir/$x.dump"; then err "dump van $x ontbreekt"; rc=1
				elif grep -qxF -- "$x" <<< "$dbs"; then
					if keep_dump "$a" "$dir/$x.dump" "$x"; then say "$x"; else err "versie van $x uit de back-up kon niet worden klaargezet"; rc=1; fi
				elif db_exists "$x"; then err "database $x hoort bij een ander account"; rc=1
				elif [ "$(grep -c . <<< "$dbs")" -ge "$lim" ]; then
					err "database $x is niet teruggezet: het maximum van $lim database(s) is bereikt. De dump staat in $TRANSFER_DIR"
					keep_dump "$a" "$dir/$x.dump" "$x"; rc=1
				else
					db_restore "$a" "$x" "$dir/$x.dump" || rc=1
					dbs+=$'\n'$x; made+="$x"$'\n'
				fi;;
		esac
	done < "$dir/manifest"

	# Toegang alleen herstellen voor wat nieuw is; een ingetrokken recht blijft weg.
	while IFS=$'\t' read -r kind x y; do
		[ "$kind" = grant ] || continue
		is_owned_name "$a" "$x" && is_owned_name "$a" "$y" || { rc=1; continue; }
		[[ $made == *$'\n'"$x"$'\n'* || $made == *$'\n'"$y"$'\n'* ]] || continue
		(user_grant "$a" "$x" "$y") || rc=1
	done < "$dir/manifest"
	if account_suspended "$a"; then account_logins "$a" NOLOGIN || rc=1; fi
	return $rc
}

keep_dump() { # account bronbestand database
	local home; home=$(customer_home "$1"); [ -n "$home" ] || return 1
	# shellcheck disable=SC2016
	as_customer "$1" sh -c 'umask 077; mkdir -p "$1" && cd "$1" && set -C && cat > "$2"' _ \
		"$home/$TRANSFER_DIR" "$3-uit-backup-$(date +%Y%m%d-%H%M%S).dump" < "$2"
}

# Bouwt de database eerst onder een tijdelijke naam op.
db_restore() { # account database archief
	local a=$1 db=$2 tmp out ok=0
	tmp=$(temp_name)
	(db_make "$a" "$tmp" "$db") || return 1
	out=$(mktemp "$DAPG_VAR/tmp/out.XXXXXX") || return 1
	if import_login_create "$tmp" "own.$db"; then
		load_archive "$tmp" cat -- "$3" 2> "$out" && ok=1
		import_login_drop "$tmp" "own.$db"
	fi
	if [ $ok -eq 0 ]; then err "terugzetten van $db gaf fouten:"; head -c 2000 "$out" >&2; fi
	rm -f -- "${out:?}"
	db_swap "$tmp" "$db" || return 1
	[ $ok -eq 1 ]
}
temp_name() { printf 'rst.%s' "$(random_token 12 | tr 'A-Z' 'a-z')"; }

# Zet database $1 op de plaats van $2. De oude wordt eerst opzij gezet en pas
# verwijderd als de nieuwe op zijn plek staat. Breekt het halverwege af, dan zet
# het onderhoud "del.<naam>" terug; er is dus altijd een volledige kopie.
# Toegang hangt aan de eigenaarsrol en blijft bestaan; alleen de standaardrol per
# database moet opnieuw.
db_swap() { # nieuw doel
	local u users old="del.$2" had=no
	if db_exists "$2"; then
		had=yes
		if db_exists "$old"; then drop_database "$old" || return 1; fi
		if ! broker postgres -v db="$2" -v old="$old" <<-'SQL'
			ALTER DATABASE :"db" ALLOW_CONNECTIONS false;
			SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = :'db' \g /dev/null
			ALTER DATABASE :"db" RENAME TO :"old";
			SQL
		then
			broker postgres -v db="$2" <<< 'ALTER DATABASE :"db" ALLOW_CONNECTIONS true;'; return 1
		fi
	fi
	if ! broker postgres -v t="$1" -v db="$2" <<< 'ALTER DATABASE :"t" RENAME TO :"db";'; then
		[ $had = no ] || db_put_back "$2"
		return 1
	fi
	users=$(db_users "$2") || return 1
	while IFS= read -r u; do [ -z "$u" ] || user_default_role "$u" "$2" || return 1; done <<< "$users"
	if [ $had = yes ]; then drop_database "$old" || warn "de vorige versie van $2 wordt later opgeruimd"; fi
	return 0
}
db_put_back() { # database
	broker postgres -v db="$1" -v old="del.$1" <<-'SQL'
	ALTER DATABASE :"old" RENAME TO :"db";
	ALTER DATABASE :"db" ALLOW_CONNECTIONS true;
	SQL
}

# Dagelijks: wat een afgebroken import of herstel achterliet.
repair_leftovers() {
	local db acct n
	while IFS='|' read -r db acct; do
		[ -n "$db" ] || continue
		(
			account_lock "$acct"
			n=$(broker postgres -v db="$db" -v old="del.$db" <<-'SQL'
				SELECT (SELECT count(*) FROM pg_database WHERE datname = :'old') || '/' || (SELECT count(*) FROM pg_database WHERE datname = :'db')
				SQL
			) || exit 1
			case $n in
				1/1) drop_database "del.$db";;
				1/0) db_put_back "$db" && alert "database $db is teruggezet na een afgebroken import";;
			esac
		)
	done < <(broker postgres <<-'SQL'
		SELECT DISTINCT substr(d.datname, 5), substr(a.rolname, 6) FROM pg_database d JOIN pg_auth_members m ON m.roleid = d.datdba
		JOIN pg_roles a ON a.oid = m.member WHERE left(d.datname, 4) = 'del.' AND left(a.rolname, 5) = 'acct.'
		SQL
	)
}

# ------------------------------------------------- plek in de DA-back-up ------
# DirectAdmin geeft alleen het pad van het uiteindelijke bestand door. De map die
# wordt ingepakt ligt ernaast, of in de tijdelijke map met het procesnummer.
find_backup_dir() { # account bestand
	local a=$1 base=${2%/*} tmpdir pid=$$ d w
	for d in "$base/$a/backup" "$base/backup"; do
		is_backup_dir "$a" "$d" && { echo "$d"; return 0; }
	done
	tmpdir=$(sed -n 's/^backup_tmpdir=//p' "$DA_DIR/conf/directadmin.conf" 2>/dev/null | tail -n 1)
	while [ "${pid:-0}" -gt 1 ]; do
		for w in "${tmpdir:-/home/tmp}"/*."$pid"; do
			# In die map mag iedereen iets aanmaken; alleen wat van DirectAdmin zelf is, telt.
			[ -d "$w" ] && [ ! -L "$w" ] && in_list "$(stat -c %U "$w")" "root diradmin" || continue
			is_backup_dir "$a" "$w/$a/backup" && { echo "$w/$a/backup"; return 0; }
		done
		pid=$(awk '/^PPid:/ {print $2}' "/proc/$pid/status" 2>/dev/null)
	done
	return 1
}
is_backup_dir() { [ -d "$2" ] && [ ! -L "$2" ] && [ -f "$2/user.conf" ] && grep -qx "username=$1" "$2/user.conf"; }

hook_backup() { # account bestand
	local a=$1 dir work rc=0 dbs users
	[ "$(conf ACCOUNT_BACKUP)" = yes ] || return 0
	if ! dbs=$(list_dbs "$a") || ! users=$(list_users "$a"); then
		alert "PostgreSQL was niet bereikbaar tijdens een accountback-up; in die back-up ontbreken de databases"
		return 1
	fi
	[ -n "$dbs$users" ] || return 0
	if ! dir=$(find_backup_dir "$a" "$2"); then
		alert "back-up van $a bevat geen PostgreSQL: de werkmap van DirectAdmin is niet gevonden (bestand $2)"
		return 1
	fi
	work=$(mktemp -d "$DAPG_VAR/tmp/dump.XXXXXX") || return 1
	# De mapnaam mag geen punt bevatten: zulke mappen ziet DirectAdmin bij het
	# terugzetten aan voor een domein.
	if ! account_dump "$a" "$work/postgresql"; then
		rc=1; alert "back-up van de PostgreSQL-databases van $a is niet volledig, zie $DAPG_LOG_DIR/dapg.log"
	fi
	if ! place_dump "$a" "$work" "$dir"; then
		rc=1; alert "PostgreSQL-dump van $a kon niet in de back-up worden gezet ($dir)"
	fi
	rm -rf -- "${work:?}"
	[ $rc -eq 0 ] && log "back-up van $a bevat PostgreSQL"
	return $rc
}

# Als de klant daar mag schrijven, dan schrijven we als de klant. Anders als root,
# maar alleen als niemand behalve root, DirectAdmin of een beheerder het pad kan
# wijzigen. Wie een map bezit, kan namelijk ook onderdelen verwisselen.
place_dump() { # account bron doel
	local real
	if as_customer "$1" test -w "$3"; then
		tar -C "$2" -cf - postgresql | as_customer "$1" tar -C "$3" --no-same-owner -xf -
		[ "${PIPESTATUS[*]}" = "0 0" ]
	else
		real=$(readlink -f "$3") && trusted_path "$real" || { err "de map $3 is niet veilig genoeg om als root in te schrijven"; return 1; }
		[ ! -e "$real/postgresql" ] && cp -r "$2/postgresql" "$real/postgresql" && chown -R "$1:" "$real/postgresql"
	fi
}
trusted_path() {
	local p=$1 who mode admins
	admins="root diradmin $(tr '\n' ' ' < "$DA_DIR/data/admin/admin.list" 2>/dev/null)"
	while :; do
		read -r who mode < <(stat -c '%U %a' "$p" 2>/dev/null) || return 1
		in_list "$who" "$admins" || return 1
		# Schrijfbaar voor groep of iedereen mag alleen met de sticky bit (zoals /tmp).
		(( (8#$mode & 8#022) == 0 || (8#$mode & 8#1000) != 0 )) || return 1
		[ "$p" != / ] || return 0
		p=$(dirname "$p")
	done
}

# DirectAdmin roept twee hooks aan na een herstel: een vlak vóór en een vlak na
# het opruimen. De eerste bestaat niet in elke versie, dus ze doen hetzelfde en
# de tweede slaat over wat al gedaan is.
hook_restore() { # account bestand [eerste]
	local a=$1 file=$2 done=$DAPG_VAR/tmp/restored.$1
	if [ "${3:-}" != eerste ] && [ -n "$(find "$done" -mmin -720 2>/dev/null)" ] && [ "$(cat "$done")" = "$file" ]; then
		rm -f -- "${done:?}"; return 0
	fi
	if [ ! -f "$file" ]; then
		[ "${3:-}" = eerste ] || alert "herstel van $a: het back-upbestand was al opgeruimd. Had dit account PostgreSQL, zet die dan terug met: dapg account-restore $a <bestand>"
		return 0
	fi
	if [ "${3:-}" = eerste ]; then printf '%s' "$file" > "$done"; fi
	account_restore "$a" "$file"
}

account_restore() { # account bestand
	local a=$1 file=$2 work rc=0 line st kept low
	if account_held "$a"; then
		alert "PostgreSQL van $a is niet teruggezet: het account is nog niet vrijgegeven (dapg account-release $a of account-purge $a)"; return 1
	fi
	[ ! -f "$DA_DIR/data/users/$a/user.conf" ] || account_record_da "$a"
	work=$(mktemp -d "$DAPG_VAR/tmp/load.XXXXXX") || return 1
	install -d -o "$DAPG_IMPORT_USER" -g "$DAPG_IMPORT_USER" -m 0700 "$work/in"
	chmod 0711 "$work"
	# Uitpakken stopt als de schijf vol dreigt te lopen.
	(
		while sleep 2; do
			low=$(df -Pm "$work" | awk 'NR==2 {print $4}')
			[ "${low:-9999}" -ge 1024 ] || { touch "$work/full"; pkill -u "$DAPG_IMPORT_USER" -x tar; }
		done
	) & local guard=$!
	read_archive "$file" 2> "$work/read" | LC_ALL=C sandbox tar -C "$work/in" --no-same-owner --no-same-permissions \
		--wildcards -xf - 'backup/postgresql/*' 2> "$work/tar"
	st=("${PIPESTATUS[@]}")
	kill "$guard" 2>/dev/null; wait "$guard" 2>/dev/null

	if [ -f "$work/in/backup/postgresql/manifest" ] && [ ! -e "$work/full" ]; then
		kept=$(account_load "$a" "$work/in/backup/postgresql" 2> "$work/errors"); rc=$?
		if [ -n "$kept" ]; then
			alert "herstel van $a: $(tr '\n' ' ' <<< "$kept")bestond al en is niet overschreven. De versie uit de back-up staat in $TRANSFER_DIR van de klant en is te importeren via de klantpagina"
		fi
		if [ $rc -eq 0 ]; then log "PostgreSQL van $a teruggezet"; else
			alert "terugzetten van PostgreSQL voor $a gaf fouten, zie $DAPG_LOG_DIR/dapg.log"
			while IFS= read -r line; do log "herstel $a: $line"; done < "$work/errors"
		fi
	elif [ -e "$work/full" ] || [ "${st[0]}" -ne 0 ] || grep -qvE 'Not found in archive|Exiting with failure status|^$' "$work/tar"; then
		rc=1
		alert "de back-up van $a is niet te lezen of niet volledig uitgepakt; PostgreSQL is niet teruggezet"
		log "herstel $a: $(head -c 400 "$work/read" "$work/tar" | tr '\n' ' ')"
	fi
	rm -rf -- "${work:?}"
	return $rc
}

read_archive() {
	case $(head -c 4 "$1" | od -An -tx1 | tr -d ' \n') in
		1f8b*)    gzip -dc -- "$1";;
		28b52ffd) zstd -dcq -- "$1";;
		*)        cat -- "$1";;
	esac
}

# ------------------------------------------------ export en import door klant --
TRANSFER_DIR=pgsql_backups     # in de homedir van de klant

as_customer() { local a=$1; shift; (cd / && runuser -u "$a" -- "$@"); }
customer_home() { getent passwd "$1" | cut -d: -f6; }
is_transfer_file() { [[ $1 =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,120}\.(sql|sql\.gz|dump)$ ]]; }

db_export() { # account database
	local a=$1 db=$2 home name st
	need_db "$a" "$db"
	home=$(customer_home "$a"); [ -n "$home" ] || die "homedir van $a niet gevonden"
	name=$db-$(date +%Y%m%d-%H%M%S).sql.gz
	# Schrijven gebeurt als de klant zelf, dus binnen zijn eigen rechten en quota.
	# shellcheck disable=SC2016
	dump_db "$db" | gzip -c | as_customer "$a" sh -c \
		'umask 077; mkdir -p "$1" && cd "$1" && set -C && cat > "$2.deel" && mv "$2.deel" "$2"' _ "$home/$TRANSFER_DIR" "$name"
	st="${PIPESTATUS[*]}"
	if [ "$st" != "0 0 0" ]; then
		as_customer "$a" rm -f -- "${home:?}/$TRANSFER_DIR/${name:?}" "${home:?}/$TRANSFER_DIR/${name:?}.deel"
		[ "${st##* }" = 0 ] || die "export mislukt: schrijven in $TRANSFER_DIR lukte niet (is er genoeg schijfruimte?)"
		die "export mislukt: de database kon niet volledig worden gelezen"
	fi
	say "Export staat klaar: $TRANSFER_DIR/$name"
}

# Met "eerst leegmaken" wordt het bestand in een nieuwe, lege database ingelezen.
# Pas als dat zonder fouten is gelukt, neemt die de plaats van de huidige in.
db_import() { # account database bestandsnaam leegmaken(yes/no)
	local a=$1 db=$2 file=$3 fresh=$4 home path out st n soft into=$2
	need_db "$a" "$db"; need_active "$a"; need_space "$a"
	is_transfer_file "$file" || die "ongeldige bestandsnaam; gebruik .sql, .sql.gz of .dump"
	home=$(customer_home "$a"); path=$home/$TRANSFER_DIR/$file
	as_customer "$a" test -f "$path" && as_customer "$a" test -r "$path" || die "bestand $TRANSFER_DIR/$file is niet gevonden"

	if [ "$fresh" = yes ]; then
		into=$(temp_name); (db_make "$a" "$into" "$db") || die "voorbereiden mislukt; er is niets gewijzigd"
	fi
	out=$(mktemp "$DAPG_VAR/tmp/out.XXXXXX") || die "geen tijdelijke ruimte"
	import_login_create "$into" "own.$db" || die "importeren voorbereiden mislukt"
	case $file in
		*.sql)    as_customer "$a" cat -- "$path" | load_sql "$into" 2> "$out"; st="${PIPESTATUS[*]}";;
		*.sql.gz) as_customer "$a" gzip -dc -- "$path" 2>> "$out" | load_sql "$into" 2>> "$out"; st="${PIPESTATUS[*]}";;
		*.dump)   load_archive "$into" as_customer "$a" cat -- "$path" 2> "$out"; st=$?;;
	esac
	import_login_drop "$into" "own.$db"

	# Eigenaren en rechten uit een andere server bestaan hier niet; dat is geen fout.
	soft=$(grep -cE 'ERROR: +role "[^"]*" does not exist' "$out")
	n=$(grep -cE '(ERROR|FATAL|error): |backslash commands are restricted' "$out")
	n=$((n - soft)); [ $n -ge 0 ] || n=0
	case $file:$st in
		*.sql.gz:"2 0")  st=0;;                          # gzip: alleen een waarschuwing
		*.dump:1) [ "$soft" -eq 0 ] || st=0;;            # pg_restore telt die regels mee
	esac
	if [ $n -eq 0 ] && [[ $st =~ [1-9] ]]; then n=1; fi
	grep -vE 'ERROR: +role "[^"]*" does not exist' "$out" | head -c 20000; rm -f -- "${out:?}"

	if [ "$fresh" = yes ]; then
		if [ "$n" -gt 0 ]; then
			drop_database "$into"
			say "Import mislukt met $n fout(en). De huidige database is niet gewijzigd."; return 1
		fi
		account_lock "$a"
		db_swap "$into" "$db" || { drop_database "$into" 2>/dev/null; die "de nieuwe database kon niet in gebruik worden genomen; de huidige is niet gewijzigd"; }
	fi
	[ "$soft" -eq 0 ] || say "$soft regel(s) voor rollen die hier niet bestaan, zijn overgeslagen (eigenaren, rechten of policies). Alles is van deze database."
	if [ "$n" -gt 0 ]; then say "Import klaar met $n fout(en); zie de regels hierboven."; return 2; fi
	say "Import voltooid zonder fouten."
}

transfer_files() { # account -> JSON, gelezen als de klant zelf
	local home out="" date size name
	home=$(customer_home "$1")
	while IFS=$'\t' read -r size date name; do
		is_transfer_file "$name" || continue
		out+="${out:+,}{\"name\":$(json_str "$name"),\"size\":$size,\"date\":$(json_str "$date")}"
	done < <(as_customer "$1" timeout 10 find "$home/$TRANSFER_DIR" -maxdepth 1 -type f -printf '%s\t%TY-%Tm-%Td %TH:%TM\t%f\n' 2>/dev/null | sort -t$'\t' -k2,2r | head -n 50)
	printf '[%s]' "$out"
}
