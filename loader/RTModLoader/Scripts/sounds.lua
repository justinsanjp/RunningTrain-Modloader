--- Custom engine sound for a mod train, played straight from .wav files.
---
--- Why this route
--- --------------
--- Unreal has no runtime audio import: textures come in through
--- `ImportFileAsTexture2D`, and there is no equivalent for sound. Turning a
--- .wav into a SoundWave is editor work, and cooking a .pak needs a matching
--- UE 5.7 install.
---
--- The Media Framework gets around that, and this build ships it -- MediaPlayer,
--- FileMediaSource, MediaSoundComponent and the WmfMedia backend are all in
--- RunningTrain-Win64-Shipping.exe. A FileMediaSource reads a file from disk at
--- runtime, and its functions are Blueprint-callable, so Lua can drive them.
--- Windows Media Foundation decodes plain PCM .wav without help.
---
--- How it sounds right
--- -------------------
--- Four loops cover the speed range and are crossfaded by volume rather than
--- switched, so there is no click at a boundary. The speed is measured from how
--- far the car actually moved between polls instead of read from a property:
--- the property name differs per build, a wrong guess is silent, and the
--- distance is right by construction.
---
--- Everything is wrapped in pcall and logged before it runs. Constructing
--- objects from Lua is the operation that has taken this game down before, and
--- the last line in the log is what names the call that did it.

local ue = require("ue")
local log = require("log")
local config = require("config")

local sounds = {}

local state = {
  players = {},        -- one entry per loop: media player, sound component, band
  watching = false,
  mod = nil,
  rebuilds = 0,
  volume = 1.0,
  last_pos = nil,
  last_time = nil,
  speed_kmh = 0.0,
}

local POLL_MS = 120

--- Build one playing-but-silent loop.
---
--- Each loop gets its own player and its own sound component: crossfading means
--- all of them run at once and only their volumes differ, so they cannot share.
local function make_loop(actor, file, band)
  local ply_cls = ue.find_object("/Script/MediaAssets.MediaPlayer")
  local snd_cls = ue.find_object("/Script/MediaAssets.MediaSoundComponent")
  if not (ply_cls and snd_cls) then
    log.warn("the Media Framework classes are not loaded; no custom sound")
    return nil
  end

  log.debug("sound: constructing a player for %s", file)
  local ok, player = pcall(_G.StaticConstructObject, ply_cls, actor)
  if not ok or not ue.valid(player) then
    log.warn("sound: could not construct MediaPlayer (%s)", tostring(player))
    return nil
  end

  log.debug("sound: adding the sound component")
  -- Attached by hand, which is the whole difference between a loop that plays
  -- and one that disappears. Created with bManualAttachment = false the
  -- component came out with AttachParent = <invalid>: part of no hierarchy,
  -- referenced by nothing, and collected on the next pass -- the loops died
  -- exactly 61 seconds apart, which is Unreal's default collection interval.
  local comp = ue.call(actor, "AddComponentByClass", snd_cls, true,
    { Rotation = { X = 0.0, Y = 0.0, Z = 0.0, W = 1.0 },
      Translation = { X = 0.0, Y = 0.0, Z = 120.0 },
      Scale3D = { X = 1.0, Y = 1.0, Z = 1.0 } }, false)
  if not ue.valid(comp) then
    log.warn("sound: could not add a MediaSoundComponent")
    return nil
  end
  -- The socket name is built and checked before the call. A bare Lua string
  -- or a nil on an FName parameter does not raise -- it faults inside the
  -- engine and takes the process with it, which is the single most expensive
  -- mistake made in this project. If the name cannot be built, the component
  -- is left unattached: it will be collected within the minute and the mixer
  -- will put it back, which is a stutter rather than a crash.
  local root = ue.get(actor, "RootComponent")
  local none = ue.fname("None")
  if ue.valid(root) and none ~= nil then
    local ok = pcall(ue.call, comp, "K2_AttachToComponent",
      root, none, 0, 0, 0, false)
    if not ok then
      log.warn("sound: could not attach the sound component; it will be "
        .. "rebuilt when the collector takes it")
    end
  elseif none == nil then
    log.warn("sound: no FName available; leaving the sound component loose")
  end
  -- The component holds the player in a real property, which is what keeps it
  -- alive. An earlier version also built a FileMediaSource; nothing referenced
  -- that one, the collector took it, and the sound stopped after a few
  -- seconds. OpenUrl needs no source object at all.
  ue.call(comp, "SetMediaPlayer", player)
  ue.call(comp, "SetVolumeMultiplier", 0.0)

  -- Hold the voice.
  --
  -- The engine has a limited number of concurrent voices and steals the
  -- quietest or lowest-priority one when it runs out. A door chime was enough
  -- to cut the running sound, which is exactly backwards: a loop that is meant
  -- to play for the whole journey must outrank a one-shot.
  --
  -- bIsUISound was tried here as well and is deliberately not set: it takes
  -- the component out of the world mix, which is the opposite of what a sound
  -- coming from the train should do.
  ue.set(comp, "Priority", 100.0)
  ue.set(comp, "bAlwaysPlay", true)
  ue.set(comp, "bIgnoreForFlushing", true)

  -- The scheme is not optional. Measured against the running game: a bare
  -- path and a backslash path are both refused, "file://" is accepted. The
  -- backend is WmfMedia, which reads plain PCM .wav.
  local url = "file://" .. file:gsub("\\", "/")
  log.debug("sound: opening %s", url)
  if ue.call(player, "OpenUrl", url) ~= true then
    log.warn("sound: the player refused %s", url)
    return nil
  end

  -- Opening is asynchronous: the player reports IsPreparing now and becomes
  -- ready a few frames later. Playback is started from the poll, once it is.
  return { player = player, comp = comp, band = band, file = file, started = false }
