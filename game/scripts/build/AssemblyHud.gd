class_name AssemblyHud
extends CanvasLayer

## The assembly screen's interface: the parts palette, the stack being built, the
## live performance readout and the validator's verdict, all immediate-mode drawn
## into one Control exactly the way HUD.gd draws the flight instruments.
##
## The look is deliberately the flight HUD's: near-black, white at three
## opacities, one cool accent, hairline rules and whitespace instead of framed
## panels. That is not a coincidence to be maintained by hand -- the palette
## constants and the numeric formatters are HUD's own statics, imported below, so
## the two screens cannot drift apart. Only the drawing primitives are a second
## copy, because HUD's are bound to its own root Control.
##
## ---- who owns what ---------------------------------------------------------
## This node owns the VehicleDesign and is the only thing that mutates it.
## AssemblyView is a pure renderer. Every edit funnels through _recompute(),
## which reclamps the cursor, recaches the readouts, pushes the design to the
## view and queues a redraw. Nothing is recomputed per frame: an assembly screen
## is static between keystrokes, and stats() and validate() each cost a compile.
##
## ---- the stack column reads downward ---------------------------------------
## The design is ordered bottom-to-top, but the stack panel draws it nose-first
## so the column is a picture of the vehicle standing beside it: pressing DOWN
## moves down the rocket, and the bottom row is the thing sitting on the pad.
## Every row is labelled with its stage regardless.
##
## ---- input -----------------------------------------------------------------
## Handled in _input rather than _unhandled_input, so this node gets first look
## however the integrator orders the scene, and so the flight controls -- which
## share letters like S and R -- can never fire underneath the editor. Only
## events actually used are marked handled. Mouse RELEASES are never swallowed,
## because AssemblyView's camera drag needs to see the button come up even when
## the pointer has wandered over a panel by then.
##
## Hit testing works off the rectangles the last draw recorded, which is the
## usual immediate-mode trade: the first frame must be drawn before a click can
## land, and it always is.

## The player pressed LAUNCH on a design with no blocking errors. The live design
## is handed over, not a copy -- the expected response is design.install(), which
## snapshots it into VesselConfig anyway.
signal launch_requested(design: VehicleDesign)

## The player asked for a clean slate. The editor deliberately does NOT act on it
## itself: what "reset" means -- back to stock, back to the last vehicle flown,
## out to a menu -- belongs to the game, which can answer with load_stock(),
## set_design() or a scene change.
signal reset_requested()

# ---- palette --------------------------------------------------------------
const TEXT := HUD.TEXT
const DIM := HUD.DIM
const FAINT := HUD.FAINT
const ACCENT := HUD.ACCENT
const WARN := HUD.WARN
const BAD := HUD.BAD
const RULE := HUD.RULE
const TRACK_BG := HUD.TRACK_BG
const GHOST := Color(1.0, 1.0, 1.0, 0.22)        ## a disabled control

# ---- geometry -------------------------------------------------------------
const MARGIN: float = 26.0
const TOP: float = 106.0                         ## first panel header baseline
const HEAD_GAP: float = 26.0                     ## header baseline to first row
const ROW_H: float = 17.0                        ## every list row, everywhere
const LABEL_SIZE: int = 10                       ## micro-caps
const VALUE_SIZE: int = 13
const PROSE_SIZE: int = 12                       ## descriptions and validator text
const PROSE_LINES: int = 3
const TRACK: float = 1.5
const TAG_W: float = 30.0                        ## the ENG / TNK column in the stack

## Two lines of bindings along the bottom edge. Discoverability is the whole
## point of an editor screen, so they are always on: no help key to find first.
const KEYS_A: Array = [
	["SPACE", "ADD PART"], ["X", "REMOVE"], ["S", "SPLIT STAGE"], ["M", "MERGE UP"],
	["N", "NEW STAGE"], ["TAB", "SWITCH PANE"], ["UP/DOWN", "MOVE"],
]
const KEYS_B: Array = [
	["ENTER", "LAUNCH"], ["F", "FRAME"], ["C", "CLEAR"], ["R", "RESET"],
	["CLICK", "ADD / SELECT"], ["RIGHT-CLICK", "REMOVE"], ["DRAG", "ORBIT"],
	["WHEEL", "ZOOM"],
]

var root: Control
var font: Font

## Set by the integrator (or attach_view). Null is fine: the editor is fully
## usable without a 3D preview, which is what the headless checks rely on.
var view: AssemblyView = null

var design: VehicleDesign = null
var message: String = ""
var message_color: Color = ACCENT

# ---- cursors --------------------------------------------------------------
var focus_stack: bool = false                    ## which pane the keyboard drives
var palette_row: int = 0                         ## index into _palette, never a header
var sel_stage: int = 0
var sel_index: int = -1                          ## -1 == the stage itself, not a part

# ---- caches, rebuilt only by _recompute() ---------------------------------
var _palette: Array = []                         ## { header: bool, cat: int, id: String }
var _stack_rows: Array = []                      ## { stage: int, index: int }, nose first
var _stations: Dictionary = {}                   ## Vector2i(stage, index) -> layout entry
var _stats: Dictionary = {}
var _problems: Array = []
var _errors: int = 0
var _warnings: int = 0

var _palette_scroll: int = 0
var _stack_scroll: int = 0
var _hover_palette: int = -1
var _hover_stack: int = -1
var _palette_rects: Array = []
var _stack_rects: Array = []
var _launch_rect: Rect2 = Rect2()
var _clear_armed: bool = false
var _msg_timer: float = 0.0


# ---------------------------------------------------------------------------
# Construction
# ---------------------------------------------------------------------------
## Safe to call before or after the node enters the tree; the viewport hook-up
## below is guarded either way.
func build() -> void:
	layer = 10
	font = ThemeDB.fallback_font

	root = Control.new()
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	# Nothing here is a Control the mouse can hit: input arrives through _input
	# and is hit-tested against the drawn rectangles instead.
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.draw.connect(_draw_screen)
	add_child(root)

	_build_palette()
	if design == null:
		design = VehicleDesign.new()
	_recompute()
	# A resize only needs a redraw, and the hook-up is a nicety: guarded so this
	# screen can also be built before the node has a viewport to ask.
	var vp: Viewport = get_viewport()
	if vp != null:
		vp.size_changed.connect(_on_resized)


## Flat palette rows, grouped by category. The grouping comes from the order
## PartCatalogue.all() is in rather than from a hard-coded category list, so a
## part added to the catalogue appears here with no change at all.
func _build_palette() -> void:
	_palette.clear()
	var last_cat: int = -1
	for p in PartCatalogue.all():
		var part: Dictionary = p
		var cat: int = int(part["category"])
		if cat != last_cat:
			_palette.append({"header": true, "cat": cat, "id": ""})
			last_cat = cat
		var id: String = part["id"]
		_palette.append({"header": false, "cat": cat, "id": id})
	palette_row = _first_part_row()


