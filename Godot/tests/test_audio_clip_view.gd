# test_audio_clip_view.gd
# Spec 062, shallow UI checks of the clip editor's audio view: what it shows for a bound audio
# instance (REQ-003, REQ-007, REQ-011), its axis and zoom limits (REQ-004, REQ-005), and in the
# ClipEditor: shown for audio and hidden for MIDI (REQ-001, REQ-002), click to seek (REQ-006),
# split at playhead (REQ-008), fade drag (REQ-009), the clip menu (REQ-010), the view's axis
# under the ruler, and track mode with an audio focus track (REQ-016). The mapping itself is
# pinned in test_audio_clip_timing, the track-mode layout in test_reference_audio.
#
# Scripts that reference autoloads are loaded at run time rather than named as global classes.
# Run: godot --headless --path Godot -s tests/test_audio_clip_view.gd -- --test
extends TestBase

const CLIP_AUDIO := 0  # Clip.ClipType.AUDIO
const RATE := 48000
const VIEW_SCENE := "res://clip_editor/audio/AudioClipView.tscn"
const CLIP_EDITOR_SCENE := "res://clip_editor/ClipEditor.tscn"

var _project_script: GDScript
var _instance_script: GDScript
var _waveform_script: GDScript
var _writer: GDScript
var _recorded: Array = []
var _dir := ""


func suite_name() -> String:
	return "Audio clip view"


func run_tests() -> void:
	_project_script = load("res://data/Project.gd")
	_instance_script = load("res://data/ClipInstance.gd")
	_waveform_script = load("res://support/waveform/WaveformData.gd")
	_writer = load("res://tests/fixtures/PeakFileWriter.gd")
	var util: GDScript = load("res://history/HistoryUtil.gd")
	util.test_recorder = func(cmd) -> void: _recorded.append(cmd)
	_dir = OS.get_cache_dir().path_join("sonara_test_audio_clip_view")
	DirAccess.make_dir_recursive_absolute(_dir)

	await _test_view_follows_instance()
	await _test_loading_and_missing_states()
	await _test_zoom_limits_and_framing()
	await _test_audio_clip_shows_audio_view()
	await _test_midi_clip_restores_note_editor()
	await _test_click_seeks_song_position()
	await _test_split_keeps_left_piece_bound()
	await _test_fade_drag_is_one_undo_step()
	await _test_right_click_requests_menu()
	await _test_timeline_opens_audio_clips()
	await _test_ruler_lines_up_with_audio_view()
	await _test_track_mode_shows_audio_focus_track()
	await _test_track_mode_split_targets()
	await _test_track_mode_menu_and_fades()
	await _test_track_mode_toggle_keeps_clip_in_view()
	await _test_track_mode_focus_track_deleted()

	util.test_recorder = Callable()
	for f in DirAccess.get_files_at(_dir):
		DirAccess.remove_absolute(_dir.path_join(f))
	DirAccess.remove_absolute(_dir)


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

## A loaded stereo WaveformData of `seconds` at RATE.
func _data(name: String, seconds: float = 4.0) -> Object:
	var path := _dir.path_join(name + ".swp")
	var amps := PackedFloat32Array()
	amps.resize(roundi(seconds * RATE / 64.0))
	amps.fill(0.5)
	_writer.write(path, [_writer.blocks_from_amps(amps), _writer.blocks_from_amps(amps)], RATE)
	var data: Object = _waveform_script.new()
	data.load_file(path)
	return data


## An audio instance at song tick `start` on a new audio track of `project`, playing 2 beats of
## a 4 s file from content tick `offset` (Repitch at 120 BPM: 25 frames per tick).
func _audio_instance(project: Object, data: Object, start: int = 3840, offset: int = 480) -> Object:
	var track: Object = project.create_audio_track("Audio").track
	var clip: Object = project.create_clip("Audio", CLIP_AUDIO)
	clip.recorded_bpm = 120.0
	clip.stretch_mode = 1
	clip.content_length_ticks = roundi(4.0 * RATE / 25.0)
	if data != null:
		clip.audio_source.data = data
	project.add_clip(clip)
	var inst: Object = track.create_clip_instance(clip, start, 1920)
	inst.set_clip_offset(offset)
	return inst


