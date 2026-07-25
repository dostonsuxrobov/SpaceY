class_name Orbit
extends RefCounted

## Two-body orbital mechanics: state vectors <-> classical elements, plus an
## exact Kepler propagator used for on-rails time warp.
##
## Frame convention (matches Godot's right-handed Y-up world):
##   +Y  is the body's spin axis / orbital pole
##   XZ  is the equatorial (reference) plane
##   +X  is the reference direction from which RAAN is measured
##
## An angle t measured counter-clockwise about +Y from +X corresponds to the
## direction (cos t, 0, -sin t), so angles in the equatorial plane are recovered
## with atan2(-w.z, w.x).

const EPS_E: float = 1e-8      ## below this, treat the orbit as circular
const EPS_I: float = 1e-8      ## below this, treat the orbit as equatorial


## Everything you need to describe and draw an orbit.
class Elements:
	extends RefCounted
	var semi_major: float = 0.0        ## a  (negative for hyperbolas)
	var eccentricity: float = 0.0      ## e
	var inclination: float = 0.0       ## i  [0, pi]
	var raan: float = 0.0              ## RAAN
	var arg_periapsis: float = 0.0     ## omega
	var true_anomaly: float = 0.0      ## nu
	var semi_latus: float = 0.0        ## p = a(1-e^2)
	var period: float = 0.0            ## 0 for non-closed orbits
	var apoapsis: float = 0.0          ## altitude above the surface (NAN if open)
	var periapsis: float = 0.0         ## altitude above the surface
	var apoapsis_r: float = 0.0        ## radius from centre
	var periapsis_r: float = 0.0
	var time_to_apoapsis: float = NAN
	var time_to_periapsis: float = NAN
	var specific_energy: float = 0.0   ## v^2/2 - mu/r
	var ang_momentum: Vec3d = null
	var ecc_vector: Vec3d = null
	var closed: bool = false

	func is_valid() -> bool:
		return ang_momentum != null and ang_momentum.length() > 1e-6


static func _wrap_tau(a: float) -> float:
	var x: float = fmod(a, TAU)
	return x + TAU if x < 0.0 else x


## --------------------------------------------------------------------------
## State vectors -> classical elements
## --------------------------------------------------------------------------
static func from_state(r: Vec3d, v: Vec3d, mu: float = CelestialBody.MU) -> Elements:
	var el := Elements.new()
	var rmag: float = r.length()
	var vmag: float = v.length()
	if rmag < 1e-6:
		return el

	var h: Vec3d = r.cross(v)
	var hmag: float = h.length()
	el.ang_momentum = h

	# Eccentricity vector: e = ((v^2 - mu/r) r - (r.v) v) / mu
	var rv: float = r.dot(v)
	var e_vec: Vec3d = r.mul(vmag * vmag - mu / rmag).sub(v.mul(rv)).mul(1.0 / mu)
	el.ecc_vector = e_vec
	el.eccentricity = e_vec.length()

	el.specific_energy = vmag * vmag * 0.5 - mu / rmag
	el.semi_latus = hmag * hmag / mu

	# a from vis-viva; guard the parabolic singularity.
	var inv_a: float = 2.0 / rmag - vmag * vmag / mu
	if absf(inv_a) < 1e-15:
		el.semi_major = INF
	else:
		el.semi_major = 1.0 / inv_a

	var pole := Vec3d.c(0.0, 1.0, 0.0)
	el.inclination = acos(clampf(h.y / maxf(hmag, 1e-12), -1.0, 1.0))

	# Node vector points at the ascending node.
	var n: Vec3d = pole.cross(h)
	var nmag: float = n.length()

	var e: float = el.eccentricity
	if nmag > EPS_I * hmag:
		el.raan = _wrap_tau(atan2(-n.z, n.x))
		if e > EPS_E:
			var c: float = clampf(n.dot(e_vec) / (nmag * e), -1.0, 1.0)
			el.arg_periapsis = acos(c)
			if e_vec.y < 0.0:
				el.arg_periapsis = TAU - el.arg_periapsis
		else:
			# Circular inclined: periapsis undefined, use the node as origin.
			el.arg_periapsis = 0.0
	else:
		# Equatorial: RAAN undefined, fold it into arg. of periapsis.
		el.raan = 0.0
		if e > EPS_E:
			el.arg_periapsis = _wrap_tau(atan2(-e_vec.z, e_vec.x))
			if h.y < 0.0:
				el.arg_periapsis = _wrap_tau(-el.arg_periapsis)
		else:
			el.arg_periapsis = 0.0

	# True anomaly, with the same degenerate-case fallbacks.
	if e > EPS_E:
		var cnu: float = clampf(e_vec.dot(r) / (e * rmag), -1.0, 1.0)
		el.true_anomaly = acos(cnu)
		if rv < 0.0:
			el.true_anomaly = TAU - el.true_anomaly
	elif nmag > EPS_I * hmag:
		# argument of latitude
		var cu: float = clampf(n.dot(r) / (nmag * rmag), -1.0, 1.0)
		el.true_anomaly = acos(cu)
		if r.y < 0.0:
			el.true_anomaly = TAU - el.true_anomaly
	else:
		# true longitude
		el.true_anomaly = _wrap_tau(atan2(-r.z, r.x))
		if h.y < 0.0:
			el.true_anomaly = _wrap_tau(-el.true_anomaly)

	el.closed = e < 1.0 - 1e-9 and el.semi_major > 0.0 and is_finite(el.semi_major)

	if el.closed:
		var a: float = el.semi_major
		el.apoapsis_r = a * (1.0 + e)
		el.periapsis_r = a * (1.0 - e)
		el.period = TAU * sqrt(a * a * a / mu)
		el.apoapsis = el.apoapsis_r - CelestialBody.RADIUS
		el.periapsis = el.periapsis_r - CelestialBody.RADIUS
		var tp: float = _time_since_periapsis(el, mu)
		el.time_to_periapsis = _wrap_positive(el.period - tp, el.period)
		el.time_to_apoapsis = _wrap_positive(el.period * 0.5 - tp, el.period)
	else:
		el.periapsis_r = el.semi_latus / (1.0 + e)
		el.periapsis = el.periapsis_r - CelestialBody.RADIUS
		el.apoapsis_r = NAN
		el.apoapsis = NAN
		el.period = 0.0
		el.time_to_apoapsis = NAN
		el.time_to_periapsis = _hyperbolic_time_to_periapsis(el, mu)
	return el


