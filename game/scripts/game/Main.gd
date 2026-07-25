extends Node3D

## SpaceY -- entry point. Owns the flight model, both views, the HUD and audio,
## and drives the whole thing from _physics_process.
##
## The simulation is stepped at a fixed 120 Hz internally regardless of the
## display rate, so the trajectory a player flies is reproducible and does not
## depend on their frame rate.

const MAX_SUB_DT: float = 1.0 / 120.0

## Mission time advances this much faster than wall-clock at warp 1.
##
## Nothing about the physics changes: every constant, force law and integration
## step is untouched, and the sub-step count below scales with this so each RK4
## step still covers at most MAX_SUB_DT of MISSION time. Only the mapping from
## real seconds to mission seconds moves, which is what "the ascent takes too
## long" actually is. A full autopilot ascent costs 251.7 s of mission time, so
## this puts launch to orbit at roughly 84 real seconds.
const BASE_TIME_SCALE: float = 3.0

## Heading and roll are both derived from the nose's HORIZONTAL component, whose
## length is cos(pitch). Below this length -- about 2 degrees from the zenith --
## that vector has collapsed and both readouts are noise. Measured on the pad,
## the body rate is exactly 0 deg/s while the reported heading swings 180 deg
## between frames and covers the whole compass.
const VERTICAL_FLOOR: float = 0.035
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
var assembly: AssemblyView
var assembly_hud: AssemblyHud

## True while the player is in the assembly building rather than flying. The
## flight model is paused there, so _physics_process does nothing at all.
var in_assembly: bool = false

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

	# The game opens in the assembly building: the player builds a vehicle and
	# launches it rather than being handed one already on the pad.
	_enter_assembly()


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
	var manual: Vec3d = _read_manual_axes()

	# Warp was only ever re-clamped on a key press, so a high rate selected on
	# rails survived re-entry into the atmosphere. That then fell through to the
	# integrating branch, where the sub-step cap of 400 would stretch h well past
	# MAX_SUB_DT and quietly degrade the integration. BASE_TIME_SCALE multiplies
	# the overshoot, so re-clamp every frame instead.
	if warp_index > WARP_ATMO_MAX_INDEX and not vessel.can_warp():
		warp_index = WARP_ATMO_MAX_INDEX

	var rate: int = WARP_RATES[warp_index]
	var total: float = dt * BASE_TIME_SCALE * float(rate)
	var on_rails: bool = rate > 1 and vessel.can_warp()

	if on_rails:
		# Exact Kepler advance; hold attitude, since there are no torques.
		vessel.state.w = Vec3d.zero()
		_update_guidance(manual, total)
		vessel.warp(total)
	else:
		var n: int = clampi(int(ceil(total / MAX_SUB_DT)), 1, 400)
		var h: float = total / float(n)
		for _i in range(n):
			# Guidance runs INSIDE the loop so its cadence is fixed in mission
			# time. Left outside, BASE_TIME_SCALE would silently coarsen the
			# control update rate by the same factor, and the trajectory a player
			# flies would depend on how fast the game happens to be running.
			_update_guidance(manual, h)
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


## Read the stick once per frame: input cannot change between sub-steps, so
## polling it inside the integration loop would be pure waste.
func _read_manual_axes() -> Vec3d:
	return Vec3d.c(
		Input.get_axis("pitch_up", "pitch_down"),
		Input.get_axis("roll_left", "roll_right"),
		Input.get_axis("yaw_left", "yaw_right"))


func _update_guidance(manual: Vec3d, h: float) -> void:
	if autopilot_on:
		_sas_target = autopilot.update(vessel, h)
		return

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

	var body_x: Vec3d = vessel.state.body_axis(0)
	var body_z: Vec3d = vessel.state.body_axis(2)
	var pitch: float = asin(clampf(nose.dot(up), -1.0, 1.0))

	# See VERTICAL_FLOOR: near the zenith the nose has no meaningful horizontal
	# direction, so substitute a well-conditioned stand-in and tell the HUD the
	# number is not live, rather than presenting noise as though it were data.
	var nose_h: Vec3d = nose.sub(up.mul(nose.dot(up)))
	var attitude_live: bool = nose_h.length() >= VERTICAL_FLOOR

	var heading: float
	if attitude_live:
		heading = atan2(nose_h.dot(east), nose_h.dot(north))
	else:
		# The compass direction the vehicle will TIP toward. A positive pitch
		# command swings the nose along body +Z (see Vessel.gd's frame note), and
		# body +Z is perpendicular to the nose, so it is exactly well-conditioned
		# whenever the nose's own projection is not. On the pad this reads due
		# east: the direction the gravity turn is set up to go.
		var tip: Vec3d = body_z.sub(up.mul(body_z.dot(up)))
		heading = atan2(tip.dot(east), tip.dot(north))
	heading = fmod(heading + TAU, TAU)

	# Roll, referenced so that an un-rolled vehicle pitching in its intended
	# plane reads zero. Measuring against body X instead put an ordinary eastward
	# gravity turn at a constant -90 deg -- a convention mismatch for a vehicle
	# whose pitch plane is body Y-Z, not body X-Y.
	var roll: float = 0.0
	if attitude_live:
		var up_perp: Vec3d = up.sub(nose.mul(up.dot(nose))).normalized()
		roll = atan2(body_x.dot(up_perp), -body_z.dot(up_perp))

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
		"heading_valid": attitude_live,
		"roll_valid": attitude_live,
		"time_scale": BASE_TIME_SCALE * float(rate),
		"warp": rate,
		"rails": on_rails,
		"cam": FlightView.CAM_NAMES[flight.cam_mode] if not map_mode else "MAP",
		"map": map_mode,
		"circ_dv": Autopilot.circularise_delta_v(vessel).length(),
	}
	hud.navball.update_from(vessel, _sas_target)
	hud.refresh()


