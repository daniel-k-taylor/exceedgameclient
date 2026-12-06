extends GutTest

# Guards how a restore snapshot is turned into reconnect UI state. Getting this
# wrong strands the player in an inescapable "waiting for opponent" overlay for
# an opponent who already quit, which is what happened when a match ended by a
# player leaving and both clients were then relaunched.

func before_each():
	NetworkManager.end_waiting_for_opponent_reconnect()

func after_each():
	NetworkManager.end_waiting_for_opponent_reconnect()

func _is_waiting() -> bool:
	return NetworkManager.get_reconnect_state()["is_waiting_for_opponent_reconnect"]

func _live_match_snapshot() -> Dictionary:
	return {
		"in_game": true,
		"game_over": false,
		"room_id": "room",
		"opponent_name": "Bob",
		"opponent_connected": false,
		"opponent_reconnect_deadline": (Time.get_unix_time_from_system() + 60.0) * 1000.0,
	}

func test_a_disconnected_opponent_in_a_live_match_is_waited_for():
	NetworkManager._apply_restore_waiting_state(_live_match_snapshot())
	assert_true(_is_waiting(), "this is the case the overlay exists for")
	var remaining = NetworkManager.get_reconnect_state()["waiting_for_opponent_reconnect_remaining_seconds"]
	assert_between(remaining, 58, 61)

func test_a_connected_opponent_is_not_waited_for():
	var snapshot = _live_match_snapshot()
	snapshot["opponent_connected"] = true
	NetworkManager._apply_restore_waiting_state(snapshot)
	assert_false(_is_waiting())

func test_an_opponent_who_already_quit_is_not_waited_for():
	# The server reports a null opponent once they leave for good. Treating
	# that as "disconnected" produced the bogus overlay.
	var snapshot = _live_match_snapshot()
	snapshot["opponent_name"] = null
	snapshot["opponent_connected"] = null
	snapshot["opponent_reconnect_deadline"] = null
	NetworkManager._apply_restore_waiting_state(snapshot)
	assert_false(_is_waiting(), "there is nobody left to wait for")

func test_a_finished_match_is_not_waited_for():
	var snapshot = _live_match_snapshot()
	snapshot["game_over"] = true
	NetworkManager._apply_restore_waiting_state(snapshot)
	assert_false(_is_waiting(), "a finished match has no seat to hold")

func test_a_restore_that_is_not_in_a_match_is_not_waited_for():
	var snapshot = _live_match_snapshot()
	snapshot["in_game"] = false
	snapshot["room_id"] = null
	NetworkManager._apply_restore_waiting_state(snapshot)
	assert_false(_is_waiting())

func test_a_lobby_restore_clears_any_waiting_state():
	NetworkManager._apply_restore_waiting_state(_live_match_snapshot())
	assert_true(_is_waiting())
	NetworkManager._apply_restore_waiting_state({
		"in_game": false,
		"room_id": null,
		"opponent_name": null,
		"opponent_connected": null,
	})
	assert_false(_is_waiting())

func test_a_replaced_session_stops_trying_to_reclaim_itself():
	# Two windows sharing one stored identity used to take turns restoring the
	# session, disconnecting each other in an endless loop.
	NetworkManager._apply_restore_waiting_state(_live_match_snapshot())
	assert_true(_is_waiting())

	var replaced_reason = []
	var handler = func(reason): replaced_reason.append(reason)
	NetworkManager.session_replaced.connect(handler)
	NetworkManager._handle_session_replaced({ "reason": "opened_elsewhere" })
	NetworkManager.session_replaced.disconnect(handler)

	assert_eq(replaced_reason, ["opened_elsewhere"], "the UI must be told why")
	assert_false(_is_waiting(), "there is no match to wait on any more")
	assert_false(NetworkManager._has_previous_restore_identity(),
		"the stolen identity must not be reclaimed, or the two clients ping pong")
	assert_false(NetworkManager.get_reconnect_state()["is_auto_reconnecting"],
		"a replaced session is not a network blip to retry")

