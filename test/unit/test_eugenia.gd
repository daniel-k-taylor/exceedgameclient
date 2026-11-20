extends ExceedGutTest

## ==========================================================================
## Eugenia (Alice / Wonderland, Season 2) test suite.
##
## Character summary
## -----------------
## Exceed cost: 6, reduced by 2 per transform (transform_discount). Difficulty ***.
## Buddy/set-aside zone: "Wonderland". On exceed, a Wonderland card is placed in
## the set-aside zone and marked as Eugenia's face attack.
##
## Default ability (non-exceeded passive):
##   Once per turn, when one of Eugenia's effects makes the opponent discard, she
##   may reveal a card in her hand whose PRINTED speed matches a discarded card's
##   printed speed. If she does, she deals 2 non-lethal damage.
##   (local_game.gd _on_player_discard; RevealSingleCard + nonlethal TakeDamage.)
##
## Exceeded ability:
##   When an Eugenia effect makes the opponent discard, she may add one of the
##   discarded cards to Wonderland (set-aside). (The normal reveal passive does
##   NOT fire while exceeded.)
##
## Wonderland face attack:
##   While exceeded, Eugenia may strike with the Wonderland face attack (only once
##   at least one real card has been added to Wonderland). It gains +1 Power and
##   +1 Speed (WonderlandPowerBonus / WonderlandSpeedBonus). The Wonderland card
##   itself also has during_strike +1P/+1S, so the exceeded face attack is P2/S2.
##
## Cards (data/decks/eugenia.json / card_definitions.json):
##   Shimmer of Madness R1-2 P2 S6. hit: reveal opp hand, choose 1 opp card to discard.
##   Absinthin Arrow    R3-6 P2 S5. hit: opp draws 1, then discards 2 random.
##   Plot Hook          R1-5 P3 S4 G3. hit: gain advantage, pull 5.
##   Werelight          R2-4 P4 S3 G5. hit: opp chooses (discard 2 random / reveal+Eugenia discards 1).
##   Color Spray        R1-3 P6 S2. during: stun immunity if hand<=2. hit: opp draw-or-discard to 2 (random).
##   Queen of Hearts    R1-1 P1 S7 (ultra, gauge 3). hit: opp discards hand, opp draws 1, +Power.
##   Cat's Cradle       R1-3 P9 S1 (ultra, gauge 3). during: stun immunity, -1 Power per card in opp hand.
##                                    hit: opp draws 1, discards 2 random.
##
## Transforms (boost side):
##   Hanging by a Thread (Shimmer, transform)  set_strike: add hit effect
##                                             "if opponent has <=2 cards: +2 Power".
##   We're All Mad Here (Absinthin, immediate) now: both players draw X then discard 1 random.
##   Time for Tea (Plot Hook, transform)       action: pay 1 Force -> opponent discards 1 random.
##   Off With Her Head (Werelight, immediate)  immediate: if range 1, opp chooses discard2 / push3.
##   Unhinged (Color Spray, transform)         set_strike: if EX or wild swing, add hit opp discard 1.
##   Wanderlust (Queen, immediate)             now: search deck for a transform / add to hand.
##   Edge of Sanity (Cat's Cradle, continuous) now: opp discards 1 random + reduce opp prepare draw.
##
## NOTE: The opponent is Ryu (a non-Eugenia character) so the opponent never
## triggers Eugenia's passives. When an Eugenia attack makes Ryu discard, her
## normal passive fires exactly once (Pass = choice index 0).
## ==========================================================================

func who_am_i():
	return "eugenia"

func before_each():
	default_game_setup("ryu")
	gut.p("ran setup", 2)

# ===== BASIC / SETUP =====

func test_starting_life():
	assert_eq(player1.life, 30)
	assert_eq(player2.life, 30)

func test_exceed_cost_default():
	assert_eq(player1.get_exceed_cost(), 6)

func test_exceed_cost_with_one_transform():
	add_transform(player1, "eugenia_plot_hook")
	assert_eq(player1.get_exceed_cost(), 4)  # 6 - 2*1

func test_exceed_cost_with_two_transforms():
	add_transform(player1, "eugenia_plot_hook")
	add_transform(player1, "eugenia_shimmer_of_madness")
	assert_eq(player1.get_exceed_cost(), 2)  # 6 - 2*2

