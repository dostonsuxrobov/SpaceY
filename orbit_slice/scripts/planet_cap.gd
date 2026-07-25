class_name PlanetCap
extends MeshInstance3D

## The ground: an adaptive spherical cap centred under the vessel.
##
## A 600 km sphere cannot be drawn at 1:1 with a uniform mesh -- a 64-segment
## sphere has 30 km facets, so the horizon 11 km away at lift-off would be a
## single flat polygon. Instead this builds only the patch that is actually
## visible, with rings spaced geometrically so triangles are metres across
## under the rocket and hundreds of kilometres across near the limb. The cap
## half-angle tracks the true horizon angle acos(R/(R+h)), so it grows as the
## vessel climbs and always covers slightly more than can be seen.
##
## Vertices are generated *relative to the vessel* in double precision and the
## node transform carries the small residual motion between rebuilds, which is
## what keeps the whole thing free of 32-bit jitter (see Game's floating origin).

const RINGS := 40
const SEGMENTS := 56
## Geometric ring clustering. Higher packs more detail under the vessel.
const RING_CLUSTER := 8.0
## Treat the vessel as at least this high, so sitting on the pad does not
## collapse the cap to a few metres across.
const MIN_ALT_REF := 300.0

var body: CelestialBody

var _build_pos := Vec3d.zero()
var _build_time := 0.0
## The *clamped* reference altitude the current patch was sized for. Comparing
## a clamped value against an unclamped one makes the test fire every frame.
var _build_alt := 0.0
var _build_half_angle := 0.0
var _built := false
## One mesh resource, resurfaced in place. Allocating a fresh ArrayMesh per
## rebuild churns GPU buffers hard enough to take the process down.
var _mesh := ArrayMesh.new()


func setup(p_body: CelestialBody) -> void:
	body = p_body


func _half_angle_for(alt_ref: float) -> float:
	var horizon := acos(clampf(body.radius / (body.radius + alt_ref), -1.0, 1.0))
	return minf(horizon * 1.35 + deg_to_rad(1.5), deg_to_rad(115.0))


func needs_rebuild(vessel_pos: Vec3d, t: float) -> bool:
	if not _built:
		return true
	# Altitude has changed enough that the visible patch is the wrong size.
	var alt_ref := maxf(body.altitude_of(vessel_pos), MIN_ALT_REF)
	if alt_ref > _build_alt * 2.2 or alt_ref < _build_alt * 0.45:
		return true
	# Planet rotation has drifted far enough that the residual transform is stale.
	if t - _build_time > 25.0:
		return true
	# The vessel has moved a meaningful fraction of the patch downrange.
	var cos_ang := clampf(vessel_pos.normalized().dot(_build_pos.normalized()), -1.0, 1.0)
	return acos(cos_ang) > _build_half_angle * 0.12


func rebuild(vessel_pos: Vec3d, t: float) -> void:
	var alt_ref := maxf(body.altitude_of(vessel_pos), MIN_ALT_REF)
	var half := _half_angle_for(alt_ref)
	var sv := vessel_pos.normalized()

	# Two unit vectors spanning the plane tangent to the sub-vessel point.
	var seed := Vec3d.make(0.0, 1.0, 0.0)
	if absf(sv.y) > 0.999:
		seed = Vec3d.make(1.0, 0.0, 0.0)
	var e1 := sv.cross(seed).normalized()
	var e2 := sv.cross(e1)

	var spin := -body.omega() * t
	var centre_fixed := sv.rotated_y(spin)
	var centre_lon := atan2(centre_fixed.x, centre_fixed.z)

	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var uvs := PackedVector2Array()
	var idx := PackedInt32Array()

	# Centre vertex, then RINGS rings of SEGMENTS vertices.
	_push_vertex(verts, norms, uvs, sv, vessel_pos, spin, centre_lon)

	var denom := exp(RING_CLUSTER) - 1.0
	for i in range(1, RINGS + 1):
		var theta := half * (exp(RING_CLUSTER * float(i) / float(RINGS)) - 1.0) / denom
		var ct := cos(theta)
		var stt := sin(theta)
		for j in range(SEGMENTS):
			var phi := TAU * float(j) / float(SEGMENTS)
			var d := sv.mul(ct).add(e1.mul(stt * cos(phi))).add(e2.mul(stt * sin(phi)))
			_push_vertex(verts, norms, uvs, d, vessel_pos, spin, centre_lon)

	# Fan from the centre to the first ring.
	for j in range(SEGMENTS):
		idx.append(0)
		idx.append(1 + j)
		idx.append(1 + (j + 1) % SEGMENTS)

	# Quad strips between successive rings.
	for i in range(RINGS - 1):
		var a := 1 + i * SEGMENTS
		var b := 1 + (i + 1) * SEGMENTS
		for j in range(SEGMENTS):
			var jn := (j + 1) % SEGMENTS
			idx.append(a + j)
			idx.append(b + j)
			idx.append(b + jn)
			idx.append(a + j)
			idx.append(b + jn)
			idx.append(a + jn)

	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = norms
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_INDEX] = idx

	_mesh.clear_surfaces()
	_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	# The patch spans thousands of kilometres and its transform offset grows
	# between rebuilds, which confuses frustum culling, so never cull it.
	_mesh.custom_aabb = AABB(Vector3.ONE * -2.0e7, Vector3.ONE * 4.0e7)
	if mesh != _mesh:
		mesh = _mesh

	_build_pos = vessel_pos.copy()
	_build_time = t
	_build_alt = alt_ref
	_build_half_angle = half
	_built = true


func _push_vertex(
	verts: PackedVector3Array,
	norms: PackedVector3Array,
	uvs: PackedVector2Array,
	dir: Vec3d,
	vessel_pos: Vec3d,
	spin: float,
	centre_lon: float
) -> void:
	# Surface point minus vessel position, both in doubles: a small, exact result.
	verts.append(dir.mul(body.radius).sub(vessel_pos).to_v3())
	norms.append(dir.to_v3())
	# Planet-fixed longitude/latitude, with longitude unwrapped around the cap
	# centre so the +/-PI seam never runs through the patch.
	var f := dir.rotated_y(spin)
	var lat := asin(clampf(f.y, -1.0, 1.0))
	var lon := atan2(f.x, f.z)
	uvs.append(Vector2(centre_lon + wrapf(lon - centre_lon, -PI, PI), lat))


## Rigid transform carrying the cap from its build frame to the current one:
## rotate by the planet spin since the build, then re-centre on the vessel.
func update_transform(vessel_pos: Vec3d, t: float) -> void:
	var dtheta := body.omega() * (t - _build_time)
	var offset := _build_pos.rotated_y(dtheta).sub(vessel_pos)
	transform = Transform3D(Basis(Vector3.UP, dtheta), offset.to_v3())
