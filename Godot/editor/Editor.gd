# Editor.gd
# Main DAW Editor - manages project lifecycle and UI coordination
# Data classes (Project, Track, Channel) now handle their own audio engine sync

class_name Editor extends MarginContainer

var logger : Log = Log.make("Editor")

# ============================================================================
# SIGNALS - UI event notifications
# ============================================================================

# Project lifecycle
signal project_opened(project: Project)
signal project_activated(project: Project)  # Alias for project_opened, for clarity
signal project_closed()
signal project_saved(path: String)
signal project_modified()  # Any change that requires saving

# tempo, time signature
signal tempo_changed(tempo: float)
signal time_signature_changed(numerator: int, denominator: int)

# Transport
signal playback_started()
signal playback_stopped()
signal playhead_moved(ticks: int)

# Selection / Focus
signal clips_selected(clips: Array[ClipInstance], multi_track: bool)  # Emitted when clip selection changes

signal channel_focused(channel : Channel)
## Channel selection changed through the arranger, the mixer or the Stage view (spec 051, REQ-024).
signal channel_selection_synced(channels: Array[Channel])
signal track_focused(track : Track)
signal tracks_selected(tracks: Array[Track])

# View
signal view_changed(view: int)  # Editor.View

# ============================================================================
# NODE REFERENCES
# ============================================================================

# Top-Level Nodes in the top VBOX:

# main_bar houses main menu, audio engine status, transport controls and window buttons
@onready var main_bar: HBoxContainer = $VBoxContainer/Header/Top

# main area has arranger/mixer/editor, and left/right side docks
@onready var main: BoxContainer = $VBoxContainer/Middle
@onready var dock_host: DockHost = $VBoxContainer/Middle/LeftRightSplit

# bottom has status bar: TODO: implement useful hotkey info of hovered element
@onready var bottom: VBoxContainer = $VBoxContainer/Bottom

# file, edit etc
@onready var main_menu: MainMenu = $VBoxContainer/Header/Top/MainMenu

# engine panel shows connect/disconnect button and engine status
@onready var engine_panel: EnginePanel = $VBoxContainer/Header/Top/EnginePanel

@onready var file_dialog : FileDialog = $FileDialog

# shows DAWproject transfer reports and import/export errors
@onready var transfer_report_dialog: TransferReportDialog = $TransferReportDialog
@onready var export_audio_dialog: ExportAudioDialog = $ExportAudioDialog

@onready var play_button: Button = $VBoxContainer/Header/Top/Transport/TransportControls/Buttons/PlayButton
@onready var stop_button: Button = $VBoxContainer/Header/Top/Transport/TransportControls/Buttons/StopButton
@onready var metronome_toggle: Button = $VBoxContainer/Header/Top/Transport/TransportControls/Buttons/MetronomeToggle
@onready var metronome_menu_button: Button = $VBoxContainer/Header/Top/Transport/TransportControls/Buttons/MetronomeMenuButton
@onready var metronome_popup: MetronomePopup = $VBoxContainer/Header/Top/Transport/TransportControls/Buttons/MetronomePopup

@onready var tempo_spinbox: SpinBox = $VBoxContainer/Header/Top/Transport/TransportStatus/HBox/Options/Tempo
@onready var time_signature_edit: LineEdit = $VBoxContainer/Header/Top/Transport/TransportStatus/HBox/Options/TimeSignature
@onready var scale_picker: ScalePicker = $VBoxContainer/Header/Top/Transport/TransportStatus/HBox/Options/Scale

@onready var settings_dialog: SettingsDialog = $SettingsDialog

@onready var popup_message: PopupMessage = $PopupMessage

@onready var transport_position_label: Label = $VBoxContainer/Header/Top/Transport/TransportStatus/HBox/Status/Position
@onready var transport_time_label: Label = $VBoxContainer/Header/Top/Transport/TransportStatus/HBox/Status/Time

@onready var arrange_button: Button = $VBoxContainer/Bottom/InfoPanel/HBoxContainer/ViewButtons/Arrange
@onready var mix_button: Button = $VBoxContainer/Bottom/InfoPanel/HBoxContainer/ViewButtons/Mix
@onready var edit_button: Button = $VBoxContainer/Bottom/InfoPanel/HBoxContainer/ViewButtons/Edit

# Center area is a Vsplit of primary (large, top) and secondary (below, short) panels
# - Primary: Arranger/Mixer/ClipEditor (switchable)
# - Secondary: can show device lane, mini clip editor or mini mixer (switchable)
@onready var center_vsplit : VSplitContainer = $VBoxContainer/Middle/LeftRightSplit/LeftCenterSplit/MiddleCenter
@onready var primary_panel: PanelContainer = $VBoxContainer/Middle/LeftRightSplit/LeftCenterSplit/MiddleCenter/Primary
@onready var seconday_panel: PanelContainer = $VBoxContainer/Middle/LeftRightSplit/LeftCenterSplit/MiddleCenter/Secondary

# primary panels: arranger, mixer and clip editor
@onready var arranger: Arranger = $VBoxContainer/Middle/LeftRightSplit/LeftCenterSplit/MiddleCenter/Primary/Arranger
@onready var mixer: Mixer = $VBoxContainer/Middle/LeftRightSplit/LeftCenterSplit/MiddleCenter/Primary/Mixer
# Found by name: DockHost reparents the Inspector dock panel, which breaks fixed paths.
@onready var inspector_panel: InspectorPanel = find_child("InspectorPanel", true, false)
@onready var clip_editor: ClipEditor = $VBoxContainer/Middle/LeftRightSplit/LeftCenterSplit/MiddleCenter/Primary/ClipEditor

# secondary panels
## Holds the device lane, so it can slide open and shut below its minimum height.
@onready var device_lane_reveal: RevealContainer = $VBoxContainer/Middle/LeftRightSplit/LeftCenterSplit/MiddleCenter/Secondary/Reveal
@onready var device_lane : DeviceLane = $VBoxContainer/Middle/LeftRightSplit/LeftCenterSplit/MiddleCenter/Secondary/Reveal/DeviceLane


# ============================================================================
# STATE
# ============================================================================

# Current project instance
var project: Project = null

const STARTUP_DEVICES_TIMEOUT_MS := 8000

# Project file path
var project_path: String = ""

# Modified flag
var is_modified: bool = false

# Undo/redo history for document mutations
var history: CommandHistory = CommandHistory.new()

# Transport state
var is_playing: bool = false
var playhead_ticks: int = 0
var audio_engine_playhead: int = 0  # Authoritative playhead from audio engine

## Visual playhead position as a float, driven by _process().
## The engine reports at ~20 Hz while the UI renders at 60+ Hz, so we free-run this
## clock at tempo rate and correct its phase toward the engine gradually.
## Do not drive the playhead from the error against `audio_engine_playhead`, and do not
## clamp it to that value: doing so ties visual velocity to the update rate and makes it
## ripple (measured 10-30% velocity sd, worse at higher frame rates), which is what the
## playhead jitter was. See tests/test_playhead_interpolation.gd.
var _playhead_precise: float = 0.0
## Outstanding phase error (ticks) measured at the last engine update, bled off over time.
var _playhead_error: float = 0.0

## Ticks of disagreement with the engine beyond which we snap instead of correcting.
## Seeks, loop wraps and tempo changes land here. Expressed as a fraction of a beat.
const PLAYHEAD_SNAP_BEAT_FRACTION := 0.25
## How fast phase error is bled off, in units of "fraction of the error per second".
## Higher converges faster but passes more transport jitter through to the pixels.
const PLAYHEAD_CORRECTION_RATE := 5.0

## Test-only override for get_time_range(). Empty means "read the real arranger".
## Tests set this directly (e.g. `{"has": true, "start": 0, "has_end": true, "end": 1920}`)
## since there is no arranger outside the scene tree.
var test_time_range_override: Dictionary = {}

## Offline render jobs (export). While one runs the engine ignores the transport.
var render_service: RenderService

# Selection State (Channels and tracks)
var focused_channel : Channel
var focused_track: Track
var selected_tracks: Array[Track] = []
## True while one selection view is being updated from the other.
var _syncing_selection: bool = false

# View state
## DEVICE shows the attached device frame (spec 022); only while one is attached.
enum View { ARRANGER, MIXER, EDITOR, DEVICE }
var current_view: View = View.ARRANGER
## Device frame attached to the Primary area (DeviceWindowManager owns it), or null.
var attached_frame: DeviceFrame = null
## View to return to when the attached frame is hidden or detached.
var _view_before_device: View = View.ARRANGER
## View the attached frame belongs to: it shows only there and comes back when returning to it.
var _frame_view: View = View.ARRANGER

# ============================================================================
# LIFECYCLE
# ============================================================================

func _init() -> void:
	history.history_changed.connect(_sync_modified_from_history)


## Smallest the main window can be resized to.
const MIN_WINDOW_SIZE := Vector2i(1280, 960)


