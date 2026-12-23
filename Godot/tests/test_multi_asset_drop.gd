# test_multi_asset_drop.gd
# Shift-dropping several Browser assets (an Array of Asset) on a timeline track lays the clips out
# back to back from the drop tick, in file name order, as one undo step (without Shift each gets its
# own track: test_timeline_file_drop.gd). Unknown file lengths start at
# the 4-beat placeholder and the group re-packs as each decode reports its length. A group needs
# free space for its layout; once placed, a re-pack that would overlap another clip, or a group
# the user edited, is left as it is.
#
# Run: godot --headless --path Godot -s tests/test_multi_asset_drop.gd -- --test
extends TestBase

const ARRANGER_SCENE := "res://arranger/Arranger.tscn"
## Loaded lazily: Editor.gd references autoloads, which only resolve after the first frame.
const EDITOR_SCRIPT := "res://editor/Editor.gd"
const SAMPLE_RATE := 48000
const TYPE_AUDIO := 0
const TYPE_DEVICE := 2
const BEAT := 960  # ticks per beat (project ppq)


func suite_name() -> String:
	return "Multi-asset drop"


func run_tests() -> void:
	_test_payload_filter()
	await _test_unknown_lengths_repack()
	await _test_undo_redo_keeps_layout()
	await _test_known_lengths_placed_at_once()
	await _test_refused_without_space()
	await _test_repack_overflow_left_as_placed()
	await _test_edited_group_stops_following()


func _rig() -> Dictionary:
	var root := Control.new()
	root.size = Vector2(1200, 600)
	get_root().add_child(root)
	var arranger: Control = load(ARRANGER_SCENE).instantiate()
	var editor: Node = load(EDITOR_SCRIPT).new()
	editor.arranger = arranger
	get_root().get_node("Sonara").editor = editor
	root.add_child(arranger)
	await process_frame
	var project: Object = load("res://data/Project.gd").new()
	project.tempo = 120.0
	var track: Object = project.create_instrument_track("A").track
	editor.project = project
	editor.project_activated.emit(project)
	await process_frame
	await process_frame
	return {"root": root, "editor": editor, "project": project, "track": track,
		"row": arranger.timeline.timeline_tracks[0]}


func _cleanup(ctx: Dictionary) -> void:
	ctx.root.free()
	ctx.editor.free()
	_known_durations().clear()
	await process_frame


## Scripts that reach autoloads are loaded at run time, once the autoloads exist.
func _drop_api() -> GDScript:
	return load("res://arranger/timeline/AssetClipDrop.gd")


func _known_durations() -> Dictionary:
	return load("res://browser/PreviewPlayer.gd")._known_durations


func _asset(file: String, type: int = TYPE_AUDIO) -> Object:
	var asset = load("res://browser/Asset.gd").new()
	asset.name = file
	asset.path = "/tmp/" + file
	asset.type = type
	return asset


func _assets(files: Array) -> Array:
	var out: Array = []
	for f in files:
		out.append(_asset(f))
	return out


## Drop `payload` at tick 0 the way the Browser hands it over; returns the new instances in order.
func _drop(ctx: Dictionary, payload: Variant) -> Array:
	var before: Array = ctx.track.clip_instances.duplicate()
	_hold_shift(payload is Array)
	ctx.row._drop_data(Vector2(0.0, 10.0), payload)
	_hold_shift(false)
	var added: Array = []
	for inst in ctx.track.clip_instances:
		if not before.has(inst):
			added.append(inst)
	added.sort_custom(func(a, b): return a.start_ticks < b.start_ticks)
	return added


func _hold_shift(pressed: bool) -> void:
	var event := InputEventKey.new()
	event.keycode = KEY_SHIFT
	event.physical_keycode = KEY_SHIFT
	event.pressed = pressed
	Input.parse_input_event(event)
	Input.flush_buffered_events()


## Pretend the engine decoded `inst`'s file: `beats` long at 120 bpm.
func _decode(project: Object, inst: Object, beats: float) -> void:
	var clip = inst.clip
	var duration_s := beats * 0.5
	project._record_clip_request(clip.id, "req_" + clip.id)
	project._on_audiofile_decode_ready(["req_" + clip.id, "key", 2, int(duration_s * SAMPLE_RATE), SAMPLE_RATE, duration_s])


func _layout(insts: Array) -> Array:
	return insts.map(func(i): return [i.start_ticks, i.duration_ticks])


func _test_payload_filter() -> void:
	_assert(_drop_api().assets_of(_asset("a.wav")).size() == 1, "a single asset is a payload")
	_assert(_drop_api().assets_of(_assets(["a.wav", "b.wav"])).size() == 2, "an asset array is a payload")
	var mixed := _assets(["a.wav"])
	mixed.append(_asset("synth", TYPE_DEVICE))
	_assert(_drop_api().assets_of(mixed).is_empty(), "an array holding a device is not a clip drop")
	_assert(_drop_api().assets_of([]).is_empty(), "an empty array is not a clip drop")


