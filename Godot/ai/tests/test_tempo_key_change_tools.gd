# test_tempo_key_change_tools.gd
# Headless tests for the tempo change and key change tools: list_tempo_changes,
# set_tempo_change, remove_tempo_change, list_key_changes, set_key_change, remove_key_change,
# plus the {tempo_changes} / {key} prompt variables. Each mutation is one undo step.
#
# Project, Editor and the tools reach the Sonara autoload, so — like
# test_tempo_markers_context.gd — they are loaded with load() inside run_tests().
# Run: godot --headless --path Godot -s ai/tests/test_tempo_key_change_tools.gd -- --test
extends TestBase

const NO_RANGE := {"has": false, "start": 0, "has_end": false, "end": 0}
const BAR := 3840  # 4/4 at 960 PPQ

var _sonara: Node
var _project_script: GDScript
var _editor_script: GDScript
var _list_tempo: GDScript
var _set_tempo_change: GDScript
var _remove_tempo_change: GDScript
var _list_keys: GDScript
var _set_key_change: GDScript
var _remove_key_change: GDScript
var _set_tempo: GDScript
var _prompt_context: GDScript
var _registry: GDScript


func suite_name() -> String:
	return "Tempo change and key change tool tests"


func run_tests() -> void:
	_sonara = root.get_node("Sonara")
	_project_script = load("res://data/Project.gd")
	_editor_script = load("res://editor/Editor.gd")
	_list_tempo = load("res://ai/tools/ListTempoChangesTool.gd")
	_set_tempo_change = load("res://ai/tools/SetTempoChangeTool.gd")
	_remove_tempo_change = load("res://ai/tools/RemoveTempoChangeTool.gd")
	_list_keys = load("res://ai/tools/ListKeyChangesTool.gd")
	_set_key_change = load("res://ai/tools/SetKeyChangeTool.gd")
	_remove_key_change = load("res://ai/tools/RemoveKeyChangeTool.gd")
	_set_tempo = load("res://ai/tools/SetTempoTool.gd")
	_prompt_context = load("res://ai/prompt/PromptContext.gd")
	_registry = load("res://ai/tools/ToolRegistry.gd")
	_test_registered()
	_test_list_tempo_empty()
	_test_tempo_jump_ramp_change()
	_test_tempo_ramp_on_empty_map()
	_test_tempo_ramp_replaces_jump()
	_test_remove_tempo_change()
	_test_tempo_bad_input()
	_test_revalue_updates_later_hold()
	_test_ramp_to_jump_holds_previous_change()
	_test_revalue_under_later_ramp()
	_test_remove_middle_change()
	_test_remove_first_change()
	_test_jump_ramp_round_trip()
	_test_tempo_undo_exact()
	_test_hand_drawn_maps()
	_test_set_tempo_notes_override()
	_test_list_keys_empty()
	_test_key_change_add_edit_undo()
	_test_base_key_at_bar_one()
	_test_key_bad_input()
	_test_remove_key_change()
	_test_positions_follow_meter_changes()
	_test_prompt_variables()


func _setup() -> Dictionary:
	var project: Object = _project_script.new()
	var editor: Object = _editor_script.new()
	editor.project = project
	editor.test_time_range_override = NO_RANGE
	_sonara.editor = editor
	return {"project": project, "editor": editor}


func _ticks(project: Object) -> Array:
	return project.tempo_map.points.map(func(p): return [int(p.tick), float(p.bpm)])


func _text(out: Dictionary) -> String:
	return str(out.get("text", out.get("error", "")))


func _test_registered() -> void:
	var reg: Object = _registry.create_default()
	for n in ["list_tempo_changes", "set_tempo_change", "remove_tempo_change", "list_key_changes", "set_key_change", "remove_key_change"]:
		_assert(reg.get_tool(n) != null, "%s is registered" % n)
	_assert(reg.get_tool("list_tempo_changes").is_read_only() and reg.get_tool("list_key_changes").is_read_only(), "list tools are read-only")
	for n in ["set_tempo_change", "remove_tempo_change", "set_key_change", "remove_key_change"]:
		_assert(not reg.get_tool(n).is_read_only(), "%s is not read-only" % n)


