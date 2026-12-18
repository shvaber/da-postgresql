# shellcheck shell=bash
# dapg - serverlaag: installeren, bijwerken en upgraden van PostgreSQL en pgvector.

DA_BIN=$DA_DIR/directadmin
SOCKET_DIR=/run/postgresql

# Waar hoort versie $1 te staan? Zet de L_-variabelen.
layout() {
	L_MAJOR=$1
	if [ "$OS_FAMILY" = rhel ]; then
		L_BIN=/usr/pgsql-$1/bin
		L_DATA=/var/lib/pgsql/$1/data
		L_ETC=$L_DATA
		L_CONF=$L_DATA/dapg.conf
		L_SERVICE=postgresql-$1
		L_PKG_SERVER=postgresql$1-server
		L_PKG_VECTOR=pgvector_$1
		L_PKGS="postgresql$1 postgresql$1-libs postgresql$1-server postgresql$1-contrib pgvector_$1"
	else
		L_BIN=/usr/lib/postgresql/$1/bin
		L_DATA=/var/lib/postgresql/$1/dapg
		L_ETC=/etc/postgresql/$1/dapg
		L_CONF=$L_ETC/conf.d/dapg.conf
		L_SERVICE=postgresql@$1-dapg
		L_PKG_SERVER=postgresql-$1
		L_PKG_VECTOR=postgresql-$1-pgvector
		L_PKGS="postgresql-$1 postgresql-client-$1 postgresql-$1-pgvector"
	fi
	L_HBA=$L_ETC/pg_hba.conf
}

# Superuser via de lokale socket. SQL komt van stdin.
pg_super() { # database [psql-opties]
	local db=$1; shift
	(cd / && PGOPTIONS='-c search_path=pg_catalog -c client_min_messages=warning' \
		runuser -u postgres -- "$L_BIN/psql" -X -q -A -t -v ON_ERROR_STOP=1 \
		-h "$SOCKET_DIR" -p "$(state PORT)" -d "$db" "$@")
}

# ------------------------------------------------------------ pakketbronnen ---
# Alleen onze eigen pakketten zijn zichtbaar vanuit deze bron. Zonder die
# beperking kiest "da build php_pgsql" op AlmaLinux ineens postgresql18-devel
# als leverancier van libpq-devel, en dat is daar niet te installeren.
write_repo() { # versies...
	local v
	if [ "$OS_FAMILY" = rhel ]; then
		local key=/etc/pki/rpm-gpg/RPM-GPG-KEY-DAPG tmp
		install -m 0644 "$DAPG_HOME/keys/pgdg-rpm-$OS_ARCH.asc" "$key" || return 1
		tmp=$(mktemp) || return 1
		echo "# Beheerd door de DirectAdmin-plugin dapg. Wijzigingen worden overschreven." > "$tmp"
		for v in "$@"; do
			cat >> "$tmp" <<-REPO

			[dapg-pgdg$v]
			name=PostgreSQL $v (dapg)
			baseurl=https://download.postgresql.org/pub/repos/yum/$v/redhat/rhel-$OS_MAJOR-$OS_ARCH
			enabled=1
			gpgcheck=1
			gpgkey=file://$key
			module_hotfixes=1
			skip_if_unavailable=1
			includepkgs=postgresql$v,postgresql$v-libs,postgresql$v-server,postgresql$v-contrib,pgvector_$v
			REPO
		done
		install -m 0644 "$tmp" /etc/yum.repos.d/dapg.repo; rm -f "${tmp:?}"
		return 0
	fi

	if foreign_apt_source; then
		say "Er staat al een bron van apt.postgresql.org op deze server; die gebruiken we ongewijzigd."
		rm -f /etc/apt/sources.list.d/dapg.list /etc/apt/preferences.d/dapg
	else
		local names="postgresql-common postgresql-common-dev postgresql-client-common libpq5 libpq-dev"
		for v in "$@"; do names+=" postgresql-$v postgresql-client-$v postgresql-$v-pgvector"; done
		install -m 0644 "$DAPG_HOME/keys/pgdg-apt.asc" /usr/share/keyrings/dapg-pgdg.asc || return 1
		echo "deb [signed-by=/usr/share/keyrings/dapg-pgdg.asc] https://apt.postgresql.org/pub/repos/apt $OS_CODENAME-pgdg main" \
			> /etc/apt/sources.list.d/dapg.list
		cat > /etc/apt/preferences.d/dapg <<-PIN
		Explanation: Beheerd door de DirectAdmin-plugin dapg.
		Package: *
		Pin: release o=apt.postgresql.org
		Pin-Priority: -1

		Package: $names
		Pin: release o=apt.postgresql.org
		Pin-Priority: 500
		PIN
	fi
	apt-get -qq update
}

foreign_apt_source() {
	local f
	for f in /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; do
		[ -f "$f" ] && [ "${f##*/}" != dapg.list ] || continue
		grep -qE '^[^#]*apt\.postgresql\.org' "$f" || continue
		# Een uitgeschakelde bron telt niet.
		case $f in *.sources) ! grep -qiE '^Enabled:[[:space:]]*(no|false|0)' "$f" || continue;; esac
		return 0
	done
	return 1
}

repo_url() { # versie
	if [ "$OS_FAMILY" = rhel ]; then
		echo "https://download.postgresql.org/pub/repos/yum/$1/redhat/rhel-$OS_MAJOR-$OS_ARCH/repodata/repomd.xml"
	else
		echo "https://apt.postgresql.org/pub/repos/apt/dists/$OS_CODENAME-pgdg/Release"
	fi
}

