# Was auf diesem Build wirklich geht

Alles hier ist am laufenden Spiel nachgewiesen — UE 5.7.4-51494982, UE4SS
`experimental-latest` (Assets vom 2026-10-09). Ermittelt am laufenden Spiel
und ueber den `.jmap`-Dump der Engine-Reflection.

Der Grund, warum es dieses Dokument gibt: ein UFunction-Aufruf mit falscher
Argumentliste wirft **keinen** Lua-Fehler. Er faultet in der Engine und nimmt
das Spiel mit, ohne Traceback. Raten ist hier also teuer, und jede Zeile unten
hat einen Absturz oder einen Dump gekostet.

## Die Reflection-Daten besorgen

```
# im Spiel
F11            .usmap  (Property-Namen und -Typen)
CTRL+Numpad 5  .jmap   (voller Reflection-Graph inkl. Funktionssignaturen, ~75 MB)

# dann Signaturen nachschlagen
# Signaturen im .jmap nachschlagen: das Dump-JSON nennt zu jeder Funktion
# ihre Parameter mit Typ. Das Suchskript dafuer gehoert zu den Werkzeugen und
# wird getrennt veroeffentlicht.
```

## Was aus Lua erreichbar ist — und was nicht

| Aufruf | Status |
|---|---|
| `AddComponentByClass` | **geht** — erzeugt *und* registriert die Komponente |
| `K2_AttachToComponent` | existiert, **faultet aber** (siehe unten) |
| `SetupAttachment` | **keine UFunction** — C++-only, aus Lua nicht aufrufbar |
| `RegisterComponent` | **keine UFunction** — C++-only |
| `StaticConstructObject` | vorhanden, aber die so erzeugte Komponente ist nicht registriert |
| `CreateMeshSection_LinearColor` | vorhanden, **12 Parameter** |
| `ImportFileAsTexture2D` | vorhanden |
| `DumpUSMAP` / `DumpJMAP` | vorhanden |

### Attachen faultet

```
comp:K2_AttachToComponent(parent, "None", 0, 0, 0, false)
-> EXCEPTION_ACCESS_VIOLATION reading 0x0000000000000070
```

Reproduzierbar, zweimal unabhaengig getroffen: einmal beim Anwenden eines
Zug-Mods (`RTM_BaseDoorLL: attaching to the stock component` war die letzte
Logzeile), einmal beim gezielten Test an einem Menue-Pawn. Dieselbe Adresse
`0x70` in beiden Faellen, Callstack vollstaendig in `UE4SS.dll`.

**Konsequenz:** Komponenten werden mit `bManualAttachment = false` erzeugt, die
Engine haengt sie selbst an die Root des Actors. Geometrie wird per Transform
platziert statt per Parent. Tuerfluegel folgen ihrer Stock-Komponente, indem
deren Relativposition uebernommen wird — das reproduziert die Schiebebewegung,
ohne zu attachen.

### Die echte Signatur von `CreateMeshSection_LinearColor`

```
void CreateMeshSection_LinearColor(
    Int SectionIndex,
    TArray<Vector>           Vertices,
    TArray<Int>              Triangles,
    TArray<Vector>           Normals,
    TArray<Vector2D>         UV0,
    TArray<Vector2D>         UV1,
    TArray<Vector2D>         UV2,
    TArray<Vector2D>         UV3,
    TArray<LinearColor>      VertexColors,
    TArray<ProcMeshTangent>  Tangents,
    Bool                     bCreateCollision,
    Bool                     bSRGBConversion)
```

Zwoelf Parameter. Der Aufruf mit acht Argumenten, den der Loader anfangs machte,
waere der naechste Absturz gewesen.

### `AddComponentByClass`

```
Object<ActorComponent> AddComponentByClass(
    Class<Class> Class, Bool bManualAttachment,
    Transform RelativeTransform, Bool bDeferredFinish)
```

Live bestaetigt: liefert eine gueltige, registrierte Komponente.

```
ProceduralMeshComponent /Game/_MainMaps/_MainMenu._MainMenu:PersistentLevel
  .DefaultPawn_2147482423.ProceduralMeshComponent_2147482386
```

`Transform` wird als Lua-Tabelle uebergeben:
`{ Rotation = {X,Y,Z,W}, Translation = {X,Y,Z}, Scale3D = {X,Y,Z} }`.

## Die Hauptregel: **keine FName-Parameter**

