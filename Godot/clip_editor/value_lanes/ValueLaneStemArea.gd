## The drawing and editing surface of one value lane: a stem per note, sitting at the note's
## start or end, as tall as the note's value. Draws everything in one _draw() and runs the
## gestures (paint, offset, scale, line, reset, exact value). The maths lives in
## ValueLaneEdits; the stems come from MidiEditor.value_stems(), so they sit exactly under
## the notes they belong to.
class_name ValueLaneStemArea extends Control

## A gesture ended on `note` (it becomes the "last touched note" for new notes).
signal note_touched(note: MidiNoteData)
## Right click: the lane shows its menu at `global_pos`.
signal context_requested(global_pos: Vector2)

enum Gesture { NONE, PAINT, OFFSET, SCALE, LINE, TILT_LEFT, TILT_RIGHT, COMPRESS }

## Pixels either side of the pointer that count as "the same x" (a chord's stems).
const CHORD_TOLERANCE := 3.0
## Movement after a Ctrl press before it becomes a line instead of a click.
const LINE_THRESHOLD := 3.0
const STEM_WIDTH := 2.0
const HEAD_SIZE := 5.0
## Side of the square selection handles (tilt left / right, compress).
const HANDLE_SIZE := 9.0
const HANDLE_GAP := 7.0
const HISTORY_NAME := "Edit %s"

var midi_editor: MidiEditor = null
var descriptor: NoteValueDescriptor = null:
	set(d):
		descriptor = d
		queue_redraw()

var _gesture := Gesture.NONE:
	set(value):
		_gesture = value
		if value == Gesture.NONE:
			Hotkeys.end_state(self)
		else:
			Hotkeys.begin_state(self, "value_lane_draw")
var _press_pos := Vector2.ZERO
var _fine := FineDrag.new()
var _last_point := Vector2.ZERO
## Stems and note -> clip map frozen at the press, so a gesture doesn't rebuild them per motion.
var _stems: Array[Dictionary] = []
var _clip_by_note: Dictionary = {}  # MidiNoteData -> Clip
## Values at the press of every note an offset / scale gesture acts on (and of every touched
## note, for the "did it change" check on release).
var _originals: Dictionary = {}  # MidiNoteData -> float
## Everything touched by the gesture, for the refresh and the engine sync on release.
var _touched: Dictionary = {}  # MidiNoteData -> Clip
## The stems a paint drag holds: they keep following the pointer's y wherever it goes until it
## crosses another stem, which takes over.
var _grabbed: Array[MidiNoteData] = []
var _before: Dictionary = {}
## x of every note a handle gesture acts on (frozen at the press) and the readout it shows.
var _note_x: Dictionary = {}  # MidiNoteData -> float
var _handle_text := ""
var _hover_handle := Gesture.NONE
var _line_end := Vector2.ZERO
var _moved := false
var _hovered: MidiNoteData = null
var _tooltip: ValueTooltip = null
var _last_audition_velocity := -1
## Mirrors the note area's playhead; drawn above the stems.
var _playhead: TextureRect = null


## Theme primary accent, cached for the draw loop (UiColors.role must not run there).
var _primary_accent := Color("#624d99")


func _refresh_theme_colors() -> void:
	var theme := ThemeDB.get_project_theme()
	if theme != null and theme.has_color(&"accent_primary", &"Sonara"):
		_primary_accent = UiColors.role(&"accent_primary")
	queue_redraw()


func _ready() -> void:
	_refresh_theme_colors()
	Hotkeys.set_context(self, "value_lanes")
	clip_contents = true
	mouse_filter = Control.MOUSE_FILTER_STOP
	_tooltip = ValueTooltip.attach(self)
	_playhead = TextureRect.new()
	_playhead.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_playhead.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_playhead.stretch_mode = TextureRect.STRETCH_SCALE
	_playhead.visible = false
	add_child(_playhead)