# ===== PLOT HOOK: hit gain advantage + pull 5 (no discard -> no passive) =====

func test_plot_hook_pull_and_advantage():
	position_players(player1, 3, player2, 8)
	# Plot Hook R1-5 P3 S4 G3 vs Dive(S4). Tie -> initiator first. dist5 within R1-5 -> hit.
	# P3 vs Dive G0 -> stun, Dive skipped. p2: 30-3=27.
	# hit: gain advantage; pull 5 overshoots through Eugenia's space (8 -> skips 3 -> 2).
	# Plot Hook has a transform boost (Time for Tea) and it hit -> transform offer: pass (idx1).
	execute_strike(player1, player2, "eugenia_plot_hook", "standard_normal_dive",
		false, false,
		[1],  # transform offer: pass
		[])
	validate_positions(player1, 3, player2, 2)
	validate_life(player1, 30, player2, 27)
	var events = game_logic.get_latest_events()
	validate_has_event(events, Enums.EventType.EventType_Strike_GainAdvantage, player1)

# ===== ABSINTHIN ARROW: hit opp draws 1 then discards 2 (triggers passive) =====

func test_absinthin_arrow_damage_and_discard():
	position_players(player1, 1, player2, 5)
	# Absinthin R3-6 P2 S5 at dist4 vs Grasp(R1). Grasp misses at dist4 (no counter).
	# Absinthin hits: p2 30-2=28. hit: opp draws 1, discards 2 random -> normal passive fires.
	# Absinthin boost is immediate (no transform offer). Passive: Pass (idx0).
	execute_strike(player1, player2, "eugenia_absinthin_arrow", "standard_normal_grasp",
		false, false,
		["pass"],  # normal passive: pass (don't reveal)
		[])
	validate_life(player1, 30, player2, 28)
	var events = game_logic.get_latest_events()
	validate_has_event(events, Enums.EventType.EventType_AddToDiscard, player2)

# ===== SHIMMER OF MADNESS: choose an opponent card to discard =====

func test_shimmer_choose_discard():
	position_players(player1, 4, player2, 5)
	# Give the opponent a known card so we can direct the discard deterministically.
	var target = give_player_specific_card(player2, "standard_normal_spike")
	# Shimmer R1-2 P2 S6 vs Dive(S4). Shimmer faster. dist1 hit. P2 vs G0 -> stun. p2: 30-2=28.
	# hit: reveal opp hand + choose 1 opp card to discard (ChooseToDiscard -> [target]).
	# The discard triggers the normal passive: Pass (idx0).
	# Shimmer boost is a transform (Hanging by a Thread) and it hit -> transform offer: pass (idx1).
	execute_strike(player1, player2, "eugenia_shimmer_of_madness", "standard_normal_dive",
		false, false,
		[[target], "pass", 1],  # choose opp card to discard; passive pass; transform pass
		[])
	validate_life(player1, 30, player2, 28)
	# The chosen card is now in the opponent's discard.
	var found = false
	for c in player2.discards:
		if c.id == target:
			found = true
	assert_true(found, "Target card should be in opponent discard")

# ===== WERELIGHT: opponent chooses discard mode =====

func test_werelight_opponent_discards():
	position_players(player1, 2, player2, 5)
	# Werelight R2-4 P4 S3 G5 at dist3 vs Grasp(R1). Grasp misses at dist3 (no counter).
	# Werelight hits: p2 30-4=26. hit: OPPONENT chooses discard 2 random (idx0) vs reveal.
	# Opponent picks discard 2 (def choice idx0) -> normal passive fires for Eugenia: pass (idx0).
	# Werelight boost is immediate (no transform offer).
	execute_strike(player1, player2, "eugenia_werelight", "standard_normal_grasp",
		false, false,
		["pass"],   # Eugenia normal passive: pass
		[0])   # opponent chooses discard 2 random
	validate_life(player1, 30, player2, 26)

