# test_visibility_actions.gd
# Spec 065: showing and hiding tracks by their clips, and Restore Previous Visibility
# (TrackVisibility), plus the hotkey actions and Editor.run_visibility_action.
# Project, ClipInstance, HistoryUtil and TrackVisibility reference autoloads, so they are load()ed.
#
# Run: godot --headless --path Godot -s tests/test_visibility_actions.gd -- --test
extends TestBase

const BAR := 3840  # 4/4 at 960 PPQ

var _project_script: GDScript
var _tv: GDScript
var _history: GDScript
var _instance_script: GDScript

var _recorded: Array = []


func suite_name() -> String:
	return "Visibility actions"


func run_tests() -> void:
	_project_script = load("res://data/Project.gd")
	_tv = load("res://editor/track_list/TrackVisibility.gd")
	_history = load("res://history/HistoryUtil.gd")
	_instance_script = load("res://data/ClipInstance.gd")
	_test_has_clip_in()
	_test_show_content()
	_test_show_content_in_range()
	_test_show_content_at_position()
	_test_hide_without_content()
	_test_never_blank()
	_test_shared_channel()
	_test_group_with_clips_and_empty_children()
	_test_one_shot()
	_test_restore_and_swap()
	_test_restore_tracks_and_presets_changed()
	_test_restore_keeps_edits()
	_test_focus_actions_keep_the_original()
	_test_nothing_to_restore()
	_test_shift_click_and_branch()
	_test_hotkey_actions()
	_test_editor_dispatch()


## A, F{B, C}, D. A has a clip in bars 1-4, B in bars 5-8, C and D are empty.
func _fixture() -> Dictionary:
	var project = _project_script.new()
	var a: Object = project.create_instrument_track("A").track
	var f: Object = project.create_folder_track("F").track
	var b: Object = project.create_instrument_track("B").track
	var c: Object = project.create_instrument_track("C").track
	var d: Object = project.create_instrument_track("D").track
	project.place_track(f, -1, a)
	project.place_track(b, f.id, null)
	project.place_track(c, f.id, b)
	project.place_track(d, -1, f)
	_add_clip(a, 0, 4 * BAR)
	_add_clip(b, 4 * BAR, 4 * BAR)
	return {"project": project, "a": a, "f": f, "b": b, "c": c, "d": d}


func _add_clip(track: Object, start: int, duration: int) -> void:
	var instance: Object = _instance_script.new("", "")
	instance.start_ticks = start
	instance.duration_ticks = duration
	track.add_clip_instance(instance)


func _start_recording() -> void:
	_recorded.clear()
	_history.test_recorder = func(cmd) -> void: _recorded.append(cmd)


func _stop_recording() -> void:
	_history.test_recorder = Callable()


func _undo_last() -> void:
	_recorded.pop_back().undo()


func _hidden_names(f: Dictionary) -> Array:
	var names: Array = []
	for key in ["a", "f", "b", "c", "d"]:
		if f[key].hidden:
			names.append(key)
	return names


# ---------------------------------------------------------------- T-001

func _test_has_clip_in() -> void:
	var f := _fixture()
	_assert(_tv.has_clip_in(f.a, 0, BAR), "a clip inside the range counts")
	_assert(_tv.has_clip_in(f.a, 4 * BAR - 1, 5 * BAR), "a clip overlapping the start counts")
	_assert(not _tv.has_clip_in(f.a, 4 * BAR, 5 * BAR), "a clip ending at the start does not")
	_assert(not _tv.has_clip_in(f.b, 0, 4 * BAR), "a clip starting at the end does not")
	_assert(not _tv.has_clip_in(f.c, 0, 100 * BAR), "an empty track has none")


## Runs `action`, then checks what is hidden, that it was one command and that undo is exact.
func _check_action(f: Dictionary, action: Callable, expected: Array, what: String) -> void:
	var before := _hidden_names(f)
	_start_recording()
	_assert(action.call(), "%s: returns true" % what)
	_stop_recording()
	_assert(_hidden_names(f) == expected, "%s: hidden %s, expected %s" % [what, _hidden_names(f), expected])
	_assert(_recorded.size() == 1, "%s: one command (%d)" % [what, _recorded.size()])
	if _recorded.size() == 1:
		_recorded[0].undo()
		_assert(_hidden_names(f) == before, "%s: undo gives back %s" % [what, before])
		_recorded[0].do()


func _test_show_content() -> void:
	var f := _fixture()
	f.a.set_hidden(true)
	_check_action(f, func() -> bool: return _tv.show_only_with_content(f.project), ["c", "d"], "show content")
	_start_recording()
	_assert(_tv.show_only_with_content(f.project), "running it again still succeeds")
	_stop_recording()
	_assert(_recorded.is_empty(), "...and records nothing")


