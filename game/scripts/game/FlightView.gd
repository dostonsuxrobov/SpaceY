class_name FlightView
extends Node3D

## The 3D world seen from the cockpit's point of view.
##
## FLOATING ORIGIN. The vessel is always drawn at the scene origin and the world
## is translated by -r_ship instead. That keeps the rocket, the pad and the
## exhaust in the part of float32 where precision is measured in micrometres;
## only the distant globe sees any quantisation, and there it is far below a
## pixel. All authoritative state stays in Vec3d (float64) inside Vessel.

const CAM_ORBIT := 0
const CAM_CHASE := 1
const CAM_PAD := 2
const CAM_NAMES := ["ORBIT", "CHASE", "PAD"]

var planet: MeshInstance3D
var ground: MeshInstance3D
var pad: Node3D
var rocket: Node3D
var stage_nodes: Dictionary = {}
var debris: Node3D = null
var debris_age: float = 0.0

var plume: MeshInstance3D
var plume_mat: StandardMaterial3D
var exhaust: GPUParticles3D
var engine_light: OmniLight3D

var camera: Camera3D
var cam_mode: int = CAM_ORBIT
var cam_yaw: float = -0.6
## Sit well above the vehicle and look down at it: a near-level camera puts the
## horizon below the bottom of the frame once you are tens of km up, which makes
## the ascent look like it happens in an empty void.
var cam_pitch: float = 0.34
var cam_dist: float = 46.0
var _cam_pos_smoothed: Vector3 = Vector3.ZERO

var sun: DirectionalLight3D
var env: WorldEnvironment
var sky_mat: ShaderMaterial

var site_lat: float = 0.0
var site_lon: float = 0.0

const SUN_DIR := Vector3(0.82, 0.33, -0.46)


func build(lat: float, lon: float) -> void:
	site_lat = lat
	site_lon = lon
	_build_environment()
	_build_planet()
	_build_pad()
	_build_rocket()
	_build_camera()


# ---------------------------------------------------------------------------
func _build_environment() -> void:
	env = WorldEnvironment.new()
	var e := Environment.new()

	var sky := Sky.new()
	sky_mat = ShaderMaterial.new()
	var sh := Shader.new()
	sh.code = """
shader_type sky;

uniform sampler2D stars_tex : source_color, filter_linear_mipmap;
uniform float atmo : hint_range(0.0, 1.0) = 1.0;
uniform vec3 sun_direction = vec3(0.82, 0.33, -0.46);
// Local zenith at the vessel. The planet's spin axis is world +Y, so at the
// equator "up" is world +X -- using d.y for the gradient would tilt the whole
// sky sideways and put a seam across the middle of the screen.
uniform vec3 local_up = vec3(1.0, 0.0, 0.0);

void sky() {
	vec3 d = normalize(EYEDIR);

	// Equirectangular star lookup, matching the planet's UV convention.
	// Stars stay fixed to the inertial frame, so this uses world axes.
	float u = atan(d.x, -d.z) / (2.0 * PI) + 0.5;
	float v = acos(clamp(d.y, -1.0, 1.0)) / PI;
	vec3 stars = texture(stars_tex, vec2(u, v)).rgb;

	// Daytime sky: bright near the horizon, deep blue at the zenith.
	float h = clamp(dot(d, normalize(local_up)), -1.0, 1.0);
	vec3 zenith  = vec3(0.07, 0.22, 0.55);
	vec3 horizon = vec3(0.58, 0.72, 0.90);
	vec3 below   = vec3(0.10, 0.11, 0.13);
	vec3 sky_col = mix(horizon, zenith, pow(clamp(h, 0.0, 1.0), 0.55));
	sky_col = mix(below, sky_col, smoothstep(-0.10, 0.03, h));

	float sd = dot(d, normalize(sun_direction));
	vec3 sun = vec3(1.0, 0.96, 0.88)
		* (pow(max(sd, 0.0), 5000.0) * 14.0 + pow(max(sd, 0.0), 120.0) * 0.5 * atmo);

	COLOR = mix(stars, sky_col, atmo) + sun;
}
"""
	sky_mat.shader = sh
	var stars: Texture2D = load("res://assets/textures/stars.png")
	if stars:
		sky_mat.set_shader_parameter("stars_tex", stars)
	sky_mat.set_shader_parameter("sun_direction", SUN_DIR)
	sky_mat.set_shader_parameter("atmo", 1.0)
	sky.sky_material = sky_mat

	e.background_mode = Environment.BG_SKY
	e.sky = sky
	e.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	e.ambient_light_sky_contribution = 1.0
	e.ambient_light_energy = 0.75
	e.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	e.tonemap_white = 3.0
	e.glow_enabled = true
	e.glow_intensity = 0.55
	e.glow_bloom = 0.10
	e.glow_hdr_threshold = 1.05
	env.environment = e
	add_child(env)

	sun = DirectionalLight3D.new()
	sun.light_energy = 1.35
	sun.light_color = Color(1.0, 0.97, 0.92)
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 400.0
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
	add_child(sun)
	sun.look_at_from_position(Vector3.ZERO, -SUN_DIR, Vector3.UP)


