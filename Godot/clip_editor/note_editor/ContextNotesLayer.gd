## Draws the notes of every visible track except the active one, in one _draw() and with no
## node per note (the arranger's MidiclipRenderer does the same for clip contents).
##
## In track mode only one track is edited at a time. The others are context: drawn dimmed,
## clickable to switch to them, and erasable. None of that needs a node per note, so the node
## count depends on the active track alone, however many tracks are visible.
##
## Lives inside MidiEditor's h_scroll, behind the active NoteEditor, and is as large as it.
## MidiEditor tells it which part of that space is on screen (`view_rect`); only notes in and
## around that part are drawn or searched.
##
## The notes are drawn by a child of size zero (`_canvas`). This control is as large as the
## content, so it is resized while zooming and scrolling, and every resize redraws a control.
class_name ContextNotesLayer extends Control

## Something that sets how far right the content reaches changed (an instance moved).
signal content_extent_changed

## A note of one of the drawn tracks was added, removed or changed, so the set of pitches in
## use may have moved. MidiEditor listens to rebuild Drum View's rows (REQ-016).
signal notes_changed

## A drawn track's colour changed.
signal track_recolored

const ALPHA_EDITABLE := 0.85
const ALPHA_VIEW_ONLY := 0.5
## Outline of a selected note.
const SELECTED_OUTLINE := Color(1, 1, 1, 0.95)
## Brightness range a velocity maps to; the same as VisualNote's.
const BRIGHTNESS_MIN := 0.2
const BRIGHTNESS_MAX := 0.8
## Start tick and note position share one int64 sort key: tick * stride + position.
const SORT_KEY_STRIDE := 1 << 24

var grid_helper: GridHelper = null:
	set(gh):
		if grid_helper == gh:
			return
		if grid_helper and grid_helper.scale_changed.is_connected(_on_scale_changed):
			grid_helper.scale_changed.disconnect(_on_scale_changed)
		grid_helper = gh
		if grid_helper:
			grid_helper.scale_changed.connect(_on_scale_changed)
		redraw_notes()

var layout: LaneLayout = LaneLayout.chromatic():
	set(l):
		if layout == l:
			return
		if layout and layout.changed.is_connected(_on_layout_changed):
			layout.changed.disconnect(_on_layout_changed)
		layout = l if l else LaneLayout.chromatic()
		layout.changed.connect(_on_layout_changed)
		_on_layout_changed()

## The part of this control that is on screen, in its own coordinates. Set every frame by
## MidiEditor; only leaving what is already drawn (`_drawn_rect`) redraws.
var view_rect := Rect2():
	set(r):
		if view_rect != r:
			view_rect = r
			if _scale_moved or not _drawn_rect.encloses(r):
				redraw_notes()

## The part of this control the last draw covered.
var _drawn_rect := Rect2()
## Zoomed since the last draw. A zoom redraws on every frame, so it draws just the view; a scroll
## draws half a view more on every side, so the next steps redraw nothing.
var _scale_moved := false
var _canvas := Control.new()

## Test hook: how many times the notes were drawn.
var draws := 0


## Redraw the notes after a change to them, their look or their place.
func redraw_notes() -> void:
	_canvas.queue_redraw()


func _on_scale_changed() -> void:
	_scale_moved = true
	redraw_notes()

## The tracks in list order, and which of them can be hit and erased.
var _tracks: Array[Track] = []
var _editable: Dictionary = {}  # Track -> true
var _drawn: Dictionary = {}  # Track -> true, every track in _tracks

## The note selection. Selected notes of the drawn tracks are drawn selected (full alpha and an
## outline); those of the excluded track are the NoteEditor's to draw.
var selection: NoteSelectionModel = null:
	set(m):
		if selection == m:
			return
		if selection and selection.set_changed.is_connected(redraw_notes):
			selection.set_changed.disconnect(redraw_notes)
		selection = m
		if selection:
			selection.set_changed.connect(redraw_notes)
		redraw_notes()

## Ctrl+drag duplicates of notes of other tracks, not in any clip yet: {data (start in song
## ticks), track}. Drawn translucent.
var _pending: Array = []


func set_pending_notes(pending: Array) -> void:
	_pending = pending.duplicate()
	redraw_notes()


## The track that is not drawn because a NoteEditor shows it (the active one).
var excluded_track: Track = null:
	set(t):
		if excluded_track != t:
			excluded_track = t
			redraw_notes()

