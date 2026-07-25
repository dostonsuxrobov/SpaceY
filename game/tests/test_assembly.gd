extends SceneTree

## Headless verification of the rocket-assembly data layer -- PartCatalogue and
## VehicleDesign.
##
##   godot --headless --path game --script res://tests/test_assembly.gd
##
## Same discipline as tests/test_physics.gd: every figure is checked against the
## rule it claims to obey -- the catalogue's own propellant-density and mass-
## fraction rules, Tsiolkovsky, Barrowman, and mass/moment sums recomputed
## straight from the placed parts -- rather than against recorded output. The
## last section installs a built design and flies the real autopilot to orbit on
## it, which is the only check that proves compile() speaks the flight model's
## language.

var passed: int = 0
var failed: int = 0
var _section: String = ""


func _init() -> void:
	print("\n=============== SpaceY assembly verification ===============\n")
	test_catalogue()
	test_editing()
	test_geometry()
	test_compiled_stages()
	test_mass_bookkeeping()
	test_delta_v()
	test_aerodynamics()
	test_validation()
	test_stock_flight()

	print("\n============================================================")
	print("  %d passed, %d failed" % [passed, failed])
	print("============================================================\n")
	quit(1 if failed > 0 else 0)


# ---------------------------------------------------------------------------
# Assertions -- deliberately identical to tests/test_physics.gd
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
# Sweep verdicts
# ---------------------------------------------------------------------------
## Worst deviation seen during a sweep, remembering which item produced it, so a
## single assertion can stand for a whole loop without hiding what failed.
class Worst:
	extends RefCounted
	var value: float = 0.0
	var who: String = "-"

	func note(dev: float, name: String) -> void:
		if dev > value:
			value = dev
			who = name


## One verdict for a sweep of numeric comparisons.
func worst_ok(w: Worst, tol: float, label: String) -> void:
	ok(w.value <= tol, label, "worst %s at %s (tol %s)" % [sci(w.value), w.who, sci(tol)])


## One verdict for a sweep of yes/no checks, naming the offenders.
func none_ok(bad: PackedStringArray, label: String) -> void:
	if bad.is_empty():
		ok(true, label)
	else:
		ok(false, label, "offenders: %s" % clip(", ".join(bad)))


func clip(s: String, n: int = 110) -> String:
	return s if s.length() <= n else s.substr(0, n) + "..."


# ---------------------------------------------------------------------------
# Design fixtures
# ---------------------------------------------------------------------------
## A design from stages given bottom-first, each an array of part ids.
func build(stages: Array) -> VehicleDesign:
	var d := VehicleDesign.new()
	for si in range(stages.size()):
		if si > 0:
			d.add_stage()
		for id in stages[si]:
			d.add_part(id, si)
	return d


## Fins keep this one honest, so it is genuinely flyable -- just short of orbit.
func single_stage() -> VehicleDesign:
	return build([["engine_sustainer", "fins_large", "tank_15_long", "pod_mk1"]])


func three_stage() -> VehicleDesign:
	return build([
		["engine_booster", "fins_large", "tank_18_long", "interstage_18"],
		["engine_sustainer", "tank_15_long", "decoupler_15"],
		["engine_vacuum", "tank_15_short", "pod_mk1"],
	])


## Two dissimilar engines on one stage: exercises the thrust-weighted averaging.
func cluster_stage() -> VehicleDesign:
	return build([["engine_booster", "engine_vacuum", "fins_large",
				   "tank_18_long", "pod_mk1"]])


## Twin identical tanks below, mismatched tanks above: exercises the compiler's
## single volume-conserving propellant cylinder in both the easy and hard case.
func multi_tank() -> VehicleDesign:
	return build([
		["engine_booster", "fins_large", "tank_18_mid", "tank_18_mid", "interstage_18"],
		["engine_vacuum", "tank_18_mid", "tank_15_long", "pod_mk1"],
	])


## Upper stage with no engine and no propellant: the isp = 1 s guard has to keep
## the flight model out of a division by zero.
func dead_top() -> VehicleDesign:
	return build([
		["engine_booster", "fins_large", "tank_18_long", "interstage_18"],
		["pod_mk1"],
	])


func sample_designs() -> Array:
	return [
		["single stage", single_stage()],
		["stock two-stage", VehicleDesign.stock()],
		["three-stage stack", three_stage()],
		["engine cluster", cluster_stage()],
		["multi-tank stages", multi_tank()],
		["dead upper stage", dead_top()],
		["empty design", VehicleDesign.new()],
	]


# ---------------------------------------------------------------------------
# Reading a design without going through the compiler
# ---------------------------------------------------------------------------
func stage_sum(d: VehicleDesign, stage: int, key: String) -> float:
	var t: float = 0.0
	for id in d.parts_in(stage):
		t += float(PartCatalogue.get_part(id)[key])
	return t


func design_sum(d: VehicleDesign, key: String) -> float:
	var t: float = 0.0
	for si in range(d.stage_count()):
		t += stage_sum(d, si, key)
	return t


## Mass at stage `first`'s ignition, straight from the placed parts: everything
## from `first` upward, every tank still full.
func ignition_mass(d: VehicleDesign, first: int) -> float:
	var m: float = 0.0
	for si in range(first, d.stage_count()):
		m += stage_sum(d, si, "dry_mass") + stage_sum(d, si, "propellant")
	return m


func stage_engines(d: VehicleDesign, stage: int) -> Array:
	var out: Array = []
	for id in d.parts_in(stage):
		var p: Dictionary = PartCatalogue.get_part(id)
		if int(p["category"]) == PartCatalogue.Category.ENGINE:
			out.append(p)
	return out


## Thrust-weighted HARMONIC mean of the cluster's vacuum Isp -- the only average
## that conserves total thrust and total mass flow at the same time.
func cluster_isp_vac(engines: Array) -> float:
	var f: float = 0.0
	var f_over_isp: float = 0.0
	for p in engines:
		f += float(p["thrust_vac"])
		f_over_isp += float(p["thrust_vac"]) / float(p["isp_vac"])
	if f_over_isp <= 0.0:
		return 1.0
	return f / f_over_isp


## Sea-level thrust of a cluster: each engine scaled by its own Isp ratio.
func cluster_thrust_sl(engines: Array) -> float:
	var t: float = 0.0
	for p in engines:
		t += float(p["thrust_vac"]) * float(p["isp_sl"]) / float(p["isp_vac"])
	return t


# ---------------------------------------------------------------------------
# The catalogue
# ---------------------------------------------------------------------------
## Every part the palette promises, in palette order.
const EXPECTED_IDS: Array = [
	"engine_booster", "engine_sustainer", "engine_vacuum",
	"tank_18_long", "tank_18_mid", "tank_18_short",
	"tank_15_long", "tank_15_mid", "tank_15_short",
	"interstage_18", "decoupler_15", "pod_mk1",
	"nose_15", "nose_18", "fins_large", "fins_small",
]

## The uniform key set: the editor reads any field of any part without probing
## its category first, so a missing key anywhere is a crash waiting to happen.
const PART_KEYS: Array = [
	"id", "name", "desc", "category", "dry_mass", "length", "radius", "sas_torque",
	"propellant", "fuel_radius", "thrust_vac", "isp_vac", "isp_sl", "gimbal_deg",
	"com_below", "thrust_below", "nose_cn", "cp_offset", "fin_count", "fin_area",
	"fin_lift_slope", "crew",
]

const CATEGORY_LABELS: Array = [
	"Engine", "Propellant tank", "Decoupler", "Crew", "Nose cone", "Fins",
]


