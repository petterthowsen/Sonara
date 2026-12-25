# Arranger.gd
# 
# Arranger is a vbox, containing:
# - ArrangeTop header containing the header panel of both tracks and the timeline
#   - TracklistHeader contains tools/buttons for track and/or timeline functions
#   - TimelineHeader contains musical ruler, time ruler, loop region, playback start position (arrow icon), marker and tempo lanes etc.
# - ArrangeBody
#   - VScroll: ScrollContainer with a HSplit (tracks on the left, timeline on the right)
#   - ArrangeBottom: TracksPanelFooter + TimelineScrollBar, pinned below VScroll so they never scroll away
# - ArrangerFooter with auxiliary tools/buttons/status
# 
# Notes:
# TracksPanel width
#   The width of the TracksPanel is customizable (via HSplit)
#   Width of TracksPanel is synced to the TracklistHeader and the TracksPanelFooter
#
# Track Height
#  Tracks can have independently varying heights, these must be synced to the height of visual track grid in the timeline (and midi/audio clips)
class_name Arranger extends VBoxContainer

const SelectionBoundsOverlayScript := preload("res://arranger/timeline/SelectionBoundsOverlay.gd")

var logger : Log = Log.make("Arranger")

# ArrangerTop
@onready var arrange_top: PanelContainer = $VSplitContainer/ArrangeTop
@onready var tracklist_header: PanelContainer = $VSplitContainer/ArrangeTop/HBox/TracklistHeader
@onready var timeline_header: PanelContainer = $VSplitContainer/ArrangeTop/HBox/TimelineHeader

# ArrangeBottom: pinned below the vertical scroll, columns aligned to the panels above
@onready var tracks_panel_footer: PanelContainer = $VSplitContainer/ArrangeBody/ArrangeBottom/TracksPanelFooter
## The + button's menu: one entry per `TrackCreateMenu.Item`.
var add_track_menu: PopupMenu

## Asks how to lay out several files dropped from the file manager.
@onready var file_drop_menu: PopupMenu = %FileDropMenu
## Ids of the menu's items.
enum FileDropChoice { TRACK_EACH, ONE_TRACK }
## How long to wait for the window manager to focus the window before asking anyway.
const FOCUS_WAIT_MSEC := 500
var _dropped_files: Array[Asset] = []
var _dropped_at := Vector2.ZERO

@onready var add_track_button: Button = $VSplitContainer/ArrangeBody/ArrangeBottom/TracksPanelFooter/Buttons/AddTrackButton
@onready var automation_view_toggle: Button = $VSplitContainer/ArrangeBody/ArrangeBottom/TracksPanelFooter/Buttons/AutomationViewToggle
@onready var routing_view_toggle: Button = $VSplitContainer/ArrangeBody/ArrangeBottom/TracksPanelFooter/Buttons/RoutingViewToggle
@onready var automation_follows_clips_toggle: Button = $VSplitContainer/ArrangeBody/ArrangeBottom/TracksPanelFooter/Buttons/AutomationFollowsClipsToggle
var show_hidden_toggle: Button
var show_disabled_toggle: Button
@onready var timeline_scroll_bar_margin: MarginContainer = $VSplitContainer/ArrangeBody/ArrangeBottom/TimelineScrollBarMargin
@onready var timeline_scroll_bar: TimelineScrollBar = $VSplitContainer/ArrangeBody/ArrangeBottom/TimelineScrollBarMargin/TimelineScrollBar

@onready var v_split : VSplitContainer = $VSplitContainer
var _header_split_offset: int = 60

# Vertical scrolling container
@onready var v_scroll: ScrollContainer = $VSplitContainer/ArrangeBody/VScroll
@onready var h_split: HSplitContainer = $VSplitContainer/ArrangeBody/VScroll/HSplit
@onready var tracks_panel: PanelContainer = $VSplitContainer/ArrangeBody/VScroll/HSplit/TracksPanel
@onready var track_list: VBoxContainer = $VSplitContainer/ArrangeBody/VScroll/HSplit/TracksPanel/VBox/TrackList

# Syncing flag to prevent feedback loops
var _syncing_split: bool = false

@onready var timeline_panel: PanelContainer = $VSplitContainer/ArrangeBody/VScroll/HSplit/TimelinePanel
@onready var h_scroll: ScrollContainer = $VSplitContainer/ArrangeBody/VScroll/HSplit/TimelinePanel/HScroll
@onready var timeline: Timeline = $VSplitContainer/ArrangeBody/VScroll/HSplit/TimelinePanel/HScroll/Timeline

@onready var real_ruler: RealTimeRuler = $VSplitContainer/ArrangeTop/HBox/TimelineHeader/VBox/RealTimeRuler
@onready var ruler: Ruler = $VSplitContainer/ArrangeTop/HBox/TimelineHeader/VBox/Ruler

@onready var beats_ruler_toggle: Button = $VSplitContainer/ArrangeTop/HBox/TracklistHeader/VBox/RulerButtons/BeatsToggle
@onready var time_ruler_toggle: Button = $VSplitContainer/ArrangeTop/HBox/TracklistHeader/VBox/RulerButtons/TimeToggle
@onready var markers_toggle: Button = $VSplitContainer/ArrangeTop/HBox/TracklistHeader/VBox/RulerButtons/MarkersToggle

@onready var tempo_toggle: Button = $VSplitContainer/ArrangeTop/HBox/TracklistHeader/VBox/RulerButtons/TempoToggle
@onready var time_signature_toggle: Button = $VSplitContainer/ArrangeTop/HBox/TracklistHeader/VBox/RulerButtons/TimeSignatureToggle
@onready var time_signature_track: TimeSignatureTrack = $VSplitContainer/ArrangeTop/HBox/TimelineHeader/VBox/TimeSignatureTrack
@onready var key_toggle: Button = $VSplitContainer/ArrangeTop/HBox/TracklistHeader/VBox/RulerButtons/KeyToggle
@onready var key_change_track: KeyChangeTrack = $VSplitContainer/ArrangeTop/HBox/TimelineHeader/VBox/KeyChangeTrack
@onready var tempo_track: TempoTrack = $VSplitContainer/ArrangeTop/HBox/TimelineHeader/VBox/TempoTrack
@onready var marker_track: MarkerTrack = $VSplitContainer/ArrangeTop/HBox/TimelineHeader/VBox/MarkerTrack

@onready var overlay: Control = $VSplitContainer/ArrangeBody/VScroll/HSplit/TimelinePanel/Overlay
@onready var playhead: PlayheadLine = $VSplitContainer/ArrangeBody/VScroll/HSplit/TimelinePanel/Overlay/Playhead

# ArrangerFooter
@onready var arranger_footer: PanelContainer = $ArrangerFooter

# Panning state
var is_panning: bool = false
var pan_start_pos: Vector2 = Vector2.ZERO
var pan_start_h_scroll: float = 0.0
var pan_start_v_scroll: float = 0.0

# Smooth scrolling: 0 = instant, higher = smoother
@export var scroll_smoothing: float = 0.5

# Scroll speeds
@export var scroll_speed_h: int = 100  # Horizontal scroll speed per wheel tick
@export var scroll_speed_v: int = 90   # Vertical scroll speed per wheel tick

# Zoom sensitivity: derived live from the shared scroll-zoom sensitivity setting
# (Settings › Behavior › Zoom). Vertical keeps its own base; the setting scales it.
var zoom_sensitivity_h: float = 1.6  # Horizontal zoom multiplier per scroll tick
var zoom_sensitivity_v: float = 1.4  # Vertical zoom multiplier per scroll tick (for track heights)

