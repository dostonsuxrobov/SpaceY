extends Node3D

## SpaceY -- entry point. Owns the flight model, both views, the HUD and audio,
## and drives the whole thing from _physics_process.
##
## The simulation is stepped at a fixed 120 Hz internally regardless of the
## display rate, so the trajectory a player flies is reproducible and does not
## depend on their frame rate.

const MAX_SUB_DT: float = 1.0 / 120.0
const WARP_RATES: Array = [1, 2, 5, 10, 50, 100, 1000, 10000]
const WARP_ATMO_MAX_INDEX: int = 3          ## no on-rails warp inside the air

const LAUNCH_LAT: float = 0.0               ## equator: banks the full 174.9 m/s
const LAUNCH_LON: float = 0.0

var vessel: Vessel
var autopilot: Autopilot
var flight: FlightView
var map: MapView
var hud: HUD
var audio: AudioDirector

var sas_on: bool = true
var sas_mode: int = Autopilot.Mode.STABILITY
var autopilot_on: bool = false
var map_mode: bool = false
var warp_index: int = 0
var paused: bool = false

var _sas_target: Vec3d = null
var _dragging: bool = false
var _reached_orbit: bool = false
var _msg_timer: float = 0.0


func _ready() -> void:
	_new_flight()
	# Nodes must be inside the tree before build(): these reach for the
	# viewport and start audio playback.
	hud = HUD.new()
	add_child(hud)
	hud.build()
	audio = AudioDirector.new()
	add_child(audio)
	audio.build()
	hud.vessel = vessel
	hud.autopilot = autopilot
	hud.message = "SHIFT to throttle up    SPACE to launch    H for help"
	hud.message_color = HUD.TEXT
	_msg_timer = 7.0


func _new_flight() -> void:
	vessel = Vessel.new(LAUNCH_LAT, LAUNCH_LON)
	autopilot = Autopilot.new()
	_reached_orbit = false
	warp_index = 0
	autopilot_on = false
	sas_on = true
	sas_mode = Autopilot.Mode.STABILITY

	if flight == null:
		flight = FlightView.new()
		add_child(flight)
		flight.build(LAUNCH_LAT, LAUNCH_LON)
	if map == null:
		map = MapView.new()
		add_child(map)
		map.build()
		map.visible = false
		map.camera.current = false
	if hud:
		hud.vessel = vessel
		hud.autopilot = autopilot
	_set_map(false)


# ---------------------------------------------------------------------------
# Simulation
# ---------------------------------------------------------------------------
func _physics_process(dt: float) -> void:
	if paused:
		return

	_apply_manual_throttle(dt)
	_update_guidance(dt)

	var rate: int = WARP_RATES[warp_index]
	var total: float = dt * float(rate)
	var on_rails: bool = rate > 1 and vessel.can_warp()

	if on_rails:
		# Exact Kepler advance; hold attitude, since there are no torques.
		vessel.state.w = Vec3d.zero()
		vessel.warp(total)
	else:
		var n: int = clampi(int(ceil(total / MAX_SUB_DT)), 1, 400)
		var h: float = total / float(n)
		for _i in range(n):
			vessel.step(h)
			if vessel.status == Vessel.Status.CRASHED:
				break

	_check_events()

	flight.update(vessel, dt)
	if map_mode:
		map.update(vessel)
	audio.update_engine(vessel, dt)
	_update_hud(dt, rate, on_rails)


func _apply_manual_throttle(dt: float) -> void:
	if autopilot_on:
		return
	if Input.is_action_pressed("throttle_up"):
		vessel.throttle = clampf(vessel.throttle + dt * 0.65, 0.0, 1.0)
	if Input.is_action_pressed("throttle_down"):
		vessel.throttle = clampf(vessel.throttle - dt * 0.65, 0.0, 1.0)


