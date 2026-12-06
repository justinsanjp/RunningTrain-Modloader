# RUNNING TRAIN — Interne Struktur (Recon)

Alles hier ist an der lokalen Installation nachgewiesen, nicht geraten.
Quelle: `RunningTrain-Windows.{pak,ucas,utoc}`, `RunningTrain-Win64-Shipping.exe`,
`Manifest_UFSFiles_Win64.txt`, gelesen mit den Paket-Werkzeugen des Projekts
(`RTExtract` fuer die Container, `zenpeek` fuer einzelne `.uasset`-Header).
Die beiden liegen nicht in diesem Repository, sie werden getrennt
veroeffentlicht — die Befehle unten stehen hier als Beleg, woher eine Zahl
kommt, nicht als Anleitung zum Mitmachen.

## 1. Build und Verpackung

| Fakt | Wert | Woher |
|---|---|---|
| Engine | **UE 5.7** | `++UE5+Release-5.7` (UTF-16) in der Shipping-Exe |
| Verpackung | IoStore, TOC-Version 8 | `.utoc` Header |
| Verschlüsselung | **keine** | `EncryptionKeyGuid` = 0, `ContainerFlags` = `0x09` (Compressed, Indexed) |
| Signierung | **keine** | Flag `Signed` (0x04) nicht gesetzt |
| Kompression | Oodle | Methodenname im Pak-Footer |
| Assets | 8807 Dateien, 1 Pak + global | `RTExtract list` |
| Properties | **unversioned** | CUE4Parse `MappingException` |

Dass die Container unverschlüsselt und unsigniert sind, ist die Voraussetzung dafür,
dass ein Modloader überhaupt additiv eigene Paks dazumounten kann.

`unversioned properties` heisst: Property-*Werte* sind ohne `.usmap` nicht lesbar.
Die Name-Map ist es schon — und die enthaelt Enum-Eintraege, DataTable-Row-Namen
und Komponentennamen.

Inzwischen liegt die `.usmap` vor: der installierte UE4SS-Build dumpt sie
(**F11** im Spiel), und der Extractor nimmt sie automatisch dazu, wenn sie
neben ihm liegt. Alle Werte in diesem Dokument, die konkrete Zahlen oder
Strings nennen,
stammen daher aus den echten Property-Werten — nicht mehr aus Namenslisten.
Die Datei hier stammt aus Build `RunningTrain-5.7.4-51494982+++UE5+Release-5.7`.

## 2. Weltaufbau: genau eine Gameplay-Map

Im ganzen Spiel existieren vier `.umap`:

```
_MainMaps/_MainMenu.umap
_MainMaps/_MainPresistent.umap      <- die einzige Gameplay-Map
Assets/SM_CustomNanite/Landscapes/LandscapePacked_1.umap
Engine/Content/Maps/Entry.umap
```

Strecken sind also **keine Levels**, sondern werden datengetrieben in der einen
persistenten Map aufgebaut — aus `BP_Senro` (Gleis), `BP_Bunkiki` (Weiche) und
`BP_AnzenRail`. Fuer einen Modloader ist das der Gluecksfall: eine eigene "Map"
ist eine Datenbeschreibung, kein gekochtes Level.

## 3. Das Szenario-Datenmodell

### `_DATA_SCENARIO` — DataTable mit FName-Rows

Row-Namen sind Zugnummern:
`51G`, `84G`, `127G`, `174G`, `182G`, `523A`, `526F`, `570A`, `571A`, `617A`,
`622A`, `633Fx`, `658A`, `711Ax`, `716A`, `728Fx`, `764A`, `777A`, `815F`,
`823A`, `876Ax`, `922A`, `1136F`, `1177A`, `1322A`, `1623F`, `1659A`, `1677Ax`,
`1710Fx`, `1713G`, `1719Fx`, `1728A`, `1735A`, `1758A`, `1814F`, `1816Ax`,
`1823A`, `1834A`, `1940A`, `2021F`, `2059Ax`, `2116A`, `TEST`

→ **42 Szenarien.** DataTable-Rows sind FName-indiziert und zur Laufzeit
erweiterbar. Das ist der Hebel fuer eigene Strecken.

### `_SCENARIO_SELECTOR` — die Row-Struct

