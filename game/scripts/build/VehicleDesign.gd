class_name VehicleDesign
extends RefCounted

## A player-built rocket: an ordered, bottom-to-top list of PartCatalogue parts
## grouped into stages, plus the compiler that turns it into the stage
## dictionaries the flight model already eats.
##
## compile() is the whole point of the file. It emits EXACTLY the shape
## VesselConfig.stock_stages() returns, so installing a design needs no physics
## changes at all:
##
##     VesselConfig.set_design(my_design.compile())
##
## ---- the datum -------------------------------------------------------------
## Parts are laid out along +Y on the same datum as VesselConfig and the exported
## mesh: y = 0 is the BASE OF THE BOTTOM STAGE'S FIRST STACKED PART -- normally
## the bottom tank -- and the first-stage nozzle hangs below it at negative y.
## Vessel._place_on_pad() sets the vehicle down with y = 0 exactly 1.6 m above
## the ground, which is where the stock nozzle exit sits.
##
## Stacked parts (tanks, decouplers, capsules, nose cones) consume height: each
## occupies [cursor, cursor + length] and pushes the cursor up. Engines and fin
## sets do not. An engine hangs BELOW the cursor it is mounted at, and a fin set
## is surface-mounted at it, so listing either before a stage's first tank -- the
## usual arrangement -- puts it at that stage's base.
##
## ---- the payload wrinkle ---------------------------------------------------
## VesselConfig.total_mass() and mass_properties() unconditionally add a fixed
## payload block, PAYLOAD_MASS at PAYLOAD_Y, on top of whatever stages() returns.
## A built rocket carries its own capsule wherever the player put it, so compile()
## appends the exact negative of that block to the TOP stage's dry list. Because
## the mass, y, radius and length all match, the pair cancels term for term in
## mass, first moment, axial inertia and transverse inertia (identical
## parallel-axis arm), leaving the design in sole charge of its own payload
## instead of flying with a phantom tonne bolted to y = 12.4.
##
## ---- aerodynamics ----------------------------------------------------------
## Barrowman-style: normal-force slopes per radian, each referenced to the
## stack's own base area, summed and averaged by station.
##
##   nose   2.0 * (pi r_nose^2) / A_ref at the forwardmost part's pressure
##          centre. Slender-body theory gives 2.0 for ANY nose shape.
##   body   BODY_CN_PER_AREA * S_side / A_ref at the centroid of the stack's side
##          area -- the empirical cross-flow term. Its one constant is calibrated
##          so a stock-shaped finless upper stage reproduces VesselConfig's
##          hand-tuned cn_alpha of 3.0.
##   fins   fin_lift_slope * S_fin / A_ref at the set's own pressure centre.
##
## cop_y is the CN-weighted mean of those stations, and that is exactly why fins
## matter: the nose term sits far forward and is DESTABILISING, so only a large,
## low-mounted fin term can drag the weighted mean below the centre of mass.
## Nothing here nudges the result -- a finless stack with a capsule on top
## honestly computes a pressure centre AHEAD of its centre of mass, which is
## unflyable in air, and validate() says so instead of the compiler pretending
## otherwise.

enum Severity { ERROR, WARNING }

## Cross-flow normal-force slope per square metre of side area, referenced to the
## stack's base area. Calibrated against the stock vehicle (see the docblock).
const BODY_CN_PER_AREA: float = 0.21

## Fallback nose slope for a stack whose top part declares none (a bare tank).
## Slender-body theory says the area jump at a flat face still produces 2.0.
const NOSE_CN_DEFAULT: float = 2.0

## Delta-v needed to reach a low orbit, for validate()/stats() advice.
const ORBIT_DELTA_V: float = 3400.0

## Static margin in calibres below which a first stage is flagged as twitchy.
const MIN_STATIC_MARGIN: float = 0.35

## Degenerate-geometry floors, so an empty stage can never hand the RK4
## derivative a zero area or a division by zero.
const MIN_RADIUS: float = 0.10
const MIN_CN_ALPHA: float = 0.10
const MIN_REF_LENGTH: float = 0.10


## Bottom stage first. Each entry is { "name": String, "parts": Array[String] },
## with the part ids ordered bottom to top.
var _stages: Array = []


func _init() -> void:
	_stages.append({"name": default_stage_name(0), "parts": []})


static func default_stage_name(index: int) -> String:
	return "Stage %d" % (index + 1)