func _grid() -> Object:
	var gh: Object = load("res://components/GridHelper.gd").new()
	gh.pixels_per_beat = 100.0
	return gh


func _view(project: Object, inst: Object) -> Object:
	var view: Control = (load(VIEW_SCENE) as PackedScene).instantiate()
	root.add_child(view)
	view.set_anchors_preset(Control.PRESET_TOP_LEFT)
	view.size = Vector2(800, 200)
	view.smoothing = 0.0
	view.grid_helper = _grid()
	view.bind(inst, project)
	await process_frame
	return view


# ---------------------------------------------------------------------------
# Standalone view
# ---------------------------------------------------------------------------

func _test_view_follows_instance() -> void:
	var project: Object = _project_script.new()
	var inst := _audio_instance(project, _data("follow"))
	var view: Object = await _view(project, inst)
	var timing: GDScript = load("res://data/AudioClipTiming.gd")
	_assert(view.state == "ready" and view.waveform.visible and not view.message.visible,
			"a bound audio instance with peak data shows its waveform")
	_assert(view.waveform.channel_mode == 0, "the view draws a stereo file as two lanes")
	var gh: Object = view.grid_helper
	var expected: Dictionary = timing.waveform_params(inst, project, gh.pixels_per_beat)
	_assert(is_equal_approx(view.waveform.frames_per_pixel, expected.frames_per_pixel),
			"frames per pixel equal the arranger's mapping at the same zoom")
	# REQ-004: the frame drawn at a view x is the content tick there times frames per tick.
	var x0: float = view.waveform.position.x
	_assert(is_equal_approx(view.waveform.start_frame, view.x_to_tick(x0) * expected.frames_per_tick),
			"the waveform's left edge shows the frame of the content tick under it")
	_assert(is_equal_approx(view.tick_to_x(480.0) - view.tick_to_x(0.0), gh.pixels_per_beat * 0.5),
			"480 ticks are half a beat on the shared axis")
	_assert(not view.waveform.reverse and is_equal_approx(view.waveform.gain, 1.0), "not reversed, unity gain")
	inst.set_reverse_enabled(true)
	_assert(view.waveform.reverse, "toggling reverse on the instance flips the view's reverse flag")
	inst.set_gain_offset(-6.0)
	_assert(is_equal_approx(view.waveform.gain, inst.gain_linear()), "the clip gain scales the waveform")
	inst.clip.set_stretch_mode(0)
	inst.clip.set_recorded_bpm(60.0)
	var raw: Dictionary = timing.waveform_params(inst, project, gh.pixels_per_beat)
	_assert(is_equal_approx(view.waveform.frames_per_pixel, raw.frames_per_pixel), "a stretch mode change remaps the view")
	inst.clip.set_stretch_mode(1)
	var slow: Dictionary = timing.waveform_params(inst, project, gh.pixels_per_beat)
	_assert(is_equal_approx(view.waveform.frames_per_pixel, slow.frames_per_pixel)
			and not is_equal_approx(slow.frames_per_pixel, raw.frames_per_pixel), "a clip tempo change remaps the view")
	view.set_played_ranges([Vector2i(480, 2400)] as Array[Vector2i])
	_assert(view.dim_ranges.size() == 2 and view.dim_ranges[0].y == 480 and view.dim_ranges[1].x == 2400,
			"content outside the played range is dimmed")
	view.playhead_ticks = 960
	_assert(view.playhead_ticks == 960, "the playhead is a content tick")
	view.queue_free()
	await process_frame


func _test_loading_and_missing_states() -> void:
	var project: Object = _project_script.new()
	var inst := _audio_instance(project, null)
	var view: Object = await _view(project, inst)
	_assert(view.state == "loading" and view.message.visible and view.message.text.begins_with("Loading")
			and not view.waveform.visible, "a clip without waveform data shows the loading state")
	inst.clip.audio_file_path = "/gone/take.wav"
	inst.clip.apply_load_state(3, "", "file not found")  # Clip.LoadState.FAILED
	_assert(view.state == "missing" and view.message.visible and view.message.text.contains("missing")
			and view.message.text.contains("take.wav"), "a clip in the missing-file state says so")
	inst.clip.apply_load_state(2)  # READY
	inst.clip.audio_source._set_data(_data("late"))  # what a finished peak load does
	_assert(view.state == "ready" and view.waveform.visible and not view.message.visible,
			"the waveform appears once the data is ready")
	view.queue_free()
	await process_frame


