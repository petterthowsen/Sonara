# test_clip_editor_track_list.gd
# Headless tests for the clip editor track list (spec 007): the TrackToggleState model and,
# in later phases, the list, note editor and ClipEditor integration.
# Run: godot --headless --path Godot -s tests/test_clip_editor_track_list.gd -- --test
extends TestBase


func suite_name() -> String:
	return "Clip editor track list tests"


var _track_script: GDScript
var _state_script: GDScript
var _project_script: GDScript
var _list_scene: PackedScene
var _item_scene: PackedScene
var _instance_script: GDScript
var _clip_editor_scene: PackedScene


func run_tests() -> void:
	_track_script = load("res://data/Track.gd")
	_state_script = load("res://clip_editor/tracklist/TrackToggleState.gd")
	_project_script = load("res://data/Project.gd")
	_list_scene = load("res://clip_editor/tracklist/ClipEditorTrackList.tscn")
	_item_scene = load("res://clip_editor/tracklist/ClipEditorTrackListItem.tscn")
	_instance_script = load("res://data/ClipInstance.gd")
	_clip_editor_scene = load("res://clip_editor/ClipEditor.tscn")
	_test_toggle_state_solo()
	_test_toggle_state_editable()
	await _test_item_style()
	await _test_list_all_instrument_tracks()
	await _test_hidden_tracks_not_listed()
	await _test_drag_paint()
	await _test_hidden_track_not_drawn()
	await _test_cross_track_note_press()
	await _test_initial_states()
	await _test_selection_follows_editability()
	await _test_header_clip_name()
	await _test_global_toggles()
	await _test_note_track_picker()
	await _test_clip_strip_follows_mode()
	await _test_focus_editor_follows_instances()
	await _test_track_lock()


func _tracks(n: int) -> Array:
	var out: Array = []
	for i in n:
		out.append(_track_script.new(i + 2))
	return _typed(out)


## Builds an Array[Track] (the model's signatures are typed) from plain elements.
func _typed(items: Array) -> Array:
	return Array(items, TYPE_OBJECT, &"RefCounted", _track_script)


func _vis(state: Object, tracks: Array) -> Array:
	return tracks.map(func(t): return state.is_on(t, 0))


func _test_toggle_state_solo() -> void:
	var V := 0  # TrackToggleState.Kind.VISIBLE
	var E := 1  # TrackToggleState.Kind.EDITABLE
	var t: Array = _tracks(3)
	var s: Object = _state_script.new()
	s.init_from_selection(t, _typed([t[0], t[1]]))
	_assert(_vis(s, t) == [true, true, false], "init_from_selection: selected visible, others hidden")

	# REQ-025 / REQ-026: solo and revert.
	s.toggle_solo(t[2], V)
	_assert(_vis(s, t) == [false, false, true], "solo C: only C visible")
	_assert(s.soloed_track(V) == t[2], "solo C: soloed_track is C")
	_assert(s.soloed_track(E) == null, "solo visible leaves edit kind unsoloed")
	s.toggle_solo(t[2], V)
	_assert(_vis(s, t) == [true, true, false], "solo C again: states restored")
	_assert(s.soloed_track(V) == null, "revert ends the solo")

	# REQ-027: solo moves and keeps the original snapshot.
	s.toggle_solo(t[0], V)
	s.toggle_solo(t[1], V)
	_assert(s.soloed_track(V) == t[1], "solo moved to B")
	_assert(_vis(s, t) == [false, true, false], "moved solo: only B visible")
	s.toggle_solo(t[1], V)
	_assert(_vis(s, t) == [true, true, false], "revert after move restores pre-first-solo states")

	# REQ-027: plain click ends solo, keeps current states.
	s.toggle_solo(t[0], V)
	s.set_on(t[1], V, true)
	_assert(_vis(s, t) == [true, true, false], "plain click during solo: A and B visible")
	_assert(s.soloed_track(V) == null, "plain click ends the solo")

	# Setting the value a track already has does not end the solo (drag-paint safety).
	s.toggle_solo(t[0], V)
	s.set_on(t[1], V, false)
	_assert(s.soloed_track(V) == t[0], "no-op set_on keeps the solo")

	# Kinds are independent.
	s.toggle_solo(t[2], E)
	_assert(s.soloed_track(V) == t[0] and s.soloed_track(E) == t[2], "kinds soloed independently")

	# Removing the soloed track restores the snapshot and ends the solo.
	var s2: Object = _state_script.new()
	s2.init_from_selection(t, _typed([t[0], t[1]]))
	s2.toggle_solo(t[2], V)
	var rest: Array = _typed([t[0], t[1]])
	s2.set_tracks(rest)
	_assert(s2.soloed_track(V) == null, "removing soloed track ends solo")
	_assert(_vis(s2, rest) == [true, true], "removing soloed track restores snapshot")


