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

# Welke pakketten wij zelf hebben toegevoegd; alleen die gaan er bij volledig
# verwijderen weer af.
own_pkgs_add() {
	local p own
	own=$(state OWN_PKGS)
	if is_installed && ! grep -q '^OWN_PKGS=' "$DAPG_STATE"; then own=$(own_packages | tr '\n' ' '); fi
	for p in "$@"; do [ -n "$(pkg_version "$p")" ] || in_list "$p" "$own" || own+=" $p"; done
	state_set OWN_PKGS "$(xargs <<< "$own")"
}

pkg_install() {
	own_pkgs_add "$@"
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
# pg_dropcluster ruimt alleen zijn eigen bestanden op. Onze twee bestanden in de
# clustermap bleven anders staan, en dan lijkt het alsof er nog een cluster is.
clear_leftovers() { # hoofdversie; raakt nooit een map met een echt cluster
	local d=/etc/postgresql/$1/dapg
	[ "$OS_FAMILY" = debian ] && [ ! -e "$d/postgresql.conf" ] || return 0
	rm -f "$d/conf.d/dapg.conf" "$d/dapg_hba.conf"
	rmdir "$d/conf.d" "$d" 2>/dev/null
	return 0
}
drop_cluster() { # hoofdversie
	if [ -e "/etc/postgresql/$1/dapg/postgresql.conf" ]; then pg_dropcluster --stop "$1" dapg || return 1; fi
	clear_leftovers "$1"
}

clear_partial() { # hoofdversie
	layout "$1"
	systemctl stop "$L_SERVICE" 2>/dev/null; systemctl disable -q "$L_SERVICE" 2>/dev/null
	if [ "$OS_FAMILY" = rhel ]; then rm -rf -- "${L_DATA:?}"
	else drop_cluster "$1" || return 1; fi
}

# Elke controle wordt een regel op de checklist: toestand (ok; let = let op, maar
# geen bezwaar; fout = eerst oplossen), onderwerp en uitleg. Verandert niets.
CHECKS=()
check() { CHECKS+=("$1"$'\t'"$2"$'\t'"$3"); }
os_name() { (. /etc/os-release; printf '%s' "${PRETTY_NAME:-$ID $VERSION_ID}"); }

# Wat de plugin zelf nodig heeft: de pagina's, de hooks en de taken.
checks_plugin() {
	local n
	if ! (detect_os) > /dev/null 2>&1; then
		check fout Besturingssysteem "$(os_name) op $(uname -m) wordt niet ondersteund; wel AlmaLinux, Rocky Linux en RHEL 8 tot en met 10, Debian 12 en 13, Ubuntu 22.04 en 24.04"
		return 1
	fi
	detect_os
	check ok Besturingssysteem "$(os_name), $OS_ARCH"
	if [ -x "$DA_BIN" ]; then
		n=$("$DA_BIN" version 2>/dev/null | grep -oE '1\.[0-9]{3,}' | head -n 1)
		if [ -z "$n" ]; then check let DirectAdmin "versie niet vast te stellen; 1.689 of nieuwer is nodig"
		elif [ "${n#1.}" -lt 689 ]; then check fout DirectAdmin "versie $n is te oud; 1.689 of nieuwer is nodig"
		else check ok DirectAdmin "versie $n"; fi
		if [ "$("$DA_BIN" config-get plugins_allowed_run_as 2>/dev/null)" = 0 ]; then
			check fout "Rechten van plugins" "de instelling plugins_allowed_run_as staat uit in directadmin.conf; deze plugin heeft die nodig"
		else check ok "Rechten van plugins" "pagina's mogen als eigen gebruiker draaien"; fi
	else
		check fout DirectAdmin "niet gevonden in $DA_DIR"
	fi
	if [ -x /usr/local/bin/php ] && n=$(/usr/local/bin/php -n -r 'echo PHP_VERSION; exit(PHP_VERSION_ID >= 70400 &&
		function_exists("json_decode") && function_exists("hash_hmac") && function_exists("proc_open") ? 0 : 1);' 2>/dev/null); then
		check ok PHP "$n in /usr/local/bin/php"
	elif [ -x /usr/local/bin/php ]; then
		check fout PHP "/usr/local/bin/php moet PHP 7.4 of nieuwer zijn, met json, hash en proc_open"
	else
		check fout PHP "/usr/local/bin/php ontbreekt; bouw eerst PHP met CustomBuild"
	fi
	n=""; [ -d /run/systemd/system ] || n+=" systemd"; have curl || n+=" curl"
	if [ -z "$n" ]; then check ok Systeemprogramma\'s "aanwezig: systemd en curl"
	else check fout Systeemprogramma\'s "ontbreekt:$n"; fi
	return 0
}

# Wat er nodig is om PostgreSQL $1 te installeren.
checks_server() { # hoofdversie
	local major=$1 n p ports host
	layout "$major"
	if ! in_list "$major" "$PG_SUPPORTED"; then
		check fout "PostgreSQL $major" "wordt op dit systeem niet ondersteund; kies uit: $PG_SUPPORTED"; return 0
	fi
	check ok "PostgreSQL $major" "beveiligingsupdates tot $(date -d "$(pg_eol "$major")" +%d-%m-%Y)"
	if used_elsewhere "$major"; then
		check fout "Bestaande installaties" "PostgreSQL $major draait hier al voor iets anders en zou bij het installeren worden herstart; kies een andere versie"
	elif [ "$OS_FAMILY" = rhel ] && [ "$(state INSTALLING)" != "$major" ] && [ -n "$(ls -A "$L_DATA" 2>/dev/null)" ]; then
		check fout "Bestaande installaties" "in $L_DATA staat al een PostgreSQL $major die niet van deze plugin is; die blijft onaangeroerd, kies een andere versie"
	elif [ "$OS_FAMILY" = debian ] && [ "$(state INSTALLING)" != "$major" ] && [ -e "$L_ETC/postgresql.conf" ]; then
		check fout "Bestaande installaties" "er bestaat al een cluster $major/dapg dat niet bij deze installatie hoort"
	else
		check ok "Bestaande installaties" "geen andere PostgreSQL $major op deze server"
	fi
	if p=$(free_port); then
		ports=$(configured_ports | sort -un | paste -sd, - | sed 's/,/, /g')
		n="poort $p, alleen bereikbaar vanaf deze server"
		[ -z "$ports" ] || n+="; de PostgreSQL op poort $ports blijft onaangeroerd"
		check ok Poort "$n"
	else
		check fout Poort "geen vrije poort tussen 5432 en 5460"
	fi
	n=$(df -Pm /var/lib 2>/dev/null | awk 'NR==2 {print $4}')
	if [ -z "$n" ]; then check let Schijfruimte "niet vast te stellen voor /var/lib"
	elif [ "$n" -lt 1500 ]; then check fout Schijfruimte "$n MB vrij in /var/lib; minstens 1500 MB nodig"
	else check ok Schijfruimte "$((n / 1024)) GB vrij in /var/lib"; fi
	host=download.postgresql.org; [ "$OS_FAMILY" = rhel ] || host=apt.postgresql.org
	if ! curl -fsSI -m 10 -o /dev/null "$(repo_url "$major")"; then
		check fout Pakketbron "niet bereikbaar: $host, of er is daar geen PostgreSQL $major voor dit systeem; controleer uitgaand verkeer naar $host (poort 443)"
	elif [ "$OS_FAMILY" = debian ] && foreign_apt_source; then
		check ok Pakketbron "de bron van apt.postgresql.org die hier al staat, wordt gebruikt"
	else
		check ok Pakketbron "van postgresql.org, alleen voor PostgreSQL en pgvector"
	fi
	if [ "$(conf PHP_EXTENSIONS)" != yes ]; then check ok PHP-koppeling "staat uit (PHP_EXTENSIONS=no)"
	elif [ -z "$(php_missing)" ]; then check ok PHP-koppeling "al aanwezig: pgsql en pdo_pgsql"
	elif [ -d "$CB_DIR" ]; then check ok PHP-koppeling "CustomBuild voegt pgsql en pdo_pgsql toe aan elke PHP-versie"
	else check let PHP-koppeling "CustomBuild niet gevonden; PostgreSQL werkt wel, maar de PHP-extensies pgsql en pdo_pgsql voeg je zelf toe"; fi
	adminer_check
	[ ! -d "$DA_DIR/plugins/postgresql" ] ||
		check let "Oude plugin" "de plugin postgresql blijft werken; zijn databases gaan niet vanzelf over (wel met export en import)"
	return 0
}

run_checks() { # [hoofdversie]; zonder versie alleen wat de plugin zelf nodig heeft
	CHECKS=()
	if checks_plugin && [ -n "${1:-}" ]; then checks_server "$1"; fi
	! printf '%s\n' "${CHECKS[@]}" | grep -q '^fout'
}

preflight() { # [hoofdversie] -> checklist als tekst; uitkomst 1 als er iets fout is
	local line s n t rc=0
	run_checks "${1:-}" || rc=1
	for line in "${CHECKS[@]}"; do
		IFS=$'\t' read -r s n t <<< "$line"
		case $s in ok) s="ok    ";; let) s="LET OP";; *) s="FOUT  ";; esac
		printf '  %s %s: %s\n' "$s" "$n" "$t"
	done
	return $rc
}

