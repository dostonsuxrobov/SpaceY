extends Node3D

## SpaceY - orbital launch slice.
##
## Ties the verified flight model to a 3D view, a HUD and player input.
##
## FLOATING ORIGIN
## The world is 600 km across but Godot's Transform3D is 32-bit, which
## quantises to ~6 cm at that radius and would make the rocket shimmer on the
## pad. So the vessel is *always* drawn at the render origin and everything
## else is placed at (its inertial position - the vessel's), differenced in
## double precision before the cast to Vector3. Near geometry therefore lands
## within metres of the origin and is exact; only far geometry loses precision,
## where it cannot be seen.

const WARP_LEVELS := [1.0, 2.0, 4.0, 10.0, 50.0, 100.0]
## Integration step inside the atmosphere, where drag and thrust vary fast.
const DT_ATMO := 0.02
## Coasting in vacuum is smooth enough for a much longer RK4 step.
const DT_VACUUM := 0.10
const MAX_SUBSTEPS := 48

const CAM_CHASE := 0
const CAM_PAD := 1

var body: CelestialBody
var vessel: Vessel
var ap: Autopilot

var cap: PlanetCap
var rocket: Node3D
var stage_nodes: Array[Node3D] = []
var flame_nodes: Array[Node3D] = []
var payload_node: Node3D
var pad: Node3D
var pad_fixed: Vec3d
var debris_root: Node3D
var debris: Array[Dictionary] = []
var cam: Camera3D
var sun: DirectionalLight3D
var env: Environment
var sky_mat: ShaderMaterial
var planet_mat: ShaderMaterial
var hud: FlightHud
var map: MapView

var sun_dir := Vector3(0.32, 0.30, 0.90).normalized()
var warp_index := 0
var visual_stage := 0
var alerts: Array[Dictionary] = []
var result := ""
var result_lines: Array[String] = []
var announced_ap := false
var announced_maxq := false

var cam_mode := CAM_PAD
var cam_yaw := 0.35
var cam_pitch := 0.16
var cam_dist := 46.0
## Skip the chase-camera smoothing for one frame, so a mode change or a jump in
## distance lands immediately instead of sliding in from the old position.
var cam_snap := true

# Screenshot harness: `godot ... -- --capture <dir>` flies the autopilot and
# saves a frame at each scripted mission time, then quits. Used to check the
# rendering without a human in the loop.
var capture_dir := ""
var capture_plan: Array[Dictionary] = []
var capture_i := 0
var _capturing := false


func _ready() -> void:
	body = CelestialBody.new()
	vessel = RocketDesigns.argo_i(body)
	ap = Autopilot.new()
	pad_fixed = body.surface_point(0.0, 0.0, 0.0)

	_build_environment()
	_build_world()
	_build_ui()
	_parse_cmdline()

	DisplayServer.window_set_title("SpaceY - orbital launch slice")
	_notify("PRE-LAUNCH  -  press H for controls, G for autopilot", 8.0)


# =============================================================================
# Construction
# =============================================================================

func _build_environment() -> void:
	sky_mat = ShaderMaterial.new()
	sky_mat.shader = load("res://shaders/sky.gdshader")
	var sky := Sky.new()
	sky.sky_material = sky_mat

	env = Environment.new()
	env.background_mode = Environment.BG_SKY
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	# Keep 30% of the ambient term independent of the sky. Above the atmosphere
	# the sky is nearly black, and pure sky-sourced ambient would take the
	# planet's night-side and shaded terrain to zero.
	env.ambient_light_sky_contribution = 0.70
	env.ambient_light_color = Color(0.30, 0.36, 0.46)
	env.ambient_light_energy = 0.85
	env.tonemap_mode = Environment.TONE_MAPPER_ACES
	env.tonemap_exposure = 1.0
	env.glow_enabled = true
	env.glow_intensity = 0.5
	env.glow_bloom = 0.10
	env.glow_hdr_threshold = 1.0
	env.fog_enabled = true
	env.fog_light_color = Color(0.62, 0.74, 0.88)
	env.fog_density = 0.0
	env.fog_sky_affect = 0.15

	var we := WorldEnvironment.new()
	we.name = "WorldEnvironment"
	we.environment = env
	add_child(we)

	sun = DirectionalLight3D.new()
	sun.name = "Sun"
	sun.light_energy = 1.8
	sun.light_color = Color(1.0, 0.97, 0.92)
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 260.0
	# A directional light emits along its local -Z, so aim +Z at the sun.
	var z := sun_dir
	var x := Vector3.UP.cross(z)
	if x.length() < 1e-4:
		x = Vector3.RIGHT
	x = x.normalized()
	sun.basis = Basis(x, z.cross(x), z)
	add_child(sun)