func _test_zoom_limits_and_framing() -> void:
	var project: Object = _project_script.new()
	var inst := _audio_instance(project, _data("zoom"))
	var view: Object = await _view(project, inst)
	var gh: Object = view.grid_helper
	# On bind the played part (content 480..2400) fills the width.
	var played_px: float = view.tick_to_x(2400.0) - view.tick_to_x(480.0)
	_assert(played_px > 800.0 * 0.85 and played_px <= 800.0, "the played part is framed to the view width: %.1f" % played_px)
	# Zoom in to the limit: four pixels per source sample (25 frames per tick at 960 PPQ).
	for i in 60:
		view.zoom_at(2.0, 400.0)
	var px_per_frame: float = gh.pixels_per_beat / (25.0 * 960.0)
	_assert(is_equal_approx(px_per_frame, 4.0), "zoom stops at four pixels per sample: %.3f" % px_per_frame)
	_assert(view.waveform.frames_per_pixel < 1.0, "the waveform is at sample level")
	for i in 80:
		view.zoom_at(0.5, 400.0)
	_assert(is_equal_approx(gh.pixels_per_beat, view.zoom_min_pixels_per_beat), "zoom out stops at the note editor's minimum")
	# Zoom keeps the content under the anchor in place.
	view.frame_played_part()
	var tick_at: float = view.x_to_tick(300.0)
	view.zoom_at(1.6, 300.0)
	_assert(absf(view.x_to_tick(300.0) - tick_at) < 1.0, "zoom is anchored at the mouse")
	view.set_scroll(-50.0)
	_assert(gh.scroll_position == 0.0, "scroll stops at the content start")
	view.queue_free()
	await process_frame


# ---------------------------------------------------------------------------
# In the ClipEditor
# ---------------------------------------------------------------------------

func _typed(instances: Array) -> Array:
	return Array(instances, TYPE_OBJECT, &"RefCounted", _instance_script)


## A ClipEditor over a project with an audio instance (song 3840, offset 480) and a MIDI instance.
func _editor_setup() -> Dictionary:
	var project: Object = _project_script.new()
	var audio := _audio_instance(project, _data("editor_%d" % Time.get_ticks_usec()))
	var midi_track: Object = project.create_instrument_track("Keys").track
	var midi_clip: Object = project.create_clip("Notes")
	project.add_clip(midi_clip)
	var midi: Object = midi_track.create_clip_instance(midi_clip, 0, 3840)
	midi_clip.add_midi_note(project.allocate_note_id(), 60, MidiNoteData.from_midi_velocity(100), 0, 480)
	var ce: Control = (load(CLIP_EDITOR_SCENE) as PackedScene).instantiate()
	root.add_child(ce)
	ce.set_anchors_preset(Control.PRESET_TOP_LEFT)
	ce.size = Vector2(1200, 700)
	ce.audio_view.smoothing = 0.0
	await process_frame
	return {"project": project, "audio": audio, "midi": midi, "ce": ce}


func _bind(ce: Object, inst: Object) -> void:
	ce.pending_clips = _typed([inst])
	ce.pending_multi_track = false
	ce._bind_pending_clips()
	await process_frame
	await process_frame


func _mouse(pos: Vector2, button: int, pressed: bool) -> InputEventMouseButton:
	var ev := InputEventMouseButton.new()
	ev.position = pos
	ev.global_position = pos
	ev.button_index = button
	ev.pressed = pressed
	return ev


