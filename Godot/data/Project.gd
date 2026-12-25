class_name Project extends RefCounted

static var logger := Log.make("Project")

# ============================================================================
# ENUMS
# ============================================================================

enum ConnectionState {
	DISCONNECTED,
	CONNECTING,
	CONNECTED
}

# ============================================================================
# SIGNALS
# ============================================================================

signal track_added(track: Track)
signal track_removed(track: Track)
signal channel_added(channel: Channel)
signal channel_removed(channel: Channel)
signal clip_added(clip: Clip)
signal clip_removed(clip_id: String)
signal start_position_changed(ticks: int)
## Loop region or on/off changed. `start`/`end` are 0/0 while there is no region.
signal loop_changed(enabled: bool, start: int, end: int)
## The "loop follows the selected region" toggle changed.
signal loop_follow_changed(follows: bool)
signal marker_added(marker: SongMarker)
signal marker_removed(marker: SongMarker)
signal connection_state_changed(state: ConnectionState)
## The engine never answered the connect handshake (after all retries). The state is back to
## DISCONNECTED when this fires.
signal connection_failed(reason: String)
## Fired once after a batched parent/order change so TrackList and Timeline can rebuild together.
signal tracks_layout_changed
## Root channel `order` values were reassigned to follow the arranger's track order.
signal channel_order_synced
## An arranger_view flag changed (see set_arranger_view).
signal arranger_view_changed(key: String, value: bool)
## A track or channel changed its hidden/enabled state (issue 70); views re-filter.
signal item_visibility_changed
## A bus turned its send knobs on or off for other channels (issue 88).
signal sends_visibility_changed(bus: Channel)
## A mixer_view flag changed (see set_mixer_view).
signal mixer_view_changed(key: String, value: bool)
## The project scale changed (see set_scale).
signal scale_changed(root: int, type_id: String)
## A clip_editor_view flag changed (see set_clip_editor_view).
signal clip_editor_view_changed(key: String, value: bool)

## The set of clips with more than one instance may have changed (an instance was added, removed
## or retargeted). Emitted at most once per frame, so views redraw once after a batch edit.
signal instance_counts_changed

# ============================================================================
# PROPERTIES
# ============================================================================

# Time and tempo
## Project file format. 2 = note values stored as normalized `vel` / `rel` (spec 019).
const FORMAT_VERSION := 3
## Format version this project was loaded from (1 when the file had none).
var format_version: int = FORMAT_VERSION

var tempo: float = 120.0
var time_numerator: int = 4
var time_denominator: int = 4
var ppq: int = 960  # Pulses per quarter note
var sample_rate: int = 48000
var start_position_ticks: int = 0  # Playback start position
## Loop playback region [start, end) in ticks. No region while end <= start.
var loop_enabled: bool = false
var loop_start_ticks: int = 0
var loop_end_ticks: int = 0
## While on, the arranger's selected time range becomes the loop region. Never changes loop_enabled.
var loop_follows_selection: bool = false

# Project data
var channels: Array[Channel] = []

## The project's one virtual stage (spec 051). Always present; it is saved, and sent to the
## engine, only once the project uses it (see `uses_stage`).
var stage: VirtualStage = VirtualStage.new()

## The metronome's patterns (spec 053). Sound and on/off are user settings, not project data.
var metronome: Metronome = Metronome.new()
var tracks: Array[Track] = []
var clips: Dictionary[String, Clip] = {}  # String (clip_id) → Clip (global clip pool)
var markers: Array[SongMarker] = []
## Arranger header lane visibility (view state, saved with the project but not undoable).
var ruler_lanes: Dictionary = {"beats": true, "time": true, "markers": true, "tempo": false, "time_signature": false, "key": false}
## Time signature changes after the base `time_numerator` / `time_denominator`. Empty means the
## base signature holds throughout.
var time_signature_map: TimeSignatureMap = TimeSignatureMap.new():
	set(map):
		if time_signature_map != null and time_signature_map.changed.is_connected(_sync_time_signature_map_to_engine):
			time_signature_map.changed.disconnect(_sync_time_signature_map_to_engine)
		time_signature_map = map
		if time_signature_map != null:
			time_signature_map.changed.connect(_sync_time_signature_map_to_engine)
		_sync_time_signature_map_to_engine()
## Key changes after the base `scale_root` / `scale_type` (spec 034). Empty means the base key
## holds throughout. Tick-anchored: the engine resolves the mask per note-on.
var key_change_map: KeyChangeMap = KeyChangeMap.new():
	set(map):
		if key_change_map != null and key_change_map.changed.is_connected(_sync_key_change_map_to_engine):
			key_change_map.changed.disconnect(_sync_key_change_map_to_engine)
		key_change_map = map
		if key_change_map != null:
			key_change_map.changed.connect(_sync_key_change_map_to_engine)
		_sync_key_change_map_to_engine()
## Tempo automation. Empty means the static `tempo` applies.
## Spec 047: named visibility presets (which tracks are hidden). Saved with the project.
var visibility_presets: VisibilityPresets = VisibilityPresets.new()

## Spec 065: what Restore Previous Visibility goes back to. Not saved.
## {} or {hidden: Array[int], preset_index: int, preset_name: String}
var previous_visibility: Dictionary = {}
## Hidden IDs left by the last focus action, or null. See TrackVisibility._remember.
var focus_visibility: Variant = null

var tempo_map: TempoMap = TempoMap.new():
	set(map):
		if tempo_map != null and tempo_map.changed.is_connected(_sync_tempo_map_to_engine):
			tempo_map.changed.disconnect(_sync_tempo_map_to_engine)
		tempo_map = map
		if tempo_map != null:
			tempo_map.changed.connect(_sync_tempo_map_to_engine)
		_sync_tempo_map_to_engine()
## Arranger track list display toggles (view state, saved with the project but not undoable):
## "automation" shows automation lanes and the header automation buttons, "routing" the header
## IO button, "automation_follows_clips" makes a clip move drag the lane points under it (REQ-025).
var arranger_view: Dictionary = {
	"automation": true, "routing": true, "automation_follows_clips": false,
	"show_hidden": false, "show_disabled": false,
}

## Mixer toggles saved with the project: bring back hidden and disabled strips (issue 70).
var mixer_view: Dictionary = {"show_hidden": false, "show_disabled": false}

## Project scale (spec 026): root pitch class 0..11 (0 = C) and a MusicalScale type id.
## Saved with the project; the engine only gets its pitch-class mask (`/project/scale`, spec 027) so
## Transpose can follow it. "none" means no scale.
var scale_root: int = 0
var scale_type: String = "none"

## Clip editor toggles saved with the project (view state, not undoable): "fold_to_scale" hides
## out-of-scale rows, "scale_snap" keeps edited notes on in-scale pitches. Both off by default.
var clip_editor_view: Dictionary = {"fold_to_scale": false, "scale_snap": false}

var next_marker_id: int = 1

# Async clip load tracking
var _clip_request_lookup: Dictionary = {}  # clip_id -> req_id
var _request_clip_lookup: Dictionary = {}  # req_id -> clip_id
var _placeholder_commands: Dictionary = {}  # clip_id -> Array[ClipInstanceCreateCommand] awaiting the decoded length
## Groups of clips dropped together (AssetClipDrop), re-packed back to back as their lengths arrive:
## Array of {start: int, members: Array of {cmd: ClipInstanceCreateCommand, start: int, length: int}}.
## `start`/`length` of a member are where the drop (or the last re-pack) put its instance.
var _drop_sequences: Array = []
var _request_device_lookup: Dictionary = {}  # req_id -> DeviceInstance
## AudioFileService results for clip requests whose req_id is not known yet: req_id -> Array of
## [address, args]. The engine sends /audiofile/decode/ready and /audiofile/waveform/ready from
## its OSC thread, but the /clip/{id}/load_state "loading" status that tells us the req_id goes
## through the command and status threads, so a short file can be decoded and reported first.
## They are replayed once the load_state names the request (see `_replay_early_clip_events`).
var _early_clip_events: Dictionary = {}
var _instance_counts: Dictionary = {}  # clip_id -> number of instances across all tracks
var _instance_counts_dirty: bool = true
var _instance_counts_emit_queued: bool = false
## AudioFileService request id -> AudioSourceInfo for sources that no clip or device owns directly
## (Sampler multisample zones).
var _request_source_lookup: Dictionary = {}
var _osc_listener_registry: Array = []

# Unique ID management
# ID Allocation Scheme:
# - 0: Null/no output (reserved, channels routing to 0 won't output anywhere)
# - 1: Master channel (created in _init, reserved, routes to ID 1000)
# - 2-999: User channels (mixer channels for tracks, route to master by default)
# - 1000+: Hardware output devices (enumerated by audio engine on startup)
#   - 1000: Default output device (the one currently running the audio stream)
#   - 1001+: Additional output devices (future support for multi-device routing)
var next_channel_id: int = 2  # Counter for assigning unique channel IDs (starts after master)
var next_track_id: int = 0    # Counter for assigning unique track IDs
var next_note_id: int = 1     # Counter for assigning unique MIDI note IDs

# Project metadata
var project_name: String = "Untitled"
var created_date: int = 0  # Unix timestamp
var modified_date: int = 0

# Connection state
var _connection_state: ConnectionState = ConnectionState.DISCONNECTED

## The handshake (`/project/init` answered by `/status/connected`) is UDP with a single reply, so
## a lost packet used to leave the project in CONNECTING forever. While CONNECTING we resend it
## every HANDSHAKE_RETRY_SEC, up to HANDSHAKE_MAX_ATTEMPTS sends, then give up (connection_failed).
const HANDSHAKE_RETRY_SEC := 1.5
const HANDSHAKE_MAX_ATTEMPTS := 6
enum HandshakeStep { RETRY, FAIL }
## Bumped whenever a handshake starts or is cancelled, so stale watchdogs exit.
var _handshake_id: int = 0
var _handshake_attempts: int = 0
var _handshake_started_msec: int = 0


## What to do when a handshake send went unanswered for HANDSHAKE_RETRY_SEC.
static func handshake_step(attempts_sent: int, max_attempts: int = HANDSHAKE_MAX_ATTEMPTS) -> HandshakeStep:
	return HandshakeStep.RETRY if attempts_sent < max_attempts else HandshakeStep.FAIL

## Depth of nested place_track / apply_track_layout batches (UI skips per-track rebuilds).
var _track_layout_batch: int = 0

## batch_visibility() nesting depth, and whether a notify was requested while it was above zero.
var _visibility_batch_depth: int = 0
var _visibility_notify_pending: bool = false

## True while nest_channel/unnest_channel is syncing the paired track (skip re-entrant nest).
var _channel_nest_syncing: bool = false

## True while place_track is syncing the paired channel (skip re-entrant place).
var _track_nest_syncing: bool = false


## Get current connection state
func get_connection_state() -> ConnectionState:
	return _connection_state


## Check if project is connected to engine
func is_connected_to_engine() -> bool:
	return _connection_state == ConnectionState.CONNECTED

# ============================================================================
# LIFECYCLE
# ============================================================================

func _init():
	"""Initialize project with master channel (always ID 1)."""
	tempo_map.changed.connect(_sync_tempo_map_to_engine)  # the initializer doesn't run the setter
	time_signature_map.changed.connect(_sync_time_signature_map_to_engine)
	key_change_map.changed.connect(_sync_key_change_map_to_engine)  # the initializer doesn't run the setter
	stage.set_project(self)
	stage.changed.connect(_on_stage_changed)
	metronome.set_project(self)
	var master = Channel.new(1)  # Master is always ID 1
	master.name = "Master"
	master.output_channel_id = 1000  # Master routes to default output device (ID 1000)
	master.order = 1000  # High order value to appear on the right
	master.volume = 0.0  # Master at unity gain (0 dB)
	master.color = Color.from_string("#333333", Color.WHITE)
	master.set_project(self)
	channels.append(master)


# ============================================================================
# AUDIO ENGINE SYNC
# ============================================================================

func connect_to_engine() -> void:
	"""Connect project and all data to audio engine."""
	if _connection_state != ConnectionState.DISCONNECTED:
		logger.info("[Project] Already connected or connecting (state: %d)" % _connection_state)
		return

	# Set state to CONNECTING immediately (before any async operations)
	_connection_state = ConnectionState.CONNECTING
	connection_state_changed.emit(ConnectionState.CONNECTING)
	logger.info("[Project] Connecting to audio engine...")

	# Listen for engine connection confirmation
	if not AudioEngineOSC.engine_connected.is_connected(_on_engine_confirmed_connected):
		AudioEngineOSC.engine_connected.connect(_on_engine_confirmed_connected)
	
	# Listen for engine disconnection
	if not AudioEngineOSC.engine_disconnected.is_connected(_on_engine_disconnected):
		AudioEngineOSC.engine_disconnected.connect(_on_engine_disconnected)

	# Clips are decoded at the engine's rate: reload them when it changes.
	if not AudioConfig.sample_rate_changed.is_connected(_on_engine_sample_rate_changed):
		AudioConfig.sample_rate_changed.connect(_on_engine_sample_rate_changed)

	# Register OSC listeners for clip/audiofile events
	_register_clip_osc_listeners()

	# Clear any previous project state in engine, then initialize. The audio settings and the
	# hosting policy go first, so devices are created at the right rate and plugins load
	# straight into the right host process.
	_handshake_id += 1
	_handshake_attempts = 1
	_handshake_started_msec = Time.get_ticks_msec()
	_send_handshake()
	_run_handshake_watchdog(_handshake_id)