# ---------------------------------------------------------------------------
# Stage grouping
# ---------------------------------------------------------------------------
func stage_count() -> int:
	return _stages.size()


func stage_name(stage: int) -> String:
	if stage < 0 or stage >= _stages.size():
		return ""
	return _stages[stage]["name"]


func set_stage_name(stage: int, name: String) -> void:
	if stage >= 0 and stage < _stages.size():
		_stages[stage]["name"] = name


func part_count(stage: int) -> int:
	if stage < 0 or stage >= _stages.size():
		return 0
	return (_stages[stage]["parts"] as Array).size()


## Part ids in this stage, bottom to top. A copy: mutate the design through the
## methods below, never through this array.
func parts_in(stage: int) -> Array:
	if stage < 0 or stage >= _stages.size():
		return []
	return (_stages[stage]["parts"] as Array).duplicate()


## The catalogue entry of a placed part, or an empty dictionary if the slot does
## not exist.
func part_at(stage: int, index: int) -> Dictionary:
	if stage < 0 or stage >= _stages.size():
		return {}
	var ids: Array = _stages[stage]["parts"]
	if index < 0 or index >= ids.size():
		return {}
	return PartCatalogue.get_part(ids[index])


## Insert an empty stage; `at` = -1 appends it on top. Returns its index.
func add_stage(at: int = -1) -> int:
	var idx: int = _stages.size() if at < 0 else clampi(at, 0, _stages.size())
	_stages.insert(idx, {"name": default_stage_name(idx), "parts": []})
	return idx


## Drop a stage and everything in it. A design always keeps at least one stage,
## so removing the last one fails.
func remove_stage(stage: int) -> bool:
	if _stages.size() <= 1 or stage < 0 or stage >= _stages.size():
		return false
	_stages.remove_at(stage)
	return true


func move_stage(from: int, to: int) -> bool:
	if from < 0 or from >= _stages.size() or to < 0 or to >= _stages.size() or from == to:
		return false
	var s: Dictionary = _stages[from]
	_stages.remove_at(from)
	_stages.insert(to, s)
	return true


# ---------------------------------------------------------------------------
# Placing parts
# ---------------------------------------------------------------------------
## Add a catalogue part to a stage. `stage` = -1 means the top stage, `at` = -1
## appends at the top of that stage's list. Fails on an unknown part id.
func add_part(part_id: String, stage: int = -1, at: int = -1) -> bool:
	if not PartCatalogue.has_part(part_id):
		return false
	var si: int = _stages.size() - 1 if stage < 0 else stage
	if si < 0 or si >= _stages.size():
		return false
	var ids: Array = _stages[si]["parts"]
	var idx: int = ids.size() if at < 0 else clampi(at, 0, ids.size())
	ids.insert(idx, part_id)
	return true


func remove_part(stage: int, index: int) -> bool:
	if stage < 0 or stage >= _stages.size():
		return false
	var ids: Array = _stages[stage]["parts"]
	if index < 0 or index >= ids.size():
		return false
	ids.remove_at(index)
	return true


## Move a placed part, either within its stage or to another one. `to_index` = -1
## drops it at the top of the destination list. Indices refer to the design
## BEFORE the move, so dragging a part up inside one stage behaves the way the
## drag looked.
func move_part(from_stage: int, from_index: int, to_stage: int, to_index: int = -1) -> bool:
	if from_stage < 0 or from_stage >= _stages.size():
		return false
	if to_stage < 0 or to_stage >= _stages.size():
		return false
	var src: Array = _stages[from_stage]["parts"]
	if from_index < 0 or from_index >= src.size():
		return false
	var id: String = src[from_index]
	src.remove_at(from_index)
	var dst: Array = _stages[to_stage]["parts"]
	var idx: int = dst.size() if to_index < 0 else clampi(to_index, 0, dst.size())
	if from_stage == to_stage and to_index >= 0 and to_index > from_index:
		idx -= 1                                  # the removal shifted the target down
	dst.insert(idx, id)
	return true


## Strip every part but keep a single empty stage.
func clear() -> void:
	_stages = [{"name": default_stage_name(0), "parts": []}]


func is_empty() -> bool:
	for s in _stages:
		if not (s["parts"] as Array).is_empty():
			return false
	return true


func copy() -> VehicleDesign:
	return VehicleDesign.from_dict(to_dict())


# ---------------------------------------------------------------------------
# Serialisation
# ---------------------------------------------------------------------------
func to_dict() -> Dictionary:
	var out: Array = []
	for s in _stages:
		out.append({"name": s["name"], "parts": (s["parts"] as Array).duplicate()})
	return {"stages": out}


