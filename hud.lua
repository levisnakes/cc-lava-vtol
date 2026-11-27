-- Lava VTOL HUD: a flight HUD on Advanced Peripherals Smart Glasses for the
-- Lava VTOL plane. The plane's computer (vtol.lua, with a wireless or ender
-- modem) sends its flight data; this program runs ON the glasses (they need
-- an Overlay Module and an ender modem upgrade) and draws it:
--
--   centre   artificial horizon + pitch ladder, plane symbol, bank
--   left     speed and climb        right   height above ground, altitude
--   top      heading                corners mode, throttle, fuel, warnings

HUD_PROTOCOL = "lavavtol-hud"   -- must match HUD_PROTOCOL in vtol.lua
COLOUR = 0x42F57B               -- HUD green
WARN_COLOUR = 0xFF5555
DIM_COLOUR = 0xB8C7D6
PIXELS_PER_DEGREE = 3           -- how far the horizon moves per degree of nose up/down
LINK_TIMEOUT = 1.5              -- seconds without data before "NO LINK"
AUTO_UPDATE = true              -- install new versions from GitHub automatically, keeping these settings

-- Settings in /config.lua override the ones above. Use it for anything you
-- don't want to retype: it survives reinstalls and updates, and one file can
-- be shared by every computer (each program ignores settings it doesn't use).
do
  local path = "/config.lua"
  if fs.exists(path) then
    local fn, err = loadfile(path, "t", _ENV)
    if fn then
      local ok, runErr = pcall(fn)
      if not ok then printError("config.lua: " .. tostring(runErr)) sleep(3) end
    else
      printError("config.lua: " .. tostring(err))
      sleep(3)
    end
  end
end

-- ============================================================ overlay

local VERSION = "1.0.0"
local OVERLAY = "advancedperipherals:overlay"

local glasses = peripheral.find("smart_glasses")
if not glasses then error("Run this on the Smart Glasses (it needs an Overlay Module)", 0) end
local ov = glasses.getModule(OVERLAY)
if not ov then
  print("Put an Overlay Module in the glasses...")
  repeat local _, id = os.pullEvent("glasses_module") until id == OVERLAY
  ov = glasses.getModule(OVERLAY)
end
ov.clear()
ov.setAutoUpdate(false) -- one batched update per frame

local function set(obj, key, value) obj["set" .. key:sub(1, 1):upper() .. key:sub(2)](value) end
local function props(obj, t) for k, v in pairs(t) do set(obj, k, v) end end
local function unpack2(a, b) if type(a) == "table" then return a[1], a[2] end return a, b end

local W, H = unpack2(ov.getGuiSize())
W, H = W or 427, H or 240
local cx, cy = math.floor(W / 2), math.floor(H / 2)

local function text(x, y, s, colour)
  return ov.createText({ x = x, y = y, content = s or "", color = colour or COLOUR, shadow = true })
end
local function line(colour, width)
  return ov.createLine({ x = cx, y = cy, endX = cx, endY = cy, width = width or 1, color = colour or COLOUR, opacity = 1 })
end
local function rect(x, y, w, h, colour, opacity)
  return ov.createRectangle({ x = x, y = y, sizeX = w, sizeY = h, color = colour, opacity = opacity or 1 })
end
local function show(obj, on) set(obj, "opacity", on and 1 or 0) end

-- ============================================================ HUD objects

local O = {}

-- plane symbol: fixed in the middle
O.wingL = ov.createLine({ x = cx - 34, y = cy, endX = cx - 12, endY = cy, width = 2, color = COLOUR, opacity = 1 })
O.wingR = ov.createLine({ x = cx + 12, y = cy, endX = cx + 34, endY = cy, width = 2, color = COLOUR, opacity = 1 })
O.finL = ov.createLine({ x = cx - 12, y = cy, endX = cx - 6, endY = cy + 6, width = 2, color = COLOUR, opacity = 1 })
O.finR = ov.createLine({ x = cx + 12, y = cy, endX = cx + 6, endY = cy + 6, width = 2, color = COLOUR, opacity = 1 })
O.dot = rect(cx - 1, cy - 1, 3, 3, COLOUR, 1)

-- horizon and pitch ladder (moved every frame)
O.horizon = line(COLOUR, 1)
local LADDER = { -20, -10, 10, 20 }
O.ladder, O.ladderL, O.ladderR = {}, {}, {}
for i, p in ipairs(LADDER) do
  O.ladder[i] = line(COLOUR, 1)
  O.ladderL[i] = text(0, 0, tostring(math.abs(p)))
  O.ladderR[i] = text(0, 0, tostring(math.abs(p)))
end
O.bankText = text(cx - 20, cy + 52, "")

-- heading (top)
O.hdgBg = rect(cx - 34, 6, 68, 14, 0x000000, 0.35)
O.hdg = text(cx - 28, 9, "")

-- speed (left) and height (right)
local LX, RX = cx - 150, cx + 92
O.spdBg = rect(LX - 4, cy - 16, 62, 34, 0x000000, 0.35)
O.spdLabel = text(LX, cy - 13, "SPD", DIM_COLOUR)
O.spd = text(LX + 22, cy - 13, "")
O.vs = text(LX, cy + 3, "")
O.altBg = rect(RX - 4, cy - 16, 64, 34, 0x000000, 0.35)
O.aglLabel = text(RX, cy - 13, "AGL", DIM_COLOUR)
O.agl = text(RX + 22, cy - 13, "")
O.alt = text(RX, cy + 3, "")

-- mode (top left)
O.modeBg = rect(6, 6, 74, 14, COLOUR, 0.25)
O.mode = text(10, 9, "")

-- throttle (bottom left): 15 steps
local TX, TY, TH = 10, H - 76, 60
O.thrBg = rect(TX, TY, 8, TH, 0x000000, 0.45)
O.thrFill = rect(TX, TY + TH, 8, 0, COLOUR, 0.9)
O.thrText = text(TX + 12, TY + TH - 9, "")
O.boost = text(TX + 12, TY + TH - 21, "BOOST", WARN_COLOUR)
O.assist = text(TX + 12, TY, "")
O.fbw = text(TX + 12, TY + 12, "")

-- fuel (bottom right)
O.lava = text(W - 96, H - 30, "")
O.diesel = text(W - 96, H - 18, "")

-- warning (bottom middle) and link
O.warn = text(cx - 80, H - 30, "", WARN_COLOUR)
O.link = text(cx - 22, cy - 40, "NO LINK", WARN_COLOUR)

-- ============================================================ drawing

local DIRS = { "N", "NE", "E", "SE", "S", "SW", "W", "NW" }
local MODES = {
  off = "OFF", takeoff = "TAKE OFF", hover = "HOVER", ["goto"] = "GOTO", land = "LAND",
  manual = "MANUAL", level = "LEVEL", plane = "PLANE",
}
local data, lastData = nil, -math.huge

local function fmt(n, f) return n and string.format(f, n) or "--" end

-- a horizon-like line at `pitch` degrees: centred on the screen centre,
-- moved along the "down" normal and tilted by the bank
local function placePitchLine(obj, nose, bank, pitch, halfLen)
  local b = math.rad(bank)
  local dx, dy = math.cos(b), -math.sin(b)        -- along the line (bank right: right end up)
  local nx, ny = math.sin(b), math.cos(b)         -- towards the ground
  local off = (nose - pitch) * PIXELS_PER_DEGREE
  local mx, my = cx + nx * off, cy + ny * off
  props(obj, { x = mx - dx * halfLen, y = my - dy * halfLen, endX = mx + dx * halfLen, endY = my + dy * halfLen })
  return mx, my, dx, dy, off
end

local function draw()
  local now = os.clock()
  local linked = data ~= nil and now - lastData < LINK_TIMEOUT
  show(O.link, not linked)
  if not data then
    ov.update()
    return
  end
  local d = data
  local nose, bank = d.nose or 0, d.bank or 0

  -- horizon + ladder (hidden outside the middle of the view)
  local _, _, _, _, off = placePitchLine(O.horizon, nose, bank, 0, 110)
  show(O.horizon, math.abs(off) < 90)
  for i, p in ipairs(LADDER) do
    local mx, my, dx, dy, o = placePitchLine(O.ladder[i], nose, bank, p, 22)
    local on = math.abs(o) < 80
    show(O.ladder[i], on)
    show(O.ladderL[i], on)
    show(O.ladderR[i], on)
    props(O.ladderL[i], { x = mx - dx * 36 - 6, y = my - dy * 36 - 4 })
    props(O.ladderR[i], { x = mx + dx * 30, y = my + dy * 30 - 4 })
  end
  local bankWord = math.abs(bank) < 2 and "LEVEL" or string.format("%d %s", math.floor(math.abs(bank) + 0.5), bank > 0 and "R" or "L")
  set(O.bankText, "content", "BANK " .. bankWord)

  -- heading, speed, height
  local h = d.heading or 0
  set(O.hdg, "content", string.format("%03d %s", math.floor(h + 0.5) % 360, DIRS[math.floor((h + 22.5) / 45) % 8 + 1]))
  set(O.spd, "content", fmt(d.speed, "%.0f"))
  set(O.vs, "content", "VS " .. fmt(d.climb, "%+.1f"))
  set(O.agl, "content", fmt(d.agl, "%.0f"))
  set(O.alt, "content", "Y  " .. fmt(d.y, "%.0f"))

  -- mode, throttle, assists
  set(O.mode, "content", MODES[d.mode] or tostring(d.mode):upper())
  local level = math.floor((d.rear or 0) * 15 + 0.5)
  local fill = math.floor(TH * (d.rear or 0) + 0.5)
  props(O.thrFill, { y = TY + TH - fill, sizeY = fill, color = d.boost and WARN_COLOUR or COLOUR })
  set(O.thrText, "content", d.mode == "plane" and string.format("THR %d", level) or "")
  show(O.boost, d.boost)
  set(O.assist, "content", (d.assist or 0) > 0 and string.format("LIFT %d%%", math.floor(d.assist * 100 + 0.5)) or "")
  set(O.fbw, "content", d.mode == "plane" and (d.fbw and "FBW" or "MANUAL FLAPS") or "")

  -- fuel and the first problem the plane's computer reports
  set(O.lava, "content", "LAVA " .. fmt(d.lava, "%.0f"))
  set(O.diesel, "content", d.diesel and d.diesel > 0 and ("DSL  " .. fmt(d.diesel, "%.0f")) or "")
  local warn = d.warn or ""
  if #warn > 34 then warn = warn:sub(1, 33) .. "." end
  set(O.warn, "content", warn)
  props(O.warn, { x = cx - #warn * 3 })

  ov.update()
end

local function receiveLoop()
  local m = peripheral.find("modem")
  if not m then error("The glasses need an ender (or wireless) modem upgrade to hear the plane", 0) end
  local name = peripheral.getName(m)
  if not rednet.isOpen(name) then rednet.open(name) end
  while true do
    local _, msg = rednet.receive(HUD_PROTOCOL, 1)
    if type(msg) == "table" and msg.v == 1 then
      data, lastData = msg, os.clock()
    end
  end
end

local function drawLoop()
  while true do
    local ok, err = pcall(draw)
    if not ok then
      term.setCursorPos(1, 3)
      term.clearLine()
      term.write("draw: " .. tostring(err))
    end
    sleep(0.05)
  end
end

local function readyToUpdate() return true end

-- ============================================================ auto-update

-- Every UPDATE_CHECK_MINUTES this checks GitHub for a newer version. A new
-- version is downloaded, checked that it loads, given your current settings
-- (the UPPERCASE lines at the top of this file), saved, and the computer
-- reboots into it. Set AUTO_UPDATE = false at the top to turn this off.
local UPDATE_REPO = "levisnakes/cc-lava-vtol"
local UPDATE_FILE = "hud.lua"
local UPDATE_CHECK_MINUTES = 15
local PROGRAM_PATH = (shell and shell.getRunningProgram()) or "startup.lua"
local SHA_FILE = "/.version_" .. UPDATE_FILE

-- Settings are the top-of-file assignments to UPPERCASE names, before the
-- first "local" line or "-- ====" section. Tables can span several lines.
local function splitSettings(src)
  local settings, rest = {}, {}
  local inSettings = true
  for line in (src .. "\n"):gmatch("(.-)\n") do
    if inSettings and (line:match("^local ") or line:match("^%-%- ====")) then inSettings = false end
    table.insert(inSettings and settings or rest, line)
  end
  return settings, rest
end

local function braceDelta(line)
  local code = line:gsub('"[^"]*"', ""):gsub("%-%-.*$", "")
  local _, opens = code:gsub("{", "")
  local _, closes = code:gsub("}", "")
  return opens - closes
end

-- [NAME] = the full statement text, possibly several lines
local function statements(lines)
  local out = {}
  local i = 1
  while i <= #lines do
    local name = lines[i]:match("^([%u_][%u%d_]*)%s*=")
    if name then
      local block = { lines[i] }
      local depth = braceDelta(lines[i])
      while depth > 0 and i < #lines do
        i = i + 1
        table.insert(block, lines[i])
        depth = depth + braceDelta(lines[i])
      end
      out[name] = table.concat(block, "\n")
    end
    i = i + 1
  end
  return out
end

-- New file, with each setting that already exists replaced by your value.
local function mergeSettings(oldSrc, newSrc)
  local oldSettings = statements((splitSettings(oldSrc)))
  local newSettings, rest = splitSettings(newSrc)
  local out = {}
  local i = 1
  while i <= #newSettings do
    local line = newSettings[i]
    local name = line:match("^([%u_][%u%d_]*)%s*=")
    if name and oldSettings[name] then
      table.insert(out, oldSettings[name])
      local depth = braceDelta(line)
      while depth > 0 and i < #newSettings do
        i = i + 1
        depth = depth + braceDelta(newSettings[i])
      end
    else
      table.insert(out, line)
    end
    i = i + 1
  end
  for _, line in ipairs(rest) do table.insert(out, line) end
  local merged = table.concat(out, "\n")
  -- splitting added one trailing newline's worth of empty line; match the source
  if newSrc:sub(-1) == "\n" and merged:sub(-1) ~= "\n" then merged = merged .. "\n" end
  return (merged:gsub("\n\n$", "\n"))
end

local function fetch(url, headers)
  local ok, h = pcall(http.get, url, headers)
  if not ok or not h then return nil end
  local body = h.readAll()
  h.close()
  return body
end

local function readText(path)
  if not fs.exists(path) then return nil end
  local f = fs.open(path, "r")
  local t = f.readAll()
  f.close()
  return t
end

local function writeText(path, text)
  local f = fs.open(path, "w")
  f.write(text)
  f.close()
end

local function checkForUpdate(atBoot)
  if AUTO_UPDATE == false or not http then return end
  local sha = fetch("https://api.github.com/repos/" .. UPDATE_REPO .. "/commits/main",
    { ["Accept"] = "application/vnd.github.sha", ["User-Agent"] = "cc-auto-update" })
  if not sha then return end
  sha = sha:match("^%s*(%x+)%s*$")
  if not sha or #sha < 40 or readText(SHA_FILE) == sha then return end

  local newSrc = fetch("https://raw.githubusercontent.com/" .. UPDATE_REPO .. "/" .. sha .. "/" .. UPDATE_FILE)
  if not newSrc or not load(newSrc, UPDATE_FILE) then return end
  local oldSrc = readText(PROGRAM_PATH)
  if not oldSrc then return end
  local merged = mergeSettings(oldSrc, newSrc)
  if not load(merged, UPDATE_FILE) then return end
  if merged == oldSrc then
    writeText(SHA_FILE, sha)
    return
  end

  -- at boot nothing is running yet, so there is nothing to wait for
  while not atBoot and not readyToUpdate() do sleep(5) end
  writeText(PROGRAM_PATH .. ".old", oldSrc)
  writeText(PROGRAM_PATH, merged)
  writeText(SHA_FILE, sha)
  term.setBackgroundColor(colors.black)
  term.clear()
  term.setCursorPos(1, 1)
  print("Updated to " .. sha:sub(1, 7) .. ", restarting...")
  if not atBoot then sleep(1) end
  os.reboot()
end

local function updateLoop()
  while true do
    sleep(UPDATE_CHECK_MINUTES * 60)
    pcall(checkForUpdate)
  end
end

-- Check for a new version as soon as the computer starts, before the
-- program runs, so a restart always picks up the latest version.
local function bootUpdate()
  if AUTO_UPDATE == false or not http then return end
  term.setBackgroundColor(colors.black)
  term.clear()
  term.setCursorPos(1, 1)
  print("Checking for updates...")
  pcall(checkForUpdate, true)
end

-- ============================================================ main

bootUpdate()
term.clear()
term.setCursorPos(1, 1)
print("Lava VTOL HUD " .. VERSION)
print("listening on " .. HUD_PROTOCOL)
local okRun, err = pcall(parallel.waitForAny, receiveLoop, drawLoop, updateLoop)
pcall(ov.clear)
pcall(ov.update)
if not okRun then printError(err) end
