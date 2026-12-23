# shellcheck shell=bash
# dapg - databaselaag: accounts, databases en gebruikers.
#
# Rechtenmodel (rollen met een punt kunnen nooit door een klant gekozen worden):
#   acct.<account>  groep zonder inlog; lidmaatschap bepaalt wat van het account is
#   own.<database>  eigenaar van één database, zonder inlog
#   <account>_<x>   inlog van de klant; krijgt own.<database> per database
# Er wordt dus nergens op een naampatroon gezocht om te bepalen wat van wie is.
#
# Alles hier draait als de databaserol "dapg": geen superuser, kan alleen beheren
# wat hij zelf heeft aangemaakt.

broker() { # database [psql-opties], SQL via stdin
	local db=$1; shift
	local -a as=()
	[ "$(id -un)" = "$DAPG_USER" ] || as=(runuser -u "$DAPG_USER" --)
	(cd / && PGOPTIONS='-c search_path=pg_catalog -c client_min_messages=warning' \
		"${as[@]}" "$(state BIN_DIR)/psql" -X -q -A -t -v ON_ERROR_STOP=1 \
		-h /run/postgresql -p "$(state PORT)" -U "$DAPG_USER" -d "$db" "$@")
}

# ------------------------------------------------------------------- accounts -
account_file()  { printf '%s/%s' "$DAPG_ACCOUNTS" "$1"; }
account_limit() { kv_get "$(account_file "$1")" limit "$(conf DEFAULT_LIMIT)"; }
account_max()   { kv_get "$(account_file "$1")" size "$(conf DEFAULT_SIZE)"; }   # MB of unlimited
account_suspended() { [ "$(kv_get "$(account_file "$1")" suspended)" = yes ]; }

need_account() { is_account "$1" || die "ongeldige accountnaam"; }
account_held() { [ "$(kv_get "$(account_file "$1")" held)" = yes ]; }
need_active()  {
	account_suspended "$1" && die "dit account is geblokkeerd"
	account_held "$1" && die "dit account is nog niet vrijgegeven voor PostgreSQL; neem contact op met de beheerder"
	return 0
}

account_lock() {
	local f=$DAPG_SPOOL/locks/$1.lock
	local -a as=()
	[ "$(id -un)" = "$DAPG_USER" ] || as=(runuser -u "$DAPG_USER" --)
	[ -e "$f" ] || "${as[@]}" touch "$f"
	exec 9< "$f" || die "kan het account niet vergrendelen"
	flock -w 30 9 || die "er loopt al een andere actie voor dit account"
}

# Waarde uit het pakket vastleggen. Leeg of onzin betekent: de standaard.
account_record() { # account aantal schijfruimte
	local f v=${2,,} m=${3,,} uid
	f=$(account_file "$1")
	case $v in on|-1) v=unlimited;; esac
	case $m in on|-1) m=unlimited;; esac
	is_limit "$v" || v=""
	is_size "$m" || m=""
	[ -e "$f" ] || install -m 0644 /dev/null "$f"
	kv_set "$f" limit "$v"; kv_set "$f" size "$m"
	uid=$(id -u "$1" 2>/dev/null) && kv_set "$f" uid "$uid"
}
# Een hook krijgt de velden ook als omgevingsvariabele, voor als ze nog niet in
# user.conf staan.
account_record_da() { # account [aantal] [schijfruimte]
	local f=$DA_DIR/data/users/$1/user.conf
	account_record "$1" "$(kv_get "$f" "$PKG_ITEM" "${2:-}")" "$(kv_get "$f" "$PKG_SIZE" "${3:-}")"
}

# Hoeveel databases en gebruikers hangen er aan deze accountnaam? Mislukt de
# vraag, dan is het antwoord onbekend en geen nul.
account_content() {
	broker postgres -v acct="acct.$1" <<-'SQL'
	SELECT count(*) FROM pg_auth_members m JOIN pg_roles a ON a.oid = m.member JOIN pg_roles r ON r.oid = m.roleid
	WHERE a.rolname = :'acct' AND left(r.rolname, 4) <> 'sso.'
	SQL
}

