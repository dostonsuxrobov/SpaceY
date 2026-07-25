class_name Vessel
extends RefCounted

## Full six-degree-of-freedom rocket: translation + attitude, integrated with
## RK4 in double precision in the planet-centred inertial frame.
##
## Forces modelled
##   gravity      point mass, a = -mu*r/|r|^3
##   thrust       constant mass flow, thrust varies with ambient pressure via
##                Isp(p); gimballed about body X and Z
##   aerodynamics axial drag Cd(Mach) + normal force CN(alpha), both applied at
##                the centre of pressure, which sits AFT of the centre of mass
##                so the vehicle weathercocks into the relative wind
##   damping      aerodynamic pitch/yaw damping proportional to body rate
##   control      engine gimbal + reaction wheel
##
## Attitude is a unit quaternion (w,x,y,z) mapping body -> world, advanced with
## qdot = 0.5 * q (x) omega_body, and the body rates follow Euler's equations
## for a diagonal inertia tensor.
##
## Body frame: +Y is the nose. On the pad the vehicle is oriented +X north,
## +Y up, +Z east, so a positive pitch command tips the nose eastward -- the
## direction you want for a prograde gravity turn.

# ---------------------------------------------------------------------------
class State:
	extends RefCounted
	var r: Vec3d
	var v: Vec3d
	var qw: float = 1.0
	var qx: float = 0.0
	var qy: float = 0.0
	var qz: float = 0.0
	var w: Vec3d          ## angular velocity, BODY frame, rad/s
	var fuel: float = 0.0

	func _init() -> void:
		r = Vec3d.zero()
		v = Vec3d.zero()
		w = Vec3d.zero()

	func clone() -> State:
		var s := State.new()
		s.r = r.copy(); s.v = v.copy(); s.w = w.copy()
		s.qw = qw; s.qx = qx; s.qy = qy; s.qz = qz
		s.fuel = fuel
		return s

	## s + k*h, used to build the RK4 stages.
	func plus(d: Dictionary, h: float) -> State:
		var s := State.new()
		s.r = r.add((d["dr"] as Vec3d).mul(h))
		s.v = v.add((d["dv"] as Vec3d).mul(h))
		s.w = w.add((d["dw"] as Vec3d).mul(h))
		s.qw = qw + d["dqw"] * h
		s.qx = qx + d["dqx"] * h
		s.qy = qy + d["dqy"] * h
		s.qz = qz + d["dqz"] * h
		s.fuel = maxf(fuel + d["dfuel"] * h, 0.0)
		s.normalize_quat()
		return s

	func normalize_quat() -> void:
		var n: float = sqrt(qw * qw + qx * qx + qy * qy + qz * qz)
		if n < 1e-12:
			qw = 1.0; qx = 0.0; qy = 0.0; qz = 0.0
			return
		qw /= n; qx /= n; qy /= n; qz /= n

	func body_axis(which: int) -> Vec3d:
		var b := Vec3d.c(1.0 if which == 0 else 0.0,
						 1.0 if which == 1 else 0.0,
						 1.0 if which == 2 else 0.0)
		return b.rotated_by_quat(qw, qx, qy, qz)

	func nose() -> Vec3d:
		return body_axis(1)


# ---------------------------------------------------------------------------
enum Status { PRELAUNCH, FLYING, ORBIT, CRASHED, LANDED }

var state: State
var stage_index: int = 0
var throttle: float = 0.0
var engine_enabled: bool = true
var clamped: bool = true              ## held on the pad until release
var status: int = Status.PRELAUNCH
var mission_time: float = 0.0

## Control command, body frame, each in [-1,1]:
##   x -> torque about body X (pitch)
##   y -> torque about body Y (roll)
##   z -> torque about body Z (yaw)
var ctl: Vec3d = Vec3d.zero()

## Launch site.
var site_lat: float = 0.0
var site_lon: float = 0.0