func _test_audio_clip_shows_audio_view() -> void:
	var ctx := await _editor_setup()
	var ce: Object = ctx.ce
	await _bind(ce, ctx.audio)
	_assert(ce.audio_view_shown and ce.audio_view.visible and not ce.midi_editor.visible,
			"binding an audio clip instance shows the audio view and hides the note editor")
	_assert(ce.audio_view.instance == ctx.audio and ce.bound_clip_instance == ctx.audio, "the view is bound to the instance")
	_assert(ce.midi_editor.clip_instance == null and ce.midi_editor.suspended, "the note editor is unbound and suspended")
	_assert(ce.clip_strip.bars().size() == 1 and ce.clip_strip.bars()[0].instance == ctx.audio,
			"the clip strip shows the audio instance")
	_assert(ce.audio_view.dim_ranges.size() == 2 and ce.audio_view.dim_ranges[0].y == 480,
			"the strip's played range feeds the dimmed ranges")
	# REQ-002: every note control is hidden.
	var hidden := true
	for item in ce._note_toolbar_items():
		hidden = hidden and not item.visible
	_assert(hidden, "the note toolbar groups are hidden")
	_assert(not ce.lane_panes.is_visible_in_tree(), "the note value lanes are hidden")
	_assert(not ce.reference_option.is_visible_in_tree(), "the reference audio picker is not shown in the audio view")
	_assert(not ce.midi_editor.v_piano.is_visible_in_tree(), "the piano keys are hidden")
	# The model reaches the view (REQ-011).
	ctx.audio.set_reverse_enabled(true)
	_assert(ce.audio_view.waveform.reverse, "reverse from the inspector flips the view")
	ctx.audio.set_clip_offset(960)
	_assert(ce.audio_view.dim_ranges[0].y == 960, "a new offset moves the dimmed range")
	await _bind(ce, ctx.midi)
	_assert(not ce.audio_view_shown and not ce.audio_view.visible and ce.midi_editor.visible,
			"binding a MIDI clip afterwards shows the note editor again")
	_assert(ce.midi_editor.clip_instance == ctx.midi and not ce.midi_editor.suspended, "the note editor is bound again")
	var back := true
	for name in ["ModeGroup", "ToggleGroup", "LanesGroup", "ToolsGroup", "ReferenceGroup"]:
		back = back and ce.get_node("BottomPanel/Toolbar/" + name).visible
	_assert(back, "the note toolbar groups are back")
	_assert(ce.lane_panes.visible == (ce.value_pane.visible or ce.automation_pane.visible), "the lane panes are back")
	_assert(ce.audio_view.instance == null, "the audio view is unbound")
	ce.queue_free()
	await process_frame


func _test_midi_clip_restores_note_editor() -> void:
	var ctx := await _editor_setup()
	var ce: Object = ctx.ce
	var gh: Object = ce.grid_helper
	await _bind(ce, ctx.audio)
	for i in 30:
		ce.audio_view.zoom_at(2.0, 300.0)
	var deep: float = gh.pixels_per_beat
	var scroll: float = gh.scroll_position
	await process_frame
	await process_frame
	_assert(gh.pixels_per_beat == deep and gh.scroll_position == scroll,
			"the hidden note editor leaves the audio view's zoom and scroll alone")
	_assert(deep > ce.midi_editor.zoom_max_pixels_per_beat, "the audio view zooms past the note editor's maximum")
	await _bind(ce, ctx.midi)
	_assert(gh.pixels_per_beat == ce.midi_editor.zoom_max_pixels_per_beat,
			"leaving the audio view clamps the zoom to the note editor's maximum")
	_assert(ce.midi_editor.target_pixels_per_beat == gh.pixels_per_beat, "the note editor takes the zoom over")
	var ppb: float = gh.pixels_per_beat
	for i in 5:
		await process_frame
	_assert(gh.pixels_per_beat == ppb, "and does not animate back to an old zoom")
	ce.queue_free()
	await process_frame