## `Window.min_size` is in pixels, the layout in content units: multiply by the UI scale.
func _update_min_window_size() -> void:
	get_window().min_size = UiScale.scaled(MIN_WINDOW_SIZE)


var _window_geometry: WindowGeometry


func _ready():
	# A second Sonara quits at once (Sonara.gd). It must not connect to the first one's engine.
	if Sonara.is_duplicate_instance:
		return
	_update_min_window_size()
	_window_geometry = WindowGeometry.new(get_window())
	add_child(_window_geometry)  # restores the saved size and position
	UiScale.scale_changed.connect(func(_f: float): _update_min_window_size())
	# The window close button asks first when the project has unsaved changes (request_quit)
	get_tree().auto_accept_quit = false
	render_service = RenderService.new()
	render_service.name = "RenderService"
	add_child(render_service)
	render_service.running_changed.connect(_on_render_running_changed)

	# Connect UI signals
	_connect_ui_signals()

	# Connect to audio engine OSC signals
	_connect_audio_engine_signals()

	# Set initial view
	_update_view_visibility()
	# Device frames attach to the Primary area through us
	DeviceWindowManager.attach_host = self
	
	# Disable processing until playback starts
	set_process(false)
	
	# ensure device lane is hidden
	device_lane.hide()
	seconday_panel.hide()
	# The lane is as tall as its devices: a divider drag never resizes it, but dragging on well
	# past it closes it.
	center_vsplit.dragged.connect(func(_offset: int) -> void: center_vsplit.split_offset = 0)
	SplitOverdrag.watch(center_vsplit, func() -> float: return DEVICE_LANE_DRAG_CLOSE_THRESHOLD,
			close_device_lane)

	# Blank project first; a startup project replaces it once the devices it uses are known.
	# A .sonara path on the command line wins over the startup project (REQ-017).
	var cli_path := "" if Utils.is_test_mode() else Sonara.cli_project_path()
	var load_initial := not Utils.is_test_mode() and (not cli_path.is_empty() or Sonara.has_startup_project())
	var new_project = Project.new()
	new_project.project_name = "Untitled"
	new_project.created_date = Time.get_unix_time_from_system()
	# Only the project that ends up open handshakes with the engine: every handshake re-inits
	# the engine and rotates its logs (#92).
	open_project(new_project, "", not load_initial)

	if load_initial:
		_load_initial_project(cli_path)
	if not Utils.is_test_mode():
		_start_update_check()


## Open the project the app starts with: `path` (from the command line) when given, otherwise the
## startup project. Built-in devices arrive from the engine after launch and project loading drops
## devices it doesn't know yet, so wait for them (bounded, in case the engine isn't running).
## The blank project isn't connected to the engine meanwhile; it is connected here if it stays open.
func _load_initial_project(path: String = "") -> void:
	var blank := project
	# The engine advertises its built-ins once it runs, so start it (or attach) first.
	while not AudioEngineOSC._is_ready:
		await get_tree().process_frame
	await EngineProcess.ensure_running()
	var registry: DeviceRegistry = AssetService.device_registry
	var deadline := Time.get_ticks_msec() + STARTUP_DEVICES_TIMEOUT_MS
	while not registry.builtins_complete and Time.get_ticks_msec() < deadline:
		await get_tree().process_frame
	if project != blank:
		return  # the user opened another project meanwhile; it connected itself
	var loaded := false
	if not is_modified:
		if not path.is_empty():
			loaded = load_project(path)
		elif Sonara.has_startup_project():
			loaded = load_project(Sonara.get_startup_project_path())
	if not loaded and project == blank:
		_connect_project_to_engine()


## Check GitHub for a newer release in the background (release-channel builds only).
func _start_update_check() -> void:
	var checker := UpdateChecker.new()
	checker.name = "UpdateChecker"
	add_child(checker)
	checker.check_if_due()


## Show an error/message in the shared PopupMessage window. `actions` entries are
## {"text": String, "callback": Callable} and appear before Copy/Close.
func show_error(title: String, body: String, actions: Array = []) -> void:
	if popup_message:
		popup_message.show_message(title, body, actions)


func _connect_ui_signals():
	# Transport controls
	play_button.toggled.connect(_on_play_toggled)
	stop_button.pressed.connect(_on_stop_pressed)
	_setup_transport_buttons()
	
	# View buttons: one ButtonGroup so exactly one stays pressed
	var view_group := ButtonGroup.new()
	for button in [arrange_button, mix_button, edit_button]:
		button.button_group = view_group
	arrange_button.pressed.connect(set_view.bind(View.ARRANGER))
	mix_button.pressed.connect(set_view.bind(View.MIXER))
	edit_button.pressed.connect(set_view.bind(View.EDITOR))
	_style_view_buttons()

	# Tempo/time signature
	tempo_spinbox.value_changed.connect(_on_tempo_changed)
	time_signature_edit.text_submitted.connect(_on_time_signature_changed)
	scale_picker.scale_picked.connect(set_project_scale)
	scale_picker.detect_source = _detect_project_key
	
	# Arranger selection changes
	arranger.clips_selected.connect(_on_arranger_clips_selected)
	project_closed.connect(func() -> void: inspector_panel.set_selection([]))

	# Clip editor (MIDI editor) track-mode track list selection
	clip_editor.track_mode_track_selected.connect(_on_clip_editor_track_mode_track_selected)

	# Mixer
	mixer.channel_focused.connect(_on_mixer_channel_focused)

	# Track <-> channel selection sync
	(arranger.track_list as TrackList).selection_changed.connect(_on_track_list_selection_changed)
	(arranger.track_list as TrackList).track_double_clicked.connect(open_device_lane_for_track)
	mixer.selection_changed.connect(_on_mixer_selection_changed)

	if Settings:
		Settings.setting_changed.connect(_on_setting_changed)
	

## Mirror arranger track selection onto the mixer.
func _on_track_list_selection_changed(tracks: Array[Track], active: Track) -> void:
	if _syncing_selection:
		return
	_syncing_selection = true
	var mapped := SelectionSync.channels_for_tracks(project, tracks, active)
	mixer.set_selection_silent(mapped["channels"], mapped["focused"])
	_syncing_selection = false
	channel_selection_synced.emit(mixer.selection)


## Mirror mixer channel selection onto the arranger (and DeviceLane / record-arm through it).
func _on_mixer_selection_changed(channels: Array[Channel]) -> void:
	if _syncing_selection:
		return
	_syncing_selection = true
	var active_channel: Channel = channels.back() if not channels.is_empty() else null
	var mapped := SelectionSync.tracks_for_channels(project, channels, active_channel)
	(arranger.track_list as TrackList).set_selection_silent(mapped["tracks"], mapped["active"])
	if mapped["active"]:
		set_track_selection(mapped["tracks"], mapped["active"], false)
		_apply_record_arm(mapped["active"], "mixer/record_arm_follows_channel_selection")
	_syncing_selection = false
	channel_selection_synced.emit(mixer.selection)


## Select `channels` as the mixer and arranger selection (the Stage view picked them). `focused`
## becomes the focused channel.
func apply_channel_selection(channels: Array[Channel], focused: Channel) -> void:
	if _syncing_selection or mixer == null:
		return
	mixer.set_selection_silent(channels, focused)
	_on_mixer_selection_changed(channels)
	if focused:
		focus_channel(focused)


func _on_mixer_channel_focused(channel : Channel):
	focus_channel(channel)


func focus_channel(channel: Channel) -> void:
	"""Public API to focus a channel and notify listeners (e.g., DeviceLane)."""
	if focused_channel != channel:
		focused_channel = channel
		channel_focused.emit(channel)


## A removed channel can't stay focused (undoing the delete doesn't restore focus).
func _on_project_channel_removed(channel: Channel) -> void:
	if focused_channel == channel:
		focus_channel(null)


## Set arranger track selection. The last selected track is active and drives DeviceLane.
func set_track_selection(tracks: Array[Track], active: Track, apply_record_arm: bool = true) -> void:
	selected_tracks.clear()
	for t in tracks:
		if t and not selected_tracks.has(t):
			selected_tracks.append(t)
	tracks_selected.emit(selected_tracks)
	focus_track(active, apply_record_arm)


## Focus the active track, bind DeviceLane to its channel, and optionally follow record-arm.
func focus_track(track: Track, apply_record_arm: bool = true) -> void:
	var changed := focused_track != track
	if changed:
		focused_track = track
		track_focused.emit(track)
	if apply_record_arm:
		_apply_record_arm_follows_active()
	if track == null or project == null:
		return
	if track.default_channel_id < 0:
		return
	var ch := project.get_channel_by_id(track.default_channel_id)
	if ch:
		focus_channel(ch)