func _test_list_tempo_empty() -> void:
	_setup()
	var out: Dictionary = _list_tempo.new().execute({})
	_assert(out.get("ok", false), "list_tempo_changes on empty map succeeds")
	_assert(_text(out).contains("No tempo changes") and _text(out).contains("120 BPM"), "empty list names the base tempo: %s" % _text(out))
	_assert(out.data.changes.is_empty(), "no rows")


func _test_tempo_jump_ramp_change() -> void:
	var s := _setup()
	var tool: Object = _set_tempo_change.new()
	var undo_before: int = s.editor.history.undo_count()
	var out: Dictionary = tool.execute({"at": "17", "bpm": 90})
	_assert(out.get("ok", false), "jump succeeds: %s" % _text(out))
	_assert(_ticks(s.project) == [[16 * BAR - 1, 120.0], [16 * BAR, 90.0]], "jump adds a hold point one tick before: %s" % [_ticks(s.project)])
	_assert(_text(out).contains("Added tempo change 17.1.000 90 BPM") and _text(out).contains("120 BPM holds until 16.4.959"), "jump text: %s" % _text(out))
	_assert(_text(out).contains("base tempo 120 BPM is not used"), "first change mentions the base tempo: %s" % _text(out))
	_assert(s.editor.history.undo_count() == undo_before + 1, "one undo step for point and hold point")

	out = tool.execute({"at": "25.1.000", "bpm": 140, "ramp": true})
	_assert(out.get("ok", false) and _text(out).contains("ramps from 90 BPM at 17.1.000"), "ramp text: %s" % _text(out))
	_assert(_ticks(s.project).size() == 3, "ramp adds no hold point")

	var listed: Dictionary = _list_tempo.new().execute({})
	var into: Array = listed.data.changes.map(func(r): return "%s %s" % [r.at, r.into])
	_assert(into == ["17.1.000 jump", "25.1.000 ramp"], "list rows (the hold point is not a change): %s" % [into])
	_assert(_text(listed).contains("25.1.000 140 BPM, ramp from 90 at 17.1.000") and _text(listed).contains("17.1.000 90 BPM, jump from 120") and _text(listed).contains("is not used"), "list text: %s" % _text(listed))
	_assert(_text(listed).contains("starts at 120 BPM, which holds until 17.1.000"), "list names the starting tempo: %s" % _text(listed))

	out = tool.execute({"at": 25, "bpm": 150})
	_assert(_text(out).contains("Changed tempo change at 25.1.000: 140 → 150 BPM"), "change text: %s" % _text(out))
	_assert(_ticks(s.project).size() == 3, "changing an existing point keeps its shape (no hold point)")
	var count: int = s.editor.history.undo_count()
	out = tool.execute({"at": 25, "bpm": 150})
	_assert(out.get("ok", false) and _text(out).contains("already 150 BPM"), "same value reports already: %s" % _text(out))
	_assert(s.editor.history.undo_count() == count, "no-op records nothing")

	s.editor.undo()
	_assert(_ticks(s.project)[2] == [24 * BAR, 140.0], "undo restores 140: %s" % [_ticks(s.project)])
	s.editor.undo()
	s.editor.undo()
	_assert(s.project.tempo_map.is_empty(), "undo back to the empty map")


func _test_tempo_ramp_on_empty_map() -> void:
	var s := _setup()
	var out: Dictionary = _set_tempo_change.new().execute({"at": 9, "bpm": 140, "ramp": true})
	_assert(out.get("ok", false), "ramp on empty map succeeds: %s" % _text(out))
	_assert(_ticks(s.project) == [[0, 120.0], [8 * BAR, 140.0]], "ramp starts from the base tempo at 1.1.000: %s" % [_ticks(s.project)])
	_assert(_text(out).contains("ramps from 120 BPM at 1.1.000; a point added at 1.1.000"), "text names the start point: %s" % _text(out))