checks_json() { # [hoofdversie]
	local line s n t sep="" ready=true
	run_checks "${1:-}" || ready=false
	printf '{"major":%s,"ready":%s,"checks":[' "$(json_str "${1:-}")" "$ready"
	for line in "${CHECKS[@]}"; do
		IFS=$'\t' read -r s n t <<< "$line"
		printf '%s{"state":%s,"name":%s,"text":%s}' "$sep" "$(json_str "$s")" "$(json_str "$n")" "$(json_str "$t")"; sep=,
	done
	printf ']}\n'
}

# ------------------------------------------------------------- configuratie ---
# Geheugen naar de grootte van de server. PostgreSQL gaat zelf uit van een heel
# kleine machine (128 MB buffers). Op een DirectAdmin-server draaien ook de
# webserver, PHP en MySQL, dus blijven we ruim onder de gebruikelijke 25%.
memory_total() { awk '/^MemTotal:/ { print int($2 / 1024) }' /proc/meminfo; }
clamp() { echo $(($1 < $2 ? $2 : ($1 > $3 ? $3 : $1))); }   # waarde min max
memory_conf() {
	local pct ram shared work maint
	pct=$(conf MEMORY_PERCENT); ram=$(memory_total)
	[ "$pct" -gt 0 ] && [ "${ram:-0}" -gt 0 ] || { echo "# geheugen: standaardwaarden van PostgreSQL (MEMORY_PERCENT=0)"; return 0; }
	# Afgerond, zodat een nieuwe kernel met iets meer of minder vrij geheugen niets uitmaakt.
	shared=$(clamp $((ram * pct / 100 / 64 * 64)) 128 8192)
	work=$(clamp $((shared / $(conf MAX_CONNECTIONS))) 4 32)
	maint=$(clamp $((shared / 4)) 64 1024)
	printf 'shared_buffers = %sMB\neffective_cache_size = %sMB\nwork_mem = %sMB\nmaintenance_work_mem = %sMB\nautovacuum_work_mem = 64MB\n' \
		"$shared" "$((ram / 2 / 256 * 256 > shared ? ram / 2 / 256 * 256 : shared))" "$work" "$maint"
}

