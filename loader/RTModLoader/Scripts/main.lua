--- RTModLoader - additive mod loading for RUNNING TRAIN (UE 5.7).
---
--- Loaded by UE4SS. Everything it does is additive: no stock asset is replaced,
--- overwritten or edited. Custom trains are new component trees on instances the
--- game spawned, custom routes are extra buttons appended to the selector, and
--- the game's own DataTable rows and class defaults are left exactly as shipped.
---
--- See docs/GAME_INTERNALS.md for the evidence behind each integration point and
--- docs/MOD_FORMAT.md for what a mod package contains.

local config = require("config")
local log = require("log")
local discovery = require("discovery")
local registry = require("registry")
local routes = require("routes")
local trains = require("trains")
local rebuild = require("rebuild")
local sounds = require("sounds")
local daylight = require("daylight")
local scripts = require("scripts")
local trainsel = require("trainsel")
local ue = require("ue")

local VERSION = "0.1.0"

local M = {
  registry = registry.new(),
  game_root = nil,
  mods_dir = nil,
}

--- Directory this script sits in, derived from Lua's own debug info because
--- UE4SS does not pass the mod path in.
local function script_dir()
  local source = debug.getinfo(1, "S").source:gsub("^@", "")
  return (source:gsub("[\\/][^\\/]*$", ""):gsub("\\", "/"))
end

--- Walk up until a directory looks like the game's content root. More robust
--- than counting levels, which breaks if UE4SS is installed at a different depth.
local function find_game_root(start)
  local dir = start
  for _ = 1, 10 do
    if discovery.exists(dir .. "/Content/Paks/RunningTrain-Windows.utoc")
      or discovery.exists(dir .. "/Content/Paks/global.utoc") then
      return dir
    end
    local parent = dir:gsub("/[^/]*$", "")
    if parent == dir or parent == "" then break end
    dir = parent
  end
  return nil
end

