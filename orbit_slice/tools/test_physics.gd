extends SceneTree

## Headless verification of the flight model.
##
##   godot --headless --path <project> --script res://tools/test_physics.gd
##
## Every check runs against the same classes the game runs, and the ascent case
## flies the shipping Autopilot, so a pass means the shipping guidance loop
## really does reach a stable orbit.

var failures := 0
var checks := 0


func _initialize() -> void:
	print("=".repeat(72))
	print("SpaceY flight-model verification")
	print("=".repeat(72))

	test_basis_convention()
	test_body_constants()
	test_atmosphere()
	test_engine_model()
	test_delta_v_budget()
	test_circular_orbit_elements()
	test_integrator_conservation()
	test_kepler_apsis_timing()
	test_ascent_to_orbit()

	print("")
	print("=".repeat(72))
	if failures == 0:
		print("PASS  %d/%d checks" % [checks, checks])
	else:
		print("FAIL  %d of %d checks failed" % [failures, checks])
	print("=".repeat(72))
	quit(1 if failures > 0 else 0)


# =============================================================================
# Assertions
# =============================================================================

func ok(label: String, condition: bool, detail: String = "") -> void:
	checks += 1
	if condition:
		print("  ok    %s%s" % [label, "" if detail.is_empty() else "   " + detail])
	else:
		failures += 1
		print("  FAIL  %s%s" % [label, "" if detail.is_empty() else "   " + detail])


func near(label: String, got: float, want: float, tol: float, unit: String = "") -> void:
	var d := absf(got - want)
	ok(label, d <= tol, "got %s%s, want %s (tol %s)" % [
		String.num(got, 6), unit, String.num(want, 6), String.num(tol, 9)])


func section(title: String) -> void:
	print("")
	print("[%s]" % title)


# =============================================================================
# Tests
# =============================================================================

func test_basis_convention() -> void:
	section("basis / frame conventions")

	# Godot's Basis(x, y, z) must store those as the axis columns, otherwise
	# every attitude target in the game is transposed.
	var b := Basis(Vector3.RIGHT, Vector3.UP, Vector3.BACK)
	ok("Basis(x,y,z).y == y_axis", b.y.is_equal_approx(Vector3.UP), str(b.y))
	ok("Basis(x,y,z).x == x_axis", b.x.is_equal_approx(Vector3.RIGHT), str(b.x))

	# _basis_from_nose must put the nose on +Y and stay right-handed.
	var nose := Vector3(0.3, 0.9, -0.2).normalized()
	var nb: Basis = Vessel._basis_from_nose(nose, Vector3.UP)
	ok("nose lands on basis.y", nb.y.is_equal_approx(nose), str(nb.y))
	ok("basis is right-handed (x == y cross z)", nb.x.is_equal_approx(nb.y.cross(nb.z)))
	near("basis determinant", nb.determinant(), 1.0, 1e-5)

	# Rotation about +Y must carry +Z toward +X, matching an omega along +Y.
	var rz := Vec3d.make(0.0, 0.0, 1.0).rotated_y(PI * 0.5)
	ok("rotated_y(+90deg) maps +Z -> +X", absf(rz.x - 1.0) < 1e-9 and absf(rz.z) < 1e-9, str(rz))

	var body := CelestialBody.new()
	var p := Vec3d.make(0.0, 0.0, body.radius)
	var air := body.air_velocity(p)
	ok("surface rotation points east (+X at lon 0)", air.x > 0.0 and absf(air.z) < 1e-9, str(air))


func test_body_constants() -> void:
	section("world constants")
	var b := CelestialBody.new()
	near("surface gravity", b.surface_gravity(), 9.81, 0.005, " m/s^2")
	near("equatorial surface speed", b.equatorial_speed(), 174.94, 0.02, " m/s")
	near("circular speed at 75 km", b.circular_speed(75_000.0), 2287.4, 1.0, " m/s")
	near("rotation period", b.rotation_period, 21549.425, 0.001, " s")
	# Escape speed at the surface = sqrt(2) * circular speed there.
	near("surface escape speed", sqrt(2.0 * b.mu / b.radius), 3431.0, 1.0, " m/s")


