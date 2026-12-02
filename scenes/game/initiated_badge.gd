extends "res://scenes/game/status_gem_badge.gd"
# "INITIATED" badge (phone layout): on the player who started the strike, from the moment the
# strike begins until it ends. Same white-and-black rim, pop-in and fade-out as the other strike
# badges; inside, a hot red-to-gold charge with speed streaks rushing toward the opponent
# (`dir`: 1 = to the right, for your side; -1 = to the left, for theirs) and a glint now and then.

var dir : int = 1
var _streaks : Array = [] # {v, len, sp, off, w}: streaks (in units of the inside), rushing along

func _setup() -> void:
	if text == "":
		text = "INITIATED"
	font_color = Color(1, 0.97, 0.88)
	outline_color = Color(0.35, 0.04, 0.0)
	var rng := RandomNumberGenerator.new()
	rng.seed = 1717
	for i in range(14):
		_streaks.append({"v": rng.randf_range(0.12, 0.88), "len": rng.randf_range(0.18, 0.45),
				"sp": rng.randf_range(0.55, 1.1), "off": rng.randf(), "w": rng.randf_range(0.05, 0.11)})

func _draw_fill(inner : Rect2, poly : PackedVector2Array) -> void:
	var h := inner.size.y
	var w := inner.size.x
	# Deep red at the back, burning to gold at the front (the side facing the opponent).
	var cols := PackedColorArray()
	for p in poly:
		var u := clampf((p.x - inner.position.x) / w, 0.0, 1.0)
		if dir < 0:
			u = 1.0 - u
		var v := clampf((p.y - inner.position.y) / h, 0.0, 1.0)
		var c := Color(0.55, 0.05, 0.03).lerp(Color(1.0, 0.62, 0.12), u)
		cols.append(c.darkened(0.25 * v))
	draw_polygon(poly, cols)
	# Speed streaks: thin bright wedges sliding toward the front, fading at their tails.
	for s in _streaks:
		var u := fposmod(float(s["off"]) + _t * float(s["sp"]), 1.0)
		var ln := float(s["len"]) * w
		var x_head := inner.position.x + lerpf(-0.2 * w, 1.2 * w, u)
		if dir < 0:
			x_head = inner.end.x - (x_head - inner.position.x)
		var x_tail := x_head - ln * dir
		var y := inner.position.y + float(s["v"]) * h
		var th := float(s["w"]) * h
		var wedge := PackedVector2Array([Vector2(x_tail, y), Vector2(x_head, y - th / 2.0),
				Vector2(x_head + th * 0.6 * dir, y), Vector2(x_head, y + th / 2.0)])
		var a := 0.5 * sin(u * PI)
		_draw_clipped_safe(wedge, poly, Color(1.0, 0.95, 0.75, a))
	# A glossy top highlight and a glint every few seconds.
	var gloss := _pill(Rect2(inner.position + Vector2(h * 0.35, h * 0.07), Vector2(w - h * 0.7, h * 0.3)), 8)
	draw_colored_polygon(gloss, Color(1, 1, 1, 0.22))
	_draw_glint(inner, poly, 3.2, 0.45)

# Like _draw_clipped, but skips slivers too thin to see (a streak just touching the pill's edge
# clips to a near-flat polygon, which can't be filled and only logs an error).
func _draw_clipped_safe(poly : PackedVector2Array, clip : PackedVector2Array, col : Color) -> void:
	for p in Geometry2D.intersect_polygons(poly, clip):
		if p.size() < 3:
			continue
		var area := 0.0
		for i in range(p.size()):
			var q : Vector2 = p[(i + 1) % p.size()]
			area += p[i].x * q.y - q.x * p[i].y
		if absf(area) * 0.5 < 1.0:
			continue
		if Geometry2D.triangulate_polygon(p).is_empty():
			continue
		draw_colored_polygon(p, col)
