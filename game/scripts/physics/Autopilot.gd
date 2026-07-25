class_name Autopilot
extends RefCounted

## Two things live here:
##
##   1. An attitude controller (the "SAS") that converts a desired pointing
##      direction into gimbal + reaction-wheel commands, using a PD law on the
##      rotation error expressed as a body-frame rotation vector.
##
##   2. An ascent guidance program that flies a classic gravity turn: vertical
##      climb, a small pitch kick to the east, then follow a pitch schedule
##      until apoapsis reaches the target, coast, and circularise at apoapsis.

enum Mode { OFF, STABILITY, PROGRADE, RETROGRADE, SURFACE_PROGRADE, RADIAL_OUT, NORMAL }
enum Phase { IDLE, VERTICAL, PITCH_KICK, GRAVITY_TURN, COAST, CIRCULARISE, DONE, FAILED }

## PD gains, expressed as a natural frequency and damping ratio so they are
## independent of the vehicle's inertia (which changes as propellant burns).
const OMEGA_N: float = 0.85
const ZETA: float = 1.15
const MAX_RATE_CMD: float = 0.30    ## rad/s^2 ceiling on commanded angular accel

## Never point more than this far from surface prograde while dynamic pressure
## is high -- exceeding it in a real vehicle means structural loads or a flip.
const MAX_AOA_HIGH_Q: float = 7.0   ## degrees
const HIGH_Q_THRESHOLD: float = 4000.0  ## Pa

## Ascent profile.
const TURN_START_ALT: float = 250.0
const TURN_END_ALT: float = 48000.0
const TURN_EXPONENT: float = 0.5
const PITCH_KICK_DEG: float = 5.0
const TARGET_APOAPSIS: float = 80000.0
const TARGET_HEADING: float = PI * 0.5     ## due east, to bank the planet's spin

var mode: int = Mode.STABILITY
var phase: int = Phase.IDLE
var enabled: bool = false
var target_apoapsis: float = TARGET_APOAPSIS
var status_text: String = "idle"


# ---------------------------------------------------------------------------
# Attitude controller
# ---------------------------------------------------------------------------
## Body-frame control command in [-1,1]^3 that drives the nose toward
## `target_dir` (a world-space unit vector). Roll is simply damped to zero.
static func point_at(v: Vessel, target_dir: Vec3d) -> Vec3d:
	var s: Vessel.State = v.state
	var nose: Vec3d = s.nose()
	var t: Vec3d = target_dir.normalized()
	if t.length_sq() < 0.5:
		return stabilise(v)

	var axis: Vec3d = nose.cross(t)
	var sin_a: float = axis.length()
	var cos_a: float = clampf(nose.dot(t), -1.0, 1.0)
	var angle: float = atan2(sin_a, cos_a)

	var err_world: Vec3d
	if sin_a < 1e-9:
		# Exactly aligned, or exactly reversed: pick any perpendicular axis.
		if cos_a > 0.0:
			err_world = Vec3d.zero()
		else:
			var perp: Vec3d = s.body_axis(0)
			err_world = perp.mul(PI)
	else:
		err_world = axis.mul(angle / sin_a)

	var err_body: Vec3d = err_world.rotated_by_quat_inv(s.qw, s.qx, s.qy, s.qz)

	var kp: float = OMEGA_N * OMEGA_N
	var kd: float = 2.0 * ZETA * OMEGA_N
	var alpha := Vec3d.c(
		kp * err_body.x - kd * s.w.x,
		-kd * s.w.y,                       ## roll: damp only
		kp * err_body.z - kd * s.w.z)
	return _alpha_to_command(v, alpha)


## Kill all rotation and hold the current attitude.
static func stabilise(v: Vessel) -> Vec3d:
	var kd: float = 2.0 * ZETA * OMEGA_N
	var s: Vessel.State = v.state
	return _alpha_to_command(v, Vec3d.c(-kd * s.w.x, -kd * s.w.y, -kd * s.w.z))