UserDefinedStruct. Die GUID-Suffixe sind Teil des echten Property-Namens und
werden beim Laufzeit-Zugriff gebraucht:

| Feld | Bedeutung |
|---|---|
| `TrainRoute_45_4CA2BD3D44C579AE872C91A155DDE51A` | `ETrainRoute` — welche Strecke |
| `DrivingDirection_42_BF1AE06B4E03C64D0864389F437C3ED7` | Fahrtrichtung |
| `ContainShunting_51_A296479743F5CFCB8E3EF5BCFE917444` | Rangieranteil |
| `ContainWaitPassing_53_E0CF50324CA442B87B44208B93704D06` | Ueberholung abwarten |
| `ContainWaitCrossing_55_886A90714B3DE0DF54E8E59692C2E68B` | Kreuzung abwarten |
| `RouteLenght_71_3B9FBBE3434491A9561A61A3536079DD` | Streckenlaenge |
| `TrainAllowed_78_D84C231640447C433651A0A46D67C49E` | erlaubte `ETrainSeries` (Array) |
| `StopNameStartEnd_82_44F71C7B47276C0030C46686E6F1F3EA` | Start- und Zielbahnhof |
| `TrainService_83_D0AFE4684BC24B63624E34B83F7119D8` | Zugnummer (String) |
| `PLAYER_Timetables_87_EF0B51AE432388914E0F1E951C880AEE` | Fahrplan des Spielers |
| `PublicRelease_90_1000DF874D79EF7782C173BA344C0298` | **Lock-Flag** |
| `UMGMapData_91_340E6C854C02518596D448BD53105B87` | Streckenband fuers UI |
| `AI_SpawnTrain_61_9913046148775EDFDB91F7898C479543` | KI-Zugverkehr |
| `AI_ScenarioTrigger_64_DCF1A76144BCE14C5565E8ADA33DE38C` | KI-Trigger |
| `AI_ParkedCar_96_AF9B53A44C68038EC5333EA94C78F724` | abgestellte Fahrzeuge |
| `NextScenario_99_06F4020648E7C65A1311C993CE1A9118` | Verkettung |

`PublicRelease_90_...` ist das Flag, das gesperrte von freigegebenen Szenarien
trennt — es wird vom Selektor-Widget gelesen (siehe 5.).

Eine echte Row, mit `.usmap` ausgelesen (`526F`, der Zug aus dem Startmenue):

```
StopNameStartEnd    ["高橋", "Takahashi", "井瀬", "Ise"]
TrainRoute          ETrainRoute::NewEnumerator1
TrainService        ETrainClass::NewEnumerator11      (= Local)
TrainAllowed        [NewEnumerator7, NewEnumerator8, NewEnumerator0, NewEnumerator1]
RouteLenght         6.2
PublicRelease       true
DrivingDirection    true
UMGMapData          EMapIMGType::NewEnumerator7
PLAYER_Timetables   ["EC9U | 5:50 | 80 | 10 | 0 | 10/JD19R,JD20R,JD21R,JD22L,JDB1L,JDB2L", ...]
AI_SpawnTrain       [{"DN_AI1": "1100-4/5/ED06D,EC7D/0"}]
AI_ParkedCar        "ECH-1U/ECH-2U/ECH-3U"
NextScenario        ""
```

`TrainAllowed` hat vier Eintraege — das ist die Liste, die der Train-Set-Waehler
durchschaltet, und erklaert die vier Thumbnail-Slots `IMG_1Thm`..`IMG_4Thm`.
Fahrplaene sind zeilenweise kodierte Strings: Bahnhofscode, Zeit, dann Werte
und die Signal-/Weichenliste.

### Fahrplan-Structs

- `Timetable_Station`: `ArrivalTime`, `DepartTime`, `StopTime` (double),
  `Passing` (bool), `Msg` (str), `StationOBJ` (**Object-Ref**)
- `Scenario_Timetable_Starter`: gleiche Felder, aber `StationCode` als **String**
  statt Object-Ref. Das ist die serialisierbare Variante und damit die, die ein
  Mod befuellen kann.
