--- Puts custom trains into the "Train Set" row of the start popup.
---
--- How that row works (dumped with a .usmap, see docs/GAME_INTERNALS.md 6):
--- `UI_SessionStart_Pop` builds its settings rows from `UMG_BtnSettings_C`
--- widgets. The train row is `UMG_BtnSettings_1` (its `English` caption is
--- literally "Train Set"), and its options are a plain `TArray<FText>` in
--- `SelectionOPTArray` / `SelectionOPTArrayJP`, filled at runtime from the
--- scenario row's `TrainAllowed`. The current choice is `OptSelectionIndex`,
--- moved by `NextOpt` / `PrevOpt`.
---
--- So a custom train needs no new enum value: its name is appended to that
--- array, and when the player confirms with it selected, the index is put back
--- to a stock train with the same car count. The game then spawns its own train
--- through its own code path, and the spawn hook swaps the meshes onto it.
--- Nothing stock is replaced -- the appended entry is one more element in one
--- widget instance's array.

local config = require("config")
local log = require("log")
local ue = require("ue")

local trainsel = {}

local POPUP_CLASS = "UI_SessionStart_Pop_C"
local POPUP_PATH = "/Game/AssetUI/HUD_Menu/UI_SessionStart_Pop.UI_SessionStart_Pop_C"
local ROW_PATH = "/Game/AssetUI/UMG_MasterButton/UMG_BtnSettings.UMG_BtnSettings_C"
local TRAIN_ROW = "UMG_BtnSettings_1"
-- How often the open popup's Train Set row is checked and, if the game has
-- refilled it, extended again. One array read per pass; the entries reappear
-- well within the time it takes to look at the row after toggling a setting.
local WATCH_MS = 300

local state = {
  registry = nil,
  -- per popup instance: how many options the game itself put there
  stock_counts = setmetatable({}, { __mode = "k" }),
  -- which popup an option row belongs to
  row_owner = setmetatable({}, { __mode = "k" }),
  -- the train the player picked from our additions, or nil
  pending_train = nil,
  -- Set once the start button has been handled for the open popup; see
  -- on_confirm for why the selection must then be left alone.
  confirmed = false,
}

function trainsel.bind(reg)
  state.registry = reg
end

--- A stable key for a UObject.
---
--- UE4SS returns a fresh wrapper for the same object on every lookup, so using
--- the wrapper itself as a table key silently never matches again: the stock
--- option count was stored under one wrapper and looked up under another, and
--- `trainsel.selected` therefore always returned nil -- the custom train was
--- listed and selectable, and the loader never learned it had been chosen.
local function key_of(obj)
  if not ue.valid(obj) then return nil end
  return ue.full_name(obj)
end

function trainsel.pending_train()
  return state.pending_train
end

function trainsel.clear_pending()
  state.pending_train = nil
end

--- "HR1500-3Cars" -> 3. The car count is what a stock train has to match for
--- the swap to line up one mod car per spawned car.
local function car_count_from_label(label)
  local n = tostring(label or ""):match("(%d+)%s*Cars?")
  return tonumber(n)
end

local function text_of(entry)
  if type(entry) == "table" then
    local direct = entry.SourceString or entry.LocalizedString
      or entry.CultureInvariantString
    if direct then return direct end
  end
  return ue.text_to_string(entry) or ""
end