func _build_world() -> void:
	planet_mat = ShaderMaterial.new()
	planet_mat.shader = load("res://shaders/planet.gdshader")

	cap = PlanetCap.new()
	cap.name = "Ground"
	cap.setup(body)
	cap.material_override = planet_mat
	add_child(cap)
	cap.rebuild(vessel.pos, vessel.mission_time)

	pad = SceneBuilder.build_pad()
	add_child(pad)

	rocket = SceneBuilder.build_rocket()
	add_child(rocket)
	for i in range(3):
		var node: Node3D = rocket.get_node("stage%d" % i)
		stage_nodes.append(node)
		flame_nodes.append(node.get_node("flame"))
	payload_node = rocket.get_node("payload")

	debris_root = Node3D.new()
	debris_root.name = "Debris"
	add_child(debris_root)

	cam = Camera3D.new()
	cam.name = "Camera"
	cam.fov = 62.0
	# near/far are set adaptively every frame -- see _update_clip_planes.
	cam.near = 1.0
	cam.far = 60_000.0
	add_child(cam)
	cam.make_current()


func _build_ui() -> void:
	var layer := CanvasLayer.new()
	layer.name = "UI"
	add_child(layer)

	hud = FlightHud.new()
	hud.name = "Hud"
	layer.add_child(hud)

	map = MapView.new()
	map.name = "Map"
	map.body_radius = body.radius
	map.atmo_height = body.atmo_height
	map.body_name = body.body_name
	layer.add_child(map)


func _parse_cmdline() -> void:
	var args := OS.get_cmdline_user_args()
	for i in range(args.size()):
		if args[i] == "--capture" and i + 1 < args.size():
			capture_dir = args[i + 1]
		elif args[i] == "--auto":
			_toggle_autopilot()
	if capture_dir.is_empty():
		return
	DirAccess.make_dir_recursive_absolute(capture_dir)
	ap.enabled = true
	# mission time, file name, camera mode, distance, show map
	capture_plan = [
		{"t": 0.6, "name": "01_pad", "cam": CAM_PAD, "dist": 46.0, "map": false},
		{"t": 6.0, "name": "02_liftoff", "cam": CAM_PAD, "dist": 46.0, "map": false},
		{"t": 26.0, "name": "03_ascent", "cam": CAM_CHASE, "dist": 38.0, "map": false},
		{"t": 46.0, "name": "04_maxq", "cam": CAM_CHASE, "dist": 60.0, "map": false},
		{"t": 79.6, "name": "05_separation", "cam": CAM_CHASE, "dist": 46.0, "map": false},
		{"t": 95.0, "name": "06_upper_stage", "cam": CAM_CHASE, "dist": 44.0, "map": false},
		{"t": 150.0, "name": "07_above_atmosphere", "cam": CAM_CHASE, "dist": 120.0, "map": false},
		{"t": 205.0, "name": "08_circularise", "cam": CAM_CHASE, "dist": 42.0, "map": false},
		{"t": 232.0, "name": "09_orbit", "cam": CAM_CHASE, "dist": 90.0, "map": false},
		{"t": 240.0, "name": "10_map", "cam": CAM_CHASE, "dist": 90.0, "map": true},
	]


