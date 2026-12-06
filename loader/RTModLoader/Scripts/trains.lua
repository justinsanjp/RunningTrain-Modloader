--- Puts a mod's geometry onto a train the game spawned.
---
--- The approach, and why:
---
--- `PyBP_Base_Train` already implements the whole vehicle -- driving physics,
--- ATS, brake pipe, and doors driven by `DoorOpenTimeline`/`DoorCloseTimeline`
--- moving the `BaseDoorLL`/`LR`/`RL`/`RR` components over `DOOR_AnimOffset`
--- (docs/GAME_INTERNALS.md 8). None of that is worth reimplementing, and a mod
--- has no way to subclass a cooked Blueprint anyway.
---
--- So the loader spawns the game's own train, then *adds* its geometry as child
--- components of the stock ones and hides the stock meshes. A door leaf mesh
--- parented to `BaseDoorLL` inherits that component's motion, so the game's own
--- timeline slides the custom doors with no door code here at all. Nothing in
--- the stock content is modified: the class defaults are untouched and the
--- original trains still load exactly as before. Hiding applies to the spawned
--- instance only.

local config = require("config")
local log = require("log")
local rtmesh = require("rtmesh")
local ue = require("ue")

local trains = {}

-- Child components the loader creates are given this prefix so they can always
-- be told apart from the game's own.
local COMPONENT_PREFIX = "RTM_"

local PROCEDURAL_MESH_CLASS = "/Script/ProceduralMeshComponent.ProceduralMeshComponent"

-- Every stock mesh the mod geometry replaces visually. Read off a live car: it
-- is not just the body -- roof, underframe, cab, fans, horns and the glass all
-- stay visible otherwise and poke through the mod shell.
local STOCK_MESHES_TO_HIDE = {
  "BaseTrain", "Yane", "yukashita", "BaseUntendai", "CH",
  "Car_EXT_Glass", "Car_INT_Glass",
  "Tobira_LL", "Tobira_LR", "Tobira_RL", "Tobira_RR",
  "Tobira_LL_glass", "Tobira_LR_glass", "Tobira_RL_glass", "Tobira_RR_glass",
  "SM_115Fan", "SM_115Fan1", "StaticMesh1", "StaticMesh2", "tail1", "tail2",
  "115_typhon_typhonLL", "115_typhon_typhonLR",
  "115_typhon_typhonRL", "115_typhon_typhonRR",
}

--- Hide the stock meshes on one spawned car, and stop them casting shadows.
--- Visibility alone leaves the shadow, which slides over the mod body as the
--- light moves.
function trains.hide_stock(actor)
  local hidden = 0
  for _, name in ipairs(STOCK_MESHES_TO_HIDE) do
    local c = ue.child(actor, name)
    if ue.valid(c) then
      ue.call(c, "SetVisibility", false, true)
      ue.call(c, "SetCastShadow", false)
      hidden = hidden + 1
    end
  end
  return hidden
end

local applied = setmetatable({}, { __mode = "k" })   -- actor -> true, weak keyed

--- Build the vertex arrays CreateMeshSection wants from one .rtmesh section.
--- Positions are already in Unreal units and Unreal's axes, so this is a
--- repack, not a conversion.
local function section_arrays(section)
  local vertices, normals, uvs = {}, {}, {}
  local p, n, u = section.positions, section.normals, section.uv0
  for i = 0, section.vertex_count - 1 do
    vertices[i + 1] = { X = p[i * 3 + 1], Y = p[i * 3 + 2], Z = p[i * 3 + 3] }
    normals[i + 1] = { X = n[i * 3 + 1], Y = n[i * 3 + 2], Z = n[i * 3 + 3] }
    uvs[i + 1] = { X = u[i * 2 + 1], Y = u[i * 2 + 2] }
  end
  return vertices, normals, uvs
end

--- Attach a ProceduralMeshComponent holding `mesh` under `parent`.
local IDENTITY_TRANSFORM = {
  Rotation = { X = 0.0, Y = 0.0, Z = 0.0, W = 1.0 },
  Translation = { X = 0.0, Y = 0.0, Z = 0.0 },
  Scale3D = { X = 1.0, Y = 1.0, Z = 1.0 },
}

