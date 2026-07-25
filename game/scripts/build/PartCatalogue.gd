class_name PartCatalogue
extends RefCounted

## The buildable parts palette for the rocket-assembly mode.
##
## This file is pure data. Every entry is a Dictionary with the SAME key set, so
## the editor UI can read any field of any part without first probing its
## category; category-specific fields are simply zero on parts that do not use
## them. Nothing here is read by the flight model -- VehicleDesign compiles a
## stack of these into the stage dictionaries VesselConfig hands to Vessel.
##
## Units match the rest of the project: metres, kilograms, seconds, newtons.
## The numbers deliberately sit in the same family as the stock vehicle
## documented in VesselConfig (275 kN booster, 9 500 kg of propellant, 16 500 kg
## on the pad, lift-off TWR 1.50, ~4 870 m/s of vacuum delta-v against a
## ~3 400 m/s requirement to orbit) so that a sensibly stacked rocket really can
## reach orbit.
##
## Rules the numbers obey, so parts added later stay honest:
##   * propellant  ~= PROP_DENSITY * pi * fuel_radius^2 * length, rounded to a
##                    tidy figure (every tank is within 1% of the density)
##   * tank dry     = propellant / 10, i.e. a 91% propellant mass fraction
##   * fuel_radius  = radius - WALL, the tank wall plus insulation
##   * nose_cn      = 2.0, referenced to the part's OWN base area. Slender-body
##                    theory gives 2.0 for any nose shape; only drag differs,
##                    and drag is a whole-vehicle curve in VesselConfig.

enum Category { ENGINE, TANK, DECOUPLER, CAPSULE, NOSE, FIN }

## Propellant bulk density, kg/m^3 -- a dense hydrocarbon/oxygen mix at this
## scale. Chosen so the 7 m booster tank holds the stock vehicle's 9 500 kg.
const PROP_DENSITY: float = 580.0

## Radial allowance for tank wall + insulation: fuel_radius = radius - WALL.
const WALL: float = 0.04


# ---------------------------------------------------------------------------
# Part schema
# ---------------------------------------------------------------------------
## Uniform key set. Categories use these subsets:
##
##   all        id, name, desc, category, dry_mass, length, radius, sas_torque
##   TANK       propellant, fuel_radius
##   ENGINE     thrust_vac, isp_vac, isp_sl, gimbal_deg, com_below, thrust_below
##   FIN        fin_count, fin_area, fin_lift_slope, cp_offset
##   NOSE       nose_cn, cp_offset
##   CAPSULE    nose_cn, cp_offset, crew
##
## `length` is the axial extent the part occupies. For stacked parts that is the
## height it adds to the vehicle; for an engine it is how far it hangs BELOW its
## mounting plane; for a fin set it is the root chord, which adds no height at
## all because fins are surface-mounted.
##
## `com_below` / `thrust_below` are measured DOWNWARD from an engine's mounting
## plane: where its mass acts, and where its thrust is applied (the gimbal
## point). `cp_offset` is measured UPWARD from a part's base: where its
## aerodynamic normal force acts.
static func _defaults() -> Dictionary:
	return {
		"id": "",
		"name": "",
		"desc": "",
		"category": Category.TANK,
		"dry_mass": 0.0,
		"length": 0.0,
		"radius": 0.0,
		"sas_torque": 0.0,
		# tanks
		"propellant": 0.0,
		"fuel_radius": 0.0,
		# engines
		"thrust_vac": 0.0,
		"isp_vac": 0.0,
		"isp_sl": 0.0,
		"gimbal_deg": 0.0,
		"com_below": 0.0,
		"thrust_below": 0.0,
		# aerodynamic parts
		"nose_cn": 0.0,
		"cp_offset": 0.0,
		"fin_count": 0,
		"fin_area": 0.0,
		"fin_lift_slope": 0.0,
		# capsules
		"crew": 0,
	}


static func _part(fields: Dictionary) -> Dictionary:
	var p: Dictionary = _defaults()
	for k in fields:
		p[k] = fields[k]
	return p


# ---------------------------------------------------------------------------
# The palette
# ---------------------------------------------------------------------------
static var _parts: Array = []          ## build order == palette order
static var _by_id: Dictionary = {}


