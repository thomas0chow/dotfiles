-- Switch the main display between two explicit modes: a HiDPI scaled desktop
-- mode, and native 1080p while a game is running.
--
-- The desktop mode renders a 5120x2880 framebuffer to drive 3840x2160; game
-- mode renders exactly 1920x1080. That is the point -- it is a large drop in
-- what the GPU has to push for the duration of the match.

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
-- freq 144 is an explicit opt-in that overrides resolveMode()'s default of
-- never exceeding the refresh already in use. It is safe here on bandwidth
-- grounds: 1920x1080@144 is ~299 Mpx/s against the ~498 Mpx/s the link
-- already carries for the 3840x2160@60 desktop mode. Note that 3840x2160@144
-- is advertised by this panel but NOT deliverable -- it drops the monitor to
-- "looking for signal" -- so do not raise the resolution and the refresh
-- together.
local GAME_MODE = { w = 1920, h = 1080, scale = 1, freq = 144 }

-- Where the display goes whenever no game is running: a HiDPI scaled mode, so
-- the panel is still driven at 3840x2160@60 but the UI renders at 2x and text
-- stays readable. Native 3840x2160 at scale 1 is the same signal and makes
-- everything far too small on a 27" panel.
--
-- freq is pinned at 60 because 4K is where the link runs out of headroom: this
-- panel advertises 3840x2160@144 but cannot deliver it over this cable, and
-- selecting it dropped the monitor to "looking for signal".
local DESKTOP_MODE = { w = 2560, h = 1440, scale = 2, freq = 60 }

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
  return apply(GAME_MODE)
end

-- Named restore() for history, but it is not a restore: it always goes to
-- DESKTOP_MODE rather than to whatever happened to be set before the game
-- launched. That makes the non-game state deterministic -- if a match is
-- interrupted, or Hammerspoon reloads mid-game, the display still ends up at
-- 4K rather than stuck in 1080p.
function M.restore()
  return apply(DESKTOP_MODE)
end

function M.desktopMode()
  return apply(DESKTOP_MODE)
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
