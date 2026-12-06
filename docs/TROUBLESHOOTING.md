# Wenn etwas nicht laeuft

## `install.ps1 cannot be loaded because running scripts is disabled`

Das ist die Execution Policy von Windows, nicht das Skript. Pro Aufruf
umgehen, ohne etwas dauerhaft zu aendern:

```powershell
powershell -ExecutionPolicy Bypass -File .\install.ps1 -InstallUE4SS
```

Wer es dauerhaft will: `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`.

Erste Anlaufstelle ist immer `<Spiel>/RunningTrain/Mods/RTModLoader.log`.
Im Spiel liefert **F10** einen Statusabzug in dieselbe Datei.

## Der Log bleibt leer / existiert nicht

Dann hat **UE4SS selbst** nicht angedockt, nicht der Loader.

Das Spiel laeuft auf **UE 5.7**. UE 5.7 wird nur von UE4SS *experimental*
unterstuetzt, nicht vom stabilen v3.0.1. Und auch der experimentelle Build
findet seine Einsprungpunkte per AOB-Scan, der pro Spiel abweichen kann — die
UE4SS-Dokumentation sagt selbst, dass es keine Plug-and-play-Loesung ist.

Zu pruefen, in dieser Reihenfolge:

1. Liegen `dwmapi.dll` und der Ordner `ue4ss\` in
   `RunningTrain\Binaries\Win64\`?
2. Schreibt UE4SS sein eigenes `ue4ss\UE4SS.log`? Steht dort etwas von
   fehlgeschlagenen Signaturen, fehlen Offsets fuer diesen Build.
3. Steht `RTModLoader : 1` in `ue4ss\Mods\mods.txt`?

Fehlende AOB-Signaturen loest man in UE4SS (`UE4SS-settings.ini`, bzw. eigene
Signaturen unter `ue4ss\Mods\shared\`), nicht im Loader. Communitys anderer
5.7-Titel veroeffentlichen solche Signaturen; dieselbe Datei funktioniert hier,
sofern die Engine-Version uebereinstimmt.

## Der Loader startet, findet aber keine Mods

Der Log nennt den gescannten Pfad und wie gelistet wurde
(`mods.txt` oder Verzeichnislisting).

- Liegt der Mod-Ordner direkt unter `RunningTrain\Mods\`, also
  `Mods\MeinZug\rtmod.json` und nicht `Mods\MeinZug\MeinZug\rtmod.json`?
- Zeigt der Log `skipping ... (…)`, nennt die Klammer den Grund.
- Ist `io.popen` gesperrt, bleibt das Listing leer. Dann den Ordnernamen in
  `Mods\mods.txt` eintragen, eine Zeile pro Mod.

Gegenprobe ausserhalb des Spiels:

```
cd RTModKit\loader\tests
lua54 test_lua_modules.lua "<Pfad zum Mod-Ordner>"
```

## Mod wird geladen, der Zug sieht aber unveraendert aus

Der Log zeigt je Wagen `bound N mesh(es)`.

- `the train has no component X` — der Manifest-Schluessel ist kein
  Komponentenname aus `PyBP_Base_Train`. Gueltig sind `Base_CHASIS`,
  `BaseDoorLL`, `BaseDoorLR`, `BaseDoorRL`, `BaseDoorRR`, `BaseDoorL_LIT`,
  `BaseDoorR_LIT`, `Car_EXT_Glass`, `Car_INT_Glass`.
- `ProceduralMeshComponent class not found` — der Scan der Shipping-Exe zeigt
  das Modul als vorhanden, aber UE4SS kann die Klasse nicht aufloesen. Dann
  hilft nur das `cooked`-Profil.
- `UE4SS cannot construct objects in this build` — `StaticConstructObject`
  fehlt. Der Log listet beim Start alle fehlenden Einsprungpunkte.

## Tueren bewegen sich nicht oder falsch

Die Tuerbewegung kommt vollstaendig vom Spiel: die Mod-Geometrie haengt als
Kind an `BaseDoorLL`/`LR`/`RL`/`RR` und folgt deren Timeline. Bewegt sich
nichts, ist das Mesh nicht an die Tuerkomponente gebunden, sondern woanders —
im Log nachsehen, welche Komponente es bekommen hat.

Gehen die Tueren zur falschen Seite auf, stimmt die Seitenzuordnung nicht.
`forge inspect` zeigt sie:

```
1. side L @ X=  -710.8  BaseDoorLL (travel 65cm along -X), BaseDoorLR (travel 65cm along +X)
   boarding socket at (-710.75, -143.5, 0.0) yaw -90
```

Seite `L` muss **negatives Y** haben. Passt das nicht, war die
Achsenzuordnung beim Import falsch: `--forward` und `--up` entsprechend setzen.
Beim JR-East-701-Modell liegen die Wagen entlang X, dort ist `--forward x --up z`
richtig.

## Falscher Maßstab oder falsche Ausrichtung

`forge inspect` misst und sagt, was nicht passt; `--fix` korrigiert Maßstab und
Pivot. Typisch:

- `the model looks to be in metres` — Unreal rechnet in Zentimetern. `--fix`
  skaliert um 100.
- `long axis is Y, not X` — mit `--forward` die richtige Quellachse angeben.
- `pivot is not where the game expects` — `--fix` zentriert und setzt den
  Ursprung auf Schienenhoehe.

## Zu viele Dreiecke

`ProceduralMeshComponent` hat keine LODs, darum die Budgetwarnung ab 60.000 und
der Abbruch ab 150.000 Dreiecken pro Wagen. Entweder in Blender dezimieren oder
`--profile cooked` nehmen, dann liefert der Editor Nanite und LODs.

## Volle Asset-Werte lesen (`.usmap`)

Die Recon in `GAME_INTERNALS.md` beruht auf Name-Maps, weil der Build
*unversioned properties* kocht. Fuer echte Property-*Werte* braucht es eine
`.usmap`, und die laesst sich nur aus dem laufenden Spiel ziehen.

Der installierte UE4SS-Build kann das: **F11 im Spiel** (der Loader haengt den
Keybind an `DumpUSMAP()`), alternativ `CTRL`+`Numpad 5` oder der Tab *Dumpers*
in der UE4SS-GUI-Konsole. Blueprint-generierte Enums und Structs sind dabei
standardmaessig enthalten — also genau `ETrainRoute`, `ETrainSeries` und die
Szenario-Row-Struct.

Mit dieser Datei liefert ein Offline-Extractor vollstaendiges JSON statt
blosser Name-Listen — damit sind unter anderem die Klartextnamen der Strecken
und Zugreihen lesbar, die sonst nur als `NewEnumerator7` erscheinen. Das
Werkzeug dafuer liegt nicht in diesem Repository.

Fuer den Loader selbst braucht es die `.usmap` nicht: er liest seine Werte zur
Laufzeit aus dem Spiel.