## Clips whose note signals are connected.
var _watched_clips: Dictionary = {}  # Clip -> true

## Clip -> {notes: Array[MidiNoteData] sorted by start_tick, max_duration: int}.
var _index: Dictionary = {}
## Track colour -> PackedColorArray of the fill per velocity shade.
var _shades: Dictionary = {}

## Test hook: how many clip indexes were built.
var index_builds := 0


func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	layout.changed.connect(_on_layout_changed)
	_canvas.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_canvas.draw.connect(_draw_notes)
	add_child(_canvas, false, Node.INTERNAL_MODE_FRONT)


func _get_minimum_size() -> Vector2:
	return Vector2(0, layout.total_height())


func _on_layout_changed() -> void:
	update_minimum_size()
	redraw_notes()


## Know `tracks` (list order). `editable` is the subset whose notes `note_at` can hit.
func set_tracks(tracks: Array[Track], editable: Array[Track]) -> void:
	var same_tracks := tracks == _tracks
	if not same_tracks:
		_disconnect_all()
		_tracks = tracks.duplicate()
		_drawn.clear()
		for t in _tracks:
			_watch_track(t)
			_drawn[t] = true
	_editable.clear()
	for t in editable:
		_editable[t] = true
	redraw_notes()


## Opacity of a track's notes: editable tracks slightly dimmed, view-only ones more.
func alpha_for(t: Track) -> float:
	return ALPHA_EDITABLE if _editable.has(t) else ALPHA_VIEW_ONLY


func track_count() -> int:
	return _tracks.size()


## Song tick the last instance on the drawn tracks ends at.
func content_end_ticks() -> int:
	var end_ticks := 0
	for t in _tracks:
		for ci in t.clip_instances:
			if ci:
				end_ticks = maxi(end_ticks, ci.get_end_ticks())
	return end_ticks


# ============================================================================
# CHANGE TRACKING
# ============================================================================

func _watch_track(t: Track) -> void:
	t.color_changed.connect(_on_track_color_changed)
	t.clip_instance_added.connect(_on_instance_added)
	t.clip_instance_removed.connect(_on_instance_removed)
	for ci in t.clip_instances:
		_watch_instance(ci)


func _watch_instance(ci: ClipInstance) -> void:
	if ci == null:
		return
	if not ci.instance_modified.is_connected(_on_instance_modified):
		ci.instance_modified.connect(_on_instance_modified)
	if ci.clip:
		_watch_clip(ci.clip)


func _disconnect_all() -> void:
	for t in _tracks:
		if not is_instance_valid(t):
			continue
		if t.color_changed.is_connected(_on_track_color_changed):
			t.color_changed.disconnect(_on_track_color_changed)
		if t.clip_instance_added.is_connected(_on_instance_added):
			t.clip_instance_added.disconnect(_on_instance_added)
		if t.clip_instance_removed.is_connected(_on_instance_removed):
			t.clip_instance_removed.disconnect(_on_instance_removed)
		for ci in t.clip_instances:
			if ci and ci.instance_modified.is_connected(_on_instance_modified):
				ci.instance_modified.disconnect(_on_instance_modified)
	for c in _watched_clips.keys():
		_unwatch_clip(c)
	_watched_clips.clear()
	_index.clear()
	_shades.clear()
	_drawn.clear()
	_tracks.clear()


func _exit_tree() -> void:
	_disconnect_all()


func _on_track_color_changed(_color: Color) -> void:
	track_recolored.emit()
	_shades.clear()
	redraw_notes()


func _on_instance_modified() -> void:
	redraw_notes()
	content_extent_changed.emit()


func _on_instance_added(instance: ClipInstance) -> void:
	_watch_instance(instance)
	redraw_notes()
	content_extent_changed.emit()
	notes_changed.emit()


func _on_instance_removed(_instance: ClipInstance) -> void:
	redraw_notes()
	content_extent_changed.emit()
	notes_changed.emit()


func _watch_clip(c: Clip) -> void:
	if _watched_clips.has(c):
		return
	_watched_clips[c] = true
	# The bound Callable is what gets connected, so it is also what disconnect is given.
	var cb := _on_clip_notes_changed.bind(c)
	c.midi_note_added.connect(cb)
	c.midi_note_removed.connect(cb)
	c.midi_note_changed.connect(cb)