local function describe_state()
  log.info("RTModLoader %s - %s", VERSION, M.registry:summary())
  for _, mod in ipairs(M.registry:trains()) do
    local cars = (mod.train or {}).consist or {}
    log.info("  train %-20s %q  %d car(s): %s", mod.id, mod.name,
      #cars, table.concat(cars, " + "))
  end
  for _, mod in ipairs(M.registry:routes()) do
    log.info("  route %-20s %q  %d scenario(s)", mod.id, mod.name,
      #M.registry:scenarios_for_route(mod.id))
  end
  if #M.registry:trains() > 0 then
    local forced = config.get("force_train")
    if forced and forced ~= "" then
      log.info("  force_train = %s (applied to every spawned train)", forced)
    else
      log.info("  no custom train selected; set force_train in "
        .. "Mods/rtmodloader.cfg to try one")
    end
  end
  local picked = trainsel.pending_train()
  if picked then
    log.info("  pending custom train: %s", picked.id)
  end
  if log.path() then
    log.info("  log: %s", log.path())
  end
end

--- Apply a mod car to each train the game spawns, when a custom train is the
--- pending selection. Hooking the spawn rather than replacing the class is what
--- keeps the stock trains intact.
--- Which mod train should go onto the next spawned car, if any.
---
--- Two routes to that: the player picked a custom train in the Train Set row
--- (works on the game's own scenarios), or a custom scenario named one. The
--- first is what makes a train-only mod useful on its own.
local function pending_train_mod()
  local forced = config.get("force_train")
  if forced and forced ~= "" then
    local mod = M.registry:train(forced)
    if mod then return mod end
    log.warn("force_train names %q, which is not installed", tostring(forced))
  end

  local picked = trainsel.pending_train()
  if picked then return picked end

  local scenario_pick = routes.pending()
  if not scenario_pick then return nil end
  local train_id = (scenario_pick.scenario or {}).train
  if not train_id then return nil end
  local mod = M.registry:train(train_id)
  if not mod then
    log.warn("scenario %s asks for train %q, which is not installed",
      scenario_pick.row, tostring(train_id))
  end
  return mod
end

--- A new session means a new consist, so the per-spawn counter starts over.
local function reset_spawn_index(reason)
  if (M._spawn_index or 0) ~= 0 then
    log.debug("spawn counter reset (%s)", reason)
  end
  M._spawn_index = 0
end

--- Which spawn generation the script mods have already been told about, so a
--- scenario is announced once rather than on every retry.
local announced = nil

local function install_train_hooks()
  -- The consist is rebuilt in one pass, once the player's driving position
  -- exists. The previous approach hooked every train spawn and counted them,
  -- assuming the first `#cars` spawns were the player's. Both halves of that
  -- turned out to be false against the running game: spawn order is not
  -- consist order, and anything picked by proximity also catches the service
  -- on the parallel track, which sits about 4 m sideways and 2 m along -- well
  -- inside any plausible radius. Gutting an AI train that way is very visible.
  --
  -- `rebuild.run` instead starts from the driver actor, walks the consist along
  -- the train's own axis and filters across it, so only the player's cars are
  -- touched.
  local done = false
  local generation = 0

  -- The actual build, once the consist has settled. Runs on the game thread.
  local function attempt(gen, tries_left)
    if gen ~= generation then return end

    -- Tell the script mods a scenario is up, whatever train it is.
    --
    -- This used to sit further down, after the custom-train check, so a stock
    -- train meant script mods were never told a session had started at all --
    -- their scenario() never ran and their tick() never started. They are not
    -- train mods and have no reason to care which train was picked.
    --
    -- Keyed on the driving position rather than on a timer: that actor is
    -- created with the player's train, so its presence is what "a scenario is
    -- running" actually means here.
    if announced ~= gen and ue.first_of("PyBP_Base_Unten_Actor_C") then
      announced = gen
      log.guard("script mods: scenario", scripts.scenario)
    end

    if done then return end
    local mod = pending_train_mod()
    if not mod then return end
    -- The driving position is created with the player's train; until it
    -- exists the consist is still being put together. It can also appear
    -- *after* the last car has spawned, so this does not give up on the first
    -- miss -- it looks again a few times.
    if not ue.first_of("PyBP_Base_Unten_Actor_C") then
      if tries_left > 0 then
        ue.after(1000, function()
          ue.on_game_thread(function() attempt(gen, tries_left - 1) end)
        end)
      else
        log.warn("no driving position appeared; leaving the train stock")
      end
      return
    end
    done = true
    log.info("building %s into the player's consist", mod.id)
    local ok, report = pcall(rebuild.run, mod.root)

    -- The rebuild pauses the game while it works, and lifts the pause on its
    -- way out. An error skips that, and the player is left in a frozen world
    -- with no way back -- which is what "the game is stuck" turned out to be.
    -- Lifting it here as well costs nothing when the rebuild succeeded.
    local gp = ue.find_object("/Script/Engine.Default__GameplayStatics")
    local pc = ue.first_of("PlayerController")
    if gp and pc then pcall(ue.call, gp, "SetGamePaused", pc, false) end

    if not ok then
      log.warn("rebuild failed: %s", tostring(report))
      done = false
    elseif not report then
      log.warn("rebuild found no consist to work on")
      done = false
    else
      -- One choice, one train. The mod is never carried into a later level
      -- the player did not pick it for -- a chained NextScenario, say -- so a
      -- stock train is only ever built over when it was chosen as the custom
      -- entry in that session's start popup. (force_train in the config is
      -- the deliberate exception and is read separately.)
      -- The engine loops belong to the car the player sits in, and that car
      -- only exists once the consist has been built.
      local driver = ue.first_of("PyBP_Base_Unten_Actor_C")
      local car = driver and ue.call(driver, "GetAttachParentActor")
      if type(car) == "userdata" and type(car.get) == "function" then
        local okc, inner = pcall(function() return car:get() end)
        if okc then car = inner end
      end
      if ue.valid(car) and config.get("sounds") ~= false then
        sounds.start(mod, car)
      elseif ue.valid(car) then
        log.info("custom sound is off in the config; the train keeps its own")
      end

      -- The lamps the rebuild just added should follow the time of day.
      -- Where the game seats its passengers.
      --
      -- BP_Collision_Proxy_Passenger is the answer: its compiled blueprint
      -- holds NPCGetSeatAvailableCoordinate, SeatSocket, RegSeat, SeatVacancy
      -- and NPCWantSeat, and it reaches them through GetAllSocketNames /
      -- DoesSocketExist / GetSocketTransform.
      --
      -- So seats *are* sockets -- just not on the car body, which carries only
      -- cable, couple and boarding ones. They are on this proxy, the proxy
      -- belongs to the base train, and that is why a mod's passengers sit in
      -- the base car's bays instead of along the mod's own benches.
      --
      -- Printed defensively and one line at a time: an earlier version of this
      -- block produced nothing at all, most likely because a single bad
      -- format argument took the whole log call with it.
      do
        local proxies = ue.all_of("BP_Collision_Proxy_Passenger_C")
        log.info("passenger collision proxies: %d", #proxies)
        for i, pr in ipairs(proxies) do
          if ue.valid(pr) and i <= 4 then
            log.info("  proxy %d: %s", i, ue.full_name(pr))
            for _, path in ipairs({ "/Script/Engine.StaticMeshComponent",
                                    "/Script/Engine.SkeletalMeshComponent",
                                    "/Script/Engine.SceneComponent" }) do
              local cls = ue.find_object(path)
              local parts = cls and ue.call(pr, "K2_GetComponentsByClass", cls)
              for j = 1, (parts and #parts or 0) do
                local c = parts[j]
                if type(c) == "userdata" and type(c.get) == "function" then
                  local okc, inner = pcall(function() return c:get() end)
                  if okc then c = inner end
                end
                if ue.valid(c) then
                  local okn, names = pcall(ue.call, c, "GetAllSocketNames")
                  local n = 0
                  if okn and names then
                    local okl, cnt = pcall(function() return #names end)
                    n = (okl and type(cnt) == "number") and cnt or 0
                  end
                  if n > 0 then
                    log.info("    %s: %d socket(s)",
                      ue.full_name(c):gsub(".*%%.", ""), n)
                    for k = 1, math.min(n, 30) do
                      local nm = names[k]
                      if type(nm) == "userdata" and type(nm.get) == "function" then
                        local oku, un = pcall(function() return nm:get() end)
                        if oku then nm = un end
                      end
                      local label = tostring(nm)
                      local okt, tf = pcall(ue.call, c, "GetSocketTransform", nm, 2)
                      local where = "?"
                      if okt and tf and tf.Translation then
                        where = ("X %7.1f Y %7.1f Z %7.1f")
                          :format(tf.Translation.X, tf.Translation.Y,
                                  tf.Translation.Z)
                      end
                      log.info("      %-26s %s", label, where)
                    end
                  end
                end
              end
            end
          end
        end
      end

      daylight.watch()

      trainsel.clear_pending()
    end
  end

  -- Every train spawn restarts a short countdown; the build happens once the
  -- spawns stop arriving. Building on the first spawn would catch a consist
  -- with one or two cars in it and leave the rest stock -- `rebuild.run` walks
  -- whatever is on the track at that moment and has no way of knowing that
  -- more is coming.
  local function schedule(why)
    if not pending_train_mod() then return end

    -- A fresh consist means there is work again, whatever happened to the
    -- level-load hook.
    --
    -- `done` used to be cleared only from the ClientRestart hook, and UE4SS
    -- unregisters that one on this build ("Unregistering native pre-hook for
    -- PlayerController:ClientRestart" in its own log). So after the first
    -- successful build the flag stayed set for the rest of the session and
    -- every later scenario was skipped in silence -- the train the player
    -- picked simply never appeared, with nothing in the log to say why.
    --
    -- Asking the world instead of trusting a hook: if a train has spawned and
    -- carries none of the loader's geometry, this is a new consist.
    if done and #ue.all_of("ProceduralMeshComponent") == 0 then
      done = false
      log.debug("a consist without mod geometry appeared; building again")
    end
    if done then return end
    generation = generation + 1
    local gen = generation
    log.debug("%s; consist rebuild in 2 s unless more cars arrive", why)
    ue.after(2000, function()
      ue.on_game_thread(function() attempt(gen, 5) end)
    end)
  end

  local ok = ue.on_new_object("/Game/Assets/Blueprints/_Train_BaseClass/"
    .. "PyBP_Base_Train.PyBP_Base_Train_C", function()
      schedule("a train spawned")
    end)
  if not ok then
    log.warn("cannot watch for train spawns; custom trains will not appear")
  end

  -- Loading the gameplay level starts a new consist, so the next spawn should
  -- build again, and the next start popup is a fresh choice.
  ue.hook("/Script/Engine.PlayerController:ClientRestart", function()
    done = false
    generation = generation + 1
    sounds.stop()
    sounds.reset()
    daylight.reset()
    trainsel.reset_confirm()
    reset_spawn_index("level loaded")
  end)
  return ok
end

local function main()
  local here = script_dir()
  M.game_root = find_game_root(here)
  if not M.game_root then
    -- Fall back to a fixed hop count for the standard UE4SS layout:
    -- <root>/Binaries/Win64/ue4ss/Mods/RTModLoader/Scripts
    M.game_root = here:gsub("/Binaries/Win64/ue4ss/Mods/[^/]+/Scripts$", "")
  end
  M.mods_dir = M.game_root .. "/Mods"

  log.open(M.mods_dir .. "/RTModLoader.log")
  config.write_default(M.mods_dir .. "/rtmodloader.cfg")
  config.load(M.mods_dir .. "/rtmodloader.cfg")
  log.set_level(config.get("log_level"))
  log.info("RTModLoader %s starting", VERSION)
  log.info("game root: %s", M.game_root)

  if not ue.available() then
    log.warn("UE4SS APIs are not present - running outside the game?")
  else
    ue.report_capabilities()
  end

  if not discovery.exists(M.mods_dir .. "/mods.txt")
    and not discovery.exists(M.mods_dir) then
    log.warn("no Mods folder at %s - create it and put mod packages inside",
      M.mods_dir)
  end

  local loaded, skipped = discovery.scan(M.mods_dir, M.registry)
  if loaded == 0 then
    log.info("no mods loaded; the game runs exactly as shipped")
  end
  for _, note in ipairs(skipped) do
    log.warn("not loaded: %s", note)
  end

  -- Script mods are loaded as soon as the registry is filled, so a mod that
  -- wants to act before any scenario (started) gets its chance.
  local live = scripts.load(M.registry)
  if live > 0 then
    log.info("%d script mod(s) active", live)
  end

  local pending = discovery.cooked_paks_needing_staging(
    M.registry, M.game_root .. "/Content/Paks/LogicMods")
  for _, item in ipairs(pending) do
    log.warn("%s ships a cooked pak that is not staged yet. Copy", item.id)
    log.warn("  %s", item.from)
    log.warn("  to %s and restart the game once.", item.to)
  end

  routes.bind(M.registry)
  trainsel.bind(M.registry)

  if ue.available() then
    if config.get("inject_route_buttons") then routes.install_hooks() end
    trainsel.install_hooks()
    if config.get("apply_train_meshes") then install_train_hooks() end
    if ue.capabilities().RegisterKeyBind then
      -- F9, not F10: UE4SS's own ConsoleEnabler already binds F10, and two
      -- mods on one key is a needless source of confusion.
      pcall(_G.RegisterKeyBind, 0x78, function() describe_state() end)
      -- F11 writes a .usmap, which is what an offline extractor needs to read
      -- property values out of this build's unversioned-property packages.
      pcall(_G.RegisterKeyBind, 0x7A, function() ue.dump_usmap() end)
      log.info("F9 = loader status, F11 = dump .usmap")
    end
  end

  describe_state()
end

log.guard("RTModLoader startup", main)

-- Exposed for debugging from the UE4SS console.
return M