pkg_install() {
	if [ "$OS_FAMILY" = rhel ]; then
		local v=$L_MAJOR rc
		# Alleen wat wij zelf toevoegen, halen we straks uit het zoekpad.
		rpm -q "postgresql$v-libs" > /dev/null 2>&1 || state_set OWN_LIBS "$(state OWN_LIBS) $v"
		dnf -y -q --setopt=install_weak_deps=False install "$@"; rc=$?
		keep_system_libpq
		return $rc
	else
		# Voorkom dat het pakket zelf een cluster "main" aanmaakt; wij maken een
		# eigen cluster. Het bestand bestaat alleen tijdens de installatie.
		local drop=/etc/postgresql-common/createcluster.d/zz-dapg.conf rc
		mkdir -p "${drop%/*}"
		echo "create_main_cluster = false" > "$drop"
		DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l apt-get -y -qq install "$@"; rc=$?
		rm -f "${drop:?}"
		return $rc
	fi
}

# De pakketten van postgresql.org zetten hun eigen libpq vooraan voor álle
# programma's op de server. De psql van het systeem en de PHP-extensies geven dan
# bij elke start een waarschuwing. PostgreSQL zelf heeft die regel niet nodig (de
# programma's hebben een eigen zoekpad), dus onze regel gaat eruit.
keep_system_libpq() {
	[ "$OS_FAMILY" = rhel ] && have update-alternatives || return 0
	local v f changed=no
	for v in $(state OWN_LIBS); do
		is_uint "$v" || continue
		f=/usr/pgsql-$v/share/postgresql-$v-libs.conf
		if update-alternatives --display pgsql-ld-conf 2>/dev/null | grep -qF "$f "; then
			update-alternatives --remove pgsql-ld-conf "$f" && changed=yes
		fi
	done
	[ $changed = no ] || ldconfig
}
pkg_update() {
	if [ "$OS_FAMILY" = rhel ]; then
		local rc
		dnf -y -q --refresh upgrade "$@"; rc=$?
		keep_system_libpq
		return $rc
	else
		apt-get -qq update &&
		DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l apt-get -y -qq install --only-upgrade "$@"
	fi
}

pkg_version() { # geïnstalleerde versie, leeg als het ontbreekt
	if [ "$OS_FAMILY" = rhel ]; then
		rpm -q --qf '%{VERSION}-%{RELEASE}' "$1" 2>/dev/null | grep -v 'not installed'
	else
		dpkg-query -W -f='${db:Status-Abbrev}${Version}' "$1" 2>/dev/null | sed -n 's/^ii *//p'
	fi
}

refresh_index() { # alleen onze eigen bron, dus snel
	if [ "$OS_FAMILY" = rhel ]; then
		dnf -q --disablerepo='*' --enablerepo='dapg-*' --refresh makecache > /dev/null 2>&1
	elif [ -f /etc/apt/sources.list.d/dapg.list ]; then
		apt-get -qq update -o Dir::Etc::sourcelist=/etc/apt/sources.list.d/dapg.list \
			-o Dir::Etc::sourceparts=- -o APT::Get::List-Cleanup=0 > /dev/null 2>&1
	else
		apt-get -qq update > /dev/null 2>&1
	fi || warn "de pakketbron van postgresql.org is nu niet bereikbaar"
}
pkg_offered() { # nieuwste versie in de pakketbron
	if [ "$OS_FAMILY" = rhel ]; then
		# dnf 4 sluit elke regel zelf al af; lege regels dus overslaan.
		dnf -q --disablerepo='*' --enablerepo='dapg-*' repoquery --latest-limit=1 --qf '%{version}-%{release}\n' "$1" 2>/dev/null | grep . | tail -n 1
	else
		apt-cache policy "$1" 2>/dev/null | sed -n 's/^ *Candidate: //p' | grep -v '(none)'
	fi
}

short_version() { sed -E 's/^([0-9]+(\.[0-9]+)*).*/\1/' <<< "$1"; }

# ------------------------------------------------------- wat staat er al? -----
port_in_use() {
	[ -e "$SOCKET_DIR/.s.PGSQL.$1" ] && return 0
	(exec 3<> "/dev/tcp/127.0.0.1/$1") 2>/dev/null && return 0
	in_list "$1" "$(configured_ports)"
}

# Poorten van PostgreSQL-installaties die (nog) stilstaan, horen ook bezet te zijn.
configured_ports() {
	local d p
	if [ "$OS_FAMILY" = debian ]; then
		have pg_lsclusters && pg_lsclusters -h | awk '{print $3}'
		return
	fi
	for d in /var/lib/pgsql/data /var/lib/pgsql/*/data; do
		[ -f "$d/PG_VERSION" ] || continue
		p=$(sed -nE 's/^[[:space:]]*port[[:space:]]*=[[:space:]]*([0-9]+).*/\1/p' "$d/postgresql.conf" "$d/dapg.conf" 2>/dev/null | tail -n 1)
		echo "${p:-5432}"
	done
}

free_port() {
	local p
	for p in $(seq 5432 5460); do port_in_use "$p" || { echo "$p"; return 0; }; done
	return 1
}

# Controles vooraf. Verandert niets aan de server.
# Debian en Ubuntu: draait dezelfde hoofdversie hier al voor iets anders, dan zou
# installeren die PostgreSQL bijwerken en herstarten. Op RHEL zijn de pakketten en
# mappen van het systeem en van postgresql.org gescheiden.
used_elsewhere() { # hoofdversie
	[ "$OS_FAMILY" = debian ] || return 1
	find "/etc/postgresql/$1" -mindepth 1 -maxdepth 1 -type d ! -name dapg 2>/dev/null | grep -q .
}

