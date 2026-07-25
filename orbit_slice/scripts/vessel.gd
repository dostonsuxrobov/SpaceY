class_name Vessel
extends RefCounted

## The rocket: 6-DOF-lite flight dynamics in a planet-centred inertial frame.
##
## Translation is a full RK4 integration of
##     r'' = -mu r / |r|^3                     (point-mass gravity)
##           - 1/2 rho |v_rel| v_rel Cd A / m  (drag against the co-rotating air)
##           + T(p) * throttle * nose_hat / m  (thrust, pressure-lapsed)
## in double precision.
##
## Rotation is integrated separately with a diagonal inertia tensor and three
## torque sources: engine gimbal + reaction wheels (control), an aerodynamic
## restoring torque that weather-vanes the nose into the airstream, and
## aerodynamic damping. Attitude is flown by a rate-limited PD autopilot
## ("SAS"), which is how a real launch vehicle is steered.
##
## `pos` is the reference point at the base of the *original* stack, not the
## centre of mass: it makes ground contact trivial and the 6 m offset from the
## true CoM is irrelevant at orbital scale.

enum Sas {
	OFF,        ## Direct rate control, no stabilisation.
	SURF,       ## Hold a commanded pitch/heading against the local horizon.
	PROGRADE,   ## Point along the orbital velocity vector.
	HORIZON,    ## Horizontal component of prograde: the circularisation attitude.
	RADIAL,     ## Straight up, away from the body.
	STABILITY,  ## Freeze the current attitude.
}

const MAX_RATE := deg_to_rad(12.0)
## Angular acceleration available from reaction wheels alone, rad/s^2.
const REACTION_ACCEL := 0.20
## Impact speed above which the vessel is destroyed, m/s.
const CRASH_SPEED := 12.0

var body: CelestialBody

# --- State -------------------------------------------------------------------
var pos: Vec3d
var vel: Vec3d
## Vessel orientation. +Y is the nose, +Z is the dorsal reference for roll.
var att := Basis.IDENTITY
## Angular velocity in inertial axes, rad/s.
var ang_vel := Vector3.ZERO
var mission_time := 0.0
var landed := true
var destroyed := false
var destroyed_reason := ""

# --- Configuration -----------------------------------------------------------
var stages: Array[RocketStage] = []
var stage_index := 0
var payload_mass := 750.0
var payload_centroid := 14.9
## Height of each stage's centroid, engine and lowest geometry above `pos`.
var stage_centroid: Array[float] = []
var stage_engine_y: Array[float] = []
var stage_base_y: Array[float] = []
var total_length := 16.15
var body_radius_m := 0.625
var drag_area := PI * 0.625 * 0.625
## Centre of pressure height while the finned booster is attached.
var cop_finned := 3.2

# --- Controls ----------------------------------------------------------------
var throttle := 0.0
var sas := Sas.SURF
var cmd_pitch := deg_to_rad(90.0)
var cmd_heading := deg_to_rad(90.0)
## Manual rate demand in [-1, 1] used when SAS is OFF.
var input_pitch := 0.0
var input_yaw := 0.0
var input_roll := 0.0
var _stability_target := Basis.IDENTITY

# --- Telemetry ---------------------------------------------------------------
var dv_expended := 0.0
var max_q := 0.0
var max_g := 0.0
var max_mach := 0.0
var max_altitude := 0.0
var current_q := 0.0
var current_mach := 0.0
var current_g := 0.0
var current_thrust := 0.0
var angle_of_attack := 0.0

# Per-step cache shared with _accel().
var _thr_eff := 0.0
var _thrust_dir := Vec3d.zero()
var _launch_fixed: Vec3d


func _init(p_body: CelestialBody) -> void:
	body = p_body
	pos = Vec3d.make(0.0, 0.0, body.radius)
	vel = Vec3d.zero()
	_launch_fixed = pos.copy()


## Place the vessel on its pad, at rest relative to the rotating surface.
func set_launch_site(lat: float, lon: float, alt: float) -> void:
	_launch_fixed = body.surface_point(lat, lon, alt)
	mission_time = 0.0
	_pin_to_pad()
	var up := pos.normalized().to_v3()
	var north := _north_at(up)
	att = _basis_from_nose(up, north)
	_stability_target = att
	ang_vel = Vector3.ZERO
	landed = true
	cmd_pitch = deg_to_rad(90.0)
	cmd_heading = deg_to_rad(90.0)


