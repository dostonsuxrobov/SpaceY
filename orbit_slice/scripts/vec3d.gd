class_name Vec3d
extends RefCounted

## Double-precision 3D vector.
##
## Godot's built-in Vector3 stores 32-bit floats, which quantises to ~6 cm at
## a 600 km planetary radius and drifts badly when integrated. GDScript's
## `float` is a real 64-bit double, so all orbital state is kept in Vec3d and
## only converted to Vector3 at the very last moment, as a *difference* from
## the vessel position (see Game._render_space).

var x: float
var y: float
var z: float


func _init(px: float = 0.0, py: float = 0.0, pz: float = 0.0) -> void:
	x = px
	y = py
	z = pz


static func make(px: float, py: float, pz: float) -> Vec3d:
	return Vec3d.new(px, py, pz)


static func zero() -> Vec3d:
	return Vec3d.new(0.0, 0.0, 0.0)


static func from_v3(v: Vector3) -> Vec3d:
	return Vec3d.new(v.x, v.y, v.z)


func copy() -> Vec3d:
	return Vec3d.new(x, y, z)


func add(o: Vec3d) -> Vec3d:
	return Vec3d.new(x + o.x, y + o.y, z + o.z)


func sub(o: Vec3d) -> Vec3d:
	return Vec3d.new(x - o.x, y - o.y, z - o.z)


func mul(s: float) -> Vec3d:
	return Vec3d.new(x * s, y * s, z * s)


## self + o * s, in one allocation.
func add_mul(o: Vec3d, s: float) -> Vec3d:
	return Vec3d.new(x + o.x * s, y + o.y * s, z + o.z * s)


func neg() -> Vec3d:
	return Vec3d.new(-x, -y, -z)


func dot(o: Vec3d) -> float:
	return x * o.x + y * o.y + z * o.z


func cross(o: Vec3d) -> Vec3d:
	return Vec3d.new(y * o.z - z * o.y, z * o.x - x * o.z, x * o.y - y * o.x)


func length_squared() -> float:
	return x * x + y * y + z * z


func length() -> float:
	return sqrt(x * x + y * y + z * z)


func distance_to(o: Vec3d) -> float:
	return sub(o).length()


func normalized() -> Vec3d:
	var l := length()
	if l <= 0.0:
		return Vec3d.new(0.0, 0.0, 0.0)
	return Vec3d.new(x / l, y / l, z / l)


## Right-handed rotation about the +Y axis: +Z rotates toward +X.
## Matches an angular-velocity vector pointing along +Y.
func rotated_y(a: float) -> Vec3d:
	var c := cos(a)
	var s := sin(a)
	return Vec3d.new(x * c + z * s, y, -x * s + z * c)


## Component of self perpendicular to (unit) n.
func reject_from_unit(n: Vec3d) -> Vec3d:
	var d := dot(n)
	return Vec3d.new(x - n.x * d, y - n.y * d, z - n.z * d)


func to_v3() -> Vector3:
	return Vector3(x, y, z)


func _to_string() -> String:
	return "(%.3f, %.3f, %.3f)" % [x, y, z]
