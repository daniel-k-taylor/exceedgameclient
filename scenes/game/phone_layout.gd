class_name PhoneLayout
extends Node

# Portrait "phone" layout for the game scene. Created by Game._ready() when
# GlobalSettings.PhoneLayoutEnabled is true. It does not replace any game
# logic: it creates the portrait backdrop (top bar, stage, gauge strips, arena
# strip, hand area, bottom bar) and re-positions the existing game nodes into
# it, so cards/characters keep animating to the same zone nodes they always did.
#
#  top bar    life bars, clocks, menu button
#  stage      P1 sprite (left / "red"), P2 sprite (right / "blue"), strike
#             cards, focused-card preview, action menu overlaid at the top
#  gauge      6 slots per player showing the card-type icon of each gauge card
#  arena      9 squares with small character icons showing arena positions
#  hand       player's hand, overlapping, rightmost card on top
#  bottom     sealed | character ability text | deck | discard

# Flip to true to paint the wireframe colours from the design mock-ups
# (lime top bar, red/blue stage halves, pink hand area).
const DEBUG_ZONE_COLORS := false

const DESIGN_W := 720
const DESIGN_H := 1560
const CARD_W := 250.0
const CARD_H := 350.0
const OFFSCREEN := Vector2(-1000, -1000)

var game
var W : float = DESIGN_W
var H : float = DESIGN_H
var top_h : float
var stage_y : float
var stage_h : float
var stage_full_h : float # the stage plus the opponent bar's height (sizes kept from when the bar sat at the stage's bottom)
var opp_bar_y : float
var opp_bar_h : float
var gauge_y : float
var gauge_h : float
var arena_y : float
var arena_h : float
var sq : float
var hand_y : float
var hand_h : float
var bottom_y : float
var bottom_h : float
var band_h : float
var hand_scale : float = 1.0

var _saved_scale_size : Vector2i
var _saved_aspect : int
var _restored := false
var _built := false

var backdrop : Node2D
var panels := {}
var square_styles : Array[StyleBoxFlat] = []
var gauge_nodes : Array[Node2D] = [null, null]
var gauge_center : Array[Vector2] = [Vector2.ZERO, Vector2.ZERO]
var p1_icon : TextureRect
var p2_icon : TextureRect
var aux_markers := {}
var char_stage_pos := {}
var p1_loc := 0
var p2_loc := 0

var focused_card = null
var _selecting : bool = false
var preview_button : Button
var preview_hint : Button
var menu_panel : PanelContainer
var menu_button : Button
var save_replay_menu_button : Button

var sealed_rect : TextureRect
var deck_rect : TextureRect
var discard_rect : TextureRect
var sealed_label : Label
var deck_label : Label
var discard_label : Label
var ability_label : RichTextLabel
var overdrive_buttons : Array[Button] = [null, null]
var opp_sealed_button : Button
# Opponent deck / discard / sealed icons (above their gauge) and the player name.
var hand_icons : Array = [null, null]
var hand_labels : Array = [null, null]
var osealed_rect : TextureRect
var odeck_rect : TextureRect
var hand_pile_rects : Array = [null, null] # [you, opponent]
var hand_pile_glyphs : Array = [null, null]
var hand_pile_labels : Array = [null, null]
var odiscard_rect : TextureRect
var osealed_label : Label
var odeck_label : Label
var odiscard_label : Label
var player_name_label : Label
var star_buttons : Array[Button] = [null, null]
var ability_text := ""
var exceed_ability_text := ""

var grey_shader : Shader

# --------------------------------------------------------------------------
# Setup / teardown
# --------------------------------------------------------------------------

var _saved_orientation : int = DisplayServer.SCREEN_LANDSCAPE  # restored on exit

func setup(game_node) -> void:
	game = game_node
	name = "PhoneLayout"
	CardBase.phone_mode = true
	CardBase.phone_anim_pace = ANIM_PACE
	var win := get_window()
	var prev = _active
	if is_instance_valid(prev) and prev != self and not prev._restored:
		# The game scene is being rebuilt (a reconnect restores the match in a new scene before the
		# old one is freed): take over from the old layout. Its saved window settings are the real
		# ones (the window is already in phone mode), and it must not put them back when it goes,
		# or it would undo this layout's (screen back to landscape, phone mode off).
		_saved_scale_size = prev._saved_scale_size
		_saved_aspect = prev._saved_aspect
		_saved_orientation = prev._saved_orientation
		prev._hand_over()
	else:
		_saved_scale_size = win.content_scale_size
		_saved_aspect = win.content_scale_aspect
		if OS.has_feature("mobile"):
			_saved_orientation = DisplayServer.screen_get_orientation()
	_active = self
	# On a real phone, turn the screen to portrait while the phone UI is active, following the
	# phone's rotation sensor (either way up; the layout itself is portrait only).
	if OS.has_feature("mobile"):
		DisplayServer.screen_set_orientation(DisplayServer.SCREEN_SENSOR_PORTRAIT)
	_configure_window()
	win.size_changed.connect(_on_window_size_changed)
	_compute_rects()
	_build_ui()
	_built = true
	strike_stage = load("res://scenes/game/strike_stage.gd").new()
	strike_stage.name = "StrikeStage"
	add_child(strike_stage)
	strike_stage.setup(self, game)

var strike_stage

# Both strike cards are set: staged reveal (cards off screen, STRIKE! banner, metal plate).
# Returns the event's duration in seconds.
func strike_reveal() -> float:
	return strike_stage.play_reveal()

func strike_cards_sent_away(card = null) -> void:
	if strike_stage == null:
		return
	# An EX strike's extra copy goes to the discard pile when costs are paid, long before
	# the strike ends: that one doesn't open the plate.
	if card != null and is_instance_valid(card) and card.has_meta("ex_hidden"):
		strike_stage.release_ex_card(card)
		return
	# A boost played mid-strike (e.g. Ukemi) waits among the strike cards while it resolves,
	# then goes to the discard pile / boost area: the strike goes on, so the plate stays closed.
	if card != null and is_instance_valid(card) and card.has_meta("phone_boost_hidden"):
		return
	# An invalid attack is discarded and replaced by a wild swing mid-strike: the strike goes
	# on, so the plate stays closed.
	for ev in game.events_ahead:
		# (also when the attack is invalidated by choice, e.g. not paying for an Ultra: the
		# wild swing follows right behind the discard)
		if ev is Dictionary and ev.get("event_type", -1) in [Enums.EventType.EventType_Strike_PayCost_Unable, Enums.EventType.EventType_Strike_WildStrike]:
			return
	strike_stage.strike_card_sent_away()

func strike_end() -> void:
	if strike_stage != null:
		strike_stage.end_strike()

func _exit_tree() -> void:
	restore()

# The phone layout currently in charge of the window (its orientation, content scale, phone mode).
static var _active = null

# A newer layout has taken over (see setup): this one leaves the window as it is.
func _hand_over() -> void:
	_restored = true
	var win := get_window()
	if win != null and win.size_changed.is_connected(_on_window_size_changed):
		win.size_changed.disconnect(_on_window_size_changed)

func restore() -> void:
	if _restored:
		return
	_restored = true
	if _active == self:
		_active = null
	CardBase.phone_mode = false
	CardBase.phone_anim_pace = 1.0
	CardBase.phone_card_ready_hook = Callable()
	if _instr_base_fs >= 0 and is_instance_valid(game) and is_instance_valid(game.action_menu):
		game.action_menu.instructions_label.add_theme_font_size_override("normal_font_size", _instr_base_fs)
		game.action_menu.instructions_label.add_theme_font_size_override("bold_font_size", _instr_base_fs)
	if OS.has_feature("mobile"):
		DisplayServer.screen_set_orientation(_saved_orientation)
	var win := get_window()
	if win == null:
		return
	if win.size_changed.is_connected(_on_window_size_changed):
		win.size_changed.disconnect(_on_window_size_changed)
	win.content_scale_size = _saved_scale_size
	win.content_scale_aspect = _saved_aspect as Window.ContentScaleAspect

# Tall (phone) windows get a viewport of exactly the window's aspect with a
# fixed 720 width; anything wider (desktop test windows) gets 720x1560 with
# letter/pillar-boxing.
func _configure_window() -> bool:
	var win := get_window()
	var ws := Vector2(win.size)
	var aspect := ws.x / maxf(ws.y, 1.0)
	var target := Vector2i(DESIGN_W, DESIGN_H)
	if aspect < 0.62 and aspect > 0.3:
		target = Vector2i(DESIGN_W, clampi(roundi(DESIGN_W / aspect), 1100, 2000))
	win.content_scale_aspect = Window.CONTENT_SCALE_ASPECT_KEEP
	if win.content_scale_size != target:
		win.content_scale_size = target
		return true
	return false

func _on_window_size_changed() -> void:
	if not _built or _restored:
		return
	if _configure_window():
		game._refresh_viewport_layout_metrics(true)

func _compute_rects() -> void:
	var cs := get_window().content_scale_size
	W = float(cs.x)
	H = float(cs.y)
	top_h = roundf(H * 0.054)
	bottom_h = roundf(H * 0.072)
	hand_h = roundf(H * 0.335)
	arena_h = roundf(H * 0.052)
	gauge_h = roundf(H * 0.036)
	sq = minf(W / 9.0, arena_h - 2.0)
	stage_y = top_h
	# The opponent's bar (sealed / hand / deck / discard) sits below the gauge and arena strips,
	# right above the hand area.
	opp_bar_h = _bottom_slot_size().y + 16.0
	stage_full_h = H - top_h - bottom_h - hand_h - arena_h - gauge_h
	stage_h = stage_full_h - opp_bar_h
	# Boost windows sit in this band at the bottom of the stage (it used to include the bar).
	band_h = roundf(stage_full_h * 0.26) - opp_bar_h
	gauge_y = stage_y + stage_h
	arena_y = gauge_y + gauge_h
	opp_bar_y = arena_y + arena_h
	hand_y = opp_bar_y + opp_bar_h
	bottom_y = hand_y + hand_h

	# Hand cards are as big as cards set in a strike (see strike_s below), as far as the
	# hand area's height allows.
	hand_scale = minf((W / 2.0 - 44.0) / CARD_W, (hand_h - 16.0) / CARD_H)
	var preview_s := minf((W - 24.0) / CARD_W, (stage_full_h - 24.0) / CARD_H)
	CardBase.phone_focus_scale = Vector2(preview_s, preview_s)
	CardBase.phone_focus_center = Vector2(W / 2.0, stage_y + stage_full_h / 2.0)
	# Strike cards sit on the metal plate's halves (over the hand area): as large as lets the card's
	# yellow highlight (275 x 375 at scale 1, the card being 250 x 350) just touch the inside of the
	# plate's metal border (14 px), whichever of width / height comes first.
	const PLATE_BORDER := 14.0
	var strike_s := minf((W / 2.0 - PLATE_BORDER * 2.0) / 275.0, (hand_h - PLATE_BORDER * 2.0) / 375.0)
	CardBase.phone_strike_scale = Vector2(strike_s, strike_s)
	var discard_s := _bottom_slot_size().x / CARD_W
	CardBase.phone_discard_scale = Vector2(discard_s, discard_s)

func _bottom_slot_size() -> Vector2:
	var h := bottom_h - 12.0
	return Vector2(roundf(h * CARD_W / CARD_H), h)

# --------------------------------------------------------------------------
# UI construction (done once)
# --------------------------------------------------------------------------

func _style(color : Color, border : Color = Color(0, 0, 0, 0), border_w : int = 0, radius : int = 0) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = color
	if border_w > 0:
		sb.border_color = border
		sb.set_border_width_all(border_w)
	if radius > 0:
		sb.set_corner_radius_all(radius)
	return sb

func _panel(parent : Node, key : String, color : Color) -> Panel:
	var p := Panel.new()
	p.mouse_filter = Control.MOUSE_FILTER_IGNORE
	p.add_theme_stylebox_override("panel", _style(color))
	parent.add_child(p)
	panels[key] = p
	return p

const BUTTON_STATES : Array[String] = ["normal", "hover", "pressed", "focus", "disabled"]

# A button that draws nothing in any state: only a tap area.
func _invisible_button() -> Button:
	var b := Button.new()
	b.flat = true
	b.focus_mode = Control.FOCUS_NONE
	var empty := StyleBoxEmpty.new()
	for state in BUTTON_STATES:
		b.add_theme_stylebox_override(state, empty)
	return b

func _flat_button(parent : Node, callback : Callable) -> Button:
	var b := _invisible_button()
	b.pressed.connect(callback)
	parent.add_child(b)
	return b

func _text_button(parent : Node, text : String, callback : Callable, font_size : int = 22) -> Button:
	var b := Button.new()
	b.text = text
	b.focus_mode = Control.FOCUS_NONE
	b.add_theme_font_size_override("font_size", font_size)
	b.pressed.connect(callback)
	parent.add_child(b)
	return b

func _count_label(parent : Node) -> Label:
	var l := Label.new()
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	l.add_theme_font_size_override("font_size", 20)
	l.add_theme_color_override("font_outline_color", Color.BLACK)
	l.add_theme_constant_override("outline_size", 6)
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	parent.add_child(l)
	return l

func _build_ui() -> void:
	grey_shader = Shader.new()
	grey_shader.code = "shader_type canvas_item;\nuniform float brightness = 1.0;\nvoid fragment() {\n\tvec4 c = texture(TEXTURE, UV);\n\tfloat g = dot(c.rgb, vec3(0.299, 0.587, 0.114));\n\tCOLOR = vec4(vec3(g * brightness), c.a);\n}\n"

	backdrop = Node2D.new()
	backdrop.name = "PhoneBackdrop"
	game.add_child(backdrop)
	game.move_child(backdrop, 2) # above Background + BackgroundImage

	var dbg := DEBUG_ZONE_COLORS
	_panel(backdrop, "top", Color(0.65, 1.0, 0.35) if dbg else Color(0.10, 0.13, 0.17, 0.96))
	_panel(backdrop, "stage_l", Color(0.91, 0.18, 0.12) if dbg else Color(0.85, 0.15, 0.10, 0.20))
	_panel(backdrop, "stage_r", Color(0.0, 0.0, 1.0) if dbg else Color(0.10, 0.20, 0.95, 0.20))
	_panel(backdrop, "gauge", Color(0.12, 0.12, 0.14))
	_panel(backdrop, "hand", Color(0.76, 0.50, 0.65) if dbg else Color(0.22, 0.12, 0.20, 0.92))
	_panel(backdrop, "bottom", Color(0.12, 0.14, 0.30))
	_panel(backdrop, "opp_bar", Color(0.12, 0.14, 0.30))
	# Both icon bars are metal plates (gradient, bevelled edge, corner screws).
	for bar_key in ["bottom", "opp_bar"]:
		var mb : Control = load("res://scenes/game/metal_bar.gd").new()
		mb.name = "Metal"
		panels[bar_key].add_child(mb)
		mb.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		var sc : Control = load("res://scenes/game/metal_bar.gd").new()
		sc.name = "Screws"
		sc.screws_only = true
		sc.z_as_relative = false
		# Player bar: above the island overlay (z 70) and its buttons, below the action popup (80).
		# Opponent bar: low, so focused / huge cards (z 20) draw over it.
		sc.z_index = 75 if bar_key == "bottom" else 9
		panels[bar_key].add_child(sc)
		sc.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	for i in range(9):
		var sb := _style(Color(0.42, 0.42, 0.42), Color(0.15, 0.15, 0.15), 2, 6)
		var p := Panel.new()
		p.mouse_filter = Control.MOUSE_FILTER_IGNORE
		p.add_theme_stylebox_override("panel", sb)
		backdrop.add_child(p)
		panels["sq%d" % i] = p
		square_styles.append(sb)

	p1_icon = _make_icon(Color(0.95, 0.25, 0.2))
	p2_icon = _make_icon(Color(0.25, 0.35, 1.0))

	for side in range(2):
		gauge_nodes[side] = Node2D.new()
		backdrop.add_child(gauge_nodes[side])

	panels["hand_dismiss"] = _flat_button(backdrop, clear_focus)
	panels["gauge_btn_p"] = _flat_button(backdrop, func():
		# While gauge is being picked, a tap on the strip (e.g. its very edge) picks the
		# nearest gauge box instead of opening the gauge window.
		if GlobalSettings.phone_controls_active() and _gauge_selectable():
			var near = _nearest_gauge_card(panels["gauge_btn_p"].get_global_mouse_position())
			if near != null:
				_gauge_slot_tap(near)
				return
		_manual_gauge_open = true
		_toggle_popout(game.CardPopoutType.CardPopoutType_GaugePlayer, game._on_player_gauge_gauge_clicked)
		_manual_gauge_open = false)
	panels["gauge_btn_o"] = _flat_button(backdrop, func(): _toggle_popout(game.CardPopoutType.CardPopoutType_GaugeOpponent, game._on_opponent_gauge_gauge_clicked))
	panels["stage_btn_p"] = _flat_button(backdrop, func(): _toggle_popout(game.CardPopoutType.CardPopoutType_ReferencePlayer, game._on_player_reference_button_pressed))
	panels["stage_btn_o"] = _flat_button(backdrop, func(): _toggle_popout(game.CardPopoutType.CardPopoutType_ReferenceOpponent, game._on_opponent_reference_button_pressed))

	# Bottom bar: sealed | ability text | deck | discard
	sealed_rect = _card_back_rect(0.38)
	deck_rect = _card_back_rect(-1.0)
	discard_rect = _card_back_rect(1.25)
	sealed_label = _count_label(backdrop)
	deck_label = _count_label(backdrop)
	discard_label = _count_label(backdrop)
	# Opponent's icons mirror the player's (same card-back look and shading).
	osealed_rect = _card_back_rect(0.38)
	odeck_rect = _card_back_rect(-1.0)
	odiscard_rect = _card_back_rect(1.25)
	osealed_label = _count_label(backdrop)
	odeck_label = _count_label(backdrop)
	odiscard_label = _count_label(backdrop)
	# Hand icons (next to each deck): a card back with a hand on it and the hand size.
	var hand_glyph_tex : Texture2D = _hand_glyph_texture()
	for side in range(2):
		var hr := _card_back_rect(-1.0)
		var glyph := TextureRect.new()
		glyph.texture = hand_glyph_tex
		glyph.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		glyph.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		glyph.mouse_filter = Control.MOUSE_FILTER_IGNORE
		glyph.modulate = Color(1, 1, 1, 0.92)
		backdrop.add_child(glyph)
		hand_pile_rects[side] = hr
		hand_pile_glyphs[side] = glyph
		hand_pile_labels[side] = _count_label(backdrop)
	ability_label = RichTextLabel.new()
	ability_label.bbcode_enabled = true
	ability_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ability_label.add_theme_font_size_override("normal_font_size", 19)
	ability_label.add_theme_font_size_override("italics_font_size", 19)
	ability_label.add_theme_font_size_override("bold_font_size", 19)
	ability_label.scroll_active = false
	backdrop.add_child(ability_label)
	panels["ability_btn"] = _flat_button(backdrop, func(): _toggle_popout(game.CardPopoutType.CardPopoutType_ReferencePlayer, game._on_player_reference_button_pressed))
	# Sealed icons: a tap or a long press opens the sealed window (even while it is empty).
	var open_sealed_p := func(): _toggle_popout(game.CardPopoutType.CardPopoutType_SealedPlayer, game._on_player_sealed_clicked)
	panels["sealed_btn"] = _flat_button(backdrop, open_sealed_p)
	_wire_tap_hold(panels["sealed_btn"], open_sealed_p, open_sealed_p)
	# Deck icons open the deck reference (yours at the bottom, theirs top-right).
	panels["deck_btn_p"] = _flat_button(backdrop, func(): _toggle_popout(game.CardPopoutType.CardPopoutType_ReferencePlayer, game._on_player_reference_button_pressed))
	panels["deck_btn_o"] = _flat_button(backdrop, func(): _toggle_popout(game.CardPopoutType.CardPopoutType_ReferenceOpponent, game._on_opponent_reference_button_pressed))
	var open_sealed_o := func(): _toggle_popout(game.CardPopoutType.CardPopoutType_SealedOpponent, game._on_opponent_sealed_clicked)
	panels["osealed_btn"] = _flat_button(backdrop, open_sealed_o)
	_wire_tap_hold(panels["osealed_btn"], open_sealed_o, open_sealed_o)
	# Hand icons: yours Prepares (phone controls only; without them, Prepare comes from the
	# action menu), theirs opens their revealed cards while any of their hand is known.
	panels["hand_btn_p"] = _flat_button(backdrop, func():
		if GlobalSettings.phone_controls_active():
			_menu_action("Prepare"))
	panels["hand_btn_o"] = _flat_button(backdrop, func():
		if not _reveal_info(1)["hand"].is_empty():
			_toggle_revealed_box(1))

	# Overdrive / opponent sealed shortcuts (only shown when relevant).
	overdrive_buttons[0] = _text_button(backdrop, "Overdrive", func(): _toggle_popout(game.CardPopoutType.CardPopoutType_OverdrivePlayer, game._on_player_overdrive_gauge_clicked), 18)
	overdrive_buttons[1] = _text_button(backdrop, "Overdrive", func(): _toggle_popout(game.CardPopoutType.CardPopoutType_OverdriveOpponent, game._on_opponent_overdrive_gauge_clicked), 18)
	opp_sealed_button = _text_button(backdrop, "Sealed", func(): _toggle_popout(game.CardPopoutType.CardPopoutType_SealedOpponent, game._on_opponent_sealed_clicked), 18)
	for b in [overdrive_buttons[0], overdrive_buttons[1], opp_sealed_button]:
		b.visible = false

	# Extra-cards buttons: a card back the size of the deck icon, with a bold asterisk on it and
	# a pulsing neon frame (yours above your sealed icon, theirs left of their hand icon).
	var star_font = load("res://scenes/game/badge_font.gd").make_font()
	for side in range(2):
		var sb := _flat_button(backdrop, func():
			# (choosing a strike while a face-up attack is waiting, e.g. Galdred's The Beast Within
			# or Happy Chaos's Deus Ex Machina: the extra cards icon strikes with it)
			if side == 0 and _face_attack_pick():
				game._on_face_attack_button_pressed()
				return
			if side == 0:
				_toggle_popout(game.CardPopoutType.CardPopoutType_BuddyPlayer, game._on_player_buddy_button_pressed)
			else:
				_toggle_popout(game.CardPopoutType.CardPopoutType_BuddyOpponent, game._on_opponent_buddy_button_pressed))
		sb.z_index = 12
		sb.visible = false
		# The glow sits behind the card (a StyleBoxFlat shadow fills under the whole box, so it
		# must not be on top), the bright tube border on top of it.
		var glow := Panel.new()
		glow.name = "Glow"
		glow.mouse_filter = Control.MOUSE_FILTER_IGNORE
		glow.set_anchors_preset(Control.PRESET_FULL_RECT)
		var gs := StyleBoxFlat.new()
		gs.bg_color = Color(0.05, 0.02, 0.1)
		gs.set_corner_radius_all(6)
		gs.shadow_color = Color(1.0, 0.2, 0.85, 0.8)
		gs.shadow_size = 8
		glow.add_theme_stylebox_override("panel", gs)
		sb.add_child(glow)
		var back := TextureRect.new()
		back.name = "Back"
		back.mouse_filter = Control.MOUSE_FILTER_IGNORE
		back.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		back.stretch_mode = TextureRect.STRETCH_SCALE
		back.set_anchors_preset(Control.PRESET_FULL_RECT)
		back.modulate = Color(0.75, 0.75, 0.85)
		sb.add_child(back)
		var tint := ColorRect.new()
		tint.name = "Tint"
		tint.mouse_filter = Control.MOUSE_FILTER_IGNORE
		tint.set_anchors_preset(Control.PRESET_FULL_RECT)
		tint.color = Color(0.45, 0.0, 0.7, 0.12)
		sb.add_child(tint)
		var star := Label.new()
		star.name = "Star"
		star.text = "*"
		star.mouse_filter = Control.MOUSE_FILTER_IGNORE
		star.set_anchors_preset(Control.PRESET_FULL_RECT)
		star.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		star.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		star.add_theme_font_override("font", star_font)
		star.add_theme_font_size_override("font_size", 64)
		star.add_theme_color_override("font_color", Color(1, 1, 1))
		star.add_theme_color_override("font_outline_color", Color(1.0, 0.25, 0.85))
		star.add_theme_constant_override("outline_size", 10)
		sb.add_child(star)
		var frame := Panel.new()
		frame.name = "Neon"
		frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
		frame.set_anchors_preset(Control.PRESET_FULL_RECT)
		var fs := StyleBoxFlat.new()
		fs.bg_color = Color(0, 0, 0, 0)
		fs.set_border_width_all(3)
		fs.border_color = Color(0.2, 1.0, 1.0)
		fs.set_corner_radius_all(6)
		frame.add_theme_stylebox_override("panel", fs)
		sb.add_child(frame)
		star_buttons[side] = sb

	# Focused card preview: tap the big card to select / deselect it.
	preview_button = _flat_button(backdrop, _on_preview_tap)
	preview_button.z_index = 11
	if GlobalSettings.phone_controls_active():
		CardBase.phone_long_press_handler = _on_card_long_press
		preview_button.button_down.connect(_on_preview_down)
		preview_button.button_up.connect(func(): _preview_press_token += 1)
	else:
		CardBase.phone_long_press_handler = Callable()
	preview_button.visible = false
	CardBase.phone_zone_flight_hook = _on_card_zone_flight
	# Every card has rounded corners, wherever it is (strike, gauge, discard, previews...).
	CardBase.phone_card_ready_hook = func(c):
		if is_instance_valid(c):
			_set_card_rounded(c, true)
	preview_hint = _text_button(backdrop, "Select", _on_select_pressed, 28)
	preview_hint.z_index = 11
	preview_hint.visible = false

	_build_menu()
	_rewire_popout_buttons()
	if GlobalSettings.phone_controls_active():
		_build_island()
		_wire_phone_controls()

	# Choosing any action unfocuses the previewed card.
	for menu in game.action_menu_container.find_children("*", "ActionMenu", true, false):
		menu.choice_selected.connect(func(_index): clear_focus())
		menu.choice_selected.connect(_on_action_menu_choice)

	# Move the underboost info buttons out of the (hidden) zones panels.
	for zone_name in ["PlayerZones", "OpponentZones"]:
		var container = game.get_node_or_null("%s/BoostInfoContainer" % zone_name)
		if container != null:
			container.reparent(game)

func _make_icon(border_color : Color) -> TextureRect:
	var r := TextureRect.new()
	r.mouse_filter = Control.MOUSE_FILTER_IGNORE
	r.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	r.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	backdrop.add_child(r)
	var frame := Panel.new()
	frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
	frame.add_theme_stylebox_override("panel", _style(Color(0, 0, 0, 0), border_color, 4, 4))
	frame.set_anchors_preset(Control.PRESET_FULL_RECT)
	frame.name = "Frame"
	r.add_child(frame)
	r.set_meta("border_color", border_color)
	r.z_index = 4 # (its border over the gold turn frame, z 3, which ends at the arena's top edge)
	return r

func _card_back_rect(brightness : float) -> TextureRect:
	var r := TextureRect.new()
	r.mouse_filter = Control.MOUSE_FILTER_IGNORE
	r.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	r.stretch_mode = TextureRect.STRETCH_SCALE
	if brightness > 0.0:
		var mat := ShaderMaterial.new()
		mat.shader = grey_shader
		mat.set_shader_parameter("brightness", brightness)
		r.material = mat
	backdrop.add_child(r)
	return r

func _build_menu() -> void:
	menu_button = _text_button(backdrop, "=", func(): menu_panel.visible = not menu_panel.visible, 26)
	menu_button.z_index = 40
	menu_panel = PanelContainer.new()
	menu_panel.z_index = 40
	menu_panel.visible = false
	var vb := VBoxContainer.new()
	menu_panel.add_child(vb)
	backdrop.add_child(menu_panel)
	var entries := [
		["Combat Log", "_on_combat_log_button_pressed"],
		["Emote", "_on_emote_button_pressed"],
		["Save Replay", "_on_save_replay_button_pressed"],
		["Exit to Menu", "_on_exit_to_menu_pressed"],
	]
	for entry in entries:
		var method : String = entry[1]
		var b := _text_button(vb, entry[0], func():
			menu_panel.visible = false
			game.call(method), 24)
		b.custom_minimum_size = Vector2(230, 56)
		if method == "_on_save_replay_button_pressed":
			save_replay_menu_button = b
		if method == "_on_emote_button_pressed":
			b.set_meta("hide_in_observer", true)
	_build_speed_menu(vb)
	_build_toggles_menu(vb)

# ---- Animation speed (hamburger menu) ---------------------------------------------------------
# "Animation Speed" opens a sub-list (1/4x ... 2x) that sets Engine.time_scale, which scales every
# animation, tween and timer in the game. It lasts for the session (not saved).
const ANIM_SPEEDS := [[0.25, "1/4x"], [0.5, "1/2x"], [0.75, "3/4x"], [1.0, "Normal (1x)"], [1.5, "1.5x"], [2.0, "2x"]]
var _speed_button : Button = null
var _speed_list : VBoxContainer = null

func _speed_label() -> String:
	for sp in ANIM_SPEEDS:
		if is_equal_approx(Engine.time_scale, sp[0]):
			return "Animation Speed: %s" % ("1x" if sp[0] == 1.0 else sp[1])
	return "Animation Speed: %sx" % str(Engine.time_scale)

func _build_speed_menu(vb : VBoxContainer) -> void:
	_speed_button = _text_button(vb, _speed_label(), _toggle_speed_list, 22)
	_speed_button.custom_minimum_size = Vector2(230, 56)
	_speed_list = VBoxContainer.new()
	_speed_list.visible = false
	vb.add_child(_speed_list)
	for sp in ANIM_SPEEDS:
		var val : float = sp[0]
		var b := _text_button(_speed_list, "   " + str(sp[1]), func():
			Engine.time_scale = val
			_speed_button.text = _speed_label()
			_speed_list.visible = false
			menu_panel.visible = false, 22)
		b.custom_minimum_size = Vector2(230, 48)

# ---- Phone Toggles (hamburger menu) ----------------------------------------------------------
# On/off switches for trying out UI and animation ideas. They last for the session (not saved).
#  * Sort player hand: hand cards are kept sorted. Off: each drawn card goes on the right.
#  * Sort enemy hand: the opponent's face-down hand is shuffled at each layout (CPU matches only).
#    Off, and always online: their drawn cards also go on the right. Never arranged by what the
#    cards are (that would give their hand away).
#  * Fan player hand: your hand cards angle slightly into a fan.
#  * In-range glow: hand cards that would hit if you struck with them now glow faintly white
#    (see RangePreview).
#  * Strike stars: set strike cards turn into stars that fly up, meet, swirl and shoot off before
#    the plate comes in (see StrikeStage, "Strike stars"); the STRIKE banner is quicker with them.
static var toggle_sort_player_hand : bool = true
static var toggle_sort_enemy_hand : bool = false
static var toggle_fan_player_hand : bool = true
static var toggle_range_glow : bool = true
static var toggle_strike_stars : bool = true
const TOGGLES := [
	["toggle_sort_player_hand", "Sort player hand"],
	["toggle_sort_enemy_hand", "Sort enemy hand"],
	["toggle_fan_player_hand", "Fan player hand"],
	["toggle_range_glow", "In-range glow"],
	["toggle_strike_stars", "Strike stars"],
]
var _toggles_list : VBoxContainer = null

# (opening one sub-list closes the other)
func _toggle_speed_list() -> void:
	_speed_list.visible = not _speed_list.visible
	if _toggles_list != null:
		_toggles_list.visible = false

func _toggle_toggles_list() -> void:
	_toggles_list.visible = not _toggles_list.visible
	if _speed_list != null:
		_speed_list.visible = false

func _build_toggles_menu(vb : VBoxContainer) -> void:
	var tb := _text_button(vb, "Phone Toggles", _toggle_toggles_list, 22)
	tb.custom_minimum_size = Vector2(230, 56)
	_toggles_list = VBoxContainer.new()
	_toggles_list.visible = false
	vb.add_child(_toggles_list)
	for t in TOGGLES:
		var key : String = t[0]
		var cb := CheckButton.new()
		cb.text = t[1]
		cb.focus_mode = Control.FOCUS_NONE
		cb.add_theme_font_size_override("font_size", 20)
		cb.add_theme_color_override("font_color", Color(1, 0.98, 0.92))
		cb.add_theme_color_override("font_pressed_color", Color(1, 0.98, 0.92))
		cb.add_theme_color_override("font_hover_color", Color(1, 0.98, 0.92))
		cb.add_theme_color_override("font_hover_pressed_color", Color(1, 0.98, 0.92))
		cb.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
		cb.add_theme_constant_override("outline_size", 6)
		cb.custom_minimum_size = Vector2(230, 48)
		cb.set_meta("marbled", true) # (keeps its own switch look)
		cb.button_pressed = _toggle_value(key)
		cb.toggled.connect(_on_toggle_toggled.bind(key))
		_toggles_list.add_child(cb)

# (static vars aren't reachable through get()/set(), hence the matches)
func _toggle_value(key : String) -> bool:
	match key:
		"toggle_sort_player_hand": return toggle_sort_player_hand
		"toggle_sort_enemy_hand": return toggle_sort_enemy_hand
		"toggle_fan_player_hand": return toggle_fan_player_hand
		"toggle_range_glow": return toggle_range_glow
		"toggle_strike_stars": return toggle_strike_stars
	return false

func _set_toggle(key : String, on : bool) -> void:
	match key:
		"toggle_sort_player_hand": toggle_sort_player_hand = on
		"toggle_sort_enemy_hand": toggle_sort_enemy_hand = on
		"toggle_fan_player_hand": toggle_fan_player_hand = on
		"toggle_range_glow": toggle_range_glow = on
		"toggle_strike_stars": toggle_strike_stars = on

func _on_toggle_toggled(on : bool, key : String) -> void:
	_set_toggle(key, on)
	_on_toggle_changed()

func _on_toggle_changed() -> void:
	if game == null:
		return
	game.layout_player_hand(true)
	game.layout_player_hand(false)

# --------------------------------------------------------------------------
# Layout (re-run whenever the viewport changes)
# --------------------------------------------------------------------------

func apply(_viewport_size : Vector2) -> void:
	if not _built:
		return
	_compute_rects()
	_layout_backdrop()
	_layout_game_nodes()
	_snap_icons = true # layout changed: place icons instantly
	refresh_all()
	_snap_icons = false

func _sq_pos(i : int) -> Vector2:
	return Vector2((W - sq * 9.0) / 2.0 + (i - 1) * sq, arena_y + (arena_h - sq) / 2.0)

func _set_rect(node : Control, rect : Rect2) -> void:
	node.position = rect.position
	node.size = rect.size

func _layout_backdrop() -> void:
	_set_rect(panels["top"], Rect2(0, 0, W, top_h))
	_set_rect(panels["stage_l"], Rect2(0, stage_y, W / 2.0, stage_h))
	_set_rect(panels["stage_r"], Rect2(W / 2.0, stage_y, W / 2.0, stage_h))
	_set_rect(panels["gauge"], Rect2(0, gauge_y, W, gauge_h))
	_set_rect(panels["hand"], Rect2(0, hand_y, W, hand_h))
	_set_rect(panels["bottom"], Rect2(0, bottom_y, W, bottom_h))
	# Bar behind the opponent's sealed / hand / deck / discard, like the player's bottom bar.
	_set_rect(panels["opp_bar"], Rect2(0, opp_bar_y, W, opp_bar_h))
	for i in range(9):
		_set_rect(panels["sq%d" % i], Rect2(_sq_pos(i + 1), Vector2(sq, sq)))
	_set_rect(panels["hand_dismiss"], Rect2(0, hand_y, W, hand_h))
	_set_rect(panels["gauge_btn_p"], Rect2(0, gauge_y, W / 2.0, gauge_h))
	_set_rect(panels["gauge_btn_o"], Rect2(W / 2.0, gauge_y, W / 2.0, gauge_h))
	_set_rect(panels["stage_btn_p"], Rect2(0, stage_y, W / 2.0, stage_h))
	_set_rect(panels["stage_btn_o"], Rect2(W / 2.0, stage_y, W / 2.0, stage_h))
	_set_rect(preview_button, Rect2(0, stage_y, W, stage_h))
	# Select button: centered on the card, just above the effect text box.
	var pv_s : float = CardBase.phone_focus_scale.x
	var pv_c : Vector2 = CardBase.phone_focus_center
	var pv_h := CARD_H * pv_s
	_set_rect(preview_hint, Rect2(pv_c.x - 95.0, pv_c.y - pv_h / 2.0 + 0.595 * pv_h - 28.0, 190, 56))

	var slot := _bottom_slot_size()
	var slot_y := bottom_y + (bottom_h - slot.y) / 2.0
	var sealed_pos := Vector2(8, slot_y)
	var discard_pos := Vector2(W - 8 - slot.x, slot_y)
	var deck_pos := Vector2(discard_pos.x - 8 - slot.x, slot_y)
	var hand_pos := Vector2(deck_pos.x - 8 - slot.x, slot_y)
	_set_rect(sealed_rect, Rect2(sealed_pos, slot))
	_set_rect(deck_rect, Rect2(deck_pos, slot))
	_set_rect(discard_rect, Rect2(discard_pos, slot))
	for pair in [[sealed_label, sealed_pos], [deck_label, deck_pos], [discard_label, discard_pos]]:
		var l : Label = pair[0]
		l.position = pair[1] + Vector2(0, slot.y - 30)
		l.size = Vector2(slot.x, 28)
	var text_x := sealed_pos.x + slot.x + 10.0
	var text_w := hand_pos.x - 10.0 - text_x
	_ability_box = Rect2(text_x, bottom_y + 4, text_w, bottom_h - 8)
	_ability_box_full = _ability_box
	_ability_btn_full = Rect2(text_x, bottom_y, text_w, bottom_h)
	_set_rect(ability_label, _ability_box)
	_set_rect(panels["ability_btn"], _ability_btn_full)
	if _multi_split:
		_apply_action_split(true, true)
	island_rect = Rect2(text_x, bottom_y, text_w, bottom_h)
	_layout_island()
	_set_rect(panels["sealed_btn"], Rect2(sealed_pos, slot))
	_set_rect(panels["deck_btn_p"], Rect2(deck_pos, slot))
	_layout_hand_pile(0, hand_pos, slot)
	_set_rect(panels["hand_btn_p"], Rect2(hand_pos, slot))
	_layout_hand_pile(1, _opp_hand_icon_pos(), slot)
	_set_rect(panels["hand_btn_o"], Rect2(_opp_hand_icon_pos(), slot))
	# Opponent icons: sealed | deck | discard, right above their gauge.
	for trio in [[osealed_rect, 0, osealed_label], [odeck_rect, 1, odeck_label], [odiscard_rect, 2, odiscard_label]]:
		var ipos := _opp_icon_pos(trio[1])
		_set_rect(trio[0], Rect2(ipos, slot))
		var ilabel : Label = trio[2]
		ilabel.position = ipos + Vector2(0, slot.y - 30)
		ilabel.size = Vector2(slot.x, 28)
	_set_rect(panels["deck_btn_o"], Rect2(_opp_icon_pos(1), slot))
	_set_rect(panels["osealed_btn"], Rect2(_opp_icon_pos(0), slot))
	# Cards sealed (and cards leaving a sealed area) fly to / from the sealed icons, not the
	# hidden zone panels.
	for sp in [["PlayerZones/PlayerSealed", Rect2(sealed_pos, slot)], ["OpponentZones/OpponentSealed", Rect2(_opp_icon_pos(0), slot)]]:
		var spanel = game.get_node_or_null(sp[0])
		if spanel != null and "center_override" in spanel:
			spanel.center_override = (sp[1] as Rect2).get_center()
	# Asterisk (extra cards) icons: yours just above your sealed icon, theirs left of their hand icon.
	_set_rect(star_buttons[0], Rect2(Vector2(sealed_pos.x, bottom_y - slot.y), slot))
	_set_rect(star_buttons[1], Rect2(_opp_hand_icon_pos() - Vector2(8.0 + slot.x, 0.0), slot))

	# Menu button: dead center of the top bar, on the clock row between the two timers.
	# A tall rectangle filling the gap between the two turn markers, top edge to stage.
	menu_button.position = Vector2(W / 2.0 - 30.0, 2.0)
	menu_button.size = Vector2(60, top_h + 32.0 - 2.0) # runs down to the bottom of the player name text
	menu_button.add_theme_font_size_override("font_size", 34)
	# Keep the "=" in the lower part of the rectangle, clear of a phone's status bar / camera cutout.
	for sb_name in BUTTON_STATES:
		var sb := StyleBoxFlat.new()
		sb.bg_color = Color(0.22, 0.22, 0.3, 0.9) if sb_name != "pressed" else Color(0.4, 0.4, 0.55, 0.95)
		sb.set_border_width_all(2)
		sb.border_color = Color(1, 1, 1, 0.55)
		sb.set_corner_radius_all(8)
		sb.content_margin_top = 70.0
		sb.content_margin_bottom = 2.0
		menu_button.add_theme_stylebox_override(sb_name, sb)
	menu_panel.position = Vector2(W / 2.0 - 115.0, top_h + 32.0 + 4.0)

func _layout_game_nodes() -> void:
	var g = game
	var vp := Vector2(W, H)

	g.get_node("Background").size = vp
	g.get_node("Background").color = Color(0.09, 0.10, 0.13)
	var bi : TextureRect = g.background_image
	bi.position = Vector2(0, stage_y)
	bi.size = Vector2(W, stage_full_h) # (the gauge / arena strips cover its bottom, as the bar did)
	bi.clip_contents = true
	hide_unused_arena_art()

	for node_path in ["PlayerZones", "OpponentZones", "ExitToMenu", "EmoteButton",
			"PlayerDeck/PlayerCharacterCard", "OpponentDeck/OpponentCharacterCard",
			"PlayerDeck/Discard", "OpponentDeck/Discard"]:
		var n = g.get_node_or_null(node_path)
		if n != null:
			n.visible = false

	# Arena strip: the existing click buttons sit exactly on top of my squares.
	var an : Node2D = g.get_node("ArenaNode")
	an.position = Vector2(0, arena_y)
	var rb : HBoxContainer = g.arena_layout
	rb.add_theme_constant_override("separation", 0)
	rb.custom_minimum_size = Vector2(sq * 9.0, sq)
	for child in rb.get_children():
		child.custom_minimum_size = Vector2(sq, sq)
		child.get_node("Button").custom_minimum_size = Vector2(sq, sq)
		# Selectable-space highlight: a yellow outline with a faint fill instead of the
		# stock opaque yellow square (which made the whole arena look solid yellow).
		var sel_btn : TextureButton = child.get_node("Button")
		sel_btn.texture_normal = null
		sel_btn.texture_hover = null
		sel_btn.texture_pressed = null
		if sel_btn.get_node_or_null("PhoneHighlight") == null:
			var hl := Panel.new()
			hl.name = "PhoneHighlight"
			hl.mouse_filter = Control.MOUSE_FILTER_IGNORE
			hl.set_anchors_preset(Control.PRESET_FULL_RECT)
			var hl_style := StyleBoxFlat.new()
			hl_style.bg_color = Color(1.0, 0.9, 0.2, 0.14)
			hl_style.border_color = Color(1.0, 0.9, 0.2, 1.0)
			hl_style.set_border_width_all(3)
			hl.add_theme_stylebox_override("panel", hl_style)
			sel_btn.add_child(hl)
	rb.position = Vector2((W - sq * 9.0) / 2.0, (arena_h - sq) / 2.0)
	rb.size = Vector2(sq * 9.0, sq)
	var rl : Control = an.get_node("RowLightningInfoButtons")
	rl.scale = Vector2(0.55, 0.55)
	rl.custom_minimum_size.x = W / 0.55
	rl.size.x = W / 0.55
	rl.position = Vector2(0, arena_h - 2)

	# Characters on the stage.
	_place_main_character(g.get_node("PlayerCharacter"), true)
	_place_main_character(g.get_node("OpponentCharacter"), false)

	# Top bar: life bars (layout depends on whether timers are in use).
	_layout_life()

	# Opponent name / hand / piles (top right of the blue half).
	var name_label : Label = g.opponent_name_label
	name_label.add_theme_font_size_override("font_size", 24)
	name_label.position = Vector2(W - 334, stage_y + 2)
	name_label.size = Vector2(328, 32)
	var thinking : Control = g.get_node("OpponentDeck/ThinkingIndicator")
	thinking.position = Vector2(W / 2.0 + 6, stage_y + stage_h - band_h - 70)
	thinking.scale = Vector2(0.8, 0.8)
	var hand_spawn : Control = g.get_node("OpponentHand/HandSpawn")
	hand_spawn.scale = Vector2(0.4, 0.4)
	hand_spawn.position = _opp_hand_center() - hand_spawn.size * hand_spawn.scale / 2.0
	# The hand count now lives in the top bar.
	g.get_node("OpponentHand/OpponentHandBox").visible = false

	# Player name: top-left, mirroring the opponent's name.
	if player_name_label == null:
		player_name_label = Label.new()
		player_name_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		g.add_child(player_name_label)
	player_name_label.add_theme_font_size_override("font_size", 24)
	player_name_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	player_name_label.position = Vector2(6, stage_y + 2)
	player_name_label.size = Vector2(328, 32)

	# Opponent's deck / discard piles sit with their sealed icon above their gauge.
	var opp_w := _bottom_slot_size().x
	_place_pile(g.get_node("OpponentDeck/DeckButton"), _opp_icon_pos(1), opp_w)
	_place_pile(g.get_node("AllCards/OpponentDiscardButton"), _opp_icon_pos(2), opp_w)
	_place_pile(g.get_node("OpponentDeck/Discard"), _opp_icon_pos(2), opp_w)

	# Player's deck / discard sit in the bottom bar slots.
	var slot := _bottom_slot_size()
	var slot_y := bottom_y + (bottom_h - slot.y) / 2.0
	var discard_pos := Vector2(W - 8 - slot.x, slot_y)
	var deck_pos := Vector2(discard_pos.x - 8 - slot.x, slot_y)
	_place_pile(g.get_node("PlayerDeck/DeckButton"), deck_pos, slot.x)
	_place_pile(g.get_node("AllCards/PlayerDiscardButton"), discard_pos, slot.x)
	_place_pile(g.get_node("PlayerDeck/Discard"), discard_pos, slot.x)

	# Extra-card (buddy) buttons.
	for pair in [["PlayerDeck/PlayerBuddyCharacterCard", Vector2(4, stage_y + stage_full_h * 0.42)],
			["OpponentDeck/OpponentBuddyCharacterCard", Vector2(W - 4 - 66, stage_y + stage_full_h * 0.42)]]:
		var buddy_card = g.get_node_or_null(pair[0])
		if buddy_card != null:
			# The card itself is replaced by an asterisk button: keep it in the tree
			# (the game still toggles/updates it) but invisible and unclickable.
			buddy_card.scale = Vector2(0.26, 0.26)
			buddy_card.position = Vector2(-2000, -2000)
			buddy_card.modulate = Color(1, 1, 1, 0)
	# Asterisk buttons: bottom-left (player) / bottom-right (opponent), just above the boost boxes.
	opp_sealed_button.visible = false # replaced by the opponent sealed icon
	# (vertical positions of the asterisks / overdrive buttons / bonus panels follow
	# the boost boxes: see _update_boost_layout)

	# Strike zones + bonus panels.
	# Strike cards hang from the name labels: their top edge borders the names.
	var center_y := stage_y + 34.0 + CARD_H * CardBase.phone_strike_scale.y / 2.0
	_place_strike_zone(g.get_node("PlayerStrike/StrikeZone"), Vector2(W * 0.25, center_y))
	_place_strike_zone(g.get_node("OpponentStrike/StrikeZone"), Vector2(W * 0.75, center_y))
	for pair in [["PlayerStrike/CharBonusPanel", 6.0], ["OpponentStrike/CharBonusPanel", W / 2.0 + 6.0]]:
		var bp : Control = g.get_node(pair[0])
		bp.scale = Vector2.ONE
		# Bonus-effect popup: a dark, cracked block of ice with white text (like the boost boxes).
		bp.add_theme_stylebox_override("panel", StyleBoxEmpty.new())
		if bp.get_node_or_null("Ice") == null: # (the layout can run more than once)
			var ice : Control = load("res://scenes/game/ice_block.gd").new()
			ice.name = "Ice"
			# See-through, so the character sprite behind it stays visible (the text isn't faded).
			ice.modulate.a = 0.88
			bp.add_child(ice)
			bp.move_child(ice, 0)
		var ab : RichTextLabel = bp.get_node("MarginContainer/VBox/AbilityLabel")
		ab.add_theme_color_override("default_color", Color.WHITE)
		# Same footprint as a collapsed boost window: the title and the game's own bullet
		# list are hidden, and a single-line summary of the effects takes their place.
		bp.get_node("MarginContainer/VBox/UniqueLabel").visible = false
		ab.visible = false
		var mc : MarginContainer = bp.get_node("MarginContainer")
		for side in ["margin_left", "margin_right"]:
			mc.add_theme_constant_override(side, 8)
		for side in ["margin_top", "margin_bottom"]:
			mc.add_theme_constant_override(side, 3)
		# (The layout runs again when the screen size changes, e.g. on the phone; the label must
		# only be made once, or a second, empty one adds a blank line under the text.)
		if bp.get_node_or_null("MarginContainer/VBox/BonusText") != null:
			bp.custom_minimum_size = Vector2(W / 2.0 - 8.0, 39.0)
			continue
		var bt := Label.new()
		bt.name = "BonusText"
		bt.add_theme_font_size_override("font_size", BONUS_FONT_MAX)
		bt.add_theme_color_override("font_color", Color.WHITE)
		bt.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
		bt.add_theme_constant_override("outline_size", 6)
		bt.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		bt.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		# (If the box ever comes out taller than its text, the text stays centered in it.)
		bt.size_flags_vertical = Control.SIZE_EXPAND_FILL
		bt.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		bt.custom_minimum_size = Vector2(W / 2.0 - 8.0 - 16.0, 0.0)
		bp.get_node("MarginContainer/VBox").add_child(bt)
		bp.custom_minimum_size = Vector2(W / 2.0 - 8.0, 39.0)

	# Boost windows: no title; hidden while they have no text, growing upward as
	# boost text is added (see _update_boost_layout).
	var zone_y := stage_y + stage_h - band_h
	var zone_w := W / 2.0 - 8.0
	for pair in [["PlayerBoostZone", 4.0], ["OpponentBoostZone", W / 2.0 + 4.0]]:
		var zone = g.get_node(pair[0])
		zone.fill_mode = false
		zone.max_effects_height = stage_full_h * 0.4
		zone.scale = Vector2.ONE
		var om : MarginContainer = zone.get_node("OuterMargin")
		om.custom_minimum_size = Vector2(zone_w, 0)
		om.size = Vector2(zone_w, 0)
		# The tap-target button's texture size must not set the box's minimum height.
		om.get_node("Focus").ignore_texture_size = true
		# (no "BOOSTS" title: the box only shows while there is boost text in it)
		zone.get_node("OuterMargin/BoostPanel/InnerMargin/BoostVBox/BoostLabel").visible = false
		var fx : RichTextLabel = zone.get_node("OuterMargin/BoostPanel/InnerMargin/BoostVBox/BoostEffects")
		for font_key in ["normal_font_size", "bold_font_size", "italics_font_size", "bold_italics_font_size", "mono_font_size"]:
			fx.add_theme_font_size_override(font_key, 25)
		zone._update_effects_height()
		# Wood / embers / fire backdrop behind the text; the stock panel look goes away.
		zone.get_node("OuterMargin/BoostPanel").add_theme_stylebox_override("panel", StyleBoxEmpty.new())
		if zone.get_node_or_null("BoostFire") == null: # (the layout can run more than once)
			var fire : Control = load("res://scenes/game/boost_fire.gd").new()
			fire.name = "BoostFire"
			zone.add_child(fire)
			zone.move_child(fire, 0)
		# Outlined text stays readable over the wood and flames.
		fx.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.95))
		fx.add_theme_constant_override("outline_size", 6)
	var pbi = g.get_node_or_null("BoostInfoContainer")
	if pbi != null:
		pbi.position = Vector2(6, zone_y - 44)

	# Action menu (mulligan / choose an action): sits directly above the character
	# ability box at the bottom; _place_action_menu keeps it there as it resizes.
	var amc : Control = g.action_menu_container
	amc.scale = Vector2(0.72, 0.72)
	amc.z_index = 80 # always above popups, previews and everything else
	_place_action_menu()

	# Misc buttons / labels.
	g.choice_popout_button.scale = Vector2(0.8, 0.8)
	g.choice_popout_button.position = Vector2(W / 2.0 - 106, stage_y + stage_h - band_h - 110)
	g.choice_popout_button.z_index = 12
	g.observer_next_button.scale = Vector2(0.7, 0.7)
	g.observer_next_button.position = Vector2(W - 150, stage_y + 150)
	g.observer_play_to_live_button.scale = Vector2(0.7, 0.7)
	g.observer_play_to_live_button.position = Vector2(W - 150, stage_y + 200)
	g.game_over_label.position = Vector2(W / 2.0 - 114, stage_y + stage_full_h * 0.4)
	g.game_over_label.z_index = 50

	# Full-screen dialogs.
	for dlg_name in ["CombatLog", "EmoteDialog", "ModalDialog"]:
		var dlg : Control = g.get_node_or_null(dlg_name)
		if dlg != null:
			dlg.offset_right = W
			dlg.offset_bottom = H
	if g.rotation_layout_overlay:
		g.rotation_layout_overlay.size = vp

	if save_replay_menu_button != null:
		save_replay_menu_button.visible = g.replay_saving_enabled
	for b in menu_panel.get_child(0).get_children():
		if b.has_meta("hide_in_observer"):
			b.visible = not g.observer_mode

var _last_timers_enabled = null

# The enforce-timer setting arrives with the game start message (after the
# initial layout), so watch for it changing.
# Slot 0 = sealed, 1 = deck, 2 = discard (rightmost): the opponent's icon row sits
# just above their gauge, at the right edge of the stage.
# --------------------------------------------------------------------------
# Phone controls: the "dynamic island" (the character-ability box turns into
# cancel / confirm buttons whenever the game is waiting for a confirmation).
# --------------------------------------------------------------------------
var island_root : Control
var island_red : Button
var island_green : Button
var island_tab : PanelContainer
var island_tab_label : Label
var island_rect : Rect2
var _island_vis : float = 0.0
var _island_split : float = 0.5 # fraction of the width taken by the red box
var _island_want : bool = false
var _island_split_target : float = -1.0
var _island_title : String = ""
var _island_vis_tween : Tween
var _island_split_tween : Tween
var _menu_sig : String = ""

func _island_button(txt : String, col : Color) -> Button:
	var b := Button.new()
	b.text = txt
	b.focus_mode = Control.FOCUS_NONE
	_style_island_button(b, col)
	for c in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color", "font_outline_color"]:
		b.add_theme_color_override(c, Color.WHITE)
	b.add_theme_constant_override("outline_size", 8) # extra weight
	b.clip_text = true
	# A glossy highlight over the top of the button.
	var gloss := Panel.new()
	gloss.name = "Gloss"
	gloss.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var gsb := StyleBoxFlat.new()
	gsb.bg_color = Color(1, 1, 1, 0.16)
	gsb.corner_radius_top_left = 12
	gsb.corner_radius_top_right = 12
	gloss.add_theme_stylebox_override("panel", gsb)
	b.add_child(gloss)
	gloss.anchor_right = 1.0
	gloss.anchor_bottom = 0.45
	gloss.offset_left = 4
	gloss.offset_top = 3
	gloss.offset_right = -4
	return b

func _build_island() -> void:
	island_root = Control.new()
	island_root.z_index = 70
	island_root.visible = false
	island_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	game.add_child(island_root)
	island_red = _island_button("X", Color(0.78, 0.14, 0.16))
	island_green = _island_button("O", Color(0.16, 0.62, 0.26))
	island_red.pressed.connect(func(): _island_press(false))
	island_green.pressed.connect(func(): _island_press(true))
	island_root.add_child(island_red)
	island_root.add_child(island_green)
	# Effect options: the island's own row can split into a third button (island_b3), and a second
	# row of up to three (island_x3 / x4 / x5) hangs above it. Each extra button presses the option
	# it was last laid out for (its "choice_idx" meta, see _update_choice_buttons).
	island_b3 = _island_button("", _CHOICE_COLORS[2])
	island_x3 = _island_button("", _CHOICE_COLORS[3])
	island_x4 = _island_button("", _CHOICE_COLORS[4])
	island_x5 = _island_button("", _CHOICE_COLORS[5])
	for xb in [island_b3, island_x3, island_x4, island_x5]:
		xb.visible = false
		var xb_ref : Button = xb
		xb.pressed.connect(func():
			var ci := int(xb_ref.get_meta("choice_idx", -1))
			if ci >= 0:
				_choice_press(ci))
		island_root.add_child(xb)
	_island_sparkle = load("res://scenes/game/island_sparkle.gd").new()
	island_tab = PanelContainer.new()
	island_tab.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var tsb := StyleBoxFlat.new()
	tsb.bg_color = Color(0.08, 0.09, 0.14, 0.96)
	tsb.border_color = Color(1, 1, 1, 0.55)
	tsb.set_border_width_all(2)
	tsb.border_width_bottom = 0
	tsb.corner_radius_top_left = 10
	tsb.corner_radius_top_right = 10
	tsb.content_margin_left = 14
	tsb.content_margin_right = 14
	tsb.content_margin_top = 3
	tsb.content_margin_bottom = 3
	island_tab.add_theme_stylebox_override("panel", tsb)
	island_tab_label = Label.new()
	island_tab_label.add_theme_font_size_override("font_size", 22)
	island_tab_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	island_tab_label.clip_text = true
	island_tab.add_child(island_tab_label)
	island_root.add_child(island_tab)
	island_root.add_child(_island_sparkle) # (last: drawn over the buttons)
	_layout_island()

func _layout_island() -> void:
	if island_root == null:
		return
	island_root.position = island_rect.position
	island_root.size = island_rect.size
	var fs := int(island_rect.size.y * 0.75)
	island_red.add_theme_font_size_override("font_size", fs)
	island_green.add_theme_font_size_override("font_size", fs)
	if _island_sparkle != null:
		_island_sparkle.position = Vector2(-24, -24)
		_island_sparkle.size = island_rect.size + Vector2(48, 48)
		_island_sparkle.inner = Rect2(Vector2(24, 24), island_rect.size)
	_apply_island()

func _apply_island() -> void:
	if island_root == null:
		return
	var w := island_rect.size.x
	var h := island_rect.size.y
	island_root.visible = _island_vis > 0.01
	island_root.modulate.a = _island_vis
	var cols := _choice_cols(_choice_n) if _choice_mode else 2
	var two_rows : bool = _choice_mode and _choice_n > cols
	if _choice_mode and cols == 3:
		# Three options to a row: the island splits into thirds.
		var bottom : Array = [island_red, island_green, island_b3]
		for k in range(3):
			var cb : Button = bottom[k]
			cb.visible = true
			cb.position = Vector2(w * k / 3.0, 0.0)
			cb.size = Vector2(maxf(w / 3.0 - (3.0 if k < 2 else 0.0), 0.0), h)
	else:
		var rw := w * _island_split
		island_red.visible = _island_split > 0.01
		island_red.position = Vector2.ZERO
		island_red.size = Vector2(maxf(rw - (3.0 if _island_split < 0.99 else 0.0), 0.0), h)
		island_green.visible = _island_split < 0.99
		island_green.position = Vector2(rw, 0.0)
		island_green.size = Vector2(maxf(w - rw, 0.0), h)
		island_b3.visible = false
	var th := island_tab.size.y
	var extra_h : float = (h + 4.0) if two_rows else 0.0
	if _range_rows > 0:
		# (naming a range: the grid of buttons takes the island's place)
		for nb in [island_red, island_green, island_b3]:
			nb.visible = false
		extra_h = (h + 4.0) * (_range_rows - 1)
	# The second row, above the island: as many columns as the island's row (an unused slot is an
	# inert grey "-").
	var top : Array = [island_x3, island_x4, island_x5]
	for k in range(3):
		var tb : Button = top[k]
		tb.visible = two_rows and k < cols
		tb.position = Vector2(w * k / float(cols), -h - 4.0)
		tb.size = Vector2(maxf(w / float(cols) - (3.0 if k < cols - 1 else 0.0), 0.0), h)
	# The label tab rests right on the top edge of the bar's border below it (no gap).
	island_tab.position = Vector2((w - island_tab.size.x) / 2.0, -th - extra_h + (1.0 - _island_vis) * (th + extra_h))
	ability_label.visible = _island_vis < 0.05
	# (picking a strike card with options for the attack: X, the options, then O, in one row)
	if _sopt_n > 0 and not _choice_mode and _range_rows == 0:
		var ocols := _sopt_n + 2
		var cw := w / float(ocols)
		island_red.visible = true
		island_red.position = Vector2.ZERO
		island_red.size = Vector2(cw - 3.0, h)
		for k in range(_sopt_btns.size()):
			var sb2 : Button = _sopt_btns[k]
			sb2.visible = k < _sopt_n
			sb2.position = Vector2(cw * (k + 1), 0.0)
			sb2.size = Vector2(cw - 3.0, h)
		island_green.visible = true
		island_green.position = Vector2(cw * (ocols - 1), 0.0)
		island_green.size = Vector2(cw, h)
	else:
		for sb3 in _sopt_btns:
			sb3.visible = false

# What the game is currently asking for, as an OK / Cancel pair (or {} if nothing).
var island_b3 : Button # (the island's third button, when it splits in three)
var island_x3 : Button
var island_x4 : Button
var island_x5 : Button
var _island_sparkle : Control
var _choice_mode : bool = false
var _choice_n : int = 0
var _choice_key : String = ""
const _CHOICE_COLORS := [Color(0.15, 0.40, 0.80), Color(0.55, 0.30, 0.78), Color(0.88, 0.60, 0.10),
		Color(0.40, 0.48, 0.60), Color(0.10, 0.56, 0.52), Color(0.78, 0.26, 0.46)]
const _CHOICE_FILLER_COLOR := Color(0.45, 0.47, 0.52)
# The most effect options shown as island buttons (two rows of three); more keep the popup.
const MAX_ISLAND_CHOICES := 6

# Buttons to a row for `n` options: 2 and 4 options pair up (one row / two rows of two); 3, 5 and 6
# go three to a row (5: the last slot is an inert grey "-").
static func _choice_cols(n : int) -> int:
	return 2 if n <= 2 or n == 4 else 3

# "Select which effect to resolve first" with 2-6 options: they become island buttons
# (no popup). Returns the option count, or 0 when this doesn't apply (7+ keeps the popup).
func _choice_count() -> int:
	if _topdeck_picking():
		# A top-of-deck card is selected: its options (Boost / Strike / Pass...) are the buttons.
		if game.selected_cards.size() != 1:
			return 0
		var opts := _topdeck_options()
		return opts.size() if opts.size() >= 2 and opts.size() <= MAX_ISLAND_CHOICES else 0
	var n := _order_choice_count()
	if n > 0:
		return n
	# Any other effect choice with 2-6 options (Possession: Draw 1 / Advance 2, Unholy Diver:
	# Boost and Sustain / Pass...) too, unless it's a movement choice (tap a highlighted
	# space) or a revealed-card pick (tap the card): those have their own controls.
	var g = game
	if g.observer_mode or g.ui_state != g.UIState.UIState_MakeChoice:
		return 0
	if not g.action_menu_container.visible or not g.action_menu.visible:
		return 0
	var di = g.game_wrapper.get_decision_info()
	if _is_reading_choice(di):
		# The opponent's Reading named a card in your hand: Strike with it / EX Strike with it
		# (/ with an Overload) as island buttons too.
		n = g.current_action_menu_choices.size()
		return n if n >= 2 and n <= MAX_ISLAND_CHOICES else 0
	if di == null or di.type != Enums.DecisionType.DecisionType_EffectChoice:
		return 0
	if not _gauge_pass_info().is_empty():
		return 0 # (a plain O / X: "Add X to Gauge?")
	n = g.current_action_menu_choices.size()
	if n < 2 or n > MAX_ISLAND_CHOICES:
		return 0
	if not _move_choice_map().is_empty() or not _reveal_pick_info().is_empty():
		return 0
	return n

# Your forced strike after the opponent's Reading named a card in your hand.
func _is_reading_choice(di) -> bool:
	if di == null or di.type != Enums.DecisionType.DecisionType_ChooseSimultaneousEffect or not (di.choice is Array):
		return false
	if di.choice.is_empty():
		return false
	for e in di.choice:
		if not (e is Dictionary) or str(e.get("effect_type", "")) != "strike_response_reading":
			return false
	return true

# An effect choice that is just "do this" or Pass (a "you may"): the island asks it as a question
# ("Add X to Gauge?", "Draw 1?") with its green O (do it) and red X (pass). Returns
# {ok, cancel, title} or {}.
func _gauge_pass_info() -> Dictionary:
	var gp := _gauge_only_pass_info()
	if not gp.is_empty():
		return gp
	var g = game
	if g.observer_mode or g.ui_state != g.UIState.UIState_MakeChoice or not g.action_menu_container.visible:
		return {}
	var di = g.game_wrapper.get_decision_info()
	if di == null or di.type != Enums.DecisionType.DecisionType_EffectChoice or not (di.choice is Array):
		return {}
	var choices : Array = g.current_action_menu_choices
	if choices.size() != 2 or di.choice.size() != 2:
		return {}
	if _order_choice_count() > 0 or not _reveal_pick_info().is_empty():
		return {}
	var pass_i := -1
	var do_i := -1
	for i in range(2):
		var e = di.choice[i]
		if not (e is Dictionary):
			return {}
		if str(e.get("effect_type", "")) == "pass" and not e.has("and"):
			pass_i = i
		else:
			do_i = i
	if pass_i < 0 or do_i < 0 or bool(choices[do_i].get("disabled", false)):
		return {}
	# (a move or Pass, "Retreat 0-1": picked by tapping a space instead, see _move_choice_map)
	if _move_choice_map().get("pass_on_space", false):
		return {}
	return {"ok": do_i, "cancel": pass_i, "title": _as_question(_choice_clean(str(choices[do_i].get("text", ""))))}

# An option's text as a yes / no question: "draw 1." -> "Draw 1?"
func _as_question(t : String) -> String:
	t = t.strip_edges()
	while t.ends_with(".") or t.ends_with("?") or t.ends_with(":"):
		t = t.substr(0, t.length() - 1).strip_edges()
	if t == "":
		return "Do this?"
	return t.substr(0, 1).to_upper() + t.substr(1) + "?"

# The "add a card to Gauge" or Pass case of _gauge_pass_info, asked as "Add X to Gauge?".
func _gauge_only_pass_info() -> Dictionary:
	var g = game
	if g.observer_mode or g.ui_state != g.UIState.UIState_MakeChoice:
		return {}
	if not g.action_menu_container.visible:
		return {}
	var di = g.game_wrapper.get_decision_info()
	if di == null or di.type != Enums.DecisionType.DecisionType_EffectChoice or not (di.choice is Array):
		return {}
	var choices : Array = g.current_action_menu_choices
	if choices.size() != 2 or di.choice.size() != 2:
		return {}
	var pass_i := -1
	var gauge_i := -1
	for i in range(2):
		var e = di.choice[i]
		if not (e is Dictionary):
			return {}
		if str(e.get("effect_type", "")) == "pass":
			pass_i = i
		elif _choice_clean(str(choices[i].get("text", ""))).to_lower().contains("to gauge") and not e.has("and"):
			gauge_i = i
	if pass_i < 0 or gauge_i < 0:
		return {}
	# What is added: the card the option names, else the card the choice comes from.
	var what := ""
	var e2 : Dictionary = di.choice[gauge_i]
	if e2.has("card_name"):
		what = str(e2["card_name"])
	# (adding the attack to Gauge after the strike, e.g. Iaquis's Dragon's Force: name the attack,
	# not the transform the choice comes from)
	if what == "" and str(e2.get("effect_type", "")) in ["add_strike_to_gauge_after_cleanup", "add_strike_to_gauge"]:
		var an := _strike_card_name(0)
		if an != "your attack":
			what = an
	if what == "":
		var m := RegEx.create_from_string("(?i)^add (.+?) to gauge").search(_choice_clean(str(choices[gauge_i].get("text", ""))))
		if m != null and not (m.get_string(1).to_lower() in ["card", "this", "this card", "it", "the card"]):
			what = m.get_string(1)
	if what == "" and di.choice_card_id >= 0:
		var lc = g.game_wrapper.get_card_database().get_card(di.choice_card_id)
		if lc != null:
			what = str(lc.definition.get("display_name", ""))
	if what == "":
		what = "this card"
	# A boost adding itself to Gauge ("you may add this to Gauge" on Defend Command, whose card
	# is Chain of Chiron): it is named by its boost name.
	if str(e2.get("effect_type", "")).begins_with("add_boost_to_gauge"):
		var bn := _boost_name_for_card(what, di.choice_card_id)
		if bn != "":
			what = bn
	return {"ok": gauge_i, "cancel": pass_i, "title": "Add %s to Gauge?" % what}

# The boost name of the card called `card_name` (the card `card_id` if it is that card, else one of
# your boosts in play by that name); "" when not found.
func _boost_name_for_card(card_name : String, card_id : int) -> String:
	var db = game.game_wrapper.get_card_database()
	if card_id >= 0:
		var lc = db.get_card(card_id)
		if lc != null and (card_name == "this card" or str(lc.definition.get("display_name", "")) == card_name):
			return str(lc.definition.get("boost", {}).get("display_name", ""))
	var lg = _local_game()
	if lg == null:
		return ""
	var pl = lg._get_player(Enums.PlayerId.PlayerId_Player)
	if pl == null:
		return ""
	for b in pl.continuous_boosts:
		if str(b.definition.get("display_name", "")) == card_name:
			return str(b.definition.get("boost", {}).get("display_name", ""))
	return ""

# "Select which effect to resolve first" prompts only (2-6 options).
func _order_choice_count() -> int:
	var g = game
	if g.observer_mode or g.ui_state != g.UIState.UIState_MakeChoice:
		return 0
	if not g.action_menu_container.visible or not g.action_menu.visible:
		return 0
	if g.action_menu.instructions_label.text.findn("resolve first") == -1:
		return 0
	var n : int = g.current_action_menu_choices.size()
	return n if n >= 2 and n <= MAX_ISLAND_CHOICES else 0

func _choice_press(i : int) -> void:
	if _choice_count() <= i:
		return
	if _topdeck_picking():
		var opt : Dictionary = _topdeck_options()[i]
		if int(opt["ok"]) >= 0:
			game._on_instructions_ok_button_pressed(int(opt["ok"]))
		else:
			game._on_instructions_cancel_button_pressed()
		return
	game.action_menu._on_choice_pressed(i)

# The island's buttons in choice mode: [{text, disabled}].
func _island_choice_list() -> Array:
	if _topdeck_picking():
		return _topdeck_options()
	return game.current_action_menu_choices

func _choice_clean(t : String) -> String:
	t = t.replace("[lb]", "@@LB@@").replace("[rb]", "@@RB@@")
	var re := RegEx.new()
	re.compile("\\[[^\\]]*\\]")
	t = re.sub(t, "", true).strip_edges()
	return t.replace("@@LB@@", "[").replace("@@RB@@", "]").replace("\n", " ")

func _style_island_button(b : Button, col : Color) -> void:
	# Rounded, with a bright rim, a darker base edge and a soft drop shadow; pressing pushes
	# the button down (a smaller shadow, darker face).
	for st in ["normal", "hover", "pressed", "disabled", "focus"]:
		var sb := StyleBoxFlat.new()
		var face : Color = col.lightened(0.15) if st == "hover" else (col.darkened(0.2) if st == "pressed" else col)
		sb.bg_color = face
		sb.set_corner_radius_all(14)
		sb.border_color = face.lightened(0.45)
		sb.set_border_width_all(2)
		sb.border_width_bottom = 5
		sb.border_color = face.lightened(0.4)
		sb.shadow_color = Color(0, 0, 0, 0.45)
		sb.shadow_size = 3 if st == "pressed" else 7
		sb.shadow_offset = Vector2(0, 1 if st == "pressed" else 3)
		b.add_theme_stylebox_override(st, sb)

# Wraps (by hand, so the button can't grow) and sizes the text to fit its button.
func _set_choice_button(b : Button, txt : String, bw : float, bh : float, col : Color, disabled : bool) -> void:
	_style_island_button(b, col)
	var font : Font = b.get_theme_font("font")
	var fs := 22
	var wrapped := txt
	while fs >= 11:
		var lines : Array[String] = []
		var cur := ""
		for word in txt.split(" ", false):
			var trial : String = word if cur == "" else cur + " " + word
			if cur != "" and font.get_string_size(trial, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x > bw - 16.0:
				lines.append(cur)
				cur = word
			else:
				cur = trial
		lines.append(cur)
		wrapped = "\n".join(lines)
		if float(lines.size()) * float(fs) * 1.25 <= bh - 8.0:
			break
		fs -= 1
	b.autowrap_mode = TextServer.AUTOWRAP_OFF
	b.clip_text = true
	b.add_theme_constant_override("outline_size", 0)
	b.add_theme_font_size_override("font_size", fs)
	b.text = wrapped
	b.disabled = disabled

# ---- Spending Life as Force ----------------------------------------------------------------------
# Paying Force where Life can be spent too: instead of the popup's number picker, the island asks
# "Spend up to X Life as Force?" with a button per amount (see _life_force_picks).
const LIFE_FORCE_MAX_BUTTONS := 8

func _life_force_values() -> Array:
	var g = game
	if g.observer_mode or g.ui_state != g.UIState.UIState_SelectCards or not g.can_spend_life_for_force or g.can_seal_for_force:
		return []
	if not (g.ui_sub_state in [g.UISubState.UISubState_SelectCards_MoveActionGenerateForce, g.UISubState.UISubState_SelectCards_CharacterAction_Force,
			g.UISubState.UISubState_SelectCards_ForceForBoost, g.UISubState.UISubState_SelectCards_ForceForChange,
			g.UISubState.UISubState_SelectCards_ForceForArmor, g.UISubState.UISubState_SelectCards_ForceForEffect]):
		return []
	var am : ActionMenu = g.action_menu
	if not g.action_menu_container.visible or not am.number_panel.visible:
		return []
	var step := maxi(int(g.game_wrapper.get_life_for_force_amount(Enums.PlayerId.PlayerId_Player)), 1)
	var out : Array = []
	var v := int(am.number_panel_min)
	while v <= int(am.number_panel_max) and out.size() < LIFE_FORCE_MAX_BUTTONS:
		out.append(v)
		v += step
	return out if out.size() >= 2 else []

# The island's number buttons for it (like the range / draw counts): 0 to the most Life you may
# spend; a tap pays with it (and the cards picked for the rest), so amounts that can't pay yet are
# dimmed. A Cancel the popup offers comes last.
func _life_force_picks() -> Array:
	var vals := _life_force_values()
	if vals.is_empty():
		return []
	var g = game
	var am : ActionMenu = g.action_menu
	var keep := int(am.number_panel_current_number)
	var out : Array = []
	for v in vals:
		am.number_panel_current_number = int(v)
		out.append({"text": str(v), "idx": -1, "life": int(v), "disabled": not g.can_press_ok()})
	am.number_panel_current_number = keep
	var choices : Array = g.current_action_menu_choices
	for i in range(choices.size()):
		var t := str(choices[i].get("text", ""))
		if t.begins_with("Cancel") or t == "Pass":
			out.append({"text": t, "idx": -1, "action_i": i, "disabled": false})
			break
	return out

func _life_force_title() -> String:
	var vals := _life_force_values()
	if vals.is_empty():
		return ""
	return "Spend up to %d Life as Force?" % int(vals[vals.size() - 1])

# ---- Naming a number (Intimidate: "name a Range") -------------------------------------------------
# The island turns into rows of four buttons, one per option ("Range 0" ... "Range 9", then the
# game's extra options such as "Range X"), up to 12 (three rows); the bottom row sits on the island,
# the others above it.
const RANGE_GRID_COLS := 4
const RANGE_GRID_MAX := 12
var _range_btns : Array = []
var _range_key : String = ""
var _range_rows : int = 0

# An effect choice that is "how many" (Saikyo Haraigoshi, Gyro Chain Gash, Neck Snapper: discard 1,
# 2 or 3 random cards, or Pass; Gohadoken, Blood for Blood...: spend 1-5 life, or Pass): one number
# button per count that can happen now (life: only what you can spend and stay above 0), Pass as
# "0". [{text, idx}] in the number grid's format; [] when it isn't one.
const COUNT_CHOICE_TITLES := {"discard_random": "Choose how many cards to discard", "spend_life": ""}

func _count_picks() -> Array:
	var g = game
	if g.observer_mode or g.ui_state != g.UIState.UIState_MakeChoice:
		return []
	if not g.action_menu_container.visible or not g.action_menu.visible:
		return []
	var di = g.game_wrapper.get_decision_info()
	if di == null or di.type != Enums.DecisionType.DecisionType_EffectChoice or not (di.choice is Array):
		return []
	if _order_choice_count() > 0:
		return []
	var pass_i := -1
	var et := ""
	var counts : Array = [] # [amount, choice index]
	for i in range(di.choice.size()):
		var e = di.choice[i]
		if not (e is Dictionary):
			return []
		var t := str(e.get("effect_type", ""))
		if t == "pass" and not e.has("and"):
			pass_i = i
			continue
		if et == "":
			et = t
		elif t != et:
			return []
		var amt = e.get("amount", null)
		if not (amt is int or amt is float):
			return []
		counts.append([int(amt), i])
	if pass_i < 0 or counts.is_empty() or not COUNT_CHOICE_TITLES.has(et):
		return []
	counts.sort_custom(func(a, b): return int(a[0]) < int(b[0]))
	var out : Array = [{"text": "0", "idx": pass_i}]
	for c in counts:
		if g.game_wrapper.is_choice_option_available(Enums.PlayerId.PlayerId_Player, di.choice[int(c[1])]):
			out.append({"text": str(c[0]), "idx": int(c[1])})
	return out if out.size() >= 2 else []

func _count_choice_title() -> String:
	if _count_picks().is_empty():
		return ""
	var di = game.game_wrapper.get_decision_info()
	for e in di.choice:
		var t := str(e.get("effect_type", ""))
		if t == "spend_life":
			return _spend_life_title(di)
		if COUNT_CHOICE_TITLES.has(t):
			return COUNT_CHOICE_TITLES[t]
	return "Choose how many"

# A spend-life choice asked as a question, from its smallest option's wording: "Spend 1 life, Draw 1"
# (of 1-5) -> "Spend life to draw 1 for each?"; one option, "Spend 2 life, Draw 1" -> "Spend 2 life
# to draw 1?".
func _spend_life_title(di) -> String:
	var choices : Array = game.current_action_menu_choices
	var best := -1
	var n := 0
	for i in range(di.choice.size()):
		var e = di.choice[i]
		if str(e.get("effect_type", "")) != "spend_life":
			continue
		n += 1
		if best < 0 or int(e.get("amount", 0)) < int(di.choice[best].get("amount", 0)):
			best = i
	if best < 0:
		return "Spend how much life?"
	var amt := int(di.choice[best].get("amount", 0))
	var txt := _choice_clean(str(choices[best].get("text", ""))) if best < choices.size() else ""
	var re := RegEx.create_from_string("(?i)^spend\\s+\\d+\\s+life\\s*[,:;.]?\\s*(and\\s+|then\\s+)?")
	var rest := re.sub(txt, "").strip_edges()
	while rest.ends_with("."):
		rest = rest.substr(0, rest.length() - 1).strip_edges()
	if rest == "":
		return "Spend how much life?" if n > 1 else "Spend %d life?" % amt
	var joiner := "for" if rest.begins_with("+") else "to"
	var body := rest if rest.begins_with("+") else rest.substr(0, 1).to_lower() + rest.substr(1)
	if n > 1:
		var each := (" each" if joiner == "for" else " for each") if amt == 1 else ""
		return "Spend life %s %s%s?" % [joiner, body, each]
	return "Spend %d life %s %s?" % [amt, joiner, body]

# The options as [{text, idx}] ([] when not naming a number, or too many to show).
func _range_picks() -> Array:
	var cp := _count_picks()
	if not cp.is_empty():
		return cp
	var lp := _life_force_picks()
	if not lp.is_empty():
		return lp
	var g = game
	if g.observer_mode or g.ui_state != g.UIState.UIState_MakeChoice \
			or g.ui_sub_state != g.UISubState.UISubState_PickNumberFromRange:
		return []
	var di = g.game_wrapper.get_decision_info()
	if di == null or di.type != Enums.DecisionType.DecisionType_PickNumberFromRange or not (di.choice is Array):
		return []
	var n : int = di.choice.size()
	if n < 2 or n > RANGE_GRID_MAX:
		return []
	var what := str(di.effect_type).to_lower()
	var prefix := "Range " if what.contains("range") else ("Speed " if what.contains("speed") else "")
	var extras : Array = di.valid_zones if di.valid_zones is Array else []
	var lo := int(di.amount_min)
	var out : Array = []
	for i in range(n):
		var num := lo + i
		var txt := "%s%d" % [prefix, num]
		if num > int(di.amount):
			var k := num - int(di.amount) - 1
			txt = str(extras[k]) if k < extras.size() else str(num)
		out.append({"text": txt, "idx": i})
	return out

func _update_range_grid() -> bool:
	var picks := _range_picks()
	if picks.is_empty():
		if _range_rows > 0:
			_range_rows = 0
			_range_key = ""
			for b in _range_btns:
				b.visible = false
			_layout_island()
		return false
	var key := JSON.stringify(picks) + "|" + str(island_rect.size)
	_choice_mode = false
	_choice_n = 0
	if key == _range_key:
		return true
	_range_key = key
	while _range_btns.size() < picks.size():
		var nb := _island_button("", _CHOICE_COLORS[0])
		var ref_b : Button = nb
		nb.pressed.connect(func():
			if _range_picks().is_empty():
				return
			var g = game
			if int(ref_b.get_meta("life", -1)) >= 0:
				# (Life spent as Force: pay with it now)
				var am : ActionMenu = g.action_menu
				am.number_panel_current_number = int(ref_b.get_meta("life", 0))
				am._on_number_picker_update()
				if g.can_press_ok():
					g._on_instructions_ok_button_pressed(0)
				return
			var ai := int(ref_b.get_meta("action_i", -1))
			if ai >= 0:
				if ai < g.current_action_menu_choices.size():
					g.current_action_menu_choices[ai]["action"].call()
				return
			var ci := int(ref_b.get_meta("choice_idx", -1))
			if ci >= 0:
				g._on_choice_pressed(ci))
		island_root.add_child(nb)
		island_root.move_child(nb, island_root.get_child_count() - 3) # (under the tab and the sparkle)
		_range_btns.append(nb)
	var w := island_rect.size.x
	var h := island_rect.size.y
	var bw := w / float(RANGE_GRID_COLS) - 3.0
	_range_rows = int(ceil(picks.size() / float(RANGE_GRID_COLS)))
	for i in range(_range_btns.size()):
		var b : Button = _range_btns[i]
		if i >= picks.size():
			b.visible = false
			continue
		var row : int = floori(i / float(RANGE_GRID_COLS)) # (0: the island's own row, then upward)
		var col := i % RANGE_GRID_COLS
		b.visible = true
		b.position = Vector2(w * col / float(RANGE_GRID_COLS), -row * (h + 4.0))
		b.size = Vector2(maxf(w / float(RANGE_GRID_COLS) - (3.0 if col < RANGE_GRID_COLS - 1 else 0.0), 0.0), h)
		b.set_meta("choice_idx", int(picks[i]["idx"]))
		b.set_meta("life", int(picks[i].get("life", -1)))
		b.set_meta("action_i", int(picks[i].get("action_i", -1)))
		var cancel_pick : bool = picks[i].has("action_i")
		var ptxt := str(picks[i]["text"])
		_set_choice_button(b, ptxt, bw, h,
				Color(0.78, 0.14, 0.16) if cancel_pick else _CHOICE_COLORS[row % _CHOICE_COLORS.size()], bool(picks[i].get("disabled", false)))
		# "Range 1" is narrow enough for one line: the number still goes under the word, like
		# the other buttons'.
		if RegEx.create_from_string("^(Range|Speed) \\S+$").search(ptxt) != null and not b.text.contains("\n"):
			b.text = ptxt.replace(" ", "\n")
			b.add_theme_font_size_override("font_size", mini(b.get_theme_font_size("font_size"), int((h - 8.0) / 2.5)))
	_apply_island()
	return true

func _update_choice_buttons() -> void:
	if _update_range_grid():
		return
	var n := _choice_count()
	var was := _choice_mode
	_choice_mode = n > 0
	_choice_n = n
	if not _choice_mode:
		if was:
			_choice_key = ""
			_style_island_button(island_red, Color(0.78, 0.14, 0.16))
			_style_island_button(island_green, Color(0.16, 0.62, 0.26))
			island_red.text = "X"
			island_green.text = "O"
			island_red.disabled = false
			island_green.disabled = false
			island_red.add_theme_constant_override("outline_size", 8)
			island_green.add_theme_constant_override("outline_size", 8)
			_layout_island()
		return
	var choices : Array = _island_choice_list()
	var texts : Array = []
	for c in choices:
		texts.append(_choice_clean(str(c.get("text", ""))) + ("|d" if c.get("disabled", false) else ""))
	var key : String = "|".join(texts) + "|" + str(island_rect.size)
	if key == _choice_key and was:
		return
	_choice_key = key
	var w := island_rect.size.x
	var h := island_rect.size.y
	# Slots in option order: the island's row left to right, then the row above it.
	# (The red / green buttons press options 0 / 1 through _island_press; the others carry
	# their option's index.)
	var cols := _choice_cols(n)
	var rows := 1 if n <= cols else 2
	var bottom : Array = [island_red, island_green, island_b3]
	var top : Array = [island_x3, island_x4, island_x5]
	var slots : Array = bottom.slice(0, cols) + (top.slice(0, cols) if rows == 2 else [])
	for b in [island_b3, island_x3, island_x4, island_x5]:
		b.set_meta("choice_idx", -1)
		b.mouse_filter = Control.MOUSE_FILTER_STOP
	var bw := w / float(cols) - 3.0
	for i in range(slots.size()):
		var b : Button = slots[i]
		if i < n:
			_set_choice_button(b, _choice_clean(str(choices[i].get("text", ""))), bw, h,
					_CHOICE_COLORS[i], bool(choices[i].get("disabled", false)))
			if b != island_red and b != island_green:
				b.set_meta("choice_idx", i)
		else:
			# An unused slot (5 options): greyed out with a big, bold "-".
			_style_island_button(b, _CHOICE_FILLER_COLOR)
			b.text = "-"
			b.disabled = false
			b.mouse_filter = Control.MOUSE_FILTER_IGNORE
			b.add_theme_constant_override("outline_size", 16)
			b.add_theme_font_size_override("font_size", int(island_rect.size.y * 0.75))
	_apply_island()

# Walks `n` spaces in direction `d` from `start`, stopping at the walls and hopping over
# `skip_loc` (a character's space can't be landed on).
func _step_move(start : int, d : int, n : int, skip_loc : int) -> int:
	var loc := start
	for _i in range(n):
		var nl := loc + d
		if nl == skip_loc:
			nl += d
		if nl < 1 or nl > 9:
			break
		loc = nl
	return loc

# Close: up to `n` spaces toward the opponent, stopping next to them (never passing them).
func _close_move(start : int, opp : int, n : int) -> int:
	var d := 1 if opp > start else -1
	var loc := start
	for _i in range(n):
		if loc + d == opp:
			break
		loc += d
	return loc

# An effect choice made only of push / pull / advance / retreat / close options (Grasp, Area Shift,
# Respect...): each option's landing space, so the options can be picked by tapping the
# arena. {} when it doesn't apply or can't be shown that way (the popup stays).
# Result: {"dest": {space: choice_index}, "pass": index or -1}.
func _move_choice_map() -> Dictionary:
	var g = game
	if g.observer_mode or g.ui_state != g.UIState.UIState_MakeChoice or not g.action_menu_container.visible:
		return {}
	if _order_choice_count() > 0:
		return {}
	var di = g.game_wrapper.get_decision_info()
	if di == null or di.type != Enums.DecisionType.DecisionType_EffectChoice:
		return {}
	var ch : Array = di.choice
	var menu : Array = g.current_action_menu_choices
	if ch.is_empty() or menu.size() < ch.size():
		return {}
	var m : int = g.game_wrapper.get_player_location(Enums.PlayerId.PlayerId_Player)
	var o : int = g.game_wrapper.get_player_location(Enums.PlayerId.PlayerId_Opponent)
	var d : int = 1 if o > m else -1
	var dest := {}
	var pass_idx := -1
	var opp_moves := 0
	var self_moves := 0
	for i in range(ch.size()):
		var e = ch[i]
		var et : String = str(e.get("effect_type", ""))
		if et == "pass":
			pass_idx = i
			continue
		if menu[i].get("disabled", false):
			continue
		var amt = e.get("amount", null)
		if not (amt is int or amt is float):
			return {}
		var n : int = int(amt)
		if et == "push" or et == "pull":
			opp_moves += 1
		else:
			self_moves += 1
		var land : int
		match et:
			"push": land = _step_move(o, d, n, -1)
			"pull": land = _step_move(o, -d, n, m)
			"advance": land = _step_move(m, d, n, o)
			"retreat": land = _step_move(m, -d, n, -1)
			"close": land = _close_move(m, o, n)
			_: return {}
		# An option that can't move its character (a wall, a corner...) lands on that
		# character's own space, which is then the tappable choice. Options that end on the
		# same space do the same thing: the first one stands.
		if land in dest:
			continue
		dest[land] = i
	if dest.is_empty():
		return {}
	# "Move 0-N" (a move or Pass, like Chun-Li's "Now: Retreat 0-1"): Pass is the moved character's
	# own space, tapped like the other landing spaces (no X needed).
	var pass_on_space := false
	if pass_idx >= 0 and (opp_moves == 0) != (self_moves == 0):
		var stay : int = o if opp_moves > 0 else m
		if not stay in dest:
			dest[stay] = pass_idx
			pass_on_space = true
	return {"dest": dest, "pass": -1 if pass_on_space else pass_idx, "moves_opponent": opp_moves > 0 and self_moves == 0,
		"pass_on_space": pass_on_space}

var _dash_on : bool = false

# Nothing to confirm (the choice is made by tapping the arena): the island's O becomes a
# grey, inert "-".
func _update_dash_button(on : bool) -> void:
	if on:
		island_green.modulate = Color.WHITE
	if on == _dash_on:
		return
	_dash_on = on
	if on:
		_style_island_button(island_green, Color(0.45, 0.47, 0.52))
		island_green.text = "-"
		island_green.add_theme_constant_override("outline_size", 16)
	else:
		_style_island_button(island_green, Color(0.16, 0.62, 0.26))
		island_green.text = "O"
		island_green.add_theme_constant_override("outline_size", 8)

func _island_info() -> Dictionary:
	var g = game
	if not g.action_menu_container.visible or not g.action_menu.visible:
		return {}
	if not _range_picks().is_empty():
		# Naming a range (Intimidate): the island becomes a grid of buttons (_update_range_grid).
		return {"ok": -1, "cancel": -1, "ok_disabled": true, "range_grid": true}
	# Season 8: an action with the option to Infuse first. O takes the action (Infused, when the
	# gauge for it is picked), X cancels.
	if _infusion_pick():
		var inf_ok := -1
		var inf_without := -1
		var inf_cancel := -1
		var ich : Array = g.current_action_menu_choices
		for i in range(ich.size()):
			var it := str(ich[i].get("text", ""))
			if it == "OK":
				inf_ok = i if not bool(ich[i].get("disabled", false)) else -1
			elif it.ends_with("Without Infusing"):
				inf_without = i
			elif it.begins_with("Cancel"):
				inf_cancel = i
		var inf_go := inf_ok if inf_ok >= 0 else inf_without
		return {"ok": inf_go, "cancel": inf_cancel, "ok_disabled": inf_go < 0}
	var gp := _gauge_pass_info()
	if not gp.is_empty():
		return {"ok": gp["ok"], "cancel": gp["cancel"], "ok_disabled": false}
	if _choice_count() > 0:
		return {"ok": 1, "cancel": 0, "ok_disabled": false}
	if _topdeck_picking() and g.selected_cards.size() == 1 and _topdeck_options().size() == 1:
		# One thing to do with the selected card (e.g. Faust's Exceed action: boost it): O does it.
		return {"ok": int(_topdeck_options()[0]["ok"]), "cancel": -1, "ok_disabled": false}
	if _topdeck_picking():
		# Nothing selected yet: the prompt, with X to pass (when allowed) and a dimmed O.
		var di = g.game_wrapper.get_decision_info()
		return {"ok": -1, "cancel": -1, "ok_disabled": true, "topdeck_pass": di != null and di.can_pass}
	var rpi := _reveal_pick_info()
	if not rpi.is_empty():
		return {"ok": rpi["discard"], "cancel": rpi["pass"], "ok_disabled": not _reveal_pick_selected}
	var mcm := _move_choice_map()
	if not mcm.is_empty():
		return {"ok": -1, "cancel": mcm["pass"], "ok_disabled": true}
	if _pull_any_pick():
		return {"ok": -1, "cancel": -1, "ok_disabled": true} # (the opponent's space is the 0)
	var ok_idx := -1
	var cancel_idx := -1
	var ok_disabled := false
	var choices : Array = g.current_action_menu_choices
	for i in range(choices.size()):
		var t : String = str(choices[i].get("text", ""))
		if t == "OK" or t == "Confirm":
			ok_idx = i
			ok_disabled = bool(choices[i].get("disabled", false))
		elif t.begins_with("Cancel") and cancel_idx == -1:
			cancel_idx = i
		elif t == "Pass" and cancel_idx == -1 and (ok_idx != -1 or g.ui_sub_state == g.UISubState.UISubState_SelectCards_Mulligan or g.ui_state == g.UIState.UIState_SelectArenaLocation):
			cancel_idx = i # "Pass" next to an OK (mulligan, cancelling a boost...) is the cancel
	# The wild swing picked with the deck: O wild swings, X lets it go (see _island_press).
	if _ws_pending_live():
		for i in range(choices.size()):
			if str(choices[i].get("text", "")) == "Wild Swing":
				return {"ok": i, "cancel": cancel_idx, "ok_disabled": false, "ws_pending": true}
	# Paying for an attack (e.g. an Ultra drawn by a wild swing) that may be invalidated instead:
	# X wild swings instead of paying.
	if _is_cost_wild():
		for i in range(choices.size()):
			if str(choices[i].get("text", "")) == "Wild Swing":
				cancel_idx = i
	if ok_idx == -1 and cancel_idx == -1:
		# Choosing a strike card: the island just carries the prompt (dimmed O).
		if _is_strike_pick():
			return {"ok": -1, "cancel": -1, "ok_disabled": true}
		return {}
	return {"ok": ok_idx, "cancel": cancel_idx, "ok_disabled": ok_disabled}

# Paying an attack's Gauge / Force cost with the option to invalidate it (wild swing instead).
func _is_cost_wild() -> bool:
	var g = game
	if g.ui_state != g.UIState.UIState_SelectCards:
		return false
	if not (g.ui_sub_state in [g.UISubState.UISubState_SelectCards_StrikeGauge, g.UISubState.UISubState_SelectCards_StrikeForce]):
		return false
	for c in g.current_action_menu_choices:
		if str(c.get("text", "")) == "Wild Swing":
			return true
	return false

# Choosing a strike while a face-up attack waits for it (Galdred's The Beast Within, Happy
# Chaos's Deus Ex Machina...): its name, else "".
func _face_attack_name() -> String:
	var g = game
	if g.observer_mode or g.ui_state != g.UIState.UIState_SelectCards:
		return ""
	var subs := [g.UISubState.UISubState_SelectCards_StrikeCard, g.UISubState.UISubState_SelectCards_StrikeResponseCard,
			g.UISubState.UISubState_SelectCards_OpponentSetsFirst_StrikeCard, g.UISubState.UISubState_SelectCards_OpponentSetsFirst_StrikeResponseCard]
	if not (g.ui_sub_state in subs):
		return ""
	var fc = g.game_wrapper.get_face_attack_card(Enums.PlayerId.PlayerId_Player)
	if fc == null:
		return ""
	return str(fc.definition.get("display_name", ""))

func _face_attack_pick() -> bool:
	return _face_attack_name() != ""

# Picking a card to strike (or respond to a strike) with.
func _is_strike_pick() -> bool:
	var g = game
	if g.ui_state != g.UIState.UIState_SelectCards:
		return false
	var subs := [g.UISubState.UISubState_SelectCards_StrikeCard, g.UISubState.UISubState_SelectCards_StrikeResponseCard,
			g.UISubState.UISubState_SelectCards_OpponentSetsFirst_StrikeCard, g.UISubState.UISubState_SelectCards_OpponentSetsFirst_StrikeResponseCard]
	if not (g.ui_sub_state in subs):
		return false
	for c in g.current_action_menu_choices:
		if str(c.get("text", "")) == "Wild Swing":
			return true
	if _face_attack_pick():
		return true
	return false

# The action chosen from the turn menu (Exceed, Change Cards, ...), remembered so the island
# can name it while its cost is being paid.
var _choice_snapshot : Array = []
var _pending_action : String = ""
var _pending_time : int = 0

const _ACTION_COST_SUBSTATES := [
	"UISubState_SelectCards_Exceed", "UISubState_SelectCards_CharacterAction_Force",
	"UISubState_SelectCards_CharacterAction_Gauge", "UISubState_SelectCards_ForceForChange",
	"UISubState_SelectCards_ForceForBoost", "UISubState_SelectCards_GaugeForBoost",
	"UISubState_SelectCards_MoveActionGenerateForce",
]

func _track_pending_action() -> void:
	var g = game
	if g.ui_state == g.UIState.UIState_PickTurnAction:
		if g.action_menu_container.visible:
			_choice_snapshot = []
			for c in g.current_action_menu_choices:
				_choice_snapshot.append(str(c.get("text", "")))
		if Time.get_ticks_msec() - _pending_time > 500:
			_pending_action = ""

func _on_action_menu_choice(index : int) -> void:
	if game.ui_state != game.UIState.UIState_PickTurnAction:
		return
	if index < 0 or index >= _choice_snapshot.size():
		return
	var t : String = _choice_snapshot[index]
	if t == "" or t.begins_with("Deselect") or t == "OK" or t == "Cancel" or t == "Pass":
		return
	_pending_action = t
	_pending_time = Time.get_ticks_msec()

func _with_action_name(title : String) -> String:
	var g = game
	if _pending_action == "" or g.ui_state != g.UIState.UIState_SelectCards:
		return title
	var sub_ok := false
	for n in _ACTION_COST_SUBSTATES:
		if g.ui_sub_state == g.UISubState[n]:
			sub_ok = true
	if not sub_ok or title.findn(_pending_action) != -1:
		return title
	return "%s: %s" % [_pending_action, title]

# The player's active bonus effect(s), as shown in the ice popup, on one line ("" if none).
func _bonus_effect_text() -> String:
	return _bonus_effect_text_for(0)

var _ability_box := Rect2()

# Vertically centres the character ability text in its box (a RichTextLabel has no vertical
# alignment, so the space above is made with the label's top content margin).
func _center_ability_text(al : RichTextLabel) -> void:
	if _ability_box.size.y <= 1.0:
		return
	# Shrink the label to its text and centre that inside the ability box (no margin tricks:
	# those drifted to bottom-aligned on the phone).
	al.fit_content = true
	al.remove_theme_stylebox_override("normal")
	var h : float = minf(al.get_content_height(), _ability_box.size.y)
	if h <= 1.0:
		return
	al.size = Vector2(_ability_box.size.x, h)
	al.position = Vector2(_ability_box.position.x, _ability_box.position.y + floorf((_ability_box.size.y - h) / 2.0))

var _bonus_forced : bool = false
var _ability_overridden : bool = false
var _ability_orig : String = ""
var _ability_glow : Panel

# On the player's turn, before a strike is set: the bonus effect(s) their character ability
# will add to the strike once it is set (e.g. Sol: canceled this turn -> +Power). "" if none.
func _pending_bonus_text() -> String:
	var g = game
	if g.observer_mode or g.game_wrapper == null:
		return ""
	if g.game_wrapper.get_active_player() != Enums.PlayerId.PlayerId_Player or g.game_wrapper.has_active_strike():
		return ""
	var p = g.game_wrapper._get_player(Enums.PlayerId.PlayerId_Player)
	if p == null:
		return ""
	var parts : Array[String] = []
	for e in p.get_character_effects_at_timing("set_strike"):
		if str(e.get("condition", "")) == "used_character_action" and str(p.deck_def.get("id", "")) in ACTION_PREVIEW_CHARACTERS:
			if _action_effect_applies(p, e):
				var line : String = ACTION_PREVIEW_TEXT.get(str(p.deck_def.get("id", "")), _effect_line(e))
				if line != "":
					parts.append(line)
			continue
		if str(e.get("effect_type", "")) != "add_attack_effect" or not e.has("added_effect"):
			continue
		var cond := str(e.get("condition", ""))
		var met := false
		if cond == "canceled_this_turn":
			met = p.canceled_this_turn
			# (Sol: his Power gem already shows the bonus once he has canceled, see
			# _character_cond_stats: no early bonus box for it)
			if str(p.deck_def.get("id", "")) == "solbadguy":
				continue
		elif cond == "not_canceled_this_turn":
			met = not p.canceled_this_turn
		if not met:
			continue
		var t : String = str(GameStrings.get_effect_text(e["added_effect"], false, true, true, "", true))
		t = t.replace("\n", " ").strip_edges()
		if t != "":
			parts.append(t)
	return "; ".join(parts)

# Shows the ice bonus box early and lights up the character ability box while a bonus is
# waiting for the strike.
func _update_bonus_preview() -> void:
	var pend := _pending_bonus_text()
	var panel = game.player_bonus_panel
	var al : RichTextLabel = ability_label
	if al == null:
		return
	_center_ability_text(al)
	if pend != "":
		if not panel.visible:
			# The game only clears the panel's old text when it shows the panel itself. Since
			# the panel is shown early here, clear it now, or the real bonus effect would be
			# appended to the previous strike's leftovers (showing the bonus twice).
			(game.player_bonus_label as RichTextLabel).text = ""
			panel.visible = true
		_bonus_forced = true
		var want := "[center][color=#ffd86b][b]Bonus Effect active this strike[/b][/color]\n%s[/center]" % pend
		if al.text != want:
			if not _ability_overridden:
				_ability_orig = al.text
			_ability_overridden = true
			al.text = want
		if _ability_glow == null:
			_ability_glow = Panel.new()
			var sb := StyleBoxFlat.new()
			sb.bg_color = Color(1.0, 0.8, 0.3, 0.10)
			sb.border_color = Color(1.0, 0.78, 0.25, 0.95)
			sb.set_border_width_all(4)
			sb.set_corner_radius_all(10)
			sb.shadow_color = Color(1.0, 0.7, 0.2, 0.5)
			sb.shadow_size = 10
			_ability_glow.add_theme_stylebox_override("panel", sb)
			_ability_glow.mouse_filter = Control.MOUSE_FILTER_IGNORE
			_ability_glow.z_index = 9
			al.get_parent().add_child(_ability_glow)
		_ability_glow.visible = true
		_ability_glow.position = _ability_box.position - Vector2(3, 3)
		_ability_glow.size = _ability_box.size + Vector2(6, 6)
		_ability_glow.modulate.a = 0.75 + 0.25 * sin(Time.get_ticks_msec() / 1000.0 * 4.0)
	else:
		if _ability_glow != null:
			_ability_glow.visible = false
		if _bonus_forced:
			_bonus_forced = false
			# Never confirmed by a strike (turn ended...): take the early box away again.
			if game.player_bonus_label.get_parsed_text().strip_edges() == "":
				panel.visible = false
		if _ability_overridden:
			_ability_overridden = false
			al.text = _ability_orig
	_update_permanent_bonus()
	_update_exceed_note()
	_update_turn_note()
	_update_action_glow(pend != "")

# ---- "When you Exceed" effects ------------------------------------------------------------------
# They're left out of the character action box. Instead, on your turn while you have the gauge to
# exceed (and aren't exceeded or striking), the line shows in your bonus box as a reminder.
var _exceed_note : Array = ["", ""]       # per side: the "When you Exceed" line(s), plain text
var _exceed_note_shown : Array = ["", ""] # per side: the line now in that bonus box ("" none)
var _exceed_tag_re : RegEx

func _plain(text : String) -> String:
	if _exceed_tag_re == null:
		_exceed_tag_re = RegEx.new()
		_exceed_tag_re.compile("\\[[^\\]]*\\]")
	return _exceed_tag_re.sub(text, "", true).strip_edges()

func _is_exceed_line(line : String) -> bool:
	return _plain(line).to_lower().begins_with("when you exceed")

# `text` without its "When you Exceed" lines.
func _without_exceed_lines(text : String) -> String:
	var keep : Array[String] = []
	for ln in text.split("\n", false):
		if not _is_exceed_line(ln):
			keep.append(ln)
	return "\n".join(keep).strip_edges()

# Just the "When you Exceed" lines of `text`, as one plain line.
func _exceed_lines_of(text : String) -> String:
	var parts : Array[String] = []
	for ln in text.split("\n", false):
		if _is_exceed_line(ln):
			parts.append(_plain(ln))
	return " ".join(parts)

# Either player's: on their turn, while they have the gauge to exceed (not exceeded yet, no strike).
func _exceed_note_wanted(side : int) -> String:
	var g = game
	var gw = g.game_wrapper
	if _exceed_note[side] == "" or gw == null or gw.current_game == null:
		return ""
	var pid := Enums.PlayerId.PlayerId_Player if side == 0 else Enums.PlayerId.PlayerId_Opponent
	if gw.is_player_exceeded(pid) or not _side_turn(side) or gw.has_active_strike():
		return ""
	var cost := int(gw.get_player_exceed_cost(pid))
	if cost < 0 or int(gw.get_player_gauge_size(pid)) < cost:
		return ""
	return _exceed_note[side]

# A bonus box of its own, on that character's own turn only (outside strikes): [front side,
# exceeded side] ("" for none).
const TURN_NOTES := {
	"chipp": ["", "Each time you Cancel draw a card"],
}
var _turn_note_shown : Array = ["", ""]

func _turn_note_wanted(side : int) -> String:
	var gw = game.game_wrapper
	if gw == null or gw.current_game == null:
		return ""
	var notes = TURN_NOTES.get(_side_deck_id(side))
	if notes == null or not _side_turn(side) or gw.has_active_strike():
		return ""
	var pid := Enums.PlayerId.PlayerId_Player if side == 0 else Enums.PlayerId.PlayerId_Opponent
	return str(notes[1 if gw.is_player_exceeded(pid) else 0])

func _update_turn_note() -> void:
	for side in range(2):
		var want := _turn_note_wanted(side)
		var panel = game.player_bonus_panel if side == 0 else game.opponent_bonus_panel
		var shown_now : String = _turn_note_shown[side]
		var present : bool = shown_now != "" and panel.visible and _bonus_box_has_line(side, shown_now)
		if want == shown_now and (want == "" or present):
			continue
		if present:
			_remove_bonus_line(side, shown_now)
		_turn_note_shown[side] = want
		if want != "":
			game._add_bonus_label_text(Enums.PlayerId.PlayerId_Player if side == 0 else Enums.PlayerId.PlayerId_Opponent, want, true)

func _update_exceed_note() -> void:
	for side in range(2):
		var want := _exceed_note_wanted(side)
		var panel = game.player_bonus_panel if side == 0 else game.opponent_bonus_panel
		# (the game hides the box between strikes and turns, clearing it: then it's no longer there.
		# The box being up again doesn't mean it is back: a character's always-shown line (Giovanna's)
		# may have been put back on its own, so look for the line itself.)
		var shown_now : String = _exceed_note_shown[side]
		var present : bool = shown_now != "" and panel.visible and _bonus_box_has_line(side, shown_now)
		if want == shown_now and (want == "" or present):
			continue
		if present:
			_remove_bonus_line(side, shown_now)
		_exceed_note_shown[side] = want
		if want != "":
			game._add_bonus_label_text(Enums.PlayerId.PlayerId_Player if side == 0 else Enums.PlayerId.PlayerId_Opponent, want, true)

# The lines in a side's bonus box, as plain text (the "* " bullets and wrapping undone).
func _bonus_box_lines(side : int) -> Array[String]:
	var label = game.player_bonus_label if side == 0 else game.opponent_bonus_label
	var out : Array[String] = []
	var raw : String = label.get_parsed_text()
	raw = raw.replace(" \n    ", " ").replace("\n    ", " ")
	for ln in raw.split("\n", false):
		var t := ln.strip_edges()
		if t.begins_with("*"):
			t = t.substr(1).strip_edges()
		if t != "":
			out.append(t)
	return out

func _bonus_box_has_line(side : int, line : String) -> bool:
	var want := _norm_bonus(line)
	for t in _bonus_box_lines(side):
		if _norm_bonus(t) == want:
			return true
	return false

# Takes one line out of a side's bonus box, keeping the others (the box is hidden if none are left).
func _remove_bonus_line(side : int, line : String) -> void:
	var pid := Enums.PlayerId.PlayerId_Player if side == 0 else Enums.PlayerId.PlayerId_Opponent
	var panel = game.player_bonus_panel if side == 0 else game.opponent_bonus_panel
	var keep : Array[String] = []
	var gone := _norm_bonus(line)
	for t in _bonus_box_lines(side):
		if _norm_bonus(t) != gone:
			keep.append(t)
	panel.visible = false
	for t in keep:
		game._add_bonus_label_text(pid, t, true)

# The character action box, highlighted and pulsing while your character action can be used (your
# turn to pick an action). The gold bonus glow takes precedence while a bonus is pending.
var _action_glow : Panel
const ACTION_GLOW_COLOR := Color(0.25, 1.0, 0.55)

func _update_action_glow(bonus_glow_on : bool) -> void:
	var al : RichTextLabel = ability_label
	var want : bool = not bonus_glow_on and al != null and al.visible and _character_action_available()
	if not want:
		if _action_glow != null:
			_action_glow.visible = false
		return
	if _action_glow == null:
		# Just a border (no fill, no glow spilling out), lying against the inside edge of the
		# bar's metal bevel.
		_action_glow = Panel.new()
		var sb := StyleBoxFlat.new()
		sb.bg_color = Color(0, 0, 0, 0)
		sb.border_color = ACTION_GLOW_COLOR
		sb.set_border_width_all(3)
		sb.set_corner_radius_all(2)
		sb.anti_aliasing = false # (crisp against the bevel's straight inner edge)
		_action_glow.add_theme_stylebox_override("panel", sb)
		_action_glow.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_action_glow.z_index = 9
		al.get_parent().add_child(_action_glow)
	_action_glow.visible = true
	# Top and bottom: the inside edge of the metal bevel (MetalBar.edge, capped as it draws it).
	# Sides: the action box's own area between the icons (the right part when the multi-action
	# box takes its left half).
	var bar : Control = panels["bottom"]
	var metal = bar.get_node_or_null("Metal")
	var e : float = minf(float(metal.edge) if metal != null else 7.0, bar.size.y * 0.2)
	var btn : Control = panels["ability_btn"]
	_action_glow.position = Vector2(btn.position.x, bar.position.y + e)
	_action_glow.size = Vector2(btn.size.x, bar.size.y - 2.0 * e)
	# Only the border's brightness pulses (its size stays put).
	var pulse := 0.5 + 0.5 * sin(Time.get_ticks_msec() / 1000.0 * 4.5)
	_action_glow.modulate.a = 0.45 + 0.55 * pulse

# Can you use a character action right now (your turn, choosing an action)?
func _character_action_available() -> bool:
	var g = game
	if g.observer_mode or g.ui_state != g.UIState.UIState_PickTurnAction:
		return false
	var gw = g.game_wrapper
	if gw.get_active_player() != Enums.PlayerId.PlayerId_Player:
		return false
	for i in range(gw.get_player_character_action_count(Enums.PlayerId.PlayerId_Player)):
		if gw.can_do_character_action(Enums.PlayerId.PlayerId_Player, i):
			return true
	return false

# Characters whose ability is always in effect (e.g. Testament: Hit with a normal -> Push 1 /
# Pull 1): its text stays in that player's bonus effect box (yours or the opponent's) at all
# times as a reminder, with any other strike
# bonuses listed under it. Add a character's deck id to do the same for another.
const PERMANENT_BONUS_CHARACTERS := ["ramlethal", "testament", "nago", "happychaos", "millia", "zato", "chipp", "axl", "leo", "anji",
		"zangief", "akuma", "cammy", "dan", "superskullman", "vincent", "fight", "tinker", "shovelshield", "propeller",
		"specter"]
# Characters whose ability only works on their own turn (Giovanna: only a strike she starts): the
# box shows it during that character's turns only, for either player.
const TURN_BONUS_CHARACTERS := ["potemkin", "may", "sagat", "chunli", "guile", "cviper", "vega"]
# Of those, characters whose bonus only applies from an arena edge (Vega): shown on their turn
# while they stand in an edge space.
const EDGE_BONUS_CHARACTERS := ["vega"]
# Characters whose line is about their first Cancel each turn (Ky, Sol): shown on their own turn
# until they cancel, then taken away. (Sol's bonus then shows in his Power gem: see
# _character_cond_stats.)
const CANCEL_BONUS_CHARACTERS := ["kykisuke", "solbadguy"]
# Characters whose ability box keeps its "When you Exceed" lines (for everyone else they move to
# the bonus box as a reminder on your turn: see _update_exceed_note).
const ABILITY_KEEPS_EXCEED_LINES := ["sagat", "ken", "bison", "zangief", "cviper"]
# The ability box's text when it differs from the bonus box's, [front side, exceeded side].
# (Characters without an entry show their PERMANENT_BONUS_TEXT there too. A null side keeps the
# text the game generates.)
const PRINTED_ABILITY_TEXT := {
	"faust": [
		"[b]Action:[/b] Boost with the top card of your deck and Strike",
		"[b]Action:[/b] Reveal the top 2 cards of your deck. Boost with one and discard the other, then Strike",
	],
	"jacko": [
		"When you Exceed, draw 3\n[b]Action:[/b] Spend 1 Force to play a Continuous Boost from your hand, then Strike",
		"[b]Action:[/b] Spend 1 Force to play a Continuous Boost from your hand or Gauge, then Strike",
	],
	"zato": [
		"Your Normals have \"[b]After:[/b] You may place Eddie in a space within this attack's Range.\"",
		"Your Normals have \"[b]After:[/b] You may place Eddie in any space.\"",
	],
	# ---- Season 8 ----
	"akimo": [
		"[b]ACTION:[/b] Spend 2 life: Infuse, then take another action\n[b]SET (initiating), Infused:[/b] +1 Power",
		"[b]ACTION:[/b] Spend 2 life: Infuse, then take another action\n[b]SET (initiating), Infused:[/b] +2 Power",
	],
	"astryda": [
		"When you Exceed, name a card (it's invalid for both players), then Strike\n[b]ACTION:[/b] Pull 1. Infused: also draw 2",
		"Your attacks have \"[b]Hit:[/b] The opponent discards 1\"\n[b]Cleanup:[/b] Revert",
	],
	"doomies": [
		"When you Exceed, draw 3\n[b]SET (initiating), Infused:[/b] \"[b]Before:[/b] Advance 2\"",
		"[b]SET (initiating), Infused:[/b] \"[b]Before:[/b] Advance 2\" and \"[b]Hit:[/b] Draw 1\"",
	],
	"gulbjarn": [
		"[b]ACTION:[/b] Advance 1. Infused: then Strike",
		"+2 Power, +2 Armor, \"[b]Hit:[/b] You may Push or Pull 1\"\n[b]Cleanup:[/b] Revert",
	],
	"heraal": [
		"When you Exceed, Strike\n[b]ACTION:[/b] Close or Retreat 1. Infused: then Strike",
		"+1 Speed, \"[b]Hit:[/b] Gain Advantage\"\n[b]Cleanup:[/b] Revert",
	],
	"ixatosk": [
		"Infused: when you take the Move action, draw 2",
		"Infused: when you take the Move action, draw 2, then you may Strike",
	],
	"khenui": [
		"When you Exceed, put 2 cards from your discard pile into your Gauge\nWhen the opponent moves past you, you may add the top card of your deck to your Gauge",
		"[b]After, Infused:[/b] Spend up to 2 Force; for each, Advance 1, Retreat 1 or draw 1",
	],
	"khepiax": [
		"When you Exceed, add your hand to your Gauge, then draw 4\n[b]ACTION:[/b] Spend 1 life: add the top card of your deck to your Gauge",
		"Infused: your attacks have \"[b]Hit:[/b] You may spend 1 Gauge for +2 Power\"",
	],
	"kohai": [
		"Infused: when you Boost, you may Pull 1 or 2 before its effects",
		"Infused: when you Boost, you may Pull 1 or 2 before its effects\nYour attacks have \"[b]Hit:[/b] +1 Power for each boost in play\"",
	],
	"miyuki": [
		"[b]ACTION:[/b] Boost a card from your Gauge",
		"[b]ACTION:[/b] Boost a card from your Gauge, Infuse, then you may Strike",
	],
	"nantaca": [
		"[b]ACTION:[/b] Infused: Draw 2, then you may play up to 2 cards from your hand face-down as Continuous Boosts (\"[b]Hit:[/b] +1 Power, add this to your Gauge\")\nInfused: when you take the Move action, draw 2",
		"[b]ACTION:[/b] Infused: Draw 2, then you may play up to 3 cards from your hand or Gauge face-down as Continuous Boosts (\"[b]Hit:[/b] +1 Power, add this to your Gauge\")\nInfused: when you take the Move action, draw 2, then you may Strike",
	],
	"shafathi": [
		"When you Exceed, put a card from your discard pile into your hand or Gauge\n[b]After:[/b] If you hit, you may spend 1 Force to return an Ultra from your discard pile to your hand",
		"[b]After, Infused:[/b] You may play a Continuous Boost from your hand and sustain it",
	],
	"shaidrus": [
		"When you Exceed, put a card from your discard pile into your Gauge\n[b]ACTION:[/b] Draw 2",
		"[b]SET:[/b] Spend up to 3 Force for +1 Armor, +2 Guard each",
	],
	"vorhild": [
		"When you Exceed, Strike\n[b]ACTION:[/b] Retreat 1. Infused: then you may Boost",
		"Your Specials and Ultras get +2 Power, +2 Speed\n[b]Cleanup:[/b] Revert",
	],
	"yami": [
		"[b]SET (initiating), Infused:[/b] +0-1 Range",
		"[b]SET (initiating), Infused:[/b] +0-1 Range, +2 Power",
	],
	"zacoal": [
		"When you Wild Swing, you may seal the top card of your deck first",
		"When you Wild Swing, you may seal the top card of your deck first\nWild Swings: +2 Power",
	],
	# ---- Season 6 (Under Night In-Birth) ----
	"byakuya": [
		"[b]ACTION:[/b] Strike. If a Web Trap is in the opponent's space, discard it for +2 Power, +2 Speed",
		"[b]ACTION:[/b] Spend 2 Gauge: Draw 2, then you may Strike as EX; +1 Power",
	],
	"carmine": [
		"[b]ACTION:[/b] Move a Dissolve 1, then Advance or Retreat 1",
		"[b]ACTION:[/b] Boost an Ultra from your Gauge. If it's a Continuous Boost, you may Advance or Retreat 1",
	],
	"chaos": [
		"[b]ACTION:[/b] Strike, placing Azhi in any space\nEnd of turn: remove Azhi",
		"[b]ACTION:[/b] Spend 1 Gauge: Advance or Retreat 1, then Strike, placing Azhi in any space\nEnd of turn: remove Azhi",
	],
	"enkidu": [
		"[b]ACTION:[/b] Return a Three Precept Strike from your discard pile to your hand, then Close 1",
		"[b]ACTION:[/b] Strike. You may seal a Three Precept Strike from your Gauge for +2 Power, +1 Speed",
	],
	"gordeau": [
		"[b]ACTION:[/b] Strike; \"[b]Hit:[/b] The opponent discards 1\"",
		"[b]ACTION:[/b] Spend 1 Gauge: The opponent spends 1 Force, then take another action",
	],
	"hilda": [
		"[b]ACTION:[/b] Strike; your Normals get +1 Range, -1 Power",
		"[b]ACTION:[/b] Spend 1 Gauge: Push 1, Pull 1 or draw 1, then take another action (not a Strike)",
	],
	"hyde": [
		"[b]ACTION:[/b] Close or Retreat 1, then Strike face-up (no Wild Swing or EX) or add a card from your hand to your Gauge",
		"[b]ACTION:[/b] Spend 1 Gauge: Strike with a card from your Gauge; +3 Power, sealed during Cleanup",
	],
	"linne": [
		"[b]ACTION:[/b] Draw 2, the opponent draws 1, then Advance or Retreat 1",
		"[b]ACTION:[/b] Play a Continuous Boost from your Gauge. If you Strike this turn, +1 Power",
	],
	"londrekia": [
		"[b]ACTION:[/b] Spend all your Gauge, then Strike. For each Gauge spent, your attack gains, in order: \"[b]After:[/b] Advance or Retreat 1\", \"[b]After:[/b] Draw 2\", \"[b]After:[/b] The opponent reveals their hand\"",
		"[b]ACTION:[/b] Spend 1 Gauge: Strike; +2 Power, +1 Speed, ignore the opponent's Armor and Guard\nWhen you're stunned, spend all your Gauge, draw that many, then revert",
	],
	"merkava": [
		"[b]ACTION:[/b] Reveal the top card of your deck; Advance or Retreat equal to its Power",
		"[b]ACTION:[/b] Spend 1 Gauge: Advance or Retreat equal to that card's Power",
	],
	"mika": [
		"[b]ACTION:[/b] Discard 1, then Wild Swing, or Boost a card and then Wild Swing",
		"[b]ACTION:[/b] Spend 1 Gauge: Wild Swing, or Boost a card and then Wild Swing",
	],
	"nanase": [
		"[b]ACTION:[/b] Strike; -1 Power, -1 Speed, \"[b]Hit:[/b] Gain Advantage\"",
		"[b]ACTION:[/b] Spend 1 Gauge: Strike; the opponent gets +1 Power, and you get +2 Power or \"[b]Hit:[/b] Gain Advantage\"",
	],
	"orie": [
		"[b]ACTION:[/b] Strike; your Specials and Ultras get +2 Armor",
		"[b]ACTION:[/b] Spend 1 Gauge: Strike; \"[b]Hit:[/b] Your printed Power becomes the Power of your top discard\"",
	],
	"phonon": [
		"[b]ACTION:[/b] Strike; +2 Power (+1 if your last turn was a Strike)",
		"[b]ACTION:[/b] Spend 1 Gauge: Close or Retreat 1 (not if your last turn was a Strike), then Strike; +2 Power",
	],
	"seth": [
		"[b]ACTION:[/b] Strike; +1 Speed. Your attack can't stun and can't deal lethal damage",
		"[b]ACTION:[/b] Spend 1 Gauge: Strike; +2 Speed. Your attack can't stun and can't deal lethal damage",
	],
	"vatista": [
		"[b]ACTION:[/b] Strike; your effects that move the opponent or draw get +1",
		"[b]ACTION:[/b] Spend 2 Gauge: Strike; your effects that move either player or draw get +2",
	],
	"wagner": [
		"[b]ACTION:[/b] Close or Retreat 1, then play a Continuous Boost from your hand or reveal your hand",
		"[b]ACTION:[/b] Close or Retreat 1, then you may play a Continuous Boost from your Gauge and take another action (not a Strike)",
	],
	"waldstein": [
		"[b]ACTION:[/b] Strike; \"[b]Hit:[/b] Push or Pull 1\"",
		"[b]ACTION:[/b] Spend 1 Gauge: Strike; +2 Power, +2 Guard, sealed during Cleanup",
	],
	"yuzu": [
		"[b]ACTION:[/b] Add a card from your hand to your Gauge. Then, with 4 or more Gauge, Exceed",
		"[b]ACTION:[/b] Strike with a random card from your Gauge; +2 Power, +1 Speed\nYour attacks are discarded after the strike",
	],
	# ---- Season 2 ----
	"carlswangee": [
		"Against a Special attack: +1 Armor",
		"Against a Special attack: +1 Armor\nYour Normals: +2 Power",
	],
	"celinka": [
		"When you Exceed, seal your discard pile. From then on, cards you would discard are sealed instead\nWhen you Prepare, you may play up to 3 cards from your hand face-down as Continuous Boosts (+1 Power; sealed when discarded)",
		"+1 Power for every 5 sealed cards (max +3)\nCards you would discard are sealed instead",
	],
	"djanette": [
		"When you Exceed, remove the Spell Circle and discard its card\n[b]ACTION:[/b] Put a Special or Ultra from your hand into the Spell Circle, place it in any space, draw 1\nWith the Spell Circle in play, you may Strike with its card (Range counts from the Spell Circle). Start of turn: Strike\n[b]Cleanup:[/b] Remove the Spell Circle and discard its card",
		"[b]ACTION:[/b] Put a card from your hand into your Diabolic Aura, draw 1. With Black Death, you may spend 1 Force to Strike\n[b]Hit:[/b] +3 Power if a card in your Diabolic Aura has the opponent in its Range\n[b]Cleanup:[/b] Discard your Diabolic Aura",
	],
	"emogine": [
		"[b]SET:[/b] If you Wild Swing, you may spend 1 life to put it into your Gauge and Wild Swing again",
		"You may look at the top card of your deck at any time\nStart of turn: You may spend 1 life to put the top card of your deck on the bottom",
	],
	"galdred": [
		"When you Exceed, Strike with The Beast Within, set face-up\nYou don't draw at end of turn",
		"End of turn: draw or discard until you have 3 cards in hand",
	],
	"geoffrey": [
		"If the opponent's printed Speed is higher: +1 Armor, +1 Guard",
		"The first time you're hit each strike, draw 1, then you may spend 1 Force for +2 Power",
	],
	"iaquis": [
		"[b]SET (initiating):[/b] You may reveal your attack for +2 Power",
		"[b]SET:[/b] You may discard a card to add its Before, Hit and After effects to your attack",
	],
	"luciya": [
		"When you Exceed, add your hand to your Gauge, then draw 5\nWhen the opponent moves past you, they take 1 damage (can't be lethal) and you add the top card of your discard pile to your Gauge",
		"Gauge you spend is played face-down as Continuous Boosts: +1 Power",
	],
	"minato": [
		"You may pay costs by sealing cards from your discard pile: 1 card per Force, 3 cards per Gauge",
		"Start of turn: seal your discard pile. Your next attack gets +1 Power for each card sealed",
	],
	"pooky": [
		"Your Specials and Ultras: +1 Speed if you have a Continuous Boost",
		"Your Specials and Ultras: +2 Power, +1 Armor if you have 2 or more Continuous Boosts\nThe first time you're stunned each strike, you may draw 1",
	],
	"remiliss": [
		"[b]SET:[/b] You may spend 3 Force to make your attack EX",
		"Your EX attacks' Before, Hit and After effects happen 3 times",
	],
	"renea": [
		"When you Exceed, put up to 3 cards with a Boost from the opponent's discard pile into your Briefcase\nYou may boost from your Briefcase\nYour face-down boosts' effects wait until the strike is revealed",
		"You may boost from your Briefcase. Once per turn, doing so lets you take another action\nYour attacks have \"[b]Hit:[/b] Put the bottom card with a Boost from the opponent's discard pile into your Briefcase\"",
	],
	"seijun": [
		"When you Exceed, draw 3; you have no maximum hand size\nMaximum hand size 9\n+1 Guard for every 2 cards in your hand",
		"No maximum hand size\nStart of turn: draw 1",
	],
	"shovelknight": [
		"When you take the Move action, draw 1",
		"When you take the Move action, draw 1, then you may Advance or Retreat 1",
	],
	"sydney": [
		"When you Exceed, remove Serena. If your life is 10 or less, gain 5 life\n[b]ACTION:[/b] Spend 1 life: add the top card of your deck to your Gauge\nExceeding costs 3 less while you're in the center of the arena",
		"[b]SET:[/b] Spend up to 2 Gauge; your Specials and Ultras get +1 Power, +1 Range for each",
	],
	"taisei": [
		"When you Exceed, gain 10 life or set your life to 10\n[b]SET:[/b] You may spend 1 or 2 life for +1 Power each\nWhen your life reaches 0, you may Exceed (paying its cost)",
		"You may spend life as Force (1 life each) and as Gauge (2 life each)",
	],
	"tournelouse": [
		"Your Normals can be played as Transforms",
		"[b]SET:[/b] You may seal a Transform for +2 Power or +2 Armor",
	],
	"umina": [
		"When you Exceed, flip your Dreamlands; your next attack is Dreamlands, set face-up\n[b]ACTION:[/b] Put a card from your hand into your Dreamlands\nYou may Strike with a card from your Dreamlands",
		"Start of turn: look at the top card of your deck; put it into your Dreamlands or discard it\n[b]SET:[/b] You may seal a card from your Dreamlands to add its Before, Hit and After effects to your attack\nYou may Strike with a card from your Dreamlands",
	],
	# ---- Season 3 ----
	"sagat": [
		"When you Exceed, draw 2 cards and retreat up to 2",
		"You may set face-up for +1 Speed, +1 Power",
	],
	"ryu": [
		"[b]ACTION:[/b] You may move 1",
		"[b]ACTION:[/b] You may move 1 and draw 1",
	],
	"ken": [
		"When you Exceed, Close 0-2, draw 1\n\n[b]ACTION:[/b] Close 1, draw 1",
		"[b]ACTION:[/b] Close 1, draw 1, Strike",
	],
	"bison": [
		"When you Exceed, +0-3 Gauge (from hand) and draw that many\n\n[b]ACTION:[/b] +1 Gauge (from hand), draw 1",
		"[b]ACTION:[/b] You may add up to 3 cards from hand to Gauge, then draw that many",
	],
	"zangief": [
		"When you Exceed, Pull up to 2",
		"Your attacks have \"[b]SET, Range 1, Critical:[/b] +3 Power, +1 Speed\"",
	],
	"dan": [
		"Wild Swings have \"[b]Critical:[/b] +1 Power, +1 Speed\"",
		"When drawing a card at end of turn, draw from the top or bottom of your deck. You may then discard a card.",
	],
	"akuma": [
		"[b]Critical:[/b] Both players +2 Power",
		"[b]Critical:[/b] Both players +3 Power",
	],
	"chunli": [
		"Your Boosts have \"[b]Now:[/b] Retreat 0-1\"",
		"Your Boosts have \"[b]Now:[/b] Retreat 0-1, if Continuous +0-1 Range\"",
	],
	"guile": [
		"When you Change Cards spending Gauge, generate +2 Force",
		"When you Change Cards spending Gauge, generate +2 Force, then you may Strike",
	],
	"cammy": [
		"If you move past the opponent they are in range",
		"If you move past the opponent they are in range and you have \"[b]Hit:[/b] +1 Power, gain Advantage\"",
	],
	"cviper": [
		"When you Exceed, draw 5 cards",
		"Your Continuous Boosts have \"[b]NOW:[/b] Strike\" and your attack is Critical",
	],
	"vega": [
		"Your Special and Ultra attacks have \"[b]SET, Edge:[/b] +2 Power\"",
		"Your Special and Ultra attacks have \"[b]SET, Edge:[/b] +3 Power, +1 Speed\"",
	],
	# ---- Season 1 ----
	"morathi": [
		"Before setting a Wild Swing, look at the top card of your deck. You may draw it and Wild Swing",
		"Before setting a Wild Swing, look at the top 3 cards of your deck. Select one to draw, one to discard, and one to Wild Swing",
	],
	"nehtali": [
		"[b]ACTION:[/b] Both players add the top discard to Gauge",
		"[b]ACTION:[/b] You add the top 2 discard to Gauge. The opponent adds 1",
	],
	"ulrik": [
		"[b]ACTION:[/b] Close or Retreat 1, Strike",
		"[b]ACTION:[/b] Close or Retreat 2, Strike",
	],
	"superskullman": [
		"Your Wild Swings have +1 Power",
		"Your Wild Swings have +2 Power, +3 Guard",
	],
	"vincent": [
		"[b]SET:[/b] Spend up to 3 Force for +2 Guard each",
		"[b]SET:[/b] Spend up to 3 Force for +1 Armor, +2 Guard each",
	],
	# ---- Shovel Knight ----
	"fight": [
		"When you Exceed, put up to 2 Continuous Boosts in play, for free, from your hand, discard, or Gauge",
		null,
	],
	"tinker": [
		"When your life reaches 0, Exceed for free and gain life equal to 4 times your Gauge to a maximum of 20",
		"Your Special and Ultra attacks gain their Boost effects",
	],
	# ---- Season 5 (BlazBlue) ----
	"arakune": [
		"When you Exceed, draw 2 and Strike\n[b]Hit:[/b] With a Special or Ultra, you may put the top card of your discard pile into your Overdrive",
		"[b]Reveal:[/b] Discard a card from your Overdrive. If it has your attack's Speed, your attack's minimum Range becomes 0, +2 Power, +1 Speed. Then you may seal the top card of your deck",
	],
	"bang": [
		"When you Exceed, Strike\n[b]ACTION:[/b] Look at the top 2 cards of your deck: put 1 into your hand, discard the other",
		"[b]ACTION:[/b] Look at the top 2 cards of your deck: put 1 into your hand, discard the other\nEX attacks: +1 Power",
	],
	"carlclover": [
		"When you Exceed, reactivate Nirvana\n[b]ACTION:[/b] Move Nirvana 1\nWhen the opponent's attack could hit Nirvana, you may disable her: it misses and goes to your Gauge\n[b]Cleanup:[/b] You may reactivate a disabled Nirvana",
		"[b]ACTION:[/b] Move Nirvana 1, then Strike\n[b]Cleanup:[/b] You may reactivate a disabled Nirvana",
	],
	"hakumen": [
		"When you Exceed, shuffle your discard pile into your deck; your Gauge costs become 0\nEnd of turn: when you draw, also add the top card of your deck to your Gauge",
		"",
	],
	"hazama": [
		"[b]SET (initiating):[/b] You may spend 1 Force to place an Ouroboros at Range 1, real (you move to it) or fake",
		"[b]SET (initiating):[/b] You may spend 1 Force to place both Ouroboros, real and fake, at Range 0-2",
	],
	"jin": [
		"When you Exceed, draw 2\n[b]SET:[/b] You may spend 1 Gauge for \"[b]After:[/b] Draw 2\"",
		"Your attacks have \"[b]Hit:[/b] The opponent discards 1\" and \"[b]After:[/b] Draw 1\"",
	],
	"kokonoe": [
		"When you Exceed, place Gravitron in any space and take another action\nWhen you play a Continuous Boost, you may place Gravitron in any space\n[b]SET:[/b] With Gravitron in play, you may spend 1 Force for \"[b]Before:[/b] Pull 1 toward Gravitron\"\n[b]Cleanup:[/b] Remove Gravitron",
		"[b]Reveal:[/b] You may generate Gauge with Force, and you may make Ultras invalid\n[b]SET:[/b] With Gravitron in play, you may spend 1 Force for \"[b]Before:[/b] Pull 1 toward Gravitron\"\n[b]Cleanup:[/b] Remove Gravitron",
	],
	"litchi": [
		"[b]ACTION:[/b] Move Mantenbo 1-2\n[b]ACTION:[/b] Once per turn, place Mantenbo on your space or remove it, then take another action\nWithout Mantenbo in play: -1 Speed, +0-1 Range",
		"[b]ACTION:[/b] Move Mantenbo 1-2\n[b]SET:[/b] On Mantenbo: +1 Speed\nWithout Mantenbo in play: -1 Speed, +0-1 Range",
	],
	"nine": [
		"When you seal a card, return a sealed card with the same Speed to your hand\n[b]Hit:[/b] If you have no sealed copy of your attack, you may seal it during Cleanup and add a card from your hand to your Gauge",
		"When you seal a card, return a sealed card with the same Speed to your hand\n[b]Cleanup:[/b] You may spend 1 Force to seal your attack",
	],
	"noel": [
		"[b]SET (initiating):[/b] You may spend 1 Gauge for +1 Speed",
		"[b]SET (initiating):[/b] +1 Speed and \"[b]Hit:[/b] Gain Advantage\"",
	],
	"nu13": [
		"When you Exceed, draw 1\n[b]SET:[/b] You may spend 1 Force for +3-4 Range",
		"Your attacks have +0-4 Range and \"[b]Hit:[/b] You may Advance 3\"",
	],
	"platinum": [
		"[b]Cleanup:[/b] You may boost the top card of your deck and sustain it (discarded if it isn't a Continuous Boost)",
		"[b]Cleanup:[/b] You may sustain a boost, then boost the top card of your deck (discarded if it isn't a Continuous Boost)",
	],
	"rachel": [
		"[b]ACTION:[/b] Once per turn, spend up to 2 Force to Close or Retreat that much, then take another action",
		"[b]ACTION:[/b] Once per turn, spend up to 2 Force to Close, Retreat, Push or Pull that much, then take another action",
	],
	"ragna": [
		"When you Exceed, draw 1, then Strike (you may Close 1 first)\n[b]Hit:[/b] Gain 1 life",
		"[b]Hit:[/b] +1 Power, gain 2 life",
	],
	"tager": [
		"[b]SET (initiating):[/b] You may spend 1 Gauge to Pull 2",
		"+1 Power, +4 Guard\nWhen you Advance, Close or Retreat, you may ignore movement limits",
	],
	"taokaka": [
		"[b]SET (initiating), Wild Swing:[/b] \"[b]Before:[/b] Advance 2, then you may spend 1 Force to Retreat 2\"",
		"[b]SET (initiating):[/b] \"[b]Before:[/b] Advance 2, then you may Retreat 2\"",
	],
	# ---- Season 4 (Shovel Knight) ----
	"beheaded": [
		"When you Exceed, play a Trait (Brutality, Survival or Tactics) as a boost",
		"[b]SET:[/b] +1 Power, +1 Speed; revert during Cleanup",
	],
	"enchantress": [
		"When you Exceed, shuffle together your hand, discard, and deck\nEnd of turn / Cleanup: if your hand is empty, draw up to 6",
		"End of turn: draw up to 7 instead of drawing 1",
	],
	"king": [
		"When you Exceed, draw 2\nWhen you play a Continuous Boost, draw 1",
		"When you play a Continuous Boost, draw 1",
	],
	"plague": [
		"[b]SET:[/b] You may discard a random card to add its Before, Hit and After effects to your attack",
		"[b]SET:[/b] Up to twice, you may discard a random card to add its Before, Hit and After effects to your attack",
	],
	"polar": [
		"When you Exceed, place 3 Ice Spikes anywhere\n[b]After:[/b] Place an Ice Spike in an empty space in your attack's Range",
		"[b]After:[/b] You may place an Ice Spike in an empty space in your attack's Range",
	],
	"specter": [
		"When you Exceed, swap your deck and Sealed area\n[b]Set:[/b] Seal 2 to gain \"[b]Before:[/b] Advance 0 or 2\"",
		"[b]Set:[/b] -1 Gauge, +1 Power and gain \"[b]Before:[/b] Advance 0 or 2\"",
	],
	"treasure": [
		"When you Exceed, Pull 0-3\n[b]SET:[/b] Generate 1 free Force",
		"",
	],
	"mole": [
		"[b]ACTION:[/b] Move Burrow to Range 3, draw 1",
		"[b]ACTION:[/b] Move Burrow to Range 2-4, draw 1",
	],
	"propeller": [
		"When you Exceed, move 0-2",
		"[b]ACTION:[/b] Move 1, Strike",
	],
	"shovelshield": [
		"[b]ACTION:[/b] Move Shield Knight 1 or onto your space",
		"[b]ACTION:[/b] Move Shield Knight to any space",
	],
	# ---- Season 7 (Guilty Gear Strive): reviewed wording ----
	"anji": [
		"When you Exceed, draw 1 and Strike\n\nYour attacks have \"[b]Set:[/b] Spend 1 Force for -1 Speed, +2 Guard\" (optional)",
		"Your attacks have \"[b]Set:[/b] Spend 1 Force for -1 Speed, +2 Armor\" (optional)",
	],
	"axl": [
		"When you Exceed, draw 2 and Retreat up to 2\n\nYour Normals have +0-2 Range, -1 Speed",
		"Your Normals have +0-2 Range",
	],
	"baiken": [
		"[b]ACTION:[/b] Spend 1 Gauge to pull 2 (not past you) and Strike",
		"[b]ACTION:[/b] Spend 1 Gauge to pull 2 and Strike with +1 Power",
	],
	"chipp": [
		"[b]After:[/b] You may Advance 1 or Retreat 1",
		"[b]After:[/b] You may Advance or Retreat 1\n\nWhen you Cancel, you may Draw 1",
	],
	"giovanna": [
		"When you Exceed, add a card from hand to Gauge (optional)\n\n[b]ACTION:[/b] Strike with \"[b]Hit:[/b] Draw 1\"",
		"[b]ACTION:[/b] Spend 1 Gauge to Strike with +1 Power and \"[b]Hit:[/b] draw 2\"",
	],
	"goldlewis": [
		"When you Exceed, draw 2\n\nYour maximum hand size is 9",
		"Your maximum hand size is 9\n\nYour Specials have \"[b]Hit:[/b] Draw 2\"",
	],
	"happychaos": [
		"When you Exceed, Strike with Deus Ex Machina. Revert during cleanup.",
		"[b]DEUS EX MACHINA[/b]",
	],
	"ino": [
		"[b]ACTION:[/b] Spend 1 Force to Advance 2 and Strike",
		"[b]ACTION:[/b] Spend 1 Force to Advance 2 and Strike with +1 Power",
	],
	"kykisuke": [
		"Your first Cancel each turn has \"[b]Now:[/b] Advance or Retreat 1\"",
		"Your first Cancel each turn has \"[b]Now:[/b] Advance or Retreat 1, draw 1\"",
	],
	"leo": [
		"[b]After:[/b] If the opponent is stunned, Exceed for free",
		"When you end a turn without Striking, revert",
	],
	"may": [
		"When you Exceed, draw 2 and Strike\n\nWhen you initiate a Strike, spend 1 Force for +1 Power (optional)",
		"When you initiate a Strike, spend 1 Force for +2 Power (optional)",
	],
	"millia": [
		"[b]After:[/b] If the opponent is stunned draw 1, Advance 2, or Retreat 2.",
		"[b]After:[/b] If the opponent is stunned draw 1, Advance 2, Retreat 2, or gain Advantage.",
	],
	"nago": [
		"When you Reshuffle, Exceed at end of turn\n\nYour Specials have \"[b]Cleanup:[/b] draw 4, discard 2\"",
		"Your Specials are invalid\n\nYour Normals have +1 Power, -2 HP",
	],
	"potemkin": [
		"When you Exceed, close 2\n\n[b]Initiate, Range 1:[/b] +1 Power, +1 Armor",
		"[b]Initiate, Range 1:[/b] +2 Power, +2 Armor",
	],
	"ramlethal": [
		"When you Exceed, draw 3\n\n[b]Set:[/b] Spend 2 Force for +0-1 Range (optional)",
		"[b]Set:[/b] Spend 2 Force for +0-1 Range, +1 Power (optional)",
	],
	"solbadguy": [
		"When you Exceed: Strike\n\nYour first Cancel each turn has \"+1 Power until end of turn\"",
		"Your first Cancel each turn has \"+2 Power until end of turn\"",
	],
	"testament": [
		"Your Normals have \"[b]Hit:[/b] Push or Pull 1\" (optional)",
		"Your Normals have \"[b]Hit:[/b] Draw 1. Push or Pull 1\" (optional)",
	],
}
# The wording printed on the character card, [front side, exceeded side]. Characters without an
# entry use the ability text that the game generates.
const PERMANENT_BONUS_TEXT := {
	"potemkin": [
		"Set, Range 1: +1 Power, +1 Armor",
		"Set, Range 1: +2 Power, +2 Armor",
	],
	"anji": [
		"You may spend 1 Force for -1 Speed, +2 Guard",
		"You may spend 1 Force for -1 Speed, +2 Armor",
	],
	"leo": [
		"After: If the opponent is stunned, Exceed for free",
		"Your Wild Swings have +1 Power, +1 Speed",
	],
	"chipp": [
		"After: You may Advance 1 or Retreat 1.",
		"After: You may Advance 1 or Retreat 1.",
	],
	# (front: only on his turn, as it needs him to initiate; exceeded: always)
	"specter": [
		"Set: Seal 2 to gain \"Before: Advance 0 or 2\"",
		"Set: -1 Gauge, +1 Power and gain \"Before: Advance 0 or 2\"",
	],
	# ---- Season 3 ---- (a "\n" puts the rest on a line of its own in the box)
	"sagat": [
		"You may set face-up for +1 Speed",
		"You may set face-up for +1 Speed, +1 Power",
	],
	"zangief": [
		"Your attacks have \"SET, Range 1, Critical: +1 Power, +1 Speed\"",
		"Your attacks have \"SET, Range 1, Critical: +3 Power, +1 Speed\"",
	],
	"dan": [
		"Wild Swings have \"Critical: +1 Power, +1 Speed\"",
		"Wild Swings have \"Critical: +1 Power, +1 Speed\"",
	],
	"akuma": [
		"Critical: Both players +2 Power",
		"Critical: Both players +3 Power",
	],
	"chunli": [
		"Your Boosts have \"Now: Retreat 0-1\"",
		"Your Boosts have \"Now: Retreat 0-1, if Continuous +0-1 Range\"",
	],
	"guile": [
		"When you Change Cards spending Gauge, generate +2 Force",
		"When you Change Cards spending Gauge, generate +2 Force, then you may Strike",
	],
	"cammy": [
		"If you move past the opponent they are in range",
		"If you move past the opponent they are in range and you have \"Hit: +1 Power, gain Advantage\"",
	],
	"cviper": [
		"Your Continuous Boosts have \"NOW: Strike\"",
		"Your Continuous Boosts have \"NOW: Strike\" and your attack is Critical",
	],
	"vega": [
		"Your Specials and Ultras have +2 Power",
		"Your Specials and Ultras have +3 Power, +1 Speed",
	],
	# ---- Season 1 ----
	"superskullman": [
		"Your Wild Swings have +1 Power",
		"Your Wild Swings have +2 Power, +3 Guard",
	],
	"vincent": [
		"SET: Spend up to 3 Force for +2 Guard each",
		"SET: Spend up to 3 Force for +1 Armor, +2 Guard each",
	],
	# ---- Shovel Knight ----
	"fight": [
		"SET: +1 Power per Force up to 2",
		"SET: +1 Power per Force spent up to 3",
	],
	"tinker": [
		"",
		"Your Special and Ultra attacks gain their Boost effects",
	],
	"propeller": [
		"Special/Ultra, Max Range, Hit: +2 Power",
		"Special/Ultra, Max Range, Hit: +2 Power",
	],
	# (shown only while standing on Shield Knight: see _permanent_bonus_line)
	"shovelshield": [
		"", # (no bonus box: the token box shows Shield Knight's lines)
		"",
	],
	# ---- Season 7: reviewed wording ----
	"axl": [
		"Your Normals have +0-2 Range, -1 Speed",
		"Your Normals have +0-2 Range",
	],
	"may": [
		"Spend 1 Force for +1 Power (optional)",
		"Spend 1 Force for +2 Power (optional)",
	],
	"ramlethal": [
		"Spend 2 Force for +0-1 Range (optional)",
		"Spend 2 Force for +0-1 Range, +1 Power (optional)",
	],
	"millia": [
		"After: If the opponent is stunned draw 1, Advance 2, or Retreat 2.",
		"After: If the opponent is stunned draw 1, Advance 2, Retreat 2, or gain Advantage.",
	],
	"happychaos": [
		"HIT: Seal an Ultra from your hand for +1 Power and gain Advantage (optional)",
		"",
	],
	"nago": [
		"Your Specials have \"Cleanup: draw 4, discard 2\"",
		"Your Normals have +1 Power and take 2 damage",
	],
	"testament": [
		"Your Normals have \"Hit: Push or Pull 1.\" (optional)",
		"Your Normals have \"Hit: Draw 1. Push or Pull 1.\" (optional)",
	],
	"kykisuke": [
		"Cancel to Advance or Retreat 1",
		"Cancel to Advance or Retreat 1 and draw 1",
	],
	"solbadguy": [
		"Cancel for +1 Power",
		"Cancel for +2 Power",
	],
}
# The game's own strike-bonus lines that are left out of a character's bonus box (any line holding
# one of these, case ignored): Mole Knight's Burrow lines are in the token box; Propeller Knight's
# max-range bonus is his always-shown line.
const BONUS_LINES_HIDDEN := {
	"mole": ["burrow"],
	"propeller": ["max range"],
}
# The game's own strike-bonus lines that a character's always-shown line already covers.
const BONUS_LINES_COVERED := {
	"giovanna": ["Hit: Draw 1", "Hit: Draw 2"],
}

var _norm_re : RegEx
func _norm_bonus(t : String) -> String:
	if _norm_re == null:
		_norm_re = RegEx.new()
		_norm_re.compile("\\[[^\\]]*\\]|[^a-z0-9+\\- ]")
	var n := _norm_re.sub(t.to_lower(), "", true)
	while n.contains("  "):
		n = n.replace("  ", " ")
	return n.strip_edges()

# True when the game's own bonus line `t` only repeats what the always-shown line says (or is the
# character's always-shown line for its other side).
func _covered_by_permanent(side : int, t : String) -> bool:
	var did := _side_deck_id(side)
	if t in BONUS_LINES_COVERED.get(did, []):
		return true
	var printed = PERMANENT_BONUS_TEXT.get(did)
	if printed != null:
		for p in printed:
			if t in str(p).split("\n"):
				return true
	var nt := _norm_bonus(t)
	return nt.length() >= 6 and _norm_bonus(_perm_lines[side]).contains(nt)

# The always-shown line of a side's box, split into its lines (a "\n" in it starts a new line).
func _perm_pieces(side : int) -> PackedStringArray:
	if _perm_lines[side] == "":
		return PackedStringArray()
	return str(_perm_lines[side]).split("\n", false)

func _is_perm_piece(text : String, line : String) -> bool:
	return line != "" and text in line.split("\n", false)

# Puppet characters (a deck with a token, like Zato's Eddie or Carl's Nirvana): an ability effect
# that is the token's doing (it needs the token's attack: "Calculate range from Eddie", "Hit: Gain
# Advantage", "Cleanup: remove Eddie") is already in the token box, so it gets no bonus box line.
func is_token_effect(player, effect) -> bool:
	if not (effect is Dictionary):
		return false
	var side := 0 if int(player) == int(Enums.PlayerId.PlayerId_Player) else 1
	var deck : Dictionary = game.player_deck if side == 0 else game.opponent_deck
	if not (deck.has("buddy_card") or deck.has("buddy_cards")):
		return false
	return _mentions_token(effect)

func _mentions_token(e) -> bool:
	if not (e is Dictionary):
		return false
	if str(e.get("condition", "")).contains("buddy"):
		return true
	if str(e.get("effect_type", "")).begins_with("calculate_range_from_buddy"):
		return true
	if str(e.get("effect_type", "")) == "add_attack_effect" and _mentions_token(e.get("added_effect")):
		return true
	return false

func hides_character_effect_lines(player) -> bool:
	var side := 0 if int(player) == int(Enums.PlayerId.PlayerId_Player) else 1
	return _perm_lines[side] != ""

# A side's character stands in an arena edge space (1 or 9).
func _at_arena_edge(side : int) -> bool:
	var pid := Enums.PlayerId.PlayerId_Player if side == 0 else Enums.PlayerId.PlayerId_Opponent
	var loc := int(game.game_wrapper.get_player_location(pid))
	return loc == 1 or loc == 9

func _side_deck_id(side : int) -> String:
	return str((game.player_deck if side == 0 else game.opponent_deck).get("id", ""))

var _perm_lines : Array = ["", ""] # the always-shown line in each side's box (player, opponent)

func _side_turn(side : int) -> bool:
	var turn : int = _ui_turn
	if turn < 0:
		turn = int(game.game_wrapper.get_active_player())
	return turn == int(Enums.PlayerId.PlayerId_Player if side == 0 else Enums.PlayerId.PlayerId_Opponent)

# A character whose ability only applies to strikes they start (every set-strike ability effect of
# their current side needs "initiated_strike"): their bonus box shows on their own turn only.
func _initiation_only(side : int) -> bool:
	var deck : Dictionary = game.player_deck if side == 0 else game.opponent_deck
	var pid := Enums.PlayerId.PlayerId_Player if side == 0 else Enums.PlayerId.PlayerId_Opponent
	var exceeded : bool = game.game_wrapper.current_game != null and game.game_wrapper.is_player_exceeded(pid)
	var fx : Array = deck.get("exceed_ability_effects" if exceeded and deck.has("exceed_ability_effects") else "ability_effects", [])
	var any := false
	for e in fx:
		if not (e is Dictionary):
			continue
		any = true
		if str(e.get("condition", "")) != "initiated_strike":
			return false
	return any

func _side_used_character_bonus(side : int) -> bool:
	var pl = _side_player(side)
	return pl != null and bool(pl.used_character_bonus)

func _permanent_bonus_line(side : int = 0) -> String:
	if _ability_bonus_used[side]:
		return "" # (its bonus is in this strike: see _note_ability_bonus)
	var deck : Dictionary = game.player_deck if side == 0 else game.opponent_deck
	var did := str(deck.get("id", ""))
	if did in CANCEL_BONUS_CHARACTERS:
		# (not during a strike, theirs or the opponent's: no cancel can be made then)
		if not _side_turn(side) or _canceled_this_turn(side) or _gem_strike:
			return ""
	elif did in TURN_BONUS_CHARACTERS or (did in PERMANENT_BONUS_CHARACTERS and _initiation_only(side)):
		if not _side_turn(side):
			return ""
		# (Vega's Repel Leap: having used the bonus, it holds off the edge too, until her strike's
		# card is set)
		if did in EDGE_BONUS_CHARACTERS and not _at_arena_edge(side) and not _side_used_character_bonus(side):
			return ""
	elif not did in PERMANENT_BONUS_CHARACTERS and not did in CANCEL_BONUS_CHARACTERS:
		return "" # (for either player: the opponent's box is a reminder of what they can do)
	var pid := Enums.PlayerId.PlayerId_Player if side == 0 else Enums.PlayerId.PlayerId_Opponent
	var exceeded : bool = game.game_wrapper.is_player_exceeded(pid)
	if did == "zato":
		return _zato_bonus_line(pid, exceeded)
	# Shovel & Shield Knight: the bonus movement only works while standing on Shield Knight.
	if did == "shovelshield" and not _on_shield_space(side):
		return ""
	var printed = PERMANENT_BONUS_TEXT.get(did)
	if printed != null:
		return printed[1 if exceeded else 0]
	var key := "ability_effects"
	if deck.has("exceed_ability_effects") and exceeded:
		key = "exceed_ability_effects"
	# The same wording as the ability box ("Hit: If you strike with a normal, Choose: ..."),
	# as one plain line.
	if _perm_tag_re == null:
		_perm_tag_re = RegEx.new()
		_perm_tag_re.compile("\\[[^\\]]*\\]")
	var raw : String = _perm_tag_re.sub(str(GameStrings.get_effects_text(deck.get(key, []))), "", true)
	var lines : Array[String] = []
	for ln in raw.split("\n", false):
		var t : String = ln.strip_edges()
		if t != "":
			lines.append(t)
	return " ".join(lines)

# ---- Shovel & Shield Knight: where Shield Knight is ----------------------------------------
func _side_player(side : int):
	var pid := Enums.PlayerId.PlayerId_Player if side == 0 else Enums.PlayerId.PlayerId_Opponent
	if game.game_wrapper == null or game.game_wrapper.current_game == null:
		return null
	var pl = game.game_wrapper._get_player(pid)
	if pl == null or not pl.has_method("is_buddy_in_play") or pl.buddy_id_to_index.is_empty():
		return null
	return pl

# Standing on Shield Knight's space.
func _on_shield_space(side : int) -> bool:
	var pl = _side_player(side)
	if pl == null or not pl.is_buddy_in_play():
		return false
	return pl.is_in_location(pl.get_buddy_location())

# Shield Knight stands between the two characters (so an attack from the opponent comes from
# the far side of him).
func _shield_between(side : int) -> bool:
	var pl = _side_player(side)
	if pl == null or not pl.is_buddy_in_play():
		return false
	var opp_pid := Enums.PlayerId.PlayerId_Opponent if side == 0 else Enums.PlayerId.PlayerId_Player
	var them := int(game.game_wrapper.get_player_location(opp_pid))
	var me := int(pl.get_closest_occupied_space_to(them))
	var b := int(pl.get_buddy_location())
	return b > mini(me, them) and b < maxi(me, them)

# Stats a character's own ability gives while a board condition holds, for the stat gems:
# exceeded Shovel & Shield Knight, +2 Armor while Shield Knight is between him and the opponent.
# Also boosts placed in a space whose stat change applies while that space is between the two
# characters (Londrekia's Iceflower: +2 Armor each, so two Iceflowers between them give +4).
func _canceled_this_turn(side : int) -> bool:
	var gw = game.game_wrapper
	if gw == null or gw.current_game == null:
		return false
	var pl = gw._get_player(Enums.PlayerId.PlayerId_Player if side == 0 else Enums.PlayerId.PlayerId_Opponent)
	return pl != null and bool(pl.canceled_this_turn)

func _character_cond_stats(side : int) -> Dictionary:
	var out := _space_boost_stats(side)
	# Sol: once he has canceled on his turn, his "+1 Power until end of turn" (+2 exceeded) waits in
	# his Power gem. During a strike the bonus itself is counted, so it isn't added twice.
	if _side_deck_id(side) == "solbadguy" and not _gem_strike and _side_turn(side) and _canceled_this_turn(side):
		var sol_pid := Enums.PlayerId.PlayerId_Player if side == 0 else Enums.PlayerId.PlayerId_Opponent
		var sol_amt := 2 if game.game_wrapper.is_player_exceeded(sol_pid) else 1
		var sol_cur : Array = out.get("Power", [0, 0])
		out["Power"] = [int(sol_cur[0]) + sol_amt, int(sol_cur[1]) + sol_amt]
	# Chun-Li exceeded: +0-1 Range for each of her boosts in play (her attacks get it when set).
	if _side_deck_id(side) == "chunli" and not _gem_strike:
		var cl_pid := Enums.PlayerId.PlayerId_Player if side == 0 else Enums.PlayerId.PlayerId_Opponent
		if game.game_wrapper.current_game != null and game.game_wrapper.is_player_exceeded(cl_pid):
			var cl = game.game_wrapper._get_player(cl_pid)
			var nb : int = cl.get_boosts().size() if cl != null else 0
			if nb > 0:
				var rcur : Array = out.get("Range", [0, 0])
				out["Range"] = [int(rcur[0]), int(rcur[1]) + nb]
	if _side_deck_id(side) != "shovelshield":
		return out
	var pid := Enums.PlayerId.PlayerId_Player if side == 0 else Enums.PlayerId.PlayerId_Opponent
	if game.game_wrapper.is_player_exceeded(pid) and _shield_between(side):
		var cur : Array = out.get("Armor", [0, 0])
		out["Armor"] = [int(cur[0]) + 2, int(cur[1]) + 2]
	return out

# Stat changes from a side's boosts in arena spaces ("boost_space_between_opponent"), for each
# such boost whose space is now between the two characters.
func _space_boost_stats(side : int) -> Dictionary:
	return _space_boost_scan(side)[0]

# The badge statuses those boosts give while their space is between the characters (Iceflower:
# Stun Immune), as kind -> true.
func _space_boost_statuses(side : int) -> Dictionary:
	return _space_boost_scan(side)[1]

# [stats, statuses] from a side's boosts in arena spaces that are between the two characters.
func _space_boost_scan(side : int) -> Array:
	var out := {}
	var statuses := {}
	var gw = game.game_wrapper
	if gw == null or gw.current_game == null or _boost_card_ids[side].is_empty():
		return [out, statuses]
	var pid := Enums.PlayerId.PlayerId_Player if side == 0 else Enums.PlayerId.PlayerId_Opponent
	var opp_pid := Enums.PlayerId.PlayerId_Opponent if side == 0 else Enums.PlayerId.PlayerId_Player
	var me = gw._get_player(pid)
	var them = gw._get_player(opp_pid)
	if me == null or them == null:
		return [out, statuses]
	var pos1 := int(me.get_closest_occupied_space_to(them.arena_location))
	var pos2 := int(them.get_closest_occupied_space_to(me.arena_location))
	var db = gw.get_card_database()
	for id in _boost_card_ids[side]:
		if not me.boost_id_locations.has(id):
			continue
		var bloc := int(me.boost_id_locations[id])
		if not (bloc > mini(pos1, pos2) and bloc < maxi(pos1, pos2)):
			continue
		var lc = db.get_card(id)
		if lc == null:
			continue
		for e in lc.definition.get("boost", {}).get("effects", []):
			if not (e is Dictionary) or str(e.get("condition", "")) != "boost_space_between_opponent":
				continue
			var link = e
			while link is Dictionary:
				var m := RegEx.create_from_string("^(power|speed|armor|guard)up$").search(str(link.get("effect_type", "")))
				if m != null:
					var stat := m.get_string(1).capitalize()
					var amt := int(link.get("amount", 0))
					var cur : Array = out.get(stat, [0, 0])
					out[stat] = [int(cur[0]) + amt, int(cur[1]) + amt]
				elif STATUS_BADGES.has(str(link.get("effect_type", ""))):
					statuses[str(link.get("effect_type", ""))] = true
				link = link.get("and", null)
	# Boosts that depend on where a puppet stands (Inseparable...): their stat changes and badges
	# while the condition holds (the token box's radio button is filled).
	for id in _boost_card_ids[side]:
		var plc = db.get_card(id)
		if plc == null:
			continue
		var pdid := str(plc.definition.get("id", ""))
		if not POSITIONAL_BOOSTS.has(pdid) or not _positional_boost_active(side, pdid):
			continue
		for e in plc.definition.get("boost", {}).get("effects", []):
			if not (e is Dictionary) or not str(e.get("timing", "")) in ["during_strike", "now"]:
				continue
			var plink = e
			while plink is Dictionary:
				var pm := RegEx.create_from_string("^(power|speed|armor|guard)up$").search(str(plink.get("effect_type", "")))
				if pm != null and str(e.get("timing", "")) == "during_strike" and not plink.get("opponent", false):
					var pstat := pm.get_string(1).capitalize()
					var pamt := int(plink.get("amount", 0))
					var pcur : Array = out.get(pstat, [0, 0])
					out[pstat] = [int(pcur[0]) + pamt, int(pcur[1]) + pamt]
				else:
					var bare : Dictionary = plink.duplicate()
					bare.erase("condition")
					bare.erase("and")
					var pkind := _badge_kind(bare)
					if pkind != "" and STATUS_BADGES.has(pkind):
						statuses[pkind] = true
				plink = plink.get("and", null)
	return [out, statuses]

# A positional boost's condition holds now (its puppet is on the board, placed as it needs).
func _positional_boost_active(side : int, def_id : String) -> bool:
	var info : Dictionary = POSITIONAL_BOOSTS.get(def_id, {})
	if info.is_empty() or (info["lines"] as Array).is_empty():
		return false
	for t in _side_tokens(side):
		if str(t["group"]) == str(info["group"]):
			return _token_cond_met(str(info["lines"][0][3]), t, side)
	return false

# A Full Defense boost (dodge attacks from the far side of Shield Knight) is in play for a side.
func _has_full_defense(side : int) -> bool:
	var db = game.game_wrapper.get_card_database()
	for id in _boost_card_ids[side]:
		var lc = db.get_card(id)
		if lc == null:
			continue
		for e in lc.definition.get("boost", {}).get("effects", []):
			if e is Dictionary and str(e.get("effect_type", "")) == "dodge_from_opposite_buddy":
				return true
	return false

var _sk_state : Array = ["", ""] # per side: the last Shield Knight state the gems / badges show
var _sk_dodge : Array = [false, false] # the DODGE badge is up for Full Defense
var _cond_stats_key : Array = ["", ""] # the board-position stats the gems last showed
var _cond_status : Array = [{}, {}] # the badge statuses board positions give now (per side)

func _status_badge_up(side : int, kind : String) -> bool:
	var b = _status_badges[side].get(kind)
	return b != null and is_instance_valid(b) and b.visible and b in _badges[side]

# An attack's token-conditional badge (Shield Boomerang's DODGE): up only while its condition
# holds (the token box's radio button is filled).
var _tok_dodge : Array = [false, false]
func _update_strike_token_badges(side : int) -> void:
	var want := false
	for e in _token_display(side):
		if str(e.get("badge", "")) == "dodge" and _token_cond_met(str(e["lines"][0][3]), e, side):
			want = true
	if want:
		if not _tok_dodge[side] or _dodge_badges[side] == null or not is_instance_valid(_dodge_badges[side]) \
				or not _dodge_badges[side].visible:
			_show_dodge(side, "DODGE")
		_tok_dodge[side] = true
	elif _tok_dodge[side]:
		_tok_dodge[side] = false
		if not _strike_dodge[side] and not _boost_status[side].has("dodge") and not _sk_dodge[side]:
			_hide_dodge(side)

# Each frame: the Armor gem and Full Defense's DODGE badge follow Shield Knight's position.
func _update_shield_knight() -> void:
	if game.game_wrapper == null or game.game_wrapper.current_game == null:
		return
	for side in range(2):
		_update_strike_token_badges(side)
		# (the gems follow board-position stats: Iceflowers, Shield Knight)
		var cond_key := str(_character_cond_stats(side))
		if cond_key != _cond_stats_key[side]:
			_cond_stats_key[side] = cond_key
			_update_gem_values()
		# (and the badges: Iceflower's Stun Immune)
		var cond_st := _space_boost_statuses(side)
		for kind in cond_st:
			if not _cond_status[side].has(kind) or not _status_badge_up(side, kind):
				_show_status(side, kind)
		for kind in _cond_status[side]:
			if not cond_st.has(kind) and not _boost_status[side].has(kind) and not _strike_status[side].has(kind):
				_hide_status(side, kind)
		_cond_status[side] = cond_st
		if _side_deck_id(side) != "shovelshield":
			continue
		var between := _shield_between(side)
		var dodge := between and _has_full_defense(side)
		var key := "%s|%s|%s" % [between, dodge, _character_cond_stats(side).has("Armor")]
		if key == _sk_state[side]:
			# (a strike's end takes the badge away: put it back while it still applies)
			if dodge and (_dodge_badges[side] == null or not is_instance_valid(_dodge_badges[side]) \
					or not _dodge_badges[side].visible):
				_show_dodge(side, DODGE_LINK_SHIELD)
			continue
		_sk_state[side] = key
		_update_gem_values()
		if dodge:
			_sk_dodge[side] = true
			_show_dodge(side, DODGE_LINK_SHIELD)
		elif _sk_dodge[side]:
			_sk_dodge[side] = false
			if not _strike_dodge[side] and not _boost_status[side].has("dodge"):
				_hide_dodge(side)

# Zato: what Eddie does for him depends on whether Eddie is on the board.
func _zato_bonus_line(pid, exceeded : bool) -> String:
	var eddie_in_play := false
	var pl = game.game_wrapper._get_player(pid)
	if pl != null and pl.has_method("is_buddy_in_play") and not pl.buddy_id_to_index.is_empty():
		eddie_in_play = pl.is_buddy_in_play()
	if eddie_in_play:
		return "" # (Eddie's effect is in the token box while he's out)
	if exceeded:
		return "Normal attacks have \"AFTER: You may place Eddie in any space\""
	return "Normal attacks have \"AFTER: You may place Eddie in this attacks range\""

func _update_permanent_bonus() -> void:
	if game.observer_mode or game.game_wrapper == null or game.game_wrapper.current_game == null:
		return
	for side in range(2):
		_update_permanent_bonus_side(side)

func _update_permanent_bonus_side(side : int) -> void:
	var pid := Enums.PlayerId.PlayerId_Player if side == 0 else Enums.PlayerId.PlayerId_Opponent
	var line := _permanent_bonus_line(side)
	var panel = game.player_bonus_panel if side == 0 else game.opponent_bonus_panel
	var label = game.player_bonus_label if side == 0 else game.opponent_bonus_label
	if line == "":
		if _perm_lines[side] != "":
			# The always-shown line no longer applies (e.g. Happy Chaos while exceeded, or
			# Giovanna's turn is over): take it out of the box, keeping any other bonuses there.
			var old : String = _perm_lines[side]
			_perm_lines[side] = ""
			if panel.visible:
				var keep : Array[String] = []
				var raw : String = label.get_parsed_text()
				raw = raw.replace(" \n    ", " ").replace("\n    ", " ")
				for ln in raw.split("\n", false):
					var t := ln.strip_edges()
					if t.begins_with("*"):
						t = t.substr(1).strip_edges()
					if t != "" and not _is_perm_piece(t, old):
						keep.append(t)
				panel.visible = false
				for t in keep:
					game._add_bonus_label_text(pid, t, true)
		return
	var keep_lines : Array[String] = []
	if line != _perm_lines[side]:
		# Rebuilt below with the new text (e.g. after exceeding, or Zato's Eddie coming into or
		# leaving play), keeping any strike bonuses already listed under it.
		var old_line : String = _perm_lines[side]
		_perm_lines[side] = line
		if panel.visible:
			var raw : String = label.get_parsed_text()
			raw = raw.replace(" \n    ", " ").replace("\n    ", " ")
			for ln in raw.split("\n", false):
				var t := ln.strip_edges()
				if t.begins_with("*"):
					t = t.substr(1).strip_edges()
				if t != "" and not _is_perm_piece(t, old_line) and not _is_perm_piece(t, line):
					keep_lines.append(t)
		panel.visible = false
	if not panel.visible:
		# The game hides the box between strikes and turns: bring it straight back with the
		# ability on its first line (the game adds strike bonuses below it).
		game._add_bonus_label_text(pid, line, true)
		for t in keep_lines:
			game._add_bonus_label_text(pid, t, true)

# Same, for either side (0 = player, 1 = opponent). The always-shown ability line (see
# PERMANENT_BONUS_CHARACTERS) is only included when `include_permanent` is set.
func _bonus_effect_text_for(side : int, include_permanent : bool = false) -> String:
	var ps : Array = _bonus_effect_parts(side, include_permanent)
	if ps.size() <= 1:
		return "" if ps.is_empty() else str(ps[0])
	return str(ps[0]) + "; " + "; ".join(PackedStringArray(ps.slice(1)))

# The bonus box's lines, one per box when they're stacked: the always-shown ability lines first
# (one entry), then each strike bonus / reminder.
func _bonus_effect_parts(side : int, include_permanent : bool = false) -> Array:
	if side == 0:
		var pend := _pending_bonus_text()
		if pend != "":
			return [pend]
	var panel = game.player_bonus_panel if side == 0 else game.opponent_bonus_panel
	var label = game.player_bonus_label if side == 0 else game.opponent_bonus_label
	if panel == null or not panel.visible:
		return []
	var raw : String = label.get_parsed_text()
	raw = raw.replace(" \n    ", " ").replace("\n    ", " ")
	var parts : Array[String] = []
	var perm_parts : Array[String] = []
	var pieces := _perm_pieces(side)
	for line in raw.split("\n", false):
		var t := line.strip_edges()
		if t.begins_with("*"):
			t = t.substr(1).strip_edges()
		# The always-shown ability line isn't a bonus for this strike.
		# (A strike bonus the always-shown line already describes isn't listed twice, nor is a
		# leftover always-shown line from the character's other side.)
		if _perm_lines[side] != "" and not t in pieces and _covered_by_permanent(side, t):
			continue
		# (nor is your "When you Exceed" reminder, though it is shown in the box itself)
		if not include_permanent and _exceed_note_shown[side] != "" and t == _exceed_note_shown[side]:
			continue
		if t == "":
			continue
		if not t in pieces and _bonus_line_hidden(side, t):
			continue
		if t in pieces:
			if include_permanent:
				perm_parts.append(t)
		else:
			parts.append(t)
	var out : Array = []
	if not perm_parts.is_empty():
		out.append("\n".join(perm_parts))
	out.append_array(parts)
	return out

# Bonus box lines that only repeat what a status badge shows.
const BADGE_ONLY_LINES := ["critical strike", "ignore armor", "ignore guard", "stun immunity",
	"gain stun immunity", "attack is ex", "your attack is ex", "infused"]

func _bonus_line_hidden(side : int, t : String) -> bool:
	var low := t.to_lower()
	var plain := _norm_bonus(t)
	for b in BADGE_ONLY_LINES:
		if plain == str(b):
			return true
	for k in BONUS_LINES_HIDDEN.get(_side_deck_id(side), []):
		if low.contains(str(k)):
			return true
	return false

# Characters whose set-strike effect depends on having used their character action (the
# strike comes from it): the effect is listed in the bonus effect box from the moment the
# strike is being chosen, like Sol's. Add a character's deck id to do the same for another.
const ACTION_PREVIEW_CHARACTERS := ["ino"]
# Characters whose action bonus only shows once the action itself is confirmed (its cost paid),
# not from the moment the action box is tapped.
const ACTION_PREVIEW_AFTER_CONFIRM := ["ino"]
# The bonus box wording for a character's action bonus, when it differs from the game's.
const ACTION_PREVIEW_TEXT := {
	"ino": "+1 Power",
}
var _perm_tag_re : RegEx

# True when an "used_character_action" effect of this player applies right now.
func _action_effect_applies(p, e) -> bool:
	# Tapping the action box already starts choosing the strike card; the game only counts
	# the action as used once that card is confirmed.
	if game.preparing_character_action and not str(p.deck_def.get("id", "")) in ACTION_PREVIEW_AFTER_CONFIRM:
		return true
	var cg = game.game_wrapper.current_game
	var lg = cg if cg is LocalGame else cg.get("local_game")
	return lg != null and lg.is_effect_condition_met(p, e, LocalStrikeConditions.new())

# The rules text of one effect, plain, on one line.
func _effect_line(e) -> String:
	if _perm_tag_re == null:
		_perm_tag_re = RegEx.new()
		_perm_tag_re.compile("\\[[^\\]]*\\]")
	var raw : String = _perm_tag_re.sub(str(GameStrings.get_effect_text(e, false, true, true, "", true)), "", true)
	var lines : Array[String] = []
	for ln in raw.split("\n", false):
		var t : String = ln.strip_edges()
		if t != "":
			lines.append(t)
	return "; ".join(lines)

func _update_island() -> void:
	if island_root == null:
		return
	_track_pending_action()
	var info := _island_info()
	var red_on : bool = not info.is_empty() and (info["cancel"] >= 0 or info.get("topdeck_pass", false))
	var green_on : bool = not info.is_empty() and info["ok"] >= 0 and not info["ok_disabled"]
	# A mandatory prompt (e.g. discarding down to the hand size) has an OK that is not
	# yet available and no cancel: the island still shows, with a dimmed O, so the
	# player sees what is being asked.
	var waiting : bool = not info.is_empty() and not red_on and not green_on
	var want : bool = red_on or green_on or waiting
	island_green.disabled = waiting
	island_green.modulate = Color(0.5, 0.5, 0.5, 1.0) if waiting else Color.WHITE
	_update_choice_buttons()
	_update_strike_opt_buttons(green_on, want)
	_update_dash_button(waiting and (not _move_choice_map().is_empty() or _pull_any_pick()))
	if want:
		var tag_re := RegEx.new()
		tag_re.compile("\\[[^\\]]*\\]")
		var title : String = tag_re.sub(game.action_menu.instructions_label.text, "", true).strip_edges()
		# The island does its own wrapping: the prompt's own line breaks would stack on top of it
		# (e.g. "0" alone on a line above "force generated").
		title = title.replace("\n", " ")
		title = _with_action_name(title)
		if _topdeck_picking():
			title = _topdeck_title()
		var gauge_pass := _gauge_pass_info()
		if not gauge_pass.is_empty():
			title = gauge_pass["title"]
		var count_title := _count_choice_title()
		if count_title != "":
			title = count_title
		var life_title := _life_force_title()
		if life_title != "":
			title = life_title
		var move_map := _move_choice_map()
		if not move_map.is_empty() and gauge_pass.is_empty() and move_map.get("pass_on_space", false):
			title = "Choose a space"
		elif not move_map.is_empty() and gauge_pass.is_empty():
			title = "Tap a highlighted space to move there"
			# Pushes / pulls (Area Shift, Grasp...) move the opponent: say who.
			if move_map.get("moves_opponent", false):
				var opp_name : String = str(game.opponent_name_label.text).strip_edges()
				if opp_name != "":
					title = "Tap a highlighted space to move %s" % opp_name
		if _pull_any_pick():
			title = "Select a space to Pull opponent to"
		if _infusion_pick():
			title = "%s (pay one Gauge for Infusion)" % str(game.infusion_decision_return_tag)
		if not _reveal_pick_info().is_empty():
			title = "Select the revealed card to discard it, or X to pass"
		if _is_cost_wild():
			title += " (X: Wild Swing instead)"
		if _is_strike_pick():
			var face_name := _face_attack_name()
			if _ws_pending_live():
				title = "Strike with a Wild Swing? (Tap the deck again to cancel)"
			elif face_name != "":
				title = "Tap your character or the extra cards icon to Strike with %s, or select a card" % face_name
			elif game.ui_sub_state == game.UISubState.UISubState_SelectCards_StrikeCard:
				title = "Select a card, two copies to EX, or tap the deck to Wild Swing"
			else:
				title += " (Tap the deck to Wild Swing)"
			# ("Strike or Pass", asked as the strike pick: X passes)
			if game.phone_strike_choice_pass >= 0:
				title += ", or cancel"
			var tx := _strike_extra()
			if bool(tx.get("prepaid", false)):
				tx = {} # (already paid: nothing to say)
			var opt_label := _strike_options_label()
			if opt_label != "" and not bool(tx.get("via_choice", false)) and not tx.is_empty():
				title += " (pay %s %s for %s)" % [_count_word(int(tx["max"])), str(tx["unit"]), str(tx["label"])]
			if opt_label != "":
				title += " (%s)" % opt_label
			elif not tx.is_empty():
				title += " (pay %s%s %s for %s)" % ["up to " if bool(tx.get("per", false)) else "",
						_count_word(int(tx["max"])), str(tx["unit"]), str(tx["label"])]
			var bonus := _bonus_effect_text()
			if bonus != "":
				title += " [Bonus Effect active: %s]" % bonus
		# A card is picked for a boost: word the prompt like the "select a card, then tap
		# the red area" confirmation.
		if green_on and game.ui_state == game.UIState.UIState_SelectCards \
				and game.ui_sub_state == game.UISubState.UISubState_SelectCards_PlayBoost:
			title = "Are you sure you want to Boost?"
			var sel : Array = game.selected_cards
			if game.is_ex_transform_pair(sel):
				# (two copies of a transform card: an EX Transform)
				title = "Are you sure you want to EX Transform?"
				var plc = game.game_wrapper.get_card_database().get_card(sel[0].card_id)
				if plc != null and str(plc.definition["boost"]["display_name"]) != "":
					title += " (%s)" % str(plc.definition["boost"]["display_name"])
			elif sel.size() == 1 and sel[0] != null:
				var lc = game.game_wrapper.get_card_database().get_card(sel[0].card_id)
				if lc != null:
					# (one transform card: it EX Transforms with another copy from your hand)
					if str(lc.definition["boost"]["boost_type"]) == "transform" \
							and str(game.select_boost_options.get("limitation", "")) == "":
						title = "Are you sure you want to EX Transform?"
					var bname := str(lc.definition["boost"]["display_name"])
					if bname != "":
						title += " (%s)" % bname
		# Island not laid out yet (width ~0): wrapping now would stack the text into a
		# tall narrow column. Wait for a real width.
		if title != _island_title and island_rect.size.x - 28.0 >= 120.0:
			_island_title = title
			# Manual wrapping (no autowrap: it can measure at width 0 and grow huge).
			island_tab_label.autowrap_mode = TextServer.AUTOWRAP_OFF
			island_tab_label.clip_text = false
			island_tab_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			var avail : float = island_rect.size.x - 28.0
			var tfont : Font = island_tab_label.get_theme_font("font")
			var tfs := 22
			while tfs > 15 and tfont.get_string_size(title, HORIZONTAL_ALIGNMENT_LEFT, -1, tfs).x + 4.0 > avail:
				tfs -= 1
			# Greedy word wrap into at most 2 lines at this size.
			var lines : Array[String] = []
			var cur := ""
			for word in title.split(" ", false):
				var trial : String = word if cur == "" else cur + " " + word
				if cur != "" and tfont.get_string_size(trial, HORIZONTAL_ALIGNMENT_LEFT, -1, tfs).x + 4.0 > avail and lines.size() < (2 if title.contains("[Bonus Effect active") else 1):
					lines.append(cur)
					cur = word
				else:
					cur = trial
			lines.append(cur)
			var wrapped := "\n".join(lines)
			island_tab_label.text = wrapped
			island_tab_label.add_theme_font_size_override("font_size", tfs)
			island_tab_label.custom_minimum_size = Vector2.ZERO
			island_tab.custom_minimum_size = Vector2.ZERO
			island_tab.reset_size()
			_apply_island.call_deferred()
		var split_t := 0.5
		if red_on and not green_on:
			split_t = 1.0
		elif (green_on or waiting) and not red_on:
			split_t = 0.0
		if not is_equal_approx(split_t, _island_split_target):
			var first := _island_split_target < 0.0 or not _island_want
			_island_split_target = split_t
			if _island_split_tween != null and _island_split_tween.is_valid():
				_island_split_tween.kill()
			if first:
				_island_split = split_t
				_apply_island()
			else:
				_island_split_tween = create_tween().set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
				_island_split_tween.tween_method(func(v : float): _island_split = v; _apply_island(), _island_split, split_t, 0.25)
	_update_confirm_banner(want)
	if want != _island_want:
		_island_want = want
		if want and _island_sparkle != null:
			_island_sparkle.burst() # draw the eye to the buttons as the island appears
		if _island_vis_tween != null and _island_vis_tween.is_valid():
			_island_vis_tween.kill()
		_island_vis_tween = create_tween().set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
		_island_vis_tween.tween_method(func(v : float): _island_vis = v; _apply_island(), _island_vis, 1.0 if want else 0.0, 0.25)
		if not want:
			_island_split_target = -1.0

func _island_press(confirm : bool) -> void:
	var info := _island_info()
	if info.is_empty():
		return
	if confirm and strike_stage != null and (_is_strike_pick() or info.get("ws_pending", false)) \
			and (_strike_pick_initiating() or _extra_paid_now()):
		strike_stage.hold_mini_for_action(3.0) # (it grows into the STRIKE banner: one banner)
	if info.get("topdeck_pass", false) and not confirm:
		game._on_instructions_cancel_button_pressed()
		return
	if info.get("ws_pending", false):
		_ws_pending = false
		if not confirm:
			# X backs right out of the strike (to the turn menu), as tapping the blue area again
			# does. (A strike that can't be cancelled, e.g. a response: the wild swing is just let
			# go, and you're still choosing a card.)
			if int(info.get("cancel", -1)) >= 0:
				game.action_menu._on_choice_pressed(int(info["cancel"]))
			else:
				game._update_buttons()
			return
	if _topdeck_picking():
		if _choice_count() > 0:
			_choice_press(1 if confirm else 0) # the selected card's first two options
		elif confirm and int(info["ok"]) >= 0:
			game._on_instructions_ok_button_pressed(int(info["ok"]))
		return
	var idx : int = info["ok"] if confirm else info["cancel"]
	var was_infuse_pick := _infusion_pick()
	if idx >= 0:
		game.action_menu._on_choice_pressed(idx)
		if was_infuse_pick and confirm:
			_auto_confirm_after_infuse()

# Phone controls: the action menu starts minimized (just the eye icon + prompt)
# whenever it is a plain "choose an action" list or an OK / Cancel prompt; real
# decisions (effect choices etc.) keep it expanded so nothing is hidden.
func _update_menu_minimize() -> void:
	var g = game
	var am : ActionMenu = g.action_menu
	if not g.action_menu_container.visible:
		_menu_sig = ""
		return
	var texts : Array = []
	for c in g.current_action_menu_choices:
		texts.append(str(c.get("text", "")))
	var sig : String = am.instructions_label.text + "|" + "|".join(texts) + "|" + str(g.ui_state)
	if sig == _menu_sig:
		return
	_menu_sig = sig
	var minimize : bool = g.ui_state == g.UIState.UIState_PickTurnAction
	if not minimize:
		minimize = true
		for t in texts:
			var is_mulligan_pass : bool = t == "Pass" and ("OK" in texts or g.ui_sub_state == g.UISubState.UISubState_SelectCards_Mulligan or g.ui_state == g.UIState.UIState_SelectArenaLocation)
			var is_wild : bool = t == "Wild Swing" and (_is_strike_pick() or _is_cost_wild())
			# (the face-up attack is struck with from the character / extra cards icon)
			var is_face : bool = t.begins_with("Strike with ") and _face_attack_pick()
			var is_no_infuse : bool = t.ends_with("Without Infusing") and _infusion_pick()
			if not (t == "OK" or t == "Confirm" or t.begins_with("Cancel") or is_mulligan_pass or is_wild or is_face or is_no_infuse):
				minimize = false
		if am.number_panel.visible and _life_force_values().is_empty():
			minimize = false # (Life spent as Force is picked above the island instead)
		if _choice_count() > 0 or not _move_choice_map().is_empty() or not _reveal_pick_info().is_empty() \
				or _topdeck_picking() or not _gauge_pass_info().is_empty() or not _range_picks().is_empty():
			minimize = true # effect options live in the island / on the arena instead
	if minimize == am.showing:
		am._on_show_hide_button_pressed()

# The hand icon in white with dark outlines (around the hand and between the fingers), so it
# reads as a hand, not a flat silhouette. The stock icon is pale gold with darker gold
# outlines: map its brightness from outline (dark) to fill (white).
func _hand_glyph_texture() -> Texture2D:
	var img : Image = (load("res://assets/icons/hand.png") as Texture2D).get_image()
	if img.is_compressed():
		img.decompress()
	img.convert(Image.FORMAT_RGBA8)
	var outline := Color(0.08, 0.08, 0.14)
	var w := img.get_width()
	var h := img.get_height()
	# Brightness 0 (outline) .. 1 (fill) for every visible pixel.
	var tv := PackedFloat32Array()
	tv.resize(w * h)
	for py in h:
		for px in w:
			var c := img.get_pixel(px, py)
			var lum := 0.299 * c.r + 0.587 * c.g + 0.114 * c.b
			tv[py * w + px] = clampf((lum - 0.66) / (0.88 - 0.66), 0.0, 1.0) if c.a > 0.0 else 1.0
	# The finger lines are a single pixel wide; widen them sideways so they stay visible when
	# the icon is drawn small.
	var out := tv.duplicate()
	for py in h:
		for px in range(1, w - 1):
			if img.get_pixel(px, py).a > 0.5:
				out[py * w + px] = minf(tv[py * w + px], minf(tv[py * w + px - 1], tv[py * w + px + 1]))
	for py in h:
		for px in w:
			var c := img.get_pixel(px, py)
			if c.a <= 0.0:
				continue
			var o := outline.lerp(Color.WHITE, out[py * w + px])
			img.set_pixel(px, py, Color(o.r, o.g, o.b, c.a))
	return ImageTexture.create_from_image(img)

func _white_texture(tex : Texture2D) -> Texture2D:
	var img : Image = tex.get_image()
	if img.is_compressed():
		img.decompress()
	for py in img.get_height():
		for px in img.get_width():
			img.set_pixel(px, py, Color(1, 1, 1, img.get_pixel(px, py).a))
	return ImageTexture.create_from_image(img)

func _opp_icon_pos(i : int) -> Vector2:
	var slot := _bottom_slot_size()
	if i == 0:
		return Vector2(8.0, opp_bar_y + 10.0) # sealed: left edge, mirroring the player's
	return Vector2(W - 8.0 - slot.x - (2 - i) * (slot.x + 8.0), opp_bar_y + 10.0)

# Center of the opponent's hand, between their sealed and deck icons.
func _opp_hand_center() -> Vector2:
	var slot := _bottom_slot_size()
	var left := _opp_icon_pos(0).x + slot.x
	var right := _opp_hand_right_x()
	return Vector2((left + right) / 2.0, _opp_icon_pos(0).y + slot.y / 2.0)

# The right edge of the opponent's hand area: their hand icon, or their asterisk (extra cards)
# icon when it is shown (it sits just left of the hand icon).
func _opp_hand_right_x() -> float:
	var star = star_buttons[1] if star_buttons.size() > 1 else null
	if star != null and is_instance_valid(star) and star.visible:
		return star.position.x
	return _opp_hand_icon_pos().x

# The range (min x, max x) the opponent's hand card *centres* may use: between their sealed icon
# and their hand icon (or asterisk icon), leaving room for half a card at each end.
func opp_hand_span() -> Vector2:
	var slot := _bottom_slot_size()
	var half_card : float = CardBase.get_opponent_hand_card_size().x / 2.0
	var left := _opp_icon_pos(0).x + slot.x + 6.0 + half_card
	var right := _opp_hand_right_x() - 6.0 - half_card
	if right < left:
		var mid := (left + right) / 2.0
		return Vector2(mid, mid)
	return Vector2(left, right)

# The opponent's hand icon: just left of their deck (yours sits left of your deck, too).
func _opp_hand_icon_pos() -> Vector2:
	var slot := _bottom_slot_size()
	return Vector2(_opp_icon_pos(1).x - 8.0 - slot.x, _opp_icon_pos(1).y)

func _layout_hand_pile(side : int, pos : Vector2, slot : Vector2) -> void:
	if hand_pile_rects[side] == null:
		return
	_set_rect(hand_pile_rects[side], Rect2(pos, slot))
	var gs := slot.x * 0.62
	_set_rect(hand_pile_glyphs[side], Rect2(pos + Vector2((slot.x - gs) / 2.0, slot.y * 0.16), Vector2(gs, gs)))
	var l : Label = hand_pile_labels[side]
	l.position = pos + Vector2(0, slot.y - 30)
	l.size = Vector2(slot.x, 28)

# Boost boxes sit on the bottom edge of their area and grow upward with their text;
# the asterisk / overdrive buttons and bonus panels ride on top of them.
var _boost_shown_h : Array = [-1.0, -1.0]
var _boost_anim : Array = [[0.0, 0.0, 1.0], [0.0, 0.0, 1.0]] # per side: [from, to, progress 0..1]
const BOOST_SLIDE_TIME := 0.55 # (seconds at the animation pace)
const BOOST_TEXT_FADE := 0.3

# The boost zone (a Node2D) only shows its children inside the given size, from its top-left:
# it draws that rect as a mask (CLIP_CHILDREN_ONLY: the mask itself isn't shown).
func _clip_boost_zone(zone : Node2D, size : Vector2) -> void:
	if not zone.has_meta("phone_clip"):
		zone.clip_children = CanvasItem.CLIP_CHILDREN_ONLY
		zone.draw.connect(func():
			var sz : Vector2 = zone.get_meta("phone_clip")
			zone.draw_rect(Rect2(Vector2.ZERO, sz), Color.WHITE))
	if zone.get_meta("phone_clip", Vector2.ZERO) != size:
		zone.set_meta("phone_clip", size)
		zone.queue_redraw()

func _update_boost_layout() -> void:
	if not _built:
		return
	var zone_w := W / 2.0 - 8.0
	# Both boost boxes sit above an icon-row's worth of space (the opponent's icons; the same
	# height on the player's side, which keeps the opponent's hand from covering it).
	# (The bottom edge touches the top of the metallic border of the opponent bar below:
	# that bar starts 10 px above the icon row.)
	var bottoms := [gauge_y - 4.0, gauge_y - 4.0] # (just above the gauge strip)
	var xs := [4.0, W / 2.0 + 4.0]
	var names := ["PlayerBoostZone", "OpponentBoostZone"]
	var bonus := ["PlayerStrike/CharBonusPanel", "OpponentStrike/CharBonusPanel"]
	for i in range(2):
		var zone = game.get_node_or_null(names[i])
		if zone == null:
			continue
		var om : MarginContainer = zone.get_node("OuterMargin")
		var fx : RichTextLabel = zone.get_node("OuterMargin/BoostPanel/InnerMargin/BoostVBox/BoostEffects")
		var holder_i = game.get_node_or_null("AllCards/PlayerBoosts" if i == 0 else "AllCards/OpponentBoosts")
		var has_boost_text : bool
		if SEPARATE_BOOST_BOXES:
			# One box per boost (and one for the lines of no boost), stacked: see set_boost_sections.
			fx.visible = false
			has_boost_text = _update_boost_section_boxes(i, zone, _non_token_boost_count(holder_i))
		else:
			fx.visible = fx.text.strip_edges() != ""
			has_boost_text = fx.visible
		# (nothing in play: no box at all - it slides down out of sight)
		var h := om.get_combined_minimum_size().y if has_boost_text else 0.0
		# The box slides smoothly up / down (out from behind the gauge strip) as its height
		# changes: the shown height eases toward the real one, and the zone clips its contents
		# to the shown part.
		# (a slow, smooth slide: eased in and out over BOOST_SLIDE_TIME whenever the height to show
		# changes; new boxes' text fades in once it is done)
		var shown : float = _boost_shown_h[i]
		if SEPARATE_BOOST_BOXES and _boost_leaving[i] and has_boost_text:
			# (a box closing: the stack follows it down exactly, no slide of its own)
			shown = h
			_boost_anim[i] = [h, h, 1.0]
		elif shown < 0.0:
			shown = h
			_boost_anim[i] = [h, h, 1.0]
		else:
			var an : Array = _boost_anim[i]
			if not is_equal_approx(float(an[1]), h):
				an = [shown, h, 0.0]
			if float(an[2]) < 1.0:
				an[2] = minf(1.0, float(an[2]) + get_process_delta_time() * ANIM_PACE / BOOST_SLIDE_TIME)
				var k : float = float(an[2])
				var e := k * k * (3.0 - 2.0 * k) # (smoothstep: eases in and out)
				shown = lerpf(float(an[0]), float(an[1]), e)
				if float(an[2]) >= 1.0:
					shown = h
					_fade_in_new_boost_text(zone)
			else:
				shown = h
				_fade_in_new_boost_text(zone)
			_boost_anim[i] = an
		_boost_shown_h[i] = shown
		zone.visible = shown > 0.5
		_clip_boost_zone(zone, Vector2(zone_w, shown))
		om.size = Vector2(zone_w, maxf(h, shown))
		# (the contents sit on the box's bottom edge, so a box growing in shows its bottom first and
		# grows upward from there, rather than its top first coming down)
		om.position.y = shown - om.size.y
		zone.position = Vector2(xs[i], bottoms[i] - shown)
		var fire = zone.get_node_or_null("BoostFire")
		if fire != null:
			fire.visible = not SEPARATE_BOOST_BOXES # (each boost box has its own fire then)
			fire.position = om.position
			fire.size = Vector2(zone_w, maxf(h, shown))
			var holder = game.get_node_or_null("AllCards/PlayerBoosts" if i == 0 else "AllCards/OpponentBoosts")
			fire.set_level(_non_token_boost_count(holder))
		var top : float = zone.position.y
		var od := overdrive_buttons[i]
		od.z_index = 12 # above the ice bonus box they overlap
		od.position.y = top - 40.0
		od.position.x = 6.0 if i == 0 else W - 6.0 - od.get_combined_minimum_size().x
		var bp = game.get_node_or_null(bonus[i])
		if bp != null:
			# The ice popup sits directly on top of its boost window: the player's at the
			# right end (the asterisk / overdrive buttons are at the left), the opponent's
			# at the left end.
			var bt : Label = bp.get_node_or_null("MarginContainer/VBox/BonusText")
			if bt != null:
				# (several bonus lines: one box each, stacked like the boost and token boxes; this box
				# holds the first)
				var bparts : Array = _bonus_effect_parts(i, true)
				_bonus_parts[i] = bparts
				_fit_bonus_label(bt, str(bparts[0]) if not bparts.is_empty() else "")
			bp.size = Vector2(bp.size.x, 0.0)
			bp.size = bp.get_combined_minimum_size()

			# Same size and place as the boost window's collapsed box, right on top of it
			# (the asterisk / overdrive buttons overlap it).
			bp.position = Vector2(xs[i], top - bp.size.y - 2.0)
		var above : float = top
		if bp != null and bp.visible:
			above = bp.position.y
		above = _place_extra_bonus_boxes(i, bp, above)
		# Season 3: the strike's Critical effects in their own fiery box, on top of the bonus box.
		above = _place_crit_box(i, xs[i], above, zone_w, bp)
		# Season 2: the transforms, in their obsidian box.
		above = _place_transform_box(i, xs[i], above, zone_w, bp)
		# The tokens on the board, on parchment, on top of those.
		var token_top := _place_token_box(i, xs[i], above, zone_w, bp)
		if token_top < above and od.visible:
			od.position.y = minf(od.position.y, token_top - 40.0) # (clear of the token icons)
		above = token_top
		if USE_STAT_GEMS:
			var gems_top := _place_stat_gems(i, xs[i], above - 3.0, zone_w)
			if gems_top < above - 3.0:
				od.position.y = gems_top - 40.0 # (the overdrive button rides above the gems)


# Fits a bonus box's text: see _update_boost_layout.
func _fit_bonus_label(bt : Label, txt : String) -> void:
	if bt.text != txt:
		bt.text = txt
	# Every line is the same height (BONUS_LINE_H), whatever the font size: the text
	# starts at BONUS_FONT_MAX and shrinks until it fits on one line, else on two. Only
	# once it is down to BONUS_FONT_MIN does the box grow to three or more lines.
	var avail : float = W / 2.0 - 8.0 - 16.0
	var bfont : Font = bt.get_theme_font("font")
	if str(bt.get_meta("fit_txt", "\u0001")) != txt: # (only when the text changes)
		bt.set_meta("fit_txt", txt)
		var fs := BONUS_FONT_MAX
		# One line, if a font size down to the minimum makes it fit...
		while fs > BONUS_FONT_MIN and bfont.get_string_size(txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x > avail - 6.0:
			fs -= 1
		var one_line : bool = bfont.get_string_size(txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x <= avail - 6.0
		if not one_line:
			# ...else the largest size that wraps to two lines.
			fs = BONUS_FONT_MAX
			var ms : Vector2 = bfont.get_multiline_string_size(txt, HORIZONTAL_ALIGNMENT_LEFT, avail - 6.0, fs)
			while fs > BONUS_FONT_MIN and ms.y > bfont.get_height(fs) * 2.0 + 1.0:
				fs -= 1
				ms = bfont.get_multiline_string_size(txt, HORIZONTAL_ALIGNMENT_LEFT, avail - 6.0, fs)
		bt.add_theme_font_size_override("font_size", fs)
		# (the gap between lines makes up the difference to the fixed line height)
		bt.add_theme_constant_override("line_spacing", int(BONUS_LINE_H - bfont.get_height(fs)))
		bt.autowrap_mode = TextServer.AUTOWRAP_OFF if one_line else TextServer.AUTOWRAP_WORD_SMART
	bt.size = Vector2(avail, 0.0)
	# The box is exactly as tall as the lines the label really wraps to (each
	# BONUS_LINE_H): the label's own minimum height isn't used (on the phone it came out
	# a line too tall), its height is worked out here from its lines instead.
	bt.clip_text = true
	bt.max_lines_visible = -1
	var real_lines : int = maxi(1, bt.get_line_count())
	var text_h : float = real_lines * BONUS_LINE_H + 2.0
	var want_min := Vector2(avail, ceilf(text_h))
	if bt.custom_minimum_size != want_min:
		bt.custom_minimum_size = want_min

# The bonus box's other lines, when there are several: each in an ice box of its own (a copy of
# the bonus box), stacked on top of it.
var _bonus_parts : Array = [[], []]
var _bonus_extra : Array = [[], []]
func _place_extra_bonus_boxes(side : int, bp, above : float) -> float:
	var parts : Array = _bonus_parts[side] if bp != null and bp.visible else []
	var need : int = maxi(0, parts.size() - 1)
	var boxes : Array = _bonus_extra[side]
	while boxes.size() < need:
		var nb : Control = bp.duplicate()
		nb.name = "BonusExtra%d_%d" % [side, boxes.size()]
		nb.set_meta("extra_bonus", true)
		bp.get_parent().add_child(nb)
		boxes.append(nb)
	for k in range(boxes.size()):
		var box : Control = boxes[k]
		if not is_instance_valid(box):
			continue
		if k >= need:
			box.visible = false
			continue
		var bt2 : Label = box.get_node_or_null("MarginContainer/VBox/BonusText")
		if bt2 == null:
			continue
		_fit_bonus_label(bt2, str(parts[k + 1]))
		box.size = Vector2(bp.size.x, 0.0)
		box.size = box.get_combined_minimum_size()
		box.z_index = bp.z_index
		if not box.visible:
			box.visible = true
			_grow_in(box)
		box.position = Vector2(bp.position.x, above - box.size.y - 3.0)
		above = box.position.y
	return above

# ---- Separate boost boxes -------------------------------------------------------------------
# Instead of one boost box listing every boost, each boost in play gets a small box of its own
# (wood and fire, like the boost box), stacked on top of one another; lines that belong to no
# boost (Overdrive Active!, a once-per-game mechanic...) share one more box at the bottom, and an instant boost
# being resolved has its own on top. Every box burns as brightly as the one boost box would (up
# to three boosts in play). The stack still slides up from behind the gauge strip as one, and a
# tap on any of it opens the boost window. Turn this off to go back to the single boost box.
const SEPARATE_BOOST_BOXES := true
const BOOST_SECTION_GAP := 4
var _boost_sections : Array = [[], []] # per side: the boxes' texts, bottom (oldest) box first
var _boost_sections_sig : Array = ["", ""]

# Game.update_boost_summary: each boost's lines (`sections`: {card_id, name, lines}), the lines
# that belong to no boost, and the instant boost being resolved.
func set_boost_sections(side : int, sections : Array, misc_lines : Array, resolving : String) -> void:
	# Each box: [key (which boost it is: it keeps its own box), text], bottom box first.
	var texts : Array = []
	for sec in sections:
		var t := _boost_section_text("\n".join(PackedStringArray(sec["lines"])))
		if t == "":
			t = "[b]%s[/b]" % str(sec["name"]) # (all its lines went to the gems / badges)
		texts.append(["card%d" % int(sec["card_id"]), color_stat_text(t)])
	var misc := _boost_section_text("\n".join(PackedStringArray(misc_lines)))
	if misc != "":
		texts.push_front(["misc", color_stat_text(misc)]) # (the bottom box)
	if resolving != "":
		texts.append(["resolving", color_stat_text(resolving)])
	_boost_sections[side] = texts

# A box's text as the boost box shows it: lines that are only stat changes go to the gems.
func _boost_section_text(text : String) -> String:
	if _stat_tok_re == null:
		combine_stat_lines("") # (makes the regexes)
	text = text.replace(" to gauge", " to Gauge")
	var kept : Array[String] = []
	for ln in text.split("\n"):
		var plain := _bb_tag_re.sub(ln, "", true).strip_edges()
		if plain == "":
			continue
		if ln.contains("[TF]") or not USE_STAT_GEMS:
			kept.append(ln)
			continue
		if _is_pure_stat(plain):
			continue
		var segs := ln.split(". ")
		var keep_segs : Array[String] = []
		for seg in segs:
			var sp := _bb_tag_re.sub(seg, "", true).strip_edges()
			if not (sp != "" and _is_pure_stat(sp)):
				keep_segs.append(seg)
		var rebuilt := ". ".join(keep_segs).strip_edges()
		if _bb_tag_re.sub(rebuilt, "", true).strip_edges() != "":
			kept.append(rebuilt)
	return "\n".join(kept)

# Builds / updates a side's stack of boost boxes inside its boost zone. True when there is any.
func _update_boost_section_boxes(side : int, zone : Node, fire_level : int) -> bool:
	var vbox : VBoxContainer = zone.get_node("OuterMargin/BoostPanel/InnerMargin/BoostVBox")
	var stack : VBoxContainer = vbox.get_node_or_null("Sections")
	if stack == null:
		stack = VBoxContainer.new()
		stack.name = "Sections"
		stack.mouse_filter = Control.MOUSE_FILTER_IGNORE
		stack.add_theme_constant_override("separation", BOOST_SECTION_GAP)
		vbox.add_child(stack)
		var im : MarginContainer = zone.get_node("OuterMargin/BoostPanel/InnerMargin")
		for m in ["margin_left", "margin_right"]:
			im.add_theme_constant_override(m, 0)
	var entries : Array = _boost_sections[side]
	# (newest on top, like a pile: the first boost played is the bottom box)
	var shown : Array = entries.duplicate()
	shown.reverse()
	var sig := ""
	for en in shown:
		sig += "%s\u0002%s\u0001" % [en[0], en[1]]
	if sig != _boost_sections_sig[side]:
		_boost_sections_sig[side] = sig
		# Each boost keeps its own box (so the others don't change as one comes or goes); a new
		# box's text fades in once the stack has finished growing to make room for it.
		var by_key := {}
		for box in stack.get_children():
			if not box.has_meta("leaving"):
				by_key[str(box.get_meta("key", ""))] = box
		var keep := {}
		for k in range(shown.size()):
			var key := str(shown[k][0])
			var box = by_key.get(key)
			if box == null:
				box = _make_boost_section_box()
				box.set_meta("key", key)
				stack.add_child(box)
				var nl : RichTextLabel = box.get_node("Margin/Text")
				nl.modulate.a = 0.0
				box.set_meta("fade_in", true)
			keep[key] = true
			stack.move_child(box, k)
			var lab : RichTextLabel = box.get_node("Margin/Text")
			if lab.text != str(shown[k][1]):
				lab.text = str(shown[k][1])
		for key in by_key:
			if not keep.has(key):
				_close_boost_section_box(by_key[key], stack)
	var leaving := false
	for box in stack.get_children():
		if box.has_meta("leaving"):
			leaving = leaving or not box.is_queued_for_deletion()
			continue
		var fire = box.get_node("Fire")
		fire.set_level(fire_level)
	_boost_leaving[side] = leaving
	return not shown.is_empty() or leaving

# A boost's box closing (the boost has left play): the reverse of how it opened - its text fades
# out, then the box shrinks away smoothly from the top down to nothing (the boxes above it come
# down with it), and it's gone.
var _boost_leaving : Array = [false, false] # per side: a box is closing (the stack follows it)

func _close_boost_section_box(box : Control, stack : VBoxContainer) -> void:
	var at := box.get_index()
	var full : Vector2 = box.size
	# (in a plain holder of its own that clips it, so it can shrink below its contents' size)
	var holder := Control.new()
	holder.set_meta("leaving", true)
	holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
	holder.clip_contents = true
	holder.custom_minimum_size = Vector2(0.0, full.y)
	stack.remove_child(box)
	stack.add_child(holder)
	stack.move_child(holder, at)
	holder.add_child(box)
	box.position = Vector2.ZERO
	box.size = full
	var lab : RichTextLabel = box.get_node("Margin/Text")
	var t := holder.create_tween()
	t.tween_property(lab, "modulate:a", 0.0, BOOST_TEXT_FADE).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN)
	# (the box keeps to its holder's bottom edge: its top goes first, as its bottom came first)
	t.tween_method(func(hh : float):
		if not is_instance_valid(holder):
			return
		holder.custom_minimum_size.y = hh
		box.position.y = hh - full.y,
		full.y, 0.0, BOOST_SLIDE_TIME).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	t.tween_callback(holder.queue_free)

# Once a side's stack has finished sliding to its new height: its new boxes' text fades in.
func _fade_in_new_boost_text(zone : Node) -> void:
	var stack = zone.get_node_or_null("OuterMargin/BoostPanel/InnerMargin/BoostVBox/Sections")
	if stack == null:
		return
	for box in stack.get_children():
		if box.has_meta("fade_in"):
			box.remove_meta("fade_in")
			var lab : RichTextLabel = box.get_node("Margin/Text")
			var t := lab.create_tween()
			t.tween_property(lab, "modulate:a", 1.0, BOOST_TEXT_FADE).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)

func _make_boost_section_box() -> PanelContainer:
	var box := PanelContainer.new()
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.add_theme_stylebox_override("panel", StyleBoxEmpty.new())
	var fire : Control = load("res://scenes/game/boost_fire.gd").new()
	fire.name = "Fire"
	fire.modulate.a = 0.55 # (as see-through as the boost box's own fire)
	box.add_child(fire)
	var mc := MarginContainer.new()
	mc.name = "Margin"
	mc.mouse_filter = Control.MOUSE_FILTER_IGNORE
	for m in ["margin_left", "margin_right"]:
		mc.add_theme_constant_override(m, 8)
	for m in ["margin_top", "margin_bottom"]:
		mc.add_theme_constant_override(m, 4)
	box.add_child(mc)
	var lab := RichTextLabel.new()
	lab.name = "Text"
	lab.bbcode_enabled = true
	lab.fit_content = true
	lab.scroll_active = false
	lab.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	lab.mouse_filter = Control.MOUSE_FILTER_IGNORE
	for fk in ["normal_font_size", "bold_font_size", "italics_font_size", "bold_italics_font_size", "mono_font_size"]:
		lab.add_theme_font_size_override(fk, 25)
	lab.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.95))
	lab.add_theme_constant_override("outline_size", 6)
	mc.add_child(lab)
	return box

# ---- Tokens: the parchment token box and the token reference window --------------------------
# Everything a player has placed on the board (puppets, Lightning Rods, boosts set in a space...)
# is listed in a box of old parchment of its own, on top of that player's boost / bonus / Critical
# boxes: per token, a small copy of its arena icon, its trigger keyword (ON, OPEN, BETWEEN...)
# and what it does. Boosts set in a space are listed there instead of in the boost box. Tapping
# the box opens the token reference window (also used to pick a token boost when the game asks
# for one of that player's boosts).

# By token (its buddy id without the copy number: see _token_group): its name in the window and
# its lines in the box, [trigger keyword, text] ("" = no keyword).
# By token (its buddy id without the copy number: see _token_group): its name in the window and
# its lines in the box: [trigger keyword ("" = none), text, whose position the trigger depends on
# ("player": the token's owner, red; "enemy": the opponent, blue; "both": purple; "a|b": one per
# part of an "x or y" keyword), the condition its radio button follows (see _token_cond_met)].
const TOKEN_INFO := {
	"georgexiii": {"name": "King George", "lines": [["ON", "[b]After:[/b] Deal 3 damage", "enemy", "enemy_on"]]},
	"impishgypsophila": {"name": "Impish Gypsophila", "lines": [["ON", "[b]Hit:[/b] +1 Power, Push or Pull 0-1", "enemy", "enemy_on"]]},
	"ivyblossom": {"name": "Ivy Blossom", "lines": [["ON", "[b]Cleanup:[/b] Deal 1 damage, Sustain", "enemy", "enemy_on"]]},
	"lightningrod": {"name": "Lightning Rod", "lines": [["ON", "[b]After:[/b] May recur for 2 damage", "enemy", "enemy_on"]]},
	"dissolve": {"name": "Dissolve", "lines": [["IN RANGE", "[b]Before:[/b] +0-1 Range, +2 Power, +1 Gauge", "player", "in_range"]]},
	"shadowoverspace": {"name": "Shadow Over Space", "lines": [["OPEN", "[b]After:[/b] Move here or -1 Gauge and recur", "both", "open"]]},
	"shiftingsands": {"name": "Shifting Sands", "lines": [["ON", "[b]Before:[/b] +1 Power, Push or Pull 1", "enemy", "enemy_on"]]},
	"scheme": {"name": "Scheme", "lines": [["AT RANGE 3", "[b]After:[/b] Draw 1, Move 0-1", "player", "range3"]]},
	"webtrap": {"name": "Web Trap", "lines": [["STOP", "(enemy during Strike): Push 1, Pull 1, or Advantage", "enemy", "enemy_on"]]},
	"snowblossom": {"name": "Ice Flower", "lines": [["BETWEEN", "+2 Armor, Stun Immunity", "both", "between"]]},
	"burrowinghorror": {"name": "Burrowing Horror", "lines": [["OPEN", "Move here", "both", "open"]]},
	"xotlanianpillar": {"name": "Xotlanian Pillar", "lines": [["", "Range Link", "", ""]]},
	"icespike": {"name": "Ice Spike", "lines": [["ON", "[b]Hit:[/b] May remove for +2(+3) Power", "enemy", "enemy_on"]]},
	"mantenbo": {"name": "Mantenbo", "lines": [["ON", "[b]Hit:[/b] May remove for +1 Power, Advantage", "enemy", "enemy_on"]]},
	"eddie": {"name": "Eddie", "lines": [["", "Special/Ultra Link", "", ""], ["", "[b]Hit:[/b] gain Advantage", "", ""],
			["", "[b]Cleanup:[/b] remove Eddie", "", ""]]},
	"nirvana": {"name": "Nirvana", "lines": [["PINCER", "Special/Ultra +1 Power, +1 Speed. Opponent may attack Nirvana", "both", "pincer"]]},
	"shieldknight": {"name": "Shield Knight", "lines": [["ON", "Advance/Close +0-1", "player", "player_on"]],
			"exceeded_lines": [["ON", "Advance/Close +0-1", "player", "player_on"], ["BETWEEN", "+2 Armor", "both", "between"]]},
	"gravitron": {"name": "Gravitron", "lines": [["ON", "Move opponent 1", "player", "player_on"],
			["OPEN", "Pull 1 towards Gravitron", "both", "open"]]},
	"djanette_spellcircle": {"name": "Spell Circle", "lines": [["", "Special/Ultra Link", "", ""]]},
	"ouroboros": {"name": "Ouroboros", "lines": [["", "Move 1 or fake it", "", ""]]},
	"azhi": {"name": "Azhi Dahaka", "lines": [["", "Special/Ultra Link", "", ""]]},
	"hilda_condensitygloom": {"name": "Condensity Gloom", "lines": [["", "Self Link, [b]After:[/b] May move here", "", ""]]},
	"merkava_ipersistentlycling": {"name": "I, Persistently Cling", "lines": [["", "Self Link, Missed, [b]After:[/b] recur", "", ""]]},
	"serena_default": {"name": "Serena", "lines": [["", "Special/Ultra Link", "", ""]]},
	"burrow": {"name": "Burrow", "lines": [["OPEN", "[b]Before:[/b] Move here", "both", "open"]],
			"exceeded_lines": [["OPEN", "[b]Before:[/b] Move here, +2 Power", "both", "open"]]},
}
# Keyword ink by whose position matters: on the parchment box, and (lighter) in the window.
const TOKEN_WHO_INK := {"player": Color(0.72, 0.10, 0.08), "enemy": Color(0.10, 0.24, 0.74), "both": Color(0.47, 0.13, 0.60)}
const TOKEN_WHO_LIGHT := {"player": Color(1.0, 0.45, 0.40), "enemy": Color(0.50, 0.68, 1.0), "both": Color(0.82, 0.55, 1.0)}
const TOKEN_FONT := 18
const TOKEN_ICON := 30.0
const TOKEN_RADIO := 24.0
const TOKEN_INK := Color(0.24, 0.14, 0.05)
var _token_boxes : Array = [null, null]
var _token_sig : Array = ["", ""]
var _token_icon_cache : Dictionary = {}
var _token_window_pending : int = -1 # (the side whose token window is being opened)

# Boosts whose effect depends on where a puppet stands (by card id): listed in the token box
# (under that puppet's own lines, with its icon) instead of the boost box. "group": the puppet's
# token group, "buddy": its buddy id (for the icon while it isn't on the board), "lines": as in
# TOKEN_INFO.
const POSITIONAL_BOOSTS := {
	"shovelshield_tandemattack": {"group": "shieldknight", "buddy": "shieldknight",
			"lines": [["ON", "+3 Power, +3 Armor, Grounded", "player", "player_on"]]}, # Inseparable
	"shovelshield_shieldgong": {"group": "shieldknight", "buddy": "shieldknight",
			"lines": [["BETWEEN", "Dodge", "both", "between"]]}, # Full Defense
	"carlclover_laetabiliscantata": {"group": "nirvana", "buddy": "nirvana_active",
			"lines": [["PINCER", "[b]Hit:[/b] +3 Power", "both", "pincer_or_on"]]}, # Duet
	"zato_amorphous": {"group": "eddie", "buddy": "eddie",
			"lines": [["PINCER", "[b]Hit:[/b] +3 Power", "both", "pincer"]]}, # Feel a Fear
}

# Attacks with effects that depend on where a token stands (by card id): while the attack is in
# a strike (and face up), listed in the token box under that token, like POSITIONAL_BOOSTS.
# "badge": a badge that shows only while the condition holds ("dodge": a plain DODGE badge).
const STRIKE_TOKEN_LINES := {
	"shovelshield_shieldboomerang": {"group": "shieldknight", "buddy": "shieldknight", "badge": "dodge",
			"lines": [["AT RANGE 2-4", "Dodge", "enemy", "enemy_range:2:4"]]}, # Shield Boomerang
	"kokonoe_brokenbunkerassault": {"group": "gravitron", "buddy": "gravitron",
			"lines": [["ON", "[b]Hit:[/b] +2 Power", "player", "player_on"]]},
	"litchi_ninegatesofheaven": {"group": "mantenbo", "buddy": "mantenbo",
			"lines": [["ON", "[b]Before:[/b] Advance 3, then +6 Power", "player", "player_on"]]},
	"litchi_unarmedlunge": {"group": "mantenbo", "buddy": "mantenbo",
			"lines": [["PINCER", "[b]Before:[/b] Close 3", "both", "pincer"]]},
	"polar_icicledrop": {"group": "icespike", "buddy": "icespike1",
			"lines": [["ON", "Can hit", "enemy", "enemy_on"]]},
	"polar_polarplow": {"group": "icespike", "buddy": "icespike1",
			"lines": [["BETWEEN", "-1 Power each", "both", "between"]]},
}

# A side's attack in the current strike, once it may be shown (theirs once face up): its
# definition, or {} when there is none.
func _visible_strike_def(side : int) -> Dictionary:
	if not _gem_strike or int(_strike_card_ids[side]) < 0 or (side == 1 and not _strike_revealed):
		return {}
	var lc = game.game_wrapper.get_card_database().get_card(int(_strike_card_ids[side]))
	return lc.definition if lc != null else {}

# A boost that is set in a space (Web Trap, Dissolve, Scheme...), or one that depends on where a
# puppet stands (Inseparable...): shown in the token box, not as a boost box line.
func is_token_boost(card_def : Dictionary) -> bool:
	return card_def.has("linked_buddy_id") or POSITIONAL_BOOSTS.has(str(card_def.get("id", "")))

# What a side's token box lists: its tokens, each followed by the boosts in play that depend on
# where it stands (those carry their own "lines", "name" and the boost's card id).
func _token_display(side : int) -> Array:
	var tokens : Array = _side_tokens(side)
	var holder = game.get_node_or_null("AllCards/PlayerBoosts" if side == 0 else "AllCards/OpponentBoosts")
	if holder == null:
		return tokens
	var db = game.game_wrapper.get_card_database()
	var extra : Array = []
	for c in holder.get_children():
		if not (c is CardBase) or c.card_id < 0:
			continue
		var lc = db.get_card(c.card_id)
		if lc == null or not POSITIONAL_BOOSTS.has(str(lc.definition.get("id", ""))):
			continue
		var info : Dictionary = POSITIONAL_BOOSTS[str(lc.definition["id"])]
		var tok = null
		for t in tokens:
			if str(t["group"]) == str(info["group"]):
				tok = t
		extra.append({"group": str(info["group"]), "count": 1,
				"buddy_ids": tok["buddy_ids"] if tok != null else [str(info["buddy"])],
				"card_ids": [int(c.card_id)], "loc": tok["loc"] if tok != null else 10,
				"locs": tok["locs"] if tok != null else [], "lines": info["lines"],
				"name": str(lc.definition.get("boost", {}).get("display_name", "")), "positional": true})
	# The attack in the strike, when its effects depend on where a token stands (Shield Boomerang...).
	var sdef := _visible_strike_def(side)
	if STRIKE_TOKEN_LINES.has(str(sdef.get("id", ""))):
		var sinfo : Dictionary = STRIKE_TOKEN_LINES[str(sdef["id"])]
		var stok = null
		for t in tokens:
			if str(t["group"]) == str(sinfo["group"]):
				stok = t
		extra.append({"group": str(sinfo["group"]), "count": 1,
				"buddy_ids": stok["buddy_ids"] if stok != null else [str(sinfo["buddy"])],
				"card_ids": [int(_strike_card_ids[side])], "loc": stok["loc"] if stok != null else 10,
				"locs": stok["locs"] if stok != null else [], "lines": sinfo["lines"],
				"name": str(sdef.get("display_name", "")), "badge": str(sinfo.get("badge", "")), "strike": true})
	var out : Array = []
	for t in tokens:
		out.append(t)
		for x in extra:
			if str(x["group"]) == str(t["group"]) and not x.has("placed"):
				x["placed"] = true
				out.append(x)
	for x in extra:
		if not x.has("placed"):
			out.append(x)
	return out

# A box / window entry's lines: a positional boost's own, else its token's.
func _entry_lines(e : Dictionary, side : int) -> Array:
	if e.has("lines"):
		return e["lines"]
	return _token_lines(str(e["group"]), side)

func _token_group(buddy_id : String) -> String:
	if buddy_id.begins_with("nirvana"):
		return "nirvana"
	if buddy_id.begins_with("ouroboros"):
		return "ouroboros"
	var re := RegEx.create_from_string("[A-Z]?\\d+$")
	return re.sub(buddy_id, "")

func _token_lines(group : String, side : int) -> Array:
	var info : Dictionary = TOKEN_INFO.get(group, {})
	if info.has("exceeded_lines"):
		var pid := Enums.PlayerId.PlayerId_Player if side == 0 else Enums.PlayerId.PlayerId_Opponent
		if game.game_wrapper.current_game != null and game.game_wrapper.is_player_exceeded(pid):
			return info["exceeded_lines"]
	return info.get("lines", [])

func _token_name(group : String, buddy_id : String = "") -> String:
	var info : Dictionary = TOKEN_INFO.get(group, {})
	if info.has("name"):
		return str(info["name"])
	return buddy_id.capitalize()

# The tokens a side has on the board, one entry per kind (copies counted), in board order:
# {group, count, buddy_ids, card_ids (the boost / Lightning Rod cards behind it), loc}.
func _side_tokens(side : int) -> Array:
	var by_group := {}
	var out : Array = []
	if game == null or game.game_wrapper.current_game == null:
		return out
	var pid := Enums.PlayerId.PlayerId_Player if side == 0 else Enums.PlayerId.PlayerId_Opponent
	var boost_map : Dictionary = {}
	var player = game.game_wrapper._get_player(pid)
	if player != null and "boost_buddy_card_id_to_buddy_id_map" in player:
		boost_map = player.boost_buddy_card_id_to_buddy_id_map
	for key in aux_markers:
		var en : Dictionary = aux_markers[key]
		var ch = en["ch"]
		if not is_instance_valid(ch) or not ch.visible or _is_lightning_rod(ch):
			continue
		if int(en["loc"]) < 1 or int(en["loc"]) > 9 or bool(en["mine"]) != (side == 0):
			continue
		if not ch.has_method("get_buddy_id"):
			continue
		var bid := str(ch.get_buddy_id())
		if bid == "":
			continue
		var grp := _token_group(bid)
		if not by_group.has(grp):
			by_group[grp] = {"group": grp, "count": 0, "buddy_ids": [], "card_ids": [], "loc": int(en["loc"]), "locs": []}
			out.append(by_group[grp])
		var entry : Dictionary = by_group[grp]
		entry["count"] += 1
		entry["buddy_ids"].append(bid)
		entry["locs"].append(int(en["loc"]))
		entry["loc"] = mini(int(entry["loc"]), int(en["loc"]))
		for cid in boost_map:
			if str(boost_map[cid]) == bid:
				entry["card_ids"].append(int(cid))
	var tracking : Dictionary = game.player_lightningrod_tracking if side == 0 else game.opponent_lightningrod_tracking
	var rods : Dictionary = {"group": "lightningrod", "count": 0, "buddy_ids": [], "card_ids": [], "loc": 10, "locs": []}
	for loc in tracking:
		var ids : Array = tracking[loc].get("card_ids", [])
		if ids.is_empty():
			continue
		rods["count"] += ids.size()
		rods["loc"] = mini(int(rods["loc"]), int(loc))
		rods["locs"].append(int(loc))
		for cid in ids:
			rods["card_ids"].append(int(cid))
	if int(rods["count"]) > 0:
		out.append(rods)
	out.sort_custom(func(a, b): return int(a["loc"]) < int(b["loc"]) or (int(a["loc"]) == int(b["loc"]) and str(a["group"]) < str(b["group"])))
	return out

# A token's small icon: its arena picture (Eddie's face, Lightning Rods' bolt...).
func _token_icon(entry : Dictionary, side : int) -> Texture2D:
	var group := str(entry["group"])
	if group == "lightningrod":
		return load("res://assets/icons/lightning.png") as Texture2D
	var bid : String = str(entry["buddy_ids"][0]) if not (entry["buddy_ids"] as Array).is_empty() else group
	var key := "%s|%d" % [bid, side]
	if _token_icon_cache.has(key) and _token_icon_cache[key] != null:
		return _token_icon_cache[key]
	var tex : Texture2D = _eddie_face(side == 0, 1.0, bid)
	_token_icon_cache[key] = tex
	return tex

func _token_icon_rect(entry : Dictionary, side : int, sz : float) -> TextureRect:
	var ic := TextureRect.new()
	ic.custom_minimum_size = Vector2(sz, sz)
	ic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	ic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	ic.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	ic.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ic.texture = _token_icon(entry, side)
	if "nirvana_disabled" in entry["buddy_ids"] and not "nirvana_active" in entry["buddy_ids"]:
		ic.modulate = Color(0.55, 0.55, 0.55)
	return ic

# A keyword in its colour (by whose position triggers it): "ON or OPEN" colours each part.
func _token_keyword_bbcode(kw : String, who : String, light : bool) -> String:
	var inks : Dictionary = TOKEN_WHO_LIGHT if light else TOKEN_WHO_INK
	var parts := kw.split(" or ")
	var whos := who.split("|")
	var out : Array = []
	for k in range(parts.size()):
		var w : String = whos[mini(k, whos.size() - 1)]
		var col : Color = inks.get(w, TOKEN_INK if not light else Color.WHITE)
		out.append("[color=#%s]%s[/color]" % [col.to_html(false), parts[k]])
	return "[b]%s[/b]" % " or ".join(PackedStringArray(out))

# A keyword + text line, as rich text: the keyword in bold coloured ink, then the text.
func _token_line_bbcode(line : Array, light : bool = false) -> String:
	var kw := str(line[0])
	var txt := str(line[1])
	if kw == "":
		return txt
	return "%s  %s" % [_token_keyword_bbcode(kw, str(line[2]) if line.size() > 2 else "", light), txt]

# Whether a token line's trigger condition holds right now (its radio button is filled):
# enemy_on / player_on (that player stands on one of the token's spaces), open (one of its
# spaces is empty), between (one is between the players), pincer (the opponent is between the
# owner and the token), range3 (the owner is at range 3 of it), in_range (during a strike, it is
# in the owner's attack range, towards the opponent), player_on_or_open.
func _token_cond_met(cond : String, entry : Dictionary, side : int) -> bool:
	if cond == "" or game.game_wrapper.current_game == null:
		return false
	var me = game.game_wrapper._get_player(Enums.PlayerId.PlayerId_Player if side == 0 else Enums.PlayerId.PlayerId_Opponent)
	var them = game.game_wrapper._get_player(Enums.PlayerId.PlayerId_Opponent if side == 0 else Enums.PlayerId.PlayerId_Player)
	if me == null or them == null:
		return false
	var rng_lo := -1
	var rng_hi := -1
	if cond.begins_with("enemy_range:"):
		var rp := cond.split(":")
		rng_lo = int(rp[1])
		rng_hi = int(rp[2])
	for loc in entry.get("locs", []):
		var l := int(loc)
		if rng_lo >= 0:
			if them.is_in_range_of_location(l, rng_lo, rng_hi): return true
			continue
		var mine_on : bool = me.is_in_location(l)
		var their_on : bool = them.is_in_location(l)
		match cond:
			"enemy_on":
				if their_on: return true
			"player_on":
				if mine_on: return true
			"open":
				if not mine_on and not their_on: return true
			"player_on_or_open":
				if mine_on or not their_on: return true
			"between":
				var lo := mini(int(me.arena_location), int(them.arena_location))
				var hi := maxi(int(me.arena_location), int(them.arena_location))
				if l > lo and l < hi and not mine_on and not their_on: return true
			"pincer", "pincer_or_on":
				var mp := int(me.arena_location)
				var op := int(them.arena_location)
				if (mp < op and op < l) or (l < op and op < mp): return true
				if cond == "pincer_or_on" and their_on: return true
			"range3":
				if me.is_in_range_of_location(l, 3, 3): return true
			"in_range":
				if _token_in_attack_range(me, them, l, side): return true
	return false

# Carmine's Dissolve: during a strike, in the owner's attack range and on the opponent's side.
func _token_in_attack_range(me, them, l : int, side : int) -> bool:
	if int(_strike_card_ids[side]) < 0:
		return false # (its attack isn't revealed yet: nothing to give away)
	var lg = game.game_wrapper.current_game
	if not (lg is LocalGame) and "local_game" in lg:
		lg = lg.local_game
	if lg == null or not ("active_strike" in lg) or lg.active_strike == null:
		return false
	var card = lg.active_strike.get_player_card(me)
	if card == null:
		return false
	var self_pos : int = lg.get_attack_origin(me, them.arena_location)
	var opp_pos : int = them.get_closest_occupied_space_to(me.arena_location)
	if (self_pos < opp_pos and self_pos > l) or (self_pos > opp_pos and self_pos < l):
		return false
	return lg.is_location_in_range(me, card, l)

func _place_token_box(side : int, x : float, above : float, w : float, near : Control) -> float:
	var tokens : Array = _token_display(side)
	var box : PanelContainer = _token_boxes[side]
	if tokens.is_empty():
		if box != null and is_instance_valid(box):
			box.visible = false
		_token_sig[side] = ""
		return above
	if box == null or not is_instance_valid(box):
		box = PanelContainer.new()
		box.name = "TokenBox%d" % side
		box.mouse_filter = Control.MOUSE_FILTER_IGNORE
		box.add_theme_stylebox_override("panel", StyleBoxEmpty.new())
		var paper = load("res://scenes/game/parchment_bg.gd").new()
		paper.name = "Paper"
		box.add_child(paper)
		var mc := MarginContainer.new()
		mc.name = "Margin"
		mc.mouse_filter = Control.MOUSE_FILTER_IGNORE
		for m in ["margin_left", "margin_right"]:
			mc.add_theme_constant_override(m, 10)
		for m in ["margin_top", "margin_bottom"]:
			mc.add_theme_constant_override(m, 7)
		box.add_child(mc)
		var rows := VBoxContainer.new()
		rows.name = "Rows"
		rows.mouse_filter = Control.MOUSE_FILTER_IGNORE
		rows.add_theme_constant_override("separation", 4)
		mc.add_child(rows)
		# The whole box takes the taps: it opens the token reference window.
		var tap := _invisible_button()
		tap.name = "Tap"
		tap.pressed.connect(func(): open_token_window(side))
		box.add_child(tap)
		var parent : Node = near.get_parent() if near != null else backdrop
		parent.add_child(box)
		if near != null:
			box.z_index = near.z_index
		_token_boxes[side] = box
		_token_sig[side] = ""
	# The rows are only made again when the tokens (or their wording) change.
	var sig := ""
	for e in tokens:
		sig += "%s:%d:%s;" % [e["group"], int(e["count"]), str(_entry_lines(e, side))]
	var rows_node : VBoxContainer = box.get_node("Margin/Rows")
	if sig != _token_sig[side]:
		_token_sig[side] = sig
		for c in rows_node.get_children():
			rows_node.remove_child(c)
			c.queue_free()
		var text_w : float = w - 20.0 - TOKEN_ICON - TOKEN_RADIO - 16.0
		for ei in range(tokens.size()):
			var e : Dictionary = tokens[ei]
			var lines : Array = _entry_lines(e, side)
			if lines.is_empty():
				lines = [["", "[b]%s[/b]" % _token_name(str(e["group"]))]]
			for li in range(lines.size()):
				var row := HBoxContainer.new()
				row.add_theme_constant_override("separation", 8)
				row.mouse_filter = Control.MOUSE_FILTER_IGNORE
				if li == 0:
					var ic := _token_icon_rect(e, side, TOKEN_ICON)
					if int(e["count"]) > 1:
						var cnt := Label.new()
						cnt.text = "x%d" % int(e["count"])
						cnt.add_theme_font_size_override("font_size", 13)
						cnt.add_theme_color_override("font_color", Color.WHITE)
						cnt.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.95))
						cnt.add_theme_constant_override("outline_size", 4)
						cnt.position = Vector2(TOKEN_ICON - 16.0, TOKEN_ICON - 15.0)
						cnt.mouse_filter = Control.MOUSE_FILTER_IGNORE
						ic.add_child(cnt)
					row.add_child(ic)
				else:
					var pad := Control.new()
					pad.custom_minimum_size = Vector2(TOKEN_ICON, 0.0)
					pad.mouse_filter = Control.MOUSE_FILTER_IGNORE
					row.add_child(pad)
				var lab := RichTextLabel.new()
				lab.bbcode_enabled = true
				lab.fit_content = true
				lab.scroll_active = false
				lab.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
				lab.custom_minimum_size = Vector2(text_w, 0.0)
				lab.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				lab.size_flags_vertical = Control.SIZE_SHRINK_CENTER
				lab.mouse_filter = Control.MOUSE_FILTER_IGNORE
				for fk in ["normal_font_size", "bold_font_size", "italics_font_size", "bold_italics_font_size"]:
					lab.add_theme_font_size_override(fk, TOKEN_FONT)
				lab.add_theme_color_override("default_color", TOKEN_INK)
				lab.text = _token_line_bbcode(lines[li])
				row.add_child(lab)
				# The radio button (as on Out of the Box's action circles), against the edge nearest
				# the screen's center: filled while the line's trigger condition holds.
				if str(lines[li][0]) != "" and lines[li].size() > 3 and str(lines[li][3]) != "":
					var radio := TextureRect.new()
					radio.name = "Radio"
					radio.custom_minimum_size = Vector2(TOKEN_RADIO, TOKEN_RADIO)
					radio.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
					radio.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
					radio.size_flags_vertical = Control.SIZE_SHRINK_CENTER
					radio.mouse_filter = Control.MOUSE_FILTER_IGNORE
					radio.set_meta("token_cond", str(lines[li][3]))
					radio.set_meta("token_index", ei)
					radio.texture = load(ACTION_CIRCLE_EMPTY)
					row.add_child(radio)
					if side == 1:
						row.move_child(radio, 0) # (the opponent's box: its left edge is nearest the center)
				else:
					var rpad := Control.new()
					rpad.custom_minimum_size = Vector2(TOKEN_RADIO, 0.0)
					rpad.mouse_filter = Control.MOUSE_FILTER_IGNORE
					row.add_child(rpad)
					if side == 1:
						row.move_child(rpad, 0)
				rows_node.add_child(row)
	# The radio buttons follow the board every frame.
	var filled_tex : Texture2D = load(ACTION_CIRCLE_FILLED)
	var empty_tex : Texture2D = load(ACTION_CIRCLE_EMPTY)
	for row in rows_node.get_children():
		var radio = row.get_node_or_null("Radio")
		if radio == null:
			continue
		var ti := int(radio.get_meta("token_index", -1))
		var ent = tokens[ti] if ti >= 0 and ti < tokens.size() else null
		var on : bool = ent != null and _token_cond_met(str(radio.get_meta("token_cond", "")), ent, side)
		var want : Texture2D = filled_tex if on else empty_tex
		if radio.texture != want:
			radio.texture = want
	box.size = Vector2(w, 0.0)
	box.size = box.get_combined_minimum_size()
	if not box.visible:
		box.visible = true
		_grow_in(box)
	# (in the parent's own coordinates, like the bonus box it sits on)
	box.position = Vector2(x, above - box.size.y - 3.0)
	return box.position.y

# How many boosts in a boost area are not tokens or transforms (the boost box's flames follow them).
func _non_token_boost_count(holder) -> int:
	if holder == null:
		return 0
	var db = game.game_wrapper.get_card_database()
	var n := 0
	for c in holder.get_children():
		var lc = db.get_card(c.card_id) if c is CardBase and c.card_id >= 0 else null
		if lc == null or not (is_token_boost(lc.definition) or is_transform_def(lc.definition)):
			n += 1
	return n

# ---- The transform box (Season 2) ------------------------------------------------------------
# A side's transforms are listed in a box of their own, of glassy obsidian framed like a Season 2
# special (obsidian_bg.gd), stacked with the bonus / Critical / token boxes: one line per
# transform effect, without the boost box's [TF] marker. A tap opens the transform reference
# window (that side's boost window underneath, showing only the transforms; its rows are picked
# from when an effect asks for a transform).
const TRANSFORM_FONT := 18
var _transform_lines : Array = [[], []] # per side, from Game.update_boost_summary
var _transform_boxes : Array = [null, null]
var _transform_window_pending : int = -1

func is_transform_def(card_def : Dictionary) -> bool:
	return str(card_def.get("boost", {}).get("boost_type", "")) == "transform"

func set_transform_lines(side : int, lines : Array) -> void:
	_transform_lines[side] = lines

func _place_transform_box(side : int, x : float, above : float, w : float, near : Control) -> float:
	var lines : Array = _transform_lines[side]
	var box : PanelContainer = _transform_boxes[side]
	if lines.is_empty():
		if box != null and is_instance_valid(box):
			box.visible = false
		return above
	if box == null or not is_instance_valid(box):
		box = PanelContainer.new()
		box.name = "TransformBox%d" % side
		box.mouse_filter = Control.MOUSE_FILTER_IGNORE
		box.add_theme_stylebox_override("panel", StyleBoxEmpty.new())
		var glass = load("res://scenes/game/obsidian_bg.gd").new()
		glass.name = "Glass"
		box.add_child(glass)
		var mc := MarginContainer.new()
		mc.name = "Margin"
		mc.mouse_filter = Control.MOUSE_FILTER_IGNORE
		for m in ["margin_left", "margin_right"]:
			mc.add_theme_constant_override(m, 16)
		for m in ["margin_top", "margin_bottom"]:
			mc.add_theme_constant_override(m, 10)
		box.add_child(mc)
		var lab := RichTextLabel.new()
		lab.name = "Text"
		lab.mouse_filter = Control.MOUSE_FILTER_IGNORE
		lab.bbcode_enabled = true
		lab.fit_content = true
		lab.scroll_active = false
		lab.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		for fk in ["normal_font_size", "bold_font_size", "italics_font_size", "bold_italics_font_size"]:
			lab.add_theme_font_size_override(fk, TRANSFORM_FONT)
		lab.add_theme_color_override("default_color", Color(0.93, 0.91, 0.98))
		lab.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.95))
		lab.add_theme_constant_override("outline_size", 5)
		mc.add_child(lab)
		# The whole box takes the taps: it opens the transform reference window.
		var tap := _invisible_button()
		tap.name = "Tap"
		tap.pressed.connect(func(): open_transform_window(side))
		box.add_child(tap)
		var parent : Node = near.get_parent() if near != null else backdrop
		parent.add_child(box)
		if near != null:
			box.z_index = near.z_index
		_transform_boxes[side] = box
	var lab2 : RichTextLabel = box.get_node("Margin/Text")
	var txt := "[center]%s[/center]" % color_stat_text("\n".join(PackedStringArray(lines)))
	if lab2.text != txt:
		lab2.text = txt
	lab2.custom_minimum_size = Vector2(w - 32.0, 0.0)
	box.size = Vector2(w, 0.0)
	box.size = box.get_combined_minimum_size()
	if not box.visible:
		box.visible = true
		_grow_in(box)
	box.position = Vector2(x, above - box.size.y - 3.0)
	return box.position.y

# Opens (or closes) a side's transform reference window: that side's boost window, showing only
# the transforms (see _build_reference_list).
func open_transform_window(side : int) -> void:
	if game.card_popout_parent.get_child_count() > 0:
		var cur = game.card_popout_parent.get_child(0)
		var was_tf : bool = int(cur.get_meta("transform_window", -1)) == side
		game.close_popout()
		if was_tf:
			return
	_transform_window_pending = side
	if side == 0:
		game._on_player_boost_zone_clicked_zone()
	else:
		game._on_opponent_boost_zone_clicked_zone()
	_transform_window_pending = -1

# An effect asking you to pick one of your transforms (e.g. Tournelouse sealing one).
func _transform_pick() -> bool:
	return game.ui_state == game.UIState.UIState_SelectCards and game.is_tournelouse_transform_zone_choice()

# Opens (or closes) a side's token reference window. It is that side's boost window underneath
# (so a token boost can be picked from it when the game asks for one of their boosts), showing
# the tokens instead of the boosts.
func open_token_window(side : int) -> void:
	if game.card_popout_parent.get_child_count() > 0:
		var cur = game.card_popout_parent.get_child(0)
		var was_tokens : bool = int(cur.get_meta("token_window", -1)) == side
		game.close_popout()
		if was_tokens:
			return
	_token_window_pending = side
	if side == 0:
		game._on_player_boost_zone_clicked_zone()
	else:
		game._on_opponent_boost_zone_clicked_zone()
	_token_window_pending = -1

# The token window's guide: a box in the top half of the screen, centered, explaining just what the
# tokens listed use: each keyword (and Link) spelled out for that token and those players, the
# keyword colours that appear, and the radio button when a keyword does. It goes away with the
# window.
# Keyword -> text: {token} the token's name, {owner} its owner's name, {who} whose position the
# keyword follows ("the opponent", {owner}, "a player"; {WhoName}: the opponent by name), {you}
# "you" in your own window (the owner's name in the opponent's), {opp} the owner's opponent by
# name, {range} an AT RANGE's range.
const TOKEN_KEYWORD_HELP := {
	"ON": "{Who} is standing on {token}'s space",
	"OPEN": "Nobody is standing on {token}'s space",
	"BETWEEN": "{token} is between {you} and the opponent",
	"PINCER": "The opponent is between {you} and {token}",
	"IN RANGE": "If {token} is between {you} and the opponent and in {owner}'s Range",
	"AT RANGE": "{WhoName} is at Range {range} from {token}",
	"STOP": "{opp} stops on {token}'s space during a strike",
}
# Link lines (no keyword: the line's text starts with the link) -> what they mean.
const TOKEN_LINK_HELP := {
	"Special/Ultra Link": "Special and Ultra attacks calculate Range from {token}'s space",
	"Range Link": "Attacks calculate Range from {token}'s space",
	"Self Link": "{token} calculates its Range from its own space",
}
var _token_tip : Control = null

func _token_help_text(t : String, token : String, owner : String, who : String, rng : String,
		you : String = "you", opp : String = "the opponent") -> String:
	var who_s := "A player"
	var who_n := "A player"
	if who == "enemy":
		who_s = "The opponent"
		who_n = opp
	elif who == "player":
		who_s = owner
		who_n = owner
	t = t.replace("{Who}", who_s).replace("{WhoName}", who_n).replace("{token}", token) \
			.replace("{owner}", owner).replace("{you}", you).replace("{opp}", opp).replace("{range}", rng)
	# (the opponent's window: "the opponent" there is you, so it says your name)
	if you != "you":
		t = t.replace("The opponent", opp).replace("the opponent", opp)
	return t

func _show_token_tooltip(side : int, entries : Array) -> void:
	_hide_token_tooltip()
	var owner := _ref_player_name(side == 0).strip_edges()
	var opp := _ref_player_name(side != 0).strip_edges()
	var you := "you" if side == 0 else owner
	var lines : Array = []
	var whos := {}
	var any_kw := false
	for e in entries:
		var token := _token_name(str(e.get("group", "")))
		for line in _entry_lines(e, side):
			var kw := str(line[0])
			var who_parts : Array = str(line[2]).split("|")
			var parts : Array = kw.split(" or ")
			for pi in range(parts.size()):
				var k : String = str(parts[pi]).strip_edges()
				if k == "":
					continue
				var who : String = str(who_parts[mini(pi, who_parts.size() - 1)])
				var key := k
				var rng := ""
				if k.begins_with("AT RANGE"):
					key = "AT RANGE"
					rng = k.substr(8).strip_edges()
				if not TOKEN_KEYWORD_HELP.has(key):
					continue
				any_kw = true
				if who != "":
					whos[who] = true
				var ln := "[b]%s[/b]: %s" % [k, _token_help_text(TOKEN_KEYWORD_HELP[key], token, owner, who, rng, you, opp)]
				if not ln in lines:
					lines.append(ln)
			if kw == "":
				var plain := RegEx.create_from_string("\\[[^\\]]*\\]").sub(str(line[1]), "", true).strip_edges()
				for link in TOKEN_LINK_HELP:
					if plain.begins_with(link):
						var ln2 := "[b]%s[/b]: %s" % [link, _token_help_text(TOKEN_LINK_HELP[link], token, owner, "", "", you, opp)]
						if not ln2 in lines:
							lines.append(ln2)
	if lines.is_empty():
		return # (nothing to explain)
	if not whos.is_empty():
		var cols : Array = []
		if whos.has("player"):
			cols.append("[b][color=#%s]Red[/color][/b]: %s" % [TOKEN_WHO_LIGHT["player"].to_html(false), owner])
		if whos.has("enemy"):
			cols.append("[b][color=#%s]Blue[/color][/b]: %s" % [TOKEN_WHO_LIGHT["enemy"].to_html(false), opp])
		if whos.has("both"):
			cols.append("[b][color=#%s]Purple[/color][/b]: both players" % TOKEN_WHO_LIGHT["both"].to_html(false))
		lines.append(", ".join(PackedStringArray(cols)))
	if any_kw:
		lines.append("[img width=22 height=22]%s[/img] Filled: The condition is currently met, [img width=22 height=22]%s[/img] Empty: The condition is not met" % [ACTION_CIRCLE_FILLED, ACTION_CIRCLE_EMPTY])
	var box := PanelContainer.new()
	box.name = "TokenTip"
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.z_as_relative = false
	box.z_index = 32 # (over the board, under card previews)
	box.add_theme_stylebox_override("panel", StyleBoxEmpty.new())
	var paper = load("res://scenes/game/parchment_bg.gd").new()
	box.add_child(paper)
	var mc := MarginContainer.new()
	mc.mouse_filter = Control.MOUSE_FILTER_IGNORE
	for m in ["margin_left", "margin_right"]:
		mc.add_theme_constant_override(m, 16)
	for m in ["margin_top", "margin_bottom"]:
		mc.add_theme_constant_override(m, 12)
	box.add_child(mc)
	var lab := RichTextLabel.new()
	lab.bbcode_enabled = true
	lab.fit_content = true
	lab.scroll_active = false
	lab.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	lab.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var tw : float = W * 0.82
	lab.custom_minimum_size = Vector2(tw - 32.0, 0.0)
	for fk in ["normal_font_size", "bold_font_size", "italics_font_size", "bold_italics_font_size"]:
		lab.add_theme_font_size_override(fk, 19)
	lab.add_theme_color_override("default_color", TOKEN_INK)
	# (the keyword colours are the window's lighter ones: on paper they need the darker ink)
	var txt := "\n".join(PackedStringArray(lines))
	for who in ["player", "enemy", "both"]:
		txt = txt.replace(TOKEN_WHO_LIGHT[who].to_html(false), TOKEN_WHO_INK[who].to_html(false))
	lab.text = txt
	mc.add_child(lab)
	backdrop.add_child(box)
	box.size = Vector2(tw, 0.0)
	_token_tip = box
	# (laid out once the text has its height: centered in the top half of the screen)
	await get_tree().process_frame
	if not is_instance_valid(box):
		return
	box.size = Vector2(tw, 0.0)
	box.size = box.get_combined_minimum_size()
	box.position = Vector2((W - box.size.x) / 2.0, maxf(8.0, (H / 2.0 - box.size.y) / 2.0))
	_grow_in(box)

func _hide_token_tooltip() -> void:
	if _token_tip != null and is_instance_valid(_token_tip):
		_token_tip.queue_free()
	_token_tip = null

# (each frame: the guide leaves with its window)
func _update_token_tooltip() -> void:
	if _token_tip == null:
		return
	var open : bool = game.card_popout_parent.get_child_count() > 0 \
			and game.card_popout_parent.get_child(0).has_meta("token_window")
	if not open:
		_hide_token_tooltip()

func _build_token_list(popout : Control, holder : Node, side : int, kind : String) -> void:
	var rows_node : Control = popout.rows
	rows_node.visible = false
	popout.instruction_box.visible = false
	popout.title_label.get_parent().visible = false
	for b in popout.find_children("*", "Button", true, false):
		if str(b.text).to_lower().contains("close"):
			b.visible = false
	var is_p := side == 0
	var boosts = game.get_node_or_null("AllCards/PlayerBoosts" if is_p else "AllCards/OpponentBoosts")
	var cell_w : float = floorf((W - 52.0) / 2.0) * 2.0 + 8.0
	var list := VBoxContainer.new()
	list.name = "RefList"
	list.set_meta("ref_kind", kind)
	list.add_theme_constant_override("separation", 10)
	list.mouse_filter = Control.MOUSE_FILTER_IGNORE
	holder.add_child(list)
	var title := Label.new()
	title.name = "RefTitle"
	title.text = "%s's TOKEN REFERENCE" % _ref_player_name(is_p)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.custom_minimum_size = Vector2(cell_w, 0.0)
	title.clip_text = true
	title.add_theme_font_size_override("font_size", 26)
	title.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
	title.add_theme_constant_override("outline_size", 6)
	title.mouse_filter = Control.MOUSE_FILTER_IGNORE
	list.add_child(title)
	var tokens : Array = _token_display(side)
	if not popout.has_meta("token_tip_shown"):
		popout.set_meta("token_tip_shown", true)
		_show_token_tooltip(side, tokens)
	if tokens.is_empty():
		var empty := Label.new()
		empty.text = "(no tokens in play)"
		empty.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		empty.add_theme_font_size_override("font_size", 20)
		empty.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
		empty.add_theme_constant_override("outline_size", 4)
		empty.mouse_filter = Control.MOUSE_FILTER_IGNORE
		list.add_child(empty)
	var grid := GridContainer.new()
	grid.name = "RefGrid"
	grid.columns = 1
	grid.add_theme_constant_override("h_separation", 0)
	grid.add_theme_constant_override("v_separation", 0)
	grid.mouse_filter = Control.MOUSE_FILTER_IGNORE
	list.add_child(grid)
	for e in tokens:
		# The cards behind the token (a boost set in a space): what a pick from this row selects,
		# and what a long press shows.
		var group : Array = []
		if boosts != null:
			for c in boosts.get_children():
				if c is CardBase and int(c.card_id) in e["card_ids"]:
					group.append(c)
		var cell := PanelContainer.new()
		cell.custom_minimum_size = Vector2(cell_w, REF_ROW_H)
		cell.add_theme_stylebox_override("panel", _ref_cell_style(false))
		cell.mouse_filter = Control.MOUSE_FILTER_IGNORE
		cell.set_meta("ref_cards", group)
		cell.set_meta("ref_selected", -1)
		var inset := MarginContainer.new()
		for sd in ["left", "right", "top", "bottom"]:
			inset.add_theme_constant_override("margin_" + sd, 3)
		inset.mouse_filter = Control.MOUSE_FILTER_IGNORE
		cell.add_child(inset)
		var hb := HBoxContainer.new()
		hb.add_theme_constant_override("separation", 8)
		hb.mouse_filter = Control.MOUSE_FILTER_IGNORE
		inset.add_child(hb)
		var cnt := Label.new()
		cnt.text = str(int(e["count"]))
		cnt.custom_minimum_size = Vector2(40.0, 0.0)
		cnt.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		cnt.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		cnt.add_theme_font_size_override("font_size", 24)
		cnt.add_theme_stylebox_override("normal", _style(Color(0.02, 0.03, 0.06, 0.95), Color(1, 1, 1, 0.8), 2, 5))
		cnt.mouse_filter = Control.MOUSE_FILTER_IGNORE
		hb.add_child(cnt)
		cell.set_meta("ref_count_label", cnt)
		cell.set_meta("ref_count", int(e["count"]))
		hb.add_child(_token_icon_rect(e, side, 40.0))
		var rt := RichTextLabel.new()
		rt.bbcode_enabled = true
		rt.fit_content = true
		rt.scroll_active = false
		rt.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		rt.custom_minimum_size = Vector2(cell_w - 40.0 - 40.0 - 16.0 - 14.0, 0.0)
		rt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		for fk in ["normal_font_size", "bold_font_size", "italics_font_size", "bold_italics_font_size"]:
			rt.add_theme_font_size_override(fk, 17)
		rt.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
		rt.add_theme_constant_override("outline_size", 4)
		rt.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var body : Array = []
		for line in _entry_lines(e, side):
			var kw := str(line[0])
			body.append(_token_line_bbcode(line, true) if kw != "" else str(line[1]))
		var tname : String = str(e["name"]) if e.has("name") else _token_name(str(e["group"]), str(e["buddy_ids"][0]) if not (e["buddy_ids"] as Array).is_empty() else "")
		rt.text = "[b]%s[/b]" % tname + ("\n" + "\n".join(PackedStringArray(body)) if not body.is_empty() else "")
		hb.add_child(rt)
		var row_btn := _invisible_button()
		var slot := _gap_slot(cell)
		slot.add_child(row_btn)
		var card_ids : Array = e["card_ids"]
		var focus_row := func():
			# A look at the card behind the token (a boost, a Lightning Rod), if there is one.
			for c in group:
				if is_instance_valid(c) and show_popout_preview(c.card_id):
					_preview_keep = true
					return
			for cid in card_ids:
				if show_popout_preview(int(cid)):
					_preview_keep = true
					return
			# A puppet (Eddie, Shield Knight...): no card behind it, so its character card review.
			if group.is_empty() and card_ids.is_empty() and _is_puppet_character(side):
				show_character_review(side == 1)
		var tap_row := func():
			if _popout_selecting(game.popout_type_showing) and not group.is_empty():
				_ref_row_pick(group)
				return
			focus_row.call()
		_wire_tap_hold(row_btn, tap_row, focus_row)
		grid.add_child(slot)
	_update_ref_list_selection()

# ---- Season 3: the Critical box ------------------------------------------------------------------
# While a strike is Critical, its attack's Critical effects are listed in a fiery box of their own
# (on top of the bonus box): one effect per line, without their "Critical," lead-in. Effects shown
# by badges (Ignore Armor...) or stat gems (+2 Speed...) are left out, and if nothing is left the
# box doesn't show.
var _crit_card : Array = [-1, -1]      # per side: the Critical strike card's id
var _crit_boxes : Array = [null, null]
var _crit_cache : Array = ["", ""]     # per side: what the lines were worked out for
var _crit_lines_cache : Array = [[], []]
const CRIT_FONT := 19
# Attacks whose Critical effects read better in the card's own words than the generated text,
# by card id: their lines for the Critical box.
const CRITICAL_TEXT := {
	"chunli_lightninglegs": ["[b]AFTER:[/b] If you hit, recur {card} to deck and sustain a boost"],
}

# The Critical box opens and closes like a boost box: it slides up from its bottom edge (the bottom
# of its text showing first), then its text fades in; closing, the text fades out, then it shrinks
# away top first. The boxes above it ride along. (It sits in a clipping holder of its own.)
var _crit_holders : Array = [null, null]
var _crit_shown : Array = [0.0, 0.0]          # per side: the height shown now
var _crit_anim : Array = [[0.0, 0.0, 1.0], [0.0, 0.0, 1.0]] # per side: [from, to, progress]
var _crit_closing : Array = [false, false]

func _place_crit_box(side : int, x : float, above : float, w : float, near : Control) -> float:
	var lines : Array = _critical_lines(side)
	var box : PanelContainer = _crit_boxes[side]
	if lines.is_empty():
		if box == null or not is_instance_valid(box) or _crit_holders[side] == null or not is_instance_valid(_crit_holders[side]):
			return above
		var hold : Control = _crit_holders[side]
		if not hold.visible:
			return above
		var lab_c : RichTextLabel = box.get_node("Margin/Text")
		if not _crit_closing[side]:
			# Closing: the text fades out first, then the box shrinks away.
			_crit_closing[side] = true
			var tc := lab_c.create_tween()
			tc.tween_property(lab_c, "modulate:a", 0.0, BOOST_TEXT_FADE).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN)
			tc.tween_callback(func(): _crit_anim[side] = [float(_crit_shown[side]), 0.0, 0.0])
			_crit_anim[side] = [float(_crit_shown[side]), float(_crit_shown[side]), 1.0]
		var shown_c := _crit_step(side)
		if shown_c <= 0.5 and float(_crit_anim[side][2]) >= 1.0 and float(_crit_anim[side][1]) <= 0.0:
			hold.visible = false
			_crit_closing[side] = false
			_crit_shown[side] = 0.0
			return above
		hold.position = Vector2(x, above - shown_c - 3.0)
		hold.size = Vector2(w, shown_c)
		box.position = Vector2(0.0, shown_c - box.size.y)
		return hold.position.y
	if box == null or not is_instance_valid(box):
		box = PanelContainer.new()
		box.name = "CritBox%d" % side
		box.mouse_filter = Control.MOUSE_FILTER_IGNORE
		box.add_theme_stylebox_override("panel", StyleBoxEmpty.new())
		var fire = load("res://scenes/game/critical_fire_panel.gd").new()
		fire.name = "Fire"
		fire.intensity = 0.55   # (low flames, and a veil, so the text reads)
		fire.scrim = 0.35
		fire.radius = 12.0
		box.add_child(fire)
		var mc := MarginContainer.new()
		mc.name = "Margin"
		mc.mouse_filter = Control.MOUSE_FILTER_IGNORE
		for m in ["margin_left", "margin_right"]:
			mc.add_theme_constant_override(m, 12)
		for m in ["margin_top", "margin_bottom"]:
			mc.add_theme_constant_override(m, 7)
		box.add_child(mc)
		# (rich text: the timings in bold, stat changes in their stat's colour, like the other boxes)
		var lab := RichTextLabel.new()
		lab.name = "Text"
		lab.mouse_filter = Control.MOUSE_FILTER_IGNORE
		lab.bbcode_enabled = true
		lab.fit_content = true
		lab.scroll_active = false
		lab.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		for fk in ["normal_font_size", "bold_font_size", "italics_font_size", "bold_italics_font_size"]:
			lab.add_theme_font_size_override(fk, CRIT_FONT)
		lab.add_theme_color_override("default_color", Color(1.0, 0.97, 0.88))
		lab.add_theme_color_override("font_outline_color", Color(0.25, 0.02, 0.0))
		lab.add_theme_constant_override("outline_size", 6)
		mc.add_child(lab)
		var parent : Node = near.get_parent() if near != null else backdrop
		var holder := Control.new()
		holder.name = "CritHolder%d" % side
		holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
		holder.clip_contents = true
		holder.visible = false
		parent.add_child(holder)
		holder.add_child(box)
		if near != null:
			holder.z_index = near.z_index
		_crit_holders[side] = holder
		_crit_boxes[side] = box
	var lab2 : RichTextLabel = box.get_node("Margin/Text")
	var txt := "[center]%s[/center]" % color_stat_text("\n".join(PackedStringArray(lines)))
	if lab2.text != txt:
		lab2.text = txt
	lab2.custom_minimum_size = Vector2(w - 24.0, 0.0)
	box.size = Vector2(w, 0.0)
	box.size = box.get_combined_minimum_size()
	var holder2 : Control = _crit_holders[side]
	var full : float = box.size.y
	if not holder2.visible or _crit_closing[side]:
		# Opening (or back before it had gone): slides up from where it is, text hidden until then.
		holder2.visible = true
		_crit_closing[side] = false
		lab2.modulate.a = 0.0
		box.set_meta("fade_in", true)
		_crit_anim[side] = [float(_crit_shown[side]), full, 0.0]
	elif not is_equal_approx(float(_crit_anim[side][1]), full):
		_crit_anim[side] = [float(_crit_shown[side]), full, 0.0] # (its text changed: eases to the new height)
	var shown := _crit_step(side)
	if box.has_meta("fade_in") and float(_crit_anim[side][2]) >= 1.0:
		box.remove_meta("fade_in")
		var tf := lab2.create_tween()
		tf.tween_property(lab2, "modulate:a", 1.0, BOOST_TEXT_FADE).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	# (in the parent's own coordinates, like the bonus box it sits on)
	holder2.position = Vector2(x, above - shown - 3.0)
	holder2.size = Vector2(w, shown)
	box.position = Vector2(0.0, shown - full)
	return holder2.position.y

# One frame of a Critical box's slide (eased in and out over BOOST_SLIDE_TIME); the height to show.
func _crit_step(side : int) -> float:
	var an : Array = _crit_anim[side]
	if float(an[2]) < 1.0:
		an[2] = minf(1.0, float(an[2]) + get_process_delta_time() * ANIM_PACE / BOOST_SLIDE_TIME)
	var k : float = float(an[2])
	var e := k * k * (3.0 - 2.0 * k)
	_crit_shown[side] = lerpf(float(an[0]), float(an[1]), e)
	return float(_crit_shown[side])

func _critical_lines(side : int) -> Array:
	if not _strike_status[side].has("critical") or int(_crit_card[side]) < 0:
		return []
	var key := str(_crit_card[side])
	if _crit_cache[side] == key:
		return _crit_lines_cache[side]
	_crit_cache[side] = key
	var out : Array = []
	var lc = game.game_wrapper.get_card_database().get_card(int(_crit_card[side]))
	if lc != null and CRITICAL_TEXT.has(str(lc.definition.get("id", ""))):
		# (worded as on the card: {card} is the attack's name)
		for line in CRITICAL_TEXT[str(lc.definition["id"])]:
			out.append(str(line).replace("{card}", str(lc.definition.get("display_name", ""))))
		lc = null
	if lc != null:
		for e in lc.definition.get("effects", []):
			if not (e is Dictionary) or str(e.get("condition", "")) != "is_critical":
				continue
			var d : Dictionary = e.duplicate(true)
			d.erase("condition")
			var rest = _strip_crit_chain(d)
			if rest == null:
				continue
			if d.has("timing") and not rest.has("timing"):
				rest["timing"] = d["timing"]
			var txt := str(GameStrings.get_effect_text(rest)).strip_edges()
			for lead in ["Critical, ", "Critical: ", "Crit: ", "Critical "]:
				if txt.begins_with(lead):
					txt = txt.substr(lead.length()).strip_edges()
			# (tidying the generated wording: a "Pass" that only carries a condition, and a full
			# stop left in front of a comma: "does not hit., Gain Advantage")
			txt = txt.replace("[/b] Pass, ", "[/b] ").replace(".,", ",")
			if txt.begins_with("Pass, "):
				txt = txt.substr(6)
			if txt.ends_with(","):
				txt = txt.trim_suffix(",")
			if txt != "":
				out.append(txt)
	_crit_lines_cache[side] = out
	return out

# Takes the effects shown elsewhere (badges, stat gems) out of an "and" chain; returns what is
# left (null if nothing).
func _strip_crit_chain(e):
	if not (e is Dictionary):
		return null
	var rest = _strip_crit_chain(e["and"]) if e.has("and") else null
	var shown_elsewhere : bool = _badge_kind(e) != "" or _is_plain_stat_effect(e)
	if shown_elsewhere:
		if rest != null and e.has("timing") and not rest.has("timing"):
			rest["timing"] = e["timing"]
		return rest
	if rest == null:
		e.erase("and")
	else:
		e["and"] = rest
	return e

var _plain_stat_re : RegEx
func _is_plain_stat_effect(e : Dictionary) -> bool:
	if _plain_stat_re == null:
		_plain_stat_re = RegEx.new()
		_plain_stat_re.compile("^(opponent_)?(power|speed|armor|guard|range)up(_opponent)?$")
	if e.has("condition") or _plain_stat_re.search(str(e.get("effect_type", ""))) == null:
		return false
	return str(e.get("amount", "")).is_valid_float()

const BONUS_FONT_MAX := 21
const BONUS_FONT_MIN := 14 # below this, text in the bonus box gets hard to read on a phone
const BONUS_LINE_H := 28.0 # every line of the bonus box is this tall, whatever its font size

# The action menu's instructions keep the game's own wording (and line breaks); on the phone the
# font shrinks instead until every line fits the menu's width and the whole prompt fits
# INSTR_MAX_BASE_LINES lines at the normal size.
const INSTR_FONT_MIN := 12
const INSTR_MAX_BASE_LINES := 3
var _instr_base_fs : int = -1
var _instr_fit_key : String = ""
var _instr_tag_re : RegEx = null

func _fit_action_menu_instructions(menu_w : float) -> void:
	var lab : RichTextLabel = game.action_menu.instructions_label
	if _instr_base_fs < 0:
		_instr_base_fs = lab.get_theme_font_size("normal_font_size")
	var hbox : Control = lab.get_parent()
	# Room for the label: the menu's width less the instruction row's other parts and the
	# menu's own margins / panel borders.
	var avail : float = menu_w - (hbox.get_combined_minimum_size().x - lab.get_combined_minimum_size().x) - 24.0
	var key := "%s|%d" % [lab.text, int(avail)]
	if key == _instr_fit_key:
		return
	_instr_fit_key = key
	if _instr_tag_re == null:
		_instr_tag_re = RegEx.new()
		_instr_tag_re.compile("\\[[^\\]]*\\]")
	var lines : PackedStringArray = _instr_tag_re.sub(lab.text, "", true).split("\n")
	var f : Font = lab.get_theme_font("normal_font")
	var max_h : float = f.get_height(_instr_base_fs) * INSTR_MAX_BASE_LINES
	var fs := _instr_base_fs
	while fs > INSTR_FONT_MIN and not _instr_fits(f, lines, fs, avail, max_h):
		fs -= 1
	lab.add_theme_font_size_override("normal_font_size", fs)
	lab.add_theme_font_size_override("bold_font_size", fs)

func _instr_fits(f : Font, lines : PackedStringArray, fs : int, avail : float, max_h : float) -> bool:
	if f.get_height(fs) * lines.size() > max_h:
		return false
	for ln in lines:
		if f.get_string_size(ln, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x > avail:
			return false
	return true

func _place_action_menu() -> void:
	var amc : Control = game.action_menu_container
	var s := 0.72
	if GlobalSettings.phone_controls_active():
		# Phone controls: the (minimized by default) menu hangs under the hamburger icon.
		var am : ActionMenu = game.action_menu
		# The eye (show/hide) button is hidden in phone controls; the menu minimizes itself.
		var eye_box := am.get_node_or_null("OuterMargin/MainVBox/PanelContainer/ShowHideHBox") as Control
		if eye_box != null:
			eye_box.visible = false
		# Minimized "choose an action" is just the eye icon, no text.
		var icon_only : bool = not am.showing
		# Minimized, the menu is just an empty panel: make it invisible and untouchable.
		amc.modulate.a = 0.0 if icon_only else 1.0
		am.mouse_filter = Control.MOUSE_FILTER_IGNORE if icon_only else Control.MOUSE_FILTER_STOP
		am.instructions_label.visible = not icon_only
		# Twice the normal popup scale, so the options are easy to tap (it rarely shows).
		s = 1.44
		amc.scale = Vector2(s, s)
		var mw := W - 24.0
		if icon_only:
			amc.size.x = 0.0 # shrinks to the minimum size (the eye button)
			mw = amc.get_combined_minimum_size().x * s
		else:
			_fit_action_menu_instructions(mw / s)
			amc.size.x = mw / s
		amc.position.x = (W - mw) / 2.0
		var mh := amc.get_combined_minimum_size().y * s
		amc.size.y = mh / s
		amc.position.y = top_h + 32.0 + 4.0
		return
	# Without phone controls the popup is centered across the screen and sits on the top edge
	# of your bar at the bottom, 25% larger than its old size (0.72).
	s = 0.72 * 1.25
	amc.scale = Vector2(s, s)
	var w := W - 24.0
	_fit_action_menu_instructions(w / s)
	amc.size.x = w / s
	amc.position.x = (W - w) / 2.0
	var h := amc.get_combined_minimum_size().y * s
	amc.size.y = h / s
	amc.position.y = bottom_y - h

# A copy of the top discard's card-type icon (the one the gauge boxes use) sits on each
# discard pile so the top card reads at a glance. It ignores the mouse, so tapping the pile
# still works.
var _discard_icons : Array = [null, null]
var _discard_icons_ready : Array = [false, false]

# ---- Cards going to an area stop at the screen center first --------------------------------------
# A card on its way to an area (gauge, discard pile, boosts, sealed, overdrive...) first flies
# quickly to focus size, centered under the action banners (an action's banner, e.g. BOOST, stays
# up until it gets there), pauses a moment, then flies on to the area.
# Not for cards going into a strike, back to the deck (reshuffles) or the hand, nor for the strike
# cards leaving with the plates or a boost dropping into the gauge (those have their own moves).
# Set USE_CENTER_STOP_FLIGHTS to false to go back to direct flights.
const USE_CENTER_STOP_FLIGHTS := true
# Mulliganed cards stop at the center too (off: they fly straight back to the deck; the MULLIGAN banner still shows).
const USE_MULLIGAN_FOCUS := false
# (card flight lengths run at the animation pace, ANIM_PACE 0.75: 0.15 is 0.2 real seconds at
# Normal animation speed; the hold is a timer at the same pace: 0.45 is 0.6 real seconds)
const CENTER_STOP_HOLD := 0.45  # at the center (the action banner fades away meanwhile)
const CENTER_STOP_TIME := 0.15  # the quick flight to the center (0.2 s)
const CENTER_LEAVE_TIME := 0.15 # the flight on from the center to the card's area, e.g. a discard (0.2 s)
const CENTER_STOP_Z := 31       # over the board and the reference windows (z 30); under card
								# previews (z 40). (It sits below the action banners, so they don't overlap.)
var _center_cards : Array = []  # cards on their way to (or waiting at) the center

# Both players' cards go one at a time (the same for both, e.g. in online play): each waits its
# turn where it is (out of sight), then
# flies to the center, pauses, and flies on to its area; the next one starts as the previous one
# leaves the center. They wait for the action's banner (a Move's payment comes just before its
# banner) for at most CENTER_QUEUE_GATE seconds. The action banner stays up until the last card
# has left the center. Every card at the center glows in its player's color.
const CENTER_QUEUE_GATE := 0.6
var _center_queue : Array = []   # {card, pos, state, scale, player}
var _center_current = null       # the queued card now on its way to / at the center
var _center_queue_since : float = -1.0
var action_banner_up : bool = false # (set by StrikeStage while an action banner shows)
var payment_banner_up : bool = false # (StrikeStage: a confirmed PAY banner waits for its cards)

# True while an action banner should stay up for cards: one still flying to the center, or
# still queued or at the center.
func center_cards_arriving() -> bool:
	var keep := []
	var arriving := false
	for c in _center_cards:
		if is_instance_valid(c) and c.has_meta("phone_center_hold"):
			keep.append(c)
			if c.state == CardBase.CardState.CardState_Discarding and c.animation_time < 1.0:
				arriving = true
	_center_cards = keep
	if _center_current != null and not is_instance_valid(_center_current):
		_center_current = null
	if _cards_drawing():
		_banner_got_cards = true # (a Prepare's draw is its cards)
		return true
	if not _banner_got_cards and _now_s() < _banner_expect_until:
		return true # (an action whose cards haven't started yet)
	return arriving or not _center_queue.is_empty() or _center_current != null

# Game._process: during a strike, hold the next events back while cards are still queued for, on
# their way to, or paused at the screen center, so the next thing (e.g. the opponent paying force
# for an effect) doesn't start before the card in focus has gone on. Capped, so a stuck card can
# never stall the game.
const EVENT_HOLD_MAX := 4.0 # seconds (real time)
var _event_hold_elapsed : float = 0.0
var _change_hold_armed_at : float = -1.0
var _change_hold_seen_cards : bool = false
const CHANGE_HOLD_TTL := 15.0 # (Change Cards of 7: each card stops at the center in turn)

# When a discard was last asked to be chosen (see the DISCARD banner in _on_card_zone_flight).
var _discard_choice_at : float = -1000.0
const DISCARD_CHOICE_TTL := 60.0

func should_hold_events(delta : float) -> bool:
	var flights := _center_flight_busy()
	var busy : bool = strike_stage != null and strike_stage._active and flights
	# Mid-strike, an action banner (CRITICAL, PAY FORCE, DISCARD...) is seen out before what comes
	# next (a life gem, the next effect...).
	if not busy and strike_stage != null and (strike_stage._active or _gem_strike) \
			and strike_stage.action_banner_showing():
		busy = true
	# Changing cards (either player's): what follows waits for the last changed card to finish its
	# stop at the center. (Armed by the ChangeCards event; its cards may only start a moment later,
	# so it stays armed until they have been and gone.)
	if _change_hold_armed_at >= 0.0:
		if _now_s() - _change_hold_armed_at > CHANGE_HOLD_TTL:
			_change_hold_armed_at = -1.0
		elif flights:
			_change_hold_seen_cards = true
			busy = true
		elif _change_hold_seen_cards:
			_change_hold_armed_at = -1.0 # (its cards have all been through)
	if not busy:
		_event_hold_elapsed = 0.0
		return false
	_event_hold_elapsed += delta
	# (a Change Cards of several cards takes longer than a strike's few: its own, longer cap)
	var cap : float = CHANGE_HOLD_TTL if _change_hold_armed_at >= 0.0 else EVENT_HOLD_MAX
	return _event_hold_elapsed < cap

# Game._handle_events: a draw that comes while changed cards are still queued for, or paused at,
# the screen center waits (once) until the last of them has gone on, so the new hand cards
# don't come in under the cards in focus.
# Cards drawn into a hand, or put back into a deck (a mulligan's), go one at a time: between one
# such event and the next of the same kind for the same player, the events pause this long.
const ONE_AT_A_TIME_GAP := 0.2
func one_at_a_time_gap(event, next_event) -> float:
	if catching_up() or not (next_event is Dictionary):
		return 0.0
	var et = event["event_type"]
	# (draws: none, each one already waits for the card before it to land, see should_defer_draw,
	# and the flight itself is CardBase.PHONE_DRAW_SECONDS)
	if et != Enums.EventType.EventType_AddToDeck:
		return 0.0
	if next_event["event_type"] != et or next_event["event_player"] != event["event_player"]:
		return 0.0
	return ONE_AT_A_TIME_GAP # (the event delay already runs at the animation pace)

# A draw waits (re-checked until it can go, capped by DRAW_WAIT_MAX) while:
#  * cards being discarded are still on their way (stopping at the center or flying to a discard
#    pile), e.g. the cards changed away by Change Cards, however many;
#  * the card drawn before it into the same hand is still flying in (a mulligan's too);
#  * in a mulligan, the cards going back into that deck are still flying there.
const DRAW_WAIT_MAX := 15.0 # seconds (real time)
func should_defer_draw(event) -> bool:
	if catching_up() or event["event_type"] != Enums.EventType.EventType_Draw:
		return false
	var now := Time.get_ticks_msec() / 1000.0
	var since : float = float(event.get("phone_draw_wait_since", -1.0))
	if since >= 0.0 and now - since > DRAW_WAIT_MAX:
		return false
	var side := 0 if int(event["event_player"]) == int(Enums.PlayerId.PlayerId_Player) else 1
	var busy := _discards_in_flight()
	if not busy and _hand_drawing(side):
		busy = true
	# A mulligan: the cards going back into the deck land before the new cards are drawn.
	if not busy and not _mulligan_done[side] and _deck_returns_flying(side):
		busy = true
	if not busy:
		return false
	if since < 0.0:
		event["phone_draw_wait_since"] = now
	return true

# Cards still flying from a hand into that side's deck.
func _deck_returns_flying(side : int) -> bool:
	var zone = game.get_deck_zone(side == 0)
	if zone == null:
		return false
	for c in zone.get_children():
		if c is CardBase and c.state == CardBase.CardState.CardState_Discarding:
			return true
	return false

# A mulligan's events come from the game as the new cards' draws, then the returned cards going
# back into the deck, then ReshuffleDeck_Mulligan. On screen the returned cards go first: the
# player's returns are moved ahead of their draws (display order only; the game state is already
# final). Safe to run again on what's left of an already reordered batch.
func reorder_events_for_display(events : Array) -> Array:
	var E = Enums.EventType
	var out := events.duplicate()
	for r in range(out.size()):
		if out[r]["event_type"] != E.EventType_ReshuffleDeck_Mulligan:
			continue
		var p = out[r]["event_player"]
		var start := r
		while start > 0 and out[start - 1]["event_player"] == p \
				and out[start - 1]["event_type"] in [E.EventType_Draw, E.EventType_AddToDeck]:
			start -= 1
		if start == r:
			continue
		var returns := []
		var draws := []
		for i in range(start, r):
			if out[i]["event_type"] == E.EventType_AddToDeck:
				returns.append(out[i])
			else:
				draws.append(out[i])
		var seg := returns + draws
		for i in range(seg.size()):
			out[start + i] = seg[i]
	return out

# Cards on their way to a discard pile (or still to stop at the screen center first).
func _discards_in_flight() -> bool:
	if USE_CENTER_STOP_FLIGHTS and _center_flight_busy():
		return true
	for zn in ["AllCards/PlayerDiscards", "AllCards/OpponentDiscards"]:
		var zone = game.get_node_or_null(zn)
		if zone == null:
			continue
		for c in zone.get_children():
			if c is CardBase and c.state == CardBase.CardState.CardState_Discarding:
				return true
	return false

# A card still flying into a side's hand.
func _hand_drawing(side : int) -> bool:
	for c in game.get_hand_zone(side == 0).get_children():
		if c is CardBase and c.state == CardBase.CardState.CardState_DrawingToHand:
			return true
	return false

func _center_flight_busy() -> bool:
	if _center_current != null and is_instance_valid(_center_current):
		return true
	for e in _center_queue:
		var c = e["card"]
		if is_instance_valid(c) and c.has_meta("phone_center_wait") \
				and c.state == CardBase.CardState.CardState_Discarding:
			return true
	for c in _center_cards:
		if is_instance_valid(c) and c.has_meta("phone_center_hold") \
				and c.state == CardBase.CardState.CardState_Discarding:
			return true
	return false

# Your hand closes the gap a card leaves only once that card's flight to the center has started
# (a card discarded mid-strike waits its turn in the hand, then is seen leaving it).
const HAND_CLOSE_UP_DELAY := 0.06 # (after the flight starts, at the animation pace: 0.08 real seconds)
var _hand_layout_deferred : bool = false
var _hand_layout_due : float = -1.0

func _my_hand_card_waiting() -> bool:
	for e in _center_queue:
		var c = e["card"]
		if is_instance_valid(c) and c.has_meta("phone_center_wait") and c.has_meta("phone_from_my_hand"):
			return true
	return false

func _update_deferred_hand_layout() -> void:
	if not _hand_layout_deferred:
		return
	if _my_hand_card_waiting():
		_hand_layout_due = -1.0
		return
	var now := _now_s()
	if _hand_layout_due < 0.0:
		_hand_layout_due = now + HAND_CLOSE_UP_DELAY
	if now >= _hand_layout_due:
		_hand_layout_deferred = false
		_hand_layout_due = -1.0
		layout_hand()

# Starts the next queued card once the one before has left the center (called every frame).
func _pump_center_queue() -> void:
	if _center_current != null and is_instance_valid(_center_current):
		return
	_center_current = null
	while not _center_queue.is_empty():
		var now := _now_s()
		if _center_queue_since < 0.0:
			_center_queue_since = now
		if not action_banner_up and not payment_banner_up and now - _center_queue_since < CENTER_QUEUE_GATE:
			return # (waiting for the action's banner)
		var e : Dictionary = _center_queue.pop_front()
		var card = e["card"]
		# (skipped if it has been sent somewhere else meanwhile)
		if not is_instance_valid(card) or not card.has_meta("phone_center_wait") \
				or card.state != CardBase.CardState.CardState_Discarding:
			continue
		card.remove_meta("phone_center_wait")
		card.card_features.visible = true
		if card.has_meta("phone_show_front"):
			card.flip_card_to_front(true) # (your own mulliganed card: shown face up)
		_center_current = card
		_start_center_flight(card, e["pos"], e["state"], e["scale"], e["player"], e.get("then", Callable()))
		return
	_center_queue_since = -1.0

# The action banner's hold-back for an event: for actions whose cards then fly through the
# center (a boost, changing cards, exceeding, a character action), the next events come as soon
# as the banner is up (it waits for the cards); everything else waits for the whole banner.
func _banner_delay(et, full : float) -> float:
	var E = Enums.EventType
	if USE_CENTER_STOP_FLIGHTS and et in [E.EventType_Boost_Played, E.EventType_Transform_Added,
			E.EventType_ChangeCards, E.EventType_Exceed, E.EventType_CharacterAction, E.EventType_Prepare]:
		# (its cards follow: the banner waits a moment for the first one, and for any draws)
		_banner_expect_until = _now_s() + BANNER_EXPECT_WAIT
		_banner_got_cards = false
		return minf(full, strike_stage.BANNER_IN)
	return full

const BANNER_EXPECT_WAIT := 1.5

# Something (a payment banner) waits for cards that will start toward the center shortly.
func expect_center_cards(secs : float) -> void:
	_banner_expect_until = _now_s() + secs
	_banner_got_cards = false
var _banner_expect_until : float = -1.0
var _banner_got_cards : bool = false

# Cards still being drawn (into either hand).
func _cards_drawing() -> bool:
	for zone in [game.get_hand_zone(true), game.get_hand_zone(false)]:
		for c in zone.get_children():
			if c is CardBase and c.state == CardBase.CardState.CardState_DrawingToHand:
				return true
	return false

# `final_scale`: when set, the size the card ends at (for flights whose end size isn't the one
# discard_to gives its target state, like a boost shrinking into its boost box).
# `is_player`: whose card (its glow color). Every card queues up (one at a time).
# `then_cb`: called instead of the flight on to the area, once the card leaves the center (a card
# going on into a hand: see fly_from_sealed_to_hand).
func _fly_via_center(card, target_state, final_scale = null, is_player : bool = true, then_cb : Callable = Callable()) -> void:
	if catching_up():
		# (a reconnect replaying the match: straight to its area, no queue for the center)
		if not then_cb.is_null():
			then_cb.call()
		return
	var real_pos : Vector2 = card.target_pos
	_banner_got_cards = true
	# Wait in place for its turn: out of sight, except a card leaving a hand (e.g. changing
	# cards), which stays where it is in the hand until its own flight to the center starts.
	card.target_pos = card.card_features.position
	card.target_scale = card.card_features.scale
	# (and its angle: a card leaving the hand keeps its fan tilt until its flight starts, then
	# turns upright on the way, instead of straightening up in place first)
	card.target_rotation = card.card_features.rotation_degrees
	card.return_state = CardBase.CardState.CardState_Discarding
	var S = CardBase.CardState
	var from_hand : bool = int(card.get_meta("phone_prev_state", -1)) in [int(S.CardState_InHand),
			int(S.CardState_Focusing), int(S.CardState_Unfocusing), int(S.CardState_DrawingToHand)]
	card.card_features.visible = from_hand and card.card_features.visible
	if from_hand and is_player:
		card.set_meta("phone_from_my_hand", true) # (your hand closes up once its flight starts)
	card.set_meta("phone_center_wait", true)
	card.set_meta("phone_center_hold", true) # (keeps its raised drawing order)
	_center_queue.append({"card": card, "pos": real_pos, "state": target_state,
			"scale": final_scale, "player": is_player, "then": then_cb})

func _sealed_secret(side : int) -> bool:
	var deck : Dictionary = game.player_deck if side == 0 else game.opponent_deck
	return bool(deck.get("sealed_area_is_secret", false))

# A card leaving a sealed area for a hand: it stops at the screen center (in focus) like a card
# going to an area, then shrinks to hand size and goes on into the hand (`then_cb` puts it there).
func fly_from_sealed_to_hand(card, is_player : bool, then_cb : Callable) -> void:
	if not USE_CENTER_STOP_FLIGHTS or card == null or not is_instance_valid(card) or catching_up():
		then_cb.call()
		return
	card.set_meta("phone_show_front", true) # (face up at the center, whichever hand it goes to)
	# (a flight to where it is, so it can wait its turn in the queue; no stop of its own)
	card.set_meta("phone_leg2", true)
	card.discard_to(card.card_features.position, CardBase.CardState.CardState_InGauge)
	card.remove_meta("phone_leg2")
	_fly_via_center(card, CardBase.CardState.CardState_InHand, null, is_player, func():
		if not is_instance_valid(card):
			return
		# Shrinks to its hand size at the center, then is drawn into the hand.
		card.start_pos = card.card_features.position
		card.target_pos = card.start_pos
		card.original_scale = card.card_features.scale
		card.target_scale = card.default_scale
		card.start_rotation = card.card_features.rotation_degrees
		card.animation_time = 0.0
		card.animation_length = 0.12
		get_tree().create_timer(_pt(0.14)).timeout.connect(func():
			if not is_instance_valid(card):
				return
			then_cb.call()
			# (back to its normal drawing order: it flies over the hand cards lying over it only)
			card.z_as_relative = true
			card.z_index = 0
			if card.state == CardBase.CardState.CardState_DrawingToHand:
				card._raise_hand_for_anim(true)))

func _start_center_flight(card, real_pos : Vector2, target_state, final_scale, is_player : bool, then_cb : Callable = Callable()) -> void:
	# To focus size (or as large as fits), centered in the space below the action banners.
	var banner_bottom : float = stage_y + (stage_h - band_h) / 2.0 + 95.0 # (banners are 190 tall)
	var room : float = H - banner_bottom - 16.0
	var fs : Vector2 = CardBase.phone_focus_scale
	if CARD_H * fs.y > room:
		fs = Vector2.ONE * (room / CARD_H)
	var center := Vector2(W / 2.0, banner_bottom + 8.0 + room / 2.0)
	card.start_pos = card.card_features.position
	card.original_scale = card.card_features.scale
	card.start_rotation = card.card_features.rotation_degrees
	card.target_rotation = 0.0 # (turns upright along the way)
	card.animation_time = 0.0
	card.target_pos = center
	card.target_scale = fs
	card.animation_length = CENTER_STOP_TIME
	card.scale_arc = 0.0
	card.z_as_relative = false
	# (cards being discarded or put back into a deck fly over everything on the screen: the hand,
	# even while it is raised for its own animations, and the other cards still waiting their turn)
	card.z_index = CardBase.PHONE_DISCARD_FOCUS_Z if target_state in [CardBase.CardState.CardState_Discarded,
			CardBase.CardState.CardState_InDeck] else CENTER_STOP_Z
	card.return_state = CardBase.CardState.CardState_Discarding # (holds at the center)
	card.set_meta("phone_center_hold", true)
	_set_center_glow(card, true, is_player)
	if not card in _center_cards:
		_center_cards.append(card)
	var token : int = int(card.get_meta("phone_center_token", 0)) + 1
	card.set_meta("phone_center_token", token)
	var go_on := func():
		if not is_instance_valid(card) or int(card.get_meta("phone_center_token", 0)) != token:
			return
		card.remove_meta("phone_center_hold")
		_set_center_glow(card, false, is_player)
		if _center_current == card:
			_center_current = null # (the next queued card can go)
		if target_state == CardBase.CardState.CardState_InGauge:
			refresh_gauge() # (its gauge box grows in now that the focus pause is over)
		# (unless something else has sent it elsewhere meanwhile)
		if card.state != CardBase.CardState.CardState_Discarding or not card.target_pos.is_equal_approx(center):
			if card.state != CardBase.CardState.CardState_Discarding:
				card._end_zone_flight() # (it landed elsewhere while held raised)
			return
		if card.has_meta("phone_show_front"):
			card.remove_meta("phone_show_front")
			# (face down again on its way into a deck or the opponent's hand; anywhere else it
			# stays face up)
			if target_state == CardBase.CardState.CardState_InDeck \
					or (not is_player and target_state == CardBase.CardState.CardState_InHand):
				card.flip_card_to_front(false)
		if then_cb.is_valid():
			then_cb.call() # (it goes on some other way, e.g. into a hand)
			return
		card.set_meta("phone_leg2", true)
		card.discard_to(real_pos, target_state)
		card.remove_meta("phone_leg2")
		card.animation_length = CENTER_LEAVE_TIME
		if final_scale != null:
			card.target_scale = final_scale
			card.resting_scale = final_scale
	_hold_at_center(card, token, center, card.target_scale, go_on)

# The card in focus at the screen centre: its hold starts once it has actually arrived (fully
# zoomed and centred: snapped into place, in case a slow frame left it short of its flight's end),
# then lasts CENTER_STOP_HOLD; then `go_on` sends it on.
func _hold_at_center(card, token : int, center : Vector2, fs : Vector2, go_on : Callable) -> void:
	await get_tree().create_timer(_pt(CENTER_STOP_TIME)).timeout
	var waited := 0.0
	while is_instance_valid(card) and int(card.get_meta("phone_center_token", 0)) == token \
			and card.state == CardBase.CardState.CardState_Discarding and card.target_pos.is_equal_approx(center) \
			and card.animation_time <= 1.0 and waited < 1.0:
		await get_tree().process_frame
		waited += get_process_delta_time()
	if is_instance_valid(card) and int(card.get_meta("phone_center_token", 0)) == token \
			and card.target_pos.is_equal_approx(center):
		card.set_card_and_focus(center, 0, fs)
	await get_tree().create_timer(_pt(CENTER_STOP_HOLD)).timeout
	go_on.call()

# A glow round a card in its player's color (red for whoever went first, blue for the other),
# using the card's own highlight panel.
func _set_center_glow(card, on : bool, is_player : bool) -> void:
	var bl = card.get_node_or_null("CardFocusFeatures/Backlight")
	if bl == null:
		return
	if on:
		var col : Color = _gauge_color(0 if is_player else 1)
		var sb := StyleBoxFlat.new()
		sb.bg_color = Color(col, 0.85)
		sb.set_corner_radius_all(14)
		sb.shadow_color = Color(col, 0.7)
		sb.shadow_size = 18
		if not bl.has_meta("phone_center_glow"):
			# (the card's own highlight style, put back after)
			bl.set_meta("phone_center_glow", bl.get_theme_stylebox("panel"))
		bl.add_theme_stylebox_override("panel", sb)
		bl.self_modulate.a = 1.0
		bl.visible = true
	else:
		if bl.has_meta("phone_center_glow"):
			bl.add_theme_stylebox_override("panel", bl.get_meta("phone_center_glow"))
			bl.remove_meta("phone_center_glow")
		bl.visible = false

# Grows a control in from its center (a new gauge box, a new top discard).
func _grow_in(c : Control) -> void:
	c.pivot_offset = c.size / 2.0
	c.scale = Vector2.ZERO
	var t := c.create_tween()
	t.tween_property(c, "scale", Vector2.ONE, 0.24).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)

var _in_cleanup : bool = false # from a strike's end (the plate opening) until the turn ends

# The banner word for a side exceeding: OVERDRIVE for characters whose Exceed puts its gauge into
# an Overdrive (Season 5), else EXCEED.
func _exceed_word(side : int) -> String:
	return "OVERDRIVE" if _exceeds_to_overdrive(side) else "EXCEED"

func _exceeds_to_overdrive(side : int) -> bool:
	var deck : Dictionary = game.player_deck if side == 0 else game.opponent_deck
	return bool(deck.get("exceed_to_overdrive", false))
var _mulligan_done : Array = [false, false] # (a player's ReshuffleDeck_Mulligan event ends theirs)
var current_action_banner : String = "" # (set by StrikeStage.show_action_banner)

# Banners for actions whose discards are their own cost (no separate DISCARD banner for those).
# Actions whose cards are paid before their own event arrives (EXCEED: its gauge is spent first):
# when a card heads for the center and such an event is just ahead, its banner shows now (and not
# again when the event comes).
# (A character action's banner: also used for its pre-confirmation.)
const UNIQUE_ACTION_BANNER := "UNIQUE ACTION"
const CRITICAL_BANNER := "CRITICAL"

# `from_hand`: the card is paid from a hand (only a character action's cost is looked for then;
# EXCEED is paid with gauge). Returns true when it brought a banner up (or one already is).
func _banner_ahead(from_hand : bool = false) -> bool:
	if strike_stage == null:
		return false
	var E = Enums.EventType
	var n := 0
	for ev in game.events_ahead:
		n += 1
		if n > 8 or not ev is Dictionary:
			break
		var et = ev.get("event_type", -1)
		if et == E.EventType_AdvanceTurn:
			break
		var text := ""
		if et == E.EventType_Exceed and not from_hand:
			text = _exceed_word(0 if int(ev.get("event_player", 0)) == int(Enums.PlayerId.PlayerId_Player) else 1)
		elif et == E.EventType_Strike_Critical and not from_hand:
			text = CRITICAL_BANNER # (its gauge is being paid)
		elif et == E.EventType_CharacterAction:
			# A character action paid for with force / gauge: its own banner (not a payment one)
			# while its cost goes through the center. (Not a strike through the strike pick's
			# action button: its UA STRIKE banner says it.)
			text = "" if _action_strike_recent() else UNIQUE_ACTION_BANNER
		if text == "":
			continue
		if ev.get("phone_banner_done", false):
			return true
		ev["phone_banner_done"] = true
		var is_opp : bool = int(ev.get("event_player", -1)) == int(Enums.PlayerId.PlayerId_Opponent)
		# (Critical: the CRITICAL badge / banner look says it, no banner of its own)
		if text == CRITICAL_BANNER:
			return true
		if is_opp:
			# (it counts as their action: effects during it get no banner of their own)
			_opp_action_text = text
			_opp_action_shown_at = _now_s()
			_opp_action_clear_at = -1.0
		strike_stage.show_action_banner(text, 1 if is_opp else 0)
		_banner_delay(et, 0.0)
		_banner_got_cards = true
		return true
	return false

# The opponent has been asked to pay force (Game events: an attack's force cost, force for an
# effect, force to block) and their payment hasn't shown yet. (A pass sends no cards: the ask
# lapses after a while, or at their next decision.)
var _opp_force_asked_at : float = -1.0
var _opp_force_for_character : bool = false # (that force is for their character's ability)
const OPP_FORCE_ASK_TTL := 20.0

# A force-for-effect from a character's ability (its effect, or the one it pays for, is marked
# character_effect).
func _is_character_effect(effect) -> bool:
	if not effect is Dictionary:
		return false
	if bool(effect.get("character_effect", false)):
		return true
	for k in ["overall_effect", "per_force_effect"]:
		var sub = effect.get(k)
		if sub is Dictionary and bool(sub.get("character_effect", false)):
			return true
	return false

func _opp_force_pending() -> bool:
	return _opp_force_asked_at >= 0.0 and _now_s() - _opp_force_asked_at < OPP_FORCE_ASK_TTL

func _track_opp_force_ask(event) -> void:
	var E = Enums.EventType
	var et = event["event_type"]
	if et == E.EventType_AdvanceTurn:
		_opp_force_asked_at = -1.0
		return
	if int(event.get("event_player", -1)) != int(Enums.PlayerId.PlayerId_Opponent):
		return
	if et in [E.EventType_Strike_PayCost_Force, E.EventType_ForceForEffect, E.EventType_Strike_ForceForArmor]:
		var di = game.game_wrapper.get_decision_info()
		# (force to block paid with gauge instead: not force)
		if et == E.EventType_Strike_ForceForArmor and di != null and str(di.limitation) == "gauge":
			_opp_force_asked_at = -1.0
		else:
			_opp_force_asked_at = _now_s()
			# Force for their character's own ability (May: 1 force for +1 Power when she
			# strikes): it shows as their UNIQUE ACTION, not a payment.
			_opp_force_for_character = et == E.EventType_ForceForEffect and di != null \
					and _is_character_effect(di.effect)
	elif et in [E.EventType_Strike_PayCost_Gauge, E.EventType_GaugeForEffect, E.EventType_Strike_EffectChoice,
			E.EventType_Strike_ChooseToDiscard]:
		_opp_force_asked_at = -1.0 # (a different decision of theirs)

# Game._on_hand_size_exceeded: a player has to discard down to their hand size; the cards they
# discard (soon after, or once you've chosen them) come under a HAND LIMIT banner.
const HAND_LIMIT_BANNER := "HAND LIMIT"
const HAND_LIMIT_TTL := 120.0 # (seconds: you may take a while to choose)
var _hand_limit_at : Array = [-1.0, -1.0]

func hand_limit_started(is_player : bool) -> void:
	_hand_limit_at[0 if is_player else 1] = _now_s()

func _banner_covers_discards(text : String) -> bool:
	for pre in ["CHANGE CARDS", "DISCARD", "PAY FORCE", "MOVE", "ADVANCE", "RETREAT", "EXCEED", "OVERDRIVE", UNIQUE_ACTION_BANNER, HAND_LIMIT_BANNER]:
		if text.begins_with(pre):
			return true
	return false

# Game._on_add_to_sealed: an effect has sealed a card (it is on its way through the center): a
# SEAL banner in the sealing player's color, once for the cards sealed together. Not for a strike
# card sealed as the strike ends (it leaves with the plate), nor when the sealing pays for an
# action whose own banner is up (a payment, a character action).
const SEAL_BANNER := "SEAL"

func on_card_sealed(card, from_zone, is_player : bool) -> void:
	if strike_stage == null or card == null or not is_instance_valid(card):
		return
	if from_zone == game.get_node_or_null("AllCards/Striking") \
			or int(card.get_meta("phone_prev_state", -1)) == int(CardBase.CardState.CardState_InStrike):
		return
	if action_banner_up and (current_action_banner == SEAL_BANNER or current_action_banner.begins_with("PAY")
			or current_action_banner == UNIQUE_ACTION_BANNER):
		return
	strike_stage.show_action_banner(SEAL_BANNER, 0 if is_player else 1)

# A choice of cards to seal (an effect's "seal X cards", Outrun the Past, a transform to seal):
# its pre-confirmation banner is SEAL.
func _is_seal_choice() -> bool:
	var g = game
	if g.observer_mode or g.ui_state != g.UIState.UIState_SelectCards:
		return false
	var di = g.game_wrapper.get_decision_info()
	if di != null and (str(di.destination) == "sealed" or str(di.source) == "outrun_seal"):
		return true
	return g.is_tournelouse_transform_bonus_choice()

# StrikeStage.end_strike: the strike is over, its cleanup follows.
func strike_cleanup_started() -> void:
	_in_cleanup = true

const OPP_BAR_SWELL := 1.4 # (how much bigger, at mid-flight, a card from the opponent's hand gets)

# CardBase.discard_to, once a card's flight to a zone is set up (still in the zone it leaves).
# (Also: boosts cleared at the end of a strike leave like its strike cards.)
#  * a boost going to the gauge doesn't fly there (its gauge box grows in instead);
#  * a strike card going to the gauge / discard pile (or sealed / overdrive...) at the end of the strike leaves the screen
#    sideways with its half of the metal plate (the plate opens at the same time), then is put
#    straight in its area; one that went to the discard pile grows in there.
func _on_card_zone_flight(card, from_zone, target_state) -> void:
	var g = game
	var S = CardBase.CardState
	if from_zone == null or not is_instance_valid(card):
		return
	var boosts := [g.get_node_or_null("AllCards/PlayerBoosts"), g.get_node_or_null("AllCards/OpponentBoosts")]
	if target_state == S.CardState_InGauge and from_zone in boosts:
		card.finish_animation_immediately()
		return
	if catching_up():
		return # (a reconnect replaying the match: every card flies straight to its area)
	# The opponent's hand cards going to their deck / discard pile (by the enemy bar): they swell
	# on the way and shrink back down as they reach it, instead of growing until they vanish.
	if from_zone == g.get_node_or_null("AllCards/OpponentHand") and target_state in [S.CardState_InDeck, S.CardState_Discarded]:
		card.target_scale = card.card_features.scale * 0.8
		card.resting_scale = card.target_scale
		card.scale_arc = OPP_BAR_SWELL
	var striking = g.get_node_or_null("AllCards/Striking")
	# Boosts cleared away as a strike resolves (just after it ends) leave like the strike cards:
	# off the screen sideways, then straight into their areas (no stop at the center).
	var strike_cleanup : bool = from_zone in boosts and strike_stage != null \
			and Time.get_ticks_msec() - int(strike_stage.ended_at_ms) < int(2500 / ANIM_PACE)
	# (a strike card, wherever it is parked, always leaves like one)
	if int(card.get_meta("phone_prev_state", -1)) == int(S.CardState_InStrike):
		strike_cleanup = true
	# Continuous boosts cleared at the end of a strike (just before its attacks leave, so the plate
	# is still closed): straight to the discard pile, no stop at the center.
	if from_zone in boosts and target_state == S.CardState_Discarded and not strike_cleanup \
			and strike_stage != null and strike_stage._active:
		return
	# Mulligan: cards going back from a hand into the deck (before that player's mulligan is done)
	# get a MULLIGAN banner and go through the center one at a time like any action's cards (your
	# own face up, the opponent's face down).
	var hands := [g.get_node_or_null("AllCards/PlayerHand"), g.get_node_or_null("AllCards/OpponentHand")]
	if USE_CENTER_STOP_FLIGHTS and target_state == S.CardState_InDeck and from_zone in hands \
			and not card.has_meta("phone_leg2"):
		var mside := hands.find(from_zone)
		if not _mulligan_done[mside]:
			if USE_MULLIGAN_FOCUS:
				if mside == 0:
					card.set_meta("phone_show_front", true)
				_fly_via_center(card, target_state, null, mside == 0)
			if not (action_banner_up and current_action_banner == "MULLIGAN") and strike_stage != null:
				strike_stage.show_action_banner("MULLIGAN", mside)
			return
	if from_zone != striking and not strike_cleanup:
		# Discards in the strike's cleanup (after the plate has opened, until the turn ends) fly
		# straight to the pile: no stop at the center.
		# (Not a discard down to the hand size, which goes through the center under HAND LIMIT.)
		var hand_limit_side := -1
		if from_zone == g.get_node_or_null("AllCards/PlayerHand"):
			hand_limit_side = 0
		elif from_zone == g.get_node_or_null("AllCards/OpponentHand"):
			hand_limit_side = 1
		var hand_limit : bool = hand_limit_side >= 0 and _hand_limit_at[hand_limit_side] >= 0.0 \
				and _now_s() - _hand_limit_at[hand_limit_side] < HAND_LIMIT_TTL
		# (the rest of the cards discarded together come while its banner is up)
		if _in_cleanup and target_state == S.CardState_Discarded and not hand_limit \
				and not (action_banner_up and current_action_banner == HAND_LIMIT_BANNER):
			return
		# (a card leaving a sealed area stops at the center wherever it goes, back into a deck too)
		var from_sealed : bool = from_zone in [g.get_node_or_null("AllCards/PlayerSealed"), g.get_node_or_null("AllCards/OpponentSealed")]
		if USE_CENTER_STOP_FLIGHTS and not card.has_meta("phone_leg2") \
				and (not target_state in [S.CardState_InStrike, S.CardState_InDeck, S.CardState_InHand]
					or (from_sealed and target_state == S.CardState_InDeck)):
			var sealed_is_p : bool = not str(from_zone.name).begins_with("Opponent")
			# (shown face up on the way, except a secret (face-down) sealed card going into a deck)
			if from_sealed and not (target_state == S.CardState_InDeck and _sealed_secret(0 if sealed_is_p else 1)):
				card.set_meta("phone_show_front", true)
			_fly_via_center(card, target_state, null, sealed_is_p)
			# A character action's cost (force from a hand, or gauge): the UNIQUE ACTION banner, not
			# a payment / DISCARD one.
			if target_state == S.CardState_Discarded and from_zone in [g.get_node_or_null("AllCards/PlayerHand"),
					g.get_node_or_null("AllCards/OpponentHand")]:
				if _banner_ahead(true):
					return
			# The opponent paying force they were asked for (an attack's force cost, force for an
			# effect, force to block): their paid cards come under a PAY FORCE banner, in their
			# color, instead of DISCARD.
			if target_state == S.CardState_Discarded and strike_stage != null and _opp_force_pending() \
					and from_zone in [g.get_node_or_null("AllCards/OpponentHand"), g.get_node_or_null("AllCards/OpponentGauge")]:
				_opp_force_asked_at = -1.0
				var pay_text := UNIQUE_ACTION_BANNER if _opp_force_for_character else "PAY FORCE"
				if not (action_banner_up and current_action_banner == pay_text):
					strike_stage.show_action_banner(pay_text, 1)
				return
			# The action these cards are paying for (e.g. EXCEED: its gauge is spent before its own
			# event comes): its banner comes up now, before the first card reaches the center.
			if from_zone in [g.get_node_or_null("AllCards/PlayerGauge"), g.get_node_or_null("AllCards/OpponentGauge")]:
				_banner_ahead()
			# A card discarded from a hand by an effect (during a strike, or e.g. a boost forcing a
			# discard) gets a DISCARD banner, once for the cards discarded together, which waits
			# for them like any action banner. Not when the discard is an action's own cost (its
			# banner, e.g. CHANGE CARDS, is up already).
			# (Also a card discarded from the top of a deck, e.g. picked from the revealed cards.)
			if target_state == S.CardState_Discarded and strike_stage != null \
					and from_zone in [g.get_node_or_null("AllCards/PlayerHand"), g.get_node_or_null("AllCards/OpponentHand"),
							g.get_node_or_null("AllCards/PlayerDeck"), g.get_node_or_null("AllCards/OpponentDeck")] \
					and not (action_banner_up and _banner_covers_discards(current_action_banner)):
				var dside := 1 if str(from_zone.name).begins_with("Opponent") else 0
				# Mid-strike, only a discard someone chose (an effect asking for a card) gets the
				# banner: a random one (Sweep's...) just flies to the pile.
				if strike_stage._active and _now_s() - _discard_choice_at > DISCARD_CHOICE_TTL:
					return
				# Discarding down to the hand size: HAND LIMIT instead of DISCARD.
				var dtext := "DISCARD"
				if _hand_limit_at[dside] >= 0.0 and _now_s() - _hand_limit_at[dside] < HAND_LIMIT_TTL \
						and from_zone in [g.get_node_or_null("AllCards/PlayerHand"), g.get_node_or_null("AllCards/OpponentHand")]:
					dtext = HAND_LIMIT_BANNER
					_hand_limit_at[dside] = -1.0
				strike_stage.show_action_banner(dtext, dside)
				_discard_choice_at = -1000.0 # (that choice's banner is up: the next discard needs its own)
		return
	if target_state == S.CardState_InStrike or target_state == S.CardState_InHand:
		return # (still part of the strike, or back to the hand)
	var real_pos : Vector2 = card.target_pos
	var real_scale : Vector2 = card.target_scale
	var here : Vector2 = card.card_features.position
	# Out sideways with the plate's halves: the same distance in the same time (both linear).
	var travel : float = strike_stage._half_travel() if strike_stage != null else W / 2.0 + 20.0
	var half_w : float = CARD_W * card.card_features.scale.x / 2.0
	var off_x : float = here.x - travel if here.x < W / 2.0 else here.x + travel
	off_x = minf(off_x, -half_w - 10.0) if here.x < W / 2.0 else maxf(off_x, W + half_w + 10.0) # (always right off)
	card.target_pos = Vector2(off_x, here.y)
	card.target_scale = card.card_features.scale
	card.animation_length = strike_stage.OPEN_TIME if strike_stage != null else 0.3
	var token : int = int(card.get_meta("phone_exit_token", 0)) + 1
	card.set_meta("phone_exit_token", token)
	get_tree().create_timer(_pt(card.animation_length + 0.05)).timeout.connect(func():
		if not is_instance_valid(card) or int(card.get_meta("phone_exit_token", 0)) != token:
			return
		if card.state == S.CardState_Discarding:
			return # (sent somewhere else meanwhile)
		card.target_pos = real_pos
		card.target_scale = real_scale
		if card.state == S.CardState_Discarded:
			card.set_card_and_focus(real_pos, 0, Vector2.ZERO)
			var t : Tween = card.create_tween().set_parallel(true).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
			t.tween_property(card.card_features, "scale", real_scale, 0.24)
			t.tween_property(card.focus_feature, "scale", real_scale, 0.24)
		else:
			card.set_card_and_focus(real_pos, 0, real_scale))
var _discard_icon_cards : Array = [null, null]

# ---- Match over: animated banner (confetti on a win), tap it to leave -------------------
var game_over_root : Control = null

# ---- Victory slots ---------------------------------------------------------------------------
# Under each life bar, at its inner end: one slot per game that player needs to win the match (up
# to 3: a best of 3 needs 2, a best of 5 needs 3). An empty slot is a bold dot; a won game is a small
# white square marked N (won with a normal attack), S (special, in the player's color), U (ultra,
# rainbow) or X (any other way, in the green of the eye icon), filling from the inner end outward.
# The game doesn't play matches of several games yet: SERIES_WINS_NEEDED is 1, and the wins of
# earlier games (series_wins) are kept for when it does.
const VICTORY_SLOT := 30.0
const VICTORY_GAP := 6.0
const MAX_VICTORY_SLOTS := 3
static var series_wins_needed : int = 1
static var series_wins : Array = [[], []] # per side: the kinds of the games won so far
var _victory_slots : Array = [[], []]
var _x_green : Color = Color(0.25, 0.85, 0.3)
var _x_green_done : bool = false
var _series_checked : bool = false

func _victory_slot_count() -> int:
	return clampi(series_wins_needed, 1, MAX_VICTORY_SLOTS)

func _layout_victory_slots(side : int, inner_x : float, y : float) -> void:
	var n := _victory_slot_count()
	# (a finished match's wins don't carry into the next one: checked once, as this game starts)
	if not _series_checked:
		_series_checked = true
		if series_wins[0].size() >= n or series_wins[1].size() >= n:
			series_wins = [[], []]
	if not _x_green_done:
		_x_green_done = true
		_x_green = _eye_green()
	var slots : Array = _victory_slots[side]
	while slots.size() < n:
		var m = load("res://scenes/game/victory_marker.gd").new()
		m.z_index = 5
		backdrop.add_child(m)
		slots.append(m)
	for i in range(slots.size()):
		var m = slots[i]
		m.visible = i < n
		m.size = Vector2(VICTORY_SLOT, VICTORY_SLOT)
		var x : float = (inner_x - (i + 1) * VICTORY_SLOT - i * VICTORY_GAP) if side == 0 \
				else (inner_x + i * (VICTORY_SLOT + VICTORY_GAP))
		m.position = Vector2(x, y)
		m.player_color = _side_color(side == 0)
		m.x_color = _x_green
		var kinds : Array = series_wins[side]
		m.set_won(str(kinds[i]) if i < kinds.size() else "", false)

# The green of the eye icon (its most strongly green pixel).
func _eye_green() -> Color:
	var tex = load("res://assets/icons/greeneye.png")
	if tex == null:
		return Color(0.25, 0.85, 0.3)
	var img : Image = tex.get_image()
	if img == null:
		return Color(0.25, 0.85, 0.3)
	if img.is_compressed():
		img.decompress()
	var best := Color(0.25, 0.85, 0.3)
	var best_v := -1.0
	for py in range(0, img.get_height(), 2):
		for px in range(0, img.get_width(), 2):
			var c := img.get_pixel(px, py)
			if c.a < 0.8:
				continue
			var v := c.g - maxf(c.r, c.b)
			if v > best_v:
				best_v = v
				best = Color(c.r, c.g, c.b)
	return best

# Game._on_game_over: the winner's next slot is marked with how they won.
func record_victory(loser : int, reason : int) -> void:
	var winner := 1 if loser == int(Enums.PlayerId.PlayerId_Player) else 0
	var kind := "X"
	if reason == int(Enums.GameOverReason.GameOverReason_Life) and _gem_strike and _strike_card_ids[winner] >= 0:
		var lc = game.game_wrapper.get_card_database().get_card(_strike_card_ids[winner])
		if lc != null:
			match str(lc.definition.get("type", "")):
				"normal": kind = "N"
				"special": kind = "S"
				"ultra": kind = "U"
	var kinds : Array = series_wins[winner]
	if kinds.size() >= _victory_slot_count():
		return
	kinds.append(kind)
	var slots : Array = _victory_slots[winner]
	if kinds.size() - 1 < slots.size():
		slots[kinds.size() - 1].set_won(kind, true)

func show_game_over(won : bool) -> void:
	if not _built or _restored:
		return
	# If a strike ended the match, the plate opens and the cards leave now; the banner
	# appears right away, with its effects.
	if strike_stage != null:
		strike_stage.plate_wait()
	# The battle is over: the strike cards fade away so they don't sit behind the banner.
	var striking = game.get_node_or_null("AllCards/Striking")
	if striking != null:
		striking.create_tween().tween_property(striking, "modulate:a", 0.0, 0.25)
	_show_game_over_now(won)

func _show_game_over_now(won : bool) -> void:
	if not _built or _restored:
		return
	if game_over_root != null and is_instance_valid(game_over_root):
		game_over_root.queue_free()
	game.game_over_stuff.visible = false # the stock label is replaced by the banner
	var root := Control.new()
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.z_index = 150
	root.size = Vector2(W, H)
	game.add_child(root)
	game_over_root = root
	if not won:
		var storm : Control = load("res://scenes/game/storm_clouds.gd").new()
		storm.size = Vector2(W, H)
		storm.set("max_bottom", stage_y) # (no lower than the player names)
		root.add_child(storm)

	var bh := 230.0
	var by := H * 0.40 - bh / 2.0
	var base : Color = Color(0.95, 0.68, 0.08) if won else Color(0.42, 0.05, 0.08)
	var edge : Color = Color(1.0, 0.95, 0.6) if won else Color(0.9, 0.25, 0.25)
	var banner := Panel.new()
	banner.mouse_filter = Control.MOUSE_FILTER_IGNORE
	banner.clip_contents = true
	var bsb := StyleBoxFlat.new()
	bsb.bg_color = Color(base.r, base.g, base.b, 0.95)
	bsb.border_color = edge
	bsb.border_width_top = 6
	bsb.border_width_bottom = 6
	banner.add_theme_stylebox_override("panel", bsb)
	banner.position = Vector2(-W - 60.0, by)
	banner.size = Vector2(W, bh)
	root.add_child(banner)

	# A soft light bar sweeping across the banner.
	var sweep := ColorRect.new()
	sweep.mouse_filter = Control.MOUSE_FILTER_IGNORE
	sweep.color = Color(1, 1, 1, 0.22)
	sweep.size = Vector2(90, bh + 40)
	sweep.position = Vector2(-160, -20)
	sweep.rotation = 0.35
	banner.add_child(sweep)

	var label := Label.new()
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.text = "VICTORY!" if won else "DEFEAT"
	label.size = Vector2(W, bh - 40.0)
	label.position = Vector2(0, 6)
	label.pivot_offset = label.size / 2.0
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.add_theme_font_size_override("font_size", 128 if won else 140)
	label.add_theme_color_override("font_color", Color.WHITE if won else Color(1.0, 0.82, 0.82))
	label.add_theme_color_override("font_outline_color", Color(0.25, 0.12, 0.0) if won else Color(0.12, 0, 0))
	label.add_theme_constant_override("outline_size", 16)
	banner.add_child(label)

	var hint := Label.new()
	hint.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hint.text = "TAP TO EXIT"
	hint.size = Vector2(W, 36)
	hint.position = Vector2(0, bh - 46.0)
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hint.add_theme_font_size_override("font_size", 26)
	hint.add_theme_color_override("font_color", Color(1, 1, 1, 0.9))
	hint.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.8))
	hint.add_theme_constant_override("outline_size", 6)
	banner.add_child(hint)

	# The whole banner is the exit button.
	var btn := _invisible_button()
	btn.size = banner.size
	btn.pressed.connect(func(): game._quit_to_menu())
	banner.add_child(btn)

	# Slide in, bounce the text, then keep it alive.
	# Tweens belong to the banner, so they end with it.
	var slide := banner.create_tween()
	slide.tween_property(banner, "position:x", 0.0, 0.7).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	label.scale = Vector2(0.4, 0.4)
	var pop := banner.create_tween()
	pop.tween_interval(0.35)
	pop.tween_property(label, "scale", Vector2.ONE, 0.7).set_trans(Tween.TRANS_ELASTIC).set_ease(Tween.EASE_OUT)
	var breathe := banner.create_tween().set_loops()
	breathe.tween_interval(1.2)
	breathe.tween_property(label, "scale", Vector2(1.05, 1.05), 0.9).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	breathe.tween_property(label, "scale", Vector2.ONE, 0.9).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	var glint := banner.create_tween().set_loops()
	glint.tween_interval(1.6)
	glint.tween_property(sweep, "position:x", W + 160.0, 1.1).set_trans(Tween.TRANS_SINE)
	glint.tween_callback(func(): sweep.position.x = -160.0)
	var blink := banner.create_tween().set_loops()
	blink.tween_property(hint, "modulate:a", 0.35, 0.8).set_trans(Tween.TRANS_SINE)
	blink.tween_property(hint, "modulate:a", 1.0, 0.8).set_trans(Tween.TRANS_SINE)

	if won:
		var conf := CPUParticles2D.new()
		conf.position = Vector2(W / 2.0, -30.0)
		conf.amount = 150
		conf.lifetime = 8.0
		conf.preprocess = 0.0
		conf.emission_shape = CPUParticles2D.EMISSION_SHAPE_RECTANGLE
		conf.emission_rect_extents = Vector2(W / 2.0, 4.0)
		conf.direction = Vector2(0, 1)
		conf.spread = 25.0
		conf.gravity = Vector2(0, 140)
		conf.initial_velocity_min = 90.0
		conf.initial_velocity_max = 240.0
		conf.angular_velocity_min = -420.0
		conf.angular_velocity_max = 420.0
		conf.scale_amount_min = 8.0
		conf.scale_amount_max = 16.0
		var ramp := Gradient.new()
		ramp.interpolation_mode = Gradient.GRADIENT_INTERPOLATE_CONSTANT
		ramp.colors = PackedColorArray([Color(1, 0.25, 0.3), Color(1, 0.85, 0.2), Color(0.25, 0.85, 0.4),
				Color(0.3, 0.6, 1.0), Color(0.85, 0.4, 1.0), Color(1, 1, 1)])
		ramp.offsets = PackedFloat32Array([0.0, 0.2, 0.4, 0.6, 0.8, 0.95])
		conf.color_initial_ramp = ramp
		conf.emitting = true
		root.add_child(conf)

func _make_badge_label(gcard, gsz : float) -> Label:
	var bl := Label.new()
	bl.name = "Badge"
	bl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bl.text = gcard.badge_text
	bl.size = Vector2(gsz, gsz)
	bl.position = Vector2.ZERO
	bl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	bl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	var bl_scale := 0.72
	if gcard.badge_text.length() == 2 or gcard.badge_text.length() == 3:
		bl_scale = 0.56
	elif gcard.badge_text.length() > 3:
		bl_scale = 0.42
	bl.add_theme_font_override("font", load("res://scenes/game/badge_font.gd").make_font())
	bl.add_theme_font_size_override("font_size", int(gsz * bl_scale))
	bl.add_theme_color_override("font_color", gcard.badge_color)
	bl.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.95))
	bl.add_theme_constant_override("outline_size", 6)
	return bl

func _update_discard_icons() -> void:
	var slot := _bottom_slot_size()
	for side in range(2):
		var zone : Node = game.get_node_or_null("AllCards/PlayerDiscards" if side == 0 else "AllCards/OpponentDiscards")
		if zone == null:
			continue
		var holder : Panel = _discard_icons[side]
		if holder == null:
			holder = Panel.new()
			holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
			holder.z_as_relative = false
			holder.z_index = 8
			holder.visible = false
			holder.add_theme_stylebox_override("panel", _style(Color(0.08, 0.1, 0.16, 0.78), Color(1, 1, 1, 0.7), 2, 8))
			var ic := TextureRect.new()
			ic.name = "Icon"
			ic.mouse_filter = Control.MOUSE_FILTER_IGNORE
			ic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			ic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			holder.add_child(ic)
			backdrop.add_child(holder)
			_discard_icons[side] = holder
		# Under a focused card (z 10), except during a strike: then the discard cards are raised
		# over the metal plate (z 11) and the icon has to sit above them.
		# (Follows the discard cards themselves: they stay raised a while after a strike ends,
		# while the cards fly to their piles.)
		var want_z : int = 12 if ((strike_stage != null and strike_stage._active) or int(zone.get("z_index")) >= 10) else 8
		if holder.z_index != want_z:
			holder.z_index = want_z
		# The discard count always sits on top of the top-card icon.
		var cl : Label = discard_label if side == 0 else odiscard_label
		if cl != null and (cl.z_as_relative or cl.z_index != want_z + 1):
			cl.z_as_relative = false
			cl.z_index = want_z + 1
		var cards := zone.get_children()
		if cards.is_empty():
			holder.visible = false
			_discard_icon_cards[side] = null
			_discard_icons_ready[side] = true
			continue
		var top = cards[cards.size() - 1]
		var icon : TextureRect = holder.get_node("Icon")
		var grow := false
		if top != _discard_icon_cards[side] or icon.texture == null:
			# A card still on its way to the pile: the pile shows what it had until it lands.
			if top.state == CardBase.CardState.CardState_Discarding:
				continue
			var tex := _moon_icon(top)
			if tex == null:
				holder.visible = false # card image not loaded yet; retry next frame
				continue
			icon.texture = tex
			# A new top card grows in from the pile's center, like a new gauge box (not when
			# the pile is first shown).
			grow = _discard_icons_ready[side] and top != _discard_icon_cards[side]
			_discard_icon_cards[side] = top
		var pos : Vector2 = Vector2(W - 8.0 - slot.x, bottom_y + (bottom_h - slot.y) / 2.0) if side == 0 else _opp_icon_pos(2)
		var sz := slot.x - 10.0 # nearly the full width of the pile card (5px gap each side)
		holder.size = Vector2(sz, sz)
		holder.position = pos + Vector2((slot.x - sz) / 2.0, slot.y * 0.5 - sz / 2.0)
		icon.position = Vector2(3, 3)
		icon.size = Vector2(sz - 6.0, sz - 6.0)
		# Special / ultra marker (roman numeral or greek letter), as on the gauge boxes.
		var btxt : String = str(top.badge_text)
		var bkey := btxt + "|" + str(roundi(sz))
		if str(holder.get_meta("bkey", "")) != bkey:
			holder.set_meta("bkey", bkey)
			var ob := holder.get_node_or_null("Badge")
			if ob != null:
				holder.remove_child(ob)
				ob.queue_free()
			if btxt != "":
				holder.add_child(_make_badge_label(top, sz))
		holder.visible = true
		_discard_icons_ready[side] = true
		if grow:
			_grow_in(holder)

# The "are you sure you want to quit" dialog hangs directly under the hamburger button
# (other modal dialogs stay centered on the screen).
func _place_modal() -> void:
	var g = game
	var dlg := g.get_node_or_null("ModalDialog") as Control
	if dlg == null or not dlg.visible:
		return
	# Above everything on the board, including the gold turn frame round the stage.
	_bring_to_front(dlg)
	if g.modal_dialog_type == g.ModalDialogType.ModalDialogType_ExitToMenu:
		var top := top_h + 32.0 + 4.0
		var panel := dlg.get_node_or_null("PanelContainer") as Control
		var ph : float = panel.get_combined_minimum_size().y if panel != null else 300.0
		dlg.offset_top = top
		dlg.offset_bottom = top + ph
	else:
		dlg.offset_top = 0.0
		dlg.offset_bottom = H

var _side_colors_set : bool = false
var _player_first : bool = true # (you are red when you went first, blue otherwise)

# The player who goes first is red, the other blue: that colours the player's bottom bar
# (and the left half of the stage) and the opponent's icon bar. The starting player is
# the active player when the match begins (mulligans), so it is read once then.
func _update_side_colors() -> void:
	if _side_colors_set:
		return
	var g = game
	if g.game_wrapper == null or g.ui_state == g.UIState.UIState_WaitForGameServer:
		return
	_side_colors_set = true
	var player_first : bool = g.game_wrapper.get_active_player() == Enums.PlayerId.PlayerId_Player
	_player_first = player_first
	# [top, bottom] of each bar's soft gradient.
	var red_bar := [Color(0.55, 0.20, 0.20), Color(0.38, 0.12, 0.13)]
	var blue_bar := [Color(0.26, 0.32, 0.60), Color(0.15, 0.19, 0.40)]
	var red_stage := Color(0.85, 0.15, 0.10, 0.20)
	var blue_stage := Color(0.10, 0.20, 0.95, 0.20)
	var pb : Array = red_bar if player_first else blue_bar
	var ob : Array = blue_bar if player_first else red_bar
	panels["bottom"].get_node("Metal").set_colors(pb[0], pb[1])
	panels["opp_bar"].get_node("Metal").set_colors(ob[0], ob[1])
	panels["stage_l"].add_theme_stylebox_override("panel", _style(red_stage if player_first else blue_stage))
	panels["stage_r"].add_theme_stylebox_override("panel", _style(blue_stage if player_first else red_stage))
	# The arena icons' borders, too (they are made red / blue before the sides are known).
	var red_icon := Color(0.95, 0.25, 0.2)
	var blue_icon := Color(0.25, 0.35, 1.0)
	_set_icon_border(p1_icon, red_icon if player_first else blue_icon)
	_set_icon_border(p2_icon, blue_icon if player_first else red_icon)
	refresh_gauge() # (the "G" of an empty gauge is in its player's color)

# Gives an arena icon its border colour (the exceeded border and glow follow it: _update_exceed_icons).
func _set_icon_border(icon : TextureRect, col : Color) -> void:
	if icon == null or not is_instance_valid(icon):
		return
	icon.set_meta("border_color", col)
	var frame : Panel = icon.get_node_or_null("Frame")
	if frame != null and not frame.get_meta("exceed_on", false):
		var fw : int = int(icon.get_meta("frame_w", 4))
		frame.add_theme_stylebox_override("panel", _style(Color(0, 0, 0, 0), col, fw, fw))

# ---- Catching up after a reconnect ---------------------------------------------------------------
# A reconnect rebuilds the match by replaying its whole log with no delays (Game's restore
# fast-forward). The phone staging runs on real-time tweens, timers and a one-card-at-a-time queue,
# which can't keep up with that: left on, plates close over strikes that ended long ago and every
# card of the match queues up for its stop at the center. So while the replay runs there are no
# banners, no plates and no stops at the center (cards fly straight to their areas); once it has
# caught up, a strike still in progress is staged as it would have been live.
var _was_catching_up : bool = false

func catching_up() -> bool:
	return game != null and (game.restore_fast_forwarding or game.restore_fast_forward_pending)

func _update_catch_up() -> void:
	var now := catching_up()
	if _was_catching_up and not now:
		_after_catch_up()
	_was_catching_up = now

func _after_catch_up() -> void:
	# (nothing should be left in the queue; if anything is, it goes straight on)
	for e in _center_queue:
		var c = e["card"]
		if is_instance_valid(c):
			c.remove_meta("phone_center_wait")
			c.remove_meta("phone_center_hold")
			c.card_features.visible = true
			c.target_pos = e["pos"]
	_center_queue.clear()
	_event_hold_elapsed = 0.0
	_change_hold_armed_at = -1.0
	if strike_stage != null:
		strike_stage.restage_after_catch_up()

func _process(_delta : float) -> void:
	if not _built or _restored:
		return
	_pace_tweens()
	_update_catch_up()
	_update_prepay()
	_update_infused_badges()
	# (a card in focus over the dimmed screen, e.g. your character card: the bar's border dims too)
	_dim_bar_border((char_review_root != null and is_instance_valid(char_review_root)) \
			or (popout_preview_root != null and is_instance_valid(popout_preview_root)))
	_update_side_colors()
	_place_modal()
	_update_discard_icons()
	_reconcile_ref_list_popout()
	_update_revealed()
	_update_boost_zone_taps()
	_update_opp_action()
	_update_last_action_boxes()
	_update_turn_badge()
	_update_strike_overlays()
	_update_hand_known_eyes()
	_update_range_glows()
	_update_select_halos()
	_update_hand_shadows()
	_update_strike_highlights()
	_update_marble()
	_update_dialogs()
	_update_turn_highlight()
	_update_exceed_icons()
	_update_shield_knight()
	_update_exceed_portraits()
	_update_lightning_spaces()
	_check_buddy_visibility()
	_update_dodge_links()
	_update_star_neon()
	_update_wild_labels()
	_update_pick_glows()
	_update_bonus_preview()
	_update_multi_action_box()
	_update_hidden_boosts()
	_sweep_card_z(_delta)
	# (the stock "Show Decision Popout" button: tapping your deck shows the top cards instead)
	if game.choice_popout_button.visible and _topdeck_picking():
		game.choice_popout_button.visible = false
	_update_boost_layout()
	_update_token_tooltip()
	_update_s4_corner_icons()
	if game.action_menu_container.visible:
		_place_action_menu()
	if GlobalSettings.phone_controls_active():
		_update_menu_minimize()
		_update_island()
	else:
		# (no island: the pre-confirmation banners follow the action popup)
		_update_confirm_banner(game.action_menu_container.visible)
	_update_gauge_highlight(_delta)
	_update_help_btn_z()
	_update_astral_glow()
	_update_low_life(_delta)
	_pump_center_queue()
	_update_deferred_hand_layout()
	if GlobalSettings.phone_controls_active():
		_update_move_highlight()
		_update_choice_highlights()
		_update_gauge_selection_outline()
	if game.enforce_timer != _last_timers_enabled:
		_layout_life()
	# A card preview never outlives the popup it came from.
	if popout_preview_root != null and game.card_popout_parent.get_child_count() == 0 \
			and not _preview_keep \
			and (char_review_root == null or not is_instance_valid(char_review_root)):
		close_popout_preview()
	# The asterisk buttons are shown exactly when the game shows the extra card.
	var buddy_cards = [game.player_buddy_character_card, game.opponent_buddy_character_card]
	for side in range(2):
		if star_buttons[side] != null and is_instance_valid(buddy_cards[side]):
			var star_vis : bool = buddy_cards[side].visible or _has_extra_refs(side) or _has_buddy_refs(side)
			# Puppet characters: no asterisk (their puppet's card is shown with the character's,
			# by a long press on either one's arena icon).
			if _is_puppet_character(side) and not _has_extra_refs(side):
				star_vis = false
			if side == 1 and star_vis != star_buttons[side].visible:
				# The asterisk takes room from the opponent's hand area: re-fit their hand.
				star_buttons[side].visible = star_vis
				var hs : Control = game.get_node_or_null("OpponentHand/HandSpawn")
				if hs != null:
					hs.position = _opp_hand_center() - hs.size * hs.scale / 2.0
				game.layout_player_hand(false)
			star_buttons[side].visible = star_vis
			# The real extra card is replaced by the asterisk: keep it parked off screen and
			# untouchable (the game moves it back on screen when the buddy appears, where
			# its invisible buttons used to swallow taps meant for the hamburger menu).
			var bc = buddy_cards[side]
			if bc.position.x > -1500.0:
				bc.position = Vector2(-2000, -2000)
			if not bc.has_meta("phone_untouchable"):
				bc.set_meta("phone_untouchable", true)
				for n in bc.find_children("*", "Control", true, false):
					n.mouse_filter = Control.MOUSE_FILTER_IGNORE

# Characters with a card kept out of the game (set aside) that is worth looking at during the
# match: it is listed in their asterisk (extra cards) window, and the asterisk is always shown.
const EXTRA_REFERENCE_CARDS := {
	"happychaos": ["happychaos_deusexmachina"],
	"galdred": ["galdred_thebeastwithin"],
}
var _extra_refs_state : Array = [0, 0] # 0 = not made yet, 1 = being made, 2 = made / none

# Characters with a buddy (puppet) card, e.g. Shovel & Shield Knight's Shield Knight: the
# asterisk is always shown so the buddy card can be looked at, even before it is in play.
func _has_buddy_refs(side : int) -> bool:
	var deck : Dictionary = game.player_deck if side == 0 else game.opponent_deck
	if deck.get("hide_buddy_reference", false):
		return false
	return deck.has("buddy_card") or deck.has("buddy_cards")

# The buddy (puppet) reference cards of a side (the stock extra cards window's own cards).
func _buddy_ref_cards(side : int) -> Array:
	var out : Array = []
	if not _has_buddy_refs(side):
		return out
	var zone = game.get_node_or_null("AllCards/PlayerBuddyCopy" if side == 0 else "AllCards/OpponentBuddyCopy")
	if zone == null:
		return out
	for c in zone.get_children():
		if c is CardBase:
			out.append(c)
	return out

# A face-up attack kept with the extra cards (Happy Chaos's Deus Ex Machina, Galdred's The Beast
# Within): its strike star sets out face up from the extra cards icon, not from the hand.
# A card leaving a deck (drawn, wild swung, discarded off the top...): it starts on that deck's icon,
# the icon's size.
func deck_icon_xform(card, is_player : bool) -> Array:
	var btn : Control = panels.get("deck_btn_p" if is_player else "deck_btn_o")
	if btn == null:
		return []
	var r := btn.get_global_rect()
	var cont := card.card_features.get_node_or_null("CardContainer") as Control
	var cs : Vector2 = cont.size if cont != null and cont.size.y > 0.0 else Vector2(CARD_W, CARD_H)
	var sc := minf(r.size.x / cs.x, r.size.y / cs.y)
	return [r.get_center(), Vector2(sc, sc)]

func place_at_deck_icon(card, is_player : bool) -> void:
	var x := deck_icon_xform(card, is_player)
	if x.is_empty():
		return
	var par = card.card_features.get_parent()
	var local : Vector2 = (par.get_global_transform().affine_inverse() * x[0]) if par is Node2D else x[0]
	card.set_card_and_focus(local, 0, x[1])

func _in_deck_zone(card) -> bool:
	var par = card.get_parent()
	return par != null and str(par.name) in ["PlayerDeck", "OpponentDeck"] and par.get_parent() == game.get_node_or_null("AllCards")

func adjust_strike_origin(card, is_player : bool) -> void:
	var side := 0 if is_player else 1
	# (a wild swing: from the deck's icon, the icon's size)
	if _in_deck_zone(card):
		var dx := deck_icon_xform(card, is_player)
		if not dx.is_empty():
			card.set_meta("phone_strike_from_xform", [dx[0], 0.0, dx[1], false])
		return
	var sb : Button = star_buttons[side]
	if sb == null or not sb.is_visible_in_tree():
		return
	var deck : Dictionary = game.player_deck if side == 0 else game.opponent_deck
	var ids : Array = EXTRA_REFERENCE_CARDS.get(str(deck.get("id", "")), [])
	var lc = game.game_wrapper.get_card_database().get_card(card.card_id)
	if lc == null or not (str(lc.definition.get("id", "")) in ids):
		return
	var cont := card.card_features.get_node_or_null("CardContainer") as Control
	var ch : float = cont.size.y if cont != null and cont.size.y > 0.0 else 1.0
	var r := sb.get_global_rect()
	var sc := r.size.y / ch
	card.set_meta("phone_strike_from", "")
	card.set_meta("phone_strike_from_xform", [r.get_center(), 0.0, Vector2(sc, sc), true])

# Season 5's Astral Heat: the set-aside card a manual reshuffle adds to the deck (deck ids).
func _astral_ids(side : int) -> Array:
	var deck : Dictionary = game.player_deck if side == 0 else game.opponent_deck
	var out : Array = []
	for key in ["ability_effects", "exceed_ability_effects"]:
		for e in deck.get(key, []):
			if e is Dictionary and str(e.get("effect_type", "")) == "add_set_aside_card_to_deck" and not str(e.get("id", "")) in out:
				out.append(str(e.get("id", "")))
	return out

# Is a side's Astral Heat still set aside (no manual reshuffle has added it to the deck yet)?
func _astral_pending(side : int) -> bool:
	var ids := _astral_ids(side)
	if ids.is_empty():
		return false
	var gw = game.game_wrapper
	if gw == null or gw.current_game == null:
		return false
	var pl = gw._get_player(Enums.PlayerId.PlayerId_Player if side == 0 else Enums.PlayerId.PlayerId_Opponent)
	if pl == null:
		return false
	for c in pl.set_aside_cards:
		if str(c.definition.get("id", "")) in ids:
			return true
	return false

# The cards a side's asterisk window lists: its EXTRA_REFERENCE_CARDS, and a Season 5 Astral Heat
# while it is still set aside (it leaves the window once a manual reshuffle adds it to the deck).
func _extra_ref_ids(side : int) -> Array:
	var deck : Dictionary = game.player_deck if side == 0 else game.opponent_deck
	var ids : Array = EXTRA_REFERENCE_CARDS.get(str(deck.get("id", "")), []).duplicate()
	if _astral_pending(side):
		ids.append_array(_astral_ids(side))
	return ids

# Takes the asterisk window's copy of an Astral Heat away once it is in the deck.
func _drop_astral_refs(side : int) -> void:
	var astral := _astral_ids(side)
	if astral.is_empty() or _astral_pending(side) or _extra_refs_state[side] != 2:
		return
	var zone = game.get_node_or_null("AllCards/PlayerBuddyCopy" if side == 0 else "AllCards/OpponentBuddyCopy")
	if zone == null:
		return
	for c in zone.get_children():
		if c is CardBase and c.card_id == CardBase.BuddyCardReferenceId and not c.is_queued_for_deletion() \
				and str(c.get_meta("phone_ref_def", "")) in astral:
			zone.remove_child(c)
			c.queue_free()

func _has_extra_refs(side : int) -> bool:
	var deck : Dictionary = game.player_deck if side == 0 else game.opponent_deck
	_drop_astral_refs(side)
	var ids : Array = _extra_ref_ids(side)
	if ids.is_empty():
		return false
	if _extra_refs_state[side] == 0:
		_extra_refs_state[side] = 1
		_make_extra_refs(side, deck, ids)
	return true

func _make_extra_refs(side : int, deck : Dictionary, ids : Array) -> void:
	var g = game
	var pid := Enums.PlayerId.PlayerId_Player if side == 0 else Enums.PlayerId.PlayerId_Opponent
	var zone = g.get_node("AllCards/PlayerBuddyCopy" if side == 0 else "AllCards/OpponentBuddyCopy")
	var card_db = g.game_wrapper.get_card_database()
	var back_url : String = deck["image_resources"]["cardback"]["url"]
	var made : Array = []
	for card in g.game_wrapper.get_player_deck_list(pid):
		var lc = card_db.get_card(card.id)
		var def_id : String = str(lc.definition.get("id", ""))
		if not def_id in ids or def_id in made:
			continue
		made.append(def_id)
		var copy_card = await g.create_card(CardBase.BuddyCardReferenceId, lc.definition,
			lc.get_image_url_index_data(), back_url, zone, side == 1,
			lc.definition["display_name"], lc.definition["boost"]["display_name"])
		copy_card.hide_count = true
		copy_card.set_card_and_focus(g.OffScreen, 0, CardBase.ReferenceCardScale)
		copy_card.resting_scale = CardBase.ReferenceCardScale
		copy_card.change_state(CardBase.CardState.CardState_Offscreen)
		copy_card.flip_card_to_front(true)
		copy_card.set_meta("phone_ref_def", def_id)
	_extra_refs_state[side] = 2

# The asterisk icons: the deck's card back, and a gently pulsing neon frame.
func _update_star_neon() -> void:
	# The asterisk buttons take taps before the hand cards: they sit just after the cards in the
	# scene tree (taps go to the control that comes last), but before the popup windows.
	var all_cards = game.get_node_or_null("AllCards")
	if all_cards != null:
		for sb in star_buttons:
			if sb == null:
				continue
			if sb.get_parent() != game:
				sb.reparent(game, false)
			if sb.get_index() < all_cards.get_index():
				game.move_child(sb, all_cards.get_index())
	var pulse := 0.5 # steady glow (no pulse)
	for side in range(2):
		var sb = star_buttons[side]
		if sb == null or not sb.visible:
			continue
		var back : TextureRect = sb.get_node("Back")
		if back.texture == null:
			var src : TextureRect = sealed_rect if side == 0 else osealed_rect
			if src != null and src.texture != null:
				back.texture = src.texture
		var fs : StyleBoxFlat = sb.get_node("Neon").get_theme_stylebox("panel")
		fs.border_color = Color(0.2, 1.0, 1.0).lerp(Color(0.75, 1.0, 1.0), pulse)
		var gs : StyleBoxFlat = sb.get_node("Glow").get_theme_stylebox("panel")
		gs.shadow_size = int(lerpf(5.0, 12.0, pulse))
		gs.shadow_color = Color(1.0, 0.2, 0.85, lerpf(0.45, 0.9, pulse))
		var star : Label = sb.get_node("Star")
		star.add_theme_color_override("font_outline_color", Color(1.0, 0.25, 0.85, lerpf(0.6, 1.0, pulse)))

# Top bar: both turn markers sit in the center (P1 center-left, P2 center-right,
# mirrored) with the clocks directly beneath them, and each life bar stretches
# from the screen edge to its marker. Counters sit under the bars.
func _layout_life() -> void:
	var timers : bool = game.enforce_timer
	_last_timers_enabled = timers
	var center_gap := 36.0 # (just clear of the menu button: the bars fill the old turn-marker space)
	var clock_w := 60.0
	var marker_off := 30.0 # distance from center line to each marker / clock (room for the menu button)
	var bar_w := W / 2.0 - center_gap - 6.0
	for pair in [["PlayerLife", true], ["OpponentLife", false]]:
		var life : LifeScene = game.get_node(pair[0])
		var is_p1 : bool = pair[1]
		life.scale = Vector2.ONE
		life.position = Vector2(6.0 if is_p1 else W / 2.0 + center_gap, 4.0)
		life.clock_suppressed = not timers

		var hb = life.get_node("HealthBar")
		for panel_name in ["RedBarBackground", "BackgroundPanel"]:
			var panel : Control = hb.get_node(panel_name)
			panel.custom_minimum_size = Vector2(bar_w, 35)
			panel.size = Vector2(bar_w, 35)
		_style_life_bar(hb, bar_w)
		# Your (red) bar is anchored at the center end and empties toward it, mirroring the
		# opponent's, which empties toward the center from the other side.
		var fill_dir := ProgressBar.FILL_END_TO_BEGIN if is_p1 else ProgressBar.FILL_BEGIN_TO_END
		for bar_path in ["BackgroundPanel/Margin/HealthProgressBar", "RedBarBackground/Margin/JustLostHealthBar"]:
			(hb.get_node(bar_path) as ProgressBar).fill_mode = fill_dir

		# life / deck / discard counters: left under the P1 bar, right under the P2 bar (hidden: the
		# victory slots sit under the bars instead; the counters are still kept up to date)
		var info : HBoxContainer = life.get_node("CardInfoBox")
		info.visible = false
		var side := 0 if is_p1 else 1
		if hand_icons[side] == null:
			var hi := TextureRect.new()
			# The stock icon is black; recolor it white so it reads on the dark bar.
			var himg : Image = (load("res://assets/icons/cards.png") as Texture2D).get_image()
			for py in himg.get_height():
				for px in himg.get_width():
					var pc := himg.get_pixel(px, py)
					himg.set_pixel(px, py, Color(1, 1, 1, pc.a))
			hi.texture = ImageTexture.create_from_image(himg)
			hi.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			hi.custom_minimum_size = Vector2(44, 48)
			hi.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			hi.tooltip_text = "Cards in Hand"
			info.add_child(hi)
			var hl := Label.new()
			hl.add_theme_font_size_override("font_size", 32)
			hl.mouse_filter = Control.MOUSE_FILTER_PASS
			hl.tooltip_text = "Cards in Hand"
			hl.text = "0"
			info.add_child(hl)
			hand_icons[side] = hi
			hand_labels[side] = hl
		# White-tint the stock (black) icons so they read on the dark bar.
		for icon_name in ["HPIcon", "DeckIcon", "DiscardIcon", "DiscardXIcon"]:
			var ic : TextureRect = info.get_node(icon_name)
			if not ic.has_meta("white_done"):
				ic.texture = _white_texture(ic.texture)
				ic.set_meta("white_done", true)
		# Player: heart, deck, trash, hand. Opponent: the exact mirror image.
		var order : Array = ["HPIcon", "HPLabel", "DeckIcon", "DeckLabel", "DiscardIcon", "DiscardXIcon", "DiscardLabel"]
		var groups : Array = [
			[info.get_node("HPIcon"), info.get_node("HPLabel")],
			[info.get_node("DeckIcon"), info.get_node("DeckLabel")],
			[info.get_node("DiscardIcon"), info.get_node("DiscardXIcon"), info.get_node("DiscardLabel")],
			[hand_icons[side], hand_labels[side]],
		]
		# The opponent's groups run in reverse order, but each icon keeps its number on its right.
		var nodes : Array = []
		for grp in groups:
			nodes.append_array(grp)
		for idx in range(nodes.size()):
			info.move_child(nodes[idx], idx)
		info.alignment = BoxContainer.ALIGNMENT_BEGIN if is_p1 else BoxContainer.ALIGNMENT_END
		info.custom_minimum_size = Vector2(0, 48)
		var cw : float = info.get_combined_minimum_size().x + 24.0
		var s : float = minf(0.75, bar_w / cw)
		info.scale = Vector2(s, s)
		info.size = Vector2(bar_w / s, 48)
		info.position = Vector2(0.0, 38.0)

		# The turn marker is replaced by the TURN badge on the stage (see _update_turn_badge).
		var indicator : Control = life.get_node("TurnIndicator")
		indicator.visible = false

		var clock : Label = life.get_node("Clock")
		clock.size = Vector2(clock_w, 34)
		clock.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT if is_p1 else HORIZONTAL_ALIGNMENT_LEFT
		var clock_abs_x : float = W / 2.0 - marker_off - clock_w if is_p1 else W / 2.0 + marker_off
		clock.position = Vector2(clock_abs_x - life.position.x, 42.0)
		if not timers:
			clock.visible = false
		# The victory slots: under the bar, at its inner end (outside the clock when it shows).
		var inner_x : float = (6.0 + bar_w) if is_p1 else (W / 2.0 + center_gap)
		if timers:
			inner_x = (clock_abs_x - 6.0) if is_p1 else (clock_abs_x + clock_w + 6.0)
		_layout_victory_slots(side, inner_x, 4.0 + 38.0 + 2.0)

# Life bars: an orange frame (the gold / amber of the board's trim), and thin black lines through
# the bar at every 5 life (5, 10, 15, 20, 25 of 30).
const LIFE_BORDER := Color(1.0, 0.56, 0.16)

func _style_life_bar(hb : Node, bar_w : float) -> void:
	var bg : PanelContainer = hb.get_node("RedBarBackground")
	if not bg.has_meta("phone_styled"):
		bg.set_meta("phone_styled", true)
		var sb := StyleBoxFlat.new()
		sb.bg_color = Color(0.09, 0.09, 0.09)
		sb.border_color = LIFE_BORDER
		sb.set_border_width_all(3)
		sb.set_corner_radius_all(4)
		bg.add_theme_stylebox_override("panel", sb)
		# The fill's 5 px content margins gave it a 10 px minimum width that Godot adds on top of
		# the life fraction, so the bar ran about one life long (5 life reached past the 5 line).
		# Without them the fill is exactly life / 30 of the bar, matching the lines.
		for bar_path in ["BackgroundPanel/Margin/HealthProgressBar", "RedBarBackground/Margin/JustLostHealthBar"]:
			var pb : ProgressBar = hb.get_node(bar_path)
			var fill = pb.get_theme_stylebox("fill")
			if fill != null:
				var f2 : StyleBox = fill.duplicate()
				f2.set_content_margin_all(0.0)
				pb.add_theme_stylebox_override("fill", f2)
		var ticks := Control.new()
		ticks.name = "LifeTicks"
		ticks.mouse_filter = Control.MOUSE_FILTER_IGNORE
		hb.add_child(ticks) # (after both bars, so drawn over them)
		ticks.draw.connect(func():
			# A thin tick at every single life (top and bottom edges), a full black line every 5.
			var steps : int = int(HealthBar.MaxHealth)
			var tick_h : float = ticks.size.y * 0.3
			for i in range(1, steps):
				var x := ticks.size.x * i / steps
				if i % 5 == 0:
					ticks.draw_line(Vector2(x, 0.0), Vector2(x, ticks.size.y), Color.BLACK, 2.0)
				else:
					ticks.draw_line(Vector2(x, 0.0), Vector2(x, tick_h), Color(0, 0, 0, 0.75), 1.0)
					ticks.draw_line(Vector2(x, ticks.size.y - tick_h), Vector2(x, ticks.size.y), Color(0, 0, 0, 0.75), 1.0))
	var tk : Control = hb.get_node("LifeTicks")
	# Over the fill area only (inside the 5 px margins).
	tk.position = Vector2(5.0, 5.0)
	if tk.size != Vector2(bar_w - 10.0, 25.0):
		tk.size = Vector2(bar_w - 10.0, 25.0)
		tk.queue_redraw()

# ---- Low life: the bar glows and pulses -------------------------------------------------------
# At 6 life or less a player's life bar is highlighted (a red glow round it, its border warming
# from orange to red) and pulses, faster the closer they are to 0: about once a second at 6, about
# four times a second at 1.
const LOW_LIFE := 6
var _low_life_phase : Array = [0.0, 0.0]

func _update_low_life(delta : float) -> void:
	for pair in [["PlayerLife", 0], ["OpponentLife", 1]]:
		var hb = game.get_node_or_null("%s/HealthBar" % pair[0])
		if hb == null:
			continue
		var side : int = pair[1]
		var bar : Range = hb.get_node("BackgroundPanel/Margin/HealthProgressBar")
		var bg : PanelContainer = hb.get_node("RedBarBackground")
		var sb = bg.get_theme_stylebox("panel")
		var glow : Panel = hb.get_node_or_null("LowLifeGlow")
		if glow == null:
			glow = Panel.new()
			glow.name = "LowLifeGlow"
			glow.mouse_filter = Control.MOUSE_FILTER_IGNORE
			glow.visible = false
			hb.add_child(glow)
			hb.move_child(glow, 0) # (behind the bar)
		var life := int(bar.value)
		var low : bool = life <= LOW_LIFE and life > 0
		if not low:
			if glow.visible:
				glow.visible = false
				if sb is StyleBoxFlat:
					sb.border_color = LIFE_BORDER
			continue
		# 1 Hz at 6 life up to about 4 Hz at 1.
		var hz := lerpf(1.0, 4.0, float(LOW_LIFE - life) / float(LOW_LIFE - 1))
		_low_life_phase[side] = fmod(_low_life_phase[side] + delta * hz, 1.0)
		var pulse := 0.5 + 0.5 * sin(_low_life_phase[side] * TAU)
		var red := Color(1.0, 0.12, 0.08)
		var gsb := StyleBoxFlat.new()
		gsb.draw_center = false
		gsb.border_color = Color(red, 0.55 + 0.45 * pulse)
		gsb.set_border_width_all(3)
		gsb.set_corner_radius_all(6)
		gsb.shadow_color = Color(red, 0.35 + 0.45 * pulse)
		gsb.shadow_size = int(4.0 + 8.0 * pulse)
		glow.add_theme_stylebox_override("panel", gsb)
		glow.position = bg.position - Vector2(3, 3)
		glow.size = bg.size + Vector2(6, 6)
		glow.visible = true
		if sb is StyleBoxFlat:
			sb.border_color = LIFE_BORDER.lerp(red, 0.35 + 0.65 * pulse)

# ---- TURN badge -------------------------------------------------------------------------------
# A toggle switch: a silver-bordered track centered at the top of the stage (on the row of the
# last-action boxes and just as tall, reaching the same distance into each side), with the shiny
# silver "TURN" badge as its knob, sitting in the half of whose turn it is and gliding across when
# the turn changes. The other half of the track is darkened. It's drawn under the gold turn frame
# (z 3), which goes over it.
const TURN_TRACK_PAD := 3.0
var _turn_track : Control = null
# Fixed sizes: the knob is just wide enough for "TURN" (plus a little padding) and never resizes
# with the last-action boxes beside it; the track hugs the two knob positions.
const TURN_BADGE_H := 32.0
const TURN_BADGE_TEXT_PAD := 9.0 # (each side of the word)
const TURN_KNOB_GAP := 1.0       # (each side of the center seam)
var TURN_BADGE_W : float = _measure_turn_badge_w()
var _turn_badge : Control = null
var _turn_badge_side : int = -1
var _turn_badge_tween : Tween = null

func _update_turn_badge() -> void:
	var g = game
	# (Game.set_turn_indicator still shows / hides the old, now hidden, markers: they say whose
	# turn it is.)
	var p_ind = g.get_node_or_null("PlayerLife/TurnIndicator")
	var o_ind = g.get_node_or_null("OpponentLife/TurnIndicator")
	var side := -1
	if p_ind != null and p_ind.modulate.a > 0.5:
		side = 0
	elif o_ind != null and o_ind.modulate.a > 0.5:
		side = 1
	if _turn_badge == null or not is_instance_valid(_turn_badge):
		_turn_track = Control.new()
		_turn_track.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_turn_track.z_index = 2 # (under the gold turn frame, z 3)
		_turn_track.draw.connect(_draw_turn_track)
		backdrop.add_child(_turn_track)
		_turn_badge = load("res://scenes/game/turn_badge.gd").new()
		_turn_badge.z_index = 2
		backdrop.add_child(_turn_badge)
	if side < 0:
		_turn_badge.visible = false
		_turn_track.visible = false
		_turn_badge_side = -1
		return
	_turn_track.visible = true
	# As tall as the last-action box; before that box first shows (the first turn), as tall as
	# it will be (its font at full size, plus its margins).
	# Fixed size, centered on the row of the (fixed-height) last-action boxes.
	var h := TURN_BADGE_H
	_turn_badge.size = Vector2(TURN_BADGE_W, h)
	var y := stage_y + 36.0 + (LAST_ACTION_H - h) / 2.0
	var tp := TURN_TRACK_PAD
	_turn_track.position = Vector2(W / 2.0 - TURN_KNOB_GAP - TURN_BADGE_W - tp, y - tp)
	_turn_track.size = Vector2((TURN_BADGE_W + TURN_KNOB_GAP + tp) * 2.0, h + tp * 2.0)
	_turn_track.queue_redraw()
	var x := W / 2.0 - TURN_KNOB_GAP - TURN_BADGE_W if side == 0 else W / 2.0 + TURN_KNOB_GAP
	var target := Vector2(x, y)
	if not _turn_badge.visible or _turn_badge_side < 0:
		_turn_badge.position = target
		_turn_badge.visible = true
	elif side != _turn_badge_side:
		if _turn_badge_tween != null and _turn_badge_tween.is_valid():
			_turn_badge_tween.kill()
		_turn_badge_tween = _turn_badge.create_tween()
		_turn_badge_tween.tween_property(_turn_badge, "position", target, 0.35).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_IN_OUT)
	elif _turn_badge_tween == null or not _turn_badge_tween.is_running():
		_turn_badge.position = target
	_turn_badge_side = side

# The track: a dark slot with a polished silver rim; the half the knob is in is lit a little, the
# other half darkened.
func _draw_turn_track() -> void:
	var t := _turn_track
	var r := Rect2(Vector2.ZERO, t.size)
	var rad := minf(10.0, r.size.y * 0.35)
	var rim := StyleBoxFlat.new()
	rim.bg_color = Color(0.62, 0.64, 0.69)
	rim.set_corner_radius_all(int(rad))
	rim.border_color = Color(0.92, 0.93, 0.96)
	rim.border_width_top = 2
	rim.border_width_left = 1
	rim.border_width_right = 1
	rim.border_width_bottom = 1
	rim.shadow_color = Color(0, 0, 0, 0.45)
	rim.shadow_size = 3
	t.draw_style_box(rim, r)
	var inner := r.grow(-2.0)
	var half_w := inner.size.x / 2.0
	var lit := Color(0.32, 0.34, 0.39)
	# The empty half is a slot sunk into the metal: darkest just under its top lip, lightening
	# toward the bottom, with inner shadows on the top and sides and a thin light lip along the
	# bottom edge (where the rim catches the light).
	var dark_top := Color(0.015, 0.017, 0.025)
	var dark_bottom := Color(0.12, 0.13, 0.16)
	var cr := int(maxf(rad - 2.0, 2.0))
	# (follows the knob as it glides, switching sides as it passes the middle)
	var knob_left : bool = _turn_badge.position.x + _turn_badge.size.x / 2.0 < W / 2.0
	for i in range(2):
		var hr := Rect2(inner.position + Vector2(half_w * i, 0.0), Vector2(half_w, inner.size.y))
		var is_lit : bool = (i == 0) == knob_left and _turn_badge_side >= 0
		var sb := StyleBoxFlat.new()
		sb.bg_color = lit if is_lit else dark_top
		if i == 0:
			sb.corner_radius_top_left = cr
			sb.corner_radius_bottom_left = cr
		else:
			sb.corner_radius_top_right = cr
			sb.corner_radius_bottom_right = cr
		t.draw_style_box(sb, hr)
		if is_lit:
			continue
		# Vertical gradient (dark at the top, lighter at the bottom), inset from the rounded
		# outer corners so it stays inside the slot.
		var steps := 10
		var gx0 : float = hr.position.x + (float(cr) if i == 0 else 0.0)
		var gx1 : float = hr.end.x - (float(cr) if i == 1 else 0.0)
		for s in range(steps):
			var f := float(s) / steps
			var gy := hr.position.y + hr.size.y * f
			t.draw_rect(Rect2(gx0, gy, gx1 - gx0, hr.size.y / steps + 0.5),
					dark_top.lerp(dark_bottom, f * f))
		# Inner shadows: heavy along the top, lighter down the outer side.
		for s in range(4):
			var a := 0.55 * (1.0 - s / 4.0)
			t.draw_line(Vector2(hr.position.x + cr * 0.5, hr.position.y + 0.5 + s),
					Vector2(hr.end.x - cr * 0.5, hr.position.y + 0.5 + s), Color(0, 0, 0, a), 1.0)
		var side_x := hr.position.x + 0.5 if i == 0 else hr.end.x - 0.5
		var side_dir := 1.0 if i == 0 else -1.0
		for s in range(3):
			var a := 0.4 * (1.0 - s / 3.0)
			var sx := side_x + side_dir * s
			t.draw_line(Vector2(sx, hr.position.y + cr), Vector2(sx, hr.end.y - cr), Color(0, 0, 0, a), 1.0)
		# The light lip along the bottom edge.
		t.draw_line(Vector2(hr.position.x + cr, hr.end.y - 0.5), Vector2(hr.end.x - cr, hr.end.y - 0.5),
				Color(1, 1, 1, 0.22), 1.0)
	# The center seam.
	t.draw_line(Vector2(r.size.x / 2.0, inner.position.y + 2), Vector2(r.size.x / 2.0, inner.end.y - 2), Color(0, 0, 0, 0.45), 1.0)

# The knob's width: "TURN" at the badge's font size (58% of its height, see turn_badge.gd),
# plus padding.
static func _measure_turn_badge_w() -> float:
	var f : Font = load("res://scenes/game/badge_font.gd").make_font()
	var fs := int(TURN_BADGE_H * 0.58)
	return ceilf(f.get_string_size("TURN", HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x + TURN_BADGE_TEXT_PAD * 2.0)

func hide_unused_arena_art() -> void:
	var g = game
	g.friend_track_layer.visible = false
	g.enemy_track_layer.visible = false
	for layer in g.friend_track_overlay_layers:
		layer.visible = false
	for layer in g.enemy_track_overlay_layers:
		layer.visible = false
	g.arena_graphics.visible = false

func _place_pile(button : Control, pos : Vector2, width : float) -> void:
	button.size = Vector2(CARD_W, CARD_H)
	button.scale = Vector2(width / CARD_W, width / CARD_W)
	button.position = pos

func _place_strike_zone(zone : Control, center : Vector2) -> void:
	# Only a position marker for strike cards: it must not swallow taps meant for the
	# red / blue Boost / Strike areas underneath.
	zone.mouse_filter = Control.MOUSE_FILTER_IGNORE
	zone.size = Vector2(CARD_W, CARD_H)
	zone.scale = Vector2(0.4, 0.4)
	zone.position = center - zone.size * zone.scale / 2.0

# --------------------------------------------------------------------------
# Characters / arena strip
# --------------------------------------------------------------------------

var _visible_cache := {}
var _full_width_cache := {}

# Per character: the part of the idle pose (as fractions of its visible box) to fit into the
# stage, for figures with long weapons / limbs that should reach past it.
const BODY_FIT := {
	"waldstein": Rect2(0.2, 0.0, 0.47, 1.0),
	"yuzu": Rect2(0.18, 0.0, 0.43, 1.0),
	"orie": Rect2(0.0, 0.27, 1.0, 0.73),
}
# Characters that look a little small with the standard fit.
const SCALE_BOOST := {"merkava": 1.15, "nanase": 1.15, "mika": 1.15}

func _scale_boost(ch : Character) -> float:
	var path := String(ch.animation.sprite_frames.resource_path)
	for k in SCALE_BOOST:
		if path.contains("/%s/" % k):
			return SCALE_BOOST[k]
	return 1.0

# A character whose limbs reach past the middle of the stage is drawn behind the opponent.
func _layer_chars() -> void:
	var a : Character = game.get_node_or_null("PlayerCharacter")
	var b : Character = game.get_node_or_null("OpponentCharacter")
	if a == null or b == null:
		return
	var wa : bool = a.has_meta("wide_reach")
	var wb : bool = b.has_meta("wide_reach")
	a.z_index = 1 if (wb and not wa) else 0
	b.z_index = 1 if (wa and not wb) else 0

# The box (in frame pixels) the character's idle pose really occupies, padded a little.
# Falls back to the whole frame for tightly cropped sprites.
func _visible_rect(ch : Character, tex_size : Vector2) -> Rect2:
	var full := Rect2(Vector2.ZERO, tex_size)
	var frames = ch.animation.sprite_frames
	var key : int = frames.get_instance_id()
	if _visible_cache.has(key):
		return _visible_cache[key]
	var result := full
	var tex = frames.get_frame_texture("idle", 0)
	var img : Image = tex.get_image() if tex != null else null
	if img != null and not img.is_empty():
		var r : Rect2 = Rect2(img.get_used_rect())
		if r.size.x > 0.0 and r.size.y > 0.0 and (r.size.y < tex_size.y * 0.8 or r.size.x < tex_size.x * 0.8):
			var pad := r.size.y * 0.04
			result = Rect2(r.position - Vector2(pad, pad), r.size + Vector2(pad, pad) * 2.0).intersection(full)
	_full_width_cache[key] = result.size.x
	# Figures with long reaching limbs (Waldstein's arms): fit the body only; the limbs are
	# allowed to reach into the opponent's half (drawn behind the opponent, see _layer_chars).
	for k in BODY_FIT:
		if String(frames.resource_path).contains("/%s/" % k):
			var f : Rect2 = BODY_FIT[k]
			result = Rect2(result.position + result.size * f.position, result.size * f.size)
	_visible_cache[key] = result
	return result

func _place_main_character(ch : Character, is_p1 : bool) -> void:
	if ch.animation == null or ch.animation.sprite_frames == null:
		return
	var tex_size : Vector2 = ch.get_size()
	# Some sprite sheets (season 6) have huge, mostly empty frames: fit the visible figure
	# (not the frame) into the stage, and stand its feet on the floor line.
	var fit := _visible_rect(ch, tex_size)
	var s := minf(minf(stage_full_h * 0.70, stage_h - band_h - 80.0) / fit.size.y, (W / 2.0 - 24.0) / fit.size.x)
	s *= _scale_boost(ch)
	ch.scale = Vector2(s, s)
	var full_w : float = _full_width_cache.get(ch.animation.sprite_frames.get_instance_id(), fit.size.x)
	if full_w * s > W / 2.0:
		ch.set_meta("wide_reach", true)
	elif ch.has_meta("wide_reach"):
		ch.remove_meta("wide_reach")
	_layer_chars()
	var feet_y := stage_y + stage_h - band_h - 8.0
	var bottom_from_center : float = fit.end.y - tex_size.y / 2.0
	var pos := Vector2(W * (0.25 if is_p1 else 0.75), feet_y - (bottom_from_center + ch.vertical_offset) * s)
	char_stage_pos[ch] = pos
	if ch.animation_state == Character.AnimationState.AnimationState_Moving:
		ch.target_position = pos
	else:
		ch.position = pos
		ch.current_position = pos
		ch.target_position = pos

# Replacement for Game.move_character_to_arena_square in phone mode.
func on_character_moved(character : Character, arena_location : int, immediate : bool,
		move_anim, buddy_offset : int) -> void:
	var g = game
	var is_p1 : bool = character == g.get_node("PlayerCharacter")
	var is_p2 : bool = character == g.get_node("OpponentCharacter")
	if is_p1 or is_p2:
		_place_main_character(character, is_p1)
		var pos : Vector2 = char_stage_pos.get(character, character.position)
		if immediate:
			character.position = pos
		else:
			character.move_to(pos, move_anim)
		# The stage always shows P1 on the left and P2 on the right: face each other from the start.
		character.set_facing(is_p1)
		if is_p1:
			p1_loc = arena_location
		else:
			p2_loc = arena_location
	else:
		character.position = OFFSCREEN
		var mine : bool = character in g.player_buddies or character.get_parent() == g.player_lightningrods
		var old_entry : Dictionary = aux_markers.get(character.get_instance_id(), {})
		var old_marker = old_entry.get("marker", null)
		# A marker already on the strip (Eddie moved by a boost or an effect) glides to its new
		# space; only a new one appears there directly.
		var was_placed : bool = old_marker != null and is_instance_valid(old_marker) and old_entry.get("placed", false)
		aux_markers[character.get_instance_id()] = {
			"ch": character, "loc": arena_location, "off": buddy_offset, "mine": mine,
			"marker": old_marker, "placed": was_placed and not immediate,
		}
	update_strip()

func update_strip() -> void:
	if not _built:
		return
	var g = game
	var pc = g.get_node("PlayerCharacter")
	var oc = g.get_node("OpponentCharacter")
	var ploc : int = g.cached_player_location if g.cached_player_location > 0 else p1_loc
	var oloc : int = g.cached_opponent_location if g.cached_opponent_location > 0 else p2_loc
	var pw := 0
	var ow := 0
	if g.game_wrapper.current_game != null:
		if pc.is_wide:
			pw = g.game_wrapper.get_player_extra_width(Enums.PlayerId.PlayerId_Player)
		if oc.is_wide:
			ow = g.game_wrapper.get_player_extra_width(Enums.PlayerId.PlayerId_Opponent)
	for i in range(1, 10):
		var color := Color(0.42, 0.42, 0.42)
		if ploc > 0 and i >= ploc - pw and i <= ploc + pw:
			color = Color(0.62, 0.30, 0.28)
		elif oloc > 0 and i >= oloc - ow and i <= oloc + ow:
			color = Color(0.28, 0.32, 0.64)
		square_styles[i - 1].bg_color = color
	# Eddie (Zato's buddy) has an icon of his own: a character standing in his space shares
	# it with him, Eddie on the bottom half.
	var eddie_locs := {}
	for key in aux_markers.keys():
		var en : Dictionary = aux_markers[key]
		if _is_eddie(en["ch"]) and is_instance_valid(en["ch"]) and en["ch"].visible and en["loc"] >= 1 and en["loc"] <= 9:
			eddie_locs[int(en["loc"])] = true
	# Copies of one buddy in the same space (Londrekia's two Iceflowers) show as one icon
	# with "x2": the first copy's marker, the other hidden.
	# (Both players' copies share one icon in a mirror match, with a count for each.)
	var stacks := {} # "group|loc" -> [aux marker keys], yours first
	for key in aux_markers.keys():
		var en2 : Dictionary = aux_markers[key]
		if _is_eddie(en2["ch"]) and en2["ch"].visible and en2["loc"] >= 1 and en2["loc"] <= 9:
			var group := "%s|%d" % [_buddy_stack_group(en2["ch"]), int(en2["loc"])]
			if not stacks.has(group):
				stacks[group] = []
			stacks[group].append(key)
	var stack_count := {} # aux marker key -> how many it stands for (0 = hidden under another)
	var stack_sides := {} # the shown marker's key -> [your copies, the opponent's copies]
	for group in stacks:
		var keys : Array = stacks[group]
		keys.sort_custom(func(a, b): return aux_markers[a]["mine"] and not aux_markers[b]["mine"])
		var mine_n := 0
		for k in keys:
			if aux_markers[k]["mine"]:
				mine_n += 1
		for i in range(keys.size()):
			stack_count[keys[i]] = keys.size() if i == 0 else 0
		stack_sides[keys[0]] = [mine_n, keys.size() - mine_n]
	# The icons shown in each space (one per stack), so different tokens sharing a space can
	# split it: yours first, then by name (it stays the same as things move).
	var space_tokens := {} # loc -> [aux marker keys]
	for key in aux_markers.keys():
		var en3 : Dictionary = aux_markers[key]
		if _is_eddie(en3["ch"]) and en3["ch"].visible and en3["loc"] >= 1 and en3["loc"] <= 9 \
				and int(stack_count.get(key, 1)) != 0:
			var l3 := int(en3["loc"])
			if not space_tokens.has(l3):
				space_tokens[l3] = []
			space_tokens[l3].append(key)
	for l4 in space_tokens:
		space_tokens[l4].sort_custom(func(a, b):
			var ea : Dictionary = aux_markers[a]
			var eb : Dictionary = aux_markers[b]
			if ea["mine"] != eb["mine"]:
				return ea["mine"]
			return str(ea["ch"].get_buddy_id()) < str(eb["ch"].get_buddy_id()))
	for mark_loc in _exceed_mark_loc:
		if int(mark_loc) >= 1:
			eddie_locs[int(mark_loc)] = true
	_place_icon(p1_icon, ploc, pw, pw == 0 and eddie_locs.has(ploc),
			pw == 0 and (space_tokens.get(ploc, []) as Array).size() >= 3)
	_place_icon(p2_icon, oloc, ow, ow == 0 and eddie_locs.has(oloc),
			ow == 0 and (space_tokens.get(oloc, []) as Array).size() >= 3)
	_place_arena_button(arena_btn_p, ploc, pw)
	_place_arena_button(arena_btn_o, oloc, ow)
	_place_phone_extras()

	for key in aux_markers.keys():
		var entry : Dictionary = aux_markers[key]
		var ch = entry["ch"]
		var marker = entry["marker"]
		var alive : bool = is_instance_valid(ch) and not ch.is_queued_for_deletion() and ch.visible and ch.is_inside_tree()
		if not alive or entry["loc"] < 1 or entry["loc"] > 9:
			if marker != null and is_instance_valid(marker):
				marker.queue_free()
			aux_markers.erase(key)
			continue
		if _is_lightning_rod(ch):
			continue # (shown by the space itself: _update_lightning_spaces)
		if marker == null or not is_instance_valid(marker):
			marker = _make_eddie_icon(entry["mine"]) if _is_eddie(ch) else _make_aux_marker(ch, entry["mine"])
			entry["marker"] = marker
		# (the sides' colours can be settled after a marker is made)
		if marker != null and marker.get_meta("border_color", Color(0, 0, 0, 0)) != _owner_border(entry["mine"]):
			_set_icon_border(marker, _owner_border(entry["mine"]))
		if marker != null and marker.has_meta("eddie_side"):
			var eloc : int = entry["loc"]
			var char_here : bool = (ploc > 0 and eloc >= ploc - pw and eloc <= ploc + pw) \
					or (oloc > 0 and eloc >= oloc - ow and eloc <= oloc + ow)
			# Where in the space the icon goes: the whole space; the bottom half under a
			# character; top / bottom half for two tokens sharing it; with a character there too,
			# the two tokens split its bottom half (left / right); with three, the space is split
			# in four (the character top left, then top right, bottom left, bottom right).
			var here : Array = space_tokens.get(eloc, [])
			var idx : int = maxi(0, here.find(key))
			var layout := "full"
			if char_here:
				if here.size() <= 1:
					layout = "bottom"
				elif here.size() == 2:
					layout = "bottom_left" if idx == 0 else "bottom_right"
				else:
					layout = ["top_right", "bottom_left", "bottom_right"][mini(idx, 2)]
			elif here.size() >= 2:
				layout = "top" if idx == 0 else "bottom"
			var aspect := 2.0 if layout in ["top", "bottom"] else 1.0
			if marker.texture == null or marker.get_meta("eddie_layout", "") != layout:
				marker.texture = _eddie_face(entry["mine"], aspect, str(ch.get_buddy_id()))
				if marker.texture != null:
					marker.set_meta("eddie_layout", layout)
			var full := sq - 6.0
			var half := floorf(full / 2.0) - 1.0
			var esz := Vector2(full, full)
			var eoff := Vector2(3.0, 3.0)
			match layout:
				"top":
					esz = Vector2(full, half)
				"bottom":
					esz = Vector2(full, half)
					eoff.y = 3.0 + full - half
				"bottom_left":
					esz = Vector2(half, half)
					eoff.y = 3.0 + full - half
				"bottom_right":
					esz = Vector2(half, half)
					eoff = Vector2(3.0 + full - half, 3.0 + full - half)
				"top_right":
					esz = Vector2(half, half)
					eoff.x = 3.0 + full - half
			var bid := str(ch.get_buddy_id())
			if bid in FACE_AWAY_FROM_OWNER_BUDDIES and not entry.get("placed", false):
				var own_loc3 : int = ploc if entry["mine"] else oloc
				var foe_loc3 : int = oloc if entry["mine"] else ploc
				marker.flip_h = eloc > own_loc3 if eloc != own_loc3 else foe_loc3 > eloc # (faces left)
				_glide_to(marker, _sq_pos(eloc) + eoff, esz, true)
			elif bid in SPAWN_FROM_OWNER_BUDDIES and not entry.get("placed", false):
				# Just set: face away from the owner (toward the opponent when set on the
				# owner's own space), appear on the owner's space, then travel out.
				var own_loc : int = ploc if entry["mine"] else oloc
				var foe_loc2 : int = oloc if entry["mine"] else ploc
				var away_right : bool = eloc > own_loc if eloc != own_loc else foe_loc2 > eloc
				marker.flip_h = away_right # (the picture faces left)
				if own_loc >= 1 and own_loc <= 9 and own_loc != eloc:
					_glide_to(marker, _sq_pos(own_loc) + eoff, esz, true)
					_glide_to(marker, _sq_pos(eloc) + eoff, esz, false)
				else:
					_glide_to(marker, _sq_pos(eloc) + eoff, esz, true)
			else:
				_glide_to(marker, _sq_pos(eloc) + eoff, esz, entry.get("placed", false) == false)
			entry["placed"] = true
			var n_here : int = int(stack_count.get(key, 1))
			marker.visible = n_here != 0
			_set_stack_label(marker, stack_sides.get(key, [0, 0]), layout)
			# Facing the opponent (pictures that face right are flipped when they are to its left).
			if str(ch.get_buddy_id()) in FACE_OPPONENT_BUDDIES:
				var foe_loc : int = oloc if entry["mine"] else ploc
				if foe_loc > 0 and foe_loc != eloc:
					if str(ch.get_buddy_id()) in FACES_LEFT_BUDDIES:
						marker.flip_h = foe_loc > eloc
					else:
						marker.flip_h = foe_loc < eloc
			# Greyscale while switched off (Carl Clover's disabled Nirvana).
			var want_grey : bool = str(ch.get_buddy_id()) in GREYSCALE_BUDDIES
			if want_grey != (marker.material != null):
				if want_grey:
					var gm := ShaderMaterial.new()
					gm.shader = grey_shader
					gm.set_shader_parameter("brightness", 1.0)
					marker.material = gm
				else:
					marker.material = null
		elif marker != null:
			var base := _sq_pos(entry["loc"])
			var marker_pos : Vector2 = base + Vector2(sq * 0.25 + entry["off"] * sq * 0.22, sq * 0.45)
			_glide_to(marker, marker_pos, Vector2(sq * 0.5, sq * 0.5), entry.get("placed", false) == false)
			entry["placed"] = true
	_place_exceed_marks(ploc, pw, oloc, ow)

# ---- Exceeded arena icons, and the spot a character exceeded on ------------------------------
# Characters whose arena icon changes when they exceed (Sydney: Serena takes over).
const EXCEED_ARENA_ICONS := {
	"sydney": "res://assets/icons/serena_exceed_arena.png",
}
# Of those, the ones whose exceeded icon shows its top part when halved.
const EXCEED_ICON_SPLIT_TOP := ["sydney"]
# Characters whose exceed leaves a mark on the space they were standing on (Sydney's shears).
# Only a picture: it has no effect on the game, and stays for the rest of the match.
const EXCEED_SPOT_MARKS := {
	"sydney": "res://assets/icons/sydney_mark_arena.png",
}
var _exceed_mark_loc : Array = [0, 0]
var _exceed_marks : Array = [null, null]
var _was_exceeded : Array = [false, false]

# Each frame: swaps the arena icon on exceeding (and back on reverting), and notes the space for
# the exceed mark.
func _update_exceed_portraits() -> void:
	var gw = game.game_wrapper
	if gw == null or gw.current_game == null:
		return
	var changed := false
	for side in range(2):
		var did := _side_deck_id(side)
		if not (EXCEED_ARENA_ICONS.has(did) or EXCEED_SPOT_MARKS.has(did)):
			continue
		var pid := Enums.PlayerId.PlayerId_Player if side == 0 else Enums.PlayerId.PlayerId_Opponent
		var ex : bool = gw.is_player_exceeded(pid)
		var icon : TextureRect = p1_icon if side == 0 else p2_icon
		if EXCEED_ARENA_ICONS.has(did) and icon != null and bool(icon.get_meta("exceed_portrait", false)) != ex:
			if not icon.has_meta("normal_tex"):
				icon.set_meta("normal_tex", icon.get_meta("full_tex") if icon.has_meta("full_tex") else icon.texture)
			var tex : Texture2D = load(EXCEED_ARENA_ICONS[did]) if ex else icon.get_meta("normal_tex")
			icon.texture = tex
			icon.set_meta("full_tex", tex)
			icon.set_meta("crop_mode", "full") # (cut again for a shared space by _place_icon)
			icon.set_meta("exceed_portrait", ex)
			icon.set_meta("split_top", ex and did in EXCEED_ICON_SPLIT_TOP)
			changed = true
		if EXCEED_SPOT_MARKS.has(did) and ex and not _was_exceeded[side] and _exceed_mark_loc[side] == 0:
			_exceed_mark_loc[side] = int(gw.get_player_location(pid))
			changed = true
		_was_exceeded[side] = ex
	if changed:
		update_strip()

# The exceed marks: like a puppet's icon, on the bottom half of the space when a character
# shares it.
func _place_exceed_marks(ploc : int, pw : int, oloc : int, ow : int) -> void:
	for side in range(2):
		var loc : int = _exceed_mark_loc[side]
		if loc < 1 or loc > 9:
			continue
		var mine := side == 0
		var mk = _exceed_marks[side]
		if mk == null or not is_instance_valid(mk):
			mk = _make_icon(_owner_border(mine))
			mk.stretch_mode = TextureRect.STRETCH_SCALE
			mk.set_meta("token_side", side)
			_exceed_marks[side] = mk
		if mk.get_meta("border_color", Color(0, 0, 0, 0)) != _owner_border(mine):
			_set_icon_border(mk, _owner_border(mine))
		var shared : bool = (ploc > 0 and loc >= ploc - pw and loc <= ploc + pw) \
				or (oloc > 0 and loc >= oloc - ow and loc <= oloc + ow)
		if mk.texture == null or mk.get_meta("mark_shared", null) != shared:
			var mark_tex : Texture2D = load(EXCEED_SPOT_MARKS[_side_deck_id(side)]) as Texture2D
			if shared and mark_tex != null:
				# (sharing the space: the bottom of the picture)
				var msz2 := mark_tex.get_size()
				var mbh := minf(msz2.y, msz2.x / 2.0)
				var mband := AtlasTexture.new()
				mband.atlas = mark_tex
				mband.region = Rect2(0.0, msz2.y - mbh, msz2.x, mbh)
				mk.texture = mband
			else:
				mk.texture = _portrait_crop(mark_tex, 1.0)
			mk.set_meta("mark_shared", shared)
		var full := sq - 6.0
		var msz := Vector2(full, floorf(full / 2.0) - 1.0 if shared else full)
		var moff := Vector2(3.0, 3.0 + (full - msz.y if shared else 0.0))
		_glide_to(mk, _sq_pos(loc) + moff, msz, not mk.get_meta("placed", false))
		mk.set_meta("placed", true)

# A half-space buddy's picture: an image file, or one drawn in code ("gen:...").
func _buddy_picture(icon_path : String) -> Texture2D:
	if icon_path == "gen:bats":
		return load("res://scenes/game/bat_icon.gd").texture()
	return load(icon_path) as Texture2D

# Buddies can appear or leave play without moving (removed by an effect, a boost discarded): the
# strip is laid out again whenever the set of buddies in play changes.
var _buddy_vis_sig : String = ""
func _check_buddy_visibility() -> void:
	var sig := ""
	for key in aux_markers:
		var ch = aux_markers[key]["ch"]
		sig += "%s:%s;" % [key, is_instance_valid(ch) and ch.visible]
	if sig != _buddy_vis_sig:
		_buddy_vis_sig = sig
		update_strip()

# ---- Lightning Rods -----------------------------------------------------------------------
# A space with Lightning Rods (either player's) is electrified: a background under the icons and
# a border with the number of rods over them (lightning_space.gd).
var _lightning_bg : Array = []
var _lightning_fg : Array = []

func _is_lightning_rod(ch) -> bool:
	return is_instance_valid(ch) and (ch.get_parent() == game.player_lightningrods \
			or ch.get_parent() == game.opponent_lightningrods)

func _lightning_rods_at(loc : int) -> int:
	var n := 0
	for tracking in [game.player_lightningrod_tracking, game.opponent_lightningrod_tracking]:
		if tracking.has(loc):
			n += (tracking[loc].get("card_ids", []) as Array).size()
	return n

func _lightning_rods_side(loc : int, mine : bool) -> int:
	var tracking : Dictionary = game.player_lightningrod_tracking if mine else game.opponent_lightningrod_tracking
	return (tracking[loc].get("card_ids", []) as Array).size() if tracking.has(loc) else 0

func _update_lightning_spaces() -> void:
	if _lightning_bg.is_empty():
		var script = load("res://scenes/game/lightning_space.gd")
		for i in range(9):
			var bg = script.new()
			bg.z_index = 1 # (under the icons, z 3-4)
			backdrop.add_child(bg)
			var fg = script.new()
			fg.overlay = true
			fg.z_index = 5 # (over them)
			backdrop.add_child(fg)
			bg.visible = false
			fg.visible = false
			_lightning_bg.append(bg)
			_lightning_fg.append(fg)
	for i in range(9):
		var n := _lightning_rods_at(i + 1)
		var bg : Control = _lightning_bg[i]
		var fg : Control = _lightning_fg[i]
		bg.visible = n > 0
		fg.visible = n > 0
		if n > 0:
			var rect := Rect2(_sq_pos(i + 1), Vector2(sq, sq))
			for node in [bg, fg]:
				node.position = rect.position
				node.size = rect.size
			fg.counts = [_lightning_rods_side(i + 1, true), _lightning_rods_side(i + 1, false)]
			fg.colors = [_owner_border(true), _owner_border(false)]
			fg.font_size = _count_font_size()

# Buddies whose arena icon is greyscale (switched off until they come back).
const GREYSCALE_BUDDIES := ["nirvana_disabled"]

# Puppets / tokens whose effect changes when their character exceeds (separate exceeded art, or
# the exceeded ability / action uses them): their icon gets the exceeded border and glow too.
var _buddy_exceed_cache : Dictionary = {}
func _buddy_changes_on_exceed(side : int) -> bool:
	var deck : Dictionary = game.player_deck if side == 0 else game.opponent_deck
	var did := str(deck.get("id", ""))
	if _buddy_exceed_cache.has(did):
		return _buddy_exceed_cache[did]
	var changes : bool = deck.get("buddy_exceeds", false)
	for b in deck.get("buddy_cards", []):
		if str(b).contains("exceed"):
			changes = true
	if not changes:
		var names : Array = []
		if deck.has("buddy_display_name"):
			names.append(str(deck["buddy_display_name"]))
		for n in deck.get("buddy_display_names", []):
			names.append(str(n))
		var ex_text := JSON.stringify([deck.get("exceed_ability_effects", []), deck.get("character_action_exceeded", [])])
		changes = ex_text.contains("buddy")
		for n in names:
			if n != "" and ex_text.contains(n):
				changes = true
	_buddy_exceed_cache[did] = changes
	return changes

# Buddies that are copies of one another (snowblossom1 / snowblossom2, dissolveA1 ... dissolveC2)
# share a group.
func _buddy_stack_group(ch) -> String:
	var re := RegEx.new()
	re.compile("[A-Z]?\\d+$")
	return re.sub(str(ch.get_buddy_id()), "")

# The black "x2" on a buddy icon standing for two copies: in the bottom-right quadrant of the
# space, or on the right side of the icon while it shares the space (its half of the space).
# How big a count number is: a bit less than half the width of a quarter of the space each, so
# two (a mirror match) fit side by side in it.
func _count_font_size() -> int:
	return int(round((sq - 6.0) / 2.0 * 0.72))

# The counts on a buddy icon standing for more than one copy (or for both players' copies in a
# mirror match): just the number, outlined in its player's colour (yours first). In the
# bottom-right quarter of the space, on the right of the icon while it has half the space, or
# centred on it while it has a quarter.
func _set_stack_label(marker : Control, sides : Array, layout : String) -> void:
	var box : HBoxContainer = marker.get_node_or_null("StackCount")
	var mine_n : int = int(sides[0]) if sides.size() > 0 else 0
	var their_n : int = int(sides[1]) if sides.size() > 1 else 0
	var shown : Array = [] # [count, colour]
	if mine_n > 0 and their_n > 0:
		shown = [[mine_n, _owner_border(true)], [their_n, _owner_border(false)]]
	elif mine_n + their_n >= 2:
		shown = [[mine_n + their_n, _owner_border(mine_n > 0)]]
	if shown.is_empty():
		if box != null:
			box.visible = false
		return
	if box == null:
		box = HBoxContainer.new()
		box.name = "StackCount"
		box.mouse_filter = Control.MOUSE_FILTER_IGNORE
		box.alignment = BoxContainer.ALIGNMENT_CENTER
		box.add_theme_constant_override("separation", 2)
		box.z_index = 3 # (over a Lightning Rod space's bolts, z 5: the icon is at z 4)
		marker.add_child(box)
	while box.get_child_count() < shown.size():
		var lab := Label.new()
		lab.mouse_filter = Control.MOUSE_FILTER_IGNORE
		lab.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		lab.add_theme_color_override("font_color", Color(0, 0, 0))
		lab.add_theme_constant_override("outline_size", 6)
		box.add_child(lab)
	for i in range(box.get_child_count()):
		var lab : Label = box.get_child(i)
		lab.visible = i < shown.size()
		if lab.visible:
			lab.text = str(shown[i][0])
			lab.add_theme_color_override("font_outline_color", shown[i][1])
			lab.add_theme_font_size_override("font_size", _count_font_size())
	# (in a quarter of the space: centred in it; in half of it: its right side; else the
	# bottom-right quarter)
	var quarter_box : bool = layout in ["top_right", "bottom_left", "bottom_right"]
	box.anchor_left = 0.0 if quarter_box else 0.5
	box.anchor_right = 1.0
	box.anchor_top = 0.0 if (quarter_box or layout in ["top", "bottom"]) else 0.5
	box.anchor_bottom = 1.0
	box.offset_left = 0.0
	box.offset_right = 0.0
	box.offset_top = 0.0
	box.offset_bottom = 0.0
	box.visible = true

func _make_aux_marker(ch : Character, mine : bool) -> TextureRect:
	var frames = ch.animation.sprite_frames
	if frames == null or not frames.has_animation("idle"):
		return null
	var r := TextureRect.new()
	r.mouse_filter = Control.MOUSE_FILTER_IGNORE
	r.texture = frames.get_frame_texture("idle", 0)
	r.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	r.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	r.modulate = Color(1.0, 0.8, 0.8) if mine else Color(0.8, 0.85, 1.0)
	r.z_index = 3 # (over a Lightning Rod space's background, z 1)
	backdrop.add_child(r)
	# Outlined in its owner's colour (thinner than the big icons: it is half their size).
	var frame := Panel.new()
	frame.name = "Frame"
	frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
	frame.set_anchors_preset(Control.PRESET_FULL_RECT)
	r.add_child(frame)
	r.set_meta("frame_w", 2)
	r.set_meta("token_side", 0 if mine else 1)
	_set_icon_border(r, _owner_border(mine))
	return r

func _place_icon(icon : TextureRect, loc : int, extra_width : int, right_half : bool = false,
		quarter : bool = false) -> void:
	if loc < 1 or loc > 9:
		icon.visible = false
		return
	var was_visible := icon.visible
	icon.visible = true
	var left := maxi(1, loc - extra_width)
	var right := mini(9, loc + extra_width)
	var span := right - left + 1
	# Sharing the space with a buddy (who has the bottom half): the portrait is cut to a band
	# across its middle so it still fills the top half. With three buddies there, the space is
	# split in four and the character has the top-left quarter (the whole portrait, smaller).
	var mode := "quarter" if quarter else ("half" if right_half else "full")
	var cur_mode : String = icon.get_meta("crop_mode", "full")
	if mode != cur_mode:
		if not icon.has_meta("full_tex") or (cur_mode == "full" and icon.texture != icon.get_meta("full_tex")):
			icon.set_meta("full_tex", icon.texture)
		var full_tex : Texture2D = icon.get_meta("full_tex")
		if mode == "half" and (icon.get_meta("split_bottom", false) or icon.get_meta("split_top", false)) and full_tex != null:
			var fsz := full_tex.get_size()
			var bh := minf(fsz.y, fsz.x / 2.1)
			var band := AtlasTexture.new()
			band.atlas = full_tex
			band.region = Rect2(0.0, 0.0 if icon.get_meta("split_top", false) else fsz.y - bh, fsz.x, bh)
			icon.texture = band
		elif mode == "half":
			icon.texture = _portrait_crop(full_tex, 2.1)
		elif mode == "quarter":
			icon.texture = _portrait_crop(full_tex, 1.0)
		else:
			icon.texture = full_tex
		icon.set_meta("crop_mode", mode)
	var full := sq - 6.0
	var half := floorf(full / 2.0) - 1.0
	if mode == "quarter":
		_glide_to(icon, _sq_pos(left) + Vector2(3.0, 3.0), Vector2(half, half), not was_visible)
		return
	if mode == "half":
		_glide_to(icon, _sq_pos(left) + Vector2(3.0, 3.0), Vector2(full, half), not was_visible)
		return
	_glide_to(icon, _sq_pos(left) + Vector2(3, 3), Vector2(sq * span - 6, sq - 6), not was_visible)

# Buddies with an arena icon of their own, like Eddie's: a character standing in their space
# shares it with them (the buddy on the bottom half). Eddie's face is cut from his buddy card;
# the others use the picture given here.
const HALF_SPACE_BUDDY_ICONS := {
	"eddie": "",
	"shieldknight": "res://assets/icons/shieldknight_arena.png",
	# Londrekia's Iceflowers (Snow Blossom boosts): two can share a space (shown once, with "x2").
	"snowblossom1": "res://assets/icons/iceflower_arena.png",
	"snowblossom2": "res://assets/icons/iceflower_arena.png",
	# Carl Clover's Nirvana (active or disabled).
	"nirvana_active": "res://assets/icons/nirvana_arena.png",
	"nirvana_disabled": "res://assets/icons/nirvana_arena.png",
	# Carmine's Dissolves (up to six; stacked ones are shown once, with "x2", "x3"...).
	"dissolveA1": "res://assets/icons/dissolve_arena.png",
	"dissolveA2": "res://assets/icons/dissolve_arena.png",
	"dissolveB1": "res://assets/icons/dissolve_arena.png",
	"dissolveB2": "res://assets/icons/dissolve_arena.png",
	"dissolveC1": "res://assets/icons/dissolve_arena.png",
	"dissolveC2": "res://assets/icons/dissolve_arena.png",
	# Ixatosk's Burrowing Horrors.
	"burrowinghorror1": "res://assets/icons/burrowinghorror_arena.png",
	"burrowinghorror2": "res://assets/icons/burrowinghorror_arena.png",
	# Nantaca's Xotlanian Pillars.
	"xotlanianpillar1": "res://assets/icons/xotlanianpillar_arena.png",
	"xotlanianpillar2": "res://assets/icons/xotlanianpillar_arena.png",
	# Polar Knight's Ice Spikes (one per space).
	"icespike1": "res://assets/icons/icespike_arena.png",
	"icespike2": "res://assets/icons/icespike_arena.png",
	"icespike3": "res://assets/icons/icespike_arena.png",
	"icespike4": "res://assets/icons/icespike_arena.png",
	"icespike5": "res://assets/icons/icespike_arena.png",
	# Litchi's Mantenbo.
	"mantenbo": "res://assets/icons/mantenbo_arena.png",
	# Kokonoe's Gravitron.
	"gravitron": "res://assets/icons/gravitron_arena.png",
	# D'Janette's Spell Circle.
	"djanette_spellcircle": "res://assets/icons/spellcircle_arena.png",
	# Hazama's Ouroboros (all three of its forms).
	"ouroboros_secret": "res://assets/icons/ouroboros_arena.png",
	"ouroboros_nothing": "res://assets/icons/ouroboros_arena.png",
	"ouroboros_move": "res://assets/icons/ouroboros_arena.png",
	# Chaos's attack, set face down in a space (his Azhi).
	"azhi": "res://assets/icons/azhi_arena.png",
	# Hilda's Condensity Gloom.
	"hilda_condensitygloom": "res://assets/icons/condensitygloom_arena.png",
	# Merkava's I, Persistently Cling.
	"merkava_ipersistentlycling": "res://assets/icons/persistentlycling_arena.png",
	# Sydney's Serena (before he exceeds: she takes over his own icon after, see EXCEED_ARENA_ICONS).
	"serena_default": "res://assets/icons/serena_arena.png",
	# Mole Knight's Burrow.
	"burrow": "res://assets/icons/burrow_arena.png",
	# Byakuya's Web Traps (up to four; stacked ones are shown once, with "x2"...).
	"webtrapA1": "res://assets/icons/webtrap_arena.png",
	"webtrapA2": "res://assets/icons/webtrap_arena.png",
	"webtrapB1": "res://assets/icons/webtrap_arena.png",
	"webtrapB2": "res://assets/icons/webtrap_arena.png",
	# Shafathi's Shadow Over Space.
	"shadowoverspace1": "res://assets/icons/shadowoverspace_arena.png",
	"shadowoverspace2": "res://assets/icons/shadowoverspace_arena.png",
	# Shafathi's Shifting Sands.
	"shiftingsands1": "res://assets/icons/shiftingsands_arena.png",
	"shiftingsands2": "res://assets/icons/shiftingsands_arena.png",
	# Shafathi's Scheme.
	"scheme1": "res://assets/icons/scheme_arena.png",
	"scheme2": "res://assets/icons/scheme_arena.png",
	# Rachel's George XIII.
	"georgexiii1": "res://assets/icons/georgexiii_arena.png",
	"georgexiii2": "res://assets/icons/georgexiii_arena.png",
	# Rachel's Impish Gypsophila.
	"impishgypsophila1": "res://assets/icons/impishgypsophila_arena.png",
	"impishgypsophila2": "res://assets/icons/impishgypsophila_arena.png",
	# Rachel's Ivy Blossom: bats over the moon, drawn by bat_icon.gd ("gen:" = drawn in code).
	"ivyblossom1": "gen:bats",
	"ivyblossom2": "gen:bats",
}
# Buddies that appear on their owner's space when set, then travel to the space they were set
# to, facing away from the owner the whole time (the facing is kept until they leave play).
# Their pictures face left.
const SPAWN_FROM_OWNER_BUDDIES := ["georgexiii1", "georgexiii2"]
# Buddies that just appear in their space, facing away from their owner (kept until they leave
# play). Their pictures face left.
const FACE_AWAY_FROM_OWNER_BUDDIES := ["impishgypsophila1", "impishgypsophila2"]
# And the ones that show a band centred elsewhere: the band's centre, as a fraction of the
# picture's height (Ouroboros: the middle half, around the black portal).
const HALF_SPACE_BAND_CENTER := {
	"ouroboros_secret": 0.56,
	"ouroboros_nothing": 0.56,
	"ouroboros_move": 0.56,
}
# Pictures that face right: flipped to face the opponent when they are to its left.
const FACE_OPPONENT_BUDDIES := ["ouroboros_secret", "ouroboros_nothing", "ouroboros_move", "azhi",
		"merkava_ipersistentlycling", "shiftingsands1", "shiftingsands2"]
# Of those, the pictures that face left instead (flipped when the opponent is to their right).
const FACES_LEFT_BUDDIES := ["shiftingsands1", "shiftingsands2"]
# And the ones that show its top part.
const HALF_SPACE_SHOW_TOP := ["burrowinghorror1", "burrowinghorror2", "xotlanianpillar1", "xotlanianpillar2",
		"icespike1", "icespike2", "icespike3", "icespike4", "icespike5", "gravitron",
		"djanette_spellcircle", "azhi", "hilda_condensitygloom", "merkava_ipersistentlycling", "serena_default",
		"shadowoverspace1", "shadowoverspace2", "shiftingsands1", "shiftingsands2", "scheme1", "scheme2",
		"georgexiii1", "georgexiii2", "ivyblossom1", "ivyblossom2"]
# Of those, the ones whose picture shows its bottom part when sharing a space (the rest show a
# band across the middle).
const HALF_SPACE_SHOW_BOTTOM := ["shieldknight", "nirvana_active", "nirvana_disabled",
		"dissolveA1", "dissolveA2", "dissolveB1", "dissolveB2", "dissolveC1", "dissolveC2", "mantenbo", "burrow",
		"impishgypsophila1", "impishgypsophila2"]

func _is_eddie(ch) -> bool:
	return is_instance_valid(ch) and ch.has_method("get_buddy_id") and HALF_SPACE_BUDDY_ICONS.has(str(ch.get_buddy_id()))

# Eddie's face, cut from his buddy card (the grinning head at the top of the art); other
# half-space buddies use their own picture, cut to fit.
# `aspect` is the width / height of the box it fills (1 = square, 0.5 = sharing a space).
func _eddie_face(mine : bool, aspect : float = 1.0, buddy_id : String = "eddie") -> Texture2D:
	var icon_path : String = HALF_SPACE_BUDDY_ICONS.get(buddy_id, "")
	if icon_path != "":
		var pic : Texture2D = _buddy_picture(icon_path)
		if pic != null and aspect > 1.0 and HALF_SPACE_BAND_CENTER.has(buddy_id):
			var csz := pic.get_size()
			var ch2 := minf(csz.y, csz.x / aspect)
			var band_top := clampf(csz.y * float(HALF_SPACE_BAND_CENTER[buddy_id]) - ch2 / 2.0, 0.0, csz.y - ch2)
			var mid := AtlasTexture.new()
			mid.atlas = pic
			mid.region = Rect2(0.0, band_top, csz.x, ch2)
			return mid
		if pic == null or aspect <= 1.0 or not (buddy_id in HALF_SPACE_SHOW_BOTTOM or buddy_id in HALF_SPACE_SHOW_TOP):
			return _portrait_crop(pic, aspect)
		# Sharing a space (a wide band): the bottom (or top) of the picture.
		var psz := pic.get_size()
		var bh := minf(psz.y, psz.x / aspect)
		var band := AtlasTexture.new()
		band.atlas = pic
		band.region = Rect2(0.0, 0.0 if buddy_id in HALF_SPACE_SHOW_TOP else psz.y - bh, psz.x, bh)
		return band
	var card = game.player_buddy_character_card if mine else game.opponent_buddy_character_card
	if card == null or not is_instance_valid(card) or card.fancy_card == null or card.fancy_card.texture == null:
		return null
	var tex : Texture2D = card.fancy_card.texture
	var ts := tex.get_size()
	var hgt := ts.y * 0.273
	var cy := ts.y * 0.157
	if aspect > 1.0:
		hgt = ts.y * 0.095 # a wide band: just his eyes and grin
		cy = ts.y * 0.188
	var wid := minf(hgt * aspect, ts.x)
	var at := AtlasTexture.new()
	at.atlas = tex
	at.region = Rect2(ts.x * 0.493 - wid / 2.0, cy - hgt / 2.0, wid, hgt)
	return at

# A portrait cut to its middle part, to fill a box `aspect` times as wide as it is tall.
func _portrait_crop(tex : Texture2D, aspect : float) -> Texture2D:
	if tex == null:
		return null
	var ts := tex.get_size()
	var wid := minf(ts.x, ts.y * aspect)
	var hgt := minf(ts.y, wid / aspect)
	var at := AtlasTexture.new()
	at.atlas = tex
	# A wide band sits a little above the middle, where the eyes are.
	var top := (ts.y - hgt) / 2.0 if aspect <= 1.0 else clampf(ts.y * 0.4 - hgt / 2.0, 0.0, ts.y - hgt)
	at.region = Rect2((ts.x - wid) / 2.0, top, wid, hgt)
	return at

# Eddie's arena icon: his face in a black frame.
func _make_eddie_icon(mine : bool) -> TextureRect:
	var r := _make_icon(_owner_border(mine))
	r.stretch_mode = TextureRect.STRETCH_SCALE
	r.set_meta("eddie_side", 0 if mine else 1)
	r.set_meta("token_side", 0 if mine else 1)
	return r

# The border colour of a side's character icon (red / blue): puppets and tokens on the arena
# are outlined in it too.
func _owner_border(mine : bool) -> Color:
	return (p1_icon if mine else p2_icon).get_meta("border_color", Color.WHITE)

# Smoothly slides a control to a new position / size (snaps when `snap` is set,
# e.g. on first placement or after a layout change).
func _glide_to(node : Control, pos : Vector2, new_size : Vector2, snap : bool = false) -> void:
	if node.has_meta("glide_tween"):
		var old_tween = node.get_meta("glide_tween")
		if old_tween != null and is_instance_valid(old_tween):
			old_tween.kill()
		node.remove_meta("glide_tween")
	if _snap_icons or snap or not node.is_inside_tree():
		node.position = pos
		node.size = new_size
		return
	if node.position.is_equal_approx(pos) and node.size.is_equal_approx(new_size):
		return
	var tween := node.create_tween().set_parallel(true)
	tween.tween_property(node, "position", pos, ICON_GLIDE_TIME).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_IN_OUT)
	tween.tween_property(node, "size", new_size, ICON_GLIDE_TIME).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_IN_OUT)
	node.set_meta("glide_tween", tween)

const ICON_GLIDE_TIME := 0.35
var _snap_icons := false

# Characters whose arena icon shows the bottom of its picture when halved (the rest show a band
# a little above the middle, where the eyes usually are).
const ARENA_ICON_SPLIT_BOTTOM := ["carlclover", "shovelshield"]

func load_portraits() -> void:
	for pair in [[game.player_deck, p1_icon], [game.opponent_deck, p2_icon]]:
		var deck_id : String = str(pair[0].get("id", "custom"))
		# (an arena-only picture, when a character has one, comes first: the portrait itself is
		# also the character select icon)
		var candidates := ["res://assets/icons/%s_arena.png" % deck_id,
			"res://assets/portraits/%s.png" % deck_id,
			"res://assets/portraits/%s.png" % deck_id.trim_prefix("custom_"),
			"res://assets/portraits/custom.png"]
		for path in candidates:
			if ResourceLoader.exists(path):
				pair[1].texture = load(path)
				break
		# (when the icon is halved, sharing its space with a buddy: see _place_icon)
		pair[1].set_meta("split_bottom", deck_id in ARENA_ICON_SPLIT_BOTTOM)

# --------------------------------------------------------------------------
# Gauge strips
# --------------------------------------------------------------------------

func refresh_gauge() -> void:
	if not _built:
		return
	var g = game
	# (gauge-linked boosts, e.g. Psycho Power: their gem follows the gauge)
	if USE_STAT_GEMS and not (_boost_card_ids[0].is_empty() and _boost_card_ids[1].is_empty()):
		_update_gem_values()
	for side in range(2):
		var is_p := side == 0
		var zone : Node = g.get_node("AllCards/PlayerGauge" if is_p else "AllCards/OpponentGauge")
		# A card still on its way through the screen center (waiting its turn, or held there in
		# focus) has no gauge box yet: its box grows in once the focus pause is over.
		var cards := zone.get_children().filter(func(c): return not _gauge_card_in_focus_flight(c))
		# The Overdrive's cards (Season 5) follow the gauge's, in boxes with an ebbing crimson border.
		var n_gauge := cards.size()
		var od_zone : Node = g.get_node_or_null("AllCards/PlayerOverdrive" if is_p else "AllCards/OpponentOverdrive")
		var od_cards : Array = []
		if OVERDRIVE_IN_GAUGE and od_zone != null:
			od_cards = od_zone.get_children().filter(func(c): return c is CardBase and not _gauge_card_in_focus_flight(c))
		cards.append_array(od_cards)
		var holder : Node2D = gauge_nodes[side]
		holder.z_index = 4 # above the gauge-strip button so the boxes get their own taps
		if GlobalSettings.phone_controls_active():
			if is_p:
				_gauge_slots.clear()
				_od_slots.clear()
				_od_rect = Rect2()
			# Clicks go to the last control in tree order, so the boxes must come after
			# the gauge-strip button.
			backdrop.move_child(holder, -1)
		for old in holder.get_children():
			holder.remove_child(old)
			old.queue_free()
		var slots := maxi(7, cards.size() + (1 if od_zone != null and od_zone.get_child_count() > od_cards.size() else 0))
		var bolt_rects : Array = []
		var avail := W / 2.0 - 12.0
		var gsz := minf(avail / slots - 3.0, gauge_h - 6.0)
		var total := slots * (gsz + 3.0) - 3.0
		# Each strip starts at the center line and runs out toward its screen edge.
		var x0 := W / 2.0 - 6.0 - total if is_p else W / 2.0 + 6.0
		var y0 := gauge_y + (gauge_h - gsz) / 2.0
		for i in range(slots):
			var filled := i < cards.size()
			var in_od := filled and i >= n_gauge
			var slot := Panel.new()
			slot.mouse_filter = Control.MOUSE_FILTER_IGNORE
			slot.add_theme_stylebox_override("panel", _style(
				Color(0.55, 0.85, 1.0) if filled else Color(0.30, 0.62, 0.85),
				Color(0.85, 0.95, 1.0) if filled else Color(0.15, 0.35, 0.6), 2, 4))
			if in_od:
				slot.add_child(_overdrive_ring(gsz))
			# Both gauges fill from the center of the screen outward: yours (the left half) right
			# to left, the opponent's (the right half) left to right.
			var px : int = slots - 1 - i if is_p else i
			slot.position = Vector2(x0 + px * (gsz + 3.0), y0)
			slot.size = Vector2(gsz, gsz)
			if filled and _gauge_prev_cards[side] >= 0 and i >= _gauge_prev_cards[side]:
				# A card just went to the gauge: its box lights up (see _light_gauge_box).
				slot.set_meta("grow_in", true)
			holder.add_child(slot)
			bolt_rects.append(Rect2(slot.position, slot.size))
			if i == 0 and not filled:
				slot.add_child(_gauge_g_label(side, gsz))
			if filled:
				var icon := TextureRect.new()
				icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
				icon.texture = _moon_icon(cards[i])
				icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
				icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
				icon.position = Vector2(2, 2)
				icon.size = Vector2(gsz - 4, gsz - 4)
				icon.z_index = 2 # over the lightning (z 5; the boxes are z 4)
				slot.add_child(icon)
				# Special / ultra marker, centered in the gauge box.
				var gcard = cards[i]
				if gcard.badge_text != "":
					var bl := _make_badge_label(gcard, gsz)
					bl.z_index = 2 # over the lightning too
					slot.add_child(bl)
				if in_od:
					# An Overdrive box: a tap or a long press focuses its card.
					# (yours: a tap selects it while an Overdrive card is being chosen, e.g. the start of
					# turn Overdrive effect)
					var od_card = gcard
					var od_btn := _invisible_button()
					od_btn.size = Vector2(gsz, gsz)
					slot.add_child(od_btn)
					if is_p:
						_od_slots.append([slot, gcard])
						var r := Rect2(slot.position, slot.size)
						_od_rect = r if _od_rect.size == Vector2.ZERO else _od_rect.merge(r)
						_wire_tap_hold(od_btn, func(): _gauge_slot_tap(od_card), func(): _gauge_slot_hold(od_card))
					else:
						_wire_tap_hold(od_btn, func(): _gauge_slot_hold(od_card), func(): _gauge_slot_hold(od_card))
				elif is_p and GlobalSettings.phone_controls_active():
					# Phone controls: tap a gauge box to select that card (while gauge can
					# be spent); long press to focus it. Otherwise the tap opens the gauge.
					var slot_card = gcard
					var slot_btn := _invisible_button()
					slot_btn.size = Vector2(gsz, gsz)
					slot.add_child(slot_btn)
					_gauge_slots.append([slot, gcard])
					_wire_tap_hold(slot_btn, func(): _gauge_slot_tap(slot_card),
							func(): _gauge_slot_hold(slot_card))
				elif GlobalSettings.phone_controls_active():
					# Opponent's gauge box: a tap or a long press focuses that card (an empty part
					# of their strip opens their gauge window).
					var oslot_card = gcard
					var oslot_btn := _invisible_button()
					oslot_btn.size = Vector2(gsz, gsz)
					slot.add_child(oslot_btn)
					_wire_tap_hold(oslot_btn, func(): _gauge_slot_hold(oslot_card),
							func(): _gauge_slot_hold(oslot_card))
		for sl in holder.get_children():
			if sl.has_meta("grow_in"):
				_light_gauge_box(holder, sl)
		_update_gauge_bolts(side, bolt_rects, n_gauge)
		_gauge_prev_cards[side] = cards.size()
		gauge_center[side] = Vector2(x0 + total / 2.0, gauge_y + gauge_h / 2.0)
		var panel = g.get_node("PlayerZones/PlayerGauge" if is_p else "OpponentZones/OpponentGauge")
		panel.center_override = gauge_center[side]
		# Cards going into the Overdrive land on the next box out (after their stop at the center).
		var od_panel = g.get_node_or_null("PlayerZones/PlayerOverdrive" if is_p else "OpponentZones/OpponentOverdrive")
		if od_panel != null and "center_override" in od_panel:
			var nx : int = mini(cards.size(), slots - 1)
			var npx : int = slots - 1 - nx if is_p else nx
			od_panel.center_override = Vector2(x0 + npx * (gsz + 3.0) + gsz / 2.0, y0 + gsz / 2.0)
		# The Overdrive's count: at the bottom centre of the character's arena icon.
		_update_od_icon_badge(side, od_cards.size() if OVERDRIVE_IN_GAUGE else 0)

# ---- Astral Heat waiting (Season 5) -----------------------------------------------------------------
# Until a manual reshuffle adds a side's Astral Heat to their deck, that deck's icon has a glowing
# pink border.
const ASTRAL_GLOW_NAME := "PhoneAstralGlow"
const ASTRAL_PINK := Color(1.0, 0.35, 0.8)
var _astral_glow_on : Array = [false, false]

func _update_astral_glow() -> void:
	for side in range(2):
		var want := _astral_pending(side)
		if want == _astral_glow_on[side]:
			continue
		_astral_glow_on[side] = want
		var btn = panels.get("deck_btn_p" if side == 0 else "deck_btn_o")
		if btn == null or not is_instance_valid(btn):
			continue
		var glow := btn.get_node_or_null(ASTRAL_GLOW_NAME) as Panel
		if glow == null:
			if not want:
				continue
			glow = Panel.new()
			glow.name = ASTRAL_GLOW_NAME
			glow.mouse_filter = Control.MOUSE_FILTER_IGNORE
			# (just the border glows: a bright pink edge with softer pink bands just outside it; the
			# icon itself is left alone)
			glow.add_theme_stylebox_override("panel", StyleBoxEmpty.new())
			glow.set_anchors_preset(Control.PRESET_FULL_RECT)
			for band in [[7.0, 0.18], [4.5, 0.35], [2.0, 1.0]]:
				var sb := StyleBoxFlat.new()
				sb.bg_color = Color(0, 0, 0, 0)
				sb.draw_center = false
				sb.set_border_width_all(3)
				sb.border_color = Color(ASTRAL_PINK, float(band[1]))
				sb.set_corner_radius_all(6 + int(band[0]))
				sb.set_expand_margin_all(float(band[0]))
				var edge := Panel.new()
				edge.mouse_filter = Control.MOUSE_FILTER_IGNORE
				edge.add_theme_stylebox_override("panel", sb)
				edge.set_anchors_preset(Control.PRESET_FULL_RECT)
				glow.add_child(edge)
			btn.add_child(glow)
			var t := glow.create_tween().set_loops()
			t.tween_property(glow, "modulate:a", 0.55, 1.0).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
			t.tween_property(glow, "modulate:a", 1.0, 1.0).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
		glow.visible = want

# ---- Overdrive in the gauge strip (Season 5) ------------------------------------------------------
const OVERDRIVE_IN_GAUGE := true
# (the red of Season 5's exceeded character cards)
const OVERDRIVE_CRIMSON := Color(0.86, 0.06, 0.18)
const OVERDRIVE_EBB_TIME := 1.1

# An Overdrive box's border: crimson, ebbing (fading down and back up, over and over).
func _overdrive_ring(gsz : float) -> Panel:
	var ring := Panel.new()
	ring.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(OVERDRIVE_CRIMSON, 0.18)
	sb.set_border_width_all(3)
	sb.border_color = OVERDRIVE_CRIMSON
	sb.set_corner_radius_all(4)
	sb.shadow_color = Color(OVERDRIVE_CRIMSON, 0.7)
	sb.shadow_size = 4
	ring.add_theme_stylebox_override("panel", sb)
	ring.position = Vector2(-1, -1)
	ring.size = Vector2(gsz + 2.0, gsz + 2.0)
	ring.z_index = 3 # (over the box's icon and the lightning)
	# (all the rings ebb together: their phase follows the clock, not when they were made)
	var phase : float = fmod(Time.get_ticks_msec() / 1000.0, OVERDRIVE_EBB_TIME * 2.0)
	var t := ring.create_tween().set_loops()
	t.tween_property(ring, "modulate:a", 0.35, OVERDRIVE_EBB_TIME).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	t.tween_property(ring, "modulate:a", 1.0, OVERDRIVE_EBB_TIME).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	t.custom_step(phase)
	return ring

# The number of cards in a side's Overdrive, in the gauge strip's outer bottom corner; a tap opens
# that Overdrive's window.
var _od_icon_badges : Array = [null, null]

# A side's Overdrive count, riding on the bottom centre of their arena icon (hidden at 0).
func _update_od_icon_badge(side : int, n : int) -> void:
	var icon : TextureRect = p1_icon if side == 0 else p2_icon
	if icon == null:
		return
	var b = _od_icon_badges[side]
	if n <= 0:
		if b != null and is_instance_valid(b):
			b.visible = false
		return
	if b == null or not is_instance_valid(b):
		b = _overdrive_count_badge(side, n, 0.0, 0.0)
		b.name = "OverdriveCount"
		icon.add_child(b)
		var bs : float = b.size.x
		b.anchor_left = 0.5
		b.anchor_right = 0.5
		b.anchor_top = 1.0
		b.anchor_bottom = 1.0
		b.offset_left = -bs / 2.0
		b.offset_right = bs / 2.0
		b.offset_top = -bs - 2.0
		b.offset_bottom = -2.0
		_od_icon_badges[side] = b
	b.visible = true
	for ch in b.get_children():
		if ch is Label:
			ch.text = str(n)

func _overdrive_count_badge(side : int, n : int, x0 : float, total : float) -> Control:
	var bs := 30.0
	var b := _invisible_button()
	b.size = Vector2(bs, bs)
	var outer_x : float = x0 - bs - 4.0 if side == 0 else x0 + total + 4.0
	b.position = Vector2(clampf(outer_x, 2.0, W - bs - 2.0), gauge_y + gauge_h - bs - 1.0)
	b.z_index = 6
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.25, 0.0, 0.05, 0.92)
	sb.set_border_width_all(2)
	sb.border_color = OVERDRIVE_CRIMSON
	sb.set_corner_radius_all(int(bs / 2.0))
	var bg := Panel.new()
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bg.add_theme_stylebox_override("panel", sb)
	bg.size = b.size
	b.add_child(bg)
	var lbl := Label.new()
	lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	lbl.text = str(n)
	lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lbl.size = b.size
	lbl.add_theme_font_size_override("font_size", 18)
	lbl.add_theme_color_override("font_color", Color.WHITE)
	lbl.add_theme_color_override("font_outline_color", Color(0.2, 0.0, 0.02))
	lbl.add_theme_constant_override("outline_size", 4)
	b.add_child(lbl)
	b.pressed.connect(func():
		if side == 0:
			_toggle_popout(game.CardPopoutType.CardPopoutType_OverdrivePlayer, game._on_player_overdrive_gauge_clicked)
		else:
			_toggle_popout(game.CardPopoutType.CardPopoutType_OverdriveOpponent, game._on_opponent_overdrive_gauge_clicked))
	return b

# A card just went to the gauge: its box, still looking empty, glows up (a bright light-blue glow
# swelling round and over it), turns to a filled box at the glow's peak, and the glow fades while
# the card's icon (and special / ultra marker) fades in.
const GAUGE_GLOW_UP := 0.26
const GAUGE_GLOW_DOWN := 0.55
const GAUGE_ICON_FADE := 0.48

func _light_gauge_box(holder : Node, slot : Panel) -> void:
	var filled_sb : StyleBox = slot.get_theme_stylebox("panel")
	slot.add_theme_stylebox_override("panel", _style(Color(0.30, 0.62, 0.85), Color(0.15, 0.35, 0.6), 2, 4))
	var fades : Array = []
	for ch in slot.get_children():
		if ch is CanvasItem and not ch is Button:
			ch.modulate.a = 0.0
			fades.append(ch)
	var glow := Panel.new()
	glow.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var gsb := StyleBoxFlat.new()
	gsb.bg_color = Color(0.85, 0.97, 1.0, 0.85)
	gsb.set_corner_radius_all(5)
	gsb.shadow_color = Color(0.55, 0.9, 1.0, 0.9)
	gsb.shadow_size = 10
	glow.add_theme_stylebox_override("panel", gsb)
	glow.position = slot.position
	glow.size = slot.size
	glow.z_index = 3 # (over the box and its icon: z 2)
	glow.modulate.a = 0.0
	holder.add_child(glow)
	var t := glow.create_tween()
	t.tween_property(glow, "modulate:a", 1.0, GAUGE_GLOW_UP).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	t.tween_callback(func():
		if is_instance_valid(slot):
			slot.add_theme_stylebox_override("panel", filled_sb))
	t.tween_property(glow, "modulate:a", 0.0, GAUGE_GLOW_DOWN).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	for f in fades:
		t.parallel().tween_property(f, "modulate:a", 1.0, GAUGE_ICON_FADE)
	t.tween_callback(glow.queue_free)

# A gauge card that hasn't finished its stop at the screen center (queued, flying there, or held
# there in focus).
func _gauge_card_in_focus_flight(c) -> bool:
	return c is CardBase and c.state == CardBase.CardState.CardState_Discarding \
			and (c.has_meta("phone_center_wait") or c.has_meta("phone_center_hold"))

# ---- Gauge "G" and lightning -----------------------------------------------------------------
# An empty gauge shows a big calligraphic "G" in its first space, in its player's color with a black
# border (the first gauge card covers it). Gauge cards send bolts of lightning along the strip
# (see gauge_bolts.gd).
const GAUGE_COLORS := [Color(0.95, 0.25, 0.2), Color(0.3, 0.45, 1.0)] # [red, blue]

# A side's color (0 = you, 1 = the opponent): red for whoever went first, blue for the other.
func _gauge_color(side : int) -> Color:
	return GAUGE_COLORS[0 if (side == 0) == _player_first else 1]
var _gauge_g_font : FontVariation = null
var _gauge_bolts : Array = [null, null]
var _gauge_prev_cards : Array = [-1, -1] # gauge size at the last refresh (new boxes grow in)

# The "G" glyph's ink box (Lavishly Yours, at font size 1000, relative to its baseline origin):
# measured from the font file, so the letter can be scaled and centered to fill its box exactly
# (script glyphs sit well off center in their line box).
const GAUGE_G_INK := Rect2(-89.0, -779.0, 841.0, 1040.0)

func _gauge_g_label(side : int, gsz : float) -> Control:
	if _gauge_g_font == null:
		_gauge_g_font = FontVariation.new()
		_gauge_g_font.base_font = load("res://fonts/LavishlyYours-Regular.ttf")
	var c := Control.new()
	c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	c.position = Vector2.ZERO
	c.size = Vector2(gsz, gsz)
	var outline := maxi(4, int(gsz * 0.12))
	# Fit the ink (plus its black border) inside the box, with a little room to spare.
	var room := gsz - outline - gsz * 0.08
	var fsize := int(room * 1000.0 / maxf(GAUGE_G_INK.size.x, GAUGE_G_INK.size.y))
	var k := fsize / 1000.0
	var ink_center := (GAUGE_G_INK.position + GAUGE_G_INK.size / 2.0) * k
	var baseline := Vector2(gsz, gsz) / 2.0 - ink_center
	var col : Color = _gauge_color(side)
	var font : Font = _gauge_g_font
	c.draw.connect(func():
		c.draw_string_outline(font, baseline, "G", HORIZONTAL_ALIGNMENT_LEFT, -1, fsize, outline, Color.BLACK)
		c.draw_string(font, baseline, "G", HORIZONTAL_ALIGNMENT_LEFT, -1, fsize, col))
	return c

var _gauge_bolt_clips : Array = [null, null]
# The gauge lightning (gauge_bolts.gd) is off for now; set to true to bring it back (or use it in
# a theme). The 7 boxes and the "G" stay either way.
const USE_GAUGE_BOLTS := false

func _update_gauge_bolts(side : int, rects : Array, cards : int) -> void:
	if not USE_GAUGE_BOLTS:
		return
	var bolts = _gauge_bolts[side]
	var clip : Control = _gauge_bolt_clips[side]
	if bolts == null or not is_instance_valid(bolts) or clip == null or not is_instance_valid(clip):
		# The bolts are clipped to their gauge strip, so their glow never spills over the boost
		# windows above or the arena below. They sit over the gauge boxes (z 4) and under the
		# boxes' icons (z 6) and focused cards (z 10).
		clip = Control.new()
		clip.mouse_filter = Control.MOUSE_FILTER_IGNORE
		clip.clip_contents = true
		clip.z_index = 5
		backdrop.add_child(clip)
		bolts = load("res://scenes/game/gauge_bolts.gd").new()
		clip.add_child(bolts)
		_gauge_bolts[side] = bolts
		_gauge_bolt_clips[side] = clip
	if not rects.is_empty():
		var area : Rect2 = rects[0]
		for r in rects:
			area = area.merge(r)
		clip.position = area.position - Vector2(3, 0)
		clip.size = area.size + Vector2(6, 0)
		bolts.position = -clip.position
	bolts.set_gauge(rects, cards, _gauge_color(side))

# The card-type "moon" icon is in the top-left corner of every card image.
func _moon_icon(card) -> Texture2D:
	var tex : Texture2D = card.card_url_loaded_image
	if tex == null:
		return null
	var s := tex.get_size()
	# Region in 750 x 1024 card coordinates that is centered on the icon.
	# Seasons 1-4 and 8 print the normal-attack shape in the top-right corner,
	# seasons 5-7 in the top-left.
	var mine : bool = str(card.get_parent().name).begins_with("Player")
	var deck : Dictionary = game.player_deck if mine else game.opponent_deck
	var side_hint := -1
	var season_num := 0
	if deck.has("season"):
		season_num = int(str(deck["season"]))
		if season_num >= 1 and season_num <= 8:
			side_hint = 0 if (season_num >= 5 and season_num <= 7) else 1
	var r : Rect2 = _icon_region(tex, side_hint, season_num)
	var atlas := AtlasTexture.new()
	atlas.atlas = tex
	atlas.region = Rect2(r.position.x * s.x / 750.0, r.position.y * s.y / 1024.0,
			r.size.x * s.x / 750.0, r.size.y * s.y / 1024.0)
	return atlas

var _icon_side_cache := {}

# Locates the colourful shape icon in a top corner (750 x 1024 coordinates) by
# taking the biggest connected blob of vivid pixels in a search window. Returns
# a square Rect2 centered on it, or an empty Rect2 when nothing is found.
func _find_glyph(img : Image, right_side : bool) -> Rect2:
	var w := img.get_width()
	var h := img.get_height()
	var k := w / 750.0
	var step := 4.0
	var win_w := 140.0
	var win_h := 140.0
	var y_start := 20.0
	var x_start := 750.0 - 15.0 - win_w if right_side else 15.0
	var cols := int(win_w / step)
	var rows := int(win_h / step)
	var mask := PackedByteArray()
	mask.resize(cols * rows)
	for r in range(rows):
		for c in range(cols):
			var x := int((x_start + c * step) * k)
			var y := int((y_start + r * step) * k)
			if x >= w or y >= h:
				continue
			var col := img.get_pixel(x, y)
			if col.s > 0.3 and col.v > 0.25:
				mask[r * cols + c] = 1
	var label := PackedInt32Array()
	label.resize(cols * rows)
	var best_count := 0
	var best_box := Rect2i()
	var next_label := 1
	for start in range(cols * rows):
		if mask[start] == 0 or label[start] != 0:
			continue
		var stack : Array[int] = [start]
		label[start] = next_label
		var count := 0
		var minc := cols
		var maxc := 0
		var minr := rows
		var maxr := 0
		while not stack.is_empty():
			var idx : int = stack.pop_back()
			var c := idx % cols
			var r := idx / cols
			count += 1
			minc = mini(minc, c)
			maxc = maxi(maxc, c)
			minr = mini(minr, r)
			maxr = maxi(maxr, r)
			for dr in range(-2, 3):
				for dc in range(-2, 3):
					var nc := c + dc
					var nr := r + dr
					if nc < 0 or nr < 0 or nc >= cols or nr >= rows:
						continue
					var ni := nr * cols + nc
					if mask[ni] == 1 and label[ni] == 0:
						label[ni] = next_label
						stack.append(ni)
		next_label += 1
		var bw := maxc - minc + 1
		var bh := maxr - minr + 1
		# Glyph-sized and roughly square blobs only.
		if count >= 10 and bw * step >= 40.0 and bw * step <= 150.0 and bh * step >= 40.0 and bh * step <= 150.0 and count > best_count:
			best_count = count
			best_box = Rect2i(minc, minr, bw, bh)
	if best_count == 0:
		return Rect2()
	var cx := x_start + (best_box.position.x + best_box.size.x / 2.0) * step
	var cy := y_start + (best_box.position.y + best_box.size.y / 2.0) * step
	var side := clampf(maxf(best_box.size.x, best_box.size.y) * step * 1.2, 70.0, 150.0)
	var px := clampf(cx - side / 2.0, 0.0, 750.0 - side)
	var py := maxf(cy - side / 2.0, 0.0)
	return Rect2(px, py, side, side)

# Finds which top corner holds the card-type disc. The disc has a distinctive
# signature: a bright white rim at radius ~72 with a non-white interior just
# inside it. Defaults to the left corner.
func _icon_region(tex : Texture2D, side_hint : int = -1, season : int = 0) -> Rect2:
	# Measured icon positions (center x, center y, box size) in 750 x 1024 card
	# coordinates for the seasons whose normal-attack icon sits in the top right.
	# Seasons 5-7 use the round icon at the top left (found by the code below).
	var season_icons := {
		1: Vector3(658.0, 92.0, 96.0),
		2: Vector3(674.0, 89.0, 120.0),
		3: Vector3(671.0, 89.0, 112.0),
		4: Vector3(678.0, 66.0, 128.0),
		8: Vector3(646.0, 104.0, 140.0),
	}
	if season_icons.has(season):
		var si : Vector3 = season_icons[season]
		return Rect2(si.x - si.z / 2.0, maxf(si.y - si.z / 2.0, 0.0), si.z, si.z)
	var key := tex.get_instance_id()
	if _icon_side_cache.has(key):
		return _icon_side_cache[key]
	# Default: disc icon at the top-left (144 x 136 px box centered at 72, 68).
	var result := Rect2(0.0, 0.0, 144.0, 136.0)
	var img : Image = tex.get_image()
	if img != null and not img.is_empty():
		var w := img.get_width()
		var h := img.get_height()
		var k := w / 750.0
		var scores := []
		for cx_base in [72.0, 750.0 - 72.0]:
			var rim := 0.0
			var inner := 0.0
			var n_rim := 0
			var n_inner := 0
			for a in range(0, 360, 5):
				for r in [64.0, 68.0, 72.0]:
					var x := int((cx_base + r * cos(deg_to_rad(a))) * k)
					var y := int((68.0 + r * sin(deg_to_rad(a))) * k)
					if x < 0 or y < 0 or x >= w or y >= h:
						continue
					var col := img.get_pixel(x, y)
					var white : bool = col.v > 0.85 and col.s < 0.2
					if r == 72.0:
						n_rim += 1
						if white:
							rim += 1.0
					else:
						n_inner += 1
						if white:
							inner += 1.0
			scores.append(rim / maxf(n_rim, 1.0) - inner / maxf(n_inner, 1.0))
		# When the season says the icon is on the left (seasons 5-7), only the left corner
		# counts: pale art in the right corner (e.g. the sky on Chipp's Slash) can look like a
		# white disc rim.
		var disc_score : float = scores[0] if side_hint == 0 else maxf(scores[0], scores[1])
		if side_hint != 1 and disc_score >= 0.08:
			# Disc-style icon (white rim). Right corner box is mirrored.
			if side_hint < 0 and scores[1] > scores[0] + 0.05:
				result = Rect2(750.0 - 144.0, 0.0, 144.0, 136.0)
		else:
			# Plain-glyph icon (no disc): it is the colourful blob in one of the
			# top corners, centered about (79, 89) from the left edge or the
			# mirror of that from the right edge. Compare colourfulness.
			var right_side : bool = side_hint == 1
			if side_hint < 0:
				var glyph := []
				for cx_base in [0.105 * 750.0, 0.895 * 750.0]:
					var hit := 0
					var n := 0
					for dy in range(-34, 35, 3):
						for dx in range(-38, 39, 3):
							var x := int((cx_base + dx) * k)
							var y := int((89.0 + dy) * k)
							if x < 0 or y < 0 or x >= w or y >= h:
								continue
							n += 1
							var col := img.get_pixel(x, y)
							if col.s > 0.3 and col.v > 0.2:
								hit += 1
					glyph.append(float(hit) / maxf(n, 1.0))
				right_side = glyph[1] > glyph[0] + 0.12
			var found : Rect2 = _find_glyph(img, right_side)
			if found.size.x > 0.0:
				result = found
			else:
				var gx := 0.895 * 750.0 if right_side else 0.105 * 750.0
				result = Rect2(gx - 56.0, 33.0, 112.0, 112.0)
	_icon_side_cache[key] = result
	return result

# --------------------------------------------------------------------------
# Bottom bar
# --------------------------------------------------------------------------

func on_game_ready() -> void:
	if not _built:
		return
	_update_rounded_hand_cards() # (every card on the board gets rounded corners)
	var g = game
	load_portraits()
	var res = g.player_deck.get("image_resources", {})
	if res.has("cardback"):
		var back : Texture2D = await g.image_loader.get_card_image(res["cardback"]["url"], 0)
		for r in [sealed_rect, deck_rect, discard_rect, hand_pile_rects[0]]:
			if r != null:
				r.texture = back
	if player_name_label != null:
		var pname : String = str(g.game_wrapper.get_player_name(Enums.PlayerId.PlayerId_Player))
		# Offline (vs CPU) games use a placeholder name; show the main-menu name instead.
		if g.game_wrapper.is_ai_game() and GlobalSettings.DefaultPlayerName != "":
			pname = GlobalSettings.DefaultPlayerName
		player_name_label.text = pname
		g.opponent_name_label.text = str(g.game_wrapper.get_player_name(Enums.PlayerId.PlayerId_Opponent))
	var ores = g.opponent_deck.get("image_resources", {})
	if ores.has("cardback"):
		var oback : Texture2D = await g.image_loader.get_card_image(ores["cardback"]["url"], 0)
		for r in [osealed_rect, odeck_rect, odiscard_rect, hand_pile_rects[1]]:
			if r != null:
				r.texture = oback
	var deck = g.player_deck
	var on_exceed_text := ""
	if 'on_exceed' in deck:
		on_exceed_text = GameStrings.get_on_exceed_text(deck['on_exceed'])
	ability_text = on_exceed_text + GameStrings.get_effects_text(deck['ability_effects'])
	exceed_ability_text = GameStrings.get_effects_text(deck['exceed_ability_effects'])
	# Characters with their card's printed wording on file (see PERMANENT_BONUS_TEXT) show
	# that same wording here too.
	var did := str(deck.get("id", ""))
	var printed_entry = _printed_ability(did)
	if printed_entry != null:
		# Exactly as it is printed on the card (a null side keeps the generated text).
		if printed_entry[0] != null:
			ability_text = printed_entry[0]
		if printed_entry[1] != null:
			exceed_ability_text = printed_entry[1]
	elif PERMANENT_BONUS_TEXT.has(did) and did in PERMANENT_BONUS_CHARACTERS:
		ability_text = on_exceed_text + PERMANENT_BONUS_TEXT[did][0]
		exceed_ability_text = PERMANENT_BONUS_TEXT[did][1]
	ability_text = clean_action_area_text(ability_text, deck, false)
	exceed_ability_text = clean_action_area_text(exceed_ability_text, deck, true)
	_exceed_note[0] = _exceed_lines_of(ability_text)
	_exceed_note[1] = _exceed_lines_of(_front_ability_text(g.opponent_deck))
	refresh_counts()
	update_strip()
	_prewarm_icons()

# ---- The action area's wording, for every character -----------------------------------------
# * "When you Exceed" lines come first (front side); they're also the bonus box reminder.
# * The character action reads "ACTION: ..." (built from the deck's own action when the text has
#   none). The season-wide actions (Season 6's Revert, Season 8's Infusion) aren't listed.
# * Set-up instructions (the game handles set-up) and effects with no wording yet are left out.
const SETUP_LINE_PATTERN := "(?i)\\b(start(s)? (the game |the match )?with|begin(s)? (the game |the match )?with|half (of )?(your )?(starting )?life|at the start of the game|before the game)\\b"
# The season rules every character of a season shares (Season 3's Critical, Season 5's Astral
# Heat shuffled in, Season 8's Infusion): handled by the game and the season's help, not listed.
const SEASON_MECHANIC_PATTERN := "(?i)^(when you set a strike, (if not critical, )?you may spend 1 gauge to critical strike|when you set a strike, if not infused, you may spend 1 gauge to infusion|when you shuffle your discards into your deck, if you reshuffled as your action, add .* from your set aside zone to your deck)\\.?$"
var _setup_re : RegEx
var _season_re : RegEx
var _tag_re2 : RegEx

func clean_action_area_text(text : String, deck : Dictionary, exceeded : bool) -> String:
	if _setup_re == null:
		_setup_re = RegEx.create_from_string(SETUP_LINE_PATTERN)
		_season_re = RegEx.create_from_string(SEASON_MECHANIC_PATTERN)
		_tag_re2 = RegEx.create_from_string("\\[[^\\]]*\\]")
	# Hand-written text in paragraphs (a blank line between them) keeps its own order and spacing.
	if text.contains("\n\n"):
		var paras : Array = []
		for para in text.split("\n\n", false):
			var kept_lines : Array = []
			for raw in para.split("\n", false):
				var pl_ln : String = raw.strip_edges()
				var pl_plain : String = _tag_re2.sub(pl_ln, "", true).strip_edges()
				if pl_plain == "" or pl_plain.contains("MISSING") or _setup_re.search(pl_plain) != null \
						or _season_re.search(pl_plain) != null:
					continue
				if exceeded and pl_plain.to_lower().begins_with("when you exceed"):
					continue
				kept_lines.append(pl_ln)
			if not kept_lines.is_empty():
				paras.append("\n".join(PackedStringArray(kept_lines)))
		return "\n\n".join(PackedStringArray(paras))
	var exceed_lines : Array = []
	var action_lines : Array = []
	var other : Array = []
	for raw in text.split("\n", false):
		var ln : String = raw.strip_edges()
		var plain : String = _tag_re2.sub(ln, "", true).strip_edges()
		if plain == "" or plain.contains("MISSING") or _setup_re.search(plain) != null \
				or _season_re.search(plain) != null:
			continue
		# "[b]Action:[/b] X", "[b]1 Force ACTION:[/b] X" -> "[b]ACTION:[/b] X" ("Spend 1 Force: X")
		var am := RegEx.create_from_string("(?i)^\\[b\\]\\s*(?:(\\d+)\\s+(force|gauge)\\s+)?action:\\s*\\[/b\\]\\s*").search(ln)
		if am != null:
			var cost := ""
			if am.get_string(1) != "":
				cost = "Spend %s %s: " % [am.get_string(1), am.get_string(2).capitalize()]
			action_lines.append("[b]ACTION:[/b] " + cost + ln.substr(am.get_end()))
		elif plain.to_lower().begins_with("when you exceed"):
			exceed_lines.append(ln)
		else:
			other.append(ln)
	if action_lines.is_empty():
		var acts : Array = deck.get("character_action_exceeded", deck.get("character_action_default", [])) if exceeded \
				else deck.get("character_action_default", [])
		for a in acts:
			var line := _character_action_line(a)
			if line != "":
				action_lines.append(line)
	var out : Array = []
	if not exceeded:
		out.append_array(exceed_lines)
	out.append_array(action_lines)
	out.append_array(other)
	return "\n".join(PackedStringArray(out))

# One character action as an action area line ("" for a season-wide action, or one with no
# wording yet).
func _character_action_line(a : Dictionary) -> String:
	var eff = a.get("effect", {})
	var t := str(GameStrings.get_effect_text(eff)).strip_edges()
	var j := JSON.stringify(eff)
	if t == "" or t.contains("MISSING"):
		return ""
	# (Season 8's Infusion action, Season 6's Revert action: the same for every character there)
	if j.contains("\"infusion\"") and j.contains("take_bonus_actions") and not j.contains("draw") and not j.contains("advance"):
		return ""
	if t.begins_with("Infusion, Take 1 actions") or t.contains("Revert, Take 1 actions"):
		return ""
	t = t.replace(", Take 1 actions. Cannot cancel and striking ends turn.", ", take another action")
	t = t.replace("Take 1 actions. Cannot cancel and striking ends turn.", "Take another action")
	t = t.replace(" space(s)", "").replace(" card(s)", "")
	var cost := ""
	if int(a.get("gauge_cost", 0)) > 0:
		cost = "Spend %d Gauge: " % int(a["gauge_cost"])
	elif int(a.get("force_cost", 0)) > 0:
		cost = "Spend %d Force: " % int(a["force_cost"])
	return "[b]ACTION:[/b] " + cost + t

# A character's PRINTED_ABILITY_TEXT entry (an alternate deck, "jin_1", shares "jin"'s), or null.
func _printed_ability(did : String) -> Variant:
	if PRINTED_ABILITY_TEXT.has(did):
		return PRINTED_ABILITY_TEXT[did]
	var base := did.trim_suffix("_1")
	if base != did and PRINTED_ABILITY_TEXT.has(base):
		return PRINTED_ABILITY_TEXT[base]
	return null

# A deck's front-side ability text, as its action area would show it (see on_game_ready).
func _front_ability_text(deck : Dictionary) -> String:
	var oe : String = str(GameStrings.get_on_exceed_text(deck["on_exceed"])) if deck.has("on_exceed") else ""
	var did := str(deck.get("id", ""))
	var pe = _printed_ability(did)
	if pe != null and pe[0] != null:
		return clean_action_area_text(str(pe[0]), deck, false)
	if PERMANENT_BONUS_TEXT.has(did) and did in PERMANENT_BONUS_CHARACTERS:
		return clean_action_area_text(oe + str(PERMANENT_BONUS_TEXT[did][0]), deck, false)
	return clean_action_area_text(oe + GameStrings.get_effects_text(deck.get("ability_effects", [])), deck, false)

# Works out every card's gauge icon ahead of time, a few per frame, so the first time a list
# window (deck, gauge, discard...) opens it doesn't have to stop and read the card pictures.
var _prewarm_started : bool = false
var _backdrop_scripts : Array = [] # (kept loaded)
func _prewarm_icons() -> void:
	if _prewarm_started:
		return
	_prewarm_started = true
	# The window backdrops too: loading a backdrop script the first time a window opens costs
	# a moment on a phone.
	for key in WINDOW_THEMES[window_theme]:
		_backdrop_scripts.append(load(WINDOW_THEMES[window_theme][key]))
		await get_tree().process_frame
	for zone_name in ["AllCards/PlayerAllCopy", "AllCards/OpponentAllCopy"]:
		var zone = game.get_node_or_null(zone_name)
		if zone == null:
			continue
		for card in zone.get_children():
			if not (card is CardBase) or card.card_id < 0:
				continue
			var tries := 0
			while is_instance_valid(card) and card.card_url_loaded_image == null and tries < 120:
				await get_tree().process_frame
				tries += 1
			if is_instance_valid(card) and card.card_url_loaded_image != null:
				_moon_icon(card)
			await get_tree().process_frame
		await get_tree().process_frame

func refresh_counts() -> void:
	if not _built:
		return
	var g = game
	var gw = g.game_wrapper
	if gw.current_game == null:
		return
	var me := Enums.PlayerId.PlayerId_Player
	var opp := Enums.PlayerId.PlayerId_Opponent
	if hand_labels[0] != null:
		hand_labels[0].text = str(gw.get_player_hand_size(me))
		hand_labels[1].text = str(gw.get_player_hand_size(opp))
	if hand_pile_labels[0] != null:
		hand_pile_labels[0].text = str(gw.get_player_hand_size(me))
		hand_pile_labels[1].text = str(gw.get_player_hand_size(opp))
	deck_label.text = str(gw.get_player_deck_size(me))
	discard_label.text = str(gw.get_player_discards_size(me))
	var has_sealed : bool = 'has_sealed_area' in g.player_deck and g.player_deck['has_sealed_area']
	sealed_label.text = str(gw.get_player_sealed_size(me))
	sealed_rect.modulate.a = 1.0 if has_sealed else 0.35
	var exceeded : bool = gw.is_player_exceeded(me)
	# (exceeded: the exceeded side's own text, even when it has none)
	var text := _without_exceed_lines(exceed_ability_text) if exceeded else ability_text
	# ("When you Exceed" effects stay here on the front side; they're also in the bonus box on your
	# turn while you have the gauge to exceed: see _update_exceed_note.)
	var shown := "[center]%s[/center]" % text
	if ability_label.text != shown:
		ability_label.text = shown

	var od_p : bool = g.is_player_overdrive_visible(me)
	var od_o : bool = g.is_player_overdrive_visible(opp)
	# (the Overdrive is shown in the gauge strip instead: crimson boxes and a count, see
	# refresh_gauge; set OVERDRIVE_IN_GAUGE to false for the old buttons)
	overdrive_buttons[0].visible = od_p and not OVERDRIVE_IN_GAUGE
	overdrive_buttons[0].text = "Overdrive: %d" % gw.get_player_overdrive_size(me)
	overdrive_buttons[1].visible = od_o and not OVERDRIVE_IN_GAUGE
	overdrive_buttons[1].text = "Overdrive: %d" % gw.get_player_overdrive_size(opp)
	var opp_sealed : bool = 'has_sealed_area' in g.opponent_deck and g.opponent_deck['has_sealed_area']
	opp_sealed_button.visible = false
	odeck_label.text = str(gw.get_player_deck_size(opp))
	odiscard_label.text = str(gw.get_player_discards_size(opp))
	osealed_label.text = str(gw.get_player_sealed_size(opp))
	osealed_rect.modulate.a = 1.0 if opp_sealed else 0.35

	if save_replay_menu_button != null:
		save_replay_menu_button.visible = g.replay_saving_enabled

func refresh_all() -> void:
	update_strip()
	refresh_gauge()
	refresh_counts()
	layout_hand()

# --------------------------------------------------------------------------
# Hand + focus preview
# --------------------------------------------------------------------------

# Hand cards get rounded corners (a shader on the card face, back and black backing); a card
# that leaves the hand goes back to square corners.
var _rounded_card_mat : ShaderMaterial = null

func _rounded_mat() -> ShaderMaterial:
	if _rounded_card_mat == null:
		_rounded_card_mat = ShaderMaterial.new()
		_rounded_card_mat.shader = load("res://scenes/card/rounded_card.gdshader")
		_rounded_card_mat.set_shader_parameter("radius", ROUNDED_CARD_RADIUS)
		_rounded_card_mat.set_shader_parameter("size", Vector2(CARD_W, CARD_H))
	return _rounded_card_mat

# The corner radius, in card pixels (a card is 250 wide): about a playing card's.
const ROUNDED_CARD_RADIUS := 15.0
const ROUNDED_CARD_LAYERS : Array[String] = ["CardFocusFeatures/CardContainer/Background",
		"CardFocusFeatures/CardContainer/CardFront/FancyCard",
		"CardFocusFeatures/CardContainer/CardBack",
		"CardFocusFeatures/CardContainer/SelectedBorder"]

func _set_card_rounded(card, on : bool) -> void:
	if not is_instance_valid(card) or bool(card.get_meta("phone_rounded", false)) == on:
		return
	card.set_meta("phone_rounded", on)
	var mat : ShaderMaterial = _rounded_mat() if on else null
	if on:
		# Every layer fills the card's container, so they all share its size (the same for every card).
		var container := card.get_node_or_null("CardFocusFeatures/CardContainer") as Control
		if container != null and container.size.x > 0.0 and container.size.y > 0.0:
			mat.set_shader_parameter("size", container.size)
	for path in ROUNDED_CARD_LAYERS:
		var n := card.get_node_or_null(path) as CanvasItem
		if n != null:
			n.material = mat

# Every card on the board has rounded corners at all times (in the hand, the strike, the gauge,
# the discard piles...); cards made later get them as they are made (CardBase.phone_card_ready_hook).
func _update_rounded_hand_cards() -> void:
	var g = game
	var hand : Node = g.get_hand_zone(true)
	for card in hand.get_children():
		_set_card_rounded(card, true)
	var all = g.get_node_or_null("AllCards")
	if all == null:
		return
	for zone in all.get_children():
		if zone == hand:
			continue
		for card in zone.get_children():
			if card is CardBase:
				_set_card_rounded(card, true)
				_set_s4_corner_icon(card, 0.0) # (only while in your hand)

const S4_CORNER_ICON_SIZE := 32.0

# A Season 4 normal in your hand: its gauge symbol (as in the gauge strip) in its top-left corner.
# `size` (card pixels) 0 takes it away.
func _set_s4_corner_icon(card, size : float) -> void:
	if card == null or not is_instance_valid(card) or card.card_features == null:
		return
	var ic : TextureRect = card.card_features.get_node_or_null("S4NormalIcon")
	var want : bool = size > 0.0 and int(str(game.player_deck.get("season", 0))) == 4 and card.card_id >= 0
	if want:
		var lc = game.game_wrapper.get_card_database().get_card(card.card_id)
		want = lc != null and str(lc.definition.get("type", "")) == "normal"
	if not want:
		if ic != null:
			ic.visible = false
			ic.set_meta("off", true)
		return
	if ic == null:
		ic = TextureRect.new()
		ic.name = "S4NormalIcon"
		ic.mouse_filter = Control.MOUSE_FILTER_IGNORE
		ic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		ic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		card.card_features.add_child(ic)
	if ic.texture == null:
		ic.texture = _moon_icon(card)
	# (card-local pixels, the card's centre at 0,0: just inside its top-left corner)
	ic.position = Vector2(-CARD_W / 2.0 + 5.0, -CARD_H / 2.0 + 5.0)
	ic.size = Vector2(size, size)
	ic.set_meta("off", false)
	ic.visible = ic.texture != null and card.is_front_showing()

# (each frame: the corner symbol shows once the card has turned face up)
func _update_s4_corner_icons() -> void:
	for card in game.get_hand_zone(true).get_children():
		if card is CardBase and card.card_features != null:
			var ic = card.card_features.get_node_or_null("S4NormalIcon")
			if ic != null and ic.texture != null:
				var hidden_by_meta : bool = ic.get_meta("off", false)
				ic.visible = not hidden_by_meta and card.is_front_showing()

const FAN_STEP_DEG := 2.5 # (fan: turn between neighbouring cards)
const FAN_MAX_DEG := 10.0 # (fan: turn of the outermost cards)
const FAN_ROUND := 2.0 # (fan: how much more the arc dips than the cards' turn needs; see layout_hand)
# (fan: extra dip for the cards right of the middle, so that side curves like the left one:
# 0 = none, 1 = their visible corners mirror the left side's exactly, which sits that side lower)
const FAN_RIGHT_DIP := 0.0
# (fan: the whole hand moves down until every card's top edge is at least this far below the top
# of the pink "a pick is waiting" glow around the hand area: its border and its inner shadow)
const FAN_TOP_CLEAR := 14.0

func layout_hand() -> void:
	if _my_hand_card_waiting():
		_hand_layout_deferred = true # (see _update_deferred_hand_layout)
		return
	var g = game
	var zone : Node2D = g.get_hand_zone(true)
	_update_rounded_hand_cards()
	var count := zone.get_child_count()
	if count == 0:
		g.update_card_counts()
		return
	g.update_eyes_on_hand_icons()
	if count > 1 and toggle_sort_player_hand:
		g.sort_player_hand(zone)
	var card_w := CARD_W * hand_scale
	var card_h := CARD_H * hand_scale
	var margin := 10.0
	var fan_deg := 0.0
	if toggle_fan_player_hand and count > 1:
		fan_deg = minf(FAN_STEP_DEG * (count - 1) / 2.0, FAN_MAX_DEG)
	# (fan: a turned card's top outer corner reaches further out than an unturned card's side, so
	# the outermost cards are brought in by that much to stay on screen)
	var a_out := deg_to_rad(fan_deg)
	margin += maxf(0.0, card_h / 2.0 * sin(a_out) + card_w / 2.0 * cos(a_out) - card_w / 2.0)
	var step := card_w
	if count > 1:
		step = clampf((W - 2.0 * margin - card_w) / (count - 1), 34.0, card_w * 0.55)
	var total := card_w + step * (count - 1)
	var x0 := (W - total) / 2.0 + card_w / 2.0
	# Season 4 normals print their gauge symbol in the top-right corner, which the next card
	# covers: a copy of it sits in the top-left corner, in the part of the card still showing.
	# (always 32 card pixels, however many cards are in hand: it stays above the card's Range gem,
	# which starts about 42 card pixels down)
	var corner_icon : float = S4_CORNER_ICON_SIZE
	# Fan (Phone Toggles): each card turns a little more away from the middle of the hand (up to
	# FAN_MAX_DEG at the ends), and the card centres sit on an arc symmetric about the middle card,
	# so both halves of the hand sit at the same height. In an overlapped hand only each card's left
	# part shows, and a card's turn alone moves its visible top-left corner (down on the left, up on
	# the right); FAN_ROUND makes the arc dip more than the turn needs (1 = an arc that just matches
	# the turn), so the left side's corners still trace a curve rather than a straight line. The
	# outermost visible corners (the first card's top-left, the last card's top-right) stay level.
	var mid := (count - 1) / 2.0
	var top := hand_y + 8.0 # (an unturned card's top edge)
	var xc := x0 + step * mid
	var centers : Array = []
	var rots : Array = []
	var highest := top
	for i in range(count):
		var t := 0.0 if mid <= 0.0 else (i - mid) / mid # -1 (leftmost) .. 1 (rightmost)
		var rot := fan_deg * t
		var a := deg_to_rad(rot)
		var dx := x0 + step * i - xc
		var center := Vector2(x0 + step * i, top + card_h / 2.0 + FAN_ROUND * absf(dx) * tan(absf(a) / 2.0))
		if a > 0.0:
			# Right of the middle the turn lifts each card's visible top-left corner (on the left
			# it lowers it), which flattens that side: those cards dip a little more, part of the
			# way to mirroring the left side's curve.
			center.y += FAN_RIGHT_DIP * card_w * sin(a)
		centers.append(center)
		rots.append(rot)
		# Its highest visible point: the top-left corner, or (cards turned left) the top edge where
		# the next card starts covering it (the whole card, for the last one).
		var corner : Vector2 = center - Vector2(card_w / 2.0, card_h / 2.0).rotated(a)
		var shown_w := card_w if i == count - 1 else minf(step, card_w)
		highest = minf(highest, minf(corner.y, corner.y + shown_w * sin(a)))
	var shift := 0.0
	if fan_deg > 0.0:
		# The whole hand moves down so no card's top edge is under the pink pick glow.
		shift = (top - highest) + FAN_TOP_CLEAR
	for i in range(count):
		var card : CardBase = zone.get_child(i)
		var rot : float = rots[i]
		var center : Vector2 = centers[i] + Vector2(0.0, shift)
		_set_s4_corner_icon(card, corner_icon)
		card.default_scale = Vector2(hand_scale, hand_scale)
		# (a card still being drawn keeps its flight, and its flip, going: it only gets a new place
		# to land, see CardBase.position_card_in_hand)
		if count > 1 and card.state != CardBase.CardState.CardState_Focusing \
				and card.state != CardBase.CardState.CardState_DrawingToHand:
			card.change_state(CardBase.CardState.CardState_InHand)
		card.set_resting_position(center, rot)
	g.update_card_counts()

# Called from Game.on_card_clicked. Returns true when the tap was only a
# focus/preview change and must not toggle selection.
func intercept_card_click(card) -> bool:
	var g = game
	if _selecting:
		return false
	if _prepay_tap(card):
		return true
	if GlobalSettings.phone_controls_active():
		# Phone controls: a short tap on a hand card selects it (no focus); while a
		# card is focused, a short tap puts it back.
		if focused_card != null and is_instance_valid(focused_card):
			if focused_card == card and card.get_parent() == g.get_hand_zone(true) \
					and _can_toggle_selection(card):
				_on_select_pressed()
			else:
				clear_focus()
			return true
		if card.get_parent() == g.get_hand_zone(true):
			return false
	if card.get_parent() != g.get_hand_zone(true):
		# A card underneath the enlarged preview (e.g. a strike card): the tap was
		# meant for the preview, so minimize it.
		if focused_card != null and is_instance_valid(focused_card):
			clear_focus()
			return true
		return false
	if focused_card == card:
		if _selecting:
			return false # the Select / Deselect button toggles selection
		# Tapping the enlarged card itself selects / deselects it (when it can be) and
		# minimizes it, as with phone controls.
		if _can_toggle_selection(card):
			_on_select_pressed()
		clear_focus()
		return true
	var s : int = card.state
	if s != CardBase.CardState.CardState_InHand and s != CardBase.CardState.CardState_Unfocusing:
		return true
	if focused_card != null and is_instance_valid(focused_card):
		focused_card.unfocus()
	focused_card = card
	card.focus()
	_set_preview_visible(true)
	_refresh_select_button()
	return true

var _preview_press_token : int = 0
var _preview_long_fired : bool = false

func _on_preview_tap() -> void:
	if _preview_long_fired:
		_preview_long_fired = false
		return
	# A short tap on the enlarged hand card toggles its selection (with or without phone
	# controls, so focusing works the same way in both).
	if focused_card != null \
			and is_instance_valid(focused_card) \
			and focused_card.get_parent() == game.get_hand_zone(true) \
			and _can_toggle_selection(focused_card):
		# A tap ON the card selects / deselects it and unfocuses it in one go; a tap
		# anywhere else just unfocuses.
		var csize := Vector2(CARD_W, CARD_H) * CardBase.phone_focus_scale.x
		var on_card := Rect2(CardBase.phone_focus_center - csize / 2.0, csize).has_point(backdrop.get_local_mouse_position())
		if on_card:
			_on_select_pressed()
	clear_focus()

# True when tapping this card would select / deselect it right now (a card that
# is not relevant to the current action cannot be selected, so a tap unfocuses it).
func _can_toggle_selection(card) -> bool:
	var g = game
	if card == null or not is_instance_valid(card) or g.observer_mode:
		return false
	if g.ui_state != g.UIState.UIState_SelectCards and g.ui_state != g.UIState.UIState_PickTurnAction:
		return false
	return card.selected or g.can_select_card(card)

func _on_popout_preview_tap() -> void:
	if _popout_long_fired:
		_popout_long_fired = false
		return
	if GlobalSettings.phone_controls_active():
		var board_card = game.find_card_on_board(popout_preview_id)
		var gauge_locked : bool = game.ui_state != game.UIState.UIState_SelectCards \
				and game.game_wrapper.is_card_in_gauge(Enums.PlayerId.PlayerId_Player, popout_preview_id)
		# A focused gauge card works like a focused hand card while gauge can be picked: a tap
		# on the card toggles its selection and closes the view; a tap elsewhere just closes it.
		if _preview_from_gauge and game.ui_state == game.UIState.UIState_SelectCards \
				and _can_toggle_selection(board_card):
			var gsc : float = CardBase.phone_focus_scale.x
			var gsize := Vector2(CARD_W, CARD_H) * gsc
			var on_gcard := Rect2(CardBase.phone_focus_center - gsize / 2.0, gsize).has_point(game.get_global_mouse_position())
			close_popout_preview()
			if on_gcard:
				game.on_card_clicked(board_card)
			return
		# Otherwise a preview opened from a gauge box is just a look at the card: a tap closes it
		# (select / unselect with a tap on the box itself).
		# A hand card's focused view: a tap ON the card selects it and closes the view in one
		# go; a tap anywhere else (or a long press) just closes it.
		if _popout_can_select and not gauge_locked and not _preview_keep and _can_toggle_selection(board_card):
			var sc : float = CardBase.phone_focus_scale.x
			var csize := Vector2(CARD_W, CARD_H) * sc
			var on_card := Rect2(CardBase.phone_focus_center - csize / 2.0, csize).has_point(game.get_global_mouse_position())
			if on_card:
				_on_popout_select_pressed()
			close_popout_preview()
			return
	close_popout_preview()

func _on_popout_preview_down() -> void:
	_popout_long_fired = false
	_popout_press_token += 1
	var token := _popout_press_token
	get_tree().create_timer(CardBase.PhoneLongPressTime).timeout.connect(func():
		if token == _popout_press_token and is_instance_valid(_popout_close_btn) \
				and _popout_close_btn.button_pressed:
			_popout_long_fired = true
			close_popout_preview())

# --------------------------------------------------------------------------
# Phone controls phase 3: tap / long-press shortcuts
# --------------------------------------------------------------------------
# A pulsing outline around your gauge while gauge cards may be spent on the
# current action (a reminder that gauge can be selected).
var _gauge_hl : Panel = null
var _gauge_hl_timer : float = 0.0
var _gauge_hl_on : bool = false

func _update_gauge_highlight(delta : float) -> void:
	if _gauge_hl == null or not is_instance_valid(_gauge_hl):
		_gauge_hl = Panel.new()
		_gauge_hl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_gauge_hl.add_theme_stylebox_override("panel", _style(Color(1, 0.9, 0.2, 0.10), Color(1, 0.9, 0.2), 5, 6))
		_gauge_hl.z_index = 6
		_gauge_hl.visible = false
		backdrop.add_child(_gauge_hl)
	_gauge_hl_timer -= delta
	if _gauge_hl_timer <= 0.0:
		_gauge_hl_timer = 0.15
		_gauge_hl_od = _overdrive_selectable()
		_gauge_hl_on = _gauge_selectable() or _gauge_hl_od
	if _gauge_hl_od and _od_rect.size != Vector2.ZERO:
		# (choosing an Overdrive card: just the Overdrive's boxes are highlighted)
		_gauge_hl.position = _od_rect.position - Vector2(5, 5)
		_gauge_hl.size = _od_rect.size + Vector2(10, 10)
	else:
		_gauge_hl.position = Vector2(2, gauge_y + 1)
		_gauge_hl.size = Vector2(W / 2.0 - 4.0, gauge_h - 2.0)
	_gauge_hl.visible = _gauge_hl_on
	if _gauge_hl_on:
		_gauge_hl.modulate.a = 0.75 + 0.25 * sin(Time.get_ticks_msec() / 220.0)

var _gauge_hl_od := false

# Choosing card(s) from your Overdrive (Season 5's start of turn Overdrive effect...): its boxes
# in the gauge strip are picked from, instead of the Overdrive window.
func _overdrive_selectable() -> bool:
	var g = game
	if not OVERDRIVE_IN_GAUGE or g.observer_mode or g.ui_state != g.UIState.UIState_SelectCards:
		return false
	for entry in _od_slots:
		var c = entry[1]
		if is_instance_valid(c) and g.can_select_card(c):
			return true
	return false

# The game choosing from your Overdrive: no window (the gauge strip's Overdrive boxes are tapped).
func overdrive_pick_in_gauge() -> bool:
	return OVERDRIVE_IN_GAUGE and GlobalSettings.phone_controls_active()

func _gauge_selectable() -> bool:
	var g = game
	if g.observer_mode or g.ui_state != g.UIState.UIState_SelectCards:
		return false
	# (picking the strike card: the gauge pays for the strike's Critical / Infusion / UA)
	var gx := _strike_extra()
	if not gx.is_empty():
		return not bool(gx.get("prepaid", false))
	var zone = g.get_node_or_null("AllCards/PlayerGauge")
	if zone == null:
		return false
	for c in zone.get_children():
		if c is CardBase and g.can_select_card(c):
			return true
	return false

var _manual_gauge_open : bool = false

# True when the game wants to open the gauge popup on its own (phone controls
# never do that; tapping the gauge strip itself still opens it).
func suppress_gauge_popout() -> bool:
	return GlobalSettings.phone_controls_active() and not _manual_gauge_open

# ---- Phase 4: gauge boxes, move taps, help popup -------------------------------
var arena_sq_btns : Array = []
var help_btn : Button = null
var help_root : Node2D = null
var _move_hl : Panel = null

var _gauge_slots : Array = []
var _od_slots : Array = [] # (your Overdrive boxes, [box, card])
var _od_rect := Rect2() # (where your Overdrive boxes are, in the gauge strip)

# Selected gauge cards get a bright outline in their box, like selected hand cards.
func _update_gauge_selection_outline() -> void:
	for entry in _gauge_slots + _od_slots:
		var slot : Panel = entry[0]
		var card = entry[1]
		if not is_instance_valid(slot):
			continue
		var sel : bool = is_instance_valid(card) and (card.selected or card in _prepay)
		if sel == bool(slot.get_meta("gsel", false)):
			continue
		slot.set_meta("gsel", sel)
		# A border drawn above the gauge bar's glow, so selected boxes stand out from it.
		if slot.has_meta("gsel_ov"):
			var ov = slot.get_meta("gsel_ov")
			if is_instance_valid(ov):
				ov.queue_free()
			slot.remove_meta("gsel_ov")
		if sel:
			var ovp := Panel.new()
			ovp.mouse_filter = Control.MOUSE_FILTER_IGNORE
			ovp.z_as_relative = false
			ovp.z_index = 30
			ovp.add_theme_stylebox_override("panel", _style(Color(1.0, 0.2, 0.8, 0.18), Color(1.0, 0.2, 0.8), 6, 5))
			ovp.position = Vector2(-2, -2)
			ovp.size = slot.size + Vector2(4, 4)
			slot.add_child(ovp)
			slot.set_meta("gsel_ov", ovp)
		if sel:
			slot.add_theme_stylebox_override("panel", _style(Color(1.0, 0.75, 0.95), Color(1.0, 0.2, 0.8), 5, 4))
		else:
			slot.add_theme_stylebox_override("panel", _style(Color(0.55, 0.85, 1.0), Color(0.85, 0.95, 1.0), 2, 4))

func _nearest_gauge_card(pos : Vector2):
	var best = null
	var best_d := INF
	for entry in _gauge_slots:
		var slot : Panel = entry[0]
		if not is_instance_valid(slot) or not is_instance_valid(entry[1]):
			continue
		var r : Rect2 = slot.get_global_rect()
		var d : float = absf(r.get_center().x - pos.x)
		# (only a box right next to the tap: the very edge, or a gap between boxes)
		if d < best_d and d <= r.size.x:
			best_d = d
			best = entry[1]
	return best

func _gauge_slot_tap(card) -> void:
	if not is_instance_valid(card):
		return
	if _prepay_tap(card):
		return
	# Gauge boxes only select while the gauge is glowing (a gauge-spending prompt is up);
	# selected ones can always be tapped again to unselect, even once the requirement is met.
	if game.ui_state == game.UIState.UIState_SelectCards and _can_toggle_selection(card):
		game.on_card_clicked(card)
	else:
		# Not selecting gauge right now: focus that card (an empty part of the strip still
		# opens the gauge window).
		_gauge_slot_hold(card)

func _gauge_slot_hold(card) -> void:
	if is_instance_valid(card):
		if show_popout_preview(card.card_id):
			_preview_keep = true
			_preview_from_gauge = true
			if card.selected:
				# Focused while selected: the same bright pink border as a selected gauge box.
				var sc : float = CardBase.phone_focus_scale.x
				var csize := Vector2(CARD_W, CARD_H) * sc
				var ring := Panel.new()
				ring.mouse_filter = Control.MOUSE_FILTER_IGNORE
				ring.add_theme_stylebox_override("panel", _style(Color(1.0, 0.2, 0.8, 0.12), Color(1.0, 0.2, 0.8), 6, 8))
				ring.position = CardBase.phone_focus_center - csize / 2.0 - Vector2(6, 6)
				ring.size = csize + Vector2(12, 12)
				popout_preview_root.add_child(ring)

# A tap on a character's icon while a list of move options is up: picks the option that
# leaves that character where it is (blocked push / pull / advance / retreat).
func _choice_tap_on_character(pid : int) -> bool:
	# Pulling any number of spaces (Cammy's Spiral Arrow): the opponent's own space pulls 0.
	if _pull_any_pick() and pid == Enums.PlayerId.PlayerId_Opponent:
		game._on_arena_location_pressed(int(game.game_wrapper.get_player_location(pid)))
		return true
	var mcm := _move_choice_map()
	if mcm.is_empty():
		return false
	var loc : int = game.game_wrapper.get_player_location(pid)
	if loc in mcm["dest"]:
		game.action_menu._on_choice_pressed(mcm["dest"][loc])
	return true

# "Pull the opponent any number of spaces" (Spiral Arrow): a space to tap, the opponent's own
# space meaning 0 (the game's Pass).
func _pull_any_pick() -> bool:
	var g = game
	if g.observer_mode or g.ui_state != g.UIState.UIState_SelectArenaLocation \
			or g.ui_sub_state != g.UISubState.UISubState_SelectArena_EffectChoice:
		return false
	var di = g.game_wrapper.get_decision_info()
	return di != null and str(di.effect_type) == StrikeEffects.PullToSpaceAndGainPower \
			and di.limitation is Array and 0 in di.limitation

# Tap on an arena space that holds neither character: choose Move to that space.
func _square_tap(loc : int) -> void:
	var g = game
	# An option list of moves (Grasp...): the tapped landing space picks its option.
	var mcm := _move_choice_map()
	if not mcm.is_empty():
		if loc in mcm["dest"]:
			g.action_menu._on_choice_pressed(mcm["dest"][loc])
		return
	# A move choice from an effect (boost, strike card like grasp...): tap a highlighted space.
	if g.ui_state == g.UIState.UIState_SelectArenaLocation and not g.observer_mode:
		if loc in g.arena_locations_clickable:
			g._on_arena_location_pressed(loc)
		return
	if g.observer_mode or g.ui_state != g.UIState.UIState_PickTurnAction:
		return
	if not _menu_action("Move"):
		return
	for _i in range(20):
		await get_tree().process_frame
		if g.ui_state == g.UIState.UIState_SelectArenaLocation:
			break
	if g.ui_state == g.UIState.UIState_SelectArenaLocation and loc in g.arena_locations_clickable:
		g._on_arena_location_pressed(loc)

# The side whose puppet (a puppet character's buddy: Shield Knight, Eddie, Mantenbo...) stands
# alone in this space, with neither character in it; -1 if there is none.
func _lone_puppet_side(loc : int) -> int:
	var g = game
	if g.game_wrapper.current_game == null:
		return -1
	for pid in [Enums.PlayerId.PlayerId_Player, Enums.PlayerId.PlayerId_Opponent]:
		var cl : int = g.game_wrapper.get_player_location(pid)
		var wd : int = g.game_wrapper.get_player_extra_width(pid)
		if cl > 0 and loc >= cl - wd and loc <= cl + wd:
			return -1
	for key in aux_markers:
		var en : Dictionary = aux_markers[key]
		var ch = en["ch"]
		if not is_instance_valid(ch) or not ch.visible or int(en["loc"]) != loc or _is_lightning_rod(ch):
			continue
		var sd := 0 if en["mine"] else 1
		if _is_puppet_character(sd):
			return sd
	return -1

# Spaces that can be picked right now (move / placement choices) pulse with a green outline.
var _choice_hls : Array = []

func _update_choice_highlights() -> void:
	var g = game
	if _choice_hls.is_empty():
		for i in range(9):
			var p := Panel.new()
			p.mouse_filter = Control.MOUSE_FILTER_IGNORE
			p.add_theme_stylebox_override("panel", _style(Color(0.2, 1.0, 0.5, 0.22), Color(0.2, 1.0, 0.5), 5, 4))
			p.z_index = 5
			p.visible = false
			backdrop.add_child(p)
			_choice_hls.append(p)
	var on : bool = g.ui_state == g.UIState.UIState_SelectArenaLocation and not g.observer_mode
	var pulse := 0.75 + 0.25 * sin(Time.get_ticks_msec() / 200.0)
	var mcm := _move_choice_map()
	# Tinted in the color of the character being moved (green when it isn't a move, or both).
	var tint := _choice_tint(on, mcm)
	if tint != _choice_hl_tint:
		_choice_hl_tint = tint
		for hp in _choice_hls:
			hp.add_theme_stylebox_override("panel", _style(Color(tint, 0.22), tint, 5, 4))
	for i in range(9):
		var p : Panel = _choice_hls[i]
		var show_it : bool = (on and (i + 1) in g.arena_locations_clickable) or (not mcm.is_empty() and (i + 1) in mcm["dest"])
		if on and not show_it and _pull_any_pick() and i + 1 == int(g.game_wrapper.get_player_location(Enums.PlayerId.PlayerId_Opponent)):
			show_it = true # (pull 0)
		p.visible = show_it
		if show_it:
			p.position = _sq_pos(i + 1)
			p.size = Vector2(sq, sq)
			p.modulate.a = pulse

var _choice_hl_tint : Color = Color(0.2, 1.0, 0.5)

# The colors of the two sides: you are red when you went first, blue otherwise.
func _side_color(is_player : bool) -> Color:
	var red := is_player == _player_first
	return Color(1.0, 0.3, 0.25) if red else Color(0.35, 0.55, 1.0)

func _choice_tint(arena_on : bool, mcm : Dictionary) -> Color:
	var green := Color(0.2, 1.0, 0.5)
	var g = game
	if not mcm.is_empty():
		if bool(mcm["moves_opponent"]):
			return _side_color(false)
		# Your own moves, unless some options move the opponent instead (then: green).
		var di = g.game_wrapper.get_decision_info()
		if di != null:
			for e in di.choice:
				if e is Dictionary and str(e.get("effect_type", "")) in ["push", "pull"]:
					return green
		return _side_color(true)
	if not arena_on:
		return green
	if g.ui_sub_state == g.UISubState.UISubState_SelectCards_MoveActionGenerateForce:
		return _side_color(true) # your Move action
	var di2 = g.game_wrapper.get_decision_info()
	var et := str(di2.effect_type) if di2 != null else ""
	if et in [StrikeEffects.PushOrPullToSpace, StrikeEffects.PullToSpaceAndGainPower]:
		return _side_color(false)
	if et == StrikeEffects.MoveToSpace:
		return _side_color(true)
	return green

# Outline on the space chosen for a move while its force is being paid.
func _update_move_highlight() -> void:
	var g = game
	if _move_hl == null or not is_instance_valid(_move_hl):
		_move_hl = Panel.new()
		_move_hl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_move_hl.add_theme_stylebox_override("panel", _style(Color(1, 0.9, 0.2, 0.25), Color(1, 0.9, 0.2), 5, 4))
		_move_hl.z_index = 5
		_move_hl.visible = false
		backdrop.add_child(_move_hl)
	var loc : int = int(g.selected_arena_location)
	var on : bool = g.ui_sub_state == g.UISubState.UISubState_SelectCards_MoveActionGenerateForce and loc >= 1 and loc <= 9
	_move_hl.visible = on
	if on:
		_move_hl.position = _sq_pos(loc)
		_move_hl.size = Vector2(sq, sq)

func _place_phone_extras() -> void:
	if arena_sq_btns.is_empty():
		return
	for i in range(9):
		var b : Button = arena_sq_btns[i]
		b.position = _sq_pos(i + 1)
		b.size = Vector2(sq, sq)
	var slot := _bottom_slot_size()
	var discard_pos := Vector2(W - 8 - slot.x, bottom_y + (bottom_h - slot.y) / 2.0)
	var hs := 48.0
	help_btn.size = Vector2(hs, hs)
	help_btn.position = Vector2(discard_pos.x + slot.x - hs, discard_pos.y - hs - 4.0)
	# The season mechanic buttons line up to the left of the "?" (whichever are shown).
	var next_x : float = help_btn.position.x
	for pair in [[crit_help_btn, _season_in_match(3)], [cancel_help_btn, _season_in_match(7)]]:
		var mb : Button = pair[0]
		if mb == null or not is_instance_valid(mb):
			continue
		mb.visible = pair[1]
		if not mb.visible:
			continue
		next_x -= hs + 8.0
		mb.size = Vector2(hs, hs)
		mb.position = Vector2(next_x, help_btn.position.y)
		var sym = mb.get_node_or_null("Symbol")
		if sym != null:
			sym.position = Vector2(2, 2)
			sym.size = Vector2(hs - 4.0, hs - 4.0)

# While a hand card grows out of the hand or shrinks back (the whole hand is then drawn over
# everything, see CardBase._raise_hand_for_anim), the "?" and season mechanic buttons beside it
# stay on top of the hand cards.
var _help_btns_raised := false

func _update_help_btn_z() -> void:
	var zone = game.get_hand_zone(true)
	var raised : bool = zone != null and not zone.z_as_relative and zone.z_index == CardBase.PHONE_HAND_RAISE_Z
	if raised == _help_btns_raised:
		return
	_help_btns_raised = raised
	for b in [help_btn, crit_help_btn, cancel_help_btn]:
		if b == null or not is_instance_valid(b):
			continue
		b.z_as_relative = not raised
		b.z_index = CardBase.PHONE_HAND_RAISE_Z + 1 if raised else 12

const HELP_LINES := [
	"[b]Prepare[/b]: tap your hand icon (next to your deck)",
	"[b]Deck[/b]: long press for your deck reference; tap to pick a Wild Swing (on your turn, it starts a strike), then O to confirm",
	"[b]Change Cards[/b]: tap your discard pile",
	"[b]Move[/b]: tap an empty arena space",
	"[b]Exceed[/b]: tap your icon on the arena",
	"[b]Manual Reshuffle[/b]: long press your hand icon",
	"[b]Boost[/b]: tap your red area",
	"[b]Strike[/b]: tap the opponent's blue area",
	"[b]Character action[/b]: tap the ability box",
	"[b]Your character cards[/b]: long press your icon on the arena",
	"[b]Opponent's character cards[/b]: tap or long press their icon on the arena",
	"[b]Deck reference[/b]: long press your deck",
	"[b]Discard pile[/b]: long press your discard pile (or tap it when you can't take an action)",
	"[b]Opponent's discard[/b]: tap or long press to see the whole pile",
	"[b]Cards[/b]: tap to select, long press to focus; when focused, tap to select, long press to unfocus",
	"[b]Gauge[/b]: when outlined, tap a gauge box to spend it, long press to focus it",
	"[b]Opponent's gauge[/b]: long press a gauge box to focus it",
	"[b]Confirm / cancel[/b]: the green O / red X box at the bottom",
]

func show_help() -> void:
	if help_root != null and is_instance_valid(help_root):
		close_help()
		return
	help_root = Node2D.new()
	help_root.z_index = 90
	game.add_child(help_root)
	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.7)
	dim.mouse_filter = Control.MOUSE_FILTER_IGNORE
	dim.size = Vector2(W, H)
	help_root.add_child(dim)
	var close_btn := _flat_button(help_root, close_help)
	close_btn.size = Vector2(W, H)
	var panel := PanelContainer.new()
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var sb := _style(Color(0.08, 0.09, 0.14, 0.98), Color(1, 1, 1, 0.6), 2, 14)
	sb.content_margin_left = 20
	sb.content_margin_right = 20
	sb.content_margin_top = 16
	sb.content_margin_bottom = 16
	panel.add_theme_stylebox_override("panel", sb)
	var rt := RichTextLabel.new()
	rt.mouse_filter = Control.MOUSE_FILTER_IGNORE
	rt.bbcode_enabled = true
	rt.fit_content = true
	rt.scroll_active = false
	rt.custom_minimum_size = Vector2(W - 80.0, 0)
	for k in ["normal_font_size", "bold_font_size"]:
		rt.add_theme_font_size_override(k, 24)
	var text := "[b]Phone controls[/b] (tap anywhere to close)\n\n"
	for line in HELP_LINES:
		text += "•  " + line + "\n"
	rt.text = text
	panel.add_child(rt)
	help_root.add_child(panel)
	panel.position = Vector2(20, top_h + 20)

# ---- Season 3: the Critical mechanic ------------------------------------------------------------
var crit_help_btn : Button = null
var cancel_help_btn : Button = null
var crit_help_root : Node2D = null

func _deck_season(deck) -> int:
	if not (deck is Dictionary):
		return 0
	return int(float(str(deck.get("season", 0))))

func _season3_in_match() -> bool:
	return _season_in_match(3)

func _season_in_match(season : int) -> bool:
	return _deck_season(game.player_deck) == season or _deck_season(game.opponent_deck) == season

# A marble window in the middle of the screen explaining Critical; a tap anywhere closes it.
func show_crit_help() -> void:
	_show_mechanic_help("res://scenes/game/critical_symbol.gd", "Street Fighter season mechanic: Critical",
			"You may pay 1 Gauge when you set your attack to activate all Critical triggers during that Strike")

# Season 7 (Guilty Gear): the Cancel mechanic, the same way.
func show_cancel_help() -> void:
	_show_mechanic_help("res://scenes/game/cancel_symbol.gd", "Guilty Gear season mechanic: Cancel",
			"You may pay 1 Gauge after resolving a Cancelable Boost to take another action")

# A season mechanic's marble window: its symbol at the top, the title under it, then the text.
func _show_mechanic_help(symbol_path : String, title_text : String, body_text : String) -> void:
	if crit_help_root != null and is_instance_valid(crit_help_root):
		close_crit_help()
		return
	crit_help_root = Node2D.new()
	crit_help_root.z_index = 90
	game.add_child(crit_help_root)
	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.6)
	dim.mouse_filter = Control.MOUSE_FILTER_IGNORE
	dim.size = Vector2(W, H)
	crit_help_root.add_child(dim)
	var close_btn := _flat_button(crit_help_root, close_crit_help)
	close_btn.size = Vector2(W, H)
	var panel := PanelContainer.new()
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var sb := _marble_style("panel").duplicate() as StyleBoxTexture
	sb.content_margin_left = 30
	sb.content_margin_right = 30
	sb.content_margin_top = 24
	sb.content_margin_bottom = 26
	panel.add_theme_stylebox_override("panel", sb)
	var vb := VBoxContainer.new()
	vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vb.add_theme_constant_override("separation", 14)
	panel.add_child(vb)
	var sym = load(symbol_path).new()
	sym.custom_minimum_size = Vector2(56, 56)
	sym.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	vb.add_child(sym)
	var title := Label.new()
	title.text = title_text
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	title.custom_minimum_size = Vector2(W - 140.0, 0)
	title.mouse_filter = Control.MOUSE_FILTER_IGNORE
	title.add_theme_font_size_override("font_size", 30)
	title.add_theme_color_override("font_color", Color(1.0, 0.9, 0.62))
	title.add_theme_color_override("font_outline_color", Color(0, 0, 0))
	title.add_theme_constant_override("outline_size", 6)
	vb.add_child(title)
	var body := Label.new()
	body.text = body_text
	body.mouse_filter = Control.MOUSE_FILTER_IGNORE
	body.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	body.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	body.custom_minimum_size = Vector2(W - 140.0, 0)
	body.add_theme_font_size_override("font_size", 25)
	body.add_theme_color_override("font_color", Color(1, 1, 1))
	body.add_theme_color_override("font_outline_color", Color(0, 0, 0))
	body.add_theme_constant_override("outline_size", 5)
	vb.add_child(body)
	crit_help_root.add_child(panel)
	panel.reset_size()
	panel.position = (Vector2(W, H) - panel.size) / 2.0
	# (grows in from the middle)
	panel.pivot_offset = panel.size / 2.0
	panel.scale = Vector2(0.85, 0.85)
	panel.modulate.a = 0.0
	var tw := panel.create_tween().set_parallel(true)
	tw.tween_property(panel, "scale", Vector2.ONE, 0.18).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	tw.tween_property(panel, "modulate:a", 1.0, 0.15)

func close_crit_help() -> void:
	if crit_help_root != null and is_instance_valid(crit_help_root):
		crit_help_root.queue_free()
	crit_help_root = null

func close_help() -> void:
	if help_root != null and is_instance_valid(help_root):
		help_root.queue_free()
	help_root = null

var arena_btn_p : Button = null
var arena_btn_o : Button = null
var char_review_root : Node2D = null

func _place_arena_button(btn : Button, loc : int, extra_width : int) -> void:
	if btn == null:
		return
	if loc < 1 or loc > 9:
		btn.visible = false
		return
	btn.visible = true
	var left := maxi(1, loc - extra_width)
	var right := mini(9, loc + extra_width)
	btn.position = _sq_pos(left)
	btn.size = Vector2(sq * (right - left + 1), sq)

# Wires `btn` so a short press runs `tap` and a long press runs `hold` (not both).
func _wire_tap_hold(btn : BaseButton, tap : Callable, hold : Callable) -> void:
	for c in btn.pressed.get_connections():
		btn.pressed.disconnect(c.callable)
	var st := {"token": 0, "fired": false}
	if not hold.is_null():
		# Weak reference: the button may be freed (its window closed) before the timer fires.
		var btn_ref : WeakRef = weakref(btn)
		btn.button_down.connect(func():
			st["fired"] = false
			st["token"] += 1
			var t : int = st["token"]
			get_tree().create_timer(CardBase.PhoneLongPressTime).timeout.connect(func():
				var b = btn_ref.get_ref()
				if t == st["token"] and b != null and b.button_pressed:
					st["fired"] = true
					hold.call()))
		btn.button_up.connect(func(): st["token"] += 1)
	btn.pressed.connect(func():
		if st["fired"]:
			st["fired"] = false
			return
		tap.call())

# Presses the turn-menu choice whose text starts with `prefix` (if it is enabled).
func _menu_action(prefix : String, any_state : bool = false) -> bool:
	var g = game
	if g.observer_mode:
		return false
	if not any_state and g.ui_state != g.UIState.UIState_PickTurnAction:
		return false
	var choices : Array = g.current_action_menu_choices
	for i in range(choices.size()):
		if str(choices[i].get("text", "")).begins_with(prefix):
			if choices[i].get("disabled", false):
				return false
			g.action_menu._on_choice_pressed(i)
			return true
	return false

# The index of a character action that is a strike, for characters whose strikes are meant to be
# started with it (deck flag warn_when_striking_without_character_action); -1 if none.
func _strike_action_index() -> int:
	var g = game
	if STRIKE_ACTION_AS_OPTION:
		_strike_prompt_up = false
		return -1 # (the action is a button in the strike pick instead: see _strike_action_option)
	if _strike_prompt_up and not str(g.action_menu.instructions_label.text).contains("Use your character ability"):
		_strike_prompt_up = false # (something else replaced the question)
	if _strike_prompt_up:
		return 0 # (the question is already up: the tap backs out of it)
	if not g._should_warn_about_skipping_strike_character_action():
		return -1
	var gw = g.game_wrapper
	for i in range(gw.get_player_character_action_count(Enums.PlayerId.PlayerId_Player)):
		var ca = gw.get_player_character_action(Enums.PlayerId.PlayerId_Player, i)
		if not gw.can_do_character_action(Enums.PlayerId.PlayerId_Player, i):
			continue
		# (Its effect is a strike, e.g. Giovanna's: free on her front side, 1 Gauge exceeded.)
		var eff = ca.get("effect", {})
		while eff is Dictionary and not eff.is_empty():
			if str(eff.get("effect_type", "")) == "strike":
				return i
			eff = eff.get("and", {})
	return -1

var _strike_prompt_up : bool = false

# The strike pick, with the hand card(s) already picked on the turn menu still picked. Returns true
# when it opened.
func _strike_pick_with_selected() -> bool:
	var g = game
	if g.observer_mode or g.ui_state != g.UIState.UIState_PickTurnAction or g.selected_cards.is_empty():
		return false
	if not g.game_wrapper.can_do_strike(Enums.PlayerId.PlayerId_Player):
		return false
	var picked : Array = []
	for c in g.selected_cards:
		if is_instance_valid(c) and g.game_wrapper.is_card_in_hand(Enums.PlayerId.PlayerId_Player, c.card_id):
			picked.append(c.card_id)
	if picked.is_empty() or picked.size() != g.selected_cards.size():
		return false
	g.deselect_all_cards()
	g._on_strike_button_pressed()
	if g.ui_state == g.UIState.UIState_SelectCards and g.ui_sub_state == g.UISubState.UISubState_SelectCards_StrikeCard:
		_selecting = true
		for cid in picked:
			var card = g.find_card_on_board(cid)
			if card != null and not (card in g.selected_cards):
				g.on_card_clicked(card)
		_selecting = false
	g._update_buttons()
	return true

# ---- A wild swing picked with the deck ------------------------------------------------------
# Tapping your deck while choosing a strike card picks the wild swing: the island's O lights up
# (it wild swings), X lets it go, and the mini banner reads STRIKE (WILD SWING). Picking a card
# lets it go too. On your turn, tapping the deck starts a strike this way.
var _ws_pending : bool = false
var _ws_pending_at : int = 0
const WS_PENDING_WAIT_MS := 1500 # (for the strike's card choice to come up after the deck tap)

var _ws_through_action : bool = false # (armed for a strike started with the character action: it
	# waits through the action's cost, until the card choice comes up or you're back at the turn menu)
var _ws_prompt : bool = false # (the "use your character ability?" question came from a deck tap)

func _ws_pending_live() -> bool:
	if not _ws_pending:
		return false
	var g = game
	if not g.selected_cards.is_empty() and _is_strike_pick():
		_ws_pending = false # (a card was picked instead)
		return false
	if not _is_strike_pick():
		var waiting_on_action : bool = _ws_through_action and g.ui_state != g.UIState.UIState_PickTurnAction \
				and Time.get_ticks_msec() - _ws_pending_at < 60000
		if not waiting_on_action and Time.get_ticks_msec() - _ws_pending_at > WS_PENDING_WAIT_MS:
			_ws_pending = false
			_ws_through_action = false
		return false
	_ws_through_action = false
	return true

func _arm_wild_swing(through_action : bool) -> void:
	_ws_pending = true
	_ws_pending_at = Time.get_ticks_msec()
	_ws_through_action = through_action

func _pick_wild_swing() -> void:
	var g = game
	if _ws_pending_live():
		# Tapping the deck again lets the wild swing go (still choosing a strike card).
		_ws_pending = false
		g._update_buttons()
		return
	if not g.selected_cards.is_empty():
		g.deselect_all_cards()
	_ws_pending = true
	_ws_pending_at = Time.get_ticks_msec()
	g._update_buttons()

func _start_wild_swing_strike() -> bool:
	var g = game
	if g.observer_mode or g.ui_state != g.UIState.UIState_PickTurnAction:
		return false
	# Characters whose strikes are meant to start with their character action (Giovanna): the
	# island asks first, as for the blue area (a second tap backs out of the question).
	if _strike_action_index() >= 0:
		_ask_strike_with_action(true)
		return true
	_arm_wild_swing(false)
	if _menu_action("Strike"):
		return true
	_ws_pending = false
	return false

# The island asks: strike with the character ability (O) or a plain strike (X)? Tapping the
# blue area again backs out to the turn menu. Works whether a card was picked first or not.
# `wild`: asked from a deck tap: either way, the strike's card choice comes up with the wild swing
# picked (waiting for O).
func _ask_strike_with_action(wild : bool = false) -> void:
	var g = game
	if _strike_prompt_up:
		_strike_prompt_up = false
		_ws_prompt = false
		g._update_buttons()
		return
	var action_idx := _strike_action_index()
	if action_idx < 0:
		return
	# The card(s) already picked from your hand (one, or two for an EX strike).
	var picked : Array = []
	if wild:
		g.deselect_all_cards()
	else:
		for c in g.selected_cards:
			if is_instance_valid(c) and g.game_wrapper.is_card_in_hand(Enums.PlayerId.PlayerId_Player, c.card_id):
				picked.append(c.card_id)
	_strike_prompt_up = true
	_ws_prompt = wild
	var use_it := func():
		_strike_prompt_up = false
		_ws_prompt = false
		if wild:
			_arm_wild_swing(true) # (through the action's cost, if it has one)
		_strike_with_action(action_idx, picked)
	var plain := func():
		_strike_prompt_up = false
		_ws_prompt = false
		g._update_buttons()
		if wild:
			_arm_wild_swing(false)
		if picked.is_empty():
			g._on_strike_button_pressed()
		else:
			g._on_shortcut_strike_pressed()
	var choices := [
		{"text": "Confirm", "action": use_it},
		{"text": "Cancel", "action": plain},
	]
	g.current_action_menu_choices = choices
	g.action_menu.set_choices("Use your character ability for this strike?" + (" (Tap the deck again to cancel)" if wild else ""),
			choices, false, -1, -1, false, false, false, 2)
	g.action_menu.visible = true

# Strikes with the character action: pays its cost (if any, e.g. 1 Gauge), then strikes with the
# card(s) picked beforehand, or lets you pick one now.
func _strike_with_action(action_idx : int, picked : Array, wild : bool = false) -> void:
	var g = game
	var ca = g.game_wrapper.get_player_character_action(Enums.PlayerId.PlayerId_Player, action_idx)
	var free : bool = int(ca.get("force_cost", 0)) == 0 and int(ca.get("gauge_cost", 0)) == 0
	if free and not picked.is_empty() and "shortcut_effect_type" in ca:
		g._update_buttons()
		g._on_shortcut_character_action_pressed(action_idx) # strikes with the picked card(s)
		return
	g.deselect_all_cards()
	g._update_buttons()
	g._on_character_action_pressed(action_idx)
	if picked.is_empty() and not wild:
		return
	# Once the cost is paid and the game asks for the strike card, use the picked one(s).
	var waited := 0.0
	while waited < 60.0:
		await get_tree().create_timer(_pt(0.1)).timeout
		waited += 0.1
		if g.ui_state == g.UIState.UIState_PickTurnAction:
			return # backed out
		if g.ui_state == g.UIState.UIState_SelectCards \
				and g.ui_sub_state == g.UISubState.UISubState_SelectCards_StrikeCard:
			break
	if g.ui_sub_state != g.UISubState.UISubState_SelectCards_StrikeCard:
		return
	if wild:
		_ws_pending = false
		_menu_action("Wild Swing", true)
		return
	_selecting = true
	for cid in picked:
		var card = g.find_card_on_board(cid)
		if card != null and not (card in g.selected_cards):
			g.on_card_clicked(card)
	_selecting = false
	if g.can_press_ok():
		g._on_instructions_ok_button_pressed(0)

func _character_action() -> void:
	var g = game
	var n : int = g.game_wrapper.get_player_character_action_count(Enums.PlayerId.PlayerId_Player)
	for i in range(n):
		var ca = g.game_wrapper.get_player_character_action(Enums.PlayerId.PlayerId_Player, i)
		if _menu_action(str(ca.get("action_name", "Character Action"))):
			return

func _wire_phone_controls() -> void:
	var g = game
	var T = g.CardPopoutType
	# Your deck: a wild swing while choosing a strike card; otherwise your revealed cards while
	# your top card is known, else your deck reference. A long press: always the deck reference.
	var open_my_ref := func(): _toggle_popout(T.CardPopoutType_ReferencePlayer, g._on_player_reference_button_pressed)
	_wire_tap_hold(panels["deck_btn_p"], func():
		# Choosing from the top cards of your deck (Morathi's Exceed...): they show in the revealed
		# cards window.
		if _topdeck_picking():
			_toggle_popout(T.CardPopoutType_ChoiceZone, g._on_choice_popout_show_button_pressed)
			return
		# Choosing a strike card: the wild swing is picked (any picked cards let go) and waits for
		# the island's O, like a picked card does.
		if _is_strike_pick():
			_pick_wild_swing()
			return
		# Your turn: starts a strike with the wild swing picked (as tapping the blue area, then the
		# deck, would).
		if _start_wild_swing_strike():
			return
		if _menu_action("Wild Swing", true):
			return
		if _reveal_info(0)["deck"] != "" or not _reveal_info(0)["known"].is_empty():
			_toggle_revealed_box(0)
		else:
			open_my_ref.call(), open_my_ref)
	# Your hand icon: Prepare; a long press: Manual Reshuffle.
	_wire_tap_hold(panels["hand_btn_p"], func(): _menu_action("Prepare"), func(): _menu_action("Manual Reshuffle"))
	_wire_tap_hold(panels["ability_btn"], _character_action, Callable())
	# (two copies of a transform card selected first: the menu offers "EX Transform" instead)
	_wire_tap_hold(panels["stage_btn_p"], func():
		if not _menu_action("Boost"):
			if not _menu_action("EX Transform"):
				_menu_action("Transform"), Callable())
	_wire_tap_hold(panels["stage_btn_o"], func():
		# The opponent's face-up strike card, waiting for the reveal: a tap anywhere in their
		# character area shows it (see the green eye, StrikeStage.show_faceup_eye).
		if strike_stage != null and strike_stage.faceup_eye_up():
			strike_stage.focus_faceup_card()
			return
		# Characters whose strikes only get their bonus when started with their character
		# action (Giovanna): the island asks whether to use it for this strike.
		if _strike_action_index() >= 0:
			_ask_strike_with_action()
			return
		# A card (or two, for EX) picked first: straight into the strike pick with it picked, so
		# the card, EX, a wild swing and the strike's extras (Critical...) can all still be chosen
		# before O, instead of a plain "Are you sure?".
		if _strike_pick_with_selected():
			return
		if not _menu_action("Strike"):
			_menu_action("EX Strike"), Callable())
	var dbtn = g.get_node("AllCards/PlayerDiscardButton")
	var open_my_discard := func(): _toggle_popout(T.CardPopoutType_DiscardPlayer, g._on_player_discard_button_pressed)
	# Tap: Change Cards, or (when no action can be chosen right now) the discard window.
	_wire_tap_hold(dbtn, func():
		if not _menu_action("Change Cards"):
			open_my_discard.call(), open_my_discard)
	# Opponent's deck: a long press does the same as a tap (opens their deck reference) ...
	var open_opp_ref := func(): _toggle_popout(T.CardPopoutType_ReferenceOpponent, g._on_opponent_reference_button_pressed)
	# ... except while their top card is revealed: then a tap opens the revealed cards.
	_wire_tap_hold(panels["deck_btn_o"], func():
		if _opp_reveal_info()["deck"] != "":
			_toggle_revealed_box(1)
		else:
			open_opp_ref.call(), open_opp_ref)
	# Opponent's discard pile: tap or long press opens the discard window.
	var odbtn = g.get_node("AllCards/OpponentDiscardButton")
	var open_opp_discard := func(): _toggle_popout(T.CardPopoutType_DiscardOpponent, g._on_opponent_discard_button_pressed)
	_wire_tap_hold(odbtn, open_opp_discard, open_opp_discard)
	# No hover / pressed highlight on the discard piles.
	for b in [dbtn, odbtn]:
		if b is TextureButton:
			b.texture_hover = b.texture_normal
			b.texture_pressed = b.texture_normal
	# One tap button per arena space (Move); the character icon buttons added after
	# these sit on top of them and take priority.
	for i in range(9):
		var loc := i + 1
		var sqb := _flat_button(backdrop, func(): pass)
		sqb.z_index = 2
		# (a long press on a puppet alone in its space shows its character's cards, like a long
		# press on the character's own icon; a tap still starts a move there)
		_wire_tap_hold(sqb, func(): _square_tap(loc), func():
			var ps := _lone_puppet_side(loc)
			if ps >= 0:
				show_character_review(ps == 1))
		arena_sq_btns.append(sqb)
	help_btn = _text_button(backdrop, "?", show_help, 38)
	help_btn.add_theme_font_override("font", load("res://scenes/game/badge_font.gd").make_font())
	help_btn.add_theme_color_override("font_color", Color.WHITE)
	help_btn.add_theme_color_override("font_outline_color", Color.WHITE)
	help_btn.add_theme_constant_override("outline_size", 3)
	help_btn.z_index = 12
	# Season 3 in the match (either player): a Critical-symbol button beside the "?" that explains
	# the season mechanic. (Made now, shown once the decks are known: _place_phone_extras.)
	crit_help_btn = _flat_button(backdrop, show_crit_help)
	crit_help_btn.z_index = 12
	crit_help_btn.visible = false
	var sym = load("res://scenes/game/critical_symbol.gd").new()
	sym.name = "Symbol"
	crit_help_btn.add_child(sym)
	# Season 7 in the match (either player): a Cancel-symbol button, the same way.
	cancel_help_btn = _flat_button(backdrop, show_cancel_help)
	cancel_help_btn.z_index = 12
	cancel_help_btn.visible = false
	var csym = load("res://scenes/game/cancel_symbol.gd").new()
	csym.name = "Symbol"
	cancel_help_btn.add_child(csym)
	# The stock arena squares would swallow taps meant for the icon buttons below;
	# their inner (selection) buttons still work, since those are separate controls.
	g.arena_layout.mouse_filter = Control.MOUSE_FILTER_IGNORE
	for sq_node in g.arena_layout.get_children():
		if sq_node is Control:
			sq_node.mouse_filter = Control.MOUSE_FILTER_IGNORE
	arena_btn_p = _flat_button(backdrop, func(): pass)
	arena_btn_p.z_index = 3
	_wire_tap_hold(arena_btn_p, func():
		if _face_attack_pick():
			game._on_face_attack_button_pressed() # (your character's face-up attack: strike with it)
		elif not _choice_tap_on_character(Enums.PlayerId.PlayerId_Player):
			_menu_action("Exceed"),
			func(): show_character_review(false))
	arena_btn_o = _flat_button(backdrop, func(): pass)
	arena_btn_o.z_index = 3
	_wire_tap_hold(arena_btn_o, func():
		if not _choice_tap_on_character(Enums.PlayerId.PlayerId_Opponent):
			show_character_review(true), func(): show_character_review(true))

# Puppet characters (one buddy that is part of the character: Eddie, Shield Knight, Mantenbo,
# Nirvana, Serena...): their review shows the buddy card too, under the character card.
# Set PUPPET_REVIEW to false to go back to the character card alone.
const PUPPET_REVIEW := true

func _is_puppet_character(side : int) -> bool:
	var deck : Dictionary = game.player_deck if side == 0 else game.opponent_deck
	if deck.get("hide_buddy_reference", false):
		return false
	return deck.has("buddy_card") or deck.has("buddy_starting_id")

# Both character cards of one side, laid out like strike cards for review. For puppet characters
# the character card takes the top half of the stage and the puppet's card the bottom half.
func show_character_review(is_opponent : bool) -> void:
	close_character_review()
	var zone = game.get_node_or_null("AllCards/OpponentAllCopy" if is_opponent else "AllCards/PlayerAllCopy")
	if zone == null:
		return
	var refs : Array = []
	for c in zone.get_children():
		if c is CardBase and c.card_id == CardBase.CharacterCardReferenceId:
			refs.append(c)
	if refs.is_empty():
		return
	var side := 1 if is_opponent else 0
	var puppet_refs : Array = []
	if PUPPET_REVIEW and _is_puppet_character(side):
		puppet_refs = _buddy_ref_cards(side)
	close_popout_preview()
	clear_focus()
	char_review_root = Node2D.new()
	char_review_root.z_index = 40
	game.add_child(char_review_root)
	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.6)
	dim.mouse_filter = Control.MOUSE_FILTER_IGNORE
	dim.size = Vector2(W, H)
	char_review_root.add_child(dim)
	var close_btn := _flat_button(char_review_root, close_character_review)
	close_btn.position = Vector2.ZERO
	close_btn.size = Vector2(W, H)
	# Only the relevant character card is shown (the exceed card once exceeded), large.
	# Tapping or long-pressing it flips (smoothly) to the other one; a tap anywhere else
	# closes the view.
	var pid : int = Enums.PlayerId.PlayerId_Opponent if is_opponent else Enums.PlayerId.PlayerId_Player
	var exceeded : bool = game.game_wrapper.is_player_exceeded(pid)
	var fs : Vector2 = CardBase.phone_focus_scale
	var fc : Vector2 = CardBase.phone_focus_center
	if puppet_refs.is_empty():
		_add_review_card(refs, 1 if (refs.size() > 1 and exceeded) else 0, fc, fs)
		return
	# Two cards, one above the other, filling the screen from the top down to the top edge of
	# your bar at the bottom.
	var area_top := 8.0
	var half_h : float = (bottom_y - 8.0 - area_top) / 2.0
	var s2 : float = minf((W - 24.0) / CARD_W, (half_h - 8.0) / CARD_H)
	var s2v := Vector2(s2, s2)
	var top_c := Vector2(W / 2.0, area_top + half_h / 2.0)
	var bot_c := Vector2(W / 2.0, area_top + half_h * 1.5)
	_add_review_card(refs, 1 if (refs.size() > 1 and exceeded) else 0, top_c, s2v)
	# The puppet's card starts on its exceeded side once the character has exceeded (if it has one).
	var deck : Dictionary = game.player_deck if side == 0 else game.opponent_deck
	var pidx := 1 if (puppet_refs.size() > 1 and exceeded and deck.get("buddy_exceeds", false)) else 0
	_add_review_card(puppet_refs, pidx, bot_c, s2v)

# One card of the review: shown at `center` / `scale`; a tap on it flips (smoothly) to the next
# card in `refs` (the character's other side, the puppet's other form).
func _add_review_card(refs : Array, start_idx : int, center : Vector2, fs : Vector2) -> void:
	var st := {"idx": start_idx, "busy": false}
	var src0 = refs[st["idx"]]
	var card : CardBase = load("res://scenes/card/card_base.tscn").instantiate()
	char_review_root.add_child(card)
	card.initialize_simple(src0.card_id, src0.card_url_loaded_image, src0.card_url_loaded_cardback, src0.card_attack_name, src0.card_boost_name)
	card.flip_card_to_front(true)
	card.change_state(CardBase.CardState.CardState_InPopout)
	card.set_card_and_focus(center, 0, fs)
	card.focus_feature.get_node("Focus").mouse_filter = Control.MOUSE_FILTER_IGNORE
	card._set_preview_input_ignored(true)
	var cw : float = CARD_W * fs.x
	var ch : float = CARD_H * fs.y
	var flip := func():
		if st["busy"] or refs.size() < 2 or not is_instance_valid(card):
			return
		st["busy"] = true
		var nxt : int = (int(st["idx"]) + 1) % refs.size()
		var tw := card.create_tween()
		tw.tween_method(func(v : float): card.set_card_and_focus(null, null, Vector2(fs.x * v, fs.y)), 1.0, 0.0, 0.16)
		tw.tween_callback(func():
			var s2 = refs[nxt]
			card.initialize_simple(s2.card_id, s2.card_url_loaded_image, s2.card_url_loaded_cardback, s2.card_attack_name, s2.card_boost_name)
			card.flip_card_to_front(true)
			card.set_card_and_focus(center, 0, Vector2(0.0, fs.y))
			st["idx"] = nxt)
		tw.tween_method(func(v : float): card.set_card_and_focus(null, null, Vector2(fs.x * v, fs.y)), 0.0, 1.0, 0.16)
		tw.tween_callback(func(): st["busy"] = false)
	var card_btn := _flat_button(char_review_root, flip)
	card_btn.position = center - Vector2(cw, ch) / 2.0
	card_btn.size = Vector2(cw, ch)

func close_character_review() -> void:
	if char_review_root != null and is_instance_valid(char_review_root):
		char_review_root.queue_free()
	char_review_root = null

# The player bar's border (drawn over everything but the action popup) dims with the rest of the
# screen while a character card is in focus.
func _dim_bar_border(on : bool) -> void:
	var bar = panels.get("bottom")
	var sc = bar.get_node_or_null("Screws") if bar != null else null
	if sc == null:
		return
	if bool(sc.get_meta("dimmed", false)) == on:
		return
	sc.set_meta("dimmed", on)
	sc.create_tween().tween_property(sc, "modulate", Color(0.4, 0.4, 0.4, 1.0) if on else Color.WHITE, 0.15)

var _popout_can_select : bool = false
var _popout_long_fired : bool = false
var _popout_press_token : int = 0
var _popout_close_btn : Button = null

# Holding the enlarged card unfocuses it (phone controls).
func _on_preview_down() -> void:
	_preview_long_fired = false
	_preview_press_token += 1
	var token := _preview_press_token
	get_tree().create_timer(CardBase.PhoneLongPressTime).timeout.connect(func():
		if token == _preview_press_token and preview_button.button_pressed:
			_preview_long_fired = true
			clear_focus())

# Long press on a hand card focuses it, leaving its selection untouched.
func _on_card_long_press(card) -> void:
	var g = game
	if not is_instance_valid(card) or card.get_parent() != g.get_hand_zone(true):
		return
	if focused_card == card:
		clear_focus()
		return
	var s : int = card.state
	if s != CardBase.CardState.CardState_InHand and s != CardBase.CardState.CardState_Unfocusing:
		return
	if focused_card != null and is_instance_valid(focused_card):
		focused_card.unfocus()
	focused_card = card
	card.focus()
	_set_preview_visible(true)
	_refresh_select_button()

func clear_focus() -> void:
	if focused_card != null and is_instance_valid(focused_card):
		if focused_card.state == CardBase.CardState.CardState_Focusing:
			focused_card.unfocus()
	focused_card = null
	_set_preview_visible(false)

func on_card_lowered(card) -> void:
	if card == focused_card:
		focused_card = null
		_set_preview_visible(false)

func _set_preview_visible(show_it : bool) -> void:
	preview_button.visible = show_it
	# No separate Select button: a tap on the enlarged card selects it (as with phone controls).
	preview_hint.visible = false
	# The boost windows come later in the scene tree than the preview controls,
	# so they would win taps over the Select button. Let taps through while a
	# card is focused.
	_update_boost_zone_taps(true)

# Toggles mouse pass-through for a Control and everything under it, remembering
# each control's original filter so it can be restored exactly.
func _set_tree_input_ignored(root : Control, ignored : bool) -> void:
	var nodes : Array = [root]
	nodes.append_array(root.find_children("*", "Control", true, false))
	for n in nodes:
		if ignored:
			if not n.has_meta("phone_orig_mouse_filter"):
				n.set_meta("phone_orig_mouse_filter", n.mouse_filter)
			n.mouse_filter = Control.MOUSE_FILTER_IGNORE
		elif n.has_meta("phone_orig_mouse_filter"):
			n.mouse_filter = n.get_meta("phone_orig_mouse_filter")
			n.remove_meta("phone_orig_mouse_filter")

func _on_select_pressed() -> void:
	if focused_card != null and is_instance_valid(focused_card):
		_selecting = true
		game.on_card_clicked(focused_card)
		_selecting = false
		_refresh_select_button()
		_refresh_select_button.call_deferred()

func _refresh_select_button() -> void:
	if focused_card != null and is_instance_valid(focused_card):
		preview_hint.text = "Deselect" if focused_card.selected else "Select"

# --------------------------------------------------------------------------
# Special / ultra card markers
# --------------------------------------------------------------------------
# Specials get a roman numeral (I, II, III, ...) and ultras a lower-case greek
# letter, assigned by the card's fixed position in its character's special /
# ultra list (the order of the character's card sheet), so the same card always
# gets the same marker and colour.

const ROMAN := ["I", "II", "III", "IV", "V", "VI", "VII", "VIII", "IX", "X", "XI", "XII"]
const GREEK := ["α", "β", "γ", "δ", "ε", "ζ", "η", "θ", "ι", "κ", "λ", "μ"]
const SPECIAL_COLORS := [
	Color("ffd83b"), Color("ff9b3d"), Color("ff5c7a"), Color("c07dff"),
	Color("4fd8ff"), Color("7dff6b"), Color("ffffff"), Color("ff7de9"),
]
const ULTRA_COLORS := [
	Color("39f2ff"), Color("ffffff"), Color("a8ff5c"), Color("ffa8ff"),
	Color("ffe14d"), Color("ff7a5c"),
]

var _badge_maps := {}

func badge_for(card_def : Dictionary, is_opponent : bool) -> Dictionary:
	var card_type : String = str(card_def.get("type", ""))
	if card_type != "special" and card_type != "ultra":
		return {}
	var key := "opponent" if is_opponent else "player"
	if not _badge_maps.has(key):
		_badge_maps[key] = _build_badge_map(game.opponent_deck if is_opponent else game.player_deck)
	return _badge_maps[key].get(str(card_def.get("id", "")), {})

func _build_badge_map(deck : Dictionary) -> Dictionary:
	var specials : Array = []
	var ultras : Array = []
	var seen := {}
	var order := 0
	for entry in deck.get("cards", []):
		var def_id : String = str(entry.get("definition_id", ""))
		order += 1
		if def_id == "" or seen.has(def_id):
			continue
		seen[def_id] = true
		var def = CardDataManager.get_card(def_id)
		if def == null:
			continue
		var sort_key : int = int(entry.get("image_index", 1000 + order))
		var item := [sort_key, def_id]
		match str(def.get("type", "")):
			"special":
				specials.append(item)
			"ultra":
				ultras.append(item)
	specials.sort_custom(func(a, b): return a[0] < b[0] or (a[0] == b[0] and a[1] < b[1]))
	ultras.sort_custom(func(a, b): return a[0] < b[0] or (a[0] == b[0] and a[1] < b[1]))
	var result := {}
	for i in range(specials.size()):
		result[specials[i][1]] = {
			"text": ROMAN[i] if i < ROMAN.size() else str(i + 1),
			"color": SPECIAL_COLORS[i % SPECIAL_COLORS.size()],
			"s3": int(float(str(deck.get("season", 0)))) == 3,
			"s1": int(float(str(deck.get("season", 0)))) == 1,
			"s4": int(float(str(deck.get("season", 0)))) == 4,
			"s8": int(float(str(deck.get("season", 0)))) == 8,
			"s2": int(float(str(deck.get("season", 0)))) == 2,
		}
	for i in range(ultras.size()):
		result[ultras[i][1]] = {
			"text": GREEK[i] if i < GREEK.size() else str(i + 1),
			"color": ULTRA_COLORS[i % ULTRA_COLORS.size()],
			"s6": int(float(str(deck.get("season", 0)))) == 6,
			"s4": int(float(str(deck.get("season", 0)))) == 4,
			"s8": int(float(str(deck.get("season", 0)))) == 8,
			"s2": int(float(str(deck.get("season", 0)))) == 2,
		}
	return result

# --------------------------------------------------------------------------
# Popouts / slideout
# --------------------------------------------------------------------------

# Deck / gauge / discard windows as a list instead of mini cards: a title, then two columns,
# one row per card showing [count] [gauge icon] "Card name - Boost name". The deck reference
# counts the copies left in deck+hand; the gauge and discard windows count the copies in that
# area. A tap or long press on a row focuses that card; when the game is asking for cards to
# be picked from the window, a tap on a row selects a copy of that card instead (identical
# copies share a row: which copy is picked doesn't matter). A tap anywhere outside the rows
# closes the window.
# True when the phone layout draws this window's contents itself from the game's zones, so the
# stock popout doesn't need to build its (hidden, slow to create) card copies.
func popout_draws_own_list(t) -> bool:
	return _ref_list_kind(t) in ["deck", "zone", "select", "revealed"]

func _ref_list_kind(t) -> String:
	var T = game.CardPopoutType
	if t == T.CardPopoutType_ReferencePlayer or t == T.CardPopoutType_ReferenceOpponent:
		return "deck"
	if t == T.CardPopoutType_RevealedOpponent:
		return "revealed"
	if t == T.CardPopoutType_ChoiceZone and _topdeck_picking():
		return "topdeck"
	if t == T.CardPopoutType_BuddyPlayer or t == T.CardPopoutType_BuddyOpponent:
		return "extra"
	if t in [T.CardPopoutType_GaugePlayer, T.CardPopoutType_GaugeOpponent,
			T.CardPopoutType_DiscardPlayer, T.CardPopoutType_DiscardOpponent,
			T.CardPopoutType_BoostPlayer, T.CardPopoutType_BoostOpponent,
			T.CardPopoutType_SealedPlayer, T.CardPopoutType_SealedOpponent]:
		return "select" if _popout_selecting(t) else "zone"
	return ""

# True while the game is asking for cards to be picked from the window of type `t`.
func _popout_selecting(t) -> bool:
	var g = game
	# Choosing boosts to sustain: the game opens your boost window itself (without the popout
	# instructions other picks set up), and its rows are what you pick from.
	if g.ui_state == g.UIState.UIState_SelectCards \
			and g.ui_sub_state == g.UISubState.UISubState_SelectCards_ChooseBoostsToSustain \
			and int(t) == int(g.CardPopoutType.CardPopoutType_BoostPlayer) \
			and not g.is_tournelouse_transform_zone_choice():
		return true
	# Discarding a continuous boost (Love's "Before: you may discard a Continuous Boost"): the game
	# opens one boost window but names the opponent's in its instructions; the rows of whichever
	# boost window the pick may come from are the choice.
	if g.ui_state == g.UIState.UIState_SelectCards \
			and g.ui_sub_state == g.UISubState.UISubState_SelectCards_DiscardContinuousBoost:
		if int(t) == int(g.CardPopoutType.CardPopoutType_BoostPlayer):
			return true
		if int(t) == int(g.CardPopoutType.CardPopoutType_BoostOpponent):
			var lim := str(g.game_wrapper.get_decision_info().limitation)
			return not lim in ["mine", "in_opponent_space"]
		# Picking one of your transforms (Tournelouse): the transform window's rows are the choice.
	if _transform_pick() and int(t) == int(g.CardPopoutType.CardPopoutType_BoostPlayer):
		return true
	# Striking with a card from your sealed area (Gathering Darkness...) or Gauge: the game opens
	# that window without the pick instructions other picks set up, but its rows are the choice.
	if g.ui_state == g.UIState.UIState_SelectCards and _strike_zone_popout() >= 0 \
			and int(t) == _strike_zone_popout():
		return true
	# Boosting from your discard or Gauge (Cheater: a Continuous Boost from your discard): the game
	# opens that window without the pick instructions too; its rows are the choice.
	if g.ui_state == g.UIState.UIState_SelectCards and g.ui_sub_state == g.UISubState.UISubState_SelectCards_PlayBoost:
		var zones : Array = g.select_boost_options.get("valid_zones", [])
		if int(t) == int(g.CardPopoutType.CardPopoutType_DiscardPlayer) and "discard" in zones:
			return true
		if int(t) == int(g.CardPopoutType.CardPopoutType_GaugePlayer) and "gauge" in zones:
			return true
	var info = g.popout_instruction_info
	if not info or int(info.get("popout_type", -1)) != int(t):
		return false
	return g.ui_state == g.UIState.UIState_SelectCards

# The window a strike card is being chosen from (striking from your sealed area or Gauge), or -1.
func _strike_zone_popout() -> int:
	var g = game
	if g.ui_state != g.UIState.UIState_SelectCards:
		return -1
	if g.ui_sub_state == g.UISubState.UISubState_SelectCards_StrikeCard_FromSealed:
		return int(g.CardPopoutType.CardPopoutType_SealedPlayer)
	if g.ui_sub_state == g.UISubState.UISubState_SelectCards_StrikeCard_FromGauge:
		return int(g.CardPopoutType.CardPopoutType_GaugePlayer)
	return -1

func _ref_player_name(is_player : bool) -> String:
	if is_player:
		if player_name_label != null and player_name_label.text != "":
			return player_name_label.text
		return str(game.game_wrapper.get_player_name(Enums.PlayerId.PlayerId_Player))
	return str(game.game_wrapper.get_player_name(Enums.PlayerId.PlayerId_Opponent))

# ---- Deck reference odds ----------------------------------------------------------------------
# For each distinct number of copies left (e.g. 2 and 1; Enkidu can have 6), the chance that such
# a card is on top of the deck ("WS %": what a wild swing would turn up) and, for the opponent,
# the chance it is in their hand. Your deck: the cards left in it (your hand is known to you).
# Theirs: deck and hand together, as their hand is unknown.
func _odds_data(is_p : bool) -> Dictionary:
	var gw = game.game_wrapper
	var counts : Array = []
	var n := 0
	var h := 0
	if is_p:
		var p = gw._get_player(Enums.PlayerId.PlayerId_Player)
		var by := {}
		for c in p.deck:
			var id := str(c.definition.get("id", ""))
			by[id] = int(by.get(id, 0)) + 1
		counts = by.values()
		n = p.deck.size()
	else:
		var db = gw.get_card_database()
		var seen := {}
		for card in game.get_node("AllCards/OpponentAllCopy").get_children():
			if card.card_id < 0:
				continue
			var lc = db.get_card(card.card_id - game.ReferenceScreenIdRangeStart)
			if lc == null:
				continue
			var id := str(lc.definition.get("id", ""))
			if seen.has(id):
				continue
			seen[id] = true
			counts.append(int(gw.count_cards_in_deck_and_hand(Enums.PlayerId.PlayerId_Opponent, id)))
		h = int(gw.get_player_hand_size(Enums.PlayerId.PlayerId_Opponent))
		n = int(gw.get_player_deck_size(Enums.PlayerId.PlayerId_Opponent)) + h
	var distinct : Array = []
	for c in counts:
		if int(c) > 0 and not int(c) in distinct:
			distinct.append(int(c))
	distinct.sort()
	distinct.reverse()
	return {"distinct": distinct, "n": n, "h": h}

func _pct(p : float) -> String:
	if p <= 0.0:
		return "0%"
	return "%d%%" % maxi(1, roundi(p * 100.0)) # (anything above 0 shows at least 1%)

# [[copies, "20%"], ...] for the top of the deck (or, with `hand`, for being in their hand).
func _odds_values(d : Dictionary, hand : bool) -> Array:
	var out : Array = []
	var n : int = d["n"]
	for c in d["distinct"]:
		var p := 0.0
		if n > 0:
			if hand:
				var h : int = d["h"]
				var none := 1.0
				for i in range(c):
					none *= maxf(0.0, float(n - h - i)) / float(n - i) if n - i > 0 else 0.0
				p = 1.0 - none
			else:
				p = float(c) / float(n)
		out.append([int(c), _pct(clampf(p, 0.0, 1.0))])
	return out

func _odds_tag(text : String, col : Color, icon : Texture2D = null) -> PanelContainer:
	var tag := PanelContainer.new()
	tag.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var sb := StyleBoxFlat.new()
	sb.bg_color = col
	sb.border_color = Color(1, 1, 1)
	sb.set_border_width_all(2)
	sb.set_corner_radius_all(8)
	sb.content_margin_left = 5
	sb.content_margin_right = 5
	sb.content_margin_top = 0
	sb.content_margin_bottom = 0
	tag.add_theme_stylebox_override("panel", sb)
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 3)
	hb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	tag.add_child(hb)
	if icon != null:
		var ic := TextureRect.new()
		ic.texture = icon
		ic.custom_minimum_size = Vector2(24, 24)
		ic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		ic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		ic.mouse_filter = Control.MOUSE_FILTER_IGNORE
		hb.add_child(ic)
	hb.alignment = BoxContainer.ALIGNMENT_CENTER
	var lab := Label.new()
	lab.text = text
	lab.add_theme_font_size_override("font_size", 18)
	lab.add_theme_color_override("font_color", Color(1, 1, 1))
	lab.add_theme_color_override("font_outline_color", Color(0, 0, 0))
	lab.add_theme_constant_override("outline_size", 6)
	lab.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lab.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hb.add_child(lab)
	return tag

func _odds_cell(tag : Control, value_name : String, cell_w : float) -> PanelContainer:
	var cell := PanelContainer.new()
	cell.custom_minimum_size = Vector2(cell_w, 42.0)
	cell.add_theme_stylebox_override("panel", _ref_cell_style(false))
	cell.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var inset := MarginContainer.new()
	for side in ["left", "right", "top", "bottom"]:
		inset.add_theme_constant_override("margin_" + side, 3) # (as the card rows)
	inset.mouse_filter = Control.MOUSE_FILTER_IGNORE
	cell.add_child(inset)
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 8)
	hb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	inset.add_child(hb)
	tag.size_flags_vertical = Control.SIZE_FILL # (stretches to the row's full height)
	hb.add_child(tag)
	var vals := HBoxContainer.new()
	vals.name = value_name
	vals.add_theme_constant_override("separation", 4)
	vals.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vals.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hb.add_child(vals)
	return cell

# One count's own box: the number of copies in its top-left corner ("×2"), its chance in the
# bottom-right corner ("33" with a smaller "%"). Four boxes share each cell's width equally.
const ODDS_SLOTS := 4
func _odds_box() -> PanelContainer:
	var box := PanelContainer.new()
	box.custom_minimum_size = Vector2(0, 32)
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var sb := _style(Color(0.02, 0.03, 0.06, 0.9), Color(1, 1, 1, 0.75), 2, 6)
	sb.content_margin_left = 4
	sb.content_margin_right = 4
	sb.content_margin_top = 0
	sb.content_margin_bottom = 0
	box.add_theme_stylebox_override("panel", sb)
	# A free-layout area: the two corners are placed by hand (they may overlap a little).
	var area := Control.new()
	area.mouse_filter = Control.MOUSE_FILTER_IGNORE
	area.clip_contents = false
	box.add_child(area)
	var cop := _odds_label("Copies", 16, Color(0.7, 0.85, 1.0))
	area.add_child(cop)
	var bottom := HBoxContainer.new()
	bottom.name = "Bottom"
	bottom.alignment = BoxContainer.ALIGNMENT_END # (bottom-right corner)
	bottom.add_theme_constant_override("separation", 1)
	bottom.mouse_filter = Control.MOUSE_FILTER_IGNORE
	area.add_child(bottom)
	var num := _odds_label("Pct", 23, Color(1, 1, 1))
	num.vertical_alignment = VERTICAL_ALIGNMENT_BOTTOM
	bottom.add_child(num)
	var pct_sign := _odds_label("PctSign", 14, Color(1, 1, 1, 0.85))
	pct_sign.vertical_alignment = VERTICAL_ALIGNMENT_BOTTOM
	pct_sign.size_flags_vertical = Control.SIZE_FILL
	bottom.add_child(pct_sign)
	area.resized.connect(func(): _layout_odds_box(area))
	return box

# "×2" grows to fill the box's top-left quarter; the chance sits in the bottom-right corner.
func _layout_odds_box(area : Control) -> void:
	if not is_instance_valid(area) or area.size.x < 4.0:
		return
	var cop : Label = area.get_node("Copies")
	var bottom : Control = area.get_node("Bottom")
	var q := area.size / 2.0
	var f : Font = cop.get_theme_font("font")
	var fs := 34
	while fs > 10 and (f.get_string_size(cop.text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x > q.x + 2.0
			or f.get_ascent(fs) - f.get_descent(fs) * 0.3 > q.y + 6.0):
		fs -= 1
	fs = maxi(10, int(fs * 0.8)) # (a bit under the full quarter)
	cop.add_theme_font_size_override("font_size", fs)
	cop.reset_size()
	# Its glyph tops sit at the box's top edge (the label's own top padding is pulled up).
	var pad := f.get_ascent(fs) - fs * 0.72 # (ascent minus the digits' height)
	cop.position = Vector2(1.0, -maxf(0.0, pad) + 3.0)
	bottom.reset_size()
	var bs := bottom.get_combined_minimum_size()
	bottom.size = bs
	bottom.position = area.size - bs + Vector2(0.0, 0.0) # (clear of the bottom border)

func _odds_label(n : String, fs : int, col : Color) -> Label:
	var l := Label.new()
	l.name = n
	l.add_theme_font_size_override("font_size", fs)
	l.add_theme_color_override("font_color", col)
	l.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
	l.add_theme_constant_override("outline_size", 4)
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return l

func _fill_odds_boxes(vals : HBoxContainer, values : Array) -> void:
	# Always four equal slots (unused ones stay empty but keep the boxes the same size).
	var slots := maxi(ODDS_SLOTS, values.size())
	while vals.get_child_count() < slots:
		vals.add_child(_odds_box())
	while vals.get_child_count() > slots:
		var last := vals.get_child(vals.get_child_count() - 1)
		vals.remove_child(last)
		last.queue_free()
	for i in range(slots):
		var box := vals.get_child(i)
		box.modulate.a = 1.0 if i < values.size() else 0.0
		if i >= values.size():
			continue
		box.find_child("Copies", true, false).text = "×%d" % values[i][0]
		# "33%" -> "33" and a smaller "%".
		var pct : String = values[i][1]
		box.find_child("Pct", true, false).text = pct.trim_suffix("%")
		box.find_child("PctSign", true, false).text = "%" if pct.ends_with("%") else ""
		_layout_odds_box.call_deferred(box.get_child(0))

func _ref_odds_row(is_p : bool, cell_w : float) -> Control:
	# Laid out exactly like the card rows above (same cell size and gaps), so the whole list
	# reads as one grid.
	var row := GridContainer.new()
	row.name = "RefOdds"
	row.columns = 2
	row.set_meta("odds_player", is_p)
	row.add_theme_constant_override("h_separation", 0)
	row.add_theme_constant_override("v_separation", 0)
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var cells : Array = [_odds_cell(_odds_tag("WS %", Color(0.42, 0.12, 0.62)), "OddsWS", cell_w)]
	if not is_p:
		cells.append(_odds_cell(_odds_tag("%", Color(0.42, 0.44, 0.48), _hand_tex()), "OddsHand", cell_w))
	for c in cells:
		var gap := MarginContainer.new()
		gap.mouse_filter = Control.MOUSE_FILTER_IGNORE
		gap.add_theme_constant_override("margin_left", 4)
		gap.add_theme_constant_override("margin_right", 4)
		# (-8: cancels the list's 10px spacing, so the gap above matches the card rows' gaps)
		gap.add_theme_constant_override("margin_top", -8)
		gap.add_theme_constant_override("margin_bottom", 3)
		gap.add_child(c)
		row.add_child(gap)
	_update_odds_row(row)
	return row

var _odds_next_ms : int = 0
var _hand_tex_cache : Texture2D = null
func _hand_tex() -> Texture2D:
	if _hand_tex_cache == null:
		_hand_tex_cache = _hand_glyph_texture()
	return _hand_tex_cache
func _update_odds_row(row) -> void:
	if row == null or not is_instance_valid(row):
		return
	var d := _odds_data(bool(row.get_meta("odds_player", true)))
	var ws = row.find_child("OddsWS", true, false)
	if ws != null:
		_fill_odds_boxes(ws, _odds_values(d, false))
	var hd = row.find_child("OddsHand", true, false)
	if hd != null:
		_fill_odds_boxes(hd, _odds_values(d, true))

func _build_reference_list(popout : Control) -> void:
	var rows_node : Control = popout.rows
	var holder : Node = rows_node.get_parent()
	var old = holder.get_node_or_null("RefList")
	if old != null:
		holder.remove_child(old)
		old.queue_free()
	var t = game.popout_type_showing
	var T = game.CardPopoutType
	var kind := _ref_list_kind(t)
	if kind == "":
		rows_node.visible = true
		return
	# (a transform window: opened from a transform box, or when a transform is to be picked)
	if (_transform_window_pending >= 0 or (_transform_pick() and t == T.CardPopoutType_BoostPlayer)) \
			and not popout.has_meta("transform_window") and not popout.has_meta("token_window"):
		popout.set_meta("transform_window", _transform_window_pending if _transform_window_pending >= 0 else 0)
	# (a token window: opened from a token box, see open_token_window)
	if _token_window_pending >= 0 and not popout.has_meta("token_window"):
		popout.set_meta("token_window", _token_window_pending)
	if popout.has_meta("token_window") and kind in ["zone", "select"]:
		_build_token_list(popout, holder, int(popout.get_meta("token_window")), kind)
		return
	if kind == "revealed":
		_build_revealed_list(popout, holder)
		return
	if kind == "topdeck":
		_build_topdeck_list(popout, holder)
		return
	if kind == "extra":
		_build_extra_list(popout, holder)
		return
	var is_p : bool = t in [T.CardPopoutType_ReferencePlayer, T.CardPopoutType_GaugePlayer, T.CardPopoutType_DiscardPlayer, T.CardPopoutType_BoostPlayer, T.CardPopoutType_SealedPlayer]
	var is_boost : bool = t in [T.CardPopoutType_BoostPlayer, T.CardPopoutType_BoostOpponent]
	var zone_name : String
	var title_kind : String
	match t:
		T.CardPopoutType_BoostPlayer, T.CardPopoutType_BoostOpponent:
			zone_name = "%sBoosts" % ("Player" if is_p else "Opponent")
			title_kind = "TRANSFORM REFERENCE" if popout.has_meta("transform_window") else "BOOST REFERENCE"
		T.CardPopoutType_ReferencePlayer, T.CardPopoutType_ReferenceOpponent:
			zone_name = "%sAllCopy" % ("Player" if is_p else "Opponent")
			title_kind = "DECK REFERENCE"
		T.CardPopoutType_GaugePlayer, T.CardPopoutType_GaugeOpponent:
			zone_name = "%sGauge" % ("Player" if is_p else "Opponent")
			title_kind = "GAUGE REFERENCE"
		T.CardPopoutType_SealedPlayer, T.CardPopoutType_SealedOpponent:
			zone_name = "%sSealed" % ("Player" if is_p else "Opponent")
			title_kind = "SEALED REFERENCE"
		_:
			zone_name = "%sDiscards" % ("Player" if is_p else "Opponent")
			title_kind = "DISCARD REFERENCE"
	var zone = game.get_node_or_null("AllCards/" + zone_name)
	if zone == null:
		rows_node.visible = true
		return
	rows_node.visible = false
	# The island carries the pick prompt and its OK / cancel: no prompt in the window.
	popout.instruction_box.visible = false
	# No stock title and no close button here: the list has its own title, and tapping
	# anywhere outside the rows closes the window (see _finish_reference_popout).
	var tl : Label = popout.title_label
	tl.get_parent().visible = false
	for b in popout.find_children("*", "Button", true, false):
		if str(b.text).to_lower().contains("close"):
			b.visible = false
	var db = game.game_wrapper.get_card_database()
	# Their sealed area, when they seal face down: those cards stay anonymous.
	var secret_zone : bool = t == T.CardPopoutType_SealedOpponent \
			and game.game_wrapper.is_player_sealed_area_secret(Enums.PlayerId.PlayerId_Opponent)
	var order := {"normal": 0, "special": 1, "ultra": 2}
	# Each entry: [type order, first position, representative card, count]
	var entries : Array = []
	var idx := 0
	if kind == "deck":
		for card in zone.get_children():
			if card.card_id < 0:
				continue
			var def = db.get_card(card.card_id - game.ReferenceScreenIdRangeStart).definition
			var o : int = order.get(str(def.get("type", "")), -1)
			if o < 0:
				continue
			# Specials and ultras are listed in the order of their markers (I, II, III... and
			# α, β, γ...), whatever order the deck's cards come in.
			var pos := idx
			var mark : String = str(badge_for(def, not is_p).get("text", ""))
			if mark != "":
				var rank : int = (ROMAN if o == 1 else GREEK).find(mark)
				if rank < 0 and mark.is_valid_int():
					rank = int(mark) - 1
				if rank >= 0:
					pos = -1000 + rank
			entries.append([o, pos, card, maxi(card.get_remaining_count(), 0), [card]])
			idx += 1
	else:
		# Copies of the same card share a row (the most recently added copy represents it).
		var by_def := {}
		for card in zone.get_children():
			if not (card is CardBase) or card.card_id < 0:
				continue
			var logic_card = db.get_card(card.card_id)
			if logic_card == null:
				continue
			var def = logic_card.definition
			if is_boost and kind == "zone" and is_token_boost(def):
				continue # (shown in the token window instead; still listed while picking boosts)
			# Transforms are listed in the transform window, and only there.
			if is_boost and is_transform_def(def) != popout.has_meta("transform_window"):
				continue
			var o : int = order.get(str(def.get("type", "")), 3)
			var key : String = str(def.get("id", card.card_id))
			if secret_zone and not card.card_front.visible:
				# Sealed face down (e.g. a secret sealed area): one anonymous row, listed last.
				key = "__face_down"
				o = 4
			if by_def.has(key):
				by_def[key][2] = card
				by_def[key][3] += 1
				by_def[key][4].append(card)
			else:
				by_def[key] = [o, idx, card, 1, [card]]
				entries.append(by_def[key])
				idx += 1
	entries.sort_custom(func(a, b): return a[0] < b[0] or (a[0] == b[0] and a[1] < b[1]))
	var known_deck : Array = _self_deck_known() if kind == "deck" and is_p else []
	var cell_w : float = floorf((W - 52.0) / 2.0)
	var title_w : float = cell_w * 2.0 + 8.0
	if is_boost:
		cell_w = title_w # one wide column: each row also carries the boost's text
	var list := VBoxContainer.new()
	list.name = "RefList"
	list.set_meta("ref_kind", kind)
	list.add_theme_constant_override("separation", 10)
	list.mouse_filter = Control.MOUSE_FILTER_IGNORE
	holder.add_child(list)
	var title := Label.new()
	title.name = "RefTitle"
	title.text = "%s's %s" % [_ref_player_name(is_p), title_kind]
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.custom_minimum_size = Vector2(title_w, 0.0)
	title.clip_text = true
	title.add_theme_font_size_override("font_size", 26)
	title.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
	title.add_theme_constant_override("outline_size", 6)
	title.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var their_ref : bool = t == T.CardPopoutType_ReferenceOpponent and popout.toggle_container.visible
	if their_ref:
		# Their deck reference: the "Show cards before reshuffle" toggle sits at the top right, next to the
		# title (the stock one at the bottom is hidden).
		popout.toggle_container.visible = false
		var head := HBoxContainer.new()
		head.custom_minimum_size = Vector2(title_w, 0.0)
		head.add_theme_constant_override("separation", 8)
		head.mouse_filter = Control.MOUSE_FILTER_IGNORE
		title.custom_minimum_size = Vector2.ZERO
		title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		title.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
		head.add_child(title)
		var stock : Button = popout.toggle_button
		var tb := Button.new()
		tb.focus_mode = Control.FOCUS_NONE
		var ttxt := str(stock.text)
		tb.text = ttxt
		tb.disabled = stock.disabled
		# Same text as the stock button: shrink the font until it fits beside the title.
		var tfont : Font = tb.get_theme_font("font")
		var room : float = title_w * 0.55 - 20.0 # (the rest is the title's; 20 = the button's padding)
		var tfs := 16
		while tfs > 10 and tfont.get_string_size(ttxt, HORIZONTAL_ALIGNMENT_LEFT, -1, tfs).x > room:
			tfs -= 1
		tb.add_theme_font_size_override("font_size", tfs)
		tb.add_theme_stylebox_override("normal", _style(Color(0.08, 0.1, 0.18, 0.9), Color(1, 1, 1, 0.7), 2, 8))
		tb.add_theme_stylebox_override("hover", _style(Color(0.14, 0.16, 0.26, 0.95), Color(1, 1, 1, 0.9), 2, 8))
		tb.add_theme_stylebox_override("pressed", _style(Color(0.04, 0.05, 0.1, 0.95), Color(1, 1, 1, 0.9), 2, 8))
		tb.add_theme_stylebox_override("disabled", _style(Color(0.08, 0.1, 0.18, 0.5), Color(1, 1, 1, 0.3), 2, 8))
		tb.pressed.connect(func(): stock.pressed.emit())
		head.add_child(tb)
		list.add_child(head)
	else:
		list.add_child(title)
	if entries.is_empty():
		var empty := Label.new()
		empty.text = "(empty)"
		empty.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		empty.add_theme_font_size_override("font_size", 20)
		empty.modulate = Color(1, 1, 1, 0.6)
		empty.mouse_filter = Control.MOUSE_FILTER_IGNORE
		list.add_child(empty)
	var grid := GridContainer.new()
	grid.name = "RefGrid"
	grid.columns = 1 if is_boost else 2
	# No gaps between cells: each row's tap area reaches halfway into the space around it, so a
	# tap between rows picks the nearest row rather than closing the window.
	grid.add_theme_constant_override("h_separation", 0)
	grid.add_theme_constant_override("v_separation", 0)
	grid.mouse_filter = Control.MOUSE_FILTER_IGNORE
	list.add_child(grid)
	if kind == "deck" and not entries.is_empty():
		# Below the cards: the chance a card is on top of the deck (a wild swing) and, for
		# theirs, the chance it is in their hand, by how many copies of it are left.
		list.add_child(_ref_odds_row(is_p, cell_w))
	for e in entries:
		var card = e[2]
		var count : int = e[3]
		var group : Array = e[4]
		var cell := PanelContainer.new()
		cell.custom_minimum_size = Vector2(cell_w, REF_ROW_H)
		cell.add_theme_stylebox_override("panel", _ref_cell_style(false))
		cell.modulate = Color(1, 1, 1, 1.0 if count > 0 else 0.5)
		var known_here : Array = []
		if kind == "deck" and is_p and card.card_id >= 0:
			var kdef = db.get_card(card.card_id - game.ReferenceScreenIdRangeStart)
			var kid := str(kdef.definition.get("id", "")) if kdef != null else ""
			for k in known_deck:
				if str(k["def"]) == kid:
					known_here.append(k)
		cell.mouse_filter = Control.MOUSE_FILTER_IGNORE
		cell.set_meta("ref_cards", group)
		cell.set_meta("ref_selected", -1)
		var face_down : bool = secret_zone and not card.card_front.visible
		# The style has no content margins, so the row button below covers the border too;
		# the row's contents get their inset from this margin instead.
		var inset := MarginContainer.new()
		for side in ["left", "right", "top", "bottom"]:
			inset.add_theme_constant_override("margin_" + side, 3)
		inset.mouse_filter = Control.MOUSE_FILTER_IGNORE
		cell.add_child(inset)
		var hb := HBoxContainer.new()
		hb.add_theme_constant_override("separation", 8)
		hb.mouse_filter = Control.MOUSE_FILTER_IGNORE
		inset.add_child(hb)
		var cnt := Label.new()
		cnt.text = str(count)
		cnt.custom_minimum_size = Vector2(40.0, 0.0)
		cnt.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		cnt.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		cnt.add_theme_font_size_override("font_size", 24)
		cnt.add_theme_stylebox_override("normal", _style(Color(0.02, 0.03, 0.06, 0.95), Color(1, 1, 1, 0.8), 2, 5))
		cnt.mouse_filter = Control.MOUSE_FILTER_IGNORE
		hb.add_child(cnt)
		cell.set_meta("ref_count_label", cnt)
		cell.set_meta("ref_count", count)
		var ic := TextureRect.new()
		ic.custom_minimum_size = Vector2(40.0, 40.0)
		ic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		ic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		ic.texture = card.card_url_loaded_cardback if face_down else _moon_icon(card)
		ic.mouse_filter = Control.MOUSE_FILTER_IGNORE
		# Roman numeral / greek letter on specials and ultras, as in the gauge.
		if str(card.badge_text) != "" and not face_down:
			ic.add_child(_make_badge_label(card, 40.0))
		hb.add_child(ic)
		if is_boost:
			# Boost name, then its text as printed (stat changes bold and in the card's colours).
			var rt := RichTextLabel.new()
			rt.bbcode_enabled = true
			rt.fit_content = true
			rt.scroll_active = false
			rt.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			rt.custom_minimum_size = Vector2(cell_w - 40.0 - 40.0 - 16.0 - 14.0, 0.0)
			rt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			for fk in ["normal_font_size", "bold_font_size", "italics_font_size", "bold_italics_font_size"]:
				rt.add_theme_font_size_override(fk, 17)
			rt.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
			rt.add_theme_constant_override("outline_size", 4)
			rt.mouse_filter = Control.MOUSE_FILTER_IGNORE
			rt.text = "[b]%s[/b]\n%s" % [str(card.card_boost_name), _boost_bbcode(card)]
			hb.add_child(rt)
		else:
			var lab := Label.new()
			lab.text = "Face-down card" if face_down else "%s - %s" % [str(card.card_attack_name), str(card.card_boost_name)]
			lab.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			lab.custom_minimum_size = Vector2(cell_w - 40.0 - 40.0 - 16.0 - 14.0, 0.0)
			lab.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			lab.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
			lab.add_theme_font_size_override("font_size", 17)
			lab.mouse_filter = Control.MOUSE_FILTER_IGNORE
			hb.add_child(lab)
		# The whole row (border included) takes the taps: an invisible button over it.
		var row_btn := _invisible_button()
		# The row with its share of the gap around it: [gap margin -> cell] under the button.
		var slot := _gap_slot(cell)
		slot.add_child(row_btn)
		var is_deck := kind == "deck"
		var focus_row := func():
			if face_down:
				return # nothing to show
			if is_deck:
				show_popout_preview(card.card_id, card)
			elif is_instance_valid(card) and show_popout_preview(card.card_id):
				_preview_keep = true # just a look: a tap closes it
		var tap_row := func():
			if _popout_selecting(game.popout_type_showing):
				_ref_row_pick(group) # e.g. naming a card from the deck reference (Parry)
				return
			focus_row.call()
		_wire_tap_hold(row_btn, tap_row, focus_row)
		if not known_here.is_empty():
			# (your deck: a card whose place you know, outlined in its eye's colour)
			var klabels : Array = []
			var kpublic := false
			for k in known_here:
				klabels.append(str(k["label"]))
				kpublic = kpublic or bool(k["public"])
			_mark_known_deck_cell(cell, klabels, _known_deck_color(kpublic))
		grid.add_child(slot)
	_update_ref_list_selection()

# A boost's text as on the card: stat changes in bold and in the card's stat colours.
const STAT_COLORS := {"Range": "#5aa2ff", "Power": "#ff4b4b", "Speed": "#ffd23f", "Armor": "#c27bff", "Guard": "#4fd36b"}
var _stat_re : RegEx

# Boosts shown in their card's own wording (boost box and boost reference), by boost name.
const PRINTED_BOOST_TEXT := {
	"Courtesy": "[b]Cleanup:[/b] If you were not stunned, you may return your attack to your hand. If you do, add this to your Gauge.",
	"Holy Orders": "[b][color=#ffd23f]+1 Speed[/color][/b]. [b]Hit:[/b] Gain [b]Advantage[/b].",
	"Faultless Defense": "[b][color=#4fd36b]+4 Guard[/color][/b]. At the start of your turn, add this to your Gauge.",
	"Drunkard Shade": "Attacks at Range 4+ do not hit you. At the start of your turn, add this to your Gauge.",
	"Writhe in Pain": "[b][color=#ff4b4b]+1 Power[/color][/b]. [b]Hit:[/b] Push or Pull 1. The opponent must discard a random card.",
}

# ---- Paying for a strike's extra while picking the strike card ------------------------------------
# Season 3's Critical, Season 8's Infusion and the characters whose ability is paid for when the
# attack is set (May, Anji, Ramlethal...: a UA) are paid for while the strike card is picked: the
# gauge (and, for Force, other hand cards: an orange border) can be picked along with the strike
# card. Once the strike is set, the game's own ask for that payment is answered with those cards
# (or passed, when none were picked): see take_strike_prepay.
const PREPAY_HALO_NAME := "PhonePrepayHalo"
const PREPAY_HALO_COLOR := Color(1.0, 0.55, 0.05)
var _prepay : Array = []           # the cards picked to pay for it (gauge / hand)
var _prepay_snap : Dictionary = {}  # the last pick's extra and cards (kept a moment after the pick ends)
var _prepay_snap_at : int = -100000
var _prepay_armed : Dictionary = {} # your strike is set: what answers the game's ask
var _strike_look : Dictionary = {}  # how your strike's banner looks (paid up)

# The extra your strike can be paid up for right now: {kind ("critical" / "infusion" / "ua"),
# pool ("gauge" / "force"), max, overall, label, unit}; {} for none.
func _strike_extra() -> Dictionary:
	var g = game
	if g.observer_mode or not GlobalSettings.phone_controls_active():
		return {}
	if not (_is_strike_pick() or _ws_pending_live()):
		return {}
	var gw = g.game_wrapper
	if gw == null or gw.current_game == null:
		return {}
	var me = gw._get_player(Enums.PlayerId.PlayerId_Player)
	if me == null:
		return {}
	var initiating := _strike_pick_initiating()
	# (C. Viper exceeded, striking through her ability: Critical comes with it, already paid)
	if g.phone_strike_choice_pass >= 0 and g.phone_strike_choice_bonus:
		for e in _side_set_strike_effects(0):
			if str(e.get("condition", "")) == "used_character_bonus" and str(e.get("effect_type", "")) == "critical":
				return {"kind": "critical", "pool": "gauge", "max": 1, "per": false, "match": "o:critical",
					"label": "Critical", "unit": "Gauge", "prepaid": true}
	for e in _side_set_strike_effects(0):
		if not _set_strike_cond_ok(e, me, initiating):
			continue
		var et := str(e.get("effect_type", ""))
		var pay = e
		# (Akimo: a choice of paying gauge, life or nothing for Infusion: its gauge option is the
		# extra paid for with the strike card; the life option is an island button, see
		# _strike_options)
		if et == "choice":
			pay = null
			for o in e.get("choice", []):
				if o is Dictionary and str(o.get("effect_type", "")) == "gauge_for_effect":
					pay = o
					break
			if pay == null:
				continue
			et = "gauge_for_effect"
		if not et in ["gauge_for_effect", "force_for_effect"]:
			continue
		var x := _extra_of(pay, me)
		if not x.is_empty():
			if pay != e:
				x["via_choice"] = true
			return x
	return {}

# The extra a "pay gauge / force for an effect" ability gives the strike (see _strike_extra), or {}.
func _extra_of(e : Dictionary, me) -> Dictionary:
	var et := str(e.get("effect_type", ""))
	var pool := "gauge" if et == "gauge_for_effect" else "force"
	var mx := int(e.get("gauge_max" if pool == "gauge" else "force_max", 1))
	if mx < 1:
		return {}
	var per = e.get("per_gauge_effect" if pool == "gauge" else "per_force_effect")
	var ov = e.get("overall_effect")
	var per_unit : bool = per is Dictionary and not (ov is Dictionary)
	if not per_unit and not (ov is Dictionary):
		return {}
	# (all or nothing: enough to pay it all; per unit: at least one)
	var need := 1 if per_unit else mx
	if pool == "gauge" and me.gauge.size() < need:
		return {}
	if pool == "force" and int(me.get_available_force()) < need:
		return {}
	var ot := str((per if per_unit else ov).get("effect_type", ""))
	var kind := "critical" if ot == "critical" else ("infusion" if ot == "infused" else "ua")
	return {"kind": kind, "pool": pool, "max": mx, "per": per_unit,
		"match": ("p:" if per_unit else "o:") + ot,
		"label": {"critical": "Critical", "infusion": "Infusion", "ua": "UA"}[kind],
		"unit": "Gauge" if pool == "gauge" else "Force"}

# The set-strike ability effects of a side's character (its current side).
func _side_set_strike_effects(side : int) -> Array:
	var gw = game.game_wrapper
	var pid := Enums.PlayerId.PlayerId_Player if side == 0 else Enums.PlayerId.PlayerId_Opponent
	var deck : Dictionary = game.player_deck if side == 0 else game.opponent_deck
	var exceeded : bool = gw.is_player_exceeded(pid)
	var out : Array = []
	for e in deck.get("exceed_ability_effects" if exceeded and deck.has("exceed_ability_effects") else "ability_effects", []):
		if e is Dictionary and str(e.get("timing", "")) == "set_strike":
			out.append(e)
	return out

func _strike_pick_initiating() -> bool:
	var g = game
	return g.ui_sub_state in [g.UISubState.UISubState_SelectCards_StrikeCard,
			g.UISubState.UISubState_SelectCards_OpponentSetsFirst_StrikeCard]

# A set-strike ability's condition, as far as it can be told while the strike card is picked
# (false when it can't be told).
func _set_strike_cond_ok(e : Dictionary, me, initiating : bool) -> bool:
	match str(e.get("condition", "")):
		"", "is_not_critical":
			return true
		"is_not_infused":
			return not me.is_infused()
		"initiated_strike":
			return initiating
		"buddy_in_play":
			return me.is_buddy_in_play()
		"min_cards_in_hand":
			# (the strike card leaves the hand first)
			return me.hand.size() - maxi(1, game.selected_cards.size()) >= int(e.get("condition_amount", 1))
	return false

# Season 8: an action chosen, with the option to Infuse first (pay one Gauge).
func _infusion_pick() -> bool:
	var g = game
	if g.observer_mode or not GlobalSettings.phone_controls_active() or g.ui_state != g.UIState.UIState_SelectCards \
			or g.ui_sub_state != g.UISubState.UISubState_SelectCards_InfusionBeforeAction:
		return false
	# (not the action's own "Are you sure?" that may follow: see _auto_confirm_after_infuse)
	for c in g.current_action_menu_choices:
		var t := str(c.get("text", ""))
		if t == "OK" or t.ends_with("Without Infusing"):
			return true
	return false

# The island's O took the action (Infused or not): its "Are you sure you want to Prepare?" that
# follows would be a second confirmation, so it is confirmed right away.
func _auto_confirm_after_infuse() -> void:
	for i in range(3):
		await get_tree().process_frame
		var g = game
		if not str(g.action_menu.instructions_label.text).contains("Are you sure you want to"):
			continue
		var ch : Array = g.current_action_menu_choices
		for k in range(ch.size()):
			if str(ch[k].get("text", "")) == "Confirm":
				g.action_menu._on_choice_pressed(k)
				return

func _count_word(n : int) -> String:
	var words := ["zero", "one", "two", "three", "four", "five"]
	return words[n] if n >= 0 and n < words.size() else str(n)

func _prepay_amount(ex : Dictionary) -> int:
	if bool(ex.get("prepaid", false)):
		return int(ex.get("max", 1))
	var n := 0
	for c in _prepay:
		if not is_instance_valid(c):
			continue
		if str(ex.get("pool", "")) == "force" and c.get_parent() == game.get_hand_zone(true):
			var lc = game.game_wrapper.get_card_database().get_card(c.card_id)
			n += 2 if lc != null and str(lc.definition.get("type", "")) == "ultra" else 1
		else:
			n += 1
	return n

# A tap on a hand / gauge card while the strike card is picked: picks it (or unpicks it) to pay for
# the strike's extra. Returns true when it did.
func _prepay_tap(card) -> bool:
	if card == null or not is_instance_valid(card):
		return false
	var ex := _strike_extra()
	if ex.is_empty() or bool(ex.get("prepaid", false)):
		return false
	var g = game
	var in_gauge : bool = g.game_wrapper.is_card_in_gauge(Enums.PlayerId.PlayerId_Player, card.card_id)
	var in_hand : bool = card.get_parent() == g.get_hand_zone(true)
	if not in_gauge and not in_hand:
		return false
	var sel : Array = g.selected_cards
	if card in _prepay:
		_prepay.erase(card)
		_refresh_prepay()
		# (nothing picked to strike with: this card is the strike card now, green)
		return not (in_hand and sel.is_empty())
	if in_hand:
		if str(ex["pool"]) != "force" or sel.is_empty() or card in sel:
			return false # (the strike card itself, as usual)
		# A second copy of the strike card is the EX copy, as usual.
		var db = g.game_wrapper.get_card_database()
		var a = db.get_card(sel[0].card_id)
		var b = db.get_card(card.card_id)
		if sel.size() == 1 and a != null and b != null and str(a.definition.get("id", "")) == str(b.definition.get("id", "")) \
				and g.can_select_card(card):
			return false
	var adds := 1
	if str(ex["pool"]) == "force" and in_hand:
		var lca = g.game_wrapper.get_card_database().get_card(card.card_id)
		adds = 2 if lca != null and str(lca.definition.get("type", "")) == "ultra" else 1
	if bool(ex.get("per", false)) and _prepay_amount(ex) + adds > int(ex["max"]) and _prepay_amount(ex) > 0:
		return true # (up to its max)
	if _prepay_amount(ex) >= int(ex["max"]):
		if int(ex["max"]) == 1:
			_prepay.clear() # (one to pick: the new one takes its place)
		else:
			return true
	_prepay.append(card)
	_refresh_prepay()
	return true

func _refresh_prepay() -> void:
	_update_select_halos()
	_update_gauge_selection_outline()
	game._update_buttons(true)

func _update_prepay() -> void:
	var sch := _strike_choice_effect()
	if not sch.is_empty():
		_sopt_snap = {"sig": _choice_sig(sch.get("choice", [])), "default": _strike_default_seq(), "at": Time.get_ticks_msec()}
	var ex := _strike_extra()
	if not ex.is_empty():
		_prepay_snap = {"ex": ex, "cards": _prepay.duplicate()}
		_prepay_snap_at = Time.get_ticks_msec()
		return
	if _prepay.is_empty():
		return
	# (the pick is over: a strike set within a moment takes the picked cards, see _arm_prepay)
	if Time.get_ticks_msec() - _prepay_snap_at > 2500:
		_prepay.clear()
		_refresh_prepay()

# Your strike card is set (its event): what was picked answers the game's ask for the payment.
func _arm_prepay() -> void:
	if _prepay_snap.is_empty() or Time.get_ticks_msec() - _prepay_snap_at > 3000:
		return
	var ex : Dictionary = _prepay_snap["ex"]
	if bool(ex.get("prepaid", false)):
		_prepay.clear()
		_refresh_prepay()
		_prepay_snap = {}
		_prepay_armed = {}
		_strike_look = {"kind": "critical", "symbol": "critical", "text": "STRIKE"}
		return
	var ids : Array = []
	for c in _prepay_snap["cards"]:
		if is_instance_valid(c):
			ids.append(int(c.card_id))
	var amt := 0
	for c in _prepay_snap["cards"]:
		if is_instance_valid(c):
			amt += 1
	_prepay = []
	for c in _prepay_snap["cards"]:
		if is_instance_valid(c):
			_prepay.append(c) # (still shown until paid)
	var paid : bool = amt > 0 and (bool(ex.get("per", false)) or _prepay_amount(ex) >= int(ex["max"]))
	_prepay.clear()
	_refresh_prepay()
	_prepay_snap = {}
	_prepay_armed = ex.duplicate()
	_prepay_armed["ids"] = ids if paid else []
	_strike_look = {}
	if paid:
		match str(ex["kind"]):
			"critical": _strike_look = {"kind": "critical", "symbol": "critical", "text": "STRIKE"}
			"infusion": _strike_look = {"kind": "infusion", "symbol": "infusion", "text": "STRIKE"}
			_: _strike_look = {"kind": "ua", "symbol": "", "text": "UA STRIKE"}

# ---- Strike options: abilities chosen while the strike card is picked ------------------------------
# Characters whose ability is a choice made when the attack is set (Iaquis / Sagat: set face-up,
# Mole Knight: move to Burrow, Plague Knight: discard random cards for their effects, Taisei: spend
# Life for Power, Tournelouse: seal a Transformation, Akimo: 2 Life to Infuse) get a button per option
# in the island, between X and O: it strikes with that option. O strikes without (Akimo: Infused with
# the picked gauge, if any). The game's own ask is answered with it once the strike is set.
var _sopt_btns : Array = []
var _sopt_n : int = 0 # (how many option buttons are up)
var _sopt_key : String = ""
var _sopt_snap : Dictionary = {}     # the pick's options (kept a moment after it ends)
var _sopt_pressed : Dictionary = {}  # the option button pressed: {"seq", "look", "at"}
var _choice_armed : Dictionary = {}  # {"sig", "queue"}: answers to the game's ask(s)

# The set-strike "choice" ability of your character, when it applies to this strike ({} if none).
func _strike_choice_effect() -> Dictionary:
	var g = game
	if g.observer_mode or not GlobalSettings.phone_controls_active() or not (_is_strike_pick() or _ws_pending_live()):
		return {}
	var gw = g.game_wrapper
	if gw == null or gw.current_game == null:
		return {}
	var me = gw._get_player(Enums.PlayerId.PlayerId_Player)
	for e in _side_set_strike_effects(0):
		if str(e.get("effect_type", "")) == "choice" and _set_strike_cond_ok(e, me, _strike_pick_initiating()):
			return e
	return {}

func _choice_sig(choices) -> String:
	var parts : Array = []
	if choices is Array:
		for c in choices:
			parts.append(str(c.get("effect_type", "")) if c is Dictionary else "?")
	return "|".join(parts)

func _index_of_type(choices : Array, t : String) -> int:
	for i in range(choices.size()):
		if choices[i] is Dictionary and str(choices[i].get("effect_type", "")) == t:
			return i
	return -1

# The island buttons for it: [{text, seq (the answers, in order), look}].
func _strike_options() -> Array:
	var act := _strike_action_option()
	if not act.is_empty():
		return [act]
	var ch := _strike_choice_effect()
	if ch.is_empty():
		return []
	var me = game.game_wrapper._get_player(Enums.PlayerId.PlayerId_Player)
	var choices : Array = ch.get("choice", [])
	var left_in_hand : int = me.hand.size() - maxi(1, game.selected_cards.size())
	match _side_deck_id(0):
		"akimo":
			var li := _index_of_type(choices, "spend_life")
			if li >= 0 and me.can_spend_life(2):
				return [{"text": "2 Life", "seq": [li], "look": "infusion"}]
		"iaquis", "sagat":
			return [{"text": "Set face-up", "seq": [0], "look": "ua"}]
		"mole":
			return [{"text": "Gain \"Before: move to Burrow\"", "seq": [0], "look": "ua"}]
		"plague":
			var c0 : Dictionary = choices[0]
			if c0.get("and") is Dictionary and str(c0["and"].get("effect_type", "")) == "choice":
				var nested : Array = c0["and"].get("choice", [])
				var out : Array = [{"text": "Discard 1 random card, gain its effects", "seq": [0, _index_of_type(nested, "pass")], "look": "ua"}]
				if left_in_hand >= 2:
					out.append({"text": "Discard 2 random cards, gain their effects", "seq": [0, 0], "look": "ua"})
				return out
			return [{"text": "Discard 1 random card, gain its effects", "seq": [0], "look": "ua"}]
		"taisei":
			var t_out : Array = []
			for i in range(choices.size()):
				var tc = choices[i]
				if tc is Dictionary and str(tc.get("effect_type", "")) == "spend_life" and me.can_spend_life(int(tc.get("amount", 1))):
					var amt := int(tc.get("amount", 1))
					t_out.append({"text": "Spend %d life, +%d Power" % [amt, amt], "seq": [i], "look": "ua"})
			return t_out
		"tournelouse":
			if me.transforms.is_empty():
				return []
			return [{"text": "Seal a Transformation, +2 Power", "seq": [_index_of_type(choices, "seal_transform_for_powerup")], "look": "ua"},
				{"text": "Seal a Transformation, +2 Armor", "seq": [_index_of_type(choices, "seal_transform_for_armorup")], "look": "ua"}]
	return []

# ---- A character action that is a strike, as a button in the strike pick ----------------------------
# Characters whose action is a strike with a bonus (Giovanna, Seth, Hilda...): choosing a strike
# card on your turn gets a button between X and O with the bonus ("Gain Hit: draw 1"): it strikes
# with the picked card (or the wild swing) through the action, paying its cost first. O makes a
# plain strike. (Actions that move first, like Baiken's pull, stay on the action button.)
const STRIKE_ACTION_AS_OPTION := true
# Per character, [front, exceeded]: the button's text ("" leaves the action off the strike pick).
const STRIKE_ACTION_TEXT := {
	"giovanna": ["Gain Hit: draw 1", "+1 Power, gain Hit: draw 2"],
	"byakuya": ["Discard Web Trap in their space: +2 Power, +2 Speed", "+1 Power"],
	"chaos": ["Place your attack in any space", ""],
	"enkidu": ["", "Seal Three Precept Strike from Gauge: +2 Power, +1 Speed"],
	"gordeau": ["Gain Hit: opponent discards 1 card", ""],
	"hilda": ["Normals: +1 Range, -1 Power", ""],
	"londrekia": ["Spend all Gauge for its bonuses", "+2 Power, +1 Speed, ignore Guard and Armor"],
	"nanase": ["-1 Power, -1 Speed, gain Hit: gain Advantage", "Opponent +1 Power: +2 Power or gain Hit: gain Advantage"],
	"orie": ["Specials/Ultras: +2 Armor", "Gain Hit: printed Power is your top discard's"],
	"phonon": ["+2 Power (+1 if your last turn was a strike)", "+2 Power"],
	"seth": ["+1 Speed, no stun, non-lethal", "+2 Speed, no stun, non-lethal"],
	"vatista": ["+1 to Push/Pull and Draw effects", "+2 to Push/Pull, Advance/Retreat and Draw effects"],
	"waldstein": ["Gain Hit: Push or Pull 1", "+2 Power, +2 Guard, gain Cleanup: Seal this"],
}
# (effects an action may have before its strike that ask nothing of you)
const STRIKE_ACTION_SILENT_PREFIX := ["set_used_character_bonus", "spend_all_gauge_and_save_amount"]
var _act_strike_at : int = -100000 # (when the button was used: the strike gets the UA look)

func _action_strike_recent() -> bool:
	return Time.get_ticks_msec() - _act_strike_at < 60000

# Your strike is set: one through the action button has the UA look (with Critical: both).
func _arm_action_strike_look() -> void:
	if not _action_strike_recent():
		return
	_act_strike_at = -100000
	if not _strike_look.is_empty() and str(_strike_look.get("kind", "")) == "critical":
		_strike_look["text"] = "UA STRIKE"
	else:
		_strike_look = {"kind": "ua", "symbol": "", "text": "UA STRIKE"}

# The strike pick's action button: {text, action (its index), look}; {} for none.
func _strike_action_option() -> Dictionary:
	if not STRIKE_ACTION_AS_OPTION:
		return {}
	var g = game
	if g.observer_mode or not GlobalSettings.phone_controls_active() or not (_is_strike_pick() or _ws_pending_live()):
		return {}
	if g.ui_sub_state != g.UISubState.UISubState_SelectCards_StrikeCard or g.phone_strike_choice_pass >= 0:
		return {}
	var gw = g.game_wrapper
	if gw == null or gw.current_game == null or gw.get_active_player() != Enums.PlayerId.PlayerId_Player:
		return {}
	var texts = STRIKE_ACTION_TEXT.get(_side_deck_id(0))
	if not (texts is Array):
		return {}
	var exceeded : bool = gw.is_player_exceeded(Enums.PlayerId.PlayerId_Player)
	var text := str(texts[1 if exceeded else 0])
	if text == "":
		return {}
	for i in range(gw.get_player_character_action_count(Enums.PlayerId.PlayerId_Player)):
		# (the strike isn't set yet: the game is still at the turn's action, so the action can
		# still be taken instead; not so for a strike the action itself started)
		if not gw.can_do_character_action(Enums.PlayerId.PlayerId_Player, i):
			continue
		var ca = gw.get_player_character_action(Enums.PlayerId.PlayerId_Player, i)
		var eff = ca.get("effect", {})
		while eff is Dictionary and str(eff.get("effect_type", "")) in STRIKE_ACTION_SILENT_PREFIX:
			eff = eff.get("and", {})
		if not (eff is Dictionary) or str(eff.get("effect_type", "")) != "strike" or eff.has("and"):
			continue
		var cost := ""
		if int(ca.get("gauge_cost", 0)) > 0:
			cost = " (%d Gauge)" % int(ca["gauge_cost"])
		elif int(ca.get("force_cost", 0)) > 0:
			cost = " (%d Force)" % int(ca["force_cost"])
		return {"text": text + cost, "action": i, "look": "ua"}
	return {}

# The button: the strike goes through the action, with the card(s) picked (or the wild swing).
func _strike_action_pressed(action_idx : int) -> void:
	var g = game
	var wild := _ws_pending_live()
	var picked : Array = []
	for c in g.selected_cards:
		if is_instance_valid(c) and g.game_wrapper.is_card_in_hand(Enums.PlayerId.PlayerId_Player, c.card_id):
			picked.append(c.card_id)
	if picked.is_empty() and not wild:
		return # (pick a card first, as for O)
	_act_strike_at = Time.get_ticks_msec()
	_ws_pending = false
	if strike_stage != null:
		strike_stage.hold_mini_for_action(3.0)
	var ca = g.game_wrapper.get_player_character_action(Enums.PlayerId.PlayerId_Player, action_idx)
	var free : bool = int(ca.get("force_cost", 0)) == 0 and int(ca.get("gauge_cost", 0)) == 0
	if free and not picked.is_empty() and str(ca.get("shortcut_effect_type", "")) == "strike":
		g.close_popout()
		g._on_shortcut_character_action_pressed(action_idx) # strikes with the picked card(s)
		return
	# Back to the turn's action, then the action (its cost first), then the picked card.
	g.deselect_all_cards()
	g.close_popout()
	g.change_ui_state(g.UIState.UIState_PickTurnAction, g.UISubState.UISubState_None)
	g._update_buttons()
	_strike_with_action(action_idx, picked, wild)

# What O answers: Pass (Akimo: her gauge option when the gauge for it is picked; Plague Knight
# exceeded: Pass at the first ask).
func _strike_default_seq() -> Array:
	var ch := _strike_choice_effect()
	if ch.is_empty():
		return []
	var choices : Array = ch.get("choice", [])
	if _side_deck_id(0) == "akimo":
		var sx := _strike_extra()
		if not sx.is_empty() and _prepay_amount(sx) >= int(sx["max"]):
			return [_index_of_type(choices, "gauge_for_effect")]
	var pi := _index_of_type(choices, "pass")
	return [pi] if pi >= 0 else []

# Added to the island's label for them.
func _strike_options_label() -> String:
	var ch := _strike_choice_effect()
	if ch.is_empty():
		return ""
	match _side_deck_id(0):
		"akimo":
			return "Spend 1 Gauge or 2 Life to Infuse"
		"iaquis", "sagat":
			var c0 = ch.get("choice", [])[0]
			if c0 is Dictionary and c0.get("and") is Dictionary:
				var re := RegEx.create_from_string("\\[[^\\]]*\\]")
				var fx := re.sub(str(GameStrings.get_effect_text(c0["and"], false, true, true, "", true)), "", true).strip_edges().trim_suffix(".")
				return "Set face-up for %s" % fx
			return "Set face-up"
	return ""

func _update_strike_opt_buttons(green_on : bool, want : bool) -> void:
	var opts : Array = _strike_options() if want and _range_rows == 0 and not _choice_mode else []
	var key := JSON.stringify(opts) + "|" + str(green_on) + "|" + str(island_rect.size)
	if key == _sopt_key:
		return
	_sopt_key = key
	while _sopt_btns.size() < opts.size():
		var nb := _island_button("", _CHOICE_COLORS[0])
		var ref_b : Button = nb
		nb.pressed.connect(func(): _strike_option_pressed(int(ref_b.get_meta("opt_i", -1))))
		island_root.add_child(nb)
		island_root.move_child(nb, island_root.get_child_count() - 3) # (under the tab and the sparkle)
		_sopt_btns.append(nb)
	_sopt_n = opts.size()
	if _sopt_n > 0:
		var cw := island_rect.size.x / float(_sopt_n + 2)
		for k in range(_sopt_n):
			var b : Button = _sopt_btns[k]
			b.set_meta("opt_i", k)
			_set_choice_button(b, str(opts[k]["text"]), cw - 3.0, island_rect.size.y,
					_CHOICE_COLORS[(k + 2) % _CHOICE_COLORS.size()], not green_on)
			# (darkened like O until a strike card is picked)
			b.modulate = Color.WHITE if green_on else Color(0.5, 0.5, 0.5, 1.0)
	_apply_island()

# An option button: strikes with that option (as O does, the option answered once it's set).
func _strike_option_pressed(i : int) -> void:
	var opts := _strike_options()
	if i < 0 or i >= opts.size():
		return
	if opts[i].has("action"):
		_strike_action_pressed(int(opts[i]["action"]))
		return
	_sopt_pressed = {"seq": opts[i]["seq"], "look": str(opts[i].get("look", "ua")), "at": Time.get_ticks_msec()}
	_island_press(true)

# Your strike is set (its event): the option picked (or O's) answers the game's ask(s).
func _arm_strike_options() -> void:
	var now := Time.get_ticks_msec()
	if _sopt_snap.is_empty() or now - int(_sopt_snap.get("at", -100000)) > 3000:
		_sopt_pressed = {}
		return
	var seq : Array = _sopt_snap["default"]
	if not _sopt_pressed.is_empty() and now - int(_sopt_pressed["at"]) < 3000:
		seq = _sopt_pressed["seq"]
		var look := str(_sopt_pressed["look"])
		if not _strike_look.is_empty() and str(_strike_look.get("kind", "")) == "critical":
			_strike_look["text"] = "UA STRIKE" # (Critical and the option: both)
		elif look == "infusion":
			_strike_look = {"kind": "infusion", "symbol": "infusion", "text": "STRIKE"}
		else:
			_strike_look = {"kind": "ua", "symbol": "", "text": "UA STRIKE"}
	_choice_armed = {"sig": _sopt_snap["sig"], "queue": seq.duplicate()}
	_sopt_snap = {}
	_sopt_pressed = {}

# Game: the game asks you to choose an effect. When it's the strike's option, its answer; else -1.
func take_strike_choice(di) -> int:
	if _choice_armed.is_empty() or di == null or not (di.choice is Array):
		return -1
	if _choice_sig(di.choice) != str(_choice_armed["sig"]):
		return -1
	var q : Array = _choice_armed["queue"]
	if q.is_empty():
		_choice_armed = {}
		return -1
	var idx := int(q.pop_front())
	if q.is_empty():
		_choice_armed = {}
	return idx if idx >= 0 and idx < di.choice.size() else -1

# StrikeStage: your strike, as it is set, is paid up for Critical with a Gauge card (it goes through
# the centre first).
func critical_gauge_ids() -> Array:
	if str(_prepay_armed.get("kind", "")) != "critical":
		return []
	return (_prepay_armed.get("ids", []) as Array).duplicate()

# ... and those Gauge cards have finished their trip (through the centre to the discard pile).
func critical_gauge_gone(ids : Array) -> bool:
	for cid in ids:
		var c = game.find_card_on_board(int(cid))
		if c == null:
			continue
		# (landed: in its new area, its flight over)
		if c.get_parent() == game.get_node_or_null("AllCards/PlayerGauge") \
				or c.state != CardBase.CardState.CardState_Discarded:
			return false
	return true

# StrikeStage: the look of a side's strike banner (your strike, paid up for its extra); {} plain.
func strike_banner_look(side : int) -> Dictionary:
	return _strike_look if side == 0 else {}

# A side's character is Infused (Season 8): their banners are in the Infusion look.
func side_infused(side : int) -> bool:
	var gw = game.game_wrapper
	if gw == null or gw.current_game == null:
		return false
	var pl = gw._get_player(Enums.PlayerId.PlayerId_Player if side == 0 else Enums.PlayerId.PlayerId_Opponent)
	return pl != null and pl.has_method("is_infused") and pl.is_infused()

# Game: the game asks you to pay gauge / force for an effect. When it's the extra paid for with
# the strike card (Critical...), the cards to pay with ([] to pass); null to ask as usual.
func take_strike_prepay(effect, pool : String):
	if _prepay_armed.is_empty() or not (effect is Dictionary):
		return null
	var ov = effect.get("overall_effect")
	var per = effect.get("per_gauge_effect" if pool == "gauge" else "per_force_effect")
	var key := ""
	if ov is Dictionary:
		key = "o:" + str(ov.get("effect_type", ""))
	elif per is Dictionary:
		key = "p:" + str(per.get("effect_type", ""))
	if key != str(_prepay_armed["match"]) or pool != str(_prepay_armed["pool"]):
		return null
	var ids : Array = _prepay_armed["ids"]
	_prepay_armed = {}
	var gw = game.game_wrapper
	for id in ids:
		var ok : bool = gw.is_card_in_gauge(Enums.PlayerId.PlayerId_Player, id)
		if not ok and pool == "force":
			var c = game.find_card_on_board(id)
			ok = c != null and c.get_parent() == game.get_hand_zone(true)
		if not ok:
			return null # (a picked card is gone, e.g. spent on the attack's own cost: ask as usual)
	return ids

# ---- Small action banner while the island waits for an action's confirmation ------------------
var _confirm_re : RegEx
var _change_count : int = 0 # the last Change Cards count shown (for its action banner)

func _update_confirm_banner(confirming : bool) -> void:
	if strike_stage == null:
		return
	var word := ""
	var word_sym := ""   # (a symbol beside the word: the strike's extra, Infusion)
	var word_lit := false
	# (whose action it is: lettered in that player's color. Your own confirmations, unless it's a
	# move of the opponent's.)
	var word_side := 0
	if confirming:
		var g = game
		if _confirm_re == null:
			_confirm_re = RegEx.new()
			_confirm_re.compile("\\[[^\\]]*\\]")
		var instr : String = _confirm_re.sub(str(g.action_menu.instructions_label.text), "", true).strip_edges()
		const ASK := "Are you sure you want to "
		var selecting : bool = g.ui_state == g.UIState.UIState_SelectCards
		var force_word := _strike_force_banner() if selecting else ""
		var move_word := _effect_move_banner()
		if instr.begins_with(ASK):
			var asked : String = instr.substr(ASK.length()).trim_suffix("?").strip_edges()
			# (a character action with nothing to pay: confirmed with its own banner word)
			word = UNIQUE_ACTION_BANNER if _is_character_action_name(asked) else asked.to_upper()
		elif _is_reading_choice(g.game_wrapper.get_decision_info()) or not _range_picks().is_empty():
			# Choices made with the island's buttons (the opponent's Reading named a card in your
			# hand; naming a Range): SELECT, a reminder to look at the island.
			word = "SELECT"
		elif selecting and g.game_wrapper.get_game_state() == Enums.GameState.GameState_DiscardDownToMax:
			# Discarding down to the hand size: how many are picked so far. (Confirmed, it grows into
			# the HAND LIMIT banner as the cards go.)
			var need_d := int(g.select_card_require_min)
			word = "DISCARD (%d/%d)" % [mini(g.selected_cards.size(), need_d), need_d]
		elif selecting and g.ui_sub_state == g.UISubState.UISubState_SelectCards_Mulligan:
			# The start of the match: choosing cards to mulligan. (Confirmed with cards, it grows into
			# the MULLIGAN banner as they go; passed, it fades.)
			word = "MULLIGAN"
		elif selecting and _is_critical_gauge_choice():
			# Season 3: picking the gauge to pay for Critical. (Confirmed, it grows into the
			# CRITICAL banner as the gauge goes: see _banner_ahead.)
			word = "CRITICAL"
		elif selecting and g.ui_sub_state == g.UISubState.UISubState_SelectCards_CharacterAction_Force:
			# Paying a character action's force cost.
			var need_f := int(g.select_card_require_force)
			word = "PAY %d/%d FORCE" % [mini(int(g.get_force_in_selected_cards()), need_f), need_f]
		elif selecting and g.ui_sub_state == g.UISubState.UISubState_SelectCards_CharacterAction_Gauge:
			# Paying a character action's gauge cost.
			var need_g := int(g.select_card_require_min)
			word = "PAY %d/%d GAUGE" % [mini(int(g.get_gauge_generated()), need_g), need_g]
		elif selecting and g.ui_sub_state == g.UISubState.UISubState_SelectCards_InfusionBeforeAction:
			# Season 8: the action chosen, with the option to Infuse first ("PREPARE (0/1)", the
			# Infusion symbol lighting up once the gauge for it is picked).
			var inf_paid := mini(g.selected_cards.size(), 1)
			word = "%s (%d/1)" % [str(g.infusion_decision_return_tag).to_upper(), inf_paid]
			word_sym = "infusion"
			word_lit = inf_paid >= 1
		elif force_word != "":
			word = force_word
		elif move_word != "":
			word = move_word
			word_side = _effect_move_side
		elif selecting and g.ui_sub_state == g.UISubState.UISubState_SelectCards_PlayBoost:
			word = "BOOST"
		elif selecting and g.ui_sub_state == g.UISubState.UISubState_SelectCards_MoveActionGenerateForce:
			# Paying for a move: how many spaces.
			var here : int = g.game_wrapper.get_player_location(Enums.PlayerId.PlayerId_Player)
			word = "MOVE %d" % absi(int(g.selected_arena_location) - here)
		elif selecting and g.ui_sub_state == g.UISubState.UISubState_SelectCards_ForceForChange:
			# Changing cards: how many will be drawn, as cards / gauge are (de)selected.
			_change_count = int(g.get_force_in_selected_cards())
			word = "CHANGE CARDS %d" % _change_count
		elif selecting and g.ui_sub_state == g.UISubState.UISubState_SelectCards_StrikeGauge:
			# Paying gauge for an attack (an Ultra): how much is paid so far. (After it is confirmed,
			# the banner stays until the spent gauge has gone through the center: StrikeStage.)
			# An Ultra wild swung: it can be validated (paid for) or passed (another wild swing).
			var paid := mini(int(g.get_gauge_generated()), int(g.select_card_require_min))
			if _is_cost_wild():
				word = "VALIDATE (%d/%d) OR PASS" % [paid, int(g.select_card_require_min)]
			else:
				word = "PAY %d/%d GAUGE" % [paid, int(g.select_card_require_min)]
		elif selecting and g.ui_sub_state == g.UISubState.UISubState_SelectCards_Exceed:
			# Exceeding: grows into the EXCEED (Season 5: OVERDRIVE) banner once confirmed.
			word = _exceed_word(0)
		elif (_strike_prompt_up or (selecting and g.ui_sub_state in [g.UISubState.UISubState_SelectCards_StrikeCard,
				g.UISubState.UISubState_SelectCards_StrikeCard_FromGauge, g.UISubState.UISubState_SelectCards_StrikeCard_FromSealed])) \
				and not strike_stage.strike_banner_held():
			# Starting a strike (e.g. the blue area tapped): STRIKE until the card is set (it then
			# grows into the held STRIKE banner).
			word = "EX STRIKE" if selecting and g.selected_cards.size() >= 2 else "STRIKE"
			if _ws_pending_live() or (_strike_prompt_up and _ws_prompt):
				word = "STRIKE (WILD SWING)"
			# What the strike can be paid up for when set (Critical, Infusion, a UA): its symbol, grey
			# until it's paid, and how much of it is picked ("STRIKE (0/1)").
			var sx := _strike_extra()
			if sx.is_empty() and not _strike_options().is_empty():
				word_sym = "ua" # (what the options add: UA, grey until one is used)
			if not sx.is_empty():
				var paid_x := mini(_prepay_amount(sx), int(sx["max"]))
				word = word.replace(" (WILD SWING)", "") + " " + _extra_count_text(sx, paid_x)
				word_lit = paid_x >= (1 if bool(sx.get("per", false)) else int(sx["max"]))
				word_sym = str(sx["kind"])
		elif selecting and g.ui_sub_state in [g.UISubState.UISubState_SelectCards_StrikeResponseCard,
				g.UISubState.UISubState_SelectCards_OpponentSetsFirst_StrikeResponseCard] \
				and not _strike_extra().is_empty():
			# Responding, with an ability paid for as the card is set (Remiliss: 3 Force for EX): its
			# symbol and how much of it is picked, "(0/3)" ("(0/3 Max)" when paid per unit).
			var rx := _strike_extra()
			var paid_r := mini(_prepay_amount(rx), int(rx["max"]))
			word = _extra_count_text(rx, paid_r)
			word_lit = paid_r >= (1 if bool(rx.get("per", false)) else int(rx["max"]))
			word_sym = str(rx["kind"])
		elif _is_effect_choice() and _is_seal_choice():
			# Cards to seal for an effect: grows into the SEAL banner as they go.
			word = SEAL_BANNER
		elif _my_boost_resolving() or _is_effect_choice():
			# Any other choice an effect asks of you (your boost waiting for a decision, an effect's
			# options, cards to pick for it...).
			word = "SELECT"
	strike_stage.set_mini_banner(word, word_side, word_sym, word_lit)

# "(1/3)" for an extra paid all at once; "(1/3 Max)" for one paid per unit, up to its max.
# The strike's extra is paid with what's picked (a response then gets a banner of its own).
func _extra_paid_now() -> bool:
	var x := _strike_extra()
	if x.is_empty():
		return false
	var amt := _prepay_amount(x)
	return amt >= (1 if bool(x.get("per", false)) else int(x["max"]))

func _extra_count_text(x : Dictionary, paid : int) -> String:
	if bool(x.get("per", false)):
		return "(%d/%d Max)" % [paid, int(x["max"])]
	return "(%d/%d)" % [paid, int(x["max"])]

# Choosing gauge to spend on Critical (a Season 3 character's "pay 1 Gauge when you set your
# attack" ability).
func _is_critical_gauge_choice() -> bool:
	var g = game
	if g.ui_state != g.UIState.UIState_SelectCards or g.ui_sub_state != g.UISubState.UISubState_SelectCards_GaugeForEffect:
		return false
	var di = g.game_wrapper.get_decision_info()
	if di == null or not (di.effect is Dictionary):
		return false
	var overall = di.effect.get("overall_effect")
	return overall is Dictionary and str(overall.get("effect_type", "")) == "critical"

# One of your character actions' names ("Character Action" when it has none), as the game puts it
# in its "Are you sure you want to ...?" confirmation.
func _is_character_action_name(asked : String) -> bool:
	var gw = game.game_wrapper
	var a := asked.strip_edges().to_lower()
	if a == "character action":
		return true
	for i in range(gw.get_player_character_action_count(Enums.PlayerId.PlayerId_Player)):
		var ca = gw.get_player_character_action(Enums.PlayerId.PlayerId_Player, i)
		if ca is Dictionary and str(ca.get("action_name", "Character Action")).strip_edges().to_lower() == a:
			return true
	return false

# A decision an effect asks of you (not a turn action, a strike card, a payment with its own
# banner, a mulligan or discarding down to your hand size): its pre-confirmation banner is SELECT.
func _is_effect_choice() -> bool:
	var g = game
	var U = g.UISubState
	if g.observer_mode:
		return false
	if g.ui_state == g.UIState.UIState_MakeChoice:
		return true
	if g.ui_state == g.UIState.UIState_SelectArenaLocation:
		return g.ui_sub_state == U.UISubState_SelectArena_EffectChoice
	if g.ui_state != g.UIState.UIState_SelectCards:
		return false
	if g.game_wrapper.get_game_state() == Enums.GameState.GameState_DiscardDownToMax:
		return false
	return not g.ui_sub_state in [U.UISubState_None, U.UISubState_SelectCards_PlayBoost,
			U.UISubState_SelectCards_MoveActionGenerateForce, U.UISubState_SelectCards_ForceForChange,
			U.UISubState_SelectCards_Exceed, U.UISubState_SelectCards_Mulligan,
			U.UISubState_SelectCards_StrikeForce, U.UISubState_SelectCards_StrikeGauge,
			U.UISubState_SelectCards_StrikeCard, U.UISubState_SelectCards_StrikeCard_FromGauge,
			U.UISubState_SelectCards_StrikeCard_FromSealed, U.UISubState_SelectCards_StrikeResponseCard,
			U.UISubState_SelectCards_OpponentSetsFirst_StrikeCard,
			U.UISubState_SelectCards_OpponentSetsFirst_StrikeResponseCard,
			U.UISubState_SelectCards_CharacterAction_Force, U.UISubState_SelectCards_CharacterAction_Gauge,
			U.UISubState_SelectCards_ForceForBoost, U.UISubState_SelectCards_GaugeForBoost,
			U.UISubState_SelectCards_InfusionBeforeAction, U.UISubState_SelectCards_BoostCancel]

# During a strike, paying a set amount of force (an attack's force cost, or an effect's "spend X
# force"): "PAY 0/X FORCE" when it must be paid, "PAY FORCE (0/X) OR PASS" when it can be passed
# (the count follows the cards selected). "" otherwise.
func _strike_force_banner() -> String:
	var g = game
	if g.ui_state != g.UIState.UIState_SelectCards or not g.game_wrapper.has_active_strike():
		return ""
	var need := 0
	var required := true
	if g.ui_sub_state == g.UISubState.UISubState_SelectCards_ForceForArmor:
		return "PAY FORCE OR PASS" # (force to block: any amount, or none)
	if g.ui_sub_state == g.UISubState.UISubState_SelectCards_StrikeForce:
		need = int(g.select_card_require_force)
		required = not _is_cost_wild() # (a wild swing allowed instead: it can be passed)
	elif g.ui_sub_state == g.UISubState.UISubState_SelectCards_ForceForEffect:
		need = int(g.select_card_up_to_force)
		required = not g.instructions_cancel_allowed
	else:
		return ""
	if need <= 0:
		return ""
	var paid := mini(int(g.get_force_in_selected_cards()), need)
	if required:
		return "PAY %d/%d FORCE" % [paid, need]
	return "PAY FORCE (%d/%d) OR PASS" % [paid, need]

# A move chosen during an effect (an option list of moves, or a space to tap): "MOVE <name>", with
# the name of whoever is being moved. "" otherwise (your own Move action has its own banner).
func _effect_move_banner() -> String:
	var g = game
	var moves_opp := false
	var mcm := _move_choice_map()
	if not mcm.is_empty():
		moves_opp = bool(mcm.get("moves_opponent", false))
	elif g.ui_state == g.UIState.UIState_SelectArenaLocation and g.ui_sub_state == g.UISubState.UISubState_SelectArena_EffectChoice:
		var di = g.game_wrapper.get_decision_info()
		var et := str(di.effect_type) if di != null else ""
		if et in [StrikeEffects.PushOrPullToSpace, StrikeEffects.PullToSpaceAndGainPower]:
			moves_opp = true
		elif et != StrikeEffects.MoveToSpace:
			return ""
	else:
		return ""
	_effect_move_side = 1 if moves_opp else 0
	var nm := _ref_player_name(not moves_opp).strip_edges()
	return ("MOVE %s" % nm).to_upper() if nm != "" else "MOVE"

var _effect_move_side : int = 0 # (whose move _effect_move_banner last named: 0 you, 1 the opponent)

# True while one of your boosts is being played / resolving (its card still in the strike area).
func _my_boost_resolving() -> bool:
	var striking = game.get_node_or_null("AllCards/Striking")
	for c in _hidden_boost_cards:
		if is_instance_valid(c) and c.get_parent() == striking and int(c.get_meta("phone_boost_side", -1)) == 0:
			return true
	return false

# A boost card still on its way into its boost box (or its event / banner still to come).
func boost_card_arriving() -> bool:
	for c in _hidden_boost_cards:
		if is_instance_valid(c) and (c.has_meta("phone_boost_flying") or c.has_meta("phone_center_wait") \
				or c.has_meta("phone_center_hold")):
			return true
	if action_banner_up and current_action_banner == "BOOST":
		return true
	for ev in game.events_ahead:
		if ev is Dictionary and ev.get("event_type", -1) == Enums.EventType.EventType_Boost_Played:
			return true
	return false

# ---- Drawing order safety net ---------------------------------------------------------------
# Cards are raised over everything while they fly (to a zone, to the screen center) and while a
# hand card grows / shrinks. A card that has come to rest (in a hand, gauge, deck, discard pile or
# boost area) is put back in its zone's drawing order if it was left raised, so it can never sit
# over the reference windows (z 30). Checked a few times a second.
var _z_sweep_t : float = 0.0
const RESTING_STATES := [CardBase.CardState.CardState_InHand, CardBase.CardState.CardState_InGauge,
		CardBase.CardState.CardState_InDeck, CardBase.CardState.CardState_Discarded, CardBase.CardState.CardState_InBoost]
const MOVING_STATES := [CardBase.CardState.CardState_Focusing, CardBase.CardState.CardState_Unfocusing,
		CardBase.CardState.CardState_DrawingToHand]

func _sweep_card_z(delta : float) -> void:
	_z_sweep_t += delta
	if _z_sweep_t < 0.4:
		return
	_z_sweep_t = 0.0
	var all_cards = game.get_node_or_null("AllCards")
	if all_cards == null:
		return
	for zone in all_cards.get_children():
		if not zone is Node2D:
			continue
		var any_moving := false
		for c in zone.get_children():
			if not c is CardBase:
				continue
			if c.state in MOVING_STATES:
				any_moving = true
			if c.z_as_relative or not (c.state in RESTING_STATES):
				continue
			if c.has_meta("phone_center_hold") or c.has_meta("phone_center_wait"):
				continue
			if c.z_index == CardBase.PHONE_ZONE_FLIGHT_Z or c.z_index == CENTER_STOP_Z or c.z_index == CardBase.PHONE_UNFOCUS_Z:
				c.z_as_relative = true
				c.z_index = 0
		# (a hand left raised for a grow / shrink animation that is over)
		if not any_moving and int(zone.get_meta("phone_anim_raise", 0)) > 0 and zone.has_meta("phone_raise_orig"):
			var orig : Array = zone.get_meta("phone_raise_orig")
			zone.z_as_relative = orig[0]
			zone.z_index = orig[1]
			zone.remove_meta("phone_raise_orig")
			zone.set_meta("phone_anim_raise", 0)

# ---- Boosts being played: not shown over the characters -----------------------------------
# The boosted card is kept out of sight while it is played; an instant (immediate) boost's text
# shows at the top of its player's boost window until it has resolved.
var _hidden_boost_cards : Array = []
var _resolving_boost : Array = [null, null]

func boost_card_played(card, is_player : bool, facedown = false) -> void:
	facedown = facedown == true # (the event sends null for a normal, face-up boost)
	if card == null or not is_instance_valid(card):
		return
	card.set_meta("phone_boost_hidden", true)
	# It flies into its player's boost box (instead of to the strike area), shrinking as cards
	# do on their way to the discard pile / gauge, and is hidden once it arrives.
	var zone = game.get_node_or_null("PlayerBoostZone" if is_player else "OpponentBoostZone")
	var om = zone.get_node_or_null("OuterMargin") if zone != null else null
	if om != null and card.state == CardBase.CardState.CardState_Discarding:
		card.target_pos = om.get_global_rect().get_center()
		card.target_scale = CardBase.phone_discard_scale
		card.resting_scale = card.target_scale
		card.card_features.visible = true
		card.set_meta("phone_boost_flying", true)
		# Like any card going to an area: by way of the screen center (both players' boosts).
		if USE_CENTER_STOP_FLIGHTS:
			_fly_via_center(card, card.return_state, CardBase.phone_discard_scale, is_player)
	else:
		card.card_features.visible = false
	if not card in _hidden_boost_cards:
		_hidden_boost_cards.append(card)
	# Its text shows in the boost box as soon as the card gets there (_update_hidden_boosts), until
	# the boost has resolved into the box (or been discarded).
	card.set_meta("phone_boost_side", 0 if is_player else 1)
	card.set_meta("phone_boost_facedown", facedown)
	# (when it was played: see _update_hidden_boosts, whether its strike may still be coming)
	card.set_meta("phone_boost_turn", _turn_serial)
	card.set_meta("phone_boost_strike_serial", _strike_serial)
	if not card.has_meta("phone_boost_flying") and not facedown:
		_show_resolving_boost(card)

# Game._on_continuous_boost_added: an attack set as a continuous boost as its strike ends (Rose
# Toss, from Swoop): it is a boost now, not a strike card - back to a boost card's normal look
# (not faded, tappable, normal drawing order), and its boost box text and gems right away.
func strike_card_to_boost(card, is_player : bool) -> void:
	if card == null or not is_instance_valid(card):
		return
	if strike_stage != null:
		strike_stage._unpark(card)
	card.modulate.a = 1.0
	card._set_preview_input_ignored(false)
	if card.has_meta("plate_home_x"):
		card.remove_meta("plate_home_x")
	card.z_as_relative = true
	card.z_index = 0
	var side := 0 if is_player else 1
	_refresh_boost_summary(side)
	# (and again once its flight off the plate is over and the strike has cleaned up)
	get_tree().create_timer(_pt(0.8)).timeout.connect(func():
		if is_instance_valid(card):
			card.modulate.a = 1.0
		_refresh_boost_summary(side)
		_update_gem_values())

func _show_resolving_boost(card) -> void:
	var side : int = int(card.get_meta("phone_boost_side", 0))
	var lc = game.game_wrapper.get_card_database().get_card(card.card_id)
	if lc != null and str(lc.definition.get("boost", {}).get("boost_type", "")) != "immediate":
		# A continuous boost: its box text (as it will read once in play), not the card's whole text.
		if not card in _pending_boosts[side]:
			_pending_boosts[side].append(card)
	else:
		_resolving_boost[side] = card
		_boost_linger[side] = false
		if not card.has_meta("phone_boost_turn"):
			card.set_meta("phone_boost_turn", _turn_serial)
			card.set_meta("phone_boost_strike_serial", _strike_serial)
	_refresh_boost_summary(side)

var _pending_boosts : Array = [[], []]

# Continuous boosts that have reached a side's boost box but are still resolving (Game shows them
# in the box summary already).
func pending_boost_cards(side : int) -> Array:
	var striking = game.get_node_or_null("AllCards/Striking")
	var keep := []
	for c in _pending_boosts[side]:
		if is_instance_valid(c) and c.get_parent() == striking:
			keep.append(c)
	_pending_boosts[side] = keep
	return keep

# Boost box wording: a start-of-turn trigger reads "START:", an end-of-(next-)turn one "END:",
# a boost that refers to itself ("Discard this boost", "Seal this"...) names itself instead, and
# one that adds itself to the gauge ("add this to your Gauge", "Add card to gauge") reads
# "+1 Gauge" (", +1 Gauge" after another effect).
var _start_re : RegEx
var _end_re : RegEx
var _end_gauge_re : RegEx
var _both_timing_re : RegEx
var _self_res : Array = []
func phrase_boost_text(text : String, bname : String) -> String:
	if _start_re == null:
		_start_re = RegEx.create_from_string("(?i)\\bat (?:the )?start of (?:your |your next |next )?turn\\s*[,:]?\\s*")
		# (only as a timing, at the start of a line or sentence: not "draw at end of turn")
		_end_re = RegEx.create_from_string("(?im)(?:^|(?<=\\. )|(?<=\\[/b\\] ))\\s*at (?:the )?end of (?:your |your next |next )?turn\\s*[,:]\\s*")
		for pat in ["(?i)\\bthis boost's\\b", "(?i)\\bthis boost\\b", "(?i)\\bthis card\\b",
				"(?i)\\b(add|return|sustain|discard|seal) this\\b(?! space)",
				"(?i)\\b(add) card(?= to gauge(?! after strike))"]:
			_self_res.append(RegEx.create_from_string(pat))
	var t := text
	# A boost that goes to the gauge at the end of the (next) turn: "END: +1 Gauge".
	if _end_gauge_re == null:
		_end_gauge_re = RegEx.create_from_string("(?i)(?:\\[b\\])?\\s*at (?:the )?end of (?:your )?(?:next )?turn\\s*[:,]?\\s*(?:\\[/b\\])?\\s*add (?:this card|this boost|this|card) to (?:your )?gauge\\.?")
	t = _end_gauge_re.sub(t, "[b]End:[/b] +1 Gauge", true)
	# "Both players before: +1 Power" (a boost affecting both players) reads "Before: Both players +1 Power".
	if _both_timing_re == null:
		_both_timing_re = RegEx.create_from_string("(?i)\\[b\\]\\s*both players (\\w+):\\s*\\[/b\\]\\s*")
	var bm := _both_timing_re.search(t)
	while bm != null:
		var timing := bm.get_string(1)
		var repl := "[b]%s:[/b] " % (timing.substr(0, 1).to_upper() + timing.substr(1))
		var line_end := t.find("\n", bm.get_end())
		if line_end < 0:
			line_end = t.length()
		t = t.substr(0, bm.get_start()) + repl + t.substr(bm.get_end(), line_end - bm.get_end()) + " (both players)" + t.substr(line_end)
		bm = _both_timing_re.search(t, bm.get_start() + repl.length())
	# (A timing already in bold loses its own bold tags first.)
	t = RegEx.create_from_string("(?i)\\[b\\]\\s*(at (?:the )?(?:start|end) of (?:your |your next |next )?turn\\s*[,:]?)\\s*\\[/b\\]\\s*").sub(t, "$1 ", true)
	# "START:" / "END:" (bold), with the next word capitalised.
	t = _timing_word(t, _start_re, "Start")
	t = _timing_word(t, _end_re, "End")
	t = t.replace("[b]START:[/b]", "[b]Start:[/b]").replace("[b]END:[/b]", "[b]End:[/b]").replace("START:[/b]", "Start:[/b]")
	if bname != "":
		for i in range(_self_res.size()):
			var rep_s : String = (bname + "'s") if i == 0 else (("$1 " + bname) if i >= 3 else bname)
			t = _self_res[i].sub(t, rep_s, true)
		t = _self_gauge(t, bname)
	return t

func _timing_word(t : String, re : RegEx, word : String) -> String:
	var out := ""
	var pos := 0
	for m in re.search_all(t):
		out += t.substr(pos, m.get_start() - pos) + "[b]%s:[/b] " % word
		pos = m.get_end()
		if pos < t.length():
			out += t[pos].to_upper()
			pos += 1
	return out + t.substr(pos)

# "add <boost> to (your) Gauge" -> "+1 Gauge": ", +1 Gauge" when it follows another effect
# ("Draw 1 and add X to Gauge" -> "Draw 1, +1 Gauge"), "+1 Gauge (optional)" for "you may".
func _self_gauge(t : String, bname : String) -> String:
	var n := _regex_escape(bname)
	var g := "add " + n + " to (?:your )?gauge"
	var end_dot := "(?:\\.(?=\\s*$))?" # (a period that ends the text goes too)
	var opt := RegEx.create_from_string("(?im)\\byou may " + g + end_dot)
	t = opt.sub(t, "+1 Gauge (optional)", true)
	# ("You may spend 2 force to add X to gauge" -> "You may spend 2 force: +1 Gauge")
	var cost := RegEx.create_from_string("(?im)\\s+to\\s+" + g + end_dot)
	t = cost.sub(t, ": +1 Gauge", true)
	var joined := RegEx.create_from_string("(?im)(?:,\\s*(?:and\\s+|then\\s+)?|\\s+and\\s+(?:then\\s+)?)" + g + end_dot)
	t = joined.sub(t, ", +1 Gauge", true)
	var lone := RegEx.create_from_string("(?im)\\b" + g + end_dot)
	t = lone.sub(t, "+1 Gauge", true)
	return t.replace("+1 Gauge (and cancel its effects).", "+1 Gauge, undoing its effects")

func _regex_escape(s : String) -> String:
	var out := ""
	for ch in s:
		if "\\^$.|?*+()[]{}-".contains(ch):
			out += "\\" + ch
		else:
			out += ch
	return out

# Instant boosts that read differently in the boost box while they resolve.
const RESOLVING_BOOST_TEXT := {
	"Matsuri -Rock Parade-": "Reading the opponent...",
}

# The instant boost resolving on a side, as boost window text ("" when none).
func resolving_boost_text(side : int) -> String:
	var card = _resolving_boost[side]
	if card == null or not is_instance_valid(card):
		return ""
	var own = RESOLVING_BOOST_TEXT.get(str(card.card_boost_name))
	if own != null:
		return str(own)
	var lc = game.game_wrapper.get_card_database().get_card(card.card_id)
	var body := instant_boost_body(lc.definition, side) if lc != null else ""
	if body == "":
		return "[b]%s[/b]" % str(card.card_boost_name)
	return "[b]%s:[/b] %s" % [str(card.card_boost_name), body]

# An instant boost's effects on one line: "Draw 2, +1 Gauge" (a +1 Gauge follows its effect after
# a comma; the others are separated by spaces, as before).
func _join_boost_lines(t : String) -> String:
	return t.replace("\n+1 Gauge", ", +1 Gauge").replace("\n", " ")

# An instant boost's text for the boost box while it resolves: its printed wording when it has
# one, else the game's own wording tidied up (_tidy_instant_text).
func instant_boost_body(card_def : Dictionary, side : int = -1) -> String:
	var bname := str(card_def.get("boost", {}).get("display_name", ""))
	var printed := boost_text_override(card_def, true, side)
	if printed != "":
		return _join_boost_lines(phrase_boost_text(printed.strip_edges(), bname))
	var txt := color_stat_text(join_stat_lines(str(GameStrings.get_boost_text(card_def.get("boost", {}).get("effects", []))).strip_edges()))
	return _tidy_instant_text(phrase_boost_text(txt.strip_edges(), bname))

# The game's own instant boost wording, in the boost box's style: its effects joined with commas
# ("Draw 2, +1 Gauge"), "then take another action" / "then Strike" to finish, choices worded
# as on the printed cards ("Choose: Advance 1 or Retreat 1" -> "Advance or Retreat 1", "... or
# Pass" -> "(optional)", "Choose: Spend 1 life; Draw 1 or Pass" -> "You may spend 1 life: Draw 1"),
# "card(s)" -> "card" / "cards", no "Now:" (it is an instant boost) or end-of-line periods.
var _tidy_res : Dictionary = {}
func _tidy_re(key : String, pattern : String) -> RegEx:
	if not _tidy_res.has(key):
		_tidy_res[key] = RegEx.create_from_string(pattern)
	return _tidy_res[key]

func _tidy_instant_text(t : String) -> String:
	var pieces : Array[String] = []
	for raw in t.split("\n", false):
		var p := _tidy_piece(raw.strip_edges())
		if p == "":
			continue
		# (the same effect twice in a row: "X (twice)")
		if not pieces.is_empty() and pieces[pieces.size() - 1] == p:
			pieces[pieces.size() - 1] = p + " (twice)"
			continue
		pieces.append(p)
	var out := ""
	for i in range(pieces.size()):
		var p : String = pieces[i]
		# (a condition, Infused, or what follows a condition: a sentence of its own)
		var new_sentence : bool = i > 0 and not p.begins_with("+1 Gauge") and (p.begins_with("If ") \
				or p.begins_with("[b]Infused:[/b]") or str(pieces[i - 1]).begins_with("If "))
		if i == 0:
			out = p
		elif p == "Take another action" or p == "Strike":
			var what := "take another action" if p == "Take another action" else "Strike"
			out += (". Then " if new_sentence else ", then ") + what
		elif new_sentence:
			out += ". " + p
		else:
			out += ", " + p
	return out

func _tidy_piece(p : String) -> String:
	p = p.replace("[b]Now:[/b] ", "").replace("[b]Now:[/b]", "")
	p = p.replace(". or ", " or ").replace(".,", ",")
	# "Choose: ..." (a choice of effects): the whole line, or its end after a comma / semicolon /
	# colon ("If ..., Choose: Push 1 or Pull 1")
	var m := _tidy_re("choose", "^(Opponent )?Choose: (.*)$").search(p)
	if m != null:
		p = _tidy_choice(m.get_string(2), m.get_string(1) != "")
	else:
		var mm := _tidy_re("choose_mid", "(, |; otherwise |; |: |\\[/b\\] )(Opponent )?Choose: ([^,]*)").search(p)
		if mm != null:
			p = p.substr(0, mm.get_start()) + mm.get_string(1) + _tidy_choice(mm.get_string(3), mm.get_string(2) != "") \
					+ p.substr(mm.get_end())
	# "Advance 1; Draw 1 or Retreat 1; Draw 1" -> "Advance or Retreat 1, then Draw 1"
	p = _tidy_re("both_then", "\\b(Advance|Retreat|Close) ([0-9\\-]+); (.+?) or (Advance|Retreat|Close) \\2; \\3\\b").sub(p, "$1 or $4 $2, then $3", true)
	# "Advance 2 or Retreat 2" -> "Advance or Retreat 2" (anywhere)
	p = _tidy_re("pair", "\\b(Advance|Retreat|Close|Push|Pull) ([0-9X\\-]+) or (Advance|Retreat|Close|Push|Pull) \\2\\b").sub(p, "$1 or $3 $2", true)
	# "3-3" -> "3"
	p = _tidy_re("same_range", "\\b(\\d+)-\\1\\b").sub(p, "$1", true)
	# "card(s)", "space(s)", "normal(s)": singular after a 1, plural otherwise
	var plural := _tidy_re("plural", "(\\d+)([^()\\d]{0,30}?)\\(s\\)")
	var pm := plural.search(p)
	while pm != null:
		var repl := pm.get_string(1) + pm.get_string(2) + ("" if pm.get_string(1) == "1" else "s")
		p = p.substr(0, pm.get_start()) + repl + p.substr(pm.get_end())
		pm = plural.search(p, pm.get_start() + repl.length())
	p = p.replace("(s)", "s")
	p = _tidy_re("one_random", "\\b1 random cards\\b").sub(p, "1 random card", true)
	p = p.replace("Add top card of deck to gauge", "Add the top card of your deck to Gauge")
	p = _tidy_re("range_from_attack", "(?i)\\bIf opponent at range ([0-9+\\-]+) from attack,").sub(p, "If the opponent is at range $1,", true)
	p = p.replace("If at arena edge,", "If you're at an arena edge,")
	p = p.replace("Reveal opponent hand", "Reveal the opponent's hand")
	# ("+0 - +1 Range" -> "+0-1 Range")
	p = _tidy_re("stat_span", "\\+(\\d+) - \\+(\\d+)").sub(p, "+$1-$2", true)
	p = p.replace("Opponent cannot move", "The opponent can't move").replace("Cannot draw cards", "You can't draw cards")
	p = p.replace("If opponent stunned,", "If the opponent is stunned,").replace("If opponent is on ", "If the opponent is on ")
	p = _tidy_re("opp_on", "\\bIf opponent on ").sub(p, "If the opponent is on ", true)
	p = p.replace("If opponent initiated strike,", "If the opponent initiated the strike,")
	p = p.replace("If initiated strike,", "If you initiated the strike,")
	p = p.replace("If hit opponent,", "If you hit the opponent,").replace("If did not hit opponent,", "If you didn't hit the opponent,")
	p = p.replace("If in center 3 spaces,", "If you're in the center 3 spaces,").replace("If in Exceed Mode:", "If you're exceeded,")
	p = p.replace("+ Armor equal to power", "+Armor equal to your Power").replace("Gain power equal to", "+Power equal to")
	p = _tidy_re("top_n_deck", "\\bAdd top (\\d+) cards? of deck to").sub(p, "Add the top $1 cards of your deck to", true)
	p = p.replace("Reveal top card of deck", "Reveal the top card of your deck").replace("power of top card of deck", "its Power")
	p = _tidy_re("overdrive_word", "\\boverdrive\\b").sub(p, "Overdrive", true)
	p = p.replace("Name a card. Opponent discards it or reveals not in hand", "Name a card: the opponent discards it, or reveals their hand")
	p = _tidy_re("opp_draw", "\\bOpponent Draw (\\d+)").sub(p, "Opponent draws $1", true)
	p = p.replace("Play a ultra", "Play an ultra")
	p = p.replace("; If ", "; if ")
	# "to Take another action" / "to Return ..." (lower case after "to"; Strike stays)
	for w in ["Take", "Return", "Play", "Draw"]:
		p = p.replace("to " + w + " ", "to " + w.to_lower() + " ")
	# Force / Gauge with capitals, as on the cards
	p = _tidy_re("force_word", "\\bforce\\b").sub(p, "Force", true)
	p = _tidy_re("gauge_word", "\\bgauge\\b").sub(p, "Gauge", true)
	p = p.replace("Infused: ", "[b]Infused:[/b] ")
	# Tidy punctuation: no doubled commas, no space before a comma, no period at the end.
	p = _tidy_re("double_comma", ",\\s*,").sub(p, ",", true)
	p = p.replace(" ,", ",")
	if p.ends_with(".") and not p.ends_with(".."):
		p = p.substr(0, p.length() - 1)
	# "Spend up to 2 Force. For each, Push 1, Draw 2" -> "Spend up to 2 Force: Push 1, Draw 2 for each"
	p = _tidy_re("per_force", "Spend up to (\\d+) (Force|Gauge)\\. For each, (.*)$").sub(p, "Spend up to $1 $2: $3 for each", true)
	# A condition after a comma starts a sentence of its own: "..., If X" -> "... If X"
	p = p.replace(", If ", ". If ").replace("When hit. If ", "When hit, if ")
	p = p.replace(", You may ", ", you may ").replace(" or You may ", " or you may ")
	# "take another action" after a colon / "or"; "Wild Swing" in capitals, as on the cards
	p = p.replace(": Take another action", ": take another action").replace(" or Take another action", " or take another action")
	p = p.replace("Wild swing", "Wild Swing")
	p = p.replace("continuous boosts for ", "continuous boosts: ")
	# Finishing on "Take another action" / "Strike" after a comma: "..., then take another action".
	p = _tidy_re("then_action", ",\\s*Take another action$").sub(p, ", then take another action", true)
	p = _tidy_re("then_strike", ",\\s*Strike$").sub(p, ", then Strike", true)
	p = _tidy_re("mid_action", ",\\s*Take another action\\b").sub(p, ", take another action", true)
	return p.strip_edges()

# One line of a continuous boost's generated wording, in the boost box's style (the same tidying
# as the instant boosts, line by line), with the card's attack name changed to the boost's name
# where the game names the card ("Sustain Enma" -> "Sustain Fuumajin").
func tidy_boost_line(line : String, card_def : Dictionary) -> String:
	var bname := str(card_def.get("boost", {}).get("display_name", ""))
	var cname := str(card_def.get("display_name", ""))
	if bname != "" and cname != "" and cname != bname and not bname.contains(cname):
		line = line.replace(cname, bname)
	return _tidy_piece(line).replace(", Gain Advantage", ", gain Advantage")

# The options of a "Choose: A or B or Pass" (none of them made of several steps).
func _tidy_choice(body : String, opponent : bool) -> String:
	var opts : Array = Array(body.split(" or "))
	var optional := false
	if opts.size() > 1 and str(opts[opts.size() - 1]).strip_edges() == "Pass":
		optional = true
		opts.pop_back()
	var text := ""
	if opts.size() == 1 and optional and str(opts[0]).contains("; ") \
			and _tidy_re("cost_first", "^(Spend|Seal|Discard|Return)\\b").search(str(opts[0])) != null:
		# "Spend 1 life; Draw 1" or Pass -> "You may spend 1 life: Draw 1"
		var parts := str(opts[0]).split("; ", false, 1)
		text = "You may %s: %s" % [parts[0].substr(0, 1).to_lower() + parts[0].substr(1), parts[1]]
		optional = false
	elif opts.size() == 2:
		# "Advance 1 or Retreat 1" -> "Advance or Retreat 1" (also Close / Push / Pull...)
		var mv := _tidy_re("move_opt", "^(Advance|Retreat|Close|Push|Pull) ([0-9X\\-]+)$")
		var a := mv.search(str(opts[0]))
		var b := mv.search(str(opts[1]))
		if a != null and b != null and a.get_string(2) == b.get_string(2):
			text = "%s or %s %s" % [a.get_string(1), b.get_string(1), a.get_string(2)]
	if text == "":
		if opts.size() == 1 and str(opts[0]).contains("; "):
			# "Push 1-2; Strike" -> "Push 1-2, then Strike"
			opts[0] = str(opts[0]).replace("; If ", "; if ").replace("; Strike", ", then Strike")
		text = " or ".join(PackedStringArray(opts))
	if optional:
		text += " (optional)"
	if opponent:
		text = "Opponent: " + text
	return text

func _update_hidden_boosts() -> void:
	if _hidden_boost_cards.is_empty():
		return
	var striking = game.get_node_or_null("AllCards/Striking")
	var now := Time.get_ticks_msec()
	for card in _hidden_boost_cards.duplicate():
		if not is_instance_valid(card):
			_hidden_boost_cards.erase(card)
			continue
		if card.has_meta("phone_boost_flying") and (card.get_parent() != striking \
				or card.state != CardBase.CardState.CardState_Discarding):
			# Arrived in the boost box (or already sent on): gone from sight, its text up.
			card.remove_meta("phone_boost_flying")
			card.card_features.visible = false
			if card.get_parent() == striking and not bool(card.get_meta("phone_boost_facedown", false)):
				_show_resolving_boost(card)
		if card.get_parent() == striking:
			continue
		for sd in range(2):
			if card in _pending_boosts[sd]:
				_pending_boosts[sd].erase(card)
				_refresh_boost_summary(sd)
		# Resolved: it has left for the boost area / discard pile. (An instant boost that starts a
		# strike keeps its text up until that strike's card is chosen: _track_boost_linger.)
		for side in range(2):
			if _resolving_boost[side] == card and not _boost_linger[side]:
				# (only while its turn is still going: if the turn has already ended - e.g. Peek's
				# card went to the gauge instead of striking - there is no strike to wait for)
				if _boost_starts_strike(card) and int(card.get_meta("phone_boost_turn", -1)) == _turn_serial \
						and not _strike_declared_since(card):
					_boost_linger[side] = true
				else:
					_resolving_boost[side] = null
					_refresh_boost_summary(side)
		# Shown again once it has finished flying there (it never appears over the characters).
		if not card.has_meta("phone_unhide_at"):
			card.set_meta("phone_unhide_at", now + int(900 / ANIM_PACE))
		elif now >= int(card.get_meta("phone_unhide_at")):
			card.remove_meta("phone_unhide_at")
			card.remove_meta("phone_boost_hidden")
			if not card.has_meta("phone_parked") and not card.has_meta("ex_hidden"):
				card.card_features.visible = true
			_hidden_boost_cards.erase(card)

var _boost_linger : Array = [false, false]
var _turn_serial : int = 0 # counts turns (AdvanceTurn events), for the lingering instant boosts

# A strike was declared after this instant boost was played (its strike card already chosen).
func _strike_declared_since(card) -> bool:
	return int(card.get_meta("phone_boost_strike_serial", -1)) != _strike_serial
var _strike_serial : int = 0

func _boost_starts_strike(card) -> bool:
	var lc = game.game_wrapper.get_card_database().get_card(card.card_id)
	if lc == null:
		return false
	var b = lc.definition.get("boost", {})
	return str(b.get("boost_type", "")) == "immediate" and JSON.stringify(b).contains("\"effect_type\":\"strike")

# A lingering instant boost's text goes once its strike has been declared (the card chosen), or
# the turn is over.
func _track_boost_linger(event) -> void:
	var E = Enums.EventType
	var et = event["event_type"]
	if et == E.EventType_AdvanceTurn:
		_turn_serial += 1
	elif et in [E.EventType_Strike_Started, E.EventType_Strike_Started_Ex, E.EventType_Strike_WildStrike]:
		_strike_serial += 1
	if not (_boost_linger[0] or _boost_linger[1]):
		return
	var pid := int(event["event_player"])
	var side := 0 if pid == int(Enums.PlayerId.PlayerId_Player) else 1
	var sides : Array = []
	if et in [E.EventType_Strike_Started, E.EventType_Strike_Started_Ex, E.EventType_Strike_WildStrike,
			E.EventType_Strike_Reveal]:
		sides = [side] if et != E.EventType_Strike_Reveal else [0, 1]
	elif et == E.EventType_AdvanceTurn:
		sides = [0, 1]
	for sd in sides:
		if _boost_linger[sd]:
			_boost_linger[sd] = false
			_resolving_boost[sd] = null
			_refresh_boost_summary(sd)

# ---- Stat gem badges ------------------------------------------------------------------------
# Five badges (Range, Power, Speed, Armor, Guard: always in that order and slot) sit right above
# each player's boost / bonus box, each a cut gem in its stat's colour showing the modifier. A
# badge only shows while its stat is modified. Outside a strike they show what the boosts in play
# add; during a strike they follow every stat change as it happens (boosts, hit effects...),
# rolling up like a slot machine. Set USE_STAT_GEMS to false to go back to the stat text in the
# boost box and the floating stat notices.
const USE_STAT_GEMS := true
const GEM_STATS := ["Range", "Power", "Speed", "Armor", "Guard"]
const GEM_H := 44.0 # about a collapsed boost box
var _gems : Array = [[], []]
var _boost_stats : Array = [{}, {}]  # stat -> [lo, hi], from the boosts in play
var _strike_stats : Array = [{}, {}] # stat -> [lo, hi], from stat changes during this strike
var _gem_strike : bool = false
# Per side: stat -> [lo, hi] to add to what the stat events add up to, so the gem shows the total
# the game really uses. Worked out whenever the display has caught up with the game (no events
# still waiting to be shown): it covers whatever changes a stat without a stat event of its own
# (Stahlwirbel multiplying Speed bonuses, Speed per space between the players, totals set
# outright, Power and Speed swapped...). Kept until the strike ends, so later events roll on
# from the corrected value.
var _gem_corr : Array = [{}, {}]

func set_boost_stats(side : int, totals : Dictionary) -> void:
	_boost_stats[side] = totals.duplicate(true)
	_update_gem_values()

func _track_stat_gems(event) -> void:
	if not USE_STAT_GEMS:
		return
	var E = Enums.EventType
	var et = event["event_type"]
	_track_strike_cards(event)
	if et in [E.EventType_Strike_Started, E.EventType_Strike_Started_Ex, E.EventType_Strike_WildStrike] and not _gem_strike:
		_gem_strike = true
		_strike_stats = [{}, {}]
		_gem_corr = [{}, {}]
		return
	if et == E.EventType_Strike_Cleanup:
		_gem_strike = false
		_strike_stats = [{}, {}]
		_gem_corr = [{}, {}]
		_strike_card_ids = [-1, -1]
		_strike_x = [null, null]
		_strike_revealed = false
		_update_gem_values()
		return
	var stat := ""
	match et:
		E.EventType_Strike_PowerUp: stat = "Power"
		E.EventType_Strike_SpeedUp: stat = "Speed"
		E.EventType_Strike_ArmorUp: stat = "Armor"
		E.EventType_Strike_GuardUp: stat = "Guard"
		E.EventType_Strike_RangeUp: stat = "Range"
	if et == E.EventType_Move:
		_update_gem_values() # (move counters: Thunderclap, Static Charge)
	if stat == "" or str(event.get("reason", "")) in ["powerup_per_sealed_amount", "move_counters"]:
		return
	var pid := int(event["event_player"])
	if pid != int(Enums.PlayerId.PlayerId_Player) and pid != int(Enums.PlayerId.PlayerId_Opponent):
		return
	var side := 0 if pid == int(Enums.PlayerId.PlayerId_Player) else 1
	var lo := int(event.get("number", 0))
	var hi := lo
	if stat == "Range" and str(event.get("extra_info", "")).is_valid_int():
		hi = int(event["extra_info"])
	var cur : Array = _strike_stats[side].get(stat, [0, 0])
	_strike_stats[side][stat] = [cur[0] + lo, cur[1] + hi]
	_update_gem_values()

# ---- Strike totals in the gems --------------------------------------------------------------
# During a strike, once both cards are face up, each gem adds its card's printed stat, so it
# shows the total in effect instead of the modifier. Set SHOW_STRIKE_BASE_STATS to false to go
# back to modifiers only (and fading gems).
const SHOW_STRIKE_BASE_STATS := true
var _strike_card_ids : Array = [-1, -1]

# A side's strike card never hits by design (Block: "attack_does_not_hit" with its notice off).
func _attack_never_hits(side : int) -> bool:
	if int(_strike_card_ids[side]) < 0:
		return false
	var lc = game.game_wrapper.get_card_database().get_card(int(_strike_card_ids[side]))
	if lc == null:
		return false
	var stack : Array = lc.definition.get("effects", []).duplicate()
	while not stack.is_empty():
		var e = stack.pop_back()
		if not (e is Dictionary):
			continue
		if str(e.get("effect_type", "")) == "attack_does_not_hit" and e.get("hide_notice", false) \
				and not e.has("condition"):
			return true
		if e.has("and"):
			stack.append(e["and"])
	return false

var _strike_x : Array = [null, null] # a card's X, once set
var _strike_revealed : bool = false

func _track_strike_cards(event) -> void:
	var E = Enums.EventType
	var et = event["event_type"]
	# (the reveal itself comes from StrikeStage once the plate has slid in and the cards have flipped:
	# on_strike_cards_flipped)
	if et == E.EventType_Strike_Reveal:
		return
	if not SHOW_STRIKE_BASE_STATS:
		return
	var pid := int(event["event_player"])
	if pid != int(Enums.PlayerId.PlayerId_Player) and pid != int(Enums.PlayerId.PlayerId_Opponent):
		return
	var side := 0 if pid == int(Enums.PlayerId.PlayerId_Player) else 1
	match et:
		E.EventType_Strike_Started, E.EventType_Strike_Started_Ex, E.EventType_Strike_WildStrike, \
				E.EventType_Strike_Response, E.EventType_Strike_Response_Ex:
			var num := int(event.get("number", -1))
			if num >= 0:
				_strike_card_ids[side] = num
		E.EventType_Strike_SetX:
			_strike_x[side] = int(event.get("number", 0))
			_update_gem_values()

# The strike cards have turned face up on the plate: the gems show the strike from now on.
func on_strike_cards_flipped() -> void:
	if _gem_strike and not _strike_revealed:
		_strike_revealed = true
		_update_gem_values()
		# (boost text that names the attack, e.g. Repeating Attack's "recur Lightning Legs")
		_refresh_boost_summary(0)
		_refresh_boost_summary(1)

# The name of a side's attack in the current strike, once it may be shown (yours as soon as it
# is set, the opponent's once face up); "your attack" otherwise.
func _strike_card_name(side : int) -> String:
	if side < 0 or not _gem_strike or int(_strike_card_ids[side]) < 0 or (side == 1 and not _strike_revealed):
		return "your attack"
	var lc = game.game_wrapper.get_card_database().get_card(int(_strike_card_ids[side]))
	if lc == null:
		return "your attack"
	return str(lc.definition.get("display_name", "your attack"))

# The printed stat of a side's strike card as [lo, hi] (Range: min and max), or [] when it isn't
# known yet (cards still face down, or a value like "X" not set).
func _strike_base_stat(side : int, stat : String) -> Array:
	if not SHOW_STRIKE_BASE_STATS or not _gem_strike or not _strike_revealed or _strike_card_ids[side] < 0:
		return []
	var lc = game.game_wrapper.get_card_database().get_card(_strike_card_ids[side])
	if lc == null:
		return []
	var d : Dictionary = lc.definition
	if stat == "Range":
		var lo = _stat_number(side, d.get("range_min", null))
		var hi = _stat_number(side, d.get("range_max", null))
		if lo == null or hi == null:
			return []
		return [lo, hi]
	var n = _stat_number(side, d.get(stat.to_lower(), null))
	return [] if n == null else [n, n]

func _stat_number(side : int, v):
	if v == null:
		return null
	if typeof(v) == TYPE_INT or typeof(v) == TYPE_FLOAT:
		return int(v)
	if str(v).is_valid_int():
		return int(str(v))
	if str(v) == "X" and _strike_x[side] != null:
		return int(_strike_x[side])
	return null

# ---- Life gem --------------------------------------------------------------------------------
# When a player takes damage (or gains life), a big gem (in the life bars' orange) pops up in the
# middle of their character's area showing their life, rolls down (or up) to the new total like a
# slot machine reel, then pops away. The floating "3 Damage" / "+2 Life" text is skipped then. Set USE_LIFE_GEM to false to turn it off.
const USE_LIFE_GEM := true
var _life_gems : Array = [null, null]
var _life_gem_tokens : Array = [0, 0]

func _track_life_gem(event) -> void:
	if not USE_LIFE_GEM:
		return
	# Damage (not life paid as a cost) rolls the life down; healing rolls it up.
	var et = event["event_type"]
	var change := 0
	if et == Enums.EventType.EventType_Strike_TookDamage and str(event.get("reason", "")) != "spend":
		change = -int(event.get("number", 0))
	elif et == Enums.EventType.EventType_Strike_GainLife:
		change = int(event.get("number", 0))
	if change == 0 or not str(event.get("extra_info", "")).is_valid_int():
		return
	var pid := int(event["event_player"])
	if pid != int(Enums.PlayerId.PlayerId_Player) and pid != int(Enums.PlayerId.PlayerId_Opponent):
		return
	var side := 0 if pid == int(Enums.PlayerId.PlayerId_Player) else 1
	# (it stops at 0: no negative life, even when the hit was bigger than what was left)
	var raw_life := int(event["extra_info"])
	_show_life_gem(side, maxi(raw_life - change, 0), maxi(raw_life, 0))

func _show_life_gem(side : int, old_life : int, new_life : int) -> void:
	_life_gem_tokens[side] += 1
	var token : int = _life_gem_tokens[side]
	var g = _life_gems[side]
	if g != null and is_instance_valid(g) and g.visible and g.modulate.a > 0.5:
		g.set_value(new_life, new_life) # (still up from a hit just before: rolls on from there)
	else:
		g = load("res://scenes/game/stat_gem.gd").new()
		g.color = LIFE_BORDER
		g.absolute = true
		g.force_show = true
		g.step_time = 0.14
		g.z_index = 9 # over the characters, under focused cards
		var gw := (W / 2.0 - 8.0 - 4.0 * (GEM_STATS.size() - 1)) / GEM_STATS.size()
		g.size = Vector2(gw, GEM_H) * 2.5
		var center := Vector2(W * (0.25 if side == 0 else 0.75), stage_y + stage_h * 0.5)
		g.position = center - g.size / 2.0
		backdrop.add_child(g)
		_life_gems[side] = g
		g.set_value(old_life, old_life) # pops in showing the life before the hit
		await get_tree().create_timer(_pt(0.45)).timeout
		if not is_instance_valid(g) or token != _life_gem_tokens[side]:
			return
		g.set_value(new_life, new_life)
	# Once the reel has stopped (and a moment to read it), it pops away.
	await get_tree().create_timer(_pt(0.1)).timeout
	while is_instance_valid(g) and g.is_rolling():
		await get_tree().create_timer(_pt(0.05)).timeout
	await get_tree().create_timer(_pt(0.7)).timeout
	if is_instance_valid(g) and token == _life_gem_tokens[side]:
		_life_gems[side] = null
		g.pop_out(true)

# What each badge shows: during a strike, the changes so far (the boosts' own changes arrive as
# the strike applies them; until a stat has changed, its boost total shows); otherwise the boosts'.
func _update_gem_values() -> void:
	for side in range(2):
		if _gems[side].is_empty():
			continue
		for i in range(GEM_STATS.size()):
			var stat : String = GEM_STATS[i]
			var v : Array = [0, 0]
			# Until the strike cards are face up, the gems keep showing just the boosts in play:
			# nothing from the strike itself appears yet.
			var strike_shown : bool = _gem_strike and _strike_revealed
			if strike_shown and _strike_stats[side].has(stat):
				v = _strike_stats[side][stat]
				# (plus the boosts' move counters, which follow every move: _move_counter_stats)
				var mc : Dictionary = _move_counter_stats(side)
				if mc.has(stat):
					v = [int(v[0]) + int(mc[stat][0]), int(v[1]) + int(mc[stat][1])]
			elif not _boost_stat_total(side, stat).is_empty():
				v = _boost_stat_total(side, stat) # (the opponent's boosts' changes too)
			# (a character ability's bonus, from the moment it's applied: see _note_ability_bonus)
			if _gem_strike and not _strike_revealed and _ability_stats[side].has(stat):
				var ab : Array = _ability_stats[side][stat]
				v = [int(v[0]) + int(ab[0]), int(v[1]) + int(ab[1])]
			# An EX attack (EX strike, or a boost like Badass! making it EX): +1 to all but Range.
			if stat != "Range" and (_boost_status[side].has("ex") or (strike_shown and _strike_status[side].has("ex"))):
				v = [int(v[0]) + 1, int(v[1]) + 1]
			# Once the strike cards are face up, the gems show the totals in effect: the card's
			# printed stat plus all of that (Range, Power and Speed always show; Armor and Guard
			# when not 0).
			var base : Array = _strike_base_stat(side, stat)
			var gem = _gems[side][i]
			if base.is_empty():
				gem.set_mode(false, false)
			else:
				v = [int(v[0]) + int(base[0]), int(v[1]) + int(base[1])]
				v = _corrected_gem_total(side, stat, v)
				gem.set_mode(true, stat in ["Range", "Power", "Speed"])
			gem.set_value(int(v[0]), int(v[1]))

# A strike gem's total, corrected to the game's own total (see _gem_corr).
func _corrected_gem_total(side : int, stat : String, v : Array) -> Array:
	if gems_caught_up():
		var real : Array = _game_stat_total(side, stat)
		if not real.is_empty():
			_gem_corr[side][stat] = [int(real[0]) - int(v[0]), int(real[1]) - int(v[1])]
	var c : Array = _gem_corr[side].get(stat, [0, 0])
	return [int(v[0]) + int(c[0]), int(v[1]) + int(c[1])]

# The display has shown every game event so far (nothing held back for an animation), so the
# game's state is what the screen shows.
func gems_caught_up() -> bool:
	return game.events_ahead.is_empty() and game.events_to_process.is_empty() and not catching_up()

# The total the game uses for a side's stat in the current strike, as [lo, hi] (Range: min and
# max); [] when it can't be read (no strike, or the game's strike card isn't the one shown).
func _game_stat_total(side : int, stat : String) -> Array:
	var lg = _local_game()
	if lg == null or lg.active_strike == null:
		return []
	var pid := Enums.PlayerId.PlayerId_Player if side == 0 else Enums.PlayerId.PlayerId_Opponent
	var pl = lg._get_player(pid)
	if pl == null:
		return []
	var card = lg.active_strike.get_player_card(pl)
	if card == null or int(card.id) != int(_strike_card_ids[side]) or lg.active_strike.extra_attack_in_progress:
		return []
	match stat:
		"Power":
			var n := int(lg.get_total_power(pl))
			return [n, n]
		"Speed":
			var n := int(lg.get_total_speed(pl))
			return [n, n]
		"Armor":
			var n := int(lg.get_total_armor(pl))
			return [n, n]
		"Guard":
			var n := int(lg.get_total_guard(pl))
			return [n, n]
		"Range":
			return [int(lg.get_total_min_range(pl)), int(lg.get_total_max_range(pl))]
	return []

# Lays out a side's badges in one row whose bottom edge is at `bottom_y`; returns the row's top
# when any badge is showing (else `bottom_y`).
func _place_stat_gems(side : int, _x : float, bottom_y : float, row_w : float) -> float:
	if _gems[side].is_empty():
		for i in range(GEM_STATS.size()):
			var g = load("res://scenes/game/stat_gem.gd").new()
			g.color = Color(STAT_COLORS[GEM_STATS[i]])
			g.z_index = 2 # (under the gold turn frame, z 3, and focused cards)
			g.pop_out_on_hide = SHOW_STRIKE_BASE_STATS # (pops away like the life gem)
			backdrop.add_child(g)
			_gems[side].append(g)
		_update_gem_values()
	# The same size as when they sat in a row (a fifth of the row, less the gaps), but stacked in
	# a column down the inner edge of that side's character area (the center line), just inside
	# the gold turn frame: Range at the top, right under the TURN switch, then Power, Speed, Armor
	# and Guard. (Each keeps its own slot, so a stat without a value just leaves its gap.)
	var gap := 4.0
	var gw := (row_w - gap * (GEM_STATS.size() - 1)) / GEM_STATS.size()
	var gx : float = (W / 2.0 - GEM_CENTER_INSET - gw) if side == 0 else (W / 2.0 + GEM_CENTER_INSET)
	var top : float = _turn_switch_bottom() + GEM_SWITCH_GAP
	for i in range(GEM_STATS.size()):
		var g = _gems[side][i]
		g.size = Vector2(gw, GEM_H)
		g.position = Vector2(gx, top + i * (GEM_H + gap))
	return bottom_y # (no longer above the bonus box: nothing there moves up for them)

# From the center line to the gems' inner edge: clear of the gold turn frame (inset 3, 4 wide).
const GEM_CENTER_INSET := 7.0
const GEM_SWITCH_GAP := 4.0 # (between the TURN switch and the Range gem under it)

# The bottom of the TURN switch's track (see _update_turn_badge).
func _turn_switch_bottom() -> float:
	var y := stage_y + 36.0 + (LAST_ACTION_H - TURN_BADGE_H) / 2.0
	return y + TURN_BADGE_H + TURN_TRACK_PAD

# ---- Boost window: all the stat changes added up on the first line ---------------------------
# Lines that are only stat changes (from every boost) are summed into one first line, comma
# separated ("+2 Power, +1 Speed"); every other line is listed below it as it was.
var _stat_tok_re : RegEx
const STAT_ORDER := ["Range", "Power", "Speed", "Armor", "Guard"]
func combine_stat_lines(text : String, side : int = -1) -> String:
	if _stat_tok_re == null:
		_stat_tok_re = RegEx.new()
		_stat_tok_re.compile("([+\\-]\\d+)(?:\\s*-\\s*([+\\-]?\\d+))?\\s+(Range|Power|Speed|Armor|Guard)\\b")
	join_stat_lines("") # (makes the tag regex)
	var totals := {}
	var kept : Array[String] = []
	for ln in text.split("\n"):
		var plain := _bb_tag_re.sub(ln, "", true).strip_edges()
		if plain == "":
			continue
		if ln.contains("[TF]"):
			kept.append(ln) # transforms keep their own line (and marker)
			continue
		if _is_pure_stat(plain):
			_add_stat_totals(totals, plain)
			continue
		if USE_STAT_GEMS and side >= 0:
			# A printed line that starts with its stat change ("+4 Guard. At the start of your
			# turn..."): the stat sentence goes to the gems, the rest of the line stays.
			var segs := ln.split(". ")
			var keep_segs : Array[String] = []
			for seg in segs:
				var sp := _bb_tag_re.sub(seg, "", true).strip_edges()
				if sp != "" and _is_pure_stat(sp):
					_add_stat_totals(totals, sp)
				else:
					keep_segs.append(seg)
			if keep_segs.size() < segs.size():
				var rebuilt := ". ".join(keep_segs).strip_edges()
				if _bb_tag_re.sub(rebuilt, "", true).strip_edges() != "":
					kept.append(rebuilt)
				continue
		kept.append(ln)
	if side >= 0:
		set_boost_stats(side, totals)
		if USE_STAT_GEMS:
			return "\n".join(kept) # (the stat changes show in the gem badges instead)
	var parts : Array[String] = []
	for stat in STAT_ORDER:
		if not totals.has(stat):
			continue
		var lo : int = totals[stat][0]
		var hi : int = totals[stat][1]
		if lo == 0 and hi == 0:
			continue
		var amt := ("+%d" % lo) if lo >= 0 else str(lo)
		if hi != lo:
			amt += "-%d" % hi if hi >= 0 else "-(%d)" % hi
		parts.append("%s %s" % [amt, stat])
	if not parts.is_empty():
		kept.push_front(", ".join(parts))
	return "\n".join(kept)

# A piece of text made only of stat changes ("+1 Power", "+1 Power, +1 Speed.").
func _is_pure_stat(plain : String) -> bool:
	if _stat_tok_re.search(plain) == null:
		return false
	var rest := _stat_tok_re.sub(plain, "", true).replace(",", " ").replace(".", " ").replace(" and ", " ").strip_edges()
	return rest == "" or rest == "and"

func _add_stat_totals(totals : Dictionary, plain : String) -> void:
	for m in _stat_tok_re.search_all(plain):
		var stat := m.get_string(3)
		var lo := int(m.get_string(1))
		var hi := int(m.get_string(2)) if m.get_string(2) != "" else lo
		var cur : Array = totals.get(stat, [0, 0])
		totals[stat] = [cur[0] + lo, cur[1] + hi]

# True when this effect text will still show in the boost box (with the stat gems on, lines that
# are only stat changes go to the gems instead).
func boost_text_shows(text : String) -> bool:
	if _stat_tok_re == null:
		combine_stat_lines("") # (makes the regexes)
	for ln in text.split("\n"):
		var plain := _bb_tag_re.sub(ln, "", true).strip_edges()
		if plain == "":
			continue
		if not USE_STAT_GEMS or ln.contains("[TF]"):
			return true
		var rest := _stat_tok_re.sub(plain, "", true).replace(",", " ").replace(".", " ").replace(" and ", " ").strip_edges()
		if _stat_tok_re.search(plain) == null or (rest != "" and rest != "and"):
			return true
	return false

# Puts a boost's stat bonuses on one line ("+1 Power +1 Armor"), as printed on the cards,
# instead of one per line.
var _stat_line_re : RegEx
var _bb_tag_re : RegEx
func join_stat_lines(text : String) -> String:
	if _stat_line_re == null:
		_stat_line_re = RegEx.new()
		_stat_line_re.compile("^[+\\-]\\d+(\\s*-\\s*[+\\-]?\\d+)?\\s+(Power|Speed|Range|Armor|Guard)$")
		_bb_tag_re = RegEx.new()
		_bb_tag_re.compile("\\[[^\\]]*\\]")
	var out : Array[String] = []
	var prev_stat := false
	for ln in text.split("\n"):
		var plain := _bb_tag_re.sub(ln, "", true).strip_edges()
		var is_stat := _stat_line_re.search(plain) != null
		if is_stat and prev_stat and not out.is_empty():
			out[out.size() - 1] = out[out.size() - 1].strip_edges(false, true) + " " + ln.strip_edges()
		else:
			out.append(ln)
		prev_stat = is_stat
	return "\n".join(out)

# Printed wording in the boost windows on the board, where statuses shown as badges are left out.
const PRINTED_BOOST_AREA_TEXT := {
	"Drunkard Shade": "At the start of your turn, add this to your Gauge.",
	# Season 3: its Power follows the gauge (shown in the Power gem, see _linked_boost_stats).
	"Psycho Power": "Psycho Power: [b][color=#ff4b4b]Gauge Link[/color][/b]",
	"Charging Power": "Charging Power: [b][color=#ff4b4b]Gauge Link[/color][/b]",
	"Die One Thousand Deaths!": "[b][color=#ff4b4b]Power x2[/color][/b]",
	# ({attack}: the attack it would return, once known: see boost_text_override)
	"Repeating Attack": "[b]AFTER:[/b] If you hit, recur {attack} and add Repeating Attack to Gauge",
	# ---- Season 7 (Guilty Gear Strive): cleaned-up wording. Stat-only lines go to the gems. ----
	"Shin: Ichishiki": "+1 Speed\n[b]Hit:[/b] Push 1 or 2",
	"Wise Remarks": "+1 Power\n[b]After:[/b] If the opponent is stunned, draw 1",
	"Be Just or Be Dead": "+1 Speed\n[b]After:[/b] If the opponent is stunned, draw 1",
	"Sukiyaki!": "[b]After:[/b] Add Sukiyaki! to Gauge, undoing its effects",
	"Defend Command": "+1 Power, +2 Armor\n[b]After:[/b] Lose all Armor. You may add Defend Command to Gauge",
	"Attack Command": "+1 Speed\n[b]Hit:[/b] You may add Attack Command to Gauge",
	"Bared Fangs": "If you Wild Swing, +2 Speed",
	"Roar of the Lion": "If you Wild Swing, +2 Power",
	"Love the Subhuman Self": "+1 Speed\n[b]Hit:[/b] Draw 1 or gain Advantage",
	"Turbo Fall": "[b]Before:[/b] Advance or Retreat 1\n[b]Hit:[/b] Gain Advantage",
	"Burly Heart": "If you initiated, +2 Power\nIf the opponent initiated, +3 Armor",
	"Steadfast": "If you initiated, +1 Speed\nIf the opponent initiated, +4 Guard",
	"Huge": "+0-1 Range\n[b]Hit:[/b] Push or Pull 1",
	"Bandit Revolver": "[b]Hit:[/b] The opponent discards 1 random card",
	"Sadism": "+2 Power\n[b]After:[/b] If the opponent is stunned, they discard 2 random cards",
	"The Midnight Carnival": "[b]Hit:[/b] Enemy -1 Gauge or Draw 1, +1 Gauge",
	"Break the law": "[b]After:[/b] Advance or Retreat 1-2",
	"Rock You": "[b]Hit:[/b] +1 Power, draw 1\n[b]After:[/b] If the opponent is stunned, gain Advantage",
	# ---- Season 1: cleaned-up wording ----
	"Lightning Strikes Twice": "[b]After:[/b] Recur {attack}",
	"Burning Justice": "Instead of taking damage, discard twice that many cards from the top of your deck",
	"I'm Sure I'll Hit Something": "If you Wild Swing, +2 Power, +1 Speed",
	"Fear Not, Citizen!": "+3 Armor, +3 Guard\nIf the opponent moves past you, discard Fear Not, Citizen!",
	"Overcharge": "[b]Hit:[/b] Spend up to 3 Gauge: +2 Power for each",
	"Speed Force": "[b]Speed Force[/b]\n+2 Speed",
	"Static Charge": "+1 Armor for each space you've moved",
	# Faust's items affect both players (shown in both players' boost boxes, see below).
	# ---- Season 7: reviewed wording ----
	"Shogun!": "+1 Speed\n[b]Hit:[/b] The opponent discards a card",
	"Sushi!": "[b]Edge, Before:[/b] Advance 3",
	"Sweet Tooth": "[b]Hit:[/b] Draw 1, +1 Gauge (from hand)",
	"Lust Shaker": "[b]Hit:[/b] +1 Power and Push 1 for each Force spent up to 3",
	"Delayed Explosion": "[b]Hit:[/b] Push 1. If it falls short, +2 Power",
	"Flame of Corruption": "[b]Before:[/b] Close 1. If it falls short, +2 Power",
	"Requiem": "+1 Power, +1 Speed\n[b]Hit:[/b] Spend 2 Gauge to sustain Requiem (optional)",
	"Thunderbird": "[b]Start:[/b] Close 2, then discard Thunderbird",
	"Holy Orders": "+1 Speed\n[b]Hit:[/b] Gain Advantage",
	"Courtesy": "[b]Not Stunned, Cleanup:[/b] You may recur for +1 Gauge",
	"Fanfare/Trumpet": "[b]Fanfare[/b]",
	"Banana Peel/Donut": "[b]Before:[/b] Advance 1\n[b]After:[/b] Discard Donut (both players)",
	"Bomb/Meteors": "[b]After:[/b] Take 3 damage. Discard Meteors (both players)",
}

# The same, by card id, for boost names that more than one card uses (Thunderclap: Ulrik's and
# Luciya's). Checked first.
const PRINTED_BOOST_AREA_TEXT_BY_ID := {
	"ulrik_secondstrike": "+1 Power for each space you've moved",
	# ---- Instant boosts whose generated wording doesn't read well (see _tidy_instant_text) ----
	"carmine_pulverize": "Advance 2, then spend any amount of Force: Advance 2 for each",
	"enkidu_chainedkick": "Advance 2, then spend any amount of Force: Advance 2 for each",
	"hilda_trifurket": "Both players add 3 cards from hand to Gauge",
	"vega_skyhighclaw": "Advance 3 (if you pass the opponent, play a Continuous Boost from your discard for free) or Retreat 3",
	"remiliss_napalmstream": "Draw 4 (revealed), then you may discard any of them",
	"vega_scarletterror": "If you're at an arena edge, move to any space, then Strike",
	"yuzu_kashou": "Add the top card of your deck to Gauge, up to twice (optional). If you have 4+ Gauge, Exceed",
	"zsolt_fanatical_purification": "-2 Force/Gauge costs",
	"arakune_finverse": "Top 5 cards: seal 1. Top 4: 1 to Gauge. Top 3: 1 to Overdrive. Top 2: put 1 second from the top",
	"emogine_touchofdivinity": "Top 3 cards: put 1 third from the top. Top 2: put 1 second from the top. Then play a transform boost from Gauge",
	"vincent_phoenixrevival": "Spend up to 5 Force: gain 1 life for each",
	"akuma_goshoryuken": "+1 Gauge, or Advance or Retreat 1, then take another action",
	# ---- Continuous boosts whose generated wording doesn't read well (see tidy_boost_line) ----
	"byakuya_howshallicookyou": "[b]Before:[/b] You may Advance, Retreat, Push or Pull 1, then seal Soul's Oath\n[b]Cleanup:[/b] You may spend 1 life: sustain Soul's Oath",
	"seth_vanishingconfusion": "[b]Before:[/b] You may Advance, Retreat, Push or Pull 1, then seal Soul's Oath\n[b]Cleanup:[/b] You may spend 1 life: sustain Soul's Oath",
	"seth_abyssalgeometry": "[b]Before:[/b] +1 Power, Push or Pull 1\n[b]Action:[/b] Discard Stitched Segment: Push or Pull 1-2, then take another action (no canceling; a strike ends your turn)",
	"seth_distantfrontier": "[b]Before:[/b] +1 Power, Push or Pull 1\n[b]Action:[/b] Discard Stitched Segment: Push or Pull 1-2, then take another action (no canceling; a strike ends your turn)",
	"zacoal_crush": "[b]Hit:[/b] Push or Pull 3; if they move less than 3, +3 Power",
	"vatista_lateusorbis": "[b]Hit:[/b] Spend up to 6 Gauge: +1 Power for each\n[b]Cleanup:[/b] +1 Gauge",
	"taokaka_slashyslashy": "You may discard the top card of your deck, then Wild Swing",
	"arakune_permutationnr": "Opponent discards 1 card (to your Overdrive), or reveals their hand and the top card of their deck",
	"celinka_moonritualdance": "If you have 2+ cards in hand, you may seal Preta Memory and 2 cards from hand to play a transform boost from hand",
	# ---- Season 4 (Shovel Knight): cleaned-up wording. Stat-only lines go to the gems. ----
	"beheaded_trait_brutality": "With a Special or Ultra, +2 Power",
	"beheaded_trait_survival": "With a Special or Ultra, +1 Armor, +2 Guard",
	"beheaded_trait_tactics": "With a Special or Ultra, +0-1 Range",
	"beheaded_waveofdenial": "Push 2; if the opponent is at the arena edge, take another action",
	"beheaded_twindaggers": "The opponent can't move\n[b]Opponent Action:[/b] Take 2 non-lethal damage, discard Wolf Trap",
	"beheaded_wrenchingwhip": "Advance or Retreat 3",
	"beheaded_infantrybow": "+0-1 Range\n[b]Hit:[/b] Gain Advantage",
	"enchantress_rapidbeam": "Move to any space, then draw or discard 1-3 (or neither)",
	"enchantress_shatteringscream": "[b]Hit:[/b] The opponent draws or discards to match your hand size; +1 Power for each card they draw",
	"enchantress_homingorb": "The opponent Advances or Retreats 2, or takes 5 non-lethal damage (also if they move less than 2)",
	"enchantress_magicshot": "Put any cards from your hand on the bottom of your deck and draw that many, then draw 1",
	"enchantress_firewave": "Draw or discard 1-2 (or neither), then Strike",
	"enchantress_flyingcharge": "Spend up to 3 Force: the opponent reveals that many cards, and you choose one of them to discard",
	"enchantress_spiralorb": "[b]Hit:[/b] The opponent discards up to 2 cards; if fewer than 2, +3 Power",
	"fight_railgun": "[b]Hit:[/b] Add 1 card from the top of your deck to Gauge for each Force spent this turn",
	"fight_flamethrower": "[b]Hit:[/b] Add the top 2 cards of your deck to Gauge",
	"fight_explosiveshot": "[b]Hit:[/b] If the opponent is at Range 3+, +3 Power",
	"fight_powerjump": "Retreat 2, +1 Gauge, or Advance 2 (+1 Gauge if you don't pass the opponent)",
	"king_decree_kinglystrut": "+2 Power, +2 Armor\n[b]Cleanup:[/b] Seal Kingly Strut unless sustained",
	"king_decree_lordlymight": "+1 Power, +2 Speed\n[b]Cleanup:[/b] Seal Lordly Might unless sustained",
	"king_decree_magnificentcape": "+2 Power, +2 Speed\n[b]Cleanup:[/b] Seal Magnificent Cape unless sustained",
	"king_decree_paytowin": "+3 Power, +3 Armor\n[b]Hit:[/b] If the opponent is at Range 1, they discard 2 random cards\n[b]After:[/b] Draw 2\n[b]Cleanup:[/b] Seal Pay To Win unless sustained",
	"king_kingofcards": "If you're Exceeded, +2 Speed\nIf the opponent is Exceeded, +2 Power",
	"king_victorytrumpets": "Draw 2, then you may play a boost from your hand or extra cards",
	"king_scepterslam": "Push or Pull 1-2. The opponent may spend 1 Gauge to discard Unsteady Ground; if they don't, take another action",
	"king_spinjump": "If a copy of your attack is in your discard pile, your attack is EX",
	"mole_erupt": "+0-1 Range\nThe first time you're hit, deal 2 non-lethal damage",
	"mole_cavein": "[b]START:[/b] Discard Undermine (if the opponent is on Burrow, deal 4 non-lethal damage) or move Burrow 1",
	"mole_burrowdig": "Return a Special or Ultra from your discard pile to your hand, shuffle your discard pile and skip your end-of-turn draw",
	"mole_headbutt": "+3 Power\n[b]START:[/b] Draw 1, +1 Gauge",
	"mole_divingdig": "Advance or Retreat 0-3; if you end on Burrow, +1 Gauge",
	"plague_tripledose": "+1 Power for each Force spent on Berserker's Brew",
	"plague_perfectpitch": "Advance or Retreat 3",
	"plague_longpitch": "[b]Hit:[/b] If the top card of your deck is a Normal, add it to Gauge; otherwise +2 Power and discard it",
	"plague_chainreaction": "Look at the top 3 cards of your deck: add 1 to your hand or Gauge, then look at the top 2: add 1 to the other",
	"polar_icicledrop": "Draw 2, then remove any Ice Spikes and draw 1 for each; if you removed any, +1 Gauge",
	"polar_snowslash": "When you're hit, spend any Gauge: +2 Armor for each",
	"polar_shovelcharge": "Place 2 Ice Spikes anywhere",
	"polar_shoveldrop": "If an Ice Spike is in play, move it 0-3 spaces. You may spend 1 Gauge to take another action",
	"propeller_fullbroadside": "Play a continuous boost from your discard pile, then shuffle your discard pile",
	"propeller_cannonball": "Advance or Retreat 1, then take another action",
	"propeller_headwind": "+1 Power\n[b]Before:[/b] Push 1-2",
	"propeller_propellerpull": "+1 Speed\n[b]Before:[/b] Pull 1-2",
	"shovelshield_shieldboomerang": "Draw 4, +1 Gauge",
	"shovelshield_bucklerblow": "If Shield Knight's space is empty, switch places with Shield Knight. Take another action",
	"shovelshield_discovery": "Advance or Retreat 1, then take another action",
	"shovelshield_shoveldrop": "Move Shield Knight 1-2 spaces, then take another action",
	"specter_barrierlantern": "[b]Hit:[/b] Return From the Grave to your hand",
	"specter_spiderscythe": "Draw 3, then Strike from your Sealed Area",
	"specter_throwingsickle": "Advance or Retreat 2-3",
	"specter_boundingsoul": "[b]Before:[/b] Advance 3; if you advance past the opponent, +3 Armor",
	"tinker_mobilegear": "+2 Power, +5 Guard\nIf you move past the opponent, your attack's Range includes them",
	"tinker_missiles": "[b]Before:[/b] You may spend 2 Force: +1-2 Range, +2 Power",
	"treasure_maelstromchest": "When you're hit, you may spend 2 Force: +3 Armor",
	"treasure_anglercall": "[b]Hit:[/b] Spend up to 2 Force: for each, add the top card of your discard pile to Gauge, then draw 1 for every 2 cards in your Gauge",
	"treasure_scuttleslam": "Return any amount of Gauge to your hand, then add that many cards from your hand to Gauge. Add the top card of your discard pile to Gauge",
	"treasure_divecharge": "+2 Power\n[b]Opponent's START:[/b] Put the top card of your deck under Sunken Treasure; when it's discarded, draw them all",
	"treasure_treasurecoin": "+1 Power, +1 Armor\n[b]Hit:[/b] Return a card from your discard pile to your hand",
	"treasure_anchorlaunch": "Advance or Retreat 0-4, then draw 2",
	"treasure_aquamine": "+2 Armor\n[b]Before:[/b] You may spend 2 Force: Push 1",
	# ---- Season 7 instant boosts: reviewed wording ----
	"anji_kachoufuugetsukai": "Name a Normal and Strike. The opponent must use that attack or reveal a hand without it",
	"anji_nagiha": "Close 1. Draw 1 or Strike",
	"gg_normal_cross": "Push or Pull 2; if the opponent was Pulled past you, +1 Gauge",
	"gg_normal_dive": "Discard a Continuous Boost",
	"gg_normal_block": "Name a card. The opponent discards it, or reveals a hand without it",
	"axl_sicklestorm": "Look at the top 3 cards of your deck. Boost or Strike with one and discard the rest",
	"axl_wintermantis": "Push 1 and draw 2 for each Force spent up to 2",
	"baiken_karatakewari": "Close 0-2, Draw 1",
	"baiken_hiiragi": "Retreat 0-2, Draw 1",
	"chipp_bankimessai": "Draw 3 and take another action",
	"goldlewis_burnitdown": "Advance or Retreat 1. Recur a Special from discard (optional)",
	"happychaos_cheapshot": "Recur a card from sealed, +1 Gauge",
	"happychaos_steadyaim": "Advance 3. Take another action if you moved past the opponent. Seal Drift",
	"jacko_cheerservanton": "+2 Gauge (from deck)",
	"jacko_countdown": "+1 Gauge (from discard)",
	"may_arisugawasparkle": "Discard your hand, draw 4, and Strike",
	"millia_lowkick": "Advance 1, draw 1, take another action",
	"millia_tandemtop": "Advance or Retreat 2. If you moved past the opponent, Draw 1 and return Tandem Top to hand",
	"nago_wasureyuki": "+0-3 Gauge (from hand)",
	"nago_kamuriyuki": "Recur a card from discard",
	"nago_shizuriyuki": "Advance or Retreat 2, draw 2, discard a card",
	"potemkin_garudaimpact": "Close 1, draw 1",
	"ramlethal_mortobato": "Recur all cards from Gauge and take another action",
	"ramlethal_dauro": "Recur a Special from discard, then Strike",
	"ramlethal_sabrobato": "Close 1, draw 2",
	"solbadguy_fafnir": "+1 Gauge (from hand) and take another action",
	"solbadguy_banditbringer": "Advance or Retreat 0-2",
	"testament_calamityone": "Strike, then draw 1 or Advance 2",
	"testament_arbitersignrising": "Recur (from Gauge), +1 Gauge",
	"zato_oppose": "Advance or Retreat 1, add up to 1 card from hand to Gauge",
}

# A continuous boost whose effects apply to both players (Faust's Donut, Meteors...): its text is
# also listed in the other player's boost box while it is in play. Returns those lines for `side`.
func shared_boost_lines(side : int) -> Array:
	var out : Array = []
	var holder = game.get_node_or_null("AllCards/OpponentBoosts" if side == 0 else "AllCards/PlayerBoosts")
	if holder == null:
		return out
	var db = game.game_wrapper.get_card_database()
	for c in holder.get_children():
		var lc = db.get_card(c.card_id)
		if lc == null or str(lc.definition.get("boost", {}).get("boost_type", "")) != "continuous":
			continue
		var both := false
		for e in lc.definition["boost"].get("effects", []):
			if e is Dictionary and str(e.get("timing", "")).begins_with("both_players"):
				both = true
		if not both:
			continue
		var t := boost_text_override(lc.definition, true)
		if t == "":
			t = str(GameStrings.get_boost_text(lc.definition["boost"]["effects"])).strip_edges()
		if t != "":
			out.append(phrase_boost_text(t, str(lc.definition["boost"].get("display_name", ""))))
	return out

func boost_text_override(card_def : Dictionary, for_boost_area : bool = false, side : int = -1) -> String:
	var boost = card_def.get("boost", {})
	var bname := str(boost.get("display_name", ""))
	if for_boost_area and str(card_def.get("id", "")) == "zsolt_gunblaze":
		return _seeing_red_text(card_def, side)
	if for_boost_area and PRINTED_BOOST_AREA_TEXT_BY_ID.has(str(card_def.get("id", ""))):
		return str(PRINTED_BOOST_AREA_TEXT_BY_ID[str(card_def.get("id", ""))]).replace("{attack}", _strike_card_name(side))
	if for_boost_area and PRINTED_BOOST_AREA_TEXT.has(bname):
		return str(PRINTED_BOOST_AREA_TEXT[bname]).replace("{attack}", _strike_card_name(side))
	return str(PRINTED_BOOST_TEXT.get(bname, ""))

# Zsolt's Seeing Red, worded for his life right now: what it would do if played now ("Draw 6, take
# another action" at 3 life, "Draw 1" at 20). `side`: whose (-1: the Zsolt in the match, you first).
func _seeing_red_text(card_def : Dictionary, side : int = -1) -> String:
	if side < 0:
		side = 1 if _side_deck_id(0) != "zsolt" and _side_deck_id(1) == "zsolt" else 0
	var pid := Enums.PlayerId.PlayerId_Player if side == 0 else Enums.PlayerId.PlayerId_Opponent
	var life := int(game.game_wrapper.get_player_life(pid)) if game.game_wrapper != null else 0
	var draw := 0
	var extra := false
	for e in card_def.get("boost", {}).get("effects", []):
		if not (e is Dictionary):
			continue
		var cond := str(e.get("condition", ""))
		var ca := int(e.get("condition_amount", 0))
		var met : bool = (cond == "life_equals" and life == ca) or (cond == "life_equal_or_below" and life <= ca) or cond == ""
		if not met:
			continue
		if str(e.get("effect_type", "")) == "draw":
			draw += int(e.get("amount", 0))
		elif str(e.get("effect_type", "")) == "bonus_action":
			extra = true
	var parts : Array = []
	if draw > 0:
		parts.append("Draw %d" % draw)
	if extra:
		parts.append("take another action" if not parts.is_empty() else "Take another action")
	return ", ".join(PackedStringArray(parts)) if not parts.is_empty() else "No effect at %d life" % life

# ---- Boost effects shown as status badges ---------------------------------------------------------
# A boost's unconditional during-strike stun immunity, ignore armor, ignore guard and dodge (at a
# fixed range) are shown as badges for as long as the boost is in play, and left out of the boost
# window's text. Fills `found` (kind -> true, or the label for "dodge") and returns the effects
# that are still to be listed as text.
func extract_badge_effects(effects : Array, found : Dictionary) -> Array:
	var out : Array = []
	for e in effects:
		if e is Dictionary and str(e.get("effect_type", "")) == "opponent_wild_swings" and not e.has("condition"):
			found["forces_wild"] = true # (Scramble: a WILD SWING badge on the opponent, see below)
			continue # (shown by the badge, not in the boost box)
		if not (e is Dictionary) or not _badge_timing_ok(e) or e.has("condition") \
				or e.has("override_description"):
			out.append(e)
			continue
		var rest = _strip_badge_chain(e.duplicate(true), found)
		if rest != null:
			rest["timing"] = e["timing"]
			out.append(rest)
	return out

# Badge effects are the boost's during-strike ones; also its lasting "can't be pushed or pulled" /
# "can't be moved past" (taking effect when it's played), and "the strike is Critical" when the
# attack is set (Unstoppable).
func _badge_timing_ok(e : Dictionary) -> bool:
	var timing := str(e.get("timing", ""))
	if timing == "during_strike":
		return true
	var kind := _badge_kind(e)
	if timing == "now" and kind in ["grounded", "barrier"]:
		return true
	return timing == "set_strike" and kind == "critical"

# In the boost box a boost goes by its boost name: effects that name the card by its attack
# name ("Hit: Add Issei Ougi: Sai to gauge" for Fuuga) name the boost instead.
func rename_boost_card_refs(effects : Array, card_def : Dictionary) -> Array:
	var bname := str(card_def.get("boost", {}).get("display_name", ""))
	if bname == "":
		return effects
	var out : Array = []
	for e in effects:
		out.append(_rename_ref(e, bname))
	return out

func _rename_ref(e, bname : String):
	if not (e is Dictionary):
		return e
	if not (str(e.get("effect_type", "")) in ["add_boost_to_gauge_on_strike_cleanup", "discard_this"]) and not e.has("and"):
		return e
	var d : Dictionary = e.duplicate(true)
	if str(d.get("effect_type", "")) in ["add_boost_to_gauge_on_strike_cleanup", "discard_this"] and d.has("card_name"):
		d["card_name"] = bname
	if d.has("and"):
		d["and"] = _rename_ref(d["and"], bname)
	return d

func _badge_kind(e : Dictionary) -> String:
	if e.has("condition") or e.get("opponent", false):
		return ""
	var t := str(e.get("effect_type", ""))
	if t == "dodge_at_range":
		if str(e.get("special_range", "")) == "OVERDRIVE_COUNT":
			return "dodge" # (Equals 0: its range is the Overdrive count, shown live: DODGE_LINK_OVERDRIVE)
		if e.get("from_buddy", false) or e.has("special_range") or not e.has("range_min") or not e.has("range_max"):
			return ""
		return "dodge"
	if t == "dodge_attacks":
		return "dodge"
	if t == "attack_is_ex":
		return "ex" # (Badass!: the EX badge, and +1 in the four EX stat gems)
	if t in ["ignore_push_and_pull", "ignore_push_and_pull_passive_bonus"]:
		return "grounded"
	if t == "opponent_cant_move_past":
		return "barrier"
	if STATUS_BADGES.has(t):
		return t
	return ""

# Takes the badge effects out of an "and" chain; returns what is left (null if nothing).
func _strip_badge_chain(e, found : Dictionary):
	if not (e is Dictionary):
		return null
	var rest = _strip_badge_chain(e["and"], found) if e.has("and") else null
	var kind := _badge_kind(e)
	if kind != "":
		if kind == "dodge":
			if str(e.get("special_range", "")) == "OVERDRIVE_COUNT":
				found["dodge"] = DODGE_LINK_OVERDRIVE
			else:
				found["dodge"] = "DODGE" if str(e.get("effect_type")) == "dodge_attacks" \
						else _dodge_range_label(int(e["range_min"]), int(e["range_max"]))
		else:
			found[kind] = true
		return rest
	if rest == null:
		e.erase("and")
	else:
		e["and"] = rest
	return e

# ---- Boosts that change the opponent's stats --------------------------------------------------
# A boost's unconditional during-strike change to the OPPONENT's stats ("Opponent +3 Power": Daijoubu!,
# Stylish, Zephyr, False Life, Enervation's -1 Range...) shows in the opponent's stat gems and is
# left out of the boost box, like a boost's own stat changes.
var _opp_boost_stats : Array = [{}, {}] # per side: stat -> [lo, hi], from the OTHER side's boosts
var _opp_stat_re : RegEx

func _opponent_stat_of(e : Dictionary) -> String:
	if _opp_stat_re == null:
		_opp_stat_re = RegEx.new()
		_opp_stat_re.compile("^(opponent_)?(power|speed|armor|guard|range)up(_opponent)?$")
	if e.has("condition") or e.get("describe_as_self", false):
		return ""
	var m := _opp_stat_re.search(str(e.get("effect_type", "")))
	if m == null:
		return ""
	if m.get_string(1) == "" and m.get_string(3) == "" and not e.get("opponent", false):
		return ""
	return m.get_string(2).capitalize()

# An effect's stat change as [lo, hi] (Range: amount and amount2), or [] when not a plain number.
func _stat_amounts(e : Dictionary, stat : String) -> Array:
	var a = e.get("amount", null)
	if a == null or not str(a).is_valid_float():
		return []
	var lo := int(float(str(a)))
	var hi := lo
	if stat == "Range" and e.has("amount2") and str(e["amount2"]).is_valid_float():
		hi = int(float(str(e["amount2"])))
	return [lo, hi]

# Takes a boost's opponent stat changes out of its effects (adding them up in `totals`); returns
# the effects still to be listed.
func extract_opponent_stat_effects(effects : Array, totals : Dictionary) -> Array:
	var out : Array = []
	for e in effects:
		if not (e is Dictionary) or str(e.get("timing", "")) != "during_strike" or e.has("condition") \
				or e.has("override_description"):
			out.append(e)
			continue
		var rest = _strip_opp_stat_chain(e.duplicate(true), totals)
		if rest != null:
			rest["timing"] = e["timing"]
			out.append(rest)
	return out

func _strip_opp_stat_chain(e, totals : Dictionary):
	if not (e is Dictionary):
		return null
	var rest = _strip_opp_stat_chain(e["and"], totals) if e.has("and") else null
	var stat := _opponent_stat_of(e)
	if stat != "":
		var a := _stat_amounts(e, stat)
		if not a.is_empty():
			var cur : Array = totals.get(stat, [0, 0])
			totals[stat] = [int(cur[0]) + int(a[0]), int(cur[1]) + int(a[1])]
			return rest
	if rest == null:
		e.erase("and")
	else:
		e["and"] = rest
	return e

# Game.update_boost_summary: what one side's boosts do to the other side's stats.
func set_opponent_boost_stats(target_side : int, totals : Dictionary) -> void:
	if _opp_boost_stats[target_side] == totals:
		return
	_opp_boost_stats[target_side] = totals.duplicate(true)
	_update_gem_values()

# A side's stat from the boosts in play (theirs and the opponent's), or [] when none change it.
func _boost_stat_total(side : int, stat : String) -> Array:
	var found := false
	var v := [0, 0]
	for d in [_boost_stats[side], _opp_boost_stats[side], _linked_boost_stats(side), _character_cond_stats(side)]:
		if d.has(stat):
			found = true
			v = [v[0] + int(d[stat][0]), v[1] + int(d[stat][1])]
	return v if found else []

# Boosts whose stat change follows the game, not a fixed number: Psycho Power (+1 Power per
# Gauge, up to 5: it changes as the gauge does) and Instant Hell Murder (+3 Speed while the
# boosts' Power bonuses come to +3 or more). Worked out each time the gems update; the gauge
# strip refreshes the gems when the gauge changes (refresh_gauge).
func _linked_boost_stats(side : int) -> Dictionary:
	var out := {}
	var ids : Array = _boost_card_ids[side]
	if ids.is_empty() or game.game_wrapper == null or game.game_wrapper.current_game == null:
		return out
	var db = game.game_wrapper.get_card_database()
	var pid := Enums.PlayerId.PlayerId_Player if side == 0 else Enums.PlayerId.PlayerId_Opponent
	var opp := Enums.PlayerId.PlayerId_Opponent if side == 0 else Enums.PlayerId.PlayerId_Player
	var conditional : Array = []
	for id in ids:
		var lc = db.get_card(id)
		if lc == null or str(lc.definition.get("boost", {}).get("boost_type", "")) != "continuous":
			continue
		for e in lc.definition["boost"].get("effects", []):
			if not (e is Dictionary) or str(e.get("timing", "")) != "during_strike":
				continue
			var et := str(e.get("effect_type", ""))
			if et == "powerup_per_gauge" and not e.has("condition"):
				var gauge := int(game.game_wrapper.get_player_gauge_size(opp if e.get("count_opponent", false) else pid))
				var amt := mini(gauge * int(e.get("amount", 1)), int(e.get("amount_max", 999)))
				var cur : Array = out.get("Power", [0, 0])
				out["Power"] = [int(cur[0]) + amt, int(cur[1]) + amt]
			elif str(e.get("condition", "")) == "total_powerup_greater_or_equal" and _is_plain_stat_effect_ignoring_condition(e):
				conditional.append(e)
	for stat in _move_counter_stats(side):
		var mc : Array = _move_counter_stats(side)[stat]
		var cur3 : Array = out.get(stat, [0, 0])
		out[stat] = [int(cur3[0]) + int(mc[0]), int(cur3[1]) + int(mc[1])]
	if not conditional.is_empty():
		# (the Power the boosts give: the fixed ones and the gauge-linked ones, positive only)
		var power := 0
		for d in [_boost_stats[side], out]:
			if d.has("Power"):
				power += maxi(0, int(d["Power"][0]))
		for e in conditional:
			if power >= int(e.get("condition_amount", 0)):
				var stat := str(e["effect_type"]).trim_suffix("up").capitalize()
				var amt2 := int(e.get("amount", 0))
				var cur2 : Array = out.get(stat, [0, 0])
				out[stat] = [int(cur2[0]) + amt2, int(cur2[1]) + amt2]
	return out

# Boosts that count the spaces their player moves (Ulrik's Thunderclap: Power, Static Charge:
# Armor): their bonus now, from the counters the game keeps on the boost cards.
func _move_counter_stats(side : int) -> Dictionary:
	var out := {}
	var ids : Array = _boost_card_ids[side]
	if ids.is_empty() or game.game_wrapper == null or game.game_wrapper.current_game == null:
		return out
	var db = game.game_wrapper.get_card_database()
	for id in ids:
		var lc = db.get_card(id)
		if lc == null:
			continue
		for e in lc.definition.get("boost", {}).get("effects", []):
			if not (e is Dictionary):
				continue
			var et := str(e.get("effect_type", ""))
			var stat := ""
			var n := 0
			if et == "powerup_bonus_move_power_counters":
				stat = "Power"
				n = int(lc.get_meta("bonus_move_power_counters", 0))
			elif et == "armorup_bonus_move_armor_counters":
				stat = "Armor"
				n = int(lc.get_meta("bonus_move_armor_counters", 0))
			if stat != "" and n != 0:
				var cur : Array = out.get(stat, [0, 0])
				out[stat] = [int(cur[0]) + n, int(cur[1]) + n]
	return out

func _is_plain_stat_effect_ignoring_condition(e : Dictionary) -> bool:
	return str(e.get("effect_type", "")) in ["powerup", "speedup", "armorup", "guardup"] \
			and str(e.get("amount", "")).is_valid_float() and not e.has("and")

# ---- A boost leaving play mid-strike -----------------------------------------------------------
# When a boost leaves play during a strike (Sukiyaki!'s "After: add this to gauge, undoing its
# effects"), the game takes back what it gave the strike: so do its gems and badges, as it goes.
var _boost_card_ids : Array = [[], []]

# Game.update_boost_summary: the cards in a side's boost area now.
func note_boost_cards(side : int, ids : Array) -> void:
	var gone : Array = []
	if _gem_strike and not _in_cleanup:
		for id in _boost_card_ids[side]:
			if not id in ids:
				gone.append(id)
	_boost_card_ids[side] = ids.duplicate()
	var changed := false
	for id in gone:
		var lc = game.game_wrapper.get_card_database().get_card(id)
		if lc == null or str(lc.definition.get("boost", {}).get("boost_type", "")) != "continuous":
			continue
		for e in lc.definition["boost"].get("effects", []):
			if e is Dictionary and str(e.get("timing", "")) == "during_strike":
				changed = _revert_boost_effect(side, e) or changed
	if changed:
		_update_gem_values()

# Takes back one of the boost's during-strike effects (and those chained to it) as the game does:
# its own stat changes (Range may be the opponent's), a range dodge, EX.
func _revert_boost_effect(side : int, e : Dictionary) -> bool:
	if e.has("condition"):
		return false # (it may never have applied)
	var any := false
	var et := str(e.get("effect_type", ""))
	match et:
		"powerup", "speedup", "armorup", "guardup", "rangeup":
			var tgt := (1 - side) if e.get("opponent", false) else side
			var stat := et.trim_suffix("up").capitalize()
			var a := _stat_amounts(e, stat)
			if not a.is_empty() and _strike_stats[tgt].has(stat):
				var cur : Array = _strike_stats[tgt][stat]
				_strike_stats[tgt][stat] = [int(cur[0]) - int(a[0]), int(cur[1]) - int(a[1])]
				any = true
		"dodge_at_range":
			if _strike_dodge[side]:
				_strike_dodge[side] = false
				if not _boost_status[side].has("dodge"):
					_hide_dodge(side)
				any = true
		"attack_is_ex":
			if _strike_status[side].has("ex"):
				_strike_status[side].erase("ex")
				if not _boost_status[side].has("ex"):
					_hide_status(side, "ex")
				any = true
	if e.get("and") is Dictionary:
		any = _revert_boost_effect(side, e["and"]) or any
	return any

func _boost_bbcode(card, for_boost_area : bool = false) -> String:
	var db = game.game_wrapper.get_card_database()
	var lc = db.get_card(card.card_id)
	if lc == null:
		return ""
	var printed := boost_text_override(lc.definition, for_boost_area)
	if printed != "":
		return printed
	var txt : String = join_stat_lines(str(GameStrings.get_boost_text(lc.definition["boost"].get("effects", []))).strip_edges())
	return color_stat_text(txt)

# Stat changes ("+1 Power", "Range -1", "+2-3 Range"...) in bold, in their stat's colour and
# with the stat capitalized, as in the boost reference. Used for the boost reference and the
# boost windows on the board. Text already inside a [color] tag is left as it is.
var _colored_span_re : RegEx
func color_stat_text(txt : String) -> String:
	if _stat_re == null:
		_stat_re = RegEx.new()
		_stat_re.compile("(?i)\\b(Range|Power|Speed|Armor|Guard)\\s*([+\\-]\\s*(?:\\d+|X)(?:\\s*-\\s*[+\\-]?\\d+)?)|([+\\-]\\s*(?:\\d+|X)(?:\\s*-\\s*[+\\-]?\\d+)?)\\s*(Range|Power|Speed|Armor|Guard)\\b")
		_colored_span_re = RegEx.new()
		_colored_span_re.compile("(?s)\\[color=[^\\]]*\\].*?\\[/color\\]")
	var out := ""
	var pos := 0
	for span in _colored_span_re.search_all(txt):
		out += _color_stats_plain(txt.substr(pos, span.get_start() - pos)) + span.get_string()
		pos = span.get_end()
	return out + _color_stats_plain(txt.substr(pos))

func _color_stats_plain(txt : String) -> String:
	var out := ""
	var pos := 0
	for m in _stat_re.search_all(txt):
		out += txt.substr(pos, m.get_start() - pos)
		var raw : String = m.get_string(1) if m.get_string(1) != "" else m.get_string(4)
		var stat := raw.capitalize()
		var shown := m.get_string()
		if m.get_string(1) != "":
			shown = stat + shown.substr(raw.length())
		else:
			shown = shown.substr(0, shown.length() - raw.length()) + stat
		out += "[b][color=%s]%s[/color][/b]" % [STAT_COLORS.get(stat, "#ffffff"), shown]
		pos = m.get_end()
	out += txt.substr(pos)
	return out

func _ref_cell_style(selected : bool, known_color = null) -> StyleBox:
	var sb : StyleBoxFlat
	if selected:
		sb = _style(Color(0.30, 0.10, 0.28, 0.9), Color(1.0, 0.2, 0.8), 3, 6)
	elif known_color is Color:
		# (a card of your deck whose place you know: outlined in its eye's colour)
		sb = _style(Color(0.04, 0.06, 0.14, 0.78), known_color, 3, 6)
	else:
		sb = _style(Color(0.04, 0.06, 0.14, 0.78), Color(0.7, 0.8, 1.0, 0.35), 1, 6)
	sb.set_content_margin_all(0)
	return sb

# The BOOSTS bars let taps through (to the red / blue Boost / Strike areas underneath) while
# they are empty, since there is nothing to show, and while a card is focused (the preview's
# controls come earlier in the scene tree and would otherwise lose those taps).
func _update_boost_zone_taps(force : bool = false) -> void:
	for pair in BOOST_ZONE_PAIRS:
		var zone = game.get_node_or_null(pair[0])
		var cards = game.get_node_or_null(pair[1])
		if zone == null or cards == null:
			continue
		var off : bool = cards.get_child_count() == 0 or (preview_button != null and preview_button.visible)
		if force or off != bool(zone.get_meta("phone_taps_off", false)):
			zone.set_meta("phone_taps_off", off)
			_set_tree_input_ignored(zone.get_node("OuterMargin"), off)
	# Phone controls: the minimized action menu shows nothing (its eye button is hidden), but its
	# empty box would still swallow taps on the top of the red / blue areas.
	var am = game.action_menu
	if am != null and GlobalSettings.phone_controls_active():
		var am_off : bool = not am.showing
		if am_off != bool(am.get_meta("phone_taps_off", false)):
			am.set_meta("phone_taps_off", am_off)
			_set_tree_input_ignored(am, am_off)

# ---- Opponent's action, spelled out in their bar ----------------------------------------
# Their hand isn't fanned out; instead the action they take (PREPARE, MOVE, STRIKE...) shows
# in big bold capitals where it used to be, for as long as that action lasts (at least 1.5s).
var _opp_action_label : Label = null
var _opp_action_text : String = ""
var _opp_action_shown_at : float = 0.0
var _opp_action_clear_at : float = -1.0
var _ui_turn : int = -1

# Animation-paced time (seconds): runs at ANIM_PACE, like the animations, so waits measured with it
# keep step with them.
func _now_s() -> float:
	return Time.get_ticks_msec() / 1000.0 * ANIM_PACE

# ---- Animation pace ------------------------------------------------------------------------------
# All animations (tweens, card flights / focus, banners, plates...) and the event pacing run at
# this speed (1.0 = as designed), without slowing the rest of the game (timers, clocks...) the way
# Engine.time_scale (the speed menu) does.
const ANIM_PACE := 0.75

# A wait (seconds) at the animation pace.
func _pt(t : float) -> float:
	return t / ANIM_PACE

# Every running tween plays at the animation pace.
func _pace_tweens() -> void:
	for tw in get_tree().get_processed_tweens():
		if tw.is_valid():
			tw.set_speed_scale(ANIM_PACE)

# Called by Game._handle_events for every game event, before it is handled. When the opponent
# takes an action, its name sweeps across the screen in a banner like STRIKE! does, and the
# returned delay (seconds) holds the action back until the banner has gone.
func on_game_event(event) -> float:
	var E = Enums.EventType
	var et = event["event_type"]
	# A card you draw mid-strike: the strike plate opens for it, and closes before what follows.
	if not event.get("phone_logged", false) and strike_stage != null:
		var dw : float = strike_stage.before_event(event)
		if dw > 0.0:
			return dw
	# Strike stars: the response waits until the first star has reached its spot.
	if not event.get("phone_logged", false) and strike_stage != null:
		var sw : float = strike_stage.response_wait(event)
		if sw > 0.0:
			return sw
	# The strike plate open after a hand pick closes before the strike's next result (life gem,
	# MISS) shows: this event waits for it.
	if not event.get("phone_logged", false) and strike_stage != null and not catching_up() \
			and strike_stage.close_before_result(event):
		return strike_stage.SLIDE_TIME + 0.05
	if not event.get("phone_logged", false):
		event["phone_logged"] = true
		_logged_new_action = -1
		_log_last_action(event)
		_track_multi_actions(event)
		_track_self_topdeck(event)
		if et in [E.EventType_Strike_Started, E.EventType_Strike_Started_Ex, E.EventType_Strike_WildStrike] \
				and not _gem_strike:
			_reset_ability_bonus()
			_apply_ability_strike(0 if int(event["event_player"]) == int(Enums.PlayerId.PlayerId_Player) else 1)
		elif et == E.EventType_AdvanceTurn:
			_ability_strike_pending = [false, false]
		if et in [E.EventType_Strike_Started, E.EventType_Strike_Started_Ex, E.EventType_Strike_WildStrike,
				E.EventType_Strike_Response, E.EventType_Strike_Response_Ex] \
				and int(event["event_player"]) == int(Enums.PlayerId.PlayerId_Player) and not game.observer_mode:
			_arm_prepay()
			_arm_strike_options()
			_arm_action_strike_look()
		elif et == E.EventType_Strike_Cleanup:
			_prepay_armed = {}
			_strike_look = {}
			_choice_armed = {}
		_track_stat_gems(event)
		if et == E.EventType_Move:
			_check_ua_after_pass(event)
		# (once the display has caught up, the gems are matched to the game's totals: changes
		# with no stat event of their own show too)
		if USE_STAT_GEMS and _gem_strike and _strike_revealed and gems_caught_up():
			_update_gem_values()
		if et == E.EventType_Strike_CharacterEffect:
			_note_ability_bonus(event)
		elif et == E.EventType_Strike_Cleanup:
			_reset_ability_bonus()
		_track_life_gem(event)
		_track_boost_linger(event)
		_track_opp_force_ask(event)
		if et == E.EventType_ChangeCards:
			_change_hold_armed_at = _now_s()
			_change_hold_seen_cards = false
		# A discard to be chosen (by either player): its cards get the DISCARD banner mid-strike.
		if et in [E.EventType_Strike_ChooseToDiscard, E.EventType_ChooseOpponentCardToDiscard]:
			_discard_choice_at = _now_s()
		# Advantage: a badge under the character who has it, until the next turn begins.
		if et == E.EventType_Strike_GainAdvantage:
			var adv_side := 0 if int(event["event_player"]) == int(Enums.PlayerId.PlayerId_Player) else 1
			_show_advantage(adv_side)
		elif et == E.EventType_AdvanceTurn:
			if strike_stage != null:
				strike_stage._dismiss_banner() # (never left up past a turn)
				strike_stage._strike_announced = false
				strike_stage._clear_stars()
			_hide_advantage(0)
			_hide_advantage(1)
			_end_strike_dodge(0)
			_end_strike_dodge(1)
			_hide_stun(0)
			_hide_stun(1)
			_end_strike_status()
		# Dodge: a coolant-green badge for the rest of the strike.
		# (Full Defense, dodge_from_opposite_buddy: only while Shield Knight is between the
		# players, which _update_shield_knight follows; the strike's own event is not used.)
		var buddy_dodge : bool = et == E.EventType_Strike_DodgeAttacksAtRange \
				and not str(event.get("extra_info2", "")) in ["", "<null>"]
		if buddy_dodge:
			pass # (a dodge counted from a token, e.g. Shield Boomerang's: up while it holds, see _update_strike_token_badges)
		elif et in [E.EventType_Strike_DodgeAttacks, E.EventType_Strike_DodgeAttacksAtRange]:
			var dodge_side := 0 if int(event["event_player"]) == int(Enums.PlayerId.PlayerId_Player) else 1
			_strike_dodge[dodge_side] = true
			var dlabel := _dodge_label(event)
			var dicon := ""
			if et == E.EventType_Strike_DodgeAttacksAtRange:
				var from_buddy := str(event.get("extra_info2", ""))
				if from_buddy == "Shield Knight":
					dicon = "shieldknight" # (the range is counted from Shield Knight: Shield Boomerang)
				elif from_buddy != "" and from_buddy != "<null>":
					dlabel += " " + from_buddy.to_upper()
				# Equals 0 (the range is the Overdrive count): "DODGE X LINK".
				var lo := int(event["number"])
				if from_buddy in ["", "<null>"] and str(_boost_status[dodge_side].get("dodge", "")) == DODGE_LINK_OVERDRIVE \
						and lo == _overdrive_count(dodge_side) and str(event.get("extra_info", "")) == str(lo):
					dlabel = DODGE_LINK_OVERDRIVE
			_show_dodge(dodge_side, dlabel, dicon)
		elif et == E.EventType_Strike_AttackDoesNotHit or et == E.EventType_Strike_Miss:
			# A side's attack misses (out of range, dodged), or an effect says it won't hit
			# (Nightmare Booster's Critical "Hit:", Guilty Paean...): MISS for the rest of the strike.
			var miss_side := 0 if int(event["event_player"]) == int(Enums.PlayerId.PlayerId_Player) else 1
			# (not for Block: it never hits by design, so its "miss" is no news)
			if not (et == E.EventType_Strike_Miss and _attack_never_hits(miss_side)):
				_strike_status[miss_side]["miss"] = true
				_show_status(miss_side, "miss")
		elif et == E.EventType_Strike_Stun:
			var stun_side := 0 if int(event["event_player"]) == int(Enums.PlayerId.PlayerId_Player) else 1
			_show_stun(stun_side)
		elif et == E.EventType_Strike_ExUp:
			# An effect made the attack EX (e.g. Badass!, Remiliss's ability): the EX badge for the
			# rest of the strike, and its mini star (as an EX strike's second card gets one; a
			# character ability that did it gets its own as well).
			var exup_side := 0 if int(event["event_player"]) == int(Enums.PlayerId.PlayerId_Player) else 1
			if strike_stage != null and not _strike_status[exup_side].has("ex"):
				strike_stage.add_mini_star(exup_side)
			show_ex_badge(exup_side == 0)
		elif et == E.EventType_Strike_OpponentCantMovePast and str(event.get("extra_info", "")) == "":
			# The opponent can't move past this player (not a buddy): BARRIER for the strike.
			var bar_side := 0 if int(event["event_player"]) == int(Enums.PlayerId.PlayerId_Player) else 1
			_strike_status[bar_side]["barrier"] = true
			_show_status(bar_side, "barrier")
		elif et == E.EventType_Strike_CardActivation:
			# The other attack activates: a temporary BARRIER from the first attack is over.
			var act_side := 0 if int(event["event_player"]) == int(Enums.PlayerId.PlayerId_Player) else 1
			var bar_owner := 1 - act_side
			if _temp_barrier[bar_owner]:
				_temp_barrier[bar_owner] = false
				_strike_status[bar_owner].erase("barrier")
				if not _boost_status[bar_owner].has("barrier"):
					_hide_status(bar_owner, "barrier")
		elif et == E.EventType_Strike_Critical:
			# Season 3: the Critical cost is paid (or an effect made it Critical).
			var crit_side := 0 if int(event["event_player"]) == int(Enums.PlayerId.PlayerId_Player) else 1
			_strike_status[crit_side]["critical"] = true
			_crit_card[crit_side] = int(event.get("number", -1))
			_show_status(crit_side, "critical")
			if strike_stage != null:
				strike_stage.add_status_tag(crit_side == 0, "CRITICAL")
				strike_stage.add_mini_star(crit_side)
		elif et == E.EventType_Strike_Infuse:
			if strike_stage != null:
				strike_stage.add_status_tag(int(event["event_player"]) == int(Enums.PlayerId.PlayerId_Player), "INFUSED")
				strike_stage.add_mini_star(0 if int(event["event_player"]) == int(Enums.PlayerId.PlayerId_Player) else 1)
		elif et == E.EventType_BlockMovement:
			# Can't move (a Wolf Trap, Halberdier...): ROOTED, until the effect ends.
			var root_side := 0 if int(event["event_player"]) == int(Enums.PlayerId.PlayerId_Player) else 1
			_set_rooted(root_side, str(event.get("reason", "")) if str(event.get("reason", "")) != "" else "all")
		elif et == E.EventType_Strike_StatusBadge and str(event.get("reason", "")) == "mini_star":
			# An effect that adds to the strike when used (Zsolt's Mad Dog, Press the Attack): a mini
			# star for that side.
			if strike_stage != null:
				strike_stage.add_mini_star(0 if int(event["event_player"]) == int(Enums.PlayerId.PlayerId_Player) else 1)
		elif et == E.EventType_Strike_StatusBadge and str(event.get("reason", "")) == "unrooted":
			var unroot_side := 0 if int(event["event_player"]) == int(Enums.PlayerId.PlayerId_Player) else 1
			_set_rooted(unroot_side, "")
		elif et == E.EventType_Strike_StatusBadge or et == E.EventType_Strike_Stun_Immunity:
			# Stun immunity, ignore armor, ignore guard: a badge for the rest of the strike.
			var st_side := 0 if int(event["event_player"]) == int(Enums.PlayerId.PlayerId_Player) else 1
			var kind := "stun_immunity" if et == E.EventType_Strike_Stun_Immunity else str(event.get("reason", ""))
			if kind == "speed_dodge":
				# Dodging by a speed comparison: the dodge badge, ">SPD" / "<SPD" (or the speed
				# threshold) telling which attacks it dodges.
				_strike_dodge[st_side] = true
				_show_dodge(st_side, str(event.get("extra_info", "DODGE")))
			elif kind == "barrier_temp":
				# A pull that stops at this character (Winter Mantis): BARRIER until the
				# opponent's attack activates, or the strike ends.
				_strike_status[st_side]["barrier"] = true
				_temp_barrier[st_side] = true
				_show_status(st_side, "barrier")
			elif kind == "dodge_normals":
				# Dodging Normals (Autonomic Response): DODGE and the bronze Normal-victory plate.
				_strike_dodge[st_side] = true
				_show_dodge(st_side, "DODGE", "normal_win")
			elif STATUS_BADGES.has(kind):
				_strike_status[st_side][kind] = true
				_show_status(st_side, kind)
		elif et == E.EventType_Strike_Cleanup:
			_end_strike_dodge(0)
			_end_strike_dodge(1)
			_hide_stun(0)
			_hide_stun(1)
			_end_strike_status()
			for rs in range(2):
				if _rooted[rs] == "in_range":
					_set_rooted(rs, "") # (Cave In: for the strike only)
		# Your own action gets its banner too, once you have confirmed it.
		if _logged_new_action == 0 and strike_stage != null:
			var mine := ""
			match et:
				E.EventType_Prepare: mine = "PREPARE"
				E.EventType_Move: mine = _move_banner(event)
				E.EventType_ChangeCards: mine = "CHANGE CARDS %d" % _change_count
				E.EventType_Exceed: mine = _exceed_word(0)
				E.EventType_ReshuffleDiscard: mine = "RESHUFFLE"
				E.EventType_Boost_Played: mine = "BOOST"
				E.EventType_CharacterAction:
					# (a strike through the strike pick's action button: its UA STRIKE banner says it)
					mine = "" if _action_strike_recent() else UNIQUE_ACTION_BANNER
				E.EventType_Transform_Added: mine = "TRANSFORM"
				E.EventType_Boost_Canceled: mine = "CANCEL"
			if mine != "" and not event.get("phone_banner_done", false):
				event["phone_banner_done"] = true
				return _banner_delay(et, strike_stage.show_action_banner(mine, 0))
	if event.get("phone_banner_done", false):
		return 0.0 # the banner already played; this is the held-back event coming through
	if et == E.EventType_ReshuffleDeck_Mulligan:
		_mulligan_done[0 if int(event["event_player"]) == int(Enums.PlayerId.PlayerId_Player) else 1] = true
	if et == E.EventType_AdvanceTurn:
		_in_cleanup = false
		_ui_turn = int(event["event_player"]) # whose turn it is now, as the UI plays it back
		if _opp_action_text != "" and _opp_action_clear_at < 0.0:
			_opp_action_clear_at = _now_s()
		return 0.0
	if event["event_player"] != Enums.PlayerId.PlayerId_Opponent:
		return 0.0
	# (The game engine runs a CPU's whole turn at once, so its own "active player" is already
	# yours again while their events are still being shown: follow the turn events instead.)
	if _ui_turn < 0:
		_ui_turn = int(game.game_wrapper.get_active_player())
	if _ui_turn != int(Enums.PlayerId.PlayerId_Opponent):
		return 0.0 # e.g. their strike response during your turn: not an action of theirs
	if et == E.EventType_Boost_ActionAfterBoost:
		# Their boost gives them another action: that one gets a banner of its own too.
		_opp_action_text = ""
		_opp_action_clear_at = -1.0
		return 0.0
	if et == E.EventType_Boost_Canceled:
		# They cancel their boost (to take another action): a CANCEL banner, and whatever they
		# do next counts as a new action with a banner of its own.
		if strike_stage == null:
			return 0.0
		_opp_action_text = ""
		_opp_action_clear_at = -1.0
		event["phone_banner_done"] = true
		return strike_stage.show_action_banner("CANCEL", 1)
	var txt := ""
	match et:
		E.EventType_Prepare: txt = "PREPARE"
		E.EventType_Move: txt = _move_banner(event)
		E.EventType_ChangeCards: txt = "CHANGE CARDS"
		E.EventType_Exceed: txt = _exceed_word(1)
		E.EventType_ReshuffleDiscard: txt = "RESHUFFLE"
		E.EventType_Boost_Played: txt = "BOOST"
		E.EventType_CharacterAction: txt = UNIQUE_ACTION_BANNER
		E.EventType_Transform_Added: txt = "TRANSFORM"
		E.EventType_Strike_Started: txt = "STRIKE"
		E.EventType_Strike_Started_Ex: txt = "EX STRIKE"
		E.EventType_Strike_WildStrike: txt = "WILD SWING"
	if txt == "":
		return 0.0
	# Only the action itself: effects during it (a push, a draw, a boost inside a strike...)
	# don't get a banner of their own.
	if _opp_action_text != "" and _opp_action_clear_at < 0.0:
		return 0.0
	_opp_action_text = txt
	_opp_action_shown_at = _now_s()
	_opp_action_clear_at = -1.0
	if txt in ["STRIKE", "EX STRIKE", "WILD SWING"]:
		return 0.0 # a strike already has its STRIKE! banner when the cards are revealed
	if strike_stage == null:
		return 0.0
	event["phone_banner_done"] = true
	return _banner_delay(et, strike_stage.show_action_banner(txt, 1))

# "MOVE 2": a move action's banner, with how many spaces it went.
func _move_banner(event) -> String:
	var n := int(event.get("extra_info", 0)) if str(event.get("extra_info", "")).is_valid_int() else 0
	return ("MOVE %d" % n) if n > 0 else "MOVE"

# ---- "Most recent action" boxes under the player names ------------------------------------
var _last_action : Array = ["", ""]        # text shown per side (0 = you, 1 = opponent)
var _last_action_kind : Array = ["", ""]   # what that action was ("strike", "character", ...)
var _last_action_open : Array = [true, true] # the next event of theirs is a new action
var _last_strike_card : Array = [-1, -1]   # their strike card, named once it is revealed
var _last_action_boxes : Array = [null, null]
var _logged_new_action : int = -1 # the side that just took a new action (set by _log_last_action)

func _log_last_action(event) -> void:
	var E = Enums.EventType
	var et = event["event_type"]
	var pid : int = int(event["event_player"])
	if et == E.EventType_AdvanceTurn:
		_last_action_open[0 if pid == int(Enums.PlayerId.PlayerId_Player) else 1] = true
		release_last_action_hold() # (never held past the strike's turn)
		return
	if pid != int(Enums.PlayerId.PlayerId_Player) and pid != int(Enums.PlayerId.PlayerId_Opponent):
		return
	var side := 0 if pid == int(Enums.PlayerId.PlayerId_Player) else 1
	var nm := _ref_player_name(side == 0)
	var num : int = int(event.get("number", -1))
	var db = game.game_wrapper.get_card_database()
	# A strike's cards are revealed: name the attack that was set.
	if et == E.EventType_Strike_Reveal:
		for sd in range(2):
			if _last_action_kind[sd] == "strike" and _last_strike_card[sd] >= 0:
				var cname : String = str(db.get_card_name(_last_strike_card[sd]))
				if cname != "":
					var how := "Wild Swung into" if str(_last_action[sd]).ends_with("Wild Swung") else "Struck with"
					var extra := " (Character Action)" if str(_last_action[sd]).ends_with("(Character Action)") else ""
					_set_last_action(sd, "%s %s %s%s" % [_ref_player_name(sd == 0), how, cname, extra], "strike_named")
		return
	if et == E.EventType_Strike_WildStrike and _last_action_kind[side] in ["strike", "strike_named"]:
		var wname : String = str(db.get_card_name(num)) if num >= 0 else ""
		_set_last_action(side, ("%s Wild Swung into %s" % [nm, wname]) if wname != "" else "%s Wild Swung" % nm, "strike_named")
		return
	# Only a player's own turn actions count (not a strike response or an effect in a strike).
	var turn : int = _ui_turn if _ui_turn >= 0 else int(game.game_wrapper.get_active_player())
	if turn != pid:
		return
	if et == E.EventType_Boost_Canceled:
		_set_last_action(side, "%s Canceled a boost" % nm, "cancel")
		_last_action_open[side] = true
		_logged_new_action = side
		return
	if et == E.EventType_Boost_ActionAfterBoost:
		_last_action_open[side] = true # the boost gave them another action
		return
	var is_strike : bool = et in [E.EventType_Strike_Started, E.EventType_Strike_Started_Ex, E.EventType_Strike_WildStrike]
	if not _last_action_open[side] and not (is_strike and _last_action_kind[side] == "character"):
		return
	var txt := ""
	var kind := "action"
	match et:
		E.EventType_Prepare: txt = "%s Prepared" % nm
		E.EventType_Move:
			# "Advanced 2" / "Retreated 3": the direction (toward / away from the opponent)
			# and the distance.
			var mv := int(event.get("extra_info", 0)) if str(event.get("extra_info", "")).is_valid_int() else 0
			var from_sq := int(event.get("extra_info2", -1)) if str(event.get("extra_info2", "")).is_valid_int() else -1
			var to_sq : int = int(event.get("number", -1))
			var other_id = Enums.PlayerId.PlayerId_Opponent if side == 0 else Enums.PlayerId.PlayerId_Player
			var opp_sq : int = int(game.game_wrapper.get_player_location(other_id))
			var verb := "Moved"
			if from_sq >= 0 and to_sq >= 0 and to_sq != from_sq and opp_sq != from_sq:
				verb = "Advanced" if signi(to_sq - from_sq) == signi(opp_sq - from_sq) else "Retreated"
			txt = ("%s %s %d" % [nm, verb, mv]) if mv > 0 else "%s %s" % [nm, verb]
		E.EventType_ChangeCards:
			var cf := int(event.get("extra_info", -1)) if str(event.get("extra_info", "")).is_valid_int() else -1
			txt = ("%s Changed Cards %d" % [nm, cf]) if cf >= 0 else "%s Changed Cards" % nm
		E.EventType_Exceed: txt = "%s Exceeded" % nm
		E.EventType_ReshuffleDiscard: txt = "%s Reshuffled" % nm
		E.EventType_Boost_Played:
			var bname := ""
			var lc = db.get_card(num) if num >= 0 else null
			if lc != null:
				bname = str(lc.definition.get("boost", {}).get("display_name", ""))
			txt = ("%s Boosted %s" % [nm, bname]) if bname != "" else "%s Boosted" % nm
		E.EventType_Transform_Added:
			txt = "%s Transformed" % nm
		E.EventType_CharacterAction:
			txt = "%s used their Character Action" % nm
			kind = "character"
		E.EventType_Strike_WildStrike:
			txt = "%s Wild Swung" % nm
			kind = "strike"
			_last_strike_card[side] = num
		E.EventType_Strike_Started, E.EventType_Strike_Started_Ex:
			txt = "%s %s" % [nm, "EX Struck" if et == E.EventType_Strike_Started_Ex else "Struck"]
			if _last_action_kind[side] == "character":
				txt += " (Character Action)"
			kind = "strike"
			_last_strike_card[side] = num
	if txt == "":
		return
	if side == 1 and kind == "strike":
		_last_action_hold[1] = true
	_set_last_action(side, txt, kind)
	_last_action_open[side] = false
	_logged_new_action = side

# The opponent's strike: their box keeps showing their previous action until the strike cards
# are turned face up (StrikeStage._flip_cards), then names the attack.
var _last_action_hold : Array = [false, false]
var _last_action_shown : Array = ["", ""]

func release_last_action_hold() -> void:
	_last_action_hold = [false, false]

func _set_last_action(side : int, txt : String, kind : String) -> void:
	_last_action[side] = txt
	_last_action_kind[side] = kind

func _update_last_action_boxes() -> void:
	for side in range(2):
		var box : PanelContainer = _last_action_boxes[side]
		if box == null or not is_instance_valid(box):
			box = PanelContainer.new()
			box.mouse_filter = Control.MOUSE_FILTER_IGNORE
			box.z_index = 5 # under strike cards and focused cards
			var sb := StyleBoxFlat.new()
			sb.bg_color = Color(0.04, 0.05, 0.1, 0.72)
			sb.border_color = Color(0.95, 0.8, 0.45, 0.85)
			sb.set_border_width_all(2)
			sb.set_corner_radius_all(10)
			sb.shadow_color = Color(0, 0, 0, 0.45)
			sb.shadow_size = 4
			sb.content_margin_left = 10.0
			sb.content_margin_right = 10.0
			sb.content_margin_top = 3.0
			sb.content_margin_bottom = 4.0
			box.add_theme_stylebox_override("panel", sb)
			var l := Label.new()
			l.name = "Text"
			l.mouse_filter = Control.MOUSE_FILTER_IGNORE
			l.add_theme_font_size_override("font_size", 18)
			l.add_theme_color_override("font_color", Color(1.0, 0.95, 0.82))
			l.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
			l.add_theme_constant_override("outline_size", 4)
			l.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
			l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
			l.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT if side == 0 else HORIZONTAL_ALIGNMENT_RIGHT
			l.clip_text = true
			box.add_child(l)
			backdrop.add_child(box)
			_last_action_boxes[side] = box
			# A tap on the box opens the match log (growing out of the box). The tap area is its
			# own button over the whole box plus a margin round it (a button inside the panel
			# would only cover the text, not the panel's padding), so it's easy to hit.
			var tap := _invisible_button()
			tap.name = "LastActionTap%d" % side
			tap.z_index = 6
			var box_ref : WeakRef = weakref(box)
			tap.pressed.connect(func():
				var bx = box_ref.get_ref()
				if bx != null:
					_open_log_from(bx.get_global_rect()))
			backdrop.add_child(tap)
			_last_action_taps[side] = tap
		var tap_btn : Button = _last_action_taps[side]
		var lab : Label = box.get_node("Text")
		var txt : String = _last_action[side]
		if _last_action_hold[side]:
			txt = _last_action_shown[side] # (their strike isn't shown until its card is face up)
		else:
			_last_action_shown[side] = txt
		box.visible = txt != ""
		if tap_btn != null and is_instance_valid(tap_btn):
			tap_btn.visible = box.visible
		if not box.visible:
			continue
		# A fixed height; the width fits the text, growing up to the edge of the TURN switch.
		# Text too long for that shrinks (down to 14) and then trims.
		var max_w := _last_action_box_w()
		var f : Font = lab.get_theme_font("font")
		if lab.text != txt:
			lab.text = txt
			var fs := 20
			while fs > 14 and f.get_string_size(txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x + 22.0 > max_w:
				fs -= 1
			lab.add_theme_font_size_override("font_size", fs)
		var text_w : float = f.get_string_size(txt, HORIZONTAL_ALIGNMENT_LEFT, -1, lab.get_theme_font_size("font_size")).x
		var sz := Vector2(clampf(ceilf(text_w + 22.0), LAST_ACTION_H, max_w), LAST_ACTION_H)
		lab.custom_minimum_size = Vector2(sz.x - 20.0, 0.0)
		box.custom_minimum_size = sz
		box.size = sz
		# Just under the name: yours at the left edge, theirs at the right edge.
		var y := stage_y + 36.0
		box.position = Vector2(LAST_ACTION_EDGE, y) if side == 0 else Vector2(W - LAST_ACTION_EDGE - sz.x, y)
		if tap_btn != null and is_instance_valid(tap_btn):
			# Reaches the screen edge, a little above and below, and over to the TURN track (however
			# short the box is).
			var inner : float = max_w - sz.x + LAST_ACTION_TAP_INNER
			var tr := Rect2(box.position, sz)
			tr = tr.grow_individual(
					LAST_ACTION_EDGE if side == 0 else inner,
					LAST_ACTION_TAP_V,
					inner if side == 0 else LAST_ACTION_EDGE,
					LAST_ACTION_TAP_V)
			tap_btn.position = tr.position
			tap_btn.size = tr.size

const LAST_ACTION_H := 40.0 # (fixed height of the last-action boxes)
const LAST_ACTION_EDGE := 6.0      # (gap to the screen edge)
const LAST_ACTION_TAP_V := 8.0     # (extra tap height above and below)
const LAST_ACTION_TAP_INNER := 2.0 # (the tap area stops this far short of the TURN switch)
const LAST_ACTION_TRACK_GAP := 4.0 # (gap between the widest box and the TURN switch)
var _last_action_taps : Array = [null, null]

# The widest a last-action box gets: from its screen edge to just short of the TURN switch.
func _last_action_box_w() -> float:
	var track_half := TURN_BADGE_W + TURN_KNOB_GAP + TURN_TRACK_PAD
	return floorf(W / 2.0 - LAST_ACTION_EDGE - track_half - LAST_ACTION_TRACK_GAP)

func _update_opp_action() -> void:
	var g = game
	if _opp_action_label == null:
		_opp_action_label = Label.new()
		_opp_action_label.add_theme_font_override("font", load("res://scenes/game/badge_font.gd").make_font())
		_opp_action_label.add_theme_color_override("font_color", Color(1.0, 0.92, 0.55))
		_opp_action_label.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.95))
		_opp_action_label.add_theme_constant_override("outline_size", 10)
		_opp_action_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_opp_action_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		_opp_action_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_opp_action_label.z_index = 8 # under a focused card (z 10)
		backdrop.add_child(_opp_action_label)
	var now := _now_s()
	if _opp_action_text != "" and _opp_action_clear_at < 0.0 \
			and _ui_turn == int(Enums.PlayerId.PlayerId_Player) \
			and not g.game_wrapper.has_active_strike():
		_opp_action_clear_at = maxf(now, _opp_action_shown_at + 1.5)
	if _opp_action_clear_at >= 0.0 and now >= _opp_action_clear_at:
		_opp_action_text = ""
		_opp_action_clear_at = -1.0
	var slot := _bottom_slot_size()
	var left := _opp_icon_pos(0).x + slot.x + 6.0
	var right := _opp_hand_right_x() - 6.0
	var rect := Rect2(left, _opp_icon_pos(0).y, right - left, slot.y)
	_opp_action_label.position = rect.position
	_opp_action_label.size = rect.size
	if _opp_action_label.text != _opp_action_text:
		_opp_action_label.text = _opp_action_text
		var font : Font = _opp_action_label.get_theme_font("font")
		var fs := 54
		while fs > 20 and font.get_string_size(_opp_action_text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x > rect.size.x - 8.0:
			fs -= 2
		_opp_action_label.add_theme_font_size_override("font_size", fs)
	_opp_action_label.visible = false # (the action is announced with a banner now)

# Boost windows: as see-through as the ice bonus box. While a strike's metal plate is closed,
# an open reference window or card preview (drawn above it) also gets the taps.
const BOOST_ZONES : Array[String] = ["PlayerBoostZone", "OpponentBoostZone"]
const BOOST_ZONE_PAIRS := [["PlayerBoostZone", "AllCards/PlayerBoosts"], ["OpponentBoostZone", "AllCards/OpponentBoosts"]]

func _update_strike_overlays() -> void:
	for zn in BOOST_ZONES:
		var zone = game.get_node_or_null(zn)
		if zone == null:
			continue
		# The wood / fire backdrop (every copy of it; the text isn't faded).
		for fire in zone.get_children():
			if fire is Control and fire.get_script() != null and str(fire.get_script().resource_path).ends_with("boost_fire.gd"):
				if not is_equal_approx(fire.modulate.a, 0.55):
					fire.modulate.a = 0.55
	if strike_stage == null or strike_stage.plate == null or not is_instance_valid(strike_stage.plate):
		return
	var window_open : bool = game.card_popout_parent.get_child_count() > 0 \
			or (popout_preview_root != null and is_instance_valid(popout_preview_root))
	var want : int = Control.MOUSE_FILTER_IGNORE if window_open else Control.MOUSE_FILTER_STOP
	for half in [strike_stage._left, strike_stage._right]:
		if half != null and is_instance_valid(half) and half.mouse_filter != want:
			half.mouse_filter = want

# ---- Your known hand cards ----------------------------------------------------------------
# A hand card the opponent knows about gets a green eye on its face, just under the guard
# value (left column), so it is seen while the hand is fanned out.
const KNOWN_EYE_POS := Vector2(-125.0 + 0.12 * 250.0, -175.0 + 0.71 * 350.0) # card-local centre
const KNOWN_EYE_SIZE := 46.0
const KNOWN_EYE_CLEAR_ZONES : Array[String] = ["AllCards/PlayerDiscards", "AllCards/PlayerGauge", "AllCards/Striking", "AllCards/PlayerBoosts", "AllCards/PlayerDeck", "AllCards/PlayerSealed"]

# ---- In-range glow (Phone Toggles) ----------------------------------------------------------
# Hand cards that would reach the opponent if you struck with them now (RangePreview) get a faint
# white halo that starts at the card's edge and fades outward (the card's size and outline don't
# change). Recomputed only when
# something it depends on changes (positions, hands, gauge, boosts, ...).
const RangePreviewScript = preload("res://scenes/game/range_preview.gd")
const RANGE_GLOW_NAME := "PhoneRangeGlow"
# Halo layers: [how far out from the card's edge, alpha, colour (optional)] (card pixels; a card
# is 250 wide). They overlap near the edge, so the halo is brightest there and fades outward.
# (White throughout; the hand cards' shadows give it contrast.)
const RANGE_GLOW_LAYERS := [[3, 0.75], [6, 0.4], [10, 0.18]]
var _range_glow_key : String = ""
var _range_glow_hits : Dictionary = {} # card id -> true
var _range_glow_cards : Array = [] # (the cards glowing now)

func _local_game():
	var cg = game.game_wrapper.current_game
	if cg == null:
		return null
	if cg is LocalGame:
		return cg
	if "local_game" in cg:
		return cg.local_game
	return null

func _range_glow_state_key(lg, me, opp, zone) -> String:
	var parts : Array = [me.arena_location, opp.arena_location, me.extra_width, opp.extra_width,
		me.gauge.size(), me.hand.size(), me.exceeded, opp.exceeded, opp.overdrive.size(),
		me.movement_limit, me.cannot_move, opp.ignore_push_and_pull, me.specials_invalid,
		me.cards_invalid_during_strike.size()]
	for p in [me, opp]:
		for b in p.get_continuous_boosts_and_transforms():
			parts.append(b.id)
		parts.append("|")
		parts.append(p.get_buddy_location())
	for c in zone.get_children():
		if c is CardBase:
			parts.append(c.card_id)
	return str(parts)

func _update_range_glows() -> void:
	var zone = game.get_hand_zone(true)
	if zone == null:
		return
	var lg = _local_game()
	var on : bool = toggle_range_glow and not game.observer_mode and lg != null and not lg.game_over
	var me = null
	var opp = null
	if on:
		me = game.game_wrapper._get_player(Enums.PlayerId.PlayerId_Player)
		opp = game.game_wrapper._get_player(Enums.PlayerId.PlayerId_Opponent)
		on = me != null and opp != null
	# During a strike only while your attack is still to be chosen (responding to the opponent's
	# strike): once it's set, the glow goes until the strike is over.
	if on and lg.active_strike != null:
		on = lg.active_strike.get_player_card(me) == null
	if on:
		var key := _range_glow_state_key(lg, me, opp, zone)
		if key != _range_glow_key:
			_range_glow_key = key
			_range_glow_hits.clear()
			_range_glow_fast.clear()
			var fast_at : int = _speed_accent_threshold(_current_range(me, opp))
			for c in zone.get_children():
				if c is CardBase and c.card_id >= 0:
					var gc = lg.card_db.get_card(c.card_id)
					if gc != null and not _attack_known_invalid(me, gc) and RangePreviewScript.card_can_hit(lg, me, opp, gc):
						_range_glow_hits[c.card_id] = true
						# (with the Speed your boosts and character add, e.g. Cross +1 Speed at range 1)
						var spd : int = RangePreviewScript.card_speed(lg, me, opp, gc)
						if spd >= 0 and spd >= fast_at:
							_range_glow_fast[c.card_id] = true
	else:
		_range_glow_key = ""
	var shown : Array = []
	for c in zone.get_children():
		if c is CardBase:
			# (not while selected: the white glow under the green selection halo made the
			# selected outline look paler on cards that are in range)
			var glow : bool = on and _range_glow_hits.has(c.card_id) and c.is_front_showing() \
					and c.state != CardBase.CardState.CardState_DrawingToHand and not bool(c.selected)
			_set_range_glow(c, glow)
			_set_speed_accent(c, glow and _range_glow_fast.has(c.card_id))
			if glow:
				shown.append(c)
	# Cards that left the hand lose their glow.
	for c in _range_glow_cards:
		if is_instance_valid(c) and not c in shown:
			_set_range_glow(c, false)
			_set_speed_accent(c, false)
	_range_glow_cards = shown

# An attack that would be invalid if you struck with it now (Nagoriyuki's Specials while exceeded,
# a card named invalid this strike, one that must be set from your boosts): it gets no "can hit"
# glow.
func _attack_known_invalid(me, gc) -> bool:
	var def : Dictionary = gc.definition
	if str(def.get("type", "")) == "special" and me.specials_invalid:
		return true
	if str(def.get("display_name", "")) in me.cards_invalid_during_strike:
		return true
	if def.get("must_set_from_boost", false):
		return true
	return false

# ---- Speed accent on the in-range glow ------------------------------------------------------
# A card in range that is also fast for that range gets the middle third of its glow's left edge
# in yellow, fading into the white above and below: speed 7+ at range 1, 6+ at range 2, 5+ at
# range 3, 4+ at range 4 or more (counting the Speed boosts and the character add).
const SPEED_ACCENT_NAME := "PhoneSpeedAccent"
const SPEED_ACCENT_COLOR := Color(1.0, 0.86, 0.2)
# The yellow starts fading in this far down the card's left edge (and ends as far from the bottom);
# solid over the middle SPEED_ACCENT_SOLID of the edge.
const SPEED_ACCENT_SPAN := 0.10
const SPEED_ACCENT_SOLID := 0.25
const SPEED_ACCENT_SOLID_FROM := ((1.0 - SPEED_ACCENT_SOLID) / 2.0 - SPEED_ACCENT_SPAN) / (1.0 - 2.0 * SPEED_ACCENT_SPAN)
var _range_glow_fast : Dictionary = {}

func _speed_accent_threshold(rng : int) -> int:
	if rng <= 1:
		return 7
	if rng == 2:
		return 6
	if rng == 3:
		return 5
	return 4

# The range between the fighters now (nearest spaces, for characters wider than one space).
func _current_range(me, opp) -> int:
	var best := 99
	for a in range(me.arena_location - me.extra_width, me.arena_location + me.extra_width + 1):
		for b in range(opp.arena_location - opp.extra_width, opp.arena_location + opp.extra_width + 1):
			best = mini(best, absi(a - b))
	return best

func _set_speed_accent(card : CardBase, show : bool) -> void:
	var acc := card.card_features.get_node_or_null(SPEED_ACCENT_NAME) as Control
	if acc == null:
		if not show:
			return
		var cont := card.card_features.get_node_or_null("CardContainer") as Control
		if cont == null:
			return
		acc = Control.new()
		acc.name = SPEED_ACCENT_NAME
		acc.mouse_filter = Control.MOUSE_FILTER_IGNORE
		# (the same bands as the white glow, widest first, so it reads as part of that border)
		var ordered : Array = RANGE_GLOW_LAYERS.duplicate()
		ordered.sort_custom(func(a, b): return int(a[0]) > int(b[0]))
		for layer in ordered:
			# (each band fades from the white glow into yellow and back along the edge: clear at its
			# ends, solid yellow over the middle third)
			var a := minf(1.0, float(layer[1]) + 0.2)
			var grad := Gradient.new()
			grad.offsets = PackedFloat32Array([0.0, SPEED_ACCENT_SOLID_FROM, 1.0 - SPEED_ACCENT_SOLID_FROM, 1.0])
			grad.colors = PackedColorArray([Color(SPEED_ACCENT_COLOR, 0.0), Color(SPEED_ACCENT_COLOR, a),
					Color(SPEED_ACCENT_COLOR, a), Color(SPEED_ACCENT_COLOR, 0.0)])
			var gt := GradientTexture2D.new()
			gt.gradient = grad
			gt.width = 4
			gt.height = 128
			gt.fill_from = Vector2(0.0, 0.0)
			gt.fill_to = Vector2(0.0, 1.0)
			var r := TextureRect.new()
			r.mouse_filter = Control.MOUSE_FILTER_IGNORE
			r.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			r.stretch_mode = TextureRect.STRETCH_SCALE
			r.texture = gt
			r.set_meta("band", int(layer[0]))
			acc.add_child(r)
		card.card_features.add_child(acc)
		card.card_features.move_child(acc, cont.get_index()) # (just behind the card, over the glow)
	acc.visible = show
	if show:
		var cont2 := card.card_features.get_node_or_null("CardContainer") as Control
		if cont2 != null and cont2.size.y > 0.0:
			# (from SPEED_ACCENT_SPAN of the way down to as far from the bottom; solid in the middle)
			var top : float = cont2.size.y * SPEED_ACCENT_SPAN
			var h : float = cont2.size.y - 2.0 * top
			for r in acc.get_children():
				var w := float(int(r.get_meta("band", 3)))
				r.position = Vector2(cont2.position.x - w, cont2.position.y + top)
				r.size = Vector2(w + 2.0, h)

func _set_range_glow(card : CardBase, show : bool) -> void:
	_set_edge_halo(card, RANGE_GLOW_NAME, Color.WHITE, RANGE_GLOW_LAYERS, show)

# A halo around a card that starts exactly at the card's edge and reaches outward: each layer is a
# rounded border drawn just outside the card (`[how far out, alpha]`, card pixels), so the layers
# overlap near the edge and fade further out. Drawn behind the card, so the card keeps its size
# and outline. Halos made later are drawn over earlier ones.
func _set_edge_halo(card : CardBase, node_name : String, color : Color, layers : Array, show : bool) -> void:
	var halo := card.card_features.get_node_or_null(node_name) as Control
	if halo == null:
		if not show:
			return
		var container := card.card_features.get_node_or_null("CardContainer") as Control
		if container == null:
			return
		halo = Control.new()
		halo.name = node_name
		halo.mouse_filter = Control.MOUSE_FILTER_IGNORE
		# (widest first, so the bands nearer the card are drawn over the outer ones)
		var ordered : Array = layers.duplicate()
		ordered.sort_custom(func(a, b): return int(a[0]) > int(b[0]))
		for layer in ordered:
			var w := int(layer[0])
			var p := Panel.new()
			p.mouse_filter = Control.MOUSE_FILTER_IGNORE
			p.set_anchors_preset(Control.PRESET_FULL_RECT)
			p.offset_left = -w
			p.offset_top = -w
			p.offset_right = w
			p.offset_bottom = w
			var sb := StyleBoxFlat.new()
			sb.draw_center = false
			sb.set_corner_radius_all(int(ROUNDED_CARD_RADIUS) + w)
			sb.set_border_width_all(w)
			sb.border_color = Color(layer[2] if layer.size() > 2 else color, float(layer[1]))
			sb.anti_aliasing = true
			p.add_theme_stylebox_override("panel", sb)
			halo.add_child(p)
		card.card_features.add_child(halo)
		card.card_features.move_child(halo, container.get_index()) # (just behind the card)
	halo.visible = show
	if show:
		# Matches the card's container (the card's real size; it can still be settling when the
		# halo is first made).
		var cont := card.card_features.get_node_or_null("CardContainer") as Control
		if cont != null and cont.size.x > 0.0 and cont.size.y > 0.0 \
				and (halo.position != cont.position or halo.size != cont.size):
			halo.position = cont.position
			halo.size = cont.size

# ---- The strike card in focus: a gold halo ----------------------------------------------------
# The game lights the strike card whose effects are resolving with its backlight (a flat yellow
# rectangle behind the card). On the phone that is drawn as a gold halo instead, starting at the
# card's rounded edge and fading outward, pulsing gently. (The backlight is still what says the
# card is lit; it is only made invisible. A backlight restyled for something else, e.g. a card
# stopping at the screen center, is left alone.)
const STRIKE_HALO_NAME := "PhoneStrikeHalo"
const STRIKE_HALO_COLOR := Color(1.0, 0.85, 0.3)
# A thin, smooth rounded gold line just outside the card's edge, with a soft blurred glow around it
# (card pixels; a card is 250 wide).
const STRIKE_HALO_LINE := 2
const STRIKE_HALO_GLOW := 14
var _strike_halo_cards : Array = []

func _update_strike_highlights() -> void:
	var zone = game.get_node_or_null("AllCards/Striking")
	var shown : Array = []
	if zone != null:
		for c in zone.get_children():
			if not c is CardBase or c.backlight == null:
				continue
			var bl : Panel = c.backlight
			# (a card glowing at the screen center uses the same panel: that one is left alone)
			var lit : bool = bl.visible and not bl.has_meta("phone_center_glow") and c.card_features.visible
			if lit:
				bl.self_modulate.a = 0.0
				shown.append(c)
			elif bl.self_modulate.a == 0.0 and not bl.visible:
				bl.self_modulate.a = 1.0
			_set_strike_glow(c, lit)
	for c in _strike_halo_cards:
		if is_instance_valid(c) and not c in shown:
			_set_strike_glow(c, false)
			if c.backlight != null:
				c.backlight.self_modulate.a = 1.0
	_strike_halo_cards = shown
	var pulse := 0.72 + 0.28 * sin(Time.get_ticks_msec() / 1000.0 * 3.2)
	for c in shown:
		var h = c.card_features.get_node_or_null(STRIKE_HALO_NAME)
		if h != null:
			h.modulate.a = pulse

func _set_strike_glow(card : CardBase, show : bool) -> void:
	var halo := card.card_features.get_node_or_null(STRIKE_HALO_NAME) as Panel
	var cont := card.card_features.get_node_or_null("CardContainer") as Control
	if halo == null:
		if not show or cont == null:
			return
		halo = Panel.new()
		halo.name = STRIKE_HALO_NAME
		halo.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var sb := StyleBoxFlat.new()
		sb.draw_center = false
		sb.set_border_width_all(STRIKE_HALO_LINE)
		sb.border_color = STRIKE_HALO_COLOR
		sb.set_corner_radius_all(int(ROUNDED_CARD_RADIUS) + STRIKE_HALO_LINE)
		sb.corner_detail = 16
		sb.anti_aliasing = true
		sb.shadow_color = Color(STRIKE_HALO_COLOR, 0.75)
		sb.shadow_size = STRIKE_HALO_GLOW
		halo.add_theme_stylebox_override("panel", sb)
		card.card_features.add_child(halo)
		card.card_features.move_child(halo, cont.get_index()) # (just behind the card)
	halo.visible = show
	if show and cont != null and cont.size.x > 0.0:
		var pos := cont.position - Vector2(STRIKE_HALO_LINE, STRIKE_HALO_LINE)
		var sz := cont.size + Vector2(STRIKE_HALO_LINE, STRIKE_HALO_LINE) * 2.0
		if halo.position != pos or halo.size != sz:
			halo.position = pos
			halo.size = sz

# ---- Selected hand cards: green border along the card's outer edge ---------------------------
# The game marks a selected card with a thin green border texture inside the card's edge; in the
# hand that is replaced by a green halo that starts at the card's outer edge, like the in-range
# glow (and drawn over it). The texture is hidden (not removed) only while the card is in the hand.
const SELECT_HALO_NAME := "PhoneSelectHalo"
const SELECT_HALO_COLOR := Color(0.357, 1.0, 0.0) # (the green of the game's selection border)
const SELECT_HALO_LAYERS := [[2, 0.95], [5, 0.45], [9, 0.18]]
var _select_halo_cards : Array = []

# ---- Hand card shadows ----------------------------------------------------------------------
# Each card in your hand casts a small dark grey shadow down and to the left, over the card it
# overlaps, so the cards stand apart: copies of the card's rounded shape, each shifted a little
# further, drawn behind the card (and behind its halos), so only the shifted parts show. They
# overlap most at the card's edge, so the shadow is darkest there and lightens toward its edge.
const HAND_SHADOW_NAME := "PhoneHandShadow"
const HAND_SHADOW_COLOR := Color(0.1, 0.1, 0.1)
const HAND_SHADOW_OFFSET := Vector2(-5, 3) # (the full reach; card pixels, a card is 250 wide)
const HAND_SHADOW_STEPS := 6
const HAND_SHADOW_STEP_ALPHA := 0.2 # (each copy; at the card's edge they all add up)
var _hand_shadow_cards : Array = []

func _update_hand_shadows() -> void:
	var zone = game.get_hand_zone(true)
	if zone == null:
		return
	var shown : Array = []
	for c in zone.get_children():
		if not c is CardBase:
			continue
		var in_hand : bool = c.state == CardBase.CardState.CardState_InHand or (c.return_state == CardBase.CardState.CardState_InHand \
				and c.state in [CardBase.CardState.CardState_Focusing, CardBase.CardState.CardState_Unfocusing])
		var on : bool = in_hand and c.card_features.visible
		_set_hand_shadow(c, on)
		if on:
			shown.append(c)
	# Strike cards cast the same shadow onto the metal plates.
	var striking = game.get_node_or_null("AllCards/Striking")
	if striking != null:
		for c in striking.get_children():
			if c is CardBase and c.state == CardBase.CardState.CardState_InStrike and c.card_features.visible:
				_set_hand_shadow(c, true)
				shown.append(c)
	for c in _hand_shadow_cards:
		if is_instance_valid(c) and not c in shown:
			_set_hand_shadow(c, false)
	_hand_shadow_cards = shown

func _set_hand_shadow(card : CardBase, show : bool) -> void:
	var sh := card.card_features.get_node_or_null(HAND_SHADOW_NAME) as Control
	var cont := card.card_features.get_node_or_null("CardContainer") as Control
	if sh == null:
		if not show or cont == null:
			return
		sh = Control.new()
		sh.name = HAND_SHADOW_NAME
		sh.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var sb := StyleBoxFlat.new()
		sb.bg_color = Color(HAND_SHADOW_COLOR, HAND_SHADOW_STEP_ALPHA)
		sb.set_corner_radius_all(int(ROUNDED_CARD_RADIUS))
		sb.anti_aliasing = true
		sh.set_meta("sb", sb)
		sh.set_meta("grow", 0)
		for i in range(1, HAND_SHADOW_STEPS + 1):
			var p := Panel.new()
			p.mouse_filter = Control.MOUSE_FILTER_IGNORE
			p.set_anchors_preset(Control.PRESET_FULL_RECT)
			var off : Vector2 = HAND_SHADOW_OFFSET * float(i) / HAND_SHADOW_STEPS
			p.offset_left = off.x
			p.offset_right = off.x
			p.offset_top = off.y
			p.offset_bottom = off.y
			p.add_theme_stylebox_override("panel", sb)
			sh.add_child(p)
		card.card_features.add_child(sh)
		# (behind the card and every halo behind it)
		var at := cont.get_index()
		for n in [RANGE_GLOW_NAME, SELECT_HALO_NAME, STRIKE_HALO_NAME]:
			var h := card.card_features.get_node_or_null(n)
			if h != null:
				at = mini(at, h.get_index())
		card.card_features.move_child(sh, at)
	sh.visible = show
	if not show or cont == null or cont.size.x <= 0.0:
		return
	# A card with a halo (in range, selected) casts its shadow from the halo's outer edge, so the
	# outline pops too.
	var grow := 0
	for pair in [[RANGE_GLOW_NAME, RANGE_GLOW_LAYERS], [SELECT_HALO_NAME, SELECT_HALO_LAYERS],
			[STRIKE_HALO_NAME, [[STRIKE_HALO_LINE]]]]:
		var h := card.card_features.get_node_or_null(pair[0]) as Control
		if h != null and h.visible:
			for layer in pair[1]:
				grow = maxi(grow, int(layer[0]))
	if int(sh.get_meta("grow", 0)) != grow:
		sh.set_meta("grow", grow)
		(sh.get_meta("sb") as StyleBoxFlat).set_corner_radius_all(int(ROUNDED_CARD_RADIUS) + grow)
	var pos := cont.position - Vector2(grow, grow)
	var sz := cont.size + Vector2(grow, grow) * 2.0
	if sh.position != pos or sh.size != sz:
		sh.position = pos
		sh.size = sz

func _update_select_halos() -> void:
	var zone = game.get_hand_zone(true)
	if zone == null:
		return
	var in_hand : Array = []
	for c in zone.get_children():
		if not c is CardBase:
			continue
		in_hand.append(c)
		var tex := c.get_node_or_null("CardFocusFeatures/CardContainer/SelectedBorder") as CanvasItem
		if tex != null and tex.self_modulate.a != 0.0:
			tex.self_modulate.a = 0.0
		_set_edge_halo(c, SELECT_HALO_NAME, SELECT_HALO_COLOR, SELECT_HALO_LAYERS, bool(c.selected))
		_set_edge_halo(c, PREPAY_HALO_NAME, PREPAY_HALO_COLOR, SELECT_HALO_LAYERS, c in _prepay and not bool(c.selected))
	# Cards that left the hand: their halo goes, and the game's own border comes back.
	for c in _select_halo_cards:
		if is_instance_valid(c) and not c in in_hand:
			_set_edge_halo(c, SELECT_HALO_NAME, SELECT_HALO_COLOR, SELECT_HALO_LAYERS, false)
			_set_edge_halo(c, PREPAY_HALO_NAME, PREPAY_HALO_COLOR, SELECT_HALO_LAYERS, false)
			var tex := c.get_node_or_null("CardFocusFeatures/CardContainer/SelectedBorder") as CanvasItem
			if tex != null:
				tex.self_modulate.a = 1.0
	_select_halo_cards = in_hand

func _update_hand_known_eyes() -> void:
	var g = game
	if g.observer_mode:
		return
	var zone = g.get_hand_zone(true)
	if zone == null:
		return
	var info = g.game_wrapper.get_player_public_hand_info(Enums.PlayerId.PlayerId_Player)
	var left : Dictionary = {}
	for k in info["known"]:
		left[k] = int(info["known"][k])
	var db = g.game_wrapper.get_card_database()
	for card in zone.get_children():
		if not (card is CardBase) or card.card_id < 0:
			continue
		var lc = db.get_card(card.card_id)
		var def_id : String = str(lc.definition.get("id", "")) if lc != null else ""
		var known : bool = int(left.get(def_id, 0)) > 0
		if known:
			left[def_id] = int(left[def_id]) - 1
		# (The game's own eye icons in the middle of the card are hidden by the next card in
		# the fan; this one replaces them.)
		if card.hand_icons_obj.visible:
			card.hand_icons_obj.visible = false
		var eye = card.card_features.get_node_or_null("PhoneKnownEye")
		if known and eye == null:
			if _reveal_eye_tex == null:
				_reveal_eye_tex = load("res://assets/icons/greeneye.png")
			eye = TextureRect.new()
			eye.name = "PhoneKnownEye"
			eye.texture = _reveal_eye_tex
			eye.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			eye.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			eye.mouse_filter = Control.MOUSE_FILTER_IGNORE
			eye.size = Vector2(KNOWN_EYE_SIZE, KNOWN_EYE_SIZE)
			eye.position = KNOWN_EYE_POS - eye.size / 2.0
			card.card_features.add_child(eye)
		if eye != null:
			eye.visible = known
	# Cards that left the hand take their eye down with them.
	for z in KNOWN_EYE_CLEAR_ZONES:
		var n = g.get_node_or_null(z)
		if n == null:
			continue
		for card in n.get_children():
			if card is CardBase:
				var e = card.card_features.get_node_or_null("PhoneKnownEye")
				if e != null and e.visible:
					e.visible = false

# ---- Marble finish (match-available box, hamburger menu, action menu) ------------------------
# Dark polished marble with pale gold veins and a gold rim, made once from noise. Buttons are a
# lighter grey marble; the white text with a dark outline reads on both.
static var _marble_cache : Dictionary = {}

func _marble_image(sz : int, base : Color, vein : Color, rim : Color, seed_n : int) -> Image:
	var noise := FastNoiseLite.new()
	noise.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	noise.frequency = 0.03
	noise.fractal_type = FastNoiseLite.FRACTAL_FBM
	noise.fractal_octaves = 4
	noise.seed = seed_n
	var cloud := FastNoiseLite.new()
	cloud.frequency = 0.05
	cloud.seed = seed_n + 7
	var img := Image.create(sz, sz, false, Image.FORMAT_RGBA8)
	var radius := 12.0
	var rim_w := 3.0
	for y in range(sz):
		for x in range(sz):
			var t : float = noise.get_noise_2d(float(x), float(y))
			var s : float = sin(float(x) * 0.06 + float(y) * 0.035 + t * 9.0)
			var v : float = pow(clampf(1.0 - absf(s) * 4.0, 0.0, 1.0), 2.0)
			var cl : float = cloud.get_noise_2d(float(x), float(y)) * 0.5 + 0.5
			var c : Color = base.lerp(base.lightened(0.18), cl * 0.6).lerp(vein, v * 0.6)
			# Rounded corners and the gold rim.
			var dx : float = maxf(maxf(radius - x, x - (sz - 1 - radius)), 0.0)
			var dy : float = maxf(maxf(radius - y, y - (sz - 1 - radius)), 0.0)
			var edge : float
			if dx > 0.0 and dy > 0.0:
				edge = radius - sqrt(dx * dx + dy * dy)
			else:
				edge = minf(minf(float(x), float(y)), minf(float(sz - 1 - x), float(sz - 1 - y)))
			if edge < 0.0:
				img.set_pixel(x, y, Color(0, 0, 0, 0))
				continue
			if edge < rim_w:
				c = rim.lerp(rim.lightened(0.35), clampf(1.0 - absf(edge - rim_w * 0.5), 0.0, 1.0))
			c.a = clampf(edge + 0.5, 0.0, 1.0)
			img.set_pixel(x, y, c)
	return img

func _marble_style(kind : String) -> StyleBoxTexture:
	if _marble_cache.has(kind):
		return _marble_cache[kind]
	var gold := Color(0.86, 0.7, 0.36)
	var img : Image
	match kind:
		"panel":
			img = _marble_image(128, Color(0.07, 0.075, 0.085), Color(0.9, 0.84, 0.66), gold, 11)
		"button":
			img = _marble_image(96, Color(0.24, 0.25, 0.28), Color(0.95, 0.95, 0.97), gold, 23)
		"button_hover":
			img = _marble_image(96, Color(0.31, 0.32, 0.36), Color(1.0, 1.0, 1.0), gold.lightened(0.2), 23)
		"button_pressed":
			img = _marble_image(96, Color(0.13, 0.14, 0.16), Color(0.85, 0.85, 0.88), gold.darkened(0.15), 23)
		_:
			img = _marble_image(96, Color(0.18, 0.18, 0.2), Color(0.6, 0.6, 0.62), Color(0.5, 0.5, 0.5), 23)
	var sb := StyleBoxTexture.new()
	sb.texture = ImageTexture.create_from_image(img)
	for side in [SIDE_LEFT, SIDE_TOP, SIDE_RIGHT, SIDE_BOTTOM]:
		sb.set_texture_margin(side, 16.0)
	sb.content_margin_left = 14.0
	sb.content_margin_right = 14.0
	sb.content_margin_top = 10.0
	sb.content_margin_bottom = 10.0
	_marble_cache[kind] = sb
	return sb

func _marble_button(b : Button) -> void:
	if b == null or b.has_meta("marbled") or b is CheckBox:
		return
	b.set_meta("marbled", true)
	b.add_theme_stylebox_override("normal", _marble_style("button"))
	b.add_theme_stylebox_override("hover", _marble_style("button_hover"))
	b.add_theme_stylebox_override("pressed", _marble_style("button_pressed"))
	b.add_theme_stylebox_override("focus", StyleBoxEmpty.new())
	b.add_theme_stylebox_override("disabled", _marble_style("disabled"))
	for c in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color"]:
		b.add_theme_color_override(c, Color(1, 0.98, 0.92))
	b.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
	b.add_theme_constant_override("outline_size", 6)

func _marble_message_label(ml : Control) -> void:
	ml.add_theme_color_override("font_color", Color(1, 0.95, 0.8))
	ml.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
	ml.add_theme_constant_override("outline_size", 6)

func _update_marble() -> void:
	# Hamburger menu.
	if menu_panel != null and not menu_panel.has_meta("marbled"):
		menu_panel.set_meta("marbled", true)
		menu_panel.add_theme_stylebox_override("panel", _marble_style("panel"))
		for b in menu_panel.find_children("*", "Button", true, false):
			_marble_button(b)
	# Action menu (choices appear and change as it is used).
	var am = game.action_menu
	if am != null:
		if not am.has_meta("marbled"):
			am.set_meta("marbled", true)
			am.add_theme_stylebox_override("panel", _marble_style("panel"))
		if am.visible:
			var cb = am.get_node_or_null("OuterMargin/MainVBox/ChoiceButtons")
			if cb != null:
				for b in cb.find_children("*", "Button", true, false):
					_marble_button(b)
	# The modal dialog ("Are you sure you want to quit?" and the like): marble too.
	var md = game.get_node_or_null("ModalDialog")
	if md != null and not md.has_meta("marbled"):
		var mp = md.get_node_or_null("PanelContainer")
		if mp != null:
			md.set_meta("marbled", true)
			mp.add_theme_stylebox_override("panel", _marble_style("panel"))
			for b in mp.find_children("*", "Button", true, false):
				_marble_button(b)
			var ml = mp.get_node_or_null("OuterMargin/VerticalLayout/MessageLabel")
			if ml != null:
				_marble_message_label(ml)
	# "A match is available!": marble, and above everything else on screen.
	var sd = game.slideout_dialog
	if sd != null:
		if not sd.has_meta("marbled"):
			sd.set_meta("marbled", true)
			sd.add_theme_stylebox_override("panel", _marble_style("panel"))
			for b in sd.find_children("*", "Button", true, false):
				_marble_button(b)
			var ml = sd.get_node_or_null("MarginContainer/VBoxContainer/MessageLabel")
			if ml != null:
				_marble_message_label(ml)
			sd.z_as_relative = false
			sd.z_index = 200
		if sd.visible and sd.get_parent() != null and sd.get_index() != sd.get_parent().get_child_count() - 1:
			sd.get_parent().move_child(sd, -1) # last in the tree, so it also wins every tap

# ---- Whose turn it is: a glowing border around that player's half of the stage ----------------
var _turn_frames : Array = [null, null]
var _menu_layer : CanvasLayer = null

var _adv_badges : Array = [null, null]
# Status badges (ADVANTAGE, and any added later) sit in each player's half of the stage, under
# the name and the last-action box: left to right, top to bottom, two to a row.
var _badges : Array = [[], []]
const BADGE_SIZE := Vector2(168, 40)

func _show_advantage(side : int) -> void:
	_hide_advantage(1 - side) # only one player can have it
	var b = _adv_badges[side]
	if b == null or not is_instance_valid(b):
		b = load("res://scenes/game/advantage_badge.gd").new()
		b.z_index = 9 # under a focused card (z 10)
		backdrop.add_child(b)
		b.size = _badge_size()
		_adv_badges[side] = b
	elif b.visible and b.modulate.a > 0.9 and b in _badges[side]:
		return # already showing
	if not b in _badges[side]:
		_badges[side].append(b)
	b.set_meta("slot", _badge_pos(side, _badges[side].find(b)))
	b.pop_in(_badge_pos(side, _badges[side].find(b)))

func _hide_advantage(side : int) -> void:
	var b = _adv_badges[side]
	if b != null and is_instance_valid(b) and b.visible:
		b.fade_out()
	_badges[side].erase(b)
	_place_advantage_badges()

var _dodge_badges : Array = [null, null]

# "DODGE" when it dodges at every range, "DODGE 4+" when open-ended, else "DODGE 2" / "DODGE 2-3".
func _dodge_label(event) -> String:
	if int(event["event_type"]) != int(Enums.EventType.EventType_Strike_DodgeAttacksAtRange):
		return "DODGE"
	var lo := int(event["number"])
	var hi := int(event["extra_info"]) if str(event.get("extra_info", "")).is_valid_int() else lo
	return _dodge_range_label(lo, hi)

func _dodge_range_label(lo : int, hi : int) -> String:
	if lo <= 1 and hi >= 8:
		return "DODGE"
	if hi >= 8:
		return "DODGE %d+" % lo
	if hi == lo:
		return "DODGE %d" % lo
	return "DODGE %d-%d" % [lo, hi]

# A dodge whose range is the player's Overdrive count (Equals 0): "DODGE X LINK", kept up to date.
const DODGE_LINK_OVERDRIVE := "<overdrive link>"
# Full Defense (dodges attacks from the far side of Shield Knight): a plain DODGE badge.
const DODGE_LINK_SHIELD := "<shield knight link>"

func _overdrive_count(side : int) -> int:
	var gw = game.game_wrapper
	if gw == null or gw.current_game == null:
		return 0
	var pl = gw._get_player(Enums.PlayerId.PlayerId_Player if side == 0 else Enums.PlayerId.PlayerId_Opponent)
	return pl.overdrive.size() if pl != null else 0

# `icon_kind`: a small picture after the text: "shieldknight" (the range is counted from Shield
# Knight) or "normal_win" (dodges Normals: the bronze Normal-victory plate).
func _show_dodge(side : int, label : String, icon_kind : String = "") -> void:
	var b = _dodge_badges[side]
	if b == null or not is_instance_valid(b):
		b = load("res://scenes/game/dodge_badge.gd").new()
		b.z_index = 9
		backdrop.add_child(b)
		b.size = _badge_size()
		_dodge_badges[side] = b
	var linked : bool = label == DODGE_LINK_OVERDRIVE
	b.set_meta("overdrive_link", linked)
	if linked:
		label = "DODGE %d LINK" % _overdrive_count(side)
	if label == DODGE_LINK_SHIELD:
		label = "DODGE" # (a plain DODGE badge: its condition is in the token box)
		icon_kind = ""
	if str(b.get_meta("icon_kind", "")) != icon_kind:
		b.set_meta("icon_kind", icon_kind)
		b.set_icon(_dodge_icon(icon_kind))
	b.set_text(label)
	if b.visible and b.modulate.a > 0.9 and b in _badges[side]:
		return # already showing; just the new text
	if not b in _badges[side]:
		_badges[side].append(b)
	b.set_meta("slot", _badge_pos(side, _badges[side].find(b)))
	b.pop_in(_badge_pos(side, _badges[side].find(b)))

func _dodge_icon(kind : String) -> Control:
	match kind:
		"shieldknight":
			var r := TextureRect.new()
			r.texture = load("res://assets/icons/shieldknight_arena.png")
			r.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			r.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
			var fr := Panel.new()
			fr.mouse_filter = Control.MOUSE_FILTER_IGNORE
			fr.set_anchors_preset(Control.PRESET_FULL_RECT)
			fr.add_theme_stylebox_override("panel", _style(Color(0, 0, 0, 0), Color(0, 0, 0), 2, 3))
			r.add_child(fr)
			return r
		"normal_win":
			var m = load("res://scenes/game/victory_marker.gd").new()
			m.set_won("N", false)
			return m
	return null

# Each frame: an Overdrive-linked DODGE badge follows the Overdrive count.
func _update_dodge_links() -> void:
	for side in range(2):
		var b = _dodge_badges[side]
		if b != null and is_instance_valid(b) and b.visible and b.get_meta("overdrive_link", false):
			var want := "DODGE %d LINK" % _overdrive_count(side)
			if b.text != want:
				b.set_text(want)

func _hide_dodge(side : int) -> void:
	var b = _dodge_badges[side]
	if b != null and is_instance_valid(b) and b.visible:
		b.fade_out()
	_badges[side].erase(b)
	_place_advantage_badges()

var _stun_badges : Array = [null, null]

func _show_stun(side : int) -> void:
	var b = _stun_badges[side]
	if b == null or not is_instance_valid(b):
		b = load("res://scenes/game/stun_badge.gd").new()
		b.z_index = 9
		backdrop.add_child(b)
		b.size = _badge_size()
		_stun_badges[side] = b
	elif b.visible and b.modulate.a > 0.9 and b in _badges[side]:
		return
	if not b in _badges[side]:
		_badges[side].append(b)
	b.set_meta("slot", _badge_pos(side, _badges[side].find(b)))
	b.pop_in(_badge_pos(side, _badges[side].find(b)))

func _hide_stun(side : int) -> void:
	var b = _stun_badges[side]
	if b != null and is_instance_valid(b) and b.visible:
		b.fade_out()
	_badges[side].erase(b)
	_place_advantage_badges()

# ---- Boosts that give several actions (Out of the Box: "Take 3 bonus actions") ------------------
# While such a boost is in play, the island offers its action on the player's turn ("Take 3
# actions", on a blazing boost background). Its text in the boost window is replaced with
# "Actions left:" and one circle per action, dimmed until the action is confirmed; each circle
# fills as an action is taken, until the turn ends.
const ACTION_CIRCLE_EMPTY := "res://assets/ui/action_circle_empty.png"
const ACTION_CIRCLE_FILLED := "res://assets/ui/action_circle_filled.png"
var _actions_state : Array = [{}, {}] # per side: {"total", "used", "confirmed"}
var _multi_box : Control = null       # the boost's action, left half of the action box
var _multi_label : Label
var _multi_split : bool = false
var _ability_box_full := Rect2()
var _ability_btn_full := Rect2()

# The number of bonus actions an effect (or its "and" chain) gives, 0 if none.
func _bonus_action_amount(effect) -> int:
	var e = effect
	while e is Dictionary:
		if str(e.get("effect_type", "")) == "take_bonus_actions":
			return int(e.get("amount", 0))
		e = e.get("and")
	return 0

# For a boost card: how many actions its boost action gives (0 when it isn't such a boost).
func multi_action_amount(card_def : Dictionary) -> int:
	for e in card_def.get("boost", {}).get("effects", []):
		if e is Dictionary and str(e.get("timing", "")) == "action":
			var n := _bonus_action_amount(e)
			if n > 1:
				return n
	return 0

# The boost window line: "Actions left:" and a circle per action (filled once taken).
func actions_left_line(side : int, total : int) -> String:
	var st : Dictionary = _actions_state[side]
	var confirmed : bool = st.get("confirmed", false)
	var n : int = int(st.get("total", total)) if confirmed else total
	var used : int = int(st.get("used", 0)) if confirmed else 0
	var tint := "" if confirmed else " color=#ffffff66"
	var icons := ""
	for i in range(n):
		icons += " [img width=26 height=26%s]%s[/img]" % [tint, ACTION_CIRCLE_FILLED if i < used else ACTION_CIRCLE_EMPTY]
	if confirmed:
		return "[b]Actions left:[/b]%s" % icons
	return "[color=#ffffff66][b]Actions left:[/b][/color]%s" % icons

# The same line while the actions are being taken (the boost itself has been discarded).
func active_actions_line(side : int) -> String:
	var st : Dictionary = _actions_state[side]
	if not st.get("confirmed", false):
		return ""
	return actions_left_line(side, int(st["total"]))

func _refresh_boost_summary(side : int) -> void:
	var pid := Enums.PlayerId.PlayerId_Player if side == 0 else Enums.PlayerId.PlayerId_Opponent
	var holder = game.get_node_or_null("AllCards/PlayerBoosts" if side == 0 else "AllCards/OpponentBoosts")
	var zone = game.get_node_or_null("PlayerBoostZone" if side == 0 else "OpponentBoostZone")
	if holder != null and zone != null:
		game.update_boost_summary.call_deferred(pid, holder, zone)

# How many actions the boost action in the player's boost area gives (0 if there is none).
func _player_multi_action_amount() -> int:
	var holder = game.get_node_or_null("AllCards/PlayerBoosts")
	if holder == null:
		return 0
	var db = game.game_wrapper.get_card_database()
	for card in holder.get_children():
		if not (card is CardBase) or card.card_id < 0:
			continue
		var lc = db.get_card(card.card_id)
		if lc != null:
			var n := multi_action_amount(lc.definition)
			if n > 0:
				return n
	return 0

# While such a boost is in the player's boost area the action box is split: the boost's action
# ("Take 3 actions", on a blazing boost background) on the left, the usual action box on the right.
func _update_multi_action_box() -> void:
	if _ability_box_full.size.x <= 1.0:
		return
	var n := _player_multi_action_amount()
	_apply_action_split(n > 0)
	if _multi_box == null or not _multi_split:
		return
	_multi_label.text = "Take %d actions" % n
	_multi_box.visible = ability_label.visible
	# Bright while the action can be taken now, dimmed otherwise.
	var can := not _multi_action_offer().is_empty()
	_multi_box.modulate = Color.WHITE if can else Color(0.55, 0.55, 0.55, 1.0)

func _apply_action_split(split : bool, force : bool = false) -> void:
	if split == _multi_split and not force:
		return
	_multi_split = split
	var full := _ability_box_full
	var btn := _ability_btn_full
	if split:
		if _multi_box == null:
			_build_multi_box()
		var lw := floorf(btn.size.x * 0.5) - 3.0
		_multi_box.position = btn.position + Vector2(0, 4)
		_multi_box.size = Vector2(lw, btn.size.y - 8.0)
		_ability_box = Rect2(full.position.x + lw + 6.0, full.position.y, full.size.x - lw - 6.0, full.size.y)
		_set_rect(panels["ability_btn"], Rect2(btn.position.x + lw + 6.0, btn.position.y, btn.size.x - lw - 6.0, btn.size.y))
	else:
		_ability_box = full
		_set_rect(panels["ability_btn"], btn)
		if _multi_box != null:
			_multi_box.visible = false
	var fs := 16 if split else 19
	for k in ["normal_font_size", "italics_font_size", "bold_font_size"]:
		ability_label.add_theme_font_size_override(k, fs)
	_set_rect(ability_label, _ability_box)

func _build_multi_box() -> void:
	_multi_box = Control.new()
	_multi_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_multi_box.z_index = ability_label.z_index
	backdrop.add_child(_multi_box)
	var fire = load("res://scenes/game/boost_fire.gd").new()
	fire.set_anchors_preset(Control.PRESET_FULL_RECT)
	_multi_box.add_child(fire)
	fire.set_level(3)
	_multi_label = Label.new()
	_multi_label.set_anchors_preset(Control.PRESET_FULL_RECT)
	_multi_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_multi_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_multi_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_multi_label.add_theme_font_size_override("font_size", 22)
	_multi_label.add_theme_color_override("font_outline_color", Color(0.15, 0.04, 0.0))
	_multi_label.add_theme_constant_override("outline_size", 6)
	_multi_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_multi_box.add_child(_multi_label)
	var btn := _flat_button(_multi_box, _on_multi_action_pressed)
	btn.set_anchors_preset(Control.PRESET_FULL_RECT)

func _on_multi_action_pressed() -> void:
	var offer := _multi_action_offer()
	if offer.is_empty():
		return
	# Taken: the boost window's "Actions left" lights up straight away.
	_actions_state[0] = {"total": int(offer["multi_actions"]), "used": 0, "confirmed": true}
	_refresh_boost_summary(0)
	game.action_menu._on_choice_pressed(int(offer["ok"]))

# The boost's action, when the player can take it right now.
func _multi_action_offer() -> Dictionary:
	var g = game
	if g.observer_mode or g.ui_state != g.UIState.UIState_PickTurnAction:
		return {}
	if g.game_wrapper.get_active_player() != Enums.PlayerId.PlayerId_Player:
		return {}
	for a in g.game_wrapper.get_bonus_actions(Enums.PlayerId.PlayerId_Player):
		var n := _bonus_action_amount(a)
		if n <= 1:
			continue
		var txt := str(a.get("text", "Special Action"))
		var choices : Array = g.current_action_menu_choices
		for i in range(choices.size()):
			if str(choices[i].get("text", "")) == txt and not choices[i].get("disabled", false):
				return {"ok": i, "cancel": -1, "ok_disabled": false, "multi_actions": n}
	return {}

# Follows the actions as they are taken (from the game's events).
func _track_multi_actions(event) -> void:
	var E = Enums.EventType
	var et = event["event_type"]
	var pid : int = int(event["event_player"])
	if et == E.EventType_AdvanceTurn:
		for side in range(2):
			if not _actions_state[side].is_empty():
				_actions_state[side] = {}
				_refresh_boost_summary(side)
		return
	if pid != int(Enums.PlayerId.PlayerId_Player) and pid != int(Enums.PlayerId.PlayerId_Opponent):
		return
	var side := 0 if pid == int(Enums.PlayerId.PlayerId_Player) else 1
	var st : Dictionary = _actions_state[side]
	if et == E.EventType_Boost_ActionAfterBoost:
		# The boost's action has been taken: its actions start (the opponent's too).
		var left : int = int(event.get("number", 0))
		if not st.get("counting", false) and (st.get("confirmed", false) or left >= 2):
			_actions_state[side] = {"total": maxi(int(st.get("total", 0)), left + 1), "used": 0,
					"confirmed": true, "counting": true}
			_refresh_boost_summary(side)
		return
	if st.get("counting", false) and _logged_new_action == side:
		st["used"] = mini(int(st["used"]) + 1, int(st["total"]))
		_refresh_boost_summary(side)
		if int(st["used"]) >= int(st["total"]):
			# All the actions are taken (e.g. the last one is a strike, so the turn goes on):
			# show the last circle fill, then take the line away - the boost is fulfilled.
			st["counting"] = false
			get_tree().create_timer(_pt(1.2)).timeout.connect(func():
				if _actions_state[side] == st:
					_actions_state[side] = {}
					_refresh_boost_summary(side))

# Strike statuses with their own badge, by the event's reason.
const STATUS_BADGES := {
	"stun_immunity": "res://scenes/game/stun_immune_badge.gd",
	"ignore_armor": "res://scenes/game/ignore_armor_badge.gd",
	"ignore_guard": "res://scenes/game/ignore_guard_badge.gd",
	"ex": "res://scenes/game/ex_badge.gd",
	"ua": "res://scenes/game/ua_badge.gd",          # a Unique Ability added a bonus to the strike
	"wild_swing": "res://scenes/game/wild_swing_badge.gd",
	"grounded": "res://scenes/game/grounded_badge.gd",  # can't be pushed / pulled by the opponent
	"barrier": "res://scenes/game/barrier_badge.gd",    # the opponent can't move past
	"critical": "res://scenes/game/critical_badge.gd",  # Season 3: the strike is Critical
	"rooted": "res://scenes/game/rooted_badge.gd",      # can't move (Halberdier, Wolf Trap, Cave In...)
	"miss": "res://scenes/game/miss_badge.gd",          # the attack misses / won't hit
	"initiated": "res://scenes/game/initiated_badge.gd", # started the strike
	"infused": "res://scenes/game/infused_badge.gd",     # Season 8: the character is Infused
}
var _status_badges : Array = [{}, {}] # per side: kind -> badge
var _temp_barrier : Array = [false, false] # BARRIER from a pull that stops at this character

# ---- A character's ability adding a bonus to the strike ------------------------------------
# (May / Anji / Ramlethal paying Force, Baiken / I-No / Giovanna's ACTION, Sol's cancel,
# Potemkin at Range 1...): the game reports it with a Strike_CharacterEffect event while the
# strike is being set. That side gets a mini star; the ability's stat changes show in the gems
# right away (before the cards are revealed); and its always-shown bonus box line is taken away
# until the strike is over, leaving only the ability's lines that the gems don't show
# (Giovanna's "Hit: Draw 1").
var _ability_bonus_used : Array = [false, false]
var _ability_stats : Array = [{}, {}] # per side: stat -> [lo, hi], shown before the reveal
var _ability_stat_re : RegEx

func _note_ability_bonus(event) -> void:
	var eff = event.get("extra_info")
	if not (eff is Dictionary) or eff.has("announce_timing") or _strike_revealed or not _gem_strike:
		return
	var et_name := str(eff.get("effect_type", ""))
	if et_name in ["critical", "choice"] or (et_name in ["pass", "nothing"] and not eff.has("and")):
		return
	var side := 0 if int(event["event_player"]) == int(Enums.PlayerId.PlayerId_Player) else 1
	# (Cammy: her ability only does something once she moves past the opponent: no mini star
	# now, the UA badge comes then, see _check_ua_after_pass)
	if _ability_waits_for_pass(eff):
		_ua_after_pass[side] = true
		return
	_add_ability_stats(_ability_stats[side], eff)
	if not _ability_bonus_used[side]:
		_ability_bonus_used[side] = true
		if strike_stage != null:
			strike_stage.add_mini_star(side)
		# (and the UA badge, for the rest of the strike)
		_strike_status[side]["ua"] = true
		_show_status(side, "ua")
		_update_permanent_bonus_side(side)
	_update_gem_values()

# `top`: the effect the game reported as applied, whose own condition was met (Potemkin's "initiated
# at Range 1", I-No's "used her character action"); conditions further down the chain still count.
func _add_ability_stats(totals : Dictionary, e, top : bool = true) -> void:
	if not (e is Dictionary):
		return
	if _ability_stat_re == null:
		_ability_stat_re = RegEx.create_from_string("^(power|speed|armor|guard|range)up$")
	var m := _ability_stat_re.search(str(e.get("effect_type", "")))
	if m != null and not e.get("opponent", false) and (top or not e.has("condition")):
		var stat := m.get_string(1).capitalize()
		var am := _stat_amounts(e, stat)
		if not am.is_empty():
			var cur : Array = totals.get(stat, [0, 0])
			totals[stat] = [int(cur[0]) + int(am[0]), int(cur[1]) + int(am[1])]
	if str(e.get("effect_type", "")) == "add_attack_effect":
		var added = e.get("added_effect")
		if added is Dictionary and str(added.get("timing", "")) == "during_strike":
			_add_ability_stats(totals, added, false)
	if e.has("and"):
		_add_ability_stats(totals, e["and"], false)

var _ua_after_pass : Array = [false, false]

func _ability_waits_for_pass(eff : Dictionary) -> bool:
	if str(eff.get("effect_type", "")) != "add_attack_effect":
		return false
	var added = eff.get("added_effect")
	return added is Dictionary and str(added.get("effect_type", "")) == "range_includes_if_moved_past"

# A move during the strike: a character whose ability waits for moving past the opponent gets
# the UA badge once they have.
func _check_ua_after_pass(event) -> void:
	if not _gem_strike:
		return
	var side := 0 if int(event["event_player"]) == int(Enums.PlayerId.PlayerId_Player) else 1
	if not _ua_after_pass[side] or not str(event.get("extra_info3", "")).is_valid_int():
		return
	var prev := int(event["extra_info3"])
	var now := int(event.get("number", prev))
	var opp_pid := Enums.PlayerId.PlayerId_Opponent if side == 0 else Enums.PlayerId.PlayerId_Player
	var o := int(game.game_wrapper.get_player_location(opp_pid))
	if (prev < o and now > o) or (prev > o and now < o):
		_ua_after_pass[side] = false
		_strike_status[side]["ua"] = true
		_show_status(side, "ua")

# A strike a character ability gave (C. Viper's after a Continuous Boost): Game notes it when the
# ability offers it; the strike, if it comes, gets the UA mini star and badge (yours: the UA look).
var _ability_strike_pending : Array = [false, false]

func note_ability_strike(side : int) -> void:
	_ability_strike_pending[side] = true

func _apply_ability_strike(side : int) -> void:
	if not _ability_strike_pending[side]:
		return
	_ability_strike_pending = [false, false]
	if side == 0:
		_act_strike_at = Time.get_ticks_msec() # (the banner: UA STRIKE, see _arm_action_strike_look)
	if not _ability_bonus_used[side]:
		_ability_bonus_used[side] = true
		if strike_stage != null:
			strike_stage.add_mini_star(side)
		_strike_status[side]["ua"] = true
		_show_status(side, "ua")
		_update_permanent_bonus_side(side)

func _reset_ability_bonus() -> void:
	_ua_after_pass = [false, false]
	var was : Array = _ability_bonus_used.duplicate()
	_ability_bonus_used = [false, false]
	_ability_stats = [{}, {}]
	if was[0] or was[1]:
		_update_permanent_bonus() # (its always-shown line comes back, where it still applies)

# The bonus box's line for a character ability's strike effect, without what the gems show
# ("+1 Power, Hit: Draw 2" -> "Hit: Draw 2"; "+1 Power" -> "").
func without_stat_parts(text : String) -> String:
	if _stat_tok_re == null:
		combine_stat_lines("") # (makes the regexes)
	var kept_lines : Array[String] = []
	for ln in text.split("\n"):
		var plain := _bb_tag_re.sub(ln, "", true).strip_edges()
		if plain == "":
			continue
		if _is_pure_stat(plain):
			continue
		var segs : Array[String] = []
		var dropped := false
		for seg in ln.split(", "):
			var sp := _bb_tag_re.sub(seg, "", true).strip_edges()
			if sp == "":
				continue # (a trailing ", " in the game's text)
			if _is_pure_stat(sp):
				dropped = true
				continue
			segs.append(seg)
		# Only the condition is left once its stat changes are taken out ("If this was a wild
		# swing, +1 Power, +1 Speed" -> "If this was a wild swing,"): nothing to list.
		# (also "Add effect - For specials/ultras, +2 Power" -> "Add effect - For specials/ultras")
		if dropped and _only_conditions(segs):
			segs.clear()
		if not segs.is_empty():
			kept_lines.append(", ".join(segs))
	return "\n".join(kept_lines)

# Segments of a bonus line that are only conditions ("If this was a wild swing", "Add effect - For
# specials/ultras", "Range 1:"), with no effect left after them.
func _only_conditions(segs : Array) -> bool:
	if segs.is_empty():
		return false
	for seg in segs:
		var c := _bb_tag_re.sub(str(seg), "", true).strip_edges().to_lower()
		if c.begins_with("add effect - "):
			c = c.trim_prefix("add effect - ").strip_edges()
		if c.ends_with(","):
			c = c.trim_suffix(",").strip_edges()
		if not (c.begins_with("if ") or c.begins_with("for ") or c.begins_with("when ") \
				or c.ends_with(":") or c == "add effect" or c == "add effect -"):
			return false
	return true

# A character ability's strike effect without the parts a status badge shows (Critical Strike,
# Ignore Armor, Stun Immunity...): null when nothing else is left. (Its stat changes are taken out
# of the text by without_stat_parts.)
func without_badge_effects(effect):
	if not (effect is Dictionary):
		return effect
	var e : Dictionary = effect.duplicate(true)
	if str(e.get("effect_type", "")) == "add_attack_effect" and e.get("added_effect") is Dictionary:
		var added = _strip_badge_chain(e["added_effect"].duplicate(true), {})
		if added == null:
			if not e.has("and"):
				return null
			return without_badge_effects(e["and"])
		e["added_effect"] = added
		return e
	return _strip_badge_chain(e, {})

# A strike has begun (StrikeStage.card_set): INITIATED on whoever started it, for the strike.
func show_initiated_badge(side : int) -> void:
	_strike_status[side]["initiated"] = true
	_show_status(side, "initiated")
	var b = _status_badges[side].get("initiated")
	if b != null and is_instance_valid(b):
		b.dir = 1 if side == 0 else -1 # (its streaks rush toward the opponent)

# Who started the strike being set (0 you, 1 the opponent), from the game; `fallback` if it can't
# tell (the game may already be past that strike).
func strike_initiator_side(fallback : int) -> int:
	var lg = _local_game()
	if lg != null and lg.active_strike != null and lg.active_strike.initiator != null:
		return 0 if lg.active_strike.initiator.my_id == Enums.PlayerId.PlayerId_Player else 1
	return fallback

# A wild swing was set: a WILD SWING badge for that side for the rest of the strike.
func show_wild_swing_badge(side : int) -> void:
	_strike_status[side]["wild_swing"] = true
	_show_status(side, "wild_swing")

# An EX strike was set: an EX badge for that side for the rest of the strike.
func show_ex_badge(is_player : bool) -> void:
	var side := 0 if is_player else 1
	_strike_status[side]["ex"] = true
	_show_status(side, "ex")
	_update_gem_values()

func _show_status(side : int, kind : String) -> void:
	var b = _status_badges[side].get(kind)
	if b == null or not is_instance_valid(b):
		b = load(STATUS_BADGES[kind]).new()
		b.z_index = 9
		backdrop.add_child(b)
		b.size = _badge_size()
		_status_badges[side][kind] = b
	elif b.visible and b.modulate.a > 0.9 and b in _badges[side]:
		return
	if not b in _badges[side]:
		_badges[side].append(b)
	b.set_meta("slot", _badge_pos(side, _badges[side].find(b)))
	b.pop_in(_badge_pos(side, _badges[side].find(b)))

func _hide_status(side : int, kind : String) -> void:
	var b = _status_badges[side].get(kind)
	if b != null and is_instance_valid(b) and b.visible:
		b.fade_out()
	_badges[side].erase(b)
	_place_advantage_badges()

# ROOTED: a side that can't move, from the effect until it ends ("all": can't move at all;
# "advance_close": can't Advance or Close, an arrow points that way; "in_range": can't move while
# in the opponent's range, for the strike; "": not rooted).
var _rooted : Array = ["", ""]

func _set_rooted(side : int, mode : String) -> void:
	if _rooted[side] == mode:
		return
	_rooted[side] = mode
	if mode == "":
		_hide_status(side, "rooted")
		return
	_show_status(side, "rooted")
	var b = _status_badges[side].get("rooted")
	if b != null and is_instance_valid(b):
		# (Advance / Close is toward the other character: right for yours, left for theirs)
		b.arrow_dir = (1 if side == 0 else -1) if mode == "advance_close" else 0

# A status badge stays up while a strike effect or a boost in play gives it.
var _strike_status : Array = [{}, {}]   # kinds gained during the current strike
var _boost_status : Array = [{}, {}]    # kinds (and "dodge" -> label) given by boosts in play
var _strike_dodge : Array = [false, false]

# The strike is over: its statuses go, unless a boost in play still gives them.
# Season 8: an INFUSED badge on a character while they're Infused (it comes up as the Infusion is
# paid, e.g. with the strike card, and goes when it ends).
var _infused_shown : Array = [false, false]
func _update_infused_badges() -> void:
	for side in range(2):
		var want := side_infused(side)
		if want == _infused_shown[side]:
			continue
		_infused_shown[side] = want
		if want:
			_show_status(side, "infused")
		else:
			_hide_status(side, "infused")

func _end_strike_status() -> void:
	for side in range(2):
		for kind in _strike_status[side]:
			if not _boost_status[side].has(kind) and not _cond_status[side].has(kind) \
					and not (kind == "wild_swing" and _wild_shown[side]):
				_hide_status(side, kind)
		_strike_status[side] = {}
	_update_gem_values()

func _end_strike_dodge(side : int) -> void:
	_strike_dodge[side] = false
	if _boost_status[side].has("dodge"):
		_show_dodge(side, str(_boost_status[side]["dodge"]))
	else:
		_hide_dodge(side)

# Called with the badge statuses the boosts in a player's boost area give (see
# extract_badge_effects), whenever their boost window is updated.
func set_boost_statuses(side : int, found : Dictionary) -> void:
	var old : Dictionary = _boost_status[side]
	if old == found:
		return
	_boost_status[side] = found.duplicate()
	for kind in STATUS_BADGES:
		if found.has(kind) and not old.has(kind):
			_show_status(side, kind)
		elif old.has(kind) and not found.has(kind) and not _strike_status[side].has(kind) \
				and not _cond_status[side].has(kind):
			_hide_status(side, kind)
	if found.has("dodge"):
		if not _strike_dodge[side]:
			_show_dodge(side, str(found["dodge"]))
	elif old.has("dodge") and not _strike_dodge[side]:
		_hide_dodge(side)
	_update_gem_values()

# Where the i-th badge of a side goes: two to a row, between the screen edge and that side's
# column of stat gems (by the center line).
func _badge_pos(side : int, i : int) -> Vector2:
	var gap := BADGE_GAP
	var bs := _badge_size()
	# (yours from the left screen edge; theirs from just past their gem column)
	var x0 : float = gap if side == 0 else W / 2.0 + GEM_CENTER_INSET + _stat_gem_w() + gap
	var y0 := stage_y + 36.0 + 40.0 # under the name and the last-action box
	var col := i % 2
	var row := i / 2
	return Vector2(x0 + col * (bs.x + gap), y0 + row * (bs.y + gap))

const BADGE_GAP := 6.0

# The badges' size: as big as BADGE_SIZE allows while two of them (and their gaps) fit beside
# the stat gem column, keeping their proportions.
func _badge_size() -> Vector2:
	var room := W / 2.0 - GEM_CENTER_INSET - _stat_gem_w() - BADGE_GAP * 3.0
	var bw := minf(BADGE_SIZE.x, floorf(room / 2.0))
	return Vector2(bw, roundf(BADGE_SIZE.y * bw / BADGE_SIZE.x))

# A stat gem's width (see _place_stat_gems: a fifth of a half-screen row, less the gaps).
func _stat_gem_w() -> float:
	var row_w := W / 2.0 - 8.0
	return (row_w - 4.0 * (GEM_STATS.size() - 1)) / GEM_STATS.size()

func _place_advantage_badges() -> void:
	for side in range(2):
		var keep : Array = []
		for b in _badges[side]:
			if b != null and is_instance_valid(b):
				keep.append(b)
		_badges[side] = keep
		for i in range(keep.size()):
			var b = keep[i]
			var target := _badge_pos(side, i)
			if b.visible and b.scale.x >= 0.999 and b.get_meta("slot", target) != target:
				b.set_meta("slot", target)
				b.create_tween().tween_property(b, "position", _badge_pos(side, i), 0.25).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)

# A boost like Scramble (its player's strikes make the opponent wild swing): the WILD SWING
# badge on the opponent while it's the boost's player's turn.
var _wild_shown : Array = [false, false]
func _update_wild_badges(turn : int) -> void:
	for side in range(2):
		var other_pid := int(Enums.PlayerId.PlayerId_Opponent if side == 0 else Enums.PlayerId.PlayerId_Player)
		var want : bool = _boost_status[1 - side].has("forces_wild") and turn == other_pid \
				and game.ui_state != game.UIState.UIState_GameOver
		if want and not _wild_shown[side]:
			_show_status(side, "wild_swing")
		elif _wild_shown[side] and not want and not _strike_status[side].has("wild_swing"):
			_hide_status(side, "wild_swing")
		_wild_shown[side] = want

func _update_turn_highlight() -> void:
	_place_advantage_badges()
	var turn : int = _ui_turn if _ui_turn >= 0 else int(game.game_wrapper.get_active_player())
	_update_wild_badges(turn)
	for side in range(2):
		var f : Panel = _turn_frames[side]
		if f == null or not is_instance_valid(f):
			f = Panel.new()
			f.mouse_filter = Control.MOUSE_FILTER_IGNORE
			f.z_index = 3
			var sb := StyleBoxFlat.new()
			sb.bg_color = Color(0, 0, 0, 0)
			sb.border_color = Color(1.0, 0.86, 0.35)
			sb.set_border_width_all(4)
			sb.set_corner_radius_all(6)
			f.add_theme_stylebox_override("panel", sb)
			# A softer second line just inside it, for a gentle glow (a StyleBoxFlat shadow
			# would tint the whole area under the frame).
			var glow := Panel.new()
			glow.name = "Glow"
			glow.mouse_filter = Control.MOUSE_FILTER_IGNORE
			var gsb := StyleBoxFlat.new()
			gsb.bg_color = Color(0, 0, 0, 0)
			gsb.border_color = Color(1.0, 0.86, 0.35, 0.35)
			gsb.set_border_width_all(5)
			gsb.set_corner_radius_all(4)
			glow.add_theme_stylebox_override("panel", gsb)
			f.add_child(glow)
			backdrop.add_child(f)
			_turn_frames[side] = f
		var stage : Control = panels["stage_l" if side == 0 else "stage_r"]
		f.position = stage.position + Vector2(3, 3)
		# (it runs down around that side's gauge strip too, to the top of the arena)
		f.size = Vector2(stage.size.x - 6.0, gauge_y + gauge_h - f.position.y)
		var pid := int(Enums.PlayerId.PlayerId_Player if side == 0 else Enums.PlayerId.PlayerId_Opponent)
		f.visible = turn == pid and game.ui_state != game.UIState.UIState_GameOver
		var glow_p : Panel = f.get_node("Glow")
		glow_p.position = Vector2(4, 4)
		glow_p.size = f.size - Vector2(8, 8)
		if f.visible:
			# A gentle glow.
			glow_p.modulate.a = 0.6 + 0.4 * sin(Time.get_ticks_msec() / 400.0)
	# The hamburger button and its menu sit on their own layer above the game, so nothing on
	# the board (strike plates, cards...) can take their taps.
	if _menu_layer == null and menu_button != null:
		_menu_layer = CanvasLayer.new()
		_menu_layer.layer = 2
		game.add_child(_menu_layer)
		menu_button.reparent(_menu_layer, false)
		menu_panel.reparent(_menu_layer, false)
	if _menu_layer != null:
		# Hidden while the versus splash (loading screen) is still up.
		var main_node = game.get_parent()
		var splash_up : bool = main_node != null and "splash" in main_node and main_node.splash != null \
				and is_instance_valid(main_node.splash)
		_menu_layer.visible = not splash_up
		# The hamburger layer is above everything on the board: while a card is focused (or a
		# card preview / character review is up) the button steps aside so the card shows over
		# its corner. (Not while its menu is open.)
		if menu_button != null:
			var card_up : bool = (focused_card != null and is_instance_valid(focused_card) \
					and focused_card.state == CardBase.CardState.CardState_Focusing) \
					or (popout_preview_root != null and is_instance_valid(popout_preview_root)) \
					or (char_review_root != null and is_instance_valid(char_review_root))
			menu_button.visible = not card_up or (menu_panel != null and menu_panel.visible)

# ---- Emote window and combat log -------------------------------------------------------------
# The emote window gets the marble look; the combat log looks like an old MS-DOS screen (chunky
# green text on black, silver frame, faint scanlines). Both show above everything else.
var _dos_styled : bool = false
var _emote_styled : bool = false
const DOS_GREEN := Color(0.24, 1.0, 0.3)

func _update_dialogs() -> void:
	var g = game
	var cl = g.get_node_or_null("CombatLog")
	if cl != null:
		if not _dos_styled:
			_dos_styled = true
			_style_dos_log(cl)
		if cl.visible:
			_bring_to_front(cl)
		if cl.visible and not _log_was_open:
			_animate_log_open(cl)
		_log_was_open = cl.visible
	var ed = g.get_node_or_null("EmoteDialog")
	if ed != null:
		if not _emote_styled:
			_emote_styled = true
			_style_emotes(ed)
		if ed.visible:
			_bring_to_front(ed)

var _log_was_open : bool = false
var _log_from : Rect2 = Rect2() # (where the log grows from: the last-action box tapped)

func _open_log_from(r : Rect2) -> void:
	_log_from = r
	game._on_combat_log_button_pressed()

# The match log opens smoothly: grows out of the tapped last-action box (else the screen center)
# while fading in.
func _animate_log_open(cl : Control) -> void:
	var from := _log_from
	_log_from = Rect2()
	var origin : Vector2 = from.get_center() if from.size != Vector2.ZERO else Vector2(W / 2.0, H / 2.0)
	cl.pivot_offset = origin - cl.global_position
	cl.scale = Vector2(0.15, 0.15)
	cl.modulate.a = 0.0
	var t : Tween = cl.create_tween().set_parallel(true)
	t.tween_property(cl, "scale", Vector2.ONE, 0.28).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	t.tween_property(cl, "modulate:a", 1.0, 0.18)

func _bring_to_front(c : Control) -> void:
	c.z_as_relative = false
	c.z_index = 210
	var par := c.get_parent()
	if c.get_index() != par.get_child_count() - 1:
		par.move_child(c, -1)

func _dos_font() -> Font:
	var f := SystemFont.new()
	f.font_names = PackedStringArray(["Menlo", "Consolas", "Courier New", "DejaVu Sans Mono", "Droid Sans Mono", "Roboto Mono", "monospace"])
	f.font_weight = 800
	return f

func _dos_button(b : Button, font : Font) -> void:
	for st in BUTTON_STATES:
		var sb := StyleBoxFlat.new()
		sb.bg_color = Color(0, 0.12, 0.02) if st == "pressed" else Color(0, 0, 0)
		sb.border_color = DOS_GREEN
		sb.set_border_width_all(2)
		sb.content_margin_left = 12.0
		sb.content_margin_right = 12.0
		sb.content_margin_top = 6.0
		sb.content_margin_bottom = 6.0
		b.add_theme_stylebox_override(st, sb)
	b.add_theme_font_override("font", font)
	b.add_theme_font_size_override("font_size", 22)
	for c in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color"]:
		b.add_theme_color_override(c, DOS_GREEN)

func _style_dos_log(cl : Control) -> void:
	var font := _dos_font()
	cl.get_node("CloseOuterClick").custom_minimum_size = Vector2(W, H)
	var panel : PanelContainer = cl.get_node("PanelContainer")
	var frame := StyleBoxFlat.new()
	frame.bg_color = Color(0, 0, 0)
	frame.border_color = Color(0.8, 0.82, 0.86) # silver
	frame.set_border_width_all(8)
	frame.set_corner_radius_all(3)
	frame.shadow_color = Color(0, 0, 0, 0.6)
	frame.shadow_size = 10
	panel.add_theme_stylebox_override("panel", frame)
	var vl : VBoxContainer = cl.get_node("PanelContainer/OuterMargin/VerticalLayout")
	vl.add_theme_constant_override("separation", 8)
	# A DOS prompt as the title.
	var title := Label.new()
	title.text = "C:\\EXCEED> TYPE COMBAT.LOG"
	title.add_theme_font_override("font", font)
	title.add_theme_font_size_override("font_size", 24)
	title.add_theme_color_override("font_color", DOS_GREEN)
	vl.add_child(title)
	vl.move_child(title, 0)
	var close : Button = vl.get_node("CloseButton")
	close.text = "[ CLOSE ]"
	_dos_button(close, font)
	var copy : Button = vl.get_node("LogButtons/CopyButton")
	copy.text = "[ COPY TO CLIPBOARD ]"
	_dos_button(copy, font)
	var lt : RichTextLabel = vl.get_node("LogText")
	lt.custom_minimum_size = Vector2(W - 64.0, H * 0.58)
	for k in ["normal_font", "bold_font", "italics_font", "bold_italics_font", "mono_font"]:
		lt.add_theme_font_override(k, font)
	for k in ["normal_font_size", "bold_font_size", "italics_font_size", "bold_italics_font_size", "mono_font_size"]:
		lt.add_theme_font_size_override(k, 20)
	lt.add_theme_color_override("default_color", DOS_GREEN)
	# A soft phosphor glow around the letters.
	lt.add_theme_color_override("font_shadow_color", Color(0.2, 1.0, 0.25, 0.35))
	lt.add_theme_constant_override("shadow_outline_size", 4)
	lt.add_theme_constant_override("shadow_offset_x", 0)
	lt.add_theme_constant_override("shadow_offset_y", 0)
	lt.add_theme_stylebox_override("normal", StyleBoxEmpty.new())
	lt.add_theme_stylebox_override("focus", StyleBoxEmpty.new())
	# Scanlines over the text.
	var scan := ColorRect.new()
	scan.mouse_filter = Control.MOUSE_FILTER_IGNORE
	scan.set_anchors_preset(Control.PRESET_FULL_RECT)
	var mat := ShaderMaterial.new()
	var sh := Shader.new()
	sh.code = "shader_type canvas_item;\nvoid fragment() {\n\tfloat on = step(2.0, mod(FRAGCOORD.y, 4.0));\n\tCOLOR = vec4(0.0, 0.0, 0.0, on * 0.18);\n}"
	mat.shader = sh
	scan.material = mat
	lt.add_child(scan)
	# Filters: two columns of green check boxes; the colour pickers go (the log is all green).
	var filters : HBoxContainer = vl.get_node("LogFilters")
	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 14)
	vl.add_child(grid)
	vl.move_child(grid, filters.get_index())
	for c in filters.get_children():
		if c is CheckBox:
			c.reparent(grid)
			c.add_theme_font_override("font", font)
			c.add_theme_font_size_override("font_size", 18)
			for k in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color", "font_hover_pressed_color"]:
				c.add_theme_color_override(k, DOS_GREEN)
			c.add_theme_color_override("icon_normal_color", DOS_GREEN)
			c.add_theme_color_override("icon_pressed_color", DOS_GREEN)
			c.add_theme_color_override("icon_hover_color", DOS_GREEN)
			c.add_theme_color_override("icon_hover_pressed_color", DOS_GREEN)
	filters.visible = false
	# All-green text: you in bright green, the opponent in a deeper green, cards pale.
	cl.log_player_color = "#d8ffd8"
	cl.log_opponent_color = "#5cff6a"
	cl.log_card_color = "#a8ff80"
	cl.text_filter = _dos_log_text

var _dos_color_re : RegEx
var _dos_name_re : RegEx
# The log, tidied for the DOS screen: any other colours turn green, and "Player" becomes your
# name.
func _dos_log_text(t : String) -> String:
	if _dos_color_re == null:
		_dos_color_re = RegEx.new()
		_dos_color_re.compile("\\[color=(?!#d8ffd8|#5cff6a|#a8ff80)[^\\]]*\\]")
		_dos_name_re = RegEx.new()
		_dos_name_re.compile("(\\[color=#d8ffd8\\]\\**)Player(\\[/color\\])")
	t = _dos_color_re.sub(t, "[color=#9dff9d]", true)
	var my_name := _ref_player_name(true)
	if my_name != "" and my_name != "Player":
		t = _dos_name_re.sub(t, "$1" + my_name.replace("$", "") + "$2", true)
		t = t.replace("Game Start - Player as", "Game Start - %s as" % my_name)
	# Each turn starts a new block, with a blank line before it.
	t = t.replace(" 's Turn Start!", "'s Turn Start!")
	var out : Array[String] = []
	for ln in t.split("\n"):
		if ln.contains("Turn Start!") and not out.is_empty():
			out.append("")
		out.append(ln)
	return "\n".join(out)

func _style_emotes(ed : Control) -> void:
	ed.get_node("CloseOuterClick").custom_minimum_size = Vector2(W, H)
	var panel : PanelContainer = ed.get_node("PanelContainer")
	panel.add_theme_stylebox_override("panel", _marble_style("panel"))
	var vl : VBoxContainer = ed.get_node("PanelContainer/OuterMargin/VerticalLayout")
	vl.add_theme_constant_override("separation", 18)
	var title := Label.new()
	title.text = "EMOTES"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 30)
	title.add_theme_color_override("font_color", Color(1, 0.95, 0.8))
	title.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
	title.add_theme_constant_override("outline_size", 6)
	vl.add_child(title)
	vl.move_child(title, 0)
	var imgs : GridContainer = vl.get_node("ImageButtons")
	imgs.columns = 4
	# A gold frame around each emote picture.
	for icon in imgs.get_children():
		if icon is PanelContainer:
			var gsb := StyleBoxFlat.new()
			gsb.bg_color = Color(0.08, 0.07, 0.05, 0.6)
			gsb.border_color = Color(0.86, 0.7, 0.36)
			gsb.set_border_width_all(3)
			gsb.set_corner_radius_all(6)
			gsb.set_content_margin_all(4)
			icon.add_theme_stylebox_override("panel", gsb)
	var txts : GridContainer = vl.get_node("TextButtons")
	txts.columns = 2
	txts.add_theme_constant_override("h_separation", 12)
	txts.add_theme_constant_override("v_separation", 12)
	for b in ed.find_children("*", "Button", true, false):
		if b.name == "CloseOuterClick":
			continue
		_marble_button(b)
		b.add_theme_font_size_override("font_size", 22)
		if b.get_parent() == txts:
			b.custom_minimum_size = Vector2((W - 140.0) / 2.0, 54.0)

# ---- Exceeded characters on the arena -----------------------------------------------------
# An exceeded character's arena icon gets a thicker, flashing, glowing border.

func _update_exceed_icons() -> void:
	var gw = game.game_wrapper
	if gw == null or gw.current_game == null:
		return
	# A quicker, deeper pulse: the glow swells and fades about twice a second, and the border
	# brightens with it.
	var pulse : float = 0.5 + 0.5 * sin(Time.get_ticks_msec() / 1000.0 * 6.0)
	var icon_pairs : Array = [[p1_icon, Enums.PlayerId.PlayerId_Player], [p2_icon, Enums.PlayerId.PlayerId_Opponent]]
	for key in aux_markers:
		var mk = aux_markers[key].get("marker", null)
		if mk != null and is_instance_valid(mk) and mk.has_meta("token_side"):
			var tside := int(mk.get_meta("token_side"))
			if _buddy_changes_on_exceed(tside):
				icon_pairs.append([mk, Enums.PlayerId.PlayerId_Player if tside == 0 else Enums.PlayerId.PlayerId_Opponent])
	for pair in icon_pairs:
		var icon : TextureRect = pair[0]
		if icon == null:
			continue
		var frame : Panel = icon.get_node_or_null("Frame")
		if frame == null:
			continue
		var col : Color = icon.get_meta("border_color", Color.WHITE)
		var ex : bool = gw.is_player_exceeded(pair[1])
		var glow : Panel = icon.get_node_or_null("ExceedGlow")
		var glow_col : Color = icon.get_meta("glow_color", col)
		if ex:
			var border : Color = col.lerp(Color.WHITE, 0.15 + 0.45 * pulse)
			# (twice the normal border: 8 for the big icons, 4 for the small token markers)
			var ew : int = int(icon.get_meta("frame_w", 4)) * 2
			frame.add_theme_stylebox_override("panel", _style(Color(0, 0, 0, 0), border, ew, 6))
			# The glow is drawn behind the portrait (a box shadow would tint the portrait).
			if glow == null:
				glow = Panel.new()
				glow.name = "ExceedGlow"
				glow.mouse_filter = Control.MOUSE_FILTER_IGNORE
				glow.show_behind_parent = true
				glow.set_anchors_preset(Control.PRESET_FULL_RECT)
				icon.add_child(glow)
			var gsb := _style(glow_col, Color(0, 0, 0, 0), 0, 6)
			gsb.shadow_color = Color(glow_col.r, glow_col.g, glow_col.b, 0.2 + 0.75 * pulse)
			gsb.shadow_size = int(4.0 + 12.0 * pulse) # up to 16px
			glow.add_theme_stylebox_override("panel", gsb)
			glow.visible = true
			frame.set_meta("exceed_on", true)
		elif frame.get_meta("exceed_on", false):
			frame.set_meta("exceed_on", false)
			if glow != null:
				glow.visible = false
			var nw : int = int(icon.get_meta("frame_w", 4))
			frame.add_theme_stylebox_override("panel", _style(Color(0, 0, 0, 0), col, nw, nw))

# ---- WILD SWING badge on wild-swung strike cards ------------------------------------------
const WILD_CLEAR_ZONES : Array[String] = ["AllCards/PlayerDiscards", "AllCards/OpponentDiscards", "AllCards/PlayerGauge", "AllCards/OpponentGauge",
		"AllCards/PlayerHand", "AllCards/PlayerDeck", "AllCards/OpponentDeck", "AllCards/PlayerSealed", "AllCards/OpponentSealed"]

func _update_wild_labels() -> void:
	# (the WILD SWING badge itself is in the card's badge stack: CardBase.set_wild)
	# Cards that left the strike lose the badge.
	for z in WILD_CLEAR_ZONES:
		var n = game.get_node_or_null(z)
		if n == null:
			continue
		for card in n.get_children():
			if card is CardBase and card._bonus_on.get("wild_swing", false):
				card.set_wild(false)

# ---- Opponent's revealed cards ---------------------------------------------------------
# "{opponent}'s REVEALED CARDS": a reference window split in two columns, HAND (cards of
# theirs known to be in hand) and DECK (their revealed top card). A bright green eye sits on
# their hand / deck while cards there are revealed; tapping either one opens the window. It
# opens by itself whenever something new is revealed, and can't be opened when nothing is.
# While a revealed card may be picked (e.g. Elegance: "you may discard it"), a tap on it
# selects / unselects it and the island's O confirms; otherwise a tap focuses the card.
var _reveal_entries : Dictionary = {}
var _reveal_open_at : float = -1.0 # (the revealed cards window is waiting to open since then)
var _reveal_pick_active := false
var _reveal_pick_selected := false
var _reveal_eyes : Array = [null, null, null, null] # their hand, their deck, your hand, your deck
var _reveal_my_sig := ""
var _reveal_side := 1 # whose revealed cards the window shows: 0 you, 1 the opponent
var _reveal_eye_tex : Texture2D = null
var _private_eye_cache : Dictionary = {} # neon colour (html) -> recoloured eye

# The green eye recoloured to a neon version of your side's colour (red or blue): the bright
# parts glow toward white, the dark outlines stay dark.
func _private_eye_tex() -> Texture2D:
	var neon := Color(1.0, 0.18, 0.32) if _player_first else Color(0.2, 0.75, 1.0)
	var key := neon.to_html()
	if _private_eye_cache.has(key):
		return _private_eye_cache[key]
	if _reveal_eye_tex == null:
		_reveal_eye_tex = load("res://assets/icons/greeneye.png")
	var img : Image = _reveal_eye_tex.get_image()
	if img.is_compressed():
		img.decompress()
	img.convert(Image.FORMAT_RGBA8)
	for y in range(img.get_height()):
		for x in range(img.get_width()):
			var c := img.get_pixel(x, y)
			if c.a <= 0.0:
				continue
			var v := maxf(c.r, maxf(c.g, c.b)) # the green's brightness
			var white := clampf((minf(c.r, c.b) - 0.35) / 0.65, 0.0, 1.0) # (its pale highlights)
			var col := (neon * v).lerp(Color(1, 1, 1), white)
			col.a = c.a
			img.set_pixel(x, y, col)
	var tex := ImageTexture.create_from_image(img)
	_private_eye_cache[key] = tex
	return tex

func _opp_reveal_info() -> Dictionary:
	return _reveal_info(1)

# ---- Your own top card, when you put it there from your hand ---------------------------------
var _self_top_id : int = -1

func _track_self_topdeck(event) -> void:
	var E = Enums.EventType
	if int(event["event_player"]) != int(Enums.PlayerId.PlayerId_Player):
		return
	var et = event["event_type"]
	if et == E.EventType_AddToDeck:
		# (checked before the game moves the card: it is still in your hand)
		var card = game.find_card_on_board(int(event["number"]))
		if card != null and card.get_parent() == game.get_hand_zone(true):
			_self_top_id = int(event["number"])
	elif et == E.EventType_ReshuffleDiscard:
		_self_top_id = -1

# The card definition id of your top card if you put it there yourself and it is still there.
func _self_known_top() -> String:
	if _self_top_id < 0:
		return ""
	var p = game.game_wrapper._get_player(Enums.PlayerId.PlayerId_Player)
	if p == null or p.deck.is_empty() or p.deck[0].id != _self_top_id:
		_self_top_id = -1 # drawn, moved or shuffled away
		return ""
	var lc = game.game_wrapper.get_card_database().get_card(_self_top_id)
	return str(lc.definition.get("id", "")) if lc != null else ""

# Your own deck's cards whose place you know: its top card when that is known (to both players,
# or only to you), and the cards you put in it yourself (Player.get_self_known_deck), until it is
# shuffled. [{id, def, label ("TOP 1", "TOP 2", "BOTTOM 1"...), public}], the top ones first from
# the top down, then the bottom ones from the bottom up.
func _self_deck_known() -> Array:
	var out : Array = []
	if game.observer_mode or game.game_wrapper == null or game.game_wrapper.current_game == null:
		return out
	var p = game.game_wrapper._get_player(Enums.PlayerId.PlayerId_Player)
	if p == null or p.deck.is_empty():
		return out
	var db = game.game_wrapper.get_card_database()
	var have := {} # card id -> [from the bottom, position]
	var top_id : int = p.deck[0].id
	var public_top : bool = int(p.public_topdeck_id) == top_id
	if public_top or int(p.get_seen_topdeck()) == top_id or _self_known_top() != "":
		have[top_id] = [false, 1]
	for k in p.get_self_known_deck():
		if not have.has(int(k["id"])):
			have[int(k["id"])] = [bool(k["bottom"]), int(k["pos"])]
	for cid in have:
		var lc = db.get_card(cid)
		if lc == null:
			continue
		var bottom : bool = have[cid][0]
		var pos : int = have[cid][1]
		out.append({"id": cid, "def": str(lc.definition.get("id", "")),
				"label": ("BOTTOM %d" if bottom else "TOP %d") % pos,
				"public": public_top and cid == top_id, "sort": (100000 + pos) if bottom else pos})
	out.sort_custom(func(a, b): return int(a["sort"]) < int(b["sort"]))
	return out

# The colour of a known deck card's eye: green when the opponent knows it too, otherwise the neon
# version of your side's colour (see _private_eye_tex).
var _eye_green_cache = null
func _known_deck_color(public : bool) -> Color:
	if public:
		if _eye_green_cache == null:
			_eye_green_cache = _eye_green()
		return _eye_green_cache
	return Color(1.0, 0.18, 0.32) if _player_first else Color(0.2, 0.75, 1.0)

# A known deck card's row: outlined in its eye's colour, with where it is ("TOP 1", "BOTTOM 1")
# right-aligned over the row's text.
func _mark_known_deck_cell(cell : Control, labels : Array, color : Color) -> void:
	cell.set_meta("known_color", color)
	cell.add_theme_stylebox_override("panel", _ref_cell_style(false, color))
	var mc := MarginContainer.new()
	mc.name = "KnownPlace"
	mc.add_theme_constant_override("margin_right", 10)
	mc.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var lab := Label.new()
	lab.text = "\n".join(PackedStringArray(labels))
	lab.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	lab.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lab.add_theme_font_size_override("font_size", 16 if labels.size() < 2 else 13)
	lab.add_theme_color_override("font_color", color.lerp(Color(1, 1, 1), 0.25))
	lab.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.95))
	lab.add_theme_constant_override("outline_size", 6)
	lab.mouse_filter = Control.MOUSE_FILTER_IGNORE
	mc.add_child(lab)
	cell.add_child(mc)

# What of a player's hand / deck is known: side 0 you, 1 the opponent.
func _reveal_info(side : int) -> Dictionary:
	var pid := Enums.PlayerId.PlayerId_Player if side == 0 else Enums.PlayerId.PlayerId_Opponent
	var info = game.game_wrapper.get_player_public_hand_info(pid)
	var hand := {} # card definition id -> [known count, maybe-in-hand count]
	for k in info["known"]:
		hand[k] = [int(info["known"][k]), 0]
	for k in info["questionable"]:
		if hand.has(k):
			hand[k][1] = int(info["questionable"][k])
		else:
			hand[k] = [0, int(info["questionable"][k])]
	var top := str(info["topdeck"])
	if side == 0 and top == "":
		# A card you put on top of your own deck from your hand (Stolz...): you know what it
		# is even though the opponent doesn't.
		top = _self_known_top()
	if side == 0:
		var known : Array = []
		for k in _self_deck_known():
			known.append({"id": k["id"], "def": k["def"], "label": k["label"], "public": k["public"]})
		return {"hand": hand, "deck": top, "known": known}
	return {"hand": hand, "deck": top}

# A player's deck-reference copy of a card (any copy will do for showing it).
func _ref_card(side : int, def_id : String):
	var db = game.game_wrapper.get_card_database()
	for card in game.get_node("AllCards/%sAllCopy" % ("Player" if side == 0 else "Opponent")).get_children():
		if card.card_id < 0:
			continue
		var lc = db.get_card(card.card_id - game.ReferenceScreenIdRangeStart)
		if lc != null and str(lc.definition.get("id", "")) == def_id:
			return card
	return null

# An effect choice "discard the opponent's revealed top card / pass".
func _reveal_pick_info() -> Dictionary:
	var g = game
	if g.observer_mode or g.ui_state != g.UIState.UIState_MakeChoice or not g.action_menu_container.visible:
		return {}
	var di = g.game_wrapper.get_decision_info()
	if di == null or di.type != Enums.DecisionType.DecisionType_EffectChoice:
		return {}
	var ch : Array = di.choice
	if ch.size() != 2 or g.current_action_menu_choices.size() < 2:
		return {}
	var d := -1
	var p := -1
	for i in range(2):
		var et := str(ch[i].get("effect_type", "")) if ch[i] is Dictionary else ""
		if et == "discard_opponent_topdeck":
			d = i
		elif et == "pass":
			p = i
	if d < 0 or p < 0:
		return {}
	return {"discard": d, "pass": p}

func _revealed_showing() -> bool:
	return game.card_popout_parent.get_child_count() > 0 \
			and int(game.popout_type_showing) == int(game.CardPopoutType.CardPopoutType_RevealedOpponent)

func open_revealed_box(side : int = 1) -> void:
	var ri := _reveal_info(side)
	if ri["hand"].is_empty() and ri["deck"] == "":
		return
	_reveal_side = side
	game.reset_revealed_cards()
	game.show_popout(game.CardPopoutType.CardPopoutType_RevealedOpponent, "REVEALED CARDS",
			game.get_node("AllCards/OpponentRevealed"))

func _toggle_revealed_box(side : int = 1) -> void:
	if _revealed_showing() and _reveal_side == side:
		game.close_popout()
	else:
		open_revealed_box(side)

func _place_reveal_eye(i : int, on : bool, rect : Rect2) -> void:
	var eye : TextureRect = _reveal_eyes[i]
	if not on:
		if eye != null:
			eye.visible = false
		return
	if eye == null or not is_instance_valid(eye):
		if _reveal_eye_tex == null:
			_reveal_eye_tex = load("res://assets/icons/greeneye.png")
		eye = TextureRect.new()
		eye.texture = _reveal_eye_tex
		eye.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		eye.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		eye.mouse_filter = Control.MOUSE_FILTER_IGNORE
		eye.z_index = 8 # under a focused card (z 10)
		game.add_child(eye)
		_reveal_eyes[i] = eye
	var s := minf(56.0, minf(rect.size.x, rect.size.y) * 0.8)
	eye.size = Vector2(s, s)
	eye.global_position = rect.get_center() - Vector2(s, s) / 2.0
	eye.visible = true

var _eye_fly_until_ms : int = 0

# True when, since the last check, their known top card left the deck and the only newly known
# hand cards are that same card (they drew it).
func _reveal_moved_to_hand(ri : Dictionary) -> bool:
	var old_deck := ""
	for e in _reveal_entries:
		if str(e).begins_with("d:"):
			old_deck = str(e).substr(2)
	if old_deck == "" or ri["deck"] == old_deck:
		return false
	var any_new := false
	for k in ri["hand"]:
		var key := "h:%s:%d:%d" % [k, ri["hand"][k][0], ri["hand"][k][1]]
		if not _reveal_entries.has(key):
			if str(k) != old_deck:
				return false
			any_new = true
	return any_new

func _fly_reveal_eye(src : TextureRect, target : Rect2) -> void:
	var s := minf(56.0, minf(target.size.x, target.size.y) * 0.8)
	var fly := TextureRect.new()
	fly.texture = src.texture
	fly.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	fly.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	fly.mouse_filter = Control.MOUSE_FILTER_IGNORE
	fly.z_index = src.z_index
	game.add_child(fly)
	fly.size = src.size
	fly.global_position = src.global_position
	var dur := 0.55
	_eye_fly_until_ms = Time.get_ticks_msec() + int(dur * 1000.0 / ANIM_PACE)
	var t := fly.create_tween().set_parallel(true)
	t.tween_property(fly, "global_position", target.get_center() - Vector2(s, s) / 2.0, dur).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	t.tween_property(fly, "size", Vector2(s, s), dur)
	t.chain().tween_callback(fly.queue_free)

func _update_revealed() -> void:
	var g = game
	var ri := _opp_reveal_info()
	var hand_on : bool = not ri["hand"].is_empty()
	var deck_on : bool = ri["deck"] != ""
	var mine := _reveal_info(0)
	var r0 = hand_pile_rects[1]
	var r2 = hand_pile_rects[0]
	# They drew their known top card: its eye glides from their deck to their hand (and, as
	# nothing new was learned, the revealed cards window doesn't pop up).
	var moved := _reveal_moved_to_hand(ri)
	if moved and _reveal_eyes[1] != null and is_instance_valid(_reveal_eyes[1]) and _reveal_eyes[1].visible and r0 != null:
		_fly_reveal_eye(_reveal_eyes[1], r0.get_global_rect())
	var flying : bool = Time.get_ticks_msec() < _eye_fly_until_ms
	_place_reveal_eye(0, hand_on and not flying, r0.get_global_rect() if r0 != null else Rect2())
	_place_reveal_eye(1, deck_on, odeck_rect.get_global_rect() if odeck_rect != null else Rect2())
	_place_reveal_eye(2, not mine["hand"].is_empty(), r2.get_global_rect() if r2 != null else Rect2())
	_place_reveal_eye(3, mine["deck"] != "" or not mine["known"].is_empty(), deck_rect.get_global_rect() if deck_rect != null else Rect2())
	# Known only to you (you put it there yourself): the same eye, in a neon version of your colour.
	if _reveal_eyes[3] != null and is_instance_valid(_reveal_eyes[3]) and _reveal_eyes[3].visible:
		var public_top := str(g.game_wrapper.get_player_public_hand_info(Enums.PlayerId.PlayerId_Player)["topdeck"])
		var want : Texture2D = _private_eye_tex() if public_top == "" or mine["deck"] == "" else _reveal_eye_tex
		if _reveal_eyes[3].texture != want:
			_reveal_eyes[3].texture = want
	# Your own revealed cards window (opened from your deck): keep it current.
	if _revealed_showing() and _reveal_side == 0:
		var msig := JSON.stringify(mine)
		if mine["hand"].is_empty() and mine["deck"] == "" and mine["known"].is_empty():
			g.close_popout()
		elif msig != _reveal_my_sig:
			var mp = g.card_popout_parent.get_child(0)
			if mp.has_meta("phone_fitted"):
				fit_popout(mp)
		_reveal_my_sig = msig
	# What is revealed now; anything new opens the window.
	var entries := {}
	for k in ri["hand"]:
		entries["h:%s:%d:%d" % [k, ri["hand"][k][0], ri["hand"][k][1]]] = true
	if deck_on:
		entries["d:" + ri["deck"]] = true
	var grew := false
	for e in entries:
		if not _reveal_entries.has(e):
			grew = true
	if moved:
		grew = false # the same card, just moved from their deck to their hand
	var changed : bool = grew or entries.size() != _reveal_entries.size()
	_reveal_entries = entries
	var pick_on := not _reveal_pick_info().is_empty() and deck_on
	var pick_changed : bool = pick_on != _reveal_pick_active
	if pick_changed:
		_reveal_pick_active = pick_on
		_reveal_pick_selected = false
		# The pick is over (discarded or passed, e.g. Elegance): the window it opened closes.
		# (Tap their deck or hand icon to look again.)
		if not pick_on and _revealed_showing() and _reveal_side == 1:
			g.close_popout()
	var showing := _revealed_showing() and _reveal_side == 1
	if entries.is_empty():
		_reveal_open_at = -1.0
		if showing:
			g.close_popout()
		return
	var other_pick : bool = g.card_popout_parent.get_child_count() > 0 and not showing \
			and _popout_selecting(g.popout_type_showing)
	if (grew or (pick_changed and pick_on)) and not showing and not other_pick:
		_reveal_open_at = _now_s() # (opens once a boost being played has reached its box)
	if _reveal_open_at >= 0.0:
		if showing or other_pick:
			_reveal_open_at = -1.0
		elif not boost_card_arriving() or _now_s() - _reveal_open_at > 6.0:
			_reveal_open_at = -1.0
			open_revealed_box(1)
	elif (changed or pick_changed) and showing:
		var popout = g.card_popout_parent.get_child(0)
		if popout.has_meta("phone_fitted"):
			fit_popout(popout)
	_update_reveal_selection()

func _update_reveal_selection() -> void:
	if not _revealed_showing():
		return
	var popout = game.card_popout_parent.get_child(0)
	var cell = popout.find_child("RevealDeckCell", true, false)
	if cell == null:
		return
	var sel : bool = _reveal_pick_active and _reveal_pick_selected
	if sel != bool(cell.get_meta("ref_selected_flag", false)):
		cell.set_meta("ref_selected_flag", sel)
		cell.add_theme_stylebox_override("panel", _ref_cell_style(sel))

# One list row: [count] [gauge icon] "Card name - Boost name", the whole row tappable.
# Wraps a list row so its tap button also covers its share of the gap around it: a tap between
# two rows picks the nearer row instead of falling through and closing the window.
# List-window rows: tall enough to hit with a fingertip on a phone (they were 42).
const REF_ROW_H := 52.0
const REF_ROW_GAP_ABOVE := 7
const REF_ROW_GAP_BELOW := 1

func _gap_slot(cell : Control) -> PanelContainer:
	var slot := PanelContainer.new()
	slot.add_theme_stylebox_override("panel", StyleBoxEmpty.new())
	slot.mouse_filter = Control.MOUSE_FILTER_IGNORE
	slot.set_meta("ref_panel", cell)
	var gap := MarginContainer.new()
	gap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	gap.add_theme_constant_override("margin_left", 4)
	gap.add_theme_constant_override("margin_right", 4)
	# Most of the space between rows goes to the row below it: a finger lands a little higher
	# than it aims, so a tap just above a row picks that row rather than the one above.
	gap.add_theme_constant_override("margin_top", REF_ROW_GAP_ABOVE)
	gap.add_theme_constant_override("margin_bottom", REF_ROW_GAP_BELOW)
	slot.add_child(gap)
	gap.add_child(cell)
	for c in cell.get_children():
		if c is Button:
			cell.remove_child(c)
			slot.add_child(c)
	return slot

func _make_ref_cell(card, count_text : String, cell_w : float, tap : Callable, hold : Callable) -> PanelContainer:
	var cell := PanelContainer.new()
	cell.custom_minimum_size = Vector2(cell_w, REF_ROW_H)
	cell.add_theme_stylebox_override("panel", _ref_cell_style(false))
	cell.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var inset := MarginContainer.new()
	for side in ["left", "right", "top", "bottom"]:
		inset.add_theme_constant_override("margin_" + side, 3)
	inset.mouse_filter = Control.MOUSE_FILTER_IGNORE
	cell.add_child(inset)
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 8)
	hb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	inset.add_child(hb)
	var cnt := Label.new()
	cnt.text = count_text
	cnt.custom_minimum_size = Vector2(40.0, 0.0)
	cnt.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	cnt.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	cnt.add_theme_font_size_override("font_size", 24 if count_text.length() <= 2 else 17)
	cnt.add_theme_stylebox_override("normal", _style(Color(0.02, 0.03, 0.06, 0.95), Color(1, 1, 1, 0.8), 2, 5))
	cnt.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hb.add_child(cnt)
	var ic := TextureRect.new()
	ic.custom_minimum_size = Vector2(40.0, 40.0)
	ic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	ic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	ic.texture = _moon_icon(card)
	ic.mouse_filter = Control.MOUSE_FILTER_IGNORE
	if str(card.badge_text) != "":
		ic.add_child(_make_badge_label(card, 40.0))
	hb.add_child(ic)
	var lab := Label.new()
	lab.text = "%s - %s" % [str(card.card_attack_name), str(card.card_boost_name)]
	lab.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	lab.custom_minimum_size = Vector2(cell_w - 40.0 - 40.0 - 16.0 - 14.0, 0.0)
	lab.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lab.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lab.add_theme_font_size_override("font_size", 17)
	lab.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hb.add_child(lab)
	var row_btn := _invisible_button()
	cell.add_child(row_btn)
	_wire_tap_hold(row_btn, tap, hold)
	return cell

# The extra cards window (the asterisk): no list, the cards themselves fill the window like the
# hand does, fanned when there is more than one. A tap zooms a card (or picks it, while the game
# wants a pick from this window); a long press always zooms.
func _build_extra_list(popout : Control, holder : Node) -> void:
	var rows_node : Control = popout.rows
	rows_node.visible = false
	popout.instruction_box.visible = false
	popout.title_label.get_parent().visible = false
	for b in popout.find_children("*", "Button", true, false):
		if str(b.text).to_lower().contains("close"):
			b.visible = false
	var T = game.CardPopoutType
	var t = game.popout_type_showing
	var is_p : bool = t == T.CardPopoutType_BuddyPlayer
	var cards : Array = []
	for row in rows_node.get_children():
		for spot in row.get_children():
			for c in spot.get_children():
				if c is CardBase:
					cards.append(c)
	# Characters whose extra cards window shows another zone (D'Janette's Spell Circle...):
	# their buddy (puppet) card is listed first all the same.
	var side_deck : Dictionary = game.player_deck if is_p else game.opponent_deck
	if side_deck.get("buddy_link_to_zone"):
		cards = _buddy_ref_cards(0 if is_p else 1) + cards
	var list := VBoxContainer.new()
	list.name = "RefList"
	list.set_meta("ref_kind", "extra")
	list.add_theme_constant_override("separation", 0)
	list.mouse_filter = Control.MOUSE_FILTER_IGNORE
	holder.add_child(list)
	var fw : float = W - 44.0
	# Tall enough for hand-sized cards (the window shrinks a little to fit if it must).
	var fh : float = maxf(hand_h - 120.0, CARD_H * hand_scale + 2.0)
	var title := Label.new()
	title.name = "RefTitle"
	var stock : String = str(popout.title_label.text).strip_edges()
	var what := "EXTRA CARDS"
	if stock != "" and not stock.to_upper().ends_with("EXTRA CARDS"):
		what = stock.to_upper()
	title.text = "%s's %s" % [_ref_player_name(is_p), what]
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.custom_minimum_size = Vector2(fw, 0.0)
	title.clip_text = true
	title.add_theme_font_size_override("font_size", 26)
	title.add_theme_color_override("font_color", Color(1.0, 0.9, 1.0))
	title.add_theme_color_override("font_outline_color", Color(1.0, 0.18, 0.8))
	title.add_theme_constant_override("outline_size", 8)
	title.mouse_filter = Control.MOUSE_FILTER_IGNORE
	list.add_child(title)
	var fan := Control.new()
	fan.name = "ExtraFan"
	fan.custom_minimum_size = Vector2(fw, fh)
	fan.mouse_filter = Control.MOUSE_FILTER_IGNORE
	fan.set_meta("keep_mouse", true)
	list.add_child(fan)
	if cards.is_empty():
		var empty := Label.new()
		empty.text = "(empty)"
		empty.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		empty.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		empty.add_theme_font_size_override("font_size", 22)
		empty.add_theme_color_override("font_color", Color(0.6, 1.0, 1.0, 0.8))
		empty.position = Vector2.ZERO
		empty.size = Vector2(fw, fh)
		empty.mouse_filter = Control.MOUSE_FILTER_IGNORE
		fan.add_child(empty)
		return
	# Laid out exactly like your hand: same card size, same overlap, all upright in a row.
	var n := cards.size()
	var cw : float = CARD_W * hand_scale
	var ch : float = CARD_H * hand_scale
	var margin := 24.0 # (clear of the neon frame)
	var step : float = cw
	if n > 1:
		step = clampf((fw - 2.0 * margin - cw) / (n - 1), 34.0, cw * 0.55)
	var total : float = cw + step * (n - 1)
	var x0 : float = (fw - total) / 2.0
	for i in range(n):
		var c : CardBase = cards[i]
		var btn := _invisible_button()
		btn.position = Vector2(x0 + i * step, maxf((fh - ch) / 2.0, 0.0))
		btn.size = Vector2(cw, ch)
		btn.set_meta("extra_card_id", c.card_id)
		var img := TextureRect.new()
		img.mouse_filter = Control.MOUSE_FILTER_IGNORE
		img.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		img.stretch_mode = TextureRect.STRETCH_SCALE
		img.texture = c.card_url_loaded_image if c.card_front.visible else c.card_url_loaded_cardback
		img.set_anchors_preset(Control.PRESET_FULL_RECT)
		btn.add_child(img)
		var sel := Panel.new()
		sel.name = "Sel"
		sel.mouse_filter = Control.MOUSE_FILTER_IGNORE
		sel.set_anchors_preset(Control.PRESET_FULL_RECT)
		sel.add_theme_stylebox_override("panel", _style(Color(0, 0, 0, 0), Color(1.0, 0.3, 0.85), 5, 8))
		sel.visible = false
		btn.add_child(sel)
		fan.add_child(btn)
		var card_ref : WeakRef = weakref(c)
		var zoom := func():
			var cc = card_ref.get_ref()
			if cc == null:
				return
			# The window's own copy is face up (the real card may be face down, set aside).
			show_popout_preview(cc.card_id, cc)
		var tap := func():
			var cc = card_ref.get_ref()
			if cc == null:
				return
			if _popout_selecting(game.popout_type_showing) and cc.card_id >= 0 \
					and not cc.card_id in [CardBase.CharacterCardReferenceId, CardBase.BuddyCardReferenceId]:
				var board = game.find_card_on_board(cc.card_id)
				if board != null:
					_selecting = true
					game.on_card_clicked(board)
					_selecting = false
					_update_extra_selection()
					return
			zoom.call()
		_wire_tap_hold(btn, tap, zoom)
	_update_extra_selection()

# Picked cards in the extra cards window get a bright pink outline.
func _update_extra_selection() -> void:
	if game.card_popout_parent.get_child_count() == 0:
		return
	var fan = game.card_popout_parent.get_child(0).find_child("ExtraFan", true, false)
	if fan == null:
		return
	var ids := {}
	for c in game.selected_cards:
		if is_instance_valid(c):
			ids[c.card_id] = true
	for btn in fan.get_children():
		if btn is Button:
			btn.get_node("Sel").visible = ids.has(int(btn.get_meta("extra_card_id", -999)))

# ---- Choosing from the top of your deck (Idealism: Boost / Strike / Pass) ----------------------
# The looked-at cards are listed in the revealed cards window (top card first); a tap selects one
# (a long press zooms it) and its options become the island's buttons.
func _topdeck_picking() -> bool:
	var g = game
	return not g.observer_mode and g.ui_state == g.UIState.UIState_SelectCards \
			and g.ui_sub_state == g.UISubState.UISubState_SelectCards_ChooseFromTopdeck

# The options for the selected card: [{text, ok (action index, -1 = pass), disabled}].
func _topdeck_options() -> Array:
	var di = game.game_wrapper.get_decision_info()
	var out : Array = []
	if di == null:
		return out
	for i in range(di.action.size()):
		out.append({"text": game.get_string_for_action_choice(di.action[i]), "ok": i, "disabled": false})
	if di.can_pass:
		out.append({"text": "Pass", "ok": -1, "disabled": false})
	return out

# The cards being chosen from, top card first.
func _topdeck_cards() -> Array:
	var di = game.game_wrapper.get_decision_info()
	var out : Array = []
	if di == null:
		return out
	for cid in game.game_wrapper.get_player_top_cards(game.current_topdeck_choosing_player, int(di.amount)):
		var c = game.find_card_on_board(cid)
		if c != null:
			out.append(c)
	return out

func _topdeck_source_name() -> String:
	var di = game.game_wrapper.get_decision_info()
	if di == null or di.choice_card_id < 0:
		return ""
	var lc = game.game_wrapper.get_card_database().get_card(di.choice_card_id)
	if lc == null:
		return ""
	var bn := str(lc.definition.get("boost", {}).get("display_name", ""))
	return bn if bn != "" else str(lc.definition.get("display_name", ""))

# The verb for a top-of-deck action ("Choose a card to discard").
func _topdeck_verb(action : String) -> String:
	match action:
		"discard": return "discard"
		"add_to_hand": return "draw"
		"add_to_gauge": return "add to Gauge"
		"add_to_sealed": return "seal"
		"add_to_overdrive": return "add to Overdrive"
		"boost": return "boost"
		"strike": return "strike with"
	return str(game.get_string_for_action_choice(action)).to_lower()

func _topdeck_title() -> String:
	var src := _topdeck_source_name()
	var pre := (src + ": ") if src != "" else ""
	# One thing to do with the chosen card, and no passing (Morathi's Exceed: discard one, then
	# draw one): "Choose a card to discard".
	var di = game.game_wrapper.get_decision_info()
	if di != null and di.action is Array and di.action.size() == 1 and not di.can_pass:
		if game.selected_cards.size() == 1:
			return "%s %s?" % [str(game.get_string_for_action_choice(di.action[0])), str(game.selected_cards[0].card_attack_name)]
		return "Choose a card to %s" % _topdeck_verb(str(di.action[0]))
	if game.selected_cards.size() == 1:
		var opts := _topdeck_options()
		if opts.size() == 1:
			return "%s%s %s?" % [pre, str(opts[0]["text"]), str(game.selected_cards[0].card_attack_name)]
		return "%sWhat will you do with %s?" % [pre, str(game.selected_cards[0].card_attack_name)]
	return "%sSelect one of the top cards of your deck" % pre

func _topdeck_select(card) -> void:
	_selecting = true
	if card in game.selected_cards:
		game.on_card_clicked(card) # deselect
	else:
		for c in game.selected_cards.duplicate():
			game.on_card_clicked(c) # only one at a time: switch to this one
		game.on_card_clicked(card)
	_selecting = false
	_choice_key = "" # the island's buttons are rebuilt for the new selection

func _build_topdeck_list(popout : Control, holder : Node) -> void:
	popout.rows.visible = false
	popout.instruction_box.visible = false
	popout.title_label.get_parent().visible = false
	for b in popout.find_children("*", "Button", true, false):
		if str(b.text).to_lower().contains("close"):
			b.visible = false
	var cell_w : float = floorf(W - 52.0)
	var list := VBoxContainer.new()
	list.name = "RefList"
	list.set_meta("ref_kind", "topdeck")
	list.add_theme_constant_override("separation", 10)
	list.mouse_filter = Control.MOUSE_FILTER_IGNORE
	holder.add_child(list)
	var title := Label.new()
	title.name = "RefTitle"
	title.text = "%s's REVEALED CARDS" % _ref_player_name(true)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.custom_minimum_size = Vector2(cell_w + 8.0, 0.0)
	title.clip_text = true
	title.add_theme_font_size_override("font_size", 26)
	title.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
	title.add_theme_constant_override("outline_size", 6)
	title.mouse_filter = Control.MOUSE_FILTER_IGNORE
	list.add_child(title)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 0)
	col.mouse_filter = Control.MOUSE_FILTER_IGNORE
	list.add_child(col)
	var sub := Label.new()
	sub.text = "TOP OF DECK"
	sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	sub.add_theme_font_size_override("font_size", 22)
	sub.add_theme_color_override("font_color", Color(0.75, 1.0, 0.75))
	sub.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
	sub.add_theme_constant_override("outline_size", 5)
	sub.mouse_filter = Control.MOUSE_FILTER_IGNORE
	col.add_child(sub)
	var db = game.game_wrapper.get_card_database()
	var cards := _topdeck_cards()
	for i in range(cards.size()):
		var real = cards[i]
		# The deck-reference copy draws the icon (it knows whose deck it is from).
		var shown = real
		var lc = db.get_card(real.card_id)
		if lc != null:
			var ref = _ref_card(0, str(lc.definition.get("id", "")))
			if ref != null:
				shown = ref
		var tap := func(): _topdeck_select(real)
		var hold := func(): show_popout_preview(real.card_id, shown)
		var cell := _make_ref_cell(shown, str(i + 1), cell_w, tap, hold)
		cell.set_meta("td_card", real)
		cell.set_meta("ref_selected_flag", false)
		col.add_child(_gap_slot(cell))
	_update_topdeck_selection(list)

func _update_topdeck_selection(list) -> void:
	if list == null or str(list.get_meta("ref_kind", "")) != "topdeck":
		return
	for cell in list.find_children("*", "PanelContainer", true, false):
		if not cell.has_meta("td_card"):
			continue
		var sel : bool = cell.get_meta("td_card") in game.selected_cards
		if sel != bool(cell.get_meta("ref_selected_flag", false)):
			cell.set_meta("ref_selected_flag", sel)
			cell.add_theme_stylebox_override("panel", _ref_cell_style(sel))

func _build_revealed_list(popout : Control, holder : Node) -> void:
	popout.rows.visible = false
	popout.instruction_box.visible = false
	popout.title_label.get_parent().visible = false
	for b in popout.find_children("*", "Button", true, false):
		if str(b.text).to_lower().contains("close"):
			b.visible = false
	var side := _reveal_side
	var ri := _reveal_info(side)
	var db = game.game_wrapper.get_card_database()
	var cell_w : float = floorf((W - 52.0) / 2.0)
	var list := VBoxContainer.new()
	list.name = "RefList"
	list.set_meta("ref_kind", "revealed")
	list.add_theme_constant_override("separation", 10)
	list.mouse_filter = Control.MOUSE_FILTER_IGNORE
	holder.add_child(list)
	var title := Label.new()
	title.name = "RefTitle"
	title.text = "%s's REVEALED CARDS" % _ref_player_name(side == 0)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.custom_minimum_size = Vector2(cell_w * 2.0 + 8.0, 0.0)
	title.clip_text = true
	title.add_theme_font_size_override("font_size", 26)
	title.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
	title.add_theme_constant_override("outline_size", 6)
	title.mouse_filter = Control.MOUSE_FILTER_IGNORE
	list.add_child(title)
	var cols := HBoxContainer.new()
	cols.add_theme_constant_override("separation", 0) # the rows' tap areas fill the gaps
	cols.mouse_filter = Control.MOUSE_FILTER_IGNORE
	list.add_child(cols)
	var order := {"normal": 0, "special": 1, "ultra": 2}
	for col_name in ["HAND", "DECK"]:
		var col := VBoxContainer.new()
		col.custom_minimum_size = Vector2(cell_w + 8.0, 0.0)
		col.add_theme_constant_override("separation", 0)
		col.mouse_filter = Control.MOUSE_FILTER_IGNORE
		cols.add_child(col)
		var sub := Label.new()
		sub.text = col_name
		sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		sub.add_theme_font_size_override("font_size", 22)
		sub.add_theme_color_override("font_color", Color(0.75, 1.0, 0.75))
		sub.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
		sub.add_theme_constant_override("outline_size", 5)
		sub.mouse_filter = Control.MOUSE_FILTER_IGNORE
		col.add_child(sub)
		var rows : Array = [] # [type order, name, card, count text, is deck card]
		if col_name == "HAND":
			for def_id in ri["hand"]:
				var card = _ref_card(side, def_id)
				if card == null:
					continue
				var known : int = ri["hand"][def_id][0]
				var maybe : int = ri["hand"][def_id][1]
				var txt := str(known + maybe) + ("?" if maybe > 0 else "")
				var def = db.get_card(card.card_id - game.ReferenceScreenIdRangeStart).definition
				rows.append([order.get(str(def.get("type", "")), 3), str(card.card_attack_name), card, txt, false])
		elif side == 0 and not ri.get("known", []).is_empty():
			# Your deck: every card whose place you know, from the top down, then the bottom up.
			for k in ri["known"]:
				var kcard = _ref_card(0, str(k["def"]))
				if kcard != null:
					rows.append([int(rows.size()), "", kcard, "1", false, k])
		elif ri["deck"] != "":
			var card = _ref_card(side, ri["deck"])
			if card != null:
				rows.append([0, "", card, "1", side == 1])
		rows.sort_custom(func(a, b): return a[0] < b[0] or (a[0] == b[0] and a[1] < b[1]))
		if rows.is_empty():
			var none := Label.new()
			none.text = "(none)"
			none.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			none.add_theme_font_size_override("font_size", 18)
			none.modulate = Color(1, 1, 1, 0.6)
			none.mouse_filter = Control.MOUSE_FILTER_IGNORE
			col.add_child(none)
		for r in rows:
			var card = r[2]
			var is_deck_card : bool = r[4]
			var focus := func(): show_popout_preview(card.card_id, card)
			var tap := func():
				if is_deck_card and _reveal_pick_active:
					_reveal_pick_selected = not _reveal_pick_selected
					_update_reveal_selection()
					return
				focus.call()
			var cell := _make_ref_cell(card, r[3], cell_w, tap, focus)
			if is_deck_card:
				cell.name = "RevealDeckCell"
			if r.size() > 5:
				_mark_known_deck_cell(cell, [str(r[5]["label"])], _known_deck_color(bool(r[5]["public"])))
			col.add_child(_gap_slot(cell))
	_update_reveal_selection()

# ---- "A pick is waiting" glow ------------------------------------------------------
# While the game is asking for cards from a gauge / discard reference, that window's border
# and the icon that opens it glow gently in the selection colour, so a player who closed the
# window to check something can see where the pick is waiting.
const PICK_GLOW_COLOR := Color(1.0, 0.2, 0.8)
var _pick_glow_t : float = 0.0
var _pick_glows : Dictionary = {} # popout type -> Panel (icon glow)
var _pick_glow_window : Panel = null
var _hand_pick_glow : Panel = null
var _hand_pick_on : bool = false
var _hand_pick_check_t : float = 0.0

# True while you are choosing cards and some card in your hand can be chosen (an action's or an
# effect's cost, discarding down to hand size at the end of the turn, a mulligan, ...).
func _hand_pick_wanted() -> bool:
	var g = game
	if g.observer_mode or g.ui_state != g.UIState.UIState_SelectCards:
		return false
	for card in g.get_hand_zone(true).get_children():
		if is_instance_valid(card) and (card.selected or g.can_select_card(card)):
			return true
	return false

# The hand area glows like the gauge / deck / discard icons do while a pick there is awaited.
func _update_hand_pick_glow(pulse : float, popout_waiting) -> void:
	_hand_pick_check_t -= get_process_delta_time()
	if _hand_pick_check_t <= 0.0:
		_hand_pick_check_t = 0.15 # (checking every card every frame isn't needed)
		_hand_pick_on = popout_waiting == null and _hand_pick_wanted()
	if not _hand_pick_on:
		if _hand_pick_glow != null and is_instance_valid(_hand_pick_glow):
			_hand_pick_glow.visible = false
		return
	if _hand_pick_glow == null or not is_instance_valid(_hand_pick_glow):
		_hand_pick_glow = Panel.new()
		_hand_pick_glow.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_hand_pick_glow.z_index = 8 # under a focused card (z 10)
		game.add_child(_hand_pick_glow)
	_hand_pick_glow.position = Vector2(4.0, hand_y + 4.0)
	_hand_pick_glow.size = Vector2(W - 8.0, hand_h - 8.0)
	_hand_pick_glow.add_theme_stylebox_override("panel", _pick_glow_style(pulse, 4))
	_hand_pick_glow.visible = true

# Choosing a strike card: your deck icon glows along with the hand area (a tap on it wild swings).
var _deck_ws_glow : Panel = null

func _update_deck_ws_glow(pulse : float) -> void:
	var target : Control = panels.get("deck_btn_p")
	var on : bool = _is_strike_pick() and target != null and target.is_visible_in_tree()
	if not on:
		if _deck_ws_glow != null and is_instance_valid(_deck_ws_glow):
			_deck_ws_glow.visible = false
		return
	if _deck_ws_glow == null or not is_instance_valid(_deck_ws_glow):
		_deck_ws_glow = Panel.new()
		_deck_ws_glow.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_deck_ws_glow.z_index = 8 # under a focused card (z 10)
		game.add_child(_deck_ws_glow)
	var r : Rect2 = target.get_global_rect()
	_deck_ws_glow.global_position = r.position - Vector2(2, 2)
	_deck_ws_glow.size = r.size + Vector2(4, 4)
	# (brighter, steady, while the wild swing is picked and waiting for its confirmation)
	_deck_ws_glow.add_theme_stylebox_override("panel", _pick_glow_style(1.0 if _ws_pending_live() else pulse, 4 if _ws_pending_live() else 3))
	_deck_ws_glow.visible = true

func _pick_glow_style(pulse : float, width : int) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.draw_center = false
	sb.border_color = Color(PICK_GLOW_COLOR, 0.55 + 0.45 * pulse)
	sb.set_border_width_all(width)
	sb.set_corner_radius_all(8)
	sb.shadow_color = Color(PICK_GLOW_COLOR, 0.25 + 0.35 * pulse)
	sb.shadow_size = int(4.0 + 8.0 * pulse)
	return sb

func _pick_glow_target(t) -> Control:
	var T = game.CardPopoutType
	match t:
		T.CardPopoutType_DiscardPlayer: return game.get_node_or_null("AllCards/PlayerDiscardButton")
		T.CardPopoutType_DiscardOpponent: return game.get_node_or_null("AllCards/OpponentDiscardButton")
		T.CardPopoutType_GaugePlayer: return panels.get("gauge_btn_p")
		T.CardPopoutType_GaugeOpponent: return panels.get("gauge_btn_o")
		T.CardPopoutType_RevealedOpponent: return panels.get("deck_btn_o")
		T.CardPopoutType_ReferencePlayer: return panels.get("deck_btn_p")
		T.CardPopoutType_ReferenceOpponent: return panels.get("deck_btn_o")
		T.CardPopoutType_BoostPlayer:
			# (picking one of your transforms: the transform box glows, not the boost box)
			if _transform_pick() and _transform_boxes[0] != null and is_instance_valid(_transform_boxes[0]) \
					and _transform_boxes[0].visible:
				return _transform_boxes[0]
			return game.get_node_or_null("PlayerBoostZone/OuterMargin/Focus")
		T.CardPopoutType_BoostOpponent: return game.get_node_or_null("OpponentBoostZone/OuterMargin/Focus")
		T.CardPopoutType_SealedPlayer: return panels.get("sealed_btn")
		T.CardPopoutType_SealedOpponent: return panels.get("osealed_btn")
	return null

# Choosing boosts from more than one zone: the popout types whose icon should glow (each zone
# that has cards), plus -1 when the hand is one of the zones.
func _multi_zone_boost_glows() -> Dictionary:
	var out := {}
	var g = game
	if g.observer_mode or g.ui_state != g.UIState.UIState_SelectCards \
			or g.ui_sub_state != g.UISubState.UISubState_SelectCards_PlayBoost:
		return out
	var zones : Array = g.select_boost_options.get("valid_zones", [])
	if zones.size() < 2:
		return out
	var T = g.CardPopoutType
	var pid := Enums.PlayerId.PlayerId_Player
	if "hand" in zones:
		out[-1] = true
	if "discard" in zones and int(g.game_wrapper.get_player_discards_size(pid)) > 0:
		out[int(T.CardPopoutType_DiscardPlayer)] = true
	if "gauge" in zones and int(g.game_wrapper.get_player_gauge_size(pid)) > 0:
		out[int(T.CardPopoutType_GaugePlayer)] = true
	return out

func _update_pick_glows() -> void:
	_pick_glow_t += get_process_delta_time()
	var pulse : float = 0.5 + 0.5 * sin(_pick_glow_t * 3.0)
	var T = game.CardPopoutType
	var waiting = null
	var info = game.popout_instruction_info
	if info and game.ui_state == game.UIState.UIState_SelectCards:
		var it : int = int(info.get("popout_type", -1))
		if it in [T.CardPopoutType_DiscardPlayer, T.CardPopoutType_DiscardOpponent,
				T.CardPopoutType_GaugePlayer, T.CardPopoutType_GaugeOpponent,
				T.CardPopoutType_ReferencePlayer, T.CardPopoutType_ReferenceOpponent,
				T.CardPopoutType_BoostPlayer, T.CardPopoutType_BoostOpponent,
				T.CardPopoutType_SealedPlayer, T.CardPopoutType_SealedOpponent]:
			waiting = it
	if waiting == null and _strike_zone_popout() >= 0:
		waiting = _strike_zone_popout()
	# Picking one of your transforms (Tournelouse...): the transform box and its window glow.
	if waiting == null and _transform_pick():
		waiting = int(T.CardPopoutType_BoostPlayer)
	if _reveal_pick_active:
		waiting = int(T.CardPopoutType_RevealedOpponent)
	# Boosting from several zones at once (Fight's "When you Exceed": hand, discard or Gauge):
	# every zone that has cards glows, the hand area too.
	var also_on := _multi_zone_boost_glows()
	# Icon glows.
	for t in [T.CardPopoutType_DiscardPlayer, T.CardPopoutType_DiscardOpponent,
			T.CardPopoutType_GaugePlayer, T.CardPopoutType_GaugeOpponent, T.CardPopoutType_RevealedOpponent,
			T.CardPopoutType_ReferencePlayer, T.CardPopoutType_ReferenceOpponent,
			T.CardPopoutType_BoostPlayer, T.CardPopoutType_BoostOpponent,
			T.CardPopoutType_SealedPlayer, T.CardPopoutType_SealedOpponent]:
		var glow : Panel = _pick_glows.get(t, null)
		var target := _pick_glow_target(t)
		var on : bool = ((waiting != null and int(waiting) == int(t)) or also_on.has(int(t))) \
				and target != null and target.is_visible_in_tree()
		if not on:
			if glow != null:
				glow.visible = false
			continue
		if glow == null or not is_instance_valid(glow):
			glow = Panel.new()
			glow.mouse_filter = Control.MOUSE_FILTER_IGNORE
			glow.z_index = 8 # under a focused card (z 10)
			game.add_child(glow)
			_pick_glows[t] = glow
		var r : Rect2 = target.get_global_rect()
		glow.global_position = r.position - Vector2(2, 2)
		glow.size = r.size + Vector2(4, 4)
		glow.add_theme_stylebox_override("panel", _pick_glow_style(pulse, 3))
		glow.visible = true
	_update_hand_pick_glow(pulse, null if also_on.has(-1) else waiting)
	_update_deck_ws_glow(pulse)
	# Window border glow, while the waiting pick's window is the one showing.
	var popout = game.card_popout_parent.get_child(0) if game.card_popout_parent.get_child_count() > 0 else null
	var window_on : bool = popout != null and popout.has_meta("phone_fitted") and waiting != null \
			and int(game.popout_type_showing) == int(waiting) \
			and popout.rows.get_parent().get_node_or_null("RefList") != null
	if not window_on:
		if _pick_glow_window != null and is_instance_valid(_pick_glow_window):
			_pick_glow_window.visible = false
		return
	if _pick_glow_window == null or not is_instance_valid(_pick_glow_window) or _pick_glow_window.get_parent() != popout:
		_pick_glow_window = Panel.new()
		_pick_glow_window.name = "RefPickGlow"
		_pick_glow_window.mouse_filter = Control.MOUSE_FILTER_IGNORE
		popout.add_child(_pick_glow_window)
	var container : Control = popout.popout_container
	_pick_glow_window.position = container.position
	_pick_glow_window.size = container.size
	_pick_glow_window.add_theme_stylebox_override("panel", _pick_glow_style(pulse, 4))
	_pick_glow_window.visible = true


# A tap on a row while picking: selects another copy of that card when one can be selected,
# otherwise unselects the copies of it that are selected.
func _ref_row_pick(group : Array) -> void:
	var picked := false
	_selecting = true
	for c in group:
		if is_instance_valid(c) and not (c in game.selected_cards) and _can_toggle_selection(c):
			game.on_card_clicked(c)
			picked = true
			break
	if not picked:
		for c in group:
			if is_instance_valid(c) and c in game.selected_cards:
				game.on_card_clicked(c)
	_selecting = false
	_update_ref_list_selection()

# Rows with selected copies get a bright pink outline, like selected gauge boxes do, and their
# count shows how many of the copies are selected ("1/2").
func _update_ref_list_selection() -> void:
	_update_extra_selection()
	if game.card_popout_parent.get_child_count() == 0:
		return
	var popout = game.card_popout_parent.get_child(0)
	var grid = popout.find_child("RefGrid", true, false)
	if grid == null:
		return
	for slot in grid.get_children():
		var cell = slot.get_meta("ref_panel", slot)
		var n_sel := 0
		for c in cell.get_meta("ref_cards", []):
			if is_instance_valid(c) and c in game.selected_cards:
				n_sel += 1
		if n_sel == int(cell.get_meta("ref_selected", -1)):
			continue
		cell.set_meta("ref_selected", n_sel)
		cell.add_theme_stylebox_override("panel", _ref_cell_style(n_sel > 0, (cell.get_meta("known_color") if cell.has_meta("known_color") else null)))
		var cnt : Label = cell.get_meta("ref_count_label")
		var total : int = int(cell.get_meta("ref_count", 0))
		if n_sel > 0 and total > 1:
			cnt.text = "%d/%d" % [n_sel, total]
			cnt.add_theme_font_size_override("font_size", 17)
		else:
			cnt.text = str(total)
			cnt.add_theme_font_size_override("font_size", 24)

# Keeps an open list window in step with the game: when a pick from it starts or ends, the
# list is rebuilt (one row per card while picking), and selection outlines follow the game.
func _reconcile_ref_list_popout() -> void:
	if game.card_popout_parent.get_child_count() == 0:
		return
	var popout = game.card_popout_parent.get_child(0)
	if not popout.has_meta("phone_fitted"):
		return
	var list = popout.rows.get_parent().get_node_or_null("RefList")
	if list == null:
		# The top-of-deck pick opens its window a moment before the game enters the pick
		# state: once it has, redo the window as the revealed cards list.
		if _ref_list_kind(game.popout_type_showing) == "topdeck":
			fit_popout(popout)
		return
	var kind := _ref_list_kind(game.popout_type_showing)
	if kind != "" and kind != str(list.get_meta("ref_kind", "")):
		fit_popout(popout)
		return
	if popout.instruction_box.visible:
		popout.instruction_box.visible = false
	_update_ref_list_selection()
	_update_topdeck_selection(list)
	if Time.get_ticks_msec() >= _odds_next_ms:
		_odds_next_ms = Time.get_ticks_msec() + 500
		_update_odds_row(list.get_node_or_null("RefOdds"))

func fit_popout(popout : Control) -> void:
	# A newly opened window is laid out a frame later (below); keep it invisible until then,
	# or it flashes at its default size / position first. (Refreshes of an open window keep
	# showing it, so they don't blink.)
	var first_fit := not popout.has_meta("phone_fitted")
	if first_fit:
		popout.modulate.a = 0.0
	_build_reference_list(popout)
	popout.custom_minimum_size = Vector2.ZERO
	popout.z_index = 30
	# The window fills the hand area; tapping outside no longer closes it (that would
	# fight with the toggle behaviour of the buttons that open it). CLOSE WINDOW or
	# tapping the same opener button closes it.
	popout.set_close_on_outside_click(false)
	# Display-only reference cards (character / extra cards) are not wired to the
	# game; let them open the focus preview too.
	for row in popout.rows.get_children():
		for spot in row.get_children():
			if spot.get_child_count() == 0:
				continue
			var ref_card = spot.get_child(0)
			if ref_card is CardBase and ref_card.card_id in [CardBase.CharacterCardReferenceId, CardBase.BuddyCardReferenceId]:
				if not ref_card.clicked_card.is_connected(_on_reference_card_clicked):
					ref_card.clicked_card.connect(_on_reference_card_clicked)
	var container : Control = popout.popout_container
	container.custom_minimum_size = Vector2.ZERO
	container.reset_size()
	var margin = container.get_node_or_null("PopoutVBox/Margin")
	if margin != null:
		margin.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	await get_tree().process_frame
	if not is_instance_valid(popout):
		return
	var cs := container.get_combined_minimum_size()
	var area := Rect2(4.0, hand_y + 2.0, W - 8.0, hand_h - 4.0)
	var s := minf(1.0, minf(area.size.x / maxf(cs.x, 1.0), area.size.y / maxf(cs.y, 1.0)))
	popout.scale = Vector2(s, s)
	popout.position = area.position
	container.custom_minimum_size = area.size / s
	container.size = area.size / s
	_finish_reference_popout(popout, container)
	popout.set_meta("phone_fitted", true)
	var old_t = popout.get_meta("phone_window_tween", null)
	if old_t is Tween and old_t.is_valid():
		old_t.kill()
	if first_fit and ANIMATE_WINDOWS:
		# Opens smoothly: grows from a little smaller (from its center) while fading in.
		var t := popout.create_tween().set_parallel(true)
		popout.set_meta("phone_window_tween", t)
		t.tween_method(func(k : float):
			popout.scale = Vector2(s * k, s * k)
			popout.position = area.position + area.size * (1.0 - k) / 2.0,
			WINDOW_FROM, 1.0, WINDOW_IN).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
		t.tween_property(popout, "modulate:a", 1.0, WINDOW_IN * 0.7)
	else:
		popout.scale = Vector2(s, s)
		popout.position = area.position
		popout.modulate.a = 1.0

# List windows open and close with a quick grow / shrink and fade.
const ANIMATE_WINDOWS := true
const WINDOW_FROM := 0.88
const WINDOW_IN := 0.2
const WINDOW_OUT := 0.16
var _closing_windows : Node2D = null

# Game.close_popout: a fitted list window leaves smoothly. It is taken out of the popout parent at
# once (so the game sees it closed), into a holder drawn at the same place, and freed once faded.
func close_window_animated(popout) -> bool:
	if not ANIMATE_WINDOWS or not (popout is Control) or not popout.has_meta("phone_fitted") \
			or not is_instance_valid(popout) or popout.is_queued_for_deletion():
		return false
	var parent = game.card_popout_parent
	if _closing_windows == null or not is_instance_valid(_closing_windows):
		_closing_windows = Node2D.new()
		_closing_windows.name = "PhoneClosingWindows"
		parent.get_parent().add_child(_closing_windows)
		parent.get_parent().move_child(_closing_windows, parent.get_index() + 1)
	_closing_windows.transform = parent.transform
	_closing_windows.z_index = parent.z_index
	_closing_windows.z_as_relative = parent.z_as_relative
	var old_t = popout.get_meta("phone_window_tween", null)
	if old_t is Tween and old_t.is_valid():
		old_t.kill()
	popout.reparent(_closing_windows, false)
	# No more taps on it.
	for n in popout.find_children("*", "Control", true, false):
		n.mouse_filter = Control.MOUSE_FILTER_IGNORE
	popout.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var s0 : Vector2 = popout.scale
	var p0 : Vector2 = popout.position
	var full : Vector2 = popout.popout_container.size * s0
	var t : Tween = popout.create_tween().set_parallel(true)
	t.tween_method(func(k : float):
		popout.scale = s0 * k
		popout.position = p0 + full * (1.0 - k) / 2.0,
		1.0, WINDOW_FROM, WINDOW_OUT).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	t.tween_property(popout, "modulate:a", 0.0, WINDOW_OUT).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	t.chain().tween_callback(popout.queue_free)
	return true

# Backdrops for the list windows, as theme sets (one can be picked with `window_theme`; a
# settings choice can switch it later). Kept artwork for future sets:
#   res://scenes/game/sky_bg.gd — the daytime sky first used for the revealed cards.
#   res://scenes/game/racetrack_bg.gd — the top-down racetrack first used for the gauge.
const WINDOW_THEMES := {
	"default": {
		"deck": "res://scenes/game/space_bg.gd",      # deck reference: outer space
		"gauge": "res://scenes/game/flower_of_life_bg.gd", # glowing Flower of Life, mandala stars
		"discard": "res://scenes/game/sea_bg.gd",     # under the sea
		"revealed": "res://scenes/game/sunset_bg.gd", # late sunset with a passing plane
		"boost": "res://scenes/game/boost_fire.gd",   # glowing embers
		"extra": "res://scenes/game/neon_bg.gd",      # cyberpunk neon sign
		"sealed": "res://scenes/game/graveyard_bg.gd", # graveyard at night
		"token": "res://scenes/game/parchment_bg.gd", # old parchment
		"transform": "res://scenes/game/obsidian_bg.gd", # glassy obsidian, Season 2 frame
	},
}
var window_theme : String = "default"

# Deck / gauge / discard list windows: outer-space backdrop, and any tap outside the gauge
# icons closes it.
func _finish_reference_popout(popout : Control, container : Control) -> void:
	if popout.rows.get_parent().get_node_or_null("RefList") == null:
		return
	container.add_theme_stylebox_override("panel", StyleBoxEmpty.new())
	var bg : Control = popout.get_node_or_null("RefBg")
	if bg == null:
		# Each kind of window has its own backdrop: discards under the sea, revealed cards in
		# the sky, boosts on glowing embers, everything else in outer space.
		var T = game.CardPopoutType
		var t = game.popout_type_showing
		var theme : Dictionary = WINDOW_THEMES.get(window_theme, WINDOW_THEMES["default"])
		var script_path : String = theme["deck"]
		if t in [T.CardPopoutType_DiscardPlayer, T.CardPopoutType_DiscardOpponent]:
			script_path = theme["discard"]
		elif t in [T.CardPopoutType_GaugePlayer, T.CardPopoutType_GaugeOpponent]:
			script_path = theme.get("gauge", theme["deck"])
		elif t == T.CardPopoutType_RevealedOpponent or _ref_list_kind(t) == "topdeck":
			script_path = theme["revealed"]
		elif popout.has_meta("token_window"):
			script_path = theme.get("token", "res://scenes/game/parchment_bg.gd")
		elif popout.has_meta("transform_window"):
			script_path = theme.get("transform", "res://scenes/game/obsidian_bg.gd")
		elif t in [T.CardPopoutType_BoostPlayer, T.CardPopoutType_BoostOpponent]:
			script_path = theme["boost"]
		elif t in [T.CardPopoutType_BuddyPlayer, T.CardPopoutType_BuddyOpponent]:
			script_path = theme["extra"]
		elif t in [T.CardPopoutType_SealedPlayer, T.CardPopoutType_SealedOpponent]:
			script_path = theme["sealed"]
		bg = load(script_path).new()
		bg.name = "RefBg"
		popout.add_child(bg)
		popout.move_child(bg, 0)
		if bg.has_method("set_level"):
			bg.set_level(1) # glowing embers
		if "glow_labels" in bg:
			var rt = popout.find_child("RefTitle", true, false)
			if rt != null:
				bg.glow_labels = [rt]
	bg.position = Vector2.ZERO
	bg.size = container.size
	if popout.get_node_or_null("RefCloser") == null:
		var closer := _invisible_button()
		closer.name = "RefCloser"
		closer.pressed.connect(func(): popout.close_window.emit())
		popout.add_child(closer)
		popout.move_child(closer, 1)
	# Covers the whole screen (in the window's own scaled / offset coordinates). It must not be
	# a top-level node: those are picked before everything else and would swallow icon taps.
	var closer_node : Control = popout.get_node("RefCloser")
	var sc : float = maxf(popout.scale.x, 0.01)
	closer_node.position = -popout.position / sc
	closer_node.size = Vector2(W, H) / sc
	for n in container.find_children("*", "Control", true, false):
		if n is BaseButton or n.has_meta("keep_mouse"):
			continue
		n.mouse_filter = Control.MOUSE_FILTER_IGNORE
	container.mouse_filter = Control.MOUSE_FILTER_IGNORE

# --- Focus preview for cards shown inside a popup window -----------------------
# Tapping a card in a popup shows it large (like focusing a hand card). When the
# game is waiting for a card selection a Select / Deselect button is offered.
var popout_preview_root : Node2D = null
var popout_preview_id : int = -1
var popout_preview_select : Button = null

func show_popout_preview(card_id : int, src_override = null) -> bool:
	# Character / extra-card reference cards only exist inside the popup (they are
	# not on the board), so the popup's own card is the source for those.
	var src = src_override if src_override != null else game.find_card_on_board(card_id)
	if src == null:
		return false
	close_popout_preview()
	popout_preview_id = card_id
	popout_preview_root = Node2D.new()
	popout_preview_root.z_index = 40
	game.add_child(popout_preview_root)

	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.6)
	dim.mouse_filter = Control.MOUSE_FILTER_IGNORE
	dim.position = Vector2.ZERO
	dim.size = Vector2(W, H)
	popout_preview_root.add_child(dim)
	var close_btn := _flat_button(popout_preview_root, close_popout_preview)
	close_btn.position = Vector2.ZERO
	close_btn.size = Vector2(W, H)
	if GlobalSettings.phone_controls_active():
		# Phone controls: tap selects (when possible, otherwise closes); long press closes.
		close_btn.pressed.disconnect(close_popout_preview)
		close_btn.pressed.connect(_on_popout_preview_tap)
		close_btn.button_down.connect(_on_popout_preview_down)
		_popout_close_btn = close_btn

	var card : CardBase = load("res://scenes/card/card_base.tscn").instantiate()
	popout_preview_root.add_child(card)
	card.initialize_simple(card_id, src.card_url_loaded_image, src.card_url_loaded_cardback, src.card_attack_name, src.card_boost_name)
	if src.badge_text != "":
		card.set_badge(src.badge_text, src.badge_color, src.badge_s6, src.badge_s3, src.badge_s1, src.badge_s4, src.badge_s8, src.badge_s2)
	card.flip_card_to_front(src.card_front.visible)
	card.change_state(CardBase.CardState.CardState_InPopout)
	card.set_card_and_focus(CardBase.phone_focus_center, 0, CardBase.phone_focus_scale)
	card.focus_feature.get_node("Focus").mouse_filter = Control.MOUSE_FILTER_IGNORE
	card._set_preview_input_ignored(true)
	# It grows out of where it was tapped (a gauge box, a card in a window), like a hand card
	# does when it is focused.
	var grow_from : Vector2 = popout_preview_root.get_local_mouse_position()
	var grow_s := Vector2(hand_scale, hand_scale) * 0.6
	# (at the angle of the card it comes from, turning upright as it grows)
	var grow_rot := 0.0
	if src is CardBase and is_instance_valid(src) and src.card_features.visible:
		grow_rot = src.card_features.global_rotation_degrees
	card.set_card_and_focus(grow_from, grow_rot, grow_s)
	var grow := card.create_tween().set_parallel(true).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
	for f in [card.card_features, card.focus_feature]:
		grow.tween_property(f, "position", CardBase.phone_focus_center, 0.14)
		grow.tween_property(f, "scale", CardBase.phone_focus_scale, 0.14)
		grow.tween_property(f, "rotation_degrees", 0.0, 0.14)
	dim.modulate.a = 0.0
	dim.create_tween().tween_property(dim, "modulate:a", 1.0, 0.14)

	popout_preview_select = _text_button(popout_preview_root, "Select", _on_popout_select_pressed, 28)
	var pv_s : float = CardBase.phone_focus_scale.x
	var pv_c : Vector2 = CardBase.phone_focus_center
	var pv_h := CARD_H * pv_s
	popout_preview_select.position = Vector2(pv_c.x - 95.0, pv_c.y - pv_h / 2.0 + 0.595 * pv_h - 28.0)
	popout_preview_select.size = Vector2(190, 56)
	var can_select : bool = src_override == null and (not game.observer_mode) and (game.ui_state == game.UIState.UIState_SelectCards \
			or game.ui_state == game.UIState.UIState_PickTurnAction)
	_popout_can_select = can_select
	# Phone controls select with a tap instead, so the button is not shown.
	popout_preview_select.visible = can_select and not GlobalSettings.phone_controls_active()
	_refresh_popout_select()
	return true

func _on_reference_card_clicked(card) -> void:
	show_popout_preview(card.card_id, card)

var _preview_keep : bool = false # a preview opened straight from a gauge box (no popup behind it)
var _preview_from_gauge : bool = false # ... and it is one of your gauge cards

func close_popout_preview() -> void:
	_preview_keep = false
	_preview_from_gauge = false
	if popout_preview_root != null and is_instance_valid(popout_preview_root):
		popout_preview_root.queue_free()
	popout_preview_root = null
	popout_preview_select = null
	popout_preview_id = -1

func _refresh_popout_select() -> void:
	if popout_preview_select == null or not is_instance_valid(popout_preview_select):
		return
	var is_selected := false
	for c in game.selected_cards:
		if is_instance_valid(c) and c.card_id == popout_preview_id:
			is_selected = true
	popout_preview_select.text = "Deselect" if is_selected else "Select"

func _on_popout_select_pressed() -> void:
	var board_card = game.find_card_on_board(popout_preview_id)
	if board_card != null:
		game.on_card_clicked(board_card)
		_refresh_popout_select()
		_refresh_popout_select.call_deferred()

# Opens a popup via `opener`, or closes it if that same popup is already showing.
func _toggle_popout(popout_type : int, opener : Callable) -> void:
	if game.card_popout_parent.get_child_count() > 0 and int(game.popout_type_showing) == popout_type \
			and not game.card_popout_parent.get_child(0).has_meta("token_window") \
			and not game.card_popout_parent.get_child(0).has_meta("transform_window"):
		game.close_popout()
		return
	opener.call()

func _rewire_popout_buttons() -> void:
	var T = game.CardPopoutType
	for entry in [
			["AllCards/PlayerDiscardButton", "pressed", "_on_player_discard_button_pressed", T.CardPopoutType_DiscardPlayer],
			["AllCards/OpponentDiscardButton", "pressed", "_on_opponent_discard_button_pressed", T.CardPopoutType_DiscardOpponent],
			["PlayerBoostZone", "clicked_zone", "_on_player_boost_zone_clicked_zone", T.CardPopoutType_BoostPlayer],
			["OpponentBoostZone", "clicked_zone", "_on_opponent_boost_zone_clicked_zone", T.CardPopoutType_BoostOpponent],
			["ChoicePopoutShowButton", "pressed", "_on_choice_popout_show_button_pressed", T.CardPopoutType_ChoiceZone]]:
		var node = game.get_node_or_null(entry[0])
		if node == null:
			continue
		var original := Callable(game, entry[2])
		if node.is_connected(entry[1], original):
			node.disconnect(entry[1], original)
		var ptype : int = entry[3]
		node.connect(entry[1], func(): _toggle_popout(ptype, original))

func slideout_start() -> Vector2:
	return Vector2(W, stage_y + stage_full_h * 0.7)