func _send_handshake() -> void:
	logger.info("[Project] Handshake send %d/%d (OSC ready: %s, engine seen: %s)" % [
		_handshake_attempts, HANDSHAKE_MAX_ATTEMPTS, AudioEngineOSC._is_ready,
		AudioEngineOSC._is_engine_connected])
	AudioConfig.sync_to_engine()
	AssetService.plugin_hosting.sync_to_engine()
	AudioEngineOSC.send("/project/clear", [])
	AudioEngineOSC.send("/project/init", [tempo, time_numerator, time_denominator, ppq, sample_rate])
	_send_scale_to_engine()


func _run_handshake_watchdog(id: int) -> void:
	var tree := _get_scene_tree()
	if tree == null:
		return
	while true:
		await tree.create_timer(HANDSHAKE_RETRY_SEC).timeout
		if id != _handshake_id or _connection_state != ConnectionState.CONNECTING:
			return
		if handshake_step(_handshake_attempts) == HandshakeStep.FAIL:
			_fail_handshake()
			return
		_handshake_attempts += 1
		logger.warn("[Project] No answer from the engine after %d ms, resending handshake" % (
			Time.get_ticks_msec() - _handshake_started_msec))
		_send_handshake()


func _fail_handshake() -> void:
	var waited := Time.get_ticks_msec() - _handshake_started_msec
	var reason := "The engine did not answer after %d attempts (%.1f s)." % [_handshake_attempts, waited / 1000.0]
	logger.error("[Project] Connect failed: " + reason)
	_handshake_id += 1
	_connection_state = ConnectionState.DISCONNECTED
	connection_state_changed.emit(ConnectionState.DISCONNECTED)
	connection_failed.emit(reason)


func _on_engine_confirmed_connected() -> void:
	"""Called when engine confirms it's ready (after receiving /status/connected)."""
	if _connection_state == ConnectionState.CONNECTED:
		# Heartbeats keep flowing across a fast engine restart, so Godot never disconnects
		# and skips recreating master — mix then has nowhere to go.
		logger.info("[Project] Engine session restarted, resyncing project...")
		_mark_engine_data_unsynced()
		_connection_state = ConnectionState.DISCONNECTED
		connection_state_changed.emit(ConnectionState.DISCONNECTED)
		connect_to_engine()
		return

	logger.info("[Project] Engine confirmed connection after %d ms (%d handshake sends), syncing project data..." % [
		Time.get_ticks_msec() - _handshake_started_msec, _handshake_attempts])
	
	# Mark as connected so sync methods work
	_connection_state = ConnectionState.CONNECTED
	connection_state_changed.emit(ConnectionState.CONNECTED)

	# Sync all clips to engine (must happen before tracks, since tracks reference clips)
	for clip_id in clips.keys():
		_sync_clip_to_engine(clips[clip_id])

	# Connect all channels
	for channel in channels:
		channel.connect_to_engine()

	# Connect all tracks (this will sync clip instances which reference the clips)
	for track in tracks:
		track.connect_to_engine()

	_sync_tempo_map_to_engine()
	_sync_time_signature_map_to_engine()
	_sync_key_change_map_to_engine()
	_sync_loop_to_engine()
	_sync_stage_to_engine()
	metronome.sync_to_engine()

	# Tracks are linked to channels now, so effective enabled states are final.
	notify_item_visibility_changed()

	logger.info("[Project] Connected to audio engine")
	_schedule_device_state_resync()


## Send the stage and the Stage return, once the project uses the stage. Channels are connected
## first, so the return and the sources exist in the engine.
func _sync_stage_to_engine() -> void:
	if _connection_state != ConnectionState.CONNECTED or not uses_stage():
		return
	stage.sync_to_engine()
	var stage_return := get_stage_return()
	AudioEngineOSC.send("/stage/return", [stage_return.id if stage_return else 0])


## Edits to the room can move source positions out of bounds: keep every source inside it.
func _on_stage_changed() -> void:
	for source in stage_sources():
		var inside := stage.clamp_point(Vector3(source.stage_x, source.stage_y, source.stage_z))
		if inside != Vector3(source.stage_x, source.stage_y, source.stage_z):
			source.set_stage_position(inside)


## Above this many tempo points the OSC packet gets uncomfortably large for UDP.
const MAX_TEMPO_POINTS_WARN := 4000


## Send the whole tempo map to the engine (empty clears it). Called on every map change.
func _sync_tempo_map_to_engine() -> void:
	if _connection_state != ConnectionState.CONNECTED or tempo_map == null:
		return
	var args: Array = []
	for p in tempo_map.points:
		args.append(int(p["tick"]))
		args.append(float(p["bpm"]))
	if tempo_map.points.size() > MAX_TEMPO_POINTS_WARN:
		logger.warn("[Project] %d tempo points is a lot to send in one packet" % tempo_map.points.size())
	AudioEngineOSC.send("/transport/tempo_map", args)


## Send the loop region and on/off state to the engine.
func _sync_loop_to_engine() -> void:
	if _connection_state != ConnectionState.CONNECTED:
		return
	AudioEngineOSC.send("/transport/loop", [int(loop_enabled), loop_start_ticks, loop_end_ticks])


## Send the whole time signature map to the engine (empty clears it). Called on every map change.
func _sync_time_signature_map_to_engine() -> void:
	if _connection_state != ConnectionState.CONNECTED or time_signature_map == null:
		return
	var args: Array = []
	for c in time_signature_map.changes:
		args.append(int(c["bar"]))
		args.append(int(c["numerator"]))
		args.append(int(c["denominator"]))
	AudioEngineOSC.send("/transport/time_signature_map", args)


## Send the whole key change map to the engine as masks (empty clears it). Called on every change.
func _sync_key_change_map_to_engine() -> void:
	if _connection_state != ConnectionState.CONNECTED or key_change_map == null:
		return
	AudioEngineOSC.send("/project/scale_map", key_change_map.to_osc_args())


## Seconds after connecting before every device re-requests its state.
const DEVICE_RESYNC_DELAY_SEC := 1.0
## Prefix of the engine's clip load request ids (`generate_clip_request_id`: clip:{clip_id}:{ns}).
const CLIP_REQ_PREFIX := "clip:"
## Early clip results kept at most; older ones belong to loads that will never be claimed.
const MAX_EARLY_CLIP_REQUESTS := 32


func _schedule_device_state_resync() -> void:
	var tree := _get_scene_tree()
	if tree == null:
		return
	tree.create_timer(DEVICE_RESYNC_DELAY_SEC).timeout.connect(_resync_device_states)


## Building a large project stalls Godot's frame loop while the engine is already answering, and
## the OS drops the UDP packets it has no room for. Once things settle, ask every device for its
## state again so a missed loading_state or param list doesn't leave it stuck.
func _resync_device_states() -> void:
	if _connection_state != ConnectionState.CONNECTED:
		return
	for channel in channels:
		for device in channel.devices:
			device.request_state()


func _on_engine_disconnected() -> void:
	"""Called when engine connection is lost (heartbeat timeout)."""
	if _connection_state == ConnectionState.DISCONNECTED:
		return  # Already disconnected
	
	logger.warn("[Project] Engine connection lost!")
	_mark_engine_data_unsynced()
	_connection_state = ConnectionState.DISCONNECTED
	connection_state_changed.emit(ConnectionState.DISCONNECTED)


## Drop local engine-sync flags so the next handshake recreates channels (including master).
func _mark_engine_data_unsynced() -> void:
	for channel in channels:
		channel.disconnect_from_engine()
	for track in tracks:
		track.disconnect_from_engine()


func _register_clip_osc_listeners() -> void:
	_unregister_osc_listeners()
	_register_osc_listener("/clip/*/load_state", _on_clip_load_state_received)
	_register_osc_listener("/audiofile/decode/ready", _on_audiofile_decode_ready)
	_register_osc_listener("/audiofile/waveform/ready", _on_audiofile_waveform_ready)
	_register_osc_listener("/audiofile/progress", _on_audiofile_progress)
	_register_osc_listener("/audiofile/error", _on_audiofile_error)


func _register_osc_listener(address: String, callback: Callable) -> void:
	AudioEngineOSC.listen(address, callback)
	_osc_listener_registry.append({
		"address": address,
		"callback": callback
	})


func _unregister_osc_listeners() -> void:
	for entry in _osc_listener_registry:
		var address: String = entry.get("address", "")
		var callback: Callable = entry.get("callback")
		if not address.is_empty() and callback and callback.is_valid():
			AudioEngineOSC.unlisten(address, callback)
	_osc_listener_registry.clear()


func _record_clip_request(clip_id: String, req_id: String) -> void:
	if clip_id.is_empty() or req_id.is_empty():
		return
	_clip_request_lookup[clip_id] = req_id
	_request_clip_lookup[req_id] = clip_id
	logger.info("[Project] Tracked clip request", clip_id, "->", req_id)


func _clear_clip_request_by_req(req_id: String) -> void:
	if req_id.is_empty():
		return
	if _request_clip_lookup.has(req_id):
		var clip_id: String = _request_clip_lookup[req_id]
		logger.info("[Project] Clearing clip request", clip_id, "for", req_id)
		_request_clip_lookup.erase(req_id)
		_clip_request_lookup.erase(clip_id)


func _get_clip_by_req_id(req_id: String) -> Clip:
	if _request_clip_lookup.has(req_id):
		return get_clip(_request_clip_lookup[req_id])
	return null


## Remember which DeviceInstance owns an AudioFileService request (sampler waveforms).
func track_device_request(device: DeviceInstance, req_id: String) -> void:
	if device == null or req_id.is_empty():
		return
	_request_device_lookup[req_id] = device


## Remember which AudioSourceInfo an AudioFileService request fills (a Sampler zone's waveform).
func track_source_request(source: AudioSourceInfo, req_id: String) -> void:
	if source == null or req_id.is_empty():
		return
	_request_source_lookup[req_id] = source


func _get_device_by_req_id(req_id: String) -> DeviceInstance:
	if _request_device_lookup.has(req_id):
		return _request_device_lookup[req_id] as DeviceInstance
	return null


func _get_scene_tree() -> SceneTree:
	return Engine.get_main_loop() as SceneTree


func _on_clip_load_state_received(args: Array, address: String) -> void:
	if address.is_empty():
		return
	var parts := address.split("/")
	if parts.size() < 3:
		return
	var clip_id := parts[2]
	logger.info("[Project] load_state", args, "from", address)
	var clip := get_clip(clip_id)
	if clip == null:
		logger.warn("[Project] Received load_state for unknown clip: ", clip_id)
		return

	var state_label: String = str(args[0]) if args.size() > 0 else ""
	var req_id: String = str(args[1]) if args.size() > 1 else ""
	var source_path: String = str(args[2]) if args.size() > 2 else clip.audio_file_path
	var cache_key: String = str(args[3]) if args.size() > 3 else clip.waveform_cache_key
	var clip_sample_rate: int = int(args[4]) if args.size() > 4 else clip.audio_sample_rate
	var clip_channels: int = int(args[5]) if args.size() > 5 else clip.audio_channels
	var message: String = str(args[6]) if args.size() > 6 else ""

	clip.audio_file_path = source_path
	if clip_sample_rate > 0 or clip_channels > 0:
		clip.set_audio_metadata(clip_sample_rate, max(1, clip_channels), clip.audio_frames)
	clip.waveform_cache_key = cache_key

	var new_state: Clip.LoadState = Clip.LoadState.UNLOADED
	match state_label:
		"loading":
			new_state = Clip.LoadState.LOADING
		"ready":
			new_state = Clip.LoadState.READY
		"failed":
			new_state = Clip.LoadState.FAILED
		_:
			new_state = Clip.LoadState.UNLOADED

	if not req_id.is_empty():
		_record_clip_request(clip_id, req_id)

	match new_state:
		Clip.LoadState.LOADING:
			clip.mark_load_started(req_id, source_path)
		Clip.LoadState.READY:
			clip.apply_load_state(Clip.LoadState.READY, req_id, "")
			clip.update_load_progress(1.0)
			clip.update_content_length_from_metadata(tempo, ppq)
		Clip.LoadState.FAILED:
			clip.apply_load_state(Clip.LoadState.FAILED, req_id, message)
			clip.update_load_progress(0.0)
			_clear_clip_request_by_req(req_id)
		Clip.LoadState.UNLOADED:
			clip.apply_load_state(Clip.LoadState.UNLOADED, req_id, "")
			clip.update_load_progress(0.0)
			_clear_clip_request_by_req(req_id)
	_replay_early_clip_events(req_id)