func _first_part_row() -> int:
	for i in range(_palette.size()):
		var row: Dictionary = _palette[i]
		if not bool(row["header"]):
			return i
	return 0


# ---------------------------------------------------------------------------
# Public API
# ---------------------------------------------------------------------------
## Edit a different vehicle. The camera refits, because this is a new object and
## not an edit to the one on screen.
func set_design(d: VehicleDesign) -> void:
	design = d if d != null else VehicleDesign.new()
	sel_stage = 0
	sel_index = design.part_count(0) - 1
	_stack_scroll = 0
	_recompute()
	if view != null:
		view.set_design(design, true)


func attach_view(v: AssemblyView) -> void:
	view = v
	if view != null and design != null:
		view.set_design(design, true)
		view.set_selection(sel_stage, sel_index)


## The factory two-stage vehicle, as the starting point the catalogue was
## balanced around.
func load_stock() -> void:
	set_design(VehicleDesign.stock())
	_note("STOCK VEHICLE LOADED", TEXT)


func clear_design() -> void:
	if design == null:
		return
	design.clear()
	sel_stage = 0
	sel_index = -1
	_recompute()
	_note("DESIGN CLEARED", TEXT)


func stats() -> Dictionary:
	return _stats


func problems() -> Array:
	return _problems


func error_count() -> int:
	return _errors


func warning_count() -> int:
	return _warnings


## True when validate() holds no blocking error -- which is exactly when LAUNCH
## is live.
func is_flyable() -> bool:
	return _errors == 0


func refresh() -> void:
	_redraw()


# ---------------------------------------------------------------------------
# Editing
# ---------------------------------------------------------------------------
## Add the palette's current selection.
func add_selected_part() -> bool:
	return add_part(_palette_id(palette_row))


## Add a catalogue part directly ABOVE the stack cursor and move the cursor onto
## it, so repeated adds stack upward the way a rocket is actually assembled:
## engine, tank, tank, nose. With the cursor on a stage row (index -1) the part
## lands at that stage's base, which is where an engine belongs.
func add_part(id: String) -> bool:
	if design == null:
		return false
	var at: int = sel_index + 1
	if not design.add_part(id, sel_stage, at):
		_note("NO SUCH PART", BAD)
		return false
	sel_index = at
	_recompute()
	_note("ADDED  " + _part_name(id).to_upper(), ACCENT)
	return true


## Remove the selected part -- or, with the cursor on an empty stage, that stage.
## An empty stage is a blocking error, so it has to be reachable.
func remove_selected() -> bool:
	if design == null:
		return false

	if sel_index < 0:
		if design.part_count(sel_stage) > 0:
			_note("SELECT A PART TO REMOVE, OR EMPTY THE STAGE FIRST", WARN)
			return false
		if not design.remove_stage(sel_stage):
			_note("A DESIGN ALWAYS KEEPS ONE STAGE", WARN)
			return false
		sel_stage = clampi(sel_stage, 0, design.stage_count() - 1)
		sel_index = design.part_count(sel_stage) - 1
		_recompute()
		_note("STAGE REMOVED", TEXT)
		return true

	var gone: String = _placed_name(sel_stage, sel_index)
	if not design.remove_part(sel_stage, sel_index):
		return false
	# Falls to -1 when the stage empties, which is the stage row -- the cursor
	# never lands nowhere.
	sel_index = mini(sel_index, design.part_count(sel_stage) - 1)
	_recompute()
	_note("REMOVED  " + gone.to_upper(), TEXT)
	return true


## Put a stage boundary directly BELOW the selected part: it and everything above
## it in that stage become a new stage. This is the whole "where does one stage
## end and the next begin" control, and it is expressed purely through add_stage
## and move_part so VehicleDesign stays the only thing that knows what a stage is.
func split_stage() -> bool:
	if design == null:
		return false
	if sel_index <= 0:
		_note("SELECT THE PART THAT SHOULD START THE NEW STAGE", WARN)
		return false
	var n: int = design.part_count(sel_stage)
	var upper: int = design.add_stage(sel_stage + 1)
	# Each move pulls the next part down into sel_index, so the source index never
	# advances and the order is preserved.
	for _i in range(n - sel_index):
		design.move_part(sel_stage, sel_index, upper, -1)
	sel_stage = upper
	sel_index = 0
	_recompute()
	_note("STAGE SPLIT  -  %d STAGES" % design.stage_count(), ACCENT)
	return true


## Delete the boundary at the TOP of the cursor's stage: its parts join the stage
## above, keeping their order underneath that stage's own.
func merge_stage_up() -> bool:
	if design == null:
		return false
	if sel_stage + 1 >= design.stage_count():
		_note("NOTHING ABOVE THIS STAGE TO MERGE INTO", WARN)
		return false
	var n: int = design.part_count(sel_stage)
	for i in range(n):
		design.move_part(sel_stage, 0, sel_stage + 1, i)
	# Removing the emptied lower stage shifts the merged one down into its index,
	# so sel_stage is already right and the moved parts kept their indices.
	design.remove_stage(sel_stage)
	sel_index = maxi(sel_index, 0)
	_recompute()
	_note("STAGES MERGED  -  %d STAGES" % design.stage_count(), TEXT)
	return true


## An empty stage on top, so a vehicle can be built upward without having to
## split afterwards.
func new_stage() -> void:
	if design == null:
		return
	sel_stage = design.add_stage(-1)
	sel_index = -1
	_recompute()
	_note("STAGE %d ADDED" % (sel_stage + 1), TEXT)


func select_stack(stage: int, index: int) -> void:
	if design == null:
		return
	sel_stage = clampi(stage, 0, design.stage_count() - 1)
	sel_index = clampi(index, -1, design.part_count(sel_stage) - 1)
	if view != null:
		view.set_selection(sel_stage, sel_index)
	_redraw()


## Move the palette cursor onto a part id. False if the catalogue has no such id.
func select_part_id(id: String) -> bool:
	for i in range(_palette.size()):
		var row: Dictionary = _palette[i]
		if not bool(row["header"]) and String(row["id"]) == id:
			palette_row = i
			_redraw()
			return true
	return false


## Hand the design to the game, unless the validator is holding a blocking error.
func request_launch() -> bool:
	if design == null:
		return false
	if _errors > 0:
		_note("LAUNCH BLOCKED  -  %d ERROR%s TO CLEAR"
			  % [_errors, "" if _errors == 1 else "S"], BAD)
		return false
	_note("LAUNCH", ACCENT)
	launch_requested.emit(design)
	return true


