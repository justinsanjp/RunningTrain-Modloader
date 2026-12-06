# RTModLoader

A mod loader for **RUNNING TRAIN** (Unreal Engine 5.7).

Custom trains appear as one more entry in the game's Train Set row, next to
the trains that came with it. Pick one and you drive it. Pick a stock train
and none of this code runs at all.

**Nothing is replaced.** No class default, no asset, no DataTable row, no
stock widget is modified. That is the central design constraint, not a
feature bullet — see [Additive by design](#additive-by-design).

```
loader/   RTModLoader itself (Lua, runs under UE4SS) and its installer
docs/     mod format, engine findings, troubleshooting
```

This is the loader on its own. The toolchain around it — the converter that
turns a model into a mod, the editor, the package tools — is not here yet;
see [The toolchain](#the-toolchain).

## Status

| | |
| --- | --- |
| Phase | Open beta — available to everyone |
| Train mods | working |
| Script mods | partially working — one tested script crashes |
| Custom maps | not started |
| Platform | Windows |
| Engine | UE 5.7.4 (game reports 0.9.5c EA) |
| Requires | [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) (the installer fetches it) |
| Licence | [source available, not open source](#licence) |

The Open Beta is open to everyone: download the loader and create mods for it.

**On permission.** The developer of the game was written to on **18 October
2026 at 05:12 CEST**, about this loader and about releasing it publicly.
There has been no reply so far, and that is entirely their right — nobody
owes an answer to an unsolicited message about their own game, and this is
a small side project next to the work of making one.

This went out on **30 November 2026** with the question still open, in the
open rather than circulated quietly, so that it can be seen for what it is.
The licence is written to match: it deliberately hands out no freedoms over
somebody else's game.

If you are the developer: write any time — Discord **`justinsan`**. I am on
your Discord as well. Whatever you ask for will be done, including taking
this down.

This repository contains only original work — loader code and documentation.
It contains **no game content of any kind** and **no mods**. See
[NOTICE.md](NOTICE.md).

## Additive by design

Most ways of adding a vehicle to a packaged Unreal game involve overwriting
something. This one does not. Choosing a custom train makes the loader:

1. set `TRAIN_Series` on the game instance to a stock series with the right
   number of cars, so **the game spawns a valid train of its own**;
2. add mesh components to *those spawned instances*, and hide the stock
   meshes on them;
3. hang the mod's door leaves on the car's existing door sockets, so the
   game's own door animation moves them;
4. give each car a convex hull with gaps at the mod's doorways and openings
   at the gangway ends;
5. write boarding positions measured from those doorways.

All of that happens to instances that exist only while a scenario runs.
Delete the loader and the game is exactly as it was.

The car count is not a free choice: the loader borrows a stock series to do
the spawning, and four cars is the most any of them run.

## Install

```powershell
powershell -ExecutionPolicy Bypass -File loader/install.ps1 -InstallUE4SS
```

It locates the game itself and downloads UE4SS from the upstream releases if
you do not have it. Then:

1. put mod folders into `<game>/RunningTrain/Mods/`;
2. list each folder name in `<game>/RunningTrain/Mods/mods.txt`, one per
   line — lines starting with `#` are ignored;
3. start the game. **F9** shows what the loader found.

## What the loader loads

A mod is an ordinary folder with a manifest. Nothing to patch, no archive to
repack.

```json
{
  "manifest_version": 1,
  "id": "passenger_perf",
  "name": "Passenger Performance",
  "author": "your name",
  "version": "1.0.0",
  "kind": "script",
  "script": { "entry": "script.lua" }
}
```

`kind` is `train` or `script`. A train mod carries meshes, textures, a
collision hull and per-car data; the full format, field by field, is in
[docs/MOD_FORMAT.md](docs/MOD_FORMAT.md).

A script mod returns a table with whichever of `started`, `scenario` and
`tick` it wants called:

```lua
local M = {}

function M.scenario(api)
  api.log.info("a scenario started")
end

return M
```

`author` and `version` are required for script mods: something that runs code
in somebody else's game should trace back to a person. Every call is wrapped,
so a script mod that throws is named in the log and switched off for the rest
of the session rather than taking the trains down with it.

That is containment against mistakes, **not against intent**. The entry file
is Lua and Lua can reach the engine. Read one before you run it.

## The toolchain

Building a train mod by hand is possible — the format is documented — but it
is not the intended route. A converter (**RTTrainForge**: one OBJ per car in,
a finished mod folder out), a browser-based editor for labelling parts, and
the package-inspection tools behind the research in `docs/` all exist and are
in daily use here.

They are **not in this repository**. They are rougher than the loader and
still assume things about the machine they run on, and shipping them in that
state would mean shipping work that is not finished. They will be published
separately, under the same licence, once they are fit for someone else's
machine. The automated test suites belong to those tools and go with them.

## Known problems

Current in December 2026. This list is the honest version of what you get.

- Custom engine loops go quiet for a moment during some camera transitions:
  the game destroys the audio components and the loader has to put them back.
  Rebuilding them repeatedly turned out to be a crash, so it no longer does.
- Horn, brake and air-release samples are read from the manifest but not yet
  bound to the events that should trigger them.
- On the Keio 8000 the on-foot camera (key `8`) is not usable.
- Passengers sit across the car rather than along it on some trains. The
  seats belong to the base train, not to the mod, so the fix is a different
  base series rather than a nudged socket.
- Routes and custom maps are not supported at all.
- The series values the loader writes are read out of the game's own enum
  asset. A game update that reorders that enum needs the lookup rechecked.

## When something goes wrong

The loader writes to `<game>/RunningTrain/Mods/RTModLoader.log`, and UE4SS
writes its own log beside the game executable. Both name the step that
failed.

> UE4SS truncates its log every time the game starts. After a crash, read the
> log **before** launching again, or it is gone.

[docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) has the rest.

## Contributing

Read [CONTRIBUTING.md](CONTRIBUTING.md) first. It is short, and the section
on sweeping the object array will save you an afternoon.

There is no test suite here that can tell you a change works — the loader can
only be judged against the running game. CONTRIBUTING.md says what to watch
while you do that, because several of the rules in it were learned from
crashes.

Note that `docs/` is written in German, the language it was researched in.
The code and its comments are in English.

## Licence

**[RTModKit License 1.0](LICENSE) — source available, not open source.**

Read it, use it, take it apart on your own machine. In short:

| | |
| --- | --- |
| Private use and private modification | yes |
| Sharing unmodified copies, free, licence intact | yes |
| Publishing a **modified** version | no — except as a pull request here |
| Presenting it as your own work | no |
| Making money from it, or from mods made with it | no |
| Monetising users' personal or usage data | no |

Earning money from mod content needs two permissions, in order: first the
game's developer, because the content lives inside their work, then mine.

It is not an open-source licence on purpose. The project is unfinished, and
it extends somebody else's game — a licence letting anyone do anything they
liked with this code would be handing out a freedom over that game which is
not mine to give. The reasoning is at the top of the licence file.

Not affiliated with, endorsed by, or connected to the developer or publisher
of RUNNING TRAIN, or to any railway company.
