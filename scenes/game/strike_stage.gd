extends Node
# Phone layout: stages a strike so the character animations stay in clear view.
#
#  * Strike cards are set face down and kept out of sight (see Game._on_strike_started): instead
#    a "STRIKE" banner sweeps across the character sprites and goes, like the other action
#    banners (EX / WILD SWING tags over the side of whoever struck that way), and whoever started
#    the strike gets an INITIATED badge for the strike. Nothing else is shown while the response
#    is chosen (the stage stays clear to read boosts, gems, bonus text; the hand's pick glow shows
#    when the response is yours).
#  * When both are set (Game._on_strike_reveal -> play_reveal): the banner leaves, then a metal
#    plate in two halves slides in over the hand area from both sides (curtains closing), each
#    half carrying one strike card, and the cards flip face up.
#  * While the plate is closed and you have to pick or discard cards from your hand, the plate
#    opens sideways and a small metal tab with a picture of each strike card waits at each edge
#    (tap one to close the plate and look at the cards). Other choices (gauge, a space in the
#    arena, an effect option) leave it shut; its pockets still open it on a tap. Once opened for a
#    hand pick it stays open until the strike's next result (a life gem, a MISS) is about to show:
#    it closes just before (close_before_result).
#  * When the strike ends (Game._on_end_of_strike -> end_strike) the plate splits and slides
#    open, and the cards leave the screen with their halves (PhoneLayout._on_card_zone_flight),
#    revealing the hand again.

const CARD_W := 250.0
const CARD_H := 350.0
const PLATE_Z := 9
const CARDS_Z := 11
const SLIDE_TIME := 0.28
const SLIDE_IN := 0.3 # same speed as the plate opening (OPEN_TIME)
const OPEN_TIME := 0.3

var phone
var game
var plate : Control
var _left : Control
var _right : Control
var _active : bool = false
var _plate_ready : bool = false
var _up : bool = false
var _down_timer : float = 0.0
var _slide_tween : Tween
var _zone_home : Dictionary = {}
var _z_token : int = 0
var _break_until : float = 0.0
var _pending_open : bool = false
var _held : bool = false    # opened for a hand pick: stays open after it (see close_before_result)
var _manual : bool = false  # opened by a tap on a pocket
var _effect_open : bool = false # opened for a card you draw / discard mid-strike (see before_event)
var _pick_was : bool = false

func setup(p, g) -> void:
	phone = p
	game = g

func _now() -> float:
	return Time.get_ticks_msec() / 1000.0 * phone.ANIM_PACE # (animation-paced, see PhoneLayout)

func _pt(t : float) -> float:
	return t / phone.ANIM_PACE

# Seconds until the plate is gone and the hand is clear again (0 if nothing is pending).
# Ends the staging if it is still up.
func plate_wait() -> float:
	if _active:
		end_strike()
	return maxf(0.0, _break_until - _now())

# How far a plate half slides (from shut to just off the screen). The strike cards ride the same
# distance in the same time, so they move with their halves.
func _half_travel() -> float:
	return phone.W / 2.0 + 20.0

func _striking() -> Node2D:
	return game.get_node("AllCards/Striking")

func _is_player_card(card) -> bool:
	return game.game_wrapper.does_card_belong_to_player(Enums.PlayerId.PlayerId_Player, card.card_id)

# Called when both strike cards are set. Returns how long the event should take (seconds).
func play_reveal() -> float:
	hide_faceup_eye() # (the cards are about to be shown anyway)
	var cards : Array = _striking().get_children()
	if phone.catching_up():
		# A reconnect replaying the match at full speed: the staging (banner, plate, flips) runs on
		# real-time tweens that would fire long after the replay has moved on (a plate closing over
		# a strike that has already ended), so the cards are just turned face up.
		for c in cards:
			if not c.is_front_showing():
				game.make_card_revealed(c)
		return 0.0
	if _pending_open:
		_do_open() # a new strike while the last plate is still waiting to open
	if _active:
		# Already staged (an extra attack...): just turn up whatever is still face down.
		for c in cards:
			if not c.is_front_showing():
				game.make_card_revealed(c)
		return 1.0
	if cards.is_empty():
		return 0.5
	_active = true
	_plate_ready = false
	_peak_cards = 0
	_up = false
	_held = false
	_manual = false
	_effect_open = false
	_peek = false
	_pick_was = false
	_z_token += 1
	_striking().z_index = CARDS_Z
	_set_discard_z(CARDS_Z)
	# The (hidden) cards wait off screen at the sides, ready to ride in on the plate.
	for c in cards:
		park_card(c)
	_cards_leave()
	var t := create_tween()
	var pre := 0.0
	if _stars_ready():
		# Strike stars: both stars are in (or on their way to) their spots. Once both are there
		# (and a moment after), they meet, swirl and shoot off; then the plate closes.
		if _banner != null and is_instance_valid(_banner):
			_dismiss_banner()
		var wait := maxf(0.0, maxf(float(_arrive_at[0]), float(_arrive_at[1])) + STAR_HOLD - _now())
		t.tween_interval(wait)
		t.tween_callback(_stars_finale)
		t.tween_interval(STAR_MEET + STAR_SWIRL + STAR_EXIT + STAR_GAP)
		pre = wait + STAR_MEET + STAR_SWIRL + STAR_EXIT + STAR_GAP
	elif _banner != null and is_instance_valid(_banner):
		# (the STRIKE banner still passing: the plate closes once it has gone)
		t.tween_callback(_dismiss_banner)
		t.tween_interval(BANNER_OUT + 0.05)
		pre = BANNER_OUT + 0.05
	elif not _strike_announced:
		_clear_stars()
		t.tween_callback(func(): _show_action_banner_now("STRIKE", -1, false))
		t.tween_interval(BANNER_TOTAL + 0.05) # the plate closes once the banner has gone
		pre = BANNER_TOTAL + 0.05
	t.tween_callback(_close_plate)
	t.tween_interval(SLIDE_IN + 0.15)
	t.tween_callback(_flip_cards)
	# (the revealed cards sit a moment before the strike goes on)
	return pre + SLIDE_IN + 0.15 + 0.4 + REVEAL_SIT

# The replay after a reconnect has caught up (PhoneLayout._after_catch_up) and a strike is still in
# progress: it is staged now, as it would be had it been played live. With cards from both players
# set, the plate closes over them (it opens by itself for a choice: _process); with only the first
# card set, it waits out of sight under the held STRIKE banner.
func restage_after_catch_up() -> void:
	var cards : Array = _striking().get_children()
	if cards.is_empty() or _active:
		return
	var mine := false
	var theirs := false
	for c in cards:
		if _is_player_card(c):
			mine = true
		else:
			theirs = true
	if mine and theirs:
		play_reveal()
	else:
		for c in cards:
			card_set(c, _is_player_card(c), false, false)

# How long the just-revealed strike cards sit before the strike's effects start.
const REVEAL_SIT := 0.35

var _peak_cards : int = 0
# Banners sit over the board, but under a focused card (a hand card is z 14, previews 40), so a
# card can be looked at while a banner is up.
const BANNER_Z := 12
const BANNER_RESPONSE_HOLD := 0.5
const BANNER_OUT := 0.22
# The banner: slides in (0.28s), holds, fades out (0.22s). Everything after it waits for
# BANNER_TOTAL, so changing the hold changes the whole timeline.
const BANNER_HOLD := 0.35
const BANNER_TOTAL := 0.28 + BANNER_HOLD + 0.22
const BANNER_IN := 0.28 # (the slide in: a boost's card starts its flight once the banner is up)

func _cards_leave() -> void:
	var w : float = phone.W
	for c in _striking().get_children():
		var p : Vector2 = c.card_features.position
		var x : float = -CARD_W * 1.3 if _is_player_card(c) else w + CARD_W * 1.3
		c.discard_to(Vector2(x, p.y), CardBase.CardState.CardState_InStrike)
		c.animation_length = 0.4

func _set_discard_z(z : int) -> void:
	for n in ["PlayerDiscards", "OpponentDiscards"]:
		var node = game.get_node_or_null("AllCards/" + n)
		if node != null:
			node.z_index = z

# ---- "STRIKE" banner ---------------------------------------------------------------

# The same banner for the opponent's other actions (PREPARE!, MOVE!...); returns its duration.
# `side`: the player the banner is about (0 you, 1 the opponent): its letters are in that player's
# color. -1: neither (the gold letters).
func show_action_banner(text : String, side : int = -1) -> float:
	if phone.catching_up():
		return 0.0 # (a reconnect replaying the match: no banners, no waiting)
	# (shown right away, even over another banner: banners don't wait their turn)
	_show_action_banner_now(text, side, true)
	return BANNER_TOTAL

# `quick`: the banner comes and goes in QUICK_BANNER_TOTAL (the STRIKE banner, with Strike stars on).
# `look` / `look_symbol`: the banner drawn like a badge ("critical", "ua", "infusion") with that
# symbol beside its text (style_banner). A banner for an Infused character takes the Infusion look.
func _show_action_banner_now(text : String, side : int, claim_mini : bool, quick : bool = false,
		look : String = "", look_symbol : String = "") -> void:
	phone.action_banner_up = true # (the opponent's queued cards may start)
	phone.current_action_banner = text
	if look == "" and side >= 0 and phone.side_infused(side):
		look = "infusion"
		look_symbol = "infusion"
	var m := _claim_mini() if claim_mini else null
	if m != null:
		# (the confirmation's symbol makes way for the banner's own, if it has one)
		_set_banner_symbol(m, look_symbol, true)
		_morph_to_banner(m, text, true, side, quick)
		_live_banners.append(m)
	else:
		_live_banners.append(_show_banner(text, side, quick, look_symbol != ""))
		_set_banner_symbol(_live_banners.back(), look_symbol, true)
	if look != "":
		style_banner(_live_banners.back(), look, look_symbol)

# Action banners on screen (shown, not yet gone: they free themselves once faded). Not the held
# STRIKE banner.
var _live_banners : Array = []

# True while an action banner is still up or fading (PhoneLayout holds a strike's next events
# until it has gone).
func action_banner_showing() -> bool:
	var keep : Array = []
	for b in _live_banners:
		if b != null and is_instance_valid(b) and not b.is_queued_for_deletion() and b != _banner:
			keep.append(b)
	_live_banners = keep
	return not keep.is_empty()


# Banner letters: [fill, outline]. A player's banner is lettered in that player's color (a light
# shade of it, with a deep shade of it for the outline); otherwise gold on dark red.
func _banner_colors(side : int) -> Array:
	if side < 0:
		return [Color(1.0, 0.86, 0.25), Color(0.55, 0.05, 0.02)]
	var c : Color = phone._side_color(side == 0)
	return [c.lightened(0.3), c.darkened(0.72)]

func _color_banner_label(lab : Label, side : int) -> void:
	if lab == null:
		return
	var cols := _banner_colors(side)
	lab.add_theme_color_override("font_color", cols[0])
	lab.add_theme_color_override("font_outline_color", cols[1])

# The STRIKE banner with Strike stars on (QUICK_*): now the same times as the other action
# banners (0.28 in, BANNER_HOLD, 0.22 out).
const QUICK_IN := 0.28
const QUICK_HOLD := BANNER_HOLD
const QUICK_OUT := 0.22
const QUICK_BANNER_TOTAL := QUICK_IN + QUICK_HOLD + QUICK_OUT

func _show_banner(text : String = "STRIKE", side : int = -1, quick : bool = false, with_symbol : bool = false) -> Control:
	var b := _make_banner(text, 1.0, side, with_symbol)
	var t := b.create_tween()
	t.tween_property(b, "position:x", 0.0, QUICK_IN if quick else 0.28).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	t.tween_interval(QUICK_HOLD if quick else BANNER_HOLD)
	t.tween_callback(func(): _leave_when_ready(b, quick))
	return b

