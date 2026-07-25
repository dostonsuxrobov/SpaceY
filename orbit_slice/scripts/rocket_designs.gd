class_name RocketDesigns
extends RefCounted

## The single source of truth for the launch vehicle.
##
## "Argo I" -- a 17.25 t, 1.25 m diameter three-stage expendable launcher.
## The numbers are chosen so the flight is a real, losable problem rather than
## a rail: about 4.75 km/s of ideal delta-v against the ~3.4 km/s that a
## competently flown ascent to a 75-80 km orbit actually needs.
##
##   stage           dry     fuel   thrust(vac)  Isp sl/vac   burn    dv(ideal)
##   0 RB-90 Anvil   2800 kg  9400 kg   285 kN    255 / 280 s   91 s   2161 m/s
##   1 RS-55 Kestrel 1400 kg  2100 kg   120 kN    290 / 320 s   55 s   1687 m/s
##   2 RV-20 Zenith   400 kg   400 kg    60 kN    200 / 345 s   23 s   1010 m/s
##   payload (capsule)                 750 kg
##                                             total ideal dv  4858 m/s
##
## Lift-off thrust-to-weight is 1.53, which is the classic 1.4-1.8 band.

## Metres above the base of the stack. Shared by the physics (mass properties,
## gimbal arms, ground contact) and the mesh builder, so the visual rocket and
## the simulated rocket are literally the same object.
const STAGE_BASE := [0.0, 8.25, 12.05]
const STAGE_ENGINE := [0.0, 8.25, 12.05]
const STAGE_CENTROID := [4.20, 10.50, 13.10]
const PAYLOAD_CENTROID := 14.90
const TOTAL_LENGTH := 16.15
const BODY_RADIUS := 0.625
const PAYLOAD_MASS := 750.0

## Deck height of the launch pad, metres above the surface.
const PAD_HEIGHT := 12.0


static func argo_i(body: CelestialBody) -> Vessel:
	var v := Vessel.new(body)

	var s0 := RocketStage.new("RB-90 \"Anvil\"", 2800.0, 8200.0, 285_000.0, 255.0, 280.0)
	s0.gimbal_deg = 5.0
	var s1 := RocketStage.new("RS-55 \"Kestrel\"", 1400.0, 1700.0, 120_000.0, 290.0, 320.0)
	s1.gimbal_deg = 4.0
	var s2 := RocketStage.new("RV-20 \"Zenith\"", 400.0, 400.0, 60_000.0, 200.0, 345.0)
	s2.gimbal_deg = 3.0

	v.stages = [s0, s1, s2] as Array[RocketStage]
	v.payload_mass = PAYLOAD_MASS
	v.payload_centroid = PAYLOAD_CENTROID
	v.total_length = TOTAL_LENGTH
	v.body_radius_m = BODY_RADIUS
	v.drag_area = PI * BODY_RADIUS * BODY_RADIUS
	v.stage_base_y = [0.0, 8.25, 12.05] as Array[float]
	v.stage_engine_y = [0.0, 8.25, 12.05] as Array[float]
	v.stage_centroid = [4.20, 10.50, 13.10] as Array[float]
	v.cop_finned = 3.2

	v.set_launch_site(0.0, 0.0, PAD_HEIGHT)
	return v