func _test_tempo_ramp_replaces_jump() -> void:
	var s := _setup()
	var tool: Object = _set_tempo_change.new()
	tool.execute({"at": 5, "bpm": 100})
	tool.execute({"at": 9, "bpm": 140})
	_assert(_ticks(s.project).size() == 4, "two jumps make four points: %s" % [_ticks(s.project)])
	var out: Dictionary = tool.execute({"at": 9, "bpm": 140, "ramp": true})
	_assert(_text(out).contains("Changed tempo change at 9.1.000: jump → ramp (ramps from 100 BPM at 5.1.000)"), "ramp drops the hold point: %s" % _text(out))
	_assert(_ticks(s.project) == [[4 * BAR - 1, 120.0], [4 * BAR, 100.0], [8 * BAR, 140.0]], "now ramps 100 → 140: %s" % [_ticks(s.project)])
	out = tool.execute({"at": 9, "bpm": 140, "ramp": false})
	_assert(_ticks(s.project)[2] == [8 * BAR - 1, 100.0], "back to a jump holds 100: %s" % [_ticks(s.project)])


func _test_remove_tempo_change() -> void:
	var s := _setup()
	var set_tool: Object = _set_tempo_change.new()
	var tool: Object = _remove_tempo_change.new()
	set_tool.execute({"at": 17, "bpm": 90})
	set_tool.execute({"at": 25, "bpm": 140, "ramp": true})
	var miss: Dictionary = tool.execute({"at": 9})
	_assert(miss.get("ok") == false and _text(miss).contains("Tempo changes are at: 17.1.000 (90 BPM), 25.1.000 (140 BPM)"), "miss lists positions: %s" % _text(miss))
	var hold_miss: Dictionary = tool.execute({"at": "16.4.959"})
	_assert(hold_miss.get("ok") == false and _text(hold_miss).contains("hold point of the jump at 17.1.000"), "a hold point is not a change: %s" % _text(hold_miss))
	var out: Dictionary = tool.execute({"at": "17.1.000"})
	_assert(out.get("ok", false) and _text(out).contains("Removed tempo change 17.1.000 90 BPM (the ramp into 140 BPM had nothing left to start from, so it is now a jump)"), "remove text: %s" % _text(out))
	_assert(_text(out).contains("120 BPM now holds from the start until 25.1.000"), "remove names the tempo before: %s" % _text(out))
	_assert(_ticks(s.project) == [[24 * BAR - 1, 120.0], [24 * BAR, 140.0]], "the hold point goes; the ramp becomes a jump from the starting tempo: %s" % [_ticks(s.project)])
	s.editor.undo()
	_assert(_ticks(s.project).size() == 3, "undo restores both points: %s" % [_ticks(s.project)])
	out = tool.execute({"all": true})
	_assert(_text(out).contains("Removed all 2 tempo changes") and s.project.tempo_map.is_empty(), "all clears (hold points are not counted): %s" % _text(out))
	_assert(tool.execute({"at": 1}).get("ok") == false, "remove on empty map fails")
	_assert(tool.execute({}).get("ok") == false, "no args fails")
	s.editor.undo()
	_assert(_ticks(s.project).size() == 3, "undo restores the cleared map")


func _test_tempo_bad_input() -> void:
	var s := _setup()
	var tool: Object = _set_tempo_change.new()
	_assert(tool.execute({"at": 5, "bpm": 5}).get("ok") == false, "bpm below range fails")
	_assert(tool.execute({"at": 5}).get("ok") == false, "missing bpm fails")
	_assert(tool.execute({"bpm": 100}).get("ok") == false, "missing at fails")
	_assert(tool.execute({"at": "0", "bpm": 100}).get("ok") == false, "bar 0 fails")
	_assert(tool.execute({"at": "abc", "bpm": 100}).get("ok") == false, "garbage position fails")
	var past: Dictionary = tool.execute({"at": "3.5.000", "bpm": 100})
	_assert(past.get("ok") == false and _text(past).contains("beats 1–4"), "beat past the bar fails with a hint: %s" % _text(past))
	_assert(tool.execute({"at": 5, "bpm": 100, "ramp": "maybe"}).get("ok") == false, "bad ramp fails")
	_assert(s.project.tempo_map.is_empty(), "failed calls change nothing")


func _test_set_tempo_notes_override() -> void:
	var s := _setup()
	_set_tempo_change.new().execute({"at": 1, "bpm": 100})
	_assert(_ticks(s.project) == [[0, 100.0]], "a change at bar 1 adds one point")
	var out: Dictionary = _set_tempo.new().execute({"bpm": 130})
	_assert(_text(out).contains("override the base tempo"), "set_tempo warns about tempo changes: %s" % _text(out))


