#!/bin/bash
# Verwijdert alles wat de plugin in DirectAdmin, CustomBuild en systemd heeft
# gezet. PostgreSQL zelf en de databases van klanten blijven staan en draaien.
set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
home=$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd) || exit 1
[ "$(id -u)" -eq 0 ] || { echo "FOUT: verwijderen moet als root"; exit 1; }
# Een kopie in een andere map (een pakket met een andere naam) is nooit
# geïnstalleerd. Die mag niets weghalen van de echte plugin in plugins/dapg.
[ "$home" = /usr/local/directadmin/plugins/dapg ] || {
	echo "Deze kopie in $home was niet geïnstalleerd; op de server is niets veranderd."; exit 0; }

if systemctl list-units --no-legend --state=activating 'dapg-task@*.service' dapg-backup.service | grep -q .; then
	echo "FOUT: er loopt nog een taak; wacht tot die klaar is"; exit 1
fi
systemctl disable -q --now dapg-worker.path dapg-notify.path dapg-maintenance.timer dapg-watch.timer dapg-backup.timer 2>/dev/null
systemctl stop -q dapg-notify.service dapg-watch.service 2>/dev/null
for f in worker.path worker.service notify.path notify.service maintenance.timer maintenance.service \
	watch.timer watch.service backup.timer backup.service task@.service; do rm -f "/etc/systemd/system/dapg-$f"; done
systemctl daemon-reload
"$home/bin/dapg" adminer remove
"$home/bin/dapg" cb-hooks remove
"$home/bin/dapg" package-item remove
[ "$(readlink /usr/local/bin/dapg 2>/dev/null)" = "$home/bin/dapg" ] && rm -f /usr/local/bin/dapg

echo "De plugin is verwijderd. PostgreSQL en alle databases staan er nog en blijven draaien."
echo "Opnieuw installeren van de plugin pakt ze gewoon weer op. Wil je PostgreSQL zelf ook weg,"
echo "installeer de plugin dan opnieuw en kies op de beheerpagina: PostgreSQL verwijderen."
exit 0