func _test_click_seeks_song_position() -> void:
	var ctx := await _editor_setup()
	var ce: Object = ctx.ce
	await _bind(ce, ctx.audio)
	var view: Object = ce.audio_view
	var got: Array = []
	view.seek_requested.connect(func(t): got.append(t))
	var x: float = view.tick_to_x(960.0)
	view._gui_input(_mouse(Vector2(x, 100), MOUSE_BUTTON_LEFT, true))
	view._gui_input(_mouse(Vector2(x, 100), MOUSE_BUTTON_LEFT, false))
	_assert(got == [960], "a click at the x of clip tick 960 asks to seek there: %s" % str(got))
	_assert(ce.audio_seek_song_tick(960) == ctx.audio.clip_to_song_ticks(960) and ce.audio_seek_song_tick(960) == 3840 + 480,
			"the playhead goes to the instance's song position for that tick: %d" % ce.audio_seek_song_tick(960))
	ce._on_editor_playhead_moved(3840 + 480)
	_assert(view.playhead_ticks == 960, "the song playhead shows at the clip tick it plays")
	ce.queue_free()
	await process_frame


func _test_split_keeps_left_piece_bound() -> void:
	var ctx := await _editor_setup()
	var ce: Object = ctx.ce
	var inst: Object = ctx.audio
	await _bind(ce, inst)
	var requested: Array = []
	ce.audio_view.split_requested.connect(func(): requested.append(true))
	var key := InputEventKey.new()
	key.keycode = KEY_S
	key.physical_keycode = KEY_S
	key.pressed = true
	ce.audio_view._gui_input(key)
	_assert(requested.size() == 1, "S in the audio view requests Split at Playhead")
	_recorded.clear()
	_assert(not ce.split_audio_at(inst.start_ticks), "a playhead on the edge splits nothing")
	_assert(ce.split_audio_at(inst.start_ticks + 960), "a playhead inside the instance splits it")
	var track: Object = inst.track
	_assert(track.clip_instances.size() == 2, "the action yields two instances")
	_assert(_recorded.size() == 1 and _recorded[0].name == "Split Clip", "as one Split Clip step")
	_assert(ce.bound_clip_instance == inst and inst.duration_ticks == 960 and ce.audio_view.instance == inst
			and ce.audio_view_shown, "the editor stays bound to the left piece")
	_assert(ce.audio_view.dim_ranges[1].x == 480 + 960, "the view follows the shorter piece")
	ce.queue_free()
	await process_frame


func _test_fade_drag_is_one_undo_step() -> void:
	var ctx := await _editor_setup()
	var ce: Object = ctx.ce
	var inst: Object = ctx.audio
	await _bind(ce, inst)
	var view: Object = ce.audio_view
	var rects: Dictionary = view.fade_handle_rects()
	_assert(rects.has("in") and rects.has("out"), "an unlooped instance shows both fade handles")
	var press: Vector2 = (rects["in"] as Rect2).get_center()
	var px_240: float = 240.0 / 960.0 * ce.grid_helper.pixels_per_beat
	_recorded.clear()
	view._gui_input(_mouse(press, MOUSE_BUTTON_LEFT, true))
	_assert(view.fade_drag == "in", "a press on the handle starts a fade-in drag")
	for step in [0.5, 1.0]:
		var motion := InputEventMouseMotion.new()
		motion.position = press + Vector2(px_240 * step, 0)
		view._gui_input(motion)
	view._gui_input(_mouse(press + Vector2(px_240, 0), MOUSE_BUTTON_LEFT, false))
	_assert(inst.fade_in_ticks == 240, "dragging by the width of 240 ticks sets fade-in to 240: %d" % inst.fade_in_ticks)
	_assert(_recorded.size() == 1, "as one undo step (%d)" % _recorded.size())
	_recorded[0].undo()
	_assert(inst.fade_in_ticks == 0, "undo restores the fade")
	inst.set_loop(true, 0, 1920)
	_assert(view.fade_handle_rects().is_empty(), "a looped instance shows no fade handles")
	ce.queue_free()
	await process_frame