## Follow the note area's playhead (it moves every frame during playback).
func _process(_delta: float) -> void:
	if midi_editor == null or _playhead == null:
		return
	var src: TextureRect = midi_editor.playhead
	_playhead.visible = src.visible
	if not src.visible:
		return
	_playhead.texture = src.texture
	_playhead.position = Vector2(src.global_position.x - global_position.x, 0.0)
	_playhead.size = Vector2(src.size.x, size.y)


## Follow `editor`: redraw whenever the notes, the selection, the zoom or the scroll change.
func bind(editor: MidiEditor) -> void:
	midi_editor = editor
	if editor.grid_helper:
		_connect_once(editor.grid_helper.changed, queue_redraw)
	_connect_once(editor.h_scroll.get_h_scroll_bar().value_changed, _on_scrolled)
	_connect_once(editor.hovered_note_changed, _on_hover_changed)
	for ne in editor.note_editors:
		_connect_once(ne.notes_changed, queue_redraw)
		_connect_once(ne.notes_refreshed, queue_redraw)
	_connect_once(editor.note_selection.changed, queue_redraw)
	_connect_once(editor.note_selection.set_changed, queue_redraw)
	queue_redraw()


func _connect_once(sig: Signal, callable: Callable) -> void:
	if not sig.is_connected(callable):
		sig.connect(callable)


func _on_scrolled(_v: float) -> void:
	queue_redraw()


func _on_hover_changed(_note: MidiNoteData) -> void:
	queue_redraw()


# ============================================================================
# GEOMETRY
# ============================================================================

## x of the note area's scroll content origin, in this control's coordinates.
func _origin_offset() -> float:
	return midi_editor.h_scroll.global_position.x - global_position.x


## Stem x in this control's coordinates.
func stem_x(stem: Dictionary) -> float:
	var x: float = stem["x_end"] if descriptor.anchor == NoteValueDescriptor.Anchor.END else stem["x_start"]
	return x + _origin_offset() + midi_editor.stems_offset()


## y of the top of a stem with value `v`.
func stem_top(v: float) -> float:
	var span := descriptor.max_value - descriptor.min_value
	var t := 0.0 if span <= 0.0 else clampf((v - descriptor.min_value) / span, 0.0, 1.0)
	return size.y * (1.0 - t)


## The stems to act on: frozen during a gesture, fresh otherwise.
func _current_stems() -> Array[Dictionary]:
	return _stems if _gesture != Gesture.NONE else midi_editor.value_stems()


# ============================================================================
# DRAWING
# ============================================================================

func _draw() -> void:
	if midi_editor == null or descriptor == null:
		return
	draw_rect(Rect2(Vector2.ZERO, size), midi_editor.note_lanes.note_lane_color_white)
	_draw_grid()
	# The hovered stem goes last, so the other stems of its chord don't cover it.
	var stems := _current_stems()
	var dim := _has_selection(stems)
	var hovered: Array[Dictionary] = []
	# Skip what is off screen before anything else: with many notes, most of them are.
	var x_key := "x_end" if descriptor.anchor == NoteValueDescriptor.Anchor.END else "x_start"
	var left := -(_origin_offset() + midi_editor.stems_offset())
	var right := left + size.x
	for stem in stems:
		var x: float = stem[x_key]
		if x < left or x > right:
			continue
		if _is_highlighted(stem["note_data"]):
			hovered.append(stem)
		else:
			_draw_stem(stem, false, dim)
	for stem in hovered:
		_draw_stem(stem, true, dim)
	_draw_handles(stems)
	if _gesture == Gesture.LINE and _moved:
		draw_line(_press_pos, _line_end, Color(1, 1, 1, 0.8), 1.5)


