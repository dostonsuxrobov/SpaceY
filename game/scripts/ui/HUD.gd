class_name HUD
extends CanvasLayer

## Flight instrumentation. Everything is immediate-mode drawn in a single
## Control so the layout stays in one readable place, with the navball as the
## only child node (it needs its own 3D SubViewport).

const BG := Color(0.043, 0.058, 0.082, 0.80)
const EDGE := Color(0.36, 0.46, 0.62, 0.55)
const TEXT := Color(0.87, 0.91, 0.97)
const DIM := Color(0.58, 0.65, 0.76)
const ACCENT := Color(0.42, 1.0, 0.72)
const WARN := Color(1.0, 0.72, 0.30)
const BAD := Color(1.0, 0.42, 0.38)

var root: Control
var navball: Navball
var font: Font

var vessel: Vessel
var autopilot: Autopilot
var info: Dictionary = {}
var message: String = ""
var message_color: Color = ACCENT
var show_help: bool = false


func build() -> void:
	layer = 10
	font = ThemeDB.fallback_font

	root = Control.new()
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.draw.connect(_draw_hud)
	add_child(root)

	navball = Navball.new()
	add_child(navball)
	navball.build()
	# Positioned explicitly in _layout(); a preset with unequal anchors would
	# have the size overwritten again after _ready.
	navball.set_anchors_preset(Control.PRESET_TOP_LEFT)
	_layout()
	get_viewport().size_changed.connect(_layout)


func _layout() -> void:
	var vs: Vector2 = Vector2(get_viewport().get_visible_rect().size)
	navball.position = Vector2(vs.x * 0.5 - Navball.VIEW_SIZE * 0.5,
							   vs.y - Navball.VIEW_SIZE - 14.0)
	navball.size = Vector2(Navball.VIEW_SIZE, Navball.VIEW_SIZE)


func refresh() -> void:
	root.queue_redraw()


# ---------------------------------------------------------------------------
# formatting helpers
# ---------------------------------------------------------------------------
static func fmt_dist(m: float) -> String:
	if not is_finite(m):
		return "---"
	if absf(m) >= 1.0e6:
		return "%.3f Mm" % (m / 1.0e6)
	if absf(m) >= 1000.0:
		return "%.2f km" % (m / 1000.0)
	return "%.0f m" % m


static func fmt_speed(v: float) -> String:
	if not is_finite(v):
		return "---"
	if absf(v) >= 1000.0:
		return "%.2f km/s" % (v / 1000.0)
	return "%.1f m/s" % v


static func fmt_time(t: float) -> String:
	if not is_finite(t) or t < 0.0:
		return "--:--"
	var total: int = int(t)
	var h: int = total / 3600
	var m: int = (total / 60) % 60
	var s: int = total % 60
	if h > 0:
		return "%d:%02d:%02d" % [h, m, s]
	return "%02d:%02d" % [m, s]


# ---------------------------------------------------------------------------
# drawing primitives
# ---------------------------------------------------------------------------
func _panel(r: Rect2, title: String = "") -> void:
	root.draw_rect(r, BG, true)
	root.draw_rect(r, EDGE, false, 1.5)
	if title != "":
		root.draw_string(font, r.position + Vector2(12, 20), title,
						 HORIZONTAL_ALIGNMENT_LEFT, -1, 13, DIM)


## Label on the left, value right-aligned against the far edge of the same box.
## Right alignment needs a real box width -- passing 0 silently falls back to
## drawing left-aligned from `pos`, which runs the value off the panel.
func _row(pos: Vector2, w: float, label: String, value: String,
		  col: Color = TEXT, size: int = 16) -> void:
	root.draw_string(font, pos, label, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, DIM)
	root.draw_string(font, pos, value, HORIZONTAL_ALIGNMENT_RIGHT, w, size, col)