func _unwatch_clip(c: Clip) -> void:
	if not is_instance_valid(c):
		return
	var cb := _on_clip_notes_changed.bind(c)
	if c.midi_note_added.is_connected(cb):
		c.midi_note_added.disconnect(cb)
	if c.midi_note_removed.is_connected(cb):
		c.midi_note_removed.disconnect(cb)
	if c.midi_note_changed.is_connected(cb):
		c.midi_note_changed.disconnect(cb)


func _on_clip_notes_changed(_note: MidiNoteData, c: Clip) -> void:
	_index.erase(c)
	redraw_notes()
	notes_changed.emit()


# ============================================================================
# NOTE INDEX
# ============================================================================

## The clip's notes sorted by start tick, with its longest note. Built the first time the
## clip is on screen or searched, and dropped when its notes change.
func _index_of(c: Clip) -> Dictionary:
	var entry = _index.get(c)
	if entry != null:
		return entry
	index_builds += 1
	var notes: Array[MidiNoteData] = c.midi_notes.duplicate()
	var sorted := true
	var max_duration := 0
	var previous := -1
	var keys := PackedInt64Array()
	for i in notes.size():
		var nd := notes[i]
		if nd.start_tick < previous:
			sorted = false
		previous = nd.start_tick
		max_duration = maxi(max_duration, nd.duration_ticks)
		keys.append(nd.start_tick * SORT_KEY_STRIDE + i)
	if not sorted:
		# Sort packed keys (start tick, then position) natively; a script comparator
		# over every clip in the project would be slow.
		keys.sort()
		var ordered: Array[MidiNoteData] = []
		for key in keys:
			ordered.append(notes[posmod(key, SORT_KEY_STRIDE)])
		notes = ordered
	entry = {"notes": notes, "max_duration": max_duration}
	_index[c] = entry
	return entry


## Index of the first note starting at or after `tick` (notes.size() when none does).
static func _first_at_or_after(notes: Array[MidiNoteData], tick: int) -> int:
	var lo := 0
	var hi := notes.size()
	while lo < hi:
		@warning_ignore("integer_division")
		var mid := (lo + hi) / 2
		if notes[mid].start_tick < tick:
			lo = mid + 1
		else:
			hi = mid
	return lo


# ============================================================================
# DRAWING
# ============================================================================

## Fill colours for a track's notes, one per velocity shade, at the track's dimming.
func _fills_for(t: Track) -> PackedColorArray:
	var base := t.color
	var fills = _shades.get(base)
	if fills == null:
		fills = PackedColorArray()
		var display := Utils.display_color(base)
		for i in VisualNote.VELOCITY_SHADES:
			var normalized := float(i) / (VisualNote.VELOCITY_SHADES - 1)
			var brightness := lerpf(BRIGHTNESS_MIN, BRIGHTNESS_MAX, normalized)
			fills.append(Utils.display_color(Color.from_hsv(display.h, display.s, brightness)))
		_shades[base] = fills
	return fills


static func _shade_of(velocity: float) -> int:
	var normalized := (velocity * 127.0 - 1.0) / 126.0
	return clampi(roundi(normalized * (VisualNote.VELOCITY_SHADES - 1)), 0, VisualNote.VELOCITY_SHADES - 1)


func _draw_notes() -> void:
	draws += 1
	_drawn_rect = view_rect if _scale_moved else view_rect.grow_individual(
			view_rect.size.x * 0.5, view_rect.size.y * 0.5, view_rect.size.x * 0.5, view_rect.size.y * 0.5)
	_scale_moved = false
	if grid_helper == null or _tracks.is_empty():
		return
	var first_tick := grid_helper.pixels_to_ticks(_drawn_rect.position.x)
	var last_tick := grid_helper.pixels_to_ticks(_drawn_rect.end.x)
	var top := _drawn_rect.position.y - layout.row_height
	var bottom := _drawn_rect.end.y
	for t in _tracks:
		if t == excluded_track:
			continue
		var fills := _fills_for(t)
		var alpha := alpha_for(t)
		for ci in t.clip_instances:
			if ci == null or ci.clip == null:
				continue
			# Instances outside the screen cost nothing, not even their index.
			if ci.get_end_ticks() < first_tick or ci.start_ticks > last_tick:
				continue
			_draw_instance(ci, fills, alpha, first_tick, last_tick, top, bottom)
			if ci.loop_enabled:
				_draw_loop_repeats(ci, fills, alpha, first_tick, last_tick, top, bottom)
	if selection != null and not selection.is_empty():
		_draw_selected_refs(first_tick, last_tick, top, bottom)
	for entry in _pending:
		var rect := NotePlacement.note_rect(entry.data, 0, layout, grid_helper)
		if rect.has_area() and rect.end.y >= top and rect.position.y <= bottom:
			var fill := _fills_for(entry.track)[_shade_of(entry.data.velocity)]
			fill.a = 0.55
			_canvas.draw_rect(rect, fill)
			_canvas.draw_rect(rect, SELECTED_OUTLINE, false, 1.0)