# Horizontal zoom limits (pixels per beat)
@export var zoom_min_pixels_per_beat: float = 2.0
@export var zoom_max_pixels_per_beat: float = 512.0

# Target scroll positions for smooth scrolling
var target_scroll_vertical: float = 0.0
var _last_applied_v_scroll: int = 0  # value we last wrote; a different current value means the scrollbar was dragged
var target_scroll_horizontal: float = 0.0

# Target zoom values for smooth zooming
var target_pixels_per_beat: float = 0.0  # Horizontal zoom target
var target_track_height: float = 0.0     # Vertical zoom target (average height)

# Horizontal zoom anchor: the (fractional) beat under the cursor stays at _zoom_anchor_x while
# zooming. The scroll is derived from the current zoom every frame instead of being lerped
# separately, otherwise scroll and zoom disagree mid-animation and the view jitters.
var _zoom_anchor_active: bool = false
var _zoom_anchor_beat: float = 0.0
var _zoom_anchor_x: float = 0.0

# Active zoom flags (to prevent interference with manual resizing)
var _is_zooming_vertically: bool = false
var _vzoom_anchor_units: float = 0.0   # content y under the cursor, in average-track-heights
var _last_vzoom_target: float = -1.0
var _vzoom_anchor_vy: float = 0.0      # that point's y inside the viewport

## Ctrl+A twice within this window promotes the selection from the active track to all tracks.

# Current project reference
var current_project: Project = null

# Shared grid helper for timeline and ruler
var grid_helper: GridHelper = GridHelper.new()  # Default grid helper instance

# Signal for multi-track selection changes
signal clips_selected(clips: Array[ClipInstance], multi_track: bool)

func _ready():
	Hotkeys.set_context(self, "arranger")
	timeline.clip_selection_manager.selection_changed.connect(
			func(_i): Hotkeys.set_condition("clip_selection", timeline.clip_selection_manager.has_selection()))
	timeline.clip_selection_manager.range_changed.connect(
			func(): Hotkeys.set_condition("arranger_range", timeline.clip_selection_manager.get_full_range() != Vector2i.ZERO))
	# Initialize target scroll positions to current values
	target_scroll_vertical = v_scroll.scroll_vertical
	target_scroll_horizontal = h_scroll.scroll_horizontal
	
	# Initialize target zoom values
	target_pixels_per_beat = grid_helper.pixels_per_beat
	target_track_height = 80.0  # Default, will be updated when project loads

	# Zoom sensitivity follows the shared setting (arranger + MIDI editor)
	_update_zoom_sensitivity()
	Settings.setting_changed.connect(_on_setting_changed)

	# Connect add track button
	add_track_menu = PopupMenu.new()
	add_track_menu.name = "AddTrackMenu"
	add_track_menu.theme_type_variation = &"ContextMenuList"
	TrackCreateMenu.populate(add_track_menu)
	add_track_menu.id_pressed.connect(_on_add_track_menu_id_pressed)
	add_child(add_track_menu)
	add_track_button.pressed.connect(_on_add_track_button_pressed)
	automation_view_toggle.toggled.connect(_on_arranger_view_toggled.bind("automation"))
	routing_view_toggle.toggled.connect(_on_arranger_view_toggled.bind("routing"))
	automation_follows_clips_toggle.toggled.connect(_on_arranger_view_toggled.bind("automation_follows_clips"))
	# Issue 70: bring back hidden and disabled tracks.
	show_hidden_toggle = _make_view_toggle(
		"Show Hidden Tracks", preload("res://assets/icons/eye.svg"), "show_hidden")
	show_disabled_toggle = _make_view_toggle(
		"Show Disabled Tracks", preload("res://assets/icons/power.svg"), "show_disabled")

	beats_ruler_toggle.toggled.connect(_on_beats_ruler_toggled)
	time_ruler_toggle.toggled.connect(_on_time_ruler_toggled)
	markers_toggle.toggled.connect(_on_markers_track_toggled)
	tempo_toggle.toggled.connect(func(_pressed: bool): _apply_ruler_row_visibility())
	time_signature_toggle.toggled.connect(func(_pressed: bool): _apply_ruler_row_visibility())
	key_toggle.toggled.connect(func(_pressed: bool): _apply_ruler_row_visibility())
	_apply_ruler_row_visibility()


	# Set up custom scroll handling by intercepting gui_input on scroll containers
	v_scroll.gui_input.connect(_on_scroll_container_input.bind(v_scroll))
	h_scroll.gui_input.connect(_on_scroll_container_input.bind(h_scroll))

	# Connect horizontal scroll to update ruler and playhead
	h_scroll.get_h_scroll_bar().value_changed.connect(_on_h_scroll_changed)

	# Connect custom TimelineScrollBar
	logger.info("timeline_scroll_bar: ", timeline_scroll_bar)
	if timeline_scroll_bar:
		timeline_scroll_bar.step = 1.0
		timeline_scroll_bar.allow_greater = true
		timeline_scroll_bar.allow_lesser = false
		timeline_scroll_bar.grid_helper = grid_helper
		timeline_scroll_bar.scroll_changed.connect(_on_timeline_scroll_bar_changed)
		logger.info("TimelineScrollBar configured and connected")
	else:
		logger.error("ERROR: timeline_scroll_bar is null!")

	# Connect HSplit dragging to sync with TracklistHeader width
	h_split.dragged.connect(_on_h_split_dragged)
	_on_h_split_dragged(h_split.split_offset)

	# Keep the pinned bottom row's columns aligned with the scrolling panels above it
	tracks_panel.resized.connect(_sync_arrange_bottom_columns)
	v_scroll.get_v_scroll_bar().visibility_changed.connect(_sync_arrange_bottom_columns)
	v_scroll.get_v_scroll_bar().resized.connect(_sync_arrange_bottom_columns)
	_sync_arrange_bottom_columns()

	# Connect to Timeline signals
	timeline.clips_selected.connect(_on_timeline_clips_selected)
	track_list.connect("selection_changed", _on_track_list_selection_changed)
	if timeline_panel:
		timeline_panel.gui_input.connect(_on_timeline_panel_gui_input)

	# Both ruler rows share BaseRuler's gestures: click-drag scrubs, Ctrl/Cmd sets a range.
	for r: BaseRuler in [ruler, real_ruler]:
		if r:
			r.enable_time_range_gestures = true
			r.selection_start_requested.connect(_on_ruler_selection_start_requested)
			r.box_select_started.connect(_on_ruler_box_select_started)

	if marker_track:
		marker_track.selection_start_requested.connect(_on_ruler_selection_start_requested)
		marker_track.box_select_started.connect(_on_ruler_box_select_started)
		marker_track.selection_manager = timeline.clip_selection_manager

	timeline.header_column = tracks_panel
	get_window().files_dropped.connect(_on_files_dropped)
	file_drop_menu.id_pressed.connect(_on_file_drop_menu_id_pressed)

	_ensure_selection_bounds_overlay()
	if timeline and timeline.clip_selection_manager:
		timeline.clip_selection_manager.range_changed.connect(_sync_ruler_selection)
		timeline.clip_selection_manager.range_changed.connect(_on_selection_range_changed)

	# Connect to Editor signals for project lifecycle, playhead, and musical properties
	Sonara.editor.project_activated.connect(_on_project_activated)
	Sonara.editor.project_closed.connect(_on_project_closed)
	Sonara.editor.playhead_moved.connect(_on_playhead_moved)
	Sonara.editor.time_signature_changed.connect(_on_time_signature_changed)
	Sonara.editor.tempo_changed.connect(_on_tempo_changed)
	Sonara.editor.playback_started.connect(_on_editor_playback_started)
	Sonara.editor.playback_stopped.connect(_on_editor_playback_stopped)
	
	mouse_entered.connect(_on_mouse_entered)
	mouse_exited.connect(_on_mouse_exited)
	visibility_changed.connect(_on_visibility_changed)
	v_scroll.resized.connect(_sync_arranger_content_height)
	track_list.connect("visual_order_updated", _sync_arranger_content_height)

	# Initial ruler and playhead update
	_update_ruler()
	_update_playhead_position()