func _update_guidance(dt: float) -> void:
	if autopilot_on:
		_sas_target = autopilot.update(vessel, dt)
		return

	var manual := Vec3d.c(
		Input.get_axis("pitch_up", "pitch_down"),
		Input.get_axis("roll_left", "roll_right"),
		Input.get_axis("yaw_left", "yaw_right"))

	if manual.length() > 0.02:
		# Direct control always wins over the hold mode.
		vessel.ctl = manual
		_sas_target = null
	elif sas_on:
		vessel.ctl = Autopilot.sas_command(vessel, sas_mode)
		_sas_target = Autopilot.mode_direction(vessel, sas_mode)
		if _sas_target != null and _sas_target.length() < 0.5:
			_sas_target = null
	else:
		vessel.ctl = Vec3d.zero()
		_sas_target = null


func _check_events() -> void:
	# Auto-separate a dry stage so the player is never stranded on a dead engine.
	if vessel.out_of_fuel() and vessel.stage_index == 0 and not vessel.clamped:
		_do_stage()

	if not _reached_orbit and vessel.status == Vessel.Status.ORBIT:
		_reached_orbit = true
		var el: Orbit.Elements = vessel.orbit()
		audio.play("orbit_chime", -3.0)
		hud.message = "ORBIT ACHIEVED   %.1f x %.1f km" % [
			el.apoapsis / 1000.0, el.periapsis / 1000.0]
		hud.message_color = HUD.ACCENT
		_msg_timer = 9.0

	if vessel.status == Vessel.Status.CRASHED and hud.message_color != HUD.BAD:
		audio.play("warning", -8.0)
		hud.message = "VEHICLE LOST   press R to restart"
		hud.message_color = HUD.BAD
		_msg_timer = 1e9


func _do_stage() -> void:
	if vessel.clamped:
		if vessel.throttle < 0.05:
			vessel.throttle = 1.0
		audio.play("ignition", -2.0)
		vessel.release_clamp()
		hud.message = "LIFTOFF"
		hud.message_color = HUD.ACCENT
		_msg_timer = 3.0
		return
	var q := Quaternion(vessel.state.qx, vessel.state.qy, vessel.state.qz,
						vessel.state.qw).normalized()
	if vessel.separate():
		flight.spawn_debris(vessel, Basis(q))
		audio.play("staging", -3.0)
		hud.message = "STAGE SEPARATION"
		hud.message_color = HUD.TEXT
		_msg_timer = 2.5


# ---------------------------------------------------------------------------
# HUD feed
# ---------------------------------------------------------------------------
func _update_hud(dt: float, rate: int, on_rails: bool) -> void:
	if _msg_timer > 0.0:
		_msg_timer -= dt
		if _msg_timer <= 0.0:
			hud.message = ""

	var r: Vec3d = vessel.state.r
	var up: Vec3d = CelestialBody.up_at(r)
	var north: Vec3d = CelestialBody.north_at(r)
	var east: Vec3d = CelestialBody.east_at(r)
	var nose: Vec3d = vessel.state.nose()

	var pitch: float = asin(clampf(nose.dot(up), -1.0, 1.0))
	var heading: float = fmod(atan2(nose.dot(east), nose.dot(north)) + TAU, TAU)

	# Roll: where the local vertical sits within the body's own X/Z plane.
	var body_x: Vec3d = vessel.state.body_axis(0)
	var body_z: Vec3d = vessel.state.body_axis(2)
	var up_perp: Vec3d = up.sub(nose.mul(up.dot(nose)))
	var roll: float = 0.0
	if up_perp.length() > 1e-6:
		up_perp = up_perp.normalized()
		roll = atan2(-body_z.dot(up_perp), body_x.dot(up_perp))

	var sas_text: String
	if autopilot_on:
		sas_text = "AUTOPILOT  -  " + autopilot.status_text.to_upper()
	elif sas_on:
		sas_text = "SAS  " + ["OFF", "STABILITY", "PROGRADE", "RETROGRADE",
							  "SURF PROGRADE", "RADIAL OUT", "NORMAL"][sas_mode]
	else:
		sas_text = "SAS OFF"

	var status_text: String = ""
	match vessel.status:
		Vessel.Status.PRELAUNCH: status_text = "PRE-LAUNCH"
		Vessel.Status.FLYING: status_text = "IN FLIGHT"
		Vessel.Status.ORBIT: status_text = "IN ORBIT"
		Vessel.Status.CRASHED: status_text = "DESTROYED"
		Vessel.Status.LANDED: status_text = "LANDED"

	hud.info = {
		"status_text": status_text,
		"sas_text": sas_text,
		"sas_on": sas_on or autopilot_on,
		"heading": heading,
		"pitch": pitch,
		"roll": roll,
		"warp": rate,
		"rails": on_rails,
		"cam": FlightView.CAM_NAMES[flight.cam_mode] if not map_mode else "MAP",
		"map": map_mode,
		"circ_dv": Autopilot.circularise_delta_v(vessel).length(),
	}
	hud.navball.update_from(vessel, _sas_target)
	hud.refresh()


