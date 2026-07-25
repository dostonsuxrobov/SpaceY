extends SceneTree

## Headless verification of the SpaceY flight model.
##
##   godot --headless --path game --script res://tests/test_physics.gd
##
## Everything here is checked against closed-form results (vis-viva, Kepler,
## Tsiolkovsky, the barometric equation, terminal velocity) or against
## conservation laws, rather than against previously recorded output -- so a
## regression in the model shows up as a failed invariant, not a changed number.

var passed: int = 0
var failed: int = 0
var _section: String = ""


func _init() -> void:
	print("\n================ SpaceY physics verification ================\n")
	test_constants()
	test_atmosphere()
	test_gravity()
	test_orbit_elements()
	test_kepler_propagation()
	test_energy_conservation()
	test_engine_model()
	test_mass_properties()
	test_aero_stability()
	test_terminal_velocity()
	test_attitude_dynamics()
	test_full_ascent()

	print("\n============================================================")
	print("  %d passed, %d failed" % [passed, failed])
	print("============================================================\n")
	quit(1 if failed > 0 else 0)


# ---------------------------------------------------------------------------
func section(name: String) -> void:
	_section = name
	print("--- %s" % name)


## GDScript's format strings have no %g / %e, so route small numbers through
## Godot's scientific-notation helper.
func sci(x: float) -> String:
	if x == 0.0:
		return "0"
	if absf(x) >= 1e-4 and absf(x) < 1e7:
		return "%.6f" % x
	return String.num_scientific(x)


func ok(cond: bool, label: String, detail: String = "") -> void:
	if cond:
		passed += 1
		print("    PASS  %s%s" % [label, ("   " + detail) if detail != "" else ""])
	else:
		failed += 1
		print("    FAIL  %s%s" % [label, ("   " + detail) if detail != "" else ""])


func close(a: float, b: float, tol: float, label: String) -> void:
	var d: float = absf(a - b)
	ok(d <= tol, label, "got %s expected %s (|d|=%s tol=%s)" % [sci(a), sci(b), sci(d), sci(tol)])


func rel_close(a: float, b: float, rel: float, label: String) -> void:
	var d: float = absf(a - b) / maxf(absf(b), 1e-30)
	ok(d <= rel, label, "got %s expected %s (rel=%s)" % [sci(a), sci(b), sci(d)])


# ---------------------------------------------------------------------------
func test_constants() -> void:
	section("Body constants (Verda == KSP's Kerbin)")
	close(CelestialBody.surface_gravity(), 9.81, 1e-4, "surface gravity mu/R^2")
	close(CelestialBody.circular_speed(CelestialBody.RADIUS + 75000.0), 2287.36, 0.1,
		  "circular speed at 75 km")
	close(CelestialBody.escape_speed(CelestialBody.RADIUS), 3431.03, 0.5,
		  "surface escape speed")

	# Equatorial surface speed from the sidereal rotation period.
	var r := Vec3d.c(CelestialBody.RADIUS, 0.0, 0.0)
	var vs: float = CelestialBody.surface_velocity_at(r).length()
	close(vs, TAU * CelestialBody.RADIUS / CelestialBody.SIDEREAL_PERIOD, 1e-6,
		  "equatorial rotation speed")
	close(vs, 174.94, 0.05, "  ... equals 174.94 m/s")

	# The surface frame must be right-handed: north x up == east.
	var up: Vec3d = CelestialBody.up_at(r)
	var east: Vec3d = CelestialBody.east_at(r)
	var north: Vec3d = CelestialBody.north_at(r)
	var cross: Vec3d = north.cross(up)
	close(cross.sub(east).length(), 0.0, 1e-9, "surface frame is right-handed")
	close(up.dot(east), 0.0, 1e-12, "up . east orthogonal")
	close(up.dot(north), 0.0, 1e-12, "up . north orthogonal")

	# Rotation must carry the surface eastward.
	var v_rot: Vec3d = CelestialBody.surface_velocity_at(r)
	ok(v_rot.normalized().dot(east) > 0.999, "planet spins eastward")


