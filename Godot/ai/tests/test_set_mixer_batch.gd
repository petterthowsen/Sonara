# set_mixer for several channels at once (spec 064, REQ-013): one undo step, all or nothing, and the
# single form as before.
# Run: godot --headless --path Godot -s ai/tests/test_set_mixer_batch.gd -- --test
extends TestBase

var _sonara: Node
var _editor: Object
var _tool: Object
var _lead: Object
var _bass: Object


func suite_name() -> String:
	return "AI set_mixer batch tests"


func run_tests() -> void:
	_sonara = root.get_node("Sonara")
	_tool = load("res://ai/tools/SetMixerTool.gd").new()
	_test_batch_is_one_undo_step()
	_test_no_change()
	_test_all_or_nothing()
	_test_both_forms_refused()
	_test_single_form_unchanged()


func _setup() -> void:
	var project: Object = load("res://data/Project.gd").new()
	_editor = load("res://editor/Editor.gd").new()
	_editor.project = project
	_sonara.editor = _editor
	project.create_instrument_track("Lead")
	project.create_instrument_track("Bass")
	var ai_tool: GDScript = load("res://ai/tools/AiTool.gd")
	_lead = ai_tool.resolve_channel(project, {"channel": "Lead"})
	_bass = ai_tool.resolve_channel(project, {"channel": "Bass"})


func _state() -> Array:
	return [_lead, _bass].map(func(c): return [c.volume, c.get_pan_state(), c.mute, c.solo])


func _test_batch_is_one_undo_step() -> void:
	_setup()
	var before := _state()
	var out: Dictionary = _tool.execute({"changes": [
		{"channel": "Lead", "volume_db": -11.0, "pan": 0.2},
		{"channel": "bass", "volume_db": -9.0, "mute": true},
	]})
	_assert(out.get("ok", false), "batch accepted: %s" % out.get("error", ""))
	_assert(_lead.volume == -11.0 and is_equal_approx(_lead.pan, 0.2), "Lead set")
	_assert(_bass.volume == -9.0 and _bass.mute, "Bass set")
	_assert(out.text == "Lead: volume -11.0 dB, pan balance 0.20\nBass: volume -9.0 dB, mute", "text: %s" % out.text)
	_assert(out.data.channels.map(func(r): return r.name) == ["Lead", "Bass"], "one row per channel")
	_assert(_editor.history.undo_count() == 1, "one undo step: %d" % _editor.history.undo_count())
	_editor.undo()
	_assert(_state() == before, "one undo restores both channels")


func _test_no_change() -> void:
	_setup()
	var out: Dictionary = _tool.execute({"changes": [
		{"channel": "Lead", "volume_db": _lead.volume}, {"channel": "Bass", "solo": true}]})
	_assert(out.get("ok", false) and out.text == "Lead: no change\nBass: solo", "says which had the value: %s" % out)


func _test_all_or_nothing() -> void:
	_setup()
	var before := _state()
	var good := {"channel": "Lead", "volume_db": -11.0}
	var cases := {
		"unknown channel": [{"channel": "Nope", "mute": true}, "Nope"],
		"no channel": [{"volume_db": -3.0}, "channel is required"],
		"pan that doesn't fit": [{"channel": "Bass", "pan_width": 0.5}, "pan_width"],
		"unknown field": [{"channel": "Bass", "volume": -3.0}, "unknown field volume"],
		"not a number": [{"channel": "Bass", "volume_db": "loud"}, "must be a number"],
		"null": [{"channel": "Bass", "pan": null}, "must be a number"],
		"not a bool": [{"channel": "Bass", "mute": "yes"}, "true or false"],
		"not an object": ["Bass", "must be an object"],
		"same channel": [{"channel": "lead", "mute": true}, "same channel as change 1"],
	}
	for what in cases:
		var out: Dictionary = _tool.execute({"changes": [good, cases[what][0]]})
		var error := str(out.get("error", ""))
		_assert(out.ok == false and error.contains("change 2") and error.contains(cases[what][1]) and error.contains("Nothing was changed"), "%s: %s" % [what, error])
	var both: Dictionary = _tool.execute({"changes": [{"channel": "Nope"}, good, {"channel": "Bass", "pan_left": 0.0}]})
	_assert(both.ok == false and both.error.contains("change 1 (Nope)") and both.error.contains("change 3 (Bass)"), "every error is listed: %s" % both.get("error", ""))
	_assert(_state() == before and _editor.history.undo_count() == 0, "nothing changed, nothing to undo")


func _test_both_forms_refused() -> void:
	_setup()
	var before := _state()
	for args in [
		{"channel": "Lead", "changes": [{"channel": "Bass", "mute": true}]},
		{"volume_db": -3.0, "changes": [{"channel": "Bass", "mute": true}]},
		{"changes": []},
		{"changes": {"channel": "Bass", "mute": true}},
	]:
		var out: Dictionary = _tool.execute(args)
		_assert(out.ok == false, "%s refused: %s" % [args, out.get("error", "")])
	_assert(_state() == before, "nothing changed")


func _test_single_form_unchanged() -> void:
	_setup()
	var out: Dictionary = _tool.execute({"channel": "Lead", "volume_db": -12, "solo": true})
	_assert(out.ok and out.text == "Lead: volume -12.0 dB, solo", "text: %s" % out.get("text", ""))
	_assert(out.data.name == "Lead" and out.data.volume_db == -12.0, "data is the channel's row")
	_assert(_editor.history.undo_count() == 1, "one undo step")
	out = _tool.execute({"channel": "Lead", "volume_db": -12})
	_assert(out.ok and out.text == "Lead: no change" and _editor.history.undo_count() == 1, "no change, no undo step")
	out = _tool.execute({"volume_db": -3})
	_assert(out.ok == false and out.error == "channel is required", "error: %s" % out.get("error", ""))
	out = _tool.execute({"channel": "Lead", "pan_width": 0.5})
	_assert(out.error == "pan_width does not apply in balance pan mode; pass pan_mode to switch first.", "error: %s" % out.error)