## Convert a desired body angular acceleration into a normalised actuator
## command, by asking how much torque each axis can actually produce right now.
static func _alpha_to_command(v: Vessel, alpha: Vec3d) -> Vec3d:
	var stage: Dictionary = v.active_stage()
	if stage.is_empty():
		return Vec3d.zero()
	var mp: Dictionary = VesselConfig.mass_properties(v.stage_index, v.state.fuel)
	var ixx: float = mp["i_transverse"]
	var iyy: float = mp["i_axial"]

	var a := Vec3d.c(
		clampf(alpha.x, -MAX_RATE_CMD, MAX_RATE_CMD),
		clampf(alpha.y, -MAX_RATE_CMD, MAX_RATE_CMD),
		clampf(alpha.z, -MAX_RATE_CMD, MAX_RATE_CMD))

	var tau_x: float = ixx * a.x
	var tau_y: float = iyy * a.y
	var tau_z: float = ixx * a.z

	# Available authority: gimbal (only while the engine is lit) + reaction wheel.
	var sas: float = stage["sas_torque"]
	var arm: float = absf(mp["com_y"] - stage["y_thrust"])
	var gimbal_tau: float = v.tel["thrust"] * sin(deg_to_rad(stage["gimbal_deg"])) * arm
	var avail_pitch: float = maxf(gimbal_tau + sas, 1e-3)
	var avail_roll: float = maxf(sas, 1e-3)

	return Vec3d.c(
		clampf(tau_x / avail_pitch, -1.0, 1.0),
		clampf(tau_y / avail_roll, -1.0, 1.0),
		clampf(tau_z / avail_pitch, -1.0, 1.0))


## Direction the given SAS mode wants the nose to point.
static func mode_direction(v: Vessel, m: int) -> Vec3d:
	var s: Vessel.State = v.state
	match m:
		Mode.PROGRADE:
			return s.v.normalized()
		Mode.RETROGRADE:
			return s.v.normalized().neg()
		Mode.SURFACE_PROGRADE:
			return v.surface_velocity().normalized()
		Mode.RADIAL_OUT:
			return CelestialBody.up_at(s.r)
		Mode.NORMAL:
			var h: Vec3d = s.r.cross(s.v)
			return h.normalized()
		_:
			return Vec3d.zero()


## The control command for the current SAS mode.
static func sas_command(v: Vessel, m: int) -> Vec3d:
	if m == Mode.OFF:
		return Vec3d.zero()
	if m == Mode.STABILITY:
		return stabilise(v)
	var d: Vec3d = mode_direction(v, m)
	if d.length_sq() < 0.5:
		return stabilise(v)
	return point_at(v, d)


# ---------------------------------------------------------------------------
# Ascent guidance
# ---------------------------------------------------------------------------
## Build a world-space direction from a pitch angle above the local horizon and
## a compass heading (0 = north, pi/2 = east).
static func heading_vector(v: Vessel, pitch_above_horizon: float,
						   heading: float) -> Vec3d:
	var r: Vec3d = v.state.r
	var up: Vec3d = CelestialBody.up_at(r)
	var north: Vec3d = CelestialBody.north_at(r)
	var east: Vec3d = CelestialBody.east_at(r)
	var horiz: Vec3d = north.mul(cos(heading)).add(east.mul(sin(heading)))
	return up.mul(sin(pitch_above_horizon)).add(horiz.mul(cos(pitch_above_horizon)))


## Scheduled pitch above the horizon during the turn.
static func scheduled_pitch(alt: float) -> float:
	var u: float = clampf((alt - TURN_START_ALT) / (TURN_END_ALT - TURN_START_ALT),
						  0.0, 1.0)
	return deg_to_rad(90.0) * (1.0 - pow(u, TURN_EXPONENT))