end


--- How loudly each loop should play at this speed.
---
--- A plain crossfade between the two neighbouring bands: below the first band
--- only the first loop sounds, above the last only the last, and in between
--- the pair either side share the volume. The previous version compared each
--- loop against both its neighbours separately and could leave a gap between
--- bands where everything was half quiet -- which is what "does not match the
--- speed" sounded like.
local function mix_for(speed)
  local gains = {}
  local n = #state.players
  for i = 1, n do gains[i] = 0.0 end
  if n == 0 then return gains end

  if speed <= state.players[1].band or n == 1 then
    gains[1] = 1.0
    return gains
  end
  if speed >= state.players[n].band then
    gains[n] = 1.0
    return gains
  end

  for i = 1, n - 1 do
    local lo, hi = state.players[i].band, state.players[i + 1].band
    if speed >= lo and speed <= hi then
      local t = (hi > lo) and ((speed - lo) / (hi - lo)) or 0.0
      gains[i] = 1.0 - t
      gains[i + 1] = t
      break
    end
  end
  return gains
end

local function poll(actor)
  if not ue.valid(actor) then return end
  local p = ue.call(actor, "K2_GetActorLocation")
  if not p then return end
  local now = os.clock()
  local x, y, z = p.X or 0, p.Y or 0, p.Z or 0
  if state.last_pos and state.last_time then
    local dt = now - state.last_time
    if dt > 0.01 then
      local dx = x - state.last_pos[1]
      local dy = y - state.last_pos[2]
      local dz = z - state.last_pos[3]
      -- cm per second -> km/h
      local cms = math.sqrt(dx * dx + dy * dy + dz * dz) / dt
      local kmh = cms * 0.036
      -- A little smoothing, or the mix jitters on every frame hitch.
      state.speed_kmh = state.speed_kmh * 0.7 + kmh * 0.3
    end
  end
  state.last_pos, state.last_time = { x, y, z }, now

  -- Put the loops back when the game takes them away.
  --
  -- Switching to the on-foot camera destroys them: the count goes from four to
  -- none, and the train falls silent for the rest of the session. Rather than
  -- chase why the engine tears down components it did not create, the mixer
  -- notices and builds them again -- it already runs several times a second,
  -- so the gap is short enough not to be heard as more than a stutter.
  --
  -- Capped, because a loop that cannot be created would otherwise be retried
  -- forever at the poll rate.
  local lost = 0
  for _, entry in ipairs(state.players) do
    if not ue.valid(entry.comp) or not ue.valid(entry.player) then
      lost = lost + 1
    end
  end
  if lost > 0 then
    -- No attempts at all, by default.
    --
    -- The rebuild *is* the crash. Measured 2026-10-31: the log ends inside
    -- this branch, having just closed four media sessions and opened four new
    -- ones on the same files in the same frame --
    --
    --     sound: 4 loop(s) were destroyed; putting them back (attempt 2)
    --     ... all four constructed, opened, "is playing"
    --     <log ends>
    --
    -- Earlier this looked like a slow leak, because with ten attempts allowed
    -- the game survived five to ten minutes. Lowering the cap to two did not
    -- make it safer, it made it fail sooner: two minutes. That is what
    -- identified the rebuild itself rather than any accumulation.
    --
    -- So the default is to go quiet instead. A train that loses its engine
    -- note after a camera change is a defect; a train that takes the game down
    -- is a worse one, and the first is recoverable by restarting the scenario.
    --
    -- Set `sound_rebuild = true` in rtmodloader.cfg to allow attempts again,
    -- for working on the underlying problem: the components not surviving in
    -- the first place.
    local allowed = config.get("sound_rebuild") == true and 2 or 0
    if state.rebuilds >= allowed then
      if not state.reported_loss then
        state.reported_loss = true
        if allowed == 0 then
          log.warn("sound: the loops were destroyed (a camera change does "
            .. "this). Staying quiet: rebuilding them is what crashes the "
            .. "game. Restart the scenario to get the sound back.")
        else
          log.warn("sound: the loops keep being destroyed; giving up for this "
            .. "scenario after %d attempt(s)", state.rebuilds)
        end
      end
      return
    end
    state.rebuilds = state.rebuilds + 1
    log.info("sound: %d loop(s) were destroyed; putting them back (attempt %d)",
      lost, state.rebuilds)
    local mod, car = state.mod, nil
    local driver = ue.first_of("PyBP_Base_Unten_Actor_C")
    if driver then
      car = ue.call(driver, "GetAttachParentActor")
      if type(car) == "userdata" and type(car.get) == "function" then
        local okc, inner = pcall(function() return car:get() end)
        if okc then car = inner end
      end
    end
    sounds.stop()
    if mod and ue.valid(car) then sounds.start(mod, car) end
    return
  end

  local gains = mix_for(state.speed_kmh)
  for i, entry in ipairs(state.players) do
    if ue.valid(entry.player) and not entry.started then
      -- Ready at last: looping and the rate both have to be set after the
      -- media is open, not before. Setting them earlier is accepted and then
      -- quietly forgotten -- the loops played once and stopped.
      if ue.call(entry.player, "IsReady") == true then
        ue.call(entry.player, "SetLooping", true)
        ue.call(entry.player, "Play")
        ue.call(entry.player, "SetRate", 1.0)
        entry.started = true
        log.info("sound: %s is playing", entry.file:gsub(".*/", ""))
      end
    end
    if ue.valid(entry.comp) then
      -- The gains only decide the blend; how loud the train is overall is the
      -- mod's business, because a pack recorded quietly needs more than one.
      ue.call(entry.comp, "SetVolumeMultiplier", gains[i] * state.volume)
    end
  end
