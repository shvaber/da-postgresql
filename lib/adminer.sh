# shellcheck shell=bash
# dapg - Adminer: databases beheren in de browser, zoals phpMyAdmin bij MySQL.
#
# Adminer staat als webapp van CustomBuild in /var/www/html/dapg-adminer. Via
# custom/webapps.list zet CustomBuild het onder elke website als /dapg-adminer,
# net als phpMyAdmin en Roundcube. Een eigen naam, omdat klanten zelf vaak een
# map of bestand "adminer" hebben en nginx op het begin van het pad kiest.
# In de webmap staat alleen een startbestand. Adminer zelf en de regels wie er
# in mag (web/adminer-plugins.php) staan in /var/lib/dapg/adminer, buiten
# bereik van de website; het startbestand stopt als die regels ontbreken.
#
# Inloggen kan alleen met één klik vanuit DirectAdmin. Het account krijgt dan
# een tijdelijke rol sso.<account> (met een punt, dus nooit door een klant te
# kiezen) met dezelfde rechten als zijn eigen gebruikers:
#   - lid van own.<database> voor elke database van het account;
#   - lid van dapg.adminer, die alleen mag verbinden met de database postgres,
#     waar Adminer de lijst met databases ophaalt;
#   - VALID UNTIL: na ADMINER_HOURS uur kan de rol niet meer inloggen en ruimt
#     het onderhoud hem op.
# De rol hangt aan acct.<account>. Blokkeren en verwijderen van het account
# nemen hem dus mee, net als de gewone gebruikers.

ADMINER_VERSION=6.3.3
ADMINER_SHA256=3ee6992bb46e04472c8f1d6e9282791a753b9db5c01182145fc763720795b24b
ADMINER_APP=dapg-adminer
ADMINER_DIR=/var/www/html/$ADMINER_APP
ADMINER_HOME=$DAPG_VAR/adminer
ADMINER_GROUP=dapg.adminer
WEBAPPS_LIST=$CB_DIR/custom/webapps.list
SSO_CONNECTIONS=3

adminer_download_url() {
	printf 'https://github.com/vrana/adminer/releases/download/v%s/adminer-%s.php' "$ADMINER_VERSION" "$ADMINER_VERSION"
}

# Adres waar de klant terechtkomt: de hostnaam van de server, want daarvoor
# heeft DirectAdmin altijd een certificaat.
adminer_site() {
	local host scheme=https
	host=$("$DA_BIN" config-get servername 2>/dev/null)
	[ -n "$host" ] || host=$(hostname -f 2>/dev/null)
	[ "$("$DA_BIN" config-get ssl 2>/dev/null)" = 0 ] && scheme=http
	printf '%s://%s/%s/' "$scheme" "$host" "$ADMINER_APP"
}

# Van ons: de map bestaat niet, is leeg, of heeft ons startbestand.
adminer_ours() {
	[ ! -e "$ADMINER_DIR" ] || [ -z "$(ls -A "$ADMINER_DIR" 2>/dev/null)" ] ||
		grep -qs '^// Beheerd door de DirectAdmin-plugin dapg' "$ADMINER_DIR/index.php"
}
adminer_file_ok() { [ -f "$1" ] && [ "$(sha256sum < "$1" | cut -d' ' -f1)" = "$ADMINER_SHA256" ]; }
adminer_complete() {
	adminer_file_ok "$ADMINER_HOME/adminer.php" && [ -f "$ADMINER_HOME/adminer-plugins.php" ] &&
		grep -qs '^// Beheerd door de DirectAdmin-plugin dapg' "$ADMINER_DIR/index.php" && webapps_has
}

# Eigen instellingen van de beheerder die CustomBuild in plaats van
# webapps.list gebruikt. Dan komt /dapg-adminer er niet vanzelf in.
adminer_alias_override() {
	local f
	for f in ap2/conf/extra/httpd-alias.conf nginx/conf/webapps.conf nginx_reverse/conf/webapps.conf \
		openlitespeed/conf/httpd-alias.conf litespeed/conf/httpd-alias.conf; do
		[ -e "$CB_DIR/custom/$f" ] && { printf '%s' "$CB_DIR/custom/$f"; return 0; }
	done
	return 1
}

