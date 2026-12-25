# Midi Editor
# 
# Composed of a VPiano (Vertical Piano keys) on the left side
# and NoteLanes, GridRenderer, one NoteEditor and a ContextNotesLayer on the right.
#
# designed to have a ScrollContainer with only vertical scroll enabled
# I.E VPiano, and notte_area nodes are as tall as the keyboard
#
# vertical zoom is handled by inc/dec the note lane/piano key heights in sync
#
# horizontal zoom supported by h_scroll but we handle it
# 
# handles input and delegates to note_editor(s) for multi-track note editing and selection
class_name MidiEditor extends ScrollContainer

var logger := Log.make("MidiEditor")

@onready var v_piano: VPiano = $HBox/VPiano
## Drum View's replacement for the piano keys. Shares VPiano's slot in the HBox;
## exactly one of the two is visible.
@onready var drum_row_header: DrumRowHeader = $HBox/DrumRowHeader
@onready var note_area: Control = $HBox/NoteArea
@onready var note_lanes: NoteLanes = $HBox/NoteArea/NoteLanes
@onready var grid_renderer: GridRenderer = $HBox/NoteArea/GridRenderer

# h_scroll contains the NoteEditor and, behind it, the ContextNotesLayer
@onready var h_scroll: ScrollContainer = $HBox/NoteArea/HScroll
## The NoteEditors. Only ever one, the scene's: in track mode it is bound to focus_track, and
## the other visible tracks are drawn by context_layer. An array so code that loops over
## the editors keeps working.
var note_editors : Array[NoteEditor] = []

## Draws the visible tracks other than focus_track (track mode) without a node per note.
var context_layer := ContextNotesLayer.new()

## The note selection (notes and time range) of this view. The note editor shows and edits it;
## it survives rebinding the editor.
var note_selection := NoteSelectionModel.new()

# Active track.color_changed subscriptions, as [track, callable] pairs, so note
# colors follow the track color while the editor is bound.
var _color_bindings : Array = []

# Track-mode state
var track_mode: bool = false  # True when displaying multiple clips across tracks
## The visible tracks in list order (track mode), and the clips the user opened on them.
var _view_tracks: Array[Track] = []
var _edited_clips: Array[ClipInstance] = []
var focus_track: Track = null:  # Active track in track-mode
	set(value):
		if focus_track != value:
			# The note selection (notes and range) is the view's, so it stays across the switch.
			focus_track = value
			_sync_track_views()
			focus_track_changed.emit()
			# Labels and colours come from the focused track's map (REQ-024).
			if is_inside_tree():
				call_deferred("refresh_note_map")
				# The active editor is the one keyboard shortcuts apply to (the track
				# list isn't focusable), so hand it the focus when the track changes.
				if track_mode and is_visible_in_tree():
					var active := get_active_note_editor()
					if active:
						active.call_deferred("grab_focus")

# Primary note editor (backwards compatibility, first in note_editors array)
var note_editor: NoteEditor:
	get:
		if note_editors.is_empty():
			return null
		return note_editors[0]


## Tracks whose notes can be hit and edited, in track-list order (the priority for overlapping
## notes). Set by ClipEditor from its toggle state; bind_to_clips makes every bound track editable.
## Only the current track has notes to select; the others' notes can be clicked (to switch to
## them) and erased.
var editable_tracks: Array[Track] = []:
	set(value):
		editable_tracks = value
		mark_stems_dirty()
		_update_note_editor_states()
		_drop_unavailable_selection()

const NO_RANGE := Vector2i(-1, -1)


## The tracks whose notes can be selected and edited: visible and editable, in list order.
func selectable_tracks() -> Array[Track]:
	var out: Array[Track] = []
	for t in editable_tracks:
		if _view_tracks.has(t):
			out.append(t)
	return out


## A track that was hidden or stopped being editable takes its notes out of the selection.
func _drop_unavailable_selection() -> void:
	if track_mode:
		note_selection.retain_tracks(selectable_tracks())


## The active editor's time range in song ticks, or NO_RANGE. Clip mode converts from the
## bound instance's clip-content ticks.
func get_selection_range_song() -> Vector2i:
	var active := get_active_note_editor()
	if not active or not note_selection.has_range():
		return NO_RANGE
	return Vector2i(_editor_to_song_ticks(active, note_selection.range.x),
		_editor_to_song_ticks(active, note_selection.range.y))


## Put a song-tick range on the active editor as a bare range (no notes selected), so it
## survives switching tracks and clips. NO_RANGE clears the range.
func apply_selection_range_song(song_range: Vector2i) -> void:
	var active := get_active_note_editor()
	if not active:
		return
	var start := -1
	var end := -1
	if song_range != NO_RANGE:
		start = maxi(0, _song_to_editor_ticks(active, song_range.x))
		end = _song_to_editor_ticks(active, song_range.y)
	active.selection_manager.set_range(start, end)
	if is_inside_tree():
		_update_selection_overlays()


func _editor_to_song_ticks(editor: NoteEditor, ticks: int) -> int:
	if editor.multi_clip_mode or not editor.clip_instance:
		return ticks
	return editor.clip_instance.clip_to_song_ticks(ticks)


func _song_to_editor_ticks(editor: NoteEditor, ticks: int) -> int:
	if editor.multi_clip_mode or not editor.clip_instance:
		return ticks
	return editor.clip_instance.song_to_clip_ticks(ticks)


func get_active_note_editor() -> NoteEditor:
	"""Get the currently active note editor (respects track selection in track-mode)."""
	if not track_mode:
		# Single-clip mode: use first editor
		return note_editor

	# Track-mode: the editor of the selected track; none when no track is selected
	for editor in note_editors:
		if focus_track and _editor_track(editor) == focus_track:
			return editor
	return null


## The track a note editor is bound to (multi-clip: its track, single-clip: its instance's).
func _editor_track(editor: NoteEditor) -> Track:
	if not editor:
		return null
	if editor.multi_clip_mode and editor.track:
		return editor.track
	if editor.clip_instance and editor.clip_instance.track:
		return editor.clip_instance.track
	return null

@onready var playhead: TextureRect = $HBox/NoteArea/Playhead

# overlays help render noteselection boundaries and selection box
@onready var overlays: MidiEditorOverlays = $HBox/NoteArea/Overlays

## Track mode: names the track of the note under the pointer and switches to it.
@onready var note_track_picker: NoteTrackPicker = $HBox/NoteArea/NoteTrackPicker

# Playhead position (in clip-local ticks)
var playhead_ticks: int = -1:
	set(value):
		playhead_ticks = value
		_update_playhead_position()

var grid_helper: GridHelper:
	set(gh):
		if grid_helper != gh:
			logger.info("grid_helper changed: ", gh)
			# Disconnect from old grid_helper if it exists
			if grid_helper and grid_helper.changed.is_connected(_on_grid_helper_changed):
				grid_helper.changed.disconnect(_on_grid_helper_changed)

			if grid_helper and grid_helper.scale_changed.is_connected(update_content_width):
				grid_helper.scale_changed.disconnect(update_content_width)

			grid_helper = gh
			note_lanes.grid_helper = gh
			grid_renderer.set_grid_helper(gh)
			context_layer.grid_helper = gh
			if reference_layer:
				reference_layer.set("grid_helper", gh)
			
			# Update all note editors
			for editor in note_editors:
				if editor:
					editor.grid_helper = gh

			# Connect to new grid_helper's changed signal
			if grid_helper:
				grid_helper.changed.connect(_on_grid_helper_changed)
				grid_helper.scale_changed.connect(update_content_width)
				update_content_width()


# Local cursor position (in ticks) - propagated to NoteEditor(s)
var cursor_position_ticks: int = 0:
	set(value):
		cursor_position_ticks = value
		# Update all note editors
		for editor in note_editors:
			if editor:
				editor.cursor_position_ticks = cursor_position_ticks


## Shared pitch <-> row <-> Y math. Handed to VPiano, NoteLanes, DrumRowHeader and
## every NoteEditor so they all agree on where a pitch sits, exactly as they share
## one GridHelper horizontally. Chromatic in the piano roll, folded in Drum View.
var lane_layout: LaneLayout = LaneLayout.chromatic(20.0)

## Effective note map for the active track's channel, resolved once per change and
## cached (resolving walks the device chain, so never per frame).
var note_map: NoteMap = NoteMap.new()

## Tells us when a derived Auto map may have changed (REQ-004).
var _note_map_watcher := NoteMapWatcher.new()
var _watched_channel: Channel = null

## True while the editor shows Drum View instead of the piano roll.
var drum_view: bool = false:
	set(value):
		if drum_view == value:
			return
		drum_view = value
		_syncing_drum_view = true
		scale_context.drum_view = value
		_syncing_drum_view = false
		_apply_view_mode()

## Shared scale state (spec 026): handed to the lanes, piano header and every note editor.
## ClipEditor fills in the scale and the snap / fold flags; MidiEditor adds Drum View and the
## keyswitch pitches.
var scale_context := ScaleContext.new()
## Set while drum_view is being mirrored into scale_context, so its `changed` doesn't
## trigger a second view-mode switch.
var _syncing_drum_view := false
## Whether the rows currently shown are the scale fold, and which scale they were built for.
var _fold_applied := false
var _fold_scale_key := ""

## Set while a rebuild was deferred because a drag was in progress (REQ-021).
var _rows_dirty := false
## Set while a rebuild is already queued for the end of this frame, so a clip
## edit touching many notes still costs one rebuild.
var _rebuild_queued := false

## The focused track (track mode) changed.
signal focus_track_changed
## A left press hit a note of another editable track; the press switched to that track.
signal note_track_picked(track: Track)

## Emitted whenever the row set or the effective map changed, so ClipEditor can
## refresh the toolbar and the empty-view hint.
signal view_state_changed

## The selected notes of a note editor changed (the toolbar's selection tools follow it).
signal selection_changed

## The user clicked the empty-Drum-View hint (REQ-023).
signal note_map_editor_requested
## A note editor's harmony hotkey wants an option dialog (NoteEditor.harmony_dialog_requested).
signal harmony_dialog_requested(tool: StringName)

## Width of the key column (piano keys or Drum View row names) changed. The value lanes below
## keep their header column the same width so stems line up with the notes.
signal key_column_width_changed(width: float)

## The note under the pointer changed (the note area or a value lane stem), for the
## cross-highlight between the two.
signal hovered_note_changed(note: MidiNoteData)

## The note the pointer is over in the note area or a value lane, or null.
var hovered_note_data: MidiNoteData = null
## Velocity and release of the next note drawn: the last touched note's (shared by the editors).
var next_note_values := NextNoteValues.new()
var _last_hover_mouse := Vector2(-1.0, -1.0)
var _hover_from_area := false
var _last_key_column_width := -1.0

## Hint shown when Drum View has no rows to draw. Built in code because it only
## ever appears in this one state.
var _empty_hint: Button = null

# note height: drives lane_layout.row_height, which v_piano, note_lanes and the
# note editor(s) all read from
var note_height_min := 8
var note_height_max := 40
@export var note_height := 20:
	set(nh):
		if note_height != nh:
			note_height = clamp(nh, note_height_min, note_height_max)
			lane_layout.row_height = note_height
			if is_inside_tree():
				# Note editors resize from the layout's `changed` signal, but they
				# still mirror note_height for their own minimum size bookkeeping.
				for editor in note_editors:
					if editor:
						editor.note_height = note_height

var scroll_speed_notes = 2

@export var scroll_speed_v : int:
	get:
		return scroll_speed_notes * note_height

@export var scroll_speed_h: float = 50.0

# Zoom sensitivity: derived live from the shared scroll-zoom sensitivity setting
# (Settings › Behavior › Zoom), the same one the arranger follows. Vertical keeps
# its own base (pixels added to the row height per tick); the setting scales it.
var zoom_sensitivity_h: float = 1.6  # Horizontal zoom multiplier per scroll tick
var zoom_sensitivity_v: int = 3      # Vertical zoom delta per scroll tick
@export var pan_zoom_sensitivity: float = 0.5  # Zoom factor per pixel of mouse movement when shift+panning (percentage)

# Horizontal scrolling: the note area is at least min_width_bars wide, reaches
# extra_width_bars past the content, and grows by scroll_growth_bars whenever the view
# comes within one viewport of its right edge, so scrolling right never runs out.
@export var min_width_bars: int = 8
@export var extra_width_bars: int = 4
@export var scroll_growth_bars: int = 16

## How far scrolling has grown the note area, in ticks. Only grows; reset on unbind.
var _scroll_extent_ticks: int = 0
## Width in ticks last given to the note editors.
var _content_width_ticks: int = 0
var _content_width_queued := false

# Horizontal zoom limits (pixels per beat)
@export var zoom_min_pixels_per_beat: float = 2.0
@export var zoom_max_pixels_per_beat: float = 4096

# Smooth scrolling: 0 = instant, higher = smoother (0.1-0.3 recommended)
@export var scroll_smoothing: float = 0.2

# Target scroll positions for smooth scrolling
var target_scroll_vertical: float = 0.0
var target_scroll_horizontal: float = 0.0

# Target for smooth horizontal zooming (like the arranger)
var target_pixels_per_beat: float = 0.0