func _pin_to_pad() -> void:
	pos = body.fixed_to_inertial(_launch_fixed, mission_time)
	vel = body.air_velocity(pos)


# =============================================================================
# Mass properties
# =============================================================================

func current_stage() -> RocketStage:
	if stage_index < 0 or stage_index >= stages.size():
		return null
	return stages[stage_index]


func has_engine() -> bool:
	return current_stage() != null


func total_mass() -> float:
	var m := payload_mass
	for i in range(stage_index, stages.size()):
		m += stages[i].mass()
	return m


## Centre-of-mass height above `pos`, metres.
func com_height() -> float:
	var m := payload_mass
	var moment := payload_mass * payload_centroid
	for i in range(stage_index, stages.size()):
		var sm := stages[i].mass()
		m += sm
		moment += sm * stage_centroid[i]
	if m <= 0.0:
		return payload_centroid
	return moment / m


## Height of the lowest remaining geometry above `pos`.
func bottom_offset() -> float:
	if stage_index < stage_base_y.size():
		return stage_base_y[stage_index]
	return payload_centroid - 1.0


## Length of the remaining stack, for the inertia tensor.
func stack_length() -> float:
	return maxf(total_length - bottom_offset(), 1.0)


## Transverse (pitch/yaw) moment of inertia, modelled as a solid cylinder.
func inertia_transverse() -> float:
	var m := total_mass()
	var l := stack_length()
	return m * (3.0 * body_radius_m * body_radius_m + l * l) / 12.0


## Longitudinal (roll) moment of inertia.
func inertia_longitudinal() -> float:
	return 0.5 * total_mass() * body_radius_m * body_radius_m


## Distance from the CoM to the aerodynamic centre of pressure. Positive means
## the CoP is behind the CoM, i.e. the vehicle is passively stable.
func static_margin() -> float:
	var cop: float = cop_finned if stage_index == 0 else bottom_offset() + 0.45 * stack_length()
	return maxf(com_height() - cop, 0.05)


# =============================================================================
# Local frames and derived flight data
# =============================================================================

func up_dir() -> Vector3:
	return pos.normalized().to_v3()


func _north_at(up: Vector3) -> Vector3:
	var east := Vector3.UP.cross(up)
	if east.length() < 1e-6:
		east = Vector3.RIGHT
	east = east.normalized()
	return up.cross(east).normalized()


func east_dir() -> Vector3:
	var up := up_dir()
	var east := Vector3.UP.cross(up)
	if east.length() < 1e-6:
		return Vector3.RIGHT
	return east.normalized()


func north_dir() -> Vector3:
	return _north_at(up_dir())


func nose_dir() -> Vector3:
	return att.y.normalized()


func altitude() -> float:
	return body.altitude_of(pos)


## Height of the lowest point of the vessel above the surface.
func ground_clearance() -> float:
	return altitude() + bottom_offset()


## Velocity relative to the co-rotating atmosphere: the "surface velocity".
func surface_velocity() -> Vec3d:
	return vel.sub(body.air_velocity(pos))


func surface_speed() -> float:
	return surface_velocity().length()


func orbital_speed() -> float:
	return vel.length()


func vertical_speed() -> float:
	return vel.dot(pos.normalized())


func horizontal_speed() -> float:
	var sv := surface_velocity()
	return sv.reject_from_unit(pos.normalized()).length()


func dynamic_pressure() -> float:
	var alt := altitude()
	if alt >= body.atmo_height:
		return 0.0
	var sp := surface_speed()
	return 0.5 * body.density(alt) * sp * sp


func get_orbit() -> Orbit:
	return Orbit.from_state(pos, vel, body.mu)


## Pitch of the nose above the local horizon, radians.
func pitch() -> float:
	return asin(clampf(nose_dir().dot(up_dir()), -1.0, 1.0))


## Compass heading of the nose, radians, 0 = north, PI/2 = east.
func heading() -> float:
	var n := nose_dir()
	return fposmod(atan2(n.dot(east_dir()), n.dot(north_dir())), TAU)


## Roll about the nose relative to the local vertical, radians.
func roll() -> float:
	var up := up_dir()
	var a := att.x.dot(up)
	var b := att.z.dot(up)
	if absf(a) < 1e-5 and absf(b) < 1e-5:
		return 0.0
	return atan2(a, b)


func thrust_now() -> float:
	var st := current_stage()
	if st == null or st.is_empty():
		return 0.0
	return st.thrust_at(body.pressure_ratio(altitude())) * throttle


