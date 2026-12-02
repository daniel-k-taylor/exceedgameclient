extends Control

# Lightning Rods in an arena space (phone layout). Two of these cover the space:
#  - the background (under the icons): a yellow and white electrified glow;
#  - the overlay (over the icons): an electrified border just inside the space's edge (inside a
#    character icon's border, so both show), small thin bolts arcing inward from it and, now and
#    then, one jumping right across (all kept inside the border), and the number of Lightning
#    Rods, top left, over everything. (The buddy icons' own numbers are drawn over it too.)
# Both always fill the whole space, however many icons share it.
# (Made by phone_layout.gd: _update_lightning_spaces.)

var counts : Array = [0, 0] # Lightning Rods here: [yours, the opponent's]
var colors : Array = [Color.WHITE, Color.WHITE] # each player's colour (the numbers' outlines)
var font_size : int = 24
var overlay : bool = false

const RING_INSET := 9.0 # (a character icon's border sits 3-7 in, 3-11 while exceeded: drawn over it)
const CORE := Color(1.0, 1.0, 0.92)
const GLOW := Color(1.0, 0.84, 0.18)

var _rng := RandomNumberGenerator.new()
var _bolts : Array = []
var _bolt_timer : float = 0.0
var _jump := PackedVector2Array()
var _jump_timer : float = 0.0
var _next_jump : float = 2.0
var _t : float = 0.0

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_rng.randomize()
	_next_jump = _rng.randf_range(1.2, 3.0)

func _process(delta : float) -> void:
	if not visible:
		return
	_t += delta
	if overlay:
		_bolt_timer -= delta
		if _bolt_timer <= 0.0:
			_bolt_timer = _rng.randf_range(0.08, 0.16)
			_make_bolts()
		_jump_timer -= delta
		_next_jump -= delta
		if _next_jump <= 0.0:
			_next_jump = _rng.randf_range(1.5, 3.5)
			_jump_timer = 0.18
			var r := _ring_rect()
			var y1 := r.position.y + r.size.y * _rng.randf_range(0.3, 0.7)
			var y2 := r.position.y + r.size.y * _rng.randf_range(0.3, 0.7)
			var a := Vector2(r.position.x, y1)
			var b := Vector2(r.end.x, y2)
			if _rng.randf() < 0.5: # (either way across)
				a = Vector2(r.end.x, y1)
				b = Vector2(r.position.x, y2)
			_jump = _jagged(a, b, 7, r.size.y * 0.10, r.size.y * _rng.randf_range(-0.15, 0.15))
	queue_redraw()

# The electrified border's rectangle (everything else is kept inside it).
func _ring_rect() -> Rect2:
	return Rect2(Vector2(RING_INSET, RING_INSET), size - Vector2(RING_INSET, RING_INSET) * 2.0)

# Small bolts, each from a point on the border, arcing part of the way in toward the middle.
func _make_bolts() -> void:
	_bolts.clear()
	var r := _ring_rect()
	var c := r.get_center()
	for i in range(_rng.randi_range(3, 4)):
		var side := _rng.randi_range(0, 3)
		var f := _rng.randf_range(0.15, 0.85)
		var start := Vector2.ZERO
		match side:
			0: start = Vector2(r.position.x + r.size.x * f, r.position.y)
			1: start = Vector2(r.end.x, r.position.y + r.size.y * f)
			2: start = Vector2(r.position.x + r.size.x * f, r.end.y)
			_: start = Vector2(r.position.x, r.position.y + r.size.y * f)
		var end := start.lerp(c, _rng.randf_range(0.35, 0.6))
		_bolts.append(_jagged(start, end, 4, r.size.y * 0.05, r.size.y * _rng.randf_range(-0.12, 0.12)))

# A jagged line from a to b: `segs` pieces, each joint knocked sideways by up to `amp`, the whole
# line bowed sideways by `bow` (the arc).
func _jagged(a : Vector2, b : Vector2, segs : int, amp : float, bow : float) -> PackedVector2Array:
	var pts := PackedVector2Array()
	var d := b - a
	var n := Vector2(-d.y, d.x).normalized()
	for i in range(segs + 1):
		var t := float(i) / float(segs)
		var p := a + d * t + n * (sin(t * PI) * bow)
		if i > 0 and i < segs:
			p += n * _rng.randf_range(-amp, amp)
		# (never outside the border)
		var r := _ring_rect().grow(-1.0)
		p = Vector2(clampf(p.x, r.position.x, r.end.x), clampf(p.y, r.position.y, r.end.y))
		pts.append(p)
	return pts

func _draw_bolt(pts : PackedVector2Array, width : float) -> void:
	draw_polyline(pts, Color(GLOW, 0.45), width * 2.6, true)
	draw_polyline(pts, CORE, width, true)

func _draw() -> void:
	var flick := 0.8 + 0.2 * sin(_t * 23.0) * sin(_t * 7.0)
	if not overlay:
		# Electrified background: yellow, brighter and whiter toward the middle, flickering.
		draw_rect(Rect2(Vector2.ZERO, size), Color(GLOW, 0.55 * flick))
		draw_rect(Rect2(size * 0.18, size * 0.64), Color(CORE, 0.28 * flick))
		draw_rect(Rect2(size * 0.32, size * 0.36), Color(CORE, 0.30 * flick))
		return
	# The electrified border, inside a character icon's border, and its bolts (over the icons).
	var r := _ring_rect()
	draw_rect(r, Color(GLOW, 0.4 * flick), false, 5.0)
	draw_rect(r, Color(CORE.lerp(GLOW, 0.35), flick), false, 2.0)
	for pts in _bolts:
		_draw_bolt(pts, 1.2)
	if _jump_timer > 0.0:
		_draw_bolt(_jump, 1.8)
	# How many Lightning Rods, in the top-left quarter: yellow-white, outlined in the player's
	# colour; in a mirror match one number for each player, side by side (yours first).
	var shown : Array = []
	for i in range(2):
		if int(counts[i]) > 0:
			shown.append([int(counts[i]), colors[i]])
	if shown.is_empty():
		return
	var font : Font = ThemeDB.fallback_font
	var q := size / 2.0
	# (two numbers: a little smaller, side by side just inside the border)
	var fs : int = font_size if shown.size() == 1 else int(round(font_size * 0.85))
	var base_y := q.y / 2.0 + (font.get_ascent(fs) - font.get_descent(fs)) / 2.0
	var widths : Array = []
	var total := 0.0
	for e in shown:
		var tw := font.get_string_size(str(e[0]), HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
		widths.append(tw)
		total += tw
	const GAP := 3.0 # (between the two numbers)
	var x := (q.x - total) / 2.0 if shown.size() == 1 else RING_INSET + 3.0
	for i in range(shown.size()):
		var txt := str(shown[i][0])
		var pos := Vector2(x, base_y)
		draw_string_outline(font, pos, txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, 7, shown[i][1])
		draw_string(font, pos, txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, Color(1.0, 0.96, 0.62))
		x += float(widths[i]) + GAP