## Hit rectangles of the selection handles by gesture: tilt left / right on the top corners
## of the selected stems' bounds, compress fixed at the lane's bottom right. Empty unless two or more
## notes are selected.
func _handle_rects(stems: Array[Dictionary]) -> Dictionary:
	var lo := INF
	var hi := -INF
	var top := INF
	var count := 0
	var x_key := "x_end" if descriptor.anchor == NoteValueDescriptor.Anchor.END else "x_start"
	var offset := _origin_offset() + midi_editor.stems_offset()
	for stem in stems:
		if not stem["selected"] or stem["ghost"]:
			continue
		count += 1
		var x: float = stem[x_key] + offset
		lo = minf(lo, x)
		hi = maxf(hi, x)
		top = minf(top, stem_top(descriptor.get_value(stem["note_data"])))
	if count < 2:
		return {}
	var half := HANDLE_SIZE * 0.5
	var y := clampf(top - HANDLE_GAP - half, half + 1.0, maxf(size.y - 3.0 * HANDLE_SIZE, half + 1.0))
	var left_x := clampf(lo - HANDLE_GAP, half + 1.0, size.x - half - 1.0)
	var right_x := clampf(hi + HANDLE_GAP, half + 1.0, size.x - half - 1.0)
	var box := Vector2.ONE * HANDLE_SIZE
	return {
		Gesture.TILT_LEFT: Rect2(Vector2(left_x - half, y - half), box),
		Gesture.TILT_RIGHT: Rect2(Vector2(right_x - half, y - half), box),
		Gesture.COMPRESS: Rect2(Vector2(right_x - half, size.y - HANDLE_SIZE - 2.0), box),
	}


func _handle_at(pos: Vector2) -> Gesture:
	var rects := _handle_rects(_current_stems())
	for g in rects:
		if (rects[g] as Rect2).grow(2.0).has_point(pos):
			return g
	return Gesture.NONE


func _draw_handles(stems: Array[Dictionary]) -> void:
	var active := _gesture if _gesture in [Gesture.TILT_LEFT, Gesture.TILT_RIGHT, Gesture.COMPRESS] else _hover_handle
	var rects := _handle_rects(stems)
	for g in rects:
		var rect: Rect2 = rects[g]
		var color := Color.WHITE if g == active else _primary_accent.lightened(0.35)
		draw_rect(rect, color)
		draw_rect(rect, Color(0, 0, 0, 0.6), false, 1.0)
		# A little glyph: arrows for the tilts, a squeeze for the compressor.
		var c := rect.get_center()
		var ink := Color(0, 0, 0, 0.7)
		if g == Gesture.COMPRESS:
			draw_line(c + Vector2(-2.5, -1.5), c + Vector2(2.5, -1.5), ink, 1.0)
			draw_line(c + Vector2(-2.5, 1.5), c + Vector2(2.5, 1.5), ink, 1.0)
		else:
			var dir := -1.0 if g == Gesture.TILT_LEFT else 1.0
			draw_line(c + Vector2(-2.5 * dir, 2.0), c + Vector2(2.5 * dir, -2.0), ink, 1.0)


## Whether any stem belongs to a selected note (then only those are editable).
func _has_selection(stems: Array[Dictionary]) -> bool:
	for stem in stems:
		if stem["selected"]:
			return true
	return false


## The stems a plain click / paint can reach: the selected ones when there is a selection.
func _editable_stems() -> Array[Dictionary]:
	var stems := _current_stems()
	if not _has_selection(stems):
		return stems
	var out: Array[Dictionary] = []
	for stem in stems:
		if stem["selected"]:
			out.append(stem)
	return out


## Stems shown highlighted: the ones a gesture is adjusting, else the hovered one.
func _is_highlighted(nd: MidiNoteData) -> bool:
	match _gesture:
		Gesture.PAINT:
			return nd in _grabbed
		Gesture.OFFSET, Gesture.SCALE:
			return _originals.has(nd)
		Gesture.LINE, Gesture.TILT_LEFT, Gesture.TILT_RIGHT, Gesture.COMPRESS:
			return false
	return nd == midi_editor.hovered_note_data