func _test_show_content_in_range() -> void:
	var f := _fixture()
	_check_action(f, func() -> bool: return _tv.show_only_with_content_in(f.project, 4 * BAR, 8 * BAR),
		["a", "c", "d"], "range bars 5-8")
	var g := _fixture()
	_check_action(g, func() -> bool: return _tv.show_only_with_content_in(g.project, 3 * BAR, 5 * BAR),
		["c", "d"], "range bars 4-5")


func _test_show_content_at_position() -> void:
	var f := _fixture()
	_check_action(f, func() -> bool: return _tv.show_only_with_content_at(f.project, 4 * BAR),
		["a", "c", "d"], "playhead at bar 5")


func _test_hide_without_content() -> void:
	var f := _fixture()
	f.a.set_hidden(true)
	_check_action(f, func() -> bool: return _tv.hide_without_content(f.project), ["a", "c", "d"], "hide empty")


func _test_never_blank() -> void:
	var f := _fixture()
	f.d.set_hidden(true)
	_start_recording()
	_assert(not _tv.show_only_with_content_in(f.project, 20 * BAR, 24 * BAR), "empty bars: refused")
	_assert(not _tv.show_only_with_content_at(f.project, 20 * BAR), "empty position: refused")
	f.a.set_enabled(false)
	f.f.set_enabled(false)  # disables B with it, and the folder itself
	_assert(not _tv.show_only_with_content(f.project), "only disabled tracks match: refused")
	_assert(not _tv.hide_without_content(f.project), "...for hide too")
	_stop_recording()
	_assert(_recorded.is_empty() and _hidden_names(f) == ["d"], "nothing changed, no undo step")
	f.project.set_arranger_view("show_disabled", true)
	_assert(_tv.show_only_with_content(f.project), "with Show Disabled Tracks on they count as listed")
	_assert(_hidden_names(f) == ["c", "d"], "...and are shown: %s" % [_hidden_names(f)])

	var empty = _project_script.new()
	_assert(not _tv.show_only_with_content(empty), "a project without tracks is refused")


func _test_shared_channel() -> void:
	var f := _fixture()
	f.project.route_track_to_channel(f.d, f.a.get_linked_channel())
	_assert(f.a.get_linked_channel() == f.d.get_linked_channel(), "A and D share a channel")
	_tv.show_only_with_content(f.project)
	_assert(_hidden_names(f) == ["c"], "both stay visible: %s" % [_hidden_names(f)])
	_tv.hide_without_content(f.project)
	_assert(_hidden_names(f) == ["c"], "...for hide too: %s" % [_hidden_names(f)])


func _test_group_with_clips_and_empty_children() -> void:
	var f := _fixture()
	_add_clip(f.f, 20 * BAR, BAR)
	_tv.show_only_with_content_in(f.project, 20 * BAR, 21 * BAR)
	_assert(_hidden_names(f) == ["a", "b", "c", "d"], "F's own clips don't keep its children: %s" % [_hidden_names(f)])


func _test_one_shot() -> void:
	var f := _fixture()
	_tv.show_only_with_content(f.project)
	_add_clip(f.d, 0, BAR)
	_assert(f.d.hidden, "a later clip does not show a hidden track")


# ---------------------------------------------------------------- T-002

func _test_restore_and_swap() -> void:
	var f := _fixture()
	f.d.set_hidden(true)
	_tv.show_all(f.project)
	_check_action(f, func() -> bool: return _tv.restore_previous(f.project), ["d"], "restore")
	_assert(_tv.restore_previous(f.project), "restore again")
	_assert(_hidden_names(f).is_empty(), "...switches back to all visible")


func _test_restore_tracks_and_presets_changed() -> void:
	var f := _fixture()
	var presets: VisibilityPresets = f.project.visibility_presets
	presets.add("P", [f.d.id, f.a.id])
	_tv.apply_preset(f.project, 0)
	_tv.show_all(f.project)
	_assert(_tv.restore_previous(f.project) and presets.active_index == 0, "the preset is active again")
	_assert(_hidden_names(f) == ["a", "d"], "with its tracks hidden")

	_tv.show_all(f.project)
	var e: Object = f.project.create_instrument_track("E").track
	f.project.remove_track(f.a.id)
	_assert(_tv.restore_previous(f.project), "restore after adding and deleting tracks")
	_assert(f.d.hidden and not e.hidden, "the new track is shown, the deleted one ignored")

	for change in ["rename", "delete", "move"]:
		var g := _fixture()
		var list: VisibilityPresets = g.project.visibility_presets
		list.add("P", [g.d.id])
		list.add("Q", [])
		_tv.apply_preset(g.project, 0)
		_tv.show_all(g.project)
		match change:
			"rename": list.rename(0, "Other")
			"delete": list.remove(0)
			"move": list.move(0, 1)
		_assert(_tv.restore_previous(g.project), "%s: restore" % change)
		_assert(_hidden_names(g) == ["d"] and list.active_index == -1, "%s: hidden state, no active preset" % change)