func test_leaving_while_waiting_targets_the_lobby_on_any_later_reconnect():
	NetworkManager._apply_restore_waiting_state(_live_match_snapshot())
	assert_true(_is_waiting())

	NetworkManager.quit_waiting_for_opponent()

	assert_false(_is_waiting())
	assert_eq(NetworkManager.get_reconnect_state()["pre_disconnect_state"],
		NetworkManager.RestoreContextType.RestoreContextType_Lobby,
		"leaving must not restore the player back into the match they left")

# --- Rejoining a match from a restore snapshot ---
# The user's report: closing every client mid match and relaunching dropped
# them straight back into a ghost match against an absent opponent.

func _game_start_log() -> Array:
	return [{"type": "game_start", "player1_id": "p1", "player2_id": "p2"}]

func test_a_live_match_is_rejoined():
	var data = {"in_game": true, "game_over": false, "messages": _game_start_log()}
	assert_true(MainMenu.should_rejoin_restored_match(data))

func test_a_finished_match_is_not_rejoined():
	# The seat can still be held after the room ended, so in_game stays true.
	var data = {"in_game": true, "game_over": true, "messages": _game_start_log()}
	assert_false(MainMenu.should_rejoin_restored_match(data),
		"rejoining a dead match traps the player in a game they cannot leave")

func test_a_lobby_restore_is_not_rejoined():
	var data = {"in_game": false, "game_over": false, "messages": []}
	assert_false(MainMenu.should_rejoin_restored_match(data))

func test_a_match_without_a_replay_log_is_not_rejoined():
	var data = {"in_game": true, "game_over": false, "messages": []}
	assert_false(MainMenu.should_rejoin_restored_match(data))

func test_a_log_that_does_not_start_with_game_start_is_not_rejoined():
	var data = {"in_game": true, "game_over": false, "messages": [{"type": "game_message"}]}
	assert_false(MainMenu.should_rejoin_restored_match(data))

# --- Restoring into a matchmaking queue or waiting room ---

func test_restored_queue_or_waiting_room_keeps_waiting_ui_state():
	assert_true(MainMenu.should_show_waiting_for_restored_session({
		"in_game": false,
		"observing": false,
		"queue_id": "all",
		"room_id": "Match_1",
	}))
	assert_true(MainMenu.should_show_waiting_for_restored_session({
		"in_game": false,
		"observing": false,
		"queue_id": null,
		"room_id": "my_room",
	}))
	assert_false(MainMenu.should_show_waiting_for_restored_session({
		"in_game": false,
		"observing": false,
		"queue_id": null,
		"room_id": null,
	}))
	assert_false(MainMenu.should_show_waiting_for_restored_session({
		"in_game": true,
		"observing": false,
		"queue_id": "all",
		"room_id": "Match_1",
	}))
	assert_false(MainMenu.should_show_waiting_for_restored_session({
		"in_game": false,
		"observing": true,
		"queue_id": null,
		"room_id": "Match_1",
	}))

func test_main_menu_keeps_recreated_queues_disabled_after_queue_restore():
	var menu : MainMenu = load("res://scenes/menu/main_menu.tscn").instantiate()
	add_child_autofree(menu)
	await wait_process_frames(2)

	var queues = [{
		"id": "all",
		"name": "All Seasons",
		"match_available": true,
	}]

	# Disconnect clears the queue items and resets buttons.
	menu._on_disconnected()
	assert_eq(menu.match_queues.get_child_count(), 0)
	assert_false(menu.cancel_button.visible)

	# Restoring into the queue before players_update recreates the queue items
	# must keep the recreated items disabled so the player cannot re-queue.
	menu._on_session_restore_succeeded({
		"in_game": false,
		"observing": false,
		"queue_id": "all",
		"room_id": "Match_1",
		"messages": [],
	})
	menu._on_players_update([], [], queues, true)

	assert_true(menu.cancel_button.visible, "cancel must be shown while restored in queue")
	assert_true(menu.is_joining_match)
	assert_eq(menu.match_queues.get_child_count(), 1)
	var queue_item : MatchQueueItem = menu.match_queues.get_child(0)
	assert_true(queue_item.play_button.disabled, "recreated play button must stay disabled while in queue")
	assert_true(queue_item.join_button.disabled, "recreated join button must stay disabled while in queue")

	# Restoring to a plain lobby re-enables queues and hides cancel.
	menu._on_session_restore_succeeded({
		"in_game": false,
		"observing": false,
		"queue_id": null,
		"room_id": null,
		"messages": [],
	})
	assert_false(menu.cancel_button.visible)
	assert_false(menu.is_joining_match)
	assert_false(queue_item.play_button.disabled)
	assert_false(queue_item.join_button.disabled)