# ---------------------------------------------------------------------------
# Cache
# ---------------------------------------------------------------------------
## The one place the readouts are rebuilt. Called after every edit and never per
## frame: stats() and validate() compile the design, which is cheap for a
## keystroke and wasteful sixty times a second.
func _recompute() -> void:
	_stack_rows.clear()
	_stations.clear()
	_stats = {}
	_problems = []
	_errors = 0
	_warnings = 0

	if design != null:
		sel_stage = clampi(sel_stage, 0, design.stage_count() - 1)
		sel_index = clampi(sel_index, -1, design.part_count(sel_stage) - 1)

		for it in design.layout():
			var item: Dictionary = it
			_stations[Vector2i(int(item["stage"]), int(item["index"]))] = item

		_stats = design.stats()
		_problems = design.validate()
		for p in _problems:
			var prob: Dictionary = p
			if int(prob["severity"]) == VehicleDesign.Severity.ERROR:
				_errors += 1
			else:
				_warnings += 1

		# Nose first, and each stage's own row above its parts, so the column
		# reads downward as the vehicle stands.
		for si in range(design.stage_count() - 1, -1, -1):
			_stack_rows.append({"stage": si, "index": -1})
			for pi in range(design.part_count(si) - 1, -1, -1):
				_stack_rows.append({"stage": si, "index": pi})

	if view != null:
		view.set_design(design, false)
		view.set_selection(sel_stage, sel_index)
	_redraw()


func _redraw() -> void:
	if root != null:
		root.queue_redraw()


func _on_resized() -> void:
	_redraw()


func _note(text: String, col: Color) -> void:
	message = text
	message_color = col
	_msg_timer = 4.0
	_redraw()


## The message decays on its own so the hint line underneath comes back; nothing
## else here runs per frame.
func _process(dt: float) -> void:
	if _msg_timer <= 0.0:
		return
	_msg_timer -= dt
	if _msg_timer <= 0.0:
		message = ""
		_redraw()


# ---------------------------------------------------------------------------
# Small queries
# ---------------------------------------------------------------------------
func _palette_id(row: int) -> String:
	if row < 0 or row >= _palette.size():
		return ""
	var r: Dictionary = _palette[row]
	return "" if bool(r["header"]) else String(r["id"])


func _part_name(id: String) -> String:
	var p: Dictionary = PartCatalogue.get_part(id)
	return "part" if p.is_empty() else String(p["name"])


func _placed_name(stage: int, index: int) -> String:
	var p: Dictionary = design.part_at(stage, index)
	return "part" if p.is_empty() else String(p["name"])


func _total_parts() -> int:
	if design == null:
		return 0
	var n: int = 0
	for si in range(design.stage_count()):
		n += design.part_count(si)
	return n


## Row index of the stack cursor, or 0 when the list is empty.
func _cursor_row() -> int:
	for i in range(_stack_rows.size()):
		var r: Dictionary = _stack_rows[i]
		if int(r["stage"]) == sel_stage and int(r["index"]) == sel_index:
			return i
	return 0


## Micro-caps tag standing in for the category in the stack column, where there
## is no room for "Propellant tank".
static func _cat_tag(cat: int) -> String:
	match cat:
		PartCatalogue.Category.ENGINE:
			return "ENG"
		PartCatalogue.Category.TANK:
			return "TNK"
		PartCatalogue.Category.DECOUPLER:
			return "DEC"
		PartCatalogue.Category.CAPSULE:
			return "CRW"
		PartCatalogue.Category.NOSE:
			return "NSE"
		PartCatalogue.Category.FIN:
			return "FIN"
	return "---"


# ---------------------------------------------------------------------------
# Drawing primitives
# ---------------------------------------------------------------------------
# A second copy of HUD.gd's, because those are instance methods bound to its own
# root Control. The palette and the formatters are NOT copied -- they are HUD's
# statics, imported at the top, so the two screens share one look by construction.

## draw_string() cannot letter-space, and the whole look lives in the wide
## tracking of its micro-caps labels, so a tracked run is stepped glyph by glyph.
## Returns the advance consumed, which callers chain.
func _tracked(pos: Vector2, text: String, size: int, col: Color,
			  track: float = TRACK) -> float:
	var x: float = pos.x
	for i in range(text.length()):
		root.draw_char(font, Vector2(x, pos.y), text[i], size, col)
		x += font.get_char_size(text.unicode_at(i), size).x + track
	# The trailing gap is not part of the run: keeping it would leave a
	# right-aligned label one tracking-width short of its edge.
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


## Right-aligned by measuring the string rather than by handing draw_string an
## alignment box: that box starts AT the position given and runs `width` to the
## right, so "end at x" needs the left edge worked out first.
func _text_right(right: float, y: float, text: String, size: int, col: Color) -> void:
	root.draw_string(font, Vector2(right - _width(text, size), y), text,
					 HORIZONTAL_ALIGNMENT_LEFT, -1, size, col)


func _tracked_centre(cx: float, y: float, text: String, size: int, col: Color,
					 track: float = TRACK) -> void:
	_tracked(Vector2(cx - _tracked_width(text, size, track) * 0.5, y), text, size, col, track)


## A hairline drawn as a 1 px rect: draw_line() at unit width straddles the pixel
## grid and comes out grey and soft.
func _rule(x: float, y: float, w: float, col: Color = RULE) -> void:
	root.draw_rect(Rect2(x, y, w, 1.0), col, true)


func _header(x: float, y: float, w: float, text: String) -> void:
	_tracked(Vector2(x, y), text, LABEL_SIZE, FAINT, 2.6)
	_rule(x, y + 7.0, w)


## Tracked micro-caps label left, value hard against the right edge of the same
## column, both on one baseline.
func _row(x: float, y: float, w: float, label: String, value: String,
		  col: Color = DIM, size: int = VALUE_SIZE) -> void:
	_tracked(Vector2(x, y), label, LABEL_SIZE, FAINT)
	_text_right(x + w, y, value, size, col)


## Inline "micro-label value" pair. Returns its advance so a run can be chained.
func _pair(pos: Vector2, label: String, value: String, col: Color,
		   size: int = 12) -> float:
	var lw: float = _tracked(pos, label, LABEL_SIZE, FAINT)
	_text(Vector2(pos.x + lw + 6.0, pos.y), value, size, col)
	return lw + 6.0 + _width(value, size)


## Thin unframed bar: a faint track, a solid fill, no outline at all.
func _bar(x: float, y: float, w: float, h: float, frac: float, col: Color) -> void:
	root.draw_rect(Rect2(x, y, w, h), TRACK_BG, true)
	var f: float = clampf(frac, 0.0, 1.0)
	if f > 0.0:
		root.draw_rect(Rect2(x, y, w * f, h), col, true)


