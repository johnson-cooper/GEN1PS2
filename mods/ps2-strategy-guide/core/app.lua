-- The guide screen: an opaque stack state, so the overworld underneath neither updates nor draws while it is open.
-- It handles raw pad events itself (nothing reaches the game's input), and only reads game and save data.
local mod, use = ...
local R = use("render")
local L = use("layout")
local D = use("gamedata")
local W = use("wild")
local M = use("mapview")

local lg = love.graphics

local BODY_Y, BODY_H = 88, 304
local TEXT_X, TEXT_W = 20, 430
local TABS = { "Guide", "Pok\195\169mon", "Items", "Trainers", "Map" }
local TAB_X, TAB_W = { 8, 80, 184, 262, 372 }, { 70, 102, 76, 108, 60 }
local REPEATING = { dpup = true, dpdown = true, dpleft = true, dpright = true, triggerleft = true, triggerright = true }

local App = {}
App.__index = App

-- ------------------------------------------------------------ settings ----

local function option(key, default)
  local v = mod.options:get(key)
  if v == nil then return default end
  return v
end

local function readSet(key)
  local set = {}
  local s = mod.save:get(key, "")
  if type(s) == "string" then
    for id in s:gmatch("[^,]+") do set[id] = true end
  end
  return set
end

-- ------------------------------------------------------------- content ----

function App:locked(a)
  return self.spoilers and a.chapter > self.chapterNow and not self.session.revealed[a.id] and a ~= self.here
end

function App:newBuilder()
  return L.new(math.floor(TEXT_W / self.size.adv), self.size.adv, self.size.lh)
end

local function hasContent(game, article, extras)
  local mons, items, trainers = #extras.mons > 0, #extras.gifts > 0, #extras.teams > 0
  local data = game.data
  local hidden = data.field and data.field.hiddenItems or {}
  local wild = W.context(game)
  local maps = {}
  for _, m in ipairs(article.maps) do
    local def = data.maps and data.maps[m]
    if def then
      maps[#maps + 1] = m
      if not mons and (W.has(game, m) or #W.fishing(game, wild, m) > 0) then mons = true end
      if hidden[m] and #hidden[m] > 0 then items = true end
      for _, o in ipairs(def.objects or {}) do
        if o.pokemon then mons = true
        elseif o.item and o.item ~= "0" and o.item ~= 0 then items = true
        elseif o.trainerClass and not o.trainerClass:match("^OPP_RIVAL") then trainers = true end
      end
    end
  end
  return { true, mons, items, trainers, #maps > 0 }, maps
end

-- build the content of one tab of the current article
function App:showTab(tab, top)
  self.tab, self.top = tab, top or 0
  self.dirty = true
  self.builder = nil
  local a = self.article
  if self:locked(a) then
    local b = self:newBuilder()
    b:heading("Spoiler protection")
    b:para("This section is ahead of your current progress. Press X to reveal it, or turn NO SPOILERS off in the mod's options.")
    self.builder, self.tab, self.top = b, 1, 0
    self.avail, self.maps = { true }, {}
    return
  end
  if tab == 5 then
    self.zoom, self.panX, self.panY = 1, 0, 0
    self:showMap(self.mapAt or 1)
    return
  end
  local b = self:newBuilder()
  if tab == 1 then
    self.extras = D.buildArticle(self.game, self.idx, a, b, self.opts)
    local o = self.idx.order
    b:gap()
    if o[a.n - 1] then b:text("L1  Previous: " .. (self:locked(o[a.n - 1]) and "???" or o[a.n - 1].title), "grey") end
    if o[a.n + 1] then b:text("R1  Next: " .. (self:locked(o[a.n + 1]) and "???" or o[a.n + 1].title), "grey") end
  elseif tab == 2 then
    D.buildPokemon(self.game, a, b, self.extras)
  elseif tab == 3 then
    D.buildItems(self.game, a, b, self.extras)
  else
    D.buildTrainers(self.game, a, b, self.extras)
  end
  self.builder = b
end

-- map batches live in native memory: free them as soon as their map leaves the page
function App:dropMaps()
  M.release(self.map)
  for _, map in pairs(self.inline or {}) do
    if map then M.release(map) end
  end
  self.inline, self.map = {}, nil
end

function App:openArticle(a, tab, top)
  self.article = a
  self.mode = "read"
  self:dropMaps()
  self.mapAt = nil
  if not self:locked(a) then
    -- the walkthrough pass gathers what the other tabs need
    local b = self:newBuilder()
    self.extras = D.buildArticle(self.game, self.idx, a, b, self.opts)
    self.avail, self.maps = hasContent(self.game, a, self.extras)
  end
  tab = tab or 1
  if self.avail and not self.avail[tab] then tab = 1 end
  if tab == 5 then
    local here = D.mapId(self.game)
    for i, m in ipairs(self.maps) do
      if m == here then self.mapAt = i end
    end
  end
  self:showTab(tab, top)
end

-- follow a link: Circle comes back
function App:visit(a)
  if not a then return end
  if self.article and a ~= self.article then
    local h = self.history
    h[#h + 1] = { a = self.article, tab = self.tab, top = self.top }
    if #h > 8 then table.remove(h, 1) end
  end
  self:openArticle(a)
end

function App:showMap(i)
  if #self.maps == 0 then return end
  self.mapAt = (i - 1) % #self.maps + 1
  M.release(self.map)
  self.map = M.build(self.game, self.maps[self.mapAt])
  self.zoom, self.panX, self.panY = 1, 0, 0
  if self.map and self.map.player then self:centre() end
  self.dirty = true
end

-- map view box (below the caption line, above the legend)
local MAP_X, MAP_Y, MAP_W, MAP_H = 16, 108, 436, 232

function App:cellSize()
  local fit = M.fit(self.map, MAP_W, MAP_H, 3)
  if self.zoom == 1 then return fit end
  return math.min(16, math.max(fit + 2, self.zoom == 2 and 8 or 14))
end

function App:clampPan()
  local cell = self:cellSize()
  local mx = math.max(0, self.map.w - math.floor(MAP_W / cell))
  local my = math.max(0, self.map.h - math.floor(MAP_H / cell))
  self.panX = math.max(0, math.min(mx, self.panX))
  self.panY = math.max(0, math.min(my, self.panY))
end

-- which directions the d-pad scrolls the map in: both when zoomed, otherwise only where the map is larger than the box
function App:pans()
  if not (self.tab == 5 and self.map) then return false, false end
  if self.zoom > 1 then return true, true end
  local cell = self:cellSize()
  return self.map.w * cell > MAP_W, self.map.h * cell > MAP_H
end

function App:centre()
  local cell = self:cellSize()
  if self.map.player then
    self.panX = self.map.player.x - math.floor(MAP_W / cell / 2)
    self.panY = self.map.player.y - math.floor(MAP_H / cell / 2)
  end
  self:clampPan()
end

-- --------------------------------------------------------------- lists ----

function App:openList(mode, title, entries, select)
  self.mode, self.listTitle, self.entries = mode, title, entries
  self.sel, self.listTop = select or 1, 0
  while entries[self.sel] and not entries[self.sel].act do self.sel = self.sel + 1 end
  if not entries[self.sel] then self.sel = 1 end
  self.listRows = math.floor((BODY_H - 4) / self.size.lh)
  if self.sel > self.listRows then self.listTop = math.min(self.sel - 4, math.max(0, #entries - self.listRows)) end
  self.dirty = true
end

function App:closeList()
  self.mode, self.entries = "read", nil
  self.dirty = true
end

function App:articleDone(a)
  local any = false
  for _, o in ipairs(self.idx.objectives) do
    if o.article == a.id and o.required then
      local done = D.check(self.game, o.check)
      if done == false then return false end
      any = any or done == true
    end
  end
  return any
end

function App:contents()
  local e, select = {}, 1
  local function add(label, act, color, mark, header)
    e[#e + 1] = { label = label, act = act, color = color, mark = mark, header = header }
  end
  add("Progress checklist", function() self:checklist() end, "blue", "\226\150\182")
  add("Controls and map key", function() self:help() end, "blue", "\226\150\182")
  local marked = {}
  for _, a in ipairs(self.idx.order) do
    if self.bookmarks[a.id] then marked[#marked + 1] = a end
  end
  if #marked > 0 then
    add("Bookmarks", nil, "navy", nil, true)
    for _, a in ipairs(marked) do add(a.title, function() self:visit(a) end, "ink", "\226\152\133") end
  end
  for _, chapter in ipairs(self.idx.chapters) do
    local hidden = self.spoilers and chapter.n > self.chapterNow
    add(("Chapter %d - %s"):format(chapter.n, hidden and "(later)" or chapter.title), nil, "navy", nil, true)
    for _, a in ipairs(chapter.articles) do
      local locked = self:locked(a)
      local label = locked and ("Locked section " .. a.n) or a.title
      local mark = self.progress and self:articleDone(a) and "\226\156\147" or nil
      local color = locked and "grey" or "ink"
      if a == self.here then label, color = label .. "  (you are here)", "red" end
      if self.progress and self.next and self.next.article == a.id then label, color = label .. "  <- next", "red" end
      add(label, function() self:visit(a) end, color, mark)
      if a == self.article then select = #e end
    end
  end
  self:openList("toc", "Contents", e, select)
end

function App:checklist()
  local e, select = {}, nil
  local chapter = 0
  for _, o in ipairs(self.idx.objectives) do
    local a = self.idx.articles[o.article]
    if a.chapter ~= chapter then
      chapter = a.chapter
      e[#e + 1] = { label = "Chapter " .. chapter, color = "navy", header = true }
    end
    local done
    if self.progress then done = D.check(self.game, o.check) end
    local mark = done and "\226\156\147" or (self.next == o and "\226\150\182") or (done == nil and "?") or "-"
    local label = o.label
    if not o.required then label = label .. " (optional)" end
    if self:locked(a) and not done then label = "???" end
    e[#e + 1] = { label = label, mark = mark, color = done and "green" or (self.next == o and "red" or "ink"),
      act = function() self:visit(a) end }
    if self.next == o then select = #e end
  end
  self:openList("progress", "Progress (read from your save)", e, select)
end

function App:help()
  local b = self:newBuilder()
  b:markup([[
# Controls
|Button|Action
|Up / Down|Scroll (hold to repeat)
|Left / Right|Change tab
|L1 / R1|Previous / next section
|L2 / R2|Page up / down; zoom on a map
|Cross|Jump to a heading or link; next map
|Circle|Back, then close the guide
|Triangle|Contents
|Square|Where you are now
|Start|Bookmark this section
|Select|Progress checklist

# Map key
- Dark blocks are walls and scenery, pale cells are floor, green is tall grass, blue is water.
- Red squares are doors and stairs, lettered when zoomed in; the key is under the map.
- Gold: item. White: hidden item. Black: trainer. Grey: trainer already beaten. Pink and blinking: you.

# Options
Open the game's MODS screen to change this guide's options: shortcut, text size, pictures, spoiler protection, low memory mode and more.

Bookmarks and the last section are kept with your game when you save.
]])
  self.mode, self.helpBuilder, self.helpTop = "help", b, 0
  self.dirty = true
end

function App:jumpMenu()
  local e = {}
  local b = self.builder
  for _, an in ipairs(b and b.anchors or {}) do
    e[#e + 1] = { label = an.title, color = "ink", act = function()
      self:closeList()
      self:scrollTo(an.line)
    end }
  end
  for _, link in ipairs(b and b.links or {}) do
    local a = self.idx.articles[link.id]
    e[#e + 1] = { label = "See: " .. (self:locked(a) and "???" or link.title), color = "blue", act = function() self:visit(a) end }
  end
  e[#e + 1] = { label = "Contents", color = "navy", act = function() self:contents() end }
  self:openList("jump", "Jump to", e)
end

-- ------------------------------------------------------------- actions ----

function App:rows() return math.floor((BODY_H - 4) / self.size.lh) end

function App:scrollTo(line)
  local max = math.max(0, (self.builder and self.builder.lines or 0) - self:rows())
  line = math.max(0, math.min(max, line))
  if line ~= self.top then self.top, self.dirty = line, true end
end

function App:step(delta)
  local a = self.idx.order[self.article.n + delta]
  if a then self:openArticle(a, self.tab) end
end

function App:cycleTab(delta)
  local t = self.tab
  for _ = 1, #TABS do
    t = (t - 1 + delta) % #TABS + 1
    if self.avail[t] then break end
  end
  if t ~= self.tab then self:showTab(t) end
end

function App:toggleBookmark()
  local id = self.article.id
  self.bookmarks[id] = not self.bookmarks[id] or nil
  local ids = {}
  for _, a in ipairs(self.idx.order) do
    if self.bookmarks[a.id] then ids[#ids + 1] = a.id end
  end
  mod.save:set("bookmarks", table.concat(ids, ","))
  self.dirty = true
end

function App:pressList(button)
  local e, n = self.entries, #self.entries
  local function move(delta)
    local i = self.sel
    for _ = 1, n do
      i = (i - 1 + delta) % n + 1
      if e[i].act then break end
    end
    self.sel = i
  end
  if button == "dpup" then move(-1)
  elseif button == "dpdown" then move(1)
  elseif button == "dpleft" or button == "triggerleft" or button == "leftshoulder" then
    for _ = 1, 8 do if self.sel > 1 then move(-1) end end
  elseif button == "dpright" or button == "triggerright" or button == "rightshoulder" then
    for _ = 1, 8 do if self.sel < n then move(1) end end
  elseif button == "a" then
    local entry = e[self.sel]
    if entry and entry.act then
      self.entries = nil
      self.mode = "read"
      entry.act()
    end
    self.dirty = true
    return
  elseif button == "b" or button == "y" or button == "start" or button == "back" then
    self:closeList()
    return
  else
    return
  end
  local rows = self.listRows
  if self.sel <= self.listTop then self.listTop = math.max(0, self.sel - 2) end
  if self.sel > self.listTop + rows then self.listTop = self.sel - rows end
  self.dirty = true
end

function App:press(button)
  if self.mode == "help" then
    local max = math.max(0, self.helpBuilder.lines - self:rows())
    if button == "dpup" then self.helpTop = math.max(0, self.helpTop - 1)
    elseif button == "dpdown" then self.helpTop = math.min(max, self.helpTop + 1)
    elseif button == "b" or button == "a" or button == "y" then
      self.mode, self.helpBuilder = "read", nil
    end
    self.dirty = true
    return
  end
  if self.mode ~= "read" then return self:pressList(button) end

  local onMap = self.tab == 5 and self.map
  local panX, panY = self:pans()
  if button == "b" then
    local h = table.remove(self.history)
    if h then self:openArticle(h.a, h.tab, h.top) else self:close() end
  elseif button == "y" then self:contents()
  elseif button == "back" then self:checklist()
  elseif button == "x" then
    local here = D.locate(self.game, self.idx)
    if here then
      self.history = {}
      self:openArticle(here, self.tab)
    end
  elseif button == "start" then self:toggleBookmark()
  elseif button == "leftshoulder" then self:step(-1)
  elseif button == "rightshoulder" then self:step(1)
  elseif button == "a" then
    if self:locked(self.article) then
      self.session.revealed[self.article.id] = true
      self:openArticle(self.article)
    elseif onMap then self:showMap(self.mapAt + 1)
    else self:jumpMenu() end
  elseif onMap and (button == "triggerleft" or button == "triggerright") then
    local z = math.max(1, math.min(3, self.zoom + (button == "triggerright" and 1 or -1)))
    if z ~= self.zoom then
      self.zoom = z
      self.panX, self.panY = 0, 0
      self:centre()
      self.dirty = true
    end
  elseif panX and (button == "dpleft" or button == "dpright") or panY and (button == "dpup" or button == "dpdown") then
    if button == "dpup" then self.panY = self.panY - 3
    elseif button == "dpdown" then self.panY = self.panY + 3
    elseif button == "dpleft" then self.panX = self.panX - 3
    else self.panX = self.panX + 3 end
    self:clampPan()
    self.dirty = true
  elseif button == "dpleft" then self:cycleTab(-1)
  elseif button == "dpright" then self:cycleTab(1)
  elseif button == "dpup" then self:scrollTo(self.top - 1)
  elseif button == "dpdown" then self:scrollTo(self.top + 1)
  elseif button == "triggerleft" then self:scrollTo(self.top - self:rows() + 1)
  elseif button == "triggerright" then self:scrollTo(self.top + self:rows() - 1)
  end
end

-- --------------------------------------------------------------- state ----

function App:onGamepadPressed(button)
  if REPEATING[button] then self.held, self.heldFrames = button, 0 end
  local ok, err = pcall(self.press, self, button)
  if not ok then self:fail(err) end
end

function App:onGamepadReleased(button)
  if self.held == button then self.held = nil end
end

function App:keypressed() end

function App:update()
  self.frame = (self.frame + 1) % 3600
  local button = self.held
  if not button then return end
  self.heldFrames = self.heldFrames + 1
  local wait = self.heldFrames - 18
  if wait >= 0 and wait % self.rate == 0 then
    -- a tab change or a list move should not machine-gun
    if (button == "dpleft" or button == "dpright") and not self:pans() then return end
    local ok, err = pcall(self.press, self, button)
    if not ok then self:fail(err) end
  end
end

-- the game's palette pass must leave the guide's colours alone
function App:sgbPalettes() return nil end

function App:fail(err)
  mod.log.error("guide error, closing: %s", tostring(err))
  self:close()
end

function App:close()
  if self.closed then return end
  self.closed = true
  local game = self.game
  local session = self.session
  if self.article then
    session.article, session.tab, session.top = self.article.id, self.tab, self.top
    session.map = D.mapId(game)
    if option("remember", true) then mod.save:set("last", self.article.id) end
  end
  if game.stack:top() == self then game.stack:pop() end
  for _, pen in ipairs({ self.contentPen, self.chromePen }) do
    for _, batch in pairs(pen.batches) do batch:release() end
  end
  self:dropMaps()
  self.builder, self.helpBuilder, self.entries, self.map, self.inline, self.extras, self.history, self.idx = nil, nil, nil, nil, nil, nil, nil, nil
  self.release()
  collectgarbage("step", 256)
  if self.from == "menu" then mod.ui.push(game, "StartMenu") end
end

-- ------------------------------------------------------------- drawing ----

local function drawArt(self, item, y, pen)
  local n = #item.list
  local slot = math.floor(TEXT_W / math.max(n, 1))
  for i, art in ipairs(item.list) do
    local img = D.picture(art.path)
    local cx = TEXT_X + (i - 1) * slot + math.floor(slot / 2)
    R.rect("line", cx - 60, y, 120, 116)
    R.rect("white", cx - 58, y + 2, 116, 112)
    if img then
      local w, h = img:getDimensions()
      local s = (w <= 56 and h <= 56) and 2 or 1
      lg.setColor(1, 1, 1, 1)
      lg.draw(img, cx - math.floor(w * s / 2), y + 114 - h * s, 0, s, s)
    end
    if self.dirty and art.caption then
      pen:text(art.caption, cx - math.floor(R.length(art.caption) * 7 / 2), y + 118, "navy")
    end
  end
end

local function drawInlineMap(self, item, y)
  local map = self.inline[item.id]
  if map == nil then
    map = M.build(self.game, item.id) or false
    self.inline[item.id] = map
  end
  local h = (item.h - 1) * self.size.lh
  R.rect("line", TEXT_X, y, TEXT_W, h)
  R.rect("head", TEXT_X + 2, y + 2, TEXT_W - 4, h - 4)
  if map then
    local cell = M.fit(map, TEXT_W - 8, h - 8)
    M.draw(map, TEXT_X + 4, y + 4, TEXT_W - 8, h - 8, cell, 0, 0, self.frame % 40 < 26)
  end
end

function App:drawContent(b, top)
  local pen, size = self.contentPen, self.size
  local lh, rows = size.lh, self:rows()
  local text = self.dirty
  if text then pen:clear() end
  for _, item in ipairs(b.items) do
    if item.y >= top + rows then break end
    if item.y + item.h > top then
      local y = BODY_Y + 4 + (item.y - top) * lh
      local k = item.k
      if k == "t" then
        if item.box then
          R.rect(item.box == "tip" and "tip" or "warn", TEXT_X - 4, y - 1, TEXT_W + 8, lh)
          R.rect(item.box == "tip" and "gold" or "red", TEXT_X - 4, y - 1, 4, lh)
        end
        if text then
          local x = TEXT_X + item.x * size.adv
          pen:text(item.s, x, y, item.c, size)
          local done = item.check and D.check(self.game, item.check)
          local mark = done and "\226\156\147" or item.mark
          if mark then pen:text(mark, x - 2 * size.adv, y, done and "green" or item.c, size) end
        end
      elseif k == "head" then
        R.rect("head", TEXT_X - 4, y - 1, TEXT_W + 8, lh)
        R.rect("navy", TEXT_X - 4, y + lh - 3, TEXT_W + 8, 2)
        if text then pen:text(item.s, TEXT_X + 2, y - 1, "navy", size) end
      elseif k == "sub" then
        R.rect("red", TEXT_X - 4, y + 3, 4, lh - 8)
        if text then pen:text(item.s, TEXT_X + 4, y, "red", size) end
      elseif k == "row" then
        if item.header then R.rect("navy2", TEXT_X - 4, y - 1, TEXT_W + 8, lh)
        elseif item.shade then R.rect("head", TEXT_X - 4, y - 1, TEXT_W + 8, lh) end
        if text then
          for _, c in ipairs(item.cells) do
            pen:text(c.s, TEXT_X + c.x * size.adv, y, item.header and "white" or "ink", size)
          end
        end
      elseif k == "art" then
        drawArt(self, item, y, pen)
      elseif k == "map" then
        drawInlineMap(self, item, y)
        if text then pen:text("Map: " .. item.caption .. "  (Map tab for the key)", TEXT_X, y + (item.h - 1) * lh + 1, "grey") end
      elseif k == "mon" then
        if self.opts.icons then
          item.summary = item.summary or { species = item.species, hp = 1, maxHp = 1 }
          lg.push()
          lg.translate(TEXT_X - 2, y)
          lg.scale(2, 2)
          lg.setColor(1, 1, 1, 1)
          pcall(mod.ui.PokemonIcon.draw, self.game, item.summary, 0, 0)
          lg.pop()
        end
        if text then
          for i, line in ipairs(item.lines) do
            pen:text(line, TEXT_X + 38, y + (i - 1) * lh, i <= item.titles and "navy" or "ink", size)
          end
          if item.mark then pen:text(item.mark, TEXT_X + TEXT_W - size.adv, y, "green", size) end
        end
      end
    end
  end
  pen:flush()
end

function App:drawList()
  local pen, size = self.contentPen, self.size
  local lh = size.lh
  local text = self.dirty
  if text then pen:clear() end
  local max = math.floor((TEXT_W - 24) / size.adv)
  for row = 1, self.listRows do
    local i = self.listTop + row
    local e = self.entries[i]
    if not e then break end
    local y = BODY_Y + 4 + (row - 1) * lh
    if e.header then
      R.rect("head", TEXT_X - 4, y - 1, TEXT_W + 8, lh)
      R.rect("navy", TEXT_X - 4, y + lh - 3, TEXT_W + 8, 2)
    elseif i == self.sel then
      R.rect("sel", TEXT_X - 4, y - 1, TEXT_W + 8, lh)
      R.rect("navy", TEXT_X - 4, y - 1, 4, lh)
    end
    if text then
      local label = e.label
      if R.length(label) > max then label = (L.wrap(label, max - 2)[1] or "") .. ".." end
      pen:text(label, TEXT_X + (e.header and 2 or 3 * 7), y, e.color or "ink", size)
      if e.mark then pen:text(e.mark, TEXT_X + 4, y, e.color == "ink" and "green" or e.color, size) end
    end
  end
  pen:flush()
end

function App:drawMap()
  local pen = self.contentPen
  local text = self.dirty
  if text then pen:clear() end
  local map = self.map
  if not map then return end
  local cell = self:cellSize()
  R.rect("head", MAP_X - 2, MAP_Y - 2, MAP_W + 4, MAP_H + 4)
  local ox, oy = M.draw(map, MAP_X, MAP_Y, MAP_W, MAP_H, cell, self.panX, self.panY, self.frame % 40 < 26)
  -- marker key
  local x = MAP_X
  for _, kind in ipairs({ "warp", "item", "hidden", "trainer", "beaten", "mon" }) do
    local m = M.MARK[kind]
    R.rect("black", x, 345, 8, 8)
    R.rect(m[1], x + 1, 346, 6, 6)
    if text then pen:text(m[2], x + 11, 342, "ink") end
    x = x + 11 + R.length(m[2]) * 7 + 8
  end
  if text then
    pen:text(("%s  (%d/%d)  %s"):format(D.mapName(map.id), self.mapAt, #self.maps, self.zoom > 1 and "zoomed" or ""),
      MAP_X, 91, "navy")
    M.letters(map, pen, ox, oy, cell, MAP_X, MAP_Y, MAP_W, MAP_H)
    local lines = {}
    local edge = {}
    for _, dir in ipairs({ "north", "south", "west", "east" }) do
      if map.edges[dir] then edge[#edge + 1] = dir:sub(1, 1):upper() .. ": " .. map.edges[dir] end
    end
    if #edge > 0 then lines[1] = table.concat(edge, "   ") end
    if #map.exits > 0 then
      for _, l in ipairs(L.wrap("Exits: " .. table.concat(map.exits, ", "), 61)) do lines[#lines + 1] = l end
    end
    for i = 1, math.min(2, #lines) do pen:text(lines[i], MAP_X, 342 + i * 16, "ink") end
  end
  pen:flush()
end

function App:drawChrome()
  local pen = self.chromePen
  local text = self.dirty
  if text then pen:clear() end
  -- masks for anything scrolled past the body
  R.rect("black", 0, -16, 480, 24)
  R.rect("navy", 0, 8, 480, 38)
  R.rect("black", 0, 428, 480, 24)
  R.rect("gold", 0, 44, 480, 2)
  R.rect("navy2", 0, 46, 480, 20)
  R.rect("cream", 0, 66, 480, 20)
  R.rect("navy", 0, 84, 480, 4)
  R.rect("navy", 0, 392, 480, 36)
  R.rect("gold", 0, 392, 480, 2)
  R.rect("navy", 0, 88, 6, 304)
  R.rect("navy", 474, 88, 6, 304)
  R.ball(16, 16)

  local a, mode = self.article, self.mode
  local locked = self:locked(a)
  local avail = self.avail or { true }
  for i = 1, #TABS do
    if i == self.tab and mode == "read" then
      R.rect("navy", TAB_X[i], 68, TAB_W[i], 18)
    else
      R.rect("head", TAB_X[i], 70, TAB_W[i], 14)
    end
  end

  -- scrollbar
  local total, top, rows
  if mode == "read" and self.tab ~= 5 and self.builder then total, top, rows = self.builder.lines, self.top, self:rows()
  elseif mode == "help" then total, top, rows = self.helpBuilder.lines, self.helpTop, self:rows()
  elseif self.entries then total, top, rows = #self.entries, self.listTop, self.listRows end
  if total and total > rows then
    R.rect("line", 462, 90, 8, 300)
    R.rect("cream", 463, 91, 6, 298)
    local h = math.max(12, math.floor(298 * rows / total))
    R.rect("navy2", 463, 91 + math.floor((298 - h) * math.min(1, top / (total - rows)) + 0.5), 6, h)
  end

  if text then
    local chapter = self.idx.chapters[a.chapter]
    pen:text("GEN1 STRATEGY GUIDE", 44, 11, "gold")
    local sub = ("Chapter %d - %s"):format(chapter.n, locked and "(later)" or chapter.title)
    pen:text(sub, 44, 27, "white")
    if total and total > rows then
      local page = ("page %d/%d"):format(math.ceil(top / rows) + 1, math.ceil((total - rows) / rows) + 1)
      pen:text(page, 464 - #page * 7, 11, "white")
    end
    local pos = ("section %d/%d"):format(a.n, #self.idx.order)
    pen:text(pos, 464 - #pos * 7, 27, "gold")
    local title = mode == "read" and (locked and "Locked section" or a.title)
      or mode == "help" and "Help" or self.listTitle or ""
    pen:text(title, 16, 49, "white")
    if mode == "read" and self.bookmarks[a.id] then pen:text("\226\152\133 Bookmarked", 380, 49, "gold") end
    for i = 1, #TABS do
      local color = (i == self.tab and mode == "read") and "white" or (avail[i] and "navy" or "grey")
      pen:text(TABS[i], TAB_X[i] + math.floor((TAB_W[i] - R.length(TABS[i]) * 7) / 2), 70, color)
    end
    local l1, l2
    if mode == "read" then
      if self.tab == 5 and self.zoom and self.zoom > 1 then
        l1 = "D-PAD:Pan  L2/R2:Zoom  X:Next map  L1/R1:Section"
      elseif self.tab == 5 and select(2, self:pans()) then
        l1 = "\226\150\178\226\150\188:Pan  \226\151\128\226\150\182:Tabs  L2/R2:Zoom  X:Next map  L1/R1:Section"
      elseif self.tab == 5 then
        l1 = "\226\151\128\226\150\182:Tabs  L2/R2:Zoom  X:Next map  L1/R1:Section"
      else
        l1 = "\226\150\178\226\150\188:Scroll  \226\151\128\226\150\182:Tabs  L1/R1:Section  L2/R2:Page"
      end
      l2 = (locked and "X:Reveal" or self.tab == 5 and "SELECT:Progress" or "X:Jump")
        .. "  O:" .. (#self.history > 0 and "Back" or "Close") .. "  TRI:Contents  SQR:Here  START:Mark"
    else
      l1 = "\226\150\178\226\150\188:Move  \226\151\128\226\150\182:Page"
      l2 = (mode == "help" and "" or "X:Select  ") .. "O:Back"
    end
    pen:text(l1, 16, 396, "white")
    pen:text(l2, 16, 411, "gold")
  end
  pen:flush()
end

function App:paint()
  R.rect("paper", 0, 86, 480, 308)
  if self.mode == "read" then
    if self.tab == 5 then self:drawMap() else self:drawContent(self.builder, self.top) end
  elseif self.mode == "help" then
    self:drawContent(self.helpBuilder, self.helpTop)
  else
    self:drawList()
  end
  self:drawChrome()
  self.dirty = false
  lg.setColor(1, 1, 1, 1)
end

function App:draw()
  if self.closed then return end
  lg.push()
  lg.scale(1 / 3, 1 / 3)
  local ok, err = pcall(self.paint, self)
  lg.pop()
  if not ok then self:fail(err) end
end

-- ---------------------------------------------------------------- open ----

local M_ = {}

function M_.open(game, from, session, release)
  session.revealed = session.revealed or {}
  collectgarbage("step", 200)
  local heap = collectgarbage("count")
  local low = option("lowmem", false) or heap > 18 * 1024
  local self = setmetatable({
    game = game, from = from, session = session, release = release,
    isOpaque = true, isMenu = true, isFixedSpeed = true,
    size = R.SIZES[option("text", "normal")] or R.SIZES.normal,
    rate = ({ slow = 6, normal = 3, fast = 1 })[option("scroll", "normal")] or 3,
    spoilers = option("spoilers", false), progress = option("progress", true),
    opts = { art = not low and option("art", true), icons = not low and option("icons", true), maps = not low,
      progress = option("progress", true) },
    history = {}, frame = 0, tab = 1, top = 0, mode = "read", dirty = true, inline = {},
  }, App)
  self.idx = D.loadIndex()
  assert(#self.idx.order > 0, "data/index.txt is missing or empty")
  self.bookmarks = readSet("bookmarks")
  self.next = D.nextObjective(game, self.idx)
  self.chapterNow = D.progressChapter(game, self.idx)
  self.here = D.locate(game, self.idx)
  self.contentPen, self.chromePen = R.newPen(), R.newPen()

  -- same place as last time: resume; otherwise the current location, then the last section read, then the next objective
  local article, tab, top
  local remember = option("remember", true)
  if remember and session.article and session.map == D.mapId(game) then
    article, tab, top = self.idx.articles[session.article], session.tab, session.top
  end
  if not article and option("autolocate", true) then article = self.here end
  if not article and remember then article = self.idx.articles[mod.save:get("last", "")] end
  if not article and self.next then article = self.idx.articles[self.next.article] end
  self:openArticle(article or self.idx.order[1], tab, top)
  game.stack:push(self)
  return self
end

return M_
