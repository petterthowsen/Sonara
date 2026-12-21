# test_clip_split.gd
# Spec 059: Split at Playhead. ClipSplitActions targets and split (audio, MIDI, looped, reversed,
# no snapping), cut edges losing their fades through ClipRangeActions.trim_end (split, range
# clear, undo), and shallowly the Timeline: split_at_playhead selects the pieces, a click on a clip
# places the playhead while stopped, and the hotkey action exists.
#
# Scripts that reference autoloads are loaded at run time rather than named as global classes.
# Run: godot --headless --path Godot -s tests/test_clip_split.gd -- --test
extends TestBase

const CLIP_AUDIO := 0  # Clip.ClipType.AUDIO
const CLIP_MIDI := 1   # Clip.ClipType.MIDI

var _project_script: GDScript
var _track_script: GDScript
var _instance_script: GDScript
var _split: GDScript
var _range: GDScript
var _recorded: Array = []
var _editor_stub: Object = null


func suite_name() -> String:
	return "Clip split"


func run_tests() -> void:
	_project_script = load("res://data/Project.gd")
	_track_script = load("res://data/Track.gd")
	_instance_script = load("res://data/ClipInstance.gd")
	_split = load("res://history/ClipSplitActions.gd")
	_range = load("res://history/ClipRangeActions.gd")
	var util: GDScript = load("res://history/HistoryUtil.gd")
	util.test_recorder = func(cmd) -> void: _recorded.append(cmd)
	_test_split_selected_under_playhead()
	_test_falls_back_to_selected_tracks()
	_test_edge_and_outside_do_nothing()
	_test_matches_context_menu_split()
	_test_no_snapping()
	_test_pieces_resplit()
	_test_cut_edges_have_no_fade()
	_test_trim_end_undo_order()
	_test_timeline_split_at_playhead()
	_test_click_places_playhead()
	_test_hotkey_registered()
	util.test_recorder = Callable()
	if _editor_stub != null:
		get_root().get_node("Sonara").editor = null
		_editor_stub.free()


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

func _typed(instances: Array) -> Array:
	return Array(instances, TYPE_OBJECT, &"RefCounted", _instance_script)


func _typed_tracks(tracks: Array) -> Array:
	return Array(tracks, TYPE_OBJECT, &"RefCounted", _track_script)


func _clip(project: Object, type: int, length: int = 3840) -> Object:
	var clip: Object = project.create_clip("C", type)
	clip.content_length_ticks = length
	project.add_clip(clip)
	return clip


func _instance(project: Object, track: Object, type: int, start: int = 0, duration: int = 3840) -> Object:
	return track.create_clip_instance(_clip(project, type, duration), start, duration)


## Split `instances` at `tick` and record the commands as one step, the way Timeline does.
func _do_split(instances: Array, tick: int) -> Dictionary:
	var result: Dictionary = _split.split(_typed(instances), tick)
	_recorded.clear()
	load("res://history/HistoryUtil.gd").record_many("Split Clip", result["cmds"])
	return result


func _spans(track: Object) -> Array:
	var out: Array = []
	for inst in track.clip_instances:
		out.append([inst.start_ticks, inst.get_end_ticks()])
	out.sort()
	return out


func _sorted(track: Object) -> Array:
	var out: Array = track.clip_instances.duplicate()
	out.sort_custom(func(a, b): return a.start_ticks < b.start_ticks)
	return out


# ---------------------------------------------------------------------------
# Model
# ---------------------------------------------------------------------------