# Horizontal zoom anchor: the (fractional) beat under the cursor stays at _zoom_anchor_x while
# a wheel zoom animates. The scroll is derived from the current zoom every frame instead of
# being lerped separately, otherwise scroll and zoom disagree mid-animation and the view jitters.
# Beat 0 at x 0 locks the view to the origin.
var _zoom_anchor_active: bool = false
var _zoom_anchor_beat: float = 0.0
var _zoom_anchor_x: float = 0.0

# Middle mouse button panning state
var is_panning: bool = false
var pan_start_mouse_pos: Vector2 = Vector2.ZERO
var pan_start_scroll_v: float = 0.0
var pan_start_scroll_h: float = 0.0
var pan_start_pixels_per_beat: float = 0.0
var pan_start_h_scroll_mouse_pos: Vector2 = Vector2.ZERO  # Mouse pos relative to h_scroll when pan started

# The clip instance that opened this editor (for context, not edited directly)
var clip_instance: ClipInstance = null

## When on, clicking (or placing/dragging) a note plays it on the track's instrument.
var audition_enabled := false:
	set(on):
		audition_enabled = on
		if not on:
			_stop_preview_note()

# The one note currently previewed (piano key or audition), -1 when silent.
var _preview_note := -1
var _preview_channel_id := -1

# Convenience to get the Clip of clip_instance
var clip: Clip:
	get:
		return clip_instance.clip if clip_instance else null
	set(clip):
		pass

func _ready():
	mouse_exited.connect(func(): _update_note_hover(false))
	mouse_exited.connect(note_track_picker.clear_hover)
	note_track_picker.tracks_at = _tracks_at
	note_track_picker.track_picked.connect(_on_note_track_picker_picked)
	# Initialize target scroll positions to current values
	target_scroll_vertical = scroll_vertical
	target_scroll_horizontal = h_scroll.scroll_horizontal
	# grid_helper can still be null here: ClipEditor assigns it after this child's _ready.
	target_pixels_per_beat = grid_helper.pixels_per_beat if grid_helper else 64.0
	# Zoom sensitivity follows the shared setting (arranger + MIDI editor)
	_update_zoom_sensitivity()
	Settings.setting_changed.connect(_on_setting_changed)
	lane_layout.row_height = note_height
	v_piano.layout = lane_layout
	note_lanes.layout = lane_layout
	v_piano.scale_context = scale_context
	note_lanes.scale_context = scale_context
	scale_context.changed.connect(_on_scale_context_changed)
	# Anything that changes what value_stems() returns marks the cache stale (see value_stems).
	for sig: Signal in [note_selection.changed, note_selection.set_changed, lane_layout.changed, scale_context.changed,
			context_layer.notes_changed, context_layer.content_extent_changed, context_layer.track_recolored,
			focus_track_changed]:
		sig.connect(mark_stems_dirty)
	
	context_layer.name = "ContextNotes"
	context_layer.selection = note_selection
	context_layer.layout = lane_layout
	context_layer.notes_changed.connect(queue_row_rebuild)
	context_layer.content_extent_changed.connect(queue_content_width_update)
	h_scroll.add_child(context_layer)
	h_scroll.move_child(context_layer, 0)  # behind the note editor

	# Find existing NoteEditor in scene tree (from .tscn)
	var scene_note_editor = h_scroll.get_node_or_null("NoteEditor")
	if scene_note_editor:
		note_editors.append(scene_note_editor)
		_configure_note_editor(scene_note_editor)

	h_scroll.resized.connect(_check_scroll_growth)

	v_piano.key_pressed.connect(_on_piano_key_pressed)
	v_piano.key_released.connect(_on_piano_key_released)
	# The Drum View header emits the same signals, so audition works either way.
	drum_row_header.layout = lane_layout
	drum_row_header.key_pressed.connect(_on_piano_key_pressed)
	drum_row_header.key_released.connect(_on_piano_key_released)
	v_piano.key_select_requested.connect(_select_pitch)
	drum_row_header.row_select_requested.connect(_on_row_select_requested)
	v_piano.resized.connect(_emit_key_column_width)
	drum_row_header.resized.connect(_emit_key_column_width)
	v_piano.visibility_changed.connect(_emit_key_column_width)
	drum_row_header.visibility_changed.connect(_emit_key_column_width)
	_note_map_watcher.changed.connect(_on_note_map_changed)
	visibility_changed.connect(_on_visibility_changed)
	_apply_view_mode()

## The reference audio layer (spec 062), behind the context notes in HScroll; null until set.
var reference_layer: Control = null
var _reference_band := Vector2(-1.0, -1.0)


## Put `layer` (a ReferenceAudioLayer) behind the notes: HScroll child 0, so it scrolls with the
## notes in content coordinates. It must also sit below the grid lines while the opaque row
## backgrounds (NoteLanes) stay behind it, so the grid, the context layer and the empty-Drum-View
## hint draw one z step up (the note editor already does), above the layer in HScroll.
func set_reference_layer(layer: Control) -> void:
	reference_layer = layer
	h_scroll.add_child(layer)
	h_scroll.move_child(layer, 0)
	layer.set("grid_helper", grid_helper)
	grid_renderer.z_index = 1
	context_layer.z_index = 1
	if _empty_hint:
		_empty_hint.z_index = 1
	_reference_band = Vector2(-1.0, -1.0)
	_sync_reference_band()


## Keep the layer's band on the visible height of the note area. Cheap when nothing moved.
func _sync_reference_band() -> void:
	if reference_layer == null:
		return
	var band := Vector2(scroll_vertical, size.y)
	if band != _reference_band:
		_reference_band = band
		reference_layer.call("set_band", band.x, band.y)


## Set while another view (the clip editor's audio view, spec 062) owns the shared grid helper's
## zoom and scroll: `_process` then leaves `pixels_per_beat` and `scroll_position` alone. On
## resume the targets take the grid helper's values, so the note editor carries on from there.
var suspended: bool = false:
	set(v):
		if suspended == v:
			return
		suspended = v
		if suspended:
			_zoom_anchor_active = false
			is_panning = false
		elif grid_helper:
			target_pixels_per_beat = grid_helper.pixels_per_beat
			target_scroll_horizontal = maxf(0.0, grid_helper.scroll_position)
			queue_content_width_update()
			_set_h_scroll(target_scroll_horizontal, true)


func _process(delta: float):
	if suspended:
		return
	# The vertical extent is fixed by the rows, so the target never needs to go past it.
	# (Horizontal content grows while scrolling, so that target is clamped at input instead.)
	target_scroll_vertical = clampf(target_scroll_vertical, 0.0, _max_scroll_v())

	# Smooth scroll interpolation
	if scroll_smoothing > 0:
		var lerp_factor = 1.0 - pow(scroll_smoothing, delta * 60.0)
		scroll_vertical = _step_toward(scroll_vertical, target_scroll_vertical, lerp_factor)

		# Lerp horizontal zoom toward its target, like the arranger's smooth zoom. While a
		# wheel zoom runs the scroll follows the anchor; otherwise it lerps toward its target.
		if _zoom_anchor_active:
			var new_ppb = lerp(grid_helper.pixels_per_beat, target_pixels_per_beat, lerp_factor)
			if absf(new_ppb - target_pixels_per_beat) < 0.01:
				new_ppb = target_pixels_per_beat
				_zoom_anchor_active = false
			grid_helper.pixels_per_beat = new_ppb
			target_scroll_horizontal = roundi(maxf(0.0, _zoom_anchor_beat * new_ppb - _zoom_anchor_x))
			_set_h_scroll(target_scroll_horizontal, true)
		else:
			_set_h_scroll(_step_toward(h_scroll.scroll_horizontal, target_scroll_horizontal, lerp_factor))

	else:
		# Instant scrolling when smoothing is disabled
		scroll_vertical = roundi(target_scroll_vertical)
		_set_h_scroll(target_scroll_horizontal)


	# The context layer draws only what is on screen; tell it what that is.
	var on_screen := Rect2(h_scroll.scroll_horizontal, scroll_vertical, h_scroll.size.x, size.y)
	if context_layer.view_rect != on_screen:
		context_layer.view_rect = on_screen
		note_track_picker.clear_hover()  # the notes moved away from under the pointer
	for editor in note_editors:
		if editor:
			editor.set_view(on_screen)
	_sync_reference_band()

	# Update playhead position based on scroll/zoom
	_update_playhead_position()
	if _scrubbing:
		_update_scrub()
	_update_hovered_key()
	_update_active_keys()


## One smoothing step from current toward target, landing exactly on it once within half a
## pixel (truncating instead would stall short of the target).
func _step_toward(current: int, target: float, lerp_factor: float) -> int:
	var v := lerpf(float(current), target, lerp_factor)
	if absf(v - target) < 0.5:
		v = target
	return roundi(v)


func _max_scroll_v() -> float:
	var vbar := get_v_scroll_bar()
	return maxf(0.0, vbar.max_value - vbar.page)


func _max_scroll_h() -> float:
	var hbar := h_scroll.get_h_scroll_bar()
	return maxf(0.0, hbar.max_value - hbar.page)


## Scroll the note area horizontally and keep the grid and ruler on the same whole pixel
## (otherwise they drift up to a pixel apart from the notes mid-scroll). Zooming in widens the
## content synchronously (scale_changed), but the scrollbar only learns the new width at the
## next layout pass, so a zoom passes zooming = true to raise its max first, or the scroll
## gets clamped to the old width.
func _set_h_scroll(px: float, zooming := false) -> void:
	var hbar := h_scroll.get_h_scroll_bar()
	var pos := roundi(maxf(0.0, px))
	if zooming and pos + hbar.page > hbar.max_value:
		hbar.max_value = pos + hbar.page
	h_scroll.scroll_horizontal = pos
	grid_helper.scroll_position = h_scroll.scroll_horizontal


func unbind():
	"""Unbind all clip instances and clear note editors."""
	mark_stems_dirty()
	_stop_preview_note()
	_stop_chord_preview()
	clip = null
	clip_instance = null
	track_mode = false
	focus_track = null
	_clear_color_bindings()
	_scroll_extent_ticks = 0
	_view_tracks.clear()
	_edited_clips.clear()
	note_selection.clear(true)
	context_layer.set_tracks([], [])
	context_layer.excluded_track = null
	
	# Unbind all note editors
	for editor in note_editors:
		if editor:
			editor.unbind()

func bind_to_clip_instance(ci : ClipInstance):
	"""Bind to a single clip instance (clip-mode)."""
	mark_stems_dirty()
	logger.info("bind_to_clip_instance called (clip-mode)")
	logger.info("  - clip_instance: ", ci)
	logger.info("  - clip_id: ", ci.clip_id if ci else "null")
	logger.info("  - clip: ", ci.clip if ci else "null")

	var carried := get_selection_range_song()
	if clip_instance or track_mode:
		unbind()
	
	track_mode = false
	clip_instance = ci
	
	# Bind to the first (and only) note editor
	if note_editor:
		note_editor.visible = true
		_configure_note_editor(note_editor)
		if clip_instance and clip_instance.track:
			_bind_track_color(note_editor, clip_instance.track)
		note_editor.bind(clip_instance)
		# Clip-mode: no position offset (notes show at clip-local positions)
		note_editor.position_offset_ticks = 0
		note_editor.edited_clip_instances.clear()
		# The time range survives opening another clip (same song position).
		apply_selection_range_song(carried)
	
	call_deferred("refresh_note_map")
	call_deferred("frame_clip_instance")


func bind_to_clips(clips: Array[ClipInstance], tracks: Array[Track]):
	"""Bind to multiple clips in track-mode (song-relative positioning).

	Shows ALL clips of every given track: the first track in a NoteEditor, the rest in the
	context layer. This gives a complete timeline view for each selected track.
	"""
	mark_stems_dirty()
	logger.info("[MidiEditor] bind_to_clips called (track-mode)")
	logger.info("  - %d clips across %d tracks" % [clips.size(), tracks.size()])

	var carried := get_selection_range_song()
	# Unbind previous state
	if clip_instance or track_mode:
		unbind()

	track_mode = true
	_view_tracks = tracks.duplicate()
	_edited_clips = clips.duplicate()

	# Store reference to first clip for convenience (optional, may not be used)
	if not clips.is_empty():
		clip_instance = clips[0]

	# Every bound track is editable unless the caller narrows it (set_track_views users)
	editable_tracks = tracks.duplicate()

	# Set first track as active by default
	if not tracks.is_empty():
		focus_track = tracks[0]
	_sync_track_views()
	# The time range survives rebinding (same song ticks in track mode).
	apply_selection_range_song(carried)

	call_deferred("refresh_note_map")
	call_deferred("scroll_to_note")


## Binds `editor` to all of `track`'s clips; `clips` are the opened ones (what Ctrl+C copies
## when nothing is selected).
func _bind_editor_to_track(editor: NoteEditor, track: Track, clips: Array[ClipInstance]) -> void:
	_configure_note_editor(editor)
	editor.visible = true
	# Bind to ALL clips on this track (multi-clip mode)
	editor.bind_to_clips(track.clip_instances, track)
	_set_edited_clips(editor, track, clips)
	# The notes of this track that are already selected (the selection survives a focus switch).
	editor._sync_selected_look()
	# Set color from track (and keep following it)
	_bind_track_color(editor, track)
	_follow_track_instances(track)


func _set_edited_clips(editor: NoteEditor, track: Track, clips: Array[ClipInstance]) -> void:
	editor.edited_clip_instances.clear()
	for ci in clips:
		if ci and ci.track == track:
			editor.edited_clip_instances.append(ci)


