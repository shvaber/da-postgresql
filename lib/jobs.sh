# shellcheck shell=bash
# dapg - taken op de achtergrond.
#
# De klantpagina draait als "dapg" en mag zelf niets als root. Voor import en
# export zet hij een opdracht in de wachtrij; systemd start dan de verwerker.
# Beheertaken (installeren, upgraden) gaan apart en alleen via root.

JOB_TIMEOUT=2h                 # langer mag een import of export niet duren
JOB_PARALLEL=3                 # zoveel tegelijk, hooguit één per account
QUEUE=$DAPG_SPOOL/queue; JOBS=$DAPG_SPOOL/jobs; FILES=$DAPG_SPOOL/files

job_submit() { # account soort [database [bestand leegmaken]]
	local a=$1 kind=$2 db=${3:-} file=${4:-} fresh=${5:-no} id n
	case $kind in
		files)  ;;
		export) need_db "$a" "$db";;
		import) need_db "$a" "$db"; need_active "$a"
			is_transfer_file "$file" || die "ongeldige bestandsnaam; gebruik .sql, .sql.gz of .dump"
			[[ $fresh =~ ^(yes|no)$ ]] || die "ongeldige keuze";;
		*) die "onbekende taak";;
	esac
	if [ "$kind" = files ]; then
		# Staat er al zo'n verzoek, dan is een tweede overbodig.
		n=$(grep -lsx "account=$a" "$QUEUE"/*.job 2>/dev/null | xargs -r grep -lx 'kind=files' 2>/dev/null | wc -l)
		[ "$n" -eq 0 ] || return 0
	else
		n=$(grep -lsx "account=$a" "$QUEUE"/*.job 2>/dev/null | xargs -r grep -Lx 'kind=files' 2>/dev/null | wc -l)
		[ "$n" -lt 5 ] || die "er staan al meerdere taken klaar; wacht tot die verwerkt zijn"
	fi
	id=$(date +%Y%m%d%H%M%S%N)-$(random_token 10)
	printf 'account=%s\nkind=%s\ndatabase=%s\nfile=%s\nfresh=%s\n' "$a" "$kind" "$db" "$file" "$fresh" > "$DAPG_SPOOL/new/$id" &&
		mv "$DAPG_SPOOL/new/$id" "$QUEUE/$id.job" || die "taak klaarzetten mislukt"
	say "$id"
}

worker() {
	need_root
	exec 7> /run/lock/dapg-worker.lock
	flock -n 7 || return 0
	local f id text a kind db file fresh moved
	local -A running=()
	# Alleen deze verwerker voert taken uit. Wat nu nog op "bezig" staat, is dus
	# blijven liggen bij een herstart.
	for f in "$JOBS"/*.job; do
		[ -f "$f" ] && [ "$(kv_get "$f" state)" = bezig ] && kv_set "$f" state afgebroken
	done
	find "$QUEUE" -mindepth 1 -maxdepth 1 ! -name '*.job' -delete 2>/dev/null

	while :; do
		moved=no
		for a in "${!running[@]}"; do
			[[ " $(jobs -rp | tr '\n' ' ')" == *" ${running[$a]} "* ]] || { wait "${running[$a]}"; unset "running[$a]"; moved=yes; }
		done
		while IFS= read -r f; do
			id=${f##*/}; id=${id%.job}
			# Lezen met de rechten van dapg: die map is niet van root.
			text=$(runuser -u "$DAPG_USER" -- head -c 2000 -- "$f" 2>/dev/null)
			a=$(sed -n 's/^account=//p' <<< "$text" | head -n 1);  kind=$(sed -n 's/^kind=//p' <<< "$text" | head -n 1)
			db=$(sed -n 's/^database=//p' <<< "$text" | head -n 1); file=$(sed -n 's/^file=//p' <<< "$text" | head -n 1)
			fresh=$(sed -n 's/^fresh=//p' <<< "$text" | head -n 1)
			if ! { [[ $id =~ ^[0-9]{23}-[A-Za-z0-9]{10}$ ]] && in_list "$kind" "files export import" && is_account "$a" &&
				[ -f "$(account_file "$a")" ] && [ "$(id -u "$a" 2>/dev/null || echo 0)" -ge 500 ]; }; then
				log "ongeldige taak geweigerd"; rm -f -- "${QUEUE:?}/${f##*/}"; continue
			fi
			if [ "$kind" != files ] && { [ -n "${running[$a]:-}" ] || [ ${#running[@]} -ge $JOB_PARALLEL ]; }; then continue; fi
			rm -f -- "${QUEUE:?}/${id:?}.job" || { log "taak $id niet te verwijderen"; return 1; }
			moved=yes
			if [ "$kind" = files ]; then
				transfer_files "$a" > "$FILES/$a.new"; chmod 0644 "$FILES/$a.new"; mv -f "$FILES/$a.new" "$FILES/$a"
			else
				job_state "$id" "$a" "$kind" "$db" bezig
				job_run "$id" "$a" "$kind" "$db" "$file" "$fresh" &
				running[$a]=$!
			fi
		done < <(find "$QUEUE" -maxdepth 1 -name '*.job' 2>/dev/null | sort)
		[ $moved = no ] || continue
		if [ ${#running[@]} -eq 0 ]; then return 0; fi
		sleep 0.5
	done
}

job_run() { # id account soort database bestand leegmaken
	local rc state
	timeout -k 30 "$JOB_TIMEOUT" "$DAPG_HOME/bin/dapg" job-run "$3" "$2" "$4" "$5" "$6" < /dev/null > "$JOBS/$1.log" 2>&1; rc=$?
	case $rc in
		0) state=klaar;;
		2) state="klaar met fouten";;
		124|137) state=mislukt; echo "Afgebroken: dit duurde langer dan ${JOB_TIMEOUT%h} uur." >> "$JOBS/$1.log";;
		*) state=mislukt;;
	esac
	chmod 0644 "$JOBS/$1.log"
	job_state "$1" "$2" "$3" "$4" "$state"
	log "taak $1 ($3 $4): $rc"
}

