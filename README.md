# SpaceY

A playable 3D slice of a Kerbal-Space-Program-style launch game, built in Godot 4.5.
One mission: get a two-stage rocket from the pad into a stable orbit.

The point of the slice is that the flight model is **real**, not faked. Newtonian
gravity, a hydrostatic atmosphere, pressure-dependent engine performance,
aerodynamic stability from a centre of pressure behind the centre of mass, and a
full six-degree-of-freedom rigid body integrated in double precision.

```bash
play.bat
```

```bash
run_tests.bat
```

---

## Playing it

You start clamped to the pad with a cold engine.

| Key | Action |
| --- | --- |
| `SHIFT` / `CTRL` | throttle up / down |
| `Z` / `X` | full throttle / cut |
| `SPACE` | stage — first press releases the clamp, later presses separate |
| `W` / `S` | pitch |
| `A` / `D` | yaw |
| `Q` / `E` | roll |
| `T` | toggle SAS |
| `1` `2` `3` `4` | SAS prograde / retrograde / radial-out / stability |
| `P` | autopilot — flies the whole gravity turn for you |
| `M` | map view |
| `C` | cycle camera (orbit / chase / pad) |
| `.` / `,` | time warp up / down |
| `R` | restart |
| `H` | help overlay |
| mouse drag / wheel | orbit camera / zoom |

**The goal is to get both apoapsis *and* periapsis above 70 km** — the top of the
atmosphere. Anything lower decays.

**How to actually do it.** Throttle to full, press `SPACE`, and climb straight up
to about 250 m. Pitch a few degrees east (`W`, with the camera behind you), then
stop steering and let the rocket follow its own velocity vector — that is what a
gravity turn is, and the vehicle is aerodynamically stable so it will do it by
itself. Watch `AoA` on the left panel: keep it near zero, especially through
max-Q around 10 km. When apoapsis reads ~80 km, cut the throttle and coast. Near
apoapsis, burn horizontally (prograde, `1`) until periapsis climbs above 70 km.

Press `P` at any point to watch the autopilot fly exactly that profile.

---

## The world

The homeworld, *Verda*, uses KSP's Kerbin constants, which makes the flight model
checkable against numbers people already know:

| Quantity | Value |
| --- | --- |
| Radius | 600 km |
| μ = GM | 3.5316 × 10¹² m³/s² |
| Surface gravity μ/R² | **9.81 m/s²** |
| Sidereal day | 21 549.425 s → **174.94 m/s** at the equator |
| Atmosphere | 70 km, 101.325 kPa at sea level |
| Circular speed at 75 km | **2287.4 m/s** |

Launch is from the equator heading due east, so the planet's rotation is worth a
free 175 m/s.

## The vehicle

Modelled at true scale — the Blender mesh and the mass model describe the same
15.2 m object, sharing one datum at the base of the stage-1 tank.

| | Stage 1 "Booster" | Stage 2 "Upper" |
| --- | --- | --- |
| Thrust (vac) | 275 kN | 90 kN |
| Isp vac / sea level | 300 / 265 s | 345 / 200 s |
| Propellant | 9 500 kg | 2 200 kg |
| Burn time | 101.6 s | 82.7 s |
| Ideal Δv | 2 523 m/s | 2 345 m/s |

Liftoff mass 16 500 kg, liftoff TWR **1.50**, total ideal Δv **4 868 m/s** against
a requirement of roughly 3 400 m/s. Forgiving, but a sloppy ascent still fails.

---

## What the physics actually does

**Double precision where it matters.** Godot's `Vector3` is three float32s, and at
orbital radius a float32 ULP is 6.25 cm — far too coarse to integrate an orbit
without visible energy drift. All orbital state lives in `Vec3d`
(`scripts/physics/Vec3d.gd`), which uses GDScript's genuine float64. `Vector3` is
used only for rendering.

**Gravity.** Point mass, `a = -μ r/|r|³`.

**Atmosphere.** A hydrostatic, piecewise-linear-temperature model in the ISA style.
Temperature is linear within each layer, so the barometric equation integrates in
closed form — no lookup tables:

```
L ≠ 0:  P = P_b · (T_b / (T_b + L(H − H_b)))^(g₀ / R L)
L = 0:  P = P_b · exp(−g₀(H − H_b) / R T_b)
```

`H` is *geopotential* altitude, which is what makes those constant-g₀ formulas
exact in an inverse-square field. Density follows from the ideal gas law and the
speed of sound from `√(γRT)`, so Mach number is real.

**Engines.** Propellant mass flow is constant; it is the *thrust* that changes with
altitude, via `Isp` interpolated on ambient pressure — `ṁ = F_vac/(g₀·Isp_vac)`,
`F = ṁ·g₀·Isp(p)`. This is why the booster gains thrust as it climbs.

