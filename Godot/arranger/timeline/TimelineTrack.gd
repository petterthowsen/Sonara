# TimelineTrack.gd
#
# One arranger lane: holds the clip nodes and handles empty-lane input. At runtime the Timeline
# draws the lane fill, grid and bottom border for every row in one pass (see Timeline._draw), so
# a scroll redraws one canvas item instead of every lane. This node draws the fill and border
# itself only as the Godot editor preview, where there is no Timeline.
@tool
class_name TimelineTrack extends Control

var logger : Log = Log.make("TimelineTrack")


## Lane fill fallback for a lane with no bound track; a bound lane uses its track's header color.
@export var bg_color: Color = "#555":
	set(value):
		bg_color = value
		_request_redraw()

@export_group("Border")
## Horizontal line along the bottom edge that separates this lane from the next.
@export var border_color: Color = Color(0.15, 0.15, 0.15, 0.3):
	set(value):
		border_color = value
		_request_redraw()

@export var border_thickness: float = 1.0:
	set(value):
		border_thickness = value
		_request_redraw()

# Data binding
var track: Track = null
var track_index: int = -1

# Timeline reference for grid drawing (also provides shared grid_helper)
var timeline: Timeline = null

# Clip UI instances
const TimelineClipScene = preload("res://arranger/timeline/clip/TimelineClip.tscn")
var clip_instances: Array[TimelineClip] = []  # Array of TimelineClip instances

# ============================================================================
# SIGNALS
# ============================================================================
signal empty_area_clicked(ticks: int, pixels: float)


## Set up hit-testing and fill width.
func _ready():
	mouse_filter = Control.MOUSE_FILTER_PASS
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_SHRINK_BEGIN


## Redraw the editor preview when its size changes; Control `_draw` does not do this on its own.
## At runtime the Timeline redraws after every layout pass instead.
func _notification(what: int) -> void:
	if what == NOTIFICATION_RESIZED and timeline == null:
		queue_redraw()


func _gui_input(event: InputEvent) -> void:
	"""Handle input events on the timeline track."""
	# Middle mouse button events will naturally bubble up to Arranger for panning
	
	if event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
			if not _is_position_on_clip(event.position):
				var additive = event.ctrl_pressed or event.meta_pressed or Input.is_action_pressed("ui_select")
				# Ctrl/Cmd empty-click is a time-range gesture on Timeline; don't also move the playhead.
				if timeline and not additive:
					var click_ticks = timeline.pixels_to_ticks(event.position.x)
					if timeline.grid_helper:
						click_ticks = timeline.grid_helper.snap_ticks(click_ticks)
					empty_area_clicked.emit(click_ticks, event.position.x)

				if event.double_click:
					_on_double_click(event.position)
		elif event.button_index == MOUSE_BUTTON_RIGHT and event.pressed:
			if not _is_position_on_clip(event.position) and timeline and timeline.clip_selection_manager:
				timeline.clip_selection_manager.clear_selection()
				accept_event()


# ============================================================================
# BINDING
# ============================================================================
func bind_to_track(t: Track, idx: int) -> void:
	"""Bind this timeline track to a Track data object and listen for changes."""
	# Disconnect from old track if any
	if track:
		if track.height_changed.is_connected(_on_track_height_changed):
			track.height_changed.disconnect(_on_track_height_changed)
		if track.clip_instance_added.is_connected(_on_clip_instance_added):
			track.clip_instance_added.disconnect(_on_clip_instance_added)
		if track.clip_instance_removed.is_connected(_on_clip_instance_removed):
			track.clip_instance_removed.disconnect(_on_clip_instance_removed)
		if track.color_changed.is_connected(_on_track_color_changed):
			track.color_changed.disconnect(_on_track_color_changed)

	track = t
	track_index = idx

	# Connect to track signals
	if track:
		track.height_changed.connect(_on_track_height_changed)
		track.clip_instance_added.connect(_on_clip_instance_added)
		track.clip_instance_removed.connect(_on_clip_instance_removed)
		track.color_changed.connect(_on_track_color_changed)

	# Update UI from track data
	_update_from_track()


func _update_from_track() -> void:
	"""Update all UI elements from track data."""
	if track == null:
		return

	# Set minimum height to match track height
	custom_minimum_size.y = track.height

	# Create clip instances for all clips in track
	_update_clips()
	_request_redraw()


func _on_track_height_changed(new_height: int) -> void:
	"""React to track height changes."""
	custom_minimum_size.y = new_height
	_update_clip_sizes(new_height)  # Resize clips to match new track height