func _draw_stem(stem: Dictionary, hovered: bool, dim: bool = false) -> void:
	var x := stem_x(stem)
	if x < 0.0 or x > size.x:
		return
	# A stem on the very edge (a note at tick 0) would be half clipped: nudge it inside.
	var edge := HEAD_SIZE * 0.5
	x = clampf(x, edge, size.x - edge)
	var nd: MidiNoteData = stem["note_data"]
	var top := stem_top(descriptor.get_value(nd))
	# Editable stems use the theme's primary accent; ghosts keep their track colour, dimmed.
	var color: Color = Utils.display_color(stem["color"]) if stem["ghost"] else _primary_accent
	var width := STEM_WIDTH
	if stem["ghost"]:
		color.a = 0.35
	if stem["selected"]:
		color = color.lightened(0.35)
		width += 1.0
	elif dim:
		color.a *= 0.5
	if hovered:
		color = Color.WHITE
	draw_line(Vector2(x, size.y), Vector2(x, top), color, width)
	draw_rect(Rect2(x - edge, top - edge, HEAD_SIZE, HEAD_SIZE), color)


## The note area's grid lines, in its colours, behind the stems.
func _draw_grid() -> void:
	var gh := midi_editor.grid_helper
	var renderer := midi_editor.grid_renderer
	if gh == null or renderer == null or not renderer.visible:
		return
	var off := _origin_offset()
	for line in gh.get_visible_grid_lines(-off, size.x - off):
		var x: float = line.x + off
		if x < 0.0 or x > size.x:
			continue
		_draw_grid_line(x, line.width(), line.color(renderer.subdivision_line_color, renderer.beat_line_color, renderer.bar_line_color))


## Same pixel-snapped line as GridRenderer._draw_grid_line.
func _draw_grid_line(x: float, width: float, color: Color) -> void:
	var left := roundf(x) - floorf(width * 0.5)
	draw_rect(Rect2(left, 0.0, width, size.y), color, true, -1.0, false)


# ============================================================================
# TARGETS
# ============================================================================

## The notes a gesture at x acts on: the selection when one exists, otherwise the stems at x
## (a chord).
func targets_at(x: float) -> Array[MidiNoteData]:
	var selected := midi_editor.selected_note_data()
	if not selected.is_empty():
		return selected
	return _chord_at(x, x)


## Notes of the stems whose x lies within the tolerance of [x0, x1]; with no stem there, the
## note of the stem nearest their midpoint (a click anywhere acts on the closest stem).
func _chord_at(x0: float, x1: float) -> Array[MidiNoteData]:
	var lo := minf(x0, x1) - CHORD_TOLERANCE
	var hi := maxf(x0, x1) + CHORD_TOLERANCE
	var out: Array[MidiNoteData] = []
	for stem in _editable_stems():
		var x := stem_x(stem)
		if x >= lo and x <= hi and stem["note_data"] not in out:
			out.append(stem["note_data"])
	if out.is_empty():
		var nearest := _nearest_stem_note((x0 + x1) * 0.5)
		if nearest != null:
			out.append(nearest)
	return out


## Note of the stem nearest `x` (ties go to the first stem), or null with no stems.
func _nearest_stem_note(x: float) -> MidiNoteData:
	var best: MidiNoteData = null
	var best_d := INF
	for stem in _editable_stems():
		var d := absf(stem_x(stem) - x)
		if d < best_d:
			best_d = d
			best = stem["note_data"]
	return best


## Note of the stem nearest `pos` x (so hovering anywhere highlights the closest stem), or
## null with no stems. Of a chord's stems (the same x), the one whose head is nearest `pos` y.
func _note_near(pos: Vector2) -> MidiNoteData:
	var stems := _editable_stems()
	var best_d := CHORD_TOLERANCE + 0.001
	for stem in stems:
		best_d = minf(best_d, absf(stem_x(stem) - pos.x))
	var best: MidiNoteData = null
	var best_dy := INF
	for stem in stems:
		if absf(stem_x(stem) - pos.x) > best_d + 1.0:
			continue
		var dy := absf(stem_top(descriptor.get_value(stem["note_data"])) - pos.y)
		if dy < best_dy:
			best_dy = dy
			best = stem["note_data"]
	return best