--- Create the component the way the engine supports, and do not attach it.
---
--- Three things were established against the running game (UE 5.7.4, see
--- docs/UE4SS_FINDINGS.md):
---
---  * `SetupAttachment` and `RegisterComponent` are C++-only, not UFunctions,
---    so Lua cannot call them at all.
---  * `AddComponentByClass` is Blueprint-callable and both creates *and*
---    registers the component. That is the supported route.
---  * Attaching a freshly created component from Lua -- `K2_AttachToComponent`
---    or the C++ `AttachToComponent` -- faults in the engine
---    (EXCEPTION_ACCESS_VIOLATION reading 0x70), reproducibly.
---
--- So the component is created with bManualAttachment = false, which lets the
--- engine attach it to the actor's root through its own code path, and the
--- geometry is placed by transform instead. Door leaves then follow their stock
--- component's motion by copying its relative location (see
--- `trains.follow_doors`), which reproduces the slide without attaching.
local function create_procedural(actor, name, mesh)
  log.debug("%s: locating %s", name, PROCEDURAL_MESH_CLASS)
  local class = ue.find_object(PROCEDURAL_MESH_CLASS)
  if not class then
    return nil, "ProceduralMeshComponent class not found - the module is in the "
      .. "build but UE4SS cannot resolve the class; use the cooked profile"
  end

  log.debug("%s: AddComponentByClass (engine attaches it to the root)", name)
  local component, err = ue.call(actor, "AddComponentByClass",
    class, false, IDENTITY_TRANSFORM, false)
  if err then
    return nil, "AddComponentByClass failed: " .. tostring(err)
  end
  if not ue.valid(component) then
    return nil, "AddComponentByClass returned nothing for " .. name
  end

  for index, section in ipairs(mesh.sections) do
    log.info("%s: building arrays for section %d (%d verts, %d tris)",
      name, index, section.vertex_count, section.triangle_count)
    local t0 = os.clock()
    local vertices, normals, uvs = section_arrays(section)
    log.info("%s: arrays built in %.2fs", name, os.clock() - t0)
    log.warn("%s: CreateMeshSection_LinearColor for section %d - "
      .. "if the log stops here, this call is what crashed", name, index)
    -- Twelve parameters, confirmed from the engine's own reflection data:
    -- (SectionIndex, Vertices, Triangles, Normals, UV0, UV1, UV2, UV3,
    --  VertexColors, Tangents, bCreateCollision, bSRGBConversion).
    -- The eight-argument call this used to make was itself a crash waiting.
    local _, section_err = ue.call(component, "CreateMeshSection_LinearColor",
      index - 1, vertices, section.indices, normals, uvs,
      {}, {}, {}, {}, {}, false, false)
    if section_err then
      return nil, ("CreateMeshSection_LinearColor failed on section %d: %s")
        :format(index, section_err)
    end
    log.info("%s: section %d done (%.2fs total)", name, index, os.clock() - t0)
  end
  return component
end