## Number of wrapped lines a paragraph would take in a column `w` wide.
func _prose_lines(text: String, w: float) -> int:
	var lh: float = font.get_height(PROSE_SIZE)
	if lh <= 0.0:
		return 1
	var h: float = font.get_multiline_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, w,
												  PROSE_SIZE).y
	return maxi(int(round(h / lh)), 1)


## draw_multiline_string simply stops at max_lines, which leaves a sentence cut
## off mid-word and reading like a bug rather than a decision. Trimming on a word
## boundary and marking it says "there is more of this" instead.
func _fit_prose(text: String, w: float, lines: int) -> String:
	if _prose_lines(text, w) <= lines:
		return text
	var words: PackedStringArray = text.split(" ")
	var out: String = ""
	for i in range(words.size()):
		var next: String = out + words[i] + " "
		if _prose_lines(next + "...", w) > lines:
			break
		out = next
	return out.strip_edges() + "..."


## Trim to fit, because part names run to twenty-odd characters and a column here
## is 252 px wide at 1280.
func _clip(text: String, size: int, maxw: float) -> String:
	if _width(text, size) <= maxw:
		return text
	var s: String = text
	while s.length() > 1 and _width(s + "..", size) > maxw:
		s = s.substr(0, s.length() - 1)
	return s.strip_edges() + ".."


## Roomy on a wide screen, tighter at 1280 so the two columns never crowd the
## vehicle standing between them.
func _col_width(vs: Vector2) -> float:
	return 300.0 if vs.x >= 1440.0 else 252.0


# ---------------------------------------------------------------------------
# Layout
# ---------------------------------------------------------------------------
## Everything is measured from the bottom edge upward -- key lines, hint, then the
## bottom-anchored blocks in each column -- and the two scrolling lists take
## whatever height is left. That is what keeps the screen honest at 1280x720 as
## well as 1600x900 without a single hard-coded panel height.
func _draw_screen() -> void:
	if design == null or font == null:
		return
	var vs: Vector2 = root.size
	_palette_rects.clear()
	_stack_rects.clear()
	_launch_rect = Rect2()

	var w: float = _col_width(vs)
	var keys_y2: float = vs.y - 26.0
	var keys_y1: float = keys_y2 - 17.0
	var hint_y: float = keys_y1 - 22.0
	var floor_y: float = hint_y - 16.0

	_draw_top(vs)
	_draw_palette(MARGIN, w, floor_y)
	_draw_right(vs, vs.x - MARGIN - w, w, floor_y)
	_draw_hint(vs, hint_y)
	_draw_key_line(vs.x * 0.5, keys_y1, KEYS_A, vs.x - MARGIN * 2.0)
	_draw_key_line(vs.x * 0.5, keys_y2, KEYS_B, vs.x - MARGIN * 2.0)


# ---------------------------------------------------------------------------
# Top band: identity, the delta-v verdict, LAUNCH
# ---------------------------------------------------------------------------
func _draw_top(vs: Vector2) -> void:
	_tracked(Vector2(MARGIN, 36.0), "VEHICLE ASSEMBLY", 16, TEXT, 5.0)
	_tracked(Vector2(MARGIN, 56.0),
			 "%d PARTS   %d STAGES" % [_total_parts(), design.stage_count()],
			 LABEL_SIZE, FAINT, 2.6)

	_draw_delta_v(vs)
	_draw_launch(vs)


## The hero readout, because "will this reach orbit" is the question the whole
## screen exists to answer. The bar is scaled so the orbit requirement is always
## on it: short of orbit the tick sits at the right end, past orbit it slides left
## and the overshoot is the margin.
func _draw_delta_v(vs: Vector2) -> void:
	var cx: float = vs.x * 0.5
	var dv: float = _stats.get("delta_v", 0.0)
	var need: float = VehicleDesign.ORBIT_DELTA_V
	var full: float = maxf(dv, need)

	_tracked_centre(cx, 26.0, "TOTAL DELTA-V", LABEL_SIZE, FAINT, 4.0)

	var big: int = 34
	var num: String = HUD.group_digits(dv)
	var nw: float = _width(num, big)
	var uw: float = _tracked_width("M/S", LABEL_SIZE + 1, 2.0)
	var nx: float = cx - (nw + 9.0 + uw) * 0.5
	_text(Vector2(nx, 58.0), num, big, TEXT)
	_tracked(Vector2(nx + nw + 9.0, 58.0), "M/S", LABEL_SIZE + 1, DIM, 2.0)

	var bw: float = clampf(vs.x * 0.26, 240.0, 440.0)
	var bx: float = cx - bw * 0.5
	_bar(bx, 68.0, bw, 3.0, dv / full, ACCENT if dv >= need else WARN)
	var tick: float = bx + bw * (need / full)
	root.draw_rect(Rect2(tick - 0.5, 64.0, 1.0, 11.0), TEXT, true)

	var cap: String = "ORBIT NEEDS ABOUT %s M/S" % HUD.group_digits(need)
	var col: Color = FAINT
	if dv >= need:
		cap = "%s M/S IN HAND OVER THE %s TO ORBIT" \
			% [HUD.group_digits(dv - need), HUD.group_digits(need)]
		col = ACCENT
	_tracked_centre(cx, 92.0, cap, LABEL_SIZE, col, 2.4)


## LAUNCH is the only control on screen that can be unavailable, so it says why:
## a blocking error is a thing to fix, not a thing to be puzzled by.
func _draw_launch(vs: Vector2) -> void:
	var right: float = vs.x - MARGIN
	var ready: bool = _errors == 0
	var lw: float = _tracked_width("LAUNCH", 20, 4.0)
	var col: Color = ACCENT if ready else GHOST
	_tracked(Vector2(right - lw, 42.0), "LAUNCH", 20, col, 4.0)
	_rule(right - lw, 50.0, lw, col if ready else RULE)

	var sub: String = "ENTER  OR CLICK"
	var scol: Color = FAINT
	if not ready:
		sub = "%d ERROR%s TO CLEAR" % [_errors, "" if _errors == 1 else "S"]
		scol = BAD
	_tracked(Vector2(right - _tracked_width(sub, LABEL_SIZE, 2.4), 66.0), sub,
			 LABEL_SIZE, scol, 2.4)
	_launch_rect = Rect2(right - lw - 12.0, 22.0, lw + 24.0, 54.0)