func _bar(r: Rect2, frac: float, col: Color, label: String = "") -> void:
	root.draw_rect(r, Color(1, 1, 1, 0.08), true)
	var f: float = clampf(frac, 0.0, 1.0)
	if f > 0.0:
		root.draw_rect(Rect2(r.position, Vector2(r.size.x * f, r.size.y)), col, true)
	root.draw_rect(r, EDGE, false, 1.0)
	if label != "":
		root.draw_string(font, r.position + Vector2(6, r.size.y - 4), label,
						 HORIZONTAL_ALIGNMENT_LEFT, -1, 11, TEXT)


# ---------------------------------------------------------------------------
func _draw_hud() -> void:
	if vessel == null:
		return
	var vs: Vector2 = root.size
	var el: Orbit.Elements = vessel.orbit()
	var alt: float = vessel.altitude()

	_draw_top(vs)
	_draw_left(vs, el)
	_draw_right(vs, el, alt)
	# The navball and the aero readouts are flight instruments; in map view they
	# only get in the way of the trajectory.
	if not info.get("map", false):
		_draw_aero(vs)
		_draw_navball_labels(vs)
	_draw_message(vs)
	if show_help:
		_draw_help(vs)


func _draw_top(vs: Vector2) -> void:
	var r := Rect2(vs.x * 0.5 - 300, 10, 600, 40)
	_panel(r)
	root.draw_string(font, r.position + Vector2(16, 27),
					 "MET  " + fmt_time(vessel.mission_time),
					 HORIZONTAL_ALIGNMENT_LEFT, -1, 17, TEXT)

	var status: String = info.get("status_text", "")
	root.draw_string(font, Vector2(r.position.x + 150, r.position.y + 27), status,
					 HORIZONTAL_ALIGNMENT_LEFT, -1, 15, ACCENT)

	var warp: int = info.get("warp", 1)
	var wcol: Color = TEXT if warp == 1 else WARN
	root.draw_string(font, Vector2(r.position.x + 16, r.position.y + 27),
					 "%dx%s" % [warp, "  RAILS" if info.get("rails", false) else ""],
					 HORIZONTAL_ALIGNMENT_RIGHT, r.size.x - 32, 16, wcol)


func _draw_left(vs: Vector2, el: Orbit.Elements) -> void:
	var r := Rect2(14, 62, 268, 236)
	var stage: Dictionary = vessel.active_stage()
	_panel(r, "PROPULSION")
	var x: float = r.position.x + 14
	var w: float = r.size.x - 28
	var y: float = r.position.y + 46

	var sname: String = stage.get("name", "--")
	root.draw_string(font, Vector2(x, y), "STAGE %d  %s" % [vessel.stage_index + 1, sname],
					 HORIZONTAL_ALIGNMENT_LEFT, -1, 15, TEXT)
	y += 22

	# Throttle
	root.draw_string(font, Vector2(x, y), "THROTTLE", HORIZONTAL_ALIGNMENT_LEFT, -1, 12, DIM)
	root.draw_string(font, Vector2(x, y), "%d%%" % int(round(vessel.throttle * 100.0)),
					 HORIZONTAL_ALIGNMENT_RIGHT, w, 14, TEXT)
	y += 6
	_bar(Rect2(x, y, w, 14), vessel.throttle, ACCENT)
	y += 30

	# Propellant
	root.draw_string(font, Vector2(x, y), "PROPELLANT", HORIZONTAL_ALIGNMENT_LEFT, -1, 12, DIM)
	root.draw_string(font, Vector2(x, y), "%.0f kg" % vessel.state.fuel,
					 HORIZONTAL_ALIGNMENT_RIGHT, w, 14, TEXT)
	y += 6
	var ff: float = vessel.fuel_fraction()
	_bar(Rect2(x, y, w, 14), ff, ACCENT if ff > 0.18 else WARN)
	y += 30

	var dv_stage: float = VesselConfig.stage_delta_v(vessel.stage_index, vessel.state.fuel)
	var dv_total: float = VesselConfig.delta_v_remaining(vessel.stage_index, vessel.state.fuel)
	_row(Vector2(x, y), w, "STAGE dV", "%.0f m/s" % dv_stage); y += 21
	_row(Vector2(x, y), w, "TOTAL dV", "%.0f m/s" % dv_total); y += 21
	var twr: float = vessel.tel.get("twr", 0.0)
	_row(Vector2(x, y), w, "TWR", "%.2f" % twr,
		 TEXT if twr >= 1.0 or vessel.throttle < 0.02 else WARN); y += 21
	_row(Vector2(x, y), w, "MASS", "%.0f kg" % vessel.tel.get("mass", vessel.mass()))