func _test_list_keys_empty() -> void:
	var s := _setup()
	var out: Dictionary = _list_keys.new().execute({})
	_assert(_text(out).contains("No key changes") and _text(out).contains("no scale (none)"), "empty list: %s" % _text(out))
	s.project.set_scale(2, "dorian")
	out = _list_keys.new().execute({})
	_assert(_text(out).contains("D Dorian (dorian) applies throughout"), "names the base key: %s" % _text(out))


func _test_key_change_add_edit_undo() -> void:
	var s := _setup()
	s.project.set_scale(2, "dorian")
	var tool: Object = _set_key_change.new()
	var undo_before: int = s.editor.history.undo_count()
	var out: Dictionary = tool.execute({"at": 9, "root": "F", "scale": "major"})
	_assert(out.get("ok", false), "add succeeds: %s" % _text(out))
	_assert(_text(out).contains("Added key change at 9.1.000: F Major (major) (was D Dorian (dorian) there)"), "add text: %s" % _text(out))
	_assert(s.project.key_change_map.changes.size() == 1 and int(s.project.key_change_map.changes[0].tick) == 8 * BAR, "change on bar 9")
	_assert(s.editor.history.undo_count() == undo_before + 1, "one undo step")
	out = tool.execute({"at": "9.1.000", "scale": "Natural Minor"})
	_assert(_text(out).contains("Changed key change at 9.1.000: F Major (major) → F Natural Minor (natural_minor)"), "edit keeps the root: %s" % _text(out))
	out = tool.execute({"at": 9, "root": "f", "scale": "minor"})
	_assert(out.get("ok", false) and _text(out).contains("already F Natural Minor"), "alias + same key reports already: %s" % _text(out))
	tool.execute({"at": 17, "root": "Bb", "scale": "mixolydian"})
	var listed: Dictionary = _list_keys.new().execute({})
	var rows: Array = listed.data.changes.map(func(r): return "%s %s %s" % [r.at, r.root, r.scale])
	_assert(rows == ["9.1.000 F natural_minor", "17.1.000 Bb mixolydian"], "list rows: %s" % [rows])
	_assert(_text(listed).contains("Base key (from 1.1.000): D Dorian (dorian)"), "list text: %s" % _text(listed))
	s.editor.undo()
	s.editor.undo()
	var c: Dictionary = s.project.key_change_map.changes[0]
	_assert(s.project.key_change_map.changes.size() == 1 and int(c.root) == 5 and c.type_id == "major", "undo restores F Major: %s" % [s.project.key_change_map.changes])


func _test_base_key_at_bar_one() -> void:
	var s := _setup()
	s.project.set_scale(2, "dorian")
	var out: Dictionary = _set_key_change.new().execute({"at": "1", "root": "G", "scale": "harmonic minor"})
	_assert(out.get("ok", false) and _text(out).contains("base key (from 1.1.000): D Dorian (dorian) → G Harmonic Minor (harmonic_minor)"), "base key text: %s" % _text(out))
	_assert(s.project.scale_root == 7 and s.project.scale_type == "harmonic_minor", "base key set")
	_assert(s.project.key_change_map.is_empty(), "bar 1 adds no key change")
	s.editor.undo()
	_assert(s.project.scale_root == 2 and s.project.scale_type == "dorian", "undo restores the base key")


func _test_key_bad_input() -> void:
	var s := _setup()
	var tool: Object = _set_key_change.new()
	var bad: Dictionary = tool.execute({"at": 5, "root": "C", "scale": "lydianish"})
	_assert(bad.get("ok") == false and _text(bad).contains("natural_minor") and _text(bad).contains("phrygian_dominant"), "unknown scale lists ids: %s" % _text(bad))
	_assert(tool.execute({"at": 5, "root": "H", "scale": "major"}).get("ok") == false, "unknown root fails")
	_assert(tool.execute({"at": 5}).get("ok") == false, "no root or scale fails")
	_assert(tool.execute({"at": -2, "root": "C"}).get("ok") == false, "negative position fails")
	_assert(s.project.key_change_map.is_empty(), "failed calls change nothing")
	_assert(_list_keys.parse_root("Bb") == 10 and _list_keys.parse_root("e♭") == 3 and _list_keys.parse_root("C#") == 1, "root spellings")


