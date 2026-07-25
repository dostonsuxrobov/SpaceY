class_name CelestialBody
extends RefCounted

## A spherical, rotating, atmosphere-bearing world.
##
## Numbers match Kerbal Space Program's home world so the ascent profile and
## delta-v budget feel identical to KSP:
##   radius 600 km, surface gravity 9.81 m/s^2, atmosphere to 70 km,
##   6-hour day -> 174.94 m/s of equatorial surface rotation.
##
## The atmosphere is a barometric (exponential) pressure column with an
## ISA-style temperature lapse; density comes from the ideal gas law so
## pressure, density and speed of sound stay mutually consistent.

## Standard gravity, used only to convert specific impulse (s) <-> exhaust velocity.
const G0 := 9.80665

## Specific gas constant for dry air, J/(kg*K).
const R_SPECIFIC := 287.053

## Ratio of specific heats for air.
const GAMMA := 1.4

var body_name := "Aurora"
var radius := 600_000.0
## Standard gravitational parameter GM. mu / radius^2 == 9.81 m/s^2.
var mu := 3.5316e12
var atmo_height := 70_000.0
var sea_level_pressure := 101_325.0
var scale_height := 5600.0
var sea_level_temp := 288.15
var lapse_rate := 0.0045
var min_temp := 216.65
var rotation_period := 21_549.425

## exp(-atmo_height / scale_height): the offset that makes pressure reach
## exactly zero at the top of the atmosphere instead of leaving a step.
var _p_top_ratio: float
var _p_norm: float
var _omega_vec: Vec3d


func _init() -> void:
	_recompute()


func _recompute() -> void:
	_p_top_ratio = exp(-atmo_height / scale_height)
	_p_norm = 1.0 / (1.0 - _p_top_ratio)
	_omega_vec = Vec3d.make(0.0, TAU / rotation_period, 0.0)


func surface_gravity() -> float:
	return mu / (radius * radius)


func omega() -> float:
	return TAU / rotation_period


func omega_vec() -> Vec3d:
	return _omega_vec


## Equatorial surface speed granted free by planetary rotation.
func equatorial_speed() -> float:
	return TAU * radius / rotation_period


func altitude_of(pos: Vec3d) -> float:
	return pos.length() - radius


func gravity(pos: Vec3d) -> Vec3d:
	var r := pos.length()
	if r < 1.0:
		return Vec3d.zero()
	return pos.mul(-mu / (r * r * r))


## Velocity of the co-rotating atmosphere at an inertial position.
func air_velocity(pos: Vec3d) -> Vec3d:
	return _omega_vec.cross(pos)


func pressure(alt: float) -> float:
	if alt >= atmo_height:
		return 0.0
	var h := maxf(alt, 0.0)
	return sea_level_pressure * (exp(-h / scale_height) - _p_top_ratio) * _p_norm


## Fraction of sea-level pressure; drives engine thrust/Isp lapse.
func pressure_ratio(alt: float) -> float:
	return pressure(alt) / sea_level_pressure


func temperature(alt: float) -> float:
	return maxf(min_temp, sea_level_temp - lapse_rate * maxf(alt, 0.0))


## Ideal gas law, so rho(0) == 1.225 kg/m^3 exactly.
func density(alt: float) -> float:
	if alt >= atmo_height:
		return 0.0
	return pressure(alt) / (R_SPECIFIC * temperature(alt))


func speed_of_sound(alt: float) -> float:
	return sqrt(GAMMA * R_SPECIFIC * temperature(alt))


## Circular orbital speed at an altitude.
func circular_speed(alt: float) -> float:
	return sqrt(mu / (radius + alt))


## Unit direction of a surface point in the planet-fixed frame.
## Longitude is measured from +Z toward +X, so "east" at (0, 0) is +X --
## the same sense as the +Y rotation vector.
func surface_dir(lat: float, lon: float) -> Vec3d:
	var cl := cos(lat)
	return Vec3d.make(cl * sin(lon), sin(lat), cl * cos(lon))


func surface_point(lat: float, lon: float, alt: float = 0.0) -> Vec3d:
	return surface_dir(lat, lon).mul(radius + alt)


## Planet-fixed -> inertial at mission time t.
func fixed_to_inertial(p: Vec3d, t: float) -> Vec3d:
	return p.rotated_y(omega() * t)


## Inertial -> planet-fixed at mission time t.
func inertial_to_fixed(p: Vec3d, t: float) -> Vec3d:
	return p.rotated_y(-omega() * t)


## Latitude/longitude (radians) of an inertial position at mission time t.
func lat_lon_of(pos: Vec3d, t: float) -> Vector2:
	var f := inertial_to_fixed(pos, t).normalized()
	return Vector2(atan2(f.x, f.z), asin(clampf(f.y, -1.0, 1.0)))
