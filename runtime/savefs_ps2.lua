-- Persistent save backend for the PS2 port.
-- The engine's saves/options are plain Lua text files written through love.filesystem (save.lua, .bak/.tmp
-- recovery copies, options.lua, saves/<version>/...). This module gives love.filesystem a real, persistent
-- location: the memory card (mc0:/POKERED) when it works, else a host folder (dev builds), and keeps an
-- in-memory index of what exists so reads of game assets never touch the card.
-- Based on the Pokemon Gen 1 Recompilation Project by BOIS CLUB GAMES, LLC.
local M = {}

local fs = ps2.fs
local log = ps2.log

local CANDIDATES = { "mc0:/POKERED", "host:saves" }

local function probe(rootPath)
  -- create the folder and prove we can write, read back and delete a file there
  local okDir, errno = fs.mkdir(rootPath)
  if not okDir then return false, "mkdir failed (" .. tostring(errno) .. ")" end
  -- write (not delete) a marker file: deleting is unreliable on some devices (PCSX2 host:), and the marker
  -- doubles as a "this folder is ours" tag. Rewriting an existing marker also proves overwrite works.
  local probePath = rootPath .. "/pokered_probe.txt"
  local okW, errW = fs.write(probePath, "ps2save-probe")
  if not okW then return false, "write failed: " .. tostring(errW) end
  local back = fs.read(probePath)
  if back ~= "ps2save-probe" then return false, "read-back mismatch" end
  return true
end