# Een nieuw account mag nooit erven van een eerder account met dezelfde naam
# (opruimen mislukt, account hernoemd, of verwijderd toen de plugin weg was).
# Is er nog iets, dan blijft PostgreSQL voor dit account dicht tot de beheerder
# kiest. Aan de bestaande databases verandert niets: bij een hernoemd account
# kunnen daar nog websites op draaien.
account_claim() { # account
	local n
	if grep -qxF -- "$1" "$DAPG_VAR/pending" 2>/dev/null && (account_drop "$1"); then
		pending_remove "$1"; account_record_da "$1"
	fi
	n=$(account_content "$1" 2>/dev/null)
	if [ "$n" = 0 ]; then kv_set "$(account_file "$1")" held no; return 0; fi
	account_held "$1" && return 0
	kv_set "$(account_file "$1")" held yes
	alert "account $1 is nieuw, maar er $([ -n "$n" ] && echo "staan nog PostgreSQL-databases van" || echo "kon niet worden gecontroleerd op") een eerder account met die naam. PostgreSQL blijft voor dit account dicht. Oude databases verwijderen: dapg account-purge $1. Toewijzen aan dit account: dapg account-release $1"
}
account_release() {
	[ -e "$(account_file "$1")" ] || die "account $1 is niet bekend"
	kv_set "$(account_file "$1")" held no; say "PostgreSQL is vrijgegeven voor $1."
}
account_purge() { # alleen wat bij niemand meer hoort
	if [ -e "$DA_DIR/data/users/$1" ] && ! account_held "$1"; then
		die "account $1 is in gebruik; verwijder databases via de klantpagina of met dapg db-drop"
	fi
	(account_drop "$1") || die "niet alles van $1 kon worden verwijderd"
	pending_remove "$1"
	if [ -e "$DA_DIR/data/users/$1" ]; then account_record_da "$1"; fi
	say "Alle PostgreSQL-databases en -gebruikers van $1 zijn verwijderd."
}
pending_remove() {
	[ -f "$DAPG_VAR/pending" ] || return 0
	grep -vxF -- "$1" "$DAPG_VAR/pending" > "$DAPG_VAR/pending.new"; mv -f "$DAPG_VAR/pending.new" "$DAPG_VAR/pending"
}

# Alle DirectAdmin-accounts nalopen: limieten vastleggen. Verwijdert niets.
accounts_sync() {
	need_root
	local f u n=0 s old new names now
	for f in "$DA_DIR"/data/users/*/user.conf; do
		[ -f "$f" ] || continue
		u=${f%/user.conf}; u=${u##*/}
		is_account "$u" || continue
		old=$(kv_get "$(account_file "$u")" uid); new=$(id -u "$u" 2>/dev/null)
		account_record_da "$u"
		s=no; [ "$(kv_get "$f" suspended)" = yes ] && s=yes
		kv_set "$(account_file "$u")" suspended "$s"
		# Ander systeemaccount onder dezelfde naam: verwijderd en opnieuw gemaakt.
		if is_installed && { account_held "$u" || { [ -n "$old" ] && [ -n "$new" ] && [ "$old" != "$new" ]; }; }; then account_claim "$u"; fi
		n=$((n + 1))
	done
	say "$n account(s) gecontroleerd."
	is_installed || return 0
	names=$(broker postgres <<< "SELECT substr(rolname, 6) FROM pg_roles WHERE left(rolname, 5) = 'acct.'") || return 1
	while IFS= read -r u; do
		is_account "$u" || continue
		if [ -e "$DA_DIR/data/users/$u" ]; then
			account_logins "$u" "$(account_suspended "$u" && echo NOLOGIN || echo LOGIN)" || alert "blokkades van $u konden niet worden bijgewerkt"
		elif [ "$(account_content "$u")" != 0 ]; then
			# Bij hernoemen houdt het account zijn systeemnummer. Een nieuw account kan
			# dat nummer ook krijgen; daarom beslist de beheerder.
			now=$(kv_get "$(account_file "$u")" uid); now=$([ -z "$now" ] || id -nu "$now" 2>/dev/null)
			if [ -n "$now" ] && [ "$now" != "$u" ] && [ -e "$DA_DIR/data/users/$now" ]; then
				alert "account $u bestaat niet meer in DirectAdmin, maar heeft nog PostgreSQL-databases. Is $u hernoemd naar $now, zet ze dan over met: dapg account-rename $u $now. Is $now een andere klant, verwijder ze dan met: dapg account-purge $u"
				continue
			fi
			alert "account $u bestaat niet meer in DirectAdmin, maar heeft nog PostgreSQL-databases (hernoemd of buiten de plugin om verwijderd). Verwijderen kan met: dapg account-purge $u"
		fi
	done <<< "$names"
}

db_belongs() { # account database
	[ "$(broker postgres -v acct="acct.$1" -v db="$2" <<-'SQL'
		SELECT count(*) FROM pg_database d JOIN pg_auth_members m ON m.roleid = d.datdba
		JOIN pg_roles a ON a.oid = m.member WHERE a.rolname = :'acct' AND d.datname = :'db'
		SQL
	)" = 1 ]
}
user_belongs() { # account gebruiker
	[ "$(broker postgres -v acct="acct.$1" -v u="$2" <<-'SQL'
		SELECT count(DISTINCT r.oid) FROM pg_roles r JOIN pg_auth_members m ON m.roleid = r.oid
		JOIN pg_roles a ON a.oid = m.member
		WHERE a.rolname = :'acct' AND r.rolname = :'u' AND position('.' IN r.rolname) = 0
		SQL
	)" = 1 ]
}
need_db()   { db_belongs "$1" "$2" || die "database $2 bestaat niet binnen dit account"; }
need_user() { user_belongs "$1" "$2" || die "gebruiker $2 bestaat niet binnen dit account"; }
need_name() { is_owned_name "$1" "$2" || die "ongeldige naam: gebruik $1_ gevolgd door kleine letters, cijfers en _ (samen hooguit 55 tekens)"; }