func _on_audiofile_decode_ready(args: Array) -> void:
	"""Handle OSC /audiofile/decode/ready: decoded metadata and the engine cache key.

	/audiofile/waveform/ready follows with the peak file.
	OSC args: [req_id, cache_key, channels, frames, sample_rate, duration_s, sample_count?]
	"""
	if args.is_empty():
		return
	var req_id := str(args[0])
	if _is_browser_request(req_id):
		return
	var source := _waveform_for_req(req_id)
	if source == null:
		if _hold_early_clip_event(req_id, "/audiofile/decode/ready", args):
			return
		logger.warn("[Project] decode/ready for untracked req %s dropped" % req_id)
		return
	logger.info("[Project] decode/ready req=%s" % req_id)
	if not source.apply_decode_ready(args):
		return
	var clip := _get_clip_by_req_id(req_id)
	if clip:
		clip.update_content_length_from_metadata(tempo, ppq)
		_apply_length_to_placeholder_instances(clip)
		_reflow_drop_sequences(clip)


## Keep a clip request's AudioFileService result that arrived before the load_state naming
## its req_id. False when `req_id` is not a clip load request (the caller drops the message).
func _hold_early_clip_event(req_id: String, address: String, args: Array) -> bool:
	if not req_id.begins_with(CLIP_REQ_PREFIX):
		return false
	if not _early_clip_events.has(req_id):
		while _early_clip_events.size() >= MAX_EARLY_CLIP_REQUESTS:
			_early_clip_events.erase(_early_clip_events.keys()[0])
		_early_clip_events[req_id] = []
	_early_clip_events[req_id].append([address, args])
	logger.info("[Project] %s for req %s arrived before its load_state; held" % [address, req_id])
	return true


## Apply the held results of `req_id`, in arrival order, now that its clip is known. Results of a
## request that is no longer the clip's current one (failed, superseded) are discarded.
func _replay_early_clip_events(req_id: String) -> void:
	if req_id.is_empty() or not _early_clip_events.has(req_id):
		return
	var events: Array = _early_clip_events[req_id]
	_early_clip_events.erase(req_id)
	if _get_clip_by_req_id(req_id) == null:
		return
	for event: Array in events:
		match event[0]:
			"/audiofile/decode/ready":
				_on_audiofile_decode_ready(event[1])
			"/audiofile/waveform/ready":
				_on_audiofile_waveform_ready(event[1])


## Remember the create command of an instance dropped on the timeline before its audio file's
## duration was known. The instance starts at the placeholder length; `_on_audiofile_decode_ready`
## corrects it (see `_apply_length_to_placeholder_instances`).
func track_placeholder_instance(clip: Clip, create_cmd: ClipInstanceCreateCommand) -> void:
	if clip == null or create_cmd == null or create_cmd.instance == null:
		return
	if not _placeholder_commands.has(clip.id):
		_placeholder_commands[clip.id] = []
	_placeholder_commands[clip.id].append(create_cmd)


## Stretch the instances created together with `clip` from placeholder to the real length.
## This is a fix-up of the drop, not a user edit: it adds no history entry and instead updates the
## recorded create command, so undo removes the instance and redo restores the corrected length.
## Instances the user resized in the meantime (no longer at the placeholder) are left alone.
func _apply_length_to_placeholder_instances(clip: Clip) -> void:
	var cmds: Array = _placeholder_commands.get(clip.id, [])
	_placeholder_commands.erase(clip.id)
	var placeholder := ppq * 4
	var length := clip.content_length_ticks
	if length <= 0 or length == placeholder:
		return
	for cmd: ClipInstanceCreateCommand in cmds:
		var inst := cmd.instance
		if inst == null or inst.clip_id != clip.id or inst.duration_ticks != placeholder:
			continue
		inst.set_duration(length)
		if inst.loop_length_ticks == placeholder:
			inst.loop_length_ticks = length
		cmd.duration_ticks = length


## Remember clips dropped together as one sequence from `start_tick` (`cmds` in order, already
## executed as one history step). Each time one of their files reports its length the group is
## re-packed back to back at the clips' lengths (`_reflow_drop_sequences`).
func track_drop_sequence(start_tick: int, cmds: Array) -> void:
	var members: Array = []
	for cmd: ClipInstanceCreateCommand in cmds:
		if cmd == null or cmd.instance == null:
			continue
		members.append({"cmd": cmd, "start": cmd.instance.start_ticks, "length": cmd.instance.duration_ticks})
	if members.size() > 1 and not _drop_sequence_resolved(members):
		_drop_sequences.append({"start": start_tick, "members": members})


## Re-pack the drop sequences holding `clip` now that its length is known. Like the placeholder
## fix-up this is part of the drop, not a user edit: no history entry, but the create commands are
## updated so redo lays the group out the same way.
## A sequence is let go, as laid out, once every length is known, when the user moved or resized
## one of its clips, or when the re-packed group would overlap another clip on the track.
func _reflow_drop_sequences(clip: Clip) -> void:
	for seq: Dictionary in _drop_sequences.duplicate():
		var members: Array = seq.members
		if members.any(func(m: Dictionary) -> bool: return m.cmd.clip == clip):
			_reflow_drop_sequence(seq)


func _reflow_drop_sequence(seq: Dictionary) -> void:
	var members: Array = seq.members
	var exclude: Array[ClipInstance] = []
	for m: Dictionary in members:
		var inst: ClipInstance = m.cmd.instance
		if inst == null or inst.start_ticks != m.start or inst.duration_ticks != m.length:
			logger.info("[Project] Dropped clip group was edited; it no longer follows file lengths")
			_drop_sequences.erase(seq)
			return
		exclude.append(inst)
	var layout: Array = []
	var pos: int = seq.start
	for m: Dictionary in members:
		var length: int = m.cmd.clip.content_length_ticks
		if length <= 0:
			length = m.length
		layout.append([pos, length])
		pos += length
	var track: Track = members[0].cmd.track
	if track and track.has_clip_overlap(seq.start, pos - seq.start, exclude):
		logger.warn("[Project] Dropped clips at their file lengths would overlap another clip; left as placed")
		_drop_sequences.erase(seq)
		return
	for i in members.size():
		var m: Dictionary = members[i]
		var inst: ClipInstance = m.cmd.instance
		var start: int = layout[i][0]
		var length: int = layout[i][1]
		if inst.loop_length_ticks == m.length:
			inst.loop_length_ticks = length
		inst.set_position(start)
		inst.set_duration(length)
		m.cmd.start_ticks = start
		m.cmd.duration_ticks = length
		m.start = start
		m.length = length
	if _drop_sequence_resolved(members):
		_drop_sequences.erase(seq)


## True when every clip of the sequence has its final length (MIDI clips, decoded audio).
func _drop_sequence_resolved(members: Array) -> bool:
	for m: Dictionary in members:
		var clip: Clip = m.cmd.clip
		if clip.type == Clip.ClipType.AUDIO and (clip.audio_frames <= 0 or clip.audio_sample_rate <= 0):
			return false
	return true


## Requests of the Browser's preview and info panel (PreviewPlayer); they belong to no clip or device.
func _is_browser_request(req_id: String) -> bool:
	return req_id.begins_with(PreviewPlayer.INFO_REQ_PREFIX) or req_id.begins_with("preview:")


## Audio source for an AudioFileService request: the clip's, or the device's (created on demand).
func _waveform_for_req(req_id: String) -> AudioSourceInfo:
	var clip := _get_clip_by_req_id(req_id)
	if clip:
		return clip.audio_source
	var inst := _get_device_by_req_id(req_id)
	if inst == null:
		return _request_source_lookup.get(req_id) as AudioSourceInfo
	if inst.sample_source == null:
		inst.sample_source = AudioSourceInfo.new()
	return inst.sample_source


func _on_audiofile_waveform_ready(args: Array) -> void:
	"""Handle OSC /audiofile/waveform/ready: the peak file is complete; load it.

	OSC args: [req_id, peak_file_path]
	"""
	if args.size() < 2:
		push_error("[Project] Waveform ready: need 2 args, got %d" % args.size())
		return
	if _is_browser_request(str(args[0])):
		return
	var source := _waveform_for_req(str(args[0]))
	if source == null:
		if _hold_early_clip_event(str(args[0]), "/audiofile/waveform/ready", args):
			return
		logger.warn("[Project] waveform/ready for untracked req %s dropped" % str(args[0]))
		return
	logger.info("[Project] waveform/ready req=%s path=%s" % [str(args[0]), str(args[1])])
	source.apply_waveform_ready(args)


func _on_audiofile_progress(args: Array) -> void:
	"""Handle OSC /audiofile/progress event from audio engine.

	Updates loading progress (0.0 to 1.0) for long-running decode/waveform
	generation tasks, enabling UI progress indication.

	OSC args: [req_id, progress_0_1]
	"""
	if args.size() < 2:
		return
	var req_id := str(args[0])
	var clip := _get_clip_by_req_id(req_id)
	if clip == null:
		return
	var progress := float(args[1])
	clip.update_load_progress(progress)


func _on_audiofile_error(args: Array) -> void:
	"""Handle OSC /audiofile/error event from audio engine.

	Called when audio decoding or waveform generation fails. Updates clip with
	error state and message for UI feedback.

	OSC args: [req_id, error_code, error_message]
	"""
	if args.size() < 3:
		return
	var req_id := str(args[0])
	var clip := _get_clip_by_req_id(req_id)
	if clip == null:
		_request_device_lookup.erase(req_id)
		return
	var code := int(args[1])
	var message := str(args[2])
	clip.apply_load_state(Clip.LoadState.FAILED, req_id, "[%d] %s" % [code, message])
	_clear_clip_request_by_req(req_id)


func disconnect_from_engine() -> void:
	"""Disconnect project and all data from audio engine."""
	# Always unregister listeners, even if the connection state already
	# reads DISCONNECTED (e.g. the engine dropped the connection before the
	# project was closed). Otherwise a closed project keeps listening for
	# engine reconnection and OSC traffic, and comes back to life when the
	# engine reconnects. This part must be idempotent.
	if AudioEngineOSC.engine_connected.is_connected(_on_engine_confirmed_connected):
		AudioEngineOSC.engine_connected.disconnect(_on_engine_confirmed_connected)
	if AudioEngineOSC.engine_disconnected.is_connected(_on_engine_disconnected):
		AudioEngineOSC.engine_disconnected.disconnect(_on_engine_disconnected)

	_unregister_osc_listeners()
	_clip_request_lookup.clear()
	_request_clip_lookup.clear()
	_early_clip_events.clear()
	for clip in clips.values():
		if clip and clip.type == Clip.ClipType.AUDIO:
			clip.apply_load_state(Clip.LoadState.UNLOADED, "", "Disconnected")
			clip.update_load_progress(0.0)

	# Disconnect all tracks
	for track in tracks:
		track.disconnect_from_engine()

	# Disconnect all channels
	for channel in channels:
		channel.disconnect_from_engine()

	_handshake_id += 1  # cancels a pending handshake watchdog
	var was_connected := _connection_state != ConnectionState.DISCONNECTED
	if was_connected:
		logger.info("[Project] Disconnecting from audio engine...")
		# Clear project (this clears clips, tracks, channels from engine)
		AudioEngineOSC.send("/project/clear", [])
		# Reset AudioEngineOSC connection state
		AudioEngineOSC.reset_connection()

	_connection_state = ConnectionState.DISCONNECTED
	connection_state_changed.emit(ConnectionState.DISCONNECTED)
	logger.info("[Project] Disconnected from audio engine")


func _sync_clip_to_engine(clip: Clip) -> void:
	"""Sync a clip and its MIDI notes or audio data to the audio engine."""
	if _connection_state != ConnectionState.CONNECTED:
		logger.warn("[Project] _sync_clip_to_engine called but not connected!")
		return

	# Create clip in engine
	var clip_type_str = "midi" if clip.type == Clip.ClipType.MIDI else "audio"
	logger.info("[Project] Creating %s clip in engine: %s" % [clip_type_str, clip.id])
	AudioEngineOSC.send("/clip/create", [clip.id, clip_type_str, clip.name])
	# Mark as synced locally so subsequent updates (move/resize) don't warn
	clip.mark_synced_to_engine()

	# Sync MIDI notes (if MIDI clip)
	if clip.type == Clip.ClipType.MIDI:
		logger.info("[Project] Syncing %d MIDI notes for clip: %s" % [clip.midi_notes.size(), clip.id])
		for note in clip.midi_notes:
			logger.info("[Project]   - Note %d: pitch=%d start=%d dur=%d" % [note.id, note.note, note.start_tick, note.duration_ticks])
			AudioEngineOSC.send("/clip/%s/add_note" % clip.id, [
				note.id,
				note.note,
				note.start_tick,
				note.duration_ticks,
				note.velocity,
				note.release
			])
	else:
		# The engine plays the clip with this mode and tempo, so it must arrive before the instances
		clip.sync_timing_to_engine()
		# Sync audio data (if audio clip)
		if not clip.audio_file_path.is_empty():
			_request_clip_audio(clip)
		else:
			logger.warn("[Project] Audio clip %s has no audio_file_path!" % clip.id)