job_state() { # id account soort database toestand
	printf 'account=%s\nkind=%s\ndatabase=%s\nstate=%s\nchanged=%s\n' "$2" "$3" "$4" "$5" "$(date '+%F %H:%M')" > "$JOBS/$1.new"
	chmod 0644 "$JOBS/$1.new"; mv -f "$JOBS/$1.new" "$JOBS/$1.job"
}

jobs_list() { # account -> JSON, nieuwste eerst
	local f id out="" n=0
	for f in "$QUEUE"/*.job; do
		[ -f "$f" ] && [ "$(kv_get "$f" account)" = "$1" ] && [ "$(kv_get "$f" kind)" != files ] || continue
		out+="${out:+,}{\"kind\":$(json_str "$(kv_get "$f" kind)"),\"database\":$(json_str "$(kv_get "$f" database)"),\"state\":\"wacht\",\"changed\":\"\",\"log\":\"\"}"
	done
	while IFS= read -r f; do
		[ "$(kv_get "$f" account)" = "$1" ] || continue
		id=${f##*/}; id=${id%.job}
		out+="${out:+,}{\"kind\":$(json_str "$(kv_get "$f" kind)"),\"database\":$(json_str "$(kv_get "$f" database)"),\"state\":$(json_str "$(kv_get "$f" state)"),\"changed\":$(json_str "$(kv_get "$f" changed)"),\"log\":$(json_str "$(head -c 4000 "$JOBS/$id.log" 2>/dev/null)")}"
		n=$((n + 1)); [ $n -lt 10 ] || break
	done < <(find "$JOBS" -maxdepth 1 -name '*.job' 2>/dev/null | sort -r)
	printf '[%s]' "$out"
}

# Bestandenlijst van de klant: laten ophalen door de verwerker en kort wachten.
files_json() { # account
	local f=$FILES/$1 before i
	before=$(stat -c %i "$f" 2>/dev/null)
	job_submit "$1" files > /dev/null
	for ((i = 0; i < 40; i++)); do
		[ "$(stat -c %i "$f" 2>/dev/null)" != "$before" ] && break
		sleep 0.1
	done
	# Nog niets bekend is iets anders dan "geen bestanden".
	cat "$f" 2>/dev/null || { err "de bestandenlijst is nu niet beschikbaar"; return 1; }
}

# ---------------------------------------------------------------- beheertaken -
TASKS="install update pgvector upgrade cleanup php adminer apply remove"

