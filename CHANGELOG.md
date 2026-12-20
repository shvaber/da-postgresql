# Wijzigingen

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