# =============================================================================
# Input
# =============================================================================

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion and Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT):
		cam_yaw -= event.relative.x * 0.006
		cam_pitch = clampf(cam_pitch + event.relative.y * 0.006, -1.35, 1.35)
		return
	if event is InputEventMouseButton and event.pressed:
		if event.button_index == MOUSE_BUTTON_WHEEL_UP:
			cam_dist = maxf(cam_dist * 0.86, 9.0)
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			cam_dist = minf(cam_dist * 1.16, 6000.0)
		return
	if not (event is InputEventKey and event.pressed and not event.echo):
		return

	match (event as InputEventKey).keycode:
		KEY_SPACE:
			_do_stage()
		KEY_Z:
			vessel.throttle = 1.0
		KEY_X:
			vessel.throttle = 0.0
		KEY_T:
			if vessel.sas == Vessel.Sas.OFF:
				vessel.sas = Vessel.Sas.SURF
				vessel.cmd_pitch = vessel.pitch()
				vessel.cmd_heading = vessel.heading()
				_notify("SAS on - surface hold")
			else:
				vessel.sas = Vessel.Sas.OFF
				_notify("SAS off - direct control")
		KEY_1:
			vessel.sas = Vessel.Sas.SURF
			vessel.cmd_pitch = vessel.pitch()
			vessel.cmd_heading = vessel.heading()
		KEY_2:
			vessel.sas = Vessel.Sas.PROGRADE
		KEY_3:
			vessel.sas = Vessel.Sas.HORIZON
		KEY_4:
			vessel.sas = Vessel.Sas.RADIAL
		KEY_5:
			vessel.engage_stability()
		KEY_G:
			_toggle_autopilot()
		KEY_M:
			_set_map(not map.visible)
		KEY_C:
			cam_mode = CAM_CHASE if cam_mode == CAM_PAD else CAM_PAD
			cam_snap = true
		KEY_H:
			hud.show_help = not hud.show_help
		KEY_COMMA:
			_set_warp(-1)
		KEY_PERIOD:
			_set_warp(1)
		KEY_R:
			get_tree().reload_current_scene()
		KEY_ESCAPE:
			get_tree().quit()


func _poll_continuous(dt: float) -> void:
	if Input.is_key_pressed(KEY_SHIFT):
		vessel.throttle = minf(vessel.throttle + dt * 0.7, 1.0)
	if Input.is_key_pressed(KEY_CTRL):
		vessel.throttle = maxf(vessel.throttle - dt * 0.7, 0.0)

	# While the autopilot flies, it owns the attitude commands.
	if ap.enabled:
		return

	if vessel.sas == Vessel.Sas.OFF:
		vessel.input_pitch = _axis(KEY_S, KEY_W)
		vessel.input_yaw = _axis(KEY_D, KEY_A)
		vessel.input_roll = _axis(KEY_E, KEY_Q)
	else:
		vessel.input_pitch = 0.0
		vessel.input_yaw = 0.0
		vessel.input_roll = 0.0
		if vessel.sas == Vessel.Sas.SURF:
			var rate := deg_to_rad(30.0) * dt
			vessel.cmd_pitch = clampf(
				vessel.cmd_pitch + (_axis(KEY_S, KEY_W)) * rate, -PI * 0.5, PI * 0.5)
			vessel.cmd_heading = fposmod(vessel.cmd_heading + _axis(KEY_A, KEY_D) * rate, TAU)


func _axis(neg: Key, pos: Key) -> float:
	var v := 0.0
	if Input.is_key_pressed(pos):
		v += 1.0
	if Input.is_key_pressed(neg):
		v -= 1.0
	return v


## Map and HUD are mutually exclusive: they occupy the same screen and would
## otherwise bleed through one another. Both flags must move together in the
## same frame, so this cannot be deferred to the next _publish().
func _set_map(show: bool) -> void:
	map.visible = show
	hud.visible = not show
	if show:
		map.queue_redraw()


func _toggle_autopilot() -> void:
	ap.enabled = not ap.enabled
	if ap.enabled:
		ap.reset()
		_notify("AUTOPILOT ENGAGED - flying the ascent")
	else:
		vessel.sas = Vessel.Sas.SURF
		vessel.cmd_pitch = vessel.pitch()
		vessel.cmd_heading = vessel.heading()
		_notify("autopilot disengaged")


func _set_warp(step: int) -> void:
	var wanted := clampi(warp_index + step, 0, WARP_LEVELS.size() - 1)
	if WARP_LEVELS[wanted] > 4.0 and (vessel.altitude() < body.atmo_height or vessel.throttle > 0.0):
		wanted = mini(wanted, 2)
		_notify("high warp needs vacuum and a shut engine")
	warp_index = wanted


