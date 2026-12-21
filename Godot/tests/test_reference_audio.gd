# test_reference_audio.gd
# Spec 062 reference audio behind the notes: ReferenceAudioLayer.layout in clip and track mode
# (REQ-013), the layer following a moved instance and a removed track (REQ-014), the picker's
# contents (REQ-012), and clicks over the waveform still reaching the note editor (REQ-013).
# Also the layer as the audio view's track mode uses it (REQ-016): several instances with loop
# repeats, and views placed in view coordinates.
#
# Scripts that reference autoloads are loaded at run time rather than named as global classes.
# Run: godot --headless --path Godot -s tests/test_reference_audio.gd -- --test
extends TestBase

const CLIP_AUDIO := 0  # Clip.ClipType.AUDIO
const RATE := 48000

var _project_script: GDScript
var _instance_script: GDScript
var _layer_script: GDScript
var _writer: GDScript
var _dir := ""


func suite_name() -> String:
	return "Reference audio"


func run_tests() -> void:
	_project_script = load("res://data/Project.gd")
	_instance_script = load("res://data/ClipInstance.gd")
	_layer_script = load("res://clip_editor/audio/ReferenceAudioLayer.gd")
	_writer = load("res://tests/fixtures/PeakFileWriter.gd")
	_dir = OS.get_cache_dir().path_join("sonara_test_reference_audio")
	DirAccess.make_dir_recursive_absolute(_dir)

	_test_layout_clip_and_track_mode()
	_test_layout_several_instances_with_repeats()
	await _test_viewport_space_places_near_views()
	await _test_layer_follows_moved_instance()
	await _test_picker_and_track_removal()
	await _test_clicks_reach_note_editor()

	for f in DirAccess.get_files_at(_dir):
		DirAccess.remove_absolute(_dir.path_join(f))
	DirAccess.remove_absolute(_dir)


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

func _data(name: String) -> Object:
	var path := _dir.path_join(name + ".swp")
	var amps := PackedFloat32Array()
	amps.resize(roundi(4.0 * RATE / 64.0))
	amps.fill(0.5)
	_writer.write(path, [_writer.blocks_from_amps(amps)], RATE)
	var data: Object = load("res://support/waveform/WaveformData.gd").new()
	data.load_file(path)
	return data


## {project, audio_track, audio (instance at song 4800), midi (instance at song 3840, 4 bars)}.
func _scene() -> Dictionary:
	var project: Object = _project_script.new()
	var audio_track: Object = project.create_audio_track("Vocal").track
	var clip: Object = project.create_clip("Vox", CLIP_AUDIO)
	clip.recorded_bpm = 120.0
	clip.stretch_mode = 1
	clip.content_length_ticks = roundi(4.0 * RATE / 25.0)
	clip.audio_source.data = _data("vox_%d" % Time.get_ticks_usec())
	project.add_clip(clip)
	var audio: Object = audio_track.create_clip_instance(clip, 4800, 1920)
	var keys: Object = project.create_instrument_track("Keys").track
	var midi_clip: Object = project.create_clip("Notes")
	project.add_clip(midi_clip)
	var midi: Object = keys.create_clip_instance(midi_clip, 3840, 4 * 3840)
	return {"project": project, "audio_track": audio_track, "audio": audio, "midi": midi}


func _typed(instances: Array) -> Array:
	return Array(instances, TYPE_OBJECT, &"RefCounted", _instance_script)


# ---------------------------------------------------------------------------
# Tests
# ---------------------------------------------------------------------------