func _on_track_color_changed(_new_color: Color) -> void:
	"""Apply the new track color to the lane background and clip UIs immediately."""
	_request_redraw()
	_update_clip_track_colors()


func _update_clips() -> void:
	"""Create/update TimelineClip UI instances for all clip instances in the track."""
	if track == null or timeline == null:
		return

	# Clear existing UI clip instances
	for clip_ui in clip_instances:
		if clip_ui:
			if timeline:
				timeline.unregister_clip_ui(clip_ui)
			clip_ui.queue_free()
	clip_instances.clear()

	# Create new UI instances for each ClipInstance in the track
	for clip_inst in track.clip_instances:
		var clip_ui : TimelineClip = TimelineClipScene.instantiate()
		clip_ui.track_color = track.color

		# Bind first so children that depend on clip_instance are safe in _ready
		clip_ui.bind_to_clip_instance(clip_inst, timeline, track.color)
		add_child(clip_ui)
		clip_ui._update_from_clip_instance()

		# Connect signals
		if timeline:
			timeline.register_clip_ui(clip_ui)

		clip_instances.append(clip_ui)

	# Update clip sizes and positions after they're added to the tree
	await get_tree().process_frame
	_update_clip_sizes()
	_update_clip_positions()


func _update_clip_sizes(height: int = -1) -> void:
	"""Update the size of all clip instances to match track height."""
	# Use provided height, or fall back to current size.y
	var clip_height = height if height > 0 else int(size.y)
	for clip_instance in clip_instances:
		if clip_instance:
			clip_instance.custom_minimum_size.y = clip_height
			clip_instance.size.y = clip_height


func _update_clip_positions() -> void:
	PerfRecorder.begin(&"TimelineTrack._update_clip_positions")
	_update_clip_positions_body()
	PerfRecorder.end(&"TimelineTrack._update_clip_positions")


func _update_clip_positions_body() -> void:
	"""Update positions and widths of all clips based on current zoom."""
	for clip_ui in clip_instances:
		if clip_ui and clip_ui.clip_instance and timeline:
			var inst = clip_ui.clip_instance
			var start_x = timeline.ticks_to_pixels(inst.start_ticks)
			var width = timeline.ticks_to_pixels(inst.duration_ticks)

			clip_ui.position.x = start_x
			clip_ui.custom_minimum_size.x = width
			clip_ui.size.x = width



# ============================================================================
# DRAWING
# ============================================================================
## The lane fill: the track's resting header color, so a lane always matches its TrackHeader.
## `bg_color` is only the fallback for a lane with no bound track (editor preview).
func get_lane_color() -> Color:
	if track == null or Settings.get_value(TimelineClip.SETTING_COLOR_BY_TRACK):
		return bg_color
	return Utils.header_color(
		track.color, Utils.HEADER_RESTING_BRIGHTNESS, Utils.HEADER_RESTING_SATURATION)


## Lane look changed: the Timeline draws it at runtime, this node only in the editor preview.
func _request_redraw() -> void:
	if timeline:
		timeline.queue_redraw()
	else:
		queue_redraw()


func _update_clip_track_colors() -> void:
	"""Keep clip note colors in sync with the bound track."""
	if track == null:
		return
	for clip_ui in clip_instances:
		if clip_ui:
			clip_ui.track_color = track.color


## Editor preview only; at runtime Timeline._draw draws the fill, grid and border of every row.
func _draw():
	if timeline:
		return
	draw_rect(Rect2(Vector2.ZERO, size), get_lane_color(), true, -1.0, false)
	if border_thickness > 0:
		draw_rect(Rect2(0, size.y - border_thickness, size.x, border_thickness), border_color, true)


# ============================================================================
# INPUT HANDLING
# ============================================================================
## True when `local_pos` hits a clip UI on this lane.
func _is_position_on_clip(local_pos: Vector2) -> bool:
	for clip_ui in clip_instances:
		if clip_ui and clip_ui.get_rect().has_point(local_pos):
			return true
	return false


