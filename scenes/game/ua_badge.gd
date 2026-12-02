extends "res://scenes/game/status_gem_badge.gd"
# "UA" badge (phone layout): a character's Unique Ability added a bonus to this strike (May
# paying Force, Baiken's ACTION, Sol's cancel...: whatever gives that side a mini star, see
# PhoneLayout._note_ability_bonus). Shown for the rest of the strike. Like the mini stars it
# goes with, it's rainbow: bands of colour sweeping slowly across the pill, with little stars in
# rainbow colours circling inside it. Same thick white rim and outlined lettering as EX.

var _stars : Array = []

func _setup() -> void:
	if text == "":
		text = "UA"
	outline_color = Color(0, 0, 0)
	var rng := RandomNumberGenerator.new()
	rng.seed = 7171
	for i in range(5):
		_stars.append({"phase": TAU * i / 5.0, "hue": float(i) / 5.0, "sp": rng.randf_range(0.9, 1.3),
				"rx": rng.randf_range(0.30, 0.42), "ry": rng.randf_range(0.22, 0.32)})

# Two letters: as big and bold as EX's.
func _fit_label() -> void:
	super._fit_label()
	if _label != null:
		_label.add_theme_font_size_override("font_size", maxi(14, int(size.y * 0.66)))
		_label.add_theme_constant_override("outline_size", maxi(5, int(size.y * 0.18)))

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
	var h := inner.size.y
	# Rainbow bands, slanted, drifting sideways.
	var bands := 10
	var bw := inner.size.x / 5.0
	var shift := fposmod(_t * bw * 0.35, bw * bands)
	for i in range(-2, bands + 2):
		var x0 := inner.position.x + i * bw - shift + bw * 2.0
		var band := PackedVector2Array([Vector2(x0, inner.position.y), Vector2(x0 + bw + 1.0, inner.position.y),
				Vector2(x0 + bw + 1.0 - h * 0.5, inner.end.y), Vector2(x0 - h * 0.5, inner.end.y)])
		var col := Color.from_hsv(fposmod(float(i) / 7.0, 1.0), 0.62, 0.92)
		_draw_clipped(band, poly, col)
	# A soft darker middle so the white letters stand out.
	var c := inner.get_center()
	var ell := PackedVector2Array()
	for k in range(28):
		var a := TAU * k / 28.0
		ell.append(c + Vector2(cos(a) * inner.size.x * 0.34, sin(a) * h * 0.42))
	_draw_clipped(ell, poly, Color(0.12, 0.05, 0.22, 0.38))
	# Little rainbow stars circling the letters, each changing colour as it goes.
	for s in _stars:
		var a : float = s["phase"] + _t * float(s["sp"])
		var p := c + Vector2(cos(a) * inner.size.x * float(s["rx"]), sin(a) * h * float(s["ry"]))
		if not Geometry2D.is_point_in_polygon(p, poly):
			continue
		var col := Color.from_hsv(fposmod(float(s["hue"]) + _t * 0.15, 1.0), 0.55, 1.0)
		_draw_sparkle(p, h * 0.16, col)
		draw_circle(p, h * 0.05, Color(1, 1, 1, 0.9))
	_draw_glint(inner, poly, 3.5, 0.2)