- `Station_NameStruct`: `Kanji`, `Kana`, `Roman` (Text), `LineIndex` (int)
- `ServiceTimetableTag`: `Route`, `Services`, `MaxSpeedPermitted`, `TrainType`,
  `CarsCount`, `ServiceNumber`

## 4. Die harte Grenze: Enums

```
ETrainRoute    NewEnumerator 1, 7, 8, 10, 11, 13           ->  6 Strecken
ETrainSeries   NewEnumerator 0, 1, 2, 6, 7, 8, 9, 10, 15   ->  9 Zugreihen
ETrainClass    NewEnumerator 1, 7, 8, 10, 11, 13, 14, 15, 16
E_RailType     NewEnumerator 0, 1, 2, 3
EMapIMGType    NewEnumerator 0, 1, 2, 3, 4, 6, 7, 8
```

Das sind **UserDefinedEnums**, in Blueprint-Bytecode einkompiliert. Die
Klartextnamen liegen in der `DisplayNameMap` als FText, also in den
Property-Werten — ohne `.usmap` nicht lesbar.

**Konsequenz fuer den Loader:** ein neuer Enum-Wert laesst sich zur Laufzeit zwar
an ein `UEnum` anhaengen, aber alle bereits kompilierten `switch`-Knoten des
Spiels kennen ihn nicht und fallen in den Default. Ein eigener Zug oder eine
eigene Strecke kann deshalb *nicht* einfach "Enum-Wert 6" sein. Stattdessen:

- Eigene Eintraege kommen **additiv ins UI** und in eine Loader-eigene Registry.
- Fuer die Stock-Codepfade wird ein bestehender Enum-Wert als Kompatibilitaets-
  Platzhalter mitgegeben, waehrend der Loader die tatsaechliche Strecken- bzw.
  Fahrzeugkonstruktion selbst uebernimmt.

Nur 3 von 9 `ETrainSeries`-Eintraegen haben ueberhaupt Assets (`Train_Selection/`
enthaelt `KC1000`, `KiHa85`, `Series115`) — der Rest sind Platzhalter fuer
gesperrte Inhalte.

## 5. Szenario-Selektor: `AssetUI/HUD_Menu/UI_SessionSelector`

Relevante Namen aus dem Widget:

```
RouteBox                 Container der Strecken-Buttons
UMG_Sen1 .. UMG_Sen5     fuenf feste Strecken-Buttons
RouteActiveButton, RouteIndex, RouteButtonClicked
IsScenarioLocked         entscheidet den Sperrzustand
LockRoutes               Sperrliste
ScheduleIndex, Schedule_HA, Schedule_TA, ServiceHA, ServiceTA
SetMapModel, UI_Map
PublicRelease_90_...     wird hier gelesen
TrainRoute_45_...        wird hier gelesen
```

`RouteBox` ist ein `PanelWidget`. `AddChild` und `AddChildToVerticalBox` sind im
Build vorhanden → eigene Strecken-Buttons lassen sich **hinter** `UMG_Sen5` und
damit hinter die gesperrten Eintraege haengen, ohne ein Stock-Widget zu ersetzen.
Genau die gewuenschte Platzierung.

## 6. Zugauswahl: `AssetUI/HUD_Menu/UI_SessionStart_Pop`

Das Start-Popup baut seine Einstellungszeilen aus `UMG_BtnSettings_C`-Widgets
(die Zeilen mit den Pfeilen links/rechts). Jede Instanz traegt ihre Auswahl
selbst:

| Widget | Zeile |
|---|---|
| `UMG_BtnSettings_1` | **Train Set** (`English` = "Train Set", `日本語` = "車両編成") |
| `UMG_BtnSettings_2` | Color Customization |
| `UMG_BtnSettings_4` / `_5` | Season / Weather |
| `UMG_BtnSettings_6`..`_10` | Difficulty-Schalter |

`UMG_BtnSettings_C` hat:

```
SelectionOPTArray     TArray<FText>  die Optionen (englisch)
SelectionOPTArrayJP   TArray<FText>  dieselben auf japanisch
OptSelectionIndex     der aktuell gewaehlte Index, 0-basiert
NextOpt / PrevOpt     die Pfeil-Handler
OnValueChanged        Delegate bei Aenderung
TXT_SelectOPT         das Textfeld mit dem Wert
```