## Telemetry captured on the last derivative evaluation (for the HUD).
var tel: Dictionary = {
	"thrust": 0.0, "drag": 0.0, "normal_force": 0.0, "q_dyn": 0.0,
	"mach": 0.0, "aoa": 0.0, "density": 0.0, "pressure": 0.0,
	"g_force": 0.0, "isp": 0.0, "mass": 0.0, "com_y": 0.0,
	"twr": 0.0, "accel": 0.0,
}
var max_q: float = 0.0
var max_g: float = 0.0
var stages_used: int = 0


func _init(lat: float = 0.0, lon: float = 0.0) -> void:
	site_lat = lat
	site_lon = lon
	state = State.new()
	_place_on_pad(0.0)
	state.fuel = VesselConfig.stages()[0]["fuel_max"]


# ---------------------------------------------------------------------------
# Pad placement
# ---------------------------------------------------------------------------
## Position on the rotating surface at mission time t, with the nose radially up
## and the body's +Z axis pointing east.
func _place_on_pad(t: float) -> void:
	var lon: float = site_lon + TAU / CelestialBody.SIDEREAL_PERIOD * t
	var cl: float = cos(site_lat)
	# Sit the vehicle so its base (body origin) is on the surface.
	var rad: float = CelestialBody.RADIUS + 1.6
	state.r = Vec3d.c(rad * cl * cos(lon), rad * sin(site_lat), -rad * cl * sin(lon))
	state.v = CelestialBody.omega().cross(state.r)
	state.w = Vec3d.zero()

	var up: Vec3d = CelestialBody.up_at(state.r)
	var east: Vec3d = CelestialBody.east_at(state.r)
	var north: Vec3d = CelestialBody.north_at(state.r)
	var q: Array = quat_from_basis(north, up, east)
	state.qw = q[0]; state.qx = q[1]; state.qy = q[2]; state.qz = q[3]


## Quaternion (w,x,y,z) from the world-space images of the body X, Y and Z axes.
static func quat_from_basis(bx: Vec3d, by: Vec3d, bz: Vec3d) -> Array:
	var m00 := bx.x; var m10 := bx.y; var m20 := bx.z
	var m01 := by.x; var m11 := by.y; var m21 := by.z
	var m02 := bz.x; var m12 := bz.y; var m22 := bz.z
	var tr: float = m00 + m11 + m22
	var w: float; var x: float; var y: float; var z: float
	if tr > 0.0:
		var s: float = sqrt(tr + 1.0) * 2.0
		w = 0.25 * s
		x = (m21 - m12) / s
		y = (m02 - m20) / s
		z = (m10 - m01) / s
	elif m00 > m11 and m00 > m22:
		var s2: float = sqrt(1.0 + m00 - m11 - m22) * 2.0
		w = (m21 - m12) / s2
		x = 0.25 * s2
		y = (m01 + m10) / s2
		z = (m02 + m20) / s2
	elif m11 > m22:
		var s3: float = sqrt(1.0 + m11 - m00 - m22) * 2.0
		w = (m02 - m20) / s3
		x = (m01 + m10) / s3
		y = 0.25 * s3
		z = (m12 + m21) / s3
	else:
		var s4: float = sqrt(1.0 + m22 - m00 - m11) * 2.0
		w = (m10 - m01) / s4
		x = (m02 + m20) / s4
		y = (m12 + m21) / s4
		z = 0.25 * s4
	var n: float = sqrt(w * w + x * x + y * y + z * z)
	return [w / n, x / n, y / n, z / n]


# ---------------------------------------------------------------------------
# Queries
# ---------------------------------------------------------------------------
func active_stage() -> Dictionary:
	var st: Array = VesselConfig.stages()
	if stage_index < 0 or stage_index >= st.size():
		return {}
	return st[stage_index]


func has_stage() -> bool:
	return stage_index < VesselConfig.stages().size()


func altitude() -> float:
	return state.r.length() - CelestialBody.RADIUS


func mass() -> float:
	return VesselConfig.total_mass(stage_index, state.fuel) if has_stage() \
		else VesselConfig.PAYLOAD_MASS


## Velocity relative to the co-rotating atmosphere -- the "surface" velocity the
## HUD shows, and the one drag actually acts on.
func surface_velocity() -> Vec3d:
	return state.v.sub(CelestialBody.omega().cross(state.r))


func orbital_speed() -> float:
	return state.v.length()