func _update_zoom_sensitivity() -> void:
	var choice := str(Settings.get_value(Utils.SCROLL_ZOOM_SENSITIVITY_SETTING))
	var multiplier := Utils.scroll_zoom_multiplier(choice)
	zoom_sensitivity_h = multiplier
	zoom_sensitivity_v = 1.4 * (multiplier / Utils.SCROLL_ZOOM_NORMAL)


func _on_setting_changed(key: String, _value) -> void:
	if key == Utils.SCROLL_ZOOM_SENSITIVITY_SETTING:
		_update_zoom_sensitivity()

func _on_mouse_entered() -> void:
	if Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT):
		return
	
	logger.info("mouse entered")
	grab_click_focus()
	

func _on_mouse_exited() -> void:
	release_focus()


func _on_visibility_changed() -> void:
	logger.info("visibility changed")
	if is_visible_in_tree():
		grab_click_focus()
		# When becoming visible after being hidden (e.g., mixer view active during project load),
		# force a refresh to recompute timeline width, clip positions and redraw everything.
		_call_visible_refresh()
	else:
		release_focus()


func _call_visible_refresh() -> void:
	"""Defer a full visual refresh to the next frame to ensure layout sizes are valid."""
	call_deferred("_refresh_after_visible")


func _refresh_after_visible() -> void:
	"""Recompute timeline width, update clip positions and redraw after Arranger becomes visible."""
	# Ensure scroll/zoom propagated and trigger timeline updates
	timeline.set_scroll_offset(h_scroll.scroll_horizontal)
	timeline.set_zoom(grid_helper.pixels_per_beat)
	
	# Force full layout refresh on the timeline to fix zero-height clips after being hidden
	if timeline:
		timeline.refresh_layout()
	
	# Update overlays
	_update_ruler()
	_update_playhead_position()


func _process(delta: float) -> void:
	PerfRecorder.begin(&"Arranger._process")
	_process_body(delta)
	PerfRecorder.end(&"Arranger._process")


func _process_body(delta: float) -> void:
	"""Update ruler, playhead, smooth scrolling, and smooth zooming every frame."""
	# The vertical scrollbar (drag/click) changes scroll_vertical behind our back; adopt it as the
	# target, otherwise the lerp below drags the view back toward the stale target.
	if v_scroll.scroll_vertical != _last_applied_v_scroll:
		target_scroll_vertical = v_scroll.scroll_vertical
		_last_applied_v_scroll = v_scroll.scroll_vertical

	# Smooth scroll and zoom interpolation
	if scroll_smoothing > 0:
		var lerp_factor = 1.0 - pow(scroll_smoothing, delta * 60.0)

		# Lerp vertical scroll
		var vbar := v_scroll.get_v_scroll_bar()
		var max_v_scroll := maxf(0.0, vbar.max_value - vbar.page)
		if target_scroll_vertical > max_v_scroll:
			target_scroll_vertical = max_v_scroll
		# During a height zoom the scroll is set in lockstep with the heights below; lerping it
		# separately lags behind the content and jitters.
		if not _is_zooming_vertically:
			v_scroll.scroll_vertical = int(lerp(float(v_scroll.scroll_vertical), target_scroll_vertical, lerp_factor))
		_last_applied_v_scroll = v_scroll.scroll_vertical

		# Lerp horizontal zoom (pixels per beat). While a zoom is running the scroll follows
		# the anchor; otherwise it lerps toward its target.
		var current_ppb = grid_helper.pixels_per_beat
		if _zoom_anchor_active:
			var new_ppb = lerp(current_ppb, target_pixels_per_beat, lerp_factor)
			if abs(new_ppb - target_pixels_per_beat) <= 0.01:
				new_ppb = target_pixels_per_beat
				_zoom_anchor_active = false
			var anchored_scroll := roundi(maxf(0.0, _zoom_anchor_beat * new_ppb - _zoom_anchor_x))
			_apply_zoom_and_scroll(new_ppb, anchored_scroll)
			target_scroll_horizontal = anchored_scroll
		else:
			if abs(current_ppb - target_pixels_per_beat) > 0.01:
				var new_ppb = lerp(current_ppb, target_pixels_per_beat, lerp_factor)
				if abs(new_ppb - target_pixels_per_beat) <= 0.01:
					new_ppb = target_pixels_per_beat
				timeline.set_zoom(new_ppb)
			var new_h_scroll = lerp(float(h_scroll.scroll_horizontal), target_scroll_horizontal, lerp_factor)
			if abs(new_h_scroll - target_scroll_horizontal) < 0.5:
				new_h_scroll = target_scroll_horizontal
			var rounded_h_scroll = roundi(new_h_scroll)
			h_scroll.scroll_horizontal = rounded_h_scroll
			grid_helper.scroll_position = rounded_h_scroll

		# Lerp vertical zoom (track heights) - only if actively zooming
		if _is_zooming_vertically and current_project and current_project.tracks.size() > 0:
			# Calculate current average height
			var total_height = 0.0
			for track in current_project.tracks:
				total_height += track.height
			var current_avg_height = total_height / current_project.tracks.size()

			# Lerp to target. Heights are integers, so round the step away from the current
			# average: truncation would stall short of the target and leave the zoom running
			# forever, re-applying heights every frame and fighting manual resizes.
			var new_avg_height: float = lerp(current_avg_height, target_track_height, lerp_factor)
			if abs(new_avg_height - target_track_height) < 1.0:
				_apply_track_heights(int(target_track_height))
				_is_zooming_vertically = false
				_apply_vzoom_scroll(target_track_height)
			else:
				var step: int = ceili(new_avg_height) if target_track_height > current_avg_height else floori(new_avg_height)
				_apply_track_heights(step)
				_apply_vzoom_scroll(float(step))
				# Stop if layout floors (TrackItem content minimums) kept heights from moving.
				if absf(_average_track_height() - current_avg_height) < 0.01:
					_is_zooming_vertically = false
	else:
		# Instant scrolling/zooming when smoothing is disabled
		v_scroll.scroll_vertical = int(target_scroll_vertical)
		_last_applied_v_scroll = v_scroll.scroll_vertical
		# Instant zoom
		if _zoom_anchor_active:
			target_scroll_horizontal = maxf(0.0, _zoom_anchor_beat * target_pixels_per_beat - _zoom_anchor_x)
			_zoom_anchor_active = false
		if abs(grid_helper.pixels_per_beat - target_pixels_per_beat) > 0.01:
			_apply_zoom_and_scroll(target_pixels_per_beat, roundi(target_scroll_horizontal))
		h_scroll.scroll_horizontal = int(target_scroll_horizontal)
		grid_helper.scroll_position = roundi(target_scroll_horizontal)

		# Instant vertical zoom - only if actively zooming
		if _is_zooming_vertically and current_project and current_project.tracks.size() > 0:
			var total_height = 0.0
			for track in current_project.tracks:
				total_height += track.height
			var current_avg_height = total_height / current_project.tracks.size()
			if abs(current_avg_height - target_track_height) > 0.5:
				_apply_track_heights(int(target_track_height))
			_is_zooming_vertically = false

	_update_ruler()
	_update_playhead_position()
	_update_scrollbar()