# ---------------------------------------------------------------------------
# Left column: the parts palette
# ---------------------------------------------------------------------------
func _draw_palette(x: float, w: float, floor_y: float) -> void:
	# The row budget is measured against the block sitting at the very bottom, so
	# it cannot depend on where the block ends up. The block is then pulled up
	# under the list, which is a fixed 22 rows whenever they all fit -- so it has
	# a settled position rather than a gap below it.
	var detail_h: float = _detail_height()
	var list_top: float = TOP + HEAD_GAP
	var avail: float = (floor_y - detail_h) - 16.0 - list_top
	var vis: int = maxi(int(avail / ROW_H), 4)
	var list_end: float = list_top + float(mini(vis, _palette.size())) * ROW_H
	var detail_y: float = minf(list_end + 22.0, floor_y - detail_h)

	_header(x, TOP, w, "PARTS")
	_tracked(Vector2(x + w - _tracked_width("CLICK TO ADD", LABEL_SIZE, 2.0), TOP),
			 "CLICK TO ADD", LABEL_SIZE, GHOST, 2.0)

	# The visible row count is only known while drawing, so the scroll is clamped
	# here -- the usual immediate-mode compromise.
	_palette_scroll = clampi(_palette_scroll, 0, maxi(_palette.size() - vis, 0))
	if palette_row < _palette_scroll:
		_palette_scroll = palette_row
	elif palette_row >= _palette_scroll + vis:
		_palette_scroll = palette_row - vis + 1

	var y: float = list_top
	var last: int = mini(_palette_scroll + vis, _palette.size())
	for i in range(_palette_scroll, last):
		var row: Dictionary = _palette[i]
		if bool(row["header"]):
			# A tracked category name with the hairline running out of it: a
			# divider that names itself, and no framed group box.
			var cname: String = PartCatalogue.category_name(int(row["cat"])).to_upper()
			var cw: float = _tracked(Vector2(x, y), cname, LABEL_SIZE, FAINT, 2.6)
			_rule(x + cw + 8.0, y - 3.0, maxf(w - cw - 8.0, 0.0))
		else:
			_draw_palette_row(i, x, y, w, PartCatalogue.get_part(String(row["id"])))
		y += ROW_H

	# The detail block shows whatever the pointer is over, and falls back to the
	# keyboard cursor -- so it is never blank and never jumps under the mouse.
	var shown: String = _palette_id(_hover_palette)
	if shown == "":
		shown = _palette_id(palette_row)
	_draw_detail(x, detail_y, w, shown)


func _draw_palette_row(i: int, x: float, y: float, w: float, p: Dictionary) -> void:
	if p.is_empty():
		return
	_palette_rects.append({"row": i, "rect": Rect2(x - 8.0, y - 12.0, w + 16.0, ROW_H)})

	var cursor: bool = i == palette_row and not focus_stack
	var lit: bool = cursor or i == _hover_palette
	if i == palette_row:
		root.draw_rect(Rect2(x - 8.0, y - 11.0, 2.0, 13.0),
					   ACCENT if not focus_stack else GHOST, true)

	var figure: String = _palette_figure(p)
	var fw: float = _width(figure, 11)
	var pname: String = String(p["name"])
	_text(Vector2(x + 6.0, y), _clip(pname, VALUE_SIZE, w - fw - 16.0), VALUE_SIZE,
		  TEXT if lit else DIM)
	_text_right(x + w, y, figure, 11, DIM if lit else FAINT)


## The one number that decides whether a part is the one you want.
func _palette_figure(p: Dictionary) -> String:
	match int(p["category"]):
		PartCatalogue.Category.ENGINE:
			return "%.0f kN" % (float(p["thrust_vac"]) / 1000.0)
		PartCatalogue.Category.TANK:
			return "%s kg" % HUD.group_digits(float(p["propellant"]))
		PartCatalogue.Category.CAPSULE:
			return "%d crew" % int(p["crew"])
		PartCatalogue.Category.FIN:
			return "%d fins" % int(p["fin_count"])
	return "%s kg" % HUD.group_digits(float(p["dry_mass"]))


## Fixed height, so the block never moves as the selection changes: header, name,
## the catalogue's own description, then six figures in two columns.
func _detail_height() -> float:
	return HEAD_GAP + 18.0 + 3.0 * font.get_height(PROSE_SIZE) + 8.0 + 3.0 * ROW_H


func _draw_detail(x: float, y: float, w: float, id: String) -> void:
	var p: Dictionary = PartCatalogue.get_part(id)
	if p.is_empty():
		return
	_header(x, y, w, PartCatalogue.category_name(int(p["category"])).to_upper())
	y += HEAD_GAP

	_text(Vector2(x, y), _clip(String(p["name"]), VALUE_SIZE + 1, w), VALUE_SIZE + 1, TEXT)
	y += 18.0

	root.draw_multiline_string(font, Vector2(x, y),
							   _fit_prose(String(p["desc"]), w, PROSE_LINES),
							   HORIZONTAL_ALIGNMENT_LEFT, w, PROSE_SIZE, PROSE_LINES, FAINT)
	y += 3.0 * font.get_height(PROSE_SIZE) + 8.0

	# Two columns of pairs: six figures in the height four full-width rows would
	# have cost.
	var rows: Array = _detail_rows(p)
	var half: float = (w - 16.0) * 0.5
	var line: int = 0
	for i in range(rows.size()):
		var pair: Array = rows[i]
		var rx: float = x if i % 2 == 0 else x + w - half
		_row(rx, y + float(line) * ROW_H, half, String(pair[0]), String(pair[1]), DIM, 12)
		if i % 2 == 1:
			line += 1


## Up to six [label, value] figures, chosen per category: the ones that decide a
## part, not every key the schema happens to carry.
func _detail_rows(p: Dictionary) -> Array:
	var out: Array = []
	var dia: String = "%.2f m" % (2.0 * float(p["radius"]))
	var len_s: String = "%.2f m" % float(p["length"])
	var dry: String = "%s kg" % HUD.group_digits(float(p["dry_mass"]))

	match int(p["category"]):
		PartCatalogue.Category.ENGINE:
			out.append(["THRUST", "%.0f kN" % (float(p["thrust_vac"]) / 1000.0)])
			out.append(["ISP V/SL", "%.0f / %.0f s" % [float(p["isp_vac"]), float(p["isp_sl"])]])
			out.append(["GIMBAL", "%.0f deg" % float(p["gimbal_deg"])])
			out.append(["MASS", dry])
			out.append(["HANGS", len_s])
			out.append(["DIA", dia])
		PartCatalogue.Category.TANK:
			out.append(["PROPELLANT", "%s kg" % HUD.group_digits(float(p["propellant"]))])
			out.append(["DRY MASS", dry])
			out.append(["WET MASS", "%s kg"
						% HUD.group_digits(float(p["propellant"]) + float(p["dry_mass"]))])
			out.append(["LENGTH", len_s])
			out.append(["DIA", dia])
			out.append(["SAS", "%s N.m" % HUD.group_digits(float(p["sas_torque"]))])
		PartCatalogue.Category.CAPSULE:
			out.append(["MASS", dry])
			out.append(["CREW", "%d" % int(p["crew"])])
			out.append(["LENGTH", len_s])
			out.append(["DIA", dia])
			out.append(["SAS", "%s N.m" % HUD.group_digits(float(p["sas_torque"]))])
			out.append(["NOSE CN", "%.1f" % float(p["nose_cn"])])
		PartCatalogue.Category.FIN:
			out.append(["FINS", "%d" % int(p["fin_count"])])
			out.append(["AREA", "%.2f m2" % float(p["fin_area"])])
			out.append(["MASS", dry])
			out.append(["ROOT CHORD", len_s])
			out.append(["LIFT SLOPE", "%.1f /rad" % float(p["fin_lift_slope"])])
			out.append(["CP", "%.2f m" % float(p["cp_offset"])])
		_:
			out.append(["MASS", dry])
			out.append(["LENGTH", len_s])
			out.append(["DIA", dia])
			out.append(["SAS", "%s N.m" % HUD.group_digits(float(p["sas_torque"]))])
	return out