--- Read a TArray<FText> into a plain Lua list of strings.
---
--- Every step logs *before* it runs. A crash here takes the process down with
--- no Lua traceback, so the last line in the log is what names the operation
--- that did it -- that is how the TArray<FText> write was identified.
local function read_options(row, field)
  log.debug("probe: reading %s", field)
  local arr = ue.get(row, field)
  if arr == nil then
    log.debug("probe: %s is nil", field)
    return nil
  end
  log.debug("probe: %s is a %s", field, type(arr))

  local out = {}
  local ok, err = pcall(function()
    local count
    if type(arr.GetArrayNum) == "function" then
      count = arr:GetArrayNum()
    else
      count = #arr
    end
    log.debug("probe: %s holds %s element(s)", field, tostring(count))
    if not state.api_logged then
      state.api_logged = true
      log.info("TArray API -> %s", ue.describe(arr))
      if (count or 0) > 0 then
        log.info("FText API  -> %s", ue.describe(arr[1]))
      end
    end
    for i = 1, (count or 0) do
      local element = arr[i]
      if type(element) == "userdata" and type(element.get) == "function" then
        local ok_get, inner = pcall(function() return element:get() end)
        if ok_get then element = inner end
      end
      out[i] = text_of(element)
    end
  end)
  if not ok then
    log.warn("cannot read %s: %s", field, tostring(err))
    return nil
  end
  log.debug("probe: %s = [%s]", field, table.concat(out, ", "))
  return out
end

local function make_text(value)
  -- Never a bare string: an unconverted Lua string in a Text slot is what
  -- crashed the first attempt at this, the same way bare strings crashed every
  -- FName parameter.
  return ue.ftext(value)
end

