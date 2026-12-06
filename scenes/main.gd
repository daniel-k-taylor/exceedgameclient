extends Node2D
var game : Node2D
var splash : Node2D
var splash_timer : Timer

const VersusSplashScene = preload("res://scenes/menu/versus_splash.tscn")
const GameScene = preload("res://scenes/game/game.tscn")

const VersusSplashTimeout = 3.0
var versus_splash_timer_ready = false
var versus_splash_load_ready = false

@onready var reconnect_overlay : Control = $ReconnectLayer/ReconnectOverlay
@onready var reconnect_message_label : Label = $ReconnectLayer/ReconnectOverlay/PanelContainer/MarginContainer/VBoxContainer/MessageLabel
@onready var reconnect_timer_label : Label = $ReconnectLayer/ReconnectOverlay/PanelContainer/MarginContainer/VBoxContainer/TimerLabel
@onready var reconnect_button : Button = $ReconnectLayer/ReconnectOverlay/PanelContainer/MarginContainer/VBoxContainer/ButtonRow/ReconnectButton
@onready var reconnect_cancel_button : Button = $ReconnectLayer/ReconnectOverlay/PanelContainer/MarginContainer/VBoxContainer/ButtonRow/CancelButton

# Called when the node enters the scene tree for the first time.
func _ready():
	GlobalSettings.load_persistent_settings()
	ImageCache.load_image_cache()
	NetworkManager.connect("reconnect_state_changed", _on_reconnect_state_changed)
	NetworkManager.connect("waiting_for_opponent_reconnect_changed", _on_waiting_for_opponent_reconnect_changed)
	NetworkManager.connect("session_restore_succeeded", _on_session_restore_succeeded)
	NetworkManager.connect("session_restore_failed", _on_session_restore_failed)
	NetworkManager.connect("session_replaced", _on_session_replaced)
	$MainMenu.settings_loaded()
	NetworkManager.connect_to_server()
	_on_reconnect_state_changed(NetworkManager.get_reconnect_state())

	var http_request = HTTPRequest.new()
	add_child(http_request)

func _clear_versus_splash():
	versus_splash_timer_ready = false
	versus_splash_load_ready = false
	if is_instance_valid(splash_timer):
		splash_timer.stop()
		splash_timer.queue_free()
	splash_timer = null
	if is_instance_valid(splash):
		if splash.get_parent() == self:
			remove_child(splash)
		splash.queue_free()
	splash = null

func _on_return_from_game():
	_clear_versus_splash()
	game = null
	$MainMenu.visible = true
	$MainMenu.returned_from_game()
	_on_reconnect_state_changed(NetworkManager.get_reconnect_state())

func _on_splash_timeout():
	print("Timeout finished!")
	versus_splash_timer_ready = true
	if versus_splash_load_ready:
		_clear_versus_splash()

func _on_loading_complete():
	print("Images loaded!")
	versus_splash_load_ready = true
	if versus_splash_timer_ready:
		_clear_versus_splash()

func create_versus_splash(vs_info):
	_clear_versus_splash()
	splash = VersusSplashScene.instantiate()
	add_child(splash)
	splash.set_info(vs_info)

	versus_splash_timer_ready = false
	versus_splash_load_ready = false

	splash_timer = Timer.new()
	splash_timer.wait_time = VersusSplashTimeout
	splash_timer.one_shot = true
	splash_timer.connect("timeout", _on_splash_timeout)
	add_child(splash_timer)
	splash_timer.start()

	game.load_characters_complete.connect(_on_loading_complete)


func _on_main_menu_start_game(vs_info):
	$MainMenu.visible = false
	$MainMenu.stop_music()
	game = GameScene.instantiate()
	game.connect("returning_from_game", _on_return_from_game)
	game.set_not_started_directly()
	add_child(game)
	game.begin_local_game(vs_info)
	game.initialization_after_begin_game()
	create_versus_splash(vs_info)

# Listens for a signal from _start_remote_game in main_menu.
func _on_main_menu_start_remote_game(vs_info, data):
	var is_restore_rebuild = data.has("restore_log")
	# Never tear down an in-progress offline match (AI game or replay) to
	# rebuild a stale remote match the player already left.
	if is_instance_valid(game) and not _match_requires_server():
		return
	# If a live game already exists and this is NOT a restore rebuild, ignore a
	# stray game_start (we do not want to clobber the current match).
	if game and NetworkManager.get_reconnect_state()["was_in_game"] and not is_restore_rebuild:
		return
	# A restore rebuild replaces the existing game scene entirely.
	if is_instance_valid(game) and is_restore_rebuild:
		_clear_versus_splash()
		# Preserve remaining local/opponent clocks across an in-session rebuild
		# of the same match so reconnecting does not reset the timers.
		if game.starting_message and game.starting_message.get("seed_value", null) == data.get("seed_value", null):
			data["preserved_player_clock_remaining"] = game.player_clock_remaining
			data["preserved_opponent_clock_remaining"] = game.opponent_clock_remaining
		if game.has_method("teardown_for_replace"):
			game.teardown_for_replace()
		game.queue_free()
		game = null
	$MainMenu.visible = false
	$MainMenu.stop_music()
	game = GameScene.instantiate()
	game.connect("returning_from_game", _on_return_from_game)
	game.set_not_started_directly()
	add_child(game)
	game.begin_remote_game(data)
	game.initialization_after_begin_game()
	create_versus_splash(vs_info)

### Reconnect overlay ###