# Wat een eerdere, mislukte installatie van ons achterliet. Het merkteken wordt
# alleen gezet nadat is vastgesteld dat de map nog leeg was; er staat dus nooit
# data van een ander in, en ook geen data van klanten.
clear_partial() { # hoofdversie
	layout "$1"
	systemctl stop "$L_SERVICE" 2>/dev/null; systemctl disable -q "$L_SERVICE" 2>/dev/null
	if [ "$OS_FAMILY" = rhel ]; then rm -rf -- "${L_DATA:?}"
	elif [ -e "$L_ETC" ]; then pg_dropcluster --stop "$1" dapg || return 1; fi
}

preflight() {
	local major=$1 bad=0 n
	layout "$major"
	in_list "$major" "$PG_SUPPORTED" || { err "PostgreSQL $major wordt niet ondersteund (wel: $PG_SUPPORTED)"; bad=1; }
	[ -d /run/systemd/system ] || { err "systemd is nodig"; bad=1; }
	[ -x /usr/local/bin/php ] || { err "/usr/local/bin/php ontbreekt; bouw eerst PHP met CustomBuild"; bad=1; }
	if [ -x /usr/local/bin/php ] && ! /usr/local/bin/php -n -r \
		'exit(PHP_VERSION_ID >= 70400 && function_exists("json_decode") && function_exists("hash_hmac") && function_exists("proc_open") ? 0 : 1);'; then
		err "/usr/local/bin/php moet PHP 7.4 of hoger zijn, met json en hash ingebouwd"; bad=1
	fi
	have curl || { err "curl ontbreekt"; bad=1; }

	if [ -x "$DA_BIN" ]; then
		n=$("$DA_BIN" version 2>/dev/null | grep -oE '1\.[0-9]{3,}' | head -n 1)
		if [ -n "$n" ] && [ "${n#1.}" -lt 689 ]; then
			err "DirectAdmin $n is te oud; 1.689 of nieuwer is nodig"; bad=1
		fi
		if [ "$("$DA_BIN" config-get plugins_allowed_run_as 2>/dev/null)" = 0 ]; then
			err "plugins_allowed_run_as staat uit in directadmin.conf; deze plugin heeft dat nodig"; bad=1
		fi
	else
		err "DirectAdmin is niet gevonden in $DA_DIR"; bad=1
	fi

	if ! is_installed; then
		if used_elsewhere "$major"; then
			err "PostgreSQL $major draait hier al voor iets anders en zou door de installatie worden herstart."
			err "kies een andere versie met: dapg set PG_MAJOR <$PG_SUPPORTED>"
			bad=1
		fi
		if [ "$OS_FAMILY" = rhel ] && [ "$(state INSTALLING)" != "$major" ] && [ -n "$(ls -A "$L_DATA" 2>/dev/null)" ]; then
			err "er staat al een PostgreSQL $major in $L_DATA die niet van deze plugin is."
			err "die blijft onaangeroerd; kies een andere versie met: dapg set PG_MAJOR <$PG_SUPPORTED>"
			bad=1
		fi
		if [ "$OS_FAMILY" = debian ] && [ "$(state INSTALLING)" != "$major" ] && [ -e "$L_ETC" ]; then
			err "er bestaat al een cluster $major/dapg dat niet bij deze installatie hoort"; bad=1
		fi
		n=$(df -Pm /var/lib 2>/dev/null | awk 'NR==2 {print $4}')
		if [ -n "$n" ] && [ "$n" -lt 1500 ]; then
			err "te weinig ruimte in /var/lib: $n MB vrij, 1500 MB nodig"; bad=1
		fi
	fi
	if ! curl -fsSI -m 20 -o /dev/null "$(repo_url "$major")"; then
		err "PostgreSQL $major is niet beschikbaar voor dit systeem, of postgresql.org is onbereikbaar"; bad=1
	fi
	[ $bad -eq 0 ] || return 1

	if ! is_installed; then
		[ -d "$DA_DIR/plugins/postgresql" ] &&
			say "De oude plugin 'postgresql' is aanwezig en blijft gewoon werken."
		for n in $(configured_ports | sort -un); do
			say "Er is al een PostgreSQL op poort $n; die blijft onaangeroerd. Wij nemen een vrije poort."
		done
	fi
	return 0
}

# ------------------------------------------------------------- configuratie ---
write_pg_conf() { # versie poort
	layout "$1"
	cat > "$L_CONF" <<-CONF
	# Beheerd door de DirectAdmin-plugin dapg; wordt bij elke wijziging herschreven.
	# Eigen instellingen: gebruik ALTER SYSTEM SET ..., die gaan hierboven.
	$([ "$OS_FAMILY" = rhel ] && echo "port = $2" || echo "# de poort staat in postgresql.conf, daar verwachten de Debian-hulpmiddelen hem")
	listen_addresses = 'localhost'
	password_encryption = 'scram-sha-256'
	max_connections = $(conf MAX_CONNECTIONS)
	reserved_connections = 10
	temp_file_limit = '$(conf TEMP_FILE_LIMIT)'
	idle_in_transaction_session_timeout = '15min'
	CONF
	chown postgres:postgres "$L_CONF"; chmod 0644 "$L_CONF"
	if [ "$OS_FAMILY" = rhel ] && ! grep -q "^include_if_exists = 'dapg.conf'" "$L_DATA/postgresql.conf"; then
		printf "\n# Toegevoegd door de DirectAdmin-plugin dapg\ninclude_if_exists = 'dapg.conf'\n" >> "$L_DATA/postgresql.conf"
	fi

	cat > "$L_ETC/dapg_hba.conf" <<-HBA
	# Beheerd door de DirectAdmin-plugin dapg. Alleen lokale verbindingen.
	local   all   postgres                  peer
	local   all   $DAPG_USER                      peer
	local   all   all                       scram-sha-256
	host    all   all       127.0.0.1/32    scram-sha-256
	host    all   all       ::1/128         scram-sha-256
	HBA
	chown postgres:postgres "$L_ETC/dapg_hba.conf"; chmod 0640 "$L_ETC/dapg_hba.conf"
	if ! grep -q '^include_if_exists "dapg_hba.conf"' "$L_HBA"; then
		local tmp; tmp=$(mktemp "$L_HBA.XXXXXX") || return 1
		{ printf '# Toegevoegd door de DirectAdmin-plugin dapg\ninclude_if_exists "dapg_hba.conf"\n\n'; cat "$L_HBA"; } > "$tmp"
		chown --reference="$L_HBA" "$tmp"; chmod --reference="$L_HBA" "$tmp"; mv -f "$tmp" "$L_HBA"
	fi
}