func _test_toggle_state_editable() -> void:
	var V := 0  # TrackToggleState.Kind.VISIBLE
	var E := 1  # TrackToggleState.Kind.EDITABLE
	var t: Array = _tracks(3)
	var s: Object = _state_script.new()
	s.set_tracks(t)
	_assert(not s.is_on(t[0], V) and not s.is_on(t[0], E), "new tracks start hidden and not editable")

	s.set_on(t[0], V, true)
	s.set_on(t[0], E, true)
	_assert(s.is_editable(t[0]), "visible + edit flag => editable")
	s.set_on(t[0], V, false)
	_assert(not s.is_editable(t[0]), "hidden => not editable")
	_assert(s.is_on(t[0], E), "edit flag kept while hidden")
	s.set_on(t[0], V, true)
	_assert(s.is_editable(t[0]), "shown again => edit flag applies again")

	# first_editable follows the order given.
	s.set_on(t[2], V, true)
	s.set_on(t[2], E, true)
	_assert(s.first_editable(t) == t[0], "first_editable: list order")
	var rev: Array = _typed([t[2], t[1], t[0]])
	_assert(s.first_editable(rev) == t[2], "first_editable: respects given order")
	s.set_on(t[0], E, false)
	s.set_on(t[2], E, false)
	_assert(s.first_editable(t) == null, "first_editable: null when none")

	# set_all / all_on drive the header toggles.
	s.set_on(t[1], V, false)
	_assert(not s.all_on(t, V), "all_on: false when one track is off")
	s.toggle_solo(t[0], V)
	s.set_all(t, V, true)
	_assert(s.all_on(t, V) and s.soloed_track(V) == null, "set_all turns every track on and ends a solo")
	s.set_all(t, V, false)
	_assert(not s.is_on(t[0], V) and not s.is_on(t[2], V), "set_all turns every track off")
	_assert(not s.all_on(_typed([]), V), "all_on: false for an empty list")

	# set_tracks keeps known states and drops removed tracks.
	s.set_on(t[1], V, true)
	var sub: Array = _typed([t[1]])
	s.set_tracks(sub)
	_assert(s.is_on(t[1], V), "set_tracks keeps known track state")
	_assert(not s.is_on(t[0], V), "set_tracks drops removed track")


## Project with `instruments` instrument tracks (named A, B, C...) and `audio` audio tracks.
func _make_project(instruments: int, audio: int = 0) -> Object:
	var project: Object = _project_script.new()
	for i in instruments:
		project.create_bare_track(char(65 + i), 1)  # Track.TrackType.INSTRUMENT
	for i in audio:
		project.create_bare_track("Audio%d" % i, 0)  # Track.TrackType.AUDIO
	return project


func _make_list(project: Object, state: Object) -> Node:
	var list: Node = _list_scene.instantiate()
	root.add_child(list)
	# The headless window is tiny; the scroll view needs room to show every item.
	list.set_anchors_preset(Control.PRESET_TOP_LEFT)
	list.size = Vector2(300, 600)
	list.set_toggle_state(state)
	list.set_project(project)
	await process_frame
	await process_frame
	return list


func _item_for(list: Node, track: Object) -> Node:
	for ti in list.items.get_children():
		if ti.track == track:
			return ti
	return null


func _test_item_style() -> void:
	var project := _make_project(2)
	var a: Object = project.tracks[0]
	var b: Object = project.tracks[1]
	var state: Object = _state_script.new()
	state.set_tracks(_typed([a, b]))
	var ia: Node = _item_scene.instantiate()
	var ib: Node = _item_scene.instantiate()
	root.add_child(ia)
	root.add_child(ib)
	ia.track = a
	ib.track = b
	ia.set_selected(true)
	await process_frame

	var sa: StyleBoxFlat = ia.get_theme_stylebox("panel")
	var sb: StyleBoxFlat = ib.get_theme_stylebox("panel")
	_assert(sa.border_color == UiColors.role(&"border_selected"), "selected item has the neutral selection border")
	_assert(sb.border_color != UiColors.role(&"border_selected"), "unselected item has a soft border")
	_assert(sa.border_width_left == 1, "selected border is the 1 px card border")
	_assert(sa.bg_color.a == 1.0 and sb.bg_color.a < 1.0, "unselected background is translucent")

	ia.refresh_toggles(state)
	_assert(ia.visible_toggle.icon == ia.EYE_OFF, "hidden track shows eye-off")
	_assert(ia.edit_toggle.icon == ia.PENCIL_OFF, "not editable shows pencil-off")
	_assert(ia.edit_toggle.modulate.a < 1.0, "edit toggle dimmed while hidden")
	state.set_on(a, 0, true)
	state.set_on(a, 1, true)
	ia.refresh_toggles(state)
	_assert(ia.visible_toggle.icon == ia.EYE_ON and ia.edit_toggle.icon == ia.PENCIL_ON,
		"visible + editable shows eye and pencil")
	_assert(ia.edit_toggle.modulate.a == 1.0, "edit toggle not dimmed while visible")

	state.toggle_solo(a, 0)
	ia.refresh_toggles(state)
	ib.refresh_toggles(state)
	_assert(ia.visible_toggle.get_theme_color("icon_normal_color") == UiColors.role(&"solo"),
		"soloed visibility toggle uses the solo colour")
	_assert(ia.edit_toggle.get_theme_color("icon_normal_color") != UiColors.role(&"solo"),
		"edit toggle not in solo colour when only visibility is soloed")
	_assert(ib.visible_toggle.get_theme_color("icon_normal_color") != UiColors.role(&"solo"),
		"other item not in solo colour")

	# Toggle press reports kind and shift, and does not emit `pressed`.
	var got: Array = []
	var pressed_count := [0]
	ia.toggle_pressed.connect(func(kind, shift): got.append([kind, shift]))
	ia.pressed.connect(func(_s): pressed_count[0] += 1)
	var ev := InputEventMouseButton.new()
	ev.button_index = MOUSE_BUTTON_LEFT
	ev.pressed = true
	ev.shift_pressed = true
	ia._on_toggle_gui_input(ev, 1)
	_assert(got == [[1, true]], "toggle press emits (kind, shift)")
	_assert(pressed_count[0] == 0, "toggle press does not select the item")
	ia.queue_free()
	ib.queue_free()


