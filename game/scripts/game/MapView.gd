class_name MapView
extends Node3D

## Orbital map. Everything is drawn at 1:MAP_SCALE around the planet's centre,
## so the whole conic fits on screen. The trajectory is the *actual* conic
## implied by the current state vector -- it is sampled from the classical
## elements, not from a numerically forward-integrated trail, so it shows where
## the vessel will really go if nothing else fires.

const MAP_SCALE: float = 1.0 / 20000.0     ## planet becomes 30 units across
const PLANET_R: float = CelestialBody.RADIUS * MAP_SCALE
const ATMO_R: float = (CelestialBody.RADIUS + CelestialBody.ATMO_TOP) * MAP_SCALE

var camera: Camera3D
var planet: MeshInstance3D
var atmo: MeshInstance3D
var orbit_line: MeshInstance3D
var orbit_mesh: ImmediateMesh
var ship: MeshInstance3D
var ap_marker: MeshInstance3D
var pe_marker: MeshInstance3D
var equator: MeshInstance3D

var cam_yaw: float = 0.9
var cam_pitch: float = 0.55
var cam_dist: float = 108.0


func build() -> void:
	var e := WorldEnvironment.new()
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.012, 0.017, 0.030)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.42, 0.48, 0.62)
	env.ambient_light_energy = 1.0
	env.glow_enabled = true
	env.glow_intensity = 0.5
	e.environment = env
	add_child(e)

	var sun := DirectionalLight3D.new()
	sun.light_energy = 1.1
	add_child(sun)
	sun.look_at_from_position(Vector3.ZERO, -Vector3(0.82, 0.33, -0.46), Vector3.UP)

	planet = MeshInstance3D.new()
	planet.mesh = MeshFactory.planet_sphere(PLANET_R, 96, 48)
	var pm := StandardMaterial3D.new()
	pm.albedo_texture = load("res://assets/textures/planet_surface.png")
	pm.roughness = 0.95
	planet.material_override = pm
	add_child(planet)

	# Translucent shell marking the top of the atmosphere: below this line an
	# orbit will decay, which is exactly the thing the player needs to see.
	atmo = MeshInstance3D.new()
	atmo.mesh = MeshFactory.planet_sphere(ATMO_R, 64, 32)
	var am := StandardMaterial3D.new()
	am.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	am.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	am.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	am.albedo_color = Color(0.30, 0.60, 1.0, 0.10)
	am.cull_mode = BaseMaterial3D.CULL_FRONT
	atmo.material_override = am
	add_child(atmo)

	equator = MeshInstance3D.new()
	equator.mesh = MeshFactory.ring(PLANET_R * 1.002)
	equator.material_override = _line_material(Color(0.55, 0.70, 0.95, 0.30))
	add_child(equator)

	orbit_mesh = ImmediateMesh.new()
	orbit_line = MeshInstance3D.new()
	orbit_line.mesh = orbit_mesh
	orbit_line.material_override = _line_material(Color(0.42, 1.0, 0.72, 1.0))
	add_child(orbit_line)

	ship = _marker(0.6, Color(1.0, 0.95, 0.55))
	ap_marker = _marker(0.42, Color(0.45, 0.85, 1.0))
	pe_marker = _marker(0.42, Color(1.0, 0.55, 0.45))

	camera = Camera3D.new()
	camera.fov = 55.0
	camera.near = 0.1
	camera.far = 20000.0
	add_child(camera)


func _line_material(c: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.albedo_color = c
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.vertex_color_use_as_albedo = false
	m.emission_enabled = true
	m.emission = Color(c.r, c.g, c.b)
	m.emission_energy_multiplier = 2.0
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	return m


func _marker(size: float, c: Color) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var sm := SphereMesh.new()
	sm.radius = size
	sm.height = size * 2.0
	sm.radial_segments = 12
	sm.rings = 8
	mi.mesh = sm
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.albedo_color = c
	m.emission_enabled = true
	m.emission = Color(c.r, c.g, c.b)
	m.emission_energy_multiplier = 3.0
	mi.material_override = m
	add_child(mi)
	return mi


# ---------------------------------------------------------------------------
func update(v: Vessel) -> void:
	var spin: float = TAU / CelestialBody.SIDEREAL_PERIOD * v.mission_time
	planet.transform = Transform3D(Basis(Vector3.UP, spin), Vector3.ZERO)

	var el: Orbit.Elements = v.orbit()
	_draw_orbit(el)

	ship.position = _to_map(v.state.r)
	ship.visible = true

	if el.closed:
		var pa: Vec3d = Orbit.position_at_true_anomaly(el, PI)
		var pp: Vec3d = Orbit.position_at_true_anomaly(el, 0.0)
		ap_marker.visible = pa != null
		pe_marker.visible = pp != null
		if pa != null:
			ap_marker.position = _to_map(pa)
		if pp != null:
			pe_marker.position = _to_map(pp)
	else:
		ap_marker.visible = false
		var pp2: Vec3d = Orbit.position_at_true_anomaly(el, 0.0)
		pe_marker.visible = pp2 != null
		if pp2 != null:
			pe_marker.position = _to_map(pp2)

	_update_camera()


static func _to_map(p: Vec3d) -> Vector3:
	return Vector3(p.x * MAP_SCALE, p.y * MAP_SCALE, p.z * MAP_SCALE)


func _draw_orbit(el: Orbit.Elements) -> void:
	orbit_mesh.clear_surfaces()
	if not el.is_valid():
		return
	var pts: Array = Orbit.sample(el, 256, 6.0e7)
	if pts.size() < 2:
		return
	orbit_mesh.surface_begin(Mesh.PRIMITIVE_LINE_STRIP)
	for p in pts:
		orbit_mesh.surface_add_vertex(_to_map(p))
	orbit_mesh.surface_end()

	# Green when the periapsis clears the atmosphere, amber when it does not.
	var safe: bool = el.closed and el.periapsis > CelestialBody.ATMO_TOP
	var c: Color = Color(0.42, 1.0, 0.72) if safe else Color(1.0, 0.72, 0.32)
	var m: StandardMaterial3D = orbit_line.material_override
	m.albedo_color = c
	m.emission = c


func _update_camera() -> void:
	var dir := Vector3(
		cos(cam_pitch) * sin(cam_yaw),
		sin(cam_pitch),
		cos(cam_pitch) * cos(cam_yaw))
	camera.position = dir * cam_dist
	camera.look_at(Vector3.ZERO, Vector3.UP)


func orbit_camera(dyaw: float, dpitch: float) -> void:
	cam_yaw = wrapf(cam_yaw + dyaw, -PI, PI)
	cam_pitch = clampf(cam_pitch + dpitch, -1.45, 1.45)


func zoom_camera(factor: float) -> void:
	cam_dist = clampf(cam_dist * factor, 34.0, 1200.0)


## Frame the whole orbit when the map is opened.
func fit_to(el: Orbit.Elements) -> void:
	var r: float = PLANET_R * 1.8
	if el.is_valid() and el.closed:
		r = maxf(r, el.apoapsis_r * MAP_SCALE * 2.4)
	cam_dist = clampf(r, 34.0, 1200.0)
