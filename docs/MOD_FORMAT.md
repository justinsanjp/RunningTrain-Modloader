# Mod-Format (`rtmod.json`)

Ein Mod ist ein Ordner unter `<Spiel>/RunningTrain/Mods/`. Er enthaelt immer
`rtmod.json` und die Dateien, auf die das Manifest zeigt.

Dieses Dokument ist die Spezifikation: es beschreibt genau, was der Loader
liest. Der Konverter (RTTrainForge) schreibt so einen Ordner automatisch, liegt
aber nicht in diesem Repository — von Hand oder aus einem eigenen Werkzeug
heraus geht es mit dieser Beschreibung ebenfalls.

```
Mods/
  JRE701_Green/
    rtmod.json
    meshes/
      Mc701_106/body.rtmesh
      Mc701_106/door_LL.rtmesh
      ...
      T700_1001/...
      Tc700_106/...
    textures/
      JRE_Mc701_106_tex.png
    content.pak          (nur beim "cooked"-Profil)
  mods.txt               (optionaler Index, vom Installer angelegt)
  RTModLoader.log        (vom Loader geschrieben)
```

## Die zwei Profile

| | `runtime` | `cooked` |
|---|---|---|
| Geometrie | `.rtmesh` -> `ProceduralMeshComponent` | echte `StaticMesh`-Assets im Pak |
| UE 5.7 Editor noetig | nein | ja |
| Nanite / LODs / Collision | nein | ja |
| Einrichtungsaufwand | keiner | Projekt anlegen und kochen |

Grund fuer die Zweiteilung: `BuildFromMeshDescriptions` ist im Shipping-Build
**nicht** einkompiliert, zur Laufzeit gebaute `StaticMesh` sind also unmoeglich.
`ProceduralMeshComponent` samt `CreateMeshSection` ist vorhanden und traegt das
`runtime`-Profil (siehe `GAME_INTERNALS.md` 9).

## Pflichtfelder

```json
{
  "manifest_version": 1,
  "id": "jre701_green",
  "name": "JR East 701 (gruen)",
  "kind": "train",
  "profile": "runtime"
}
```

`id` muss eindeutig sein; bei Kollision gewinnt der zuerst geladene Mod und der
zweite wird mit Meldung uebergangen. `kind` ist `train` oder `route`.

## Zug-Mods

```json
"train": {
  "class_colour": "#1E8738",
  "consist": ["Mc701_106", "T700_1001", "Tc700_106"],
  "physics": { "CONS_MaxSpeed": 110.0, "CONS_MaxAccel": 2.2 },
  "cars": [ { "...": "siehe unten" } ]
}
```

`consist` ist die Wagenreihung von vorne nach hinten. Die Reihenfolge in `cars`
entspricht ihr.

### Ein Wagen

```json
{
  "id": "Mc701_106",
  "meshes": {
    "Base_CHASIS": "meshes/Mc701_106/body.rtmesh",
    "BaseDoorLL":  "meshes/Mc701_106/door_LL.rtmesh",
    "BaseDoorLR":  "meshes/Mc701_106/door_LR.rtmesh",
    "BaseDoorRL":  "meshes/Mc701_106/door_RL.rtmesh",
    "BaseDoorRR":  "meshes/Mc701_106/door_RR.rtmesh"
  },
  "aux_meshes": { "pantograph": "meshes/Mc701_106/pantograph.rtmesh" },
  "doors": [ ... ],
  "boarding_sockets": [ ... ],
  "bounds": { "length_cm": 1951.5, "width_cm": 287.0, "height_cm": 431.4 }
}
```

Die Schluessel in `meshes` sind **Komponentennamen aus `PyBP_Base_Train`**. Der
Loader haengt die Mod-Geometrie als Kind an die jeweilige Stock-Komponente und
blendet deren Mesh an *dieser Instanz* aus. Dadurch bewegt die spieleigene
`DoorOpenTimeline` die eigenen Tuerfluegel mit, ohne dass hier Tuerlogik
existiert — und kein Stock-Asset wird angetastet.

Alles, was keiner Stock-Komponente entspricht, landet in `aux_meshes` und wird
als eigene Komponente angehaengt.

### Tueren

```json
{
  "component": "BaseDoorLL",
  "mesh": "meshes/Mc701_106/door_LL.rtmesh",
  "side": "L",
  "leaf": "L",
  "slide_axis": [-1.0, 0.0, 0.0],
  "travel_cm": 65.0,
  "leaf_count": 3,
  "closed_centres": [[-743.25, 143.5, 189.5], ...]
}
```

Hoechstens vier Eintraege, genau wie die Basisklasse vier Tuerkomponenten hat.
Ein Eintrag steht fuer **eine Fluegelgruppe**: alle Tuerfluegel einer Seite und
Position eines Wagens in einem Mesh, die gemeinsam verfahren. `travel_cm` setzt
`DOOR_AnimOffset`, damit auch breitere oder schmalere Tueren bundig aufgehen.

### Einstiegspunkte

```json
{ "side": "L", "location": [-710.75, -143.5, 0.0], "rotation": [0.0, -90.0, 0.0] }
```

Einer je physischer Tueroeffnung — speist `AllBoardingSocketLoc` /
`AllBoardingSocketRot`.

### Fahrphysik

