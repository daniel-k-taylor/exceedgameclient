extends Control
# The Season 8 Infusion symbol (phone layout), drawn to fit the control: a teal disc in a dark
# ring with a white droplet rising out of a swirl, the mark used on the strike banners and in the
# action banners while a character can Infuse or is Infused. It ignores the mouse.

var glow : bool = false   # a soft pulsing glow behind it
var _t : float = 0.0

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE

func _process(delta : float) -> void:
	if glow:
		_t += delta
		queue_redraw()

func _draw() -> void:
	var s := minf(size.x, size.y)
	if s < 4.0:
		return
	var c := size / 2.0
	var r := s / 2.0
	if glow:
		draw_circle(c, r, Color(0.2, 1.0, 0.9, 0.25 + 0.15 * sin(_t * 3.0)))
		r *= 0.88
	draw_circle(c, r, Color(0.02, 0.08, 0.08))                    # dark ring
	draw_circle(c, r * 0.84, Color(0.05, 0.62, 0.58))             # teal disc
	draw_circle(c, r * 0.84, Color(0.6, 1.0, 0.95, 0.35), false, maxf(1.0, r * 0.06), true)
	# A droplet: a round bottom with a point at the top.
	var drop := PackedVector2Array()
	var dc := c + Vector2(0.0, r * 0.12)
	var dr := r * 0.34
	for k in range(25):
		var a := -PI / 2.0 + 0.6 + (TAU - 1.2) * k / 24.0 # (round part, leaving the top open)
		drop.append(dc + Vector2(cos(a), sin(a)) * dr)
	drop.append(c + Vector2(0.0, -r * 0.6)) # (the point)
	draw_colored_polygon(drop, Color(0.95, 1.0, 1.0))
	# A small highlight in the droplet, and a swirl under it.
	draw_circle(dc + Vector2(-dr * 0.35, -dr * 0.05), dr * 0.22, Color(0.55, 0.95, 0.9))
	draw_arc(c + Vector2(0.0, r * 0.52), r * 0.32, PI * 0.1, PI * 0.9, 12, Color(0.85, 1.0, 1.0, 0.9), maxf(1.0, r * 0.08), true)