# After its hold, a banner stays up while a card is still on its way to the screen center under
# it (a boost being played: PhoneLayout._fly_via_center), then fades out.
func _leave_when_ready(b : Control, quick : bool = false) -> void:
	var waited := 0.0
	while is_instance_valid(b) and waited < 10.0 and phone.center_cards_arriving():
		await get_tree().create_timer(_pt(0.05)).timeout
		waited += 0.05
	phone.action_banner_up = false
	if not is_instance_valid(b):
		return
	var t := b.create_tween()
	# (the two fades run together)
	var out := QUICK_OUT if quick else 0.22
	t.tween_property(b, "modulate:a", 0.0, out)
	t.parallel().tween_property(b, "scale:y", 0.1, out)
	t.tween_callback(b.queue_free)

# ---- The STRIKE banner held while the response is chosen ---------------------------------
var _banner : Control = null
var _banner_side : int = -1 # (whose STRIKE banner it is)
var _banner_tags : Dictionary = {} # "side|kind" -> tag node
var _strike_announced : bool = false # (this strike's STRIKE banner has been shown)

# A new card for a side mid-strike (an invalid attack replaced by a wild swing): face up at that
# side's place on the plate, sliding in from the screen edge like the plate's halves (or, with the
# plate open, waiting off screen with its half).
func _stage_new_card(card, is_player : bool) -> void:
	if card == null or not is_instance_valid(card) or phone.catching_up():
		return
	var key := "%d" % _z_token
	if str(card.get_meta("phone_staged_new", "")) == key:
		return # (already brought in: the wild swing's own event and its pay-cost event both come)
	card.set_meta("phone_staged_new", key)
	_unpark(card)
	if not card.is_front_showing():
		game.make_card_revealed(card)
	var w : float = phone.W
	var cy : float = phone.hand_y + phone.hand_h / 2.0
	var hx : float = w * (0.25 if is_player else 0.75)
	var off : float = hx - _half_travel() if is_player else hx + _half_travel()
	var hw : float = CARD_W * CardBase.phone_strike_scale.x / 2.0
	off = minf(off, -hw - 10.0) if is_player else maxf(off, w + hw + 10.0)
	card.set_card_and_focus(Vector2(off, cy), 0, CardBase.phone_strike_scale)
	card.discard_to(Vector2(off if _up else hx, cy), CardBase.CardState.CardState_InStrike)
	card.animation_length = SLIDE_IN
	if _up:
		card.set_meta("plate_home_x", hx) # (comes in with its half when the plate closes)
	# (no "known card" eye on it: it is face up for both players anyway)
	card.hand_icons_obj.visible = false
	var known_eye = card.card_features.get_node_or_null("PhoneKnownEye")
	if known_eye != null:
		known_eye.visible = false
	hide_faceup_eye()

# An extra attack played mid-strike (Legendary Taunt, Zsolt's extra attacks): face up beside that
# side's attack, the side's cards fanned as when the plate closes over two cards (the new one on
# top). With the plate open (the attack was just picked from the hand) it waits off screen with its
# half, and every card of that side comes back in to its new place when the plate closes.
func stage_extra_attack(card, is_player : bool) -> void:
	if card == null or not is_instance_valid(card) or phone.catching_up() or not _active:
		return
	_unpark(card)
	if not card.is_front_showing():
		game.make_card_revealed(card)
	var w : float = phone.W
	var cy : float = phone.hand_y + phone.hand_h / 2.0
	var cx : float = w * (0.25 if is_player else 0.75)
	var hw : float = CARD_W * CardBase.phone_strike_scale.x / 2.0
	var list : Array = []
	for c in _striking().get_children():
		if c == card or c.has_meta("ex_hidden") or _is_player_card(c) != is_player:
			continue
		list.append(c)
	list.append(card)
	for i in range(list.size()):
		var c = list[i]
		var x : float = cx + (i - (list.size() - 1) / 2.0) * 110.0
		if c == card:
			var off : float = x - _half_travel() if is_player else x + _half_travel()
			off = minf(off, -hw - 10.0) if is_player else maxf(off, w + hw + 10.0)
			c.set_card_and_focus(Vector2(off, cy), 0, CardBase.phone_strike_scale)
			c.discard_to(Vector2(off if _up else x, cy), CardBase.CardState.CardState_InStrike)
			c.animation_length = SLIDE_IN
		elif not _up:
			c.discard_to(Vector2(x, cy), CardBase.CardState.CardState_InStrike)
			c.animation_length = SLIDE_IN
		if _up:
			c.set_meta("plate_home_x", x) # (comes in to here with its half when the plate closes)

# A strike card has been set (Game._on_strike_started), before the reveal: the card stays out of
# sight. The first one brings the STRIKE banner (it comes and goes like any action banner; tagged
# EX / WILD SWING over the side of whoever struck that way while it is up) and the INITIATED
# badge.
func card_set(card, is_player : bool, is_ex : bool, is_wild : bool) -> void:
	if is_wild and not phone.catching_up():
		phone.show_wild_swing_badge(0 if is_player else 1)
	if _active:
		_stage_new_card(card, is_player) # (mid-strike: a replacement wild swing)
		return
	if phone.catching_up():
		return # (a reconnect replaying the match: strikes aren't staged, see restage_after_catch_up)
	park_card(card)
	if not _strike_announced:
		_strike_announced = true
		_finale_started = false # (a new strike: its own mini stars)
		_banner_tags = {}
		var side := 0 if is_player else 1
		# (in the color of whoever struck first; a STRIKE confirmed in the island grows into it)
		var look : Dictionary = phone.strike_banner_look(side)
		_show_action_banner_now(str(look.get("text", "STRIKE")), side, true, _stars_on(),
				str(look.get("kind", "")), str(look.get("symbol", "")))
		_banner = _live_banners.back() if not _live_banners.is_empty() else null
		_banner_side = side
		phone.show_initiated_badge(phone.strike_initiator_side(side))
	elif is_player and _banner_side != 0 and not phone.strike_banner_look(0).is_empty():
		# Your response, paid up for its extra (Critical, UA...): a banner of its own in that look.
		var rlook : Dictionary = phone.strike_banner_look(0)
		_show_action_banner_now(str(rlook.get("text", "STRIKE")), 0, true, _stars_on(),
				str(rlook["kind"]), str(rlook.get("symbol", "")))
	if _stars_on():
		_star_card_set(card, is_player, is_wild)
	if is_ex:
		_add_banner_tag(is_player, "EX")
	if is_wild:
		_add_banner_tag(is_player, "WILD SWING")
	_add_pending_tags()

# The opponent's strike card is face up (set face up, or turned up by an effect while the STRIKE
# banner is held): the banner names it, "STRIKE (Gun Flame)".
# ---- The opponent striking face up --------------------------------------------------------
# Their face-up strike card is out of sight until the reveal (its star hovers over their
# character): a green eye under the star shows it. A tap on the eye, or on their character,
# brings the card into focus. Gone at the reveal / the end of the strike.
const FACEUP_EYE_SIZE := 64.0
const FACEUP_EYE_GAP := 30.0 # (below the star's spot)
const FACEUP_NAME_W := 300.0 # (the attack's name under the eye)
const FACEUP_NAME_H := 34.0
var _faceup_eye : Control = null # (the eye and the attack name under it)
var _faceup_card = null

func show_faceup_eye(card) -> void:
	if card == null or not is_instance_valid(card) or phone.catching_up():
		return
	# (not for a card brought in mid-strike, e.g. the wild swing replacing an invalid attack: it
	# goes straight onto the plate face up)
	if _active:
		return
	_faceup_card = card
	if _faceup_eye == null or not is_instance_valid(_faceup_eye):
		# The eye, with the attack's name under it; a tap on either shows the card.
		_faceup_eye = Control.new()
		_faceup_eye.name = "FaceUpStrikeEye"
		_faceup_eye.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_faceup_eye.z_as_relative = false
		_faceup_eye.z_index = phone.CENTER_STOP_Z - 1 # (with the stars)
		_faceup_eye.size = Vector2(FACEUP_NAME_W, FACEUP_EYE_SIZE + FACEUP_NAME_H)
		var eye := TextureButton.new()
		eye.texture_normal = load("res://assets/icons/greeneye.png")
		eye.ignore_texture_size = true
		eye.stretch_mode = TextureButton.STRETCH_KEEP_ASPECT_CENTERED
		eye.size = Vector2(FACEUP_EYE_SIZE, FACEUP_EYE_SIZE)
		eye.position = Vector2((FACEUP_NAME_W - FACEUP_EYE_SIZE) / 2.0, 0.0)
		eye.focus_mode = Control.FOCUS_NONE
		eye.pressed.connect(focus_faceup_card)
		_faceup_eye.add_child(eye)
		var name_btn := Button.new()
		name_btn.name = "AttackName"
		name_btn.flat = true
		name_btn.focus_mode = Control.FOCUS_NONE
		name_btn.clip_text = true
		name_btn.size = Vector2(FACEUP_NAME_W, FACEUP_NAME_H)
		name_btn.position = Vector2(0.0, FACEUP_EYE_SIZE)
		name_btn.add_theme_font_size_override("font_size", 22)
		name_btn.add_theme_color_override("font_color", Color(0.55, 1.0, 0.55))
		name_btn.add_theme_color_override("font_hover_color", Color(0.55, 1.0, 0.55))
		name_btn.add_theme_color_override("font_pressed_color", Color(0.8, 1.0, 0.8))
		name_btn.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.95))
		name_btn.add_theme_constant_override("outline_size", 6)
		var empty := StyleBoxEmpty.new()
		for st in ["normal", "hover", "pressed", "focus", "disabled"]:
			name_btn.add_theme_stylebox_override(st, empty)
		name_btn.pressed.connect(focus_faceup_card)
		_faceup_eye.add_child(name_btn)
		game.add_child(_faceup_eye)
		_faceup_eye.modulate.a = 0.0
		var t := _faceup_eye.create_tween()
		t.tween_property(_faceup_eye, "modulate:a", 1.0, 0.25)
	var nb := _faceup_eye.get_node_or_null("AttackName") as Button
	if nb != null:
		nb.text = str(card.card_attack_name).strip_edges() if card.card_attack_name != null else ""
	var spot := _star_spot(1)
	_faceup_eye.position = Vector2(spot.x - FACEUP_NAME_W / 2.0, spot.y + FACEUP_EYE_GAP)

func hide_faceup_eye() -> void:
	_faceup_card = null
	if _faceup_eye != null and is_instance_valid(_faceup_eye):
		var eye := _faceup_eye
		_faceup_eye = null
		for b in eye.get_children():
			if b is BaseButton:
				b.disabled = true
		var t := eye.create_tween()
		t.tween_property(eye, "modulate:a", 0.0, 0.2)
		t.tween_callback(eye.queue_free)

func faceup_eye_up() -> bool:
	return _faceup_card != null and is_instance_valid(_faceup_card) and _faceup_eye != null and is_instance_valid(_faceup_eye)

func focus_faceup_card() -> void:
	if faceup_eye_up() and phone.show_popout_preview(int(_faceup_card.card_id)):
		phone._preview_keep = true # (no window behind it: just a look, a tap closes it)

func name_opponent_strike(card) -> void:
	if card == null or not is_instance_valid(card) or _banner == null or not is_instance_valid(_banner):
		return
	var nm := str(card.card_attack_name).strip_edges() if card.card_attack_name != null else ""
	if nm == "":
		return
	var lab := _banner.get_child(1) as Label
	if lab == null:
		return
	var text := "STRIKE (%s)" % nm
	if lab.text == text:
		return
	lab.text = text
	# (shrunk to fit across the screen)
	var f : Font = lab.get_theme_font("font")
	var fs : int = lab.get_theme_font_size("font_size")
	var w : float = phone.W - 40.0
	while fs > 30 and f.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x > w:
		fs -= 4
	lab.add_theme_font_size_override("font_size", fs)
	lab.add_theme_constant_override("outline_size", int(fs * 0.12))