# ============================================================================
# INPUT
# ============================================================================

func _gui_input(event: InputEvent) -> void:
	if midi_editor == null or descriptor == null:
		return
	if event is InputEventMouseButton:
		_on_button(event)
	elif event is InputEventMouseMotion:
		_on_motion(event)


func _on_button(event: InputEventMouseButton) -> void:
	if event.button_index == MOUSE_BUTTON_RIGHT and event.pressed:
		context_requested.emit(event.global_position)
		accept_event()
		return
	if event.button_index != MOUSE_BUTTON_LEFT:
		return
	if event.pressed:
		if event.double_click and not event.ctrl_pressed and not event.alt_pressed \
				and _handle_at(event.position) == Gesture.NONE:
			_cancel_gesture()
			_open_exact_editor(event.position)
		else:
			_begin(event)
		accept_event()
	elif _gesture != Gesture.NONE:
		_finish()
		accept_event()


func _begin(event: InputEventMouseButton) -> void:
	# A press here takes the keyboard shortcuts back from an automation lane (spec 055 REQ-013).
	var active := midi_editor.get_active_note_editor()
	if active:
		active.grab_focus()
	_press_pos = event.position
	_moved = false
	_touched.clear()
	_originals.clear()
	_grabbed.clear()
	_last_audition_velocity = -1
	_fine.begin(event.position)
	_last_point = event.position
	_stems = midi_editor.value_stems()
	_clip_by_note.clear()
	for stem in _stems:
		_clip_by_note[stem["note_data"]] = stem["clip"]
	_before = ClipNotesStateCommand.capture_many(_unique_clips())
	var handle := Gesture.NONE if event.alt_pressed or event.ctrl_pressed else _handle_at(event.position)
	if handle != Gesture.NONE:
		_begin_handle(handle)
	elif event.alt_pressed:
		_gesture = Gesture.SCALE if event.ctrl_pressed else Gesture.OFFSET
		for nd in targets_at(event.position.x):
			_originals[nd] = descriptor.get_value(nd)
	elif event.ctrl_pressed:
		_gesture = Gesture.LINE
		_line_end = event.position
	else:
		_gesture = Gesture.PAINT
		_paint(event.position, event.position)
	_update_tooltip(event.position)
	_refresh()


## A handle press: the gesture acts on every selected note, keeping where each one sits.
func _begin_handle(handle: Gesture) -> void:
	_gesture = handle
	_handle_text = ""
	_note_x.clear()
	for stem in _stems:
		if stem["selected"] and not stem["ghost"]:
			_note_x[stem["note_data"]] = stem_x(stem)
			_originals[stem["note_data"]] = descriptor.get_value(stem["note_data"])


## Signed readout of a value delta in the display mode.
func _delta_text(delta: float) -> String:
	var span := descriptor.max_value - descriptor.min_value
	if NoteValueDescriptors.display_mode() == NoteValueDescriptor.DISPLAY_PERCENT:
		return "%+d%%" % roundi(delta / maxf(span, 0.0001) * 100.0)
	return "%+d" % roundi(delta * 127.0)


func _apply_tilt(dy: float, from_left: bool) -> void:
	var delta := -dy / maxf(size.y, 1.0) * (descriptor.max_value - descriptor.min_value)
	var res := ValueLaneEdits.tilt(_originals.values(), _note_x.values(), delta, from_left, descriptor)
	_write_all(res)
	_handle_text = _delta_text(delta)