## Apply a zoom level and the horizontal scroll that goes with it in the same frame.
## The ScrollContainer clamps scroll_horizontal to its scrollbar range, and its deferred
## layout pass sizes that range from a content size it caches in _get_minimum_size(),
## which still holds the timeline's previous width at that point. Zooming in near the end
## of the timeline then clamps the scroll on some frames and not others, and the view
## jumps. So size the timeline for the new scroll first, refresh the cached size, and lay
## the container out before scrolling.
func _apply_zoom_and_scroll(ppb: float, scroll: int) -> void:
	grid_helper.scroll_position = scroll
	timeline.set_zoom(ppb)
	h_scroll.get_combined_minimum_size()
	h_scroll.notification(Container.NOTIFICATION_SORT_CHILDREN)
	h_scroll.scroll_horizontal = scroll

# ============================================================================
# INPUT HANDLING
# ============================================================================

func _on_scroll_container_input(event: InputEvent, scroll_container: ScrollContainer) -> void:
	"""Intercept scroll events on scroll containers."""
	if event is InputEventMouseButton and event.pressed:
		var is_scroll_up = false
		
		# Detect scroll wheel
		if event.button_index == MOUSE_BUTTON_WHEEL_UP:
			is_scroll_up = true
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			is_scroll_up = false
		else:
			return  # Not a scroll event
		
		# Handle scroll/zoom based on modifiers
		# Shift + Scroll = Horizontal zoom
		if event.shift_pressed:
			if grid_helper:
				# Zoom around the cursor, clamped to the visible viewport
				var zoom_point_x = clamp(h_scroll.get_local_mouse_position().x, 0.0, h_scroll.size.x)
				_zoom_horizontally(is_scroll_up, zoom_point_x)
				scroll_container.accept_event()
		# Ctrl + Scroll = Vertical zoom (track heights)
		elif event.ctrl_pressed:
			_zoom_tracks_vertically(is_scroll_up)
			scroll_container.accept_event()
		# Alt + Scroll = Horizontal scroll
		elif event.alt_pressed:
			if h_scroll:
				var scroll_delta = -scroll_speed_h if is_scroll_up else scroll_speed_h
				target_scroll_horizontal = max(0, target_scroll_horizontal + scroll_delta)
				scroll_container.accept_event()
		# Normal Scroll = Vertical scroll
		else:
			if v_scroll:
				var scroll_delta = -scroll_speed_v if is_scroll_up else scroll_speed_v
				target_scroll_vertical = max(0, target_scroll_vertical + scroll_delta)
				scroll_container.accept_event()

## One shift+wheel step of horizontal zoom, keeping the beat under `zoom_point_x` (pixels
## from the left edge of the timeline viewport) in place.
func _zoom_horizontally(is_scroll_up: bool, zoom_point_x: float) -> void:
	# Convert to timeline pixel position (scroll_offset + local position)
	var zoom_pixel_x = h_scroll.scroll_horizontal + zoom_point_x

	# Check if scroll position is close to origin (within 1 beat worth of pixels)
	var near_origin = h_scroll.scroll_horizontal < grid_helper.pixels_per_beat
	# Stick to the origin only when the cursor is in the left third of the view; with the
	# cursor further right the zoom anchors around the mouse even at scroll position 0.
	var origin_stick := near_origin and zoom_point_x <= h_scroll.size.x / 3.0

	# Calculate target zoom using zoom_sensitivity_h
	var zoom_factor = zoom_sensitivity_h if is_scroll_up else (1.0 / zoom_sensitivity_h)
	target_pixels_per_beat = clamp(grid_helper.pixels_per_beat * zoom_factor, zoom_min_pixels_per_beat, zoom_max_pixels_per_beat)

	var origin_anchored := _zoom_anchor_active and _zoom_anchor_beat == 0.0 and _zoom_anchor_x == 0.0
	if origin_stick and (not _zoom_anchor_active or origin_anchored):
		# Lock to origin: anchor beat 0 at x 0 so the scroll stays at 0
		_zoom_anchor_beat = 0.0
		_zoom_anchor_x = 0.0
		_zoom_anchor_active = true
		target_scroll_horizontal = 0
	else:
		# Keep the anchor beat while a zoom is running (re-deriving it from the
		# half-animated view would compound rounding); start a new one otherwise.
		if not _zoom_anchor_active or absf(_zoom_anchor_x - zoom_point_x) > 1.0:
			_zoom_anchor_beat = zoom_pixel_x / grid_helper.pixels_per_beat
			_zoom_anchor_x = zoom_point_x
		_zoom_anchor_active = true
		target_scroll_horizontal = maxf(0.0, _zoom_anchor_beat * target_pixels_per_beat - _zoom_anchor_x)

	# Update ruler when zoom changes
	_update_ruler()


func _on_h_scroll_changed(_value: float) -> void:
	"""Update ruler and playhead when horizontal scroll changes."""
	_update_ruler()
	_update_playhead_position()

func _on_playhead_moved(_ticks: int) -> void:
	"""Update playhead visual position when playhead moves."""
	_update_playhead_position()

func _on_time_signature_changed(numerator: int, denominator: int) -> void:
	"""Update grid helper when time signature changes."""
	
	grid_helper.time_numerator = numerator
	grid_helper.time_denominator = denominator


## Keep the shared GridHelper's tempo current so the real-time ruler redraws.
func _on_tempo_changed(tempo: float) -> void:
	grid_helper.tempo = tempo


func _on_editor_playback_started():
	playhead.is_playing = true

func _on_editor_playback_stopped():
	playhead.is_playing = false


func _gui_input(event: InputEvent) -> void:
	_handle_input(event)


func _unhandled_input(event: InputEvent) -> void:
	var visible_in_tree = is_visible_in_tree()
	if not visible_in_tree:
		return

	var mouse_position = get_global_mouse_position()
	var timeline_has_point = timeline.get_global_rect().has_point(mouse_position)
	if not timeline_has_point:
		return
	_handle_input(event)


## True for an arrow key while the pointer is over the visible timeline and no text field has focus.
func _is_arrow_over_timeline(event: InputEventKey) -> bool:
	if event.keycode not in [KEY_LEFT, KEY_RIGHT, KEY_UP, KEY_DOWN]:
		return false
	if not is_visible_in_tree():
		return false
	var focus_owner := get_viewport().gui_get_focus_owner()
	if focus_owner is LineEdit or focus_owner is TextEdit:
		return false
	return timeline.get_global_rect().has_point(get_global_mouse_position())