func _do_stage() -> void:
	if not vessel.can_stage():
		return
	var dropped := vessel.do_stage()
	if dropped != null:
		_notify("SEPARATION - %s jettisoned" % dropped.stage_name)


# =============================================================================
# Simulation
# =============================================================================

func _physics_process(delta: float) -> void:
	if vessel.destroyed and result == "":
		_finish("LOST")

	_poll_continuous(delta)

	# Drop out of warp automatically when it stops being legal.
	if WARP_LEVELS[warp_index] > 4.0 and (vessel.altitude() < body.atmo_height or vessel.throttle > 0.0):
		warp_index = 2

	if not vessel.destroyed:
		var span: float = delta * float(WARP_LEVELS[warp_index])
		var step_cap: float = DT_ATMO if vessel.altitude() < body.atmo_height else DT_VACUUM
		var n := clampi(int(ceil(span / step_cap)), 1, MAX_SUBSTEPS)
		var sub: float = span / float(n)
		for _i in range(n):
			ap.update(vessel, sub)
			vessel.step(sub)
			if vessel.destroyed:
				break

	_sync_staging()
	_check_events()
	_update_visuals(delta)
	_update_debris(delta * float(WARP_LEVELS[warp_index]))
	_publish()


## Move any stage the simulation has jettisoned into the debris list.
func _sync_staging() -> void:
	while visual_stage < vessel.stage_index and visual_stage < stage_nodes.size():
		var node := stage_nodes[visual_stage]
		flame_nodes[visual_stage].visible = false
		rocket.remove_child(node)
		debris_root.add_child(node)
		# Separation springs give a small push back along the stack axis.
		var back := -vessel.att.y.normalized()
		debris.append({
			"node": node,
			"pos": vessel.pos.copy(),
			"vel": vessel.vel.add_mul(Vec3d.from_v3(back), 3.0),
			"att": vessel.att,
			"spin": Vector3(randf_range(-0.25, 0.25), randf_range(-0.1, 0.1), randf_range(-0.25, 0.25)),
			"life": 0.0,
		})
		visual_stage += 1


func _check_events() -> void:
	if not announced_maxq and vessel.current_q < vessel.max_q * 0.82 and vessel.max_q > 8000.0:
		announced_maxq = true
		_notify("MAX Q  %.1f kPa" % (vessel.max_q / 1000.0))

	var orbit := vessel.get_orbit()
	if not announced_ap and orbit.closed and orbit.apoapsis_alt(body.radius) > body.atmo_height:
		announced_ap = true
		_notify("APOAPSIS ABOVE THE ATMOSPHERE - coast up, then burn horizontally")

	if result == "" and orbit.closed \
			and orbit.periapsis_alt(body.radius) > body.atmo_height \
			and orbit.apoapsis_alt(body.radius) > body.atmo_height:
		_finish("ORBIT")


func _finish(kind: String) -> void:
	result = kind
	var orbit := vessel.get_orbit()
	if kind == "ORBIT":
		result_lines = [
			"Apoapsis      %.2f km" % (orbit.apoapsis_alt(body.radius) / 1000.0),
			"Periapsis     %.2f km   (atmosphere ends at %.0f km)"
				% [orbit.periapsis_alt(body.radius) / 1000.0, body.atmo_height / 1000.0],
			"Eccentricity  %.4f        Inclination  %.2f deg"
				% [orbit.eccentricity, rad_to_deg(orbit.inclination)],
			"Period        %s" % FlightHud.fmt_time(orbit.period),
			"Ascent time   %s        Delta-v spent  %.0f m/s"
				% [FlightHud.fmt_time(vessel.mission_time), vessel.dv_expended],
			"Delta-v left  %.0f m/s      Max q %.1f kPa   Peak load %.2f g"
				% [vessel.remaining_delta_v(), vessel.max_q / 1000.0, vessel.max_g],
		]
		_notify("ORBIT ACHIEVED", 12.0)
	else:
		result_lines = [
			vessel.destroyed_reason,
			"Reached %.2f km, %.0f m/s surface velocity"
				% [vessel.max_altitude / 1000.0, vessel.surface_speed()],
			"Delta-v spent %.0f m/s" % vessel.dv_expended,
		]