list_dbs() {
	broker postgres -v acct="acct.$1" <<-'SQL'
	SELECT d.datname FROM pg_database d JOIN pg_auth_members m ON m.roleid = d.datdba
	JOIN pg_roles a ON a.oid = m.member WHERE a.rolname = :'acct' AND position('.' IN d.datname) = 0 ORDER BY 1
	SQL
}
list_users() {
	broker postgres -v acct="acct.$1" <<-'SQL'
	SELECT DISTINCT r.rolname FROM pg_roles r JOIN pg_auth_members m ON m.roleid = r.oid
	JOIN pg_roles a ON a.oid = m.member
	WHERE a.rolname = :'acct' AND position('.' IN r.rolname) = 0 ORDER BY 1
	SQL
}
db_users() { # inloggebruikers met toegang tot een database
	broker postgres -v own="own.$1" <<-'SQL'
	SELECT DISTINCT r.rolname FROM pg_roles r JOIN pg_auth_members m ON m.member = r.oid JOIN pg_roles o ON o.oid = m.roleid
	WHERE o.rolname = :'own' AND position('.' IN r.rolname) = 0 AND r.rolname <> current_user ORDER BY 1
	SQL
}

account_info() { # JSON voor de klantpagina
	local a=$1 susp=false held=false
	account_suspended "$a" && susp=true
	# Van een eerdere houder van deze naam tonen we niets, ook geen namen.
	if account_held "$a"; then held=true; a=" "; fi
	local adm=false; [ -n "$(state ADMINER_URL)" ] && adm=true
	broker postgres -v acct="acct.$a" -v lim="$(account_limit "$1")" -v max="$(account_max "$1")" -v port="$(state PORT)" -v susp="$susp" -v held="$held" \
		-v adm="$adm" -v hours="$(conf ADMINER_HOURS)" <<-'SQL'
	WITH mine AS (
		SELECT m.roleid FROM pg_auth_members m JOIN pg_roles a ON a.oid = m.member WHERE a.rolname = :'acct'
	), dbs AS (
		SELECT d.oid, d.datname, d.datdba, pg_database_size(d.oid) AS size FROM pg_database d WHERE d.datdba IN (SELECT roleid FROM mine) AND position('.' IN d.datname) = 0
	), usr AS (
		SELECT r.oid, r.rolname FROM pg_roles r WHERE r.oid IN (SELECT roleid FROM mine) AND position('.' IN r.rolname) = 0
	)
	SELECT json_build_object(
		'limit', :'lim', 'max', :'max', 'suspended', :'susp'::boolean, 'held', :'held'::boolean, 'port', :'port'::int,
		'version', current_setting('server_version'), 'adminer', :'adm'::boolean, 'adminer_hours', :'hours'::int,
		'databases', coalesce((SELECT json_agg(json_build_object('name', datname, 'size', size,
			'users', coalesce((SELECT json_agg(DISTINCT u.rolname) FROM usr u JOIN pg_auth_members g
				ON g.member = u.oid AND g.roleid = dbs.datdba), '[]'::json)) ORDER BY datname) FROM dbs), '[]'::json),
		'users', coalesce((SELECT json_agg(rolname ORDER BY rolname) FROM usr), '[]'::json))
	SQL
}

accounts_overview() { # JSON voor de beheerpagina
	local limits
	limits=$(size_limits | awk -F '|' '{ printf "%s\"%s\":%s", (NR > 1 ? "," : ""), $1, $2 }')
	broker postgres -v limits="{$limits}" <<-'SQL'
	SELECT coalesce(json_agg(json_build_object('account', account, 'databases', n, 'size', size, 'max', :'limits'::json -> account) ORDER BY size DESC), '[]'::json)
	FROM (SELECT substr(a.rolname, 6) AS account, count(*) AS n, sum(pg_database_size(d.oid)) AS size
		FROM pg_database d JOIN pg_auth_members m ON m.roleid = d.datdba JOIN pg_roles a ON a.oid = m.member
		WHERE left(a.rolname, 5) = 'acct.' GROUP BY 1) t
	SQL
}