func test_werelight_reveal_passive_with_simultaneous_hit_effects():
	# Opponent's during_strike effects run last before Eugenia orders her two hit
	# effects, so the discard source must not be taken from stale global state.
	add_transform(player1, "eugenia_shimmer_of_madness")  # adds a second hit effect
	position_players(player1, 2, player2, 5)
	player2.hand.clear()
	var def_card = give_player_specific_card(player2, "standard_normal_block")
	var target = give_player_specific_card(player2, "standard_normal_spike")  # printed S3
	player1.hand.clear()
	var strike_card = give_player_specific_card(player1, "eugenia_werelight")
	give_player_specific_card(player1, "eugenia_werelight")  # printed S3 -> matches Spike
	execute_strike(player1, player2, strike_card, def_card,
		false, false,
		[0, [target], 0],  # order Werelight's choice first; discard Spike; passive: reveal
		[1, []])   # opponent chooses reveal + Eugenia discards; no force for armor
	# Werelight P4 + Hanging by a Thread +2 (opp hand now 0) - Block armor 2 = 4, +2 passive.
	validate_life(player1, 30, player2, 24)

# ===== COLOR SPRAY: hit opp draw-or-discard to 2 (random) =====

func test_color_spray_damage():
	position_players(player1, 3, player2, 5)
	# Color Spray R1-3 P6 S2 at dist2 vs Grasp(R1). Grasp misses at dist2 (no counter).
	# Color Spray hits: p2 30-6=24. hit: opp discards down to 2 random -> passive: pass (idx0).
	# Color Spray boost is a transform (Unhinged) and it hit -> transform offer: pass (idx1).
	execute_strike(player1, player2, "eugenia_color_spray", "standard_normal_grasp",
		false, false,
		["pass", 1],  # passive pass; transform pass
		[])
	validate_life(player1, 30, player2, 24)

func test_color_spray_stun_immunity_vs_assault():
	position_players(player1, 2, player2, 3)
	# Opponent hand: exactly 1 card (<= 2) so Color Spray's during_strike stun
	# immunity (opponent_max_cards_in_hand) is active.
	player2.hand.clear()
	give_player_specific_card(player2, "standard_normal_sweep")
	# Assault R1 P4 S5: before close 2, hit gain advantage. Color Spray R1-3 P6 S2.
	# Dist=1. Assault S5 > S2 resolves first: P4 vs G0 would stun Color Spray, but
	# stun immunity (opp hand 1 <= 2) prevents it. Color Spray then resolves:
	# R1-3 at dist1 -> hits for P6. Color Spray hit: opp draws to 2 (no discard,
	# so no passive choice).
	execute_strike(player1, player2, "eugenia_color_spray", "standard_normal_assault",
		false, false,
		[1],  # transform offer: pass
		[])
	validate_life(player1, 26, player2, 24)

# ===== QUEEN OF HEARTS (ultra): opp discards hand =====

func test_queen_of_hearts_discard_hand():
	position_players(player1, 4, player2, 5)
	var gauge_ids = give_gauge(player1, 3)
	# Queen R1-1 P1 S7 (gauge 3) vs Dive(S4). Queen faster. dist1 hit. P1 vs G0 -> stun. p2: 30-7=23. (+6P from discarded 6 cards)
	# hit: opp discards hand -> passive fires: pass (idx0). Queen boost is immediate (no transform offer).
	execute_strike(player1, player2, "eugenia_queen_of_hearts", "standard_normal_dive",
		false, false,
		[gauge_ids, "pass"],  # pay gauge; passive pass
		[])
	validate_life(player1, 30, player2, 23)  # 30 - (1 base + 6 from discarded hand)
	# The hit discards the opponent's hand (they then draw 1 fresh card).
	var events = game_logic.get_latest_events()
	validate_has_event(events, Enums.EventType.EventType_AddToDiscard, player2)
	assert_eq(player2.hand.size(), 1)  # discarded hand, then drew 1

# ===== CAT'S CRADLE (ultra): power reduced per card in opponent hand =====

