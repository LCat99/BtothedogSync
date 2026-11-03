# BtothedogSync

Kleines World-of-Warcraft-Addon (WoW Forever, Interface 16001), das Charakterdaten für eine private Übersichtsseite sammelt.

**Was es speichert** (nur lesend, über die normale Addon-Schnittstelle):
- Level, Erfahrung, Gold, Gilde, Zone, /played
- Berufe mit Skill, gelernten Rezepten und deren Materialien (beim Öffnen des Berufsfensters)
- Taschen- und Bankinhalt (Bank beim Öffnen der Bank)
- Ausrüstung und Ruf

Alles landet in der SavedVariable `BtothedogSyncDB`, die WoW beim Ausloggen bzw. `/reload` nach
`WTF\Account\<Konto>\SavedVariables\BtothedogSync.lua` schreibt.

Das Addon führt keine Aktionen aus, ruft keine geschützten Funktionen auf, verändert keine Oberfläche und kommuniziert mit niemandem.

**Befehle:** `/btd` zeigt, was gespeichert ist · `/btd scan` liest alles neu ein.

**Installation:** Ordner `BtothedogSync` nach `World of Warcraft\_forever_\Interface\AddOns\` kopieren.