func test_catalogue() -> void:
	section("Part catalogue (schema and physical sanity)")
	var all: Array = PartCatalogue.all()
	var ids: Array = PartCatalogue.ids()
	ok(all.size() == EXPECTED_IDS.size(), "the palette holds every documented part",
	   "%d parts" % all.size())
	ok(ids.size() == all.size(), "ids() covers all()")
	ok(", ".join(PackedStringArray(ids)) == ", ".join(PackedStringArray(EXPECTED_IDS)),
	   "ids() are the documented ones, in palette order")

	var dupes := PackedStringArray()
	var seen: Dictionary = {}
	for id in ids:
		if seen.has(id):
			dupes.append(id)
		seen[id] = true
	none_ok(dupes, "part ids are unique")

	var wrong_id := PackedStringArray()
	for id in ids:
		if PartCatalogue.get_part(id).get("id", "") != id:
			wrong_id.append(id)
	none_ok(wrong_id, "get_part() returns the entry that owns the id")
	ok(PartCatalogue.get_part("no_such_part").is_empty(),
	   "get_part() of an unknown id is empty, not a half-built part")
	ok(not PartCatalogue.has_part("no_such_part"), "has_part() rejects an unknown id")
	ok(PartCatalogue.has_part(EXPECTED_IDS[0]), "has_part() accepts a real id")

	# ---- schema ---------------------------------------------------------
	var bad_key := PackedStringArray()
	for p in all:
		for k in PART_KEYS:
			if not p.has(k):
				bad_key.append("%s.%s" % [p.get("id", "?"), k])
		if p.size() != PART_KEYS.size():
			bad_key.append("%s has %d keys" % [p.get("id", "?"), p.size()])
	none_ok(bad_key, "every part carries the whole key set and nothing else")

	# ---- numbers every part must have ------------------------------------
	var bad_mass := PackedStringArray()
	var bad_geom := PackedStringArray()
	var bad_text := PackedStringArray()
	var bad_cat := PackedStringArray()
	for p in all:
		var id: String = p["id"]
		if float(p["dry_mass"]) <= 0.0:
			bad_mass.append(id)
		if float(p["length"]) <= 0.0 or float(p["radius"]) <= 0.0:
			bad_geom.append(id)
		if float(p["sas_torque"]) < 0.0:
			bad_mass.append(id)
		if (p["name"] as String).is_empty() or (p["desc"] as String).is_empty():
			bad_text.append(id)
		var c: int = int(p["category"])
		if c < 0 or c > PartCatalogue.Category.FIN:
			bad_cat.append(id)
	none_ok(bad_mass, "every part has positive dry mass and non-negative SAS torque")
	none_ok(bad_geom, "every part has positive length and radius")
	none_ok(bad_text, "every part has a name and a description")
	none_ok(bad_cat, "every category is a real Category value")

	# ---- engines ---------------------------------------------------------
	var engines: Array = PartCatalogue.in_category(PartCatalogue.Category.ENGINE)
	ok(engines.size() == 3, "three engines in the palette", "%d" % engines.size())
	var bad_eng := PackedStringArray()
	for p in engines:
		var id: String = p["id"]
		if float(p["thrust_vac"]) <= 0.0:
			bad_eng.append("%s thrust" % id)
		if float(p["isp_vac"]) <= 0.0 or float(p["isp_sl"]) <= 0.0:
			bad_eng.append("%s isp" % id)
		if float(p["isp_vac"]) < float(p["isp_sl"]):
			bad_eng.append("%s isp_vac < isp_sl" % id)
		if float(p["gimbal_deg"]) <= 0.0 or float(p["gimbal_deg"]) > 20.0:
			bad_eng.append("%s gimbal" % id)
		# Both stations are measured downward from the mounting plane, so both
		# must land inside the bell rather than somewhere in mid-air.
		if float(p["com_below"]) <= 0.0 or float(p["com_below"]) >= float(p["length"]):
			bad_eng.append("%s com_below" % id)
		if float(p["thrust_below"]) <= 0.0 or float(p["thrust_below"]) > float(p["length"]):
			bad_eng.append("%s thrust_below" % id)
		if float(p["propellant"]) != 0.0 or float(p["fuel_radius"]) != 0.0:
			bad_eng.append("%s carries fuel" % id)
		if int(p["crew"]) != 0 or int(p["fin_count"]) != 0:
			bad_eng.append("%s stray fields" % id)
	none_ok(bad_eng, "every engine has thrust, both Isp figures and a sane gimbal")

	# The booster is the vehicle the rest of the project is sized around.
	var booster: Dictionary = PartCatalogue.get_part("engine_booster")
	close(float(booster["thrust_vac"]), 275000.0, 1e-9, "booster rated at 275 kN vacuum")
	close(float(booster["isp_vac"]), 300.0, 1e-9, "booster Isp_vac 300 s")
	close(float(booster["isp_sl"]), 265.0, 1e-9, "booster Isp_sl 265 s")
	close(float(booster["dry_mass"]), 1200.0, 1e-9, "booster dry mass 1 200 kg")

	# ---- tanks -----------------------------------------------------------
	var tanks: Array = PartCatalogue.in_category(PartCatalogue.Category.TANK)
	ok(tanks.size() == 6, "six tanks in the palette", "%d" % tanks.size())
	var bad_tank := PackedStringArray()
	var wall := Worst.new()
	var frac := Worst.new()
	var dens := Worst.new()
	for p in tanks:
		var id: String = p["id"]
		var r: float = p["radius"]
		var fr: float = p["fuel_radius"]
		if float(p["propellant"]) <= 0.0 or fr <= 0.0:
			bad_tank.append("%s empty" % id)
		if fr >= r:
			bad_tank.append("%s fuel wider than the tank" % id)
		if float(p["thrust_vac"]) != 0.0 or int(p["crew"]) != 0:
			bad_tank.append("%s stray fields" % id)
		if float(p["sas_torque"]) <= 0.0:
			bad_tank.append("%s no avionics" % id)
		# The fuel cylinder has to be inset from the hull by a real wall, and no
		# more than WALL of it. The docblock's fuel_radius = radius - WALL is
		# exact for the 1.8 m class; the 1.5 m tanks are drawn with a 0.03 m wall
		# instead, so only the wide class can be checked against the constant.
		var inset: float = r - fr
		if inset <= 0.0 or inset > PartCatalogue.WALL + 1e-12:
			bad_tank.append("%s wall %.3f m" % [id, inset])
		if absf(r - 0.90) < 1e-12:
			wall.note(absf(fr - (r - PartCatalogue.WALL)), id)
		# The catalogue's two stated rules: 91% propellant mass fraction, and
		# capacities that follow PROP_DENSITY. tank_15_short is the loosest fit
		# to the density rule at ~1.2%.
		frac.note(absf(float(p["dry_mass"]) * 10.0 / float(p["propellant"]) - 1.0), id)
		var nominal: float = PartCatalogue.nominal_propellant(fr, float(p["length"]))
		dens.note(absf(float(p["propellant"]) / nominal - 1.0), id)
	none_ok(bad_tank, "every tank holds propellant inside its own wall")
	worst_ok(wall, 1e-12, "the 1.8 m tanks inset their fuel by exactly WALL")
	worst_ok(frac, 1e-12, "tank dry mass is propellant/10 (91% mass fraction)")
	worst_ok(dens, 0.02, "tank capacity follows PROP_DENSITY * pi * r^2 * L")

	# ---- aerodynamic parts ------------------------------------------------
	var noses: Array = PartCatalogue.in_category(PartCatalogue.Category.NOSE)
	var pods: Array = PartCatalogue.in_category(PartCatalogue.Category.CAPSULE)
	ok(noses.size() == 2 and pods.size() == 1, "two nose cones and one capsule",
	   "%d nose, %d crew" % [noses.size(), pods.size()])
	var bad_nose := PackedStringArray()
	for p in noses + pods:
		var id: String = p["id"]
		if float(p["nose_cn"]) <= 0.0:
			bad_nose.append("%s nose_cn" % id)
		# The pressure centre has to be somewhere on the part itself.
		if float(p["cp_offset"]) <= 0.0 or float(p["cp_offset"]) >= float(p["length"]):
			bad_nose.append("%s cp_offset" % id)
		if float(p["propellant"]) != 0.0 or float(p["thrust_vac"]) != 0.0:
			bad_nose.append("%s stray fields" % id)
	none_ok(bad_nose, "noses and capsules declare a slope and a pressure centre on the part")
	ok(int(pods[0]["crew"]) > 0, "the capsule seats a crew", "%d seats" % int(pods[0]["crew"]))
	ok(int(noses[0]["crew"]) == 0 and int(noses[1]["crew"]) == 0,
	   "nose cones seat nobody")

	# ---- fins -------------------------------------------------------------
	var fins: Array = PartCatalogue.in_category(PartCatalogue.Category.FIN)
	ok(fins.size() == 2, "two fin sets in the palette", "%d" % fins.size())
	var bad_fin := PackedStringArray()
	for p in fins:
		var id: String = p["id"]
		if int(p["fin_count"]) < 2 or int(p["fin_count"]) > 8:
			bad_fin.append("%s fin_count" % id)
		if float(p["fin_area"]) <= 0.0:
			bad_fin.append("%s fin_area" % id)
		# Per radian, referenced to its own planform: 2*pi is the thin-aerofoil
		# ceiling, and the interference factor cannot plausibly beat it twice.
		if float(p["fin_lift_slope"]) <= 1.0 or float(p["fin_lift_slope"]) >= 2.0 * TAU:
			bad_fin.append("%s lift slope" % id)
		if float(p["cp_offset"]) <= 0.0 or float(p["cp_offset"]) > float(p["length"]):
			bad_fin.append("%s cp_offset" % id)
		if float(p["propellant"]) != 0.0 or float(p["thrust_vac"]) != 0.0 \
				or int(p["crew"]) != 0:
			bad_fin.append("%s stray fields" % id)
	none_ok(bad_fin, "fin sets declare a count, an area and a believable lift slope")

	var bad_plain := PackedStringArray()
	for p in all:
		var c: int = int(p["category"])
		if c != PartCatalogue.Category.FIN \
				and (int(p["fin_count"]) != 0 or float(p["fin_area"]) != 0.0):
			bad_plain.append(p["id"])
		if c != PartCatalogue.Category.CAPSULE and int(p["crew"]) != 0:
			bad_plain.append(p["id"])
	none_ok(bad_plain, "unused category fields are zero on every other part")

	# ---- queries ----------------------------------------------------------
	var counted: int = 0
	var mis_cat := PackedStringArray()
	var bad_label := PackedStringArray()
	for c in range(CATEGORY_LABELS.size()):
		var members: Array = PartCatalogue.in_category(c)
		counted += members.size()
		for p in members:
			if int(p["category"]) != c:
				mis_cat.append(p["id"])
		if PartCatalogue.category_name(c) != CATEGORY_LABELS[c]:
			bad_label.append(PartCatalogue.category_name(c))
	ok(counted == all.size(), "in_category() partitions the catalogue exactly once",
	   "%d of %d" % [counted, all.size()])
	none_ok(mis_cat, "in_category() only returns members of that category")
	none_ok(bad_label, "category_name() gives the documented label for all six")
	ok(PartCatalogue.in_category(99).is_empty(), "in_category() of a bogus category is empty")
	ok(PartCatalogue.category_name(-1) == "Part", "category_name() falls back to \"Part\"")

	ok(not PartCatalogue.is_stacked(PartCatalogue.Category.ENGINE)
	   and not PartCatalogue.is_stacked(PartCatalogue.Category.FIN),
	   "engines and fins add no height to the stack")
	ok(PartCatalogue.is_stacked(PartCatalogue.Category.TANK)
	   and PartCatalogue.is_stacked(PartCatalogue.Category.DECOUPLER)
	   and PartCatalogue.is_stacked(PartCatalogue.Category.CAPSULE)
	   and PartCatalogue.is_stacked(PartCatalogue.Category.NOSE),
	   "everything else stacks end to end")

	# A 1 m x 1 m cylinder of propellant, worked out by hand: 580 * pi.
	close(PartCatalogue.nominal_propellant(1.0, 1.0), 1822.1237, 1e-3,
		  "nominal_propellant(1 m, 1 m) is 580*pi kg")
	rel_close(PartCatalogue.nominal_propellant(0.86, 14.0),
			  2.0 * PartCatalogue.nominal_propellant(0.86, 7.0), 1e-12,
			  "nominal_propellant is linear in length")
	rel_close(PartCatalogue.nominal_propellant(1.72, 7.0),
			  4.0 * PartCatalogue.nominal_propellant(0.86, 7.0), 1e-12,
			  "nominal_propellant is quadratic in radius")
	close(PartCatalogue.nominal_propellant(0.0, 7.0), 0.0, 0.0,
		  "a zero-radius tank holds nothing")


# ---------------------------------------------------------------------------
# Editing a design
# ---------------------------------------------------------------------------
## Part ids as one printable string, so a mismatch shows what actually happened.
func id_list(a: Array) -> String:
	return "[%s]" % ", ".join(PackedStringArray(a))