## Record-arm only `track` when the given follow setting is on, disarming the
## other tracks that can hold clips. A group is resolved first through the group
## options (RecordArmPolicy): it arms itself or one of its valid children. Folders
## and other tracks without clips keep their arm state.
func _apply_record_arm(track: Track, key: String) -> void:
	if Settings == null:
		return
	if not Settings.get_value(key):
		return
	if project == null or track == null:
		return
	if track.is_group():
		var target := RecordArmPolicy.resolve(project, track, Settings.get_value(
			RecordArmPolicy.KEY_WITH_TARGETS if RecordArmPolicy.has_targets(project, track)
			else RecordArmPolicy.KEY_WITHOUT_TARGETS))
		for t in project.tracks:
			if t.has_clips():
				t.set_armed(t == target)
		return
	if not track.has_clips():
		return
	for t in project.tracks:
		if t.has_clips() and not t.is_group():
			t.set_armed(t == track)
		elif t.is_group() and t.armed:
			t.set_armed(false)


## Record-arm only the active track when the follow-active setting is on.
func _apply_record_arm_follows_active() -> void:
	_apply_record_arm(focused_track, "arranger/record_arm_follows_active_track")


## React to live setting changes, applying record-arm follow immediately when enabled.
func _on_setting_changed(key: String, value) -> void:
	if key == "arranger/record_arm_follows_active_track":
		_apply_record_arm_follows_active()
	elif key == "arranger/record_arm_follows_midi_editor_track":
		# Turning the setting on arms the track the MIDI editor has selected right now.
		if value and clip_editor and clip_editor.midi_editor and clip_editor.midi_editor.focus_track:
			_apply_record_arm(clip_editor.midi_editor.focus_track, key)


func _connect_audio_engine_signals():
	"""Connect to audio engine OSC signals."""
	if AudioEngineOSC:
		# Listen for transport updates
		AudioEngineOSC.listen("/status/playhead", _on_playhead_received)
		AudioEngineOSC.listen("/status/playing", _on_playing_received)
		AudioEngineOSC.engine_connected.connect(_on_audio_engine_connected)
		AudioEngineOSC.engine_info_received.connect(_on_engine_info_received)
		logger.info("[Editor] Connected to audio engine OSC signals")
	# The engine couldn't use the saved audio settings (device missing, rate unsupported).
	AudioConfig.notice_raised.connect(_on_audio_notice)


## Warn when the engine speaks another OSC protocol than this UI. Stays connected (REQ-006).
func _on_engine_info_received(version: String, _commit: String, protocol: int) -> void:
	var text := protocol_mismatch_text(version, protocol)
	if text.is_empty():
		return
	logger.warn(text)
	show_error("Engine version mismatch", text)


## The warning for an engine on `engine_protocol`, or "" when it matches this UI's protocol.
static func protocol_mismatch_text(engine_version: String, engine_protocol: int) -> String:
	if engine_protocol == BuildInfo.PROTOCOL:
		return ""
	return ("This Sonara UI is version %s (protocol %d), but the engine is version %s (protocol %d). "
			+ "They may not work together. Install matching versions of both.") % [
			BuildInfo.version(), BuildInfo.PROTOCOL, engine_version, engine_protocol]


func _on_audio_notice(text: String) -> void:
	show_error("Audio output", text + "\n\nChange it in Settings › Audio › Output.")

func _unhandled_input(event: InputEvent) -> void:
	"""Handle input actions."""
	if Hotkeys.pressed(event, "edit_undo"):
		undo()
		accept_event()
		return
	if Hotkeys.pressed(event, "edit_redo"):
		redo()
		accept_event()
		return

	if _handle_transport_hotkey(event):
		accept_event()
		return
	if Hotkeys.pressed(event, "switch_extra_view"):
		switch_extra_view()
		accept_event()
	elif Hotkeys.pressed(event, "switch_view"):
		switch_view()
		accept_event()

	if Hotkeys.pressed(event, "toggle_device_lane"):
		toggle_device_lane()
		accept_event()
	elif Hotkeys.pressed(event, "toggle_assistant"):
		toggle_assistant()
		accept_event()
	elif Hotkeys.pressed(event, "toggle_left_dock"):
		dock_host.toggle_dock_shown("left")
		accept_event()
	elif Hotkeys.pressed(event, "toggle_right_dock"):
		dock_host.toggle_dock_shown("right")
		accept_event()
	elif Hotkeys.pressed(event, "toggle_device_frame"):
		toggle_device_frame()
		accept_event()

	if _handle_visibility_hotkey(event):
		accept_event()


## Preset indices combined by the modifier-held group toggle; cleared when the chord's modifier is released.
var _vis_groups_shown: Array[int] = []
## Keycodes of the modifiers held when the combination started (Ctrl, Shift, Alt, Meta).
var _vis_group_modifiers: Array[int] = []


func _held_modifier_keys(key: InputEventKey) -> Array[int]:
	var out: Array[int] = []
	if key.ctrl_pressed:
		out.append(KEY_CTRL)
	if key.shift_pressed:
		out.append(KEY_SHIFT)
	if key.alt_pressed:
		out.append(KEY_ALT)
	if key.meta_pressed:
		out.append(KEY_META)
	return out


## Spec 065: the hotkey actions `run_visibility_action` takes, shared with the menus.
const VISIBILITY_ACTIONS: Array[String] = [
	"visibility_show_all", "visibility_restore_previous", "visibility_show_content",
	"visibility_show_content_range", "visibility_show_content_playhead", "visibility_hide_empty",
]
const VISIBILITY_MESSAGE_SECONDS := 4.0

var _visibility_message_timer: Timer


## Run one of VISIBILITY_ACTIONS on the open project. Hotkeys, the View menu and the ruler menu all
## come through here.
func run_visibility_action(id: String) -> void:
	if project == null:
		return
	match id:
		"visibility_show_all":
			TrackVisibility.show_all(project)
		"visibility_restore_previous":
			TrackVisibility.restore_previous(project)
		"visibility_show_content":
			if not TrackVisibility.show_only_with_content(project):
				_show_visibility_message("No tracks to show: no enabled track has clips")
		"visibility_show_content_range":
			if not has_loop_selection():
				_show_visibility_message("Select a time range first (Ctrl+drag on the ruler)")
				return
			var r := get_time_range()
			if not TrackVisibility.show_only_with_content_in(project, r.start, r.end):
				_show_visibility_message("No tracks to show: no enabled track has clips in the selected range")
		"visibility_show_content_playhead":
			if not TrackVisibility.show_only_with_content_at(project, playhead_ticks):
				_show_visibility_message("No tracks to show: no enabled track has clips at the playhead")
		"visibility_hide_empty":
			if not TrackVisibility.hide_without_content(project):
				_show_visibility_message("Nothing hidden: no visible track has clips")


## Show `text` in the help bar for a few seconds. Logged too, because the bar can be turned off.
func _show_visibility_message(text: String) -> void:
	logger.info(text)
	if _visibility_message_timer == null:
		_visibility_message_timer = Timer.new()
		_visibility_message_timer.one_shot = true
		add_child(_visibility_message_timer)
		_visibility_message_timer.timeout.connect(
			func() -> void: Hotkeys.clear_hint(_visibility_message_timer))
	Hotkeys.show_hint(text, _visibility_message_timer)
	_visibility_message_timer.start(VISIBILITY_MESSAGE_SECONDS)


## Visibility preset hotkeys (spec 047). They call TrackVisibility directly, so they work while
## the Track List panel is hidden. Returns true when the event was consumed.
func _handle_visibility_hotkey(event: InputEvent) -> bool:
	if project == null or not event is InputEventKey:
		return false
	var key := event as InputEventKey
	if not key.pressed and _vis_groups_shown.size() > 0 and _vis_group_modifiers.has(key.keycode):
		_vis_groups_shown.clear()
		return false
	for id in VISIBILITY_ACTIONS:
		if Hotkeys.pressed(event, id):
			run_visibility_action(id)
			return true
	if Hotkeys.pressed(event, "visibility_preset_next"):
		TrackVisibility.step_preset(project, 1)
		return true
	if Hotkeys.pressed(event, "visibility_preset_previous"):
		TrackVisibility.step_preset(project, -1)
		return true
	for i in range(1, 10):
		if Hotkeys.pressed(event, "visibility_preset_%d" % i):
			# An index past the last preset does nothing.
			var modifiers := _held_modifier_keys(key)
			if Settings.get_value("behavior/visibility_group_toggle") and not modifiers.is_empty():
				if _vis_groups_shown.is_empty():
					_vis_group_modifiers = modifiers
				TrackVisibility.toggle_group(project, i - 1, _vis_groups_shown)
			else:
				TrackVisibility.apply_preset(project, i - 1)
			return true
	return false