## Makes the display match `tracks` (the visible ones): focus_track gets the note editor
## (when it is among them), all of them are known to the context layer, which draws every one
## but the current track.
func set_track_views(tracks: Array[Track], edited_clips: Array[ClipInstance]) -> void:
	if not track_mode:
		if clip_instance:
			unbind()
		track_mode = true

	_view_tracks = tracks.duplicate()
	_edited_clips = edited_clips.duplicate()
	mark_stems_dirty()
	_sync_track_views()
	_drop_unavailable_selection()

	if not tracks.is_empty() and not clip_instance:
		clip_instance = edited_clips[0] if not edited_clips.is_empty() else null
	_update_selection_overlays()
	queue_content_width_update()
	call_deferred("refresh_note_map")


## Track mode: bind the note editor to focus_track if it is shown, else hide it, and hand
## the layer the tracks. Cheap when nothing changed. An audio focus track gets no note editor
## (the clip editor shows it in its audio view, spec 062 REQ-016).
func _sync_track_views() -> void:
	if not track_mode or note_editors.is_empty():
		return
	var editor := note_editors[0]
	var wanted: Track = focus_track if _view_tracks.has(focus_track) else null
	if wanted != null and not wanted.is_note_editor_track():
		wanted = null
	if wanted == null:
		if _editor_track(editor) != null or editor.visible:
			_clear_color_bindings_for(editor)
			editor.unbind()
			editor.visible = false
	elif _editor_track(editor) != wanted or not editor.visible:
		_clear_color_bindings_for(editor)
		editor.unbind()
		_bind_editor_to_track(editor, wanted, _edited_clips)
		# The new track's notes may reach further right than the old one's.
		queue_content_width_update()
		queue_row_rebuild()
	else:
		_set_edited_clips(editor, wanted, _edited_clips)
	_update_note_editor_states()


func _clear_color_bindings_for(editor: NoteEditor) -> void:
	_unfollow_track_instances()
	for i in range(_color_bindings.size() - 1, -1, -1):
		var track: Track = _color_bindings[i][0]
		var cb: Callable = _color_bindings[i][1]
		if cb.get_bound_arguments()[0] != editor:
			continue
		if is_instance_valid(track) and track.color_changed.is_connected(cb):
			track.color_changed.disconnect(cb)
		_color_bindings.remove_at(i)


## The focus track whose instances the focus note editor follows (it holds a copy of the list).
var _followed_track: Track = null
## The followed track's instances whose clip_changed is watched (Make Unique retargets one).
var _followed_instances: Array[ClipInstance] = []
var _rebind_queued := false


## Rebind the focus editor when an instance is added to or removed from `track`, or retargeted to
## another clip, so a clip created, deleted or made unique from the clip strip shows its notes
## (spec 054).
func _follow_track_instances(track: Track) -> void:
	if _followed_track != track:
		_unfollow_track_instances()
		_followed_track = track
		if track != null:
			track.clip_instance_added.connect(_on_followed_instances_changed)
			track.clip_instance_removed.connect(_on_followed_instances_changed)
	_follow_instance_clips()


## Watch clip_changed on exactly the followed track's current instances.
func _follow_instance_clips() -> void:
	_unfollow_instance_clips()
	if _followed_track == null:
		return
	for ci in _followed_track.clip_instances:
		if ci and not ci.clip_changed.is_connected(_on_followed_instance_retargeted):
			ci.clip_changed.connect(_on_followed_instance_retargeted)
			_followed_instances.append(ci)


func _unfollow_instance_clips() -> void:
	for ci in _followed_instances:
		if is_instance_valid(ci) and ci.clip_changed.is_connected(_on_followed_instance_retargeted):
			ci.clip_changed.disconnect(_on_followed_instance_retargeted)
	_followed_instances.clear()


func _unfollow_track_instances() -> void:
	_unfollow_instance_clips()
	if _followed_track != null and is_instance_valid(_followed_track):
		if _followed_track.clip_instance_added.is_connected(_on_followed_instances_changed):
			_followed_track.clip_instance_added.disconnect(_on_followed_instances_changed)
		if _followed_track.clip_instance_removed.is_connected(_on_followed_instances_changed):
			_followed_track.clip_instance_removed.disconnect(_on_followed_instances_changed)
	_followed_track = null


func _on_followed_instance_retargeted(_clip: Clip) -> void:
	_on_followed_instances_changed(null)


func _on_followed_instances_changed(_instance: ClipInstance) -> void:
	if _rebind_queued:
		return
	_rebind_queued = true
	_rebind_focus_editor.call_deferred()


## Bind the focus editor to the followed track's current instances again. Waits while a note
## gesture is running, which a rebind would drop.
func _rebind_focus_editor() -> void:
	var track := _followed_track
	if not track_mode or track == null or note_editors.is_empty():
		_rebind_queued = false
		return
	var editor := note_editors[0]
	if editor.gestures.is_active() and is_inside_tree():
		get_tree().process_frame.connect(_rebind_focus_editor, CONNECT_ONE_SHOT)
		return
	_rebind_queued = false
	if _editor_track(editor) != track:
		return
	_clear_color_bindings_for(editor)
	editor.unbind()
	_bind_editor_to_track(editor, track, _edited_clips)
	_drop_unavailable_selection()
	queue_content_width_update()
	queue_row_rebuild()


func _bind_track_color(editor: NoteEditor, track: Track) -> void:
	"""Apply the track color to the editor and keep it in sync with later changes."""
	if not editor or not track:
		return
	editor.note_color = track.color
	var cb := Callable(self, "_on_track_color_changed").bind(editor)
	if not track.color_changed.is_connected(cb):
		track.color_changed.connect(cb)
		_color_bindings.append([track, cb])


func _on_track_color_changed(new_color: Color, editor: NoteEditor) -> void:
	if is_instance_valid(editor):
		editor.note_color = new_color


func _clear_color_bindings() -> void:
	_unfollow_track_instances()
	for binding in _color_bindings:
		var track: Track = binding[0]
		var cb: Callable = binding[1]
		if is_instance_valid(track) and track.color_changed.is_connected(cb):
			track.color_changed.disconnect(cb)
	_color_bindings.clear()


# set vertical scroll to the given note, or default to average note or C3 if no notes
func scroll_to_note(note: int = -1):
	if note == -1:
		if not clip or not clip.midi_notes.size():
			note = 60
		else:
			note = clip.find_average_note()
	
	var y := lane_layout.pitch_to_y(note)
	target_scroll_vertical = max(0, y - (size.y * 0.5))


## Clip-content tick to bring into view the next time the instance is framed (-1 = the start).
## Set by the arranger when a clip is opened by double-clicking its body.
var pending_focus_tick: int = -1


## Scroll so `content_tick` (clip content ticks) sits a quarter of the way into the view.
func focus_content_tick(content_tick: int) -> void:
	if track_mode or not grid_helper:
		return
	var floor_px := grid_helper.ticks_to_pixels(clip_instance.clip_offset) if clip_instance else 0.0
	var x := grid_helper.ticks_to_pixels(maxi(0, content_tick)) - size.x * 0.25
	target_scroll_horizontal = maxf(x, floor_px)


## Clip-mode: scroll to the start of the instance's visible content (or the tick the user opened
## the clip at) and centre vertically on the median pitch of the notes it plays (C3 if none).
func frame_clip_instance() -> void:
	if track_mode or not clip_instance or not grid_helper:
		return
	var note := _median_played_pitch(clip_instance)
	scroll_to_note(note if note >= 0 else 60)
	target_scroll_horizontal = max(0.0, grid_helper.ticks_to_pixels(clip_instance.clip_offset))
	if pending_focus_tick >= 0:
		focus_content_tick(pending_focus_tick)
		pending_focus_tick = -1


## Median pitch of the notes `instance` plays, -1 when it plays none.
static func _median_played_pitch(instance: ClipInstance) -> int:
	if instance == null or instance.clip == null:
		return -1
	var range_start := instance.clip_offset
	var range_end := range_start + instance.duration_ticks
	var pitches: Array[int] = []
	for n in instance.clip.midi_notes:
		if n.start_tick < range_end and n.start_tick + n.duration_ticks > range_start:
			pitches.append(n.note)
	if pitches.is_empty():
		return -1
	pitches.sort()
	@warning_ignore("integer_division")
	return pitches[pitches.size() / 2]


## Centre vertically on the notes `instance` plays; stays put when it plays none.
func scroll_to_played_notes(instance: ClipInstance) -> void:
	var note := _median_played_pitch(instance)
	if note >= 0:
		scroll_to_note(note)


## Scroll horizontally so `song_tick` is in the middle of the view (track mode).
func center_on_song_tick(song_tick: int) -> void:
	if grid_helper:
		target_scroll_horizontal = maxf(0.0, grid_helper.ticks_to_pixels(maxi(0, song_tick)) - h_scroll.size.x * 0.5)


## Scroll horizontally so `song_tick` is at the left edge (track mode: ticks are song ticks).
func scroll_to_song_tick(song_tick: int) -> void:
	if not grid_helper:
		return
	target_scroll_horizontal = maxf(0.0, grid_helper.ticks_to_pixels(maxi(0, song_tick)))


func set_horizontal_zoom(new_pixels_per_beat: float) -> void:
	"""Set horizontal zoom level while maintaining the visual position under the mouse cursor."""
	if not grid_helper:
		return
	
	# Store old value for ratio calculation
	var old_pixels_per_beat = grid_helper.pixels_per_beat
	
	# Clamp new zoom
	var clamped_ppb = clamp(new_pixels_per_beat, zoom_min_pixels_per_beat, zoom_max_pixels_per_beat)
	
	# If we hit the limits or no change, don't adjust
	if clamped_ppb == old_pixels_per_beat:
		return
	
	# Get mouse position relative to h_scroll viewport
	var h_scroll_mouse_pos = h_scroll.get_local_mouse_position()
	
	# Store the current scroll position before zoom
	var old_scroll = h_scroll.scroll_horizontal
	
	# Calculate the zoom ratio
	var zoom_ratio = clamped_ppb / old_pixels_per_beat
	
	# Programmatic zoom: cancel any in-flight wheel zoom animation and keep the
	# target in sync so the lerp in _process doesn't drag the zoom back.
	target_pixels_per_beat = clamped_ppb
	_zoom_anchor_active = false
	# Apply zoom (this triggers grid_helper.changed signal)
	grid_helper.pixels_per_beat = clamped_ppb
	
	# Calculate the content position under the mouse before zoom
	var old_content_x = old_scroll + h_scroll_mouse_pos.x
	
	# Scale the content position by the zoom ratio
	var new_content_x = old_content_x * zoom_ratio
	
	# Calculate the new scroll to keep the same content under the mouse
	var scroll_offset = new_content_x - h_scroll_mouse_pos.x

	# Stick to the origin when already within a beat of it and the cursor is in the
	# left third of the view (same rule as the arranger and _smooth_horizontal_zoom):
	# the mouse-anchored formula would otherwise creep the view away from the start.
	if old_scroll < old_pixels_per_beat and h_scroll_mouse_pos.x <= h_scroll.size.x / 3.0:
		scroll_offset = 0.0
	# Snap to zero if we're close to the start (nice UX touch)
	var snap_threshold = 30.0
	if scroll_offset > 0 and scroll_offset < snap_threshold:
		scroll_offset = 0.0
	
	# Apply scroll immediately (bypassing smooth scrolling for zoom)
	target_scroll_horizontal = max(0, scroll_offset)
	_set_h_scroll(target_scroll_horizontal, true)


## Smooth (lerped) horizontal zoom anchored at the mouse, matching the arranger's
## Shift + wheel zoom. Instant when scroll smoothing is disabled.
func _smooth_horizontal_zoom(factor: float) -> void:
	if scroll_smoothing <= 0:
		set_horizontal_zoom(grid_helper.pixels_per_beat * factor)
		return
	# Step from the running target so quick wheel ticks accumulate instead of being lost.
	var base_ppb := target_pixels_per_beat if _zoom_anchor_active else grid_helper.pixels_per_beat
	var new_ppb := clampf(base_ppb * factor, zoom_min_pixels_per_beat, zoom_max_pixels_per_beat)
	if is_equal_approx(new_ppb, base_ppb):
		return
	var viewport_width := h_scroll.size.x
	var mouse_x := clampf(h_scroll.get_local_mouse_position().x, 0.0, viewport_width)
	var scroll := float(h_scroll.scroll_horizontal)
	var origin_anchored := _zoom_anchor_active and _zoom_anchor_beat == 0.0 and _zoom_anchor_x == 0.0
	# Stick to the origin only when the cursor is in the left third of the view; with the
	# cursor further right the zoom anchors around the mouse even at scroll position 0.
	var origin_stick := scroll < grid_helper.pixels_per_beat and mouse_x <= viewport_width / 3.0
	if origin_stick and (not _zoom_anchor_active or origin_anchored):
		_zoom_anchor_beat = 0.0
		_zoom_anchor_x = 0.0
	elif not _zoom_anchor_active or absf(_zoom_anchor_x - mouse_x) > 1.0:
		# Keep the anchor beat while a zoom is running (re-deriving it from the half-animated
		# view would compound rounding); start a new one otherwise.
		_zoom_anchor_beat = (scroll + mouse_x) / grid_helper.pixels_per_beat
		_zoom_anchor_x = mouse_x
	_zoom_anchor_active = true
	target_pixels_per_beat = new_ppb
	target_scroll_horizontal = maxf(0.0, _zoom_anchor_beat * new_ppb - _zoom_anchor_x)