Die Train-Set-Optionen werden zur Laufzeit aus `TrainAllowed` der Szenario-Row
gefuellt. Die neun moeglichen Zugreihen heissen:

```
DC40-2Cars    DC8500-4Cars   HR1100-2Cars   HR1100-4Cars   HR1500-3Cars
HR1500-6Cars  HR3800-4Cars   KR5000-2Cars   KR5000-4Cars
```

Das sind genau die neun `ETrainSeries`-Werte: **`ETrainSeries` ist das Train
Set**, Baureihe plus Wagenzahl.

`AllPassengerTrain` im Klassen-Default listet die sieben Personenzug-Reihen.

**Das ist der Einstiegspunkt fuer eigene Zuege:** `SelectionOPTArray` ist ein
gewoehnliches Array auf einer Widget-Instanz. Ein Mod-Name laesst sich anhaengen,
ohne irgendetwas zu ersetzen. Beim Bestaetigen setzt der Loader
`OptSelectionIndex` auf einen Stock-Zug mit **gleicher Wagenzahl** zurueck,
das Spiel spawnt seinen eigenen Zug ueber seinen eigenen Pfad, und der
Spawn-Hook tauscht die Meshes. Damit wird kein neuer Enum-Wert gebraucht.


### 6a. Was beim Start mit der Auswahl passiert (gemessen 2026-10-13)

`UI_SessionStart_Pop_C` hat 34 UFunctions (aus dem Reflection-Dump des
gekochten Widgets).
Die relevanten fuer den Start:

```
BndEvt__UI_SessionStart_Pop_UMG_BTN_ScenarioStart_..._OnButtonClicked__DelegateSignature
SCENARIO_START
ConvertTrainName, GetServiceData
TRAIN_Series            (auf der GameInstance)
```

`OptSelectionIndex` der Train-Set-Zeile wird beim Start als **Index in
`TrainAllowed`** der Szenario-Row benutzt und so zur `ETrainSeries`, die gespawnt
wird. Ein angehaengter Mod-Eintrag liegt hinter dem Ende dieses Arrays: auf einer
Strecke fiel das auf einen Default-Zug zurueck, auf anderen spawnte nichts.

Konsequenz im Loader (`trainsel.on_confirm`, Pre-Hook auf beiden Funktionen
oben): im Moment des Klicks wird der Index auf einen Stock-Eintrag mit passender
Wagenzahl zurueckgesetzt und der Mod gemerkt; das Spiel spawnt einen gueltigen
Zug, die Mod-Geometrie geht darueber. `TrainAllowed` selbst wird nicht
angefasst, die Stock-Zuege bleiben wie sie sind.

Die Rows: 25 Szenarien erlauben [1,2,0,15], 10 erlauben [7,8,0,1], 6 (Gueter)
nur [9], TEST 6 Reihen. Der Mod-Eintrag wird unabhaengig davon in jede Zeile
angehaengt; bei den [9]-Rows faellt die Wagenzahl-Zuordnung auf Index 0.

## 7. Uebergabe Menue nach Gameplay: `GIns_RUNNING_TRAIN` (GameInstance)

```
SCENARIO_NUM        gewaehltes Szenario
TRAIN_Series        gewaehlte Zugreihe
TRAIN_ColorIndex    Lackierung
TrainType
CST_GetTrainOrganizationConfig / CST_ApplySaveTrainOrganizationConfig
UP_PerScenarioScore
```

Das ist die Schnittstelle, ueber die der Loader seine Auswahl durchreicht.

## 8. Zug-Basisklasse: `Assets/Blueprints/_Train_BaseClass/PyBP_Base_Train`

### Tueren — die wichtigste Konvention

```
BaseDoorLL, BaseDoorLR        linke Seite, Fluegel L und R
BaseDoorRL, BaseDoorRR        rechte Seite, Fluegel L und R
BaseDoorL_LIT, BaseDoorR_LIT  Tueranzeige-Leuchten
SFX_DoorLeft, SFX_DoorRight   Audio-Komponenten
DoorOpenTimeline / DoorCloseTimeline
DOOR_AnimOffset               Verfahrweg
DOOR_L_Loading, DOOR_R_Loading
DoorState, DoorIsOpen, WhichDoor, DoorOpenedSideRL
CollisionProxyOpenCloseDoor
ExecuteDoorOpenAllTrains      Multicast ueber alle Wagen
AllBoardingSocketLoc, AllBoardingSocketRot
```

