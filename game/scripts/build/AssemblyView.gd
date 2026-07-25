class_name AssemblyView
extends Node3D

## The 3D half of the rocket-assembly screen: the vehicle the player is building,
## drawn live from VehicleDesign.layout().
##
## Everything here is PROCEDURAL, sized from each part's own radius and length --
## a cylinder for a tank, a taper for a nose or a capsule, a flared bell for an
## engine, one blade per fin. The baked rocket.glb the flight view uses is a
## single fixed shape and cannot represent an arbitrary stack, so nothing is
## reused from it. A whole vehicle is a couple of dozen primitives, which is
## cheap enough that every edit simply rebuilds the lot rather than patching it.
##
## The datum is VehicleDesign's, which is VesselConfig's: +Y along the stack,
## y = 0 at the base of the bottom stage's first stacked part, engines hanging
## below that at negative y. Nothing is scaled, so a metre on screen is a metre
## in the mass model -- which is what makes the marker rings below meaningful.
##
## Three things are drawn that are not parts, because they are what the player is
## really steering the design towards:
##
##   * a white ring at the centre of mass and a blue one at the centre of
##     pressure. The static margin the validator blocks a launch over is exactly
##     the gap between them, and it is far easier to see than to read.
##   * a dim ring at each stage seam, so "where does stage 1 end" is answered on
##     the vehicle and not only in the list.
##
## This node renders and nothing else: it owns no design state, mutates nothing,
## and its only input handling is the orbit/zoom camera. AssemblyHud owns the
## VehicleDesign and pushes it here.

# ---- geometry -------------------------------------------------------------
const SEGMENTS: int = 24                  ## radial segments on every body
const NOSE_TIP_R: float = 0.02            ## a true zero radius is a degenerate ring
const FIN_THICKNESS: float = 0.06
const DECOUPLER_INSET: float = 0.94       ## narrower than its neighbours, so the seam reads
const ENGINE_THROAT: float = 0.38         ## fraction of the exit radius
const CAPSULE_TOP: float = 0.44
const MIN_FIN_SPAN: float = 0.15
const PAD_THICKNESS: float = 0.12

# ---- camera ---------------------------------------------------------------
const CAM_MIN_DIST: float = 4.0
const CAM_MAX_DIST: float = 320.0
const CAM_PITCH_LIMIT: float = 1.42
const CAM_FIT: float = 1.85               ## stack lengths of distance when framing

# ---- palette --------------------------------------------------------------
## Cool greys under one warm key light. The accent is HUD's own, so a part
## highlighted out here is the same blue as its row in AssemblyHud -- the two
## halves of the screen must never disagree about what is selected.
const COL_TANK := Color(0.80, 0.82, 0.86)
const COL_NOSE := Color(0.88, 0.90, 0.94)
const COL_ENGINE := Color(0.26, 0.27, 0.30)
const COL_SEAM := Color(0.40, 0.42, 0.47)
const COL_FIN := Color(0.34, 0.36, 0.40)
const COL_PAD := Color(0.06, 0.07, 0.08)
const COL_SELECTED := HUD.ACCENT
const COL_COM := Color(1.0, 1.0, 1.0, 0.85)
const COL_COP := HUD.ACCENT
const COL_SEAM_RING := Color(1.0, 1.0, 1.0, 0.20)
const COL_PAD_RING := Color(1.0, 1.0, 1.0, 0.12)
const BG := Color(0.012, 0.017, 0.030)

## Directions TOWARD each light, matching FlightView's look_at_from_position idiom.
const KEY_DIR := Vector3(0.58, 0.62, 0.52)
const FILL_DIR := Vector3(-0.66, 0.34, -0.48)

var camera: Camera3D
var cam_yaw: float = 0.72
var cam_pitch: float = 0.14
var cam_dist: float = 26.0

var _design: VehicleDesign = null
var _parts_root: Node3D
var _seam_root: Node3D
var _pad: MeshInstance3D
var _pad_ring: MeshInstance3D
var _com_ring: MeshInstance3D
var _cop_ring: MeshInstance3D
var _key_light: DirectionalLight3D
var _fill_light: DirectionalLight3D