# Keeps a strike card out of sight until the plate brings it in.
func park_card(card) -> void:
	if card.has_meta("phone_parked"):
		return
	card.set_meta("phone_parked", true)
	card.card_features.visible = false
	card.focus_feature.get_node("Focus").mouse_filter = Control.MOUSE_FILTER_IGNORE

func _unpark(card) -> void:
	if not card.has_meta("phone_parked"):
		return
	card.remove_meta("phone_parked")
	if card.has_meta("ex_hidden"):
		return # (the EX copy stays hidden behind the visible card)
	card.card_features.visible = true
	card.focus_feature.get_node("Focus").mouse_filter = Control.MOUSE_FILTER_STOP

const BOTTOM_TAGS := ["CRITICAL", "INFUSED"]

# The strike is Critical / the player is Infused (PhoneLayout, from the game's events): a tag on
# the bottom edge of the held STRIKE banner, over that player's side (while the banner is up).
# (Infused just before striking, e.g. an infusion paid for the Strike action: the banner isn't up
# yet, so the tag waits for it.)
func add_status_tag(is_player : bool, kind : String) -> void:
	if phone.catching_up():
		return
	if _banner == null or not is_instance_valid(_banner):
		_pending_tags["%s|%s" % [is_player, kind]] = Time.get_ticks_msec()
		return
	_add_banner_tag(is_player, kind)

var _pending_tags : Dictionary = {} # "is_player|kind" -> when (msec)
const PENDING_TAG_MS := 6000

func _add_pending_tags() -> void:
	var now := Time.get_ticks_msec()
	for key in _pending_tags.keys():
		if now - int(_pending_tags[key]) < PENDING_TAG_MS:
			var parts : PackedStringArray = str(key).split("|")
			_add_banner_tag(parts[0] == "true", parts[1])
	_pending_tags = {}

func _add_banner_tag(is_player : bool, kind : String) -> void:
	var key := "%s|%s" % [is_player, kind]
	if _banner == null or not is_instance_valid(_banner) or _banner_tags.has(key):
		return
	var w : float = phone.W
	if kind in ["CRITICAL", "INFUSED"] and (0 if is_player else 1) == _banner_side:
		# The striker's own: the banner takes that extra's look, its symbol set beside the text.
		# (the other side's still gets a tag, below)
		style_banner(_banner, "critical" if kind == "CRITICAL" else "infusion", "critical" if kind == "CRITICAL" else "infusion")
		_banner_tags[key] = _banner
		return
	if kind == "CRITICAL":
		# Just the red Critical symbol, no words: much narrower than a word tag.
		var sym : Control = load("res://scenes/game/critical_symbol.gd").new()
		sym.glow = true
		sym.size = Vector2(CRIT_TAG_SIZE, CRIT_TAG_SIZE)
		_banner.add_child(sym)
		_place_banner_tag(sym, is_player, true, w)
		_banner_tags[key] = sym
		return
	var tag := PanelContainer.new()
	tag.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var sb := StyleBoxFlat.new()
	var wild := kind == "WILD SWING"
	var crit := kind == "CRITICAL"
	# CRITICAL and INFUSED sit on the banner's bottom edge (EX / WILD SWING on its top edge).
	var bottom := kind in BOTTOM_TAGS
	sb.bg_color = Color(0.42, 0.12, 0.62) if wild else Color(0.85, 0.55, 0.05)
	if kind == "INFUSED":
		sb.bg_color = Color(0.05, 0.55, 0.5)
	if crit:
		sb.bg_color = Color(0, 0, 0, 0) # (the fire panel below is its face, rim included)
		sb.draw_center = false
		sb.border_color = Color(0, 0, 0, 0)
	else:
		sb.border_color = Color(1, 1, 1)
	sb.set_border_width_all(4)
	sb.set_corner_radius_all(14)
	sb.content_margin_left = 16
	sb.content_margin_right = 16
	sb.content_margin_top = 2
	sb.content_margin_bottom = 2
	sb.shadow_color = Color(0, 0, 0, 0.5)
	sb.shadow_size = 6
	tag.add_theme_stylebox_override("panel", sb)
	if crit:
		var fire = load("res://scenes/game/critical_fire_panel.gd").new()
		tag.add_child(fire)
		sb.content_margin_left = 14
		sb.content_margin_right = 14
		sb.content_margin_top = 4
		sb.content_margin_bottom = 4
	var lab := Label.new()
	lab.text = kind
	lab.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var fv := FontVariation.new()
	fv.base_font = lab.get_theme_default_font()
	fv.variation_embolden = 1.0
	lab.add_theme_font_override("font", fv)
	# (CRITICAL: a little smaller, so it sits snugly inside the fire panel's rim)
	lab.add_theme_font_size_override("font_size", 28 if crit else 34)
	lab.add_theme_color_override("font_color", Color(1, 1, 1))
	lab.add_theme_color_override("font_outline_color", Color(0.3, 0.02, 0.0) if crit else Color(0, 0, 0))
	lab.add_theme_constant_override("outline_size", 8)
	tag.add_child(lab)
	_banner.add_child(tag)
	tag.reset_size()
	_place_banner_tag(tag, is_player, bottom, w)
	_banner_tags[key] = tag

const CRIT_TAG_SIZE := 60.0

# Over that character's side, straddling the banner's top edge (clear of the big letters);
# CRITICAL / INFUSED straddle its bottom edge. Pops in.
func _place_banner_tag(tag : Control, is_player : bool, bottom : bool, w : float) -> void:
	var cx : float = w * (0.25 if is_player else 0.75)
	if bottom:
		tag.position = Vector2(cx - tag.size.x / 2.0, _banner.size.y - tag.size.y * 0.45)
	else:
		tag.position = Vector2(cx - tag.size.x / 2.0, -tag.size.y * 0.55)
	tag.pivot_offset = tag.size / 2.0
	tag.scale = Vector2(0.2, 0.2)
	tag.create_tween().tween_property(tag, "scale", Vector2.ONE, 0.3).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)

func _dismiss_banner() -> void:
	if _banner == null or not is_instance_valid(_banner):
		_banner = null
		return
	var b := _banner
	_banner = null
	_banner_tags = {}
	phone.action_banner_up = false # (its own leaving won't come now)
	var t := b.create_tween()
	t.tween_property(b, "modulate:a", 0.0, BANNER_OUT)
	t.parallel().tween_property(b, "scale:y", 0.1, BANNER_OUT)
	t.tween_callback(b.queue_free)

# ---- Small banner while an action waits for its confirmation in the island ---------------
var _mini : Control = null
var _mini_text : String = ""
var _mini_side : int = -1

# `side`: the player the action is about (its letters in their color), as for show_action_banner.
func set_mini_banner(text : String, side : int = -1, symbol : String = "", lit : bool = false) -> void:
	if text != "" and phone.catching_up():
		text = "" # (a reconnect replaying the match: no mini banners either; one already up goes)
	if text != "" and _mini != null and is_instance_valid(_mini) and text == _mini_text and side == _mini_side:
		_set_banner_symbol(_mini, symbol, lit) # (the same banner: its symbol lights up or greys)
		return
	if text == _mini_text and (text == "" or side == _mini_side):
		return
	if text != "" and _mini_text != "" and _mini != null and is_instance_valid(_mini):
		# Same banner, new text (e.g. CHANGE CARDS 1 -> 2): update it with a little pop.
		_mini_text = text
		_mini_side = side
		var lab := _mini.get_child(1) as Label
		if lab != null:
			lab.text = text
			_color_banner_label(lab, side)
			# (a longer text, e.g. STRIKE -> STRIKE (WILD SWING): shrunk to fit the box again)
			_fit_banner_font(lab, text, 0.5, _mini.size.x, symbol != "" or _mini.get_node_or_null("BannerSymbol") != null)
		_set_banner_symbol(_mini, symbol, lit)
		_mini.scale = Vector2(1.08, 1.08)
		_mini.create_tween().tween_property(_mini, "scale", Vector2.ONE, 0.15)
		return
	var was_text := _mini_text
	_mini_text = text
	_mini_side = side
	if _mini != null and is_instance_valid(_mini):
		var old := _mini
		_mini = null
		if text == "" and (was_text.begins_with("PAY ") or was_text.begins_with("VALIDATE")):
			# Paid (an Ultra's gauge): stays until the spent gauge has gone through the center.
			_hold_mini_for_cards(old)
		elif text == "":
			# Confirmed or declined? If the action's banner follows right away (confirmed), this
			# one grows into it; otherwise (declined) it fades after a short moment.
			_leaving_mini = old
			var token := old.get_instance_id()
			var grace := MINI_GRACE
			if Time.get_ticks_msec() < _mini_hold_until:
				grace = maxf(grace, (_mini_hold_until - Time.get_ticks_msec()) / 1000.0)
			_mini_hold_until = 0
			get_tree().create_timer(_pt(grace)).timeout.connect(func():
				if _leaving_mini != null and is_instance_valid(_leaving_mini) and _leaving_mini.get_instance_id() == token:
					_leaving_mini = null
					_fade_mini(old))
		else:
			_fade_mini(old)
	if text == "":
		return
	_mini = _make_banner(text, 0.5, side, symbol != "")
	_set_banner_symbol(_mini, symbol, lit)
	# (over a held STRIKE banner, e.g. the opponent's Reading forcing your response)
	_mini.z_index = BANNER_Z + 1
	_mini.position.x = (phone.W - _mini.size.x) / 2.0
	_mini.modulate.a = 0.0
	_mini.scale = Vector2(0.7, 0.7)
	var t2 := _mini.create_tween().set_parallel(true)
	t2.tween_property(_mini, "modulate:a", 1.0, 0.18)
	t2.tween_property(_mini, "scale", Vector2.ONE, 0.25).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)

const MINI_GRACE := 0.6
var _mini_hold_until : int = 0

# A confirmed strike: its STRIKE banner comes only once the card is set, which can take a while
# (the card's star, the game's answer...): the mini banner waits for it up to `sec` (instead of
# fading and a second banner sliding in after it).
func hold_mini_for_action(sec : float) -> void:
	_mini_hold_until = Time.get_ticks_msec() + int(sec * 1000.0)

# A payment banner (PAY 2/2 GAUGE) after it is confirmed: up while the paid cards are on their way
# (they start a moment later), then it fades. (Declined: they never come, and it fades.)
func _hold_mini_for_cards(m : Control) -> void:
	phone.expect_center_cards(1.2)
	phone.payment_banner_up = true # (the cards needn't wait for an action banner)
	await get_tree().create_timer(_pt(0.1)).timeout
	var waited := 0.0
	while is_instance_valid(m) and waited < 8.0 and phone.center_cards_arriving():
		await get_tree().create_timer(_pt(0.05)).timeout
		waited += 0.05
	phone.payment_banner_up = false
	_fade_mini(m)

# True while the STRIKE banner is held for the strike's response (or the strike is staged).
func strike_banner_held() -> bool:
	return _active or (_banner != null and is_instance_valid(_banner))
var _leaving_mini : Control = null

func _fade_mini(m : Control) -> void:
	if m == null or not is_instance_valid(m):
		return
	var t := m.create_tween()
	t.tween_property(m, "modulate:a", 0.0, 0.15)
	t.parallel().tween_property(m, "scale", Vector2(0.8, 0.8), 0.15)
	t.tween_callback(m.queue_free)