func _update_zoom_sensitivity() -> void:
	var choice := str(Settings.get_value(Utils.SCROLL_ZOOM_SENSITIVITY_SETTING))
	var multiplier := Utils.scroll_zoom_multiplier(choice)
	zoom_sensitivity_h = multiplier
	zoom_sensitivity_v = maxi(1, roundi(3.0 * (multiplier / Utils.SCROLL_ZOOM_NORMAL)))


func _on_setting_changed(key: String, _value) -> void:
	if key == Utils.SCROLL_ZOOM_SENSITIVITY_SETTING:
		_update_zoom_sensitivity()
	

func _zoom_vertical(delta_note_height: int):
	"""Zoom vertically while maintaining the visual position of notes at the mouse cursor."""
	var note_editor_mouse_pos = note_editor.get_local_mouse_position()
	var old_scroll := float(scroll_vertical)
	var old_total_height := lane_layout.total_height()

	# Store the old note height for ratio calculation
	var old_note_height = note_height
	
	# Apply zoom
	note_height += delta_note_height
	note_height = clamp(note_height, note_height_min, note_height_max)
	
	# If we hit the limits, don't adjust scroll
	if note_height == old_note_height:
		return

	# Calculate the zoom ratio
	var zoom_ratio = float(note_height) / float(old_note_height)
	
	# Calculate the new scroll position to keep the same note under the mouse
	# Use the zoom ratio to calculate the expected change in note position
	# The note position should scale by the zoom ratio
	var old_note_y = note_editor_mouse_pos.y
	var new_note_y = old_note_y * zoom_ratio
	
	# Calculate the scroll offset needed to keep the note under the mouse
	var scroll_offset = new_note_y - note_editor_mouse_pos.y
	
	# The rows have their new height now, but the scrollbar only learns the new content height
	# at the next layout pass. Grow or shrink its max by the same amount first, otherwise
	# zooming in clamps the scroll to the old height and the view snaps.
	var vbar := get_v_scroll_bar()
	vbar.max_value += lane_layout.total_height() - old_total_height

	# Apply scroll immediately (bypassing smooth scrolling for zoom)
	target_scroll_vertical = clampf(old_scroll + scroll_offset, 0.0, _max_scroll_v())
	scroll_vertical = roundi(target_scroll_vertical)



func _unhandled_input(event: InputEvent):
	"""Unhandled input handler - catch events not consumed by child nodes."""
	if not visible or not is_visible_in_tree():
		return

	if event is InputEventMouseButton:
		var mevent = event as InputEventMouseButton

		# Always catch right mouse release to exit erase mode (safety handler)
		if mevent.button_index == MOUSE_BUTTON_RIGHT and mevent.is_released():
			_stop_chord_preview()
			var active_editor = get_active_note_editor()
			if active_editor and (active_editor.erasing_mode or active_editor.interaction_mode == NoteEditor.InteractionMode.ERASING):
				logger.info("Right mouse released - forcing erase mode exit (safety handler)")
				active_editor.interaction_mode = NoteEditor.InteractionMode.NONE
				on_interaction_finished()
				active_editor.erasing_mode = false
				_forget_erased_notes()
				_update_selection_overlays()
				accept_event()


func _gui_input(event: InputEvent):
	if event is InputEventMouseButton:
		note_track_picker.clear_hover()
		# Middle mouse button panning
		if event.button_index == MOUSE_BUTTON_MIDDLE:
			if event.pressed:
				var focus_editor := get_active_note_editor()
				if focus_editor and not focus_editor.has_focus():
					focus_editor.grab_focus()
				# Start panning
				is_panning = true
				pan_start_mouse_pos = event.position
				# Start from what is on screen: the targets may still be animating
				pan_start_scroll_v = scroll_vertical
				pan_start_scroll_h = h_scroll.scroll_horizontal
				if _zoom_anchor_active and grid_helper:
					target_pixels_per_beat = grid_helper.pixels_per_beat
					_zoom_anchor_active = false
				pan_start_pixels_per_beat = grid_helper.pixels_per_beat if grid_helper else 0.0
				pan_start_h_scroll_mouse_pos = h_scroll.get_local_mouse_position()
				accept_event()
			else:
				# Stop panning
				is_panning = false
				accept_event()

		elif event.pressed and event.button_index == MOUSE_BUTTON_WHEEL_UP:
			if event.alt_pressed:
				# alt scroll up: scroll left
				target_scroll_horizontal = max(0, target_scroll_horizontal - scroll_speed_h)
			elif event.shift_pressed:
				# horizontal zoom in (smooth, like the arranger)
				_smooth_horizontal_zoom(zoom_sensitivity_h)
			elif event.ctrl_pressed:
				# vertical zoom in
				_zoom_vertical(zoom_sensitivity_v)
			else:
				# vertical scroll up
				target_scroll_vertical = max(0, target_scroll_vertical - scroll_speed_v)
			accept_event()
		elif event.pressed and event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			if event.alt_pressed:
				# alt scroll down: scroll right
				target_scroll_horizontal = clampf(target_scroll_horizontal + scroll_speed_h, 0.0, maxf(_max_scroll_h(), target_scroll_horizontal))
			elif event.shift_pressed:
				# horizontal zoom out (smooth, like the arranger)
				_smooth_horizontal_zoom(1.0 / zoom_sensitivity_h)
			elif event.ctrl_pressed:
				# vertical zoom out
				_zoom_vertical(-zoom_sensitivity_v)
			else:
				# scroll down
				target_scroll_vertical = minf(target_scroll_vertical + scroll_speed_v, _max_scroll_v())
			accept_event()

		# Delegate left/right mouse buttons to note editor
		elif event.button_index == MOUSE_BUTTON_LEFT or event.button_index == MOUSE_BUTTON_RIGHT:
			_handle_note_editing_mouse_button(event)

	elif event is InputEventMouseMotion:
		if is_panning:
			# Calculate the delta from the starting position
			var delta = event.position - pan_start_mouse_pos

			# Zoom or scroll based on modifiers
			if event.shift_pressed:
				# Shift + middle mouse: delta.y controls horizontal zoom proportionally, anchored at mouse position
				# Negative delta.y (moving up) = zoom in, positive (moving down) = zoom out
				# Scale the sensitivity by the starting zoom level for consistent feel across all zoom levels
				var zoom_factor = 1.0 - (delta.y * pan_zoom_sensitivity / 50)
				var new_ppb = pan_start_pixels_per_beat * zoom_factor
				new_ppb = clamp(new_ppb, zoom_min_pixels_per_beat, zoom_max_pixels_per_beat)

				# Calculate zoom ratio
				var zoom_ratio = new_ppb / pan_start_pixels_per_beat

				# Calculate the content position under the mouse anchor point before zoom
				var old_content_x = pan_start_scroll_h + pan_start_h_scroll_mouse_pos.x

				# Scale by zoom ratio
				var new_content_x = old_content_x * zoom_ratio

				# Calculate new scroll to keep the same content under the anchor point
				var zoom_scroll = new_content_x - pan_start_h_scroll_mouse_pos.x

				# Apply zoom
				grid_helper.pixels_per_beat = new_ppb
				# Direct write: cancel any in-flight wheel zoom animation
				target_pixels_per_beat = new_ppb
				_zoom_anchor_active = false

				# Apply horizontal panning on top of zoom scroll adjustment
				target_scroll_horizontal = max(0, zoom_scroll - delta.x)

				# Vertical scroll not affected when shift is pressed
				target_scroll_vertical = pan_start_scroll_v
			else:
				# Normal panning: Update scroll positions (negative delta because we're moving the viewport opposite to mouse movement)
				target_scroll_horizontal = clampf(pan_start_scroll_h - delta.x, 0.0, _max_scroll_h())
				target_scroll_vertical = clampf(pan_start_scroll_v - delta.y, 0.0, _max_scroll_v())

			# For panning, apply immediately for better responsiveness
			_set_h_scroll(target_scroll_horizontal, event.shift_pressed)
			scroll_vertical = roundi(target_scroll_vertical)


			accept_event()
		else:
			if track_mode and event.button_mask == 0:
				note_track_picker.hover(event.global_position)
			# Delegate mouse motion to note editor when not panning
			_handle_note_editing_mouse_motion(event)

	elif event is InputEventKey:
		# Only reached while MidiEditor itself holds focus (e.g. after using its
		# scrollbars). Normally the focused NoteEditor handles keys in its own
		# _gui_input and MidiEditor only sees the resulting key_input_handled.
		var active_editor = get_active_note_editor()
		if active_editor:
			active_editor.handle_key_input(event)
			# Selection may have changed (Ctrl+A); keep the range markers in step.
			_update_selection_overlays()


# ============================================================================
# NOTE EDITING INPUT DELEGATION
# ============================================================================
func _handle_note_editing_mouse_button(mevent: InputEventMouseButton) -> void:
	"""Delegate mouse button events to note editor."""
	# Shift+right-click (track mode): switch to the note's track. Also without an active editor:
	# visible notes can be picked while no track is editable.
	if track_mode and mevent.button_index == MOUSE_BUTTON_RIGHT and mevent.pressed \
			and mevent.shift_pressed and not mevent.alt_pressed and not mevent.ctrl_pressed:
		var current := get_active_note_editor()
		if current == null or current.interaction_mode == NoteEditor.InteractionMode.NONE:
			var layer_x := context_layer.make_canvas_position_local(mevent.global_position).x
			_pick_song_tick = grid_helper.pixels_to_ticks(layer_x) if grid_helper else -1
			note_track_picker.pick_at(mevent.global_position)
		accept_event()
		return

	var active_editor = get_active_note_editor()
	if not active_editor:
		return

	# FOCUS_CLICK only reacts to the left button; a right click (erase) must focus the
	# editor too, or Ctrl+A and the other shortcuts don't reach it.
	if mevent.pressed and not active_editor.has_focus():
		active_editor.grab_focus()

	# Convert mouse position to active note_editor local space
	var note_editor_pos = active_editor.make_canvas_position_local(mevent.global_position)

	# Left mouse button
	if mevent.button_index == MOUSE_BUTTON_LEFT:
		if mevent.is_pressed():
			_handle_left_mouse_press(note_editor_pos, mevent)
		else:
			_handle_left_mouse_release(note_editor_pos, mevent)

	# Right mouse button - erase mode
	elif mevent.button_index == MOUSE_BUTTON_RIGHT:
		if mevent.is_pressed() and mevent.alt_pressed:
			# Alt+right-click: hear everything at this moment, for as long as it's held.
			_start_chord_preview(active_editor.pixels_to_ticks(note_editor_pos.x))
			accept_event()
		elif mevent.is_pressed():
			_handle_right_mouse_press(note_editor_pos, mevent)
		elif mevent.is_released():
			if not _scrubbing:
				_handle_right_mouse_release()
			else:
				_stop_chord_preview()
				accept_event()


## The note under a global position, or {}. The active editor's notes win, then the other
## editable tracks in list order (REQ-035); tracks that are hidden or not editable are never hit.
## A hit on the active track is {editor, visual}; a hit on any other track is
## {track, instance, data}, found in the data (the context layer has no nodes).
func _note_hit(global_pos: Vector2) -> Dictionary:
	var active := get_active_note_editor()
	if active:
		var note := active.get_note_at_position(active.make_canvas_position_local(global_pos))
		if note:
			return {"editor": active, "visual": note}
	if track_mode:
		return context_layer.note_at(context_layer.make_canvas_position_local(global_pos))
	return {}


## Track mode: every shown track with a note under a global position, editable or not. The focus
## track comes first (its notes are drawn on top), then the others in list order.
func _tracks_at(global_pos: Vector2) -> Array[Track]:
	var out: Array[Track] = []
	# Notes scrolled out to the left lie under the piano keys.
	if not track_mode or not h_scroll.get_global_rect().has_point(global_pos):
		return out
	var active := get_active_note_editor()
	if active and active.get_note_at_position(active.make_canvas_position_local(global_pos)):
		out.append(focus_track)
	out.append_array(context_layer.tracks_at(context_layer.make_canvas_position_local(global_pos)))
	return out


## Erase a note of a track that only the context layer draws, as one undo step.
func _erase_context_note(hit: Dictionary) -> void:
	var instance: ClipInstance = hit.instance
	var data: MidiNoteData = hit.data
	var note_clip := instance.clip
	ClipNotesStateCommand.record_edit("Erase Note", note_clip, func(): note_clip.remove_midi_note(data))
	queue_row_rebuild()


func _erase_hit(hit: Dictionary) -> void:
	if hit.has("editor"):
		hit.editor.erase_note(hit.visual)
	else:
		_erase_context_note(hit)


func _forget_erased_notes() -> void:
	for editor in note_editors:
		if editor:
			editor.last_erased_note = null


## Note under a Ctrl+press, until the mouse either moves (duplicate) or is released
## (toggle selection).
var _ctrl_press_note: VisualNote = null
var _ctrl_press_pos: Vector2 = Vector2.ZERO