# ---------------------------------------------------------------------------
# Input
# ---------------------------------------------------------------------------
func _unhandled_input(e: InputEvent) -> void:
	if e is InputEventMouseButton:
		var mb: InputEventMouseButton = e
		if mb.button_index == MOUSE_BUTTON_LEFT or mb.button_index == MOUSE_BUTTON_RIGHT:
			_dragging = mb.pressed
		elif mb.button_index == MOUSE_BUTTON_WHEEL_UP and mb.pressed:
			(map if map_mode else flight).zoom_camera(0.88)
		elif mb.button_index == MOUSE_BUTTON_WHEEL_DOWN and mb.pressed:
			(map if map_mode else flight).zoom_camera(1.14)
	elif e is InputEventMouseMotion and _dragging:
		var mm: InputEventMouseMotion = e
		var dy: float = -mm.relative.x * 0.006
		var dp: float = mm.relative.y * 0.006
		if map_mode:
			map.orbit_camera(dy, dp)
		else:
			flight.orbit_camera(dy, dp)

	if not e.is_pressed() or e.is_echo():
		return

	if e.is_action("stage"):
		_do_stage()
	elif e.is_action("throttle_max"):
		vessel.throttle = 1.0
	elif e.is_action("throttle_cut"):
		vessel.throttle = 0.0
	elif e.is_action("toggle_sas"):
		sas_on = not sas_on
		audio.play("click", -14.0)
	elif e.is_action("sas_prograde"):
		sas_on = true; sas_mode = Autopilot.Mode.PROGRADE
	elif e.is_action("sas_retrograde"):
		sas_on = true; sas_mode = Autopilot.Mode.RETROGRADE
	elif e.is_action("sas_radial"):
		sas_on = true; sas_mode = Autopilot.Mode.RADIAL_OUT
	elif e.is_action("sas_stability"):
		sas_on = true; sas_mode = Autopilot.Mode.STABILITY
	elif e.is_action("toggle_autopilot"):
		autopilot_on = not autopilot_on
		if autopilot_on and vessel.clamped:
			_do_stage()
		audio.play("click", -14.0)
	elif e.is_action("toggle_map"):
		_set_map(not map_mode)
	elif e.is_action("camera_next"):
		flight.cycle_camera()
	elif e.is_action("warp_up"):
		_set_warp(warp_index + 1)
	elif e.is_action("warp_down"):
		_set_warp(warp_index - 1)
	elif e.is_action("ui_help"):
		hud.show_help = not hud.show_help
	elif e.is_action("restart"):
		_new_flight()
		hud.message = "VEHICLE RESET"
		hud.message_color = HUD.TEXT
		_msg_timer = 2.0


func _set_warp(idx: int) -> void:
	var top: int = WARP_RATES.size() - 1
	if not vessel.can_warp():
		top = WARP_ATMO_MAX_INDEX
	warp_index = clampi(idx, 0, top)


func _set_map(on: bool) -> void:
	map_mode = on
	map.visible = on
	flight.visible = not on
	map.camera.current = on
	flight.camera.current = not on
	if hud:
		hud.navball.visible = not on
	if on:
		map.fit_to(vessel.orbit())
		map.update(vessel)
