class_name MapView
extends Control

## Orbit map: the trajectory drawn in its own orbital plane.
##
## Points come straight from the conic equation r = p / (1 + e cos nu) using the
## live elements, so the curve on screen is the actual orbit rather than a
## sampled history -- and it works unchanged for ellipses and escape branches.

const BG := Color(0.02, 0.03, 0.05, 0.90)
const EDGE := Color(0.35, 0.85, 0.75, 0.35)
const LABEL := Color(0.58, 0.68, 0.72)
const VALUE := Color(0.86, 0.94, 0.96)
const TRACK := Color(0.42, 0.86, 1.0)
const GOOD := Color(0.36, 0.92, 0.62)
const BAD := Color(1.0, 0.38, 0.32)

var orbit: Orbit
var body_radius := 600_000.0
var atmo_height := 70_000.0
var body_name := "Aurora"

var _font: Font


func _ready() -> void:
	_font = ThemeDB.fallback_font
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	visible = false


func push(p_orbit: Orbit) -> void:
	orbit = p_orbit
	if visible:
		queue_redraw()


func _draw() -> void:
	var size := get_viewport_rect().size
	draw_rect(Rect2(Vector2.ZERO, size), BG, true)
	var centre := Vector2(size.x * 0.5, size.y * 0.5)

	draw_string(_font, Vector2(30, 44), "ORBIT MAP  -  %s" % body_name.to_upper(),
		HORIZONTAL_ALIGNMENT_LEFT, -1, 18, TRACK)
	draw_string(_font, Vector2(30, size.y - 26), "M  close map",
		HORIZONTAL_ALIGNMENT_LEFT, -1, 13, LABEL)

	if orbit == null or not orbit.valid:
		return

	# --- Scale: fit the whole orbit, or a sane window for escape branches ----
	var span := body_radius * 1.6
	if orbit.closed:
		span = maxf(orbit.apoapsis, body_radius) * 1.15
	else:
		span = maxf(orbit.periapsis, body_radius) * 4.0
	span = maxf(span, orbit.radius_now * 1.1)
	var scale := minf(size.x, size.y) * 0.42 / span

	# --- The body and its atmosphere ----------------------------------------
	draw_circle(centre, body_radius * scale, Color(0.13, 0.26, 0.38, 1.0))
	draw_arc(centre, body_radius * scale, 0.0, TAU, 96, Color(0.45, 0.68, 0.80, 0.8), 1.5, true)
	draw_arc(centre, (body_radius + atmo_height) * scale, 0.0, TAU, 96,
		Color(0.40, 0.70, 1.0, 0.35), 1.0, true)

	# --- Trajectory ----------------------------------------------------------
	# The focus sits at the body centre, so perifocal coordinates map directly.
	var pts := PackedVector2Array()
	var steps := 512
	for i in range(steps + 1):
		var nu := TAU * float(i) / float(steps)
		var r := orbit.radius_at(nu)
		if is_inf(r) or r <= 0.0 or r > span * 6.0:
			if pts.size() > 1:
				draw_polyline(pts, TRACK, 2.0, true)
			pts = PackedVector2Array()
			continue
		pts.append(centre + Vector2(cos(nu), -sin(nu)) * (r * scale))
	if pts.size() > 1:
		draw_polyline(pts, TRACK, 2.0, true)

	# --- Apsis markers -------------------------------------------------------
	var pe := centre + Vector2(1.0, 0.0) * (orbit.periapsis * scale)
	var pe_alt := orbit.periapsis - body_radius
	_marker(pe, GOOD if pe_alt > atmo_height else BAD,
		"PE  %s" % _km(pe_alt), true)
	if orbit.closed:
		var ap := centre + Vector2(-1.0, 0.0) * (orbit.apoapsis * scale)
		var ap_alt := orbit.apoapsis - body_radius
		_marker(ap, GOOD if ap_alt > atmo_height else Color(1.0, 0.72, 0.20),
			"AP  %s" % _km(ap_alt), false)

	# --- Vessel --------------------------------------------------------------
	var vp := centre + Vector2(cos(orbit.true_anomaly), -sin(orbit.true_anomaly)) \
		* (orbit.radius_now * scale)
	draw_circle(vp, 5.0, Color(1.0, 0.95, 0.6))
	draw_arc(vp, 9.0, 0.0, TAU, 20, Color(1.0, 0.95, 0.6, 0.8), 1.5, true)

	_draw_readout(size)


func _marker(p: Vector2, col: Color, text: String, right: bool) -> void:
	draw_line(p + Vector2(-6, -6), p + Vector2(6, 6), col, 2.0)
	draw_line(p + Vector2(-6, 6), p + Vector2(6, -6), col, 2.0)
	var off: Vector2 = Vector2(12, -8) if right else Vector2(-12 - 130, -8)
	draw_string(_font, p + off, text,
		HORIZONTAL_ALIGNMENT_LEFT if right else HORIZONTAL_ALIGNMENT_RIGHT,
		130, 13, col)


func _km(m: float) -> String:
	return "%.1f km" % (m / 1000.0)


func _draw_readout(size: Vector2) -> void:
	var lines := [
		["APOAPSIS", "escape" if not orbit.closed else _km(orbit.apoapsis - body_radius)],
		["PERIAPSIS", _km(orbit.periapsis - body_radius)],
		["SEMI-MAJOR", "--" if is_inf(orbit.semi_major) else _km(orbit.semi_major)],
		["ECCENTRICITY", "%.5f" % orbit.eccentricity],
		["INCLINATION", "%.3f deg" % rad_to_deg(orbit.inclination)],
		["PERIOD", "--" if not orbit.closed else FlightHud.fmt_time(orbit.period)],
		["SPEED", "%.0f m/s" % orbit.speed],
		["ALTITUDE", _km(orbit.radius_now - body_radius)],
	]
	var w := 250.0
	var h := 26.0 + float(lines.size()) * 22.0
	var r := Rect2(Vector2(size.x - w - 30, 70), Vector2(w, h))
	draw_rect(r, Color(0.04, 0.06, 0.08, 0.85), true)
	draw_rect(r, EDGE, false, 1.0)
	var y := r.position.y + 26
	for row in lines:
		draw_string(_font, Vector2(r.position.x + 12, y), String(row[0]),
			HORIZONTAL_ALIGNMENT_LEFT, -1, 12, LABEL)
		draw_string(_font, Vector2(r.position.x + 12, y), String(row[1]),
			HORIZONTAL_ALIGNMENT_RIGHT, int(w - 24), 13, VALUE)
		y += 22