## Song tick and track of the last left press in the note area (a note or empty space), or
## -1 / null. ClipEditor uses it to pick the clip to focus when switching modes.
var last_interaction_song_tick: int = -1
var last_interaction_track: Track = null
## Song tick of the last Shift+right-click, for the two above once a track is picked.
var _pick_song_tick: int = -1


func _on_note_track_picker_picked(track: Track) -> void:
	last_interaction_song_tick = _pick_song_tick
	last_interaction_track = track


## Note of another editable track under the press while it waits for the release (see
## _handle_left_mouse_press), as the hit dictionary; {} when no such press is pending.
var _context_press: Dictionary = {}
var _context_press_pos := Vector2.ZERO

## A plain press on a selected note of another track starts a drag of the selection at once. If
## the mouse is released without it changing anything, the click selects that note alone and
## moves the focus to its track (REQ-034), like a click on any other note. {} when no such press.
var _context_click: Dictionary = {}
var _context_click_pos := Vector2.ZERO


## The rect of a context note (this layer's coordinates), as the layer draws it.
func _context_note_rect(hit: Dictionary) -> Rect2:
	var ci: ClipInstance = hit.instance
	var pass_index: int = hit.get("pass", 0)
	if pass_index > 0:
		var segments := ci.get_loop_segments()
		if pass_index < segments.size():
			return NotePlacement.repeat_rect(hit.data, ci, segments[pass_index], lane_layout, grid_helper)
		return Rect2()
	return NotePlacement.note_rect(hit.data, ci.content_origin_ticks(), lane_layout, grid_helper)


## Start the drag (or, on the right edge, the resize) of the selection from a note of another
## track, without moving the focus. The edge comes from NotePlacement's rect, since the note has
## no node.
func _begin_context_gesture(editor: NoteEditor, hit: Dictionary, ref: NoteRef, mevent: InputEventMouseButton, plain_click: bool) -> void:
	var pos := editor.make_canvas_position_local(mevent.global_position)
	var layer_pos := context_layer.make_canvas_position_local(mevent.global_position)
	var rect := _context_note_rect(hit)
	var on_edge := not lane_layout.is_drum() and rect.size.x >= VisualNote.MIN_RESIZABLE_WIDTH \
			and layer_pos.x >= rect.end.x - VisualNote.RESIZE_HANDLE_WIDTH
	if grid_helper:
		last_interaction_song_tick = _editor_to_song_ticks(editor, grid_helper.pixels_to_ticks(pos.x))
		last_interaction_track = ref.track
	if not mevent.ctrl_pressed:
		_audition_note(ref.data, ref.track)
	if on_edge and editor.gestures.begin_resize(ref, pos):
		editor.interaction_mode = NoteEditor.InteractionMode.RESIZING
		return
	editor.gestures.begin_drag(ref, pos, true, mevent.ctrl_pressed)
	editor.interaction_mode = NoteEditor.InteractionMode.DRAGGING
	if plain_click:
		_context_click = hit
		_context_click_pos = mevent.global_position


## REQ-034: a plain click on an unselected note of another editable track moves the focus to
## that track. This is the one place that decides it. The note editor is rebound to the track
## and the press carries on as a press on the note's new VisualNote, which returns (null when it
## has none).
func _focus_context_note(hit: Dictionary, global_pos: Vector2) -> VisualNote:
	focus_track = hit.track
	note_track_picked.emit(focus_track)
	var editor := get_active_note_editor()
	if not editor:
		return null
	var pos := editor.make_canvas_position_local(global_pos)
	# The visual under the mouse (a loop repeat, say), else the note's own.
	var visual := editor.get_note_at_position(pos)
	if not visual or visual.midi_note_data != hit.data:
		visual = editor.visual_for(hit.instance, hit.data)
	return visual


## The release of a Ctrl press on a selected note of another track (see _context_press): without
## a drag, the note leaves the selection.
func _finish_context_press(mevent: InputEventMouseButton) -> void:
	var hit := _context_press
	_context_press = {}
	if mevent.global_position.distance_to(_context_press_pos) >= NoteEditor.DRAG_THRESHOLD:
		return
	get_active_note_editor().selection_manager.toggle_ref(NoteRef.new(hit.instance, hit.data, hit.get("pass", 0)))


## The release of a plain click on a selected note of another track that changed nothing: it
## becomes the whole selection, on its own track.
func _finish_context_click(mevent: InputEventMouseButton) -> void:
	var hit := _context_click
	_context_click = {}
	if mevent.global_position.distance_to(_context_click_pos) >= NoteEditor.DRAG_THRESHOLD:
		return
	var visual := _focus_context_note(hit, mevent.global_position)
	if visual:
		get_active_note_editor().selection_manager.select_note(visual)


func _handle_left_mouse_press(note_editor_pos: Vector2, mevent: InputEventMouseButton) -> void:
	"""Handle left mouse button press for note editing."""
	_context_click = {}
	var active_editor = get_active_note_editor()
	if not active_editor:
		return

	# The group-scale handle sits past the notes, so it wins over everything under it.
	if not mevent.ctrl_pressed and active_editor.is_over_group_scale_handle(note_editor_pos) \
			and active_editor.begin_group_scale(note_editor_pos.x):
		accept_event()
		_update_selection_overlays()
		return

	var hit := _note_hit(mevent.global_position)
	var clicked_note: VisualNote = hit.get("visual") if not hit.is_empty() else null
	if not hit.is_empty() and not hit.has("editor"):
		# A note of another editable track (the gesture table in the plan, Design > Gestures).
		var selected := note_selection.has(hit.data)
		if mevent.ctrl_pressed and selected:
			# Ctrl+click on a selected note takes it out on release; Ctrl+drag duplicates the
			# selection from it (see _handle_note_editing_mouse_motion).
			_context_press = hit
			_context_press_pos = mevent.global_position
			accept_event()
			return
		if mevent.ctrl_pressed or selected:
			# Ctrl adds an unselected note and drags the selection; a plain press on a selected
			# note drags the selection. Neither moves the focus.
			var ref := NoteRef.new(hit.instance, hit.data, hit.get("pass", 0))
			if not selected:
				active_editor.selection_manager.add_ref(ref)
			_begin_context_gesture(active_editor, hit, ref, mevent, selected and not mevent.ctrl_pressed)
			accept_event()
			_update_selection_overlays()
			return
		clicked_note = _focus_context_note(hit, mevent.global_position)
		if not clicked_note:
			accept_event()
			return
		active_editor = get_active_note_editor()
		note_editor_pos = active_editor.make_canvas_position_local(mevent.global_position)

	if grid_helper:
		var press_tick := grid_helper.pixels_to_ticks(note_editor_pos.x)
		last_interaction_song_tick = _editor_to_song_ticks(active_editor, press_tick)
		last_interaction_track = _editor_track(active_editor)

	if clicked_note:
		# Clicking on a note
		if not mevent.ctrl_pressed:
			_audition_visual_note(clicked_note)
		if mevent.ctrl_pressed:
			# Ctrl+click toggles selection on release; Ctrl+drag duplicates instead.
			_ctrl_press_note = clicked_note
			_ctrl_press_pos = mevent.global_position
			accept_event()
		elif clicked_note._is_over_resize_handle(note_editor_pos - clicked_note.position):
			active_editor._on_resize_started(clicked_note, note_editor_pos)
			active_editor.interaction_mode = NoteEditor.InteractionMode.RESIZING
			accept_event()
		else:
			active_editor._on_drag_started(clicked_note, note_editor_pos)
			active_editor.interaction_mode = NoteEditor.InteractionMode.DRAGGING
			accept_event()
	else:
		# Clicking on empty space
		if mevent.ctrl_pressed:
			active_editor.selection_manager.start_box_selection(note_editor_pos)
			active_editor.interaction_mode = NoteEditor.InteractionMode.BOX_SELECTING
			accept_event()
		else:
			var placed: VisualNote = active_editor.place_note_at_position(note_editor_pos)
			_audition_visual_note(placed)
			accept_event()

	_update_selection_overlays()


func _handle_left_mouse_release(note_editor_pos: Vector2, mevent: InputEventMouseButton) -> void:
	"""Handle left mouse button release for note editing."""
	_stop_preview_note()
	var active_editor = get_active_note_editor()
	if not active_editor:
		return

	if not _context_press.is_empty():
		_finish_context_press(mevent)
		accept_event()

	elif _ctrl_press_note:
		# Ctrl+click without a drag: plain selection toggle.
		if is_instance_valid(_ctrl_press_note):
			active_editor.selection_manager.toggle_note_selection(_ctrl_press_note)
		_ctrl_press_note = null
		accept_event()

	elif active_editor.interaction_mode == NoteEditor.InteractionMode.DUPLICATING:
		_stop_preview_note()
		active_editor.finish_duplicate_drag()
		on_interaction_finished()
		accept_event()

	elif active_editor.interaction_mode == NoteEditor.InteractionMode.BOX_SELECTING:
		var notes_in_box = _notes_in_box(active_editor, active_editor.selection_manager.box_selection_rect)
		active_editor.selection_manager.end_box_selection(notes_in_box)
		active_editor.interaction_mode = NoteEditor.InteractionMode.NONE
		on_interaction_finished()
		accept_event()

	elif active_editor.interaction_mode == NoteEditor.InteractionMode.DRAGGING or active_editor.interaction_mode == NoteEditor.InteractionMode.PLACING_AND_DRAGGING:
		var changed: bool = active_editor.gestures.end_drag()
		active_editor.interaction_mode = NoteEditor.InteractionMode.NONE
		if not changed and not _context_click.is_empty():
			_finish_context_click(mevent)
		_context_click = {}
		on_interaction_finished()
		accept_event()

	elif active_editor.interaction_mode == NoteEditor.InteractionMode.SCALING:
		active_editor.end_group_scale()
		on_interaction_finished()
		_update_selection_overlays()
		accept_event()

	elif active_editor.interaction_mode == NoteEditor.InteractionMode.RESIZING:
		active_editor.gestures.end_resize()
		active_editor.interaction_mode = NoteEditor.InteractionMode.NONE
		on_interaction_finished()
		accept_event()

	elif active_editor.placed_note_awaiting_drag:
		logger.info("Note placed without drag")
		active_editor.update_container_width()
		active_editor.placed_note_awaiting_drag = null
		accept_event()
	else:
		accept_event()

	_update_selection_overlays()


func _handle_right_mouse_press(note_editor_pos: Vector2, mevent: InputEventMouseButton) -> void:
	"""Handle right mouse button press for erase mode."""
	var active_editor = get_active_note_editor()
	if not active_editor:
		return

	active_editor.interaction_mode = NoteEditor.InteractionMode.ERASING
	active_editor.erasing_mode = true
	active_editor.last_erased_note = null

	# Erasing works on any editable track's note and never switches the selected track.
	var hit := _note_hit(mevent.global_position)
	if not hit.is_empty():
		_erase_hit(hit)
		accept_event()
	else:
		active_editor.selection_manager.clear_selection()
		logger.info("Right-click on empty space - cleared selection, erase mode active")

	_update_selection_overlays()


func _handle_right_mouse_release() -> void:
	"""Handle right mouse button release - exit erase mode."""
	var active_editor = get_active_note_editor()
	if not active_editor:
		return

	if active_editor.erasing_mode or active_editor.interaction_mode == NoteEditor.InteractionMode.ERASING:
		logger.info("Right mouse released - exiting erase mode")
		active_editor.interaction_mode = NoteEditor.InteractionMode.NONE
		on_interaction_finished()
		active_editor.erasing_mode = false
		_forget_erased_notes()
		_update_selection_overlays()