func test_cats_cradle_power_scales_with_opponent_hand():
	position_players(player1, 3, player2, 5)
	# Control the opponent's hand: exactly the Grasp defender, so after they set it,
	# their hand is empty and Cat's Cradle power is not reduced.
	player2.hand.clear()
	var def_id = give_player_specific_card(player2, "standard_normal_grasp")
	# Cat's Cradle R1-3 P9 S1 (gauge 3) at dist2 vs Grasp(R1) -> Grasp misses (no counter).
	# during: -1 Power per card in opp hand. Opp hand is 0 at damage time -> Power 9.
	# hit: opp draws 1, discards 2 random -> passive: pass (idx0).
	var gauge_ids = give_gauge(player1, 3)
	execute_strike(player1, player2, "eugenia_cats_cradle", def_id,
		false, false,
		[gauge_ids, "pass"],  # pay gauge; passive pass
		[])
	validate_life(player1, 30, player2, 21)  # 30 - 9

# ===== NORMAL PASSIVE: reveal matching printed speed -> 2 non-lethal damage =====

func test_normal_passive_reveal_deals_nonlethal_damage():
	position_players(player1, 4, player2, 5)
	# Control both hands so the passive is deterministic.
	# Opponent: a Dive defender + a Spike (printed speed 3) that Eugenia will discard.
	player2.hand.clear()
	give_player_specific_card(player2, "standard_normal_dive")  # defender
	var target = give_player_specific_card(player2, "standard_normal_spike")  # printed S3, in hand
	# Eugenia hand: the Shimmer strike card + exactly one card of printed speed 3 (Werelight S3).
	player1.hand.clear()
	var strike_card = give_player_specific_card(player1, "eugenia_shimmer_of_madness")
	give_player_specific_card(player1, "eugenia_werelight")  # printed S3 -> matches Spike
	# Shimmer R1-2 P2 S6 vs Dive(S4). Shimmer faster, dist1 hit. P2 vs G0 -> stun. p2: 30-2=28.
	# hit: choose to discard the Spike (S3). Passive: reveal Werelight (S3) -> 2 non-lethal: p2 28-2=26.
	execute_strike(player1, player2, strike_card, "standard_normal_dive",
		false, false,
		[[target], 0, 1],  # choose Spike to discard; passive: reveal match; transform: pass
		[])
	validate_life(player1, 30, player2, 26)

func test_normal_passive_pass_declines():
	position_players(player1, 4, player2, 5)
	# Same setup but Eugenia declines (Pass) -> no bonus damage. p2: 30-2=28.
	player2.hand.clear()
	give_player_specific_card(player2, "standard_normal_dive")  # defender
	var target = give_player_specific_card(player2, "standard_normal_spike")
	player1.hand.clear()
	var strike_card = give_player_specific_card(player1, "eugenia_shimmer_of_madness")
	give_player_specific_card(player1, "eugenia_werelight")
	execute_strike(player1, player2, strike_card, "standard_normal_dive",
		false, false,
		[[target], "pass", 1],  # choose Spike; passive: pass; transform: pass
		[])
	validate_life(player1, 30, player2, 28)

# ===== EXCEED =====

func test_exceed_places_wonderland_and_ends_turn():
	var gauge_ids = give_gauge(player1, 6)
	assert_true(game_logic.do_exceed(player1, gauge_ids))
	assert_true(player1.exceeded)
	# On exceed, a Wonderland card is added to the set-aside zone (as the face attack).
	assert_eq(player1.set_aside_cards.size(), 1)
	# Exceeding ends Eugenia's turn.
	assert_eq(game_logic.active_turn_player, player2.my_id)

func test_wonderland_card_uses_seeded_id_and_deck_image():
	var rng_state_before = game_logic.random_number_generator.state
	player1.exceed()
	assert_eq(player1.set_aside_cards.size(), 1)
	var wonderland_card = player1.set_aside_cards[0]
	# The generated id must come from the seeded RNG so online clients agree.
	assert_ne(game_logic.random_number_generator.state, rng_state_before)
	assert_eq(wonderland_card.owner_id, player1.my_id)
	assert_eq(wonderland_card.image_atlas.get("url"), player1.deck_def["image_resources"]["wonderland_exceeded"]["url"])

# ===== EXCEEDED PASSIVE: add a discarded card to Wonderland =====