# The confirmation banner, if one is up or just left: taken over by the action's banner.
func _claim_mini() -> Control:
	for m in [_leaving_mini, _mini]:
		if m != null and is_instance_valid(m):
			if m == _mini:
				_mini = null
				_mini_text = ""
			_leaving_mini = null
			return m
	return null

# The confirmed action: its small banner smoothly grows into the full banner (across the
# screen, big letters), holds, then fades out like any action banner.
func _morph_to_banner(m : Control, text : String, then_leave : bool = true, side : int = -1, quick : bool = false) -> void:
	var w : float = phone.W
	var bh := 190.0
	var cy : float = phone.stage_y + (phone.stage_h - phone.band_h) / 2.0
	var lab := m.get_child(1) as Label
	var bg := m.get_child(0) as Panel
	if lab != null:
		lab.text = text
		_color_banner_label(lab, side)
	m.modulate.a = 1.0
	m.scale = Vector2.ONE
	var from_fs : int = lab.get_theme_font_size("font_size") if lab != null else 60
	var to_fs := 150
	if lab != null:
		var f : Font = lab.get_theme_font("font")
		var reserve := 1.15 if m.get_node_or_null("BannerSymbol") != null else 0.0
		while to_fs > 40 and f.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, to_fs).x + to_fs * reserve > w - (40.0 if reserve == 0.0 else 110.0):
			to_fs -= 6
	var sb : StyleBoxFlat = null
	if bg != null:
		sb = bg.get_theme_stylebox("panel") as StyleBoxFlat
	var grow := QUICK_IN if quick else 0.28
	var t := m.create_tween().set_parallel(true).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	t.tween_property(m, "position", Vector2(0.0, cy - bh / 2.0), grow)
	t.tween_property(m, "size", Vector2(w, bh), grow)
	if lab != null:
		t.tween_method(func(v : float):
			lab.add_theme_font_size_override("font_size", int(v))
			lab.add_theme_constant_override("outline_size", int(v * 0.12)), float(from_fs), float(to_fs), grow)
	if sb != null:
		# The rounded box becomes a full-width band (no side borders or corners).
		t.tween_method(func(v : float):
			sb.set_corner_radius_all(int(v))
			sb.border_width_left = int(v * 0.25)
			sb.border_width_right = int(v * 0.25), 16.0, 0.0, grow)
		t.tween_property(sb, "border_width_top", 6, grow)
		t.tween_property(sb, "border_width_bottom", 6, grow)
	t.chain().tween_callback(func(): m.pivot_offset = Vector2(w / 2.0, bh / 2.0))
	if not then_leave:
		return # (the held STRIKE banner: it stays until the response is chosen)
	t.chain().tween_interval(QUICK_HOLD if quick else BANNER_HOLD)
	t.chain().tween_callback(func(): _leave_when_ready(m, quick))

# The banner itself (off screen to the left). `k` scales it down (the mini banner).
func _make_banner(text : String, k : float = 1.0, side : int = -1, with_symbol : bool = false) -> Control:
	var w : float = phone.W * (1.0 if k >= 1.0 else 0.72)
	var cy : float = phone.stage_y + (phone.stage_h - phone.band_h) / 2.0
	var bh := 190.0 * k
	var b := Control.new()
	b.mouse_filter = Control.MOUSE_FILTER_IGNORE
	b.size = Vector2(w, bh)
	b.position = Vector2(-w, cy - bh / 2.0)
	b.z_index = BANNER_Z
	var bg := Panel.new()
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.06, 0.02, 0.02, 0.9)
	sb.border_color = Color(1.0, 0.72, 0.18)
	sb.border_width_top = maxi(3, int(6 * k))
	sb.border_width_bottom = maxi(3, int(6 * k))
	if k < 1.0:
		# The mini banner is a rounded box, not a full-width band.
		sb.set_border_width_all(maxi(3, int(6 * k)))
		sb.set_corner_radius_all(16)
	bg.add_theme_stylebox_override("panel", sb)
	b.add_child(bg)
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var lab := Label.new()
	lab.mouse_filter = Control.MOUSE_FILTER_IGNORE
	lab.text = text
	var fv := FontVariation.new()
	fv.base_font = lab.get_theme_default_font()
	fv.variation_embolden = 1.0
	lab.add_theme_font_override("font", fv)
	# Longer words ("CHANGE CARDS!") shrink to fit across the screen.
	_fit_banner_font(lab, text, k, w, with_symbol, fv)
	_color_banner_label(lab, side)
	lab.add_theme_constant_override("outline_size", int(18 * k))
	lab.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lab.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	b.add_child(lab)
	lab.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	b.pivot_offset = Vector2(w / 2.0, bh / 2.0)
	game.add_child(b)
	return b

# A banner's letters, as big as fit its width `w` (`k`: its scale, the mini banner 0.5).
func _fit_banner_font(lab : Label, text : String, k : float, w : float, with_symbol : bool, f : Font = null) -> void:
	if f == null:
		f = lab.get_theme_font("font")
	var fsz := int(150 * k)
	var reserve := 1.15 if with_symbol else 0.0 # (room for a symbol beside the text)
	while fsz > 24 and f.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, fsz).x + fsz * reserve > w - (40.0 if not with_symbol else 40.0 + 70.0 * k):
		fsz -= 4
	lab.add_theme_font_size_override("font_size", fsz)
	lab.add_theme_constant_override("outline_size", int(18 * k) if fsz >= int(150 * k) else maxi(4, int(fsz * 0.12)))

# ---- Banners in an extra's look (Critical, UA, Infusion) -------------------------------------
# A symbol beside a banner's text: "critical", "infusion" or "ua" ("" takes it away); grey until
# `lit`. See banner_symbol.gd.
func _set_banner_symbol(b : Control, symbol : String, lit : bool) -> void:
	if b == null or not is_instance_valid(b):
		return
	var cur := b.get_node_or_null("BannerSymbol")
	if cur != null and (symbol == "" or str(cur.kind) != symbol):
		b.remove_child(cur)
		cur.queue_free()
		cur = null
		var lab := b.get_child(1) as Label
		if lab != null:
			lab.position.x = 0.0
	if symbol == "":
		return
	if cur == null:
		cur = load("res://scenes/game/banner_symbol.gd").new()
		cur.name = "BannerSymbol"
		cur.kind = symbol
		cur.lit = lit
		b.add_child(cur)
		return
	if bool(cur.lit) != lit:
		cur.set_lit(lit)
		cur.scale = Vector2(1.25, 1.25)
		cur.create_tween().tween_property(cur, "scale", Vector2.ONE, 0.18)

# A banner drawn like a badge: "critical" ablaze, "ua" rainbow, "infusion" teal (banner_skin.gd),
# white letters, with `symbol` lit beside its text.
func style_banner(b : Control, kind : String, symbol : String = "") -> void:
	if b == null or not is_instance_valid(b) or b.get_child_count() < 2:
		return
	var bg := b.get_child(0) as Control
	if bg != null and bg.get_node_or_null("BannerSkin") == null:
		var skin = load("res://scenes/game/banner_skin.gd").new()
		skin.name = "BannerSkin"
		skin.kind = kind
		bg.add_child(skin)
		skin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	elif bg != null:
		bg.get_node("BannerSkin").kind = kind
	var lab := b.get_child(1) as Label
	if lab != null:
		lab.add_theme_color_override("font_color", Color(1, 1, 1))
		lab.add_theme_color_override("font_outline_color", Color(0.1, 0.0, 0.05) if kind != "infusion" else Color(0.0, 0.12, 0.12))
	_set_banner_symbol(b, symbol, true)

# ---- Strike stars (Phone Toggles) -------------------------------------------------------------
# Each strike card, once set, turns face down in your hand (the opponent's, already face down,
# just waits there), then moves up away from its place, turning into a star in its player's colour
# (two for an EX strike, circling each other tightly), which flies up to that player's side of the
# stage and hovers there, glowing. The first one goes once the STRIKE banner has gone; the
# response waits until the first star has arrived (the CPU decides it then: response_wait), and
# its star goes from the responder's hand. When both are in (and a moment after, see play_reveal)
# they fly to each other and in the middle all the stars (three or four with EX) circle once,
# evenly spaced, leaving trails, then shoot off their own side of the screen; then the plate
# brings the cards in.
const STAR_FLY := 0.5 # (times at the animation pace: real seconds are these / 0.75) the trip up
const STAR_MORPH_AT := 0.35 # (the part of the trip by which the card has turned into the star)
const STAR_SIZE := 34.0 # (the size the card shrinks to as it becomes the star)
const STAR_HOLD := 0.3
const STAR_MEET := 0.35
# The circle's full speed: as before (a full turn over the meet's spin-up and 0.75s at full speed).
const STAR_SPIN := TAU / (STAR_MEET / 2.0 + 0.75)
# Time at full speed: half a turn, so the stars leave the circle where they joined it (at its top
# and bottom, swapped), just as they came in.
const STAR_SWIRL := PI / STAR_SPIN
const STAR_EXIT := 0.35 # (the same as STAR_MEET: the exit mirrors the way in)
const STAR_GAP := 0.15
const STAR_EXIT_OFF := 220.0 # (how far past the screen edge the stars head as they leave)
const STAR_SWIRL_R := 70.0
const STAR_FLIP := 0.16 # (your card turning face down in the hand)
const STAR_EX_ORBIT := 22.0 # (mini stars: how tightly they circle the base star)
const STAR_EX_FOCUS_OFFSET := 40.0 # (an EX strike's second card in focus: a little to the right)

# Where (and how large) a card in focus sits: as for cards stopping at the screen centre
# (PhoneLayout._start_center_flight). [centre, scale]
func _focus_spot() -> Array:
	var banner_bottom : float = phone.stage_y + (phone.stage_h - phone.band_h) / 2.0 + 95.0
	var room : float = phone.H - banner_bottom - 16.0
	var fs : Vector2 = CardBase.phone_focus_scale
	if CARD_H * fs.y > room:
		fs = Vector2.ONE * (room / CARD_H)
	return [Vector2(phone.W / 2.0, banner_bottom + 8.0 + room / 2.0), fs]
const StarScript = preload("res://scenes/game/strike_star.gd")
var _groups : Array = [null, null]       # per side: the Node2D carrying that side's star(s)
var _arrive_at : Array = [-1.0, -1.0]    # per side: when (animation-paced clock) it reaches its spot
var _launch_at : Array = [-1.0, -1.0]    # per side: when it leaves
var _starred_ids : Array = []            # strike cards that already have their star
var _pending_minis : Array = [[], []]    # per side: when (msec) mini stars came due before that side's star existed
const PENDING_MINI_MS := 6000
var _finale_started : bool = false
var _star_first : int = -1

func _stars_on() -> bool:
	return bool(phone.toggle_strike_stars) and not phone.catching_up()

func _stars_ready() -> bool:
	return _stars_on() and _groups[0] != null and is_instance_valid(_groups[0]) \
			and _groups[1] != null and is_instance_valid(_groups[1])

func _star_spot(side : int) -> Vector2:
	return Vector2(phone.W * (0.25 if side == 0 else 0.75), phone.stage_y + phone.stage_h * 0.42)

# The base star: one per side, in that player's colour, at its group's centre. Every other star
# (EX, Critical, Infused) is a mini star in a random rainbow colour, circling it tightly.
# (no red or blue: those are the players' colours)
const RAINBOW := [Color(1.0, 0.6, 0.15), Color(1.0, 0.92, 0.2), Color(0.3, 0.95, 0.35), Color(0.75, 0.4, 1.0)]

