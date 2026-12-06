--- Puts custom routes into the scenario selector.
---
--- Where they appear, and why there:
---
--- `UI_SessionSelector` holds five fixed route buttons, `UMG_Sen1`..`UMG_Sen5`,
--- inside a panel called `RouteBox`, and decides each one's lock state from
--- `IsScenarioLocked`/`LockRoutes` and the row field `PublicRelease_90_...`
--- (docs/GAME_INTERNALS.md 5). `RouteBox` is a PanelWidget and `AddChild` is
--- available in this build, so custom routes are appended *after* the stock
--- children -- which puts them behind the locked entries, and leaves every
--- stock widget untouched.
---
--- What this deliberately does not do: write rows into `_DATA_SCENARIO`.
--- `UDataTable::AddRow` is not Blueprint-callable, so reaching into the row map
--- from Lua would mean poking raw memory. Instead the loader owns its own
--- scenario list and fills the service entries itself when one of its route
--- buttons is picked. The game's 42 stock rows are never read for a custom
--- route and never modified.

local log = require("log")
local ue = require("ue")

local routes = {}

local SELECTOR_CLASS = "UI_SessionSelector_C"
local ROUTE_BOX = "RouteBox"
local STOCK_BUTTONS = { "UMG_Sen1", "UMG_Sen2", "UMG_Sen3", "UMG_Sen4", "UMG_Sen5" }
local WIDGET_LIBRARY = "/Script/UMG.Default__WidgetBlueprintLibrary"

-- Widgets this loader added, per selector instance, so a re-open does not
-- stack duplicates.
local injected = setmetatable({}, { __mode = "k" })

local state = {
  registry = nil,
  -- The custom scenario the player picked, handed to the gameplay side.
  pending = nil,
}

function routes.bind(reg)
  state.registry = reg
end

function routes.pending()
  return state.pending
end

function routes.clear_pending()
  state.pending = nil
end

--- The template for a custom button: whichever stock route button exists, so
--- the new entries inherit the game's own styling rather than inventing any.
local function button_template(selector)
  for _, name in ipairs(STOCK_BUTTONS) do
    local widget = ue.child(selector, name)
    if ue.valid(widget) then
      local ok, class = pcall(function() return widget:GetClass() end)
      if ok and class then return widget, class end
    end
  end
  return nil, nil
end

local function create_widget(class, selector)
  local library = ue.find_object(WIDGET_LIBRARY)
  if library then
    local widget = ue.call(library, "Create", selector, class, nil)
    if ue.valid(widget) then return widget end
  end
  if ue.capabilities().StaticConstructObject then
    local widget = _G.StaticConstructObject(class, selector)
    if ue.valid(widget) then return widget end
  end
  return nil
end

local function set_label(widget, text)
  -- The stock buttons expose their caption under one of these; try each rather
  -- than hardcode, since only the widget itself knows.
  for _, field in ipairs({ "ButtonText", "Text", "Label", "TextBlock", "Caption" }) do
    local target = ue.get(widget, field)
    if target ~= nil then
      if ue.set(widget, field, text) then return true end
      if ue.valid(target) and ue.call(target, "SetText", text) ~= nil then
        return true
      end
    end
  end
  return false
end

--- Append one button per custom route to `RouteBox`.
function routes.inject_selector(selector)
  if not ue.valid(selector) then return end
  if injected[selector] then return end
  local reg = state.registry
  if not reg then return end

  local custom = reg:routes()
  if #custom == 0 then
    log.debug("no custom routes to add to the selector")
    injected[selector] = {}
    return
  end

  local box = ue.child(selector, ROUTE_BOX)
  if not ue.valid(box) then
    log.warn("the selector has no %s panel; custom routes cannot be shown here",
      ROUTE_BOX)
    return
  end

  local _template, class = button_template(selector)
  if not class then
    log.warn("no stock route button to copy styling from; skipping UI injection")
    return
  end

  local added = {}
  for index, mod in ipairs(custom) do
    local widget = create_widget(class, selector)
    if not ue.valid(widget) then
      log.error("could not create a route button for %s", mod.id)
    else
      -- AddChild appends, so these land after UMG_Sen1..5 - behind the locked
      -- entries, which is where they belong.
      local slot, err = ue.call(box, "AddChild", widget)
      if err then
        log.error("AddChild failed for %s: %s", mod.id, tostring(err))
      else
        if not set_label(widget, mod.name) then
          log.debug("could not set the caption for %s; the button shows its default",
            mod.id)
        end
        -- Carry the owning mod on the widget so the click handler knows which
        -- route was picked without maintaining a parallel index.
        ue.set(widget, "RTM_RouteId", mod.id)
        added[#added + 1] = { widget = widget, mod_id = mod.id, slot = slot }
        log.info("added route button %d for %q", index, mod.name)
      end
    end
  end

  injected[selector] = added
  log.info("selector extended with %d custom route(s)", #added)
end

--- The services the selector should list for a custom route.
--- Shaped like the stock schedule entries so the same UI can show them.
function routes.services_for(mod_id)
  local reg = state.registry
  if not reg then return {} end
  local out = {}
  for _, entry in ipairs(reg:scenarios_for_route(mod_id)) do
    local scenario = entry.scenario or {}
    out[#out + 1] = {
      id = entry.row,
      service = scenario.service or entry.row,
      start_station = scenario.start_station,
      end_station = scenario.end_station,
      depart = scenario.depart,
      length_km = scenario.length_km,
      -- Custom scenarios are never locked: a mod the player installed is
      -- content they already have.
      public_release = true,
      train_allowed = scenario.train_allowed,
    }
  end
  return out
end

--- Remember which custom scenario was chosen and hand the game instance
--- something consistent, so stock code that reads SCENARIO_NUM still works.
function routes.select_scenario(row)
  local reg = state.registry
  if not reg or not reg:is_custom_row(row) then
    -- A stock scenario: forget any custom pick so the game runs its own path.
    state.pending = nil
    return false
  end
  state.pending = reg:row(row)
  log.info("custom scenario selected: %s (%s)", row, state.pending.route_name)

  local gi = ue.game_instance()
  if ue.valid(gi) then
    -- The compatibility placeholder: a stock value keeps the game's enum
    -- switches on a defined branch while the loader drives the real content.
    local scenario = state.pending.scenario or {}
    if scenario.compat_scenario_num ~= nil then
      ue.set(gi, "SCENARIO_NUM", scenario.compat_scenario_num)
    end
    if scenario.compat_train_series ~= nil then
      ue.set(gi, "TRAIN_Series", scenario.compat_train_series)
    end
  end
  return true
end

--- Watch for the selector being opened. Menu widgets do not exist until the
--- player navigates there, so this cannot be done once at startup.
function routes.install_hooks()
  local ok = ue.on_new_object("/Game/AssetUI/HUD_Menu/UI_SessionSelector."
    .. "UI_SessionSelector_C", function(widget)
      ue.on_game_thread(function() routes.inject_selector(widget) end)
    end)
  if not ok then
    log.warn("cannot watch for the selector; custom routes will not be listed")
  end

  -- If the selector is already open (loader reloaded mid-session), extend it now.
  local existing = ue.first_of(SELECTOR_CLASS)
  if existing then
    ue.on_game_thread(function() routes.inject_selector(existing) end)
  end
  return ok
end

routes.SELECTOR_CLASS = SELECTOR_CLASS
routes.STOCK_BUTTONS = STOCK_BUTTONS

return routes