func _draw_right(vs: Vector2, el: Orbit.Elements, alt: float) -> void:
	var r := Rect2(vs.x - 282, 62, 268, 300)
	_panel(r, "FLIGHT / ORBIT")
	var x: float = r.position.x + 14
	var w: float = r.size.x - 28
	var y: float = r.position.y + 48

	_row(Vector2(x, y), w, "ALTITUDE", fmt_dist(alt), TEXT, 18); y += 24
	_row(Vector2(x, y), w, "SURFACE SPD", fmt_speed(vessel.surface_velocity().length())); y += 21
	_row(Vector2(x, y), w, "ORBITAL SPD", fmt_speed(vessel.orbital_speed())); y += 21
	var vsp: float = vessel.vertical_speed()
	_row(Vector2(x, y), w, "VERTICAL SPD", fmt_speed(vsp),
		 TEXT if vsp >= 0.0 else WARN); y += 26

	root.draw_line(Vector2(x, y - 10), Vector2(x + w, y - 10), EDGE, 1.0)

	var ap_col: Color = ACCENT if el.closed and el.apoapsis > CelestialBody.ATMO_TOP else TEXT
	var pe_col: Color = ACCENT if el.closed and el.periapsis > CelestialBody.ATMO_TOP else WARN
	_row(Vector2(x, y), w, "APOAPSIS",
		 fmt_dist(el.apoapsis) if el.closed else "escape", ap_col, 17); y += 22
	_row(Vector2(x, y), w, "T TO AP", fmt_time(el.time_to_apoapsis)); y += 21
	_row(Vector2(x, y), w, "PERIAPSIS",
		 fmt_dist(el.periapsis) if is_finite(el.periapsis) else "---", pe_col, 17); y += 22
	_row(Vector2(x, y), w, "ECCENTRICITY", "%.4f" % el.eccentricity); y += 21
	_row(Vector2(x, y), w, "INCLINATION", "%.2f deg" % rad_to_deg(el.inclination)); y += 21
	_row(Vector2(x, y), w, "PERIOD", fmt_time(el.period) if el.closed else "---"); y += 21
	var need: float = info.get("circ_dv", NAN)
	_row(Vector2(x, y), w, "CIRC dV",
		 "%.0f m/s" % need if is_finite(need) else "---", WARN)


func _draw_aero(vs: Vector2) -> void:
	var r := Rect2(14, vs.y - 150, 214, 136)
	_panel(r, "AERO / LOADS")
	var x: float = r.position.x + 14
	var w: float = r.size.x - 28
	var y: float = r.position.y + 48
	var q: float = vessel.tel.get("q_dyn", 0.0)
	_row(Vector2(x, y), w, "MACH", "%.2f" % vessel.tel.get("mach", 0.0)); y += 21
	_row(Vector2(x, y), w, "DYN PRESS", "%.2f kPa" % (q / 1000.0),
		 WARN if q > 45000.0 else TEXT); y += 21
	_row(Vector2(x, y), w, "G-FORCE", "%.2f g" % vessel.tel.get("g_force", 0.0),
		 WARN if vessel.tel.get("g_force", 0.0) > 5.0 else TEXT); y += 21
	_row(Vector2(x, y), w, "AoA", "%.1f deg" % vessel.tel.get("aoa", 0.0)); y += 21
	_row(Vector2(x, y), w, "MAX Q", "%.1f kPa" % (vessel.max_q / 1000.0), DIM)


