# PostgreSQL voor DirectAdmin

Plugin die PostgreSQL met pgvector op een DirectAdmin-server zet en klanten hun
eigen databases laat beheren. Na het installeren controleert de beheerpagina of de
server er klaar voor is; staat alles op groen, dan klik je op Activeren. Versies beheer
je via CustomBuild of de beheerpagina.

## Wat je krijgt

**Beheerder** (menu PostgreSQL)

- PostgreSQL 16, 17, 18 of 19 met pgvector, uit de pakketbron van postgresql.org. Standaard 18.
- Kleine updates van PostgreSQL en pgvector lopen mee met `da build updates`.
- Overstappen naar een nieuwe hoofdversie, met terugval als het misgaat.
- `pgsql` en `pdo_pgsql` voor alle PHP-versies, gebouwd door CustomBuild.
- Een limiet per pakket op het aantal databases en op de schijfruimte.
- Bewaking van de schijf, de PHP-koppeling en back-ups, met een bericht in DirectAdmin als er iets is.
- Een dagelijkse serverback-up van alle databases, los van de accountback-up (standaard uit).
- Geheugen van PostgreSQL afgestemd op de grootte van de server.

**Klant** (menu PostgreSQL)

- Databases en gebruikers aanmaken, wachtwoorden vernieuwen, toegang regelen.
- pgvector staat in elke database klaar; andere veilige extensies zijn aan te zetten.
- Export en import via de map `pgsql_backups` in de homedir.
- **Openen in Adminer**: tabellen en gegevens beheren in de browser, zoals phpMyAdmin. Met één klik ingelogd, zonder wachtwoord.

**DirectAdmin zelf**

- Databases zitten in de accountback-up en komen terug bij herstel, met gebruikers en wachtwoorden. Wat er al staat, wordt nooit overschreven.
- Blokkeren, deblokkeren, pakketwijziging en verwijderen van een account werken door in PostgreSQL.

## Nodig

- AlmaLinux of Rocky Linux 8, 9 of 10, Debian 12 of 13, Ubuntu 22.04 of 24.04. Op versie 8 is PostgreSQL 19 er niet.
- DirectAdmin 1.689 of nieuwer, met CustomBuild en PHP 7.4 of nieuwer op `/usr/local/bin/php`.
- 1,5 GB vrije ruimte en uitgaand verkeer naar postgresql.org, en voor Adminer naar github.com.

De rest installeert de plugin zelf. Wat er nog ontbreekt, staat op de checklist van de beheerpagina.

## Installeren

Pakket maken:

```bash
./build.sh
```

