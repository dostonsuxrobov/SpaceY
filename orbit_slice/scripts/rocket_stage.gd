class_name RocketStage
extends RefCounted

## One expendable stage: structure, propellant and a fixed engine.
##
## Engine model (the physically honest one, and what KSP uses):
## the turbopump sets a constant mass flow, and ambient back-pressure at the
## nozzle exit robs some of the thrust. So mass flow is constant and
##   Isp(p)    = lerp(Isp_vac, Isp_sl, p/p0)
##   thrust(p) = mdot * Isp(p) * g0
## which makes thrust_sl / thrust_vac == Isp_sl / Isp_vac.

var stage_name := ""
## kg
var dry_mass := 0.0
var fuel_capacity := 0.0
var fuel := 0.0
## Vacuum thrust in newtons.
var thrust_vac := 0.0
## Specific impulse in seconds, at sea level and in vacuum.
var isp_sl := 0.0
var isp_vac := 0.0
## Engine gimbal range; sets how much control authority thrust provides.
var gimbal_deg := 5.0
## Distance from the vessel centre of mass to this engine, metres.
var gimbal_arm := 6.0

## Propellant below this counts as an empty tank. Draining a tank involves
## fuel - (fuel/dt)*dt, which in binary floating point leaves a residue of
## order 1e-16 kg rather than exactly zero; without a threshold the stage
## never reads as spent and staging never triggers.
const FUEL_EPSILON := 1e-6


func _init(
	p_name: String = "",
	p_dry: float = 0.0,
	p_fuel: float = 0.0,
	p_thrust_vac: float = 0.0,
	p_isp_sl: float = 0.0,
	p_isp_vac: float = 0.0
) -> void:
	stage_name = p_name
	dry_mass = p_dry
	fuel_capacity = p_fuel
	fuel = p_fuel
	thrust_vac = p_thrust_vac
	isp_sl = p_isp_sl
	isp_vac = p_isp_vac


func mass() -> float:
	return dry_mass + fuel


func is_empty() -> bool:
	return fuel <= FUEL_EPSILON


## Burn propellant, snapping to exactly zero once the tank is spent.
func consume(amount: float) -> void:
	fuel = maxf(fuel - amount, 0.0)
	if fuel <= FUEL_EPSILON:
		fuel = 0.0


func full_mass() -> float:
	return dry_mass + fuel_capacity


func fuel_fraction() -> float:
	if fuel_capacity <= 0.0:
		return 0.0
	return fuel / fuel_capacity


## Constant propellant mass flow at full throttle, kg/s.
func mass_flow_max() -> float:
	if isp_vac <= 0.0:
		return 0.0
	return thrust_vac / (isp_vac * CelestialBody.G0)


func isp_at(p_ratio: float) -> float:
	return lerpf(isp_vac, isp_sl, clampf(p_ratio, 0.0, 1.0))


func thrust_at(p_ratio: float) -> float:
	return mass_flow_max() * isp_at(p_ratio) * CelestialBody.G0


func thrust_sl() -> float:
	return thrust_at(1.0)


func burn_time_remaining(throttle: float) -> float:
	var mdot := mass_flow_max() * throttle
	if mdot <= 0.0:
		return 0.0
	return fuel / mdot


## Ideal delta-v this stage can deliver, given everything it must push.
## m0 is the total vessel mass with this stage's tanks at their current level.
func delta_v(total_mass_now: float) -> float:
	var m1 := total_mass_now - fuel
	if m1 <= 0.0 or fuel <= 0.0:
		return 0.0
	return isp_vac * CelestialBody.G0 * log(total_mass_now / m1)


func duplicate_stage() -> RocketStage:
	var s := RocketStage.new(stage_name, dry_mass, fuel_capacity, thrust_vac, isp_sl, isp_vac)
	s.fuel = fuel
	s.gimbal_deg = gimbal_deg
	s.gimbal_arm = gimbal_arm
	return s