func _handle_note_editing_mouse_motion(mevent: InputEventMouseMotion) -> void:
	"""Delegate mouse motion to note editor."""
	var active_editor = get_active_note_editor()
	if not active_editor:
		return

	var note_editor_pos = active_editor.make_canvas_position_local(mevent.global_position)

	# Check for newly placed note waiting for drag
	if active_editor.placed_note_awaiting_drag and active_editor.placed_note_awaiting_drag.midi_note_data:
		var current_mouse_pos = get_global_mouse_position()
		var distance = current_mouse_pos.distance_to(active_editor.placed_note_mouse_pos)

		if distance >= active_editor.DRAG_THRESHOLD:
			logger.info("Starting drag after placement (moved %.1f pixels)" % distance)
			active_editor.start_place_and_drag(active_editor.placed_note_awaiting_drag)
			active_editor.placed_note_awaiting_drag = null
			accept_event()
			_update_selection_overlays()
			return

	# Ctrl held on a note and dragged past the threshold: start duplicating.
	if _ctrl_press_note:
		if not is_instance_valid(_ctrl_press_note):
			_ctrl_press_note = null
		elif get_global_mouse_position().distance_to(_ctrl_press_pos) >= active_editor.DRAG_THRESHOLD:
			var grabbed := _ctrl_press_note
			_ctrl_press_note = null
			var start_pos: Vector2 = active_editor.make_canvas_position_local(_ctrl_press_pos)
			if active_editor.start_duplicate_drag(grabbed, start_pos):
				_audition_note(active_editor.dup_anchor_data, active_editor.dup_anchor_track)
				active_editor.update_duplicate_drag(note_editor_pos)
			accept_event()
			_update_selection_overlays()
			return

	# Ctrl held on a selected note of another track and dragged past the threshold: duplicate
	# the selection from that note.
	if not _context_press.is_empty():
		if get_global_mouse_position().distance_to(_context_press_pos) >= active_editor.DRAG_THRESHOLD:
			var hit := _context_press
			_context_press = {}
			var start_pos: Vector2 = active_editor.make_canvas_position_local(_context_press_pos)
			var ref := NoteRef.new(hit.instance, hit.data, hit.get("pass", 0))
			if active_editor.start_duplicate_drag_ref(ref, start_pos):
				_audition_note(active_editor.dup_anchor_data, active_editor.dup_anchor_track)
				active_editor.update_duplicate_drag(note_editor_pos)
			accept_event()
			_update_selection_overlays()
			return

	# Handle active interactions
	if active_editor.interaction_mode == NoteEditor.InteractionMode.DUPLICATING:
		active_editor.update_duplicate_drag(note_editor_pos)
		_retrigger_audition_for(active_editor.dup_anchor_data, active_editor.dup_anchor_track)
		accept_event()

	elif active_editor.interaction_mode == NoteEditor.InteractionMode.BOX_SELECTING:
		active_editor.selection_manager.update_box_selection(note_editor_pos)
		var notes_in_box = _notes_in_box(active_editor, active_editor.selection_manager.box_selection_rect)
		active_editor.selection_manager.select_visuals(notes_in_box)
		accept_event()
		_update_selection_overlays()

	elif active_editor.interaction_mode == NoteEditor.InteractionMode.DRAGGING or active_editor.interaction_mode == NoteEditor.InteractionMode.PLACING_AND_DRAGGING:
		if active_editor.gestures.kind == NoteGestures.Kind.DRAG:
			active_editor.gestures.update_drag(note_editor_pos)
			var grabbed: NoteRef = active_editor.gestures.grabbed
			_retrigger_audition_for(grabbed.data, grabbed.track)
			accept_event()
			_update_selection_overlays()

	elif active_editor.interaction_mode == NoteEditor.InteractionMode.RESIZING:
		if active_editor.gestures.kind == NoteGestures.Kind.RESIZE:
			active_editor.gestures.update_resize(note_editor_pos)
			accept_event()
			_update_selection_overlays()

	elif active_editor.interaction_mode == NoteEditor.InteractionMode.SCALING:
		active_editor.update_group_scale_from_mouse(note_editor_pos)
		accept_event()
		_update_selection_overlays()

	elif active_editor.interaction_mode == NoteEditor.InteractionMode.ERASING:
		var hit := _note_hit(mevent.global_position)
		if not hit.is_empty() and (not hit.has("editor") or hit.visual != active_editor.last_erased_note):
			_erase_hit(hit)
			accept_event()
			_update_selection_overlays()

	elif active_editor.interaction_mode == NoteEditor.InteractionMode.NONE:
		active_editor.update_hover_cursor(note_editor_pos)
		_update_note_hover(active_editor.get_note_at_position(note_editor_pos) != null)
		# A note of another track can be clicked too: show the hand over it.
		if track_mode and active_editor.mouse_default_cursor_shape == Control.CURSOR_ARROW \
				and not context_layer.note_at(context_layer.make_canvas_position_local(mevent.global_position)).is_empty():
			active_editor.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND


var _note_hover_on := false


## Help bar: while the pointer is over a note, show what dragging it can do. A state wins over
## hover, and a drag's own state (begun later) wins over this one.
func _update_note_hover(over_note: bool) -> void:
	if over_note == _note_hover_on:
		return
	_note_hover_on = over_note
	if over_note:
		Hotkeys.begin_state(self, "note_hover")
	else:
		Hotkeys.end_state(self)


func _exit_tree() -> void:
	_update_note_hover(false)


# ============================================================================
# TIME-RANGE SELECTION FROM THE RULER (Ctrl/Cmd drag)
# ============================================================================

## True while a Ctrl/Cmd drag that started on the ruler is box-selecting. The ruler
## keeps the mouse, so motion and release are followed in _input.
var _ruler_box_selecting := false


## Start a box select at note-editor content X that spans every row, so it picks
## notes purely by time.
func begin_time_range_selection(content_x: float) -> void:
	var active_editor := get_active_note_editor()
	if not active_editor:
		return
	active_editor.selection_manager.start_box_selection(Vector2(content_x, 0.0))
	active_editor.interaction_mode = NoteEditor.InteractionMode.BOX_SELECTING
	_ruler_box_selecting = true
	_update_ruler_box_selection()


func _update_ruler_box_selection() -> void:
	var active_editor := get_active_note_editor()
	if not active_editor:
		return
	var x := active_editor.get_local_mouse_position().x
	active_editor.selection_manager.update_box_selection(Vector2(x, lane_layout.total_height()))
	active_editor.selection_manager.select_visuals(_notes_in_box(active_editor, active_editor.selection_manager.box_selection_rect))
	_update_selection_overlays()


func _input(event: InputEvent) -> void:
	if not _ruler_box_selecting:
		return
	if event is InputEventMouseMotion:
		_update_ruler_box_selection()
	elif event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and not event.pressed:
		_ruler_box_selecting = false
		var active_editor := get_active_note_editor()
		if active_editor:
			var sm := active_editor.selection_manager
			sm.end_box_selection(_notes_in_box(active_editor, sm.box_selection_rect))
			active_editor.interaction_mode = NoteEditor.InteractionMode.NONE
			on_interaction_finished()
			_update_selection_overlays()
			get_viewport().set_input_as_handled()


# ============================================================================
# SELECTION OVERLAYS UPDATE
# ============================================================================
func _update_selection_overlays() -> void:
	"""Update overlays with current selection state."""
	var active_editor = get_active_note_editor()
	if not active_editor or not grid_helper or not overlays:
		return

	var sm = active_editor.selection_manager

	# Update box selection
	overlays.is_box_selecting = sm.is_box_selecting
	if sm.is_box_selecting and sm.box_selection_rect.size.length() > 0:
		# Transform box from active_editor space to overlays space
		var box_global_pos = active_editor.get_global_transform() * sm.box_selection_rect.position
		var box_local_pos = overlays.make_canvas_position_local(box_global_pos)
		overlays.box_selection_rect = Rect2(box_local_pos, sm.box_selection_rect.size)
	else:
		# Clear the box when not actively selecting
		overlays.box_selection_rect = Rect2()

	# Update selection range markers
	var selection_length = note_selection.range.y - note_selection.range.x
	overlays.show_selection_markers = selection_length > 0

	if overlays.show_selection_markers:
		# Use the box_selection_start_tick and box_selection_end_tick directly
		# These are grid-snapped positions from the user's box selection gesture
		# In track-mode, these are already song-relative ticks (from ruler conversion)
		# In clip-mode, these are clip-local ticks
		# Do NOT add clip offsets - the ticks are already in the correct coordinate space

		var start_tick = note_selection.range.x
		var end_tick = note_selection.range.y

		# Convert to pixels in content space
		var start_x_content = grid_helper.ticks_to_pixels(start_tick)
		var end_x_content = grid_helper.ticks_to_pixels(end_tick)

		# Position relative to note_area, accounting for h_scroll offset (same as playhead)
		overlays.selection_start_x = start_x_content - h_scroll.scroll_horizontal + h_scroll.position.x
		overlays.selection_end_x = end_x_content - h_scroll.scroll_horizontal + h_scroll.position.x

	overlays.queue_redraw()


func _on_grid_helper_changed() -> void:
	"""Called when grid_helper properties change (zoom, scroll, time signature, etc.)"""
	_update_playhead_position()
	_update_selection_overlays()
	_check_scroll_growth()


# ============================================================================
# CONTENT WIDTH (shared by every note editor)
# ============================================================================

## Recompute the note area width after this frame. Editors ask for this whenever their
## content extent may have changed, so an edit touching many notes still costs one update.
func queue_content_width_update() -> void:
	if _content_width_queued:
		return
	_content_width_queued = true
	_flush_content_width.call_deferred()


func _flush_content_width() -> void:
	_content_width_queued = false
	update_content_width()


## Give every note editor the same width: the widest content plus extra_width_bars, at least
## min_width_bars, and at least as far as scrolling has grown it.
func update_content_width() -> void:
	if not grid_helper:
		return
	var bar := grid_helper.get_ticks_per_bar()
	var end_ticks := 0
	for editor in note_editors:
		if editor:
			end_ticks = maxi(end_ticks, editor.content_end_ticks())
	end_ticks = maxi(end_ticks, context_layer.content_end_ticks())
	_content_width_ticks = maxi(maxi(min_width_bars * bar, end_ticks + extra_width_bars * bar), _scroll_extent_ticks)
	var width := grid_helper.ticks_to_pixels(_content_width_ticks)
	for editor in note_editors:
		if editor:
			editor.custom_minimum_size.x = width
	context_layer.custom_minimum_size.x = width
	_check_scroll_growth()


## Grow the note area by whole scroll_growth_bars chunks once the view is within one
## viewport of its right edge. Cheap enough to run on every scroll step.
func _check_scroll_growth() -> void:
	if not grid_helper or not is_node_ready():
		return
	var needed := grid_helper.pixels_to_ticks(h_scroll.scroll_horizontal + 2.0 * h_scroll.size.x)
	if needed <= _content_width_ticks:
		return
	var chunk := maxi(1, scroll_growth_bars * grid_helper.get_ticks_per_bar())
	@warning_ignore("integer_division")
	_scroll_extent_ticks = maxi(_scroll_extent_ticks, (needed + chunk - 1) / chunk * chunk)
	queue_content_width_update()


func _update_playhead_position() -> void:
	"""Update the Playhead control position based on playhead_ticks."""
	if not grid_helper or not playhead:
		return

	if playhead_ticks < 0:
		playhead.visible = false
		return

	# Convert ticks to pixels in content space
	var playhead_x_content = grid_helper.ticks_to_pixels(playhead_ticks)

	# Position relative to note_area, accounting for h_scroll offset
	var x: float = playhead_x_content - h_scroll.scroll_horizontal + h_scroll.position.x
	playhead.position.x = x - 3 # offset to center the playhead on the pixel, it's 3px wide.
	# It draws above the notes (z_index), so it must also stay off the piano keys when
	# scrolled out of the note area.
	playhead.visible = x >= 0.0 and x <= note_area.size.x


func _update_note_editor_states() -> void:
	"""Track mode: give the context layer the tracks it draws and can hit. Clip mode: the note
	editor is the only thing shown."""
	if note_track_picker:
		note_track_picker.close()
		note_track_picker.focus_track = focus_track
		note_track_picker.editable_tracks = editable_tracks
	if not track_mode:
		for editor in note_editors:
			if editor:
				editor.z_index = 1
				editor.modulate.a = 1.0
		context_layer.set_tracks([], [])
		context_layer.excluded_track = null
		return

	# The context layer dims per track: editable tracks slightly, view-only ones more.
	context_layer.set_tracks(_view_tracks, editable_tracks)
	context_layer.excluded_track = focus_track
	var active := get_active_note_editor()
	if active:
		active.z_index = 1
		active.modulate.a = 1.0


func _on_note_editor_selection_changed() -> void:
	selection_changed.emit()


## Keep a note editor sized to content and wired to this MidiEditor's grid.
## The scene editor is reused across binds; re-assigning grid_helper reconnects
## zoom/scroll so its notes keep following the piano roll.
func _configure_note_editor(editor: NoteEditor) -> void:
	if editor == null:
		return
	editor.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	editor.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	editor.layout = lane_layout
	editor.scale_context = scale_context
	if not editor.notes_changed.is_connected(mark_stems_dirty):
		editor.notes_changed.connect(mark_stems_dirty)
		editor.notes_refreshed.connect(mark_stems_dirty)
		editor.content_extent_changed.connect(mark_stems_dirty)
	if not editor.notes_changed.is_connected(queue_row_rebuild):
		editor.notes_changed.connect(queue_row_rebuild)
	if not editor.content_extent_changed.is_connected(queue_content_width_update):
		editor.content_extent_changed.connect(queue_content_width_update)
	if not editor.notes_changed.is_connected(_invalidate_sounding):
		editor.notes_changed.connect(_invalidate_sounding)
	# The focused note editor handles keys itself (see NoteEditor._gui_input); the
	# range overlays are ours, so refresh them when that changed the selection.
	editor.use_selection_model(note_selection)
	editor.edits.context_layer = context_layer
	editor.paste_track_ok = func(t: Track) -> bool: return selectable_tracks().has(t)
	if not note_selection.restored.is_connected(_update_selection_overlays):
		note_selection.restored.connect(_update_selection_overlays)
	if not editor.select_all_tracks_requested.is_connected(_select_all_tracks):
		editor.select_all_tracks_requested.connect(_select_all_tracks)
	if not editor.key_input_handled.is_connected(_update_selection_overlays):
		editor.key_input_handled.connect(_update_selection_overlays)
	if not editor.harmony_dialog_requested.is_connected(harmony_dialog_requested.emit):
		editor.harmony_dialog_requested.connect(harmony_dialog_requested.emit)
	if not note_selection.changed.is_connected(_on_note_editor_selection_changed):
		note_selection.changed.connect(_on_note_editor_selection_changed)
	editor.next_values = next_note_values
	if not editor.note_touched.is_connected(next_note_values.take_from):
		editor.note_touched.connect(next_note_values.take_from)
	editor.note_height = note_height
	editor.cursor_position_ticks = cursor_position_ticks
	if grid_helper:
		editor.grid_helper = grid_helper