end

--- The stock sounds a mod's own engine loops replace.
---
--- Running noise only. Doors, whistle, ATS and the brake stay: they are
--- per-event sounds the pack does not cover, and silencing them would leave
--- the train feeling dead rather than re-voiced.
local REPLACED = {
  "engine", "run_sound", "notchi", "motor", "vvvf", "inverter", "compressor",
}

local function silence_stock_engine(actor)
  local comps = ue.call(actor, "K2_GetComponentsByClass",
    ue.find_object("/Script/Engine.AudioComponent"))
  local hushed = 0
  for i = 1, (comps and #comps or 0) do
    local c = comps[i]
    if type(c) == "userdata" and type(c.get) == "function" then
      local ok, inner = pcall(function() return c:get() end)
      if ok then c = inner end
    end
    if ue.valid(c) then
      local name = ue.full_name(c):gsub(".*%.", ""):lower()
      for _, word in ipairs(REPLACED) do
        if name:find(word, 1, true) then
          -- Silenced, not stopped: the game restarts its own sounds when it
          -- feels like it, and it would fight a Stop every time.
          pcall(ue.call, c, "SetVolumeMultiplier", 0.0)
          pcall(ue.set, c, "VolumeMultiplier", 0.0)
          hushed = hushed + 1
          break
        end
      end
    end
  end
  return hushed
end

--- Start the engine loops for `mod` on the car the player is in.
function sounds.start(mod, actor)
  -- Guarded on the loops, not on the watcher. `watching` stays true for the
  -- life of the session because LoopAsync cannot be cancelled, so testing it
  -- here meant the first scenario got sound and every later one got silence --
  -- including the stock engine, which is silenced further down in this same
  -- function.
  if #state.players > 0 then return true end
  local spec = ((mod.train or {}).sounds) or {}
  local loops = spec.loops or {}
  if #loops == 0 then
    log.debug("%s ships no engine loops", mod.id)
    return false
  end
  if not ue.valid(actor) then return false end

  for _, l in ipairs(loops) do
    local file = mod.root .. "/" .. l.file
    local entry = make_loop(actor, file, tonumber(l.upto_kmh) or 0)
    if entry then
      state.players[#state.players + 1] = entry
      log.info("sound: %s up to %d km/h", l.file, entry.band)
    end
  end
  if #state.players == 0 then return false end
  state.mod = mod
  state.volume = tonumber(spec.volume) or 2.5

  -- Only once the mod's own loops are in place, so a failure above leaves the
  -- train with the sound it came with rather than with none.
  local hushed = 0
  for _, t in ipairs(ue.all_of("PyBP_Base_Train_C")) do
    if ue.valid(t) then
      local ok, n = pcall(silence_stock_engine, t)
      if ok then hushed = hushed + n end
    end
  end
  if hushed > 0 then
    log.info("sound: %d stock running-noise component(s) silenced", hushed)
  end
  table.sort(state.players, function(a, b) return a.band < b.band end)

  if type(_G.LoopAsync) == "function" then
    state.watching = true
    _G.LoopAsync(POLL_MS, function()
      log.guard("sound mixer", function()
        ue.on_game_thread(function() poll(actor) end)
      end)
      return false
    end)
    log.info("sound: %d loop(s) mixing by speed every %dms", #state.players, POLL_MS)
  else
    log.warn("no LoopAsync; the loops will play but not follow the speed")
  end
  return true
end

--- Stop and forget everything, for a level change.
function sounds.stop()
  -- Close every player, whether or not its component survived.
  --
  -- This used to close a player only when its component was still valid --
  -- and the rebuild path calls stop() precisely when the components have been
  -- destroyed, so it closed nothing. Each rebuild then left four MediaPlayers
  -- holding an open Windows Media session on a .wav file, four more every
  -- minute, until the game fell over after five or ten. The other trains have
  -- no sound and never crashed, which is what pointed here.
  local closed = 0
  for _, entry in ipairs(state.players) do
    if ue.valid(entry.player) then
      pcall(ue.call, entry.player, "Close")
      closed = closed + 1
    end
    if ue.valid(entry.comp) then
      pcall(ue.call, entry.comp, "K2_DestroyComponent", entry.comp)
    end
  end
  if closed > 0 then
    log.debug("sound: closed %d player(s); %d still alive in the world",
      closed, #ue.all_of("MediaPlayer"))
  end
  state.players = {}
  -- `rebuilds` is deliberately not reset here: stop() is part of the rebuild
  -- path, and resetting it would turn the cap into no cap at all.
  state.reported_loss = false
  state.last_pos, state.last_time = nil, nil
  state.speed_kmh = 0.0
  -- `watching` deliberately stays true: LoopAsync cannot be cancelled, and the
  -- poll is harmless with nothing to mix.
end

--- A new scenario is a clean slate for the retry cap.
function sounds.reset()
  state.rebuilds = 0
  state.reported_loss = false
end

function sounds.speed() return state.speed_kmh end

--- Set the loudness while the game runs, for tuning by ear.
---
--- The manifest value is the one that ships; this is for finding it. Levels
--- were being judged against playback that broke every 61 seconds, so a value
--- tuned before that was fixed is worth nothing -- and testing a new one
--- should not cost a restart each time.
---
--- The poll multiplies the crossfade gain by this on every pass, so a change
--- is audible within about a tenth of a second.
function sounds.set_volume(v)
  local n = tonumber(v)
  if not n or n < 0.0 or n > 10.0 then
    log.warn("sound volume %s refused; give a number between 0 and 10",
      tostring(v))
    return nil
  end
  state.volume = n
  log.info("sound volume now %.2f (put it in the mod's rtmod.json to keep it)", n)
  return n
end

--- What it is at the moment.
function sounds.volume() return state.volume end

return sounds
