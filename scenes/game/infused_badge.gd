extends "res://scenes/game/status_gem_badge.gd"
# "INFUSED" badge (phone layout, Season 8): the character is Infused. Shown while they are. It
# looks like the Infusion banner (banner_skin.gd): Infusion teal, a lighter top half, bubbles rising
# and swaying, the thick white rim and outlined lettering of the other badges.

var _bubbles : Array = []

func _setup() -> void:
	if text == "":
		text = "INFUSED"
	outline_color = Color(0.0, 0.12, 0.12)
	var rng := RandomNumberGenerator.new()
	rng.seed = 8808
	for i in range(9):
		_bubbles.append({"x": rng.randf(), "sp": rng.randf_range(0.25, 0.55), "ph": rng.randf(),
				"r": rng.randf_range(0.05, 0.1), "sway": rng.randf_range(0.02, 0.05)})

func _draw() -> void:
	var w := size.x
	var h := size.y
	if w < 10.0 or h < 10.0:
		return
	var rim := maxf(3.0, h * 0.1)
	draw_colored_polygon(_pill(Rect2(Vector2.ZERO, size)), Color(1, 1, 1))
	var inner := Rect2(Vector2(rim, rim), size - Vector2(rim, rim) * 2.0)
	_draw_fill(inner, _pill(inner))

func _draw_fill(inner : Rect2, poly : PackedVector2Array) -> void:
	draw_colored_polygon(poly, Color(0.03, 0.40, 0.38))
	# A lighter top half.
	var top := PackedVector2Array([inner.position, Vector2(inner.end.x, inner.position.y),
			Vector2(inner.end.x, inner.position.y + inner.size.y * 0.45), Vector2(inner.position.x, inner.position.y + inner.size.y * 0.45)])
	_draw_clipped(top, poly, Color(0.25, 0.85, 0.8, 0.25))
	# Bubbles rising and swaying.
	for b in _bubbles:
		var fy := fposmod(_t * float(b["sp"]) + float(b["ph"]), 1.0)
		var x : float = inner.position.x + inner.size.x * fposmod(float(b["x"]) + float(b["sway"]) * sin(_t * 1.3 + float(b["ph"]) * TAU), 1.0)
		var y : float = inner.end.y - fy * inner.size.y
		var p := Vector2(x, y)
		if Geometry2D.is_point_in_polygon(p, poly):
			draw_circle(p, inner.size.y * float(b["r"]), Color(0.85, 1.0, 1.0, 0.6 * (1.0 - fy)))
	_draw_glint(inner, poly, 4.0, 0.18)
