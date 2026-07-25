class_name HUD
extends CanvasLayer

## Flight instrumentation. Everything is immediate-mode drawn in a single
## Control so the layout stays in one readable place, with the navball as the
## only child node (it needs its own 3D SubViewport).
##
## The styling target is a launch-webcast overlay: near-black and mostly
## transparent, monochrome white at three opacities plus one cool accent, and no
## framed panels -- separation comes from hairline rules and whitespace instead.
## The two readouts a viewer actually watches, speed and altitude, are
## hero-sized in the bottom corners; everything else recedes into two quiet
## columns that stay legible without competing.
##
## Every position derives from the viewport size, because the layout has to
## survive 1280x720 as well as it flatters 1600x900 -- and in particular has to
## keep clear of the 240 px navball parked at bottom centre.

# ---- palette --------------------------------------------------------------
## White at three opacities carries all the information, so colour only ever
## appears when it means something: accent for nominal/armed, amber for a
## genuine caution, red for a failure.
const TEXT := Color(1.0, 1.0, 1.0, 1.0)          ## live primary values
const DIM := Color(1.0, 1.0, 1.0, 0.62)          ## secondary values
const FAINT := Color(1.0, 1.0, 1.0, 0.38)        ## labels, and held values
const ACCENT := Color(0.42, 0.68, 1.0)
const WARN := Color(1.0, 0.74, 0.32)
const BAD := Color(1.0, 0.42, 0.38)
const SCRIM := Color(0.01, 0.02, 0.03, 0.55)     ## darkens, never frames
const RULE := Color(1.0, 1.0, 1.0, 0.16)         ## hairline separator
const TRACK_BG := Color(1.0, 1.0, 1.0, 0.14)     ## the empty part of a bar

# ---- geometry -------------------------------------------------------------
const MARGIN: float = 26.0
const COL_TOP: float = 118.0                     ## below the top band
const ROW_H: float = 19.0
const LABEL_SIZE: int = 10                       ## micro-caps
const VALUE_SIZE: int = 14
const TRACK: float = 1.5                         ## default letter tracking
const BALL_GAP: float = 20.0                     ## navball to the bottom edge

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
							   vs.y - Navball.VIEW_SIZE - BALL_GAP)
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


## Mission clock. Always hh:mm:ss, unlike fmt_time(), so the field at the top of
## the screen never changes width as the flight passes an hour.
static func fmt_clock(t: float) -> String:
	if not is_finite(t) or t < 0.0:
		return "00:00:00"
	var total: int = int(t)
	return "%02d:%02d:%02d" % [total / 3600, (total / 60) % 60, total % 60]


## Thousands separated by a space, which is what makes a five-digit hero number
## readable in the half-second a glance allows.
static func group_digits(v: float) -> String:
	if not is_finite(v):
		return "---"
	var head: String = "%d" % int(absf(v))
	var out: String = ""
	while head.length() > 3:
		out = " " + head.substr(head.length() - 3) + out
		head = head.substr(0, head.length() - 3)
	out = head + out
	return ("-" + out) if v < 0.0 else out


# ---------------------------------------------------------------------------
# drawing primitives
# ---------------------------------------------------------------------------
## draw_string() cannot letter-space, and the webcast look lives largely in the
## wide tracking of its micro-caps labels, so a tracked run is stepped glyph by
## glyph. Returns the advance consumed, which callers chain to place whatever
## comes next.
func _tracked(pos: Vector2, text: String, size: int, col: Color,
			  track: float = TRACK) -> float:
	var x: float = pos.x
	for i in range(text.length()):
		root.draw_char(font, Vector2(x, pos.y), text[i], size, col)
		x += font.get_char_size(text.unicode_at(i), size).x + track
	# The trailing gap is not part of the run: without dropping it a
	# right-aligned label sits a tracking-width short of its edge.
	return maxf(x - pos.x - track, 0.0)


func _tracked_width(text: String, size: int, track: float = TRACK) -> float:
	var w: float = 0.0
	for i in range(text.length()):
		w += font.get_char_size(text.unicode_at(i), size).x + track
	return maxf(w - track, 0.0)


func _width(text: String, size: int) -> float:
	return font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x


func _text(pos: Vector2, text: String, size: int, col: Color) -> void:
	root.draw_string(font, pos, text, HORIZONTAL_ALIGNMENT_LEFT, -1, size, col)