func _test_list_all_instrument_tracks() -> void:
	var project := _make_project(3, 1)
	var state: Object = _state_script.new()
	var list := await _make_list(project, state)
	# Audio tracks are listed too: track mode shows them in the audio view (spec 062 REQ-016).
	_assert(list.listed_tracks().size() == 4, "lists the 3 instrument tracks and the audio track")
	_assert(list.items.get_child_count() == 4, "one item per listed track (no placeholder)")
	var folder: Object = project.create_bare_track("F", 2)  # Track.TrackType.FOLDER
	await process_frame
	_assert(not list.listed_tracks().has(folder), "a folder is not listed")

	var changes := [0]
	list.tracks_changed.connect(func(): changes[0] += 1)
	var d: Object = project.create_bare_track("D", 1)
	await process_frame
	_assert(list.listed_tracks().has(d) and list.listed_tracks().size() == 5, "follows a track add")
	_assert(changes[0] >= 1, "tracks_changed emitted on add")

	var b: Object = project.tracks[1]
	list.select_track_no_signal(b)
	project.create_bare_track("E", 1)
	await process_frame
	_assert(list.selected_track == b, "selection kept across a rebuild")
	_assert(_item_for(list, b)._selected, "selected item still highlighted after rebuild")

	project.remove_track(b.id)
	await process_frame
	_assert(not list.listed_tracks().has(b), "follows a track remove")
	_assert(list.selected_track == null, "selection dropped when its track is removed")
	list.queue_free()


func _test_hidden_tracks_not_listed() -> void:
	var project := _make_project(3)
	var list := await _make_list(project, _state_script.new())
	var b: Object = project.tracks[1]
	b.set_hidden(true)
	project.notify_item_visibility_changed()
	await process_frame
	await process_frame
	_assert(list.listed_tracks().size() == 2 and not list.listed_tracks().has(b), "hidden track is not listed")
	project.set_arranger_view("show_hidden", true)
	await process_frame
	await process_frame
	_assert(list.listed_tracks().has(b), "listed again when the arranger shows hidden tracks")
	project.set_arranger_view("show_hidden", false)
	b.set_hidden(false)
	project.notify_item_visibility_changed()
	await process_frame
	await process_frame
	_assert(list.listed_tracks().has(b), "listed again when unhidden")
	list.queue_free()


func _test_drag_paint() -> void:
	var project := _make_project(3)
	var a: Object = project.tracks[0]
	var b: Object = project.tracks[1]
	var c: Object = project.tracks[2]
	var state: Object = _state_script.new()
	state.set_tracks(_typed([a, b, c]))
	var list := await _make_list(project, state)

	# Press on A's eye (off -> on), drag over B and C, release.
	list._on_item_toggle_pressed(0, false, a)
	_assert(state.is_on(a, 0), "press turns A's eye on")
	for t in [b, c]:
		var r: Rect2 = _item_for(list, t).get_global_rect()
		var m := InputEventMouseMotion.new()
		m.global_position = r.get_center()
		list._input(m)
	_assert(state.is_on(b, 0) and state.is_on(c, 0), "dragging paints B and C on")

	# Dragging back over B does not flip it.
	var mb := InputEventMouseMotion.new()
	mb.global_position = _item_for(list, b).get_global_rect().get_center()
	list._input(mb)
	_assert(state.is_on(b, 0), "revisiting an item does not flip it")

	var up := InputEventMouseButton.new()
	up.button_index = MOUSE_BUTTON_LEFT
	up.pressed = false
	list._input(up)
	state.set_on(c, 0, false)
	var mc := InputEventMouseMotion.new()
	mc.global_position = _item_for(list, c).get_global_rect().get_center()
	list._input(mc)
	_assert(not state.is_on(c, 0), "motion after release paints nothing")

	# Plain press on an "on" toggle paints "off".
	list._on_item_toggle_pressed(0, false, a)
	_assert(not state.is_on(a, 0), "press on an on toggle turns it off")
	list._input(up)

	# Shift press solos and starts no paint.
	list._on_item_toggle_pressed(0, true, b)
	_assert(state.soloed_track(0) == b, "shift+press solos the track")
	var mc2 := InputEventMouseMotion.new()
	mc2.global_position = _item_for(list, c).get_global_rect().get_center()
	list._input(mc2)
	_assert(not state.is_on(c, 0), "shift+press does not paint")

	# Plain press during a solo ends it and applies normally.
	list._on_item_toggle_pressed(0, false, a)
	_assert(state.soloed_track(0) == null and state.is_on(a, 0) and state.is_on(b, 0),
		"plain press during solo ends it and keeps states")
	list._input(up)
	list.queue_free()


func _typed_instances(items: Array) -> Array:
	return Array(items, TYPE_OBJECT, &"RefCounted", _instance_script)


## Two instrument tracks A and B, each with one clip instance at tick 0. A has notes at pitch
## 60 and 64, B at 60 (same spot as A's) and 72. Returns {project, a, b, ci_a, ci_b, midi, clip_editor}.
func _make_midi_setup() -> Dictionary:
	var project: Object = _project_script.new()
	var out := {"project": project}
	for key in ["a", "b"]:
		var pair: Dictionary = project.create_instrument_track(key.to_upper())
		var clip: Object = project.create_clip("Clip" + key)
		project.add_clip(clip)
		var ci: Object = pair.track.create_clip_instance(clip, 0, 3840)
		var pitches := [60, 64] if key == "a" else [60, 72]
		for pitch in pitches:
			clip.add_midi_note(project.allocate_note_id(), pitch, MidiNoteData.from_midi_velocity(100), 0, 480)
		out[key] = pair.track
		out["ci_" + key] = ci
	var clip_editor: Control = _clip_editor_scene.instantiate()
	root.add_child(clip_editor)
	out["clip_editor"] = clip_editor
	out["midi"] = clip_editor.midi_editor
	await process_frame
	await process_frame
	return out


