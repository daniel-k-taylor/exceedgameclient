extends Control
# A strike's or an action's extra as a symbol in a banner (phone layout): the Critical symbol,
# the Infusion symbol or a little UA badge, set like a letter to the left of the banner's text and
# a little bigger than it. Grey while the extra isn't paid for yet ("lit" false), in its colours once
# it is. It keeps itself (and the banner's text) placed as the banner grows into the big banner.
# The banner's text is its parent's second child (StrikeStage._make_banner).

const GREY_SHADER := """
shader_type canvas_item;
void fragment() {
	vec4 c = texture(TEXTURE, UV) * COLOR;
	float l = dot(c.rgb, vec3(0.299, 0.587, 0.114));
	COLOR = vec4(vec3(l * 0.75 + 0.12), c.a * 0.85);
}
"""

var kind : String = "critical"
var lit : bool = false
var _inner : Control = null
var _grey : ShaderMaterial = null

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_build()
	set_lit(lit)
	_layout()

func _build() -> void:
	match kind:
		"critical":
			_inner = load("res://scenes/game/critical_symbol.gd").new()
		"infusion":
			_inner = load("res://scenes/game/infusion_symbol.gd").new()
		_:
			_inner = load("res://scenes/game/banner_skin.gd").new()
			_inner.kind = "ua"
			_inner.pill = true
			var lab := Label.new()
			lab.text = "UA"
			lab.mouse_filter = Control.MOUSE_FILTER_IGNORE
			lab.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			lab.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
			var fv := FontVariation.new()
			fv.base_font = lab.get_theme_default_font()
			fv.variation_embolden = 1.0
			lab.add_theme_font_override("font", fv)
			lab.add_theme_color_override("font_color", Color(1, 1, 1))
			lab.add_theme_color_override("font_outline_color", Color(0, 0, 0))
			lab.name = "UALabel"
			_inner.add_child(lab)
	add_child(_inner)
	_inner.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

func set_lit(v : bool) -> void:
	lit = v
	if _inner == null:
		return
	if "glow" in _inner:
		_inner.glow = lit
	if lit:
		material = null
	else:
		if _grey == null:
			var sh := Shader.new()
			sh.code = GREY_SHADER
			_grey = ShaderMaterial.new()
			_grey.shader = sh
		material = _grey
	_share_material(self)

func _share_material(n : Node) -> void:
	for ch in n.get_children():
		if ch is CanvasItem:
			ch.use_parent_material = true
		_share_material(ch)

func _process(_delta : float) -> void:
	_layout()

# Beside the banner's text, the two centered together.
func _layout() -> void:
	var b := get_parent() as Control
	if b == null or b.get_child_count() < 2:
		return
	var lab := b.get_child(1) as Label
	if lab == null:
		return
	var fs : int = lab.get_theme_font_size("font_size")
	var f : Font = lab.get_theme_font("font")
	var tw : float = f.get_string_size(lab.text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
	var sh : float = fs * (0.8 if kind == "ua" else 0.95)
	var sw : float = sh * 1.55 if kind == "ua" else sh
	var gap : float = fs * 0.18
	var total : float = sw + gap + tw
	position = Vector2((b.size.x - total) / 2.0, (b.size.y - sh) / 2.0)
	size = Vector2(sw, sh)
	pivot_offset = size / 2.0
	lab.position.x = (sw + gap) / 2.0
	var ual := _inner.get_node_or_null("UALabel") as Label
	if ual != null:
		# (filling the oval, its letters centered in it both ways)
		var ufs := maxi(8, int(sh * 0.62))
		ual.add_theme_font_size_override("font_size", ufs)
		ual.add_theme_constant_override("outline_size", maxi(3, int(sh * 0.14)))
		ual.position = Vector2.ZERO
		ual.size = Vector2(sw, sh)
		# (the font's ascent and descent aren't equal: nudge the capitals to the true middle)
		var uf : Font = ual.get_theme_font("font")
		# (the line is centered; the capitals sit between the baseline and cap height: move them to
		# the oval's middle)
		var cap_h : float = ufs * 0.7
		ual.position.y = (uf.get_descent(ufs) - uf.get_ascent(ufs) + cap_h) / 2.0

func _exit_tree() -> void:
	var b := get_parent() as Control
	if b != null and b.get_child_count() >= 2 and b.get_child(1) is Label:
		(b.get_child(1) as Label).position.x = 0.0