func test_atmosphere() -> void:
	section("atmosphere")
	var b := CelestialBody.new()
	near("sea-level pressure", b.pressure(0.0), 101325.0, 1.0, " Pa")
	near("sea-level density", b.density(0.0), 1.225, 0.001, " kg/m^3")
	near("sea-level speed of sound", b.speed_of_sound(0.0), 340.3, 0.5, " m/s")
	ok("pressure is exactly zero at the top", b.pressure(70_000.0) == 0.0)
	ok("density is exactly zero above the top", b.density(70_001.0) == 0.0)
	ok("pressure is continuous at the top",
		absf(b.pressure(69_990.0)) < 1.0, "p(69990 m) = %s Pa" % String.num(b.pressure(69_990.0), 8))

	# Monotonic decrease, and one scale height should knock pressure to ~1/e.
	near("p(1 scale height)/p(0)", b.pressure(b.scale_height) / b.pressure(0.0), exp(-1.0), 1e-5)
	var prev := b.pressure(0.0)
	var monotonic := true
	for i in range(1, 141):
		var p := b.pressure(float(i) * 500.0)
		if p > prev:
			monotonic = false
		prev = p
	ok("pressure decreases monotonically", monotonic)

	# Drag coefficient must peak transonically, not subsonically.
	ok("Cd peaks transonically",
		Vessel.drag_coefficient(1.15) > Vessel.drag_coefficient(0.5)
		and Vessel.drag_coefficient(1.15) > Vessel.drag_coefficient(4.0),
		"Cd(0.5)=%.2f Cd(1.15)=%.2f Cd(4)=%.2f" % [
			Vessel.drag_coefficient(0.5), Vessel.drag_coefficient(1.15),
			Vessel.drag_coefficient(4.0)])


func test_engine_model() -> void:
	section("engine model")
	var s := RocketStage.new("test", 1000.0, 9000.0, 285_000.0, 255.0, 280.0)

	# Constant mass flow means thrust scales exactly as Isp does.
	near("thrust_sl / thrust_vac == Isp_sl / Isp_vac",
		s.thrust_sl() / s.thrust_vac, 255.0 / 280.0, 1e-9)
	near("vacuum thrust", s.thrust_at(0.0), 285_000.0, 1.0, " N")
	near("mass flow", s.mass_flow_max(), 285_000.0 / (280.0 * 9.80665), 1e-6, " kg/s")
	near("burn time at full throttle", s.burn_time_remaining(1.0), 9000.0 / s.mass_flow_max(), 1e-6, " s")

	# Tsiolkovsky, evaluated directly against the stage helper.
	var m0 := 10_000.0
	var expected := 280.0 * 9.80665 * log(10_000.0 / 1_000.0)
	near("stage delta-v == Isp*g0*ln(m0/m1)", s.delta_v(m0), expected, 1e-6, " m/s")


func test_delta_v_budget() -> void:
	section("vehicle delta-v budget")
	var body := CelestialBody.new()
	var v := RocketDesigns.argo_i(body)

	near("lift-off mass", v.total_mass(), 15_650.0, 1.0, " kg")
	near("lift-off thrust (sea level)", v.stages[0].thrust_sl(), 259_553.0, 50.0, " N")
	near("lift-off TWR", v.twr(), 1.691, 0.01)
	ok("lift-off TWR is in the 1.4-1.8 band", v.twr() > 1.4 and v.twr() < 1.8, "%.3f" % v.twr())

	var total := 0.0
	for i in range(v.stages.size()):
		var dv := v.stage_delta_v(i)
		total += dv
		var st := v.stages[i]
		print("        stage %d  %-18s dv %7.1f m/s   burn %5.1f s   TWR(vac) %.2f" % [
			i, st.stage_name, dv, st.burn_time_remaining(1.0),
			st.thrust_vac / (_mass_at_stage(v, i) * 9.81)])
	near("total ideal delta-v", total, 4476.0, 15.0, " m/s")
	near("remaining_delta_v matches the sum", v.remaining_delta_v(), total, 0.5, " m/s")

	# ~3400 m/s is the accepted budget for this world's low orbit.
	ok("budget covers low orbit with margin", total > 3400.0 * 1.25,
		"%.0f m/s vs 3400 m/s needed (%.0f%% margin)" % [total, (total / 3400.0 - 1.0) * 100.0])