func test_atmosphere() -> void:
	section("Atmosphere (layered hydrostatic model)")
	var tp0: Array = CelestialBody.temperature_pressure(0.0)
	close(tp0[0], 288.15, 1e-6, "sea-level temperature")
	close(tp0[1], 101325.0, 1e-6, "sea-level pressure")
	close(CelestialBody.density(0.0), 1.2250, 0.002, "sea-level density 1.225 kg/m^3")
	close(CelestialBody.speed_of_sound(0.0), 340.29, 0.1, "sea-level speed of sound")

	# The 11 km tropopause is the sharpest published check on the layer maths.
	# Geopotential 11 km sits slightly higher geometrically on a 600 km body.
	var h11: float = 11000.0 * CelestialBody.RADIUS / (CelestialBody.RADIUS - 11000.0)
	var tp11: Array = CelestialBody.temperature_pressure(h11)
	close(tp11[0], 216.65, 0.05, "temperature at 11 km geopotential")
	rel_close(tp11[1], 22632.0, 0.005, "pressure at 11 km geopotential")

	# Monotonic decay, no NaNs, and a clean zero at the boundary.
	var prev_p: float = 1e30
	var prev_rho: float = 1e30
	var monotonic := true
	var finite := true
	for i in range(0, 701):
		var h: float = float(i) * 100.0
		var p: float = CelestialBody.pressure(h)
		var rho: float = CelestialBody.density(h)
		if not is_finite(p) or not is_finite(rho) or p < 0.0 or rho < 0.0:
			finite = false
		if p > prev_p + 1e-9 or rho > prev_rho + 1e-12:
			monotonic = false
		prev_p = p
		prev_rho = rho
	ok(finite, "pressure and density stay finite and non-negative 0-70 km")
	ok(monotonic, "pressure and density decrease monotonically with altitude")
	close(CelestialBody.density(CelestialBody.ATMO_TOP), 0.0, 1e-12,
		  "density is exactly zero at the 70 km boundary")
	ok(CelestialBody.density(69999.0) < 1e-7, "density negligible just below the top")
	close(CelestialBody.pressure_ratio(0.0), 1.0, 1e-9, "pressure ratio is 1 at sea level")

	# Hydrostatic consistency: dP/dh must equal -rho*g within each layer.
	var worst: float = 0.0
	for h in [500.0, 3000.0, 8000.0, 15000.0, 25000.0, 40000.0]:
		var dh: float = 1.0
		var dpdh: float = (CelestialBody.pressure(h + dh) - CelestialBody.pressure(h - dh)) \
			/ (2.0 * dh)
		# Model uses geopotential altitude, so compare against g0 scaled by the
		# geometric-to-geopotential Jacobian (R/(R+h))^2.
		var jac: float = pow(CelestialBody.RADIUS / (CelestialBody.RADIUS + h), 2.0)
		var expect: float = -CelestialBody.density(h) * CelestialBody.G0 * jac
		worst = maxf(worst, absf(dpdh - expect) / absf(expect))
	ok(worst < 0.01, "hydrostatic balance dP/dh = -rho*g holds",
	   "worst relative error %.4f" % worst)


func test_gravity() -> void:
	section("Gravity")
	var r := Vec3d.c(CelestialBody.RADIUS, 0.0, 0.0)
	var g: Vec3d = CelestialBody.gravity_at(r)
	close(g.length(), 9.81, 1e-6, "|g| at the surface")
	ok(g.normalized().dot(r.normalized()) < -0.9999, "gravity points inward")

	# Inverse-square: double the radius, quarter the acceleration.
	var g2: Vec3d = CelestialBody.gravity_at(r.mul(2.0))
	rel_close(g2.length(), g.length() / 4.0, 1e-12, "inverse-square scaling")


func test_orbit_elements() -> void:
	section("Orbital elements")

	# --- circular equatorial orbit --------------------------------------
	var rr: float = CelestialBody.RADIUS + 100000.0
	var vc: float = sqrt(CelestialBody.MU / rr)
	var r1 := Vec3d.c(rr, 0.0, 0.0)
	var v1 := Vec3d.c(0.0, 0.0, -vc)          ## eastward at longitude 0
	var e1: Orbit.Elements = Orbit.from_state(r1, v1)
	rel_close(e1.semi_major, rr, 1e-12, "circular: a == r")
	ok(e1.eccentricity < 1e-12, "circular: e ~ 0", "e=%s" % sci(e1.eccentricity))
	close(e1.inclination, 0.0, 1e-12, "circular: inclination 0")
	close(e1.apoapsis, 100000.0, 1e-6, "circular: apoapsis altitude")
	close(e1.periapsis, 100000.0, 1e-6, "circular: periapsis altitude")
	rel_close(e1.period, TAU * sqrt(pow(rr, 3.0) / CelestialBody.MU), 1e-12,
			  "circular: period matches Kepler's third law")
	ok(e1.closed, "circular orbit flagged closed")

	# --- elliptical orbit from known apsides ----------------------------
	var rp: float = CelestialBody.RADIUS + 80000.0
	var ra: float = CelestialBody.RADIUS + 400000.0
	var a: float = (rp + ra) * 0.5
	var e_exp: float = (ra - rp) / (ra + rp)
	var vp: float = sqrt(CelestialBody.MU * (2.0 / rp - 1.0 / a))
	var r2 := Vec3d.c(rp, 0.0, 0.0)
	var v2 := Vec3d.c(0.0, 0.0, -vp)
	var e2: Orbit.Elements = Orbit.from_state(r2, v2)
	rel_close(e2.semi_major, a, 1e-12, "ellipse: semi-major axis")
	rel_close(e2.eccentricity, e_exp, 1e-12, "ellipse: eccentricity")
	close(e2.periapsis, 80000.0, 1e-4, "ellipse: periapsis altitude")
	close(e2.apoapsis, 400000.0, 1e-4, "ellipse: apoapsis altitude")
	close(e2.true_anomaly, 0.0, 1e-9, "ellipse: starts at periapsis (nu=0)")
	close(e2.time_to_apoapsis, e2.period * 0.5, 1e-6,
		  "ellipse: apoapsis is half a period from periapsis")

	# Vis-viva must hold everywhere on the conic.
	var worst: float = 0.0
	for i in range(24):
		var nu: float = TAU * float(i) / 24.0
		var p: Vec3d = Orbit.position_at_true_anomaly(e2, nu)
		if p == null:
			continue
		var expect: float = Orbit.vis_viva_speed(p.length(), e2.semi_major)
		# Reconstruct velocity from the conic and compare speed.
		var h: float = e2.ang_momentum.length()
		var vr: float = CelestialBody.MU / h * e2.eccentricity * sin(nu)
		var vt: float = h / p.length()
		var got: float = sqrt(vr * vr + vt * vt)
		worst = maxf(worst, absf(got - expect) / expect)
	ok(worst < 1e-12, "ellipse: vis-viva holds around the orbit",
	   "worst rel error %s" % sci(worst))

	# --- inclined orbit --------------------------------------------------
	var inc: float = deg_to_rad(37.0)
	var r3 := Vec3d.c(rr, 0.0, 0.0)
	var v3 := Vec3d.c(0.0, vc * sin(inc), -vc * cos(inc))
	var e3: Orbit.Elements = Orbit.from_state(r3, v3)
	close(rad_to_deg(e3.inclination), 37.0, 1e-9, "inclined: inclination recovered")
	ok(e3.eccentricity < 1e-12, "inclined: still circular")

	# Retrograde orbits must read as inclination > 90 degrees.
	var v4 := Vec3d.c(0.0, 0.0, vc)
	var e4: Orbit.Elements = Orbit.from_state(r3, v4)
	close(rad_to_deg(e4.inclination), 180.0, 1e-9, "retrograde: inclination 180")

	# --- hyperbolic ------------------------------------------------------
	var vesc: float = CelestialBody.escape_speed(rr)
	var e5: Orbit.Elements = Orbit.from_state(r1, Vec3d.c(0.0, 0.0, -vesc * 1.2))
	ok(e5.eccentricity > 1.0, "hyperbolic: e > 1", "e=%.4f" % e5.eccentricity)
	ok(not e5.closed, "hyperbolic: flagged open")
	ok(e5.semi_major < 0.0, "hyperbolic: a < 0")

	# Sampling must produce a drawable conic in both cases.
	ok(Orbit.sample(e2, 64).size() > 60, "closed conic samples")
	ok(Orbit.sample(e5, 64).size() > 10, "open conic samples")