## Pan the timeline on middle-click before clips/tracks can mark the event handled.
func _input(event: InputEvent) -> void:
	# Arrow keys are claimed here, before the focused control turns them into ui_left/ui_up
	# focus navigation (which runs ahead of _unhandled_input).
	if event is InputEventKey and event.pressed and _is_arrow_over_timeline(event):
		_handle_input(event)
		return
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_MIDDLE:
		if event.pressed:
			if not is_visible_in_tree():
				return
			if not timeline.get_global_rect().has_point(get_global_mouse_position()):
				return
			is_panning = true
			pan_start_pos = event.global_position
			pan_start_h_scroll = h_scroll.scroll_horizontal
			pan_start_v_scroll = v_scroll.scroll_vertical
			accept_event()
		elif is_panning:
			is_panning = false
			accept_event()
	elif event is InputEventMouseMotion and is_panning:
		var current_pos: Vector2 = event.global_position
		var delta: Vector2 = current_pos - pan_start_pos
		# Direct scroll for panning (bypass smoothing for responsive feel)
		var new_h_scroll := int(pan_start_h_scroll - delta.x)
		h_scroll.scroll_horizontal = new_h_scroll
		target_scroll_horizontal = new_h_scroll
		grid_helper.scroll_position = new_h_scroll

		var new_v_scroll := int(pan_start_v_scroll - delta.y)
		v_scroll.scroll_vertical = new_v_scroll
		target_scroll_vertical = new_v_scroll
		accept_event()


func _handle_input(event: InputEvent) -> void:
	"""Handle timeline keyboard shortcuts when the arranger has focus."""
	if event is InputEventKey and event.pressed:
		if Hotkeys.pressed(event, "edit_copy"):
			timeline.copy_selection_to_clipboard()
			accept_event()
		elif Hotkeys.pressed(event, "edit_cut"):
			timeline.cut_selection_to_clipboard()
			accept_event()
		elif Hotkeys.pressed(event, "edit_paste"):
			timeline.paste_clipboard()
			accept_event()
		elif Hotkeys.pressed(event, "edit_duplicate"):
			timeline.duplicate_selection()
			accept_event()
		elif Hotkeys.pressed(event, "edit_delete"):
			# Automation points only: clips are still deleted through their context menu.
			if timeline.delete_automation_selection():
				accept_event()
		elif Hotkeys.double_tapped(event, "edit_select_all_tracks"):
			timeline.select_all_clips(null)
			accept_event()
		elif Hotkeys.pressed(event, "edit_select_all"):
			_select_all_clips()
			accept_event()
		elif Hotkeys.pressed(event, "arranger_range_end_right"):
			_resize_range(0, 1)
		elif Hotkeys.pressed(event, "arranger_range_end_left"):
			_resize_range(0, -1)
		elif Hotkeys.pressed(event, "arranger_range_start_left"):
			_resize_range(-1, 0)
		elif Hotkeys.pressed(event, "arranger_range_start_right"):
			_resize_range(1, 0)
		elif Hotkeys.pressed(event, "arranger_split_at_playhead"):
			timeline.split_at_playhead()
			accept_event()
		elif timeline.clip_selection_manager.has_selection():
			if Hotkeys.pressed(event, "arranger_move_left"):
				timeline.move_selection_by_ticks(-timeline.get_move_step_ticks())
				accept_event()
			elif Hotkeys.pressed(event, "arranger_move_right"):
				timeline.move_selection_by_ticks(timeline.get_move_step_ticks())
				accept_event()
			elif Hotkeys.pressed(event, "arranger_move_track_up"):
				timeline.move_selection_by_tracks(-1)
				accept_event()
			elif Hotkeys.pressed(event, "arranger_move_track_down"):
				timeline.move_selection_by_tracks(1)
				accept_event()


## Move a time-range boundary by one snap step (direction -1/0/1 per side).
func _resize_range(start_dir: int, end_dir: int) -> void:
	var step := timeline.get_move_step_ticks()
	if timeline.clip_selection_manager.resize_range(start_dir * step, end_dir * step):
		accept_event()


## Select all: every clip on the active track, or every track when none is active.
## The double tap (edit_select_all_tracks) is handled before this in _handle_input.
func _select_all_clips() -> void:
	var track: Track = null
	if Sonara and Sonara.editor:
		track = Sonara.editor.focused_track
	timeline.select_all_clips(track)


## Zoom tracks vertically by adjusting their heights (smoothly). The row under the
## cursor stays put: content y scales with the same ratio the heights do, so the
## vertical scroll is re-derived from it (mirrors the horizontal Ctrl/Shift zoom).
func _zoom_tracks_vertically(zoom_in: bool) -> void:
	if not current_project or current_project.tracks.size() == 0:
		return

	# Calculate average track height
	var total_height = 0.0
	for track in current_project.tracks:
		total_height += track.height
	var avg_height = total_height / current_project.tracks.size()

	# Calculate new target height using zoom_sensitivity_v
	var zoom_factor = zoom_sensitivity_v if zoom_in else (1.0 / zoom_sensitivity_v)
	var new_height = avg_height * zoom_factor

	# Get minimum height from TrackItem (check first available TrackItem)
	# Use the header's real content floor (it grows when a narrow tracks panel wraps the
	# controls); get_minimum_size() would include the current height and never shrink.
	# Skip hidden headers (folded away or hidden tracks): they are never laid out, so their
	# flow container measures at a stale or zero width and reports a fully wrapped floor.
	var min_height = 30.0  # Fallback minimum
	if track_list:
		for child in track_list.get_children():
			if child is TrackItem and child.is_visible_in_tree():
				min_height = max(min_height, float(child._content_min_height()))

	# Clamp to reasonable bounds and set as target
	# Heights are integers, so keep the target integral: the lerp can then land on it exactly.
	target_track_height = roundf(clamp(new_height, min_height, 200.0))

	# Already at the limit (or the step rounds to no change): nothing to zoom, so don't
	# run the scroll compensation or it would shift the view for no height change.
	if absf(target_track_height - avg_height) < 0.5:
		return
	# A zoom is already heading for this exact target (e.g. held at the max): leave it alone.
	if _is_zooming_vertically and is_equal_approx(target_track_height, _last_vzoom_target):
		return
	_last_vzoom_target = target_track_height

	if avg_height > 0.0 and v_scroll:
		# Anchor the point under the cursor once per zoom gesture, in units of track height, so
		# repeated wheel ticks mid-lerp don't compound against a lagging scroll position.
		if not _is_zooming_vertically:
			_vzoom_anchor_vy = clampf(v_scroll.get_local_mouse_position().y, 0.0, v_scroll.size.y)
			_vzoom_anchor_units = (float(v_scroll.scroll_vertical) + _vzoom_anchor_vy) / avg_height
		target_scroll_vertical = maxf(0.0, _vzoom_anchor_units * target_track_height - _vzoom_anchor_vy)

	# Enable vertical zoom interpolation
	_is_zooming_vertically = true


## Put the anchored point back under the cursor for the given height, in the same frame the
## heights changed. Layout is forced first so the scroll range already covers the new content
## (otherwise the ScrollContainer clamps the value and the view jitters).
func _apply_vzoom_scroll(height: float) -> void:
	var scroll := maxf(0.0, _vzoom_anchor_units * height - _vzoom_anchor_vy)
	v_scroll.get_combined_minimum_size()
	v_scroll.notification(Container.NOTIFICATION_SORT_CHILDREN)
	v_scroll.scroll_vertical = roundi(scroll)
	target_scroll_vertical = float(v_scroll.scroll_vertical)
	_last_applied_v_scroll = v_scroll.scroll_vertical


func _average_track_height() -> float:
	if not current_project or current_project.tracks.is_empty():
		return 0.0
	var total := 0.0
	for track in current_project.tracks:
		total += track.height
	return total / current_project.tracks.size()


## True while _apply_track_heights writes every track's height.
var _applying_track_heights := false


