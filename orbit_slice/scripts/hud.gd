class_name FlightHud
extends Control

## Flight instruments, drawn entirely in code.
##
## Reads one snapshot Dictionary per frame rather than holding a reference to
## the game, which keeps the UI a pure function of the flight state.

const BG := Color(0.04, 0.06, 0.08, 0.72)
const EDGE := Color(0.35, 0.85, 0.75, 0.35)
const LABEL := Color(0.58, 0.68, 0.72)
const VALUE := Color(0.86, 0.94, 0.96)
const GOOD := Color(0.36, 0.92, 0.62)
const WARN := Color(1.0, 0.72, 0.20)
const BAD := Color(1.0, 0.38, 0.32)
const ACCENT := Color(0.42, 0.82, 1.0)

var data := {}
var show_help := false

var _font: Font


func _ready() -> void:
	_font = ThemeDB.fallback_font
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)


func push(snapshot: Dictionary) -> void:
	data = snapshot
	queue_redraw()


# =============================================================================
# Drawing helpers
# =============================================================================

func _panel(rect: Rect2, title: String) -> void:
	draw_rect(rect, BG, true)
	draw_rect(rect, EDGE, false, 1.0)
	if not title.is_empty():
		draw_string(_font, rect.position + Vector2(10, 17), title,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 12, ACCENT)


## draw_string right-aligns inside a box that starts at `pos` and runs `width`
## wide, so `pos` must not already include the width.
func _row(pos: Vector2, label: String, value: String, width: float, color := VALUE) -> void:
	draw_string(_font, pos, label, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, LABEL)
	draw_string(_font, pos, value, HORIZONTAL_ALIGNMENT_RIGHT, int(width), 14, color)


func _bar(rect: Rect2, frac: float, fill: Color) -> void:
	draw_rect(rect, Color(0.10, 0.13, 0.15, 0.9), true)
	var f := clampf(frac, 0.0, 1.0)
	if f > 0.0:
		draw_rect(Rect2(rect.position, Vector2(rect.size.x * f, rect.size.y)), fill, true)
	draw_rect(rect, Color(0.4, 0.5, 0.55, 0.5), false, 1.0)


static func fmt_dist(m: float) -> String:
	if absf(m) >= 100_000.0:
		return "%.1f km" % (m / 1000.0)
	if absf(m) >= 1000.0:
		return "%.2f km" % (m / 1000.0)
	return "%.0f m" % m


static func fmt_time(s: float) -> String:
	if s < 0.0:
		return "--"
	var total := int(s)
	var h := total / 3600
	var mi := (total / 60) % 60
	var sec := total % 60
	if h > 0:
		return "%dh %02dm %02ds" % [h, mi, sec]
	return "%02dm %02ds" % [mi, sec]


# =============================================================================
# Draw
# =============================================================================

func _draw() -> void:
	if data.is_empty():
		return
	# The viewport rect, not get_rect(): a Control parented to a CanvasLayer has
	# no Control parent to lay out against, so its own rect can lag the window.
	var size := get_viewport_rect().size

	_draw_header(size)
	_draw_flight(size)
	_draw_orbit(size)
	_draw_stages(size)
	_draw_attitude(size)
	_draw_mode(size)
	var finished: bool = data.get("result", "") != ""
	# The result panel and the transient alerts occupy the same band.
	if not finished:
		_draw_alerts(size)
	if show_help:
		_draw_help(size)
	elif finished:
		_draw_result(size)


func _draw_header(size: Vector2) -> void:
	var r := Rect2(Vector2(20, 16), Vector2(430, 40))
	draw_rect(r, BG, true)
	draw_rect(r, EDGE, false, 1.0)
	draw_string(_font, Vector2(32, 43), "MET  " + fmt_time(data.mission_time),
		HORIZONTAL_ALIGNMENT_LEFT, -1, 18, VALUE)
	draw_string(_font, Vector2(190, 42), String(data.phase_text).to_upper(),
		HORIZONTAL_ALIGNMENT_LEFT, -1, 13, ACCENT)
	var warp := float(data.warp)
	if warp > 1.0:
		draw_string(_font, Vector2(390, 42), "x%d" % int(warp),
			HORIZONTAL_ALIGNMENT_LEFT, -1, 16, WARN)


