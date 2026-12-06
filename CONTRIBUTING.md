# Contributing

The loader runs inside a commercial game that was not built to be extended.
Most of the rules below were learned from a crash, and each one cost a
session to find. Reading them is cheaper than rediscovering them.

## First, the licence

[RTModKit License 1.0](LICENSE) is **not** an open-source licence, and that
changes how contributing works here.

Publishing a modified version of this project is not allowed — with one
exception written into the licence: **you may publish a fork for as long as
its purpose is offering those changes back here.** So the normal GitHub
flow works. Fork, branch, pull request. What is not allowed is keeping that
fork as a competing release under another name.

By opening a pull request you confirm the work is yours and license it for
use in this project; you keep your copyright. Section 5 of the licence is
the exact wording.

If you want to do something the licence does not permit, ask rather than
assume — Discord `justinsan`. A reasonable request is likely to get a yes.

## The rules that matter

### 1. Never sweep the object array for components

```lua
-- Never:
for _, light in ipairs(ue.all_of("PointLightComponent")) do ... end
```

`ue.all_of` walks the whole UObject array. A city scenario holds **27,227**
PointLightComponents. The loop dies part-way through with a fatal error and
**nothing in the log**, because it had not reported anything yet.

Scope to actors instead, and ask each actor for its own components:

```lua
local cls = ue.find_object("/Script/Engine.PointLightComponent")
for _, actor in ipairs(ue.all_of("PyBP_Base_Train_C")) do
  if ue.valid(actor) then
    local parts = ue.call(actor, "K2_GetComponentsByClass", cls)
    ...
  end
end
```

This applies to frequency as well as to scope. Three `all_of` calls every
five seconds produced visible freeze-frames on an express run. The sun does
not move fast enough to be worth polling every four seconds — `daylight.lua`
polls every fifteen, and that was a bug fix.

### 2. Never hold an actor pointer across frames

A cached actor list crashes as soon as the game destroys one of them.
Passengers are created and destroyed constantly; between two scans, a
remembered list holds pointers the engine has already freed.

Calling a method on a freed pointer is **not a Lua error**. `pcall` cannot
catch it. It is an access violation, and the log simply stops.

Build a fresh list each pass and use it immediately. The passenger script
mod was rewritten for exactly this reason: its first version cached the NPC
list for thirty seconds, which looked clever and crashed the game.

### 3. FNames must be built, not passed as strings

A bare Lua string or a `nil` on an FName parameter faults inside the engine.
Build it and check it:

```lua
local name = ue.fname("boarding_l_0")
if not name then return end
```

### 4. `SetCollisionEnabled(0)` is the wrong tool

It removes a component from the physics scene altogether. In this project
that made the train body stop following its bogies, and dropped the player
through the world.

To let something pass through, change the response instead:

```lua
ue.call(comp, "SetCollisionResponseToChannel", 2, 0)  -- Pawn -> Ignore
```

Channels: `2` Pawn, `3` Visibility, `4` Camera.

### 5. `ue.after` chains break; use `LoopAsync`

A chain of `ue.after` calls dies after roughly eleven minutes with
`[Lua::Registry::get_function_ref] Ref was not function`. `LoopAsync` is the
correct primitive for anything periodic.

### 6. A component at the origin is not necessarily in the wrong place

`HeadLightBase` and `TailLightBase` sit at the origin because they are
containers whose children carry their own offsets. Moving them put the
headlights inside the body. Check whether a transform is inherited before
you decide it is wrong.

### 7. `luac -p` proves syntax and nothing else

It will not catch a helper that does not exist (`ue.find_class`), a function
defined later in the file than its first use, or a missing `require`. All
three shipped at least once. Load the mod in the game before calling it done.

## Hard constraint: additive only

No stock content may be replaced — no class default, no asset, no DataTable
row, no stock widget. A custom train is an *additional* menu entry;
selecting it makes the game spawn its own stock train, and the mod geometry
is attached to that spawned instance while the stock meshes are hidden on it.

Selecting a stock train must leave everything untouched. A patch that
replaces anything will not be merged, however convenient it is.

## Style

**Lua** (loader, script mods)

- Modules return a table. `local ue = require("ue")` at the top.
- Comments say *why*, not *what*. A comment that restates the code is noise;
  one that records why an obvious approach was rejected is worth keeping —
  most of the comments in `rebuild.lua` are of the second kind.
- Wrap engine calls that can fail in `pcall`, and log the step you were on.
- No `print`. Use `log.info` / `log.warn` / `log.debug` so lines are stamped.

**Paths**

- No absolute paths and no machine-specific defaults anywhere. A path that is
  right on one machine is wrong on every other one.

## Before a pull request

There is no automated suite in this repository. The test suites live with the
converter and will arrive with it; `luac -p` tells you a file parses and
nothing more than that (see rule 7).

So: load it in the game, and say in the pull request what you actually did —
which train, which route, how long you drove. "Loads without errors" is not a
test result for this project, because several bugs here only appeared after
ten minutes of driving.

If you changed anything about lights, collision, audio or passengers, say
whether you watched for a crash over a full run. Those four are where every
crash so far has come from.

## Reporting a bug

Include both logs:

- `<game>/RunningTrain/Mods/RTModLoader.log`
- the UE4SS log beside the game executable

UE4SS truncates its log at every start, so copy it **before** relaunching.
Say which train, which route, and what you were doing. A crash report with
the log attached is worth ten without one.