## Rebuild a design from to_dict() output. Unknown part ids are dropped rather
## than poisoning the compiler, so an old save still loads after a catalogue edit.
static func from_dict(d: Dictionary) -> VehicleDesign:
	var v := VehicleDesign.new()
	v._stages.clear()
	for s in d.get("stages", []):
		var ids: Array = []
		for id in (s as Dictionary).get("parts", []):
			if PartCatalogue.has_part(id):
				ids.append(id)
		v._stages.append({
			"name": (s as Dictionary).get("name", default_stage_name(v._stages.size())),
			"parts": ids,
		})
	if v._stages.is_empty():
		v._stages.append({"name": default_stage_name(0), "parts": []})
	return v


# ---------------------------------------------------------------------------
# Layout
# ---------------------------------------------------------------------------
## Where every placed part physically sits, bottom to top, on the body datum.
## This is what the editor draws, and what compile() works from.
##
## Each entry: {
##   part_id, stage, index, category,        identity
##   radius, length,                         from the catalogue
##   y_bottom, y_top, y_com,                 geometry and mass station
##   y_thrust,                               engines only
##   y_cp,                                   aerodynamic station
##   stacked,                                false for engines and fins
## }
func layout() -> Array:
	var out: Array = []
	var cursor: float = 0.0
	for si in range(_stages.size()):
		var ids: Array = _stages[si]["parts"]
		for pi in range(ids.size()):
			var p: Dictionary = PartCatalogue.get_part(ids[pi])
			if p.is_empty():
				continue
			var cat: int = int(p["category"])
			var length: float = p["length"]
			var item: Dictionary = {
				"part_id": p["id"],
				"stage": si,
				"index": pi,
				"category": cat,
				"radius": float(p["radius"]),
				"length": length,
				"stacked": PartCatalogue.is_stacked(cat),
			}
			if cat == PartCatalogue.Category.ENGINE:
				# Hangs below its mounting plane; the nozzle exit is y_bottom.
				item["y_top"] = cursor
				item["y_bottom"] = cursor - length
				item["y_com"] = cursor - float(p["com_below"])
				item["y_thrust"] = cursor - float(p["thrust_below"])
				item["y_cp"] = cursor - length * 0.5
			else:
				item["y_bottom"] = cursor
				item["y_top"] = cursor + length
				item["y_com"] = cursor + length * 0.5
				item["y_thrust"] = cursor
				# A part that declares no pressure centre acts at its mid-height.
				var off: float = float(p["cp_offset"]) if float(p["cp_offset"]) > 0.0 \
					else length * 0.5
				item["y_cp"] = cursor + off
				if item["stacked"]:
					cursor += length
			out.append(item)
	return out


## Vertical extent of the stack from `first` upward, on the body datum:
## { bottom, top, length } in metres -- nozzle exit to tip. Pass the result of
## layout() as `items` to avoid recomputing it.
func stack_extent(first: int = 0, items: Array = []) -> Dictionary:
	var use: Array = items if not items.is_empty() else layout()
	var lo: float = INF
	var hi: float = -INF
	for it in use:
		if int(it["stage"]) < first:
			continue
		lo = minf(lo, it["y_bottom"])
		hi = maxf(hi, it["y_top"])
	if not is_finite(lo) or not is_finite(hi):
		return {"bottom": 0.0, "top": 0.0, "length": 0.0}
	return {"bottom": lo, "top": hi, "length": hi - lo}


# ---------------------------------------------------------------------------
# Compiler
# ---------------------------------------------------------------------------
## The design as an array of VesselConfig stage dictionaries, bottom stage first.
## Every key the flight model reads is filled in: name, dry, fuel_max,
## fuel_y_bottom, fuel_length, fuel_radius, thrust_vac, isp_vac, isp_sl,
## gimbal_deg, y_thrust, sas_torque, ref_area, cn_alpha, cop_y, ref_length.
func compile() -> Array:
	var items: Array = layout()
	var out: Array = []
	for si in range(_stages.size()):
		out.append(_compile_stage(si, items))
	return out


## Compile and hand the result to the flight model. Refuses an empty compile,
## because VesselConfig.set_design([]) silently falls back to the stock vehicle
## and "my rocket flew as the factory one" is a miserable bug to chase.
func install() -> bool:
	var st: Array = compile()
	if st.is_empty() or is_empty():
		return false
	VesselConfig.set_design(st)
	return true


