#!/bin/bash
# Wordt door DirectAdmin uitgevoerd na het uploaden van de plugin.
# Controleert eerst alles, richt dan de plugin in en start de installatie van
# PostgreSQL op de achtergrond; de voortgang staat op de beheerpagina.
set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

home=$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd) || exit 1
[ "$(id -u)" -eq 0 ] || { echo "FOUT: de installatie moet als root draaien"; exit 1; }
[ "$home" = /usr/local/directadmin/plugins/dapg ] || {
	echo "FOUT: de plugin moet in /usr/local/directadmin/plugins/dapg staan (nu: $home)"; exit 1; }

# Nooit de eigenaar uit het pakket overnemen: dat nummer kan van een klant zijn.
# Wat als root draait, mag bovendien alleen root kunnen wijzigen.
chown -R diradmin:diradmin "$home" || exit 1
chown -R root:root "$home/bin" "$home/lib" "$home/hooks" "$home/scripts" "$home/web" "$home/keys" "$home/admin" "$home/user" "$home/systemd"
chmod -R u=rwX,go=rX "$home"
chmod 0755 "$home"/bin/dapg "$home"/hooks/*.sh "$home"/scripts/*.sh "$home"/admin/index.html "$home"/user/index.html

"$home/bin/dapg" preflight || { echo "De installatie is niet gestart; er is niets gewijzigd aan bestaande software."; exit 1; }

for u in dapg dapg-import; do
	getent passwd "$u" > /dev/null || useradd --system --user-group --no-create-home --home-dir /nonexistent --shell /sbin/nologin "$u" || exit 1
done
install -d -m 0755 /etc/dapg /var/lib/dapg
install -d -m 0750 -o root -g dapg /var/lib/dapg/accounts /var/log/dapg
install -d -m 0711 /var/lib/dapg/tmp
install -d -m 0755 /var/spool/dapg
install -d -m 0750 -o dapg -g dapg /var/spool/dapg/queue /var/spool/dapg/new /var/spool/dapg/locks
install -d -m 0750 -o root -g dapg /var/spool/dapg/jobs /var/spool/dapg/files
[ -f /etc/dapg/dapg.conf ] || printf '# Instellingen van dapg. Wijzigen met: dapg set <instelling> <waarde>\nPG_MAJOR=18\n' > /etc/dapg/dapg.conf
for s in user:dapg admin:root; do
	f=/var/lib/dapg/web-${s%%:*}.key
	[ -s "$f" ] || (umask 027; head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n' > "$f"); chown "root:${s##*:}" "$f"; chmod 0640 "$f"
done

"$home/bin/dapg" cb-hooks install
"$home/bin/dapg" package-item add
"$home/bin/dapg" accounts-sync
ln -sfn "$home/bin/dapg" /usr/local/bin/dapg
install -m 0644 "$home"/systemd/dapg-* /etc/systemd/system/
systemctl daemon-reload
systemctl enable -q --now dapg-worker.path dapg-maintenance.timer || exit 1

if grep -q '^MAJOR=' /var/lib/dapg/server.state 2>/dev/null; then
	echo "PostgreSQL was al geïnstalleerd en blijft ongewijzigd."
elif [ "${DAPG_WAIT:-no}" = yes ]; then
	"$home/bin/dapg" task install; rc=$?
	cat /var/log/dapg/task.log
	exit $rc
else
	"$home/bin/dapg" task-start install || exit 1
	echo "De plugin staat klaar. PostgreSQL, pgvector en de PHP-koppeling worden nu geïnstalleerd;"
	echo "volg de voortgang op de beheerpagina PostgreSQL."
fi
exit 0