func thrust_max_now() -> float:
	var st := current_stage()
	if st == null or st.is_empty():
		return 0.0
	return st.thrust_at(body.pressure_ratio(altitude()))


func twr() -> float:
	var m := total_mass()
	var r := pos.length()
	var g := body.mu / (r * r)
	if m <= 0.0 or g <= 0.0:
		return 0.0
	return thrust_max_now() / (m * g)


## Ideal delta-v left in all remaining stages, accounting for jettisoned mass.
func remaining_delta_v() -> float:
	var m := total_mass()
	var total := 0.0
	for i in range(stage_index, stages.size()):
		var st := stages[i]
		var m1 := m - st.fuel
		if st.fuel > 0.0 and m1 > 0.0:
			total += st.isp_vac * CelestialBody.G0 * log(m / m1)
		m = m1 - st.dry_mass
	return total


## Delta-v of one stage as flown in sequence, for the HUD stage list.
func stage_delta_v(index: int) -> float:
	if index < stage_index or index >= stages.size():
		return 0.0
	var m := total_mass()
	for i in range(stage_index, index):
		m -= stages[i].mass()
	var st := stages[index]
	var m1 := m - st.fuel
	if st.fuel <= 0.0 or m1 <= 0.0:
		return 0.0
	return st.isp_vac * CelestialBody.G0 * log(m / m1)


func can_stage() -> bool:
	return stage_index < stages.size()


## Jettison the active stage. Returns the stage that was dropped, or null.
func do_stage() -> RocketStage:
	if stage_index >= stages.size():
		return null
	var dropped := stages[stage_index]
	stage_index += 1
	throttle = 0.0
	return dropped


# =============================================================================
# Aerodynamics
# =============================================================================

## Drag coefficient of a slender finned rocket with a nose cone: flat
## subsonically, a transonic rise peaking near Mach 1.15, then falling off.
static func drag_coefficient(mach: float) -> float:
	if mach < 0.8:
		return 0.30
	if mach < 1.15:
		return lerpf(0.30, 0.62, (mach - 0.8) / 0.35)
	if mach < 2.5:
		return lerpf(0.62, 0.32, (mach - 1.15) / 1.35)
	if mach < 5.0:
		return lerpf(0.32, 0.24, (mach - 2.5) / 2.5)
	return 0.24


# =============================================================================
# Integration
# =============================================================================

## Total specific force at a trial state. Called four times per RK4 step, so
## thrust, drag and gravity are all evaluated consistently within the step.
func _accel(p: Vec3d, v: Vec3d, m: float) -> Vec3d:
	var alt := body.altitude_of(p)
	var a := body.gravity(p)

	if alt < body.atmo_height:
		var v_rel := v.sub(body.air_velocity(p))
		var sp := v_rel.length()
		if sp > 0.01:
			var rho := body.density(alt)
			var cd := drag_coefficient(sp / body.speed_of_sound(alt))
			var drag := 0.5 * rho * sp * sp * cd * drag_area
			a = a.add_mul(v_rel.normalized(), -drag / m)

	if _thr_eff > 0.0:
		var st := current_stage()
		if st != null:
			var t := st.thrust_at(body.pressure_ratio(alt)) * _thr_eff
			a = a.add_mul(_thrust_dir, t / m)

	return a


