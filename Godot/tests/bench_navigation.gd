# bench_navigation.gd
# Scroll and zoom frames of the arranger and the clip editor (track mode, every track shown) over
# a real project file, with the draw calls and render time headless runs can't see. Not a
# test_*.gd script, so tests/run_all.sh skips it. Opens a window for about 20 s; it only reads
# the project file.
#
# Run: bin/godot --path Godot -s tests/bench_navigation.gd -- --test --project=/path/to/x.sonara [--only=arr|clip]
# Only the BENCH lines matter: ... 2>&1 | grep BENCH
extends TestBase

const FRAMES := 60

var _path := ""
var _only := ""
var _perf: Node


func suite_name() -> String:
	return "Navigation benchmark"


func run_tests() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--project="):
			_path = arg.get_slice("=", 1)
		elif arg.begins_with("--only="):
			_only = arg.get_slice("=", 1)
	if _path.is_empty():
		_assert(false, "pass --project=<file.sonara>")
		return
	OS.low_processor_usage_mode = false
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_NO_FOCUS, true)
	get_root().size = Vector2i(1600, 900)
	_perf = get_root().get_node("PerfRecorder")
	var data: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(_path))
	var project: Object = load("res://data/Project.gd").from_json(data)
	if _only != "clip":
		await _bench_arranger(project)
	if _only != "arr":
		await _bench_clip_editor(project)


func _bench_arranger(project: Object) -> void:
	var arranger: Control = load("res://arranger/Arranger.tscn").instantiate()
	var editor: Node = load("res://editor/Editor.gd").new()
	editor.arranger = arranger
	get_root().get_node("Sonara").editor = editor
	get_root().add_child(arranger)
	arranger.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	await process_frame
	editor.project = project
	editor.project_activated.emit(project)
	for i in 20:
		await process_frame
	await _measure("arr idle", func(_i): pass)
	await _measure("arr h-scroll", func(i): arranger.target_scroll_horizontal = i * 25)
	await _measure("arr v-scroll", func(i): arranger.target_scroll_vertical = i * 15)
	arranger.target_scroll_vertical = 0
	arranger.target_scroll_horizontal = 0
	await _measure("arr h-zoom", func(i):
		if i % 3 == 0:
			arranger._zoom_horizontally(i >= FRAMES / 2, 600.0))
	await _measure("arr v-zoom", func(i):
		if i % 3 == 0:
			arranger._zoom_tracks_vertically(i < FRAMES / 2))
	arranger.visible = false


func _bench_clip_editor(project: Object) -> void:
	var clip_editor: Control = load("res://clip_editor/ClipEditor.tscn").instantiate()
	get_root().add_child(clip_editor)
	clip_editor.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	await process_frame
	var midi: Object = clip_editor.midi_editor
	# Untyped until here: data classes reference autoloads, which only resolve after the first frame.
	var tracks := Array([], TYPE_OBJECT, &"RefCounted", load("res://data/Track.gd"))
	var focus: Object = null
	var most := -1
	for t in project.tracks:
		var notes := 0
		for ci in t.clip_instances:
			if ci.clip and not ci.clip.midi_notes.is_empty():
				notes += ci.clip.midi_notes.size()
		if notes > 0:
			tracks.append(t)
			if notes > most:
				most = notes
				focus = t
	print("BENCH clip editor: %d tracks with notes, %d in the focus track" % [tracks.size(), most])
	midi.set_track_views(tracks, focus.clip_instances)
	midi.editable_tracks = tracks
	midi.focus_track = focus
	for i in 20:
		await process_frame
	await _measure("clip idle", func(_i): pass)
	await _measure("clip h-scroll", func(i): midi.target_scroll_horizontal = i * 25.0)
	await _measure("clip v-scroll", func(i): midi.target_scroll_vertical = i * 15.0)
	await _measure("clip h-zoom", func(i):
		midi.set_horizontal_zoom(midi.grid_helper.pixels_per_beat * (1.0 / 1.04 if i < FRAMES / 2 else 1.04)))


func _measure(label: String, step: Callable) -> void:
	_perf.start()
	for i in FRAMES:
		step.call(i)
		await process_frame
	_perf.stop()
	var s: Dictionary = _perf._series
	var frame: Array = _perf._stats(s["frame"])
	print("BENCH %-14s frame p50 %6.2f p95 %6.2f | mean scripts %5.2f deferred %5.2f render %5.2f gpu %5.2f | draws %5.0f objs %6.0f nodes %6.0f" % [
		label, frame[1], frame[2], _perf._mean(s["scripts"]), _perf._mean(s["deferred"]),
		_perf._mean(s["render"]), _perf._mean(s["render_gpu"]), _perf._mean(s["draw_calls"]),
		_perf._mean(s["objects"]), _perf._mean(s["nodes"])])
	var names: Array = _perf._scope_series.keys()
	names.sort_custom(func(a, b): return _perf._mean(_perf._scope_series[a]["ms"]) > _perf._mean(_perf._scope_series[b]["ms"]))
	var parts: PackedStringArray = []
	for name in names.slice(0, 6):
		parts.append("%s %.2f" % [name, _perf._mean(_perf._scope_series[name]["ms"])])
	if not parts.is_empty():
		print("BENCH     ", ", ".join(parts))
