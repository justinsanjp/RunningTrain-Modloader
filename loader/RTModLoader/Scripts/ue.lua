--- Every UE4SS call the loader makes, in one place.
---
--- Isolating them has two purposes: the rest of the loader stays testable
--- outside the game, and when UE4SS changes an API (or a build needs different
--- AOB signatures) there is exactly one file to adjust.
---
--- Every wrapper is defensive. UE 5.7 is newer than UE4SS's stable release, so
--- a given entry point may simply be absent; the loader must then degrade to
--- "this feature is unavailable" rather than erroring inside an engine hook.

local log = require("log")

local ue = {}

--- True when running inside UE4SS rather than a plain Lua interpreter.
function ue.available()
  return type(_G.StaticFindObject) == "function"
end

local function has(name)
  return type(_G[name]) == "function"
end

--- Which UE4SS entry points this build actually exposes. Logged at startup so a
--- bug report says what was missing instead of just "did not work".
function ue.capabilities()
  return {
    StaticFindObject = has("StaticFindObject"),
    FindFirstOf = has("FindFirstOf"),
    FindAllOf = has("FindAllOf"),
    RegisterHook = has("RegisterHook"),
    NotifyOnNewObject = has("NotifyOnNewObject"),
    ExecuteInGameThread = has("ExecuteInGameThread"),
    StaticConstructObject = has("StaticConstructObject"),
    RegisterKeyBind = has("RegisterKeyBind"),
    LoadAsset = has("LoadAsset"),
  }
end