pg_conf_text() { # poort; na layout
	cat <<-CONF
	# Beheerd door de DirectAdmin-plugin dapg; wordt bij elke wijziging herschreven.
	# Eigen instellingen: gebruik ALTER SYSTEM SET ..., die gaan hierboven.
	$([ "$OS_FAMILY" = rhel ] && echo "port = $1" || echo "# de poort staat in postgresql.conf, daar verwachten de Debian-hulpmiddelen hem")
	listen_addresses = 'localhost'
	password_encryption = 'scram-sha-256'
	max_connections = $(conf MAX_CONNECTIONS)
	reserved_connections = 10
	temp_file_limit = '$(conf TEMP_FILE_LIMIT)'
	idle_in_transaction_session_timeout = '15min'
	$(memory_conf)
	CONF
}
running_memory() { # wat PostgreSQL nu voor buffers gebruikt
	local mb; mb=$(pg_super postgres <<< "SELECT setting::bigint * 8 / 1024 FROM pg_settings WHERE name = 'shared_buffers'" 2>/dev/null)
	if is_uint "${mb:-x}"; then size_text "$mb"; else printf onbekend; fi
}
# Instellingen die gewijzigd zijn, maar pas gelden na dapg apply.
apply_pending() { [ -f "$L_CONF" ] && [ "$(pg_conf_text "$(state PORT)")" != "$(cat "$L_CONF")" ]; }

write_pg_conf() { # versie poort
	layout "$1"
	pg_conf_text "$2" > "$L_CONF" || return 1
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
	[ -z "$(state REMOVING)" ] || die "PostgreSQL wordt van deze server verwijderd; maak dat eerst af: dapg remove-server --confirm"
	if is_installed; then server_update_locked; return; fi

	step "Controle vooraf voor PostgreSQL $major"
	preflight "$major" || die "niet alle controles zijn in orde; er is niets geïnstalleerd"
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
		clear_leftovers "$major"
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

	rm -f "$DAPG_VAR/removed"
	accounts_sync
	refresh_versions
	say "PostgreSQL $(running_version) met pgvector $(vector_version) draait op poort $port."
	php_extensions || warn "PostgreSQL werkt, maar de PHP-koppeling is niet gelukt. Opnieuw proberen: dapg php-extensions"
	adminer_install || warn "PostgreSQL werkt, maar Adminer is niet geïnstalleerd. Opnieuw proberen: dapg adminer"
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
		drop_cluster "$2"
		pg_conftool "$1" dapg set port "$3"
		echo auto > "/etc/postgresql/$1/dapg/start.conf"
		systemctl enable -q "postgresql@$1-dapg"; systemctl start "postgresql@$1-dapg"
	}
	clear_leftovers "$2"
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
	if [ "$OS_FAMILY" = rhel ]; then rm -rf -- "${L_DATA:?}"; else drop_cluster "$old" || return 1; fi
	state_set OLD_MAJOR ""
	write_repo "$(state MAJOR)"
	log "oude data van PostgreSQL $old verwijderd"
	say "Opgeruimd. De programmabestanden van versie $old staan er nog; die kunnen met de pakketbeheerder weg."
}