func _apply_compress(dy: float) -> void:
	var factor := maxf(1.0 - dy / (maxf(size.y, 1.0) * 0.5), 0.0)
	_write_all(ValueLaneEdits.compress(_originals.values(), factor, descriptor))
	_handle_text = "%+d%%" % roundi((factor - 1.0) * 100.0)


func _write_all(values: Array) -> void:
	var i := 0
	for nd in _originals.keys():
		_write_value(nd, values[i])
		i += 1


func _on_motion(event: InputEventMouseMotion) -> void:
	if _gesture == Gesture.NONE:
		_update_hover(event.position)
		return
	var point := _fine.update(event.position, event.shift_pressed)
	if not _moved and event.position.distance_to(_press_pos) > LINE_THRESHOLD:
		_moved = true
	match _gesture:
		Gesture.PAINT:
			# x follows the real pointer (which stems it crosses), y is the fine-adjusted value.
			var p := Vector2(event.position.x, point.y)
			_paint(_last_point, p)
			_last_point = p
		Gesture.OFFSET:
			_apply_offset(point.y - _press_pos.y)
		Gesture.SCALE:
			_apply_scale(point.y - _press_pos.y)
		Gesture.LINE:
			_line_end = Vector2(event.position.x, point.y)
		Gesture.TILT_LEFT:
			_apply_tilt(point.y - _press_pos.y, true)
		Gesture.TILT_RIGHT:
			_apply_tilt(point.y - _press_pos.y, false)
		Gesture.COMPRESS:
			_apply_compress(point.y - _press_pos.y)
	_update_tooltip(event.position)
	_refresh()
	accept_event()


func _finish() -> void:
	var gesture := _gesture
	if gesture == Gesture.LINE:
		if _moved:
			_apply_line()
		else:
			for nd in targets_at(_press_pos.x):
				_write_value(nd, descriptor.default_value)
	_gesture = Gesture.NONE
	_tooltip.visible = false
	_stop_audition()
	_commit()
	_update_hover(get_local_mouse_position())


func _cancel_gesture() -> void:
	_gesture = Gesture.NONE
	_tooltip.visible = false


func _notification(what: int) -> void:
	if what == NOTIFICATION_THEME_CHANGED:
		_refresh_theme_colors()
	elif what == NOTIFICATION_MOUSE_EXIT and _gesture == Gesture.NONE and midi_editor != null:
		if _hover_handle != Gesture.NONE:
			_hover_handle = Gesture.NONE
			mouse_default_cursor_shape = Control.CURSOR_ARROW
			queue_redraw()
		if _hovered != null:
			_hovered = null
			midi_editor.set_hovered_note(null)


func _update_hover(pos: Vector2) -> void:
	var handle := _handle_at(pos)
	if handle != _hover_handle:
		_hover_handle = handle
		mouse_default_cursor_shape = Control.CURSOR_VSIZE if handle != Gesture.NONE else Control.CURSOR_ARROW
		queue_redraw()
	var nd := _note_near(pos) if handle == Gesture.NONE else null
	if nd != _hovered:
		_hovered = nd
		midi_editor.set_hovered_note(nd)


# ============================================================================
# GESTURE MATHS (applied to the data; the engine hears about it on release)
# ============================================================================

func _unique_clips() -> Array:
	var clips: Array = []
	for c in _clip_by_note.values():
		if c != null and c not in clips:
			clips.append(c)
	# Selected notes far off screen have no stem (value_stems skips them) but are edited too.
	for c in midi_editor.note_selection.clips():
		if c not in clips:
			clips.append(c)
	return clips