var _mats: Dictionary = {}
var _mat_selected: StandardMaterial3D
var _mat_pad: StandardMaterial3D

## One entry per placed part: { stage, index, cat, nodes }. A fin set is several
## nodes for one part, which is why `nodes` is an array rather than a node.
var _part_nodes: Array = []
var _sel_stage: int = -1
var _sel_index: int = -1

var _target: Vector3 = Vector3(0.0, 6.0, 0.0)
var _dragging: bool = false

## Until the player zooms, the camera keeps itself fitted to the stack -- a
## vehicle that grows from 8 m to 27 m must not walk out of frame while being
## built. Once they have zoomed it is their camera, and only FRAME takes it back.
var _user_zoomed: bool = false


# ---------------------------------------------------------------------------
# Construction
# ---------------------------------------------------------------------------
## Must be called with the node already inside the tree: the lights are aimed
## with look_at_from_position(), which needs a global transform.
func build() -> void:
	_build_environment()
	_build_materials()
	_build_pad()

	_parts_root = Node3D.new()
	add_child(_parts_root)
	_seam_root = Node3D.new()
	add_child(_seam_root)

	_com_ring = _new_ring(COL_COM)
	add_child(_com_ring)
	_cop_ring = _new_ring(COL_COP)
	add_child(_cop_ring)
	_com_ring.visible = false
	_cop_ring.visible = false

	_build_camera()
	_update_camera()


func _build_environment() -> void:
	var holder := WorldEnvironment.new()
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = BG
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.44, 0.50, 0.64)
	env.ambient_light_energy = 0.60
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	env.tonemap_white = 3.0
	env.glow_enabled = true
	env.glow_intensity = 0.30
	env.glow_bloom = 0.04
	env.glow_hdr_threshold = 1.15
	holder.environment = env
	add_child(holder)

	# Key plus fill. With a single light the shadowed half of every cylinder
	# falls to the background colour and the silhouette stops reading at all,
	# which matters more here than in flight: this screen IS the silhouette.
	_key_light = DirectionalLight3D.new()
	_key_light.light_energy = 1.20
	_key_light.light_color = Color(1.0, 0.98, 0.94)
	_key_light.shadow_enabled = true
	_key_light.directional_shadow_max_distance = 140.0
	add_child(_key_light)
	_key_light.look_at_from_position(Vector3.ZERO, -KEY_DIR, Vector3.UP)

	_fill_light = DirectionalLight3D.new()
	_fill_light.light_energy = 0.34
	_fill_light.light_color = Color(0.72, 0.80, 1.0)
	_fill_light.shadow_enabled = false
	add_child(_fill_light)
	_fill_light.look_at_from_position(Vector3.ZERO, -FILL_DIR, Vector3.UP)


func _build_materials() -> void:
	_mats[PartCatalogue.Category.TANK] = _body_material(COL_TANK, 0.38, 0.45)
	_mats[PartCatalogue.Category.ENGINE] = _body_material(COL_ENGINE, 0.30, 0.80)
	_mats[PartCatalogue.Category.DECOUPLER] = _body_material(COL_SEAM, 0.55, 0.35)
	_mats[PartCatalogue.Category.CAPSULE] = _body_material(COL_NOSE, 0.34, 0.55)
	_mats[PartCatalogue.Category.NOSE] = _body_material(COL_NOSE, 0.34, 0.40)
	_mats[PartCatalogue.Category.FIN] = _body_material(COL_FIN, 0.45, 0.40)

	# The selection glows faintly rather than merely changing colour, so it still
	# reads on the side of the vehicle the key light does not reach.
	_mat_selected = _body_material(COL_SELECTED, 0.30, 0.20)
	_mat_selected.emission_enabled = true
	_mat_selected.emission = COL_SELECTED
	_mat_selected.emission_energy_multiplier = 0.60

	_mat_pad = _body_material(COL_PAD, 0.92, 0.0)


func _body_material(c: Color, rough: float, metal: float) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = c
	m.roughness = rough
	m.metallic = metal
	m.metallic_specular = 0.42
	return m


