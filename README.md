# Church of Barsik – Icarus-Mods

Mods für den privaten Icarus-Server „Church of Barsik“.

## Für Mitspieler

1. **[ChurchOfBarsik_Icarus.bat](https://github.com/Rawrll3D/icarus-mods/releases/latest/download/ChurchOfBarsik_Icarus.bat)** herunterladen (einmalig).
2. Icarus beenden, Doppelklick auf die .bat.
   Falls Windows „Der Computer wurde durch Windows geschützt“ meldet: „Weitere Informationen“ → „Trotzdem ausführen“.
3. Die .bat lädt die neueste Version, installiert sie und merkt sich die Version.
   **Für Updates einfach dieselbe .bat wieder starten.**

Von Hand: Die Zip aus dem [neuesten Release](https://github.com/Rawrll3D/icarus-mods/releases/latest) entpacken, `INSTALLIEREN.bat` starten (Anleitung liegt bei).

## Was drin ist

| Teil | Wo es läuft | Funktion |
|---|---|---|
| `ChurchOfBarsik_XP2x_P.pak` | Server + Spieler | doppelte Erfahrung |
| `ChurchOfBarsik_ToolYield2x_P.pak` | Server + Spieler | doppelter Werkzeug-Ertrag |
| `ChurchOfBarsik_RepairBench_P.pak` | Server + Spieler | Reparaturbank ab Stufe 1, billig, Reparatur ohne Material |
| `ChurchOfBarsik_StorageNames_P.pak` | Server + Spieler | Kisten: "F halten: Umbenennen" |
| `server/BarsikRepair` (UE4SS-Lua) | nur Server | Werkbank benutzen = kostenlos reparieren; Reparaturbank sortiert danach den Rucksack in Kisten im Umkreis ein; Server-Teil von Craft from Storage; speichert Kistennamen (`kistennamen.txt`) und verteilt sie |
| `client/BarsikCraft` (UE4SS-Lua) | Spieler | Craft from Storage: Stationen zählen Material aus Kisten im Umkreis (15 m) mit; Kistennamen: Textfeld nach F halten (Enter speichert), Name im Hinweis beim Draufschauen und als Fenstertitel |

Die Paks werden mit `paks/scripts` aus den Spieldaten des Servers gebaut (`data.pak`) und liegen nur im Release, nicht im Repository.

## Release bauen (Admin)

```powershell
powershell -File tools\build_release.ps1 -Version v1.0.0 -Veroeffentlichen -Notizen "Was ist neu"
```

UE4SS (MIT-Lizenz, https://github.com/UE4SS-RE/RE-UE4SS) ist im Release enthalten.
