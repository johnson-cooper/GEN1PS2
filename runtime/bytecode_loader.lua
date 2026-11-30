-- Prefer precompiled (stripped) bytecode for engine modules: package.searchers entry that reads
-- <dir>/<module path>.luac and falls through to the normal source searchers when missing.
-- `read(path)` returns the file contents or nil (ps2.fs.read on the console, io.open on the host).
local M = {}
function M.install(dir, read, log)
  local hits, misses = 0, 0
  local function searcher(name)
    local path = dir .. "/" .. name:gsub("%.", "/") .. ".luac"
    local data = read(path)
    if not data then misses = misses + 1; return nil end
    local fn, err = load(data, "=" .. name, "b")
    if not fn then
      if log then log("bytecode load failed for " .. name .. ": " .. tostring(err)) end
      return nil
    end
    hits = hits + 1
    return fn, path
  end
  table.insert(package.searchers or package.loaders, 2, searcher) -- after the preload searcher
  M.stats = function() return hits, misses end
  return true
end
return M