func test_exceeded_passive_adds_card_to_wonderland():
	var gauge_ids = give_gauge(player1, 6)
	assert_true(game_logic.do_exceed(player1, gauge_ids))
	advance_turn(player2)  # back to Eugenia's turn
	position_players(player1, 4, player2, 5)
	var target = give_player_specific_card(player2, "standard_normal_spike")
	# Wonderland currently holds only the placeholder card.
	assert_eq(player1.set_aside_cards[0].definition.get("id"), "wonderland")
	# Shimmer R1-2 P2 S6 vs Dive stun. hit: choose the opponent's Spike to discard.
	# While exceeded, the exceeded passive then offers to add that discarded card
	# to Wonderland (idx1). wonderland_add_card REPLACES the placeholder (size stays 1).
	execute_strike(player1, player2, "eugenia_shimmer_of_madness", "standard_normal_dive",
		false, false,
		[[target], 0, 1],  # choose Spike; exceeded passive: add to Wonderland; transform pass
		[])
	validate_life(player1, 30, player2, 28)
	assert_eq(player1.set_aside_cards.size(), 1)
	assert_eq(player1.set_aside_cards[0].id, target)

func test_wonderland_replace_returns_old_card_to_opponent_discard():
	# When a new card is added to Wonderland, the old card (if any) goes back
	# to the opponent's discard pile. The wonderland_add_card handler does
	# set_aside_cards.clear() + opposing_player.discards.append(old).
	# Step 1: Exceed and add first card (Cross) to Wonderland.
	var gauge_ids = give_gauge(player1, 6)
	assert_true(game_logic.do_exceed(player1, gauge_ids))
	advance_turn(player2)
	position_players(player1, 4, player2, 5)
	var first = give_player_specific_card(player2, "standard_normal_cross")
	execute_strike(player1, player2, "eugenia_shimmer_of_madness", "standard_normal_dive",
		false, false,
		[[first], 0, 1],  # choose Cross; exceeded passive: add to Wonderland; transform pass
		[])
	assert_eq(player1.set_aside_cards[0].id, first)
	# Step 2: Next turn, add a second card (Spike). The first (Cross) should
	# go to opponent's discard.
	advance_turn(player2)
	position_players(player1, 4, player2, 6)
	var second = give_player_specific_card(player2, "standard_normal_spike")
	execute_strike(player1, player2, "eugenia_shimmer_of_madness", "standard_normal_grasp",
		false, false,
		[[second], 0, 1],  # choose Spike; exceeded passive: add to Wonderland; transform pass
		[])
	assert_eq(player1.set_aside_cards.size(), 1, "Wonderland should still hold exactly 1 card")
	assert_eq(player1.set_aside_cards[0].id, second, "Wonderland should now hold the new card")
	# The old card (Cross) should be in the opponent's discard pile.
	var found_old = false
	for c in player2.discards:
		if c.id == first:
			found_old = true
			break
	assert_true(found_old, "Old Wonderland card should be in opponent's discard")

# ===== WONDERLAND FACE ATTACK: +1 Power / +1 Speed while exceeded =====

func test_wonderland_placeholder_cannot_strike():
	var gauge_ids = give_gauge(player1, 6)
	assert_true(game_logic.do_exceed(player1, gauge_ids))
	advance_turn(player2)
	var placeholder_id = player1.set_aside_cards[0].id
	assert_false(game_logic.do_strike(player1, placeholder_id, false, -1))
	assert_true(player1.is_card_in_set_aside(placeholder_id))

func test_wonderland_face_attack_bonus():
	var gauge_ids = give_gauge(player1, 6)
	assert_true(game_logic.do_exceed(player1, gauge_ids))
	advance_turn(player2)  # back to Eugenia's turn
	# Add a real card to Wonderland so the face attack becomes available (size > 1).
	var extra = player1.hand[0]
	player1.hand.remove_at(0)
	player1.set_aside_cards.append(extra)
	position_players(player1, 4, player2, 6)
	# Wonderland face attack R1-3 at dist2 vs Grasp(R1) which misses (Grasp does not move).
	# Wonderland P0 base + during_strike +1P + exceeded face bonus +1P = P2. p2 30-2=28.
	execute_strike(player1, player2, "", "standard_normal_grasp",
		false, false,
		[], [],
		false,
		"", "",
		true)  # init_use_face_attack
	validate_life(player1, 30, player2, 28)

# ===== TRANSFORMS =====