func _draw_instance(ci: ClipInstance, fills: PackedColorArray, alpha: float,
		first_tick: int, last_tick: int, top: float, bottom: float) -> void:
	var entry := _index_of(ci.clip)
	var notes: Array[MidiNoteData] = entry.notes
	var origin := ci.content_origin_ticks()
	# A note starting before the screen can still reach into it, by at most the longest note.
	var i := _first_at_or_after(notes, first_tick - origin - int(entry.max_duration))
	var end_of_screen := last_tick - origin
	while i < notes.size():
		var nd := notes[i]
		i += 1
		if nd.start_tick > end_of_screen:
			break
		if not ci.plays_clip_span(nd.start_tick, nd.start_tick + nd.duration_ticks):
			continue
		var rect := NotePlacement.note_rect(nd, origin, layout, grid_helper)
		if not rect.has_area() or rect.end.y < top or rect.position.y > bottom:
			continue
		_fill(rect, fills, nd, alpha)


## Fill one note of the index pass. Selected notes are skipped: _draw_selected_refs draws every
## visual of them from the refs, so a gesture that moves their data cannot leave them behind in
## the (then stale) index.
func _fill(rect: Rect2, fills: PackedColorArray, nd: MidiNoteData, alpha: float) -> void:
	if selection != null and selection.has(nd):
		return
	var color := fills[_shade_of(nd.velocity)]
	color.a = alpha
	_canvas.draw_rect(rect, color)


func _draw_selected(rect: Rect2, fills: PackedColorArray, nd: MidiNoteData) -> void:
	_canvas.draw_rect(rect, fills[_shade_of(nd.velocity)])
	_canvas.draw_rect(rect, SELECTED_OUTLINE, false, 1.0)


## The selected notes, straight from the refs: every visual of each (its note on every instance
## of its clip on the drawn tracks, and the loop repeats of those), at full alpha with an outline.
## Reading the refs and not the index keeps them right while a gesture moves their data without
## telling the clips. The instance a ref was reached through is drawn even when its note has been
## dragged out of the played window, like the note editor does until the drop.
func _draw_selected_refs(first_tick: int, last_tick: int, top: float, bottom: float) -> void:
	var instances_of := {}  # Clip -> Array[ClipInstance] on the drawn tracks, only selected clips
	for ref in selection.refs:
		var c := ref.clip
		if c != null:
			instances_of[c] = []
	for t in _tracks:
		if t == excluded_track:
			continue
		for ci in t.clip_instances:
			if ci != null and instances_of.has(ci.clip):
				instances_of[ci.clip].append(ci)
	# Per instance, found once for all notes: where it plays its content, the track's fills and
	# the loop passes that overlap the screen.
	var origin_of := {}
	var fills_of := {}
	var passes_of := {}  # ClipInstance -> Array[Vector3i]
	for list: Array in instances_of.values():
		for ci: ClipInstance in list:
			origin_of[ci] = ci.content_origin_ticks()
			fills_of[ci] = _fills_for(ci.track)
			var shown: Array[Vector3i] = []
			if ci.loop_enabled:
				var segments := ci.get_loop_segments()
				for k in range(1, segments.size()):
					var seg := segments[k]
					if ci.start_ticks + seg.y >= first_tick and ci.start_ticks + seg.x <= last_tick:
						shown.append(seg)
			passes_of[ci] = shown
	for ref in selection.refs:
		var c := ref.clip
		if c == null:
			continue
		var nd := ref.data
		var end_offset := nd.start_tick + nd.duration_ticks
		for ci: ClipInstance in instances_of[c]:
			var origin: int = origin_of[ci]
			var fills: PackedColorArray = fills_of[ci]
			var start := origin + nd.start_tick
			if start <= last_tick and origin + end_offset >= first_tick \
					and (ci == ref.instance or ci.plays_clip_span(nd.start_tick, end_offset)):
				var rect := NotePlacement.note_rect(nd, origin, layout, grid_helper)
				if rect.has_area() and rect.end.y >= top and rect.position.y <= bottom:
					_draw_selected(rect, fills, nd)
			var shown_passes: Array[Vector3i] = passes_of[ci]
			for seg in shown_passes:
				var rect := NotePlacement.repeat_rect(nd, ci, seg, layout, grid_helper)
				if rect.has_area() and rect.end.y >= top and rect.position.y <= bottom:
					_draw_selected(rect, fills, nd)


