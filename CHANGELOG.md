# Wijzigingen

## 2.0.0

Nieuw opgezet. Vervangt de vorige plugin in deze repository; die blijft in de git-geschiedenis.

- Installeert PostgreSQL en pgvector zelf, met keuze uit versie 16 tot en met 19.
- Versiebeheer via CustomBuild: `postgresql`, `pgvector` en `postgresql_upgrade`.
- Back-up, herstel, blokkeren en verwijderen via de hooks van DirectAdmin.
- Nieuwe beheer- en klantpagina's.
- Plugin-id is `dapg`, zodat hij naast de oude plugin `postgresql` kan staan.
