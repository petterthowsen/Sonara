# test_slice_dialog.gd
# Spec 060, shallow UI checks: the clip menu's Slice… entry (REQ-001), the dialog's modes
# (REQ-002), piece count and Apply state (REQ-003, REQ-011), Apply as one step and the remembered
# settings (REQ-008, REQ-012). Detection itself is covered by test_audio_slicer / test_clip_slice.
#
# Scripts that reference autoloads are loaded at run time rather than named as global classes.
# Run: godot --headless --path Godot -s tests/test_slice_dialog.gd -- --test
extends TestBase

const CLIP_AUDIO := 0  # Clip.ClipType.AUDIO
const CLIP_MIDI := 1   # Clip.ClipType.MIDI
const RATE := 48000
const BLOCK := 64

var _project_script: GDScript
var _track_script: GDScript
var _instance_script: GDScript
var _waveform_script: GDScript
var _writer: GDScript
var _recorded: Array = []
var _dir := ""


func suite_name() -> String:
	return "Slice dialog"


func run_tests() -> void:
	_project_script = load("res://data/Project.gd")
	_track_script = load("res://data/Track.gd")
	_instance_script = load("res://data/ClipInstance.gd")
	_waveform_script = load("res://support/waveform/WaveformData.gd")
	_writer = load("res://tests/fixtures/PeakFileWriter.gd")
	var util: GDScript = load("res://history/HistoryUtil.gd")
	util.test_recorder = func(cmd) -> void: _recorded.append(cmd)
	_dir = OS.get_cache_dir().path_join("sonara_test_slice_dialog")
	DirAccess.make_dir_recursive_absolute(_dir)

	await _test_menu_entry()
	await _test_modes_and_count()
	await _test_no_cut_disables_apply()
	await _test_too_many_pieces()
	await _test_apply_and_remembered_settings()
	await _test_worker_detection()
	_test_timeline_selects_pieces()

	util.test_recorder = Callable()
	get_root().get_node("Sonara").set_config("slice_dialog", {})
	for f in DirAccess.get_files_at(_dir):
		DirAccess.remove_absolute(_dir.path_join(f))
	DirAccess.remove_absolute(_dir)


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

## A loaded WaveformData for per-block amplitudes `amps` (one channel).
func _data(name: String, amps: PackedFloat32Array) -> Object:
	var path := _dir.path_join(name + ".swp")
	_writer.write(path, [_writer.blocks_from_amps(amps)], RATE)
	var data: Object = _waveform_script.new()
	data.load_file(path)
	return data


func _amps(seconds: float, level: Callable) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(roundi(seconds * RATE / BLOCK))
	for i in out.size():
		out[i] = level.call(float(i * BLOCK) / RATE, i)
	return out


## Two bursts in 2 s: A at 0.5 (-6 dBFS), B at 0.05 (-26 dBFS).
func _two_bursts() -> PackedFloat32Array:
	return _amps(2.0, func(t: float, _i: int) -> float:
		if t >= 0.25 and t < 0.45:
			return 0.5
		if t >= 1.25 and t < 1.45:
			return 0.05
		return 0.0)


## An audio instance of `data` (whole file at 25 frames per tick) on a fresh track.
func _instance(project: Object, data: Object, looped: bool = false) -> Object:
	var track: Object = _track_script.new(2)
	var clip: Object = project.create_clip("Audio", CLIP_AUDIO)
	var ticks := roundi(float(data.frames) / 25.0)
	clip.content_length_ticks = ticks
	clip.recorded_bpm = 120.0
	clip.audio_source.data = data
	project.add_clip(clip)
	var inst: Object = track.create_clip_instance(clip, 0, ticks)
	if looped:
		inst.set_loop(true, 0, ticks)
	return inst


func _typed(instances: Array) -> Array:
	return Array(instances, TYPE_OBJECT, &"RefCounted", _instance_script)


func _dialog() -> Object:
	var dialog: Object = (load("res://arranger/slice/SliceDialog.tscn") as PackedScene).instantiate()
	dialog.synchronous = true
	root.add_child(dialog)
	await process_frame
	return dialog


# ---------------------------------------------------------------------------
# Tests
# ---------------------------------------------------------------------------

func _test_menu_entry() -> void:
	var menu = (load("res://arranger/timeline/ClipContextMenu.tscn") as PackedScene).instantiate()
	root.add_child(menu)
	await process_frame
	var project: Object = _project_script.new()
	var midi: Object = _instance_script.new()
	midi.clip = project.create_clip("m", CLIP_MIDI)
	menu.bind_to_instances(_typed([midi]))
	_assert(not menu.slice.visible, "Slice… is hidden for a MIDI selection")
	var audio := _instance(project, _data("menu", _two_bursts()))
	menu.bind_to_instances(_typed([audio]))
	_assert(menu.slice.visible and not menu.slice.disabled, "Slice… is shown and enabled for an audio selection")
	var looped := _instance(project, _data("menu_looped", _two_bursts()), true)
	menu.bind_to_instances(_typed([looped]))
	_assert(menu.slice.visible and menu.slice.disabled, "Slice… is disabled when the only audio instance is looped")
	var got: Array = []
	menu.slice_requested.connect(func(instances): got.append(instances))
	menu.bind_to_instances(_typed([audio, looped]))
	_assert(not menu.slice.disabled, "one sliceable instance is enough")
	menu._on_slice_pressed()
	_assert(got.size() == 1 and got[0].size() == 2, "Slice… requests the dialog for the selection")
	menu.queue_free()
	await process_frame


