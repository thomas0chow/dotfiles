-- Switch the main display to a game-friendly mode while a game is running,
-- then restore whatever mode was active before.
--
-- Why: the Samsung is a 4K panel running HiDPI "looks like 1920x1080" (scale 2),
-- so the GPU actually renders 3840x2160. Dropping to native 1920x1080 @ scale 1
-- cuts the pixel count 4x for the duration of the match.

local M = {}

-- Bundle IDs to watch. The GameClient is the in-match process; the LeagueClient
-- (lobby/champ select) is deliberately not listed so the desktop stays sharp
-- while you're not actually playing.
local GAMES = {
  ["com.riotgames.LeagueofLegends.GameClient"] = true,
}

-- Fallback matching: on `terminated`, bundleID() is often nil.
local GAME_NAMES = {
  ["LeagueofLegends"] = true,
}

local GAME_MODE = { w = 1920, h = 1080, scale = 1 }

local savedMode = nil
local running = {}

local function isGame(app, name)
  if app then
    local id = app:bundleID()
    if id and GAMES[id] then return id end
  end
  if name and GAME_NAMES[name] then return name end
  return nil
end

local function apply(mode)
  local screen = hs.screen.mainScreen()
  if not screen then return false end
  local ok = screen:setMode(mode.w, mode.h, mode.scale, mode.freq, mode.depth)
  if not ok then
    hs.alert.show(string.format("gameres: no %dx%d@%dx mode on %s",
      mode.w, mode.h, mode.scale, screen:name()))
  end
  return ok
end

local function enterGameMode()
  local screen = hs.screen.mainScreen()
  if not screen then return end
  if not savedMode then
    savedMode = screen:currentMode()
  end
  apply(GAME_MODE)
end

local function restore()
  if not savedMode then return end
  apply(savedMode)
  savedMode = nil
end

local function onAppEvent(name, event, app)
  local key = isGame(app, name)
  if not key then return end

  if event == hs.application.watcher.launched then
    running[key] = true
    -- Let the game finish bringing up its own window before yanking the mode
    -- out from under it.
    hs.timer.doAfter(2, function()
      if running[key] then enterGameMode() end
    end)
  elseif event == hs.application.watcher.terminated then
    running[key] = nil
    if next(running) == nil then restore() end
  end
end

function M.start()
  -- Must be stored at module scope or Lua GCs the watcher and it silently dies.
  M.watcher = hs.application.watcher.new(onAppEvent)
  M.watcher:start()

  -- If the game is already up when the config reloads, don't lose track of it.
  for _, app in ipairs(hs.application.runningApplications()) do
    local key = isGame(app, app:name())
    if key then running[key] = true end
  end

  return M
end

-- Debug helper: `hs.loadSpoon` style introspection of what the main display
-- actually supports. Run from the Hammerspoon console: require("gameres").modes()
function M.modes()
  local screen = hs.screen.mainScreen()
  print("main display: " .. screen:name())
  print("current: " .. hs.inspect(screen:currentMode()))
  for _, m in pairs(screen:availableModes()) do
    print(string.format("  %dx%d scale=%s freq=%s depth=%s",
      m.w, m.h, tostring(m.scale), tostring(m.freq), tostring(m.depth)))
  end
end

return M
