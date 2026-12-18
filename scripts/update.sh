#!/bin/bash
# Bij een nieuwe versie van de plugin: zelfde stappen als de installatie. Een
# bestaande PostgreSQL blijft daarbij ongemoeid.
exec "$(dirname "$(readlink -f "$0")")/install.sh"