func test_editing() -> void:
	section("Design editing (stages, parts, serialisation)")
	var d := VehicleDesign.new()
	ok(d.stage_count() == 1, "a fresh design starts with one stage")
	ok(d.is_empty(), "... and it is empty")
	ok(d.stage_name(0) == "Stage 1", "default stage name", d.stage_name(0))
	ok(d.stage_name(9) == "", "stage_name() out of range is the empty string")
	ok(VehicleDesign.default_stage_name(3) == "Stage 4", "stage names are 1-based")

	ok(d.add_part("tank_18_mid"), "add_part() places a catalogue part")
	ok(not d.add_part("not_a_part"), "add_part() refuses an unknown id")
	ok(d.part_count(0) == 1, "only the real part landed", "%d" % d.part_count(0))
	ok(not d.is_empty(), "a design holding a part is not empty")
	ok(d.part_at(0, 0).get("id", "") == "tank_18_mid",
	   "part_at() hands back the catalogue entry")
	ok(d.part_at(0, 5).is_empty(), "part_at() of an empty slot is empty")
	ok(d.part_at(3, 0).is_empty(), "part_at() of a missing stage is empty")
	ok(d.part_count(3) == 0, "part_count() of a missing stage is zero")
	ok(d.parts_in(3).is_empty(), "parts_in() of a missing stage is empty")

	# `at` = 0 slides underneath, `at` = -1 appends on top.
	d.add_part("engine_booster", 0, 0)
	d.add_part("nose_18", 0)
	ok(id_list(d.parts_in(0)) == "[engine_booster, tank_18_mid, nose_18]",
	   "parts keep bottom-to-top order", id_list(d.parts_in(0)))

	var handed: Array = d.parts_in(0)
	handed.append("pod_mk1")
	ok(d.part_count(0) == 3, "parts_in() hands back a copy, not the live list")

	var up: int = d.add_stage()
	ok(up == 1 and d.stage_count() == 2, "add_stage() appends on top and returns its index",
	   "index %d" % up)
	d.set_stage_name(up, "Upper")
	ok(d.stage_name(1) == "Upper", "set_stage_name() sticks")
	ok(d.add_part("pod_mk1", -1), "stage -1 means the top stage")
	ok(id_list(d.parts_in(1)) == "[pod_mk1]", "... and that is where it went",
	   id_list(d.parts_in(1)))

	ok(d.move_part(0, 2, 1, 0), "move_part() carries a part to another stage")
	ok(id_list(d.parts_in(0)) == "[engine_booster, tank_18_mid]"
	   and id_list(d.parts_in(1)) == "[nose_18, pod_mk1]",
	   "... removed below and inserted above", id_list(d.parts_in(1)))
	ok(d.move_part(1, 1, 1, 0), "move_part() reorders inside one stage")
	ok(id_list(d.parts_in(1)) == "[pod_mk1, nose_18]", "... the drag ended where it looked",
	   id_list(d.parts_in(1)))
	ok(not d.move_part(0, 9, 1), "move_part() refuses a bad source index")
	ok(not d.move_part(0, 0, 9), "move_part() refuses a bad destination stage")
	ok(not d.move_part(9, 0, 0), "move_part() refuses a bad source stage")

	# Indices refer to the design BEFORE the move, so a four-part list is where
	# an upward drag is unambiguous.
	var q := build([["engine_booster", "tank_18_mid", "interstage_18", "nose_18"]])
	ok(q.move_part(0, 0, 0, 2), "move_part() upward inside a stage")
	ok(id_list(q.parts_in(0)) == "[tank_18_mid, engine_booster, interstage_18, nose_18]",
	   "... lands one slot higher", id_list(q.parts_in(0)))
	ok(q.move_part(0, 3, 0, 0), "move_part() downward inside a stage")
	ok(id_list(q.parts_in(0)) == "[nose_18, tank_18_mid, engine_booster, interstage_18]",
	   "... lands at the bottom", id_list(q.parts_in(0)))

	ok(d.remove_part(0, 0), "remove_part() drops a part")
	ok(id_list(d.parts_in(0)) == "[tank_18_mid]", "... the right one",
	   id_list(d.parts_in(0)))
	ok(not d.remove_part(0, 9), "remove_part() refuses a bad index")
	ok(not d.remove_part(9, 0), "remove_part() refuses a bad stage")

	# ---- stage grouping ---------------------------------------------------
	var s := build([["engine_booster", "tank_18_long"], ["engine_vacuum"], ["pod_mk1"]])
	ok(s.stage_count() == 3, "three stages built")
	ok(s.move_stage(2, 0), "move_stage() reorders the stack")
	ok(id_list(s.parts_in(0)) == "[pod_mk1]", "... the capsule stage is now the bottom one",
	   id_list(s.parts_in(0)))
	ok(not s.move_stage(0, 0), "move_stage() to itself does nothing")
	ok(not s.move_stage(0, 9), "move_stage() refuses a bad destination")
	ok(s.remove_stage(0), "remove_stage() drops a stage and its parts")
	ok(s.stage_count() == 2, "... leaving two", "%d" % s.stage_count())
	var mid: int = s.add_stage(1)
	ok(mid == 1 and s.stage_count() == 3, "add_stage(1) inserts in the middle",
	   "index %d" % mid)
	ok(s.parts_in(1).is_empty(), "... and the new stage is empty")
	var only := build([["pod_mk1"]])
	ok(not only.remove_stage(0), "the last stage cannot be removed")
	ok(not only.remove_stage(-1), "remove_stage() refuses a bad index")

	# ---- serialisation ----------------------------------------------------
	var round_trip: VehicleDesign = VehicleDesign.from_dict(d.to_dict())
	ok(JSON.stringify(round_trip.to_dict()) == JSON.stringify(d.to_dict()),
	   "to_dict()/from_dict() round-trips a design")
	ok(JSON.stringify(d.to_dict()).find("\"stages\"") >= 0
	   and JSON.stringify(d.to_dict()).find("\"parts\"") >= 0,
	   "to_dict() uses the documented shape")
	var poisoned: Dictionary = {"stages": [
		{"name": "Salvaged", "parts": ["tank_18_mid", "part_from_an_old_save", "pod_mk1"]},
	]}
	var loaded: VehicleDesign = VehicleDesign.from_dict(poisoned)
	ok(id_list(loaded.parts_in(0)) == "[tank_18_mid, pod_mk1]",
	   "from_dict() drops ids the catalogue no longer has", id_list(loaded.parts_in(0)))
	ok(loaded.stage_name(0) == "Salvaged", "from_dict() keeps stage names")
	ok(VehicleDesign.from_dict({}).stage_count() == 1,
	   "from_dict({}) still yields one empty stage")
	ok(VehicleDesign.from_dict({}).is_empty(), "... which is empty")

	var c: VehicleDesign = d.copy()
	c.add_part("nose_15", 0, 0)
	ok(c.part_count(0) == d.part_count(0) + 1, "copy() is independent of the original",
	   "%d vs %d" % [c.part_count(0), d.part_count(0)])

	d.clear()
	ok(d.stage_count() == 1 and d.is_empty(), "clear() strips everything but one stage")
	ok(d.stage_name(0) == "Stage 1", "... renamed back to the default")


# ---------------------------------------------------------------------------
# Geometry
# ---------------------------------------------------------------------------
## The keys layout() promises for every placed part.
const LAYOUT_KEYS: Array = [
	"part_id", "stage", "index", "category", "radius", "length",
	"y_bottom", "y_top", "y_com", "y_thrust", "y_cp", "stacked",
]


