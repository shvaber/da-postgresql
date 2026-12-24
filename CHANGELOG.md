# Wijzigingen

## 2.4.0

Nieuw

- **Meldingen als bericht van DirectAdmin**, met e-mail voor beheerders die dat zo hebben ingesteld. Meldingen die bij elkaar horen komen in één bericht. Testen: knop **Testbericht sturen** of `dapg notify --test`; uitzetten: `NOTIFY`.
- **Waarschuwing bij een vollopende schijf**: elk kwartier, vanaf 90% (`DISK_WARN`), met de grootste accounts erbij.
- **Dagelijkse controle van de PHP-koppeling**: ontbrekende extensies na een nieuwe PHP-versie of herbouw, PHP-FPM dat nog zonder de extensies draait, en een echte verbinding.
- **Schijfruimte per pakket**: pakketveld "PostgreSQL schijfruimte (MB)". Aan de limiet kan een klant niets meer aanmaken of importeren; websites blijven werken. Zonder waarde in het pakket geldt `DEFAULT_SIZE`, standaard geen limiet.
- **Dagelijkse serverback-up** met bewaartermijn, los van de accountback-up. Standaard uit; aanzetten met `BACKUP`. Nieuw: `dapg backup`, `dapg backup-list` en `dapg backup-restore`.
- **Geheugen afgestemd op de server** (`MEMORY_PERCENT`, standaard 10%). Draait PostgreSQL al, dan gebeurt dat pas na **Toepassen en herstarten** op de beheerpagina of `dapg apply`.
- **Melding bij een nieuwe versie van de plugin**, op de beheerpagina en in de Plugin Manager, die hem ook kan bijwerken.
- **`dapg account-rename`**: databases en gebruikers omzetten nadat een account in DirectAdmin is hernoemd. Wachtwoorden blijven gelijk.

Verbeterd

- `dapg apply` zet de vorige instellingen terug als PostgreSQL met de nieuwe niet start.
- Een oude PHP-map die niet meer in CustomBuild staat, telt niet meer mee. Eerder meldde de plugin daardoor "bouwen mislukt" terwijl alles in orde was.
- Een klant met shelltoegang kon beheeracties zoals een update tegenhouden door de vergrendelbestanden in `/run/lock` vast te houden. Ze staan nu in een map die alleen root kan openen.
- De lijst met meldingen, waar namen van klanten in staan, is alleen nog leesbaar voor root.

## 2.3.0

- Adminer 6.3.3 om databases in de browser te beheren, zoals phpMyAdmin bij MySQL. Klanten openen het met de knop **Openen in Adminer** op hun pagina PostgreSQL en zijn dan meteen ingelogd.
- Die knop maakt een tijdelijke login `sso.<account>` met dezelfde rechten als de eigen gebruikers van het account. De login vervalt na 4 uur (instelling `ADMINER_HOURS`) en het onderhoud ruimt hem op. Blokkeren en verwijderen van het account nemen hem mee.
- Adminer werkt alleen met PostgreSQL op deze server en alleen met die tijdelijke login. Gewone wachtwoorden worden er niet geprobeerd, en andere databasesoorten (SQLite, MySQL) zijn dicht.
- Adminer staat als webapp van CustomBuild op `/dapg-adminer` (via `custom/webapps.list` en `da build rewrite_confs`), voor Apache, nginx, nginx met Apache en OpenLiteSpeed. Het programma zelf staat buiten de webmap.
- Checklist, beheerpagina en `dapg status` tonen Adminer. Nieuw: `dapg adminer`, `dapg adminer remove` en de instellingen `ADMINER` en `ADMINER_HOURS`.
- `dapg php-check`: per PHP-versie of `pgsql` en `pdo_pgsql` geladen zijn, ook in PHP-FPM, en of PHP PostgreSQL bereikt. Verandert niets.
- Plugin bijwerken zet Adminer er ook op als PostgreSQL al actief is. Plugin verwijderen of PostgreSQL verwijderen haalt Adminer weg; een eigen regel van de beheerder in `webapps.list` blijft staan.

## 2.2.0

- Pagina's in de stijl van de DirectAdmin-skin Evolution: dezelfde kaders, knoppen, tabellen, kleuren en hetzelfde lettertype. In Evolution volgt de plugin de lichte of donkere modus en eigen kleuren van de server.
- Het pakket heet `dapg.tar.gz`, zonder versienummer. DirectAdmin maakt de pluginmap aan op basis van de bestandsnaam tot de eerste punt, waardoor `dapg-2.1.0.tar.gz` in `plugins/dapg-2` belandde en niet installeerde.
- Duidelijke melding als de plugin in een andere map staat, met wat je moet doen.
- Een kopie in een andere map verwijderen in de Plugin Manager haalt niets meer weg van de echte plugin.

## 2.1.0

- Checklist op de beheerpagina: na het installeren van de plugin zie je per onderdeel of de server klaar is. PostgreSQL komt pas als je op Activeren klikt.
- Het installeren van de plugin verandert niets meer aan de software op de server.
- PostgreSQL volledig verwijderen, met alle databases, na een export per database. Lukt de export niet, dan blijft alles staan.
- De plugin houdt bij welke pakketten hij zelf installeerde; alleen die gaan er bij verwijderen af.
- Opdrachten `dapg preflight` en `dapg remove-server`.

## 2.0.0

Nieuw opgezet. Vervangt de vorige plugin in deze repository; die blijft in de git-geschiedenis.

- Installeert PostgreSQL en pgvector zelf, met keuze uit versie 16 tot en met 19.
- Versiebeheer via CustomBuild: `postgresql`, `pgvector` en `postgresql_upgrade`.
- Back-up, herstel, blokkeren en verwijderen via de hooks van DirectAdmin.
- Nieuwe beheer- en klantpagina's.
- Plugin-id is `dapg`, zodat hij naast de oude plugin `postgresql` kan staan.