func _test_layout_clip_and_track_mode() -> void:
	var s := _scene()
	var ppb := 100.0
	# Clip mode: the axis is the MIDI instance's content ticks (content 0 = song 3840).
	var clip_mode: Array = _layer_script.layout(s.audio_track.clip_instances, s.project, ppb, 960,
			s.midi.content_origin_ticks())
	_assert(clip_mode.size() == 1 and is_equal_approx(clip_mode[0].x, 100.0),
			"clip mode: an audio instance at song 4800 starts 960 ticks into the axis of a MIDI instance at 3840")
	_assert(is_equal_approx(clip_mode[0].width, 200.0), "it is as wide as its 1920 ticks")
	var params: Dictionary = load("res://data/AudioClipTiming.gd").waveform_params(s.audio, s.project, ppb)
	_assert(is_equal_approx(clip_mode[0].frames_per_pixel, params.frames_per_pixel)
			and is_equal_approx(clip_mode[0].start_frame, params.start_frame), "with the arranger's mapping")
	var track_mode: Array = _layer_script.layout(s.audio_track.clip_instances, s.project, ppb, 960, 0)
	_assert(is_equal_approx(track_mode[0].x, 500.0), "track mode: at its song tick")
	# A looped instance draws its first pass only; a reversed one draws reversed.
	s.audio.set_loop(true, 0, 960)
	s.audio.set_reverse_enabled(true)
	var looped: Array = _layer_script.layout(s.audio_track.clip_instances, s.project, ppb, 960, 0)
	_assert(is_equal_approx(looped[0].width, 100.0) and looped[0].reverse, "a looped instance draws its first pass only")
	var no_data: Object = s.project.create_clip("Empty", CLIP_AUDIO)
	s.project.add_clip(no_data)
	s.audio_track.create_clip_instance(no_data, 0, 960)
	_assert(_layer_script.layout(s.audio_track.clip_instances, s.project, ppb, 960, 0).size() == 1,
			"an instance without peak data is left out until it loads")


## The audio view's track mode: every instance of the track at its song tick, a looped one as one
## entry per pass with the pass's content start, as the arranger draws it.
func _test_layout_several_instances_with_repeats() -> void:
	var s := _scene()
	var ppb := 100.0
	var clip: Object = s.audio.clip
	var b: Object = s.audio_track.create_clip_instance(clip, 9600, 960)
	b.set_clip_offset(480)
	var c: Object = s.audio_track.create_clip_instance(clip, 14400, 2400)
	c.set_loop(true, 0, 960)  # passes of 960, 960, 480 ticks
	var out: Array = _layer_script.layout(s.audio_track.clip_instances, s.project, ppb, 960, 0, true)
	_assert(out.size() == 5, "two plain instances and three passes of the looped one: %d" % out.size())
	var fpt: float = load("res://data/AudioClipTiming.gd").waveform_params(s.audio, s.project, ppb).frames_per_tick
	_assert(is_equal_approx(out[0].x, 500.0) and is_equal_approx(out[1].x, 1000.0)
			and is_equal_approx(out[1].start_frame, 480.0 * fpt), "plain instances at their song ticks, from their offsets")
	var passes: Array = out.slice(2)
	_assert(is_equal_approx(passes[0].x, 1500.0) and is_equal_approx(passes[1].x, 1600.0)
			and is_equal_approx(passes[2].x, 1700.0), "the passes follow one another")
	_assert(is_equal_approx(passes[2].width, 50.0) and is_equal_approx(passes[1].start_frame, 0.0),
			"each pass starts at the loop start; the last is cut short")
	_assert(is_equal_approx(out[0].frames_per_tick, fpt), "entries carry their frames per tick (the zoom limit)")
	var first_only: Array = _layer_script.layout(s.audio_track.clip_instances, s.project, ppb, 960, 0)
	_assert(first_only.size() == 3, "without repeats a looped instance draws its first pass only")