func test_geometry() -> void:
	section("Layout geometry (stacking, extent, fuel cylinders)")
	for entry in sample_designs():
		var label: String = entry[0]
		var d: VehicleDesign = entry[1]
		var items: Array = d.layout()

		var placed: int = 0
		for si in range(d.stage_count()):
			placed += d.part_count(si)
		ok(items.size() == placed, "%s: layout() has one entry per placed part" % label,
		   "%d of %d" % [items.size(), placed])

		if items.is_empty():
			# Nothing placed: the only claims left are that layout() invents
			# nothing and that stack_extent() degrades to zeroes.
			var none: Dictionary = d.stack_extent(0, items)
			ok(float(none["bottom"]) == 0.0 and float(none["top"]) == 0.0
			   and float(none["length"]) == 0.0,
			   "%s: stack_extent() of nothing is all zeroes" % label)
			continue

		var bad_key := PackedStringArray()
		for it in items:
			for k in LAYOUT_KEYS:
				if not it.has(k):
					bad_key.append("%s.%s" % [it.get("part_id", "?"), k])
		none_ok(bad_key, "%s: every layout entry carries every documented key" % label)

		# ---- the stack tiles, bottom to top ------------------------------
		# Walking the stacked parts in layout order must reproduce a single
		# cursor: each part starts exactly where the previous one ended, so
		# nothing overlaps and nothing floats.
		var cursor: float = 0.0
		var sum_stacked: float = 0.0
		var tile := Worst.new()
		var span := Worst.new()
		var station := PackedStringArray()
		var ordered: bool = true
		var prev_stage: int = 0
		for it in items:
			var id: String = it["part_id"]
			span.note(absf(float(it["y_top"]) - float(it["y_bottom"]) - float(it["length"])),
					  id)
			if float(it["y_com"]) < float(it["y_bottom"]) - 1e-12 \
					or float(it["y_com"]) > float(it["y_top"]) + 1e-12:
				station.append("%s com" % id)
			if float(it["y_cp"]) < float(it["y_bottom"]) - 1e-12 \
					or float(it["y_cp"]) > float(it["y_top"]) + 1e-12:
				station.append("%s cp" % id)
			if bool(it["stacked"]) != PartCatalogue.is_stacked(int(it["category"])):
				station.append("%s stacked flag" % id)
			if int(it["stage"]) < prev_stage:
				ordered = false
			prev_stage = int(it["stage"])
			if bool(it["stacked"]):
				tile.note(absf(float(it["y_bottom"]) - cursor), id)
				cursor = float(it["y_top"])
				sum_stacked += float(it["length"])
		worst_ok(tile, 1e-12, "%s: stacked parts tile with no gap and no overlap" % label)
		worst_ok(span, 1e-12, "%s: every part's extent equals its length" % label)
		none_ok(station, "%s: mass and pressure stations lie on their own part" % label)
		ok(ordered, "%s: layout() is ordered bottom stage first" % label)
		close(cursor, sum_stacked, 1e-12,
			  "%s: stack height is the sum of the stacked lengths" % label)

		# ---- engines hang below their mounting plane ----------------------
		var engine_bad := PackedStringArray()
		for it in items:
			if int(it["category"]) != PartCatalogue.Category.ENGINE:
				continue
			var p: Dictionary = PartCatalogue.get_part(it["part_id"])
			var y_mount: float = float(it["y_top"])
			if absf(float(it["y_bottom"]) - (y_mount - float(p["length"]))) > 1e-12:
				engine_bad.append("%s nozzle" % it["part_id"])
			if absf(float(it["y_thrust"]) - (y_mount - float(p["thrust_below"]))) > 1e-12:
				engine_bad.append("%s thrust station" % it["part_id"])
			if absf(float(it["y_com"]) - (y_mount - float(p["com_below"]))) > 1e-12:
				engine_bad.append("%s mass station" % it["part_id"])
			if float(it["y_thrust"]) <= float(it["y_bottom"]) \
					or float(it["y_thrust"]) > y_mount:
				engine_bad.append("%s thrust outside the bell" % it["part_id"])
		none_ok(engine_bad, "%s: engine thrust acts inside the bell, below the mount" % label)

		# ---- extent ------------------------------------------------------
		var lo: float = INF
		var hi: float = -INF
		for it in items:
			lo = minf(lo, float(it["y_bottom"]))
			hi = maxf(hi, float(it["y_top"]))
		var ext: Dictionary = d.stack_extent(0, items)
		close(float(ext["bottom"]), lo, 1e-12, "%s: extent bottom is the lowest point" % label)
		close(float(ext["top"]), hi, 1e-12, "%s: extent top is the highest point" % label)
		close(float(ext["length"]), hi - lo, 1e-12, "%s: extent length is top - bottom" % label)
		close(float(d.stack_extent(0)["length"]), float(ext["length"]), 0.0,
			  "%s: stack_extent() recomputes the same layout" % label)
		if d.stage_count() > 1:
			var upper: Dictionary = d.stack_extent(1, items)
			ok(float(upper["bottom"]) >= float(ext["bottom"])
			   and float(upper["top"]) <= float(ext["top"])
			   and float(upper["length"]) < float(ext["length"]),
			   "%s: stack_extent(1) drops the bottom stage" % label,
			   "%.2f m of %.2f m" % [float(upper["length"]), float(ext["length"])])

		# ---- propellant lives inside its tanks ---------------------------
		var st: Array = d.compile()
		var fuel_bad := PackedStringArray()
		var fuel_span := Worst.new()
		var fuel_vol := Worst.new()
		var fuel_mass := Worst.new()
		var fuel_dens := Worst.new()
		for i in range(st.size()):
			var s: Dictionary = st[i]
			var t_lo: float = INF
			var t_hi: float = -INF
			var vol: float = 0.0
			var prop: float = 0.0
			var widest: float = 0.0
			for it in items:
				if int(it["stage"]) != i:
					continue
				var p: Dictionary = PartCatalogue.get_part(it["part_id"])
				if int(p["category"]) != PartCatalogue.Category.TANK:
					continue
				var fr: float = p["fuel_radius"]
				if fr >= float(p["radius"]) or fr <= 0.0:
					fuel_bad.append("%s wall" % it["part_id"])
				t_lo = minf(t_lo, float(it["y_bottom"]))
				t_hi = maxf(t_hi, float(it["y_top"]))
				vol += PI * fr * fr * float(p["length"])
				prop += float(p["propellant"])
				widest = maxf(widest, fr)
			var name: String = "%s stage %d" % [label, i]
			if prop <= 0.0:
				# No tanks: the cylinder must still be harmless, not degenerate.
				if float(s["fuel_max"]) != 0.0 or float(s["fuel_length"]) != 0.0 \
						or float(s["fuel_radius"]) < VehicleDesign.MIN_RADIUS:
					fuel_bad.append("%s empty stage" % name)
				continue
			fuel_span.note(absf(float(s["fuel_y_bottom"]) - t_lo), name)
			fuel_span.note(absf(float(s["fuel_y_bottom"]) + float(s["fuel_length"]) - t_hi),
						   name)
			var fr_c: float = s["fuel_radius"]
			fuel_vol.note(absf(PI * fr_c * fr_c * float(s["fuel_length"]) / vol - 1.0), name)
			fuel_mass.note(absf(float(s["fuel_max"]) / prop - 1.0), name)
			fuel_dens.note(absf(float(s["fuel_max"]) / vol / PartCatalogue.PROP_DENSITY - 1.0),
						   name)
			if fr_c > widest + 1e-12:
				fuel_bad.append("%s lump wider than its tanks" % name)
		none_ok(fuel_bad, "%s: every propellant cylinder sits inside its tank wall" % label)
		worst_ok(fuel_span, 1e-12, "%s: the lump spans exactly the tanks it came from" % label)
		worst_ok(fuel_vol, 1e-12, "%s: the lump conserves the tanks' volume" % label)
		worst_ok(fuel_mass, 1e-12, "%s: the lump carries the tanks' propellant" % label)
		worst_ok(fuel_dens, 0.02, "%s: the lump is at the catalogue's density" % label)

	# Two half-length tanks must compile to exactly the cylinder one long tank
	# gives: same mass, same span, same volume-conserving radius.
	var twin: Array = build([["engine_booster", "tank_18_mid", "tank_18_mid"]]).compile()
	var one: Array = build([["engine_booster", "tank_18_long"]]).compile()
	rel_close(float(twin[0]["fuel_max"]), float(one[0]["fuel_max"]), 1e-12,
			  "twin tanks hold what one long tank holds")
	close(float(twin[0]["fuel_length"]), float(one[0]["fuel_length"]), 1e-12,
		  "twin tanks span what one long tank spans")
	rel_close(float(twin[0]["fuel_radius"]), float(one[0]["fuel_radius"]), 1e-12,
			  "twin tanks lump to the same fuel radius")

	# Mismatched tanks: the lumped radius has to land between the two real ones.
	var mixed: Array = build([["engine_vacuum", "tank_18_mid", "tank_15_long"]]).compile()
	var r_wide: float = PartCatalogue.get_part("tank_18_mid")["fuel_radius"]
	var r_thin: float = PartCatalogue.get_part("tank_15_long")["fuel_radius"]
	ok(float(mixed[0]["fuel_radius"]) > r_thin and float(mixed[0]["fuel_radius"]) < r_wide,
	   "a mismatched pair lumps to a radius between the two",
	   "%.5f m between %.2f and %.2f" % [float(mixed[0]["fuel_radius"]), r_thin, r_wide])

	# The datum: y = 0 is the base of the bottom stage's first stacked part, and
	# the first-stage nozzle is the lowest thing on the vehicle.
	var stock_items: Array = VehicleDesign.stock().layout()
	var base: float = INF
	for it in stock_items:
		if bool(it["stacked"]):
			base = minf(base, float(it["y_bottom"]))
	close(base, 0.0, 1e-12, "the bottom stage's first stacked part starts at y = 0")
	close(float(VehicleDesign.stock().stack_extent(0, stock_items)["bottom"]),
		  -float(PartCatalogue.get_part("engine_booster")["length"]), 1e-12,
		  "the booster nozzle exit is the lowest point on the stack")


# ---------------------------------------------------------------------------
# The compiled stage dictionaries
# ---------------------------------------------------------------------------
## Every float-valued key VesselConfig and Vessel read off a stage.
const STAGE_FLOAT_KEYS: Array = [
	"fuel_max", "fuel_y_bottom", "fuel_length", "fuel_radius",
	"thrust_vac", "isp_vac", "isp_sl", "gimbal_deg", "y_thrust", "sas_torque",
	"ref_area", "cn_alpha", "cop_y", "ref_length",
]


func test_compiled_stages() -> void:
	section("compile() output (shape, types, floors)")
	for entry in sample_designs():
		var label: String = entry[0]
		var d: VehicleDesign = entry[1]
		var st: Array = d.compile()
		ok(st.size() == d.stage_count(), "%s: one compiled stage per design stage" % label,
		   "%d of %d" % [st.size(), d.stage_count()])

		var bad_key := PackedStringArray()
		var bad_num := PackedStringArray()
		var bad_dry := PackedStringArray()
		var bad_floor := PackedStringArray()
		for i in range(st.size()):
			var s: Dictionary = st[i]
			if not s.has("name") or not (s["name"] is String):
				bad_key.append("%d.name" % i)
			elif s["name"] != d.stage_name(i):
				bad_key.append("%d.name is %s" % [i, s["name"]])
			if not s.has("dry") or not (s["dry"] is Array):
				bad_key.append("%d.dry" % i)
			for k in STAGE_FLOAT_KEYS:
				if not s.has(k):
					bad_key.append("%d.%s" % [i, k])
				elif not (s[k] is float) or not is_finite(float(s[k])):
					bad_num.append("%d.%s" % [i, k])
			for c in s.get("dry", []):
				if not (c is Array) or (c as Array).size() != 4:
					bad_dry.append("%d shape" % i)
					continue
				for x in c:
					if not (x is float) or not is_finite(float(x)):
						bad_dry.append("%d value" % i)
			# The floors exist so an empty or engineless stage can never hand the
			# RK4 derivative a zero area, a zero length or a division by zero.
			var min_area: float = PI * VehicleDesign.MIN_RADIUS * VehicleDesign.MIN_RADIUS
			if float(s["ref_area"]) < min_area - 1e-12:
				bad_floor.append("%d ref_area" % i)
			if float(s["cn_alpha"]) < VehicleDesign.MIN_CN_ALPHA - 1e-12:
				bad_floor.append("%d cn_alpha" % i)
			if float(s["ref_length"]) < VehicleDesign.MIN_REF_LENGTH - 1e-12:
				bad_floor.append("%d ref_length" % i)
			if float(s["fuel_radius"]) < VehicleDesign.MIN_RADIUS - 1e-12:
				bad_floor.append("%d fuel_radius" % i)
			if float(s["isp_vac"]) < 1.0 or float(s["isp_sl"]) < 1.0:
				bad_floor.append("%d isp" % i)
			if float(s["fuel_max"]) < 0.0 or float(s["fuel_length"]) < 0.0 \
					or float(s["thrust_vac"]) < 0.0 or float(s["gimbal_deg"]) < 0.0 \
					or float(s["sas_torque"]) < 0.0:
				bad_floor.append("%d negative" % i)
		none_ok(bad_key, "%s: every stage carries every key the flight model reads" % label)
		none_ok(bad_num, "%s: every stage number is a finite float" % label)
		none_ok(bad_dry, "%s: dry components are [mass, y, radius, length] float quads" % label)
		none_ok(bad_floor, "%s: degenerate-geometry floors are respected" % label)

		# The engine model has to survive being handed these dictionaries.
		var bad_engine := PackedStringArray()
		for i in range(st.size()):
			var s: Dictionary = st[i]
			var mdot: float = VesselConfig.mass_flow_max(s)
			var burn: float = VesselConfig.burn_time(s)
			var f_sl: float = VesselConfig.thrust_at(s, 1.0, 1.0)
			var f_vac: float = VesselConfig.thrust_at(s, 0.0, 1.0)
			if not is_finite(mdot) or mdot < 0.0:
				bad_engine.append("%d mdot" % i)
			if not is_finite(burn) or burn < 0.0:
				bad_engine.append("%d burn time" % i)
			if not is_finite(f_sl) or not is_finite(f_vac):
				bad_engine.append("%d thrust" % i)
			# Sea level can never beat vacuum, and vacuum must match the rating.
			if f_sl > f_vac + 1e-9 or absf(f_vac - float(s["thrust_vac"])) > 1e-6:
				bad_engine.append("%d thrust ordering" % i)
			if float(s["thrust_vac"]) <= 0.0 and (mdot != 0.0 or burn != 0.0):
				bad_engine.append("%d engineless stage still flows" % i)
		none_ok(bad_engine, "%s: the engine model reads it without a NaN" % label)

	# ---- and the real derivative reads it, key by key --------------------
	# Nothing short of flying proves compile() filled everything in: the RK4
	# derivative touches thrust, gimbal, SAS, fuel geometry and all four aero
	# fields on every single evaluation.
	for entry in sample_designs():
		var label: String = entry[0]
		var d: VehicleDesign = entry[1]
		if d.is_empty():
			# No parts at all: floors only, so fly it where there is no air to
			# amplify a one-kilogram vehicle into an explosion.
			ok(fly_probe(d, 0, 100000.0, 2200.0),
			   "%s: the flight model still integrates it in vacuum" % label)
			continue
		ok(fly_probe(d, 0, 6000.0, 320.0),
		   "%s: the flight model integrates it in dense air" % label)
		if d.stage_count() > 1:
			ok(fly_probe(d, d.stage_count() - 1, 40000.0, 1600.0),
			   "%s: ... and its top stage after separation" % label)
	VesselConfig.reset_to_stock()

	# ---- install() -------------------------------------------------------
	var built: VehicleDesign = three_stage()
	ok(built.install(), "install() accepts a real design")
	ok(VesselConfig.stages().size() == 3, "... and the flight model now has three stages",
	   "%d" % VesselConfig.stages().size())
	rel_close(float(VesselConfig.stages()[0]["fuel_max"]),
			  stage_sum(built, 0, "propellant"), 1e-12,
			  "... carrying the design's own propellant")
	ok(not VehicleDesign.new().install(),
	   "install() refuses an empty design rather than falling back to stock")
	ok(VesselConfig.stages().size() == 3,
	   "... and leaves the installed vehicle untouched")
	VesselConfig.reset_to_stock()
	ok(VesselConfig.is_stock(), "reset_to_stock() puts the factory vehicle back")


