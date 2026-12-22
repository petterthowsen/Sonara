# transport tool (spec 064, REQ-012): play, stop and locate go through the editor's transport.
# Nothing is played: in test mode AudioEngineOSC has no socket and only queues what is sent.
# Run: godot --headless --path Godot -s ai/tests/test_transport_tool.gd -- --test
extends TestBase

const BAR := 3840

var _sonara: Node
var _osc: Node
var _editor: Object
var _registry: Object


func suite_name() -> String:
	return "AI transport tool tests"


func run_tests() -> void:
	_sonara = root.get_node("Sonara")
	_osc = root.get_node("AudioEngineOSC")
	_registry = load("res://ai/tools/ToolRegistry.gd").create_default()
	_assert(_osc.osc_client == null and not _osc._is_ready, "no socket to the engine")
	await _test_play()
	await _test_play_while_playing()
	await _test_stop()
	await _test_locate()
	await _test_refusals()
	await _test_refused_while_rendering()
	await _test_leaves_no_undo_step()
	_osc._pending_sends.clear()


func _setup() -> void:
	_editor = load("res://editor/Editor.gd").new()
	_editor.project = load("res://data/Project.gd").new()
	_sonara.editor = _editor


## Runs the tool; `sent` holds the transport messages it caused, e.g. `/transport/seek 3840`.
func _run(args: Dictionary) -> Dictionary:
	_osc._pending_sends.clear()
	var out: Dictionary = await _registry.execute("transport", args)
	out["sent"] = _osc._pending_sends.map(func(m): return " ".join([m.address] + m.args.map(func(a): return str(a))))
	return out


func _test_play() -> void:
	_setup()
	var out := await _run({"action": "play", "start": 21.0})
	_assert(out.ok and out.sent == ["/transport/seek %d" % (20 * BAR), "/transport/play"], "play from a bar seeks, then plays: %s" % [out])
	_assert(_editor.playhead_ticks == 20 * BAR and out.text.contains("21.1.000"), "says where: %s" % out.text)
	_editor.set_playhead(BAR)
	out = await _run({"action": "play"})
	_assert(out.ok and out.sent == ["/transport/play"] and out.text.contains("2.1.000"), "without start it plays from the playhead: %s" % [out])


func _test_play_while_playing() -> void:
	_setup()
	_editor.is_playing = true
	var out := await _run({"action": "play", "start": "9.2"})
	_assert(out.ok and out.sent == ["/transport/seek %d" % (8 * BAR + 960)], "seeks and carries on: %s" % [out])
	out = await _run({"action": "play"})
	_assert(out.ok and out.sent.is_empty() and out.text.contains("Already playing"), "nothing to do: %s" % [out])


func _test_stop() -> void:
	_setup()
	_editor.set_playhead(4 * BAR)
	_editor.is_playing = true
	var out := await _run({"action": "stop"})
	_assert(out.ok and out.sent == ["/transport/pause"], "stop pauses: %s" % [out])
	_assert(_editor.playhead_ticks == 4 * BAR and out.text.contains("5.1.000"), "the playhead stays: %s" % out.text)
	# The engine may not have answered an earlier play yet, so stop is always sent.
	_editor.is_playing = false
	out = await _run({"action": "stop"})
	_assert(out.ok and out.sent == ["/transport/pause"], "also sent when playback isn't confirmed")


func _test_locate() -> void:
	_setup()
	_editor.project.time_signature_map.add_change(3, 3, 4)
	var out := await _run({"action": "locate", "start": 4})
	_assert(out.ok and out.sent == ["/transport/seek %d" % (2 * BAR + 2880)], "bars follow the time signature: %s" % [out])
	_assert(out.text.contains("4.1.000") and not out.text.contains("playback"), "text: %s" % out.text)
	_editor.is_playing = true
	out = await _run({"action": "locate", "start": 1})
	_assert(out.ok and out.sent == ["/transport/seek 0"] and out.text.contains("carries on"), "while playing: %s" % [out])


func _test_refusals() -> void:
	_setup()
	_editor.set_playhead(BAR)
	for args in [{}, {"action": "record"}, {"action": "locate"}, {"action": "stop", "start": 3},
			{"action": "play", "start": "x"}, {"action": "play", "start": 0}, {"action": "locate", "start": "2.9"}]:
		var out := await _run(args)
		_assert(not out.ok and out.sent.is_empty() and _editor.playhead_ticks == BAR, "%s refused: %s" % [args, out.get("error", "")])
	_sonara.editor = null
	var none := await _run({"action": "play"})
	_assert(not none.ok and none.sent.is_empty(), "no project: %s" % none.get("error", ""))


func _test_refused_while_rendering() -> void:
	_setup()
	var service: Node = load("res://core/RenderService.gd").new()
	service.is_running = true
	_editor.render_service = service
	for args in [{"action": "play", "start": 3}, {"action": "stop"}, {"action": "locate", "start": 3}]:
		var out := await _run(args)
		_assert(not out.ok and out.error.contains("render is running"), "%s: %s" % [args.action, out.get("error", "")])
		_assert(out.sent.is_empty() and _editor.playhead_ticks == 0, "%s does nothing" % args.action)
	_editor.render_service = null
	service.free()


## MCP and the built-in assistant wrap every call in a macro.
func _test_leaves_no_undo_step() -> void:
	_setup()
	_editor.history.begin_macro("Assistant")
	await _run({"action": "play", "start": 5})
	_editor.history.end_macro()
	_assert(_editor.history.undo_count() == 0 and not _editor.is_modified, "no undo step, no unsaved change")
