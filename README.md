# BtothedogSync

Kleines World-of-Warcraft-Addon (WoW Forever, Interface 16001), das Charakterdaten für eine private Übersichtsseite sammelt.

**Was es speichert** (nur lesend, über die normale Addon-Schnittstelle):
- Level, Erfahrung, Gold, Gilde, Zone, /played
- Berufe mit Skill, gelernten Rezepten und deren Materialien (beim Öffnen des Berufsfensters)
- Taschen- und Bankinhalt (Bank beim Öffnen der Bank)
- Taschen-, Bank- und Schlüsselbundinhalt; anlegbare Gegenstände mit vollem Itemlink, Werten und Tooltip
- Ausrüstung mit Itemlink, Verzauberung (ID + Text), Random-Suffix, Werten, Tooltip und Haltbarkeit
- Talente aller drei Bäume (inkl. Talent-String im Wowhead-Format)
- Charakterwerte als Snapshot pro Gestalt (Katze, Bär, Caster …) samt aktiver Buffs, nur außerhalb des Kampfes
- Zauberbuch (Spell-IDs + Ränge), Fertigkeiten (Waffen, Reiten, Berufe)
- Raid-Vorbereitung: Attunement-Quests (Liste `QUESTS` oben in der Lua-Datei), alle abgeschlossenen Quest-IDs, Raid-Lockouts
- Ruf (mit Fraktions-ID), Währungen
- Alteractal-Tracker: Frostwolf-/Sturmlanzen-Ruf beim Betreten und Verlassen, Dauer, Sieg/Niederlage je Match
- Berufs-Cooldowns (Transmutationen, Mondstoff, Salzstreuer …): wann sie wieder bereit sind, als Unix-Zeit

Alles landet in der SavedVariable `BtothedogSyncDB`, die WoW beim Ausloggen bzw. `/reload` nach
`WTF\Account\<Konto>\SavedVariables\BtothedogSync.lua` schreibt.

Das Addon führt keine Aktionen aus, ruft keine geschützten Funktionen auf, verändert keine Oberfläche und kommuniziert mit niemandem.

**Befehle:** `/btd` zeigt, was gespeichert ist · `/btd scan` liest alles neu ein.

**Installation:** Ordner `BtothedogSync` nach `World of Warcraft\_forever_\Interface\AddOns\` kopieren.
