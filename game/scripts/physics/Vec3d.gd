class_name Vec3d
extends RefCounted

## Double-precision 3-vector.
##
## Godot's built-in Vector3 stores three float32 components. At Verda's orbital
## radius (~6.7e5 m) a float32 ULP is 6.25 cm, which is far too coarse to
## integrate an orbit without visible energy drift. GDScript's `float` is a
## genuine IEEE-754 double, so every quantity that participates in the orbital
## state (position, velocity, angular momentum, orbital elements) lives here.
##
## Vector3 is still used freely for rendering and for small local-frame
## directions, where float32 is plenty.

var x: float
var y: float
var z: float


func _init(px: float = 0.0, py: float = 0.0, pz: float = 0.0) -> void:
	x = px
	y = py
	z = pz


static func c(px: float, py: float, pz: float) -> Vec3d:
	return Vec3d.new(px, py, pz)


static func zero() -> Vec3d:
	return Vec3d.new(0.0, 0.0, 0.0)


static func from_v3(v: Vector3) -> Vec3d:
	return Vec3d.new(v.x, v.y, v.z)


func to_v3() -> Vector3:
	return Vector3(x, y, z)


func copy() -> Vec3d:
	return Vec3d.new(x, y, z)


func add(o: Vec3d) -> Vec3d:
	return Vec3d.new(x + o.x, y + o.y, z + o.z)


func sub(o: Vec3d) -> Vec3d:
	return Vec3d.new(x - o.x, y - o.y, z - o.z)


func mul(s: float) -> Vec3d:
	return Vec3d.new(x * s, y * s, z * s)


func neg() -> Vec3d:
	return Vec3d.new(-x, -y, -z)


func dot(o: Vec3d) -> float:
	return x * o.x + y * o.y + z * o.z


func cross(o: Vec3d) -> Vec3d:
	return Vec3d.new(
		y * o.z - z * o.y,
		z * o.x - x * o.z,
		x * o.y - y * o.x)


func length_sq() -> float:
	return x * x + y * y + z * z


func length() -> float:
	return sqrt(x * x + y * y + z * z)


func normalized() -> Vec3d:
	var l := length()
	if l < 1e-300:
		return Vec3d.new(0.0, 0.0, 0.0)
	return Vec3d.new(x / l, y / l, z / l)


func distance_to(o: Vec3d) -> float:
	return sub(o).length()


## Rotate this vector by a unit quaternion given as (w, x, y, z), using the
## Rodrigues form  v' = v + 2w(q x v) + 2(q x (q x v))  which avoids building a
## matrix and keeps everything in float64.
func rotated_by_quat(qw: float, qx: float, qy: float, qz: float) -> Vec3d:
	var tx := 2.0 * (qy * z - qz * y)
	var ty := 2.0 * (qz * x - qx * z)
	var tz := 2.0 * (qx * y - qy * x)
	return Vec3d.new(
		x + qw * tx + (qy * tz - qz * ty),
		y + qw * ty + (qz * tx - qx * tz),
		z + qw * tz + (qx * ty - qy * tx))


## Rotate by the conjugate of (w,x,y,z) -- i.e. world -> body.
func rotated_by_quat_inv(qw: float, qx: float, qy: float, qz: float) -> Vec3d:
	return rotated_by_quat(qw, -qx, -qy, -qz)


func _to_string() -> String:
	return "(%.6f, %.6f, %.6f)" % [x, y, z]
