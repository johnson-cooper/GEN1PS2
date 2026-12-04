-- What can actually appear on a map in THIS install: the merged encounter tables (so content patches from other mods count),
-- the encounter.table preview hook, and the roll-time substitutions Gen1WildQOL's "All 151" publishes in its exports.
-- Read-only: it never rolls, never touches the RNG and never writes to the game, the save or another mod.
local mod = ...

local W = {}

local VANILLA_BUCKETS = { 51, 102, 141, 166, 191, 216, 229, 242, 253, 256 }
local SCALE = 10000 -- All 151 weights are parts per 10000
local HOOKS = { "encounter.roll", "encounter.species", "encounter.fishing", "encounter.table" }
local RODS = { { "OLD_ROD", "Old Rod" }, { "GOOD_ROD", "Good Rod" }, { "SUPER_ROD", "Super Rod" } }

local function engine(name)
  local ok, m = pcall(require, name)
  if ok and type(m) == "table" then return m end
end

local function find(id)
  if type(mod.find) ~= "function" then return nil end
  local ok, handle = pcall(mod.find, id)
  if ok and type(handle) == "table" and type(handle.exports) == "table" then return handle.exports end
end

-- the All 151 spawn layer, bundled in Gen1WildQOL or installed on its own: returns its exports and the owning mod id
local function all151()
  local bundle = find("gen1_wild_qol")
  local feature = bundle and type(bundle.features) == "table" and bundle.features.gen151
  local ex = type(feature) == "table" and feature.exports
  if type(ex) == "table" and ex.enabled == true and type(ex.rows) == "table" then return ex, "gen1_wild_qol" end
  for _, id in ipairs({ "Gen151", "gen151" }) do
    ex = find(id)
    if ex and ex.enabled == true and type(ex.rows) == "table" then return ex, id end
  end
end

