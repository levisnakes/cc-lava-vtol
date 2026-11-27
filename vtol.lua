-- Lava VTOL: flies a Sable ship that takes off on downward thrusters and
-- cruises on a rear thruster, through a Rocket Pilot Flight Controller
-- (peripheral) on the same wired network as this computer.
--
--   Lift thrusters (nozzles down) hold the height and tilt the plane to
--   move sideways or brake. Forward thrusters (nozzles out the back) push
--   whenever the way to go is ahead of the nose. Nothing here can turn the
--   nose (vertical and rear thrust make no yaw), so the plane slides toward
--   targets that are not dead ahead.
--
-- Plane: UP / DOWN arrows set the rear throttle (0-15, it stays put), CTRL
--         held = full boost; any of them switches to PLANE mode.
-- Keys:  T take off   G go to (x z, or x y z, ~ = relative)   H hover here
--        L land       M manual   O off   Q quit
-- Manual: W/S forward speed   A/D sideways speed   R/F up/down 5 m
--         Space stop moving
--
-- Optional fuel: give the onboard lava tank and each thruster's intake end
-- a wired modem on this network and it keeps every thruster topped up, and
-- lands by itself when the tank runs low.

TAKEOFF_HEIGHT = 15       -- blocks above the ground after T
CRUISE_SPEED = 25         -- top speed for G (blocks/s)
MANUAL_STEP = 2           -- W/S/A/D change the manual speed by this much
SPACE_LEVEL = 10          -- holding SPACE: rear thrust at this level (0-15) and PLANE mode
CTRL_LEVEL = 15           -- holding CTRL: rear thrust at this level (0-15) and PLANE mode
PLANE_ASSIST_SPEED = 90   -- PLANE mode: below this speed the lift thrusters stop it sinking (0 = never)
PLANE_ASSIST_TIME = 10    -- ... but only for this many seconds after switching to PLANE mode, then never (0 = no limit)
TURN_BOOST = 1.0          -- PLANE mode: lift thrusters push into the turn while A / D are held (0 = off, 1 = full)

-- Flaps (PLANE mode). Typewriter keys -> this computer -> Redstone Links
-- (on Redstone Relays) -> Analog Compact Flap Bearings. Set up with FLAPS.
-- Bind these keys to any spare frequency on the typewriter so it sends them.
NOSE_UP_KEY = "w"         -- elevator: nose up
NOSE_DOWN_KEY = "s"       -- elevator: nose down
ROLL_LEFT_KEY = "a"       -- ailerons
ROLL_RIGHT_KEY = "d"
FLAP_LEVEL = 15           -- signal sent while a flap key is held (0-15)
FLY_BY_WIRE = true        -- W/S/A/D ask for an angle and it flies there (FBW button toggles); off = keys move flaps
BANK_MAX = 80             -- fly-by-wire: A / D bank this far (degrees) - banking is how it turns
PITCH_MAX = 25            -- fly-by-wire: W / S pitch the nose this far up / down
PITCH_TRIM = 2            -- fly-by-wire: nose angle it holds with nothing pressed (level flight)
MAX_TILT = 12             -- degrees the plane may lean to move or brake
SAFETY_TILT = 40          -- above this it drops everything and levels out
CLIMB_SPEED = 6
DESCENT_SPEED = 4
LAND_SPEED_LOW = 0.6      -- touchdown speed
REAR_MAX = 1.0            -- most the rear thrusters may be throttled to

LAVA_TANK = "create:fluid_tank" -- the lava tank: a peripheral name, or a type (first of it found); nil = any tank with lava
FUEL = "minecraft:lava"
DIESEL = "createdieselgenerators:diesel"
DIESEL_BURNERS = nil      -- burners that get diesel, e.g. { "createpropulsion:liquid_burner_block_entity_3" }; nil = the ones picked with B
OTHER_BURNER_FUEL = "minecraft:lava" -- what every other Liquid Burner gets; nil = nothing
BURNER_PUSH_MB = 250      -- pushed into each Liquid Burner per round (burners come first)
BURNER_RESERVE_MB = 1000  -- while a lava burner still wants lava, thrusters leave this much
LOW_FUEL_MB = 2000        -- land when the onboard tank drops below this
LOW_THRUSTER_MB = 200     -- with no tank: land when a lift thruster drops below this

HUD = true                -- send flight data to Smart Glasses (vtol-hud) through a wireless / ender modem
HUD_PROTOCOL = "lavavtol-hud"
LOG = false               -- write vtol.log (every 5 ticks) for debugging
AUTO_UPDATE = true        -- install new versions from GitHub automatically, keeping these settings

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

-- ============================================================ setup

local VERSION = "2.6.0"
local args = { ... }
if args[1] == "log" then LOG = true end

local fc = peripheral.find("flight_computer")
if not fc then
  error("No Flight Controller found. Put a wired modem on it (right-click it red) on the same cables as this computer.", 0)
end

-- control gains
local K_ALT, K_VZ, K_IZ = 1.0, 2.5, 0.6
local K_POS, K_VH = 0.5, 0.8
local ATT_W, ATT_Z = 2.5, 0.9      -- attitude response (rad/s) and damping
local MIN_T = 0.01                 -- lift floor in flight: thrusters spool up slowly from 0

local F = {                        -- flight state, shared by the loops
  mode = "off", msg = "ready", target = nil,
  integ = 0, touch = 0,
  vF = 0, vS = 0,                  -- manual speeds (forward, sideways)
  st = nil, vel = nil, prevPos = nil, lastTime = nil,
  rear = 0, liftN = 0, rearN = 0, maxTiltSeen = 0,
  tank = nil, tankMb = nil, sourceN = 0, lowFuel = false,
  running = true,
}
local logf = nil

-- ============================================================ math

local function v3(x, y, z) return { x = x or 0, y = y or 0, z = z or 0 } end
local function add(a, b) return v3(a.x + b.x, a.y + b.y, a.z + b.z) end
local function sub(a, b) return v3(a.x - b.x, a.y - b.y, a.z - b.z) end
local function mul(a, s) return v3(a.x * s, a.y * s, a.z * s) end
local function dot(a, b) return a.x * b.x + a.y * b.y + a.z * b.z end
local function cross(a, b) return v3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x) end
local function len(a) return math.sqrt(dot(a, a)) end
local function norm(a) local l = len(a) if l < 1e-9 then return v3(0, 1, 0) end return mul(a, 1 / l) end
local function clamp(v, lo, hi) if v < lo then return lo elseif v > hi then return hi end return v end

-- q maps ship-local to world; inverse = conjugate
local function rotate(q, v, inverse)
  local qx, qy, qz, qw = q.x, q.y, q.z, q.w
  if inverse then qx, qy, qz = -qx, -qy, -qz end
  local tx = 2 * (qy * v.z - qz * v.y)
  local ty = 2 * (qz * v.x - qx * v.z)
  local tz = 2 * (qx * v.y - qy * v.x)
  return v3(v.x + qw * tx + (qy * tz - qz * ty),
            v.y + qw * ty + (qz * tx - qx * tz),
            v.z + qw * tz + (qx * ty - qy * tx))
end

-- Solves an n x n system (n <= 3) by Gaussian elimination; nil if singular.
local function solve(m, b)
  local n = #b
  local a = {}
  for r = 1, n do
    a[r] = {}
    for c = 1, n do a[r][c] = m[r][c] end
    a[r][n + 1] = b[r]
  end
  for c = 1, n do
    local p = c
    for r = c + 1, n do if math.abs(a[r][c]) > math.abs(a[p][c]) then p = r end end
    if math.abs(a[p][c]) < 1e-12 then return nil end
    a[c], a[p] = a[p], a[c]
    for r = c + 1, n do
      local f = a[r][c] / a[c][c]
      for k = c, n + 1 do a[r][k] = a[r][k] - f * a[c][k] end
    end
  end
  local x = {}
  for r = n, 1, -1 do
    local s = a[r][n + 1]
    for k = r + 1, n do s = s - a[r][k] * x[k] end
    x[r] = s / a[r][r]
  end
  return x
end

-- ============================================================ thrust mixing