wait_ready() { # versie poort
	layout "$1"
	local i
	for ((i = 0; i < 60; i++)); do
		"$L_BIN/pg_isready" -q -h "$SOCKET_DIR" -p "$2" && return 0
		sleep 0.5
	done
	return 1
}

show_service_log() {
	journalctl -u "$1" -n 15 --no-pager 2>/dev/null | sed 's/^/    /' >&2
}

bootstrap_roles() {
	pg_super postgres <<-SQL || return 1
	SELECT 'CREATE ROLE $DAPG_USER' WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '$DAPG_USER') \gexec
	-- BYPASSRLS: anders komt een database met verplichte row level security nooit
	-- in de back-up. De gereserveerde verbindingen houden beheer en hooks bereikbaar.
	ALTER ROLE $DAPG_USER LOGIN NOSUPERUSER CREATEDB CREATEROLE NOREPLICATION BYPASSRLS PASSWORD NULL;
	GRANT pg_use_reserved_connections, pg_read_all_stats TO $DAPG_USER;
	ALTER ROLE $DAPG_USER SET createrole_self_grant = 'set, inherit';
	REVOKE ALL ON DATABASE postgres, template1 FROM PUBLIC;
	GRANT CONNECT ON DATABASE postgres TO $DAPG_USER;
	SELECT 'CREATE DATABASE $TEMPLATE_DB TEMPLATE template0' WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = '$TEMPLATE_DB') \gexec
	REVOKE ALL ON DATABASE $TEMPLATE_DB FROM PUBLIC;
	ALTER DATABASE $TEMPLATE_DB IS_TEMPLATE true;
	SQL
	# pgvector mag alleen een superuser aanzetten. Door de extensie in het sjabloon
	# te zetten, heeft elke nieuwe database hem zonder dat er ooit een superuser
	# in de database van een klant hoeft te werken.
	pg_super "$TEMPLATE_DB" <<< 'CREATE EXTENSION IF NOT EXISTS vector SCHEMA public;'
}

# pgvector in alle databases gelijktrekken met de geïnstalleerde versie.
sync_vector() {
	local db n=0 rc=0
	while IFS= read -r db; do
		[ -n "$db" ] || continue
		if [ "$(pg_super "$db" <<-'SQL'
			SELECT count(*) FROM pg_extension e JOIN pg_available_extensions a ON a.name = e.extname
			WHERE e.extname = 'vector' AND e.extversion <> a.default_version
			SQL
		)" = 1 ]; then
			if pg_super "$db" <<< 'ALTER EXTENSION vector UPDATE;'; then n=$((n + 1)); else warn "pgvector bijwerken in $db mislukt"; log "pgvector bijwerken in $db mislukt"; rc=1; fi
		fi
	done < <(pg_super postgres <<< "SELECT datname FROM pg_database WHERE datallowconn AND datname <> 'template1'")
	[ $n -gt 0 ] && say "pgvector bijgewerkt in $n database(s)."
	return $rc
}

vector_version() { pg_super "$TEMPLATE_DB" <<< "SELECT extversion FROM pg_extension WHERE extname = 'vector'"; }
running_version() { pg_super postgres <<< 'SHOW server_version' | sed -E 's/^([0-9.]+).*/\1/'; }
binary_version()  { "$L_BIN/postgres" --version | sed -E 's/^[^0-9]*([0-9.]+).*/\1/'; }

# ------------------------------------------------------------- installeren ----
server_install() {
	need_root; server_lock; detect_os
	local major port
	major=$(conf PG_MAJOR)
	if is_installed; then server_update_locked; return; fi

	step "Controle vooraf voor PostgreSQL $major"
	preflight "$major" || return 1
	if [ -n "$(state INSTALLING)" ]; then
		say "Resten van de vorige poging worden eerst opgeruimd."
		clear_partial "$(state INSTALLING)" || die "opruimen van de vorige poging mislukt"
		state_set INSTALLING ""
		layout "$major"
	fi
	port=$(free_port) || die "geen vrije poort gevonden tussen 5432 en 5460"

	step "Pakketten installeren (PostgreSQL $major en pgvector)"
	write_repo "$major" || die "pakketbron instellen mislukt"
	# shellcheck disable=SC2086
	pkg_install $L_PKGS || die "installatie van de pakketten mislukt"

	step "Database aanmaken op poort $port"
	state_set INSTALLING "$major"
	if [ "$OS_FAMILY" = rhel ]; then
		PGSETUP_INITDB_OPTIONS="--data-checksums --encoding=UTF8 --locale=C.UTF-8" \
			"$L_BIN/postgresql-$major-setup" initdb || die "aanmaken van de database mislukt"
	else
		pg_createcluster -p "$port" --encoding=UTF8 --locale=C.UTF-8 "$major" dapg -- --data-checksums > /dev/null ||
			die "aanmaken van de database mislukt"
	fi
	write_pg_conf "$major" "$port" || die "configuratie schrijven mislukt"
	systemctl enable -q "$L_SERVICE"
	systemctl start "$L_SERVICE" && wait_ready "$major" "$port" || {
		show_service_log "$L_SERVICE"; die "PostgreSQL start niet"; }

	state_set PORT "$port"
	bootstrap_roles || die "inrichten van de database mislukt"
	state_set INSTALLED_AT "$(date +%F)"
	state_set SERVICE "$L_SERVICE"
	state_set DATA_DIR "$L_DATA"
	state_set BIN_DIR "$L_BIN"
	state_set MAJOR "$major"        # vanaf hier geldt het als geïnstalleerd
	state_set INSTALLING ""
	chmod 0644 "$DAPG_STATE"
	log "geïnstalleerd: PostgreSQL $major op poort $port"

	accounts_sync
	refresh_versions
	say "PostgreSQL $(running_version) met pgvector $(vector_version) draait op poort $port."
	php_extensions || warn "PostgreSQL werkt, maar de PHP-koppeling is niet gelukt. Opnieuw proberen: dapg php-extensions"
	return 0
}