func _draw_flight(size: Vector2) -> void:
	var w := 250.0
	var r := Rect2(Vector2(20, 70), Vector2(w, 196))
	_panel(r, "FLIGHT")
	var x := r.position.x + 12
	var y := r.position.y + 42
	var iw := w - 24
	_row(Vector2(x, y), "ALTITUDE", fmt_dist(data.alt), iw)
	y += 22
	_row(Vector2(x, y), "SURFACE VEL", "%.0f m/s" % data.surf_speed, iw)
	y += 22
	_row(Vector2(x, y), "ORBITAL VEL", "%.0f m/s" % data.orb_speed, iw)
	y += 22
	_row(Vector2(x, y), "VERTICAL", "%+.0f m/s" % data.vspeed, iw)
	y += 22
	var mach := float(data.mach)
	_row(Vector2(x, y), "MACH", "--" if mach <= 0.0 else "%.2f" % mach, iw,
		WARN if mach > 0.85 and mach < 1.4 else VALUE)
	y += 22
	var q := float(data.q)
	_row(Vector2(x, y), "DYN PRESSURE", "%.1f kPa" % (q / 1000.0), iw,
		BAD if q > 40000.0 else (WARN if q > 25000.0 else VALUE))
	y += 22
	_row(Vector2(x, y), "G LOAD", "%.2f g" % data.g, iw,
		WARN if float(data.g) > 4.0 else VALUE)


func _draw_orbit(size: Vector2) -> void:
	var w := 250.0
	var r := Rect2(Vector2(size.x - w - 20, 70), Vector2(w, 196))
	_panel(r, "ORBIT")
	var x := r.position.x + 12
	var y := r.position.y + 42
	var iw := w - 24
	var closed: bool = data.closed
	var ap_alt := float(data.ap_alt)
	var pe_alt := float(data.pe_alt)
	var atmo := float(data.atmo_top)

	_row(Vector2(x, y), "APOAPSIS", "escape" if not closed else fmt_dist(ap_alt), iw,
		GOOD if closed and ap_alt > atmo else VALUE)
	y += 22
	_row(Vector2(x, y), "PERIAPSIS", fmt_dist(pe_alt), iw,
		GOOD if pe_alt > atmo else (WARN if pe_alt > 0.0 else BAD))
	y += 22
	_row(Vector2(x, y), "TIME TO AP", fmt_time(data.t_to_ap) if closed else "--", iw)
	y += 22
	_row(Vector2(x, y), "ECCENTRICITY", "%.4f" % data.ecc, iw)
	y += 22
	_row(Vector2(x, y), "INCLINATION", "%.2f deg" % data.inc, iw)
	y += 22
	_row(Vector2(x, y), "PERIOD", fmt_time(data.period) if closed else "--", iw)
	y += 22
	# The whole objective, stated as a single line.
	var need := atmo - pe_alt
	_row(Vector2(x, y), "PE ABOVE ATMO", "YES" if pe_alt > atmo else "need %s" % fmt_dist(need), iw,
		GOOD if pe_alt > atmo else WARN)


func _draw_stages(size: Vector2) -> void:
	var stages: Array = data.stages
	var w := 300.0
	# 40 title + 64 summary rows + 34 per stage + 14 bottom padding.
	var h := 118.0 + float(stages.size()) * 34.0
	var r := Rect2(Vector2(20, size.y - h - 20), Vector2(w, h))
	_panel(r, "VEHICLE")
	var x := r.position.x + 12
	var y := r.position.y + 40
	var iw := w - 24

	_row(Vector2(x, y), "MASS", "%.2f t" % (float(data.mass) / 1000.0), iw)
	y += 20
	var twr := float(data.twr)
	_row(Vector2(x, y), "TWR", "%.2f" % twr, iw, BAD if twr > 0.0 and twr < 1.0 else VALUE)
	y += 20
	_row(Vector2(x, y), "DELTA-V LEFT", "%.0f m/s" % data.dv_remaining, iw, ACCENT)
	y += 24

	for s in stages:
		var active: bool = s.active
		var name_col: Color = VALUE if active else LABEL
		draw_string(_font, Vector2(x, y + 10), s.name, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, name_col)
		draw_string(_font, Vector2(x + iw - 90, y + 10),
			"spent" if s.spent else "%.0f m/s" % s.dv,
			HORIZONTAL_ALIGNMENT_RIGHT, 90, 12, name_col)
		var bar := Rect2(Vector2(x, y + 16), Vector2(iw, 8))
		var fill: Color = GOOD if active else Color(0.30, 0.38, 0.42)
		if active and float(s.frac) < 0.15:
			fill = WARN
		_bar(bar, s.frac, fill)
		y += 34

	# Throttle gauge on the right edge of the panel.
	var tr := Rect2(Vector2(r.position.x + w + 10, r.position.y + 14), Vector2(16, h - 28))
	draw_rect(tr, Color(0.10, 0.13, 0.15, 0.9), true)
	var tf := clampf(float(data.throttle), 0.0, 1.0)
	draw_rect(Rect2(Vector2(tr.position.x, tr.position.y + tr.size.y * (1.0 - tf)),
		Vector2(tr.size.x, tr.size.y * tf)), Color(1.0, 0.62, 0.20), true)
	draw_rect(tr, EDGE, false, 1.0)
	draw_string(_font, Vector2(tr.position.x - 2, tr.position.y - 6), "THR",
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, LABEL)


