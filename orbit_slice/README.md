# SpaceY — orbital launch slice

A playable vertical slice of a Kerbal-Space-Program-style rocket simulator, in
3D, built on **Godot 4.5** with nothing but engine primitives — cylinders,
cones, boxes, plain PBR materials and two procedural shaders. No imported art.

One mission: fly the three-stage **Argo I** off an offshore launch platform and
put its capsule into a stable orbit around **Aurora**, a world whose constants
match KSP's home planet, so the ascent profile and delta-v budget feel the same.

```bash
cd orbit_slice && ./run.ps1
```

`./run.ps1 -Auto` starts with the ascent autopilot engaged if you would rather
watch than fly. `./run.ps1 -Test` runs the flight-model verification suite.
`run.bat` does the same from cmd (`run.bat test`, `run.bat auto`).

`docs/` holds frames captured from a real autopilot flight — the pad, max q,
booster separation, the circularisation burn, orbit, and the map view. They are
produced by `godot --path . -- --capture <dir>`, which flies the mission and
saves a frame at each scripted mission time; that harness is how the rendering
was checked while building this.

---

## Controls

| | |
|---|---|
| **Throttle** | `Shift` up · `Ctrl` down · `Z` full · `X` cut |
| **Attitude** | `W`/`S` pitch · `A`/`D` heading (SAS flies to the command) |
| **Stage** | `Space` |
| **SAS modes** | `1` surface hold · `2` prograde · `3` horizontal · `4` radial · `5` attitude hold |
| **SAS off** | `T` — direct rate control: `W A S D`, `Q`/`E` roll |
| **Autopilot** | `G` — flies the whole ascent |
| **Time warp** | `,` / `.` (above 4× needs vacuum and a shut engine) |
| **View** | `M` map · `C` camera · mouse drag orbit · wheel zoom |
| **Other** | `H` help · `R` restart · `Esc` quit |

Attitude is commanded, not rate-flown: `W`/`S` moves a *target* pitch and the
SAS holds it, the way a real launch vehicle is steered. The pitch ladder shows
three cues — green circle = prograde, blue cross = your command, faint yellow
tick = the recommended gravity-turn pitch for your current altitude.

## How to reach orbit

Getting to orbit is not about going up, it's about going *sideways* fast enough
that you keep missing the ground. Vertically you need ~9 km of climb; you need
**2 280 m/s of horizontal speed** to stay up.

1. **Full throttle, straight up** to about 500 m.
2. **Pitch over east** and follow the yellow tick down — roughly 45° at 10 km,
   30° at 20 km, level by 45 km. East is free speed: the planet's rotation is
   already giving you 175 m/s.
3. Watch **APOAPSIS** in the orbit panel. When it passes 80 km, cut the throttle.
4. **Coast** to apoapsis. Switch to SAS mode `3` (horizontal).
5. **Burn horizontally** until **PERIAPSIS** clears 70 km. That is the win: both
   ends of your orbit are now above the atmosphere and you stop falling back.

Pitch over too early and drag eats you; too late and you waste propellant
fighting gravity. There is about 32% more delta-v aboard than the job needs, so
a mediocre ascent still makes it.

---

## The vehicle — Argo I

16.15 m tall, 1.25 m across, 15.65 t on the pad, lift-off thrust/weight **1.69**.

| stage | dry | propellant | thrust (vac) | Isp sl/vac | burn | Δv |
|---|---|---|---|---|---|---|
| 0 · RB-90 "Anvil" (finned booster) | 2 800 kg | 8 200 kg | 285 kN | 255 / 280 s | 79 s | 2 038 m/s |
| 1 · RS-55 "Kestrel" (sustainer) | 1 400 kg | 1 700 kg | 120 kN | 290 / 320 s | 45 s | 1 428 m/s |
| 2 · RV-20 "Zenith" (vacuum) | 400 kg | 400 kg | 60 kN | 200 / 345 s | 23 s | 1 010 m/s |
| capsule | 750 kg | | | | | |
| | | | | | **total** | **4 476 m/s** |

A competently flown ascent to a 75–80 km orbit costs about 3 400 m/s, so the
margin is real but losable.

## The world — Aurora