func _build_planet() -> void:
	var planet_tex: Texture2D = load("res://assets/textures/planet_surface.png")
	var detail_tex: Texture2D = load("res://assets/textures/pad_concrete.png")

	# --- the globe -------------------------------------------------------
	planet = MeshInstance3D.new()
	planet.mesh = MeshFactory.planet_sphere()
	var pm := StandardMaterial3D.new()
	pm.albedo_texture = planet_tex
	pm.roughness = 0.95
	pm.metallic = 0.0
	pm.cull_mode = BaseMaterial3D.CULL_BACK
	planet.material_override = pm
	planet.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(planet)

	# --- high-detail cap under the launch site ---------------------------
	ground = MeshInstance3D.new()
	ground.mesh = MeshFactory.ground_cap(site_lat, site_lon)
	var gm := ShaderMaterial.new()
	var gs := Shader.new()
	gs.code = """
shader_type spatial;

uniform sampler2D planet_tex : source_color, filter_linear_mipmap;
uniform sampler2D detail_tex : source_color, filter_linear_mipmap;
uniform float detail_scale = 0.03;

varying vec3 local_pos;

void vertex() {
	local_pos = VERTEX;
}

void fragment() {
	vec3 base = texture(planet_tex, UV).rgb;

	// The planet map is ~1.8 km per texel, so near the pad it is useless on its
	// own. Blend in two octaves keyed off local metres and fade them out with
	// distance, where the map's own detail takes over again.
	vec2 lp = local_pos.xz;
	vec3 d1 = texture(detail_tex, lp * detail_scale).rgb;
	vec3 d2 = texture(detail_tex, lp * detail_scale * 0.07).rgb;
	float near = clamp(1.0 - length(lp) / 40000.0, 0.0, 1.0);
	vec3 det = mix(vec3(0.5), d1 * 0.55 + d2 * 0.45, near);

	ALBEDO = base * (0.60 + 0.85 * det);
	ROUGHNESS = 0.94;
	METALLIC = 0.0;
}
"""
	gm.shader = gs
	gm.set_shader_parameter("planet_tex", planet_tex)
	gm.set_shader_parameter("detail_tex", detail_tex)
	ground.material_override = gm
	ground.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(ground)


func _build_pad() -> void:
	var ps: PackedScene = load("res://assets/models/launchpad.glb")
	if ps == null:
		return
	pad = ps.instantiate()
	add_child(pad)