func vertical_speed() -> float:
	return state.v.dot(CelestialBody.up_at(state.r))


func orbit() -> Orbit.Elements:
	return Orbit.from_state(state.r, state.v)


func fuel_fraction() -> float:
	var s: Dictionary = active_stage()
	if s.is_empty() or s["fuel_max"] <= 0.0:
		return 0.0
	return clampf(state.fuel / s["fuel_max"], 0.0, 1.0)


# ---------------------------------------------------------------------------
# Derivative
# ---------------------------------------------------------------------------
func _derivative(s: State, record: bool) -> Dictionary:
	var stage: Dictionary = active_stage()
	var mp: Dictionary = VesselConfig.mass_properties(stage_index, s.fuel) if has_stage() \
		else {"mass": VesselConfig.PAYLOAD_MASS, "com_y": VesselConfig.PAYLOAD_Y,
			  "i_axial": 300.0, "i_transverse": 400.0}
	var m: float = mp["mass"]
	var com_y: float = mp["com_y"]
	var ixx: float = mp["i_transverse"]
	var iyy: float = mp["i_axial"]

	var alt: float = s.r.length() - CelestialBody.RADIUS
	var tp: Array = CelestialBody.temperature_pressure(alt)
	var p_amb: float = tp[1]
	var p_ratio: float = clampf(p_amb / CelestialBody.SEA_LEVEL_PRESSURE, 0.0, 1.0)
	var rho: float = CelestialBody.density(alt)

	# ---- gravity -----------------------------------------------------------
	var force_w: Vec3d = CelestialBody.gravity_at(s.r).mul(m)
	var torque_b: Vec3d = Vec3d.zero()
	var nongrav_w: Vec3d = Vec3d.zero()     ## for the g-meter

	# ---- thrust ------------------------------------------------------------
	var mdot: float = 0.0
	var thrust_n: float = 0.0
	var isp: float = 0.0
	if not stage.is_empty() and engine_enabled and throttle > 1e-4 and s.fuel > 1e-6:
		mdot = VesselConfig.mass_flow_max(stage) * clampf(throttle, 0.0, 1.0)
		isp = VesselConfig.isp_at(stage, p_ratio)
		thrust_n = mdot * CelestialBody.G0 * isp

		var gmax: float = deg_to_rad(stage["gimbal_deg"])
		var a_g: float = -clampf(ctl.x, -1.0, 1.0) * gmax    ## pitch, about body X
		var b_g: float = -clampf(ctl.z, -1.0, 1.0) * gmax    ## yaw,   about body Z
		var dir_b := Vec3d.c(-cos(a_g) * sin(b_g), cos(a_g) * cos(b_g), sin(a_g))
		var f_b: Vec3d = dir_b.mul(thrust_n)
		nongrav_w = nongrav_w.add(f_b.rotated_by_quat(s.qw, s.qx, s.qy, s.qz))
		var arm := Vec3d.c(0.0, stage["y_thrust"] - com_y, 0.0)
		torque_b = torque_b.add(arm.cross(f_b))

	# ---- aerodynamics ------------------------------------------------------
	var q_dyn: float = 0.0
	var mach: float = 0.0
	var aoa: float = 0.0
	var drag_n: float = 0.0
	var normal_n: float = 0.0
	if rho > 1e-12 and not stage.is_empty():
		var v_rel: Vec3d = s.v.sub(CelestialBody.omega().cross(s.r))
		var speed: float = v_rel.length()
		if speed > 0.05:
			q_dyn = 0.5 * rho * speed * speed
			mach = speed / maxf(CelestialBody.speed_of_sound(alt), 1e-6)
			var area: float = stage["ref_area"]

			var vb: Vec3d = v_rel.rotated_by_quat_inv(s.qw, s.qx, s.qy, s.qz)
			var vhat: Vec3d = vb.mul(1.0 / speed)
			var ca: float = clampf(vhat.y, -1.0, 1.0)
			aoa = acos(ca)

			# Axial force opposes the along-axis component of the relative wind.
			var f_axial: float = -q_dyn * area * VesselConfig.cd_axial(mach) * signf(ca)
			var f_b2 := Vec3d.c(0.0, f_axial, 0.0)
			drag_n = absf(f_axial)

			# Normal force pushes the body downwind laterally; because it acts at
			# the centre of pressure (aft of the CoM) the resulting moment turns
			# the nose back into the wind.
			var lat := Vec3d.c(vhat.x, 0.0, vhat.z)
			var latl: float = lat.length()
			if latl > 1e-9:
				var nhat: Vec3d = lat.mul(1.0 / latl)
				var sa: float = sin(aoa)
				var cn: float = stage["cn_alpha"] * sa * cos(aoa) \
					+ VesselConfig.CD_CROSSFLOW * sa * absf(sa)
				normal_n = q_dyn * area * cn
				f_b2 = f_b2.add(nhat.mul(-normal_n))

			nongrav_w = nongrav_w.add(f_b2.rotated_by_quat(s.qw, s.qx, s.qy, s.qz))
			var arm_a := Vec3d.c(0.0, stage["ref_length"] * 0.0 + stage["cop_y"] - com_y, 0.0)
			torque_b = torque_b.add(arm_a.cross(f_b2))

			# Aerodynamic pitch/yaw damping: resists body rate perpendicular to
			# the axis. Without it a stiff finned vehicle would ring forever.
			var lref: float = stage["ref_length"]
			var kd: float = VesselConfig.PITCH_DAMPING * q_dyn * area * lref * lref / speed
			torque_b = torque_b.add(Vec3d.c(-kd * s.w.x, 0.0, -kd * s.w.z))

	# ---- reaction wheel ----------------------------------------------------
	if not stage.is_empty():
		var sas: float = stage["sas_torque"]
		torque_b = torque_b.add(Vec3d.c(
			clampf(ctl.x, -1.0, 1.0) * sas,
			clampf(ctl.y, -1.0, 1.0) * sas,
			clampf(ctl.z, -1.0, 1.0) * sas))

	force_w = force_w.add(nongrav_w)

	# ---- translational acceleration ---------------------------------------
	var acc: Vec3d = force_w.mul(1.0 / m)

	# ---- Euler's equations (diagonal inertia, axisymmetric: Izz == Ixx) ----
	var wx := s.w.x; var wy := s.w.y; var wz := s.w.z
	var dwx: float = (torque_b.x - (ixx - iyy) * wy * wz) / ixx
	var dwy: float = torque_b.y / iyy
	var dwz: float = (torque_b.z - (iyy - ixx) * wx * wy) / ixx

	# ---- quaternion kinematics --------------------------------------------
	var dqw: float = -0.5 * (s.qx * wx + s.qy * wy + s.qz * wz)
	var dqx: float =  0.5 * (s.qw * wx + s.qy * wz - s.qz * wy)
	var dqy: float =  0.5 * (s.qw * wy + s.qz * wx - s.qx * wz)
	var dqz: float =  0.5 * (s.qw * wz + s.qx * wy - s.qy * wx)

	if record:
		var g_n: float = nongrav_w.length() / (m * CelestialBody.G0)
		tel["thrust"] = thrust_n
		tel["drag"] = drag_n
		tel["normal_force"] = normal_n
		tel["q_dyn"] = q_dyn
		tel["mach"] = mach
		tel["aoa"] = rad_to_deg(aoa)
		tel["density"] = rho
		tel["pressure"] = p_amb
		tel["isp"] = isp
		tel["mass"] = m
		tel["com_y"] = com_y
		tel["g_force"] = g_n
		tel["accel"] = acc.length()
		var weight: float = m * CelestialBody.surface_gravity()
		tel["twr"] = thrust_n / weight if weight > 0.0 else 0.0
		max_q = maxf(max_q, q_dyn)
		max_g = maxf(max_g, g_n)

	return {
		"dr": s.v.copy(),
		"dv": acc,
		"dqw": dqw, "dqx": dqx, "dqy": dqy, "dqz": dqz,
		"dw": Vec3d.c(dwx, dwy, dwz),
		"dfuel": -mdot,
	}


