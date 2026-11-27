-- Lava VTOL HUD: a fighter-style flight HUD on Advanced Peripherals Smart
-- Glasses for the Lava VTOL plane. The plane's computer (vtol.lua, with a
-- wireless or ender modem) sends its flight data; this runs ON the glasses
-- (Overlay Module + ender modem upgrade) and draws it:
--
--   centre        plane symbol and a split horizon line - nothing else
--   top           sliding compass tape, heading, warnings
--   left / right  speed / height boxes with climb
--   bottom left   15-bar throttle with afterburner (CTRL) and lift assist
--   bottom right  fuel; top right mode (top left is left for a minimap)

HUD_PROTOCOL = "lavavtol-hud"   -- must match HUD_PROTOCOL in vtol.lua
COLOUR = 0x7CFFB2               -- HUD green
AMBER = 0xFFB347
RED = 0xFF4D4D
DIM = 0x9FB8C8
PANEL = 0x061018                -- dark glass behind the instruments
PIXELS_PER_DEGREE = 3           -- how far the horizon moves per degree of nose up/down
LINK_TIMEOUT = 3                -- seconds without data before "NO LINK"
GUI_W = nil                     -- screen size in GUI units (window / GUI scale); nil = ask the glasses
GUI_H = nil                     --   e.g. 640 x 345 for 1920 x 1080 at GUI scale 3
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

local VERSION = "2.1.1"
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

-- Text can't be hidden with opacity: Minecraft draws text whose colour has
-- (almost) no alpha as fully solid. So text is hidden by blanking it, and the
-- wanted content is kept to put back when it is shown again.
local isText, textContent, textHidden = {}, {}, {}
local function rawSet(obj, key, value) obj["set" .. key:sub(1, 1):upper() .. key:sub(2)](value) end
local function set(obj, key, value)
  if isText[obj] then
    if key == "content" then
      textContent[obj] = value
      if textHidden[obj] then return end
    elseif key == "opacity" then
      local hide = value <= 0.01
      if hide ~= (textHidden[obj] or false) then
        textHidden[obj] = hide
        rawSet(obj, "content", hide and "" or (textContent[obj] or ""))
      end
      return
    end
  end
  rawSet(obj, key, value)
end
local function props(obj, t) for k, v in pairs(t) do set(obj, k, v) end end
local function unpack2(a, b) if type(a) == "table" then return a[1], a[2] end return a, b end

-- getGuiSize gives the window in real pixels plus the GUI scale; the overlay
-- draws in GUI-scaled units. The size is 0 until the client has sent it.
local function guiSize()
  if GUI_W and GUI_H then return GUI_W, GUI_H end
  local a, b, c = ov.getGuiSize()
  if type(a) == "table" then a, b, c = a[1], a[2], a[3] end
  if not a or not b or a <= 0 or b <= 0 then return nil end
  local scale = (c and c > 0) and c or 1
  return math.floor(a / scale), math.floor(b / scale)
end

local W, H, cx, cy
do
  local w, h
  -- the glasses only send the window size when it changes, so it may never
  -- come: wait a moment, then assume 1080p at GUI scale 3 and keep asking
  for _ = 1, 8 do
    w, h = guiSize()
    if w then break end
    sleep(0.25)
  end
  W, H = w or 640, h or 345
  if not w then
    print("No screen size from the glasses yet:")
    print("using 640x345. Resize the window or set")
    print("GUI_W / GUI_H at the top of this file.")
  end
  cx, cy = math.floor(W / 2), math.floor(H / 2)
end

local function text(x, y, s, colour)
  local obj = ov.createText({ x = x, y = y, content = s or "", color = colour or COLOUR, shadow = true })
  isText[obj], textContent[obj] = true, s or ""
  return obj
end
local function line(x1, y1, x2, y2, colour, width, opacity)
  return ov.createLine({ x = x1, y = y1, endX = x2, endY = y2, width = width or 1, color = colour or COLOUR, opacity = opacity or 1 })