# ------------------------------------------------------- volledig verwijderen --
# PostgreSQL van deze plugin van de server halen, met alle databases. Eerst komt
# er van elke database een export; lukt dat niet, dan blijft alles staan. Wat er
# al was vóór de plugin, blijft ongemoeid.
EXPORT_BASE=/var/lib/dapg-export

remove_summary() {
	need_root; is_installed || die "PostgreSQL is niet geïnstalleerd"; detect_os; layout "$(state MAJOR)"
	local n size
	if [ -n "$(state REMOVING)" ]; then
		say "Het verwijderen van PostgreSQL is niet afgerond; klanten kunnen nu niet verbinden."
		say "Afmaken: dapg remove-server --confirm"
		say "Afbreken, zolang PostgreSQL nog draait: dapg remove-server --cancel"
		return 0
	fi
	IFS='|' read -r n size < <(pg_super postgres <<< "SELECT count(*), pg_size_pretty(coalesce(sum(pg_database_size(oid)), 0)) FROM pg_database WHERE datallowconn AND datname NOT IN ('template1', 'postgres', '$TEMPLATE_DB')" 2>/dev/null)
	say "Dit verwijdert PostgreSQL $(state MAJOR) en pgvector, met alle databases: ${n:-?} database(s), ${size:-?}."
	say "Eerst komt er van elke database een export in $EXPORT_BASE-<datum>, alleen voor root."
	say "Blijft staan: de plugin, andere PostgreSQL-installaties, de PHP-koppeling en de bestanden van klanten."
	say ""
	say "Doorgaan: dapg remove-server --confirm"
}

server_remove() {
	need_root; is_installed || die "PostgreSQL is niet geïnstalleerd"; server_lock; detect_os
	local dir
	[ -z "$(state UPGRADING)" ] || die "er is een upgrade niet afgerond; los dat eerst op met: dapg upgrade"
	dir=$(state REMOVE_EXPORT)
	if [ -n "$dir" ] && [ -f "$dir/inhoud.txt" ]; then
		say "De export van de vorige poging staat al in $dir; verder met verwijderen."
	else
		remove_export || return 1
		dir=$(state REMOVE_EXPORT)
	fi
	remove_software

	# Terug naar "niet geïnstalleerd", met een verwijzing naar de export.
	printf 'EXPORT=%s\nDATE=%s\nKEPT=%s\n' "$dir" "$(date '+%F %H:%M')" "${REMOVE_KEPT:-}" > "$DAPG_VAR/removed"
	chmod 0644 "$DAPG_VAR/removed"
	rm -f -- "${DAPG_STATE:?}" "$DAPG_VAR/versions" "$DAPG_VAR/pending" "$DAPG_VAR/limits.sql" "$DAPG_VAR/watch" "$DAPG_VAR/over"
	find "$DAPG_ACCOUNTS" "$JOBS" "$FILES" "$QUEUE" "$DAPG_SPOOL/new" "$DAPG_VAR/tmp" -mindepth 1 -maxdepth 1 -exec rm -rf -- {} +
	accounts_sync > /dev/null
	log "PostgreSQL verwijderd; export in $dir"
	say ""
	say "PostgreSQL is verwijderd. De export staat in $dir"
	[ -z "${REMOVE_KEPT:-}" ] || say "Deze pakketten zijn gebleven, omdat andere software ze nodig heeft: $REMOVE_KEPT"
	say "Opnieuw beginnen kan met Activeren op de beheerpagina, of: dapg install"
}

