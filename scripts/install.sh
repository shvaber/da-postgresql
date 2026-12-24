#!/bin/bash
# Wordt door DirectAdmin uitgevoerd na het uploaden van de plugin. Richt alleen
# de plugin in; PostgreSQL zelf komt pas als de beheerder op Activeren klikt.
set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

home=$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd) || exit 1
[ "$(id -u)" -eq 0 ] || { echo "FOUT: de installatie moet als root draaien"; exit 1; }
# DirectAdmin maakt de map aan op basis van de bestandsnaam van het pakket, tot de
# eerste punt: dapg-2.1.0.tar.gz komt in plugins/dapg-2 terecht.
[ "$home" = /usr/local/directadmin/plugins/dapg ] || {
	echo "FOUT: de plugin staat in $home, maar hoort in /usr/local/directadmin/plugins/dapg."
	echo "DirectAdmin haalt de mapnaam uit de bestandsnaam. Upload het pakket als dapg.tar.gz,"
	echo "zonder versienummer in de naam."
	echo "Er is niets gewijzigd. Verwijder ${home##*/} in de Plugin Manager; dat raakt niets anders."
	exit 1; }

# Nooit de eigenaar uit het pakket overnemen: dat nummer kan van een klant zijn.
# Wat als root draait, mag bovendien alleen root kunnen wijzigen.
chown -R diradmin:diradmin "$home" || exit 1
chown -R root:root "$home/bin" "$home/lib" "$home/hooks" "$home/scripts" "$home/web" "$home/keys" "$home/admin" "$home/user" "$home/systemd"
chmod -R u=rwX,go=rX "$home"
chmod 0755 "$home"/bin/dapg "$home"/hooks/*.sh "$home"/scripts/*.sh "$home"/admin/index.html "$home"/user/index.html "$home"/user/adminer.raw

"$home/bin/dapg" preflight plugin > /tmp/dapg-preflight.$$ 2>&1 || {
	cat /tmp/dapg-preflight.$$; rm -f /tmp/dapg-preflight.$$
	echo "De plugin is niet geïnstalleerd; er is niets gewijzigd."; exit 1; }
rm -f /tmp/dapg-preflight.$$

for u in dapg dapg-import; do
	getent passwd "$u" > /dev/null || useradd --system --user-group --no-create-home --home-dir /nonexistent --shell /sbin/nologin "$u" || exit 1
done
install -d -m 0755 /etc/dapg /var/lib/dapg
install -d -m 0750 -o root -g dapg /var/lib/dapg/accounts /var/log/dapg
install -d -m 0711 /var/lib/dapg/tmp
install -d -m 0700 -o root -g root /var/lib/dapg/locks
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
systemctl enable -q --now dapg-worker.path dapg-notify.path dapg-maintenance.timer dapg-watch.timer dapg-backup.timer || exit 1

if grep -q '^MAJOR=' /var/lib/dapg/server.state 2>/dev/null; then
	echo "PostgreSQL is al actief en blijft ongewijzigd."
	# Nieuw in deze versie van de plugin, of een nieuwere Adminer.
	"$home/bin/dapg" adminer || echo "LET OP: Adminer is niet bijgewerkt; dat probeert het dagelijks onderhoud opnieuw (of: dapg adminer)."
else
	echo "De plugin is geïnstalleerd. PostgreSQL zelf nog niet; eerst de controle:"
	echo
	"$home/bin/dapg" preflight
	echo
	echo "Activeer PostgreSQL op de beheerpagina PostgreSQL zodra alles in orde is,"
	echo "of op de opdrachtregel met: dapg install (of: da build postgresql)."
fi
exit 0