func test_kepler_propagation() -> void:
	section("Kepler propagation (universal variables)")

	# Circular orbit: after exactly one period we must be back where we started.
	var rr: float = CelestialBody.RADIUS + 200000.0
	var vc: float = sqrt(CelestialBody.MU / rr)
	var r0 := Vec3d.c(rr, 0.0, 0.0)
	var v0 := Vec3d.c(0.0, 0.0, -vc)
	var period: float = TAU * sqrt(pow(rr, 3.0) / CelestialBody.MU)
	var res: Array = Orbit.propagate(r0, v0, period)
	close((res[0] as Vec3d).sub(r0).length(), 0.0, 1e-3,
		  "circular: closes after one period (position)")
	close((res[1] as Vec3d).sub(v0).length(), 0.0, 1e-6,
		  "circular: closes after one period (velocity)")

	# Half a period must land on the antipode.
	var half: Array = Orbit.propagate(r0, v0, period * 0.5)
	close((half[0] as Vec3d).add(r0).length(), 0.0, 1e-3,
		  "circular: half period reaches the antipode")

	# Elliptical: elements must be invariant under propagation.
	var rp: float = CelestialBody.RADIUS + 90000.0
	var ra: float = CelestialBody.RADIUS + 900000.0
	var a: float = (rp + ra) * 0.5
	var vp: float = sqrt(CelestialBody.MU * (2.0 / rp - 1.0 / a))
	var er0 := Vec3d.c(rp, 0.0, 0.0)
	var ev0 := Vec3d.c(0.0, 0.35 * vp, -0.93675 * vp)   ## inclined ellipse
	var before: Orbit.Elements = Orbit.from_state(er0, ev0)
	var worst_a: float = 0.0
	var worst_e: float = 0.0
	var worst_i: float = 0.0
	var cr: Vec3d = er0
	var cv: Vec3d = ev0
	for _i in range(40):
		var r2: Array = Orbit.propagate(cr, cv, before.period / 40.0)
		cr = r2[0]; cv = r2[1]
		var el: Orbit.Elements = Orbit.from_state(cr, cv)
		worst_a = maxf(worst_a, absf(el.semi_major - before.semi_major) / before.semi_major)
		worst_e = maxf(worst_e, absf(el.eccentricity - before.eccentricity))
		worst_i = maxf(worst_i, absf(el.inclination - before.inclination))
	ok(worst_a < 1e-10, "ellipse: a invariant under propagation", "%s" % sci(worst_a))
	ok(worst_e < 1e-10, "ellipse: e invariant under propagation", "%s" % sci(worst_e))
	ok(worst_i < 1e-10, "ellipse: i invariant under propagation", "%s" % sci(worst_i))
	close(cr.sub(er0).length(), 0.0, 1.0,
		  "ellipse: 40 sub-steps close the full orbit")

	# Negative dt must undo a forward step exactly.
	var fwd: Array = Orbit.propagate(er0, ev0, 1234.5)
	var back: Array = Orbit.propagate(fwd[0], fwd[1], -1234.5)
	close((back[0] as Vec3d).sub(er0).length(), 0.0, 1e-4, "propagation is reversible")

	# Hyperbolic propagation must not blow up.
	var vesc: float = CelestialBody.escape_speed(rr) * 1.15
	var hres: Array = Orbit.propagate(r0, Vec3d.c(0.0, 0.0, -vesc), 500.0)
	ok((hres[0] as Vec3d).length() > rr, "hyperbolic: propagates outward")
	ok(is_finite((hres[0] as Vec3d).length()), "hyperbolic: stays finite")


