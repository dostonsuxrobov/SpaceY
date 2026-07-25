class_name SceneBuilder
extends RefCounted

## Builds the rocket and the launch pad out of engine primitives -- cylinders,
## cones and boxes with plain PBR materials. No imported art.
##
## Every height here comes from RocketDesigns, so the mesh a player sees and
## the mass properties the integrator uses describe the same vehicle.

const WHITE := Color(0.88, 0.89, 0.91)
const DARK := Color(0.13, 0.14, 0.17)
const METAL := Color(0.55, 0.57, 0.61)
const NOZZLE := Color(0.21, 0.17, 0.15)
const ACCENT := Color(0.86, 0.31, 0.10)
const CAPSULE := Color(0.62, 0.65, 0.69)
const CONCRETE := Color(0.55, 0.54, 0.51)
const STEEL := Color(0.35, 0.36, 0.39)


static func material(color: Color, metallic: float, roughness: float) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	m.metallic = metallic
	m.roughness = roughness
	return m


static func _cyl(top_r: float, bot_r: float, height: float) -> CylinderMesh:
	var c := CylinderMesh.new()
	c.top_radius = top_r
	c.bottom_radius = bot_r
	c.height = height
	c.radial_segments = 24
	c.rings = 1
	return c


static func _add(parent: Node3D, mesh: Mesh, mat: Material, y: float, name := "part") -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.name = name
	mi.mesh = mesh
	mi.material_override = mat
	mi.position = Vector3(0.0, y, 0.0)
	parent.add_child(mi)
	return mi


# =============================================================================
# Rocket
# =============================================================================

## Returns a Node3D whose children are named stage0..stage2 and payload, each
## holding that section's geometry, plus a "flame" node per powered stage.
static func build_rocket() -> Node3D:
	var root := Node3D.new()
	root.name = "Rocket"

	var mat_white := material(WHITE, 0.20, 0.42)
	var mat_dark := material(DARK, 0.40, 0.55)
	var mat_metal := material(METAL, 0.85, 0.30)
	var mat_nozzle := material(NOZZLE, 0.70, 0.45)
	var mat_accent := material(ACCENT, 0.25, 0.48)
	var mat_capsule := material(CAPSULE, 0.90, 0.22)

	# --- Stage 0: the finned booster ----------------------------------------
	var s0 := Node3D.new()
	s0.name = "stage0"
	root.add_child(s0)
	_add(s0, _cyl(0.30, 0.58, 1.10), mat_nozzle, 0.55, "bell")
	_add(s0, _cyl(0.625, 0.625, 7.00), mat_white, 4.60, "tank")
	_add(s0, _cyl(0.635, 0.635, 0.30), mat_accent, 2.10, "band_a")
	_add(s0, _cyl(0.635, 0.635, 0.30), mat_dark, 7.55, "band_b")
	_add(s0, _cyl(0.600, 0.600, 0.80), mat_dark, 8.50, "interstage")
	var fin := BoxMesh.new()
	fin.size = Vector3(0.09, 2.10, 0.95)
	for i in range(4):
		var mi := MeshInstance3D.new()
		mi.name = "fin%d" % i
		mi.mesh = fin
		mi.material_override = mat_dark
		# Rotate about the stack axis, then push the fin radially outward: the
		# box's local +Z ends up pointing away from the body.
		var rot := Transform3D.IDENTITY.rotated(Vector3.UP, TAU * float(i) / 4.0)
		mi.transform = rot * Transform3D(Basis.IDENTITY, Vector3(0.0, 2.15, 1.045))
		s0.add_child(mi)
	s0.add_child(_build_flame(RocketDesigns.STAGE_ENGINE[0], 0.46, Color(1.0, 0.55, 0.18)))

	# --- Stage 1: the sustainer ---------------------------------------------
	var s1 := Node3D.new()
	s1.name = "stage1"
	root.add_child(s1)
	_add(s1, _cyl(0.20, 0.40, 0.70), mat_nozzle, 8.60, "bell")
	_add(s1, _cyl(0.625, 0.625, 3.00), mat_white, 10.45, "tank")
	_add(s1, _cyl(0.635, 0.635, 0.25), mat_accent, 11.70, "band")
	_add(s1, _cyl(0.550, 0.550, 0.50), mat_dark, 12.20, "interstage")
	s1.add_child(_build_flame(RocketDesigns.STAGE_ENGINE[1], 0.32, Color(1.0, 0.62, 0.26)))

	# --- Stage 2: the vacuum stage ------------------------------------------
	var s2 := Node3D.new()
	s2.name = "stage2"
	root.add_child(s2)
	_add(s2, _cyl(0.16, 0.46, 0.90), mat_nozzle, 12.50, "bell")
	_add(s2, _cyl(0.600, 0.600, 0.95), mat_metal, 13.42, "tank")
	s2.add_child(_build_flame(RocketDesigns.STAGE_ENGINE[2], 0.30, Color(0.62, 0.78, 1.0)))

	# --- Payload ------------------------------------------------------------
	var pl := Node3D.new()
	pl.name = "payload"
	root.add_child(pl)
	_add(pl, _cyl(0.625, 0.625, 0.50), mat_dark, 14.15, "service")
	_add(pl, _cyl(0.300, 0.625, 1.20), mat_capsule, 15.00, "capsule")
	_add(pl, _cyl(0.030, 0.300, 0.55), mat_metal, 15.875, "nose")

	return root