func _make_network_manager():
	var script = load("res://globals/network_manager.gd")
	var nm = script.new()
	nm._session_slot = -1
	add_child_autofree(nm)
	return nm

func test_second_disconnect_resets_restore_request_sent():
	var nm = _make_network_manager()
	nm._has_ever_connected = true
	nm._current_server_player_id = "p1"
	nm._current_server_session_id = "s1"
	nm._current_server_session_token = "tok1"
	nm._begin_unexpected_disconnect("first_drop")
	assert_true(nm.is_reconnect_active())

	nm._restore_request_sent = true
	nm._restore_request_sent_time = 123.0
	nm._handle_socket_closed(1006, "second_drop", false)
	assert_false(nm._restore_request_sent,
		"A second drop during reconnect must reset _restore_request_sent so the next attempt can restore.")
	assert_eq(nm._restore_request_sent_time, -1.0)
	assert_true(nm.is_reconnect_active())

func test_provisional_server_hello_does_not_overwrite_restore_identity_or_name():
	var nm = _make_network_manager()
	nm._has_ever_connected = true
	nm._last_connected_server_name = "Alice"
	nm._previous_server_player_id = "old_pid"
	nm._previous_server_session_id = "old_sid"
	nm._previous_server_session_token = "old_tok"
	nm.set_restore_context(nm.RestoreContextType.RestoreContextType_Game, {
		"player_name": "Alice",
		"room_id": "room1",
	})
	nm.reconnect_state["is_auto_reconnecting"] = true

	nm._handle_server_hello({
		"player_id": "temp_pid",
		"session_id": "temp_sid",
		"session_token": "temp_tok",
		"player_name": "Anon_999",
	})
	assert_eq(nm._last_connected_server_name, "Alice",
		"Provisional server_hello must not overwrite the player's confirmed name while restoring.")
	assert_eq(nm.get_restore_context().get("player_name", ""), "Alice")
	assert_eq(nm._previous_server_session_token, "old_tok")

func test_close_code_4001_marks_session_replaced_without_auto_reconnect():
	var nm = _make_network_manager()
	nm._has_ever_connected = true
	nm._current_server_session_token = "tok1"
	nm._previous_server_session_token = "tok1"
	nm._handle_socket_closed(nm.SESSION_REPLACED_CLOSE_CODE, "opened_elsewhere", false)
	assert_true(nm._session_replaced)
	assert_false(nm.is_reconnect_active(),
		"Close code 4001 must be treated as terminal session_replaced, not an unexpected disconnect.")
	assert_false(nm._is_expected_disconnect,
		"Close-only 4001 must not leave _is_expected_disconnect stuck true for the next connection.")
	assert_eq(nm._previous_server_session_token, "")

func test_first_unexpected_socket_close_activates_reconnect_before_emitting_disconnected():
	var nm = _make_network_manager()
	nm._has_ever_connected = true
	nm._current_server_session_token = "live_tok"
	var saw_reconnect_active_during_signal := []
	nm.disconnected_from_server.connect(func():
		saw_reconnect_active_during_signal.append(nm.is_reconnect_active())
	)
	nm._handle_socket_closed(1006, "dropped", false)
	assert_eq(saw_reconnect_active_during_signal, [true],
		"disconnected_from_server listeners (like RemoteGame) must see is_reconnect_active() == true on the first unexpected disconnect.")

func test_interrupted_cold_restore_preserves_previous_session_token():
	var nm = _make_network_manager()
	nm._has_ever_connected = true
	nm._previous_server_player_id = "old_pid"
	nm._previous_server_session_id = "old_sid"
	nm._previous_server_session_token = "old_tok"
	nm._current_server_player_id = "temp_pid"
	nm._current_server_session_id = "temp_sid"
	nm._current_server_session_token = "temp_tok"
	nm._restore_request_sent = true
	nm._handle_socket_closed(1006, "dropped during restore", false)
	assert_eq(nm._previous_server_session_token, "old_tok",
		"An interrupted restore must not overwrite _previous_server_session_token with the throwaway socket's token.")

