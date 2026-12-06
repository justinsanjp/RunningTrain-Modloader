--- Run script mods: mods that change how the game behaves rather than adding
--- a vehicle.
---
--- A script mod is an ordinary mod folder whose manifest says
---
---     "kind": "script",
---     "author": "...", "version": "1.0.0",
---     "script": { "entry": "script.lua", "runs": "in_scenario" }
---
--- and whose entry file returns a table of the functions it wants called.
--- Author, version and description live in the manifest and nowhere else --
--- the script does not repeat them, because two places to edit is one place to
--- forget. The functions are all optional:
---
---     started(api)   once, when the loader is up
---     scenario(api)  every time a scenario has finished loading
---     tick(api, dt)  a few times a second while a scenario runs
---
--- What a script mod gets
--- ----------------------
--- An `api` table, not the loader's internals. It holds the mod's own folder,
--- a logger that stamps lines with the mod's id, and the engine helpers from
--- `ue`. That is deliberate: the point is to make the useful things reachable,
--- not to hand over the loader's own state for a mod to rearrange.
---
--- What goes wrong is contained
--- ----------------------------
--- Every call is wrapped. A mod that errors is named in the log and dropped
--- for the rest of the session rather than taking the loader with it -- the
--- train mods must keep working even when a script mod does not.
---
--- It cannot be made safe, and is not described as such: the entry file is
--- Lua and Lua can reach the engine. The containment here is against mistakes,
--- not against intent.

local ue = require("ue")
local log = require("log")

local scripts = {}

local state = {
  loaded = {},       -- { mod = manifest, chunk = table, broken = bool }
  ticking = false,
}

--- Once a second. The first version ran four times a second, and a mod doing
--- any object-array work in there turned into visible freeze-frames on an
--- express run. A script mod that needs finer timing should keep its own
--- clock rather than have every mod pay for it.
local TICK_MS = 1000

--- The surface a script mod is handed.
local function make_api(mod)
  local prefix = "[" .. tostring(mod.id) .. "] "
  return {
    id = mod.id,
    name = mod.name,
    root = mod.root,
    settings = (mod.script or {}).settings or {},

    ue = ue,
    log = {
      info = function(fmt, ...) log.info(prefix .. tostring(fmt), ...) end,
      warn = function(fmt, ...) log.warn(prefix .. tostring(fmt), ...) end,
      debug = function(fmt, ...) log.debug(prefix .. tostring(fmt), ...) end,
    },
  }
end

--- Call one of a mod's entry points, and retire the mod if it misbehaves.
local function invoke(entry, what, ...)
  if entry.broken then return end
  local fn = entry.chunk and entry.chunk[what]
  if type(fn) ~= "function" then return end
  local ok, err = pcall(fn, entry.api, ...)
  if not ok then
    entry.broken = true
    log.warn("script mod %q failed in %s and was dropped: %s",
      tostring(entry.mod.id), what, tostring(err))
  end
end

--- Load every script mod the registry found. Returns how many are live.
function scripts.load(reg)
  if not reg or type(reg.scripts) ~= "function" then return 0 end
  for _, mod in ipairs(reg:scripts()) do
    local rel = (mod.script or {}).entry
    local path = mod.root .. "/" .. rel

    -- loadfile rather than require: a mod's file lives in its own folder, not
    -- on the loader's package path, and two mods may both call theirs
    -- script.lua.
    local chunk, why = loadfile(path)
    if not chunk then
      log.warn("script mod %q: cannot load %s: %s",
        tostring(mod.id), rel, tostring(why))
    else
      local ok, result = pcall(chunk)
      if not ok then
        log.warn("script mod %q: %s raised while loading: %s",
          tostring(mod.id), rel, tostring(result))
      elseif type(result) ~= "table" then
        log.warn("script mod %q: %s returned %s, expected a table",
          tostring(mod.id), rel, type(result))
      else
        local entry = { mod = mod, chunk = result, api = make_api(mod) }
        state.loaded[#state.loaded + 1] = entry

        -- Who wrote it and which version, from the manifest. The script file
        -- deliberately does not repeat them: two places to edit is one place
        -- to forget.
        log.info("script mod: %s %s by %s  (%s)",
          tostring(mod.name), tostring(mod.version), tostring(mod.author), rel)
        if mod.description and mod.description ~= "" then
          log.info("            %s", tostring(mod.description))
        end

        invoke(entry, "started")
      end
    end
  end
  return #state.loaded
end

--- Tell every script mod that a scenario is up and running.
function scripts.scenario()
  for _, entry in ipairs(state.loaded) do
    invoke(entry, "scenario")
  end
  scripts.watch()
end

--- Start the tick, once, and only if anything wants it.
function scripts.watch()
  if state.ticking then return end
  local wanted = false
  for _, entry in ipairs(state.loaded) do
    if entry.chunk and type(entry.chunk.tick) == "function" then wanted = true end
  end
  if not wanted then return end
  if type(_G.LoopAsync) ~= "function" then
    log.warn("no LoopAsync; script mods will not receive tick()")
    return
  end

  state.ticking = true
  local last = os.clock()
  _G.LoopAsync(TICK_MS, function()
    log.guard("script mod tick", function()
      local now = os.clock()
      local dt = now - last
      last = now
      ue.on_game_thread(function()
        for _, entry in ipairs(state.loaded) do
          invoke(entry, "tick", dt)
        end
      end)
    end)
    return false
  end)
  log.debug("script mods tick every %dms", TICK_MS)
end

function scripts.count()
  local live = 0
  for _, entry in ipairs(state.loaded) do
    if not entry.broken then live = live + 1 end
  end
  return live
end

return scripts
