--- Switch the mod's interior lamps with the time of day.
---
--- The stock cars are lit inside by emissive material, not by a light, so the
--- loader adds real lamps -- and those had no reason to ever go out. They
--- burned through the middle of the day, which is the one time a train's
--- saloon lighting is not obvious.
---
--- There is nothing on the car to follow: the only light components a stock
--- car carries are the cab and the indicators, and they are switched by their
--- own logic. The sun is the honest signal, and it is readable: the level's
--- directional light points along its own forward vector, so the Z component
--- of that vector says how high the sun stands. Pointing steeply down is
--- midday; level or upwards is night.
---
--- Hysteresis matters here. A single threshold would flicker the whole train's
--- lighting on and off while the sun sits on it, so the lamps come on later
--- than they go off.

local ue = require("ue")
local log = require("log")

local daylight = {}

local state = {
  watching = false,
  lit = nil,          -- nil until the first decision, then true/false
}

--- How often to look. The sun moves slowly; this costs one property read.
--- Every 15 seconds. ue.all_of scans the whole object array, so even a
--- bounded sweep should not run every few seconds -- and the sun does not move
--- fast enough for it to matter.
local POLL_MS = 15000

--- Sun elevation, as the downward part of the light's own direction.
---  -1 = straight down (midday)   0 = on the horizon   +1 = straight up
local DUSK = -0.05      -- full brightness below this
local DAWN = -0.18      -- and daylight level above it, so the two do not chatter

--- What the lamps are set to, rather than whether they exist.
---
--- The first version switched visibility, which turned the saloon *and* the
--- cab completely dark in daylight -- and the cab is enclosed, so it is dark
--- at noon too. Dimming instead keeps the car readable, still shows a clear
--- difference between day and night, and leaves the cab alone entirely.
local NIGHT_INTENSITY = 900.0    -- what rebuild.lua sets
local DAY_INTENSITY = 260.0      -- enough to lift the interior, not to glow

--- Which of the loader's lamps this is, or nil if it is not one of ours.
---
--- Told apart by the values rebuild.lua sets on them: radius 700 marks a
--- loader lamp, and the source radius says which kind. A car's own stock
--- lights match neither and are left alone.
local function kind_of(lamp)
  local function num(v)
    if type(v) == "number" then return v end
    return tonumber(v) or 0
  end
  if math.abs(num(ue.get(lamp, "AttenuationRadius")) - 700.0) >= 0.5 then
    return nil
  end
  local r = num(ue.get(lamp, "SourceRadius"))
  if math.abs(r - 50.0) < 0.5 then return "saloon" end
  if math.abs(r - 40.0) < 0.5 then return "cab" end
  return nil
end

--- -1 .. +1, or nil when no directional light can be found.
local function sun_height()
  -- A level holds a handful of directional lights at most, so this sweep is
  -- bounded. It is still read defensively: one of them may be mid-teardown.
  local best, best_brightness = nil, -1.0
  for _, light in ipairs(ue.all_of("DirectionalLightComponent")) do
    if ue.valid(light) then
      local okb, raw = pcall(ue.get, light, "Intensity")
      local brightness = okb and (tonumber(raw) or 0.0) or 0.0
      -- The brightest one is the sun; a level may hold dimmer fill lights.
      if brightness > best_brightness then
        best, best_brightness = light, brightness
      end
    end
  end
  if not best then return nil end
  local okf, forward = pcall(ue.call, best, "GetForwardVector")
  if not okf or not forward then return nil end
  return tonumber(forward.Z) or nil
end

--- Switch the loader's lamps, looking only at the train actors.
---
--- Scoped on purpose, and this file learned it the hard way: the first version
--- swept every PointLightComponent in the level. In a city scenario that is
--- 27,000 of them, each read twice, some belonging to actors being torn down --
--- and it crashed the game within seconds of the train loading, with nothing
--- in the log because the loop had not reported anything yet.
---
--- rebuild.lua carries the same note above its own clear step, where the same
--- mistake was found and fixed once already. A component the loader created
--- belongs to a train, so the train actors are the only place worth looking.
--- The lamps are still told apart by the exact values set on them, so a car's
--- own stock lights are untouched.
--- `lit` true at night, false in daylight. Returns how many lamps were set.
local function apply(lit)
  local n = 0
  local want = lit and NIGHT_INTENSITY or DAY_INTENSITY
  local cls = ue.find_object("/Script/Engine.PointLightComponent")
  if not cls then return 0 end

  for _, actor in ipairs(ue.all_of("PyBP_Base_Train_C")) do
    if ue.valid(actor) then
      local parts = ue.call(actor, "K2_GetComponentsByClass", cls)
      for i = 1, (parts and #parts or 0) do
        local lamp = parts[i]
        if type(lamp) == "userdata" and type(lamp.get) == "function" then
          local ok, inner = pcall(function() return lamp:get() end)
          if ok then lamp = inner end
        end
        local kind = ue.valid(lamp) and kind_of(lamp) or nil
        -- The cab keeps its lamp at full brightness whatever the sun is
        -- doing. A driving position that goes dark in the middle of the day is
        -- not realism, it is a fault -- and the cab lamp was asked for
        -- specifically.
        if kind == "saloon" then
          pcall(ue.set, lamp, "Intensity", want)
          pcall(ue.call, lamp, "SetVisibility", true, false)
          n = n + 1
        elseif kind == "cab" then
          pcall(ue.set, lamp, "Intensity", NIGHT_INTENSITY)
          pcall(ue.call, lamp, "SetVisibility", true, false)
        end
      end
    end
  end
  return n
end

--- Start watching. Safe to call repeatedly; it only ever starts one watcher.
function daylight.watch()
  if state.watching then return end
  if type(_G.LoopAsync) ~= "function" then
    log.debug("no LoopAsync; the interior lamps will stay on")
    return
  end
  state.watching = true
  _G.LoopAsync(POLL_MS, function()
    log.guard("daylight watcher", function()
      ue.on_game_thread(function()
        local height = sun_height()
        if height == nil then return end

        local lit = state.lit
        if lit == nil then
          lit = height > DUSK
        elseif lit and height < DAWN then
          lit = false
        elseif not lit and height > DUSK then
          lit = true
        end

        if lit ~= state.lit then
          state.lit = lit
          local n = apply(lit)
          if n > 0 then
            log.info("saloon lamps %s (sun height %.2f, %d lamp(s)); cab stays lit",
              lit and "full" or "dimmed for daylight", height, n)
          end
        end
      end)
    end)
    return false
  end)
  log.debug("watching the sun every %dms for the interior lamps", POLL_MS)
end

--- Forget the decision, so a new scenario is judged fresh.
function daylight.reset()
  state.lit = nil
end

return daylight