## Aircraft-style pitch ladder with prograde and command cues. Simpler to read
## than a navball and it needs no texture.
func _draw_attitude(size: Vector2) -> void:
	var centre := Vector2(size.x * 0.5, size.y - 176.0)
	var radius := 118.0
	var deg_per_px := 60.0 / radius  # 60 degrees of pitch across the radius

	draw_circle(centre, radius + 6.0, Color(0.04, 0.06, 0.08, 0.45))
	draw_arc(centre, radius + 6.0, 0.0, TAU, 64, EDGE, 1.0, true)

	var pitch := float(data.pitch)
	var roll := float(data.roll_rad)

	# Ladder, rotated by roll and slid by pitch.
	draw_set_transform(centre, -roll, Vector2.ONE)
	for step in range(-9, 10):
		var ang := float(step) * 10.0
		var y := (ang - pitch) / deg_per_px
		if absf(y) > radius - 8.0:
			continue
		var half: float = 62.0 if step == 0 else 34.0
		var col: Color = ACCENT if step == 0 else Color(0.6, 0.72, 0.78, 0.75)
		var wide: float = 2.0 if step == 0 else 1.0
		if step == 0:
			draw_line(Vector2(-half, -y), Vector2(half, -y), col, wide)
		else:
			draw_line(Vector2(-half, -y), Vector2(-half + 22.0, -y), col, wide)
			draw_line(Vector2(half - 22.0, -y), Vector2(half, -y), col, wide)
			draw_string(_font, Vector2(half + 4.0, -y + 4.0), "%d" % int(ang),
				HORIZONTAL_ALIGNMENT_LEFT, -1, 10, col)
	draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)

	# Fixed nose reticle.
	draw_line(centre + Vector2(-16, 0), centre + Vector2(-5, 0), WARN, 2.0)
	draw_line(centre + Vector2(5, 0), centre + Vector2(16, 0), WARN, 2.0)
	draw_line(centre + Vector2(0, -5), centre + Vector2(0, 5), WARN, 2.0)

	# Cues, placed by their pitch/heading offset from the nose.
	_cue(centre, radius, deg_per_px, pitch, roll,
		float(data.prograde_pitch), float(data.prograde_heading) - float(data.heading),
		GOOD, "circle")
	if bool(data.sas_surf):
		_cue(centre, radius, deg_per_px, pitch, roll,
			float(data.cmd_pitch), float(data.cmd_heading) - float(data.heading),
			ACCENT, "cross")
	if bool(data.guide_valid):
		_cue(centre, radius, deg_per_px, pitch, roll,
			float(data.guide_pitch), 0.0, Color(1.0, 0.85, 0.30, 0.85), "tick")

	# Pitch / heading readouts.
	draw_string(_font, centre + Vector2(-radius - 4, radius + 26), "PITCH %+.1f" % pitch,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 13, VALUE)
	draw_string(_font, centre + Vector2(radius - 96, radius + 26), "HDG %05.1f" % data.heading,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 13, VALUE)
	var aoa := float(data.aoa)
	if float(data.q) > 800.0:
		draw_string(_font, centre + Vector2(-40, -radius - 14), "AoA %.0f" % aoa,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 13, BAD if aoa > 20.0 else LABEL)


func _cue(centre: Vector2, radius: float, deg_per_px: float, pitch: float, roll: float,
		cue_pitch: float, dheading_deg: float, col: Color, kind: String) -> void:
	var dh := wrapf(dheading_deg, -180.0, 180.0)
	var local := Vector2(dh * cos(deg_to_rad(pitch)), -(cue_pitch - pitch)) / deg_per_px
	if local.length() > radius - 10.0:
		local = local.normalized() * (radius - 10.0)
	var p := centre + local.rotated(-roll)
	match kind:
		"circle":
			draw_arc(p, 7.0, 0.0, TAU, 20, col, 2.0, true)
			draw_line(p + Vector2(-11, 0), p + Vector2(-7, 0), col, 2.0)
			draw_line(p + Vector2(7, 0), p + Vector2(11, 0), col, 2.0)
			draw_line(p + Vector2(0, -11), p + Vector2(0, -7), col, 2.0)
		"cross":
			draw_line(p + Vector2(-9, -9), p + Vector2(9, 9), col, 2.0)
			draw_line(p + Vector2(-9, 9), p + Vector2(9, -9), col, 2.0)
		"tick":
			draw_line(p + Vector2(-26, 0), p + Vector2(26, 0), col, 1.0)