func _mass_at_stage(v: Vessel, index: int) -> float:
	var m := v.payload_mass
	for i in range(index, v.stages.size()):
		m += v.stages[i].full_mass()
	return m


func test_circular_orbit_elements() -> void:
	section("orbital elements")
	var b := CelestialBody.new()
	var r := b.radius + 100_000.0
	var v_circ := sqrt(b.mu / r)
	var o := Orbit.from_state(Vec3d.make(0.0, 0.0, r), Vec3d.make(v_circ, 0.0, 0.0), b.mu)

	ok("circular orbit is closed", o.closed)
	near("eccentricity", o.eccentricity, 0.0, 1e-9)
	near("semi-major axis", o.semi_major, r, 1e-3, " m")
	near("apoapsis altitude", o.apoapsis_alt(b.radius), 100_000.0, 1e-3, " m")
	near("periapsis altitude", o.periapsis_alt(b.radius), 100_000.0, 1e-3, " m")
	near("period", o.period, TAU * sqrt(pow(r, 3.0) / b.mu), 1e-6, " s")
	near("inclination (equatorial)", o.inclination, 0.0, 1e-9, " rad")

	# A polar orbit must read 90 degrees.
	var op := Orbit.from_state(Vec3d.make(0.0, 0.0, r), Vec3d.make(0.0, v_circ, 0.0), b.mu)
	near("inclination (polar)", rad_to_deg(op.inclination), 90.0, 1e-6, " deg")

	# Known ellipse: periapsis 100 km, apoapsis 500 km. Vis-viva at periapsis.
	var rp := b.radius + 100_000.0
	var ra := b.radius + 500_000.0
	var a := 0.5 * (rp + ra)
	var vp := sqrt(b.mu * (2.0 / rp - 1.0 / a))
	var oe := Orbit.from_state(Vec3d.make(0.0, 0.0, rp), Vec3d.make(vp, 0.0, 0.0), b.mu)
	near("ellipse apoapsis altitude", oe.apoapsis_alt(b.radius), 500_000.0, 0.5, " m")
	near("ellipse periapsis altitude", oe.periapsis_alt(b.radius), 100_000.0, 0.5, " m")
	near("ellipse eccentricity", oe.eccentricity, (ra - rp) / (ra + rp), 1e-9)
	near("at periapsis, time to apoapsis == half a period",
		oe.time_to_apoapsis, oe.period * 0.5, 1e-3, " s")

	# Escape trajectory must be reported as open.
	var v_esc := sqrt(2.0 * b.mu / r) * 1.05
	var oh := Orbit.from_state(Vec3d.make(0.0, 0.0, r), Vec3d.make(v_esc, 0.0, 0.0), b.mu)
	ok("hyperbolic trajectory is not closed", not oh.closed and oh.eccentricity > 1.0,
		"e = %.4f" % oh.eccentricity)