# Een lopende oneshot-dienst heet in systemd "activating", niet "active".
task_busy() { systemctl list-units --no-legend --state=activating 'dapg-task@*.service' 2>/dev/null | grep -q .; }

task_start() { # taak
	need_root
	in_list "$1" "$TASKS" || die "onbekende taak: $1"
	task_busy && die "er loopt al een taak; wacht tot die klaar is"
	printf 'NAME=%s\nSTATE=bezig\nSTARTED=%s\n' "$1" "$(date '+%F %H:%M')" > "$DAPG_VAR/task"
	systemctl start --no-block "dapg-task@$1.service" || die "taak starten mislukt"
	say "Taak '$1' is gestart."
}

task_run() { # taak, aangeroepen door systemd
	need_root
	in_list "$1" "$TASKS" || die "onbekende taak: $1"
	local rc
	printf 'NAME=%s\nSTATE=bezig\nSTARTED=%s\n' "$1" "$(date '+%F %H:%M')" > "$DAPG_VAR/task"
	(
		case $1 in
			install)  server_install;;
			update)   server_update;;
			pgvector) vector_update;;
			upgrade)  server_upgrade;;
			cleanup)  upgrade_cleanup;;
			php)      php_extensions;;
			adminer)  adminer_install;;
			apply)    server_apply;;
			remove)   server_remove;;
		esac
	) < /dev/null > "$DAPG_LOG_DIR/task.log" 2>&1
	rc=$?
	kv_set "$DAPG_VAR/task" STATE "$([ $rc -eq 0 ] && echo klaar || echo mislukt)"
	log "beheertaak $1: $rc"
	return $rc
}

# -------------------------------------------------------- dagelijks onderhoud --
maintain() {
	need_root; is_active || return 0
	detect_os; layout "$(state MAJOR)"
	local a
	(server_lock; upgrade_settle) || alert "een eerdere upgrade is niet afgerond; zie: dapg upgrade"
	layout "$(state MAJOR)"
	accounts_sync
	connections_sync || alert "verbindingen per gebruiker konden niet worden bijgewerkt"
	sso_expire
	# Adminer bijwerken of herstellen. Lukte het nog nooit (bijvoorbeeld geen
	# verbinding met github.com), dan staat dat al in de checklist.
	if [ "$(conf ADMINER)" = yes ] && { [ "$(state ADMINER)" != "$ADMINER_VERSION" ] || ! adminer_complete; }; then
		if ! (adminer_install) > /dev/null 2>&1; then
			if [ -n "$(state ADMINER)" ]; then alert "Adminer kon niet worden bijgewerkt of hersteld; probeer: dapg adminer"
			else log "Adminer installeren lukt nog niet; probeer: dapg adminer"; fi
		fi
	fi
	keep_system_libpq
	sync_vector || alert "pgvector kon niet in elke database worden bijgewerkt, zie $DAPG_LOG_DIR/dapg.log"
	refresh_index
	refresh_versions
	# Accounts waarvan het opruimen eerder niet lukte, bijvoorbeeld omdat
	# PostgreSQL toen stilstond. Een naam gaat pas van de lijst als het gelukt is.
	if [ -f "$DAPG_VAR/pending" ]; then
		while IFS= read -r a; do
			is_account "$a" || continue
			if [ -e "$DA_DIR/data/users/$a" ]; then account_claim "$a"; continue; fi
			if (account_drop "$a"); then pending_remove "$a"; else alert "PostgreSQL van $a kon nog niet worden verwijderd"; fi
		done <<< "$(sort -u "$DAPG_VAR/pending")"
	fi
	# Resten van een afgebroken import of herstel.
	repair_leftovers
	pg_super postgres <<-'SQL'
	SELECT format('DROP DATABASE %I WITH (FORCE)', datname) FROM pg_database WHERE left(datname, 4) = 'rst.'
		AND (pg_stat_file('base/' || oid || '/PG_VERSION')).modification < now() - interval '1 day' \gexec
	SQL
	pg_super postgres <<< "SELECT rolname FROM pg_roles WHERE left(rolname, 4) = 'imp.' AND rolvaliduntil < now()" |
		while IFS= read -r a; do pg_super postgres -v u="$a" <<< 'DROP ROLE :"u";' || alert "tijdelijke rol $a kon niet weg"; done
	find "$JOBS" "$DAPG_SPOOL/new" -maxdepth 1 -type f -mtime +7 -delete
	find "$DAPG_VAR/tmp" -mindepth 1 -maxdepth 1 -mtime +1 -exec rm -rf -- {} +
	local eol; eol=$(pg_eol "$(state MAJOR)")
	if [ -n "$eol" ] && [ "$(date -d "$eol - 180 days" +%s)" -lt "$(date +%s)" ] && [ "$(date +%u)" = 1 ]; then
		alert "PostgreSQL $(state MAJOR) krijgt tot $eol beveiligingsupdates; plan een upgrade"
	fi
}