func test_energy_conservation() -> void:
	section("RK4 integrator conservation (engine off, vacuum)")
	var v := Vessel.new(0.0, 0.0)
	var rr: float = CelestialBody.RADIUS + 120000.0
	var vc: float = sqrt(CelestialBody.MU / rr)
	v.clamped = false
	v.throttle = 0.0
	v.engine_enabled = false
	v.state.r = Vec3d.c(rr, 0.0, 0.0)
	v.state.v = Vec3d.c(0.0, 0.0, -vc)
	v.state.w = Vec3d.zero()

	var e0: Orbit.Elements = v.orbit()
	var energy0: float = e0.specific_energy
	var h0: float = e0.ang_momentum.length()
	var period: float = e0.period

	var dt: float = 0.02
	var steps: int = int(period / dt)
	for _i in range(steps):
		v.step(dt)

	var e1: Orbit.Elements = v.orbit()
	var de: float = absf(e1.specific_energy - energy0) / absf(energy0)
	var dh: float = absf(e1.ang_momentum.length() - h0) / h0
	var dr: float = absf(e1.semi_major - e0.semi_major) / e0.semi_major

	ok(de < 1e-9, "specific orbital energy conserved over one orbit",
	   "relative drift %s" % sci(de))
	ok(dh < 1e-9, "angular momentum conserved over one orbit",
	   "relative drift %s" % sci(dh))
	ok(dr < 1e-9, "semi-major axis conserved", "relative drift %s" % sci(dr))
	ok(e1.eccentricity < 1e-7, "orbit stays circular",
	   "e drifted to %s" % sci(e1.eccentricity))

	# Position after a full period should match the Kepler solution closely.
	var kep: Array = Orbit.propagate(Vec3d.c(rr, 0.0, 0.0), Vec3d.c(0.0, 0.0, -vc),
									 float(steps) * dt)
	var miss: float = (kep[0] as Vec3d).sub(v.state.r).length()
	ok(miss < 5.0, "RK4 tracks the analytic Kepler solution",
	   "position difference %.3f m after one orbit" % miss)

	# Quaternion must stay a unit quaternion.
	var s: Vessel.State = v.state
	var qn: float = sqrt(s.qw * s.qw + s.qx * s.qx + s.qy * s.qy + s.qz * s.qz)
	close(qn, 1.0, 1e-12, "attitude quaternion stays normalised")


func test_engine_model() -> void:
	section("Engine model")
	var st: Array = VesselConfig.stages()
	var s1: Dictionary = st[0]
	var s2: Dictionary = st[1]

	# Mass flow is constant; only thrust varies with ambient pressure.
	var mdot: float = VesselConfig.mass_flow_max(s1)
	rel_close(mdot, s1["thrust_vac"] / (CelestialBody.G0 * s1["isp_vac"]), 1e-12,
			  "stage 1: mdot = F_vac / (g0 * Isp_vac)")
	rel_close(VesselConfig.thrust_at(s1, 0.0, 1.0), s1["thrust_vac"], 1e-12,
			  "stage 1: vacuum thrust matches rating")
	rel_close(VesselConfig.thrust_at(s1, 1.0, 1.0),
			  s1["thrust_vac"] * s1["isp_sl"] / s1["isp_vac"], 1e-12,
			  "stage 1: sea-level thrust scales as Isp_sl/Isp_vac")

	# Throttle must be linear in mass flow and thrust.
	rel_close(VesselConfig.thrust_at(s1, 0.0, 0.5),
			  VesselConfig.thrust_at(s1, 0.0, 1.0) * 0.5, 1e-12,
			  "thrust is linear in throttle")

	rel_close(VesselConfig.burn_time(s1), 101.6, 0.01, "stage 1 burn time ~101.6 s")
	rel_close(VesselConfig.burn_time(s2), 82.7, 0.01, "stage 2 burn time ~82.7 s")

	# Liftoff thrust-to-weight.
	var m0: float = VesselConfig.total_mass(0, s1["fuel_max"])
	close(m0, 16500.0, 1e-6, "liftoff mass 16 500 kg")
	var f_sl: float = VesselConfig.thrust_at(s1, 1.0, 1.0)
	var twr: float = f_sl / (m0 * CelestialBody.surface_gravity())
	ok(twr > 1.2 and twr < 1.8, "liftoff TWR is in a sane range", "TWR=%.3f" % twr)

	# Tsiolkovsky, computed independently.
	var dv1: float = s1["isp_vac"] * CelestialBody.G0 * log(m0 / (m0 - s1["fuel_max"]))
	rel_close(VesselConfig.stage_delta_v(0, s1["fuel_max"]), dv1, 1e-12,
			  "stage 1 delta-v matches the rocket equation")
	var m0b: float = VesselConfig.total_mass(1, s2["fuel_max"])
	var dv2: float = s2["isp_vac"] * CelestialBody.G0 * log(m0b / (m0b - s2["fuel_max"]))
	rel_close(VesselConfig.stage_delta_v(1, s2["fuel_max"]), dv2, 1e-12,
			  "stage 2 delta-v matches the rocket equation")
	var total: float = VesselConfig.delta_v_remaining(0, s1["fuel_max"])
	rel_close(total, dv1 + dv2, 1e-12, "total delta-v is the sum of stages")
	ok(total > 3600.0, "vehicle has enough delta-v for orbit (>3400 m/s needed)",
	   "%.0f m/s available" % total)

	# Cd curve: transonic peak in the right place, monotone tails.
	ok(VesselConfig.cd_axial(1.05) > VesselConfig.cd_axial(0.5),
	   "Cd rises through the transonic region")
	ok(VesselConfig.cd_axial(1.05) > VesselConfig.cd_axial(3.0),
	   "Cd falls again at high supersonic")
	ok(VesselConfig.cd_axial(-1.0) == VesselConfig.cd_axial(0.0),
	   "Cd handles negative Mach input")
	ok(VesselConfig.cd_axial(1e6) > 0.0, "Cd bounded at extreme Mach")


