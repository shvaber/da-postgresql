# shellcheck shell=bash
# dapg - bewaken: meldingen voor de beheerder, schijf, ruimte per account en
# nieuwe versies van de plugin.

# ------------------------------------------------------------------ meldingen -
# Een melding staat bovenaan de beheerpagina en gaat als bericht van DirectAdmin
# naar de beheerders. Of daar ook een e-mail bij komt, stelt elke beheerder zelf
# in bij het berichtensysteem van DirectAdmin.
#
# Meldingen ontstaan vaak in een hook en soms tientallen tegelijk (een back-up van
# alle accounts). Daarom gaan ze eerst in een wachtrij; systemd verstuurt ze een
# minuut later samen in één bericht (dapg-notify.path).
NOTIFY_QUEUE=$DAPG_VAR/notify
NOTIFY_LOCK=$LOCK_DIR/notify
NOTIFY_AGAIN=604800            # dezelfde melding hooguit eens per week versturen

alert() {
	local msg="$*"
	msg=${msg//[$'\n\t']/ }
	log "MELDING: $msg"
	(
		umask 077              # er staan namen van klanten in
		flock -w 10 4
		{
			MSG=$msg awk -F '\t' '$2 != ENVIRON["MSG"]' "$DAPG_VAR/alerts" 2>/dev/null | tail -n 49
			printf '%s\t%s\n' "$(date '+%F %H:%M')" "$msg"
		} > "$DAPG_VAR/alerts.new" && mv -f "$DAPG_VAR/alerts.new" "$DAPG_VAR/alerts"
		notify_queue "$msg"
	) 4> "$NOTIFY_LOCK"
}

notify_queue() { # tekst
	local now f=$DAPG_VAR/notified
	[ "$(conf NOTIFY)" = yes ] || return 0
	now=$(date +%s)
	MSG=$1 awk -F '\t' -v min=$((now - NOTIFY_AGAIN)) '$1 > min && $2 == ENVIRON["MSG"] { n = 1 } END { exit !n }' "$f" 2>/dev/null && return 0
	{
		awk -F '\t' -v min=$((now - NOTIFY_AGAIN)) '$1 > min' "$f" 2>/dev/null
		printf '%s\t%s\n' "$now" "$1"
	} > "$f.new" && mv -f "$f.new" "$f"
	printf '%s\t%s\n' "$(date '+%F %H:%M')" "$1" >> "$NOTIFY_QUEUE"
}

# Bericht aan de beheerders, op dezelfde manier als CustomBuild dat doet.
da_message() { # onderwerp tekst
	timeout 60 "$DA_BIN" taskq --run "action=notify&value=admin&subject=$(url_encode "$1")&message=$(url_encode "$2")" > /dev/null 2>&1
}
url_encode() { printf '%s' "$1" | od -An -v -tx1 | tr -d ' \n' | sed 's/../%&/g'; }

notify_send() {
	need_root
	local host; host=$("$DA_BIN" config-get servername 2>/dev/null); [ -n "$host" ] || host=$(hostname -f 2>/dev/null)
	if [ "${1:-}" = --test ]; then
		da_message "PostgreSQL op $host: testbericht" "Dit is een testbericht van de plugin PostgreSQL. Meldingen over PostgreSQL komen hier binnen." ||
			die "DirectAdmin nam het bericht niet aan"
		say "Het testbericht is aan DirectAdmin gegeven; kijk bij de berichten in DirectAdmin."; return 0
	fi
	(
		umask 077
		flock -w 30 4 || exit 0
		[ -s "$NOTIFY_QUEUE" ] || { rm -f "$NOTIFY_QUEUE"; exit 0; }
		n=$(grep -c . "$NOTIFY_QUEUE")
		text=$(head -n 20 "$NOTIFY_QUEUE" | awk -F '\t' '{ printf "- %s: %s\n", $1, $2 }')
		[ "$n" -le 20 ] || text+=$'\n'"- en nog $((n - 20)); zie de beheerpagina PostgreSQL"
		text+=$'\n\n'"Alles staat op de beheerpagina PostgreSQL in DirectAdmin. Berichten uitzetten: dapg set NOTIFY no"
		if da_message "PostgreSQL op $host: $([ "$n" -eq 1 ] && echo "een melding" || echo "$n meldingen")" "$text"; then
			rm -f "$NOTIFY_QUEUE"; log "$n melding(en) als bericht verstuurd"; exit 0
		fi
		# Uit de wachtrij, anders blijft systemd het elke minuut proberen. Het
		# dagelijks onderhoud zet ze terug.
		cat "$NOTIFY_QUEUE" >> "$NOTIFY_QUEUE.wacht"; rm -f "$NOTIFY_QUEUE"
		log "DirectAdmin nam $n melding(en) niet aan; morgen opnieuw"; exit 1
	) 4> "$NOTIFY_LOCK"
}
notify_retry() {
	[ -s "$NOTIFY_QUEUE.wacht" ] || return 0
	(
		umask 077
		flock -w 10 4
		tail -n 100 "$NOTIFY_QUEUE.wacht" >> "$NOTIFY_QUEUE" && rm -f "$NOTIFY_QUEUE.wacht"
	) 4> "$NOTIFY_LOCK"
}

# ------------------------------------------------------ elk kwartier: ruimte ---
WATCH_STATE=$DAPG_VAR/watch

watch() {
	need_root; is_active || return 0
	exec 6> "$LOCK_DIR/watch"
	flock -n 6 || return 0
	watch_disk
	watch_sizes
}

disk_usage() { # map -> gebruikt percentage en vrije MB
	df -Pm "$1" 2>/dev/null | awk 'NR == 2 { sub(/%/, "", $5); print $5, $4 }'
}

# DirectAdmin let zelf ook op volle schijven, maar niet op die van PostgreSQL als
# dat een eigen schijf is, en pas vanaf 95%. PostgreSQL stopt bij een volle schijf.
watch_disk() {
	local used free limit was now day text
	local -A level=([ok]=0 [vol]=1 [kritiek]=2)
	read -r used free < <(disk_usage "$(state DATA_DIR)")
	is_uint "${used:-x}" && is_uint "${free:-x}" || return 0
	limit=$(conf DISK_WARN); was=$(kv_get "$WATCH_STATE" DISK ok); day=$(date +%F); now=ok
	in_list "$was" "ok vol kritiek" || was=ok
	if [ "$used" -ge 98 ] || [ "$free" -lt 1024 ]; then now=kritiek
	elif [ "$used" -ge "$limit" ]; then now=vol
	# Pas weer in orde als er echt ruimte bij kwam, anders wisselt het steeds.
	elif [ "$was" != ok ] && [ "$used" -gt $((limit - 3)) ]; then now=vol; fi

	if [ "${level[$now]}" -gt "${level[$was]}" ] || { [ $now = kritiek ] && [ "$(kv_get "$WATCH_STATE" DISK_DAY)" != "$day" ]; }; then
		text="de schijf met de PostgreSQL-data is $([ $now = kritiek ] && echo "zo goed als vol" || echo "bijna vol"): $used% gebruikt, nog $(size_text "$free") vrij."
		[ $now != kritiek ] || text+=" Loopt hij helemaal vol, dan stopt PostgreSQL voor alle klanten."
		used=$(biggest_accounts)
		[ -z "$used" ] || text+=" Grootste accounts: $used"
		alert "$text"
		kv_set "$WATCH_STATE" DISK_DAY "$day"
	fi
	[ "$was" = "$now" ] || kv_set "$WATCH_STATE" DISK "$now"
}

biggest_accounts() {
	accounts_used | sort -t '|' -k2,2nr | head -n 5 | while IFS='|' read -r a b; do
		printf '%s (%s), ' "$a" "$(size_text $((b / 1048576)))"
	done | sed 's/, $//'
}

# Wie over de limiet van zijn pakket gaat, komt op een lijst. De beheerder hoort
# het als er iemand bij komt; weigeren gebeurt op het moment zelf (need_space).
watch_sizes() {
	local a b used line new=""
	local -A limit=()
	while IFS='|' read -r a b; do limit[$a]=$b; done < <(size_limits)
	if [ ${#limit[@]} -gt 0 ]; then
		used=$(accounts_used) || return 0
		while IFS='|' read -r a b; do
			[ -n "$a" ] && [ -n "${limit[$a]:-}" ] && [ "$b" -ge $((limit[$a] * 1048576)) ] || continue
			new+="$a"$'\n'
			grep -qxF -- "$a" "$DAPG_VAR/over" 2>/dev/null && continue
			line=$(size_text "${limit[$a]}")
			alert "account $a zit aan de PostgreSQL-limiet van $line uit het pakket. Bestaande websites blijven werken; nieuwe databases en imports worden geweigerd"
		done <<< "$used"
	fi
	if [ -n "$new" ]; then (umask 077; printf '%s' "$new" > "$DAPG_VAR/over.new") && mv -f "$DAPG_VAR/over.new" "$DAPG_VAR/over"
	else rm -f "$DAPG_VAR/over"; fi
}

# ------------------------------------------------- nieuwe versie van de plugin -
# DirectAdmin toont het ook in de Plugin Manager, maar daar kijkt niemand dagelijks.
PLUGIN_STATE=$DAPG_VAR/plugin

is_newer() { [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n 1)" = "$1" ]; }

plugin_check() {
	[ "$(conf UPDATE_CHECK)" = yes ] || return 0
	local url v
	url=$(sed -n 's/^version_url=//p' "$DAPG_HOME/plugin.conf"); [ -n "$url" ] || return 0
	v=$(curl -fsSL -m 15 "$url" 2>/dev/null | head -c 20 | tr -d ' \r\n')
	[[ $v =~ ^[0-9]{1,4}(\.[0-9]{1,4}){1,3}$ ]] || return 0
	kv_set "$PLUGIN_STATE" LATEST "$v"
	# Eén keer per versie; wie bewust wacht, hoeft dat niet elke dag te lezen.
	is_newer "$v" "$DAPG_VERSION" && [ "$(kv_get "$PLUGIN_STATE" TOLD)" != "$v" ] || return 0
	alert "versie $v van de plugin PostgreSQL is uit (hier draait $DAPG_VERSION). Bijwerken kan in de Plugin Manager van DirectAdmin; PostgreSQL en de databases blijven daarbij ongewijzigd"
	kv_set "$PLUGIN_STATE" TOLD "$v"
}