## Install a design, fly `stage` of it for four seconds with the engine lit and
## the controls deflected, and report whether every state and telemetry number
## survived. Returns false on the first NaN or infinity.
func fly_probe(d: VehicleDesign, stage: int, alt: float, speed: float) -> bool:
	VesselConfig.set_design(d.compile())
	var v := Vessel.new(0.0, 0.0)
	v.clamped = false
	v.stage_index = stage
	v.state.fuel = float(VesselConfig.stages()[stage]["fuel_max"])
	v.state.r = Vec3d.c(CelestialBody.RADIUS + alt, 0.0, 0.0)
	# Mostly straight up, with a lateral component so there is a real angle of
	# attack, plus the co-rotation the atmosphere is moving at.
	v.state.v = Vec3d.c(speed, 0.0, -speed * 0.12) \
		.add(CelestialBody.omega().cross(v.state.r))
	v.throttle = 1.0
	v.ctl = Vec3d.c(0.4, -0.2, 0.15)
	var fuel0: float = v.state.fuel
	for _i in range(200):
		v.step(0.02)
	var s: Vessel.State = v.state
	if not is_finite(s.r.length()) or not is_finite(s.v.length()) \
			or not is_finite(s.w.length()) or not is_finite(s.fuel):
		return false
	if not is_finite(sqrt(s.qw * s.qw + s.qx * s.qx + s.qy * s.qy + s.qz * s.qz)):
		return false
	for k in v.tel:
		if not is_finite(float(v.tel[k])):
			return false
	# A lit engine with propellant in the tank must actually consume it.
	if fuel0 > 0.0 and s.fuel >= fuel0:
		return false
	return true


# ---------------------------------------------------------------------------
# Mass bookkeeping
# ---------------------------------------------------------------------------
func test_mass_bookkeeping() -> void:
	section("Mass bookkeeping (parts in, compiled masses out)")
	for entry in sample_designs():
		var label: String = entry[0]
		var d: VehicleDesign = entry[1]
		if d.is_empty():
			continue
		var st: Array = d.compile()
		var items: Array = d.layout()
		var parts_dry: float = design_sum(d, "dry_mass")
		var parts_prop: float = design_sum(d, "propellant")

		var compiled_dry: float = 0.0
		var compiled_fuel: float = 0.0
		for s in st:
			for c in s["dry"]:
				compiled_dry += float(c[0])
			compiled_fuel += float(s["fuel_max"])
		# The compiler hands the flight model's unconditional payload block back
		# by appending its exact negative, so the dry list comes out one payload
		# light -- and the pair has to cancel again in the mass maths below.
		rel_close(compiled_dry + VesselConfig.PAYLOAD_MASS, parts_dry, 1e-12,
				  "%s: compiled dry mass is the parts' dry mass, less the payload" % label)
		rel_close(compiled_fuel, parts_prop, 1e-12,
				  "%s: compiled propellant is the tanks' propellant" % label)

		# Ignition mass at every stage, recomputed from the placed parts.
		var mass_w := Worst.new()
		for i in range(st.size()):
			var got: float = VehicleDesign.compiled_total_mass(st, i, float(st[i]["fuel_max"]))
			var want: float = ignition_mass(d, i)
			mass_w.note(absf(got - want) / maxf(want, 1.0), "stage %d" % i)
			# Draining the active stage must remove exactly that propellant.
			var dry_now: float = VehicleDesign.compiled_total_mass(st, i, 0.0)
			mass_w.note(absf(want - dry_now - float(st[i]["fuel_max"])) / maxf(want, 1.0),
						"stage %d burnout" % i)
		worst_ok(mass_w, 1e-12, "%s: compiled_total_mass() matches the parts at every stage" % label)

		var s0: Dictionary = d.stats()
		rel_close(float(s0["mass"]), parts_dry + parts_prop, 1e-12,
				  "%s: pad mass is dry parts plus propellant" % label)
		rel_close(float(s0["dry_mass"]), parts_dry, 1e-12, "%s: stats() dry mass" % label)
		rel_close(float(s0["propellant"]), parts_prop, 1e-12, "%s: stats() propellant" % label)
		ok(int(s0["stage_count"]) == d.stage_count(), "%s: stats() stage count" % label)
		rel_close(float(s0["length"]), float(d.stack_extent(0, items)["length"]), 1e-12,
				  "%s: stats() length is the stack extent" % label)
		var max_r: float = 0.0
		for it in items:
			max_r = maxf(max_r, float(it["radius"]))
		rel_close(float(s0["max_radius"]), max_r, 1e-12,
				  "%s: stats() max radius is the widest part" % label)

		# ---- the installed vehicle must agree term for term ---------------
		VesselConfig.set_design(st)
		var mp_w := Worst.new()
		for i in range(st.size()):
			for f in [1.0, 0.5, 0.0]:
				var fuel: float = float(st[i]["fuel_max"]) * f
				var a: float = VesselConfig.total_mass(i, fuel)
				var b: float = VehicleDesign.compiled_total_mass(st, i, fuel)
				mp_w.note(absf(a - b) / maxf(absf(b), 1.0), "stage %d total_mass" % i)
				var pa: Dictionary = VesselConfig.mass_properties(i, fuel)
				var pb: Dictionary = VehicleDesign.compiled_mass_properties(st, i, fuel)
				for k in ["mass", "com_y", "i_axial", "i_transverse"]:
					mp_w.note(absf(float(pa[k]) - float(pb[k])) / maxf(absf(float(pb[k])), 1.0),
							  "stage %d %s" % [i, k])
		worst_ok(mp_w, 1e-12,
				 "%s: VesselConfig's mass maths mirrors compiled_mass_properties()" % label)
		VesselConfig.reset_to_stock()

		# ---- and the payload block really does cancel ---------------------
		# Independent centre of mass and axial inertia, summed over the placed
		# parts with every tank full: a full tank's propellant acts at the tank's
		# own mid-height, which is where the compiled cylinder puts it too. Only
		# valid when no stage lumps tanks of different radii together.
		if one_fuel_radius_per_stage(d):
			var mass: float = 0.0
			var moment: float = 0.0
			var i_ax: float = 0.0
			for it in items:
				var p: Dictionary = PartCatalogue.get_part(it["part_id"])
				var m: float = p["dry_mass"]
				mass += m
				moment += m * float(it["y_com"])
				i_ax += 0.5 * m * float(p["radius"]) * float(p["radius"])
				var prop: float = p["propellant"]
				if prop > 0.0:
					mass += prop
					moment += prop * float(it["y_com"])
					i_ax += 0.5 * prop * float(p["fuel_radius"]) * float(p["fuel_radius"])
			var mp: Dictionary = VehicleDesign.compiled_mass_properties(
				st, 0, float(st[0]["fuel_max"]))
			rel_close(float(mp["mass"]), mass, 1e-12, "%s: full-stack mass from the parts" % label)
			rel_close(float(mp["com_y"]), moment / mass, 1e-12,
					  "%s: centre of mass from the parts (payload block cancels)" % label)
			rel_close(float(mp["i_axial"]), i_ax, 1e-12,
					  "%s: axial inertia from the parts" % label)
			ok(float(mp["i_transverse"]) > float(mp["i_axial"]),
			   "%s: transverse inertia exceeds axial (a long thin rocket)" % label,
			   "%.0f vs %.0f" % [float(mp["i_transverse"]), float(mp["i_axial"])])

	# Burning propellant has to move the centre of mass, or nothing in the
	# stability maths means anything.
	var stock: VehicleDesign = VehicleDesign.stock()
	var stst: Array = stock.compile()
	var full: Dictionary = VehicleDesign.compiled_mass_properties(
		stst, 0, float(stst[0]["fuel_max"]))
	var spent: Dictionary = VehicleDesign.compiled_mass_properties(stst, 0, 0.0)
	ok(float(spent["mass"]) < float(full["mass"]), "burning propellant reduces mass")
	ok(float(spent["com_y"]) - float(full["com_y"]) > 1.0,
	   "the centre of mass climbs as the booster tank drains",
	   "%.2f m -> %.2f m" % [float(full["com_y"]), float(spent["com_y"])])
	# 16.3 t on the pad, from the file's own summary of the factory vehicle.
	close(float(stock.stats()["mass"]), 16285.0, 1.0, "the stock design weighs 16 285 kg")