func _test_right_click_requests_menu() -> void:
	var ctx := await _editor_setup()
	var ce: Object = ctx.ce
	await _bind(ce, ctx.audio)
	var view: Object = ce.audio_view
	var got: Array = []
	view.context_menu_requested.connect(func(t, gp): got.append([t, gp]))
	var x: float = view.tick_to_x(960.0)
	view._gui_input(_mouse(Vector2(x, 100), MOUSE_BUTTON_RIGHT, true))
	view._gui_input(_mouse(Vector2(x, 100), MOUSE_BUTTON_RIGHT, false))
	_assert(got.size() == 1 and got[0][0] == 960, "a right click asks for the clip menu at the clicked tick")
	var req: Dictionary = ce.audio_menu_request(got[0][0], got[0][1])
	_assert(req.instances.size() == 1 and req.instances[0] == ctx.audio, "the menu is bound to the instance")
	_assert(req.split_tick == ctx.audio.clip_to_song_ticks(960), "with the clicked tick as the split position")
	ce.queue_free()
	await process_frame


## Double-clicking an audio clip in the arranger selects it like a MIDI clip (REQ-001).
func _test_timeline_opens_audio_clips() -> void:
	var source := FileAccess.get_file_as_string("res://arranger/timeline/Timeline.gd")
	var start := source.find("func _on_clip_open_in_editor_requested")
	var body := source.substr(start, source.find("\nfunc ", start + 10) - start)
	_assert(body.contains("ClipType.AUDIO") and body.contains("show_clip_editor"),
			"the arranger's double-click opens audio clips in the clip editor")


# ---------------------------------------------------------------------------
# Axis under the ruler, track mode (REQ-016)
# ---------------------------------------------------------------------------

## The header with the Track mode toggle sits left of the ruler; the audio view has a gutter as
## wide, so its tick 0 is the ruler's tick 0 (no ruler offset).
func _test_ruler_lines_up_with_audio_view() -> void:
	var ctx := await _editor_setup()
	var ce: Object = ctx.ce
	await _bind(ce, ctx.audio)
	await process_frame
	var view: Control = ce.audio_view
	_assert(ce.audio_pane.visible and ce.audio_gutter.is_visible_in_tree(), "the audio view sits beside its gutter")
	_assert(is_equal_approx(ce.audio_gutter.size.x, ce.main_header.size.x) and ce.main_header.size.x >= 100.0,
			"the gutter is as wide as the header: %.1f / %.1f" % [ce.audio_gutter.size.x, ce.main_header.size.x])
	_assert(absf(view.global_position.x - ce.ruler.global_position.x) < 0.5,
			"the view starts where the ruler starts: %.1f / %.1f" % [view.global_position.x, ce.ruler.global_position.x])
	_assert(absf(ce.ruler.offset_x) < 0.5 and absf(ce.clip_strip.offset_x) < 0.5,
			"no ruler or strip offset: %.2f / %.2f" % [ce.ruler.offset_x, ce.clip_strip.offset_x])
	ce.main_header.custom_minimum_size.x = 160.0
	await process_frame
	await process_frame
	_assert(is_equal_approx(ce.audio_gutter.size.x, ce.main_header.size.x) and absf(ce.ruler.offset_x) < 0.5,
			"the gutter follows a wider header")
	ce.queue_free()
	await process_frame


## A track-mode binding over the audio track and the instrument track.
func _bind_track_mode(ce: Object, instances: Array) -> void:
	ce.pending_clips = _typed(instances)
	ce.pending_multi_track = true
	ce._bind_pending_clips()
	await process_frame
	await process_frame


## A second instance of `inst`'s clip on its track at song tick `start`.
func _more(inst: Object, start: int, length: int = 1920) -> Object:
	return inst.track.create_clip_instance(inst.clip, start, length)