# AI games and replay playback run entirely on this client, so losing the
# server connection must not interrupt or end them. Reconnect attempts still
# continue in the background; the main menu has its own Reconnect button.
func _match_requires_server() -> bool:
	if not is_instance_valid(game):
		return false
	if not game.has_method("match_requires_server"):
		return true
	return game.match_requires_server()

func _abandon_match_if_networked():
	if not _match_requires_server():
		return
	_clear_versus_splash()
	if game.has_method("abandon_match_after_disconnect"):
		game.abandon_match_after_disconnect()

func _on_reconnect_state_changed(state : Dictionary):
	# Never cover an offline match with the reconnect overlay.
	if is_instance_valid(game) and not _match_requires_server():
		reconnect_overlay.visible = false
		return
	if state["is_waiting_for_opponent_reconnect"]:
		_show_waiting_for_opponent_overlay(
			state["waiting_for_opponent_reconnect_seconds"],
			state.get("waiting_for_opponent_reconnect_remaining_seconds", -1))
		return
	if state["is_manual_reconnect"]:
		_show_manual_reconnect_overlay()
		return
	if state["is_auto_reconnecting"]:
		_show_auto_reconnect_overlay(state["reconnect_seconds"])
		return
	reconnect_overlay.visible = false

func _on_waiting_for_opponent_reconnect_changed(is_waiting : bool, seconds : int):
	if is_waiting:
		var state = NetworkManager.get_reconnect_state()
		_show_waiting_for_opponent_overlay(
			seconds, state.get("waiting_for_opponent_reconnect_remaining_seconds", -1))
	else:
		_on_reconnect_state_changed(NetworkManager.get_reconnect_state())

func _on_session_restore_succeeded(data):
	if not MainMenu.should_rejoin_restored_match(data):
		# The server restored us into the lobby or a waiting room (for example
		# because the opponent quit while we were disconnected, or we were
		# observing). Tear down any stale networked game scene so the player is
		# not stranded on an old board.
		_abandon_match_if_networked()
	_on_reconnect_state_changed(NetworkManager.get_reconnect_state())

func _on_session_restore_failed(reason : String):
	print("Session restore failed, returning to menu: ", reason)
	reconnect_overlay.visible = false
	_abandon_match_if_networked()

# The session is now owned by another window or tab. There is nothing to
# reconnect to, so drop out of any match and let the player carry on with a
# fresh session rather than leaving them staring at a reconnect spinner.
func _on_session_replaced(reason : String):
	print("Session replaced by another connection, returning to menu: ", reason)
	reconnect_overlay.visible = false
	_abandon_match_if_networked()

func _show_auto_reconnect_overlay(seconds : int):
	reconnect_overlay.visible = true
	reconnect_message_label.text = "Reconnecting to server..."
	reconnect_timer_label.text = "Retrying for %s" % _format_duration(max(seconds, 1))
	reconnect_button.visible = false
	reconnect_cancel_button.visible = true
	reconnect_cancel_button.text = "Cancel"

func _show_manual_reconnect_overlay():
	reconnect_overlay.visible = true
	reconnect_message_label.text = "Automatic reconnect failed. Please reconnect manually."
	reconnect_timer_label.text = ""
	reconnect_button.visible = true
	reconnect_button.text = "Reconnect"
	reconnect_button.disabled = NetworkManager.network_state == NetworkManager.NetworkState.NetworkState_Connecting
	# Without a way out this dialog is a dead end: the player could neither
	# reach the menu nor start a single player game. Dismissing it drops them
	# back to the menu, which has its own Reconnect to Server button.
	reconnect_cancel_button.visible = true
	reconnect_cancel_button.text = "Continue Offline"

func _show_waiting_for_opponent_overlay(seconds : int, remaining_seconds : int = -1):
	reconnect_overlay.visible = true
	reconnect_message_label.text = "Opponent disconnected. Waiting for them to reconnect..."
	if remaining_seconds >= 0:
		reconnect_timer_label.text = "%s left" % _format_duration(remaining_seconds)
	else:
		reconnect_timer_label.text = "Waiting %s" % _format_duration(max(seconds, 1))
	reconnect_button.visible = false
	reconnect_cancel_button.visible = true
	reconnect_cancel_button.text = "Leave Match"

func _format_duration(seconds : int) -> String:
	if seconds < 60:
		return "%ds" % seconds
	@warning_ignore("integer_division")
	var minutes := seconds / 60
	return "%d:%02d" % [minutes, seconds % 60]

func _on_reconnect_button_pressed():
	if not NetworkManager.attempt_manual_reconnect():
		NetworkManager.connect_to_server()
	_on_reconnect_state_changed(NetworkManager.get_reconnect_state())

func _on_reconnect_cancel_button_pressed():
	var reconnect_state = NetworkManager.get_reconnect_state()
	if reconnect_state["is_waiting_for_opponent_reconnect"]:
		NetworkManager.quit_waiting_for_opponent()
		_abandon_match_if_networked()
		return
	var abandoning_networked_match = _match_requires_server()
	NetworkManager.cancel_reconnect()
	if abandoning_networked_match:
		NetworkManager.mark_match_abandoned_offline()
	# Giving up on reconnecting means a networked match cannot be resumed, so
	# leave it rather than dropping the player back into a game that can no
	# longer receive any updates. Offline matches (AI, replays) are unaffected.
	_abandon_match_if_networked()
	_on_reconnect_state_changed(NetworkManager.get_reconnect_state())