| | |
|---|---|
| radius | 600 km |
| μ (GM) | 3.5316 × 10¹² m³/s² → surface gravity exactly 9.81 m/s² |
| day | 21 549.425 s → 174.94 m/s of equatorial rotation, free at launch |
| atmosphere | 70 km, 101 325 Pa and 1.225 kg/m³ at sea level |
| circular speed at 75 km | 2 287 m/s |
| surface escape speed | 3 431 m/s |

---

## The flight model

Everything below is integrated, not scripted.

**Translation.** Full RK4 on position and velocity in a planet-centred inertial
frame, in double precision:

```
r'' = -mu * r / |r|^3                        point-mass gravity
      - 1/2 * rho(h) * |v_rel| * v_rel * Cd(M) * A / m    drag
      + T(p) * throttle * nose_hat / m       thrust
```

Drag acts against `v_rel`, the velocity relative to the **co-rotating**
atmosphere (`v - omega x r`), which is why the eastward launch is worth
something. `Cd` follows a transonic curve: 0.30 subsonic, peaking at 0.62 near
Mach 1.15, falling to 0.24 hypersonic.

**Atmosphere.** A barometric pressure column `p = p0 (e^(-h/H) - k) / (1 - k)`
with `H = 5 600 m`, offset by `k = e^(-70000/H)` so pressure reaches exactly zero
at the top of the atmosphere rather than leaving a step. Temperature follows an
ISA-style lapse (4.5 K/km down to a 216.65 K floor) and density comes from the
ideal gas law, so pressure, density and the speed of sound stay mutually
consistent — `rho(0)` lands on 1.225 kg/m³ and `a(0)` on 340.3 m/s by
construction, not by tuning.

**Engines.** The turbopump fixes mass flow and ambient back-pressure at the
nozzle robs thrust, so mass flow is constant and

```
Isp(p)    = lerp(Isp_vac, Isp_sl, p/p0)
thrust(p) = mdot * Isp(p) * g0
```

which makes `thrust_sl / thrust_vac == Isp_sl / Isp_vac` exactly. A step that
would burn more propellant than remains has its throttle scaled to burn exactly
what is left, and the tank snaps to zero (see *Bugs worth knowing about*).

**Rotation.** Separately integrated with a diagonal inertia tensor, from four
torque sources: engine gimbal (scales with thrust), reaction wheels, an
aerodynamic restoring torque `q * A * static_margin * (nose x v_hat)` that
weather-vanes the nose into the airstream, and aerodynamic damping. The centre
of mass is recomputed from the live stage masses, so gimbal authority and static
margin both change as tanks drain and stages drop — the vehicle gets more stable
and more agile as it climbs, as a real one does. SAS is a rate-limited PD
controller on the attitude error.

**Orbit.** Elements come from the instantaneous state vector by textbook
two-body mechanics — energy → semi-major axis, `r x v` → inclination,
`(v x h)/mu - r_hat` → eccentricity, and Kepler's equation `M = E - e sin E` for
time to the apsides. The map draws the trajectory straight from the conic
equation `r = p / (1 + e cos nu)`, so it is the real orbit and works unchanged
for escape trajectories.

### Rendering: the two problems a 600 km world creates

