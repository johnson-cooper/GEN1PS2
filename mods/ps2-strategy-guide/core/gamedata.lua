-- Read-only access to the guide index, the player's progress and the engine's own map, encounter, trainer and item data.
-- Nothing here writes to the game or the save.
local mod, use = ...
local R = use("render")
local W = use("wild")

local D = {}

-- ---------------------------------------------------------------- index ----

-- data/index.txt:  "C <n> <title>"  and  "A <id> <title> | <MAP,MAP>"
function D.loadIndex()
  local idx = { chapters = {}, articles = {}, order = {}, byMap = {}, objectives = {}, objectiveById = {} }
  local chapter
  for line in (mod:read("data/index.txt") or ""):gmatch("[^\r\n]+") do
    local n, title = line:match("^C (%d+) (.+)$")
    if n then
      chapter = { n = tonumber(n), title = title, articles = {} }
      idx.chapters[chapter.n] = chapter
    else
      local id, name, maps = line:match("^A (%S+) ([^|]-)%s*|%s*(%S*)%s*$")
      if id and chapter then
        local a = { id = id, title = name, chapter = chapter.n, maps = {}, n = #idx.order + 1 }
        for m in maps:gmatch("[^,]+") do
          a.maps[#a.maps + 1] = m
          local list = idx.byMap[m] or {}
          list[#list + 1] = a
          idx.byMap[m] = list
        end
        idx.articles[id] = a
        idx.order[#idx.order + 1] = a
        chapter.articles[#chapter.articles + 1] = a
      end
    end
  end
  -- data/objectives.txt:  id|article|R or O|label|check
  for line in (mod:read("data/objectives.txt") or ""):gmatch("[^\r\n]+") do
    local id, article, kind, label, check = line:match("^([^|#]+)|([^|]+)|([RO])|([^|]+)|([^|]*)$")
    if id and idx.articles[article] then
      local o = { id = id, article = article, required = kind == "R", label = label, check = check }
      idx.objectives[#idx.objectives + 1] = o
      idx.objectiveById[id] = o
    end
  end
  return idx
end

function D.articleSource(a)
  return mod:read(("chapters/ch%02d/%s.txt"):format(a.chapter, a.id))
end

-- ------------------------------------------------------------- progress ----

local function save(game) return game and game.save or {} end

local function owns(game, species)
  local dex = save(game).pokedex
  return dex and dex.owned and dex.owned[species] and true or false
end
D.owns = owns

local function hasItem(game, item)
  local inv = save(game).inventory
  if type(inv) ~= "table" then return false end
  local v = inv[item]
  if v then return v ~= 0 end
  for _, slot in ipairs(inv) do
    if type(slot) == "table" and (slot.id == item or slot.item == item) then return true end
  end
  return false
end

-- check expression: comma separated alternatives  f:FLAG  i:ITEM  o:SPECIES  hof.  nil = cannot be detected.
function D.check(game, expr)
  if not expr or expr == "" then return nil end
  local flags = save(game).flags or {}
  for term in expr:gmatch("[^,]+") do
    local kind, arg = term:match("^(%a):(.+)$")
    if kind == "f" and flags[arg] then return true end
    if kind == "i" and hasItem(game, arg) then return true end
    if kind == "o" and owns(game, arg) then return true end
    if term == "hof" then
      local hof = save(game).hallOfFame
      if (type(hof) == "table" and #hof > 0) or flags.EVENT_BEAT_CHAMPION_RIVAL then return true end
    end
  end
  return false
end

-- the first required objective the save shows as unfinished (nil when none); undetectable ones are skipped
function D.nextObjective(game, idx)
  for i, o in ipairs(idx.objectives) do
    if o.required and D.check(game, o.check) == false then return o, i end
  end
end

function D.progressChapter(game, idx)
  local o = D.nextObjective(game, idx)
  if o then return idx.articles[o.article].chapter end
  return #idx.chapters
end

-- ------------------------------------------------------------- location ----

function D.mapId(game)
  local ow = game and game.overworld
  if ow and ow.map and ow.map.id then return ow.map.id end
  local p = save(game).player
  return p and p.map
end

local function pick(list, chapter)
  local best = list[1]
  for _, a in ipairs(list) do
    if a.chapter <= chapter and a.chapter >= best.chapter then best = a end
  end
  return best
end

-- article covering the player's position: the map itself, its parent by name, the maps it leads to, the last town or route
function D.locate(game, idx)
  local id = D.mapId(game)
  if not id then return nil end
  local chapter = D.progressChapter(game, idx)
  local function find(m)
    if m and idx.byMap[m] then return pick(idx.byMap[m], chapter) end
  end
  local a = find(id)
  if a then return a end
  local prefix = id
  while prefix:find("_") do
    prefix = prefix:match("^(.*)_[^_]*$")
    a = find(prefix) or find(prefix .. "_CITY") or find(prefix .. "_TOWN")
    if a then return a end
  end
  local def = game.data and game.data.maps and game.data.maps[id]
  for _, w in ipairs(def and def.warps or {}) do
    a = find(w.destMap)
    if a then return a end
  end
  local out = game.overworld and game.overworld.lastOutdoor or save(game).lastOutdoor
  return find(out and out.id)
end

-- ---------------------------------------------------------------- names ----

local WORDS = { SS = "S.S.", MT = "Mt.", MR = "Mr.", POKECENTER = "Pok\195\169mon Center", POKEMON = "Pok\195\169mon", OAKS = "Oak's",
  REDS = "Red's", BLUES = "Blue's", BILLS = "Bill's", FUJIS = "Fuji's", WARDENS = "Warden's", DIGLETTS = "Diglett's",
  PSYCHICS = "Psychic's", COPYCATS = "Copycat's", CO = "Co." }

function D.mapName(id)
  local out = {}
  for word in id:gmatch("[^_]+") do
    if WORDS[word] then
      out[#out + 1] = WORDS[word]
    elseif word:match("%d") and not word:match("^ROUTE") then
      out[#out + 1] = word
    else
      out[#out + 1] = word:sub(1, 1) .. word:sub(2):lower()
    end
  end
  return table.concat(out, " ")
end

function D.monName(game, species)
  local p = game.data.pokemon and game.data.pokemon[species]
  return p and p.name or species
end

local function titled(s)
  return (s:gsub("(%u)([%u']*)", function(a, b) return a .. b:lower() end))
end

function D.itemName(game, id)
  local it = game.data.items and game.data.items[id]
  if not it then return titled((id:gsub("_", " "))) end
  local name = it.name or id
  if it.machine and it.machine.move then
    local move = game.data.moves and game.data.moves[it.machine.move]
    return name .. " " .. titled(move and move.name or it.machine.move)
  end
  return titled(name)
end

function D.monTitle(game, species) return titled(D.monName(game, species)) end

function D.className(game, class)
  local t = game.data.trainers and game.data.trainers[class]
  return titled(t and t.name or class:gsub("^OPP_", ""))
end

local function party(game, class, n)
  local t = game.data.trainers and game.data.trainers[class]
  return t and t.parties and t.parties[n]
end
D.party = party

local function teamText(game, list)
  local out = {}
  for _, m in ipairs(list or {}) do out[#out + 1] = D.monTitle(game, m.species) .. " " .. m.level end
  return table.concat(out, ", ")
end
D.teamText = teamText

-- rival parties come in threes; the player's starter choice selects one
function D.rivalOffset(game)
  local flags = save(game).flags or {}
  if flags.EVENT_CHOSE_CHARMANDER then return 0, "Charmander" end
  if flags.EVENT_CHOSE_SQUIRTLE then return 1, "Squirtle" end
  if flags.EVENT_CHOSE_BULBASAUR then return 2, "Bulbasaur" end
end

-- ------------------------------------------------------------- pictures ----

-- love.graphics.newImage keeps every path resident on this port, so the guide draws from a small fixed set
local images, imageCount, ART_CAP = {}, 0, 14
-- only the gym leaders are pictured (the same eight files every time), so resident art stays bounded across opens
local PICTURED = { OPP_BROCK = true, OPP_MISTY = true, OPP_LT_SURGE = true, OPP_ERIKA = true, OPP_KOGA = true,
  OPP_SABRINA = true, OPP_BLAINE = true, OPP_GIOVANNI = true }

function D.picture(path)
  if not path then return nil end
  local img = images[path]
  if img == nil then
    if imageCount >= ART_CAP then return nil end
    local ok, loaded = pcall(love.graphics.newImage, path)
    img = ok and loaded or false
    images[path] = img
    if ok then imageCount = imageCount + 1 end
  end
  return img or nil
end

function D.imageCount() return imageCount end

-- --------------------------------------------------------- map contents ----

local function mapDef(game, id) return game.data.maps and game.data.maps[id] end

local function where(def, x, y)
  local fx, fy = (x + 0.5) / math.max(1, def.width * 2), (y + 0.5) / math.max(1, def.height * 2)
  local v = fy < 0.34 and "north" or fy > 0.66 and "south" or ""
  local h = fx < 0.34 and "west" or fx > 0.66 and "east" or ""
  local s = v .. h
  return s == "" and "centre" or s
end

-- ----------------------------------------------------------- tab content ----

-- extras: { mons = { {species, level, how} }, gifts = { {item, where, how} }, teams = {...} } gathered from the article
function D.buildPokemon(game, article, b, extras)
  local function row(species, level, how)
    local mark = owns(game, species) and "\226\156\147" or nil
    b:mon(species, D.monTitle(game, species) .. "  Lv " .. level, how, mark)
  end
  local ctx = W.context(game)
  local function wild(list, what)
    for _, s in ipairs(list) do
      local lv = not s.lo and "?" or s.lo == s.hi and tostring(s.lo) or (s.lo .. "-" .. s.hi)
      row(s.species, lv, W.percent(s.share) .. " of " .. what .. (s.added and " (added by a mod)" or ""))
    end
  end
  if #ctx.unknown > 0 then
    b:note("warn", "These mods change encounters while you play, so what you meet may differ from the lists below: "
      .. table.concat(ctx.unknown, ", "), "MODDED ENCOUNTERS")
  end
  for _, m in ipairs(article.maps) do
    local def = mapDef(game, m)
    local statics = {}
    for _, o in ipairs(def and def.objects or {}) do
      if o.pokemon then statics[#statics + 1] = o end
    end
    local land, water = W.terrain(game, ctx, m, "grass"), W.terrain(game, ctx, m, "water")
    local rods = W.fishing(game, ctx, m)
    if land or water or #rods > 0 or #statics > 0 then
      b:heading(D.mapName(m))
      if land then
        b:sub("Walking (grass or cave floor)")
        wild(land, "encounters")
      end
      if water then
        b:sub("Surfing")
        wild(water, "encounters")
      end
      for _, rod in ipairs(rods) do
        b:sub(rod.label)
        wild(rod.rows, "bites")
      end
      for _, o in ipairs(statics) do
        row(o.pokemon, tostring(o.level or "?"), "Stationary, " .. where(def, o.x, o.y) .. " side. One chance.")
      end
    end
  end
  if #extras.mons > 0 then
    b:heading("Gifts, trades and purchases")
    for _, g in ipairs(extras.mons) do row(g[1], g[2], g[3]) end
  end
  if #b.items == 0 then b:para("No Pok\195\169mon are listed for this section.") end
end

function D.buildItems(game, article, b, extras)
  local s = save(game)
  local taken, hiddenTaken = s.itemsTaken or {}, s.hiddenTaken or {}
  local hidden = game.data.field and game.data.field.hiddenItems or {}
  for _, m in ipairs(article.maps) do
    local def = mapDef(game, m)
    local rows = { { "Item", "Where", "Got" } }
    for _, o in ipairs(def and def.objects or {}) do
      if o.item and o.item ~= "0" and o.item ~= 0 and not o.pokemon then
        rows[#rows + 1] = { D.itemName(game, o.item), where(def, o.x, o.y),
          taken[m .. "_obj_" .. o.index] and "\226\156\147" or "-" }
      end
    end
    for _, h in ipairs(def and hidden[m] or {}) do
      rows[#rows + 1] = { D.itemName(game, h.item) .. " (hidden)", where(def, h.x, h.y),
        hiddenTaken[m .. "_" .. h.x .. "_" .. h.y] and "\226\156\147" or "-" }
    end
    if #rows > 1 then
      b:heading(D.mapName(m))
      b:table(rows)
    end
  end
  if #extras.gifts > 0 then
    b:heading("Gifts and story items")
    for _, g in ipairs(extras.gifts) do
      b:sub(g[1])
      b:text(g[2] .. (g[3] and g[3] ~= "" and (": " .. g[3]) or ""), "ink", 2)
    end
  end
  if #b.items == 0 then b:para("No items are listed for this section.") end
end

function D.buildTrainers(game, article, b, extras)
  for _, team in ipairs(extras.teams) do team(b) end
  local beaten = save(game).defeatedTrainers or {}
  for _, m in ipairs(article.maps) do
    local def = mapDef(game, m)
    local rows = { { "Trainer", "Team", "Won" } }
    for _, o in ipairs(def and def.objects or {}) do
      local class = o.trainerClass
      if class and not class:match("^OPP_RIVAL") then
        rows[#rows + 1] = { D.className(game, class), teamText(game, party(game, class, o.trainerParty or 1)),
          beaten[m .. "_obj_" .. o.index] and "\226\156\147" or "-" }
      end
    end
    if #rows > 1 then
      b:heading(D.mapName(m))
      b:table(rows)
    end
  end
  if #b.items == 0 then b:para("No trainer battles are listed for this section.") end
end

-- ------------------------------------------------------ article loading ----

local function fields(arg)
  local out = {}
  for part in (arg .. "|"):gmatch("([^|]*)|") do out[#out + 1] = (part:gsub("^%s+", ""):gsub("%s+$", "")) end
  return out
end

-- builds the walkthrough text and collects what the other tabs need
function D.buildArticle(game, idx, article, b, opts)
  local extras = { mons = {}, gifts = {}, teams = {} }
  local source = D.articleSource(article)
  if not source then
    b:note("warn", "This section's file is missing. Reinstall the GEN1 Strategy Guide mod to restore it.")
    return extras
  end

  local function leaderTeam(builder, class, n, caption)
    local list = party(game, class, n)
    if not list then return end
    local rows = { { "Pok\195\169mon", "Lv" } }
    for _, m in ipairs(list) do rows[#rows + 1] = { D.monTitle(game, m.species), tostring(m.level) } end
    builder:sub(caption)
    builder:table(rows)
  end

  local h = {}
  function h.obj(builder, id)
    local o = idx.objectiveById[id]
    if o then builder:objective(o.required, o.label, opts.progress and o.check or nil) end
  end
  function h.sprite(_, arg)
    if not opts.art then return end
    local list = {}
    for name in arg:gmatch("[^,%s]+") do
      local p = game.data.pokemon and game.data.pokemon[name]
      if p then list[#list + 1] = { path = p.spriteFront, caption = D.monTitle(game, name) } end
    end
    b:art(list)
  end
  function h.leader(builder, arg)
    local class, n, name = arg:match("^(%S+)#(%d+)%s*(.*)$")
    if not class then return end
    n = tonumber(n)
    local t = game.data.trainers and game.data.trainers[class]
    name = name ~= "" and name or D.className(game, class)
    if opts.art and PICTURED[class] and t and t.pic then builder:art({ { path = t.pic, caption = name } }) end
    leaderTeam(builder, class, n, name .. "'s team")
    extras.teams[#extras.teams + 1] = function(tb) leaderTeam(tb, class, n, name) end
  end
  function h.team(builder, arg)
    local class, base, name = arg:match("^(%S+)%s+(%d+)%s*(.*)$")
    if not class then return end
    base = tonumber(base)
    local function add(tb)
      local offset, starter = D.rivalOffset(game)
      if offset then
        leaderTeam(tb, class, base + offset, (name ~= "" and name or "Rival") .. " (you chose " .. starter .. ")")
      else
        for i, choice in ipairs({ "Charmander", "Squirtle", "Bulbasaur" }) do
          leaderTeam(tb, class, base + i - 1, (name ~= "" and name or "Rival") .. " (if you chose " .. choice .. ")")
        end
      end
    end
    add(builder)
    extras.teams[#extras.teams + 1] = add
  end
  function h.shop(builder, map)
    local def = mapDef(game, map)
    local set = def and game.data.text_pointers and game.data.text_pointers[def.label]
    local rows = { { "For sale", "Price" } }
    for _, entry in pairs(set or {}) do
      if type(entry) == "table" and entry.mart then
        for _, id in ipairs(entry.mart) do
          local it = game.data.items[id]
          rows[#rows + 1] = { D.itemName(game, id), tostring(it and it.price or "?") }
        end
      end
    end
    if #rows > 1 then builder:table(rows) end
  end
  function h.map(builder, arg)
    if opts.maps and mapDef(game, arg) then builder:map(arg, D.mapName(arg)) end
  end
  function h.gift(_, arg) extras.gifts[#extras.gifts + 1] = fields(arg) end
  function h.mon(_, arg)
    local f = fields(arg)
    if f[3] then extras.mons[#extras.mons + 1] = f end
  end
  function h.see(builder, arg)
    builder:gap()
    for id in arg:gmatch("[^,%s]+") do
      local other = idx.articles[id]
      if other then builder:link(id, other.title) end
    end
  end

  -- the walkthrough's wild Pokemon come from this install's data, so other mods' changes show up in the text itself
  local wildCtx
  local function wild()
    wildCtx = wildCtx or W.context(game)
    return wildCtx
  end
  local function mapList(arg)
    local list = {}
    for m in (arg or ""):gmatch("[^,%s]+") do list[#list + 1] = m end
    return list
  end
  -- @wild [MAPS]: what can be met here, written into the walkthrough
  function h.wild(builder, arg)
    local maps = mapList(arg)
    if #maps == 0 then maps = article.maps end
    local groups = W.summary(game, wild(), maps)
    if #groups == 0 then return end
    builder:sub("Wild Pok\195\169mon here")
    local mixed = false
    for _, g in ipairs(groups) do
      mixed = mixed or g.mixed
      local parts = {}
      for _, e in ipairs(g.rows) do
        parts[#parts + 1] = D.monTitle(game, e.species) .. (g.mixed and "" or " " .. W.percent(e.share))
          .. (e.added and " (mod)" or "")
      end
      builder:bullet(g.label .. ": " .. table.concat(parts, ", ") .. ".")
    end
    if mixed then builder:text("Rates differ by area: see the Pok\195\169mon tab.", "grey") end
    if #wild().unknown > 0 then
      builder:text("These mods also change encounters as you play: " .. table.concat(wild().unknown, ", ") .. ".", "grey")
    end
  end
  -- @if SPECIES[,SPECIES] MAPS|*  keeps the next line only while all of them can be met there; @ifnot is the opposite
  local function met(arg)
    local species, maps = arg:match("^(%S+)%s+(%S+)")
    if not species then return false, false end
    local all, hidden = true, false
    for name in species:gmatch("[^,]+") do
      local found
      if maps == "*" then found = W.everywhere(game, wild())[name] ~= nil
      else found = W.on(game, wild(), name, mapList(maps)) end
      all = all and found
      hidden = hidden or W.hidden(wild(), name)
    end
    return all, hidden
  end
  h["if"] = function(_, arg) return (met(arg)) end
  function h.ifnot(_, arg)
    local found, hidden = met(arg)
    return not found and not hidden
  end
  -- @find SPECIES | other sources: one line saying where to get it
  function h.find(builder, arg)
    local f = fields(arg)
    local places, seen = {}, {}
    for _, m in ipairs(W.everywhere(game, wild())[f[1]] or {}) do
      local name = m:match("^SAFARI_ZONE") and "Safari Zone" or D.mapName((m:gsub("_B?%d+F$", "")))
      if not seen[name] then
        seen[name] = true
        places[#places + 1] = name
      end
    end
    if #places > 5 then
      for i = #places, 6, -1 do places[i] = nil end
      places[#places + 1] = "and more"
    end
    if f[2] and f[2] ~= "" then places[#places + 1] = f[2] end
    if #places == 0 then places[1] = "not found in the wild" end
    builder:bullet(D.monTitle(game, f[1]) .. ": " .. table.concat(places, ", "))
  end
  -- @missing SPECIES,...: those with no wild source, counting what evolves from a wild one without a trade
  function h.missing(builder, arg)
    local have = {}
    for species in pairs(W.everywhere(game, wild())) do have[species] = true end
    local grew = true
    while grew do
      grew = false
      for species, def in pairs(game.data.pokemon) do
        if have[species] then
          for _, evo in ipairs(def.evolutions or {}) do
            if evo.method ~= "TRADE" and evo.species and not have[evo.species] then
              have[evo.species], grew = true, true
            end
          end
        end
      end
    end
    local names = {}
    for _, species in ipairs(mapList(arg)) do
      if not have[species] and not W.hidden(wild(), species) then names[#names + 1] = D.monTitle(game, species) end
    end
    builder:gap()
    if #names == 0 then
      builder:para("Every version exclusive can be found in your game without a trade.")
    else
      builder:para("Not in the wild in your game, so trade for them: " .. table.concat(names, ", ") .. ".")
    end
  end
  b:markup(source, h)
  return extras
end

return D