## Global centre of a note of `track` that the context layer draws (no node exists for it).
func _context_note_center(midi: Object, track: Object, pitch: int) -> Vector2:
	for ci in track.clip_instances:
		for nd in ci.clip.midi_notes:
			if nd.note == pitch:
				# Loaded at run time: naming the class here would compile it before the autoloads exist.
				var placement: Object = load("res://clip_editor/note_editor/NotePlacement.gd")
				var rect: Rect2 = placement.note_rect(nd, ci.content_origin_ticks(), midi.lane_layout, midi.grid_helper)
				return midi.context_layer.get_global_transform() * rect.get_center()
	return Vector2(-99999, -99999)


func _note_center(editor: Object, pitch: int) -> Vector2:
	for vn in editor.get_all_visual_notes():
		if vn.midi_note_data.note == pitch:
			return vn.get_global_rect().get_center()
	return Vector2(-99999, -99999)


func _mouse_button(gp: Vector2, button: int, pressed: bool) -> InputEventMouseButton:
	var ev := InputEventMouseButton.new()
	ev.button_index = button
	ev.pressed = pressed
	ev.global_position = gp
	ev.position = gp
	return ev


func _test_hidden_track_not_drawn() -> void:
	var setup := await _make_midi_setup()
	var midi: Object = setup.midi
	var a: Object = setup.a
	var b: Object = setup.b
	var clips := _typed_instances([setup.ci_a, setup.ci_b])
	midi.bind_to_clips(clips, _typed([a, b]))
	await process_frame
	await process_frame
	var editor: Object = midi.note_editors[0]
	_assert(midi.note_editors.size() == 1, "track mode has a single note editor")
	_assert(midi._editor_track(editor) == a, "the editor shows the active track A")
	_assert(midi.context_layer.excluded_track == a and midi.context_layer.track_count() == 2,
		"the context layer knows both tracks and skips the active one")

	# Selection on A must survive B being hidden.
	var first_note: Array[VisualNote] = [editor.get_all_visual_notes()[0]]
	editor.selection_manager.select_visuals(first_note)
	midi.set_track_views(_typed([a]), clips)
	await process_frame
	_assert(midi.context_layer.track_count() == 1, "hiding B leaves it out of the layer")
	_assert(midi._editor_track(editor) == a, "A keeps its editor")
	_assert(editor.selection_model.size() == 1, "A's note selection survives hiding B")
	_assert(midi.note_editors[0] == editor, "the scene editor stays first")
	_assert(editor.get_all_visual_notes().size() == 2, "only A's 2 notes have nodes")

	midi.set_track_views(_typed([]), clips)
	await process_frame
	_assert(midi.note_editors[0] == editor and not editor.visible and midi._editor_track(editor) == null,
		"with nothing visible the scene editor is kept but hidden and unbound")

	midi.set_track_views(_typed([a, b]), clips)
	await process_frame
	await process_frame
	_assert(editor.visible and midi._editor_track(editor) == a and editor.get_all_visual_notes().size() == 2,
		"showing the tracks again draws A's 2 notes")
	_assert(midi.context_layer.track_count() == 2, "and B is back in the layer")

	# Dimming: editable 0.85, visible but not editable 0.5; only editable tracks can be hit.
	midi.editable_tracks = _typed([a])
	midi.focus_track = a
	_assert(editor.modulate.a == 1.0, "active editor is fully opaque")
	_assert(midi.context_layer.alpha_for(b) == 0.5, "visible non-editable track is dimmed to 0.5")
	midi.editable_tracks = _typed([a, b])
	_assert(is_equal_approx(midi.context_layer.alpha_for(b), 0.85), "editable inactive track is 0.85")
	setup.clip_editor.queue_free()
	await process_frame