func _compile_stage(si: int, items: Array) -> Dictionary:
	var dry: Array = []
	var fuel_mass: float = 0.0
	var fuel_volume: float = 0.0
	var fuel_lo: float = INF
	var fuel_hi: float = -INF
	var thrust_vac: float = 0.0
	var thrust_sl: float = 0.0
	var mdot: float = 0.0
	var gimbal_moment: float = 0.0
	var thrust_moment: float = 0.0
	var bottom: float = INF

	for it in items:
		if int(it["stage"]) != si:
			continue
		var p: Dictionary = PartCatalogue.get_part(it["part_id"])
		bottom = minf(bottom, it["y_bottom"])
		var m: float = p["dry_mass"]
		if m > 0.0:
			dry.append([m, float(it["y_com"]), float(p["radius"]), float(p["length"])])
		match int(p["category"]):
			PartCatalogue.Category.TANK:
				fuel_mass += float(p["propellant"])
				var fr: float = p["fuel_radius"]
				fuel_volume += PI * fr * fr * float(p["length"])
				fuel_lo = minf(fuel_lo, it["y_bottom"])
				fuel_hi = maxf(fuel_hi, it["y_top"])
			PartCatalogue.Category.ENGINE:
				# Mass flow is what adds across a cluster; thrust and Isp follow
				# from it, which makes the effective Isp a thrust-weighted
				# harmonic mean -- exactly what the constant-mdot engine model in
				# VesselConfig needs.
				var f: float = p["thrust_vac"]
				thrust_vac += f
				thrust_sl += f * float(p["isp_sl"]) / float(p["isp_vac"])
				mdot += f / (CelestialBody.G0 * float(p["isp_vac"]))
				gimbal_moment += float(p["gimbal_deg"]) * f
				thrust_moment += float(it["y_thrust"]) * f

	# The flight model owns the payload block; hand it back (see the docblock).
	if si == _stages.size() - 1:
		dry.append([-VesselConfig.PAYLOAD_MASS, VesselConfig.PAYLOAD_Y,
					VesselConfig.PAYLOAD_R, VesselConfig.PAYLOAD_L])

	var stage_bottom: float = bottom if is_finite(bottom) else 0.0

	# Propellant becomes ONE cylinder that keeps both the real volume and the
	# real span, so a multi-tank stage still drains from the right place: the
	# radius is whatever conserves volume over the span the tanks actually cover.
	var fuel_y_bottom: float = stage_bottom
	var fuel_length: float = 0.0
	var fuel_radius: float = MIN_RADIUS
	if fuel_mass > 0.0 and fuel_hi > fuel_lo:
		fuel_y_bottom = fuel_lo
		fuel_length = fuel_hi - fuel_lo
		fuel_radius = sqrt(fuel_volume / (PI * fuel_length))

	# An engineless stage gets Isp 1 s rather than 0, so mass_flow_max() divides
	# by something and returns a clean zero instead of a NaN.
	var isp_vac: float = 1.0
	var isp_sl: float = 1.0
	if mdot > 0.0:
		isp_vac = thrust_vac / (CelestialBody.G0 * mdot)
		isp_sl = thrust_sl / (CelestialBody.G0 * mdot)

	var gimbal_deg: float = gimbal_moment / thrust_vac if thrust_vac > 0.0 else 0.0
	var y_thrust: float = thrust_moment / thrust_vac if thrust_vac > 0.0 else stage_bottom

	var aero: Dictionary = _aero_for(si, items)

	return {
		"name": _stages[si]["name"],
		"dry": dry,
		"fuel_max": fuel_mass,
		"fuel_y_bottom": fuel_y_bottom,
		"fuel_length": fuel_length,
		"fuel_radius": fuel_radius,
		"thrust_vac": thrust_vac,
		"isp_vac": isp_vac,
		"isp_sl": isp_sl,
		"gimbal_deg": gimbal_deg,
		"y_thrust": y_thrust,
		"sas_torque": _sas_for(si, items),
		"ref_area": aero["ref_area"],
		"cn_alpha": aero["cn_alpha"],
		"cop_y": aero["cop_y"],
		"ref_length": aero["ref_length"],
	}