static func _wrap_positive(x: float, period: float) -> float:
	if period <= 0.0:
		return x
	var y: float = fmod(x, period)
	return y + period if y < 0.0 else y


## Eccentric anomaly from true anomaly (elliptical).
static func ecc_anomaly_from_true(nu: float, e: float) -> float:
	return 2.0 * atan2(sqrt(maxf(1.0 - e, 0.0)) * sin(nu * 0.5),
					   sqrt(maxf(1.0 + e, 0.0)) * cos(nu * 0.5))


static func true_from_ecc_anomaly(ea: float, e: float) -> float:
	return 2.0 * atan2(sqrt(maxf(1.0 + e, 0.0)) * sin(ea * 0.5),
					   sqrt(maxf(1.0 - e, 0.0)) * cos(ea * 0.5))


static func _time_since_periapsis(el: Elements, mu: float) -> float:
	var e: float = el.eccentricity
	var ea: float = ecc_anomaly_from_true(el.true_anomaly, e)
	var m: float = ea - e * sin(ea)              ## Kepler's equation
	var n_mean: float = sqrt(mu / pow(el.semi_major, 3.0))
	return _wrap_positive(m / n_mean, el.period)


static func _hyperbolic_time_to_periapsis(el: Elements, mu: float) -> float:
	var e: float = el.eccentricity
	if e <= 1.0 + 1e-12 or el.semi_major >= 0.0:
		return NAN
	var nu: float = el.true_anomaly
	if nu > PI:
		nu -= TAU
	var t: float = sqrt((e - 1.0) / (e + 1.0)) * tan(nu * 0.5)
	if absf(t) >= 1.0:
		return NAN
	var ha: float = 2.0 * atanh(t)               ## hyperbolic anomaly
	var m: float = e * sinh(ha) - ha
	var n_mean: float = sqrt(mu / pow(-el.semi_major, 3.0))
	return -m / n_mean


## --------------------------------------------------------------------------
## Elements -> position, for drawing the conic
## --------------------------------------------------------------------------
## Perifocal basis: P towards periapsis, W along angular momentum, Q = W x P.
static func perifocal_basis(el: Elements) -> Array:
	var w: Vec3d = el.ang_momentum.normalized()
	var p: Vec3d
	if el.eccentricity > EPS_E:
		p = el.ecc_vector.normalized()
	else:
		# Circular: pick the ascending node, or +X for an equatorial circle.
		var n: Vec3d = Vec3d.c(0.0, 1.0, 0.0).cross(el.ang_momentum)
		p = n.normalized() if n.length() > 1e-9 else Vec3d.c(1.0, 0.0, 0.0)
	var q: Vec3d = w.cross(p)
	return [p, q, w]


static func position_at_true_anomaly(el: Elements, nu: float) -> Vec3d:
	var basis: Array = perifocal_basis(el)
	var denom: float = 1.0 + el.eccentricity * cos(nu)
	if absf(denom) < 1e-9:
		return null
	var rr: float = el.semi_latus / denom
	if rr <= 0.0:
		return null
	return (basis[0] as Vec3d).mul(rr * cos(nu)).add((basis[1] as Vec3d).mul(rr * sin(nu)))


## Sample the conic into world-space points. For closed orbits this walks the
## full ellipse; for open ones it clips to the true-anomaly range that stays
## inside `max_r`.
static func sample(el: Elements, count: int = 192, max_r: float = 1.0e8) -> Array:
	var pts: Array = []
	if not el.is_valid():
		return pts
	if el.closed:
		for i in range(count + 1):
			var nu: float = TAU * float(i) / float(count)
			var p: Vec3d = position_at_true_anomaly(el, nu)
			if p != null:
				pts.append(p)
	else:
		# Asymptote: cos(nu) = -1/e. Stay just inside it.
		var nu_max: float = acos(clampf(-1.0 / el.eccentricity, -1.0, 1.0)) * 0.995
		for i in range(count + 1):
			var nu: float = -nu_max + 2.0 * nu_max * float(i) / float(count)
			var p: Vec3d = position_at_true_anomaly(el, nu)
			if p != null and p.length() <= max_r:
				pts.append(p)
	return pts