## Ask the engine to decode an audio clip's file (a new req_id; older loads are ignored).
func _request_clip_audio(clip: Clip) -> void:
	var sample_rate_hint: int = clip.audio_sample_rate if clip.audio_sample_rate > 0 else 0
	var channel_hint: int = clip.audio_channels if clip.audio_channels > 0 else 0
	logger.info("[Project] Requesting engine-side load for clip %s (%s)" % [clip.id, clip.audio_file_path])
	clip.apply_load_state(Clip.LoadState.LOADING, "", "")
	clip.load_progress = 0.0
	var prev_req_id: String = _clip_request_lookup.get(clip.id, "")
	if not prev_req_id.is_empty():
		_clear_clip_request_by_req(prev_req_id)
	AudioEngineOSC.send("/clip/%s/load_audio_file" % clip.id, [
		clip.audio_file_path,
		sample_rate_hint,
		channel_hint
	])


## The engine's device rate changed (audio settings): re-decode every audio clip at the new
## rate. Until a clip's load finishes it plays silent.
func reload_audio_clips() -> int:
	if _connection_state != ConnectionState.CONNECTED:
		return 0
	var count := 0
	for clip_id in clips.keys():
		var clip: Clip = clips[clip_id]
		if clip.type == Clip.ClipType.AUDIO and not clip.audio_file_path.is_empty():
			_request_clip_audio(clip)
			count += 1
	return count


func _on_engine_sample_rate_changed(sample_rate: int) -> void:
	var count := reload_audio_clips()
	logger.info("[Project] Engine runs at %d Hz; reloading %d audio clip(s)" % [sample_rate, count])


# ============================================================================
# CHANNEL MANAGEMENT
# ============================================================================
## Add an existing channel to the project. `paired_track` (about to be linked to it) may share its name.
func add_channel(channel: Channel, paired_track: Track = null) -> void:
	channel.set_project(self)
	# Re-add path (undo/redo): the name may have been taken since the channel was removed.
	var final_name := unique_name(channel.name, paired_track, channel, "Channel")
	if final_name != channel.name:
		logger.info("[Project] Re-added channel %d \"%s\" as \"%s\" (name taken)" % [channel.id, channel.name, final_name])
		channel.set_name(final_name)
	_attach_channel(channel)


## Add `channel` as-is (its name was already made unique by the caller).
func _attach_channel(channel: Channel) -> void:
	channel.set_project(self)
	channels.append(channel)
	channel_added.emit(channel)

	# Auto-connect if project is connected
	if _connection_state == ConnectionState.CONNECTED:
		channel.connect_to_engine()


func create_channel(channel_name: String = "Channel", channel_type: Channel.ChannelType = Channel.ChannelType.BUS) -> Channel:
	"""Create a new channel with unique ID and add to project."""
	return _new_channel(unique_name(channel_name, null, null, "Channel"), channel_type)


## Create and add a channel named exactly `channel_name` (the caller made it unique).
func _new_channel(channel_name: String, channel_type: Channel.ChannelType) -> Channel:
	var channel = Channel.new(next_channel_id)
	next_channel_id += 1

	channel.name = channel_name
	channel.channel_type = channel_type
	channel.output_channel_id = 1  # Route to master (ID 1) by default
	channel.color = _generate_random_color()
	_attach_channel(channel)

	return channel


## Every channel except the master, tracks first and buses last, like the mixer's two panes. Tracks
## come in arranger order, each followed by the nested channels without a track of their own
## (`Channel.order` can't sort them: a new channel keeps 0 until something is reordered).
func get_channels_in_track_order() -> Array[Channel]:
	var result: Array[Channel] = []
	for track in get_visual_track_list():
		_add_non_bus_channel(get_track_mixer_channel(track), result)
	var by_order := channels.duplicate()
	by_order.sort_custom(func(a: Channel, b: Channel) -> bool:
		return a.order < b.order if a.order != b.order else a.id < b.id)
	for channel in by_order:
		_add_non_bus_channel(channel, result)
	for channel in by_order:
		if channel.is_bus and not channel.is_master:
			result.append(channel)
	return result


func _add_non_bus_channel(channel: Channel, result: Array[Channel]) -> void:
	if channel == null or channel.is_master or channel.is_bus or result.has(channel):
		return
	result.append(channel)
	for child_id in channel.child_channel_ids:
		var child := get_channel_by_id(child_id)
		if child and get_channel_paired_track(child) == null:
			_add_non_bus_channel(child, result)


func get_master_channel() -> Channel:
	"""Get the master channel (always ID 1, index 0)."""
	return channels[0] if not channels.is_empty() else null


# ----------------------------------------------------------------------------
# Virtual Stage (spec 051)
# ----------------------------------------------------------------------------

## Channels in the Stage pan mode.
func stage_sources() -> Array[Channel]:
	var out: Array[Channel] = []
	for channel in channels:
		if channel.pan_mode == Channel.PanMode.STAGE:
			out.append(channel)
	return out


## The Stage return channel, or null before the first stage source.
func get_stage_return() -> Channel:
	for channel in channels:
		if channel.is_stage_return:
			return channel
	return null


## True once the project has stage sources or a Stage return, or the room was changed. Only then
## are the stage settings saved and sent to the engine.
func uses_stage() -> bool:
	return get_stage_return() != null or not stage.is_default() or not stage_sources().is_empty()


## The Stage return, created (a bus routed to master) if the project has none. Call it when a
## channel enters Stage (REQ-017); there is never more than one.
func ensure_stage_return() -> Channel:
	var existing := get_stage_return()
	if existing:
		return existing
	var stage_return := _new_channel(unique_name("Stage", null, null, "Channel"), Channel.ChannelType.BUS)
	stage_return.is_stage_return = true
	stage_return.color = Color.from_string("#6b7f99", Color.WHITE)
	if _connection_state == ConnectionState.CONNECTED:
		stage.sync_to_engine()
		AudioEngineOSC.send("/stage/return", [stage_return.id])
	return stage_return


## False for the Stage return while stage sources exist (REQ-018). The caller shows `why`.
func can_remove_channel(channel_id: int) -> bool:
	return stage_return_removal_blocker(channel_id) == ""


## Why the Stage return can't be deleted now, or "" when it can (or `channel_id` is not it).
func stage_return_removal_blocker(channel_id: int) -> String:
	var channel := get_channel_by_id(channel_id)
	if channel == null or not channel.is_stage_return:
		return ""
	var count := stage_sources().size()
	if count == 0:
		return ""
	return "The Stage return is in use by %d stage source%s. Switch them to another pan mode first." % [
		count, "" if count == 1 else "s"]


func get_channel_by_id(channel_id: int) -> Channel:
	"""Find channel by ID."""
	for channel in channels:
		if channel.id == channel_id:
			return channel
	return null


## Every track and channel name except `exclude_track` / `exclude_channel` (and each one's linked partner).
func names_in_use(exclude_track: Track = null, exclude_channel: Channel = null) -> PackedStringArray:
	return ProjectNaming.names_in_use(self, exclude_track, exclude_channel)


## `desired`, or `desired N` if the name is taken or reserved (see ProjectNaming).
func unique_name(desired: String, exclude_track: Track = null, exclude_channel: Channel = null, fallback: String = "Track") -> String:
	return ProjectNaming.unique_name(self, desired, exclude_track, exclude_channel, fallback)


## The track or channel called `name` (case-insensitive), as {track, channel}. Either may be null.
func find_by_name(name: String) -> Dictionary:
	return ProjectNaming.find_by_name(self, name)


## Rename duplicate or reserved track/channel names (run after loading).
func dedupe_names() -> void:
	ProjectNaming.dedupe_names(self)


## Find a device instance by id across all mixer channels.
func find_device_instance(instance_id: String) -> DeviceInstance:
	if instance_id.is_empty():
		return null
	for channel in channels:
		var found := channel.find_device_by_id(instance_id)
		if found:
			return found
	return null


func remove_channel(channel_id: int) -> bool:
	"""Remove a channel from the project. Returns true if successful."""
	var channel = get_channel_by_id(channel_id)
	if not channel:
		return false
	
	# Prevent removing the master channel
	if channel.is_master:
		logger.warn("[Project] Cannot remove master channel")
		return false

	var blocker := stage_return_removal_blocker(channel_id)
	if blocker != "":
		logger.warn("[Project] Cannot remove the Stage return: %s" % blocker)
		return false
	
	# Reroute any tracks that were using this channel to the master channel
	for track in channel.routed_tracks.duplicate():
		# Temporarily disable name/color syncing so track keeps its original identity
		var old_name_by_channel = track.name_by_channel
		var old_color_by_channel = track.color_by_channel
		track.name_by_channel = false
		track.color_by_channel = false
		
		track.default_channel_id = 1  # Route to master (ID 1)
		
		# Restore sync settings
		track.name_by_channel = old_name_by_channel
		track.color_by_channel = old_color_by_channel
		
		logger.info("[Project] Track '%s' rerouted to Master (was using removed channel %d)" % [track.name, channel_id])
	
	# Reroute any channels that were routing to this channel to the master channel
	for ch in channels:
		if ch.output_channel_id == channel_id:
			ch.set_route(1)  # Route to master (ID 1)
			logger.info("[Project] Channel '%s' rerouted to Master (was routing to removed channel %d)" % [ch.name, channel_id])
		if ch.parent_channel_id == channel_id:
			ch.parent_channel_id = -1
			ch.notify_hierarchy_changed()

	# Drop this channel from its mixer's child list so the parent fold-out updates.
	if channel.parent_channel_id >= 0:
		var parent := get_channel_by_id(channel.parent_channel_id)
		if parent:
			parent.child_channel_ids.erase(channel_id)
			parent.notify_hierarchy_changed()
		channel.parent_channel_id = -1
	
	# Disconnect from engine if connected
	if _connection_state == ConnectionState.CONNECTED and channel.is_engine_connected():
		channel.disconnect_from_engine()
		# Tell engine to remove the channel
		if channel.is_stage_return:
			AudioEngineOSC.send("/stage/return", [0])
		AudioEngineOSC.send("/channel/%d/remove" % channel_id, [])
	
	# Remove from channels array
	var index = channels.find(channel)
	if index >= 0:
		channels.remove_at(index)
	channel.set_project(null)
	
	# Emit signal before cleanup
	channel_removed.emit(channel)
	
	logger.info("[Project] Channel removed: %s (ID: %d)" % [channel.name, channel_id])
	return true


# ============================================================================
# TRACK MANAGEMENT
# ============================================================================

func add_track(track: Track) -> void:
	"""Add an existing track to the project."""
	# Set order relative to siblings
	var sibling_count = 0
	for t in tracks:
		if t.parent_track_id == track.parent_track_id:
			sibling_count += 1
	track.order = sibling_count
	
	# Set project reference for channel linking
	track.set_project_ref(self)

	# Re-add path (undo/redo): the name may have been taken since the track was removed.
	# The setter renames a name-synced linked channel to the same name.
	var final_name := unique_name(track.name, track)
	if final_name != track.name:
		logger.info("[Project] Re-added track %d \"%s\" as \"%s\" (name taken)" % [track.id, track.name, final_name])
		track.name = final_name

	tracks.append(track)
	mark_instance_counts_dirty()
	track_added.emit(track)

	# Auto-connect if project is connected
	if _connection_state == ConnectionState.CONNECTED:
		track.connect_to_engine()


func create_track(track_name: String = "Track") -> Track:
	"""Create a new track with unique ID and add to project."""
	var track = Track.new(next_track_id)
	next_track_id += 1

	track.name = unique_name(track_name)
	add_track(track)

	return track


func get_track_by_id(track_id: int) -> Track:
	"""Find track by ID."""
	for track in tracks:
		if track.id == track_id:
			return track
	return null


func remove_track(track_id: int) -> bool:
	"""Remove a track from the project. Returns true if successful."""
	var track = get_track_by_id(track_id)
	if not track:
		return false
	
	# Recursively remove children first (folders, groups, or any parent with kids)
	var children_to_remove: Array[int] = track.child_track_ids.duplicate()
	if children_to_remove.is_empty():
		for child in get_track_children(track):
			children_to_remove.append(child.id)
	for child_id in children_to_remove:
		remove_track(child_id)
	
	# Remove from parent's child list if applicable
	if track.parent_track_id >= 0:
		var parent = get_track_by_id(track.parent_track_id)
		if parent:
			parent.child_track_ids.erase(track_id)
			# Renumber remaining siblings
			_renumber_siblings(track.parent_track_id)
	else:
		# Was a root track, renumber root siblings
		_renumber_siblings(-1)
	
	# Disconnect from engine if connected
	if _connection_state == ConnectionState.CONNECTED and track.is_engine_connected():
		track.disconnect_from_engine()
	
	# Remove from tracks array
	var index = tracks.find(track)
	if index >= 0:
		tracks.remove_at(index)
		mark_instance_counts_dirty()
	
	# Emit signal before cleanup
	track_removed.emit(track)
	
	logger.info("[Project] Track removed: %s (ID: %d)" % [track.name, track_id])
	return true


