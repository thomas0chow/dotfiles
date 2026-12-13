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

-- Target geometry only. freq/depth are resolved against the display's actual
-- mode list at switch time -- setMode() requires them as numbers and throws a
-- type error on nil, so they must never be left unset.
--
-- Set freq here to force a refresh rate, but note that advertised !=
-- deliverable: this panel lists modes up to 144Hz, yet 3840x2160@144 made it
-- drop to "looking for signal". By default resolveMode() never asks the link
-- for more bandwidth than it is already carrying.
local GAME_MODE = { w = 1920, h = 1080, scale = 1 }

local savedMode = nil
local running = {}

-- The display to switch. NOT hs.screen.mainScreen() -- in Hammerspoon that is
-- the screen holding the focused window, so launching the game from the laptop
-- screen would resize the wrong display. primaryScreen() is the one with the
-- menu bar, which is what "main display" means in System Settings.
local function targetScreen()
  return hs.screen.primaryScreen()
end

local function isGame(app, name)
  if app then
    local id = app:bundleID()
    if id and GAMES[id] then return id end
  end
  if name and GAME_NAMES[name] then return name end
  return nil
end

-- Fill in freq/depth for a desired geometry from what the display actually
-- offers. Prefers the refresh rate currently in use, so switching resolution
-- never increases the bandwidth demand on the cable.
local function resolveMode(screen, want)
  local cur = screen:currentMode()
  local cands = {}
  for _, m in pairs(screen:availableModes()) do
    if m.w == want.w and m.h == want.h and (m.scale or 1) == want.scale then
      table.insert(cands, m)
    end
  end
  if #cands == 0 then return nil end

  local wantFreq = want.freq or cur.freq
  local wantDepth = want.depth or cur.depth

  for _, m in ipairs(cands) do
    if m.freq == wantFreq and m.depth == wantDepth then return m end
  end

  table.sort(cands, function(a, b) return a.freq > b.freq end)
  for _, m in ipairs(cands) do
    if m.freq <= wantFreq then return m end
  end
  return cands[#cands]
end

local function apply(want)
  local screen = targetScreen()
  if not screen then return false end

  -- A mode captured from currentMode() is already complete; a target geometry
  -- is not.
  local mode = (want.freq and want.depth) and want or resolveMode(screen, want)
  if not mode then
    hs.alert.show(string.format("gameres: no %dx%d@%sx mode on %s",
      want.w, want.h, tostring(want.scale), screen:name()))
    return false
  end

  -- setMode throws on bad argument types, and this runs inside a timer
  -- callback where a raw error would vanish into the console.
  local called, ok = pcall(screen.setMode, screen,
    mode.w, mode.h, mode.scale, mode.freq, mode.depth)
  if not called or not ok then
    hs.alert.show(string.format("gameres: failed to set %dx%d@%sx %sHz on %s",
      mode.w, mode.h, tostring(mode.scale), tostring(mode.freq), screen:name()))
    return false
  end
  return true
end

function M.enterGameMode()
  local screen = targetScreen()
  if not screen then return end
  if not savedMode then
    savedMode = screen:currentMode()
  end
  apply(GAME_MODE)
end

function M.restore()
  if not savedMode then return end
  apply(savedMode)
  savedMode = nil
end

-- Register an extra bundle ID / process name to treat as a game. Mainly for
-- testing the watcher wiring without launching an actual game.
function M.addGame(bundleID, procName)
  GAMES[bundleID] = true
  if procName then GAME_NAMES[procName] = true end
end

function M.removeGame(bundleID, procName)
  GAMES[bundleID] = nil
  if procName then GAME_NAMES[procName] = nil end
  running[bundleID] = nil
  if procName then running[procName] = nil end
end

local function onAppEvent(name, event, app)
  local key = isGame(app, name)
  if not key then return end

  if event == hs.application.watcher.launched then
    running[key] = true
    -- Let the game finish bringing up its own window before yanking the mode
    -- out from under it.
    hs.timer.doAfter(2, function()
      if running[key] then M.enterGameMode() end
    end)
  elseif event == hs.application.watcher.terminated then
    running[key] = nil
    if next(running) == nil then M.restore() end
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
  local screen = targetScreen()
  print("main display: " .. screen:name())
  print("current: " .. hs.inspect(screen:currentMode()))
  for _, m in pairs(screen:availableModes()) do
    print(string.format("  %dx%d scale=%s freq=%s depth=%s",
      m.w, m.h, tostring(m.scale), tostring(m.freq), tostring(m.depth)))
  end
end

return M