func _test_remove_key_change() -> void:
	var s := _setup()
	s.project.set_scale(0, "major")
	var set_tool: Object = _set_key_change.new()
	var tool: Object = _remove_key_change.new()
	set_tool.execute({"at": 9, "root": "A", "scale": "natural_minor"})
	set_tool.execute({"at": 17, "root": "C", "scale": "none"})
	var miss: Dictionary = tool.execute({"at": 5})
	_assert(miss.get("ok") == false and _text(miss).contains("Key changes are at: 9.1.000 (A Natural Minor (natural_minor)), 17.1.000 (no scale (none))"), "miss lists positions: %s" % _text(miss))
	var base: Dictionary = tool.execute({"at": 1})
	_assert(base.get("ok") == false and _text(base).contains("base key"), "bar 1 refuses: %s" % _text(base))
	var out: Dictionary = tool.execute({"at": 9})
	_assert(out.get("ok", false) and _text(out).contains("Removed key change at 9.1.000 (A Natural Minor (natural_minor)); C Major (major) now continues there"), "remove text: %s" % _text(out))
	_assert(s.project.key_change_map.changes.size() == 1, "one left")
	s.editor.undo()
	_assert(s.project.key_change_map.changes.size() == 2, "undo restores it")
	out = tool.execute({"all": true})
	_assert(_text(out).contains("Removed all 2 key changes") and s.project.key_change_map.is_empty(), "all clears: %s" % _text(out))
	_assert(tool.execute({"at": 9}).get("ok") == false, "remove on empty map fails")


func _test_positions_follow_meter_changes() -> void:
	var s := _setup()
	s.project.time_signature_map.add_change(5, 3, 4)  # bars 5+ are 3/4 (2880 ticks)
	var out: Dictionary = _set_key_change.new().execute({"at": 7, "root": "E", "scale": "major"})
	_assert(out.get("ok", false), "key change after a meter change: %s" % _text(out))
	_assert(int(s.project.key_change_map.changes[0].tick) == 4 * BAR + 2 * 2880, "bar 7 counted through the meter change")
	_assert(_text(out).contains("7.1.000"), "reported on the ruler's bar: %s" % _text(out))
	var past: Dictionary = _set_tempo_change.new().execute({"at": "6.4.000", "bpm": 100})
	_assert(past.get("ok") == false and _text(past).contains("3/4"), "beat 4 of a 3/4 bar fails: %s" % _text(past))


func _test_prompt_variables() -> void:
	var s := _setup()
	var ctx: Object = _prompt_context.new()
	_assert(ctx.get_value("tempo_changes").contains("none"), "empty tempo map: %s" % ctx.get_value("tempo_changes"))
	_assert(ctx.get_value("key") == "no scale (none) from 1.1.000, no key changes", "empty key: %s" % ctx.get_value("key"))
	_set_tempo_change.new().execute({"at": 17, "bpm": 90})
	s.project.set_scale(9, "natural_minor")
	_set_key_change.new().execute({"at": 9, "root": "C", "scale": "major"})
	_assert(ctx.get_value("tempo_changes") == "17.1.000 90 BPM, jump from 120", "tempo summary: %s" % ctx.get_value("tempo_changes"))
	_assert(ctx.get_value("key") == "A Natural Minor (natural_minor) from 1.1.000; changes: C Major (major) at 9.1.000", "key summary: %s" % ctx.get_value("key"))


# --- Hold points are derived from the changes (live test reports) -------------------------------

func _base130() -> Dictionary:
	var s := _setup()
	s.project.tempo = 130.0
	return s


func _bpm_at(project: Object, tick: int) -> float:
	return snappedf(project.tempo_map.get_bpm_at_tick(float(tick), project.tempo), 0.01)