func get_track_children(track: Track) -> Array[Track]:
	"""Get direct children of a track (not recursive)."""
	if track == null:
		return []
	return _sorted_track_siblings(track.id)


func get_visual_track_list() -> Array[Track]:
	"""Build a flat list of tracks in visual order from the hierarchy."""
	# Group the tracks by parent once: looking every track's children up in the whole list is
	# quadratic, and both arranger columns ask for this order often.
	var children := {}  # parent id (-1 = root) -> Array[Track]
	for t in tracks:
		var parent_id := maxi(t.parent_track_id, -1)
		if not children.has(parent_id):
			children[parent_id] = [] as Array[Track]
		children[parent_id].append(t)
	for siblings: Array[Track] in children.values():
		siblings.sort_custom(func(a, b): return a.order < b.order)
	var result: Array[Track] = []
	_add_children_to_list(-1, children, result)
	return result


## Tracks under `parent_id` (any negative id = root) sorted by `order`.
func _sorted_track_siblings(parent_id: int) -> Array[Track]:
	var siblings: Array[Track] = []
	for t in tracks:
		if t.parent_track_id == parent_id or (parent_id < 0 and t.parent_track_id < 0):
			siblings.append(t)
	siblings.sort_custom(func(a, b): return a.order < b.order)
	return siblings


func _add_children_to_list(parent_id: int, children: Dictionary, result: Array[Track]) -> void:
	"""Append the tracks under `parent_id`, each followed by all its descendants."""
	if not children.has(parent_id):
		return
	for child: Track in children[parent_id]:
		result.append(child)
		_add_children_to_list(child.id, children, result)


# ============================================================================
# CLIP POOL MANAGEMENT
# ============================================================================

func create_clip(clip_name: String = "Clip", clip_type: Clip.ClipType = Clip.ClipType.MIDI) -> Clip:
	"""Create a new clip with unique ID (but don't add to pool yet - caller must call add_clip() after loading data)."""
	var clip = Clip.new()  # Clip generates its own GUID
	clip.name = clip_name
	clip.type = clip_type
	return clip


## Next unused display name among pooled clips (`Bass`, `Bass 2`, `Bass 3`, …).
## `also_taken` lists names reserved by clips not yet in the pool (a batch being built).
func unique_clip_name(desired: String, also_taken: PackedStringArray = PackedStringArray()) -> String:
	var existing: PackedStringArray = also_taken.duplicate()
	for c in clips.values():
		if c is Clip:
			existing.append(c.name)
	return DeviceNaming.unique_in(existing, Clip.uniqueness_base(desired), "Clip")


func add_clip(clip: Clip) -> void:
	"""Add an existing clip to the pool."""
	if clip.id.is_empty():
		push_error("[Project] Cannot add clip with empty ID")
		return

	if clips.has(clip.id):
		push_warning("[Project] Clip with ID %s already exists, replacing" % clip.id)

	_adopt_clip_note_ids(clip)

	clips[clip.id] = clip
	logger.info("[Project] Added clip to pool: %s (total clips: %d)" % [clip.id, clips.size()])

	# Sync to engine if connected
	if _connection_state == ConnectionState.CONNECTED:
		_sync_clip_to_engine(clip)

	clip_added.emit(clip)


## Hand out the next project-wide MIDI note ID.
func allocate_note_id() -> int:
	var note_id := next_note_id
	next_note_id += 1
	return note_id


## Make the clip draw note ids from this project's counter, and number any notes it
## brought without one. The counter is first raised past the clip's own ids so a
## clip saved elsewhere can never be handed an id it already uses.
func _adopt_clip_note_ids(clip: Clip) -> void:
	next_note_id = maxi(next_note_id, clip.max_note_id() + 1)
	clip.note_id_allocator = allocate_note_id
	clip.ensure_note_ids()


func get_clip(clip_id: String) -> Clip:
	"""Get clip by ID from pool."""
	return clips.get(clip_id, null)


func create_clip_from_asset(asset: Asset, default_color: Color = Color.WHITE, drop_tick: int = 0) -> Clip:
	"""Create a clip (audio or MIDI) from an Asset. An audio clip takes the project tempo at
	`drop_tick` as its tempo, so it plays at its natural speed there."""
	var clip_type = Clip.ClipType.AUDIO if asset.is_audio() else Clip.ClipType.MIDI
	var clip = create_clip(asset.get_display_name(), clip_type)
	clip.color = default_color.lightened(0.2)
	clip.audio_file_path = asset.path

	if clip_type == Clip.ClipType.AUDIO:
		clip.audio_file_path = asset.path
		clip.audio_sample_rate = 0
		clip.audio_channels = 0
		clip.audio_frames = 0
		clip.audio_duration_seconds = 0.0
		clip.waveform_cache_key = ""
		clip.apply_load_state(Clip.LoadState.UNLOADED, "", "")
		clip.load_progress = 0.0
		var import_defaults := AudioImportDefaults.for_file(asset.path, tempo_map.get_bpm_at_tick(float(drop_tick), tempo))
		clip.stretch_mode = import_defaults["mode"]
		clip.set_recorded_bpm(import_defaults["bpm"])
		clip.content_length_ticks = ppq * 4  # Placeholder until engine provides length
	else:
		# TODO: Load MIDI notes from asset.path when MIDI parser is available
		clip.content_length_ticks = ppq * 4  # Default 4 beats

	# Add clip to pool AFTER metadata is prepared
	add_clip(clip)

	return clip


func remove_clip(clip_id: String) -> bool:
	"""Remove clip from pool. Returns true if clip was found and removed."""
	if not clips.has(clip_id):
		return false

	# TODO: Check if any instances reference this clip and warn/prevent deletion
	# For now, just remove it
	var req_id: String = _clip_request_lookup.get(clip_id, "")
	if not req_id.is_empty():
		_clear_clip_request_by_req(req_id)

	# Remove from engine if connected
	if _connection_state == ConnectionState.CONNECTED:
		AudioEngineOSC.send("/clip/delete", [clip_id])

	_placeholder_commands.erase(clip_id)
	clips.erase(clip_id)
	clip_removed.emit(clip_id)
	return true


func get_clip_instance_count(clip_id: String) -> int:
	"""Count how many instances reference this clip across all tracks."""
	_refresh_instance_counts()
	return _instance_counts.get(clip_id, 0)


## True when `clip_id` has more than one instance in the project (a link shown on its clips).
func is_clip_shared(clip_id: String) -> bool:
	return get_clip_instance_count(clip_id) > 1


## Call when an instance is added, removed or retargeted to another clip. The counts are rebuilt on
## the next read, and `instance_counts_changed` is emitted once on the next frame.
func mark_instance_counts_dirty() -> void:
	_instance_counts_dirty = true
	if _instance_counts_emit_queued:
		return
	var tree := _get_scene_tree()
	if tree == null:
		return
	_instance_counts_emit_queued = true
	tree.process_frame.connect(_emit_instance_counts_changed, CONNECT_ONE_SHOT)


func _emit_instance_counts_changed() -> void:
	_instance_counts_emit_queued = false
	instance_counts_changed.emit()


func _refresh_instance_counts() -> void:
	if not _instance_counts_dirty:
		return
	_instance_counts.clear()
	for track in tracks:
		for instance in track.clip_instances:
			_instance_counts[instance.clip_id] = int(_instance_counts.get(instance.clip_id, 0)) + 1
	_instance_counts_dirty = false


# ============================================================================
# CONVENIENCE METHODS
# ============================================================================

# Create instrument track with corresponding channel
func create_instrument_track(track_name: String = "Instrument") -> Dictionary:
	"""Create a track + channel pair for an instrument."""
	return _create_track_with_channel(track_name, Track.TrackType.INSTRUMENT, Channel.ChannelType.INSTRUMENT)


# Create audio track with corresponding channel
func create_audio_track(track_name: String = "Audio") -> Dictionary:
	"""Create a track + channel pair for audio."""
	return _create_track_with_channel(track_name, Track.TrackType.AUDIO, Channel.ChannelType.AUDIO)


## Track of `track_type` paired with a new channel of `channel_type`. Returns {track, channel}.
func _create_track_with_channel(
	track_name: String,
	track_type: Track.TrackType,
	channel_type: Channel.ChannelType
) -> Dictionary:
	# One name for the pair, reserved before either exists so they don't collide with each other.
	var pair_name := unique_name(track_name)
	var track := create_track(pair_name)
	track.type = track_type

	var channel := _new_channel(pair_name, channel_type)

	track.default_channel_id = channel.id  # Setter auto-reconnects if needed

	# Connect track to engine now that it has a valid channel
	if _connection_state == ConnectionState.CONNECTED:
		track.connect_to_engine()

	return {"track": track, "channel": channel}


## Create a track with no mixer channel. Route it later with route_track_to_channel().
func create_bare_track(
	track_name: String = "Track",
	track_type: Track.TrackType = Track.TrackType.INSTRUMENT
) -> Track:
	var track := create_track(track_name)
	track.type = track_type
	# Nothing to sync from, so the track owns its own name and color.
	track.color_by_channel = false
	track.name_by_channel = false
	track.set_color(_generate_random_color())
	logger.info("[Project] Bare track '%s' (track %d, no channel)" % [track.name, track.id])
	return track


## Route `track` through `channel`, or unroute it when `channel` is null.
## The track adopts the strip's name and color only when it is the strip's sole track.
func route_track_to_channel(track: Track, channel: Channel) -> void:
	if track == null:
		return
	if channel == null:
		track.color_by_channel = false
		track.name_by_channel = false
		track.default_channel_id = -1
		return
	# Read the pairing before rerouting, or this track answers its own question.
	var paired := get_channel_paired_track(channel)
	var adopts := paired == null or paired == track
	track.color_by_channel = adopts
	track.name_by_channel = adopts
	track.default_channel_id = channel.id
	# A track created without routing never connected; give it its chance now.
	if _connection_state == ConnectionState.CONNECTED and not track.is_engine_connected():
		track.connect_to_engine()


## Create a channel matching the track's type, route the track through it, and place the
## new strip under any enclosing group or folder bus.
func create_and_link_track_channel(track: Track) -> Channel:
	if track == null:
		return null
	var channel_type := Channel.ChannelType.AUDIO if track.type == Track.TrackType.AUDIO \
		else Channel.ChannelType.INSTRUMENT
	# Excluding the track lets the new channel share its name; routing makes them one pair.
	var channel := _new_channel(unique_name(track.name, track, null, "Channel"), channel_type)
	channel.set_color(track.get_color())
	route_track_to_channel(track, channel)
	sync_track_hierarchy_routing(track)
	return channel


# Create bus channel (no track)
func create_bus_channel(bus_name: String = "Bus") -> Channel:
	"""Create a bus channel (routing only, no track)."""
	return create_channel(bus_name, Channel.ChannelType.BUS)


## Create a Group track: timeline parent paired with a left-pane GROUP mix channel.
func create_group_track(group_name: String = "Group") -> Dictionary:
	var track = Track.new(next_track_id)
	next_track_id += 1
	track.type = Track.TrackType.GROUP
	track.height = 60
	track.set_project_ref(self)

	var pair_name := unique_name(group_name)
	var channel := _new_channel(pair_name, Channel.ChannelType.GROUP)
	track.pair_mixer_channel(channel)
	track.name = pair_name
	add_track(track)
	logger.info("[Project] Group '%s' (track %d) channel=%d" % [track.name, track.id, channel.id])
	return {"track": track, "channel": channel}


## Create a folder track. `with_channel` true makes it a Folder Bus (dedicated right-pane bus).
func create_folder_track(folder_name: String = "Folder", with_channel: bool = false) -> Dictionary:
	var track = Track.new(next_track_id)
	next_track_id += 1
	track.type = Track.TrackType.FOLDER
	track.height = 60
	track.set_project_ref(self)

	var pair_name := unique_name(folder_name)
	var channel = null
	if with_channel:
		channel = _new_channel(pair_name, Channel.ChannelType.BUS)
		track.pair_mixer_channel(channel)
	else:
		track.color_by_channel = false
		track.name_by_channel = false

	track.name = pair_name
	add_track(track)
	logger.info("[Project] %s '%s' (track %d) bus=%s" % [
		"Folder Bus" if with_channel else "Folder",
		track.name,
		track.id,
		("%d" % channel.id) if channel else "none"
	])
	return {"track": track, "channel": channel}


## Mixer bus of the nearest ancestor Folder Bus, or null if none.
func get_enclosing_folder_bus(track: Track) -> Channel:
	var folder := _ancestor_where(track, func(t: Track) -> bool: return t.is_folder_bus())
	return folder.get_linked_channel() if folder else null


## Mixer channel of the nearest ancestor Group, or null if none.
func get_enclosing_group_channel(track: Track) -> Channel:
	var group := _ancestor_where(track, func(t: Track) -> bool: return t.is_group())
	return group.get_linked_channel() if group else null


