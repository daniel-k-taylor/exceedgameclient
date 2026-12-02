extends Control
# Backdrop for the token box and the token reference window (phone layout): a sheet of old
# parchment, warm and a little uneven, its edges browned as if singed, with faint fibres and
# blotches and a thin ink line around it, so dark ink text reads clearly on it. It sits behind the
# contents and ignores the mouse. (Made by phone_layout.gd.)

var radius : float = 10.0
var _blotches : Array = []
var _fibres : Array = []
var _edge : Array = [] # the torn edge: how far in each point of the outline sits (0..1)

const BASE := Color(0.93, 0.86, 0.68)
const LIGHT := Color(0.98, 0.94, 0.80)
const BURN := Color(0.45, 0.27, 0.10)
const INK := Color(0.30, 0.18, 0.07)

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	var rng := RandomNumberGenerator.new()
	rng.seed = 4417
	for i in range(14):
		_blotches.append({"c": Vector2(rng.randf(), rng.randf()), "r": rng.randf_range(0.06, 0.22),
				"a": rng.randf_range(0.04, 0.10), "dark": rng.randf() < 0.6})
	for i in range(26):
		var p := Vector2(rng.randf(), rng.randf())
		_fibres.append([p, p + Vector2(rng.randf_range(-0.12, 0.12), rng.randf_range(-0.05, 0.05)), rng.randf_range(0.05, 0.12)])
	for i in range(64):
		_edge.append(rng.randf())
	resized.connect(queue_redraw)

# The sheet's outline: a rounded rectangle whose edge wavers a little, like torn paper.
func _outline(rect : Rect2, r : float, wobble : float) -> PackedVector2Array:
	r = minf(r, minf(rect.size.x, rect.size.y) / 2.0)
	var pts := PackedVector2Array()
	var corners := [rect.position + Vector2(rect.size.x - r, r), rect.position + Vector2(rect.size.x - r, rect.size.y - r),
			rect.position + Vector2(r, rect.size.y - r), rect.position + Vector2(r, r)]
	var n := 0
	for c in range(4):
		var a0 := -PI / 2.0 + c * PI / 2.0
		for k in range(16):
			var a := a0 + PI / 2.0 * k / 15.0
			var d : float = float(_edge[n % _edge.size()]) * wobble
			n += 1
			pts.append(corners[c] + Vector2(cos(a), sin(a)) * (r - d))
	return pts

func _draw() -> void:
	if size.x < 8.0 or size.y < 8.0:
		return
	var full := Rect2(Vector2.ZERO, size)
	# Singed rim, then the sheet, its colour lightening toward the middle.
	draw_colored_polygon(_outline(full, radius, 1.5), BURN)
	var steps := 7
	for s in range(steps):
		var k := float(s) / float(steps - 1)
		var inset := 2.0 + k * minf(size.x, size.y) * 0.16
		var col := BURN.lerp(BASE, minf(1.0, 0.35 + k * 1.2))
		if s == steps - 1:
			col = BASE
		draw_colored_polygon(_outline(full.grow(-inset), maxf(2.0, radius - inset * 0.5), 1.2), col)
	# A soft lighter patch in the middle.
	var mid := Rect2(size * 0.18, size * 0.64)
	draw_colored_polygon(_outline(mid, minf(mid.size.x, mid.size.y) / 2.0, 0.0), Color(LIGHT, 0.35))
	# Blotches and fibres.
	for b in _blotches:
		var c : Vector2 = b["c"] * size
		var rr : float = float(b["r"]) * minf(size.x, size.y * 2.0)
		var col2 : Color = (BURN if b["dark"] else LIGHT)
		draw_circle(c, rr, Color(col2, float(b["a"])))
		draw_circle(c, rr * 0.6, Color(col2, float(b["a"]) * 0.8))
	for f in _fibres:
		draw_line(f[0] * size, f[1] * size, Color(BURN, float(f[2])), 1.0, true)
	# A thin ink line just inside the edge.
	var ring := _outline(full.grow(-4.0), maxf(2.0, radius - 3.0), 0.8)
	ring.append(ring[0])
	draw_polyline(ring, Color(INK, 0.55), 1.5, true)