# ---------------------------------------------------------------------------
# Integration
# ---------------------------------------------------------------------------
## One RK4 step. Controls are held constant across the step (a zero-order hold),
## which is what a real flight computer does between guidance updates.
func step(dt: float) -> void:
	if status == Status.CRASHED:
		return
	mission_time += dt

	if clamped:
		_place_on_pad(mission_time)
		# Still evaluate forces so the HUD shows thrust/TWR before release.
		_derivative(state, true)
		if state.fuel > 0.0 and throttle > 1e-4 and engine_enabled:
			state.fuel = maxf(state.fuel - VesselConfig.mass_flow_max(active_stage())
							  * throttle * dt, 0.0)
		return

	var k1: Dictionary = _derivative(state, true)
	var k2: Dictionary = _derivative(state.plus(k1, dt * 0.5), false)
	var k3: Dictionary = _derivative(state.plus(k2, dt * 0.5), false)
	var k4: Dictionary = _derivative(state.plus(k3, dt), false)

	var s := State.new()
	s.r = state.r.add(_w4(k1["dr"], k2["dr"], k3["dr"], k4["dr"]).mul(dt))
	s.v = state.v.add(_w4(k1["dv"], k2["dv"], k3["dv"], k4["dv"]).mul(dt))
	s.w = state.w.add(_w4(k1["dw"], k2["dw"], k3["dw"], k4["dw"]).mul(dt))
	s.qw = state.qw + dt / 6.0 * (k1["dqw"] + 2.0 * k2["dqw"] + 2.0 * k3["dqw"] + k4["dqw"])
	s.qx = state.qx + dt / 6.0 * (k1["dqx"] + 2.0 * k2["dqx"] + 2.0 * k3["dqx"] + k4["dqx"])
	s.qy = state.qy + dt / 6.0 * (k1["dqy"] + 2.0 * k2["dqy"] + 2.0 * k3["dqy"] + k4["dqy"])
	s.qz = state.qz + dt / 6.0 * (k1["dqz"] + 2.0 * k2["dqz"] + 2.0 * k3["dqz"] + k4["dqz"])
	s.fuel = maxf(state.fuel + dt / 6.0 * (k1["dfuel"] + 2.0 * k2["dfuel"]
										   + 2.0 * k3["dfuel"] + k4["dfuel"]), 0.0)
	s.normalize_quat()
	state = s

	_post_step()


