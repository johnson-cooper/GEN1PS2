-- GEN1 Strategy Guide (ps2_strategy_guide). An offline, read-only walkthrough for Pokemon Red.
-- While closed this file is all that is resident: two hooks that only run on a START menu build or a pad event.
-- Everything under core/ is loaded on the first open.
return function(mod)
  mod.options:define({
    { key = "enabled", label = "GUIDE", type = "toggle", default = true },
    { key = "shortcut", label = "SHORTCUT", type = "choice", default = "l2r2",
      choices = { { "L2+R2", "l2r2" }, { "SEL+TRI", "seltri" }, { "OFF", "off" } } },
    { key = "autolocate", label = "AUTO PLACE", type = "toggle", default = true },
    { key = "progress", label = "PROGRESS", type = "toggle", default = true },
    { key = "art", label = "PICTURES", type = "toggle", default = true },
    { key = "icons", label = "MON ICONS", type = "toggle", default = true },
    { key = "spoilers", label = "NO SPOILERS", type = "toggle", default = false },
    { key = "text", label = "TEXT SIZE", type = "choice", default = "normal",
      choices = { { "NORMAL", "normal" }, { "LARGE", "large" } } },
    { key = "scroll", label = "SCROLL", type = "choice", default = "normal",
      choices = { { "SLOW", "slow" }, { "NORMAL", "normal" }, { "FAST", "fast" } } },
    { key = "remember", label = "REMEMBER", type = "toggle", default = true },
    { key = "lowmem", label = "LOW MEMORY", type = "toggle", default = false },
  })

  -- sandboxed module loader for the mod's own files: each core file is a chunk returning its table
  local loaded = {}
  local session = {} -- last section and scroll position, kept between opens
  local function release() loaded = {} end -- the guide's code and data are dropped on close
  local function use(name)
    local m = loaded[name]
    if m == nil then
      local source = mod:read("core/" .. name .. ".lua")
      assert(source, "missing core/" .. name .. ".lua")
      local chunk, err = load(source, "@ps2_strategy_guide/core/" .. name .. ".lua")
      assert(chunk, err)
      m = chunk(mod, use)
      loaded[name] = m
    end
    return m
  end

  local function enabled() return mod.options:get("enabled") ~= false end

  -- Only the plain overworld, with nothing scripted going on, may be interrupted.
  local function safe(game)
    local ow = game and game.overworld
    if not (ow and game.stack and game.stack:top() == ow) then return false end
    if game.linkSession or (game.linkNet and not game.linkNet.closed) then return false end
    if ow.transitioning or ow.engaging or ow.emote then return false end
    if ow.runner and ow.runner.isRunning and ow.runner:isRunning() then return false end
    if ow.scriptMoves and #ow.scriptMoves > 0 then return false end
    return true
  end

  local function open(game, from)
    -- the console's heap is shared with the engine and other mods: refuse rather than run it out
    if collectgarbage("count") > 25 * 1024 then
      collectgarbage("collect")
      if collectgarbage("count") > 25 * 1024 then
        mod.log.warn("not opening: Lua heap is %d KB", math.floor(collectgarbage("count")))
        return false
      end
    end
    local ok, err = pcall(function() use("app").open(game, from, session, release) end)
    if not ok then
      release()
      mod.log.error("could not open the guide: %s", tostring(err))
    end
    return ok
  end

  mod.hooks:wrap("ui.start_menu.items", function(next, game, items)
    local out = next(game, items)
    if enabled() and type(out) == "table" then
      local row = { label = "GUIDE", onSelect = function()
        if not open(game, "menu") then mod.ui.push(game, "StartMenu") end
      end }
      mod.ui.insertBefore(out, "OPTION", row)
    end
    return out
  end)

  -- Controller shortcut. L2/R2 are the engine's game-speed buttons, so while the overworld is interruptible a trigger's
  -- speed action is deferred to its release; pressing both together opens the guide and cancels both actions.
  local down, pending = {}, {}
  mod.hooks:wrap("input.gamepad", function(next, game, event)
    local button, phase = event.button, event.phase
    if button == "triggerleft" or button == "triggerright" then
      if phase == "pressed" then
        if enabled() and mod.options:get("shortcut") == "l2r2" and safe(game) then
          down[button] = true
          if down.triggerleft and down.triggerright then
            pending.triggerleft, pending.triggerright = nil, nil
            down.triggerleft, down.triggerright = nil, nil
            if open(game, "shortcut") then return end
          end
          local action = game.input and game.input.padAction and game.input:padAction(button)
          if action == "speedUp" or action == "speedDown" then
            pending[button] = action
            return
          end
        end
      elseif phase == "released" then
        down[button] = nil
        local action = pending[button]
        if action then
          pending[button] = nil
          if safe(game) and game._cycleSpeed then game:_cycleSpeed(action == "speedUp" and 1 or -1) end
        end
      end
    elseif button == "y" and phase == "pressed" and enabled() and mod.options:get("shortcut") == "seltri"
        and game.input and game.input:isDown("select") and safe(game) then
      if open(game, "shortcut") then return end
    end
    return next(game, event)
  end)

  mod.exports.open = function(game)
    if enabled() and safe(game) then return open(game, "api") end
    return false
  end
end
