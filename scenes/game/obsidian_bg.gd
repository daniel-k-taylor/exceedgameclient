extends Control
# Backdrop for the transform box and the transform reference window (phone layout): glassy
# obsidian, black with a deep violet sheen, a few soft conchoidal ripples and a glossy diagonal
# highlight. It is framed like a Season 2 special attack: a dark, cloudy grey metal border, with a
# small two-pronged flair at each corner (the card's three-pronged ornament cut down to two). It
# sits behind the contents and ignores the mouse. (Made by phone_layout.gd.)

var radius : float = 8.0
var border : float = 6.0      # the grey frame's width
var flair : float = 18.0      # the corner ornaments' size
var _clouds : Array = []
var _ripples : Array = []

const GLASS_DEEP := Color(0.035, 0.03, 0.05)
const GLASS_SHEEN := Color(0.20, 0.14, 0.30)
const FRAME_DARK := Color(0.16, 0.16, 0.18)
const FRAME_LIGHT := Color(0.40, 0.40, 0.43)
const FRAME_EDGE := Color(0.06, 0.06, 0.07)

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var rng := RandomNumberGenerator.new()
	rng.seed = 2207
	# Cloudy patches along the frame (where along the outline 0..1, how big, light or dark).
	for i in range(40):
		_clouds.append({"u": rng.randf(), "r": rng.randf_range(0.6, 1.6), "light": rng.randf() < 0.5,
				"a": rng.randf_range(0.18, 0.4)})
	# Conchoidal ripples in the glass: arcs around a few centres.
	for i in range(4):
		_ripples.append({"c": Vector2(rng.randf_range(0.1, 0.9), rng.randf_range(0.2, 0.9)),
				"r": rng.randf_range(0.25, 0.55), "a0": rng.randf_range(0.0, TAU), "span": rng.randf_range(0.8, 1.6)})
	resized.connect(queue_redraw)

func _rrect(rect : Rect2, r : float) -> PackedVector2Array:
	r = minf(r, minf(rect.size.x, rect.size.y) / 2.0)
	var pts := PackedVector2Array()
	var corners := [rect.position + Vector2(rect.size.x - r, r), rect.position + Vector2(rect.size.x - r, rect.size.y - r),
			rect.position + Vector2(r, rect.size.y - r), rect.position + Vector2(r, r)]
	for c in range(4):
		var a0 := -PI / 2.0 + c * PI / 2.0
		for k in range(7):
			var a := a0 + (PI / 2.0) * k / 6.0
			pts.append(corners[c] + Vector2(cos(a), sin(a)) * r)
	return pts

# A point `u` (0..1) of the way round a rectangle's edge, clockwise from the top-left.
func _edge_point(rect : Rect2, u : float) -> Vector2:
	var per := 2.0 * (rect.size.x + rect.size.y)
	var d := fposmod(u, 1.0) * per
	if d < rect.size.x:
		return rect.position + Vector2(d, 0.0)
	d -= rect.size.x
	if d < rect.size.y:
		return rect.position + Vector2(rect.size.x, d)
	d -= rect.size.y
	if d < rect.size.x:
		return rect.position + Vector2(rect.size.x - d, rect.size.y)
	d -= rect.size.x
	return rect.position + Vector2(0.0, rect.size.y - d)

