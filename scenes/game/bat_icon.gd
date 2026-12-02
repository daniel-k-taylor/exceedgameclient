extends RefCounted

# Rachel's Ivy Blossom arena icon: bats flying over a full moon (original artwork). Drawn here when first needed
# (no image file), at three times the size and scaled down for smooth edges.

const ICON_SIZE := 256
const SUPERSAMPLE := 3

const SKY_TOP := Color8(0x5a, 0x48, 0x9c)
const SKY_BOTTOM := Color8(0x3a, 0x2e, 0x72)
const MOON_COLOR := Color8(0xf4, 0xe9, 0xb8)
const MOON_CENTER := Vector2(152, 98)
const MOON_RADIUS := 74.0
const BAT_COLOR := Color8(8, 6, 14)

# The right half of a bat, wingspan -1..1 (from the dip between the ears, round the right wing,
# to the tail); the left half is its mirror image.
const BAT_RIGHT_HALF := [
	Vector2(0.0, -0.10), Vector2(0.05, -0.30), Vector2(0.10, -0.12), Vector2(0.15, -0.08),
	Vector2(0.32, -0.20), Vector2(0.55, -0.33), Vector2(0.80, -0.32), Vector2(1.00, -0.18),
	Vector2(0.90, 0.00), Vector2(0.80, -0.04), Vector2(0.70, 0.13), Vector2(0.56, 0.05),
	Vector2(0.45, 0.21), Vector2(0.30, 0.10), Vector2(0.17, 0.20), Vector2(0.08, 0.30),
	Vector2(0.0, 0.38),
]

# The bats: [centre x, centre y, half wingspan, tilt in radians], on the 256 x 256 icon.
const BATS := [
	[124.0, 124.0, 92.0, 0.0],
	[58.0, 74.0, 40.0, -0.25],
	[196.0, 52.0, 34.0, 0.3],
	[200.0, 196.0, 32.0, 0.15],
	[52.0, 196.0, 28.0, -0.12],
]

static var _texture : Texture2D = null

static func texture() -> Texture2D:
	if _texture == null:
		_texture = _draw_icon()
	return _texture

static func _draw_icon() -> Texture2D:
	var n := ICON_SIZE * SUPERSAMPLE
	var img := Image.create(n, n, false, Image.FORMAT_RGBA8)
	# Night sky, lighter at the top.
	for y in range(n):
		img.fill_rect(Rect2i(0, y, n, 1), SKY_TOP.lerp(SKY_BOTTOM, float(y) / float(n - 1)))
	# The moon.
	var mc := MOON_CENTER * SUPERSAMPLE
	var mr := MOON_RADIUS * SUPERSAMPLE
	for y in range(int(mc.y - mr), int(mc.y + mr) + 1):
		var dy := float(y) + 0.5 - mc.y
		var h := mr * mr - dy * dy
		if h <= 0.0:
			continue
		var hw := sqrt(h)
		_fill_span(img, y, mc.x - hw, mc.x + hw, MOON_COLOR)
	# The bats.
	var outline := _bat_outline()
	for b in BATS:
		var pts := PackedVector2Array()
		var c := cos(float(b[3]))
		var s := sin(float(b[3]))
		for p in outline:
			var r := Vector2(p.x * c - p.y * s, p.x * s + p.y * c) * float(b[2])
			pts.append((Vector2(float(b[0]), float(b[1])) + r) * SUPERSAMPLE)
		_fill_polygon(img, pts, BAT_COLOR)
	img.resize(ICON_SIZE, ICON_SIZE, Image.INTERPOLATE_LANCZOS)
	return ImageTexture.create_from_image(img)

static func _bat_outline() -> PackedVector2Array:
	var pts := PackedVector2Array(BAT_RIGHT_HALF)
	for i in range(BAT_RIGHT_HALF.size() - 2, 0, -1):
		var p : Vector2 = BAT_RIGHT_HALF[i]
		pts.append(Vector2(-p.x, p.y))
	return pts

# Fills a polygon a row at a time (even-odd rule).
static func _fill_polygon(img : Image, pts : PackedVector2Array, col : Color) -> void:
	var min_y := INF
	var max_y := -INF
	for p in pts:
		min_y = minf(min_y, p.y)
		max_y = maxf(max_y, p.y)
	var n := pts.size()
	for y in range(maxi(0, int(floor(min_y))), mini(img.get_height() - 1, int(ceil(max_y))) + 1):
		var sy := float(y) + 0.5
		var xs : Array[float] = []
		for i in range(n):
			var a := pts[i]
			var b := pts[(i + 1) % n]
			if (a.y <= sy) != (b.y <= sy):
				xs.append(a.x + (sy - a.y) * (b.x - a.x) / (b.y - a.y))
		xs.sort()
		for k in range(0, xs.size() - 1, 2):
			_fill_span(img, y, xs[k], xs[k + 1], col)

static func _fill_span(img : Image, y : int, x0f : float, x1f : float, col : Color) -> void:
	var x0 := clampi(int(round(x0f)), 0, img.get_width())
	var x1 := clampi(int(round(x1f)), 0, img.get_width())
	if x1 > x0:
		img.fill_rect(Rect2i(x0, y, x1 - x0, 1), col)