func _add_star(grp : Node2D, side : int, mini : bool = false) -> void:
	var st : Node2D = StarScript.new()
	st.pace = phone.ANIM_PACE
	if mini:
		st.color = RAINBOW[randi() % RAINBOW.size()]
		st.radius = 8.0
		st.set_meta("mini", true)
	else:
		st.color = phone._side_color(side == 0)
		st.radius = 15.0
	grp.add_child(st)
	var minis : Array = grp.get_children().filter(func(n): return n.has_meta("mini"))
	for i in range(minis.size()):
		minis[i].orbit_r = STAR_EX_ORBIT
		minis[i].orbit_speed = 4.5
		minis[i].orbit_phase = TAU * i / minis.size()

# An EX / Critical / Infused strike: a mini star for that side (now, or once its star is made).
func add_mini_star(side : int) -> void:
	if not _stars_on():
		return
	var grp = _groups[side]
	if grp != null and is_instance_valid(grp):
		if not grp.is_queued_for_deletion():
			_add_star(grp, side, true)
	elif not _finale_started:
		_pending_minis[side].append(Time.get_ticks_msec())

func _set_stars(grp : Node2D, hovering : bool, trail : bool) -> void:
	if grp == null or not is_instance_valid(grp):
		return
	for st in grp.get_children():
		st.hovering = hovering
		st.trail_on = trail

# The strike card leaving: a stand-in for it (the card itself is out of sight from now on, see
# park_card) where it was, drawn at the hand's / deck's height but under its cards.
# Your own card flips face down right away, in the hand; when its star is due it moves away from
# its place, shrinking and fading as the star grows out of it.
# `on_top`: drawn over the board instead (your card going into focus, like cards stopping at the
# screen centre: PhoneLayout.CENTER_STOP_Z).
func _make_ghost(card, on_top : bool = false) -> Node2D:
	var info : Array = card.get_meta("phone_strike_from_xform", [card.card_features.global_position,
			card.card_features.global_rotation, card.card_features.global_scale, false])
	var all = game.get_node_or_null("AllCards")
	var zone = all.get_node_or_null(str(card.get_meta("phone_strike_from", ""))) if all != null else null
	var ghost := Node2D.new()
	ghost.name = "StrikeGhost"
	if on_top:
		game.add_child(ghost)
		ghost.z_as_relative = false
		ghost.z_index = phone.CENTER_STOP_Z
		if str(card.get_meta("phone_strike_from", "")).ends_with("Deck"):
			# (a wild swing leaves the deck on the player bar: over the bar's border, z 75, and
			# under the action popup, z 80)
			ghost.z_index = 76
	elif zone != null:
		# (just before all the card areas, at the z of the zone it left: drawn under that hand's
		# cards, never over them. Not inside AllCards: everything in there is taken for a card
		# area full of cards, e.g. by Game.find_card_on_board)
		game.add_child(ghost)
		game.move_child(ghost, all.get_index())
		ghost.z_index = zone.z_index + (all.z_index if all.z_as_relative else 0)
		ghost.z_as_relative = zone.z_as_relative and all.z_as_relative
		if str(zone.name).begins_with("Opponent"):
			# (the opponent's card leaves their hand behind their bar: over the bar's border, z 9,
			# and under focused cards, z 20)
			ghost.z_as_relative = false
			ghost.z_index = maxi(ghost.z_index, 10)
	else:
		game.add_child(ghost)
		ghost.z_index = BANNER_Z - 1
	ghost.global_position = info[0]
	ghost.global_rotation = info[1]
	ghost.global_scale = info[2]
	var cont := card.card_features.get_node_or_null("CardContainer") as Control
	var face := TextureRect.new()
	face.mouse_filter = Control.MOUSE_FILTER_IGNORE
	face.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	face.stretch_mode = TextureRect.STRETCH_SCALE
	face.position = cont.position if cont != null else Vector2(-CARD_W / 2.0, -CARD_H / 2.0)
	face.size = cont.size if cont != null and cont.size.y > 0.0 else Vector2(CARD_W, CARD_H)
	face.texture = card.fancy_card.texture if bool(info[3]) else card.card_back.texture
	face.material = phone._rounded_mat()
	ghost.add_child(face)
	ghost.set_meta("face", face)
	return ghost

# (the Critical gauge card's trip: to the centre, its stop there and on to the discard, after the
# moment the game takes to ask for it)
const CRIT_GAUGE_WAIT := 0.82 # (for an estimate: the gauge card is gone about 1.06 s after the strike is set)

func _star_card_set(card, is_player : bool, is_wild : bool = false) -> void:
	var side := 0 if is_player else 1
	if card.card_id in _starred_ids:
		return # (the same card set again: a wild swing comes with two events)
	_starred_ids.append(card.card_id)
	var grp = _groups[side]
	var was_front : bool = bool(card.get_meta("phone_strike_from_xform", [0, 0, 0, false])[3])
	var second := grp != null and is_instance_valid(grp) # (an EX strike's second card)
	var from_deck : bool = str(card.get_meta("phone_strike_from", "")).ends_with("Deck")
	# (a wild swing's card leaves the deck face down, whatever the deck's top card was showing)
	if from_deck and is_wild:
		was_front = false
		var fx : Array = card.get_meta("phone_strike_from_xform", [])
		if fx.size() >= 4:
			fx[3] = false
			card.set_meta("phone_strike_from_xform", fx)
	var ghost := _make_ghost(card, was_front or from_deck)
	var face : TextureRect = ghost.get_meta("face")
	var start : Vector2 = ghost.global_position
	# Your strike (or response) paid up for Critical with a Gauge card: that card goes through the
	# centre first; the strike card waits in its place until it has gone. (Meanwhile the strike's
	# reveal counts on it arriving no sooner than an estimate.)
	var crit_ids : Array = phone.critical_gauge_ids() if is_player else []
	if not crit_ids.is_empty():
		_arrive_at[side] = _now() + CRIT_GAUGE_WAIT + QUICK_BANNER_TOTAL + phone.CENTER_STOP_TIME \
				+ phone.CENTER_STOP_HOLD + STAR_FLIP + STAR_FLY
		var waited_from := _now()
		while _now() - waited_from < 4.0 and not phone.critical_gauge_gone(crit_ids):
			await get_tree().process_frame
		if not is_instance_valid(card) or not is_instance_valid(ghost):
			return
		grp = _groups[side]
		second = grp != null and is_instance_valid(grp)
	var ready_at := _now()
	var crit_wait := 0.0
	if was_front:
		# Your card (face up in your hand): into focus like any card stopping at the screen
		# centre, a moment there, then it turns face down; from there it becomes the star.
		var fspot : Array = _focus_spot()
		var fc : Vector2 = fspot[0] + (Vector2(STAR_EX_FOCUS_OFFSET, 0.0) if second else Vector2.ZERO)
		var fs : Vector2 = fspot[1]
		var ft := ghost.create_tween()
		if crit_wait > 0.0:
			ft.tween_interval(crit_wait)
		ft.tween_property(ghost, "global_position", fc, phone.CENTER_STOP_TIME)
		ft.parallel().tween_property(ghost, "scale", fs, phone.CENTER_STOP_TIME)
		ft.parallel().tween_property(ghost, "rotation", 0.0, phone.CENTER_STOP_TIME)
		ft.tween_interval(phone.CENTER_STOP_HOLD)
		ft.tween_property(ghost, "scale:x", 0.0, STAR_FLIP / 2.0)
		ft.tween_callback(func(): face.texture = card.card_back.texture)
		ft.tween_property(ghost, "scale:x", fs.x, STAR_FLIP / 2.0)
		start = fc
		ready_at += phone.CENTER_STOP_TIME + phone.CENTER_STOP_HOLD + STAR_FLIP + 0.02
	if not second:
		grp = Node2D.new()
		grp.name = "StrikeStars%d" % side
		# (over the hand and everything on the board, under card previews)
		grp.z_as_relative = false
		grp.z_index = phone.CENTER_STOP_Z - 1
		game.add_child(grp)
		grp.global_position = start
		grp.visible = false
		_groups[side] = grp
		_add_star(grp, side)
		for at in _pending_minis[side]:
			if Time.get_ticks_msec() - int(at) < PENDING_MINI_MS:
				_add_star(grp, side, true)
		_pending_minis[side] = []
	else:
		_add_star(grp, side, true) # (an EX strike's second card: a mini star)
	var now := _now()
	var launch := now
	if second:
		launch = maxf(now, float(_launch_at[side]))
	elif _star_first < 0:
		_star_first = side
		launch = now + QUICK_BANNER_TOTAL # (after the STRIKE banner)
	elif float(_arrive_at[1 - side]) > now:
		launch = float(_arrive_at[1 - side]) # (once the first star has arrived)
	launch = maxf(launch, ready_at) # (after its focus and flip)
	_launch_at[side] = launch
	var target := _star_spot(side)
	# The (face-down) card leaves its place and travels to its spot, shrinking to the star's size
	# and turning into the star early on the way (each card along its own path).
	_fly_ghost(ghost, start, target, maxf(0.0, launch - now))
	if second:
		return # (the group is already on its way, or waiting to go: its new star goes with it)
	_arrive_at[side] = launch + STAR_FLY
	grp.modulate.a = 0.0
	var t : Tween = grp.create_tween()
	t.tween_interval(maxf(0.0, launch - now))
	t.tween_callback(func():
		if not is_instance_valid(grp):
			return
		grp.visible = true
		_set_stars(grp, false, false))
	t.tween_method(func(u : float):
		if not is_instance_valid(grp):
			return
		grp.global_position = start.lerp(target, u)
		# (fades in as the card shrinks into it; its trail starts once it's there)
		var k := smoothstep(STAR_MORPH_AT * 0.35, STAR_MORPH_AT, u)
		grp.modulate.a = k
		grp.scale = Vector2.ONE * lerpf(0.55, 1.0, k)
		if k >= 1.0:
			for st in grp.get_children():
				st.trail_on = true, 0.0, 1.0, STAR_FLY).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	t.tween_callback(func(): _set_stars(grp, true, false)) # (there: it hovers, glowing)

# A card's stand-in on its way to its star spot: it moves along the path (the same easing as the
# star), shrinking to the star's size and straightening, and fades out as the star fades in
# (STAR_MORPH_AT: the part of the trip by which it has become the star).
func _fly_ghost(ghost : Node2D, start : Vector2, target : Vector2, delay : float) -> void:
	var from := {} # (its size and turn when it leaves: after its focus, if any)
	var gt := ghost.create_tween()
	gt.tween_interval(delay)
	gt.tween_callback(func():
		if is_instance_valid(ghost):
			from["s0"] = ghost.scale
			from["r0"] = ghost.rotation)
	gt.tween_method(func(u : float):
		if not is_instance_valid(ghost) or from.is_empty():
			return
		var s0 : Vector2 = from["s0"]
		var star_k : float = STAR_SIZE / maxf(1.0, CARD_W * absf(s0.y))
		ghost.global_position = start.lerp(target, u)
		var m := smoothstep(0.0, STAR_MORPH_AT, u)
		ghost.scale = s0 * lerpf(1.0, star_k, m)
		ghost.rotation = lerpf(float(from["r0"]), 0.0, m)
		ghost.modulate.a = 1.0 - smoothstep(STAR_MORPH_AT * 0.45, STAR_MORPH_AT, u), 0.0, 1.0, STAR_FLY) \
			.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	gt.tween_callback(ghost.queue_free)

# Before an event: while the first star is still on its way to its spot, the response (the CPU
# deciding it, or it arriving from the other player) waits until it's there. Returns the wait.
func response_wait(event) -> float:
	if not _stars_on() or _star_first < 0:
		return 0.0
	var E = Enums.EventType
	var et = event["event_type"]
	var side := 0 if int(event["event_player"]) == int(Enums.PlayerId.PlayerId_Player) else 1
	if side == _star_first:
		return 0.0
	if et == E.EventType_Strike_DoResponseNow and side == 0:
		return 0.0 # (your own response: choose whenever you like; its star waits its turn)
	if not et in [E.EventType_Strike_DoResponseNow, E.EventType_Strike_Response, E.EventType_Strike_Response_Ex]:
		return 0.0
	var wait := float(_arrive_at[_star_first]) - _now()
	return wait + 0.05 if wait > 0.0 else 0.0