# ============================================================================
# PROJECT MANAGEMENT
# ============================================================================
func open_project(p: Project, path: String = "", connect_engine: bool = true) -> void:
	"""Open a project and connect it to audio engine. `path` is the file it was loaded from.
	`connect_engine` false leaves connecting to the caller."""
	if project != null:
		close_project()

	project = p
	project_path = path
	is_modified = false
	history.clear()
	_bind_metronome()

	if not project.tempo_map.changed.is_connected(_update_transport_ui):
		project.tempo_map.changed.connect(_update_transport_ui)
	if not project.time_signature_map.changed.is_connected(_update_transport_ui):
		project.time_signature_map.changed.connect(_update_transport_ui)
	if not project.loop_changed.is_connected(_on_loop_changed):
		project.loop_changed.connect(_on_loop_changed)
	if not project.loop_follow_changed.is_connected(_on_loop_follow_changed):
		project.loop_follow_changed.connect(_on_loop_follow_changed)
	# Connected before project_opened so focus is cleared before the views react to a removal.
	if not project.channel_removed.is_connected(_on_project_channel_removed):
		project.channel_removed.connect(_on_project_channel_removed)

	# Update UI state
	_update_transport_ui()
	_update_loop_button()

	# Emit project opened/activated signals for UI
	project_opened.emit(project)
	project_activated.emit(project)

	# Connect to audio engine after ensuring AudioEngineOSC is ready
	if AudioEngineOSC and connect_engine:
		_connect_project_to_engine.call_deferred()

	logger.info("[Editor] Project opened: ", project.project_name)


func _connect_project_to_engine() -> void:
	"""Connect the project to the audio engine after OSC is ready."""
	# Wait for AudioEngineOSC to be fully initialized
	while not AudioEngineOSC._is_ready:
		await get_tree().process_frame

	# Attach to a running engine, or start one from the install folder (REQ-007, REQ-008).
	await EngineProcess.ensure_running()
	if project == null:
		return

	# Connect project to engine (Project handles clearing and initialization)
	project.connect_to_engine()

func close_project() -> void:
	"""Close the current project."""
	if project == null:
		return

	# TODO: Prompt to save if modified
	if is_modified:
		logger.warn("[Editor] Closing modified project without saving")

	# Device frames and plugin windows belong to the project's devices
	DeviceWindowManager.close_all()

	# Disconnect from audio engine
	project.disconnect_from_engine()
	if project.tempo_map.changed.is_connected(_update_transport_ui):
		project.tempo_map.changed.disconnect(_update_transport_ui)
	if project.time_signature_map.changed.is_connected(_update_transport_ui):
		project.time_signature_map.changed.disconnect(_update_transport_ui)
	if project.loop_changed.is_connected(_on_loop_changed):
		project.loop_changed.disconnect(_on_loop_changed)
	if project.loop_follow_changed.is_connected(_on_loop_follow_changed):
		project.loop_follow_changed.disconnect(_on_loop_follow_changed)
	if project.channel_removed.is_connected(_on_project_channel_removed):
		project.channel_removed.disconnect(_on_project_channel_removed)

	project = null
	project_path = ""
	is_modified = false
	_bind_metronome()
	playhead_ticks = 0
	_reset_playhead_interpolation(0)
	is_playing = false
	history.clear()
	focused_track = null
	selected_tracks.clear()
	# The closed project's channel must not stay focused into the next project.
	focus_channel(null)

	project_closed.emit()
	logger.info("[Editor] Project closed")

## Stores the open project as the startup project and keeps it open from there.
func save_startup_project() -> bool:
	Sonara._ensure_config_dir()
	return await save_project(Sonara.get_startup_project_path(), true)

func save_project(path: String = "", allow_startup: bool = false) -> bool:
	"""Save the current project to a file. The startup project is only written by save_startup_project()."""
	if project == null:
		push_error("[Editor] Cannot save: No project open")
		return false
	
	# Use provided path or existing path
	var save_path = path if path != "" else project_path
	
	if Sonara.is_startup_project_path(save_path) and not allow_startup:
		show_error("Startup project is protected",
			"This is the startup project and can't be overwritten. Use Save As to save a copy, or Save as Startup Project to replace it.")
		return false
	
	if save_path == "":
		push_error("[Editor] Cannot save: No file path specified")
		return false
	
	# CLAP plugins hold state the engine has to fetch first
	var saving := project
	await project.refresh_plugin_states()
	if project != saving:
		return false  # closed or replaced meanwhile; don't write another project to this path

	# Update modified date
	project.modified_date = Time.get_unix_time_from_system()
	
	# Serialize to JSON
	var json_data = project.to_json()
	var json_string = JSON.stringify(json_data, "\t")
	
	# Write to file
	var file = FileAccess.open(save_path, FileAccess.WRITE)
	if file == null:
		push_error("[Editor] Failed to open file for writing: ", save_path)
		show_error("Couldn't save project", "Failed to write %s (error %d)." % [save_path, FileAccess.get_open_error()])
		return false
	
	file.store_string(json_string)
	file.close()
	
	project_path = save_path
	is_modified = false
	history.mark_save_point()

	if not Sonara.is_startup_project_path(save_path):
		Sonara.add_recent_project(save_path)
	project_saved.emit(save_path)
	logger.info("[Editor] Project saved: ", save_path)
	return true

func load_project(path: String) -> bool:
	"""Load a project from a file."""
	var file = FileAccess.open(path, FileAccess.READ)
	if file == null:
		push_error("[Editor] Failed to open file for reading: ", path)
		return false
	
	var json_string = file.get_as_text()
	file.close()
	
	var json_data = JSON.parse_string(json_string)
	if json_data == null:
		push_error("[Editor] Failed to parse JSON from file: ", path)
		return false
	
	var loaded_project = Project.from_json(json_data)
	if loaded_project == null:
		push_error("[Editor] Failed to deserialize project from JSON")
		return false
	
	open_project(loaded_project, path)
	if not Sonara.is_startup_project_path(path):
		Sonara.add_recent_project(path)
	logger.info("[Editor] Project loaded: ", path)
	return true

## Exports the open project to a `.dawproject`. Shows the transfer report when it isn't empty and
## an error dialog on failure.
func export_dawproject(path: String) -> bool:
	if project == null:
		return false
	var result: Dictionary = await DawProjectExporter.new().export_project(project, path)
	if not result.ok:
		logger.error("[Editor] DAWproject export failed: ", result.error)
		transfer_report_dialog.show_error("Export failed", result.error)
		return false
	logger.info("[Editor] DAWproject exported: ", path)
	if not result.report.is_empty():
		transfer_report_dialog.show_report("Export report", result.report)
	return true


## Imports a `.dawproject` as a new unsaved project. On failure the open project is left alone
## and an error dialog is shown, except when `audio_dir_failed` is set: the caller then asks for
## another folder and calls again with `audio_dir`. Returns the importer's result dictionary.
func import_dawproject(path: String, audio_dir: String = "") -> Dictionary:
	var result: Dictionary = DawProjectImporter.new().import_file(path, audio_dir)
	if not result.ok:
		if not result.audio_dir_failed:
			logger.error("[Editor] DAWproject import failed: ", result.error)
			transfer_report_dialog.show_error("Import failed", result.error)
		return result
	var imported := Project.from_json(result.project_json)
	if imported == null:
		result.ok = false
		result.error = "The imported project could not be created"
		transfer_report_dialog.show_error("Import failed", result.error)
		return result
	open_project(imported, "")
	logger.info("[Editor] DAWproject imported: ", path)
	if not result.report.is_empty():
		transfer_report_dialog.show_report("Import report", result.report)
	return result

# Note: Track and Channel management now done via Project methods
# UI components should call project.create_track(), channel.set_volume(), etc.

# ============================================================================
# TRANSPORT CONTROL
# ============================================================================

func is_rendering() -> bool:
	return render_service != null and render_service.is_running


## Opens the export audio dialog for the open project.
## Open the export dialog. With `clip_instances` (Export clips… in the clip menu, spec 061) it opens
## in clip mode for them; otherwise in mix mode, with the arranger's selected clips available as
## the Selected clips source.
func show_export_audio_dialog(clip_instances: Array[ClipInstance] = []) -> void:
	if project == null:
		return
	var clip_mode := not clip_instances.is_empty()
	var clips: Array = clip_instances
	if not clip_mode and arranger and arranger.timeline:
		clips = arranger.timeline.get_selected_clip_instances()
	export_audio_dialog.open_for(project, render_service, get_time_range(), clips, clip_mode)


## The engine silences live output and ignores the transport during a render, so grey the controls.
func _on_render_running_changed(running: bool) -> void:
	play_button.disabled = running
	stop_button.disabled = running


func play() -> void:
	"""Start playback from current playhead position."""
	if is_playing or is_rendering():
		return

	# Send play command to audio engine (it will update our state)
	AudioEngineOSC.send("/transport/play", [])
	logger.info("[Editor] Play command sent to audio engine")


func pause() -> void:
	"""Pause playback (stops playing but keeps playhead position)."""
	if is_rendering():
		return
	# Send pause command to audio engine (it will update our state)
	AudioEngineOSC.send("/transport/pause", [])
	logger.info("[Editor] Pause command sent to audio engine")


