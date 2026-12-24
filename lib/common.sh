# shellcheck shell=bash
# dapg - gedeelde functies: paden, instellingen, controles, meldingen.

DAPG_VERSION=2.4.0
DAPG_ID=dapg

# Alle paden zijn te overschrijven, zodat de tests op een kopie kunnen draaien.
DA_DIR=${DA_DIR:-/usr/local/directadmin}
DAPG_HOME=${DAPG_HOME:-$DA_DIR/plugins/$DAPG_ID}
DAPG_ETC=/etc/dapg
DAPG_CONF=$DAPG_ETC/dapg.conf
DAPG_VAR=/var/lib/dapg
DAPG_STATE=$DAPG_VAR/server.state
DAPG_ACCOUNTS=$DAPG_VAR/accounts
DAPG_SPOOL=/var/spool/dapg
DAPG_LOG_DIR=/var/log/dapg
DAPG_USER=dapg                 # draait de klantpagina's, mag databases beheren
DAPG_IMPORT_USER=dapg-import   # leest alleen dumps in, heeft verder geen rechten
CB_DIR=$DA_DIR/custombuild
PKG_ITEM=postgresql            # pakketveld in DirectAdmin: aantal databases
PKG_SIZE=postgresql_size       # pakketveld in DirectAdmin: schijfruimte in MB
TEMPLATE_DB=dapg_template

# Versies die deze plugin ondersteunt, met de einddatum van postgresql.org.
# Onder 16 werkt het rechtenmodel niet (createrole_self_grant kwam met 16).
PG_SUPPORTED="16 17 18 19"
pg_eol() {
	case $1 in
		16) echo 2028-11-09;; 17) echo 2029-11-08;;
		18) echo 2030-11-14;; 19) echo 2031-11-19;;
		*) echo "";;
	esac
}

export LC_ALL=C.UTF-8
umask 022

# ---------------------------------------------------------------- meldingen --
say()  { printf '%s\n' "$*"; }
step() { printf '\n==> %s\n' "$*"; }
warn() { printf 'LET OP: %s\n' "$*" >&2; }
err()  { printf 'FOUT: %s\n' "$*" >&2; }
die()  { err "$*"; exit 1; }

# Regel in het logboek; faalt nooit, want een hook mag DirectAdmin niet storen.
log() {
	[ -d "$DAPG_LOG_DIR" ] && [ -w "$DAPG_LOG_DIR" ] || return 0
	printf '%s %s\n' "$(date '+%F %T')" "$*" >> "$DAPG_LOG_DIR/dapg.log" 2>/dev/null || :
}

need_root() { [ "$(id -u)" -eq 0 ] || die "dit onderdeel kan alleen als root"; }
have()      { command -v "$1" >/dev/null 2>&1; }

# ------------------------------------------------------------- instellingen --
# KEY=waarde-bestanden worden gelezen, nooit uitgevoerd.
kv_get() { # bestand sleutel [standaard]
	local v=""
	[ -r "$1" ] && v=$(sed -n "s/^$2=//p" "$1" | tail -n 1)
	printf '%s' "${v:-${3:-}}"
}

kv_set() { # bestand sleutel waarde
	local f=$1 tmp
	tmp=$(mktemp "$f.XXXXXX") || return 1
	{ [ -f "$f" ] && grep -v "^$2=" "$f"; printf '%s=%s\n' "$2" "$3"; } > "$tmp"
	if [ -f "$f" ]; then
		chown --reference="$f" "$tmp"; chmod --reference="$f" "$tmp"
	fi
	mv -f "$tmp" "$f"
}