func _build_rocket() -> void:
	rocket = Node3D.new()
	add_child(rocket)

	var rs: PackedScene = load("res://assets/models/rocket.glb")
	if rs != null:
		var inst: Node = rs.instantiate()
		rocket.add_child(inst)
		for name in ["Stage1", "Stage2", "Capsule"]:
			var n: Node = inst.find_child(name, true, false)
			if n != null:
				stage_nodes[name] = n

	# --- exhaust plume ---------------------------------------------------
	plume = MeshInstance3D.new()
	plume.mesh = MeshFactory.plume_cone(0.62, 7.0)
	plume_mat = StandardMaterial3D.new()
	plume_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	plume_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	plume_mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	plume_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	plume_mat.albedo_color = Color(1.0, 0.62, 0.26, 0.85)
	plume_mat.emission_enabled = true
	plume_mat.emission = Color(1.0, 0.66, 0.30)
	plume_mat.emission_energy_multiplier = 6.0
	plume.material_override = plume_mat
	plume.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	rocket.add_child(plume)

	engine_light = OmniLight3D.new()
	engine_light.light_color = Color(1.0, 0.66, 0.34)
	engine_light.omni_range = 60.0
	engine_light.light_energy = 0.0
	rocket.add_child(engine_light)

	# Smoke trail. local_coords stays false so particles do NOT ride along with
	# the vehicle -- but under a floating origin the vehicle never moves in
	# render space, so they would simply pile up around it. _update_exhaust
	# fixes that by injecting the vehicle's own airspeed as a drift term, which
	# is what actually leaves a trail behind in this frame.
	exhaust = GPUParticles3D.new()
	exhaust.amount = 520
	exhaust.lifetime = 1.6
	exhaust.local_coords = false
	exhaust.explosiveness = 0.0
	exhaust.draw_order = GPUParticles3D.DRAW_ORDER_VIEW_DEPTH
	var pmat := ParticleProcessMaterial.new()
	pmat.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	pmat.emission_sphere_radius = 0.5
	pmat.direction = Vector3(0, -1, 0)
	pmat.spread = 7.0
	pmat.initial_velocity_min = 22.0
	pmat.initial_velocity_max = 46.0
	pmat.gravity = Vector3.ZERO
	pmat.damping_min = 0.0
	pmat.damping_max = 0.0
	pmat.scale_min = 0.8
	pmat.scale_max = 1.8
	var curve := Curve.new()
	curve.add_point(Vector2(0.0, 0.25))
	curve.add_point(Vector2(0.35, 1.0))
	curve.add_point(Vector2(1.0, 2.6))
	var ct := CurveTexture.new()
	ct.curve = curve
	pmat.scale_curve = ct
	var grad := Gradient.new()
	grad.set_color(0, Color(1.0, 0.78, 0.42, 0.85))
	grad.set_color(1, Color(0.22, 0.22, 0.24, 0.0))
	grad.add_point(0.25, Color(0.85, 0.45, 0.20, 0.6))
	var gt := GradientTexture1D.new()
	gt.gradient = grad
	pmat.color_ramp = gt
	exhaust.process_material = pmat

	var qm := QuadMesh.new()
	qm.size = Vector2(3.0, 3.0)
	var smat := StandardMaterial3D.new()
	smat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	smat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	smat.blend_mode = BaseMaterial3D.BLEND_MODE_MIX
	smat.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	smat.vertex_color_use_as_albedo = true
	smat.albedo_texture = load("res://assets/textures/smoke.png")
	smat.cull_mode = BaseMaterial3D.CULL_DISABLED
	qm.material = smat
	exhaust.draw_pass_1 = qm
	exhaust.emitting = false
	add_child(exhaust)


func _build_camera() -> void:
	camera = Camera3D.new()
	camera.fov = 62.0
	camera.near = 0.35
	camera.far = 4.0e6
	camera.current = true
	add_child(camera)