## Reaction-wheel and RCS authority of everything still attached: the stage's own
## parts plus every stage above it, since those fly on together.
func _sas_for(first: int, items: Array) -> float:
	var t: float = 0.0
	for it in items:
		if int(it["stage"]) < first:
			continue
		t += float(PartCatalogue.get_part(it["part_id"])["sas_torque"])
	return t


## Aerodynamics of the stack from `first` upward -- the configuration that flies
## while stage `first` is burning. Returns ref_area, cn_alpha, cop_y, ref_length.
func _aero_for(first: int, items: Array) -> Dictionary:
	var live: Array = []
	for it in items:
		if int(it["stage"]) >= first:
			live.append(it)

	var max_r: float = MIN_RADIUS
	var lo: float = INF
	var hi: float = -INF
	var nose: Dictionary = {}
	for it in live:
		max_r = maxf(max_r, float(it["radius"]))
		lo = minf(lo, it["y_bottom"])
		hi = maxf(hi, it["y_top"])
		# The forwardmost STACKED part is the nose; an engine or a fin set can
		# never be the front of the vehicle.
		if bool(it["stacked"]) and (nose.is_empty() or float(it["y_top"]) > float(nose["y_top"])):
			nose = it

	var ref_area: float = PI * max_r * max_r
	var ref_length: float = maxf(hi - lo, MIN_REF_LENGTH) if is_finite(lo) and is_finite(hi) \
		else MIN_REF_LENGTH

	# Barrowman terms as [cn, station].
	var terms: Array = []

	if not nose.is_empty():
		var np: Dictionary = PartCatalogue.get_part(nose["part_id"])
		var slope: float = float(np["nose_cn"]) if float(np["nose_cn"]) > 0.0 \
			else NOSE_CN_DEFAULT
		var rn: float = nose["radius"]
		terms.append([slope * PI * rn * rn / ref_area, float(nose["y_cp"])])

	# Cross-flow on the body: side area of everything except the fins, acting at
	# that area's centroid.
	var side: float = 0.0
	var side_moment: float = 0.0
	for it in live:
		if int(it["category"]) == PartCatalogue.Category.FIN:
			continue
		var a: float = 2.0 * float(it["radius"]) * float(it["length"])
		side += a
		side_moment += a * (float(it["y_bottom"]) + float(it["y_top"])) * 0.5
	if side > 0.0:
		terms.append([BODY_CN_PER_AREA * side / ref_area, side_moment / side])

	# Fins: their own planform lift, referenced to the stack's base area.
	for it in live:
		if int(it["category"]) != PartCatalogue.Category.FIN:
			continue
		var fp: Dictionary = PartCatalogue.get_part(it["part_id"])
		terms.append([float(fp["fin_lift_slope"]) * float(fp["fin_area"]) / ref_area,
					  float(it["y_cp"])])

	var cn: float = 0.0
	var cn_moment: float = 0.0
	for t in terms:
		cn += t[0]
		cn_moment += t[0] * t[1]

	var mid: float = (lo + hi) * 0.5 if is_finite(lo) and is_finite(hi) else 0.0
	var cop_y: float = cn_moment / cn if cn > 1e-9 else mid

	return {
		"ref_area": ref_area,
		"cn_alpha": maxf(cn, MIN_CN_ALPHA),
		"cop_y": cop_y,
		"ref_length": ref_length,
		"max_radius": max_r,
	}


# ---------------------------------------------------------------------------
# Mass properties of a compiled array
# ---------------------------------------------------------------------------
# VesselConfig's own mass maths reads the INSTALLED design, which is not
# necessarily the one being edited, so these mirror it exactly -- including the
# payload block it adds unconditionally -- over an array passed in. Keeping them
# term-for-term identical is the point: what stats() reports is what will fly.

static func compiled_total_mass(st: Array, first: int, fuel_now: float) -> float:
	var m: float = VesselConfig.PAYLOAD_MASS
	for i in range(first, st.size()):
		var s: Dictionary = st[i]
		for c in s["dry"]:
			m += c[0]
		m += fuel_now if i == first else s["fuel_max"]
	return m