func test_version_mismatch_restore_failure_preserves_previous_session_token():
	var nm = _make_network_manager()
	nm._has_ever_connected = true
	nm._previous_server_session_token = "old_tok"
	nm._previous_server_session_id = "old_sid"
	nm._current_server_session_token = "temp_tok"
	nm._handle_restore_failed("version_mismatch")
	assert_eq(nm._previous_server_session_token, "old_tok",
		"version_mismatch must preserve the stored seat credential so a compatible client can reclaim it.")

func test_abandon_match_offline_sets_flag_and_clears_on_restore():
	var nm = _make_network_manager()
	nm._has_ever_connected = true
	nm._previous_server_session_token = "tok1"
	nm.mark_match_abandoned_offline()
	assert_true(nm._abandon_match_on_next_restore)
	assert_eq(nm.get_reconnect_state()["pre_disconnect_state"], nm.RestoreContextType.RestoreContextType_Lobby)

	nm._handle_session_restored({
		"player_id": "p1",
		"session_id": "s1",
		"session_token": "tok1",
		"player_name": "Alice",
		"in_game": false,
		"room_id": null,
	})
	assert_false(nm._abandon_match_on_next_restore)

func test_remote_game_teardown_disconnects_signals_and_ignores_disconnect_while_reconnecting():
	var image_loader = CardImageLoader.new()
	add_child_autofree(image_loader)
	var deck = CardDataManager.get_deck_from_str_id("ryu")
	var p1_info = {"name": "Alice", "id": "p1", "deck_id": "ryu", "deck": deck, "player_number": 1}
	var p2_info = {"name": "Bob", "id": "p2", "deck_id": "ryu", "deck": deck, "player_number": 2}
	var remote = RemoteGame.new(image_loader)
	remote.initialize_game(p1_info, p2_info, Enums.PlayerId.PlayerId_Player, 12345, false, false, [])

	assert_true(NetworkManager.is_connected("game_message_received", remote._on_remote_game_message))

	var prev_reconnecting = NetworkManager.reconnect_state["is_auto_reconnecting"]
	NetworkManager.reconnect_state["is_auto_reconnecting"] = true
	remote._on_disconnected()
	var game_over_events = remote.get_latest_events().filter(func(e):
		return e.get("event_type", -1) == Enums.EventType.EventType_GameOver
	)
	assert_eq(game_over_events.size(), 0,
		"Disconnect during auto-reconnect must not emit a disconnect GameOver event.")
	NetworkManager.reconnect_state["is_auto_reconnecting"] = prev_reconnecting

	remote.teardown()
	assert_false(NetworkManager.is_connected("game_message_received", remote._on_remote_game_message),
		"RemoteGame.teardown() must disconnect NetworkManager listeners so replaced games do not leak.")
	assert_null(remote.local_game,
		"RemoteGame.teardown() must free local_game to avoid leaking LocalGame nodes on rebuild.")
	remote.free()

func test_live_observe_populates_your_player_id():
	var main_menu_scene = load("res://scenes/menu/main_menu.tscn")
	var menu = main_menu_scene.instantiate()
	add_child_autofree(menu)
	var captured := []
	menu.start_remote_game.connect(func(_vs_info, start_data): captured.append(start_data))
	menu._on_observe_game_started({
		"messages": [{
			"type": "game_start",
			"player1_id": "p1-uuid",
			"player1_name": "Alice",
			"player1_deck_id": "ryu",
			"player2_id": "p2-uuid",
			"player2_name": "Bob",
			"player2_deck_id": "ryu",
			"starting_player": 1,
			"seed_value": 42,
			"starting_timer": 900,
			"enforce_timer": false,
			"minimum_time_per_choice": 30,
		}],
	}, false)
	assert_eq(captured.size(), 1)
	assert_eq(captured[0].get("your_player_id", ""), "p1-uuid")