func test_mass_properties() -> void:
	section("Mass properties and static stability")
	var s1: Dictionary = VesselConfig.stages()[0]
	var full: Dictionary = VesselConfig.mass_properties(0, s1["fuel_max"])
	var empty: Dictionary = VesselConfig.mass_properties(0, 0.0)

	close(full["mass"], 16500.0, 1e-6, "full stack mass")
	close(empty["mass"], 16500.0 - s1["fuel_max"], 1e-6, "stage-1 burnout mass")
	ok(full["i_transverse"] > full["i_axial"],
	   "transverse inertia exceeds axial (it is a long thin rocket)")

	# The vehicle must be statically stable: centre of mass ahead of the centre
	# of pressure, by at least one calibre, through the whole burn.
	var worst: float = 1e30
	var stable := true
	for i in range(21):
		var fuel: float = s1["fuel_max"] * float(i) / 20.0
		var mp: Dictionary = VesselConfig.mass_properties(0, fuel)
		var margin: float = (mp["com_y"] - s1["cop_y"]) / (2.0 * VesselConfig.S1_RADIUS)
		worst = minf(worst, margin)
		if margin <= 0.0:
			stable = false
	ok(stable, "CoM stays ahead of CoP for every propellant level")
	ok(worst >= 1.0, "static margin at least one calibre throughout",
	   "worst %.2f calibres" % worst)

	# After separation the upper stage must still be a sane rigid body.
	var up: Dictionary = VesselConfig.mass_properties(1, VesselConfig.stages()[1]["fuel_max"])
	close(up["mass"], 4400.0, 1e-6, "upper stage + payload mass")
	ok(up["i_transverse"] > 0.0 and up["i_axial"] > 0.0, "upper stage inertia positive")

	# Burning propellant must strictly reduce mass, and CoM must move.
	ok(empty["mass"] < full["mass"], "burning propellant reduces mass")
	ok(absf(empty["com_y"] - full["com_y"]) > 0.5,
	   "centre of mass shifts as the tank drains",
	   "%.2f m -> %.2f m" % [full["com_y"], empty["com_y"]])


func test_aero_stability() -> void:
	section("Aerodynamics")
	# Put the vehicle in dense air at speed, at a positive angle of attack, and
	# confirm the aerodynamic moment pushes the nose back toward the wind.
	var v := Vessel.new(0.0, 0.0)
	v.clamped = false
	v.engine_enabled = false
	v.throttle = 0.0
	var alt: float = 8000.0
	var rr: float = CelestialBody.RADIUS + alt
	v.state.r = Vec3d.c(rr, 0.0, 0.0)

	# Nose along +X (straight up), flying with a lateral component toward -Z
	# (east). Together with the planet's rotation that gives a positive AoA.
	var up := Vec3d.c(1.0, 0.0, 0.0)
	var east := Vec3d.c(0.0, 0.0, -1.0)
	var north := Vec3d.c(0.0, 1.0, 0.0)
	var q: Array = Vessel.quat_from_basis(north, up, east)
	v.state.qw = q[0]; v.state.qx = q[1]; v.state.qy = q[2]; v.state.qz = q[3]
	v.state.w = Vec3d.zero()
	# 400 m/s mostly up, tilted 10 degrees toward east.
	var ang: float = deg_to_rad(10.0)
	v.state.v = up.mul(400.0 * cos(ang)).add(east.mul(400.0 * sin(ang))) \
		.add(CelestialBody.omega().cross(v.state.r))
	v.ctl = Vec3d.zero()

	var d: Dictionary = v._derivative(v.state, true)
	var aoa: float = v.tel["aoa"]
	ok(aoa > 8.0 and aoa < 12.0, "angle of attack measured correctly",
	   "%.2f deg (expected ~10)" % aoa)
	ok(v.tel["q_dyn"] > 0.0, "dynamic pressure positive", "%.0f Pa" % v.tel["q_dyn"])
	ok(v.tel["drag"] > 0.0, "drag force positive", "%.0f N" % v.tel["drag"])

	# Restoring moment: the body must rotate its nose toward the velocity, i.e.
	# angular acceleration about +X (which carries +Y toward +Z == east).
	var dw: Vec3d = d["dw"]
	ok(dw.x > 0.0, "aerodynamic moment is restoring (weathercocks into the wind)",
	   "dw/dt about body X = %+.4f rad/s^2" % dw.x)

	# Drag must oppose the relative wind.
	var vrel: Vec3d = v.surface_velocity()
	var g: Vec3d = CelestialBody.gravity_at(v.state.r)
	var nongrav: Vec3d = (d["dv"] as Vec3d).sub(g)
	ok(nongrav.dot(vrel) < 0.0, "net aerodynamic force opposes the relative wind")

	# Damping: with the nose exactly on the wind, a body rate must be opposed.
	var v2 := Vessel.new(0.0, 0.0)
	v2.clamped = false
	v2.engine_enabled = false
	v2.throttle = 0.0
	v2.state.r = Vec3d.c(rr, 0.0, 0.0)
	v2.state.qw = q[0]; v2.state.qx = q[1]; v2.state.qy = q[2]; v2.state.qz = q[3]
	v2.state.v = up.mul(400.0).add(CelestialBody.omega().cross(v2.state.r))
	v2.state.w = Vec3d.c(0.2, 0.0, 0.0)
	v2.ctl = Vec3d.zero()
	var d2: Dictionary = v2._derivative(v2.state, true)
	ok((d2["dw"] as Vec3d).x < 0.0, "aerodynamic pitch damping opposes body rate",
	   "dw/dt = %+.4f rad/s^2 for w = +0.2" % (d2["dw"] as Vec3d).x)

	# No air, no aerodynamic force.
	var v3 := Vessel.new(0.0, 0.0)
	v3.clamped = false
	v3.engine_enabled = false
	v3.throttle = 0.0
	v3.state.r = Vec3d.c(CelestialBody.RADIUS + 100000.0, 0.0, 0.0)
	v3.state.v = Vec3d.c(0.0, 0.0, -2200.0)
	v3._derivative(v3.state, true)
	close(v3.tel["q_dyn"], 0.0, 1e-12, "no dynamic pressure above the atmosphere")
	close(v3.tel["drag"], 0.0, 1e-12, "no drag above the atmosphere")