# ----------------------------------------------------------------- bijwerken --
server_update() { need_root; need_installed; server_lock; detect_os; server_update_locked; }

server_update_locked() {
	layout "$(state MAJOR)"
	step "PostgreSQL $L_MAJOR en pgvector bijwerken"
	# shellcheck disable=SC2046
	write_repo $(repo_majors) || die "pakketbron instellen mislukt"
	# shellcheck disable=SC2086
	pkg_update $L_PKGS || die "bijwerken van de pakketten mislukt"
	after_packages
}

# Na een pakketupdate, ook als die via "dnf update" of "apt upgrade" liep.
after_packages() {
	layout "$(state MAJOR)"
	keep_system_libpq
	if ! systemctl is-active -q "$L_SERVICE"; then
		systemctl start "$L_SERVICE" || { show_service_log "$L_SERVICE"; die "PostgreSQL start niet"; }
	fi
	wait_ready "$L_MAJOR" "$(state PORT)" || die "PostgreSQL reageert niet"
	if [ "$(running_version)" != "$(binary_version)" ]; then
		say "Herstart om over te gaan op $(binary_version)."
		systemctl restart "$L_SERVICE" && wait_ready "$L_MAJOR" "$(state PORT)" || {
			show_service_log "$L_SERVICE"; die "PostgreSQL start niet na de update"; }
	fi
	# Eén database die niet meewerkt, maakt de update van de rest niet ongedaan.
	sync_vector || alert "pgvector kon niet in elke database worden bijgewerkt, zie $DAPG_LOG_DIR/dapg.log"
	refresh_versions
	say "PostgreSQL $(running_version), pgvector $(vector_version)."
	log "bijgewerkt: PostgreSQL $(running_version), pgvector $(vector_version)"
}

vector_update() {
	need_root; need_installed; server_lock; detect_os; layout "$(state MAJOR)"
	step "pgvector bijwerken"
	# shellcheck disable=SC2046
	write_repo $(repo_majors) || die "pakketbron instellen mislukt"
	pkg_update "$L_PKG_VECTOR" || die "bijwerken van pgvector mislukt"
	after_packages
}

repo_majors() { state MAJOR; local o; o=$(state OLD_MAJOR); [ -n "$o" ] && printf ' %s' "$o"; }

# Nieuwste versies opzoeken duurt even; de pagina's lezen daarom dit bestand.
refresh_versions() {
	layout "$(state MAJOR)"
	local tmp; tmp=$(mktemp "$DAPG_VAR/versions.XXXXXX") || return 0
	{
		printf 'PG_PACKAGE=%s\n'      "$(pkg_version "$L_PKG_SERVER")"
		printf 'PG_OFFERED=%s\n'      "$(pkg_offered "$L_PKG_SERVER")"
		printf 'VECTOR_PACKAGE=%s\n'  "$(pkg_version "$L_PKG_VECTOR")"
		printf 'VECTOR_OFFERED=%s\n'  "$(pkg_offered "$L_PKG_VECTOR")"
		printf 'CHECKED=%s\n'         "$(date '+%F %H:%M')"
	} > "$tmp"
	chmod 0644 "$tmp"; mv -f "$tmp" "$DAPG_VAR/versions"
}

# Regels voor "da build show_updates".
show_updates() {
	need_installed; detect_os; refresh_index; refresh_versions
	local f=$DAPG_VAR/versions have_v new n=0
	have_v=$(kv_get "$f" PG_PACKAGE); new=$(kv_get "$f" PG_OFFERED)
	if [ -n "$new" ] && [ "$have_v" != "$new" ]; then
		printf 'Update voor PostgreSQL: %s naar %s\n\tda build postgresql\n\n' "$have_v" "$new"; n=1
	fi
	have_v=$(kv_get "$f" VECTOR_PACKAGE); new=$(kv_get "$f" VECTOR_OFFERED)
	if [ -n "$new" ] && [ "$have_v" != "$new" ]; then
		printf 'Update voor pgvector: %s naar %s\n\tda build pgvector\n\n' "$have_v" "$new"; n=1
	fi
	[ $n -eq 1 ] || say "PostgreSQL $(state MAJOR) en pgvector zijn bijgewerkt."
}