## True when every stage's tanks share one fuel radius, which is what makes a
## per-tank propellant sum agree with the compiler's single lumped cylinder.
func one_fuel_radius_per_stage(d: VehicleDesign) -> bool:
	for si in range(d.stage_count()):
		var r: float = -1.0
		for id in d.parts_in(si):
			var p: Dictionary = PartCatalogue.get_part(id)
			if int(p["category"]) != PartCatalogue.Category.TANK:
				continue
			if r >= 0.0 and absf(float(p["fuel_radius"]) - r) > 1e-12:
				return false
			r = float(p["fuel_radius"])
	return true


# ---------------------------------------------------------------------------
# Performance
# ---------------------------------------------------------------------------
func test_delta_v() -> void:
	section("Delta-v, burn time and thrust-to-weight")
	for entry in sample_designs():
		var label: String = entry[0]
		var d: VehicleDesign = entry[1]
		if d.is_empty():
			continue
		var st: Array = d.compile()
		var s: Dictionary = d.stats()
		var stages: Array = s["stages"]

		var dv_w := Worst.new()
		var burn_w := Worst.new()
		var twr_w := Worst.new()
		var eng_w := Worst.new()
		var dv_total: float = 0.0
		var burn_total: float = 0.0
		var g: float = CelestialBody.surface_gravity()
		for i in range(st.size()):
			var cs: Dictionary = st[i]
			var ss: Dictionary = stages[i]
			var engines: Array = stage_engines(d, i)
			var fuel: float = stage_sum(d, i, "propellant")
			var f_vac: float = stage_sum(d, i, "thrust_vac")
			var f_sl: float = cluster_thrust_sl(engines)
			var isp: float = cluster_isp_vac(engines)

			# The compiled engine numbers, from the catalogue rather than from
			# the compiler's mass-flow bookkeeping.
			eng_w.note(absf(float(cs["thrust_vac"]) - f_vac) / maxf(f_vac, 1.0),
					   "stage %d thrust" % i)
			if not engines.is_empty():
				eng_w.note(absf(float(cs["isp_vac"]) / isp - 1.0), "stage %d isp_vac" % i)
				eng_w.note(absf(float(ss["thrust_sl"]) - f_sl) / maxf(f_sl, 1.0),
						   "stage %d thrust_sl" % i)
				# The flight model's sea-level thrust is thrust_vac * Isp ratio,
				# so that identity has to hold on the compiled numbers.
				eng_w.note(absf(VesselConfig.thrust_at(cs, 1.0, 1.0) - f_sl) / maxf(f_sl, 1.0),
						   "stage %d sea-level thrust" % i)
			else:
				eng_w.note(absf(float(cs["isp_vac"]) - 1.0), "stage %d engineless isp" % i)

			# Tsiolkovsky, worked out from the parts.
			var m0: float = ignition_mass(d, i)
			var mf: float = m0 - fuel
			var dv: float = 0.0
			if fuel > 0.0 and mf > 1e-6:
				dv = isp * CelestialBody.G0 * log(m0 / mf)
			dv_w.note(absf(float(ss["delta_v"]) - dv) / maxf(dv, 1.0), "stage %d" % i)
			dv_total += dv

			var mdot: float = f_vac / (CelestialBody.G0 * isp) if f_vac > 0.0 else 0.0
			var burn: float = fuel / mdot if mdot > 0.0 else 0.0
			burn_w.note(absf(float(ss["burn_time"]) - burn) / maxf(burn, 1.0), "stage %d" % i)
			burn_total += burn

			# The bottom stage lights at sea level, everything above it in vacuum.
			var thrust_now: float = f_sl if i == 0 else f_vac
			twr_w.note(absf(float(ss["twr"]) - thrust_now / (m0 * g)), "stage %d" % i)
			ok(absf(float(ss["mass"]) - m0) < 1e-6 and ss["name"] == d.stage_name(i),
			   "%s stage %d: stats() reports its own name and ignition mass" % [label, i],
			   "%s, %.0f kg" % [ss["name"], float(ss["mass"])])

		worst_ok(eng_w, 1e-12, "%s: compiled thrust and Isp follow the catalogue" % label)
		worst_ok(dv_w, 1e-12, "%s: stage delta-v matches the rocket equation" % label)
		worst_ok(burn_w, 1e-12, "%s: burn time is propellant over mass flow" % label)
		worst_ok(twr_w, 1e-12, "%s: ignition thrust-to-weight" % label)
		rel_close(float(s["delta_v"]), dv_total, 1e-12,
				  "%s: total delta-v is the sum of the stages" % label)
		rel_close(float(s["burn_time"]), burn_total, 1e-12,
				  "%s: total burn time is the sum of the stages" % label)
		var pad: float = ignition_mass(d, 0)
		rel_close(float(s["twr_liftoff"]),
				  cluster_thrust_sl(stage_engines(d, 0)) / (pad * g), 1e-12,
				  "%s: lift-off thrust-to-weight is a sea-level figure" % label)

	# A cluster's effective Isp has to sit strictly between its engines'.
	var cluster: Dictionary = cluster_stage().compile()[0]
	var booster: Dictionary = PartCatalogue.get_part("engine_booster")
	var vacuum: Dictionary = PartCatalogue.get_part("engine_vacuum")
	ok(float(cluster["isp_vac"]) > float(booster["isp_vac"])
	   and float(cluster["isp_vac"]) < float(vacuum["isp_vac"]),
	   "a mixed cluster's Isp lands between its engines'",
	   "%.2f s between %.0f and %.0f" % [float(cluster["isp_vac"]),
			float(booster["isp_vac"]), float(vacuum["isp_vac"])])
	rel_close(float(cluster["thrust_vac"]),
			  float(booster["thrust_vac"]) + float(vacuum["thrust_vac"]), 1e-12,
			  "a cluster's thrust is the sum of its engines'")
	# Gimbal authority and the thrust station are thrust-weighted means, so both
	# must land between the two engines' own figures.
	ok(float(cluster["gimbal_deg"]) > float(vacuum["gimbal_deg"])
	   and float(cluster["gimbal_deg"]) < float(booster["gimbal_deg"]),
	   "a cluster's gimbal is thrust-weighted",
	   "%.3f deg" % float(cluster["gimbal_deg"]))
	ok(float(cluster["y_thrust"]) > -float(booster["thrust_below"])
	   and float(cluster["y_thrust"]) < -float(vacuum["thrust_below"]),
	   "a cluster's thrust station is thrust-weighted",
	   "%.4f m" % float(cluster["y_thrust"]))

	# Single-engine stages must keep the engine's rating exactly, not an average.
	var stock_st: Array = VehicleDesign.stock().compile()
	rel_close(float(stock_st[0]["isp_vac"]), float(booster["isp_vac"]), 1e-12,
			  "one engine on a stage keeps its own Isp_vac")
	rel_close(float(stock_st[1]["isp_sl"]), float(vacuum["isp_sl"]), 1e-12,
			  "... and its own Isp_sl")
	close(float(stock_st[0]["y_thrust"]), -float(booster["thrust_below"]), 1e-12,
		  "... and thrusts from its own gimbal point")

	# The stock design's headline figures, from the file's own summary.
	var stock_stats: Dictionary = VehicleDesign.stock().stats()
	close(float(stock_stats["twr_liftoff"]), 1.52, 0.005, "stock design lifts off at TWR 1.52")
	ok(float(stock_stats["delta_v"]) > VehicleDesign.ORBIT_DELTA_V,
	   "the stock design carries more delta-v than orbit needs",
	   "%.0f m/s against %.0f" % [float(stock_stats["delta_v"]), VehicleDesign.ORBIT_DELTA_V])
	ok(float(single_stage().stats()["delta_v"]) < VehicleDesign.ORBIT_DELTA_V,
	   "the single-stage design honestly falls short of orbit",
	   "%.0f m/s" % float(single_stage().stats()["delta_v"]))

	# SAS authority is everything still attached: this stage's parts and every
	# stage above, so it can only fall as stages are dropped.
	var sas_w := Worst.new()
	var monotone: bool = true
	var prev: float = INF
	var three: VehicleDesign = three_stage()
	var three_st: Array = three.compile()
	for i in range(three_st.size()):
		var want: float = 0.0
		for j in range(i, three.stage_count()):
			want += stage_sum(three, j, "sas_torque")
		sas_w.note(absf(float(three_st[i]["sas_torque"]) - want) / maxf(want, 1.0), "stage %d" % i)
		if float(three_st[i]["sas_torque"]) > prev:
			monotone = false
		prev = float(three_st[i]["sas_torque"])
	worst_ok(sas_w, 1e-12, "SAS torque sums the parts still attached")
	ok(monotone, "SAS authority never grows as stages are dropped")


# ---------------------------------------------------------------------------
# Aerodynamics
# ---------------------------------------------------------------------------
## The Barrowman terms of the stack from `first` upward, worked out from the
## layout: [normal-force slope, station] for the nose, the body cross-flow and
## each fin set, all referenced to the stack's own base area.
func aero_terms(d: VehicleDesign, first: int, items: Array) -> Array:
	var live: Array = []
	var max_r: float = VehicleDesign.MIN_RADIUS
	for it in items:
		if int(it["stage"]) < first:
			continue
		live.append(it)
		max_r = maxf(max_r, float(it["radius"]))
	if live.is_empty():
		return []
	var ref_area: float = PI * max_r * max_r
	var terms: Array = []

	# Nose: the forwardmost STACKED part, on its own base area.
	var nose: Dictionary = {}
	for it in live:
		if bool(it["stacked"]) and (nose.is_empty()
				or float(it["y_top"]) > float(nose["y_top"])):
			nose = it
	if not nose.is_empty():
		var np: Dictionary = PartCatalogue.get_part(nose["part_id"])
		var slope: float = float(np["nose_cn"])
		if slope <= 0.0:
			slope = VehicleDesign.NOSE_CN_DEFAULT
		var rn: float = nose["radius"]
		terms.append([slope * PI * rn * rn / ref_area, float(nose["y_cp"])])

	# Body cross-flow: side area of everything but the fins, at its centroid.
	var side: float = 0.0
	var side_moment: float = 0.0
	for it in live:
		if int(it["category"]) == PartCatalogue.Category.FIN:
			continue
		var a: float = 2.0 * float(it["radius"]) * float(it["length"])
		side += a
		side_moment += a * (float(it["y_bottom"]) + float(it["y_top"])) * 0.5
	if side > 0.0:
		terms.append([VehicleDesign.BODY_CN_PER_AREA * side / ref_area, side_moment / side])

	# Fins, on their own planform.
	for it in live:
		if int(it["category"]) != PartCatalogue.Category.FIN:
			continue
		var fp: Dictionary = PartCatalogue.get_part(it["part_id"])
		terms.append([float(fp["fin_lift_slope"]) * float(fp["fin_area"]) / ref_area,
					  float(it["y_cp"])])
	return terms