## Right-aligned by measuring the string, not by handing draw_string an
## alignment box: that box starts AT the position given and runs `width` to the
## right, so both "end at x" and "centred on x" need the left edge worked out
## first or the text lands half a box away.
func _text_right(right: float, y: float, text: String, size: int, col: Color) -> void:
	root.draw_string(font, Vector2(right - _width(text, size), y), text,
					 HORIZONTAL_ALIGNMENT_LEFT, -1, size, col)


func _text_centre(cx: float, y: float, text: String, size: int, col: Color) -> void:
	root.draw_string(font, Vector2(cx - _width(text, size) * 0.5, y), text,
					 HORIZONTAL_ALIGNMENT_LEFT, -1, size, col)


## A hairline drawn as a 1 px rect: draw_line() at unit width straddles the
## pixel grid and comes out grey and soft.
func _rule(x: float, y: float, w: float, col: Color = RULE) -> void:
	root.draw_rect(Rect2(x, y, w, 1.0), col, true)


func _header(x: float, y: float, w: float, text: String) -> void:
	_tracked(Vector2(x, y), text, LABEL_SIZE, FAINT, 2.6)
	_rule(x, y + 7.0, w)


## Tracked micro-caps label on the left, value hard against the right edge of
## the same column, both on one baseline.
func _row(x: float, y: float, w: float, label: String, value: String,
		  col: Color = DIM, size: int = VALUE_SIZE) -> void:
	_tracked(Vector2(x, y), label, LABEL_SIZE, FAINT)
	_text_right(x + w, y, value, size, col)


## Inline "micro-label value" pair. Returns its total advance so a run of them
## can be chained left to right, or measured up front for right alignment.
func _pair(pos: Vector2, label: String, value: String, col: Color,
		   size: int = 13) -> float:
	var lw: float = _tracked(pos, label, LABEL_SIZE, FAINT)
	_text(Vector2(pos.x + lw + 7.0, pos.y), value, size, col)
	return lw + 7.0 + _width(value, size)


func _pair_width(label: String, value: String, size: int = 13) -> float:
	return _tracked_width(label, LABEL_SIZE) + 7.0 + _width(value, size)


## Thin unframed bar: a faint track with a solid fill and no outline at all.
func _bar(x: float, y: float, w: float, h: float, frac: float, col: Color) -> void:
	root.draw_rect(Rect2(x, y, w, h), TRACK_BG, true)
	var f: float = clampf(frac, 0.0, 1.0)
	if f > 0.0:
		root.draw_rect(Rect2(x, y, w * f, h), col, true)


## Both quiet columns share a width: roomy on a wide screen, tighter at 1280 so
## they never crowd the centre or the hero readouts.
func _col_width(vs: Vector2) -> float:
	return 250.0 if vs.x >= 1440.0 else 214.0


# ---------------------------------------------------------------------------
func _draw_hud() -> void:
	if vessel == null:
		return
	var vs: Vector2 = root.size
	var el: Orbit.Elements = vessel.orbit()
	var alt: float = vessel.altitude()

	# The ball is a child node, so it composites ABOVE everything drawn here and
	# would punch straight through the help scrim. Map view hides it as well;
	# both conditions live here so there is one source of truth for them.
	var ball_shown: bool = not show_help and not info.get("map", false)
	navball.visible = ball_shown

	_draw_top(vs)
	_draw_vehicle_column(vs)
	_draw_orbit_column(vs, el)
	_draw_heroes(vs, el, alt)
	_draw_attitude(vs)
	if ball_shown:
		_draw_ball_ring(vs)
	_draw_message(vs)
	if show_help:
		_draw_help(vs)


# ---------------------------------------------------------------------------
# top band: clock, status, stage propellant strip
# ---------------------------------------------------------------------------
func _draw_top(vs: Vector2) -> void:
	var cx: float = vs.x * 0.5
	_text_centre(cx, 34.0, "T+ " + fmt_clock(vessel.mission_time), 23, TEXT)

	# Status and time warp share one tracked line. Warp only earns colour once
	# it is actually compressing time, so 1x reads as "nothing to see".
	var status: String = str(info.get("status_text", ""))
	var warp: int = info.get("warp", 1)
	var wtext: String = "WARP %dX" % warp
	if info.get("rails", false):
		wtext += "  ON RAILS"
	var sw: float = _tracked_width(status, 11, 2.4)
	var gap: float = 22.0 if status != "" else 0.0
	var total: float = sw + gap + _tracked_width(wtext, 11, 2.4)
	var x: float = cx - total * 0.5
	_tracked(Vector2(x, 54.0), status, 11, ACCENT, 2.4)
	_tracked(Vector2(x + sw + gap, 54.0), wtext, 11, FAINT if warp <= 1 else WARN, 2.4)

	_draw_stage_strip(cx, 76.0)