webapps_has() { grep -qx "$ADMINER_APP=$ADMINER_APP" "$WEBAPPS_LIST" 2>/dev/null; }
webapps_add() {
	webapps_has && return 0
	mkdir -p "${WEBAPPS_LIST%/*}"
	# Een regel van de beheerder zonder regeleinde eerst afmaken.
	[ -s "$WEBAPPS_LIST" ] && [ -n "$(tail -c 1 "$WEBAPPS_LIST")" ] && echo >> "$WEBAPPS_LIST"
	echo "$ADMINER_APP=$ADMINER_APP" >> "$WEBAPPS_LIST"
}
webapps_remove() {
	webapps_has || return 0
	local tmp
	tmp=$(mktemp "$WEBAPPS_LIST.XXXXXX") || return 1
	grep -vx "$ADMINER_APP=$ADMINER_APP" "$WEBAPPS_LIST" > "$tmp"
	if [ -s "$tmp" ]; then chmod --reference="$WEBAPPS_LIST" "$tmp"; mv -f "$tmp" "$WEBAPPS_LIST"
	else rm -f "$tmp" "$WEBAPPS_LIST"; fi
}

# Installeren en bijwerken: steeds dezelfde stappen, dus ook om te herstellen.
adminer_install() {
	need_root; is_active || return 0
	[ "$(conf ADMINER)" = yes ] || { say "Adminer staat uit (ADMINER=no)."; return 0; }
	[ -d "$CB_DIR" ] || { warn "CustomBuild niet gevonden; Adminer is niet geïnstalleerd"; return 1; }
	if ! adminer_ours; then
		warn "$ADMINER_DIR bestaat al en is niet van deze plugin; Adminer is niet geïnstalleerd"; return 1
	fi
	local tmp f
	if ! adminer_file_ok "$ADMINER_HOME/adminer.php"; then
		step "Adminer $ADMINER_VERSION installeren"
		tmp=$(mktemp -d) || return 1
		if ! curl -fsSL -m 120 -o "$tmp/adminer.php" "$(adminer_download_url)"; then
			rm -rf "$tmp"; warn "Adminer downloaden van github.com is mislukt"; return 1
		fi
		if ! adminer_file_ok "$tmp/adminer.php"; then
			rm -rf "$tmp"; warn "de download van Adminer klopt niet met de bekende controlesom; niet geïnstalleerd"; return 1
		fi
		install -d -m 0755 -o root -g root "$ADMINER_HOME"
		install -m 0644 -o root -g root "$tmp/adminer.php" "$ADMINER_HOME/adminer.php"
		rm -rf "$tmp"
	fi
	# Eerst de regels, dan pas het startbestand dat ze nodig heeft.
	install -d -m 0755 -o root -g root "$ADMINER_HOME" "$ADMINER_DIR"
	for f in "$ADMINER_HOME/adminer-plugins.php" "$ADMINER_DIR/index.php"; do
		if [ "${f##*/}" = index.php ]; then cat "$DAPG_HOME/web/adminer-index.php"
		else sed "s/@PORT@/$(state PORT)/" "$DAPG_HOME/web/adminer-plugins.php"; fi > "$f.new" &&
			chmod 0644 "$f.new" && mv -f "$f.new" "$f" || { rm -f "$f.new"; warn "$f schrijven mislukt"; return 1; }
	done

	pg_super postgres -v g="$ADMINER_GROUP" -v b="$DAPG_USER" <<-'SQL' || { warn "rol voor Adminer aanmaken mislukt"; return 1; }
	SELECT format('CREATE ROLE %I NOLOGIN', :'g') WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = :'g') \gexec
	GRANT CONNECT ON DATABASE postgres TO :"g";
	GRANT :"g" TO :"b" WITH ADMIN OPTION;
	SQL

	if ! webapps_has; then
		webapps_add || { warn "$WEBAPPS_LIST bijwerken mislukt"; return 1; }
		step "Webserver bijwerken voor /$ADMINER_APP (da build rewrite_confs)"
		cb_run rewrite_confs > /dev/null || { warn "da build rewrite_confs is mislukt; probeer het zelf opnieuw"; return 1; }
	fi
	state_set ADMINER "$ADMINER_VERSION"
	state_set ADMINER_URL "$(adminer_site)"
	chmod 0644 "$DAPG_STATE"
	local o; o=$(adminer_alias_override) &&
		warn "CustomBuild gebruikt $o in plaats van webapps.list; zet /$ADMINER_APP daar zelf bij (zie de README)"
	say "Adminer $ADMINER_VERSION staat klaar op $(state ADMINER_URL)"
	log "Adminer $ADMINER_VERSION geïnstalleerd"
	return 0
}