func _test_restore_keeps_edits() -> void:
	var f := _fixture()
	f.d.set_hidden(true)
	_tv.show_all(f.project)
	_add_clip(f.c, 0, BAR)
	_tv.restore_previous(f.project)
	_assert(f.c.clip_instances.size() == 1, "a later edit is not affected")


func _test_focus_actions_keep_the_original() -> void:
	var f := _fixture()
	f.d.set_hidden(true)
	_tv.show_only_with_content_at(f.project, 0)
	_tv.show_only_with_content_at(f.project, 4 * BAR)
	_tv.restore_previous(f.project)
	_assert(_hidden_names(f) == ["d"], "two focus actions, restore: %s" % [_hidden_names(f)])

	# Switching back to the focused view and focusing again still keeps the original.
	_tv.restore_previous(f.project)
	_assert(_hidden_names(f) == ["a", "c", "d"], "restore again is the focused view")
	_tv.show_only_with_content_at(f.project, 0)
	_tv.show_all(f.project)
	_tv.restore_previous(f.project)
	_assert(_hidden_names(f) == ["d"], "...and Show All as the last step: %s" % [_hidden_names(f)])

	# A hand-toggled track makes the adjusted state the one to remember.
	var g := _fixture()
	g.d.set_hidden(true)
	_tv.show_only_with_content_at(g.project, 0)
	g.c.set_hidden(false)
	var adjusted := _hidden_names(g)
	_tv.show_all(g.project)
	_tv.restore_previous(g.project)
	_assert(_hidden_names(g) == adjusted, "the adjusted state is restored: %s" % [_hidden_names(g)])


func _test_nothing_to_restore() -> void:
	var f := _fixture()
	_assert(not _tv.can_restore_previous(f.project), "a new project has nothing to restore")
	_start_recording()
	_assert(not _tv.restore_previous(f.project), "restore returns false")
	_tv.show_all(f.project)
	_assert(_recorded.is_empty() and not _tv.can_restore_previous(f.project), "a no-op remembers nothing")
	_tv.show_only_with_content(f.project)
	_undo_last()
	_stop_recording()
	_assert(not _tv.can_restore_previous(f.project), "nothing to restore after an undone action")


func _test_shift_click_and_branch() -> void:
	var f := _fixture()
	f.d.set_hidden(true)
	_tv.show_only(f.project, f.b)
	_tv.show_only(f.project, f.c)
	_tv.restore_previous(f.project)
	_assert(_hidden_names(f) == ["d"], "Shift-click twice keeps the original: %s" % [_hidden_names(f)])

	var g := _fixture()
	g.d.set_hidden(true)
	g.c.set_hidden(true)
	_tv.show_branch(g.project, g.f)
	_assert(not _tv.can_restore_previous(g.project), "showing a branch is not a set-wide change")


# ---------------------------------------------------------------- T-003

const NEW_ACTIONS: Array[String] = [
	"visibility_restore_previous", "visibility_show_content", "visibility_show_content_range",
	"visibility_show_content_playhead", "visibility_hide_empty",
]


func _test_hotkey_actions() -> void:
	var actions_script: GDScript = load("res://input/HotkeyActions.gd")
	for id in NEW_ACTIONS:
		var def: Dictionary = actions_script.get_action(id)
		_assert(not def.is_empty() and def.group == "View" and def.context == "global", "%s is a global View action" % id)
		_assert(def.get("defaults", ["?"]).is_empty(), "%s has no default chord" % id)


## The action IDs reach the matching TrackVisibility call, with the range and playhead supplied.
func _test_editor_dispatch() -> void:
	var editor: Node = load("res://editor/Editor.gd").new()
	var f := _fixture()
	editor.project = f.project
	editor.run_visibility_action("visibility_show_content")
	_assert(_hidden_names(f) == ["c", "d"], "show content: %s" % [_hidden_names(f)])
	editor.test_time_range_override = {"has": true, "start": 4 * BAR, "has_end": true, "end": 8 * BAR}
	editor.run_visibility_action("visibility_show_content_range")
	_assert(_hidden_names(f) == ["a", "c", "d"], "selected range: %s" % [_hidden_names(f)])
	editor.playhead_ticks = 0
	editor.run_visibility_action("visibility_show_content_playhead")
	_assert(_hidden_names(f) == ["f", "b", "c", "d"], "playhead: %s" % [_hidden_names(f)])
	editor.run_visibility_action("visibility_show_all")
	_assert(_hidden_names(f).is_empty(), "show all")
	editor.run_visibility_action("visibility_hide_empty")
	_assert(_hidden_names(f) == ["c", "d"], "hide empty: %s" % [_hidden_names(f)])
	editor.run_visibility_action("visibility_restore_previous")
	_assert(_hidden_names(f).is_empty(), "restore previous: %s" % [_hidden_names(f)])
	editor.free()