func _apply_track_heights(new_height: int) -> void:
	"""Apply the given height to all tracks (called during smooth zoom interpolation)."""
	if not current_project:
		return

	# Update all tracks to the new height. Every one of them emits height_changed; the content
	# height sums all rows, so it is synced once after the loop instead of once per track.
	_applying_track_heights = true
	for track in current_project.tracks:
		track.height = new_height
	_applying_track_heights = false

	# Force UI update by triggering track item refresh
	if track_list:
		for child in track_list.get_children():
			if child is TrackItem and child.track:
				child.custom_minimum_size.y = child.track.height
	# Only heights changed, so the timeline's current rows are still the right ones.
	_sync_arranger_content_height(timeline.get_rows())


func _update_ruler() -> void:
	"""Update ruler with current scroll position."""
	
	# Update scroll position (ruler and timeline share the same grid_helper instance)
	grid_helper.scroll_position = h_scroll.scroll_horizontal


func _update_playhead_position() -> void:
	"""Update playhead visual position based on current playhead ticks."""
	# Convert playhead ticks to pixel position
	var playhead_pixels = grid_helper.ticks_to_pixels(Sonara.editor.playhead_ticks)

	# Account for horizontal scroll
	var scroll_offset = h_scroll.scroll_horizontal

	# set playhead position
	playhead.position.x = playhead_pixels - scroll_offset


func _update_scrollbar() -> void:
	"""Update custom scrollbar to match timeline state (Bitwig-style)."""
	if not timeline_scroll_bar:
		return
	if not current_project:
		return

	# Calculate the end of the last clip (actual song content length)
	var last_clip_end_ticks = 0
	for track in current_project.tracks:
		for clip in track.clip_instances:
			var clip_end = clip.start_ticks + clip.duration_ticks
			if clip_end > last_clip_end_ticks:
				last_clip_end_ticks = clip_end

	# Update scrollbar properties (it computes internal values automatically)
	timeline_scroll_bar.song_length_ticks = last_clip_end_ticks
	timeline_scroll_bar.viewport_width = h_scroll.size.x
	timeline_scroll_bar.set_scroll_position_no_signal(grid_helper.scroll_position)


func _on_timeline_scroll_bar_changed(value: float) -> void:
	"""Handle scrollbar drag to update scroll position."""
	
	target_scroll_horizontal = value
	# For immediate feedback, also set directly if not using smoothing
	if scroll_smoothing == 0:
		h_scroll.scroll_horizontal = int(value)
		grid_helper.scroll_position = value


# ============================================================================
# UI CALLBACKS
# ============================================================================

## Open the add-track menu upwards from the + button (it sits at the bottom of the arranger).
func _on_add_track_button_pressed() -> void:
	ContextMenuPopup.popup_below_control(add_track_menu, add_track_button, true)


## Create the chosen kind of track (and its channel, if it has one) in the active project.
func _on_add_track_menu_id_pressed(id: int) -> void:
	if not current_project:
		push_warning("[Arranger] Cannot add track: No project active")
		return
	var cmd := TrackCreateMenu.create(current_project, id)
	if cmd and cmd.track:
		logger.info("Added %s '%s' (ID %d)" % [cmd.kind, cmd.track.name, cmd.track.id])


## Show or hide the bar/beat ruler row from the metronome toggle.
func _on_beats_ruler_toggled(_pressed: bool) -> void:
	_apply_ruler_row_visibility()


## Show or hide the real-time (clock) ruler row from the timer toggle.
func _on_time_ruler_toggled(_pressed: bool) -> void:
	_apply_ruler_row_visibility()


## Keep timeline header ruler rows in sync with the tracklist header toggles,
## and record the state on the project so it is saved with it.
func _apply_ruler_row_visibility() -> void:
	if current_project:
		current_project.ruler_lanes["beats"] = beats_ruler_toggle.button_pressed
		current_project.ruler_lanes["time"] = time_ruler_toggle.button_pressed
		current_project.ruler_lanes["markers"] = markers_toggle.button_pressed
		current_project.ruler_lanes["tempo"] = tempo_toggle.button_pressed
		current_project.ruler_lanes["time_signature"] = time_signature_toggle.button_pressed
		current_project.ruler_lanes["key"] = key_toggle.button_pressed
	if ruler:
		ruler.visible = beats_ruler_toggle.button_pressed
	if real_ruler:
		real_ruler.visible = time_ruler_toggle.button_pressed
	if marker_track:
		marker_track.visible = markers_toggle.button_pressed
	if time_signature_track:
		time_signature_track.visible = time_signature_toggle.button_pressed
	if key_change_track:
		key_change_track.visible = key_toggle.button_pressed
	if tempo_track:
		tempo_track.visible = tempo_toggle.button_pressed
	_update_header_resizable()


## The header split only matters while the tempo lane is shown (it is the lane that grows).
## Without it, collapse to the minimum height and lock the divider; restore the dragged
## offset when the lane comes back.
func _update_header_resizable() -> void:
	var resizable := tempo_toggle.button_pressed
	if resizable == v_split.dragging_enabled:
		return
	if resizable:
		v_split.split_offset = _header_split_offset
	else:
		_header_split_offset = v_split.split_offset
		v_split.split_offset = 0
	v_split.dragging_enabled = resizable


## Footer toggles: show/hide automation lanes and buttons, or the routing button, on every
## track. TrackList, Timeline and TrackItem follow the project's arranger_view.
## A footer toggle for a project arranger_view flag, added after the existing view toggles.
func _make_view_toggle(tooltip: String, icon: Texture2D, key: String) -> Button:
	var button := Button.new()
	button.custom_minimum_size = Vector2(32, 32)
	button.tooltip_text = tooltip
	button.focus_mode = Control.FOCUS_NONE
	button.toggle_mode = true
	button.icon = icon
	button.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
	button.toggled.connect(_on_arranger_view_toggled.bind(key))
	automation_follows_clips_toggle.get_parent().add_child(button)
	return button


func _on_arranger_view_toggled(pressed: bool, key: String) -> void:
	if current_project:
		current_project.set_arranger_view(key, pressed)


## Show or hide the marker lane from the markers toggle.
func _on_markers_track_toggled(_pressed: bool) -> void:
	_apply_ruler_row_visibility()

# ============================================================================
# PROJECT LIFECYCLE
# ============================================================================