func _notify(text: String, duration := 4.5) -> void:
	alerts.append({"text": text, "until": Time.get_ticks_msec() / 1000.0 + duration})


# =============================================================================
# Rendering (floating origin)
# =============================================================================

func _update_visuals(delta: float) -> void:
	var vp := vessel.pos
	var t := vessel.mission_time
	var alt := vessel.altitude()

	if cap.needs_rebuild(vp, t):
		cap.rebuild(vp, t)
	cap.update_transform(vp, t)

	rocket.transform = Transform3D(vessel.att, Vector3.ZERO)

	var pad_pci := body.fixed_to_inertial(pad_fixed, t)
	pad.transform = Transform3D(_surface_basis(pad_pci), pad_pci.sub(vp).to_v3())
	# Once the pad is a speck there is no reason to keep drawing it.
	pad.visible = pad_pci.distance_to(vp) < 60_000.0

	_update_plumes(alt)
	_update_atmosphere(alt)
	_update_camera(delta, pad_pci)


## Orthonormal basis at a surface point: +X north, +Y up, +Z east.
func _surface_basis(p: Vec3d) -> Basis:
	var up := p.normalized().to_v3()
	var east := Vector3.UP.cross(up)
	if east.length() < 1e-5:
		east = Vector3.RIGHT
	east = east.normalized()
	var north := up.cross(east).normalized()
	return Basis(north, up, east)


func _update_plumes(alt: float) -> void:
	var p_ratio := body.pressure_ratio(alt)
	# A plume expands as ambient pressure falls -- the vacuum bell flare.
	var flare := lerpf(1.0, 1.65, 1.0 - p_ratio)
	for i in range(flame_nodes.size()):
		var node := flame_nodes[i]
		# A jettisoned stage's plume goes away with the debris that owned it.
		if not is_instance_valid(node):
			continue
		var live := i == vessel.stage_index and vessel.throttle > 0.01 \
			and vessel.current_stage() != null and not vessel.current_stage().is_empty()
		node.visible = live
		if not live:
			continue
		var thr := vessel.throttle
		var flicker := 1.0 + 0.05 * sin(vessel.mission_time * 53.0) + 0.03 * sin(vessel.mission_time * 111.0)
		var length := lerpf(2.6, 8.0, 1.0 - p_ratio) * thr * flicker
		node.scale = Vector3(flare, length, flare)
		var lamp := node.get_node_or_null("glow") as OmniLight3D
		if lamp != null:
			lamp.light_energy = 5.0 * thr
			lamp.omni_range = 20.0 + 20.0 * thr


func _update_atmosphere(alt: float) -> void:
	var atmo := clampf(1.0 - alt / body.atmo_height, 0.0, 1.0)
	sky_mat.set_shader_parameter("atmo", pow(atmo, 1.25))
	sky_mat.set_shader_parameter("up_dir", vessel.up_dir())
	sky_mat.set_shader_parameter("sun_dir", sun_dir)
	sky_mat.set_shader_parameter("star_gain", 1.0)

	planet_mat.set_shader_parameter("haze", atmo * 0.55 + 0.25)
	planet_mat.set_shader_parameter("ground_detail", clampf(1.0 - alt / 25_000.0, 0.0, 1.0))
	planet_mat.set_shader_parameter("cloud_amount", 0.55)
	planet_mat.set_shader_parameter("sea_level", 0.46)

	# Haze thickness follows the real air density, so it clears as you climb out.
	var rho_ratio := body.density(alt) / body.density(0.0)
	env.fog_enabled = rho_ratio > 0.002
	env.fog_density = 2.4e-5 * rho_ratio


## Clip planes follow the altitude instead of being fixed wide.
##
## A single pair covering both a 16 m rocket and a 600 km world needs a
## near/far ratio around 1e7, at which the 32-bit perspective matrix loses so
## much precision that *all* geometry clips away and only the sky (which never
## touches the depth projection) survives. Instead the far plane tracks the
## distance to the true horizon, sqrt((R+h)^2 - R^2), which is exactly how far
## there is to see -- everything past it is occluded by the planet's own bulge.
func _update_clip_planes() -> void:
	var h := maxf(vessel.altitude(), 5.0)
	var r := body.radius
	var tangent := sqrt(maxf((r + h) * (r + h) - r * r, 0.0))
	cam.far = clampf(tangent * 2.4, 60_000.0, 4.0e6)
	cam.near = clampf(cam_dist * 0.03, 0.3, 20.0)


