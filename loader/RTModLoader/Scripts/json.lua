--- Minimal JSON decoder.
--- UE4SS ships no JSON library, and rtmod.json is the only thing the loader has
--- to read, so this covers exactly the subset a manifest uses.
--- Returns nil plus a message on bad input rather than raising, because a broken
--- mod must never take the whole loader down.

local json = {}

local escapes = {
  ['"'] = '"', ['\\'] = '\\', ['/'] = '/', b = '\b',
  f = '\f', n = '\n', r = '\r', t = '\t',
}

local function skip_ws(s, i)
  local _, j = s:find("^[ \n\r\t]*", i)
  return j + 1
end

local parse_value

local function parse_string(s, i)
  -- i points at the opening quote
  local out, pos = {}, i + 1
  while true do
    local c = s:sub(pos, pos)
    if c == "" then
      return nil, "unterminated string"
    elseif c == '"' then
      return table.concat(out), pos + 1
    elseif c == "\\" then
      local esc = s:sub(pos + 1, pos + 1)
      if esc == "u" then
        local hex = s:sub(pos + 2, pos + 5)
        local code = tonumber(hex, 16)
        if not code then return nil, "bad \\u escape" end
        out[#out + 1] = utf8.char(code)
        pos = pos + 6
      else
        local mapped = escapes[esc]
        if not mapped then return nil, "bad escape \\" .. esc end
        out[#out + 1] = mapped
        pos = pos + 2
      end
    else
      out[#out + 1] = c
      pos = pos + 1
    end
  end
end

local function parse_number(s, i)
  local text = s:match("^-?%d+%.?%d*[eE]?[-+]?%d*", i)
  if not text or text == "" then return nil, "bad number" end
  local value = tonumber(text)
  if not value then return nil, "bad number " .. text end
  return value, i + #text
end

local function parse_array(s, i)
  local out, pos = {}, skip_ws(s, i + 1)
  if s:sub(pos, pos) == "]" then return out, pos + 1 end
  while true do
    local value, nxt = parse_value(s, pos)
    if value == nil and type(nxt) == "string" then return nil, nxt end
    out[#out + 1] = value
    pos = skip_ws(s, nxt)
    local c = s:sub(pos, pos)
    if c == "]" then return out, pos + 1 end
    if c ~= "," then return nil, "expected , or ] at " .. pos end
    pos = skip_ws(s, pos + 1)
  end
end

local function parse_object(s, i)
  local out, pos = {}, skip_ws(s, i + 1)
  if s:sub(pos, pos) == "}" then return out, pos + 1 end
  while true do
    if s:sub(pos, pos) ~= '"' then return nil, "expected a key at " .. pos end
    local key, nxt = parse_string(s, pos)
    if key == nil then return nil, nxt end
    pos = skip_ws(s, nxt)
    if s:sub(pos, pos) ~= ":" then return nil, "expected : at " .. pos end
    local value, after = parse_value(s, skip_ws(s, pos + 1))
    if value == nil and type(after) == "string" then return nil, after end
    out[key] = value
    pos = skip_ws(s, after)
    local c = s:sub(pos, pos)
    if c == "}" then return out, pos + 1 end
    if c ~= "," then return nil, "expected , or } at " .. pos end
    pos = skip_ws(s, pos + 1)
  end
end

parse_value = function(s, i)
  local c = s:sub(i, i)
  if c == "{" then return parse_object(s, i) end
  if c == "[" then return parse_array(s, i) end
  if c == '"' then return parse_string(s, i) end
  if c == "t" then
    if s:sub(i, i + 3) == "true" then return true, i + 4 end
    return nil, "bad literal at " .. i
  end
  if c == "f" then
    if s:sub(i, i + 4) == "false" then return false, i + 5 end
    return nil, "bad literal at " .. i
  end
  if c == "n" then
    -- JSON null becomes the sentinel below, so a present-but-null field is
    -- distinguishable from a missing one.
    if s:sub(i, i + 3) == "null" then return json.null, i + 4 end
    return nil, "bad literal at " .. i
  end
  if c:match("[%-%d]") then return parse_number(s, i) end
  return nil, "unexpected character " .. (c == "" and "<eof>" or c) .. " at " .. i
end

json.null = setmetatable({}, { __tostring = function() return "null" end })

--- Decode a JSON document. Returns value, or nil plus a message.
function json.decode(text)
  if type(text) ~= "string" then return nil, "expected a string" end
  local value, rest = parse_value(text, skip_ws(text, 1))
  if value == nil and type(rest) == "string" then return nil, rest end
  local tail = skip_ws(text, rest)
  if tail <= #text then
    return nil, "trailing content at " .. tail
  end
  return value
end

--- Read and decode a file. Returns value, or nil plus a message.
function json.decode_file(path)
  local fh, err = io.open(path, "rb")
  if not fh then return nil, err or ("cannot open " .. path) end
  local text = fh:read("a")
  fh:close()
  -- Tolerate a UTF-8 BOM; text editors on Windows add one freely.
  text = text:gsub("^\239\187\191", "")
  return json.decode(text)
end

return json