**Floating origin.** Godot's `Transform3D` is 32-bit, which quantises to ~6 cm
at a 600 km radius — the rocket would visibly shimmer on the pad. So the vessel
is *always* drawn at the render origin, and everything else is placed at
(its inertial position − the vessel's), differenced in **double** precision
before the cast to `Vector3`. Near geometry therefore lands within metres of the
origin and is exact. All orbital state lives in a `Vec3d` double-precision
vector type for the same reason.

**The ground.** A uniform 600 km sphere mesh has 30 km facets, so the horizon
11 km away at lift-off would be one flat polygon. `planet_cap.gd` instead builds
only the patch that can actually be seen, with rings spaced geometrically so
triangles are ~2 m across under the rocket and hundreds of km near the limb. The
cap half-angle tracks the true horizon angle `acos(R/(R+h))`, growing as you
climb. Its vertices are generated vessel-relative in doubles, and each carries
its planet-fixed longitude/latitude so the terrain shader stays locked to the
ground as the world turns.

---

## Verification

`./run.ps1 -Test` runs 65 checks headlessly against the same classes the game
runs — **including the shipping autopilot**, so a pass means the shipping
guidance loop really does reach orbit rather than a test-only copy of it.

It covers frame and basis conventions, the world constants, atmosphere
continuity and monotonicity, the engine model against Tsiolkovsky, the vehicle's
delta-v budget, orbital elements for circular / elliptical / polar / hyperbolic
cases, and:

- **RK4 closure** — a 100 km circular orbit stepped for exactly one period
  returns to its starting point within **0.00 m**, with relative energy drift
  of 6 × 10⁻¹⁵ and angular momentum conserved to 1 part in 10⁹.
- **Kepler timing** — predicted time to apoapsis matches numerical propagation
  to 0.15 s over a 3 145 s orbit.
- **Full ascent** — the autopilot flies the vehicle from the pad to a stable
  orbit, and the orbit is re-checked after a complete revolution.

Reference ascent (from the test output):

```
t+0.0    lift-off, TWR 1.69
t+45     max q 31.2 kPa, Mach 4.1
t+79.0   booster burnout and separation at 29.4 km
t+80     apoapsis clears 80 km, throttle to zero
t+197    circularisation burn begins near apoapsis
t+221.7  orbit: 86.29 x 75.02 km, e = 0.0083, i = 0.43 deg, period 31.3 min
         3 253 m/s spent, 1 161 m/s left, peak load 3.95 g
```

## Bugs worth knowing about

Three that were found by testing rather than by reading, and that anyone
extending this should know:

1. **Tanks never read empty.** Draining propellant does
   `fuel - (fuel/dt)*dt`, which in binary floating point leaves a residue
   around 1e-16 kg. `fuel <= 0.0` was therefore never true, staging never
   triggered, and the vehicle coasted to a crash with a dead engine. Fixed with
   `RocketStage.FUEL_EPSILON` and a snap to zero.
2. **All 3D geometry vanished.** Covering a 16 m rocket and a 600 km world with
   one pair of clip planes wanted a near/far ratio around 10⁷, at which the
   32-bit perspective matrix loses so much precision that everything clips away
   — while the sky, which never touches the depth projection, kept rendering and
   made it look like a camera bug. Clip planes are now set per frame from the
   horizon distance.
3. **The planet went black above 70 km.** Physical ocean albedo is only a few
   percent; real water looks blue almost entirely through scattered skylight,
   which this shader does not model. On the pad the bright sky ambient hid it;
   in vacuum the ambient collapsed and the planet disappeared. The shader now
   uses deliberately non-physical albedos and the environment keeps a
   sky-independent ambient floor.

## What is not in the slice

No re-entry heating, no landing legs or parachutes, no other celestial bodies or
sphere-of-influence transitions, no vehicle editor, no sound. The rocket is one
fixed design. Aerodynamic torque is a single restoring term rather than a real
lift/moment model, and structural failure from excessive angle of attack is not
simulated — you can fly sideways at max q and merely lose control, not the
vehicle.

## Layout

```
project.godot          scenes/main.tscn      one Node3D, everything built in code
scripts/
  vec3d.gd             double-precision vector
  body.gd              Aurora: gravity, atmosphere, rotation
  orbit.gd             Keplerian elements from a state vector
  rocket_stage.gd      stage + pressure-lapsed engine
  vessel.gd            RK4 flight dynamics, attitude, staging, SAS
  autopilot.gd         ascent guidance (shared with the test)
  rocket_designs.gd    the Argo I definition -- single source of truth
  planet_cap.gd        adaptive spherical-cap ground mesh
  scene_builder.gd     rocket and pad from primitives
  game.gd              floating origin, camera, input, game loop
  hud.gd  map_view.gd  instruments, drawn in code
shaders/
  sky.gdshader         gradient + stars + sun, altitude-driven
  planet.gdshader      terrain from lon/lat noise, limb haze
tools/test_physics.gd  the 65-check verification suite
```

## Note on this directory

`orbit_slice/` is a self-contained Godot project nested inside `SpaceY/`, with a
`.gdignore` so a Godot project at the parent level will skip it. It was isolated
because a separate effort in `SpaceY/game/` declares the same global class names
(`Vec3d`, `Vessel`, `Orbit`, `CelestialBody`, `Autopilot`); two scripts claiming
one `class_name` breaks a Godot project outright. Nothing outside this folder was
modified.