func _test_track_mode_shows_audio_focus_track() -> void:
	var ctx := await _editor_setup()
	var ce: Object = ctx.ce
	var audio: Object = ctx.audio
	var second := _more(audio, 9600)
	await _bind_track_mode(ce, [audio, ctx.midi])
	var audio_track: Object = audio.track
	var keys: Object = ctx.midi.track
	_assert(ce.track_mode and ce._listed_tracks().has(audio_track) and ce._listed_tracks().has(keys),
			"track mode lists the audio track beside the instrument track")
	_assert(ce.midi_editor.focus_track == audio_track and ce.audio_view_shown and ce.audio_view.visible
			and not ce.midi_editor.visible, "an audio focus track shows the audio view")
	_assert(ce.audio_view.track_mode and ce.audio_view.track == audio_track and ce.audio_view.instance == null,
			"the view shows the track, not one instance")
	_assert(ce.midi_editor.track_mode and ce.midi_editor.suspended and ce.midi_editor.get_active_note_editor() == null,
			"the note editor stays in track mode, suspended, with no note editor on the audio track")
	_assert(ce.clip_strip.bars().size() == 2, "the clip strip shows the audio focus track's clips")
	_assert(not ce.lane_panes.is_visible_in_tree() and not ce.reference_option.is_visible_in_tree(),
			"lane panes and the reference picker stay hidden")
	var layer: Object = ce.audio_view.track_layer
	_assert(layer.visible and layer.entries.size() == 2, "both instances are laid out: %d" % layer.entries.size())
	var gh: Object = ce.grid_helper
	_assert(is_equal_approx(layer.entries[0].x, gh.ticks_to_pixels(audio.start_ticks))
			and is_equal_approx(layer.entries[1].x, gh.ticks_to_pixels(second.start_ticks)),
			"each instance at its song position on the song axis")
	ce._on_editor_playhead_moved(5000)
	_assert(ce.audio_view.playhead_ticks == 5000, "the playhead is a song tick")
	_assert(ce.audio_seek_song_tick(4800, true) == 4800, "a click seeks to the song tick under it")
	# Switching the focus track switches the view.
	ce._on_track_selector_track_selected(keys)
	await process_frame
	_assert(ce.midi_editor.focus_track == keys and not ce.audio_view_shown and ce.midi_editor.visible
			and not ce.midi_editor.suspended and ce.midi_editor.get_active_note_editor() != null,
			"an instrument focus track shows the note editor")
	_assert(ce.audio_view.track == null and not layer.visible, "the audio view lets the track go")
	ce._on_track_selector_track_selected(audio_track)
	await process_frame
	_assert(ce.audio_view_shown and ce.audio_view.track == audio_track, "and back to the audio view")
	# Model changes reach the layout.
	second.set_position(9600 + 960)
	await process_frame
	_assert(is_equal_approx(layer.entries[1].x, gh.ticks_to_pixels(9600 + 960)), "a moved instance moves")
	audio_track.remove_clip_instance(second)
	await process_frame
	_assert(layer.entries.size() == 1, "a removed instance goes")
	var before: int = layer.rebuilds
	ce.audio_view.set_scroll(gh.scroll_position + 40.0)
	await process_frame
	_assert(layer.rebuilds == before, "scrolling lays nothing out")
	ce.queue_free()
	await process_frame


func _test_track_mode_split_targets() -> void:
	var ctx := await _editor_setup()
	var ce: Object = ctx.ce
	var audio: Object = ctx.audio  # song 3840..5760
	var second := _more(audio, 9600)  # 9600..11520
	await _bind_track_mode(ce, [audio, ctx.midi])
	_assert(ce.audio_split_targets(4800) == _typed([audio]), "the instance strictly around the playhead")
	_assert(ce.audio_split_targets(10000) == _typed([second]), "on the other instance")
	_assert(ce.audio_split_targets(3840).is_empty() and ce.audio_split_targets(5760).is_empty(), "none on an edge")
	_assert(ce.audio_split_targets(7000).is_empty(), "none in a gap")
	_recorded.clear()
	_assert(not ce.split_audio_at(7000) and _recorded.is_empty(), "a split in a gap does nothing and records nothing")
	_assert(ce.split_audio_at(10560), "a split inside an instance")
	_assert(audio.track.clip_instances.size() == 3 and second.duration_ticks == 960, "cuts it in two")
	_assert(_recorded.size() == 1 and _recorded[0].name == "Split Clip", "as one Split Clip step")
	_assert(ce.audio_view_shown and ce.audio_view.track == audio.track, "the view stays on the track")
	ce.queue_free()
	await process_frame


