--- Logging with a file sink.
---
--- UE4SS's own console scrolls fast and is gone after a crash, so every line
--- also goes to RTModLoader.log next to the Mods folder. When a mod does not
--- show up in game, that file is the first thing to read.

local log = {}

local PREFIX = "[RTModLoader] "
local file           -- lazily opened; nil if the path is not writable
local file_path
local level_order = { debug = 10, info = 20, warn = 30, error = 40 }
local threshold = 20

function log.open(path)
  file_path = path
  local fh = io.open(path, "w")
  if not fh then
    print(PREFIX .. "warn  cannot write " .. tostring(path) .. "; console only\n")
    return false
  end
  file = fh
  return true
end

function log.set_level(name)
  threshold = level_order[name] or threshold
end

local function emit(level, message)
  if (level_order[level] or 20) < threshold then return end
  local line = ("%s%-5s %s"):format(PREFIX, level, message)
  -- UE4SS's print needs the newline; io.write does not add one either.
  print(line .. "\n")
  if file then
    file:write(os.date("%H:%M:%S "), line, "\n")
    file:flush()
  end
end

function log.debug(fmt, ...) emit("debug", select("#", ...) > 0 and fmt:format(...) or fmt) end
function log.info(fmt, ...) emit("info", select("#", ...) > 0 and fmt:format(...) or fmt) end
function log.warn(fmt, ...) emit("warn", select("#", ...) > 0 and fmt:format(...) or fmt) end
function log.error(fmt, ...) emit("error", select("#", ...) > 0 and fmt:format(...) or fmt) end

function log.path()
  return file_path
end

--- Run `fn`, log and swallow any error. A broken mod must not stop the loader,
--- and an error thrown inside a UE4SS hook would otherwise reach the engine.
function log.guard(what, fn, ...)
  local ok, result = pcall(fn, ...)
  if not ok then
    log.error("%s failed: %s", what, tostring(result))
    return nil
  end
  return result
end

return log