# Both stars in: they fly to each other and, in the middle, every star (one per card: three or
# four with an EX strike, an EX card's star trailing its partner) circles once, evenly spaced, with
# trails; then each shoots off its own side of the screen.
func _stars_finale() -> void:
	_finale_started = true
	if not _stars_ready():
		_clear_stars()
		return
	var order : Array = [] # [star, side]
	for side in range(2):
		for st in _groups[side].get_children():
			order.append([st, side])
	var n := order.size()
	var step := TAU / n
	var c := Vector2(phone.W / 2.0, phone.stage_y + phone.stage_h * 0.42)
	var r := STAR_SWIRL_R
	var starts : Array = []
	var angles : Array = []
	for k in range(n):
		var st : Node2D = order[k][0]
		starts.append(st.global_position)
		# (the first card's star on the left; going round, each next star a step behind)
		angles.append(PI - k * step)
		st.driven = true
		st.hovering = false
		st.trail_on = true
	# One unbroken motion: the circle starts turning as the stars leave their spots (its spin
	# building up while they curve in onto it), keeps turning at full speed for half a turn, and
	# the stars peel off it from where they joined it (top and bottom), the spin easing down as
	# they curve away to their own sides. No stops between.
	var m := STAR_MEET
	var sw := STAR_SWIRL
	var total := STAR_MEET + STAR_SWIRL + STAR_EXIT
	var spin := STAR_SPIN # (full speed; half a turn on the circle, see STAR_SWIRL)
	# The exit mirrors the way in: the spin eases back down as the stars ease off the circle
	# (the same smooth curve and time as the meet), toward a point far enough off screen that
	# their easing out happens out of sight.
	var e := STAR_EXIT
	var place := func(tm : float):
		var te := clampf(tm - m - sw, 0.0, e)
		var a : float
		if tm < m:
			a = spin * tm * tm / (2.0 * m)
		elif tm < m + sw:
			a = spin * (m / 2.0 + tm - m)
		else:
			a = spin * (m / 2.0 + sw + te - te * te / (2.0 * e))
		var u_meet := clampf(tm / m, 0.0, 1.0)
		u_meet = u_meet * u_meet * (3.0 - 2.0 * u_meet)
		var u_exit := te / e
		u_exit = u_exit * u_exit * (3.0 - 2.0 * u_exit)
		for k in range(n):
			var st : Node2D = order[k][0]
			if not is_instance_valid(st):
				continue
			var ang : float = angles[k] + a
			var on_circle : Vector2 = c + Vector2(cos(ang), sin(ang)) * r
			var p : Vector2 = (starts[k] as Vector2).lerp(on_circle, u_meet)
			if u_exit > 0.0:
				var off_x : float = -STAR_EXIT_OFF if int(order[k][1]) == 0 else phone.W + STAR_EXIT_OFF
				p = on_circle.lerp(Vector2(off_x, c.y), u_exit)
			st.global_position = p
	var t := create_tween()
	t.tween_method(place, 0.0, total, total)
	t.tween_callback(_clear_stars)

func _clear_stars() -> void:
	for i in range(2):
		var grp = _groups[i]
		if grp != null and is_instance_valid(grp):
			grp.queue_free()
		_groups[i] = null
		_arrive_at[i] = -1.0
		_launch_at[i] = -1.0
	_starred_ids = []
	_star_first = -1

# ---- The metal plate (two halves) ----------------------------------------------------

func _make_half(w : float, h : float) -> Control:
	var half := Control.new()
	half.size = Vector2(w, h)
	half.mouse_filter = Control.MOUSE_FILTER_STOP
	var fill : Control = load("res://scenes/game/metal_bar.gd").new()
	fill.brushed = true
	half.add_child(fill)
	fill.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	fill.set_colors(Color(0.64, 0.67, 0.72), Color(0.36, 0.38, 0.44))
	var frame : Control = load("res://scenes/game/metal_bar.gd").new()
	frame.screws_only = true
	frame.edge = 14.0
	frame.screw_radius = 8.0
	frame.screw_inset = 22.0
	half.add_child(frame)
	frame.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	return half

func _make_plate() -> void:
	var w : float = phone.W
	var h : float = phone.hand_h
	plate = Control.new()
	plate.name = "StrikePlate"
	plate.size = Vector2(w, h)
	plate.position = Vector2(0.0, phone.hand_y)
	plate.mouse_filter = Control.MOUSE_FILTER_IGNORE
	plate.z_index = PLATE_Z
	_left = _make_half(w / 2.0, h)
	_right = _make_half(w / 2.0, h)
	_left.position = Vector2(-w / 2.0 - 20.0, 0.0)
	_right.position = Vector2(w + 20.0, 0.0)
	_peek = false
	for half in [_left, _right]:
		half.gui_input.connect(_on_plate_input)
	_add_pocket(_left, true)
	_add_pocket(_right, false)
	plate.add_child(_left)
	plate.add_child(_right)
	game.add_child(plate)
	# The island's 3rd / 4th choice buttons hang over the hand area: keep the island after the
	# plate in the scene tree so those buttons still take taps while the plate is closed.
	if phone.island_root != null and is_instance_valid(phone.island_root):
		game.move_child(phone.island_root, -1)

# The halves slide in from both sides (curtains closing), each with its strike card.
func _close_plate() -> void:
	_make_plate()
	var w : float = phone.W
	var t := plate.create_tween().set_parallel(true)
	t.tween_property(_left, "position:x", 0.0, SLIDE_IN).set_trans(Tween.TRANS_LINEAR)
	t.tween_property(_right, "position:x", w / 2.0, SLIDE_IN).set_trans(Tween.TRANS_LINEAR)
	t.chain().tween_callback(func(): _plate_ready = true)
	_zones_to_plate(true)
	var cy : float = phone.hand_y + phone.hand_h / 2.0
	var sides := {true: [], false: []}
	for c in _striking().get_children():
		_unpark(c)
		# The cards are off screen: bring them to the plate's height first, so they slide in
		# horizontally along with their half (not diagonally from above).
		c.set_card_and_focus(Vector2(c.card_features.position.x, cy), null, null)
		if c.has_meta("ex_hidden"):
			# The EX copy stays out of sight, tucked behind the visible card.
			var hx : float = w * (0.25 if _is_player_card(c) else 0.75)
			c.discard_to(Vector2(hx, cy), CardBase.CardState.CardState_InStrike)
			c.animation_length = SLIDE_IN
			continue
		sides[_is_player_card(c)].append(c)
	for side in [true, false]:
		var list : Array = sides[side]
		var cx : float = w * (0.25 if side else 0.75)
		for i in range(list.size()):
			var x : float = cx + (i - (list.size() - 1) / 2.0) * 110.0
			var c = list[i]
			# (it starts as far off as its half does, so it moves with it: same distance, same
			# time, both linear)
			c.set_card_and_focus(Vector2(x - _half_travel() if side else x + _half_travel(), cy), null, null)
			c.discard_to(Vector2(x, cy), CardBase.CardState.CardState_InStrike)
			c.animation_length = SLIDE_IN

func _zones_to_plate(on : bool) -> void:
	for pair in [["PlayerStrike/StrikeZone", 0.25], ["OpponentStrike/StrikeZone", 0.75]]:
		var zone : Control = game.get_node_or_null(pair[0])
		if zone == null:
			continue
		if on:
			if not _zone_home.has(zone):
				_zone_home[zone] = zone.position
			var center := Vector2(phone.W * pair[1], phone.hand_y + phone.hand_h / 2.0)
			zone.position = center - zone.size * zone.scale / 2.0
		elif _zone_home.has(zone):
			zone.position = _zone_home[zone]
			_zone_home.erase(zone)

# EX strike: the second card is hidden; the remaining card carries the EX label.
func hide_ex_card(card) -> void:
	card.set_meta("ex_hidden", true)
	card.card_features.visible = false
	card.focus_feature.get_node("Focus").mouse_filter = Control.MOUSE_FILTER_IGNORE

# The hidden EX copy is discarded mid-strike (when costs are paid): show it again as it
# leaves, without ending the strike (the metal plate stays closed).
func release_ex_card(card) -> void:
	if card.has_meta("ex_hidden"):
		card.remove_meta("ex_hidden")
		card.card_features.visible = true
		card.focus_feature.get_node("Focus").mouse_filter = Control.MOUSE_FILTER_STOP

func _show_ex_cards() -> void:
	for c in _striking().get_children():
		if c.has_meta("ex_hidden"):
			c.remove_meta("ex_hidden")
			c.card_features.visible = true
			c.focus_feature.get_node("Focus").mouse_filter = Control.MOUSE_FILTER_STOP

func _flip_cards() -> void:
	# The opponent's last-action box names their attack as the cards turn face up.
	get_tree().create_timer(_pt(0.14)).timeout.connect(phone.release_last_action_hold)
	for c in _striking().get_children():
		var ft : Node2D = c.card_features
		var sx : float = ft.scale.x
		var tw := create_tween()
		tw.tween_property(ft, "scale:x", 0.0, 0.14)
		tw.tween_callback(func(): game.make_card_revealed(c))
		tw.tween_property(ft, "scale:x", sx, 0.14)
	# Once they're face up, the stat gems show the strike (and its cards' stats).
	get_tree().create_timer(_pt(0.3)).timeout.connect(phone.on_strike_cards_flipped)

# ---- Sliding up for hand selections --------------------------------------------------

# You have to pick or discard cards from your hand (not gauge, an arena space or an effect
# option: the plate stays shut for those, see _on_pocket_input).
func _hand_pick() -> bool:
	if game.observer_mode:
		return false
	return phone._hand_pick_wanted()

# The plate is open while a hand pick is waiting, after one (held: until close_before_result),
# or after a tap on a pocket; a tap on a tab (pocket) while it's open shuts it to look (`_peek`).
func _wants_up() -> bool:
	return (_hand_pick() or _held or _manual or _effect_open) and not _peek

func _process(delta : float) -> void:
	if not _active or not _plate_ready or plate == null:
		return
	var pick := _hand_pick()
	if pick and not _pick_was:
		_peek = false # (a new pick: the plate opens by itself)
		_held = true
	_pick_was = pick
	if _wants_up():
		_down_timer = 0.0
		if not _up:
			_slide(true)
	elif _up:
		_down_timer += delta
		if _down_timer > 0.2 or _peek:
			_slide(false)

# PhoneLayout.on_game_event, before it handles an event: a card comes into or leaves your hand
# mid-strike (Hit: draw..., a random discard...): the plate opens first (the event waits for it),
# the card goes, and before the next event (the damage, the next effect) the plate closes again,
# once the card has landed / gone through its focus stop to the pile. (The opponent's hand: nothing.)
# Returns how long the event waits (0: it goes now).
func before_event(event) -> float:
	if not _active or not _plate_ready or plate == null or phone.catching_up():
		return 0.0
	var E = Enums.EventType
	var et = event["event_type"]
	var mine : bool = int(event["event_player"]) == int(Enums.PlayerId.PlayerId_Player)
	var my_discard := false
	if et == E.EventType_AddToDiscard:
		var c = game.find_card_on_board(int(event["number"]))
		my_discard = c != null and is_instance_valid(c) and c.get_parent() == game.get_hand_zone(true)
	if (et == E.EventType_Draw and mine) or my_discard:
		if not _effect_open:
			_effect_open = true
			if not _up:
				_peek = false
				_slide(true)
				return SLIDE_TIME + 0.05
		return 0.0
	if _effect_open:
		if phone._hand_drawing(0) or phone._center_flight_busy():
			return 0.05 # (the card is still on its way)
		# The strike ends before anything else happens in it (e.g. the last attack's "After: Draw"):
		# the plate stays open until then, instead of starting to close only to open again.
		if _strike_ends_next([event] + game.events_ahead):
			return 0.0
		_effect_open = false
		if _up and not (_hand_pick() or _held or _manual):
			_slide(false)
			return SLIDE_TIME + 0.05
	return 0.0

