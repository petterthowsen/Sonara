## Tells which track a note belongs to and switches to it, without a trip to the track list
## (track mode). Both show the same list of track-coloured entries beside the pointer:
## - Resting the pointer on a note of a track that can't be edited lists the tracks under it.
## - Shift+right-click switches to the note's track. When several are possible, the list stays
##   open and takes a click.
##
## MidiEditor feeds it the pointer; it finds the tracks through `tracks_at`.
class_name NoteTrackPicker extends Control

## The track to switch to, as if it had been clicked in the track list.
signal track_picked(track: Track)

const EntryScene := preload("res://clip_editor/note_editor/NoteTrackPickerEntry.tscn")
## Space between the pointer and the list.
const POINTER_GAP := 20.0

## func(global_pos: Vector2) -> Array[Track]: the shown tracks with a note there, the focus
## track first.
var tracks_at: Callable
## The track in the note editor, and the tracks whose notes can be edited.
var focus_track: Track = null
var editable_tracks: Array[Track] = []

var _hover_pos := Vector2.ZERO
var _listed: Array[Track] = []
## The list is open for a click, rather than just naming what is under the pointer.
var _picking := false

@onready var _rest_timer: Timer = %RestTimer
@onready var _list: PanelContainer = %List
@onready var _entries: VBoxContainer = %Entries


func _ready() -> void:
	_rest_timer.timeout.connect(_refresh_hover)


func is_list_visible() -> bool:
	return _list.visible


func is_picking() -> bool:
	return _picking


## Hide the list, whatever it was open for.
func close() -> void:
	_picking = false
	_rest_timer.stop()
	_list.visible = false


# ============================================================================
# HOVER
# ============================================================================

## The pointer moved to `global_pos` with no button held. The list appears once it rests, and
## follows it from then on.
func hover(global_pos: Vector2) -> void:
	if _picking:
		return
	_hover_pos = global_pos
	if is_list_visible():
		_refresh_hover()
	else:
		_rest_timer.start()


## The pointer left the notes. A list that waits for a click stays.
func clear_hover() -> void:
	if not _picking:
		close()


func _refresh_hover() -> void:
	var tracks := hover_tracks(tracks_at.call(_hover_pos), focus_track, editable_tracks)
	if tracks.is_empty():
		clear_hover()
	else:
		_show_list(tracks, _hover_pos, false)


## `tracks`, or none when each of them is the focus track or editable.
static func hover_tracks(tracks: Array[Track], focus: Track, editable: Array[Track]) -> Array[Track]:
	for t in tracks:
		if t != focus and not editable.has(t):
			return tracks
	return []


# ============================================================================
# PICKING
# ============================================================================

## Switch to the track of the note at `global_pos`; asks which one when there are several.
func pick_at(global_pos: Vector2) -> void:
	close()
	var tracks: Array[Track] = tracks_at.call(global_pos)
	var target := direct_target(tracks, focus_track)
	if target:
		track_picked.emit(target)
	elif not tracks.is_empty():
		_show_list(tracks, global_pos, true)


## The track a pick switches to without asking, or null when there is a choice. With one track
## besides the focus track that is the one, so where two overlap every pick flips to the other.
static func direct_target(tracks: Array[Track], focus: Track) -> Track:
	if tracks.size() == 1:
		return tracks[0]
	if tracks.size() == 2 and tracks.has(focus):
		return tracks[1] if tracks[0] == focus else tracks[0]
	return null


func _on_entry_pressed(track: Track) -> void:
	close()
	track_picked.emit(track)


## While the list waits for a click, a press anywhere else or Escape only closes it.
func _input(event: InputEvent) -> void:
	if not _picking or not is_visible_in_tree():
		return
	var outside: bool = event is InputEventMouseButton and event.pressed \
			and not _list.get_global_rect().has_point(event.global_position)
	var escape: bool = event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE
	if outside or escape:
		close()
		get_viewport().set_input_as_handled()


# ============================================================================
# LIST
# ============================================================================

func _show_list(tracks: Array[Track], global_pos: Vector2, picking: bool) -> void:
	_picking = picking
	if tracks != _listed or _entries.get_child_count() != tracks.size():
		_listed = tracks.duplicate()
		for entry in _entries.get_children():
			_entries.remove_child(entry)
			entry.queue_free()
		for t in tracks:
			var entry: NoteTrackPickerEntry = EntryScene.instantiate()
			_entries.add_child(entry)
			entry.pressed.connect(_on_entry_pressed.bind(t))
	for i in tracks.size():
		var entry: NoteTrackPickerEntry = _entries.get_child(i)
		entry.show_track(tracks[i], tracks[i] == focus_track)
		entry.mouse_filter = MOUSE_FILTER_STOP if picking else MOUSE_FILTER_IGNORE
	_list.mouse_filter = MOUSE_FILTER_STOP if picking else MOUSE_FILTER_IGNORE
	_list.visible = true
	_list.size = _list.get_combined_minimum_size()
	_list.global_position = list_position(_list.size, global_pos, get_viewport_rect().size)


## Right of the pointer, or left of it when there is no room; vertically centred on it, kept
## inside the view.
static func list_position(list_size: Vector2, pointer: Vector2, view_size: Vector2) -> Vector2:
	var pos := Vector2(pointer.x + POINTER_GAP, pointer.y - list_size.y * 0.5)
	if pos.x + list_size.x > view_size.x:
		pos.x = pointer.x - POINTER_GAP - list_size.x
	pos.x = clampf(pos.x, 0.0, maxf(view_size.x - list_size.x, 0.0))
	pos.y = clampf(pos.y, 0.0, maxf(view_size.y - list_size.y, 0.0))
	return pos.round()