## The Falcon-webcast fuel strip: one thin bar per stage, spent stages left in
## place but drained, so the whole vehicle reads at a glance rather than only
## the stage currently burning.
func _draw_stage_strip(cx: float, y: float) -> void:
	var st: Array = VesselConfig.stages()
	var n: int = st.size()
	if n == 0:
		return
	var bw: float = 168.0
	var gap: float = 20.0
	var x: float = cx - (float(n) * bw + float(n - 1) * gap) * 0.5
	for i in range(n):
		var live: bool = i == vessel.stage_index
		var frac: float = 0.0
		if live:
			frac = vessel.fuel_fraction()
		elif i > vessel.stage_index:
			frac = 1.0                                  ## still sealed
		var lcol: Color = DIM if live else FAINT
		var sname: String = str(st[i].get("name", "--")).to_upper()
		_tracked(Vector2(x, y), "S%d  %s" % [i + 1, sname], LABEL_SIZE, lcol, 1.8)
		_text_right(x + bw, y, "%d%%" % int(round(frac * 100.0)), 11, lcol)
		var fill: Color = FAINT
		if live:
			fill = ACCENT if frac > 0.18 else WARN
		_bar(x, y + 6.0, bw, 3.0, frac, fill)
		x += bw + gap


# ---------------------------------------------------------------------------
# left column: propulsion, then aero / loads
# ---------------------------------------------------------------------------
func _draw_vehicle_column(vs: Vector2) -> void:
	var w: float = _col_width(vs)
	var x: float = MARGIN
	var y: float = COL_TOP
	var stage: Dictionary = vessel.active_stage()

	_header(x, y, w, "VEHICLE")
	y += 26.0
	_row(x, y, w, "STAGE %d" % (vessel.stage_index + 1),
		 str(stage.get("name", "--")).to_upper(), TEXT, 15)
	y += ROW_H + 3.0

	_row(x, y, w, "THROTTLE", "%d%%" % int(round(vessel.throttle * 100.0)), TEXT)
	_bar(x, y + 7.0, w, 3.0, vessel.throttle, ACCENT)
	y += ROW_H + 5.0

	var ff: float = vessel.fuel_fraction()
	_row(x, y, w, "PROPELLANT", "%s kg" % group_digits(vessel.state.fuel), TEXT)
	_bar(x, y + 7.0, w, 3.0, ff, ACCENT if ff > 0.18 else WARN)
	y += ROW_H + 5.0

	var dv_stage: float = VesselConfig.stage_delta_v(vessel.stage_index, vessel.state.fuel)
	var dv_total: float = VesselConfig.delta_v_remaining(vessel.stage_index, vessel.state.fuel)
	_row(x, y, w, "STAGE DELTA-V", "%s m/s" % group_digits(dv_stage)); y += ROW_H
	_row(x, y, w, "TOTAL DELTA-V", "%s m/s" % group_digits(dv_total)); y += ROW_H
	# A TWR below one is only a caution while the engine is actually lit.
	var twr: float = vessel.tel.get("twr", 0.0)
	var lifting: bool = twr >= 1.0 or vessel.throttle < 0.02
	_row(x, y, w, "TWR", "%.2f" % twr, DIM if lifting else WARN); y += ROW_H
	var mass: float = vessel.tel.get("mass", vessel.mass())
	_row(x, y, w, "MASS", "%s kg" % group_digits(mass))
	y += ROW_H + 18.0

	_header(x, y, w, "AERO / LOADS")
	y += 26.0
	_row(x, y, w, "MACH", "%.2f" % vessel.tel.get("mach", 0.0)); y += ROW_H
	var q: float = vessel.tel.get("q_dyn", 0.0)
	_row(x, y, w, "DYN PRESS", "%.2f kPa" % (q / 1000.0), WARN if q > 45000.0 else DIM)
	y += ROW_H
	var g: float = vessel.tel.get("g_force", 0.0)
	_row(x, y, w, "G-FORCE", "%.2f g" % g, WARN if g > 5.0 else DIM); y += ROW_H
	_row(x, y, w, "AOA", "%.1f deg" % vessel.tel.get("aoa", 0.0)); y += ROW_H
	_row(x, y, w, "MAX Q", "%.1f kPa" % (vessel.max_q / 1000.0), FAINT)