-- gathered once per page build
function W.context(game)
  local ctx = { buckets = VANILLA_BUCKETS, unknown = {}, flags = game.save and game.save.flags or {} }
  local constants = game.data.constants
  if constants and type(constants.encounterBuckets) == "table" then ctx.buckets = constants.encounterBuckets end
  ctx.layer, ctx.owner = all151()
  local runtime = engine("src.mods.Runtime")
  local chains = runtime and runtime.hooks and runtime.hooks.chains
  local seen = {}
  for _, name in ipairs(HOOKS) do
    local chain = chains and chains[name]
    if chain then
      if name == "encounter.table" then ctx.tableHook = true end
      -- a preview hook describes itself; the others change rolls in ways that can only be reported unless we know the mod
      if name ~= "encounter.table" then
        for _, entry in ipairs(chain) do
          local owner = tostring(entry.owner or "another mod")
          local known = owner == ctx.owner and name ~= "encounter.species"
          if not known and not seen[owner] then
            seen[owner] = true
            ctx.unknown[#ctx.unknown + 1] = owner
          end
        end
      end
    end
  end
  ctx.modded = ctx.layer ~= nil or ctx.tableHook or #ctx.unknown > 0
  return ctx
end

local function entryFor(list, by, species)
  local e = by[species]
  if not e then
    e = { species = species, share = 0 }
    by[species] = e
    list[#list + 1] = e
  end
  return e
end

local function level(e, lv)
  if not lv then return end
  e.lo, e.hi = math.min(e.lo or lv, lv), math.max(e.hi or lv, lv)
end

local function sorted(list)
  local out = {}
  for _, e in ipairs(list) do
    if e.share > 0 then
      e.order = #out
      out[#out + 1] = e
    end
  end
  table.sort(out, function(a, b)
    if a.share ~= b.share then return a.share > b.share end
    return a.order < b.order
  end)
  return out
end

-- the substitutions that are live for one map and method, in the mod's own roll order (a gated MEW stays hidden)
local function additions(ctx, rows, mapId, field, value)
  local out = {}
  for _, row in ipairs(rows or {}) do
    local rowValue = row[field]
    if field == "method" then rowValue = rowValue == "water" and "water" or "grass" end
    local live = not row.gated or (row.gated == "mew" and ctx.flags.GEN151_MEW_FOUND == true)
    if row.map == mapId and rowValue == value and live and (row.weight or 0) > 0 then out[#out + 1] = row end
  end
  return out
end

-- applies stage two of the mod's roll to a vanilla distribution whose shares sum to 1
local function substitute(list, by, rows)
  local acc = 0
  local total = 0
  for _, row in ipairs(rows) do total = total + row.weight end
  local keep = 1 - math.min(total, SCALE) / SCALE
  for _, e in ipairs(list) do e.share = e.share * keep end
  for _, row in ipairs(rows) do
    local share = math.max(0, math.min(acc + row.weight, SCALE) - acc) / SCALE
    acc = acc + row.weight
    if share > 0 then
      local e = entryFor(list, by, row.species)
      e.share = e.share + share
      e.added = true
      level(e, row.level)
      if not row.level then
        for _, lv in ipairs(row.levels or {}) do level(e, lv) end
      end
    end
  end
end

-- kind "grass" (grass and cave floors) or "water": array of {species, lo, hi, share 0..1, added}, most common first
function W.terrain(game, ctx, mapId, kind)
  local def = game.data.encounters and game.data.encounters[mapId]
  local t = def and def[kind]
  if not (t and t.slots and #t.slots > 0 and (t.rate or 1) > 0) then return nil end
  local layered = false
  if ctx.layer then
    for _, row in ipairs(ctx.layer.rows) do
      if row.map == mapId and (row.method == "water" and "water" or "grass") == kind then layered = row break end
    end
  end
  -- All 151 rolls its maps over the original slots with the engine's own bucket list
  local buckets = (not layered and t.buckets) or ctx.buckets
  local count = layered and layered.vanillaCount or #t.slots
  local list, by, prev, total = {}, {}, 0, 0
  for i, threshold in ipairs(buckets) do
    local slot = i <= count and t.slots[i]
    if slot and slot.species then
      local e = entryFor(list, by, slot.species)
      e.share = e.share + (threshold - prev)
      total = total + (threshold - prev)
      level(e, slot.level)
    end
    prev = threshold
  end
  if ctx.tableHook and mod.world and mod.world.effectiveEncounters then
    local ok, view = pcall(mod.world.effectiveEncounters, mod.world, mapId, kind)
    if ok and type(view) == "table" and type(view.dist) == "table" then
      total = 0
      for _, e in ipairs(list) do e.share = 0 end
      local extra = {}
      for species in pairs(view.dist) do
        if not by[species] then extra[#extra + 1] = species end
      end
      table.sort(extra)
      for _, species in ipairs(extra) do entryFor(list, by, species) end
      for species, weight in pairs(view.dist) do
        by[species].share = weight
        total = total + weight
      end
    end
  end
  if total <= 0 then return nil end
  for _, e in ipairs(list) do e.share = e.share / total end
  if layered then substitute(list, by, additions(ctx, ctx.layer.rows, mapId, "method", kind)) end
  return sorted(list)
end

-- array of {label, rows} for the rods worth listing here: the Super Rod's own group, plus any rod a mod substitutes into
function W.fishing(game, ctx, mapId)
  local out = {}
  local field = game.data.field or {}
  local rodDefs = field.fishing or {}
  for _, rod in ipairs(RODS) do
    local id = rod[1]
    local added = ctx.layer and additions(ctx, ctx.layer.fishing, mapId, "rod", id) or {}
    local def = rodDefs[id]
    local pool
    if def and def.pool then
      pool = def.pool
    elseif def and def.perMap then
      pool = field[def.perMap] and field[def.perMap][mapId]
    elseif def and def.always then
      pool = { def.always }
    elseif id == "SUPER_ROD" then
      pool = field.superRod and field.superRod[mapId]
    end
    -- Old and Good Rod catches are the same everywhere, so they are only worth a table where something differs
    if pool and (#added > 0 or id == "SUPER_ROD") then
      local list, by = {}, {}
      local n = math.min(#pool, 4) -- the engine's bite roll can only reach four entries
      for i = 1, n do
        local e = entryFor(list, by, pool[i].species)
        e.share = e.share + 1 / n
        level(e, pool[i].level)
      end
      substitute(list, by, added)
      if #list > 0 then out[#out + 1] = { label = rod[2], rows = sorted(list) } end
    end
  end
  return out
end

-- cheap test for "is there anything to list for this map"
function W.has(game, mapId)
  local def = game.data.encounters and game.data.encounters[mapId]
  local field = game.data.field
  return (def and (def.grass or def.water) or field and field.superRod and field.superRod[mapId]) and true or false
end

-- the methods of several maps together: {label, rows, mixed}; shares are only meaningful while every map agrees
function W.summary(game, ctx, maps)
  local groups, byLabel = {}, {}
  local function take(label, list)
    if not list or #list == 0 then return end
    local sig = {}
    for _, e in ipairs(list) do sig[#sig + 1] = e.species .. ":" .. math.floor(e.share * 1000 + 0.5) end
    sig = table.concat(sig, ",")
    local g = byLabel[label]
    if not g then
      g = { label = label, rows = {}, by = {}, sig = sig, mixed = false }
      byLabel[label] = g
      groups[#groups + 1] = g
    elseif g.sig ~= sig then
      g.mixed = true
    end
    for _, e in ipairs(list) do
      local have = entryFor(g.rows, g.by, e.species)
      have.share = math.max(have.share, e.share)
      have.added = have.added or e.added
    end
  end
  for _, m in ipairs(maps) do
    take("On foot", W.terrain(game, ctx, m, "grass"))
    take("Surfing", W.terrain(game, ctx, m, "water"))
    for _, rod in ipairs(W.fishing(game, ctx, m)) do take(rod.label, rod.rows) end
  end
  for _, g in ipairs(groups) do g.rows = sorted(g.rows) end
  return groups
end

-- can this species be met on any of these maps right now?
function W.on(game, ctx, species, maps)
  for _, g in ipairs(W.summary(game, ctx, maps)) do
    for _, e in ipairs(g.rows) do
      if e.species == species then return true end
    end
  end
  return false
end

-- species -> list of map ids where it can be met anywhere in this install (an empty list: only by Old or Good Rod).
-- Built at most once per page build.
function W.everywhere(game, ctx)
  if ctx.index then return ctx.index end
  local maps, seen = {}, {}
  local function note(m)
    if not seen[m] then
      seen[m] = true
      maps[#maps + 1] = m
    end
  end
  local field = game.data.field or {}
  for m in pairs(game.data.encounters or {}) do note(m) end
  for m in pairs(field.superRod or {}) do note(m) end
  table.sort(maps)
  local index = {}
  for _, def in pairs(field.fishing or {}) do
    if def.always then index[def.always.species] = {} end
    for _, slot in ipairs(def.pool or {}) do index[slot.species] = {} end
  end
  for _, m in ipairs(maps) do
    for _, g in ipairs(W.summary(game, ctx, { m })) do
      for _, e in ipairs(g.rows) do
        local list = index[e.species] or {}
        index[e.species] = list
        if list[#list] ~= m then list[#list + 1] = m end
      end
    end
  end
  ctx.index = index
  return index
end

-- true when a mod has a route for the species that is not open yet (it must be neither listed nor denied)
function W.hidden(ctx, species)
  for _, rows in ipairs({ ctx.layer and ctx.layer.rows or {}, ctx.layer and ctx.layer.fishing or {} }) do
    for _, row in ipairs(rows) do
      if row.species == species and row.gated then return true end
    end
  end
  return false
end

function W.percent(share)
  local p = math.floor(share * 100 + 0.5)
  return p < 1 and "under 1%" or p .. "%"
end

return W