func _test_cross_track_note_press() -> void:
	var setup := await _make_midi_setup()
	var midi: Object = setup.midi
	var a: Object = setup.a
	var b: Object = setup.b
	var clips := _typed_instances([setup.ci_a, setup.ci_b])
	midi.bind_to_clips(clips, _typed([a, b]))
	midi.set_track_views(_typed([a, b]), clips)
	midi.editable_tracks = _typed([a, b])
	midi.focus_track = a
	await process_frame
	await process_frame
	var editor: Object = midi.note_editors[0]

	var picked: Array = []
	midi.note_track_picked.connect(func(t): picked.append(t))

	# Overlapping notes (both tracks have pitch 60 at tick 0): the active track wins (REQ-035).
	var hit: Dictionary = midi._note_hit(_note_center(editor, 60))
	_assert(hit.has("editor") and hit.visual.midi_note_data in setup.ci_a.clip.midi_notes,
		"overlapping notes: the active track's note is hit first")
	var hit_b: Dictionary = midi._note_hit(_context_note_center(midi, b, 72))
	_assert(hit_b.get("track") == b and hit_b.data.note == 72 and hit_b.instance == setup.ci_b,
		"B's note is found in the data: track, instance and note")
	midi.focus_track = b
	hit = midi._note_hit(_note_center(editor, 60))
	_assert(hit.has("editor") and hit.visual.midi_note_data in setup.ci_b.clip.midi_notes,
		"overlapping notes: after switching, B's note wins")
	midi.focus_track = a

	# Pressing B's own note picks B (REQ-033, REQ-034) and carries on as a press on that note.
	var gp := _context_note_center(midi, b, 72)
	midi._handle_left_mouse_press(editor.make_canvas_position_local(gp), _mouse_button(gp, MOUSE_BUTTON_LEFT, true))
	_assert(midi.focus_track == b, "pressing B's note selects B")
	_assert(picked == [b], "note_track_picked emitted with B")
	_assert(midi._editor_track(editor) == b, "the note editor is now bound to B")
	# Drag or resize, depending on where the real (headless) mouse happens to be over the note.
	var grabbed: VisualNote = editor.dragging_note if editor.dragging_note else editor.resizing_note
	_assert(grabbed != null and grabbed.midi_note_data in setup.ci_b.clip.midi_notes and grabbed.midi_note_data.note == 72,
		"the press carries on as a gesture on B's note")
	midi._handle_left_mouse_release(editor.make_canvas_position_local(gp), _mouse_button(gp, MOUSE_BUTTON_LEFT, false))
	_assert(midi.get_active_note_editor() == editor, "B's editor is now active")

	# The next empty-space press places on B (REQ-036).
	var count_before: int = setup.ci_b.clip.midi_notes.size()
	var empty_gp := _note_center(editor, 72) + Vector2(0, midi.note_height * 5)
	midi._handle_left_mouse_press(editor.make_canvas_position_local(empty_gp), _mouse_button(empty_gp, MOUSE_BUTTON_LEFT, true))
	midi._handle_left_mouse_release(editor.make_canvas_position_local(empty_gp), _mouse_button(empty_gp, MOUSE_BUTTON_LEFT, false))
	_assert(setup.ci_b.clip.midi_notes.size() == count_before + 1, "empty-space press places a note on B")
	_assert(picked == [b], "an empty-space press does not emit note_track_picked")

	# Right-press erases B's note while A stays selected (REQ-037).
	midi.focus_track = a
	picked.clear()
	gp = _context_note_center(midi, b, 72)
	var n_b: int = setup.ci_b.clip.midi_notes.size()
	midi._handle_right_mouse_press(editor.make_canvas_position_local(gp), _mouse_button(gp, MOUSE_BUTTON_RIGHT, true))
	midi._handle_right_mouse_release()
	_assert(setup.ci_b.clip.midi_notes.size() == n_b - 1, "right-press erased B's note")
	_assert(midi.focus_track == a and picked.is_empty(), "erasing does not switch tracks")
	_assert(midi._note_hit(gp).get("track") != b or midi._note_hit(gp).data.note != 72, "the erased note can't be hit any more")

	# The editor itself only knows its own track (REQ-038 was superseded by docs/multi-track-note-editing-plan.md).
	var boxed: Array = editor.get_notes_in_box(Rect2(-100000, -100000, 200000, 200000))
	var only_a := true
	for vn in boxed:
		if not editor.is_ancestor_of(vn) or vn.midi_note_data not in setup.ci_a.clip.midi_notes:
			only_a = false
	_assert(only_a and boxed.size() == editor.get_all_visual_notes().size(), "the note editor's own box query covers only A's notes (selecting across tracks goes through MidiEditor._notes_in_box)")

	# A non-editable B is not hit (REQ-039).
	midi.editable_tracks = _typed([a])
	var hit_b_any := false
	for nd in setup.ci_b.clip.midi_notes:
		var h: Dictionary = midi._note_hit(_context_note_center(midi, b, nd.note))
		if h.get("track") == b:
			hit_b_any = true
	_assert(not hit_b_any, "a visible but non-editable track's notes are not hit")

	# No selected track: no active editor, so nothing to place on (REQ-031).
	midi.focus_track = null
	_assert(midi.get_active_note_editor() == null, "track mode with no selected track has no active editor")
	setup.clip_editor.queue_free()
	await process_frame


## A ClipEditor over a project with `n` instrument tracks A, B, C... each with one clip instance
## (one note) at tick 0. Returns {project, tracks, cis, editor, midi}.
func _make_editor_setup(n: int) -> Dictionary:
	var project: Object = _project_script.new()
	var tracks: Array = []
	var cis: Array = []
	for i in n:
		var pair: Dictionary = project.create_instrument_track(char(65 + i))
		var clip: Object = project.create_clip("Clip" + char(65 + i))
		project.add_clip(clip)
		cis.append(pair.track.create_clip_instance(clip, 0, 3840))
		clip.add_midi_note(project.allocate_note_id(), 60, MidiNoteData.from_midi_velocity(100), 0, 480)
		tracks.append(pair.track)
	var editor: Control = _clip_editor_scene.instantiate()
	root.add_child(editor)
	await process_frame
	await process_frame
	return {"project": project, "tracks": tracks, "cis": cis, "editor": editor, "midi": editor.midi_editor}


## Opens the clip editor in track mode on the clips at `indices`, like an arranger selection.
func _open_track_mode(setup: Dictionary, indices: Array) -> void:
	var picked: Array = indices.map(func(i): return setup.cis[i])
	setup.editor.pending_clips = _typed_instances(picked)
	setup.editor.pending_multi_track = true
	setup.editor._bind_pending_clips()
	await process_frame
	await process_frame


## The tracks the clip editor shows: the visible ones, the active one in the note editor and
## the rest in the context layer.
func _editor_tracks(midi: Object) -> Array:
	return midi._view_tracks.duplicate()


func _test_initial_states() -> void:
	var setup := await _make_editor_setup(3)
	var ce: Object = setup.editor
	var t: Array = setup.tracks
	await _open_track_mode(setup, [0, 2])
	var st: Object = ce.track_toggles
	_assert(ce.track_selector.listed_tracks().size() == 3, "the list shows all 3 instrument tracks")
	_assert(st.is_editable(t[0]) and st.is_editable(t[2]), "selected tracks A and C start visible and editable")
	_assert(not st.is_on(t[1], 0) and not st.is_on(t[1], 1), "unselected track B starts hidden and not editable")
	var drawn := _editor_tracks(setup.midi)
	_assert(drawn.size() == 2 and drawn.has(t[0]) and drawn.has(t[2]) and not drawn.has(t[1]),
		"only A and C are shown")
	_assert(setup.midi.focus_track == t[0], "the first selected track is the active one")
	_assert(setup.midi.editable_tracks.size() == 2, "MidiEditor knows the editable tracks")

	# Re-entry with no new selection keeps the states.
	st.set_on(t[2], 0, false)
	ce.track_mode_toggle.button_pressed = false
	await process_frame
	ce.track_mode_toggle.button_pressed = true
	await process_frame
	await process_frame
	_assert(not st.is_on(t[2], 0) and st.is_editable(t[0]) and not st.is_on(t[1], 0),
		"re-entering track mode keeps the previous states")
	_assert(not _editor_tracks(setup.midi).has(t[2]), "and C stays undrawn")

	# A new selection resets them.
	await _open_track_mode(setup, [1])
	_assert(st.is_editable(t[1]) and not st.is_on(t[0], 0) and not st.is_on(t[2], 0),
		"a new selection resets the states from it")
	ce.queue_free()
	await process_frame