static func compiled_mass_properties(st: Array, first: int, fuel_now: float) -> Dictionary:
	var parts: Array = []
	parts.append([VesselConfig.PAYLOAD_MASS, VesselConfig.PAYLOAD_Y,
				  VesselConfig.PAYLOAD_R, VesselConfig.PAYLOAD_L])
	for i in range(first, st.size()):
		var s: Dictionary = st[i]
		for c in s["dry"]:
			parts.append([c[0], c[1], c[2], c[3]])
		var fm: float = fuel_now if i == first else s["fuel_max"]
		if fm > 1e-6:
			var frac: float = clampf(fm / s["fuel_max"], 0.0, 1.0)
			var h: float = s["fuel_length"] * frac
			parts.append([fm, s["fuel_y_bottom"] + h * 0.5, s["fuel_radius"], h])

	var mass: float = 0.0
	var moment: float = 0.0
	for p in parts:
		mass += p[0]
		moment += p[0] * p[1]
	if mass <= 0.0:
		return {"mass": 0.0, "com_y": 0.0, "i_axial": 1.0, "i_transverse": 1.0}
	var com_y: float = moment / mass

	var i_axial: float = 0.0
	var i_trans: float = 0.0
	for p in parts:
		var m: float = p[0]
		var r: float = p[2]
		var l: float = p[3]
		i_axial += 0.5 * m * r * r
		var dy: float = p[1] - com_y
		i_trans += m * (3.0 * r * r + l * l) / 12.0 + m * dy * dy

	return {
		"mass": mass,
		"com_y": com_y,
		"i_axial": maxf(i_axial, 1e-3),
		"i_transverse": maxf(i_trans, 1e-3),
	}


# ---------------------------------------------------------------------------
# Performance summary
# ---------------------------------------------------------------------------
## Everything the editor's readout needs, evaluated on the compiled array so the
## numbers are the ones the flight model will actually produce.
##
## Vehicle keys:
##   mass, dry_mass, propellant   kg, on the pad, every tank full
##   length, max_radius           m, nozzle exit to tip
##   twr_liftoff                  sea-level thrust / weight of the whole stack
##   delta_v                      m/s, vacuum, summed over the stages
##   burn_time                    s, all stages at full throttle
##   stage_count
##   stages                       per-stage array, bottom first
##
## Per stage:
##   name, mass (whole stack at its ignition), dry_mass, propellant,
##   thrust_vac, thrust_sl, isp_vac, isp_sl, mass_flow, burn_time, delta_v,
##   twr (sea level for the bottom stage, vacuum above it),
##   com_y_full, com_y_dry, cop_y, static_margin (calibres, worst of the burn)
func stats() -> Dictionary:
	var st: Array = compile()
	var extent: Dictionary = stack_extent(0)

	var total_prop: float = 0.0
	var total_dv: float = 0.0
	var total_burn: float = 0.0
	var stage_stats: Array = []

	for i in range(st.size()):
		var s: Dictionary = st[i]
		var fuel: float = s["fuel_max"]
		var m0: float = compiled_total_mass(st, i, fuel)
		var mf: float = m0 - fuel
		var mdot: float = s["thrust_vac"] / (CelestialBody.G0 * s["isp_vac"])
		var thrust_sl: float = s["thrust_vac"] * s["isp_sl"] / s["isp_vac"]

		var dv: float = 0.0
		if mf > 1e-6 and m0 > mf:
			dv = s["isp_vac"] * CelestialBody.G0 * log(m0 / mf)
		var burn: float = fuel / mdot if mdot > 1e-12 else 0.0

		var dry_mass: float = 0.0
		for c in s["dry"]:
			dry_mass += c[0]

		var full: Dictionary = compiled_mass_properties(st, i, fuel)
		var spent: Dictionary = compiled_mass_properties(st, i, 0.0)
		var aero_r: float = sqrt(float(s["ref_area"]) / PI)
		var calibre: float = 2.0 * maxf(aero_r, MIN_RADIUS)
		var margin_full: float = (full["com_y"] - s["cop_y"]) / calibre
		var margin_dry: float = (spent["com_y"] - s["cop_y"]) / calibre

		# Ignition thrust-to-weight: the bottom stage lights at sea level, the
		# rest in near-vacuum.
		var thrust_now: float = thrust_sl if i == 0 else s["thrust_vac"]
		var twr: float = thrust_now / (m0 * CelestialBody.surface_gravity()) if m0 > 0.0 \
			else 0.0

		stage_stats.append({
			"name": s["name"],
			"mass": m0,
			"dry_mass": dry_mass,
			"propellant": fuel,
			"thrust_vac": s["thrust_vac"],
			"thrust_sl": thrust_sl,
			"isp_vac": s["isp_vac"],
			"isp_sl": s["isp_sl"],
			"mass_flow": mdot,
			"burn_time": burn,
			"delta_v": dv,
			"twr": twr,
			"com_y_full": full["com_y"],
			"com_y_dry": spent["com_y"],
			"cop_y": s["cop_y"],
			"static_margin": minf(margin_full, margin_dry),
		})

		total_prop += fuel
		total_dv += dv
		total_burn += burn

	var pad_mass: float = 0.0
	var liftoff_thrust: float = 0.0
	var max_radius: float = 0.0
	if not st.is_empty():
		pad_mass = compiled_total_mass(st, 0, st[0]["fuel_max"])
		liftoff_thrust = st[0]["thrust_vac"] * st[0]["isp_sl"] / st[0]["isp_vac"]
		max_radius = sqrt(float(st[0]["ref_area"]) / PI)
	var twr: float = 0.0
	if pad_mass > 0.0:
		twr = liftoff_thrust / (pad_mass * CelestialBody.surface_gravity())

	return {
		"mass": pad_mass,
		"dry_mass": pad_mass - total_prop,
		"propellant": total_prop,
		"length": extent["length"],
		"max_radius": max_radius,
		"twr_liftoff": twr,
		"delta_v": total_dv,
		"burn_time": total_burn,
		"stage_count": st.size(),
		"stages": stage_stats,
	}