static func _w4(a: Vec3d, b: Vec3d, c: Vec3d, d: Vec3d) -> Vec3d:
	return a.add(b.mul(2.0)).add(c.mul(2.0)).add(d).mul(1.0 / 6.0)


## Advance on rails using the exact Kepler solution. Only valid with the engine
## off and outside the atmosphere, where gravity is the sole force -- there it
## is both faster and more accurate than integrating.
func warp(dt: float) -> bool:
	if not can_warp():
		return false
	var res: Array = Orbit.propagate(state.r, state.v, dt)
	state.r = res[0]
	state.v = res[1]
	mission_time += dt
	_post_step()
	return true


func can_warp() -> bool:
	return not clamped and status != Status.CRASHED \
		and altitude() > CelestialBody.ATMO_TOP and throttle <= 1e-4


func _post_step() -> void:
	if altitude() <= 0.0:
		var vs: float = vertical_speed()
		var speed: float = surface_velocity().length()
		if speed > 12.0:
			status = Status.CRASHED
		else:
			status = Status.LANDED
		return
	if status == Status.PRELAUNCH:
		status = Status.FLYING
	var el: Orbit.Elements = orbit()
	if el.closed and el.periapsis > CelestialBody.ATMO_TOP:
		status = Status.ORBIT
	elif status == Status.ORBIT:
		status = Status.FLYING


# ---------------------------------------------------------------------------
# Actions
# ---------------------------------------------------------------------------
func release_clamp() -> void:
	if clamped:
		clamped = false
		status = Status.FLYING


## Drop the spent stage and light the next one.
func separate() -> bool:
	if stage_index >= VesselConfig.stages().size() - 1:
		return false
	stage_index += 1
	stages_used += 1
	state.fuel = VesselConfig.stages()[stage_index]["fuel_max"]
	return true


func out_of_fuel() -> bool:
	return state.fuel <= 1e-6