## Nearest ancestor of `track` (not the track itself) for which `predicate` is true, or null.
func _ancestor_where(track: Track, predicate: Callable) -> Track:
	if track == null:
		return null
	var parent := get_track_by_id(track.parent_track_id) if track.parent_track_id >= 0 else null
	while parent:
		if predicate.call(parent):
			return parent
		parent = get_track_by_id(parent.parent_track_id) if parent.parent_track_id >= 0 else null
	return null


## Mixer channel this track owns (instrument/audio strip, group, or folder bus).
func get_track_mixer_channel(track: Track) -> Channel:
	if track == null or track.default_channel_id < 0:
		return null
	return get_channel_by_id(track.default_channel_id)


## Track paired to this mixer channel via default_channel_id, or null.
func get_channel_paired_track(ch: Channel) -> Track:
	if ch == null:
		return null
	for track in tracks:
		if track.default_channel_id == ch.id:
			return track
	return null


## Route this track's mixer channel: locked group parent, else Folder Bus, else Master.
func sync_track_hierarchy_routing(track: Track) -> void:
	var ch := get_track_mixer_channel(track)
	if ch == null or ch.is_master:
		return
	if ch.parent_channel_id >= 0:
		if ch.output_channel_id != ch.parent_channel_id:
			ch.set_route(ch.parent_channel_id)
		return
	var parent_track := get_track_by_id(track.parent_track_id) if track.parent_track_id >= 0 else null
	var parent_ch := get_track_mixer_channel(parent_track)
	if parent_ch and parent_ch.is_group_channel and not _channel_nest_syncing:
		# A strip under a Group track belongs in the group's fold-out, not just routed to it.
		_channel_nest_syncing = true
		var nested := nest_channel(ch, parent_ch, _nested_channel_before(track, parent_ch))
		_channel_nest_syncing = false
		if nested:
			return
	var group_ch := get_enclosing_group_channel(track)
	if group_ch:
		if ch.output_channel_id != group_ch.id:
			ch.set_route(group_ch.id)
		return
	var bus := get_enclosing_folder_bus(track)
	var target_id := bus.id if bus else 1
	if ch.id == target_id:
		return
	if ch.output_channel_id != target_id:
		ch.set_route(target_id)


## Route a parent and every descendant according to group / folder-bus ancestry.
func sync_subtree_hierarchy_routing(track: Track) -> void:
	if track == null:
		return
	sync_track_hierarchy_routing(track)
	for child in get_track_children(track):
		sync_subtree_hierarchy_routing(child)


## Pair a folder with a bus (making it a Folder Bus) and route descendants to that bus.
func link_folder_to_bus(track: Track, bus: Channel) -> void:
	if track == null or bus == null or track.type != Track.TrackType.FOLDER:
		return
	track.color_by_channel = true
	track.name_by_channel = true
	track.pair_mixer_channel(bus)
	sync_subtree_hierarchy_routing(track)


## Turn a Folder Bus back into a channel-less folder and re-route descendants.
func unlink_folder_from_bus(track: Track) -> void:
	if track == null or track.type != Track.TrackType.FOLDER:
		return
	track.color_by_channel = false
	track.name_by_channel = false
	track.default_channel_id = -1
	sync_subtree_hierarchy_routing(track)


## Create a bus named and colored like the folder, pair it, and route children.
func create_and_link_folder_bus(track: Track) -> Channel:
	if track == null or track.type != Track.TrackType.FOLDER:
		return null
	# Excluding the folder lets the new bus share its name; linking makes them one pair.
	var bus := _new_channel(unique_name(track.name, track, null, "Bus"), Channel.ChannelType.BUS)
	bus.set_color(track.get_color())
	link_folder_to_bus(track, bus)
	return bus


## True when a collapsed ancestor folder/group hides `track` in the arranger.
func is_track_folded_away(track: Track) -> bool:
	return _ancestor_where(track, func(t: Track) -> bool: return not t.is_folder_expanded) != null


## Expand every collapsed ancestor of `track` so it is shown in the arranger.
func reveal_track(track: Track) -> void:
	var folded := _ancestor_where(track, func(t: Track) -> bool: return not t.is_folder_expanded)
	while folded:
		folded.is_folder_expanded = true
		folded = _ancestor_where(track, func(t: Track) -> bool: return not t.is_folder_expanded)


## Add a track as the last child of a folder or group.
func add_track_to_folder(track_id: int, folder_id: int) -> bool:
	var track = get_track_by_id(track_id)
	var folder = get_track_by_id(folder_id)
	if not track or not folder or not folder.can_contain_tracks():
		return false
	var after_sibling: Track = null
	for child in get_track_children(folder):
		if child != track:
			after_sibling = child
	return place_track(track, folder_id, after_sibling)


## True while place_track / apply_track_layout is mutating multiple tracks.
func is_track_layout_batching() -> bool:
	return _track_layout_batch > 0


## Suppress per-track UI rebuilds until end_track_layout_batch().
func begin_track_layout_batch() -> void:
	_track_layout_batch += 1


## End a layout batch and notify TrackList/Timeline once.
func end_track_layout_batch() -> void:
	_track_layout_batch -= 1
	if _track_layout_batch > 0:
		return
	_track_layout_batch = 0
	tracks_layout_changed.emit()


## Set an arranger_view flag. Toggling automation changes which rows exist, so both arranger
## columns rebuild through tracks_layout_changed.
func set_arranger_view(key: String, value: bool) -> void:
	if arranger_view.get(key, true) == value:
		return
	arranger_view[key] = value
	arranger_view_changed.emit(key, value)
	if key == "automation" or key == "show_hidden" or key == "show_disabled":
		tracks_layout_changed.emit()


## Current arranger_view flag; unknown keys read as shown.
func get_arranger_view(key: String) -> bool:
	return bool(arranger_view.get(key, true))


## Set a mixer_view flag.
func set_mixer_view(key: String, value: bool) -> void:
	if mixer_view.get(key, false) == value:
		return
	mixer_view[key] = value
	mixer_view_changed.emit(key, value)


## Current mixer_view flag; unknown keys read as off.
func get_mixer_view(key: String) -> bool:
	return bool(mixer_view.get(key, false))


## Re-evaluate hidden/enabled after a track or channel changed: push each channel's effective
## enabled state to the engine, then tell the views. Cheap when nothing changed.
func notify_item_visibility_changed() -> void:
	if _visibility_batch_depth > 0:
		_visibility_notify_pending = true
		return
	for ch in channels:
		ch.apply_enabled_to_engine()
	item_visibility_changed.emit()
	tracks_layout_changed.emit()


## Run `fn` with item-visibility notifications held back, then notify once if any were requested.
## Batches nest: only the outermost one notifies. `fn` must not `await` (the depth is only lowered
## when it returns).
func batch_visibility(fn: Callable) -> void:
	_visibility_batch_depth += 1
	fn.call()
	_visibility_batch_depth -= 1
	if _visibility_batch_depth == 0 and _visibility_notify_pending:
		_visibility_notify_pending = false
		notify_item_visibility_changed()


## Set the project scale. An unknown type id becomes "none" and the root wraps into 0..11.
## Never records history (Editor.set_scale does) and never touches notes.
func set_scale(root: int, type_id: String) -> void:
	var s := MusicalScale.make(root, type_id)
	if s.root == scale_root and s.type_id == scale_type:
		return
	scale_root = s.root
	scale_type = s.type_id
	scale_changed.emit(scale_root, scale_type)
	if _connection_state == ConnectionState.CONNECTED:
		_send_scale_to_engine()


## Send the project scale to the engine as a 12-bit pitch-class mask (bit 0 = C, 0 = no scale).
func _send_scale_to_engine() -> void:
	AudioEngineOSC.send("/project/scale", [get_scale().mask()])


## The project scale as a MusicalScale value.
func get_scale() -> MusicalScale:
	return MusicalScale.make(scale_root, scale_type)


## The key in effect at `tick`: the base key before the first key change (spec 034).
func get_scale_at_tick(tick: int) -> MusicalScale:
	return key_change_map.scale_at_tick(tick, scale_root, scale_type)


## Set a clip_editor_view flag.
func set_clip_editor_view(key: String, value: bool) -> void:
	if clip_editor_view.get(key, false) == value:
		return
	clip_editor_view[key] = value
	clip_editor_view_changed.emit(key, value)


## Current clip_editor_view flag; unknown keys read as off.
func get_clip_editor_view(key: String) -> bool:
	return bool(clip_editor_view.get(key, false))


## True when `track` may live under `new_parent_id` (-1 = root): not inside its own subtree, the
## parent holds tracks, and an aux return stays under its source.
func can_place_track(track: Track, new_parent_id: int) -> bool:
	if track == null:
		return false
	if new_parent_id == track.id:
		return false
	if track_is_in_subtree(new_parent_id, track):
		return false

	if new_parent_id >= 0:
		var new_parent := get_track_by_id(new_parent_id)
		if new_parent == null or not new_parent.can_contain_tracks():
			return false

	var mixer := get_track_mixer_channel(track)
	if mixer and mixer.is_aux_return():
		var source_ch := get_channel_by_id(mixer.parent_channel_id)
		var source_track := get_channel_paired_track(source_ch) if source_ch else null
		if source_track and new_parent_id != source_track.id:
			return false
	return true


## Move `track` under `new_parent_id`, sitting after `after_sibling` (null = first child / first root).
func place_track(track: Track, new_parent_id: int, after_sibling: Track = null) -> bool:
	if track == null:
		return false
	if after_sibling == track:
		return false
	if not can_place_track(track, new_parent_id):
		return false

	if after_sibling != null and after_sibling.parent_track_id != new_parent_id:
		return false

	if _track_already_placed(track, new_parent_id, after_sibling):
		return false

	begin_track_layout_batch()

	var old_parent_id := track.parent_track_id
	if old_parent_id >= 0:
		var old_parent := get_track_by_id(old_parent_id)
		if old_parent:
			old_parent.child_track_ids.erase(track.id)

	track.parent_track_id = new_parent_id

	var siblings: Array[Track] = []
	for t in tracks:
		if t != track and t.parent_track_id == new_parent_id:
			siblings.append(t)
	siblings.sort_custom(func(a, b): return a.order < b.order)

	var new_order: Array[Track] = []
	if after_sibling == null:
		new_order.append(track)
		new_order.append_array(siblings)
	else:
		var inserted := false
		for sibling in siblings:
			new_order.append(sibling)
			if sibling == after_sibling:
				new_order.append(track)
				inserted = true
		if not inserted:
			new_order.append(track)

	for i in range(new_order.size()):
		new_order[i].order = i

	_sync_track_child_ids(new_parent_id)
	if old_parent_id != new_parent_id:
		_renumber_siblings(old_parent_id)
		_sync_track_child_ids(old_parent_id)
		if not _track_nest_syncing:
			_sync_channel_nest_for_track_move(track, old_parent_id, new_parent_id, after_sibling)
		sync_subtree_hierarchy_routing(track)
	elif not _track_nest_syncing:
		_sync_channel_order_for_track(track, new_parent_id, after_sibling)
	if not _track_nest_syncing and (new_parent_id < 0 or old_parent_id < 0):
		sync_root_channel_order_from_tracks()

	end_track_layout_batch()
	return true


## Restore parent/order/children from a TrackReorderCommand snapshot.
func apply_track_layout(layout: Dictionary) -> void:
	if layout.is_empty():
		return
	begin_track_layout_batch()
	for track in tracks:
		if not layout.has(track.id):
			continue
		var entry: Dictionary = layout[track.id]
		var child_ids: Array[int] = []
		child_ids.assign(entry["child_track_ids"])
		track.child_track_ids = child_ids
		track.parent_track_id = entry["parent_track_id"]
		track.order = entry["order"]
	var restored_channel_fields := false
	for track in tracks:
		if not layout.has(track.id):
			continue
		var entry: Dictionary = layout[track.id]
		var ch := get_track_mixer_channel(track)
		if ch == null:
			continue
		if entry.has("channel_parent_id"):
			ch.parent_channel_id = int(entry["channel_parent_id"])
			restored_channel_fields = true
		if entry.has("channel_child_ids"):
			var ch_child_ids: Array[int] = []
			ch_child_ids.assign(entry["channel_child_ids"])
			ch.child_channel_ids = ch_child_ids
			restored_channel_fields = true
		if entry.has("output_channel_id"):
			var out_id: int = int(entry["output_channel_id"])
			if out_id >= 0 and ch.output_channel_id != out_id:
				ch.set_route(out_id)
			restored_channel_fields = true
		ch.notify_hierarchy_changed()
	if not restored_channel_fields:
		for track in tracks:
			sync_track_hierarchy_routing(track)
	sync_root_channel_order_from_tracks()
	end_track_layout_batch()


## True if `maybe_descendant_id` is `root` or nested under it.
func track_is_in_subtree(maybe_descendant_id: int, root: Track) -> bool:
	if root == null:
		return false
	return _id_in_subtree(maybe_descendant_id, root.id, func(id: int) -> int:
		var node := get_track_by_id(id)
		return node.parent_track_id if node else -1
	)