# ---------------------------------------------------------------------------
# Validation
# ---------------------------------------------------------------------------
## Everything wrong with the design, as { severity, stage, text } entries.
## `stage` is the stage index the problem belongs to, or -1 for the whole
## vehicle. Severity.ERROR means it cannot fly; Severity.WARNING means it can,
## but the player is going to have a bad time.
func validate() -> Array:
	var out: Array = []
	if is_empty():
		out.append(_problem(Severity.ERROR, -1, "The design is empty: nothing to fly."))
		return out

	var st: Array = compile()
	var items: Array = layout()
	var s: Dictionary = stats()

	# ---- crew ----------------------------------------------------------
	var crew: int = 0
	for it in items:
		crew += int(PartCatalogue.get_part(it["part_id"])["crew"])
	if crew <= 0:
		out.append(_problem(Severity.ERROR, -1,
			"No crew capsule anywhere on the stack: nobody is flying this."))

	# ---- per stage -----------------------------------------------------
	for i in range(st.size()):
		var stage: Dictionary = st[i]
		var label: String = "%s (stage %d)" % [stage["name"], i + 1]
		var ss: Dictionary = s["stages"][i]
		var has_engine: bool = stage["thrust_vac"] > 0.0
		var has_fuel: bool = stage["fuel_max"] > 0.0
		var part_n: int = part_count(i)

		if part_n == 0:
			out.append(_problem(Severity.ERROR, i,
				"%s is empty: remove it or put something in it." % label))
			continue

		if i == 0 and not has_engine:
			out.append(_problem(Severity.ERROR, i,
				"%s has no engine, so the vehicle cannot leave the pad." % label))
		elif not has_engine and has_fuel:
			out.append(_problem(Severity.ERROR, i,
				"%s carries %.0f kg of propellant but has no engine to burn it."
				% [label, stage["fuel_max"]]))
		elif has_engine and not has_fuel:
			out.append(_problem(Severity.ERROR, i,
				"%s has an engine but no propellant tank." % label))
		elif not has_engine and not has_fuel:
			out.append(_problem(Severity.WARNING, i,
				"%s is dead weight: no engine and no propellant." % label))

		# Aerodynamic stability. The pressure centre must sit BEHIND (below) the
		# centre of mass at every propellant level, or the vehicle tumbles the
		# moment it meets any air.
		if ss["static_margin"] <= 0.0:
			var text: String = "%s is aerodynamically unstable: its pressure centre (%.2f m) sits ahead of its centre of mass (%.2f m). Add fins low down, or move mass forward." \
				% [label, stage["cop_y"], ss["com_y_full"]]
			if i == 0:
				out.append(_problem(Severity.ERROR, i, text))
			else:
				# Upper stages normally light above the atmosphere, where being
				# unstable costs nothing -- worth knowing, not worth blocking.
				out.append(_problem(Severity.WARNING, i,
					text + " It only bites if this stage flies through air."))
		elif i == 0 and ss["static_margin"] < MIN_STATIC_MARGIN:
			out.append(_problem(Severity.WARNING, i,
				"%s has only %.2f calibres of static margin: it will fly, but twitchily."
				% [label, ss["static_margin"]]))

		if has_engine and has_fuel and ss["burn_time"] < 5.0:
			out.append(_problem(Severity.WARNING, i,
				"%s burns out after %.1f s -- barely worth staging for."
				% [label, ss["burn_time"]]))

		if i > 0 and ss["twr"] < 0.5:
			out.append(_problem(Severity.WARNING, i,
				"%s ignites at only %.2f g of thrust: expect large gravity losses."
				% [label, ss["twr"]]))

		# Staging hardware. The flight model separates abstractly, so a missing
		# decoupler is not fatal -- but it means the stack has no seam.
		if i < st.size() - 1 and not _stage_has_category(i, PartCatalogue.Category.DECOUPLER):
			out.append(_problem(Severity.WARNING, i,
				"%s has no decoupler or interstage at its top." % label))

	# ---- whole vehicle -------------------------------------------------
	var twr: float = s["twr_liftoff"]
	if twr < 1.0:
		out.append(_problem(Severity.ERROR, -1,
			"Lift-off thrust-to-weight is %.2f: the rocket cannot lift its own weight."
			% twr))
	elif twr < 1.2:
		out.append(_problem(Severity.WARNING, -1,
			"Lift-off thrust-to-weight is only %.2f: a sluggish climb and heavy gravity losses."
			% twr))
	elif twr > 2.5:
		out.append(_problem(Severity.WARNING, -1,
			"Lift-off thrust-to-weight is %.2f: the vehicle reaches thick air fast and will waste delta-v on drag."
			% twr))

	if s["delta_v"] < ORBIT_DELTA_V:
		out.append(_problem(Severity.WARNING, -1,
			"Total vacuum delta-v is %.0f m/s, short of the ~%.0f m/s needed for orbit."
			% [s["delta_v"], ORBIT_DELTA_V]))

	# The topmost part shapes the nose. The drag curve is a whole-vehicle table,
	# so a blunt front cannot be modelled honestly -- say so instead.
	var nose_cat: int = _top_category(items)
	if nose_cat != PartCatalogue.Category.NOSE and nose_cat != PartCatalogue.Category.CAPSULE:
		out.append(_problem(Severity.WARNING, -1,
			"The stack is not capped by a nose cone or capsule: a real blunt front would drag far more than the model's drag curve admits."))

	return out