function ue.report_capabilities()
  local caps = ue.capabilities()
  local missing = {}
  for name, present in pairs(caps) do
    if not present then missing[#missing + 1] = name end
  end
  if #missing == 0 then
    log.info("UE4SS exposes every entry point the loader uses")
  else
    table.sort(missing)
    log.warn("UE4SS is missing: %s - the matching features stay off",
      table.concat(missing, ", "))
  end
  return caps
end

local function valid(obj)
  if obj == nil then return false end
  local ok, result = pcall(function() return obj:IsValid() end)
  return ok and result == true
end
ue.valid = valid

--- Find an object by full path, e.g. "/Game/Assets/Blueprints/_GLOBAL_BP/_DATA_SCENARIO".
function ue.find_object(path)
  if not has("StaticFindObject") then return nil end
  local obj = log.guard("StaticFindObject(" .. path .. ")", _G.StaticFindObject, path)
  if valid(obj) then return obj end
  return nil
end

--- First live instance of a class, by short name, e.g. "UI_SessionSelector_C".
function ue.first_of(class_name)
  if not has("FindFirstOf") then return nil end
  local obj = log.guard("FindFirstOf(" .. class_name .. ")", _G.FindFirstOf, class_name)
  if valid(obj) then return obj end
  return nil
end

function ue.all_of(class_name)
  if not has("FindAllOf") then return {} end
  return log.guard("FindAllOf(" .. class_name .. ")", _G.FindAllOf, class_name) or {}
end

--- Run `fn` on the game thread. Touching UObjects from UE4SS's own thread is
--- the classic source of random crashes, so anything that mutates goes here.
function ue.on_game_thread(fn)
  if has("ExecuteInGameThread") then
    _G.ExecuteInGameThread(function() log.guard("game-thread work", fn) end)
  else
    log.guard("game-thread work (executed inline)", fn)
  end
end

--- Run `fn` after `ms` milliseconds.
---
--- UE4SS's ExecuteWithDelay fires its callback off the game thread, so
--- anything touching UObjects inside `fn` has to go through ue.on_game_thread
--- itself. Without the primitive the work runs at once, which is the old
--- behaviour rather than a failure.
function ue.after(ms, fn)
  if has("ExecuteWithDelay") then
    _G.ExecuteWithDelay(ms, function() log.guard("delayed work", fn) end)
  else
    log.guard("delayed work (executed inline)", fn)
  end
end

--- Call back whenever an object of `class_path` is constructed.
--- Used to catch menu widgets, which do not exist until the player opens them.
function ue.on_new_object(class_path, callback)
  if not has("NotifyOnNewObject") then
    log.warn("NotifyOnNewObject unavailable; cannot watch for %s", class_path)
    return false
  end
  local ok = pcall(_G.NotifyOnNewObject, class_path, function(obj)
    log.guard("handler for " .. class_path, callback, obj)
  end)
  if not ok then
    log.warn("could not watch for %s", class_path)
  end
  return ok
end

--- Hook a UFunction.
---
--- UE4SS exposes exactly one overload,
--- `RegisterHook(name, Callback, PostCallback)`, and both callbacks are
--- positional: passing nil for one is "no overload found", not an optional
--- argument. So a no-op stands in for whichever half the caller does not want.
function ue.hook(ufunction, pre, post)
  if not has("RegisterHook") then
    log.warn("RegisterHook unavailable; cannot hook %s", ufunction)
    return false
  end
  local function noop() end
  local pre_fn = pre and function(...) log.guard("pre-hook " .. ufunction, pre, ...) end
                     or noop
  local post_fn = post and function(...) log.guard("post-hook " .. ufunction, post, ...) end
                      or noop
  local ok, err = pcall(_G.RegisterHook, ufunction, pre_fn, post_fn)
  if not ok then
    log.warn("hooking %s failed: %s", ufunction, tostring(err))
    return false
  end
  log.debug("hooked %s", ufunction)
  return true
end

--- Hook a UFunction that may not exist yet.
---
--- UE4SS can only hook a function whose class is already loaded, and Blueprint
--- widgets load lazily -- a menu's class does not exist until the player opens
--- it. Registering at startup therefore fails for everything in the menus, with
--- "no UFunction with the specified name was found".
---
--- So the hook is attempted once, and on failure deferred: the class is watched
--- instead, and the hook goes on the first instance that appears. The watch is
--- dropped once it succeeds.
local deferred = {}

function ue.hook_when_loaded(ufunction, pre, post)
  if ue.hook(ufunction, pre, post) then
    return true
  end
  if deferred[ufunction] then
    return false
  end

  -- "/Game/Path/Asset.Class_C:Function" -> "/Game/Path/Asset.Class_C"
  local class_path = ufunction:match("^(.*)%:[^:]+$")
  if not class_path then
    return false
  end

  deferred[ufunction] = true
  log.info("deferring the hook on %s until its class is loaded",
    ufunction:gsub(".*[%./]", ""))

  local ok = ue.on_new_object(class_path, function()
    if deferred[ufunction] == "done" then return end
    if ue.hook(ufunction, pre, post) then
      deferred[ufunction] = "done"
      log.info("hooked %s once its class appeared", ufunction:gsub(".*[%./]", ""))
    end
  end)
  if not ok then
    log.warn("cannot watch %s; %s stays unhooked", class_path, ufunction)
  end
  return false
end

--- Build an FName the way UE4SS itself does.
---
--- A bare Lua string handed to a UFunction's FName parameter does not get
--- converted -- it faults in the engine and takes the process down. UE4SS's own
--- shipped mods construct one explicitly instead:
---     FName(name, EFindName.FNAME_Add)
--- and that is what every call with a Name parameter has to be given.
---
--- Returns nil when FName is unavailable, so callers can refuse rather than
--- pass a string and crash.
function ue.fname(name)
  if type(name) ~= "string" then return name end

  local ok, helpers = pcall(require, "UEHelpers")
  if ok and helpers and helpers.FindOrAddFName then
    local made = log.guard("UEHelpers.FindOrAddFName", helpers.FindOrAddFName, name)
    if made ~= nil then return made end
  end

  if _G.FName ~= nil and _G.EFindName ~= nil then
    local built = log.guard("FName(" .. name .. ")", function()
      return _G.FName(name, _G.EFindName.FNAME_Add)
    end)
    if built ~= nil then return built end
  end

  log.warn("cannot build an FName for %q on this build", name)
  return nil
end

--- Build an FText the way the engine does.
---
--- The same lesson as FName: a bare Lua string handed to a Text parameter or
--- array element is not converted, it is passed through raw. KismetTextLibrary
--- has Conv_StringToText, which builds the FText inside the engine, so nothing
--- has to be guessed on the Lua side.
function ue.ftext(value)
  if type(value) ~= "string" then return value end
  local lib = ue.find_object("/Script/Engine.Default__KismetTextLibrary")
  if not lib then
    log.warn("KismetTextLibrary unavailable; cannot build an FText")
    return nil
  end
  local text, err = ue.call(lib, "Conv_StringToText", value)
  if text == nil then
    log.warn("Conv_StringToText(%q) failed: %s", value, tostring(err))
    return nil
  end
  return text
end

--- Read an FText (or anything string-ish) as a Lua string.
--- UE4SS wraps FText in userdata whose tostring() is just its address, so the
--- value has to come from ToString().
function ue.text_to_string(value)
  if value == nil then return nil end
  if type(value) == "string" then return value end
  if type(value) == "userdata" or type(value) == "table" then
    for _, method in ipairs({ "ToString", "AsString", "Get" }) do
      local ok, result = pcall(function() return value[method](value) end)
      if ok and type(result) == "string" then return result end
    end
  end
  local ok, result = pcall(tostring, value)
  return ok and result or nil
end

--- What methods a UE4SS-wrapped object offers, for working out which API to use
--- on a build without having to guess.
function ue.describe(value)
  local kind = type(value)
  local names = {}
  local ok = pcall(function()
    local mt = getmetatable(value)
    local index = mt and mt.__index
    if type(index) == "table" then
      for key in pairs(index) do
        if type(key) == "string" then names[#names + 1] = key end
      end
    end
  end)
  if not ok or #names == 0 then
    return kind .. " (no inspectable methods)"
  end
  table.sort(names)
  return ("%s: %s"):format(kind, table.concat(names, ", "))
end

--- Read a property, tolerating absence. UE4SS indexes properties directly on
--- the object, and a missing one raises rather than returning nil.
function ue.get(obj, name)
  if not valid(obj) then return nil end
  local ok, value = pcall(function() return obj[name] end)
  if not ok then return nil end
  return value
end

function ue.set(obj, name, value)
  if not valid(obj) then return false end
  local ok, err = pcall(function() obj[name] = value end)
  if not ok then
    log.debug("cannot set %s: %s", name, tostring(err))
    return false
  end
  return true
end

--- Call a UFunction by name, tolerating absence.
---
--- A nil argument is refused rather than passed on. Where a UFunction expects
--- an object pointer, handing it nil does not raise a Lua error -- it
--- dereferences null inside the engine and kills the process
--- (EXCEPTION_ACCESS_VIOLATION reading 0x70). That cost three crashes before it
--- was caught, so it is checked here once instead of at every call site.
--- Pass an explicit placeholder ("None" for an FName, 0, false) when a
--- parameter is genuinely meant to be empty.
function ue.call(obj, name, ...)
  if not valid(obj) then return nil, "invalid object" end
  local fn = ue.get(obj, name)
  if fn == nil then return nil, "no such function: " .. name end

  local argc = select("#", ...)
  for i = 1, argc do
    if select(i, ...) == nil then
      local why = ("%s: argument %d of %d is nil; refusing the call "
        .. "(a nil object parameter faults the engine)"):format(name, i, argc)
      log.error("%s", why)
      return nil, why
    end
  end

  local packed = table.pack(pcall(fn, obj, ...))
  if not packed[1] then
    return nil, tostring(packed[2])
  end
  return table.unpack(packed, 2, packed.n)
end

--- Find a named child component or widget on an object.
function ue.child(obj, name)
  return ue.get(obj, name)
end

function ue.full_name(obj)
  if not valid(obj) then return "<invalid>" end
  local ok, name = pcall(function() return obj:GetFullName() end)
  return ok and name or "<unnamed>"
end

--- Game instance, via UEHelpers when UE4SS provides it.
function ue.game_instance()
  local ok, helpers = pcall(require, "UEHelpers")
  if ok and helpers and helpers.GetGameInstance then
    local gi = log.guard("UEHelpers.GetGameInstance", helpers.GetGameInstance)
    if valid(gi) then return gi end
  end
  return ue.first_of("GIns_RUNNING_TRAIN_C") or ue.first_of("GameInstance")
end

--- Ask UE4SS to dump a .usmap of the loaded reflection data.
---
--- Worth having here because the game cooks *unversioned properties*: without
--- a .usmap, an offline extractor can read a package's name map but not its
--- property values. This build's dumper includes Blueprint-generated enums and
--- structs, which is exactly what `ETrainRoute` and the scenario row struct are.
--- The dump lands beside the game executable; an offline extractor needs it
--- to read property values at all.
function ue.dump_usmap()
  if type(_G.DumpUSMAP) ~= "function" then
    log.warn("this UE4SS build has no DumpUSMAP(); use the GUI Dumpers tab "
      .. "or CTRL+Numpad 5")
    return false
  end
  log.info("dumping .usmap - this takes a moment")
  local ok = log.guard("DumpUSMAP", _G.DumpUSMAP)
  log.info("usmap dump requested; look in the ue4ss folder for the file")
  return ok ~= nil
end

function ue.world()
  local ok, helpers = pcall(require, "UEHelpers")
  if ok and helpers and helpers.GetWorld then
    local world = log.guard("UEHelpers.GetWorld", helpers.GetWorld)
    if valid(world) then return world end
  end
  return nil
end

return ue