# ---------------------------------------------------------------------------
# Right column: the stack, then performance, then the validator
# ---------------------------------------------------------------------------
func _draw_right(vs: Vector2, x: float, w: float, floor_y: float) -> void:
	var shown: Array = _shown_problems(vs, w)
	var checks_h: float = _checks_height(shown)
	var checks_y: float = floor_y - checks_h
	var perf_h: float = _perf_height()
	var perf_y: float = checks_y - 18.0 - perf_h
	var list_top: float = TOP + HEAD_GAP
	var avail: float = perf_y - 16.0 - list_top

	_draw_stack(x, w, list_top, avail)
	_draw_performance(x, perf_y, w)
	_draw_checks(x, checks_y, w, shown)


func _draw_stack(x: float, w: float, list_top: float, avail: float) -> void:
	_header(x, TOP, w, "STACK")
	if _stack_rows.is_empty():
		_stack_hint(x, w, "NOSE AT THE TOP")
		_text(Vector2(x + 6.0, list_top), "no parts yet", VALUE_SIZE, FAINT)
		return

	# The list follows the cursor rather than the mouse, so it can scroll a stage
	# header off the top. When it has, the panel says which stage the rows up
	# there belong to -- otherwise the topmost rows would be unattributed.
	var vis: int = maxi(int(avail / ROW_H), 4)
	var cur: int = _cursor_row()
	_stack_scroll = clampi(_stack_scroll, 0, maxi(_stack_rows.size() - vis, 0))
	if cur < _stack_scroll:
		_stack_scroll = cur
	elif cur >= _stack_scroll + vis:
		_stack_scroll = cur - vis + 1

	var hint: String = "NOSE AT THE TOP"
	if _stack_scroll > 0:
		var first: Dictionary = _stack_rows[_stack_scroll]
		if int(first["index"]) >= 0:
			hint = "S%d CONTINUES ABOVE" % (int(first["stage"]) + 1)
	_stack_hint(x, w, hint)

	var y: float = list_top
	var last: int = mini(_stack_scroll + vis, _stack_rows.size())
	for r in range(_stack_scroll, last):
		var row: Dictionary = _stack_rows[r]
		var st: int = int(row["stage"])
		var ix: int = int(row["index"])
		var selected: bool = st == sel_stage and ix == sel_index
		_stack_rects.append({"row": r, "stage": st, "index": ix,
							 "rect": Rect2(x - 8.0, y - 12.0, w + 16.0, ROW_H)})
		if selected:
			root.draw_rect(Rect2(x - 8.0, y - 11.0, 2.0, 13.0),
						   ACCENT if focus_stack else DIM, true)
		if ix < 0:
			_draw_stage_row(r, st, x, y, w)
		else:
			_draw_part_row(r, st, ix, x, y, w, selected)
		y += ROW_H

	var below: int = _stack_rows.size() - last
	if below > 0:
		var more: String = "%d MORE BELOW" % below
		_tracked(Vector2(x + w - _tracked_width(more, LABEL_SIZE, 2.0), y + 2.0),
				 more, LABEL_SIZE, GHOST, 2.0)


func _stack_hint(x: float, w: float, text: String) -> void:
	_tracked(Vector2(x + w - _tracked_width(text, LABEL_SIZE, 2.0), TOP), text,
			 LABEL_SIZE, GHOST, 2.0)


## A stage's own row: the target for an add, the handle for a split or a merge,
## and the place its delta-v is reported.
func _draw_stage_row(r: int, st: int, x: float, y: float, w: float) -> void:
	if r > _stack_scroll:
		_rule(x, y - 14.0, w)                      ## the seam between two stages
	var label: String = "S%d  %s" % [st + 1, design.stage_name(st).to_upper()]
	_tracked(Vector2(x, y), label, LABEL_SIZE, ACCENT if st == sel_stage else DIM, 2.4)
	var dv: String = "--"
	if _stats.has("stages"):
		var stages: Array = _stats["stages"]
		if st < stages.size():
			var ss: Dictionary = stages[st]
			dv = "%s m/s" % HUD.group_digits(float(ss["delta_v"]))
	_text_right(x + w, y, dv, 11, FAINT)


func _draw_part_row(r: int, st: int, ix: int, x: float, y: float, w: float,
					selected: bool) -> void:
	var p: Dictionary = design.part_at(st, ix)
	if p.is_empty():
		return
	var lit: bool = selected or r == _hover_stack
	_tracked(Vector2(x + 8.0, y), _cat_tag(int(p["category"])), LABEL_SIZE, FAINT, 1.2)

	# The station is the part's own lowest point on the body datum -- for an
	# engine that is the nozzle exit -- which is what ties this list to the 3D.
	var station: String = "--"
	var key := Vector2i(st, ix)
	if _stations.has(key):
		var item: Dictionary = _stations[key]
		station = "%.1f m" % float(item["y_bottom"])
	var sw: float = _width(station, 11)

	var nx: float = x + 8.0 + TAG_W
	_text(Vector2(nx, y), _clip(String(p["name"]), VALUE_SIZE, x + w - sw - 10.0 - nx),
		  VALUE_SIZE, TEXT if lit else DIM)
	_text_right(x + w, y, station, 11, FAINT)


func _perf_height() -> float:
	var n: int = maxi(int(_stats.get("stage_count", 1)), 1)
	return HEAD_GAP + 6.0 * ROW_H + 8.0 + float(n) * 2.0 * ROW_H