# The coming events reach the end of the strike (its cleanup, or a strike card leaving for a
# gauge / discard / deck / sealed area) before any other result of it (damage, healing, a miss).
func _strike_ends_next(events : Array) -> bool:
	var E = Enums.EventType
	var strike_ids := {}
	for c in _striking().get_children():
		if c is CardBase:
			strike_ids[int(c.card_id)] = true
	for ev in events:
		if not (ev is Dictionary):
			continue
		var et = ev.get("event_type", -1)
		if et == E.EventType_Strike_Cleanup:
			return true
		if et in [E.EventType_AddToGauge, E.EventType_AddToDiscard, E.EventType_AddToDeck, E.EventType_Seal,
				E.EventType_AddToOverdrive] and strike_ids.has(int(ev.get("number", -1))):
			return true
		if (et == E.EventType_Strike_TookDamage and str(ev.get("reason", "")) != "spend") \
				or et in [E.EventType_Strike_GainLife, E.EventType_Strike_Miss, E.EventType_Strike_AttackDoesNotHit]:
			return false
	return false

# PhoneLayout.on_game_event, before it handles an event: the plate is open (after a hand pick, or
# a tap on a pocket) and the strike's next result is coming (damage, healing - the life gem - or a
# MISS): the plate closes first. Returns true if it is closing (the event waits for it).
func close_before_result(event) -> bool:
	if not _active or not _plate_ready or plate == null or not _up or _hand_pick():
		return false
	var E = Enums.EventType
	var et = event["event_type"]
	var result : bool = (et == E.EventType_Strike_TookDamage and str(event.get("reason", "")) != "spend") \
			or et in [E.EventType_Strike_GainLife, E.EventType_Strike_Miss, E.EventType_Strike_AttackDoesNotHit]
	if not result:
		return false
	_held = false
	_manual = false
	_peek = false
	_slide(false)
	return true

# A choice to make during the strike: the two halves of the plate open sideways (curtains) right
# off the screen, showing the hand, and a small metal tab slides in at each edge, centered on the
# hand area, holding a picture of that side's strike card (the cards themselves ride out with the
# halves). Tapping a tab closes the plate again to look at the cards (`_peek`): a tap on a strike
# card then shows it large, a tap elsewhere on the plate opens it again. When the choice is made
# the plate closes.
var _pocket_tween : Tween = null
const POCKET_IN_TIME := 0.5 # (slow enough to read as sliding in, not just appearing)
var _peek : bool = false

func _slide(up : bool) -> void:
	_up = up
	if _slide_tween != null and _slide_tween.is_valid():
		_slide_tween.kill()
	var w : float = phone.W
	_slide_tween = create_tween().set_parallel(true).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	if not up:
		# Closing: first the pockets slide away off the screen edges (back onto their halves,
		# which wait off screen), showing "OPEN" once out of sight; then the halves close, the
		# pockets riding in with them.
		var any_out := false
		for half in [_left, _right]:
			var pk = half.get_node_or_null("Pocket") if half != null else null
			if pk == null or is_zero_approx(pk.position.x):
				continue
			any_out = true
			_slide_tween.tween_property(pk, "position:x", 0.0, SLIDE_TIME).set_ease(Tween.EASE_IN)
		if any_out:
			_slide_tween.chain().tween_callback(func():
				for half in [_left, _right]:
					var pk = half.get_node_or_null("Pocket") if half != null and is_instance_valid(half) else null
					if pk != null:
						pk.set_meta("open", false)
						var et = pk.get_node_or_null("Etch")
						if et != null:
							et.queue_redraw())
	var left_x : float = (-w / 2.0 - 20.0) if up else 0.0
	var right_x : float = (w + 20.0) if up else w / 2.0
	_slide_tween.tween_property(_left, "position:x", left_x, SLIDE_TIME)
	_slide_tween.tween_property(_right, "position:x", right_x, SLIDE_TIME)
	# Opening: the pockets leave with their halves, then, once the halves have receded, slide back
	# in from the screen edges to where they were, now carrying the attack names. (Closing: see the
	# top of this function.)
	if _pocket_tween != null and _pocket_tween.is_valid():
		_pocket_tween.kill()
	# (a sequence: the wait, then every pocket step together. set_parallel() would run the steps
	# alongside the wait instead, so each step after the first is joined with .parallel())
	_pocket_tween = create_tween().set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	_pocket_tween.tween_interval(SLIDE_TIME)
	var pocket_steps := [0]
	for pair in [[_left, 0.0, left_x], [_right, w / 2.0, right_x]]:
		var half : Control = pair[0]
		var pocket = half.get_node_or_null("Pocket") if half != null else null
		if pocket == null:
			continue
		pocket.set_meta("name", _side_attack_name(half == _left))
		var etch = pocket.get_node_or_null("Etch")
		var set_open := func(v : bool):
			if is_instance_valid(pocket):
				pocket.set_meta("open", v)
				if etch != null and is_instance_valid(etch):
					etch.queue_redraw()
		# (its wording changes while it is out of sight)
		if up:
			_pocket_step(pocket_steps).tween_callback(set_open.bind(true))
		if up:
			_pocket_step(pocket_steps).tween_property(pocket, "position:x", float(pair[1]) - float(pair[2]), POCKET_IN_TIME)
		# (closing: already slid back onto its half above, it rides in with it)
	for c in _striking().get_children():
		if c.has_meta("ex_hidden"):
			continue
		# The cards ride out with their halves, on just past the screen edge, and back in when the
		# plate closes.
		if up and not c.has_meta("plate_home_x"):
			c.set_meta("plate_home_x", c.card_features.position.x)
		var home : float = float(c.get_meta("plate_home_x", c.card_features.position.x))
		var x : float = home
		if up:
			# (the same distance as its half, in the same tween: they move together)
			x = home - _half_travel() if home < w / 2.0 else home + _half_travel()
			var hw : float = CARD_W * c.card_features.scale.x / 2.0
			x = minf(x, -hw - 10.0) if home < w / 2.0 else maxf(x, w + hw + 10.0) # (always right off)
		else:
			c.remove_meta("plate_home_x")
		for f in [c.card_features, c.focus_feature]:
			_slide_tween.tween_property(f, "position:x", x, SLIDE_TIME)
		# While the plate is shut for a look during a choice, taps go to the plate (a tap on a card
		# shows it large there), not to the cards.
		c._set_preview_input_ignored(not up and _peek)

# The tabs (made once per strike): brushed metal, the strike card's picture inset in it.
# The pocket tween, set up for its next step: the first step follows the wait, the rest run
# alongside it (`count` is a one-element array, counting the steps added).
func _pocket_step(count : Array) -> Tween:
	count[0] += 1
	if count[0] == 1:
		return _pocket_tween
	return _pocket_tween.parallel()

func _on_plate_input(ev : InputEvent) -> void:
	var mb := ev as InputEventMouseButton
	if mb == null or mb.button_index != MOUSE_BUTTON_LEFT or mb.pressed:
		return
	if not _active or not _plate_ready or plate == null:
		return
	if _up:
		_peek = true # a tab tapped: shut the plate to look at the cards
		_manual = false
		return
	if _peek:
		var pos : Vector2 = plate.get_global_mouse_position()
		for c in _striking().get_children():
			if c.has_meta("ex_hidden") or not c.visible:
				continue
			var sc : Vector2 = c.card_features.global_scale
			var r := Rect2(c.card_features.global_position - Vector2(CARD_W, CARD_H) * sc / 2.0, Vector2(CARD_W, CARD_H) * sc)
			if r.has_point(pos):
				phone.show_popout_preview(c.card_id, c)
				return
		# (the pocket's "OPEN" opens it again: _on_pocket_input)

# ---- The pockets: the cards sit in the plate like papers in a school folder ----------------------
# Each half carries a metal pocket along its bottom, from the screen edge to the middle, over the
# bottom of its strike card (well below the card's boost section): a rectangle whose inner edge is
# cut on a slope, from about 3/4 of the way in down to the bottom inner corner. It's brushed metal
# with screws like the plates, with "OPEN" and an arrow toward the screen edge etched into it;
# tapping it during a choice opens the plate (after a tab has closed it).
const POCKET_Z := 12 # over the strike cards (z 11), so they sit inside it
const POCKET_BOOST_TOP := 0.8 # the card's boost section starts at about this fraction of its height
const POCKET_HEIGHT := 0.5 # of the space from there to the plate's bottom

func _add_pocket(half : Control, is_left : bool) -> void:
	var hw : float = half.size.x
	var hh : float = half.size.y
	var ch : float = CARD_H * CardBase.phone_strike_scale.y
	var boost_top : float = hh / 2.0 - ch / 2.0 + ch * POCKET_BOOST_TOP
	var ph : float = (hh - boost_top) * POCKET_HEIGHT
	# (a strike card's badges stack up from the pocket's top edge: CardBase._bonus_badge_spot)
	CardBase.phone_badge_base_y = ((hh - ph) - hh / 2.0) / maxf(0.01, CardBase.phone_strike_scale.y) - 2.0
	var pocket := Control.new()
	pocket.name = "Pocket"
	pocket.position = Vector2(0.0, hh - ph)
	pocket.size = Vector2(hw, ph)
	pocket.z_as_relative = false
	pocket.z_index = POCKET_Z
	pocket.mouse_filter = Control.MOUSE_FILTER_STOP
	pocket.set_meta("left", is_left)
	# The pocket's own drawing is its outline; it clips its metal (and etching) to it.
	pocket.clip_children = CanvasItem.CLIP_CHILDREN_AND_DRAW
	pocket.draw.connect(func():
		pocket.draw_colored_polygon(_pocket_points(pocket.size.x, pocket.size.y, is_left), Color(0.36, 0.38, 0.44)))
	var fill : Control = load("res://scenes/game/metal_bar.gd").new()
	fill.brushed = true
	fill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	pocket.add_child(fill)
	fill.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	# A shade lighter than the plate, so it reads as a separate sheet laid on it.
	fill.set_colors(Color(0.72, 0.75, 0.8), Color(0.42, 0.44, 0.5))
	var etch := Control.new()
	etch.name = "Etch"
	etch.mouse_filter = Control.MOUSE_FILTER_IGNORE
	pocket.add_child(etch)
	etch.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	etch.draw.connect(func(): _draw_pocket(etch, is_left, pocket))
	pocket.gui_input.connect(_on_pocket_input)
	half.add_child(pocket)

# The pocket's outline: the outer side full height, the top straight for 3/4 of the width, then the
# inner edge slopes down to the bottom inner corner.
func _pocket_points(pw : float, ph : float, is_left : bool) -> PackedVector2Array:
	var cut := pw * 0.75
	if is_left:
		return PackedVector2Array([Vector2(0, 0), Vector2(cut, 0), Vector2(pw, ph), Vector2(0, ph)])
	return PackedVector2Array([Vector2(pw - cut, 0), Vector2(pw, 0), Vector2(pw, ph), Vector2(0, ph)])