## Viewport space: the views near the screen sit in view coordinates, clipped to the view, and
## start at the frame shown at their left edge.
func _test_viewport_space_places_near_views() -> void:
	var s := _scene()
	var gh: Object = load("res://components/GridHelper.gd").new()
	gh.pixels_per_beat = 100.0
	var host := Control.new()
	root.add_child(host)
	host.size = Vector2(400, 100)
	var layer: Control = _layer_script.new()
	host.add_child(layer)
	layer.size = host.size
	layer.use_in_audio_view()
	layer.grid_helper = gh
	layer.set_reference(s.audio_track, s.project)
	layer.set_axis(true, null)
	layer.set_band(0.0, 100.0)
	await process_frame
	_assert(layer.modulate.a == 1.0 and layer._views[0].channel_mode == 0, "full opacity, stereo lanes")
	var e: Dictionary = layer.entries[0]  # song 4800 = x 500, 200 px wide
	gh.scroll_position = 550.0
	var view: Control = layer._views[0]
	_assert(view.visible and is_equal_approx(view.offset_left, -2.0) and is_equal_approx(view.offset_right, 150.0),
			"clipped to the view: %.1f..%.1f" % [view.offset_left, view.offset_right])
	_assert(is_equal_approx(view.start_frame, e.start_frame + 48.0 * e.frames_per_pixel),
			"starting at the frame under its left edge")
	var before: int = layer.rebuilds
	gh.scroll_position = 800.0
	_assert(layer.rebuilds == before and not view.visible, "scrolled past: hidden, nothing laid out")
	host.queue_free()
	await process_frame


func _test_layer_follows_moved_instance() -> void:
	var s := _scene()
	var gh: Object = load("res://components/GridHelper.gd").new()
	gh.pixels_per_beat = 100.0
	var layer: Control = _layer_script.new()
	root.add_child(layer)
	layer.grid_helper = gh
	layer.set_reference(s.audio_track, s.project)
	layer.set_axis(false, s.midi)
	await process_frame
	_assert(layer.entries.size() == 1 and is_equal_approx(layer.entries[0].x, 100.0), "the layer places the clip")
	var view: Control = layer._views[0]
	_assert(view.visible and is_equal_approx(view.offset_left, 100.0) and view.channel_mode == 1,
			"one dimmed mono-summed waveform view per clip")
	_assert(layer.modulate.a < 0.5 and layer.mouse_filter == Control.MOUSE_FILTER_IGNORE, "dimmed and never taking the mouse")
	s.audio.set_position(4800 + 480)
	await process_frame
	_assert(is_equal_approx(layer.entries[0].x, 150.0), "moving the audio instance by 480 ticks moves the background by as much")
	s.midi.set_position(3840 + 960)
	await process_frame
	_assert(is_equal_approx(layer.entries[0].x, 50.0), "moving the bound MIDI instance moves the clip-mode axis")
	var before: int = layer.rebuilds
	gh.scroll_position = 300.0
	await process_frame
	_assert(layer.rebuilds == before, "scrolling lays nothing out")
	gh.pixels_per_beat = 200.0
	await process_frame
	_assert(is_equal_approx(layer.entries[0].x, 100.0) and layer.rebuilds == before + 1, "zooming lays the clips out again")
	var clip2: Object = s.project.create_clip("Vox 2", CLIP_AUDIO)
	clip2.recorded_bpm = 120.0
	clip2.audio_source.data = s.audio.clip.audio_source.data
	s.project.add_clip(clip2)
	s.audio_track.create_clip_instance(clip2, 9600, 960)
	await process_frame
	_assert(layer.entries.size() == 2, "an added clip shows up")
	s.audio_track.remove_clip_instance(s.audio)
	await process_frame
	_assert(layer.entries.size() == 1 and layer.entries[0].instance != s.audio, "a removed clip goes")
	layer.set_reference(null, s.project)
	await process_frame
	_assert(layer.entries.is_empty() and not layer._views[0].visible, "None clears the layer")
	layer.queue_free()
	await process_frame


func _editor(s: Dictionary) -> Object:
	root.size = Vector2i(1100, 600)  # headless: give pushed clicks a viewport to land in
	var ce: Control = (load("res://clip_editor/ClipEditor.tscn") as PackedScene).instantiate()
	root.add_child(ce)
	ce.set_anchors_preset(Control.PRESET_TOP_LEFT)
	ce.position = Vector2.ZERO
	ce.size = Vector2(1100, 600)
	await process_frame
	ce.pending_clips = _typed([s.midi])
	ce.pending_multi_track = false
	ce._bind_pending_clips()
	await process_frame
	await process_frame
	return ce