function M.install(love, preferred, assetRoot)
  local root
  local list = {}
  if preferred then list[#list + 1] = preferred end
  for _, c in ipairs(CANDIDATES) do list[#list + 1] = c end
  -- booted from USB/MMCE/etc. with no memory card: keep saves in a saves/ folder next to the ELF
  if assetRoot and assetRoot ~= "" and assetRoot:sub(1, 5) ~= "host:" then list[#list + 1] = assetRoot .. "/saves" end
  for _, cand in ipairs(list) do
    local ok, why = probe(cand)
    log("save root candidate " .. cand .. ": " .. (ok and "OK" or ("unusable: " .. tostring(why))))
    if ok then root = cand; break end
  end
  if not root then
    log("SAVING DISABLED: no writable save location")
    M.root = nil
    return false
  end
  M.root = root
  local hostRoot = root:sub(1, 5) == "host:"

  -- index of relative path -> { kind = "file"|"dir", size = n }
  local index = {}
  local function scan(rel)
    local full = rel == "" and root or (root .. "/" .. rel)
    local names = fs.list(full)
    if not names then return end
    for _, n in ipairs(names) do
      local r = rel == "" and n or (rel .. "/" .. n)
      local kind, size = fs.stat(root .. "/" .. r)
      if kind == "dir" then index[r] = { kind = "dir" }; scan(r)
      elseif kind == "file" and (size or 0) > 0 then index[r] = { kind = "file", size = size } end -- size 0 = tombstone
    end
  end
  scan("")
  local count = 0
  for _ in pairs(index) do count = count + 1 end
  log("save index: " .. count .. " existing entries under " .. root)

  local function norm(name)
    name = tostring(name or ""):gsub("\\", "/"):gsub("^/+", ""):gsub("/+$", "")
    return name
  end
  local function parentOf(name) return name:match("^(.*)/[^/]*$") end

  local function mkdirs(rel)
    local cur = ""
    for part in rel:gmatch("[^/]+") do
      cur = cur == "" and part or (cur .. "/" .. part)
      if not index[cur] then
        local ok = fs.mkdir(root .. "/" .. cur)
        if not ok then return false end
        index[cur] = { kind = "dir" }
      end
    end
    return true
  end

  -- memory card: the BIOS save browser needs icon.sys + the icon model inside the save folder
  if root:sub(1, 4) == "mc0:" and assetRoot then
    for _, name in ipairs({ "icon.sys", "pokered.icn" }) do
      local src = fs.read(assetRoot .. "/runtime/card/" .. name)
      if src and (not index[name] or index[name].size ~= #src) then
        local okI, errI = fs.write(root .. "/" .. name, src)
        if okI then index[name] = { kind = "file", size = #src } end
        log("memory card icon file " .. name .. ": " .. (okI and "written" or ("FAILED: " .. tostring(errI))))
      end
    end
  end

  local FS = love.filesystem
  local prevRead, prevGetInfo, prevItems = FS.read, FS.getInfo, FS.getDirectoryItems
  local prevRemove, prevLoad = FS.remove, FS.load

  -- Read-only overlay for game files and mods (the engine reads "mods/..." and "assets/...", "data/..." through
  -- love.filesystem). Virtual "mods/..." maps to the mods folder; everything else to the game folder.
  if assetRoot then
    local function physical(name)
      name = norm(name)
      if name == "mods" or name:sub(1, 5) == "mods/" then return assetRoot .. "/" .. name end
      return assetRoot .. "/upstream/" .. name
    end
    FS.__physical = physical
    local stubRead, stubInfo, stubItems = prevRead, prevGetInfo, prevItems
    prevRead = function(name, size)
      local d, e = stubRead(name, size)
      if d then return d, e end
      d = fs.read(physical(name))
      if d and size then d = d:sub(1, size) end
      if d then return d end
      return nil, "file not found: " .. tostring(name)
    end
    prevLoad = function(name, ...)
      local d = prevRead(name)
      if not d then return nil, "file not found: " .. tostring(name) end
      return load(d, "@" .. norm(name))
    end
    local ovInfo = {} -- overlay stat cache (game files do not change at runtime); false = known missing
    prevGetInfo = function(name, filter)
      local info = stubInfo(name, filter)
      if info then return info end
      local key = norm(name)
      local c = ovInfo[key]
      if c == nil then
        local kind, size = fs.stat(physical(name))
        c = kind and { type = (kind == "dir") and "directory" or "file", size = size } or false
        ovInfo[key] = c
      end
      if not c then return nil end
      if filter and filter ~= c.type then return nil end
      return { type = c.type, size = c.size }
    end
    prevItems = function(name)
      local out, seen = {}, {}
      for _, n in ipairs(stubItems(name) or {}) do if not seen[n] then seen[n] = true; out[#out + 1] = n end end
      for _, n in ipairs(fs.list(physical(name)) or {}) do if not seen[n] then seen[n] = true; out[#out + 1] = n end end
      return out
    end
  end

  FS.getSaveDirectory = function() return root end
  FS.createDirectory = function(name)
    name = norm(name)
    if name == "" then return true end
    return mkdirs(name)
  end
  FS.write = function(name, data)
    name = norm(name)
    if type(data) == "table" and data.contents then data = data.contents end
    data = tostring(data)
    local parent = parentOf(name)
    if parent and not mkdirs(parent) then return false, "cannot create directory " .. parent end
    local full = root .. "/" .. name
    local ok, err = fs.write(full, data)
    if not ok then
      -- some devices (PCSX2 host:) refuse to reopen a file right after it was deleted: clear it and retry once
      if not hostRoot then fs.remove(full) end
      ok, err = fs.write(full, data)
    end
    if not ok then return false, err end
    index[name] = { kind = "file", size = #data }
    return true
  end
  FS.append = function(name, data)
    name = norm(name)
    local parent = parentOf(name)
    if parent and not mkdirs(parent) then return false, "cannot create directory " .. parent end
    local ok, err = fs.append(root .. "/" .. name, tostring(data))
    if not ok then return false, err end
    local e = index[name] or { kind = "file", size = 0 }
    e.size = (e.size or 0) + #tostring(data)
    index[name] = e
    return true
  end
  FS.read = function(name, size)
    local key = norm(name)
    local e = index[key]
    if e and e.kind == "file" then
      local data, err = fs.read(root .. "/" .. key)
      if data and size then data = data:sub(1, size) end
      return data, err
    end
    return prevRead(name, size)
  end
  FS.load = function(name, ...)
    local key = norm(name)
    local e = index[key]
    if e and e.kind == "file" then
      local data = fs.read(root .. "/" .. key)
      if not data then return nil, "cannot read " .. key end
      return load(data, "@" .. key)
    end
    return prevLoad(name, ...)
  end
  FS.getInfo = function(name, filter)
    local key = norm(name)
    local e = index[key]
    if e then
      local t = e.kind == "dir" and "directory" or "file"
      if filter and filter ~= t then return nil end
      return { type = t, size = e.size }
    end
    return prevGetInfo(name, filter)
  end
  FS.remove = function(name)
    local key = norm(name)
    local e = index[key]
    if e then
      local full = root .. "/" .. key
      if hostRoot and e.kind == "file" then
        -- PCSX2's host: cannot delete reliably (it can turn the name into a directory): leave a zero-length tombstone
        local ok = fs.write(full, "")
        if ok then index[key] = nil end
        return ok
      end
      local ok = fs.remove(full)
      if ok then index[key] = nil end
      return ok
    end
    return prevRemove(name)
  end
  FS.getDirectoryItems = function(name)
    local key = norm(name)
    local seen, items = {}, {}
    local prefix = key == "" and "" or (key .. "/")
    for r in pairs(index) do
      if r:sub(1, #prefix) == prefix then
        local rest = r:sub(#prefix + 1)
        local child = rest:match("^([^/]+)")
        if child and not seen[child] then seen[child] = true; items[#items + 1] = child end
      end
    end
    for _, child in ipairs(prevItems(name) or {}) do
      if not seen[child] then seen[child] = true; items[#items + 1] = child end
    end
    table.sort(items)
    return items
  end
  return true
end

return M