func _update_camera(delta: float, pad_pci: Vec3d) -> void:
	_update_clip_planes()
	var up := vessel.up_dir()
	var look := vessel.att.y.normalized() * 6.0

	if cam_mode == CAM_PAD:
		var offset := _surface_basis(pad_pci) * Vector3(16.0, RocketDesigns.PAD_HEIGHT + 6.0, 20.0)
		var here := pad_pci.sub(vessel.pos).to_v3() + offset
		# Hand over early: past a few hundred metres the rocket is a handful of
		# pixels and the pad's own tower is what fills the frame.
		if here.length() < 800.0:
			cam.position = here
			cam.look_at(look, up)
			return
		cam_mode = CAM_CHASE
		cam_snap = true

	# Chase frame: yaw is measured from directly behind the flight path.
	var fwd := vessel.surface_velocity().reject_from_unit(vessel.pos.normalized()).to_v3()
	if fwd.length() < 12.0:
		fwd = vessel.north_dir()
	fwd = fwd.normalized()
	var right := up.cross(fwd).normalized()
	var dir := (-fwd * cos(cam_pitch) * cos(cam_yaw)
		+ right * cos(cam_pitch) * sin(cam_yaw)
		+ up * sin(cam_pitch)).normalized()
	var target := look + dir * cam_dist
	if cam_snap:
		cam.position = target
		cam_snap = false
	else:
		# Light smoothing so warp changes and staging do not snap the view.
		cam.position = cam.position.lerp(target, clampf(delta * 9.0, 0.0, 1.0))
	cam.look_at(look, up)


func _update_debris(dt: float) -> void:
	var kill: Array[Dictionary] = []
	for d in debris:
		d.life += dt
		var pos: Vec3d = d.pos
		var vel: Vec3d = d.vel
		# Debris only needs to look right, so a single Euler step with gravity
		# and drag is plenty -- it is never part of the mission state.
		var alt := body.altitude_of(pos)
		var acc := body.gravity(pos)
		if alt < body.atmo_height:
			var v_rel := vel.sub(body.air_velocity(pos))
			var sp := v_rel.length()
			if sp > 0.5:
				var f := 0.5 * body.density(alt) * sp * sp * 0.9 * 1.6 / 2800.0
				acc = acc.add_mul(v_rel.normalized(), -f)
		d.vel = vel.add_mul(acc, dt)
		d.pos = pos.add_mul(d.vel, dt)
		d.att = (Basis(Vector3.UP, d.spin.y * dt) * Basis(Vector3.RIGHT, d.spin.x * dt)
			* Basis(Vector3.BACK, d.spin.z * dt) * d.att).orthonormalized()

		var node: Node3D = d.node
		var offset := (d.pos as Vec3d).sub(vessel.pos)
		node.transform = Transform3D(d.att, offset.to_v3())
		if d.life > 240.0 or offset.length() > 40_000.0 or alt < -50.0:
			kill.append(d)
	for d in kill:
		(d.node as Node3D).queue_free()
		debris.erase(d)


# =============================================================================
# HUD feed
# =============================================================================