**Aerodynamics.** Axial drag uses a `Cd(Mach)` curve with a transonic peak. Angle of
attack produces a normal force `C_N = C_Nα sin α cos α + C_d,cross sin²α`, and the
whole aerodynamic force is applied at the **centre of pressure**, which sits ahead
of nothing and *behind* the centre of mass by at least one calibre at every
propellant level. That single geometric fact is what makes the rocket weathercock
into the wind and fly a gravity turn on its own. Aerodynamic pitch damping keeps it
from ringing.

**Six degrees of freedom.** Attitude is a unit quaternion advanced by
`q̇ = ½ q ⊗ ω_body`; body rates follow Euler's equations for the (diagonal,
axisymmetric) inertia tensor. Mass properties — total mass, centre of mass, both
principal moments — are recomputed from the propellant level every step via the
parallel-axis theorem, so the vehicle genuinely gets lighter and its balance
genuinely shifts as the tank drains.

**Control.** Engine gimbal (±5°/±4°) plus a reaction wheel. The SAS is a PD law on
the rotation error expressed as a body-frame rotation vector, normalised by the
torque actually available, so it behaves the same full or empty.

**Integration.** RK4 at a fixed 120 Hz, independent of frame rate. Above the
atmosphere with the engine off, time warp switches to an exact Kepler propagator
(universal variables / Stumpff functions) instead of integrating, so warping
cannot corrupt the orbit.

**Orbits.** Full classical elements from the state vector, with the degenerate
circular and equatorial cases handled. The line you see in map view is the real
conic implied by the current state, sampled from those elements — not a
forward-integrated trail.

---

## Verification

`run_tests.bat` runs **126 checks, all passing**. They test against closed-form
results and conservation laws rather than recorded output, so a regression shows up
as a broken invariant.

Highlights from the actual run:

```
specific orbital energy conserved over one orbit    relative drift 2.3e-15
angular momentum conserved over one orbit           relative drift 1.0e-15
RK4 tracks the analytic Kepler solution             0.000 m after one full orbit
sea-level density                                   1.225 kg/m^3
pressure at 11 km geopotential                      22 632 Pa  (ISA, 2.5e-6 rel)
hydrostatic balance dP/dh = -rho*g                  worst rel error 0.0000
drag equals 1/2 rho v^2 Cd A                        exact
net acceleration at terminal velocity               2.9e-15 m/s^2
static margin across the whole burn                 >= 1.12 calibres
torque-free angular momentum                        conserved in magnitude + direction
```

And the end-to-end ascent, flown by the autopilot through the same physics the
player uses:

```
apoapsis         77.43 km        drag loss        222 m/s
periapsis        72.09 km        gravity loss     858 m/s
eccentricity     0.0040          max dynamic q    38.6 kPa
inclination      0.000 deg       max g load       4.01 g
```

Those loss figures and that max-Q are in the range real launch vehicles actually
see, which is the strongest single signal that the model is behaving.

---

## Assets

Everything here was generated by the toolchain, nothing was hand-drawn:

| Asset | Made with |
| --- | --- |
| Rocket + launch pad (`.glb`) | Blender 5.1, procedural — `tools/build_rocket.py` |
| Planet surface map | OpenAI `gpt-image-1` — `tools/gen_textures.py` |
| Starfield, metal, concrete, particles | ImageMagick 7 — `tools/gen_textures.py` |
| Navball, flight markers | ImageMagick 7 — `tools/gen_ui.py` |
| Engine loops, ignition, staging, chime, 2 music tracks | ElevenLabs — `tools/gen_audio.py` |

Regenerate any of them by re-running the matching script; each skips work that
already exists. The Meshy key in `key/` went unused — the rocket needs dimensions
that match the mass model exactly, which procedural Blender gives and text-to-3D
does not.

## Layout

```
game/
  scripts/physics/    Vec3d, CelestialBody, Orbit, VesselConfig, Vessel, Autopilot
  scripts/game/       Main, FlightView, MapView, MeshFactory, AudioDirector
  scripts/ui/         HUD, Navball
  scenes/             Main.tscn, Capture.tscn (screenshot harness)
  tests/              test_physics.gd
  assets/             models, textures, audio
tools/                asset generation scripts
out/                  rendered screenshots and model previews
```

`godot --path game res://scenes/Capture.tscn` replays a full autopilot ascent and
writes annotated screenshots to `out/` — useful for checking rendering changes
without flying the mission by hand.

## Notes and limits

This is a slice, so it stops where the mission does: one vehicle, one body, no
docking, re-entry heating, or manoeuvre-node planner. Two deliberate modelling
choices worth naming: the atmosphere's top two layers are steepened and faded to
zero over the last 8 km so density reaches exactly nothing at the 70 km boundary
rather than stepping off a cliff, and the rotational equations use the conventional
rocket treatment that drops the `İω` term, since expelled propellant carries its own
angular momentum away.
