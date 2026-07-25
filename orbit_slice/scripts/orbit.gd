class_name Orbit
extends RefCounted

## Keplerian orbital elements derived from an instantaneous state vector.
##
## Everything here is textbook two-body mechanics:
##   specific energy   eps = v^2/2 - mu/r          -> semi-major axis
##   angular momentum  h   = r x v                 -> inclination
##   eccentricity      e   = (v x h)/mu - r_hat
##   Kepler's equation M   = E - e sin E           -> time to apsides

var valid := false
## False for parabolic/hyperbolic (escape) trajectories.
var closed := false
var semi_major := 0.0
var eccentricity := 0.0
var inclination := 0.0
## Radii from the body centre, not altitudes.
var apoapsis := 0.0
var periapsis := 0.0
var period := 0.0
var true_anomaly := 0.0
var eccentric_anomaly := 0.0
var mean_anomaly := 0.0
var time_to_apoapsis := -1.0
var time_to_periapsis := -1.0
var radius_now := 0.0
var speed := 0.0
var specific_energy := 0.0
## Argument of periapsis measured in the orbital plane, for drawing the map.
var arg_periapsis := 0.0
## Unit normal of the orbital plane.
var plane_normal := Vector3.UP


static func from_state(pos: Vec3d, vel: Vec3d, mu: float) -> Orbit:
	var o := Orbit.new()
	var r := pos.length()
	var v := vel.length()
	if r < 1.0 or mu <= 0.0:
		return o

	o.valid = true
	o.radius_now = r
	o.speed = v
	o.specific_energy = 0.5 * v * v - mu / r

	var h_vec := pos.cross(vel)
	var h := h_vec.length()
	o.plane_normal = h_vec.normalized().to_v3()
	if h > 0.0:
		o.inclination = acos(clampf(h_vec.y / h, -1.0, 1.0))

	# e = (v x h)/mu - r_hat
	var e_vec := vel.cross(h_vec).mul(1.0 / mu).sub(pos.normalized())
	o.eccentricity = e_vec.length()

	# A near-zero energy is parabolic; treat it as an escape trajectory.
	if absf(o.specific_energy) < 1e-9:
		o.closed = false
		o.semi_major = INF
		o.periapsis = h * h / mu * 0.5
		o.apoapsis = INF
		return o

	o.semi_major = -mu / (2.0 * o.specific_energy)
	o.closed = o.specific_energy < 0.0 and o.eccentricity < 1.0

	var a := o.semi_major
	o.periapsis = a * (1.0 - o.eccentricity)
	o.apoapsis = a * (1.0 + o.eccentricity) if o.closed else INF

	if o.eccentricity > 1e-9 and h > 0.0:
		# True anomaly straight from the eccentricity vector, valid for any conic.
		var e_hat := e_vec.normalized()
		var cos_nu := clampf(e_hat.dot(pos.normalized()), -1.0, 1.0)
		o.true_anomaly = acos(cos_nu)
		if pos.dot(vel) < 0.0:
			o.true_anomaly = TAU - o.true_anomaly
		# Argument of periapsis inside the orbital plane, from the ascending node.
		var n_vec := Vec3d.make(0.0, 1.0, 0.0).cross(h_vec)
		if n_vec.length() > 1e-6:
			var n_hat := n_vec.normalized()
			o.arg_periapsis = acos(clampf(n_hat.dot(e_hat), -1.0, 1.0))
			if e_hat.y < 0.0:
				o.arg_periapsis = TAU - o.arg_periapsis
	else:
		# Circular: measure the anomaly from the position itself.
		o.true_anomaly = 0.0

	if not o.closed:
		return o

	o.period = TAU * sqrt(a * a * a / mu)
	var n := TAU / o.period

	# e sin E = (r . v)/sqrt(mu a);  e cos E = 1 - r/a
	o.eccentric_anomaly = atan2(pos.dot(vel) / sqrt(mu * a), 1.0 - r / a)
	o.mean_anomaly = o.eccentric_anomaly - o.eccentricity * sin(o.eccentric_anomaly)

	# M is zero at periapsis and PI at apoapsis.
	o.time_to_apoapsis = fposmod(PI - o.mean_anomaly, TAU) / n
	o.time_to_periapsis = fposmod(-o.mean_anomaly, TAU) / n
	return o


func apoapsis_alt(body_radius: float) -> float:
	return apoapsis - body_radius if closed else INF


func periapsis_alt(body_radius: float) -> float:
	return periapsis - body_radius


## Orbital radius at a given true anomaly, from the conic equation
## r = p / (1 + e cos nu). Used to plot the trajectory on the map.
func radius_at(nu: float) -> float:
	if not valid:
		return 0.0
	var p: float
	if is_inf(semi_major):
		p = periapsis * 2.0
	else:
		p = semi_major * (1.0 - eccentricity * eccentricity)
	var denom := 1.0 + eccentricity * cos(nu)
	if denom <= 1e-6:
		return INF
	return p / denom