# ---------------------------------------------------------------------------
# Assembly building
# ---------------------------------------------------------------------------
## Show the editor and suspend the flight model. The flight scene is kept alive
## underneath rather than freed, so LAUNCH only has to rebuild the vessel around
## the newly installed design.
func _enter_assembly() -> void:
	if assembly == null:
		assembly = AssemblyView.new()
		add_child(assembly)
		assembly.build()
		assembly_hud = AssemblyHud.new()
		add_child(assembly_hud)
		assembly_hud.build()
		assembly_hud.attach_view(assembly)
		# Open on the stock vehicle: LAUNCH works on the first press, and the
		# player has something known-good to take apart.
		assembly_hud.set_design(VehicleDesign.stock())
		assembly_hud.launch_requested.connect(_on_launch_requested)
		assembly_hud.reset_requested.connect(_on_assembly_reset)

	in_assembly = true
	paused = true
	assembly.set_active(true)
	assembly_hud.visible = true
	assembly_hud.refresh()
	hud.visible = false
	flight.visible = false
	flight.camera.current = false
	map.visible = false
	map.camera.current = false
	# update_engine is driven from _physics_process, which is paused now, so the
	# engine loop would otherwise hang at whatever gain it last held.
	audio.engine.stop()
	audio.set_music("music_menu")


func _exit_assembly() -> void:
	in_assembly = false
	if assembly != null:
		assembly.set_active(false)
		assembly_hud.visible = false
	hud.visible = true
	_set_map(false)          ## also restores the flight camera and visibility
	paused = false
	audio.set_music("music_flight")


func _on_launch_requested(design: VehicleDesign) -> void:
	# install() compiles the design into the stage array VesselConfig hands the
	# flight model; the vessel then has to be rebuilt around it.
	design.install()
	_new_flight()
	_exit_assembly()
	hud.message = "VEHICLE ON THE PAD    SHIFT to throttle up    SPACE to launch"
	hud.message_color = HUD.TEXT
	_msg_timer = 7.0


func _on_assembly_reset() -> void:
	assembly_hud.load_stock()


## Jump straight to flight with whatever design is installed. Used by the
## screenshot harness (scenes/Capture.gd), which wants the flight scene.
func skip_to_flight() -> void:
	if in_assembly:
		_exit_assembly()


# ---------------------------------------------------------------------------
# Input
# ---------------------------------------------------------------------------
func _unhandled_input(e: InputEvent) -> void:
	if e is InputEventMouseButton:
		var mb: InputEventMouseButton = e
		if mb.button_index == MOUSE_BUTTON_LEFT or mb.button_index == MOUSE_BUTTON_RIGHT:
			_dragging = mb.pressed
		elif mb.button_index == MOUSE_BUTTON_WHEEL_UP and mb.pressed:
			_zoom_target().zoom_camera(0.88)
		elif mb.button_index == MOUSE_BUTTON_WHEEL_DOWN and mb.pressed:
			_zoom_target().zoom_camera(1.14)
	elif e is InputEventMouseMotion and _dragging:
		var mm: InputEventMouseMotion = e
		var dy: float = -mm.relative.x * 0.006
		var dp: float = mm.relative.y * 0.006
		_zoom_target().orbit_camera(dy, dp)

	if not e.is_pressed() or e.is_echo():
		return

	# B returns to the assembly building from flight. Checked before the flight
	# bindings so it works in either direction.
	if e is InputEventKey and (e as InputEventKey).keycode == KEY_B:
		if not in_assembly:
			_enter_assembly()
		return

	# The editor owns its own input; flight bindings must not leak into it.
	if in_assembly:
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


## Whichever view the mouse should be orbiting and zooming right now.
func _zoom_target() -> Node:
	if in_assembly:
		return assembly
	return map if map_mode else flight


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