## Walk parents from `id` via `parent_of(id) -> parent id (-1 at the root)`; true on reaching `root_id`.
## Stops on a cycle.
static func _id_in_subtree(id: int, root_id: int, parent_of: Callable) -> bool:
	var visited: Dictionary = {}
	var walk_id := id
	while walk_id >= 0:
		if walk_id == root_id:
			return true
		if visited.has(walk_id):
			return false
		visited[walk_id] = true
		walk_id = int(parent_of.call(walk_id))
	return false


## True if `track` already sits after `after_sibling` under `new_parent_id`.
func _track_already_placed(track: Track, new_parent_id: int, after_sibling: Track) -> bool:
	if track.parent_track_id != new_parent_id:
		return false
	var previous: Track = null
	for sibling in _sorted_track_siblings(new_parent_id):
		if sibling == track:
			return previous == after_sibling
		previous = sibling
	return false


## Keep a parent's child_track_ids in sibling order.
func _sync_track_child_ids(parent_id: int) -> void:
	if parent_id < 0:
		return
	var parent := get_track_by_id(parent_id)
	if parent == null or not parent.can_contain_tracks():
		return
	var ids: Array[int] = []
	for child in get_track_children(parent):
		ids.append(child.id)
	parent.child_track_ids = ids


## True when `child` may nest under mixer `parent` (not bus/master, no cycles).
func can_nest_channel(child: Channel, parent: Channel, after_sibling: Channel = null) -> bool:
	if child == null or parent == null:
		return false
	if child.is_master or parent.is_master:
		return false
	if child.is_bus or parent.is_bus:
		return false
	if child.id == parent.id:
		return false
	if child.is_aux_return() and child.parent_channel_id >= 0 and parent.id != child.parent_channel_id:
		return false
	if channel_is_in_subtree(parent.id, child):
		return false
	if after_sibling != null and after_sibling.parent_channel_id != parent.id and after_sibling != child:
		return false
	return true


## Nest `child` under `parent`, after `after_sibling` (null = first). Locks route to parent.
func nest_channel(child: Channel, parent: Channel, after_sibling: Channel = null) -> bool:
	if not can_nest_channel(child, parent, after_sibling):
		return false

	var old_parent_id := child.parent_channel_id
	if old_parent_id >= 0 and old_parent_id != parent.id:
		var old_parent := get_channel_by_id(old_parent_id)
		if old_parent:
			old_parent.child_channel_ids.erase(child.id)
			old_parent.notify_hierarchy_changed()

	child.parent_channel_id = parent.id
	_insert_child_channel_id(parent, child.id, after_sibling)
	if child.output_channel_id != parent.id:
		child.set_route(parent.id)
	child.notify_hierarchy_changed()
	parent.notify_hierarchy_changed()

	if not _channel_nest_syncing:
		var child_track := get_channel_paired_track(child)
		var parent_track := get_channel_paired_track(parent)
		if child_track and parent_track:
			var after_track := get_channel_paired_track(after_sibling) if after_sibling else null
			_track_nest_syncing = true
			place_track(child_track, parent_track.id, after_track)
			_track_nest_syncing = false
	return true


## Un-nest `child` to mixer root and route to enclosing Folder Bus or Master.
func unnest_channel(child: Channel) -> bool:
	if child == null or child.parent_channel_id < 0:
		return false
	var old_parent := get_channel_by_id(child.parent_channel_id)
	child.parent_channel_id = -1
	if old_parent:
		old_parent.child_channel_ids.erase(child.id)
		old_parent.notify_hierarchy_changed()

	var paired := get_channel_paired_track(child)
	var bus := get_enclosing_folder_bus(paired) if paired else null
	var target_id := bus.id if bus else 1
	if child.output_channel_id != target_id:
		child.set_route(target_id)
	child.notify_hierarchy_changed()

	if not _channel_nest_syncing and paired:
		var old_group_track := get_channel_paired_track(old_parent) if old_parent else null
		var new_parent_id := old_group_track.parent_track_id if old_group_track else -1
		_track_nest_syncing = true
		place_track(paired, new_parent_id, old_group_track)
		_track_nest_syncing = false
	return true


## Direct mixer children of `ch` in fold-out order.
func get_channel_children(ch: Channel) -> Array[Channel]:
	var children: Array[Channel] = []
	if ch == null:
		return children
	for child_id in ch.child_channel_ids:
		var child := get_channel_by_id(child_id)
		if child:
			children.append(child)
	return children


## True if `maybe_descendant_id` is `root` or nested under it in the channel tree.
func channel_is_in_subtree(maybe_descendant_id: int, root: Channel) -> bool:
	if root == null:
		return false
	return _id_in_subtree(maybe_descendant_id, root.id, func(id: int) -> int:
		var node := get_channel_by_id(id)
		return node.parent_channel_id if node else -1
	)


## True when audio leaving channel `from_id` reaches channel `to_id` through output routes and
## sends above -inf (a send at -inf is no edge, in the engine too). A new route or send from
## `to_id` to `from_id` would then close a loop.
func feeds_into(from_id: int, to_id: int) -> bool:
	var visited: Dictionary = {}
	var stack: Array[int] = [from_id]
	while not stack.is_empty():
		var id: int = stack.pop_back()
		if id == to_id:
			return true
		if visited.has(id):
			continue
		visited[id] = true
		var node := get_channel_by_id(id)
		if node == null or node.is_master:
			continue
		stack.append(node.output_channel_id)
		for send in node.send_channels:
			if send.is_live():
				stack.append(send.target_channel_id)
	return false


## Insert `child_id` into `parent.child_channel_ids` after `after_sibling` (null = first).
func _insert_child_channel_id(parent: Channel, child_id: int, after_sibling: Channel) -> void:
	parent.child_channel_ids.erase(child_id)
	if after_sibling == null:
		parent.child_channel_ids.insert(0, child_id)
		return
	var idx := parent.child_channel_ids.find(after_sibling.id)
	if idx >= 0:
		parent.child_channel_ids.insert(idx + 1, child_id)
	else:
		parent.child_channel_ids.append(child_id)


## When a track moves into/out of a mix parent, nest or unnest its mixer channel.
func _sync_channel_nest_for_track_move(
	track: Track,
	_old_parent_id: int,
	new_parent_id: int,
	_after_sibling: Track
) -> void:
	var ch := get_track_mixer_channel(track)
	if ch == null:
		return
	_channel_nest_syncing = true
	var new_parent := get_track_by_id(new_parent_id)
	var parent_ch := get_track_mixer_channel(new_parent) if new_parent else null
	var after_ch := _nested_channel_before(track, parent_ch) if parent_ch else null
	if parent_ch != null and can_nest_channel(ch, parent_ch, after_ch):
		nest_channel(ch, parent_ch, after_ch)
	elif ch.parent_channel_id >= 0 and not ch.is_aux_return():
		unnest_channel(ch)
	_channel_nest_syncing = false


## Mixer sibling for `track`'s strip under `parent_ch`: the channel of the nearest earlier track
## sibling that is actually nested there (bare tracks and shared strips are skipped), or null.
func _nested_channel_before(track: Track, parent_ch: Channel) -> Channel:
	if track == null or parent_ch == null:
		return null
	var own := get_track_mixer_channel(track)
	var previous: Channel = null
	for sibling in _sorted_track_siblings(track.parent_track_id):
		if sibling == track:
			return previous
		var sib_ch := get_track_mixer_channel(sibling)
		if sib_ch and sib_ch != own and sib_ch.parent_channel_id == parent_ch.id:
			previous = sib_ch
	return previous


## Reassign root channels' mixer `order` so they follow the arranger order of their root tracks.
## Channels without a root track keep their slots; only the tracked channels are permuted.
func sync_root_channel_order_from_tracks() -> void:
	var chans: Array[Channel] = []
	for track in _sorted_track_siblings(-1):
		var ch := get_track_mixer_channel(track)
		if ch and ch.parent_channel_id < 0 and not ch.is_master and not chans.has(ch):
			chans.append(ch)
	var slots: Array[int] = []
	for ch in chans:
		slots.append(ch.order)
	slots.sort()
	var changed := false
	for i in chans.size():
		if chans[i].order != slots[i]:
			chans[i].order = slots[i]
			changed = true
	if changed:
		channel_order_synced.emit()


## Reassign root tracks' `order` so they follow the mixer order of their root channels (the
## reverse of sync_root_channel_order_from_tracks). Tracks without a root channel keep their slots.
func sync_root_track_order_from_channels() -> void:
	var pairs: Array = []
	for track in _sorted_track_siblings(-1):
		var ch := get_track_mixer_channel(track)
		if ch and ch.parent_channel_id < 0 and not ch.is_master:
			pairs.append([track, ch])
	var by_channel := pairs.duplicate()
	by_channel.sort_custom(func(a, b): return a[1].order < b[1].order if a[1].order != b[1].order else a[1].id < b[1].id)
	var slots: Array[int] = []
	for pair in pairs:
		slots.append(pair[0].order)
	slots.sort()
	var changed := false
	for i in by_channel.size():
		var t: Track = by_channel[i][0]
		if t.order != slots[i]:
			t.order = slots[i]
			changed = true
	if changed:
		tracks_layout_changed.emit()


## Keep mixer sibling order in sync when reordering under the same mix parent.
func _sync_channel_order_for_track(track: Track, new_parent_id: int, _after_sibling: Track) -> void:
	var parent_track := get_track_by_id(new_parent_id)
	var parent_ch := get_track_mixer_channel(parent_track)
	var child_ch := get_track_mixer_channel(track)
	if parent_ch == null or child_ch == null:
		return
	if child_ch.parent_channel_id != parent_ch.id:
		return
	var after_ch := _nested_channel_before(track, parent_ch)
	_insert_child_channel_id(parent_ch, child_ch.id, after_ch)
	parent_ch.notify_hierarchy_changed()


## Rebuild child_channel_ids from parent_channel_id when a save omitted the array.
func _rebuild_channel_child_ids_from_parents() -> void:
	var children_by_parent: Dictionary = {}
	for ch in channels:
		if ch.parent_channel_id < 0:
			continue
		if not children_by_parent.has(ch.parent_channel_id):
			children_by_parent[ch.parent_channel_id] = []
		children_by_parent[ch.parent_channel_id].append(ch.id)
	for parent_id in children_by_parent:
		var parent := get_channel_by_id(int(parent_id))
		if parent == null:
			continue
		if not parent.child_channel_ids.is_empty():
			continue
		var ids: Array[int] = []
		ids.assign(children_by_parent[parent_id])
		parent.child_channel_ids = ids


func _renumber_siblings(parent_id: int) -> void:
	"""Renumber all tracks with the same parent to have sequential order."""
	var siblings := _sorted_track_siblings(parent_id)
	for i in range(siblings.size()):
		siblings[i].order = i


# ============================================================================
# SERIALIZATION
# ============================================================================

# Serialize to JSON
## Ask every loaded CLAP plugin for its current state so `to_json()` saves it. Waits until all of
## them answered or `timeout_sec` passed; a plugin that didn't answer keeps its last saved state.
func refresh_plugin_states(timeout_sec: float = 3.0) -> void:
	var roots: Array = []
	for channel in channels:
		roots.append_array(channel.devices)
	await DeviceInstance.refresh_plugin_states(roots, timeout_sec)


## Track ID -> true for every track in the project.
func _track_id_set() -> Dictionary:
	var ids := {}
	for track in tracks:
		ids[track.id] = true
	return ids


func to_json() -> Dictionary:
	# Serialize clip pool
	var clips_array = []
	logger.info("[Project] Serializing %d clips from pool: %s" % [clips.size(), str(clips.keys())])
	for clip_id in clips.keys():
		logger.info("[Project] Serializing clip: %s" % clip_id)
		clips_array.append(clips[clip_id].to_json())

	var data := {
		"format_version": FORMAT_VERSION,
		"tempo": tempo,
		"time_numerator": time_numerator,
		"time_denominator": time_denominator,
		"ppq": ppq,
		"sample_rate": sample_rate,
		"project_name": project_name,
		"created_date": created_date,
		"modified_date": modified_date,
		"next_channel_id": next_channel_id,
		"next_track_id": next_track_id,
		"next_note_id": next_note_id,
		"next_marker_id": next_marker_id,
		"markers": markers.map(func(m): return m.to_json()),
		"loop": {"enabled": loop_enabled, "start": loop_start_ticks, "end": loop_end_ticks,
				"follows_selection": loop_follows_selection},
		"ruler_lanes": ruler_lanes.duplicate(),
		"tempo_map": tempo_map.to_json(),
		"time_signature_map": time_signature_map.to_json(),
		"key_changes": key_change_map.to_json(),
		"visibility_presets": visibility_presets.to_json(_track_id_set()),
		"arranger_view": arranger_view.duplicate(),
		"mixer_view": mixer_view.duplicate(),
		"scale": {"root": scale_root, "type": scale_type},
		"clip_editor_view": clip_editor_view.duplicate(),
		"clips": clips_array,
		"channels": channels.map(func(c): return c.to_json()),
		"tracks": tracks.map(func(t): return t.to_json())
	}
	if uses_stage():
		data["stage"] = stage.to_json()
	if metronome.has_edits():
		data["metronome"] = metronome.to_json()
	return data