# ------------------------------------------------- naar een nieuwe hoofdversie
server_upgrade() {
	need_root; need_installed; server_lock; detect_os
	local old new port size free
	new=$(conf PG_MAJOR); port=$(state PORT)
	if [ -n "$(state UPGRADING)" ]; then
		upgrade_settle
		if [ "$(state MAJOR)" = "$new" ]; then say "PostgreSQL $new draait, met alle gegevens."; return 0; fi
	fi
	old=$(state MAJOR)
	[ "$new" -gt "$old" ] || die "er draait $old en er is $new gekozen; kies eerst een hogere versie: dapg set PG_MAJOR <versie>"
	[ -z "$(state OLD_MAJOR)" ] || die "ruim eerst de data van PostgreSQL $(state OLD_MAJOR) op: dapg upgrade-cleanup"

	step "Controle vooraf: van PostgreSQL $old naar $new"
	layout "$new"
	curl -fsSI -m 20 -o /dev/null "$(repo_url "$new")" || die "PostgreSQL $new is niet beschikbaar voor dit systeem"
	if used_elsewhere "$new"; then die "PostgreSQL $new draait hier al voor iets anders en zou worden herstart; kies een andere versie"; fi
	if [ -n "$(ls -A "$L_DATA" 2>/dev/null)" ]; then die "$L_DATA bestaat al en is niet van deze plugin"; fi
	layout "$old"
	upgrade_connectable || return 1
	size=$(du -sm "$L_DATA" | cut -f1)
	free=$(df -Pm "${L_DATA%/*/*}" | awk 'NR==2 {print $4}')
	[ "$free" -gt $((size * 12 / 10 + 500)) ] || die "te weinig ruimte: $free MB vrij, $((size * 12 / 10 + 500)) MB nodig"
	say "De huidige data ($size MB) wordt gekopieerd; het origineel blijft staan als terugval."

	step "Pakketten voor PostgreSQL $new installeren"
	write_repo "$old" "$new" || die "pakketbron instellen mislukt"
	layout "$new"
	# shellcheck disable=SC2086
	pkg_install $L_PKGS || die "installatie van de pakketten mislukt"

	step "Data omzetten (PostgreSQL is even niet bereikbaar)"
	log "upgrade $old -> $new gestart"
	state_set UPGRADING "$new"
	if [ "$OS_FAMILY" = rhel ]; then
		upgrade_rhel "$old" "$new" "$port"
	else
		upgrade_debian "$old" "$new" "$port"
	fi || {
		layout "$old"
		log "upgrade $old -> $new mislukt"
		wait_ready "$old" "$port" || die "upgrade mislukt en PostgreSQL $old start niet; de data staat ongewijzigd in $L_DATA, zie: journalctl -u $L_SERVICE"
		state_set UPGRADING ""
		die "upgrade mislukt; PostgreSQL $old draait weer zoals daarvoor"
	}

	upgrade_adopt "$old" "$new"
	say "Statistieken opnieuw opbouwen..."
	(cd / && runuser -u postgres -- "$L_BIN/vacuumdb" -h "$SOCKET_DIR" -p "$port" --all --analyze-in-stages -q) ||
		warn "statistieken opbouwen mislukt; PostgreSQL doet dit later alsnog zelf"
	sync_vector || warn "pgvector kon niet in elke database worden bijgewerkt"
	refresh_versions
	say ""
	say "PostgreSQL $(running_version) draait op poort $port, met pgvector $(vector_version)."
	say "De data van versie $old staat er nog. Opruimen als alles goed werkt: dapg upgrade-cleanup"
}

# Vanaf hier geldt de nieuwe versie. Meteen vastleggen: er schrijven al klanten in.
upgrade_adopt() { # oud nieuw
	layout "$2"
	state_set OLD_MAJOR "$1"
	state_set SERVICE "$L_SERVICE"; state_set DATA_DIR "$L_DATA"; state_set BIN_DIR "$L_BIN"
	state_set MAJOR "$2"; state_set UPGRADING ""; chmod 0644 "$DAPG_STATE"
	log "upgrade $1 -> $2 geslaagd"
}

live_major() { # hoofdversie die nu echt antwoordt op onze poort
	local v; v=$(pg_super postgres <<< 'SHOW server_version_num' 2>/dev/null) && [ -n "$v" ] && echo $((v / 10000))
}

# Is een eerdere upgrade afgebroken (herstart, kill)? Dan telt welke versie er nu
# antwoordt, niet wat er genoteerd stond. Draait de nieuwe al, dan is die van
# kracht en wordt er niets weggegooid.
upgrade_settle() {
	local old new live
	new=$(state UPGRADING); old=$(state MAJOR)
	[ -n "$new" ] || return 0
	layout "$old"; live=$(live_major)
	case $live in
		"$new")
			say "De vorige upgrade was al overgegaan op PostgreSQL $new; die wordt nu afgerond."
			layout "$old"; systemctl disable -q "$L_SERVICE" 2>/dev/null
			layout "$new"; systemctl enable -q "$L_SERVICE"
			upgrade_adopt "$old" "$new";;
		"$old")
			layout "$new"
			if systemctl is-active -q "$L_SERVICE"; then die "PostgreSQL $new draait ook nog; stop eerst $L_SERVICE"; fi
			say "Resten van een afgebroken upgrade worden eerst opgeruimd."
			clear_partial "$new" || die "opruimen van de vorige poging mislukt"
			state_set UPGRADING "";;
		*) die "PostgreSQL antwoordt niet op poort $(state PORT); er wordt niets opgeruimd. Start eerst de juiste versie: systemctl start $L_SERVICE";;
	esac
}

# pg_upgrade weigert databases die geen verbindingen toestaan. Dat moet blijken
# vóór PostgreSQL stilgaat. Bij een klantdatabase zetten we het zelf recht.
upgrade_connectable() {
	local list
	pg_super postgres <<-'SQL'
	SELECT format('ALTER DATABASE %I ALLOW_CONNECTIONS true', d.datname) FROM pg_database d JOIN pg_roles r ON r.oid = d.datdba
	WHERE NOT d.datallowconn AND left(r.rolname, 4) = 'own.' \gexec
	SQL
	list=$(pg_super postgres <<< "SELECT string_agg(datname, ', ') FROM pg_database WHERE NOT datallowconn AND datname <> 'template0'") || die "PostgreSQL is niet bereikbaar"
	[ -z "$list" ] || { err "deze databases staan geen verbindingen toe, daardoor kan de upgrade niet: $list"; return 1; }
}