Alle optional; was fehlt, behaelt den Wert der Basisklasse.

| Schluessel | Einheit | Default |
|---|---|---|
| `CONS_MaxSpeed` | km/h | 110.0 |
| `CONS_MaxAccel` | km/h/s | 2.2 |
| `CONS_BrakeMultipler` | Faktor | 1.0 |
| `CONS_BrakeResponseTime` | s | 0.6 |
| `CONS_BrakeRegTime` | s | 0.4 |
| `CONS_UseElectricCommand` | bool | false |
| `Cons_Throttle_Max` | Stufen | 5 |
| `Cons_Brake_Max` | Stufen | 8 |
| `Cons_MR_Max` / `Cons_MR_Min` | kPa | 880 / 750 |
| `Cons_BC_Max` | kPa | 440 |

## Routen-Mods

```json
{
  "manifest_version": 1,
  "id": "my_line",
  "name": "Meine Strecke",
  "kind": "route",
  "profile": "runtime",
  "route": {
    "scenarios": [
      {
        "service": "9001A",
        "start_station": "Akita",
        "end_station": "Oiwake",
        "length_km": 18.4,
        "train": "jre701_green",
        "compat_scenario_num": 0,
        "compat_train_series": 0,
        "timetable": [
          { "station": "Akita",   "depart": "06:12", "stop_time": 30 },
          { "station": "Tsuchizaki", "arrive": "06:19", "depart": "06:20" },
          { "station": "Oiwake",  "arrive": "06:31", "passing": false }
        ]
      }
    ]
  }
}
```

`train` verweist auf die `id` eines installierten Zug-Mods.

`compat_scenario_num` und `compat_train_series` sind die
**Kompatibilitaets-Platzhalter**. Sie sind noetig, weil `ETrainRoute` und
`ETrainSeries` fest einkompilierte UserDefinedEnums sind: ein neuer Enum-Wert
wuerde von den bereits kompilierten `switch`-Knoten des Spiels nicht behandelt.
Die Platzhalter halten die Stock-Codepfade auf einem definierten Zweig, waehrend
der Loader den eigentlichen Inhalt selbst stellt. Details in
`GAME_INTERNALS.md` 4.

Eigene Szenarien erscheinen im Selektor **hinter** den gesperrten Stock-Routen
und sind nie gesperrt — installierte Inhalte gehoeren dem Spieler.

Der Loader schreibt dabei **keine** Rows in `_DATA_SCENARIO`:
`UDataTable::AddRow` ist nicht Blueprint-erreichbar, und am Row-Map vorbei im
Speicher zu schreiben waere der fragilste Teil des ganzen Systems. Stattdessen
fuehrt der Loader eine eigene Szenarienliste und befuellt die Serviceauswahl
selbst. Interne IDs tragen das Praefix `RTM_`, womit eine Kollision mit den 42
Stock-Rows ausgeschlossen ist.

## `.rtmesh`

Binaer, little-endian, in genau der Form, die `CreateMeshSection` erwartet:
Positionen bereits in Unreal-Einheiten (cm) und Unreal-Achsen, Indizes
0-basiert. Gelesen wird es von `loader/RTModLoader/Scripts/rtmesh.lua` — die
Konstanten am Dateianfang und der Reader darunter sind die vollstaendige,
verbindliche Beschreibung des Layouts.

## Namenskonventionen fuer Quellmodelle

Der Konverter erkennt beide gaengigen Stile und faellt sonst auf Geometrie
zurueck. Wer das Manifest selbst schreibt, braucht die Konventionen nicht --
dann stehen die Rollen ohnehin schon fest.

**Stil A — ein Objekt pro Fluegel**

| Objektname | Rolle |
|---|---|
| `body`, `chassis`, `shell` | Wagenkasten |
| `door_LL`, `door_LR` | links, Fluegel L und R |
| `door_RL`, `door_RR` | rechts, Fluegel L und R |
| `glass_ext`, `glass_int` | Verglasung aussen / innen |
| `bogie_front`, `bogie_rear` | Drehgestelle |
| `pantograph`, `cab`, `interior` | Stromabnehmer, Fuehrerstand, Innenraum |

**Stil B — eine zusammengefasste Fluegelgruppe pro Seite**

`DoorFrL_...`, `DoorReL_...`, `DoorFrR_...`, `DoorReR_...` — `Fr`/`Re` ist der
**Fluegel**, das abschliessende `L`/`R` die **Seite**, der Rest beliebiger
Suffix. Zugehoerige Fensterobjekte (`DoorFrL_Window`) kommen automatisch in
dieselbe Gruppe. Der Verfahrweg ergibt sich aus dem Abstand der beiden
Fluegelgruppen, die Tuerpositionen aus den Vertex-Clustern entlang des Wagens.

**Ohne passende Namen** sucht das Tool duenne, personenhohe Platten in der
Seitenwand und gruppiert sie zu Tueroeffnungen. Generische `Cube.001`-Namen
funktionieren damit genauso.

In jedem Fall gilt: In Unreal ist **+Y rechts**, ein linker Tuerfluegel liegt
also bei negativem Y. Stimmt Name und Lage nicht zusammen, warnt das Tool —
sonst wuerden die Tueren im Spiel zum falschen Bahnsteig aufgehen.
