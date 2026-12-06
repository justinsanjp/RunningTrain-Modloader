--- Reader for the `.rtmesh` files the converter writes.
---
--- The arrays come out in exactly the order
--- `UProceduralMeshComponent::CreateMeshSection` wants, so no per-vertex work
--- happens here beyond the unpack itself. Index arrays are converted from the
--- file's 0-based values to the 0-based values the engine also expects, so they
--- pass through untouched -- only Lua's own 1-based table indexing differs.
---
--- Format: the header and section layout are written out in
--- docs/MOD_FORMAT.md, and the constants below are the whole of it.

local rtmesh = {}

local MAGIC = "RTMS"
local VERSION = 1
local FLAG_UNREAL_UNITS = 1

-- Guard rails: a corrupt header must not make the loader allocate wildly.
local MAX_SECTIONS = 256
local MAX_VERTS_PER_SECTION = 4000000

local function read_all(path)
  local fh, err = io.open(path, "rb")
  if not fh then return nil, err or ("cannot open " .. path) end
  local data = fh:read("a")
  fh:close()
  if not data or #data == 0 then return nil, "empty file" end
  return data
end

--- Load a .rtmesh. Returns { sections = {...}, flags = n }, or nil plus a message.
--- Each section is
---   { name, material, vertex_count, triangle_count,
---     positions = {x,y,z,...}, normals = {...}, uv0 = {u,v,...}, indices = {...} }
function rtmesh.load(path)
  local data, err = read_all(path)
  if not data then return nil, err end
  if #data < 32 then return nil, "file too short to hold a header" end

  local magic = data:sub(1, 4)
  if magic ~= MAGIC then
    return nil, ("not a .rtmesh (magic %q)"):format(magic)
  end
  local version, flags, section_count = string.unpack("<III", data, 5)
  if version ~= VERSION then
    return nil, ("unsupported .rtmesh version %d (this loader reads %d)")
      :format(version, VERSION)
  end
  if section_count < 0 or section_count > MAX_SECTIONS then
    return nil, ("implausible section count %d"):format(section_count)
  end

  -- 4 magic + 3*4 fields + 16 reserved
  local pos = 33
  local sections = {}

  for s = 1, section_count do
    local name, material
    name, pos = rtmesh._read_string(data, pos)
    if not name then return nil, ("section %d: %s"):format(s, material or "bad name") end
    material, pos = rtmesh._read_string(data, pos)
    if not material then return nil, ("section %d: bad material name"):format(s) end

    local vertex_count, triangle_count = string.unpack("<II", data, pos)
    pos = pos + 8
    if vertex_count > MAX_VERTS_PER_SECTION then
      return nil, ("section %d: implausible vertex count %d"):format(s, vertex_count)
    end

    local needed = vertex_count * 3 * 4 * 2   -- positions + normals
                 + vertex_count * 2 * 4       -- uv0
                 + triangle_count * 3 * 4     -- indices
    if pos + needed - 1 > #data then
      return nil, ("section %d: truncated (needs %d more bytes)"):format(s, needed)
    end

    local section = {
      name = name,
      material = material,
      vertex_count = vertex_count,
      triangle_count = triangle_count,
    }
    section.positions, pos = rtmesh._read_floats(data, pos, vertex_count * 3)
    section.normals, pos = rtmesh._read_floats(data, pos, vertex_count * 3)
    section.uv0, pos = rtmesh._read_floats(data, pos, vertex_count * 2)
    section.indices, pos = rtmesh._read_uints(data, pos, triangle_count * 3)

    for i = 1, #section.indices do
      local idx = section.indices[i]
      if idx < 0 or idx >= vertex_count then
        return nil, ("section %d: index %d out of range"):format(s, idx)
      end
    end
    sections[s] = section
  end

  if pos - 1 ~= #data then
    return nil, ("%d trailing byte(s)"):format(#data - (pos - 1))
  end
  return { sections = sections, flags = flags }
end

function rtmesh.is_unreal_units(mesh)
  return (mesh.flags & FLAG_UNREAL_UNITS) ~= 0
end

function rtmesh.totals(mesh)
  local verts, tris = 0, 0
  for _, s in ipairs(mesh.sections) do
    verts = verts + s.vertex_count
    tris = tris + s.triangle_count
  end
  return verts, tris
end

-- --- primitives ------------------------------------------------------------

function rtmesh._read_string(data, pos)
  if pos + 1 > #data then return nil, "truncated string length" end
  local length = string.unpack("<H", data, pos)
  pos = pos + 2
  if pos + length - 1 > #data then return nil, "truncated string body" end
  return data:sub(pos, pos + length - 1), pos + length
end

-- Unpacking a whole car-sized array in one call would return hundreds of
-- thousands of values and overflow Lua's stack, so runs are read in blocks:
-- still far cheaper than one unpack per element, and bounded.
local CHUNK = 4096

-- Lua's string.unpack has no repeat count (unlike Python's struct), so a run is
-- described by repeating the option. The full-chunk format is built once.
local function run_format(code, n)
  return "<" .. string.rep(code, n)
end

local function read_run(data, pos, count, code, element_size)
  local out = {}
  local full_format = run_format(code, CHUNK)
  local written = 0
  local remaining = count
  while remaining > 0 do
    local n = remaining < CHUNK and remaining or CHUNK
    local format = n == CHUNK and full_format or run_format(code, n)
    local values = { string.unpack(format, data, pos) }
    values[#values] = nil             -- string.unpack appends the next position
    for i = 1, n do
      out[written + i] = values[i]
    end
    written = written + n
    pos = pos + n * element_size
    remaining = remaining - n
  end
  return out, pos
end

function rtmesh._read_floats(data, pos, count)
  if count == 0 then return {}, pos end
  return read_run(data, pos, count, "f", 4)
end

function rtmesh._read_uints(data, pos, count)
  if count == 0 then return {}, pos end
  return read_run(data, pos, count, "I4", 4)
end

return rtmesh