## Bug 1: editing a change rewrites the hold point of the jump after it; removing it afterwards
## leaves the base tempo, not the stale value.
func _test_revalue_updates_later_hold() -> void:
	var s := _base130()
	var tool: Object = _set_tempo_change.new()
	tool.execute({"at": 5, "bpm": 140})
	tool.execute({"at": 9, "bpm": 90})
	var out: Dictionary = tool.execute({"at": 5, "bpm": 160})
	_assert(_ticks(s.project) == [[4 * BAR - 1, 130.0], [4 * BAR, 160.0], [8 * BAR - 1, 160.0], [8 * BAR, 90.0]],
		"the hold before bar 9 follows the new 160: %s" % [_ticks(s.project)])
	_assert(_bpm_at(s.project, 6 * BAR) == 160.0, "160 holds until bar 9")
	_assert(_text(out).contains("Tempo changes now: 5.1.000 160 BPM, jump from 130; 9.1.000 90 BPM, jump from 160"), "text describes the map: %s" % _text(out))
	out = _remove_tempo_change.new().execute({"at": 5})
	_assert(out.get("ok", false), "remove succeeds: %s" % _text(out))
	_assert(_ticks(s.project) == [[8 * BAR - 1, 130.0], [8 * BAR, 90.0]], "the starting tempo holds until bar 9: %s" % [_ticks(s.project)])
	_assert(_bpm_at(s.project, 2 * BAR) == 130.0 and _bpm_at(s.project, 7 * BAR) == 130.0, "everything before bar 9 plays 130")
	_assert(_text(out).contains("130 BPM now holds from the start until 9.1.000"), "remove text: %s" % _text(out))


## Bug 2: a ramp turned into a jump holds the previous change's tempo, whatever follows it.
func _test_ramp_to_jump_holds_previous_change() -> void:
	var s := _base130()
	var tool: Object = _set_tempo_change.new()
	tool.execute({"at": 5, "bpm": 140})
	tool.execute({"at": 9, "bpm": 90, "ramp": true})
	tool.execute({"at": 13, "bpm": 100})
	_assert(_ticks(s.project) == [[4 * BAR - 1, 130.0], [4 * BAR, 140.0], [8 * BAR, 90.0], [12 * BAR - 1, 90.0], [12 * BAR, 100.0]],
		"setup: jump, ramp, jump: %s" % [_ticks(s.project)])
	var out: Dictionary = tool.execute({"at": 9, "bpm": 90, "ramp": false})
	_assert(_ticks(s.project) == [[4 * BAR - 1, 130.0], [4 * BAR, 140.0], [8 * BAR - 1, 140.0], [8 * BAR, 90.0], [12 * BAR - 1, 90.0], [12 * BAR, 100.0]],
		"140 holds until bar 9: %s" % [_ticks(s.project)])
	_assert(_bpm_at(s.project, 7 * BAR) == 140.0, "no glide toward 115")
	_assert(_text(out).contains("ramp → jump (140 BPM holds until 8.4.959, then it jumps)") and not _text(out).contains("115"), "text: %s" % _text(out))


## Re-valuing a change that a later ramp starts from moves the ramp's start, adding no hold.
func _test_revalue_under_later_ramp() -> void:
	var s := _base130()
	var tool: Object = _set_tempo_change.new()
	tool.execute({"at": 5, "bpm": 140})
	tool.execute({"at": 9, "bpm": 90, "ramp": true})
	var out: Dictionary = tool.execute({"at": 5, "bpm": 160})
	_assert(_ticks(s.project) == [[4 * BAR - 1, 130.0], [4 * BAR, 160.0], [8 * BAR, 90.0]], "the ramp now starts at 160: %s" % [_ticks(s.project)])
	_assert(_bpm_at(s.project, 6 * BAR) == 125.0, "halfway down the ramp")
	_assert(_text(out).contains("9.1.000 90 BPM, ramp from 160 at 5.1.000"), "text: %s" % _text(out))