# ---------------------------------------------------------------------------
# right column: orbit, then systems
# ---------------------------------------------------------------------------
func _draw_orbit_column(vs: Vector2, el: Orbit.Elements) -> void:
	var w: float = _col_width(vs)
	var x: float = vs.x - MARGIN - w
	var y: float = COL_TOP

	_header(x, y, w, "ORBIT")
	y += 26.0
	# Accent means "this apsis is out of the air": the one thing the player is
	# flying towards.
	var ap_col: Color = ACCENT if el.closed and el.apoapsis > CelestialBody.ATMO_TOP else DIM
	var pe_col: Color = ACCENT if el.closed and el.periapsis > CelestialBody.ATMO_TOP else WARN
	_row(x, y, w, "APOAPSIS", fmt_dist(el.apoapsis) if el.closed else "ESCAPE", ap_col, 15)
	y += ROW_H
	_row(x, y, w, "TIME TO AP", fmt_time(el.time_to_apoapsis)); y += ROW_H
	var pe: String = fmt_dist(el.periapsis) if is_finite(el.periapsis) else "---"
	_row(x, y, w, "PERIAPSIS", pe, pe_col, 15); y += ROW_H
	_row(x, y, w, "ECCENTRICITY", "%.4f" % el.eccentricity); y += ROW_H
	_row(x, y, w, "INCLINATION", "%.2f deg" % rad_to_deg(el.inclination)); y += ROW_H
	_row(x, y, w, "PERIOD", fmt_time(el.period) if el.closed else "---"); y += ROW_H
	var need: float = info.get("circ_dv", NAN)
	var need_text: String = "---"
	var need_col: Color = FAINT
	if is_finite(need):
		need_text = "%s m/s" % group_digits(need)
		need_col = WARN if need > 1.0 else DIM
	_row(x, y, w, "CIRC DELTA-V", need_text, need_col)
	y += ROW_H + 18.0

	_header(x, y, w, "SYSTEMS")
	y += 26.0
	_row(x, y, w, "CAMERA", str(info.get("cam", "ORBIT")).to_upper()); y += ROW_H
	var remaining: int = maxi(VesselConfig.stages().size() - vessel.stage_index, 0)
	_row(x, y, w, "STAGES LEFT", "%d" % remaining); y += ROW_H
	_row(x, y, w, "HELP", "H", FAINT)


# ---------------------------------------------------------------------------
# hero readouts
# ---------------------------------------------------------------------------
## Speed bottom-left, altitude bottom-right, exactly as a webcast frames them:
## one big number each with a small unit beside it and a quiet second line
## under. Both stay well outside the navball's 240 px column.
func _draw_heroes(vs: Vector2, el: Orbit.Elements, alt: float) -> void:
	var big: int = clampi(int(vs.x * 0.032), 40, 56)
	var lbl_y: float = vs.y - 92.0
	var num_y: float = vs.y - 48.0
	var sub_y: float = vs.y - 22.0

	# ---- speed ----
	var spd: String = group_digits(vessel.surface_velocity().length())
	_tracked(Vector2(MARGIN, lbl_y), "SPEED", LABEL_SIZE, DIM, 4.0)
	_text(Vector2(MARGIN, num_y), spd, big, TEXT)
	_tracked(Vector2(MARGIN + _width(spd, big) + 9.0, num_y), "M/S",
			 LABEL_SIZE + 1, DIM, 2.0)

	var vsp: float = vessel.vertical_speed()
	var x: float = MARGIN
	x += _pair(Vector2(x, sub_y), "ORBITAL",
			   "%s m/s" % group_digits(vessel.orbital_speed()), DIM) + 18.0
	_pair(Vector2(x, sub_y), "VERT", "%+.0f m/s" % vsp, DIM if vsp >= 0.0 else WARN)

	# ---- altitude ----
	var right: float = vs.x - MARGIN
	var unit: String = "KM" if absf(alt) >= 1000.0 else "M"
	var atext: String = String.num(alt / 1000.0, 1) if absf(alt) >= 1000.0 \
		else "%d" % int(round(alt))
	var uw: float = _tracked_width(unit, LABEL_SIZE + 1, 2.0)
	_tracked(Vector2(right - uw, num_y), unit, LABEL_SIZE + 1, DIM, 2.0)
	_text(Vector2(right - uw - 9.0 - _width(atext, big), num_y), atext, big, TEXT)
	_tracked(Vector2(right - _tracked_width("ALTITUDE", LABEL_SIZE, 4.0), lbl_y),
			 "ALTITUDE", LABEL_SIZE, DIM, 4.0)

	# The apsides repeat here deliberately: during an ascent they are read
	# together with altitude, not with the orbital elements.
	var ap: String = fmt_dist(el.apoapsis) if el.closed else "escape"
	var pe: String = fmt_dist(el.periapsis) if is_finite(el.periapsis) else "---"
	var gx: float = right - (_pair_width("AP", ap) + 18.0 + _pair_width("PE", pe))
	gx += _pair(Vector2(gx, sub_y), "AP", ap, DIM) + 18.0
	_pair(Vector2(gx, sub_y), "PE", pe, DIM)


