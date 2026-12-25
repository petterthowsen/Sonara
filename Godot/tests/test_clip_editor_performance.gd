# test_clip_editor_performance.gd
# Phase 1 of docs/clip-editor-performance-plan.md: scrolling leaves notes alone, the note
# editors share one width that grows in chunks, notes share styleboxes, and track-mode
# lookups by note id go through the index.
# Run: godot --headless --path Godot -s tests/test_clip_editor_performance.gd -- --test
extends TestBase


func suite_name() -> String:
	return "Clip editor performance (Phase 1) tests"


var _project_script: GDScript
var _track_script: GDScript
var _instance_script: GDScript
var _clip_editor_scene: PackedScene


func run_tests() -> void:
	_project_script = load("res://data/Project.gd")
	_track_script = load("res://data/Track.gd")
	_instance_script = load("res://data/ClipInstance.gd")
	_clip_editor_scene = load("res://clip_editor/ClipEditor.tscn")
	await _test_scroll_does_not_reposition_notes()
	await _test_shared_width_grows_in_chunks()
	await _test_notes_share_styleboxes()
	await _test_note_id_index()
	await _test_value_lane_visible()
	await _test_reference_track_scroll()
	await _test_scroll_reuses_what_is_drawn()


func _typed_tracks(items: Array) -> Array:
	return Array(items, TYPE_OBJECT, &"RefCounted", _track_script)


func _typed_instances(items: Array) -> Array:
	return Array(items, TYPE_OBJECT, &"RefCounted", _instance_script)


## A ClipEditor in track mode over two instrument tracks, each with one 4-bar clip at tick 0
## holding notes at pitches 60 (velocity 100) and 64 (velocity 100), plus 67 (velocity 20)
## on the first. Every track visible and editable, the first active.
func _setup() -> Dictionary:
	var project: Object = _project_script.new()
	var tracks: Array = []
	var clips: Array = []
	for i in 2:
		var track: Object = project.create_instrument_track("T%d" % i).track
		var clip: Object = project.create_clip("C%d" % i)
		project.add_clip(clip)
		clips.append(clip)
		track.create_clip_instance(clip, 0, 4 * 3840)
		clip.add_midi_note(project.allocate_note_id(), 60, MidiNoteData.from_midi_velocity(100), 0, 480)
		clip.add_midi_note(project.allocate_note_id(), 64, MidiNoteData.from_midi_velocity(100), 960, 480)
		if i == 0:
			clip.add_midi_note(project.allocate_note_id(), 67, MidiNoteData.from_midi_velocity(20), 1920, 480)
		tracks.append(track)
	var clip_editor: Control = _clip_editor_scene.instantiate()
	root.add_child(clip_editor)
	clip_editor.set_anchors_preset(Control.PRESET_TOP_LEFT)
	clip_editor.size = Vector2(1200, 700)
	await process_frame
	var midi: Object = clip_editor.midi_editor
	var typed := _typed_tracks(tracks)
	var edited := _typed_instances(tracks[0].clip_instances)
	midi.set_track_views(typed, edited)
	midi.editable_tracks = typed
	midi.focus_track = tracks[0]
	await process_frame
	await process_frame
	return {"project": project, "tracks": tracks, "clips": clips, "clip_editor": clip_editor, "midi": midi}


func _reposition_calls(midi: Object) -> int:
	var n := 0
	for e in midi.note_editors:
		n += e.reposition_calls
	return n


func _test_scroll_does_not_reposition_notes() -> void:
	var ctx := await _setup()
	var midi: Object = ctx.midi
	var before := _reposition_calls(midi)
	for i in 5:
		var x := 100.0 * (i + 1)
		midi.target_scroll_horizontal = x
		midi.h_scroll.scroll_horizontal = int(x)
		midi.grid_helper.scroll_position = midi.h_scroll.scroll_horizontal
		await process_frame
	_assert(midi.grid_helper.scroll_position > 0.0, "the view actually scrolled")
	_assert(_reposition_calls(midi) == before, "scrolling repositions no notes (%d calls)" % (_reposition_calls(midi) - before))

	var note: VisualNote = midi.get_active_note_editor().get_all_visual_notes()[0]
	var x_before := note.position.x
	midi.set_horizontal_zoom(midi.grid_helper.pixels_per_beat * 2.0)
	_assert(_reposition_calls(midi) > before, "zooming does reposition notes")
	_assert(is_equal_approx(note.position.x, x_before * 2.0), "a zoomed note moves with the scale")
	ctx.clip_editor.queue_free()
	await process_frame


