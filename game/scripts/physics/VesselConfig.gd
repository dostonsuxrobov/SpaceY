class_name VesselConfig
extends RefCounted

## Static description of the launch vehicle: geometry, mass breakdown, engines
## and aerodynamic coefficients.
##
## The body frame has +Y along the vehicle's long axis (nose up) and its ORIGIN
## at the base of the stage-1 tank -- exactly the same datum tools/build_rocket.py
## uses, so the mesh and the mass model describe the same object.
##
##   y = -1.60   stage-1 nozzle exit
##   y =  0.00   stage-1 tank base            <- body origin
##   y =  7.00   top of stage-1 tank
##   y =  7.60   top of interstage / stage-2 tank base
##   y = 11.60   top of stage-2 tank
##   y = 13.60   capsule tip
##
## Performance summary (derived, verified in tests/test_physics.gd):
##   liftoff mass  16 500 kg      liftoff TWR   1.50
##   stage 1       275 kN vac, Isp 300/265 s,  101.6 s burn
##   stage 2        90 kN vac, Isp 345/200 s,   82.7 s burn
##   total vacuum delta-v ~4 870 m/s against a ~3 400 m/s requirement to orbit

const TOTAL_LENGTH: float = 15.2       ## nozzle exit to capsule tip
const S1_RADIUS: float = 0.90
const S2_RADIUS: float = 0.75

## Payload, always present.
const PAYLOAD_MASS: float = 1000.0
const PAYLOAD_Y: float = 12.40
const PAYLOAD_R: float = 0.75
const PAYLOAD_L: float = 2.00


## The vehicle currently loaded. Null until first use, then either the stock
## design or whatever the assembly editor compiled.
##
## Treat the returned array as READ-ONLY: it is shared, not copied, because
## stages() is called from inside the RK4 derivative several hundred times a
## second and rebuilding it there would be pure garbage.
static var _design: Array = []


## The active vehicle: an array of stage dictionaries, bottom stage first.
static func stages() -> Array:
	if _design.is_empty():
		_design = stock_stages()
	return _design


## Install a design compiled by the assembly editor. Pass an empty array to go
## back to the stock vehicle.
static func set_design(design: Array) -> void:
	_design = design if design != null else []


static func reset_to_stock() -> void:
	_design = stock_stages()


## True when the loaded vehicle is the factory one.
static func is_stock() -> bool:
	if _design.is_empty():
		return true
	var s: Array = stock_stages()
	if _design.size() != s.size():
		return false
	for i in range(s.size()):
		if _design[i].get("name", "") != s[i]["name"] \
				or absf(float(_design[i].get("fuel_max", -1.0)) - s[i]["fuel_max"]) > 1e-6:
			return false
	return true


## One stage: structure, propellant and its engine.
##
##   dry     : array of [mass, y_centre, radius, length] rigid components
##   fuel_*  : propellant modelled as a cylinder that sits at the BOTTOM of the
##             tank and shrinks downward as it drains, so the centre of mass
##             migrates the way a real tank's does
##   engine  : thrust_vac (N), isp_vac / isp_sl (s), gimbal (deg), y_thrust (m)
static func stock_stages() -> Array:
	return [
		{
			"name": "Booster",
			"dry": [
				[1200.0, -0.30, 0.60, 1.60],   # engine + thrust structure
				[1400.0,  3.80, 0.90, 7.60],   # tankage, skirt, interstage, fins
			],
			"fuel_max": 9500.0,
			"fuel_y_bottom": 0.0,
			"fuel_length": 7.00,
			"fuel_radius": 0.86,
			"thrust_vac": 275000.0,
			"isp_vac": 300.0,
			"isp_sl": 265.0,
			"gimbal_deg": 5.0,
			"y_thrust": -0.50,
			"sas_torque": 12000.0,
			# aero for the FULL stack while this stage is attached
			"ref_area": PI * S1_RADIUS * S1_RADIUS,
			"cn_alpha": 8.0,
			"cop_y": 2.80,                     # fins pull the pressure centre aft
			"ref_length": TOTAL_LENGTH,
		},
		{
			"name": "Upper",
			"dry": [
				[350.0,  7.90, 0.45, 1.00],    # vacuum engine
				[850.0,  9.60, 0.75, 4.00],    # tankage + RCS
			],
			"fuel_max": 2200.0,
			"fuel_y_bottom": 7.60,
			"fuel_length": 4.00,
			"fuel_radius": 0.72,
			"thrust_vac": 90000.0,
			"isp_vac": 345.0,
			"isp_sl": 200.0,
			"gimbal_deg": 4.0,
			"y_thrust": 7.70,
			"sas_torque": 5000.0,
			"ref_area": PI * S2_RADIUS * S2_RADIUS,
			"cn_alpha": 3.0,                   # no fins up here
			"cop_y": 9.00,
			"ref_length": 7.6,
		},
	]


## --------------------------------------------------------------------------
## Aerodynamics
## --------------------------------------------------------------------------
## Axial drag coefficient versus Mach for a slender finned body: flat subsonic,
## a transonic rise peaking just past M=1, then a slow supersonic decay.
const CD_TABLE: Array = [
	[0.00, 0.28], [0.50, 0.28], [0.80, 0.30], [0.90, 0.36],
	[0.95, 0.46], [1.05, 0.62], [1.20, 0.60], [1.40, 0.55],
	[2.00, 0.44], [3.00, 0.35], [5.00, 0.29], [8.00, 0.26],
	[25.0, 0.25],
]

## Cross-flow drag coefficient: the sin^2(alpha) term that keeps the normal
## force finite and sensible at large angle of attack.
const CD_CROSSFLOW: float = 1.2