conf() {
	case $1 in
		PG_MAJOR)             kv_get "$DAPG_CONF" PG_MAJOR 18;;
		DEFAULT_LIMIT)        kv_get "$DAPG_CONF" DEFAULT_LIMIT 5;;
		CONNECTIONS_PER_USER) kv_get "$DAPG_CONF" CONNECTIONS_PER_USER 20;;
		CONNECTIONS_PER_ACCOUNT) kv_get "$DAPG_CONF" CONNECTIONS_PER_ACCOUNT 40;;
		MAX_CONNECTIONS)      kv_get "$DAPG_CONF" MAX_CONNECTIONS 200;;
		TEMP_FILE_LIMIT)      kv_get "$DAPG_CONF" TEMP_FILE_LIMIT 2GB;;
		FOLLOW_DA_UPDATES)    kv_get "$DAPG_CONF" FOLLOW_DA_UPDATES yes;;
		PHP_EXTENSIONS)       kv_get "$DAPG_CONF" PHP_EXTENSIONS yes;;
		ACCOUNT_BACKUP)       kv_get "$DAPG_CONF" ACCOUNT_BACKUP yes;;
		ADMINER)              kv_get "$DAPG_CONF" ADMINER yes;;
		ADMINER_HOURS)        kv_get "$DAPG_CONF" ADMINER_HOURS 4;;
		DEFAULT_SIZE)         kv_get "$DAPG_CONF" DEFAULT_SIZE unlimited;;
		MEMORY_PERCENT)       kv_get "$DAPG_CONF" MEMORY_PERCENT 10;;
		DISK_WARN)            kv_get "$DAPG_CONF" DISK_WARN 90;;
		NOTIFY)               kv_get "$DAPG_CONF" NOTIFY yes;;
		UPDATE_CHECK)         kv_get "$DAPG_CONF" UPDATE_CHECK yes;;
		BACKUP)               kv_get "$DAPG_CONF" BACKUP no;;
		BACKUP_DAYS)          kv_get "$DAPG_CONF" BACKUP_DAYS 7;;
		BACKUP_DIR)           kv_get "$DAPG_CONF" BACKUP_DIR /var/lib/dapg-backup;;
		*) die "onbekende instelling: $1";;
	esac
}

conf_set() { # sleutel waarde
	need_root
	local ok=0
	case $1 in
		PG_MAJOR)             in_list "$2" "$PG_SUPPORTED" && ok=1;;
		DEFAULT_LIMIT)        is_limit "$2" && ok=1;;
		CONNECTIONS_PER_USER|CONNECTIONS_PER_ACCOUNT) is_uint "$2" 1 1000 && ok=1;;
		MAX_CONNECTIONS)      is_uint "$2" 50 5000 && ok=1;;
		TEMP_FILE_LIMIT)      [[ $2 =~ ^([1-9][0-9]{0,4}(MB|GB)|-1)$ ]] && ok=1;;
		DEFAULT_SIZE)         is_size "$2" && ok=1;;
		MEMORY_PERCENT)       is_uint "$2" 0 40 && ok=1;;
		DISK_WARN)            is_uint "$2" 50 97 && ok=1;;
		BACKUP_DAYS)          is_uint "$2" 1 90 && ok=1;;
		BACKUP_DIR)           [[ $2 =~ ^(/[A-Za-z0-9_][A-Za-z0-9._-]*){2,}$ ]] && ok=1;;
		FOLLOW_DA_UPDATES|PHP_EXTENSIONS|ACCOUNT_BACKUP|ADMINER|NOTIFY|UPDATE_CHECK|BACKUP) [[ $2 =~ ^(yes|no)$ ]] && ok=1;;
		ADMINER_HOURS)        is_uint "$2" 1 24 && ok=1;;
		*) die "onbekende instelling: $1";;
	esac
	[ $ok -eq 1 ] || die "ongeldige waarde voor $1: $2"
	kv_set "$DAPG_CONF" "$1" "$2"
}

state()     { kv_get "$DAPG_STATE" "$1" "${2:-}"; }
state_set() { kv_set "$DAPG_STATE" "$1" "$2"; }
is_installed() { [ -n "$(state MAJOR)" ]; }
need_installed() {
	is_installed || die "PostgreSQL is nog niet geïnstalleerd; activeer het op de beheerpagina of met: dapg install"
	[ -z "$(state REMOVING)" ] || die "PostgreSQL wordt van deze server verwijderd"
}
# Geïnstalleerd en niet bezig met verwijderen: dan doen hooks en onderhoud mee.
is_active() { is_installed && [ -z "$(state REMOVING)" ]; }

# --------------------------------------------------------------- controles ---
in_list()  { local x; for x in $2; do [ "$x" = "$1" ] && return 0; done; return 1; }
is_uint()  { [[ $1 =~ ^[0-9]{1,9}$ ]] && [ "$1" -ge "${2:-0}" ] && [ "$1" -le "${3:-999999999}" ]; }
is_limit() { [ "$1" = unlimited ] || is_uint "$1" 0 10000; }
is_size()  { [ "$1" = unlimited ] || is_uint "$1" 0 99999999; }   # in MB