--- Bind one car's meshes onto one spawned train actor.
function trains.apply_car(actor, mod, car)
  if not ue.valid(actor) then return false, "invalid actor" end
  if applied[actor] then return true end

  -- Deterministic order, body first: pairs() picks an arbitrary one, and when a
  -- step faults the log should always show the same sequence. The body is also
  -- the single most useful component to get working, so it goes first.
  local order = { "Base_CHASIS", "Car_EXT_Glass", "Car_INT_Glass",
                  "BaseDoorLL", "BaseDoorLR", "BaseDoorRL", "BaseDoorRR",
                  "BaseDoorL_LIT", "BaseDoorR_LIT" }
  local names, seen = {}, {}
  for _, candidate in ipairs(order) do
    if (car.meshes or {})[candidate] then
      names[#names + 1] = candidate
      seen[candidate] = true
    end
  end
  for candidate in pairs(car.meshes or {}) do
    if not seen[candidate] then names[#names + 1] = candidate end
  end

  -- Optional narrowing: with `mesh_components = Base_CHASIS` in the config only
  -- that one is attached, which is how a faulting component gets isolated.
  local only = config.get("mesh_components")
  if only and only ~= "" then
    local allowed, kept = {}, {}
    for entry in tostring(only):gmatch("[^,%s]+") do allowed[entry] = true end
    for _, candidate in ipairs(names) do
      if allowed[candidate] then kept[#kept + 1] = candidate end
    end
    log.info("mesh_components filter active: %s", table.concat(kept, ", "))
    names = kept
  end

  local bound, failed = 0, 0
  for _, component_name in ipairs(names) do
    local rel = car.meshes[component_name]
    local stock = ue.child(actor, component_name)
    if not ue.valid(stock) then
      log.warn("%s: the train has no component %s - skipping that mesh",
        mod.id, component_name)
      failed = failed + 1
    else
      local path = mod.root .. "/" .. rel
      if mod.profile == "cooked" then
        -- Real StaticMesh assets from the mod's pak: set them directly.
        local asset = ue.find_object(rel)
        if asset then
          ue.call(stock, "SetStaticMesh", asset)
          bound = bound + 1
        else
          log.warn("%s: cooked asset %s is not mounted", mod.id, rel)
          failed = failed + 1
        end
      else
        local mesh, err = rtmesh.load(path)
        if not mesh then
          log.error("%s: %s", mod.id, tostring(err))
          failed = failed + 1
        else
          local name = COMPONENT_PREFIX .. component_name
          local created, create_err = create_procedural(actor, name, mesh)
          if created then
            -- The stock mesh is hidden on this instance only; the asset and the
            -- class default are untouched.
            ue.call(stock, "SetVisibility", false, true)
            local verts, tris = rtmesh.totals(mesh)
            log.debug("%s: %s <- %s (%d verts, %d tris)",
              mod.id, component_name, rel, verts, tris)
            bound = bound + 1
          else
            log.error("%s: %s on %s", mod.id, tostring(create_err), component_name)
            failed = failed + 1
          end
        end
      end
    end
  end

  trains.apply_door_travel(actor, car)
  trains.apply_physics(actor, mod)

  applied[actor] = true
  log.info("%s: bound %d mesh(es) onto %s%s", mod.id, bound,
    tostring(car.id), failed > 0 and (", %d failed"):format(failed) or "")
  return failed == 0, nil
end

--- Tell the game how far the custom doors have to slide.
--- `DOOR_AnimOffset` is the distance the timeline moves a leaf, and the
--- converter measured it from the geometry, so a custom car with wider or
--- narrower doors still opens exactly flush.
function trains.apply_door_travel(actor, car)
  local travel
  for _, door in ipairs(car.doors or {}) do
    if type(door.travel_cm) == "number" and door.travel_cm > 0 then
      travel = math.max(travel or 0, door.travel_cm)
    end
  end
  if not travel then return end
  if ue.set(actor, "DOOR_AnimOffset", travel) then
    log.debug("DOOR_AnimOffset set to %.1f cm", travel)
  else
    log.debug("could not set DOOR_AnimOffset (%.1f cm) - doors keep the stock travel",
      travel)
  end
end

--- Apply the mod's driving constants. Each is optional; whatever is absent
--- keeps the base class value.
function trains.apply_physics(actor, mod)
  local physics = (mod.train or {}).physics
  if type(physics) ~= "table" then return end
  local set, missed = 0, {}
  for key, value in pairs(physics) do
    if ue.set(actor, key, value) then
      set = set + 1
    else
      missed[#missed + 1] = key
    end
  end
  if set > 0 then
    log.debug("%s: applied %d driving constant(s)", mod.id, set)
  end
  if #missed > 0 then
    log.debug("%s: these constants are not on the actor: %s",
      mod.id, table.concat(missed, ", "))
  end
end

--- Textures are loaded from disk the same way the game loads its own UGC
--- liveries, so nothing new has to be cooked.
function trains.load_texture(path)
  local helper = ue.find_object("/Script/Engine.Default__KismetRenderingLibrary")
  if not helper then return nil, "KismetRenderingLibrary unavailable" end
  local texture, err = ue.call(helper, "ImportFileAsTexture2D", nil, path)
  if not ue.valid(texture) then
    return nil, err or ("ImportFileAsTexture2D returned nothing for " .. path)
  end
  return texture
end

--- True once this actor has had a mod applied, so hooks stay idempotent.
function trains.is_applied(actor)
  return applied[actor] == true
end

function trains.forget(actor)
  applied[actor] = nil
end

trains.COMPONENT_PREFIX = COMPONENT_PREFIX

return trains