func _test_shared_width_grows_in_chunks() -> void:
	var ctx := await _setup()
	var midi: Object = ctx.midi
	var editors: Array = [midi.note_editors[0], midi.context_layer]
	var w: float = editors[0].custom_minimum_size.x
	var same := true
	for e in editors:
		same = same and e.custom_minimum_size.x == w
	_assert(editors.size() == 2 and same, "the note editor and the context layer get the same width")
	_assert(w >= midi.h_scroll.size.x * 2.0, "the note area is at least two viewports wide: %.0f" % w)

	# One small scroll step far from the end doesn't change the width.
	midi.h_scroll.scroll_horizontal = 10
	midi.grid_helper.scroll_position = 10
	await process_frame
	_assert(editors[0].custom_minimum_size.x == w, "a small scroll doesn't resize the note area")

	# Scrolling to the end grows it by at least one chunk, the same for every editor.
	var max_scroll: float = w - midi.h_scroll.size.x
	midi.target_scroll_horizontal = max_scroll
	midi.h_scroll.scroll_horizontal = int(max_scroll)
	midi.grid_helper.scroll_position = midi.h_scroll.scroll_horizontal
	await process_frame
	await process_frame
	var chunk_px: float = midi.grid_helper.ticks_to_pixels(midi.scroll_growth_bars * midi.grid_helper.get_ticks_per_bar())
	var grown: float = editors[0].custom_minimum_size.x
	_assert(grown >= w + chunk_px - 1.0, "scrolling near the end grows the area by a chunk (%.0f -> %.0f)" % [w, grown])
	_assert(editors[1].custom_minimum_size.x == grown, "the growth applies to the layer too")

	# Moving an instance far right widens the area to cover it (next frame, batched).
	var inst: Object = ctx.tracks[1].clip_instances[0]
	inst.set_position(400 * 3840)
	await process_frame
	var far_px: float = midi.grid_helper.ticks_to_pixels(inst.get_end_ticks())
	_assert(editors[0].custom_minimum_size.x >= far_px, "the width covers the furthest instance")
	ctx.clip_editor.queue_free()
	await process_frame


func _test_notes_share_styleboxes() -> void:
	var ctx := await _setup()
	var editor: Object = ctx.midi.get_active_note_editor()
	var by_pitch := {}
	for vn in editor.get_all_visual_notes():
		by_pitch[vn.midi_note_data.note] = vn
	var a: VisualNote = by_pitch[60]
	var b: VisualNote = by_pitch[64]
	var quiet: VisualNote = by_pitch[67]
	# Velocity is a bar, not a shade, so notes of one colour share a box whatever their velocity.
	_assert(a._applied_style == b._applied_style, "same colour shares one stylebox")
	_assert(a._applied_style == quiet._applied_style, "velocity does not change the stylebox")
	_assert(a.label.label_settings == b.label.label_settings, "labels of one text colour share LabelSettings")

	# Selecting one note must not recolour the other through the shared box.
	var colour_b: Color = b._applied_style.bg_color
	a.set_selected(true)
	_assert(b._applied_style.bg_color == colour_b, "selecting a note leaves the others' colour alone")
	_assert(a._applied_style.bg_color != colour_b, "the selected note is drawn brighter")
	ctx.clip_editor.queue_free()
	await process_frame


func _test_note_id_index() -> void:
	var ctx := await _setup()
	var editor: Object = ctx.midi.get_active_note_editor()
	var clip: Object = ctx.clips[0]
	var nd: Object = clip.add_midi_note(ctx.project.allocate_note_id(), 72, MidiNoteData.from_midi_velocity(100), 2880, 480)
	var vn: VisualNote = editor.get_visual_note(nd.id)
	_assert(vn != null and vn.midi_note_data == nd, "a reactively added note is found by id")
	_assert(editor.get_clip_instance_for_note(nd.id) == ctx.tracks[0].clip_instances[0], "its clip instance is found by id")

	nd.start_tick = 3840
	clip.update_midi_note(nd)
	_assert(is_equal_approx(vn.position.x, editor.ticks_to_pixels(3840)), "a changed note is repositioned")

	editor.selection_manager.select_visuals([vn] as Array[VisualNote])
	clip.remove_midi_note(nd)
	_assert(editor.get_visual_note(nd.id) == null, "a removed note is no longer found by id")
	_assert(editor.selection_model.is_empty(), "a removed note leaves the selection")
	ctx.clip_editor.queue_free()
	await process_frame