--- Append our entries. Returns the number of stock options that were there.
local function append_options(row, names)
  local stock = read_options(row, "SelectionOPTArray")
  if stock == nil then
    log.warn("cannot read %s.SelectionOPTArray - train row not extended", TRAIN_ROW)
    return nil
  end
  if #stock == 0 then
    return nil           -- the game has not filled it yet; try again next tick
  end

  -- Already extended? Then there is nothing to do.
  for _, existing in ipairs(stock) do
    for _, wanted in ipairs(names) do
      if existing == wanted then return nil end
    end
  end

  local extended, extended_jp = {}, {}
  for i, value in ipairs(stock) do
    local t = make_text(value)
    if t == nil then
      log.warn("cannot rebuild the option list as FText; leaving the row alone")
      return nil
    end
    extended[i] = t
    extended_jp[i] = t
  end
  local jp = read_options(row, "SelectionOPTArrayJP")
  if jp and #jp == #stock then
    for i, value in ipairs(jp) do
      extended_jp[i] = make_text(value) or extended_jp[i]
    end
  end

  for _, wanted in ipairs(names) do
    local t = make_text(wanted)
    if t == nil then return nil end
    extended[#extended + 1] = t
    extended_jp[#extended_jp + 1] = t
  end

  log.warn("about to write %d entries into %s.SelectionOPTArray "
    .. "(TArray<FText>) - if the log stops here, this is what crashed",
    #extended, TRAIN_ROW)
  if not ue.set(row, "SelectionOPTArray", extended) then
    log.warn("could not write %s.SelectionOPTArray", TRAIN_ROW)
    return nil
  end
  log.info("SelectionOPTArray write returned without faulting")
  ue.set(row, "SelectionOPTArrayJP", extended_jp)
  return #stock
end

--- Inspect the Train Set row and, if this build is known to take it, append the
--- custom trains.
---
--- The write is behind a switch because appending to the row means handing
--- UE4SS a Lua table for a `TArray<FText>` property, and on build
--- 5.7.4-51494982 that faulted inside UE4SS (access violation reading 0x70)
--- rather than failing cleanly. The read-only probe still runs, so the log says
--- what the row contains and whether the write would have anything to do.
--- Print the popup's widget tree, once.
---
--- Needed to add a row of our own. All nine UMG_BtnSettings slots the popup
--- ships with are taken -- Train Set, Color, Season, Weather, Free Practice,
--- Auto Driving, Hidden UI, No Speedometer, Hard Mode -- so a Free Walk row
--- has to be created and put into the same container the World Settings rows
--- sit in. This says what that container is called.
---
--- Bounded and one-shot: a popup holds on the order of a hundred widgets, and
--- it is printed once per session rather than every time the popup opens.
local dumped = false
local function dump_tree(popup)
  if dumped then return end
  dumped = true

  local tree = ue.get(popup, "WidgetTree")
  if not ue.valid(tree) then
    log.debug("no WidgetTree on the popup; cannot plan a new row")
    return
  end
  local all = ue.get(tree, "AllWidgets")
  local n = 0
  if all then
    local ok, cnt = pcall(function() return #all end)
    n = (ok and type(cnt) == "number") and cnt or 0
  end
  log.info("popup widget tree: %d widget(s)", n)

  for i = 1, math.min(n, 120) do
    local w = all[i]
    if type(w) == "userdata" and type(w.get) == "function" then
      local okw, inner = pcall(function() return w:get() end)
      if okw then w = inner end
    end
    if ue.valid(w) then
      local full = ue.full_name(w)
      local cls = (full:match("^(%S+)") or "?"):gsub(".*%.", "")
      local name = full:gsub(".*%.", "")
      -- Containers and the settings rows are the only interesting ones; the
      -- rest is text and images.
      if cls:find("Box") or cls:find("Panel") or cls:find("Scroll")
         or cls:find("Border") or name:find("BtnSettings") then
        log.info("    %-28s %s", name, cls)
      end
    end
  end
end

function trainsel.extend(popup)
  log.guard("widget tree dump", function() dump_tree(popup) end)

  if not ue.valid(popup) then return end
  local reg = state.registry
  if not reg then return end

  local trains = reg:trains()
  if #trains == 0 then return end

  local row = ue.child(popup, TRAIN_ROW)
  if not ue.valid(row) then
    log.warn("the start popup has no %s - cannot list custom trains", TRAIN_ROW)
    return
  end

  local names = {}
  for i, mod in ipairs(trains) do
    names[i] = mod.display_name_en or mod.name
  end

  -- This now runs a few times a second while the popup is open (see watch),
  -- so the probe only speaks when the row actually changed -- which is also
  -- the interesting moment: Free Practice swaps the whole list.
  if config.get("probe_train_row") then
    local options = read_options(row, "SelectionOPTArray")
    local index = ue.get(row, "OptSelectionIndex")
    if options then
      local signature = table.concat(options, "|")
      if state.last_row_signature ~= signature then
        state.last_row_signature = signature
        log.info("Train Set row: %d option(s) [%s], current index %s",
          #options, table.concat(options, " | "), tostring(index))
      end
      -- Only stock entries count towards the stock count; once our own are in
      -- the list they must not be mistaken for the game's.
      local stock = 0
      for _, label in ipairs(options) do
        local ours = false
        for _, wanted in ipairs(names) do
          if label == wanted then ours = true break end
        end
        if not ours then stock = stock + 1 end
      end
      state.stock_counts[key_of(popup)] = stock
      state.row_owner[key_of(row)] = key_of(popup)
    end
  end

  if not config.get("write_text_options") then
    log.info("not adding %d custom train(s) to the Train Set row: "
      .. "write_text_options is off (see Mods/rtmodloader.cfg)", #names)
    return
  end

  local stock_count = append_options(row, names)
  if stock_count then
    local first_time = state.stock_counts[key_of(popup)] == nil
    state.stock_counts[key_of(popup)] = stock_count
    if first_time then
      -- A popup seen for the first time is a fresh choice, and its detail
      -- line is a fresh original to remember.
      state.confirmed = false
      state.series_text = nil
      state.series_shown = nil
      log.info("Train Set row extended: %d stock option(s) + %d custom (%s)",
        stock_count, #names, table.concat(names, ", "))
    else
      log.debug("Train Set row re-extended after the game refilled it")
    end
  end
end

--- Which mod is selected right now, if any, plus the stock index to fall back to.
function trainsel.selected(popup)
  local stock_count = state.stock_counts[key_of(popup)]
  if not stock_count then return nil end
  local row = ue.child(popup, TRAIN_ROW)
  if not ue.valid(row) then return nil end
  local index = ue.get(row, "OptSelectionIndex")
  if type(index) ~= "number" then return nil end
  -- OptSelectionIndex is 0-based; our entries sit past the stock ones.
  local offset = index - stock_count
  if offset < 0 then return nil end
  local mod = state.registry and state.registry:trains()[offset + 1]
  if not mod then return nil end
  return mod, row, stock_count
end

--- Pick the stock option the game should actually run: same car count as the
--- mod, so one mod car lands on each spawned car.
--- Which ETrainSeries value each stock label stands for.
---
--- Read out of the enum asset itself (`ETrainSeries` in the game's
--- `_GLOBAL_BP` package), not inferred. Two things
--- there are easy to get wrong, and getting them wrong is expensive:
---
---  * the number in `NewEnumeratorN` is NOT the stored value. The value is the
---    entry's position in the asset's `Names` table, so NewEnumerator15 is 1
---    and NewEnumerator9 is 7. Taking the name at face value put 9 on the wire
---    for a train set that has no such series, and the session came up with no
---    cars at all while the game still policed a speed limit -- the
---    "over-running" warning on an empty track.
---  * the labels are Japanese in the asset ("1500-3車") and English in the row
---    ("HR1500-3Cars"), and the English ones carry an HR/DC prefix the asset
---    does not.
---
--- Cross-checked against the running game: DC85-4両 is 7, and the spawned
--- Kiha85 reported TrainType = 7; 1500-6両 is 3, and a spawned MoHa115
--- reported 3.
local SERIES_FOR_LABEL = {
  ["HR1100-2Cars"] = 0,
  ["HR1100-4Cars"] = 1,
  ["HR1500-3Cars"] = 2,
  ["HR1500-6Cars"] = 3,
  ["HR3800-4Cars"] = 4,
  ["KR5000-2Cars"] = 5,
  ["KR5000-4Cars"] = 6,
  ["DC8500-4Cars"] = 7,
  ["DC40-2Cars"]   = 8,
}

--- Pick the stock option the game should actually run.
---
--- A mod may name its base in its manifest:
---
---     "train": { "base_train": "HR1500-3Cars", ... }
---
--- and that is worth doing, because the base decides far more than the car
--- count. The game parks cars on a grid set by the base (the 113 about 20 m
--- apart, the Kiha85 about 21.7 m), and every stock class names its own body
--- parts, so the loader's list of what to hide is per class. Letting whichever
--- train a route happens to allow become the base made the same mod behave
--- differently from route to route.
---
--- Without `base_train` the old rule stands: a stock set with the same number
--- of cars, so one mod car lands on each spawned car.
local function base_index_for(row, stock_count, mod)
  local options = read_options(row, "SelectionOPTArray") or {}
  local train = mod.train or {}

  local wanted_base = train.base_train
  if type(wanted_base) == "string" and wanted_base ~= "" then
    for i = 1, stock_count do
      if options[i] == wanted_base then
        return i - 1, options[i]      -- 0-based
      end
    end
    -- Named but not offered here: say so rather than quietly using something
    -- else, because the difference is visible in the game.
    log.warn("%s asks for base train %q, which this scenario does not offer "
      .. "(%s) - falling back to car count",
      mod.id, wanted_base, table.concat(options, ", ", 1, stock_count))
  end

  local wanted = #((train.consist) or {})
  for i = 1, stock_count do
    local count = car_count_from_label(options[i])
    if count and wanted > 0 and count == wanted then
      return i - 1, options[i]
    end
  end
  return 0, options[1]
end

--- Called from a *pre*-hook on the start button, before the game reads the
--- row. Hands the game a stock selection and records the mod so the spawn
--- hook knows what to put on the train.
---
--- Why the index has to be rewritten at all: the game fills the Train Set row
--- from the scenario row's `TrainAllowed` and, on start, uses
--- `OptSelectionIndex` as an index *into that array* to pick the `ETrainSeries`
--- it spawns. The custom entries sit past the end of it, so leaving the index
--- there reads past the array -- which on one route happened to land on a
--- default train and on others spawned nothing. A stock set with the same car
--- count is what the game must see; the mod's geometry goes on top of it.
---
--- Idempotent: the click fires more than one bound event and the hook may run
--- for each, and after the first pass the row already shows a stock index --
--- a second pass must not read that as "the player chose a stock train".
function trainsel.on_confirm(popup)
  if state.confirmed then return state.pending_train ~= nil end
  local mod, row, stock_count = trainsel.selected(popup)
  if not mod then
    state.pending_train = nil
    state.confirmed = true
    return false
  end

  local base, base_label = base_index_for(row, stock_count, mod)

  -- Writing the index is not enough, and the log proves it: with the row at
  -- [HR1500-3Cars ... DC8500-4Cars] we set index 0 and the game spawned the
  -- Kiha85, the *last* stock entry. The reason is that the game stores its
  -- choice when the arrows move. Stepping onto a custom entry runs its
  -- OnValueChanged with an index past the end of its own list, it clamps to
  -- the last valid one, and that is what it remembers. A later write to
  -- OptSelectionIndex changes the number but not the decision.
  --
  -- So the index is put one short of the target and the game's own arrow
  -- handler is called to land on it. That makes the game recompute the series
  -- through its own code path, with no guessing at how a label maps to an
  -- ETrainSeries value.
  local stepped = false
  if base > 0 then
    ue.set(row, "OptSelectionIndex", base - 1)
    stepped = ue.call(row, "NextOpt") ~= nil
  else
    ue.set(row, "OptSelectionIndex", base + 1)
    stepped = ue.call(row, "PrevOpt") ~= nil
  end
  -- Whatever the arrow did, the index must end up where it belongs.
  ue.set(row, "OptSelectionIndex", base)

  -- And the decision itself, which lives on the GameInstance. Without this the
  -- index is cosmetic: it was set to 0 and the game still spawned the train
  -- its own clamped OnValueChanged had stored.
  local series = base_label and SERIES_FOR_LABEL[base_label]
  if series then
    local gi = ue.game_instance()
    if ue.valid(gi) then
      local before = ue.get(gi, "TRAIN_Series")
      ue.set(gi, "TRAIN_Series", series)
      log.info("TRAIN_Series %s -> %d for base %q",
        tostring(before), series, tostring(base_label))
    end
  elseif base_label then
    log.warn("no ETrainSeries value known for %q; the game will pick its own",
      tostring(base_label))
  end
  state.pending_train = mod
  state.confirmed = true
  -- Kept by name, not by number. The row is rebuilt by the game while the
  -- popup is open and the stock entries do not always come back in the same
  -- order -- two scenarios in one session listed HR1500-3Cars at index 2 and
  -- at index 0. A number written once is stale the moment that happens.
  state.base_label = base_label
  log.info("custom train %q selected; running stock set %q (index %d) underneath",
    mod.name, tostring(base_label), base)

  local gi = ue.game_instance()
  if ue.valid(gi) then
    log.debug("game instance TRAIN_Series is now %s",
      tostring(ue.get(gi, "TRAIN_Series")))
  end
  return true
end

--- A new level means the next popup is a new choice.
function trainsel.reset_confirm()
  state.confirmed = false
  state.base_label = nil
end

function trainsel.install_hooks()
  local watched = ue.on_new_object(POPUP_PATH, function(popup)
    ue.on_game_thread(function() trainsel.extend(popup) end)
  end)
  if not watched then
    log.warn("cannot watch for the start popup; custom trains will not be listed")
  end

  -- The game refills the Train Set row whenever a setting that affects it
  -- changes -- Free Practice replaces the whole list with every passenger
  -- series -- and the entries appended earlier go with it. Each settings row
  -- has a bound OnValueChanged on the popup; after any of them the row is
  -- extended again. Which row is Free Practice does not matter.
  for _, fn in ipairs({
    "BndEvt__UI_SessionStart_Pop_UMG_BtnSettings_K2Node_ComponentBoundEvent_8_OnValueChanged__DelegateSignature",
    "BndEvt__UI_SessionStart_Pop_UMG_BtnSettings_1_K2Node_ComponentBoundEvent_5_OnValueChanged__DelegateSignature",
    "BndEvt__UI_SessionStart_Pop_UMG_BtnSettings_2_K2Node_ComponentBoundEvent_9_OnValueChanged__DelegateSignature",
    "BndEvt__UI_SessionStart_Pop_UMG_BtnSettings_3_K2Node_ComponentBoundEvent_11_OnValueChanged__DelegateSignature",
    "BndEvt__UI_SessionStart_Pop_UMG_BtnSettings_4_K2Node_ComponentBoundEvent_12_OnValueChanged__DelegateSignature",
    "BndEvt__UI_SessionStart_Pop_UMG_BtnSettings_7_K2Node_ComponentBoundEvent_18_OnValueChanged__DelegateSignature",
    "BndEvt__UI_SessionStart_Pop_UMG_BtnSettings_8_K2Node_ComponentBoundEvent_19_OnValueChanged__DelegateSignature",
    "BndEvt__UI_SessionStart_Pop_UMG_BtnSettings_9_K2Node_ComponentBoundEvent_20_OnValueChanged__DelegateSignature",
    "BndEvt__UI_SessionStart_Pop_UMG_BtnSettings_10_K2Node_ComponentBoundEvent_21_OnValueChanged__DelegateSignature",
  }) do
    ue.hook_when_loaded(("%s:%s"):format(POPUP_PATH, fn), nil, function(popup)
      local w = popup:get()
      trainsel.extend(w)
      trainsel.note_selection(w)
    end)
  end

  -- Hook only functions the Blueprint actually declares; `BlackOutStart`, for
  -- instance, is a variable rather than a UFunction. `Construct` runs once the
  -- row exists, which is where the first append happens.
  ue.hook_when_loaded(("%s:Construct"):format(POPUP_PATH), nil, function(popup)
    trainsel.extend(popup:get())
  end)

  -- The arrows on the option rows are real UFunctions. Watching them is how the
  -- loader learns the selection moved without touching the options array.
  for _, fn in ipairs({ "NextOpt", "PrevOpt" }) do
    ue.hook_when_loaded(("%s:%s"):format(ROW_PATH, fn), nil, function(row)
      trainsel.on_option_changed(row:get())
    end)
  end

  -- The confirm. Both are real UFunctions compiled into the popup
  -- `UI_SessionStart_Pop` as packaged: the bound click of the start
  -- button, and SCENARIO_START, which it calls. Either one before the game
  -- reads the row is early enough; hooking both covers whichever fires first,
  -- and on_confirm ignores the second call.
  for _, fn in ipairs({
    "SCENARIO_START",
    "BndEvt__UI_SessionStart_Pop_UMG_BTN_ScenarioStart_K2Node_ComponentBoundEvent_2_OnButtonClicked__DelegateSignature",
  }) do
    ue.hook_when_loaded(("%s:%s"):format(POPUP_PATH, fn), function(popup)
      trainsel.on_confirm(popup:get())
    end, nil)
  end

  local existing = ue.first_of(POPUP_CLASS)
  if existing then
    ue.on_game_thread(function() trainsel.extend(existing) end)
  end

  -- The widget rebuilds its option lists every frame, so a single append after
  -- Construct lasts about one frame. Running after the game's own Tick is the
  -- only placement that holds.
  ue.hook_when_loaded(("%s:Tick"):format(POPUP_PATH), nil, function(popup)
    local w = popup:get()
    trainsel.extend(w)
    trainsel.note_selection(w)
  end)

  -- And a slow poll underneath, because no hook has proven to fire on every
  -- path that rewrites the row: the Tick hook above registered fine and never
  -- ran. Last on purpose -- if the timer is unavailable, everything above is
  -- already in place.
  trainsel.watch()
end

--- Remember which train the player has highlighted.
---
--- Read from the row every tick rather than from the arrow hooks, which never
--- reported a change in practice. Nothing is written back here: the index
--- stays where the player put it until the start button is pressed.
---
--- Once `on_confirm` has run it has moved the index onto a stock entry on
--- purpose, and the popup may tick once or twice more before the level loads;
--- reading the row then would look like the player switching back to a stock
--- train and wipe the choice. So after the confirm this is a no-op.
--- Show the mod's own details while it is the one highlighted.
---
--- The popup's `Series` text block is filled from the stock series the game
--- has in mind, so picking a custom entry still described the base train --
--- the name in the row said one thing and the detail line another.
---
--- The original text is kept and put back as soon as the selection moves to a
--- stock train, so nothing is permanently overwritten.
local function show_details(popup, mod)
  local label = ue.child(popup, "Series")
  if not ue.valid(label) then return end

  if state.series_text == nil then
    state.series_text = ue.text_to_string(ue.get(label, "Text")) or ""
  end

  local want
  if mod then
    local cars = #(((mod.train or {}).consist) or {})
    want = mod.display_name_en or mod.name or mod.id
    if cars > 0 then
      want = ("%s - %d car(s)"):format(want, cars)
    end
  else
    want = state.series_text
  end

  if state.series_shown ~= want then
    local text = ue.ftext(want)
    if text ~= nil then
      ue.call(label, "SetText", text)
      state.series_shown = want
    end
  end
end

function trainsel.note_selection(popup)
  if not ue.valid(popup) then return end
  if state.confirmed then
    -- Hold the base where it was put. If the game refills the row after the
    -- confirm, the index we wrote now points at whatever landed in that slot.
    if state.base_label then
      local row = ue.child(popup, TRAIN_ROW)
      if ue.valid(row) then
        local options = read_options(row, "SelectionOPTArray") or {}
        for i, label in ipairs(options) do
          if label == state.base_label then
            if ue.get(row, "OptSelectionIndex") ~= i - 1 then
              ue.set(row, "OptSelectionIndex", i - 1)
              log.debug("base train moved to index %d; put back", i - 1)
            end
            break
          end
        end
      end
    end
    return
  end
  local mod = trainsel.selected(popup)
  if mod then
    if state.pending_train ~= mod then
      log.info("custom train %q is selected", mod.name)
    end
    state.pending_train = mod
  elseif state.pending_train then
    log.info("selection moved back to a stock train")
    state.pending_train = nil
  end
  show_details(popup, mod)
end

--- Keep the custom entries in the list.
---
--- The game fills SelectionOPTArray itself when the popup opens, and it does so
--- after Construct has run -- a single append there is simply overwritten. So
--- the row is checked while the popup is on screen and the entries put back
--- whenever they have gone. `extend` is idempotent: it returns early when the
--- entries are already present, so this costs one array read per tick.
function trainsel.watch()
  if state.watching then return end
  if type(_G.LoopAsync) ~= "function" then
    log.warn("no LoopAsync in this build; the Train Set row cannot be kept extended")
    return
  end
  state.watching = true
  _G.LoopAsync(WATCH_MS, function()
    log.guard("train set watcher", function()
      local popup = ue.first_of(POPUP_CLASS)
      if popup then
        ue.on_game_thread(function()
          trainsel.extend(popup)
          -- The Tick hook that was meant to do this never fires (the log shows
          -- extend running exactly twice per popup, never per frame), so the
          -- selection is tracked from here as well.
          trainsel.note_selection(popup)
        end)
      end
    end)
    return false
  end)
  log.info("watching the Train Set row every %dms", WATCH_MS)
end

--- Called after an option row's arrow was used. Only the Train Set row matters.
function trainsel.on_option_changed(row)
  if not ue.valid(row) then return end
  local popup_key = state.row_owner[key_of(row)]
  if not popup_key then return end
  local popup = ue.first_of(POPUP_CLASS)
  if key_of(popup) ~= popup_key then return end
  local index = ue.get(row, "OptSelectionIndex")
  local stock_count = state.stock_counts[key_of(popup)]
  if type(index) ~= "number" or not stock_count then return end
  -- An arrow after a confirm means the player is choosing again (the popup was
  -- closed and reopened without being rebuilt), so tracking resumes.
  state.confirmed = false
  if index >= stock_count then
    log.debug("Train Set moved to index %d (past %d stock option(s))",
      index, stock_count)
  end
end

trainsel.POPUP_CLASS = POPUP_CLASS
trainsel.TRAIN_ROW = TRAIN_ROW
trainsel.car_count_from_label = car_count_from_label

return trainsel
