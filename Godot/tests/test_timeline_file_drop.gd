# test_timeline_file_drop.gd
# Where files dropped on the arranger timeline go (TimelineDropTarget): new tracks named after the
# files in the empty area, a track per file below the hovered track, or all on one track when
# sequential (Shift). Resolving changes nothing, the preview rows match the drop, and a drop is one
# undo step.
#
# Run: godot --headless --path Godot -s tests/test_timeline_file_drop.gd -- --test
extends TestBase

const BEAT := 960  # ticks per beat (project ppq)

var _drop: GDScript
var _target: GDScript


func suite_name() -> String:
	return "Timeline file drop"


func run_tests() -> void:
	_drop = load("res://arranger/timeline/AssetClipDrop.gd")
	_target = load("res://arranger/timeline/TimelineDropTarget.gd")
	_test_file_filter_and_order()
	await _test_one_file_in_empty_area()
	await _test_device_in_empty_area()
	await _test_empty_project()
	await _test_several_files_get_tracks()
	await _test_sequential_in_empty_area()
	await _test_several_files_below_hovered_track()
	await _test_onto_hovered_track()


## Arranger with audio tracks A and B, B holding nothing.
func _rig(track_names: Array = ["A", "B"]) -> Dictionary:
	var holder := Control.new()
	holder.size = Vector2(1200, 700)
	get_root().size = Vector2i(1200, 700)
	get_root().add_child(holder)
	var arranger: Control = load("res://arranger/Arranger.tscn").instantiate()
	var editor: Node = load("res://editor/Editor.gd").new()
	editor.arranger = arranger
	editor.mixer = load("res://mixer/Mixer.tscn").instantiate()
	get_root().get_node("Sonara").editor = editor
	holder.add_child(arranger)
	holder.add_child(editor.mixer)
	editor.mixer.hide()
	await process_frame
	var project: Object = load("res://data/Project.gd").new()
	project.tempo = 120.0
	for track_name in track_names:
		project.create_audio_track(track_name)
	editor.project = project
	editor.project_activated.emit(project)
	for i in 4:
		await process_frame
	return {"holder": holder, "editor": editor, "project": project, "timeline": arranger.timeline}


func _cleanup(ctx: Dictionary) -> void:
	ctx.holder.free()
	ctx.editor.free()
	await process_frame


func _files(names: Array) -> Array:
	return _drop.from_files(PackedStringArray(names.map(func(n): return "/tmp/" + n)))


## Global point at `beat`, in the middle of track `row` or below the last track (-1).
func _point(ctx: Dictionary, beat: float, row: int = -1) -> Vector2:
	var timeline: Control = ctx.timeline
	var y := 20.0
	if row >= 0:
		y = timeline.timeline_tracks[row].get_rect().get_center().y
	elif not timeline.timeline_tracks.is_empty():
		y += timeline.timeline_tracks.back().get_rect().end.y
	return timeline.get_global_transform() * Vector2(timeline.ticks_to_pixels(int(beat * BEAT)) + 1.0, y)


func _names(project: Object) -> Array:
	return project.get_visual_track_list().map(func(t): return t.name)


func _test_file_filter_and_order() -> void:
	var assets := _files(["Take 10.wav", "notes.txt", "take 2.WAV", "Alpha.mp3", "folder"])
	_assert(assets.size() == 3, "only audio files are taken: %d" % assets.size())
	var sorted: Array = _drop.in_name_order(assets).map(func(a): return a.get_display_name())
	_assert(sorted[0] == "Alpha" and sorted[2] == "Take 10", "sorted like a file manager: %s" % [sorted])