# ============================================================================
# KEY HOVER + NOTE PREVIEW (piano keys and audition mode)
# ============================================================================
func _on_visibility_changed() -> void:
	if not is_visible_in_tree():
		_stop_preview_note()
		_stop_chord_preview()
		v_piano.hovered_note = -1
		drum_row_header.hovered_note = -1


## Highlight the piano key for the lane under the mouse (note area or piano).
func _update_hovered_key() -> void:
	var note := -1
	var header: Control = drum_row_header if drum_view else v_piano
	var hovered: Control = get_viewport().gui_get_hovered_control() if is_visible_in_tree() else null
	if hovered and (hovered == self or is_ancestor_of(hovered)) and not is_panning:
		if hovered == header:
			note = header.get_note_at_position(header.get_local_mouse_position())
		else:
			var y := note_lanes.get_local_mouse_position().y
			if y >= 0.0 and y < lane_layout.total_height():
				note = lane_layout.y_to_pitch(y)
	header.hovered_note = note
	_update_hovered_note(hovered)


# ============================================================================
# VALUE LANES (docs/specs/019-note-values)
# ============================================================================

## Current width of the visible key column.
func key_column_width() -> float:
	var header: Control = drum_row_header if drum_view else v_piano
	return header.size.x


func _emit_key_column_width() -> void:
	var w := key_column_width()
	if not is_equal_approx(w, _last_key_column_width):
		_last_key_column_width = w
		key_column_width_changed.emit(w)


## One entry per visible, editable note shown by the note editors, plus one per selected note
## the editors do not show (another track's), for the value lanes: visual (null for those),
## note_data, clip, color, ghost, selected, x_start and x_end. x are in content coordinates, so
## scrolling doesn't rebuild them; add stems_offset() for the HScroll's coordinates. A stem is a ghost when
## it is a loop repeat or another instance's visual of a note already listed.
func value_stems() -> Array[Dictionary]:
	# Built once per change: every lane asks several times a frame, and scrolling changes nothing.
	var key := _stems_state()
	if not _stems_dirty and key == _stems_key and _stems_cover_view():
		return _stems_cache
	stems_builds += 1
	_stems_cache = _build_value_stems()
	_stems_key = key
	_stems_dirty = false
	return _stems_cache


## Where the content the stems are placed in starts, in the HScroll's coordinates.
func stems_offset() -> float:
	return -float(h_scroll.scroll_horizontal)


var _stems_cache: Array[Dictionary] = []
var _stems_key: Array = []
var _stems_dirty := true
## Song ticks the off-focus stems were built for, or no length when there are none.
var _stems_range := Vector2i.ZERO


## Changes whenever a note visual was placed, added, removed or recolored, or the zoom moved.
## Covers what doesn't go through mark_stems_dirty (a drag moves the visuals directly).
func _stems_state() -> Array:
	var state: Array = [track_mode, grid_helper.pixels_per_beat if grid_helper else 0.0]
	for editor in note_editors:
		if editor:
			state.append_array([editor.reposition_calls, editor.get_child_count(), editor.note_color])
	return state


## False once the view has left the range the off-focus stems were built for.
func _stems_cover_view() -> bool:
	if _stems_range.y <= _stems_range.x:
		return true
	var view := _view_ticks()
	return view.x >= _stems_range.x and view.y <= _stems_range.y


func _view_ticks() -> Vector2i:
	return Vector2i(grid_helper.pixels_to_ticks(context_layer.view_rect.position.x),
			grid_helper.pixels_to_ticks(context_layer.view_rect.end.x))


## Test hook: how many times the stems were built.
var stems_builds := 0


## The cached stems are out of date (the selection, the notes, the layout, the tracks or their
## colours changed).
func mark_stems_dirty(..._args) -> void:
	_stems_dirty = true


func _build_value_stems() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var seen: Dictionary = {}
	var folded := lane_layout.is_drum()
	_stems_range = Vector2i.ZERO
	for editor in note_editors:
		if editor == null:
			continue
		var color: Color = editor.note_color if track_mode else Color(0.3, 0.6, 0.9)
		for vn in editor.get_all_visual_notes():
			var nd := vn.midi_note_data
			var x0 := vn.position.x
			var x1 := x0 + (editor.ticks_to_pixels(nd.duration_ticks) if folded else vn.size.x)
			var ghost := vn.repeat_pass > 0 or seen.has(nd)
			seen[nd] = true
			out.append({
				"visual": vn,
				"note_data": nd,
				"clip": editor._clip_for_visual_note(vn),
				"color": color,
				"ghost": ghost,
				"selected": note_selection.has(nd),
				"x_start": x0,
				"x_end": x1,
			})
	_append_off_focus_stems(out)
	return out


## Stems for the selected notes of tracks the note editor does not show. The note itself is one
## stem (through the instance it was selected on), its other instances and loop passes on the
## drawn tracks are ghosts, as on the focus track.
func _append_off_focus_stems(out: Array[Dictionary]) -> void:
	var editor := get_active_note_editor()
	if editor == null or not track_mode or note_selection.is_empty():
		return
	var folded := lane_layout.is_drum()
	var off: Array[NoteRef] = []
	var clips := {}
	for ref in note_selection.refs:
		if editor.visual_of_ref(ref) == null and ref.instance != null:
			off.append(ref)
			clips[ref.clip] = []
	if off.is_empty():
		return
	for t in _view_tracks:
		for ci in t.clip_instances:
			if ci != null and clips.has(ci.clip):
				clips[ci.clip].append(ci)
	# Stems are only made a screen either side of the view: the lane draws what is on screen, and
	# edits reach the selected notes beyond it through the selection (see ValueLaneStemArea).
	var view := _view_ticks()
	var margin := view.y - view.x
	var first_tick := view.x - margin
	var last_tick := view.y + margin
	_stems_range = Vector2i(first_tick, last_tick)
	var passes_of := {}  # ClipInstance -> Array[Vector3i]
	for ref in off:
		var nd := ref.data
		var c := ref.clip
		var ref_start := ref.instance.content_origin_ticks() + nd.start_tick
		if ref_start > last_tick or ref_start + nd.duration_ticks < first_tick:
			continue
		for ci: ClipInstance in clips[c]:
			var main: bool = ci == ref.instance
			var rect := NotePlacement.note_rect(nd, ci.content_origin_ticks(), lane_layout, grid_helper)
			if rect.has_area() and (main or ci.plays_clip_span(nd.start_tick, nd.start_tick + nd.duration_ticks)):
				out.append(_off_focus_stem(editor, nd, c, ci.track, rect, not main, folded))
			if not ci.loop_enabled:
				continue
			if not passes_of.has(ci):
				var shown: Array[Vector3i] = []
				var segments := ci.get_loop_segments()
				for k in range(1, segments.size()):
					var seg := segments[k]
					if ci.start_ticks + seg.y >= first_tick and ci.start_ticks + seg.x <= last_tick:
						shown.append(seg)
				passes_of[ci] = shown
			for seg: Vector3i in passes_of[ci]:
				var repeat := NotePlacement.repeat_rect(nd, ci, seg, lane_layout, grid_helper)
				if repeat.has_area():
					out.append(_off_focus_stem(editor, nd, c, ci.track, repeat, true, folded))


func _off_focus_stem(editor: NoteEditor, nd: MidiNoteData, c: Clip, t: Track, rect: Rect2, ghost: bool, folded: bool) -> Dictionary:
	var x0 := rect.position.x
	return {
		"visual": null,
		"note_data": nd,
		"clip": c,
		"color": t.color if t != null else Color(0.3, 0.6, 0.9),
		"ghost": ghost,
		"selected": true,
		"x_start": x0,
		"x_end": x0 + (editor.ticks_to_pixels(nd.duration_ticks) if folded else rect.size.x),
	}


## The notes a box (in note editor coordinates) selects. Track mode: those of every editable
## track, found in the data. Clip mode: the editor's own notes.
func _notes_in_box(editor: NoteEditor, box: Rect2) -> Array:
	if not track_mode:
		return editor.get_notes_in_box(box)
	var to_layer := context_layer.get_global_transform().affine_inverse() * editor.get_global_transform()
	return context_layer.notes_in_rect(to_layer * box, selectable_tracks())


## Ctrl+Shift+A: every note of every editable track.
func _select_all_tracks() -> void:
	var editor := get_active_note_editor()
	if editor == null or not track_mode:
		return
	editor.selection_manager.select_all(context_layer.notes_of(selectable_tracks()))
	_update_selection_overlays()


func _on_row_select_requested(row: int, additive: bool) -> void:
	var pitch := lane_layout.pitch_at_row(row)
	if pitch >= 0:
		_select_pitch(pitch, additive)


## Select the editable notes of `pitch` (a drum row is one pitch). `additive` keeps the
## current selection too.
func _select_pitch(pitch: int, additive: bool) -> void:
	var editor := get_active_note_editor()
	if editor == null:
		return
	var picked: Array = []
	if additive:
		picked.append_array(note_selection.refs)
	if track_mode:
		for ref in context_layer.notes_of(selectable_tracks()):
			if ref.data.note == pitch and not note_selection.has(ref.data):
				picked.append(ref)
	else:
		for vn in editor.get_all_visual_notes():
			if vn.midi_note_data.note == pitch:
				picked.append(vn)
	editor.selection_manager.select_all(picked)
	_update_selection_overlays()


## The selected notes' data, once each, on any track. Value lane edits act on all of them
## (value_stems has a stem for each).
func selected_note_data() -> Array[MidiNoteData]:
	var out: Array[MidiNoteData] = []
	for ref in note_selection.refs:
		out.append(ref.data)
	return out


## Highlight `nd` in the note area (a stem under the pointer), or clear with null.
func set_hovered_note(nd: MidiNoteData) -> void:
	if nd == hovered_note_data:
		return
	hovered_note_data = nd
	for editor in note_editors:
		if editor == null:
			continue
		for child in editor.get_children():
			if child is VisualNote:
				child.set_value_hover(nd != null and child.midi_note_data == nd)
	hovered_note_changed.emit(nd)


## Follows the pointer over the note area. Only re-tests when the mouse moved.
func _update_hovered_note(hovered: Control) -> void:
	var over_area := hovered != null and note_area.is_ancestor_of(hovered) and not is_panning
	if not over_area:
		if _hover_from_area:
			_hover_from_area = false
			set_hovered_note(null)
		return
	var mouse := get_global_mouse_position()
	if mouse == _last_hover_mouse:
		return
	_last_hover_mouse = mouse
	var editor := get_active_note_editor()
	if editor == null:
		return
	var vn := editor.get_note_at_position(editor.make_canvas_position_local(mouse))
	_hover_from_area = vn != null
	set_hovered_note(vn.midi_note_data if vn else null)


# ============================================================================
# NOTE MAPS AND DRUM VIEW
# ============================================================================

## Channel whose note map applies: the focused track's in track-mode, otherwise
## the bound clip's track's.
func get_active_channel() -> Channel:
	var t: Track = focus_track if track_mode else (clip_instance.track if clip_instance else null)
	if t == null:
		return null
	# The track's own link first: it needs no editor, which keeps this usable
	# headless and during load, before Sonara.editor is wired up.
	var ch := t.get_linked_channel()
	if ch:
		return ch
	var project: Project = Sonara.editor.project if Sonara.editor else null
	return project.get_channel_by_id(t.default_channel_id) if project else null


## Re-bind the watcher and re-resolve the map for the channel now in focus. Called
## whenever the binding changes; the watcher then keeps it current by itself.
func refresh_note_map() -> void:
	var channel := get_active_channel()
	if channel != _watched_channel:
		_watched_channel = channel
		_note_map_watcher.bind(channel)
	_bind_live_channel(channel)
	note_map = NoteMapResolver.effective_map(channel)
	scale_context.keyswitches = note_map.keyswitches
	v_piano.note_map = note_map
	note_lanes.note_map = note_map
	drum_row_header.note_map = note_map
	rebuild_rows()
	view_state_changed.emit()


## The Auto map's source changed (a pad renamed, moved, added or recoloured), or
## the assignment did. Coalesced to one call per frame by NoteMapWatcher.
func _on_note_map_changed() -> void:
	refresh_note_map()


## Whether this channel's clips should open in Drum View (REQ-028).
func wants_drum_view() -> bool:
	return NoteMapResolver.wants_drum_view(get_active_channel())


## Every clip instance currently on screen: all of the visible tracks' in track mode.
func _visible_clips() -> Array:
	var clips: Array = []
	if track_mode:
		for t in _view_tracks:
			clips.append_array(t.clip_instances)
		return clips
	for editor in note_editors:
		if editor == null:
			continue
		if editor.multi_clip_mode:
			clips.append_array(editor.clip_instances)
		elif editor.clip_instance:
			clips.append(editor.clip_instance)
	return clips


## Rows for Drum View: the union across every editor of its map's pitches and the
## pitches its clips use (REQ-016, REQ-024).
func compute_rows() -> PackedInt32Array:
	if not drum_view and scale_context.fold_active():
		return ScaleRows.rows_for(scale_context.scale, _visible_clips())
	return DrumRows.rows_for(note_map, _visible_clips())


## The rows are a folded list: Drum View, or the piano roll folded to the project scale.
func _rows_folded() -> bool:
	return drum_view or scale_context.fold_active()


