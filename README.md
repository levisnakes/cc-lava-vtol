# Lava VTOL

ComputerCraft autopilot for a Sable ship that takes off vertically on downward
Create Propulsion thrusters and cruises on a rear thruster, flown through a
Rocket Pilot **Flight Controller (peripheral)**.

- **Lift thrusters** (nozzles down, e.g. a pair at each corner) hold the height and tilt the plane to move sideways or brake.
- **Rear thrusters** (nozzles out the back) push whenever the way to go is ahead of the nose.
- The nose can't be turned (vertical and rear thrust make no yaw), so targets off to the side are reached by sliding.
- Pushes cobble from Mechanical Generators into every basin and drains the basins into the lava tank, then feeds diesel to the Liquid Burner(s) picked with B (the one under the basin), lava to the other burners and to every thruster, fullest source first. Lands by itself when the lava runs low.

## Install

```
wget https://raw.githubusercontent.com/levisnakes/cc-lava-vtol/main/vtol.lua vtol.lua
```

Wiring: a wired modem on every thruster, on the Flight Controller and on this computer, all on the same cables, every modem right-clicked red. For refuelling, each thruster's modem must be on its intake end, and the onboard tank needs a modem too.

Run `vtol` (or `vtol log` to write `vtol.log`). Tap the buttons on screen (Advanced Computer) or use the keys.

![Flight screen](docs/screen.png)

Anything stopping a good flight shows in red under the panels, in plain words. Tap **BURNERS** to choose which Liquid Burner gets diesel:

![Burner picker](docs/burners.png)

| Key | |
|---|---|
| T | take off to `TAKEOFF_HEIGHT` |
| G | go to `x z` or `x y z` (`~` = relative) |
| H | hover here |
| L | land |
| M | manual (hovering): W/S forward speed, A/D sideways, R/F up/down 5, STOP button stops |
| B | pick which Liquid Burner(s) get diesel (saved) |
| UP / DOWN | **PLANE mode** throttle, 0-15 in steps; it stays where you set it (3 is level cruise for the CMP lava plane). Below `PLANE_ASSIST_SPEED` the lift thrusters only stop it sinking and keep it level, fading out as the wings take over. H = hover again (throttle back to 0) |
| CTRL (hold) | full boost (`CTRL_LEVEL`), back to the set throttle when let go. SPACE (hold) = `SPACE_LEVEL`. Bind the arrows, CTRL and SPACE on the Linked Typewriter to spare frequencies |
| O | thrusters off |
| Q | quit (thrusters off) |

If the program stops for any reason the Flight Controller cuts every thruster after 1 s, so don't quit in the air.

## Flaps (PLANE mode)

The typewriter's keys go to this computer, and the computer drives the flaps through **Redstone Links** on **Redstone Relays** (or its own sides), so auto-level can add its corrections to yours. A typewriter and the computer sending on the same frequency would fight, so the flap links are powered by the computer only.

- Elevator **W** nose up / **S** nose down, ailerons **A** / **D** (bind each key to any spare frequency on the typewriter so it sends it).
- Each direction is one channel: a Redstone Link transmitter on a relay side, paired with a receiver on that side of an **Analog Compact Flap Bearing** (signal strength = how far it turns).
- Tap **FLAPS** (while hovering or parked) to set where each link is and **TEST** it. Turn **AUTO LEVEL** on there or in PLANE mode: it holds the wings level and the nose at `PITCH_TRIM`; a held key always wins on its axis.

![Flaps setup](docs/flaps.png)

## Flying in PLANE mode (fly-by-wire, on by default)

- **A / D**: bank up to `BANK_MAX` (80). Banking is how it turns; while A/D are held the lift thrusters push into the turn (`TURN_BOOST`) and it holds its height. Sim on the CMP lava plane: about 10 deg/s at cruise, 15 deg/s slow, 20 deg/s very slow.
- **W / S** (wings level): nose up / down to `PITCH_MAX` (25). Let go and it holds the height it is at.
- **UP / DOWN**: throttle; **CTRL**: boost. **H**: hover again.
- FLY-BY-WIRE OFF (button): W/S/A/D move the flaps directly.

## Smart Glasses HUD

`hud.lua` runs on Advanced Peripherals Smart Glasses (Overlay Module + ender modem upgrade) and draws a flight HUD from the data `vtol.lua` broadcasts on rednet (`HUD_PROTOCOL`, "lavavtol-hud"). The plane's computer needs a **wireless or ender modem** for that.

On the glasses:

```
wget https://raw.githubusercontent.com/levisnakes/cc-lava-vtol/main/hud.lua startup.lua
```

![HUD](docs/hud.png)

Clean centre (plane symbol + split horizon only); compass tape and heading on top; framed speed / height boxes with climb at the edges; a 15-bar throttle (green, amber, red, all red + AB on CTRL boost) with the VTOL lift assist; fuel bars; mode tag; flashing warning pill; NO LINK when the plane goes quiet.

![Afterburner](docs/hud_boost.png)