end
local function rect(x, y, w, h, colour, opacity)
  return ov.createRectangle({ x = x, y = y, sizeX = w, sizeY = h, color = colour, opacity = opacity or 1 })
end
local function show(obj, on) set(obj, "opacity", on and 1 or 0) end
local function textW(s) return #s * 6 end   -- Minecraft's font: about 6 GUI pixels a character

-- a box outline with notched corners (four lines + four tiny corner ticks)
local function frame(x, y, w, h, colour)
  local c = colour or COLOUR
  local f = {
    line(x + 3, y, x + w - 3, y, c, 1, 0.9), line(x + 3, y + h, x + w - 3, y + h, c, 1, 0.9),
    line(x, y + 3, x, y + h - 3, c, 1, 0.9), line(x + w, y + 3, x + w, y + h - 3, c, 1, 0.9),
  }
  return f
end

-- ============================================================ instruments

local O = {}
local TAPE_W, TAPE_Y = 170, 8
local BOX_W, BOX_H = 46, 30
local SEG_H, SEG_GAP, SEG_W = 4, 1, 14
local LIFT_W, FW = 48, 82
local TAPE_X, LX, RX, BY, TX, TY0, TTOP, LIFT_X, LIFT_Y, FX

-- every overlay object, laid out for the current W x H
local function build()
  ov.clear()
  O = {}
  isText, textContent, textHidden = {}, {}, {}

  -- centre: plane symbol (a small "W") - fixed
  do
    local c = COLOUR
    line(cx - 18, cy, cx - 8, cy, c, 2)
    line(cx - 8, cy, cx - 4, cy + 5, c, 2)
    line(cx - 4, cy + 5, cx, cy, c, 2)
    line(cx, cy, cx + 4, cy + 5, c, 2)
    line(cx + 4, cy + 5, cx + 8, cy, c, 2)
    line(cx + 8, cy, cx + 18, cy, c, 2)
  end
  -- centre: the horizon, split so the middle stays clear
  O.horizonL = line(cx, cy, cx, cy, COLOUR, 1)
  O.horizonR = line(cx, cy, cx, cy, COLOUR, 1)
  O.horizonTickL = line(cx, cy, cx, cy, COLOUR, 1)
  O.horizonTickR = line(cx, cy, cx, cy, COLOUR, 1)

  -- top: compass tape, 2 px per degree, +-40 degrees shown
  TAPE_X = cx - TAPE_W / 2
  rect(TAPE_X, TAPE_Y, TAPE_W, 16, PANEL, 0.35)
  line(TAPE_X, TAPE_Y + 16, TAPE_X + TAPE_W, TAPE_Y + 16, COLOUR, 1, 0.6)
  O.tick, O.tickLabel = {}, {}
  for i = 1, 18 do
    O.tick[i] = line(0, 0, 0, 0, COLOUR, 1)
    O.tickLabel[i] = text(0, 0, "", DIM)
  end
  line(cx, TAPE_Y + 17, cx - 4, TAPE_Y + 22, COLOUR, 1)   -- caret under the tape
  line(cx, TAPE_Y + 17, cx + 4, TAPE_Y + 22, COLOUR, 1)
  rect(cx - 15, TAPE_Y + 23, 30, 12, PANEL, 0.6)
  frame(cx - 15, TAPE_Y + 23, 30, 12)
  O.hdg = text(cx - 9, TAPE_Y + 25, "")

  -- top: warning pill (red, flashing) under the heading
  O.warnBg = rect(cx - 60, TAPE_Y + 40, 120, 12, RED, 0.25)
  O.warn = text(cx - 50, TAPE_Y + 42, "", RED)

  -- mode tag, fly-by-wire under it
  -- top right: Xaero's minimap usually has the top left
  local MX = W - 8 - 65
  O.modeBg = rect(MX, 8, 62, 13, PANEL, 0.45)
  rect(MX + 62, 8, 3, 13, COLOUR, 1)
  O.mode = text(MX + 5, 11, "")
  O.fbw = text(MX + 5, 24, "", DIM)

  -- left / right: speed and height boxes (framed, numbers right-aligned)
  LX, RX = 26, W - 26 - BOX_W
  BY = cy - BOX_H / 2
  rect(LX, BY, BOX_W, BOX_H, PANEL, 0.4)
  frame(LX, BY, BOX_W, BOX_H)
  text(LX, BY - 11, "SPD", DIM)
  O.spd = text(LX + 6, BY + 5, "")
  O.vs = text(LX + 6, BY + 17, "", DIM)
  rect(RX, BY, BOX_W, BOX_H, PANEL, 0.4)
  frame(RX, BY, BOX_W, BOX_H)
  text(RX + BOX_W - textW("ALT"), BY - 11, "ALT", DIM)
  O.agl = text(RX + 6, BY + 5, "")
  O.y = text(RX + 6, BY + 17, "", DIM)
  -- small pointers into the boxes, toward the centre
  line(LX + BOX_W, cy, LX + BOX_W + 5, cy, COLOUR, 1)
  line(RX - 5, cy, RX, cy, COLOUR, 1)

  -- bottom left: throttle, 15 bars stacked upward
  TX = 12
  TY0 = H - 14                         -- bottom of the lowest bar
  TTOP = TY0 - 15 * (SEG_H + SEG_GAP)
  rect(TX - 3, TTOP - 4, SEG_W + 6, TY0 - TTOP + 7, PANEL, 0.4)
  O.seg = {}
  for i = 1, 15 do
    local y = TY0 - i * (SEG_H + SEG_GAP) + SEG_GAP
    O.seg[i] = rect(TX, y, SEG_W, SEG_H, COLOUR, 0.15)
  end
  text(TX - 2, TTOP - 15, "THR", DIM)
  O.thr = text(TX + SEG_W + 6, TY0 - 9, "")
  O.ab = rect(TX + SEG_W + 5, TTOP, 18, 11, RED, 0.85)
  O.abText = text(TX + SEG_W + 8, TTOP + 2, "AB", 0xFFFFFF)
  -- lift assist: a thin horizontal bar beside the throttle
  LIFT_X, LIFT_Y = TX + SEG_W + 6, TTOP + 22
  O.liftLabel = text(LIFT_X, LIFT_Y, "VTOL", DIM)
  O.liftBg = rect(LIFT_X, LIFT_Y + 11, LIFT_W, 3, PANEL, 0.6)
  O.lift = rect(LIFT_X, LIFT_Y + 11, 0, 3, AMBER, 1)

  -- bottom right: fuel bars
  FX = W - 96
  O.lavaLabel = text(FX, H - 40, "LAVA", DIM)
  O.lavaVal = text(FX + FW - 36, H - 40, "")
  rect(FX, H - 30, FW, 3, PANEL, 0.6)
  O.lavaBar = rect(FX, H - 30, 0, 3, 0xFF7A2F, 1)
  O.dslLabel = text(FX, H - 22, "DIESEL", DIM)
  O.dslVal = text(FX + FW - 36, H - 22, "")
  O.dslBg = rect(FX, H - 12, FW, 3, PANEL, 0.6)
  O.dslBar = rect(FX, H - 12, 0, 3, 0xFFE15C, 1)

  -- link lost
  O.linkBg = rect(cx - 34, cy + 24, 68, 14, RED, 0.25)
  O.link = text(cx - 21, cy + 27, "NO LINK", RED)