## Scale, snap, fold or keyswitches changed. Fold flipping switches the layout mode; a new
## scale while folded rebuilds the rows (deferred during a drag by rebuild_rows).
func _on_scale_context_changed() -> void:
	if _syncing_drum_view or not is_node_ready():
		return
	var fold := scale_context.fold_active()
	if fold != _fold_applied:
		_apply_view_mode()
	elif fold and _scale_key() != _fold_scale_key:
		_fold_scale_key = _scale_key()
		rebuild_rows()


func _scale_key() -> String:
	return "%d:%s" % [scale_context.scale.root, scale_context.scale.type_id]


## Recompute the folded row set. Deferred while a drag is running so rows can't
## reshuffle under the cursor (REQ-021); the drag's end calls this again.
func rebuild_rows() -> void:
	if not _rows_folded():
		return
	var active := get_active_note_editor()
	if active and active.interaction_mode != NoteEditor.InteractionMode.NONE:
		_rows_dirty = true
		return
	_rows_dirty = false
	lane_layout.set_rows(compute_rows(), drum_view)
	_update_empty_hint()
	view_state_changed.emit()


## Called when an interaction finishes, so a row set that changed mid-drag is
## applied once the cursor is released (REQ-021).
func on_interaction_finished() -> void:
	if _rows_dirty:
		rebuild_rows()


## Ask for a row rebuild after the current frame. Notes added, erased or dragged
## to a new pitch change the row set; while a drag is running rebuild_rows()
## defers itself, and on_interaction_finished() picks it up on release.
func queue_row_rebuild() -> void:
	if not _rows_folded() or _rebuild_queued:
		return
	_rows_dirty = true
	_rebuild_queued = true
	_flush_row_rebuild.call_deferred()


func _flush_row_rebuild() -> void:
	_rebuild_queued = false
	rebuild_rows()


## Swap the header controls and the layout mode, keeping the selection and a
## visible pitch on screen (REQ-015).
func _apply_view_mode() -> void:
	if not is_inside_tree():
		return
	# A pitch that is on screen now, so the same row can be brought back after the
	# switch. Selection lives in the note editors and is untouched either way.
	var anchor := _visible_anchor_pitch()

	v_piano.visible = not drum_view
	drum_row_header.visible = drum_view
	_fold_applied = scale_context.fold_active()
	_fold_scale_key = _scale_key()
	if _rows_folded():
		lane_layout.set_rows(compute_rows(), drum_view)
	else:
		lane_layout.set_chromatic()
	_rows_dirty = false

	if anchor >= 0 and lane_layout.row_of_pitch(anchor) >= 0:
		call_deferred("scroll_to_note", anchor)
	_update_empty_hint()
	view_state_changed.emit()


## A pitch to keep in view across a mode switch: the first selected note's, else
## whatever sits in the middle of the viewport.
func _visible_anchor_pitch() -> int:
	var active := get_active_note_editor()
	if active and not note_selection.is_empty():
		return note_selection.refs[0].data.note
	if lane_layout.total_height() <= 0:
		return -1
	return lane_layout.y_to_pitch(scroll_vertical + size.y * 0.5)


## True when Drum View has nothing to show, so ClipEditor can offer the hint
## that opens the note map editor (REQ-023).
func drum_view_is_empty() -> bool:
	return drum_view and lane_layout.row_count() == 0


## Show or hide the "nothing to show here" hint over the note area (REQ-023).
func _update_empty_hint() -> void:
	var should_show := drum_view_is_empty()
	if _empty_hint == null:
		if not should_show:
			return
		_empty_hint = Button.new()
		_empty_hint.name = "DrumViewEmptyHint"
		_empty_hint.text = "No drum rows yet — set up a note map for this channel"
		_empty_hint.flat = true
		_empty_hint.focus_mode = Control.FOCUS_NONE
		_empty_hint.mouse_filter = Control.MOUSE_FILTER_STOP
		_empty_hint.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
		_empty_hint.offset_top = 24.0
		_empty_hint.grow_horizontal = Control.GROW_DIRECTION_BOTH
		_empty_hint.pressed.connect(func(): note_map_editor_requested.emit())
		_empty_hint.z_index = grid_renderer.z_index  # above the grid lines (see set_reference_layer)
		note_area.add_child(_empty_hint)
	_empty_hint.visible = should_show


## Channel that previews should play on: the focused track in track-mode,
## otherwise the bound clip's track.
func _get_preview_channel_id() -> int:
	var t: Track = focus_track if track_mode else (clip_instance.track if clip_instance else null)
	return t.default_channel_id if t else -1


func _start_preview_note(note: int, velocity: float, track: Track = null) -> void:
	_stop_preview_note()
	var channel_id := track.default_channel_id if track != null else _get_preview_channel_id()
	if channel_id < 0:
		return
	_preview_note = note
	_preview_channel_id = channel_id
	MidiManager.send_note_to_channel(channel_id, note, MidiNoteData.to_midi_velocity(velocity), true)


func _stop_preview_note() -> void:
	_cancel_pending_audition()
	if _preview_note < 0:
		return
	MidiManager.send_note_to_channel(_preview_channel_id, _preview_note, 0, false)
	_preview_note = -1
	_preview_channel_id = -1


# ============================================================================
# CHORD PREVIEW (Alt + right mouse button)
# ============================================================================

## True from an Alt+right press until the button is released: a vertical line follows the
## mouse and sounds whatever it crosses.
var _scrubbing := false
## Pitches currently sounding from the scrub, with the channel they went to.
var _chord_preview_notes: Array[int] = []
var _chord_preview_channel_id := -1
var _scrub_tick := -1


## Start the scrub: play every note of the active editor that sounds at `tick`. While held,
## `_update_scrub` follows the mouse and sounds notes the line moves onto.
func _start_chord_preview(tick: int) -> void:
	_stop_chord_preview()
	if not get_active_note_editor() or _get_preview_channel_id() < 0:
		return
	_scrubbing = true
	_chord_preview_channel_id = _get_preview_channel_id()
	_apply_scrub_tick(tick)
	_update_scrub_line()


## Move the line to `tick`: release pitches it left, sound (and flash) the ones it reached.
## A pitch that stays under the line keeps ringing instead of retriggering.
func _apply_scrub_tick(tick: int) -> void:
	var active_editor := get_active_note_editor()
	if not active_editor:
		return
	_scrub_tick = tick
	# Trimmed-away content still previews: the click is about what is drawn there.
	var visuals := active_editor.visuals_sounding_at(tick, false)
	var now := {}
	for vn in visuals:
		var pitch := vn.midi_note_data.note
		now[pitch] = maxf(now.get(pitch, 0.0), vn.midi_note_data.velocity)
	for pitch in _chord_preview_notes.duplicate():
		if not now.has(pitch):
			MidiManager.send_note_to_channel(_chord_preview_channel_id, pitch, MidiManager.NOTE_OFF_RELEASE, false)
			_chord_preview_notes.erase(pitch)
	for pitch in now:
		if _chord_preview_notes.has(pitch):
			continue
		_chord_preview_notes.append(pitch)
		MidiManager.send_note_to_channel(_chord_preview_channel_id, pitch, MidiNoteData.to_midi_velocity(now[pitch]), true)
		for vn in visuals:
			if vn.midi_note_data.note == pitch:
				overlays.add_glow(vn)


## Called every frame while scrubbing, so scrolling under a held mouse keeps it going.
func _update_scrub() -> void:
	var active_editor := get_active_note_editor()
	if not active_editor:
		_stop_chord_preview()
		return
	var tick := active_editor.pixels_to_ticks(active_editor.make_canvas_position_local(get_global_mouse_position()).x)
	if tick != _scrub_tick:
		_apply_scrub_tick(tick)
	_update_scrub_line()


func _update_scrub_line() -> void:
	var x := overlays.make_canvas_position_local(get_global_mouse_position()).x
	overlays.set_scrub_x(clampf(x, 0.0, overlays.size.x))


func _stop_chord_preview() -> void:
	for pitch in _chord_preview_notes:
		MidiManager.send_note_to_channel(_chord_preview_channel_id, pitch, MidiManager.NOTE_OFF_RELEASE, false)
	_chord_preview_notes.clear()
	_chord_preview_channel_id = -1
	_scrub_tick = -1
	if _scrubbing:
		_scrubbing = false
		if overlays:
			overlays.set_scrub_x(-1.0)


# ============================================================================
# HELD KEYS: live MIDI on the active channel, and notes under the playhead
# ============================================================================

## Set by ClipEditor from the editor's playback signals; while true, the notes under
## the playhead show as held keys.
var transport_playing := false

## Pitch -> true for notes held live on the active channel (MIDI input, virtual
## keyboard, previews), from Channel.live_note.
var _live_notes: Dictionary = {}
var _live_channel: Channel = null

## What the active editor had sounding at _sounding_tick, so the scan only reruns when
## the playhead moves (it reports ~20 times a second, the editor redraws every frame).
var _sounding: Dictionary = {}
var _sounding_tick := -1
var _sounding_editor: NoteEditor = null


func _invalidate_sounding() -> void:
	_sounding_tick = -1


## Follow live notes on the channel now in focus.
func _bind_live_channel(channel: Channel) -> void:
	if channel == _live_channel:
		return
	if _live_channel and is_instance_valid(_live_channel) and _live_channel.live_note.is_connected(_on_live_note):
		_live_channel.live_note.disconnect(_on_live_note)
	_live_channel = channel
	_live_notes.clear()
	if _live_channel:
		_live_channel.live_note.connect(_on_live_note)


func _on_live_note(pitch: int, _velocity: int, is_on: bool) -> void:
	if is_on:
		_live_notes[pitch] = true
	else:
		_live_notes.erase(pitch)


## Show held keys on the header: live notes, plus whatever the active editor has under
## the playhead while the transport runs.
func _update_active_keys() -> void:
	var held := _live_notes
	if transport_playing and playhead_ticks >= 0:
		var active_editor := get_active_note_editor()
		if active_editor:
			if playhead_ticks != _sounding_tick or active_editor != _sounding_editor:
				_sounding = active_editor.pitches_sounding_at(playhead_ticks)
				_sounding_tick = playhead_ticks
				_sounding_editor = active_editor
			held = _sounding.duplicate()
			held.merge(_live_notes)
	var header = drum_row_header if drum_view else v_piano
	header.set_active_notes(held)


func _on_piano_key_pressed(note: int, velocity: int) -> void:
	_start_preview_note(note, MidiNoteData.from_midi_velocity(velocity))


func _on_piano_key_released(note: int) -> void:
	if note == _preview_note:
		_stop_preview_note()


func _audition_visual_note(vn: VisualNote) -> void:
	if vn == null or vn.midi_note_data == null:
		return
	_audition_note(vn.midi_note_data, null)


## Play `data` on `track`'s channel (null: the focused track's).
func _audition_note(data: MidiNoteData, track: Track) -> void:
	if not audition_enabled or data == null:
		return
	_start_preview_note(data.note, data.velocity, track)


## Minimum time between audition retriggers during a drag (about twice per second).
const AUDITION_THROTTLE_MSEC := 500
var _last_throttled_audition_msec := -AUDITION_THROTTLE_MSEC


var _pending_audition := Callable()
var _audition_timer: SceneTreeTimer = null


## Run `play` now if the throttle interval has passed; otherwise keep only the newest `play`
## and run it when the interval ends, so a drag that stops always sounds its final position.
## `play` must read the note's current state when it runs. Pending plays are dropped when the
## preview stops (release).
func audition_throttled(play: Callable) -> void:
	var wait := AUDITION_THROTTLE_MSEC - (Time.get_ticks_msec() - _last_throttled_audition_msec)
	if wait <= 0:
		_cancel_pending_audition()
		_last_throttled_audition_msec = Time.get_ticks_msec()
		play.call()
		return
	var waiting := _audition_timer != null
	_pending_audition = play
	if not waiting:
		_audition_timer = get_tree().create_timer(wait / 1000.0)
		_audition_timer.timeout.connect(_fire_pending_audition)


func _fire_pending_audition() -> void:
	var play := _pending_audition
	_cancel_pending_audition()
	if not play.is_valid():
		return
	_last_throttled_audition_msec = Time.get_ticks_msec()
	play.call()


func _cancel_pending_audition() -> void:
	if _audition_timer != null and _audition_timer.timeout.is_connected(_fire_pending_audition):
		_audition_timer.timeout.disconnect(_fire_pending_audition)
	_audition_timer = null
	_pending_audition = Callable()


## While dragging with audition on, replay the note whenever its pitch changes (throttled).
func _retrigger_audition_on_pitch_change(vn: VisualNote) -> void:
	if vn == null or vn.midi_note_data == null:
		return
	_retrigger_audition_for(vn.midi_note_data, null)


## Same for a note of any track; it replays on that track's channel.
func _retrigger_audition_for(data: MidiNoteData, track: Track) -> void:
	if not audition_enabled or _preview_note < 0 or data == null:
		return
	if data.note != _preview_note:
		audition_throttled(_replay_if_pitch_changed.bind(data, track))


func _replay_if_pitch_changed(data: MidiNoteData, track: Track) -> void:
	if not audition_enabled or _preview_note < 0 or data == null:
		return
	if data.note != _preview_note:
		_start_preview_note(data.note, data.velocity, track)