func test_aerodynamics() -> void:
	section("Barrowman aerodynamics and static stability")
	for entry in sample_designs():
		var label: String = entry[0]
		var d: VehicleDesign = entry[1]
		if d.is_empty():
			continue                      ## no parts, so no aerodynamics to check
		var items: Array = d.layout()
		var st: Array = d.compile()

		var area_w := Worst.new()
		var len_w := Worst.new()
		var cn_w := Worst.new()
		var cop_w := Worst.new()
		var bounded := PackedStringArray()
		for i in range(st.size()):
			var s: Dictionary = st[i]
			var name: String = "stage %d" % i
			var terms: Array = aero_terms(d, i, items)
			if terms.is_empty():
				continue

			# Reference area is the widest live part; reference length the extent.
			var max_r: float = VehicleDesign.MIN_RADIUS
			for it in items:
				if int(it["stage"]) >= i:
					max_r = maxf(max_r, float(it["radius"]))
			area_w.note(absf(float(s["ref_area"]) / (PI * max_r * max_r) - 1.0), name)
			var ext: Dictionary = d.stack_extent(i, items)
			len_w.note(absf(float(s["ref_length"])
						- maxf(float(ext["length"]), VehicleDesign.MIN_REF_LENGTH)), name)

			var cn: float = 0.0
			var moment: float = 0.0
			var lo: float = INF
			var hi: float = -INF
			for t in terms:
				cn += float(t[0])
				moment += float(t[0]) * float(t[1])
				lo = minf(lo, float(t[1]))
				hi = maxf(hi, float(t[1]))
			cn_w.note(absf(float(s["cn_alpha"]) / maxf(cn, VehicleDesign.MIN_CN_ALPHA) - 1.0),
					  name)
			cop_w.note(absf(float(s["cop_y"]) - moment / cn), name)
			# A weighted mean of stations cannot escape the stations.
			if float(s["cop_y"]) < lo - 1e-9 or float(s["cop_y"]) > hi + 1e-9:
				bounded.append(name)
		worst_ok(area_w, 1e-12, "%s: reference area is the widest live part's" % label)
		worst_ok(len_w, 1e-12, "%s: reference length is the live stack's extent" % label)
		worst_ok(cn_w, 1e-12, "%s: cn_alpha sums the nose, body and fin terms" % label)
		worst_ok(cop_w, 1e-9, "%s: cop_y is the CN-weighted mean of their stations" % label)
		none_ok(bounded, "%s: cop_y lies between the forwardmost and aftmost station" % label)

	# ---- the calibration the compiler documents --------------------------
	# BODY_CN_PER_AREA is set so a stock-shaped finless upper stage reproduces
	# VesselConfig's hand-tuned cn_alpha of 3.0. That claim is checkable.
	var upper: Array = build([["engine_vacuum", "tank_15_mid", "pod_mk1"]]).compile()
	rel_close(float(upper[0]["cn_alpha"]), 3.0, 0.002,
			  "a finless stock-shaped upper stage reproduces cn_alpha 3.0")

	# ---- the stock design's first stage, worked out by hand ---------------
	# nose  2.0 * (0.75/0.90)^2                        = 1.38889 at y = 12.30
	# body  0.21 * 25.08 m^2 / (pi * 0.81)             = 2.06972 at y =  5.82775
	# fins  3.8 * 3.36 m^2 / (pi * 0.81)               = 5.01751 at y =  0.50
	var s0: Dictionary = VehicleDesign.stock().compile()[0]
	rel_close(float(s0["cn_alpha"]), 8.47612, 1e-4, "stock stage 1 cn_alpha by hand")
	rel_close(float(s0["cop_y"]), 3.73448, 1e-4, "stock stage 1 pressure centre by hand")
	rel_close(float(s0["ref_area"]), PI * 0.81, 1e-12, "stock stage 1 reference area")

	# ---- fins are the whole point ----------------------------------------
	var finned: VehicleDesign = VehicleDesign.stock()
	var bare := build([
		["engine_booster", "tank_18_long", "interstage_18"],
		["engine_vacuum", "tank_15_mid", "pod_mk1"],
	])
	var cop_finned: float = float(finned.compile()[0]["cop_y"])
	var cop_bare: float = float(bare.compile()[0]["cop_y"])
	ok(cop_finned < cop_bare - 1.0, "a low-mounted fin set drags the pressure centre aft",
	   "%.2f m with fins against %.2f m without" % [cop_finned, cop_bare])
	ok(float(finned.compile()[0]["cn_alpha"]) > float(bare.compile()[0]["cn_alpha"]),
	   "... and raises the normal-force slope")
	var margin_finned: float = float(finned.stats()["stages"][0]["static_margin"])
	var margin_bare: float = float(bare.stats()["stages"][0]["static_margin"])
	ok(margin_finned > 0.0 and margin_bare < 0.0,
	   "fins are what make the difference between stable and not",
	   "%.2f calibres with, %.2f without" % [margin_finned, margin_bare])

	# The nose term is destabilising: a capsule on top pushes cop_y forward.
	var capped: float = float(build([["engine_vacuum", "tank_15_mid", "pod_mk1"]])
		.compile()[0]["cop_y"])
	var open_ended: float = float(build([["engine_vacuum", "tank_15_mid"]])
		.compile()[0]["cop_y"])
	ok(capped > open_ended, "a nose ahead of the stack moves the pressure centre forward",
	   "%.2f m against %.2f m" % [capped, open_ended])

	# ---- static margin is measured in calibres over the whole burn --------
	var stock_stats: Dictionary = VehicleDesign.stock().stats()
	var ss0: Dictionary = stock_stats["stages"][0]
	var calibre: float = 2.0 * sqrt(float(VehicleDesign.stock().compile()[0]["ref_area"]) / PI)
	var by_hand: float = minf(
		(float(ss0["com_y_full"]) - float(ss0["cop_y"])) / calibre,
		(float(ss0["com_y_dry"]) - float(ss0["cop_y"])) / calibre)
	rel_close(float(ss0["static_margin"]), by_hand, 1e-12,
			  "static margin is the worse of full and dry, in calibres")
	ok(float(ss0["com_y_dry"]) > float(ss0["com_y_full"]),
	   "the stock design's margin improves as it burns",
	   "%.2f m -> %.2f m" % [float(ss0["com_y_full"]), float(ss0["com_y_dry"])])
	ok(float(ss0["static_margin"]) > VehicleDesign.MIN_STATIC_MARGIN,
	   "the stock design keeps more than the minimum static margin",
	   "%.2f calibres" % float(ss0["static_margin"]))


# ---------------------------------------------------------------------------
# Validation
# ---------------------------------------------------------------------------
func sev_name(sev: int) -> String:
	return "ERROR" if sev == VehicleDesign.Severity.ERROR else "warning"


func problem_dump(ps: Array) -> String:
	var out := PackedStringArray()
	for p in ps:
		out.append(VehicleDesign.format_problem(p))
	if out.is_empty():
		return "(nothing reported)"
	return clip(" || ".join(out), 200)


## Assert that validate() raises a specific complaint: right severity, right
## stage, and the wording the rule promises.
func expect_problem(d: VehicleDesign, sev: int, stage: int, needle: String,
					label: String) -> void:
	var ps: Array = d.validate()
	for p in ps:
		if int(p["severity"]) == sev and int(p["stage"]) == stage \
				and (p["text"] as String).find(needle) >= 0:
			ok(true, label, clip(VehicleDesign.format_problem(p)))
			return
	ok(false, label, "wanted a stage-%d %s matching \"%s\", got %s"
		% [stage, sev_name(sev), needle, problem_dump(ps)])


## The other half of a rule: it has to stay quiet when nothing is wrong.
func expect_quiet(d: VehicleDesign, needle: String, label: String) -> void:
	for p in d.validate():
		if (p["text"] as String).find(needle) >= 0:
			ok(false, label, clip(VehicleDesign.format_problem(p)))
			return
	ok(true, label)


func error_count(d: VehicleDesign) -> int:
	var n: int = 0
	for p in d.validate():
		if int(p["severity"]) == VehicleDesign.Severity.ERROR:
			n += 1
	return n