func test_hanging_by_a_thread_bonus_power():
	# Hanging by a Thread (Shimmer transform) set_strike: if opponent has <=2 cards, +2 Power.
	add_transform(player1, "eugenia_shimmer_of_madness")
	position_players(player1, 4, player2, 6)
	# Empty the opponent's hand so the <=2 condition is satisfied at hit.
	player2.hand.clear()
	# Strike with Plot Hook (P3) at dist2 vs Grasp(R1) which misses. The standing
	# transform adds +2 Power -> P5. p2 30-5=25. (Plot Hook hit also pulls; position ignored.)
	execute_strike(player1, player2, "eugenia_plot_hook", "standard_normal_grasp",
		false, false,
		[0, 1],  # order the simultaneous hit effects; then decline transform-attack
		[])
	validate_life(player1, 30, player2, 25)

func test_time_for_tea_action_discards():
	# Time for Tea (Plot Hook transform) is a bonus action: pay 1 Force -> opponent
	# discards 1 random. That discard also triggers Eugenia's normal passive (pass).
	add_transform(player1, "eugenia_plot_hook")
	var force_ids = give_gauge(player1, 1)  # 1 Force available to pay
	var before = player2.hand.size()
	var actions = player1.get_bonus_actions()
	assert_gt(actions.size(), 0, "Time for Tea should be an available bonus action")
	assert_true(game_logic.do_bonus_turn_action(player1, 0))
	process_remaining_decisions(player1, player2, [[force_ids[0]], 0], [])
	# Opponent discarded a card as a result of the action.
	assert_lt(player2.hand.size(), before)

func test_off_with_her_head_boost_discards():
	# Off With Her Head (Werelight immediate boost): at range 1, opponent chooses
	# discard 2 random or push Eugenia 3.
	position_players(player1, 4, player2, 5)
	var boost_id = give_player_specific_card(player1, "eugenia_werelight")
	var before = player2.hand.size()
	assert_true(game_logic.do_boost(player1, boost_id))
	# Opponent chooses discard 2 (idx0); that discard triggers Eugenia's passive (pass idx0).
	process_remaining_decisions(player1, player2, [0], [0])
	assert_eq(player2.hand.size(), before - 2)

func test_edge_of_sanity_boost_discards():
	# Edge of Sanity (Cat's Cradle continuous boost): now -> opponent discards 1 random
	# (+ reduce opponent's prepare draw, a lasting passive).
	var boost_id = give_player_specific_card(player1, "eugenia_cats_cradle")
	var before = player2.hand.size()
	assert_true(game_logic.do_boost(player1, boost_id))
	# The discard triggers Eugenia's normal passive (pass idx0).
	process_remaining_decisions(player1, player2, [0], [])
	assert_eq(player2.hand.size(), before - 1)

func test_edge_of_sanity_reduces_opponent_prepare_draw():
	# Edge of Sanity's second effect: opponent draws 0 on their prepare instead of 1.
	# The flag reduce_opponent_prepare_draw is set on the boost owner (player1).
	# When player2 prepares, do_prepare checks player1's flag → draw 0.
	position_players(player1, 4, player2, 5)
	var boost_id = give_player_specific_card(player1, "eugenia_cats_cradle")
	assert_true(game_logic.do_boost(player1, boost_id))
	process_remaining_decisions(player1, player2, [0], [])
	# Flag should be set on the boost owner (player1).
	assert_true(player1.reduce_opponent_prepare_draw,
		"Edge of Sanity should set reduce_opponent_prepare_draw on the boost owner")
	# End player1's turn so player2 gets to prepare.
	if game_logic.do_prepare(player1):
		var p2_before = player2.hand.size()
		advance_turn(player2)
		# Player2 drew 0 instead of 1 at prepare.
		assert_eq(player2.hand.size(), p2_before,
			"Opponent's prepare draw should be 0 when Edge of Sanity is active")

func test_unhinged_adds_discard_on_ex_strike():
	# Unhinged (Color Spray transform) set_strike: on an EX strike, add hit -> opponent
	# discards 1 random. Grasp R1 EX at dist1 hits Dive (stun); the added effect discards.
	add_transform(player1, "eugenia_color_spray")
	position_players(player1, 4, player2, 5)
	player2.hand.clear()
	give_player_specific_card(player2, "standard_normal_spike")  # a card to be discarded
	var before = player2.hand.size()
	# EX strike with Grasp (no innate discard); Unhinged adds the opponent discard on hit.
	execute_strike(player1, player2, "standard_normal_grasp", "standard_normal_dive",
		true, false,
		[0, 0, "pass"],  # order simultaneous hit effects; Grasp push/pull choice; passive pass
		[])
	# Opponent lost a card to the Unhinged-added discard.
	assert_lt(player2.hand.size(), before)