## Advance the ascent program one tick. Sets vessel throttle + control and may
## trigger staging. Returns the desired pointing direction (for the HUD).
func update(v: Vessel, dt: float) -> Vec3d:
	var alt: float = v.altitude()
	var el: Orbit.Elements = v.orbit()
	var dir: Vec3d = CelestialBody.up_at(v.state.r)

	# Auto-stage the moment the active stage runs dry.
	if v.out_of_fuel() and v.has_stage():
		if not v.separate():
			if phase != Phase.DONE:
				phase = Phase.FAILED
				status_text = "out of propellant"

	match phase:
		Phase.IDLE:
			v.throttle = 1.0
			phase = Phase.VERTICAL
			status_text = "vertical climb"

		Phase.VERTICAL:
			v.throttle = 1.0
			dir = CelestialBody.up_at(v.state.r)
			if alt > TURN_START_ALT:
				phase = Phase.PITCH_KICK
				status_text = "pitch kick"

		Phase.PITCH_KICK:
			v.throttle = 1.0
			dir = heading_vector(v, deg_to_rad(90.0 - PITCH_KICK_DEG), TARGET_HEADING)
			# Hold the kick until the velocity vector itself has tipped over,
			# then let gravity do the rest of the turning.
			var sv: Vec3d = v.surface_velocity()
			if sv.length() > 1.0:
				var fpa: float = asin(clampf(
					sv.normalized().dot(CelestialBody.up_at(v.state.r)), -1.0, 1.0))
				if fpa < deg_to_rad(87.0):
					phase = Phase.GRAVITY_TURN
					status_text = "gravity turn"

		Phase.GRAVITY_TURN:
			v.throttle = 1.0
			dir = heading_vector(v, scheduled_pitch(alt), TARGET_HEADING)
			dir = _limit_aoa(v, dir)
			if el.closed and el.apoapsis >= target_apoapsis:
				v.throttle = 0.0
				phase = Phase.COAST
				status_text = "coasting to apoapsis"

		Phase.COAST:
			v.throttle = 0.0
			dir = v.state.v.normalized()
			# Start the circularisation burn early enough that it straddles
			# apoapsis: half the burn before, half after.
			var dv_need: float = circularise_delta_v(v).length()
			var lead: float = _burn_time_for(v, dv_need) * 0.5 + 1.0
			if not el.closed:
				phase = Phase.CIRCULARISE
				status_text = "circularising"
			elif alt < CelestialBody.ATMO_TOP and el.apoapsis < target_apoapsis * 0.92:
				# Drag is still eating the apoapsis; top it back up.
				phase = Phase.GRAVITY_TURN
				status_text = "re-boosting apoapsis"
			elif is_finite(el.time_to_apoapsis) and el.time_to_apoapsis <= lead:
				phase = Phase.CIRCULARISE
				status_text = "circularising"

		Phase.CIRCULARISE:
			# Steer straight down the delta-v vector that turns the current
			# state into a circular orbit at this radius. Near apoapsis that is
			# almost pure horizontal-prograde, but this formulation also nulls
			# any residual radial velocity instead of letting it raise apoapsis.
			var dv_vec: Vec3d = circularise_delta_v(v)
			var need: float = dv_vec.length()
			if need > 1e-6:
				dir = dv_vec.normalized()
			else:
				dir = v.state.v.normalized()
			if need < 1.0 or (el.closed and el.periapsis >= CelestialBody.ATMO_TOP
							  and el.eccentricity < 0.004):
				v.throttle = 0.0
				phase = Phase.DONE
				status_text = "orbit achieved"
			else:
				# Feather the throttle on the last few m/s for a precise finish.
				v.throttle = clampf(need / 15.0, 0.05, 1.0)

		Phase.DONE, Phase.FAILED:
			v.throttle = 0.0
			dir = v.state.v.normalized()

	v.ctl = Autopilot.point_at(v, dir)
	return dir


## Clamp the commanded direction to a small cone around surface prograde while
## dynamic pressure is high.
static func _limit_aoa(v: Vessel, desired: Vec3d) -> Vec3d:
	if v.tel["q_dyn"] < HIGH_Q_THRESHOLD:
		return desired
	var pro: Vec3d = v.surface_velocity()
	if pro.length() < 1.0:
		return desired
	pro = pro.normalized()
	var d: Vec3d = desired.normalized()
	var cos_a: float = clampf(pro.dot(d), -1.0, 1.0)
	var limit: float = deg_to_rad(MAX_AOA_HIGH_Q)
	if cos_a >= cos(limit):
		return desired
	# Slerp `desired` back toward prograde until it sits on the cone edge.
	var axis: Vec3d = pro.cross(d)
	if axis.length() < 1e-9:
		return pro
	axis = axis.normalized()
	var c: float = cos(limit)
	var s: float = sin(limit)
	# Rodrigues rotation of `pro` by `limit` about `axis`.
	return pro.mul(c).add(axis.cross(pro).mul(s)) \
		.add(axis.mul(axis.dot(pro) * (1.0 - c)))


## The velocity change that would put the vehicle on a circular orbit at its
## current radius: take the horizontal component of the current velocity, scale
## it to the local circular speed, and subtract what it already has. The radial
## part of the result is exactly the radial velocity that needs cancelling.
static func circularise_delta_v(v: Vessel) -> Vec3d:
	var r: Vec3d = v.state.r
	var vv: Vec3d = v.state.v
	var up: Vec3d = CelestialBody.up_at(r)
	var horiz: Vec3d = vv.sub(up.mul(vv.dot(up)))
	if horiz.length() < 1.0:
		# Straight up or straight down: pick east so the burn still makes sense.
		horiz = CelestialBody.east_at(r)
	var v_circ: float = sqrt(CelestialBody.MU / r.length())
	return horiz.normalized().mul(v_circ).sub(vv)


## Rough burn duration for a given delta-v at full throttle, via Tsiolkovsky.
static func _burn_time_for(v: Vessel, dv: float) -> float:
	if not is_finite(dv) or dv <= 0.0:
		return 0.0
	var stage: Dictionary = v.active_stage()
	if stage.is_empty():
		return 0.0
	var m0: float = v.mass()
	var ve: float = stage["isp_vac"] * CelestialBody.G0
	var mdot: float = VesselConfig.mass_flow_max(stage)
	if mdot <= 0.0:
		return 0.0
	var mf: float = m0 * exp(-dv / ve)
	return (m0 - mf) / mdot
