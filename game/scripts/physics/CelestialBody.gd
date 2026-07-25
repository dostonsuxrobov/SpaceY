class_name CelestialBody
extends RefCounted

## The homeworld: "Verda". Numerically identical to KSP's Kerbin so the flight
## profile can be checked against well-known reference values:
##
##     surface gravity        mu / R^2          = 9.810 m/s^2
##     low-orbit speed @75km  sqrt(mu/(R+75km)) = 2287.4 m/s
##     equatorial rotation    2*pi*R/T_sid      = 174.9 m/s
##
## All lengths in metres, masses in kg, times in seconds. Frame is
## planet-centred inertial (PCI): the body sits at the origin and spins about
## +Y; the planet does NOT move, so this is a genuine inertial frame for
## two-body purposes.

const G0: float = 9.80665          ## standard gravity, used for Isp -> exhaust velocity
const R_AIR: float = 287.053       ## specific gas constant of the air mix, J/(kg*K)
const GAMMA: float = 1.4           ## ratio of specific heats

const RADIUS: float = 600000.0
const MU: float = 3.5316e12        ## G*M
const SIDEREAL_PERIOD: float = 21549.425
const ATMO_TOP: float = 70000.0
const SEA_LEVEL_PRESSURE: float = 101325.0
const SEA_LEVEL_TEMP: float = 288.15

## Angular velocity vector of the body (rad/s about +Y).
static func omega() -> Vec3d:
	return Vec3d.c(0.0, TAU / SIDEREAL_PERIOD, 0.0)


static func surface_gravity() -> float:
	return MU / (RADIUS * RADIUS)


## Speed of a point fixed to the surface, as seen from the inertial frame.
static func surface_velocity_at(r: Vec3d) -> Vec3d:
	return omega().cross(r)


## Circular orbital speed at radius r (from the centre, not the surface).
static func circular_speed(r: float) -> float:
	return sqrt(MU / r)


static func escape_speed(r: float) -> float:
	return sqrt(2.0 * MU / r)


static func altitude_of(r: Vec3d) -> float:
	return r.length() - RADIUS


## --------------------------------------------------------------------------
## Atmosphere
## --------------------------------------------------------------------------
##
## A hydrostatic, piecewise-linear-temperature atmosphere in the ISA style.
## Because temperature is linear within each layer, the barometric equation
## integrates in closed form -- no numerical integration, no lookup tables:
##
##     L != 0 :  P = P_b * (T_b / (T_b + L*(H - H_b)))^( g0 / (R*L) )
##     L == 0 :  P = P_b * exp( -g0*(H - H_b) / (R*T_b) )
##
## H is GEOPOTENTIAL altitude, H = R_p*h/(R_p + h). Using geopotential altitude
## is what makes the constant-g0 formulas above exact in an inverse-square
## gravity field, which matters here: Verda's radius is small enough that
## 70 km geometric is only 62.7 km geopotential.
##
## Layer table: rows of [H_base, T_base, lapse_rate]. The first four layers are
## the standard ISA values; the top two are steepened so density decays to
## effectively nothing by the 70 km boundary, and a C1 taper over the last
## 8 km closes it off smoothly instead of with a step.

const LAYERS: Array = [
	[0.0,     288.15, -0.0065],
	[11000.0, 216.65,  0.0],
	[20000.0, 216.65,  0.0010],
	[32000.0, 228.65,  0.0028],
	[47000.0, 270.65, -0.0040],
	[57000.0, 230.65, -0.0035],
]

const TAPER_START: float = 62000.0   ## geometric altitude where the fade-out begins


static func geopotential(h: float) -> float:
	return RADIUS * h / (RADIUS + h)


## Temperature (K) and pressure (Pa) at geometric altitude h.
static func temperature_pressure(h: float) -> Array:
	if h >= ATMO_TOP:
		return [4.0, 0.0]
	var hh: float = geopotential(maxf(h, 0.0))

	var t: float = SEA_LEVEL_TEMP
	var p: float = SEA_LEVEL_PRESSURE
	for i in range(LAYERS.size()):
		var base: float = LAYERS[i][0]
		var t_b: float = LAYERS[i][1]
		var lapse: float = LAYERS[i][2]
		var top: float = LAYERS[i + 1][0] if i + 1 < LAYERS.size() else INF
		if hh <= base:
			break
		var dh: float = minf(hh, top) - base
		# `t`/`p` currently hold the values at this layer's base.
		if absf(lapse) < 1e-12:
			p *= exp(-G0 * dh / (R_AIR * t_b))
			t = t_b
		else:
			var t_here: float = t_b + lapse * dh
			p *= pow(t_b / t_here, G0 / (R_AIR * lapse))
			t = t_here
		if hh <= top:
			break
	return [maxf(t, 4.0), maxf(p, 0.0)]


static func pressure(h: float) -> float:
	return temperature_pressure(h)[1]


static func temperature(h: float) -> float:
	return temperature_pressure(h)[0]


## Smooth (C1) shoulder so density reaches exactly zero at ATMO_TOP rather than
## stepping off a cliff, which would put a discontinuity in the force model.
static func _taper(h: float) -> float:
	if h <= TAPER_START:
		return 1.0
	if h >= ATMO_TOP:
		return 0.0
	var u: float = (h - TAPER_START) / (ATMO_TOP - TAPER_START)
	return 1.0 - u * u * (3.0 - 2.0 * u)


static func density(h: float) -> float:
	if h >= ATMO_TOP:
		return 0.0
	var tp: Array = temperature_pressure(h)
	var rho: float = tp[1] / (R_AIR * tp[0])
	return rho * _taper(h)


static func speed_of_sound(h: float) -> float:
	if h >= ATMO_TOP:
		return 1.0
	return sqrt(GAMMA * R_AIR * temperature_pressure(h)[0])


## Ambient pressure as a fraction of sea level -- this is what interpolates
## engine Isp between its vacuum and sea-level ratings.
static func pressure_ratio(h: float) -> float:
	return clampf(pressure(h) / SEA_LEVEL_PRESSURE, 0.0, 1.0)


## --------------------------------------------------------------------------
## Gravity
## --------------------------------------------------------------------------
## Point-mass (spherical) gravity: a = -mu * r_hat / |r|^2.
static func gravity_at(r: Vec3d) -> Vec3d:
	var d2: float = r.length_sq()
	if d2 < 1.0:
		return Vec3d.zero()
	var d: float = sqrt(d2)
	return r.mul(-MU / (d2 * d))


## --------------------------------------------------------------------------
## Surface frame helpers (east/north/up at a position)
## --------------------------------------------------------------------------
static func up_at(r: Vec3d) -> Vec3d:
	return r.normalized()


static func east_at(r: Vec3d) -> Vec3d:
	var e: Vec3d = Vec3d.c(0.0, 1.0, 0.0).cross(r)
	if e.length_sq() < 1e-6:
		return Vec3d.c(1.0, 0.0, 0.0)
	return e.normalized()


static func north_at(r: Vec3d) -> Vec3d:
	return up_at(r).cross(east_at(r)).normalized()


## Geodetic (here: geocentric, the body is a sphere) latitude/longitude in
## radians. Longitude is measured in the inertial frame.
static func latitude_of(r: Vec3d) -> float:
	var l: float = r.length()
	if l < 1e-9:
		return 0.0
	return asin(clampf(r.y / l, -1.0, 1.0))


static func longitude_of(r: Vec3d) -> float:
	return atan2(r.z, r.x)