func test_terminal_velocity() -> void:
	section("Drag law and terminal velocity")
	# Terminal velocity solves  m g = 1/2 rho v^2 Cd A. Because Cd depends on
	# Mach, and Mach on v, solve the fixed point first.
	var alt: float = 5000.0
	var rr: float = CelestialBody.RADIUS + alt
	var rho: float = CelestialBody.density(alt)
	var area: float = VesselConfig.stages()[0]["ref_area"]
	var a_sound: float = CelestialBody.speed_of_sound(alt)

	var v := Vessel.new(0.0, 0.0)
	v.clamped = false
	v.engine_enabled = false
	v.throttle = 0.0
	v.state.fuel = 0.0                       ## spent booster, still attached
	v.state.r = Vec3d.c(rr, 0.0, 0.0)
	var m: float = v.mass()
	var g: float = CelestialBody.MU / (rr * rr)

	var vt: float = 300.0
	for _i in range(200):
		var cd_i: float = VesselConfig.cd_axial(vt / a_sound)
		vt = sqrt(2.0 * m * g / (rho * cd_i * area))

	# Fly nose-first straight down at exactly that speed, relative to the air.
	var up := Vec3d.c(1.0, 0.0, 0.0)
	var east := Vec3d.c(0.0, 0.0, -1.0)
	var north := Vec3d.c(0.0, 1.0, 0.0)
	# Nose down: body +Y along -up. Negate north too, so (X,Y,Z) stays
	# right-handed -- (-north) x (-up) == north x up == east.
	var q: Array = Vessel.quat_from_basis(north.neg(), up.neg(), east)
	v.state.qw = q[0]; v.state.qx = q[1]; v.state.qy = q[2]; v.state.qz = q[3]
	v.state.w = Vec3d.zero()
	v.state.v = CelestialBody.omega().cross(v.state.r).sub(up.mul(vt))
	v.ctl = Vec3d.zero()

	var d: Dictionary = v._derivative(v.state, true)
	close(v.tel["aoa"], 0.0, 1e-6, "falling nose-first gives zero angle of attack")

	# Drag magnitude must equal the closed-form 1/2 rho v^2 Cd A.
	var cd: float = VesselConfig.cd_axial(vt / a_sound)
	var expect_drag: float = 0.5 * rho * vt * vt * cd * area
	rel_close(v.tel["drag"], expect_drag, 1e-12,
			  "drag equals 1/2 rho v^2 Cd A")
	rel_close(v.tel["q_dyn"], 0.5 * rho * vt * vt, 1e-12,
			  "dynamic pressure equals 1/2 rho v^2")

	# At terminal velocity the net acceleration must vanish.
	var acc: float = (d["dv"] as Vec3d).length()
	ok(acc < 1e-6 * g, "net acceleration is zero at terminal velocity",
	   "|a| = %s m/s^2 at v_t = %.2f m/s" % [sci(acc), vt])

	# Below terminal velocity the vehicle must still be accelerating downward,
	# above it, decelerating -- i.e. terminal velocity is a stable attractor.
	for factor in [0.6, 1.4]:
		var vv := Vessel.new(0.0, 0.0)
		vv.clamped = false
		vv.engine_enabled = false
		vv.throttle = 0.0
		vv.state.fuel = 0.0
		vv.state.r = Vec3d.c(rr, 0.0, 0.0)
		vv.state.qw = q[0]; vv.state.qx = q[1]; vv.state.qy = q[2]; vv.state.qz = q[3]
		vv.state.v = CelestialBody.omega().cross(vv.state.r).sub(up.mul(vt * factor))
		vv.ctl = Vec3d.zero()
		var dd: Dictionary = vv._derivative(vv.state, true)
		var a_up: float = (dd["dv"] as Vec3d).dot(up)
		if factor < 1.0:
			ok(a_up < 0.0, "below v_t the vehicle still accelerates downward",
			   "a.up = %+.4f at %.0f%% of v_t" % [a_up, factor * 100.0])
		else:
			ok(a_up > 0.0, "above v_t drag decelerates the vehicle",
			   "a.up = %+.4f at %.0f%% of v_t" % [a_up, factor * 100.0])

	# Dynamic check: a long fall must converge toward the local terminal
	# velocity rather than running away toward free-fall speed.
	var f := Vessel.new(0.0, 0.0)
	f.clamped = false
	f.engine_enabled = false
	f.throttle = 0.0
	f.state.fuel = 0.0
	f.state.r = Vec3d.c(CelestialBody.RADIUS + 30000.0, 0.0, 0.0)
	f.state.qw = q[0]; f.state.qx = q[1]; f.state.qy = q[2]; f.state.qz = q[3]
	f.state.v = CelestialBody.omega().cross(f.state.r)
	f.ctl = Vec3d.zero()
	var fell: float = 0.0
	for _i in range(30000):
		f.step(0.01)
		if f.altitude() < 3000.0 or f.status == Vessel.Status.CRASHED:
			break
	fell = 30000.0 - f.altitude()
	var v_end: float = f.surface_velocity().length()
	var v_freefall: float = sqrt(2.0 * 9.81 * fell)
	ok(v_end < v_freefall * 0.75, "drag holds the fall well below free-fall speed",
	   "%.0f m/s after %.0f m vs %.0f m/s in vacuum" % [v_end, fell, v_freefall])
	ok(f.tel["drag"] > 0.0, "drag acting throughout the fall")