## Move the playhead to the project's start position and play.
func play_from_start_position() -> void:
	if is_rendering():
		return
	set_playhead(project.start_position_ticks if project else 0)
	if is_playing:
		return
	play()


## Pause (if playing) and move the playhead to the start position.
func pause_to_start_position() -> void:
	if is_rendering():
		return
	if is_playing:
		pause()
	set_playhead(project.start_position_ticks if project else 0)


## Pause (if playing), reset the start position to bar 0 and move the playhead there.
func pause_to_origin() -> void:
	if is_rendering():
		return
	if is_playing:
		pause()
	if project:
		project.set_start_position(0)
	set_playhead(0)


## The Stop action. While playing it stops at the start position. While stopped each call goes
## one step further (see TransportCycle).
func stop_cycle() -> void:
	if is_rendering():
		return
	if is_playing:
		pause()
		set_playhead(project.start_position_ticks if project else 0)
		return
	if project == null:
		set_playhead(0)
		return
	var marker_starts: Array = project.markers.map(func(m: SongMarker): return m.start_ticks)
	var step := TransportCycle.next_step(playhead_ticks, project.start_position_ticks, marker_starts)
	if step.start != project.start_position_ticks:
		project.set_start_position(step.start)
	if step.playhead != playhead_ticks:
		set_playhead(step.playhead)


## Stop button and Ctrl+Space share this.
func stop() -> void:
	stop_cycle()


## Turn looping on or off. With no loop region yet, the arranger's time-range selection
## becomes the region. Without a usable selection looping stays off.
func toggle_loop() -> void:
	if project == null:
		return
	if project.loop_enabled:
		project.set_loop_enabled(false)
		return
	if not project.has_loop_region() and not _set_loop_from_selection():
		logger.info("[Editor] Loop: select a time range first (Ctrl+drag on the ruler)")
		_update_loop_button()
		return
	project.set_loop_enabled(true)


## True when the arranger has a time range with both a start and an end.
func has_loop_selection() -> bool:
	var r := get_time_range()
	return r.has and r.has_end and r.end > r.start


## Make the selected time range the loop region and turn looping on.
func loop_selected_region() -> void:
	if project == null or not _set_loop_from_selection():
		return
	project.set_loop_enabled(true)


## Copy the selected time range into the loop region. Returns false without a usable selection.
func _set_loop_from_selection() -> bool:
	if project == null or not has_loop_selection():
		return false
	var r := get_time_range()
	project.set_loop_region(r.start, r.end)
	return true


## Called whenever the arranger's time range changes: with the follow toggle on, the loop
## region tracks the selection. Loop on/off is never touched, and no selection leaves it alone.
func sync_loop_to_selection() -> void:
	if project and project.loop_follows_selection:
		_set_loop_from_selection()


## Run the transport action matching `event`. Returns true when one handled it.
func _handle_transport_hotkey(event: InputEvent) -> bool:
	if Hotkeys.pressed(event, "transport_pause") and is_playing:
		pause()
	elif Hotkeys.pressed(event, "transport_play") and not is_playing:
		play()
	elif Hotkeys.pressed(event, "transport_play_from_start"):
		play_from_start_position()
	elif Hotkeys.pressed(event, "transport_pause_to_start"):
		pause_to_start_position()
	elif Hotkeys.pressed(event, "transport_pause_to_origin"):
		pause_to_origin()
	elif Hotkeys.pressed(event, "transport_stop_cycle"):
		stop_cycle()
	elif Hotkeys.pressed(event, "transport_loop_toggle"):
		toggle_loop()
	elif Hotkeys.pressed(event, "transport_metronome_toggle"):
		toggle_metronome()
	else:
		return false
	return true


## `{has: bool, start: int, has_end: bool, end: int}` — the arranger's active time-range
## selection, so AI tools don't reach into the arranger directly. "No range" in test mode
## or when there's no arranger yet. See `test_time_range_override` for faking this in tests.
func get_time_range() -> Dictionary:
	if not test_time_range_override.is_empty():
		return test_time_range_override
	var none := {"has": false, "start": 0, "has_end": false, "end": 0}
	if Utils.is_test_mode() or arranger == null or arranger.timeline == null:
		return none
	var csm := arranger.timeline.clip_selection_manager
	if csm == null or not csm.has_range():
		return none
	return {"has": true, "start": csm.range_start_tick, "has_end": csm.range_has_end, "end": csm.range_end_tick}


func set_playhead(ticks: int) -> void:
	"""Set playhead position."""
	if is_rendering():
		return
	# Send seek command to audio engine
	AudioEngineOSC.send("/transport/seek", [ticks])
	# Update both local and engine playhead immediately to avoid desync
	playhead_ticks = ticks
	audio_engine_playhead = ticks
	_reset_playhead_interpolation(ticks)
	playhead_moved.emit(ticks)
	_update_transport_ui()


func set_tempo(new_tempo: float) -> void:
	"""Set project tempo."""
	if project == null:
		return

	var old_tempo := project.tempo
	var clamped = clamp(new_tempo, 20.0, 999.0)
	if is_equal_approx(old_tempo, clamped):
		return

	project.tempo = clamped

	# Sync to audio engine if connected
	if project.is_connected_to_engine():
		AudioEngineOSC.send("/transport/tempo", [project.tempo])

	# Record mergeable tempo edits (spinbox drag / typing)
	var cmd := PropertyCommand.new("Set Tempo", self, "", old_tempo, clamped)
	cmd.set_callable(func(v): _apply_tempo_silent(v)).set_mergeable(true)
	record_command(cmd)

	_update_transport_ui()
	tempo_changed.emit(project.tempo)


## Apply tempo without pushing history (used by undo/redo PropertyCommand).
func _apply_tempo_silent(new_tempo: float) -> void:
	if project == null:
		return
	project.tempo = clamp(new_tempo, 20.0, 999.0)
	if project.is_connected_to_engine():
		AudioEngineOSC.send("/transport/tempo", [project.tempo])
	_update_transport_ui()
	tempo_changed.emit(project.tempo)


func set_time_signature(numerator: int, denominator: int) -> void:
	"""Set project time signature."""
	if project == null:
		return

	var old_value := [project.time_numerator, project.time_denominator]
	var new_value := [numerator, denominator]
	if old_value == new_value:
		return

	_apply_time_signature_silent(new_value)

	var cmd := PropertyCommand.new("Set Time Signature", self, "", old_value, new_value)
	cmd.set_callable(func(v): _apply_time_signature_silent(v))
	record_command(cmd)


## Apply time signature without pushing history (used by undo/redo PropertyCommand).
func _apply_time_signature_silent(value: Array) -> void:
	if project == null:
		return
	var numerator: int = value[0]
	var denominator: int = value[1]

	project.time_numerator = numerator
	project.time_denominator = denominator

	# Sync to audio engine if connected
	if project.is_connected_to_engine():
		AudioEngineOSC.send("/transport/time_signature", [numerator, denominator])

	_mark_modified()
	_update_transport_ui()
	time_signature_changed.emit(numerator, denominator)


## Set the project scale (undoable). Goes to the engine as the base-key mask on /project/scale (spec 027); key changes ride /project/scale_map (spec 034).
## Detect in the transport scale picker (REQ-010): the key of the notes before the first key change.
func _detect_project_key() -> Dictionary:
	if project == null:
		return KeyDetector.detect_pairs([])
	return KeyDetector.detect_for_change(project, 0)


func set_project_scale(root: int, type_id: String) -> void:
	if project == null:
		return
	var old_value := [project.scale_root, project.scale_type]
	var new_value := [root, type_id]
	if old_value == new_value:
		return

	_apply_scale_silent(new_value)

	var cmd := PropertyCommand.new("Set Scale", self, "", old_value, new_value)
	cmd.set_callable(func(v): _apply_scale_silent(v))
	record_command(cmd)


## Apply the scale without pushing history (used by undo/redo PropertyCommand).
func _apply_scale_silent(value: Array) -> void:
	if project == null:
		return
	project.set_scale(value[0], value[1])
	_mark_modified()
	_update_transport_ui()


# ============================================================================
# VIEW MANAGEMENT
# ============================================================================

## Show `target` (ARRANGER, MIXER or EDITOR) in the Primary area. An attached device
## frame comes back when `target` is the view it belongs to, as in switch_view().
func set_view(target: View) -> void:
	var base := _view_before_device if current_view == View.DEVICE else current_view
	if target == base and (current_view != View.DEVICE or target == _frame_view):
		# Already showing it; re-sync the buttons in case the press toggled them.
		_update_view_buttons()
		return
	if attached_frame and _frame_view == target:
		_view_before_device = target
		current_view = View.DEVICE
	else:
		current_view = target
	_update_view_visibility()
	logger.info("[Editor] Switched to ", View.keys()[current_view], " view")