func _test_one_file_in_empty_area() -> void:
	var ctx := await _rig()
	var p: Object = ctx.project
	var target: Object = _target.resolve(ctx.timeline, _files(["Battle_01 - BRS.wav"]), _point(ctx, 4.0), false)
	_assert(target.kind == _target.Kind.NEW_TRACKS and target.tick == 4 * BEAT, "a new track at the drop beat (%d)" % target.tick)
	_assert(_names(p) == ["A", "B"] and p.clips.is_empty(), "resolving changes nothing")
	_assert(target.preview_lanes.size() == 1 and target.preview_lanes[0].name == "Battle_01 - BRS", "one preview row, named")
	var rows_end: float = ctx.timeline.timeline_tracks.back().get_global_rect().end.y
	_assert(is_equal_approx(target.preview_lanes[0].row.position.y, rows_end), "right below the last track")

	var clips: Array = target.commit()
	_assert(_names(p) == ["A", "B", "Battle_01 - BRS"], "track named after the file: %s" % [_names(p)])
	var track: Object = p.get_visual_track_list().back()
	_assert(track.accepts_audio_clips() and track.default_clip_type() == 0, "an audio track")
	_assert(clips.size() == 1 and track.clip_instances == clips and clips[0].start_ticks == 4 * BEAT, "holding the clip")
	_assert(ctx.editor.history.undo_count() == 1, "one undo step (%d)" % ctx.editor.history.undo_count())

	# The engine reports the length: 5 s is 10 beats.
	var clip: Object = clips[0].clip
	p._record_clip_request(clip.id, "req")
	p._on_audiofile_decode_ready(["req", "key", 2, 240000, 48000, 5.0])
	ctx.editor.history.undo()
	_assert(_names(p) == ["A", "B"], "undo removes the track")
	ctx.editor.history.redo()
	track = p.get_visual_track_list().back()
	_assert(track.name == "Battle_01 - BRS" and track.clip_instances.size() == 1
			and track.clip_instances[0].duration_ticks == 10 * BEAT, "redo restores it at the file's length")
	await _cleanup(ctx)


func _test_device_in_empty_area() -> void:
	var ctx := await _rig()
	for type in ["Device", "Preset", "SFZ", "SoundFont"]:
		var asset: Object = load("res://browser/Asset.gd").new()
		asset.type = asset.TYPE[type]
		for row in [-1, 0]:
			var target: Object = _target.resolve(ctx.timeline, asset, _point(ctx, 4.0, row), false)
			_assert(not target.is_valid(), "a lone %s makes no clip or track (row %d)" % [type, row])
	await _cleanup(ctx)


func _test_empty_project() -> void:
	var ctx := await _rig([])
	ctx.timeline.drop_files(_files(["a.wav"]), _point(ctx, 0.0), false)
	_assert(_names(ctx.project) == ["a"], "works without any track: %s" % [_names(ctx.project)])
	await _cleanup(ctx)


func _test_several_files_get_tracks() -> void:
	var ctx := await _rig()
	var clips: Array = ctx.timeline.drop_files(_files(["z.wav", "x.wav", "y.wav"]), _point(ctx, 2.0), false)
	_assert(_names(ctx.project) == ["A", "B", "x", "y", "z"],
			"a track per file, in name order: %s" % [_names(ctx.project)])
	_assert(clips.size() == 3 and clips.all(func(c): return c.start_ticks == 2 * BEAT), "all at the drop beat")
	_assert(ctx.editor.history.undo_count() == 1, "one undo step")
	ctx.editor.history.undo()
	_assert(_names(ctx.project) == ["A", "B"], "undo removes them all")
	await _cleanup(ctx)


func _test_sequential_in_empty_area() -> void:
	var ctx := await _rig()
	var clips: Array = ctx.timeline.drop_files(_files(["y.wav", "x.wav"]), _point(ctx, 0.0), true)
	_assert(_names(ctx.project) == ["A", "B", "x"], "one track, named after the first file: %s" % [_names(ctx.project)])
	_assert(clips.map(func(c): return [c.clip.name, c.start_ticks]) == [["x", 0], ["y", 4 * BEAT]],
			"clips back to back in name order")
	await _cleanup(ctx)


func _test_several_files_below_hovered_track() -> void:
	var ctx := await _rig()
	var files := _files(["x.wav", "y.wav"])
	var target: Object = _target.resolve(ctx.timeline, files, _point(ctx, 0.0, 0), false)
	_assert(target.insert_line.has_area(), "the preview is an insert line")
	target.commit()
	_assert(_names(ctx.project) == ["A", "x", "y", "B"], "inserted below the hovered track: %s" % [_names(ctx.project)])
	ctx.editor.history.undo()
	_assert(_names(ctx.project) == ["A", "B"], "undo restores the order")
	await _cleanup(ctx)


func _test_onto_hovered_track() -> void:
	var ctx := await _rig()
	var track: Object = ctx.project.get_visual_track_list()[1]
	ctx.timeline.drop_files(_files(["x.wav"]), _point(ctx, 1.0, 1), false)
	ctx.timeline.drop_files(_files(["y.wav", "z.wav"]), _point(ctx, 8.0, 1), true)
	_assert(_names(ctx.project) == ["A", "B"], "no new tracks")
	_assert(track.clip_instances.map(func(c): return c.start_ticks) == [BEAT, 8 * BEAT, 12 * BEAT], "clips on the hovered track")
	await _cleanup(ctx)