func _test_selection_follows_editability() -> void:
	var setup := await _make_editor_setup(3)
	var ce: Object = setup.editor
	var midi: Object = setup.midi
	var t: Array = setup.tracks
	await _open_track_mode(setup, [0, 1])
	var st: Object = ce.track_toggles
	var emitted: Array = []
	ce.track_mode_track_selected.connect(func(tr): emitted.append(tr))

	_assert(midi.focus_track == t[0], "A starts selected")
	st.toggle_solo(t[1], 1)
	_assert(midi.focus_track == t[1], "soloing B's edit toggle selects B")
	_assert(ce.track_selector.selected_track == t[1], "the list highlight follows")
	st.toggle_solo(t[1], 1)

	# Selecting hidden C makes it visible and editable (REQ-030).
	_assert(not st.is_on(t[2], 0), "C starts hidden")
	ce.track_selector._on_item_pressed(false, t[2])
	_assert(st.is_on(t[2], 0) and st.is_on(t[2], 1), "selecting C makes it visible and editable")
	_assert(midi.focus_track == t[2] and _editor_tracks(midi).has(t[2]), "C is active and drawn")
	_assert(emitted.has(t[2]), "track_mode_track_selected emitted for C")

	# Hiding the selected track moves the selection to the first editable one. A plain click left
	# C as the only editable track, so make A editable again first.
	st.set_on(t[0], 1, true)
	st.set_on(t[2], 0, false)
	_assert(midi.focus_track == t[0], "hiding the selected track selects the first editable")

	# Nothing editable: no selection, and a press on empty space places nothing.
	for tr in t:
		st.set_on(tr, 1, false)
	_assert(midi.focus_track == null and ce.track_selector.selected_track == null, "no editable track: no selection")
	var notes_before := 0
	for ci in setup.cis:
		notes_before += ci.clip.midi_notes.size()
	var gp: Vector2 = midi.note_area.global_position + Vector2(300, 200)
	var ev := _mouse_button(gp, MOUSE_BUTTON_LEFT, true)
	midi._handle_note_editing_mouse_button(ev)
	var notes_after := 0
	for ci in setup.cis:
		notes_after += ci.clip.midi_notes.size()
	_assert(notes_after == notes_before, "a press on empty grid space places no note")

	# Removing the selected track moves the selection (REQ-032).
	st.set_on(t[0], 1, true)
	st.set_on(t[1], 1, true)
	_assert(midi.focus_track == t[0], "A is selected again")
	setup.project.remove_track(t[0].id)
	await process_frame
	await process_frame
	_assert(not ce.track_selector.listed_tracks().has(t[0]), "A left the list")
	_assert(midi.focus_track == t[1], "removing the selected track selects another editable one")
	ce.queue_free()
	await process_frame


func _test_header_clip_name() -> void:
	var setup := await _make_editor_setup(2)
	var ce: Object = setup.editor
	var clip: Object = setup.cis[0].clip
	clip.set_name("Bassline")
	ce.pending_clips = _typed_instances([setup.cis[0]])
	ce.pending_multi_track = false
	ce._bind_pending_clips()
	await process_frame
	_assert(ce.clip_name_label.visible and ce.clip_name_label.text == "Bassline", "clip mode header shows the clip name")
	clip.set_name("Bass 2")
	_assert(ce.clip_name_label.text == "Bass 2", "renaming the clip updates the header")
	_assert(ce.track_mode_toggle.icon != null and ce.track_mode_toggle.text == "", "the mode toggle is an icon button")
	_assert(not ce.track_mode_toggle.button_pressed, "the toggle is released in clip mode")
	var tip_clip: String = ce.track_mode_toggle.tooltip_text

	await _open_track_mode(setup, [0, 1])
	_assert(not ce.clip_name_label.visible, "track mode hides the clip name")
	_assert(ce.track_mode_toggle.button_pressed, "the toggle is pressed in track mode")
	_assert(ce.track_mode_toggle.tooltip_text != tip_clip and ce.track_mode_toggle.tooltip_text.contains("Clip"),
		"the tooltip names the mode it switches to")
	ce.queue_free()
	await process_frame


func _test_global_toggles() -> void:
	var setup := await _make_editor_setup(3)
	var ce: Object = setup.editor
	var midi: Object = setup.midi
	var t: Array = setup.tracks
	await _open_track_mode(setup, [0])
	var st: Object = ce.track_toggles
	_assert(st.is_editable(t[0]) and not st.is_on(t[1], 0), "only A starts visible")

	ce.all_visible_toggle.pressed.emit()
	_assert(st.is_on(t[0], 0) and st.is_on(t[1], 0) and st.is_on(t[2], 0), "global eye turns every track on")
	_assert(_editor_tracks(midi).size() == 3, "all three tracks are drawn")
	ce.all_visible_toggle.pressed.emit()
	_assert(not st.is_on(t[0], 0) and not st.is_on(t[1], 0), "global eye again turns every track off")
	_assert(midi.focus_track == null, "with everything hidden nothing is selected")

	ce.all_editable_toggle.pressed.emit()
	_assert(st.is_on(t[1], 1) and st.is_on(t[2], 1), "global pencil turns every edit toggle on")
	ce.all_visible_toggle.pressed.emit()
	_assert(midi.focus_track == t[0], "showing everything selects the first editable track")
	ce.all_editable_toggle.pressed.emit()
	_assert(st.is_editable(t[0]) and midi.focus_track == t[0], "global pencil again keeps the selected track editable")
	_assert(not st.is_on(t[1], 1) and not st.is_on(t[2], 1), "and turns every other track's editing off")

	# The list scrolls, and the header icons follow the state.
	_assert(ce.track_selector.scroll is ScrollContainer and ce.track_selector.items.get_parent() == ce.track_selector.scroll,
		"the items live in a ScrollContainer")
	_assert(ce.all_visible_toggle.icon == load("res://assets/icons/eye.svg"), "global eye shows eye when all are visible")
	ce.queue_free()
	await process_frame