## The value lane pane is on by default, so every test above already runs with it. This one
## checks it explicitly: scrolling still leaves notes alone (the lane only redraws), the lane's
## stems are the current track's notes only (no context stems), and loop repeats are ghosts.
func _test_value_lane_visible() -> void:
	var ctx := await _setup()
	var midi: Object = ctx.midi
	var pane: Object = ctx.clip_editor.value_pane
	_assert(pane.visible and pane.lanes.size() == 1, "one value lane is visible")
	var before := _reposition_calls(midi)
	for i in 5:
		midi.h_scroll.scroll_horizontal = 100 * (i + 1)
		midi.grid_helper.scroll_position = midi.h_scroll.scroll_horizontal
		await process_frame
	_assert(_reposition_calls(midi) == before, "scrolling with the lane visible repositions no notes")
	var stems: Array = midi.value_stems()
	_assert(stems.size() == 3, "track mode: stems only for the current track's 3 notes, none for the context track (%d)" % stems.size())
	ctx.tracks[0].clip_instances[0].set_loop(true, 0, 3840)
	await process_frame
	await process_frame
	stems = midi.value_stems()
	var ghosts := stems.filter(func(st): return st["ghost"]).size()
	_assert(stems.size() == 12 and ghosts == 9, "a looping instance adds ghost stems for its repeats (%d stems, %d ghosts)" % [stems.size(), ghosts])
	ctx.clip_editor.queue_free()
	await process_frame


## Spec 062 REQ-015: a reference track of 200 audio clips behind the notes. Scrolling still
## repositions no notes and lays out no reference clips (the layer scrolls with the notes), and a
## scroll frame stays close to one without the reference track. Timings are printed.
func _test_reference_track_scroll() -> void:
	var ctx := await _setup()
	var midi: Object = ctx.midi
	var ce: Object = ctx.clip_editor
	var project: Object = ctx.project
	var dir := OS.get_cache_dir().path_join("sonara_test_clip_editor_performance")
	DirAccess.make_dir_recursive_absolute(dir)
	var path := dir.path_join("ref.swp")
	var writer: GDScript = load("res://tests/fixtures/PeakFileWriter.gd")
	var amps := PackedFloat32Array()
	amps.resize(1500)
	amps.fill(0.4)
	writer.write(path, [writer.blocks_from_amps(amps), writer.blocks_from_amps(amps)], 48000)
	var data: Object = load("res://support/waveform/WaveformData.gd").new()
	data.load_file(path)
	var audio_track: Object = project.create_audio_track("Ref").track
	var clip: Object = project.create_clip("Hit", 0)  # Clip.ClipType.AUDIO
	clip.recorded_bpm = 120.0
	clip.stretch_mode = 1
	clip.content_length_ticks = 3840
	clip.audio_source.data = data
	project.add_clip(clip)
	for i in 200:
		audio_track.create_clip_instance(clip, i * 960, 480)

	var baseline := await _scroll_frames_usec(midi, 0)
	ce._bind_reference_project(project)
	ce.set_reference_track(audio_track)
	await process_frame
	await process_frame
	var layer: Object = ce.reference_layer
	_assert(layer.entries.size() == 200, "the reference layer places all 200 clips (%d)" % layer.entries.size())
	var rebuilds: int = layer.rebuilds
	var culls: int = layer.culls
	var shown := 0
	for v in layer._views:
		shown += 1 if v.visible else 0
	_assert(shown < 200, "only the clips near the screen have live views (%d of 200)" % shown)
	var before := _reposition_calls(midi)
	var with_ref := await _scroll_frames_usec(midi, 2000)
	_assert(layer.rebuilds == rebuilds, "scrolling lays out no reference clips (%d layouts)" % (layer.rebuilds - rebuilds))
	_assert(layer.culls - culls < 40, "the near-screen views are re-picked on a coarse step, not per frame (%d in 40 frames)"
			% (layer.culls - culls))
	_assert(_reposition_calls(midi) == before, "scrolling with a reference track repositions no notes")
	print("[perf] wall time per scroll frame: %.2f ms without reference audio, %.2f ms with a 200-clip reference track"
			% [baseline / 1000.0, with_ref / 1000.0])
	_assert(with_ref <= baseline * 2.0 + 2000.0,
			"a scroll frame with 200 reference clips stays close to one without (%.2f vs %.2f ms)"
			% [with_ref / 1000.0, baseline / 1000.0])
	before = _reposition_calls(midi)
	midi.set_horizontal_zoom(midi.grid_helper.pixels_per_beat * 1.5)
	await process_frame
	_assert(layer.rebuilds == rebuilds + 1, "a zoom lays the reference clips out once")
	ce.queue_free()
	await process_frame
	DirAccess.remove_absolute(path)
	DirAccess.remove_absolute(dir)