func _test_split_selected_under_playhead() -> void:
	var project: Object = _project_script.new()
	var track: Object = _track_script.new(2)
	var inst: Object = _instance(project, track, CLIP_AUDIO)
	var targets: Array = _split.targets(_typed([inst]), _typed_tracks([]), 960)
	_assert(targets == [inst], "the selected clip under the playhead is the target")
	var result := _do_split(targets, 960)
	_assert(_spans(track) == [[0, 960], [960, 3840]], "split into 0-960 and 960-3840: %s" % [_spans(track)])
	var pieces: Array = _sorted(track)
	_assert(pieces[0].clip == pieces[1].clip, "both pieces play the same clip")
	_assert(pieces[1].clip_offset == pieces[0].clip_offset + 960, "the right piece's offset is 960 ticks larger")
	_assert(result["pieces"].size() == 2 and result["pieces"].has(pieces[0]) and result["pieces"].has(pieces[1]),
			"split returns both pieces")
	_assert(_recorded.size() == 1, "one undo step")
	_recorded[0].undo()
	_assert(_spans(track) == [[0, 3840]] and track.clip_instances[0] == inst, "undo restores the single instance")
	_recorded[0].do()
	_assert(_spans(track) == [[0, 960], [960, 3840]], "redo splits again")


func _test_falls_back_to_selected_tracks() -> void:
	var project: Object = _project_script.new()
	var selected_track: Object = _track_script.new(2)
	var other_track: Object = _track_script.new(3)
	var a: Object = _instance(project, selected_track, CLIP_AUDIO)
	var b: Object = _instance(project, other_track, CLIP_AUDIO)
	var c: Object = _instance(project, selected_track, CLIP_AUDIO, 3840, 960)
	var targets: Array = _split.targets(_typed([c]), _typed_tracks([selected_track]), 960)
	_assert(targets == [a], "nothing selected under the playhead: the clip under it on the selected track: %s" % [targets])
	_assert(not targets.has(b), "a clip on an unselected track is never a target")
	targets = _split.targets(_typed([]), _typed_tracks([selected_track, other_track]), 960)
	_assert(targets.size() == 2 and targets.has(a) and targets.has(b), "every selected track takes part")


func _test_edge_and_outside_do_nothing() -> void:
	var project: Object = _project_script.new()
	var track: Object = _track_script.new(2)
	var inst: Object = _instance(project, track, CLIP_AUDIO, 960, 960)
	for tick in [960, 1920, 0, 5000]:
		var targets: Array = _split.targets(_typed([inst]), _typed_tracks([track]), tick)
		_assert(targets.is_empty(), "no target at tick %d (edge or outside)" % tick)
		var result := _do_split([inst], tick)
		_assert(result["cmds"].is_empty() and _recorded.is_empty(), "no undo step at tick %d" % tick)
	_assert(_spans(track) == [[960, 1920]], "the clip is untouched")


func _test_matches_context_menu_split() -> void:
	var project: Object = _project_script.new()
	var track: Object = _track_script.new(2)
	# Looped MIDI: 3840 ticks of a 960-tick loop. The tail starts inside the loop.
	var midi: Object = _instance(project, track, CLIP_MIDI, 0, 3840)
	midi.set_loop(true, 0, 960)
	_do_split([midi], 1500)
	var pieces: Array = _sorted(track)
	_assert(pieces.size() == 2 and pieces[0] == midi and midi.duration_ticks == 1500, "looped head ends at the cut")
	var tail: Object = pieces[1]
	_assert(tail.start_ticks == 1500 and tail.duration_ticks == 2340, "looped tail spans the rest")
	_assert(tail.clip_offset == 540, "looped tail offset wraps into the loop: %d" % tail.clip_offset)
	_assert(tail.loop_enabled and tail.loop_start_ticks == 0 and tail.loop_length_ticks == 960, "tail keeps the loop")

	# Reversed audio keeps the reverse flag and the plain offset arithmetic.
	var track2: Object = _track_script.new(3)
	var audio: Object = _instance(project, track2, CLIP_AUDIO, 960, 3840)
	audio.set_reverse_enabled(true)
	audio.set_gain_offset(-6.0)
	_do_split([audio], 2000)
	pieces = _sorted(track2)
	_assert(pieces.size() == 2 and pieces[0].duration_ticks == 1040, "reversed head ends at the cut")
	_assert(pieces[1].start_ticks == 2000 and pieces[1].clip_offset == 1040 and pieces[1].duration_ticks == 2800,
			"reversed tail: start 2000, offset 1040, length 2800")
	_assert(pieces[1].reverse_enabled and pieces[1].gain_offset == -6.0, "the tail keeps reverse and gain")