func _test_track_mode_menu_and_fades() -> void:
	var ctx := await _editor_setup()
	var ce: Object = ctx.ce
	var audio: Object = ctx.audio
	var second := _more(audio, 6720)  # 6720..8640, a gap after 5760
	await _bind_track_mode(ce, [audio, ctx.midi])
	var view: Object = ce.audio_view
	ce.grid_helper.pixels_per_beat = 100.0
	view.set_scroll(ce.grid_helper.ticks_to_pixels(3840) - 20.0)
	var req: Dictionary = ce.audio_menu_request(7000, Vector2.ZERO)
	_assert(req.instances.size() == 1 and req.instances[0] == second and req.split_tick == ce.audio_seek_song_tick(7000),
			"a right click on an instance opens the menu for it")
	_assert(ce.audio_menu_request(6000, Vector2.ZERO).instances.is_empty(), "a right click on empty space has no menu")
	var shown: Array = view.fade_instances()
	_assert(shown.has(audio) and shown.has(second), "both unlooped instances on screen have fade handles")
	var rects: Dictionary = view.fade_handle_rects(second)
	var press: Vector2 = (rects["out"] as Rect2).get_center()
	var px_240: float = 240.0 / 960.0 * ce.grid_helper.pixels_per_beat
	_recorded.clear()
	view._gui_input(_mouse(press, MOUSE_BUTTON_LEFT, true))
	_assert(view.fade_drag == "out" and view.fade_instance == second, "a press grabs that instance's handle")
	var motion := InputEventMouseMotion.new()
	motion.position = press - Vector2(px_240, 0)
	view._gui_input(motion)
	view._gui_input(_mouse(press - Vector2(px_240, 0), MOUSE_BUTTON_LEFT, false))
	_assert(second.fade_out_ticks == 240 and audio.fade_out_ticks == 0, "only that instance's fade changes: %d" % second.fade_out_ticks)
	_assert(_recorded.size() == 1, "as one undo step")
	second.set_loop(true, 0, 960)
	_assert(not view.fade_instances().has(second), "a looped instance has no fade handles")
	await process_frame
	var passes := 0
	for e in view.track_layer.entries:
		if e.instance == second:
			passes += 1
	_assert(passes == 2, "a looped instance draws its repeats: %d" % passes)
	ce.queue_free()
	await process_frame


func _test_track_mode_toggle_keeps_clip_in_view() -> void:
	var ctx := await _editor_setup()
	var ce: Object = ctx.ce
	var audio: Object = ctx.audio
	await _bind(ce, audio)
	var view: Object = ce.audio_view
	var x_before: float = view.tick_to_x(float(audio.clip_offset))
	var ppb: float = ce.grid_helper.pixels_per_beat
	ce.track_mode_toggle.button_pressed = true
	await process_frame
	await process_frame
	_assert(ce.track_mode and ce.audio_view_shown and view.track == audio.track, "track mode opens on the clip's audio track")
	_assert(is_equal_approx(ce.grid_helper.pixels_per_beat, ppb), "the zoom is kept")
	_assert(absf(view.tick_to_x(float(audio.start_ticks)) - x_before) < 1.0,
			"the clip stays where it was on screen: %.1f / %.1f" % [view.tick_to_x(float(audio.start_ticks)), x_before])
	ce.track_mode_toggle.button_pressed = false
	await process_frame
	_assert(not ce.track_mode and ce.audio_view_shown and view.instance == audio and not view.track_mode,
			"toggling back opens the audio clip in clip mode")
	ce.queue_free()
	await process_frame


func _test_track_mode_focus_track_deleted() -> void:
	var ctx := await _editor_setup()
	var ce: Object = ctx.ce
	await _bind_track_mode(ce, [ctx.audio, ctx.midi])
	_assert(ce.audio_view_shown, "the audio focus track is shown")
	ctx.project.remove_track(ctx.audio.track.id)
	for i in 3:
		await process_frame
	_assert(not ce._listed_tracks().has(ctx.audio.track), "the deleted track leaves the list")
	_assert(ce.midi_editor.focus_track == ctx.midi.track and not ce.audio_view_shown and ce.midi_editor.visible,
			"the focus falls back to the remaining track, in the note editor")
	ce.queue_free()
	await process_frame