func test_integrator_conservation() -> void:
	section("RK4 integrator (vacuum, one full orbit)")
	var b := CelestialBody.new()
	var v := RocketDesigns.argo_i(b)
	v.landed = false
	v.throttle = 0.0
	v.sas = Vessel.Sas.OFF

	var r := b.radius + 100_000.0
	var v_circ := sqrt(b.mu / r)
	v.pos = Vec3d.make(0.0, 0.0, r)
	v.vel = Vec3d.make(v_circ, 0.0, 0.0)
	var start_pos := v.pos.copy()
	var o0 := v.get_orbit()
	var energy0 := o0.specific_energy
	var h0 := v.pos.cross(v.vel).length()

	# Step exactly one period: whole steps plus one partial, so any closure
	# error that shows up is integrator error and not a timing artefact.
	var dt := 0.25
	var steps := int(floor(o0.period / dt))
	for _i in range(steps):
		v.step(dt)
	v.step(o0.period - steps * dt)

	var o1 := v.get_orbit()
	var pos_err := v.pos.distance_to(start_pos)
	ok("returns to the start after one period", pos_err < 100.0, "closure error %.2f m" % pos_err)
	near("specific energy conserved", o1.specific_energy, energy0, absf(energy0) * 1e-8, " J/kg")
	near("angular momentum conserved", v.pos.cross(v.vel).length(), h0, h0 * 1e-9, " m^2/s")
	near("orbit stays circular", o1.eccentricity, 0.0, 1e-7)
	near("altitude unchanged", v.altitude(), 100_000.0, 0.5, " m")
	print("        %d steps of %.2f s, closure %.3f m, relative energy drift %s"
		% [steps, dt, pos_err, String.num_scientific(absf(o1.specific_energy - energy0) / absf(energy0))])


func test_kepler_apsis_timing() -> void:
	section("Kepler apsis timing vs numerical propagation")
	var b := CelestialBody.new()
	var v := RocketDesigns.argo_i(b)
	v.landed = false
	v.throttle = 0.0
	v.sas = Vessel.Sas.OFF

	# Eccentric orbit, started 30 degrees past periapsis.
	var rp := b.radius + 120_000.0
	var ra := b.radius + 600_000.0
	var a := 0.5 * (rp + ra)
	var e := (ra - rp) / (ra + rp)
	var nu := deg_to_rad(30.0)
	var rr := a * (1.0 - e * e) / (1.0 + e * cos(nu))
	# Perifocal position/velocity, then dropped into the x-z plane.
	var p := a * (1.0 - e * e)
	var vr := sqrt(b.mu / p) * e * sin(nu)
	var vt := sqrt(b.mu / p) * (1.0 + e * cos(nu))
	v.pos = Vec3d.make(rr * sin(nu), 0.0, rr * cos(nu))
	# Radial and transverse unit vectors in the x-z plane.
	var r_hat := v.pos.normalized()
	var t_hat := Vec3d.make(cos(nu), 0.0, -sin(nu))
	v.vel = r_hat.mul(vr).add(t_hat.mul(vt))

	var o := v.get_orbit()
	var predicted := o.time_to_apoapsis
	near("elements recovered: apoapsis", o.apoapsis_alt(b.radius), 600_000.0, 5.0, " m")
	near("elements recovered: periapsis", o.periapsis_alt(b.radius), 120_000.0, 5.0, " m")

	# Propagate and find where the radius actually peaks.
	var dt := 0.5
	var t := 0.0
	var best_r := v.pos.length()
	var best_t := 0.0
	for _i in range(int(o.period / dt)):
		v.step(dt)
		t += dt
		var rl := v.pos.length()
		if rl > best_r:
			best_r = rl
			best_t = t
	near("predicted time to apoapsis matches propagation", predicted, best_t, 2.0, " s")
	near("predicted apoapsis radius matches propagation", o.apoapsis, best_r, 50.0, " m")
	print("        predicted %.1f s, measured %.1f s (period %.1f s)" % [predicted, best_t, o.period])


