# This is the main game engine.
#
# Actions from either player are sent to this script via game_wrapper.gd.
# The wrapper protects the engine from having to care whether player inputs
# are from the local player, from a remote player, or were generated
# by the AI and then sent to game_wrapper.gd.

class_name LocalGame
extends Node2D

const NullNamedCard = "_"

# Zsolt normal passive: advance/retreat/pass choice (defined once, 3 usages)


# Conditions that shouldn't change during a strike
const StrikeStaticConditions = [
	"is_critical", "is_not_critical",
	"is_infused", "is_not_infused",
	"was_hit",
	"initiated_strike", "not_initiated_strike",
	"exceeded", "not_exceeded",
	"opponent_exceeded", "opponent_not_exceeded",
	"buddy_in_play",
	"boost_caused_start_of_turn_strike",
	"used_character_bonus",
	"used_character_action",
	"hit_opponent",
	"opponent_stunned",
	"initiated_face_up",
	"stunned", "not_stunned",
	"initiated_after_moving",
	"was_wild_swing",
	"last_turn_was_strike",
	"speed_greater_than",
	"is_special_or_ultra_attack", "is_normal_attack", "is_special_attack", "is_buddy_special_or_ultra_attack",
	"discarded_matches_attack_speed",
	"canceled_this_turn",
]

var event_queue = []

func get_latest_events() -> Array:
	var events = event_queue
	event_queue = []
	return events

var card_db : CardDatabase
var all_cards : Array = []
var game_over : bool = false
var game_over_winning_player : Player = null
var active_strike : Strike = null
var active_character_action : bool = false
var active_bonus_turn_action : bool = false
var active_exceed : bool = false
var active_overdrive : bool = false
var overdrive_boost_paused : bool = false
var active_prepare : bool = false
var active_overdrive_boost_top_discard_on_cleanup : bool = false
var active_change_cards : bool = false
var active_special_draw_effect : bool = false
var active_post_action_effect : bool = false
var active_start_of_turn_effects : bool = false
var active_end_of_turn_effects : bool = false
var _last_effect_source_player_id : int = -1
# Snapshot of the effect choice currently being resolved, so a cancellable
# sub-decision can put the player back on the exact choice they came from.
var _effect_choice_undo = {}
var _tournelouse_transform_bonus_undo = {}
var _exceeded_wonderland_active = false
var remaining_overdrive_effects = []
var queued_effect_chain = {
	"effect": null,
	"chain": null,
}
var remaining_start_of_turn_effects = []
var remaining_end_of_turn_effects = []
var prepare_effects_resolved : int = 0
var post_action_effects_resolved : int = 0
var post_action_interruption : bool = false
var resolving_boost_before_queue : bool = false

var decision_info : DecisionInfo = DecisionInfo.new()
var active_boost : Boost = null
var preparing_boost_info : Dictionary = {}
var active_spend_to_repeat_effect_info : Dictionary = {}

var game_state : Enums.GameState = Enums.GameState.GameState_NotStarted

var full_combat_log : Array = []

var image_loader : CardImageLoader
func _init(card_image_loader):
	image_loader = card_image_loader

func get_combat_log(log_type_filters):
	var filtered_log = full_combat_log.filter(func (item): return item['log_type'] in log_type_filters)
	var log_strings = filtered_log.map(_full_log_item_to_string)
	return "\n".join(log_strings)

func get_message_history() -> Array:
	return []

func _full_log_item_to_string(log_item):
	var log_type = log_item['log_type']
	var log_player = log_item['log_player']
	var message = log_item['message']
	var prefix = ""

	var prefix_symbol = ""
	if log_type == Enums.LogType.LogType_Default:
		prefix_symbol += "**"
	if log_type == Enums.LogType.LogType_Action:
		prefix_symbol += "*"

	if log_player != null:
		if log_player == player:
			prefix += "[color={_player_color}]"
		if log_player == opponent:
			prefix += "[color={_opponent_color}]"
		prefix += "%s%s[/color] " % [prefix_symbol, log_player.name]
	else:
		prefix = prefix_symbol
	return prefix + message

func _log_card_name(card_name):
	return "[color={_card_color}]%s[/color]" % card_name

func _append_log_full(log_type : Enums.LogType, log_player : Player, message : String):
	full_combat_log.append({
		'log_type': log_type,
		'log_player': log_player,
		'message': message
	})

func _card_list_to_string(cards):
	if len(cards) > 0:
		var card_names = card_db.get_card_name(cards[0].id)
		for i in range(1, cards.size()):
			card_names += ", " + card_db.get_card_name(cards[i].id)
		return card_names
	return ""

func _get_boost_and_card_name(card):
	if card == null:
		return _log_card_name("a card")
	var card_name = card.definition['display_name']
	var facedown = card.definition['boost'].get("facedown")
	var boost_name = card.definition['boost']['display_name']
	if facedown:
		return _log_card_name("a facedown card")
	else:
		return _log_card_name("%s (%s)" % [boost_name, card_name])

func teardown():
	card_db.teardown()
	card_db.free()
	image_loader.free()
	decision_info.free()

func change_game_state(new_state : Enums.GameState):
	if game_state != Enums.GameState.GameState_GameOver:
		printlog("game_state update from %s to %s" % [Enums.GameState.keys()[game_state], Enums.GameState.keys()[new_state]])
		game_state = new_state
	else:
		_append_log_full(Enums.LogType.LogType_Default, game_over_winning_player, " wins! GAME OVER")

func get_game_state() -> Enums.GameState:
	return game_state

func has_active_strike() -> bool:
	return active_strike != null

func get_decision_info() -> DecisionInfo:
	return decision_info

func printlog(text):
	if GlobalSettings.is_logging_enabled():
		print(text)

func is_number(test_value):
	return test_value is int or test_value is float

func create_event(
	event_type : Enums.EventType,
	event_player : Enums.PlayerId,
	num : int,
	reason: String = "",
	extra_info = null,
	extra_info2 = null,
	extra_info3 = null
):
	var card_name = card_db.get_card_name(num)
	var playerstr = "Player"
	if event_player == Enums.PlayerId.PlayerId_Opponent:
		playerstr = "Opponent"
	printlog("Event %s %s %d (card=%s)" % [Enums.EventType.keys()[event_type], playerstr, num, card_name])
	var new_event = {
		"event_name": Enums.EventType.keys()[event_type],
		"event_type": event_type,
		"event_player": event_player,
		"number": num,
		"reason": reason,
		"extra_info": extra_info,
		"extra_info2": extra_info2,
		"extra_info3": extra_info3,
	}
	event_queue.append(new_event)

func trigger_game_over(event_player : Enums.PlayerId, reason : Enums.GameOverReason):
	create_event(Enums.EventType.EventType_GameOver, event_player, reason)
	game_over = true
	game_over_winning_player = _get_player(get_other_player(event_player))
	change_game_state(Enums.GameState.GameState_GameOver)

enum StrikeState {
	StrikeState_None,
	StrikeState_Initiator_SetEffects,
	StrikeState_Defender_SetFirst,
	StrikeState_Defender_SetEffects,
	StrikeState_Initiator_RevealEffects,
	StrikeState_Defender_RevealEffects,
	StrikeState_Initiator_PayCosts,
	StrikeState_Defender_PayCosts,
	StrikeState_DuringStrikeBonuses,
	StrikeState_Card1_Activation,
	StrikeState_Card1_Before,
	StrikeState_Card1_DetermineHit,
	StrikeState_Card1_Hit,
	StrikeState_Card1_Hit_Response,
	StrikeState_Card1_ApplyDamage,
	StrikeState_Card1_After,
	StrikeState_Card2_Activation,
	StrikeState_Card2_Before,
	StrikeState_Card2_DetermineHit,
	StrikeState_Card2_Hit,
	StrikeState_Card2_Hit_Response,
	StrikeState_Card2_ApplyDamage,
	StrikeState_Card2_After,
	StrikeState_Cleanup,
	StrikeState_Cleanup_Player1Effects,
	StrikeState_Cleanup_Player1EffectsComplete,
	StrikeState_Cleanup_Player2Effects,
	StrikeState_EndOfStrike,
	StrikeState_EndOfStrike_Player1Effects,
	StrikeState_EndOfStrike_Player1EffectsComplete,
	StrikeState_EndOfStrike_Player2Effects,
	StrikeState_Cleanup_Complete,
	StrikeState_AttackDiscarded_Player1Effects,
	StrikeState_AttackDiscarded_Player1EffectsComplete,
	StrikeState_AttackDiscarded_Player2Effects,
	StrikeState_Cleanup_Finalize
}

func get_current_strike_timing():
	if active_strike:
		if active_strike.extra_attack_in_progress:
			# Implement this later if we really need it or it makes sense.
			# Potentially needs to return the current timing of the main strike.
			assert(false)
			return "extra attack not implemented"
		else:
			match active_strike.strike_state:
				StrikeState.StrikeState_Initiator_SetEffects, StrikeState.StrikeState_Defender_SetFirst, StrikeState.StrikeState_Defender_SetEffects:
					return "set_strike"
				StrikeState.StrikeState_DuringStrikeBonuses:
					return "during_strike"
				StrikeState.StrikeState_Card1_Before, StrikeState.StrikeState_Card2_Before:
					return "before"
				StrikeState.StrikeState_Card1_Hit, StrikeState.StrikeState_Card2_Hit:
					return "hit"
				StrikeState.StrikeState_Card1_After, StrikeState.StrikeState_Card2_After:
					return "after"
				StrikeState.StrikeState_Cleanup, StrikeState.StrikeState_Cleanup_Player1Effects, StrikeState.StrikeState_Cleanup_Player2Effects, StrikeState.StrikeState_AttackDiscarded_Player1Effects, StrikeState.StrikeState_AttackDiscarded_Player2Effects:
					return "cleanup"
				_:
					return "other"
	return "no active strike"

func get_current_strike_timing_player_id():
	if active_strike:
		if active_strike.extra_attack_in_progress:
			# Implement this later if we really need it or it makes sense.
			assert(false)
			return active_strike.extra_attack_data.extra_attack_player.my_id
		else:
			match active_strike.strike_state:
				StrikeState.StrikeState_Initiator_SetEffects:
					return active_strike.initiator.my_id
				StrikeState.StrikeState_Defender_SetFirst, StrikeState.StrikeState_Defender_SetEffects:
					return active_strike.defender.my_id
				StrikeState.StrikeState_DuringStrikeBonuses:
					assert(false, "Unexpected call to get_current_strike_timing_player_id, investigate further.")
					return active_strike.initiator.my_id
				StrikeState.StrikeState_Card1_Before, StrikeState.StrikeState_Card1_Hit, StrikeState.StrikeState_Card1_After:
					return active_strike.get_player(1).my_id
				StrikeState.StrikeState_Card2_Before, StrikeState.StrikeState_Card2_Hit, StrikeState.StrikeState_Card2_After:
					return active_strike.get_player(2).my_id
				StrikeState.StrikeState_Cleanup_Player1Effects, StrikeState.StrikeState_AttackDiscarded_Player1Effects:
					return active_strike.initiator.my_id
				StrikeState.StrikeState_Cleanup_Player2Effects, StrikeState.StrikeState_AttackDiscarded_Player2Effects:
					return active_strike.defender.my_id
				_:
					assert(false, "Unexpected call to get_current_strike_timing_player_id, investigate further.")
					return active_strike.get_player(1).my_id
	# If no active strike, assume it is current active player.
	return active_turn_player

enum ExtraAttackState {
	ExtraAttackState_None,
	ExtraAttackState_PayCosts,
	ExtraAttackState_DuringStrikeBonuses,
	ExtraAttackState_Activation,
	ExtraAttackState_Before,
	ExtraAttackState_DetermineHit,
	ExtraAttackState_Hit,
	ExtraAttackState_Hit_Response,
	ExtraAttackState_Hit_ApplyDamage,
	ExtraAttackState_After,
	ExtraAttackState_Cleanup,
	ExtraAttackState_CleanupEffects,
	ExtraAttackState_Complete,
}

class ExtraAttackData:
	var extra_attack_in_progress = false
	var extra_attack_card : GameCard = null
	var extra_attack_player : Player = null
	var extra_attack_previous_attack_power_bonus = 0
	var extra_attack_previous_attack_speed_bonus = 0
	var extra_attack_previous_attack_range_effects = []
	var extra_attack_state = ExtraAttackState.ExtraAttackState_None
	var extra_attack_hit = false
	var extra_attack_hit_response_state = {}
	var extra_attack_remaining_effects = []
	var extra_attack_parent = null
	var extra_attack_always_miss = false
	var extra_attack_always_go_to_gauge = false
	var zsolt_max_damage_1 = false
	var zsolt_extra_transform = false

	func reset():
		extra_attack_in_progress = false
		extra_attack_card = null
		extra_attack_player = null
		extra_attack_previous_attack_power_bonus = 0
		extra_attack_previous_attack_speed_bonus = 0
		extra_attack_previous_attack_range_effects = []
		extra_attack_state = ExtraAttackState.ExtraAttackState_None
		extra_attack_hit = false
		extra_attack_remaining_effects = []
		extra_attack_parent = null
		extra_attack_always_miss = false
		extra_attack_always_go_to_gauge = false
		zsolt_max_damage_1 = false
		zsolt_extra_transform = false

class Strike:
	var initiator : Player
	var defender : Player
	var initiator_card : GameCard = null
	var initiator_ex_card : GameCard = null
	var defender_card : GameCard = null
	var defender_ex_card : GameCard = null
	var initiator_first : bool
	var initiator_wild_strike : bool = false
	var initiator_set_from_gauge : bool = false
	var initiator_set_from_stored_zone : bool = false
	var initiator_set_from_boosts : bool = false
	var initiator_set_from_boost_space : int = -1
	var initiator_set_face_up : bool = false
	var defender_set_face_up : bool = false
	var defender_wild_strike : bool = false
	var defender_set_from_boosts : bool = false
	var defender_set_from_stored_zone : bool = false
	var defender_set_from_boost_space : int = -1
	var strike_state
	var hit_response_state : Dictionary = {}
	var starting_distance : int = -1
	var in_setup : bool = true
	var waiting_for_reading_response : bool = false
	var opponent_sets_first : bool = false
	var remaining_effect_list : Array = []
	var effects_resolved_in_timing : int = 0
	var player1_hit : bool = false
	var player1_stunned : bool = false
	var player2_hit : bool = false
	var player2_stunned : bool = false
	var initiator_damage_taken = 0
	var defender_damage_taken = 0
	var remaining_forced_boosts = 0
	var remaining_forced_boosts_source = ""
	var remaining_forced_boosts_player_id = Enums.PlayerId.PlayerId_Player
	var remaining_forced_boosts_sustaining = false
	var cards_in_play: Array[GameCard] = []
	var deferred_extra_attack_cards: Array[Dictionary] = []
	var attack_discarded_effects : Dictionary = {}
	var when_hit_effects_processed = []
	var queued_stop_on_space_boosts = []
	var cards_discarded_this_strike = 0
	var strike_ended_early = false

	var extra_attack_in_progress = false
	var extra_attack_data : ExtraAttackData = ExtraAttackData.new()

	func get_card(num : int):
		if initiator_first:
			if num == 1: return initiator_card
			return defender_card
		else:
			if num == 1: return defender_card
			return initiator_card

	func get_player(num : int):
		if initiator_first:
			if num == 1: return initiator
			return defender
		else:
			if num == 1: return defender
			return initiator

	func get_player_card(performing_player : Player) -> GameCard:
		if extra_attack_in_progress and performing_player == extra_attack_data.extra_attack_player:
			return extra_attack_data.extra_attack_card

		if performing_player == initiator:
			return initiator_card
		return defender_card

	func get_player_ex_card(performing_player : Player) -> GameCard:
		if extra_attack_in_progress and performing_player == extra_attack_data.extra_attack_player:
			return null

		if performing_player == initiator:
			return initiator_ex_card
		return defender_ex_card

	func get_player_wild_strike(performing_player : Player) -> bool:
		if extra_attack_in_progress and performing_player == extra_attack_data.extra_attack_player:
			return false

		if performing_player == initiator:
			return initiator_wild_strike
		return defender_wild_strike

	func get_player_strike_from_gauge(performing_player : Player) -> bool:
		if extra_attack_in_progress and performing_player == extra_attack_data.extra_attack_player:
			return false

		if performing_player == defender:
			return false
		# ensure that the strike from gauge wasn't invalidated
		return initiator_set_from_gauge and not initiator_wild_strike

	func get_player_set_from_boosts(performing_player : Player) -> bool:
		if extra_attack_in_progress and performing_player == extra_attack_data.extra_attack_player:
			return false

		# ensure that the strike from boosts wasn't invalidated
		if performing_player == initiator:
			return initiator_set_from_boosts and not initiator_wild_strike
		return defender_set_from_boosts and not defender_wild_strike

	func is_player_stunned(question_player : Player) -> bool:
		if get_player(1) == question_player:
			return player1_stunned
		return player2_stunned

	func set_player_stunned(stunned_player : Player):
		if get_player(1) == stunned_player:
			player1_stunned = true
		else:
			player2_stunned = true

	func did_player_hit_opponent(check_player : Player):
		if get_player(1) == check_player:
			return player1_hit
		return player2_hit

	func add_damage_taken(performing_player : Player, damage : int) -> void:
		if performing_player == initiator:
			initiator_damage_taken += damage
		else:
			defender_damage_taken += damage

	func get_damage_taken(performing_player : Player) -> int:
		if performing_player == initiator:
			return initiator_damage_taken
		return defender_damage_taken

	func will_be_ex(performing_player : Player) -> bool:
		if extra_attack_in_progress and performing_player == extra_attack_data.extra_attack_player:
			return false
		if performing_player.strike_stat_boosts.attack_copy_gauge_or_transform_becomes_ex:
			var player_card = get_player_card(performing_player)
			if performing_player.has_card_name_in_zone(player_card, "transform"):
				return true
			# Minato-style characters check their sealed area for the copy; all
			# other characters check gauge (e.g. Remiliss' Sequence transform).
			if performing_player.deck_def.get("has_sealed_area", false):
				if performing_player.has_card_name_in_zone(player_card, "sealed"):
					return true
			else:
				if performing_player.has_card_name_in_zone(player_card, "gauge"):
					return true

		for boost_card in performing_player.continuous_boosts:
			var effects = boost_card.definition['boost']['effects']
			for effect in effects:
				if effect['timing'] == 'during_strike' and effect['effect_type'] == StrikeEffects.AttackIsEx:
					return true
		if performing_player.strike_stat_boosts.is_ex:
			return true
		if performing_player == initiator:
			return initiator_ex_card != null
		else:
			return defender_ex_card != null

class Boost:
	var playing_player : Player
	var card : GameCard
	var boosted_from_gauge = false
	var effects_resolved = 0
	var action_after_boost = false
	var strike_after_boost = false
	var strike_after_boost_opponent_first = false
	var strike_after_boost_auto_strike = false
	var discard_on_cleanup = false
	var shuffle_discard_on_cleanup = false
	var discarded_already = false
	var seal_on_cleanup = false
	var cancel_resolved = false
	var checked_counter = false
	var counters_resolved = 0
	var boost_negated = false
	var allow_cancel_after_negate = false
	var cleanup_to_gauge_card_ids = []
	var cleanup_to_hand_card_ids = []
	var parent_boost = null
	var queued_boosts = []
	var strike_after_boost_stored_id = null
	# Set when an attack in play is converted to a boost (boost_this_then_sustain)
	# and must first give the opponent a chance to counter it.
	var strike_card_conversion_effect = null
	var strike_card_conversion_resume_strike = false


var player : Player
var opponent : Player

var active_turn_player : Enums.PlayerId
var next_turn_player : Enums.PlayerId

var strike_happened_this_turn : bool = false
var last_turn_was_strike : bool = false
var minato_pre_strike_context : Dictionary = {}

func get_active_player() -> Enums.PlayerId:
	return active_turn_player

func get_priority_player() -> Enums.PlayerId:
	match game_state:
		Enums.GameState.GameState_PickAction, Enums.GameState.GameState_DiscardDownToMax:
			return active_turn_player
		Enums.GameState.GameState_PlayerDecision, Enums.GameState.GameState_WaitForStrike, \
		Enums.GameState.GameState_Strike_Opponent_Response, Enums.GameState.GameState_Strike_Opponent_Set_First:
			return decision_info.player
		_:
			# Any other states are internal processing.
			return active_turn_player

var random_number_generator : RandomNumberGenerator = RandomNumberGenerator.new()

func shuffle_array(arr) -> void:
	var n = arr.size()
	for i in range(n - 1, 0, -1):
		var j = get_random_int() % (i + 1)
		var temp = arr[j]
		arr[j] = arr[i]
		arr[i] = temp

func get_random_int() -> int:
	return random_number_generator.randi()

func get_random_int_range(from : int, to : int) -> int:
	return random_number_generator.randi_range(from, to)

func initialize_game(
	player_deck,
	opponent_deck,
	player_name : String,
	opponent_name : String,
	first_player : Enums.PlayerId,
	seed_value : int
):
	random_number_generator.seed = seed_value
	card_db = CardDatabase.new(image_loader)
	CardDataManager.load_deck_if_custom(player_deck)
	CardDataManager.load_deck_if_custom(opponent_deck)
	var player_card_id_start = 100
	var opponent_card_id_start = 200
	if first_player == Enums.PlayerId.PlayerId_Opponent:
		player_card_id_start = 200
		opponent_card_id_start = 100
	player = Player.new(Enums.PlayerId.PlayerId_Player,
		player_name,
		self,
		card_db,
		player_deck,
		player_card_id_start)
	opponent = Player.new(Enums.PlayerId.PlayerId_Opponent,
		opponent_name,
		self,
		card_db,
		opponent_deck,
		opponent_card_id_start)

	active_turn_player = first_player
	next_turn_player = get_other_player(first_player)
	var starting_player = _get_player(active_turn_player)
	var second_player = _get_player(next_turn_player)
	starting_player.arena_location = 3
	starting_player.starting_location = 3
	if (starting_player.set_starting_face_attack) && (starting_player.starting_face_attack_id != ""):
		handle_strike_effect(
			-1,
			{
				"effect_type": StrikeEffects.SetFaceAttack,
				"card_id": starting_player.starting_face_attack_id
			},
			starting_player)
	if starting_player.buddy_starting_offset != Enums.BuddyStartsOutOfArena:
		var buddy_space = 3 + starting_player.buddy_starting_offset
		starting_player.place_buddy(buddy_space,
			starting_player.buddy_starting_id, true)
	second_player.arena_location = 7
	second_player.starting_location = 7
	if (second_player.set_starting_face_attack) && (second_player.starting_face_attack_id != ""):
		handle_strike_effect(
			-1,
			{
				"effect_type": StrikeEffects.SetFaceAttack,
				"card_id": second_player.starting_face_attack_id
			},
			second_player)
	if second_player.buddy_starting_offset != Enums.BuddyStartsOutOfArena:
		var buddy_space = 7 - second_player.buddy_starting_offset
		second_player.place_buddy(buddy_space, second_player.buddy_starting_id, true)
	starting_player.initial_shuffle()
	second_player.initial_shuffle()

func draw_starting_hands_and_begin():
	var starting_player = _get_player(active_turn_player)
	var second_player = _get_player(next_turn_player)
	_append_log_full(Enums.LogType.LogType_Default, null,
		"Game Start - %s as %s (1st) vs %s as %s (2nd)" % [starting_player.name,
			starting_player.deck_def['display_name'], second_player.name,
			second_player.deck_def['display_name']])
	starting_player.draw(Enums.StartingHandFirstPlayer + starting_player.starting_hand_size_bonus)
	second_player.draw(Enums.StartingHandSecondPlayer + second_player.starting_hand_size_bonus)
	change_game_state(Enums.GameState.GameState_Mulligan)
	create_event(Enums.EventType.EventType_MulliganDecision, player.my_id, 0)
	return true

func _test_add_to_gauge(amount: int):
	for i in range(amount):
		player.draw(1)
		var card = player.hand[0]
		player.remove_card_from_hand(card.id, true, false)
		player.add_to_gauge(card)
	return true

func get_card_database() -> CardDatabase:
	return card_db

func get_player_name(player_id : Enums.PlayerId) -> String:
	if player_id == Enums.PlayerId.PlayerId_Player:
		return player.name
	return opponent.name

# TODO: This function is frequently called from outside and probably shouldn't
# start with an underscore.
func _get_player(player_id : Enums.PlayerId) -> Player:
	if player_id == Enums.PlayerId.PlayerId_Player:
		return player
	return opponent

func get_other_player(test_player : Enums.PlayerId) -> Enums.PlayerId:
	if test_player == Enums.PlayerId.PlayerId_Player:
		return Enums.PlayerId.PlayerId_Opponent
	return Enums.PlayerId.PlayerId_Player


func start_end_turn():
	active_end_of_turn_effects = true

	# Queue any end of turn character effects.
	var player_ending_turn = _get_player(active_turn_player)
	var effects = player_ending_turn.get_character_effects_at_timing("end_of_turn")
	for effect in effects:
		remaining_end_of_turn_effects.append(effect)

	# Queue any end of turn boost effects.
	var boost_list = player_ending_turn.get_continuous_boosts_and_transforms()
	for i in range(len(boost_list) - 1, -1, -1):
		var card = boost_list[i]
		for effect in card.definition['boost']['effects']:
			if effect['timing'] == "end_of_turn":
				if card.id in player_ending_turn.end_of_turn_boost_delay_card_ids:
					# This effect is delayed a turn, so remove it from the list and skip it for now.
					player_ending_turn.end_of_turn_boost_delay_card_ids.erase(card.id)
					continue
				effect['card_id'] = card.id
				remaining_end_of_turn_effects.append(effect)

	# Resolve anything still queued from the turn (e.g. Umina's Slipping Away after a strike
	# ended early) before end of turn effects. A decision here resumes via continue_end_turn.
	if queued_effect_chain["effect"]:
		do_queued_effects(player_ending_turn)
		if game_state == Enums.GameState.GameState_PlayerDecision:
			return

	return continue_end_turn()

func continue_end_turn():
	var player_ending_turn = _get_player(active_turn_player)
	change_game_state(Enums.GameState.GameState_Boost_Processing)
	while remaining_end_of_turn_effects.size() > 0:
		var effect = remaining_end_of_turn_effects[0]
		remaining_end_of_turn_effects.erase(effect)
		var card_id = -1
		if 'card_id' in effect:
			card_id = effect['card_id']
		do_effect_if_condition_met(player_ending_turn, card_id, effect, null)
		if game_state == Enums.GameState.GameState_PlayerDecision:
			# Player has a decision to make, so stop mid-effect resolve.
			break

	if game_state != Enums.GameState.GameState_PlayerDecision:
		active_end_of_turn_effects = false
		advance_to_next_turn()

func advance_to_next_turn():
	# Reset effect source tracking for new turn
	_last_effect_source_player_id = -1

	var player_ending_turn = _get_player(active_turn_player)
	var other_player = _get_player(get_other_player(active_turn_player))

	# Turn is over, reset state.
	player.did_end_of_turn_draw = false
	opponent.did_end_of_turn_draw = false
	player.did_strike_this_turn = false
	opponent.did_strike_this_turn = false
	player.canceled_this_turn = false
	opponent.canceled_this_turn = false
	player.do_not_cleanup_buddy_this_turn = false
	opponent.do_not_cleanup_buddy_this_turn = false
	player.cancel_blocked_this_turn = false
	opponent.cancel_blocked_this_turn = false
	player.pre_strike_movement = 0
	opponent.pre_strike_movement = 0
	player.used_character_action = false
	opponent.used_character_action = false
	player.used_character_action_details = []
	opponent.used_character_action_details = []
	player.used_character_bonus = false
	opponent.used_character_bonus = false
	player.start_of_turn_strike = false
	opponent.start_of_turn_strike = false
	player.total_force_spent_this_turn = 0
	opponent.total_force_spent_this_turn = 0
	player.force_spent_before_strike = 0
	opponent.force_spent_before_strike = 0
	player.gauge_spent_before_strike = 0
	opponent.gauge_spent_before_strike = 0
	player.gauge_spent_this_strike = 0
	opponent.gauge_spent_this_strike = 0
	player.gauge_cards_spent_this_strike = []
	opponent.gauge_cards_spent_this_strike = []
	player.moved_self_this_strike = false
	opponent.moved_self_this_strike = false
	player.moved_past_this_strike = false
	opponent.moved_past_this_strike = false
	player.spaces_moved_this_strike = 0
	opponent.spaces_moved_this_strike = 0
	player.spaces_forced_moved_this_strike = 0
	opponent.spaces_forced_moved_this_strike = 0
	player.spaces_moved_or_forced_this_strike = 0
	opponent.spaces_moved_or_forced_this_strike = 0
	player.cards_that_will_not_hit = []
	opponent.cards_that_will_not_hit = []
	player.cards_invalid_during_strike = []
	opponent.cards_invalid_during_strike = []
	player.plague_knight_discard_names = []
	opponent.plague_knight_discard_names = []
	player.strike_action_disabled = false
	opponent.strike_action_disabled = false
	player.checked_post_action_effects = false
	opponent.checked_post_action_effects = false
	player.spent_gauge_this_turn = false
	opponent.spent_gauge_this_turn = false
	player.infused = false
	opponent.infused = false

	# Update strike turn tracking
	last_turn_was_strike = strike_happened_this_turn
	strike_happened_this_turn = false

	# Figure out next turn's player.
	active_turn_player = next_turn_player
	next_turn_player = get_other_player(active_turn_player)

	# Handle any end of turn exceed.
	if player_ending_turn.exceed_at_end_of_turn:
		player_ending_turn.exceed()
		player_ending_turn.exceed_at_end_of_turn = false
	if other_player.exceed_at_end_of_turn:
		other_player.exceed()
		other_player.exceed_at_end_of_turn = false

	if game_over:
		change_game_state(Enums.GameState.GameState_GameOver)
	else:
		var starting_turn_player = _get_player(active_turn_player)
		if starting_turn_player.is_overdrive_active() and starting_turn_player.overdrive.size() > 0:
			# Do overdrive effect.
			var overdrive_effects = [{
				"overdrive_action": true,
				"effect_type": StrikeEffects.ChooseDiscard,
				"source": "overdrive",
				"limitation": "",
				"destination": "discard",
				"amount": 1,
				"amount_min": 1
			}]
			overdrive_effects.append(starting_turn_player.get_overdrive_effect())
			overdrive_effects.append({
				"condition": "overdrive_empty",
				"effect_type": StrikeEffects.EndOverdrive
			})
			active_overdrive = true
			remaining_overdrive_effects = overdrive_effects
			_append_log_full(Enums.LogType.LogType_Default, starting_turn_player, "'s Overdrive Effects!")
			do_remaining_overdrive(starting_turn_player)
		elif starting_turn_player.is_overdrive_active() and starting_turn_player.overdrive.size() == 0:
			# Overdrive is empty, so revert to normal.
			starting_turn_player.end_overdrive()
			start_begin_turn()
		else:
			start_begin_turn()

func start_begin_turn():
	active_start_of_turn_effects = true
	player.zsolt_extra_attack_count = 0
	player.zsolt_awaken_offered = false
	opponent.zsolt_extra_attack_count = 0
	opponent.zsolt_awaken_offered = false
	player.seal_force_bonus_tmp = 0
	player.minato_outrun_triggered_before_strike = false
	opponent.seal_force_bonus_tmp = 0
	opponent.minato_outrun_triggered_before_strike = false
	player.pooky_zols_target_id = -1
	player.used_once_per_turn_effects = {}
	opponent.pooky_zols_target_id = -1
	opponent.used_once_per_turn_effects = {}
	player.renea_boost_from_briefcase_used = false
	opponent.renea_boost_from_briefcase_used = false
	player.syrus_reckless_greed_used = false
	opponent.syrus_reckless_greed_used = false

	# Handle any start of turn boost effects.
	# Iterate in reverse as items can be removed.
	var starting_turn_player = _get_player(active_turn_player)
	# Minato exceed passive: seal all cards in the discard pile, then the next
	# attack gains +1 Power for each card sealed this way.
	if starting_turn_player != null and starting_turn_player.deck_flag("seal_discards_at_turn_start_when_exceeded") and starting_turn_player.exceeded:
		var minato_discards = starting_turn_player.discards
		if minato_discards != null and minato_discards.size() > 0:
			minato_discards = minato_discards.duplicate()
			var minato_sealed_count = 0
			for minato_card in minato_discards:
				if starting_turn_player.is_card_in_discards(minato_card.id):
					do_seal_effect(starting_turn_player, minato_card.id, "discard")
					minato_sealed_count += 1
			starting_turn_player.minato_seal_power_bonus += minato_sealed_count
			_append_log_full(Enums.LogType.LogType_Effect, starting_turn_player, "seals %s card(s) from their discard pile. Next attack gains +%s Power." % [minato_sealed_count, minato_sealed_count])
	# Umina exceed passive: look at top of deck, put into Dreamlands or discard.
	if starting_turn_player != null and starting_turn_player.deck_flag("dreamlands_config", null) != null and starting_turn_player.exceeded:
		handle_strike_effect(-1, {"effect_type": "umina_begin_turn_dreamlands"}, starting_turn_player)
	remaining_start_of_turn_effects = get_all_effects_for_timing("start_of_next_turn", starting_turn_player, null)
	return continue_begin_turn()

func continue_begin_turn():
	var starting_turn_player = _get_player(active_turn_player)
	var other_player = _get_player(get_other_player(starting_turn_player.my_id))
	if game_state != Enums.GameState.GameState_PlayerDecision:
		change_game_state(Enums.GameState.GameState_Boost_Processing)
	while remaining_start_of_turn_effects.size() > 0:
		var effect = remaining_start_of_turn_effects[0]
		remaining_start_of_turn_effects.erase(effect)

		var card_id = -1
		if 'card_id' in effect:
			card_id = effect['card_id']

		if effect['timing'] == "start_of_next_turn":
			do_effect_if_condition_met(starting_turn_player, card_id, effect, null)
		elif effect['timing'] == "opponent_start_of_next_turn":
			do_effect_if_condition_met(other_player, card_id, effect, null)
		else:
			assert(false, "Unexpected timing for start of turn effect")

		if game_state == Enums.GameState.GameState_PlayerDecision:
			# Player has a decision to make, so stop mid-effect resolve.
			break

	if game_state != Enums.GameState.GameState_PlayerDecision:
		# Resolve anything queued during start of turn (e.g. Umina's Slipping Away)
		# before the action phase. A decision here resumes this function afterwards.
		if queued_effect_chain["effect"]:
			do_queued_effects(starting_turn_player)
			if game_state == Enums.GameState.GameState_PlayerDecision:
				return

		active_start_of_turn_effects = false

		# Transition to the pick action state, the player can now make their action for the turn.
		_append_log_full(Enums.LogType.LogType_Default, starting_turn_player, "'s Turn Start!")
		# Reset per-turn passive flags
		starting_turn_player.eugenia_normal_passive_used_this_turn = false
		other_player.eugenia_normal_passive_used_this_turn = false
		change_game_state(Enums.GameState.GameState_PickAction)
		decision_info.clear()
		create_event(Enums.EventType.EventType_AdvanceTurn, active_turn_player, 0)

		# Check if the player has to do a forced action for their turn.
		if starting_turn_player.effect_on_turn_start:
			var effect = starting_turn_player.effect_on_turn_start
			starting_turn_player.effect_on_turn_start = null
			# Pretend this is a character action.
			# Currently, this either does a choice which results in bonus action and boosting something
			# or causes a strike to begin. So execution will resume in do_choice or do_strike as if this
			# was the appropriate action
			active_character_action = true
			active_bonus_turn_action = false
			set_player_action_processing_state()
			do_effect_if_condition_met(starting_turn_player, -1, effect, null)
			# This is not expected to do anything currently, but potentially does some future-proofing.
			continue_player_action_resolution(starting_turn_player)

func initialize_new_strike(performing_player : Player, opponent_sets_first : bool):
	active_strike = Strike.new()
	active_strike.effects_resolved_in_timing = 0

	strike_happened_this_turn = true

	active_strike.opponent_sets_first = opponent_sets_first
	if opponent_sets_first:
		active_strike.strike_state = StrikeState.StrikeState_Defender_SetFirst
	else:
		active_strike.strike_state = StrikeState.StrikeState_Initiator_SetEffects

	player.strike_stat_boosts.clear()
	opponent.strike_stat_boosts.clear()
	player.active_dynamic_strike_effects.clear()
	opponent.active_dynamic_strike_effects.clear()
	player.bonus_actions = 0
	opponent.bonus_actions = 0

	active_strike.starting_distance = player.distance_to_opponent()

	player.zsolt_battle_fugue_drew = false
	opponent.zsolt_battle_fugue_drew = false

	active_strike.initiator = performing_player
	active_strike.defender = _get_player(get_other_player(performing_player.my_id))

	performing_player.renea_facedown_revealed = false
	var renea_other_p = _get_player(get_other_player(performing_player.my_id))
	renea_other_p.renea_facedown_revealed = false

func _renea_reveal_facedown(renea_player : Player):
	if not renea_player.deck_flag("facedown_boosts_delay_effects"):
		return
	# Guard: already revealed in this strike via pre-strike path
	if renea_player.renea_facedown_revealed:
		return
	# Use pending order if set, otherwise collect only boosts with Now effects.
	var renea_fd_list = []
	var renea_from_pending = renea_player.renea_fd_pending.size() > 0
	if renea_player.renea_fd_pending.size() > 0:
		var renea_pending = renea_player.renea_fd_pending
		for renea_pid in renea_pending:
			for renea_bc in renea_player.continuous_boosts:
				if renea_bc.id == renea_pid and _renea_boost_has_now_effect(renea_bc):
					renea_fd_list.append(renea_bc)
					break
		renea_player.renea_fd_pending = []
	else:
		for renea_bc in renea_player.continuous_boosts:
			if renea_bc.definition.get("boost") and renea_bc.definition["boost"].get("facedown") and _renea_boost_has_now_effect(renea_bc):
				renea_fd_list.append(renea_bc)
	# Face up boosts without Now effects as part of the same reveal, but never
	# expose them as an effect-order choice.
	var renea_facedown_boosts = []
	for renea_bc in renea_player.continuous_boosts:
		if renea_bc.definition.get("boost") and renea_bc.definition["boost"].get("facedown"):
			renea_facedown_boosts.append(renea_bc)
	while renea_fd_list.size() > 0:
		# Skip order choice if coming from pending (order already chosen)
		if renea_fd_list.size() > 1 and not renea_from_pending and renea_player.my_id == Enums.PlayerId.PlayerId_Player:
			# Show order choice
			var order_choices = []
			for renea_oi in range(renea_fd_list.size()):
				var renea_ob = renea_fd_list[renea_oi]
				var renea_od = ""
				for renea_oe in renea_ob.definition['boost'].get('effects', []):
					if renea_oe['timing'] == "now" and renea_od.is_empty():
						renea_od = renea_oe.get("override_description", "")
						if renea_od.is_empty():
							if renea_oe['effect_type'] == "choice" and renea_oe.has("choice"):
								var renea_sub = []
								for renea_ce in renea_oe["choice"]:
									var renea_ct = renea_ce.get("effect_type", "").capitalize()
									if renea_ce.has("amount"):
										renea_ct += " " + str(renea_ce["amount"])
									renea_sub.append(renea_ct)
								renea_od = " / ".join(renea_sub)
							else:
								renea_od = renea_oe.get("effect_type", "").capitalize()
								if renea_oe.has("amount"):
									renea_od += " " + str(renea_oe["amount"])
				order_choices.append({
					"effect_type": "renea_reveal_fd_do",
					"boost_idx": renea_oi,
					"_choice_text": renea_od if not renea_od.is_empty() else "Boost %d" % (renea_oi + 1)
				})
			change_game_state(Enums.GameState.GameState_PlayerDecision)
			decision_info.clear()
			decision_info.type = Enums.DecisionType.DecisionType_EffectChoice
			decision_info.player = renea_player.my_id
			decision_info.choice = order_choices
			decision_info.choice_card_id = -1
			decision_info.effect_type = "renea_reveal_fd_order"
			create_event(Enums.EventType.EventType_Strike_EffectChoice, renea_player.my_id, 0, "Reveal Order")
			return
		# Process the first boost
		var renea_bc = renea_fd_list[0]
		renea_fd_list.remove_at(0)
		var renea_be_list = renea_bc.definition['boost'].get('effects')
		var renea_fd_had_choice = false
		if renea_be_list:
			for renea_be in renea_be_list:
				if renea_be['timing'] == "now":
					do_effect_if_condition_met(renea_player, renea_bc.id, renea_be, null)
					if game_state == Enums.GameState.GameState_PlayerDecision:
						renea_fd_had_choice = true
						break
		renea_bc.definition["boost"].erase("facedown")
		renea_player.on_facedown_boost_revealed(renea_bc.id)
		_append_log_full(Enums.LogType.LogType_CardInfo, renea_player, "reveals their face-down boost.")
		create_event(Enums.EventType.EventType_RevealCard, renea_player.my_id, renea_bc.id)
		if renea_fd_had_choice:
			return
		if not renea_player.renea_facedown_revealed:
			renea_player.renea_facedown_revealed = true
	for renea_bc in renea_facedown_boosts:
		if renea_bc.definition.get("boost") and renea_bc.definition["boost"].get("facedown"):
			renea_bc.definition["boost"].erase("facedown")
			renea_player.on_facedown_boost_revealed(renea_bc.id)
			_append_log_full(Enums.LogType.LogType_CardInfo, renea_player, "reveals their face-down boost.")
			create_event(Enums.EventType.EventType_RevealCard, renea_player.my_id, renea_bc.id)
	if not renea_player.renea_facedown_revealed:
		renea_player.renea_facedown_revealed = true

func _renea_boost_has_now_effect(boost_card : GameCard) -> bool:
	var boost_definition = boost_card.definition.get("boost", {})
	for boost_effect in boost_definition.get("effects", []):
		if boost_effect.get("timing") == "now":
			return true
	return false

func _renea_has_facedown_boost(renea_player : Player) -> bool:
	for boost_card in renea_player.continuous_boosts:
		if boost_card.definition.get("boost", {}).get("facedown", false):
			return true
	return false

func _renea_begin_exceed_reveal(renea_player : Player) -> void:
	# Renea's Exceed action: flip all of her face-down continuous boosts and
	# resolve their Now effects (in any order), then finish the exceed turn.
	var renea_fd_list = []
	for renea_bc in renea_player.continuous_boosts:
		if renea_bc.definition.get("boost") and renea_bc.definition["boost"].get("facedown") and _renea_boost_has_now_effect(renea_bc):
			for renea_e in renea_bc.definition['boost'].get('effects', []):
				if renea_e['timing'] == "now":
					renea_fd_list.append({"card_id": renea_bc.id, "effect": renea_e})
	_renea_reveal_all_facedown_boosts(renea_player)
	if renea_fd_list.size() == 0:
		# No Now effects to resolve; just finish the exceed turn.
		continue_player_action_resolution(renea_player)
		return
	renea_player.renea_pre_strike_effects = renea_fd_list
	renea_player.renea_pre_strike_index = 0
	renea_player.renea_exceed_revealing = true
	# Order choice when multiple Now effects exist (human player only).
	if renea_fd_list.size() > 1 and renea_player.my_id == Enums.PlayerId.PlayerId_Player:
		var renea_order_choices = []
		for renea_oi in range(renea_fd_list.size()):
			var renea_item = renea_fd_list[renea_oi]
			var renea_od = renea_item["effect"].get("override_description", "")
			if renea_od.is_empty():
				renea_od = renea_item["effect"].get("effect_type", "").capitalize()
				if renea_item["effect"].has("amount"):
					renea_od += " " + str(renea_item["effect"]["amount"])
			renea_order_choices.append({
				"effect_type": "renea_fd_order_first",
				"pre_strike_idx": renea_oi,
				"_choice_text": renea_od
			})
		change_game_state(Enums.GameState.GameState_PlayerDecision)
		decision_info.clear()
		decision_info.type = Enums.DecisionType.DecisionType_EffectChoice
		decision_info.player = renea_player.my_id
		decision_info.choice = renea_order_choices
		decision_info.choice_card_id = -1
		decision_info.effect_type = "renea_fd_order_pre_strike"
		create_event(Enums.EventType.EventType_Strike_EffectChoice, renea_player.my_id, 0, "Reveal Order")
		return
	_renea_process_next(renea_player)

func _renea_reveal_all_facedown_boosts(renea_player : Player) -> void:
	for boost_card in renea_player.continuous_boosts:
		if boost_card.definition.get("boost", {}).get("facedown", false):
			boost_card.definition["boost"].erase("facedown")
			renea_player.on_facedown_boost_revealed(boost_card.id)
			_append_log_full(Enums.LogType.LogType_Effect, renea_player, "reveals face-down boost.")
			create_event(Enums.EventType.EventType_RevealCard, renea_player.my_id, boost_card.id)

# Renea pre-strike: collect facedown effects into list, fire ForceStartStrike when done
func _renea_begin_pre_strike_reveal(renea_player : Player, needs_force_start_strike : bool = true, strike_response : bool = false):
	if not renea_player.deck_flag("facedown_boosts_delay_effects"):
		return
	active_character_action = true
	renea_player.renea_facedown_revealed = false
	renea_player.renea_pre_strike_needs_fss = needs_force_start_strike
	renea_player.renea_pre_strike_response = strike_response
	handle_strike_effect(-1, {"effect_type": "renea_pre_strike_reveal"}, renea_player)

func _renea_process_next(renea_player : Player):
	var idx = renea_player.renea_pre_strike_index
	var list = renea_player.renea_pre_strike_effects
	while idx < list.size():
		var item = list[idx]
		renea_player.renea_pre_strike_index = idx + 1
		# Erase facedown before processing
		var bc = null
		for c in renea_player.continuous_boosts:
			if c.id == item.card_id:
				bc = c
				break
		if bc and bc.definition.get("boost", {}).get("facedown", false):
			bc.definition["boost"].erase("facedown")
			renea_player.on_facedown_boost_revealed(bc.id)
			_append_log_full(Enums.LogType.LogType_Effect, renea_player, "reveals face-down boost.")
			create_event(Enums.EventType.EventType_RevealCard, renea_player.my_id, bc.id)
		# Process the effect
		var ef = item.effect.duplicate()
		ef["card_id"] = item.card_id
		ef["character_effect"] = true
		do_effect_if_condition_met(renea_player, item.card_id, ef, null)
		if game_state == Enums.GameState.GameState_PlayerDecision:
			return  # Will resume via continue_player_action_resolution
		idx = renea_player.renea_pre_strike_index
		# After each effect, let player reorder the remaining ones
		var remaining = list.size() - idx
		if remaining > 1 and renea_player.my_id == Enums.PlayerId.PlayerId_Player:
			var renea_oc_choices = []
			for renea_oci in range(idx, list.size()):
				var renea_item = list[renea_oci]
				var renea_od = renea_item["effect"].get("override_description", "")
				if renea_od.is_empty():
					renea_od = renea_item["effect"].get("effect_type", "").capitalize()
					if renea_item["effect"].has("amount"):
						renea_od += " " + str(renea_item["effect"]["amount"])
				renea_oc_choices.append({
					"effect_type": "renea_fd_order_first",
					"pre_strike_idx": renea_oci,
					"_choice_text": renea_od
				})
			change_game_state(Enums.GameState.GameState_PlayerDecision)
			decision_info.clear()
			decision_info.type = Enums.DecisionType.DecisionType_EffectChoice
			decision_info.player = renea_player.my_id
			decision_info.choice = renea_oc_choices
			decision_info.choice_card_id = -1
			decision_info.effect_type = "renea_fd_order_pre_strike"
			create_event(Enums.EventType.EventType_Strike_EffectChoice, renea_player.my_id, 0, "Reveal Order")
			return
	# All done - fire ForceStartStrike
	handle_strike_effect(-1, {"effect_type": "renea_pre_strike_done"}, renea_player)

func _renea_handle_pre_strike_reveal(performing_player : Player):
	# Collect facedown effects, process sequentially, fire ForceStartStrike when done.
	# Supports order choice when multiple "now" effects exist.
	var renea_fd_list = []
	for renea_bc in performing_player.continuous_boosts:
		if renea_bc.definition.get("boost") and renea_bc.definition["boost"].get("facedown") and _renea_boost_has_now_effect(renea_bc):
			for renea_e in renea_bc.definition['boost'].get('effects', []):
				if renea_e['timing'] == "now":
					renea_fd_list.append({"card_id": renea_bc.id, "effect": renea_e})
	_renea_reveal_all_facedown_boosts(performing_player)
	if renea_fd_list.size() == 0:
		# No Now effects to process; all face-down boosts were still revealed.
		performing_player.renea_facedown_revealed = true
		active_character_action = false
		performing_player.renea_pre_strike_effects = []
		performing_player.renea_pre_strike_index = 0
		decision_info.clear()
		decision_info.type = Enums.DecisionType.DecisionType_None
		if performing_player.renea_pre_strike_response and active_strike:
			strike_setup_defender_response()
		else:
			create_event(Enums.EventType.EventType_ForceStartStrike, performing_player.my_id, 0)
			change_game_state(Enums.GameState.GameState_PickAction)
		performing_player.renea_pre_strike_response = false
		return
	performing_player.renea_pre_strike_effects = renea_fd_list
	performing_player.renea_pre_strike_index = 0
	performing_player.renea_facedown_revealed = true
	# Order choice: if multiple "now" effects and human player, ask which to resolve first
	if renea_fd_list.size() > 1 and performing_player.my_id == Enums.PlayerId.PlayerId_Player:
		var renea_order_choices = []
		for renea_oi in range(renea_fd_list.size()):
			var renea_item = renea_fd_list[renea_oi]
			var renea_od = renea_item["effect"].get("override_description", "")
			if renea_od.is_empty():
				renea_od = renea_item["effect"].get("effect_type", "").capitalize()
				if renea_item["effect"].has("amount"):
					renea_od += " " + str(renea_item["effect"]["amount"])
			renea_order_choices.append({
				"effect_type": "renea_fd_order_first",
				"pre_strike_idx": renea_oi,
				"_choice_text": renea_od
			})
		change_game_state(Enums.GameState.GameState_PlayerDecision)
		decision_info.clear()
		decision_info.type = Enums.DecisionType.DecisionType_EffectChoice
		decision_info.player = performing_player.my_id
		decision_info.choice = renea_order_choices
		decision_info.choice_card_id = -1
		decision_info.effect_type = "renea_fd_order_pre_strike"
		create_event(Enums.EventType.EventType_Strike_EffectChoice, performing_player.my_id, 0, "Reveal Order")
		return
	# Single effect or AI: process directly
	_renea_process_next(performing_player)

func continue_setup_strike():
	if active_strike.strike_state == StrikeState.StrikeState_Initiator_SetEffects:
		# Renea (offensive): reveal face-down boosts, process their Now effects
		if not active_strike.initiator.renea_facedown_revealed:
			_renea_reveal_facedown(active_strike.initiator)
			if game_state == Enums.GameState.GameState_PlayerDecision:
				return
		var initiator_set_strike_effects = active_strike.initiator.get_set_strike_effects(active_strike.initiator_card)
		while active_strike.effects_resolved_in_timing < initiator_set_strike_effects.size():
			var effect = initiator_set_strike_effects[active_strike.effects_resolved_in_timing]
			do_effect_if_condition_met(active_strike.initiator, -1, effect, null)
			if game_state == Enums.GameState.GameState_PlayerDecision:
				return

			active_strike.effects_resolved_in_timing += 1


		# All effects resolved, move to next state.
		active_strike.effects_resolved_in_timing = 0

		if active_strike.initiator_wild_strike and active_strike.initiator.delayed_wild_strike:
			# Do the wild swing now.
			active_strike.initiator.wild_strike()
			if game_over:
				return

			create_event(
				Enums.EventType.EventType_Strike_Started,
				active_strike.initiator.my_id,
				active_strike.initiator_card.id,
				"",
				false,
				false
			)

		if active_strike.initiator.is_infused():
			create_event(
				Enums.EventType.EventType_MarkInfused,
				active_strike.initiator.my_id,
				active_strike.initiator_card.id)

		if active_strike.opponent_sets_first:
			begin_resolve_strike()
		else:
			if _minato_check_defender_outrun():
				return
			_begin_defender_response_after_initiator_set()

	elif active_strike.strike_state == StrikeState.StrikeState_Defender_SetFirst:
		# Renea (defensive): reveal face-down boosts before defender sets card
		if not active_strike.defender.renea_facedown_revealed:
			_renea_reveal_facedown(active_strike.defender)
			if game_state == Enums.GameState.GameState_PlayerDecision:
				return
		if _minato_check_defender_outrun():
			return
		# Opponent will set first; check for restrictions on what they can set
		strike_setup_defender_response()

	elif active_strike.strike_state == StrikeState.StrikeState_Defender_SetEffects:
		if active_strike.waiting_for_reading_response:
			return

		var defender_set_strike_effects = active_strike.defender.get_set_strike_effects(active_strike.defender_card)
		while active_strike.effects_resolved_in_timing < defender_set_strike_effects.size():
			var effect = defender_set_strike_effects[active_strike.effects_resolved_in_timing]
			do_effect_if_condition_met(active_strike.defender, -1, effect, null)
			if game_state == Enums.GameState.GameState_PlayerDecision:
				return
			active_strike.effects_resolved_in_timing += 1

		# All effects resolved, move to next state.
		active_strike.effects_resolved_in_timing = 0

		if active_strike.defender_wild_strike and active_strike.defender.delayed_wild_strike:
			# Do the wild swing now.
			active_strike.defender.wild_strike()
			if game_over:
				return

			create_event(
				Enums.EventType.EventType_Strike_Response,
				active_strike.defender.my_id,
				active_strike.defender_card.id,
				"",
				false,
				false
			)

		if active_strike.defender.is_infused():
			create_event(
				Enums.EventType.EventType_MarkInfused,
				active_strike.defender.my_id,
				active_strike.defender_card.id)

		if active_strike.opponent_sets_first:
			strike_setup_initiator_response()
		else:
			begin_resolve_strike()

func _begin_defender_response_after_initiator_set():
	# Renea's defensive UA begins only after the initiator's card and
	# all of its set-strike effects have resolved.
	if active_strike.defender.deck_flag("facedown_boosts_delay_effects") and not active_strike.defender.renea_facedown_revealed:
		var renea_has_facedown_boost = false
		for renea_boost in active_strike.defender.continuous_boosts:
			if renea_boost.definition.get("boost", {}).get("facedown", false):
				renea_has_facedown_boost = true
				break
		if renea_has_facedown_boost:
			_renea_begin_pre_strike_reveal(active_strike.defender, false, true)
			return
	strike_setup_defender_response()

func _minato_check_defender_outrun() -> bool:
	# Minato's Outrun the Past (Flight 13 transform) triggers on defense, before
	# the defender sets their response. Returns true if a decision was created.
	var minato_otp_defender = active_strike.defender
	if not minato_otp_defender.deck_flag("can_seal_discards_for_resources"):
		return false
	if minato_otp_defender.minato_outrun_triggered_before_strike:
		return false
	if not player_has_outrun_the_past(minato_otp_defender):
		return false
	minato_otp_defender.minato_outrun_triggered_before_strike = true
	handle_strike_effect(-1, {"effect_type": "minato_outrun_the_past", "minato_otp_sealed": 0}, minato_otp_defender)
	return game_state == Enums.GameState.GameState_PlayerDecision

func player_has_outrun_the_past(check_player : Player) -> bool:
	if not check_player.deck_flag("can_seal_discards_for_resources"):
		return false
	for minato_otp_tf in check_player.transforms:
		if minato_otp_tf.definition.get("id") == "minato_flight_13":
			return true
	return false

# Minato's Outrun the Past (Flight 13 transform) triggers before he sets his
# attack. Returns true if the trigger fired (the caller should then wait for the
# decision instead of opening the strike UI).
func minato_begin_pre_strike_outrun(minato_otp_player : Player) -> bool:
	if game_state not in [Enums.GameState.GameState_PickAction, Enums.GameState.GameState_WaitForStrike]:
		return false
	if minato_otp_player.my_id != active_turn_player:
		return false
	if minato_otp_player.minato_outrun_triggered_before_strike:
		return false
	if not player_has_outrun_the_past(minato_otp_player):
		return false
	if minato_otp_player.discards.is_empty() and minato_otp_player.gauge.is_empty():
		return false
	var saved_decision = {}
	for property in decision_info.get_property_list():
		if property.usage & PROPERTY_USAGE_SCRIPT_VARIABLE:
			saved_decision[property.name] = decision_info.get(property.name)
	minato_pre_strike_context = {
		"game_state": game_state,
		"decision": saved_decision,
		"active_character_action": active_character_action,
	}
	minato_otp_player.minato_outrun_triggered_before_strike = true
	handle_strike_effect(-1, {"effect_type": "minato_outrun_the_past", "minato_otp_sealed": 0}, minato_otp_player)
	decision_info.can_pass = not active_strike and minato_pre_strike_context.game_state == Enums.GameState.GameState_PickAction
	return game_state == Enums.GameState.GameState_PlayerDecision

# The Outrun trigger happens before the attack is chosen, so backing out of it
# must also back out of the decision to strike at all.
func do_cancel_minato_outrun(performing_player : Player) -> bool:
	printlog("SubAction: CANCEL MINATO OUTRUN by %s" % performing_player.name)
	if game_state != Enums.GameState.GameState_PlayerDecision or decision_info.type != Enums.DecisionType.DecisionType_ChooseFromDiscard:
		printlog("ERROR: Tried to cancel Outrun but not in the Outrun decision.")
		return false
	if decision_info.source != "outrun_seal":
		printlog("ERROR: Tried to cancel Outrun but the decision is not an Outrun seal.")
		return false
	if decision_info.player != performing_player.my_id:
		printlog("ERROR: Tried to cancel Outrun for the wrong player.")
		return false
	if active_strike or not active_character_action or not decision_info.can_pass:
		printlog("ERROR: Tried to cancel Outrun after the strike already started.")
		return false

	# Let the player trigger it again when they next choose to strike this turn.
	performing_player.minato_outrun_triggered_before_strike = false
	minato_pre_strike_context.clear()
	active_character_action = false
	decision_info.clear()
	change_game_state(Enums.GameState.GameState_PickAction)
	_append_log_full(Enums.LogType.LogType_Effect, performing_player, "cancels Outrun the Past.")
	create_event(Enums.EventType.EventType_CancelDecision, performing_player.my_id, 0)
	return true

func _minato_apply_seal_power_bonus() -> void:
	# Exceeded Minato: the pending +Power from the start-of-turn seal is applied
	# to this attack (for both players, in case both are Minato).
	for minato_p in [player, opponent]:
		if minato_p.deck_flag("seal_discards_at_turn_start_when_exceeded") and minato_p.exceeded and minato_p.minato_seal_power_bonus > 0:
			var minato_power_amt = minato_p.minato_seal_power_bonus
			var minato_desc = "Awakened: gains +%d Power on next attack." % minato_power_amt
			create_event(Enums.EventType.EventType_Strike_CharacterEffect, minato_p.my_id, -1, "", {"character_effect": true, "override_description": minato_desc})
			handle_strike_effect(-1, {"effect_type": StrikeEffects.Powerup, "amount": minato_power_amt, "character_effect": true, "override_description": minato_desc}, minato_p)

# Eugenia wonderland face attack bonus, configured per deck via
# "face_attack_bonus_when_exceeded": {"power": N, "speed": N}.
func _apply_face_attack_bonus(performing_player : Player) -> void:
	if not performing_player.exceeded:
		return
	var face_bonus = performing_player.deck_flag("face_attack_bonus_when_exceeded", null)
	if face_bonus == null:
		return
	var bonus_power = face_bonus.get("power", 0)
	if bonus_power != 0:
		handle_strike_effect(-1, {"effect_type": StrikeEffects.Powerup, "amount": bonus_power, "character_effect": true}, performing_player)
	var bonus_speed = face_bonus.get("speed", 0)
	if bonus_speed != 0:
		handle_strike_effect(-1, {"effect_type": StrikeEffects.Speedup, "amount": bonus_speed, "character_effect": true}, performing_player)

func strike_setup_defender_response():
	active_strike.strike_state = StrikeState.StrikeState_Defender_SetEffects
	change_game_state(Enums.GameState.GameState_Strike_Opponent_Response)
	var ask_for_response = true
	decision_info.clear()
	if active_strike.initiator.force_opponent_respond_wild_swing():
		create_event(Enums.EventType.EventType_Strike_ForceWildSwing, active_strike.initiator.my_id, 0)
		_append_log_full(Enums.LogType.LogType_Effect, active_strike.defender, "is forced to wild swing.")
		do_strike(active_strike.defender, -1, true, -1, active_strike.opponent_sets_first)
		ask_for_response = false
	elif active_strike.defender.reading_card_id:
		# The Reading effect goes here and will either force the player to strike
		# with the named card or to reveal their hand.
		var reading_cards = active_strike.defender.get_reading_card_in_hand()
		if len(reading_cards) > 0:
			var reading_card = reading_cards[0]
			var ex_card_id = -1
			if len(reading_cards) >= 2:
				ex_card_id = reading_cards[1].id

			# Add potential overloads as options for EX
			var overload_options = {}
			if reading_card.definition['type'] == "normal":
				for card in active_strike.defender.hand:
					if card.definition['id'] not in overload_options and card.definition['boost']['boost_type'] == "overload":
						overload_options[card.definition['id']] = card

			# Send choice to player
			change_game_state(Enums.GameState.GameState_PlayerDecision)
			var defender_id = active_strike.defender.my_id

			decision_info.type = Enums.DecisionType.DecisionType_ChooseSimultaneousEffect
			decision_info.player = defender_id
			decision_info.choice = [
				{ "effect_type": StrikeEffects.StrikeResponseReading, "card_id": reading_card.id },
				{ "effect_type": StrikeEffects.StrikeResponseReading, "card_id": reading_card.id, "ex_card_id": ex_card_id, "_choice_disabled": ex_card_id == -1 },
			]

			for overload_option_id in overload_options:
				var overload_card = overload_options[overload_option_id]
				decision_info.choice.append(
					{ "effect_type": StrikeEffects.StrikeResponseReading, "card_id": reading_card.id, "ex_card_id": overload_card.id, "overload_name": overload_card.definition['display_name'] }
				)

			create_event(Enums.EventType.EventType_Strike_EffectChoice, defender_id, 0, "Reading", reading_card.definition['display_name'])
			active_strike.waiting_for_reading_response = true
			ask_for_response = false
		else:
			_append_log_full(Enums.LogType.LogType_Effect, active_strike.defender, "does not have the named card.")
			active_strike.defender.reveal_hand()
	if ask_for_response:
		decision_info.player = active_strike.defender.my_id
		if active_strike.opponent_sets_first:
			create_event(Enums.EventType.EventType_Strike_OpponentSetsFirst_DefenderSet, active_strike.defender.my_id, 0)
		else:
			create_event(Enums.EventType.EventType_Strike_DoResponseNow, active_strike.defender.my_id, 0)

func strike_setup_initiator_response():
	active_strike.strike_state = StrikeState.StrikeState_Initiator_SetEffects
	change_game_state(Enums.GameState.GameState_WaitForStrike)
	var ask_for_response = true
	decision_info.clear()
	if active_strike.initiator.next_strike_random_gauge:
		decision_info.player = active_strike.initiator.my_id
		do_strike(active_strike.initiator, -1, false, -1, active_strike.opponent_sets_first)
		ask_for_response = false
	if ask_for_response:
		decision_info.player = active_strike.initiator.my_id
		create_event(Enums.EventType.EventType_Strike_OpponentSetsFirst_InitiatorSet, active_strike.initiator.my_id, 0)

func begin_resolve_strike():
	# Strike is beginning, setup has been completed.
	active_strike.in_setup = false
	# Reset effect source tracking - set_strike effects (e.g. Eugenia's pass) may have
	# set it, but cost payment discards should not trigger Eugenia's passive.
	_last_effect_source_player_id = -1

	# Handle known cards, don't include wild swings.
	# However, wild swings do get removed from known cards if they were being tracked
	# from having been put on top deck.
	if not active_strike.get_player_wild_strike(active_strike.initiator):
		active_strike.initiator.on_hand_remove_public_card(active_strike.initiator_card.id)
		if active_strike.initiator_ex_card != null:
			active_strike.initiator.on_hand_remove_public_card(active_strike.initiator_ex_card.id)
	else:
		active_strike.initiator.on_hand_removed_topdeck(active_strike.initiator_card.id)

	if not active_strike.get_player_wild_strike(active_strike.defender):
		active_strike.defender.on_hand_remove_public_card(active_strike.defender_card.id)
		if active_strike.defender_ex_card != null:
			active_strike.defender.on_hand_remove_public_card(active_strike.defender_ex_card.id)
	else:
		active_strike.defender.on_hand_removed_topdeck(active_strike.defender_card.id)

	active_strike.initiator.update_public_hand_if_deck_empty()
	active_strike.defender.update_public_hand_if_deck_empty()

	create_event(Enums.EventType.EventType_Strike_Reveal, active_strike.initiator.my_id, 0)
	var initiator_name = active_strike.initiator.name
	var defender_name = active_strike.defender.name
	var initiator_card = card_db.get_card_name(active_strike.initiator_card.id)
	var defender_card = card_db.get_card_name(active_strike.defender_card.id)
	var initiator_ex = ""
	if active_strike.initiator_ex_card != null:
		initiator_ex = "EX "
	var defender_ex = ""
	if active_strike.defender_ex_card != null:
		defender_ex = "EX "
	_append_log_full(Enums.LogType.LogType_Strike, null, "Strike Reveal: %s's %s%s vs %s's %s%s!" % [initiator_name, initiator_ex, initiator_card, defender_name, defender_ex, defender_card])

	# The physical Dreamlands card has already left the stored zone at reveal.
	for umina_si_p in [active_strike.initiator, active_strike.defender]:
		if umina_si_p.exceeded or not umina_si_p.deck_flag("dreamlands_config", {}).get("stun_immunity", false):
			continue
		var from_dreamlands = active_strike.initiator_set_from_stored_zone if umina_si_p == active_strike.initiator else active_strike.defender_set_from_stored_zone
		var umina_si_attack = active_strike.get_player_card(umina_si_p)
		var matches_dreamlands = not umina_si_p.set_aside_cards.is_empty() and _is_spiraling_match(umina_si_p.set_aside_cards[0].definition.get("id", ""), umina_si_attack)
		if from_dreamlands or matches_dreamlands:
			umina_si_p.strike_stat_boosts.stun_immunity = true
			_append_log_full(Enums.LogType.LogType_Effect, umina_si_p, "has stun immunity from Dreamlands!")
			create_event(Enums.EventType.EventType_Strike_CharacterEffect, umina_si_p.my_id, -1, "", {"character_effect": true, "override_description": "Stun Immune (Dreamlands)"})

	# Handle EX
	if active_strike.initiator_ex_card != null:
		active_strike.initiator.strike_stat_boosts.set_ex()
	if active_strike.defender_ex_card != null:
		active_strike.defender.strike_stat_boosts.set_ex()

	# Begin initial state
	active_strike.effects_resolved_in_timing = 0
	active_strike.strike_state = StrikeState.StrikeState_Initiator_RevealEffects
	active_strike.remaining_effect_list = get_all_effects_for_timing("on_strike_reveal", active_strike.initiator, active_strike.initiator_card)

	active_strike.initiator.did_strike_this_turn = true
	active_strike.defender.did_strike_this_turn = true

	# Clear any setup stuff.
	player.extra_effect_after_set_strike = null
	opponent.extra_effect_after_set_strike = null

	continue_resolve_strike()

func get_total_speed(check_player, ignore_swap : bool = false):
	if check_player.strike_stat_boosts.swap_power_speed and not ignore_swap:
		return get_total_power(check_player, true)

	if check_player.strike_stat_boosts.overwrite_total_speed:
		return check_player.strike_stat_boosts.overwritten_total_speed

	var check_card = active_strike.get_player_card(check_player)
	var bonus_speed = check_player.strike_stat_boosts.speed * check_player.strike_stat_boosts.speed_bonus_multiplier
	if check_player.strike_stat_boosts.speedup_by_spaces_modifier > 0:
		# Note: This does not interact with speed multipliers.
		# If a later character has that, it will need to be implemented.
		var empty_spaces_between = check_player.distance_to_opponent() - 1
		bonus_speed += empty_spaces_between * check_player.strike_stat_boosts.speedup_by_spaces_modifier
	if check_player.strike_stat_boosts.speedup_per_boost_modifier > 0:
		# same note on speed multipliers
		var boosts_in_play = check_player.get_boosts().size()
		if check_player.strike_stat_boosts.speedup_per_boost_modifier_all_boosts:
			var opposing_player = _get_player(get_other_player(check_player.my_id))
			boosts_in_play += opposing_player.get_boosts().size()
		if boosts_in_play > 0:
			bonus_speed += check_player.strike_stat_boosts.speedup_per_boost_modifier * boosts_in_play
	if check_player.strike_stat_boosts.passive_speedup_per_card_in_hand != 0:
		var hand_size = len(check_player.hand)
		bonus_speed += hand_size * check_player.strike_stat_boosts.passive_speedup_per_card_in_hand
	if check_player.strike_stat_boosts.speedup_per_unique_sealed_normals_modifier != 0:
		var unique_normals = check_player.get_sealed_count_of_type("normal", true)
		bonus_speed += unique_normals * check_player.strike_stat_boosts.speedup_per_unique_sealed_normals_modifier
	var speed = get_card_stat(check_player, check_card, 'speed') + bonus_speed
	# Boosts can accumulate a persistent speed counter (see SpeedupCounterOnBoost).
	for boost in check_player.continuous_boosts:
		speed += boost.get_meta("speedup_counter", 0)
	if active_strike and active_strike.extra_attack_in_progress:
		# If an extra attack character has ways to get speed multipliers, deal with that then.
		speed -= active_strike.extra_attack_data.extra_attack_previous_attack_speed_bonus
	return speed

func strike_determine_order():
	# Determine activation
	var initiator_speed = get_total_speed(active_strike.initiator)
	var defender_speed = get_total_speed(active_strike.defender)
	active_strike.initiator_first = initiator_speed >= defender_speed
	_append_log_full(Enums.LogType.LogType_Strike, null, "%s has speed %s, %s has speed %s." % [active_strike.initiator.name, initiator_speed, active_strike.defender.name, defender_speed])

func do_effect_if_condition_met(
	performing_player : Player,
	card_id : int,
	effect,
	local_conditions : LocalStrikeConditions,
	recorded_failed_effects = null
	):

	if 'skip_if_boost_sustained' in effect and effect['skip_if_boost_sustained']:
		if card_id in performing_player.sustained_boosts:
			return

	if is_effect_condition_met(performing_player, effect, local_conditions):
		# Effects with a once_per_turn key only trigger the first time that key is
		# reached each turn, whether or not the player follows through on any choice.
		var once_per_turn_key = effect.get("once_per_turn", "")
		if once_per_turn_key:
			var player_key = "%s|%s" % [performing_player.my_id, once_per_turn_key]
			if performing_player.used_once_per_turn_effects.has(player_key):
				return
			performing_player.used_once_per_turn_effects[player_key] = true
		handle_strike_effect(card_id, effect, performing_player)
	elif 'negative_condition_effect' in effect:
		var negative_condition_effect = effect['negative_condition_effect']
		do_effect_if_condition_met(performing_player, card_id, negative_condition_effect, local_conditions)
	elif recorded_failed_effects != null:
		recorded_failed_effects.append(effect)

func is_effect_condition_met(performing_player : Player, effect, local_conditions : LocalStrikeConditions):
	var other_player = _get_player(get_other_player(performing_player.my_id))
	if "condition" in effect:
		var condition = effect['condition']
		if condition == "initiated_strike":
			var initiated_strike = active_strike.initiator == performing_player
			return initiated_strike
		elif condition == "not_initiated_strike":
			var initiated_strike = active_strike.initiator == performing_player
			return not initiated_strike
		elif condition == "not_moved_self_this_strike":
			return not performing_player.moved_self_this_strike
		elif condition == "opponent_not_moved_this_strike":
			return not other_player.moved_self_this_strike
		elif condition == "initiated_at_range":
			var range_min = effect['range_min']
			var range_max = effect['range_max']
			if active_strike.initiator != performing_player:
				return false

			# check each space that the opponent occupied
			var starting_distance = active_strike.starting_distance
			var other_size = other_player.get_size()
			for i in range(other_size):
				if starting_distance+i >= range_min and starting_distance+i <= range_max:
					return true
			return false
		elif condition == "initiated_after_moving":
			var initiated_strike = active_strike.initiator == performing_player
			var required_amount = effect['condition_amount']
			return initiated_strike and performing_player.pre_strike_movement >= required_amount
		elif condition == "moved_during_strike":
			var required_amount = effect['condition_amount']
			return performing_player.spaces_moved_this_strike >= required_amount
		elif condition == "was_moved_during_strike":
			var required_amount = effect['condition_amount']
			return performing_player.spaces_forced_moved_this_strike >= required_amount
		elif condition == "opponent_was_moved_during_strike":
			var required_amount = effect['condition_amount']
			return other_player.spaces_forced_moved_this_strike >= required_amount
		elif condition == "opponent_moved_or_was_moved":
			var required_amount = effect['condition_amount']
			return other_player.spaces_moved_or_forced_this_strike >= required_amount
		elif condition == "initiated_face_up":
			var initiated_strike = active_strike.initiator == performing_player
			return initiated_strike and active_strike.initiator_set_face_up
		elif condition == "is_normal_attack":
			return active_strike.get_player_card(performing_player).definition['type'] == "normal"
		elif condition == "deck_not_empty":
			return performing_player.deck.size() > 0
		elif condition == "top_deck_is_normal_attack":
			if performing_player.deck.size() > 0:
				return performing_player.deck[0].definition['type'] == "normal"
			return false
		elif condition == "is_buddy_special_or_ultra_attack":
			var buddy_id = ""
			if 'condition_buddy_id' in effect:
				buddy_id = effect['condition_buddy_id']
			var attack_type = active_strike.get_player_card(performing_player).definition['type']
			return performing_player.is_buddy_in_play(buddy_id) and (attack_type == "special" or attack_type == "ultra")
		elif condition == "is_special_attack":
			return active_strike.get_player_card(performing_player).definition['type'] == "special"
		elif condition == "is_special_or_ultra_attack":
			var special = active_strike.get_player_card(performing_player).definition['type'] == "special"
			var ultra = active_strike.get_player_card(performing_player).definition['type'] == "ultra"
			return special or ultra
		elif condition == "has_any_transform":
			return performing_player.transforms.size() > 0
		elif condition == "opponent_is_special_attack":
			return active_strike.get_player_card(other_player).definition['type'] == "special"
		elif condition == "is_ex_strike":
			return active_strike.will_be_ex(performing_player)
		elif condition == "at_edge_of_arena":
			return performing_player.is_at_edge_of_arena()
		elif condition == "in_center_three_spaces":
			for space_offset in [-1, 0, 1]:
				if performing_player.is_in_location(Enums.CenterArenaLocation + space_offset):
					return true
			return false
		elif condition == "opponent_in_center_three_spaces":
			for space_offset in [-1, 0, 1]:
				if other_player.is_in_location(Enums.CenterArenaLocation + space_offset):
					return true
			return false
		elif condition == "attack_still_in_play":
			var card = active_strike.get_player_card(performing_player)
			return card in active_strike.cards_in_play
		elif condition == "attacks_match_printed_speed":
			var card = active_strike.get_player_card(performing_player)
			var opposing_card = active_strike.get_player_card(other_player)
			var card_speed = card.definition['speed']
			var opposing_speed = opposing_card.definition['speed']
			if typeof(card_speed) != typeof(opposing_speed):
				return false
			return str(card_speed) == str(opposing_speed)
		elif condition == "opponent_printed_speed_greater":
			var card = active_strike.get_player_card(performing_player)
			var opposing_card = active_strike.get_player_card(other_player)
			var card_speed = card.definition['speed']
			var opposing_speed = opposing_card.definition['speed']
			if typeof(card_speed) != typeof(opposing_speed):
				return false
			return card_speed < opposing_speed
		elif condition == "opponent_printed_speed_less":
			var card = active_strike.get_player_card(performing_player)
			var opposing_card = active_strike.get_player_card(other_player)
			var card_speed = card.definition['speed']
			var opposing_speed = opposing_card.definition['speed']
			if typeof(card_speed) != typeof(opposing_speed):
				return false
			return card_speed > opposing_speed
		elif condition == "boost_in_play":
			return performing_player.get_boosts().size() > 0
		elif condition == "no_boost_in_play":
			return performing_player.get_boosts().size() == 0
		elif condition == "canceled_this_turn":
			return performing_player.canceled_this_turn
		elif condition == "not_canceled_this_turn":
			return not performing_player.canceled_this_turn
		elif condition == "copy_of_attack_in_zones":
			var zones = effect["condition_zones"]
			var card = active_strike.get_player_card(performing_player)
			for zone in zones:
				if performing_player.has_card_name_in_zone(card, zone):
					return true
			return false
		elif condition == "has_card_with_range_to_opponent":
			for card in performing_player.hand:
				if performing_player.does_card_contain_range_to_opponent(card.id):
					return true
			return false
		elif condition == "has_transform":
			var required_card = effect.get("required_transform_card")
			return performing_player.has_transform(required_card)
		elif condition == "used_character_action":
			if not performing_player.used_character_action:
				return false
			elif 'condition_details' in effect:
				var target_details = effect['condition_details']
				var matching_details = false
				for used_action in performing_player.used_character_action_details:
					if used_action[0] == target_details[0] and used_action[1] == target_details[1]:
						matching_details = true
						break
				return matching_details
			else:
				return true
		elif condition == "used_character_bonus":
			return performing_player.used_character_bonus
		elif condition == "not_used_character_bonus":
			return not performing_player.used_character_bonus
		elif condition == "boost_caused_start_of_turn_strike":
			return performing_player.start_of_turn_strike
		elif condition == "hit_opponent":
			if active_strike.extra_attack_in_progress:
				return active_strike.extra_attack_data.extra_attack_hit
			else:
				return active_strike.did_player_hit_opponent(performing_player)
		elif condition == "not_hit_opponent":
			if active_strike.extra_attack_in_progress:
				return not active_strike.extra_attack_data.extra_attack_hit
			else:
				return not active_strike.did_player_hit_opponent(performing_player)
		elif condition == "not_this_turn_was_strike":
			return not strike_happened_this_turn
		elif condition == "last_turn_was_strike":
			return last_turn_was_strike
		elif condition == "not_last_turn_was_strike":
			return not last_turn_was_strike
		elif condition == "life_equals":
			var amount = effect['condition_amount']
			return performing_player.life == amount
		elif condition == "life_equal_or_below":
			var amount = effect['condition_amount']
			return performing_player.life <= amount
		elif condition == "life_less_than_opponent":
			return performing_player.life < other_player.life
		elif condition == "did_end_of_turn_draw":
			return performing_player.did_end_of_turn_draw
		elif condition == "discarded_matches_attack_speed":
			var discarded_card_ids = effect['discarded_card_ids']
			assert(discarded_card_ids.size() == 1)
			var card = card_db.get_card(discarded_card_ids[0])
			var speed_of_discarded = get_card_stat(performing_player, card, 'speed')
			var attack_card = active_strike.get_player_card(performing_player)
			var printed_speed_of_attack = get_card_stat(performing_player, attack_card, 'speed')
			return speed_of_discarded == printed_speed_of_attack
		elif condition == "not_full_close":
			return not local_conditions.fully_closed
		elif condition == "moved_less_than":
			var amount = effect['condition_amount']
			return local_conditions.movement_amount < amount
		elif condition == "moved_at_least":
			var amount = effect['condition_amount']
			return local_conditions.movement_amount >= amount
		elif condition == "advanced_through":
			return local_conditions.advanced_through
		elif condition == "not_advanced_through":
			return not local_conditions.advanced_through
		elif condition == "advanced_through_buddy":
			return local_conditions.advanced_through_buddy
		elif condition == "not_advanced_through_buddy":
			return not local_conditions.advanced_through_buddy
		elif condition == "not_full_push":
			return not local_conditions.fully_pushed
		elif condition == "not_full_pull":
			return not local_conditions.fully_pulled
		elif condition == "pushed_min_spaces":
			return local_conditions.push_amount >= effect['condition_amount']
		elif condition == "pulled_past":
			return local_conditions.pulled_past
		elif condition == "exceeded":
			return performing_player.exceeded
		elif condition == "not_exceeded":
			return not performing_player.exceeded
		elif condition == "opponent_exceeded":
			return other_player.exceeded
		elif condition == "opponent_not_exceeded":
			return not other_player.exceeded
		elif condition == "max_cards_in_gauge":
			var amount = effect['condition_amount']
			return performing_player.gauge.size() <= amount
		elif condition == "max_cards_in_hand":
			var amount = effect['condition_amount']
			return performing_player.hand.size() <= amount
		elif condition == "opponent_max_cards_in_hand":
			var amount = effect['condition_amount']
			return other_player.hand.size() <= amount
		elif condition == "matches_named_card":
			var player_card = active_strike.get_player_card(performing_player)
			return player_card.definition['id'] == effect['condition_card_id']
		elif condition == "min_cards_in_deck":
			var amount = effect['condition_amount']
			return performing_player.deck.size() >= amount
		elif condition == "min_cards_in_discard":
			var amount = effect['condition_amount']
			return performing_player.discards.size() >= amount
		elif condition == "min_cards_in_hand":
			var amount = effect['condition_amount']
			return performing_player.hand.size() >= amount
		elif condition == "min_cards_in_gauge":
			var amount = effect['condition_amount']
			if effect.get("condition_opponent"):
				return other_player.gauge.size() >= amount
			else:
				return performing_player.gauge.size() >= amount
		elif condition == "min_spaces_behind_opponent":
			var amount = effect['condition_amount']
			var spaces_behind = 0
			# Default to assuming player is to the right and counting from left to right.
			var start = Enums.MinArenaLocation
			var direction = 1
			if performing_player.arena_location < other_player.arena_location:
				# Player to left.
				# Count starting from max and stop when you find the player.
				start = Enums.MaxArenaLocation
				direction = -1
			for i in range(start, other_player.arena_location, direction):
				if other_player.is_in_location(i):
					break
				spaces_behind += 1
			return spaces_behind >= amount
		elif condition == "manual_reshuffle":
			return local_conditions.manual_reshuffle
		elif condition == "less_cards_than_opponent":
			return performing_player.hand.size() < other_player.hand.size()
		elif condition == "more_cards_than_opponent":
			return performing_player.hand.size() > other_player.hand.size()
		elif condition == "moved_past":
			return performing_player.moved_past_this_strike
		elif condition == "no_strike_caused":
			return game_state != Enums.GameState.GameState_WaitForStrike
		elif condition == "no_strike_this_turn":
			return not performing_player.did_strike_this_turn
		elif condition == "during_strike":
			return active_strike != null
		elif condition == "stunned":
			return active_strike.is_player_stunned(performing_player)
		elif condition == "not_stunned":
			return not active_strike.is_player_stunned(performing_player)
		elif condition == "no_active_strike":
			return active_strike == null
		elif condition == "any_buddy_in_opponent_space":
			var buddies = performing_player.get_buddies_on_opponent()
			return buddies.size() > 0
		elif condition == "not_any_buddy_in_opponent_space":
			var buddies = performing_player.get_buddies_on_opponent()
			return buddies.size() == 0
		elif condition == "any_buddy_adjacent_opponent_space":
			var buddies = performing_player.get_buddies_adjacent_opponent()
			return buddies.size() > 0
		elif condition == "any_buddy_in_or_adjacent_opponent_space":
			var buddies = performing_player.get_buddies_on_opponent() + performing_player.get_buddies_adjacent_opponent()
			return buddies.size() > 0
		elif condition == "buddy_in_opponent_space":
			var buddy_id = ""
			if 'condition_buddy_id' in effect:
				buddy_id = effect['condition_buddy_id']
			if not performing_player.is_buddy_in_play(buddy_id):
				return false
			return other_player.is_in_location(performing_player.get_buddy_location(buddy_id))
		elif condition == "any_buddy_in_play":
			for buddy_location in performing_player.buddy_locations:
				if buddy_location != -1:
					return true
		elif condition == "buddy_in_play":
			var buddy_id = ""
			if 'condition_buddy_id' in effect:
				buddy_id = effect['condition_buddy_id']
			if 'condition_extra' in effect and effect['condition_extra'] == "buddy_not_entered_play_this_strike":
				# If the buddy just entered play, this condition fails.
				if buddy_id in performing_player.strike_stat_boosts.buddies_that_entered_play_this_strike:
					return false
			return performing_player.is_buddy_in_play(buddy_id)
		elif condition == "not_buddy_in_play":
			var buddy_id = ""
			if 'condition_buddy_id' in effect:
				buddy_id = effect['condition_buddy_id']
			return not performing_player.is_buddy_in_play(buddy_id)
		elif condition == "on_buddy_space":
			var buddy_id = ""
			if 'condition_buddy_id' in effect:
				buddy_id = effect['condition_buddy_id']
			if not performing_player.is_buddy_in_play(buddy_id):
				return false
			return performing_player.is_in_location(performing_player.get_buddy_location(buddy_id))
		elif condition == "opponent_on_buddy_space":
			var buddy_id = ""
			if 'condition_buddy_id' in effect:
				buddy_id = effect['condition_buddy_id']
			if not performing_player.is_buddy_in_play(buddy_id):
				return false
			return other_player.is_in_location(performing_player.get_buddy_location(buddy_id))
		elif condition == "opponent_in_boost_space":
			var this_boost_location = performing_player.get_boost_location(effect['card_id'])
			return other_player.is_in_location(this_boost_location)
		elif condition == "boost_space_unoccupied":
			var this_boost_location = performing_player.get_boost_location(effect['card_id'])
			if performing_player.is_in_location(this_boost_location) or other_player.is_in_location(this_boost_location):
				return false
			return true
		elif condition == "boost_is_at_specific_range":
			var this_boost_location = performing_player.get_boost_location(effect['card_id'])
			var amount = effect['condition_amount']
			return performing_player.is_in_range_of_location(this_boost_location, amount, amount)
		elif condition == "buddy_between_attack_source":
			var buddy_id = ""
			if 'condition_buddy_id' in effect:
				buddy_id = effect['condition_buddy_id']
			if not performing_player.is_buddy_in_play(buddy_id):
				return false

			var pos1 = performing_player.get_closest_occupied_space_to(other_player.arena_location)
			var pos2 = get_attack_origin(other_player, performing_player.arena_location)
			var buddy_pos = performing_player.get_buddy_location(buddy_id)
			if pos1 < pos2: # opponent is on the right
				return buddy_pos > pos1 and buddy_pos < pos2
			else: # opponent is on the left
				return buddy_pos > pos2 and buddy_pos < pos1
		elif condition == "buddy_between_opponent":
			var buddy_id = ""
			if 'condition_buddy_id' in effect:
				buddy_id = effect['condition_buddy_id']
			if not performing_player.is_buddy_in_play(buddy_id):
				return false

			var pos1 = performing_player.get_closest_occupied_space_to(other_player.arena_location)
			var pos2 = other_player.get_closest_occupied_space_to(performing_player.arena_location)

			var buddy_pos = performing_player.get_buddy_location(buddy_id)
			if pos1 < pos2: # opponent is on the right
				return buddy_pos > pos1 and buddy_pos < pos2
			else: # opponent is on the left
				return buddy_pos > pos2 and buddy_pos < pos1
		elif condition == "boost_space_between_opponent":
			var pos1 = performing_player.get_closest_occupied_space_to(other_player.arena_location)
			var pos2 = other_player.get_closest_occupied_space_to(performing_player.arena_location)

			var this_boost_location = performing_player.get_boost_location(effect['card_id'])
			if pos1 < pos2: # opponent is on the right
				return this_boost_location > pos1 and this_boost_location < pos2
			else: # opponent is on the left
				return this_boost_location > pos2 and this_boost_location < pos1
		elif condition == "opponent_between_buddy":
			var include_buddy_space = 'include_buddy_space' in effect and effect['include_buddy_space']
			if 'condition_buddy_id' in effect:
				var buddy_id = effect['condition_buddy_id']
				return performing_player.is_opponent_between_buddy(buddy_id, other_player, include_buddy_space)
			elif 'condition_any_of_buddy_ids' in effect:
				for buddy_id in effect['condition_any_of_buddy_ids']:
					if performing_player.is_opponent_between_buddy(buddy_id, other_player, include_buddy_space):
						return true
				return false
			else:
				# Use default buddy id.
				return performing_player.is_opponent_between_buddy("", other_player, include_buddy_space)
		elif condition == "opponent_buddy_in_range":
			var buddy_id = effect['condition_buddy_id']
			var require_not_immune = 'condition_extra' in effect and effect['condition_extra'] == "buddy_not_immune_to_flip"
			if not other_player.is_buddy_in_play(buddy_id):
				return false
			if require_not_immune and other_player.strike_stat_boosts.buddy_immune_to_flip:
				return false
			if not active_strike:
				return false
			var buddy_location = other_player.get_buddy_location(buddy_id)
			var attack_card = active_strike.get_player_card(performing_player)
			return is_location_in_range(performing_player, attack_card, buddy_location) or performing_player.is_in_location(buddy_location)
		elif condition == "boost_space_in_range_towards_opponent":
			if not active_strike:
				return false
			var this_boost_location = performing_player.get_boost_location(effect['card_id'])
			var attack_card = active_strike.get_player_card(performing_player)

			# Check if boost is toward the opponent
			var self_pos = get_attack_origin(performing_player, other_player.arena_location)
			var opponent_pos = other_player.get_closest_occupied_space_to(performing_player.arena_location)
			if self_pos < opponent_pos and self_pos > this_boost_location:
				return false
			elif self_pos > opponent_pos and self_pos < this_boost_location:
				return false

			return is_location_in_range(performing_player, attack_card, this_boost_location)
		elif condition == "buddy_space_unoccupied":
			var buddy_id = ""
			if 'condition_buddy_id' in effect:
				buddy_id = effect['condition_buddy_id']
			if not performing_player.is_buddy_in_play(buddy_id):
				return false

			var buddy_location = performing_player.get_buddy_location(buddy_id)
			if performing_player.is_in_location(buddy_location) or other_player.is_in_location(buddy_location):
				return false

			return true
		elif condition == "opponent_at_edge_of_arena":
			return other_player.is_at_edge_of_arena()
		elif condition == "opponent_at_location":
			var location = effect['condition_detail']
			return other_player.is_in_location(location)
		elif condition == "opponent_at_max_range":
			assert(active_strike)
			var max_range = get_total_max_range(performing_player)
			var origin = get_attack_origin(performing_player, other_player.arena_location)
			return other_player.is_in_range_of_location(origin, max_range, max_range)
		elif condition == "opponent_at_min_range":
			assert(active_strike)
			var min_range = get_total_min_range(performing_player)
			var origin = get_attack_origin(performing_player, other_player.arena_location)
			return other_player.is_in_range_of_location(origin, min_range, min_range)
		elif condition == "opponent_stunned":
			return active_strike.is_player_stunned(other_player)
		elif condition == "has_continuous_boost":
			return performing_player.continuous_boosts.size() > 0
		elif condition == "has_continuous_boost_attack":
			if performing_player.continuous_boosts.size() == 0:
				return false
			if not active_strike:
				return false
			var attack_card = active_strike.get_player_card(performing_player)
			return attack_card != null and attack_card.definition['type'] in ["special", "ultra"]
		elif condition == "min_continuous_boosts":
			var amount = effect['condition_amount']
			return performing_player.continuous_boosts.size() >= amount
		elif condition == "min_continuous_boosts_attack":
			var amount = effect['condition_amount']
			if performing_player.continuous_boosts.size() < amount:
				return false
			if not active_strike:
				return false
			var attack_card = active_strike.get_player_card(performing_player)
			return attack_card != null and attack_card.definition['type'] in ["special", "ultra"]
		elif condition == "pooky_gambling_normals":
			if not active_strike:
				return false
			if not performing_player.strike_stat_boosts.pooky_normals_get_bonus:
				return false
			var attack_card = active_strike.get_player_card(performing_player)
			return attack_card != null and attack_card.definition['type'] == "normal"
		elif condition == "min_gauge":
			var amount = effect['condition_amount']
			return performing_player.gauge.size() >= amount
		elif condition == "overdrive_empty":
			return performing_player.overdrive.size() == 0
		elif condition == "range":
			var amount = effect['condition_amount']
			var origin = get_attack_origin(performing_player, other_player.arena_location)
			return other_player.is_in_range_of_location(origin, amount, amount)
		elif condition == "range_from_self":
			var amount = effect['condition_amount']
			var origin = performing_player.get_closest_occupied_space_to(other_player.arena_location)
			return other_player.is_in_range_of_location(origin, amount, amount)
		elif condition == "range_greater_or_equal":
			var amount = effect['condition_amount']
			var origin = get_attack_origin(performing_player, other_player.arena_location)
			var farthest_point = other_player.get_furthest_edge_from(origin)
			var distance = abs(origin - farthest_point)
			return distance >= amount
		elif condition == "range_multiple":
			var min_amount = effect["condition_amount_min"]
			var max_amount = effect["condition_amount_max"]
			var origin = get_attack_origin(performing_player, other_player.arena_location)
			return other_player.is_in_range_of_location(origin, min_amount, max_amount)
		elif condition == "strike_x_greater_than":
			var amount = effect['condition_amount']
			return performing_player.strike_stat_boosts.strike_x > amount
		elif condition == "was_hit":
			return performing_player.strike_stat_boosts.was_hit
		elif condition == "was_not_hit":
			return not performing_player.strike_stat_boosts.was_hit
		elif condition == "was_wild_swing":
			if active_strike:
				var detail = effect.get("condition_detail", false)
				var ignore_if_invalid_by_choice = detail and detail == "ignore_if_invalid_by_choice"
				if local_conditions and ignore_if_invalid_by_choice and local_conditions.invalid_by_choice:
					return false
				return active_strike.get_player_wild_strike(performing_player)
			return false
		elif condition == "was_not_wild_swing":
			if active_strike:
				return not active_strike.get_player_wild_strike(performing_player)
			return false
		elif condition == "was_strike_from_gauge":
			return active_strike.get_player_strike_from_gauge(performing_player)
		elif condition == "was_set_from_boosts":
			return active_strike.get_player_set_from_boosts(performing_player)
		elif condition == "is_critical":
			return performing_player.strike_stat_boosts.critical
		elif condition == "is_not_critical":
			return not performing_player.strike_stat_boosts.critical
		elif condition == "is_infused":
			return performing_player.is_infused()
		elif condition == "is_not_infused":
			return not performing_player.is_infused()
		elif condition == "choose_cards_from_top_deck_action":
			return decision_info.action == effect["condition_details"]
		elif condition == "total_powerup_greater_or_equal":
			var amount = effect["condition_amount"]
			var positive_boosted_power = performing_player.strike_stat_boosts.power_positive_only
			return positive_boosted_power >= amount
		elif condition == "opponent_total_guard_greater_or_equal":
			var amount = effect["condition_amount"]
			var total_guard = get_total_guard(other_player)
			return total_guard >= amount
		elif condition == "no_sealed_copy_of_attack":
			var card_id = active_strike.get_player_card(performing_player).definition["id"]
			for sealed_card in performing_player.sealed:
				if sealed_card.definition["id"] == card_id:
					return false
			return true
		elif condition == "speed_greater_than":
			if effect['condition_amount'] == "OPPONENT_SPEED":
				return get_total_speed(performing_player) > get_total_speed(other_player)
			else:
				return get_total_speed(performing_player) > effect['condition_amount']
		elif condition == "opponent_speed_less_or_equal":
			return get_total_speed(other_player) <= effect['condition_amount']
		elif condition == "spent_gauge_this_strike":
			return performing_player.gauge_spent_this_strike > 0
		elif condition == "top_discard_is_continous_boost":
			var top_discard_card = performing_player.get_top_discard_card()
			if top_discard_card:
				return top_discard_card.definition['boost']['boost_type'] == "continuous"
			else:
				return false
		elif condition == "opponent_top_discard_is_special":
			var top_discard_card = other_player.get_top_discard_card()
			if top_discard_card:
				return top_discard_card.definition['type'] == "special"
			else:
				return false
		elif condition == "can_continuous_boost_from_gauge":
			return performing_player.can_boost_something(['gauge'], 'continuous')
		elif condition == "not_discarding_boost":
			return active_boost and not active_boost.discard_on_cleanup
		elif condition == "not_sustained":
			var boost_card_id = effect["condition_card_id"]
			for card_id in performing_player.sustained_boosts:
				var card = card_db.get_card(card_id)
				if card.definition['id'] == boost_card_id:
					return false
			return true
		elif condition == "discarded_copy_of_attack":
			var card = active_strike.get_player_card(performing_player)
			return performing_player.get_copy_in_discards(card.definition['id']) != -1
		elif condition == "boost_in_play_or_parents":
			var boost_name = effect["condition_detail"]
			for card in performing_player.continuous_boosts:
				if card.definition['boost']['display_name'] == boost_name:
					return true
			var check_parent_boost = active_boost
			while check_parent_boost:
				if check_parent_boost.card.definition['boost']['display_name'] == boost_name:
					return true
				check_parent_boost = check_parent_boost.parent_boost
			return false
		elif condition == "same_card_as_boost_in_hand":
			assert(active_boost)
			return performing_player.is_card_in_hand_match_normals(active_boost.card)
		elif condition == "boosted_from_gauge":
			assert(active_boost)
			return active_boost.boosted_from_gauge
		elif condition == "boost_is_immediate":
			# The boost currently resolving is an Instant (immediate) boost.
			if not active_boost:
				return false
			return active_boost.card.definition['boost']['boost_type'] == "immediate"
		elif condition == "has_once_per_game_resource":
			return performing_player.once_per_game_resource > 0
		else:
			assert(false, "Unimplemented condition")
		# Unmet condition
		return false
	return true



func wait_for_mid_strike_boost():
	return game_state == Enums.GameState.GameState_PlayerDecision and decision_info.type == Enums.DecisionType.DecisionType_BoostNow

# Optional "amount" for the topdeck discard effects. Defaults to a single card
# so the many existing uses that omit it are unchanged.
func _topdeck_discard_amount(performing_player : Player, effect) -> int:
	if not ('amount' in effect):
		return 1
	return max(performing_player.resolve_effect_amount(effect), 0)

func handle_strike_effect(card_id : int, effect, performing_player : Player):
	printlog("STRIKE: Handling effect %s" % [effect])
	if 'for_other_player' in effect:
		performing_player = _get_player(get_other_player(performing_player.my_id))
	# Track who caused this effect for discard source checking (e.g. Eugenia passive).
	# An explicit _source_player_id wins, since the performing player may be the
	# opponent resolving a choice that the source player's effect gave them.
	var effect_source_id : int = effect.get('_source_player_id', performing_player.my_id)
	_last_effect_source_player_id = effect_source_id
	if 'character_effect' in effect and effect['character_effect']:
		performing_player.strike_stat_boosts.active_character_effects.append(effect)
		create_event(Enums.EventType.EventType_Strike_CharacterEffect, performing_player.my_id, card_id, "", effect)
	var local_conditions = LocalStrikeConditions.new()
	var performing_start = performing_player.arena_location
	var opposing_player : Player = _get_player(get_other_player(performing_player.my_id))
	var other_start = opposing_player.arena_location
	var buddy_start = performing_player.get_buddy_location()
	var and_handled_elsewhere = false
	match effect['effect_type']:
		StrikeEffects.ActivateNonExceedOverdrive:
			performing_player.non_exceed_overdrive_active = true
		StrikeEffects.AddAttackEffect:
			var effect_to_add = effect['added_effect']
			var to_add_timing = effect['added_effect']['timing']
			# handle passives immediately if appropriate
			if to_add_timing == 'during_strike' and (active_strike and active_strike.strike_state >= StrikeState.StrikeState_DuringStrikeBonuses):
				handle_strike_effect(card_id, effect_to_add, performing_player)
			else:
				var current_timing = get_current_strike_timing()
				var is_current_timing_player = true
				if current_timing in ['before', 'hit', 'after', 'cleanup']:
					is_current_timing_player = get_current_strike_timing_player_id() == performing_player.my_id
				effect_to_add['card_id'] = card_id
				if current_timing == to_add_timing and is_current_timing_player:
					# Add it into the current remaining effects list.
					add_remaining_effect(effect_to_add)
				else:
					performing_player.strike_stat_boosts.added_attack_effects.append(effect_to_add)
		StrikeEffects.AddAttackTriggers:
			var card_ids = effect["discarded_card_ids"]
			var include_passive = effect.get("include_passive", false)
			add_attack_triggers(performing_player, card_ids, true, include_passive)
		StrikeEffects.AddBoostToGaugeOnStrikeCleanup:
			if card_id == -1:
				assert(false, "ERROR: Unimplemented path to add_boost_to_gauge_on_strike_cleanup")
			if 'not_immediate' in effect and effect['not_immediate']:
				var card = card_db.get_card(card_id)
				var card_name = card_db.get_card_name(card.id)
				performing_player.add_boost_to_gauge_on_strike_cleanup(card_id)
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "'s boosted card %s will go to gauge." % _log_card_name(card_name))
			else:
				# Most effects that use this expect it to be added to gauge immediately
				var card = card_db.get_card(card_id)
				var card_name = card_db.get_card_name(card.id)
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "adds boosted card %s to gauge." % _log_card_name(card_name))
				performing_player.remove_from_continuous_boosts(card, "gauge")
		StrikeEffects.AddBoostToGaugeOnMove:
			if card_id == -1:
				assert(false)
				printlog("ERROR: Unimplemented path to add_boost_to_gauge_on_move")
			performing_player.set_add_boost_to_gauge_on_move(card_id)
		StrikeEffects.AddBoostToOverdriveDuringStrikeImmediately:
			if card_id == -1:
				assert(false)
				printlog("ERROR: Unimplemented path to add_boost_to_overdrive_during_strike_immediately")
			var card = card_db.get_card(card_id)
			var card_name = card_db.get_card_name(card.id)
			_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "adds boosted card %s to overdrive." % _log_card_name(card_name))
			performing_player.remove_from_continuous_boosts(card, "overdrive")
		StrikeEffects.AddHandToGauge:
			performing_player.add_hand_to_gauge()
		StrikeEffects.AddOpponentStrikeToGauge:
			opposing_player.strike_stat_boosts.move_strike_to_opponent_gauge = true
			handle_strike_attack_immediate_removal(opposing_player)
		StrikeEffects.AddPassive:
			var passive_name = effect["passive"]
			if performing_player.passive_effects.get(passive_name):
				performing_player.passive_effects[passive_name] += 1
			else:
				performing_player.passive_effects[passive_name] = 1
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "now %s." % effect['description'])
		StrikeEffects.AddRecursiveChoiceForOpponent:
			var recursive_effect = effect["recursive_effect"].duplicate(true)
			for choice in recursive_effect[StrikeEffects.Choice]:
				if choice.get("recursive"):
					choice["per_card_effect"] = effect.duplicate(true)
			do_effect_if_condition_met(opposing_player, card_id, recursive_effect, null)
		StrikeEffects.AddSetAsideCardToDeck:
			var card_name = performing_player.get_set_aside_card(effect['id']).definition['display_name']
			_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "will draw the set-aside card %s." % _log_card_name(card_name))
			performing_player.add_set_aside_card_to_deck(effect['id'])
		StrikeEffects.AddToSetAsideImmediately:
			var card_definition_id = effect['card_id']
			var card_def = CardDataManager.get_card(card_definition_id)
			if card_def:
				# Must use the seeded RNG so both online clients generate the same id.
				var next_id = get_random_int() % 100000 + 1000000
				while card_db.id_exists(next_id):
					next_id += 1
				var image_atlas = performing_player.get_deck_image_atlas_for(card_definition_id)
				var new_card = GameCard.new(next_id, card_def, performing_player.my_id, image_atlas, 0)
				card_db.add_card(new_card)
				performing_player.add_to_set_aside(new_card)
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "adds %s to set-aside (Wonderland)." % _log_card_name(new_card.definition['display_name']))
		StrikeEffects.AddStrikeToGaugeAfterCleanup:
			if active_strike.extra_attack_in_progress:
				active_strike.extra_attack_data.extra_attack_always_go_to_gauge = true
			else:
				performing_player.strike_stat_boosts.always_add_to_gauge = true
		StrikeEffects.AddStrikeToOverdriveAfterCleanup:
			performing_player.strike_stat_boosts.always_add_to_overdrive = true
			handle_strike_attack_immediate_removal(performing_player)
		StrikeEffects.AddToGaugeBoostPlayCleanup:
			if active_boost.card.definition['boost']['boost_type'] == "continuous":
				active_boost.discard_on_cleanup = true
			active_boost.cleanup_to_gauge_card_ids.append(card_id)
		StrikeEffects.AddToGaugeImmediately:
			var card = card_db.get_card(card_id)
			var card_name = card_db.get_card_name(card.id)
			_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "adds boosted card %s to gauge." % _log_card_name(card_name))
			performing_player.remove_from_continuous_boosts(card, "gauge")
		StrikeEffects.AddToGaugeImmediatelyMidStrikeUndoEffects:
			var card = card_db.get_card(card_id)
			var card_name = card_db.get_card_name(card.id)
			_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "adds boosted card %s to gauge." % _log_card_name(card_name))
			performing_player.remove_from_continuous_boosts(card, "gauge")
		StrikeEffects.AddBottomDiscardToGauge:
			var amount = 1
			if 'amount' in effect:
				amount = effect['amount']

			var actual_amount = min(amount, len(performing_player.discards))
			if actual_amount > 0:
				var card_ids = []
				for i in range(0, actual_amount):
					card_ids.append(performing_player.discards[i].id)
				var card_names = card_db.get_card_names(card_ids)
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "adds the bottom %s card(s) of their discards to gauge: %s." % [amount, _log_card_name(card_names)])
				performing_player.add_top_discard_to_gauge(amount, true)
			else:
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "has no cards in their discard pile to add to gauge.")
		StrikeEffects.AddBottomDiscardToHand:
			var amount = 1
			if 'amount' in effect:
				amount = effect['amount']

			var actual_amount = min(amount, len(performing_player.discards))
			if actual_amount > 0:
				var card_ids = []
				for i in range(0, actual_amount):
					card_ids.append(performing_player.discards[i].id)
				var card_names = card_db.get_card_names(card_ids)
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "adds the bottom %s card(s) of their discards to hand: %s." % [amount, _log_card_name(card_names)])
				performing_player.add_top_discard_to_gauge(amount, true, "hand")
			else:
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "has no cards in their discard pile to add to hand.")
		StrikeEffects.AddTopDeckToBottom:
			performing_player.add_top_deck_to_bottom()
		StrikeEffects.AddTopDeckToGauge:
			var target_player = performing_player
			if 'opponent' in effect and effect['opponent']:
				target_player = opposing_player
			var amount = 1
			if 'amount' in effect:
				amount = effect['amount']
				if str(amount) == "num_discarded_card_ids":
					amount = len(effect['discarded_card_ids'])
				elif str(amount) == "force_spent_this_turn":
					amount = performing_player.total_force_spent_this_turn

			var actual_amount = min(amount, len(target_player.deck))
			if actual_amount > 0:
				var card_names = _card_list_to_string(target_player.deck.slice(0, actual_amount))
				_append_log_full(Enums.LogType.LogType_CardInfo, target_player, "adds the top %s card(s) of their deck to gauge: %s." % [amount, _log_card_name(card_names)])
				target_player.add_top_deck_to_gauge(amount)
			else:
				_append_log_full(Enums.LogType.LogType_CardInfo, target_player, "has no cards in their deck to add to gauge.")
		StrikeEffects.AddTopDiscardToGauge:
			var amount = 1
			if 'amount' in effect:
				amount = effect['amount']

			var target_player = performing_player
			if effect.get("opponent"):
				target_player = opposing_player

			var actual_amount = min(amount, len(target_player.discards))
			if actual_amount > 0:
				var card_ids = []
				for i in range(target_player.discards.size() - 1, target_player.discards.size() - 1 - actual_amount, -1):
					card_ids.append(target_player.discards[i].id)
				var card_names = card_db.get_card_names(card_ids)
				_append_log_full(Enums.LogType.LogType_CardInfo, target_player, "adds the top %s card(s) of their discards to gauge: %s." % [amount, _log_card_name(card_names)])
				target_player.add_top_discard_to_gauge(amount)
			else:
				_append_log_full(Enums.LogType.LogType_CardInfo, target_player, "has no cards in their discard pile to add to gauge.")
		StrikeEffects.AddTopDiscardToOverdrive:
			var amount = 1
			if 'amount' in effect:
				amount = effect['amount']

			var actual_amount = min(amount, len(performing_player.discards))
			if actual_amount > 0:
				var card_ids = []
				for i in range(performing_player.discards.size() - 1, -1, -1):
					card_ids.append(performing_player.discards[i].id)
				var card_names = card_db.get_card_names(card_ids)
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "adds the top %s card(s) of their discards to overdrive: %s." % [amount, _log_card_name(card_names)])
				performing_player.add_top_discard_to_overdrive(amount)
			else:
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "has no cards in their discard pile to add to overdrive.")
		StrikeEffects.Advance:
			decision_info.clear()
			decision_info.source = StrikeEffects.Advance
			decision_info.amount = effect['amount']
			decision_info.limitation = { 'and': null }
			if 'and' in effect:
				decision_info.limitation['and'] = effect['and']
				# and effect is handled by internal version
				and_handled_elsewhere = true

			var stop_on_space = -1
			if 'stop_on_buddy_space' in effect:
				var buddy_location = performing_player.get_buddy_location(effect['stop_on_buddy_space'])
				if buddy_location != performing_player.arena_location and buddy_location != opposing_player.arena_location:
					stop_on_space = buddy_location

			var effects = performing_player.get_character_effects_at_timing("on_advance_or_close")
			for sub_effect in effects:
				do_effect_if_condition_met(performing_player, -1, sub_effect, null)
			if game_state != Enums.GameState.GameState_PlayerDecision:
				var advance_effect = effect.duplicate()
				advance_effect['effect_type'] = StrikeEffects.AdvanceInternal
				advance_effect['stop_on_space'] = stop_on_space
				handle_strike_effect(card_id, advance_effect, performing_player)
		StrikeEffects.AdvanceInternal:
			var amount = effect['amount']
			if str(amount) == "strike_x":
				amount = performing_player.strike_stat_boosts.strike_x
			amount += performing_player.strike_stat_boosts.increase_movement_effects_by

			var stop_on_space = -1
			if 'stop_on_space' in effect:
				stop_on_space = effect['stop_on_space']
			var previous_location = performing_player.arena_location
			performing_player.advance(amount, stop_on_space, effect.get('stop_after_passing_opponent', false))
			var new_location = performing_player.arena_location
			var advance_amount = abs(performing_start - new_location)
			_append_log_full(Enums.LogType.LogType_CharacterMovement, performing_player, "advances %s, moving from space %s to %s." % [str(amount), str(previous_location), str(new_location)])
			if (performing_start < other_start and new_location > other_start) or (performing_start > other_start and new_location < other_start):
				# The opponent's space doesn't count as one you move through
				advance_amount -= 1
				local_conditions.advanced_through = true
				handle_advanced_through(performing_player, opposing_player)
				performing_player.moved_past_this_strike = true
				if performing_player.strike_stat_boosts.range_includes_if_moved_past:
					performing_player.strike_stat_boosts.range_includes_opponent = true
					_append_log_full(Enums.LogType.LogType_Effect, performing_player, "advanced through the opponent, putting them in range!")
			if ((performing_player.is_in_or_left_of_location(buddy_start, performing_start) and performing_player.is_in_or_right_of_location(buddy_start, new_location)) or
					(performing_player.is_in_or_right_of_location(buddy_start, performing_start) and performing_player.is_in_or_left_of_location(buddy_start, new_location))):
				local_conditions.advanced_through_buddy = true
			local_conditions.movement_amount = advance_amount
			_increment_bonus_move_counters(performing_player, advance_amount)
		StrikeEffects.Armorup:
			performing_player.strike_stat_boosts.armor += effect['amount']
			create_event(Enums.EventType.EventType_Strike_ArmorUp, performing_player.my_id, effect['amount'])
		StrikeEffects.ArmorupDamageDealt:
			# If Tenacious Mist can be used as an additional attack, this implementation will be incorrect for that case
			var damage_dealt = active_strike.get_damage_taken(opposing_player)
			performing_player.strike_stat_boosts.armor += damage_dealt
			create_event(Enums.EventType.EventType_Strike_ArmorUp, performing_player.my_id, damage_dealt)
		StrikeEffects.ArmorupBonusArmorCounters:
			# Armor from bonus_armor_counters is now calculated dynamically in get_total_armor.
			# This effect only creates the event for UI feedback.
			var counter_amount = performing_player.bonus_armor_counters
			if counter_amount > 0:
				create_event(Enums.EventType.EventType_Strike_ArmorUp, performing_player.my_id, counter_amount)
		StrikeEffects.PowerupBonusMovePowerCounters:
			# Power from card-level move counters is calculated dynamically in get_total_power.
			# This effect only creates the event for UI feedback.
			var power_counter_amount = 0
			for boost in performing_player.continuous_boosts:
				power_counter_amount += boost.get_meta('bonus_move_power_counters', 0)
			if power_counter_amount > 0:
				create_event(Enums.EventType.EventType_Strike_PowerUp, performing_player.my_id, power_counter_amount)
		StrikeEffects.ArmorupBonusMoveArmorCounters:
			# Armor from card-level move counters is calculated dynamically in get_total_armor.
			# This effect only creates the event for UI feedback.
			var move_armor_counter_amount = 0
			for boost in performing_player.continuous_boosts:
				move_armor_counter_amount += boost.get_meta('bonus_move_armor_counters', 0)
			if move_armor_counter_amount > 0:
				create_event(Enums.EventType.EventType_Strike_ArmorUp, performing_player.my_id, move_armor_counter_amount)
		StrikeEffects.IncrementBonusMovePowerCounters, StrikeEffects.IncrementBonusMoveArmorCounters:
			# Counters accumulate during actual movement (see AdvanceInternal / Close / Retreat / MoveToSpace).
			# This effect is a no-op when invoked directly; it exists so the boost is recognized as active.
			pass
		StrikeEffects.ResetBonusMovePowerCounters:
			for boost in performing_player.continuous_boosts:
				boost.set_meta('bonus_move_power_counters', 0)
		StrikeEffects.ResetBonusMoveArmorCounters:
			for boost in performing_player.continuous_boosts:
				boost.set_meta('bonus_move_armor_counters', 0)
		StrikeEffects.ArmorupCurrentPower:
			var current_power = get_total_power(performing_player)
			performing_player.strike_stat_boosts.armor += current_power
			create_event(Enums.EventType.EventType_Strike_ArmorUp, performing_player.my_id, current_power)
		StrikeEffects.ArmorupTimesGauge:
			var amount = performing_player.gauge.size() * effect['amount']
			performing_player.strike_stat_boosts.armor += amount
			create_event(Enums.EventType.EventType_Strike_ArmorUp, performing_player.my_id, amount)
		StrikeEffects.ArmorupOpponentPerForceSpentThisTurn:
			var amount = performing_player.total_force_spent_this_turn * effect['amount']
			opposing_player.strike_stat_boosts.armor += amount
			create_event(Enums.EventType.EventType_Strike_ArmorUp, opposing_player.my_id, amount)
		StrikeEffects.ArmorupPerContinuousBoost:
			var amount = effect["amount"] * performing_player.get_boosts().size()
			performing_player.strike_stat_boosts.armor += amount
			create_event(Enums.EventType.EventType_Strike_ArmorUp, performing_player.my_id, amount)
		StrikeEffects.AttackCopyGaugeOrTransformBecomesEx:
			performing_player.strike_stat_boosts.attack_copy_gauge_or_transform_becomes_ex = true
		StrikeEffects.AttackDoesNotHit:
			var affected_player = performing_player
			if 'opponent' in effect and effect['opponent']:
				affected_player = opposing_player
			affected_player.strike_stat_boosts.attack_does_not_hit = true
			if 'hide_notice' not in effect or not effect['hide_notice']:
				create_event(Enums.EventType.EventType_Strike_AttackDoesNotHit, affected_player.my_id, card_id)
		StrikeEffects.AttackIncludesRange:
			performing_player.strike_stat_boosts.attack_includes_ranges.append(effect['amount'])
		StrikeEffects.AttackIsEx:
			performing_player.strike_stat_boosts.set_ex()
			create_event(Enums.EventType.EventType_Strike_ExUp, performing_player.my_id, card_id)
		StrikeEffects.BecomeWide:
			performing_player.extra_width = 1
			var new_form_string = "3 spaces wide"
			if 'description' in effect:
				new_form_string = effect['description']
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "is now %s!" % new_form_string)
			create_event(Enums.EventType.EventType_BecomeWide, performing_player.my_id, 0, "", "Tinker Tank")
		StrikeEffects.BlockOpponentMove:
			_append_log_full(Enums.LogType.LogType_Effect, opposing_player, "is prevented from moving.")
			# Track each source so one leaving play doesn't lift another's block.
			# Strike-collected boost effects carry their source in effect["card_id"].
			var block_source_id = effect.get("card_id", card_id)
			if block_source_id != -1 and block_source_id not in opposing_player.block_move_source_ids:
				opposing_player.block_move_source_ids.append(block_source_id)
			opposing_player.cannot_move = true
			create_event(Enums.EventType.EventType_BlockMovement, opposing_player.my_id, card_id)
		StrikeEffects.RemoveBlockOpponentMove:
			var unblock_ids = []
			for unblock_id in [card_id, effect.get("card_id", -1)]:
				if unblock_id != -1:
					unblock_ids.append(unblock_id)
			if unblock_ids.is_empty():
				opposing_player.block_move_source_ids.clear()
			for unblock_id in unblock_ids:
				opposing_player.block_move_source_ids.erase(unblock_id)
			if opposing_player.block_move_source_ids.is_empty():
				_append_log_full(Enums.LogType.LogType_Effect, opposing_player, "is no longer prevented from moving.")
				opposing_player.cannot_move = false
		StrikeEffects.BlockOpponentAdvanceClose:
			_append_log_full(Enums.LogType.LogType_Effect, opposing_player, "cannot advance or close.")
			opposing_player.cannot_advance_or_close = true
			create_event(Enums.EventType.EventType_BlockMovement, opposing_player.my_id, card_id)
		StrikeEffects.RemoveBlockOpponentAdvanceClose:
			_append_log_full(Enums.LogType.LogType_Effect, opposing_player, "can advance and close again.")
			opposing_player.cannot_advance_or_close = false
		StrikeEffects.BonusAction:
			# You cannot take bonus actions during a strike.
			if not active_strike:
				active_boost.action_after_boost = true
				performing_player.strike_action_disabled = false
		StrikeEffects.BoostAdditional:
			assert(active_boost, "ERROR: Additional boost effect when a boost isn't in play")

			if 'discard_this_first' in effect and effect['discard_this_first']:
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "discards the boosted card %s." % active_boost.card.definition['display_name'])
				active_boost.discarded_already = true
				performing_player.add_to_discards(active_boost.card)

			var valid_zones = ['hand']
			if 'valid_zones' in effect:
				valid_zones = effect['valid_zones']
			var ignore_costs = 'ignore_costs' in effect and effect['ignore_costs']
			if performing_player.can_boost_something(valid_zones, effect['limitation'], ignore_costs):
				create_event(Enums.EventType.EventType_ForceStartBoost, performing_player.my_id, 0, "", valid_zones, effect['limitation'], ignore_costs)
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_BoostNow
				decision_info.player = performing_player.my_id
				decision_info.valid_zones = valid_zones
				decision_info.limitation = effect['limitation']
				decision_info.ignore_costs = ignore_costs
			else:
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "has no cards available to boost.")
		StrikeEffects.BoostAppliesIfOnBuddy:
			if card_id == -1:
				assert(false)
				printlog("ERROR: Unimplemented path to boost_applies_if_on_buddy")
			performing_player.set_boost_applies_if_on_buddy(card_id)
		StrikeEffects.BoostFromExtra:
			# This effect is expected to be a character action.
			if performing_player.can_boost_something(['extra'], effect['limitation']):
				create_event(Enums.EventType.EventType_ForceStartBoost, performing_player.my_id, 0, "", ['extra'], effect['limitation'])
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_BoostNow
				decision_info.player = performing_player.my_id
				decision_info.valid_zones = ['extra']
				decision_info.limitation = effect['limitation']
			else:
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "has no valid extra cards to boost with.")
		StrikeEffects.BoostFromGauge:
			# This effect is expected to be a character action.
			if performing_player.can_boost_something(['gauge'], effect['limitation']):
				create_event(Enums.EventType.EventType_ForceStartBoost, performing_player.my_id, 0, "", ['gauge'], effect['limitation'])
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_BoostNow
				decision_info.player = performing_player.my_id
				decision_info.valid_zones = ['gauge']
				decision_info.limitation = effect['limitation']
			else:
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "has no valid cards in gauge to boost with.")
		StrikeEffects.BoostDiscardedOverdrive:
			assert(active_overdrive)
			# Doing the boost here in handle_strike_effect is awkward as do_boost is ideal
			# Instead, set a flag and do it on overdrive cleanup.
			active_overdrive_boost_top_discard_on_cleanup = true
		StrikeEffects.BoostMultiple:
			var valid_zones = ['hand']
			if 'valid_zones' in effect:
				valid_zones = effect['valid_zones']
			var amount = effect['amount']
			var shuffle_discard_after = false
			if 'shuffle_discard_after' in effect:
				shuffle_discard_after = effect['shuffle_discard_after']
			var ignore_costs = false
			if 'ignore_costs' in effect:
				ignore_costs = effect['ignore_costs']
			if performing_player.can_boost_something(valid_zones, effect['limitation']):
				create_event(Enums.EventType.EventType_ForceStartBoost, performing_player.my_id, amount, "", valid_zones, effect['limitation'], ignore_costs)
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_BoostNow
				decision_info.amount = amount
				decision_info.player = performing_player.my_id
				decision_info.valid_zones = valid_zones
				decision_info.limitation = effect['limitation']
				decision_info.ignore_costs = ignore_costs
				decision_info.extra_info = shuffle_discard_after
				performing_player.cancel_blocked_this_turn = true
			else:
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "has no cards available to boost.")
		StrikeEffects.BoostOrRevealHand:
			# This effect is expected to be a character action.
			if performing_player.can_boost_something(['hand'], effect['limitation']):
				create_event(Enums.EventType.EventType_ForceStartBoost, performing_player.my_id, 0, "", ['hand'], effect['limitation'])
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_BoostNow
				decision_info.player = performing_player.my_id
				decision_info.valid_zones = ['hand']
				decision_info.limitation = effect['limitation']
			else:
				if "strike_instead_of_reveal" in effect and effect["strike_instead_of_reveal"]:
					change_game_state(Enums.GameState.GameState_WaitForStrike)
					decision_info.clear()
					decision_info.type = Enums.DecisionType.DecisionType_StrikeNow
					decision_info.player = performing_player.my_id
					if active_boost:
						# Don't send the event now, we're processing a boost.
						# That has code to set flags on the active_boost to strike after the boost.
						# There could be more effects before the strike occurs, so wait on the event until then
						# and we don't want to send it twice.
						pass
					else:
						create_event(Enums.EventType.EventType_ForceStartStrike, performing_player.my_id, 0)
						if active_post_action_effect:
							post_action_interruption = true
				else:
					_append_log_full(Enums.LogType.LogType_Effect, performing_player, "has no valid cards in hand to boost with.")
					performing_player.reveal_hand()
		StrikeEffects.BoostSpecificCard:
			var boost_name = effect['boost_name']
			var boost_card_id = -1
			for card in performing_player.hand:
				if card.definition['boost']['display_name'] == boost_name:
					boost_card_id = card.id
					break
			if boost_card_id != -1:
				# Have to set this for do_boost to behave, though it's not technically a decision
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_BoostNow
				decision_info.player = performing_player.my_id
				decision_info.valid_zones = ['hand']
				decision_info.limitation = ""
				decision_info.ignore_costs = false
				create_event(Enums.EventType.EventType_EffectDoBoost, performing_player.my_id, boost_card_id)
		StrikeEffects.BoostThisThenSustain:
			# This effect is expected to be mid-strike.
			assert(active_strike)
			if active_boost == null and len(opposing_player.get_counter_boost_effects()) > 0:
				# The opponent may counter this boost (e.g. Geoffrey), so resolve it as a boost
				# for counters first. The conversion finishes in _finish_strike_card_conversion_boost.
				var conversion_boost = Boost.new()
				conversion_boost.playing_player = performing_player
				conversion_boost.card = card_db.get_card(card_id)
				conversion_boost.strike_card_conversion_effect = effect
				active_boost = conversion_boost
				continue_resolve_boost()
				if active_boost == conversion_boost:
					# Paused on a counter decision; the strike must resume once it finishes.
					conversion_boost.strike_card_conversion_resume_strike = true
			else:
				_do_boost_this_then_sustain(performing_player, card_id, effect)
		StrikeEffects.BoostThenSustain:
			# This effect is expected to be mid-strike.
			assert(active_strike)
			var valid_zones = ['hand']
			if 'valid_zones' in effect:
				valid_zones = effect['valid_zones']
			var ignore_costs = false
			if 'ignore_costs' in effect:
				ignore_costs = effect['ignore_costs']
			var bonus_effect = null
			if 'play_boost_effect' in effect:
				bonus_effect = effect['play_boost_effect']
			if performing_player.can_boost_something(valid_zones, effect['limitation']):
				create_event(Enums.EventType.EventType_ForceStartBoost, performing_player.my_id, 0, "", valid_zones, effect['limitation'], ignore_costs)
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_BoostNow
				decision_info.player = performing_player.my_id
				decision_info.valid_zones = valid_zones
				decision_info.limitation = effect['limitation']
				decision_info.ignore_costs = ignore_costs
				decision_info.bonus_effect = bonus_effect
				var sustain = true
				if 'sustain' in effect and not effect['sustain']:
					sustain = false
				performing_player.sustain_next_boost = sustain
				performing_player.cancel_blocked_this_turn = true
			else:
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "has no cards available to boost.")
		StrikeEffects.BoostThenSustainTopdeck:
			# This effect is expected to be mid-strike.
			assert(active_strike)
			var top_deck_card = performing_player.get_top_deck_card()
			if top_deck_card:
				var skip = false
				if 'discard_if_not_continuous' in effect and effect['discard_if_not_continuous']:
					if top_deck_card.definition['boost']['boost_type'] != "continuous":
						skip = true
						performing_player.discard_topdeck()

				if not skip:
					var sustain = true
					if 'sustain' in effect and not effect['sustain']:
						sustain = false
					performing_player.cancel_blocked_this_turn = true
					change_game_state(Enums.GameState.GameState_PlayerDecision)
					decision_info.clear()
					decision_info.type = Enums.DecisionType.DecisionType_ForceBoostSustainTopdeck
					decision_info.player = performing_player.my_id
					active_strike.remaining_forced_boosts_sustaining = sustain
					active_strike.remaining_forced_boosts = effect['amount']
					active_strike.remaining_forced_boosts_source = "topdeck"
					active_strike.remaining_forced_boosts_player_id = performing_player.my_id
			else:
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "has no cards in deck to boost with.")
		StrikeEffects.BoostThenSustainTopdiscard:
			# This effect is expected to be mid-strike.
			assert(active_strike)
			var boost_card_id = performing_player.get_top_continuous_boost_in_discard()
			if boost_card_id != -1:
				var sustain = true
				if 'sustain' in effect and not effect['sustain']:
					sustain = false
				performing_player.cancel_blocked_this_turn = true
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_ForceBoostSustainTopDiscard
				decision_info.player = performing_player.my_id
				active_strike.remaining_forced_boosts_sustaining = sustain
				var amount = effect['amount']
				if amount is String and amount == "DISCARDED_COUNT":
					amount = len(effect['discarded_card_ids'])
				active_strike.remaining_forced_boosts = amount
				active_strike.remaining_forced_boosts_source = "topdiscard"
				active_strike.remaining_forced_boosts_player_id = performing_player.my_id
			else:
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "has no cards in discards to boost with.")
		StrikeEffects.BoostThenStrike:
			# This effect is expected to be a character action.
			var valid_zones = ['hand']
			if 'valid_zones' in effect:
				valid_zones = effect['valid_zones']
			if performing_player.can_boost_something(valid_zones, effect['limitation']):
				create_event(Enums.EventType.EventType_ForceStartBoost, performing_player.my_id, 0, "", valid_zones, effect['limitation'])
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_BoostNow
				decision_info.player = performing_player.my_id
				decision_info.valid_zones = valid_zones
				decision_info.limitation = effect['limitation']
				performing_player.strike_on_boost_cleanup = true
				if 'wild_strike' in effect and effect['wild_strike']:
					performing_player.wild_strike_on_boost_cleanup = true
			else:
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "has no cards available to boost.")
				if not active_boost:
					create_event(Enums.EventType.EventType_ForceStartStrike, performing_player.my_id, 0)
				change_game_state(Enums.GameState.GameState_WaitForStrike)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_StrikeNow
				decision_info.player = performing_player.my_id
		StrikeEffects.BoostAsOverdrive:
			# This effect will occur after all start of turn stuff is done.
			# This will be carried out as a special forced character action that
			# automatically happens at that time.
			performing_player.effect_on_turn_start = {
				"effect_type": StrikeEffects.Choice,
				StrikeEffects.Choice: [
					{
						"effect_type": StrikeEffects.BoostAsOverdriveInternal,
						"limitation": effect['limitation'],
						"valid_zones": effect['valid_zones'],
					},
					{
						"effect_type": StrikeEffects.Pass,
						"suppress_and_description": true,
						"and": {
							"effect_type": StrikeEffects.TakeBonusActions,
							"amount": 1
						}
					}
				]
			}
		StrikeEffects.BoostAsOverdriveInternal:
			# All overdrive/start of turn stuff is done and the player chose to boost.
			# They may not have a continuous boost, but
			# they need the bonus action regardless as this is in a weird forced character action timing.
			var valid_zones = effect['valid_zones']
			var limitation = effect['limitation']
			performing_player.bonus_actions = 1
			if performing_player.can_boost_something(valid_zones, effect['limitation']):
				create_event(Enums.EventType.EventType_ForceStartBoost, performing_player.my_id, 0, "", valid_zones, limitation)
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_BoostNow
				decision_info.player = performing_player.my_id
				decision_info.valid_zones = valid_zones
				decision_info.limitation = limitation
			else:
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "has no cards available to boost for the overdrive effect.")
		StrikeEffects.BottomdeckFromHand:
			if len(performing_player.hand) > 0:
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_CardFromHandToGauge
				decision_info.player = performing_player.my_id
				decision_info.choice_card_id = card_id
				decision_info.destination = "bottomdeck"
				decision_info.valid_zones = ["hand"]
				var min_amount = effect['min_amount']
				var max_amount = effect['max_amount']
				if max_amount == -1:
					max_amount = len(performing_player.hand)
				decision_info.effect = {
					"min_amount": min_amount,
					"max_amount": max_amount,
				}
				if 'per_card_effect' in effect and effect['per_card_effect']:
					decision_info.bonus_effect = effect['per_card_effect']
				create_event(Enums.EventType.EventType_CardFromHandToGauge_Choice, performing_player.my_id, min_amount, "", max_amount)
		StrikeEffects.BuddyImmuneToFlip:
			performing_player.strike_stat_boosts.buddy_immune_to_flip = true
		StrikeEffects.CanSpendLifeForForce:
			performing_player.spend_life_for_force_amount = effect['amount']
		StrikeEffects.CanSpendLifeForGauge:
			performing_player.spend_life_for_gauge_amount = effect['amount']
		StrikeEffects.CannotDrawPassive:
			performing_player.cannot_draw += 1
			if performing_player.cannot_draw == 1:
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "cannot draw cards!")
		StrikeEffects.CannotGoBelowLife:
			performing_player.strike_stat_boosts.cannot_go_below_life = effect['amount']
		StrikeEffects.CannotStun:
			performing_player.strike_stat_boosts.cannot_stun = true
		StrikeEffects.CapAttackDamageTaken:
			performing_player.strike_stat_boosts.cap_attack_damage_taken = effect['amount']
		StrikeEffects.Choice:
			var multiple = 1
			if 'multiple_amount' in effect:
				multiple = effect['multiple_amount']
			var choice_player = performing_player
			if 'opponent' in effect and effect['opponent']:
				choice_player = opposing_player
			if not effect[StrikeEffects.Choice].any(func(c): return choice_player.can_choose_effect(c)):
				_append_log_full(Enums.LogType.LogType_Effect, choice_player, "has no valid options to choose from.")
			else:
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_EffectChoice
				decision_info.player = choice_player.my_id
				if 'add_topdeck_card_name_to_choices' in effect:
					# Add a 'card_name' field to each choice that's in this array.
					for index in effect['add_topdeck_card_name_to_choices']:
						var choice = effect[StrikeEffects.Choice][index]
						var card_name = "nothing (deck empty)"
						if choice_player.deck.size() > 0:
							card_name = card_db.get_card_name(choice_player.deck[0].id)
						choice['card_name'] = card_name
				elif 'add_topdiscard_card_name_to_choices' in effect:
					# Add a 'card_name' field to each choice that's in this array.
					for index in effect['add_topdiscard_card_name_to_choices']:
						var choice = effect[StrikeEffects.Choice][index]
						var card_name = "nothing (discard empty)"
						if choice_player.discards.size() > 0:
							card_name = card_db.get_card_name(choice_player.discards[choice_player.discards.size() - 1].id)
						choice['card_name'] = card_name
				elif 'add_bottomdiscard_card_name_to_choices' in effect:
					# Add a 'card_name' field to each choice that's in this array.
					for index in effect['add_bottomdiscard_card_name_to_choices']:
						var choice = effect[StrikeEffects.Choice][index]
						var card_name = "nothing (discard empty)"
						if choice_player.discards.size() > 0:
							card_name = card_db.get_card_name(choice_player.discards[0].id)
						choice['card_name'] = card_name

				decision_info.choice = []
				for c_eff in effect[StrikeEffects.Choice]:
					var choice_effect = c_eff.duplicate()
					if 'card_id' in effect and 'card_id' not in choice_effect:
						choice_effect['card_id'] = effect['card_id']
					if '_source_player_id' not in choice_effect:
						choice_effect['_source_player_id'] = effect_source_id
					decision_info.choice.append(choice_effect)
			
				decision_info.choice_card_id = card_id
				decision_info.multiple_choice_amount = multiple
				create_event(Enums.EventType.EventType_Strike_EffectChoice, choice_player.my_id, 0, "EffectOption")
		StrikeEffects.ChoiceAlteredValues:
			# Make a deep copy of the choices and replace any needed values.
			var updated_choices = effect[StrikeEffects.Choice].duplicate(true)
			for choice_effect in updated_choices:
				if str(choice_effect['amount']) == "TOTAL_POWER":
					choice_effect['amount'] = get_total_power(performing_player)
				elif str(choice_effect['amount']) == "strike_x":
					choice_effect['amount'] = performing_player.strike_stat_boosts.strike_x

			# Same as normal choice.
			change_game_state(Enums.GameState.GameState_PlayerDecision)
			decision_info.clear()
			decision_info.type = Enums.DecisionType.DecisionType_EffectChoice
			decision_info.player = performing_player.my_id
			decision_info.choice = updated_choices
			decision_info.choice_card_id = card_id
			create_event(Enums.EventType.EventType_Strike_EffectChoice, performing_player.my_id, 0, "EffectOption")
		StrikeEffects.ChooseCalculateRangeFromBuddy:
			var optional = 'optional' in effect and effect['optional']
			decision_info.clear()
			decision_info.type = Enums.DecisionType.DecisionType_ChooseArenaLocationForEffect
			decision_info.player = performing_player.my_id
			decision_info.choice_card_id = card_id
			decision_info.effect_type = StrikeEffects.CalculateRangeFromBuddyCurrentLocation
			decision_info.source = effect['buddy_name']
			decision_info.choice = []
			decision_info.limitation = []
			if optional:
				decision_info.limitation.append(0)
				decision_info.choice.append({
					"effect_type": StrikeEffects.Pass
				})

			for location in performing_player.buddy_locations:
				if location == -1:
					continue
				var buddy_id = performing_player.get_buddy_id_at_location(location)

				if location not in decision_info.limitation:
					decision_info.limitation.append(location)
					decision_info.choice.append({
						"effect_type": StrikeEffects.CalculateRangeFromBuddyCurrentLocation,
						"buddy_id": buddy_id
					})
			var actual_choices = len(decision_info.limitation)
			if optional:
				actual_choices -= 1

			# If the only option is to pass, just let this pass.
			if actual_choices > 0:
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				create_event(Enums.EventType.EventType_ChooseArenaLocationForEffect, performing_player.my_id, 0)
			else:
				assert(false, "Unexpected called choose_calculate_range_from_buddy but can't.")
		StrikeEffects.ChooseCardsFromTopDeck:
			# Manual swap for opponent-targeted effects (avoids double-swap with global for_other_player)
			var target_player = performing_player
			if effect.get('_target_other', false):
				target_player = opposing_player
			var look_amount = min(effect['look_amount'], target_player.deck.size())
			if look_amount == 0:
				_append_log_full(Enums.LogType.LogType_Effect, target_player, "has no cards in their deck to look at.")
				if 'strike_after' in effect and effect['strike_after']:
					if not active_boost:
						create_event(Enums.EventType.EventType_ForceStartStrike, performing_player.my_id, 0)
					change_game_state(Enums.GameState.GameState_WaitForStrike)
					decision_info.clear()
					decision_info.type = Enums.DecisionType.DecisionType_StrikeNow
					decision_info.player = performing_player.my_id
			elif look_amount > 0:
				_append_log_full(Enums.LogType.LogType_Effect, target_player, "looks at the top %s cards of their deck." % look_amount)
				target_player.cancel_blocked_this_turn = true
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_ChooseFromTopDeck
				decision_info.player = target_player.my_id
				decision_info.choice_card_id = card_id
				decision_info.action = effect['action_choices']
				decision_info.can_pass = effect['can_pass']
				decision_info.destination = effect['destination_unchosen']
				decision_info.effect = effect
				decision_info.amount = look_amount
				decision_info.bonus_effect = effect.get('and_not_passed', null)
				create_event(Enums.EventType.EventType_ChooseFromTopDeck, target_player.my_id, 0)

				if 'strike_after' in effect and effect['strike_after']:
					performing_player.strike_on_boost_cleanup = true
		StrikeEffects.ChooseDiscard:
			var source = "discard"
			var discard_effect = null
			var target_player = performing_player
			if effect.get("opponent"):
				target_player = opposing_player
			if 'discard_effect' in effect:
				discard_effect = effect['discard_effect']
			if 'source' in effect:
				source = effect['source']
			var choice_count = 0
			if source == "discard":
				choice_count = target_player.get_discard_count_of_type(effect['limitation'])
			elif source == "gauge":
				choice_count = target_player.get_gauge_count_of_type(effect['limitation'])
			elif source == "sealed":
				choice_count = target_player.get_sealed_count_of_type(effect['limitation'])
			elif source == "overdrive":
				choice_count = target_player.overdrive.size()
			else:
				assert(false, "Unimplemented source")
			if choice_count > 0:
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_ChooseFromDiscard
				decision_info.player = target_player.my_id
				decision_info.choice_card_id = card_id
				decision_info.source = source
				decision_info.limitation = effect['limitation']
				decision_info.destination = effect['destination']
				decision_info.bonus_effect = discard_effect
				decision_info.action = null
				if 'overdrive_action' in effect and effect['overdrive_action']:
					decision_info.action = "overdrive_action"
				var amount = 1
				if 'amount' in effect:
					amount = min(choice_count, effect['amount'])
				decision_info.amount = amount
				decision_info.amount_min = amount
				if 'amount_min' in effect:
					decision_info.amount_min = min(effect['amount_min'], amount)
				create_event(Enums.EventType.EventType_ChooseFromDiscard, target_player.my_id, amount)
			else:
				if effect['limitation']:
					_append_log_full(Enums.LogType.LogType_Effect, target_player, "has no %s cards in %s." % [effect['limitation'], source])
				else:
					_append_log_full(Enums.LogType.LogType_Effect, target_player, "has no cards in %s." % source)
		StrikeEffects.ChooseOpponentCardToDiscard:
			var choice_player = performing_player
			var choice_other_player = opposing_player
			if 'opponent' in effect and effect['opponent']:
				choice_player = opposing_player
				choice_other_player = performing_player
			var destination = 'discard'
			if 'destination' in effect:
				destination = effect['destination']

			var cards_available = choice_other_player.get_card_ids_in_hand()
			if 'use_discarded_card_ids' in effect and effect['use_discarded_card_ids']:
				cards_available = effect['discarded_card_ids']
			var decision_effect = effect.duplicate()
			decision_effect['amount'] = 1
			decision_effect['_source_player_id'] = effect_source_id
			if cards_available.size() > 0:
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_ChooseToDiscard
				decision_info.effect_type = StrikeEffects.ChooseOpponentCardToDiscardInternal
				decision_info.effect = decision_effect
				decision_info.choice_card_id = card_id
				decision_info.player = choice_player.my_id
				decision_info.choice = cards_available
				decision_info.limitation = ""
				decision_info.destination = destination
				create_event(Enums.EventType.EventType_ChooseOpponentCardToDiscard, choice_player.my_id, 0)
			else:
				_append_log_full(Enums.LogType.LogType_Effect, choice_other_player, "has no cards in hand to discard.")
		StrikeEffects.ChooseOpponentCardToDiscardInternal:
			var card_ids = effect['card_ids']
			var card_names = card_db.get_card_names(card_ids)
			# Save/restore _last_effect_source_player_id so _on_player_discard
			# sees the original source (e.g. Eugenia) instead of the intermediate
			# performing_player (the one who chose, not the one who caused the effect).
			var _saved_source = _last_effect_source_player_id
			_last_effect_source_player_id = effect.get("_source_player_id", _last_effect_source_player_id)
			if 'destination' in effect and effect['destination'] == 'gauge':
				if card_ids.size() > 0:
					for card in card_ids:
						if decision_info.destination == "gauge":
							opposing_player.move_card_from_hand_to_gauge(card)
					_append_log_full(Enums.LogType.LogType_CardInfo, opposing_player, "has %s card(s) moved to gauge by %s: %s" % [str(card_ids.size()), performing_player.name, _log_card_name(card_names)])
			else:
				_append_log_full(Enums.LogType.LogType_CardInfo, opposing_player, "has card(s) discarded by %s: %s." % [performing_player.name, _log_card_name(card_names)])
				opposing_player.discard(card_ids)
			_last_effect_source_player_id = _saved_source
		StrikeEffects.ChooseSustainBoost:
			var choice_count = performing_player.get_boosts().size()
			choice_count -= performing_player.sustained_boosts.size()
			if choice_count > 0:
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_ChooseFromBoosts
				decision_info.player = performing_player.my_id
				decision_info.choice_card_id = card_id
				var amount = 1
				if 'amount' in effect:
					amount = min(choice_count, effect['amount'])
				decision_info.amount = amount
				decision_info.amount_min = amount
				if 'amount_min' in effect:
					decision_info.amount_min = effect['amount_min']
				create_event(Enums.EventType.EventType_ChooseFromBoosts, performing_player.my_id, amount)
			else:
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "has no more boosts to sustain.")
		StrikeEffects.Close:
			decision_info.clear()
			decision_info.source = StrikeEffects.Close
			decision_info.amount = effect['amount']
			decision_info.limitation = { 'and': null }
			if 'and' in effect:
				decision_info.limitation['and'] = effect['and']
				# and effect is handled by internal version
				and_handled_elsewhere = true

			var effects = performing_player.get_character_effects_at_timing("on_advance_or_close")
			for sub_effect in effects:
				do_effect_if_condition_met(performing_player, -1, sub_effect, null)
			if game_state != Enums.GameState.GameState_PlayerDecision:
				var close_effect = effect.duplicate()
				close_effect['effect_type'] = StrikeEffects.CloseInternal
				handle_strike_effect(card_id, close_effect, performing_player)
		StrikeEffects.CloseDamageTaken:
			var close_per = effect['amount']
			var damage_taken = active_strike.get_damage_taken(performing_player)
			var total_close = close_per * damage_taken
			if total_close > 0:
				var close_effect = {
					"effect_type": StrikeEffects.Close,
					"amount": total_close,
				}
				handle_strike_effect(card_id, close_effect, performing_player)
		StrikeEffects.CloseInternal:
			var amount = effect['amount']
			amount += performing_player.strike_stat_boosts.increase_movement_effects_by

			var previous_location = performing_player.arena_location
			performing_player.close(amount)
			var new_location = performing_player.arena_location
			var close_amount = abs(performing_start - new_location)
			local_conditions.fully_closed = close_amount == amount
			_append_log_full(Enums.LogType.LogType_CharacterMovement, performing_player, "closes %s, moving from space %s to %s." % [str(amount), str(previous_location), str(new_location)])
			if 'save_spaces_as_strike_x' in effect and effect['save_spaces_as_strike_x']:
				_append_log_full(Enums.LogType.LogType_Strike, performing_player, "'s X for this strike is set to the number of spaces closed, %s." % close_amount)
				performing_player.set_strike_x(close_amount)
			elif 'save_spaces_not_closed_as_strike_x' in effect and effect['save_spaces_not_closed_as_strike_x']:
				var not_closed = amount - close_amount
				_append_log_full(Enums.LogType.LogType_Strike, performing_player, "'s X for this strike is set to the number of spaces not closed, %s." % not_closed)
				performing_player.set_strike_x(not_closed)
			local_conditions.movement_amount = close_amount
			_increment_bonus_move_counters(performing_player, close_amount)
		StrikeEffects.CopyOtherHitEffect:
			var card = active_strike.get_player_card(performing_player)
			var hit_effects = get_all_effects_for_timing("hit", performing_player, card)

			var effect_options = []
			for possible_effect in hit_effects:
				if possible_effect['effect_type'] != StrikeEffects.CopyOtherHitEffect:
					effect_options.append(get_base_remaining_effect(possible_effect))

			if len(effect_options) > 0:
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "is copying another hit effect.")
				# Send choice to player
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_ChooseSimultaneousEffect
				decision_info.player = performing_player.my_id
				decision_info.effect_type = StrikeEffects.CopyOtherHitEffect
				decision_info.choice = effect_options
				create_event(Enums.EventType.EventType_Strike_EffectChoice, performing_player.my_id, 0, "Duplicate")
			else:
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "has no other hit effects to copy.")
		StrikeEffects.CopyOtherAfterEffect:
			var card = active_strike.get_player_card(performing_player)
			var after_effects = get_all_effects_for_timing("after", performing_player, card)

			var effect_options = []
			for possible_effect in after_effects:
				if possible_effect['effect_type'] != StrikeEffects.CopyOtherAfterEffect:
					effect_options.append(get_base_remaining_effect(possible_effect))

			if len(effect_options) > 0:
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "is copying an after effect.")
				# Send choice to player
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_ChooseSimultaneousEffect
				decision_info.player = performing_player.my_id
				decision_info.effect_type = StrikeEffects.CopyOtherAfterEffect
				decision_info.choice = effect_options
				create_event(Enums.EventType.EventType_Strike_EffectChoice, performing_player.my_id, 0, "Duplicate")
			else:
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "has no other after effects to copy.")
		StrikeEffects.Critical:
			var crit_name = "Critical"
			if 'alt_crit_name' in effect:
				crit_name = effect['alt_crit_name']

			performing_player.strike_stat_boosts.critical = true
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "'s strike is %s!" % crit_name)
			var strike_card = active_strike.get_player_card(performing_player)
			create_event(Enums.EventType.EventType_Strike_Critical, performing_player.my_id, strike_card.id, crit_name)
		StrikeEffects.DisableBoostFromExtra:
			performing_player.can_boost_from_extra = false
		StrikeEffects.DiscardThis:
			if active_boost and not effect.get("ignore_active_boost"):
				active_boost.discard_on_cleanup = true
			else:
				var card = card_db.get_card(card_id)
				var card_name = card_db.get_card_name(card.id)
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "discards the boosted card %s." % _log_card_name(card_name))
				performing_player.remove_from_continuous_boosts(card)
				opposing_player.remove_from_continuous_boosts(card)
		StrikeEffects.DiscardSameCardAsBoost:
			assert(active_boost)
			var boost_copy_id = performing_player.get_copy_in_hand_match_normals(active_boost.card)
			_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "discards a copy of the boosted card %s." % [_log_card_name(active_boost.card.definition['display_name'])])
			performing_player.discard([boost_copy_id])
		StrikeEffects.DiscardStoredCards:
			var card_ids = []
			for card in performing_player.set_aside_cards:
				card_ids.append(card.id)
			performing_player.discard(card_ids)
		StrikeEffects.DiscardStrikeAfterCleanup:
			performing_player.strike_stat_boosts.discard_attack_on_cleanup = true
		StrikeEffects.DiscardOpponentTopdeck:
			for _i in range(_topdeck_discard_amount(performing_player, effect)):
				opposing_player.discard_topdeck()
		StrikeEffects.DiscardTopdeck:
			for _i in range(_topdeck_discard_amount(performing_player, effect)):
				performing_player.discard_topdeck()
		StrikeEffects.DrawOrDiscardTo:
			handle_player_draw_or_discard_to_effect(performing_player, card_id, effect)
		StrikeEffects.DrawForCardInGauge:
			var draw_amount = performing_player.gauge.size()
			if 'per_gauge' in effect:
				draw_amount = floor(draw_amount / effect['per_gauge'])
			if draw_amount > 0:
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "draws %s card(s)." % draw_amount)
				performing_player.draw(draw_amount)
		StrikeEffects.DrawForCardInHand:
			var hand_size = performing_player.hand.size()
			if effect.get("and", {}).get("amount") == "draw_amount":
				effect = effect.duplicate(true)
				effect["and"]["amount"] = hand_size
			if hand_size > 0:
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "draws %s card(s)." % hand_size)
				performing_player.draw(hand_size)
		StrikeEffects.DrawTo:
			var target_hand_size = effect['amount']
			var hand_size = performing_player.hand.size()
			if hand_size < target_hand_size:
				var amount_to_draw = target_hand_size - hand_size
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "draws %s card(s) to reach a hand size of %s." % [amount_to_draw, target_hand_size])
				performing_player.draw(amount_to_draw)
		StrikeEffects.DiscardTo:
			var target_hand_size = effect['amount']
			var hand_size = performing_player.hand.size()
			if hand_size > target_hand_size:
				var amount_to_discard = hand_size - target_hand_size
				var discard_effect = {
					"effect_type": StrikeEffects.SelfDiscardChoose,
					"amount": amount_to_discard
				}
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "must discard %s card(s) to reach a hand size of %s." % [amount_to_discard, target_hand_size])
				handle_strike_effect(card_id, discard_effect, performing_player)
		StrikeEffects.OpponentDrawOrDiscardTo:
			handle_player_draw_or_discard_to_effect(opposing_player, card_id, effect)
		StrikeEffects.OpponentDrawTo:
			var target_hand_size = effect['amount']
			var hand_size = opposing_player.hand.size()
			if hand_size < target_hand_size:
				var amount_to_draw = target_hand_size - hand_size
				_append_log_full(Enums.LogType.LogType_CardInfo, opposing_player, "draws %s card(s) to reach a hand size of %s." % [amount_to_draw, target_hand_size])
				opposing_player.draw(amount_to_draw)
		StrikeEffects.DodgeAtRange:
			if 'special_range' in effect and effect['special_range'] == "OVERDRIVE_COUNT":
				var current_range = performing_player.overdrive.size()
				performing_player.strike_stat_boosts.dodge_at_range_late_calculate_with  = effect['special_range']
				create_event(Enums.EventType.EventType_Strike_DodgeAttacksAtRange, performing_player.my_id, current_range, "", current_range, "")
			else:
				var effect_card_id = card_id
				if 'card_id' in effect:
					effect_card_id = effect['card_id']
				performing_player.strike_stat_boosts.dodge_at_range_min[effect_card_id] = effect['range_min']
				performing_player.strike_stat_boosts.dodge_at_range_max[effect_card_id] = effect['range_max']
				var buddy_name = null
				if 'from_buddy' in effect:
					performing_player.strike_stat_boosts.dodge_at_range_from_buddy = effect['from_buddy']
					buddy_name = effect['buddy_name']
				create_event(Enums.EventType.EventType_Strike_DodgeAttacksAtRange, performing_player.my_id, effect['range_min'], "", effect['range_max'], buddy_name)
		StrikeEffects.DodgeAttacks:
			performing_player.strike_stat_boosts.dodge_attacks = true
			create_event(Enums.EventType.EventType_Strike_DodgeAttacks, performing_player.my_id, 0)
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "is now dodging attacks!")
		StrikeEffects.DodgeFromOppositeBuddy:
			performing_player.strike_stat_boosts.dodge_from_opposite_buddy = true
			create_event(Enums.EventType.EventType_Strike_DodgeFromOppositeBuddy, performing_player.my_id, 0, "", effect['buddy_name'])
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "will dodge attacks from opponents behind %s!" % effect['buddy_name'])
		StrikeEffects.DodgeNormals:
			performing_player.strike_stat_boosts.dodge_normals = true
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "is now dodging normal attacks!")
		StrikeEffects.Draw:
			var amount = effect['amount']
			if str(amount) == "strike_x":
				amount = performing_player.strike_stat_boosts.strike_x
			elif str(amount) == "GAUGE_COUNT":
				amount = performing_player.gauge.size()
			elif str(amount) == "SPACES_BETWEEN":
				amount = performing_player.distance_to_opponent() - 1
			amount += performing_player.strike_stat_boosts.increase_draw_effects_by

			var from_bottom = false
			var from_bottom_string = ""
			if 'from_bottom' in effect and effect['from_bottom']:
				from_bottom = true
				from_bottom_string = " from bottom of deck"

			if amount > 0:
				var target_player = performing_player
				if effect.get("opponent"):
					target_player = opposing_player
				target_player.draw(amount, false, from_bottom)
				_append_log_full(Enums.LogType.LogType_CardInfo, target_player, "draws %s card(s)%s." % [amount, from_bottom_string])
				var drawn_card_ids = target_player.hand.slice(-amount, target_player.hand.size()).map(func(item): return item.id)
				if effect.get("reveal"):
					target_player.reveal_card_ids(drawn_card_ids)
		StrikeEffects.DrawAnyNumber:
			var max_user_can_draw = performing_player.deck.size()
			if performing_player.reshuffle_remaining > 0:
				max_user_can_draw += performing_player.discards.size()

			decision_info.clear()
			decision_info.type = Enums.DecisionType.DecisionType_PickNumberFromRange
			decision_info.player = performing_player.my_id
			decision_info.choice_card_id = card_id
			decision_info.effect_type = StrikeEffects.Draw
			decision_info.choice = []
			decision_info.amount_min = 0
			decision_info.amount = max_user_can_draw

			decision_info.limitation = []
			for i in range(max_user_can_draw + 1):
				decision_info.limitation.append(i)
				decision_info.choice.append({
					"effect_type": StrikeEffects.Draw,
					"amount": i
				})

			change_game_state(Enums.GameState.GameState_PlayerDecision)
			create_event(Enums.EventType.EventType_PickNumberFromRange, performing_player.my_id, 0)
		StrikeEffects.DiscardAttack:
			if active_strike:
				var strike_card = active_strike.get_player_card(performing_player)
				var card_name = strike_card.definition['display_name']
				
				performing_player.strike_stat_boosts.discard_attack_now = true
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "discards their attack %s." % _log_card_name(card_name))
				handle_strike_attack_immediate_removal(performing_player)
		StrikeEffects.DiscardBoostInOpponentSpace:
			decision_info.clear()
			decision_info.destination = "discard"
			var boost_name = ""
			if 'boost_name' in effect:
				boost_name = effect['boost_name']
			if 'overall_effect' in effect:
				decision_info.effect = effect['overall_effect']
			else:
				decision_info.effect = null

			var valid_boosts = []
			for boost in performing_player.get_boosts(true):
				if boost_name and boost.definition['boost']['display_name'] != boost_name:
					continue
				var boost_location = performing_player.get_boost_location(boost.id)
				if boost_location != -1 and opposing_player.is_in_location(boost_location):
					valid_boosts.append(boost)

			if len(valid_boosts) == 1:
				var discard_effect = {
					"effect_type": StrikeEffects.DiscardContinuousBoostInternal,
					"card_id": valid_boosts[0].id,
				}
				handle_strike_effect(card_id, discard_effect, performing_player)
			elif len(valid_boosts) > 1:
				# Player gets to pick which continuous boost to discard.
				decision_info.limitation = "in_opponent_space"
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.type = Enums.DecisionType.DecisionType_ChooseDiscardContinuousBoost
				decision_info.effect_type = StrikeEffects.DiscardContinuousBoostInternal
				decision_info.choice_card_id = card_id
				decision_info.can_pass = false
				decision_info.player = performing_player.my_id
				decision_info.extra_info = boost_name
				create_event(Enums.EventType.EventType_Boost_DiscardContinuousChoice, performing_player.my_id, 1, "", boost_name)
		StrikeEffects.DiscardContinuousBoost:
			var my_boosts = performing_player.get_boosts(true)
			var opponent_boosts = opposing_player.get_boosts(true)
			decision_info.clear()
			decision_info.limitation = ""
			if 'limitation' in effect:
				decision_info.limitation = effect['limitation']
			decision_info.destination = "discard"
			if 'destination' in effect:
				decision_info.destination = effect['destination']

			if len(my_boosts) > 0 or (not decision_info.limitation == "mine" and len(opponent_boosts) > 0):
				# Player gets to pick which continuous boost to discard.
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.type = Enums.DecisionType.DecisionType_ChooseDiscardContinuousBoost
				decision_info.effect_type = StrikeEffects.DiscardContinuousBoostInternal
				decision_info.choice_card_id = card_id
				if 'overall_effect' in effect:
					decision_info.effect = effect['overall_effect']
				else:
					decision_info.effect = null
				decision_info.can_pass = not effect['required']
				decision_info.player = performing_player.my_id
				create_event(Enums.EventType.EventType_Boost_DiscardContinuousChoice, performing_player.my_id, 1)
		StrikeEffects.DiscardContinuousBoostInternal:
			var boost_to_discard_id = effect['card_id']
			if boost_to_discard_id != -1:
				var card = card_db.get_card(boost_to_discard_id)
				var boost_name = _get_boost_and_card_name(card)
				# Default destination is to discard.
				var destination = "discard"
				var log_prefix = "discards"
				var log_suffix = "."
				if decision_info.destination == "owner_hand":
					destination = "hand"
				elif decision_info.destination == "gauge":
					destination = "gauge"
					log_prefix = "adds"
					log_suffix = " to gauge"
					
				if performing_player.is_card_in_continuous_boosts(boost_to_discard_id):
					performing_player.remove_from_continuous_boosts(card, destination)
					_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "%s their boost %s%s" % [log_prefix, boost_name, log_suffix])
				elif opposing_player.is_card_in_continuous_boosts(boost_to_discard_id):
					opposing_player.remove_from_continuous_boosts(card, destination)
					_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "%s %s's boost %s%s" % [log_prefix, opposing_player.name, boost_name, log_suffix])

				# Do any bonus effect
				if decision_info.effect:
					handle_strike_effect(card_id, decision_info.effect, performing_player)
		StrikeEffects.DiscardHand:
			performing_player.discard_hand()
		StrikeEffects.DiscardOpponentGauge:
			if opposing_player.gauge.size() > 0:
				var opponent_chooses = false
				if 'opponent_chooses' in effect:
					opponent_chooses = effect['opponent_chooses']
					
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_ChooseDiscardOpponentGauge
				decision_info.effect_type = StrikeEffects.DiscardOpponentGaugeInternal
				decision_info.choice_card_id = card_id
				decision_info.amount = effect['amount2']
				decision_info.extra_info = opponent_chooses
				
				if opponent_chooses:
					# Opponent must pick which gauge to discard.
					decision_info.player = opposing_player.my_id
					create_event(Enums.EventType.EventType_Boost_DiscardOpponentGauge, opposing_player.my_id, 0)
				else:
					# Player gets to pick which gauge to discard.
					decision_info.player = performing_player.my_id
					create_event(Enums.EventType.EventType_Boost_DiscardOpponentGauge, performing_player.my_id, 0)
		StrikeEffects.DiscardOpponentGaugeInternal:
			var chosen_card_id = effect['card_id']
			var card_name = card_db.get_card_name(chosen_card_id)
			if decision_info.extra_info:
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "discards %s from their gauge." % [_log_card_name(card_name)])
				performing_player.discard([chosen_card_id])
			else:
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "discards %s from %s's gauge." % [_log_card_name(card_name), opposing_player.name])
				opposing_player.discard([chosen_card_id])
		StrikeEffects.DiscardRandom:
			var discard_ids = performing_player.pick_random_cards_from_hand(effect['amount'])
			if discard_ids.size() > 0:
				if effect.get("record_discarded_amount"):
					active_strike.cards_discarded_this_strike += discard_ids.size()
				var discarded_names = card_db.get_card_names(discard_ids)
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "discards random card(s): %s." % _log_card_name(discarded_names))
				# Save/restore source so _on_player_discard sees the original
				# effect source (e.g. Eugenia) instead of the performing_player
				# (the one executing the discard).
				var _saved_source = _last_effect_source_player_id
				if '_source_player_id' in effect:
					_last_effect_source_player_id = effect['_source_player_id']
				performing_player.discard(discard_ids)
				_last_effect_source_player_id = _saved_source
		StrikeEffects.DiscardRandomAndAddTriggers:
			var cards_to_discard = performing_player.pick_random_cards_from_hand(1)
			if cards_to_discard.size() > 0:
				performing_player.discard(cards_to_discard)
				add_attack_triggers(performing_player, cards_to_discard, true)
				var discarded_name = card_db.get_card_name(cards_to_discard[0])
				performing_player.plague_knight_discard_names.append(discarded_name)
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "discards random card: %s." % _log_card_name(discarded_name))
		StrikeEffects.EffectPerCardInZone:
			var zone = effect['zone']
			var per_effect = effect['per_card_effect'].duplicate(true)
			var limitation = effect.get('limitation', "")
			var effect_times = 0
			var cards = []
			match zone:
				"transform":
					cards = performing_player.transforms
				"gauge":
					cards = performing_player.gauge
				"hand":
					cards = performing_player.hand
				"discard":
					cards = performing_player.discards
				"sealed":
					cards = performing_player.sealed
				"stored_cards":
					cards = performing_player.set_aside_cards
				"overdrive":
					cards = performing_player.overdrive
			match limitation:
				"range_to_opponent":
					for card in cards:
						var min_range = get_card_stat(performing_player, card, 'range_min')
						var max_range = get_card_stat(performing_player, card, 'range_max')
						min_range += performing_player.get_total_min_range_bonus(card)
						max_range += performing_player.get_total_max_range_bonus(card)
						var range_to_opponent = performing_player.distance_to_opponent()
						if min_range <= range_to_opponent and max_range >= range_to_opponent:
							effect_times += 1
				_:
					effect_times = cards.size()

			if effect_times > 0:
				if per_effect.get("combine_multiple_into_one"):
					per_effect["amount"] *= effect_times
					effect_times = 1
				for i in range(effect_times):
					# Assumes no decisions.
					do_effect_if_condition_met(performing_player, card_id, per_effect, null)
		StrikeEffects.EnableBoostFromGauge:
			performing_player.can_boost_from_gauge = true
			performing_player.boost_from_gauge_limitation = effect.get("limitation", "")
		StrikeEffects.EnableEndOfTurnDraw:
			performing_player.draw_at_end_of_turn = true
		StrikeEffects.EndOverdrive:
			performing_player.end_overdrive()
		StrikeEffects.EndTheStrike:
			if active_strike == null:
				return
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "ends the strike!")
			active_strike.remaining_effect_list.clear()
			active_strike.strike_ended_early = true
		StrikeEffects.ExceedEndOfTurn:
			performing_player.exceed_at_end_of_turn = true
		StrikeEffects.ExceedNow:
			performing_player.exceed()
		StrikeEffects.MayExceedNowWithCost:
			var exceed_cost = performing_player.get_exceed_cost()
			if exceed_cost <= 0:
				performing_player.exceed()
			elif performing_player.get_available_gauge() >= exceed_cost:
				# Prompt the player to select which gauge cards to spend to exceed.
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.clear()
				decision_info.player = performing_player.my_id
				decision_info.type = Enums.DecisionType.DecisionType_GaugeForEffect
				decision_info.choice_card_id = -1
				decision_info.effect = {
					"effect_type": StrikeEffects.GaugeForEffect,
					"gauge_max": exceed_cost,
					"min_gauge": exceed_cost,
					"can_pass": true,
					"decline_on_death_game_over": true,
					"per_gauge_effect": null,
					"overall_effect": {"effect_type": StrikeEffects.ExceedNow},
				}
				create_event(Enums.EventType.EventType_GaugeForEffect, performing_player.my_id, 0)
		StrikeEffects.ExceedOpponentNow:
			opposing_player.exceed()
			# hoping for the best here
		StrikeEffects.ExtraTriggerResolutions:
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "'s before/hit/after effects will resolve %s additional time(s)!" % effect['amount'])
			duplicate_attack_triggers(performing_player, effect['amount'])
		StrikeEffects.FlipBuddyMissGetGauge:
			if active_strike.extra_attack_in_progress:
				active_strike.extra_attack_data.extra_attack_always_miss = true
				active_strike.extra_attack_data.extra_attack_always_go_to_gauge = true
			else:
				performing_player.strike_stat_boosts.attack_does_not_hit = true
				performing_player.strike_stat_boosts.always_add_to_gauge = true
			handle_strike_effect(
				-1,
				{
					'effect_type': StrikeEffects.SwapBuddy,
					"buddy_to_remove": effect['buddy_to_remove'],
					"buddy_to_place": effect['buddy_to_place'],
					"description": effect['swap_description']
				},
				opposing_player
			)
			var buddy_name = opposing_player.get_buddy_name(effect['buddy_to_remove'])
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "flips %s, missing %s." % [buddy_name, opposing_player.name])
		StrikeEffects.ForceCostsReducedPassive:
			performing_player.force_cost_reduction += effect['amount']
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "now has their force costs reduced by %s!" % performing_player.force_cost_reduction)
		StrikeEffects.RemoveForceCostsReducedPassive:
			performing_player.force_cost_reduction = max(0, performing_player.force_cost_reduction - effect['amount'])
			if performing_player.force_cost_reduction == 0:
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "no longer has their force costs reduced.")
			else:
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "now only has their force costs reduced by %s." % performing_player.force_cost_reduction)
		StrikeEffects.GaugeCostsReducedPassive:
			if 'remove' in effect and effect['remove']:
				performing_player.free_gauge -= effect['amount']
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "no longer has their gauge costs reduced.")
			else:
				performing_player.free_gauge += effect['amount']
				var reduction_str = "by %s" % str(effect['amount'])
				if effect['amount'] == 99:
					reduction_str = "to zero"
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "now has their gauge costs reduced %s!" % reduction_str)
		StrikeEffects.ForceForEffect:
			# Unlike gauge_for_effect, the force resolution path honours either the
			# per-force effect or the overall effect, never both, so authoring both
			# would silently drop the overall one.
			if effect.get('per_force_effect') != null and effect.get('overall_effect') != null:
				assert(false, "force_for_effect does not support both per_force_effect and overall_effect")
				printlog("ERROR: force_for_effect defines both per_force_effect and overall_effect; the overall effect will be ignored.")
			var force_player = performing_player
			if 'other_player' in effect and effect['other_player']:
				force_player = opposing_player
			var available_force = force_player.get_available_force()
			# Zsolt awaken: check hit and limit 2 per turn
			if effect.get("is_zsolt_awaken"):
				if force_player == active_strike.get_player(1) and not active_strike.player1_hit:
					return
				if force_player == active_strike.get_player(2) and not active_strike.player2_hit:
					return
				if force_player.zsolt_extra_attack_count >= 2:
					return
			var can_do_something = false
			if effect.get('per_force_effect') != null and available_force > 0:
				can_do_something = true
			elif effect.get('overall_effect') and available_force >= effect['force_max']:
				can_do_something = true
			if can_do_something:
				# Zsolt awaken: mark offered only when actually showing the decision
				if effect.get("is_zsolt_awaken"):
					force_player.zsolt_awaken_offered = true
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.clear()
				decision_info.player = force_player.my_id
				decision_info.type = Enums.DecisionType.DecisionType_ForceForEffect
				decision_info.choice_card_id = card_id
				decision_info.effect = effect
				create_event(Enums.EventType.EventType_ForceForEffect, force_player.my_id, 0)
		StrikeEffects.GaugeForEffect:
			if active_strike and performing_player.strike_stat_boosts.may_generate_gauge_with_force:
				# Convert this to a force_for_effect instead.
				var changed_effect = {
					"effect_type": StrikeEffects.ForceForEffect,
					"per_force_effect": effect.get('per_gauge_effect'),
					"overall_effect": effect.get('overall_effect'),
					"force_max": effect['gauge_max'],
					"required": 'required' in effect and effect['required'],
				}
				handle_strike_effect(card_id, changed_effect, performing_player)
			else:
				var gauge_player = performing_player
				if 'other_player' in effect and effect['other_player']:
					gauge_player = opposing_player
				var available_gauge = gauge_player.get_available_gauge()
				if effect['gauge_max'] == -1:
					effect = effect.duplicate()
					effect['gauge_max'] = available_gauge
				var can_do_something = false
				if effect.get('per_gauge_effect') != null and available_gauge > 0:
					can_do_something = true
				elif effect.get('overall_effect') and available_gauge >= effect['gauge_max']:
					can_do_something = true
				if can_do_something:
					change_game_state(Enums.GameState.GameState_PlayerDecision)
					decision_info.clear()
					decision_info.player = gauge_player.my_id
					decision_info.type = Enums.DecisionType.DecisionType_GaugeForEffect
					decision_info.choice_card_id = card_id
					decision_info.effect = effect
					create_event(Enums.EventType.EventType_GaugeForEffect, gauge_player.my_id, 0)
		StrikeEffects.GainAdvantage:
			next_turn_player = performing_player.my_id
			create_event(Enums.EventType.EventType_Strike_GainAdvantage, performing_player.my_id, 0)
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "gains Advantage!")
			# Zsolt transform Battle Fugue: first time gaining advantage per battle, draw 1
			if performing_player.has_transform("zsolt_cross_up") and not performing_player.zsolt_battle_fugue_drew:
				performing_player.zsolt_battle_fugue_drew = true
				performing_player.draw(1, false, false)
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "draws 1 from Battle Fugue.")
		StrikeEffects.GainLife:
			var amount = effect['amount']
			if str(amount) == "LAST_SPENT_LIFE":
				amount = performing_player.last_spent_life
			performing_player.life = min(Enums.MaxLife, performing_player.life + amount)
			create_event(Enums.EventType.EventType_Strike_GainLife, performing_player.my_id, amount, "", performing_player.life)
			_append_log_full(Enums.LogType.LogType_Health, performing_player, "gains %s life, bringing them to %s!" % [str(amount), str(performing_player.life)])
		StrikeEffects.GainLifeDamageDealt:
			var damage_dealt = active_strike.get_damage_taken(opposing_player)
			if damage_dealt > 0:
				performing_player.life = min(Enums.MaxLife, performing_player.life + damage_dealt)
				create_event(Enums.EventType.EventType_Strike_GainLife, performing_player.my_id, damage_dealt, "", performing_player.life)
				_append_log_full(Enums.LogType.LogType_Health, performing_player, "gains %s life equal to damage dealt, bringing them to %s!" % [str(damage_dealt), str(performing_player.life)])
		StrikeEffects.GaugeFromHand:
			var effect_player = performing_player
			if 'opponent' in effect and effect['opponent']:
				effect_player = opposing_player

			var card_type_limitation = effect.get("card_type_limitation", ["normal", "special", "ultra"])
			var valid_cards = effect_player.get_cards_in_hand_matching_types(card_type_limitation)
			var valid_ids = []
			for card in valid_cards:
				valid_ids.append(card.id)

			if len(valid_ids) > 0:
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_CardFromHandToGauge
				decision_info.player = effect_player.my_id
				decision_info.choice_card_id = card_id
				decision_info.destination = effect.get("destination", "gauge")
				decision_info.valid_zones = ["hand"]

				var min_amount = effect['min_amount']
				var max_amount = effect['max_amount']
				if 'amount_is_gauge_spent' in effect and effect['amount_is_gauge_spent']:
					min_amount = effect_player.gauge_spent_before_strike
					max_amount = effect_player.gauge_spent_before_strike
				var restricted_to_card_ids = valid_ids
				var show_restriction_list_ui = false
				var from_last_cards = effect.get("from_last_cards")
				if from_last_cards:
					restricted_to_card_ids = []
					show_restriction_list_ui = true
					for i in range(from_last_cards):
						restricted_to_card_ids.append(effect_player.hand[effect_player.hand.size() - 1 - i].id)

				if min_amount > effect_player.hand.size():
					min_amount = effect_player.hand.size()

				decision_info.effect = {
					"min_amount": min_amount,
					"max_amount": max_amount,
					"restricted_to_card_ids": restricted_to_card_ids,
					"show_restriction_list_ui": show_restriction_list_ui,
				}

				decision_info.bonus_effect = {}
				if 'per_card_effect' in effect and effect['per_card_effect']:
					decision_info.bonus_effect = effect['per_card_effect']
				create_event(Enums.EventType.EventType_CardFromHandToGauge_Choice, effect_player.my_id, min_amount, "", max_amount, restricted_to_card_ids)
			else:
				_append_log_full(Enums.LogType.LogType_Effect, effect_player, "has no cards in hand to put in gauge.")
		StrikeEffects.GenerateFreeForce:
			performing_player.free_force = effect['amount']
			if effect.get('zsolt_force_pool', false):
				performing_player.zsolt_force_pool += effect['amount']
				performing_player.free_force = 0
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "can generate %s force for free!" % effect['amount'])
		StrikeEffects.RemoveGenerateFreeForce:
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "no longer generates free force.")
			performing_player.free_force = 0
		StrikeEffects.GenerateFreeForceCcOnly:
			performing_player.free_force_cc_only = effect['amount']
		StrikeEffects.GiveToPlayer:
			performing_player.strike_stat_boosts.move_strike_to_opponent_boosts = true
			handle_strike_attack_immediate_removal(performing_player)
		StrikeEffects.Guardup:
			var amount = effect['amount']
			if str(amount) == "strike_x":
				amount = performing_player.strike_stat_boosts.strike_x
			performing_player.strike_stat_boosts.guard += amount
			create_event(Enums.EventType.EventType_Strike_GuardUp, performing_player.my_id, amount)
		StrikeEffects.GuardupPerForceSpentThisTurn:
			var amount = performing_player.total_force_spent_this_turn * effect['amount']
			performing_player.strike_stat_boosts.guard += amount
			create_event(Enums.EventType.EventType_Strike_GuardUp, performing_player.my_id, amount)
		StrikeEffects.GuardupPerTwoCardsInHand:
			performing_player.strike_stat_boosts.guardup_per_two_cards_in_hand = true
			var hand_size = len(performing_player.hand)
			var guard_boost = floor(hand_size / 2.0)
			create_event(Enums.EventType.EventType_Strike_GuardUp, performing_player.my_id, guard_boost)
		StrikeEffects.GuardupPerGauge:
			performing_player.strike_stat_boosts.guardup_per_gauge = true
		StrikeEffects.GuardupIfCopyOfOpponentAttackInSealed:
			performing_player.strike_stat_boosts.guardup_if_copy_of_opponent_attack_in_sealed_modifier = effect["amount"]
			var opponent_attack = active_strike.get_player_card(opposing_player)
			if performing_player.has_card_name_in_zone(opponent_attack, "sealed"):
				# Even though this is a passive, show an event now to cover most cases.
				var guard_boost = effect["amount"]
				create_event(Enums.EventType.EventType_Strike_GuardUp, performing_player.my_id, guard_boost)
		StrikeEffects.HigherSpeedMisses:
			performing_player.strike_stat_boosts.higher_speed_misses = true
			if 'dodge_at_speed_greater_or_equal' in effect:
				var speed_dodge = effect['dodge_at_speed_greater_or_equal']
				performing_player.strike_stat_boosts.dodge_at_speed_greater_or_equal = speed_dodge
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "will dodge attacks of speed %s or greater!" % speed_dodge)
			else:
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "will dodge attacks of a higher speed!")
		StrikeEffects.LowerSpeedMisses:
			performing_player.strike_stat_boosts.lower_speed_misses = true
			if 'dodge_at_speed_lower_or_equal' in effect:
				var speed_dodge = effect['dodge_at_speed_lower_or_equal']
				performing_player.strike_stat_boosts.dodge_at_speed_lower_or_equal = speed_dodge
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "will dodge attacks of speed %s or lower!" % speed_dodge)
			else:
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "will dodge attacks of a lower speed!")
		StrikeEffects.IgnoreArmor:
			if 'opponent' in effect and effect['opponent']:
				opposing_player.strike_stat_boosts.ignore_armor = true
				_append_log_full(Enums.LogType.LogType_Effect, opposing_player, "gains ignore armor.")
			else:
				performing_player.strike_stat_boosts.ignore_armor = true
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "gains ignore armor.")
		StrikeEffects.IgnoreGuard:
			if 'opponent' in effect and effect['opponent']:
				opposing_player.strike_stat_boosts.ignore_guard = true
				_append_log_full(Enums.LogType.LogType_Effect, opposing_player, "gains ignore guard.")
			else:
				performing_player.strike_stat_boosts.ignore_guard = true
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "gains ignore guard.")
		StrikeEffects.IgnorePushAndPull:
			performing_player.strike_stat_boosts.ignore_push_and_pull = true
		StrikeEffects.IgnorePushAndPullPassiveBonus:
			performing_player.ignore_push_and_pull += 1
			if performing_player.ignore_push_and_pull == 1:
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "cannot be pushed or pulled!")
		StrikeEffects.ImmediateForceForArmor:
			var offense_player = opposing_player
			var defense_player = performing_player
			if 'opponent' in effect and effect['opponent']:
				offense_player = performing_player
				defense_player = opposing_player
			var incoming_damage = calculate_damage(offense_player, defense_player)

			change_game_state(Enums.GameState.GameState_PlayerDecision)
			decision_info.clear()
			decision_info.player = defense_player.my_id
			decision_info.type = Enums.DecisionType.DecisionType_ForceForArmor
			decision_info.choice_card_id = card_id
			decision_info.limitation = "force"
			decision_info.amount = effect['amount']
			create_event(Enums.EventType.EventType_Strike_ForceForArmor, defense_player.my_id, incoming_damage, "", offense_player.strike_stat_boosts.ignore_armor)
		StrikeEffects.IncreaseDrawEffects:
			var amount = effect['amount']
			performing_player.strike_stat_boosts.increase_draw_effects_by += amount
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "'s draw effects are increased by %s!" % amount)
		StrikeEffects.IncreaseForceSpentBeforeStrike:
			performing_player.force_spent_before_strike += 1
		StrikeEffects.IncreaseGaugeSpentBeforeStrike:
			performing_player.gauge_spent_before_strike += 1
		StrikeEffects.IncreaseMovementEffects:
			var amount = effect['amount']
			performing_player.strike_stat_boosts.increase_movement_effects_by += amount
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "'s advance and retreat effects are increased by %s!" % amount)
		StrikeEffects.IncreaseMove_OpponentEffects:
			var amount = effect['amount']
			performing_player.strike_stat_boosts.increase_move_opponent_effects_by += amount
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "'s push and pull effects are increased by %s!" % amount)
		StrikeEffects.Infused:
			if not performing_player.is_infused():
				performing_player.infused = true
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "is Infused!")
				create_event(Enums.EventType.EventType_Strike_Infuse, performing_player.my_id, -1, "Infused")
		StrikeEffects.InvertRange:
			performing_player.strike_stat_boosts.invert_range = true
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "inverts their range!")
		StrikeEffects.RemoveIgnorePushAndPullPassiveBonus:
			performing_player.ignore_push_and_pull -= 1
			if performing_player.ignore_push_and_pull == 0:
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "no longer ignores pushes and pulls.")
		StrikeEffects.RemoveCannotDrawPassive:
			performing_player.cannot_draw -= 1
			if performing_player.cannot_draw == 0:
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "can draw cards once more.")
		StrikeEffects.LoseAllArmor:
			if active_strike:
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "loses all armor!")
				var remaining_armor = get_total_armor(performing_player)
				performing_player.strike_stat_boosts.armor -= remaining_armor
		StrikeEffects.MayAdvanceBonusSpaces:
			var movement_type = decision_info.source
			var movement_amount = decision_info.amount
			var followups = decision_info.limitation

			var choice = [
				{
					'effect_type': movement_type + '_INTERNAL',
					'amount': movement_amount
				},
				{
					'effect_type': movement_type + '_INTERNAL',
					'amount': movement_amount + effect['amount']
				}
			]
			if followups['and']:
				choice[0]['and'] = followups['and']
				choice[1]['and'] = followups['and']

			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "may %s %s extra space(s)!" % [movement_type, movement_amount])
			change_game_state(Enums.GameState.GameState_PlayerDecision)
			decision_info.clear()
			decision_info.type = Enums.DecisionType.DecisionType_EffectChoice
			decision_info.player = performing_player.my_id
			decision_info.choice = choice
			decision_info.choice_card_id = card_id
			create_event(Enums.EventType.EventType_Strike_EffectChoice, performing_player.my_id, 0, "EffectOption")
		StrikeEffects.MayIgnoreMovementLimit:
			var movement_type = decision_info.source
			var movement_amount = decision_info.amount
			var followups = decision_info.limitation

			var limited_amount = min(movement_amount, performing_player.movement_limit)
			if movement_amount == limited_amount:
				# There's no choice, so just do nothing because it is irrelevant.
				pass
			else:
				var choice = [
					{
						'effect_type': movement_type + '_INTERNAL',
						'amount': movement_amount
					},
					{
						'effect_type': movement_type + '_INTERNAL',
						'amount': limited_amount
					}
				]
				if followups['and']:
					choice[0]['and'] = followups['and']
					choice[1]['and'] = followups['and']

				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "may ignore the movement limit!")
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_EffectChoice
				decision_info.player = performing_player.my_id
				decision_info.choice = choice
				decision_info.choice_card_id = card_id
				create_event(Enums.EventType.EventType_Strike_EffectChoice, performing_player.my_id, 0, "EffectOption")
		StrikeEffects.MoveRandomCards:
			var card_count = effect['amount']
			var from_zone = effect['from_zone']
			var to_zone = effect['to_zone']
			var target_player = performing_player
			var effecting_player = performing_player
			if effect.get("opponent", false):
				target_player = opposing_player
			if from_zone == "hand" and to_zone == "discard":
				card_count -= target_player.strike_stat_boosts.reduce_discard_effects_by
				if card_count < 0:
					card_count = 0

			var card_ids = target_player.pick_random_cards_from_hand(card_count)
			if card_ids.size() > 0:
				var card_names = card_db.get_card_names(card_ids)
				if from_zone == "hand" and to_zone == "overdrive":
					_append_log_full(Enums.LogType.LogType_CardInfo, target_player, "discards random card(s) to opponent's Overdrive: %s." % _log_card_name(card_names))
					target_player.discard(card_ids)
					effecting_player.move_cards_to_overdrive(card_ids, "opponent_discard")
				else:
					var action_word = "discards"
					var destination_str = ""
					if to_zone == "gauge":
						action_word = "moves"
						destination_str = "to Gauge"
						for to_gauge_card in card_ids:
							performing_player.move_card_from_hand_to_gauge(to_gauge_card)
					else:
						target_player.discard(card_ids)

					_append_log_full(Enums.LogType.LogType_CardInfo, target_player, "%s random card(s)%s: %s." % [action_word, destination_str, _log_card_name(card_ids)])
		StrikeEffects.MoveToRange:
			var target_range = effect['amount']
			var opponent_location = opposing_player.arena_location
			decision_info.clear()
			decision_info.type = Enums.DecisionType.DecisionType_ChooseArenaLocationForEffect
			decision_info.player = performing_player.my_id
			decision_info.choice_card_id = card_id
			decision_info.effect_type = StrikeEffects.MoveToSpace
			decision_info.choice = []
			decision_info.limitation = []
			decision_info.extra_info = ""
			for space in range(Enums.MinArenaLocation, Enums.MaxArenaLocation + 1):
				if abs(space - opponent_location) == target_range:
					decision_info.limitation.append(space)
					decision_info.choice.append({
						"effect_type": StrikeEffects.MoveToSpace,
						"amount": space,
						"remove_buddies_encountered": effect.get("remove_buddies_encountered", 0)
					})
			if not decision_info.choice.is_empty():
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				create_event(Enums.EventType.EventType_ChooseArenaLocationForEffect, performing_player.my_id, 0)
		StrikeEffects.MoveToSpace:
			var space = effect['amount']
			var remove_buddies_encountered = effect['remove_buddies_encountered']
			var previous_location = performing_player.arena_location
			performing_player.move_to(space, false, remove_buddies_encountered)
			var new_location = performing_player.arena_location
			_append_log_full(Enums.LogType.LogType_CharacterMovement, performing_player, "moves from space %s to %s." % [str(previous_location), str(performing_player.arena_location)])

			if (performing_start < other_start and new_location > other_start) or (performing_start > other_start and new_location < other_start):
				# The opponent's space doesn't count as one you move through
				local_conditions.advanced_through = true
				handle_advanced_through(performing_player, opposing_player)
				performing_player.moved_past_this_strike = true
				if performing_player.strike_stat_boosts.range_includes_if_moved_past:
					performing_player.strike_stat_boosts.range_includes_opponent = true
					_append_log_full(Enums.LogType.LogType_Effect, performing_player, "advanced through the opponent, putting them in range!")
			if ((performing_player.is_in_or_left_of_location(buddy_start, performing_start) and performing_player.is_in_or_right_of_location(buddy_start, new_location)) or
					(performing_player.is_in_or_right_of_location(buddy_start, performing_start) and performing_player.is_in_or_left_of_location(buddy_start, new_location))):
				local_conditions.advanced_through_buddy = true
			_increment_bonus_move_counters(performing_player, abs(performing_start - new_location))
		StrikeEffects.MoveToAnySpace:
			decision_info.clear()
			decision_info.type = Enums.DecisionType.DecisionType_ChooseArenaLocationForEffect
			decision_info.player = performing_player.my_id
			decision_info.choice_card_id = card_id
			decision_info.effect_type = StrikeEffects.MoveToSpace
			decision_info.choice = []
			decision_info.extra_info = ""

			var remove_buddies_encountered = 0
			if 'remove_buddies_encountered' in effect:
				remove_buddies_encountered = effect['remove_buddies_encountered']
				decision_info.extra_info = "Remove the first %s %ss you move onto" % [remove_buddies_encountered, effect['buddy_name']]

			var move_min = 0
			var move_max = 8
			var move_in_attack_range = 'move_in_attack_range' in effect and effect['move_in_attack_range']
			if 'move_min' in effect:
				move_min = effect['move_min']
			if 'move_max' in effect:
				move_max = effect['move_max']

			var advance_only = 'advance_only' in effect and effect['advance_only']

			var and_effect = null
			if 'and' in effect:
				and_effect = effect['and']
				and_handled_elsewhere = true

			decision_info.limitation = []
			# If not moving is an option, enable StrikeEffects.Pass button
			if move_min == 0 or ('optional' in effect and effect['optional']):
				decision_info.limitation.append(0)
				decision_info.choice.append({
					"effect_type": StrikeEffects.Pass,
					"and": and_effect,
				})

			var nowhere_to_move = true
			var player_location = performing_player.arena_location
			var opponent_location = opposing_player.arena_location
			for i in range(Enums.MinArenaLocation, Enums.MaxArenaLocation+1):
				if not performing_player.can_move_to(i, true):
					continue

				if advance_only:
					if performing_player.is_left_of_location(opponent_location) and performing_player.is_right_of_location(i):
						continue
					elif performing_player.is_right_of_location(opponent_location) and performing_player.is_left_of_location(i):
						continue

				var valid_space = false
				if move_in_attack_range:
					var arena_distance = abs(i - get_attack_origin(performing_player, opponent_location))
					var min_range = get_total_min_range(performing_player)
					var max_range = get_total_max_range(performing_player)
					valid_space = min_range <= arena_distance and arena_distance <= max_range
				else:
					var movement_distance = performing_player.movement_distance_between(player_location, i)
					valid_space = move_min <= movement_distance and movement_distance <= move_max

				if valid_space:
					decision_info.limitation.append(i)
					decision_info.choice.append({
						"effect_type": StrikeEffects.MoveToSpace,
						"amount": i,
						"remove_buddies_encountered": remove_buddies_encountered,
						"and": and_effect,
					})
					nowhere_to_move = false

			if not nowhere_to_move:
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				create_event(Enums.EventType.EventType_ChooseArenaLocationForEffect, performing_player.my_id, 0)
			else:
				_append_log_full(Enums.LogType.LogType_CharacterMovement, performing_player, "has no spaces to move to!")
				create_event(Enums.EventType.EventType_BlockMovement, performing_player.my_id, 0)
		StrikeEffects.NameCardOpponentDiscards:
			var amount = effect.get("amount", 1)
			change_game_state(Enums.GameState.GameState_PlayerDecision)
			decision_info.clear()
			decision_info.type = Enums.DecisionType.DecisionType_NameCard_OpponentDiscards
			decision_info.effect_type = StrikeEffects.NameCardOpponentDiscardsInternal
			decision_info.choice_card_id = card_id
			decision_info.player = performing_player.my_id
			decision_info.amount = amount
			decision_info.effect = effect
			decision_info.extra_info = []

			if 'discard_effect' in effect:
				decision_info.bonus_effect = effect['discard_effect']
			create_event(Enums.EventType.EventType_Boost_NameCardOpponentDiscards, performing_player.my_id, decision_info.amount)
		StrikeEffects.NameCardOpponentDiscardsInternal:
			var named_card_name = NullNamedCard
			if effect['card_id'] > 0:
				var named_card = card_db.get_card(effect['card_id'])
				# named_card is the individual card but
				# this should discard "by name", so instead of using that
				# match card.definition['id']'s instead.
				named_card_name = named_card.definition['id']
			decision_info.extra_info.append(named_card_name)
			if decision_info.amount > 1:
				# Naming multiple cards, so queue up another name card
				# and save this one in the extra info.
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.amount -= 1
				create_event(Enums.EventType.EventType_Boost_NameCardOpponentDiscards, performing_player.my_id, decision_info.amount)
			else:
				var before_discard_count = opposing_player.discards.size()
				var effect_copy = decision_info.effect
				var reveal_hand_after = effect_copy.get("reveal_hand_after", false)
				var discard_all_copies = effect_copy.get("discard_all_copies", false)
				for discard_name in decision_info.extra_info:
					opposing_player.discard_matching_or_reveal(
						discard_name,
						discard_all_copies,
						reveal_hand_after # skip_reveal=true if we're revealing the hand afterwards.
					)

				var discarded_card = before_discard_count < opposing_player.discards.size()
				if discarded_card and decision_info.bonus_effect:
					handle_strike_effect(decision_info.choice_card_id, decision_info.bonus_effect, performing_player)
				if reveal_hand_after:
					opposing_player.reveal_hand()
		StrikeEffects.NameRange:
			decision_info.clear()
			decision_info.type = Enums.DecisionType.DecisionType_PickNumberFromRange
			decision_info.player = performing_player.my_id
			decision_info.choice_card_id = card_id
			decision_info.choice = []
			decision_info.limitation = []
			if effect['target_effect'] == StrikeEffects.OpponentDiscardRangeOrReveal:
				decision_info.amount_min = 0
				decision_info.amount = 9
				decision_info.valid_zones = ["Range X", "Range N/A (-)"]
				decision_info.effect_type = "have opponent discard a card including that Range or reveal their hand"
				for i in range(decision_info.amount + 1):
					decision_info.limitation.append(i)
					decision_info.choice.append({
						"effect_type": StrikeEffects.OpponentDiscardRangeOrReveal,
						"target_range": i,
						"amount": 1
					})
				var next_num = decision_info.amount + 1
				for i in range(2):
					decision_info.limitation.append(next_num)
					decision_info.choice.append({
						"effect_type": StrikeEffects.OpponentDiscardRangeOrReveal,
						"target_range": decision_info.valid_zones[i],
						"amount": 1
					})

				change_game_state(Enums.GameState.GameState_PlayerDecision)
				create_event(Enums.EventType.EventType_PickNumberFromRange, performing_player.my_id, 0)
			else:
				assert(false, "Target effect for name_range not found.")
				decision_info.clear()
		StrikeEffects.NameSpeed:
			decision_info.clear()
			decision_info.type = Enums.DecisionType.DecisionType_PickNumberFromRange
			decision_info.player = performing_player.my_id
			decision_info.choice_card_id = card_id
			decision_info.choice = []
			decision_info.limitation = []
			if effect['target_effect'] == StrikeEffects.OpponentDiscardSpeedOrReveal:
				decision_info.amount_min = 0
				decision_info.amount = 10
				decision_info.valid_zones = ["Speed X"]
				decision_info.effect_type = "have opponent discard a card including that Speed or reveal their hand"
				for i in range(decision_info.amount + 1):
					decision_info.limitation.append(i)
					decision_info.choice.append({
						"effect_type": StrikeEffects.OpponentDiscardSpeedOrReveal,
						"target_speed": i,
						"amount": 1
					})
				var next_num = decision_info.amount + 1
				for i in range(1):
					decision_info.limitation.append(next_num)
					decision_info.choice.append({
						"effect_type": StrikeEffects.OpponentDiscardSpeedOrReveal,
						"target_speed": decision_info.valid_zones[i],
						"amount": 1
					})
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				create_event(Enums.EventType.EventType_PickNumberFromRange, performing_player.my_id, 0)
			else:
				assert(false, "Target effect for name_range not found.")
				decision_info.clear()
		StrikeEffects.NegateBoost:
			assert(active_boost)
			_append_log_full(Enums.LogType.LogType_Effect, active_boost.playing_player, "'s boost effect is negated.")
			active_boost.boost_negated = true
			active_boost.discard_on_cleanup = true
			if effect.get('allow_cancel_after_negate', false):
				active_boost.allow_cancel_after_negate = true
		StrikeEffects.OnlyHitsIfOpponentOnAnyBuddy:
			performing_player.strike_stat_boosts.only_hits_if_opponent_on_any_buddy = true
		StrikeEffects.OpponentDiscardNormalsOrReveal:
			var amount = effect['amount']
			amount -= opposing_player.strike_stat_boosts.reduce_discard_effects_by
			var adjusted_effect = effect.duplicate()
			adjusted_effect['amount'] = amount

			var normals_in_hand = opposing_player.get_cards_in_hand_of_type("normal")
			var normal_ids = []
			for card in normals_in_hand:
				normal_ids.append(card.id)
			if normal_ids.size() < amount:
				# Discard all normals and reveal hand.
				_append_log_full(Enums.LogType.LogType_Effect, opposing_player, "discards all normals and reveals their hand.")
				opposing_player.discard(normal_ids)
				opposing_player.reveal_hand()
			elif amount > 0:
				# Opponent chooses which to discard, even if they only have that many to hide how many normals they have.
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_ChooseToDiscard
				decision_info.effect_type = StrikeEffects.OpponentDiscardChooseInternal
				decision_info.effect = adjusted_effect
				decision_info.bonus_effect = null
				decision_info.destination = "discard"
				decision_info.limitation = "normal"
				decision_info.can_pass = false

				decision_info.choice_card_id = card_id
				decision_info.player = opposing_player.my_id
				create_event(Enums.EventType.EventType_Strike_ChooseToDiscard, opposing_player.my_id, amount)
		StrikeEffects.OpponentDiscardRangeOrReveal:
			var target_range = effect['target_range']
			if target_range is String and target_range == "range_from_opponent":
				target_range = opposing_player.distance_to_opponent()

			var range_name_str = target_range
			if not target_range is String:
				range_name_str = "Range %s" % target_range
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "names %s." % range_name_str)
			var card_ids_in_range = []
			if target_range is String:
				if target_range == "Range X":
					# If the range is a string like "TOTAL_POWER".
					for card in opposing_player.hand:
						if card.definition['range_min'] is String or card.definition['range_max'] is String:
							card_ids_in_range.append(card.id)
				elif target_range == "Range N/A (-)":
					# If the range is -1 like Block.
					for card in opposing_player.hand:
						var card_range = card.definition['range_min']
						if is_number(card_range) and card_range == -1:
							card_ids_in_range.append(card.id)
				else:
					assert(false, "Unknown target range")
			else:
				# If the range is an actual number.
				for card in opposing_player.hand:
					# Evaluate any special ranges via get_card_stat.
					var card_range_min = get_card_stat(opposing_player, card, 'range_min')
					var card_range_max = get_card_stat(opposing_player, card, 'range_max')
					if is_number(card_range_min) and is_number(card_range_max):
						if target_range >= card_range_min and target_range <= card_range_max:
							card_ids_in_range.append(card.id)
					elif is_number(card_range_min) and target_range == card_range_min:
						card_ids_in_range.append(card.id)
					elif is_number(card_range_max) and target_range == card_range_max:
						card_ids_in_range.append(card.id)
			if card_ids_in_range.size() > 0:
				# Opponent must choose one of these cards to discard.
				var amount = effect['amount']
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_ChooseToDiscard
				decision_info.effect_type = StrikeEffects.OpponentDiscardChooseInternal
				decision_info.effect = effect
				decision_info.bonus_effect = null
				decision_info.destination = "discard"
				decision_info.limitation = "from_array"
				if target_range is String:
					decision_info.extra_info = "include %s" % target_range
				else:
					decision_info.extra_info = "include Range %s" % target_range
				decision_info.choice = card_ids_in_range
				decision_info.can_pass = false
				decision_info.choice_card_id = card_id
				decision_info.player = opposing_player.my_id
				create_event(Enums.EventType.EventType_Strike_ChooseToDiscard, opposing_player.my_id, amount)
			else:
				# Didn't have any that matched, so forced to reveal hand.
				_append_log_full(Enums.LogType.LogType_Effect, opposing_player, "has no matching cards so their hand is revealed.")
				opposing_player.reveal_hand()
		StrikeEffects.OpponentDiscardSpeedOrReveal:
			var target_speed = effect['target_speed']
			var speed_name_str = target_speed
			if not target_speed is String:
				speed_name_str = "Speed %s" % target_speed
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "names %s." % speed_name_str)
			var card_ids_in_range = []
			if target_speed is String:
				if target_speed == "Speed X":
					# If the speed is a string like "CARDS_IN_HAND".
					for card in opposing_player.hand:
						if card.definition['speed'] is String:
							card_ids_in_range.append(card.id)
				else:
					assert(false, "Unknown target range")
			else:
				# If the range is an actual number.
				for card in opposing_player.hand:
					# Evaluate any special ranges via get_card_stat.
					var card_speed = get_card_stat(opposing_player, card, 'speed')
					if is_number(card_speed):
						if target_speed == card_speed:
							card_ids_in_range.append(card.id)
			if card_ids_in_range.size() > 0:
				# Opponent must choose one of these cards to discard.
				var amount = effect['amount']
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_ChooseToDiscard
				decision_info.effect_type = StrikeEffects.OpponentDiscardChooseInternal
				decision_info.effect = effect
				decision_info.bonus_effect = null
				decision_info.destination = "discard"
				decision_info.limitation = "from_array"
				if target_speed is String:
					decision_info.extra_info = "include %s" % target_speed
				else:
					decision_info.extra_info = "include Speed %s" % target_speed
				decision_info.choice = card_ids_in_range
				decision_info.can_pass = false
				decision_info.choice_card_id = card_id
				decision_info.player = opposing_player.my_id
				create_event(Enums.EventType.EventType_Strike_ChooseToDiscard, opposing_player.my_id, amount)

			else:
				# Didn't have any that matched, so forced to reveal hand.
				_append_log_full(Enums.LogType.LogType_Effect, opposing_player, "has no matching cards so their hand is revealed.")
				opposing_player.reveal_hand()
		StrikeEffects.RemoveBuddyNearOpponent:
			var buddies = []
			var same_space_allowed = effect['same_space_allowed']
			var offset_allowed = effect['offset_allowed']
			var optional = 'optional' in effect and effect['optional']
			if same_space_allowed:
				buddies += performing_player.get_buddies_on_opponent()
			if offset_allowed == 1:
				buddies += performing_player.get_buddies_adjacent_opponent()

			if buddies.size() > 0:
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_ChooseArenaLocationForEffect
				decision_info.player = performing_player.my_id
				decision_info.choice_card_id = card_id
				decision_info.effect_type = StrikeEffects.RemoveBuddyNearOpponent
				decision_info.choice = []
				decision_info.limitation = []
				decision_info.source = effect['buddy_name']
				var and_with_bonus = effect.get('if_removed_effect')
				if optional:
					decision_info.limitation.append(0)
					decision_info.choice.append({
						"effect_type": StrikeEffects.Pass,
					})
				for buddy_id in buddies:
					decision_info.limitation.append(performing_player.get_buddy_location(buddy_id))
					decision_info.choice.append({
						"effect_type": StrikeEffects.RemoveBuddy,
						"buddy_id": buddy_id,
						"and": and_with_bonus
					})
				if decision_info.limitation.size() > 1:
					# There are multiple choices, so player must choose.
					change_game_state(Enums.GameState.GameState_PlayerDecision)
					create_event(Enums.EventType.EventType_ChooseArenaLocationForEffect, performing_player.my_id, 0)
				else:
					# Just do it immediately.
					handle_strike_effect(card_id, decision_info.choice[0], performing_player)
		StrikeEffects.RemoveXBuddies:
			if 'reset_strike_x' in effect and effect['reset_strike_x']:
				performing_player.strike_stat_boosts.strike_x = 0
			var buddies = performing_player.get_buddies_in_play()
			if buddies.size() > 0:
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_ChooseArenaLocationForEffect
				decision_info.player = performing_player.my_id
				decision_info.choice_card_id = card_id
				decision_info.effect_type = StrikeEffects.RemoveBuddyNearOpponent
				decision_info.choice = []
				decision_info.limitation = []
				decision_info.source = effect['buddy_name']
				# Add optional pass.
				decision_info.limitation.append(0)
				decision_info.choice.append({
					"effect_type": StrikeEffects.Pass,
				})
				var and_effect = null
				if buddies.size() == 1:
					# This is the last iteration, so do not include the remove_X_buddies recursive effect.
					pass
				else:
					and_effect = {
						"effect_type": StrikeEffects.RemoveXBuddies,
						"buddy_name": "Ice Spike",
					}
				for buddy_id in buddies:
					decision_info.limitation.append(performing_player.get_buddy_location(buddy_id))
					decision_info.choice.append({
						"effect_type": StrikeEffects.RemoveBuddy,
						"increase_strike_x": 1,
						"buddy_id": buddy_id,
						"and": and_effect
					})
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				create_event(Enums.EventType.EventType_ChooseArenaLocationForEffect, performing_player.my_id, 0)
		StrikeEffects.ReplaceWildSwing:
			# Assumption: this is still before any meaningful strike stats have happened.
			var attack_card = active_strike.get_player_card(performing_player)
			var previous_attack_goes_to = effect.get("previous_attack_to", "discard")
			performing_player.invalid_card_moved_elsewhere = true
			match previous_attack_goes_to:
				"gauge":
					performing_player.add_to_gauge(attack_card)
				"hand":
					performing_player.add_to_hand(attack_card, true)
				"discard":
					performing_player.add_to_discards(attack_card)
			if not effect.get("skip_swing"):
				performing_player.wild_strike(true)
		StrikeEffects.RevealCopyForAdvantage:
			var copy_id = effect['copy_id']
			# The player has selected to reveal a copy if they have one.
			# Otherwise, do nothing.
			var copy_card_id = performing_player.get_copy_in_hand(copy_id)
			if copy_card_id != -1:
				var card_name = card_db.get_card_name(copy_card_id)
				next_turn_player = performing_player.my_id
				performing_player.reveal_card_ids([copy_card_id])
				create_event(Enums.EventType.EventType_RevealCard, performing_player.my_id, copy_card_id)
				create_event(Enums.EventType.EventType_Strike_GainAdvantage, performing_player.my_id, 0)
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "reveals a copy of %s in their hand." % _log_card_name(card_name))
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "gains Advantage!")
		StrikeEffects.RevealHand:
			if 'opponent' in effect and effect['opponent']:
				opposing_player.reveal_hand()
			else:
				performing_player.reveal_hand()
		StrikeEffects.RevealSingleCard:
			var card_id_to_reveal = effect['card_id']
			performing_player.reveal_card_ids([card_id_to_reveal])
			var card_name = card_db.get_card_name(card_id_to_reveal)
			_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "reveals %s from hand." % _log_card_name(card_name))
		StrikeEffects.RevealHandAndTopdeck:
			if 'opponent' in effect and effect['opponent']:
				opposing_player.reveal_hand_and_topdeck()
			else:
				performing_player.reveal_hand_and_topdeck()
		StrikeEffects.RevealTopdeck:
			if 'opponent' in effect and effect['opponent']:
				opposing_player.reveal_topdeck()
			else:
				var reveal_to_both = false
				if 'reveal_to_both' in effect and effect['reveal_to_both']:
					reveal_to_both = true
				performing_player.reveal_topdeck(reveal_to_both)
		StrikeEffects.RevealStrike:
			if performing_player == active_strike.initiator:
				active_strike.initiator_set_face_up = true
				_append_log_full(Enums.LogType.LogType_Strike, performing_player, "initiates with a face-up attack!")
				var card_name = card_db.get_card_name(active_strike.initiator_card.id)
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "is striking with %s." % _log_card_name(card_name))
			else:
				active_strike.defender_set_face_up = true
				_append_log_full(Enums.LogType.LogType_Strike, performing_player, "responds with a face-up attack!")
				var card_name = card_db.get_card_name(active_strike.defender_card.id)
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "is striking with %s." % _log_card_name(card_name))
			create_event(Enums.EventType.EventType_RevealStrike_OnePlayer, performing_player.my_id, 0)
		StrikeEffects.MayGenerateGaugeWithForce:
			performing_player.strike_stat_boosts.may_generate_gauge_with_force = true
		StrikeEffects.MayInvalidateUltras:
			performing_player.strike_stat_boosts.may_invalidate_ultras = true
		StrikeEffects.MoveBuddy:
			var buddy_id = ""
			if 'buddy_id' in effect:
				buddy_id = effect['buddy_id']
			decision_info.clear()
			decision_info.choice = []
			decision_info.limitation = []
			var optional = 'optional' in effect and effect['optional']
			if optional:
				decision_info.limitation.append(0)
				decision_info.choice.append({
					"effect_type": StrikeEffects.Pass
				})
			var min_spaces = effect['amount']
			var max_spaces = effect['amount2']
			for i in range(Enums.MinArenaLocation, Enums.MaxArenaLocation + 1):
				var distance = abs(performing_player.get_buddy_location() - i)
				if distance >= min_spaces and distance <= max_spaces:
					decision_info.limitation.append(i)
					var location_choice = {
						"effect_type": StrikeEffects.PlaceBuddyIntoSpace,
						"buddy_id": buddy_id,
						"amount": i
					}
					if 'strike_after' in effect and effect['strike_after']:
						location_choice["and"] = {
							"effect_type": StrikeEffects.Strike
						}
					decision_info.choice.append(location_choice)
			if decision_info.limitation.size() > 1 or (not optional and decision_info.limitation.size() > 0):
				decision_info.type = Enums.DecisionType.DecisionType_ChooseArenaLocationForEffect
				decision_info.player = performing_player.my_id
				decision_info.choice_card_id = card_id
				decision_info.effect_type = StrikeEffects.PlaceBuddyIntoSpace
				decision_info.source = effect['buddy_name']
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				create_event(Enums.EventType.EventType_ChooseArenaLocationForEffect, performing_player.my_id, 0)
		StrikeEffects.MoveToBuddy:
			var buddy_id = ""
			if 'buddy_id' in effect:
				buddy_id = effect['buddy_id']
			var buddy_name = performing_player.get_buddy_name(buddy_id)
			var buddy_location = performing_player.get_buddy_location(buddy_id)
			var previous_location = performing_player.arena_location
			performing_player.move_to(buddy_location)
			_append_log_full(Enums.LogType.LogType_CharacterMovement, performing_player, "moves to %s, from space %s to %s." % [buddy_name, str(previous_location), str(performing_player.arena_location)])
		StrikeEffects.MoveToBoostSpace:
			var boost_buddy_id = performing_player.get_buddy_id_for_boost(card_id)
			var buddy_name = performing_player.get_buddy_name(boost_buddy_id)
			var buddy_location = performing_player.get_buddy_location(boost_buddy_id)
			var previous_location = performing_player.arena_location
			performing_player.move_to(buddy_location)
			_append_log_full(Enums.LogType.LogType_CharacterMovement, performing_player, "moves to %s, from space %s to %s." % [buddy_name, str(previous_location), str(performing_player.arena_location)])
		StrikeEffects.MultiplyPowerBonuses:
			performing_player.strike_stat_boosts.power_bonus_multiplier = max(effect['amount'], performing_player.strike_stat_boosts.power_bonus_multiplier)
		StrikeEffects.MultiplyPositivePowerBonuses:
			performing_player.strike_stat_boosts.power_bonus_multiplier_positive_only = max(effect['amount'], performing_player.strike_stat_boosts.power_bonus_multiplier_positive_only)
		StrikeEffects.MultiplySpeedBonuses:
			performing_player.strike_stat_boosts.speed_bonus_multiplier = max(effect['amount'], performing_player.strike_stat_boosts.speed_bonus_multiplier)
		StrikeEffects.NonlethalAttack:
			performing_player.strike_stat_boosts.deal_nonlethal_damage = true
		StrikeEffects.RegainOncePerGameResource:
			performing_player.once_per_game_resource = 1
		StrikeEffects.UseOncePerGameResource:
			performing_player.once_per_game_resource = 0
		StrikeEffects.OpponentCantMoveIfInRange:
			opposing_player.strike_stat_boosts.cannot_move_if_in_opponents_range = true
			_append_log_full(Enums.LogType.LogType_Effect, opposing_player, "is prevented from moving while in %s's range." % performing_player.name)
		StrikeEffects.OpponentCantMovePast:
			opposing_player.cannot_move_past_opponent = true
			create_event(Enums.EventType.EventType_Strike_OpponentCantMovePast, performing_player.my_id, 0)
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "cannot be advanced through!")
		StrikeEffects.OpponentCantMovePastBuddy:
			var buddy_id = ""
			if 'buddy_id' in effect:
				buddy_id = effect['buddy_id']
			else:
				buddy_id = performing_player.buddy_id_to_index.keys()[0]
			var buddy_name = performing_player.get_buddy_name(buddy_id)

			opposing_player.cannot_move_past_opponent_buddy_id = buddy_id
			create_event(Enums.EventType.EventType_Strike_OpponentCantMovePast, performing_player.my_id, 0, "", buddy_name)
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "'s %s cannot be advanced through!" % buddy_name)
		StrikeEffects.RemoveOpponentCantMovePast:
			opposing_player.cannot_move_past_opponent = false
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "is no longer blocking opponent movement.")
		StrikeEffects.RemoveOpponentCantMovePastBuddy:
			var buddy_id = ""
			if 'buddy_id' in effect:
				buddy_id = effect['buddy_id']
			else:
				buddy_id = performing_player.buddy_id_to_index.keys()[0]
			var buddy_name = performing_player.get_buddy_name(buddy_id)

			opposing_player.cannot_move_past_opponent_buddy_id = null
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "'s %s is no longer blocking opponent movement." % buddy_name)
		StrikeEffects.ReturnAttackToTopOfDeck:
			if active_strike.extra_attack_in_progress:
				var extra_card = active_strike.extra_attack_data.extra_attack_card
				var extra_card_name = extra_card.definition['display_name']

				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "returns their attack %s to the top of their deck." % _log_card_name(extra_card_name))
				performing_player.add_to_top_of_deck(extra_card, true)
				active_strike.cards_in_play.erase(extra_card) #???
			else:
				performing_player.strike_stat_boosts.attack_to_topdeck_on_cleanup = true
				handle_strike_attack_immediate_removal(performing_player)
		StrikeEffects.ReturnAllCopiesOfTopDiscardToHand:
			performing_player.return_all_copies_of_top_discard_to_hand()
		StrikeEffects.Nothing:
			# Do nothing.
			pass
		StrikeEffects.OpponentDiscardChoose:
			var allow_fewer = 'allow_fewer' in effect and effect['allow_fewer']
			var destination = "discard"
			if 'destination' in effect:
				destination = effect['destination']
			var discard_effect = null
			if 'discard_effect' in effect:
				discard_effect = effect['discard_effect']

			var this_effect = effect.duplicate()
			if str(this_effect['amount']) == "force_spent_before_strike":
				# intentionally performing_player, rather than choice_player
				this_effect['amount'] = performing_player.force_spent_before_strike
			elif str(this_effect['amount']) == "CARDS_DISCARDED_THIS_STRIKE":
				this_effect['amount'] = active_strike.cards_discarded_this_strike

			var discard_amount = this_effect['amount']
			if not allow_fewer:
				discard_amount -= opposing_player.strike_stat_boosts.reduce_discard_effects_by
				if discard_amount < 0:
					discard_amount = 0
			this_effect['amount'] = discard_amount

			if discard_amount > 0 and (opposing_player.hand.size() > discard_amount or (allow_fewer and opposing_player.hand.size() > 0)):
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_ChooseToDiscard
				decision_info.effect_type = StrikeEffects.OpponentDiscardChooseInternal
				decision_info.effect = this_effect
				decision_info.bonus_effect = discard_effect
				decision_info.destination = destination
				decision_info.limitation = ""
				decision_info.can_pass = false

				decision_info.choice_card_id = card_id
				decision_info.player = opposing_player.my_id
				create_event(Enums.EventType.EventType_Strike_ChooseToDiscard, opposing_player.my_id, discard_amount, "", allow_fewer)
			else:
				create_event(Enums.EventType.EventType_Strike_ChooseToDiscard_Info, opposing_player.my_id, discard_amount)
				# Forced to discard whole hand.
				var card_ids = []
				if discard_amount > 0 and opposing_player.hand.size() > 0:
					assert(opposing_player.hand.size() <= discard_amount)
					card_ids = opposing_player.get_card_ids_in_hand()
					if destination == "discard":
						opposing_player.discard_hand()
					elif destination == "reveal":
						opposing_player.reveal_hand()

				if discard_effect:
					discard_effect = discard_effect.duplicate()
					discard_effect['discarded_card_ids'] = card_ids
					do_effect_if_condition_met(opposing_player, card_id, discard_effect, local_conditions)
				elif len(card_ids) < discard_amount and 'smaller_discard_effect' in effect:
					do_effect_if_condition_met(opposing_player, card_id, effect['smaller_discard_effect'], local_conditions)
		StrikeEffects.OpponentDiscardChooseInternal:
			var cards = effect['card_ids']
			var card_names = card_db.get_card_names(cards)
			if effect['destination'] == "discard":
				_append_log_full(Enums.LogType.LogType_CardInfo, opposing_player, "has %s choose cards to discard: %s." % [performing_player.name, _log_card_name(card_names)])
				performing_player.discard(cards)
			elif effect['destination'] == "reveal":
				_append_log_full(Enums.LogType.LogType_CardInfo, opposing_player, "has %s choose cards to reveal: %s." % [performing_player.name, _log_card_name(card_names)])
				performing_player.reveal_card_ids(cards)
				for revealed_card_id in cards:
					create_event(Enums.EventType.EventType_RevealCard, performing_player.my_id, revealed_card_id)
		StrikeEffects.OpponentDiscardHand:
			var num_discarded = opposing_player.hand.size()

			if opposing_player.strike_stat_boosts.reduce_discard_effects_by > 0:
				var manual_discard_effect = {
					"effect_type": StrikeEffects.OpponentDiscardChoose,
					"amount": num_discarded
				} # opponent_discard_choose will handle the smaller discard amount
				handle_strike_effect(card_id, manual_discard_effect, performing_player)
				num_discarded -= opposing_player.strike_stat_boosts.reduce_discard_effects_by
			else:
				opposing_player.discard_hand()

			if 'save_num_discarded_as_strike_x' in effect and effect['save_num_discarded_as_strike_x']:
				_append_log_full(Enums.LogType.LogType_Strike, performing_player, "'s X for this strike is set to the number of discarded cards, %s." % num_discarded)
				performing_player.set_strike_x(num_discarded)
		StrikeEffects.OpponentDiscardRandom:
			var discard_amount = effect['amount']
			discard_amount -= opposing_player.strike_stat_boosts.reduce_discard_effects_by
			if discard_amount < 0:
				discard_amount = 0

			var discard_ids = opposing_player.pick_random_cards_from_hand(discard_amount)
			if discard_ids.size() > 0:
				var discarded_names = card_db.get_card_names(discard_ids)
				if 'destination' in effect and effect['destination'] == "overdrive":
					_append_log_full(Enums.LogType.LogType_CardInfo, opposing_player, "discards random card(s) to opponent's overdrive: %s." % _log_card_name(discarded_names))
					opposing_player.discard(discard_ids)
					performing_player.move_cards_to_overdrive(discard_ids, "opponent_discard")
				else:
					_append_log_full(Enums.LogType.LogType_CardInfo, opposing_player, "discards random card(s): %s." % _log_card_name(discarded_names))
					opposing_player.discard(discard_ids)
		StrikeEffects.WonderlandAddCard:
			_exceeded_wonderland_active = false
			var wc_id = effect['card_id']
			# Move card from discard or sealed to Wonderland, replacing old card
			var found = false
			for search_player in [opposing_player, performing_player]:
				if found: break
				if not search_player.is_card_in_discards(wc_id) and not search_player.is_card_in_sealed(wc_id):
					continue
				if search_player.is_card_in_discards(wc_id):
					search_player.remove_card_from_discards(wc_id)
				else:
					search_player.remove_card_from_sealed(wc_id)
				var card = card_db.get_card(wc_id)
				if not card: continue
				found = true
				# Replace current Wonderland card (if any) with the chosen card
				if performing_player.set_aside_cards.size() > 0:
					var old = performing_player.set_aside_cards[0]
					performing_player.set_aside_cards.clear()
					opposing_player.discards.append(old)
					if old.definition.get("id") != "wonderland":
						create_event(Enums.EventType.EventType_AddToDiscard, opposing_player.my_id, old.id, "", 0)
				performing_player.add_to_set_aside(card)
				create_event(Enums.EventType.EventType_AddToStored, performing_player.my_id, card.id)
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "adds %s to Wonderland!" % _log_card_name(card.definition['display_name']))
		StrikeEffects.Pass:
			# Do nothing.
			pass
		StrikeEffects.ReneaPreStrikeReveal:
			_renea_handle_pre_strike_reveal(performing_player)
		StrikeEffects.ReneaPreStrikeDone:
			# All facedown effects processed
			active_character_action = false
			performing_player.renea_pre_strike_effects = []
			performing_player.renea_pre_strike_index = 0
			decision_info.clear()
			decision_info.type = Enums.DecisionType.DecisionType_None
			if performing_player.renea_exceed_revealing:
				# Exceed action reveal: finish the exceed turn, no strike setup.
				performing_player.renea_exceed_revealing = false
				continue_player_action_resolution(performing_player)
			elif performing_player.renea_pre_strike_needs_fss:
				# Pre-strike: fire ForceStartStrike to enter strike selection
				create_event(Enums.EventType.EventType_ForceStartStrike, performing_player.my_id, 0)
				change_game_state(Enums.GameState.GameState_PickAction)
			elif performing_player.renea_pre_strike_response and active_strike:
				# Response: the strike already exists; resume defender card selection.
				strike_setup_defender_response()
			performing_player.renea_pre_strike_needs_fss = true  # reset to default
			performing_player.renea_pre_strike_response = false
		StrikeEffects.ReneaRevealFdDo:
			# Player chose a specific boost to resolve first; reorder remaining list
			var renea_fd_idx = effect.get("boost_idx", -1)
			if renea_fd_idx >= 0:
				var renea_fd_player = performing_player
				var renea_fd_reorder = []
				for renea_fd_bc in renea_fd_player.continuous_boosts:
					if renea_fd_bc.definition.get("boost") and renea_fd_bc.definition["boost"].get("facedown"):
						renea_fd_reorder.append(renea_fd_bc.id)
				if renea_fd_idx < renea_fd_reorder.size():
					var chosen_id = renea_fd_reorder[renea_fd_idx]
					renea_fd_reorder.erase(chosen_id)
					renea_fd_reorder.insert(0, chosen_id)
					renea_fd_player.renea_fd_pending = renea_fd_reorder
		StrikeEffects.ReneaFdOrderFirst:
			# Pre-strike order choice: move chosen effect to current processing position
			var renea_order_idx = effect.get("pre_strike_idx", -1)
			var renea_base_idx = performing_player.renea_pre_strike_index
			if renea_order_idx >= 0 and renea_order_idx < performing_player.renea_pre_strike_effects.size() and renea_order_idx != renea_base_idx:
				var chosen = performing_player.renea_pre_strike_effects[renea_order_idx]
				performing_player.renea_pre_strike_effects.remove_at(renea_order_idx)
				performing_player.renea_pre_strike_effects.insert(renea_base_idx, chosen)
			_renea_process_next(performing_player)
		StrikeEffects.ReneaBriefcaseHit:
			# Exceed passive hit: put bottom card of opponent's discard with a
			# continuous/immediate Boost into the briefcase. Index 0 is the bottom of the pile.
			var renea_bh_opp = _get_player(get_other_player(performing_player.my_id))
			for renea_bh_i in range(renea_bh_opp.discards.size()):
				var renea_bh_card = renea_bh_opp.discards[renea_bh_i]
				var renea_bh_boost = renea_bh_card.definition.get("boost", {})
				var renea_bh_bt = renea_bh_boost.get("boost_type", "")
				if renea_bh_bt in ["continuous", "immediate"]:
					renea_bh_opp.remove_card_from_discards(renea_bh_card.id)
					performing_player.add_to_briefcase(renea_bh_card)
					_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "adds %s from bottom of opponent's discard to Briefcase." % _log_card_name(card_db.get_card_name(renea_bh_card.id)))
					break
		StrikeEffects.ReneaOnExceed:
			# On exceed: put up to 3 cards of opponent's discard with continuous/immediate
			# boosts into the briefcase
			var renea_oe_opp = _get_player(get_other_player(performing_player.my_id))
			var renea_oe_count = 0
			var renea_oe_i = 0
			while renea_oe_i < renea_oe_opp.discards.size() and renea_oe_count < 3:
				var renea_oe_card = renea_oe_opp.discards[renea_oe_i]
				var renea_oe_boost = renea_oe_card.definition.get("boost", {})
				var renea_oe_bt = renea_oe_boost.get("boost_type", "")
				if renea_oe_bt in ["continuous", "immediate"]:
					renea_oe_opp.remove_card_from_discards(renea_oe_card.id)
					performing_player.add_to_briefcase(renea_oe_card)
					renea_oe_count += 1
					_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "adds %s to Briefcase." % _log_card_name(card_db.get_card_name(renea_oe_card.id)))
				else:
					renea_oe_i += 1
			if renea_oe_count > 0:
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "Briefcase now contains %s card(s)." % performing_player.set_aside_cards.size())
		StrikeEffects.PlaceBoostInSpace:
			var in_attack_range = 'in_attack_range' in effect and effect['in_attack_range']
			var valid_locations = null
			if 'valid_locations' in effect:
				valid_locations = effect['valid_locations']
			var stop_on_space_effect = 'stop_on_space_effect' in effect and 'stop_on_space_effect'
			var boost_already_placed = 'boost_already_placed' in effect and effect['boost_already_placed']

			change_game_state(Enums.GameState.GameState_PlayerDecision)
			decision_info.clear()
			decision_info.type = Enums.DecisionType.DecisionType_ChooseArenaLocationForEffect
			decision_info.player = performing_player.my_id
			decision_info.choice_card_id = card_id
			decision_info.effect_type = StrikeEffects.PlaceBoostInSpace
			var boost_name = card_db.get_card(card_id).definition['boost']['display_name']
			decision_info.source = boost_name
			decision_info.choice = []
			decision_info.limitation = []
			var if_placed_effect = null
			if 'if_placed_effect' in effect:
				if_placed_effect = effect['if_placed_effect']
			if 'optional' in effect and effect['optional']:
				decision_info.limitation.append(0)
				decision_info.choice.append({
					"effect_type": StrikeEffects.Pass
				})
			for i in range(Enums.MinArenaLocation, Enums.MaxArenaLocation + 1):
				if in_attack_range and not is_location_in_range(performing_player, active_strike.get_player_card(performing_player), i):
					continue
				if valid_locations != null and i not in valid_locations:
					continue

				decision_info.limitation.append(i)
				decision_info.choice.append({
					"effect_type": StrikeEffects.PlaceBoostInSpaceInternal,
					"card_id": card_id,
					"location": i,
					"and": if_placed_effect,
					"stop_on_space_effect": stop_on_space_effect,
					"boost_already_placed": boost_already_placed
				})
			create_event(Enums.EventType.EventType_ChooseArenaLocationForEffect, performing_player.my_id, 0)
		StrikeEffects.PlaceBoostInSpaceInternal:
			var location = effect['location']
			var placed_card_id = effect['card_id']
			var stop_on_space_effect = effect['stop_on_space_effect']

			if effect['boost_already_placed']:
				performing_player.change_boost_location(placed_card_id, location)
			else:
				performing_player.add_boost_to_location(placed_card_id, location, stop_on_space_effect)
		StrikeEffects.LightningrodStrike:
			var lightning_card_id = effect['card_id']
			var location = effect['location']
			var card_name = effect['card_name']

			# Remove lightning rod and put the card back in hand.
			var lightning_card = performing_player.remove_lightning_card(lightning_card_id, location)
			performing_player.add_to_hand(lightning_card, true)
			_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "adds Lightning Rod %s to their hand." % _log_card_name(card_name))
			create_event(Enums.EventType.EventType_PlaceLightningRod, performing_player.my_id, lightning_card_id, "", location, false)

			# Deal the damage
			var damage_effect = {
				"effect_type": StrikeEffects.TakeDamage,
				"opponent": true,
				"nonlethal": true,
				"amount": 2
			}
			handle_strike_effect(lightning_card_id, damage_effect, performing_player)
		StrikeEffects.MoveToLightningrods:
			var valid_locations = []
			for i in range(Enums.MinArenaLocation, Enums.MaxArenaLocation + 1):
				var lightningzone = performing_player.get_lightningrod_zone_for_location(i)
				if len(lightningzone) > 0:
					if performing_player.can_move_to(i, true):
						if i not in valid_locations:
							valid_locations.append(i)
					elif opposing_player.is_in_location(i):
						# If the opponent is on a lightning rod, you can treat this like Close.
						var direction = 1
						if performing_player.arena_location < opposing_player.arena_location:
							direction = -1

						# Include the next available space closest to the opponent.
						# Loop from i towards the player.
						# The player's current space should be usable if they're adjacent to the opponent.
						for test_location in range(i, performing_player.arena_location + direction, direction):
							if performing_player.is_overlapping_opponent(test_location):
								continue
							if performing_player.can_move_to(test_location, true) or test_location == performing_player.arena_location:
								if performing_player.cannot_move:
									break
								if test_location not in valid_locations:
									valid_locations.append(test_location)
								break

			if len(valid_locations) > 0:
				# Let the player choose where to go.
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_ChooseArenaLocationForEffect
				decision_info.player = performing_player.my_id
				decision_info.choice_card_id = card_id
				decision_info.effect_type = StrikeEffects.MoveToSpace
				decision_info.choice = []
				decision_info.limitation = []
				decision_info.extra_info = ""

				for location in valid_locations:
					decision_info.limitation.append(location)
					decision_info.choice.append({
						"effect_type": StrikeEffects.MoveToSpace,
						"amount": location,
						"remove_buddies_encountered": false,
					})

				change_game_state(Enums.GameState.GameState_PlayerDecision)
				create_event(Enums.EventType.EventType_ChooseArenaLocationForEffect, performing_player.my_id, 0)
			else:
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "has no lightning rods to move to!")
		StrikeEffects.PlaceLightningrod:
			var source = effect['source']
			var limitation = effect['limitation']
			var lightning_card
			var valid_locations = []

			match limitation:
				"any":
					for i in range(Enums.MinArenaLocation, Enums.MaxArenaLocation + 1):
						valid_locations.append(i)
				"attack_range":
					assert(active_strike, "No active strike for lightningrod attack_range.")
					var attack_card = active_strike.get_player_card(performing_player)
					for i in range(Enums.MinArenaLocation, Enums.MaxArenaLocation + 1):
						if is_location_in_range(performing_player, attack_card, i):
							valid_locations.append(i)
				_:
					assert(false, "Unknown lightningrod limitation.")

			# Make sure not to handle the attack card before the range check above,
			# because discarding the attack card here will force the range check
			# to fail as the attack is no longer valid.
			match source:
				"top_discard":
					lightning_card = performing_player.get_top_discard_card()
				"this_attack_card":
					lightning_card = active_strike.get_player_card(performing_player)
					# If this is the current attack, get rid of it now, putting it on top the discard pile.
					# This is convenient since now lightning rods always come from the top discard card.
					performing_player.strike_stat_boosts.discard_attack_now = true
					handle_strike_attack_immediate_removal(performing_player)
				_:
					assert(false, "Unknown lightningrod source.")

			if lightning_card and valid_locations:
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_ChooseArenaLocationForEffect
				decision_info.player = performing_player.my_id
				decision_info.choice_card_id = card_id
				decision_info.effect_type = StrikeEffects.PlaceLightningrod
				decision_info.choice = []
				decision_info.limitation = []
				for i in valid_locations:
					decision_info.limitation.append(i)
					decision_info.choice.append({
						"effect_type": StrikeEffects.PlaceLightningrodInternal,
						"location": i,
					})
				create_event(Enums.EventType.EventType_ChooseArenaLocationForEffect, performing_player.my_id, 0)
		StrikeEffects.PlaceLightningrodInternal:
			var location = effect['location']
			performing_player.place_top_discard_as_lightningrod(location)
		StrikeEffects.PlaceBuddyAtRange:
			handle_place_buddy_at_range(performing_player, card_id, effect)
		StrikeEffects.PlaceBuddyIntoSpace:
			var space = effect['amount']
			var buddy_id = ""
			if 'buddy_id' in effect:
				buddy_id = effect['buddy_id']
			var old_buddy_pos = performing_player.get_buddy_location(buddy_id)
			performing_player.place_buddy(space, buddy_id)

			var buddy_name = performing_player.get_buddy_name(buddy_id)
			if old_buddy_pos == -1:
				_append_log_full(Enums.LogType.LogType_CharacterMovement, performing_player, "moves %s to space %s." % [buddy_name, str(space)])
			else:
				_append_log_full(Enums.LogType.LogType_CharacterMovement, performing_player, "moves %s from space %s to %s." % [buddy_name, str(old_buddy_pos), str(space)])

			if 'place_other_buddy_effect' in effect:
				handle_place_buddy_at_range(performing_player, card_id, effect['place_other_buddy_effect'])
		StrikeEffects.PlaceBuddyInAnySpace:
			var buddy_id = ""
			if 'buddy_id' in effect:
				buddy_id = effect['buddy_id']
			change_game_state(Enums.GameState.GameState_PlayerDecision)
			decision_info.clear()
			decision_info.type = Enums.DecisionType.DecisionType_ChooseArenaLocationForEffect
			decision_info.player = performing_player.my_id
			decision_info.choice_card_id = card_id
			decision_info.effect_type = StrikeEffects.PlaceBuddyIntoSpace
			decision_info.source = effect['buddy_name']
			decision_info.choice = []
			decision_info.limitation = []
			if 'optional' in effect and effect['optional']:
				decision_info.limitation.append(0)
				decision_info.choice.append({
					"effect_type": StrikeEffects.Pass
				})
			for i in range(Enums.MinArenaLocation, Enums.MaxArenaLocation + 1):
				decision_info.limitation.append(i)
				var new_choice = {
					"effect_type": StrikeEffects.PlaceBuddyIntoSpace,
					"buddy_id": buddy_id,
					"amount": i
				}
				if 'additional_effect' in effect:
					new_choice['and'] = effect['additional_effect']
				decision_info.choice.append(new_choice)
			create_event(Enums.EventType.EventType_ChooseArenaLocationForEffect, performing_player.my_id, 0)
		StrikeEffects.PlaceBuddyInAttackRange:
			var buddy_id = ""
			if 'buddy_id' in effect:
				buddy_id = effect['buddy_id']
			decision_info.clear()
			decision_info.choice = []
			decision_info.limitation = []
			var attack_card = active_strike.get_player_card(performing_player)
			var optional = 'optional' in effect and effect['optional']
			if optional:
				decision_info.limitation.append(0)
				decision_info.choice.append({
					"effect_type": StrikeEffects.Pass
				})
			for i in range(Enums.MinArenaLocation, Enums.MaxArenaLocation + 1):
				if is_location_in_range(performing_player, attack_card, i):
					decision_info.limitation.append(i)
					var new_choice = {
						"effect_type": StrikeEffects.PlaceBuddyIntoSpace,
						"buddy_id": buddy_id,
						"amount": i
					}
					if 'additional_effect' in effect:
						new_choice['and'] = effect['additional_effect']
					decision_info.choice.append(new_choice)
			if decision_info.limitation.size() > 1 or (not optional and decision_info.limitation.size() > 0):
				decision_info.type = Enums.DecisionType.DecisionType_ChooseArenaLocationForEffect
				decision_info.player = performing_player.my_id
				decision_info.choice_card_id = card_id
				decision_info.effect_type = StrikeEffects.PlaceBuddyIntoSpace
				decision_info.source = effect['buddy_name']
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				create_event(Enums.EventType.EventType_ChooseArenaLocationForEffect, performing_player.my_id, 0)
		StrikeEffects.PlaceBuddyOntoOpponent:
			var buddy_id = ""
			if 'buddy_id' in effect:
				buddy_id = effect['buddy_id']
			var old_buddy_pos = performing_player.get_buddy_location(buddy_id)
			var buddy_name = performing_player.get_buddy_name(buddy_id)
			performing_player.place_buddy(opposing_player.arena_location, buddy_id)
			var space = performing_player.get_buddy_location(buddy_id)
			if old_buddy_pos == -1:
				_append_log_full(Enums.LogType.LogType_CharacterMovement, performing_player, "moves %s to %s on space %s." % [buddy_name, opposing_player.name, str(space)])
			else:
				_append_log_full(Enums.LogType.LogType_CharacterMovement, performing_player, "moves %s to %s, from space %s to %s." % [buddy_name, opposing_player.name, str(old_buddy_pos), str(space)])
		StrikeEffects.PlaceBuddyOntoSelf:
			var buddy_id = ""
			if 'buddy_id' in effect:
				buddy_id = effect['buddy_id']
			var old_buddy_pos = performing_player.get_buddy_location(buddy_id)
			var buddy_name = performing_player.get_buddy_name(buddy_id)
			performing_player.place_buddy(performing_player.arena_location, buddy_id)
			var space = performing_player.get_buddy_location(buddy_id)
			if old_buddy_pos == -1:
				_append_log_full(Enums.LogType.LogType_CharacterMovement, performing_player, "moves %s to themselves on space %s." % [buddy_name, str(space)])
			else:
				_append_log_full(Enums.LogType.LogType_CharacterMovement, performing_player, "moves %s to themselves, from space %s to %s." % [buddy_name, str(old_buddy_pos), str(space)])
		StrikeEffects.PlaceTopdeckUnderBoost:
			performing_player.place_top_deck_under_boost(card_id)
		StrikeEffects.PlayBoostWithCardsUnder:
			performing_player.setup_boost_with_cards_under(card_id)
		StrikeEffects.DrawCardsUnderBoostAndRemove:
			var boost_name = card_db.get_card_name(card_id)
			var cards_under_boost = performing_player.get_cards_under_boost(card_id)
			_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "adds %s card(s) under %s to their hand." % [len(cards_under_boost), boost_name])
			for card in cards_under_boost:
				performing_player.add_to_hand(card, false)
			performing_player.remove_boost_with_cards_under(card_id)
		StrikeEffects.PlaceNextBuddy:
			var require_unoccupied = effect['require_unoccupied']
			var destination = effect['destination']
			var num_buddies = effect['amount']
			var valid_new_positions = [1,2,3,4,5,6,7,8,9]
			var already_removed_buddy = 'already_removed_buddy' in effect and effect['already_removed_buddy']
			if already_removed_buddy and effect.get("valid_new_positions"):
				valid_new_positions = effect['valid_new_positions']
			else:
				# Filter based on destination requirements.
				match destination:
					"attack_range":
						var attack_card = active_strike.get_player_card(performing_player)
						for i in range(valid_new_positions.size() - 1, -1, -1):
							var check_position = valid_new_positions[i]
							if not is_location_in_range(performing_player, attack_card, check_position):
								valid_new_positions.remove_at(i)
					"anywhere":
						pass
					"adjacent_self":
						for i in range(valid_new_positions.size() - 1, -1, -1):
							var check_position = valid_new_positions[i]
							if not (check_position == performing_player.arena_location - 1 or check_position == performing_player.arena_location + 1):
								valid_new_positions.remove_at(i)
					"self":
						for i in range(valid_new_positions.size() - 1, -1, -1):
							var check_position = valid_new_positions[i]
							if not performing_player.is_in_location(check_position):
								valid_new_positions.remove_at(i)
					_:
						assert(false, "Unknown destination for place_next_buddy")

				# Filter based on requiring no players in those spaces.
				if require_unoccupied:
					for i in range(valid_new_positions.size() - 1, -1, -1):
						var check_position = valid_new_positions[i]
						if performing_player.is_in_location(check_position) or opposing_player.is_in_location(check_position):
							valid_new_positions.remove_at(i)
				# Filter out any location that already has your buddy.
				for i in range(valid_new_positions.size() - 1, -1, -1):
					var check_position = valid_new_positions[i]
					if check_position in performing_player.buddy_locations:
						valid_new_positions.remove_at(i)

			if valid_new_positions.size() > 0:
				var must_select_other_buddy_first = performing_player.are_all_buddies_in_play()
				# The player can now select one of these new spaces to place their buddy,
				# or they can select and existing buddy and remove it first.
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_ChooseArenaLocationForEffect
				decision_info.player = performing_player.my_id
				decision_info.choice_card_id = card_id
				decision_info.effect_type = StrikeEffects.PlaceNextBuddy
				decision_info.source = effect['buddy_name']
				decision_info.choice = []
				decision_info.limitation = []
				decision_info.extra_info = must_select_other_buddy_first
				var and_effect = null
				if 'and' in effect:
					and_effect = effect['and']
					and_handled_elsewhere = true
				if num_buddies > 1:
					# Placing multiple buddies, so turn the and effect into a copy of this effect.
					and_effect = {
						"effect_type": StrikeEffects.PlaceNextBuddy,
						"buddy_name": effect['buddy_name'],
						"amount": num_buddies - 1,
						"destination": destination,
						"require_unoccupied": require_unoccupied,
						"and": and_effect
					}
				for i in range(Enums.MinArenaLocation, Enums.MaxArenaLocation + 1):
					if not must_select_other_buddy_first and i in valid_new_positions:
						# The player elects to place the next available buddy here.
						decision_info.limitation.append(i)
						decision_info.choice.append({
							"effect_type": StrikeEffects.PlaceBuddyIntoSpace,
							"buddy_id": performing_player.get_next_free_buddy_id(),
							"amount": i,
							"and": and_effect
						})
					elif not already_removed_buddy and i in performing_player.buddy_locations:
						# The player elects to remove this buddy first.
						decision_info.limitation.append(i)
						decision_info.choice.append({
							"effect_type": StrikeEffects.RemoveBuddy,
							"buddy_id": performing_player.get_buddy_id_at_location(i),
							"and": {
								"effect_type": StrikeEffects.PlaceNextBuddy,
								"buddy_name": effect['buddy_name'],
								"amount": -1, # Additional already in the and effect.
								"already_removed_buddy": true,
								"require_unoccupied": require_unoccupied,
								"destination": destination,
								"and": and_effect
							}
						})
				if decision_info.choice.size() == 1:
					# Only one choice, so just do it immediately.
					handle_strike_effect(card_id, decision_info.choice[0], performing_player)
				else:
					change_game_state(Enums.GameState.GameState_PlayerDecision)
					create_event(Enums.EventType.EventType_ChooseArenaLocationForEffect, performing_player.my_id, 0)
			else:
				# No valid positions to put the buddy, so skip this.
				# The and effect will occur normally if one exists.
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "has no valid locations to place %s." % effect['buddy_name'])
		StrikeEffects.MoveAnyBoost:
			var move_min = effect['amount_min']
			var move_max = effect['amount_max']
			var must_select_other_buddy_first = true
			decision_info.clear()
			decision_info.type = Enums.DecisionType.DecisionType_ChooseArenaLocationForEffect
			decision_info.player = performing_player.my_id
			decision_info.choice_card_id = card_id
			decision_info.effect_type = StrikeEffects.PlaceBoostInSpace
			decision_info.source = effect['boost_name']
			decision_info.choice = []
			decision_info.limitation = []
			decision_info.extra_info = must_select_other_buddy_first

			var location_choice_map = {}

			# First, the player has to select a boost to remove.
			# Then, they have to place it in a valid space.
			for boost in performing_player.continuous_boosts:
				if boost.definition['boost']['display_name'] != effect['boost_name']:
					continue
				var boost_id = boost.id
				var location = performing_player.get_boost_location(boost.id)
				if location == -1:
					continue

				var valid_locations = []
				for i in range(Enums.MinArenaLocation, Enums.MaxArenaLocation + 1):
					# Add this space if it is within the amount from the starting buddy location.
					if abs(location - i) >= move_min and abs(location - i) <= move_max:
						valid_locations.append(i)

				if valid_locations.size() > 0:
					var boost_str = _get_boost_and_card_name(boost)
					if location not in location_choice_map:
						location_choice_map[location] = []
					location_choice_map[location].append({
						"effect_type": StrikeEffects.PlaceBoostInSpace,
						"boost_name": boost_str,
						"card_id": boost_id,
						"boost_already_placed": true,
						"valid_locations": valid_locations
					})

			# Account for multiple boosts in the same space
			for location in range(Enums.MinArenaLocation, Enums.MaxArenaLocation + 1):
				if location not in location_choice_map:
					continue

				var location_choices = location_choice_map[location]
				decision_info.limitation.append(location)
				if len(location_choices) == 1:
					decision_info.choice.append(location_choices[0])
				else:
					var choice_effect = {
						"effect_type": StrikeEffects.Choice,
						StrikeEffects.Choice: location_choices
					}
					decision_info.choice.append(choice_effect)

			var actual_choices = len(decision_info.limitation)

			# If the only option is to pass, just let this pass.
			if actual_choices > 0:
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				create_event(Enums.EventType.EventType_ChooseArenaLocationForEffect, performing_player.my_id, 0)
			else:
				assert(false, "Unexpected called move_any_boost but can't.")
		StrikeEffects.MoveAnyBuddy:
			var move_to_opponent = 'to_opponent' in effect and effect['to_opponent']
			var move_min = effect['amount_min']
			var move_max = effect['amount_max']
			var optional = (move_min == 0)
			var must_select_other_buddy_first = true
			decision_info.clear()
			decision_info.type = Enums.DecisionType.DecisionType_ChooseArenaLocationForEffect
			decision_info.player = performing_player.my_id
			decision_info.choice_card_id = card_id
			decision_info.effect_type = StrikeEffects.PlaceNextBuddy
			decision_info.source = effect['buddy_name']
			decision_info.choice = []
			decision_info.limitation = []
			decision_info.extra_info = must_select_other_buddy_first
			if optional:
				decision_info.limitation.append(0)
				decision_info.choice.append({
					"effect_type": StrikeEffects.Pass
				})
			# First, the player has to select a buddy to remove.
			# Then, they have to place it in a valid space.
			for location in performing_player.buddy_locations:
				if location == -1:
					continue
				var buddy_id = performing_player.get_buddy_id_at_location(location)
				var valid_new_positions = []
				for i in range(Enums.MinArenaLocation, Enums.MaxArenaLocation + 1):
					var buddy_at_location = performing_player.get_buddy_id_at_location(i)
					if buddy_at_location != "" and buddy_at_location != buddy_id:
						# Skip if there is already a buddy here, but allow self.
						continue
					if move_to_opponent and opposing_player.is_in_location(i):
						valid_new_positions.append(i)
					else:
						# Add this space if it is within the amount from the starting buddy location.
						if abs(location - i) >= move_min and abs(location - i) <= move_max:
							valid_new_positions.append(i)

				if valid_new_positions.size() > 0:
					decision_info.limitation.append(location)
					decision_info.choice.append({
						"effect_type": StrikeEffects.RemoveBuddy,
						"buddy_id": buddy_id,
						"and": {
							"effect_type": StrikeEffects.PlaceNextBuddy,
							"buddy_name": effect['buddy_name'],
							"amount": -1,
							"already_removed_buddy": true,
							"require_unoccupied": false,
							"destination": "",
							"valid_new_positions": valid_new_positions
						}
					})
			var actual_choices = len(decision_info.limitation)
			if optional:
				actual_choices -= 1

			# If the only option is to pass, just let this pass.
			if actual_choices > 0:
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				create_event(Enums.EventType.EventType_ChooseArenaLocationForEffect, performing_player.my_id, 0)
			else:
				assert(false, "Unexpected called move_any_buddy but can't.")
		StrikeEffects.PassivePowerupPerCardInHand:
			var amount_per_hand = effect['amount']
			performing_player.strike_stat_boosts.passive_powerup_per_card_in_hand = amount_per_hand
			var hand_size = performing_player.hand.size()
			var total_powerup = amount_per_hand * hand_size
			if total_powerup != 0:
				create_event(Enums.EventType.EventType_Strike_PowerUp, performing_player.my_id, total_powerup)
		StrikeEffects.PassiveSpeedupPerCardInHand:
			var amount_per_hand = effect['amount']
			performing_player.strike_stat_boosts.passive_speedup_per_card_in_hand = amount_per_hand
			var hand_size = performing_player.hand.size()
			var total_speedup = amount_per_hand * hand_size
			if total_speedup != 0:
				create_event(Enums.EventType.EventType_Strike_SpeedUp, performing_player.my_id, total_speedup)
		StrikeEffects.PlayAttackFromHand:
			# Zsolt awaken: mark max damage 1 and count
			if effect.get("is_zsolt_awaken") and active_strike:
				active_strike.extra_attack_data.zsolt_max_damage_1 = true
				performing_player.zsolt_extra_attack_count += 1
			# Implement the choice via discard effect.
			var discard_effect = {
				"effect_type": StrikeEffects.SelfDiscardChoose,
				"optional": true,
				"amount": 1,
				"destination": "play_attack",
			}
			# Non-Zsolt: only show cards the player can afford to pay for
			if not effect.get("is_zsolt_awaken"):
				discard_effect["limitation"] = "can_pay_cost"
			handle_strike_effect(card_id, discard_effect, performing_player)
		StrikeEffects.PowerModifyPerBuddyBetween:
			performing_player.strike_stat_boosts.power_modify_per_buddy_between += effect['amount']
		StrikeEffects.Powerup:
			var amount = performing_player.resolve_effect_amount(effect)
			var multiplier = 1
			if 'multiplier' in effect:
				multiplier = effect['multiplier']
			amount = amount * multiplier
			performing_player.add_power_bonus(amount)
			create_event(Enums.EventType.EventType_Strike_PowerUp, performing_player.my_id, amount)
		StrikeEffects.PowerupBothPlayers:
			var amount = effect['amount']
			performing_player.add_power_bonus(amount)
			opposing_player.add_power_bonus(amount)
			create_event(Enums.EventType.EventType_Strike_PowerUp, performing_player.my_id, amount)
			create_event(Enums.EventType.EventType_Strike_PowerUp, opposing_player.my_id, amount)
		StrikeEffects.PowerupPerArmorUsed:
			var armor_consumed = performing_player.strike_stat_boosts.consumed_armor
			var power_change = armor_consumed * effect['amount']
			performing_player.add_power_bonus(power_change)
			create_event(Enums.EventType.EventType_Strike_PowerUp, performing_player.my_id, power_change)
		StrikeEffects.PowerupPerBoostInPlay:
			var boosts_in_play = performing_player.get_boosts().size()
			if boosts_in_play > 0:
				var amount = effect['amount'] * boosts_in_play
				performing_player.add_power_bonus(amount)
				create_event(Enums.EventType.EventType_Strike_PowerUp, performing_player.my_id, effect['amount'] * boosts_in_play)
		StrikeEffects.PowerupPerCardInHand:
			var amount_per_hand = effect['amount']
			var hand_size = performing_player.hand.size()
			var total_powerup = amount_per_hand * hand_size
			if 'amount_max' in effect:
				total_powerup = min(total_powerup, effect['amount_max'])
			if total_powerup > 0:
				performing_player.add_power_bonus(total_powerup)
				create_event(Enums.EventType.EventType_Strike_PowerUp, performing_player.my_id, total_powerup)
		StrikeEffects.PowerupPerCardInOpponentHand:
			var amount_per_hand = effect['amount']
			var hand_size = opposing_player.hand.size()
			if 'per_card' in effect:
				hand_size = floor(hand_size / effect['per_card'])
			var total_powerup = amount_per_hand * hand_size
			if total_powerup != 0:
				performing_player.add_power_bonus(total_powerup)
				create_event(Enums.EventType.EventType_Strike_PowerUp, performing_player.my_id, total_powerup)
		StrikeEffects.PowerupPerForceSpentThisTurn:
			var amount = performing_player.total_force_spent_this_turn * effect['amount']
			performing_player.add_power_bonus(amount)
			create_event(Enums.EventType.EventType_Strike_PowerUp, performing_player.my_id, amount)
		StrikeEffects.PowerupPerGauge:
			var amount_per_gauge = effect['amount']
			var count_player = performing_player
			if effect.get("count_opponent"):
				count_player = opposing_player
			var gauge_size = count_player.gauge.size()
			var total_powerup = amount_per_gauge * gauge_size
			var amount_max = effect.get("amount_max", 999)
			total_powerup = min(total_powerup, amount_max)
			if total_powerup > 0:
				performing_player.add_power_bonus(total_powerup)
				create_event(Enums.EventType.EventType_Strike_PowerUp, performing_player.my_id, total_powerup)
		StrikeEffects.PowerupPerTransform:
			var amount_per_transform = effect['amount']
			var count_player = performing_player
			if effect.get("count_opponent"):
				count_player = opposing_player
			var transform_size = count_player.transforms.size()
			var total_powerup = amount_per_transform * transform_size
			var amount_max = effect.get("amount_max", 999)
			total_powerup = min(total_powerup, amount_max)
			if total_powerup > 0:
				performing_player.add_power_bonus(total_powerup)
				create_event(Enums.EventType.EventType_Strike_PowerUp, performing_player.my_id, total_powerup)
		StrikeEffects.PowerupPerGuard:
			var guard = get_total_guard(performing_player)
			if guard > 0:
				var bonus_power = effect['amount'] * guard
				if 'maximum' in effect:
					bonus_power = min(bonus_power, effect['maximum'])
				performing_player.add_power_bonus(bonus_power)
				create_event(Enums.EventType.EventType_Strike_PowerUp, performing_player.my_id, bonus_power)
		StrikeEffects.PowerupPerArmor:
			var armor = get_total_armor(performing_player)
			if armor > 0:
				var bonus_power = effect['amount'] * armor
				if 'maximum' in effect:
					bonus_power = min(bonus_power, effect['maximum'])
				performing_player.add_power_bonus(bonus_power)
				create_event(Enums.EventType.EventType_Strike_PowerUp, performing_player.my_id, bonus_power)
		StrikeEffects.PowerupPerSpeed:
			var speed = get_total_speed(performing_player)
			if speed > 0:
				var bonus_power = effect['amount'] * speed
				if 'maximum' in effect:
					bonus_power = min(bonus_power, effect['maximum'])
				performing_player.add_power_bonus(bonus_power)
				create_event(Enums.EventType.EventType_Strike_PowerUp, performing_player.my_id, bonus_power)
		StrikeEffects.PowerupPerPower:
			var power = get_total_power(performing_player)
			if power > 0:
				var bonus_power = effect['amount'] * power
				if 'maximum' in effect:
					bonus_power = min(bonus_power, effect['maximum'])
				performing_player.add_power_bonus(bonus_power)
				create_event(Enums.EventType.EventType_Strike_PowerUp, performing_player.my_id, bonus_power)
		StrikeEffects.PowerupPerSealedAmount:
			performing_player.strike_stat_boosts.powerup_per_sealed_amount_divisor = effect['divisor']
			performing_player.strike_stat_boosts.powerup_per_sealed_amount_max = effect['max']
			create_event(Enums.EventType.EventType_Strike_PowerUp, performing_player.my_id, 5, StrikeEffects.PowerupPerSealedAmount)
		StrikeEffects.PowerupPerSpentGaugeMatchingRangeToOpponent:
			var amount_per_gauge = effect['amount']
			var matching_count = 0
			var player_location = performing_player.arena_location
			var opponent_location = opposing_player.arena_location
			var opponent_width = opposing_player.extra_width
			for payment_card_id in performing_player.strike_stat_boosts.strike_payment_card_ids:
				var payment_card = card_db.get_card(payment_card_id)
				var printed_min = get_card_stat(performing_player, payment_card, 'range_min')
				var printed_max = get_card_stat(performing_player, payment_card, 'range_max')

				for opponent_space_offset in range(-opponent_width, opponent_width+1):
					var opponent_space = opponent_location + opponent_space_offset
					var distance : int = abs(player_location - opponent_space)
					if printed_min <= distance and distance <= printed_max:
						matching_count += 1
						break

			var total_powerup = amount_per_gauge * matching_count
			if total_powerup > 0:
				performing_player.add_power_bonus(total_powerup)
				create_event(Enums.EventType.EventType_Strike_PowerUp, performing_player.my_id, total_powerup)
		StrikeEffects.PowerupPerSealedNormal:
			var sealed_normals = performing_player.get_sealed_count_of_type("normal")
			if sealed_normals > 0:
				var bonus_power = effect['amount'] * sealed_normals
				if 'maximum' in effect:
					bonus_power = min(bonus_power, effect['maximum'])
				performing_player.add_power_bonus(bonus_power)
				create_event(Enums.EventType.EventType_Strike_PowerUp, performing_player.my_id, bonus_power)
		StrikeEffects.PowerupDamageTaken:
			var power_per_damage = effect['amount']
			var damage_taken = active_strike.get_damage_taken(performing_player)
			var total_powerup = power_per_damage * damage_taken
			# Checking for negative damage taken so that powerup is in expected "direction"
			if total_powerup != 0 and damage_taken > 0:
				performing_player.add_power_bonus(total_powerup)
				create_event(Enums.EventType.EventType_Strike_PowerUp, performing_player.my_id, total_powerup)
		StrikeEffects.PowerupDiscardedCardPrintedPower:
			var discarded_card_id = effect["discarded_card_ids"][0]
			var discarded_card = card_db.get_card(discarded_card_id)
			var printed_power = max(get_card_stat(performing_player, discarded_card, 'power'), 0)
			if printed_power > 0:
				performing_player.add_power_bonus(printed_power)
				create_event(Enums.EventType.EventType_Strike_PowerUp, performing_player.my_id, printed_power)
			var card_name = card_db.get_card_name(discarded_card_id)
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "gains the printed power of %s, %s!" % [_log_card_name(card_name), printed_power])
		StrikeEffects.PowerupOpponent:
			opposing_player.add_power_bonus(effect['amount'])
			create_event(Enums.EventType.EventType_Strike_PowerUp, opposing_player.my_id, effect['amount'])
		StrikeEffects.PowerArmorUpIfSealedOrTransformedCopyOfAttack:
			performing_player.strike_stat_boosts.power_armor_up_if_sealed_or_transformed_copy_of_attack = true
			var attack_card = active_strike.get_player_card(performing_player)
			if performing_player.has_card_name_in_zone(attack_card, "sealed") or performing_player.has_card_name_in_zone(attack_card, "transform"):
				create_event(Enums.EventType.EventType_Strike_PowerUp, performing_player.my_id, 1)
				create_event(Enums.EventType.EventType_Strike_ArmorUp, performing_player.my_id, 1)
		StrikeEffects.Pull:
			var previous_location = opposing_player.arena_location
			var amount = effect['amount']
			amount += performing_player.strike_stat_boosts.increase_move_opponent_effects_by

			performing_player.pull(amount)

			var new_location = opposing_player.arena_location
			var pull_amount = opposing_player.movement_distance_between(other_start, new_location)
			local_conditions.fully_pulled = pull_amount == effect['amount']
			if (other_start < performing_start and new_location > performing_start) or (other_start > performing_start and new_location < performing_start):
				local_conditions.pulled_past = true

			_append_log_full(Enums.LogType.LogType_CharacterMovement, opposing_player, "is pulled %s, moving from space %s to %s." % [str(amount), str(previous_location), str(new_location)])
		StrikeEffects.PullAnyNumberOfSpacesAndGainPower:
			decision_info.clear()
			decision_info.type = Enums.DecisionType.DecisionType_ChooseArenaLocationForEffect
			decision_info.player = performing_player.my_id
			decision_info.choice_card_id = card_id
			decision_info.effect_type = StrikeEffects.PullToSpaceAndGainPower
			decision_info.choice = []
			decision_info.extra_info = ""
			decision_info.limitation = []

			decision_info.limitation.append(0)
			decision_info.choice.append({ "effect_type": StrikeEffects.Pass })

			var player_location = performing_player.arena_location
			var opponent_location = opposing_player.arena_location
			var nowhere_to_pull = true
			for i in range(Enums.MinArenaLocation, Enums.MaxArenaLocation+1):
				if opposing_player.is_overlapping_opponent(i):
					continue
				if opponent_location == i:
					continue
				if player_location < opponent_location and i > opponent_location:
					continue
				if player_location > opponent_location and i < opponent_location:
					continue
				decision_info.limitation.append(i)
				decision_info.choice.append({
					"effect_type": StrikeEffects.PullToSpaceAndGainPower,
					"amount": i
				})
				nowhere_to_pull = false

			if not nowhere_to_pull:
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				create_event(Enums.EventType.EventType_ChooseArenaLocationForEffect, performing_player.my_id, 0)
		StrikeEffects.PullToRange:
			var target_range = effect['amount']
			var target_closest_location
			var previous_location = opposing_player.arena_location
			var previous_closest_location = opposing_player.get_closest_occupied_space_to(performing_player.arena_location)
			var origin = performing_player.get_closest_occupied_space_to(previous_location)
			var starting_range = abs(previous_closest_location - origin)
			if performing_player.is_left_of_location(previous_closest_location):
				if starting_range >= target_range:
					# Past target range; opponent should end on the right
					target_closest_location = min(origin + target_range, Enums.MaxArenaLocation)
				else:
					# Closer than target range; opponent should end on left
					target_closest_location = max(origin - target_range, Enums.MinArenaLocation)
			else:
				# If player is to the right
				if starting_range >= target_range:
					# Past target range; opponent should end on the left
					target_closest_location = max(origin - target_range, Enums.MinArenaLocation)
				else:
					# Closer than target range; opponent should end on right
					target_closest_location = min(origin + target_range, Enums.MaxArenaLocation)

			var pull_needed = opposing_player.movement_distance_between(previous_closest_location, target_closest_location, true)
			performing_player.pull(pull_needed)
			var new_location = opposing_player.arena_location
			_append_log_full(Enums.LogType.LogType_CharacterMovement, opposing_player, "is pulled to range %s, moving from space %s to %s." % [str(target_range), str(previous_location), str(new_location)])
		StrikeEffects.PullToSpaceAndGainPower:
			var space = effect['amount']
			var previous_location = opposing_player.arena_location
			var distance = opposing_player.movement_distance_between(space, previous_location)
			if space == previous_location:
				# This effect should only be called with an actual attempt to pull.
				assert(false)
			elif space < previous_location and performing_player.arena_location < previous_location \
			or space > previous_location and performing_player.arena_location > previous_location:
				performing_player.pull(distance)
				var new_location = opposing_player.arena_location
				var pull_amount = opposing_player.movement_distance_between(previous_location, new_location)
				local_conditions.fully_pulled = pull_amount == effect['amount']
				if (other_start < performing_start and new_location > performing_start) or (other_start > performing_start and new_location < performing_start):
					local_conditions.pulled_past = true
				performing_player.add_power_bonus(pull_amount)
				create_event(Enums.EventType.EventType_Strike_PowerUp, performing_player.my_id, pull_amount)
				_append_log_full(Enums.LogType.LogType_CharacterMovement, opposing_player, "is pulled %s, moving from space %s to %s." % [str(distance), str(previous_location), str(new_location)])
			else:
				# This effect should not be called with a push.
				assert(false)
		StrikeEffects.PullNotPast:
			var previous_location = opposing_player.arena_location
			performing_player.pull_not_past(effect['amount'])
			var new_location = opposing_player.arena_location
			_append_log_full(Enums.LogType.LogType_CharacterMovement, opposing_player, "is pulled %s without going past %s, moving from space %s to %s." % [str(effect['amount']), performing_player.name, str(previous_location), str(new_location)])
		StrikeEffects.PullFromSource:
			var attack_source_location = get_attack_origin(performing_player, opposing_player.arena_location)
			var skip_on_source = effect.get("skip_if_on_source", false)
			if opposing_player.is_in_location(attack_source_location):
				if not skip_on_source:
					# Make choice to push or pull.
					var choice_effect = {
						"effect_type": StrikeEffects.Choice,
						StrikeEffects.Choice: [
							{ "effect_type": StrikeEffects.Push, "amount": effect['amount'] },
							{ "effect_type": StrikeEffects.Pull, "amount": effect['amount'] }
						]
					}
					for choice in choice_effect[StrikeEffects.Choice]:
						if 'and' in choice:
							choice['and'] = effect['and']
					handle_strike_effect(card_id, choice_effect, performing_player)
				# else: do nothing
			else:
				var previous_location = opposing_player.arena_location
				# Convert this to a regular push or pull.
				if attack_source_location < previous_location:
					# Source to the left of opponent. Move to the left.
					if performing_player.arena_location < previous_location:
						# Player to the left of opponent. Pull opponent left.
						performing_player.pull(effect['amount'])
					else:
						# Player to the right of opponent. Push opponent left.
						performing_player.push(effect['amount'])
					pass
				else:
					# Source to the right of opponent. Move to the right.
					if performing_player.arena_location < previous_location:
						# Player to the left of opponent. Push opponent right.
						performing_player.push(effect['amount'])
					else:
						# Player to the right of opponent. Pull opponent right.
						performing_player.pull(effect['amount'])
				var new_location = opposing_player.arena_location
				_append_log_full(Enums.LogType.LogType_CharacterMovement, opposing_player, "is pulled %s from the attack source at %s, moving from space %s to %s." % [str(effect['amount']), str(attack_source_location), str(previous_location), str(new_location)])
		StrikeEffects.PullToBuddy:
			var amount = effect['amount']
			var buddy_id = ""
			if 'buddy_id' in effect:
				buddy_id = effect['buddy_id']
			var buddy_location = performing_player.get_buddy_location(buddy_id)
			var previous_location = opposing_player.arena_location
			if buddy_location == previous_location:
				# Choice since opponent is on buddy.
				var choice_effect = {
					"effect_type": StrikeEffects.Choice,
					StrikeEffects.Choice: [
						{ "effect_type": StrikeEffects.Push, "amount": amount },
						{ "effect_type": StrikeEffects.Pull, "amount": amount }
					]
				}
				for choice in choice_effect[StrikeEffects.Choice]:
					if 'and' in choice:
						choice['and'] = effect['and']
				handle_strike_effect(card_id, choice_effect, performing_player)
			else:
				# Convert this to a regular push or pull.
				if buddy_location < previous_location:
					# Buddy to the left of opponent. Move to the left.
					if performing_player.arena_location < previous_location:
						# Player to the left of opponent. Pull to move left,
						# otherwise push.
						performing_player.pull(amount)
					else:
						performing_player.push(amount)
				else:
					# Buddy to the right of opponent. Move to the right.
					if performing_player.arena_location < previous_location:
						# Player to the left of opponent. Push to move opponent right,
						# otherwise, pull.
						performing_player.push(amount)
					else:
						performing_player.pull(amount)
				var new_location = opposing_player.arena_location
				var buddy_name = performing_player.get_buddy_name(buddy_id)
				_append_log_full(Enums.LogType.LogType_CharacterMovement, opposing_player, "is pulled %s towards %s, moving from space %s to %s." % [str(effect['amount']), buddy_name, str(previous_location), str(new_location)])
		StrikeEffects.Push:
			var set_x_to_buddy_spaces_entered = 'save_buddy_spaces_entered_as_strike_x' in effect and effect['save_buddy_spaces_entered_as_strike_x']
			var previous_location = opposing_player.arena_location
			var amount = effect['amount']
			if str(amount) == "OPPONENT_SPEED":
				amount = get_total_speed(opposing_player)
			amount += performing_player.strike_stat_boosts.increase_move_opponent_effects_by

			performing_player.push(amount, set_x_to_buddy_spaces_entered)
			var new_location = opposing_player.arena_location
			var push_amount = abs(other_start - new_location)
			local_conditions.push_amount = push_amount
			local_conditions.fully_pushed = push_amount == amount
			if 'save_unpushed_spaces_as_strike_x' in effect and effect['save_unpushed_spaces_as_strike_x']:
				var unpushed_spaces = amount - push_amount
				_append_log_full(Enums.LogType.LogType_Strike, performing_player, "'s X for this strike is set to the number of spaces not pushed, %s." % unpushed_spaces)
				performing_player.set_strike_x(unpushed_spaces)
			_append_log_full(Enums.LogType.LogType_CharacterMovement, opposing_player, "is pushed %s, moving from space %s to %s." % [str(amount), str(previous_location), str(new_location)])
		StrikeEffects.PushSelf:
			var previous_location = performing_player.arena_location
			var amount = effect['amount']
			amount += opposing_player.strike_stat_boosts.increase_move_opponent_effects_by

			opposing_player.push(amount)
			var new_location = performing_player.arena_location
			var push_amount = performing_player.movement_distance_between(performing_start, new_location)
			local_conditions.push_amount = push_amount
			local_conditions.fully_pushed = push_amount == amount
			_append_log_full(Enums.LogType.LogType_CharacterMovement, performing_player, "is pushed %s, moving from space %s to %s." % [str(amount), str(previous_location), str(new_location)])
		StrikeEffects.PushFromSource:
			var attack_source_location = get_attack_origin(performing_player, opposing_player.arena_location)
			if opposing_player.is_in_location(attack_source_location):
				# Make choice to push or pull.
				var choice_effect = {
					"effect_type": StrikeEffects.Choice,
					StrikeEffects.Choice: [
						{ "effect_type": StrikeEffects.Push, "amount": effect['amount'] },
						{ "effect_type": StrikeEffects.Pull, "amount": effect['amount'] }
					]
				}
				for choice in choice_effect[StrikeEffects.Choice]:
					if 'and' in choice:
						choice['and'] = effect['and']
				handle_strike_effect(card_id, choice_effect, performing_player)
			else:
				var previous_location = opposing_player.arena_location
				# Convert this to a regular push or pull.
				if attack_source_location < previous_location:
					# Source to the left of opponent. Move to the right.
					if performing_player.arena_location < previous_location:
						# Player to the left of opponent. Push to move opponent right.
						performing_player.push(effect['amount'])
					else:
						# Player to the right of opponent. Pull to move opponent right.
						performing_player.pull(effect['amount'])
					pass
				else:
					# Source to the right of opponent. Move to the left.
					if performing_player.arena_location < previous_location:
						# Player to the left of opponent. Pull to move opponent left.
						performing_player.pull(effect['amount'])
					else:
						# Player to the right of opponent. Push to move opponent left.
						performing_player.push(effect['amount'])
				var new_location = opposing_player.arena_location
				var push_amount = opposing_player.movement_distance_between(other_start, new_location)
				local_conditions.push_amount = push_amount
				local_conditions.fully_pushed = push_amount == effect['amount']
				_append_log_full(Enums.LogType.LogType_CharacterMovement, opposing_player, "is pushed %s from the attack source at %s, moving from space %s to %s." % [str(effect['amount']), str(attack_source_location), str(previous_location), str(new_location)])
		StrikeEffects.PushOrPullToAnySpace:
			decision_info.clear()
			decision_info.type = Enums.DecisionType.DecisionType_ChooseArenaLocationForEffect
			decision_info.player = performing_player.my_id
			decision_info.choice_card_id = card_id
			decision_info.effect_type = StrikeEffects.PushOrPullToSpace
			decision_info.choice = []
			decision_info.extra_info = ""
			decision_info.limitation = []

			decision_info.limitation.append(0)
			decision_info.choice.append({ "effect_type": StrikeEffects.Pass })

			var opponent_location = opposing_player.arena_location
			for i in range(Enums.MinArenaLocation, Enums.MaxArenaLocation+1):
				if opposing_player.is_overlapping_opponent(i):
					continue
				if opponent_location == i:
					continue
				decision_info.limitation.append(i)
				decision_info.choice.append({
					"effect_type": StrikeEffects.PushOrPullToSpace,
					"amount": i
				})

			change_game_state(Enums.GameState.GameState_PlayerDecision)
			create_event(Enums.EventType.EventType_ChooseArenaLocationForEffect, performing_player.my_id, 0)
		StrikeEffects.PushOrPullToSpace:
			var space = effect['amount']
			var previous_location = opposing_player.arena_location
			var distance = opposing_player.movement_distance_between(space, previous_location)
			# Convert this to a regular push or pull.
			if space == previous_location:
				# This effect should only be called with an actual attempt to push or pull.
				assert(false)
			elif space < previous_location and performing_player.arena_location < previous_location \
			or space > previous_location and performing_player.arena_location > previous_location:
				performing_player.pull(distance)
				var new_location = opposing_player.arena_location
				var pull_amount = opposing_player.movement_distance_between(other_start, new_location)
				local_conditions.fully_pulled = pull_amount == effect['amount']
				if (other_start < performing_start and new_location > performing_start) or (other_start > performing_start and new_location < performing_start):
					local_conditions.pulled_past = true
				_append_log_full(Enums.LogType.LogType_CharacterMovement, opposing_player, "is pulled %s, moving from space %s to %s." % [str(distance), str(previous_location), str(new_location)])
			else:
				performing_player.push(distance)
				var new_location = opposing_player.arena_location
				var push_amount = opposing_player.movement_distance_between(previous_location, new_location)
				local_conditions.push_amount = push_amount
				local_conditions.fully_pushed = push_amount == effect['amount']
				_append_log_full(Enums.LogType.LogType_CharacterMovement, opposing_player, "is pushed %s, moving from space %s to %s." % [str(distance), str(previous_location), str(new_location)])
		StrikeEffects.PushToAttackMaxRange:
			var attack_max_range = get_total_max_range(performing_player)
			var furthest_location
			var previous_location = opposing_player.arena_location
			var origin = performing_player.get_closest_occupied_space_to(previous_location)
			if performing_player.arena_location < opposing_player.arena_location:
				furthest_location = max(origin + attack_max_range, Enums.MinArenaLocation)
			else:
				furthest_location = min(origin - attack_max_range, Enums.MaxArenaLocation)
			var push_needed = abs(furthest_location - opposing_player.get_closest_occupied_space_to(performing_player.arena_location))
			performing_player.push(push_needed)
			var new_location = opposing_player.arena_location
			_append_log_full(Enums.LogType.LogType_CharacterMovement, opposing_player, "is pushed to the attack's max range %s, moving from space %s to %s." % [str(attack_max_range), str(previous_location), str(new_location)])
		StrikeEffects.PushToRange:
			var target_range = effect['amount']
			var furthest_location
			var previous_location = opposing_player.arena_location
			var origin = performing_player.get_closest_occupied_space_to(previous_location)
			if performing_player.arena_location < opposing_player.arena_location:
				furthest_location = max(origin + target_range, Enums.MinArenaLocation)
			else:
				furthest_location = min(origin - target_range, Enums.MaxArenaLocation)
			var push_needed = abs(furthest_location - opposing_player.get_closest_occupied_space_to(performing_player.arena_location))
			performing_player.push(push_needed)
			var new_location = opposing_player.arena_location
			_append_log_full(Enums.LogType.LogType_CharacterMovement, opposing_player, "is pushed to range %s, moving from space %s to %s." % [str(target_range), str(previous_location), str(new_location)])
		StrikeEffects.PushDamageDealt:
			var damage_dealt = active_strike.get_damage_taken(opposing_player)
			if damage_dealt > 0:
				# Cleaner to make a standard push effect to handle other things that influence pushes
				# May need to forward more effect parameters in the future if needed
				var push_effect = {
					"effect_type": StrikeEffects.Push,
					"amount": damage_dealt
				}
				handle_strike_effect(card_id, push_effect, performing_player)
		StrikeEffects.RangeIncludesBoostSpace:
			performing_player.strike_stat_boosts.range_includes_boost_spaces.append(effect['card_id'])
		StrikeEffects.RangeIncludesIfMovedPast:
			performing_player.strike_stat_boosts.range_includes_if_moved_past = true
		StrikeEffects.RangeIncludesLightningrods:
			performing_player.strike_stat_boosts.range_includes_lightningrods = true
		StrikeEffects.Rangeup:
			var target_player = performing_player
			if effect.get("opponent"):
				target_player = opposing_player
			var special_only = effect.get("special_only", false)
			var min_amount = effect['amount']
			if str(min_amount) == "strike_x":
				min_amount = target_player.strike_stat_boosts.strike_x
			var max_amount = effect['amount2']
			if str(max_amount) == "strike_x":
				max_amount = target_player.strike_stat_boosts.strike_x

			target_player.add_range_bonus(min_amount, max_amount, special_only)
			create_event(Enums.EventType.EventType_Strike_RangeUp, target_player.my_id, min_amount, "", max_amount)
		StrikeEffects.RangeupBothPlayers:
			performing_player.add_range_bonus(effect['amount'], effect['amount2'], false)
			create_event(Enums.EventType.EventType_Strike_RangeUp, performing_player.my_id, effect['amount'], "", effect['amount2'])
			opposing_player.add_range_bonus(effect['amount'], effect['amount2'], false)
			create_event(Enums.EventType.EventType_Strike_RangeUp, opposing_player.my_id, effect['amount'], "", effect['amount2'])
		StrikeEffects.RangeupIfExModifier:
			performing_player.strike_stat_boosts.rangeup_min_if_ex_modifier = effect['amount']
			performing_player.strike_stat_boosts.rangeup_max_if_ex_modifier = effect['amount2']
			if active_strike.will_be_ex(performing_player):
				create_event(Enums.EventType.EventType_Strike_RangeUp, performing_player.my_id, effect['amount'], "", effect['amount2'])
		StrikeEffects.RangeupPerBoostInPlay:
			var boosts_in_play = performing_player.get_boosts().size()
			if 'all_boosts' in effect and effect['all_boosts']:
				boosts_in_play += opposing_player.get_boosts().size()
			if boosts_in_play > 0:
				var min_bonus = effect['amount'] * boosts_in_play
				var max_bonus = effect['amount2'] * boosts_in_play
				performing_player.add_range_bonus(min_bonus, max_bonus, false)
				create_event(Enums.EventType.EventType_Strike_RangeUp, performing_player.my_id, min_bonus, "", max_bonus)
		StrikeEffects.RangeupPerBoostModifier:
			performing_player.strike_stat_boosts.rangeup_min_per_boost_modifier = effect['amount']
			performing_player.strike_stat_boosts.rangeup_max_per_boost_modifier = effect['amount2']
			performing_player.strike_stat_boosts.rangeup_per_boost_modifier_all_boosts = false
			var boosts_in_play = performing_player.get_boosts().size()
			if 'all_boosts' in effect and effect['all_boosts']:
				performing_player.strike_stat_boosts.rangeup_per_boost_modifier_all_boosts = true
				boosts_in_play += opposing_player.get_boosts().size()
			if boosts_in_play > 0:
				create_event(Enums.EventType.EventType_Strike_RangeUp, performing_player.my_id, effect['amount'] * boosts_in_play, "", effect['amount2'] * boosts_in_play)
		StrikeEffects.RangeupPerCardInHand:
			var hand_size = performing_player.hand.size()
			if hand_size > 0:
				var min_bonus = effect['amount'] * hand_size
				var max_bonus = effect['amount2'] * hand_size
				performing_player.add_range_bonus(min_bonus, max_bonus, false)
				create_event(Enums.EventType.EventType_Strike_RangeUp, performing_player.my_id, min_bonus, "", max_bonus)
		StrikeEffects.RangeupPerForceSpentThisTurn:
			var min_bonus = performing_player.total_force_spent_this_turn * effect['amount']
			var max_bonus = performing_player.total_force_spent_this_turn * effect['amount2']
			performing_player.add_range_bonus(min_bonus, max_bonus, false)
			create_event(Enums.EventType.EventType_Strike_RangeUp, performing_player.my_id, min_bonus, "", max_bonus)
		StrikeEffects.RangeupPerSealedNormal:
			var sealed_normals = performing_player.get_sealed_count_of_type("normal")
			if sealed_normals > 0:
				var min_bonus = effect['amount'] * sealed_normals
				var max_bonus = effect['amount2'] * sealed_normals
				performing_player.add_range_bonus(min_bonus, max_bonus, false)
				create_event(Enums.EventType.EventType_Strike_RangeUp, performing_player.my_id, min_bonus, "", max_bonus)
		StrikeEffects.RangeupDiscardedCardPrintedRange:
			var discarded_card_id = effect["discarded_card_ids"][0]
			var discarded_card = card_db.get_card(discarded_card_id)
			var printed_range_min = max(get_card_stat(performing_player, discarded_card, 'range_min'), 0)
			var printed_range_max = max(get_card_stat(performing_player, discarded_card, 'range_max'), 0)
			performing_player.add_range_bonus(printed_range_min, printed_range_max)
			create_event(Enums.EventType.EventType_Strike_RangeUp, performing_player.my_id, printed_range_min, "", printed_range_max)
			var card_name = card_db.get_card_name(discarded_card_id)
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "gains the printed range of %s, %s~%s!" % [_log_card_name(card_name), printed_range_min, printed_range_max])
		StrikeEffects.ReadingNormal:
			# Cannot do Reading during a strike.
			if not active_strike:
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_ReadingNormal
				decision_info.effect_type = StrikeEffects.ReadingNormalInternal
				decision_info.choice_card_id = card_id
				decision_info.player = performing_player.my_id
				create_event(Enums.EventType.EventType_ReadingNormal, performing_player.my_id, 0)
		StrikeEffects.ReadingNormalInternal:
			var named_card = card_db.get_card(effect['card_id'])
			# named_card is the individual card but
			# this should discard "by name", so instead of using that
			# match card.definition['id']'s instead.
			opposing_player.next_strike_with_or_reveal(named_card.definition['id'])
		StrikeEffects.RemoveBuddy:
			if 'increase_strike_x' in effect:
				performing_player.strike_stat_boosts.strike_x += effect['increase_strike_x']
			var buddy_id = ""
			if 'buddy_id' in effect:
				buddy_id = effect['buddy_id']
			var buddy_was_in_play = performing_player.is_buddy_in_play(buddy_id)
			var buddy_name = performing_player.get_buddy_name(buddy_id)
			var silent = 'silent' in effect and effect['silent']
			if not silent:
				_append_log_full(Enums.LogType.LogType_CharacterMovement, performing_player, "removes %s from the arena." % buddy_name)
			performing_player.remove_buddy(buddy_id, silent)
			if buddy_was_in_play and active_strike:
				# Handle character effects like Litchi where removing buddy mid-strike
				# Can have an effect on the stats.
				var char_effects = performing_player.get_character_effects_at_timing("during_strike")
				for char_effect in char_effects:
					if char_effect['condition'] == "not_buddy_in_play":
						do_effect_if_condition_met(performing_player, -1, char_effect, null)
					elif char_effect['condition'] == "buddy_in_play":
						# Not implemented - if someone has an effect that needs to go away, do that here.
						assert(false)
		StrikeEffects.DoNotRemoveBuddy:
			performing_player.do_not_cleanup_buddy_this_turn = true
		StrikeEffects.CalculateRangeFromBuddy:
			performing_player.strike_stat_boosts.calculate_range_from_buddy = true
			performing_player.strike_stat_boosts.calculate_range_from_buddy_id = ""
			if 'buddy_id' in effect:
				performing_player.strike_stat_boosts.calculate_range_from_buddy_id = effect['buddy_id']
		StrikeEffects.CalculateRangeFromBuddyCurrentLocation:
			var buddy_id = ""
			if 'buddy_id' in effect:
				buddy_id = effect['buddy_id']
			performing_player.strike_stat_boosts.calculate_range_from_space = performing_player.get_buddy_location(buddy_id)
		StrikeEffects.CalculateRangeFromCenter:
			performing_player.strike_stat_boosts.calculate_range_from_space = Enums.CenterArenaLocation
		StrikeEffects.CalculateRangeFromSetFromBoostSpace:
			if performing_player == active_strike.initiator:
				performing_player.strike_stat_boosts.calculate_range_from_space = active_strike.initiator_set_from_boost_space
			else:
				performing_player.strike_stat_boosts.calculate_range_from_space = active_strike.defender_set_from_boost_space
		StrikeEffects.ReduceDiscardAmount:
			var amount = effect['amount']
			performing_player.strike_stat_boosts.reduce_discard_effects_by += amount
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "'s discard amounts are reduced by %s!" % amount)
		StrikeEffects.ReshuffleDiscardIntoDeck:
			performing_player.reshuffle_discard(false, true)
		StrikeEffects.Retreat:
			decision_info.clear()
			decision_info.source = StrikeEffects.Retreat
			decision_info.amount = effect['amount']
			decision_info.limitation = { 'and': null }
			if 'and' in effect:
				decision_info.limitation['and'] = effect['and']
				# and effect is handled by internal version
				and_handled_elsewhere = true

			var effects = performing_player.get_character_effects_at_timing("on_retreat")
			for sub_effect in effects:
				do_effect_if_condition_met(performing_player, -1, sub_effect, null)
			if game_state != Enums.GameState.GameState_PlayerDecision:
				var retreat_effect = effect.duplicate()
				retreat_effect['effect_type'] = StrikeEffects.RetreatInternal
				handle_strike_effect(card_id, retreat_effect, performing_player)
		StrikeEffects.RetreatInternal:
			var amount = effect['amount']
			if str(amount) == "strike_x":
				amount = performing_player.strike_stat_boosts.strike_x
			amount += performing_player.strike_stat_boosts.increase_movement_effects_by

			var previous_location = performing_player.arena_location
			performing_player.retreat(amount)
			var new_location = performing_player.arena_location
			var retreat_amount = abs(performing_start - new_location)
			local_conditions.fully_retreated = retreat_amount == amount
			local_conditions.movement_amount = retreat_amount
			_append_log_full(Enums.LogType.LogType_CharacterMovement, performing_player, "retreats %s, moving from space %s to %s." % [str(amount), str(previous_location), str(new_location)])
			_increment_bonus_move_counters(performing_player, retreat_amount)
		StrikeEffects.RepeatEffectOptionally:
			if active_strike:
				var amount = effect['amount']
				if str(amount) == "GAUGE_COUNT":
					amount = performing_player.gauge.size()
				var not_optional = 'not_optional' in effect and effect['not_optional']
				var first_not_automatic = 'first_not_automatic' in effect and effect['first_not_automatic']
				if str(amount) == "every_two_sealed_normals":
					var sealed_normals = performing_player.get_sealed_count_of_type("normal")
					@warning_ignore("integer_division")
					amount = int(sealed_normals / 2)
				elif str(amount) == "strike_x":
					amount = performing_player.strike_stat_boosts.strike_x
				elif str(amount) == "TRANSFORMABLE_HAND_COUNT":
					amount = _get_tournelouse_transform_hand_options(performing_player).size()

				var linked_effect = effect['linked_effect']
				# An "and" on a repeat means "once the whole chain is done", so it
				# is carried along to the last repeat (or to whichever Pass ends
				# the chain early) instead of firing after the first iteration.
				var chain_end_effect = effect.get("and")
				if chain_end_effect:
					and_handled_elsewhere = true
				if amount > 0:
					var repeat_effect = {
							"card_id": card_id,
							"effect_type": StrikeEffects.RepeatEffectOptionally,
							"amount": amount-1,
							"not_optional": not_optional,
							"linked_effect": linked_effect,
							"and": chain_end_effect
						}
					if not not_optional:
						repeat_effect = {
							"card_id": card_id,
							"effect_type": StrikeEffects.Choice,
							StrikeEffects.Choice: [
								repeat_effect,
								{ "effect_type": StrikeEffects.Pass, "and": chain_end_effect }
							]
						}
					add_remaining_effect(repeat_effect)
				if not first_not_automatic:
					handle_strike_effect(card_id, linked_effect, performing_player)
				if amount <= 0 and chain_end_effect:
					# Chain is over immediately, so resolve the trailing effect now.
					if game_state == Enums.GameState.GameState_PlayerDecision:
						add_queued_effect(chain_end_effect.duplicate(), local_conditions)
					else:
						do_effect_if_condition_met(performing_player, card_id, chain_end_effect, local_conditions)
		StrikeEffects.RepeatPrintedTriggersOnExAttack:
			performing_player.strike_stat_boosts.repeat_printed_triggers_on_ex_attack = effect.get("amount")
		StrikeEffects.ResetCharacterPositions:
			performing_player.move_to(performing_player.starting_location, true)
			opposing_player.move_to(opposing_player.starting_location, true)
			_append_log_full(Enums.LogType.LogType_CharacterMovement, null, "Both players return to their starting positions!")
		StrikeEffects.ReturnAllCardsGaugeToHand:
			var card_names = ""
			for card in performing_player.gauge:
				card_names += card_db.get_card_name(card.id) + ", "
			if card_names:
				card_names = card_names.substr(0, card_names.length() - 2)
			performing_player.return_all_cards_gauge_to_hand()
		StrikeEffects.ReturnAttackToHand:
			if effect.get("from_discard", false):
				var attack = active_strike.get_player_card(performing_player)
				if performing_player.is_card_in_discards(attack.id):
					performing_player.move_card_from_discard_to_hand(attack.id)
			else:
				performing_player.strike_stat_boosts.return_attack_to_hand = true
				if 'not_immediate' not in effect or not effect['not_immediate']:
					handle_strike_attack_immediate_removal(performing_player)
		StrikeEffects.ReturnSealedWithSameSpeed:
			var sealed_card_id = decision_info.amount
			var sealed_card = card_db.get_card(sealed_card_id)
			var target_card = null
			for card in performing_player.sealed:
				if get_card_stat(performing_player, card, 'speed') == get_card_stat(performing_player, sealed_card, 'speed'):
					target_card = card
					break
			if target_card:
				var card_name = target_card.definition["display_name"]
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "adds the sealed card with speed %s to their hand: %s." % [sealed_card.definition['speed'], _log_card_name(card_name)])
				performing_player.move_card_from_sealed_to_hand(target_card.id)
		StrikeEffects.ReturnThisBoostToHandStrikeEffect:
			var card_name = card_db.get_card_name(card_id)
			_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "returns boosted card %s to their hand." % _log_card_name(card_name))
			var card = card_db.get_card(card_id)
			if performing_player.is_card_in_continuous_boosts(card_id):
				performing_player.remove_from_continuous_boosts(card, "hand")
			elif active_boost and active_boost.card.id == card_id:
				# The boost is still resolving and has not entered play yet, so
				# hand it off to the cleanup path instead of removing it from a
				# zone it is not in.
				active_boost.discard_on_cleanup = true
				active_boost.cleanup_to_hand_card_ids.append(card_id)
		StrikeEffects.ReturnThisToHandImmediateBoost:
			var card_name = card_db.get_card_name(card_id)
			_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "returns boosted card %s to their hand." % _log_card_name(card_name))
			if active_boost:
				active_boost.cleanup_to_hand_card_ids.append(card_id)
		StrikeEffects.Revert:
			performing_player.revert_exceed()
		StrikeEffects.SavePower:
			var amount = effect['amount']
			performing_player.saved_power = amount
		StrikeEffects.UseSavedPowerAsPrintedPower:
			performing_player.strike_stat_boosts.overwrite_printed_power = true
			performing_player.strike_stat_boosts.overwritten_printed_power = performing_player.saved_power
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "sets their attack's printed power to %s!" % performing_player.saved_power)
		StrikeEffects.UseTopDiscardAsPrintedPower:
			if len(performing_player.discards) > 0:
				var card = performing_player.get_top_discard_card()
				var power = max(get_card_stat(performing_player, card, 'power'), 0)
				performing_player.strike_stat_boosts.overwritten_printed_power = power
				var card_name = card_db.get_card_name(card.id)
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "sets their attack's printed power to the power of %s on top of discards, %s!" % [_log_card_name(card_name), power])
			else:
				performing_player.strike_stat_boosts.overwritten_printed_power = 0
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "has no discards, their attack's printed power is set to 0.")
			performing_player.strike_stat_boosts.overwrite_printed_power = true
		StrikeEffects.Say:
			var say_text = effect["text"]
			create_event(Enums.EventType.EventType_Say, performing_player.my_id, 0, "", say_text)
		StrikeEffects.SealAttackOnCleanup:
			performing_player.strike_stat_boosts.seal_attack_on_cleanup = true
		StrikeEffects.SealCardInternal:
			var effects = performing_player.get_character_effects_at_timing("on_seal")
			if effects:
				# decision_info is shared with whatever decision is currently
				# awaiting a player response. A seal can happen while such a
				# decision is live (e.g. Minato seals a discard to generate the
				# Force he is paying into Block's force-for-armor prompt), so only
				# borrow 'amount' to hand the sealed card to "on_seal" effects and
				# then put the decision's own value back.
				var previous_decision_amount = decision_info.amount
				decision_info.amount = effect['seal_card_id']
				# note that this doesn't support effects causing decisions
				for sub_effect in effects:
					do_effect_if_condition_met(performing_player, -1, sub_effect, null)
				decision_info.amount = previous_decision_amount

			var seal_effect = effect.duplicate()
			seal_effect['effect_type'] = StrikeEffects.SealCardCompleteInternal
			seal_effect['silent'] = false
			seal_effect['and'] = null
			if 'silent' in effect:
				seal_effect['silent'] = effect['silent']
			handle_strike_effect(card_id, seal_effect, performing_player)
		StrikeEffects.SealCardCompleteInternal:
			var card = card_db.get_card(effect['seal_card_id'])
			var silent = effect['silent']
			if effect['source']:
				performing_player.seal_from_location(card.id, effect['source'], silent)
			else:
				performing_player.add_to_sealed(card, silent)
		StrikeEffects.MoveContinuousBoosts:
			var destination = effect.get("destination", "sealed")
			var player_boosts = performing_player.continuous_boosts.duplicate()
			for boost_card in player_boosts:
				var card_name = _get_boost_and_card_name(boost_card)
				var action_word = "seals" if destination == "sealed" else "adds to %s" % destination
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "%s the boosted card %s." % [action_word, _log_card_name(card_name)])
				performing_player.remove_from_continuous_boosts(boost_card, destination)
		StrikeEffects.SealInsteadOfDiscarding:
			performing_player.seal_instead_of_discarding = true
		StrikeEffects.SealThis:
			if active_boost:
				# Part of a boost.
				active_boost.seal_on_cleanup = true
			else:
				# Part of an attack.
				performing_player.strike_stat_boosts.seal_attack_on_cleanup = true
		StrikeEffects.SealThisBoost:
			var card = card_db.get_card(card_id)
			var card_name = card_db.get_card_name(card.id)
			_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "seals the boosted card %s." % _log_card_name(card_name))
			performing_player.remove_from_continuous_boosts(card, "sealed")
			opposing_player.remove_from_continuous_boosts(card, "sealed")
		StrikeEffects.SealTopdeck:
			performing_player.seal_topdeck()
		StrikeEffects.SealDiscard:
			performing_player.seal_discard()
		StrikeEffects.SealHand:
			performing_player.seal_hand()
		StrikeEffects.SelfDiscardChoose:
			var optional = 'optional' in effect and effect['optional']
			var limitation = effect.get("limitation", "")
			var limitation_amount = effect.get("limitation_amount", 0)
			if str(limitation_amount) == "strike_x":
				limitation_amount = performing_player.strike_stat_boosts.strike_x
			var destination = effect.get("destination", "discard")
			var discard_effect = effect.get("discard_effect", null)
			var allow_fewer = effect.get("allow_fewer", false)
			var source = effect.get("source", "hand")
			
			var cards_available = 0
			if source == "hand":
				cards_available = performing_player.get_cards_in_hand_of_type(limitation, limitation_amount)
			elif source == "hand/gauge":
				cards_available = performing_player.get_cards_in_hand_of_type(limitation)
				cards_available += performing_player.get_cards_in_gauge_of_type(limitation)
			elif source == "boosts":
				cards_available = performing_player.get_cards_in_boosts_of_type(limitation)
			else:
				assert(false, "Discarding from zone %s not implemented." % source)

			var this_effect = effect.duplicate()
			if str(this_effect['amount']) == "force_spent_before_strike":
				# intentionally performing_player, rather than choice_player
				this_effect['amount'] = performing_player.force_spent_before_strike
			elif str(this_effect['amount']) == "strike_x":
				this_effect['amount'] = performing_player.strike_stat_boosts.strike_x
			# Even if #cards == effect amount, still do the choosing manually because of all the additional
			# functionality that has been added to this besides discarding.
			if cards_available.size() >= this_effect['amount'] or (optional and cards_available.size() > 0):
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_ChooseToDiscard
				decision_info.effect_type = StrikeEffects.SelfDiscardChooseInternal
				decision_info.effect = this_effect
				decision_info.choice_card_id = card_id
				decision_info.player = performing_player.my_id
				decision_info.source = source
				decision_info.destination = destination
				decision_info.limitation = limitation
				decision_info.bonus_effect = discard_effect
				decision_info.can_pass = optional

				if limitation == "last_drawn_cards":
					decision_info.limitation = "from_array"
					decision_info.extra_info = "card_names"
					decision_info.choice = cards_available.map(func(item): return item.id)

				create_event(Enums.EventType.EventType_Strike_ChooseToDiscard, performing_player.my_id, this_effect['amount'], "", allow_fewer)
			else:
				if not optional and cards_available.size() > 0:
					if source != "hand":
						assert(false, "Mandatory discards from non-hand zones not implemented.")
						
					create_event(Enums.EventType.EventType_Strike_ChooseToDiscard_Info, performing_player.my_id, this_effect['amount'])
					# Forced to discard whole hand.
					var card_ids = performing_player.get_card_ids_in_hand()
					if destination == "discard":
						performing_player.discard_hand()
					elif destination == "sealed":
						performing_player.seal_hand()
					elif destination == "reveal":
						performing_player.reveal_hand()

					if discard_effect:
						discard_effect = discard_effect.duplicate()
						discard_effect['discarded_card_ids'] = card_ids
						do_effect_if_condition_met(performing_player, card_id, discard_effect, local_conditions)
				elif cards_available.size() == 0:
					if source == "hand" and destination == "reveal":
						_append_log_full(Enums.LogType.LogType_Effect, performing_player, "has no cards in hand to reveal.")
						if 'and' in this_effect and this_effect['and']['effect_type'] == StrikeEffects.SavePower:
							performing_player.saved_power = 0
		StrikeEffects.SetDanDrawChoice:
			performing_player.dan_draw_choice = true
		StrikeEffects.SetDanDrawChoiceInternal:
			performing_player.dan_draw_choice_from_bottom = effect['from_bottom']
		StrikeEffects.SetEnchantressDrawChoice:
			performing_player.enchantress_draw_choice = true
		StrikeEffects.SetEndOfTurnBoostDelay:
			performing_player.set_end_of_turn_boost_delay(card_id)
		StrikeEffects.SetFaceAttack:
			performing_player.face_attack_id = effect['card_id']
		StrikeEffects.SetMaxHandSize:
			performing_player.max_hand_size = effect['amount']
			var new_size_string = "3 spaces wide"
			if 'description' in effect:
				new_size_string = effect['description']
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "'s maximum hand size is now %s!" % new_size_string)
		StrikeEffects.SetStrikeX:
			var extra_info = []
			if 'extra_info' in effect:
				extra_info = effect['extra_info']
			do_set_strike_x(performing_player, effect.get('source', effect.get('special_amount', '')), extra_info)
		StrikeEffects.SetTotalPower:
			performing_player.strike_stat_boosts.overwrite_total_power = true
			performing_player.strike_stat_boosts.overwritten_total_power = effect['amount']
		StrikeEffects.SetUsedCharacterBonus:
			performing_player.used_character_bonus = true
		StrikeEffects.SelfDiscardChooseInternal:
			var card_ids = effect['card_ids']
			var card_names = card_db.get_card_names(card_ids)
			
			if effect['discard_source'] == "hand":
				if effect['destination'] == "discard":
					_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "discards the chosen card(s): %s." % _log_card_name(card_names))
					# Save/restore source for passive triggers (e.g. Eugenia Wonderland)
					var _saved_source = _last_effect_source_player_id
					if '_source_player_id' in effect:
						_last_effect_source_player_id = effect['_source_player_id']
					performing_player.discard(card_ids)
					_last_effect_source_player_id = _saved_source
				elif effect['destination'] == "sealed":
					if performing_player.sealed_area_is_secret:
						_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "seals %s card(s) face-down." % str(len(card_ids)))
					else:
						_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "seals the chosen card(s): %s." % _log_card_name(card_names))
					for seal_card_id in card_ids:
						do_seal_effect(performing_player, seal_card_id, "hand")
				elif effect['destination'] == "reveal":
					_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "reveals the chosen card(s): %s." % _log_card_name(card_names))
					performing_player.reveal_card_ids(card_ids)
					for revealed_card_id in card_ids:
						create_event(Enums.EventType.EventType_RevealCard, performing_player.my_id, revealed_card_id)
					if 'and' in effect and effect['and']['effect_type'] == StrikeEffects.SavePower:
						# Specifically get the printed power.
						var card_power = card_db.get_card(card_ids[0]).definition['power']
						effect['and']['amount'] = card_power
				elif effect['destination'] == "opponent_overdrive":
					_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "discards the chosen card(s) to opponent's overdrive: %s." % _log_card_name(card_names))
					performing_player.discard(card_ids)
					opposing_player.move_cards_to_overdrive(card_ids, "opponent_discard")
				elif effect['destination'] == "play_attack":
					# Can do 0 to pass.
					if card_ids.size() == 1:
						begin_extra_attack(performing_player, card_ids[0])
				elif effect['destination'] == "replacement_boost":
					var replacement_boost = performing_player.get_replacement_boost_definition()
					performing_player.play_replacement_boosts(card_ids, replacement_boost)
				else:
					# Nothing else implemented.
					assert(false)
			elif effect['discard_source'] == "hand/gauge":
				if effect['destination'] == "replacement_boost":
					var replacement_boost = performing_player.get_replacement_boost_definition()
					performing_player.play_replacement_boosts(card_ids, replacement_boost)
				else:
					# Nothing else implemented.
					assert(false)
			elif effect['discard_source'] == "boosts":
				var destination = effect['destination']
				if destination == "discard":
					_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "discards the chosen boost(s): %s." % _log_card_name(card_names))
				elif destination == "hand":
					_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "adds the chosen boost(s) to hand: %s." % _log_card_name(card_names))
				else:
					assert(false, "Unsupported destination for discard from boosts")
					
				for card in card_ids:
					if performing_player.is_card_in_continuous_boosts(card):
						performing_player.remove_from_continuous_boosts(card_db.get_card(card), destination)
					elif opposing_player.is_card_in_continuous_boosts(card):
						opposing_player.remove_from_continuous_boosts(card_db.get_card(card), destination)
			else:
				# Nothing else implemented.
				assert(false)
		StrikeEffects.SetLifePerGauge:
			var gauge = len(performing_player.gauge)
			var amount_per_gauge = effect['amount']
			var maximum = Enums.MaxLife
			if 'maximum' in effect:
				maximum = effect['maximum']
			var amount = gauge * amount_per_gauge
			amount = min(maximum, amount)
			performing_player.life = amount
			create_event(Enums.EventType.EventType_Strike_GainLife, performing_player.my_id, amount, "", performing_player.life)
			_append_log_full(Enums.LogType.LogType_Health, performing_player, "has their life set to %s!" % [str(performing_player.life)])
		StrikeEffects.ShuffleDeck:
			performing_player.random_shuffle_deck()
			_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "shuffled their deck.")
			create_event(Enums.EventType.EventType_ReshuffleDeck, performing_player.my_id, 0)
		StrikeEffects.ShuffleDiscardInPlace:
			performing_player.random_shuffle_discard_in_place()
			_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "shuffled their discard pile.")
			create_event(Enums.EventType.EventType_ReshuffleDiscardInPlace, performing_player.my_id, 0)
		StrikeEffects.ShuffleIntoDeckFromHand:
			if len(performing_player.hand) > 0:
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_CardFromHandToGauge
				decision_info.player = performing_player.my_id
				decision_info.choice_card_id = card_id
				decision_info.destination = "deck"
				decision_info.valid_zones = ["hand"]
				var min_amount = effect['min_amount']
				var max_amount = effect['max_amount']
				decision_info.effect = {
					"min_amount": min_amount,
					"max_amount": max_amount,
				}
				create_event(Enums.EventType.EventType_CardFromHandToGauge_Choice, performing_player.my_id, min_amount, "", max_amount)
		StrikeEffects.ShuffleHandToDeck:
			performing_player.shuffle_hand_to_deck()
		StrikeEffects.ShuffleSealedToDeck:
			var card_names = ""
			for card in performing_player.sealed:
				card_names += card_db.get_card_name(card.id) + ", "
			if card_names:
				card_names = card_names.substr(0, card_names.length() - 2)
			performing_player.shuffle_sealed_to_deck()
		StrikeEffects.SidestepTransparentFoe:
			change_game_state(Enums.GameState.GameState_PlayerDecision)
			decision_info.clear()
			decision_info.type = Enums.DecisionType.DecisionType_Sidestep
			decision_info.effect_type = StrikeEffects.SidestepInternal
			decision_info.choice_card_id = card_id
			decision_info.player = performing_player.my_id
			create_event(Enums.EventType.EventType_Boost_Sidestep, performing_player.my_id, 0)
		StrikeEffects.SidestepDialogue:
			# this exists purely for ui, no-op here
			pass
		StrikeEffects.SidestepInternal:
			var named_card = card_db.get_card(effect['card_id'])
			# named_card is the individual card but
			# this should match "by name", so instead of using that
			# match card.definition['id']'s instead.
			opposing_player.cards_that_will_not_hit.append(named_card.definition['id'])
		StrikeEffects.SkipEndOfTurnDraw:
			performing_player.skip_end_of_turn_draw = true
			performing_player.check_hand_size_when_skipping_draw = effect.get("check_hand_size", false)
		StrikeEffects.ReduceOpponentPrepareDraw:
			performing_player.reduce_opponent_prepare_draw = true
		StrikeEffects.SpecialsInvalid:
			performing_player.specials_invalid = effect['enabled']
		StrikeEffects.SpecificCardDiscardToHand:
			var card_name = effect['card_name']
			var copy_id = effect['copy_id']
			var return_effect = null
			if 'return_effect' in effect:
				return_effect = effect['return_effect']

			var copy_card_id = performing_player.get_copy_in_discards(copy_id)
			if copy_card_id != -1:
				performing_player.move_card_from_discard_to_hand(copy_card_id)
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "moves a copy of %s from discard to hand." % _log_card_name(card_name))
				if return_effect:
					do_effect_if_condition_met(performing_player, card_id, return_effect, null)
			else:
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "has no copies of %s in discard." % _log_card_name(card_name))
		StrikeEffects.SpecificCardDiscardToGauge:
			var card_name = effect['card_name']
			var copy_id = effect['copy_id']

			var copy_card_id = performing_player.get_copy_in_discards(copy_id)
			if copy_card_id != -1:
				performing_player.move_card_from_discard_to_gauge(copy_card_id)
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "moves a copy of %s from discard to gauge." % _log_card_name(card_name))
			else:
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "has no copies of %s in discard." % _log_card_name(card_name))
		StrikeEffects.SpecificCardSealFromGauge:
			var card_name = effect['card_name']
			var copy_id = effect['copy_id']
			var seal_effect = null
			if 'seal_effect' in effect:
				seal_effect = effect['seal_effect']

			var copy_card_id = performing_player.get_copy_in_gauge(copy_id)
			if copy_card_id != -1:
				performing_player.move_card_from_gauge_to_sealed(copy_card_id)
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "seals a copy of %s from gauge." % _log_card_name(card_name))
				if seal_effect:
					do_effect_if_condition_met(performing_player, card_id, seal_effect, null)
			else:
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "has no copies of %s in gauge." % _log_card_name(card_name))
		StrikeEffects.Speedup:
			performing_player.strike_stat_boosts.speed += effect['amount']
			create_event(Enums.EventType.EventType_Strike_SpeedUp, performing_player.my_id, effect['amount'])
		StrikeEffects.SpeedupAmountInGauge:
			var amount = performing_player.gauge.size()
			performing_player.strike_stat_boosts.speed += amount
			create_event(Enums.EventType.EventType_Strike_SpeedUp, performing_player.my_id, amount)
		StrikeEffects.SpeedupBySpacesModifier:
			performing_player.strike_stat_boosts.speedup_by_spaces_modifier = effect['amount']
			# Count empty spaces so distance - 1.
			var empty_spaces_between = performing_player.distance_to_opponent() - 1
			create_event(Enums.EventType.EventType_Strike_SpeedUp, performing_player.my_id, empty_spaces_between)
		StrikeEffects.SpeedupPerBoostModifier:
			performing_player.strike_stat_boosts.speedup_per_boost_modifier = effect['amount']
			performing_player.strike_stat_boosts.speedup_per_boost_modifier_all_boosts = false
			var boosts_in_play = performing_player.get_boosts().size()
			if 'all_boosts' in effect and effect['all_boosts']:
				performing_player.strike_stat_boosts.speedup_per_boost_modifier_all_boosts = true
				boosts_in_play += opposing_player.get_boosts().size()
			if boosts_in_play > 0:
				create_event(Enums.EventType.EventType_Strike_SpeedUp, performing_player.my_id, effect['amount'] * boosts_in_play)
		StrikeEffects.SpeedupPerBoostInPlay:
			var boosts_in_play = performing_player.get_boosts().size()
			if 'all_boosts' in effect and effect['all_boosts']:
				boosts_in_play += opposing_player.get_boosts().size()
			if boosts_in_play > 0:
				performing_player.strike_stat_boosts.speed += effect['amount'] * boosts_in_play
				create_event(Enums.EventType.EventType_Strike_SpeedUp, performing_player.my_id, effect['amount'] * boosts_in_play)
		StrikeEffects.SpeedupPerForceSpentThisTurn:
			var amount = performing_player.total_force_spent_this_turn * effect['amount']
			performing_player.strike_stat_boosts.speed += amount
			create_event(Enums.EventType.EventType_Strike_SpeedUp, performing_player.my_id, amount)
		StrikeEffects.SpeedupCounterOnBoost:
			var counter_amount = effect.get("amount", 0)
			if counter_amount == 0:
				return
			var counter_boost = null
			if active_boost and active_boost.card and active_boost.card.id == card_id:
				counter_boost = active_boost.card
			else:
				for boost_card in performing_player.continuous_boosts:
					if boost_card.id == card_id:
						counter_boost = boost_card
						break
			if counter_boost:
				counter_boost.set_meta("speedup_counter", counter_boost.get_meta("speedup_counter", 0) + counter_amount)
				create_event(Enums.EventType.EventType_Strike_SpeedUp, performing_player.my_id, counter_amount)
		StrikeEffects.SpeedupPerUniqueSealedNormals:
			performing_player.strike_stat_boosts.speedup_per_unique_sealed_normals_modifier = effect['amount']
			var unique_sealed_normals = performing_player.get_sealed_count_of_type("normal", true)
			if unique_sealed_normals > 0:
				create_event(Enums.EventType.EventType_Strike_SpeedUp, performing_player.my_id, effect['amount'] * unique_sealed_normals)
		StrikeEffects.SpendAllForceAndSaveAmount:
			var force_amount = performing_player.get_available_force()
			var card_names = ""
			if performing_player.hand.size() > 0:
				card_names = ": " + performing_player.hand[0].definition['display_name']
				for i in range(1, len(performing_player.hand)):
					card_names += ", " + performing_player.hand[i].definition['display_name']
			if performing_player.gauge.size() > 0:
				if card_names == "":
					card_names += ": "
				else:
					card_names += ", "
				card_names += performing_player.gauge[0].definition['display_name']
				for i in range(1, len(performing_player.gauge)):
					card_names += ", " + performing_player.gauge[i].definition['display_name']
			_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "spends all cards in hand and gauge to generate %s force%s." % [force_amount, _log_card_name(card_names)])
			performing_player.discard_hand()
			performing_player.discard_gauge()
			performing_player.force_spent_before_strike = force_amount
		StrikeEffects.SpendAllGaugeAndSaveAmount:
			var gauge_amount = performing_player.get_available_gauge()
			var card_names = ""
			if performing_player.gauge.size() > 0:
				card_names = ": " + performing_player.gauge[0].definition['display_name']
				for i in range(1, len(performing_player.gauge)):
					card_names += ", " + performing_player.gauge[i].definition['display_name']
			_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "discards all %s card(s) from their gauge%s." % [gauge_amount, _log_card_name(card_names)])
			performing_player.discard_gauge()
			performing_player.gauge_spent_before_strike = gauge_amount
		StrikeEffects.SpendLife:
			if not performing_player.spend_life(performing_player.resolve_effect_amount(effect)):
				return
		StrikeEffects.SetLife:
			var amount = effect['amount']
			performing_player.life = min(Enums.MaxLife, amount)
			create_event(Enums.EventType.EventType_Strike_GainLife, performing_player.my_id, 0, "", performing_player.life)
			_append_log_full(Enums.LogType.LogType_Health, performing_player, "sets life to %s!" % [str(performing_player.life)])
		StrikeEffects.IncrementBonusArmorCounters:
			performing_player.bonus_armor_counters += performing_player.last_spent_life
		StrikeEffects.ResetBonusArmorCounters:
			performing_player.bonus_armor_counters = 0
		StrikeEffects.OpponentPowerup:
			opposing_player.strike_stat_boosts.power += effect['amount']
			create_event(Enums.EventType.EventType_Strike_PowerUp, opposing_player.my_id, effect['amount'])
		StrikeEffects.StartOfTurnStrike:
			performing_player.start_of_turn_strike = true
			performing_player.effect_on_turn_start = { "effect_type": StrikeEffects.Strike }
		StrikeEffects.Strike:
			# Cannot strike during a strike.
			if not active_strike:
				if effect.get("opponent_forced_wild", false):
					performing_player.opponent_next_strike_forced_wild_swing = true
				change_game_state(Enums.GameState.GameState_WaitForStrike)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_StrikeNow
				decision_info.player = performing_player.my_id
				if active_boost:
					# Don't send the event now, we're processing a boost.
					# That has code to set flags on the active_boost to strike after the boost.
					# There could be more effects before the strike occurs, so wait on the event until then
					# and we don't want to send it twice.
					pass
				else:
					create_event(Enums.EventType.EventType_ForceStartStrike, performing_player.my_id, 0)
					if active_post_action_effect:
						post_action_interruption = true
		StrikeEffects.StrikeEffectAfterSetting:
			# Cannot strike during a strike.
			if not active_strike:
				if not active_boost:
					create_event(Enums.EventType.EventType_ForceStartStrike, performing_player.my_id, 0)
				change_game_state(Enums.GameState.GameState_WaitForStrike)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_StrikeNow
				decision_info.player = performing_player.my_id
				performing_player.extra_effect_after_set_strike = effect['after_set_effect']
		StrikeEffects.StrikeEffectAfterOpponentSets:
			# Cannot strike during a strike.
			if not active_strike:
				if not active_boost:
					create_event(Enums.EventType.EventType_ForceStartStrike, performing_player.my_id, 0)
				change_game_state(Enums.GameState.GameState_WaitForStrike)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_StrikeNow
				decision_info.player = performing_player.my_id
				opposing_player.extra_effect_after_set_strike = effect['after_set_effect']
		StrikeEffects.StrikeFaceup:
			# Cannot strike during a strike.
			if not active_strike:
				var disable_wild_swing = 'disable_wild_swing' in effect and effect['disable_wild_swing']
				var disable_ex = 'disable_ex' in effect and effect['disable_ex']
				if not active_boost:
					create_event(Enums.EventType.EventType_ForceStartStrike, performing_player.my_id, 0, "", disable_wild_swing, disable_ex)
				change_game_state(Enums.GameState.GameState_WaitForStrike)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_StrikeNow
				decision_info.player = performing_player.my_id
				performing_player.next_strike_faceup = true
		StrikeEffects.StrikeFromGauge:
			# Cannot strike during a strike.
			if not active_strike:
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_StrikeNow
				decision_info.player = performing_player.my_id
				decision_info.source = "gauge"
				if len(performing_player.gauge) > 0:
					if not active_boost: # Boosts will send strikes on their own
						create_event(Enums.EventType.EventType_Strike_FromGauge, performing_player.my_id, 0)
					change_game_state(Enums.GameState.GameState_WaitForStrike)
					performing_player.next_strike_faceup = true
					performing_player.next_strike_from_gauge = true
				else:
					change_game_state(Enums.GameState.GameState_WaitForStrike)
					_append_log_full(Enums.LogType.LogType_Effect, performing_player, "has no gauge to strike with.")
					if active_boost:
						performing_player.next_strike_from_gauge = true
					else:
						var strike_info = {
							"card_id": -1,
							"wild_swing": true,
							"ex_card_id": -1
						}
						create_event(Enums.EventType.EventType_Strike_EffectDoStrike, performing_player.my_id, 0, "", strike_info)
		StrikeEffects.StrikeFromSealed:
			# Cannot strike during a strike.
			if not active_strike:
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_StrikeNow
				decision_info.player = performing_player.my_id
				decision_info.source = "sealed"
				if len(performing_player.sealed) > 0:
					change_game_state(Enums.GameState.GameState_WaitForStrike)
					performing_player.next_strike_faceup = not performing_player.sealed_area_is_secret
					performing_player.next_strike_from_sealed = true
					if not active_boost: # Boosts will send strikes on their own
						create_event(Enums.EventType.EventType_Strike_FromGauge, performing_player.my_id, 0)
				else:
					change_game_state(Enums.GameState.GameState_WaitForStrike)
					var strike_info = {
						"card_id": -1,
						"wild_swing": true,
						"ex_card_id": -1
					}
					_append_log_full(Enums.LogType.LogType_Effect, performing_player, "has no sealed cards to strike with.")
					if not active_boost: # Boosts will send strikes on their own
						create_event(Enums.EventType.EventType_Strike_EffectDoStrike, performing_player.my_id, 0, "", strike_info)
		StrikeEffects.StrikeOpponentSetsFirst:
			# Cannot strike during a strike.
			if not active_strike:
				create_event(Enums.EventType.EventType_Strike_OpponentSetsFirst, performing_player.my_id, 0)
				change_game_state(Enums.GameState.GameState_Strike_Opponent_Set_First)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_StrikeNow
				decision_info.player = performing_player.my_id
		StrikeEffects.StrikeRandomFromGauge:
			# Cannot strike during a strike.
			if not active_strike:
				create_event(Enums.EventType.EventType_Strike_OpponentSetsFirst, performing_player.my_id, 0)
				change_game_state(Enums.GameState.GameState_Strike_Opponent_Set_First)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_StrikeNow
				decision_info.player = performing_player.my_id
				performing_player.next_strike_random_gauge = true
		StrikeEffects.StrikeResponseReading:
			var card = effect['card_id']
			var ex_card = -1
			if 'ex_card_id' in effect:
				ex_card = effect['ex_card_id']
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "has the named card!")
			change_game_state(Enums.GameState.GameState_Strike_Opponent_Response)
			var strike_info = {
				"card_id": card,
				"wild_swing": false,
				"ex_card_id": ex_card
			}
			create_event(Enums.EventType.EventType_Strike_EffectDoStrike, performing_player.my_id, 0, "", strike_info)
		StrikeEffects.StrikeWithDeusExMachina:
			if not active_strike:
				change_game_state(Enums.GameState.GameState_AutoStrike)
				decision_info.clear()
				decision_info.effect_type = "happychaos_deusexmachina"
		StrikeEffects.StrikeWithEx:
			# Cannot strike during a strike.
			if not active_strike:
				if performing_player.can_ex_strike_with_something():
					change_game_state(Enums.GameState.GameState_WaitForStrike)
					decision_info.clear()
					decision_info.type = Enums.DecisionType.DecisionType_StrikeNow
					decision_info.player = performing_player.my_id
					if performing_player.has_ex_boost():
						# Then any attack would be a valid EX
						create_event(Enums.EventType.EventType_ForceStartStrike, performing_player.my_id, 0)
					else:
						decision_info.limitation = "EX"
						var disable_wild_swing = true
						create_event(Enums.EventType.EventType_ForceStartStrike, performing_player.my_id, 0, "", disable_wild_swing)
		StrikeEffects.StrikeWithThisBoost:
			# Assumes that a boost is in play.
			if active_boost:
				change_game_state(Enums.GameState.GameState_AutoStrike)
				decision_info.clear()
				decision_info.effect_type = active_boost.card.definition['id']
				decision_info.type = Enums.DecisionType.DecisionType_StrikeNow
				decision_info.player = performing_player.my_id
		StrikeEffects.StrikeWild:
			# If a character has delayed wild strikes, they use this for the choices
			# but the strike will automatically occur after the set strike effects finish.
			if not effect.get("auto_delayed_strike", false):
				var opponent_forced_wild = effect.get("opponent_forced_wild", false)
				performing_player.opponent_next_strike_forced_wild_swing = opponent_forced_wild
				change_game_state(Enums.GameState.GameState_WaitForStrike)
				var strike_info = {
					"card_id": -1,
					"wild_swing": true,
					"ex_card_id": -1
				}
				create_event(Enums.EventType.EventType_Strike_EffectDoStrike, performing_player.my_id, 0, "", strike_info)
		StrikeEffects.StunImmunity:
			performing_player.strike_stat_boosts.stun_immunity = true
		StrikeEffects.SustainAllBoosts:
			for boost in performing_player.continuous_boosts:
				if boost.id not in performing_player.sustained_boosts:
					performing_player.sustained_boosts.append(boost.id)
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "sustains all continuous boosts.")
			create_event(Enums.EventType.EventType_SustainBoost, performing_player.my_id, -1)
		StrikeEffects.SustainThis:
			performing_player.sustained_boosts.append(card_id)
			if 'hide_effect' not in effect or not effect['hide_effect']:
				var card = card_db.get_card(card_id)
				var boost_name = _get_boost_and_card_name(card)
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "sustains their continuous boost %s." % boost_name)
				create_event(Enums.EventType.EventType_SustainBoost, performing_player.my_id, card_id)
		StrikeEffects.SwapBuddy:
			var buddy_id_to_remove = effect['buddy_to_remove']
			var buddy_id_to_place = effect['buddy_to_place']
			performing_player.swap_buddy(buddy_id_to_remove, buddy_id_to_place, effect['description'])
		StrikeEffects.SwapDeckAndSealed:
			performing_player.swap_deck_and_sealed()
		StrikeEffects.SwapDeckAndDiscard:
			performing_player.swap_deck_and_discard()
			create_event(Enums.EventType.EventType_SwapDeckAndDiscard, performing_player.my_id, 0, "", performing_player.get_unknown_cards())
		StrikeEffects.SwapPowerSpeed:
			performing_player.strike_stat_boosts.swap_power_speed = true
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "swaps their power and speed!")
		StrikeEffects.SwitchSpacesWithBuddy:
			var old_space = performing_player.arena_location
			var old_buddy_space = performing_player.get_buddy_location()
			performing_player.move_to(old_buddy_space)
			performing_player.place_buddy(old_space)
			_append_log_full(Enums.LogType.LogType_CharacterMovement, performing_player, "moves from space %s to %s." % [str(old_space), str(performing_player.arena_location)])
			_append_log_full(Enums.LogType.LogType_CharacterMovement, performing_player, "moves %s from space %s to %s." % [performing_player.get_buddy_name(), str(old_buddy_space), str(performing_player.get_buddy_location())])
		StrikeEffects.TakeBonusActions:
			var silent = false
			if 'silent' in effect:
				silent = effect['silent']

			# Cannot take bonus actions during a strike.
			if not active_strike:
				var num = effect['amount']
				performing_player.bonus_actions += num
				performing_player.cancel_blocked_this_turn = true
				performing_player.strike_action_disabled = false
				if 'disable_strike_action' in effect and effect['disable_strike_action']:
					performing_player.strike_action_disabled = true
				if not silent:
					_append_log_full(Enums.LogType.LogType_Effect, performing_player, "gains %s bonus actions!" % str(num))
		StrikeEffects.TakeDamage:
			var nonlethal = 'nonlethal' in effect and effect['nonlethal']
			var damaged_player = performing_player
			if 'opponent' in effect and effect['opponent']:
				damaged_player = opposing_player
			var damage = effect['amount']
			var damage_prevention = 0
			if active_strike:
				damage_prevention = get_total_armor(damaged_player)
			var unmitigated_damage = max(0, damage - damage_prevention)
			var used_armor = damage - unmitigated_damage
			if active_strike:
				damaged_player.strike_stat_boosts.consumed_armor += used_armor
			if damaged_player.has_passive("discard_2x_topdeck_instead_of_damage"):
				var cards_to_discard = 2 * unmitigated_damage
				unmitigated_damage = 0
				for i in range(cards_to_discard):
					damaged_player.discard_topdeck()

			var actual_damage_taken = unmitigated_damage
			if nonlethal and unmitigated_damage >= damaged_player.life:
				actual_damage_taken = damaged_player.life - 1
			damaged_player.life -= actual_damage_taken
			create_event(Enums.EventType.EventType_Strike_TookDamage, damaged_player.my_id, actual_damage_taken, "", damaged_player.life)
			if used_armor > 0:
				_append_log_full(Enums.LogType.LogType_Health, damaged_player, "takes %s non-lethal damage (%s blocked by armor), bringing them to %s life!" % [str(unmitigated_damage), str(used_armor), str(damaged_player.life)])
			else:
				_append_log_full(Enums.LogType.LogType_Health, damaged_player, "takes %s non-lethal damage, bringing them to %s life!" % [str(unmitigated_damage), str(damaged_player.life)])
			if active_strike:
				active_strike.add_damage_taken(damaged_player, unmitigated_damage)
				check_for_stun(damaged_player, false)
			if damaged_player.life <= 0:
				trigger_game_over(damaged_player.my_id, Enums.GameOverReason.GameOverReason_Life)
		StrikeEffects.TopdeckForEffect:
			var topdeck_max = mini(effect.get("amount_max", 1), performing_player.deck.size())
			if topdeck_max == 0:
				return
			var topdeck_destination = effect.get("destination", "discard")
			var topdeck_text = effect.get("choice_text", "%d")
			var topdeck_choices = []
			for topdeck_n in range(1, topdeck_max + 1):
				var topdeck_per_effect = effect["per_card_effect"].duplicate(true)
				topdeck_per_effect["amount"] = topdeck_per_effect.get("amount", 1) * topdeck_n
				topdeck_choices.append({
					"_choice_text": topdeck_text % [topdeck_n, topdeck_n],
					"effect_type": StrikeEffects.TopdeckForEffectResolve,
					"amount": topdeck_n,
					"destination": topdeck_destination,
					"per_card_effect": topdeck_per_effect
				})
			topdeck_choices.append({"_choice_text": "Pass", "effect_type": StrikeEffects.Pass})
			do_effect_if_condition_met(performing_player, card_id, {
				"effect_type": StrikeEffects.Choice,
				StrikeEffects.Choice: topdeck_choices,
				"override_description": effect.get("override_description", effect.get("description", ""))
			}, null)
		StrikeEffects.TopdeckForEffectResolve:
			var topdeck_count = effect.get("amount", 0)
			for _i in range(topdeck_count):
				if effect.get("destination", "discard") == "sealed":
					performing_player.seal_topdeck()
				else:
					performing_player.discard_topdeck()
			do_effect_if_condition_met(performing_player, card_id, effect["per_card_effect"], null)
		StrikeEffects.TopdeckFromHand:
			if len(performing_player.hand) > 0:
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_CardFromHandToGauge
				decision_info.player = performing_player.my_id
				decision_info.choice_card_id = card_id
				decision_info.destination = "topdeck"
				decision_info.valid_zones = ["hand"]
				var min_amount = effect['min_amount']
				var max_amount = effect['max_amount']
				decision_info.effect = {
					"min_amount": min_amount,
					"max_amount": max_amount,
				}
				create_event(Enums.EventType.EventType_CardFromHandToGauge_Choice, performing_player.my_id, min_amount, "", max_amount)
		StrikeEffects.AllowDuplicateNormalTransform:
			performing_player.tournelouse_allow_duplicate_transform = true
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "may hold a second transform of the same-named normal.")
		StrikeEffects.MaySealTransformForGauge:
			performing_player.tournelouse_may_seal_for_gauge = true
		StrikeEffects.SealTransformForPowerup, StrikeEffects.SealTransformForArmorup:
			if performing_player.transforms.size() > 0:
				# Remember the choice this came from so cancelling restores it.
				var seal_undo = _effect_choice_undo
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_ChooseFromBoosts
				decision_info.player = performing_player.my_id
				decision_info.choice_card_id = card_id
				decision_info.amount = 1
				decision_info.amount_min = 1
				decision_info.effect = effect
				_tournelouse_transform_bonus_undo = seal_undo
				create_event(Enums.EventType.EventType_ChooseFromBoosts, performing_player.my_id, 1)
		StrikeEffects.TransformCardFromHand:
			# Choose one card in hand that can be transformed and transform it.
			# Repeating this (e.g. via repeat_effect_optionally) is what lets a
			# card transform "any number" of cards.
			var tf_choices = []
			for tf_card_id in _get_tournelouse_transform_hand_options(performing_player):
				var tf_card = card_db.get_card(tf_card_id)
				tf_choices.append({
					"_choice_text": "Transform " + tf_card.definition['display_name'],
					"effect_type": StrikeEffects.TransformSpecificCardFromHand,
					"transform_card_id": tf_card_id
				})
			if tf_choices.size() == 0:
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "has no cards in hand that can be transformed.")
			else:
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_EffectChoice
				decision_info.player = performing_player.my_id
				decision_info.choice_card_id = card_id
				decision_info.choice = tf_choices
				create_event(Enums.EventType.EventType_Strike_EffectChoice, performing_player.my_id, 0, "EffectOption")
		StrikeEffects.TransformSpecificCardFromHand:
			var transform_card_id = effect.get("transform_card_id", effect.get("card_id", -1))
			if transform_card_id != -1 and performing_player.is_card_in_hand(transform_card_id):
				do_ex_transform(performing_player, transform_card_id, -1, false, true)
		StrikeEffects.TournelouseOuroboros:
			if not _begin_tournelouse_ouroboros_force_choice(performing_player, card_id):
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "has no hand card and transform to swap.")
		StrikeEffects.TransformAttack:
			# This effect is expected to be at the end of a strike.
			assert(active_strike)
			var card_name = card_db.get_card_name(card_id)
			if 'card_name' in effect:
				card_name = effect['card_name']
			performing_player.strike_stat_boosts.move_strike_to_transforms = true
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "transforms %s." % [_log_card_name(card_name)])

			# Handling immediate effects; expected to be non-blocking, mostly to establish toggles e.g.
			var transform_card = card_db.get_card(card_id)
			var is_tournelouse_normal_pre_exceed = performing_player.can_treat_card_as_transform(transform_card)
			if not is_tournelouse_normal_pre_exceed:
				var transform_effects = card_db.get_card_boost_effects_now_immediate(transform_card)
				for transform_effect in transform_effects:
					do_effect_if_condition_met(performing_player, card_id, transform_effect, null)
		StrikeEffects.WhenHitForceForArmor:
			if 'use_gauge_instead' in effect and effect['use_gauge_instead']:
				# Ignore if already using Block's force version.
				if performing_player.strike_stat_boosts.when_hit_force_for_armor != "force":
					performing_player.strike_stat_boosts.when_hit_force_for_armor = "gauge"
			else:
				performing_player.strike_stat_boosts.when_hit_force_for_armor = "force"
		StrikeEffects.ZeroVector:
			change_game_state(Enums.GameState.GameState_PlayerDecision)
			decision_info.clear()
			decision_info.type = Enums.DecisionType.DecisionType_ZeroVector
			decision_info.effect_type = StrikeEffects.ZeroVectorInternal
			decision_info.choice_card_id = card_id
			decision_info.bonus_effect = true
			decision_info.player = performing_player.my_id
			create_event(Enums.EventType.EventType_Boost_ZeroVector, performing_player.my_id, 0)
		StrikeEffects.ZeroVectorInternal:
			var named_id = effect['card_id']
			if named_id != -1:
				var named_card = card_db.get_card(named_id)
				# named_card is the individual card but
				# this should match "by name", so instead of using that
				# match on the display name, because Dive hits all Dives but Dust doesn't hit Spike.
				performing_player.cards_invalid_during_strike.append(named_card.definition['display_name'])
				opposing_player.cards_invalid_during_strike.append(named_card.definition['display_name'])
		StrikeEffects.ZeroVectorDialogue:
			# this exists purely for ui, no-op here
			pass
		StrikeEffects.ZsoltTransformExtra:
			# Zsolt: mark extra attack card for transform (per-extra-attack flag)
			if active_strike and active_strike.extra_attack_in_progress:
				var ea_card_name = effect.get("card_name", card_db.get_card_name(card_id))
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "will transform extra attack %s." % [_log_card_name(ea_card_name)])
				active_strike.extra_attack_data.zsolt_extra_transform = true

		StrikeEffects.EugeniaPassiveMarkUsed:
			# Eugenia normal passive: a matching card was actually revealed (not Pass),
			# so the once-per-turn chance is consumed for this turn. Choosing "Pass"
			# in the reveal choice does NOT consume the chance.
			if performing_player.deck_flag("opponent_discard_passive"):
				performing_player.eugenia_normal_passive_used_this_turn = true

		StrikeEffects.CanSealForForce, StrikeEffects.CanSealForGauge:
			# Minato's seal-for-resource ability is applied during cost payment, not here.
			pass
		StrikeEffects.MinatoOutrunThePast:
			var minato_otp_total = performing_player.discards.size() + performing_player.gauge.size()
			if minato_otp_total == 0:
				return
			if not active_strike:
				active_character_action = true
			change_game_state(Enums.GameState.GameState_PlayerDecision)
			decision_info.clear()
			decision_info.type = Enums.DecisionType.DecisionType_ChooseFromDiscard
			decision_info.player = performing_player.my_id
			decision_info.choice_card_id = card_id
			decision_info.source = "outrun_seal"
			decision_info.destination = "outrun_seal"
			decision_info.amount = 4
			decision_info.amount_min = 0
			decision_info.limitation = ""
			create_event(Enums.EventType.EventType_ChooseFromDiscard, performing_player.my_id, 0)
		StrikeEffects.MinatoOneMoreRide:
			var source = effect.get("source", "sealed")
			var limitation = effect.get("limitation", "")
			
			var target_zone = performing_player.sealed
			if source == "discard":
				target_zone = performing_player.discards
			if limitation:
				target_zone = target_zone.filter(func(card): return card.definition['boost']['boost_type'] == limitation or card.definition['type'] == limitation)
			
			if target_zone.size() > 0:
				var minato_omr_effect = {
					"effect_type": StrikeEffects.Choice,
					StrikeEffects.Choice: [
						{
							"effect_type": StrikeEffects.ChooseDiscard,
							"source": source,
							"destination": "hand",
							"amount": 1,
							"amount_min": 0,
							"limitation": limitation,
							"and": { "effect_type": StrikeEffects.SkipEndOfTurnDraw, "check_hand_size": true }
						},
						{ "effect_type": StrikeEffects.Pass }
					],
					"override_description": "One More Ride: You may return a sealed card to your hand instead of drawing at end of turn."
				}
				handle_strike_effect(-1, minato_omr_effect, performing_player)
			else:
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "One More Ride did not trigger: no cards in the %s area." % source)
		StrikeEffects.UminaPlaceHandToDreamlands:
			# Action: put a card from hand into Dreamlands (set_aside).
			if performing_player.exceeded:
				return
			var umina_ph_valid = []
			for umina_ph_c in performing_player.hand:
				if umina_ph_c.definition.get("id") == "umina_shadow_chorus":
					continue
				umina_ph_valid.append(umina_ph_c.id)
			if umina_ph_valid.size() == 0:
				return
			change_game_state(Enums.GameState.GameState_PlayerDecision)
			decision_info.clear()
			decision_info.type = Enums.DecisionType.DecisionType_CardFromHandToGauge
			decision_info.player = performing_player.my_id
			decision_info.choice_card_id = card_id
			decision_info.destination = "umina_dreamlands"
			decision_info.amount = 1
			decision_info.amount_min = 1
			decision_info.effect = {"restricted_to_card_ids": umina_ph_valid}
			create_event(Enums.EventType.EventType_CardFromHandToGauge_Choice, performing_player.my_id, 1, "", 1)
		StrikeEffects.UminaBeginTurnDreamlands:
			# Exceeded passive: look at top of deck, put into Dreamlands or discard.
			if not performing_player.exceeded:
				return
			if performing_player.deck.size() == 0:
				return
			var umina_bt_card = performing_player.deck[0]
			var umina_bt_card_name = card_db.get_card_name(umina_bt_card.id)
			var umina_bt_choices = []
			if umina_bt_card.definition.get("id") != "umina_shadow_chorus":
				umina_bt_choices.append({"effect_type": "umina_begin_turn_dreamlands_put", "card_id": umina_bt_card.id, "override_description": "Put %s into Dreamlands" % umina_bt_card_name})
			umina_bt_choices.append({"effect_type": "umina_begin_turn_dreamlands_discard", "card_id": umina_bt_card.id, "override_description": "Discard %s" % umina_bt_card_name})
			do_effect_if_condition_met(performing_player, card_id, {
				"effect_type": StrikeEffects.Choice,
				StrikeEffects.Choice: umina_bt_choices,
				"override_description": "Dreamlands: Top card is %s" % umina_bt_card_name
			}, null)
		StrikeEffects.UminaBeginTurnDreamlandsPut:
			var umina_btp_card_id = effect.get("card_id", -1)
			if umina_btp_card_id < 0 or performing_player.deck.size() == 0:
				return
			if performing_player.set_aside_cards.size() > 0:
				var umina_btp_old = performing_player.set_aside_cards[0]
				if umina_btp_old.owner_id != performing_player.my_id:
					var umina_btp_owner = _get_player(umina_btp_old.owner_id)
					umina_btp_owner.add_to_hand(umina_btp_old, true)
				else:
					performing_player.add_to_hand(umina_btp_old, not performing_player.umina_dreamlands_facedown)
				performing_player.remove_card_from_set_aside(umina_btp_old.id)
			var umina_btp_card = card_db.get_card(umina_btp_card_id)
			performing_player.remove_card_from_deck(umina_btp_card_id)
			performing_player.add_to_set_aside(umina_btp_card)
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "puts topdeck into Dreamlands.")
			create_event(Enums.EventType.EventType_AddToStored, performing_player.my_id, umina_btp_card_id)
			_umina_check_slipping_away(performing_player, umina_btp_card_id)
		StrikeEffects.UminaBeginTurnDreamlandsDiscard:
			var umina_btd_card_id = effect.get("card_id", -1)
			if umina_btd_card_id < 0 or performing_player.deck.size() == 0:
				return
			performing_player.discard([umina_btd_card_id])
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "discards topdeck.")
		StrikeEffects.UminaFlipDreamlands:
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "Dreamlands flips to its exceeded side.")
		StrikeEffects.UminaPlaceDiscardToDreamlands:
			# Terror Whispers hit: put a card from discard into Dreamlands.
			if performing_player.discards.size() == 0:
				return
			var umina_pdd_has_valid = false
			for umina_pdd_c in performing_player.discards:
				if umina_pdd_c.definition.get("id") != "umina_shadow_chorus":
					umina_pdd_has_valid = true
					break
			if not umina_pdd_has_valid:
				return
			change_game_state(Enums.GameState.GameState_PlayerDecision)
			decision_info.clear()
			decision_info.type = Enums.DecisionType.DecisionType_ChooseFromDiscard
			decision_info.player = performing_player.my_id
			decision_info.choice_card_id = card_id
			decision_info.source = "discard"
			decision_info.destination = "umina_dreamlands"
			decision_info.amount = 1
			decision_info.amount_min = 1
			decision_info.limitation = ""
			create_event(Enums.EventType.EventType_ChooseFromDiscard, performing_player.my_id, 0)
		StrikeEffects.UminaOutOfMindHit:
			# Out of Mind hit: Dreamlands card -> gauge + Power, or all hand -> gauge + draw 3.
			if performing_player.set_aside_cards.size() > 0:
				var umina_oom_card = performing_player.set_aside_cards[0]
				if umina_oom_card.id not in performing_player.umina_revealed_dreamlands_ids:
					performing_player.umina_revealed_dreamlands_ids.append(umina_oom_card.id)
					create_event(Enums.EventType.EventType_RevealCard, performing_player.my_id, umina_oom_card.id)
					_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "reveals %s from Dreamlands!" % _log_card_name(card_db.get_card_name(umina_oom_card.id)))
				var umina_oom_power = umina_oom_card.definition.get("power", 0)
				if typeof(umina_oom_power) == TYPE_STRING:
					umina_oom_power = 0
				umina_oom_power = mini(umina_oom_power, 5)
				performing_player.remove_card_from_set_aside(umina_oom_card.id)
				performing_player.add_to_gauge(umina_oom_card)
				if umina_oom_power > 0:
					performing_player.strike_stat_boosts.power += umina_oom_power
					create_event(Enums.EventType.EventType_Strike_PowerUp, performing_player.my_id, umina_oom_power)
			else:
				var umina_oom_hand_cards = performing_player.hand.duplicate()
				for umina_oom_hc in umina_oom_hand_cards:
					performing_player.remove_card_from_hand(umina_oom_hc.id, true, false)
					performing_player.add_to_gauge(umina_oom_hc)
				performing_player.draw(3)
		StrikeEffects.UminaSlippingAway:
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "Slipping Away active.")
		StrikeEffects.UminaSlippingAwayMove:
			var umina_sa_choices = [
				{"effect_type": "advance", "amount": 1},
				{"effect_type": "retreat", "amount": 1}
			]
			do_effect_if_condition_met(performing_player, card_id, {
				"effect_type": StrikeEffects.Choice,
				StrikeEffects.Choice: umina_sa_choices,
				"override_description": "Slipping Away: Move 1"
			}, null)
		StrikeEffects.UminaDarkReflections:
			do_effect_if_condition_met(performing_player, card_id, {
				"effect_type": StrikeEffects.NameCardOpponentDiscards,
				"discard_effect": { "effect_type": "umina_dark_reflections_place" }
			}, null)
		StrikeEffects.UminaDarkReflectionsPlace:
			# opposing_player just discarded a card (the named copy); move it to Dreamlands.
			var umina_pd_card = null
			if opposing_player.discards.size() > 0:
				umina_pd_card = opposing_player.discards[opposing_player.discards.size() - 1]
			elif opposing_player.sealed.size() > 0:
				umina_pd_card = opposing_player.sealed[opposing_player.sealed.size() - 1]
			if umina_pd_card == null:
				return
			_umina_make_room_in_dreamlands(performing_player)
			if umina_pd_card in opposing_player.discards:
				opposing_player.remove_card_from_discards(umina_pd_card.id)
			elif umina_pd_card in opposing_player.sealed:
				opposing_player.remove_card_from_sealed(umina_pd_card.id)
			performing_player.add_to_set_aside(umina_pd_card)
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "puts %s into Dreamlands via Dark Reflections." % _log_card_name(umina_pd_card.id))
			create_event(Enums.EventType.EventType_AddToStored, performing_player.my_id, umina_pd_card.id)
			_umina_check_slipping_away(performing_player, umina_pd_card.id)
		StrikeEffects.UminaDarkThoughtsHit:
			var umina_dt_before = opposing_player.discards.size()
			do_effect_if_condition_met(opposing_player, card_id, {
				"effect_type": StrikeEffects.DiscardRandom,
				"amount": 1
			}, null)
			var umina_dt_after = opposing_player.discards.size()
			if umina_dt_after > umina_dt_before:
				var umina_dt_new_discards = []
				for umina_dt_c in opposing_player.discards:
					var found = false
					for umina_dt_bc in opposing_player.discards.slice(0, umina_dt_before):
						if umina_dt_c.id == umina_dt_bc.id:
							found = true
							break
					if not found:
						umina_dt_new_discards.append(umina_dt_c)
				if umina_dt_new_discards.size() > 0:
					var umina_dt_discarded = umina_dt_new_discards[0]
					var umina_dt_card_name = card_db.get_card_name(umina_dt_discarded.id)
					var umina_dt_choices = []
					if umina_dt_discarded.definition.get("id") != "umina_shadow_chorus":
						umina_dt_choices.append({"effect_type": "umina_dark_thoughts_place", "card_id": umina_dt_discarded.id, "override_description": "Put %s into Dreamlands" % umina_dt_card_name})
					umina_dt_choices.append({"effect_type": StrikeEffects.Pass, "override_description": "Don't put %s into Dreamlands" % umina_dt_card_name})
					do_effect_if_condition_met(performing_player, card_id, {
						"effect_type": StrikeEffects.Choice,
						StrikeEffects.Choice: umina_dt_choices,
						"override_description": "Dark Thoughts: %s discarded" % umina_dt_card_name
					}, null)
		StrikeEffects.UminaDarkThoughtsPlace:
			var umina_dtp_id = effect.get("card_id", -1)
			if umina_dtp_id < 0:
				return
			var umina_dtp_card = null
			for umina_dtp_c in opposing_player.discards:
				if umina_dtp_c.id == umina_dtp_id:
					umina_dtp_card = umina_dtp_c
					break
			if umina_dtp_card == null:
				return
			_umina_make_room_in_dreamlands(performing_player)
			opposing_player.remove_card_from_discards(umina_dtp_id)
			performing_player.add_to_set_aside(umina_dtp_card)
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "puts discarded card into Dreamlands.")
			create_event(Enums.EventType.EventType_AddToStored, performing_player.my_id, umina_dtp_id)
			_umina_check_slipping_away(performing_player, umina_dtp_id)
		StrikeEffects.UminaShadowChorusCopy:
			if performing_player.set_aside_cards.size() == 0:
				return
			var umina_sc_copy = performing_player.set_aside_cards[0]
			if umina_sc_copy.id not in performing_player.umina_revealed_dreamlands_ids:
				performing_player.umina_revealed_dreamlands_ids.append(umina_sc_copy.id)
				create_event(Enums.EventType.EventType_RevealCard, performing_player.my_id, umina_sc_copy.id)
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "reveals %s from Dreamlands!" % _log_card_name(card_db.get_card_name(umina_sc_copy.id)))
			var umina_sc_def = umina_sc_copy.definition
			var umina_sc_card = active_strike.get_player_card(performing_player)
			if umina_sc_card != null:
				if not performing_player.umina_shadow_chorus_restore.has(umina_sc_card.id):
					performing_player.umina_shadow_chorus_restore[umina_sc_card.id] = umina_sc_card.definition.duplicate(true)
				umina_sc_card.definition = umina_sc_def.duplicate(true)
				if not performing_player.exceeded and performing_player.deck_flag("dreamlands_config", {}).get("stun_immunity"):
					performing_player.strike_stat_boosts.stun_immunity = true
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "copies %s from Dreamlands." % _log_card_name(umina_sc_copy.id))
			else:
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "Shadow Chorus has no strike card to replace.")
		StrikeEffects.UminaWhispersInTheDark:
			performing_player.draw(1)
			if performing_player.set_aside_cards.size() == 0:
				return
			var umina_witd_card = performing_player.set_aside_cards[0]
			if umina_witd_card.id not in performing_player.umina_revealed_dreamlands_ids:
				performing_player.umina_revealed_dreamlands_ids.append(umina_witd_card.id)
				create_event(Enums.EventType.EventType_RevealCard, performing_player.my_id, umina_witd_card.id)
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "reveals %s from Dreamlands!" % _log_card_name(card_db.get_card_name(umina_witd_card.id)))
			var umina_witd_boost = umina_witd_card.definition.get("boost", {})
			if umina_witd_boost.get("boost_type") == "immediate":
				var umina_witd_effects = []
				for umina_witd_ef in umina_witd_boost.get("effects", []):
					if umina_witd_ef.get("timing") == "immediate":
						umina_witd_effects.append(umina_witd_ef)
				for umina_witd_idx in range(umina_witd_effects.size()):
					do_effect_if_condition_met(performing_player, umina_witd_card.id, umina_witd_effects[umina_witd_idx], null)
					if game_state == Enums.GameState.GameState_PlayerDecision or game_over:
						# Queue the rest so they resolve after the decision instead of overwriting it.
						for umina_witd_rest_idx in range(umina_witd_effects.size() - 1, umina_witd_idx, -1):
							var umina_witd_rest = umina_witd_effects[umina_witd_rest_idx].duplicate()
							if "card_id" not in umina_witd_rest:
								umina_witd_rest["card_id"] = umina_witd_card.id
							add_queued_effect(umina_witd_rest, null, performing_player.my_id)
						break
		StrikeEffects.UminaPlaceOpponentAttackToDreamlands:
			var umina_uk_card = null
			if active_strike:
				umina_uk_card = active_strike.get_player_card(opposing_player)
			if umina_uk_card and not _attack_can_be_taken(opposing_player, umina_uk_card):
				# Face attacks belong to a persistent zone and can't be taken.
				# Any other effects chained onto this one still happen.
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "cannot place %s into Dreamlands." % _log_card_name(umina_uk_card.id))
				umina_uk_card = null
			if umina_uk_card:
				if opposing_player.umina_shadow_chorus_restore.has(umina_uk_card.id):
					umina_uk_card.definition = opposing_player.umina_shadow_chorus_restore[umina_uk_card.id].duplicate(true)
					opposing_player.umina_shadow_chorus_restore.erase(umina_uk_card.id)
				change_stats_when_attack_leaves_play(opposing_player)
				_umina_make_room_in_dreamlands(performing_player)
				active_strike.cards_in_play.erase(umina_uk_card)
				performing_player.add_to_set_aside(umina_uk_card)
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "places the opponent's attack %s into Dreamlands." % _log_card_name(umina_uk_card.id))
				create_event(Enums.EventType.EventType_AddToStored, performing_player.my_id, umina_uk_card.id)
				_umina_check_slipping_away(performing_player, umina_uk_card.id)
		StrikeEffects.UminaDreamTellingPower:
			if performing_player.set_aside_cards.size() > 0:
				var umina_dtl_card = performing_player.set_aside_cards[0]
				var umina_dtl_power = umina_dtl_card.definition.get("power", 0)
				if typeof(umina_dtl_power) == TYPE_STRING:
					umina_dtl_power = 0
				umina_dtl_power = mini(umina_dtl_power, 5)
				if umina_dtl_power > 0:
					performing_player.strike_stat_boosts.power += umina_dtl_power
					create_event(Enums.EventType.EventType_Strike_PowerUp, performing_player.my_id, umina_dtl_power)
		StrikeEffects.UminaCallOfDreamlandsHit:
			performing_player.reveal_hand()
			opposing_player.reveal_hand()
			var umina_cod_count = 0
			for umina_cod_card in performing_player.hand:
				if umina_cod_card.definition.get("type") in ["special", "ultra"]:
					umina_cod_count += 1
			for umina_cod_card in opposing_player.hand:
				if umina_cod_card.definition.get("type") in ["special", "ultra"]:
					umina_cod_count += 1
			if umina_cod_count > 0:
				performing_player.strike_stat_boosts.power += umina_cod_count
				create_event(Enums.EventType.EventType_Strike_PowerUp, performing_player.my_id, umina_cod_count)
		StrikeEffects.UminaSpiralingDescent:
			if performing_player.has_transform("umina_call_of_the_dreamlands"):
				return
			if performing_player.set_aside_cards.size() > 0:
				var umina_sd_card = performing_player.set_aside_cards[0]
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "Spiraling Descent: copies of %s are invalid for opponent." % _log_card_name(umina_sd_card.id))
		StrikeEffects.UminaSleeperWakes:
			performing_player.umina_dreamlands_facedown = true
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "Dreamlands cards will enter face-down.")
		StrikeEffects.UminaSealDreamlandsForTriggers:
			if performing_player.set_aside_cards.size() == 0:
				return
			var umina_sdt_card = performing_player.set_aside_cards[0]
			var umina_sdt_card_name = card_db.get_card_name(umina_sdt_card.id)
			do_effect_if_condition_met(performing_player, -1, {
				"effect_type": StrikeEffects.Choice,
				StrikeEffects.Choice: [
					{
						"effect_type": "umina_do_seal_dreamlands",
						"card_id": umina_sdt_card.id,
						"override_description": "Seal %s to add its effects" % umina_sdt_card_name
					},
					{ "effect_type": "pass", "override_description": "Don't seal" }
				],
				"override_description": "Seal Dreamlands card for attack triggers?"
			}, null)
		StrikeEffects.UminaDoSealDreamlands:
			var umina_seal_card_id = effect.get("card_id", -1)
			if umina_seal_card_id < 0 or not performing_player.is_card_in_set_aside(umina_seal_card_id):
				return
			do_seal_effect(performing_player, umina_seal_card_id, "set_aside")
			add_attack_triggers(performing_player, [umina_seal_card_id], true)
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "seals Dreamlands card to add its effects to the attack!")
		StrikeEffects.SyrusReturnToHandUntil7:
			var syrus_target_hand = 7
			var syrus_needed = syrus_target_hand - performing_player.hand.size()
			if syrus_needed > 0:
				var syrus_discard_cards = performing_player.discards.duplicate()
				shuffle_array(syrus_discard_cards)
				var syrus_to_move = mini(syrus_needed, syrus_discard_cards.size())
				for syrus_i in range(syrus_to_move):
					var syrus_card = syrus_discard_cards[syrus_i]
					performing_player.remove_card_from_discards(syrus_card.id)
					performing_player.add_to_hand(syrus_card, true)
					_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "returns %s from discards to hand." % _log_card_name(card_db.get_card_name(syrus_card.id)))
			do_effect_if_condition_met(performing_player, card_id, { "effect_type": StrikeEffects.ShuffleDiscardInPlace }, null)
		StrikeEffects.SyrusDredgeFuryKeepChoice:
			var syrus_dfk_ids = performing_player.syrus_dredge_fury_spent_ids
			if syrus_dfk_ids.is_empty():
				return
			if syrus_dfk_ids.size() == 1:
				var syrus_dfk_id = syrus_dfk_ids[0]
				if performing_player.is_card_in_discards(syrus_dfk_id):
					var syrus_dfk_card = card_db.get_card(syrus_dfk_id)
					performing_player.remove_card_from_discards(syrus_dfk_id)
					performing_player.add_to_hand(syrus_dfk_card, true)
					_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "returns %s from discards to hand." % _log_card_name(card_db.get_card_name(syrus_dfk_id)))
				return
			var syrus_dfk_choices = []
			for syrus_dfk_id in syrus_dfk_ids:
				syrus_dfk_choices.append({
					"_choice_text": "Keep %s" % card_db.get_card_name(syrus_dfk_id),
					"effect_type": "syrus_dredge_fury_retrieve",
					"card_id": syrus_dfk_id
				})
			do_effect_if_condition_met(performing_player, card_id, {
				"effect_type": StrikeEffects.Choice,
				StrikeEffects.Choice: syrus_dfk_choices,
				"override_description": "Choose one spent Gauge to add to hand"
			}, null)
		StrikeEffects.SyrusDredgeFuryRetrieve:
			var syrus_ret_id = effect.get("card_id", -1)
			if syrus_ret_id == -1 or not performing_player.is_card_in_discards(syrus_ret_id):
				return
			var syrus_ret_card = card_db.get_card(syrus_ret_id)
			performing_player.remove_card_from_discards(syrus_ret_id)
			performing_player.add_to_hand(syrus_ret_card, true)
			_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "returns %s from discards to hand." % _log_card_name(card_db.get_card_name(syrus_ret_id)))
		StrikeEffects.SyrusRecklessGreed:
			if performing_player.syrus_reckless_greed_used:
				return
			var syrus_rg_boosts = performing_player.get_boosts(true)
			if syrus_rg_boosts.is_empty():
				return
			var syrus_rg_choices = []
			for syrus_rg_b in syrus_rg_boosts:
				syrus_rg_choices.append({
					"effect_type": "syrus_reckless_greed_strike",
					"boost_id": syrus_rg_b.id,
					"_choice_text": "Discard %s & Strike" % card_db.get_card_name(syrus_rg_b.id)
				})
			syrus_rg_choices.append({"effect_type": StrikeEffects.Pass, "_choice_text": "Pass"})
			do_effect_if_condition_met(performing_player, card_id, {
				"effect_type": StrikeEffects.Choice,
				StrikeEffects.Choice: syrus_rg_choices,
				"override_description": "Discard a Boost from play to Strike"
			}, null)
		StrikeEffects.SyrusRecklessGreedStrike:
			var syrus_rgs_id = effect.get("boost_id", -1)
			if syrus_rgs_id == -1:
				return
			var syrus_rgs_card = card_db.get_card(syrus_rgs_id)
			if syrus_rgs_card == null or not performing_player.is_card_in_continuous_boosts(syrus_rgs_id):
				return
			performing_player.remove_from_continuous_boosts(syrus_rgs_card)
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "discards %s and immediately strikes!" % _log_card_name(card_db.get_card_name(syrus_rgs_id)))
			performing_player.syrus_reckless_greed_used = true
			do_effect_if_condition_met(performing_player, card_id, {"effect_type": StrikeEffects.Strike}, null)

		StrikeEffects.PookyGamblingReveal:
			# Gambling? I'm In! reveal: move attack card into continuous boosts and
			# replace it with a Wild Swing (which may chain into another gambling card).
			var pooky_gr_card = active_strike.get_player_card(performing_player)
			if pooky_gr_card == null:
				return
			performing_player.invalid_card_moved_elsewhere = true
			active_strike.cards_in_play.erase(pooky_gr_card)
			performing_player.add_to_continuous_boosts(pooky_gr_card)
			# Extend ability bonuses to normal attacks for the rest of this strike.
			performing_player.strike_stat_boosts.pooky_normals_get_bonus = true
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "reveals Gambling? I'm In! and replaces it with a Wild Swing!")
			performing_player.wild_strike(true)
			var pooky_replacement_card = active_strike.get_player_card(performing_player)
			if pooky_replacement_card != null:
				for replacement_effect in get_all_effects_for_timing("on_strike_reveal", performing_player, pooky_replacement_card):
					add_remaining_effect(replacement_effect)
		StrikeEffects.PookySetZolsTarget:
			# Zol's Recipe force-for-effect overall effect: mark this card for conversion.
			var pooky_zst_card_id = effect.get("card_id", card_id)
			if pooky_zst_card_id != -1:
				performing_player.pooky_zols_target_id = pooky_zst_card_id
				_append_log_full(Enums.LogType.LogType_Effect, performing_player, "Zol's Secret Recipe marks the card for conversion.")

		_:
			assert(false, "ERROR: Unhandled effect type: %s" % effect['effect_type'])

	if "and" in effect and effect['and'] and not and_handled_elsewhere:
		var and_effect = effect['and'].duplicate()
		var currently_set_card_id = and_effect.get("card_id", -1)
		# If currently_set_card_id is a string or something besides -1, then don't bother setting it.
		# Godot requires you check for the type of the variable before comparing it to -1.
		if typeof(currently_set_card_id) == TYPE_INT and currently_set_card_id == -1:
			and_effect["card_id"] = card_id
		# Used to chain results of a self_discard_choose effect
		if effect.get('pass_discards_to_and', false):
			and_effect["discarded_card_ids"] = effect["discarded_card_ids"]
		if '_source_player_id' in effect and '_source_player_id' not in and_effect:
			and_effect['_source_player_id'] = effect['_source_player_id']
			
		if game_state == Enums.GameState.GameState_PlayerDecision:
			add_queued_effect(and_effect, local_conditions, performing_player.my_id)
		else:
			var saved_source = _last_effect_source_player_id
			do_effect_if_condition_met(performing_player, card_id, and_effect, local_conditions)
			_last_effect_source_player_id = saved_source

func change_stats_when_attack_leaves_play(performing_player : Player):
	# Set total power and speed to invalid (0).
	# Set range to invalid - NOTE! If a buddy character can remove attacks, check all buddy range check functions.
	# Lose printed armor/guard values but keep boosts/powerups.
	# Lose focus ignore push/pull.
	# Lose block when_hit_force_for_armor
	var card = active_strike.get_player_card(performing_player)

	# Invalid stats.
	performing_player.strike_stat_boosts.overwrite_total_power = true
	performing_player.strike_stat_boosts.overwritten_total_power = 0
	performing_player.strike_stat_boosts.overwrite_total_speed = true
	performing_player.strike_stat_boosts.overwritten_total_speed = 0
	performing_player.strike_stat_boosts.overwrite_range_to_invalid = true

	# Remove printed stats by subtracting from bonuses.
	performing_player.strike_stat_boosts.armor -= get_card_stat(performing_player, card, "armor")
	performing_player.strike_stat_boosts.guard -= get_card_stat(performing_player, card, "guard")

	# Assumption! No character that currently has attacks returning to play can gain
	# the focus or block passives twice from a boost and a card somehow.
	# You would also lose ignore armor/guard but that shouldn't matter.
	performing_player.strike_stat_boosts.ignore_push_and_pull = false
	performing_player.strike_stat_boosts.when_hit_force_for_armor = ""

	# This currently assumes that this would always from the played attack
	performing_player.strike_stat_boosts.higher_speed_misses = false

	# For Platinum, she can remove an attack in the After step that also has an After effect
	# still in remaining effects.
	# Try to find any of this card effects at this timing still in remaining effects and remove them.
	var current_timing = get_current_strike_timing()
	var card_effects = card_db.get_card_effects_at_timing(card, current_timing)
	for effect in active_strike.remaining_effect_list:
		if effect in card_effects:
			active_strike.remaining_effect_list.erase(effect)

	# If a character that can do this has Cleanup effects on the strike,
	# this needs to be added here somehow as well.

func handle_place_buddy_at_range(performing_player : Player, card_id, effect):
	# The player can place on either side within min/max range.
	var range_min = effect['range_min']
	var range_max = effect['range_max']
	decision_info.choice = []
	decision_info.limitation = []
	for i in range(Enums.MinArenaLocation, Enums.MaxArenaLocation + 1):
		var range_origin = performing_player.get_closest_occupied_space_to(i)
		var distance = abs(range_origin - i)
		if distance >= range_min and distance <= range_max:
			decision_info.limitation.append(i)
			var buddy_id = ""
			if 'buddy_id' in effect:
				buddy_id = effect['buddy_id']
			var choice = {
				"effect_type": StrikeEffects.PlaceBuddyIntoSpace,
				"buddy_id": buddy_id,
				"amount": i
			}
			if 'then_place_other_buddy' in effect and effect['then_place_other_buddy']:
				var other_buddy_id = ""
				if 'other_buddy_id' in effect:
					other_buddy_id = effect['other_buddy_id']
				choice['place_other_buddy_effect'] = {
					"effect_type": StrikeEffects.PlaceBuddyAtRange,
					"buddy_id": other_buddy_id,
					"buddy_name": effect['other_buddy_name'],
					"range_min": range_min,
					"range_max": range_max
				}
			decision_info.choice.append(choice)
	if decision_info.limitation.size() > 0:
		decision_info.type = Enums.DecisionType.DecisionType_ChooseArenaLocationForEffect
		decision_info.player = performing_player.my_id
		decision_info.choice_card_id = card_id
		decision_info.effect_type = StrikeEffects.PlaceBuddyIntoSpace
		decision_info.source = effect['buddy_name']
		change_game_state(Enums.GameState.GameState_PlayerDecision)
		create_event(Enums.EventType.EventType_ChooseArenaLocationForEffect, performing_player.my_id, 0)

func do_seal_effect(performing_player : Player, card_id : int, source : String, silent : bool = false):
	var seal_effect = {
		"effect_type": StrikeEffects.SealCardInternal,
		"seal_card_id": card_id,
		"source": source,
		"silent": silent
	}
	handle_strike_effect(-1, seal_effect, performing_player)

func handle_player_draw_or_discard_to_effect(performing_player : Player, card_id, effect):
	var target_hand_size = effect['amount']
	if str(target_hand_size) == 'other_player_hand_size':
		var other_player = _get_player(get_other_player(performing_player.my_id))
		target_hand_size = other_player.hand.size()
	var hand_size = performing_player.hand.size()
	if hand_size < target_hand_size:
		var amount_to_draw = target_hand_size - hand_size
		performing_player.draw(amount_to_draw)
		_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "draws %s card(s) to reach a hand size of %s." % [amount_to_draw, target_hand_size])
		if 'per_draw_effect' in effect and amount_to_draw > 0:
			var per_draw_effect = effect['per_draw_effect'].duplicate()
			per_draw_effect['amount'] = amount_to_draw * per_draw_effect['amount']
			handle_strike_effect(card_id, per_draw_effect, performing_player)
	elif hand_size > target_hand_size:
		var amount_to_discard = hand_size - target_hand_size
		var discard_effect = {}
		if effect.get('random_discard', false):
			discard_effect = {
				"effect_type": StrikeEffects.DiscardRandom,
				"amount": amount_to_discard
			}
		else:
			discard_effect = {
				"effect_type": StrikeEffects.SelfDiscardChoose,
				"amount": amount_to_discard
			}
		# Carry the effect source for passive triggers (e.g. Eugenia Wonderland)
		# so _on_player_discard sees the original source, not the intermediate
		# performing_player (who executes the discard, not who caused it).
		discard_effect['_source_player_id'] = _last_effect_source_player_id
		if 'and' in effect:
			discard_effect['discard_effect'] = effect['and']
		_append_log_full(Enums.LogType.LogType_Effect, performing_player, "must discard %s card(s) to reach a hand size of %s." % [amount_to_discard, target_hand_size])
		handle_strike_effect(card_id, discard_effect, performing_player)
	else:
		pass

func get_card_stat(check_player : Player, card : GameCard, stat : String) -> int:
	if stat == 'power' and check_player.strike_stat_boosts.overwrite_printed_power:
		return check_player.strike_stat_boosts.overwritten_printed_power

	var value = card.definition[stat]
	if str(value) == "X":
		if active_strike:
			return check_player.strike_stat_boosts.strike_x
		else:
			assert(false, "ERROR: No support for interpreting X outside of strikes")
	elif str(value) == "CARDS_IN_HAND":
		value = check_player.hand.size()
	elif str(value) == "CARDS_IN_HAND_MAX_7":
		value = min(check_player.hand.size(), 7)
	elif str(value) == "TOTAL_POWER":
		assert(stat != 'power')
		value = get_total_power(check_player, false, card)
	elif str(value) == "RANGE_TO_OPPONENT":
		value = check_player.distance_to_opponent()
	elif str(value) == "INCLUDE_OPPONENT_IF_MOVED_PAST":
		value = -1
		# NOTE: This probably isn't necessary for any mechanics as the card that uses this
		# does the effect range_includes_if_moved_past.
		# However, this will be slightly wrong if someone has a +range boost of any kind.
		# If a character can do that and also cares about range, then worry about that then.
		if active_strike and check_player.strike_stat_boosts.range_includes_opponent:
			value = check_player.distance_to_opponent()

	var stat_limit = value
	if stat == 'speed' and 'max_base_speed' in card.definition:
		stat_limit = card.definition['max_base_speed']
	if stat == 'power' and 'max_base_power' in card.definition:
		stat_limit = card.definition['max_base_power']
	value = min(value, stat_limit)
	return value

func get_striking_card_ids_for_player(check_player : Player) -> Array:
	var card_ids = []
	if active_strike:
		if active_strike.initiator == check_player:
			if active_strike.initiator_card:
				card_ids.append(active_strike.initiator_card.definition['id'])
			if active_strike.initiator_ex_card:
				card_ids.append(active_strike.initiator_ex_card.definition['id'])
		elif active_strike.defender == check_player:
			if active_strike.defender_card:
				card_ids.append(active_strike.defender_card.definition['id'])
			if active_strike.defender_ex_card:
				card_ids.append(active_strike.defender_ex_card.definition['id'])
	return card_ids

func add_attack_triggers(performing_player : Player, card_ids : Array, set_character_effect : bool = false, include_passive : bool = false):
	for card_id in card_ids:
		var card = card_db.get_card(card_id)
		var card_name = card_db.get_card_name(card.id)
		
		
		var effect_list = []
		if include_passive:
			effect_list = card['definition']['effects']
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "will add all effects of %s to their attack!" % _log_card_name(card_name))
		else:
			for timing in ["before", "hit", "after"]:
				for card_effect in card_db.get_card_effects_at_timing(card, timing):
					effect_list.append(card_effect)
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "will add the before/hit/after effects of %s to their attack!" % _log_card_name(card_name))
			
		for card_effect in effect_list:
			var added_effect = {
				"effect_type": StrikeEffects.AddAttackEffect,
				"added_effect": card_effect.duplicate()
			}

			if set_character_effect:
				added_effect['character_effect'] = true
			handle_strike_effect(-1, added_effect, performing_player)

func duplicate_attack_triggers(performing_player : Player, amount : int):
	var card = active_strike.get_player_card(performing_player)

	var effects = []
	for timing in ["before", "hit", "after"]:
		effects += get_all_effects_for_timing(timing, performing_player, card)
	for i in range(amount):
		performing_player.strike_stat_boosts.added_attack_effects += effects

func get_boost_effects_at_timing(timing_name : String, performing_player : Player):
	var effects = []
	for boost_card in performing_player.get_continuous_boosts_and_transforms():
		# Renea: skip facedown continuous boosts (effects not active until revealed).
		# Other characters (e.g. Syrus, Luciya) keep facedown boost effects active.
		if performing_player.deck_flag("facedown_boosts_delay_effects") and boost_card.definition['boost'].get("facedown", false):
			continue
		for effect in boost_card.definition['boost']['effects']:
			if effect['timing'] == timing_name:
				if timing_name == "during_strike" and effect.get('dynamic', false):
					# Dynamic effects are applied/reverted continuously instead of once.
					continue
				var effect_with_id = effect.duplicate(true)
				effect_with_id['card_id'] = boost_card.id
				effects.append(effect_with_id)
	return effects

func get_all_effects_for_timing(
	timing_name : String,
	performing_player : Player,
	card : GameCard,
	ignore_condition : bool = true,
	only_card_and_bonus_effects : bool = false
) -> Array:
	var card_effects = []
	var card_id = -1
	var duplicate_card_effects = 0
	if performing_player.strike_stat_boosts.repeat_printed_triggers_on_ex_attack and active_strike.will_be_ex(performing_player):
		if timing_name in ["before", "hit", "after"]:
			duplicate_card_effects = performing_player.strike_stat_boosts.repeat_printed_triggers_on_ex_attack
	if card:
		card_id = card.id
		card_effects = card_db.get_card_effects_at_timing(card, timing_name)
		if duplicate_card_effects:
			for i in range(duplicate_card_effects):
				card_effects += card_db.get_card_effects_at_timing(card, timing_name)
		for effect in card_effects:
			effect['card_id'] = card_id
	var boost_effects = get_boost_effects_at_timing(timing_name, performing_player)
	var character_effects = performing_player.get_character_effects_at_timing(timing_name)
	for effect in character_effects:
		effect['card_id'] = card_id
	var bonus_effects = performing_player.get_bonus_effects_at_timing(timing_name)

	var both_players_boost_effects = []
	both_players_boost_effects += get_boost_effects_at_timing("both_players_" + timing_name, performing_player)
	var other_player = _get_player(get_other_player(performing_player.my_id))
	both_players_boost_effects += get_boost_effects_at_timing("both_players_" + timing_name, other_player)

	# Check for opponent-given effects
	var opponent_given_effects = other_player.get_character_effects_at_timing("opponent_" + timing_name)
	opponent_given_effects += get_boost_effects_at_timing("opponent_" + timing_name, other_player)

	var all_effects = []
	for effect in card_effects:
		if ignore_condition or is_effect_condition_met(performing_player, effect, null):
			all_effects.append(effect)
		elif 'negative_condition_effect' in effect:
			all_effects.append(effect['negative_condition_effect'])
	if not only_card_and_bonus_effects:
		for effect in boost_effects:
			if ignore_condition or is_effect_condition_met(performing_player, effect, null):
				all_effects.append(effect)
			elif 'negative_condition_effect' in effect:
				all_effects.append(effect['negative_condition_effect'])
		for effect in both_players_boost_effects:
			if ignore_condition or is_effect_condition_met(performing_player, effect, null):
				all_effects.append(effect)
			elif 'negative_condition_effect' in effect:
				all_effects.append(effect['negative_condition_effect'])
		for effect in character_effects:
			if ignore_condition or is_effect_condition_met(performing_player, effect, null):
				all_effects.append(effect)
			elif 'negative_condition_effect' in effect:
				all_effects.append(effect['negative_condition_effect'])
	for effect in opponent_given_effects:
		if ignore_condition or is_effect_condition_met(performing_player, effect, null):
			all_effects.append(effect)
		elif 'negative_condition_effect' in effect:
			all_effects.append(effect['negative_condition_effect'])
	for effect in bonus_effects:
		if ignore_condition or is_effect_condition_met(performing_player, effect, null):
			all_effects.append(effect)
		elif 'negative_condition_effect' in effect:
			all_effects.append(effect['negative_condition_effect'])

	for effect in all_effects:
		if not 'card_id' in effect:
			effect['card_id'] = card_id
		if 'negative_condition_effect' in effect:
			effect['negative_condition_effect']['card_id'] = card_id
	return all_effects

func get_remaining_effect_count():
	if active_strike.extra_attack_in_progress:
		return active_strike.extra_attack_data.extra_attack_remaining_effects.size()
	else:
		return active_strike.remaining_effect_list.size()

func add_remaining_effect(effect):
	if active_strike.extra_attack_in_progress:
		active_strike.extra_attack_data.extra_attack_remaining_effects.append(effect)
	else:
		active_strike.remaining_effect_list.append(effect)

func erase_remaining_effect(effect):
	if active_strike.extra_attack_in_progress:
		active_strike.extra_attack_data.extra_attack_remaining_effects.erase(effect)
	else:
		active_strike.remaining_effect_list.erase(effect)

func remove_remaining_effect(effect, card_id):
	# Remaining effects only exist while a strike is resolving. Revert paths can
	# run outside one (for example when a boost is cleaned up after the strike
	# has already ended), so bail out rather than dereferencing a null strike.
	if not active_strike:
		return

	# This function is not intended to be called from extra attacks.
	assert(not active_strike.extra_attack_in_progress)
	if active_strike.extra_attack_in_progress:
		printlog("ERROR: Unexpected call during extra attacks.")
		return

	var base_effect = get_base_remaining_effect(effect)
	if active_strike and 'timing' in base_effect:
		for remaining_effect in active_strike.remaining_effect_list:
			if remaining_effect.get('timing', "") == base_effect['timing'] and remaining_effect.get('card_id', -1) == card_id:
				active_strike.remaining_effect_list.erase(remaining_effect)
				break

func get_base_remaining_effect(effect):
	var remaining_effect_list = active_strike.remaining_effect_list
	if active_strike.extra_attack_in_progress:
		remaining_effect_list = active_strike.extra_attack_data.extra_attack_remaining_effects

	# Gets the base effect in the active strike's remaining effect list
	if 'is_negative_effect' in effect and effect['is_negative_effect']:
		# Find the actual effect this goes with, to avoid revealing condition outcomes early
		for remaining_effect in remaining_effect_list:
			if 'negative_condition_effect' in remaining_effect:
				if remaining_effect['negative_condition_effect'] == effect:
					return remaining_effect
	return effect

func sort_next_remaining_effects_to_choose(performing_player : Player):
	var remaining_effects = active_strike.remaining_effect_list
	if active_strike.extra_attack_in_progress:
		remaining_effects = active_strike.extra_attack_data.extra_attack_remaining_effects

	var effects_to_choose = {
		"condition_met": [],
		"condition_unmet": []
	}
	for effect in remaining_effects:
		if is_effect_condition_met(performing_player, effect, null):
			effects_to_choose["condition_met"].append(effect)
		elif 'negative_condition_effect' in effect and is_effect_condition_met(performing_player, effect['negative_condition_effect'], null):
			effects_to_choose["condition_met"].append(effect['negative_condition_effect'])
		else:
			# Should only be here if there was an effect that wasn't met
			assert("condition" in effect)
			if effect["condition"] not in StrikeStaticConditions:
				effects_to_choose["condition_unmet"].append(effect)
	return effects_to_choose

func reset_remaining_effects():
	if active_strike.extra_attack_in_progress:
		active_strike.extra_attack_data.extra_attack_remaining_effects = []
	else:
		active_strike.remaining_effect_list = []

func get_first_remaining_effect():
	if active_strike.extra_attack_in_progress:
		return active_strike.extra_attack_data.extra_attack_remaining_effects[0]
	else:
		return active_strike.remaining_effect_list[0]

func do_remaining_effects(performing_player : Player, next_state):

	while (active_strike.queued_stop_on_space_boosts or get_remaining_effect_count() > 0) and not game_state == Enums.GameState.GameState_PlayerDecision:
		# Before normal effect handling, proccess boosts whose spaces have just been entered
		if active_strike.queued_stop_on_space_boosts:
			var entered_boost_id = active_strike.queued_stop_on_space_boosts.pop_front()
			var entered_boost_card = card_db.get_card(entered_boost_id)
			var owning_player = _get_player(entered_boost_card.owner_id)
			var effect = entered_boost_card.definition['boost']['stop_on_space_effect']

			do_effect_if_condition_met(owning_player, entered_boost_id, effect, null)
			if game_state == Enums.GameState.GameState_PlayerDecision:
				break

		elif get_remaining_effect_count() > 1:
			# Check to see if any of these effects actually have their condition met (or have a negative condition).
			# If more than 1, send only those choices to the player.
			# If only 1 does, remove it from the list and do it immediately.
			# If none do, this is over, clear out the list.
			var effects_to_choose = sort_next_remaining_effects_to_choose(performing_player)
			var condition_met_effects = effects_to_choose["condition_met"]
			var condition_unmet_effects = effects_to_choose["condition_unmet"]

			# Check if any of these effects want to be resolved immediately
			# If so, just pick the first one.
			# This is done to reduce unnecessary choice dialogs for the user (ie. exceed Hazama).
			if condition_met_effects.size() + condition_unmet_effects.size() > 1:
				for effect in condition_met_effects + condition_unmet_effects:
					if 'resolve_before_simultaneous_effects' in effect and effect['resolve_before_simultaneous_effects']:
						condition_met_effects = [effect]
						condition_unmet_effects = []
						break

			# See if at least one effect can be resolved, potentially satisfying another's condition
			if condition_met_effects and condition_met_effects.size() + condition_unmet_effects.size() > 1:
				# Send choice to player
				change_game_state(Enums.GameState.GameState_PlayerDecision)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_ChooseSimultaneousEffect
				decision_info.player = performing_player.my_id
				decision_info.choice = []
				decision_info.limitation = []
				for effect in condition_met_effects:
					decision_info.choice.append(get_base_remaining_effect(effect))
					decision_info.limitation.append(true)
				for effect in condition_unmet_effects:
					decision_info.choice.append(get_base_remaining_effect(effect))
					decision_info.limitation.append(false)
				create_event(Enums.EventType.EventType_Strike_EffectChoice, performing_player.my_id, 0, "EffectOrder")
				break
			elif condition_met_effects.size() == 1:
				# Use the base effect to account for negative effects.
				var effect = get_base_remaining_effect(condition_met_effects[0])
				erase_remaining_effect(effect)
				do_effect_if_condition_met(performing_player, effect['card_id'], effect, null)

				if game_state == Enums.GameState.GameState_PlayerDecision:
					break
			else:
				# No more effects have their conditions met.
				reset_remaining_effects()
		else:
			# Only 1 effect in the list, do it.
			var effect = get_first_remaining_effect()
			reset_remaining_effects()
			do_effect_if_condition_met(performing_player, effect['card_id'], effect, null)

			if game_state == Enums.GameState.GameState_PlayerDecision:
				break
		if game_over:
			return

	if not active_strike.queued_stop_on_space_boosts and get_remaining_effect_count() == 0 and not game_state == Enums.GameState.GameState_PlayerDecision:
		active_strike.effects_resolved_in_timing = 0
		# Zsolt awaken: trigger after all after effects
		if next_state in [StrikeState.StrikeState_Card2_Activation, StrikeState.StrikeState_Cleanup] \
				and performing_player.deck_flag("exceed_extra_attack_limit", 0) > 0 and performing_player.exceeded:
			var is_hit = (performing_player == active_strike.get_player(1) and active_strike.player1_hit) \
					or (performing_player == active_strike.get_player(2) and active_strike.player2_hit)
			if is_hit and performing_player.zsolt_extra_attack_count < 2 and not performing_player.zsolt_awaken_offered \
					and (performing_player.zsolt_extra_attack_count == 0 or active_strike.extra_attack_data.extra_attack_hit):
				var awaken_effect = {
					"effect_type": StrikeEffects.ForceForEffect,
					"is_zsolt_awaken": true,
					"overall_effect": null,
					"force_max": 1,
					"per_force_effect": {
						"effect_type": StrikeEffects.PlayAttackFromHand,
						"is_zsolt_awaken": true,
						"override_description": "execute an attack from your hand"
					}
				}
				handle_strike_effect(-1, awaken_effect, performing_player)
				# Only prevent state advancement if a decision was actually shown
				if game_state == Enums.GameState.GameState_PlayerDecision:
					return
		if active_strike.extra_attack_in_progress:
			active_strike.extra_attack_data.extra_attack_state = next_state
		else:
			active_strike.strike_state = next_state

func do_remaining_overdrive(performing_player : Player):
	change_game_state(Enums.GameState.GameState_Boost_Processing)
	while remaining_overdrive_effects.size() > 0:
		var effect = remaining_overdrive_effects[0]
		remaining_overdrive_effects.erase(effect)
		do_effect_if_condition_met(performing_player, -1, effect, null)
		if game_state == Enums.GameState.GameState_PlayerDecision:
			# Player has a decision to make, so stop mid-effect resolve.
			break

	if game_state != Enums.GameState.GameState_PlayerDecision:
		# Overdrive Cleanup
		if active_overdrive_boost_top_discard_on_cleanup:
			active_overdrive_boost_top_discard_on_cleanup = false
			# Assumption! The top discarded card is a continuous boost and
			# that boost has NO choices or decisions, it just goes into play.
			# do_boost will complete all the way through boost resolution.
			# Also, this boost has no cost.
			var card = performing_player.get_top_discard_card()
			# Put the card in the hand so do_boost has easy access.
			performing_player.move_card_from_discard_to_hand(card.id)

			# Prep gamestate so we can boost.
			change_game_state(Enums.GameState.GameState_PlayerDecision)
			decision_info.type = Enums.DecisionType.DecisionType_BoostNow
			do_boost(performing_player, card.id, [])
			if active_boost:
				# The boost paused on a decision (e.g. the opponent countering it).
				# Overdrive cleanup resumes from boost_play_cleanup once it finishes.
				overdrive_boost_paused = true
				return

		# Very explicitly don't unset active_overdrive until after do_boost, so boost knows we're in overdrive doing this.
		# Also, there should be no decisions so we're good to advance the turn.
		active_overdrive = false
		start_begin_turn()

func add_queued_effect(effect : Dictionary, local_conditions : LocalStrikeConditions = null, performing_player_id : int = -1):
	var new_chain = {
		"effect": effect,
		"chain": queued_effect_chain,
		"local_conditions": local_conditions,
		"performing_player_id": performing_player_id
	}
	queued_effect_chain = new_chain

func add_queued_effects(effects : Array):
	for i in range(len(effects) - 1, -1, -1):
		var effect = effects[i]
		add_queued_effect(effect)

func do_queued_effects(performing_player : Player):
	if game_state not in [
		Enums.GameState.GameState_WaitForStrike,
		Enums.GameState.GameState_Strike_Opponent_Set_First,
		Enums.GameState.GameState_Strike_Opponent_Response
	]:
		if active_strike:
			change_game_state(Enums.GameState.GameState_Strike_Processing)
		else:
			change_game_state(Enums.GameState.GameState_Boost_Processing)

	while queued_effect_chain["effect"]:
		var effect = queued_effect_chain["effect"]
		var chain = queued_effect_chain["chain"]
		var local_conditions = queued_effect_chain["local_conditions"]
		var effect_player_id = queued_effect_chain.get("performing_player_id", -1)

		var after_resolution = false
		if 'after_resolution' in effect:
			after_resolution = effect['after_resolution']
		if after_resolution and resolving_boost_before_queue:
			break

		if chain:
			queued_effect_chain = chain
		else:
			queued_effect_chain["effect"] = null

		var card_id = effect.get("card_id", -1)
		var effect_player = performing_player if effect_player_id == -1 else _get_player(effect_player_id)
		do_effect_if_condition_met(effect_player, card_id, effect, local_conditions)
		if game_state == Enums.GameState.GameState_PlayerDecision or game_over:
			# Player has a decision to make, so stop mid-effect resolve.
			break

func do_set_strike_x(performing_player : Player, source : String, extra_info):

	var value = 0
	match source:
		"amount_or_cards_left_in_deck":
			var amount = min(extra_info, performing_player.deck.size())
			value = amount
		"random_gauge_power":
			if len(performing_player.gauge) > 0:
				var random_gauge_idx = get_random_int() % len(performing_player.gauge)
				var card = performing_player.gauge[random_gauge_idx]
				var power = get_card_stat(performing_player, card, 'power')
				value = max(power, 0)
				var card_name = card_db.get_card_name(card.id)
				_append_log_full(Enums.LogType.LogType_Strike, performing_player, "'s X for this strike is set to the power of %s in gauge, %s." % [_log_card_name(card_name), value])
				create_event(Enums.EventType.EventType_RevealRandomGauge, performing_player.my_id, card.id)
			else:
				_append_log_full(Enums.LogType.LogType_Strike, performing_player, "has no cards in gauge, so X is set to 0.")
		"top_discard_power":
			if len(performing_player.discards) > 0:
				var card = performing_player.get_top_discard_card()
				var power = get_card_stat(performing_player, card, 'power')
				value = max(power, 0)
				var card_name = card_db.get_card_name(card.id)
				_append_log_full(Enums.LogType.LogType_Strike, performing_player, "'s X for this strike is set to the power of %s on top of discards, %s." % [_log_card_name(card_name), value])
			else:
				_append_log_full(Enums.LogType.LogType_Strike, performing_player, "has no discards, so X is set to 0.")
		"top_deck_power":
			if len(performing_player.deck) > 0:
				var card = performing_player.get_top_deck_card()
				var power = get_card_stat(performing_player, card, 'power')
				value = max(power, 0)
				var card_name = card_db.get_card_name(card.id)
				_append_log_full(Enums.LogType.LogType_Strike, performing_player, "'s X for this strike is set to the power of %s on top of deck, %s." % [_log_card_name(card_name), value])
			else:
				_append_log_full(Enums.LogType.LogType_Strike, performing_player, "'s deck is empty, so X is set to 0.")
		"opponent_speed":
			if active_strike:
				if performing_player == active_strike.initiator:
					var defender_speed = get_total_speed(active_strike.defender)
					value = max(defender_speed, 0)
				else:
					var initiator_speed = get_total_speed(active_strike.initiator)
					value = max(initiator_speed, 0)
				_append_log_full(Enums.LogType.LogType_Strike, performing_player, "'s X for this strike is set to the opponent's speed, %s." % value)
		"force_spent_before_strike":
			value = performing_player.force_spent_before_strike
			_append_log_full(Enums.LogType.LogType_Strike, performing_player, "'s X for this strike is set to the force spent, %s." % value)
		"gauge_spent_before_strike":
			value = performing_player.gauge_spent_before_strike
			_append_log_full(Enums.LogType.LogType_Strike, performing_player, "'s X for this strike is set to the gauge spent, %s." % value)
		"copies_in_gauge":
			var card_id = extra_info['card_id']
			var card_name = extra_info['card_name']
			for card in performing_player.gauge:
				if card.definition['id'] == card_id:
					value += 1
			_append_log_full(Enums.LogType.LogType_Strike, performing_player, "'s X for this strike is set to the number of copies of %s in gauge, %s." % [_log_card_name(card_name), value])
		"cards_in_hand":
			value = len(performing_player.hand)
			_append_log_full(Enums.LogType.LogType_Strike, performing_player, "'s X for this strike is set to the number of cards in hand, %s." % value)
		"lightningsrods_in_opponent_space":
			var opposing_player = _get_player(get_other_player(performing_player.my_id))
			for i in range(Enums.MinArenaLocation, Enums.MaxArenaLocation + 1):
				if opposing_player.is_in_location(i):
					var lightningzone = performing_player.get_lightningrod_zone_for_location(i)
					value += len(lightningzone)
			_append_log_full(Enums.LogType.LogType_Strike, opposing_player, "is on %s Lightning Rods." % [value])
		"ultras_used_to_pay_gauge_cost":
			for payment_card_id in performing_player.strike_stat_boosts.strike_payment_card_ids:
				var payment_card = card_db.get_card(payment_card_id)
				if payment_card.definition['type'] == "ultra":
					value += 1
		_:
			assert(false, "Unknown source for setting X")

	performing_player.set_strike_x(value)

func do_effects_for_timing(
	timing_name : String,
	performing_player : Player,
	card : GameCard,
	next_state,
	only_card_and_bonus_effects : bool = false,
	recorded_failed_effects = null
	):
	var effects = card_db.get_card_effects_at_timing(card, timing_name)
	var boost_effects = get_boost_effects_at_timing(timing_name, performing_player)
	var character_effects = performing_player.get_character_effects_at_timing(timing_name)
	var bonus_effects = performing_player.get_bonus_effects_at_timing(timing_name)
	if only_card_and_bonus_effects:
		boost_effects = []
		character_effects = []

	# Effects are resolved in the order:
	# Card > Continuous Boost > Character > Bonus
	while true:
		var boost_effects_resolved = active_strike.effects_resolved_in_timing - len(effects)
		var character_effects_resolved = boost_effects_resolved - len(boost_effects)
		var bonus_effects_resolved = character_effects_resolved - len(character_effects)
		if active_strike.effects_resolved_in_timing < len(effects):
			# Resolve card effects
			var effect = effects[active_strike.effects_resolved_in_timing]
			do_effect_if_condition_met(performing_player, card.id, effect, null, recorded_failed_effects)
			if game_state == Enums.GameState.GameState_PlayerDecision:
				# Player has a decision to make, so stop mid-effect resolve.
				break

			# Effect was resolved, continue loop to resolve more.
			active_strike.effects_resolved_in_timing += 1
		elif boost_effects_resolved < len(boost_effects):
			# Resolve boost effects
			var effect = boost_effects[boost_effects_resolved]
			do_effect_if_condition_met(performing_player, card.id, effect, null, recorded_failed_effects)
			if game_state == Enums.GameState.GameState_PlayerDecision:
				# Player has a decision to make, so stop mid-effect resolve.
				break

			# Effect was resolved, continue loop to resolve more.
			active_strike.effects_resolved_in_timing += 1
		elif character_effects_resolved < len(character_effects):
			# Resolve character effects
			var effect = character_effects[character_effects_resolved]
			do_effect_if_condition_met(performing_player, card.id, effect, null, recorded_failed_effects)
			if game_state == Enums.GameState.GameState_PlayerDecision:
				# Player has a decision to make, so stop mid-effect resolve.
				break

			# Effect was resolved, continue loop to resolve more.
			active_strike.effects_resolved_in_timing += 1
		elif bonus_effects_resolved < len(bonus_effects):
			# Resolve bonus effects
			var effect = bonus_effects[bonus_effects_resolved]
			do_effect_if_condition_met(performing_player, card.id, effect, null, recorded_failed_effects)
			if game_state == Enums.GameState.GameState_PlayerDecision:
				# Player has a decision to make, so stop mid-effect resolve.
				break

			# Effect was resolved, continue loop to resolve more.
			active_strike.effects_resolved_in_timing += 1
		else:
			# Cleanup
			if active_strike.extra_attack_in_progress:
				active_strike.extra_attack_data.extra_attack_state = next_state
			else:
				active_strike.strike_state = next_state
			active_strike.effects_resolved_in_timing = 0
			break

func is_location_in_range(attacking_player, card, test_location : int):
	if get_card_stat(attacking_player, card, 'range_min') == -1 or attacking_player.strike_stat_boosts.overwrite_range_to_invalid:
		return false
	var min_range = get_total_min_range(attacking_player)
	var max_range = get_total_max_range(attacking_player)
	var in_range_return_value = true
	if attacking_player.strike_stat_boosts.invert_range:
		in_range_return_value = false

	if attacking_player.strike_stat_boosts.calculate_range_from_buddy:
		if not attacking_player.is_buddy_in_play(attacking_player.strike_stat_boosts.calculate_range_from_buddy_id):
			return false
	var attack_source_location = get_attack_origin(attacking_player, test_location)

	var distance : int = abs(attack_source_location - test_location)
	if min_range <= distance and distance <= max_range:
		return in_range_return_value
	for included_range in attacking_player.strike_stat_boosts.attack_includes_ranges:
		if included_range == distance:
			return in_range_return_value
	return not in_range_return_value

func in_range(attacking_player : Player, defending_player : Player, card, combat_logging=false):
	if attacking_player.strike_stat_boosts.attack_does_not_hit or attacking_player.strike_stat_boosts.overwrite_range_to_invalid:
		return false
	if active_strike and active_strike.extra_attack_in_progress:
		if active_strike.extra_attack_data.extra_attack_always_miss:
			return false
	if attacking_player.strike_stat_boosts.only_hits_if_opponent_on_any_buddy:
		var buddies = attacking_player.get_buddies_on_opponent()
		if buddies.size() == 0:
			return false
	if defending_player.strike_stat_boosts.dodge_attacks:
		if combat_logging:
			_append_log_full(Enums.LogType.LogType_Effect, defending_player, "is dodging attacks!")
		return false

	if defending_player.strike_stat_boosts.dodge_normals and card.definition['type'] == "normal":
		if combat_logging:
			_append_log_full(Enums.LogType.LogType_Effect, defending_player, "is dodging normal attacks!")
		return false

	if defending_player.strike_stat_boosts.dodge_from_opposite_buddy and defending_player.is_buddy_in_play():
		var buddy_pos = defending_player.get_buddy_location()
		var dodging = false
		if attacking_player.is_left_of_location(buddy_pos) and defending_player.is_right_of_location(buddy_pos):
			dodging = true
		elif attacking_player.is_right_of_location(buddy_pos) and defending_player.is_left_of_location(buddy_pos):
				dodging = true
		if dodging:
			if combat_logging:
				_append_log_full(Enums.LogType.LogType_Effect, defending_player, "dodges attacks from behind %s!" % defending_player.get_buddy_name())
			return false

	var standard_source = true
	if attacking_player.strike_stat_boosts.calculate_range_from_buddy:
		standard_source = false
		if not attacking_player.is_buddy_in_play(attacking_player.strike_stat_boosts.calculate_range_from_buddy_id):
			return false
	if attacking_player.strike_stat_boosts.calculate_range_from_space != -1:
		standard_source = false
	var attack_source_location = get_attack_origin(attacking_player, defending_player.arena_location)

	var defender_location = defending_player.arena_location
	var defender_width = defending_player.extra_width
	var opponent_in_range = false
	
	for boost_id in attacking_player.strike_stat_boosts.range_includes_boost_spaces:
		var boost_location = attacking_player.get_boost_location(boost_id)
		if boost_location != -1 and defending_player.is_in_location(boost_location):
			_append_log_full(Enums.LogType.LogType_Strike, defending_player, "is on a boost the attack's range includes.")
			opponent_in_range = true
			break
	
	if not opponent_in_range:
		if attacking_player.strike_stat_boosts.range_includes_lightningrods and attacking_player.is_opponent_on_lightningrod():
			opponent_in_range = true
			_append_log_full(Enums.LogType.LogType_Strike, defending_player, "is on a Lightning Rod.")
		elif attacking_player.strike_stat_boosts.range_includes_opponent:
			opponent_in_range = true
		else:
			for defender_space_offset in range(-defender_width, defender_width+1):
				var defender_space = defender_location + defender_space_offset
				if is_location_in_range(attacking_player, card, defender_space):
					opponent_in_range = true
					break

			var min_range = get_total_min_range(attacking_player)
			var max_range = get_total_max_range(attacking_player)
			if active_strike.extra_attack_in_progress:
				min_range -= attacking_player.get_total_min_range_bonus(card, active_strike.extra_attack_data.extra_attack_previous_attack_range_effects)
				max_range -= attacking_player.get_total_max_range_bonus(card, active_strike.extra_attack_data.extra_attack_previous_attack_range_effects)
			var range_string = str(min_range)
			if min_range != max_range:
				range_string += "-%s" % str(max_range)
			var include_str = ""
			if attacking_player.strike_stat_boosts.attack_includes_ranges:
				include_str = " (including range(s) %s)" % ", ".join(attacking_player.strike_stat_boosts.attack_includes_ranges)
			var invert_str = ""
			if attacking_player.strike_stat_boosts.invert_range:
				invert_str = ", but inverted"
			_append_log_full(Enums.LogType.LogType_Strike, attacking_player, "has range %s%s%s." % [range_string, include_str, invert_str])

	# Apply special late calculation range dodges
	if defending_player.strike_stat_boosts.dodge_at_range_late_calculate_with == "OVERDRIVE_COUNT":
		var overdrive_count = defending_player.overdrive.size()
		defending_player.strike_stat_boosts.dodge_at_range_min[-2] = overdrive_count
		defending_player.strike_stat_boosts.dodge_at_range_max[-2] = overdrive_count

	# Range dodge
	if defending_player.strike_stat_boosts.dodge_at_range_min:
		for dodge_key in defending_player.strike_stat_boosts.dodge_at_range_min:
			var dodge_range_min = defending_player.strike_stat_boosts.dodge_at_range_min[dodge_key]
			var dodge_range_max = defending_player.strike_stat_boosts.dodge_at_range_max[dodge_key]

			var dodge_range_string = str(dodge_range_min)
			if dodge_range_max != dodge_range_min:
				dodge_range_string += "-%s" % str(dodge_range_max)

			if defending_player.strike_stat_boosts.dodge_at_range_from_buddy:
				var buddy_location = defending_player.get_buddy_location()
				var buddy_attack_source_location = attack_source_location
				if standard_source:
					buddy_attack_source_location = attacking_player.get_closest_occupied_space_to(buddy_location)
				var buddy_distance = abs(buddy_attack_source_location - buddy_location)
				if dodge_range_min <= buddy_distance and buddy_distance <= dodge_range_max:
					if combat_logging:
						_append_log_full(Enums.LogType.LogType_Effect, defending_player, "is dodging attacks at range %s from %s!" % [dodge_range_string, defending_player.get_buddy_name()])
					return false
			else:
				if defending_player.is_in_range_of_location(attack_source_location, dodge_range_min, dodge_range_max):
					if combat_logging:
						_append_log_full(Enums.LogType.LogType_Effect, defending_player, "is dodging attacks at range %s!" % dodge_range_string)
					return false

	# Speed dodge
	var attacking_speed = get_total_speed(attacking_player)
	var defending_speed = get_total_speed(defending_player)
	if defending_player.strike_stat_boosts.higher_speed_misses:
		var speed_dodge = defending_player.strike_stat_boosts.dodge_at_speed_greater_or_equal
		if speed_dodge > 0:
			if attacking_speed >= speed_dodge:
				if combat_logging:
					_append_log_full(Enums.LogType.LogType_Effect, defending_player, "is dodging attacks with more than %s speed!" % str(speed_dodge))
				return false
		elif attacking_speed > defending_speed:
			if combat_logging:
				_append_log_full(Enums.LogType.LogType_Effect, defending_player, "is dodging higher speed attacks!")
			return false

	if defending_player.strike_stat_boosts.lower_speed_misses:
		var speed_dodge = defending_player.strike_stat_boosts.dodge_at_speed_lower_or_equal
		if speed_dodge > 0:
			if attacking_speed <= speed_dodge:
				if combat_logging:
					_append_log_full(Enums.LogType.LogType_Effect, defending_player, "is dodging attacks with %s or less speed!" % str(speed_dodge))
				return false
		elif attacking_speed < defending_speed:
			if combat_logging:
				_append_log_full(Enums.LogType.LogType_Effect, defending_player, "is dodging lower speed attacks!")
			return false

	return opponent_in_range

func _increment_bonus_move_counters(performing_player : Player, move_amount : int):
	# Ulrik: continuous boosts accumulate power/armor counters based on distance moved.
	if move_amount <= 0:
		return
	for boost in performing_player.continuous_boosts:
		for boost_effect in boost.definition['boost']['effects']:
			if boost_effect.get('effect_type') == StrikeEffects.IncrementBonusMovePowerCounters:
				boost.set_meta('bonus_move_power_counters', boost.get_meta('bonus_move_power_counters', 0) + move_amount * boost_effect.get('amount', 1))
			if boost_effect.get('effect_type') == StrikeEffects.IncrementBonusMoveArmorCounters:
				boost.set_meta('bonus_move_armor_counters', boost.get_meta('bonus_move_armor_counters', 0) + move_amount * boost_effect.get('amount', 1))

func handle_advanced_through(performing_player : Player, other_player : Player):
	var effects = get_all_effects_for_timing("moved_past", performing_player, null, false)
	# This was written assuming no decisions, which is no longer always the case (Khenui);
	#		however, the actions or effects that cause this should generally handle things
	#		properly, unless multiple decisions are triggered at once somehow
	for effect in effects:
		if effect['timing'] == "moved_past":
			if is_effect_condition_met(performing_player, effect, null):
				do_effect_if_condition_met(performing_player, effect["card_id"], effect, null)
		elif effect['timing'] == "opponent_moved_past":
			if is_effect_condition_met(other_player, effect, null):
				do_effect_if_condition_met(other_player, effect["card_id"], effect, null)

func get_total_power(performing_player : Player, ignore_swap : bool = false, card : GameCard = null):
	if performing_player.strike_stat_boosts.swap_power_speed and not ignore_swap:
		return get_total_speed(performing_player, true)

	if performing_player.strike_stat_boosts.overwrite_total_power:
		return performing_player.strike_stat_boosts.overwritten_total_power

	assert(card or active_strike, "ERROR: No card or active strike to get power from.")
	if active_strike:
		card = active_strike.get_player_card(performing_player)
		if active_strike.extra_attack_in_progress:
			card = active_strike.extra_attack_data.extra_attack_card

	if card == null:
		return 0
	var power = get_card_stat(performing_player, card, 'power')
	# If some character multiplies both all bonuses and positive bonuses, that will need to be considered carefully.
	# For now, just assert we're not doing that.
	assert(performing_player.strike_stat_boosts.power_bonus_multiplier == 1 or performing_player.strike_stat_boosts.power_bonus_multiplier_positive_only == 1)

	var boosted_power = performing_player.strike_stat_boosts.power
	var positive_boosted_power = performing_player.strike_stat_boosts.power_positive_only
	if performing_player.strike_stat_boosts.power_modify_per_buddy_between:
		# NOTE: This does not interact with the positive power multiplier.
		# If someone ever needs that, this needs to be updated.
		var buddy_count = performing_player.count_buddies_between_opponent()
		boosted_power += buddy_count * performing_player.strike_stat_boosts.power_modify_per_buddy_between

	if performing_player.strike_stat_boosts.power_armor_up_if_sealed_or_transformed_copy_of_attack:
		if performing_player.has_card_name_in_zone(card, "sealed") or performing_player.has_card_name_in_zone(card, "transform"):
			boosted_power += 1
			positive_boosted_power += 1

	if performing_player.strike_stat_boosts.powerup_per_sealed_amount_divisor:
		var sealed_count : int = performing_player.sealed.size()
		@warning_ignore('integer_division')
		var sealed_powerup : int = sealed_count / performing_player.strike_stat_boosts.powerup_per_sealed_amount_divisor
		sealed_powerup = min(sealed_powerup, performing_player.strike_stat_boosts.powerup_per_sealed_amount_max)
		boosted_power += sealed_powerup
		positive_boosted_power += sealed_powerup

	# account for passive bonus from hand size
	if performing_player.strike_stat_boosts.passive_powerup_per_card_in_hand != 0:
		var hand_size = len(performing_player.hand)
		var hand_size_power_bonus = hand_size * performing_player.strike_stat_boosts.passive_powerup_per_card_in_hand
		boosted_power += hand_size_power_bonus
		if hand_size_power_bonus > 0:
			positive_boosted_power += hand_size_power_bonus

	# Multiply all power bonuses.
	var power_modifier = boosted_power * performing_player.strike_stat_boosts.power_bonus_multiplier

	# Multiply positive power bonuses and add that in.
	var positive_multiplier_bonus = positive_boosted_power
	positive_multiplier_bonus *= (performing_player.strike_stat_boosts.power_bonus_multiplier_positive_only - 1)
	power_modifier += positive_multiplier_bonus

	if active_strike and active_strike.extra_attack_in_progress:
		# If an extra attack character has ways to get power multipliers, deal with that then.
		power_modifier = performing_player.strike_stat_boosts.power - active_strike.extra_attack_data.extra_attack_previous_attack_power_bonus
	# Ulrik: sum move power counters from all continuous boosts
	var move_power_total = 0
	for boost in performing_player.continuous_boosts:
		move_power_total += boost.get_meta('bonus_move_power_counters', 0)
	return power + power_modifier + move_power_total

func get_total_armor(performing_player : Player):
	if performing_player.strike_stat_boosts.overwrite_total_armor:
		return performing_player.strike_stat_boosts.overwritten_total_armor

	var card = active_strike.get_player_card(performing_player)
	if card == null:
		return 0
	var armor = card.definition['armor']
	var armor_modifier = performing_player.strike_stat_boosts.armor - performing_player.strike_stat_boosts.consumed_armor

	if performing_player.strike_stat_boosts.power_armor_up_if_sealed_or_transformed_copy_of_attack:
		if performing_player.has_card_name_in_zone(card, "sealed") or performing_player.has_card_name_in_zone(card, "transform"):
			armor_modifier += 1

	# Demonheart: bonus_armor_counters provides live armor throughout the strike
	armor_modifier += performing_player.bonus_armor_counters
	# Ulrik: sum move armor counters from all continuous boosts
	var move_armor_total = 0
	for boost in performing_player.continuous_boosts:
		move_armor_total += boost.get_meta('bonus_move_armor_counters', 0)
	armor_modifier += move_armor_total

	return max(0, armor + armor_modifier)

func get_total_guard(performing_player : Player):
	if performing_player.strike_stat_boosts.overwrite_total_guard:
		return performing_player.strike_stat_boosts.overwritten_total_guard

	var card = active_strike.get_player_card(performing_player)
	if card == null:
		return 0
	var guard = get_card_stat(performing_player, card, 'guard')
	var guard_modifier = performing_player.strike_stat_boosts.guard

	if performing_player.strike_stat_boosts.guardup_per_gauge:
		guard_modifier += len(performing_player.gauge)

	if performing_player.strike_stat_boosts.guardup_per_two_cards_in_hand:
		var hand_size = len(performing_player.hand)
		guard_modifier += floor(hand_size / 2.0)

	if performing_player.strike_stat_boosts.guardup_if_copy_of_opponent_attack_in_sealed_modifier:
		var opposing_player = _get_player(get_other_player(performing_player.my_id))
		var opponent_attack = active_strike.get_player_card(opposing_player)
		if performing_player.has_card_name_in_zone(opponent_attack, "sealed"):
			guard_modifier += performing_player.strike_stat_boosts.guardup_if_copy_of_opponent_attack_in_sealed_modifier

	return guard + guard_modifier

func get_total_min_range(performing_player : Player):
	assert(active_strike)
	var card = active_strike.get_player_card(performing_player)
	if active_strike.extra_attack_in_progress:
		card = active_strike.extra_attack_data.extra_attack_card

	var min_range = get_card_stat(performing_player, card, 'range_min')
	var min_range_modifier = performing_player.get_total_min_range_bonus(card)
	if performing_player.strike_stat_boosts.rangeup_min_per_boost_modifier > 0:
		var boosts_in_play = performing_player.get_boosts().size()
		if performing_player.strike_stat_boosts.rangeup_per_boost_modifier_all_boosts:
			var opposing_player = _get_player(get_other_player(performing_player.my_id))
			boosts_in_play += opposing_player.get_boosts().size()
		if boosts_in_play > 0:
			min_range_modifier += performing_player.strike_stat_boosts.rangeup_min_per_boost_modifier * boosts_in_play
	if performing_player.strike_stat_boosts.rangeup_min_if_ex_modifier > 0:
		if active_strike.will_be_ex(performing_player):
			min_range_modifier += performing_player.strike_stat_boosts.rangeup_min_if_ex_modifier
	return min_range + min_range_modifier

func get_total_max_range(performing_player : Player):
	assert(active_strike)
	var card = active_strike.get_player_card(performing_player)
	if active_strike.extra_attack_in_progress:
		card = active_strike.extra_attack_data.extra_attack_card

	var max_range = get_card_stat(performing_player, card, 'range_max')
	var max_range_modifier = performing_player.get_total_max_range_bonus(card)
	if performing_player.strike_stat_boosts.rangeup_max_per_boost_modifier > 0:
		var boosts_in_play = performing_player.get_boosts().size()
		if performing_player.strike_stat_boosts.rangeup_per_boost_modifier_all_boosts:
			var opposing_player = _get_player(get_other_player(performing_player.my_id))
			boosts_in_play += opposing_player.get_boosts().size()
		if boosts_in_play > 0:
			max_range_modifier += performing_player.strike_stat_boosts.rangeup_max_per_boost_modifier * boosts_in_play
	if performing_player.strike_stat_boosts.rangeup_max_if_ex_modifier > 0:
		if active_strike.will_be_ex(performing_player):
			max_range_modifier += performing_player.strike_stat_boosts.rangeup_max_if_ex_modifier
	return max_range + max_range_modifier

func get_attack_origin(performing_player : Player, target_location : int):
	var origin = performing_player.get_closest_occupied_space_to(target_location)
	if performing_player.strike_stat_boosts.calculate_range_from_buddy:
		origin = performing_player.get_buddy_location(performing_player.strike_stat_boosts.calculate_range_from_buddy_id)
	elif performing_player.strike_stat_boosts.calculate_range_from_space != -1:
		origin = performing_player.strike_stat_boosts.calculate_range_from_space
	return origin

func calculate_damage(offense_player : Player, defense_player : Player) -> int:
	var power = get_total_power(offense_player)
	# Zsolt awaken: extra attack power is capped at 1 (before armor)
	if active_strike.extra_attack_in_progress and active_strike.extra_attack_data.zsolt_max_damage_1:
		power = min(power, 1)
	var armor = get_total_armor(defense_player)
	if offense_player.strike_stat_boosts.ignore_armor:
		armor = 0
	var damage_after_armor = max(power - armor, 0)
	return damage_after_armor

# Face attacks and other set-aside attacks belong to a persistent zone,
# so they cannot be permanently taken away from their owner.
func _attack_can_be_taken(attacking_player : Player, attack_card : GameCard) -> bool:
	if attack_card == null:
		return false
	if attack_card.definition.get("type") == "faceattack":
		return false
	if attacking_player.face_attack_id and attack_card.definition.get("id", "") == attacking_player.face_attack_id:
		return false
	if attacking_player.is_set_aside_card(attack_card.id):
		return false
	return attack_card.id != attacking_player.face_attack_set_aside_return_card_id

# Dreamlands only holds one card, so evict the current one before adding another.
# While exceeded the old card goes back to a hand (its owner's, if it was stolen),
# otherwise it is discarded.
func _umina_make_room_in_dreamlands(performing_player : Player) -> void:
	if performing_player.set_aside_cards.size() == 0:
		return
	var old_card = performing_player.set_aside_cards[0]
	if performing_player.exceeded and old_card.owner_id != performing_player.my_id:
		var old_card_owner = _get_player(old_card.owner_id)
		old_card_owner.add_to_hand(old_card, true)
	elif performing_player.exceeded:
		performing_player.add_to_hand(old_card, not performing_player.umina_dreamlands_facedown)
	else:
		performing_player.add_to_discards(old_card)
	performing_player.remove_card_from_set_aside(old_card.id)

func _umina_check_slipping_away(performing_player : Player, _card_id : int):
	if performing_player.deck_flag("dreamlands_config", null) == null:
		return
	for umina_sa_tf in performing_player.transforms:
		if umina_sa_tf.definition.get("boost", {}).get("display_name") == "Slipping Away":
			# Queue - fire after current action resolves (avoids nested decision).
			# It belongs to Umina even if it triggers during the opponent's action.
			add_queued_effect({
				"effect_type": StrikeEffects.ForceForEffect,
				"per_force_effect": null,
				"force_max": 1,
				"min_force": 0,
				"overall_effect": {
					"effect_type": "umina_slipping_away_move",
					"override_description": "Move 1"
				}
			}, null, performing_player.my_id)
			_append_log_full(Enums.LogType.LogType_Effect, performing_player, "Slipping Away ready to trigger after current action.")
			return

# Umina Spiraling Descent: check if card is a copy of the banned Dreamlands card.
# Normals match by speed (cross-season) only against other normals, others match by exact definition ID.
func _is_spiraling_match(target_def_id : String, check_card : GameCard) -> bool:
	if check_card == null:
		return false
	if check_card.definition.get("type") == "normal":
		var target_card_def = CardDataManager.get_card(target_def_id)
		if target_card_def != null and target_card_def.get("type") == "normal":
			return check_card.definition.get("speed", -1) == target_card_def.get("speed", -1)
	return check_card.definition.get("id", "") == target_def_id

func _umina_restore_shadow_chorus_definitions(performing_player : Player) -> void:
	if performing_player == null or performing_player.umina_shadow_chorus_restore.is_empty():
		return
	if active_strike == null:
		performing_player.umina_shadow_chorus_restore.clear()
		return
	for card in active_strike.cards_in_play:
		if card.owner_id != performing_player.my_id:
			continue
		if performing_player.umina_shadow_chorus_restore.has(card.id):
			card.definition = performing_player.umina_shadow_chorus_restore[card.id].duplicate(true)
	performing_player.umina_shadow_chorus_restore.clear()

func check_for_stun(check_player : Player, ignore_guard : bool):

	if active_strike.is_player_stunned(check_player):
		# If they're already stunned, can't stun again.
		return

	var total_damage = active_strike.get_damage_taken(check_player)
	var defense_card = active_strike.get_player_card(check_player)
	if defense_card == null:
		return
	var guard = get_total_guard(check_player)
	_append_log_full(Enums.LogType.LogType_Strike, null, "Stun check: %s total damage vs %s guard." % [total_damage, guard])
	if ignore_guard:
		_append_log_full(Enums.LogType.LogType_Strike, _get_player(get_other_player(check_player.my_id)), "ignores Guard!")
		guard = 0

	guard = max(guard, 0)
	if total_damage > guard:
		if check_player.strike_stat_boosts.stun_immunity:
			_append_log_full(Enums.LogType.LogType_Strike, check_player, "has stun immunity!")
			create_event(Enums.EventType.EventType_Strike_Stun_Immunity, check_player.my_id, defense_card.id)
		else:
			_append_log_full(Enums.LogType.LogType_Strike, check_player, "is stunned!")
			create_event(Enums.EventType.EventType_Strike_Stun, check_player.my_id, defense_card.id)
			active_strike.set_player_stunned(check_player)

			# Originally written assuming non-decision effects only. Simple decisions
			# (e.g. an optional draw) do pause and resume correctly here, but more
			# complex decision effects at this timing are unverified and may behave
			# strangely mid stun-check.
			var effects = check_player.get_character_effects_at_timing("on_stunned")
			for effect in effects:
				do_effect_if_condition_met(check_player, -1, effect, null)

func apply_damage(offense_player : Player, defense_player : Player):
	var power = get_total_power(offense_player)
	var armor = get_total_armor(defense_player)

	defense_player.strike_stat_boosts.was_hit = true

	_append_log_full(Enums.LogType.LogType_Strike, null, "Damage calculation: %s total power vs %s total armor." % [str(power), str(armor)])

	if offense_player.strike_stat_boosts.ignore_armor:
		_append_log_full(Enums.LogType.LogType_Strike, offense_player, "ignores Armor!")
		armor = 0

	var damage_after_armor = calculate_damage(offense_player, defense_player)
	if offense_player.strike_stat_boosts.deal_nonlethal_damage:
		_append_log_full(Enums.LogType.LogType_Health, offense_player, "'s attack does nonlethal damage.")
		damage_after_armor = min(damage_after_armor, defense_player.life-1)
	if defense_player.strike_stat_boosts.cap_attack_damage_taken != -1:
		_append_log_full(Enums.LogType.LogType_Health, offense_player, "'s attack capped at %s damage." % [str(defense_player.strike_stat_boosts.cap_attack_damage_taken)])
		damage_after_armor = min(damage_after_armor, defense_player.strike_stat_boosts.cap_attack_damage_taken)

	var consumed_armor = power - damage_after_armor
	if defense_player.has_passive("discard_2x_topdeck_instead_of_damage"):
		var cards_to_discard = 2 * damage_after_armor
		damage_after_armor = 0
		for i in range(cards_to_discard):
			defense_player.discard_topdeck()

	# Decrease life.
	defense_player.life -= damage_after_armor
	if defense_player.strike_stat_boosts.cannot_go_below_life > 0:
		defense_player.life = max(defense_player.life, defense_player.strike_stat_boosts.cannot_go_below_life)
	if armor > 0:
		defense_player.strike_stat_boosts.consumed_armor += consumed_armor
	create_event(Enums.EventType.EventType_Strike_TookDamage, defense_player.my_id, damage_after_armor, "", defense_player.life)

	_append_log_full(Enums.LogType.LogType_Health, defense_player, "takes %s damage, bringing them to %s life!" % [str(damage_after_armor), str(defense_player.life)])

	active_strike.add_damage_taken(defense_player, damage_after_armor)
	if offense_player.strike_stat_boosts.cannot_stun:
		_append_log_full(Enums.LogType.LogType_Strike, offense_player, "'s attack cannot stun!")
	else:
		check_for_stun(defense_player, offense_player.strike_stat_boosts.ignore_guard)

	if defense_player.life <= 0:
		_append_log_full(Enums.LogType.LogType_Default, defense_player, "has no life remaining!")
		on_death(defense_player)

func on_death(performing_player):
	var decision_pending_before_death = game_state == Enums.GameState.GameState_PlayerDecision
	if 'on_death' in performing_player.deck_def:
		do_effect_if_condition_met(performing_player, -1, performing_player.deck_def['on_death'], null)
	if performing_player.life <= 0:
		# Defer game over if the on_death effect created a pending decision that may restore life:
		# 1) Player exceeded and is choosing an on_exceed effect (e.g., gain life).
		# 2) Player is selecting gauge cards to pay the exceed cost on death (not yet exceeded).
		# A decision that was already pending (e.g. an on_stunned choice) cannot save them.
		if not decision_pending_before_death and game_state == Enums.GameState.GameState_PlayerDecision and \
				(performing_player.exceeded or \
				(decision_info.type == Enums.DecisionType.DecisionType_GaugeForEffect and \
				decision_info.player == performing_player.my_id)):
			return
		trigger_game_over(performing_player.my_id, Enums.GameOverReason.GameOverReason_Life)

func get_gauge_cost(performing_player : Player, card, check_if_card_in_hand = false):
	var gauge_cost = card.definition['gauge_cost']
	var is_ex = active_strike.will_be_ex(performing_player)
	if 'gauge_cost_ex' in card.definition and is_ex:
		gauge_cost = card.definition['gauge_cost_ex']
	if 'gauge_cost_exceed' in card.definition and performing_player.exceeded:
		gauge_cost = card.definition['gauge_cost_exceed']

	if 'gauge_cost_reduction' in card.definition:
		match card.definition['gauge_cost_reduction']:
			"per_sealed_normal":
				var sealed_normals = performing_player.get_sealed_count_of_type("normal")
				gauge_cost = max(0, gauge_cost - sealed_normals)
			"per_card_copy_in_gauge":
				var card_id = card.definition['gauge_cost_reduction_card_id']
				for gauge_card in performing_player.gauge:
					if gauge_card.definition['id'] == card_id:
						gauge_cost -= 1
				gauge_cost = max(0, gauge_cost)
			"per_boost_in_play":
				var boosts_in_play = performing_player.get_boosts().size()
				gauge_cost = max(0, gauge_cost - boosts_in_play)
			"free_if_ex":
				if is_ex:
					gauge_cost = 0
			"free_if_no_cards_in_hand":
				var hand_size = performing_player.hand.size()
				if check_if_card_in_hand and card in performing_player.hand:
					hand_size -= 1
				if hand_size == 0:
					gauge_cost = 0
			"free_if_no_deck_and_discard":
				if performing_player.deck.size() == 0 and performing_player.discards.size() == 0:
					gauge_cost = 0
			"free_if_4_specials_in_overdrive":
				var different_special_count = 0
				var found_specials = []
				for overdrive_card in performing_player.overdrive:
					if overdrive_card.definition['type'] == "special" and not overdrive_card.definition['id'] in found_specials:
						different_special_count += 1
						found_specials.append(overdrive_card.definition['id'])
				if different_special_count == 4:
					gauge_cost = 0
			"free_if_wild":
				if active_strike.get_player_wild_strike(performing_player):
					gauge_cost = 0
			"set_to_range_to_opponent":
				var range_to_opponent = performing_player.distance_to_opponent()
				gauge_cost = range_to_opponent

	return gauge_cost


func get_force_cost(performing_player : Player, card):
	var force_cost = card.definition['force_cost']
	if 'force_cost_crit' in card.definition and performing_player.strike_stat_boosts.critical:
		force_cost = card.definition['force_cost_crit']

	return force_cost

func get_alternative_life_cost(performing_player : Player, card):
	var alternative_life_cost = card.definition.get("alternative_life_cost", 0)
	if alternative_life_cost:
		var alternative_cost_requirement = card.definition.get("alternative_cost_requirement")
		if alternative_cost_requirement:
			match alternative_cost_requirement:
				"was_wild_swing":
					if not active_strike.get_player_wild_strike(performing_player):
						alternative_life_cost = 0
	return alternative_life_cost

func ask_for_cost(performing_player, card, next_state):
	var gauge_cost = get_gauge_cost(performing_player, card)
	var force_cost = get_force_cost(performing_player, card)
	var alternative_life_cost = get_alternative_life_cost(performing_player, card)
	var card_has_printed_cost = card.definition['gauge_cost'] > 0 or card.definition['force_cost'] > 0
	var is_special = card.definition['type'] == "special"
	var is_ultra = card.definition['type'] == "ultra"
	var is_ex = active_strike.get_player_ex_card(performing_player) != null
	var gauge_discard_reminder = false
	if 'gauge_discard_reminder' in card.definition:
		gauge_discard_reminder = true

	if performing_player.strike_stat_boosts.may_generate_gauge_with_force and gauge_cost > 0:
		# Convert the gauge cost to a force cost.
		force_cost = gauge_cost
		gauge_cost = 0

	var card_in_invalid_list = card.definition['display_name'] in performing_player.cards_invalid_during_strike

	var invalidate_if_not_faceup = 'invalid_if_not_set_face_up' in card.definition and card.definition['invalid_if_not_set_face_up']
	var invalid_because_facedown = false
	if invalidate_if_not_faceup:
		if performing_player == active_strike.initiator:
			invalid_because_facedown = not active_strike.initiator_set_face_up
		else:
			invalid_because_facedown = not active_strike.defender_set_face_up

	var invalidate_if_not_set_from_boosts = 'must_set_from_boost' in card.definition and card.definition['must_set_from_boost']
	var invalid_because_not_set_from_boosts = false
	if invalidate_if_not_set_from_boosts:
		if performing_player == active_strike.initiator:
			invalid_because_not_set_from_boosts = not active_strike.initiator_set_from_boosts
		else:
			invalid_because_not_set_from_boosts = not active_strike.defender_set_from_boosts

	var card_forced_invalid = (is_special and performing_player.specials_invalid) or card_in_invalid_list or invalid_because_facedown or invalid_because_not_set_from_boosts
	# Umina Spiraling Descent: opponent's attack is invalid if it matches the Dreamlands card.
	var umina_sd_banning_player = _get_player(get_other_player(performing_player.my_id))
	if umina_sd_banning_player != null and umina_sd_banning_player.has_transform("umina_dark_thoughts"):
		var umina_sd_banned = umina_sd_banning_player.get_umina_spiraling_target()
		if umina_sd_banned != "" and _is_spiraling_match(umina_sd_banned, card):
			card_forced_invalid = true
	# Even if the cost can be paid for free, if the card has a cost wild swing is allowed.
	var was_wild_swing = active_strike.get_player_wild_strike(performing_player)
	var can_invalidate_ultra = is_ultra and performing_player.strike_stat_boosts.may_invalidate_ultras
	var can_invalidate_anyway = (was_wild_swing and card_has_printed_cost) or can_invalidate_ultra

	# Extra attacks live outside of lots of rules.
	# They cannot fail to pay the cost.
	if active_strike.extra_attack_in_progress:
		was_wild_swing = false
		card_forced_invalid = false
		can_invalidate_anyway = false

	if performing_player.can_pay_cost_with([], force_cost, gauge_cost, false, 0) and not card_forced_invalid and not can_invalidate_anyway:
		if active_strike.extra_attack_in_progress:
			active_strike.extra_attack_data.extra_attack_state = next_state
		else:
			active_strike.strike_state = next_state
	else:
		if not card_forced_invalid and performing_player.can_pay_cost(force_cost, gauge_cost, alternative_life_cost):
			change_game_state(Enums.GameState.GameState_PlayerDecision)
			decision_info.player = performing_player.my_id
			if was_wild_swing or can_invalidate_anyway:
				decision_info.type = Enums.DecisionType.DecisionType_PayStrikeCost_CanWild
			else:
				decision_info.type = Enums.DecisionType.DecisionType_PayStrikeCost_Required

			var still_use_gauge = card.definition['gauge_cost'] > 0 and not performing_player.strike_stat_boosts.may_generate_gauge_with_force
			var still_use_force = card.definition['force_cost'] > 0
			if gauge_cost > 0 or still_use_gauge:
				decision_info.limitation = "gauge"
				decision_info.cost = gauge_cost
				create_event(Enums.EventType.EventType_Strike_PayCost_Gauge, performing_player.my_id, card.id, "", gauge_discard_reminder, is_ex, alternative_life_cost)
			elif force_cost > 0 or still_use_force:
				decision_info.limitation = "force"
				decision_info.cost = force_cost
				create_event(Enums.EventType.EventType_Strike_PayCost_Force, performing_player.my_id, card.id, "", false, is_ex)
			else:
				assert(false, "ERROR: Expected card to have a force to pay")
			_append_log_full(Enums.LogType.LogType_Strike, performing_player, "is selecting cards to pay the %s cost." % decision_info.limitation)
		else:
			# Failed to pay the cost by default.
			_append_log_full(Enums.LogType.LogType_Strike, performing_player, "cannot validate %s, so they wild swing." % card.definition['display_name'])
			performing_player.invalidate_card(card)
			if performing_player == active_strike.initiator:
				if active_strike.initiator_ex_card != null:
					performing_player.add_to_discards(active_strike.initiator_ex_card)
					active_strike.initiator_ex_card = null
					performing_player.strike_stat_boosts.remove_ex()
			else:
				if active_strike.defender_ex_card != null:
					performing_player.add_to_discards(active_strike.defender_ex_card)
					active_strike.defender_ex_card = null
					performing_player.strike_stat_boosts.remove_ex()
			var new_wild_card = null
			while new_wild_card == null:
				performing_player.wild_strike(true);
				if game_over:
					return
				new_wild_card = active_strike.get_player_card(performing_player)
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "wild swings %s!" % new_wild_card.definition['display_name'])
				is_special = new_wild_card.definition['type'] == "special"
				card_forced_invalid = (is_special and performing_player.specials_invalid)
				if card_forced_invalid:
					_append_log_full(Enums.LogType.LogType_Strike, performing_player, "'s specials are invalid, so they wild swing.")
					performing_player.invalidate_card(new_wild_card)
					new_wild_card = null
			create_event(Enums.EventType.EventType_Strike_PayCost_Unable, performing_player.my_id, new_wild_card.id)

func do_hit_response_effects(offense_player : Player, defense_player : Player, incoming_damage : int, hit_response_state : Dictionary, next_state):
	# Reset effect source tracking - when_hit effects (e.g. block force for armor)
	# should not inherit the source from earlier hit effects.
	_last_effect_source_player_id = -1
	# If more of these are added, need to sequence them to ensure all handled correctly.

	var defender_card = active_strike.get_player_card(defense_player)

	if not hit_response_state:
		hit_response_state['effects'] = get_all_effects_for_timing("when_hit", defense_player, defender_card)
		hit_response_state['effect_index'] = 0
	var effects = hit_response_state['effects']
	var effect_index = hit_response_state['effect_index']
	while effect_index < len(effects):
		var effect = effects[effect_index]
		effect_index += 1 # So it goes to the next effect when returning

		var first_time_only = 'first_time_only' in effect and effect['first_time_only']
		if first_time_only and effect in active_strike.when_hit_effects_processed:
			continue
		active_strike.when_hit_effects_processed.append(effect)
		var card_id = -1
		if 'card_id' in effect:
			card_id = effect['card_id']
		do_effect_if_condition_met(defense_player, card_id, effect, null)
		if game_state == Enums.GameState.GameState_PlayerDecision:
			hit_response_state['effect_index'] = effect_index
			return

		if game_over:
			change_game_state(Enums.GameState.GameState_GameOver)
			return

	hit_response_state.clear()
	if active_strike.extra_attack_in_progress:
		active_strike.extra_attack_data.extra_attack_state = next_state
	else:
		active_strike.strike_state = next_state

	if defense_player.strike_stat_boosts.when_hit_force_for_armor:
		change_game_state(Enums.GameState.GameState_PlayerDecision)
		decision_info.clear()
		decision_info.player = defense_player.my_id
		decision_info.type = Enums.DecisionType.DecisionType_ForceForArmor
		decision_info.choice_card_id = defender_card.id
		decision_info.limitation = defense_player.strike_stat_boosts.when_hit_force_for_armor
		decision_info.amount = 2
		create_event(Enums.EventType.EventType_Strike_ForceForArmor, defense_player.my_id, incoming_damage, "", offense_player.strike_stat_boosts.ignore_armor)

func log_boosts_in_play():
	var card_names = "None"
	var initiator_boosts = active_strike.initiator.get_boosts(false, true)
	if initiator_boosts.size() > 0:
		card_names = card_db.get_card_name(initiator_boosts[0].id)
		for i in range(1, initiator_boosts.size()):
			var card = initiator_boosts[i]
			card_names += ", " + card_db.get_card_name(card.id)
		_append_log_full(Enums.LogType.LogType_Strike, active_strike.initiator, "has active continuous boosts: %s" % _log_card_name(card_names))

	card_names = "None"
	var defender_boosts = active_strike.defender.get_boosts(false, true)
	if defender_boosts.size() > 0:
		card_names = card_db.get_card_name(defender_boosts[0].id)
		for i in range(1, defender_boosts.size()):
			var card = defender_boosts[i]
			card_names += ", " + card_db.get_card_name(card.id)
		_append_log_full(Enums.LogType.LogType_Strike, active_strike.defender, "has active continuous boosts: %s" % _log_card_name(card_names))

func continue_resolve_strike():
	if active_strike.in_setup:
		continue_setup_strike()
		return
	elif active_strike.extra_attack_in_progress:
		continue_extra_attack()
		return

	change_game_state(Enums.GameState.GameState_Strike_Processing)

	while true:
		if game_over:
			change_game_state(Enums.GameState.GameState_GameOver)
			break
		# Cards might change due to paying costs, so get them every loop.
		# Do NOT use before strike_determine_order and the StrikeState_DuringStrikeBonuses state has been called.
		var card1 = active_strike.get_card(1)
		var card2 = active_strike.get_card(2)
		var player1 = active_strike.get_player(1)
		var player2 = active_strike.get_player(2)

		if game_state == Enums.GameState.GameState_PlayerDecision:
			var player_name = get_player_name(decision_info.player)
			printlog("STRIKE: Pausing for decision %s %s" % [player_name, Enums.DecisionType.keys()[decision_info.type]])
			break

		printlog("STRIKE: processing state %s " % [StrikeState.keys()[active_strike.strike_state]])
		if active_strike.strike_ended_early and active_strike.strike_state < StrikeState.StrikeState_Cleanup:
			# Something ended the strike, so skip straight to cleaning it up.
			active_strike.strike_state = StrikeState.StrikeState_Cleanup
			active_strike.remaining_effect_list = []
			continue
		if active_strike.strike_state >= StrikeState.StrikeState_DuringStrikeBonuses:
			# Dynamic during_strike effects resolve continuously, so re-evaluate their
			# conditions before each step in case life/position/etc changed.
			active_strike.initiator.update_dynamic_during_strike_effects()
			active_strike.defender.update_dynamic_during_strike_effects()
		match active_strike.strike_state:
			StrikeState.StrikeState_Initiator_RevealEffects:
				do_remaining_effects(active_strike.initiator, StrikeState.StrikeState_Defender_RevealEffects)
				if active_strike.strike_state == StrikeState.StrikeState_Defender_RevealEffects:
					active_strike.remaining_effect_list = get_all_effects_for_timing("on_strike_reveal", active_strike.defender, active_strike.defender_card)
			StrikeState.StrikeState_Defender_RevealEffects:
				do_remaining_effects(active_strike.defender, StrikeState.StrikeState_Initiator_PayCosts)
			StrikeState.StrikeState_Initiator_PayCosts:
				# Discard any EX cards
				if active_strike.initiator_ex_card != null:
					active_strike.initiator.add_to_discards(active_strike.initiator_ex_card)
				# Ask player to pay for this card if applicable.
				ask_for_cost(active_strike.initiator, active_strike.initiator_card, StrikeState.StrikeState_Defender_PayCosts)
			StrikeState.StrikeState_Defender_PayCosts:
				# Discard any EX cards
				if active_strike.defender_ex_card != null:
					active_strike.defender.add_to_discards(active_strike.defender_ex_card)
				# Ask player to pay for this card if applicable.
				ask_for_cost(active_strike.defender, active_strike.defender_card, StrikeState.StrikeState_DuringStrikeBonuses)
			StrikeState.StrikeState_DuringStrikeBonuses:
				active_strike.cards_in_play += [active_strike.initiator_card, active_strike.defender_card]
				_append_log_full(Enums.LogType.LogType_Strike, active_strike.initiator, "initiated with %s; %s responded with %s." % [active_strike.initiator_card.definition['display_name'], active_strike.defender.name, active_strike.defender_card.definition['display_name']])
				log_boosts_in_play()
				var during_strike_failed_effects_initiator = []
				var during_strike_failed_effects_defender = []
				do_effects_for_timing(
					"during_strike",
					active_strike.initiator,
					active_strike.initiator_card,
					StrikeState.StrikeState_DuringStrikeBonuses,
					false,
					during_strike_failed_effects_initiator
				)
				# Should never be interrupted by player decisions.
				do_effects_for_timing(
					"during_strike",
					active_strike.defender,
					active_strike.defender_card,
					StrikeState.StrikeState_DuringStrikeBonuses,
					false,
					during_strike_failed_effects_defender
				)

				# Retry any effects that the condition failed but they might be true now!
				var check_failed_effects = true
				while check_failed_effects:
					# As long as there are effects being resolved, keep resolving them.
					check_failed_effects = false
					# Iterate through during_strike_failed_effects in reverse as we're removing items.
					for i in range(len(during_strike_failed_effects_initiator)-1, -1, -1):
						var effect = during_strike_failed_effects_initiator[i]
						if is_effect_condition_met(active_strike.initiator, effect, null):
							handle_strike_effect(active_strike.initiator_card.id, effect, active_strike.initiator)
							during_strike_failed_effects_initiator.erase(effect)
							check_failed_effects = true

					for i in range(len(during_strike_failed_effects_defender)-1, -1, -1):
						var effect = during_strike_failed_effects_defender[i]
						if is_effect_condition_met(active_strike.defender, effect, null):
							handle_strike_effect(active_strike.defender_card.id, effect, active_strike.defender)
							during_strike_failed_effects_defender.erase(effect)
							check_failed_effects = true

				active_strike.strike_state = StrikeState.StrikeState_Card1_Activation

				# Apply dynamic effects before speed is used to determine strike order.
				active_strike.initiator.update_dynamic_during_strike_effects()
				active_strike.defender.update_dynamic_during_strike_effects()

				strike_determine_order()
			StrikeState.StrikeState_Card1_Activation:
				var card_name = card_db.get_card_name(card1.id)
				_append_log_full(Enums.LogType.LogType_Strike, player1, "strikes first with %s!" % _log_card_name(card_name))
				create_event(Enums.EventType.EventType_Strike_CardActivation, active_strike.get_player(1).my_id, card1.id)
				active_strike.strike_state = StrikeState.StrikeState_Card1_Before
				active_strike.remaining_effect_list = get_all_effects_for_timing("before", player1, card1)
			StrikeState.StrikeState_Card1_Before:
				do_remaining_effects(player1, StrikeState.StrikeState_Card1_DetermineHit)
			StrikeState.StrikeState_Card1_DetermineHit:
				var hit = determine_if_attack_hits(player1, player2, card1)
				if hit:
					active_strike.player1_hit = true
					active_strike.strike_state = StrikeState.StrikeState_Card1_Hit
					active_strike.remaining_effect_list = get_all_effects_for_timing("hit", player1, card1)
				else:
					active_strike.strike_state = StrikeState.StrikeState_Card1_After
					active_strike.remaining_effect_list = get_all_effects_for_timing("after", player1, card1)
			StrikeState.StrikeState_Card1_Hit:
				do_remaining_effects(player1, StrikeState.StrikeState_Card1_Hit_Response)
			StrikeState.StrikeState_Card1_Hit_Response:
				var incoming_damage = calculate_damage(player1, player2)
				do_hit_response_effects(player1, player2, incoming_damage, active_strike.hit_response_state, StrikeState.StrikeState_Card1_ApplyDamage)
			StrikeState.StrikeState_Card1_ApplyDamage:
				apply_damage(player1, player2)
				active_strike.strike_state = StrikeState.StrikeState_Card1_After
				active_strike.remaining_effect_list = get_all_effects_for_timing("after", player1, card1)
				if game_over:
					active_strike.strike_state = StrikeState.StrikeState_Cleanup
			StrikeState.StrikeState_Card1_After:
				do_remaining_effects(player1, StrikeState.StrikeState_Card2_Activation)
			StrikeState.StrikeState_Card2_Activation:
				var card_name = card_db.get_card_name(card2.id)
				if active_strike.player2_stunned:
					_append_log_full(Enums.LogType.LogType_Strike, player2, "is stunned, so %s does not activate!" % _log_card_name(card_name))
					active_strike.strike_state = StrikeState.StrikeState_Cleanup
				else:
					_append_log_full(Enums.LogType.LogType_Strike, player2, "responds with %s!" % _log_card_name(card_name))
					create_event(Enums.EventType.EventType_Strike_CardActivation, active_strike.get_player(2).my_id, card2.id)
					active_strike.strike_state = StrikeState.StrikeState_Card2_Before
					active_strike.remaining_effect_list = get_all_effects_for_timing("before", player2, card2)
			StrikeState.StrikeState_Card2_Before:
				do_remaining_effects(player2, StrikeState.StrikeState_Card2_DetermineHit)
			StrikeState.StrikeState_Card2_DetermineHit:
				var hit = determine_if_attack_hits(player2, player1, card2)
				if hit:
					active_strike.player2_hit = true
					active_strike.strike_state = StrikeState.StrikeState_Card2_Hit
					active_strike.remaining_effect_list = get_all_effects_for_timing("hit", player2, card2)
				else:
					active_strike.strike_state = StrikeState.StrikeState_Card2_After
					active_strike.remaining_effect_list = get_all_effects_for_timing("after", player2, card2)
			StrikeState.StrikeState_Card2_Hit:
				do_remaining_effects(player2, StrikeState.StrikeState_Card2_Hit_Response)
			StrikeState.StrikeState_Card2_Hit_Response:
				var incoming_damage = calculate_damage(player2, player1)
				do_hit_response_effects(player2, player1, incoming_damage, active_strike.hit_response_state, StrikeState.StrikeState_Card2_ApplyDamage)
			StrikeState.StrikeState_Card2_ApplyDamage:
				apply_damage(player2, player1)
				active_strike.strike_state = StrikeState.StrikeState_Card2_After
				active_strike.remaining_effect_list = get_all_effects_for_timing("after", player2, card2)
				if game_over:
					active_strike.strike_state = StrikeState.StrikeState_Cleanup
			StrikeState.StrikeState_Card2_After:
				do_remaining_effects(player2, StrikeState.StrikeState_Cleanup)
			StrikeState.StrikeState_Cleanup:
				_append_log_full(Enums.LogType.LogType_Strike, null, "Starting strike cleanup.")
				active_strike.strike_state = StrikeState.StrikeState_Cleanup_Player1Effects
				active_strike.remaining_effect_list = get_all_effects_for_timing("cleanup", active_strike.initiator, active_strike.initiator_card)
				strike_add_transform_option(active_strike.initiator, active_strike.initiator_card)
			StrikeState.StrikeState_Cleanup_Player1Effects:
				do_remaining_effects(active_strike.initiator, StrikeState.StrikeState_Cleanup_Player1EffectsComplete)
			StrikeState.StrikeState_Cleanup_Player1EffectsComplete:
				active_strike.strike_state = StrikeState.StrikeState_Cleanup_Player2Effects
				active_strike.remaining_effect_list = get_all_effects_for_timing("cleanup", active_strike.defender, active_strike.defender_card)
				strike_add_transform_option(active_strike.defender, active_strike.defender_card)
			StrikeState.StrikeState_Cleanup_Player2Effects:
				do_remaining_effects(active_strike.defender, StrikeState.StrikeState_EndOfStrike)
			StrikeState.StrikeState_EndOfStrike:
				_append_log_full(Enums.LogType.LogType_Strike, null, "Starting end of strike effects.")
				active_strike.strike_state = StrikeState.StrikeState_EndOfStrike_Player1Effects
				active_strike.remaining_effect_list = get_all_effects_for_timing("endofstrike", active_strike.initiator, active_strike.initiator_card)
			StrikeState.StrikeState_EndOfStrike_Player1Effects:
				do_remaining_effects(active_strike.initiator, StrikeState.StrikeState_EndOfStrike_Player1EffectsComplete)
			StrikeState.StrikeState_EndOfStrike_Player1EffectsComplete:
				active_strike.strike_state = StrikeState.StrikeState_EndOfStrike_Player2Effects
				active_strike.remaining_effect_list = get_all_effects_for_timing("endofstrike", active_strike.defender, active_strike.defender_card)
			StrikeState.StrikeState_EndOfStrike_Player2Effects:
				do_remaining_effects(active_strike.defender, StrikeState.StrikeState_Cleanup_Complete)
			StrikeState.StrikeState_Cleanup_Complete:
				_umina_restore_shadow_chorus_definitions(active_strike.initiator)
				_umina_restore_shadow_chorus_definitions(active_strike.defender)
				# Handle cleanup effects that cause attack cards to leave play before the standard timing
				handle_strike_attack_cleanup(active_strike.initiator, active_strike.initiator_card)
				handle_strike_attack_cleanup(active_strike.defender, active_strike.defender_card)

				# Remove any Reading effects
				player1.reading_card_id = ""
				player2.reading_card_id = ""

				# Cleanup any continuous boosts.
				active_strike.initiator.cleanup_continuous_boosts()
				active_strike.defender.cleanup_continuous_boosts()

				# Cleanup attacks, if hit, move card to gauge, otherwise move to discard.
				if active_strike.initiator_card in active_strike.cards_in_play:
					strike_send_attack_to_discard_or_gauge(active_strike.initiator, active_strike.initiator_card)
				if active_strike.defender_card in active_strike.cards_in_play:
					strike_send_attack_to_discard_or_gauge(active_strike.defender, active_strike.defender_card)

				# Process any deferred extra attack cards
				for deferred in active_strike.deferred_extra_attack_cards:
					var ea_card = deferred["card"]
					var ea_player = deferred["player"]
					var ea_hit = deferred["hit"]
					var ea_transform = deferred["transform"]
					var ea_always_to_gauge = deferred["always_to_gauge"]
					if ea_card not in active_strike.cards_in_play:
						continue
					if ea_transform:
						_append_log_full(Enums.LogType.LogType_CardInfo, ea_player, "transforms extra attack %s." % _log_card_name(ea_card.definition['display_name']))
						if not ea_player.add_to_transforms(ea_card):
							if ea_hit or ea_always_to_gauge:
								ea_player.add_to_gauge(ea_card)
							else:
								ea_player.add_to_discards(ea_card)
					elif ea_hit or ea_always_to_gauge:
						ea_player.add_to_gauge(ea_card)
					else:
						ea_player.add_to_discards(ea_card)
					active_strike.cards_in_play.erase(ea_card)
				active_strike.deferred_extra_attack_cards.clear()

				assert(active_strike.cards_in_play.size() == 0,
						"ERROR: %s still in play after strike should have been cleaned up" %
								", ".join(active_strike.cards_in_play.map(
										func (card): return "%s" % card)))

				active_strike.strike_state = StrikeState.StrikeState_AttackDiscarded_Player1Effects
				active_strike.remaining_effect_list = active_strike.attack_discarded_effects.get(active_strike.initiator.my_id, [])
			StrikeState.StrikeState_AttackDiscarded_Player1Effects:
				do_remaining_effects(active_strike.initiator, StrikeState.StrikeState_AttackDiscarded_Player1EffectsComplete)
			StrikeState.StrikeState_AttackDiscarded_Player1EffectsComplete:
				active_strike.strike_state = StrikeState.StrikeState_AttackDiscarded_Player2Effects
				active_strike.remaining_effect_list = active_strike.attack_discarded_effects.get(active_strike.defender.my_id, [])
			StrikeState.StrikeState_AttackDiscarded_Player2Effects:
				do_remaining_effects(active_strike.defender, StrikeState.StrikeState_Cleanup_Finalize)
			StrikeState.StrikeState_Cleanup_Finalize:
				# Remove all stat boosts.
				player.strike_stat_boosts.clear()
				opponent.strike_stat_boosts.clear()
				player.active_dynamic_strike_effects.clear()
				opponent.active_dynamic_strike_effects.clear()
				if player.deck_flag("seal_discards_at_turn_start_when_exceeded") and player.exceeded and player.minato_seal_power_bonus > 0:
					player.minato_seal_power_bonus = 0
				if opponent.deck_flag("seal_discards_at_turn_start_when_exceeded") and opponent.exceeded and opponent.minato_seal_power_bonus > 0:
					opponent.minato_seal_power_bonus = 0
				player.gauge_spent_this_strike = 0
				opponent.gauge_spent_this_strike = 0
				player.gauge_cards_spent_this_strike = []
				opponent.gauge_cards_spent_this_strike = []

				# Cleanup UI
				create_event(Enums.EventType.EventType_Strike_Cleanup, player1.my_id, -1)

				active_strike = null
				if game_over:
					change_game_state(Enums.GameState.GameState_GameOver)
				else:
					start_end_turn()
				break

	if game_state == Enums.GameState.GameState_PlayerDecision and decision_info.type == Enums.DecisionType.DecisionType_ForceBoostSustainTopdeck:
		do_topdeck_boost()
	elif game_state == Enums.GameState.GameState_PlayerDecision and decision_info.type == Enums.DecisionType.DecisionType_ForceBoostSustainTopDiscard:
		do_discard_boost()

func strike_add_transform_option(performing_player : Player, card : GameCard):
	assert(active_strike)

	if performing_player.has_card_name_in_zone(card, "transform"):
		return

	# A Shadow Chorus copy only borrows the Dreamlands card's definition for this
	# strike; the card itself is not a transform.
	if performing_player.umina_shadow_chorus_restore.has(card.id):
		return

	var hit = active_strike.player1_hit
	if active_strike.get_player(2) == performing_player:
		hit = active_strike.player2_hit

	if hit and (card.definition['boost']['boost_type'] == "transform" or performing_player.can_treat_card_as_transform(card)):
		var added_effect = {
			"card_id": -1,
			"effect_type": StrikeEffects.Choice,
			StrikeEffects.Choice: [
				{
					"effect_type": StrikeEffects.TransformAttack,
					"card_name": card.definition['display_name'],
					"card_id": card.id
				},
				{ "effect_type": StrikeEffects.Pass }
			]
		}
		add_remaining_effect(added_effect)

func handle_strike_attack_immediate_removal(performing_player : Player):
	var other_player = _get_player(get_other_player(performing_player.my_id))
	var card = active_strike.get_player_card(performing_player)
	var card_name = card.definition['display_name']

	# NOTE: Currently, active strike will still have this card set as the active_strike player card.
	# Potentially removing that may break things.
	# As long as all state/stats is correctly updated though, it should be okay
	# unless some card effect that references something on that card and it should
	# behave differently if the strike card is gone.

	change_stats_when_attack_leaves_play(performing_player)

	if performing_player.strike_stat_boosts.discard_attack_now:
		# No logline since there will be a log about this in the effect that causes it.
		performing_player.add_to_discards(card)
		active_strike.cards_in_play.erase(card)
	elif performing_player.strike_stat_boosts.move_strike_to_opponent_gauge:
		_append_log_full(Enums.LogType.LogType_CardInfo, other_player, "adds the opponent's attack %s to their Gauge!" % _log_card_name(card_name))
		other_player.add_to_gauge(card)
		active_strike.cards_in_play.erase(card)
	elif performing_player.strike_stat_boosts.return_attack_to_hand:
		_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "returns their attack %s to their hand." % _log_card_name(card_name))
		performing_player.add_to_hand(card, true)
		active_strike.cards_in_play.erase(card)
	elif performing_player.strike_stat_boosts.move_strike_to_opponent_boosts:
		_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "'s attack %s is set as a continuous boost for %s." % [_log_card_name(card_name), other_player.name])
		other_player.add_to_continuous_boosts(card)
		other_player.sustained_boosts.append(card.id)
		active_strike.cards_in_play.erase(card)
	elif performing_player.strike_stat_boosts.move_strike_to_boosts:
		_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "'s attack %s is set as a continuous boost." % _log_card_name(card_name))
		performing_player.add_to_continuous_boosts(card)
		if performing_player.strike_stat_boosts.move_strike_to_boosts_sustain:
			performing_player.sustained_boosts.append(card.id)
		active_strike.cards_in_play.erase(card)
	elif performing_player.strike_stat_boosts.attack_to_topdeck_on_cleanup:
		_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "returns their attack %s to the top of their deck." % _log_card_name(card_name))
		performing_player.add_to_top_of_deck(card, true)
		active_strike.cards_in_play.erase(card)
	elif performing_player.strike_stat_boosts.always_add_to_overdrive:
		_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "adds their attack %s to overdrive." % _log_card_name(card_name))
		performing_player.add_to_overdrive(card)
		active_strike.cards_in_play.erase(card)
	else:
		assert(false, "ERROR: Unexpected call to attack removal but state doesn't match.")

func handle_strike_attack_cleanup(performing_player : Player, card):
	var card_name = card.definition['display_name']

	if card not in active_strike.cards_in_play:
		# Already removed from play mid-strike
		return

	if performing_player.is_set_aside_card(card.id) or card.id == performing_player.face_attack_set_aside_return_card_id:
		_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "sets aside their attack %s." % _log_card_name(card_name))
		if not performing_player.is_set_aside_card(card.id):
			performing_player.add_to_set_aside(card)
		performing_player.face_attack_set_aside_return_card_id = -1
		create_event(Enums.EventType.EventType_SetCardAside, performing_player.my_id, card.id)
		active_strike.cards_in_play.erase(card)
	elif performing_player.strike_stat_boosts.seal_attack_on_cleanup:
		_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "seals their attack %s." % _log_card_name(card_name))
		do_seal_effect(performing_player, card.id, "")
		active_strike.cards_in_play.erase(card)
	elif performing_player.strike_stat_boosts.discard_attack_on_cleanup:
		_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "discards their attack %s." % _log_card_name(card_name))
		performing_player.add_to_discards(card)
		active_strike.cards_in_play.erase(card)
	elif performing_player.strike_stat_boosts.return_attack_to_hand:
		_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "returns their attack %s to their hand." % _log_card_name(card_name))
		performing_player.add_to_hand(card, true)
		active_strike.cards_in_play.erase(card)

func strike_send_attack_to_discard_or_gauge(performing_player : Player, card):
	var hit = active_strike.player1_hit
	var stat_boosts = performing_player.strike_stat_boosts
	if active_strike.get_player(2) == performing_player:
		hit = active_strike.player2_hit
	# Extra attack card: use extra_attack_hit
	if active_strike.extra_attack_data and active_strike.extra_attack_data.extra_attack_card == card:
		hit = active_strike.extra_attack_data.extra_attack_hit
	var card_name = card.definition['display_name']

	if performing_player.strike_stat_boosts.move_strike_to_transforms:
		_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "transforms their attack %s." % _log_card_name(card_name))
		if performing_player.can_treat_card_as_transform(card):
			card.definition["replaced_boost"] = card.definition["boost"].duplicate(true)
			card.definition["boost"] = _make_tournelouse_normal_transform_boost(card)
		if not performing_player.add_to_transforms(card):
			if hit or stat_boosts.always_add_to_gauge:
				performing_player.add_to_gauge(card)
			else:
				performing_player.add_to_discards(card)
	elif hit or stat_boosts.always_add_to_gauge:
		_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "adds their attack %s to gauge." % _log_card_name(card_name))
		performing_player.add_to_gauge(card)
	else:
		_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "discards their attack %s." % _log_card_name(card_name))
		performing_player.add_to_discards(card)
		if active_strike.strike_state == StrikeState.StrikeState_Cleanup_Complete and performing_player.is_card_in_discards(card.id):
			active_strike.attack_discarded_effects[performing_player.my_id] = get_all_effects_for_timing("attack_discarded", performing_player, card)
	active_strike.cards_in_play.erase(card)

func begin_extra_attack(performing_player : Player, card_id : int):
	assert(active_strike)
	# The player is mid-strike and playing an extra attack card.
	# These are the steps of extra attack:
	# * Pay its cost.
	# * Put it into play, gaining any Armor, Guard, and passive effects on it.
	# * Perform its Before effects, then check its Range.
	# * If it hit, perform its Hit effects.
	# * If it hit, deal damage equal to its printed Power.
	# * Perform its After effects.
	# * At the end of the Strike, if the additional attack hit, add it to your Gauge. Otherwise, discard it.
	# * Note that bonuses and effects that apply to your attack (e.g., Continuous Boost effects such as "+2 Power") only apply to your initial attack unless they specify "Your attacks have [...]" (as the Graviton does).
	#
	# Since the strike is still active, there is a hook in continue_resolve_strike
	# that goes to continue_extra_attack if there is an extra attack active.
	# This way all things that work during strikes will also work during extra attacks.
	#
	# As you gain passive effects, those will go straight into strike_stat_boosts.
	# However, for damage calculation, subtract the saved power bonus as that does not apply.
	# Also, for hit calculation range bonuses do not apply.
	#

	# Also extra attacks can happen inside of extra attacks, so do a linked list thing to handle that
	if active_strike.extra_attack_in_progress:
		var new_extra_attack_data = ExtraAttackData.new()
		new_extra_attack_data.extra_attack_parent = active_strike.extra_attack_data
		active_strike.extra_attack_data = new_extra_attack_data
	else:
		active_strike.extra_attack_in_progress = true
		# Save zsolt_max_damage before reset (PlayAttackFromHand may have set it)
		# Don't save zsolt_extra_transform — each extra attack's transform choice is independent
		var saved_zsolt_max_damage = active_strike.extra_attack_data.zsolt_max_damage_1
		active_strike.extra_attack_data.reset()
		active_strike.extra_attack_data.zsolt_max_damage_1 = saved_zsolt_max_damage
	active_strike.extra_attack_data.extra_attack_card = card_db.get_card(card_id)
	active_strike.extra_attack_data.extra_attack_player = performing_player
	active_strike.extra_attack_data.extra_attack_previous_attack_power_bonus = performing_player.strike_stat_boosts.power
	active_strike.extra_attack_data.extra_attack_previous_attack_speed_bonus = performing_player.strike_stat_boosts.speed
	active_strike.extra_attack_data.extra_attack_previous_attack_range_effects = performing_player.strike_stat_boosts.range_effects
	# Zsolt awaken: skip cost payment
	if active_strike.extra_attack_data.zsolt_max_damage_1:
		active_strike.extra_attack_data.extra_attack_state = ExtraAttackState.ExtraAttackState_DuringStrikeBonuses
	else:
		active_strike.extra_attack_data.extra_attack_state = ExtraAttackState.ExtraAttackState_PayCosts
	active_strike.extra_attack_data.extra_attack_hit = false

	# Other relevant passives that need to be undone.
	# If other extra attack characters are added, consider what else might be needed.
	# For example: If an extra attack character can have positive power bonus boosts, those need to be removed too.
	performing_player.strike_stat_boosts.ignore_armor = false
	performing_player.strike_stat_boosts.ignore_guard = false

	# Extra attacks are unaffected by the attack_does_not_hit effect from hitting Nirvana or the effect on Block.
	performing_player.strike_stat_boosts.attack_does_not_hit = false
	performing_player.strike_stat_boosts.overwrite_total_power = false

	# This can happen with more After effects to resolve.
	# This should be fine as we use a different remaining effects list.
	# Also, nothing that uses active_strike.effects_resolved_in_timing should be active.
	# If a new timing is added for extra attacks, then more state may need to be preserved.
	active_strike.effects_resolved_in_timing = 0
	active_strike.extra_attack_data.extra_attack_remaining_effects = []

	# Remove the card from the hand, it is now in the striking area.
	# Notify via an event.
	performing_player.remove_card_from_hand(card_id, true, false)
	create_event(Enums.EventType.EventType_Strike_Started_ExtraAttack, performing_player.my_id, card_id, "")

	var card_name = card_db.get_card_name(card_id)
	_append_log_full(Enums.LogType.LogType_Strike, performing_player, "performs an extra attack with %s." % [_log_card_name(card_name)])

	continue_resolve_strike()

func continue_extra_attack():
	change_game_state(Enums.GameState.GameState_Strike_Processing)

	var attacker_player = active_strike.extra_attack_data.extra_attack_player
	var attacker_card = active_strike.extra_attack_data.extra_attack_card
	var defender_player = _get_player(get_other_player(attacker_player.my_id))

	while true:
		if game_over:
			change_game_state(Enums.GameState.GameState_GameOver)
			break

		if game_state == Enums.GameState.GameState_PlayerDecision:
			var player_name = get_player_name(decision_info.player)
			printlog("EXTRA ATTACK: Pausing for decision %s %s" % [player_name, Enums.DecisionType.keys()[decision_info.type]])
			break

		printlog("EXTRA ATTACK: processing state %s " % [ExtraAttackState.keys()[active_strike.extra_attack_data.extra_attack_state]])
		match active_strike.extra_attack_data.extra_attack_state:
			ExtraAttackState.ExtraAttackState_PayCosts:
				# Ask player to pay for this card if applicable.
				ask_for_cost(attacker_player, attacker_card, ExtraAttackState.ExtraAttackState_DuringStrikeBonuses)
			ExtraAttackState.ExtraAttackState_DuringStrikeBonuses:
				do_effects_for_timing("during_strike", attacker_player, attacker_card, ExtraAttackState.ExtraAttackState_Activation, true)
			ExtraAttackState.ExtraAttackState_Activation:
				# Gain armor/guard from the card.
				attacker_player.strike_stat_boosts.armor += get_card_stat(attacker_player, attacker_card, "armor")
				attacker_player.strike_stat_boosts.guard += get_card_stat(attacker_player, attacker_card, "guard")
				# Do the attack starting at Before.
				active_strike.extra_attack_data.extra_attack_state = ExtraAttackState.ExtraAttackState_Before
				active_strike.extra_attack_data.extra_attack_remaining_effects = get_all_effects_for_timing("before", attacker_player, attacker_card, true, true)
			ExtraAttackState.ExtraAttackState_Before:
				do_remaining_effects(attacker_player, ExtraAttackState.ExtraAttackState_DetermineHit)
			ExtraAttackState.ExtraAttackState_DetermineHit:
				var hit = determine_if_attack_hits(attacker_player, defender_player, attacker_card)
				if hit:
					active_strike.extra_attack_data.extra_attack_hit = true
					active_strike.extra_attack_data.extra_attack_state = ExtraAttackState.ExtraAttackState_Hit
					active_strike.extra_attack_data.extra_attack_remaining_effects = get_all_effects_for_timing("hit", attacker_player, attacker_card, true, true)
				else:
					active_strike.extra_attack_data.extra_attack_state = ExtraAttackState.ExtraAttackState_After
					active_strike.extra_attack_data.extra_attack_remaining_effects = get_all_effects_for_timing("after", attacker_player, attacker_card, true, true)
			ExtraAttackState.ExtraAttackState_Hit:
				do_remaining_effects(attacker_player, ExtraAttackState.ExtraAttackState_Hit_Response)
			ExtraAttackState.ExtraAttackState_Hit_Response:
				var incoming_damage = calculate_damage(attacker_player, defender_player)
				do_hit_response_effects(attacker_player, defender_player, incoming_damage, active_strike.extra_attack_data.extra_attack_hit_response_state, ExtraAttackState.ExtraAttackState_Hit_ApplyDamage)
			ExtraAttackState.ExtraAttackState_Hit_ApplyDamage:
				apply_damage(attacker_player, defender_player)
				active_strike.extra_attack_data.extra_attack_state = ExtraAttackState.ExtraAttackState_After
				active_strike.extra_attack_data.extra_attack_remaining_effects = get_all_effects_for_timing("after", attacker_player, attacker_card, true, true)
				if game_over:
					active_strike.strike_state = ExtraAttackState.ExtraAttackState_Cleanup
			ExtraAttackState.ExtraAttackState_After:
				do_remaining_effects(attacker_player, ExtraAttackState.ExtraAttackState_Cleanup)
			ExtraAttackState.ExtraAttackState_Cleanup:
				active_strike.extra_attack_data.extra_attack_state = ExtraAttackState.ExtraAttackState_CleanupEffects
				active_strike.extra_attack_data.extra_attack_remaining_effects = get_all_effects_for_timing("cleanup", attacker_player, attacker_card, true, true)
				# Extra attack transform option (skip if transform zone already has same name)
				if attacker_card.definition['boost']['boost_type'] == "transform" \
						and active_strike.extra_attack_data.extra_attack_hit \
						and not attacker_player.has_card_name_in_zone(attacker_card, "transform"):
					var added_effect = {
						"card_id": -1,
						"effect_type": StrikeEffects.Choice,
						"choice": [
							{ "effect_type": StrikeEffects.ZsoltTransformExtra, "card_name": attacker_card.definition['display_name'], "card_id": attacker_card.id, "_choice_text": "Transform" },
							{ "effect_type": StrikeEffects.Pass }
						]
					}
					active_strike.extra_attack_data.extra_attack_remaining_effects.append(added_effect)
			ExtraAttackState.ExtraAttackState_CleanupEffects:
				do_remaining_effects(attacker_player, ExtraAttackState.ExtraAttackState_Complete)
			ExtraAttackState.ExtraAttackState_Complete:
				var card_name = attacker_card.definition['display_name']
				# Zsolt: defer to main strike cleanup (needed for transform choice)
				if active_strike.extra_attack_data.zsolt_max_damage_1:
					if attacker_card not in active_strike.cards_in_play:
						active_strike.cards_in_play.append(attacker_card)
					if attacker_player.strike_stat_boosts.move_strike_to_transforms:
						_append_log_full(Enums.LogType.LogType_CardInfo, attacker_player, "will transform their extra attack %s." % _log_card_name(card_name))
					_append_log_full(Enums.LogType.LogType_CardInfo, attacker_player, "extra attack deals max 1 damage.")
					# Clear awaken offered flag so second extra attack can trigger
					attacker_player.zsolt_awaken_offered = false
					# Record for cleanup processing (handles multiple extra attacks)
					var deferred_entry = {
						"card": attacker_card,
						"player": attacker_player,
						"hit": active_strike.extra_attack_data.extra_attack_hit,
						"transform": attacker_card.definition.get("boost", {}).get("boost_type") == "transform" \
								and (active_strike.extra_attack_data.zsolt_extra_transform \
								or attacker_player.strike_stat_boosts.move_strike_to_transforms),
						"always_to_gauge": active_strike.extra_attack_data.extra_attack_always_go_to_gauge
					}
					active_strike.deferred_extra_attack_cards.append(deferred_entry)
				else:
					# Non-Zsolt: immediate cleanup (original behavior)
					if active_strike.extra_attack_data.extra_attack_hit or active_strike.extra_attack_data.extra_attack_always_go_to_gauge:
						_append_log_full(Enums.LogType.LogType_CardInfo, attacker_player, "adds their extra attack %s to gauge." % _log_card_name(card_name))
						attacker_player.add_to_gauge(attacker_card)
					else:
						_append_log_full(Enums.LogType.LogType_CardInfo, attacker_player, "discards their extra attack %s." % _log_card_name(card_name))
						attacker_player.add_to_discards(attacker_card)
					active_strike.cards_in_play.erase(attacker_card)

				# Finally, resume the original strike (unless there was another extra attack to deal with).
				if game_over:
					change_game_state(Enums.GameState.GameState_GameOver)
				else:
					if active_strike.extra_attack_data.extra_attack_parent:
						active_strike.extra_attack_data = active_strike.extra_attack_data.extra_attack_parent
						# surely this won't change the attacking player
						attacker_card = active_strike.extra_attack_data.extra_attack_card
						continue
					else:
						active_strike.extra_attack_in_progress = false
						continue_resolve_strike()
				break

func determine_if_attack_hits(attacker_player : Player, defender_player : Player, card : GameCard):
	var card_name = card_db.get_card_name(card.id)
	if attacker_player.strike_stat_boosts.calculate_range_from_buddy:
		var buddy_location = attacker_player.get_buddy_location(attacker_player.strike_stat_boosts.calculate_range_from_buddy_id)
		var buddy_name = attacker_player.get_buddy_name(attacker_player.strike_stat_boosts.calculate_range_from_buddy_id)
		_append_log_full(Enums.LogType.LogType_Strike, null, "Range check: attacking from %s's %s (space %s) to %s (space %s)." % [attacker_player.name, buddy_name, buddy_location, defender_player.name, defender_player.arena_location])
	elif attacker_player.strike_stat_boosts.calculate_range_from_space != -1:
		_append_log_full(Enums.LogType.LogType_Strike, null, "Range check: %s attacking from space %s to %s (space %s)." % [attacker_player.name, attacker_player.strike_stat_boosts.calculate_range_from_space, defender_player.name, defender_player.arena_location])
	else:
		_append_log_full(Enums.LogType.LogType_Strike, null, "Range check: attacking from %s (space %s) to %s (space %s)." % [attacker_player.name, attacker_player.arena_location, defender_player.name, defender_player.arena_location])

	if in_range(attacker_player, defender_player, card, true) and not card.definition['id'] in attacker_player.cards_that_will_not_hit:
		_append_log_full(Enums.LogType.LogType_Strike, attacker_player, "hits with %s!" % _log_card_name(card_name))
		return true
	else:
		var extra_details = ""
		if card.definition['id'] in attacker_player.cards_that_will_not_hit:
			extra_details = "the named card "
		_append_log_full(Enums.LogType.LogType_Strike, attacker_player, "misses with %s%s!" % [extra_details, _log_card_name(card_name)])
		create_event(Enums.EventType.EventType_Strike_Miss, attacker_player.my_id, 0)
		return false

func do_topdeck_boost():
	var performing_player = _get_player(active_strike.remaining_forced_boosts_player_id)
	performing_player.sustain_next_boost = active_strike.remaining_forced_boosts_sustaining
	active_strike.remaining_forced_boosts -= 1

	performing_player.draw(1, true)
	change_game_state(Enums.GameState.GameState_PlayerDecision)
	decision_info.type = Enums.DecisionType.DecisionType_BoostNow
	do_boost(performing_player, performing_player.hand[performing_player.hand.size()-1].id)

func do_discard_boost():
	var performing_player = _get_player(active_strike.remaining_forced_boosts_player_id)
	performing_player.sustain_next_boost = active_strike.remaining_forced_boosts_sustaining
	active_strike.remaining_forced_boosts -= 1

	var boost_card_id = performing_player.get_top_continuous_boost_in_discard()
	performing_player.move_card_from_discard_to_hand(boost_card_id)
	change_game_state(Enums.GameState.GameState_PlayerDecision)
	decision_info.type = Enums.DecisionType.DecisionType_BoostNow
	do_boost(performing_player, boost_card_id)

func begin_resolve_boost(performing_player : Player, card_id : int, additional_boost_ids = [], shuffle_discard_after : bool = false, overwrite_current_active : bool = false):

	# If boosting multiple cards, treat as parent boosts to "queue" them
	var more_boosts_to_play = true
	while more_boosts_to_play:
		var new_boost = Boost.new()
		if active_boost:
			if overwrite_current_active:
				new_boost.action_after_boost = active_boost.action_after_boost
				new_boost.strike_after_boost = active_boost.strike_after_boost
				new_boost.strike_after_boost_opponent_first = active_boost.strike_after_boost_opponent_first
				new_boost.strike_after_boost_auto_strike = active_boost.strike_after_boost_auto_strike
				new_boost.queued_boosts = active_boost.queued_boosts
				new_boost.strike_after_boost_stored_id = active_boost.strike_after_boost_stored_id
			else:
				new_boost.parent_boost = active_boost

		active_boost = new_boost
		active_boost.playing_player = performing_player
		active_boost.card = card_db.get_card(card_id)
		active_boost.shuffle_discard_on_cleanup = shuffle_discard_after
		active_boost.boosted_from_gauge = performing_player.is_card_in_gauge(card_id)

		var secret = active_boost.card.definition["boost"].get("facedown", false)
		var boosted_from_hand = performing_player.is_card_in_hand(card_id)
		performing_player.remove_card_from_hand(card_id, not secret, false)
		if secret and boosted_from_hand:
			performing_player.on_hand_boost_facedown(card_id)
		performing_player.remove_card_from_gauge(card_id)
		performing_player.remove_card_from_discards(card_id)
		# Renea exceed: track briefcase boost usage (check before removal)
		var renea_was_in_set_aside = performing_player.is_card_in_set_aside(card_id)
		performing_player.remove_card_from_set_aside(card_id)
		performing_player.remove_card_from_deck(card_id)
		if renea_was_in_set_aside and performing_player.deck_flag("boost_from_stored_zone_grants_action_when_exceeded") and performing_player.exceeded:
			if not performing_player.renea_boost_from_briefcase_used:
				performing_player.renea_boost_from_briefcase_used = true
				performing_player.bonus_actions = 1
		var facedown = active_boost.card.definition["boost"].get("facedown")
		create_event(Enums.EventType.EventType_Boost_Played, performing_player.my_id, card_id, "", facedown)

		if additional_boost_ids:
			card_id = additional_boost_ids.pop_front()
			# Must offset effects_resolved because the boost-chaining functionality assumes that
			#  boost_aditional will be an effect of the boost itself
			active_boost.effects_resolved -= 1
		else:
			more_boosts_to_play = false

	# Resolve all immediate/now effects
	# If continuous, put it into continous boost tracking.
	resolving_boost_before_queue = true
	continue_resolve_boost()

func _do_boost_this_then_sustain(performing_player : Player, card_id : int, effect):
	var card_name = card_db.get_card_name(card_id)
	performing_player.strike_stat_boosts.move_strike_to_boosts = true
	if 'dont_sustain' in effect: # Should eventually rename effect to be more general
		performing_player.strike_stat_boosts.move_strike_to_boosts_sustain = not effect['dont_sustain']
	var and_sustain_str = ""
	if performing_player.strike_stat_boosts.move_strike_to_boosts_sustain:
		and_sustain_str = " and sustains"
	_append_log_full(Enums.LogType.LogType_Effect, performing_player, "boosts%s %s." % [and_sustain_str, _log_card_name(card_name)])
	# This removes the attack from play, so it needs to affect stats.
	handle_strike_attack_immediate_removal(performing_player)
	if 'boost_effect' in effect:
		var boost_effect = effect['boost_effect']
		do_effect_if_condition_met(performing_player, card_id, boost_effect, null)

func _finish_strike_card_conversion_boost():
	var conversion_boost = active_boost
	var performing_player = conversion_boost.playing_player
	var card = conversion_boost.card
	active_boost = null
	change_game_state(Enums.GameState.GameState_Strike_Processing)
	if conversion_boost.boost_negated:
		_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "'s attack %s is discarded instead of being boosted." % _log_card_name(card.definition['display_name']))
		performing_player.strike_stat_boosts.discard_attack_now = true
		handle_strike_attack_immediate_removal(performing_player)
	else:
		_do_boost_this_then_sustain(performing_player, card.id, conversion_boost.strike_card_conversion_effect)

	if conversion_boost.strike_card_conversion_resume_strike and game_state != Enums.GameState.GameState_PlayerDecision:
		active_strike.effects_resolved_in_timing += 1
		continue_resolve_strike()

func continue_resolve_boost():
	if game_state in [Enums.GameState.GameState_WaitForStrike, Enums.GameState.GameState_Strike_Opponent_Set_First, Enums.GameState.GameState_AutoStrike]:
		active_boost.strike_after_boost = true
		if game_state == Enums.GameState.GameState_Strike_Opponent_Set_First:
			active_boost.strike_after_boost_opponent_first = true
		if game_state == Enums.GameState.GameState_AutoStrike:
			active_boost.strike_after_boost_auto_strike = true
	change_game_state(Enums.GameState.GameState_Boost_Processing)

	var effects = card_db.get_card_boost_effects_now_immediate(active_boost.card)
	# Renea: face-down continuous boosts skip now/immediate effects until reveal
	if active_boost.playing_player.deck_flag("facedown_boosts_delay_effects") and active_boost.card.definition["boost"].get("facedown"):
		effects = []
	var character_effects = active_boost.playing_player.get_on_boost_effects(active_boost.card)
	var other_player = _get_player(get_other_player(active_boost.playing_player.my_id))
	var counter_effects = other_player.get_counter_boost_effects()
	if active_boost.card.definition['boost'].get('cannot_discard', false):
		# Counters negate (discard) the boost, so boosts that cannot be discarded (e.g. King's decrees) can't be countered.
		counter_effects = []
	while true:
		if game_state in [Enums.GameState.GameState_WaitForStrike, Enums.GameState.GameState_Strike_Opponent_Set_First, Enums.GameState.GameState_AutoStrike]:
			active_boost.strike_after_boost = true
			if game_state == Enums.GameState.GameState_Strike_Opponent_Set_First:
				active_boost.strike_after_boost_opponent_first = true
			if game_state == Enums.GameState.GameState_AutoStrike:
				active_boost.strike_after_boost_auto_strike = true

		if not active_boost.checked_counter and not active_boost.boost_negated:
			if active_boost.counters_resolved < len(counter_effects):
				var effect = counter_effects[active_boost.counters_resolved]
				do_effect_if_condition_met(other_player, -1, effect, null)
				if game_state == Enums.GameState.GameState_PlayerDecision:
					break

				active_boost.counters_resolved += 1
				# Finish all counters before any boost effect resolves.
				continue
			else:
				active_boost.checked_counter = true
		if active_boost.strike_card_conversion_effect != null:
			_finish_strike_card_conversion_boost()
			return
		if active_boost.boost_negated and active_boost.effects_resolved < len(effects) + len(character_effects):
			active_boost.checked_counter = true
			active_boost.effects_resolved = len(effects) + len(character_effects)

		if active_boost.effects_resolved < len(effects):
			var effect = effects[active_boost.effects_resolved]
			do_effect_if_condition_met(active_boost.playing_player, active_boost.card.id, effect, null)
			if game_state == Enums.GameState.GameState_PlayerDecision:
				break

			active_boost.effects_resolved += 1
		elif active_boost.effects_resolved < len(effects) + len(character_effects):
			# Resolve character effects.
			var character_effect_index = active_boost.effects_resolved - len(effects)
			var effect = character_effects[character_effect_index]
			do_effect_if_condition_met(active_boost.playing_player, active_boost.card.id, effect, null)
			if game_state == Enums.GameState.GameState_PlayerDecision:
				break

			active_boost.effects_resolved += 1

		elif active_boost.effects_resolved < len(effects) + len(character_effects) + 1:
			# After all effects are resolved, discard/move the card then check for cancel.
			boost_finish_resolving_card(active_boost.playing_player)
			active_boost.effects_resolved += 1
			# A boost cleanup effect (e.g. Syrus replaying an immediate boost as a
			# facedown continuous boost with a Now effect) may require a player decision.
			if game_state == Enums.GameState.GameState_PlayerDecision:
				break
			if not active_boost.boost_negated or active_boost.allow_cancel_after_negate:
				if active_boost.playing_player.can_cancel(active_boost.card) and not active_boost.strike_after_boost:
					var cancel_cost = card_db.get_card_cancel_cost(active_boost.card.id)
					change_game_state(Enums.GameState.GameState_PlayerDecision)
					decision_info.type = Enums.DecisionType.DecisionType_BoostCancel
					decision_info.player = active_boost.playing_player.my_id
					decision_info.choice = cancel_cost
					create_event(Enums.EventType.EventType_Boost_CancelDecision, active_boost.playing_player.my_id, cancel_cost)
					break
		else:
			if not active_boost.parent_boost:
				resolving_boost_before_queue = false
				do_queued_effects(active_boost.playing_player)
			# If do_queued_effects put us in PlayerDecision, the caller
			# (e.g. do_choose_from_topdeck with "boost"/"strike") needs the
			# boost cleaned up before proceeding. Force cleanup here so
			# active_boost doesn't leak into the next action.
			if game_state == Enums.GameState.GameState_PlayerDecision and active_boost.action_after_boost:
				boost_play_cleanup(active_boost.playing_player)
			if game_state == Enums.GameState.GameState_PlayerDecision:
				break

			if active_boost:
				boost_play_cleanup(active_boost.playing_player)
			break

		if game_over:
			break

	# Safety net: if the loop exited without boost_play_cleanup (e.g. via
	# do_queued_effects PlayerDecision break above AND action_after_boost
	# not set), and active_boost is somehow still dangling, detach it to
	# prevent parent_boost nesting in subsequent do_boost calls.
	# Never run while paused for a player decision: the pending decision will
	# re-enter continue_resolve_boost() and clean up the boost normally. Forcing
	# cleanup / a state change here would discard the pending decision and leave
	# the game unable to resolve it (e.g. a boost with a choice played mid-strike).
	if active_boost and not active_boost.parent_boost and not active_boost.action_after_boost \
			and game_state != Enums.GameState.GameState_PlayerDecision:
		if not active_strike:
			boost_play_cleanup(active_boost.playing_player)
		elif active_strike:
			active_boost = null
			change_game_state(Enums.GameState.GameState_Strike_Processing)

func boost_finish_resolving_card(performing_player : Player):
	# Reset effect source tracking for next action
	_last_effect_source_player_id = -1
	# Syrus: immediate boosts are re-played face-down as continuous boosts
	# using the deck's replacement boost definition.
	var syrus_should_replace = false
	var syrus_replacement_def = null
	var syrus_boost_name = ""
	if performing_player.deck_flag("immediate_boosts_become_replacement") \
			and active_boost.card.definition['boost']['boost_type'] == "immediate" \
			and not active_boost.discard_on_cleanup \
			and not active_boost.discarded_already:
		syrus_should_replace = true
		syrus_boost_name = active_boost.card.definition['display_name']
		if performing_player.exceeded:
			syrus_replacement_def = performing_player.get_exceeded_replacement_boost_definition()
		else:
			syrus_replacement_def = performing_player.get_replacement_boost_definition()
	# Pooky: Zol's Secret Recipe redirects a paid-for immediate boost into a
	# facedown "Zol's Brew" continuous boost (no effects) instead of the discard.
	var pooky_zols_should_replace = false
	if performing_player.pooky_zols_target_id == active_boost.card.id \
			and active_boost.card.definition['boost']['boost_type'] == "immediate" \
			and not active_boost.discard_on_cleanup \
			and not active_boost.seal_on_cleanup \
			and not active_boost.discarded_already:
		pooky_zols_should_replace = true
	# All boost immediate/now effects are done.
	# If continuous, add to player.
	# If immediate, add to discard.
	if active_boost.card.definition['boost']['boost_type'] == "continuous" and not active_boost.discard_on_cleanup:
		performing_player.add_to_continuous_boosts(active_boost.card)
		if active_strike:
			# Do the during_strike effects and add any before effects to the remaining effects list.
			for effect in active_boost.card.definition['boost']['effects']:
				if effect['timing'] == "during_strike" and not effect.get('dynamic', false):
					do_effect_if_condition_met(performing_player, active_boost.card.id, effect, null)
			performing_player.update_dynamic_during_strike_effects()

		if performing_player.sustain_next_boost:
			performing_player.sustained_boosts.append(active_boost.card.id)
			_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "set and sustained %s as a continuous boost." % _get_boost_and_card_name(active_boost.card))
		else:
			_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "set %s as a continuous boost." % _get_boost_and_card_name(active_boost.card))
	elif not active_boost.discarded_already:
		if active_boost.seal_on_cleanup and syrus_should_replace:
			# Memories seals the replay only after its Now effects resolve.
			pass
		elif active_boost.seal_on_cleanup:
			_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "seals the boosted card %s." % active_boost.card.definition['display_name'])
			do_seal_effect(performing_player, active_boost.card.id, "")
		elif active_boost.strike_after_boost_auto_strike:
			performing_player.add_to_set_aside(active_boost.card)
		elif active_boost.card.id in active_boost.cleanup_to_gauge_card_ids:
			_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "adds the boosted card %s to gauge." % active_boost.card.definition['display_name'])
			performing_player.add_to_gauge(active_boost.card)
		elif active_boost.card.id in active_boost.cleanup_to_hand_card_ids:
			_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "returns the boosted card %s to hand." % active_boost.card.definition['display_name'])
			performing_player.add_to_hand(active_boost.card, true)
		else:
			_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "discards the boosted card %s." % active_boost.card.definition['display_name'])
			performing_player.add_to_discards(active_boost.card)

	if syrus_should_replace and syrus_replacement_def != null:
		performing_player.remove_card_from_discards(active_boost.card.id)
		active_boost.card.definition["replaced_boost"] = active_boost.card.definition["boost"]
		active_boost.card.definition["boost"] = syrus_replacement_def.duplicate(true)
		performing_player.add_to_continuous_boosts(active_boost.card)
		_append_log_full(Enums.LogType.LogType_Effect, performing_player, "replays %s as a facedown continuous boost." % _log_card_name(syrus_boost_name))
		for effect in active_boost.card.definition['boost']['effects']:
			if effect['timing'] == "now" or (active_strike and effect['timing'] == "during_strike"):
				do_effect_if_condition_met(performing_player, active_boost.card.id, effect, null)
				if game_state == Enums.GameState.GameState_PlayerDecision:
					break

	if pooky_zols_should_replace:
		performing_player.pooky_zols_target_id = -1
		var pooky_zols_boost_name = active_boost.card.definition['display_name']
		performing_player.remove_card_from_discards(active_boost.card.id)
		active_boost.card.definition["replaced_boost"] = active_boost.card.definition["boost"]
		active_boost.card.definition["boost"] = {
			"boost_type": "continuous",
			"facedown": true,
			"force_cost": 0,
			"cancel_cost": -1,
			"display_name": "Zol's Brew",
			"effects": []
		}
		performing_player.add_to_continuous_boosts(active_boost.card)
		_append_log_full(Enums.LogType.LogType_Effect, performing_player, "Zol's Secret Recipe places %s as a facedown continuous boost." % _log_card_name(pooky_zols_boost_name))

	performing_player.sustain_next_boost = false
	if game_state in [Enums.GameState.GameState_WaitForStrike, Enums.GameState.GameState_Strike_Opponent_Set_First,  Enums.GameState.GameState_AutoStrike]:
		active_boost.strike_after_boost = true
		if game_state == Enums.GameState.GameState_Strike_Opponent_Set_First:
			active_boost.strike_after_boost_opponent_first = true
		if game_state == Enums.GameState.GameState_AutoStrike:
			active_boost.strike_after_boost_auto_strike = true

func boost_play_cleanup(performing_player : Player):
	if active_boost.seal_on_cleanup and performing_player.is_card_in_continuous_boosts(active_boost.card.id):
		handle_strike_effect(active_boost.card.id, {"effect_type": StrikeEffects.SealThisBoost}, performing_player)

	# Account for boosts that played other boosts
	if active_boost.parent_boost:
		if active_strike:
			_boost_play_cleanup_update_effects(performing_player)

		# Pass on any relevant fields.
		active_boost.parent_boost.action_after_boost = active_boost.parent_boost.action_after_boost or active_boost.action_after_boost
		active_boost.parent_boost.strike_after_boost = active_boost.parent_boost.strike_after_boost or active_boost.strike_after_boost
		active_boost.parent_boost.strike_after_boost_opponent_first = active_boost.parent_boost.strike_after_boost_opponent_first or active_boost.strike_after_boost_opponent_first
		active_boost.parent_boost.strike_after_boost_auto_strike = active_boost.parent_boost.strike_after_boost_auto_strike or active_boost.strike_after_boost_auto_strike
		active_boost.parent_boost.queued_boosts = active_boost.queued_boosts
		active_boost.parent_boost.strike_after_boost_stored_id = active_boost.strike_after_boost_stored_id

		# Go back to the parent boost.
		active_boost = active_boost.parent_boost
		active_boost.effects_resolved += 1
		continue_resolve_boost()
		return

	if active_boost.queued_boosts:
		var next_boost_id = active_boost.queued_boosts.pop_front()
		begin_resolve_boost(performing_player, next_boost_id, [], active_boost.shuffle_discard_on_cleanup, true)
		return

	if active_boost.shuffle_discard_on_cleanup:
		var shuffle_effect = { "effect_type": StrikeEffects.ShuffleDiscardInPlace }
		handle_strike_effect(-1, shuffle_effect, performing_player)

	var preparing_strike = false
	if performing_player.strike_on_boost_cleanup and not active_boost.strike_after_boost and not active_strike:
		if performing_player.wild_strike_on_boost_cleanup:
			var wild_effect = { "effect_type": StrikeEffects.StrikeWild }
			handle_strike_effect(-1, wild_effect, performing_player)
		else:
			active_boost.strike_after_boost = true
			# event creation handled below
		active_character_action = false
		preparing_strike = true
		decision_info.clear()
		decision_info.type = Enums.DecisionType.DecisionType_StrikeNow
		decision_info.player = performing_player.my_id
	performing_player.strike_on_boost_cleanup = false
	performing_player.wild_strike_on_boost_cleanup = false

	if active_boost.strike_after_boost and not active_strike:
		if active_boost.strike_after_boost_opponent_first:
			change_game_state(Enums.GameState.GameState_Strike_Opponent_Set_First)
		elif active_boost.strike_after_boost_stored_id != null:
			change_game_state(Enums.GameState.GameState_PickAction)
			do_strike(performing_player, active_boost.strike_after_boost_stored_id, false, -1)
		else:
			if active_boost.strike_after_boost_auto_strike:
				# Return boost to hand
				var card = active_boost.card
				performing_player.add_to_hand(card, false)
				# Strike with it
				change_game_state(Enums.GameState.GameState_PickAction)
				performing_player.next_strike_faceup = true
				do_strike(performing_player, card.id, false, -1)

				#change_game_state(Enums.GameState.GameState_AutoStrike)
				#decision_info.type = Enums.DecisionType.DecisionType_StrikeNow
				#decision_info.player = performing_player.my_id
				#decision_info.effect_type = active_boost.card.definition['id']
				#var strike_info = {
					#"card_id": active_boost.card.id,
					#"wild_swing": false,
					#"ex_card_id": -1
				#}
				#create_event(Enums.EventType.EventType_Strike_EffectDoStrike, performing_player.my_id, 0, "", strike_info)
			else:
				change_game_state(Enums.GameState.GameState_WaitForStrike)
				decision_info.clear()
				decision_info.type = Enums.DecisionType.DecisionType_StrikeNow
				decision_info.player = performing_player.my_id
				if performing_player.next_strike_from_sealed:
					decision_info.source = "sealed"
					create_event(Enums.EventType.EventType_Strike_FromGauge, performing_player.my_id, 0)
				elif performing_player.next_strike_from_gauge:
					if len(performing_player.gauge) > 0:
						decision_info.source = "gauge"
						create_event(Enums.EventType.EventType_Strike_FromGauge, performing_player.my_id, 0)
					else:
						var strike_info = {
							"card_id": -1,
							"wild_swing": true,
							"ex_card_id": -1
						}
						create_event(Enums.EventType.EventType_Strike_EffectDoStrike, performing_player.my_id, 0, "", strike_info)
				else:
					create_event(Enums.EventType.EventType_ForceStartStrike, performing_player.my_id, 0)
		active_boost = null
		preparing_strike = true
		if game_state == Enums.GameState.GameState_WaitForStrike:
			minato_begin_pre_strike_outrun(performing_player)
	elif active_boost.action_after_boost and not active_strike:
		if game_state == Enums.GameState.GameState_PlayerDecision:
			# save the bonus action for later if there's more to resolve
			performing_player.bonus_actions += 1

		else:
			_append_log_full(Enums.LogType.LogType_Action, performing_player, "takes an additional action!")
			create_event(Enums.EventType.EventType_Boost_ActionAfterBoost, performing_player.my_id, 0)
			change_game_state(Enums.GameState.GameState_PickAction)
		active_boost = null
	else:
		if active_strike:
			_boost_play_cleanup_update_effects(performing_player)

			# Continue resolving the strike (or doing another boost if you're doing Faust things...)
			var handled_weird_boost = false
			if active_strike.remaining_forced_boosts > 0:
				if active_strike.remaining_forced_boosts_source == "topdeck" and performing_player.deck.size() > 0:
					handled_weird_boost = true
					active_boost = null
					do_topdeck_boost()
				elif active_strike.remaining_forced_boosts_source == "topdiscard":
					var boost_card_id = performing_player.get_top_continuous_boost_in_discard()
					if boost_card_id != -1:
						handled_weird_boost = true
						active_boost = null
						do_discard_boost()

			if not handled_weird_boost:
				active_strike.remaining_forced_boosts = 0
				active_boost = null
				active_strike.effects_resolved_in_timing += 1
				continue_resolve_strike()
		else:
			active_boost = null
			if overdrive_boost_paused:
				overdrive_boost_paused = false
				do_remaining_overdrive(performing_player)
			elif not preparing_strike and not active_overdrive:
				check_hand_size_advance_turn(performing_player)

func _boost_play_cleanup_update_effects(performing_player : Player):
	# A negated boost was discarded, so none of its effects join the strike.
	if active_boost.boost_negated:
		return
	# Add this boost's effects to the current effect list if the taming matches.
	var current_strike_timing = get_current_strike_timing()
	var is_current_timing_player = true
	if current_strike_timing in ['before', 'hit', 'after', 'cleanup']:
		is_current_timing_player = performing_player.my_id == get_current_strike_timing_player_id()
	for effect in active_boost.card.definition['boost']['effects']:
		var matches_timing = false
		if effect['timing'] == current_strike_timing and is_current_timing_player:
			matches_timing = true
		elif current_strike_timing == "before" and effect['timing'] == "both_players_before":
			matches_timing = true
		elif current_strike_timing == "after" and effect['timing'] == "both_players_after":
			matches_timing = true

		if matches_timing:
			effect['card_id'] = active_boost.card.id
			active_strike.remaining_effect_list.append(effect)

func can_do_prepare(performing_player : Player):
	if game_state != Enums.GameState.GameState_PickAction:
		return false
	if active_turn_player != performing_player.my_id:
		return false
	return true

func can_do_move(performing_player : Player):
	if game_state != Enums.GameState.GameState_PickAction:
		return false
	if active_turn_player != performing_player.my_id:
		return false

	# Check if the player can generate force
	var force_needed = 1
	var player_location = performing_player.arena_location
	# If cornered, will need 2 force to get out
	# Left corner
	if performing_player.get_closest_occupied_space_to(Enums.MinArenaLocation) == Enums.MinArenaLocation:
		if performing_player.is_overlapping_opponent(player_location+1):
			force_needed = 2
	# Right corner
	elif performing_player.get_closest_occupied_space_to(Enums.MaxArenaLocation) == Enums.MaxArenaLocation:
		if performing_player.is_overlapping_opponent(player_location-1):
			force_needed = 2

	var force_available = performing_player.get_available_force()
	if force_available >= force_needed:
		return true
	return false

func can_do_change(performing_player : Player):
	if game_state != Enums.GameState.GameState_PickAction:
		return false
	if active_turn_player != performing_player.my_id:
		return false

	return true

func can_do_exceed(performing_player : Player):
	if game_state != Enums.GameState.GameState_PickAction:
		return false
	if active_turn_player != performing_player.my_id:
		return false
	if performing_player.exceeded:
		return false

	var gauge_available = len(performing_player.gauge) + performing_player.free_gauge
	gauge_available += performing_player.get_discards_as_bonus_gauge()
	var exceed_cost = performing_player.get_exceed_cost()
	if exceed_cost < 0:
		return false
	if gauge_available >= exceed_cost:
		return true

	# Check if life can supplement gauge
	if performing_player.spend_life_for_gauge_amount > 0:
		var gauge_shortfall = exceed_cost - gauge_available
		var life_needed = gauge_shortfall * performing_player.spend_life_for_gauge_amount
		if performing_player.life > life_needed:
			return true

	return false

func can_do_reshuffle(performing_player : Player):
	if game_state != Enums.GameState.GameState_PickAction:
		return false
	if active_turn_player != performing_player.my_id:
		return false
	if len(performing_player.discards) == 0:
		return false
	return performing_player.reshuffle_remaining > 0

func can_do_boost(performing_player : Player):
	if game_state != Enums.GameState.GameState_PickAction and not wait_for_mid_strike_boost():
		return false
	if active_turn_player != performing_player.my_id and not wait_for_mid_strike_boost():
		return false

	return true

func can_do_ex_transform(performing_player : Player):
	if game_state != Enums.GameState.GameState_PickAction:
		return false
	if active_turn_player != performing_player.my_id:
		return false

	var transform_options = []
	for card in performing_player.hand:
		if card.definition['boost']['boost_type'] != "transform" and not performing_player.can_treat_card_as_transform(card):
			continue
		if performing_player.has_card_name_in_zone(card, "transform"):
			continue
		var card_name = card.definition['display_name']
		if card_name in transform_options:
			return true
		transform_options.append(card_name)

	return false

func can_do_strike(performing_player : Player):
	if game_state == Enums.GameState.GameState_WaitForStrike and decision_info.player == performing_player.my_id:
		return true
	if game_state != Enums.GameState.GameState_PickAction:
		return false
	if active_turn_player != performing_player.my_id:
		return false
	if performing_player.strike_action_disabled:
		return false
	# Can always wild swing!

	return true

func check_post_action_effects(performing_player : Player):

	# Queue any end of turn character effects
	var post_action_effects = performing_player.get_character_effects_at_timing("after_non_strike_action")
	# Queue any end of turn boost effects.
	var boost_list = performing_player.get_continuous_boosts_and_transforms()
	for i in range(len(boost_list) - 1, -1, -1):
		var card = boost_list[i]
		for effect in card.definition['boost']['effects']:
			if effect['timing'] == "after_non_strike_action":
				effect['card_id'] = card.id
				post_action_effects.append(effect)

	# process effects, break if in choice state
	while true:
		if post_action_effects_resolved < len(post_action_effects):
			var effect = post_action_effects[post_action_effects_resolved]
			do_effect_if_condition_met(performing_player, -1, effect, null)
			if game_state == Enums.GameState.GameState_PlayerDecision:
				break
			post_action_effects_resolved += 1
		else:
			active_post_action_effect = false
			performing_player.checked_post_action_effects = true
			if not post_action_interruption:
				check_hand_size_advance_turn(performing_player)
			break

		if game_over:
			break

	# after out of effects

func check_hand_size_advance_turn(performing_player : Player):

	assert(not active_strike)

	if not performing_player.checked_post_action_effects:
		active_post_action_effect = true
		post_action_effects_resolved = 0
		post_action_interruption = false
		check_post_action_effects(performing_player)
		return

	if performing_player.bonus_actions > 0:
		change_game_state(Enums.GameState.GameState_PickAction)
		performing_player.bonus_actions -= 1
		performing_player.checked_post_action_effects = false
		if performing_player.bonus_actions == 0:
			_append_log_full(Enums.LogType.LogType_Action, performing_player, "takes an additional action!")
		else:
			_append_log_full(Enums.LogType.LogType_Action, performing_player, "takes an additional action! (%s left)" % performing_player.bonus_actions)
		create_event(Enums.EventType.EventType_Boost_ActionAfterBoost, performing_player.my_id, performing_player.bonus_actions)
	elif performing_player.dan_draw_choice and not active_special_draw_effect and not performing_player.skip_end_of_turn_draw:
		var choice_effect = {
			"effect_type": StrikeEffects.Choice,
			StrikeEffects.Choice: [
				{ "effect_type": StrikeEffects.SetDanDrawChoiceInternal, "from_bottom": false },
				{ "effect_type": StrikeEffects.SetDanDrawChoiceInternal, "from_bottom": true }
			]
		}
		handle_strike_effect(-1, choice_effect, performing_player)
		active_special_draw_effect = true
	elif performing_player.enchantress_draw_choice and not active_special_draw_effect and not performing_player.skip_end_of_turn_draw:
		var choice_effect = {
			"effect_type": StrikeEffects.Choice,
			StrikeEffects.Choice: [
				{ "effect_type": StrikeEffects.DrawTo, "amount": 7 },
				{ "effect_type": StrikeEffects.Draw, "amount": 1 }
			]
		}
		handle_strike_effect(-1, choice_effect, performing_player)
		active_special_draw_effect = true
	elif performing_player.has_passive("geoffrey_untainted_passive") and performing_player.life <= 5 and not performing_player.did_strike_this_turn and not active_special_draw_effect and not performing_player.skip_end_of_turn_draw:
		var choice_effect = {
			"effect_type": StrikeEffects.Choice,
			StrikeEffects.Choice: [
				{ "effect_type": StrikeEffects.GainLife, "amount": 1, "and": { "effect_type": StrikeEffects.SkipEndOfTurnDraw } },
				{ "effect_type": StrikeEffects.Pass }
			]
		}
		handle_strike_effect(-1, choice_effect, performing_player)
		active_special_draw_effect = true
	else:
		var skip_eot_discard = (performing_player.skip_end_of_turn_draw and not performing_player.check_hand_size_when_skipping_draw) or performing_player.has_passive("skip_eot_draw_and_discard")
		performing_player.check_hand_size_when_skipping_draw = false
		if performing_player.skip_end_of_turn_draw or performing_player.has_passive("skip_eot_draw_and_discard"):
			performing_player.skip_end_of_turn_draw = false
			_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "skips drawing for end of turn. Their hand size is %s." % len(performing_player.hand))
		else:
			# Set this regardless so characters that don't draw at end of turn know to do something else
			performing_player.did_end_of_turn_draw = true
			if performing_player.draw_at_end_of_turn:
				var from_bottom_str = ""
				if active_special_draw_effect and performing_player.dan_draw_choice_from_bottom:
					performing_player.draw(1, false, true)
					from_bottom_str = " from bottom of deck"
				else:
					performing_player.draw(1)
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "draws %sfor end of turn. Their hand size is now %s." % [from_bottom_str, len(performing_player.hand)])

		active_special_draw_effect = false
		if len(performing_player.hand) > performing_player.max_hand_size and not skip_eot_discard:
			change_game_state(Enums.GameState.GameState_DiscardDownToMax)
			create_event(Enums.EventType.EventType_HandSizeExceeded, performing_player.my_id, len(performing_player.hand) - performing_player.max_hand_size)
		else:
			start_end_turn()

# Called by player.gd after any discard to trigger passive abilities (e.g. Eugenia)
func _on_player_discard(discarding_player, card_ids : Array):
	if not discarding_player or card_ids.size() == 0:
		return
	var other_player = _get_player(get_other_player(discarding_player.my_id))
	if not other_player:
		return

	# Eugenia Normal Passive: Once per turn, when you make opponent discard
	# "Once per turn, when you make opponent discard"
	if other_player.deck_flag("opponent_discard_passive") and not other_player.eugenia_normal_passive_used_this_turn and not other_player.exceeded:
		# Must be: opponent (not Eugenia) discarding
		if discarding_player.my_id == other_player.my_id:
			return
		# Must be: Eugenia's effect causing the discard
		if _last_effect_source_player_id != other_player.my_id:
			return
		if card_ids.size() > 0 and card_db:
			# Collect all hand cards with matching printed speed
			# Printed speed is the raw definition value. For X-speed cards
			# (e.g. "CARDS_IN_HAND"), resolve to current numeric value for
			# comparison, but don't include strike-stat boosts.
			var match_cards = []
			var matched_speeds = {}
			for discard_id in card_ids:
				var discarded_card = card_db.get_card(discard_id)
				if not discarded_card:
					continue
				# Printed speed from definition
				var discarded_speed = discarded_card.definition.get("speed", -1)
				# Resolve special printed speed values (e.g. X = "CARDS_IN_HAND")
				if str(discarded_speed) == "CARDS_IN_HAND":
					discarded_speed = discarding_player.hand.size()
				elif str(discarded_speed) == "CARDS_IN_HAND_MAX_7":
					discarded_speed = min(discarding_player.hand.size(), 7)
				if discarded_speed in matched_speeds:
					continue
				matched_speeds[discarded_speed] = true
				for hand_card in other_player.hand:
					# Hand card's printed speed (raw definition value)
					var hand_speed = hand_card.definition.get("speed", -2)
					# Resolve X-speed hand cards the same way
					if str(hand_speed) == "CARDS_IN_HAND":
						hand_speed = other_player.hand.size()
					elif str(hand_speed) == "CARDS_IN_HAND_MAX_7":
						hand_speed = min(other_player.hand.size(), 7)
					if hand_speed == discarded_speed:
						match_cards.append(hand_card)

			# Build choice: each matching card + Pass (Pass goes last).
			var choices = []
			for hc in match_cards:
				var card_name = card_db.get_card_name(hc.id)
				choices.append({
					"_choice_text": card_name + " (S" + str(hc.definition.get("speed","?")) + ")",
					"effect_type": StrikeEffects.RevealSingleCard,
					"card_id": hc.id,
					"and": {
						"effect_type": "eugenia_passive_mark_used",
						"and": {
							"effect_type": StrikeEffects.TakeDamage,
							"opponent": true,
							"amount": 2,
							"nonlethal": true
						}
					}
				})
			choices.append({"_choice_text": "Pass (don't reveal)", "effect_type": StrikeEffects.Pass})

			if match_cards.size() > 0:
				_append_log_full(Enums.LogType.LogType_Effect, other_player, "may reveal a matching card to deal 2 non-lethal damage!")

			if game_state != Enums.GameState.GameState_PlayerDecision:
				var choice_effect = {
					"effect_type": StrikeEffects.Choice,
					StrikeEffects.Choice: choices
				}
				handle_strike_effect(-1, choice_effect, other_player)
			else:
				# Mid-decision: just log and auto-trigger first match if any
				if match_cards.size() > 0:
					var hc = match_cards[0]
					var card_name = card_db.get_card_name(hc.id)
					_append_log_full(Enums.LogType.LogType_Effect, other_player, "reveals %s and deals 2 non-lethal damage!" % _log_card_name(card_name))
					# Actually reveal the card and consume the once-per-turn chance.
					other_player.eugenia_normal_passive_used_this_turn = true
					other_player.reveal_card_ids([hc.id])
					var damage_effect = {
						"effect_type": StrikeEffects.TakeDamage,
						"opponent": true,
						"amount": 2,
						"nonlethal": true
					}
					handle_strike_effect(-1, damage_effect, other_player)

	# Eugenia Exceeded Passive: When opponent discards by effect,
	# you may choose one to put into your set_aside (Wonderland).
	if other_player.deck_flag("opponent_discard_passive") and other_player.exceeded:
		if card_ids.size() > 0:
			# Must be: opponent (not Eugenia) discarding
			if discarding_player.my_id == other_player.my_id:
				return
			# Must be: Eugenia's effect causing the discard
			if _last_effect_source_player_id != other_player.my_id:
				# _source_player_id in ChooseOpponentCardToDiscardInternal
				# should have already restored the correct source before
				# discard(). If it didn't, the source doesn't match → reject.
				return

			# Build choice to pick a card to add to Wonderland, or pass (Pass goes last).
			var choices = []
			for cid in card_ids:
				var cname = card_db.get_card_name(cid)
				if cname:
					choices.append({
						"_choice_text": cname,
						"effect_type": "wonderland_add_card",
						"card_id": cid
					})
			choices.append({"_choice_text": "Pass", "effect_type": StrikeEffects.Pass})
			if game_state != Enums.GameState.GameState_PlayerDecision:
				var choice_effect = {
					"effect_type": StrikeEffects.Choice,
					StrikeEffects.Choice: choices
				}
				handle_strike_effect(-1, choice_effect, other_player)

# non-blocking handling of infusion costs before actions
func handle_infusion(performing_player : Player, infusion_cost : InfusionCost) -> bool:
	if performing_player.is_infused():
		printlog("ERROR: Tried to infuse while already infused")
		return false
		
	if not infusion_cost.free_infuse:
		if infusion_cost.paid_from_life():
			if not performing_player.spend_life(infusion_cost.life_spent):
				printlog("ERROR: Cannot pay infusion life cost.")
				return false
		else:
			if not performing_player.is_card_in_gauge(infusion_cost.gauge_spent):
				printlog("ERROR: Tried to spend gauge for infusion with card not in gauge.")
				return false
			performing_player.discard([infusion_cost.gauge_spent], 0, true)

	performing_player.infused = true
	_append_log_full(Enums.LogType.LogType_Effect, performing_player, "is Infused!")
	
	create_event(Enums.EventType.EventType_Strike_Infuse, performing_player.my_id, -1, "Infused")
	return true
	

func do_prepare(performing_player, infusion_cost : InfusionCost = null) -> bool:
	printlog("MainAction: PREPARE by %s" % [performing_player.name])
	if not can_do_prepare(performing_player):
		printlog("ERROR: Tried to Prepare but can't.")
		return false
	
	if infusion_cost:
		if not handle_infusion(performing_player, infusion_cost):
			printlog("ERROR: Failed to handle infusion cost.")
			return false

	create_event(Enums.EventType.EventType_Prepare, performing_player.my_id, 0)
	_append_log_full(Enums.LogType.LogType_Action, performing_player, "Turn Action: Prepare")
	_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "draws a card.")
	var draw_amount = 1
	var other_player = _get_player(get_other_player(performing_player.my_id))
	if other_player.reduce_opponent_prepare_draw:
		draw_amount = 0
	performing_player.draw(draw_amount)

	active_prepare = true
	prepare_effects_resolved = 0
	continue_resolve_prepare(performing_player)
	return true

func continue_resolve_prepare(performing_player : Player):
	# Assuming that a strike can't be started in here
	change_game_state(Enums.GameState.GameState_Boost_Processing)

	var boost_effects = get_boost_effects_at_timing("on_prepare", performing_player)
	var character_effects = performing_player.get_character_effects_at_timing("on_prepare")
	for effect in character_effects:
		effect['card_id'] = -1
	var prepare_effects = boost_effects + character_effects

	while true:
		if prepare_effects_resolved < len(prepare_effects):
			var effect = prepare_effects[prepare_effects_resolved]
			do_effect_if_condition_met(performing_player, -1, effect, null)
			if game_state == Enums.GameState.GameState_PlayerDecision:
				break
			prepare_effects_resolved += 1
		else:
			active_prepare = false
			check_hand_size_advance_turn(performing_player)
			break

		if game_over:
			break

func handle_spend_life_for_force(performing_player : Player, spent_life : int) -> bool:
	return performing_player.spend_life(spent_life)

func handle_spend_life_cost(performing_player : Player, spent_life : int) -> bool:
	return performing_player.spend_life(spent_life)

func do_discard_to_max(performing_player : Player, card_ids) -> bool:
	printlog("SubAction: DISCARD_TO_MAX by %s - %s" % [get_player_name(performing_player.my_id), card_ids])
	if performing_player.my_id != active_turn_player:
		printlog("ERROR: Tried to discard for wrong player.")
		return false
	if game_state != Enums.GameState.GameState_DiscardDownToMax:
		printlog("ERROR: Tried to discard wrong game state.")
		return false

	for id in card_ids:
		if not performing_player.is_card_in_hand(id):
			# Card not found, error
			printlog("ERROR: Tried to discard cards that aren't in hand.")
			return false

	if len(performing_player.hand) - len(card_ids) > performing_player.max_hand_size:
		printlog("ERROR: Not discarding enough cards")
		return false

	var card_names = card_db.get_card_name(card_ids[0])
	for i in range(1, card_ids.size()):
		card_names += ", " + card_db.get_card_name(card_ids[i])
	_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "discards down to their max hand size: %s." % _log_card_name(card_names))

	performing_player.discard(card_ids)
	start_end_turn()
	return true

func do_reshuffle(performing_player : Player, infusion_cost : InfusionCost = null) -> bool:
	printlog("MainAction: RESHUFFLE by %s" % [performing_player.name])
	if not can_do_reshuffle(performing_player):
		printlog("ERROR: Tried to reshuffle but can't.")
		return false
	
	if infusion_cost:
		if not handle_infusion(performing_player, infusion_cost):
			printlog("ERROR: Failed to handle infusion cost.")
			return false

	_append_log_full(Enums.LogType.LogType_Action, performing_player, "Turn Action: Manual Reshuffle")
	performing_player.reshuffle_discard(true)
	check_hand_size_advance_turn(performing_player)
	return true

func do_move(performing_player : Player, card_ids, new_arena_location, use_free_force : bool = false, spent_life_for_force : int = 0, infusion_cost : InfusionCost = null) -> bool:
	printlog("MainAction: MOVE by %s to %s" % [performing_player.name, str(new_arena_location)])
	if not can_do_move(performing_player):
		printlog("ERROR: Cannot perform the move action for this player.")
		return false
	
	if infusion_cost:
		if not handle_infusion(performing_player, infusion_cost):
			printlog("ERROR: Failed to handle infusion cost.")
			return false

	var ignore_force_req = false
	if not performing_player.can_spend_life(spent_life_for_force):
		printlog("ERROR: Move life payment must leave at least 1 life.")
		return false
	if not performing_player.can_move_to(new_arena_location, ignore_force_req):
		printlog("ERROR: Unable to move to that arena location.")
		return false

	# Ensure cards are in hand/gauge
	for id in card_ids:
		if not performing_player.is_card_in_hand(id) and not performing_player.is_card_in_gauge(id):
			# Card not found, error
			printlog("ERROR: Tried to discard cards that aren't in hand/gauge.")
			return false

	# Ensure cards generate enough force.
	var required_force = performing_player.get_force_to_move_to(new_arena_location)
	var generated_force = performing_player.get_force_with_cards(card_ids, "MOVE", false, use_free_force)
	generated_force += performing_player.get_force_from_spent_life(spent_life_for_force)

	if generated_force < required_force:
		printlog("ERROR: Not enough force with these cards to move there.")
		return false
	performing_player.total_force_spent_this_turn += required_force

	performing_player.discard(card_ids, 0, true)
	if not handle_spend_life_for_force(performing_player, spent_life_for_force):
		return false
	if game_over:
		return true

	# Move the player.
	var old_location = performing_player.arena_location
	performing_player.move_to(new_arena_location)

	# Logging.
	var card_names = ""
	if card_ids.size() > 0:
		card_names = card_db.get_card_name(card_ids[0])
		for i in range(1, card_ids.size()):
			card_names += ", " + card_db.get_card_name(card_ids[i])
	else:
		card_names = "passive bonus"
	_append_log_full(Enums.LogType.LogType_Action, performing_player, "Turn Action: Move")
	if len(card_ids) > 0:
		_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "generates force to move by discarding %s." % _log_card_name(card_names))
	_append_log_full(Enums.LogType.LogType_CharacterMovement, performing_player, "moves from space %s to %s." % [str(old_location), str(new_arena_location)])

	# On move effects, treat same as character action.
	var effects = get_all_effects_for_timing("on_move_action", performing_player, null)
	add_queued_effects(effects)
	active_character_action = true
	active_bonus_turn_action = false
	if game_state != Enums.GameState.GameState_PlayerDecision:
		# Some other player action will result in the end turn finishing.
		set_player_action_processing_state()
		continue_player_action_resolution(performing_player)
	return true

func do_change(performing_player : Player, card_ids, treat_ultras_as_single_force : bool, use_free_force : bool = false, spent_life_for_force : int = 0, infusion_cost : InfusionCost = null) -> bool:
	printlog("MainAction: CHANGE_CARDS by %s - %s" % [performing_player.name, card_ids])
	if not can_do_change(performing_player):
		printlog("ERROR: Cannot do change action for this player.")
		return false
	
	if infusion_cost:
		if not handle_infusion(performing_player, infusion_cost):
			printlog("ERROR: Failed to handle infusion cost.")
			return false

	if not performing_player.can_spend_life(spent_life_for_force):
		printlog("ERROR: Change Cards life payment must leave at least 1 life.")
		return false

	var has_card_from_gauge = false
	for id in card_ids:
		if performing_player.is_card_in_gauge(id):
			has_card_from_gauge = true

		if not performing_player.is_card_in_hand(id) and not performing_player.is_card_in_gauge(id):
			# Card not found, error
			printlog("ERROR: Tried to discard cards that aren't in hand or gauge.")
			return false

	create_event(Enums.EventType.EventType_ChangeCards, performing_player.my_id, 0)
	var force_generated = performing_player.get_force_with_cards(card_ids, "CHANGE_CARDS", treat_ultras_as_single_force, use_free_force)
	performing_player.discard(card_ids, 0, true)

	force_generated += performing_player.get_force_from_spent_life(spent_life_for_force)
	if not handle_spend_life_for_force(performing_player, spent_life_for_force):
		return false
	if game_over:
		return true

	# Handle Guile's Change Cards strike bonus
	var can_strike_after_change = false
	if performing_player.guile_change_cards_bonus and has_card_from_gauge and performing_player.exceeded:
		can_strike_after_change = true

	_append_log_full(Enums.LogType.LogType_Action, performing_player, "Turn Action: Change Cards")
	if len(card_ids) > 0:
		var card_names = card_db.get_card_names(card_ids)
		_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "generates force by discarding %s." % _log_card_name(card_names))
	else:
		_append_log_full(Enums.LogType.LogType_Effect, performing_player, "generates %s force." % force_generated)
	_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "draws %s card(s)." % force_generated)
	performing_player.draw(force_generated)
	performing_player.total_force_spent_this_turn += force_generated

	active_change_cards = true
	# Handle Guile's Exceed strike bonus
	# Otherwise just end the turn.
	if can_strike_after_change:
		# Need to give the player a choice to strike.
		handle_strike_effect(
			-1,
			{
				"effect_type": StrikeEffects.Choice,
				StrikeEffects.Choice: [
					{ "effect_type": StrikeEffects.Strike },
					{ "effect_type": StrikeEffects.Pass }
				]
			},
			performing_player
		)
	else:
		set_player_action_processing_state()
		continue_player_action_resolution(performing_player)

	return true

func do_exceed(performing_player : Player, card_ids : Array, spent_life_for_gauge : int = 0, infusion_cost : InfusionCost = null) -> bool:
	printlog("MainAction: EXCEED by %s - %s" % [performing_player.name, card_ids])
	
	if game_state != Enums.GameState.GameState_PickAction:
		printlog("ERROR: Tried to exceed but not in correct game state.")
		return false
	if performing_player.my_id != active_turn_player:
		printlog("ERROR: Tried to exceed for wrong player.")
		return false
	if performing_player.get_exceed_cost() < 0:
		printlog("ERROR: Tried to exceed but this character cannot manually exceed.")
		return false
	
	if infusion_cost:
		if not handle_infusion(performing_player, infusion_cost):
			printlog("ERROR: Failed to handle infusion cost.")
			return false
		
	for id in card_ids:
		if not performing_player.is_card_in_gauge(id):
			# Card not found, error
			printlog("ERROR: Tried to exceed with cards that not in gauge.")
			return false

	var gauge_from_life = performing_player.get_gauge_from_spent_life(spent_life_for_gauge)
	if not performing_player.can_spend_life(spent_life_for_gauge):
		printlog("ERROR: Exceed life payment must leave at least 1 life.")
		return false
	var total_gauge_available = len(card_ids) + gauge_from_life + min(performing_player.free_gauge, performing_player.get_exceed_cost())
	if total_gauge_available < performing_player.get_exceed_cost():
		printlog("ERROR: Tried to exceed with too few cards.")
		return false

	performing_player.free_gauge = 0

	if spent_life_for_gauge > 0:
		performing_player.spend_life(spent_life_for_gauge)
		_append_log_full(Enums.LogType.LogType_Health, performing_player, "spends %s life to generate %s gauge for exceed!" % [str(spent_life_for_gauge), str(gauge_from_life)])

	_append_log_full(Enums.LogType.LogType_Action, performing_player, "Turn Action: Exceed")
	if performing_player.has_overdrive:
		performing_player.move_cards_to_overdrive(card_ids, "gauge")
	else:
		var card_names = card_db.get_card_names(card_ids)
		_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "spends %s card(s) from gauge: %s" % [len(card_ids), _log_card_name(card_names)])
		performing_player.discard(card_ids, 0, true)

	performing_player.exceed()
	if game_state == Enums.GameState.GameState_AutoStrike:
		# Draw the set aside card.
		var card = performing_player.get_set_aside_card(decision_info.effect_type)
		performing_player.add_to_hand(card, false)
		# Strike with it
		change_game_state(Enums.GameState.GameState_PickAction)
		performing_player.next_strike_faceup = true
		do_strike(performing_player, card.id, false, -1)
	elif game_state != Enums.GameState.GameState_WaitForStrike and game_state != Enums.GameState.GameState_PlayerDecision:
		active_exceed = true
		set_player_action_processing_state()
		# Renea: exceeding flips her face-down continuous boosts and resolves
		# their Now effects before the turn ends.
		if performing_player.deck_flag("facedown_boosts_delay_effects") and _renea_has_facedown_boost(performing_player):
			_renea_begin_exceed_reveal(performing_player)
		else:
			continue_player_action_resolution(performing_player)
	elif game_state == Enums.GameState.GameState_PlayerDecision:
		# Some other player action will result in the end turn finishing.
		# Striking is the end of an exceed so don't set this to true.
		active_exceed = true
	return true

func do_boost(performing_player : Player, card_id : int, payment_card_ids : Array = [], use_free_force = false,
		spent_life_for_force : int = 0, additional_boost_ids : Array = [], facedown_override = null, infusion_cost : InfusionCost = null) -> bool:
	printlog("MainAction: BOOST by %s - %s" % [get_player_name(performing_player.my_id), card_db.get_card_id(card_id)])
	if game_state != Enums.GameState.GameState_PickAction or performing_player.my_id != active_turn_player:
		if not wait_for_mid_strike_boost():
			printlog("ERROR: Tried to boost but not your turn")
			assert(false)
			return false

	if infusion_cost:
		if not handle_infusion(performing_player, infusion_cost):
			printlog("ERROR: Failed to handle infusion cost.")
			return false
			
	if not performing_player.can_spend_life(spent_life_for_force):
		printlog("ERROR: Boost life payment must leave at least 1 life.")
		return false
	var card = card_db.get_card(card_id)
	if card == null:
		printlog("ERROR: Tried to boost a card that does not exist (id %s)." % card_id)
		return false
	# Umina Spiraling Descent: opponent cannot boost copies of the Dreamlands card.
	var uma_sd_opponent = _get_player(get_other_player(performing_player.my_id))
	if uma_sd_opponent != null and uma_sd_opponent.has_transform("umina_dark_thoughts"):
		var uma_sd_banned = uma_sd_opponent.get_umina_spiraling_target()
		if uma_sd_banned != "" and _is_spiraling_match(uma_sd_banned, card):
			printlog("Spiraling Descent: %s cannot boost %s" % [get_player_name(performing_player.my_id), card_db.get_card_name(card_id)])
			return false
	# Renea: allow forcing a continuous boost face-down (or explicitly face-up).
	if facedown_override != null and card.definition['boost']['boost_type'] == "continuous":
		if facedown_override:
			card.definition["boost"]["facedown"] = true
		elif "facedown" in card.definition["boost"]:
			card.definition["boost"].erase("facedown")
	# Redirection to transform handler
	if card.definition['boost']['boost_type'] == "transform" or (performing_player.can_treat_card_as_transform(card) and (len(payment_card_ids) == 1 or decision_info.limitation == "transform")):
		if len(payment_card_ids) == 1 or decision_info.limitation == "transform":
			var ex_card_id = -1
			if len(payment_card_ids) > 0:
				ex_card_id = payment_card_ids[0]
			return do_ex_transform(performing_player, card_id, ex_card_id)
		else:
			printlog("ERROR: Tried to transform as action without a second copy")
			assert(false)
			return false

	if card.definition['boost']['boost_type'] == "overload":
		printlog("ERROR: Tried to boost a card with an overload")
		assert(false)
		return false

	# Boosting out of gauge as a turn action is unlocked by effects like Memories
	# from the Deep, which may restrict which kinds of boosts qualify.
	if game_state == Enums.GameState.GameState_PickAction and performing_player.is_card_in_gauge(card_id):
		if not performing_player.can_boost_from_gauge:
			printlog("ERROR: Tried to boost from gauge without being allowed to.")
			return false
		if not performing_player.can_boost_card_from_gauge(card):
			printlog("ERROR: Tried to boost a %s boost from gauge when only %s boosts are allowed." % [
				card.definition['boost']['boost_type'], performing_player.boost_from_gauge_limitation])
			return false

	# Boosting out of the set aside ("extra") zone as a turn action is only unlocked
	# for characters that declare can_boost_from_extra (Renea's Briefcase, King).
	# Characters like The Beheaded boost from this zone solely via a forced effect
	# (his on_exceed boost_from_extra), which resolves in a decision state rather
	# than GameState_PickAction, so it is unaffected by this guard.
	if game_state == Enums.GameState.GameState_PickAction and performing_player.is_card_in_set_aside(card_id):
		if not performing_player.can_boost_from_extra:
			printlog("ERROR: Tried to boost from set aside without being allowed to.")
			return false

	if not decision_info.ignore_costs:
		if 'gauge_cost' in card.definition['boost']:
			var gauge_cost = card.definition['boost']['gauge_cost']
			var generated_gauge = len(payment_card_ids) + performing_player.free_gauge
			if generated_gauge < gauge_cost:
				printlog("ERROR: Tried to boost action but can't pay gauge cost with these cards.")
				return false
		else:
			var force_cost = card.definition['boost']['force_cost']
			if not performing_player.can_pay_cost_with(payment_card_ids, force_cost, 0, use_free_force, spent_life_for_force):
				printlog("ERROR: Tried to boost action but can't pay force cost with these cards.")
				return false
			performing_player.total_force_spent_this_turn += force_cost

	if additional_boost_ids:
		if decision_info.amount <= 1:
			printlog("ERROR: Tried to boost with multiple cards when not allowed.")
			return false

	if game_state == Enums.GameState.GameState_PickAction:
		_append_log_full(Enums.LogType.LogType_Action, performing_player, "Turn Action: Boost")

	_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "boosts %s." % _get_boost_and_card_name(card))

	if payment_card_ids.size() > 0:
		var card_names = card_db.get_card_name(payment_card_ids[0])
		for i in range(1, payment_card_ids.size()):
			card_names += ", " + card_db.get_card_name(payment_card_ids[i])
		_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "discards cards to pay for the boost: %s." % _log_card_name(card_names))
		performing_player.discard(payment_card_ids, 0, true)
	if not handle_spend_life_for_force(performing_player, spent_life_for_force):
		return false
	if game_over:
		return true

	var shuffle_discard_on_boost_cleanup = false or decision_info.extra_info

	# Bonus effects for playing a boost, assumed to be non-blocking
	if decision_info.bonus_effect:
		do_effect_if_condition_met(performing_player, -1, decision_info.bonus_effect, null)
	
	# Effects that happen before resolving a boost (including if it gets negated)
	var before_boost_effects = performing_player.get_character_effects_at_timing("before_boost_effects")
	if len(before_boost_effects) > 1:
		assert(false, "Processing more than one effects at this timing will need more robust handling")
		# More explicitly, you'd probably need to pop out the loop below to its own function so you coud
		#    track how many have been resolved and return after one causes a decision
	for before_boost_effect in before_boost_effects:
		do_effect_if_condition_met(performing_player, -1, before_boost_effect, null)
		if game_state == Enums.GameState.GameState_PlayerDecision:
			preparing_boost_info = {
				'performing_player': performing_player,
				'card_id': card_id,
				'additional_boost_ids': additional_boost_ids,
				'shuffle_discard_on_boost_cleanup': shuffle_discard_on_boost_cleanup
			}
			return true

	begin_resolve_boost(performing_player, card_id, additional_boost_ids, shuffle_discard_on_boost_cleanup)
	return true

func do_ex_transform(performing_player : Player, card_id : int, ex_card_id : int, continue_after_transform : bool = true, allow_single_card_transform : bool = false):
	printlog("Redirected to EX Transform")
	var card = card_db.get_card(card_id)
	var is_tournelouse_transform_choice = performing_player.treats_normals_as_transforms() and \
		decision_info.type == Enums.DecisionType.DecisionType_EffectChoice and \
		performing_player.my_id == decision_info.player
	var is_tournelouse_ouroboros_transform_choice = performing_player.treats_normals_as_transforms() and \
		decision_info.type == Enums.DecisionType.DecisionType_ChooseFromBoosts and \
		decision_info.effect != null and decision_info.effect.get("tournelouse_ouroboros_return_transform") and \
		performing_player.my_id == decision_info.player
	if not (game_state == Enums.GameState.GameState_PickAction and performing_player.my_id == active_turn_player) and \
	   not (decision_info.limitation == "transform" and performing_player.my_id == decision_info.player) and \
	   not is_tournelouse_transform_choice and \
	   not is_tournelouse_ouroboros_transform_choice:
		printlog("ERROR: Tried to EX transform but not your turn")
		assert(false)
		return false

	var is_tournelouse_normal_pre_exceed = performing_player.can_treat_card_as_transform(card)
	if card.definition['boost']['boost_type'] != "transform":
		if not is_tournelouse_normal_pre_exceed:
			printlog("ERROR: Tried to transform a card without a transform")
			assert(false)
			return false

	if ex_card_id == -1:
		var effect_allows_single = game_state == Enums.GameState.GameState_PlayerDecision and decision_info.limitation == "transform"
		if not allow_single_card_transform and not effect_allows_single:
			printlog("ERROR: Tried to transform without a second card with invalid effect")
			return false
	else:
		var ex_card = card_db.get_card(ex_card_id)
		if ex_card_id == card_id or not performing_player.is_card_in_hand(card_id) or not performing_player.is_card_in_hand(ex_card_id):
			printlog("ERROR: EX transform requires two distinct cards in hand")
			return false
		if ex_card == null or card.definition['display_name'] != ex_card.definition['display_name']:
			printlog("ERROR: Tried to EX transform with mismatching cards")
			return false

	if performing_player.has_card_name_in_zone(card, "transform"):
		printlog("ERROR: Tried to transform a previously-transformed card")
		assert(false)
		return false

	if card.definition['boost']['boost_type'] != "transform":
		card.definition["replaced_boost"] = card.definition["boost"].duplicate(true)
		card.definition["boost"] = _make_tournelouse_normal_transform_boost(card)

	if game_state == Enums.GameState.GameState_PickAction:
		_append_log_full(Enums.LogType.LogType_Action, performing_player, "Turn Action: EX Transform")
	_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "transforms %s." % _get_boost_and_card_name(card))

	var card_name = card.definition['display_name']
	if ex_card_id != -1:
		_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "discards another copy of %s." % _log_card_name(card_name))
		performing_player.discard([ex_card_id])

	if performing_player.is_card_in_hand(card_id):
		performing_player.remove_card_from_hand(card_id, true, false)
	elif performing_player.is_card_in_deck(card_id):
		performing_player.remove_card_from_deck(card_id)
	create_event(Enums.EventType.EventType_Boost_Played, performing_player.my_id, card_id, "Transform")
	performing_player.add_to_transforms(card)
	if active_strike:
		for boost_effect in card.definition['boost']['effects']:
			if boost_effect['timing'] == "during_strike":
				do_effect_if_condition_met(performing_player, card.id, boost_effect, null)

	# Handling immediate effects; expected to be non-blocking, mostly to establish toggles e.g.
	if not is_tournelouse_normal_pre_exceed:
		var effects = card_db.get_card_boost_effects_now_immediate(card)
		for effect in effects:
			do_effect_if_condition_met(performing_player, card_id, effect, null)

	if game_state == Enums.GameState.GameState_PickAction:
		check_hand_size_advance_turn(performing_player)
	elif continue_after_transform:
		change_game_state(Enums.GameState.GameState_Boost_Processing)
		continue_player_action_resolution(performing_player)

	return true

func _make_tournelouse_normal_transform_boost(card : GameCard):
	return {
		"boost_type": "transform",
		"force_cost": -1,
		"cancel_cost": -1,
		"display_name": card.definition['display_name'],
		"effects": [
			{
				"timing": "during_strike",
				"condition": "is_special_or_ultra_attack",
				"effect_type": StrikeEffects.Powerup,
				"amount": 1,
				"character_effect": true
			}
		],
		"description": "Transformed normal: +1 Power to Special/Ultra attacks"
	}

func do_strike(
	performing_player : Player,
	card_id : int,
	wild_strike: bool,
	ex_card_id : int,
	opponent_sets_first : bool = false,
	use_face_attack : bool = false
) -> bool:
	printlog("MainAction: STRIKE by %s card %s wild %s" % [get_player_name(performing_player.my_id), card_db.get_card_id(card_id), str(wild_strike)])
	if game_state == Enums.GameState.GameState_PickAction:
		if performing_player.my_id != active_turn_player:
			printlog("ERROR: Tried to strike but not current player")
			return false
	elif game_state == Enums.GameState.GameState_Strike_Opponent_Response:
		if performing_player.my_id != get_other_player(active_turn_player):
			printlog("ERROR: Strike response from wrong player.")
			return false
	elif game_state == Enums.GameState.GameState_Strike_Opponent_Set_First:
		if performing_player.my_id != active_turn_player:
			printlog("ERROR: Tried to strike but not current player")
			return false
		if not opponent_sets_first:
			printlog("ERROR: Inconsistent state for opponent setting first on Strike.")
			return false
	elif game_state == Enums.GameState.GameState_WaitForStrike:
		if performing_player.my_id != decision_info.player:
			printlog("ERROR: Strike response from wrong player.")
			return false

	# All entry points, including AI and card shortcuts, must draw before setting.
	if minato_begin_pre_strike_outrun(performing_player):
		return true

	# ex_card_id being non -1 means it is an extra strike option.
	var ex_strike = not wild_strike and ex_card_id != -1
	if str(decision_info.limitation) == "EX":
		if not ex_strike and not performing_player.has_ex_boost():
			printlog("ERROR: Tried to strike without an EX when one was required.")
			return false

	# Reset this player's set-aside face-attack tracking for the new strike. This is
	# per-Player, so resetting the performing player's field never clears the other
	# player's pending value.
	performing_player.face_attack_set_aside_return_card_id = -1

	if use_face_attack:
		# Find the face attack and update the card id
		if ex_strike and performing_player.deck_flag("face_attack_forbids_ex"):
			printlog("ERROR: Tried to EX strike from Wonderland.")
			return false
		var face_attack_card = performing_player.get_face_attack_card()
		if face_attack_card:
			card_id = face_attack_card.id
			# Remove from set_aside first so the card isn't in two zones at once
			# (being in both hand and set-aside miscounts hand-size effects and can
			# stun the attack). Remember its set-aside origin so a normal face attack
			# is returned to set-aside on cleanup instead of going to gauge/discard.
			# The Eugenia (Wonderland) buddy placeholder is excluded: it is not a real
			# persistent set-aside attack.
			performing_player.remove_from_set_aside(card_id)
			if not (performing_player.face_attack_id in performing_player.buddy_id_to_index):
				performing_player.face_attack_set_aside_return_card_id = card_id
			performing_player.add_to_hand(face_attack_card, false)
			performing_player.next_strike_faceup = true
		else:
			printlog("ERROR: Could not find face attack to strike with.")
			return false

	var strike_from_boosts = false
	var strike_from_stored_zone = false
	var strike_from_stored_zone_name = ""
	if performing_player.next_strike_from_gauge:
		if not wild_strike and not performing_player.is_card_in_gauge(card_id):
			if not (game_state == Enums.GameState.GameState_Strike_Opponent_Set_First or performing_player.next_strike_random_gauge):
				printlog("ERROR: Tried to strike with a card not in gauge.")
				return false
		if ex_strike:
			printlog("ERROR: Tried to ex strike from gauge.")
			return false
	elif performing_player.next_strike_from_sealed:
		if not wild_strike and not performing_player.is_card_in_sealed(card_id):
			if not game_state == Enums.GameState.GameState_Strike_Opponent_Set_First:
				printlog("ERROR: Tried to strike with a card not in sealed.")
				return false
		if ex_strike:
			printlog("ERROR: Tried to ex strike from sealed.")
			return false
	else:
		if wild_strike and ex_card_id != -1:
			# This is an extra strike option and the id is the extra strike index.
			if ex_card_id >= performing_player.get_extra_strike_options_count():
				printlog("ERROR: Tried to strike with an invalid extra strike id.")
				return false
		elif not wild_strike and not performing_player.is_card_in_hand(card_id):
			if performing_player.is_card_in_set_aside(card_id):
				if not performing_player.can_strike_with_set_aside_card(card_id):
					printlog("ERROR: Tried to strike with a set-aside card.")
					return false
				if ex_strike:
					printlog("ERROR: Tried to EX strike from %s." % performing_player.get_stored_zone_name())
					return false
				strike_from_stored_zone = true
				strike_from_stored_zone_name = performing_player.get_stored_zone_name()
			elif performing_player.is_card_in_continuous_boosts(card_id):
				strike_from_boosts = true
				var card = card_db.get_card(card_id)
				var must_set_from_boost = 'must_set_from_boost' in card.definition and card.definition['must_set_from_boost']
				var may_set_from_boost = 'may_set_from_boost' in card.definition and card.definition['may_set_from_boost']
				if not must_set_from_boost and not may_set_from_boost:
					printlog("ERROR: Tried to strike with a card not in hand.")
					return false
				elif ex_strike:
					printlog("ERROR: Tried to EX strike from boost area.")
					return false
			elif not (game_state == Enums.GameState.GameState_Strike_Opponent_Set_First or performing_player.next_strike_random_gauge):
				printlog("ERROR: Tried to strike with a card not in hand.")
				return false
		if ex_strike and not performing_player.is_card_in_hand(ex_card_id):
			printlog("ERROR: Tried to strike with a ex card not in hand.")
			return false
	if ex_strike and not card_db.are_same_card(card_id, ex_card_id):
		if card_db.get_card(card_id).definition['type'] == "normal" and \
				card_db.get_card(ex_card_id).definition['boost']['boost_type'] != "overload":
			printlog("ERROR: Tried to strike with a ex card that doesn't match.")
			return false

	# Begin the strike
	var delayed_wild_strike = wild_strike and performing_player.delayed_wild_strike

	# Lay down the strike
	match game_state:
		Enums.GameState.GameState_PickAction, Enums.GameState.GameState_WaitForStrike:
			if not opponent_sets_first:
				initialize_new_strike(performing_player, opponent_sets_first)
				if game_state == Enums.GameState.GameState_PickAction:
					_append_log_full(Enums.LogType.LogType_Action, performing_player, "Turn Action: Strike")
				_append_log_full(Enums.LogType.LogType_Strike, performing_player, "initiates a strike!")

			if wild_strike and ex_card_id != -1:
				# This is striking with an extra strike option.
				var strike_option = performing_player.get_extra_strike_option(ex_card_id)
				_append_log_full(Enums.LogType.LogType_Strike, performing_player,
					"sets their attack from %s." % [strike_option["option_name"]])
				match strike_option["effect_type"]:
					StrikeEffects.StrikeWithBuddyCard:
						# This effect assumes there is 1 card in the set aside zone.
						for effect in strike_option["special_effects"]:
							handle_strike_effect(-1, effect, performing_player)
						performing_player.strike_with_set_aside_card(0)
						card_id = active_strike.initiator_card.id
			elif wild_strike:
				_append_log_full(Enums.LogType.LogType_Strike, performing_player, "wild swings!")
				performing_player.next_strike_from_gauge = false
				if delayed_wild_strike:
					performing_player.wild_strike_delayed()
				else:
					performing_player.wild_strike()
					if game_over:
						return true
					card_id = active_strike.initiator_card.id
			elif performing_player.next_strike_random_gauge:
				performing_player.random_gauge_strike()
				performing_player.next_strike_random_gauge = false
				if game_over:
					return true
				card_id = active_strike.initiator_card.id
			else:
				active_strike.initiator_card = card_db.get_card(card_id)
				if performing_player.next_strike_from_gauge:
					performing_player.remove_card_from_gauge(card_id)
					active_strike.initiator_set_from_gauge = true
					performing_player.next_strike_from_gauge = false
				elif performing_player.next_strike_from_sealed:
					performing_player.remove_card_from_sealed(card_id)
					performing_player.next_strike_from_sealed = false
				elif strike_from_boosts:
					if card_id in performing_player.boost_id_locations:
						active_strike.initiator_set_from_boost_space = performing_player.get_boost_location(card_id)
					performing_player.remove_from_continuous_boosts(card_db.get_card(card_id), StrikeEffects.Strike)
					active_strike.initiator_set_from_boosts = true
				elif strike_from_stored_zone:
					active_strike.initiator_set_from_stored_zone = true
					performing_player.remove_from_set_aside(card_id)
					active_strike.initiator.next_strike_faceup = true
					_append_log_full(Enums.LogType.LogType_Strike, performing_player, "sets their attack from %s!" % strike_from_stored_zone_name)
					_apply_face_attack_bonus(performing_player)
				else:
					performing_player.remove_card_from_hand(card_id, false, true)

				if ex_strike:
					_append_log_full(Enums.LogType.LogType_Strike, performing_player, "sets an EX attack!")
					active_strike.initiator_ex_card = card_db.get_card(ex_card_id)
					performing_player.remove_card_from_hand(ex_card_id, false, true)
				else:
					_append_log_full(Enums.LogType.LogType_Strike, performing_player, "sets their attack.")

			var reveal_immediately = false
			if active_strike.initiator.next_strike_faceup or strike_from_boosts:
				reveal_immediately = true
				active_strike.initiator_set_face_up = true
				active_strike.initiator.next_strike_faceup = false
				var card_name = card_db.get_card_name(card_id)
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "sets %s as a face-up attack!" % _log_card_name(card_name))

			# Face attack bonus (applied after initialize_new_strike cleared boosts)
			if use_face_attack:
				_apply_face_attack_bonus(performing_player)

			_minato_apply_seal_power_bonus()

			# Send the EX first as that is visual and logic is triggered off the regular one.
			if not delayed_wild_strike:
				if ex_strike:
					create_event(Enums.EventType.EventType_Strike_Started_Ex, performing_player.my_id, ex_card_id, "", reveal_immediately)
				create_event(Enums.EventType.EventType_Strike_Started, performing_player.my_id, card_id, "", reveal_immediately, ex_strike)
			continue_setup_strike()

		Enums.GameState.GameState_Strike_Opponent_Set_First:
			if opponent_sets_first: # should always be true
				initialize_new_strike(performing_player, opponent_sets_first)
				var opponent_name = _get_player(get_other_player(performing_player.my_id)).name
				_append_log_full(Enums.LogType.LogType_Strike, performing_player, "initiates a strike! %s will set their attack first." % opponent_name)
				_minato_apply_seal_power_bonus()
				continue_setup_strike()

		Enums.GameState.GameState_Strike_Opponent_Response:
			if active_strike.waiting_for_reading_response:
				active_strike.waiting_for_reading_response = false
				# Reset effect counter due to reading card choice
				active_strike.effects_resolved_in_timing = 0

			if wild_strike and ex_card_id != -1:
				# This is striking with an extra strike option.
				var strike_option = performing_player.get_extra_strike_option(ex_card_id)
				_append_log_full(Enums.LogType.LogType_Strike, performing_player,
					"sets their attack from %s." % [strike_option["option_name"]])
				match strike_option["effect_type"]:
					StrikeEffects.StrikeWithBuddyCard:
						# This effect assumes there is 1 card in the set aside zone.
						for effect in strike_option["special_effects"]:
							handle_strike_effect(-1, effect, performing_player)
						performing_player.strike_with_set_aside_card(0)
						card_id = active_strike.defender_card.id
			elif wild_strike:
				_append_log_full(Enums.LogType.LogType_Strike, performing_player, "wild swings!")
				if delayed_wild_strike:
					performing_player.wild_strike_delayed()
				else:
					performing_player.wild_strike()
					if game_over:
						return true
					card_id = active_strike.defender_card.id
			else:
				active_strike.defender_card = card_db.get_card(card_id)
				if strike_from_boosts:
					if card_id in performing_player.boost_id_locations:
						active_strike.defender_set_from_boost_space = performing_player.get_boost_location(card_id)
					performing_player.remove_from_continuous_boosts(card_db.get_card(card_id), StrikeEffects.Strike)
					active_strike.defender_set_from_boosts = true
				elif strike_from_stored_zone:
					active_strike.defender_set_from_stored_zone = true
					performing_player.remove_from_set_aside(card_id)
					_append_log_full(Enums.LogType.LogType_Strike, performing_player, "sets their attack from %s!" % strike_from_stored_zone_name)
				else:
					performing_player.remove_card_from_hand(card_id, false, true)

				if ex_strike:
					_append_log_full(Enums.LogType.LogType_Strike, performing_player, "sets an EX attack!")
					active_strike.defender_ex_card = card_db.get_card(ex_card_id)
					performing_player.remove_card_from_hand(ex_card_id, false, true)
				else:
					_append_log_full(Enums.LogType.LogType_Strike, performing_player, "sets their attack.")

			if not delayed_wild_strike:
				# Send the EX first as that is visual and logic is triggered off the regular one.
				if ex_strike:
					create_event(Enums.EventType.EventType_Strike_Response_Ex, performing_player.my_id, ex_card_id)
				create_event(Enums.EventType.EventType_Strike_Response, performing_player.my_id, card_id, "", strike_from_boosts, ex_strike)
			# Face attack bonus: defender face attack
			if use_face_attack:
				_apply_face_attack_bonus(performing_player)
			continue_setup_strike()
	return true

func do_pay_strike_cost(
	performing_player : Player,
	card_ids : Array,
	wild_strike : bool,
	discard_ex_first : bool = true,
	use_free_force = false,
	spent_life_for_force : int = 0,
	pay_alternative_life_cost : bool = false,
	spent_life_for_gauge : int = 0
	) -> bool:
	printlog("SubAction: PAY_STRIKE by %s cards %s wild %s" % [performing_player.name, card_ids, str(wild_strike)])
	if game_state != Enums.GameState.GameState_PlayerDecision:
		printlog("ERROR: Tried to pay costs but not in decision state.")
		return false
	if decision_info.type != Enums.DecisionType.DecisionType_PayStrikeCost_CanWild and decision_info.type != Enums.DecisionType.DecisionType_PayStrikeCost_Required:
		printlog("ERROR: Tried to pay costs but not in correct decision type.")
		return false
	var card = active_strike.get_player_card(performing_player)
	if decision_info.type == Enums.DecisionType.DecisionType_PayStrikeCost_Required and wild_strike:
		# Only allowed if you can't pay the cost.
		var force_cost = get_force_cost(performing_player, card)
		var gauge_cost = get_gauge_cost(performing_player, card)
		if performing_player.can_pay_cost(force_cost, gauge_cost):
			printlog("ERROR: Tried to wild strike when not allowed.")
			return false
	if decision_info.player != performing_player.my_id:
		printlog("ERROR: Tried to pay costs for wrong player.")
		return false

	if wild_strike:
		var invalid_by_choice = decision_info.type == Enums.DecisionType.DecisionType_PayStrikeCost_CanWild
		_append_log_full(Enums.LogType.LogType_Strike, performing_player, "chooses to wild swing instead of validating %s." % card.definition['display_name'])
		# Replace existing card with a wild strike
		var current_card = active_strike.get_player_card(performing_player)
		performing_player.invalidate_card(current_card, invalid_by_choice)
		performing_player.wild_strike(true)
		var new_card = active_strike.get_player_card(performing_player)
		_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "wild swings %s!" % new_card.definition['display_name'])
	else:
		var force_cost = get_force_cost(performing_player, card)
		var gauge_cost = get_gauge_cost(performing_player, card)
		var alternative_life_cost = get_alternative_life_cost(performing_player, card)
		if alternative_life_cost == 0 and pay_alternative_life_cost:
			printlog("ERROR: Tried to pay alternative cost but there isn't one.")
			return false
		if performing_player.strike_stat_boosts.may_generate_gauge_with_force:
			# Convert the gauge cost to a force cost.
			force_cost = gauge_cost
			gauge_cost = 0

		if not pay_alternative_life_cost:
			# If they aren't paying the alternate cost, zero it out so it isn't considered.
			alternative_life_cost = 0

		if performing_player.can_pay_cost_with(
			card_ids,
			force_cost,
			gauge_cost,
			use_free_force,
			spent_life_for_force,
			alternative_life_cost,
			spent_life_for_gauge
			):
			performing_player.strike_stat_boosts.strike_payment_card_ids = card_ids
			if card_ids.size() > 0:
				var card_names = card_db.get_card_name(card_ids[0])
				for i in range(1, card_ids.size()):
					card_names += ", " + card_db.get_card_name(card_ids[i])
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "validates by discarding %s." % _log_card_name(card_names))
			else:
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "validates with passive bonus.")

			if not handle_spend_life_for_force(performing_player, spent_life_for_force):
				return false
			if spent_life_for_gauge > 0:
				performing_player.spend_life(spent_life_for_gauge)
				_append_log_full(Enums.LogType.LogType_Health, performing_player, "spends %s life to generate gauge!" % [str(spent_life_for_gauge)])
			if pay_alternative_life_cost and not handle_spend_life_cost(performing_player, alternative_life_cost):
				return false

			if game_over:
				return true

			var where_to_discard = 0
			if not discard_ex_first and active_strike.get_player_ex_card(performing_player) != null:
				where_to_discard = 1
			var cards_to_discard = []
			var transforms_to_seal = []
			for payment_card_id in card_ids:
				if performing_player.tournelouse_may_seal_for_gauge and performing_player.is_card_in_transforms(payment_card_id):
					transforms_to_seal.append(payment_card_id)
				else:
					cards_to_discard.append(payment_card_id)
			if cards_to_discard.size() > 0:
				performing_player.discard(cards_to_discard, where_to_discard, true)
			for transform_card_id in transforms_to_seal:
				var transform_card = card_db.get_card(transform_card_id)
				performing_player.remove_from_transforms(transform_card)
				performing_player.add_to_sealed(transform_card)
				_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "seals %s to generate gauge." % _log_card_name(transform_card.definition['display_name']))
			performing_player.tournelouse_may_seal_for_gauge = false
			performing_player.total_force_spent_this_turn += force_cost

			if active_strike.extra_attack_in_progress:
				active_strike.extra_attack_data.extra_attack_state = ExtraAttackState.ExtraAttackState_DuringStrikeBonuses
			else:
				match active_strike.strike_state:
					StrikeState.StrikeState_Initiator_PayCosts:
						active_strike.strike_state = StrikeState.StrikeState_Defender_PayCosts
					StrikeState.StrikeState_Defender_PayCosts:
						active_strike.strike_state = StrikeState.StrikeState_DuringStrikeBonuses
		else:
			printlog("ERROR: Tried to pay costs but not correct cards.")
			return false
	continue_resolve_strike()
	return true

func do_force_for_armor(performing_player : Player, card_ids : Array, use_free_force : bool = false, spent_life_for_force : int = 0) -> bool:
	printlog("SubAction: FORCEARMOR by %s cards %s" % [performing_player.name, card_ids])
	if game_state != Enums.GameState.GameState_PlayerDecision or decision_info.type != Enums.DecisionType.DecisionType_ForceForArmor:
		printlog("ERROR: Tried to force for armor but not in decision state.")
		return false
	if decision_info.player != performing_player.my_id:
		printlog("ERROR: Tried to force for armor for wrong player.")
		return false

	var use_gauge_instead = decision_info.limitation == "gauge"
	if use_gauge_instead:
		for card_id in card_ids:
			if not performing_player.is_card_in_gauge(card_id):
				printlog("ERROR: Tried to force(gauge) for armor with card not in gauge.")
				return false
	else:
		for card_id in card_ids:
			if not performing_player.is_card_in_hand(card_id) and not performing_player.is_card_in_gauge(card_id):
				printlog("ERROR: Tried to force for armor with card not in hand or gauge.")
				return false

	var force_generated = 0
	if use_gauge_instead:
		force_generated = len(card_ids)
	else:
		force_generated = performing_player.get_force_with_cards(card_ids, "FORCE_FOR_ARMOR", false, use_free_force)
	force_generated += performing_player.get_force_from_spent_life(spent_life_for_force)
	if not handle_spend_life_for_force(performing_player, spent_life_for_force):
		return false
	if game_over:
		return true
	performing_player.total_force_spent_this_turn += force_generated

	if force_generated > 0:
		var card_names = ""
		if card_ids.size() > 0:
			card_names = card_db.get_card_name(card_ids[0])
			for i in range(1, card_ids.size()):
				card_names += ", " + card_db.get_card_name(card_ids[i])
		else:
			card_names = "passive bonus"
		if use_gauge_instead:
			_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "spends gauge for armor: %s." % _log_card_name(card_names))
		else:
			_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "discards cards as force for armor: %s." % _log_card_name(card_names))
		var armor_per_force = decision_info.amount
		performing_player.discard(card_ids, 0, true)
		handle_strike_effect(decision_info.choice_card_id, {'effect_type': StrikeEffects.Armorup, 'amount': force_generated * armor_per_force}, performing_player)
	continue_resolve_strike()
	return true

func do_boost_cancel(performing_player : Player, gauge_card_ids : Array, doing_cancel : bool) -> bool:
	printlog("SubAction: BOOST_CANCEL by %s cards %s cancel %s" % [performing_player.name, gauge_card_ids, str(doing_cancel)])
	if game_state != Enums.GameState.GameState_PlayerDecision or decision_info.type != Enums.DecisionType.DecisionType_BoostCancel:
		printlog("ERROR: Tried to cancel boost but not in decision state.")
		return false
	if decision_info.player != performing_player.my_id:
		printlog("ERROR: Tried to boost cancel wrong player.")
		return false
	if not active_boost:
		printlog("ERROR: Tried to cancel boost but no active boost.")
		return false
	if doing_cancel and len(gauge_card_ids) < card_db.get_card_cancel_cost(active_boost.card.id):
		printlog("ERROR: Tried to cancel boost with too few cards.")
		return false
	for id in gauge_card_ids:
		if not performing_player.is_card_in_gauge(id):
			# Card not found, error
			printlog("ERROR: Tried to cancel boost with cards that aren't in gauge.")
			return false

	change_game_state(Enums.GameState.GameState_Boost_Processing)

	if doing_cancel:
		var card_names = card_db.get_card_name(gauge_card_ids[0])
		for i in range(1, gauge_card_ids.size()):
			card_names += ", " + card_db.get_card_name(gauge_card_ids[i])
		_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "spends gauge to Cancel, discarding %s." % _log_card_name(card_names))
		performing_player.discard(gauge_card_ids, 0, true)
		performing_player.on_cancel_boost()
		active_boost.action_after_boost = true

	# Ky, for example, has a choice after canceling the first time.
	if game_state != Enums.GameState.GameState_PlayerDecision:
		boost_play_cleanup(performing_player)
	return true

## Select cards from `performing_player`'s hand to be moved. The destination of
## the move is not specified, and is instead defined by the currently active
## decision.
func do_relocate_card_from_hand(performing_player : Player, card_ids : Array) -> bool:
	printlog("SubAction: RELOCATE_CARD_FROM_HAND by %s: %s" % [get_player_name(performing_player.my_id), card_ids])
	if decision_info.player != performing_player.my_id:
		printlog("ERROR: Tried to do_relocate_card_from_hand for wrong player.")
		return false
	if game_state != Enums.GameState.GameState_PlayerDecision or decision_info.type != Enums.DecisionType.DecisionType_CardFromHandToGauge:
		printlog("ERROR: Tried to do_relocate_card_from_hand but not in decision state.")
		return false
	for card_id in card_ids:
		var restricted_to_card_ids = decision_info.effect.get("restricted_to_card_ids", [])
		if restricted_to_card_ids:
			if not card_id in restricted_to_card_ids:
				printlog("ERROR: Tried to do_relocate_card_from_hand with card not in restricted list.")
				return false
		if not performing_player.is_card_in_hand(card_id):
			printlog("ERROR: Tried to do_relocate_card_from_hand with card not in hand.")
			return false

	if card_ids.size() > 0:
		for card_id in card_ids:
			if decision_info.destination == "gauge":
				performing_player.move_card_from_hand_to_gauge(card_id)
			elif decision_info.destination == "topdeck":
				performing_player.move_card_from_hand_to_deck(card_id)
			elif decision_info.destination == "bottomdeck":
				performing_player.move_card_from_hand_to_deck(card_id, 0, true)
			elif decision_info.destination == "deck":
				performing_player.shuffle_card_from_hand_to_deck(card_id)
			elif decision_info.destination == "stored_cards":
				var secret = performing_player.is_stored_zone_facedown()
				performing_player.move_card_from_hand_to_stored_cards(card_id, secret)
			elif decision_info.destination == "umina_dreamlands":
				# Umina Dreamlands: move card from hand to set_aside, handle old card.
				var umina_ph_card = card_db.get_card(card_id)
				if umina_ph_card != null:
					_umina_make_room_in_dreamlands(performing_player)
					performing_player.remove_card_from_hand(card_id, true, false)
					performing_player.add_to_set_aside(umina_ph_card)
					_append_log_full(Enums.LogType.LogType_Effect, performing_player, "places %s into Dreamlands." % _log_card_name(umina_ph_card.id))
					create_event(Enums.EventType.EventType_AddToStored, performing_player.my_id, card_id)
					_umina_check_slipping_away(performing_player, card_id)
			else:
				assert(false, "Unhandled destination %s for do_relocate_card_from_hand" % decision_info.destination)

	# Log message
	if decision_info.destination == "gauge":
		var card_names = card_db.get_card_names(card_ids)
		_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "moves %s card(s) from hand to gauge: %s" % [str(card_ids.size()), _log_card_name(card_names)])
	elif decision_info.destination == "topdeck":
		_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "moves %s card(s) from hand to top of deck." % str(card_ids.size()))
	elif decision_info.destination == "bottomdeck":
		_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "moves %s card(s) from hand to bottom of deck." % str(card_ids.size()))
	elif decision_info.destination == "deck":
		_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "shuffles %s card(s) from hand into deck." % str(card_ids.size()))
	elif decision_info.destination == "stored_cards":
		var stored_zone_name = performing_player.get_stored_zone_name()
		_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "moves %s card(s) from hand to %s." % [str(card_ids.size()), stored_zone_name])

	set_player_action_processing_state()

	if decision_info.bonus_effect and card_ids.size() > 0:
		var per_card_effect = decision_info.bonus_effect.duplicate()
		per_card_effect['amount'] = card_ids.size() * per_card_effect.get("amount", 1)
		do_effect_if_condition_met(performing_player, decision_info.choice_card_id, per_card_effect, null)

	continue_player_action_resolution(performing_player)
	return true

func do_boost_name_card_choice_effect(performing_player : Player, card_id : int) -> bool:
	var card_name = "the card " + card_db.get_card_name(card_id)
	if card_id == -1:
		card_name = "a nonexistent card"
	printlog("SubAction: BOOST_NAME_CARD by %s; named %s" % [get_player_name(performing_player.my_id), card_name])
	if decision_info.player != performing_player.my_id:
		printlog("ERROR: Tried to name card for wrong player.")
		return false
	if game_state != Enums.GameState.GameState_PlayerDecision:
		printlog("ERROR: Tried to make a choice but not in decision state.")
		return false

	var effect = {
		"effect_type": decision_info.effect_type,
		"card_id": card_id,
	}
	_append_log_full(Enums.LogType.LogType_Effect, performing_player, "names %s." % _log_card_name(card_name))
	set_player_action_processing_state()
	handle_strike_effect(decision_info.choice_card_id, effect, performing_player)
	continue_player_action_resolution(performing_player)
	return true

func _is_action_resolution_in_progress() -> bool:
	return active_start_of_turn_effects or active_end_of_turn_effects or active_overdrive or active_boost \
		or active_character_action or active_exceed or active_change_cards or active_prepare \
		or active_special_draw_effect or active_post_action_effect or active_strike or preparing_boost_info \
		or active_spend_to_repeat_effect_info

func do_choice(performing_player : Player, choice_index : int) -> bool:
	printlog("SubAction: CHOICE by %s card %s" % [performing_player.name, str(choice_index)])
	if decision_info.player != performing_player.my_id:
		printlog("ERROR: Tried to name card for wrong player.")
		return false
	if game_state != Enums.GameState.GameState_PlayerDecision:
		# Ignore a late/duplicate choice input (e.g. from a network race) rather than erroring
		# if we're already resolving an action.
		if _is_action_resolution_in_progress():
			return true
		printlog("ERROR: Tried to make a choice but not in decision state.")
		return false
	if decision_info.choice == null or choice_index >= len(decision_info.choice):
		printlog("ERROR: Tried to make a choice that doesn't exist.")
		return false

	var card_id = decision_info.choice_card_id
	var effect = decision_info.choice[choice_index].duplicate()
	if decision_info.type == Enums.DecisionType.DecisionType_EffectChoice and not performing_player.can_choose_effect(effect):
		printlog("ERROR: Tried to select an unavailable effect.")
		return false
	if 'card_id' in effect:
		card_id = effect['card_id']
	var copying_effect = false
	if decision_info.effect_type:
		copying_effect = decision_info.effect_type == StrikeEffects.CopyOtherHitEffect
	if decision_info.multiple_choice_amount > 1:
		# This is a "choose multiple" effect, so the player can choose again
		# from the remaining effects.
		# Add an "and" to the effect the player chose.
		# Only include choices from the original that weren't chosen.
		# NOTE: This assumes that none of the effects have "and" on them already.
		var remaining_choices = decision_info.multiple_choice_amount - 1
		var choice_list = []
		for i in range(decision_info.choice.size()):
			if i != choice_index:
				choice_list.append(decision_info.choice[i])
		var and_choice_effect = {
			"effect_type": StrikeEffects.Choice,
				StrikeEffects.Choice: choice_list,
				"multiple_amount": remaining_choices
		}
		effect['and'] = and_choice_effect

	set_player_action_processing_state()

	if decision_info.type == Enums.DecisionType.DecisionType_ChooseSimultaneousEffect:
		if copying_effect:
			# If we're duplicating an effect, no need to remove it yet
			decision_info.effect_type = ""
		else:
			# This was the player choosing what to do next.
			# Remove this effect from the remaining effects.
			erase_remaining_effect(get_base_remaining_effect(effect))

	# Carry forward the original effect source to sub-effects so that
	# effects like discard_random (for Eugenia's passive) can correctly
	# identify who caused them, even when the choice is made by the opponent.
	# Choice effects are stamped with their source when the decision is created;
	# anything else (e.g. ordering simultaneous effects) belongs to the chooser.
	if '_source_player_id' not in effect:
		effect['_source_player_id'] = performing_player.my_id
	var saved_source = _last_effect_source_player_id
	# Record what the player is choosing from so a cancellable sub-decision
	# (e.g. Tournelouse's seal-a-transform prompt) can put them back on this
	# exact choice instead of inventing a new one.
	var saved_choice_undo = _effect_choice_undo
	if decision_info.type == Enums.DecisionType.DecisionType_EffectChoice:
		_effect_choice_undo = {
			"player": decision_info.player,
			"choice": decision_info.choice,
			"choice_card_id": decision_info.choice_card_id,
			"multiple_choice_amount": decision_info.multiple_choice_amount,
			"queued_effect_chain": queued_effect_chain,
		}
	else:
		_effect_choice_undo = {}
	do_effect_if_condition_met(performing_player, card_id, effect, null)
	_effect_choice_undo = saved_choice_undo
	_last_effect_source_player_id = saved_source
	continue_player_action_resolution(performing_player)
	return true

func set_player_action_processing_state():
	if active_start_of_turn_effects or active_end_of_turn_effects or active_overdrive or active_boost \
	or active_character_action or active_exceed or active_change_cards or active_prepare \
	or active_special_draw_effect or active_post_action_effect or preparing_boost_info \
	or active_spend_to_repeat_effect_info:
		game_state = Enums.GameState.GameState_Boost_Processing
	elif active_strike:
		game_state = Enums.GameState.GameState_Strike_Processing
	else:
		printlog("ERROR: Unexpected game state - no active thing to be resolving?")
		assert(false)

func continue_player_action_resolution(performing_player : Player):
	# This function is intended to be called at the end of the various do_* functions
	# that are called by the game wrapper to resolve player actions/decisions.
	if game_over:
		return

	# Renea pre-strike: continue processing next facedown effect
	# Don't proceed if a PlayerDecision is pending (e.g. a "now" effect created a choice)
	if performing_player.renea_pre_strike_effects.size() > 0 and performing_player.renea_pre_strike_index < performing_player.renea_pre_strike_effects.size() \
	and game_state != Enums.GameState.GameState_PlayerDecision:
		_renea_process_next(performing_player)
		return
	# Renea pre-strike: after the last effect's PlayerDecision resolves, fire ForceStartStrike
	if performing_player.renea_pre_strike_effects.size() > 0 and performing_player.renea_pre_strike_index >= performing_player.renea_pre_strike_effects.size():
		handle_strike_effect(-1, {"effect_type": "renea_pre_strike_done"}, performing_player)
		return
	if performing_player.renea_pre_strike_effects.size() == 0 and performing_player.renea_pre_strike_index == 0 and game_state == Enums.GameState.GameState_PickAction and not active_boost:
		return

	# Handle the wacky forced boost cases (Faust/Platinum/Hazama),
	# then, if the player has a decision it just returns.
	# If they don't, call the appropriate continue/do_remaining function
	# depending on what is active.
	if game_state == Enums.GameState.GameState_PlayerDecision and decision_info.type == Enums.DecisionType.DecisionType_ForceBoostSustainTopdeck:
		# Handle stupid Faust case.
		do_topdeck_boost()
	elif game_state == Enums.GameState.GameState_PlayerDecision and decision_info.type == Enums.DecisionType.DecisionType_ForceBoostSustainTopDiscard:
		do_discard_boost()
	else:
		if game_state not in [
			Enums.GameState.GameState_PlayerDecision,
			Enums.GameState.GameState_PickAction,
			Enums.GameState.GameState_DiscardDownToMax,
			Enums.GameState.GameState_WaitForStrike,
		]:
			if active_boost and not active_boost.checked_counter:
				# If we're in the middle of resolving a counter-boost effect, control was turned
				# to the other player at a weird timing; queued effects shouldn't be resolved yet
				pass
			else:
				do_queued_effects(performing_player)

		if game_state != Enums.GameState.GameState_PlayerDecision:
			if active_special_draw_effect:
				check_hand_size_advance_turn(performing_player)
			elif active_spend_to_repeat_effect_info:
				continue_spend_to_repeat_effect(performing_player)
			elif active_post_action_effect:
				post_action_effects_resolved += 1
				check_post_action_effects(performing_player)
			elif active_end_of_turn_effects:
				continue_end_turn()
			elif active_start_of_turn_effects:
				continue_begin_turn()
			elif active_overdrive and not overdrive_boost_paused:
				do_remaining_overdrive(performing_player)
			elif preparing_boost_info:
				var boost_performing_player = preparing_boost_info['performing_player']
				var boost_card_id = preparing_boost_info['card_id']
				var boost_additional_boost_ids = preparing_boost_info['additional_boost_ids']
				var boost_shuffle_discard_on_boost_cleanup = preparing_boost_info['shuffle_discard_on_boost_cleanup']
				preparing_boost_info = {}
				begin_resolve_boost(boost_performing_player, boost_card_id, boost_additional_boost_ids, boost_shuffle_discard_on_boost_cleanup)
			elif active_boost:
				if active_boost.checked_counter:
					active_boost.effects_resolved += 1
				else:
					active_boost.counters_resolved += 1
				continue_resolve_boost()
			elif active_strike:
				active_strike.effects_resolved_in_timing += 1
				continue_resolve_strike()
			elif active_character_action:
				active_character_action = false
				active_bonus_turn_action = false
				if game_state != Enums.GameState.GameState_WaitForStrike and game_state != Enums.GameState.GameState_Strike_Opponent_Set_First:
					check_hand_size_advance_turn(performing_player)
			elif active_exceed:
				active_exceed = false
				if game_state != Enums.GameState.GameState_WaitForStrike:
					check_hand_size_advance_turn(performing_player)
			elif active_change_cards:
				active_change_cards = false
				if game_state != Enums.GameState.GameState_WaitForStrike:
					check_hand_size_advance_turn(performing_player)
			elif active_prepare:
				prepare_effects_resolved += 1
				continue_resolve_prepare(performing_player)
			else:
				# End of turn states (pick action for next player or discard down for current) or strikes are expected.
				if game_state == Enums.GameState.GameState_PickAction or game_state == Enums.GameState.GameState_DiscardDownToMax or game_state == Enums.GameState.GameState_WaitForStrike:
					pass
				else:
					assert(false, "ERROR: Unexpected game state - no active action resolution")

func do_mulligan(performing_player : Player, card_ids : Array) -> bool:
	printlog("InitialAction: MULLIGAN by %s cards %s" % [performing_player.name, card_ids])
	if performing_player.mulligan_complete:
		printlog("ERROR: Tried to mulligan but already done.")
		return false
	if game_state != Enums.GameState.GameState_Mulligan:
		printlog("ERROR: Tried to mulligan but not in correct game state.")
		return false

	for card_id in card_ids:
		if not performing_player.is_card_in_hand(card_id):
			printlog("ERROR: Tried to mulligan with card not in hand.")
			return false

	performing_player.mulligan(card_ids)
	_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "mulligans %s card(s)." % str(len(card_ids)))
	if player.mulligan_complete and opponent.mulligan_complete:
		change_game_state(Enums.GameState.GameState_PickAction)
		_append_log_full(Enums.LogType.LogType_Default, _get_player(active_turn_player), "'s Turn Start!")
		create_event(Enums.EventType.EventType_AdvanceTurn, active_turn_player, 0)
	else:
		create_event(Enums.EventType.EventType_MulliganDecision, get_other_player(performing_player.my_id), 0)
	return true

func do_choose_from_boosts(performing_player : Player, card_ids : Array) -> bool:
	printlog("SubAction: CHOOSE FROM BOOSTS by %s cards: %s" % [performing_player.name, str(card_ids)])
	if game_state != Enums.GameState.GameState_PlayerDecision or decision_info.type != Enums.DecisionType.DecisionType_ChooseFromBoosts:
		printlog("ERROR: Tried to choose from boosts but not in correct game state.")
		return false

	# Validation.
	if card_ids.size() < decision_info.amount_min or card_ids.size() > decision_info.amount:
		printlog("ERROR: Tried to choose from boosts with wrong number of cards.")
		return false

	var choose_effect = decision_info.effect
	var choosing_transform = choose_effect and (choose_effect.get("effect_type") in [StrikeEffects.SealTransformForPowerup, StrikeEffects.SealTransformForArmorup] or choose_effect.get("tournelouse_ouroboros_return_transform"))
	for card_id in card_ids:
		if choosing_transform:
			if not performing_player.is_card_in_transforms(card_id):
				printlog("ERROR: Tried to choose from transforms with card not in transforms.")
				return false
		elif not performing_player.is_card_in_continuous_boosts(card_id):
			printlog("ERROR: Tried to choose from boosts with card not in boosts.")
			return false
		if choose_effect and choose_effect.get("tournelouse_ouroboros_return_transform") and _is_tournelouse_ouroboros_bargeist_return_blocked(performing_player, card_id, choose_effect.get("hand_card_id", -1)):
			printlog("ERROR: Tried to return Bargeist Fang while using it to transform a duplicate normal.")
			return false
		if choose_effect and choose_effect.get("tournelouse_ouroboros_return_transform") and card_id in choose_effect.get("paid_card_ids", []):
			printlog("ERROR: Tried to return a card already chosen for Ouroboros force payment.")
			return false

	if choosing_transform and choose_effect.get("effect_type") in [StrikeEffects.SealTransformForPowerup, StrikeEffects.SealTransformForArmorup]:
		_tournelouse_transform_bonus_undo = {}
		set_player_action_processing_state()
		for card_id in card_ids:
			var transform_card = card_db.get_card(card_id)
			performing_player.remove_from_transforms(transform_card)
			performing_player.add_to_sealed(transform_card)
			_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "seals %s." % _log_card_name(transform_card.definition['display_name']))
			var stat_effect = { "effect_type": StrikeEffects.Powerup if choose_effect.get("effect_type") == StrikeEffects.SealTransformForPowerup else StrikeEffects.Armorup, "amount": choose_effect.get("amount", 2), "character_effect": true }
			handle_strike_effect(decision_info.choice_card_id, stat_effect, performing_player)
		continue_player_action_resolution(performing_player)
		return true
	if choosing_transform and choose_effect.get("tournelouse_ouroboros_return_transform"):
		var returned_transform_card = card_db.get_card(card_ids[0])
		var ouroboros_hand_card_id = choose_effect["hand_card_id"]
		_perform_tournelouse_ouroboros_payment(performing_player, choose_effect.get("paid_card_ids", []), choose_effect.get("paid_card_sources", []))
		if not do_ex_transform(performing_player, ouroboros_hand_card_id, -1, false, true):
			printlog("ERROR: Tried to transform Ouroboros hand card through normal transform flow.")
			return false
		performing_player.remove_from_transforms(returned_transform_card)
		performing_player.add_to_hand(returned_transform_card, true)
		_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "returns transform %s to hand." % _log_card_name(returned_transform_card.definition['display_name']))
		if _is_action_resolution_in_progress():
			set_player_action_processing_state()
			continue_player_action_resolution(performing_player)
		return true

	# Move the cards.
	for card_id in card_ids:
		create_event(Enums.EventType.EventType_SustainBoost, performing_player.my_id, card_id)
		performing_player.sustained_boosts.append(int(card_id))
		var boost_name = _get_boost_and_card_name(card_db.get_card(card_id))
		_append_log_full(Enums.LogType.LogType_Effect, performing_player, "sustains their continuous boost %s." % boost_name)

	set_player_action_processing_state()
	continue_player_action_resolution(performing_player)
	return true

func do_cancel_tournelouse_transform_bonus_choice(performing_player : Player) -> bool:
	printlog("SubAction: CANCEL TOURNELOUSE TRANSFORM BONUS CHOICE by %s" % performing_player.name)
	if decision_info.player != performing_player.my_id:
		printlog("ERROR: Tried to cancel transform bonus choice for wrong player.")
		return false
	if game_state != Enums.GameState.GameState_PlayerDecision or decision_info.type != Enums.DecisionType.DecisionType_ChooseFromBoosts:
		printlog("ERROR: Tried to cancel transform bonus choice but not in correct game state.")
		return false

	var choose_effect = decision_info.effect
	if choose_effect == null or not (choose_effect.get("effect_type") in [StrikeEffects.SealTransformForPowerup, StrikeEffects.SealTransformForArmorup]):
		printlog("ERROR: Tried to cancel transform bonus choice for unsupported effect.")
		return false

	var undo_info = _tournelouse_transform_bonus_undo
	_tournelouse_transform_bonus_undo = {}

	var choice_player_id = performing_player.my_id
	var source_card_id = decision_info.choice_card_id
	var multiple_amount = 1
	var choices = []
	if undo_info:
		# Put the player back on the exact choice that led here, including any
		# queued follow-up effects that the chosen option added.
		queued_effect_chain = undo_info["queued_effect_chain"]
		choice_player_id = undo_info["player"]
		source_card_id = undo_info["choice_card_id"]
		multiple_amount = undo_info["multiple_choice_amount"]
		choices = undo_info["choice"]
	else:
		# No recorded choice (e.g. the effect resolved on its own), so rebuild
		# one that looks like it, with Pass last.
		choices = [choose_effect.duplicate(true), { "effect_type": StrikeEffects.Pass }]

	change_game_state(Enums.GameState.GameState_PlayerDecision)
	decision_info.clear()
	decision_info.type = Enums.DecisionType.DecisionType_EffectChoice
	decision_info.player = choice_player_id
	decision_info.choice_card_id = source_card_id
	decision_info.choice = choices
	decision_info.multiple_choice_amount = multiple_amount
	create_event(Enums.EventType.EventType_Strike_EffectChoice, choice_player_id, 0, "EffectOption")
	return true

func _can_tournelouse_transform_card_from_hand(performing_player : Player, card_id : int, excluded_card_ids : Array = []) -> bool:
	if card_id in excluded_card_ids or not performing_player.is_card_in_hand(card_id):
		return false
	var card = card_db.get_card(card_id)
	var can_transform = card.definition['boost']['boost_type'] == "transform"
	can_transform = can_transform or performing_player.can_treat_card_as_transform(card)
	return can_transform and not performing_player.has_card_name_in_zone(card, "transform")

func _is_tournelouse_ouroboros_bargeist_return_blocked(performing_player : Player, transform_card_id : int, hand_card_id : int) -> bool:
	if transform_card_id == -1 or hand_card_id == -1:
		return false
	var transform_card = card_db.get_card(transform_card_id)
	if transform_card.definition.get("id") != "tournelouse_bargeist_fang":
		return false
	var hand_card = card_db.get_card(hand_card_id)
	if not performing_player.can_treat_card_as_transform(hand_card):
		return false
	for existing_transform in performing_player.transforms:
		if existing_transform.id != transform_card_id and existing_transform.definition['display_name'] == hand_card.definition['display_name']:
			return true
	return false

func _get_tournelouse_transform_hand_options(performing_player : Player, excluded_card_ids : Array = []) -> Array:
	var choices = []
	for hand_card in performing_player.hand:
		if _can_tournelouse_transform_card_from_hand(performing_player, hand_card.id, excluded_card_ids):
			choices.append(hand_card.id)
	return choices

func _get_tournelouse_ouroboros_paid_sources(performing_player : Player, card_ids : Array) -> Array:
	var sources = []
	for card_id in card_ids:
		if performing_player.is_card_in_hand(card_id):
			sources.append("hand")
		elif performing_player.is_card_in_gauge(card_id):
			sources.append("gauge")
		else:
			sources.append("")
	return sources

func _begin_tournelouse_ouroboros_force_choice(performing_player : Player, source_card_id : int) -> bool:
	if performing_player.transforms.size() == 0:
		return false
	if _get_tournelouse_transform_hand_options(performing_player).size() == 0:
		return false
	if performing_player.get_available_force() < 1:
		return false
	change_game_state(Enums.GameState.GameState_PlayerDecision)
	decision_info.clear()
	decision_info.player = performing_player.my_id
	decision_info.type = Enums.DecisionType.DecisionType_ForceForEffect
	decision_info.choice_card_id = source_card_id
	decision_info.effect = {
		"effect_type": StrikeEffects.ForceForEffect,
		"force_max": 1,
		"required": true,
		"tournelouse_ouroboros_force": true,
		"per_force_effect": null,
		"overall_effect": { "effect_type": StrikeEffects.Pass }
	}
	# The UI reads this to confirm a hand payment still leaves a card to transform.
	decision_info.choice = _get_tournelouse_transform_hand_options(performing_player)
	create_event(Enums.EventType.EventType_ForceForEffect, performing_player.my_id, 0)
	return true

func _begin_tournelouse_ouroboros_hand_choice(performing_player : Player, source_card_id : int, paid_card_ids : Array, paid_card_sources : Array) -> bool:
	var hand_options = _get_tournelouse_transform_hand_options(performing_player, paid_card_ids)
	if hand_options.size() == 0:
		printlog("ERROR: Tried to start Ouroboros without a legal hand transform option.")
		return false
	change_game_state(Enums.GameState.GameState_PlayerDecision)
	decision_info.clear()
	decision_info.type = Enums.DecisionType.DecisionType_ChooseToDiscard
	decision_info.player = performing_player.my_id
	decision_info.choice_card_id = source_card_id
	decision_info.effect_type = StrikeEffects.TournelouseOuroboros
	decision_info.effect = {
		"amount": 1,
		"tournelouse_ouroboros_select_hand": true,
		"paid_card_ids": paid_card_ids,
		"paid_card_sources": paid_card_sources
	}
	decision_info.choice = hand_options
	decision_info.destination = ""
	decision_info.limitation = "from_array"
	decision_info.can_pass = true
	create_event(Enums.EventType.EventType_Strike_ChooseToDiscard, performing_player.my_id, 1)
	return true

func _begin_tournelouse_ouroboros_transform_choice(performing_player : Player, source_card_id : int, hand_card_id : int, paid_card_ids : Array, paid_card_sources : Array) -> bool:
	change_game_state(Enums.GameState.GameState_PlayerDecision)
	decision_info.clear()
	decision_info.type = Enums.DecisionType.DecisionType_ChooseFromBoosts
	decision_info.player = performing_player.my_id
	decision_info.choice_card_id = source_card_id
	decision_info.amount = 1
	decision_info.amount_min = 1
	decision_info.effect = {
		"effect_type": StrikeEffects.TournelouseOuroborosSelectTransform,
		"tournelouse_ouroboros_return_transform": true,
		"hand_card_id": hand_card_id,
		"paid_card_ids": paid_card_ids,
		"paid_card_sources": paid_card_sources
	}
	create_event(Enums.EventType.EventType_ChooseFromBoosts, performing_player.my_id, 1)
	return true

func _perform_tournelouse_ouroboros_payment(performing_player : Player, paid_card_ids : Array, paid_card_sources : Array):
	for i in range(paid_card_ids.size()):
		var paid_card_id = paid_card_ids[i]
		var source = paid_card_sources[i] if i < paid_card_sources.size() else ""
		if source == "hand" and performing_player.is_card_in_hand(paid_card_id):
			performing_player.discard([paid_card_id], 0, true)
		elif source == "gauge" and performing_player.is_card_in_gauge(paid_card_id):
			performing_player.discard([paid_card_id], 0, true)
	performing_player.total_force_spent_this_turn += 1

func do_cancel_tournelouse_ouroboros_hand_choice(performing_player : Player) -> bool:
	if decision_info.player != performing_player.my_id:
		printlog("ERROR: Tried to cancel Ouroboros hand choice for wrong player.")
		return false
	if game_state != Enums.GameState.GameState_PlayerDecision or decision_info.type != Enums.DecisionType.DecisionType_ChooseToDiscard:
		printlog("ERROR: Tried to cancel Ouroboros hand choice but not in correct game state.")
		return false
	var effect = decision_info.effect
	if effect == null or not effect.get("tournelouse_ouroboros_select_hand"):
		printlog("ERROR: Tried to cancel unsupported Ouroboros hand choice.")
		return false
	var source_card_id = decision_info.choice_card_id
	if not _begin_tournelouse_ouroboros_force_choice(performing_player, source_card_id):
		printlog("ERROR: Tried to cancel back to an Ouroboros force payment that is no longer possible.")
		return false
	return true

func do_cancel_tournelouse_ouroboros_transform_choice(performing_player : Player) -> bool:
	if decision_info.player != performing_player.my_id:
		printlog("ERROR: Tried to cancel Ouroboros transform choice for wrong player.")
		return false
	if game_state != Enums.GameState.GameState_PlayerDecision or decision_info.type != Enums.DecisionType.DecisionType_ChooseFromBoosts:
		printlog("ERROR: Tried to cancel Ouroboros transform choice but not in correct game state.")
		return false
	var effect = decision_info.effect
	if effect == null or not effect.get("tournelouse_ouroboros_return_transform"):
		printlog("ERROR: Tried to cancel unsupported Ouroboros transform choice.")
		return false
	return _begin_tournelouse_ouroboros_hand_choice(performing_player, decision_info.choice_card_id, effect.get("paid_card_ids", []), effect.get("paid_card_sources", []))

func do_choose_from_discard(performing_player : Player, card_ids : Array) -> bool:
	printlog("SubAction: CHOOSE FROM DISCARD by %s cards: %s" % [performing_player.name, str(card_ids)])
	if game_state != Enums.GameState.GameState_PlayerDecision or decision_info.type != Enums.DecisionType.DecisionType_ChooseFromDiscard:
		printlog("ERROR: Tried to choose from discard but not in correct game state.")
		return false

	# Validation.
	if card_ids.size() < decision_info.amount_min or card_ids.size() > decision_info.amount:
		printlog("ERROR: Tried to choose from discard with wrong number of cards.")
		return false

	for card_id in card_ids:
		if decision_info.source == "discard":
			if not performing_player.is_card_in_discards(card_id):
				printlog("ERROR: Tried to choose from discard with card not in discard.")
				return false
		elif decision_info.source == "gauge":
			if not performing_player.is_card_in_gauge(card_id):
				printlog("ERROR: Tried to choose from gauge with card not in gauge.")
				return false
		elif decision_info.source == "sealed":
			if not performing_player.is_card_in_sealed(card_id):
				printlog("ERROR: Tried to choose from discard with card not in sealed.")
				return false
		elif decision_info.source == "overdrive":
			if not performing_player.is_card_in_overdrive(card_id):
				printlog("ERROR: Tried to choose from discard with card not in overdrive.")
				return false
		elif decision_info.source == "outrun_seal":
			if not performing_player.is_card_in_discards(card_id) and not performing_player.is_card_in_gauge(card_id):
				printlog("ERROR: Tried to choose from discard/gauge for Outrun with card in neither zone.")
				return false
		else:
			printlog("ERROR: Tried to choose from discard with unknown source.")
			return false

	for card_id in card_ids:
		var card = card_db.get_card(card_id)
		var limitation = decision_info.limitation
		match limitation:
			"normal":
				if card.definition['type'] != "normal":
					printlog("ERROR: Tried to choose from discard with card that doesn't meet limitation normal.")
					return false
			"special":
				if card.definition['type'] != "special":
					printlog("ERROR: Tried to choose from discard with card that doesn't meet limitation special.")
					return false
			"ultra":
				if card.definition['type'] != "ultra":
					printlog("ERROR: Tried to choose from discard with card that doesn't meet limitation ultra.")
					return false
			"normal/special":
				if card.definition['type'] not in ["normal", "special"]:
					printlog("ERROR: Tried to choose from discard with card that doesn't meet limitation normal/special.")
					return false
			"special/ultra":
				if card.definition['type'] not in ["special", "ultra"]:
					printlog("ERROR: Tried to choose from discard with card that doesn't meet limitation special/ultra.")
					return false
			"continuous":
				if card.definition['boost']['boost_type'] != "continuous":
					printlog("ERROR: Tried to choose from discard with card that doesn't meet limitation continuous.")
					return false
			_:
				pass

	# Move the cards.
	var secret_zones = false
	var minato_outrun_sealed_count = 0
	for card_id in card_ids:
		var destination = decision_info.destination
		if decision_info.source == "discard":
			match destination:
				"deck":
					performing_player.move_card_from_discard_to_deck(card_id)
				"deck_noshuffle":
					performing_player.move_card_from_discard_to_deck(card_id, false)
				"gauge":
					performing_player.move_card_from_discard_to_gauge(card_id)
				"hand":
					performing_player.move_card_from_discard_to_hand(card_id)
				"lightningrod_any_space":
					# Bring this card to the top of the discard pile.
					# The discard_effect will place it as a lightning rod from there.
					performing_player.bring_card_to_top_of_discard(card_id)
				"overdrive":
					performing_player.move_cards_to_overdrive([card_id], "discard")
				"sealed":
					do_seal_effect(performing_player, card_id, "discard")
				"play_boost":
					# This effect currently is expected to put the discarded cards on top of the discard pile.
					# Then the discard_effect is expected to be boost_then_sustain_topdiscard.
					# Assumption that a character doing this doesn't have boosts that alter the discard pile.
					# If a character can put things into discard as a boost, then this could
					# be modified to use the bottom of the discard, or some other zone.
					performing_player.bring_card_to_top_of_discard(card_id)
				"umina_dreamlands":
					# Umina Terror Whispers: put discarded card into Dreamlands.
					var umina_tw_dest_card = card_db.get_card(card_id)
					if umina_tw_dest_card != null:
						_umina_make_room_in_dreamlands(performing_player)
						performing_player.remove_card_from_discards(card_id)
						performing_player.add_to_set_aside(umina_tw_dest_card)
						_append_log_full(Enums.LogType.LogType_Effect, performing_player, "puts %s from discard into Dreamlands." % _log_card_name(card_db.get_card_name(card_id)))
						create_event(Enums.EventType.EventType_AddToStored, performing_player.my_id, card_id)
						_umina_check_slipping_away(performing_player, card_id)
				_:
					printlog("ERROR: Choose from discard destination not implemented.")
					assert(false, "Choose from discard destination not implemented.")
					return false
		elif decision_info.source == "gauge":
			match destination:
				"discard":
					performing_player.discard([card_id])
				_:
					printlog("ERROR: Choose from gauge destination not implemented.")
					assert(false, "Choose from gauge destination not implemented.")
					return false
		elif decision_info.source == "sealed":
			match destination:
				"hand":
					performing_player.move_card_from_sealed_to_hand(card_id)
					secret_zones = performing_player.sealed_area_is_secret
				"gauge":
					performing_player.move_card_from_sealed_to_gauge(card_id)
				_:
					printlog("ERROR: Choose from sealed destination not implemented.")
					assert(false, "Choose from sealed destination not implemented.")
					return false

		elif decision_info.source == "overdrive":
			match destination:
				"discard":
					performing_player.discard([card_id])
				"hand":
					# Drop the discard event because we really just want the add to hand event.
					performing_player.discard([card_id])
					performing_player.move_card_from_discard_to_hand(card_id)
				_:
					printlog("ERROR: Choose from overdrive destination not implemented.")
					assert(false, "Choose from overdrive destination not implemented.")
					return false

		elif decision_info.source == "outrun_seal":
			if performing_player.is_card_in_discards(card_id):
				do_seal_effect(performing_player, card_id, "discard")
			elif performing_player.is_card_in_gauge(card_id):
				var sealed_card = card_db.get_card(card_id)
				performing_player.remove_card_from_gauge(card_id)
				performing_player.add_to_sealed(sealed_card)
			minato_outrun_sealed_count += 1

		else:
			printlog("ERROR: Choose from discard source not implemented.")
			assert(false, "Choose from discard source not implemented.")
			return false
	var dest_name = decision_info.destination
	if dest_name == "deck":
		dest_name = "top of deck"
	var card_names = card_db.get_card_names(card_ids)
	if decision_info.destination == "play_boost":
		_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "plays %s from %s." % [_log_card_name(card_names), decision_info.source])
	elif secret_zones:
		_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "moves %s card(s) from %s to %s." % [str(len(card_ids)), decision_info.source, dest_name])
	else:
		_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "moves card(s) from %s to %s: %s." % [decision_info.source, dest_name, _log_card_name(card_names)])

	set_player_action_processing_state()

	# Do any bonus effect.
	if card_ids.size() > 0 and decision_info.bonus_effect:
		var effect = decision_info.bonus_effect
		effect['discarded_card_ids'] = card_ids
		do_effect_if_condition_met(performing_player, decision_info.choice_card_id, effect, null)

	if decision_info.source == "outrun_seal":
		var minato_otp_draw = int(minato_outrun_sealed_count / 2.0)
		_append_log_full(Enums.LogType.LogType_Effect, performing_player, "Outrun the Past: sealed %s card(s)." % minato_outrun_sealed_count)
		if minato_otp_draw > 0:
			do_effect_if_condition_met(performing_player, decision_info.choice_card_id, {"effect_type": StrikeEffects.Draw, "amount": minato_otp_draw, "discarded_card_ids": card_ids}, null)
		if not minato_pre_strike_context.is_empty():
			var context = minato_pre_strike_context
			minato_pre_strike_context = {}
			active_character_action = context.active_character_action
			for property in context.decision:
				decision_info.set(property, context.decision[property])
			change_game_state(context.game_state)
			var event_type = Enums.EventType.EventType_ForceStartStrike
			if active_strike and active_strike.opponent_sets_first:
				event_type = Enums.EventType.EventType_Strike_OpponentSetsFirst_InitiatorSet
			elif decision_info.source in ["gauge", "sealed"]:
				event_type = Enums.EventType.EventType_Strike_FromGauge
			create_event(event_type, performing_player.my_id, 0)
			return true
		# Defensive Outrun triggers after the initiator's set effects already resolved,
		# so resume the strike setup without replaying them.
		if active_strike and active_strike.strike_state == StrikeState.StrikeState_Initiator_SetEffects:
			_begin_defender_response_after_initiator_set()
			return true
		if active_strike and active_strike.strike_state == StrikeState.StrikeState_Defender_SetFirst:
			strike_setup_defender_response()
			return true
		if not active_strike and active_character_action:
			active_character_action = false
			create_event(Enums.EventType.EventType_ForceStartStrike, performing_player.my_id, 0)
			change_game_state(Enums.GameState.GameState_PickAction)
			return true

	continue_player_action_resolution(performing_player)
	return true

func do_force_for_effect(performing_player : Player, card_ids : Array, treat_ultras_as_single_force : bool, cancel : bool = false, use_free_force : bool = false, spent_life_for_force : int = 0) -> bool:
	if not cancel and not performing_player.can_spend_life(spent_life_for_force):
		printlog("ERROR: Force payment must leave at least 1 life.")
		return false
	printlog("SubAction: FORCE_FOR_EFFECT by %s cards %s" % [performing_player.name, card_ids])
	if game_state != Enums.GameState.GameState_PlayerDecision or decision_info.type != Enums.DecisionType.DecisionType_ForceForEffect:
		printlog("ERROR: Tried to force for effect but not in decision state.")
		return false
	if decision_info.player != performing_player.my_id:
		printlog("ERROR: Tried to force for armor for wrong player.")
		return false

	for card_id in card_ids:
		if not performing_player.is_card_in_hand(card_id) and not performing_player.is_card_in_gauge(card_id):
			printlog("ERROR: Tried to force for effect with card not in hand or gauge.")
			return false

	if decision_info.effect.get("tournelouse_ouroboros_force"):
		if cancel:
			change_game_state(Enums.GameState.GameState_PickAction)
			active_character_action = false
			continue_player_action_resolution(performing_player)
			return true
		if card_ids.size() != 1:
			printlog("ERROR: Ouroboros must pay exactly one card for force.")
			return false
		if performing_player.is_card_in_hand(card_ids[0]) and performing_player.hand.size() <= 1:
			printlog("ERROR: Ouroboros cannot pay the last hand card.")
			return false
		var force_for_ouroboros = performing_player.get_force_with_cards(card_ids, "FORCE_FOR_EFFECT", treat_ultras_as_single_force, use_free_force)
		if force_for_ouroboros < 1:
			printlog("ERROR: Ouroboros force payment did not generate enough force.")
			return false
		if _get_tournelouse_transform_hand_options(performing_player, card_ids).size() == 0:
			printlog("ERROR: Ouroboros payment leaves no legal hand card to transform.")
			return false
		var paid_card_sources = _get_tournelouse_ouroboros_paid_sources(performing_player, card_ids)
		return _begin_tournelouse_ouroboros_hand_choice(performing_player, decision_info.choice_card_id, card_ids.duplicate(), paid_card_sources)

	var force_generated = performing_player.get_force_with_cards(card_ids, "FORCE_FOR_EFFECT", treat_ultras_as_single_force, use_free_force)
	# Free force is drawn from a pool (e.g. Zsolt's force pool) rather than from
	# spent cards, so only ever draw as much of it as the effect can actually
	# use. Without this, a large pool overshoots a small force_max and the
	# payment is rejected outright below. This mirrors how free gauge is capped
	# to gauge_max in do_gauge_for_effect.
	if use_free_force and decision_info.effect['force_max'] != -1:
		var free_available = performing_player.get_free_force_for_payment()
		if free_available > 0:
			var force_from_cards = force_generated - free_available
			var free_allowed = clamp(decision_info.effect['force_max'] - force_from_cards, 0, free_available)
			force_generated = force_from_cards + free_allowed
	force_generated += performing_player.get_force_from_spent_life(spent_life_for_force)
	if cancel:
		# Cannot cancel out of a required force payment (Ouroboros is exempt).
		if decision_info.effect.get("required", false) and not decision_info.effect.get("tournelouse_ouroboros_force", false):
			printlog("ERROR: Tried to cancel a required force payment.")
			return false
		force_generated = 0
		if decision_info.effect.get("cancel_resume_strike") or active_strike:
			change_game_state(Enums.GameState.GameState_Strike_Processing)
		elif active_character_action and active_bonus_turn_action:
			# Declining a bonus action's optional payment backs out of the action.
			change_game_state(Enums.GameState.GameState_PickAction)
			active_character_action = false
			active_bonus_turn_action = false
		elif active_character_action:
			# The character action (or move) has already been taken, so declining
			# a later payment just finishes it rather than refunding the action.
			set_player_action_processing_state()
		elif _is_action_resolution_in_progress():
			# Declining an optional force payment during some other resolution
			# (prepare, boost, start/end of turn, etc.) must resume that
			# resolution; dropping to PickAction here strands the game.
			set_player_action_processing_state()
		else:
			change_game_state(Enums.GameState.GameState_PickAction)
			active_character_action = false
		continue_player_action_resolution(performing_player)
		return true
	var ultras = 0
	# If not treating ultras as a single force, count them
	# to allow overpaying.
	if not treat_ultras_as_single_force:
		for card_id in card_ids:
			var force_value = card_db.get_card_force_value(card_id)
			if force_value == 2:
				ultras += 1

	if performing_player.force_cost_reduction > decision_info.effect['force_max']:
		if decision_info.effect['force_max'] == -1:
			force_generated += performing_player.force_cost_reduction
		else:
			force_generated = decision_info.effect['force_max']

	if decision_info.effect['force_max'] != -1 and force_generated > decision_info.effect['force_max']:
		if force_generated - ultras <= decision_info.effect['force_max']:
			force_generated = decision_info.effect['force_max']
		else:
			printlog("ERROR: Tried to force for effect with too much force.")
			return false
	performing_player.total_force_spent_this_turn += force_generated

	var continuation_player = performing_player
	if 'continuation_switch_player_control' in decision_info.effect and decision_info.effect['continuation_switch_player_control']:
		continuation_player = _get_player(get_other_player(performing_player.my_id))

	set_player_action_processing_state()
	if force_generated > 0:
		var card_names = ""
		if card_ids.size() > 0:
			card_names = card_db.get_card_name(card_ids[0])
			for i in range(1, card_ids.size()):
				card_names += ", " + card_db.get_card_name(card_ids[i])
		else:
			card_names = "passive bonus"

		var decision_effect = null
		var effect_times = 0
		if decision_info.effect.get('per_force_effect') != null:
			decision_effect = decision_info.effect['per_force_effect']
			var interval = 1.0
			if 'force_effect_interval' in decision_info.effect:
				interval = decision_info.effect['force_effect_interval']
			effect_times = floor(force_generated / interval)
			if force_generated > 0 and decision_effect.get('combine_multiple_into_one'):
				# This will work on a single nested "and" that has an amount.
				# If it doesn't have an amount, this won't work as expected.
				decision_effect = decision_effect.duplicate(true)
				decision_effect['amount'] = int(effect_times * decision_effect['amount'])
				var and_effect = decision_effect.get('and')
				if and_effect and and_effect.get("amount"):
					and_effect['amount'] = int(effect_times * and_effect['amount'])
				effect_times = 1
		elif decision_info.effect.get('overall_effect'):
			decision_effect = decision_info.effect['overall_effect']
			effect_times = 1

		var to_overdrive = 'spent_cards_to_overdrive' in decision_effect and decision_effect['spent_cards_to_overdrive']
		if to_overdrive:
			var hand_cards = []
			var gauge_cards = []
			for card_id in card_ids:
				if performing_player.is_card_in_hand(card_id):
					hand_cards.append(card_id)
				elif performing_player.is_card_in_gauge(card_id):
					gauge_cards.append(card_id)
				else:
					assert(false)
					printlog("ERROR: Unexpected source for force sent to overdrive: card id %s" % card_id)
			performing_player.move_cards_to_overdrive(hand_cards, "hand")
			performing_player.move_cards_to_overdrive(gauge_cards, "gauge")
		else:
			_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "generates force by discarding %s." % _log_card_name(card_names))
			performing_player.discard(card_ids, 0, true)

		if not handle_spend_life_for_force(performing_player, spent_life_for_force):
			return false
			
		for i in range(0, effect_times):
			do_effect_if_condition_met(performing_player, decision_info.choice_card_id, decision_effect, null)
			# If decisions have to be made before the loop is done, store and continue later
			if game_state == Enums.GameState.GameState_PlayerDecision and i + 1 < effect_times:
				active_spend_to_repeat_effect_info = {
					"card_id": decision_info.choice_card_id,
					"effect": decision_effect,
					"next_idx": i + 1,
					"effect_times": effect_times
				}
				return true

		if game_over:
			return true

	continue_player_action_resolution(continuation_player)
	return true

func do_gauge_for_effect(performing_player : Player, card_ids : Array) -> bool:
	printlog("SubAction: GAUGE_FOR_EFFECT by %s cards %s" % [performing_player.name, card_ids])
	if game_state != Enums.GameState.GameState_PlayerDecision or decision_info.type != Enums.DecisionType.DecisionType_GaugeForEffect:
		printlog("ERROR: Tried to gauge for effect but not in decision state.")
		return false
	if decision_info.player != performing_player.my_id:
		printlog("ERROR: Tried to gauge for armor for wrong player.")
		return false

	for card_id in card_ids:
		if not performing_player.is_card_in_gauge(card_id):
			printlog("ERROR: Tried to gauge for effect with card not in gauge.")
			return false
	if 'require_specific_card_id' in decision_info.effect:
		var required_card_id = decision_info.effect['require_specific_card_id']
		for card_id in card_ids:
			if card_db.get_card(card_id).definition['id'] != required_card_id:
				printlog("ERROR: Invalid card id selected for card-specific gauge for effect.")
				return false

	if 'valid_card_types' in decision_info.effect:
		for card_id in card_ids:
			if card_db.get_card(card_id).definition['type'] not in decision_info.effect['valid_card_types']:
				printlog("ERROR: Invalid card type selected for type-specific gauge for effect.")
				return false

	# Cap free gauge to the max gauge cost of the effect.
	var gauge_generated = min(performing_player.free_gauge, decision_info.effect['gauge_max'])
	gauge_generated += len(card_ids)

	if decision_info.effect.get("can_pass", false) and gauge_generated == 0:
		# Player declined an optional gauge payment (e.g. declining to exceed).
		if decision_info.effect.get("pass_as_cancel_to_pick_action", false):
			change_game_state(Enums.GameState.GameState_PickAction)
			decision_info.clear()
			active_character_action = false
			continue_player_action_resolution(performing_player)
			return true
		set_player_action_processing_state()
		if decision_info.effect.get("decline_on_death_game_over", false) and performing_player.life <= 0:
			trigger_game_over(performing_player.my_id, Enums.GameOverReason.GameOverReason_Life)
			return true
		continue_player_action_resolution(performing_player)
		return true

	if gauge_generated > decision_info.effect['gauge_max']:
		printlog("ERROR: Tried to gauge for effect with too many cards.")
		return false

	if 'min_gauge' in decision_info.effect and gauge_generated < decision_info.effect['min_gauge']:
		printlog("ERROR: Tried to gauge for effect with too few cards (required %s, got %s)." % [decision_info.effect['min_gauge'], gauge_generated])
		return false

	set_player_action_processing_state()

	if gauge_generated > 0:
		var card_names = ""
		if card_ids.size() > 0:
			card_names = card_db.get_card_name(card_ids[0])
			for i in range(1, card_ids.size()):
				card_names += ", " + card_db.get_card_name(card_ids[i])
		else:
			card_names = "passive bonus"

		var decision_effect = null
		var effect_times = 0
		var per_gauge_only = true
		if decision_info.effect.get('per_gauge_effect') != null:
			decision_effect = decision_info.effect['per_gauge_effect']
			effect_times = gauge_generated
			if gauge_generated > 0 and 'combine_multiple_into_one' in decision_effect and decision_effect['combine_multiple_into_one']:
				# This assumes this effect has no "and" effects.
				decision_effect = decision_effect.duplicate()
				decision_effect['amount'] = effect_times * decision_effect['amount']
				effect_times = 1
			if decision_info.effect.get('overall_effect'):
				per_gauge_only = false
		elif decision_info.effect.get('overall_effect'):
			decision_effect = decision_info.effect['overall_effect']
			effect_times = 1

		var to_hand = 'spent_cards_to_hand' in decision_effect and decision_effect['spent_cards_to_hand']
		var to_overdrive = 'spent_cards_to_overdrive' in decision_effect and decision_effect['spent_cards_to_overdrive']
		if to_hand:
			_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "returns card(s) from gauge to hand: %s." % _log_card_name(card_names))
		elif to_overdrive:
			_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "adds card(s) from gauge to overdrive: %s." % _log_card_name(card_names))
		else:
			_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "spends %s gauge, discarding %s." % [str(gauge_generated), _log_card_name(card_names)])

		# Move the spent cards to the right place.
		if to_hand:
			for card_id in card_ids:
				performing_player.move_card_from_gauge_to_hand(card_id)
		elif to_overdrive:
			performing_player.move_cards_to_overdrive(card_ids, "gauge")
		else:
			performing_player.syrus_dredge_fury_spent_ids = card_ids.duplicate()
			performing_player.discard(card_ids, 0, true)
		if not per_gauge_only:
			# Apply both the per-gauge effect (once per gauge) and the overall effect (once).
			var per_effect = decision_info.effect['per_gauge_effect']
			var per_times = gauge_generated
			if 'combine_multiple_into_one' in per_effect and per_effect['combine_multiple_into_one']:
				per_effect = per_effect.duplicate()
				per_effect['amount'] = gauge_generated * per_effect['amount']
				per_times = 1
			for i in range(0, per_times):
				do_effect_if_condition_met(performing_player, decision_info.choice_card_id, per_effect, null)
			do_effect_if_condition_met(performing_player, decision_info.choice_card_id, decision_info.effect['overall_effect'], null)
		else:
			for i in range(0, effect_times):
				do_effect_if_condition_met(performing_player, decision_info.choice_card_id, decision_effect, null)

	if decision_info.bonus_effect:
		handle_strike_effect(decision_info.choice_card_id, decision_info.bonus_effect, performing_player)

	continue_player_action_resolution(performing_player)
	return true

func continue_spend_to_repeat_effect(performing_player : Player):
	var card_id = active_spend_to_repeat_effect_info['card_id']
	var effect = active_spend_to_repeat_effect_info['effect']
	var effect_times = active_spend_to_repeat_effect_info['effect_times']
	for i in range(active_spend_to_repeat_effect_info['next_idx'], effect_times):
		do_effect_if_condition_met(performing_player, card_id, effect, null)
		if game_state == Enums.GameState.GameState_PlayerDecision and i + 1 < effect_times:
			active_spend_to_repeat_effect_info = {
				"card_id": card_id,
				"effect": effect,
				"next_idx": i + 1,
				"effect_times": effect_times
			}
			return true
	
	active_spend_to_repeat_effect_info = {}
	if game_over:
		return true
	continue_player_action_resolution(performing_player)
	return true

func do_choose_to_discard(performing_player : Player, card_ids):
	var card_names = card_db.get_card_names(card_ids)
	printlog("SubAction: %s choosing to discard %s" % [get_player_name(performing_player.my_id), card_names])
	if decision_info.player != performing_player.my_id:
		printlog("ERROR: Tried to choose to discard for wrong player.")
		return false
	if game_state != Enums.GameState.GameState_PlayerDecision:
		printlog("ERROR: Tried to make a choice but not in decision state.")
		return false

	if decision_info.effect.get("tournelouse_ouroboros_select_hand"):
		if card_ids.size() != 1 or not _can_tournelouse_transform_card_from_hand(performing_player, card_ids[0], decision_info.effect.get("paid_card_ids", [])):
			printlog("ERROR: Tried to choose an illegal hand card for Ouroboros transform.")
			return false
		return _begin_tournelouse_ouroboros_transform_choice(performing_player, decision_info.choice_card_id, card_ids[0], decision_info.effect.get("paid_card_ids", []), decision_info.effect.get("paid_card_sources", []))

	var target_opponent = false
	var target_player = performing_player
	var other_player = _get_player(get_other_player(performing_player.my_id))
	if decision_info.effect['effect_type'] == StrikeEffects.ChooseOpponentCardToDiscard:
		target_opponent = true
		target_player = other_player

	var amount = decision_info.effect['amount']
	var allow_fewer = 'allow_fewer' in decision_info.effect and decision_info.effect['allow_fewer']
	if not (decision_info.can_pass or amount == -1 or allow_fewer):
		if len(card_ids) != amount and target_player.hand.size() >= amount:
			printlog("ERROR: Tried to choose to discard wrong number of cards.")
			return false

	var source = "hand"
	if decision_info.source:
		source = decision_info.source
	for card_id in card_ids:
		if not target_opponent:
			if source == "hand" and not performing_player.is_card_in_hand(card_id):
				printlog("ERROR: Tried to choose to discard with card not in hand.")
				return false
			if source == "hand/gauge" and not (performing_player.is_card_in_hand(card_id) or performing_player.is_card_in_gauge(card_id)):
				printlog("ERROR: Tried to choose to discard with card not in hand/gauge.")
				return false
			if source == "boosts" and not performing_player.is_card_in_continuous_boosts(card_id):
				printlog("ERROR: Tried to choose to discard with card not in boosts.")
				return false
		else:
			if source == "hand" and not other_player.is_card_in_hand(card_id):
				printlog("ERROR: Tried to discard opponent card not in their hand.")
				return false
			if source == "hand/gauge" and not (other_player.is_card_in_hand(card_id) or other_player.is_card_in_gauge(card_id)):
				printlog("ERROR: Tried to discard opponent card not in their hand/gauge.")
				return false
			if source == "boosts" and not other_player.is_card_in_continuous_boosts(card_id):
				printlog("ERROR: Tried to discard opponent card not in their boosts.")
				return false

		if decision_info.limitation and decision_info.limitation not in ["can_pay_cost", "from_array", "same-named", "range_to_opponent"]:
			var card = card_db.get_card(card_id)
			if card.definition['type'] != decision_info.limitation:
				printlog("ERROR: Tried to choose to discard with card that doesn't meet limitation.")
				return false

	var skip_effect = false
	if len(card_ids) == 0:
		skip_effect = true

	var effect = {
		"effect_type": decision_info.effect_type,
		"card_ids": card_ids,
		"destination": decision_info.destination,
		"discard_source": source,
		"_source_player_id": decision_info.effect.get('_source_player_id', _last_effect_source_player_id)
	}
	var repeat_bonus_times = 0
	var repeat_bonus_effect = null
	if not skip_effect and decision_info.bonus_effect:
		var per_discard_effect = 'per_discard' in decision_info.bonus_effect and decision_info.bonus_effect['per_discard']
		if per_discard_effect:
			repeat_bonus_effect = decision_info.bonus_effect.duplicate()
			repeat_bonus_times = len(card_ids)
		else:
			effect['and'] = decision_info.bonus_effect.duplicate()
			effect['and']['discarded_card_ids'] = card_ids
	if len(card_ids) < decision_info.effect['amount'] and 'smaller_discard_effect' in decision_info.effect:
		effect['and'] = decision_info.effect['smaller_discard_effect'].duplicate()

	set_player_action_processing_state()

	do_effect_if_condition_met(performing_player, decision_info.choice_card_id, effect, null)
	if repeat_bonus_effect:
		for i in range(repeat_bonus_times):
			handle_strike_effect(decision_info.choice_card_id, repeat_bonus_effect, performing_player)
	continue_player_action_resolution(performing_player)
	return true

func do_character_action(performing_player : Player, card_ids, action_idx : int = 0, use_free_force = false, spent_life_for_force : int = 0, infusion_cost : InfusionCost = null):
	printlog("MainAction: CHARACTER_ACTION %s by %s" % [str(action_idx), get_player_name(performing_player.my_id)])
	if game_state != Enums.GameState.GameState_PickAction:
		printlog("ERROR: Tried to character action but not in correct game state.")
		return false

	if performing_player.my_id != active_turn_player:
		printlog("ERROR: Tried to character action but not current player")
		return false
	
	if infusion_cost:
		if not handle_infusion(performing_player, infusion_cost):
			printlog("ERROR: Failed to handle infusion cost.")
			return false

	var action = performing_player.get_character_action(action_idx)
	var force_cost = action['force_cost']
	var gauge_cost = action['gauge_cost']
	if not performing_player.can_pay_cost_with(card_ids, force_cost, gauge_cost, use_free_force, spent_life_for_force):
		printlog("ERROR: Tried to character action but can't pay cost with these cards.")
		return false

	var action_name = "Character Action"
	if 'action_name' in action:
		action_name = action['action_name']
	_append_log_full(Enums.LogType.LogType_Action, performing_player, "Turn Action: %s" % action_name)
	# Spend the cards used to pay the cost.
	if card_ids.size() > 0:
		var card_names = card_db.get_card_name(card_ids[0])
		for i in range(1, card_ids.size()):
			card_names += ", " + card_db.get_card_name(card_ids[0])
		_append_log_full(Enums.LogType.LogType_CardInfo, performing_player, "pays for the action by discarding %s." % _log_card_name(card_names))
		performing_player.discard(card_ids, 0, true)
	if not handle_spend_life_for_force(performing_player, spent_life_for_force):
		return false
	if game_over:
		return true
	performing_player.total_force_spent_this_turn += force_cost

	# Do the character action effects.
	create_event(Enums.EventType.EventType_CharacterAction, performing_player.my_id, 0)
	performing_player.used_character_action = true
	var exceed_detail = "exceed" if performing_player.exceeded else "default"
	performing_player.used_character_action_details.append([exceed_detail, action_idx])
	active_character_action = true
	active_bonus_turn_action = false
	do_effect_if_condition_met(performing_player, -1, action['effect'], null)
	if game_state not in [
			Enums.GameState.GameState_WaitForStrike,
			Enums.GameState.GameState_PlayerDecision,
			Enums.GameState.GameState_Strike_Opponent_Set_First,
			Enums.GameState.GameState_Strike_Opponent_Response
	] and not wait_for_mid_strike_boost():
		check_hand_size_advance_turn(performing_player)
	if game_state != Enums.GameState.GameState_PlayerDecision:
		active_character_action = false
	return true

func do_bonus_turn_action(performing_player : Player, action_index : int, infusion_cost : InfusionCost = null):
	printlog("MainAction: BONUS_ACTION by %s" % [get_player_name(performing_player.my_id)])
	if game_state != Enums.GameState.GameState_PickAction:
		printlog("ERROR: Tried to bonus action but not in correct game state.")
		return false

	if performing_player.my_id != active_turn_player:
		printlog("ERROR: Tried to bonus action but not current player")
		return false
	
	if infusion_cost:
		if not handle_infusion(performing_player, infusion_cost):
			printlog("ERROR: Failed to handle infusion cost.")
			return false
			
	var actions = performing_player.get_bonus_actions()
	if action_index >= len(actions):
		printlog("ERROR: Tried to bonus action with invalid index.")
		return false

	var chosen_action = actions[action_index]

	var bonus_force_cost = int(chosen_action.get("force_cost", 0))
	var bonus_gauge_cost = int(chosen_action.get("gauge_cost", 0))
	if performing_player.get_available_force() < bonus_force_cost:
		printlog("ERROR: Tried to bonus action without enough force.")
		return false
	if performing_player.get_available_gauge() < bonus_gauge_cost:
		printlog("ERROR: Tried to bonus action without enough gauge.")
		return false

	var action_name = "Special Action"
	if 'text' in chosen_action:
		action_name = chosen_action['text']
	_append_log_full(Enums.LogType.LogType_Action, performing_player, "Turn Action: %s" % action_name)

	# Handle the bonus action effects as a character action.
	add_queued_effect(chosen_action)
	active_character_action = true
	active_bonus_turn_action = true
	set_player_action_processing_state()
	continue_player_action_resolution(performing_player)
	return true

func do_choose_from_topdeck(performing_player : Player, chosen_card_id : int, action : String):
	printlog("SubAction: CHOOSE_FROM_TOPDECK by %s" % [get_player_name(performing_player.my_id)])
	if game_state != Enums.GameState.GameState_PlayerDecision or decision_info.type != Enums.DecisionType.DecisionType_ChooseFromTopDeck:
		printlog("ERROR: Tried to choose from topdeck but not in correct game state.")
		return false

	# Support for_other_player: use the actual player who made the choice
	var target_player = performing_player
	if decision_info.player != performing_player.my_id:
		target_player = _get_player(decision_info.player)

	var destination = decision_info.destination
	var look_amount = decision_info.amount

	var passed = false
	if action == StrikeEffects.Pass:
		passed = true
		chosen_card_id = -1

	var leftover_card_ids = []
	for i in range(look_amount):
		var id = target_player.deck[i].id
		if chosen_card_id != id:
			leftover_card_ids.append(id)

	var will_replace_leftovers = false
	if destination == "topdeck":
		will_replace_leftovers = true
	target_player.draw(look_amount, false, false, not will_replace_leftovers)
	var leftover_card_names = card_db.get_card_names(leftover_card_ids)
	match destination:
		"discard":
			target_player.discard(leftover_card_ids)
			_append_log_full(Enums.LogType.LogType_CardInfo, target_player, "discards the unchosen cards: %s." % _log_card_name(leftover_card_names))
		"topdeck":
			for card_id in leftover_card_ids:
				target_player.move_card_from_hand_to_deck(card_id)
			if decision_info.effect and decision_info.effect.get("shuffle_after"):
				target_player.random_shuffle_deck()
			target_player.update_public_hand_if_deck_empty()
		_:
			printlog("ERROR: Choose from topdeck destination not implemented.")
			assert(false, "Choose from topdeck destination not implemented.")
			return false

	# If this effect came from a boost and another action is about to happen, cleanup that boost before continuing.
	set_player_action_processing_state()
	decision_info.action = action

	var did_strike_or_boost = false
	var real_actions = ["boost", StrikeEffects.Strike, StrikeEffects.Pass]
	if action in real_actions and active_boost:
		active_boost.action_after_boost = true
		active_boost.effects_resolved += 1
		continue_resolve_boost()

	# Now the boost is done and we are in the pick action state.
	match action:
		"boost":
			change_game_state(Enums.GameState.GameState_PlayerDecision)
			decision_info.type = Enums.DecisionType.DecisionType_BoostNow
			do_boost(target_player, chosen_card_id)
			did_strike_or_boost = true
		"boost_after_current":
			assert(active_boost, "ERROR: Expected a boost to be active for boost_after_current.")
			active_boost.queued_boosts.append(chosen_card_id)
			# Set aside to avoid it being spent for something else
			target_player.move_card_from_hand_to_stored_cards(chosen_card_id, false)
		StrikeEffects.Strike:
			change_game_state(Enums.GameState.GameState_PickAction)
			do_strike(target_player, chosen_card_id, false, -1)
			did_strike_or_boost = true
		"strike_after_current":
			assert(active_boost, "ERROR: Expected a boost to be active for boost_after_current.")
			change_game_state(Enums.GameState.GameState_WaitForStrike)
			decision_info.clear()
			decision_info.type = Enums.DecisionType.DecisionType_StrikeNow
			decision_info.player = target_player.my_id
			active_boost.strike_after_boost_stored_id = chosen_card_id
		"add_to_hand":
			# We've already drawn the cards we looked at
			_append_log_full(Enums.LogType.LogType_CardInfo, target_player, "adds one of the cards to their hand.")
		"add_to_gauge":
			target_player.move_card_from_hand_to_gauge(chosen_card_id)
			_append_log_full(Enums.LogType.LogType_CardInfo, target_player, "adds one of the cards to gauge: %s." % _log_card_name(card_db.get_card_name(chosen_card_id)))
		"add_to_overdrive":
			target_player.move_cards_to_overdrive([chosen_card_id], "hand")
			_append_log_full(Enums.LogType.LogType_CardInfo, target_player, "adds one of the cards to overdrive: %s." % _log_card_name(card_db.get_card_name(chosen_card_id)))
		"add_to_sealed":
			do_seal_effect(target_player, chosen_card_id, "hand")
			if target_player.sealed_area_is_secret:
				_append_log_full(Enums.LogType.LogType_CardInfo, target_player, "adds one of the cards to sealed facedown.")
			else:
				_append_log_full(Enums.LogType.LogType_CardInfo, target_player, "adds one of the cards to sealed: %s." % _log_card_name(card_db.get_card_name(chosen_card_id)))
		"add_to_topdeck_under":
			assert(leftover_card_ids.size() == 1 or leftover_card_ids.size() == 0)
			# If this was the last card in deck, leftover_card_ids.size is 0, so this card goes on top.
			var destination_index = leftover_card_ids.size()
			target_player.move_card_from_hand_to_deck(chosen_card_id, destination_index)
			_append_log_full(Enums.LogType.LogType_CardInfo, target_player, "adds the remaining cards back to the top of their deck.")
		"add_to_topdeck_under_2":
			# The assumption for this ability is that the player returned 2 cards
			# to the top of their deck and this goes under them.
			assert(leftover_card_ids.size() == 2)
			var destination_index = leftover_card_ids.size()
			target_player.move_card_from_hand_to_deck(chosen_card_id, destination_index)
			_append_log_full(Enums.LogType.LogType_CardInfo, target_player, "adds the remaining cards back to the top of their deck.")
		"discard":
			target_player.discard([chosen_card_id])
			_append_log_full(Enums.LogType.LogType_CardInfo, target_player, "discards one of the cards: %s." % _log_card_name(card_db.get_card_name(chosen_card_id)))
		"topdeck":
			target_player.move_card_from_hand_to_deck(chosen_card_id, 0)
			_append_log_full(Enums.LogType.LogType_CardInfo, target_player, "puts one of the cards on top of their deck.")
		StrikeEffects.Pass:
			if not active_strike:
				check_hand_size_advance_turn(performing_player)
		_:
			assert(false, "Unknown action for choose from topdeck.")

	# If it wasn't a "real" action, clean up the boost now
	
	if not passed and game_state != Enums.GameState.GameState_PlayerDecision:
		if decision_info.bonus_effect:
			handle_strike_effect(decision_info.choice_card_id, decision_info.bonus_effect, performing_player)
			if game_state == Enums.GameState.GameState_PlayerDecision:
				return true
	
	if action not in real_actions and active_boost:
		if game_state != Enums.GameState.GameState_PlayerDecision:
			active_boost.effects_resolved += 1
			continue_resolve_boost()
	else:
		# If this choose started a strike or boost, don't try to continue the player action resolution.
		if not did_strike_or_boost:
			# Came from somewhere else (maybe exceed or character action?)
			continue_player_action_resolution(performing_player)
	return true

func do_quit(player_id : Enums.PlayerId, reason : Enums.GameOverReason):
	printlog("InitialAction: QUIT by %s" % [get_player_name(player_id)])
	var performing_player = _get_player(player_id)
	_append_log_full(Enums.LogType.LogType_Default, performing_player, "left the game.")
	if game_state == Enums.GameState.GameState_GameOver:
		printlog("ERROR: Game already over.")
		return false

	create_event(Enums.EventType.EventType_GameOver, player_id, reason)
	return true

func do_clock_ran_out(player_id : Enums.PlayerId):
	printlog("InitialAction: CLOCK RAN OUT by %s" % [get_player_name(player_id)])
	var performing_player = _get_player(player_id)
	_append_log_full(Enums.LogType.LogType_Default, performing_player, "clock ran out.")
	if game_state == Enums.GameState.GameState_GameOver:
		printlog("ERROR: Game already over.")
		return false

	create_event(Enums.EventType.EventType_GameOver, player_id, Enums.GameOverReason.GameOverReason_ClockRanOut)
	return true

func do_emote(performing_player : Player, is_image_emote : bool, emote : String):
	printlog("Emote by %s: %s" % [get_player_name(performing_player.my_id), emote])
	create_event(Enums.EventType.EventType_Emote, performing_player.my_id, is_image_emote, emote)
	return true

func do_match_result(_player_clock_remaining, _opponent_clock_remaining):
	return true