# --------------------------------------------------------- toestand als JSON ---
status_json() {
	local run=false ver="" vec="" v=$DAPG_VAR/versions t=$DAPG_VAR/task k al="" d m sup=""
	detect_os
	if is_installed; then
		layout "$(state MAJOR)"
		if ver=$(running_version 2>/dev/null) && [ -n "$ver" ]; then run=true; vec=$(vector_version 2>/dev/null); fi
	fi
	if [ -f "$DAPG_VAR/alerts" ]; then
		while IFS=$'\t' read -r d m; do al+="${al:+,}{\"date\":$(json_str "$d"),\"text\":$(json_str "$m")}"; done < <(tail -n 10 "$DAPG_VAR/alerts")
	fi
	local tstate; tstate=$(kv_get "$t" STATE)
	[ "$tstate" = bezig ] && ! task_busy && tstate=afgebroken
	for k in $PG_SUPPORTED; do sup+="${sup:+,}{\"major\":$k,\"eol\":\"$(pg_eol "$k")\"}"; done
	printf '{"installed":%s,"running":%s,"major":%s,"version":%s,"vector":%s,"port":%s,"service":%s,"data":%s,"eol":%s,"old_major":%s,"php":%s,' \
		"$(is_installed && echo true || echo false)" "$run" "$(json_str "$(state MAJOR)")" "$(json_str "$ver")" "$(json_str "$vec")" \
		"$(json_str "$(state PORT)")" "$(json_str "$(state SERVICE)")" "$(json_str "$(state DATA_DIR)")" \
		"$(json_str "$(pg_eol "$(state MAJOR)")")" "$(json_str "$(state OLD_MAJOR)")" "$(json_str "$(state PHP_STATUS)")"
	printf '"pg_package":%s,"pg_offered":%s,"vector_package":%s,"vector_offered":%s,"checked":%s,' \
		"$(json_str "$(short_version "$(kv_get "$v" PG_PACKAGE)")")" "$(json_str "$(short_version "$(kv_get "$v" PG_OFFERED)")")" \
		"$(json_str "$(short_version "$(kv_get "$v" VECTOR_PACKAGE)")")" "$(json_str "$(short_version "$(kv_get "$v" VECTOR_OFFERED)")")" "$(json_str "$(kv_get "$v" CHECKED)")"
	local gone=null r=$DAPG_VAR/removed
	if [ -f "$r" ] && ! is_installed; then
		gone="{\"export\":$(json_str "$(kv_get "$r" EXPORT)"),\"date\":$(json_str "$(kv_get "$r" DATE)"),\"kept\":$(json_str "$(kv_get "$r" KEPT)")}"
	fi
	printf '"removing":%s,"removed":%s,' "$([ -n "$(state REMOVING)" ] && echo true || echo false)" "$gone"
	printf '"adminer":%s,"adminer_url":%s,"adminer_latest":%s,' "$(json_str "$(state ADMINER)")" "$(json_str "$(state ADMINER_URL)")" "$(json_str "$ADMINER_VERSION")"
	printf '"task":{"name":%s,"state":%s,"started":%s},"supported":[%s],"alerts":[%s],"conf":{' \
		"$(json_str "$(kv_get "$t" NAME)")" "$(json_str "$tstate")" "$(json_str "$(kv_get "$t" STARTED)")" "$sup" "$al"
	local sep=""
	for k in PG_MAJOR DEFAULT_LIMIT CONNECTIONS_PER_USER CONNECTIONS_PER_ACCOUNT MAX_CONNECTIONS TEMP_FILE_LIMIT FOLLOW_DA_UPDATES PHP_EXTENSIONS ACCOUNT_BACKUP ADMINER ADMINER_HOURS; do
		printf '%s"%s":%s' "$sep" "$k" "$(json_str "$(conf "$k")")"; sep=,
	done
	printf '}}\n'
}