func step(dt: float) -> void:
	if destroyed or dt <= 0.0:
		return

	mission_time += dt
	var m := total_mass()

	# --- Effective throttle, clipped so a step can never burn phantom fuel ---
	var st := current_stage()
	var thr := throttle
	if st == null or st.is_empty():
		thr = 0.0
	var mdot := 0.0
	if st != null and thr > 0.0:
		mdot = st.mass_flow_max() * thr
		if mdot * dt > st.fuel:
			# Scale the step's average throttle to burn exactly what is left.
			thr *= st.fuel / (mdot * dt)
			mdot = st.mass_flow_max() * thr
	_thr_eff = thr
	_thrust_dir = Vec3d.from_v3(att.y.normalized())

	_integrate_attitude(dt)
	# Re-read the nose after rotating, so thrust points where we now aim.
	_thrust_dir = Vec3d.from_v3(att.y.normalized())

	# --- Held down on the pad until thrust beats weight -----------------------
	if landed:
		var r0 := pos.length()
		var weight_acc := body.mu / (r0 * r0)
		var up0 := pos.normalized()
		var thrust_acc := 0.0
		if st != null and thr > 0.0:
			thrust_acc = st.thrust_at(body.pressure_ratio(altitude())) * thr / m * _thrust_dir.dot(up0)
		if thrust_acc <= weight_acc:
			_pin_to_pad()
			ang_vel = Vector3.ZERO
			var held_thrust := 0.0
			if st != null and mdot > 0.0:
				held_thrust = st.thrust_at(body.pressure_ratio(altitude())) * thr
				st.consume(mdot * dt)
			_update_telemetry(m, held_thrust)
			return
		landed = false

	# --- RK4 on (position, velocity) ----------------------------------------
	var a1 := _accel(pos, vel, m)
	var p2 := pos.add_mul(vel, dt * 0.5)
	var v2 := vel.add_mul(a1, dt * 0.5)
	var a2 := _accel(p2, v2, m)
	var p3 := pos.add_mul(v2, dt * 0.5)
	var v3 := vel.add_mul(a2, dt * 0.5)
	var a3 := _accel(p3, v3, m)
	var p4 := pos.add_mul(v3, dt)
	var v4 := vel.add_mul(a3, dt)
	var a4 := _accel(p4, v4, m)

	var k := dt / 6.0
	pos = pos.add(vel.add(v2.mul(2.0)).add(v3.mul(2.0)).add(v4).mul(k))
	vel = vel.add(a1.add(a2.mul(2.0)).add(a3.mul(2.0)).add(a4).mul(k))

	# --- Propellant and delta-v bookkeeping ---------------------------------
	var thrust_mag := 0.0
	if st != null and mdot > 0.0:
		st.consume(mdot * dt)
		thrust_mag = st.thrust_at(body.pressure_ratio(altitude())) * thr
		dv_expended += thrust_mag / m * dt

	_update_telemetry(m, thrust_mag)
	_check_ground()


func _update_telemetry(m: float, thrust_mag: float) -> void:
	var alt := altitude()
	current_thrust = thrust_mag
	current_q = dynamic_pressure()
	max_q = maxf(max_q, current_q)
	max_altitude = maxf(max_altitude, alt)
	if alt < body.atmo_height:
		current_mach = surface_speed() / body.speed_of_sound(alt)
		max_mach = maxf(max_mach, current_mach)
	else:
		current_mach = 0.0

	# Sensed acceleration: everything except gravity, expressed in g.
	var sensed := thrust_mag
	if alt < body.atmo_height:
		var sp := surface_speed()
		var cd: float = drag_coefficient(maxf(current_mach, 0.0)) if current_mach > 0.0 else 0.30
		sensed += 0.5 * body.density(alt) * sp * sp * cd * drag_area
	current_g = sensed / (m * CelestialBody.G0)
	max_g = maxf(max_g, current_g)

	var sv := surface_velocity()
	if sv.length() > 1.0:
		angle_of_attack = acos(clampf(_thrust_dir.dot(sv.normalized()), -1.0, 1.0))
	else:
		angle_of_attack = 0.0


func _check_ground() -> void:
	if ground_clearance() > 0.0:
		return
	var impact := surface_speed()
	if impact > CRASH_SPEED:
		destroyed = true
		destroyed_reason = "Impact at %.0f m/s" % impact
		return
	# Soft touchdown: sit down on the surface at the current lat/lon.
	landed = true
	var lat_lon := body.lat_lon_of(pos, mission_time)
	_launch_fixed = body.surface_point(lat_lon.y, lat_lon.x, -bottom_offset())
	_pin_to_pad()
	ang_vel = Vector3.ZERO


# =============================================================================
# Attitude
# =============================================================================

## Build an orthonormal basis with the nose along `nose` and the dorsal (+Z)
## side as close to `ref` as possible. Right-handed, so x == y cross z.
static func _basis_from_nose(nose: Vector3, ref: Vector3) -> Basis:
	var y := nose.normalized()
	var z := ref - y * y.dot(ref)
	if z.length() < 1e-5:
		# `ref` is parallel to the nose; any perpendicular will do.
		z = y.cross(Vector3.RIGHT)
		if z.length() < 1e-5:
			z = y.cross(Vector3.FORWARD)
	z = z.normalized()
	var x := y.cross(z).normalized()
	return Basis(x, y, z)