Upload `dist/dapg.tar.gz` in DirectAdmin bij Plugin Manager. Het pakket staat ook bij
elke [release](https://github.com/YloXx/da-postgresql/releases/latest). Laat de naam
`dapg.tar.gz`: DirectAdmin maakt de map aan op basis van de bestandsnaam, tot de eerste punt.
Een pakket `dapg-2.1.0.tar.gz` komt dus in `plugins/dapg-2` terecht en weigert dan te
installeren. Verwijder die kopie in de Plugin Manager; dat raakt niets anders.

Op de server gaat het zo:

```bash
mkdir -p /usr/local/directadmin/plugins/dapg && tar xzf dapg.tar.gz -C /usr/local/directadmin/plugins/dapg && /usr/local/directadmin/plugins/dapg/scripts/install.sh
```

Dat zet alleen de plugin neer: pagina's, hooks, systemd-taken en het pakketveld.
Mist er iets wat de plugin zelf nodig heeft (DirectAdmin, PHP, systemd,
`plugins_allowed_run_as`), dan stopt hij en is er niets gewijzigd.

PostgreSQL zelf komt pas bij **Activeren**, op de beheerpagina PostgreSQL. Daar staat
eerst een checklist:

| Controle | Waarop |
| --- | --- |
| Besturingssysteem, DirectAdmin, PHP, systemd en curl | Wat de plugin nodig heeft |
| PostgreSQL-versie | Wordt die hier ondersteund; kies 16, 17, 18 of 19 |
| Bestaande installaties | Draait dezelfde versie hier al voor iets anders |
| Poort | Welke poort de plugin neemt; een bestaande PostgreSQL blijft op de zijne |
| Schijfruimte | Minstens 1,5 GB vrij in `/var/lib` |
| Pakketbron | Is postgresql.org bereikbaar en heeft het deze versie voor dit systeem |
| PHP-koppeling | Kan CustomBuild `pgsql` en `pdo_pgsql` toevoegen |

Een kruis moet eerst worden opgelost; Activeren kan pas als er geen meer zijn. Een
uitroepteken is een aandachtspunt dat activeren niet tegenhoudt. Bij Activeren loopt
de controle nog één keer, daarna volgt de installatie met de voortgang op de pagina.

Op de opdrachtregel gaat het net zo:

```bash
dapg preflight
```

```bash
dapg install
```

`da build postgresql` doet hetzelfde als `dapg install`.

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
| Pakketvelden | De regels `postgresql=` en `postgresql_size=` in `custom_package_items.conf`, alleen als ze er nog niet zijn. |
| Netwerk | PostgreSQL luistert alleen op localhost. Er gaat geen poort open in de firewall. |
| Webapps | Eén regel `dapg-adminer=dapg-adminer` in `custombuild/custom/webapps.list`, daarna `da build rewrite_confs`. Wat er al in die lijst stond, blijft staan. |

Op Debian en Ubuntu worden de gedeelde hulppakketten `postgresql-common` en `libpq5`
wel bijgewerkt naar de versie van postgresql.org. Draait daar al dezelfde hoofdversie,
dan weigert de installatie en kies je een andere.

## Instellingen

In `/etc/dapg/dapg.conf`, te wijzigen met `dapg set <naam> <waarde>`:

| Naam | Standaard | Betekenis |
| --- | --- | --- |
| `PG_MAJOR` | 18 | Gekozen hoofdversie |
| `DEFAULT_LIMIT` | 5 | Databases per account als het pakket niets aangeeft |
| `DEFAULT_SIZE` | unlimited | Schijfruimte per account in MB als het pakket niets aangeeft |
| `CONNECTIONS_PER_USER` | 20 | Verbindingen per databasegebruiker |
| `CONNECTIONS_PER_ACCOUNT` | 40 | Verbindingen voor alle gebruikers van één account samen |
| `MAX_CONNECTIONS` | 200 | Verbindingen in totaal (daarna `dapg apply`) |
| `TEMP_FILE_LIMIT` | 2GB | Tijdelijke schijfruimte per sessie (daarna `dapg apply`) |
| `MEMORY_PERCENT` | 10 | Deel van het geheugen voor PostgreSQL, 0 tot 40; 0 = standaard van PostgreSQL (daarna `dapg apply`) |
| `DISK_WARN` | 90 | Melding als de schijf met de data zoveel procent vol is (50 tot 97) |
| `NOTIFY` | yes | Meldingen ook als bericht van DirectAdmin versturen |
| `UPDATE_CHECK` | yes | Dagelijks kijken of er een nieuwe versie van de plugin is |
| `BACKUP` | no | Dagelijkse serverback-up maken |
| `BACKUP_DAYS` | 7 | Zoveel dagen blijven serverback-ups staan (1 tot 90) |
| `BACKUP_DIR` | /var/lib/dapg-backup | Map voor serverback-ups |
| `FOLLOW_DA_UPDATES` | yes | Meelopen met `da build updates` |
| `PHP_EXTENSIONS` | yes | PHP-koppeling bouwen |
| `ACCOUNT_BACKUP` | yes | Opnemen in de accountback-up |
| `ADMINER` | yes | Adminer installeren en bijwerken (uitzetten, daarna `dapg adminer remove`) |
| `ADMINER_HOURS` | 4 | Uren dat een login van Openen in Adminer geldig is (1 tot 24) |

### Geheugen

PostgreSQL gaat zelf uit van een kleine machine. De plugin reserveert `MEMORY_PERCENT`
procent van het geheugen voor buffers (minstens 128 MB, hooguit 8 GB) en leidt daar de
andere waarden van af. Op een DirectAdmin-server draaien ook MySQL, PHP en de webserver;
daarom is de standaard 10% en niet de 25% die voor een aparte databaseserver gebruikelijk is.

Nieuwe installaties krijgen dit meteen. Draaide PostgreSQL al voor versie 2.4.0, dan
verandert er pas iets als je op de beheerpagina **Toepassen en herstarten** kiest, of met
`dapg apply`. PostgreSQL is dan een paar seconden weg. Start het met de nieuwe
instellingen niet, dan zet de plugin de vorige terug. Eigen waarden met `ALTER SYSTEM` gaan voor.

## Bewaking en meldingen

Meldingen staan bovenaan de beheerpagina en gaan als bericht van DirectAdmin naar de
beheerders. Of daar ook een e-mail bij komt, kiest elke beheerder zelf bij de berichten in
DirectAdmin. Meldingen die bij elkaar horen, komen in één bericht; dezelfde melding wordt
hooguit eens per week verstuurd. Proberen of het aankomt: **Testbericht sturen** op de
beheerpagina, of `dapg notify --test`.

| Wat | Wanneer |
| --- | --- |
| Schijf met de PostgreSQL-data | Elk kwartier. Melding vanaf `DISK_WARN` procent, met de grootste accounts erbij, en dagelijks vanaf 98% of onder 1 GB vrij |
| Accounts over de schijfruimte van hun pakket | Elk kwartier; één melding per account |
| PHP-koppeling | Dagelijks: ontbreken `pgsql` of `pdo_pgsql` in een PHP-versie, draait PHP-FPM nog zonder, en kan PHP echt verbinden |
| Serverback-up | Na elke mislukte of onvolledige back-up, en als er drie dagen geen volledige is |
| Nieuwe versie van de plugin | Dagelijks; één melding per versie |

Voor de versiecontrole haalt de plugin alleen een versienummer op bij GitHub. Uitzetten:
`dapg set UPDATE_CHECK no`. Ook de Plugin Manager van DirectAdmin toont nieuwe versies en kan ze bijwerken.

## Schijfruimte per pakket

Het pakketveld "PostgreSQL schijfruimte (MB)" geldt voor alle databases van een account
samen. Bestaande pakketten hebben er nog geen waarde voor en krijgen `DEFAULT_SIZE`, dus geen limiet.

PostgreSQL kent geen harde limiet per database. Zit een account aan zijn limiet, dan kan de
klant geen database meer aanmaken en niets importeren; hij en de beheerder zien waarom.
Bestaande websites blijven werken en kunnen dus nog verder groeien. Terugzetten uit een
back-up mag altijd. Verwijderde rijen geven pas ruimte vrij na `VACUUM FULL` op die tabel.

## Adminer

Klanten openen Adminer met **Openen in Adminer** op hun pagina PostgreSQL, net als
phpMyAdmin voor MySQL. Er opent een nieuw tabblad op
`https://<hostnaam van de server>/dapg-adminer/` en ze zijn meteen ingelogd.

- De knop maakt een tijdelijke login `sso.<account>` met precies de rechten van de eigen
  gebruikers van het account. Een volgende klik maakt een nieuw wachtwoord; het vorige
  vervalt. Na `ADMINER_HOURS` uur kan de login niet meer verbinden en ruimt het dagelijks
  onderhoud hem op. Wat iemand ermee maakte, gaat dan over naar de database zelf.
- Adminer laat alleen die tijdelijke logins toe en verbindt alleen met PostgreSQL op
  deze server. Het inlogformulier is dus niet te gebruiken om wachtwoorden te raden of
  andere servers en bestanden te benaderen.
- In `/var/www/html/dapg-adminer` staat alleen een startbestand. Adminer zelf (gecontroleerd
  op de vaste controlesom) en de toegangsregels staan in `/var/lib/dapg/adminer`.
- Adminer draait met de PHP van de webapps (de eerste PHP-versie in CustomBuild) en heeft
  daar `pgsql` of `pdo_pgsql` nodig; dat regelt de PHP-koppeling.
- Gebruikt CustomBuild een eigen `httpd-alias.conf` of `webapps.conf` uit `custom/`, dan
  leest het `webapps.list` niet. De checklist meldt dat; zet `/dapg-adminer` dan zelf in
  dat bestand, op dezelfde manier als phpMyAdmin.

## Beveiliging

- De klantpagina draait niet als root en kan alleen bij databases van het eigen account.
- Elke database heeft een eigen eigenaar; klanten kunnen niet bij elkaars databases verbinden.
- Niemand logt in als superuser. Wachtwoorden worden alleen versleuteld (SCRAM) bewaard en één keer getoond.
- Dumps worden ingelezen door een aparte systeemgebruiker met tijdelijke rechten op één database.
- Verbindingen, tijdelijke ruimte en aantallen zijn begrensd. De schijfruimte per pakket remt groei, maar is geen harde grens; zie [Schijfruimte per pakket](#schijfruimte-per-pakket).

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

### Serverback-up

Een dagelijkse back-up van alle PostgreSQL-databases, los van de accountback-ups. Staat
standaard uit. Aanzetten kan op de beheerpagina of met:

```bash
dapg set BACKUP yes
```

- Elke nacht rond 02:15 komt er een map in `BACKUP_DIR`, met per account de databases en de
  gebruikers met hun versleutelde wachtwoorden. Alleen root kan erbij.
- Back-ups ouder dan `BACKUP_DAYS` dagen gaan weg nadat er een nieuwe is gemaakt. De laatste
  volledige blijft altijd staan.
- De back-up laat minstens 2 GB vrij. Past een account niet meer, dan gaat de rest door en krijg je een melding.
- PostgreSQL herstarten, bijwerken of upgraden kan niet zolang de back-up loopt.
- **De map staat op dezelfde server.** Kopieer hem ook naar een andere plek, of kies voor
  `BACKUP_DIR` een gekoppelde schijf. Is die schijf niet gekoppeld, dan mislukt de back-up
  met een melding en wordt er niets op de hoofdschijf gezet.

| Opdracht | Gevolg |
| --- | --- |
| `dapg backup` | Nu een back-up maken |
| `dapg backup-list [account]` | Welke back-ups er zijn |
| `dapg backup-restore <account> [back-up]` | Eén account terugzetten, standaard uit de nieuwste |
| `dapg backup-restore --all [back-up]` | Alle accounts terugzetten, bijvoorbeeld na een nieuwe installatie |

Ook hier wordt niets overschreven: bestaat een database nog, dan staat de versie uit de
back-up in `pgsql_backups` van de klant.

## Een account hernoemen

DirectAdmin heeft geen hook voor hernoemen, dus PostgreSQL gaat niet vanzelf mee. Hernoem
eerst het account zelf en zet daarna PostgreSQL om:

```bash
/usr/local/directadmin/scripts/change_username.sh oud nieuw
```

```bash
dapg account-rename oud nieuw
```

Databases en gebruikers krijgen het nieuwe voorvoegsel, de wachtwoorden blijven gelijk. Pas
daarna de naam van de database en de gebruiker aan in de instellingen van de websites; met
de oude namen kunnen ze niet meer verbinden. Tot je dit doet, blijven de websites werken op
de oude namen. Vergeet je het, dan meldt het dagelijks onderhoud welke opdracht nodig is.

## Een accountnaam die opnieuw wordt gebruikt

Hangen er nog databases aan een naam (account hernoemd, of verwijderd toen de plugin weg
was), dan blijft PostgreSQL voor het nieuwe account met die naam dicht. De beheerpagina
meldt dat. Kies dan:

| Opdracht | Gevolg |
| --- | --- |
| `dapg account-purge <account>` | Verwijdert de oude databases definitief en geeft het account vrij |
| `dapg account-release <account>` | Geeft het nieuwe account toegang tot de oude databases |

## Goed om te weten

- **Databases van de oude plugin `postgresql`** worden niet overgezet. Beide plugins kunnen naast elkaar draaien; overzetten gaat met een export en import.
- **Schijfgebruik** telt alleen mee als `count_other_disk_usage=1` in `directadmin.conf` staat. De plugin zet dat niet aan.
- **Import en export** mogen twee uur duren. Er lopen er hooguit drie tegelijk, één per klant.

## Verwijderen

Er zijn twee manieren, met een heel verschillend gevolg.

| Wat | Gevolg |
| --- | --- |
| Plugin verwijderen in de Plugin Manager | Haalt de plugin en Adminer weg uit DirectAdmin, CustomBuild en systemd. PostgreSQL en alle databases blijven draaien. Opnieuw installeren pakt alles weer op. |
| **PostgreSQL verwijderen** op de beheerpagina | Haalt PostgreSQL, pgvector en alle databases van alle klanten weg, na een export. De plugin blijft, zodat je opnieuw kunt activeren. |

PostgreSQL verwijderen vraagt om het woord `verwijderen` als bevestiging en gaat dan zo:

1. Klanten worden afgesloten, zodat de export compleet is.
2. Van elke database komt een export in `/var/lib/dapg-export-<datum>`, alleen voor root,
   met de databasegebruikers en een lijst welke database bij welk account hoorde.
   Er moet genoeg ruimte zijn; anders begint het niet.
3. Lukt de export niet, dan stopt het en krijgen klanten hun toegang terug. Er is dan niets verwijderd.
4. Daarna gaan de data, de pakketten en de pakketbron weg.

Pakketten gaan alleen weg als de plugin ze zelf heeft geïnstalleerd en niets anders ze
nodig heeft. Blijven staan: een andere PostgreSQL op de server, `postgresql-common` en
`libpq5` op Debian en Ubuntu, de gebruiker `postgres`, de PHP-extensies `pgsql` en
`pdo_pgsql` en de bestanden in `pgsql_backups` van klanten. De export bewaart de plugin;
die ruim je zelf op als je hem niet meer nodig hebt. Serverback-ups blijven ook staan.

Op de opdrachtregel laat `dapg remove-server` eerst zien wat er gebeurt;
`dapg remove-server --confirm` voert het uit. Wordt het verwijderen onderbroken, dan
blijven klanten afgesloten. `dapg remove-server --confirm` maakt het dan af,
`dapg remove-server --cancel` breekt het af zolang PostgreSQL nog draait. Op de
beheerpagina staan dezelfde twee knoppen.

Een database uit de export terugzetten na opnieuw activeren: maak de database aan op de
klantpagina, zet het `.dump`-bestand in `pgsql_backups` van de klant en kies Importeren.

## Problemen oplossen

| Waar | Wat |
| --- | --- |
| `dapg status` | Versies, poort, dienst, schijf, geheugen en back-up |
| `dapg php-check` | Per PHP-versie: zijn `pgsql` en `pdo_pgsql` geladen (ook in PHP-FPM), moet PHP-FPM nog herstarten en bereikt PHP PostgreSQL |
| `/var/log/dapg/task.log` | Laatste installatie of upgrade |
| `/var/log/dapg/dapg.log` | Alles wat de hooks deden |
| Beheerpagina | Meldingen die aandacht vragen, zoals een mislukte back-up |

## Testen

`tests/all.sh` bouwt wegwerpservers in Docker en doorloopt installatie, beheer, scheiding
tussen klanten, back-up en herstel, bewaking, hernoemen, upgrade, mislukte installaties,
de checklist en het verwijderen van de plugin en van PostgreSQL. Adminer wordt daarbij echt gedownload
en via PHP als de gebruiker `webapps` aangesproken, met de knop uit de klantpagina. Per systeem draaien er drie delen tegelijk, elk in een
eigen container; `PARTS="b" tests/all.sh debian12:17` draait er een.

## Een release maken

`build.sh` maakt `dist/dapg.tar.gz`, `dist/dapg.zip` en `dist/version.txt`. Zet ze alle drie
bij de release: uit `version.txt` leest de plugin of er een nieuwe versie is, en
`dapg.tar.gz` is wat de Plugin Manager dan ophaalt.

## Herkomst

Zie [NOTICE](NOTICE). Licentie: Apache 2.0.