## Naming and switching to the track of a note under the pointer (Shift+right-click).
func _test_note_track_picker() -> void:
	# The headless window is tiny; the list needs room to be clicked.
	var old_size := root.size
	root.size = Vector2i(1400, 900)
	var setup := await _make_editor_setup(3)
	var ce: Object = setup.editor
	ce.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var midi: Object = setup.midi
	var t: Array = setup.tracks
	var clip_c: Object = setup.cis[2].clip
	clip_c.add_midi_note(setup.project.allocate_note_id(), 72, MidiNoteData.from_midi_velocity(100), 0, 480)
	await _open_track_mode(setup, [0])
	var st: Object = ce.track_toggles
	var picker: Object = midi.note_track_picker
	st.set_on(t[1], 0, true)
	await process_frame

	# A (selected) and B both have a note at 60; C is hidden.
	var gp := _context_note_center(midi, t[1], 60)
	_assert(midi._tracks_at(gp) == [t[0], t[1]], "both visible tracks are found, the selected one first")
	_assert(picker.hover_tracks(midi._tracks_at(gp), t[0], midi.editable_tracks) == [t[0], t[1]],
		"hovering lists every track at the spot")
	_assert(picker.hover_tracks(_typed([t[0]]), t[0], midi.editable_tracks).is_empty(), "nothing on the selected track's notes")
	_assert(picker.hover_tracks(_typed([t[1]]), t[0], _typed([t[0], t[1]])).is_empty(), "nothing on an editable track's notes")

	# The list goes right of the pointer, or left of it at the view's edge.
	var view := Vector2(1000, 500)
	var right: Vector2 = picker.list_position(Vector2(100, 60), Vector2(400, 200), view)
	_assert(right == Vector2(400 + picker.POINTER_GAP, 170), "right of the pointer: %s" % right)
	var left: Vector2 = picker.list_position(Vector2(100, 60), Vector2(950, 490), view)
	_assert(left == Vector2(950 - picker.POINTER_GAP - 100, 440), "left of it at the edge, inside the view: %s" % left)

	picker.hover(gp)
	_assert(not picker.is_list_visible(), "the list waits for the pointer to rest")
	picker._refresh_hover()
	_assert(picker.is_list_visible() and not picker.is_picking(), "then it shows, not taking clicks")

	# Two tracks overlap: every pick flips to the other one, like a click in the list.
	var press := _mouse_button(gp, MOUSE_BUTTON_RIGHT, true)
	press.shift_pressed = true
	var notes_before: int = setup.cis[0].clip.midi_notes.size() + setup.cis[1].clip.midi_notes.size()
	midi._handle_note_editing_mouse_button(press)
	_assert(midi.focus_track == t[1] and ce.track_selector.selected_track == t[1], "Shift+right-click switches to B")
	_assert(st.is_editable(t[1]) and not st.is_on(t[0], 1), "B is the only editable track")
	_assert(not picker.is_list_visible(), "switching hides the list")
	midi._handle_note_editing_mouse_button(press)
	_assert(midi.focus_track == t[0], "again switches back to A")
	_assert(setup.cis[0].clip.midi_notes.size() + setup.cis[1].clip.midi_notes.size() == notes_before, "nothing was erased")

	# Three tracks overlap: the menu offers the two others.
	st.set_on(t[2], 0, true)
	midi._handle_note_editing_mouse_button(press)
	_assert(midi.focus_track == t[0] and picker.is_picking(), "several candidates open the list for a click")
	_assert(picker._entries.get_children().map(func(e): return e.text) == ["A", "B", "C"], "it lists every track at the spot")
	picker.clear_hover()
	_assert(picker.is_picking(), "it stays open when the pointer moves onto it")
	# Real input events, so the list has to be on top of the notes to get them.
	await process_frame
	var away := Vector2(1, 1)
	root.push_input(_mouse_button(away, MOUSE_BUTTON_LEFT, true), true)
	root.push_input(_mouse_button(away, MOUSE_BUTTON_LEFT, false), true)
	_assert(not picker.is_list_visible() and midi.focus_track == t[0], "a click elsewhere only closes it")
	# The view may still have been scrolling into place: find the note again.
	press.global_position = _context_note_center(midi, t[1], 60)
	midi._handle_note_editing_mouse_button(press)
	_assert(picker.is_picking(), "it opens again")
	await process_frame
	var on_c: Vector2 = picker._entries.get_child(2).get_global_rect().get_center()
	root.push_input(_mouse_button(on_c, MOUSE_BUTTON_LEFT, true), true)
	root.push_input(_mouse_button(on_c, MOUSE_BUTTON_LEFT, false), true)
	_assert(midi.focus_track == t[2] and not picker.is_list_visible(), "clicking an entry switches to it")

	# With no editable track there is no note editor, but visible notes can still be picked.
	st.set_on(t[2], 1, false)
	_assert(midi.focus_track == null, "nothing is editable")
	press.global_position = _context_note_center(midi, t[2], 72)
	midi._handle_note_editing_mouse_button(press)
	_assert(midi.focus_track == t[2], "a note is picked without an active editor")
	root.size = old_size
	ce.queue_free()
	await process_frame