func _publish() -> void:
	var now := Time.get_ticks_msec() / 1000.0
	var live: Array[String] = []
	var keep: Array[Dictionary] = []
	for a in alerts:
		if a.until > now:
			live.append(a.text)
			keep.append(a)
	alerts = keep

	var orbit := vessel.get_orbit()
	var alt := vessel.altitude()

	var stage_rows := []
	for i in range(vessel.stages.size()):
		var st := vessel.stages[i]
		stage_rows.append({
			"name": st.stage_name,
			"frac": st.fuel_fraction(),
			"dv": vessel.stage_delta_v(i),
			"active": i == vessel.stage_index,
			"spent": i < vessel.stage_index,
		})

	var sv := vessel.surface_velocity()
	var prograde_pitch := 0.0
	var prograde_heading := vessel.heading()
	if sv.length() > 5.0:
		var pv := sv.normalized().to_v3()
		prograde_pitch = rad_to_deg(asin(clampf(pv.dot(vessel.up_dir()), -1.0, 1.0)))
		prograde_heading = rad_to_deg(fposmod(
			atan2(pv.dot(vessel.east_dir()), pv.dot(vessel.north_dir())), TAU))
	else:
		prograde_heading = rad_to_deg(prograde_heading)

	var phase := "pre-launch"
	if vessel.destroyed:
		phase = "vessel lost"
	elif result == "ORBIT":
		phase = "in orbit"
	elif not vessel.landed:
		phase = "ascent" if alt < body.atmo_height else "coasting" if vessel.throttle <= 0.0 else "burning"

	hud.push({
		"mission_time": vessel.mission_time,
		"phase_text": phase,
		"warp": WARP_LEVELS[warp_index],
		"alt": alt,
		"surf_speed": vessel.surface_speed(),
		"orb_speed": vessel.orbital_speed(),
		"vspeed": vessel.vertical_speed(),
		"mach": vessel.current_mach,
		"q": vessel.current_q,
		"g": vessel.current_g,
		"aoa": rad_to_deg(vessel.angle_of_attack),
		"closed": orbit.closed,
		"ap_alt": orbit.apoapsis_alt(body.radius),
		"pe_alt": orbit.periapsis_alt(body.radius),
		"t_to_ap": orbit.time_to_apoapsis,
		"ecc": orbit.eccentricity,
		"inc": rad_to_deg(orbit.inclination),
		"period": orbit.period,
		"atmo_top": body.atmo_height,
		"mass": vessel.total_mass(),
		"twr": vessel.twr(),
		"dv_remaining": vessel.remaining_delta_v(),
		"throttle": vessel.throttle,
		"stages": stage_rows,
		"pitch": rad_to_deg(vessel.pitch()),
		"heading": rad_to_deg(vessel.heading()),
		"roll_rad": vessel.roll(),
		"cmd_pitch": rad_to_deg(vessel.cmd_pitch),
		"cmd_heading": rad_to_deg(vessel.cmd_heading),
		"prograde_pitch": prograde_pitch,
		"prograde_heading": prograde_heading,
		"sas_surf": vessel.sas == Vessel.Sas.SURF,
		"guide_valid": alt < Autopilot.TURN_END and not vessel.landed,
		"guide_pitch": rad_to_deg(Autopilot.programme_pitch(alt)),
		"sas_text": _sas_text(),
		"ap_on": ap.enabled,
		"ap_status": ap.status,
		"alerts": live,
		"result": result,
		"result_lines": result_lines,
	})
	map.push(orbit)


func _sas_text() -> String:
	match vessel.sas:
		Vessel.Sas.OFF: return "OFF (direct)"
		Vessel.Sas.SURF: return "SURFACE HOLD"
		Vessel.Sas.PROGRADE: return "PROGRADE"
		Vessel.Sas.HORIZON: return "HORIZONTAL"
		Vessel.Sas.RADIAL: return "RADIAL OUT"
		Vessel.Sas.STABILITY: return "ATTITUDE HOLD"
	return "?"


# =============================================================================
# Screenshot harness
# =============================================================================

func _process(_delta: float) -> void:
	if capture_dir.is_empty() or _capturing:
		return
	if capture_i >= capture_plan.size():
		get_tree().quit(0)
		return
	var shot := capture_plan[capture_i]
	if vessel.mission_time + 1e-6 < float(shot.t):
		return
	_capturing = true
	cam_mode = int(shot.cam)
	cam_dist = float(shot.dist)
	cam_snap = true
	_set_map(bool(shot.map))
	hud.show_help = false
	# _process runs before this frame is drawn, but the camera transform was set
	# by the last _physics_process -- rebuild it now so the shot uses the camera
	# this entry asked for rather than the previous one.
	_update_visuals(1.0 / 60.0)
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	var path := capture_dir.path_join("%s.png" % shot.name)
	img.save_png(path)
	print("captured %s   t=%.2f s  alt=%.0f m  ap=%.0f m" % [
		path, vessel.mission_time, vessel.altitude(),
		vessel.get_orbit().apoapsis_alt(body.radius)])
	capture_i += 1
	_capturing = false