Auf diesem Build (UE 5.7.4, UE4SS experimental vom 2026-10-09) faultet jeder
Aufruf, der einen `FName`-Parameter hat, sobald er aus Lua kommt — egal ob ein
String oder `nil` uebergeben wird. Es gibt keinen Lua-Fehler, der Prozess
stirbt mit `EXCEPTION_ACCESS_VIOLATION reading 0x70`.

Am laufenden Spiel Schritt fuer Schritt nachgewiesen:

```
step 1: SetMaterial(0, parent)                        -> ok      (kein FName)
        slot 0 now holds: UObject ...
step 2: CreateDynamicMaterialInstance(0, parent, "None")  -> CRASH  (FName)
```

Der Material-Slot war vorher schon gefuellt, es lag also nicht an einem leeren
Slot — nur am Parametertyp.

| Aufruf | FName? | Ergebnis |
|---|---|---|
| `AddComponentByClass(cls, false, xform, false)` | nein | laeuft |
| `CreateMeshSection_LinearColor(...)` | nein | laeuft |
| `ImportFileAsTexture2D(ctx, pfad)` | nein (Str) | laeuft |
| `SetMaterial(index, material)` | nein | laeuft |
| `SetVisibility`, `SetGamePaused`, `GetMaterial`, `GetNumSections` | nein | laeuft |
| `K2_AttachToComponent(parent, "None", ...)` | **ja** | **Crash** |
| `CreateDynamicMaterialInstance(i, parent, "None")` | **ja** | **Crash** |
| `SetTextureParameterValue("BaseAlbedoWhite", tex)` | **ja** | nicht erreicht |

**Vor jedem neuen Aufruf im `.jmap` nachsehen, ob ein `NameProperty` unter den
Parametern ist.** Wenn ja: einen anderen Weg suchen.

Im `.jmap` stehen die Typen mit: `Name <feld>` in einer Signatur ist das
Warnzeichen.

## Die zweitteuerste Falle: `nil` an einen Objekt-Parameter

Dreimal denselben Absturz gekostet, jedes Mal `EXCEPTION_ACCESS_VIOLATION
reading 0x70`:

| Aufruf | was falsch war |
|---|---|
| `AttachToComponent(parent, nil, 0,0,0,true)` | `nil` statt `FName` fuer den Socket |
| `K2_AttachToComponent(...)` | Attachen selbst faultet auf diesem Build |
| `ImportFileAsTexture2D(nil, datei)` | `nil` statt `WorldContextObject` |

Ein `nil` an einem UObject- oder FName-Parameter wirft **keinen** Lua-Fehler.
Es dereferenziert null in der Engine und beendet den Prozess. `ue.call`
verweigert deshalb inzwischen jeden Aufruf mit einem `nil`-Argument und
protokolliert ihn stattdessen — aus einem Absturz wird eine Logzeile.

Fuer leere Werte das passende Platzhalter-Literal nehmen: `"None"` fuer FName,
`0`, `false`. Fuer `WorldContextObject` taugt jeder lebende Actor.

## Das Material-System der Zuege

Zugmaterialien haengen alle an `Mb_TrainPBRBase`
(`/Game/Assets/ZZ_BaseMaterials/TrainLiveries/`). Eine Instanz wie `M_115Body`
setzt darauf:

```
Texturen: BaseAlbedoWhite, CustomLiveries, Normal, PaintAreaMask, Parameter ORM
Skalare:  UVCoordinateIndex = 1.0, RoughnessMult, SpecularMultipler, ...
```

**`UVCoordinateIndex = 1`** ist der Haken: das Material sampelt UV-Kanal **1**.
Ein `ProceduralMeshComponent` aus dem Loader liefert nur UV0, also muss bei
einem eigenen Material `UVCoordinateIndex` auf `0` gesetzt werden — sonst
bleibt die Geometrie schwarz.

Signaturen, die dabei gebraucht werden:

```
Object<Texture2D> ImportFileAsTexture2D(Object<Object> WorldContextObject, Str Filename)
Object<MaterialInstanceDynamic> CreateDynamicMaterialInstance(   -- auf PrimitiveComponent
    Int ElementIndex, Object<MaterialInterface> SourceMaterial, Name OptionalName)
void SetTextureParameterValue(Name ParameterName, Object<Texture> Value)  -- auf MID
void SetScalarParameterValue(Name ParameterName, Float Value)             -- auf MID
```

## Typen und Eigenheiten

- **FText** liest man mit `:ToString()`. `tostring()` liefert nur die Adresse
  (`FText: 000001E34A3514F8`). `FText` ist im globalen Namensraum *userdata*,
  kein Konstruktor — `FText("x")` gibt es nicht.
