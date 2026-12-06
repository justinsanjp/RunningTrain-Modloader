--- Feature switches, read from Mods/rtmodloader.cfg.
---
--- Why this exists: some UE4SS operations are fine on one build and crash the
--- game on another, and the only way to tell is to run it. Anything that has
--- been seen to crash is off by default and can be turned on once it is known
--- to work, so a bad guess costs a missing feature instead of a crash.
---
--- Format is one `key = value` per line; `#` starts a comment.
---   write_text_options = true

local log = require("log")

local config = {}

local defaults = {
  -- Appending to the Train Set row writes a TArray<FText>. The first attempt
  -- crashed because it handed over bare Lua strings; the entries are now built
  -- with KismetTextLibrary.Conv_StringToText, the same lesson as FName.
  write_text_options = true,

  -- Read-only inspection of the Train Set row. Cheap and safe, and its output
  -- is what tells us how to do the write properly.
  probe_train_row = true,

  -- Attach custom geometry to spawned trains.
  apply_train_meshes = true,

  -- Apply this mod's cars to every train the game spawns, whatever the Train
  -- Set row says. It sidesteps the UI entirely: pick any stock train with the
  -- same car count and the mod's geometry goes onto it. Empty = off.
  force_train = "",

  -- Comma-separated component names to attach, e.g. "Base_CHASIS". Empty =
  -- all of them. Narrowing this is how a component that faults gets isolated.
  mesh_components = "",

  -- Add route buttons to the scenario selector.
  inject_route_buttons = true,

  -- Play a mod's own engine loops from its .wav files, through the Media
  -- Framework. Turn this off to tell a sound problem from everything else:
  -- the JR East was the only train with sound and the only one that crashed,
  -- and that comparison is what found the leak behind it.
  sounds = true,

  log_level = "info",
}

local values = {}
for key, value in pairs(defaults) do values[key] = value end

local function parse_value(text)
  if text == "true" then return true end
  if text == "false" then return false end
  local number = tonumber(text)
  if number then return number end
  return text
end

function config.load(path)
  local fh = io.open(path, "r")
  if not fh then
    log.debug("no config at %s; using defaults", path)
    return values
  end
  local applied = {}
  for line in fh:lines() do
    local key, raw = line:match("^%s*([%w_]+)%s*=%s*([^#]*)")
    if key then
      raw = raw:gsub("%s+$", "")
      if defaults[key] == nil then
        log.warn("unknown config key %q in %s", key, path)
      else
        values[key] = parse_value(raw)
        applied[#applied + 1] = ("%s=%s"):format(key, tostring(values[key]))
      end
    end
  end
  fh:close()
  if #applied > 0 then
    log.info("config: %s", table.concat(applied, ", "))
  end
  return values
end

function config.get(key)
  return values[key]
end

function config.all()
  return values
end

--- Written on first run so the switches are discoverable without the docs.
function config.write_default(path)
  if io.open(path, "r") then return false end
  local fh = io.open(path, "w")
  if not fh then return false end
  fh:write("# RTModLoader settings. Restart the game after changing these.\n")
  fh:write("#\n")
  fh:write("# write_text_options: let the loader append custom trains to the\n")
  fh:write("#   Train Set row. This writes a TArray<FText> through UE4SS, which\n")
  fh:write("#   crashed build 5.7.4-51494982. Turn on only if the probe output in\n")
  fh:write("#   RTModLoader.log says this build handles it.\n")
  fh:write("write_text_options = false\n\n")
  fh:write("# force_train: apply this mod id to every train the game spawns,\n")
  fh:write("#   ignoring the Train Set row. Pick a stock train with the same\n")
  fh:write("#   car count (a 3-car mod -> HR1500-3Cars) and the mod's geometry\n")
  fh:write("#   is swapped onto it. This is how to use a train mod while the\n")
  fh:write("#   Train Set row cannot be extended. Empty = off.\n")
  fh:write("force_train =\n\n")
  fh:write("probe_train_row = true\n")
  fh:write("apply_train_meshes = true\n")
  fh:write("inject_route_buttons = true\n")
  fh:write("log_level = info\n")
  fh:close()
  return true
end

return config