# ---------------------------------------------------------------------------
# Per-frame update
# ---------------------------------------------------------------------------
func update(v: Vessel, dt: float) -> void:
	var ship: Vec3d = v.state.r
	var shift := Vector3(-ship.x, -ship.y, -ship.z)   ## floating origin offset
	var spin: float = TAU / CelestialBody.SIDEREAL_PERIOD * v.mission_time

	# --- planet ----------------------------------------------------------
	planet.transform = Transform3D(Basis(Vector3.UP, spin), shift)

	# --- ground cap, planted at the (rotating) launch site ---------------
	var site_lon_now: float = site_lon + spin
	# The offset is differenced in Vec3d BEFORE it narrows to a Vector3. Written
	# the obvious way -- site_dir * RADIUS + shift, with both terms float32 and
	# both about 6.0e5 in magnitude -- the cancellation leaves a residue of order
	# one float32 ULP at that scale (0.0625 m). It shifts every frame as the
	# vehicle moves, and the pad and terrain visibly shudder against the rocket.
	# Doing the subtraction in double first makes it exact to microns.
	var site_rel: Vector3 = _site_offset(site_lon_now, ship)
	var surf: Basis = MeshFactory.surface_basis(site_lat, site_lon_now)
	ground.transform = Transform3D(surf, site_rel)
	if pad:
		pad.transform = Transform3D(surf, site_rel)

	# --- vessel ----------------------------------------------------------
	var q := Quaternion(v.state.qx, v.state.qy, v.state.qz, v.state.qw).normalized()
	var rb := Basis(q)
	rocket.transform = Transform3D(rb, Vector3.ZERO)

	if stage_nodes.has("Stage1"):
		(stage_nodes["Stage1"] as Node3D).visible = v.stage_index == 0

	_update_exhaust(v, rb)
	_update_debris(rb, dt)

	# --- sky fade with altitude -----------------------------------------
	var alt: float = v.altitude()
	var atmo: float = pow(clampf(CelestialBody.pressure_ratio(alt), 0.0, 1.0), 0.35)
	sky_mat.set_shader_parameter("atmo", atmo)
	var up_local: Vec3d = CelestialBody.up_at(ship)
	sky_mat.set_shader_parameter("local_up",
		Vector3(up_local.x, up_local.y, up_local.z))
	if env and env.environment:
		env.environment.ambient_light_energy = lerpf(0.18, 0.75, atmo)

	_update_camera(v, rb, dt)


## Launch-site position relative to the vessel, in render space.
##
## Both endpoints sit ~6.0e5 m from the planet centre while their difference is
## metres, so the subtraction is done in double precision and only the small
## result is narrowed to float32.
func _site_offset(lon_now: float, ship: Vec3d) -> Vector3:
	var d: Vec3d = MeshFactory.dir_from_latlon_d(site_lat, lon_now)
	var rel: Vec3d = d.mul(CelestialBody.RADIUS).sub(ship)
	return Vector3(rel.x, rel.y, rel.z)


func _update_exhaust(v: Vessel, rb: Basis) -> void:
	var stage: Dictionary = v.active_stage()
	var lit: bool = not stage.is_empty() and v.throttle > 0.01 and v.state.fuel > 0.0 \
		and v.engine_enabled
	var nozzle_y: float = stage["y_thrust"] - 0.45 if not stage.is_empty() else 0.0
	var nozzle: Vector3 = rb * Vector3(0.0, nozzle_y, 0.0)

	plume.visible = lit
	engine_light.position = nozzle
	exhaust.position = nozzle

	if not lit:
		engine_light.light_energy = 0.0
		exhaust.emitting = false
		return

	# A real plume expands as ambient pressure drops -- under-expanded at sea
	# level, blooming into a wide bell in vacuum.
	var p_ratio: float = CelestialBody.pressure_ratio(v.altitude())
	var bloom: float = 1.0 + 2.4 * (1.0 - p_ratio)
	var t: float = clampf(v.throttle, 0.0, 1.0)

	plume.transform = Transform3D(
		Basis.IDENTITY.scaled(Vector3(bloom, t * (0.55 + 0.75 * bloom), bloom)),
		Vector3(0.0, nozzle_y, 0.0))
	plume_mat.albedo_color = Color(1.0, 0.62, 0.26, 0.35 + 0.5 * t)
	engine_light.light_energy = 5.5 * t

	# Thin air carries no visible smoke; above ~28 km only the plume cone shows.
	var dens: float = clampf(CelestialBody.density(v.altitude()) / 1.225, 0.0, 1.0)
	var pm := exhaust.process_material as ParticleProcessMaterial
	if dens < 0.02:
		exhaust.emitting = false
		return
	exhaust.emitting = true
	exhaust.amount_ratio = clampf(t, 0.15, 1.0)
	pm.scale_max = lerpf(0.9, 2.0, dens)

	# Emission velocity = exhaust down the nozzle, PLUS the negative of the
	# vehicle's airspeed. In render space the vehicle is pinned to the origin
	# and the air streams past it, so this second term is what makes the trail
	# fall away behind instead of accumulating on top of the rocket.
	var sv: Vec3d = v.surface_velocity()
	var drift := Vector3(-sv.x, -sv.y, -sv.z)
	var jet: Vector3 = -rb.y * lerpf(30.0, 60.0, t)
	var total: Vector3 = jet + drift
	var speed: float = total.length()
	if speed > 0.5:
		pm.direction = total / speed
		pm.initial_velocity_min = speed * 0.88
		pm.initial_velocity_max = speed * 1.12
		pm.spread = lerpf(9.0, 2.5, clampf(drift.length() / 300.0, 0.0, 1.0))

	# Generous bounds: the trail can stretch hundreds of metres downrange.
	exhaust.visibility_aabb = AABB(Vector3(-900, -900, -900), Vector3(1800, 1800, 1800))