## Mean wall time per frame (microseconds) over 40 scroll steps starting at `from_px`, with the
## frame-rate cap and the low-processor sleep lifted, so the time is the work done, not pacing.
func _scroll_frames_usec(midi: Object, from_px: int) -> float:
	var cap := Engine.max_fps
	var low := OS.low_processor_usage_mode
	var sleep := OS.low_processor_usage_mode_sleep_usec
	Engine.max_fps = 0
	OS.low_processor_usage_mode = false
	OS.low_processor_usage_mode_sleep_usec = 0  # headless sleeps this long per frame regardless
	await process_frame
	var t0 := Time.get_ticks_usec()
	for i in 40:
		var x := from_px + 20 * (i + 1)
		midi.target_scroll_horizontal = x
		midi.h_scroll.scroll_horizontal = x
		midi.grid_helper.scroll_position = midi.h_scroll.scroll_horizontal
		await process_frame
	var usec := float(Time.get_ticks_usec() - t0) / 40.0
	Engine.max_fps = cap
	OS.low_processor_usage_mode = low
	OS.low_processor_usage_mode_sleep_usec = sleep
	return usec


## Issue 167: a scroll step keeps the lane stems and the context notes. Notes scrolled far off
## screen are hidden, but the editor still finds them.
func _test_scroll_reuses_what_is_drawn() -> void:
	var ctx := await _setup()
	var midi: Object = ctx.midi
	var editor: Object = midi.get_active_note_editor()
	var note: VisualNote = editor.get_all_visual_notes()[0]
	midi.target_scroll_vertical = note.position.y - 200.0
	midi.scroll_vertical = roundi(midi.target_scroll_vertical)
	await process_frame
	await process_frame
	midi.value_stems()
	var builds: int = midi.stems_builds
	var draws: int = midi.context_layer.draws
	for i in 5:
		midi.target_scroll_horizontal = 20.0 * (i + 1)
		midi.h_scroll.scroll_horizontal = 20 * (i + 1)
		midi.grid_helper.scroll_position = midi.h_scroll.scroll_horizontal
		await process_frame
		midi.value_stems()
	_assert(midi.stems_builds == builds, "scrolling builds no stems (%d builds)" % (midi.stems_builds - builds))
	_assert(midi.context_layer.draws == draws, "a short scroll redraws no context notes (%d draws)" % (midi.context_layer.draws - draws))

	_assert(note.visible, "a note on screen is shown")
	var far: int = int(midi.h_scroll.size.x * 3.0)
	editor.custom_minimum_size.x = far * 2.0
	await process_frame
	midi.target_scroll_horizontal = far
	midi.h_scroll.scroll_horizontal = far
	midi.grid_helper.scroll_position = midi.h_scroll.scroll_horizontal
	await process_frame
	await process_frame
	_assert(not note.visible and note.plays, "a note far off screen is hidden but still plays")
	_assert(note in editor.get_all_visual_notes(), "the editor still lists it")
	_assert(editor._get_note_at_position(note.get_rect().get_center()) == note, "hit-testing still finds it")
	midi.target_scroll_horizontal = 0.0
	midi.h_scroll.scroll_horizontal = 0
	midi.grid_helper.scroll_position = 0.0
	await process_frame
	await process_frame
	_assert(note.visible, "it shows again when scrolled back")
	ctx.clip_editor.queue_free()
	await process_frame