## --------------------------------------------------------------------------
## Kepler propagation (universal variables / Stumpff functions)
## --------------------------------------------------------------------------
## Valid for every conic type, including near-parabolic, which is why this is
## preferred over solving Kepler's equation per-case. Used for time warp: it
## advances the orbit exactly instead of accumulating integrator error.
static func _stumpff_c(z: float) -> float:
	if z > 1e-8:
		var s: float = sqrt(z)
		return (1.0 - cos(s)) / z
	if z < -1e-8:
		var s2: float = sqrt(-z)
		return (cosh(s2) - 1.0) / (-z)
	return 0.5 - z / 24.0 + z * z / 720.0


static func _stumpff_s(z: float) -> float:
	if z > 1e-8:
		var s: float = sqrt(z)
		return (s - sin(s)) / (s * s * s)
	if z < -1e-8:
		var s2: float = sqrt(-z)
		return (sinh(s2) - s2) / (s2 * s2 * s2)
	return 1.0 / 6.0 - z / 120.0 + z * z / 5040.0


## Advance (r0, v0) by dt. Returns [r, v]; falls back to the input on failure.
static func propagate(r0: Vec3d, v0: Vec3d, dt: float,
					  mu: float = CelestialBody.MU) -> Array:
	if absf(dt) < 1e-12:
		return [r0.copy(), v0.copy()]
	var sqrt_mu: float = sqrt(mu)
	var r0mag: float = r0.length()
	var v0mag: float = v0.length()
	if r0mag < 1e-6:
		return [r0.copy(), v0.copy()]

	var vr0: float = r0.dot(v0) / r0mag
	var alpha: float = 2.0 / r0mag - v0mag * v0mag / mu   ## = 1/a

	# Initial guess for the universal anomaly.
	var x: float
	if alpha > 1e-12:
		x = sqrt_mu * dt * alpha
	elif alpha < -1e-12:
		var a: float = 1.0 / alpha
		var sgn: float = signf(dt)
		var num: float = -2.0 * mu * alpha * dt
		var den: float = r0.dot(v0) + sgn * sqrt(-mu * a) * (1.0 - r0mag * alpha)
		x = sgn * sqrt(-a) * log(maxf(num / den, 1e-12))
	else:
		x = sqrt_mu * dt / r0mag

	var z: float = 0.0
	var converged := false
	for _i in range(80):
		z = alpha * x * x
		var cz: float = _stumpff_c(z)
		var sz: float = _stumpff_s(z)
		var f: float = (r0mag * vr0 / sqrt_mu) * x * x * cz \
			+ (1.0 - alpha * r0mag) * x * x * x * sz \
			+ r0mag * x - sqrt_mu * dt
		var df: float = (r0mag * vr0 / sqrt_mu) * x * (1.0 - alpha * x * x * sz) \
			+ (1.0 - alpha * r0mag) * x * x * cz + r0mag
		if absf(df) < 1e-30:
			break
		var dx: float = f / df
		x -= dx
		if absf(dx) < 1e-10 * maxf(1.0, absf(x)):
			converged = true
			break
	if not converged:
		z = alpha * x * x

	var cz2: float = _stumpff_c(z)
	var sz2: float = _stumpff_s(z)

	var f_l: float = 1.0 - (x * x / r0mag) * cz2
	var g_l: float = dt - (x * x * x / sqrt_mu) * sz2
	var r: Vec3d = r0.mul(f_l).add(v0.mul(g_l))
	var rmag: float = r.length()
	if rmag < 1e-6:
		return [r0.copy(), v0.copy()]

	var fdot: float = (sqrt_mu / (rmag * r0mag)) * (alpha * x * x * x * sz2 - x)
	var gdot: float = 1.0 - (x * x / rmag) * cz2
	var v: Vec3d = r0.mul(fdot).add(v0.mul(gdot))
	return [r, v]


## --------------------------------------------------------------------------
## Reporting helpers
## --------------------------------------------------------------------------
static func vis_viva_speed(r: float, a: float, mu: float = CelestialBody.MU) -> float:
	return sqrt(maxf(mu * (2.0 / r - 1.0 / a), 0.0))


## Delta-v needed at the current point to raise/lower the *opposite* apsis so
## the orbit becomes circular there. Used by the HUD's circularisation readout.
static func circularise_dv_at_apoapsis(el: Elements,
									   mu: float = CelestialBody.MU) -> float:
	if not el.closed:
		return NAN
	var ra: float = el.apoapsis_r
	var v_ap: float = vis_viva_speed(ra, el.semi_major, mu)
	var v_circ: float = sqrt(mu / ra)
	return v_circ - v_ap