func test_attitude_dynamics() -> void:
	section("Attitude dynamics")
	# Torque-free rotation in vacuum: angular momentum in the WORLD frame must
	# be conserved in both magnitude and direction.
	var v := Vessel.new(0.0, 0.0)
	v.clamped = false
	v.engine_enabled = false
	v.throttle = 0.0
	v.ctl = Vec3d.zero()
	v.state.r = Vec3d.c(CelestialBody.RADIUS + 200000.0, 0.0, 0.0)
	v.state.v = Vec3d.c(0.0, 0.0, -sqrt(CelestialBody.MU / (CelestialBody.RADIUS + 200000.0)))
	v.state.w = Vec3d.c(0.35, 0.15, -0.22)

	var mp: Dictionary = VesselConfig.mass_properties(v.stage_index, v.state.fuel)
	var l_body := Vec3d.c(mp["i_transverse"] * v.state.w.x,
						  mp["i_axial"] * v.state.w.y,
						  mp["i_transverse"] * v.state.w.z)
	var l0: Vec3d = l_body.rotated_by_quat(v.state.qw, v.state.qx, v.state.qy, v.state.qz)

	for _i in range(6000):
		v.step(0.01)

	var mp2: Dictionary = VesselConfig.mass_properties(v.stage_index, v.state.fuel)
	var l_body2 := Vec3d.c(mp2["i_transverse"] * v.state.w.x,
						   mp2["i_axial"] * v.state.w.y,
						   mp2["i_transverse"] * v.state.w.z)
	var l1: Vec3d = l_body2.rotated_by_quat(v.state.qw, v.state.qx, v.state.qy, v.state.qz)

	rel_close(l1.length(), l0.length(), 1e-9,
			  "torque-free: |angular momentum| conserved")
	ok(l1.normalized().dot(l0.normalized()) > 1.0 - 1e-9,
	   "torque-free: angular momentum direction fixed in inertial space")

	var s: Vessel.State = v.state
	close(sqrt(s.qw * s.qw + s.qx * s.qx + s.qy * s.qy + s.qz * s.qz), 1.0, 1e-12,
		  "quaternion still normalised after 60 s of tumbling")

	# The SAS must null a tumble.
	v.state.w = Vec3d.c(0.25, 0.10, -0.18)
	for _i in range(4000):
		v.ctl = Autopilot.stabilise(v)
		v.step(0.01)
	ok(v.state.w.length() < 1e-3, "SAS stabilise mode kills rotation",
	   "residual rate %s rad/s" % sci(v.state.w.length()))

	# Point-at must converge on a commanded direction.
	var target := Vec3d.c(0.0, 0.0, -1.0)
	for _i in range(9000):
		v.ctl = Autopilot.point_at(v, target)
		v.step(0.01)
	var err: float = rad_to_deg(acos(clampf(v.state.nose().dot(target), -1.0, 1.0)))
	ok(err < 1.0, "SAS point-at converges on the commanded attitude",
	   "residual error %.3f deg" % err)


