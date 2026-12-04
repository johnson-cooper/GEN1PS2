-- Desktop test harness: runs the mod's real code against the real extracted game data with a stub love.graphics and mod API.
-- Run from the project's upstream/ folder:  ..\build\host\lua54f.exe ../mods/ps2-strategy-guide/tests/run.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local MOD = (arg[0]:gsub("\\", "/"):match("^(.*)/tests/[^/]*$")) or "../mods/ps2-strategy-guide"

local failures, checks = {}, 0
local function check(cond, what)
  checks = checks + 1
  if not cond then
    failures[#failures + 1] = what
    if #failures <= 40 then print("FAIL " .. what) end
  end
end

local function readFile(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local s = f:read("a")
  f:close()
  return s
end

-- ---------------------------------------------------------- love stub ----
local stats = { rects = 0, draws = 0, glyphs = 0, maxFrameRects = 0, maxFrameGlyphs = 0, images = {}, batches = 0, depth = 0 }
local frame = { rects = 0, glyphs = 0, over = nil }
local function pngSize(path)
  local s = readFile(path)
  if not s or s:sub(2, 4) ~= "PNG" then return nil end
  return (">I4"):unpack(s, 17), (">I4"):unpack(s, 21)
end

love = { graphics = {} }
local g = love.graphics
function g.push() stats.depth = stats.depth + 1 end
function g.pop() stats.depth = stats.depth - 1 end
function g.scale() end
function g.translate() end
function g.setColor(r, gg, b) check(r and gg and b, "setColor with nil") end
function g.rectangle(mode, x, y, w, h)
  assert(mode == "fill" and x and y and w and h and w >= 0 and h >= 0, "bad rectangle")
  frame.rects = frame.rects + 1
end
function g.draw(what)
  stats.draws = stats.draws + 1
  if type(what) == "table" and what.isBatch then frame.glyphs = frame.glyphs + what.n end
end
function g.newQuad(x, y, w, h) return { x = x, y = y, w = w, h = h } end
function g.newImage(path)
  local w, h = pngSize(path)
  if not w then w, h = pngSize("../" .. path) end
  assert(w, "missing image " .. tostring(path))
  stats.images[path] = w * h
  return { getDimensions = function() return w, h end }
end
function g.newSpriteBatch()
  stats.batches = stats.batches + 1
  return { isBatch = true, n = 0,
    add = function(self, quad, x, y)
      assert(quad, "glyph outside the atlas")
      self.n = self.n + 1
      if x < 0 or x > 468 then frame.over = frame.over or ("glyph at x=" .. x .. " y=" .. y) end
    end,
    clear = function(self) self.n = 0 end,
    release = function() stats.batches = stats.batches - 1 end }
end

-- ------------------------------------------------------------ game data ----
local data = {}
for _, k in ipairs({ "maps", "encounters", "field", "trainers", "items", "pokemon", "moves", "tilesets", "text_pointers" }) do
  data[k] = require("data.generated." .. k)
end

local function newGame(save, mapId)
  local game = { data = data, save = save, speed = 0 }
  game.overworld = { map = { id = mapId }, player = { cellX = 5, cellY = 6 } }
  local states = { game.overworld }
  game.stack = {
    push = function(_, s) states[#states + 1] = s end,
    pop = function() return table.remove(states) end,
    top = function() return states[#states] end,
  }
  game.input = {
    padAction = function(_, b) return b == "triggerright" and "speedUp" or b == "triggerleft" and "speedDown" or nil end,
    isDown = function() return false end,
  }
  game._cycleSpeed = function(self, d) self.speed = self.speed + d end
  return game
end

local function newSave(flags, inventory, extra)
  local s = { flags = flags or {}, inventory = inventory or {}, pokedex = { owned = {}, seen = {} }, defeatedTrainers = {},
    itemsTaken = {}, hiddenTaken = {}, hallOfFame = {}, player = { map = "PALLET_TOWN", x = 5, y = 6 }, modData = {} }
  for k, v in pairs(extra or {}) do s[k] = v end
  return s
end

-- deep copy-free fingerprint to prove the guide never writes the save
local function fingerprint(v)
  if type(v) ~= "table" then return tostring(v) end
  local keys = {}
  for k in pairs(v) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  local out = {}
  for _, k in ipairs(keys) do out[#out + 1] = tostring(k) .. "=" .. fingerprint(v[k]) end
  return "{" .. table.concat(out, ",") .. "}"
end

-- ------------------------------------------------------------- mod stub ----
local options, optionDefaults, modSave, hooks, logged, pushed = {}, {}, {}, {}, {}, {}
local missing = {}
local mod = {
  exports = {},
  read = function(_, path)
    if missing[path] then return nil end
    return readFile(MOD .. "/" .. path)
  end,
  options = {
    define = function(_, rows) for _, r in ipairs(rows) do optionDefaults[r.key] = r.default end end,
    get = function(_, k)
      if options[k] ~= nil then return options[k] end
      return optionDefaults[k]
    end,
  },
  save = {
    get = function(_, k, d) if modSave[k] == nil then return d end return modSave[k] end,
    set = function(_, k, v) modSave[k] = v end,
  },
  hooks = { wrap = function(_, name, fn) hooks[name] = fn end },
  log = {
    info = function() end,
    warn = function(f, ...) logged[#logged + 1] = "warn " .. f:format(...) end,
    error = function(f, ...) logged[#logged + 1] = "error " .. f:format(...) end,
  },
  assets = { image = function(_, p) return love.graphics.newImage(MOD .. "/" .. p) end },
  ui = {
    PokemonIcon = { draw = function(game, summary) assert(game.data.pokemon[summary.species], "icon species") return true end },
    push = function(_, name) pushed[#pushed + 1] = name end,
    insertBefore = function(items, label, row)
      for i, it in ipairs(items) do
        if it.label == label then table.insert(items, i, row) return items end
      end
      items[#items + 1] = row
      return items
    end,
  },
}

assert(loadfile(MOD .. "/main.lua"))()(mod)

local function openGuide(game)
  local items = hooks["ui.start_menu.items"](function(_, i) return i end, game, { { label = "SAVE" }, { label = "OPTION" } })
  local row
  for _, it in ipairs(items) do if it.label == "GUIDE" then row = it end end
  if not row then return nil end
  row.onSelect()
  local top = game.stack:top()
  return top ~= game.overworld and top or nil
end

local function draw(app)
  frame.rects, frame.glyphs, frame.over = 0, 0, nil
  app:draw()
  stats.maxFrameRects = math.max(stats.maxFrameRects, frame.rects)
  -- text is retained between frames: draw again to prove a clean frame matches
  local first = frame.glyphs
  frame.rects, frame.glyphs = 0, 0
  app:draw()
  check(frame.glyphs == first, "retained text changed between frames")
  stats.maxFrameGlyphs = math.max(stats.maxFrameGlyphs, frame.glyphs)
  check(stats.depth == 0, "unbalanced push/pop")
  if frame.over then check(false, "text off screen: " .. frame.over .. " in " .. tostring(app.article and app.article.id) .. " tab " .. tostring(app.tab) .. " " .. tostring(app.mode)) end
end

local function press(app, button)
  app:onGamepadPressed(button)
  app:onGamepadReleased(button)
end

local function noErrors(where)
  for _, l in ipairs(logged) do
    if l:sub(1, 5) == "error" then check(false, where .. ": " .. l) end
  end
  logged = {}
end

local function heap()
  collectgarbage("collect")
  collectgarbage("collect")
  return collectgarbage("count")
end

-- ------------------------------------------------------- full traversal ----
local function traverse(label, save, mapId)
  local game = newGame(save, mapId)
  local before = fingerprint(save)
  local app = openGuide(game)
  check(app, label .. ": guide did not open")
  noErrors(label)
  if not app then return end
  check(app.isOpaque and app.isMenu, label .. ": state flags")
  local idx = app.idx
  local peak, visited, tabs, maxLines = 0, 0, 0, 0
  local base = collectgarbage("count")
  for _, a in ipairs(idx.order) do
    app:openArticle(a)
    visited = visited + 1
    draw(app)
    for tab = 1, 5 do
      if app.avail[tab] then
        app:showTab(tab)
        tabs = tabs + 1
        draw(app)
        if tab == 5 then
          for _ = 1, #app.maps do
            check(app.map, label .. ": map did not build for " .. tostring(app.maps[app.mapAt]))
            draw(app)
            press(app, "triggerright")
            draw(app)
            for _, b in ipairs({ "dpdown", "dpright", "dpup", "dpleft" }) do press(app, b) end
            press(app, "triggerright")
            draw(app)
            press(app, "triggerleft")
            press(app, "triggerleft")
            press(app, "a")
          end
        else
          maxLines = math.max(maxLines, app.builder.lines)
          local guard = 0
          local last
          repeat
            last = app.top
            press(app, "triggerright")
            draw(app)
            guard = guard + 1
          until app.top == last or guard > 200
          for _ = 1, 5 do press(app, "dpup") end
          draw(app)
        end
        noErrors(label .. " " .. a.id .. " tab " .. tab)
        peak = math.max(peak, collectgarbage("count") - base)
      end
    end
  end
  -- lists
  app:openArticle(idx.order[1])
  for _, b in ipairs({ "y", "back", "a" }) do
    press(app, b)
    draw(app)
    for _ = 1, 90 do press(app, "dpdown") end
    draw(app)
    press(app, "dpright")
    press(app, "dpleft")
    draw(app)
    press(app, "b")
  end
  app:help()
  draw(app)
  for _ = 1, 60 do press(app, "dpdown") end
  draw(app)
  press(app, "b")
  -- every entry of the contents list opens
  app:contents()
  local n = #app.entries
  for i = 1, n do
    app:contents()
    if app.entries[i].act then
      app.sel = i
      press(app, "a")
      draw(app)
    end
  end
  press(app, "x")
  press(app, "leftshoulder")
  press(app, "rightshoulder")
  press(app, "start")
  draw(app)
  press(app, "start")
  noErrors(label .. " lists")
  -- held scroll repeats
  app.spoilers = false
  app:openArticle(idx.articles.celadon)
  app:onGamepadPressed("dpdown")
  for _ = 1, 60 do app:update() end
  app:onGamepadReleased("dpdown")
  check(app.top > 3, label .. ": held d-pad did not repeat")
  local top = app.top
  for _ = 1, 30 do app:update() end
  check(app.top == top, label .. ": kept scrolling after release")
  app:close()
  check(game.stack:top() == game.overworld, label .. ": did not close")
  check(stats.batches == 0, label .. ": sprite batches leaked " .. stats.batches)
  local after = fingerprint(save)
  check(before == after, label .. ": the save was modified")
  noErrors(label)
  print(("%-12s %d articles, %d tab views, longest %d lines, peak heap over base %.0f KB (garbage included)")
    :format(label, visited, tabs, maxLines, peak))
end

local fresh = newSave()
local mid = newSave({ EVENT_GOT_STARTER = true, EVENT_CHOSE_SQUIRTLE = true, EVENT_GOT_OAKS_PARCEL = true, EVENT_OAK_GOT_PARCEL = true,
  EVENT_GOT_POKEDEX = true, EVENT_BEAT_BROCK = true, EVENT_GOT_HELIX_FOSSIL = true, EVENT_BEAT_MISTY = true },
  { BOULDERBADGE = 1, CASCADEBADGE = 1 }, { defeatedTrainers = { ROUTE_3_obj_1 = true }, itemsTaken = {} })
local flagsAll = {}
for line in readFile(MOD .. "/data/objectives.txt"):gmatch("[^\n]+") do
  for f in line:gmatch("f:([%u%d_]+)") do flagsAll[f] = true end
end
local done = newSave(flagsAll, { BOULDERBADGE = 1, CASCADEBADGE = 1, THUNDERBADGE = 1, RAINBOWBADGE = 1, SOULBADGE = 1,
  MARSHBADGE = 1, VOLCANOBADGE = 1, EARTHBADGE = 1, SECRET_KEY = 1 }, { hallOfFame = { {} } })

local scenarios = {
  { "fresh", fresh, "REDS_HOUSE_2F", {} },
  { "mid-game", mid, "CERULEAN_CITY", {} },
  { "postgame", done, "CERULEAN_CAVE_1F", {} },
  { "large-text", mid, "ROUTE_17", { text = "large" } },
  { "low-memory", mid, "MT_MOON_B2F", { lowmem = true } },
  { "spoilers", fresh, "PALLET_TOWN", { spoilers = true } },
}
for _, s in ipairs(scenarios) do
  options, modSave = s[4], {}
  traverse(s[1], s[2], s[3])
end
options, modSave = {}, {}

-- ------------------------------------------------- location, progression ----
local function opened(save, mapId, opts)
  options, modSave = opts or {}, {}
  local game = newGame(save, mapId)
  local app = openGuide(game)
  return app, game
end

local expect = {
  { fresh, "REDS_HOUSE_2F", "pallet", "starter" }, { mid, "CERULEAN_GYM", "cerulean_gym", "bill" },
  { mid, "MT_MOON_B1F", "mt_moon", "bill" }, { mid, "VIRIDIAN_CITY", "viridian", "bill" },
  { done, "VIRIDIAN_CITY", "prep_league", nil }, { done, "ROUTE_22", "route22_final", nil },
  { mid, "SILPH_CO_7F", "silph", "bill" }, { mid, "UNUSED_MAP_ED", nil, "bill" },
}
-- each case runs in a fresh mod instance so the "resume where you were" memory does not apply
for _, e in ipairs(expect) do
  hooks = {}
  assert(loadfile(MOD .. "/main.lua"))()(mod)
  local app = opened(e[1], e[2])
  check(app, "location: no app on " .. e[2])
  if app then
    if e[3] then check(app.article.id == e[3], ("location %s -> %s, expected %s"):format(e[2], app.article.id, e[3])) end
    check((app.next and app.next.id) == e[4], ("next objective on %s: %s, expected %s"):format(e[2], tostring(app.next and app.next.id), tostring(e[4])))
    app:close()
  end
end

-- every game map resolves to some section or falls back without an error
do
  hooks = {}
  assert(loadfile(MOD .. "/main.lua"))()(mod)
  local app = opened(mid, "PALLET_TOWN")
  local D_index = app.idx
  local covered, total, uncovered = 0, 0, {}
  for id, def in pairs(data.maps) do
    if type(def) == "table" and def.objects then
      total = total + 1
      if D_index.byMap[id] then covered = covered + 1 else uncovered[#uncovered + 1] = id end
    end
  end
  table.sort(uncovered)
  print(("map coverage: %d of %d maps listed by a section%s"):format(covered, total,
    #uncovered > 0 and ("; others: " .. table.concat(uncovered, " ")) or ""))
  app:close()
end

-- --------------------------------------------------- shortcut and safety ----
do
  hooks, options, modSave = {}, {}, {}
  assert(loadfile(MOD .. "/main.lua"))()(mod)
  local game = newGame(newSave(), "PALLET_TOWN")
  local passed = 0
  local function pad(button, phase)
    hooks["input.gamepad"](function() passed = passed + 1 end, game, { button = button, phase = phase })
  end
  pad("triggerright", "pressed")
  check(game.speed == 0 and passed == 0, "single trigger should be deferred")
  pad("triggerright", "released")
  check(game.speed == 1, "single trigger keeps its speed action on release")
  pad("triggerleft", "pressed")
  pad("triggerright", "pressed")
  check(game.stack:top() ~= game.overworld, "L2+R2 should open the guide")
  local speed = game.speed
  pad("triggerleft", "released")
  pad("triggerright", "released")
  check(game.speed == speed, "chord must not change the speed")
  game.stack:top():close()
  for _, state in ipairs({ { transitioning = true }, { engaging = true }, { emote = true }, { scriptMoves = { 1 } },
    { runner = { isRunning = function() return true end } } }) do
    local k, v = next(state)
    game.overworld[k] = v
    pad("triggerleft", "pressed")
    pad("triggerright", "pressed")
    check(game.stack:top() == game.overworld, "must not open while " .. k)
    pad("triggerleft", "released")
    pad("triggerright", "released")
    game.overworld[k] = nil
  end
  options.shortcut = "off"
  pad("triggerleft", "pressed")
  pad("triggerright", "pressed")
  check(game.stack:top() == game.overworld, "shortcut off")
  options.shortcut, options.enabled = nil, false
  local items = hooks["ui.start_menu.items"](function(_, i) return i end, game, { { label = "OPTION" } })
  check(#items == 1, "disabled: no menu entry")
  local before = passed
  pad("triggerleft", "pressed")
  pad("triggerleft", "released")
  check(passed == before + 2, "disabled: pad events pass straight through")
  options = {}
  noErrors("shortcut")
end

-- ---------------------------------------------------------- damaged files ----
do
  hooks, options, modSave = {}, {}, {}
  assert(loadfile(MOD .. "/main.lua"))()(mod)
  missing["chapters/ch01/pallet.txt"] = true
  local app, game = opened(newSave(), "PALLET_TOWN")
  check(app, "missing article: still opens")
  if app then draw(app) app:close() end
  missing = { ["data/index.txt"] = true }
  hooks = {}
  assert(loadfile(MOD .. "/main.lua"))()(mod)
  pushed = {}
  app, game = opened(newSave(), "PALLET_TOWN")
  check(not app and game.stack:top() == game.overworld, "missing index: refuses to open")
  check(pushed[1] == "StartMenu", "missing index: START menu returns")
  missing = {}
  logged = {}
end

-- ------------------------------------------------------- repeated opening ----
do
  hooks, options, modSave = {}, {}, {}
  assert(loadfile(MOD .. "/main.lua"))()(mod)
  local game = newGame(mid, "CERULEAN_CITY")
  local closed0 = heap()
  local app = openGuide(game)
  local open1 = heap()
  app:close()
  app = nil
  local closed1 = heap()
  for _ = 1, 100 do
    local a = openGuide(game)
    a:draw()
    press(a, "rightshoulder")
    a:draw()
    press(a, "b")
    if game.stack:top() ~= game.overworld then a:close() end
  end
  local closed101 = heap()
  print(("heap KB: before first open %.0f, open +%.0f, closed after 1 +%.1f, closed after 101 +%.1f")
    :format(closed0, open1 - closed0, closed1 - closed0, closed101 - closed0))
  check(closed101 - closed1 < 16, "memory grows with repeated opening")
  check(stats.batches == 0, "batches leaked")
  noErrors("repeat")
end

-- ---------------------------------------------------------- modded wild ----
-- The guide's odds are compared with the real roll code of Gen1WildQOL's All 151 and of the engine.
do
  local Encounter = require("src.world.Encounter")
  local W = assert(loadfile(MOD .. "/core/wild.lua"))(mod)
  local function copy(v)
    if type(v) ~= "table" then return v end
    local t = {}
    for k, x in pairs(v) do t[k] = copy(x) end
    return t
  end
  local function total(list)
    local n = 0
    for _, e in ipairs(list) do n = n + e.share end
    return n
  end
  local function mapsWith(d)
    local out = {}
    for m, e in pairs(d.encounters) do
      for _, kind in ipairs({ "grass", "water" }) do
        if e[kind] and e[kind].slots and #e[kind].slots > 0 and (e[kind].rate or 1) > 0 then out[#out + 1] = { m, kind } end
      end
    end
    return out
  end
  local game = newGame(newSave(), "ROUTE_1")
  local ctx = W.context(game)
  check(not ctx.modded, "wild: unmodded game reported as modded")
  for _, mk in ipairs(mapsWith(data)) do
    local list = W.terrain(game, ctx, mk[1], mk[2])
    check(list and math.abs(total(list) - 1) < 1e-9, "wild: vanilla shares do not sum to 1 on " .. mk[1])
  end

  -- content patch from another mod: new buckets, and slots past the bucket list that can never be rolled
  local patched = copy(data.encounters)
  local game2 = newGame(newSave(), "ROUTE_1")
  game2.data = setmetatable({ encounters = patched }, { __index = data })
  patched.ROUTE_1.grass = { rate = 20, buckets = { 128, 256 }, slots = { { species = "MEW", level = 5 }, { species = "ABRA", level = 7 }, { species = "MEWTWO", level = 70 } } }
  local l = W.terrain(game2, W.context(game2), "ROUTE_1", "grass")
  check(#l == 2 and l[1].share == 0.5 and l[2].share == 0.5, "wild: custom buckets not honoured")

  -- the walkthrough text itself follows the data
  do
    local function pageText(g3, id)
      local app = openGuide(g3)
      app:openArticle(app.idx.articles[id], 1)
      local out = {}
      local function walk(v, depth)
        if type(v) == "string" then out[#out + 1] = v
        elseif type(v) == "table" and depth < 6 then
          for _, x in ipairs(v) do walk(x, depth + 1) end
          if v.s then out[#out + 1] = v.s end
          if v.lines and type(v.lines) == "table" then walk(v.lines, depth + 1) end
          if v.list then walk(v.list, depth + 1) end
        end
      end
      walk(app.builder.items, 0)
      app:close()
      local text = table.concat(out, " "):gsub("%s+", " ")
      return text
    end
    local function has(text, what) return text:find(what, 1, true) ~= nil end
    local plain = pageText(newGame(newSave(), "VIRIDIAN_FOREST"), "viridian_forest")
    check(has(plain, "Wild Pok\195\169mon here") and has(plain, "On foot:") and has(plain, "Pikachu 5%"), "text: live list missing: " .. plain)
    check(has(plain, "Pikachu is a rare find") and not has(plain, "(mod)") and not has(plain, "original game's"), "text: vanilla page wrong")
    local changed = copy(data.encounters)
    changed.VIRIDIAN_FOREST.grass.slots = {}
    for i = 1, 10 do changed.VIRIDIAN_FOREST.grass.slots[i] = { species = "ODDISH", level = 6 } end
    local g4 = newGame(newSave(), "VIRIDIAN_FOREST")
    g4.data = setmetatable({ encounters = changed }, { __index = data })
    local other = pageText(g4, "viridian_forest")
    check(has(other, "Oddish 100%"), "text: patched table not in the walkthrough")
    check(not has(other, "Pikachu is a rare find") and not has(other, "Weedle") and not has(other, "Caterpie"),
      "text: sentences about absent species kept: " .. other)
    check(has(other, "Enter from the south gate"), "text: condition hid more than its line")
    local legends = pageText(newGame(newSave(), "PALLET_TOWN"), "legendaries")
    check(has(legends, "Mew cannot be obtained"), "text: vanilla Mew line missing")
    local rare = pageText(newGame(newSave(), "PALLET_TOWN"), "rare_pokedex")
    check(has(rare, "Sandshrew") and has(rare, "Pikachu: ") and has(rare, "Viridian Forest") and has(rare, "Porygon: Game Corner"),
      "text: rare page wrong: " .. rare)
    local app = openGuide(newGame(newSave(), "PALLET_TOWN"))
    for _, a in ipairs(app.idx.order) do
      local source = readFile(MOD .. ("/chapters/ch%02d/%s.txt"):format(a.chapter, a.id))
      for line in source:gmatch("[^\r\n]+") do
        local name, species = line:match("^@(%a+)%s+(%S+)")
        if name == "if" or name == "ifnot" or name == "find" or name == "missing" then
          for id in species:gsub("|.*", ""):gmatch("[^,]+") do check(data.pokemon[id], "text: unknown species " .. id .. " in " .. a.id) end
        end
        if name == "if" or name == "ifnot" or name == "wild" then
          local maps = name == "wild" and species or line:match("^@%a+%s+%S+%s+(%S+)")
          for m in (maps or ""):gmatch("[^,*]+") do check(data.maps[m], "text: unknown map " .. m .. " in " .. a.id) end
        end
      end
    end
    app:close()
  end

  -- All 151: build its real layer over the real tables and publish it the way the bundle does
  local G = "../mods/Gen1WildQOL/modules/Gen151/"
  local f = io.open(G .. "roll.lua", "rb")
  if f then
    f:close()
    local Roll, Build = assert(loadfile(G .. "roll.lua"))(), assert(loadfile(G .. "build.lua"))()
    local Rarity, Placements = assert(loadfile(G .. "rarity.lua"))(), assert(loadfile(G .. "placements.lua"))()
    local function each(t) return function() return pairs(t) end end
    local source = {
      eachEncounter = function() return pairs(data.encounters) end,
      encounter = function(id) return data.encounters[id] end,
      eachPokemon = each(data.pokemon),
      field = function(key)
        if key == "fishing" then return require("src.world.FieldDefaults").field(data, "fishing") end
        return data.field[key]
      end,
    }
    for _, multiplier in ipairs({ 100, 500 }) do
      local resolved = Build.resolve(Placements, source, { rarity = Rarity, multiplier = multiplier,
        features = { exclusives = true, gifts = true, fossils = true, snorlax = true, mew = true } })
      local layer = Roll.new()
      for _, row in ipairs(resolved.rows) do layer:setVanillaCount(row.map, row.method, row.vanillaCount) end
      for _, row in ipairs(resolved.rows) do
        layer:add(row.map, row.method, { species = row.species, levels = row.levels, weight = row.weight,
          active = row.gated == "mew" and function() return false end or nil })
      end
      for _, row in ipairs(resolved.fishing) do
        layer:addFishing(row.map, row.rod, { species = row.species, levels = row.levels, weight = row.weight })
      end
      local merged = copy(data.encounters)
      for map, byKind in pairs(resolved.appends) do
        for kind, slots in pairs(byKind) do
          for _, slot in ipairs(slots) do merged[map][kind].slots[#merged[map][kind].slots + 1] = slot end
        end
      end
      local g3 = newGame(newSave(), "ROUTE_1")
      g3.data = setmetatable({ encounters = merged }, { __index = data })
      mod.find = function(id)
        if id == "gen1_wild_qol" then
          return { id = id, exports = { features = { gen151 = { exports = { enabled = true, rows = resolved.rows, fishing = resolved.fishing } } } } }
        end
      end
      local c = W.context(g3)
      check(c.layer and c.modded and #resolved.rows > 20, "wild: All 151 not detected (" .. #resolved.rows .. " rows)")
      local worst, compared = 0, 0
      for _, mk in ipairs(mapsWith({ encounters = merged })) do
        local m, kind = mk[1], mk[2]
        local def = { grass = merged[m][kind] }
        local rc = { mapId = m, terrain = kind }
        -- stage one: every slot draw; stage two: every substitution draw
        local first, second, kept = {}, {}, 0
        for pick = 0, 255 do
          local n = 0
          local function rng() n = n + 1 return n == 1 and 0 or pick end
          local vanilla = function(d) return Encounter.roll(d, rng) end
          local entry = layer.maps[m] and layer.maps[m][kind]
          local d = def
          if entry then d = Roll.trimmed(entry, def) end
          local enc = vanilla(d, rc)
          if enc then first[enc.species] = (first[enc.species] or 0) + 1 / 256 end
        end
        local rows = layer:rows(m, kind)
        if rows then
          for pick = 0, 9999 do
            local calls = 0
            local enc = layer:roll(function() calls = calls + 1 return { species = "BASE" } end, def, rc, function() return pick end)
            if enc.species == "BASE" then kept = kept + 1 / 10000 else second[enc.species] = (second[enc.species] or 0) + 1 / 10000 end
          end
        else
          kept = 1
        end
        local expect = {}
        for sp, p in pairs(first) do expect[sp] = p * kept end
        for sp, p in pairs(second) do expect[sp] = (expect[sp] or 0) + p end
        local got = {}
        for _, e in ipairs(W.terrain(g3, c, m, kind)) do got[e.species] = e.share end
        for sp, p in pairs(expect) do worst = math.max(worst, math.abs(p - (got[sp] or 0))) compared = compared + 1 end
        for sp, p in pairs(got) do worst = math.max(worst, math.abs(p - (expect[sp] or 0))) end
      end
      print(("All 151 x%d%%: %d slot rows, %d fishing rows, %d species shares compared, worst difference %.6f"):format(
        multiplier, #resolved.rows, #resolved.fishing, compared, worst))
      check(worst < 1e-4, "wild: guide odds differ from All 151's real roll") -- weights can be fractional, the real draw is a whole number in 10000
      for _, row in ipairs(resolved.fishing) do
        local found
        for _, rod in ipairs(W.fishing(g3, c, row.map)) do
          for _, e in ipairs(rod.rows) do if e.species == row.species then found = e.added end end
        end
        check(found or row.gated, "wild: fishing addition missing " .. row.species .. " " .. row.map)
      end
      for _, row in ipairs(resolved.rows) do
        if row.gated == "mew" then
          local function listed(cx)
            for _, e in ipairs(W.terrain(g3, cx, row.map, row.method == "water" and "water" or "grass")) do
              if e.species == "MEW" then return true end
            end
            return false
          end
          check(not listed(c), "wild: MEW listed before the journals are read")
          g3.save.flags.GEN151_MEW_FOUND = true
          check(listed(W.context(g3)), "wild: MEW missing after its flag")
          g3.save.flags.GEN151_MEW_FOUND = nil
        end
      end
      -- every article still builds its Pokemon tab with the additions
      g3.save.player.map = "ROUTE_1"
      local app = openGuide(g3)
      for _, a in ipairs(app.idx.order) do
        app:openArticle(a, 2)
        app:draw()
      end
      app:close()
      local walk = openGuide(g3)
      walk:openArticle(walk.idx.articles.viridian_forest, 1)
      local found = false
      for _, item in ipairs(walk.builder.items) do
        if type(item.s) == "string" and item.s:find("(mod)", 1, true) then found = true end
      end
      check(found, "wild: mod species not written into the walkthrough")
      walk:close()
      noErrors("wild x" .. multiplier)
    end
    mod.find = nil
  end
end

local images, pixels = 0, 0
for path, px in pairs(stats.images) do
  images, pixels = images + 1, pixels + px
end
print(("images loaded over all tests: %d (%.0f KB at 32 bit)"):format(images, pixels * 4 / 1024))
print(("largest frame: %d rectangles, %d glyphs"):format(stats.maxFrameRects, stats.maxFrameGlyphs))
print(("%d checks, %d failures"):format(checks, #failures))
os.exit(#failures == 0 and 0 or 1)