static func _build() -> void:
	if not _parts.is_empty():
		return
	_parts = [
		# ---- engines ------------------------------------------------------
		_part({
			"id": "engine_booster",
			"name": "AE-27 \"Anvil\" Booster",
			"desc": "Gimballed sea-level kerolox workhorse: 275 kN in vacuum, 243 kN on the pad.",
			"category": Category.ENGINE,
			"dry_mass": 1200.0,        # engine plus thrust structure and plumbing
			"length": 1.60,
			"radius": 0.60,
			"thrust_vac": 275000.0,
			"isp_vac": 300.0,
			"isp_sl": 265.0,
			"gimbal_deg": 5.0,
			"com_below": 0.30,         # mass sits high, in the thrust structure
			"thrust_below": 0.50,
		}),
		_part({
			"id": "engine_sustainer",
			"name": "SE-12 \"Bantam\" Sustainer",
			"desc": "Compact 1.5 m sea-level engine for light first stages and boosters.",
			"category": Category.ENGINE,
			"dry_mass": 520.0,
			"length": 1.20,
			"radius": 0.50,
			"thrust_vac": 120000.0,
			"isp_vac": 310.0,
			"isp_sl": 280.0,
			"gimbal_deg": 6.0,
			"com_below": 0.25,
			"thrust_below": 0.40,
		}),
		_part({
			"id": "engine_vacuum",
			"name": "VE-9 \"Nimbus\" Vacuum",
			"desc": "High-expansion upper-stage engine: superb in vacuum, feeble at sea level.",
			"category": Category.ENGINE,
			"dry_mass": 350.0,
			"length": 1.00,
			"radius": 0.45,
			"thrust_vac": 90000.0,
			"isp_vac": 345.0,
			"isp_sl": 200.0,
			"gimbal_deg": 4.0,
			"com_below": 0.25,
			"thrust_below": 0.35,
		}),

		# ---- tanks, 1.8 m class -------------------------------------------
		_part({
			"id": "tank_18_long",
			"name": "T-18 Long Tank",
			"desc": "1.8 m core tank, 7 m long. 9.4 t of propellant -- a whole first stage.",
			"category": Category.TANK,
			"dry_mass": 940.0,
			"length": 7.00,
			"radius": 0.90,
			"propellant": 9400.0,
			"fuel_radius": 0.86,
			"sas_torque": 3000.0,
		}),
		_part({
			"id": "tank_18_mid",
			"name": "T-18 Tank",
			"desc": "1.8 m core tank, 3.5 m long. Stack two for a taller booster.",
			"category": Category.TANK,
			"dry_mass": 470.0,
			"length": 3.50,
			"radius": 0.90,
			"propellant": 4700.0,
			"fuel_radius": 0.86,
			"sas_torque": 1800.0,
		}),
		_part({
			"id": "tank_18_short",
			"name": "T-18 Short Tank",
			"desc": "1.8 m core tank, 2 m long. Trim propellant to the mission.",
			"category": Category.TANK,
			"dry_mass": 270.0,
			"length": 2.00,
			"radius": 0.90,
			"propellant": 2700.0,
			"fuel_radius": 0.86,
			"sas_torque": 1000.0,
		}),

		# ---- tanks, 1.5 m class -------------------------------------------
		_part({
			"id": "tank_15_long",
			"name": "T-15 Long Tank",
			"desc": "1.5 m upper-stage tank, 4 m long. 3.8 t of propellant.",
			"category": Category.TANK,
			"dry_mass": 380.0,
			"length": 4.00,
			"radius": 0.75,
			"propellant": 3800.0,
			"fuel_radius": 0.72,
			"sas_torque": 1600.0,
		}),
		_part({
			"id": "tank_15_mid",
			"name": "T-15 Tank",
			"desc": "1.5 m upper-stage tank, 3 m long. The stock second stage runs on one.",
			"category": Category.TANK,
			"dry_mass": 285.0,
			"length": 3.00,
			"radius": 0.75,
			"propellant": 2850.0,
			"fuel_radius": 0.72,
			"sas_torque": 1200.0,
		}),
		_part({
			"id": "tank_15_short",
			"name": "T-15 Short Tank",
			"desc": "1.5 m upper-stage tank, 1.5 m long. Good for a circularisation kick.",
			"category": Category.TANK,
			"dry_mass": 140.0,
			"length": 1.50,
			"radius": 0.75,
			"propellant": 1400.0,
			"fuel_radius": 0.72,
			"sas_torque": 600.0,
		}),

		# ---- separation ---------------------------------------------------
		_part({
			"id": "interstage_18",
			"name": "IS-18 Interstage",
			"desc": "Tall 1.8 m interstage: drops the stage below and shrouds the engine above.",
			"category": Category.DECOUPLER,
			"dry_mass": 200.0,
			"length": 1.20,
			"radius": 0.90,
			"sas_torque": 800.0,
		}),
		_part({
			"id": "decoupler_15",
			"name": "TD-15 Decoupler",
			"desc": "Short 1.5 m separation ring for light upper stages.",
			"category": Category.DECOUPLER,
			"dry_mass": 120.0,
			"length": 0.80,
			"radius": 0.75,
			"sas_torque": 400.0,
		}),

		# ---- crew ---------------------------------------------------------
		_part({
			"id": "pod_mk1",
			"name": "Mk1 Crew Pod",
			"desc": "Two-seat reentry capsule with avionics and RCS. Doubles as the nose.",
			"category": Category.CAPSULE,
			"dry_mass": 1000.0,
			"length": 2.00,
			"radius": 0.75,
			"nose_cn": 2.0,
			"cp_offset": 1.10,         # blunt cone: pressure centre just above mid-height
			"crew": 2,
			"sas_torque": 4000.0,
		}),

		# ---- nose cones ---------------------------------------------------
		_part({
			"id": "nose_15",
			"name": "NC-15 Nose Cone",
			"desc": "Ogive fairing capping a 1.5 m stack. Cheap, light, keeps the air tidy.",
			"category": Category.NOSE,
			"dry_mass": 120.0,
			"length": 1.50,
			"radius": 0.75,
			"nose_cn": 2.0,
			"cp_offset": 0.80,         # ogive: 0.466 L back from the tip
		}),
		_part({
			"id": "nose_18",
			"name": "NC-18 Nose Cone",
			"desc": "Ogive fairing capping a 1.8 m stack.",
			"category": Category.NOSE,
			"dry_mass": 180.0,
			"length": 1.80,
			"radius": 0.90,
			"nose_cn": 2.0,
			"cp_offset": 0.96,
		}),

		# ---- fins ---------------------------------------------------------
		# fin_lift_slope is the normal-force slope per radian of the whole set,
		# referenced to its own planform area, and already carries the fin-body
		# interference factor (~1.5 for a set mounted on a body of this fineness).
		_part({
			"id": "fins_large",
			"name": "AF-4 Fin Set",
			"desc": "Four swept 1.05 m fins, 3.4 m^2 of planform. The cheapest way to drag the pressure centre aft.",
			"category": Category.FIN,
			"dry_mass": 60.0,
			"length": 1.10,            # root chord; adds no height to the stack
			"radius": 0.90,
			"fin_count": 4,
			"fin_area": 3.36,
			"fin_lift_slope": 3.8,
			"cp_offset": 0.50,
		}),
		_part({
			"id": "fins_small",
			"name": "AF-3 Fin Set",
			"desc": "Three small fins for a 1.5 m stack: some stability without much drag.",
			"category": Category.FIN,
			"dry_mass": 24.0,
			"length": 0.70,
			"radius": 0.75,
			"fin_count": 3,
			"fin_area": 1.26,
			"fin_lift_slope": 3.6,
			"cp_offset": 0.32,
		}),
	]
	_by_id.clear()
	for p in _parts:
		_by_id[p["id"]] = p