# Klanten afsluiten en van elke database een export maken.
remove_export() {
	local major port mb free limits list dir oid db acct file n=0
	major=$(state MAJOR); port=$(state PORT); layout "$major"
	[ -n "$(running_version 2>/dev/null)" ] ||
		die "PostgreSQL draait niet, dus er kan geen export worden gemaakt. Start het eerst: systemctl start $L_SERVICE"
	! grep -qsx 'state=bezig' "$JOBS"/*.job || die "er loopt nog een import of export van een klant; probeer het over een paar minuten opnieuw"
	mb=$(pg_super postgres <<< "SELECT (coalesce(sum(pg_database_size(oid)), 0) / 1048576)::bigint FROM pg_database WHERE datname <> 'template0'") ||
		die "PostgreSQL is niet bereikbaar"
	free=$(df -Pm /var/lib | awk 'NR==2 {print $4}')
	[ "$free" -gt $((mb + 500)) ] || die "te weinig ruimte voor de export: $free MB vrij in /var/lib, $((mb + 500)) MB nodig. Er is niets verwijderd."

	step "Klanten afsluiten"
	# Niemand anders kan nog verbinden, zodat de export alles bevat. De oude
	# instellingen gaan eerst naar een bestand: ook na een herstart zijn ze terug te zetten.
	if [ ! -f "$DAPG_VAR/limits.sql" ]; then
		limits=$(pg_super postgres <<< "SELECT format('ALTER DATABASE %I WITH ALLOW_CONNECTIONS %s CONNECTION LIMIT %s;', datname, CASE WHEN datallowconn THEN 'true' ELSE 'false' END, datconnlimit) FROM pg_database WHERE datname <> 'template0'") ||
			die "PostgreSQL is niet bereikbaar"
		(umask 077; printf '%s\n' "$limits" > "$DAPG_VAR/limits.sql") || die "$DAPG_VAR/limits.sql schrijven mislukt"
	fi
	state_set REMOVING yes
	pg_super postgres <<-'SQL' || remove_failed "klanten afsluiten mislukt"
	SELECT format('ALTER DATABASE %I WITH ALLOW_CONNECTIONS true CONNECTION LIMIT 0', datname) FROM pg_database WHERE datname <> 'template0' \gexec
	SELECT pg_terminate_backend(s.pid) FROM pg_stat_activity s JOIN pg_roles r ON r.oid = s.usesysid WHERE NOT r.rolsuper \g /dev/null
	SQL

	step "Export maken"
	dir=$EXPORT_BASE-$(date +%Y%m%d-%H%M%S)
	install -d -m 0700 "$dir" || remove_failed "map $dir aanmaken mislukt"
	list=$(pg_super postgres -F $'\t' <<-SQL
		SELECT d.oid, d.datname, coalesce((SELECT string_agg(substr(a.rolname, 6), ',') FROM pg_auth_members m
			JOIN pg_roles a ON a.oid = m.member WHERE m.roleid = d.datdba AND left(a.rolname, 5) = 'acct.'), '')
		FROM pg_database d WHERE d.datname NOT IN ('template0', 'template1', '$TEMPLATE_DB') ORDER BY d.datname
		SQL
	) || remove_failed "lijst van databases niet te lezen" "$dir"
	(cd / && runuser -u postgres -- "$L_BIN/pg_dumpall" -h "$SOCKET_DIR" -p "$port" --globals-only) > "$dir/rollen.sql" ||
		remove_failed "export van de databasegebruikers mislukt" "$dir"
	printf 'database\taccount\tbestand\n' > "$dir/inhoud.new"
	while IFS=$'\t' read -r oid db acct; do
		[ -n "$oid" ] || continue
		if [[ $db =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,62}$ ]]; then file=$db.dump; else file=database-$oid.dump; fi
		say "  $db"
		# Een tabel die langer dan een halve minuut vastzit, laat de export mislukken
		# in plaats van eindeloos te wachten.
		(cd / && runuser -u postgres -- env PGDATABASE="$db" "$L_BIN/pg_dump" -h "$SOCKET_DIR" -p "$port" -Fc --lock-wait-timeout=30s) > "$dir/$file" &&
			"$L_BIN/pg_restore" -l "$dir/$file" > /dev/null || remove_failed "export van database $db mislukt" "$dir"
		printf '%s\t%s\t%s\n' "$db" "$acct" "$file" >> "$dir/inhoud.new"
		n=$((n + 1))
	done <<< "$list"
	cat > "$dir/LEESMIJ.txt" <<-TXT
	Export van PostgreSQL $major, gemaakt door de DirectAdmin-plugin dapg op $(date '+%F %H:%M'),
	vlak voordat PostgreSQL van deze server werd verwijderd.

	inhoud.txt   welke database bij welk DirectAdmin-account hoorde, en in welk bestand
	rollen.sql   alle databasegebruikers met hun versleutelde wachtwoorden
	*.dump       één bestand per database (pg_dump, custom-formaat)

	Terugzetten nadat PostgreSQL opnieuw is geactiveerd: maak de database aan op de
	klantpagina, zet het .dump-bestand in pgsql_backups van de klant en kies Importeren.
	Of als root: pg_restore --no-owner -d <database> <bestand>.dump
	TXT
	mv "$dir/inhoud.new" "$dir/inhoud.txt"
	chmod 0600 "$dir"/*
	state_set REMOVE_EXPORT "$dir"
	say "$n database(s) geëxporteerd naar $dir ($(du -sh "$dir" | cut -f1))."
}

remove_failed() { # melding [half afgemaakte exportmap]
	[ -z "${2:-}" ] || rm -rf -- "${2:?}"
	remove_reopen || die "$1. Er is niets verwijderd, maar klanten kunnen nog niet verbinden; herstel dat met: dapg remove-server --cancel"
	die "$1. Er is niets verwijderd; klanten kunnen weer verbinden"
}

remove_reopen() {
	if [ -f "$DAPG_VAR/limits.sql" ]; then
		pg_super postgres < "$DAPG_VAR/limits.sql" > /dev/null || return 1
		rm -f "$DAPG_VAR/limits.sql"
	fi
	state_set REMOVING ""; state_set REMOVE_EXPORT ""
}

remove_cancel() {
	need_root; is_installed || die "PostgreSQL is niet geïnstalleerd"; server_lock; detect_os; layout "$(state MAJOR)"
	[ -n "$(state REMOVING)" ] || die "er wordt niets verwijderd"
	[ -n "$(running_version 2>/dev/null)" ] || die "PostgreSQL draait niet meer; maak het verwijderen af met: dapg remove-server --confirm"
	remove_reopen || die "de oude toegang kon niet worden teruggezet; zie $DAPG_VAR/limits.sql"
	log "verwijderen afgebroken"
	say "Verwijderen is afgebroken. PostgreSQL blijft en klanten kunnen weer verbinden."
}

remove_software() {
	local v
	step "PostgreSQL stoppen en de data verwijderen"
	log "verwijderen van PostgreSQL gestart; export in $(state REMOVE_EXPORT)"
	adminer_remove
	for v in $(state MAJOR) $(state OLD_MAJOR); do
		layout "$v"
		systemctl disable -q --now "$L_SERVICE" 2>/dev/null
		if [ "$OS_FAMILY" = rhel ]; then rm -rf -- "${L_DATA:?}"
		else drop_cluster "$v" || die "cluster $v/dapg verwijderen mislukt"; fi
	done
	[ "$OS_FAMILY" != rhel ] || rm -rf /var/lib/pgsql/dapg-upgrade.*
	step "Pakketten verwijderen"
	# shellcheck disable=SC2046
	remove_packages $(own_packages)
	rm -f /etc/yum.repos.d/dapg.repo /etc/pki/rpm-gpg/RPM-GPG-KEY-DAPG \
		/etc/apt/sources.list.d/dapg.list /etc/apt/preferences.d/dapg /usr/share/keyrings/dapg-pgdg.asc
	[ "$OS_FAMILY" = rhel ] || apt-get -qq update > /dev/null 2>&1
	systemctl daemon-reload
}

own_packages() {
	local v p
	if grep -q '^OWN_PKGS=' "$DAPG_STATE"; then
		for p in $(state OWN_PKGS); do echo "$p"; done
	else
		# Geïnstalleerd met 2.0.0, die dit nog niet bijhield: de pakketten van onze versies.
		for v in $(state MAJOR) $(state OLD_MAJOR); do
			layout "$v"
			for p in $L_PKGS; do
				[ "$p" != "postgresql$v-libs" ] || in_list "$v" "$(state OWN_LIBS)" || continue
				echo "$p"
			done
		done
	fi | sort -u
}

# Gebruikt een andere PostgreSQL deze programma's nog?
keep_for_others() { # pakket
	local v
	for v in 16 17 18 19; do
		if [ "$OS_FAMILY" = debian ]; then
			case $1 in *-"$v"|*-"$v"-*) used_elsewhere "$v" && return 0;; esac
		else
			case $1 in postgresql"$v"*|pgvector_"$v") pgrep -f "^/usr/pgsql-$v/bin/postgres" > /dev/null && return 0;; esac
		fi
	done
	return 1
}

remove_packages() { # pakketten
	local p left=() next=() gone=yes
	REMOVE_KEPT=""
	for p in "$@"; do
		[ -n "$(pkg_version "$p")" ] || continue
		if keep_for_others "$p"; then say "  $p blijft: een andere PostgreSQL gebruikt het nog"; REMOVE_KEPT+=" $p"; continue; fi
		left+=("$p")
	done
	if [ ${#left[@]} -gt 0 ] && ! pkg_remove "${left[@]}"; then
		# Iets anders heeft een van deze pakketten nodig: dan zoveel mogelijk van de rest.
		while [ $gone = yes ] && [ ${#left[@]} -gt 0 ]; do
			gone=no; next=()
			for p in "${left[@]}"; do if pkg_remove "$p"; then gone=yes; else next+=("$p"); fi; done
			left=(${next[@]+"${next[@]}"})
		done
		REMOVE_KEPT+=" ${left[*]}"
	fi
	REMOVE_KEPT=$(xargs <<< "$REMOVE_KEPT")
	[ -z "$REMOVE_KEPT" ] || warn "deze pakketten blijven staan: $REMOVE_KEPT"
	return 0
}

# Verwijdert precies deze pakketten en nooit iets dat ervan afhangt.
pkg_remove() {
	if [ "$OS_FAMILY" = rhel ]; then
		rpm -e "$@" > /dev/null 2>&1
	else
		local extra
		extra=$(apt-get -s remove "$@" 2>/dev/null | sed -n 's/^Remv \([^ :]*\).*/\1/p' | while IFS= read -r p; do in_list "$p" "$*" || echo "$p"; done)
		[ -z "$extra" ] || return 1
		DEBIAN_FRONTEND=noninteractive apt-get -y -qq remove "$@" > /dev/null 2>&1
	fi
}