adminer_remove() {
	need_root
	local a
	if is_installed && broker postgres <<< 'SELECT 1' > /dev/null 2>&1; then
		while IFS= read -r a; do
			[ -n "$a" ] || continue
			(sso_drop "$a") || warn "tijdelijke login van $a kon niet weg"
		done < <(broker postgres <<< "SELECT substr(rolname, 5) FROM pg_roles WHERE left(rolname, 4) = 'sso.'")
		pg_super postgres -v g="$ADMINER_GROUP" <<-'SQL' > /dev/null 2>&1
		SELECT format('REVOKE CONNECT ON DATABASE postgres FROM %I', :'g') FROM pg_roles WHERE rolname = :'g' \gexec
		SELECT format('DROP ROLE %I', :'g') FROM pg_roles WHERE rolname = :'g' \gexec
		SQL
	fi
	if webapps_has; then
		webapps_remove
		[ ! -d "$CB_DIR" ] || cb_run rewrite_confs > /dev/null || warn "da build rewrite_confs is mislukt; /$ADMINER_APP verdwijnt bij de volgende keer"
	fi
	if adminer_ours; then rm -rf -- "${ADMINER_DIR:?}"; fi
	rm -rf -- "${ADMINER_HOME:?}"
	[ ! -f "$DAPG_STATE" ] || { state_set ADMINER ""; state_set ADMINER_URL ""; }
	return 0
}

# Voor de checklist vooraf.
adminer_check() {
	local o
	if [ "$(conf ADMINER)" != yes ]; then check ok Adminer "staat uit (ADMINER=no)"
	elif [ ! -d "$CB_DIR" ]; then check let Adminer "CustomBuild niet gevonden; Adminer wordt overgeslagen"
	elif ! adminer_ours; then check let Adminer "$ADMINER_DIR bestaat al en is niet van deze plugin; Adminer wordt overgeslagen"
	elif ! curl -fsSIL -m 10 -o /dev/null "$(adminer_download_url)"; then check let Adminer "github.com niet bereikbaar; Adminer wordt overgeslagen"
	elif o=$(adminer_alias_override); then check let Adminer "CustomBuild gebruikt $o in plaats van webapps.list; zet /$ADMINER_APP daar zelf bij"
	else check ok Adminer "versie $ADMINER_VERSION als /$ADMINER_APP; klanten loggen in met één klik vanuit DirectAdmin"; fi
}

# ------------------------------------------------------- inloggen met één klik
sso_role() { printf 'sso.%s' "$1"; }