func _test_unknown_lengths_repack() -> void:
	var ctx := await _rig()
	var p: Object = ctx.project
	var insts := _drop(ctx, _assets(["c.wav", "a.wav", "b.wav"]))
	_assert(insts.size() == 3, "three clips created (%d)" % insts.size())
	_assert(_layout(insts) == [[0, 4 * BEAT], [4 * BEAT, 4 * BEAT], [8 * BEAT, 4 * BEAT]],
		"placeholders back to back: %s" % [_layout(insts)])
	_assert(insts.map(func(i): return i.clip.audio_file_path) == ["/tmp/a.wav", "/tmp/b.wav", "/tmp/c.wav"],
		"file name order")
	_decode(p, insts[1], 6.0)
	_assert(_layout(insts) == [[0, 4 * BEAT], [4 * BEAT, 6 * BEAT], [10 * BEAT, 4 * BEAT]],
		"second clip grows, third moves after it: %s" % [_layout(insts)])
	_decode(p, insts[0], 2.0)
	_decode(p, insts[2], 3.0)
	_assert(_layout(insts) == [[0, 2 * BEAT], [2 * BEAT, 6 * BEAT], [8 * BEAT, 3 * BEAT]],
		"all at file lengths, no gaps: %s" % [_layout(insts)])
	_assert(insts[1].loop_length_ticks == 6 * BEAT, "loop length follows the file length")
	_assert(p._drop_sequences.is_empty(), "group released once every length is known")
	_assert(p._placeholder_commands.is_empty(), "group members are not single-drop placeholders")
	await _cleanup(ctx)


func _test_undo_redo_keeps_layout() -> void:
	var ctx := await _rig()
	var insts := _drop(ctx, _assets(["a.wav", "b.wav"]))
	_decode(ctx.project, insts[0], 3.0)
	_decode(ctx.project, insts[1], 5.0)
	var history = ctx.editor.history
	_assert(history.undo_count() == 1, "the group drop is one history entry (%d)" % history.undo_count())
	history.undo()
	_assert(ctx.track.clip_instances.is_empty(), "undo removes every dropped clip")
	history.redo()
	_assert(_layout(insts) == [[0, 3 * BEAT], [3 * BEAT, 5 * BEAT]] and ctx.track.clip_instances.size() == 2,
		"redo restores the re-packed layout: %s" % [_layout(insts)])
	await _cleanup(ctx)


func _test_known_lengths_placed_at_once() -> void:
	var ctx := await _rig()
	_known_durations()["/tmp/a.wav"] = 1.0  # 2 beats
	_known_durations()["/tmp/b.wav"] = 2.5  # 5 beats
	var insts := _drop(ctx, _assets(["a.wav", "b.wav"]))
	_assert(_layout(insts) == [[0, 2 * BEAT], [2 * BEAT, 5 * BEAT]], "known lengths used at once: %s" % [_layout(insts)])
	_assert(insts[0].clip.content_length_ticks == 2 * BEAT, "clip content at the known length")
	_decode(ctx.project, insts[0], 2.0)
	_decode(ctx.project, insts[1], 5.0)
	_assert(_layout(insts) == [[0, 2 * BEAT], [2 * BEAT, 5 * BEAT]], "decode confirms the layout: %s" % [_layout(insts)])
	await _cleanup(ctx)


func _test_refused_without_space() -> void:
	var ctx := await _rig()
	var p: Object = ctx.project
	ctx.track.create_clip_instance(p.create_clip("Existing", 0), 6 * BEAT, 4 * BEAT)
	var pair := _assets(["a.wav", "b.wav"])
	_hold_shift(true)
	_assert(not ctx.row._can_drop_data(Vector2(0.0, 10.0), pair), "two placeholders (8 beats) don't fit a 6-beat gap")
	_assert(_drop(ctx, pair).is_empty(), "the refused group drop creates nothing")
	_assert(ctx.editor.history.undo_count() == 0, "and records no history")
	_known_durations()["/tmp/a.wav"] = 1.0
	_known_durations()["/tmp/b.wav"] = 1.5
	_hold_shift(true)
	_assert(ctx.row._can_drop_data(Vector2(0.0, 10.0), pair), "known lengths (5 beats) fit the gap")
	_hold_shift(false)
	_assert(ctx.row._can_drop_data(Vector2(0.0, 10.0), _asset("c.wav")), "a single asset drops as before")
	var group_track: Object = p.create_group_track("G").track if p.has_method("create_group_track") else null
	if group_track:
		_assert(not _drop_api().accepts(group_track, _drop_api().assets_of(pair)), "group tracks refuse audio")
	await _cleanup(ctx)


func _test_repack_overflow_left_as_placed() -> void:
	var ctx := await _rig()
	var p: Object = ctx.project
	ctx.track.create_clip_instance(p.create_clip("Existing", 0), 9 * BEAT, 4 * BEAT)
	var insts := _drop(ctx, _assets(["a.wav", "b.wav"]))
	_assert(insts.size() == 2, "placeholders fit the 9-beat gap")
	_decode(p, insts[0], 7.0)
	_assert(_layout(insts) == [[0, 4 * BEAT], [4 * BEAT, 4 * BEAT]],
		"a re-pack that would overlap the next clip is not applied: %s" % [_layout(insts)])
	_assert(p._drop_sequences.is_empty(), "the group stops following lengths")
	await _cleanup(ctx)


func _test_edited_group_stops_following() -> void:
	var ctx := await _rig()
	var p: Object = ctx.project
	var insts := _drop(ctx, _assets(["a.wav", "b.wav"]))
	insts[1].set_position(20 * BEAT)  # the user moved the second clip
	_decode(p, insts[0], 6.0)
	_assert(insts[0].duration_ticks == 4 * BEAT and insts[1].start_ticks == 20 * BEAT,
		"an edited group is left alone: %s" % [_layout(insts)])
	_assert(p._drop_sequences.is_empty(), "and released")
	await _cleanup(ctx)