func _draw_performance(x: float, y: float, w: float) -> void:
	_header(x, y, w, "PERFORMANCE")
	y += HEAD_GAP

	var mass: float = _stats.get("mass", 0.0)
	var prop: float = _stats.get("propellant", 0.0)
	var twr: float = _stats.get("twr_liftoff", 0.0)
	var burn: float = _stats.get("burn_time", 0.0)

	_row(x, y, w, "MASS ON PAD", "%s kg" % HUD.group_digits(mass), TEXT); y += ROW_H
	_row(x, y, w, "PROPELLANT", "%s kg" % HUD.group_digits(prop)); y += ROW_H
	# Lift-off TWR is the other thing that can ground a vehicle outright, so it
	# earns colour: red cannot leave the pad, amber will crawl or waste delta-v.
	var tcol: Color = DIM
	if twr < 1.0:
		tcol = BAD
	elif twr < 1.2 or twr > 2.5:
		tcol = WARN
	_row(x, y, w, "LIFT-OFF TWR", "%.2f" % twr, tcol, VALUE_SIZE); y += ROW_H
	_row(x, y, w, "TOTAL BURN", "%.0f s" % burn); y += ROW_H
	_row(x, y, w, "LENGTH", "%.2f m" % float(_stats.get("length", 0.0))); y += ROW_H
	_row(x, y, w, "MAX DIA", "%.2f m" % (2.0 * float(_stats.get("max_radius", 0.0))))
	y += ROW_H + 8.0

	if not _stats.has("stages"):
		return
	var stages: Array = _stats["stages"]
	for i in range(stages.size()):
		var ss: Dictionary = stages[i]
		var live: bool = i == sel_stage
		_tracked(Vector2(x, y), "S%d  %s" % [i + 1, String(ss["name"]).to_upper()],
				 LABEL_SIZE, DIM if live else FAINT, 2.0)
		_text_right(x + w, y, "%s m/s" % HUD.group_digits(float(ss["delta_v"])), 12,
					TEXT if live else DIM)
		y += ROW_H
		# Second line: how that delta-v is delivered. Static margin lives here
		# too, because it is the number the stability error is really about.
		var px: float = x + 8.0
		px += _pair(Vector2(px, y), "TWR", "%.2f" % float(ss["twr"]), FAINT, 11) + 12.0
		px += _pair(Vector2(px, y), "BURN", "%.0f s" % float(ss["burn_time"]),
					FAINT, 11) + 12.0
		var margin: float = float(ss["static_margin"])
		_pair(Vector2(px, y), "MARGIN", "%.2f cal" % margin,
			  FAINT if margin > 0.0 else BAD, 11)
		y += ROW_H


## Errors first, then warnings, capped to what the column can hold -- a short
## canvas shows two, a tall one three, and the rest are counted underneath. Each
## entry arrives already wrapped and measured, so the block's height and the text
## drawn into it cannot disagree.
func _shown_problems(vs: Vector2, w: float) -> Array:
	var order: Array = []
	for p in _problems:
		var prob: Dictionary = p
		if int(prob["severity"]) == VehicleDesign.Severity.ERROR:
			order.append(prob)
	for p2 in _problems:
		var prob2: Dictionary = p2
		if int(prob2["severity"]) != VehicleDesign.Severity.ERROR:
			order.append(prob2)

	var cap: int = 3 if vs.y >= 820.0 else 2
	var prose_w: float = w - 12.0
	var out: Array = []
	for i in range(mini(cap, order.size())):
		var prob3: Dictionary = order[i]
		var text: String = _fit_prose(VehicleDesign.format_problem(prob3), prose_w,
									  PROSE_LINES)
		out.append({
			"error": int(prob3["severity"]) == VehicleDesign.Severity.ERROR,
			"text": text,
			"h": float(_prose_lines(text, prose_w)) * font.get_height(PROSE_SIZE),
		})
	return out


func _checks_height(shown: Array) -> float:
	var h: float = HEAD_GAP
	if shown.is_empty():
		return h + ROW_H
	for e in shown:
		h += float((e as Dictionary)["h"]) + 7.0
	return h


## Blocking errors in red with a solid leading bar; warnings in the faint grey
## everything else recedes to. No boxes: severity is carried by colour and weight,
## the way it is in the flight HUD's banner.
func _draw_checks(x: float, y: float, w: float, shown: Array) -> void:
	_header(x, y, w, "CHECKS")
	var summary: String = "ALL CLEAR"
	var scol: Color = ACCENT
	if _errors > 0 or _warnings > 0:
		summary = "%d ERR   %d WARN" % [_errors, _warnings]
		scol = BAD if _errors > 0 else WARN
	_tracked(Vector2(x + w - _tracked_width(summary, LABEL_SIZE, 2.0), y), summary,
			 LABEL_SIZE, scol, 2.0)
	y += HEAD_GAP

	if shown.is_empty():
		_text(Vector2(x, y), "ready to fly", VALUE_SIZE, ACCENT)
		return

	for e in shown:
		var entry: Dictionary = e
		var err: bool = bool(entry["error"])
		var col: Color = BAD if err else FAINT
		var h: float = float(entry["h"])
		root.draw_rect(Rect2(x, y - 10.0, 2.0, h), col if err else RULE, true)
		root.draw_multiline_string(font, Vector2(x + 10.0, y), String(entry["text"]),
								   HORIZONTAL_ALIGNMENT_LEFT, w - 12.0, PROSE_SIZE,
								   PROSE_LINES, col)
		y += h + 7.0

	var hidden: int = _problems.size() - shown.size()
	if hidden > 0:
		_tracked(Vector2(x + 10.0, y), "+%d MORE" % hidden, LABEL_SIZE, GHOST, 2.0)


# ---------------------------------------------------------------------------
# Bottom band: where an add will land, and the bindings
# ---------------------------------------------------------------------------
## One line, two jobs. With no message live it says where the next part will go,
## which is the one thing a click-to-add palette cannot show by itself.
func _draw_hint(vs: Vector2, y: float) -> void:
	var text: String = message
	var col: Color = message_color
	if text == "":
		text = _target_hint()
		col = FAINT
	_tracked_centre(vs.x * 0.5, y, text, 11, col, 2.2)


func _target_hint() -> String:
	if design == null:
		return ""
	var stage: String = design.stage_name(sel_stage).to_upper()
	if sel_index < 0:
		return "NEXT PART GOES AT THE BASE OF S%d %s" % [sel_stage + 1, stage]
	return "NEXT PART GOES INTO S%d %s, ABOVE %s" \
		% [sel_stage + 1, stage, _placed_name(sel_stage, sel_index).to_upper()]