# Maakt of vernieuwt de tijdelijke login. Uitvoer: JSON voor de klantpagina.
sso_open() { # account [database]
	local a=$1 db=${2:-} r pw v dbs until url
	need_active "$a"
	url=$(state ADMINER_URL)
	[ -n "$url" ] || die "Adminer is op deze server niet geïnstalleerd; neem contact op met de beheerder"
	account_lock "$a"
	dbs=$(list_dbs "$a") || die "PostgreSQL is nu niet bereikbaar"
	[ -n "$dbs" ] || die "maak eerst een database aan"
	if [ -n "$db" ]; then grep -qxF -- "$db" <<< "$dbs" || die "database $db bestaat niet binnen dit account"
	else db=$(head -n 1 <<< "$dbs"); fi
	r=$(sso_role "$a")
	pw=$(random_token 32)
	v=$(printf '%s' "$pw" | make_verifier) && is_verifier "$v" || die "inloggen voorbereiden mislukt"
	until=$(date -u -d "+$(conf ADMINER_HOURS) hours" '+%Y-%m-%d %H:%M:%S+00')
	PW=$v broker postgres -v acct="acct.$a" -v r="$r" -v g="$ADMINER_GROUP" -v n="$SSO_CONNECTIONS" -v until="$until" <<-'SQL' > /dev/null ||
	\getenv pw PW
	BEGIN;
	SELECT format('CREATE ROLE %I NOLOGIN', :'r') WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = :'r') \gexec
	ALTER ROLE :"r" LOGIN CONNECTION LIMIT :n PASSWORD :'pw' VALID UNTIL :'until';
	GRANT :"r" TO :"acct";
	GRANT :"g" TO :"r";
	-- Precies de databases van het account, ook als er sinds de vorige keer iets veranderde.
	SELECT format('REVOKE %I FROM %I', o.rolname, :'r') FROM pg_auth_members m
		JOIN pg_roles o ON o.oid = m.roleid JOIN pg_roles u ON u.oid = m.member
		WHERE u.rolname = :'r' AND left(o.rolname, 4) = 'own.' AND NOT EXISTS (
			SELECT FROM pg_auth_members x JOIN pg_roles y ON y.oid = x.member WHERE x.roleid = o.oid AND y.rolname = :'acct') \gexec
	SELECT format('GRANT %I TO %I', o.rolname, :'r'), format('ALTER ROLE %I IN DATABASE %I SET role = %L', :'r', d.datname, o.rolname)
		FROM pg_database d JOIN pg_roles o ON o.oid = d.datdba JOIN pg_auth_members m ON m.roleid = o.oid
		JOIN pg_roles y ON y.oid = m.member WHERE y.rolname = :'acct' AND position('.' IN d.datname) = 0 \gexec
	COMMIT;
	SQL
		die "inloggen voorbereiden mislukt"
	log "Adminer: login voor $a"
	printf '{"url":%s,"user":%s,"password":%s,"db":%s,"until":%s,"hours":%d}\n' "$(json_str "$url")" "$(json_str "$r")" \
		"$(json_str "$pw")" "$(json_str "$db")" "$(json_str "$until")" "$(conf ADMINER_HOURS)"
}

# Wat de rol toch zelf maakte (na "RESET role" in Adminer), gaat naar de database.
sso_drop() { # account
	local r db dbs
	r=$(sso_role "$1")
	role_exists "$r" || return 0
	broker postgres -v u="$r" <<-'SQL' || return 1
	ALTER ROLE :"u" NOLOGIN;
	SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE usename = :'u' \g /dev/null
	SQL
	dbs=$(list_dbs "$1") || return 1
	while IFS= read -r db; do [ -z "$db" ] || hand_over "$r" "$db"; done <<< "$dbs"
	broker postgres -v u="$r" <<< 'DROP ROLE :"u";'
}

sso_expire() {
	local a
	while IFS= read -r a; do
		is_account "$a" || continue
		(sso_drop "$a") || alert "de tijdelijke Adminer-login van $a kon niet worden opgeruimd"
	done < <(broker postgres <<< "SELECT substr(rolname, 5) FROM pg_roles WHERE left(rolname, 4) = 'sso.' AND (rolvaliduntil IS NULL OR rolvaliduntil < now())")
}