# ---------------------------------------------------------------------------
# navball surround
# ---------------------------------------------------------------------------
## SAS state and the attitude triple, stacked above the ball. Both are drawn in
## map view too, where the ball itself is hidden: the flight state must never
## become unreachable.
func _draw_attitude(vs: Vector2) -> void:
	var cx: float = vs.x * 0.5
	var ball_top: float = vs.y - Navball.VIEW_SIZE - BALL_GAP

	# The scrim is measured from the string. "AUTOPILOT - RE-BOOSTING APOAPSIS"
	# is four times the length of "SAS OFF", and a fixed box either clips the
	# long one or floats around the short one.
	var sas: String = str(info.get("sas_text", "SAS OFF"))
	var size: int = 14
	var ts: Vector2 = font.get_string_size(sas, HORIZONTAL_ALIGNMENT_LEFT, -1, size)
	var pad := Vector2(14.0, 6.0)
	# Stack the scrim ON TOP OF the attitude row by measurement, not by a fixed
	# offset. At a fixed ball_top - 42 the scrim's lower edge fell at ball_top-11
	# while the attitude glyphs reached up to ball_top-19, so the two crossed by
	# about 8 px -- the same sort of mismatch this readout was fixed for.
	var att_y: float = ball_top - 10.0
	var box_h: float = ts.y + pad.y * 2.0
	var box_bottom: float = att_y - font.get_ascent(15) - 8.0
	var box := Rect2(cx - ts.x * 0.5 - pad.x, box_bottom - box_h,
					 ts.x + pad.x * 2.0, box_h)
	root.draw_rect(box, SCRIM, true)
	# HORIZONTAL_ALIGNMENT_CENTER centres inside a box that STARTS at the
	# position given, so the origin is the box's left edge -- passing cx here
	# would centre the text on cx + box_width / 2.
	root.draw_string(font, Vector2(box.position.x, box.position.y + pad.y + font.get_ascent(size)),
					 sas, HORIZONTAL_ALIGNMENT_CENTER, box.size.x, size,
					 ACCENT if info.get("sas_on", false) else FAINT)

	# A held reading -- no live reference for it -- is dimmed rather than
	# hidden, so it can never be mistaken for a fresh one.
	var hcol: Color = DIM if info.get("heading_valid", true) else FAINT
	var rcol: Color = DIM if info.get("roll_valid", true) else FAINT
	var htext: String = "%03d" % int(round(rad_to_deg(info.get("heading", 0.0))))
	var ptext: String = "%+.0f" % rad_to_deg(info.get("pitch", 0.0))
	var rtext: String = "%+.0f" % rad_to_deg(info.get("roll", 0.0))
	var gap: float = 20.0
	var total: float = _pair_width("HDG", htext, 15) + _pair_width("PITCH", ptext, 15) \
		+ _pair_width("ROLL", rtext, 15) + gap * 2.0
	var y: float = att_y
	var x: float = cx - total * 0.5
	x += _pair(Vector2(x, y), "HDG", htext, hcol, 15) + gap
	x += _pair(Vector2(x, y), "PITCH", ptext, DIM, 15) + gap
	_pair(Vector2(x, y), "ROLL", rtext, rcol, 15)