func switch_view() -> void:
	"""Toggle between arranger and mixer views."""
	var base := _view_before_device if current_view == View.DEVICE else current_view
	var target := View.MIXER if base == View.ARRANGER else View.ARRANGER
	if attached_frame and _frame_view == target:
		_view_before_device = target
		current_view = View.DEVICE
	else:
		current_view = target

	_update_view_visibility()
	logger.info("[Editor] Switched to ", View.keys()[current_view], " view")


func switch_extra_view() -> void:
	"""Toggle between aranger/mixer and Clip Editor"""
	if current_view == View.EDITOR:
		current_view = View.ARRANGER
	else:
		current_view = View.EDITOR
	
	_update_view_visibility()
	logger.info("[Editor] Switched to ", View.keys()[current_view], " view")


## Switch to the clip editor, which binds the current clip selection when shown.
func show_clip_editor() -> void:
	if current_view == View.EDITOR:
		return
	current_view = View.EDITOR
	_update_view_visibility()


## Put a device frame in the Primary area and show it (DeviceWindowManager.attach).
## The manager detaches any previous frame first (one attached frame, REQ-007).
func attach_frame(frame: DeviceFrame) -> void:
	attached_frame = frame
	if frame.get_parent():
		frame.get_parent().remove_child(frame)
	primary_panel.add_child(frame)
	show_attached_frame()


## Take the attached frame out of the Primary area and return to the view shown before it.
func detach_frame(frame: DeviceFrame) -> void:
	if frame != attached_frame:
		return
	attached_frame = null
	if frame.get_parent() == primary_panel:
		primary_panel.remove_child(frame)
	if current_view == View.DEVICE:
		current_view = _view_before_device
		_update_view_visibility()


## Switch the Primary area to the attached frame (REQ-006).
func show_attached_frame() -> void:
	if attached_frame == null or current_view == View.DEVICE:
		return
	_view_before_device = current_view
	_frame_view = current_view
	current_view = View.DEVICE
	_update_view_visibility()


## Show or hide the attached frame; it keeps its state while hidden (REQ-006).
func toggle_device_frame() -> void:
	if attached_frame == null:
		logger.info("[Editor] No device frame is attached")
		return
	if current_view == View.DEVICE:
		current_view = _view_before_device
		_update_view_visibility()
	else:
		show_attached_frame()


## Show or hide the AI Chat dock panel without affecting other docked panels.
func toggle_assistant() -> void:
	if dock_host == null:
		return
	dock_host.toggle_panel_visible("assistant")
	logger.info("[Editor] Assistant %s" % ("shown" if dock_host.is_panel_visible("assistant") else "hidden"))


## Ensure the AI Chat panel is visible in a side dock.
func show_assistant() -> void:
	if dock_host:
		dock_host.set_panel_visible("assistant", true)


func toggle_device_lane():
	if is_device_lane_open():
		close_device_lane()
	else:
		# show - fail if no channel is focused
		if focused_channel == null:
			logger.warn("[Editor] Cannot open device lane: no channel is focused")
			return
		device_lane.bind_to_channel(focused_channel)
		open_device_lane()


## Seconds the device lane takes to slide open or shut.
const DEVICE_LANE_SLIDE_DURATION := 0.3
## Dragging the center divider this far past the device lane closes it.
const DEVICE_LANE_DRAG_CLOSE_THRESHOLD := 48.0
var _device_lane_tween: Tween
## Where the device lane is headed: open, or shut (also while it slides shut).
var _device_lane_open := false


## Whether the device lane is open or opening.
func is_device_lane_open() -> bool:
	return _device_lane_open


## Slide the device lane open.
func open_device_lane(animate := true) -> void:
	if _device_lane_open:
		return
	_device_lane_open = true
	# The lane doesn't follow the focused channel while closed (DeviceLane._on_channel_focused).
	if focused_channel:
		device_lane.bind_to_channel(focused_channel)
	device_lane.show()
	_slide_device_lane(animate)


## Slide the device lane shut.
func close_device_lane(animate := true) -> void:
	if not _device_lane_open:
		return
	_device_lane_open = false
	_slide_device_lane(animate)


## Slide the Secondary panel toward `_device_lane_open`, from wherever it is now (so a toggle
## mid-slide turns it around). The panel doesn't expand, so its height is the reveal's.
func _slide_device_lane(animate: bool) -> void:
	if _device_lane_tween and _device_lane_tween.is_valid():
		_device_lane_tween.kill()
	var open_height := device_lane.get_combined_minimum_size().y
	var from := device_lane_reveal.size.y if seconday_panel.visible else 0.0
	var target := open_height if _device_lane_open else 0.0
	if not animate or not is_inside_tree():
		_finish_device_lane_slide()
		return
	seconday_panel.show()
	device_lane_reveal.content_height = open_height
	device_lane_reveal.reveal_height = from
	_device_lane_tween = create_tween().set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	_device_lane_tween.tween_property(device_lane_reveal, "reveal_height", target,
			DEVICE_LANE_SLIDE_DURATION)
	_device_lane_tween.finished.connect(_finish_device_lane_slide)


func _finish_device_lane_slide() -> void:
	_device_lane_tween = null
	device_lane_reveal.reveal_height = -1.0
	seconday_panel.visible = _device_lane_open
	device_lane.visible = _device_lane_open


## Open (never close) the Device Lane bound to `track`'s channel. Makes sure the track is the
## active selection and its channel focused first. A track without a channel does nothing.
func open_device_lane_for_track(track: Track) -> void:
	if track == null or project == null:
		return
	if focused_track != track:
		(arranger.track_list as TrackList).set_selection_silent([track] as Array[Track], track)
		set_track_selection([track] as Array[Track], track)
	var channel := project.get_channel_by_id(track.default_channel_id) if track.default_channel_id >= 0 else null
	if channel == null:
		logger.warn("[Editor] Cannot open device lane: track has no channel")
		return
	focus_channel(channel)
	device_lane.bind_to_channel(channel)
	open_device_lane()


# ============================================================================
# UI CALLBACKS
# ============================================================================

const PLAY_ICON := preload("res://assets/icons/play.svg")
const PAUSE_ICON := preload("res://assets/icons/pause.svg")
const LOOP_ICON := preload("res://assets/icons/repeat.svg")

const LOOP_FOLLOW_ICON := preload("res://assets/icons/link.svg")

var loop_button: Button
var loop_follow_button: Button


## Tooltips with the live hotkeys, the Loop toggle next to Stop, and the Play icon swap.
func _setup_transport_buttons() -> void:
	loop_button = Button.new()
	loop_button.name = "LoopButton"
	loop_button.toggle_mode = true
	loop_button.custom_minimum_size = Vector2(64, 0)
	loop_button.icon = LOOP_ICON
	loop_button.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
	loop_button.focus_mode = Control.FOCUS_NONE
	loop_button.theme_type_variation = &"LoopButton"
	stop_button.get_parent().add_child(loop_button)
	loop_button.toggled.connect(_on_loop_button_toggled)

	loop_follow_button = Button.new()
	loop_follow_button.name = "LoopFollowButton"
	loop_follow_button.toggle_mode = true
	loop_follow_button.custom_minimum_size = Vector2(40, 0)
	loop_follow_button.icon = LOOP_FOLLOW_ICON
	loop_follow_button.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
	loop_follow_button.focus_mode = Control.FOCUS_NONE
	loop_follow_button.theme_type_variation = &"LoopButton"
	stop_button.get_parent().add_child(loop_follow_button)
	loop_follow_button.toggled.connect(_on_loop_follow_toggled)
	# Loop stays next to Stop; the metronome buttons follow it.
	stop_button.get_parent().move_child(loop_button, stop_button.get_index() + 1)
	stop_button.get_parent().move_child(loop_follow_button, loop_button.get_index() + 1)
	_setup_metronome_controls()
	play_button.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_update_play_button()
	_update_button_tooltips()
	Hotkeys.bindings_changed.connect(func(_ids): _update_button_tooltips())


func _update_button_tooltips() -> void:
	play_button.tooltip_text = "Play / pause (%s)" % _chord_text("transport_play")
	stop_button.tooltip_text = "Stop: back to the start position; press again to step to the nearest marker, then bar 0 (%s)" % _chord_text("transport_stop_cycle")
	loop_button.tooltip_text = "Loop playback (%s). With no loop region, select a time range first." % _chord_text("transport_loop_toggle")
	metronome_toggle.tooltip_text = "Metronome (%s)" % _chord_text("transport_metronome_toggle")
	loop_follow_button.tooltip_text = "Loop region follows the selected time range (does not turn looping on or off)"


func _chord_text(action_id: String) -> String:
	var chords := Hotkeys.get_chords(action_id)
	return ", ".join(chords) if not chords.is_empty() else "unbound"