# ---------------------------------------------------------------------------
# Queries
# ---------------------------------------------------------------------------
## Every part, in palette order. Treat the dictionaries as READ-ONLY: they are
## the shared catalogue, not copies.
static func all() -> Array:
	_build()
	return _parts


static func ids() -> Array:
	var out: Array = []
	for p in all():
		out.append(p["id"])
	return out


## The part with this id, or an EMPTY dictionary if there is no such part --
## callers that may hold a stale id should check is_empty(). Read-only, like
## all(): this is the catalogue entry itself, not a copy.
static func get_part(id: String) -> Dictionary:
	_build()
	return _by_id.get(id, {})


static func has_part(id: String) -> bool:
	_build()
	return _by_id.has(id)


static func in_category(cat: int) -> Array:
	var out: Array = []
	for p in all():
		if int(p["category"]) == cat:
			out.append(p)
	return out


static func category_name(cat: int) -> String:
	match cat:
		Category.ENGINE:
			return "Engine"
		Category.TANK:
			return "Propellant tank"
		Category.DECOUPLER:
			return "Decoupler"
		Category.CAPSULE:
			return "Crew"
		Category.NOSE:
			return "Nose cone"
		Category.FIN:
			return "Fins"
	return "Part"


## True for parts that are stacked end-to-end and therefore add height. Engines
## hang below their mounting plane and fins are surface-mounted, so neither
## lengthens the vehicle.
static func is_stacked(cat: int) -> bool:
	return cat != Category.ENGINE and cat != Category.FIN


## Propellant a tank of this geometry ought to hold -- the rule the catalogue's
## capacities follow, exposed so new parts can be checked against it.
static func nominal_propellant(fuel_radius: float, length: float) -> float:
	return PROP_DENSITY * PI * fuel_radius * fuel_radius * length