## Unshaded emissive line material, as MapView uses for its orbit conic.
func _line_material(c: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.albedo_color = c
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.emission_enabled = true
	m.emission = Color(c.r, c.g, c.b)
	m.emission_energy_multiplier = 1.8
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	return m


## A unit-radius ring in the XZ plane. Everything that needs one scales the node
## instead of rebuilding the mesh.
func _new_ring(c: Color) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = MeshFactory.ring(1.0, 72)
	mi.material_override = _line_material(c)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return mi


func _build_pad() -> void:
	# Unit radius, so the pad tracks the vehicle's girth through its scale.
	var cm := CylinderMesh.new()
	cm.top_radius = 1.0
	cm.bottom_radius = 1.0
	cm.height = PAD_THICKNESS
	cm.radial_segments = 48
	cm.rings = 1
	_pad = MeshInstance3D.new()
	_pad.mesh = cm
	_pad.material_override = _mat_pad
	add_child(_pad)

	_pad_ring = _new_ring(COL_PAD_RING)
	add_child(_pad_ring)


func _build_camera() -> void:
	camera = Camera3D.new()
	camera.fov = 48.0
	camera.near = 0.05
	camera.far = 4000.0
	camera.current = true
	add_child(camera)


# ---------------------------------------------------------------------------
# The design
# ---------------------------------------------------------------------------
## Point the view at a design and draw it. `frame` refits the camera, which is
## right when the vehicle is swapped wholesale and wrong on every keystroke --
## AssemblyHud passes false while editing so the player's own zoom survives.
func set_design(d: VehicleDesign, frame: bool = true) -> void:
	_design = d
	sync()
	if frame:
		frame_vehicle()


## Redraw the vehicle from the design as it stands now. Safe to call as often as
## the design changes; a rebuild is a couple of dozen primitives.
func sync() -> void:
	_rebuild()
	_update_camera()


## Which part is highlighted. Indices are the design's own (stage, index), and an
## index of -1 -- AssemblyHud's "the stage itself" cursor -- highlights nothing,
## which is the honest answer.
func set_selection(stage: int, index: int) -> void:
	_sel_stage = stage
	_sel_index = index
	_apply_materials()


func _rebuild() -> void:
	_free_children(_parts_root)
	_free_children(_seam_root)
	_part_nodes.clear()

	var items: Array = []
	if _design != null:
		items = _design.layout()

	for it in items:
		var item: Dictionary = it
		_part_nodes.append({
			"stage": int(item["stage"]),
			"index": int(item["index"]),
			"cat": int(item["category"]),
			"nodes": _build_part(item),
		})

	_apply_materials()
	_place_furniture(items)


## Detached before being freed, not merely queued: a second rebuild in the same
## frame would otherwise still find the old nodes among the children.
func _free_children(n: Node) -> void:
	for c in n.get_children():
		n.remove_child(c)
		c.queue_free()


## The primitives for one placed part, already parented. Every dimension comes
## from the layout entry, so the shape on screen is the shape the mass and aero
## model integrate over.
func _build_part(it: Dictionary) -> Array:
	var cat: int = int(it["category"])
	var r: float = maxf(float(it["radius"]), 0.05)
	var h: float = maxf(float(it["length"]), 0.05)
	var y_mid: float = (float(it["y_bottom"]) + float(it["y_top"])) * 0.5
	var out: Array = []

	match cat:
		PartCatalogue.Category.FIN:
			out = _build_fins(it, r, h, y_mid)
		PartCatalogue.Category.ENGINE:
			# Throat at the mounting plane, exit at the bottom: the bell flares
			# downward, and its lowest point is the y_bottom the pad sits under.
			out.append(_cyl(r * ENGINE_THROAT, r, h, y_mid))
		PartCatalogue.Category.NOSE:
			out.append(_cyl(NOSE_TIP_R, r, h, y_mid))
		PartCatalogue.Category.CAPSULE:
			out.append(_cyl(r * CAPSULE_TOP, r, h, y_mid))
		PartCatalogue.Category.DECOUPLER:
			out.append(_cyl(r * DECOUPLER_INSET, r * DECOUPLER_INSET, h, y_mid))
		_:
			out.append(_cyl(r, r, h, y_mid))
	return out


func _cyl(top_r: float, bottom_r: float, h: float, y: float) -> MeshInstance3D:
	var cm := CylinderMesh.new()
	cm.top_radius = top_r
	cm.bottom_radius = bottom_r
	cm.height = h
	cm.radial_segments = SEGMENTS
	cm.rings = 1
	var mi := MeshInstance3D.new()
	mi.mesh = cm
	mi.position = Vector3(0.0, y, 0.0)
	_parts_root.add_child(mi)
	return mi


func _build_fins(it: Dictionary, r: float, chord: float, y_mid: float) -> Array:
	var p: Dictionary = PartCatalogue.get_part(it["part_id"])
	var n: int = maxi(int(p["fin_count"]), 1)
	# Span is derived, not invented: fin_area is the whole SET's planform, so one
	# blade is area/n over its root chord. Any other span would put a fin on
	# screen that is not the fin the aero terms are computed from.
	var span: float = maxf(float(p["fin_area"]) / float(n) / chord, MIN_FIN_SPAN)
	var out: Array = []
	for k in range(n):
		var th: float = TAU * float(k) / float(n)
		var bm := BoxMesh.new()
		bm.size = Vector3(span, chord, FIN_THICKNESS)
		var mi := MeshInstance3D.new()
		mi.mesh = bm
		# Basis(UP, th) sends local +X to (cos th, 0, -sin th), so the blade is
		# placed along that same direction and grows outward from the body.
		var arm: Vector3 = Vector3(cos(th), 0.0, -sin(th)) * (r + span * 0.5)
		mi.transform = Transform3D(Basis(Vector3.UP, th), arm + Vector3(0.0, y_mid, 0.0))
		_parts_root.add_child(mi)
		out.append(mi)
	return out


func _apply_materials() -> void:
	for e in _part_nodes:
		var entry: Dictionary = e
		var sel: bool = int(entry["stage"]) == _sel_stage \
			and int(entry["index"]) == _sel_index
		var m: Material = _mat_selected if sel else _material_for(int(entry["cat"]))
		for n in entry["nodes"]:
			var mi: MeshInstance3D = n
			mi.material_override = m


func _material_for(cat: int) -> StandardMaterial3D:
	return _mats.get(cat, _mats[PartCatalogue.Category.TANK])


# ---------------------------------------------------------------------------
# Pad, markers and stage seams
# ---------------------------------------------------------------------------
## Everything that is not a part. This also recentres the camera's aim point, so
## the vehicle stays framed as it grows without the distance being reset under
## the player.
func _place_furniture(items: Array) -> void:
	var ext: Dictionary = {"bottom": 0.0, "top": 0.0, "length": 0.0}
	if _design != null and not items.is_empty():
		ext = _design.stack_extent(0, items)

	var max_r: float = 0.5
	for it in items:
		var item: Dictionary = it
		max_r = maxf(max_r, float(item["radius"]))

	var bottom: float = float(ext["bottom"])
	var pad_r: float = maxf(max_r * 4.0, 3.0)
	_pad.scale = Vector3(pad_r, 1.0, pad_r)
	_pad.position = Vector3(0.0, bottom - PAD_THICKNESS * 0.5, 0.0)
	_ring_at(_pad_ring, bottom + 0.01, pad_r)

	_target = Vector3(0.0, (bottom + float(ext["top"])) * 0.5, 0.0)
	if not _user_zoomed:
		cam_dist = clampf(maxf(float(ext["length"]), 3.0) * CAM_FIT,
						  CAM_MIN_DIST, CAM_MAX_DIST)

	# ---- centre of mass against centre of pressure ----------------------
	# Both come from stage 0: that is the configuration which flies off the pad,
	# and its static margin is the one that can block a launch.
	var show: bool = false
	if _design != null and not _design.is_empty():
		var s: Dictionary = _design.stats()
		var stages: Array = s["stages"]
		if not stages.is_empty():
			var s0: Dictionary = stages[0]
			_ring_at(_com_ring, float(s0["com_y_full"]), max_r * 1.55)
			_ring_at(_cop_ring, float(s0["cop_y"]), max_r * 1.30)
			show = true
	_com_ring.visible = show
	_cop_ring.visible = show

	# ---- stage seams ----------------------------------------------------
	if _design == null:
		return
	for si in range(_design.stage_count() - 1):
		var y: float = -INF
		for it2 in items:
			var item2: Dictionary = it2
			if int(item2["stage"]) == si and bool(item2["stacked"]):
				y = maxf(y, float(item2["y_top"]))
		if not is_finite(y):
			continue                      ## a stage of engines and fins has no top
		var ring: MeshInstance3D = _new_ring(COL_SEAM_RING)
		_seam_root.add_child(ring)
		_ring_at(ring, y, max_r * 1.06)


func _ring_at(mi: MeshInstance3D, y: float, radius: float) -> void:
	mi.transform = Transform3D(Basis.IDENTITY.scaled(Vector3(radius, 1.0, radius)),
							   Vector3(0.0, y, 0.0))


# ---------------------------------------------------------------------------
# Camera
# ---------------------------------------------------------------------------
## Aimed with Transform3D.looking_at rather than Node3D.look_at: that one reads
## the node's GLOBAL transform and so fails outright before the node is inside the
## tree, which is exactly when an integrator is most likely to hand over a design.
## The maths is identical and depends on nothing but the two points.
func _update_camera() -> void:
	if camera == null:
		return
	var dir: Vector3 = Vector3(
		cos(cam_pitch) * sin(cam_yaw),
		sin(cam_pitch),
		cos(cam_pitch) * cos(cam_yaw))
	var eye: Vector3 = _target + dir * maxf(cam_dist, CAM_MIN_DIST)
	camera.transform = Transform3D(Basis.IDENTITY, eye).looking_at(_target, Vector3.UP)


func orbit_camera(dyaw: float, dpitch: float) -> void:
	cam_yaw = wrapf(cam_yaw + dyaw, -PI, PI)
	cam_pitch = clampf(cam_pitch + dpitch, -CAM_PITCH_LIMIT, CAM_PITCH_LIMIT)
	_update_camera()


func zoom_camera(factor: float) -> void:
	cam_dist = clampf(cam_dist * factor, CAM_MIN_DIST, CAM_MAX_DIST)
	_user_zoomed = true
	_update_camera()


## Pull back far enough to see the whole stack: on a design swap, and on demand
## from the editor's FRAME key. Also hands auto-framing back to the view.
func frame_vehicle() -> void:
	_user_zoomed = false
	var length: float = 4.0
	if _design != null and not _design.is_empty():
		var ext: Dictionary = _design.stack_extent(0)
		length = maxf(float(ext["length"]), 3.0)
		_target = Vector3(0.0, (float(ext["bottom"]) + float(ext["top"])) * 0.5, 0.0)
	cam_dist = clampf(length * CAM_FIT, CAM_MIN_DIST, CAM_MAX_DIST)
	_update_camera()


## Show or hide the view and its camera together. The integrator switches between
## this and FlightView with it; nothing in here toggles itself.
func set_active(on: bool) -> void:
	visible = on
	if camera != null:
		camera.current = on


# ---------------------------------------------------------------------------
# Input -- the camera, and only the camera
# ---------------------------------------------------------------------------
## Drag to orbit, wheel to zoom, exactly as the flight view does it.
##
## This runs in _unhandled_input while AssemblyHud runs in _input, so a press
## that lands on a panel is consumed there and never starts a drag out here --
## and that holds however the integrator happens to order the two nodes. The HUD
## never consumes a mouse RELEASE, so a drag that ends over a panel still ends.
func _unhandled_input(e: InputEvent) -> void:
	if not is_visible_in_tree():
		return
	if e is InputEventMouseButton:
		var mb: InputEventMouseButton = e
		if mb.button_index == MOUSE_BUTTON_LEFT or mb.button_index == MOUSE_BUTTON_RIGHT:
			_dragging = mb.pressed
		elif mb.button_index == MOUSE_BUTTON_WHEEL_UP and mb.pressed:
			zoom_camera(0.88)
		elif mb.button_index == MOUSE_BUTTON_WHEEL_DOWN and mb.pressed:
			zoom_camera(1.14)
	elif e is InputEventMouseMotion and _dragging:
		var mm: InputEventMouseMotion = e
		orbit_camera(-mm.relative.x * 0.006, mm.relative.y * 0.006)
