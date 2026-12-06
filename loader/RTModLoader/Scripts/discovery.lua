--- Finds mod packages on disk and turns them into registry entries.
---
--- Deliberately free of UE4SS calls so it can be exercised outside the game.
---
--- Listing a directory is the awkward part: UE4SS's Lua has no portable
--- directory iterator, so an index file is used when present and a shell
--- listing serves as the fallback. Either way a folder only counts as a mod if
--- it holds a readable rtmod.json.

local json = require("json")
local log = require("log")
local registry = require("registry")

local discovery = {}

local INDEX_FILE = "mods.txt"

local function exists(path)
  local fh = io.open(path, "rb")
  if fh then fh:close() return true end
  return false
end
discovery.exists = exists

--- Names listed in Mods/mods.txt, one per line. Written by the installer so the
--- loader never has to shell out on a normal setup.
function discovery.read_index(mods_dir)
  local path = mods_dir .. "/" .. INDEX_FILE
  local fh = io.open(path, "rb")
  if not fh then return nil end
  local names = {}
  for line in fh:lines() do
    -- A UTF-8 BOM on the first line is invisible in an editor but not to a
    -- pattern: it made the opening comment look like a folder name, and the
    -- loader then went looking for a mod called "# RTModLoader mod index.".
    -- Carriage returns come from editing the file on Windows and would
    -- otherwise end up inside the folder name.
    local name = line:gsub("^\239\187\191", "")
                     :gsub("\r", "")
                     :gsub("^%s+", "")
                     :gsub("%s+$", "")
    if name ~= "" and not name:match("^#") then
      names[#names + 1] = name
    end
  end
  fh:close()
  return names
end

--- Fallback listing. `dir /b /ad` is quiet and needs no extra tooling; if the
--- host blocks io.popen this simply yields nothing and the index file is the
--- supported path.
function discovery.list_subdirs(mods_dir)
  local ok, pipe = pcall(io.popen, ('dir /b /ad "%s" 2>nul'):format(
    mods_dir:gsub("/", "\\")))
  if not ok or not pipe then return {} end
  local names = {}
  for line in pipe:lines() do
    local name = line:gsub("%s+$", "")
    if name ~= "" then names[#names + 1] = name end
  end
  pipe:close()
  return names
end

function discovery.candidate_names(mods_dir)
  local indexed = discovery.read_index(mods_dir)
  if indexed and #indexed > 0 then
    log.debug("mods.txt lists %d entry/entries", #indexed)
    return indexed, "mods.txt"
  end
  local listed = discovery.list_subdirs(mods_dir)
  if #listed > 0 then
    log.debug("directory listing found %d entry/entries", #listed)
    return listed, "directory listing"
  end
  return {}, "nothing"
end

--- Read and sanity-check one mod folder. Returns the manifest, or nil plus why.
function discovery.load_mod(mods_dir, name)
  local root = mods_dir .. "/" .. name
  local manifest_path = root .. "/rtmod.json"
  if not exists(manifest_path) then
    return nil, "no rtmod.json"
  end
  local manifest, err = json.decode_file(manifest_path)
  if not manifest then
    return nil, "rtmod.json is unreadable: " .. tostring(err)
  end
  if manifest.manifest_version ~= 1 then
    return nil, ("manifest_version %s, this loader reads 1")
      :format(tostring(manifest.manifest_version))
  end
  for _, field in ipairs({ "id", "name", "kind", "profile" }) do
    if type(manifest[field]) ~= "string" or manifest[field] == "" then
      return nil, "missing field " .. field
    end
  end
  if manifest.kind ~= "train" and manifest.kind ~= "route"
     and manifest.kind ~= "script" then
    return nil, ("unknown kind %q"):format(manifest.kind)
  end

  manifest.root = root
  manifest.folder = name

  -- A script mod has to name a file that exists, for the same reason a train
  -- has to have its meshes: a mod that announces itself and then cannot run is
  -- worse than one that is refused with a reason.
  if manifest.kind == "script" then
    -- A mod that runs code has to be identifiable. For a train a missing
    -- author is untidy; for a script mod it is the difference between a
    -- problem you can trace back and one you cannot.
    for _, field in ipairs({ "author", "version" }) do
      if type(manifest[field]) ~= "string" or manifest[field] == "" then
        return nil, "script mod has no " .. field
      end
    end
    local entry = (manifest.script or {}).entry
    if type(entry) ~= "string" or entry == "" then
      return nil, "script mod has no script.entry"
    end
    if not exists(root .. "/" .. entry) then
      return nil, ("script.entry points at a missing file %s"):format(entry)
    end
  end

  -- Every referenced mesh must be present before the mod is announced, so a
  -- half-copied folder fails here rather than mid-spawn in game.
  if manifest.kind == "train" then
    local cars = (manifest.train or {}).cars
    if type(cars) ~= "table" or #cars == 0 then
      return nil, "train mod has no cars"
    end
    for _, car in ipairs(cars) do
      for component, rel in pairs(car.meshes or {}) do
        if not exists(root .. "/" .. rel) then
          return nil, ("car %s: %s points at a missing file %s")
            :format(tostring(car.id), component, rel)
        end
      end
    end
  end
  return manifest
end

--- Scan `mods_dir` and fill `reg`. Returns loaded count and a list of skips.
function discovery.scan(mods_dir, reg)
  local names, source = discovery.candidate_names(mods_dir)
  log.info("scanning %s (via %s)", mods_dir, source)

  local loaded, skipped = 0, {}
  table.sort(names)
  for _, name in ipairs(names) do
    local manifest, why = discovery.load_mod(mods_dir, name)
    if not manifest then
      -- A folder with no manifest is almost always just a stray directory;
      -- only mention it at debug level.
      if why == "no rtmod.json" then
        log.debug("skipping %s: %s", name, why)
      else
        log.warn("skipping %s: %s", name, why)
        skipped[#skipped + 1] = name .. " (" .. why .. ")"
      end
    else
      local ok
      if manifest.kind == "script" then
        ok = reg:add_script(manifest)
      elseif manifest.kind == "train" then
        ok = reg:add_train(manifest)
      else
        ok = reg:add_route(manifest)
      end
      if ok then
        loaded = loaded + 1
        log.info("loaded %s %q v%s by %s (%s profile)", manifest.kind,
          manifest.name, tostring(manifest.version), tostring(manifest.author),
          manifest.profile)
      else
        skipped[#skipped + 1] = name .. " (rejected by the registry)"
      end
    end
  end

  for _, problem in ipairs(reg:problems()) do
    log.warn("%s", problem)
  end
  return loaded, skipped
end

--- Cooked mods need their pak where the engine mounts paks, which happens long
--- before Lua runs. So this only reports what is missing; the installer stages
--- the files and the player restarts once.
function discovery.cooked_paks_needing_staging(reg, logicmods_dir)
  local pending = {}
  for _, mod in ipairs(reg:trains()) do
    if mod.profile == "cooked" then
      local pak = mod.root .. "/content.pak"
      local staged = logicmods_dir .. "/" .. mod.id .. "_P.pak"
      if exists(pak) and not exists(staged) then
        pending[#pending + 1] = { id = mod.id, from = pak, to = staged }
      end
    end
  end
  return pending
end

discovery.row_prefix = registry.row_prefix

return discovery