## Aerodynamic pitch/yaw damping coefficient (dimensionless).
const PITCH_DAMPING: float = 0.55


static func cd_axial(mach: float) -> float:
	var m: float = maxf(mach, 0.0)
	var n: int = CD_TABLE.size()
	if m <= CD_TABLE[0][0]:
		return CD_TABLE[0][1]
	if m >= CD_TABLE[n - 1][0]:
		return CD_TABLE[n - 1][1]
	for i in range(n - 1):
		var a: Array = CD_TABLE[i]
		var b: Array = CD_TABLE[i + 1]
		if m >= a[0] and m <= b[0]:
			var t: float = (m - a[0]) / (b[0] - a[0])
			return a[1] + (b[1] - a[1]) * t
	return CD_TABLE[n - 1][1]


## --------------------------------------------------------------------------
## Derived engine numbers
## --------------------------------------------------------------------------
## Propellant mass flow is CONSTANT for a given throttle; it is the thrust that
## changes with altitude. mdot = F_vac / (g0 * Isp_vac).
static func mass_flow_max(stage: Dictionary) -> float:
	return stage["thrust_vac"] / (CelestialBody.G0 * stage["isp_vac"])


## Specific impulse at an ambient pressure ratio (0 = vacuum, 1 = sea level).
static func isp_at(stage: Dictionary, pressure_ratio: float) -> float:
	var p: float = clampf(pressure_ratio, 0.0, 1.0)
	return lerpf(stage["isp_vac"], stage["isp_sl"], p)


static func thrust_at(stage: Dictionary, pressure_ratio: float, throttle: float) -> float:
	var mdot: float = mass_flow_max(stage) * clampf(throttle, 0.0, 1.0)
	return mdot * CelestialBody.G0 * isp_at(stage, pressure_ratio)


static func burn_time(stage: Dictionary) -> float:
	var mdot: float = mass_flow_max(stage)
	return stage["fuel_max"] / mdot if mdot > 0.0 else 0.0


## --------------------------------------------------------------------------
## Mass properties
## --------------------------------------------------------------------------
## Total mass of every stage from `first` upward, with `fuel_now` in the first
## one and full tanks above it.
static func total_mass(first: int, fuel_now: float) -> float:
	var st: Array = stages()
	var m: float = PAYLOAD_MASS
	for i in range(first, st.size()):
		var s: Dictionary = st[i]
		for c in s["dry"]:
			m += c[0]
		m += fuel_now if i == first else s["fuel_max"]
	return m


## Full rigid-body mass properties for the current configuration.
##
## Returns { mass, com_y, i_axial, i_transverse } where the inertia tensor is
## diag(i_transverse, i_axial, i_transverse) about the centre of mass -- the
## vehicle is axisymmetric about +Y, so it is diagonal by construction.
static func mass_properties(first: int, fuel_now: float) -> Dictionary:
	var st: Array = stages()
	var parts: Array = []   # [mass, y, radius, length]

	parts.append([PAYLOAD_MASS, PAYLOAD_Y, PAYLOAD_R, PAYLOAD_L])
	for i in range(first, st.size()):
		var s: Dictionary = st[i]
		for c in s["dry"]:
			parts.append([c[0], c[1], c[2], c[3]])
		var fm: float = fuel_now if i == first else s["fuel_max"]
		if fm > 1e-6:
			var frac: float = clampf(fm / s["fuel_max"], 0.0, 1.0)
			var h: float = s["fuel_length"] * frac
			parts.append([fm, s["fuel_y_bottom"] + h * 0.5, s["fuel_radius"], h])

	var mass: float = 0.0
	var moment: float = 0.0
	for p in parts:
		mass += p[0]
		moment += p[0] * p[1]
	if mass <= 0.0:
		return {"mass": 1.0, "com_y": 0.0, "i_axial": 1.0, "i_transverse": 1.0}
	var com_y: float = moment / mass

	# Solid cylinder about its own centre, then the parallel-axis shift.
	var i_axial: float = 0.0
	var i_trans: float = 0.0
	for p in parts:
		var m: float = p[0]
		var r: float = p[2]
		var l: float = p[3]
		i_axial += 0.5 * m * r * r
		var dy: float = p[1] - com_y
		i_trans += m * (3.0 * r * r + l * l) / 12.0 + m * dy * dy

	return {
		"mass": mass,
		"com_y": com_y,
		"i_axial": maxf(i_axial, 1e-3),
		"i_transverse": maxf(i_trans, 1e-3),
	}


## Ideal (Tsiolkovsky) delta-v still available, summed over the remaining
## stages, evaluated at vacuum Isp.
static func delta_v_remaining(first: int, fuel_now: float) -> float:
	var st: Array = stages()
	var dv: float = 0.0
	for i in range(first, st.size()):
		var s: Dictionary = st[i]
		var fuel: float = fuel_now if i == first else s["fuel_max"]
		var m0: float = total_mass(i, fuel)
		var mf: float = m0 - fuel
		if mf > 1e-6 and m0 > mf:
			dv += s["isp_vac"] * CelestialBody.G0 * log(m0 / mf)
	return dv


## Delta-v left in just the active stage.
static func stage_delta_v(first: int, fuel_now: float) -> float:
	var st: Array = stages()
	if first >= st.size():
		return 0.0
	var s: Dictionary = st[first]
	var m0: float = total_mass(first, fuel_now)
	var mf: float = m0 - fuel_now
	if mf <= 1e-6 or m0 <= mf:
		return 0.0
	return s["isp_vac"] * CelestialBody.G0 * log(m0 / mf)
