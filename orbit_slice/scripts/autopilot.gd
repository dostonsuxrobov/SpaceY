class_name Autopilot
extends RefCounted

## Ascent guidance: vertical climb -> gravity turn -> coast -> circularise.
##
## The same object drives the in-game autopilot (G) and the headless
## verification run, so the test proves the shipping guidance loop, not a
## re-implementation of it.

enum Phase { VERTICAL, GRAVITY_TURN, COAST, CIRCULARISE, DONE, FAILED }

## Altitude at which the vehicle stops flying straight up, metres.
const TURN_START := 500.0
## Altitude by which the pitch programme has flattened out, metres.
const TURN_END := 42_000.0
## Shape of the pitch programme; lower means an earlier, harder pitch-over.
const TURN_EXPONENT := 0.55
## Never fly more than this far off the airstream while the air is thick.
const MAX_AOA := deg_to_rad(12.0)
## Dynamic pressure below which angle-of-attack limiting is switched off, Pa.
const AOA_FREE_Q := 1500.0

var target_apoapsis := 80_000.0
var target_periapsis := 75_000.0
var launch_heading := deg_to_rad(90.0)
var phase := Phase.VERTICAL
var enabled := false
## Last commanded pitch, exposed for the HUD's guidance cue.
var cmd_pitch := deg_to_rad(90.0)
var status := "standby"


## Open-loop pitch programme: 90 deg at TURN_START easing to 0 deg at TURN_END.
static func programme_pitch(alt: float) -> float:
	var frac := clampf((alt - TURN_START) / (TURN_END - TURN_START), 0.0, 1.0)
	return deg_to_rad(90.0) * (1.0 - pow(frac, TURN_EXPONENT))


func reset() -> void:
	phase = Phase.VERTICAL
	cmd_pitch = deg_to_rad(90.0)
	status = "standby"


## Drive one tick of guidance. Mutates the vessel's throttle/SAS commands and
## stages when a tank runs dry. Returns true if a staging event happened.
func update(v: Vessel, dt: float) -> bool:
	if not enabled or v.destroyed:
		return false

	var staged := false
	var st := v.current_stage()

	# Drop a spent stage as soon as it is dry and another one is waiting.
	if st != null and st.is_empty() and v.stage_index < v.stages.size() - 1:
		v.do_stage()
		staged = true
		st = v.current_stage()
		if st != null:
			v.throttle = 1.0

	var orbit := v.get_orbit()
	var alt := v.altitude()
	var ap_alt: float = orbit.apoapsis_alt(v.body.radius) if orbit.closed else INF
	var pe_alt := orbit.periapsis_alt(v.body.radius)

	match phase:
		Phase.VERTICAL:
			v.sas = Vessel.Sas.SURF
			v.cmd_heading = launch_heading
			v.cmd_pitch = deg_to_rad(90.0)
			v.throttle = 1.0
			status = "vertical climb"
			if alt > TURN_START:
				phase = Phase.GRAVITY_TURN

		Phase.GRAVITY_TURN:
			v.sas = Vessel.Sas.SURF
			v.cmd_heading = launch_heading
			v.cmd_pitch = _limited_pitch(v, programme_pitch(alt))
			v.throttle = 1.0
			status = "gravity turn"
			# A solid-feeling first stage is never shut down with propellant in
			# the tank -- it burns to depletion and separates. Only the upper
			# stages throttle off once the target apoapsis is in hand.
			if ap_alt >= target_apoapsis and v.stage_index > 0:
				v.throttle = 0.0
				phase = Phase.COAST

		Phase.COAST:
			v.sas = Vessel.Sas.PROGRADE
			v.throttle = 0.0
			status = "coast to apoapsis"
			# Drag can eat the apoapsis while still inside the atmosphere.
			if ap_alt < target_apoapsis * 0.985 and alt < v.body.atmo_height:
				phase = Phase.GRAVITY_TURN
			elif _should_start_circularisation(v, orbit):
				phase = Phase.CIRCULARISE

		Phase.CIRCULARISE:
			v.sas = Vessel.Sas.HORIZON
			v.throttle = 1.0
			status = "circularisation burn"
			if pe_alt >= target_periapsis:
				v.throttle = 0.0
				phase = Phase.DONE
				status = "orbit achieved"
			elif not v.has_engine() or v.remaining_delta_v() <= 0.0:
				phase = Phase.FAILED
				status = "out of propellant"

		Phase.DONE:
			v.throttle = 0.0
			v.sas = Vessel.Sas.PROGRADE
			status = "orbit achieved"

		Phase.FAILED:
			v.throttle = 0.0

	return staged


## Clamp the commanded pitch so the vehicle never flies far off the airstream
## while dynamic pressure is high -- exactly the constraint a real launcher has.
func _limited_pitch(v: Vessel, wanted: float) -> float:
	cmd_pitch = wanted
	var q := v.dynamic_pressure()
	if q <= AOA_FREE_Q:
		return wanted
	var sv := v.surface_velocity()
	if sv.length() < 50.0:
		return wanted
	var flight_pitch := asin(clampf(sv.normalized().dot(v.pos.normalized()), -1.0, 1.0))
	# Full limit at high q, relaxing as the air thins out.
	var limit: float = MAX_AOA * clampf(q / 8000.0, 0.35, 1.0)
	cmd_pitch = clampf(wanted, flight_pitch - limit, flight_pitch + limit)
	return cmd_pitch


## Start the burn half a burn-length before apoapsis so it straddles the apsis.
func _should_start_circularisation(v: Vessel, orbit: Orbit) -> bool:
	if not orbit.closed:
		return true
	if v.altitude() < v.body.atmo_height * 0.9:
		return false
	var dv_needed := _circularisation_dv(v, orbit)
	var thrust := v.thrust_max_now()
	if thrust <= 0.0:
		return false
	var accel := thrust / v.total_mass()
	var burn := dv_needed / accel
	return orbit.time_to_apoapsis <= burn * 0.5 + 1.0


## Delta-v to raise periapsis to the apoapsis radius, burning at apoapsis.
func _circularisation_dv(v: Vessel, orbit: Orbit) -> float:
	if not orbit.closed:
		return 0.0
	var mu := v.body.mu
	var ra := orbit.apoapsis
	var rp := orbit.periapsis
	if ra <= 0.0:
		return 0.0
	# Speed at apoapsis now, vs the circular speed there.
	var v_ap := sqrt(maxf(2.0 * mu * rp / (ra * (ra + rp)), 0.0))
	var v_circ := sqrt(mu / ra)
	return maxf(v_circ - v_ap, 0.0)