account_size() { # bytes
	broker postgres -v acct="acct.$1" <<-'SQL'
	SELECT coalesce(sum(pg_database_size(d.oid)), 0)::bigint FROM pg_database d JOIN pg_auth_members m ON m.roleid = d.datdba
	JOIN pg_roles a ON a.oid = m.member WHERE a.rolname = :'acct'
	SQL
}

# Alles van één account telt mee, ook wat een import op dat moment opbouwt.
accounts_used() { # account|bytes, voor elk account met databases
	broker postgres <<-'SQL'
	SELECT substr(a.rolname, 6), sum(pg_database_size(d.oid))::bigint FROM pg_database d JOIN pg_auth_members m ON m.roleid = d.datdba
	JOIN pg_roles a ON a.oid = m.member WHERE left(a.rolname, 5) = 'acct.' GROUP BY 1
	SQL
}
size_limits() { # account|MB, voor elk account met een limiet
	awk -v std="$(conf DEFAULT_SIZE)" '
		function out() { if (f != "" && f !~ /\./ && v != "unlimited") print f "|" v }
		FNR == 1 { out(); f = FILENAME; sub(/.*\//, "", f); v = std }
		/^size=./ { v = substr($0, 6) }
		END { out() }' "$DAPG_ACCOUNTS"/* 2>/dev/null
}

# PostgreSQL kent geen harde limiet per database. Wie over de limiet van zijn
# pakket zit, kan daarom geen database meer aanmaken en niets importeren. Wat er
# draait, blijft werken: een website mag hier niet door stuk gaan.
need_space() { # account
	local max used
	max=$(account_max "$1"); [ "$max" != unlimited ] || return 0
	used=$(account_size "$1") && [[ $used =~ ^[0-9]+$ ]] || die "PostgreSQL is nu niet bereikbaar"
	[ "$used" -lt $((max * 1048576)) ] ||
		die "de limiet van $(size_text "$max") schijfruimte voor PostgreSQL is bereikt ($(size_text $((used / 1048576))) in gebruik). Bestaande databases blijven werken; verwijder gegevens of vraag om een groter pakket"
}

account_ensure() {
	broker postgres -v acct="acct.$1" <<-'SQL'
	SELECT format('CREATE ROLE %I NOLOGIN', :'acct') WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = :'acct') \gexec
	SQL
}

# ------------------------------------------------------------------ databases -
db_exists()   { [ "$(broker postgres -v n="$1" <<< "SELECT count(*) FROM pg_database WHERE datname = :'n'")" = 1 ]; }
role_exists() { [ "$(broker postgres -v n="$1" <<< "SELECT count(*) FROM pg_roles WHERE rolname = :'n'")" = 1 ]; }

db_create() { # account database
	local a=$1 db=$2 lim n
	need_name "$a" "$db"; need_active "$a"; account_lock "$a"
	lim=$(account_limit "$a")
	if [ "$lim" != unlimited ]; then
		n=$(list_dbs "$a") || die "PostgreSQL is nu niet bereikbaar"
		n=$(grep -c . <<< "$n")
		[ "$n" -lt "$lim" ] || die "het maximum van $lim database(s) voor dit account is bereikt"
	fi
	need_space "$a"
	db_exists "$db" && die "de naam $db is al in gebruik"
	account_ensure "$a" || die "account inrichten mislukt"
	db_make "$a" "$db" "$db"
}

# Maakt database $2 met eigenaar own.$3. Verbinden kan pas als PUBLIC er niet
# meer bij kan, vandaar ALLOW_CONNECTIONS in twee stappen.
db_make() { # account database naam-van-eigenaar
	broker postgres -v acct="acct.$1" -v own="own.$3" -v db="$2" -v tpl="$TEMPLATE_DB" <<-'SQL' && return 0
	SELECT format('CREATE ROLE %I NOLOGIN', :'own') WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = :'own') \gexec
	GRANT :"own" TO :"acct";
	CREATE DATABASE :"db" OWNER :"own" TEMPLATE :"tpl" ALLOW_CONNECTIONS false IS_TEMPLATE false;
	REVOKE ALL ON DATABASE :"db" FROM PUBLIC;
	ALTER DATABASE :"db" ALLOW_CONNECTIONS true;
	SQL
	db_exists "$3" || broker postgres -v own="own.$3" <<< 'DROP ROLE IF EXISTS :"own";' 2>/dev/null
	die "aanmaken van $2 mislukt"
}

db_drop() { # account database
	need_db "$1" "$2"; account_lock "$1"
	drop_database "$2" && broker postgres -v own="own.$2" <<< 'DROP ROLE :"own";' || die "verwijderen van $2 mislukt"
}
# Een eigenaar kan zijn database als sjabloon markeren; die is dan niet te
# verwijderen. Vandaar eerst die markering eraf.
drop_database() {
	broker postgres -v db="$1" <<-'SQL'
	ALTER DATABASE :"db" IS_TEMPLATE false;
	DROP DATABASE :"db" WITH (FORCE);
	SQL
}