## Drops trailing bindings rather than overflowing a narrow window; the ones that
## matter most are first in the list.
func _draw_key_line(cx: float, y: float, entries: Array, avail: float) -> void:
	var gap: float = 20.0
	var n: int = entries.size()
	var total: float = 0.0
	while n > 0:
		total = gap * float(n - 1)
		for i in range(n):
			var e: Array = entries[i]
			total += _key_width(String(e[0]), String(e[1]))
		if total <= avail:
			break
		n -= 1
	var x: float = cx - total * 0.5
	for i in range(n):
		var e2: Array = entries[i]
		x += _key(Vector2(x, y), String(e2[0]), String(e2[1])) + gap


func _key(pos: Vector2, key: String, label: String) -> float:
	var kw: float = _tracked(pos, key, LABEL_SIZE, DIM, 1.8)
	_tracked(Vector2(pos.x + kw + 7.0, pos.y), label, LABEL_SIZE, GHOST, 1.8)
	return kw + 7.0 + _tracked_width(label, LABEL_SIZE, 1.8)


func _key_width(key: String, label: String) -> float:
	return _tracked_width(key, LABEL_SIZE, 1.8) + 7.0 + _tracked_width(label, LABEL_SIZE, 1.8)


# ---------------------------------------------------------------------------
# Input
# ---------------------------------------------------------------------------
func _input(e: InputEvent) -> void:
	if not visible or design == null or root == null:
		return
	if e is InputEventMouseButton:
		_mouse_button(e)
	elif e is InputEventMouseMotion:
		_mouse_motion(e)
	elif e is InputEventKey and e.is_pressed() and not e.is_echo():
		_key_pressed(e)


func _consume() -> void:
	var vp: Viewport = get_viewport()
	if vp != null:
		vp.set_input_as_handled()


## Left-click adds from the palette and selects in the stack; right-click on a
## stack row removes it. Clicking to add is the most discoverable verb there is,
## and one keystroke undoes it.
func _mouse_button(mb: InputEventMouseButton) -> void:
	# Releases fall through untouched: AssemblyView's drag has to see the button
	# come up even if the pointer ended over a panel.
	if not mb.pressed:
		return
	var p: Vector2 = mb.position

	if mb.button_index == MOUSE_BUTTON_LEFT:
		if _launch_rect.has_point(p):
			request_launch()
			_consume()
			return
		var row: int = _palette_hit(p)
		if row >= 0:
			palette_row = row
			focus_stack = false
			add_part(_palette_id(row))
			_consume()
			return
		var hit: Dictionary = _stack_hit(p)
		if not hit.is_empty():
			focus_stack = true
			select_stack(int(hit["stage"]), int(hit["index"]))
			_consume()
	elif mb.button_index == MOUSE_BUTTON_RIGHT:
		var hit2: Dictionary = _stack_hit(p)
		if not hit2.is_empty():
			focus_stack = true
			select_stack(int(hit2["stage"]), int(hit2["index"]))
			remove_selected()
			_consume()


## Hover only, and never consumed -- the camera drag needs every motion event.
## Redrawn only when the hovered row actually changes.
func _mouse_motion(mm: InputEventMouseMotion) -> void:
	var p: Vector2 = mm.position
	var pal: int = _palette_hit(p)
	var hit: Dictionary = _stack_hit(p)
	var stk: int = -1 if hit.is_empty() else int(hit["row"])
	if pal != _hover_palette or stk != _hover_stack:
		_hover_palette = pal
		_hover_stack = stk
		_redraw()


func _palette_hit(p: Vector2) -> int:
	for r in _palette_rects:
		var entry: Dictionary = r
		var rect: Rect2 = entry["rect"]
		if rect.has_point(p):
			return int(entry["row"])
	return -1


func _stack_hit(p: Vector2) -> Dictionary:
	for r in _stack_rects:
		var entry: Dictionary = r
		var rect: Rect2 = entry["rect"]
		if rect.has_point(p):
			return entry
	return {}


## Raw keycodes throughout, deliberately: the project's flight actions own W, A,
## S, D, R and SPACE, and matching on actions here would either fight them or
## pick up their bindings by accident.
func _key_pressed(k: InputEventKey) -> void:
	var used: bool = true
	var armed: bool = _clear_armed
	_clear_armed = false

	match k.keycode:
		KEY_UP:
			_move_cursor(-1)
		KEY_DOWN:
			_move_cursor(1)
		KEY_LEFT:
			_set_focus(false)
		KEY_RIGHT:
			_set_focus(true)
		KEY_TAB:
			_set_focus(not focus_stack)
		KEY_HOME:
			_jump_cursor(true)
		KEY_END:
			_jump_cursor(false)
		KEY_SPACE:
			add_selected_part()
		KEY_X, KEY_DELETE, KEY_BACKSPACE:
			remove_selected()
		KEY_S:
			split_stage()
		KEY_M:
			merge_stage_up()
		KEY_N:
			new_stage()
		KEY_C:
			# Two presses to wipe a vehicle. There is no undo behind this.
			if armed:
				clear_design()
			else:
				_clear_armed = true
				_note("PRESS C AGAIN TO CLEAR THE WHOLE DESIGN", WARN)
		KEY_R:
			reset_requested.emit()
			_note("RESET REQUESTED", TEXT)
		KEY_F:
			if view != null:
				view.frame_vehicle()
			_note("CAMERA FRAMED ON THE VEHICLE", TEXT)
		KEY_ENTER, KEY_KP_ENTER:
			request_launch()
		_:
			used = false

	if used:
		_consume()


func _set_focus(stack: bool) -> void:
	focus_stack = stack
	_redraw()


## One row up or down in whichever pane has the keyboard. In the stack that means
## one step up or down the VEHICLE, since the rows are drawn nose first.
func _move_cursor(d: int) -> void:
	if focus_stack:
		if _stack_rows.is_empty():
			return
		var r: int = clampi(_cursor_row() + d, 0, _stack_rows.size() - 1)
		var row: Dictionary = _stack_rows[r]
		select_stack(int(row["stage"]), int(row["index"]))
		return

	# The palette's category headers are skipped over rather than landed on.
	var i: int = palette_row + d
	while i >= 0 and i < _palette.size() and bool((_palette[i] as Dictionary)["header"]):
		i += d
	if i < 0 or i >= _palette.size():
		return
	palette_row = i
	_redraw()


func _jump_cursor(top: bool) -> void:
	if focus_stack:
		if _stack_rows.is_empty():
			return
		var r: int = 0 if top else _stack_rows.size() - 1
		var row: Dictionary = _stack_rows[r]
		select_stack(int(row["stage"]), int(row["index"]))
		return
	if top:
		palette_row = _first_part_row()
	else:
		palette_row = maxi(_palette.size() - 1, 0)
	_redraw()