func _update_play_button() -> void:
	if play_button:
		play_button.icon = PAUSE_ICON if is_playing else PLAY_ICON
	_update_metronome_popup()


# --- Metronome (spec 053) -----------------------------------------------------------------------

## A press on the chevron while its popup is open closes the popup first (outside click), so the
## click arrives after it hid: this window treats that click as the "close".
const METRONOME_REOPEN_GUARD_MSEC := 250
var _metronome_popup_hidden_msec: int = -1000000
## The model the toggle and popup are bound to (the open project's).
var _metronome: Metronome = null


func _setup_metronome_controls() -> void:
	metronome_toggle.toggled.connect(_on_metronome_toggled)
	metronome_menu_button.pressed.connect(_on_metronome_menu_pressed)
	metronome_popup.popup_hide.connect(_on_metronome_popup_hidden)
	playhead_moved.connect(func(_ticks): _update_metronome_popup())
	Settings.setting_changed.connect(_on_metronome_setting_changed)
	_bind_metronome()


## Bind the toggle and popup to the open project's metronome (or the default one, with no project).
func _bind_metronome() -> void:
	_metronome = project.metronome if project else Metronome.new()
	metronome_popup.setup(_metronome)
	metronome_toggle.set_pressed_no_signal(_metronome.is_enabled())


## Flip the metronome on or off (the toggle button and the `transport_metronome_toggle` hotkey).
func toggle_metronome() -> void:
	if _metronome:
		_metronome.set_enabled(not _metronome.is_enabled())


func _on_metronome_toggled(pressed: bool) -> void:
	if _metronome and _metronome.is_enabled() != pressed:
		_metronome.set_enabled(pressed)


## The setting changed anywhere (the hotkey, the Settings dialog, another project): follow it.
func _on_metronome_setting_changed(key: String, value) -> void:
	if key == Metronome.KEY_ENABLED:
		metronome_toggle.set_pressed_no_signal(bool(value))


func _on_metronome_menu_pressed() -> void:
	var just_closed := Time.get_ticks_msec() - _metronome_popup_hidden_msec < METRONOME_REOPEN_GUARD_MSEC
	if metronome_popup.visible or just_closed:
		ContextMenuPopup.close(metronome_popup)
		metronome_menu_button.set_pressed_no_signal(false)
		return
	_update_metronome_popup()
	metronome_popup.popup_below(metronome_toggle)
	metronome_menu_button.set_pressed_no_signal(true)


func _on_metronome_popup_hidden() -> void:
	_metronome_popup_hidden_msec = Time.get_ticks_msec()
	metronome_menu_button.set_pressed_no_signal(false)


## Tell the popup where the playhead is (its signature, the step to highlight) while it is open.
func _update_metronome_popup() -> void:
	if project and metronome_popup and metronome_popup.visible:
		metronome_popup.follow_playhead(project, playhead_ticks, is_playing)


func _update_loop_button() -> void:
	if loop_button:
		loop_button.set_pressed_no_signal(project != null and project.loop_enabled)
	if loop_follow_button:
		loop_follow_button.set_pressed_no_signal(project != null and project.loop_follows_selection)


func _on_loop_follow_toggled(pressed: bool) -> void:
	if project:
		project.set_loop_follows_selection(pressed)
		sync_loop_to_selection()
	_update_loop_button()


func _on_loop_changed(_enabled: bool, _start: int, _end: int) -> void:
	_update_loop_button()


func _on_loop_follow_changed(_follows: bool) -> void:
	_update_loop_button()


func _on_loop_button_toggled(pressed: bool) -> void:
	if project and pressed != project.loop_enabled:
		toggle_loop()
	_update_loop_button()


func _on_play_toggled(pressed: bool) -> void:
	"""Play button toggled."""
	if pressed:
		play()
	else:
		pause()  # Use pause instead of stop to preserve playhead position

func _on_stop_pressed() -> void:
	"""Stop button pressed - the stop cycle."""
	stop_cycle()

func _on_tempo_changed(value: float) -> void:
	set_tempo(value)

func _on_time_signature_changed(text: String) -> void:
	# Parse "4/4" format
	var parts = text.split("/")
	if parts.size() == 2:
		var num = parts[0].to_int()
		var den = parts[1].to_int()
		if num > 0 and den > 0:
			set_time_signature(num, den)


func _on_arranger_clips_selected(clips: Array[ClipInstance], multi_track: bool) -> void:
	"""Handle clip selection from Arranger."""
	logger.info("[Editor] Clips selected: %d clips, multi_track=%s" % [clips.size(), multi_track])

	# Emit new multi-clip signal
	clips_selected.emit(clips, multi_track)
	inspector_panel.set_selection(clips)

	if not clips.is_empty() and _clip_selection_selects_tracks():
		var tracks: Array[Track] = []
		for c in clips:
			if c.track and not tracks.has(c.track):
				tracks.append(c.track)
		if not tracks.is_empty():
			_select_track_externally(tracks, clips.back().track)


## Whether an arranger clip selection should also select its tracks. A range select
## (Ctrl/Cmd drag) only does so when `selection/range_select_selects_tracks` is on.
func _clip_selection_selects_tracks() -> bool:
	if arranger and arranger.timeline and arranger.timeline.clip_selection_manager:
		return arranger.timeline.clip_selection_manager.clip_selection_selects_tracks()
	return Settings.get_value("selection/track_follows_clip_selection")


## Handle a track pick in the MIDI editor (track list, note pick, edit toggles).
func _on_clip_editor_track_mode_track_selected(track: Track) -> void:
	if track == null or not Settings:
		return
	if Settings.get_value("selection/track_follows_midi_editor_track"):
		_select_track_externally([track] as Array[Track], track)
	if Settings.get_value("arranger/record_arm_follows_midi_editor_track"):
		_apply_record_arm(track, "arranger/record_arm_follows_midi_editor_track")


## Apply a track selection that originated outside the arranger track headers (clip selection,
## MIDI editor track selection), keeping TrackList's visuals and Editor's selection state in sync
## without record-arming the track (mirrors _on_mixer_selection_changed).
func _select_track_externally(tracks: Array[Track], active: Track) -> void:
	if _syncing_selection:
		return
	_syncing_selection = true
	(arranger.track_list as TrackList).set_selection_silent(tracks, active)
	set_track_selection(tracks, active, false)
	_syncing_selection = false


## Select `tracks` from outside the arranger (the Track List panel): updates the arranger headers,
## the mixer strips and the editor's selection state, without record-arming the track.
func select_tracks(tracks: Array[Track], active: Track) -> void:
	if _syncing_selection:
		return
	_syncing_selection = true
	(arranger.track_list as TrackList).set_selection_silent(tracks, active)
	var mapped := SelectionSync.channels_for_tracks(project, tracks, active)
	mixer.set_selection_silent(mapped["channels"], mapped["focused"])
	set_track_selection(tracks, active, false)
	_syncing_selection = false


## Scroll `track` into view in the active view: its header in the arranger, its strip in the mixer.
## Nothing scrolls when the track isn't listed there.
func reveal_track(track: Track) -> void:
	if track == null or project == null:
		return
	if current_view == View.ARRANGER:
		(arranger.track_list as TrackList).reveal_track(track)
	elif current_view == View.MIXER:
		mixer.reveal_channel(project.get_track_mixer_channel(track))


# ============================================================================
# INTERNAL HELPERS
# ============================================================================

func _mark_modified() -> void:
	"""Mark project as modified."""
	if not is_modified:
		is_modified = true
		project_modified.emit()


## Run command.do() and push onto the undo stack; marks the project dirty.
func execute_command(cmd: Command) -> void:
	if cmd == null:
		return
	history.execute(cmd)
	_sync_modified_from_history()


## Push an already-applied gesture onto the undo stack; marks the project dirty.
func record_command(cmd: Command) -> void:
	if cmd == null:
		return
	history.record(cmd)
	_sync_modified_from_history()


## Undo the last document command.
func undo() -> bool:
	if not history.can_undo():
		return false
	var ok := history.undo()
	_sync_modified_from_history()
	return ok


## Redo the last undone document command.
func redo() -> bool:
	if not history.can_redo():
		return false
	var ok := history.redo()
	_sync_modified_from_history()
	return ok


## Keep is_modified in sync with the history save point. Runs on every history change (see _init),
## which covers steps that don't pass through the functions above, such as CommandHistory.end_macro();
## those functions call it too, because a command added to an open macro changes no stack.
func _sync_modified_from_history() -> void:
	if history.is_at_save_point():
		is_modified = false
	else:
		_mark_modified()