## The passes after the first of a looped instance: the notes starting in the loop region
## again, cut off where the loop wraps (the engine ends them there).
func _draw_loop_repeats(ci: ClipInstance, fills: PackedColorArray, alpha: float,
		first_tick: int, last_tick: int, top: float, bottom: float) -> void:
	var entry := _index_of(ci.clip)
	var notes: Array[MidiNoteData] = entry.notes
	var segments := ci.get_loop_segments()
	for k in range(1, segments.size()):
		var seg := segments[k]
		var seg_song_start := ci.start_ticks + seg.x
		var seg_song_end := ci.start_ticks + seg.y
		if seg_song_end < first_tick:
			continue
		if seg_song_start > last_tick:
			break
		var content_start := seg.z
		var content_end := content_start + (seg.y - seg.x)
		# A pass only plays the notes that start inside it.
		var i := _first_at_or_after(notes, content_start)
		while i < notes.size():
			var nd := notes[i]
			i += 1
			if nd.start_tick >= content_end:
				break
			var rect := NotePlacement.repeat_rect(nd, ci, seg, layout, grid_helper)
			if not rect.has_area() or rect.end.y < top or rect.position.y > bottom:
				continue
			_fill(rect, fills, nd, alpha)


# ============================================================================
# HIT-TESTING
# ============================================================================

## The note of an editable track under `local_pos` (this control's coordinates), as
## {track, instance, data}, or {}. Tracks are searched in list order, so of overlapping notes
## the earlier track wins, and within a track the one drawn last.
func note_at(local_pos: Vector2) -> Dictionary:
	if grid_helper == null or _editable.is_empty():
		return {}
	if local_pos.y < 0.0 or local_pos.y >= layout.total_height():
		return {}
	var pitch := layout.y_to_pitch(local_pos.y)
	if pitch < 0:
		return {}
	var tick := grid_helper.pixels_to_ticks(local_pos.x)
	for t in _tracks:
		if t == excluded_track or not _editable.has(t):
			continue
		var hit := _note_at_on_track(t, local_pos, tick, pitch)
		if not hit.is_empty():
			return hit
	return {}


## Every drawn track with a note under `local_pos`, editable or not, in list order. Leaves out
## the excluded track, like the drawing does.
func tracks_at(local_pos: Vector2) -> Array[Track]:
	var out: Array[Track] = []
	if grid_helper == null or local_pos.y < 0.0 or local_pos.y >= layout.total_height():
		return out
	var pitch := layout.y_to_pitch(local_pos.y)
	if pitch < 0:
		return out
	var tick := grid_helper.pixels_to_ticks(local_pos.x)
	for t in _tracks:
		if t != excluded_track and not _note_at_on_track(t, local_pos, tick, pitch).is_empty():
			out.append(t)
	return out


func _note_at_on_track(t: Track, local_pos: Vector2, tick: int, pitch: int) -> Dictionary:
	var found := {}
	for ci in t.clip_instances:
		if ci == null or ci.clip == null:
			continue
		var entry := _index_of(ci.clip)
		var notes: Array[MidiNoteData] = entry.notes
		var origin := ci.content_origin_ticks()
		var clip_tick := tick - origin
		var i := _first_at_or_after(notes, clip_tick - int(entry.max_duration))
		while i < notes.size():
			var nd := notes[i]
			i += 1
			if nd.start_tick > clip_tick:
				break
			if nd.note != pitch or not ci.plays_clip_span(nd.start_tick, nd.start_tick + nd.duration_ticks):
				continue
			if NotePlacement.note_rect(nd, origin, layout, grid_helper).has_point(local_pos):
				found = {"track": t, "instance": ci, "data": nd, "pass": 0}
		if ci.loop_enabled and tick >= ci.start_ticks and tick < ci.get_end_ticks():
			var repeat := _repeat_at(ci, notes, local_pos, tick, pitch)
			if not repeat.is_empty():
				found = {"track": t, "instance": ci, "data": repeat["data"], "pass": repeat["pass"]}
	return found


