class_name MeshFactory
extends RefCounted

## Procedural meshes for the world.
##
## The planet is drawn twice, because one mesh cannot serve both a launch pad
## and a view from orbit:
##
##   * `planet_sphere()` -- the whole globe, used for the horizon and for
##     everything seen from altitude.
##   * `ground_cap()` -- a high-detail spherical cap centred on the launch site,
##     built in a LOCAL east/up/north frame so its vertices stay small and keep
##     full float32 precision right where the player is looking at launch.
##
## Both use the same UV formula so the shared texture lines up across the seam:
##     u = lon / TAU + 0.5      v = 0.5 - lat / PI
##
## The globe is sunk 50 m below the true radius so the cap always wins the depth
## test near the pad; at the cap's 400 km edge that step is far below a pixel.

const GLOBE_SINK: float = 50.0
const CAP_RADIUS: float = 400000.0


static func _uv_for(lat: float, lon: float) -> Vector2:
	return Vector2(lon / TAU + 0.5, 0.5 - lat / PI)


## Unit direction for a latitude/longitude, in the planet-fixed frame.
static func dir_from_latlon(lat: float, lon: float) -> Vector3:
	var cl: float = cos(lat)
	return Vector3(cl * cos(lon), sin(lat), -cl * sin(lon))


## The same direction in double precision.
##
## Anything that gets MULTIPLIED BY THE PLANET RADIUS must use this. A float32
## Vector3 scaled to 6.0e5 m lands on a grid whose spacing is one float32 ULP at
## that magnitude -- exactly 0.0625 m -- so differencing two such points (as the
## floating origin does) leaves a residue of that order which changes every
## frame as the vehicle moves. That residue is visible as the world jittering
## against the rocket. Do the subtraction in Vec3d first, convert afterwards.
static func dir_from_latlon_d(lat: float, lon: float) -> Vec3d:
	var cl: float = cos(lat)
	return Vec3d.c(cl * cos(lon), sin(lat), -cl * sin(lon))


static func planet_sphere(radius: float = CelestialBody.RADIUS - GLOBE_SINK,
						  segments: int = 192, rings: int = 96) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)

	for i in range(rings + 1):
		var v: float = float(i) / float(rings)
		var lat: float = PI * 0.5 - v * PI
		for j in range(segments + 1):
			var u: float = float(j) / float(segments)
			var lon: float = (u - 0.5) * TAU
			var n: Vector3 = dir_from_latlon(lat, lon)
			st.set_normal(n)
			st.set_uv(_uv_for(lat, lon))
			st.add_vertex(n * radius)

	var row: int = segments + 1
	for i in range(rings):
		for j in range(segments):
			var a: int = i * row + j
			var b: int = a + 1
			var c: int = a + row
			var d: int = c + 1
			st.add_index(a); st.add_index(c); st.add_index(b)
			st.add_index(b); st.add_index(c); st.add_index(d)

	st.generate_tangents()
	return st.commit()


## Spherical cap centred on (lat0, lon0), expressed in a local frame with
## +X north, +Y up, +Z east. Rings are spaced quadratically so triangles are
## metres wide at the pad and kilometres wide at the horizon.
static func ground_cap(lat0: float, lon0: float,
					   max_ground_range: float = CAP_RADIUS,
					   rings: int = 88, spokes: int = 120) -> ArrayMesh:
	var big_r: float = CelestialBody.RADIUS
	var up0: Vector3 = dir_from_latlon(lat0, lon0)
	var east0: Vector3 = Vector3.UP.cross(up0).normalized()
	if east0.length() < 0.5:
		east0 = Vector3(1, 0, 0)
	var north0: Vector3 = up0.cross(east0).normalized()

	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)

	# Centre vertex.
	st.set_normal(Vector3.UP)
	st.set_uv(_uv_for(lat0, lon0))
	st.add_vertex(Vector3.ZERO)

	for i in range(1, rings + 1):
		var t: float = float(i) / float(rings)
		var s: float = max_ground_range * t * t          ## arc length from site
		var alpha: float = s / big_r                      ## subtended angle
		var sa: float = sin(alpha)
		var ca: float = cos(alpha)
		for j in range(spokes):
			var az: float = TAU * float(j) / float(spokes)
			# Local frame: X north, Y up, Z east.
			var p := Vector3(big_r * sa * cos(az),
							 big_r * (ca - 1.0),
							 big_r * sa * sin(az))
			# Same point as a planet-fixed direction, for the UV lookup.
			var n: Vector3 = (up0 * ca
				+ (north0 * cos(az) + east0 * sin(az)) * sa).normalized()
			var lat: float = asin(clampf(n.y, -1.0, 1.0))
			var lon: float = atan2(-n.z, n.x)
			st.set_normal(Vector3(sa * cos(az), ca, sa * sin(az)))
			st.set_uv(_uv_for(lat, lon))
			st.add_vertex(p)

	# Fan around the centre. Winding is reversed relative to the naive order:
	# the cap is swept by increasing azimuth about +Y, which yields a DOWNWARD
	# face normal, the opposite of the sphere above. Flipping here keeps both
	# meshes consistently front-facing when seen from outside the planet.
	for j in range(spokes):
		var a: int = 1 + j
		var b: int = 1 + (j + 1) % spokes
		st.add_index(0); st.add_index(b); st.add_index(a)

	# Quads between successive rings.
	for i in range(rings - 1):
		var base0: int = 1 + i * spokes
		var base1: int = 1 + (i + 1) * spokes
		for j in range(spokes):
			var jn: int = (j + 1) % spokes
			var a2: int = base0 + j
			var b2: int = base0 + jn
			var c2: int = base1 + j
			var d2: int = base1 + jn
			st.add_index(a2); st.add_index(b2); st.add_index(c2)
			st.add_index(b2); st.add_index(d2); st.add_index(c2)

	st.generate_tangents()
	return st.commit()


## World-space basis whose columns are (north, up, east) at a surface point --
## the orientation used to plant the ground cap and the launch pad.
static func surface_basis(lat: float, lon: float) -> Basis:
	var up: Vector3 = dir_from_latlon(lat, lon)
	var east: Vector3 = Vector3.UP.cross(up).normalized()
	if east.length() < 0.5:
		east = Vector3(1, 0, 0)
	var north: Vector3 = up.cross(east).normalized()
	var b := Basis()
	b.x = north
	b.y = up
	b.z = east
	return b


## A thin ring lying in the XZ plane, for the equator / orbit guides in map view.
static func ring(radius: float, segments: int = 256) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_LINE_STRIP)
	for i in range(segments + 1):
		var a: float = TAU * float(i) / float(segments)
		st.add_vertex(Vector3(cos(a) * radius, 0.0, -sin(a) * radius))
	return st.commit()


## Exhaust plume: a cone pointing down local -Y, with its tip at the origin.
static func plume_cone(radius: float, length: float, segments: int = 24) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var tip := Vector3.ZERO
	for i in range(segments):
		var a0: float = TAU * float(i) / float(segments)
		var a1: float = TAU * float(i + 1) / float(segments)
		var p0 := Vector3(cos(a0) * radius, -length, sin(a0) * radius)
		var p1 := Vector3(cos(a1) * radius, -length, sin(a1) * radius)
		st.set_uv(Vector2(0.5, 0.0)); st.add_vertex(tip)
		st.set_uv(Vector2(0.0, 1.0)); st.add_vertex(p0)
		st.set_uv(Vector2(1.0, 1.0)); st.add_vertex(p1)
	st.generate_normals()
	return st.commit()