# ----------------------------------------------------------------- gebruikers -
MAX_USERS=40                   # per account
make_verifier() { /usr/local/bin/php -n "$DAPG_HOME/lib/scram.php"; }

user_create() { # account gebruiker, wachtwoord via stdin
	local a=$1 u=$2 v n
	need_name "$a" "$u"; need_active "$a"
	v=$(make_verifier) || exit 1
	account_lock "$a"
	role_exists "$u" && die "de naam $u is al in gebruik"
	n=$(list_users "$a") || die "PostgreSQL is nu niet bereikbaar"
	[ "$(grep -c . <<< "$n")" -lt $MAX_USERS ] || die "het maximum van $MAX_USERS gebruikers is bereikt"
	account_ensure "$a" || die "account inrichten mislukt"
	user_make "$a" "$u" "$v" || die "aanmaken van $u mislukt"
}

user_make() { # account gebruiker controlewaarde
	is_verifier "$3" || return 1
	PW=$3 broker postgres -v acct="acct.$1" -v u="$2" -v n="$(conf CONNECTIONS_PER_USER)" <<-'SQL'
	\getenv pw PW
	BEGIN;
	CREATE ROLE :"u" LOGIN CONNECTION LIMIT :n PASSWORD :'pw';
	GRANT :"u" TO :"acct";
	COMMIT;
	SQL
	connections_sync "$1"
}

# Verdeelt de verbindingen: een gebruiker krijgt hooguit CONNECTIONS_PER_USER en
# alle gebruikers van één account samen hooguit CONNECTIONS_PER_ACCOUNT. Zo kan
# één klant de server niet dichtzetten voor de rest.
connections_sync() { # [account]
	broker postgres -v acct="${1:+acct.$1}" -v per="$(conf CONNECTIONS_PER_USER)" -v tot="$(conf CONNECTIONS_PER_ACCOUNT)" <<-'SQL'
	WITH u AS (
		SELECT DISTINCT a.oid AS acct, r.oid, r.rolname, r.rolconnlimit FROM pg_roles a
		JOIN pg_auth_members m ON m.member = a.oid JOIN pg_roles r ON r.oid = m.roleid
		WHERE left(a.rolname, 5) = 'acct.' AND (:'acct' = '' OR a.rolname = :'acct') AND position('.' IN r.rolname) = 0
	), w AS (SELECT *, greatest(1, least(:per, :tot / count(*) OVER (PARTITION BY acct)))::int AS want FROM u)
	SELECT format('ALTER ROLE %I CONNECTION LIMIT %s', rolname, want) FROM w WHERE rolconnlimit <> want \gexec
	SQL
}

user_password() { # account gebruiker, wachtwoord via stdin
	local v
	need_user "$1" "$2"
	v=$(make_verifier) || exit 1
	user_set_verifier "$2" "$v" || die "wachtwoord wijzigen mislukt"
}
user_set_verifier() {
	is_verifier "$2" || return 1
	PW=$2 broker postgres -v u="$1" <<-'SQL'
	\getenv pw PW
	ALTER ROLE :"u" PASSWORD :'pw';
	SQL
}

user_grant() { # account gebruiker database
	need_user "$1" "$2"; need_db "$1" "$3"
	broker postgres -v u="$2" -v own="own.$3" <<< 'GRANT :"own" TO :"u";' || die "toegang geven mislukt"
	user_default_role "$2" "$3" || die "toegang geven mislukt"
}

# Met "SET role" hoort alles wat de gebruiker maakt bij de database zelf, zodat
# andere gebruikers van die database er ook bij kunnen.
user_default_role() { # gebruiker database
	broker postgres -v u="$1" -v own="own.$2" -v db="$2" <<-'SQL'
	ALTER ROLE :"u" IN DATABASE :"db" SET role = :'own';
	SQL
}

user_revoke() { # account gebruiker database
	need_user "$1" "$2"; need_db "$1" "$3"
	hand_over "$2" "$3"
	broker postgres -v u="$2" -v own="own.$3" -v db="$3" <<-'SQL' || die "toegang intrekken mislukt"
	BEGIN;
	ALTER ROLE :"u" IN DATABASE :"db" RESET role;
	REVOKE :"own" FROM :"u";
	COMMIT;
	SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE usename = :'u' AND datname = :'db' \g /dev/null
	SQL
}

# Objecten die toch op naam van de gebruiker staan, gaan naar de database zelf.
hand_over() { # gebruiker database
	broker "$2" -v u="$1" -v own="own.$2" <<-'SQL' || die "overdragen van objecten in $2 mislukt"
	REASSIGN OWNED BY :"u" TO :"own";
	DROP OWNED BY :"u";
	SQL
}