# Opnieuw inlezen na het wijzigen van een instelling.
server_apply() {
	need_root; need_installed; server_lock; detect_os
	local old svc major port
	major=$(state MAJOR); port=$(state PORT); svc=$(state SERVICE); layout "$major"
	old=$(mktemp "$DAPG_VAR/tmp/conf.XXXXXX") && cat "$L_CONF" > "$old" || die "geen tijdelijke ruimte"
	write_pg_conf "$major" "$port" || die "configuratie schrijven mislukt"
	if systemctl restart "$svc" && wait_ready "$major" "$port"; then
		rm -f -- "${old:?}"; say "Instellingen zijn actief."; return 0
	fi
	show_service_log "$svc"
	say "PostgreSQL start niet met deze instellingen; de vorige worden teruggezet."
	cat "$old" > "$L_CONF"; rm -f -- "${old:?}"
	systemctl reset-failed "$svc" 2>/dev/null
	systemctl restart "$svc" && wait_ready "$major" "$port" ||
		die "PostgreSQL start ook niet met de vorige instellingen; bekijk: journalctl -u $svc"
	die "de instellingen zijn niet toegepast. PostgreSQL draait weer met de vorige"
}

# --------------------------------------------------------------- PHP-koppeling
# CustomBuild bouwt pgsql en pdo_pgsql zelf; wij zetten ze alleen aan.
#
# PHP-versies die CustomBuild nu bijhoudt. De map van een versie die daar niet
# meer in staat, blijft liggen; CustomBuild bouwt er niets meer voor, dus telt die
# niet mee als "ontbreekt".
php_versions() {
	local v list=""
	for v in $(sed -n 's/^php[1-9]_release=//p' "$CB_DIR/options.conf" 2>/dev/null); do
		[[ $v =~ ^[0-9]\.[0-9]$ ]] && list+="${v/./} "
	done
	[ -n "$list" ] || for v in /usr/local/php[0-9][0-9]; do [ ! -x "$v/bin/php" ] || list+="${v##*/php} "; done
	printf '%s' "$list"
}
php_name() { printf 'PHP %s.%s' "${1:0:1}" "${1:1}"; }
php_has() { # versie extensie
	"/usr/local/php$1/bin/php" -m 2>/dev/null | grep -x "$2" > /dev/null
}