- **`TArray<FText>` schreiben**: UE4SS gibt auf dem Array-Objekt keine Methoden
  her (`getmetatable` ist abgeschirmt), und eine Lua-Tabelle aus Strings
  zuzuweisen ist kein gueltiger Weg. Deshalb kann die Train-Set-Zeile derzeit
  nicht erweitert werden; `force_train` in `rtmodloader.cfg` ist der Ersatz.
- **`RegisterHook`** hat genau eine Ueberladung und beide Callbacks sind
  positional: `RegisterHook(name, Callback, PostCallback)`. `nil` fuer einen
  davon ergibt "No overload found" — ein No-op muss stehen.
- **Nicht jeder Name im Asset ist eine UFunction.** `UI_SessionStart_Pop_C` hat
  kein `Tick` und `BlackOutStart` ist eine Variable, kein Aufruf. Vor dem Hooken
  im `.jmap` nachsehen, ob `"type": "Function"` dasteht.
- **F10 ist belegt** von UE4SS' eigenem ConsoleEnabler. Der Loader nutzt F9.
- **Arrays und Struct-Felder kommen verpackt.** `K2_GetComponentsByClass` liefert
  eine Lua-Tabelle aus `RemoteUnrealParam`; erst `:get()` gibt das UObject.
  Ebenso sind `Bounds.Origin.Z` & Co. `TrivialObject` und muessen vor dem
  Rechnen entpackt werden.
- **Hooks brauchen eine geladene Klasse.** Menue-Widgets laedt UE erst beim
  Oeffnen, beim Loader-Start existieren ihre UFunctions noch nicht. Darum
  `ue.hook_when_loaded`, das die Registrierung bis zur ersten Instanz aufschiebt.

## Die echten Komponenten eines Zuges

Am laufenden 115er ausgelesen (`Cpy_KuHa113_C`, 98 Szenenkomponenten):

| Rolle | Komponente | Stock-Mesh |
|---|---|---|
| Wagenkasten | **`BaseTrain`** | `Tc115` |
| Grundplatte / Root | `Base_CHASIS` | `kiha_85_baseplane` |
| Tuerfluegel | **`Tobira_LL` / `LR` / `RL` / `RR`** | `115doorL` / `115doorR` |
| Tuerfenster | `Tobira_*_glass` | `115doorLglass` |
| Verglasung | `Car_EXT_Glass` / `Car_INT_Glass` | `Tc115Glass` |
| Fuehrerstand | `BaseUntendai` | `Tc115NoNanite` |
| Dach / Unterboden | `Yane` / `yukashita` | `115_Roof` / `115YukaTc2` |
| Fuehrerstandshebel | `Ms_Brake`, `Ms_Power`, `Ms_Rev`, `Ms_ATS`, ... | |

Wichtig: **`Base_CHASIS` ist die Root und traegt nur eine Grundplatte** — der
Wagenkasten sitzt auf `BaseTrain`. Und `BaseDoorLL`/`LR`/`RL`/`RR` haben *kein*
Mesh; sie sind die Bewegungstraeger, an denen die `Tobira_*` haengen.

### Tueren, am Fahrzeug bestaetigt

```
DOOR_AnimOffset  56.0
offen rechts:    BaseDoorRL rel (-56.0, 0, 0)   BaseDoorRR rel (+56.0, 0, 0)
geschlossen:     BaseDoorRL rel ( -0.2, 0, 0)   BaseDoorRR rel ( +0.2, 0, 0)
offen links:     BaseDoorLL rel (+56.0, 0, 0)   BaseDoorLR rel (-56.0, 0, 0)
```

Die Fluegel werden ueber `RelativeLocation.X` um `±DOOR_AnimOffset` verschoben.
Eigene Tuergeometrie muss also nur diese Relativposition uebernehmen.

## Arbeitsweise, die sich bewaehrt hat

1. Vor jedem riskanten Aufruf eine Logzeile schreiben und flushen. Ein Fault
   hinterlaesst keinen Traceback — die letzte Zeile ist der einzige Hinweis.
2. Signaturen aus dem `.jmap` holen, nicht raten.
3. Neue Aufrufe erst an einem harmlosen Objekt probieren, nie direkt am Zug
   des Spielers.
4. Einen Aufruf pro Durchlauf. Mehrere auf einmal, und die letzte Logzeile sagt
   nicht mehr, welcher davon das Spiel mitgenommen hat.