func _on_project_activated(project: Project) -> void:
	"""Called when a project is activated - bind to its signals."""
	# Clean up old connections if any
	if current_project:
		_unbind_from_project()
	
	current_project = project
	
	# Create shared grid_helper for timeline and ruler (Arranger owns it)
	grid_helper.ppq = project.ppq
	grid_helper.time_numerator = project.time_numerator
	grid_helper.time_denominator = project.time_denominator
	grid_helper.tempo = project.tempo
	grid_helper.tempo_map = project.tempo_map
	grid_helper.time_signature_map = project.time_signature_map
	
	# Restore ruler lane visibility saved with the project
	beats_ruler_toggle.set_pressed_no_signal(project.ruler_lanes.get("beats", true))
	time_ruler_toggle.set_pressed_no_signal(project.ruler_lanes.get("time", true))
	markers_toggle.set_pressed_no_signal(project.ruler_lanes.get("markers", true))
	tempo_toggle.set_pressed_no_signal(project.ruler_lanes.get("tempo", false))
	time_signature_toggle.set_pressed_no_signal(project.ruler_lanes.get("time_signature", false))
	key_toggle.set_pressed_no_signal(project.ruler_lanes.get("key", false))
	_apply_ruler_row_visibility()
	automation_view_toggle.set_pressed_no_signal(project.get_arranger_view("automation"))
	routing_view_toggle.set_pressed_no_signal(project.get_arranger_view("routing"))
	automation_follows_clips_toggle.set_pressed_no_signal(project.get_arranger_view("automation_follows_clips"))
	show_hidden_toggle.set_pressed_no_signal(project.get_arranger_view("show_hidden"))
	show_disabled_toggle.set_pressed_no_signal(project.get_arranger_view("show_disabled"))

	# Set grid_helper on timeline and ruler
	timeline.grid_helper = grid_helper
	real_ruler.set_grid_helper(grid_helper)  # Use setter to connect signals
	ruler.set_grid_helper(grid_helper)  # Use setter to connect signals
	if marker_track:
		marker_track.set_grid_helper(grid_helper)
		marker_track.bind_project(project)
	time_signature_track.set_grid_helper(grid_helper)
	time_signature_track.bind_project(project)
	key_change_track.set_grid_helper(grid_helper)
	key_change_track.bind_project(project)
	tempo_track.set_grid_helper(grid_helper)
	tempo_track.bind_project(project)
	
	# Initialize target zoom values from project
	target_pixels_per_beat = grid_helper.pixels_per_beat
	if project.tracks.size() > 0:
		var total_height = 0.0
		for track in project.tracks:
			total_height += track.height
		target_track_height = total_height / project.tracks.size()
	
	# Connect to project's track signals
	current_project.track_added.connect(_on_track_added)
	current_project.track_removed.connect(_on_track_removed)
	current_project.start_position_changed.connect(_on_start_position_changed)
	current_project.loop_changed.connect(_on_loop_changed)
	
	# Initialize timeline with project
	timeline.set_project(project)
	
	# Connect to existing tracks (Timeline creates TimelineTrack UI for them, but doesn't emit signals)
	for track in project.tracks:
		_on_track_added(track)

	# Connect ruler signals and initialize with current start position
	for r: BaseRuler in [ruler, real_ruler]:
		if r:
			r.start_position_requested.connect(_on_ruler_start_position_requested)
			r.loop_edge_requested.connect(_on_ruler_loop_edge_requested)
			r.context_menu_requested.connect(_on_ruler_context_menu_requested)
			r.show_loop = true
			r.set_start_position(project.start_position_ticks)
			r.set_loop(project.loop_enabled, project.loop_start_ticks, project.loop_end_ticks)

	logger.info("Project activated: ", project.project_name)


func _on_project_closed() -> void:
	"""Disconnect from current project signals."""
	if current_project:
		_unbind_from_project()
	current_project = null


func _unbind_from_project() -> void:
	"""Disconnect from current project signals."""
	if current_project:
		if current_project.track_added.is_connected(_on_track_added):
			current_project.track_added.disconnect(_on_track_added)
		if current_project.track_removed.is_connected(_on_track_removed):
			current_project.track_removed.disconnect(_on_track_removed)
		if current_project.start_position_changed.is_connected(_on_start_position_changed):
			current_project.start_position_changed.disconnect(_on_start_position_changed)
		if current_project.loop_changed.is_connected(_on_loop_changed):
			current_project.loop_changed.disconnect(_on_loop_changed)

	for r: BaseRuler in [ruler, real_ruler]:
		if r and r.start_position_requested.is_connected(_on_ruler_start_position_requested):
			r.start_position_requested.disconnect(_on_ruler_start_position_requested)
		if r and r.loop_edge_requested.is_connected(_on_ruler_loop_edge_requested):
			r.loop_edge_requested.disconnect(_on_ruler_loop_edge_requested)
		if r and r.context_menu_requested.is_connected(_on_ruler_context_menu_requested):
			r.context_menu_requested.disconnect(_on_ruler_context_menu_requested)

	if marker_track:
		marker_track.bind_project(null)
	time_signature_track.bind_project(null)
	key_change_track.bind_project(null)
	tempo_track.bind_project(null)
	grid_helper.tempo_map = null
	grid_helper.time_signature_map = null
	
	# Clear timeline
	timeline.set_project(null)

	if current_project:
		for track in current_project.tracks:
			if track.height_changed.is_connected(_on_track_height_changed_for_layout):
				track.height_changed.disconnect(_on_track_height_changed_for_layout)

	current_project = null


# ============================================================================
# HELPERS
# ============================================================================

## Mirror the arranger time range onto both ruler rows as a band.
func _sync_ruler_selection() -> void:
	var m := timeline.clip_selection_manager
	var start := m.range_start_tick if m.range_visible else -1
	var end := m.range_end_tick if (m.range_visible and m.range_has_end) else -1
	for r: BaseRuler in [ruler, real_ruler]:
		if r:
			r.set_selection_range(start, end)


## Audio files dropped from the file manager. Godot reports such a drag only here, at the release:
## there is no hover to preview, and the file manager has the keyboard, so Shift isn't known.
## Several files therefore ask how to lay them out.
func _on_files_dropped(files: PackedStringArray) -> void:
	if current_project == null or not is_visible_in_tree():
		return
	var assets := AssetClipDrop.from_files(files)
	var at := _pointer_position()
	if assets.is_empty():
		logger.warn("Dropped files hold no supported audio (%s)" % ", ".join(FileSystemAssetProvider.AUDIO_EXTENSIONS))
		return
	if not DragDrop.is_point_visible(timeline, at):
		return
	if assets.size() == 1:
		timeline.drop_files(assets, at, false)
		return
	_dropped_files = assets
	_dropped_at = at
	await _take_focus()
	ContextMenuPopup.popup_at_point(file_drop_menu, at)


func _on_file_drop_menu_id_pressed(id: int) -> void:
	timeline.drop_files(_dropped_files, _dropped_at, id == FileDropChoice.ONE_TRACK)
	_dropped_files = []


## Focus the window and wait until it has the focus: a popup closes when its window gains it, so a
## menu opened before that would vanish at once.
func _take_focus() -> void:
	var window := get_window()
	var give_up_at := Time.get_ticks_msec() + FOCUS_WAIT_MSEC
	window.grab_focus()
	while not window.has_focus() and Time.get_ticks_msec() < give_up_at:
		await get_tree().process_frame


## The pointer in this viewport's coordinates, asked from the display server: no mouse events
## arrive during a drag from another application, so the viewport's own position is stale.
func _pointer_position() -> Vector2:
	var window := get_window()
	var local := Vector2(DisplayServer.mouse_get_position() - window.position)
	return window.get_final_transform().affine_inverse() * local


## Draw time-range boundaries on the timeline overlay so they sit with the playhead.
func _ensure_selection_bounds_overlay() -> void:
	if not overlay or not timeline:
		return
	if overlay.get_node_or_null("SelectionBounds"):
		return
	var bounds := SelectionBoundsOverlayScript.new()
	bounds.name = "SelectionBounds"
	overlay.add_child(bounds)
	overlay.move_child(bounds, 0)
	bounds.line_color = timeline.selection_boundary_color
	bounds.bind(timeline.clip_selection_manager, grid_helper)


## Keep the scroll child at least as tall as the viewport and as the stacked rows. Only rows the
## arranger shows count: summing every track would leave blank scroll space for children of
## collapsed folders and hidden tracks.
## `rows` saves building the row order when the caller already has it.
func _sync_arranger_content_height(rows: Array = []) -> void:
	if not v_scroll or not h_split:
		return
	var rows_h := 0.0
	if current_project:
		if rows.is_empty():
			rows = AutomationRowOrder.build(current_project)
		for row in rows:
			rows_h += AutomationRowOrder.base_height(row)
	h_split.custom_minimum_size.y = maxi(int(rows_h), int(v_scroll.size.y))


