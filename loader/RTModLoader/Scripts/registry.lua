--- The loader's own catalogue of what mods contributed.
---
--- Kept free of any UE4SS call so it can be tested outside the game, and so
--- there is one place that answers "is this thing mine or the game's?".
---
--- Why a separate registry at all: routes and train series are UserDefinedEnums
--- compiled into the game's Blueprint bytecode (see docs/GAME_INTERNALS.md 4),
--- so a mod cannot become a new enum value that the stock switch nodes
--- understand. Custom entries therefore live here, and the loader drives them
--- itself while handing the stock code paths a compatible placeholder value.

local registry = {}

--- Every scenario row the loader adds is prefixed, so a custom row can never
--- collide with or shadow one of the game's 42 stock rows. Nothing is replaced.
local ROW_PREFIX = "RTM_"

local Registry = {}
Registry.__index = Registry

function registry.new()
  return setmetatable({
    _trains = {},
    _train_order = {},
    _routes = {},
    _scripts = {},
    _route_order = {},
    _scenarios = {},
    _rows = {},
    _problems = {},
  }, Registry)
end

function registry.row_prefix()
  return ROW_PREFIX
end

local function sanitise(text)
  -- FName-safe: letters, digits and underscore only.
  return (tostring(text or ""):gsub("[^%w_]", "_"))
end

--- Row name for a custom scenario: prefix, mod id, service number.
function registry.row_name(mod_id, service, ordinal)
  local base = ("%s%s_%s"):format(ROW_PREFIX, sanitise(mod_id), sanitise(service))
  if ordinal and ordinal > 1 then
    base = ("%s_%d"):format(base, ordinal)
  end
  return base
end

function Registry:problems()
  return self._problems
end

function Registry:_reject(reason)
  self._problems[#self._problems + 1] = reason
  return false
end

local function valid_mod(self, mod)
  if type(mod) ~= "table" then return self:_reject("mod is not a table") end
  if type(mod.id) ~= "string" or mod.id == "" then
    return self:_reject("mod has no id")
  end
  if type(mod.name) ~= "string" or mod.name == "" then
    return self:_reject(("mod %s has no name"):format(mod.id))
  end
  if mod.profile ~= "runtime" and mod.profile ~= "cooked" then
    return self:_reject(("mod %s has an unknown profile %q")
      :format(mod.id, tostring(mod.profile)))
  end
  return true
end

-- --- script mods -----------------------------------------------------------

--- A mod that runs code rather than adding a vehicle. Kept in load order: a
--- later one may depend on what an earlier one changed.
function Registry:add_script(mod)
  self._scripts[#self._scripts + 1] = mod
  return true
end

function Registry:scripts()
  return self._scripts
end

-- --- trains ----------------------------------------------------------------

function Registry:add_train(mod)
  if not valid_mod(self, mod) then return false end
  if self._trains[mod.id] then
    return self:_reject(("two mods both claim the train id %q; keeping the first")
      :format(mod.id))
  end
  self._trains[mod.id] = mod
  self._train_order[#self._train_order + 1] = mod.id
  return true
end

function Registry:train(id)
  return self._trains[id]
end

function Registry:trains()
  local out = {}
  for i, id in ipairs(self._train_order) do
    out[i] = self._trains[id]
  end
  return out
end

-- --- routes and their scenarios -------------------------------------------

function Registry:add_route(mod)
  if not valid_mod(self, mod) then return false end
  if self._routes[mod.id] then
    return self:_reject(("two mods both claim the route id %q; keeping the first")
      :format(mod.id))
  end
  self._routes[mod.id] = mod
  self._route_order[#self._route_order + 1] = mod.id

  local scenarios = (mod.route or {}).scenarios or {}
  local seen = {}
  for _, scenario in ipairs(scenarios) do
    local service = scenario.service or scenario.name or "service"
    seen[service] = (seen[service] or 0) + 1
    local row = registry.row_name(mod.id, service, seen[service])
    local entry = {
      row = row,
      mod_id = mod.id,
      route_name = mod.name,
      scenario = scenario,
    }
    self._scenarios[#self._scenarios + 1] = entry
    self._rows[row] = entry
  end
  return true
end

function Registry:route(id)
  return self._routes[id]
end

function Registry:routes()
  local out = {}
  for i, id in ipairs(self._route_order) do
    out[i] = self._routes[id]
  end
  return out
end

function Registry:scenarios()
  return self._scenarios
end

function Registry:scenario_row_names()
  local out = {}
  for i, entry in ipairs(self._scenarios) do
    out[i] = entry.row
  end
  return out
end

function Registry:scenarios_for_route(mod_id)
  local out = {}
  for _, entry in ipairs(self._scenarios) do
    if entry.mod_id == mod_id then
      out[#out + 1] = entry
    end
  end
  return out
end

--- True only for rows this loader created, so stock content is never touched.
function Registry:is_custom_row(row)
  return self._rows[row] ~= nil
end

function Registry:row(row)
  return self._rows[row]
end

function Registry:summary()
  return ("%d train(s), %d route(s), %d scenario row(s)")
    :format(#self._train_order, #self._route_order, #self._scenarios)
end

return registry