## Exhaust plume: a unit-height cone hanging below the nozzle, scaled at
## runtime. Scaling the anchor keeps the plume's mouth pinned to the bell.
static func _build_flame(engine_y: float, width: float, tint: Color) -> Node3D:
	var anchor := Node3D.new()
	anchor.name = "flame"
	anchor.position = Vector3(0.0, engine_y, 0.0)
	anchor.visible = false

	var outer_mat := StandardMaterial3D.new()
	outer_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	outer_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	outer_mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	outer_mat.albedo_color = Color(tint.r, tint.g, tint.b, 0.55)
	outer_mat.cull_mode = BaseMaterial3D.CULL_DISABLED

	var core_mat := StandardMaterial3D.new()
	core_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	core_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	core_mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	core_mat.albedo_color = Color(1.0, 0.96, 0.88, 0.85)
	core_mat.cull_mode = BaseMaterial3D.CULL_DISABLED

	var outer := MeshInstance3D.new()
	outer.name = "plume"
	outer.mesh = _cyl(width, 0.05, 1.0)
	outer.material_override = outer_mat
	outer.position = Vector3(0.0, -0.5, 0.0)
	anchor.add_child(outer)

	var core := MeshInstance3D.new()
	core.name = "core"
	core.mesh = _cyl(width * 0.45, 0.02, 0.55)
	core.material_override = core_mat
	core.position = Vector3(0.0, -0.275, 0.0)
	anchor.add_child(core)

	var lamp := OmniLight3D.new()
	lamp.name = "glow"
	lamp.light_color = tint
	lamp.light_energy = 6.0
	lamp.omni_range = 26.0
	lamp.position = Vector3(0.0, -0.6, 0.0)
	anchor.add_child(lamp)

	return anchor


# =============================================================================
# Launch pad
# =============================================================================

## Pad geometry, built with +Y up and its origin at ground level. The deck top
## sits at RocketDesigns.PAD_HEIGHT, which is where the rocket's base starts.
static func build_pad() -> Node3D:
	var root := Node3D.new()
	root.name = "Pad"

	var mat_concrete := material(CONCRETE, 0.0, 0.85)
	var mat_steel := material(STEEL, 0.75, 0.45)
	var mat_accent := material(ACCENT, 0.30, 0.50)

	var deck := RocketDesigns.PAD_HEIGHT
	var box := BoxMesh.new()
	box.size = Vector3(24.0, 2.0, 24.0)
	_add(root, box, mat_concrete, deck - 1.0, "deck")

	var leg := BoxMesh.new()
	leg.size = Vector3(2.4, deck - 2.0, 2.4)
	for i in range(4):
		var sx: float = 1.0 if i < 2 else -1.0
		var sz: float = 1.0 if i % 2 == 0 else -1.0
		var mi := MeshInstance3D.new()
		mi.name = "leg%d" % i
		mi.mesh = leg
		mi.material_override = mat_concrete
		mi.position = Vector3(sx * 9.0, (deck - 2.0) * 0.5, sz * 9.0)
		root.add_child(mi)

	# Flame duct under the vehicle.
	var duct := BoxMesh.new()
	duct.size = Vector3(7.0, deck - 2.0, 7.0)
	_add(root, duct, mat_steel, (deck - 2.0) * 0.5, "duct")

	# Service tower: four columns, cross braces, and a swing arm.
	var tower := Node3D.new()
	tower.name = "tower"
	tower.position = Vector3(-15.0, 0.0, 0.0)
	root.add_child(tower)
	var column := BoxMesh.new()
	column.size = Vector3(0.55, 42.0, 0.55)
	for i in range(4):
		var sx: float = 1.0 if i < 2 else -1.0
		var sz: float = 1.0 if i % 2 == 0 else -1.0
		var mi := MeshInstance3D.new()
		mi.name = "col%d" % i
		mi.mesh = column
		mi.material_override = mat_steel
		mi.position = Vector3(sx * 2.6, 21.0, sz * 2.6)
		tower.add_child(mi)
	var brace := BoxMesh.new()
	brace.size = Vector3(5.8, 0.35, 5.8)
	for i in range(7):
		_add(tower, brace, mat_steel, 3.0 + float(i) * 6.0, "brace%d" % i)
	var arm := BoxMesh.new()
	arm.size = Vector3(9.0, 0.5, 1.6)
	_add(tower, arm, mat_accent, 0.0, "arm").position = Vector3(6.5, 15.0, 0.0)

	# Lightning masts.
	for i in range(2):
		var mast := MeshInstance3D.new()
		mast.name = "mast%d" % i
		mast.mesh = _cyl(0.06, 0.22, 30.0)
		mast.material_override = mat_steel
		mast.position = Vector3(14.0, 15.0, (1.0 if i == 0 else -1.0) * 14.0)
		root.add_child(mast)

	return root
