# PostgreSQL voor DirectAdmin

Plugin die PostgreSQL met pgvector op een DirectAdmin-server zet en klanten hun
eigen databases laat beheren. Installeren is één stap; versies beheer je via
CustomBuild of de beheerpagina.

## Wat je krijgt

**Beheerder** (menu PostgreSQL)

- PostgreSQL 16, 17, 18 of 19 met pgvector, uit de pakketbron van postgresql.org. Standaard 18.
- Kleine updates van PostgreSQL en pgvector lopen mee met `da build updates`.
- Overstappen naar een nieuwe hoofdversie, met terugval als het misgaat.
- `pgsql` en `pdo_pgsql` voor alle PHP-versies, gebouwd door CustomBuild.
- Een limiet per pakket (veld "PostgreSQL databases").

**Klant** (menu PostgreSQL)

- Databases en gebruikers aanmaken, wachtwoorden vernieuwen, toegang regelen.
- pgvector staat in elke database klaar; andere veilige extensies zijn aan te zetten.
- Export en import via de map `pgsql_backups` in de homedir.

**DirectAdmin zelf**

- Databases zitten in de accountback-up en komen terug bij herstel, met gebruikers en wachtwoorden. Wat er al staat, wordt nooit overschreven.
- Blokkeren, deblokkeren, pakketwijziging en verwijderen van een account werken door in PostgreSQL.

## Nodig

- AlmaLinux of Rocky Linux 8, 9 of 10, Debian 12 of 13, Ubuntu 22.04 of 24.04. Op versie 8 is PostgreSQL 19 er niet.
- DirectAdmin 1.689 of nieuwer, met CustomBuild en PHP 7.4 of nieuwer op `/usr/local/bin/php`.
- 1,5 GB vrije ruimte en uitgaand verkeer naar postgresql.org.

De rest installeert de plugin zelf. Ontbreekt er iets, dan stopt hij vóór er iets is gewijzigd.

## Installeren

Pakket maken:

```bash
./build.sh
```

Upload `dist/dapg-2.0.0.tar.gz` in DirectAdmin bij Plugin Manager, of op de server:

```bash
mkdir -p /usr/local/directadmin/plugins/dapg && tar xzf dapg-2.0.0.tar.gz -C /usr/local/directadmin/plugins/dapg && /usr/local/directadmin/plugins/dapg/scripts/install.sh
```

PostgreSQL wordt daarna op de achtergrond geïnstalleerd. De voortgang staat op de
beheerpagina. Een andere versie dan 18? Zet die vooraf klaar:

```bash
mkdir -p /etc/dapg && echo PG_MAJOR=17 > /etc/dapg/dapg.conf
```

## Versies beheren

| Wat | CustomBuild | Los |
| --- | --- | --- |
| PostgreSQL bijwerken binnen de versie | `da build postgresql` | `dapg update` |
| pgvector bijwerken | `da build pgvector` | `dapg pgvector` |
| Naar een nieuwe hoofdversie | `da build postgresql_upgrade` | `dapg upgrade` |
| Beschikbare updates tonen | `da build show_updates` | `dapg status` |

Kies de hoofdversie eerst, en stap dan over:

```bash
dapg set PG_MAJOR 19
```

```bash
da build postgresql_upgrade
```

Bij een upgrade wordt de data gekopieerd en blijft het origineel staan. Tijdens het
omzetten is PostgreSQL niet bereikbaar. Lukt het niet, dan draait de oude versie weer
verder op dezelfde poort. Werkt alles, dan verwijdert `dapg upgrade-cleanup` de oude data.

De plugin staat niet in de lijst op de CustomBuild-pagina van DirectAdmin. Die lijst
komt uit een vaste tabel in CustomBuild waar plugins niets aan kunnen toevoegen.
Na een eigen opdracht toont CustomBuild ook altijd zijn hulptekst; de uitkomst staat onderaan.

## Wat de plugin wel en niet aanraakt

| Onderdeel | Wat er gebeurt |
| --- | --- |
| Hooks van DirectAdmin | In de eigen map van de plugin. `scripts/custom/` blijft onaangeroerd. |
| Hooks van CustomBuild | Eigen bestanden `custom/hooks/<opdracht>/<pre of post>/dapg.sh`, naast wat er al staat. |
| Pakketbron | Eigen bronbestand dat alleen PostgreSQL en pgvector mag leveren. Een bestaande bron van postgresql.org blijft staan. |
| Bestaande PostgreSQL | Blijft draaien met eigen data en poort. De plugin neemt een vrije poort vanaf 5432. |
| Pakketvelden | Eén regel `postgresql=` in `custom_package_items.conf`, alleen als die er nog niet is. |
| Netwerk | PostgreSQL luistert alleen op localhost. Er gaat geen poort open in de firewall. |