## The clip strip shows the bound instance in clip mode and the focus track's clips in track mode
## (spec 054); the ruler holds no clip regions in either.
func _test_clip_strip_follows_mode() -> void:
	var setup := await _make_editor_setup(2)
	var ce: Object = setup.editor
	ce.pending_clips = _typed_instances([setup.cis[0]])
	ce.pending_multi_track = false
	ce._bind_pending_clips()
	await process_frame
	var bars: Array = ce.clip_strip.bars()
	_assert(bars.size() == 1 and bars[0].instance == setup.cis[0], "clip mode: the strip shows the bound instance")
	for row in ce.ruler.rulers():
		_assert(not "regions" in row, "clip mode: the ruler draws no clip regions")

	await _open_track_mode(setup, [0, 1])
	bars = ce.clip_strip.bars()
	_assert(bars.size() == 1 and bars[0].instance == setup.cis[0], "track mode: the strip shows the focus track's clips")
	for row in ce.ruler.rulers():
		_assert(not "regions" in row, "track mode: the ruler draws no clip regions")
	setup.midi.focus_track = setup.tracks[1]
	await process_frame
	bars = ce.clip_strip.bars()
	_assert(bars.size() == 1 and bars[0].instance == setup.cis[1], "changing the focus track swaps the strip's bars")
	ce.queue_free()
	await process_frame


## An instance created on the focus track shows up in the focus note editor after a frame, and a
## deleted one goes (spec 054 REQ-027: clips created or deleted from the clip strip).
func _test_focus_editor_follows_instances() -> void:
	var setup := await _make_editor_setup(2)
	await _open_track_mode(setup, [0, 1])
	var track: Object = setup.midi.focus_track
	var editor: Object = setup.midi.note_editors[0]
	var clip: Object = setup.project.create_clip("Late")
	setup.project.add_clip(clip)
	var created: Object = track.create_clip_instance(clip, 3840 * 2, 3840)
	await process_frame
	await process_frame
	_assert(editor.clip_instances.has(created), "a new focus-track instance reaches the focus editor")
	track.remove_clip_instance(created)
	await process_frame
	await process_frame
	_assert(not editor.clip_instances.has(created), "a deleted focus-track instance leaves the focus editor")
	# Make Unique retargets an instance: its notes become the copy's, not the shared clip's.
	var shared: Object = setup.project.create_clip("Shared")
	setup.project.add_clip(shared)
	shared.add_midi_note(setup.project.allocate_note_id(), 60, MidiNoteData.from_midi_velocity(100), 0, 480)
	track.create_clip_instance(shared, 3840 * 2, 3840)
	var made_unique: Object = track.create_clip_instance(shared, 3840 * 3, 3840)
	await process_frame
	await process_frame
	load("res://history/commands/MakeClipUniqueCommand.gd").new(setup.project, made_unique).do()
	await process_frame
	await process_frame
	var shown_for_unique := 0
	for vn in editor.get_all_visual_notes():
		if vn.clip_instance == made_unique:
			shown_for_unique += 1
			_assert(made_unique.clip.midi_notes.has(vn.midi_note_data),
				"a made-unique instance shows its own clip's notes, not the shared clip's")
	_assert(shown_for_unique == 1, "a made-unique instance shows its note once (got %d)" % shown_for_unique)
	setup.midi.focus_track = setup.tracks[1]
	await process_frame
	var other_created: Object = setup.tracks[0].create_clip_instance(clip, 3840 * 4, 3840)
	await process_frame
	_assert(not editor.clip_instances.has(other_created), "instances of a track that is no longer focused are not followed")
	setup.editor.queue_free()
	await process_frame


## Track lock: arranger selections leave the tracks alone, a double-clicked clip selects its track
## and centres its time, and leaving track mode releases the lock.
func _test_track_lock() -> void:
	var setup := await _make_editor_setup(3)
	var ce: Object = setup.editor
	var midi: Object = setup.midi
	var t: Array = setup.tracks
	var late: Object = t[1].create_clip_instance(setup.cis[1].clip, 3840 * 20, 3840)
	_assert(not ce.track_lock_toggle.visible, "no lock button in clip mode")
	await _open_track_mode(setup, [0, 1])
	_assert(ce.track_lock_toggle.visible, "track mode shows the lock button")
	_assert(not ce.open_locked(late, 3840 * 20), "unlocked: a double-click opens the clip the usual way")

	ce.track_lock_toggle.button_pressed = true
	_assert(ce.track_locked, "the button turns the lock on")
	ce._on_editor_clips_selected(_typed_instances([setup.cis[2]]), false)
	await process_frame
	_assert(ce.track_mode and ce.pending_clips.is_empty() and midi.focus_track == t[0],
		"locked: an arranger selection does not rebind the editor")

	var tick := 3840 * 20 + 960
	_assert(ce.open_locked(late, tick), "locked: a double-click is handled by the lock")
	await process_frame
	await process_frame
	_assert(midi.focus_track == t[1] and ce.track_selector.selected_track == t[1], "the clip's track is selected")
	_assert(ce.track_toggles.is_on(t[0], 0), "the other shown tracks stay shown")
	var middle: float = midi.target_scroll_horizontal + midi.h_scroll.size.x * 0.5
	_assert(absf(middle - midi.grid_helper.ticks_to_pixels(tick)) < 1.0, "the clicked time is centred")

	ce.track_mode_toggle.button_pressed = false
	await process_frame
	_assert(not ce.track_locked and not ce.track_lock_toggle.visible, "leaving track mode releases the lock")
	_assert(ce.bound_clip_instance == late, "clip mode opens the clip that was double-clicked")
	ce.queue_free()
	await process_frame