func _draw_mode(size: Vector2) -> void:
	var w := 250.0
	var r := Rect2(Vector2(size.x - w - 20, size.y - 132), Vector2(w, 112))
	_panel(r, "CONTROL")
	var x := r.position.x + 12
	var y := r.position.y + 42
	var iw := w - 24
	_row(Vector2(x, y), "SAS", data.sas_text, iw, ACCENT)
	y += 22
	var ap_on: bool = data.ap_on
	_row(Vector2(x, y), "AUTOPILOT", "ENGAGED" if ap_on else "off", iw, GOOD if ap_on else LABEL)
	y += 22
	if ap_on:
		draw_string(_font, Vector2(x, y), String(data.ap_status), HORIZONTAL_ALIGNMENT_LEFT, -1, 12, LABEL)
	y += 22
	draw_string(_font, Vector2(x, y), "H  help    M  map", HORIZONTAL_ALIGNMENT_LEFT, -1, 12, LABEL)


func _draw_alerts(size: Vector2) -> void:
	var alerts: Array = data.alerts
	var y := 300.0
	for a in alerts:
		# Centring box starts at x=0 and spans the screen; passing size.x*0.5 as
		# the origin would centre the text off the right edge.
		draw_string(_font, Vector2(0, y), String(a),
			HORIZONTAL_ALIGNMENT_CENTER, int(size.x), 20, WARN)
		y += 28


func _draw_result(size: Vector2) -> void:
	var lines: Array = data.result_lines
	var w := 560.0
	var h := 90.0 + float(lines.size()) * 24.0
	var r := Rect2(Vector2((size.x - w) * 0.5, (size.y - h) * 0.45), Vector2(w, h))
	draw_rect(r, Color(0.03, 0.06, 0.07, 0.93), true)
	var win: bool = data.result == "ORBIT"
	draw_rect(r, GOOD if win else BAD, false, 2.0)
	draw_string(_font, r.position + Vector2(0, 50),
		"ORBIT ACHIEVED" if win else "VESSEL LOST",
		HORIZONTAL_ALIGNMENT_CENTER, int(w), 30, GOOD if win else BAD)
	var y := r.position.y + 84
	for line in lines:
		draw_string(_font, Vector2(r.position.x + 40, y), String(line),
			HORIZONTAL_ALIGNMENT_LEFT, -1, 14, VALUE)
		y += 24
	draw_string(_font, Vector2(r.position.x, r.position.y + h - 14),
		"R  restart      ESC  quit", HORIZONTAL_ALIGNMENT_CENTER, int(w), 13, LABEL)


func _draw_help(size: Vector2) -> void:
	var lines := [
		"THROTTLE      Shift / Ctrl  -  Z full  -  X cut",
		"ATTITUDE      W / S  pitch     A / D  heading",
		"STAGE         Space",
		"SAS MODES     1 surface  2 prograde  3 horizontal  4 radial  5 hold",
		"SAS OFF       T   (direct rate control: W A S D, Q / E roll)",
		"AUTOPILOT     G   flies the whole ascent",
		"TIME WARP     , / .          MAP  M          CAMERA  C",
		"RESTART       R              QUIT  Esc",
		"",
		"TO ORBIT:  climb vertically to ~500 m, then pitch over east and hold",
		"the prograde cue.  Burn until APOAPSIS clears 80 km, coast to it, then",
		"burn horizontally (SAS 3) until PERIAPSIS is above 70 km.",
	]
	var w := 620.0
	var h := 40.0 + float(lines.size()) * 21.0
	var r := Rect2(Vector2((size.x - w) * 0.5, 300.0), Vector2(w, h))
	draw_rect(r, Color(0.03, 0.06, 0.07, 0.92), true)
	draw_rect(r, EDGE, false, 1.0)
	var y := r.position.y + 30
	for line in lines:
		var col: Color = LABEL if String(line).begins_with("  ") else VALUE
		draw_string(_font, Vector2(r.position.x + 22, y), String(line),
			HORIZONTAL_ALIGNMENT_LEFT, -1, 13, col)
		y += 21