Op Debian en Ubuntu worden de gedeelde hulppakketten `postgresql-common` en `libpq5`
wel bijgewerkt naar de versie van postgresql.org. Draait daar al dezelfde hoofdversie,
dan weigert de installatie en kies je een andere.

## Instellingen

In `/etc/dapg/dapg.conf`, te wijzigen met `dapg set <naam> <waarde>`:

| Naam | Standaard | Betekenis |
| --- | --- | --- |
| `PG_MAJOR` | 18 | Gekozen hoofdversie |
| `DEFAULT_LIMIT` | 5 | Databases per account als het pakket niets aangeeft |
| `CONNECTIONS_PER_USER` | 20 | Verbindingen per databasegebruiker |
| `CONNECTIONS_PER_ACCOUNT` | 40 | Verbindingen voor alle gebruikers van één account samen |
| `MAX_CONNECTIONS` | 200 | Verbindingen in totaal (daarna `dapg apply`) |
| `TEMP_FILE_LIMIT` | 2GB | Tijdelijke schijfruimte per sessie (daarna `dapg apply`) |
| `FOLLOW_DA_UPDATES` | yes | Meelopen met `da build updates` |
| `PHP_EXTENSIONS` | yes | PHP-koppeling bouwen |
| `ACCOUNT_BACKUP` | yes | Opnemen in de accountback-up |

## Beveiliging

- De klantpagina draait niet als root en kan alleen bij databases van het eigen account.
- Elke database heeft een eigen eigenaar; klanten kunnen niet bij elkaars databases verbinden.
- Niemand logt in als superuser. Wachtwoorden worden alleen versleuteld (SCRAM) bewaard en één keer getoond.
- Dumps worden ingelezen door een aparte systeemgebruiker met tijdelijke rechten op één database.
- Verbindingen, tijdelijke ruimte en aantallen zijn begrensd. De grootte van een database niet: PostgreSQL kent geen quota per klant. Houd het schijfgebruik in de gaten.

Klanten kunnen op een gedeelde PostgreSQL de namen van andere databases en gebruikers
opvragen. Zo werkt PostgreSQL; bij de inhoud kunnen ze niet.

## Back-up en herstel

De databases gaan mee in elke accountback-up van DirectAdmin, in `backup/postgresql/`.

Bij herstel komt alleen terug wat er niet meer is. DirectAdmin vertelt een plugin namelijk
niet wat er in het herstelvenster is aangevinkt. Wie alleen zijn e-mail terugzet, mag geen
oude database over de huidige heen krijgen. Bestaat een database nog, dan staat de versie
uit de back-up als bestand in `pgsql_backups` en kan de klant die importeren met
"Huidige inhoud vervangen". De beheerpagina meldt dit.

Alleen PostgreSQL terugzetten uit een back-upbestand:

```bash
dapg account-restore <account> /pad/naar/user.admin.account.tar.gz
```

## Een accountnaam die opnieuw wordt gebruikt

Hangen er nog databases aan een naam (account hernoemd, of verwijderd toen de plugin weg
was), dan blijft PostgreSQL voor het nieuwe account met die naam dicht. De beheerpagina
meldt dat. Kies dan:

| Opdracht | Gevolg |
| --- | --- |
| `dapg account-purge <account>` | Verwijdert de oude databases definitief en geeft het account vrij |
| `dapg account-release <account>` | Geeft het nieuwe account toegang tot de oude databases |

## Goed om te weten

- **Account hernoemen** gaat niet vanzelf mee: DirectAdmin heeft daar geen hook voor. De databases blijven werken onder de oude naam, maar de klant ziet ze niet meer op de pagina. Maak vooraf een export.
- **Databases van de oude plugin `postgresql`** worden niet overgezet. Beide plugins kunnen naast elkaar draaien; overzetten gaat met een export en import.
- **Schijfgebruik** telt alleen mee als `count_other_disk_usage=1` in `directadmin.conf` staat. De plugin zet dat niet aan.
- **Import en export** mogen twee uur duren. Er lopen er hooguit drie tegelijk, één per klant.
- **Verwijderen** van de plugin haalt alles weg uit DirectAdmin, CustomBuild en systemd. PostgreSQL en de databases blijven draaien.

## Problemen oplossen

| Waar | Wat |
| --- | --- |
| `dapg status` | Versies, poort, dienst |
| `/var/log/dapg/task.log` | Laatste installatie of upgrade |
| `/var/log/dapg/dapg.log` | Alles wat de hooks deden |
| Beheerpagina | Meldingen die aandacht vragen, zoals een mislukte back-up |

## Testen

`tests/all.sh` bouwt wegwerpservers in Docker en doorloopt installatie, beheer, scheiding
tussen klanten, back-up en herstel, upgrade, mislukte installaties en verwijdering.

## Herkomst

Zie [NOTICE](NOTICE). Licentie: Apache 2.0.