upgrade_rhel() { # oud nieuw poort
	local old=$1 new=$2 port=$3 old_bin old_data old_service opts work
	layout "$old"; old_bin=$L_BIN; old_data=$L_DATA; old_service=$L_SERVICE
	opts=$(upgrade_initdb_options "$old") || return 1
	layout "$new"
	PGSETUP_INITDB_OPTIONS=$opts "$L_BIN/postgresql-$new-setup" initdb || { rm -rf "${L_DATA:?}"; return 1; }

	work=$(mktemp -d /var/lib/pgsql/dapg-upgrade.XXXXXX); chown postgres:postgres "$work"
	upgrade_cmd() {
		(cd "$work" && runuser -u postgres -- "$L_BIN/pg_upgrade" -b "$old_bin" -B "$L_BIN" \
			-d "$old_data" -D "$L_DATA" "$@")
	}
	rollback_rhel() {
		systemctl stop "$L_SERVICE" 2>/dev/null; systemctl disable -q "$L_SERVICE" 2>/dev/null
		# De verslagen van pg_upgrade staan in de nieuwe datamap; die zijn nog nodig.
		[ ! -d "$L_DATA/pg_upgrade_output.d" ] || mv "$L_DATA/pg_upgrade_output.d" "$work/"
		rm -rf "${L_DATA:?}"
		systemctl enable -q "$old_service"; systemctl start "$old_service"
		wait_ready "$old" "$port"
		say "Details van de mislukte poging staan in $work"
	}
	systemctl stop "$old_service" || { rm -rf "${L_DATA:?}" "${work:?}"; return 1; }
	upgrade_cmd --check || { rollback_rhel; return 1; }
	upgrade_cmd --jobs="$(nproc)" || { rollback_rhel; return 1; }

	# Eigen instellingen van de beheerder verhuizen mee.
	cp -p "$old_data/postgresql.auto.conf" "$L_DATA/postgresql.auto.conf"
	cp -p "$old_data/pg_hba.conf" "$L_DATA/pg_hba.conf"
	cp -p "$old_data/pg_ident.conf" "$L_DATA/pg_ident.conf"
	write_pg_conf "$new" "$port" || { rollback_rhel; return 1; }
	systemctl disable -q "$old_service"; systemctl enable -q "$L_SERVICE"
	if ! { systemctl start "$L_SERVICE" && wait_ready "$new" "$port"; }; then
		show_service_log "$L_SERVICE"; rollback_rhel; return 1
	fi
	rm -rf "${work:?}"
	return 0
}

# De nieuwe database moet dezelfde tekenset, sortering en controlegetallen hebben.
upgrade_initdb_options() { # oud
	layout "$1"
	local enc coll ctype sums
	IFS='|' read -r enc coll ctype < <(pg_super postgres <<-'SQL'
		SELECT pg_encoding_to_char(encoding), datcollate, datctype FROM pg_database WHERE datname = 'template0'
		SQL
	)
	[ -n "$enc" ] || { err "instellingen van de huidige database niet te lezen"; return 1; }
	sums=--no-data-checksums
	[ "$(pg_super postgres <<< 'SHOW data_checksums')" = on ] && sums=--data-checksums
	# Voor 18 bestaat --no-data-checksums niet; daar is "uit" al de standaard.
	if [ "$sums" = --no-data-checksums ] && [ "$(conf PG_MAJOR)" -lt 18 ]; then sums=""; fi
	echo "$sums --encoding=$enc --lc-collate=$coll --lc-ctype=$ctype"
}

upgrade_debian() { # oud nieuw poort
	rollback_debian() {
		if [ -e "/etc/postgresql/$2/dapg" ]; then pg_dropcluster --stop "$2" dapg; fi
		pg_conftool "$1" dapg set port "$3"
		echo auto > "/etc/postgresql/$1/dapg/start.conf"
		systemctl enable -q "postgresql@$1-dapg"; systemctl start "postgresql@$1-dapg"
	}
	if ! pg_upgradecluster --method=upgrade -v "$2" "$1" dapg; then
		# Kan ook mislukken in de laatste stap, als de nieuwe versie al in gebruik is.
		layout "$2"; [ "$(live_major)" = "$2" ] || { rollback_debian "$@"; return 1; }
		warn "pg_upgradecluster meldde een fout na het overzetten; PostgreSQL $2 draait wel"
	fi
	wait_ready "$2" "$3" || { rollback_debian "$@"; return 1; }
	write_pg_conf "$2" "$3" && systemctl restart "postgresql@$2-dapg" && wait_ready "$2" "$3" || {
		show_service_log "postgresql@$2-dapg"; rollback_debian "$@"; return 1; }
	systemctl disable -q "postgresql@$1-dapg" 2>/dev/null
	systemctl enable -q "postgresql@$2-dapg"
}

upgrade_cleanup() {
	need_root; need_installed; server_lock; detect_os
	local old; old=$(state OLD_MAJOR)
	[ -n "$old" ] || die "er is geen oude data om op te ruimen"
	[ "$old" != "$(state MAJOR)" ] || die "PostgreSQL $old is nog in gebruik"
	layout "$old"
	systemctl is-active -q "$L_SERVICE" && die "$L_SERVICE draait nog; er wordt niets verwijderd"
	step "Data van PostgreSQL $old verwijderen ($(du -sh "$L_DATA" | cut -f1))"
	if [ "$OS_FAMILY" = rhel ]; then rm -rf -- "${L_DATA:?}"; else pg_dropcluster "$old" dapg || return 1; fi
	state_set OLD_MAJOR ""
	write_repo "$(state MAJOR)"
	log "oude data van PostgreSQL $old verwijderd"
	say "Opgeruimd. De programmabestanden van versie $old staan er nog; die kunnen met de pakketbeheerder weg."
}