# ===== ADDITIONAL TESTS =====

func test_were_all_mad_here_boost():
	# We're All Mad Here (Absinthin Arrow immediate boost, 0 Force): both players
	# choose draw 0-4, then discard 1 random.
	# Eugenia picks Draw 0 (idx0); opponent picks Draw 1 (idx1). His discard
	# triggers Eugenia's passive: pass.
	# p1: 2 - 1(boost) + 1(draw, auto) - 1(discard) = 1
	# p2: 2 + 1(draw) - 1(discard) = 2
	position_players(player1, 4, player2, 5)
	player1.hand.clear()
	player2.hand.clear()
	player1.draw(1)
	player2.draw(2)
	var boost_id = give_player_specific_card(player1, "eugenia_absinthin_arrow")
	var p1_before = player1.hand.size()  # 2
	var p2_before = player2.hand.size()  # 2
	assert_true(game_logic.do_boost(player1, boost_id))
	# Opponent's EffectChoice (draw amount) then Eugenia's passive pass.
	process_remaining_decisions(player1, player2, [0, "pass"], [1])
	# p1: boost consumed, auto-draw+discard
	assert_eq(player1.hand.size(), p1_before - 1)
	# p2: draw 1 discard 1 = net 0
	assert_eq(player2.hand.size(), p2_before)

func test_wanderlust_boost_search_deck():
	# Wanderlust (Queen of Hearts immediate boost, 1 Force): two effects:
	#   1. boost_additional: transform a card from deck (BoostNow → do_boost)
	#   2. choose_cards_from_top_deck(30): opponent picks 1 card to hand
	position_players(player1, 4, player2, 5)
	# Find a transform card in Eugenia's deck (e.g. shimmer, arrow, hook, etc).
	var deck_transform_id = -1
	for card in player1.deck:
		if card.definition.get("boost", {}).get("boost_type") == "transform":
			deck_transform_id = card.id
			break
	assert_ne(deck_transform_id, -1, "Should have a transform card in deck")
	var gauge_ids = give_gauge(player1, 1)
	var p2_hand_before = player2.hand.size()
	var boost_id = give_player_specific_card(player1, "eugenia_queen_of_hearts")
	# Step 1: Play Wanderlust (pay 1 Force).
	assert_true(game_logic.do_boost(player1, boost_id, gauge_ids))
	# Step 2: boost_additional(transform, deck) → BoostNow.
	# Use do_boost to play the transform card from deck.
	if game_logic.decision_info.type == Enums.DecisionType.DecisionType_BoostNow:
		assert_true(game_logic.do_boost(player1, deck_transform_id))
	# Step 3: choose_cards_from_top_deck (_target_other).
	# Opponent picks from their own deck, adds to their hand.
	process_remaining_decisions(player1, player2,
		[],
		[player2.deck[0].id, "add_to_hand"])
	# Verify results
	assert_true(player1.is_card_in_transforms(deck_transform_id),
		"Selected card should be in transform zone")
	assert_eq(player2.hand.size(), p2_hand_before + 1,
		"Opponent should have 1 more card (from top-deck search)")


func test_faq_u2_wonderland_face_attack_cannot_be_used_for_ex_attack():
	var gauge_ids = give_gauge(player1, 6)
	assert_true(game_logic.do_exceed(player1, gauge_ids))
	advance_turn(player2)

	var real_card = player1.hand[0]
	player1.hand.remove_at(0)
	player1.set_aside_cards.append(real_card)
	var ex_copy_id = give_player_specific_card(player1, "wonderland")

	assert_false(game_logic.do_strike(player1, -1, false, ex_copy_id, false, true),
		"Wonderland face attack cannot be paired with a hand copy for EX")
	assert_true(player1.is_card_in_hand(ex_copy_id))
	assert_eq(game_logic.game_state, Enums.GameState.GameState_PickAction)
