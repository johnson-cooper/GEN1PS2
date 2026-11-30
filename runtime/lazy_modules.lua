-- Inert stand-ins for engine modules that do nothing on this console build (Red only, no touch screen, no Discord,
-- no cloud sync, no Gen 2/3 mod layers). Every field is a function returning nil; the first use of each field
-- is logged so a real dependency is visible. Saves ~0.5-1 MB of heap. Disable with runtime/lazy.off.
local M = {}
M.NAMES = {
  "src.mods.Gen2Compat", "src.mods.Gen3Compat",
  "src.sync.SyncEngine", "src.sync.SyncBox",
  "src.core.TouchSkin", "src.core.TouchControls",
  "src.core.DiscordPresence",
}
function M.install(log)
  M.used = {}
  for _, name in ipairs(M.NAMES) do
    local stub = {}
    setmetatable(stub, {
      __index = function(t, k)
        local key = name .. "." .. tostring(k)
        if not M.used[key] then M.used[key] = true; if log then log("null module used: " .. key) end end
        return function() return nil end
      end,
    })
    package.preload[name] = function() return stub end
  end
  return true
end
return M