## True when nothing in validate() is fatal.
func is_flyable() -> bool:
	for p in validate():
		if int(p["severity"]) == Severity.ERROR:
			return false
	return true


static func format_problem(p: Dictionary) -> String:
	var tag: String = "ERROR" if int(p["severity"]) == Severity.ERROR else "warning"
	return "%s: %s" % [tag, p["text"]]


static func _problem(sev: int, stage: int, text: String) -> Dictionary:
	return {"severity": sev, "stage": stage, "text": text}


func _stage_has_category(stage: int, cat: int) -> bool:
	for id in parts_in(stage):
		if int(PartCatalogue.get_part(id).get("category", -1)) == cat:
			return true
	return false


func _top_category(items: Array) -> int:
	var best: Dictionary = {}
	for it in items:
		if not bool(it["stacked"]):
			continue
		if best.is_empty() or float(it["y_top"]) > float(best["y_top"]):
			best = it
	return int(best["category"]) if not best.is_empty() else -1


# ---------------------------------------------------------------------------
# The factory vehicle
# ---------------------------------------------------------------------------
## A two-stage rocket built from catalogue parts that matches the stock vehicle
## closely enough to fly the same ascent: 1.8 m finned booster on an Anvil, a
## 1.5 m Nimbus upper stage, crew pod on top. The editor offers this as the
## starting point.
##
## Where it lands versus VesselConfig.stock_stages(): 16.3 t on the pad against
## 16.5 t, lift-off TWR 1.52 against 1.50, and rather more vacuum delta-v (the
## catalogue's 3 m upper tank holds 2 850 kg where the stock one holds 2 200),
## so it reaches orbit with propellant to spare.
static func stock() -> VehicleDesign:
	var d := VehicleDesign.new()
	d.set_stage_name(0, "Booster")
	# Engine and fins first: neither adds height, so both land at the base.
	d.add_part("engine_booster", 0)
	d.add_part("fins_large", 0)
	d.add_part("tank_18_long", 0)
	d.add_part("interstage_18", 0)

	var up: int = d.add_stage()
	d.set_stage_name(up, "Upper")
	d.add_part("engine_vacuum", up)      # nests inside the interstage below it
	d.add_part("tank_15_mid", up)
	d.add_part("pod_mk1", up)
	return d