end
build()

-- ============================================================ drawing

local DIRS = { [0] = "N", [90] = "E", [180] = "S", [270] = "W" }
local MODES = {
  off = "PARKED", takeoff = "TAKEOFF", hover = "HOVER", ["goto"] = "AUTO", land = "LANDING",
  manual = "MANUAL", level = "LEVEL", plane = "PLANE",
}
local data, lastData, packets = nil, -math.huge, 0

local function num(n, f) return n and string.format(f, n) or "--" end
local function right(obj, xRight, s) props(obj, { content = s, x = xRight - textW(s) }) end

local function drawHorizon(nose, bank)
  local b = math.rad(bank)
  local dx, dy = math.cos(b), -math.sin(b)            -- along the horizon (bank right: right end up)
  local nx, ny = math.sin(b), math.cos(b)             -- towards the ground
  local off = math.max(-70, math.min(70, nose * PIXELS_PER_DEGREE))
  local mx, my = cx + nx * off, cy + ny * off
  local gap, len = 34, 120
  props(O.horizonL, { x = mx - dx * len, y = my - dy * len, endX = mx - dx * gap, endY = my - dy * gap })
  props(O.horizonR, { x = mx + dx * gap, y = my + dy * gap, endX = mx + dx * len, endY = my + dy * len })
  -- short ticks pointing at the ground at the inner ends
  props(O.horizonTickL, { x = mx - dx * gap, y = my - dy * gap, endX = mx - dx * gap + nx * 5, endY = my - dy * gap + ny * 5 })
  props(O.horizonTickR, { x = mx + dx * gap, y = my + dy * gap, endX = mx + dx * gap + nx * 5, endY = my + dy * gap + ny * 5 })