user_drop() { # account gebruiker
	need_user "$1" "$2"; account_lock "$1"
	user_remove "$1" "$2"
}
user_remove() {
	local db dbs
	dbs=$(list_dbs "$1") || die "PostgreSQL is nu niet bereikbaar"
	broker postgres -v u="$2" <<-'SQL' || die "verwijderen van $2 mislukt"
	ALTER ROLE :"u" NOLOGIN;
	SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE usename = :'u' \g /dev/null
	SQL
	while IFS= read -r db; do [ -z "$db" ] || hand_over "$2" "$db"; done <<< "$dbs"
	broker postgres -v u="$2" <<< 'DROP ROLE :"u";' || die "verwijderen van $2 mislukt"
	connections_sync "$1"
}

# ---------------------------------------------- gebeurtenissen in DirectAdmin -
account_logins() { # account LOGIN|NOLOGIN
	broker postgres -v acct="acct.$1" -v want="$([ "$2" = LOGIN ] && echo true || echo false)" <<-'SQL'
	SELECT DISTINCT format('ALTER ROLE %I %s', r.rolname, CASE WHEN :'want'::boolean THEN 'LOGIN' ELSE 'NOLOGIN' END)
		FROM pg_roles r JOIN pg_auth_members m ON m.roleid = r.oid JOIN pg_roles a ON a.oid = m.member
		WHERE a.rolname = :'acct' AND left(r.rolname, 4) <> 'own.' AND r.rolcanlogin <> :'want'::boolean \gexec
	SELECT pg_terminate_backend(s.pid) FROM pg_stat_activity s WHERE NOT :'want'::boolean AND s.usename IN (
		SELECT r.rolname FROM pg_roles r JOIN pg_auth_members m ON m.roleid = r.oid JOIN pg_roles a ON a.oid = m.member
		WHERE a.rolname = :'acct' AND left(r.rolname, 4) <> 'own.') \g /dev/null
	SQL
}

account_suspend() {
	[ -e "$(account_file "$1")" ] || account_record "$1" "" ""
	kv_set "$(account_file "$1")" suspended yes
	account_logins "$1" NOLOGIN
}
account_unsuspend() {
	[ -e "$(account_file "$1")" ] || account_record "$1" "" ""
	kv_set "$(account_file "$1")" suspended no
	account_logins "$1" LOGIN
}