func _update_transport_ui() -> void:
	"""Update transport UI elements."""
	if project == null:
		return
	
	# Update tempo
	if tempo_spinbox:
		# With tempo automation the field shows the tempo at the playhead and is read-only
		var automated := not project.tempo_map.is_empty()
		tempo_spinbox.set_value_no_signal(
			project.tempo_map.get_bpm_at_tick(playhead_ticks, project.tempo) if automated else project.tempo)
		tempo_spinbox.editable = not automated
	
	# Update time signature
	if time_signature_edit:
		time_signature_edit.text = "%d/%d" % [project.time_numerator, project.time_denominator]
	if scale_picker:
		scale_picker.set_scale_display(project.scale_root, project.scale_type)
	
	# Update position display
	if transport_position_label and project:
		var bbt = project.time_signature_map.bbt_at_tick(playhead_ticks, project.time_numerator, project.time_denominator, project.ppq)
		transport_position_label.text = "%d.%d.%d.%03d" % [bbt.bar, bbt.beat, bbt.sixteenth, bbt.tick]
	
	# Update time display
	if transport_time_label and project:
		var seconds = ticks_to_seconds(playhead_ticks)
		var minutes = int(seconds / 60)
		var secs = int(seconds) % 60
		var ms = int((seconds - int(seconds)) * 1000)
		transport_time_label.text = "%02d:%02d.%03d" % [minutes, secs, ms]

func ticks_to_seconds(ticks: int) -> float:
	"""Convert ticks to seconds."""
	if project == null:
		return 0.0
	
	return project.tempo_map.seconds_at_tick(ticks, project.tempo, project.ppq)


## Highlight the button for the current view (the device frame counts as the view it replaced).
func _update_view_buttons() -> void:
	var base := _view_before_device if current_view == View.DEVICE else current_view
	arrange_button.set_pressed_no_signal(base == View.ARRANGER)
	mix_button.set_pressed_no_signal(base == View.MIXER)
	edit_button.set_pressed_no_signal(base == View.EDITOR)


func _update_view_visibility() -> void:
	"""Update visibility of arranger and mixer based on current view."""
	arranger.visible = (current_view == View.ARRANGER)
	mixer.visible = (current_view == View.MIXER)
	clip_editor.visible = (current_view == View.EDITOR)
	if attached_frame:
		attached_frame.visible = (current_view == View.DEVICE)
	_update_view_buttons()
	view_changed.emit(current_view)

	if clip_editor.visible:
		clip_editor.call_deferred("grab_focus")
	elif arranger.visible:
		arranger.call_deferred("grab_focus")
	elif mixer.visible:
		mixer.call_deferred("grab_focus")


func _process(delta: float) -> void:
	"""Advance the visual playhead smoothly between engine updates."""
	if not is_playing or project == null:
		return

	# Free-run at tempo rate. `_playhead_precise` is a float, so no fractional ticks are
	# lost per frame the way integer truncation used to lose them.
	var bpm := project.tempo_map.get_bpm_at_tick(_playhead_precise, project.tempo)
	var ticks_per_second := (bpm * project.ppq) / 60.0
	_playhead_precise += ticks_per_second * delta

	# Bleed off whatever phase error the last engine update reported, spread over time
	# rather than applied in one frame.
	if not is_zero_approx(_playhead_error):
		var step: float = _playhead_error * clampf(PLAYHEAD_CORRECTION_RATE * delta, 0.0, 1.0)
		_playhead_precise += step
		_playhead_error -= step

	var ticks := int(_playhead_precise)
	if ticks == playhead_ticks:
		return
	playhead_ticks = ticks
	playhead_moved.emit(playhead_ticks)
	_update_transport_ui()


## Snap the visual playhead to `ticks`, discarding any in-flight phase correction.
## Used for seeks, stops and loop wraps, where interpolating would be wrong.
func _reset_playhead_interpolation(ticks: int) -> void:
	_playhead_precise = float(ticks)
	_playhead_error = 0.0


# ============================================================================
# AUDIO ENGINE CALLBACKS
# ============================================================================

func _on_audio_engine_connected() -> void:
	"""Called when audio engine connection is established."""
	logger.info("[Editor] Audio engine connected (project connection state: %s)" % (
		"CONNECTED" if project and project.is_connected_to_engine() else 
		"CONNECTING" if project and project.get_connection_state() == Project.ConnectionState.CONNECTING else
		"DISCONNECTED"
	))


func _on_playhead_received(values) -> void:
	"""Called when audio engine sends playhead update."""
	# AudioEngineOSC normalizes all values to Array, so extract first element
	var tick_value = 0
	if values is Array and values.size() > 0:
		tick_value = values[0]
	else:
		logger.warn("[Editor] Unexpected playhead format: ", values)
		return

	audio_engine_playhead = tick_value

	# Reset to 0 (stop), or any update while stopped: _process() is disabled, so apply it
	# directly and re-seed the interpolator.
	if tick_value == 0 or not is_playing:
		_reset_playhead_interpolation(tick_value)
		playhead_ticks = tick_value
		playhead_moved.emit(playhead_ticks)
		_update_transport_ui()
		return

	# Playing: record how far the free-running clock has drifted from the engine.
	# _process() applies the correction gradually; a large disagreement (seek, loop wrap,
	# tempo change) snaps instead.
	var error := float(tick_value) - _playhead_precise
	var snap_threshold := float(project.ppq) * PLAYHEAD_SNAP_BEAT_FRACTION if project else 240.0
	if absf(error) > snap_threshold:
		_reset_playhead_interpolation(tick_value)
	else:
		_playhead_error = error


func _on_playing_received(values) -> void:
	"""Called when audio engine playing state changes."""
	# AudioEngineOSC normalizes all values to Array, so extract first element
	var playing_value = values[0] if values is Array and values.size() > 0 else values
	var playing = (playing_value != 0)
	
	if is_playing != playing:
		is_playing = playing

		# Update UI
		if play_button:
			play_button.set_pressed_no_signal(playing)
			_update_play_button()

		# Emit signals
		if playing:
			# Seed the interpolator from the current position before _process() takes over.
			_reset_playhead_interpolation(playhead_ticks)
			playback_started.emit()
			set_process(true)
			logger.info("[Editor] Playback started (from engine)")
		else:
			playback_stopped.emit()
			set_process(false)
			logger.info("[Editor] Playback stopped (from engine)")


# ============================================================================
# APP LIFECYCLE
# ============================================================================

func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		request_quit()
	elif what == NOTIFICATION_THEME_CHANGED and is_node_ready():
		_style_view_buttons()


## Fill the active Arrange / Mix / Edit button with the theme's primary accent.
func _style_view_buttons() -> void:
	var fill := StyleBoxFlat.new()
	fill.bg_color = UiColors.role(&"accent_primary")
	fill.set_corner_radius_all(3)
	fill.set_content_margin_all(4)
	var none := StyleBoxEmpty.new()
	none.set_content_margin_all(4)
	for button in [arrange_button, mix_button, edit_button]:
		# `flat` suppresses the background in every state, so draw the inactive look ourselves.
		button.flat = false
		for state in ["normal", "hover", "focus"]:
			button.add_theme_stylebox_override(state, none)
		for state in ["pressed", "hover_pressed"]:
			button.add_theme_stylebox_override(state, fill)
		for state in ["font_pressed_color", "font_hover_pressed_color"]:
			button.add_theme_color_override(state, Color.WHITE)


## Show or hide the bottom bar (view buttons + info text).
func toggle_info_panel() -> void:
	bottom.visible = not bottom.visible


var _quit_requested := false

## Quit entry point for every close path (window button, Quit menu item, WM close request).
## Asks Save / Save As / Cancel first when the project has unsaved changes.
func request_quit() -> void:
	if _quit_requested:
		return
	_quit_requested = true
	var proceed := await _confirm_quit()
	_quit_requested = false
	if proceed:
		quit()


func _confirm_quit() -> bool:
	if not QuitGuard.needs_prompt(project != null, is_modified):
		return true
	if Utils.is_test_mode():
		return false
	if _quit_prompt == null:
		_quit_prompt = QuitPromptDialog.new()
		add_child(_quit_prompt)
	while true:
		var choice: int = await _quit_prompt.ask()
		if choice == QuitGuard.Choice.CANCEL:
			return false
		var has_path := not project_path.is_empty() and not Sonara.is_startup_project_path(project_path)
		var outcome: int = await QuitGuard.resolve(choice, has_path,
				func() -> bool: return await save_project(),
				_save_as_interactive)
		if outcome == QuitGuard.Outcome.QUIT:
			return true
		if outcome == QuitGuard.Outcome.STAY:
			return false
	return false


var _quit_prompt: QuitPromptDialog

## Runs the Save As file dialog (owned by MainMenu) and reports how it ended.
func _save_as_interactive() -> int:
	return await main_menu.save_as_for_quit()


func quit() -> void:
	"""Stop playback, close project, then quit the application."""
	if _window_geometry:
		_window_geometry.save_now()
	# Ensure playback is stopped
	if is_playing:
		stop()

	# Close any active project
	close_project()

	# Stop the engine this UI started (a no-op for one it attached to), then exit.
	await EngineProcess.stop()
	get_tree().quit()