# On top of the metal: a bright lip along the top and the slope, a dark edge, the screws, and the
# etched "OPEN" with its arrow.
func _draw_pocket(ci : Control, is_left : bool, pocket : Control = null) -> void:
	var pw : float = ci.size.x
	var ph : float = ci.size.y
	if pw <= 0.0 or ph <= 0.0:
		return
	var shape := _pocket_points(pw, ph, is_left)
	var lip := PackedVector2Array([shape[0], shape[1], shape[2]]) if is_left else PackedVector2Array([shape[3], shape[0], shape[1]])
	ci.draw_polyline(lip, Color(0.18, 0.19, 0.22), 3.0, true)
	ci.draw_polyline(lip, Color(1, 1, 1, 0.7), 1.2, true)
	# Screws: two at the outer end, one near the start of the slope, one by the bottom inner point.
	var r := minf(5.0, ph * 0.14)
	var inset := r + 5.0
	var cut := pw * 0.75
	var pts : Array
	if is_left:
		pts = [Vector2(inset, inset), Vector2(inset, ph - inset), Vector2(cut - inset * 1.6, inset),
				Vector2(pw - (pw - cut) * (inset / ph) - inset * 2.6, ph - inset)]
	else:
		pts = [Vector2(pw - inset, inset), Vector2(pw - inset, ph - inset), Vector2(pw - cut + inset * 1.6, inset),
				Vector2((pw - cut) * (inset / ph) + inset * 2.6, ph - inset)]
	var angles := [0.5, 2.2, 1.1, 2.9]
	for k in range(pts.size()):
		_draw_screw(ci, pts[k], r, angles[k])
	# Closed: "OPEN" and an arrow toward the screen edge, etched (dark, with a light lip below),
	# centered in the straight part. Open: the attack name in capitals, with a small arrow pointing
	# in at the outer edge.
	var f : Font = ThemeDB.fallback_font
	var fs := int(clampf(ph * 0.5, 12.0, 30.0))
	if pocket != null and bool(pocket.get_meta("open", false)):
		_draw_pocket_name(ci, is_left, str(pocket.get_meta("name", "")).to_upper(), f, fs, pw, ph, cut, inset)
		return
	# Same layout as the name pocket: a triangle at the outer edge (here pointing out, toward the
	# screen edge), with "OPEN" centered between it and the screw by the slope.
	var txt := "OPEN"
	var cy := ph * 0.5
	var aw := ph * 0.3
	var hy := ph * 0.16
	var ax : float = inset * 2.0 if is_left else pw - inset * 2.0 # (clear of the outer screws)
	var tip := Vector2(ax, cy)
	var base_x : float = ax + aw if is_left else ax - aw
	var x_from : float = (ax + aw + 8.0) if is_left else (pw - cut + inset * 2.6)
	var x_to : float = (cut - inset * 2.6) if is_left else (ax - aw - 8.0)
	var room := maxf(x_to - x_from, 10.0)
	while fs > 10 and f.get_string_size(txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x > room:
		fs -= 1
	var tw := f.get_string_size(txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
	var tx := x_from + maxf(0.0, (room - tw) / 2.0)
	var base_y := cy + (f.get_ascent(fs) - f.get_descent(fs)) / 2.0
	for pass_i in range(2):
		var off := Vector2(0, 1.2) if pass_i == 0 else Vector2.ZERO
		var col := Color(1, 1, 1, 0.55) if pass_i == 0 else Color(0.16, 0.17, 0.21)
		ci.draw_colored_polygon(PackedVector2Array([tip + off, Vector2(base_x, cy - hy) + off, Vector2(base_x, cy + hy) + off]), col)
		ci.draw_string(f, Vector2(tx, base_y) + off, txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, col)

func _draw_pocket_name(ci : Control, is_left : bool, txt : String, f : Font, fs0 : int,
		pw : float, ph : float, cut : float, inset : float) -> void:
	var cy := ph * 0.5
	# The arrow at the outer edge, pointing in.
	var aw := ph * 0.3
	var hy := ph * 0.16
	var ax : float = inset * 2.0 if is_left else pw - inset * 2.0 # (clear of the outer screws)
	var tip := Vector2(ax + aw, cy) if is_left else Vector2(ax - aw, cy)
	var base_x : float = ax
	# The name: between the arrow and the screw by the slope, shrunk to fit on one line.
	var x_from : float = (ax + aw + 8.0) if is_left else (pw - cut + inset * 2.6)
	var x_to : float = (cut - inset * 2.6) if is_left else (ax - aw - 8.0)
	var room := maxf(x_to - x_from, 10.0)
	# One line if it fits at a readable size; otherwise two lines (split between words as evenly as
	# possible), each shrunk to fit.
	var lines : Array[String] = [txt]
	var fs := fs0
	while fs > 13 and f.get_string_size(txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x > room:
		fs -= 1
	if f.get_string_size(txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x > room:
		var words := txt.split(" ", false)
		var best := 1
		var best_w := INF
		for k in range(1, words.size()):
			var a1 := " ".join(words.slice(0, k))
			var a2 := " ".join(words.slice(k))
			var wmax := maxf(f.get_string_size(a1, HORIZONTAL_ALIGNMENT_LEFT, -1, 10).x, f.get_string_size(a2, HORIZONTAL_ALIGNMENT_LEFT, -1, 10).x)
			if wmax < best_w:
				best_w = wmax
				best = k
		if words.size() > 1:
			lines = [" ".join(words.slice(0, best)), " ".join(words.slice(best))]
		fs = mini(fs0, int((ph - 8.0) / 2.0 / 1.2))
		for ln in lines:
			while fs > 8 and f.get_string_size(ln, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x > room:
				fs -= 1
	var lh := f.get_height(fs)
	var top_y := cy - lh * lines.size() / 2.0
	for pass_i in range(2):
		var off := Vector2(0, 1.2) if pass_i == 0 else Vector2.ZERO
		var col := Color(1, 1, 1, 0.55) if pass_i == 0 else Color(0.16, 0.17, 0.21)
		ci.draw_colored_polygon(PackedVector2Array([tip + off, Vector2(base_x, cy - hy) + off, Vector2(base_x, cy + hy) + off]), col)
		for li in range(lines.size()):
			var ln : String = lines[li]
			var tw := f.get_string_size(ln, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
			var tx := x_from + maxf(0.0, (room - tw) / 2.0)
			var by := top_y + lh * li + f.get_ascent(fs)
			ci.draw_string(f, Vector2(tx, by) + off, ln, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, col)

# The attack name(s) of a side's strike card(s), joined.
func _side_attack_name(player_side : bool) -> String:
	var names : Array[String] = []
	for c in _striking().get_children():
		if c.has_meta("ex_hidden") or _is_player_card(c) != player_side:
			continue
		var n := str(c.card_attack_name) if c.card_attack_name != null else ""
		if n != "" and not n in names:
			names.append(n)
	return " / ".join(names)

# A screw head like the plates' (metal_bar.gd).
func _draw_screw(ci : CanvasItem, c : Vector2, r : float, ang : float) -> void:
	ci.draw_circle(c + Vector2(0.8, 1.0), r + 0.8, Color(0, 0, 0, 0.45))
	ci.draw_circle(c, r + 0.5, Color(0.18, 0.19, 0.22))
	ci.draw_circle(c, r, Color(0.66, 0.68, 0.73))
	ci.draw_circle(c - Vector2(0.9, 0.9), r * 0.55, Color(0.88, 0.90, 0.94))
	var d := Vector2(cos(ang), sin(ang)) * (r - 0.6)
	ci.draw_line(c - d, c + d, Color(0.22, 0.23, 0.27), 1.4)

func _on_pocket_input(ev : InputEvent) -> void:
	var mb := ev as InputEventMouseButton
	if mb == null or mb.button_index != MOUSE_BUTTON_LEFT or mb.pressed:
		return
	if not _active or not _plate_ready or plate == null:
		return
	if _up:
		_peek = true # the plate is open: shut it to look at the cards
		_manual = false
	else:
		# Opens the plate: again after a look (a pick still waiting, or held open), or because you
		# asked (any time during the strike, e.g. to see your hand while choosing gauge).
		_peek = false
		if not (_hand_pick() or _held):
			_manual = true

# ---- End of the strike ---------------------------------------------------------------

# Game.reparent_to_zone: a strike card is being sent to a gauge / discard / sealed /
# overdrive area. That happens before the end-of-strike event, so the plate opens now.
func strike_card_sent_away() -> void:
	if _active and _plate_ready and plate != null:
		end_strike()

var ended_at_ms : int = -100000 # (when the last strike ended: its cards resolving afterwards slide off)

func end_strike() -> void:
	ended_at_ms = Time.get_ticks_msec()
	hide_faceup_eye()
	_strike_announced = false
	_clear_stars()
	_finale_started = false # (mini stars from here on, e.g. an Infusion paid to strike, are for the next one)
	phone.strike_cleanup_started()
	_show_ex_cards() # (they are shown again as they head for the discard pile)
	_dismiss_banner()
	for c in _striking().get_children():
		_unpark(c)
	if not _active:
		return
	_active = false
	_plate_ready = false
	_zones_to_plate(false)
	if _slide_tween != null and _slide_tween.is_valid():
		_slide_tween.kill()
	_striking().position.y = 0.0
	_up = false
	_peek = false
	_held = false
	_manual = false
	_effect_open = false
	_pick_was = false
	for c in _striking().get_children():
		c.modulate.a = 1.0
		c._set_preview_input_ignored(false)
		if c.has_meta("plate_home_x"):
			c.remove_meta("plate_home_x")
	if plate == null:
		_break_until = 0.0
		_reset_z_later(1.5)
		return
	# The plate opens as the cards head for their gauge / discard areas.
	_do_open()

# The two halves split and slide open, revealing the hand area.
func _do_open() -> void:
	_pending_open = false
	if plate == null:
		_break_until = 0.0
		return
	var p : Control = plate
	var l : Control = _left
	var r : Control = _right
	plate = null
	_left = null
	_right = null
	_break_until = _now() + OPEN_TIME + 0.15
	for half in [l, r]:
		half.mouse_filter = Control.MOUSE_FILTER_IGNORE
	# While it opens, the plate is drawn over the other cards heading for their areas (boosts
	# going to the discard pile...), with this strike's own cards still riding on top of it.
	p.z_index = CardBase.PHONE_ZONE_FLIGHT_Z + 1
	var riding : Array = []
	for c in _striking().get_children():
		if c is CardBase and (c.z_as_relative or c.z_index <= p.z_index):
			riding.append([c, c.z_as_relative, c.z_index])
			c.z_as_relative = false
			c.z_index = p.z_index + 1
	# (once the plate is gone, back to their own flight drawing order)
	get_tree().create_timer(OPEN_TIME + 0.05).timeout.connect(func():
		for ride in riding:
			var rc = ride[0]
			if is_instance_valid(rc) and not rc.z_as_relative and rc.z_index == CardBase.PHONE_ZONE_FLIGHT_Z + 2:
				if rc.state == CardBase.CardState.CardState_Discarding:
					rc.z_index = CardBase.PHONE_ZONE_FLIGHT_Z # (still flying: lands as usual)
				else:
					rc.z_as_relative = ride[1]
					rc.z_index = ride[2])
	var w : float = phone.W
	var t := p.create_tween().set_parallel(true)
	# (linear, like the strike cards leaving with them: PhoneLayout._on_card_zone_flight)
	t.tween_property(l, "position:x", l.position.x - _half_travel(), OPEN_TIME).set_trans(Tween.TRANS_LINEAR)
	t.tween_property(r, "position:x", r.position.x + _half_travel(), OPEN_TIME).set_trans(Tween.TRANS_LINEAR)
	t.tween_property(p, "position:y", phone.hand_y, 0.2)
	t.chain().tween_callback(p.queue_free)
	# (the cards are still flying to their areas: keep them above the board a while)
	_reset_z_later(1.5)

func _reset_z_later(delay : float) -> void:
	var token := _z_token
	var t := create_tween()
	t.tween_interval(delay)
	t.tween_callback(func():
		if token == _z_token and not _active:
			_striking().z_index = 0
			_set_discard_z(0))