func _test_modes_and_count() -> void:
	var project: Object = _project_script.new()
	var inst := _instance(project, _data("modes", _two_bursts()))
	var looped := _instance(project, _data("modes_looped", _two_bursts()), true)
	var dialog: Object = await _dialog()
	dialog.open_for(_typed([inst, looped]), project)
	_assert(dialog.targets.size() == 1 and dialog.skipped == 1, "the looped instance is skipped")
	_assert(dialog.mode_control.selected == 0 and dialog.strip_settings.visible
			and not dialog.transient_settings.visible, "Strip silence shows its own settings")
	_assert(dialog.summary.text.begins_with("2 pieces from 1 clip.") and dialog.summary.text.contains("1 skipped"),
			"two pieces, one skipped: %s" % dialog.summary.text)
	_assert(not dialog.get_ok_button().disabled, "Apply is enabled")
	_assert(dialog.markers.cuts.size() == 4 and dialog.markers.dimmed.size() == 3,
			"the preview has a marker at each cut and the removed parts dimmed: %d / %d"
			% [dialog.markers.cuts.size(), dialog.markers.dimmed.size()])
	dialog.threshold.value = -20.0
	_assert(dialog.summary.text.begins_with("1 piece from 1 clip."),
			"a higher threshold drops the quiet burst: %s" % dialog.summary.text)
	dialog.mode_control.selected = 1
	_assert(dialog.transient_settings.visible and not dialog.strip_settings.visible,
			"Split at transients shows its own settings")
	_assert(dialog.summary.text.begins_with("3 pieces"),
			"transients cut at each burst: %s" % dialog.summary.text)
	dialog.queue_free()
	await process_frame


func _test_no_cut_disables_apply() -> void:
	var project: Object = _project_script.new()
	var steady := _instance(project, _data("steady", _amps(1.0, func(_t, _i): return 0.3)))
	var dialog: Object = await _dialog()
	dialog.open_for(_typed([steady]), project)
	_assert(dialog.get_ok_button().disabled, "a clip without silence disables Apply in Strip silence mode")
	_assert(dialog.summary.text.begins_with("No cuts"), "and says so: %s" % dialog.summary.text)
	dialog.queue_free()
	await process_frame


func _test_too_many_pieces() -> void:
	var project: Object = _project_script.new()
	# 4 blocks of sound, 4 of silence, for 12 s: about 1100 parts with tiny settings.
	var dense := _instance(project, _data("dense", _amps(12.0, func(_t, i): return 0.5 if (i / 4) % 2 == 0 else 0.0)))
	var dialog: Object = await _dialog()
	dialog.open_for(_typed([dense]), project)
	dialog.set_settings({"min_silence_ms": 1.0, "min_sound_ms": 1.0, "pre_roll_ms": 0.0, "release_ms": 0.0})
	dialog.threshold.value = -40.0
	_assert(dialog.get_ok_button().disabled, "more than 1000 pieces disables Apply")
	_assert(dialog.summary.text.contains("too many"), "and asks for less sensitive settings: %s" % dialog.summary.text)
	dialog.queue_free()
	await process_frame


func _test_apply_and_remembered_settings() -> void:
	var project: Object = _project_script.new()
	var inst := _instance(project, _data("apply", _two_bursts()))
	var track: Object = inst.track
	var dialog: Object = await _dialog()
	var got: Array = []
	dialog.applied.connect(func(pieces): got.append(pieces))
	dialog.open_for(_typed([inst]), project)
	dialog.threshold.value = -30.0
	_recorded.clear()
	dialog.apply()
	_assert(_recorded.size() == 1, "Apply records one undo step")
	_assert(track.clip_instances.size() == 2 and not track.clip_instances.has(inst), "the instance became two pieces")
	_assert(got.size() == 1 and got[0].size() == 2, "applied reports the pieces")
	_recorded[0].undo()
	_assert(track.clip_instances.size() == 1 and track.clip_instances[0] == inst, "undo restores the instance")
	dialog.queue_free()
	await process_frame
	var again: Object = await _dialog()
	again.open_for(_typed([inst]), project)
	_assert(again.threshold.value == -30.0, "the dialog reopens with Threshold -30: %s" % again.threshold.value)
	again.queue_free()
	await process_frame


## The real path: envelopes and detection on the worker pool, a setting change debounced.
func _test_worker_detection() -> void:
	var project: Object = _project_script.new()
	var inst := _instance(project, _data("worker", _two_bursts()))
	var dialog: Object = await _dialog()
	dialog.synchronous = false
	get_root().get_node("Sonara").set_config("slice_dialog", {})
	dialog.open_for(_typed([inst]), project)
	_assert(dialog.get_ok_button().disabled, "Apply waits for the analysis")
	for i in 200:
		if dialog.is_ready():
			break
		await process_frame
	_assert(dialog.is_ready() and dialog.summary.text.begins_with("2 pieces"),
			"the worker result arrives: %s" % dialog.summary.text)
	dialog.threshold.value = -20.0
	_assert(not dialog.is_ready(), "a setting change waits for the debounce")
	for i in 200:
		if dialog.is_ready():
			break
		await process_frame
	_assert(dialog.summary.text.begins_with("1 piece"), "the debounced result arrives: %s" % dialog.summary.text)
	dialog.hide()
	dialog.queue_free()
	await process_frame


func _test_timeline_selects_pieces() -> void:
	var timeline: Object = load("res://arranger/timeline/Timeline.gd").new()
	var project: Object = _project_script.new()
	var a := _instance(project, _data("timeline_a", _two_bursts()))
	var b := _instance(project, _data("timeline_b", _two_bursts()))
	timeline._on_slice_applied(_typed([a, b]))
	var selected: Array = timeline.get_selected_clip_instances()
	_assert(selected.size() == 2 and selected.has(a) and selected.has(b), "the Timeline selects the pieces")
	timeline.free()