func _draw_navball_labels(vs: Vector2) -> void:
	var cx: float = vs.x * 0.5
	var top: float = vs.y - Navball.VIEW_SIZE - 14.0

	# SAS / autopilot state, above the ball.
	var sas: String = info.get("sas_text", "SAS OFF")
	var col: Color = ACCENT if info.get("sas_on", false) else DIM
	var box := Rect2(cx - 150, top - 34, 300, 28)
	_panel(box)
	root.draw_string(font, Vector2(cx, top - 14), sas,
					 HORIZONTAL_ALIGNMENT_CENTER, 300, 15, col)

	# Heading / pitch / roll, flanking the ball.
	var hdg: float = info.get("heading", 0.0)
	var pit: float = info.get("pitch", 0.0)
	var rol: float = info.get("roll", 0.0)
	var lb := Rect2(cx - Navball.VIEW_SIZE * 0.5 - 118, top + 96, 108, 84)
	_panel(lb)
	_row(Vector2(lb.position.x + 10, lb.position.y + 26), lb.size.x - 20,
		 "HDG", "%03d" % int(round(rad_to_deg(hdg))))
	_row(Vector2(lb.position.x + 10, lb.position.y + 52), lb.size.x - 20,
		 "PITCH", "%+.0f" % rad_to_deg(pit))
	_row(Vector2(lb.position.x + 10, lb.position.y + 74), lb.size.x - 20,
		 "ROLL", "%+.0f" % rad_to_deg(rol))

	var rb := Rect2(cx + Navball.VIEW_SIZE * 0.5 + 10, top + 96, 108, 84)
	_panel(rb)
	_row(Vector2(rb.position.x + 10, rb.position.y + 26), rb.size.x - 20,
		 "CAM", info.get("cam", "ORBIT"))
	_row(Vector2(rb.position.x + 10, rb.position.y + 52), rb.size.x - 20,
		 "STAGES", "%d" % (VesselConfig.stages().size() - vessel.stage_index))
	_row(Vector2(rb.position.x + 10, rb.position.y + 74), rb.size.x - 20,
		 "HELP", "H")


func _draw_message(vs: Vector2) -> void:
	if message == "":
		return
	var box := Rect2(vs.x * 0.5 - 340, vs.y * 0.32, 680, 74)
	root.draw_rect(box, Color(0.04, 0.06, 0.09, 0.88), true)
	root.draw_rect(box, message_color, false, 2.0)
	root.draw_string(font, Vector2(box.position.x, box.position.y + 47), message,
					 HORIZONTAL_ALIGNMENT_CENTER, box.size.x, 30, message_color)


const HELP_LINES := [
	"FLIGHT CONTROLS",
	"",
	"SHIFT / CTRL     throttle up / down          Z / X     full throttle / cut",
	"SPACE            stage  (release clamp, then separate)",
	"W / S            pitch                       A / D     yaw",
	"Q / E            roll                        T         toggle SAS",
	"1 / 2 / 3 / 4    SAS prograde / retrograde / radial / stability",
	"P                autopilot: fly the gravity turn to orbit",
	"M                map view                    C         cycle camera",
	". / ,            time warp up / down         R         restart",
	"MOUSE DRAG       orbit camera                WHEEL     zoom",
	"",
	"GOAL: raise BOTH apoapsis and periapsis above 70 km.",
	"Pitch east and let gravity turn the rocket -- do not fight the airflow.",
]


func _draw_help(vs: Vector2) -> void:
	var box := Rect2(vs.x * 0.5 - 400, vs.y * 0.5 - 210, 800, 420)
	root.draw_rect(box, Color(0.03, 0.045, 0.07, 0.94), true)
	root.draw_rect(box, EDGE, false, 2.0)
	var y: float = box.position.y + 46
	for i in range(HELP_LINES.size()):
		var line: String = HELP_LINES[i]
		var col: Color = TEXT
		var size: int = 15
		if i == 0:
			col = ACCENT
			size = 22
		elif line.begins_with("GOAL"):
			col = WARN
		root.draw_string(font, Vector2(box.position.x + 34, y), line,
						 HORIZONTAL_ALIGNMENT_LEFT, box.size.x - 68, size, col)
		y += 26 if i == 0 else 24