is_account() { [[ $1 =~ ^[a-z][a-z0-9_-]{0,31}$ ]]; }

# Volledige naam van een database of gebruiker: <account>_<deel>. Het voorvoegsel
# voorkomt botsingen tussen klanten; wie eigenaar is staat in PostgreSQL zelf.
is_owned_name() { # account naam
	local rest=${2#"$1"_}
	[ "$rest" != "$2" ] && [ ${#2} -le 55 ] && [[ $rest =~ ^[a-z0-9][a-z0-9_]{0,40}$ ]]
}
is_verifier() {
	local b='[A-Za-z0-9+/]+={0,2}'
	[[ $1 =~ ^SCRAM-SHA-256\$([0-9]{4,6}):$b\$$b:$b$ ]] && [ "${BASH_REMATCH[1]}" -le 100000 ]
}

random_token() { # aantal tekens
	local out=""
	while [ ${#out} -lt "$1" ]; do
		out+=$(head -c 96 /dev/urandom | base64 | tr -dc 'A-Za-z0-9')
	done
	printf '%s' "${out:0:$1}"
}

size_text() { # MB -> "512 MB" of "1,5 GB"
	if [ "$1" -lt 1024 ]; then printf '%s MB' "$1"; return; fi
	awk -v m="$1" 'BEGIN { s = sprintf(m < 10240 ? "%.1f" : "%.0f", m / 1024); sub(/\./, ",", s); printf "%s GB", s }'
}

json_str() {
	local s=$1
	s=${s//\\/\\\\}; s=${s//\"/\\\"}
	s=${s//$'\n'/\\n}; s=${s//$'\t'/\\t}; s=${s//$'\r'/}
	printf '"%s"' "$(printf '%s' "$s" | tr -d '\000-\010\013\014\016-\037')"
}

# ----------------------------------------------------------- besturingssysteem
detect_os() {
	local id="" like="" ver="" code=""
	# shellcheck disable=SC1091
	{ read -r id; read -r like; read -r ver; read -r code; } < <(
		. /etc/os-release
		printf '%s\n%s\n%s\n%s\n' "${ID:-}" "${ID_LIKE:-}" "${VERSION_ID:-}" "${VERSION_CODENAME:-}")
	OS_MAJOR=${ver%%.*}; OS_CODENAME=$code; OS_FAMILY=""
	case " $id $like " in
		*" debian "*|*" ubuntu "*) OS_FAMILY=debian;;
		*" rhel "*|*" centos "*|*" fedora "*|*" almalinux "*) OS_FAMILY=rhel;;
	esac
	# Voor RHEL 8 wordt PostgreSQL 19 niet uitgebracht.
	[ "$OS_FAMILY$OS_MAJOR" != rhel8 ] || PG_SUPPORTED="16 17 18"
	[ -n "$OS_FAMILY" ] || die "dit besturingssysteem wordt niet ondersteund: ${id:-onbekend}"
	OS_ARCH=$(uname -m)
	in_list "$OS_ARCH" "x86_64 aarch64" || die "processortype $OS_ARCH wordt niet ondersteund"
}

# Eén actie op de server tegelijk. Een serverback-up houdt dit slot ook vast, want
# een herstart van PostgreSQL zou de back-up afbreken.
#
# De sloten staan in een map die alleen root kan openen (scripts/install.sh). Wie
# een bestand kan lezen, kan het ook vergrendelen; in /run/lock kon een klant met
# shelltoegang zo een update of back-up tegenhouden.
LOCK_DIR=$DAPG_VAR/locks
SERVER_LOCK=$LOCK_DIR/server
BACKUP_LOCK=$LOCK_DIR/backup
server_lock() {
	exec 8> "$SERVER_LOCK"
	flock -n 8 && return 0
	[ ! -e "$BACKUP_LOCK" ] || flock -n "$BACKUP_LOCK" true || die "er loopt nu een serverback-up van PostgreSQL; probeer het daarna opnieuw"
	die "er loopt al een andere actie op de PostgreSQL-server"
}