func test_ascent_to_orbit() -> void:
	section("full ascent under the shipping autopilot")
	var b := CelestialBody.new()
	var v := RocketDesigns.argo_i(b)
	var ap := Autopilot.new()
	ap.enabled = true
	ap.target_apoapsis = 80_000.0
	ap.target_periapsis = 75_000.0

	var dt := 0.02
	var t := 0.0
	var max_t := 1200.0
	var left_pad_at := -1.0
	var stage_events: Array[String] = []
	var next_report := 0.0

	print("        t       alt      surf v    orb v     Ap        Pe       q      thr  stg  fuel   phase")
	while t < max_t:
		var staged := ap.update(v, dt)
		v.step(dt)
		t += dt

		if left_pad_at < 0.0 and not v.landed:
			left_pad_at = t
		if staged:
			stage_events.append("t+%.1fs at %.1f km" % [t, v.altitude() / 1000.0])

		if t >= next_report - 1e-9:
			next_report += 20.0
			var o := v.get_orbit()
			var cs := v.current_stage()
			print("        %6.1f  %7.0f  %7.0f  %7.0f  %8.0f  %9.0f  %6.0f  %4.2f  %d  %6.0f  %s" % [
				t, v.altitude(), v.surface_speed(), v.orbital_speed(),
				o.apoapsis_alt(b.radius) if o.closed else 9.99e9,
				o.periapsis_alt(b.radius), v.current_q, v.throttle,
				v.stage_index, cs.fuel if cs != null else -1.0, ap.status])

		if v.destroyed:
			break
		if ap.phase == Autopilot.Phase.DONE or ap.phase == Autopilot.Phase.FAILED:
			break

	var o := v.get_orbit()
	print("")
	print("        left the pad at t+%.2f s" % left_pad_at)
	for s in stage_events:
		print("        separation: %s" % s)
	print("        burnout at t+%.1f s" % t)
	print("        apoapsis   %.2f km" % (o.apoapsis_alt(b.radius) / 1000.0))
	print("        periapsis  %.2f km" % (o.periapsis_alt(b.radius) / 1000.0))
	print("        eccentricity %.5f   inclination %.3f deg" % [o.eccentricity, rad_to_deg(o.inclination)])
	print("        period     %.1f s (%.1f min)" % [o.period, o.period / 60.0])
	print("        orbital speed %.1f m/s   (circular at that radius: %.1f m/s)"
		% [v.orbital_speed(), sqrt(b.mu / v.pos.length())])
	print("        delta-v spent %.0f m/s   remaining %.0f m/s" % [v.dv_expended, v.remaining_delta_v()])
	print("        max q %.1f kPa   max load %.2f g   peak Mach %.2f" % [v.max_q / 1000.0, v.max_g, v.max_mach])
	print("        propellant left: stage 2 %.0f kg of %.0f kg"
		% [v.stages[2].fuel, v.stages[2].fuel_capacity])

	ok("vessel survived", not v.destroyed, v.destroyed_reason)
	ok("guidance reported success", ap.phase == Autopilot.Phase.DONE, "phase = %d" % ap.phase)
	ok("orbit is closed", o.closed)
	ok("periapsis is above the atmosphere",
		o.periapsis_alt(b.radius) > b.atmo_height,
		"Pe = %.1f km, atmosphere ends at %.0f km" % [
			o.periapsis_alt(b.radius) / 1000.0, b.atmo_height / 1000.0])
	ok("apoapsis is above the atmosphere", o.apoapsis_alt(b.radius) > b.atmo_height,
		"Ap = %.1f km" % (o.apoapsis_alt(b.radius) / 1000.0))
	ok("orbit is near-circular", o.eccentricity < 0.05, "e = %.4f" % o.eccentricity)
	ok("propellant reserve left on orbit", v.stages[2].fuel > 0.0, "%.1f kg" % v.stages[2].fuel)
	ok("stayed within a survivable load", v.max_g < 6.0, "%.2f g" % v.max_g)
	ok("staging happened", v.stage_index >= 1, "flying on stage %d of 3" % (v.stage_index + 1))

	# The orbit must actually persist: coast a full revolution and re-check.
	v.throttle = 0.0
	var pe_before := o.periapsis_alt(b.radius)
	var revs := int(o.period / 1.0)
	for _i in range(revs):
		v.step(1.0)
	var o2 := v.get_orbit()
	ok("orbit survives a full revolution",
		o2.closed and o2.periapsis_alt(b.radius) > b.atmo_height,
		"Pe %.2f km -> %.2f km after one lap" % [pe_before / 1000.0, o2.periapsis_alt(b.radius) / 1000.0])