## A single hairline ring with four ticks, not a bezel: the ball already carries
## its own inner rim, so this only has to close the composition.
func _draw_ball_ring(vs: Vector2) -> void:
	var c := Vector2(vs.x * 0.5, vs.y - Navball.VIEW_SIZE * 0.5 - BALL_GAP)
	var r: float = Navball.VIEW_SIZE * 0.5 - 1.0
	root.draw_arc(c, r, 0.0, TAU, 96, Color(1.0, 1.0, 1.0, 0.18), 1.0, true)
	for i in range(4):
		var d := Vector2(cos(float(i) * PI * 0.5), sin(float(i) * PI * 0.5))
		root.draw_line(c + d * (r - 7.0), c + d * r, Color(1.0, 1.0, 1.0, 0.30), 1.0, true)


# ---------------------------------------------------------------------------
# banners
# ---------------------------------------------------------------------------
## Event banner: a scrim with one rule down the leading edge. A framed box here
## would be the loudest thing on screen, which is backwards for something that
## appears for three seconds.
func _draw_message(vs: Vector2) -> void:
	if message == "":
		return
	var size: int = 26
	var maxw: float = vs.x - MARGIN * 6.0
	while size > 14 and _width(message, size) > maxw:
		size -= 2
	var w: float = _width(message, size)
	var box := Rect2(vs.x * 0.5 - w * 0.5 - 26.0, vs.y * 0.30, w + 52.0, 52.0)
	root.draw_rect(box, Color(0.01, 0.02, 0.03, 0.72), true)
	root.draw_rect(Rect2(box.position, Vector2(2.0, box.size.y)), message_color, true)
	_text_centre(vs.x * 0.5, box.position.y + 34.0, message, size, message_color)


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
	"B                back to the assembly building",
	"MOUSE DRAG       orbit camera                WHEEL     zoom",
	"",
	"Mission time runs at 3x wall-clock, so launch to orbit takes about 84 s.",
	"Time warp multiplies that further; the physics is identical either way.",
	"",
	"GOAL: raise BOTH apoapsis and periapsis above 70 km.",
	"Pitch east and let gravity turn the rocket -- do not fight the airflow.",
]


## Full-bleed scrim rather than a dialog: the overlay IS a modal state, so it
## needs no frame to say so.
func _draw_help(vs: Vector2) -> void:
	root.draw_rect(Rect2(Vector2.ZERO, vs), Color(0.01, 0.02, 0.03, 0.96), true)
	var x: float = maxf(vs.x * 0.5 - 380.0, MARGIN * 2.0)
	# Centre the block from its actual height: a hard-coded offset stops being
	# centred the moment a line is added, and at 720p the tail would reach down
	# into the hero readouts.
	var block_h: float = 42.0 + float(HELP_LINES.size() - 1) * 24.0
	var y: float = maxf(vs.y * 0.5 - block_h * 0.5, 72.0)
	var w: float = minf(760.0, vs.x - x - MARGIN * 2.0)

	_tracked(Vector2(x, y), HELP_LINES[0], 15, ACCENT, 5.0)
	_tracked(Vector2(x + w - _tracked_width("H  CLOSE", LABEL_SIZE, 3.0), y),
			 "H  CLOSE", LABEL_SIZE, FAINT, 3.0)
	_rule(x, y + 13.0, w, Color(1.0, 1.0, 1.0, 0.22))
	y += 42.0

	for i in range(1, HELP_LINES.size()):
		var line: String = HELP_LINES[i]
		var cut: int = line.find("  ")
		if line.begins_with("GOAL"):
			_text(Vector2(x, y), line, 15, WARN)
		elif cut <= 0:
			_text(Vector2(x, y), line, 15, DIM)
		else:
			# The key column is whatever precedes the first run of spaces. Drawn
			# as its own run at the measured width of that prefix, so the keys
			# lift out of the prose without disturbing the space-padded columns
			# the rest of the line relies on.
			var keys: String = line.substr(0, cut)
			_text(Vector2(x, y), keys, 15, TEXT)
			_text(Vector2(x + _width(keys, 15), y), line.substr(cut), 15, DIM)
		y += 24.0