end

local function drawTape(heading)
  local first = math.floor((heading - 40) / 5) * 5
  local i = 0
  for deg = first, first + 85, 5 do
    i = i + 1
    if i > #O.tick then break end
    local x = cx + (deg - heading) * 2
    local inside = x >= TAPE_X + 2 and x <= TAPE_X + TAPE_W - 2
    local d = deg % 360
    local major = d % 10 == 0
    props(O.tick[i], { x = x, y = TAPE_Y + 16, endX = x, endY = TAPE_Y + (major and 10 or 13), opacity = inside and 1 or 0 })
    local label = ""
    if d % 30 == 0 then label = DIRS[d] or tostring(math.floor(d / 10)) end
    props(O.tickLabel[i], { content = label, x = x - textW(label) / 2 + 1, y = TAPE_Y + 2,
                            opacity = (inside and label ~= "" and math.abs(x - cx) > 14) and 1 or 0 })
  end
  for j = i + 1, #O.tick do show(O.tick[j], false) show(O.tickLabel[j], false) end
end

local function draw()
  local now = os.epoch("utc") / 1000
  local linked = data ~= nil and now - lastData < LINK_TIMEOUT
  local blink = math.floor(now * 3) % 2 == 0
  show(O.link, not linked)
  show(O.linkBg, not linked)
  if not linked then
    local msg = data and string.format("NO LINK %ds", math.min(99, math.floor(now - lastData))) or "NO LINK"
    props(O.link, { content = msg, x = cx - textW(msg) / 2 + 1 })
    props(O.linkBg, { x = cx - textW(msg) / 2 - 6, sizeX = textW(msg) + 12 })
  end
  if not data then
    show(O.warn, false) show(O.warnBg, false) show(O.ab, false) show(O.abText, false)
    ov.update()
    return
  end
  local d = data

  drawHorizon(d.nose or 0, d.bank or 0)
  local hdg = (d.heading or 0) % 360
  drawTape(hdg)
  props(O.hdg, { content = string.format("%03d", math.floor(hdg + 0.5) % 360) })

  -- speed / height
  right(O.spd, LX + BOX_W - 6, num(d.speed, "%.0f"))
  local vs = d.climb or 0
  right(O.vs, LX + BOX_W - 6, (vs >= 0 and "^" or "v") .. num(math.abs(vs), "%.1f"))
  right(O.agl, RX + BOX_W - 6, num(d.agl, "%.0f"))
  right(O.y, RX + BOX_W - 6, "Y" .. num(d.y, "%.0f"))

  -- mode / fly-by-wire
  set(O.mode, "content", MODES[d.mode] or tostring(d.mode):upper())
  set(O.fbw, "content", d.mode == "plane" and (d.fbw and "FBW" or "DIRECT") or "")

  -- throttle: lit bars green to 8, amber to 12, red to 15; all red on afterburner
  local level = math.floor((d.rear or 0) * 15 + 0.5)
  for i = 1, 15 do
    local lit = i <= level
    local c = d.boost and RED or (i <= 8 and COLOUR or (i <= 12 and AMBER or RED))
    props(O.seg[i], { color = c, opacity = lit and (d.boost and (blink and 1 or 0.7) or 0.95) or 0.15 })
  end
  right(O.thr, TX + SEG_W + 6 + textW("15"), string.format("%d", level))
  show(O.ab, d.boost and blink)
  show(O.abText, d.boost)

  -- lift assist (the bottom thrusters helping in PLANE mode, or hovering)
  local lift = d.mode == "plane" and (d.assist or 0) or ((d.mode ~= "off" and d.mode ~= "plane") and 1 or 0)
  set(O.lift, "sizeX", math.floor(LIFT_W * lift + 0.5))
  show(O.lift, lift > 0.01)
  show(O.liftLabel, lift > 0)
  show(O.liftBg, lift > 0)

  -- fuel: bars against a full Create tank (8 buckets per block isn't known here, so 32000 = full bar)
  local lava = d.lava or 0
  set(O.lavaVal, "content", num(d.lava and d.lava / 1000, "%.1fB"))
  set(O.lavaBar, "sizeX", math.floor(FW * math.min(1, lava / 32000) + 0.5))
  set(O.lavaBar, "color", lava < 2000 and (blink and RED or 0xFF7A2F) or 0xFF7A2F)
  show(O.lavaBar, lava >= 16)
  local dsl = d.diesel
  local hasDsl = dsl ~= nil and dsl > 0
  show(O.dslLabel, hasDsl) show(O.dslVal, hasDsl) show(O.dslBg, hasDsl) show(O.dslBar, hasDsl)
  if hasDsl then
    set(O.dslVal, "content", string.format("%.1fB", dsl / 1000))
    set(O.dslBar, "sizeX", math.floor(FW * math.min(1, dsl / 32000) + 0.5))
  end

  -- warning pill, flashing
  local warn = d.warn or ""
  if #warn > 30 then warn = warn:sub(1, 29) .. "." end
  local on = warn ~= ""
  if on then
    local w = textW(warn) + 12
    props(O.warnBg, { x = cx - w / 2, sizeX = w, opacity = blink and 0.35 or 0.2 })
    props(O.warn, { content = warn, x = cx - textW(warn) / 2 + 1, opacity = 1 })
  else
    show(O.warnBg, false) show(O.warn, false)
  end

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
      data, lastData = msg, os.epoch("utc") / 1000
      packets = packets + 1
    end
  end
end

-- the window or GUI scale changed: lay everything out again
local nextSizeCheck = 0
local function checkSize()
  if os.clock() < nextSizeCheck then return end
  nextSizeCheck = os.clock() + 1
  local w, h = guiSize()
  if w and (w ~= W or h ~= H) then
    W, H = w, h
    cx, cy = math.floor(W / 2), math.floor(H / 2)
    build()
  end
end

local function statusLoop()
  local last = 0
  while true do
    sleep(2)
    term.setCursorPos(1, 4)
    term.clearLine()
    term.write(string.format("data: %.1f / s   screen %dx%d", (packets - last) / 2, W, H))
    last = packets
  end
end

local function drawLoop()
  while true do
    pcall(checkSize)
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
local okRun, err = pcall(parallel.waitForAny, receiveLoop, drawLoop, statusLoop, updateLoop)
pcall(ov.clear)
pcall(ov.update)
if not okRun then printError(err) end