func test_validation() -> void:
	section("validate() catches what it claims to")
	var ERR: int = VehicleDesign.Severity.ERROR
	var WARN: int = VehicleDesign.Severity.WARNING

	# ---- nothing at all --------------------------------------------------
	var empty := VehicleDesign.new()
	expect_problem(empty, ERR, -1, "The design is empty",
				   "an empty design is fatally empty")
	ok(empty.validate().size() == 1, "... and validate() stops there",
	   "%d problems" % empty.validate().size())
	ok(not empty.is_flyable(), "... and it cannot fly")

	# ---- no crew ---------------------------------------------------------
	var uncrewed := build([
		["engine_booster", "fins_large", "tank_18_long", "interstage_18"],
		["engine_vacuum", "tank_15_mid", "nose_18"],
	])
	expect_problem(uncrewed, ERR, -1, "No crew capsule",
				   "a rocket with nobody aboard is rejected")
	expect_quiet(VehicleDesign.stock(), "No crew capsule",
				 "... and a design with a pod is not")

	# ---- an empty stage --------------------------------------------------
	var hollow: VehicleDesign = single_stage()
	hollow.add_stage()
	expect_problem(hollow, ERR, 1, "is empty: remove it or put something in it",
				   "an empty stage is reported against that stage")

	# ---- engines and propellant ------------------------------------------
	var no_engine := build([["fins_large", "tank_18_long", "pod_mk1"]])
	expect_problem(no_engine, ERR, 0, "has no engine, so the vehicle cannot leave the pad",
				   "a first stage with no engine cannot leave the pad")

	var stranded := build([
		["engine_booster", "fins_large", "tank_18_long", "interstage_18"],
		["tank_15_mid", "pod_mk1"],
	])
	expect_problem(stranded, ERR, 1, "propellant but has no engine to burn it",
				   "propellant with no engine to burn it")

	var dry_engine := build([["engine_booster", "fins_large", "pod_mk1"]])
	expect_problem(dry_engine, ERR, 0, "has an engine but no propellant tank",
				   "an engine with no tank to feed it")

	var dead: VehicleDesign = dead_top()
	expect_problem(dead, WARN, 1, "is dead weight: no engine and no propellant",
				   "a stage with neither engine nor propellant is dead weight")

	# ---- aerodynamic stability -------------------------------------------
	# The compiler does not flatter a finless stack: with a capsule on top the
	# pressure centre honestly comes out ahead of the centre of mass.
	var unstable := build([
		["engine_booster", "tank_18_long", "interstage_18"],
		["engine_vacuum", "tank_15_mid", "pod_mk1"],
	])
	expect_problem(unstable, ERR, 0, "is aerodynamically unstable",
				   "an unstable first stage is fatal")
	expect_problem(VehicleDesign.stock(), WARN, 1, "It only bites if this stage flies through air",
				   "an unstable upper stage is only a warning")

	# Between stable and unstable there is a twitchy band.
	var twitchy := build([["engine_sustainer", "fins_large", "tank_15_mid", "pod_mk1"]])
	expect_problem(twitchy, WARN, 0, "calibres of static margin",
				   "a thin static margin is flagged as twitchy")
	ok(twitchy.is_flyable(), "... but it is still flyable")
	expect_quiet(single_stage(), "calibres of static margin",
				 "a comfortable margin draws no comment")

	# ---- burn time and upper-stage authority ------------------------------
	var stubby := build([["engine_booster", "engine_booster", "engine_booster",
						  "engine_booster", "fins_large", "tank_15_short", "pod_mk1"]])
	expect_problem(stubby, WARN, 0, "barely worth staging for",
				   "a stage that burns out in seconds is flagged")
	expect_problem(stubby, WARN, -1, "reaches thick air fast",
				   "an over-powered lift-off wastes delta-v on drag")

	var overloaded := build([
		["engine_booster", "fins_large", "tank_18_long", "interstage_18"],
		["engine_vacuum", "tank_18_long", "tank_18_long", "pod_mk1"],
	])
	expect_problem(overloaded, ERR, -1, "cannot lift its own weight",
				   "a rocket too heavy for its engines cannot lift off")
	expect_problem(overloaded, WARN, 1, "expect large gravity losses",
				   "a feeble upper stage is flagged for gravity losses")
	ok(not overloaded.is_flyable(), "... and it is not flyable")

	var sluggish := build([
		["engine_booster", "fins_large", "tank_18_long", "interstage_18"],
		["engine_sustainer", "tank_18_mid", "interstage_18"],
		["engine_vacuum", "tank_15_mid", "pod_mk1"],
	])
	expect_problem(sluggish, WARN, -1, "a sluggish climb and heavy gravity losses",
				   "a barely-positive lift-off TWR is flagged as sluggish")

	# ---- staging hardware and the nose -----------------------------------
	var seamless := build([
		["engine_booster", "fins_large", "tank_18_long"],
		["engine_vacuum", "tank_15_mid", "pod_mk1"],
	])
	expect_problem(seamless, WARN, 0, "no decoupler or interstage at its top",
				   "a stack with no seam between stages is flagged")
	expect_quiet(VehicleDesign.stock(), "no decoupler or interstage",
				 "... and an interstage satisfies it")

	var open_top := build([["engine_booster", "fins_large", "tank_18_long"]])
	expect_problem(open_top, WARN, -1, "not capped by a nose cone or capsule",
				   "a bare tank on top is flagged as blunt")
	expect_quiet(build([["engine_booster", "fins_large", "tank_18_long", "nose_18"]]),
				 "not capped by a nose cone", "... and a nose cone satisfies it")

	# ---- delta-v ---------------------------------------------------------
	expect_problem(single_stage(), WARN, -1, "short of the",
				   "a design short of orbital delta-v is warned about")
	expect_quiet(VehicleDesign.stock(), "short of the",
				 "... and the stock design is not")

	# ---- severity plumbing -----------------------------------------------
	ok(VehicleDesign.format_problem({"severity": ERR, "stage": -1, "text": "x"}) == "ERROR: x",
	   "format_problem() shouts about errors")
	ok(VehicleDesign.format_problem({"severity": WARN, "stage": -1, "text": "x"})
	   == "warning: x", "format_problem() murmurs about warnings")

	var checked: PackedStringArray = PackedStringArray()
	for entry in [["stock", VehicleDesign.stock()], ["single", single_stage()],
				  ["twitchy", twitchy], ["unstable", unstable], ["empty", empty],
				  ["overloaded", overloaded], ["uncrewed", uncrewed]]:
		var d: VehicleDesign = entry[1]
		if d.is_flyable() != (error_count(d) == 0):
			checked.append(entry[0])
	none_ok(checked, "is_flyable() agrees with the errors validate() reports")

	# Every problem must be well-formed, whatever the design.
	var malformed := PackedStringArray()
	for entry in sample_designs() + [["twitchy", twitchy], ["stubby", stubby],
									 ["overloaded", overloaded], ["open top", open_top]]:
		for p in (entry[1] as VehicleDesign).validate():
			if not p.has("severity") or not p.has("stage") or not p.has("text"):
				malformed.append(entry[0])
			elif int(p["stage"]) < -1 or int(p["stage"]) >= (entry[1] as VehicleDesign).stage_count():
				malformed.append("%s stage %d" % [entry[0], int(p["stage"])])
			elif (p["text"] as String).is_empty():
				malformed.append("%s empty text" % entry[0])
	none_ok(malformed, "every problem names a real stage and says something")

	# ---- the stock design is the one design that should read clean --------
	var stock: VehicleDesign = VehicleDesign.stock()
	ok(error_count(stock) == 0, "the stock design has no fatal problems",
	   problem_dump(stock.validate()))
	ok(stock.is_flyable(), "... so it is flyable")
	ok(stock.validate().size() == 1,
	   "... and its only complaint is the finless upper stage",
	   problem_dump(stock.validate()))


# ---------------------------------------------------------------------------
# The built vehicle actually flies
# ---------------------------------------------------------------------------
## The end of the chain: compile the factory design, install it through
## VesselConfig.set_design(), and fly the real autopilot on it to a stable orbit.
## Nothing else proves the data layer and the flight model agree.
func test_stock_flight() -> void:
	section("The stock design flown to orbit by the real autopilot")
	var d: VehicleDesign = VehicleDesign.stock()
	var s: Dictionary = d.stats()
	print("      pad mass         %.0f kg (%.0f dry + %.0f propellant)"
		% [float(s["mass"]), float(s["dry_mass"]), float(s["propellant"])])
	print("      length           %.2f m, max radius %.2f m"
		% [float(s["length"]), float(s["max_radius"])])
	print("      lift-off TWR     %.3f" % float(s["twr_liftoff"]))
	print("      vacuum delta-v   %.0f m/s over %.0f s of burn"
		% [float(s["delta_v"]), float(s["burn_time"])])

	ok(d.is_flyable(), "the design passes validation")
	ok(d.install(), "install() hands it to the flight model")
	ok(not VesselConfig.is_stock(),
	   "the flight model is flying the BUILT vehicle, not the factory one")
	var st: Array = VesselConfig.stages()
	ok(st.size() == 2, "two stages installed", "%d" % st.size())
	rel_close(float(st[0]["fuel_max"]), 9400.0, 1e-12,
			  "the booster carries the catalogue tank's 9 400 kg")

	var v := Vessel.new(0.0, 0.0)
	rel_close(v.state.fuel, float(st[0]["fuel_max"]), 1e-12,
			  "the vessel loads the design's propellant")
	rel_close(v.mass(), float(s["mass"]), 1e-9,
			  "the vessel on the pad weighs what stats() predicted")

	var ap := Autopilot.new()
	v.release_clamp()
	var dt: float = 0.02
	var t: float = 0.0
	var separated_at: float = -1.0
	while t < 1400.0:
		var before: int = v.stage_index
		ap.update(v, dt)
		v.step(dt)
		if v.stage_index != before and separated_at < 0.0:
			separated_at = t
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
	print("      max dynamic q    %.1f kPa" % (v.max_q / 1000.0))
	print("      max g load       %.2f g" % v.max_g)
	print("      stage sep at     %.1f s" % separated_at)
	print("      propellant left  %.0f kg of %.0f" % [v.state.fuel, float(st[1]["fuel_max"])])

	ok(v.status != Vessel.Status.CRASHED, "the built vehicle survived the ascent")
	ok(ap.phase == Autopilot.Phase.DONE, "the autopilot completed its program",
	   "phase = %s" % ap.status_text)
	ok(separated_at > 0.0, "the booster staged", "%.1f s" % separated_at)
	ok(el.closed, "the final trajectory is a closed orbit")
	ok(el.periapsis > CelestialBody.ATMO_TOP,
	   "periapsis is above the atmosphere -- a stable orbit",
	   "%.2f km > %.0f km" % [el.periapsis / 1000.0, CelestialBody.ATMO_TOP / 1000.0])
	ok(el.eccentricity < 0.02, "the orbit is near-circular", "e = %.4f" % el.eccentricity)
	ok(v.status == Vessel.Status.ORBIT, "the vessel reports ORBIT status")
	ok(rad_to_deg(el.inclination) < 3.0, "the eastward launch stayed equatorial",
	   "%.3f deg" % rad_to_deg(el.inclination))
	ok(v.max_g < 8.0, "peak acceleration stayed survivable", "%.2f g" % v.max_g)
	ok(v.state.fuel > 0.0, "it reached orbit with propellant in hand",
	   "%.0f kg" % v.state.fuel)
	rel_close(v.state.v.length(), Orbit.vis_viva_speed(v.state.r.length(), el.semi_major),
			  1e-9, "the final speed satisfies vis-viva")

	# Leave the flight model exactly as it was found.
	VesselConfig.reset_to_stock()
	ok(VesselConfig.is_stock(), "reset_to_stock() restores the factory vehicle")
	ok(not VehicleDesign.new().install(), "install() still refuses an empty design")
	ok(VesselConfig.is_stock(), "... leaving the factory vehicle in place")
