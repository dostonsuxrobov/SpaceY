extends SceneTree

## Diagnostic harness (not a pass/fail test).
##
##   godot --headless --path game --script res://tests/diag_ascent.gd
##
## Run A logs the first 30 s of a vertical climb under SAS STABILITY -- the exact
## situation the player sees at launch -- so we can tell whether reported heading
## instability is a real rotational disturbance or only a degenerate readout.
##
## Run B flies the ascent autopilot to orbit and reports how long that takes in
## mission time, which is the number the "make it 3x faster" change has to move.

const SUB_DT: float = 1.0 / 120.0
## Guidance is re-evaluated at this wall-clock rate in Main.gd (_physics_process).
const FRAME_DT: float = 1.0 / 60.0


func _initialize() -> void:
	print("=".repeat(78))
	print("SpaceY ascent diagnostics")
	print("=".repeat(78))
	run_a()
	run_b()
	quit(0)


## Exactly Main.gd's inner loop: guidance once per frame, then substeps.
func _frame(v: Vessel, ap: Autopilot, use_ap: bool) -> void:
	if use_ap:
		ap.update(v, FRAME_DT)
	else:
		v.ctl = Autopilot.sas_command(v, Autopilot.Mode.STABILITY)
	var n: int = maxi(int(ceil(FRAME_DT / SUB_DT)), 1)
	var h: float = FRAME_DT / float(n)
	for _i in range(n):
		v.step(h)


## Heading and roll computed BOTH ways from the same state: the original
## formula, and the guarded one now in scripts/game/Main.gd. Printing them side
## by side is what actually demonstrates the fix.
static func readout(v: Vessel) -> Dictionary:
	var r: Vec3d = v.state.r
	var up: Vec3d = CelestialBody.up_at(r)
	var north: Vec3d = CelestialBody.north_at(r)
	var east: Vec3d = CelestialBody.east_at(r)
	var nose: Vec3d = v.state.nose()

	var e: float = nose.dot(east)
	var n: float = nose.dot(north)
	var pitch: float = asin(clampf(nose.dot(up), -1.0, 1.0))
	var heading: float = fmod(atan2(e, n) + TAU, TAU)

	var body_x: Vec3d = v.state.body_axis(0)
	var body_z: Vec3d = v.state.body_axis(2)
	var up_perp: Vec3d = up.sub(nose.mul(up.dot(nose)))
	var roll: float = 0.0
	if up_perp.length() > 1e-6:
		up_perp = up_perp.normalized()
		roll = atan2(-body_z.dot(up_perp), body_x.dot(up_perp))

	# --- the guarded version, mirroring Main.gd -----------------------------
	var nose_h: Vec3d = nose.sub(up.mul(nose.dot(up)))
	var live: bool = nose_h.length() >= 0.035
	var heading_new: float
	if live:
		heading_new = atan2(nose_h.dot(east), nose_h.dot(north))
	else:
		var tip: Vec3d = body_z.sub(up.mul(body_z.dot(up)))
		heading_new = atan2(tip.dot(east), tip.dot(north))
	heading_new = fmod(heading_new + TAU, TAU)

	var roll_new: float = 0.0
	if live:
		var upn: Vec3d = up.sub(nose.mul(up.dot(nose))).normalized()
		roll_new = atan2(body_x.dot(upn), -body_z.dot(upn))

	return {
		"pitch": rad_to_deg(pitch),
		"heading": rad_to_deg(heading),
		"roll": rad_to_deg(roll),
		"heading_new": rad_to_deg(heading_new),
		"roll_new": rad_to_deg(roll_new),
		"live": live,
		# How well-conditioned that atan2 is: the length of the nose's horizontal
		# component. Near zero means the heading is numerically meaningless.
		"horiz": sqrt(e * e + n * n),
		"w_deg": rad_to_deg(v.state.w.length()),
	}