func _test_no_snapping() -> void:
	var project: Object = _project_script.new()
	var track: Object = _track_script.new(2)
	var inst: Object = _instance(project, track, CLIP_AUDIO)
	_do_split(_split.targets(_typed([inst]), _typed_tracks([]), 1001), 1001)
	_assert(_spans(track) == [[0, 1001], [1001, 3840]], "the cut is at 1001, not on the grid")


func _test_pieces_resplit() -> void:
	var project: Object = _project_script.new()
	var track: Object = _track_script.new(2)
	var inst: Object = _instance(project, track, CLIP_AUDIO)
	var result := _do_split([inst], 960)
	var selection: Array = result["pieces"]
	_assert(selection.size() == 2, "both pieces are the new selection")
	var targets: Array = _split.targets(_typed(selection), _typed_tracks([]), 2000)
	_assert(targets.size() == 1 and targets[0].start_ticks == 960, "the playhead in the right piece targets it")
	_do_split(targets, 2000)
	_assert(_spans(track) == [[0, 960], [960, 2000], [2000, 3840]], "a second split gives three instances")


func _test_cut_edges_have_no_fade() -> void:
	var project: Object = _project_script.new()
	var track: Object = _track_script.new(2)
	var inst: Object = _instance(project, track, CLIP_AUDIO)
	inst.set_fades(100, 200)
	_do_split([inst], 1920)
	var pieces: Array = _sorted(track)
	_assert(pieces[0].get_fades() == [100, 0], "left piece keeps its fade-in, loses the fade-out: %s" % [pieces[0].get_fades()])
	_assert(pieces[1].get_fades() == [0, 200], "right piece has no fade-in, keeps the fade-out: %s" % [pieces[1].get_fades()])
	_recorded[0].undo()
	_assert(inst.get_fades() == [100, 200] and inst.duration_ticks == 3840, "undo restores (100, 200)")

	# Range clear through the middle.
	var track2: Object = _track_script.new(3)
	var b: Object = _instance(project, track2, CLIP_AUDIO)
	b.set_fades(100, 200)
	var cmds: Array = _range.clear(track2, 1000, 2000)
	pieces = _sorted(track2)
	_assert(_spans(track2) == [[0, 1000], [2000, 3840]], "range clear leaves two pieces")
	_assert(pieces[0].get_fades() == [100, 0] and pieces[1].get_fades() == [0, 200],
			"range clear: no fade on either cut edge: %s %s" % [pieces[0].get_fades(), pieces[1].get_fades()])
	for i in range(cmds.size() - 1, -1, -1):
		cmds[i].undo()
	_assert(_spans(track2) == [[0, 3840]] and b.get_fades() == [100, 200], "undo of the clear restores the fades")


func _test_trim_end_undo_order() -> void:
	var project: Object = _project_script.new()
	var track: Object = _track_script.new(2)
	var inst: Object = _instance(project, track, CLIP_AUDIO)
	inst.set_fades(1500, 200)
	_do_split([inst], 1000)
	_assert(inst.get_fades() == [1000, 0], "a fade-in longer than the head is limited to it: %s" % [inst.get_fades()])
	_recorded[0].undo()
	_assert(inst.get_fades() == [1500, 200], "undo restores the full fade-in (length restored first): %s" % [inst.get_fades()])
	var plain: Object = _instance(project, track, CLIP_AUDIO, 5000, 960)
	var cmds: Array = _range.trim_end(plain, 5480, "Trim Clip")
	_assert(cmds.size() == 1 and plain.duration_ticks == 480, "no fades: trim_end is only the transform")