## Track height changes must grow the scroll content or separator-drag fights the layout.
func _on_track_height_changed_for_layout(_new_height: int) -> void:
	if _applying_track_heights:
		return
	_sync_arranger_content_height()


func _on_track_added(track: Track) -> void:
	"""Connect to new TimelineTrack when added."""
	# Wait a frame for the TimelineTrack to be created
	await get_tree().process_frame

	# Find the TimelineTrack UI for this track
	var timeline_track = _get_timeline_track_for_track(track)
	if not timeline_track:
		return

	if not timeline_track.empty_area_clicked.is_connected(_on_timeline_track_clicked):
		timeline_track.empty_area_clicked.connect(_on_timeline_track_clicked)
	if not track.height_changed.is_connected(_on_track_height_changed_for_layout):
		track.height_changed.connect(_on_track_height_changed_for_layout)
	_sync_arranger_content_height()


func _on_track_removed(track: Track) -> void:
	"""Clean up selection tracking when a track is removed."""
	if track and track.height_changed.is_connected(_on_track_height_changed_for_layout):
		track.height_changed.disconnect(_on_track_height_changed_for_layout)

	logger.info("Cleaned up tracking for removed track: ", track.name)
	_sync_arranger_content_height()


func _on_timeline_track_clicked(ticks: int, _pixels: float) -> void:
	"""Handle timeline track click to set playhead position."""
	if Sonara and Sonara.editor:
		Sonara.editor.set_playhead(ticks)
		logger.info("Set playhead to tick %d" % ticks)


func _get_timeline_track_for_track(track: Track) -> TimelineTrack:
	"""Get the TimelineTrack UI element for a given Track data object."""
	if not current_project or not timeline:
		return null

	var track_index = current_project.tracks.find(track)
	if track_index >= 0 and track_index < timeline.timeline_tracks.size():
		return timeline.timeline_tracks[track_index]

	return null


func _on_h_split_dragged(offset: int) -> void:
	"""Handle HSplit dragging to sync TracklistHeader width with tracks panel."""
	if _syncing_split:
		return

	_syncing_split = true
	# Sync TracklistHeader width to match the split offset, accounting for the draggable area
	tracklist_header.custom_minimum_size.x = offset + 7
	_syncing_split = false


## Align ArrangeBottom with the HSplit inside VScroll: the footer spans the TracksPanel, the
## row's separation matches the HSplit's, and the right margin skips VScroll's own
## scrollbar, so the TimelineScrollBar sits exactly under the TimelinePanel.
func _sync_arrange_bottom_columns() -> void:
	tracks_panel_footer.custom_minimum_size.x = tracks_panel.size.x
	var vbar := v_scroll.get_v_scroll_bar()
	var vbar_width := int(vbar.size.x) if vbar.visible else 0
	timeline_scroll_bar_margin.add_theme_constant_override("margin_right", vbar_width)


func _on_start_position_changed(ticks: int) -> void:
	"""Update ruler when start position changes."""
	for r: BaseRuler in [ruler, real_ruler]:
		if r:
			r.set_start_position(ticks)


func _on_loop_changed(enabled: bool, start: int, end: int) -> void:
	for r: BaseRuler in [ruler, real_ruler]:
		if r:
			r.set_loop(enabled, start, end)


const RULER_MENU_LOOP_SELECTED := 0
const RULER_MENU_CONTENT_RANGE := 1

var _ruler_menu: PopupMenu


## Keep the loop region on the selected range while the "follow selection" toggle is on.
func _on_selection_range_changed() -> void:
	if Sonara and Sonara.editor:
		Sonara.editor.sync_loop_to_selection()


## Right click on a ruler: a small menu about the time range.
func _on_ruler_context_menu_requested(global_pos: Vector2) -> void:
	if _ruler_menu == null:
		_ruler_menu = PopupMenu.new()
		_ruler_menu.theme_type_variation = &"ContextMenuList"
		_ruler_menu.id_pressed.connect(_on_ruler_menu_id_pressed)
		add_child(_ruler_menu)
	_ruler_menu.clear()
	_ruler_menu.add_item("Loop Selected Region", RULER_MENU_LOOP_SELECTED)
	var has_selection: bool = Sonara.editor.has_loop_selection()
	_ruler_menu.set_item_disabled(_ruler_menu.get_item_index(RULER_MENU_LOOP_SELECTED), not has_selection)
	_ruler_menu.add_item("Show Only Tracks With Content in Selected Range", RULER_MENU_CONTENT_RANGE)
	_ruler_menu.set_item_disabled(_ruler_menu.get_item_index(RULER_MENU_CONTENT_RANGE), not has_selection)
	ContextMenuPopup.popup_at_point(_ruler_menu, global_pos)


func _on_ruler_menu_id_pressed(id: int) -> void:
	if id == RULER_MENU_LOOP_SELECTED:
		Sonara.editor.loop_selected_region()
	elif id == RULER_MENU_CONTENT_RANGE:
		Sonara.editor.run_visibility_action("visibility_show_content_range")


## Handle a loop triangle drag on the ruler.
func _on_ruler_loop_edge_requested(is_end: bool, ticks: int) -> void:
	if current_project:
		current_project.move_loop_edge(is_end, ticks)


## Handle ruler click/drag: move start position and seek the playhead together.
func _on_ruler_start_position_requested(ticks: int) -> void:
	if current_project:
		current_project.set_start_position(ticks)
		if timeline and timeline.clip_selection_manager:
			timeline.clip_selection_manager.set_anchor(null, ticks)
		if Sonara and Sonara.editor:
			Sonara.editor.set_playhead(ticks)
		logger.info("Set start position to tick %d and seeked playhead" % ticks)


## Selecting a track header moves the paste anchor onto the active track.
func _on_track_list_selection_changed(_tracks: Array[Track], active: Track) -> void:
	if timeline and timeline.clip_selection_manager:
		timeline.clip_selection_manager.set_anchor(active)


## Ctrl/Cmd click on the ruler sets the arranger time-range start (no playhead move).
func _on_ruler_selection_start_requested(ticks: int) -> void:
	if timeline and timeline.clip_selection_manager:
		timeline.clip_selection_manager.set_range_start(ticks)
		logger.info("Ruler set selection start to tick %d" % ticks)


## Ctrl/Cmd drag on the ruler starts a range select that spans every track lane. Whether it
## selects clips and snaps to their edges follows the `selection/ruler_range_select_*` settings.
func _on_ruler_box_select_started(content_x: float) -> void:
	if not timeline or not timeline.clip_selection_manager:
		return
	timeline.clip_selection_manager.start_box_selection(Vector2(content_x, 0.0), true, true)
	var current_x := timeline.get_local_mouse_position().x
	timeline.clip_selection_manager.update_box_selection(Vector2(current_x, 0.0))
	logger.info("Ruler box-select started at x=%.1f" % content_x)


## Right-click empty timeline chrome (outside track lanes) hides the time range.
func _on_timeline_panel_gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_RIGHT and event.pressed:
		if timeline and timeline.is_local_position_on_clip(timeline.get_local_mouse_position()):
			return
		if timeline and timeline.clip_selection_manager:
			timeline.clip_selection_manager.clear_selection()
		accept_event()


func _on_timeline_clips_selected(clips: Array[ClipInstance], multi_track: bool) -> void:
	"""Re-emit Timeline's clip selection signal."""
	clips_selected.emit(clips, multi_track)
