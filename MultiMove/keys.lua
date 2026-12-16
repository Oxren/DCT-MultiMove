-- The select key: default Q, changeable in config.json, in the ModRack Launcher
-- (mod.json "settings") and on the MultiMove page of the Company menu.
--
--   require("keys").start({ on_select = function(through_walls) end })
--
-- UE4SS cannot remove a key bind while the game runs, so every key a player may
-- choose is bound once at start, and each press is checked against the current
-- value of config.json. Shown keys are the ones the launcher offers in mod.json.
-- Needs DCT ModKit 0.7.1: since then DCT.key watches the keys in dctmk_native.dll
-- and runs on the game thread, so a key and a hook can no longer crash the game.
-- A key with modifiers fires only when exactly those are held, so Shift + key
-- is always separate from key.
--
--   Shift + key   select behind walls (the same as Shift + Q before)
--   keys.capture(done)   wait for the next key press: done(name), for the page in game
--   keys.label()         "Q", "1", "F5", "Page Up": the text on the key cap
--   keys.on_change(fn)   fn() after the key changed; returns a stop function

local M = {}

local DEFAULT = "Q"

local DIGITS = { "ZERO", "ONE", "TWO", "THREE", "FOUR", "FIVE", "SIX", "SEVEN", "EIGHT", "NINE" }

-- The same list the ModRack Launcher offers for a "key" setting (ModSettings.Keys).
local CANDIDATES = {}
do
  for i = 1, 12 do CANDIDATES[#CANDIDATES + 1] = "F" .. i end
  for c = string.byte("A"), string.byte("Z") do CANDIDATES[#CANDIDATES + 1] = string.char(c) end
  for _, d in ipairs(DIGITS) do CANDIDATES[#CANDIDATES + 1] = d end
  for _, name in ipairs({ "PAGE_UP", "PAGE_DOWN", "HOME", "END", "INS", "DEL",
    "UP_ARROW", "DOWN_ARROW", "LEFT_ARROW", "RIGHT_ARROW" }) do CANDIDATES[#CANDIDATES + 1] = name end
  for _, d in ipairs(DIGITS) do CANDIDATES[#CANDIDATES + 1] = "NUM_" .. d end
end

local KNOWN = {}
for _, name in ipairs(CANDIDATES) do KNOWN[name] = true end

local listeners = {}
local capturing                    -- { done = fn } while the page waits for a key
local on_select                    -- fn(through_walls) while the mod is running
local captured_at = -1             -- os.clock() of the last capture: that press does not select
local shift_at = -1                -- os.clock() of the last Shift + key press

local cfg = { select_key = DEFAULT }

local function current() return cfg.select_key end

local function notify()
  for _, fn in ipairs(listeners) do
    local ok, err = pcall(fn)
    if not ok then DCT.warn("select key listener: %s", tostring(err)) end
  end
end

function M.label(name)
  name = name or current()
  for i, d in ipairs(DIGITS) do
    if name == d then return tostring(i - 1) end
    if name == "NUM_" .. d then return "Numpad " .. (i - 1) end
  end
  if #name <= 3 and name ~= "INS" and name ~= "DEL" and name ~= "END" then return name end
  local words = {}
  for word in name:gmatch("[^_]+") do
    words[#words + 1] = word:sub(1, 1) .. word:sub(2):lower()
  end
  return table.concat(words, " ")
end

function M.current() return current() end
function M.is_capturing() return capturing ~= nil end
function M.is_candidate(name) return KNOWN[name] == true end

function M.set_key(name)
  if not KNOWN[name] then return false end
  if current() ~= name then
    cfg.select_key = name
    pcall(DCT.save_config, cfg)
    DCT.log("select key is now %s", M.label())
    notify()
  end
  return true
end

function M.reset() return M.set_key(DEFAULT) end

function M.on_change(fn)
  listeners[#listeners + 1] = fn
  return function()
    for i, f in ipairs(listeners) do
      if f == fn then table.remove(listeners, i) return end
    end
  end
end

-- Wait for the next key press of a candidate key. done(name) is called once; a
-- second capture call replaces the first.
function M.capture(done)
  capturing = { done = done }
  return function() M.cancel_capture() end
end

function M.cancel_capture()
  if capturing then
    local done = capturing.done
    capturing = nil
    if done then pcall(done, nil) end
  end
end

-- The key handlers -----------------------------------------------------------

local function handle(name, through_walls)
  if not M.is_candidate(name) then return end
  if capturing then
    local done = capturing.done
    capturing = nil
    captured_at = os.clock()
    M.set_key(name)
    if done then pcall(done, name) end
    return
  end
  if name ~= current() then return end
  if through_walls then
    shift_at = os.clock()
    if on_select then on_select(true) end
    return
  end
  -- wait a moment so Shift + key is never also handled as a plain key press
  DCT.after(40, function()
    if os.clock() - captured_at < 0.5 then return end
    if os.clock() - shift_at > 0.2 and on_select then on_select(false) end
  end)
end

-- Bind every key the player may choose, once. Missing keys are skipped quietly.
local function bind(name, through_walls)
  local mods = through_walls and { "SHIFT" } or nil
  local ok, err = pcall(DCT.key, name, mods, function() handle(name, through_walls) end)
  if not ok then DCT.warn("select key %s not bound: %s", name, tostring(err)) end
end

local started = false

function M.start(options)
  if started then
    on_select = options and options.on_select or on_select
    return
  end
  started = true
  on_select = options and options.on_select
  cfg = DCT.config({ select_key = DEFAULT })
  if not KNOWN[cfg.select_key] then
    DCT.warn("config.json: select_key %s is not a known key, using %s", tostring(cfg.select_key), DEFAULT)
    cfg.select_key = DEFAULT
  end
  -- every key is bound with and without Shift: UE4SS matches modifiers exactly
  for _, name in ipairs(CANDIDATES) do
    bind(name, false)
    bind(name, true)
  end
  -- Esc cancels waiting for a key on the MultiMove page
  pcall(DCT.key, "ESCAPE", function()
    if capturing then M.cancel_capture() end
  end)
  DCT.log("select key: %s (change it in the launcher settings or on the MultiMove page)", M.label())
end

return M