# Het account is uit DirectAdmin verwijderd. Niets laten staan: een nieuwe klant
# met dezelfde naam zou anders bij de oude databases kunnen.
account_drop() {
	local x list
	account_lock "$1"
	# Alles van dit account, ook resten van een afgebroken herstel (met een punt).
	# Pas als elke stap is gelukt, verdwijnt de rol die alles bijeenhoudt. Anders
	# blijven er databases achter die bij niemand meer horen.
	list=$(broker postgres -v acct="acct.$1" <<-'SQL'
		SELECT DISTINCT d.datname FROM pg_database d JOIN pg_auth_members m ON m.roleid = d.datdba
		JOIN pg_roles a ON a.oid = m.member WHERE a.rolname = :'acct'
		SQL
	) || return 1
	while IFS= read -r x; do [ -z "$x" ] || drop_database "$x" || return 1; done <<< "$list"
	# Nu de databases weg zijn, bezitten de rollen niets meer.
	list=$(broker postgres -v acct="acct.$1" <<-'SQL'
		SELECT DISTINCT r.rolname FROM pg_roles r JOIN pg_auth_members m ON m.roleid = r.oid
		JOIN pg_roles a ON a.oid = m.member WHERE a.rolname = :'acct' ORDER BY 1
		SQL
	) || return 1
	while IFS= read -r x; do [ -z "$x" ] || broker postgres -v r="$x" <<< 'DROP ROLE :"r";' || return 1; done <<< "$list"
	broker postgres -v acct="acct.$1" <<< 'DROP ROLE IF EXISTS :"acct";' || return 1
	rm -f -- "${DAPG_ACCOUNTS:?}/${1:?}" "${FILES:?}/${1:?}"
	for x in "$JOBS"/*.job; do
		[ -f "$x" ] && [ "$(kv_get "$x" account)" = "$1" ] && rm -f -- "$x" "${x%.job}.log"
	done
	return 0
}

# ------------------------------------------------------- account hernoemen -----
# DirectAdmin heeft geen hook voor hernoemen (scripts/change_username.sh); MySQL
# zet het zelf om, PostgreSQL niet. Dit doet hetzelfde: databases, gebruikers en
# rollen krijgen het nieuwe voorvoegsel. Wachtwoorden blijven gelijk.
#
# Het gebeurt in één transactie, dus het lukt helemaal of er verandert niets.
RENAMES_SQL="WITH mine AS (
		SELECT DISTINCT r.oid, r.rolname FROM pg_auth_members m JOIN pg_roles a ON a.oid = m.member JOIN pg_roles r ON r.oid = m.roleid WHERE a.rolname = 'acct.' || :'old'
	), names AS (
		SELECT 1 AS nr, 'DATABASE' AS kind, d.datname::text AS was, '' AS pre FROM pg_database d WHERE d.datdba IN (SELECT oid FROM mine) AND position('.' IN d.datname) = 0
		UNION ALL SELECT 2, 'ROLE', rolname, CASE WHEN left(rolname, 4) = 'own.' THEN 'own.' ELSE '' END FROM mine WHERE position('.' IN rolname) = 0 OR left(rolname, 4) = 'own.'
	), renames AS (
		SELECT nr, kind, was, pre || :'new' || substr(was, length(pre || :'old') + 1) AS wordt FROM names WHERE left(was, length(pre || :'old') + 1) = pre || :'old' || '_'
		UNION ALL SELECT 3, 'ROLE', 'acct.' || :'old', 'acct.' || :'new'
	)"

account_rename() { # oud nieuw [--confirm]
	need_root
	local old=$1 new=$2 uid list n kind was now
	[ "$old" != "$new" ] || die "de oude en de nieuwe naam zijn gelijk"
	[ -d "$DA_DIR/data/users/$new" ] || die "account $new bestaat niet in DirectAdmin. Hernoem eerst het account zelf: $DA_DIR/scripts/change_username.sh $old $new"
	[ ! -e "$DA_DIR/data/users/$old" ] || die "account $old bestaat nog in DirectAdmin; dit is alleen voor een account dat al hernoemd is"
	role_exists "acct.$old" || die "er zijn geen PostgreSQL-databases of -gebruikers van $old"
	! account_held "$old" || die "PostgreSQL van $old was nog niet vrijgegeven. Kies eerst: dapg account-release $old, of dapg account-purge $old"
	uid=$(kv_get "$(account_file "$old")" uid)
	if [ "${3:-}" != --confirm ] && { [ -z "$uid" ] || [ "$uid" != "$(id -u "$new" 2>/dev/null)" ]; }; then
		die "$new heeft een ander systeemnummer dan $old had, dus het lijkt een ander account. Weet je zeker dat $new bij deze databases mag: dapg account-rename $old $new --confirm"
	fi
	! grep -lsx "account=$old" "$JOBS"/*.job | xargs -r grep -lx 'state=bezig' | grep -q . || die "er loopt nog een import of export van $old; probeer het daarna opnieuw"
	repair_leftovers
	account_lock "$new"; exec 10<&9    # beide namen vasthouden tot het klaar is
	account_lock "$old"
	[ "$(account_content "$new")" = 0 ] || die "$new heeft zelf al PostgreSQL-databases of -gebruikers. Verwijder die eerst, of laat $old zoals het is"
	sso_drop "$new" && sso_drop "$old" || die "de tijdelijke Adminer-login van $old kon niet worden verwijderd"

	list=$(broker postgres -F $'\t' -v old="$old" -v new="$new" <<< "$RENAMES_SQL SELECT kind, was, wordt FROM renames ORDER BY nr, was") || die "PostgreSQL is nu niet bereikbaar"
	while IFS=$'\t' read -r kind was now; do
		case $kind:$now in
			ROLE:acct.*) ;;
			*) is_owned_name "$new" "${now#own.}" || die "de nieuwe naam ${now#own.} is te lang of ongeldig (hooguit 55 tekens); er is niets gewijzigd";;
		esac
		if [ "$kind" = DATABASE ]; then ! db_exists "$now"; else ! role_exists "$now" || [ "$now" = "acct.$new" ]; fi ||
			die "de naam $now is al in gebruik; er is niets gewijzigd"
	done <<< "$list"
	n=$(broker postgres -v old="$old" <<-'SQL'
		SELECT count(*) FROM pg_database d JOIN pg_auth_members m ON m.roleid = d.datdba JOIN pg_roles a ON a.oid = m.member
		WHERE a.rolname = 'acct.' || :'old' AND position('.' IN d.datname) > 0
		SQL
	) && [ "$n" = 0 ] || die "er staat nog een onvoltooide import van $old; die ruimt het dagelijks onderhoud op, probeer het morgen opnieuw"

	# Hernoemen lukt alleen als niemand verbonden is.
	account_connections "$old" false || { account_connections "$old" true; die "de verbindingen van $old konden niet worden gesloten; er is niets gewijzigd"; }
	if ! { printf 'BEGIN;\nSELECT format(%s, %s) FROM pg_roles WHERE rolname = %s \\gexec\n' "'DROP ROLE %I'" rolname "'acct.' || :'new'"
		printf "%s SELECT format('ALTER %%s %%I RENAME TO %%I', kind, was, wordt) FROM renames ORDER BY nr, was \\gexec\n" "$RENAMES_SQL"
		cat <<-'SQL'
		SELECT format('ALTER ROLE %I IN DATABASE %I SET role = %L', u.rolname, d.datname, o.rolname)
			FROM pg_db_role_setting s JOIN pg_database d ON d.oid = s.setdatabase JOIN pg_roles o ON o.oid = d.datdba JOIN pg_roles u ON u.oid = s.setrole
			JOIN pg_auth_members m ON m.roleid = o.oid JOIN pg_roles a ON a.oid = m.member
			WHERE a.rolname = 'acct.' || :'new' AND EXISTS (SELECT FROM unnest(s.setconfig) c WHERE left(c, 9) = 'role=own.') \gexec
		COMMIT;
		SQL
	} | broker postgres -v old="$old" -v new="$new"; then
		account_connections "$old" true
		die "hernoemen in PostgreSQL is mislukt; er is niets gewijzigd"
	fi
	account_connections "$new" true || warn "niet elke database van $new staat verbindingen toe; probeer: dapg accounts-sync"

	mv -f -- "$DAPG_ACCOUNTS/$old" "$DAPG_ACCOUNTS/$new" 2>/dev/null
	rm -f -- "${FILES:?}/${old:?}"
	account_record_da "$new"; kv_set "$(account_file "$new")" held no
	kv_set "$(account_file "$new")" suspended "$([ "$(kv_get "$DA_DIR/data/users/$new/user.conf" suspended)" = yes ] && echo yes || echo no)"
	account_logins "$new" "$(account_suspended "$new" && echo NOLOGIN || echo LOGIN)" || warn "de blokkade van $new kon niet worden bijgewerkt"
	log "PostgreSQL van $old overgezet naar $new"
	say "PostgreSQL van $old staat nu op naam van $new:"
	while IFS=$'\t' read -r kind was now; do
		case $kind:$was in
			DATABASE:*)   say "  database   $was -> $now";;
			ROLE:*.*)     ;;
			ROLE:*)       say "  gebruiker  $was -> $now (zelfde wachtwoord)";;
		esac
	done <<< "$list"
	say "Pas dit ook aan in de instellingen van de websites (bijvoorbeeld DB_DATABASE en DB_USERNAME in .env);"
	say "met de oude namen kunnen ze niet meer verbinden."
}

account_connections() { # account true|false
	broker postgres -v acct="acct.$1" -v on="$2" <<-'SQL'
	SELECT format('ALTER DATABASE %I ALLOW_CONNECTIONS %s', d.datname, :'on') FROM pg_database d JOIN pg_auth_members m ON m.roleid = d.datdba
		JOIN pg_roles a ON a.oid = m.member WHERE a.rolname = :'acct' AND position('.' IN d.datname) = 0 \gexec
	SELECT pg_terminate_backend(s.pid) FROM pg_stat_activity s JOIN pg_database d ON d.oid = s.datid JOIN pg_auth_members m ON m.roleid = d.datdba
		JOIN pg_roles a ON a.oid = m.member WHERE NOT :'on'::boolean AND a.rolname = :'acct' \g /dev/null
	SQL
}

# ------------------------------------------------------------------ extensies -
# Alleen extensies die PostgreSQL zelf veilig acht voor een database-eigenaar.
ext_list() { # account database -> JSON
	need_db "$1" "$2"
	broker "$2" <<-'SQL'
	SELECT coalesce(json_agg(json_build_object('name', name, 'installed', installed_version,
		'version', default_version, 'comment', comment) ORDER BY installed_version IS NULL, name), '[]'::json)
	FROM pg_available_extensions x WHERE name <> 'plpgsql' AND (installed_version IS NOT NULL OR
		EXISTS (SELECT FROM pg_available_extension_versions v WHERE v.name = x.name AND v.version = x.default_version AND v.trusted))
	SQL
}
ext_enable() { # account database extensie
	need_db "$1" "$2"
	[[ $3 =~ ^[a-z][a-z0-9_-]{0,40}$ ]] || die "ongeldige extensienaam"
	broker "$2" -v own="own.$2" -v e="$3" <<-'SQL' || die "extensie $3 aanzetten mislukt"
	SET ROLE :"own";
	CREATE EXTENSION IF NOT EXISTS :"e" SCHEMA public;
	SQL
}
# Heeft een klant pgvector zelf weggegooid, dan kan de beheerder hem terugzetten.
vector_enable() { # database
	need_root; detect_os; layout "$(state MAJOR)"
	pg_super "$1" <<< 'CREATE EXTENSION IF NOT EXISTS vector SCHEMA public;'
}