-- Throttles for the lift thrusters giving total lift `lift` along ship up and
-- torque (tx, tz) about the ship's x and z axes. Active set: solve for the
-- smallest change from an even throttle, pin anything that leaves [lo, 1],
-- solve again for the rest. When all three can't be met, torque wins: the
-- lift row is dropped so the plane stays level and the height loop recovers.
local function mixLift(lifts, lift, tx, tz, lo)
  local n = #lifts
  local rows = {}
  local total = 0
  for j, t in ipairs(lifts) do
    local rd = cross(t.offset, t.direction)
    rows[j] = { t.maxForce * t.direction.y, t.maxForce * rd.x, t.maxForce * rd.z }
    total = total + t.maxForce * math.max(t.direction.y, 0)
  end
  local base = clamp(lift / math.max(total, 1e-6), lo, 1)
  local out, fixed = {}, {}
  for j = 1, n do out[j] = base end
  local goals = { lift, tx, tz }

  for useLift = 1, 0, -1 do
    local first = useLift == 1 and 1 or 2
    for _ = 1, n + 1 do
      -- residual each constraint still needs from the free thrusters
      local need = {}
      for k = first, 3 do
        local s = goals[k]
        for j = 1, n do s = s - rows[j][k] * out[j] end
        need[#need + 1] = s
      end
      -- minimum-norm correction over the free thrusters: d = A' (A A')^-1 need
      local m = {}
      for a = first, 3 do
        local row = {}
        for b = first, 3 do
          local s = 0
          for j = 1, n do if not fixed[j] then s = s + rows[j][a] * rows[j][b] end end
          row[#row + 1] = s
        end
        m[#m + 1] = row
      end
      local y = solve(m, need)
      if not y then break end
      local moved = false
      for j = 1, n do
        if not fixed[j] then
          local d = 0
          for k = first, 3 do d = d + rows[j][k] * y[k - first + 1] end
          local t = out[j] + d
          if t < lo then out[j], fixed[j], moved = lo, true, true
          elseif t > 1 then out[j], fixed[j], moved = 1, true, true
          else out[j] = t end
        end
      end
      if not moved then return out end
    end
    if useLift == 1 then
      -- couldn't meet lift and torque together: retry, torque only
      for j = 1, n do out[j], fixed[j] = base, nil end
    end
  end
  return out
end

-- ============================================================ modes

local function setMode(m, why)
  F.mode, F.msg, F.touch = m, why or m, 0
  if m ~= "plane" then F.held, F.throttle = {}, 0 end
  if m == "off" then
    F.target = nil
    pcall(fc.setAllThrust, 0)
  end
end

local function here()
  local p = F.st and F.st.position
  return p and v3(p.x, p.y, p.z) or nil
end

local function takeOff()
  local p = here()
  if not p or not F.st.onShip then F.msg = "not on a ship" return end
  local lifts, empty = 0, 0
  for _, t in ipairs(F.st.thrusters or {}) do
    if t.direction.y > 0.7 then
      lifts = lifts + 1
      if (t.fuel or 1) <= 0 then empty = empty + 1 end
    end
  end
  if lifts > 0 and empty == lifts then
    F.msg = "lift thrusters have no fuel: see the red lines"
    return
  end
  local hover = F.st.hoverThrottle
  if hover and hover > 0.95 then
    F.msg = string.format("too heavy: hovering needs %d%% of the lift thrusters", math.floor(hover * 100 + 0.5))
    return
  end
  local h = F.st.heightAboveGround or 0
  if F.mode == "off" then F.integ = 0 end
  F.target = v3(p.x, p.y - h + TAKEOFF_HEIGHT, p.z)
  setMode("takeoff", string.format("taking off to %.0f", F.target.y))
end

local function hoverHere()
  local p = here()
  if not p then return end
  if F.mode == "off" then F.integ = 0 end
  F.target = p
  setMode("hover", "hovering")
end

local function goTo(x, y, z)
  if F.mode == "off" then F.msg = "take off first (T)" return end
  local p = here()
  F.target = v3(x, y or (F.target and F.target.y) or p.y, z)
  setMode("goto", string.format("going to %.0f %.0f %.0f", F.target.x, F.target.y, F.target.z))
end

local function land(why)
  local p = here()
  if not p or F.mode == "off" then return end
  F.target = p
  setMode("land", why or "landing")
end

local function manual()
  if F.mode == "off" then F.msg = "take off first (T)" return end
  local p = here()
  F.target = v3(p.x, (F.target and F.target.y) or p.y, p.z)
  F.vF, F.vS = 0, 0
  setMode("manual", "manual: W/S A/D R/F, STOP to stop")
end

-- ---------------------------------------------------------------- plane mode
-- SPACE / CTRL (Linked Typewriter or keyboard) throttle the rear thrusters and
-- switch to PLANE mode: lift thrusters off, no height or level holding - the
-- wings fly it. H brings the hover back at the current height.
local THROTTLE_KEYS = {}   -- key code -> level, filled at start (keys is a CC global)
local function throttleKeys()
  if not next(THROTTLE_KEYS) then
    THROTTLE_KEYS[keys.space] = SPACE_LEVEL
    if keys.leftCtrl then THROTTLE_KEYS[keys.leftCtrl] = CTRL_LEVEL end
    if keys.rightCtrl then THROTTLE_KEYS[keys.rightCtrl] = CTRL_LEVEL end
  end
  return THROTTLE_KEYS
end

-- rear throttle 0..1 from the strongest key held
-- the set throttle (arrow keys), or a held key's level if that is higher
local function planeThrottle()
  local level = F.throttle or 0
  for code, on in pairs(F.held or {}) do
    if on then level = math.max(level, throttleKeys()[code] or 0) end
  end
  return clamp(level / 15, 0, 1)
end

local function enterPlane()
  if F.mode == "off" or F.mode == "land" then
    F.msg = "take off first (T), then UP / SPACE / CTRL"
    return false
  end
  if F.mode ~= "plane" then
    F.held, F.throttle = {}, 0
    setMode("plane", "PLANE: UP/DOWN throttle, CTRL boost, H hover")
    F.planeStart = os.clock()
  end
  return true
end

local function throttleDown(code)
  if enterPlane() then F.held[code] = true end
end

-- UP / DOWN arrows: set the throttle one step; it stays where it is put
local function stepThrottle(delta)
  if delta > 0 and not enterPlane() then return end
  if F.mode ~= "plane" then return end
  F.throttle = clamp((F.throttle or 0) + delta, 0, 15)
end

local function throttleUp(code)
  if F.held then F.held[code] = nil end
end

-- ---------------------------------------------------------------- flaps
-- Four channels, two per control surface (one per direction). Each is a
-- redstone output - a side of this computer or of a Redstone Relay - that
-- powers a Redstone Link transmitter (or the flap bearing directly).
local CHANNELS = {
  { id = "pitchUp", label = "Elevator nose UP", axis = "pitch", dir = 1, key = NOSE_UP_KEY },
  { id = "pitchDown", label = "Elevator nose DOWN", axis = "pitch", dir = -1, key = NOSE_DOWN_KEY },
  { id = "rollLeft", label = "Ailerons roll LEFT", axis = "roll", dir = -1, key = ROLL_LEFT_KEY },
  { id = "rollRight", label = "Ailerons roll RIGHT", axis = "roll", dir = 1, key = ROLL_RIGHT_KEY },
}
local FLAP_FILE = "/vtol_flaps.cfg"
local flapOut = {}        -- channel id -> { relay = name or "computer", side = "top" }
do
  if fs.exists(FLAP_FILE) then
    local f = fs.open(FLAP_FILE, "r")
    local data = textutils.unserialize(f.readAll())
    f.close()
    if type(data) == "table" then flapOut = data end
  end
end
F.autoLevel = FLY_BY_WIRE
F.flap = { pitch = 0, roll = 0 }   -- wanted signal per axis, -15..15

local function saveFlaps()
  local f = fs.open(FLAP_FILE, "w")
  f.write(textutils.serialize(flapOut))
  f.close()
end

local FLAP_KEYS = {}      -- key code -> channel, filled at start
local function flapKeys()
  if not next(FLAP_KEYS) then
    for _, ch in ipairs(CHANNELS) do
      local code = ch.key and keys[ch.key]
      if code then FLAP_KEYS[code] = ch end
    end
  end
  return FLAP_KEYS
end

-- Pilot input per axis from the flap keys held, -FLAP_LEVEL..FLAP_LEVEL;
-- nil for an axis nobody is touching.
local function pilotFlaps()
  local out = {}
  for code, on in pairs(F.held or {}) do
    local ch = on and flapKeys()[code]
    if ch then out[ch.axis] = (out[ch.axis] or 0) + ch.dir * FLAP_LEVEL end
  end
  return out
end

-- Fly-by-wire gains (tuned on the CMP lava plane in the Sable sim)
local FBW_ANGLE = 2.5     -- deg/s of turn wanted per degree off target
local FBW_MAX_RATE = 45   -- fastest pitch / roll it asks for, deg/s
local FBW_FLAP = 0.6      -- flap signal per deg/s the turn rate is off
local FBW_THRUST = 5.0    -- lift-thruster help (1/s) while they are on, below PLANE_ASSIST_SPEED
local HOLD_GAIN = 0.5     -- fly-by-wire height hold: degrees of nose per block/s of climb or sink
local HOLD_I = 0.3        -- ... and how fast it learns the nose angle that flies level (deg per block of drift)

-- Called every flight tick in PLANE mode, before the thrusters are mixed.
-- Fly-by-wire (on): W/S ask for PITCH_MAX nose up/down, A/D for BANK_MAX of
-- bank, nothing held = level. The flaps chase the turn rate that gets there,
-- and the result goes in F.fbw so the lift thrusters can help the same way
-- while they are still on. Off: the keys move the flaps directly.
-- Signs: pitch + = nose up, bank + = right wing down (roll right).
local function planeFlaps(s, fLocal, dt)
  local q = s.orientation
  local fwdL = len(fLocal) > 0 and norm(fLocal) or v3(0, 0, 1)
  local rightL = norm(cross(fwdL, v3(0, 1, 0)))           -- the right wing, ship frame
  local fw = rotate(q, fwdL)
  local right = norm(cross(fw, s.up))                     -- the right wing, in the world
  local noseUp = math.deg(math.asin(clamp(fw.y, -1, 1)))
  local bank = -math.deg(math.asin(clamp(right.y, -1, 1)))
  local w = s.bodyAngularVelocity or v3()
  local pRate = math.deg(dot(w, rightL))                  -- + = nose coming up
  local rRate = math.deg(dot(w, fwdL))                    -- + = rolling right
  F.noseUp, F.rightUp, F.bank = noseUp, -bank, bank

  local pilot = pilotFlaps()
  local want = { pitch = 0, roll = 0 }
  F.fbw = nil
  if F.autoLevel then
    -- W / S: nose up / down. Neither: hold the height (nose set to cancel any
    -- climb or sink), so turns stay level and it stays where you leave it.
    local pitchT
    local vz = F.vel and F.vel.y or 0
    -- while A / D bank it, the turn comes from the bank (and the lift
    -- thrusters pushing into it); moving the nose only spoils it (sim: 10 deg/s
    -- turning with D, 6 with D + W), so W / S wait until the wings are level
    if pilot.pitch and not pilot.roll then
      pitchT = PITCH_TRIM + PITCH_MAX * clamp(pilot.pitch / FLAP_LEVEL, -1, 1)
    else
      F.holdI = clamp((F.holdI or 0) - HOLD_I * vz * dt, -PITCH_MAX, PITCH_MAX)
      pitchT = PITCH_TRIM + clamp(-HOLD_GAIN * vz + F.holdI, -PITCH_MAX, PITCH_MAX)
    end
    local bankT = BANK_MAX * clamp((pilot.roll or 0) / FLAP_LEVEL, -1, 1)
    local pRateT = clamp(FBW_ANGLE * (pitchT - noseUp), -FBW_MAX_RATE, FBW_MAX_RATE)
    local rRateT = clamp(FBW_ANGLE * (bankT - bank), -FBW_MAX_RATE, FBW_MAX_RATE)
    want.pitch = FBW_FLAP * (pRateT - pRate)
    want.roll = FBW_FLAP * (rRateT - rRate)
    F.fbw = { right = rightL, fwd = fwdL, pitch = math.rad(pRateT - pRate), roll = math.rad(rRateT - rRate) }
    F.pitchT, F.bankT = pitchT, bankT
  else
    for axis, v in pairs(pilot) do want[axis] = v end
  end
  for axis, v in pairs(want) do want[axis] = clamp(v, -15, 15) end
  F.flap = want
end

-- Signal each channel should have right now.
local function channelLevels()
  local out = {}
  for _, ch in ipairs(CHANNELS) do
    local v = (F.mode == "plane" and F.flap[ch.axis] or 0) * ch.dir
    out[ch.id] = math.floor(clamp(v, 0, 15) + 0.5)
  end
  return out
end

local function writeChannel(id, level)
  local o = flapOut[id]
  if not o then return end
  if o.relay == "computer" then
    pcall(redstone.setAnalogOutput, o.side, level)
  else
    pcall(peripheral.call, o.relay, "setAnalogOutput", o.side, level)
  end
end

-- Sends a channel's signal only when it changes (every tick at most).
local flapSent = {}
local function flapLoop()
  while F.running do
    if not F.testing then
      for id, level in pairs(channelLevels()) do
        if flapSent[id] ~= level then
          writeChannel(id, level)
          flapSent[id] = level
        end
      end
    end
    sleep(0.05)
  end
end

-- ============================================================ control step

local function velocityFrom(s, dt, gap)
  local p = s.position
  if F.prevPos and F.vel and not gap then
    local a = 0.6
    F.vel = v3(F.vel.x + a * ((p.x - F.prevPos.x) / dt - F.vel.x),
               F.vel.y + a * ((p.y - F.prevPos.y) / dt - F.vel.y),
               F.vel.z + a * ((p.z - F.prevPos.z) / dt - F.vel.z))
  else
    F.vel = v3(s.velocity.x, s.velocity.y, s.velocity.z)
  end
  F.prevPos = v3(p.x, p.y, p.z)
end

-- Wanted vertical acceleration for the current mode.
local function verticalAccel(s, p, v, dt)
  local vzT
  if F.mode == "land" then
    local h = s.heightAboveGround
    vzT = -(h and clamp(h * 0.4, LAND_SPEED_LOW, DESCENT_SPEED) or LAND_SPEED_LOW)
    if h and h < 0.6 and math.abs(v.y) < 0.3 then F.touch = F.touch + 1 else F.touch = 0 end
  elseif F.mode == "level" then
    vzT = 0
  else
    local dy = F.target.y - p.y
    vzT = clamp(dy * K_ALT, -DESCENT_SPEED, CLIMB_SPEED)
    -- slow down in time to stop on the height
    local brake = math.sqrt(2 * 2.0 * math.abs(dy))
    if math.abs(vzT) > brake then vzT = (vzT < 0 and -1 or 1) * brake end
  end
  local ez = vzT - v.y
  F.integ = clamp(F.integ + K_IZ * ez * dt, -4, 4)
  return K_VZ * ez + F.integ
end

-- Wanted horizontal velocity for the current mode.
local function horizontalTarget(p, fwH, rightH, g)
  if F.mode == "manual" then
    return add(mul(fwH, F.vF), mul(rightH, F.vS))
  end
  if F.mode == "level" or not F.target then return v3() end
  local d = v3(F.target.x - p.x, 0, F.target.z - p.z)
  local dist = len(d)
  if dist < 1e-3 then return v3() end
  local top = F.mode == "goto" and CRUISE_SPEED or 2
  -- braking only comes from leaning back, so plan on half of that
  local brakeA = 0.5 * g * math.tan(math.rad(MAX_TILT))
  local speed = math.min(top, math.sqrt(2 * brakeA * dist), K_POS * dist + 0.3)
  return mul(d, speed / dist)
end

local function step(s)
  F.st = s
  local dt, gap = 0.05, false
  if F.lastTime then
    gap = s.time - F.lastTime > 5
    dt = clamp((s.time - F.lastTime) * 0.05, 0.05, 0.25)
  end
  F.lastTime = s.time
  velocityFrom(s, dt, gap)

  -- sort thrusters: lift pushes along ship up, forward pushes level
  -- (also while off, so the screen shows the wiring before take-off)
  local lifts, rears = {}, {}
  local fLocal = v3()
  for _, t in ipairs(s.thrusters or {}) do
    if t.direction.y > 0.7 then lifts[#lifts + 1] = t
    elseif math.abs(t.direction.y) < 0.3 then
      rears[#rears + 1] = t
      fLocal = add(fLocal, mul(t.direction, t.maxForce))
    end
  end
  F.liftN, F.rearN = #lifts, #rears
  -- attitude for the screen and the glasses HUD, in every mode
  do
    local q = s.orientation
    if q and s.up then
      local fwdL = len(fLocal) > 0 and norm(fLocal) or v3(0, 0, 1)
      local fw = rotate(q, fwdL)
      local right = norm(cross(fw, s.up))
      F.att = {
        nose = math.deg(math.asin(clamp(fw.y, -1, 1))),
        bank = -math.deg(math.asin(clamp(right.y, -1, 1))),
        heading = math.deg(math.atan2 and math.atan2(fw.x, -fw.z) or math.atan(fw.x, -fw.z)) % 360,
      }
    end
  end
  if F.mode == "off" or not s.onShip then return end

  -- PLANE: rear thrusters straight from the keys, no height or position hold.
  -- Below PLANE_ASSIST_SPEED the lift thrusters only stop it sinking and keep
  -- it level while the wings are too slow to carry it; they fade out as the
  -- speed builds and are off above it. Sent every tick like any other mode,
  -- so the Flight Controller never times out.
  if F.mode == "plane" then
    local tr = planeThrottle()
    local cmd = {}
    for _, t in ipairs(s.thrusters) do cmd[t.index] = 0 end
    for _, t in ipairs(rears) do cmd[t.index] = tr end

    local q, up, m, g = s.orientation, s.up, s.mass, s.gravity
    local fw = rotate(q, len(fLocal) > 0 and norm(fLocal) or v3(0, 0, 1))
    local airspeed = dot(F.vel, fw)
    local fade = 0
    if PLANE_ASSIST_SPEED > 0 then fade = clamp((PLANE_ASSIST_SPEED - airspeed) / (0.25 * PLANE_ASSIST_SPEED), 0, 1) end
    -- the lift thrusters only help for the first PLANE_ASSIST_TIME seconds,
    -- fading out over the last 2, then it is a plane however slow it goes
    local window = 1
    if PLANE_ASSIST_TIME > 0 then
      window = clamp((PLANE_ASSIST_TIME - (os.clock() - (F.planeStart or os.clock()))) / 2, 0, 1)
    end
    fade = fade * window
    F.assist, F.assistWindow = fade, window
    planeFlaps(s, fLocal, dt)
    -- turn boost: while A / D are held, the lift thrusters push along the
    -- banked "up", which points into the turn - a much tighter turn at speed
    local turning = F.fbw and F.bankT and math.abs(F.bankT) > 1 and TURN_BOOST > 0 and window > 0
    local boost = 0
    if turning then
      local liftMax = 0
      for _, t in ipairs(lifts) do liftMax = liftMax + t.maxForce end
      boost = TURN_BOOST * liftMax * math.abs(math.sin(math.rad(F.bank or 0))) * window
    end
    local share = math.max(fade, turning and window or 0)   -- how much the thrusters steer too
    if share > 0 and #lifts > 0 then
      -- stop it sinking (never push it up), and turn it the way fly-by-wire
      -- wants, so the lift thrusters help the pilot instead of holding it level
      local lift = math.max(0, m * (g - 2.5 * F.vel.y)) * fade / math.max(up.y, 0.5) + boost
      local tx, tz = 0, 0
      if F.fbw then
        local I = s.inertia or v3(m * 4, m * 4, m * 4)
        local function inertiaAbout(a) return I.x * a.x * a.x + I.y * a.y * a.y + I.z * a.z * a.z end
        local T = add(mul(F.fbw.right, inertiaAbout(F.fbw.right) * FBW_THRUST * F.fbw.pitch),
                      mul(F.fbw.fwd, inertiaAbout(F.fbw.fwd) * FBW_THRUST * F.fbw.roll))
        tx, tz = T.x * share, T.z * share
      end
      for _, t in ipairs(rears) do            -- the rear thrust's own pitch/roll torque
        local rt = mul(cross(t.offset, t.direction), t.maxForce * tr)
        tx, tz = tx - rt.x * share, tz - rt.z * share
      end
      local thr = mixLift(lifts, lift, tx, tz, 0)
      for j, t in ipairs(lifts) do cmd[t.index] = thr[j] end
    end
    F.rear = tr
    fc.setThrusts(cmd)
    return
  end

  if #lifts == 0 then setMode("off", "no lift thrusters found") return end

  if s.tilt > SAFETY_TILT and F.mode ~= "level" then setMode("level", string.format("tilt %.0f - levelling", s.tilt)) end
  if F.mode == "level" and s.tilt < 5 then hoverHere() end
  F.maxTiltSeen = math.max(F.maxTiltSeen, s.tilt)

  local g, m, q, up = s.gravity, s.mass, s.orientation, s.up
  local p, v = s.position, F.vel
  local rearMax = len(fLocal)
  local fw = rearMax > 0 and rotate(q, norm(fLocal)) or rotate(q, v3(0, 0, 1))
  local fwH = norm(v3(fw.x, 0, fw.z))
  local rightH = v3(-fwH.z, 0, fwH.x)

  local az = verticalAccel(s, p, v, dt)
  if F.mode == "land" and F.touch >= 20 then setMode("off", "landed") return end

  local vT = horizontalTarget(p, fwH, rightH, g)
  local ah = mul(sub(vT, v3(v.x, 0, v.z)), K_VH)

  -- forward thrust takes the part of the push that is ahead of the nose
  local rearH = rearMax * math.sqrt(fw.x * fw.x + fw.z * fw.z)
  local tr = 0
  if rearH > 0 then tr = clamp(m * dot(ah, fwH) / rearH, 0, REAR_MAX) end
  local rearForce = mul(fw, rearMax * tr)

  -- lift covers the rest, leaning at most MAX_TILT
  local L = sub(v3(m * ah.x, m * (g + az), m * ah.z), rearForce)
  L.y = math.max(L.y, 0.2 * m * g)
  local hMax = L.y * math.tan(math.rad(MAX_TILT))
  local hLen = math.sqrt(L.x * L.x + L.z * L.z)
  if hLen > hMax then L.x, L.z = L.x * hMax / hLen, L.z * hMax / hLen end
  local want = norm(L)
  local lift = L.y / math.max(up.y, 0.5)

  -- attitude: turn ship up toward `want`
  local e = rotate(q, cross(up, want), true)
  local w = s.bodyAngularVelocity
  local I = s.inertia or v3(m * 4, m * 4, m * 4)
  local kp, kd = ATT_W * ATT_W, 2 * ATT_Z * ATT_W
  local tx = I.x * (kp * e.x - kd * w.x)
  local tz = I.z * (kp * e.z - kd * w.z)
  -- the rear thrusters' own pitch/roll torque, cancelled up front
  for _, t in ipairs(rears) do
    local rt = mul(cross(t.offset, t.direction), t.maxForce * tr)
    tx, tz = tx - rt.x, tz - rt.z
  end

  local thr = mixLift(lifts, lift, tx, tz, MIN_T)
  local cmd = {}
  for _, t in ipairs(s.thrusters) do cmd[t.index] = 0 end
  for j, t in ipairs(lifts) do cmd[t.index] = thr[j] end
  for _, t in ipairs(rears) do cmd[t.index] = tr end
  F.rear = tr
  fc.setThrusts(cmd)

  if F.mode == "takeoff" and math.abs(F.target.y - p.y) < 0.5 and math.abs(v.y) < 0.3 then
    setMode("hover", "up - G to go somewhere, M to fly by hand")
  elseif F.mode == "goto" then
    local d = len(v3(F.target.x - p.x, F.target.y - p.y, F.target.z - p.z))
    if d < 1.0 and len(v) < 0.5 then
      F.target = v3(p.x, F.target.y, p.z)
      setMode("hover", "arrived")
    end
  end

  if logf and s.time % 5 == 0 then
    logf.writeLine(string.format("%d %s p=%.1f,%.1f,%.1f v=%.2f,%.2f,%.2f tilt=%.1f lift=%.0f rear=%.2f hag=%s",
      s.time, F.mode, p.x, p.y, p.z, v.x, v.y, v.z, s.tilt, lift, tr, tostring(s.heightAboveGround)))
    logf.flush()
  end
end

-- ============================================================ fuel

local function thrusterNames()
  local seen, out = {}, {}
  for _, name in ipairs(peripheral.getNames()) do
    if not seen[name] and peripheral.hasType(name, "thruster") then
      seen[name] = true
      out[#out + 1] = name
    end
  end
  return out
end

-- Liquid burners: CC names them after the block entity
-- ("createpropulsion:liquid_burner_block_entity"), so match on part of it.
local function isBurner(name)
  for _, ty in ipairs({ peripheral.getType(name) }) do
    if type(ty) == "string" and ty:find("liquid_burner", 1, true) then return true end
  end
  return false
end

local function burnerNames()
  local seen, out = {}, {}
  for _, name in ipairs(peripheral.getNames()) do
    if not seen[name] then
      seen[name] = true
      if isBurner(name) then out[#out + 1] = name end
    end
  end
  table.sort(out)
  return out
end

-- Which burners get diesel: DIESEL_BURNERS if set, else the ones picked with
-- B (saved in /vtol_burners.cfg so they survive restarts and updates).
local BURNER_FILE = "/vtol_burners.cfg"
local dieselPicked = {}
do
  if fs.exists(BURNER_FILE) then
    local f = fs.open(BURNER_FILE, "r")
    local data = textutils.unserialize(f.readAll())
    f.close()
    if type(data) == "table" then for _, n in ipairs(data) do dieselPicked[n] = true end end
  end
end

local function isDieselBurner(name)
  if DIESEL_BURNERS then
    for _, n in ipairs(DIESEL_BURNERS) do if n == name then return true end end
    return false
  end
  return dieselPicked[name] == true
end

local function burnerNumber(name) return "#" .. (name:match("_(%d+)$") or "?") end

local function saveDieselPicks()
  local list = {}
  for name, on in pairs(dieselPicked) do if on then list[#list + 1] = name end end
  table.sort(list)
  local f = fs.open(BURNER_FILE, "w")
  f.write(textutils.serialize(list))
  f.close()
  return #list
end

local function setDieselPick(name, on)
  dieselPicked[name] = on or nil
  return saveDieselPicks()
end

-- How much of `fluid` a block holds, and whether it also holds anything else.
local function fluidIn(name, fluid)
  local ok, tanks = pcall(peripheral.call, name, "tanks")
  if not ok or type(tanks) ~= "table" then return nil, false end
  local total, other = 0, false
  for _, t in pairs(tanks) do
    if t.name == fluid then total = total + (t.amount or 0)
    elseif (t.amount or 0) > 0 then other = true end
  end
  return total, other
end

local function lavaIn(name) return (fluidIn(name, FUEL)) end

local function isBasin(name)
  for _, ty in ipairs({ peripheral.getType(name) }) do
    if type(ty) == "string" and ty:find("basin", 1, true) then return true end
  end
  return false
end

-- The lava tank LAVA_TANK points at: that exact peripheral, or the first one
-- of that type (e.g. "create:fluid_tank" = the plane's one Create tank).
-- Returns nil if LAVA_TANK is set but nothing matches.
local function lavaTankName()
  if not LAVA_TANK then return nil end
  if peripheral.isPresent(LAVA_TANK) then return LAVA_TANK end
  local names = peripheral.getNames()
  table.sort(names)
  for _, name in ipairs(names) do
    if peripheral.hasType(name, LAVA_TANK) then return name end
  end
  return nil
end

-- Basins and the tank their lava goes into. The tank is LAVA_TANK, or the
-- fluid block (not a basin, burner or thruster) already holding the most lava.
-- A tank holding something else (the diesel tank) is never picked.
local function basinsAndStore()
  local seen, basins, store, best = {}, {}, nil, -1
  for _, name in ipairs(peripheral.getNames()) do
    if not seen[name] then
      seen[name] = true
      if peripheral.hasType(name, "fluid_storage") and not peripheral.hasType(name, "thruster")
        and not isBurner(name) then
        if isBasin(name) then
          basins[#basins + 1] = name
        elseif not LAVA_TANK then
          local mb, other = fluidIn(name, FUEL)
          mb = mb or 0
          if not other and mb > best then store, best = name, mb end
        end
      end
    end
  end
  if LAVA_TANK then store = lavaTankName() end
  return basins, store
end

-- Create Cobblestone Mechanical Generators: a one-slot inventory from any side.
local function generatorNames()
  local seen, out = {}, {}
  for _, name in ipairs(peripheral.getNames()) do
    if not seen[name] then
      seen[name] = true
      for _, ty in ipairs({ peripheral.getType(name) }) do
        if type(ty) == "string" and ty:find("mechanical_generator", 1, true) then
          out[#out + 1] = name
          break
        end
      end
    end
  end
  return out
end

-- Cobble from the generators into every basin (a basin holds 64), and lava
-- out of every basin into the tank, so mixers on board never stall.
local function runBasins()
  local basins, store = basinsAndStore()
  local gens = generatorNames()
  F.basinN, F.generatorN = #basins, #gens
  if #basins == 0 then return end
  local jobs = {}
  for i, b in ipairs(basins) do
    if #gens > 0 then
      local gen = gens[(i - 1) % #gens + 1]
      jobs[#jobs + 1] = function() pcall(peripheral.call, gen, "pushItems", b, 1, 64) end
    end
    if store then
      jobs[#jobs + 1] = function() pcall(peripheral.call, store, "pullFluid", b, nil, FUEL) end
    end
  end
  if #jobs > 0 then parallel.waitForAll(table.unpack(jobs)) end
end

-- Everything on the network that can hold fluid, apart from thrusters and
-- burners (they only take fuel): tanks, vessels, basins. Returns the ones
-- holding `fluid` (lava by default), fullest first, and whether any fluid
-- block was found at all.
local function fuelSources(fluid)
  fluid = fluid or FUEL
  local names = {}
  if LAVA_TANK and fluid == FUEL then
    local tank = lavaTankName()
    F.fuelTankMissing = tank == nil
    if tank then names[1] = tank end
  else
    local seen = {}
    for _, name in ipairs(peripheral.getNames()) do
      if not seen[name] then
        seen[name] = true
        if peripheral.hasType(name, "fluid_storage") and not peripheral.hasType(name, "thruster")
          and not isBurner(name) then
          names[#names + 1] = name
        end
      end
    end
  end
  local out = {}
  for _, name in ipairs(names) do
    local mb = fluidIn(name, fluid)
    if mb and mb > 0 then out[#out + 1] = { name = name, mb = mb } end
  end
  table.sort(out, function(a, b) return a.mb > b.mb end)
  return out, #names > 0
end

local function fuelLoop()
  while F.running do
    runBasins()
    local sources, anyTank = fuelSources()
    local total = 0
    for _, s in ipairs(sources) do total = total + s.mb end
    F.tankMb = anyTank and total or nil
    F.tank = sources[1] and sources[1].name or nil
    F.sourceN = #sources

    -- 1. burners first. The diesel burners (picked with B) get DIESEL, every
    -- other burner gets OTHER_BURNER_FUEL. A burner that takes a whole push
    -- is still hungry; one that takes less is (nearly) full. A burner passes
    -- what it can't hold to the next one in a straight line, so the end
    -- burner feeds a row.
    local burners = burnerNames()
    local dSources = fuelSources(DIESEL)
    local dTotal = 0
    for _, s in ipairs(dSources) do dTotal = dTotal + s.mb end
    local hungry = false -- a lava burner still wants lava
    local jobs = {}
    for _, b in ipairs(burners) do
      local fluid = isDieselBurner(b) and DIESEL or OTHER_BURNER_FUEL
      local srcs = fluid == FUEL and sources or (fluid == DIESEL and dSources or nil)
      if fluid and srcs and #srcs > 0 then
        jobs[#jobs + 1] = function()
          local want = BURNER_PUSH_MB
          for _, s in ipairs(srcs) do
            if want <= 0 then break end
            local ok, moved = pcall(peripheral.call, s.name, "pushFluid", b, want, fluid)
            if ok and type(moved) == "number" then
              want = want - moved
              s.mb = s.mb - moved
              if fluid == FUEL then total = total - moved end
              if fluid == DIESEL then dTotal = dTotal - moved end
            end
          end
          if want <= 0 and fluid == FUEL then hungry = true end
        end
      end
    end
    if #jobs > 0 then parallel.waitForAll(table.unpack(jobs)) end
    F.burnerN, F.burnersHungry, F.burnerList = #burners, hungry, burners
    F.burnerFuelMb = dTotal

    -- 2. thrusters get the lava. While a lava burner is still hungry they
    -- leave BURNER_RESERVE_MB behind for it.
    local spare = hungry and math.max(0, total - BURNER_RESERVE_MB) or math.huge
    if #sources > 0 and spare > 0 then
      local jobs = {}
      local badIntake = 0
      for _, t in ipairs(thrusterNames()) do
        jobs[#jobs + 1] = function()
          local okA, amount = pcall(peripheral.call, t, "getFuelAmountMb")
          local okC, cap = pcall(peripheral.call, t, "getFuelCapacityMb")
          if not (okA and okC and type(amount) == "number") then return end
          local space = math.min(cap - amount, spare)
          spare = spare - space -- claimed before the calls, so parallel jobs share it
          -- take from the fullest source first, then the next, until full
          for _, s in ipairs(sources) do
            if space <= 0 then break end
            local ok, moved = pcall(peripheral.call, t, "pullFluid", s.name, space, FUEL)
            if ok and type(moved) == "number" then
              space = space - moved
            elseif not ok then
              badIntake = badIntake + 1 -- "Fluid tank not available": modem not on the intake end
              break
            end
          end
          spare = spare + math.max(space, 0)
        end
      end
      if #jobs > 0 then parallel.waitForAll(table.unpack(jobs)) end
      F.badIntake = badIntake
    end

    -- running out: land while there is still fuel to do it
    local flying = F.mode ~= "off" and F.mode ~= "land"
    local low = false
    if F.tankMb then
      low = F.tankMb < LOW_FUEL_MB
    elseif F.st and F.st.thrusters then
      for _, t in ipairs(F.st.thrusters) do
        if t.direction.y > 0.7 and t.fuel and t.fuel < LOW_THRUSTER_MB then low = true end
      end
    end
    F.lowFuel = low
    if low and flying then land("low fuel - landing") end
    sleep(0.5)
  end
end

-- ============================================================ screen + keys

-- Drawing goes to an off-screen window that is shown in one go, so the
-- screen never flickers. Buttons drawn this frame are remembered for clicks.
local native = term.current()
local screen = (window and window.create) and window.create(native, 1, 1, native.getSize()) or native
local buttons = {}

-- colours on an Advanced Computer, white-on-black on a plain one
local function C(c) if native.isColour() then return c end return (c == colours.black) and c or colours.white end

local function at(x, y, text, fg, bg)
  screen.setCursorPos(x, y)
  if bg then screen.setBackgroundColour(C(bg)) end
  if fg then screen.setTextColour(C(fg)) end
  screen.write(text)
  screen.setBackgroundColour(colours.black)
  screen.setTextColour(colours.white)
end

-- a bar of `w` cells filled to `frac` (0..1)
local function bar(x, y, w, frac, colour)
  frac = clamp(frac or 0, 0, 1)
  local n = math.floor(frac * w + 0.5)
  if native.isColour() then
    at(x, y, string.rep(" ", n), nil, colour)
    at(x + n, y, string.rep(" ", w - n), nil, colours.grey)
  else
    at(x, y, string.rep("#", n) .. string.rep("-", w - n))
  end
end

local function button(x, y, label, bg, action)
  local text = " " .. label .. " "
  at(x, y, text, colours.black, bg)
  buttons[#buttons + 1] = { x1 = x, x2 = x + #text - 1, y = y, action = action }
  return x + #text + 1
end

local MODE_LOOK = {
  off = { "OFF", colours.grey }, takeoff = { "TAKING OFF", colours.yellow },
  hover = { "HOVERING", colours.lime }, ["goto"] = { "FLYING", colours.lightBlue },
  land = { "LANDING", colours.yellow }, manual = { "MANUAL", colours.cyan },
  level = { "LEVELLING", colours.red }, plane = { "PLANE", colours.orange },
}

local function shortFluid(id) return id and (id:match(":(.+)$") or id) or "nothing" end

-- Everything that stops a good flight, in plain words, worst first.
local function problems()
  local out = {}
  local s = F.st
  if not s or not s.onShip then
    out[#out + 1] = "Not on a ship: assemble it first"
    return out
  end
  if F.liftN == 0 then out[#out + 1] = "No lift thrusters: nozzles must point down + be wired" end
  local un = s.unwiredThrusterCount or 0
  if un > 0 then out[#out + 1] = un .. " thruster(s) not wired to the Flight Controller" end
  local empty = 0
  for _, t in ipairs(s.thrusters or {}) do if (t.fuel or 1) <= 0 then empty = empty + 1 end end
  if empty > 0 then out[#out + 1] = empty .. " thruster(s) have no fuel" end
  if (F.badIntake or 0) > 0 then
    out[#out + 1] = F.badIntake .. " can't refuel: modem must be on intake end"
  end
  if s.hoverThrottle and s.hoverThrottle > 0.95 then
    out[#out + 1] = string.format("Too heavy: needs %d%% lift, max is 100%%", math.floor(s.hoverThrottle * 100 + 0.5))
  end
  if F.tankMb == nil and LAVA_TANK and F.fuelTankMissing then
    out[#out + 1] = ("No " .. LAVA_TANK .. " on the network"):sub(1, 47)
  elseif F.tankMb == nil then out[#out + 1] = "No tank on the network: modem on it, red"
  elseif F.lowFuel then out[#out + 1] = "Lava is low: refill the tank" end
  if (F.burnerN or 0) > 0 then
    local any = false
    for _, b in ipairs(F.burnerList or {}) do if isDieselBurner(b) then any = true end end
    if not any then out[#out + 1] = "Tap BURNERS and pick the basin's burner"
    elseif (F.burnerFuelMb or 0) == 0 then out[#out + 1] = "No diesel in any tank" end
  end
  if F.mode == "plane" and (F.assistWindow or 1) == 0 and F.vel and len(F.vel) < 60 and F.vel.y < -1 then
    table.insert(out, 1, "Too slow: throttle up or press H")
  end
  if HUD and F.hudKind == nil then out[#out + 1] = "HUD: no wireless/ender modem on this PC" end
  if (F.basinN or 0) > 0 and (F.generatorN or 0) == 0 then out[#out + 1] = "No cobble generator wired to the basin" end
  return out
end

local function draw()
  local W, H = native.getSize()
  if screen.setVisible then screen.setVisible(false) end
  screen.setBackgroundColour(colours.black)
  screen.clear()
  buttons = {}
  local s = F.st

  -- header: name on the left, what it's doing on the right
  at(1, 1, string.rep(" ", W), nil, colours.orange)
  at(2, 1, "LAVA VTOL " .. VERSION, colours.black, colours.orange)
  local look = MODE_LOOK[F.mode] or { F.mode:upper(), colours.grey }
  at(W - #look[1] - 2, 1, " " .. look[1] .. " ", colours.black, look[2])

  local mid = math.floor(W / 2) + 1
  if s and s.onShip then
    local v = F.vel or v3()
    -- flight (left)
    at(2, 3, "FLIGHT", colours.orange)
    at(2, 4, string.format("Height %6.1f m", s.heightAboveGround or 0))
    at(2, 5, string.format("Speed  %6.1f m/s", len(v)))
    at(2, 6, string.format("Climb  %+6.1f m/s", v.y))
    at(2, 7, string.format("Tilt   %6.1f deg", s.tilt), s.tilt > 25 and colours.red or nil)
    local need = s.hoverThrottle or 0
    at(2, 8, "Lift needed", need > 0.95 and colours.red or nil)
    bar(14, 8, mid - 20, need, need > 0.95 and colours.red or (need > 0.8 and colours.orange or colours.lime))
    at(mid - 5, 8, string.format("%3d%%", math.floor(need * 100 + 0.5)), need > 0.95 and colours.red or nil)

    -- fuel (right)
    local bw = W - mid - 16
    at(mid, 3, "FUEL", colours.orange)
    at(mid, 4, "Lava")
    bar(mid + 7, 4, bw, (F.tankMb or 0) / 32000, F.lowFuel and colours.red or colours.orange)
    if F.tankMb then
      at(mid + 8 + bw, 4, tostring(math.floor(F.tankMb)), F.lowFuel and colours.red or colours.white)
    else
      at(mid + 8 + bw, 4, "none", colours.red)
    end
    at(mid, 5, "Diesel")
    bar(mid + 7, 5, bw, (F.burnerFuelMb or 0) / 32000, colours.yellow)
    at(mid + 8 + bw, 5, tostring(math.floor(F.burnerFuelMb or 0)))
    if (F.basinN or 0) > 0 then
      local gens = (F.generatorN or 0) > 0
      at(mid, 6, "Basins " .. F.basinN .. "  cobble " .. (gens and "on" or "OFF"), gens and colours.white or colours.red)
    else
      at(mid, 6, "Basins none", colours.lightGrey)
    end
    local dIds, oIds = {}, {}
    for _, b in ipairs(F.burnerList or {}) do
      if isDieselBurner(b) then dIds[#dIds + 1] = burnerNumber(b) else oIds[#oIds + 1] = burnerNumber(b) end
    end
    local burn = "Burners none"
    if #dIds > 0 or #oIds > 0 then
      burn = "Burners"
      if #dIds > 0 then burn = burn .. " " .. table.concat(dIds, " ") .. " diesel" end
      if #oIds > 0 then burn = burn .. " " .. table.concat(oIds, " ") .. " " .. shortFluid(OTHER_BURNER_FUEL) end
    end
    at(mid, 7, burn:sub(1, W - mid))

    -- thrusters
    local liftAvg, n = 0, 0
    for _, t in ipairs(s.thrusters or {}) do
      if t.direction.y > 0.7 then liftAvg, n = liftAvg + (t.throttle or 0), n + 1 end
    end
    liftAvg = n > 0 and liftAvg / n or 0
    at(2, 10, "THRUSTERS", colours.orange)
    at(13, 10, "lift " .. F.liftN, F.liftN == 0 and colours.red or nil)
    bar(21, 10, 8, liftAvg, colours.lime)
    at(31, 10, "rear " .. F.rearN)
    bar(39, 10, math.max(W - 40, 4), F.rear, colours.lightBlue)
    if HUD then
      if F.hudKind == "ender" then
        at(2, 11, "HUD: sending on ender modem", colours.lightGrey)
      elseif F.hudKind == "wireless" then
        at(2, 11, "HUD: wireless modem - use ender if NO LINK", colours.orange)
      end
    end
  end

  -- problems, or the all-clear
  local list = problems()
  if #list == 0 then
    at(2, 12, "All good", colours.lime)
  else
    for i = 1, math.min(#list, 3) do
      local text = list[i]
      if i == 3 and #list > 3 then text = text .. "  (+" .. (#list - 3) .. " more)" end
      at(2, 11 + i, ("! " .. text):sub(1, W - 2), colours.red)
    end
  end

  -- what it's doing / last message
  at(2, 15, F.msg:sub(1, W - 2), colours.yellow)
  if F.target and F.mode ~= "off" and F.mode ~= "plane" then
    at(2, 16, string.format("Target %.0f %.0f %.0f", F.target.x, F.target.y, F.target.z), colours.lightGrey)
  end

  -- buttons
  if F.mode == "plane" then
    local level = math.floor(F.rear * 15 + 0.5)
    local boost = F.held and ((keys.leftCtrl and F.held[keys.leftCtrl]) or (keys.rightCtrl and F.held[keys.rightCtrl])) or false
    at(2, 16, "Throttle", colours.orange)
    bar(11, 16, 15, F.rear, boost and colours.red or colours.orange)
    at(27, 16, string.format("%2d/15", level), boost and colours.red or colours.orange)
    if boost then at(33, 16, "BOOST", colours.red) end
    if (F.assist or 0) > 0 then
      at(40, 16, string.format("lift %3d%%", math.floor(F.assist * 100 + 0.5)), colours.yellow)
    end
    if next(flapOut) then
      local function sgn(v) v = math.floor(v + 0.5) return (v > 0 and "+" or "") .. v end
      at(2, 17, string.format("Flaps  pitch %s  roll %s    nose %s  wing %s",
        sgn(F.flap.pitch), sgn(F.flap.roll), sgn(F.noseUp or 0), sgn(F.rightUp or 0)):sub(1, W - 2), colours.lightBlue)
    else
      at(2, 17, "Flaps not set up: FLAPS button (hover first)", colours.lightGrey)
    end
    local x = 2
    x = button(x, H - 1, "HOVER AGAIN H", colours.lime, "h")
    x = button(x, H - 1, "LAND L", colours.yellow, "l")
    button(x, H - 1, "FLY-BY-WIRE " .. (F.autoLevel and "ON" or "OFF"), F.autoLevel and colours.lime or colours.grey, "auto")
    button(2, H, "STOP O  (drops it!)", colours.red, "o")
  elseif F.mode == "manual" then
    at(2, 16, string.format("Forward %d  Sideways %d  Height %.0f", F.vF, F.vS, F.target and F.target.y or 0), colours.cyan)
    local x = 2
    x = button(x, H - 1, "FASTER W", colours.lime, "w")
    x = button(x, H - 1, "SLOWER S", colours.orange, "s")
    x = button(x, H - 1, "LEFT A", colours.lightBlue, "a")
    button(x, H - 1, "RIGHT D", colours.lightBlue, "d")
    x = 2
    x = button(x, H, "UP R", colours.lightGrey, "r")
    x = button(x, H, "DOWN F", colours.lightGrey, "f")
    x = button(x, H, "STOP", colours.yellow, "stop")
    button(x, H, "DONE", colours.white, "h")
  else
    local x = 2
    x = button(x, H - 1, "TAKE OFF T", colours.lime, "t")
    x = button(x, H - 1, "HOVER H", colours.lightBlue, "h")
    x = button(x, H - 1, "GO TO G", colours.lightBlue, "g")
    button(x, H - 1, "LAND L", colours.yellow, "l")
    x = 2
    x = button(x, H, "MANUAL M", colours.cyan, "m")
    x = button(x, H, "BURNERS B", colours.orange, "b")
    x = button(x, H, "FLAPS P", colours.lightBlue, "p")
    button(x, H, "STOP O", colours.red, "o")
  end

  if screen.setVisible then screen.setVisible(true) end
end

-- Full-screen list of burners: tap one to switch it between diesel and the
-- other fuel. Saved straight away. Returns when DONE is tapped.
-- One tap on a full-screen page: returns the action of the button tapped
-- (Enter / Backspace = "done"). `paint` draws the page and its buttons.
local function tapPage(paint)
  local W, H = native.getSize()
  if screen.setVisible then screen.setVisible(false) end
  screen.setBackgroundColour(colours.black)
  screen.clear()
  buttons = {}
  paint(W, H)
  if screen.setVisible then screen.setVisible(true) end
  while true do
    local ev, a, x, y = os.pullEvent()
    if ev == "mouse_click" or ev == "monitor_touch" then
      for _, bt in ipairs(buttons) do
        if y == bt.y and x >= bt.x1 and x <= bt.x2 then return bt.action end
      end
    elseif ev == "key" and (a == keys.enter or a == keys.backspace) then
      return "done"
    end
  end
end

local function header(W, text)
  at(1, 1, string.rep(" ", W), nil, colours.orange)
  at(2, 1, text, colours.black, colours.orange)
end

local function outputText(o)
  if not o then return "not set" end
  if o.relay == "computer" then return "computer " .. o.side end
  return "relay #" .. (o.relay:match("_(%d+)$") or "?") .. " " .. o.side
end

local function relayNames()
  local seen, out = {}, {}
  for _, name in ipairs(peripheral.getNames()) do
    if not seen[name] and peripheral.hasType(name, "redstone_relay") then
      seen[name] = true
      out[#out + 1] = name
    end
  end
  table.sort(out)
  return out
end

-- Where one channel's link is: the computer or a relay, then a side.
local function pickOutput(ch)
  local relays = relayNames()
  local where = tapPage(function(W, H)
    header(W, ch.label .. ": WHERE?")
    at(2, 3, "Which block is its Redstone Link touching?", colours.lightGrey)
    button(2, 5, "THIS COMPUTER", colours.lightBlue, "computer")
    for i, r in ipairs(relays) do
      if 6 + i > H - 2 then break end
      button(2, 6 + i, "RELAY #" .. (r:match("_(%d+)$") or "?"), colours.lightBlue, r)
      at(16, 6 + i, r, colours.lightGrey)
    end
    if #relays == 0 then at(2, 7, "No Redstone Relays on the network.", colours.lightGrey) end
    button(2, H, "CLEAR", colours.red, "clear")
    button(10, H, "BACK", colours.white, "done")
  end)
  if where == "done" then return end
  if where == "clear" then
    flapOut[ch.id] = nil
    saveFlaps()
    return
  end
  local side = tapPage(function(W, H)
    header(W, ch.label .. ": WHICH SIDE?")
    at(2, 3, "The side of " .. (where == "computer" and "the computer" or ("relay #" .. (where:match("_(%d+)$") or "?"))), colours.lightGrey)
    at(2, 4, "that the Redstone Link is on.", colours.lightGrey)
    local x = 2
    for _, sd in ipairs({ "top", "bottom", "left", "right", "front", "back" }) do
      x = button(x, 6, sd:upper(), colours.lightBlue, sd)
    end
    button(2, H, "BACK", colours.white, "done")
  end)
  if side == "done" then return end
  writeChannel(ch.id, 0)                -- the old output, if any, goes quiet
  flapOut[ch.id] = { relay = where, side = side }
  flapSent[ch.id] = nil                 -- flapLoop re-sends the new one
  saveFlaps()
end

-- FLAPS: every channel with where it goes, TEST pulses one, FLY-BY-WIRE toggles.
local function flapSetup()
  while true do
    local act = tapPage(function(W, H)
      header(W, "FLAPS")
      at(2, 3, "Tap a control to set where its link is.", colours.lightGrey)
      for i, ch in ipairs(CHANNELS) do
        local y = 4 + i
        local o = flapOut[ch.id]
        button(2, y, "TEST", o and colours.lime or colours.grey, "test:" .. ch.id)
        local x = button(9, y, (ch.label .. string.rep(" ", 19)):sub(1, 19), colours.lightGrey, "set:" .. ch.id)
        at(x, y, ("[" .. ch.key:upper() .. "] " .. outputText(o)):sub(1, W - x), o and colours.white or colours.red)
      end
      button(2, 13, "FLY-BY-WIRE: " .. (F.autoLevel and "ON " or "OFF"), F.autoLevel and colours.lime or colours.grey, "auto")
      at(2, 15, "TEST sends 15 for 1 s: check the flap moves", colours.lightGrey)
      at(2, 16, "the way its name says.", colours.lightGrey)
      button(2, H, "DONE", colours.lime, "done")
    end)
    if act == "done" then return end
    if act == "auto" then
      F.autoLevel = not F.autoLevel
    elseif act:sub(1, 4) == "set:" or act:sub(1, 5) == "test:" then
      local id = act:match(":(.+)$")
      local ch
      for _, c in ipairs(CHANNELS) do if c.id == id then ch = c end end
      if act:sub(1, 4) == "set:" then
        pickOutput(ch)
      elseif flapOut[id] then
        F.testing = true                -- flapLoop leaves the outputs alone
        writeChannel(id, 15)
        sleep(1)
        writeChannel(id, 0)
        flapSent[id] = 0
        F.testing = false
      end
    end
  end
end

local function burnerPicker()
  while true do
    local W, H = native.getSize()
    local burners = burnerNames()
    if screen.setVisible then screen.setVisible(false) end
    screen.setBackgroundColour(colours.black)
    screen.clear()
    buttons = {}
    at(1, 1, string.rep(" ", W), nil, colours.orange)
    at(2, 1, "WHICH BURNER GETS DIESEL?", colours.black, colours.orange)
    at(2, 3, "Tap the burner under the basin.", colours.lightGrey)
    at(2, 4, "The rest get " .. shortFluid(OTHER_BURNER_FUEL) .. ".", colours.lightGrey)
    if #burners == 0 then
      at(2, 6, "No Liquid Burners on the network.", colours.red)
      at(2, 7, "Give each a wired modem, right-click it red.", colours.lightGrey)
    end
    for i, b in ipairs(burners) do
      local y = 5 + i
      if y > H - 2 then break end
      local on = isDieselBurner(b)
      local label = on and "DIESEL" or shortFluid(OTHER_BURNER_FUEL):sub(1, 6):upper()
      button(2, y, label .. string.rep(" ", 6 - #label), on and colours.yellow or colours.grey, "toggle:" .. b)
      at(14, y, burnerNumber(b) .. "  " .. (b:gsub("^createpropulsion:", "")), on and colours.yellow or nil)
    end
    if DIESEL_BURNERS then at(2, H - 2, "DIESEL_BURNERS in the file wins over this", colours.red) end
    button(2, H, "DONE", colours.lime, "done")
    if screen.setVisible then screen.setVisible(true) end

    local ev, a, x, y = os.pullEvent()
    local act
    if ev == "mouse_click" or ev == "monitor_touch" then
      for _, bt in ipairs(buttons) do
        if y == bt.y and x >= bt.x1 and x <= bt.x2 then act = bt.action end
      end
    elseif ev == "key" and (a == keys.enter or a == keys.backspace) then
      act = "done"
    elseif ev == "char" and tonumber(a) and burners[tonumber(a)] then
      act = "toggle:" .. burners[tonumber(a)]
    end
    if act == "done" then
      local n = 0
      for _, b in ipairs(burners) do if isDieselBurner(b) then n = n + 1 end end
      F.msg = n > 0 and (n .. " burner(s) on diesel") or "no burner gets diesel"
      return
    elseif act and act:sub(1, 7) == "toggle:" then
      local name = act:sub(8)
      setDieselPick(name, not isDieselBurner(name))
    end
  end
end

local function parseTarget(text)
  local p = here()
  if not p then return nil end
  local words = {}
  for w in text:gmatch("%S+") do words[#words + 1] = w end
  if #words ~= 2 and #words ~= 3 then return nil end
  local base = #words == 2 and { p.x, p.z } or { p.x, p.y, p.z }
  local out = {}
  for i, w in ipairs(words) do
    local rel = w:sub(1, 1) == "~"
    local n = tonumber(rel and (w:sub(2) == "" and "0" or w:sub(2)) or w)
    if not n then return nil end
    out[i] = rel and base[i] + n or n
  end
  if #out == 2 then return out[1], nil, out[2] end
  return out[1], out[2], out[3]
end

-- Asks for the go-to target on the message line.
local function askTarget()
  native.setCursorPos(1, 15)
  native.setBackgroundColour(colours.black)
  native.clearLine()
  native.setTextColour(C(colours.yellow))
  native.write(" Go to x z (or x y z, ~ = from here): ")
  native.setTextColour(colours.white)
  native.setCursorBlink(true)
  local text = read() or ""
  native.setCursorBlink(false)
  local x, y, z = parseTarget(text)
  if x then goTo(x, y, z) elseif text ~= "" then F.msg = "Need 2 or 3 numbers, like 120 -340" end
end

local function keyLoop()
  while F.running do
    local ev, a, x, y = os.pullEvent()
    local ch
    if ev == "char" then
      ch = a:lower()
      if ch == " " then ch = nil end -- space is handled as a held key below
      -- in PLANE mode the flap letters only move flaps
      if ch and F.mode == "plane" and keys[ch] and flapKeys()[keys[ch]] then ch = nil end
    elseif ev == "key" and (a == keys.up or a == keys.down) then
      stepThrottle(a == keys.up and 1 or -1)   -- held keyboard keys repeat, so holding ramps it
      draw()
    elseif ev == "key" and throttleKeys()[a] then
      if not (F.held and F.held[a]) then throttleDown(a) draw() end
    elseif ev == "key" and F.mode == "plane" and flapKeys()[a] then
      F.held[a] = true
    elseif ev == "key_up" and (throttleKeys()[a] or flapKeys()[a]) then
      throttleUp(a)
      draw()
    elseif ev == "mouse_click" or ev == "monitor_touch" then
      for _, bt in ipairs(buttons) do
        if y == bt.y and x >= bt.x1 and x <= bt.x2 then ch = bt.action end
      end
    end
    if not ch then
      -- not a key or button press
    elseif ch == "t" then takeOff()
    elseif ch == "h" then hoverHere()
    elseif ch == "l" then land()
    elseif ch == "m" then manual()
    elseif ch == "o" then setMode("off", "stopped: thrusters off")
    elseif ch == "auto" then
      F.autoLevel = not F.autoLevel
      F.msg = "fly-by-wire " .. (F.autoLevel and "ON" or "OFF")
    elseif ch == "p" and F.mode ~= "plane" and F.mode ~= "manual" then
      -- not in PLANE mode: the setup pages would swallow the flying keys
      F.picking = true
      local ok, err = pcall(flapSetup)
      if not ok then F.msg = "flaps: " .. tostring(err) end
      F.picking = false
    elseif ch == "b" and F.mode ~= "manual" and F.mode ~= "plane" then
      F.picking = true -- the flight loop stops drawing over the list
      pcall(burnerPicker)
      F.picking = false
    elseif ch == "q" and F.mode ~= "plane" then setMode("off", "quit") F.running = false -- never mid-glide
    elseif ch == "g" then
      F.picking = true
      pcall(askTarget)
      F.picking = false
    elseif F.mode == "manual" then
      if ch == "w" then F.vF = math.min(F.vF + MANUAL_STEP, CRUISE_SPEED)
      elseif ch == "s" then F.vF = math.max(F.vF - MANUAL_STEP, -6)
      elseif ch == "d" then F.vS = math.min(F.vS + MANUAL_STEP, 8)
      elseif ch == "a" then F.vS = math.max(F.vS - MANUAL_STEP, -8)
      elseif ch == "r" then F.target.y = F.target.y + 5
      elseif ch == "f" then F.target.y = F.target.y - 5
      elseif ch == "stop" then F.vF, F.vS = 0, 0 end
    end
    if ch then draw() end
  end
end

local function flightLoop()
  local n = 0
  while F.running do
    local _, s = os.pullEvent("flight_state")
    if type(s) == "table" then
      local ok, err = pcall(step, s)
      if not ok then F.msg = "error: " .. tostring(err) end
      n = n + 1
      if n % 4 == 0 and not F.picking then draw() end
    end
  end
end

-- Throttle keys the Linked Typewriter says are no longer held. A missed
-- key_up must never leave the rear thrusters running on their own.
local function releasedOnTypewriter()
  local tw = peripheral.find("linked_typewriter")
  if not tw or not tw.getPressedKeyCodes then return {} end
  local ok, codes = pcall(tw.getPressedKeyCodes)
  if not ok or type(codes) ~= "table" then return {} end
  local down = {}
  for _, c in pairs(codes) do down[c] = true end
  local gone = {}
  for code in pairs(F.held or {}) do if not down[code] then gone[#gone + 1] = code end end
  return gone
end

-- Redraws twice a second even when no flight data comes in (fuel, burners).
-- Smart Glasses HUD: a few times a second, everything the HUD draws goes out
-- on rednet through a wireless / ender modem (the glasses run vtol-hud).
local function hudModem()
  local m = peripheral.find("modem", function(_, p) return p.isWireless and p.isWireless() end)
  if not m then F.hudKind = nil return nil end
  local name = peripheral.getName(m)
  if not rednet.isOpen(name) then rednet.open(name) end
  -- an ender modem has no range; a plain wireless one on a Sable ship may
  -- measure its range from where the ship is stored, far away
  local ender = false
  for _, ty in ipairs({ peripheral.getType(name) }) do
    if type(ty) == "string" and ty:find("ender", 1, true) then ender = true end
  end
  F.hudKind = ender and "ender" or "wireless"
  return name
end

local function hudLoop()
  while F.running do
    if HUD and F.st and F.st.onShip and hudModem() then
      local s, v, a = F.st, F.vel or v3(), F.att or {}
      local list = problems()
      local packet = {
        v = 1, mode = F.mode, msg = F.msg,
        agl = s.heightAboveGround, y = s.position.y,
        speed = len(v), climb = v.y,
        nose = a.nose or 0, bank = a.bank or 0, heading = a.heading or 0,
        throttle = F.throttle or 0, rear = F.rear or 0,
        boost = F.held and ((keys.leftCtrl and F.held[keys.leftCtrl]) or (keys.rightCtrl and F.held[keys.rightCtrl])) and true or false,
        assist = F.assist or 0, lift = s.hoverThrottle, fbw = F.autoLevel,
        lava = F.tankMb, diesel = F.burnerFuelMb,
        bankT = F.bankT, pitchT = F.pitchT,
        target = F.target and { x = F.target.x, y = F.target.y, z = F.target.z } or nil,
        pos = { x = s.position.x, y = s.position.y, z = s.position.z },
        warn = list[1], warnN = #list,
      }
      local ok = pcall(rednet.broadcast, packet, HUD_PROTOCOL)
      if ok then F.hudSent = (F.hudSent or 0) + 1 end
    end
    sleep(0.1)
  end
end

local function screenLoop()
  local hadTypewriter = false
  while F.running do
    sleep(0.5)
    local tw = peripheral.find("linked_typewriter") ~= nil
    if hadTypewriter and not tw then F.held = {} end -- typewriter unplugged: let go of everything
    for _, code in ipairs(releasedOnTypewriter()) do throttleUp(code) end
    hadTypewriter = tw
    if not F.picking then draw() end
  end
end

-- Only update on the ground with the thrusters off.
local function readyToUpdate()
  return F.mode == "off"
end

-- ============================================================ auto-update

-- Every UPDATE_CHECK_MINUTES this checks GitHub for a newer version. A new
-- version is downloaded, checked that it loads, given your current settings
-- (the UPPERCASE lines at the top of this file), saved, and the computer
-- reboots into it. Set AUTO_UPDATE = false at the top to turn this off.
local UPDATE_REPO = "levisnakes/cc-lava-vtol"
local UPDATE_FILE = "vtol.lua"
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
if LOG then logf = fs.open("vtol.log", "w") end
term.setBackgroundColour(colours.black)
term.clear()
draw()

-- whatever happens (error, Ctrl+T, Q), the thrusters are cut right away
local okRun, runErr = pcall(parallel.waitForAny, flightLoop, keyLoop, fuelLoop, screenLoop, flapLoop, hudLoop, updateLoop)
pcall(fc.setAllThrust, 0)
for _, ch in ipairs(CHANNELS) do writeChannel(ch.id, 0) end
if logf then logf.close() end
term.clear()
term.setCursorPos(1, 1)
print("Lava VTOL: thrusters off.")
if not okRun then printError(runErr) end