func _test_remove_middle_change() -> void:
	var s := _base130()
	var tool: Object = _set_tempo_change.new()
	tool.execute({"at": 5, "bpm": 140})
	tool.execute({"at": 9, "bpm": 90})
	tool.execute({"at": 13, "bpm": 100})
	_remove_tempo_change.new().execute({"at": 9})
	_assert(_ticks(s.project) == [[4 * BAR - 1, 130.0], [4 * BAR, 140.0], [12 * BAR - 1, 140.0], [12 * BAR, 100.0]],
		"the jump after it now holds 140: %s" % [_ticks(s.project)])
	var r := _base130()
	tool.execute({"at": 5, "bpm": 140})
	tool.execute({"at": 9, "bpm": 90})
	tool.execute({"at": 13, "bpm": 100, "ramp": true})
	var out: Dictionary = _remove_tempo_change.new().execute({"at": 9})
	_assert(_ticks(r.project) == [[4 * BAR - 1, 130.0], [4 * BAR, 140.0], [12 * BAR, 100.0]],
		"the ramp after it now glides from 140 at bar 5: %s" % [_ticks(r.project)])
	_assert(_text(out).contains("13.1.000 100 BPM, ramp from 140 at 5.1.000"), "text: %s" % _text(out))


func _test_remove_first_change() -> void:
	# A first change at 1.1.000: the base tempo then holds until the next jump.
	var s := _base130()
	var tool: Object = _set_tempo_change.new()
	tool.execute({"at": 1, "bpm": 100})
	tool.execute({"at": 9, "bpm": 140})
	_assert(_ticks(s.project) == [[0, 100.0], [8 * BAR - 1, 100.0], [8 * BAR, 140.0]], "setup: %s" % [_ticks(s.project)])
	var out: Dictionary = _remove_tempo_change.new().execute({"at": 1})
	_assert(_ticks(s.project) == [[8 * BAR - 1, 130.0], [8 * BAR, 140.0]], "the base tempo holds until bar 9: %s" % [_ticks(s.project)])
	_assert(_text(out).contains("130 BPM now holds from the start until 9.1.000"), "text: %s" % _text(out))
	# Removing the last change empties the map.
	_remove_tempo_change.new().execute({"at": 9})
	_assert(s.project.tempo_map.is_empty(), "no points left: %s" % [_ticks(s.project)])


func _test_jump_ramp_round_trip() -> void:
	var s := _base130()
	var tool: Object = _set_tempo_change.new()
	tool.execute({"at": 5, "bpm": 140})
	tool.execute({"at": 9, "bpm": 90})
	tool.execute({"at": 13, "bpm": 100})
	var jumps: Array = _ticks(s.project)
	tool.execute({"at": 9, "bpm": 90, "ramp": true})
	_assert(not _ticks(s.project).has([8 * BAR - 1, 140.0]) and _ticks(s.project).has([12 * BAR - 1, 90.0]), "ramp drops only its own hold: %s" % [_ticks(s.project)])
	tool.execute({"at": 9, "bpm": 90, "ramp": false})
	_assert(_ticks(s.project) == jumps, "back to a jump restores the points: %s" % [_ticks(s.project)])
	tool.execute({"at": 5, "bpm": 140, "ramp": true})
	_assert(_ticks(s.project)[0] == [0, 130.0] and _ticks(s.project)[1] == [4 * BAR, 140.0], "a first ramp starts from the starting tempo at 1.1.000: %s" % [_ticks(s.project)])
	tool.execute({"at": 5, "bpm": 140, "ramp": false})
	_assert(_ticks(s.project)[0] == [0, 130.0] and _ticks(s.project)[1] == [4 * BAR - 1, 130.0], "back to a jump holds 130 from the 1.1.000 point: %s" % [_ticks(s.project)])
	var out: Dictionary = _remove_tempo_change.new().execute({"all": true})
	_assert(_text(out).contains("Removed all 4 tempo changes") and s.project.tempo_map.is_empty(), "all: %s" % _text(out))