status_text() {
	if ! is_installed; then say "PostgreSQL is nog niet geïnstalleerd (gekozen versie: $(conf PG_MAJOR))."; return 0; fi
	detect_os; layout "$(state MAJOR)"
	say "PostgreSQL : $(running_version 2>/dev/null || echo 'reageert niet'), updates tot $(pg_eol "$(state MAJOR)")"
	say "pgvector   : $(vector_version 2>/dev/null)"
	say "Poort      : $(state PORT) (alleen lokaal)"
	say "Dienst     : $(state SERVICE)"
	say "Data       : $(state DATA_DIR)"
	say "PHP        : $(state PHP_STATUS onbekend)"
	if [ -n "$(state ADMINER)" ]; then say "Adminer    : $(state ADMINER), $(state ADMINER_URL)"
	else say "Adminer    : niet geïnstalleerd$([ "$(conf ADMINER)" = yes ] || echo ' (ADMINER=no)')"; fi
	[ -z "$(state OLD_MAJOR)" ] || say "Oude data  : PostgreSQL $(state OLD_MAJOR), opruimen met: dapg upgrade-cleanup"
}

# ------------------------------------------------------------ DirectAdmin-hooks
# DirectAdmin zet de gegevens in omgevingsvariabelen. Een storing bij ons mag
# nooit een actie in DirectAdmin tegenhouden; bin/dapg eindigt hier altijd met 0.
# shellcheck disable=SC2154
da_hook() { # naam
	local u=${username:-} v
	is_active || return 0
	is_account "$u" || return 0
	case $1 in
		user_create_post|user_modify_post)
			v=$(kv_get "$DA_DIR/data/users/$u/user.conf" "$PKG_ITEM" "${postgresql:-}")
			account_record "$u" "$v"
			[ "$1" != user_create_post ] || account_claim "$u";;
		user_suspend_post)  account_suspend "$u" || alert "blokkeren van PostgreSQL voor $u mislukt";;
		user_activate_post) account_unsuspend "$u" || alert "deblokkeren van PostgreSQL voor $u mislukt";;
		user_destroy_post)
			if (account_drop "$u"); then log "PostgreSQL van $u verwijderd"
			else echo "$u" >> "$DAPG_VAR/pending"; alert "PostgreSQL van $u kon niet worden verwijderd; wordt dagelijks opnieuw geprobeerd"; fi;;
		user_backup_compress_pre) hook_backup "$u" "${file:-}";;
		user_restore_post_pre_cleanup) hook_restore "$u" "${filename:-}" eerste;;
		user_restore_post)        hook_restore "$u" "${filename:-}";;
	esac
}

# ------------------------------------------------- pakketveld in DirectAdmin ---
PKG_FILE=$DA_DIR/data/admin/custom_package_items.conf

package_item_add() {
	if [ -f "$PKG_FILE" ] && grep -q "^$PKG_ITEM=" "$PKG_FILE"; then
		say "Het pakketveld '$PKG_ITEM' bestaat al en blijft ongewijzigd."; return 0
	fi
	if [ ! -e "$PKG_FILE" ]; then
		install -m 0600 /dev/null "$PKG_FILE" && chown --reference="$DA_DIR/data/admin" "$PKG_FILE" || return 1
	fi
	[ -z "$(tail -c 1 "$PKG_FILE")" ] || echo >> "$PKG_FILE"
	printf '%s=type=text&string=PostgreSQL databases&desc=Aantal, of unlimited&default=%s\n' "$PKG_ITEM" "$(conf DEFAULT_LIMIT)" >> "$PKG_FILE"
	kv_set "$DAPG_VAR/installer.state" PACKAGE_ITEM ours
}

package_item_remove() {
	[ "$(kv_get "$DAPG_VAR/installer.state" PACKAGE_ITEM)" = ours ] && [ -f "$PKG_FILE" ] || return 0
	sed -i "/^$PKG_ITEM=/d" "$PKG_FILE"
	kv_set "$DAPG_VAR/installer.state" PACKAGE_ITEM removed
}