func _paint(from: Vector2, to: Vector2) -> void:
	# Every stem the pointer passed between the last and this position gets the value on the
	# line between the two points, so a fast drag doesn't skip stems.
	var p0 := Vector2(from.x, ValueLaneEdits.value_at_y(from.y, size.y, descriptor))
	var p1 := Vector2(to.x, ValueLaneEdits.value_at_y(to.y, size.y, descriptor))
	var lo := minf(from.x, to.x) - CHORD_TOLERANCE
	var hi := maxf(from.x, to.x) + CHORD_TOLERANCE
	var last_x := NAN
	for stem in _editable_stems():
		var x := stem_x(stem)
		if x >= lo and x <= hi:
			_write_value(stem["note_data"], ValueLaneEdits.line_value(p0, p1, x, descriptor))
			if is_nan(last_x) or absf(x - to.x) < absf(last_x - to.x):
				last_x = x
	# The stems crossed last (nearest the pointer) are held from now on, and the held ones
	# follow the pointer even once it has left them. A press that crossed nothing grabs the
	# closest stem, so a click or drag anywhere acts on one.
	if not is_nan(last_x):
		_grabbed = _chord_at(last_x, last_x)
	elif _grabbed.is_empty():
		var nearest := _nearest_stem_note(to.x)
		if nearest != null:
			_grabbed = [nearest]
	for nd in _grabbed:
		_write_value(nd, p1.y)
	midi_editor.set_hovered_note(_grabbed[0] if not _grabbed.is_empty() else null)


func _apply_offset(dy: float) -> void:
	var delta := -dy / maxf(size.y, 1.0) * (descriptor.max_value - descriptor.min_value)
	var res := ValueLaneEdits.offset(_originals.values(), delta, descriptor)
	var i := 0
	for nd in _originals.keys():
		_write_value(nd, res[i])
		i += 1


## Scale toward 0: dragging down shrinks, up grows.
func _apply_scale(dy: float) -> void:
	var factor := (size.y - dy) / maxf(size.y, 1.0)
	var res := ValueLaneEdits.scale(_originals.values(), factor, descriptor)
	var i := 0
	for nd in _originals.keys():
		_write_value(nd, res[i])
		i += 1


## Ctrl-drag release: every stem inside the dragged x span (the selection only, when there
## is one) gets the value on the line.
func _apply_line() -> void:
	var p0 := Vector2(_press_pos.x, ValueLaneEdits.value_at_y(_press_pos.y, size.y, descriptor))
	var p1 := Vector2(_line_end.x, ValueLaneEdits.value_at_y(_line_end.y, size.y, descriptor))
	var selected := midi_editor.selected_note_data()
	var lo := minf(p0.x, p1.x)
	var hi := maxf(p0.x, p1.x)
	for stem in _stems:
		var nd: MidiNoteData = stem["note_data"]
		if not selected.is_empty() and nd not in selected:
			continue
		var x := stem_x(stem)
		if x >= lo and x <= hi:
			_write_value(nd, ValueLaneEdits.line_value(p0, p1, x, descriptor))


## Write a value to a note and remember it for the refresh and the sync.
func _write_value(nd: MidiNoteData, v: float) -> void:
	if not _touched.has(nd):
		var owner_clip: Clip = _clip_by_note.get(nd)
		if owner_clip == null:
			var ref: NoteRef = midi_editor.note_selection.ref_of(nd)
			owner_clip = ref.clip if ref != null else null
		_touched[nd] = owner_clip
		if not _originals.has(nd):
			_originals[nd] = descriptor.get_value(nd)
	descriptor.set_value(nd, v)
	_audition(nd)


## Redraw the stems and the brightness of the notes' own visuals.
func _refresh() -> void:
	for editor in midi_editor.note_editors:
		for child in editor.get_children():
			if child is VisualNote and child.midi_note_data in _touched:
				child.bind_to_note(child.midi_note_data)
	queue_redraw()


## One undo step, one engine update per changed note.
func _commit() -> void:
	_refresh()
	var last: MidiNoteData = null
	for nd in _touched.keys():
		last = nd
		if is_equal_approx(descriptor.get_value(nd), _originals.get(nd, descriptor.get_value(nd))):
			continue
		var clip: Clip = _touched[nd]
		if clip != null:
			clip.update_midi_note(nd)
	ClipNotesStateCommand.commit_many(HISTORY_NAME % descriptor.display_name, _before)
	_before = {}
	_stems = []
	_grabbed.clear()
	_clip_by_note.clear()
	_touched.clear()
	_originals.clear()
	_note_x.clear()
	if last != null:
		note_touched.emit(last)


