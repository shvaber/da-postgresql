# shellcheck shell=bash
# dapg - dagelijkse serverback-up van alle accounts. Staat standaard uit.
#
#   BACKUP_DIR/2026-12-22_021500/<account>/postgresql/   manifest en één dump per database
#   BACKUP_DIR/2026-12-22_021500/status                  volledig of niet, en van wie er iets mist
#
# Los van de accountback-up van DirectAdmin en alleen leesbaar voor root. De
# indeling per account is dezelfde als in die accountback-up, dus terugzetten gaat
# op dezelfde manier: wat er al is, wordt nooit overschreven.
BACKUP_STATE=$DAPG_VAR/backup
BACKUP_NAME='^[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{6}$'

backup_failed() { # reden
	kv_set "$BACKUP_STATE" LAST "$(date '+%F %H:%M')"; kv_set "$BACKUP_STATE" RESULT mislukt
	alert "de serverback-up van PostgreSQL is mislukt: $1"
	die "$1"
}

# Alleen een eigen, lege map of een map die al van ons is. Is een aparte schijf niet
# gekoppeld, dan is de map leeg en mag de back-up niet ongemerkt op / belanden.
backup_dir_ready() { # map
	local dir=$1 real
	if [ ! -e "$dir" ]; then
		[ "$(kv_get "$BACKUP_STATE" USED)" != "$dir" ] || { err "de map $dir is verdwenen; is de schijf gekoppeld?"; return 1; }
		install -d -m 0700 "$dir" || return 1
	fi
	real=$(readlink -f "$dir") && [ -d "$real" ] && trusted_path "$real" || { err "in $dir kan niet alleen root schrijven; kies een andere map voor BACKUP_DIR"; return 1; }
	case $real/ in "$(state DATA_DIR)"/*|"$DAPG_VAR"/*) err "$dir is geen geschikte plek voor back-ups; kies een andere map voor BACKUP_DIR"; return 1;; esac
	if [ ! -e "$dir/.dapg-backup" ]; then
		[ "$(kv_get "$BACKUP_STATE" USED)" != "$dir" ] || { err "de map $dir is leeg of niet meer dezelfde; is de schijf gekoppeld?"; return 1; }
		[ -z "$(ls -A "$dir")" ] || [ "$(ls -A "$dir")" = lost+found ] || { err "in $dir staan al andere bestanden; kies een lege map voor BACKUP_DIR"; return 1; }
		chmod 0700 "$dir" && touch "$dir/.dapg-backup" || return 1
	fi
	kv_set "$BACKUP_STATE" USED "$dir"
}

server_backup() { # [--scheduled]
	need_root
	if [ "${1:-}" = --scheduled ]; then [ "$(conf BACKUP)" = yes ] && is_active || return 0; fi
	need_installed
	local dir name work list a x out="" n=0 bad="" size result=volledig
	exec 5> "$BACKUP_LOCK"; flock -n 5 || die "er loopt al een serverback-up"
	exec 8> "$SERVER_LOCK"
	flock -n -s 8 || backup_failed "er liep op dat moment een andere actie op de PostgreSQL-server"
	dir=$(conf BACKUP_DIR); name=$(date +%F_%H%M%S); work=$dir/.bezig-$name
	out=$(backup_dir_ready "$dir" 2>&1) || backup_failed "${out#FOUT: }"
	rm -rf -- "${dir:?}"/.bezig-*                # van een afgebroken back-up
	list=$(broker postgres <<< "SELECT substr(rolname, 6) FROM pg_roles WHERE left(rolname, 5) = 'acct.' ORDER BY 1") || backup_failed "PostgreSQL is niet bereikbaar"
	install -d -m 0700 "$work" || backup_failed "in $dir kan niet worden geschreven"

	# Eén vastzittende tabel of een volle schijf mag de rest niet tegenhouden.
	local DUMP_OPTIONS=--lock-wait-timeout=600000 DUMP_RESERVE=2048
	while IFS= read -r a; do
		is_account "$a" || continue
		if [ "$(account_content "$a" 2>/dev/null)" = 0 ]; then continue; fi
		say "  $a"
		install -d -m 0700 "$work/$a"
		if (account_dump "$a" "$work/$a/postgresql") 2> "$work/fouten"; then n=$((n + 1)); continue; fi
		bad+="$a "
		while IFS= read -r x; do log "serverback-up $a: $x"; printf '    %s\n' "$x"; done < "$work/fouten"
	done <<< "$list"
	rm -f -- "$work/fouten"
	[ -z "$bad" ] || result=onvolledig
	size=$(du -sm "$work" | cut -f1)
	printf 'RESULT=%s\nACCOUNTS=%s\nFAILED=%s\nSIZE=%s\nMAJOR=%s\n' "$result" "$n" "${bad% }" "$size" "$(state MAJOR)" > "$work/status"
	mv -- "$work" "$dir/$name" || backup_failed "de back-up kon niet op zijn plek worden gezet in $dir"
	kv_set "$BACKUP_STATE" LAST "$(date '+%F %H:%M')"; kv_set "$BACKUP_STATE" RESULT "$result"; kv_set "$BACKUP_STATE" SIZE "$size"
	[ $result != volledig ] || kv_set "$BACKUP_STATE" LAST_OK "$(date '+%F %H:%M')"
	backup_prune "$dir"
	log "serverback-up $name: $result, $n account(s), $size MB"
	if [ -n "$bad" ]; then
		alert "de serverback-up van PostgreSQL is niet volledig; er ontbreekt iets van: ${bad% }. Zie de back-up in $dir/$name en $DAPG_LOG_DIR/dapg.log"
		err "niet volledig: ${bad% }"; return 1
	fi
	say "Serverback-up klaar: $dir/$name ($n account(s), $(size_text "$size"))."
}

backup_names() { # map -> namen, oudste eerst
	local d
	for d in "$1"/*/; do
		d=${d%/}; d=${d##*/}
		[[ $d =~ $BACKUP_NAME ]] && printf '%s\n' "$d"
	done
	return 0
}

# De nieuwste volledige back-up blijft altijd staan, ook als hij te oud is. Anders
# is er na een reeks mislukte nachten niets meer over.
backup_prune() { # map
	local first keep="" d
	first=$(date -d "$(($(conf BACKUP_DAYS) - 1)) days ago" +%F)
	while IFS= read -r d; do
		[ -n "$d" ] && [ "$(kv_get "$1/$d/status" RESULT)" = volledig ] && keep=$d
	done <<< "$(backup_names "$1")"
	while IFS= read -r d; do
		[ -n "$d" ] && [[ ${d%_*} < $first ]] && [ "$d" != "$keep" ] || continue
		rm -rf -- "${1:?}/${d:?}" && log "oude serverback-up $d verwijderd"
	done <<< "$(backup_names "$1")"
}

backup_list() { # [account]
	need_root
	local dir d n=0; dir=$(conf BACKUP_DIR)
	while IFS= read -r d; do
		[ -n "$d" ] || continue
		[ -z "${1:-}" ] || [ -d "$dir/$d/$1" ] || continue
		n=$((n + 1))
		printf '%s  %-10s %4s account(s)  %s%s\n' "$d" "$(kv_get "$dir/$d/status" RESULT onbekend)" "$(kv_get "$dir/$d/status" ACCOUNTS '?')" \
			"$(size_text "$(kv_get "$dir/$d/status" SIZE 0)")" "$(kv_get "$dir/$d/status" FAILED | sed 's/^/  mist iets van: /')"
	done <<< "$(backup_names "$dir")"
	[ $n -gt 0 ] || say "Er is nog geen serverback-up${1:+ met databases van $1} in $dir."
}

backup_restore() { # account|--all [back-up]
	need_root; need_installed
	local who=$1 dir name d list a rc=0
	dir=$(conf BACKUP_DIR); name=${2:-}
	if [ -z "$name" ]; then
		while IFS= read -r d; do
			[ -n "$d" ] || continue
			if [ "$who" = --all ]; then [ "$(kv_get "$dir/$d/status" RESULT)" != volledig ] || name=$d
			elif [ -f "$dir/$d/$who/postgresql/manifest" ]; then name=$d; fi
		done <<< "$(backup_names "$dir")"
		[ -n "$name" ] || die "er is geen serverback-up gevonden in $dir; bekijk ze met: dapg backup-list"
	fi
	[[ $name =~ $BACKUP_NAME ]] && [ -d "$dir/$name" ] || die "serverback-up $name bestaat niet; bekijk ze met: dapg backup-list"
	if [ "$who" = --all ]; then list=$(for d in "$dir/$name"/*/; do d=${d%/}; echo "${d##*/}"; done); else list=$who; fi
	say "Terugzetten uit de serverback-up van ${name%_*} ${name:11:2}:${name:13:2}"
	while IFS= read -r a; do
		is_account "$a" || continue
		(backup_restore_account "$a" "$dir/$name/$a/postgresql") || rc=1
	done <<< "$list"
	[ $rc -eq 0 ] || die "niet alles is teruggezet; zie de regels hierboven"
	say "Klaar."
}

backup_restore_account() { # account map
	local kept rc x
	[ -f "$2/manifest" ] || die "van $1 staat er niets in deze back-up"
	[ -f "$DA_DIR/data/users/$1/user.conf" ] || die "account $1 bestaat niet in DirectAdmin; overgeslagen"
	! account_held "$1" || die "PostgreSQL van $1 is nog niet vrijgegeven (dapg account-release $1 of account-purge $1); overgeslagen"
	account_record_da "$1"
	kept=$(account_load "$1" "$2"); rc=$?
	say "  $1: $([ $rc -eq 0 ] && echo teruggezet || echo "teruggezet met fouten")"
	while IFS= read -r x; do
		[ -z "$x" ] || say "    $x bestond al en is niet overschreven; de versie uit de back-up staat in $TRANSFER_DIR van de klant"
	done <<< "$kept"
	log "PostgreSQL van $1 teruggezet uit de serverback-up ($rc)"
	return $rc
}

# Dagelijks: een back-up die stilletjes niet meer draait, is erger dan geen back-up.
backup_watch() {
	[ "$(conf BACKUP)" = yes ] || return 0
	local ok since
	ok=$(kv_get "$BACKUP_STATE" LAST_OK); since=$(kv_get "$BACKUP_STATE" SINCE)
	[ -n "$ok$since" ] || { kv_set "$BACKUP_STATE" SINCE "$(date '+%F %H:%M')"; return 0; }
	[ "$(date -d "${ok:-$since}" +%s)" -lt "$(date -d '3 days ago' +%s)" ] || return 0
	alert "er is al meer dan drie dagen geen volledige serverback-up van PostgreSQL gemaakt (laatste: ${ok:-nooit}); probeer: dapg backup"
}