# Deserialize from JSON
static func from_json(data: Dictionary) -> Project:
	var project = Project.new()
	# Missing = version 1 (notes stored `velocity` as 0-127; MidiNoteData.from_json migrates by key).
	project.format_version = int(data.get("format_version", 1))
	project.tempo = data.get("tempo", 120.0)
	project.time_numerator = data.get("time_numerator", 4)
	project.time_denominator = data.get("time_denominator", 4)
	project.ppq = data.get("ppq", 960)
	project.sample_rate = data.get("sample_rate", 48000)
	project.project_name = data.get("project_name", "Untitled")
	project.created_date = data.get("created_date", 0)
	project.modified_date = data.get("modified_date", 0)

	# Restore ID counters
	project.next_channel_id = data.get("next_channel_id", 2)
	project.next_track_id = data.get("next_track_id", 0)
	project.next_note_id = data.get("next_note_id", 1)
	project.next_marker_id = data.get("next_marker_id", 1)

	var saved_lanes: Dictionary = data.get("ruler_lanes", {})
	for lane in project.ruler_lanes:
		project.ruler_lanes[lane] = bool(saved_lanes.get(lane, project.ruler_lanes[lane]))
	project.tempo_map = TempoMap.from_json(data.get("tempo_map", []))
	project.time_signature_map = TimeSignatureMap.from_json(data.get("time_signature_map", []))
	project.key_change_map = KeyChangeMap.from_json(data.get("key_changes", []))
	project.visibility_presets = VisibilityPresets.from_json(data.get("visibility_presets", {}))
	var saved_view: Dictionary = data.get("arranger_view", {})
	for key in project.arranger_view:
		# Fall back to this build's default per key, so a project saved before a flag existed
		# (e.g. "automation_follows_clips") loads with that flag's default, not `true`.
		project.arranger_view[key] = bool(saved_view.get(key, project.arranger_view[key]))
	var saved_mixer_view: Dictionary = data.get("mixer_view", {})
	for key in project.mixer_view:
		project.mixer_view[key] = bool(saved_mixer_view.get(key, project.mixer_view[key]))
	var saved_scale: Dictionary = data.get("scale", {})
	var loaded_scale := MusicalScale.make(int(saved_scale.get("root", 0)), str(saved_scale.get("type", "none")))
	project.scale_root = loaded_scale.root
	project.scale_type = loaded_scale.type_id
	var saved_editor_view: Dictionary = data.get("clip_editor_view", {})
	for key in project.clip_editor_view:
		project.clip_editor_view[key] = bool(saved_editor_view.get(key, project.clip_editor_view[key]))

	var saved_loop: Dictionary = data.get("loop", {})
	project.loop_enabled = bool(saved_loop.get("enabled", false))
	project.loop_start_ticks = int(saved_loop.get("start", 0))
	project.loop_end_ticks = int(saved_loop.get("end", 0))
	project.loop_follows_selection = bool(saved_loop.get("follows_selection", false))
	if not project.has_loop_region():
		project.loop_enabled = false
		project.loop_start_ticks = 0
		project.loop_end_ticks = 0

	project.markers.clear()
	for marker_data in data.get("markers", []):
		project.markers.append(SongMarker.from_json(marker_data))

	# Load clip pool (must load before tracks, since tracks reference clips)
	project.clips.clear()
	for clip_data in data.get("clips", []):
		var clip = Clip.from_json(clip_data)
		project.clips[clip.id] = clip
		project._adopt_clip_note_ids(clip)

	# Clear default master and load channels
	project.channels.clear()
	if data.get("stage") is Dictionary:
		project.stage.load_json(data["stage"])
	if data.get("metronome") is Dictionary:
		project.metronome.load_json(data["metronome"])
	var migrate_scales: bool = project.format_version < 3
	for channel_data in data.get("channels", []):
		if migrate_scales:
			for device_data in channel_data.get("devices", []):
				DeviceInstance.migrate_scale_catalogue(device_data)
		var channel := Channel.from_json(channel_data)
		channel.set_project(project)
		project.channels.append(channel)

	# Guard against a stale/missing next_channel_id counter: never hand out
	# an ID that's already in use (e.g. from an older save with no counter).
	for existing_channel in project.channels:
		if existing_channel and existing_channel.id >= project.next_channel_id:
			project.next_channel_id = existing_channel.id + 1

	# Load tracks
	for track_data in data.get("tracks", []):
		var track = Track.from_json(track_data)
		# Resolve clip references for clip instances
		for instance in track.clip_instances:
			instance.clip = project.get_clip(instance.clip_id)
		
		# Set project reference for channel linking (BEFORE adding to array)
		track.set_project_ref(project)
		
		# Append directly to avoid triggering track_added signal during load
		# (signals will be connected when project is activated in Editor)
		project.tracks.append(track)
	project.mark_instance_counts_dirty()

	# Stored IDs of tracks the file no longer has are dropped now that the tracks are loaded.
	project.visibility_presets.prune(project._track_id_set())
	_relink_folder_buses(project)
	_migrate_slot_automation(project)
	if migrate_scales:
		_migrate_scale_type_automation(project)
	_migrate_cc_automation(project)
	project._rebuild_channel_child_ids_from_parents()
	# Before ensure_all, so pad returns re-syncing their names see an already unique namespace.
	project.dedupe_names()
	AuxReturnSync.ensure_all(project)
	return project


## Devices wrapped into slot chains on load (see SlotChain) sit one level deeper: point automation
## lanes that drove them, or anything inside them, through the new slot chain.
static func _migrate_slot_automation(project: Project) -> void:
	for track in project.tracks:
		var ch: Channel = track.get_linked_channel() if track else null
		if ch == null or ch.migrated_slot_paths.is_empty():
			continue
		for lane in track.automation_lanes:
			var target: AutomationTarget = lane.target
			if target == null or (target.kind != AutomationTarget.Kind.DEVICE_PARAM
					and target.kind != AutomationTarget.Kind.DEVICE_MODULATOR_PARAM):
				continue
			for wrapped in ch.migrated_slot_paths:
				if target.device_path.size() >= wrapped.size() and target.device_path.slice(0, wrapped.size()) == wrapped:
					target.device_path.insert(wrapped.size(), 0)
					break
	for ch in project.channels:
		ch.migrated_slot_paths.clear()


## Spec 038: lanes automating a Transpose's Scale Type (param 12) hold values for the 12-entry
## enum; remap their points to the current one. Runs once, for projects saved before format 3.
static func _migrate_scale_type_automation(project: Project) -> void:
	for track in project.tracks:
		var ch: Channel = track.get_linked_channel() if track else null
		if ch == null:
			continue
		for lane in track.automation_lanes:
			var target: AutomationTarget = lane.target
			if target == null or target.kind != AutomationTarget.Kind.DEVICE_PARAM \
					or target.param_id != DeviceInstance.TRANSPOSE_SCALE_TYPE_PARAM:
				continue
			var instance: Object = target.resolve(ch)
			if instance == null or instance.device == null \
					or instance.device.device_id != DeviceInstance.TRANSPOSE_DEVICE_ID:
				continue
			for point in lane.points:
				point.value = MusicalScale.migrate_v1_type_norm(point.value)


## Rewrite saved lanes that drove an SFZ sampler's controller parameter (`device/…/param/N`,
## any depth) into `channel/cc/N` lanes (spec 030). Points, curves, colour and bypass state are
## untouched; only the target changes. A lane that would collide with another lane already
## driving the same controller is dropped with a warning (REQ-011: one lane per controller).
static func _migrate_cc_automation(project: Project) -> void:
	for track in project.tracks:
		if track == null:
			continue
		var ch: Channel = track.get_linked_channel() if track else null
		if ch == null:
			continue
		var owned: Dictionary = {}
		for lane in track.automation_lanes:
			if lane.target != null and lane.target.kind == AutomationTarget.Kind.MIDI_CC:
				owned[lane.target.cc] = true
		var drop: Array = []
		for lane in track.automation_lanes:
			var target: AutomationTarget = lane.target
			if target == null or target.kind != AutomationTarget.Kind.DEVICE_PARAM:
				continue
			var instance: Object = target.resolve(ch)
			if instance == null or not _is_sfz_sampler(instance):
				continue
			var param: Object = instance.get_parameter(target.param_id)
			if param == null or not instance.is_controller_parameter(param):
				continue
			if owned.has(target.param_id):
				push_warning("[Project] Dropping duplicate CC%d automation lane %s on track '%s'" % [
					target.param_id, lane.id, track.name])
				drop.append(lane)
				continue
			owned[target.param_id] = true
			lane.target = AutomationTarget.midi_cc(target.param_id)
			logger.info("[Project] Migrated lane %s on '%s' from device param %d to channel/cc/%d" % [
				lane.id, track.name, target.param_id, target.param_id])
		for lane in drop:
			track.automation_lanes.erase(lane)


static func _is_sfz_sampler(instance: Object) -> bool:
	return instance.device != null and instance.device.device_id == "sonara.builtin.sfizz"


## Re-bind folder and group tracks to their mixer channels after load.
static func _relink_folder_buses(project: Project) -> void:
	for track in project.tracks:
		if track == null:
			continue
		if track.type != Track.TrackType.FOLDER and track.type != Track.TrackType.GROUP:
			continue
		track.set_project_ref(project)
		var ch := track.get_linked_channel()
		logger.info("[Project] Loaded %s '%s' (id %d) channel=%s default_channel_id=%d" % [
			"Group" if track.is_group() else "folder",
			track.name,
			track.id,
			("%d" % ch.id) if ch else "none",
			track.default_channel_id
		])


# ============================================================================
# START POSITION
# ============================================================================

func set_start_position(ticks: int) -> void:
	"""Set the playback start position in ticks."""
	start_position_ticks = ticks
	start_position_changed.emit(ticks)


# ============================================================================
# LOOP REGION
# ============================================================================

func has_loop_region() -> bool:
	return loop_end_ticks > loop_start_ticks


## Set the loop region. The end is kept at least one beat after the start.
func set_loop_region(start: int, end: int) -> void:
	start = maxi(0, start)
	end = maxi(end, start + get_ticks_per_beat())
	if start == loop_start_ticks and end == loop_end_ticks:
		return
	loop_start_ticks = start
	loop_end_ticks = end
	_loop_modified()


## Turn looping on or off. Turning it on without a region does nothing: callers create the
## region first (see Editor.toggle_loop). Returns the resulting on/off state.
func set_loop_enabled(enabled: bool) -> bool:
	enabled = enabled and has_loop_region()
	if enabled != loop_enabled:
		loop_enabled = enabled
		_loop_modified()
	return loop_enabled


func set_loop_follows_selection(follows: bool) -> void:
	if follows == loop_follows_selection:
		return
	loop_follows_selection = follows
	loop_follow_changed.emit(follows)


## Drag one loop edge to `ticks`, never crossing the other edge (one beat minimum length).
func move_loop_edge(is_end: bool, ticks: int) -> void:
	if not has_loop_region():
		return
	var beat := get_ticks_per_beat()
	if is_end:
		set_loop_region(loop_start_ticks, maxi(ticks, loop_start_ticks + beat))
	else:
		set_loop_region(mini(ticks, loop_end_ticks - beat), loop_end_ticks)


func _loop_modified() -> void:
	_sync_loop_to_engine()
	loop_changed.emit(loop_enabled, loop_start_ticks, loop_end_ticks)


# ============================================================================
# MARKERS
# ============================================================================

## Add a marker to the project and emit marker_added.
func add_marker(marker: SongMarker) -> void:
	if marker == null or markers.has(marker):
		return
	markers.append(marker)
	marker_added.emit(marker)


## Remove a marker from the project and emit marker_removed.
func remove_marker(marker: SongMarker) -> void:
	if marker == null:
		return
	var idx := markers.find(marker)
	if idx < 0:
		return
	markers.remove_at(idx)
	marker_removed.emit(marker)


## Create a new marker at the given tick range with a random color.
func create_marker(start_ticks: int, duration_ticks: int, marker_name: String = "Marker") -> SongMarker:
	var marker := SongMarker.new()
	marker.id = next_marker_id
	next_marker_id += 1
	marker.name = marker_name
	marker.start_ticks = maxi(0, start_ticks)
	marker.duration_ticks = maxi(get_ticks_per_beat(), duration_ticks)
	marker.color = _generate_random_color()
	return marker


func get_ticks_per_beat() -> int:
	return GridHelper.beat_ticks(ppq, time_denominator)

# ============================================================================
# HELPERS
# ============================================================================

func _generate_random_color() -> Color:
	"""Generate a pleasant random color for new channels/tracks."""
	var hue = randf()
	var saturation = randf_range(0.5, 0.8)
	var value = randf_range(0.3, 0.6)
	return Color.from_hsv(hue, saturation, value)