# ---------------------------------------------------------------------------
# Timeline (shallow)
# ---------------------------------------------------------------------------

func _editor() -> Object:
	if _editor_stub == null:
		# Editor.gd references autoloads, so it is only instantiated after the first frame; kept
		# out of the tree so its scene-bound _ready never runs.
		_editor_stub = load("res://editor/Editor.gd").new()
		_editor_stub.project = _project_script.new()
		get_root().get_node("Sonara").editor = _editor_stub
	return _editor_stub


func _test_timeline_split_at_playhead() -> void:
	var editor: Object = _editor()
	var timeline: Object = load("res://arranger/timeline/Timeline.gd").new()
	timeline.project = editor.project
	var track: Object = _track_script.new(2)
	var inst: Object = _instance(editor.project, track, CLIP_AUDIO)
	timeline.clip_selection_manager.select_instances(_typed([inst]))
	editor.playhead_ticks = 960
	_recorded.clear()
	_assert(timeline.split_at_playhead(), "split_at_playhead splits the selected clip")
	_assert(_recorded.size() == 1, "one undo step")
	var selected: Array = timeline.get_selected_clip_instances()
	_assert(selected.size() == 2, "both pieces are selected: %d" % selected.size())
	editor.playhead_ticks = 2000
	_assert(timeline.split_at_playhead(), "a second split in the right piece needs no new selection")
	_assert(_spans(track) == [[0, 960], [960, 2000], [2000, 3840]], "three instances: %s" % [_spans(track)])
	editor.playhead_ticks = 960
	timeline.clip_selection_manager.select_instances(_typed([]))
	editor.selected_tracks.clear()
	_recorded.clear()
	_assert(not timeline.split_at_playhead() and _recorded.is_empty(), "nothing to split records nothing")
	timeline.free()


func _test_click_places_playhead() -> void:
	var editor: Object = _editor()
	var timeline: Object = load("res://arranger/timeline/Timeline.gd").new()
	var gh: Object = load("res://components/GridHelper.gd").new()
	gh.min_line_spacing = 10.0
	gh.pixels_per_beat = 20.0  # beats 20 px apart, half beats too close: the grid is 1/4
	timeline.grid_helper = gh
	var x: float = gh.ticks_to_pixels(1000)
	editor.is_playing = false
	editor.playhead_ticks = 0
	_assert(timeline.place_playhead_from_click(x) and editor.playhead_ticks == 960,
			"a click at tick 1000 places the playhead on 960 while stopped: %d" % editor.playhead_ticks)
	editor.is_playing = true
	editor.playhead_ticks = 0
	_assert(not timeline.place_playhead_from_click(x) and editor.playhead_ticks == 0, "a click while playing only selects")
	editor.is_playing = false
	var ui: Object = load("res://arranger/timeline/clip/TimelineClip.tscn").instantiate()
	timeline.register_clip_ui(ui)
	_assert(ui.exclusive_click_requested.is_connected(timeline._on_clip_exclusive_click_requested),
			"the timeline listens to plain clicks on its clips")
	timeline.unregister_clip_ui(ui)
	_assert(not ui.exclusive_click_requested.is_connected(timeline._on_clip_exclusive_click_requested),
			"and stops listening when the clip goes")
	ui.free()
	timeline.free()


func _test_hotkey_registered() -> void:
	var action := HotkeyActions.get_action("arranger_split_at_playhead")
	_assert(not action.is_empty() and action.context == "arranger" and action.defaults == ["S"],
			"Split at playhead is an arranger action with default S")
	var hotkeys: Node = get_root().get_node("Hotkeys")
	var ev := InputEventKey.new()
	ev.keycode = KEY_S
	ev.pressed = true
	_assert(hotkeys.pressed(ev, "arranger_split_at_playhead"), "S presses Split at playhead")