func _on_double_click(pos: Vector2) -> void:
	"""Handle double-click to create a clip instance."""
	if not timeline or not Sonara or not Sonara.editor or not Sonara.editor.project:
		return

	if track_index < 0 or track == null:
		return
	if not track.has_clips():
		return

	var project = Sonara.editor.project

	# Convert click position to ticks
	var click_ticks = timeline.pixels_to_ticks(pos.x)

	# Snap to grid using shared GridHelper
	var snapped_ticks = click_ticks
	if timeline and timeline.grid_helper:
		snapped_ticks = timeline.grid_helper.snap_ticks(click_ticks)

	# Create a 4-beat clip in the pool plus its instance (undoable)
	var clip_type = track.default_clip_type()
	# One bar at the signature in effect at the insertion point, shortened when a following
	# clip leaves less room.
	var bar_ticks: int = project.ppq * 4
	if timeline and timeline.grid_helper:
		bar_ticks = timeline.grid_helper.get_ticks_per_bar_at(snapped_ticks)
	var length_ticks: int = bar_ticks
	for inst in track.clip_instances:
		if inst == null or inst.start_ticks <= snapped_ticks:
			continue
		var space: int = inst.start_ticks - snapped_ticks
		if space < length_ticks:
			length_ticks = space
	var instance := ClipActions.create_clip(project, track, snapped_ticks, length_ticks, "", clip_type)
	# The button is still down from the double-click: keep holding to drag the new clip into place.
	if instance and Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT):
		timeline.begin_placement_drag(instance)



# ============================================================================
# DROP SUPPORT (Asset drops from Browser)
# ============================================================================
func _can_drop_data(at_position: Vector2, data: Variant) -> bool:
	"""Accept Asset drops (one asset or the Browser's multi-select array) on tracks that hold clips.
	A group of assets needs room for all of them back to back (see AssetClipDrop)."""
	var assets := AssetClipDrop.assets_of(data)
	# A group plays MIDI into its own chain; audio files are refused there (spec 049).
	if not AssetClipDrop.accepts(track, assets):
		return false
	if assets.size() == 1:
		return true
	var project: Project = Sonara.editor.project if Sonara and Sonara.editor else null
	return timeline != null and AssetClipDrop.can_drop(project, track, assets, _drop_tick_at(at_position))


func _drop_data(at_position: Vector2, data: Variant) -> void:
	"""Create clips from the dropped Asset(s), back to back from the drop point."""
	var assets := AssetClipDrop.assets_of(data)
	if assets.is_empty():
		return

	if not track or not Sonara or not Sonara.editor or not Sonara.editor.project:
		logger.error("Drop failed: missing dependencies")
		return
	if not timeline:
		logger.error("Drop failed: no timeline reference")
		return

	var created := AssetClipDrop.commit(Sonara.editor.project, track, assets, _drop_tick_at(at_position))
	if created.is_empty():
		logger.warn("Drop skipped - no adequate space for %d clips" % assets.size())
		return
	logger.info("Created %d clip(s) from: %s" % [created.size(), ", ".join(assets.map(func(a: Asset) -> String: return a.get_display_name()))])


## Timeline tick of a drop at local `at_position`, snapped to the grid.
func _drop_tick_at(at_position: Vector2) -> int:
	var drop_ticks := int(timeline.pixels_to_ticks(at_position.x))
	if timeline.grid_helper:
		drop_ticks = timeline.grid_helper.snap_ticks(drop_ticks)
	return drop_ticks


# ============================================================================
# SIGNAL HANDLERS
# ============================================================================

func _on_clip_instance_added(instance: ClipInstance) -> void:
	"""Handle when a clip instance is added to the track (via data layer)."""
	# Create UI for this specific clip instance
	var clip_ui = TimelineClipScene.instantiate()
	clip_ui.bind_to_clip_instance(instance, timeline, track.color)
	add_child(clip_ui)
	clip_ui._update_from_clip_instance()

	# Connect signals
	if timeline:
		timeline.register_clip_ui(clip_ui)

	clip_instances.append(clip_ui)

	# Set size to match track height
	var clip_height = int(size.y) if size.y > 0 else 60
	clip_ui.custom_minimum_size.y = clip_height
	clip_ui.size.y = clip_height


func _on_clip_instance_removed(instance: ClipInstance) -> void:
	"""Handle when a clip instance is removed from the track (via data layer)."""
	# Find and remove the UI for this specific clip instance
	for i in range(clip_instances.size() - 1, -1, -1):
		var clip_ui = clip_instances[i]
		if clip_ui and clip_ui.clip_instance == instance:
			# Deselect if it was selected
			if timeline:
				timeline.unregister_clip_ui(clip_ui)
				timeline.notify_clip_instance_removed(instance)
			clip_ui.queue_free()
			clip_instances.remove_at(i)
			break
