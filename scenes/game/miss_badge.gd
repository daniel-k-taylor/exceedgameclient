extends "res://scenes/game/status_gem_badge.gd"
# "MISS" badge (phone layout): a white pill full of soft drifting cloud, for a player whose
# attack misses (out of range, dodged, or an effect saying it won't hit). Same white-and-black
# rim, pop-in and fade-out as the other badges.

var _puffs : Array = [] # {u, v, r, sp}: cloud puffs (in units of the inside), drifting along

func _setup() -> void:
	if text == "":
		text = "MISS"
	font_color = Color(0.3, 0.33, 0.4)
	outline_color = Color(1, 1, 1)
	var rng := RandomNumberGenerator.new()
	rng.seed = 4242
	for i in range(11):
		_puffs.append({"u": rng.randf(), "v": rng.randf_range(0.15, 0.85),
				"r": rng.randf_range(0.28, 0.55), "sp": rng.randf_range(0.03, 0.07)})

func _draw_fill(inner : Rect2, poly : PackedVector2Array) -> void:
	# Pale sky-white, a touch grey at the bottom.
	var cols := PackedColorArray()
	for p in poly:
		var v := clampf((p.y - inner.position.y) / inner.size.y, 0.0, 1.0)
		cols.append(Color(0.98, 0.99, 1.0).lerp(Color(0.8, 0.83, 0.88), v))
	draw_polygon(poly, cols)
	# Soft cloud puffs drifting slowly across (each a few overlapping translucent circles).
	var h := inner.size.y
	for pf in _puffs:
		var x := inner.position.x + fposmod(float(pf["u"]) + _t * float(pf["sp"]), 1.0) * (inner.size.x + h) - h * 0.5
		var c := Vector2(x, inner.position.y + float(pf["v"]) * h)
		var r := float(pf["r"]) * h
		for k in range(3):
			var off := Vector2((k - 1) * r * 0.6, (0.15 if k != 1 else -0.1) * r)
			_draw_clipped(_circle(c + off, r * (0.75 if k != 1 else 0.95)), poly, Color(1, 1, 1, 0.33))
	# A faint grey underside to the cloud bank, and a glossy top highlight.
	_draw_clipped(_circle(Vector2(inner.get_center().x, inner.end.y + h * 0.9), h * 1.25), poly, Color(0.62, 0.66, 0.74, 0.25))
	var gloss := _pill(Rect2(inner.position + Vector2(h * 0.35, h * 0.07), Vector2(inner.size.x - h * 0.7, h * 0.3)), 8)
	draw_colored_polygon(gloss, Color(1, 1, 1, 0.35))

func _circle(c : Vector2, r : float) -> PackedVector2Array:
	var pts := PackedVector2Array()
	for k in range(16):
		var a := TAU * k / 16.0
		pts.append(c + Vector2(cos(a), sin(a)) * r)
	return pts
