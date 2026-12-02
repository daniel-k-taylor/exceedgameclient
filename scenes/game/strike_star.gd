extends Node2D
# Phone layout, "Strike stars" (Phone Toggles): a glowing star standing for a strike card on its
# way into the strike (see StrikeStage). Drawn in its player's colour: a soft glow, a spinning
# five-pointed star with a white-hot core. While `hovering` it bobs and its glow ebbs; with
# `trail_on` it leaves a fading trail behind it. `orbit_r` / `orbit_phase`: an EX strike's two
# stars circle each other (each offset round its group's centre).

var color : Color = Color.WHITE
var radius : float = 16.0
var hovering : bool = false
var trail_on : bool = false
var orbit_r : float = 0.0
var orbit_phase : float = 0.0
var orbit_speed : float = 4.0
var driven : bool = false # (moved from outside, e.g. the strike's swirl: no orbit or bob)
var pace : float = 1.0 # (the phone layout's animation pace: it moves with the tweens)

var _t : float = 0.0
var _hist : Array = [] # [global position, age]
const TRAIL_LIFE := 0.4

func _ready() -> void:
	_t = randf() * 2.0

func _process(delta : float) -> void:
	var d := delta * pace
	_t += d
	if not driven:
		var bob := sin(_t * 3.0) * 6.0 if hovering else 0.0
		var oa := _t * orbit_speed + orbit_phase
		position = Vector2(cos(oa), sin(oa)) * orbit_r + Vector2(0.0, bob)
	for h in _hist:
		h[1] += d
	while not _hist.is_empty() and float(_hist[0][1]) >= TRAIL_LIFE:
		_hist.pop_front()
	if trail_on:
		_hist.append([global_position, 0.0])
	queue_redraw()

func _star_points(r_out : float, r_in : float, rot : float) -> PackedVector2Array:
	var pts := PackedVector2Array()
	for i in range(10):
		var a := rot - PI / 2.0 + PI * i / 5.0
		var r := r_out if i % 2 == 0 else r_in
		pts.append(Vector2(cos(a), sin(a)) * r)
	return pts

func _draw() -> void:
	# The trail: a tapering line through where it has been, fading with age.
	for i in range(1, _hist.size()):
		var a : Vector2 = to_local(_hist[i - 1][0])
		var b : Vector2 = to_local(_hist[i][0])
		var k := 1.0 - float(_hist[i][1]) / TRAIL_LIFE
		draw_line(a, b, Color(color.lightened(0.35), 0.55 * k), maxf(1.0, radius * 1.2 * k), true)
	var pulse := 1.0 + (0.2 * sin(_t * 4.2) if hovering else 0.06 * sin(_t * 9.0))
	# Glow: layered soft discs.
	for i in range(6):
		draw_circle(Vector2.ZERO, radius * (3.0 - i * 0.38) * pulse, Color(color, 0.05 + i * 0.035))
	draw_colored_polygon(_star_points(radius * 1.35 * pulse, radius * 0.55 * pulse, _t * 1.6), color.lightened(0.4))
	draw_colored_polygon(_star_points(radius * 0.85 * pulse, radius * 0.35 * pulse, _t * 1.6), Color(1, 1, 1, 0.95))
	draw_circle(Vector2.ZERO, radius * 0.3 * pulse, Color(1, 1, 1))