php_missing() {
	local v
	for v in $(php_versions); do
		[ -x "/usr/local/php$v/bin/php" ] || continue
		php_has "$v" pgsql && php_has "$v" pdo_pgsql || printf 'php%s ' "$v"
	done
}

# PHP-FPM leest zijn extensies alleen bij het starten. Draait het nog van voor het
# bouwen, dan heeft de opdrachtregel de extensie wel, maar een website niet.
php_stale() {
	local v x pid dir
	for v in $(php_versions); do
		pid=$(systemctl show -p MainPID --value "php-fpm$v" 2>/dev/null)
		is_uint "${pid:-0}" 1 && [ -r "/proc/$pid/maps" ] || continue
		dir=$("/usr/local/php$v/bin/php" -r 'echo ini_get("extension_dir");' 2>/dev/null)
		for x in pgsql pdo_pgsql; do
			[ -n "$dir" ] && [ -f "$dir/$x.so" ] && php_has "$v" "$x" || continue
			grep -q "/$x\.so" "/proc/$pid/maps" || { printf 'php-fpm%s ' "$v"; break; }
		done
	done
}

# Een echte verbinding met een niet-bestaande gebruiker: weigert PostgreSQL het
# wachtwoord, dan werkt alles daarvoor. Zonder uitvoer is het in orde.
php_connect() { # versie
	local out
	out=$("/usr/local/php$1/bin/php" -r 'try { new PDO("pgsql:host=127.0.0.1;port=" . $argv[1] . ";dbname=postgres;connect_timeout=5", "dapg_php_check", "x"); echo "verbonden"; }
		catch (Throwable $e) { echo $e->getMessage(); }' "$(state PORT)" 2>&1 | tr '\n' ' ')
	case $out in *"password authentication failed"*) return 0;; esac
	printf '%s' "${out:0:300}"; return 1
}