→ Tueren sind **Schiebetueren, per Timeline ueber einen Transform-Offset bewegt**,
keine Skeletal-Animation. Vier separate Tuerfluegel-Komponenten pro Wagen, je zwei
pro Seite. Einstiegspositionen werden ueber **Sockets** exponiert.

Daraus folgt direkt, was ein Mod liefern muss: je Tuerfluegel ein eigenes Mesh,
dessen Pivot im Ursprung liegt und dessen Schiebeachse bekannt ist.

### Weitere Komponenten und Fahrphysik

```
Base_CHASIS, BaseTrain, Car_EXT_Glass, Car_INT_Glass
ConfigureTrainSet, ApplyLoadedTexture
CONS_MaxSpeed, CONS_MaxAccel, CONS_BrakeMultipler, CONS_BrakeRegTime,
CONS_BrakeResponseTime, CONS_Brake Pipe Charge Time, CONS_UseElectricCommand,
CONS_Motion, CONS_BunkiMotionMax, CONS_AIStopDistOffset
Cons_BC_Max, Cons_Brake_Max, Cons_MR_Max, Cons_MR_Min, Cons_Throttle_Max
ATS-S_* (Zugsicherung), BrakePattern, EB*
```

`ApplyLoadedTexture` belegt, dass das Spiel **schon zur Laufzeit Texturen von der
Platte laedt** — passend zu `Content/UGC/Textures/{1100,1500,DC85,KR5000}/` mit
losen `tex0..4.jpg` und `thumb/`. Dieser UGC-Pfad ist der Beweis, dass
Runtime-Laden in diesem Build funktioniert.

## 9. Was der Shipping-Build an Runtime-Faehigkeiten mitbringt

Aus Stringscan der Exe:

| vorhanden | fehlt |
|---|---|
| `ProceduralMeshComponent`, `CreateMeshSection`, `UpdateMeshSection` | `BuildFromMeshDescriptions` |
| `DynamicMeshComponent`, `UDynamicMesh`, `GeometryFramework` | `GeometryScripting` |
| `ImportFileAsTexture2D`, `ImportBufferAsTexture2D` | `InterchangeEngine`, `glTF`, `GLTFCore` |
| `FPakPlatformFile`, `MountPak` | `RealtimeMesh`, `RuntimeImageLoader` |
| `GetDataTableRowNames`, `GetDataTableRowFromName` | |
| `AddChild`, `AddChildToVerticalBox`, `AddChildToHorizontalBox`, `GetChildAt`, `GetAllChildren`, `RemoveChild`, `CreateWidget`, `SetBrushFromTexture` | |
| `SetStaticMesh`, `SetMaterial`, `K2_AttachToComponent`, `SpawnActor`, `BeginDeferredActorSpawnFromClass` | |

**Die beiden Schluesse daraus:**

1. Eigene Geometrie zur Laufzeit geht ueber `ProceduralMeshComponent`
   (`CreateMeshSection`), **nicht** ueber zur Laufzeit gebaute `StaticMesh` —
   `BuildFromMeshDescriptions` ist nicht einkompiliert.
2. Wer ein gekochtes Pak mitliefert (UE 5.7 Editor noetig), bekommt echte
   `StaticMesh`-Assets inklusive Nanite, LOD und Collision und braucht gar keinen
   Runtime-Meshbau. Darum hat das Konverter-Tool zwei Profile.

## 10. Wie das gelesen wurde

Mit den Paket-Werkzeugen des Projekts, die hier nicht mitliegen: `RTExtract`
listet die Container und schreibt einzelne Pfade als Rohdaten heraus
(`list`, `raw`, `dumpdir`), `zenpeek` liest die Name-Map eines einzelnen
`.uasset`.

`zenpeek` findet die Name-Map ueber das Hash-Magic `0xC1640000` statt ueber ein
festes Header-Layout. UE 5.7 hat gegenueber 5.3 zwei Offset-Felder in
`FZenPackageSummary` ergaenzt, und so bleibt der Parser ueber Versionen hinweg
brauchbar.