func _draw() -> void:
	var w := size.x
	var h := size.y
	if w < 12.0 or h < 12.0:
		return
	var outer := Rect2(Vector2.ZERO, size)
	var inner := outer.grow(-border)
	# The frame: dark grey metal, clouded.
	draw_colored_polygon(_rrect(outer, radius), FRAME_EDGE)
	draw_colored_polygon(_rrect(outer.grow(-1.0), radius - 1.0), FRAME_DARK)
	var band := outer.grow(-border / 2.0)
	for c in _clouds:
		var p := _edge_point(band, c["u"])
		var col : Color = FRAME_LIGHT if c["light"] else FRAME_EDGE
		col.a = c["a"]
		draw_circle(p, border * float(c["r"]) * 0.6, col)
	# The glass: black with a violet depth toward the middle.
	var glass := _rrect(inner, maxf(2.0, radius - border * 0.6))
	draw_colored_polygon(glass, GLASS_DEEP)
	var cen := inner.get_center()
	for i in range(6):
		var u := float(i + 1) / 6.0
		var ell := PackedVector2Array()
		for k in range(32):
			var a := TAU * k / 32.0
			ell.append(cen + Vector2(cos(a) * inner.size.x * 0.55 * (1.0 - u * 0.7), sin(a) * inner.size.y * 0.6 * (1.0 - u * 0.7)))
		var clip := Geometry2D.intersect_polygons(ell, glass)
		for poly in clip:
			draw_colored_polygon(poly, Color(GLASS_SHEEN.r, GLASS_SHEEN.g, GLASS_SHEEN.b, 0.07))
	# Conchoidal ripples: faint light arcs, as on knapped obsidian.
	for r in _ripples:
		var c2 : Vector2 = inner.position + Vector2(r["c"].x * inner.size.x, r["c"].y * inner.size.y)
		for k in range(3):
			var rad : float = (float(r["r"]) - k * 0.07) * minf(inner.size.x, inner.size.y * 2.0)
			if rad <= 2.0:
				continue
			var pts := PackedVector2Array()
			for s in range(14):
				var a : float = r["a0"] + r["span"] * s / 13.0
				var p := c2 + Vector2(cos(a), sin(a) * 0.55) * rad
				if Geometry2D.is_point_in_polygon(p, glass):
					pts.append(p)
				elif pts.size() > 1:
					draw_polyline(pts, Color(0.6, 0.55, 0.75, 0.10), 1.0, true)
					pts = PackedVector2Array()
				else:
					pts = PackedVector2Array()
			if pts.size() > 1:
				draw_polyline(pts, Color(0.6, 0.55, 0.75, 0.10), 1.0, true)
	# The glassy highlight: a soft diagonal streak across the top, and a thin bright edge.
	var streak := PackedVector2Array([inner.position + Vector2(inner.size.x * 0.08, 0.0),
			inner.position + Vector2(inner.size.x * 0.42, 0.0),
			inner.position + Vector2(inner.size.x * 0.30, inner.size.y * 0.55),
			inner.position + Vector2(inner.size.x * -0.04, inner.size.y * 0.55)])
	for poly in Geometry2D.intersect_polygons(streak, glass):
		draw_colored_polygon(poly, Color(1, 1, 1, 0.07))
	var top_edge := PackedVector2Array()
	for i in range(glass.size()):
		if glass[i].y <= inner.position.y + radius * 0.6:
			top_edge.append(glass[i])
	if top_edge.size() > 1:
		draw_polyline(top_edge, Color(1, 1, 1, 0.22), 1.0, true)
	draw_polyline(glass + PackedVector2Array([glass[0]]), Color(0, 0, 0, 0.8), 1.5, true)
	# The corner flairs: two prongs from each corner, along its two edges, with a little knob.
	for corner in range(4):
		var cx := 0.0 if corner in [0, 3] else w
		var cy := 0.0 if corner in [0, 1] else h
		var sx := 1.0 if cx == 0.0 else -1.0
		var sy := 1.0 if cy == 0.0 else -1.0
		_draw_flair(Vector2(cx, cy), sx, sy)

# One corner's ornament: a knob near the corner and two tapering prongs running out along the
# edges (the S2 card's three-pronged flourish without its middle prong).
func _draw_flair(corner : Vector2, sx : float, sy : float) -> void:
	var f := flair
	var base := corner + Vector2(sx, sy) * border * 0.55
	var t := maxf(2.5, f * 0.16) # prong thickness at the root
	for axis in range(2):
		var along := Vector2(sx, 0.0) if axis == 0 else Vector2(0.0, sy)
		var across := Vector2(0.0, sy) if axis == 0 else Vector2(sx, 0.0)
		var p0 := base + across * (-t * 0.5)
		var p1 := base + across * (t * 0.5)
		var tip := base + along * f + across * (t * 0.15)
		var mid := base + along * (f * 0.55) + across * (t * 0.9)
		var prong := PackedVector2Array([p0, tip, mid, p1])
		draw_colored_polygon(prong, FRAME_LIGHT)
		draw_polyline(PackedVector2Array([p0, tip, mid, p1, p0]), FRAME_EDGE, 1.2, true)
	draw_circle(base, t * 0.9, FRAME_LIGHT)
	draw_arc(base, t * 0.9, 0.0, TAU, 16, FRAME_EDGE, 1.2, true)
	draw_circle(base + Vector2(-0.3 * sx, -0.3 * sy) * t * 0.3, t * 0.35, Color(0.75, 0.75, 0.8, 0.8))