## When a stage is dropped, leave a copy of it behind for a few seconds so the
## separation reads visually. It only has to look right, not fly right.
func spawn_debris(v: Vessel, rb: Basis) -> void:
	if debris:
		debris.queue_free()
	if not stage_nodes.has("Stage1"):
		return
	var src: Node3D = stage_nodes["Stage1"]
	debris = src.duplicate()
	debris.visible = true
	add_child(debris)
	debris.transform = Transform3D(rb, Vector3.ZERO)
	debris_age = 0.0


func _update_debris(rb: Basis, dt: float) -> void:
	if debris == null:
		return
	debris_age += dt
	if debris_age > 14.0:
		debris.queue_free()
		debris = null
		return
	# Drift straight back along the vehicle's axis and tumble slowly.
	var back: Vector3 = -rb.y * (2.2 * debris_age + 0.6 * debris_age * debris_age)
	var tumble := Basis(Vector3(0.2, 0.1, 0.97).normalized(), debris_age * 0.55)
	debris.transform = Transform3D(tumble * rb, back)


func _update_camera(v: Vessel, rb: Basis, dt: float) -> void:
	var focus: Vector3 = rb * Vector3(0.0, 6.0, 0.0)
	var up: Vector3 = Vector3(v.state.r.x, v.state.r.y, v.state.r.z).normalized()
	var want: Vector3

	match cam_mode:
		CAM_CHASE:
			var sv: Vec3d = v.surface_velocity()
			var dir: Vector3 = Vector3(sv.x, sv.y, sv.z)
			if dir.length() < 5.0:
				dir = -rb.y * 10.0
			dir = dir.normalized()
			want = focus - dir * cam_dist + up * (cam_dist * 0.22)
		CAM_PAD:
			var spin: float = TAU / CelestialBody.SIDEREAL_PERIOD * v.mission_time
			# This mode runs unsmoothed (k = 1.0 below), so an error here lands
			# straight in camera.position, and look_at converts it into angular
			# jitter -- the worst place in this file to lose precision.
			var surf: Basis = MeshFactory.surface_basis(site_lat, site_lon + spin)
			want = _site_offset(site_lon + spin, v.state.r) + surf * Vector3(-14.0, 9.0, 30.0)
		_:
			var oy := Basis(Vector3.UP, cam_yaw)
			var offset: Vector3 = Vector3(0.0, sin(cam_pitch), cos(cam_pitch)) * cam_dist
			# Keep "up" in the shot aligned with the local vertical.
			var east: Vector3 = Vector3.UP.cross(up).normalized()
			if east.length() < 0.5:
				east = Vector3(1, 0, 0)
			var north: Vector3 = up.cross(east).normalized()
			var local := Basis()
			local.x = north
			local.y = up
			local.z = east
			want = focus + local * (oy * offset)

	# Critically-damped follow keeps the camera from snapping on stage events.
	var k: float = 1.0 - exp(-dt * 12.0)
	if cam_mode == CAM_PAD:
		k = 1.0
	_cam_pos_smoothed = _cam_pos_smoothed.lerp(want, k)
	camera.position = _cam_pos_smoothed
	camera.look_at(focus, up)


func cycle_camera() -> void:
	cam_mode = (cam_mode + 1) % 3
	_cam_pos_smoothed = camera.position


func orbit_camera(dyaw: float, dpitch: float) -> void:
	cam_yaw = wrapf(cam_yaw + dyaw, -PI, PI)
	cam_pitch = clampf(cam_pitch + dpitch, -1.3, 1.3)


func zoom_camera(factor: float) -> void:
	cam_dist = clampf(cam_dist * factor, 12.0, 600.0)