## Every edit is one undo step, and undo puts back exactly the previous points.
func _test_tempo_undo_exact() -> void:
	var s := _base130()
	var set_tool: Object = _set_tempo_change.new()
	var rm_tool: Object = _remove_tempo_change.new()
	var steps: Array = [
		[set_tool, {"at": 5, "bpm": 140}], [set_tool, {"at": 9, "bpm": 90, "ramp": true}],
		[set_tool, {"at": 13, "bpm": 100}], [set_tool, {"at": 9, "bpm": 95, "ramp": false}],
		[set_tool, {"at": 5, "bpm": 160}], [rm_tool, {"at": 9}], [rm_tool, {"at": 5}],
		[set_tool, {"at": 3, "bpm": 110, "ramp": true}], [rm_tool, {"all": true}],
	]
	var history: Array = []
	for step in steps:
		var before: Array = s.project.tempo_map.to_json()
		var count: int = s.editor.history.undo_count()
		var out: Dictionary = step[0].execute(step[1])
		_assert(out.get("ok", false), "%s ok: %s" % [step[1], _text(out)])
		_assert(s.editor.history.undo_count() == count + 1, "%s is one undo step" % [step[1]])
		history.append(before)
	for i in range(history.size() - 1, -1, -1):
		s.editor.undo()
		_assert(s.project.tempo_map.to_json() == history[i], "undo of %s restores %s, got %s" % [steps[i][1], history[i], s.project.tempo_map.to_json()])


## Maps drawn by hand in the tempo lane: listed truthfully, and an edit keeps points it doesn't own.
func _test_hand_drawn_maps() -> void:
	var util: GDScript = load("res://ai/tools/TempoChangeToolUtil.gd")
	var maps: Array = [
		[[0, 100.0], [3840, 120.0], [3841, 150.0]],
		[[0, 100.0], [3840, 100.0], [3841, 150.0]],
		[[3840, 120.0], [3841, 120.0]],
		[[0, 100.0], [7680, 140.0], [11520, 90.0]],
		[[5, 90.0], [6, 100.0], [7, 90.0], [8, 100.0]],
		[[0, 100.0], [1, 100.0], [2, 120.0], [4000, 120.0], [4001, 80.0], [9000, 85.5]],
	]
	for pts in maps:
		var s := _base130()
		s.project.tempo_map.set_points(pts)
		var model: Dictionary = util.read(s.project.tempo_map)
		_assert(util.points_of(model) == pts, "reading and writing back changes nothing: %s -> %s" % [pts, util.points_of(model)])

	# Two points a tick apart with different tempos, after a ramp: the first is a real change.
	var a := _base130()
	a.project.tempo_map.set_points(maps[0])
	var rows: Array = _list_tempo.new().execute({}).data.changes.map(func(r): return "%s %s" % [r.at, r.into])
	_assert(rows == ["1.1.000 start", "2.1.000 ramp", "2.1.001 jump"], "ramp then jump a tick later: %s" % [rows])
	_set_tempo_change.new().execute({"at": "2.1.001", "bpm": 160})
	_assert(_ticks(a.project) == [[0, 100.0], [3840, 120.0], [3841, 160.0]], "the hand-drawn 120 stays: %s" % [_ticks(a.project)])

	# A point repeating the tempo before it, a tick before a different one, plays as a hold.
	var b := _base130()
	b.project.tempo_map.set_points(maps[1])
	rows = _list_tempo.new().execute({}).data.changes.map(func(r): return "%s %s" % [r.at, r.into])
	_assert(rows == ["1.1.000 start", "2.1.001 jump"], "a flat point before a jump is its hold: %s" % [rows])
	_set_tempo_change.new().execute({"at": 1, "bpm": 110})
	_assert(_ticks(b.project) == [[0, 110.0], [3840, 110.0], [3841, 150.0]], "the hold follows: %s" % [_ticks(b.project)])

	# Two equal points a tick apart: both are changes, the second steady.
	var c := _base130()
	c.project.tempo_map.set_points(maps[2])
	var listed: Dictionary = _list_tempo.new().execute({})
	rows = listed.data.changes.map(func(r): return "%s %s" % [r.at, r.into])
	_assert(rows == ["2.1.000 start", "2.1.001 steady"], "equal neighbours: %s" % [rows])
	_assert(_text(listed).contains("first change's tempo also plays before it"), "a first change with no hold plays back to the start: %s" % _text(listed))

	# Arbitrary ramps: a new jump between them keeps the other points.
	var d := _base130()
	d.project.tempo_map.set_points(maps[3])
	_set_tempo_change.new().execute({"at": 2, "bpm": 150})
	_assert(_ticks(d.project) == [[0, 100.0], [BAR - 1, 100.0], [BAR, 150.0], [7680, 140.0], [11520, 90.0]],
		"the jump holds the tempo at 1.1.000; the later ramps stay: %s" % [_ticks(d.project)])