# Dagelijks: een nieuwe PHP-versie of een herbouw kan de koppeling laten verdwijnen
# zonder dat iemand het merkt. Bouwen doen we niet uit onszelf; dat herstart PHP.
php_watch() {
	[ "$(conf PHP_EXTENSIONS)" = yes ] && [ -d "$CB_DIR" ] || return 0
	local missing stale v out was
	was=$(state PHP_STATUS); missing=$(php_missing); stale=$(php_stale)
	if [ -n "$missing" ]; then
		state_set PHP_STATUS ontbreekt
		alert "pgsql of pdo_pgsql ontbreekt in: ${missing% }. Websites op die PHP-versie kunnen niet bij PostgreSQL. Bouwen kan op de beheerpagina of met: dapg php-extensions"
	elif [ -n "$stale" ]; then
		state_set PHP_STATUS herstart
		alert "${stale% } draait nog zonder de PostgreSQL-extensies en moet opnieuw starten: systemctl restart ${stale% }"
	else
		[ "$was" = ok ] || state_set PHP_STATUS ok
		for v in $(php_versions); do
			[ -x "/usr/local/php$v/bin/php" ] || continue
			out=$(php_connect "$v") || alert "$(php_name "$v") kan niet verbinden met PostgreSQL: ${out:-geen antwoord}"
		done
	fi
	chmod 0644 "$DAPG_STATE"
}


# Alleen lezen: per PHP-versie of de extensies laden, op de opdrachtregel en in
# PHP-FPM, en of PHP PostgreSQL op onze poort bereikt. Een geweigerd wachtwoord
# voor een niet-bestaande gebruiker betekent: stuurprogramma en verbinding werken.
php_check() {
	local v x b d m fpm out list rc=0
	list=$(php_versions)
	for v in $list; do
		d=/usr/local/php$v; b=$d/bin/php
		if [ ! -x "$b" ]; then printf '%s: staat in CustomBuild, maar is nog niet gebouwd\n' "$(php_name "$v")"; continue; fi
		printf '%s (%s)\n' "$(php_name "$v")" "$d"
		m=$("$b" -m 2>/dev/null)
		printf '  pgsql: %s, pdo_pgsql: %s\n' "$(grep -qx pgsql <<< "$m" && echo ja || echo nee)" "$(grep -qx pdo_pgsql <<< "$m" && echo ja || echo nee)"
		fpm=$(ls "$d"/sbin/php-fpm* 2>/dev/null | head -n 1)
		if [ -n "$fpm" ]; then
			m=$("$fpm" -m 2>/dev/null)
			printf '  in PHP-FPM: pgsql %s, pdo_pgsql %s\n' "$(grep -qx pgsql <<< "$m" && echo ja || echo nee)" "$(grep -qx pdo_pgsql <<< "$m" && echo ja || echo nee)"
		fi
		is_installed || continue
		if out=$(php_connect "$v"); then printf '  verbinding met 127.0.0.1:%s: werkt\n' "$(state PORT)"
		else printf '  verbinding met 127.0.0.1:%s: %s\n' "$(state PORT)" "${out:-geen antwoord}"; rc=1; fi
	done
	for x in $(php_stale); do
		printf 'LET OP: %s draait nog zonder de extensies. Opnieuw starten: systemctl restart %s\n' "$x" "$x"; rc=1
	done
	for b in /usr/local/php[0-9][0-9]/bin/php; do
		d=${b%/bin/php}; v=${d##*/php}
		[ ! -x "$b" ] || in_list "$v" "$list" || printf '%s (%s): staat niet meer in CustomBuild en telt niet mee\n' "$(php_name "$v")" "$d"
	done
	printf 'PHP voor webapps (Adminer): %s\n' "$(sed -n 's/^php1_release=//p' "$CB_DIR/options.conf" 2>/dev/null)"
	return $rc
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
	# CustomBuild herstart PHP-FPM na het bouwen; zo niet, dan hoort de beheerder het.
	missing=$(php_stale)
	[ -z "$missing" ] || warn "nog niet opnieuw gestart: $missing(systemctl restart ${missing% })"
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
			is_active && [ "$(conf FOLLOW_DA_UPDATES)" = yes ] || return 0
			(server_update) || alert "bijwerken van PostgreSQL via CustomBuild ($1) is niet gelukt; probeer: dapg update"
			return 0;;
		system_updates/post)
			is_active || return 0
			(server_lock; detect_os; after_packages) || alert "PostgreSQL kon na de systeemupdates niet worden gecontroleerd; probeer: dapg update"
			return 0;;
		show_updates/post|versions/post)
			is_active || return 0
			(show_updates); return 0;;
	esac
}