## Direction commanded by the current SAS mode, or ZERO for none.
func target_nose() -> Vector3:
	var up := up_dir()
	match sas:
		Sas.SURF:
			var n := north_dir()
			var e := east_dir()
			var horiz := n * cos(cmd_heading) + e * sin(cmd_heading)
			return (up * sin(cmd_pitch) + horiz * cos(cmd_pitch)).normalized()
		Sas.PROGRADE:
			if vel.length() > 1.0:
				return vel.normalized().to_v3()
			return up
		Sas.HORIZON:
			var h := vel.reject_from_unit(pos.normalized())
			if h.length() > 1.0:
				return h.normalized().to_v3()
			return east_dir()
		Sas.RADIAL:
			return up
		Sas.STABILITY:
			return _stability_target.y
		_:
			return Vector3.ZERO


func target_basis() -> Basis:
	if sas == Sas.STABILITY:
		return _stability_target
	var nose := target_nose()
	if nose.length() < 0.5:
		return att
	return _basis_from_nose(nose, up_dir())


func engage_stability() -> void:
	_stability_target = att
	sas = Sas.STABILITY


## Guidance + aerodynamics -> torque, then integrate rotation.
func _integrate_attitude(dt: float) -> void:
	var i_trans := inertia_transverse()
	var i_long := inertia_longitudinal()
	var basis_t := att.transposed()
	var w_local := basis_t * ang_vel

	# --- Available control torque -------------------------------------------
	var st := current_stage()
	var gimbal_torque := 0.0
	if st != null and _thr_eff > 0.0:
		var arm := absf(com_height() - stage_engine_y[stage_index])
		gimbal_torque = st.thrust_at(body.pressure_ratio(altitude())) * _thr_eff \
			* sin(deg_to_rad(st.gimbal_deg)) * arm
	var tau_pitch_max := REACTION_ACCEL * i_trans + gimbal_torque
	var tau_roll_max := REACTION_ACCEL * i_long + gimbal_torque * 0.15

	var tau_local := Vector3.ZERO
	if sas == Sas.OFF:
		# Direct rate demand: torque straight from the stick.
		tau_local = Vector3(input_pitch * tau_pitch_max, input_roll * tau_roll_max, input_yaw * tau_pitch_max)
	else:
		# Rate-limited PD: omega_cmd from attitude error, torque from rate error.
		var rel := basis_t * target_basis()
		var q := rel.get_rotation_quaternion().normalized()
		if q.w < 0.0:
			q = Quaternion(-q.x, -q.y, -q.z, -q.w)
		var angle := 2.0 * acos(clampf(q.w, -1.0, 1.0))
		var err := Vector3.ZERO
		var sin_half := sqrt(maxf(1.0 - q.w * q.w, 0.0))
		if sin_half > 1e-6:
			err = Vector3(q.x, q.y, q.z) / sin_half * angle
		var w_cmd := err * 0.7
		if w_cmd.length() > MAX_RATE:
			w_cmd = w_cmd.normalized() * MAX_RATE
		var alpha := (w_cmd - w_local) * 2.2
		tau_local = Vector3(
			clampf(alpha.x * i_trans, -tau_pitch_max, tau_pitch_max),
			clampf(alpha.y * i_long, -tau_roll_max, tau_roll_max),
			clampf(alpha.z * i_trans, -tau_pitch_max, tau_pitch_max)
		)

	# --- Aerodynamic restoring torque and damping ---------------------------
	# tau = q * A * static_margin * (nose x v_hat): magnitude scales with
	# sin(alpha) and the axis rotates the nose toward the airstream.
	var alt := altitude()
	if alt < body.atmo_height:
		var sv := surface_velocity()
		var sp := sv.length()
		if sp > 5.0:
			var q_dyn := 0.5 * body.density(alt) * sp * sp
			var v_hat := sv.normalized().to_v3()
			var nose := att.y.normalized()
			var aero_axis := nose.cross(v_hat)
			var aero := aero_axis * (q_dyn * drag_area * static_margin())
			var damp := ang_vel * (-q_dyn * drag_area * static_margin() * stack_length() / maxf(sp, 40.0))
			tau_local += basis_t * (aero + damp)

	# --- Integrate rotation --------------------------------------------------
	var alpha_local := Vector3(tau_local.x / i_trans, tau_local.y / i_long, tau_local.z / i_trans)
	w_local += alpha_local * dt
	ang_vel = att * w_local

	var w_mag := ang_vel.length()
	if w_mag > 1e-9:
		att = Basis(Quaternion(ang_vel / w_mag, w_mag * dt)) * att
		att = att.orthonormalized()