func test_full_ascent() -> void:
	section("Full ascent to orbit (autopilot flying a gravity turn)")
	var v := Vessel.new(0.0, 0.0)
	var ap := Autopilot.new()
	v.release_clamp()

	var dt: float = 0.02
	var t: float = 0.0
	var drag_loss: float = 0.0
	var gravity_loss: float = 0.0
	var prop_start: float = v.state.fuel
	var mass_start: float = v.mass()
	var max_alt: float = 0.0
	var separated_at: float = -1.0

	while t < 1400.0:
		var before_stage: int = v.stage_index
		ap.update(v, dt)
		v.step(dt)
		if v.stage_index != before_stage and separated_at < 0.0:
			separated_at = t

		# Loss accounting, integrated along the trajectory.
		var m: float = v.mass()
		drag_loss += v.tel["drag"] / m * dt
		var vv: Vec3d = v.state.v
		if vv.length() > 1.0:
			var g: Vec3d = CelestialBody.gravity_at(v.state.r)
			gravity_loss += -g.dot(vv.normalized()) * dt
		max_alt = maxf(max_alt, v.altitude())

		t += dt
		if v.status == Vessel.Status.CRASHED:
			break
		if ap.phase == Autopilot.Phase.DONE or ap.phase == Autopilot.Phase.FAILED:
			break

	var el: Orbit.Elements = v.orbit()
	print("      flight time      %.1f s" % t)
	print("      autopilot phase  %s" % ap.status_text)
	print("      apoapsis         %.2f km" % (el.apoapsis / 1000.0))
	print("      periapsis        %.2f km" % (el.periapsis / 1000.0))
	print("      eccentricity     %.5f" % el.eccentricity)
	print("      inclination      %.4f deg" % rad_to_deg(el.inclination))
	print("      orbital speed    %.1f m/s" % v.state.v.length())
	print("      period           %.1f s" % el.period)
	print("      max dynamic q    %.1f kPa" % (v.max_q / 1000.0))
	print("      max g load       %.2f g" % v.max_g)
	print("      stage sep at     %.1f s" % separated_at)
	print("      propellant left  %.0f kg of %.0f" % [v.state.fuel,
			VesselConfig.stages()[1]["fuel_max"]])
	print("      drag loss        %.0f m/s" % drag_loss)
	print("      gravity loss     %.0f m/s" % gravity_loss)
	print("      delta-v left     %.0f m/s" % VesselConfig.delta_v_remaining(
			v.stage_index, v.state.fuel))

	ok(v.status != Vessel.Status.CRASHED, "vehicle survived the ascent")
	ok(ap.phase == Autopilot.Phase.DONE, "autopilot completed its program",
	   "phase = %s" % ap.status_text)
	ok(el.closed, "final trajectory is a closed orbit")
	ok(el.periapsis > CelestialBody.ATMO_TOP,
	   "periapsis is above the atmosphere -- a stable orbit",
	   "%.2f km > %.0f km" % [el.periapsis / 1000.0, CelestialBody.ATMO_TOP / 1000.0])
	ok(el.eccentricity < 0.02, "orbit is near-circular",
	   "e = %.4f" % el.eccentricity)
	ok(absf(el.apoapsis - el.periapsis) < 12000.0,
	   "apsides are close together",
	   "Ap-Pe = %.1f km" % ((el.apoapsis - el.periapsis) / 1000.0))
	ok(v.status == Vessel.Status.ORBIT, "vessel reports ORBIT status")

	# Sanity-check the flight profile against real launch-vehicle numbers.
	ok(v.max_q > 10000.0 and v.max_q < 90000.0,
	   "max dynamic pressure is realistic (10-90 kPa)",
	   "%.1f kPa" % (v.max_q / 1000.0))
	ok(v.max_g < 8.0, "peak acceleration stays survivable", "%.2f g" % v.max_g)
	ok(gravity_loss > 500.0 and gravity_loss < 2500.0,
	   "gravity losses in the expected band for a gravity turn",
	   "%.0f m/s" % gravity_loss)
	ok(drag_loss > 10.0 and drag_loss < 400.0,
	   "drag losses in the expected band", "%.0f m/s" % drag_loss)
	ok(separated_at > 0.0, "staging occurred")

	# Orbital speed must agree with vis-viva at the current radius.
	var expect_v: float = Orbit.vis_viva_speed(v.state.r.length(), el.semi_major)
	rel_close(v.state.v.length(), expect_v, 1e-9,
			  "final speed satisfies vis-viva")

	# Launching due east from the equator must give a near-equatorial orbit.
	ok(rad_to_deg(el.inclination) < 3.0, "eastward equatorial launch stays equatorial",
	   "%.3f deg" % rad_to_deg(el.inclination))

	# And the orbit must be prograde (we banked the planet's rotation).
	ok(el.ang_momentum.y > 0.0, "orbit is prograde (with the planet's spin)")

	# Once in orbit, on-rails warp must preserve the orbit exactly.
	var a_before: float = el.semi_major
	var e_before: float = el.eccentricity
	v.throttle = 0.0
	var warped: bool = v.warp(el.period)
	ok(warped, "time warp permitted in a vacuum orbit")
	var el2: Orbit.Elements = v.orbit()
	rel_close(el2.semi_major, a_before, 1e-9, "warp preserves semi-major axis")
	close(el2.eccentricity, e_before, 1e-9, "warp preserves eccentricity")