## The note whose loop repeat on `ci` is under `local_pos` as {data, pass}, or {}.
func _repeat_at(ci: ClipInstance, notes: Array[MidiNoteData], local_pos: Vector2, tick: int, pitch: int) -> Dictionary:
	var segments := ci.get_loop_segments()
	for k in range(1, segments.size()):
		var seg := segments[k]
		if tick < ci.start_ticks + seg.x or tick >= ci.start_ticks + seg.y:
			continue
		var found: MidiNoteData = null
		var i := _first_at_or_after(notes, seg.z)
		var content_end := seg.z + seg.y - seg.x
		while i < notes.size() and notes[i].start_tick < content_end:
			var nd := notes[i]
			i += 1
			if nd.note == pitch and NotePlacement.repeat_rect(nd, ci, seg, layout, grid_helper).has_point(local_pos):
				found = nd
		return {"data": found, "pass": k} if found != null else {}
	return {}


# ============================================================================
# SELECTION QUERIES
# ============================================================================
# Hit-testing and box select run on the data, over any of the tracks (the focus track too:
# the layer knows every drawn track, it just does not draw the excluded one). They apply the
# same rules as NoteContainer: only the played window of an instance, loop repeats cut at the
# loop wrap (NotePlacement), pitches without a row never.

## The notes of `tracks` whose rect (this control's coordinates) intersects `box`, one ref per
## note (the first in track, instance and pass order). A note reached through a loop repeat is
## a ref with that pass.
func notes_in_rect(box: Rect2, tracks: Array) -> Array[NoteRef]:
	var first_tick := grid_helper.pixels_to_ticks(box.position.x)
	var last_tick := grid_helper.pixels_to_ticks(box.end.x)
	return _collect(box, first_tick, last_tick, tracks)


## The notes of `tracks` that play within song ticks [start_tick, end_tick), on any pitch.
func notes_in_range(start_tick: int, end_tick: int, tracks: Array) -> Array[NoteRef]:
	var box := Rect2(grid_helper.ticks_to_pixels(start_tick), -1.0e6,
		grid_helper.ticks_to_pixels(end_tick) - grid_helper.ticks_to_pixels(start_tick), 2.0e6)
	return _collect(box, start_tick, end_tick, tracks)


## Every shown note of `tracks`.
func notes_of(tracks: Array) -> Array[NoteRef]:
	return _collect(Rect2(-1.0e12, -1.0e6, 2.0e12, 2.0e6), -(1 << 40), 1 << 40, tracks)


func _collect(box: Rect2, first_tick: int, last_tick: int, tracks: Array) -> Array[NoteRef]:
	var out: Array[NoteRef] = []
	if grid_helper == null:
		return out
	var seen := {}
	for t: Track in tracks:
		for ci in t.clip_instances:
			if ci == null or ci.clip == null:
				continue
			if ci.get_end_ticks() < first_tick or ci.start_ticks > last_tick:
				continue
			var entry := _index_of(ci.clip)
			var notes: Array[MidiNoteData] = entry.notes
			var origin := ci.content_origin_ticks()
			var i := _first_at_or_after(notes, first_tick - origin - int(entry.max_duration))
			while i < notes.size():
				var nd := notes[i]
				i += 1
				if nd.start_tick > last_tick - origin:
					break
				if seen.has(nd) or not ci.plays_clip_span(nd.start_tick, nd.start_tick + nd.duration_ticks):
					continue
				if NotePlacement.note_rect(nd, origin, layout, grid_helper).intersects(box):
					seen[nd] = true
					out.append(NoteRef.new(ci, nd, 0))
			if ci.loop_enabled:
				var segments := ci.get_loop_segments()
				for k in range(1, segments.size()):
					var seg := segments[k]
					if ci.start_ticks + seg.y < first_tick or ci.start_ticks + seg.x > last_tick:
						continue
					var content_end := seg.z + seg.y - seg.x
					var j := _first_at_or_after(notes, seg.z)
					while j < notes.size() and notes[j].start_tick < content_end:
						var nd := notes[j]
						j += 1
						if seen.has(nd):
							continue
						if NotePlacement.repeat_rect(nd, ci, seg, layout, grid_helper).intersects(box):
							seen[nd] = true
							out.append(NoteRef.new(ci, nd, k))
	return out