# Opnieuw inlezen na het wijzigen van een instelling.
server_apply() {
	need_root; need_installed; server_lock; detect_os
	write_pg_conf "$(state MAJOR)" "$(state PORT)"
	systemctl restart "$(state SERVICE)" && wait_ready "$(state MAJOR)" "$(state PORT)" || {
		show_service_log "$(state SERVICE)"; die "PostgreSQL start niet met deze instellingen"; }
	say "Instellingen zijn actief."
}

# --------------------------------------------------------------- PHP-koppeling
# CustomBuild bouwt pgsql en pdo_pgsql zelf; wij zetten ze alleen aan.
php_missing() {
	local b m
	for b in /usr/local/php[0-9][0-9]/bin/php; do
		[ -x "$b" ] || continue
		m=$("$b" -m 2>/dev/null)
		grep -qx pgsql <<< "$m" && grep -qx pdo_pgsql <<< "$m" || { b=${b%/bin/php}; printf '%s ' "${b##*/}"; }
	done
}

cb_run() { # wacht als CustomBuild zelf bezig is (exitcode 199)
	local i rc
	for ((i = 0; i < 60; i++)); do
		"$DA_BIN" build "$@"; rc=$?
		[ $rc -eq 199 ] || return $rc
		say "CustomBuild is bezig; over een halve minuut opnieuw."
		sleep 30
	done
	return 199
}

php_extensions() {
	need_root
	[ "$(conf PHP_EXTENSIONS)" = yes ] || { say "PHP-koppeling staat uit."; return 0; }
	[ -d "$CB_DIR" ] || { warn "CustomBuild niet gevonden"; return 1; }
	local missing; missing=$(php_missing)
	if [ -z "$missing" ]; then say "PHP-koppeling is al aanwezig."; state_set PHP_STATUS ok; chmod 0644 "$DAPG_STATE"; return 0; fi
	step "PHP-koppeling bouwen voor: $missing"
	local rc=0
	cb_run set_php pgsql yes && cb_run set_php pdo_pgsql yes &&
		cb_run php_pgsql && cb_run php_pdo_pgsql || rc=1
	missing=$(php_missing)
	if [ -n "$missing" ]; then rc=1; warn "pgsql of pdo_pgsql ontbreekt nog voor: $missing"; fi
	state_set PHP_STATUS "$([ $rc -eq 0 ] && echo ok || echo mislukt)"
	chmod 0644 "$DAPG_STATE"
	return $rc
}

# --------------------------------------------------------------- CustomBuild ---
# Eigen commando's via de gedocumenteerde plek custom/hooks/<commando>/{pre,post}.
# Een eigen bestandsnaam zorgt dat hooks van de beheerder blijven staan.
CB_COMMANDS="postgresql pgvector postgresql_upgrade"
CB_AFTER="updates update_versions cron_execute system_updates show_updates versions"

cb_hooks_install() {
	[ -d "$CB_DIR" ] || return 0
	local c p
	for c in $CB_COMMANDS; do
		for p in pre post; do cb_hook_write "$c" "$p"; done
	done
	for c in $CB_AFTER; do cb_hook_write "$c" post; done
}

cb_hook_write() {
	local d=$CB_DIR/custom/hooks/$1/$2
	mkdir -p "$d"
	cat > "$d/dapg.sh" <<-HOOK
	# Beheerd door de DirectAdmin-plugin dapg. CustomBuild leest dit bestand in.
	if [ -x "$DAPG_HOME/bin/dapg" ]; then
		"$DAPG_HOME/bin/dapg" cb-hook "$1" "$2" < /dev/null || exit \$?
	fi
	HOOK
	chmod 0755 "$d/dapg.sh"
}

cb_hooks_remove() {
	local c p
	for c in $CB_COMMANDS $CB_AFTER; do
		for p in pre post; do
			rm -f "$CB_DIR/custom/hooks/$c/$p/dapg.sh"
			rmdir "$CB_DIR/custom/hooks/$c/$p" 2>/dev/null
		done
		rmdir "$CB_DIR/custom/hooks/$c" 2>/dev/null
	done
	rmdir "$CB_DIR/custom/hooks" 2>/dev/null
	return 0
}

cb_hook() { # commando fase
	case $1/$2 in
		postgresql/pre)         server_install;;
		pgvector/pre)           vector_update;;
		postgresql_upgrade/pre) server_upgrade;;
		postgresql/post|pgvector/post|postgresql_upgrade/post)
			# CustomBuild toont na een eigen commando altijd zijn helptekst;
			# deze regel zorgt dat de uitkomst onderaan staat.
			detect_os; layout "$(state MAJOR)"
			printf '\nKlaar: PostgreSQL %s met pgvector %s, poort %s.\n' "$(running_version)" "$(vector_version)" "$(state PORT)";;
		# Meelopen met CustomBuild. Een storing bij ons mag CustomBuild en de hooks
		# van de beheerder nooit laten afbreken, dus hier is de uitkomst altijd 0.
		updates/post|update_versions/post|cron_execute/post)
			is_installed && [ "$(conf FOLLOW_DA_UPDATES)" = yes ] || return 0
			(server_update) || alert "bijwerken van PostgreSQL via CustomBuild ($1) is niet gelukt; probeer: dapg update"
			return 0;;
		system_updates/post)
			is_installed || return 0
			(server_lock; detect_os; after_packages) || alert "PostgreSQL kon na de systeemupdates niet worden gecontroleerd; probeer: dapg update"
			return 0;;
		show_updates/post|versions/post)
			is_installed || return 0
			(show_updates); return 0;;
	esac
}
