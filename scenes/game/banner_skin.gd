extends Control
# The face of a banner (phone layout) when it carries a strike's or an action's extra, drawn
# like that extra's badge: "critical" ablaze like the CRITICAL badge, "ua" in the UA badge's
# drifting rainbow, "infusion" in Infusion teal with rising bubbles. White rim, as the badges
# have. As a "pill" it is a small UA badge (the UA symbol in a banner). Fills its control; it
# ignores the mouse.

const Fire = preload("res://scenes/game/critical_fire.gd")

var kind : String = "critical"
var pill : bool = false
var _t : float = 0.0

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_t = randf() * 3.0

func _process(delta : float) -> void:
	_t += delta
	queue_redraw()

func _rounded(rect : Rect2, r : float) -> PackedVector2Array:
	r = clampf(r, 0.0, minf(rect.size.x, rect.size.y) / 2.0)
	var pts := PackedVector2Array()
	if r <= 0.5:
		return PackedVector2Array([rect.position, Vector2(rect.end.x, rect.position.y), rect.end, Vector2(rect.position.x, rect.end.y)])
	var corners := [rect.position + Vector2(rect.size.x - r, r), rect.position + Vector2(rect.size.x - r, rect.size.y - r),
			rect.position + Vector2(r, rect.size.y - r), rect.position + Vector2(r, r)]
	for c in range(4):
		var a0 := -PI / 2.0 + c * PI / 2.0
		for k in range(7):
			var a := a0 + PI / 2.0 * k / 6.0
			pts.append(corners[c] + Vector2(cos(a), sin(a)) * r)
	return pts

func _clipped(poly : PackedVector2Array, clip : PackedVector2Array, col : Color) -> void:
	for p in Geometry2D.intersect_polygons(poly, clip):
		if p.size() >= 3:
			draw_colored_polygon(p, col)

func _draw() -> void:
	if size.x < 8.0 or size.y < 8.0:
		return
	# (a full-width banner is a band with square ends; a smaller one a rounded box)
	var radius := size.y / 2.0 if pill else (0.0 if size.x > 600.0 else 16.0)
	var rim := maxf(2.0, size.y * (0.1 if pill else 0.035))
	draw_colored_polygon(_rounded(Rect2(Vector2.ZERO, size), radius), Color(1, 1, 1))
	var inner := Rect2(Vector2(rim, rim), size - Vector2(rim, rim) * 2.0)
	var poly := _rounded(inner, radius - rim)
	match kind:
		"critical":
			draw_colored_polygon(poly, Color(0.12, 0.0, 0.0))
			Fire.draw_fire(self, inner, poly, _t, 0.85)
			draw_colored_polygon(poly, Color(0.1, 0.0, 0.0, 0.3)) # (so the letters stay readable)
		"ua":
			_draw_rainbow(inner, poly)
		_:
			_draw_infusion(inner, poly)

func _draw_rainbow(inner : Rect2, poly : PackedVector2Array) -> void:
	var h := inner.size.y
	var bw := maxf(h * 0.9, inner.size.x / (5.0 if pill else 9.0))
	var bands := int(ceil(inner.size.x / bw)) + 4
	var shift := fposmod(_t * bw * 0.35, bw * 7.0)
	for i in range(-3, bands + 3):
		var x0 := inner.position.x + i * bw - shift
		var band := PackedVector2Array([Vector2(x0, inner.position.y), Vector2(x0 + bw + 1.0, inner.position.y),
				Vector2(x0 + bw + 1.0 - h * 0.5, inner.end.y), Vector2(x0 - h * 0.5, inner.end.y)])
		_clipped(band, poly, Color.from_hsv(fposmod(float(i) / 7.0, 1.0), 0.62, 0.92))
	# A soft darker middle, so the white letters stand out.
	var c := inner.get_center()
	var ell := PackedVector2Array()
	for k in range(28):
		var a := TAU * k / 28.0
		ell.append(c + Vector2(cos(a) * inner.size.x * 0.36, sin(a) * h * 0.42))
	_clipped(ell, poly, Color(0.12, 0.05, 0.22, 0.4))

func _draw_infusion(inner : Rect2, poly : PackedVector2Array) -> void:
	draw_colored_polygon(poly, Color(0.03, 0.40, 0.38))
	# A lighter top half.
	var top := Rect2(inner.position, Vector2(inner.size.x, inner.size.y * 0.45))
	_clipped(_rounded(top, 0.0), poly, Color(0.25, 0.85, 0.8, 0.25))
	# Bubbles rising and swaying.
	var n := 7 if pill else 18
	for i in range(n):
		var sp := 0.25 + fposmod(i * 0.37, 0.3)
		var fy := fposmod(_t * sp + i * 0.61, 1.0)
		var x := inner.position.x + inner.size.x * fposmod(i * 0.173 + 0.05 * sin(_t * 1.3 + i), 1.0)
		var y := inner.end.y - fy * inner.size.y
		var br := inner.size.y * (0.04 + 0.03 * fposmod(i * 0.53, 1.0))
		var p := Vector2(x, y)
		if Geometry2D.is_point_in_polygon(p, poly):
			draw_circle(p, br, Color(0.85, 1.0, 1.0, 0.55 * (1.0 - fy)))