func _test_picker_and_track_removal() -> void:
	var s := _scene()
	var second: Object = s.project.create_audio_track("Drums").track
	var ce: Object = await _editor(s)
	var option: OptionButton = ce.reference_option
	var labels: Array = []
	for i in option.item_count:
		labels.append(option.get_item_text(i))
	_assert(labels == ["None", "Vocal", "Drums"], "the picker lists None and every audio track: %s" % str(labels))
	_assert(option.selected == 0 and ce.reference_track == null, "None by default")
	_assert(option.is_visible_in_tree(), "the picker is shown with the note editor")
	_assert(ce.midi_editor.reference_layer == ce.reference_layer
			and ce.midi_editor.h_scroll.get_child(0) == ce.reference_layer, "the layer is behind the notes in HScroll")
	option.select(1)
	option.item_selected.emit(1)
	await process_frame
	_assert(ce.reference_track == s.audio_track and ce.reference_layer.entries.size() == 1,
			"picking a track draws its clips")
	_assert(is_equal_approx(ce.reference_layer.entries[0].x, ce.grid_helper.ticks_to_pixels(960)),
			"aligned to the bound MIDI instance")
	second.set_name("Beats")
	_assert(option.get_item_text(2) == "Beats" and option.selected == 1, "a renamed track is renamed in the picker")
	# Track mode: song ticks.
	ce.pending_clips = _typed([s.midi])
	ce.pending_multi_track = true
	ce._bind_pending_clips()
	await process_frame
	await process_frame
	_assert(ce.reference_track == s.audio_track and is_equal_approx(ce.reference_layer.entries[0].x,
			ce.grid_helper.ticks_to_pixels(4800)), "track mode keeps the choice and uses song ticks")
	s.project.remove_track(s.audio_track.id)
	await process_frame
	_assert(ce.reference_track == null and option.selected == 0, "deleting the reference track resets the choice to None")
	_assert(ce.reference_layer.entries.is_empty(), "and clears the background")
	_assert(option.item_count == 2, "the deleted track leaves the picker")
	ce.queue_free()
	await process_frame


func _test_clicks_reach_note_editor() -> void:
	var s := _scene()
	var ce: Object = await _editor(s)
	var midi: Object = ce.midi_editor
	# Without a reference: a click places a note (the baseline this harness can drive).
	await _click(midi, 480)
	var baseline: int = s.midi.clip.midi_notes.size()
	ce.set_reference_track(s.audio_track)
	await process_frame
	await process_frame
	var view: Control = ce.reference_layer._views[0]
	var gp := _note_area_point(midi, 1440)
	_assert(view.get_global_rect().has_point(gp), "the click is over the reference waveform, which spans the visible height")
	await _click(midi, 1440)
	_assert(baseline == 1 and s.midi.clip.midi_notes.size() == baseline + 1,
			"clicking on the waveform area still places a note (%d -> %d)" % [baseline, s.midi.clip.midi_notes.size()])
	ce.queue_free()
	await process_frame


func _note_area_point(midi: Object, tick: int) -> Vector2:
	var x: float = midi.grid_helper.ticks_to_pixels(tick) - midi.h_scroll.scroll_horizontal
	return Vector2(midi.note_area.global_position.x + x, midi.global_position.y + 60.0)


func _click(midi: Object, tick: int) -> void:
	var gp := _note_area_point(midi, tick)
	for pressed in [true, false]:
		var ev := InputEventMouseButton.new()
		ev.button_index = MOUSE_BUTTON_LEFT
		ev.pressed = pressed
		ev.position = gp
		ev.global_position = gp
		root.push_input(ev)
		await process_frame