# ============================================================================
# AUDITION AND READOUT
# ============================================================================

## A single-note velocity drag plays the note again whenever its 7-bit velocity changes.
func _audition(nd: MidiNoteData) -> void:
	if descriptor.key != "vel" or not midi_editor.audition_enabled or _touched.size() != 1:
		return
	midi_editor.audition_throttled(_play_audition.bind(nd))


## Plays `nd` at its current velocity unless that 7-bit velocity already sounded.
func _play_audition(nd: MidiNoteData) -> void:
	var v7 := MidiNoteData.to_midi_velocity(nd.velocity)
	if _gesture == Gesture.NONE or v7 == _last_audition_velocity:
		return
	_last_audition_velocity = v7
	midi_editor._start_preview_note(nd.note, nd.velocity)


func _stop_audition() -> void:
	midi_editor._cancel_pending_audition()
	if _last_audition_velocity >= 0:
		midi_editor._stop_preview_note()
	_last_audition_velocity = -1


func _update_tooltip(pos: Vector2) -> void:
	var mode := NoteValueDescriptors.display_mode()
	var v: float
	if _gesture in [Gesture.TILT_LEFT, Gesture.TILT_RIGHT, Gesture.COMPRESS]:
		_tooltip.set_text(_handle_text if _handle_text != "" else "0")
		_tooltip.visible = true
		_tooltip.place_right_of(get_global_transform() * pos)
		return
	if _gesture == Gesture.LINE:
		v = ValueLaneEdits.value_at_y(_line_end.y, size.y, descriptor)
	elif not _touched.is_empty():
		v = descriptor.get_value(_touched.keys()[0])
	else:
		v = ValueLaneEdits.value_at_y(pos.y, size.y, descriptor)
	_tooltip.set_text(descriptor.format(v, mode))
	_tooltip.visible = true
	_tooltip.place_right_of(get_global_transform() * pos)


# ============================================================================
# EXACT VALUE (double click)
# ============================================================================

func _open_exact_editor(pos: Vector2) -> void:
	var targets := targets_at(pos.x)
	if targets.is_empty():
		return
	var box := Vector2(72, 24)
	var editor := FloatingValueEditor.new()
	add_child(editor)
	editor.committed.connect(_on_exact_committed.bind(targets))
	editor.open(descriptor.format(descriptor.get_value(targets[0]), NoteValueDescriptors.display_mode()),
		get_global_transform() * pos - Vector2(box.x * 0.5, box.y + 8.0), box)


func _on_exact_committed(text: String, targets: Array[MidiNoteData]) -> void:
	apply_exact_value(targets, descriptor.parse(text, NoteValueDescriptors.display_mode()))


## Set `targets` to `v` as one undo step. Does nothing for NAN (text that didn't parse).
func apply_exact_value(targets: Array[MidiNoteData], v: float) -> void:
	if is_nan(v):
		return
	apply_values(targets, NoteValueTransforms.set_all(targets, v, descriptor))


## Give each note in `notes` the matching value of `values` as one undo step and one engine
## update per changed note (the lane's transforms and the exact-value editor use this).
func apply_values(notes: Array[MidiNoteData], values: Array) -> void:
	_stems = midi_editor.value_stems()
	_clip_by_note.clear()
	for stem in _stems:
		_clip_by_note[stem["note_data"]] = stem["clip"]
	_before = ClipNotesStateCommand.capture_many(_unique_clips())
	_touched.clear()
	_originals.clear()
	for i in notes.size():
		_write_value(notes[i], values[i])
	_commit()
