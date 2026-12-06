--- Puts a mod's cars onto the consist the player is in.
---
--- This is the procedure that was worked out step by step against the running
--- game, moved here unchanged so a scenario start does it by itself. Each
--- decision below was settled by measurement, and the reasoning is kept with
--- the code because every one of them was wrong at least once first.
---
--- The game's own `PyBP_Base_Train` keeps doing the work -- driving physics,
--- ATS, brakes, and the door timeline. The mod only adds geometry as child
--- components and hides the stock meshes on the spawned instance. No class
--- default is touched, so the stock trains still load exactly as before.

local ue = require("ue")
local log = require("log")
local rtmesh = require("rtmesh")
local json = require("json")

-- The procedure was worked out with these as bare names and is kept verbatim,
-- so the same aliases are made here. They are the same functions.
local find = ue.find_object
local first = ue.first_of
local all = ue.all_of
local get = ue.get
local call = ue.call

--- Where the game put a camera before the loader moved it.
---
--- Keyed by the component's full name and kept for the session, so a second
--- rebuild computes from the original rather than from its own last answer --
--- otherwise each pass would push the camera further forward.
local CAMERA_HOME = {}

local rebuild = {}

--- Apply `mod_dir`'s cars to the consist the player is currently in.
--- Returns the number of cars rebuilt, or nil plus a reason.
function rebuild.run(mod_dir)
  local report = {}
  local function out(...)
    local parts = {}
    for i = 1, select("#", ...) do
      parts[#parts + 1] = tostring((select(i, ...)))
    end
    local line = table.concat(parts, "	")
    report[#report + 1] = line
    log.info("%s", line)
  end

  -- The structure the train actually needs.
  --
  -- Three things changed once FName objects could be built properly:
  --
  --  * Door leaves get their own components, attached to the stock movers
  --    (BaseDoorLL/LR/RL/RR). The game's own open/close timeline then carries
  --    them -- no per-frame work and no door code here at all.
  --  * The rear cab car is turned round. The game rotates that actor by -180 and
  --    its root by another -180, which cancels out, so geometry on the root ends
  --    up facing the same way as the front car. The mod geometry is given the
  --    180 back.
  --  * Windows use the car's interior glass material, which is plain
  --    double-sided glass. The exterior one refracts, and with mod geometry
  --    behind it that came out as noise.


  local MOD = mod_dir
  local PARENT = "/Game/Assets/Blueprints/BP_Main_Train_115/Mats_Texture/M_115Body.M_115Body"
  -- Measured, not guessed: the mod meshes carry their own Z range, and the stock
  -- car's root (Base_CHASIS) sits at rail level -- the stock body runs from +51
  -- to +413 above it. Lifting a car by its own lowest point puts its wheels on
  -- the rail. The 150 used until now was eyeballed and left the car 31 cm high,
  -- which is what pushed the windows and doors out of their frames.
  -- All three cars share the same running gear and their roofs sit at the same
  -- height, so they share one lift. 91.5 is where the wheels are: the cab cars
  -- reach lower still, but that is the obstacle deflector below the axles, and
  -- taking the absolute minimum set those two cars 27 cm too high.
  -- Everything about the cars comes out of the mod's own manifest, which the
  -- editor writes: which cars exist, what meshes they carry, and how far each
  -- has to be lifted. Nothing here is specific to one train any more, so a
  -- mod built in the editor works without touching this file.
  local manifest = {}
  do
    local fh = io.open(MOD .. "/rtmod.json", "r")
    if fh then
      local text = fh:read("*a")
      fh:close()
      local ok, parsed = pcall(json.decode, text)
      if ok and type(parsed) == "table" then manifest = parsed end
    end
  end
  local mcars = ((manifest.train or {}).cars) or {}

  -- How far to move the driving camera along the car, in centimetres, positive
  -- towards the cab. The game places it for the stock train it spawned, and a
  -- mod's cab is rarely in the same place -- the 883's nose is long and its
  -- driver sits well back. One number per mod, because no measurement of the
  -- model tells you where its driver is meant to sit.
  -- tonumber, not the num() helper: that one is a local defined further down,
  -- and calling it from up here is a nil call that takes the whole rebuild
  -- with it before a single car is touched.
  --- How far to trim the lamp positions the manifest measured, in centimetres.
--- LAMP_SHIFT is along the car, negative towards the rear; LAMP_RISE is
--- height. Read with tonumber rather than the file's num() helper, which is
--- defined much further down -- calling it up here is a nil call, and that
--- mistake has already cost one fatal error in this file.
local LAMP_SHIFT = tonumber((manifest.train or {}).lamp_shift_cm) or 0.0
local LAMP_RISE = tonumber((manifest.train or {}).lamp_rise_cm) or 0.0

local CAB_SHIFT = tonumber(((manifest.train or {}).cab_camera_shift_cm)) or 0.0
  -- And the height. Positive raises the driver's eye, negative lowers it.
  local CAB_RISE = tonumber(((manifest.train or {}).cab_camera_rise_cm)) or 0.0

  local CARS, LIFT_BY_CAR, MESHES_BY_CAR, CAB_BIAS = {}, {}, {}, {}
  for _, car in ipairs(mcars) do
    local id = car.id
    if id then
      CARS[#CARS + 1] = id

      -- The lift puts the car's wheels on the rail. The absolute lowest point
      -- is not it: on a cab car that is the obstacle deflector, which hangs
      -- below the axles and set those cars 27 cm too high. The running gear is
      -- shared across a train, so the shallowest car in the set is the one
      -- that measures it honestly.
      local bmin = ((car.bounds or {}).min) or {}
      local bmax = ((car.bounds or {}).max) or {}
      local min_z = bmin[3]
      if type(min_z) == "number" then LIFT_BY_CAR[id] = -min_z end

      -- Which end of this car the cab is on, if any.
      --
      -- A cab car's body is not symmetric about its own centre: the cab end
      -- carries the hood and the lights and reaches about 20 cm further than
      -- the plain end, so the sign of (min_x + max_x) names the end. A middle
      -- car comes out at zero. Measured from the model rather than taken from
      -- the manifest's order, which is the order the cars happened to be built
      -- in -- for this mod cab_front, passenger, cab_rear, the reverse of what
      -- the ends need, and reading it literally pointed both cabs inwards.
      -- The manifest names the cab end outright when the author marked a
      -- headlight. The body asymmetry below is the older, weaker reading: it
      -- only works on a car that happens to be off centre, and a properly
      -- centred one has none left to read.
      if car.cab_end == "+x" then
        CAB_BIAS[id] = 100.0
      elseif car.cab_end == "-x" then
        CAB_BIAS[id] = -100.0
      elseif type(bmin[1]) == "number" and type(bmax[1]) == "number" then
        CAB_BIAS[id] = bmin[1] + bmax[1]
      end

      -- body first, then whatever else the car ships (interior, pantograph).
      local list = { "body" }
      for name in pairs(car.aux_meshes or {}) do list[#list + 1] = name end
      table.sort(list, function(a, b)
        if a == "body" then return true end
        if b == "body" then return false end
        return a < b
      end)
      MESHES_BY_CAR[id] = list
    end
  end

  if #CARS == 0 then
    out("no cars in " .. MOD .. "/rtmod.json")
    return nil
  end

  do  -- one lift for the whole train, from the shallowest car
    local shallowest
    for _, v in pairs(LIFT_BY_CAR) do
      if not shallowest or v < shallowest then shallowest = v end
    end
    for _, id in ipairs(CARS) do LIFT_BY_CAR[id] = shallowest or 91.5 end
    out(("manifest: %d car(s), lift %.1f"):format(#CARS, shallowest or 91.5))
  end

  local BODY_MESHES = MESHES_BY_CAR[CARS[1]] or { "body" }
  local DOOR_ORDER = { "door_LL", "door_LR", "door_RL", "door_RR" }
  -- The game's second letter is mirrored between the sides, which the measured
  -- travel shows: on the left BaseDoorLL runs to +X, on the right BaseDoorRL runs
  -- to -X. The mod names a leaf by the end of the doorway it sits at, the same
  -- way on both sides, so only the left pair has to be crossed over. Hanging a
  -- leaf on the mover of the opposite direction drove the two leaves towards each
  -- other when opening -- they met in the middle and left a gap at each side.
  local DOOR_MOVER = { door_LL = "BaseDoorLR", door_LR = "BaseDoorLL",
                       door_RL = "BaseDoorRL", door_RR = "BaseDoorRR" }
  -- Every stock mesh the mod geometry stands in for. Hiding only the body and
  -- the doors left the cab, the roof fans, the horns, the tail lights and the
  -- glass still showing through the mod shell.
  -- The cab parts go back in the hide list. Restoring them did show the game's
  -- own instruments, but they stood proud of the mod shell; the inward-facing
  -- copy of the body (further down) closes the cab with the mod's own geometry
  -- instead, which is the better answer to the same problem.
  local HIDE = { "BaseTrain", "Yane", "yukashita", "BaseUntendai", "CH",
                 "Car_EXT_Glass", "Car_INT_Glass",
                 "Tobira_LL", "Tobira_LR", "Tobira_RL", "Tobira_RR",
                 "Tobira_LL_glass", "Tobira_LR_glass", "Tobira_RL_glass",
                 "Tobira_RR_glass",
                 -- The ones that actually blocked the doorways: stock door glass
                 -- sits across the opening and keeps its collision, so a door
                 -- with a pane left in it could not be walked through while a
                 -- door without one could.
                 "TCIntGlass", "IntGlass",
                 "SM_115Fan", "SM_115Fan1", "StaticMesh1", "StaticMesh2",
                 "tail1", "tail2",
                 "115_typhon_typhonLL", "115_typhon_typhonLR",
                 "115_typhon_typhonRL", "115_typhon_typhonRR",
                 "115_DoorLit1",

                 -- The Kiha85. A scenario runs whichever stock train its route
                 -- allows, and each class names its parts its own way -- only
                 -- BaseTrain, Base_CHASIS and the two Car_*_Glass come from
                 -- the shared base class. On a Kiha85 route this left its
                 -- gangway door, its glass, its seats and its curtains
                 -- standing inside the mod body.
                 --
                 -- Taken from the cooked blueprints
                 -- (Train_Selection/KiHa85/Cpy_Kiha85Head and ...Interm) as
                 -- they are packaged, not guessed. The cab instruments are deliberately absent: the
                 -- game draws the cab the player sits in, the mod draws the
                 -- car around it.
                 "MESH_IntDoor", "MESH_IntDoor1", "MESH_IntDoorGlass",
                 "MESH_Katen", "mesh_katen", "MESH_Seki_0", "mesh_seki",
                 "kiha_85_main_doorL", "kiha_85_main_doorR",
                 "85_car1_l_door", "85_car1_r_door",
                 "LLit", "RLit", "LED3",
                 "StaticMesh", "StaticMesh3", "StaticMesh4", "StaticMesh5" }
  -- Hidden without propagating, because it is the root: passing the flag down
  -- would take the mod geometry with it.
  local HIDE_SELF_ONLY = { "Base_CHASIS" }

  local function num(v)
    if type(v) == "number" then return v end
    if type(v) == "userdata" and type(v.get) == "function" then
      local ok, i = pcall(function() return v:get() end)
      if ok then return tonumber(i) or 0 end
    end
    return tonumber(v) or 0
  end

  -- Clear what a previous run left, and nothing else.
  --
  -- Scoped to the train actors on purpose. The old version swept every
  -- PointLightComponent in the level to find its own lamps -- in a city
  -- scenario that is 27,000 of them, each one read twice and some belonging to
  -- actors that are being torn down. The log stopped in the middle of that
  -- loop with a fatal error and nothing printed, because the loop itself had
  -- not reported anything yet.
  --
  -- A component the loader created belongs to a train, so looking only at
  -- train actors is both faster and safer. The lamps are still identified by
  -- the exact values set on them, so a car's own stock lights are left alone.
  local function clear_actor(actor)
    local n = 0
    local parts = call(actor, "K2_GetComponentsByClass",
      find("/Script/Engine.PrimitiveComponent"))
    for i = 1, (parts and #parts or 0) do
      local c = parts[i]
      if type(c) == "userdata" and type(c.get) == "function" then
        local okc, inner = pcall(function() return c:get() end)
        if okc then c = inner end
      end
      if ue.valid(c) then
        local cls = ue.full_name(c):match("^(%S+)") or ""
        if cls:find("ProceduralMeshComponent") then
          pcall(call, c, "ClearAllMeshSections")
          pcall(call, c, "K2_DestroyComponent", c)
          n = n + 1
        elseif cls:find("PointLightComponent")
           and math.abs(num(get(c, "AttenuationRadius")) - 700.0) < 0.5
           -- 50 is a saloon lamp, 40 is the cab lamp. Both are ours, and both
           -- have to go, or a rebuild leaves the old cab lamp behind.
           and (math.abs(num(get(c, "SourceRadius")) - 50.0) < 0.5
             or math.abs(num(get(c, "SourceRadius")) - 40.0) < 0.5) then
          pcall(call, c, "K2_DestroyComponent", c)
          n = n + 1
        end
      end
    end
    return n
  end

  local removed = 0
  for _, t in ipairs(all("PyBP_Base_Train_C")) do
    if ue.valid(t) then
      local ok, n = pcall(clear_actor, t)
      if ok then removed = removed + n end
    end
  end
  out(("cleared %d old component(s)"):format(removed))

  -- Returned objects can arrive wrapped, the way array elements do.
  local function unwrap(v)
    if type(v) == "userdata" and type(v.get) == "function" then
      local ok, inner = pcall(function() return v:get() end)
      if ok then return inner end
    end
    return v
  end

  -- The player's consist, found through the player rather than through
  -- coordinates. Proximity to the origin worked in one scenario and found
  -- nothing in the next; the driver actor is attached to the car it belongs to,
  -- and the cars link to their neighbours, so the chain is exact.
  local function consist_of(start)
    local seen, chain = {}, { start }
    seen[ue.full_name(start)] = true
    -- walk forward, then backward, from the car the player sits in
    for _, field in ipairs({ "FRONT_Train", "BACK_Train" }) do
      local cur = start
      while true do
        local nxt = unwrap(get(cur, field))
        if not (nxt and ue.valid(nxt)) then break end
        local key = ue.full_name(nxt)
        if seen[key] then break end
        seen[key] = true
        if field == "FRONT_Train" then
          table.insert(chain, 1, nxt)
        else
          table.insert(chain, nxt)
        end
        cur = nxt
      end
    end
    return chain
  end

  -- The driver actor is attached to the car it belongs to and stays that way
  -- whether the player is sitting in the cab or flying the free camera. The
  -- player pawn itself is not usable: switching to the spectator detaches it.
  local driven
  local unten = first("PyBP_Base_Unten_Actor_C")
  if unten then
    driven = unwrap(call(unten, "GetAttachParentActor"))
  end
  if not (driven and ue.valid(driven)) then
    local pc = first("PlayerController")
    local pawn = unwrap(pc and get(pc, "Pawn"))
    driven = unwrap(pawn and call(pawn, "GetAttachParentActor"))
  end
  if not (driven and ue.valid(driven)) then
    out("cannot tell which train the player is in")
    return
  end
  out("player is in: " .. ue.full_name(driven):gsub(".*PersistentLevel%.", ""))

  -- Say plainly which stock train the game actually spawned, next to the one
  -- the manifest asked for. "It still takes the wrong base" is otherwise a
  -- matter of impression; this makes it a fact in one line of the log.
  do
    local want = ((manifest.train or {}).base_train) or ""
    local got = ue.full_name(driven):gsub(".*PersistentLevel%.", ""):gsub("_C_%d+", "")
    if want ~= "" then
      out(("base train: manifest asked for %q, the game spawned %s"):format(want, got))
    else
      out(("base train: none named in the manifest; the game spawned %s"):format(got))
    end
  end

  local chain = consist_of(driven)

  -- Not every car has its neighbour references filled in, so the consist is
  -- worked out geometrically -- but along the train's own axis, not the world's.
  --
  -- Two things made this go wrong before. Sorting by world X fails wherever the
  -- track does not run along X. And picking cars by plain distance pulls in the
  -- service on the parallel track: those sit only about 4 m sideways and 2 m
  -- along, well inside any sensible radius. Projecting onto the forward vector
  -- separates "further along my train" from "on the next track over".
  if #chain < 2 then
    local fwd = call(driven, "GetActorForwardVector")
    local fx, fy, fz = num(fwd and fwd.X), num(fwd and fwd.Y), num(fwd and fwd.Z)
    local anchor = call(driven, "K2_GetActorLocation")
    local ax, ay, az = num(anchor and anchor.X), num(anchor and anchor.Y),
                       num(anchor and anchor.Z)

    -- A car belongs to this consist if it is coupled to one already in it.
    --
    -- Measuring sideways distance from a straight line through the player's
    -- car only works on straight track: through a curve the third car swings
    -- well clear of the tangent, and a 150 cm limit dropped it -- the log
    -- showed two cars of a three-car set, with the third left stock.
    --
    -- Walking coupling by coupling has no such blind spot. The straight-line
    -- projection is still used, but only to put the candidates in order; what
    -- decides membership is the distance to the car already accepted next to
    -- it, which is a coupling length however the track bends.
    local MAX_COUPLING = 2600     -- one car plus slack
    local MAX_OFFSET = 250        -- a neighbouring track is further off than this

    --- Is `b` coupled to `a`? Judged in `a`'s own frame, so a curve does not
    --- matter: what counts is that b sits ahead of or behind a, not beside it.
    --- The service on the next track is about 4 m sideways and 2 m along, so
    --- it fails the sideways test while sitting well inside the coupling
    --- distance -- which is exactly the case a plain distance check lets
    --- through.
    local function coupled(a, b)
      local pa = call(a, "K2_GetActorLocation")
      local pb = call(b, "K2_GetActorLocation")
      local fa = call(a, "GetActorForwardVector")
      local dx = num(pb and pb.X) - num(pa and pa.X)
      local dy = num(pb and pb.Y) - num(pa and pa.Y)
      local dz = num(pb and pb.Z) - num(pa and pa.Z)
      local ux, uy, uz = num(fa and fa.X), num(fa and fa.Y), num(fa and fa.Z)
      local alongd = dx * ux + dy * uy + dz * uz
      local sx, sy, sz = dx - alongd * ux, dy - alongd * uy, dz - alongd * uz
      local sideways = math.sqrt(sx * sx + sy * sy + sz * sz)
      local gap = math.abs(alongd)
      return gap > 1.0 and gap < MAX_COUPLING and sideways < MAX_OFFSET
    end

    local along = {}
    for _, t in ipairs(all("PyBP_Base_Train_C")) do
      local p = call(t, "K2_GetActorLocation")
      local dx, dy, dz = num(p and p.X) - ax, num(p and p.Y) - ay, num(p and p.Z) - az
      along[#along + 1] = { actor = t, s = dx * fx + dy * fy + dz * fz }
    end
    table.sort(along, function(a, b) return a.s < b.s end)

    chain = {}
    local mine_index
    for i, e in ipairs(along) do
      if ue.full_name(e.actor) == ue.full_name(driven) then mine_index = i break end
    end
    if mine_index then
      chain[1] = along[mine_index].actor
      -- outwards in both directions, stopping at the first car that is not
      -- coupled to the last one accepted
      local prev = along[mine_index].actor
      for i = mine_index - 1, 1, -1 do
        if not coupled(prev, along[i].actor) then break end
        table.insert(chain, 1, along[i].actor)
        prev = along[i].actor
      end
      prev = along[mine_index].actor
      for i = mine_index + 1, #along do
        if not coupled(prev, along[i].actor) then break end
        chain[#chain + 1] = along[i].actor
        prev = along[i].actor
      end
    end
    out(("consist worked out along the train axis: %d car(s)"):format(#chain))
  end

  -- Order is the order along the axis, which the chain already has.
  -- Which way does each car's own frame point?
  --
  -- The game alternates the orientation of the cars in a consist, and the root
  -- component carries the actor's yaw straight through -- it does not cancel it,
  -- as the door movers prove: on every second car the open side and the sign of
  -- the travel are both reversed. Mod geometry hung on the root inherits that,
  -- so each car is compared against the consist axis individually and turned
  -- when its frame runs against it. The cab cars need no special case: the
  -- model's two cab cars have their cabs at opposite ends, so with every car
  -- aligned the same way both cabs already face outwards.
  local axis_x, axis_y = 0.0, 0.0
  do
    local a = call(chain[1], "K2_GetActorLocation")
    local b = call(chain[#chain], "K2_GetActorLocation")
    axis_x, axis_y = num(b and b.X) - num(a and a.X), num(b and b.Y) - num(a and a.Y)
    local len = math.sqrt(axis_x * axis_x + axis_y * axis_y)
    if len > 1.0 then axis_x, axis_y = axis_x / len, axis_y / len end
  end

  local mine = {}
  for _, actor in ipairs(chain) do
    local ch = get(actor, "Base_CHASIS")
    local f = ch and call(ch, "GetForwardVector")
    local dot = num(f and f.X) * axis_x + num(f and f.Y) * axis_y
    mine[#mine + 1] = { actor = actor, dot = dot }
  end
  out(("player consist: %d car(s)"):format(#mine))
  if #mine == 0 then return end

  -- The mod has three cars; a consist can be longer. Cab cars belong at the ends
  -- and the trailer fills whatever is between them.
  -- Put the cab cars at the ends, facing outwards.
  --
  -- Mod geometry is aligned so its +X runs along the consist axis, and the
  -- axis runs from the first car to the last. So the car whose cab sits
  -- towards -X belongs at the start, and the one whose cab sits towards +X at
  -- the end; both cabs then point away from the train. Ordering the cars by
  -- that bias does it without caring what order the manifest lists them in.
  -- A cab car is one whose body is noticeably asymmetric; the cab end carries
  -- the hood and the lights and reaches about 20 cm further than the plain
  -- end. Those go to the ends of the train and the rest in between.
  --
  -- Sorting every car by that bias is not enough. When both cab cars are
  -- modelled the same way round -- the 883's are, both +314.5 -- the sort puts
  -- the symmetric middles first and a middle car lands at the front, which is
  -- exactly what the log reported.
  local cabs, middles = {}, {}
  for _, id in ipairs(CARS) do
    local bias = CAB_BIAS[id] or 0.0
    if math.abs(bias) > 2.0 then
      cabs[#cabs + 1] = { id = id, bias = bias }
    else
      middles[#middles + 1] = { id = id, bias = bias }
    end
  end
  table.sort(cabs, function(a, b) return a.bias < b.bias end)

  local ORDERED = {}
  if #cabs >= 2 then
    ORDERED[1] = cabs[1]
    for _, m in ipairs(middles) do ORDERED[#ORDERED + 1] = m end
    for i = 2, #cabs - 1 do ORDERED[#ORDERED + 1] = cabs[i] end
    ORDERED[#ORDERED + 1] = cabs[#cabs]
  else
    for _, id in ipairs(CARS) do
      ORDERED[#ORDERED + 1] = { id = id, bias = CAB_BIAS[id] or 0.0 }
    end
    table.sort(ORDERED, function(a, b) return a.bias < b.bias end)
  end

  -- With nothing to tell the ends apart -- every car symmetric, or only one
  -- car -- there is nothing to decide, so the manifest's own order stands.
  if #ORDERED < 2 or (#cabs < 2 and math.abs(ORDERED[#ORDERED].bias) < 2.0) then
    ORDERED = {}
    for _, id in ipairs(CARS) do ORDERED[#ORDERED + 1] = { id = id, bias = 0.0 } end
    out("no cab asymmetry to go on; keeping the manifest's car order")
  else
    out(("cab ends from the model: %s at the front, %s at the rear (%d cab car(s))")
      :format(ORDERED[1].id, ORDERED[#ORDERED].id, #cabs))
  end

  --- Simple collision shaped like the mod's own car.
  ---
  --- The stock boarding hull (BP_Collision_Proxy_Passenger's ProxyMesh) is
  --- what carries the player, and it is cut for the doorways of whichever
  --- stock train the game spawned -- so with a mod on top you walk into a wall
  --- where the mod has a door, and through one where it has none.
  ---
  --- Switching that hull off is not the answer: it is also the floor, and
  --- without it the player drops through the world the moment the train moves.
  --- Nor is complex collision on the mod mesh: 124k triangles of moving
  --- triangle soup is what made the game stutter.
  ---
  --- So the mod gets a hull of its own, built from a handful of convex boxes:
  --- a floor slab, and the side walls split at each doorway. A dozen hulls per
  --- car cost nothing to move, and the gaps are the mod's doors by
  --- construction rather than by luck.
  local function build_hull(comp, car, scale)
    if not ue.valid(comp) then return 0 end
    local info = nil
    for _, c in ipairs(mcars) do if c.id == car then info = c end end
    if not info then return 0 end

    local function box(ax, bx, ay, by, az, bz)
      return {
        { X = ax, Y = ay, Z = az }, { X = bx, Y = ay, Z = az },
        { X = bx, Y = by, Z = az }, { X = ax, Y = by, Z = az },
        { X = ax, Y = ay, Z = bz }, { X = bx, Y = ay, Z = bz },
        { X = bx, Y = by, Z = bz }, { X = ax, Y = by, Z = bz },
      }
    end

    -- The flag before the shapes. Set afterwards, the component keeps the
    -- convex hulls and never uses them -- the train then has no hitbox at all
    -- and the player walks through the floor.
    ue.set(comp, "bUseComplexAsSimpleCollision", false)
    call(comp, "ClearCollisionConvexMeshes")

    local n = 0
    for _, b in ipairs(info.collision or {}) do
      local lo, hi = b.min, b.max
      if type(lo) == "table" and type(hi) == "table" then
        -- Only the length is stretched, the same way the geometry is, so the
        -- walls keep meeting the doors they were cut for.
        call(comp, "AddCollisionConvexMesh",
          box(num(lo[1]) * scale, num(hi[1]) * scale,
              num(lo[2]), num(hi[2]), num(lo[3]), num(hi[3])))
        n = n + 1
      end
    end

    if n == 0 then
      out(("  %s has no collision in its manifest; rebuild the mod to get it")
        :format(car))
      return 0
    end

    call(comp, "SetCollisionProfileName", ue.fname("BlockAll"))
    call(comp, "SetCollisionEnabled", 3)
    call(comp, "SetCollisionResponseToChannel", 4, 0)   -- camera sees through
    call(comp, "SetCollisionResponseToChannel", 3, 0)   -- and visibility traces
    return n
  end

  local function car_for(index, total)
    if index == 1 then return ORDERED[1].id end
    if index == total then return ORDERED[#ORDERED].id end
    return ORDERED[2] and ORDERED[2].id or ORDERED[1].id
  end

  -- Move the cab camera with the cab.
  --
  -- The camera components belong to the driving-position actor and sit at a
  -- fixed distance along the car -- about 8.6 m for the cab view. Stretching
  -- the car lengthwise moves the mod's cab and its seat forward while the
  -- camera stays put, which leaves the player standing behind the driver's
  -- chair. The camera sits at a fixed *proportion* of the car, so it is scaled
  -- by the same factor rather than nudged by a guessed amount.
  --
  -- Always computed from the position the game gave it, never from the
  -- current one, so running twice does not walk the camera up the car.
  -- Where the driving camera ended up, in car coordinates. The cab lamp is
  -- put there rather than at a guessed fraction of the car: on the 883 a lamp
  -- at 88% of the half-length landed inside the long nose, ahead of the glass,
  -- and left the driver's seat dark.
  local CAB_CAMERA_X = nil

  local function align_cameras(scale)
    if not unten or not ue.valid(unten) then return end
    local cams = call(unten, "K2_GetComponentsByClass",
      find("/Script/Engine.CameraComponent"))
    local moved = 0
    for i = 1, (cams and #cams or 0) do
      local cam = unwrap(cams[i])
      if ue.valid(cam) then
        local key = ue.full_name(cam)
        local loc = get(cam, "RelativeLocation")
        if loc then
          if CAMERA_HOME[key] == nil then CAMERA_HOME[key] = num(loc.X) end
          local home = CAMERA_HOME[key]
          -- Only the views that look out of the car are tied to its length;
          -- one parked behind the train is not, and scaling it would shove it
          -- a long way for no reason.
          if math.abs(home) < 2000.0 and math.abs(scale - 1.0) > 0.001 then
            local want = home * scale + CAB_SHIFT * (home < 0 and -1 or 1)
            ue.set(cam, "RelativeLocation",
              { X = want, Y = num(loc.Y), Z = num(loc.Z) + CAB_RISE })
            if math.abs(home) < 1500.0 then CAB_CAMERA_X = want end
            moved = moved + 1
          end
        end
      end
    end
    if moved > 0 then
      out(("moved %d camera(s) with the stretched car"):format(moved))
    end
  end

  -- Stretch the cars lengthwise onto the spacing the game actually uses.
  --
  -- The game parks its cars on a grid set by whichever stock train it spawned,
  -- and the stock trains are not all the same length: the 113 sits about 20 m
  -- apart, the Kiha85 about 21.7 m. A mod car shorter than the grid leaves a
  -- gap between the gangways that you can see the platform through, and a
  -- longer one would drive its ends into its neighbours.
  --
  -- The spacing is measured from the consist in front of us rather than
  -- assumed, and the scale only touches X, so the car gets longer without
  -- getting wider or taller. The doorways spread with it, which is what keeps
  -- them under the stock movers.
  -- Measured once; applied per car, because a train is not made of one length.
  -- The 883's cab cars are 2198 cm and its middles 2087, so a single factor
  -- taken from one of them leaves the other either short of the coupling or
  -- driven into it.
  local SPACING = 0.0
  do
    local gaps = {}
    for i = 2, #mine do
      local a = call(mine[i - 1].actor, "K2_GetActorLocation")
      local b = call(mine[i].actor, "K2_GetActorLocation")
      local dx, dy = num(b and b.X) - num(a and a.X), num(b and b.Y) - num(a and a.Y)
      gaps[#gaps + 1] = math.sqrt(dx * dx + dy * dy)
    end
    if #gaps > 0 then
      table.sort(gaps)
      -- Median, not mean: a consist can hold one odd coupling, and an average
      -- would smear it across every car.
      SPACING = gaps[math.floor((#gaps + 1) / 2)]
      out(("car spacing on this train: %.0f cm"):format(SPACING))
    end
  end

  local LENGTH_BY_CAR = {}
  for _, c in ipairs(mcars) do
    local l = ((c.bounds or {}).length_cm)
    if c.id and type(l) == "number" then LENGTH_BY_CAR[c.id] = l end
  end

  --- How far this car has to be stretched lengthwise to meet its neighbours.
  local function scale_for(car)
    local length = LENGTH_BY_CAR[car]
    if not length or length <= 1.0 or SPACING <= 1.0 then return 1.0 end
    local want = SPACING / length
    -- A ratio far from 1 means the assumption is wrong, not that the car needs
    -- doubling; better a visible gap than a grotesque train.
    if want > 1.25 or want < 0.8 then return 1.0 end
    if math.abs(want - 1.0) <= 0.015 then return 1.0 end
    return want
  end

  local cls = find("/Script/ProceduralMeshComponent.ProceduralMeshComponent")
  local parent = find(PARENT)
  local helper = find("/Script/Engine.Default__KismetRenderingLibrary")
  if not (cls and parent and helper) then out("missing class, material or helper"); return end

  local N = {}
  for _, n in ipairs({ "None", "BaseAlbedoWhite", "CustomLiveries", "PaintAreaMask",
                       "Normal", "Parameter ORM", "UVCoordinateIndex",
                       "RoughnessMult", "SpecularMultipler" }) do
    N[n] = ue.fname(n)
    if not N[n] then out("cannot build FName " .. n); return end
  end

  local ctx = mine[1].actor
  local function load_tex(p)
    local t = call(helper, "ImportFileAsTexture2D", ctx, p)
    return (t and ue.valid(t)) and t or nil
  end
  local NEU = MOD .. "/textures/neutral/"
  local white = load_tex(NEU .. "white.jpg")
  local black = load_tex(NEU .. "black.jpg")
  local flat = load_tex(NEU .. "flatnormal.jpg")
  local orm = load_tex(NEU .. "orm.jpg")
  local grey = load_tex(NEU .. "grey.jpg")

  local texcache = {}
  -- material -> texture file, as the manifest records it.
  --
  -- Built from the model's .mtl, which is the only place that actually knows:
  -- the JR East names its textures after its materials, but the 883 has
  -- P-LBra, Alu-S and Grass-B all sampling one atlas called kumoha_albedo.png.
  -- Deriving a filename from a material name works for the first case and
  -- silently produces an untextured car for the second.
  local TEXMAP_ALL = manifest.textures or {}
  local TEXMAP_BY_CAR = {}
  for _, c in ipairs(mcars) do
    if c.id then TEXMAP_BY_CAR[c.id] = c.textures or {} end
  end

  local function texture_for(m, car)
    local k = m:gsub("%.%d+$", "")
    local key = (car or "?") .. "/" .. k
    if texcache[key] == nil then
      local own = TEXMAP_BY_CAR[car] or {}
      local rel = own[k] or own[m] or TEXMAP_ALL[k] or TEXMAP_ALL[m]
      texcache[key] = (rel and load_tex(MOD .. "/" .. rel))
        -- Older packages have no map; the material name was the filename then.
        or load_tex(MOD .. "/textures/" .. k .. ".jpg")
        or false
    end
    return texcache[key] or nil
  end

  local gameplay = find("/Script/Engine.Default__GameplayStatics")
  if gameplay then call(gameplay, "SetGamePaused", ctx, true) end

  -- 180 degrees of yaw, as a quaternion
  local Q_FLIP = { X = 0.0, Y = 0.0, Z = 1.0, W = 0.0 }
  local Q_NONE = { X = 0.0, Y = 0.0, Z = 0.0, W = 1.0 }

  local function fill(comp, car, meshes, glass_ext, glass_int, collide)
    local section, textured, glassed = 0, 0, 0
    for _, name in ipairs(meshes) do
      local mesh = rtmesh.load(("%s/meshes/%s/%s.rtmesh"):format(MOD, car, name))
      if mesh then
        for _, s in ipairs(mesh.sections) do
          local V, Nr, U = {}, {}, {}
          local p, n, u = s.positions, s.normals, s.uv0
          for k = 0, s.vertex_count - 1 do
            V[k + 1] = { X = p[k * 3 + 1], Y = p[k * 3 + 2], Z = p[k * 3 + 3] }
            -- Winding decides which face is drawn; the normal decides how it is
            -- lit. Reversing the winding needed no change to the normals, and
            -- negating them too pointed the shading inward -- which is why the
            -- side away from the sun went completely black.
            Nr[k + 1] = { X = n[k * 3 + 1], Y = n[k * 3 + 2], Z = n[k * 3 + 3] }
            U[k + 1] = { X = u[k * 2 + 1], Y = u[k * 2 + 2] }
          end
          local idx = {}
          for t = 0, s.triangle_count - 1 do
            idx[t * 3 + 1] = s.indices[t * 3 + 1]
            idx[t * 3 + 2] = s.indices[t * 3 + 3]
            idx[t * 3 + 3] = s.indices[t * 3 + 2]
          end
          -- Glass never gets collision, whatever the caller asked for: a pane
          -- across a doorway is exactly what stops the player boarding.
          -- A section without a material name is not worth a crash: the
          -- rebuild runs with the game paused, so an error here leaves the
          -- player frozen with nothing built. Skip the section and say so.
          local m = s.material
          -- A section without a material name is not worth a crash: the
          -- rebuild runs with the game paused, so an error here leaves the
          -- player frozen with nothing built. Name it and carry on.
          if type(m) ~= "string" then
            out(("  section %d of %s has no material name; using a plain one")
              :format(section, tostring(name)))
            m = "unnamed"
          end
          -- What counts as glass.
          --
          -- The role the author gave the part comes first: the converter
          -- writes one mesh per role, so everything in glass.rtmesh is glass
          -- however its material happens to be spelt. That matters, because
          -- material names belong to the author -- the JR East calls its panes
          -- Window*, the 883 calls them Grass-B and Grass-C (Japanese-English
          -- for glass) -- and a missed pane is not merely drawn wrong: it
          -- keeps its collision and blocks the doorway behind it.
          local lowered = m:lower()
          -- Any mesh whose role ends in glass counts, which covers the plain
          -- windows and the covers over the lamps alike. The lamp is drawn
          -- opaque and its cover translucent on top of it; the engine sorts
          -- translucent surfaces after opaque ones by itself, so the order
          -- needs no help here.
          local role_name = type(name) == "string" and name or ""
          local is_glass = role_name:find("glass") ~= nil
            or lowered:find("window") ~= nil
            or lowered:find("glass") ~= nil
            or lowered:find("grass") ~= nil

          -- What may carry collision, and what may not:
          --  * glass never does -- a pane across a doorway stops boarding;
          --  * inside the interior mesh only the interior section does. The
          --    gangway door at each car end sits in that mesh under the body
          --    texture, and giving it collision sealed the way from one car to
          --    the next. The floor is in the interior section, so excluding the
          --    rest costs nothing to stand on.
          local collides = collide and not is_glass
          if collides and role_name == "misc" and not m:find("Interior") then
            collides = false
          end
          call(comp, "CreateMeshSection_LinearColor", section, V, idx, Nr, U, U,
            {}, {}, {}, {}, collides and true or false, false)

          if is_glass then
            local g = glass_int or glass_ext
            if g and ue.valid(g) then
              call(comp, "SetMaterial", section, g)
              glassed = glassed + 1
            end
          else
            local mid = call(comp, "CreateDynamicMaterialInstance", section, parent, N["None"])
            if mid and ue.valid(mid) then
              local t = texture_for(m, car)
              if t then
                call(mid, "SetTextureParameterValue", N["BaseAlbedoWhite"], t)
                textured = textured + 1
              elseif grey then
                call(mid, "SetTextureParameterValue", N["BaseAlbedoWhite"], grey)
              end
              if white then call(mid, "SetTextureParameterValue", N["CustomLiveries"], white) end
              -- White, not black: compared side by side across the three cars,
              -- a white mask is what lets the albedo through.
              if white then call(mid, "SetTextureParameterValue", N["PaintAreaMask"], white) end
              if flat then call(mid, "SetTextureParameterValue", N["Normal"], flat) end
              if orm then call(mid, "SetTextureParameterValue", N["Parameter ORM"], orm) end
              call(mid, "SetScalarParameterValue", N["UVCoordinateIndex"], 0.0)
              call(mid, "SetScalarParameterValue", N["RoughnessMult"], 1.0)
              call(mid, "SetScalarParameterValue", N["SpecularMultipler"], 0.5)
            end
          end
          section = section + 1
        end
      end
    end
    return section, textured, glassed
  end

  for i, entry in ipairs(mine) do
    local car = car_for(i, #mine)
    local actor = entry.actor
    local flipped = entry.dot < 0
    local SCALE_X = scale_for(car)
    if ue.full_name(actor) == ue.full_name(driven) then
      -- The cab camera belongs to this car, so it moves by this car's scale.
      align_cameras(SCALE_X)
    end

    -- Turn an end car round if its cab would otherwise face into the train.
    --
    -- Aligning every car the same way is right for a model whose two cab cars
    -- are mirror images, as the JR East's are -- one cab at -X, the other at
    -- +X, so both end up pointing outwards. The 883's are not: both its cab
    -- cars are modelled with the cab at +X, so one of them has to be turned,
    -- or the outer end of the train shows the stock cab instead.
    --
    -- Stated as what has to be true rather than as a special case: at the
    -- front the cab must point against the consist axis, at the rear along it,
    -- and after the alignment above the mod's +X runs along that axis.
    local bias = CAB_BIAS[car] or 0.0
    if #mine > 1 and math.abs(bias) > 2.0 and (i == 1 or i == #mine) then
      local cab_along_axis = bias > 0
      local wants_along_axis = (i == #mine)
      if cab_along_axis ~= wants_along_axis then
        flipped = not flipped
        out(("  car %d: turned so its cab faces outwards"):format(i))
      end
    end

    local ext = get(actor, "Car_EXT_Glass")
    local int = get(actor, "Car_INT_Glass")
    local glass_ext = ext and call(ext, "GetMaterial", 0)
    local glass_int = int and call(int, "GetMaterial", 0)

    local lift = LIFT_BY_CAR[car] or 118.9
    local body_x = { Rotation = flipped and Q_FLIP or Q_NONE,
                     Translation = { X = 0.0, Y = 0.0, Z = lift },
                     Scale3D = { X = SCALE_X, Y = 1.0, Z = 1.0 } }
    local created = {}
    local hulls = 0
    local body = call(actor, "AddComponentByClass", cls, false, body_x, false)
    local sec, tex, gl = 0, 0, 0
    if body and ue.valid(body) then
      created[#created + 1] = body
      -- false: the triangle soup is not used for collision any more. The
      -- hull below takes its place, shaped by the mod's own doorways.
      sec, tex, gl = fill(body, car, MESHES_BY_CAR[car] or BODY_MESHES,
                          glass_ext, glass_int, false)
      hulls = build_hull(body, car, SCALE_X)

      -- An inward-facing copy of the shell.
      --
      -- The shell is wound so it looks right from outside, which means the
      -- engine culls it when seen from within. In the saloon that goes
      -- unnoticed because the model brings its own inward-facing walls, but
      -- the cab has none: with the stock body hidden, the driver looked
      -- straight through the car and the instruments appeared to float over
      -- the track. Duplicating the body section with the original winding and
      -- inverted normals closes it from the inside. Only `body` is copied --
      -- the interior and the roof gear do not need it, and the shell is a
      -- single section per car, so this is cheap.
      local shell = rtmesh.load(("%s/meshes/%s/body.rtmesh"):format(MOD, car))
      for _, sct in ipairs(shell and shell.sections or {}) do
        local V, Nr, U = {}, {}, {}
        local pos, nor, uv = sct.positions, sct.normals, sct.uv0
        for k = 0, sct.vertex_count - 1 do
          V[k + 1] = { X = pos[k * 3 + 1], Y = pos[k * 3 + 2], Z = pos[k * 3 + 3] }
          Nr[k + 1] = { X = -nor[k * 3 + 1], Y = -nor[k * 3 + 2], Z = -nor[k * 3 + 3] }
          U[k + 1] = { X = uv[k * 2 + 1], Y = uv[k * 2 + 2] }
        end
        local ind = {}
        for q = 0, sct.triangle_count - 1 do
          ind[q * 3 + 1] = sct.indices[q * 3 + 1]
          ind[q * 3 + 2] = sct.indices[q * 3 + 2]
          ind[q * 3 + 3] = sct.indices[q * 3 + 3]
        end
        call(body, "CreateMeshSection_LinearColor", sec, V, ind, Nr, U, U,
          {}, {}, {}, {}, false, false)
        local mid = call(body, "CreateDynamicMaterialInstance", sec, parent, N["None"])
        if mid and ue.valid(mid) then
          local t = texture_for(sct.material, car)
          if t then call(mid, "SetTextureParameterValue", N["BaseAlbedoWhite"], t) end
          if white then call(mid, "SetTextureParameterValue", N["CustomLiveries"], white) end
          if white then call(mid, "SetTextureParameterValue", N["PaintAreaMask"], white) end
          if flat then call(mid, "SetTextureParameterValue", N["Normal"], flat) end
          if orm then call(mid, "SetTextureParameterValue", N["Parameter ORM"], orm) end
          call(mid, "SetScalarParameterValue", N["UVCoordinateIndex"], 0.0)
          call(mid, "SetScalarParameterValue", N["RoughnessMult"], 1.0)
        end
        sec = sec + 1
      end
    end

    -- One component per leaf group, hung on the stock mover so the game's own
    -- open and close timeline carries it.
    -- Turning the car round swaps its sides, so a leaf group that is on the left
    -- in the mod's own space ends up on the right and has to hang on the right
    -- mover. Without this the doors on a reversed car open on the wrong side.
    -- A half turn swaps BOTH axes: the left side becomes the right, and the leaf
    -- that sat towards -X now sits towards +X. Swapping only the side left every
    -- leaf hanging on the mover that drives it into the frame instead of out of
    -- it, which is what made the doors on a turned car look broken.
    local SWAP = { door_LL = "door_RR", door_LR = "door_RL",
                   door_RL = "door_LR", door_RR = "door_LL" }
    local attached = 0
    for _, mesh_name in ipairs(DOOR_ORDER) do
      local mover_key = flipped and SWAP[mesh_name] or mesh_name
      local mover = get(actor, DOOR_MOVER[mover_key])
      if mover and ue.valid(mover) then
        local dx = { Rotation = flipped and Q_FLIP or Q_NONE,
                     Translation = { X = 0.0, Y = 0.0, Z = lift },
                     Scale3D = { X = SCALE_X, Y = 1.0, Z = 1.0 } }
        local dc = call(actor, "AddComponentByClass", cls, true, dx, false)
        if dc and ue.valid(dc) then
          local ok = call(dc, "K2_AttachToComponent", mover, N["None"], 0, 0, 0, false)
          if ok then
            created[#created + 1] = dc
            local s2, t2, g2 = fill(dc, car, { mesh_name }, glass_ext, glass_int, false)
            sec = sec + s2
            tex = tex + t2
            gl = gl + g2
            attached = attached + 1
          end
        end
      end
    end

    -- Hiding a component leaves its collision in place, and the stock body's
    -- hitbox follows the stock doorways -- which is why you could walk through
    -- the wall beside a mod door but not through the door itself.
    for _, name in ipairs(HIDE) do
      local c = get(actor, name)
      if c and ue.valid(c) then
        call(c, "SetVisibility", false, true)
        call(c, "SetCastShadow", false)
        -- Not SetCollisionEnabled(0): BaseTrain carries Query AND Physics, and
        -- taking it out of the physics scene left the car body standing while
        -- its bogies drove off. Only the pawn channel must stop blocking.
        call(c, "SetCollisionResponseToChannel", 2, 0)
      end
    end
    for _, name in ipairs(HIDE_SELF_ONLY) do
      local c = get(actor, name)
      if c and ue.valid(c) then
        call(c, "SetVisibility", false, false)
        call(c, "SetCastShadow", false)
      end
    end

    -- Query-only collision still blocks a pawn, and this hull has its
    -- doorways cut where the stock train's were.
    -- Doorways cut where the stock train's were, so it must stop blocking
    -- the player -- but it may not leave the physics scene either.
    call(get(actor, "Base_CHASIS") or actor,
      "SetCollisionResponseToChannel", 2, 0)

    -- The boarding proxy is a separate actor hanging off the car, so it never
    -- appeared in any component listing of the train -- which is why it took so
    -- long to find. It holds the simplified hull the player walks against plus a
    -- 16 m invisible wall along each side, all cut for the stock doorways. With
    -- the mod body carrying collision of its own, these only get in the way.
    for _, proxy in ipairs(all("BP_Collision_Proxy_Passenger_C")) do
      local owner = unwrap(call(proxy, "GetAttachParentActor"))
      if owner and ue.valid(owner) and ue.full_name(owner) == ue.full_name(actor) then
        -- The stock hull stops being a wall but stays the floor.
    --
    -- Its doorways are cut for whichever stock train the game spawned, so with
    -- a mod on top they are in the wrong places -- the 883 on a Kiha85 base
    -- had its doors blocked and openings where it has none. The mod's own hull
    -- (build_hull) provides the walls; this one is left carrying the player,
    -- which is the job it does that nothing else can.
    --
    -- ProxyMesh is the hull the player actually stands on and MUST keep
        -- its collision: mod geometry can hold the player while the train is
        -- stopped, but complex collision on a moving procedural mesh does not
        -- carry a character -- switching this off dropped the player through
        -- the world the moment the train pulled away. Only the walls go.
        -- These are components of the proxy actor, not properties of it, so
        -- they have to come out of the component list; ue.get returns nil for
        -- them and the walls were left blocking.
        local parts = call(proxy, "K2_GetComponentsByClass",
          find("/Script/Engine.PrimitiveComponent"))
        for k = 1, (parts and #parts or 0) do
          local part = unwrap(parts[k])
          if ue.valid(part) then
            local pn = ue.full_name(part):gsub(".*%.", "")
            if pn == "DoorLeft" or pn == "DoorRight" or pn == "DoorFront" then
              call(part, "SetCollisionEnabled", 0)
            elseif pn == "ProxyMesh" then
              -- Stops being a wall, stays in the physics scene. Its doorways
              -- belong to the stock train, so with a mod on top they are in
              -- the wrong places; the mod's own hull has the right ones and
              -- carries the player now. Changing the pawn's response rather
              -- than switching collision off, because taking a component out
              -- of the simulation is what once left the car body standing
              -- while its bogies drove away.
              call(part, "SetCollisionResponseToChannel", 2, 0)
            end
          end
        end
      end
    end

    -- The stock cars are lit inside by emissive material on their interior mesh,
    -- not by a light: the only light components on a car are the cab and the
    -- indicators. M_115Body exposes no emissive parameter, so the mod interior
    -- gets real lights. Five weak overlapping ones read like a row of ceiling
    -- tubes; two strong ones left the ends dark and the middle blown out.
    local lightcls = find("/Script/Engine.PointLightComponent")
    if lightcls then
      -- Spread over this car's own length instead of fixed offsets. Three
      -- lamps at +/-600 cm suit a 20 m car and leave the ends of a 22 m one
      -- dark, and the mod's cars are not all the same length.
      local half = ((LENGTH_BY_CAR[car] or 2000.0) * (SCALE_X or 1.0)) / 2.0
      local spots = { -half * 0.62, 0.0, half * 0.62 }

      -- One more at the cab end. The three above are spread over the saloon
      -- and stop well short of it, which left the driver's position dark.
      local cab = CAB_BIAS[car] or 0.0
      if math.abs(cab) > 2.0 then
        -- At the driver's position when it is known, which is the point of a
        -- cab lamp; otherwise a little short of the nose.
        spots[#spots + 1] = CAB_CAMERA_X
          or ((cab > 0 and 1 or -1) * half * 0.78)
      end
      -- The cab lamp is the last one added, when there is one. It is marked
      -- with a different source radius so the daylight watcher can tell it
      -- from the saloon lamps: a cab is enclosed and stays dark at midday, so
      -- it must not be switched off with them. Marking by a value set here is
      -- the same technique the clear step already uses to recognise its own
      -- components, and it avoids FName component tags entirely.
      local cab_index = (math.abs(cab) > 2.0) and #spots or -1

      for si, lx in ipairs(spots) do
        local lamp = call(actor, "AddComponentByClass", lightcls, false,
          { Rotation = { X = 0.0, Y = 0.0, Z = 0.0, W = 1.0 },
            Translation = { X = lx, Y = 0.0, Z = 230.0 },
            Scale3D = { X = 1.0, Y = 1.0, Z = 1.0 } }, false)
        if lamp and ue.valid(lamp) then
ue.set(lamp, "Intensity", 900.0)
        ue.set(lamp, "AttenuationRadius", 700.0)
        ue.set(lamp, "SourceRadius", (si == cab_index) and 40.0 or 50.0)
        -- Shadows must stay ON. Switching them off to save cost let the light
        -- pass straight through the car walls, which threw bright wedges
        -- across the cab and read as broken geometry -- a bug chased for a
        -- long time before it was recognised as lighting. Three shadowed
        -- lamps per car cost about what five unshadowed ones did.
        ue.set(lamp, "CastShadows", true)
        ue.set(lamp, "CastRaytracedShadow", false)
        call(lamp, "SetVisibility", true, false)
        end
      end
    end

    -- Every pane of stock glass, whatever it is called.
  --
  -- A name list cannot carry this: each stock class names its glass its own
  -- way (Car_INT_Glass and TCIntGlass and IntGlass on the 113, MESH_IntDoorGlass
  -- on the Kiha85), and a route may run any of them. Glass is also the one
  -- kind of part where the rule needs no judgement -- the mod brings its own
  -- windows, so no stock pane should ever be seen or walked into. Leaving one
  -- is worse than invisible: its collision stays, and a pane across a doorway
  -- is exactly what stops a player boarding.
  --
  -- Matched on the component name and on the mesh it holds, since one of the
  -- two carries the word on every class seen so far.
  --
  -- The stock running gear goes the same way, but only when the mod brought
  -- its own. Hiding a car body leaves the bogies standing -- they are separate
  -- components, which is why a gutted car looks like bare trucks on the rail
  -- -- and for a mod without bogies that is what keeps the car looking
  -- complete. The 883 ships its own, so the Kiha85's were showing through
  -- underneath it.
  local mod_has_bogies = false
  for _, mesh_name in ipairs(MESHES_BY_CAR[car] or {}) do
    if mesh_name == "bogie" then mod_has_bogies = true break end
  end

  local glassed_off = 0
  do
    local parts = call(actor, "K2_GetComponentsByClass",
      find("/Script/Engine.PrimitiveComponent"))
    for i = 1, (parts and #parts or 0) do
      local c = unwrap(parts[i])
      if ue.valid(c) then
        local name = ue.full_name(c):gsub(".*%.", ""):lower()
        local mesh = get(c, "StaticMesh")
        local mesh_name = (mesh and ue.valid(mesh))
          and ue.full_name(mesh):gsub(".*%.", ""):lower() or ""
        local is_glass = name:find("glass") or mesh_name:find("glass")
        local is_gear = mod_has_bogies and (
          name:find("bogie") or mesh_name:find("bogie")
          or name:find("wheel") or mesh_name:find("wheel")
          or name:find("daisha") or mesh_name:find("daisha"))
        if is_glass or is_gear then
          call(c, "SetVisibility", false, true)
          -- SetVisibility alone does not hold: the three interior panes were
          -- back on screen after the rebuild, so the game puts them up again
          -- of its own accord. SetHiddenInGame is the one it does not undo.
          call(c, "SetHiddenInGame", true, true)
          call(c, "SetCastShadow", false)
          -- Glass must stop blocking; the running gear only has to stop being
          -- drawn, and taking it out of the physics scene is how the car body
          -- was once left behind while its bogies drove off.
          if is_glass then call(c, "SetCollisionEnabled", 0) end
          glassed_off = glassed_off + 1
        end
      end
    end
  end
  if glassed_off > 0 then
    out(("stock glass hidden and decollided: %d component(s)"):format(glassed_off))
  end

  -- Move the stock light effects onto the mod's own lamps.
  --
  -- Switching the headlights on spawns the base train's glow discs and beams
  -- at the base train's nose. A mod's nose is somewhere else -- a different
  -- length, often a different end -- so they hang in mid-air in front of the
  -- car. They are not hidden, because they are the lighting: only their
  -- position is wrong.
  --
  -- Matched by name against the parts every stock class uses for this, and
  -- moved to the nearest lamp of the same kind that the mod declares. A car
  -- with no lamps in its manifest is left alone.
  do
    local info = nil
    for _, c in ipairs(mcars) do if c.id == car then info = c end end
    local lamps = info and info.lamps or {}
    if #lamps > 0 then
      -- front glow, far beam, tail light: the names seen on the 113/115 and
      -- the Kiha85. Each maps to the kind of mod lamp it should sit on.
      local STOCK = {
        LLit = "headlight", RLit = "headlight", FarLit = "headlight",
        LightFr = "headlight", SpotLight = "headlight",
        tail1 = "taillight", tail2 = "taillight", LightRe = "taillight",

        -- HeadLightBase and TailLightBase are deliberately NOT here.
        --
        -- They sit at X 0, Y 0, Z 0 and look like anchors that were left
        -- behind, which is exactly how they were read once -- and moving them
        -- put the headlights inside the body. They are containers: their
        -- children carry their own offsets and are already in the right
        -- place, so shifting the parent moves each child to the nose *plus*
        -- its own offset. A component at the origin is not necessarily a
        -- component in the wrong place.
      }

      local function nearest(kind, fallback)
        local best, best_gap = nil, nil
        for _, lamp in ipairs(lamps) do
          if lamp.role == kind and type(lamp.at) == "table" then
            local gap = math.abs(num(lamp.at[1]) - (fallback or 0.0))
            if not best_gap or gap < best_gap then best, best_gap = lamp, gap end
          end
        end
        return best
      end

      local moved = 0
      local parts = call(actor, "K2_GetComponentsByClass",
        find("/Script/Engine.SceneComponent"))
      for i = 1, (parts and #parts or 0) do
        local c = unwrap(parts[i])
        if ue.valid(c) then
          local short = ue.full_name(c):gsub(".*%.", "")
          local kind = STOCK[short]
          if kind then
            local here = get(c, "RelativeLocation")
            local lamp = nearest(kind, num(here and here.X))
            if lamp then
              -- Into the car's space the same way the geometry went: stretched
              -- along its length, lifted, and turned with the car.
              local x = num(lamp.at[1]) * SCALE_X
              local y = num(lamp.at[2])
              if flipped then x, y = -x, -y end
              -- Trim, because where a lamp looks right is a judgement about
              -- the model, not something the geometry settles. LAMP_SHIFT is
              -- along the car (negative = back from the nose), LAMP_RISE is
              -- height. Both are flipped with the car so a reversed cab moves
              -- the same way as seen from outside.
              local sx = LAMP_SHIFT
              if flipped then sx = -sx end
              ue.set(c, "RelativeLocation",
                { X = x + sx, Y = y, Z = num(lamp.at[3]) + lift + LAMP_RISE })
              moved = moved + 1
            end
          end
        end
      end
      if moved > 0 then
        out(("  moved %d stock light(s) onto the mod's lamps"):format(moved))
      end

      -- Where the game seats its passengers.
      --
      -- Reported because they sit crosswise: in the pattern of the *base*
      -- car's seat bays, not along this mod's side benches. The sockets
      -- cannot be the cause -- a stock car carries only cable, couple and
      -- boarding ones, measured 2026-11-01 -- so the seating comes from
      -- something still belonging to the stock car, and this says what.
      --
      -- Two candidates are printed: anything on the car whose name reads like
      -- a seat, and the passenger collision proxies, of which a measurement
      -- found exactly one per car.
      for i = 1, (parts and #parts or 0) do
        local c = unwrap(parts[i])
        if ue.valid(c) then
          local full = ue.full_name(c)
          local short = full:gsub(".*%.", "")
          local low = short:lower()
          if low:find("seat") or low:find("chair") or low:find("isu")
             or low:find("sofa") or low:find("bench") or low:find("passenger") then
            local l = get(c, "RelativeLocation")
            local hidden = get(c, "bHiddenInGame")
            out(("    seat part  %-24s %-24s X %7.1f Y %7.1f Z %7.1f  hidden=%s")
              :format(short, (full:match("^(%S+)") or "?"):gsub(".*%.", ""),
                num(l and l.X), num(l and l.Y), num(l and l.Z), tostring(hidden)))
          end
        end
      end

      -- Name every light-ish part on this car, with where it ended up.
      --
      -- Written through the loader's own log rather than probed from outside:
      -- a reflection sweep over sockets and FNames took the game down
      -- while doing exactly this kind of lookup, and the rebuild is already a
      -- place where walking this car's components is known to be safe.
      --
      -- The point is the leftovers. STOCK above only knows the names seen on
      -- the classes met so far, so a car can still have a glow disc or a beam
      -- that nothing matched -- and that one stays where the base train put
      -- it, hanging in the air in front of a nose that is no longer there.
      for i = 1, (parts and #parts or 0) do
        local c = unwrap(parts[i])
        if ue.valid(c) then
          local full = ue.full_name(c)
          local short = full:gsub(".*%.", "")
          if short:lower():find("lit") or short:lower():find("light")
             or short:lower():find("lamp") or short:lower():find("beam") then
            local l = get(c, "RelativeLocation")
            out(("    light part %-22s %-26s X %7.1f Y %7.1f Z %7.1f  %s")
              :format(short, (full:match("^(%S+)") or "?"):gsub(".*%.", ""),
                num(l and l.X), num(l and l.Y), num(l and l.Z),
                STOCK[short] and ("-> " .. STOCK[short]) or "NOT MOVED"))
          end
        end
      end
    end
  end


  -- Hiding BaseTrain propagates down its children, and the door movers sit
    -- under it -- which switched off the mod door components with it. They are
    -- made visible again here, without propagating, now that the stock parts are
    -- hidden.
    local shown = 0
    for _, c in ipairs(created) do
      if ue.valid(c) then
        call(c, "SetVisibility", true, false)
        -- Camera booms and view traces must pass straight through, or the
        -- external views get caught on the mod shell and stay inside the car.
        -- The pawn channel stays blocking, which is what carries the player.
        call(c, "SetCollisionResponseToChannel", 4, 0)   -- Camera     -> Ignore
        call(c, "SetCollisionResponseToChannel", 3, 0)   -- Visibility -> Ignore
        shown = shown + 1
      end
    end

    -- Where passengers get on and sit.
    --
    -- The base train collects these from sockets on its own stock mesh
    -- (GetAllSocketNames -> AllBoardingSocketLoc/Rot), so they describe the
    -- stock car's doorways, not the mod's. Left alone, passengers board
    -- through walls and stand where the mod has none.
    --
    -- The manifest carries the mod's own, measured from its doorways by the
    -- converter. A car without them keeps the stock sockets, which is the
    -- sensible fallback: the stock positions are at least valid for the car
    -- the game spawned.
    local seated = 0
    local mcar = nil
    for _, c in ipairs(mcars) do if c.id == car then mcar = c end end
    local sockets = mcar and mcar.boarding_sockets
    if type(sockets) == "table" and #sockets > 0 then
      local locs, rots = {}, {}
      for _, s in ipairs(sockets) do
        local l, r = s.location, s.rotation
        if type(l) == "table" and #l >= 3 then
          -- Mod space into the car's space: the same lift the body got, and
          -- the same half turn when the car is reversed.
          local x = num(l[1]) * SCALE_X
          local y = num(l[2])
          if flipped then x, y = -x, -y end
          locs[#locs + 1] = { X = x, Y = y, Z = num(l[3]) + lift }
          local yaw = (type(r) == "table" and num(r[2])) or 0.0
          if flipped then
            yaw = yaw + 180.0
            if yaw >= 180.0 then yaw = yaw - 360.0 end
          end
          rots[#rots + 1] = { Pitch = 0.0, Yaw = yaw, Roll = 0.0 }
          seated = seated + 1
        end
      end
      if seated > 0 then
        -- Guarded: writing a struct array through UE4SS is the operation that
        -- has faulted on this build before, and a missing boarding point is a
        -- far smaller problem than a crash.
        local ok = pcall(function()
          ue.set(actor, "AllBoardingSocketLoc", locs)
          ue.set(actor, "AllBoardingSocketRot", rots)
        end)
        if not ok then
          out("  could not write the boarding sockets; keeping the stock ones")
          seated = 0
        end
      end
    end

    out(("car %d  %-12s %s lift %5.1f  %2d sections  %2d textured  %2d glass  %d doors  %d shown  %d boarding  %d hulls")
      :format(i, car, flipped and "FLIP" or "    ", lift, sec, tex, gl, attached,
        shown, seated, hulls))
  end

  if gameplay then call(gameplay, "SetGamePaused", ctx, false) end
  out("rebuild v2 done - the doors should follow the game's own animation now")


  return #report > 0 and report or nil
end

return rebuild