## Log a stretch of flight and report how badly the heading readout misbehaves.
func _probe(label: String, v: Vessel, ap: Autopilot, seconds: float,
			step: float) -> Dictionary:
	print("")
	print("    -- %s" % label)
	print("        t     alt     |w| deg/s     pitch  HDG-old  HDG-new  ROLL-new  live")
	var t: float = 0.0
	var next: float = 0.0
	var hdg_min: float = 1e9
	var hdg_max: float = -1e9
	var jump_max: float = 0.0
	var prev: float = NAN
	var w_max: float = 0.0
	var horiz_min: float = 1e9
	var jump_new: float = 0.0
	var prev_new: float = NAN
	var lo_new: float = 1e9
	var hi_new: float = -1e9

	while t < seconds:
		_frame(v, ap, false)
		t += FRAME_DT
		var d: Dictionary = readout(v)
		w_max = maxf(w_max, d["w_deg"])
		horiz_min = minf(horiz_min, d["horiz"])
		hdg_min = minf(hdg_min, d["heading"])
		hdg_max = maxf(hdg_max, d["heading"])
		if is_finite(prev):
			jump_max = maxf(jump_max, absf(wrapf(d["heading"] - prev, -180.0, 180.0)))
		prev = d["heading"]
		if is_finite(prev_new):
			jump_new = maxf(jump_new,
				absf(wrapf(d["heading_new"] - prev_new, -180.0, 180.0)))
		prev_new = d["heading_new"]
		lo_new = minf(lo_new, d["heading_new"])
		hi_new = maxf(hi_new, d["heading_new"])
		if t >= next - 1e-9:
			next += step
			print("    %5.1f  %6.0f   %11s  %7.2f  %7.1f  %7.1f  %8.1f  %s" % [
				t, v.altitude(), String.num_scientific(d["w_deg"]),
				d["pitch"], d["heading"], d["heading_new"], d["roll_new"],
				"live" if d["live"] else "held"])

	print("        peak body rate            : %s deg/s" % String.num_scientific(w_max))
	print("        heading range             : %.1f .. %.1f deg" % [hdg_min, hdg_max])
	print("        largest per-frame jump    : %.1f deg" % jump_max)
	print("        smallest |nose_horiz|     : %s" % String.num_scientific(horiz_min))
	print("        GUARDED: largest jump %.3f deg, range %.1f .. %.1f deg"
		% [jump_new, lo_new, hi_new])
	return {"w_max": w_max, "jump": jump_max, "span": hdg_max - hdg_min,
			"horiz_min": horiz_min, "jump_new": jump_new,
			"span_new": hi_new - lo_new}


func run_a() -> void:
	print("")
	print("[A] heading stability - is the vehicle rotating, or is the readout degenerate?")

	# Pre-launch: held by the clamp, nose pinned exactly to the local zenith.
	# This is the state in the reported screenshot.
	var v := Vessel.new(0.0, 0.0)
	var ap := Autopilot.new()
	v.throttle = 0.0
	var pad: Dictionary = _probe("ON THE PAD (clamped, engine off)", v, ap, 10.0, 2.0)

	# Same vehicle, now flying.
	v.throttle = 1.0
	v.release_clamp()
	var fly: Dictionary = _probe("AFTER RELEASE (climbing)", v, ap, 30.0, 5.0)

	print("")
	print("    VERDICT")
	if pad["w_max"] < 1e-6 and pad["jump"] > 10.0:
		print("      On the pad the body rate is %s deg/s -- the vehicle is not"
			% String.num_scientific(pad["w_max"]))
		print("      rotating at all -- yet the heading swings %.0f deg between frames"
			% pad["jump"])
		print("      and ranges over %.0f deg. |nose_horiz| bottoms out at %s."
			% [pad["span"], String.num_scientific(pad["horiz_min"])])
		print("      atan2(nose.east, nose.north) is being asked for the direction of a")
		print("      vector of length ~0: the readout is degenerate, not the physics.")
	else:
		print("      Pad: peak rate %s deg/s, largest jump %.1f deg."
			% [String.num_scientific(pad["w_max"]), pad["jump"]])
	print("      In flight: peak rate %s deg/s, largest jump %.1f deg (weathercocking)."
		% [String.num_scientific(fly["w_max"]), fly["jump"]])
	print("")
	print("      WITH THE GUARD, on the pad: largest jump %.3f deg over a %.3f deg range."
		% [pad["jump_new"], pad["span_new"]])
	if pad["jump_new"] <= 0.001 and pad["span_new"] <= 0.001:
		print("      The readout is now perfectly still while the vehicle is still.")


func run_b() -> void:
	print("")
	print("[B] autopilot ascent to orbit - mission time cost")
	print("")
	var v := Vessel.new(0.0, 0.0)
	var ap := Autopilot.new()
	# Main.gd releases the clamp when the autopilot is engaged (Main.gd:292).
	v.throttle = 1.0
	v.release_clamp()
	var t: float = 0.0
	var next: float = 0.0
	var phase_at: Dictionary = {}

	while t < 3600.0:
		var before: int = ap.phase
		_frame(v, ap, true)
		t += FRAME_DT
		if ap.phase != before:
			phase_at[ap.status_text] = t
		if t >= next - 1e-9:
			next += 60.0
			var el: Orbit.Elements = v.orbit()
			print("   t=%7.1f s  alt %7.0f m  Ap %9.0f  Pe %10.0f  thr %.2f  %s" % [
				t, v.altitude(), el.apoapsis, el.periapsis, v.throttle, ap.status_text])
		if ap.phase == Autopilot.Phase.DONE or ap.phase == Autopilot.Phase.FAILED:
			break
		if v.status == Vessel.Status.CRASHED:
			break

	var el2: Orbit.Elements = v.orbit()
	print("")
	print("    phase timeline:")
	for k in phase_at.keys():
		print("      %-28s t+%.1f s" % [k, phase_at[k]])
	print("")
	print("    launch to orbit : %.1f s of mission time  (%.2f min)" % [t, t / 60.0])
	print("    final orbit     : %.2f x %.2f km, e=%.4f" % [
		el2.apoapsis / 1000.0, el2.periapsis / 1000.0, el2.eccentricity])
	print("    status          : %s" % ap.status_text)
	print("")
	print("    At 1x wall-clock that is %.2f real minutes." % (t / 60.0))
	print("    At 3x it would be %.2f real minutes." % (t / 180.0))
