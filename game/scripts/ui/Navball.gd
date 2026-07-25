class_name Navball
extends SubViewportContainer

## The navball: a sphere fixed to the LOCAL HORIZON, viewed from the vehicle.
## Whatever sits at the centre of the ball is the direction the nose points.
##
## Orientation maths. Let
##     S = surface basis at the vessel  (columns: north, up, east)
##     B = vessel body basis            (columns: body X, Y, Z)
##     V = body -> view mapping         (nose to the viewer, body X screen-up)
## A direction given in surface coordinates has body coordinates B^T S d, so the
## ball node's basis is  R = V B^T S.  On the pad B == S and R collapses to V,
## which puts the ball's zenith at the centre -- exactly right for a rocket
## standing vertical.

const BALL_RADIUS: float = 1.0
const VIEW_SIZE: int = 240

var viewport: SubViewport
var ball: MeshInstance3D
var cam: Camera3D
var markers: Control

var _icons: Dictionary = {}
var _marker_dirs: Dictionary = {}

## Body -> view: body +Y (nose) to +Z (toward the camera), body +X to screen up,
## body +Z to screen right. Right-handed, so the ball does not mirror.
static func view_basis() -> Basis:
	var v := Basis()
	v.x = Vector3(0.0, 1.0, 0.0)
	v.y = Vector3(0.0, 0.0, 1.0)
	v.z = Vector3(1.0, 0.0, 0.0)
	return v


func build() -> void:
	custom_minimum_size = Vector2(VIEW_SIZE, VIEW_SIZE)
	stretch = true
	mouse_filter = Control.MOUSE_FILTER_IGNORE

	viewport = SubViewport.new()
	viewport.size = Vector2i(VIEW_SIZE, VIEW_SIZE)
	# Without its own World3D a SubViewport shares the parent's, so this camera
	# would render the game scene -- the launch tower and terrain -- in behind
	# the ball, because the vessel sits at the scene origin too.
	viewport.own_world_3d = true
	viewport.transparent_bg = true
	viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	viewport.msaa_3d = Viewport.MSAA_4X
	add_child(viewport)

	var world := Node3D.new()
	viewport.add_child(world)

	# No WorldEnvironment here on purpose: the ball material is unshaded, so it
	# needs no lighting, and a BG_CANVAS environment would composite the game's
	# own 2D canvas in behind the sphere as an opaque backdrop.
	ball = MeshInstance3D.new()
	ball.mesh = _ball_mesh()
	var m := StandardMaterial3D.new()
	m.albedo_texture = load("res://assets/textures/navball.png")
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	ball.material_override = m
	world.add_child(ball)

	cam = Camera3D.new()
	cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	cam.size = 2.14                       ## a little larger than the ball
	cam.near = 0.01
	cam.far = 10.0
	# Default orientation already looks down -Z, straight at the ball, and
	# look_at() is unavailable until the node is inside the tree.
	cam.position = Vector3(0.0, 0.0, 4.0)
	cam.current = true
	world.add_child(cam)

	markers = Control.new()
	markers.set_anchors_preset(Control.PRESET_FULL_RECT)
	markers.mouse_filter = Control.MOUSE_FILTER_IGNORE
	markers.draw.connect(_draw_markers)
	add_child(markers)

	for key in ["prograde", "retrograde", "target", "radial"]:
		_icons[key] = load("res://assets/textures/m_%s.png" % key)


## Sphere whose UVs are (heading / 2pi, (90 - pitch) / 180), matching the
## navball texture: +X is north, +Y is up, +Z is east.
func _ball_mesh() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var rings: int = 64
	var segs: int = 128
	for i in range(rings + 1):
		var v: float = float(i) / float(rings)
		var pitch: float = PI * 0.5 - v * PI
		for j in range(segs + 1):
			var u: float = float(j) / float(segs)
			var hdg: float = u * TAU
			var d := Vector3(cos(pitch) * cos(hdg), sin(pitch), cos(pitch) * sin(hdg))
			st.set_normal(d)
			st.set_uv(Vector2(u, v))
			st.add_vertex(d * BALL_RADIUS)
	var row: int = segs + 1
	for i in range(rings):
		for j in range(segs):
			var a: int = i * row + j
			var b: int = a + 1
			var c: int = a + row
			var dd: int = c + 1
			st.add_index(a); st.add_index(c); st.add_index(b)
			st.add_index(b); st.add_index(c); st.add_index(dd)
	st.generate_tangents()
	return st.commit()


# ---------------------------------------------------------------------------
func update_from(v: Vessel, sas_target: Vec3d) -> void:
	var r: Vec3d = v.state.r
	var s_north: Vec3d = CelestialBody.north_at(r)
	var s_up: Vec3d = CelestialBody.up_at(r)
	var s_east: Vec3d = CelestialBody.east_at(r)

	var s := Basis()
	s.x = Vector3(s_north.x, s_north.y, s_north.z)
	s.y = Vector3(s_up.x, s_up.y, s_up.z)
	s.z = Vector3(s_east.x, s_east.y, s_east.z)

	var q := Quaternion(v.state.qx, v.state.qy, v.state.qz, v.state.qw).normalized()
	var b := Basis(q)

	ball.transform = Transform3D(view_basis() * b.transposed() * s, Vector3.ZERO)

	# Markers: take a world direction into view space with V * B^T.
	var to_view: Basis = view_basis() * b.transposed()
	_marker_dirs.clear()
	var pro: Vec3d = v.surface_velocity() if v.altitude() < CelestialBody.ATMO_TOP \
		else v.state.v
	if pro.length() > 0.5:
		var p: Vec3d = pro.normalized()
		_marker_dirs["prograde"] = to_view * Vector3(p.x, p.y, p.z)
		_marker_dirs["retrograde"] = to_view * Vector3(-p.x, -p.y, -p.z)
	_marker_dirs["radial"] = to_view * Vector3(s_up.x, s_up.y, s_up.z)
	if sas_target != null and sas_target.length() > 0.5:
		var t: Vec3d = sas_target.normalized()
		_marker_dirs["target"] = to_view * Vector3(t.x, t.y, t.z)
	markers.queue_redraw()


func _draw_markers() -> void:
	var c: Vector2 = markers.size * 0.5
	var radius: float = markers.size.x * 0.5 * (BALL_RADIUS / (cam.size * 0.5))
	for key in _marker_dirs.keys():
		var d: Vector3 = _marker_dirs[key]
		var tex: Texture2D = _icons.get(key)
		if tex == null:
			continue
		var front: bool = d.z >= 0.0
		var pos: Vector2 = c + Vector2(d.x, -d.y) * radius
		var size := Vector2(34, 34)
		var col := Color(1, 1, 1, 1.0) if front else Color(1, 1, 1, 0.28)
		markers.draw_texture_rect(tex, Rect2(pos - size * 0.5, size), false, col)

	# Fixed centre reticle: this is where the nose points.
	markers.draw_line(c - Vector2(16, 0), c - Vector2(5, 0), Color(1, 1, 1, 0.9), 2.0)
	markers.draw_line(c + Vector2(5, 0), c + Vector2(16, 0), Color(1, 1, 1, 0.9), 2.0)
	markers.draw_line(c - Vector2(0, 16), c - Vector2(0, 5), Color(1, 1, 1, 0.9), 2.0)
	markers.draw_line(c + Vector2(0, 5), c + Vector2(0, 16), Color(1, 1, 1, 0.9), 2.0)
	markers.draw_arc(c, radius + 3.0, 0.0, TAU, 96, Color(0.72, 0.80, 0.92, 0.85), 3.0)
