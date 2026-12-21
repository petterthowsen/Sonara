# SliceDialog.gd
# Slice… for audio clips (spec 060): Strip silence or Split at transients, with a live preview of
# the first instance's played part and the number of pieces Apply would make. Envelopes are read
# once on open and detection re-runs on every setting change, both on the WorkerThreadPool; a
# generation number drops stale results. Apply replaces every changed instance by its pieces as
# one "Slice Clips" undo step and remembers the settings in the `slice_dialog` config key.
class_name SliceDialog extends ConfirmationDialog

static var logger := Log.make("SliceDialog")

## Apply made these pieces (the Timeline selects them).
signal applied(pieces: Array[ClipInstance])

const CONFIG_KEY := "slice_dialog"
const MAX_PIECES := 1000

@onready var mode_control: SegmentedControl = %Mode
@onready var strip_settings: Control = %StripSettings
@onready var transient_settings: Control = %TransientSettings
@onready var threshold: SpinBox = %Threshold
@onready var min_silence: SpinBox = %MinSilence
@onready var min_sound: SpinBox = %MinSound
@onready var pre_roll: SpinBox = %PreRoll
@onready var release: SpinBox = %Release
@onready var close_gaps: CheckBox = %CloseGaps
@onready var sensitivity: SpinBox = %Sensitivity
@onready var min_spacing: SpinBox = %MinSpacing
@onready var edge_fade: SpinBox = %EdgeFade
@onready var preview: WaveformView = %Preview
@onready var markers: SliceMarkerOverlay = %Markers
@onready var summary: Label = %Summary
@onready var debounce: Timer = %Debounce

## Read envelopes and detect on the calling thread instead of the worker pool (tests).
var synchronous := false

var project: Project = null
## Instances that will be sliced: audio, unlooped, waveform loaded.
var targets: Array[ClipInstance] = []
## Selected instances left out (looped or no waveform data).
var skipped := 0
## Per target: song-tick ranges to keep from the last detection, or null before it.
var results: Array = []

var _infos: Array[Dictionary] = []
var _envelopes: Array = []
var _loaded := false
var _open_id := 0
var _generation := 0
## Generation of the detection `results` come from.
var _shown_generation := -1
var _tasks: Array[int] = []
var _syncing := false


func _ready() -> void:
	preview.channel_mode = WaveformView.ChannelMode.MONO_SUM
	mode_control.selected_changed.connect(func(_i): _on_setting_changed())
	for spin: SpinBox in [threshold, min_silence, min_sound, pre_roll, release, sensitivity, min_spacing, edge_fade]:
		spin.value_changed.connect(func(_v): _on_setting_changed())
	close_gaps.toggled.connect(func(_on): _on_setting_changed())
	debounce.timeout.connect(_detect)
	confirmed.connect(_on_confirmed)
	markers.resized.connect(_update_preview)


func _exit_tree() -> void:
	for id in _tasks:
		WorkerThreadPool.wait_for_task_completion(id)
	_tasks.clear()


## Open for `instances` of `p_project`: keep the sliceable ones, read their envelopes and show
## the last-applied settings.
func open_for(instances: Array[ClipInstance], p_project: Project) -> void:
	project = p_project
	targets.clear()
	_infos.clear()
	skipped = 0
	for inst in instances:
		var info := ClipSliceActions.played_blocks(inst, project)
		if info.is_empty() or int(info.block_count) <= 0:
			skipped += 1
			continue
		targets.append(inst)
		_infos.append(info)
	results.clear()
	results.resize(targets.size())
	_envelopes.clear()
	_loaded = false
	_open_id += 1
	_generation += 1
	set_settings(saved_settings())
	_update_preview()
	_update_summary()
	if not synchronous:
		popup_centered()
	if targets.is_empty():
		return
	var infos := _infos.duplicate(true)
	if synchronous:
		_on_envelopes_loaded(_open_id, _read_envelopes(infos))
	else:
		_track_task(WorkerThreadPool.add_task(_load_task.bind(_open_id, infos), false, "Slice envelopes"))


## The settings last applied, filled up with the defaults.
static func saved_settings() -> Dictionary:
	var stored = Sonara.get_config(CONFIG_KEY, {})
	return AudioSlicer.with_defaults(stored if stored is Dictionary else {})


## The settings the controls show.
func current_settings() -> Dictionary:
	return {
		"mode": AudioSlicer.Mode.TRANSIENTS if mode_control.selected == 1 else AudioSlicer.Mode.STRIP_SILENCE,
		"threshold_db": threshold.value,
		"min_silence_ms": min_silence.value,
		"min_sound_ms": min_sound.value,
		"pre_roll_ms": pre_roll.value,
		"release_ms": release.value,
		"close_gaps": close_gaps.button_pressed,
		"sensitivity": sensitivity.value,
		"min_spacing_ms": min_spacing.value,
		"edge_fade_ms": edge_fade.value,
	}


## Show `settings` in the controls without re-running detection for each one.
func set_settings(settings: Dictionary) -> void:
	var s := AudioSlicer.with_defaults(settings)
	_syncing = true
	mode_control.selected = 1 if int(s.mode) == AudioSlicer.Mode.TRANSIENTS else 0
	threshold.value = float(s.threshold_db)
	min_silence.value = float(s.min_silence_ms)
	min_sound.value = float(s.min_sound_ms)
	pre_roll.value = float(s.pre_roll_ms)
	release.value = float(s.release_ms)
	close_gaps.button_pressed = bool(s.close_gaps)
	sensitivity.value = float(s.sensitivity)
	min_spacing.value = float(s.min_spacing_ms)
	edge_fade.value = float(s.edge_fade_ms)
	_syncing = false
	_update_mode_visibility()


func _is_transients() -> bool:
	return mode_control.selected == 1


func _update_mode_visibility() -> void:
	strip_settings.visible = not _is_transients()
	transient_settings.visible = _is_transients()


func _on_setting_changed() -> void:
	if _syncing:
		return
	_update_mode_visibility()
	if synchronous:
		_detect()
	else:
		debounce.start()


# ---------------------------------------------------------------------------
# Envelopes and detection
# ---------------------------------------------------------------------------

static func _read_envelopes(infos: Array) -> Array:
	var out: Array = []
	for info: Dictionary in infos:
		out.append(ClipSliceActions.read_envelope(info))
	return out


func _load_task(open_id: int, infos: Array) -> void:
	_on_envelopes_loaded.call_deferred(open_id, _read_envelopes(infos))


func _on_envelopes_loaded(open_id: int, envelopes: Array) -> void:
	_reap_tasks()
	if open_id != _open_id:
		return
	_envelopes = envelopes
	_loaded = true
	for i in envelopes.size():
		if (envelopes[i] as Dictionary).has("error"):
			logger.warn("Cannot read the waveform of %s: %s" % [_infos[i].path, envelopes[i].error])
			skipped += 1
	_detect()


## Per target, the block ranges to keep (null when its envelope could not be read). Thread-safe.
static func detect_blocks(envelopes: Array, infos: Array, settings: Dictionary) -> Array:
	var out: Array = []
	for i in envelopes.size():
		var env: Dictionary = envelopes[i]
		if env.has("error"):
			out.append(null)
			continue
		var seconds: float = infos[i].block_seconds
		if int(settings.mode) == AudioSlicer.Mode.TRANSIENTS:
			var cuts := AudioSlicer.transients(env.rms, seconds, settings)
			out.append(ClipSliceActions.cuts_to_ranges(cuts, int(env.block_count)))
		else:
			out.append(AudioSlicer.strip_silence(env.peak, seconds, settings))
	return out


func _detect() -> void:
	if not _loaded:
		return
	debounce.stop()
	_generation += 1
	var settings := current_settings()
	if synchronous:
		_on_detected(_generation, detect_blocks(_envelopes, _infos, settings))
		return
	_track_task(WorkerThreadPool.add_task(
			_detect_task.bind(_generation, _envelopes.duplicate(), _infos.duplicate(true), settings),
			false, "Slice detection"))


func _detect_task(generation: int, envelopes: Array, infos: Array, settings: Dictionary) -> void:
	_on_detected.call_deferred(generation, detect_blocks(envelopes, infos, settings))


func _on_detected(generation: int, block_results: Array) -> void:
	_reap_tasks()
	if generation != _generation:
		return
	_shown_generation = generation
	for i in targets.size():
		# An unreadable envelope gives no ranges: the instance is left alone.
		var r = block_results[i] if i < block_results.size() else null
		var typed: Array[Vector2i] = []
		if r != null:
			typed.assign(r)
		results[i] = ClipSliceActions.ranges_to_ticks(targets[i], _infos[i], typed)
	_update_summary()
	_update_preview()


## True once every target has a result for the current settings.
func is_ready() -> bool:
	return _loaded and debounce.is_stopped() and _shown_generation == _generation


func _track_task(id: int) -> void:
	_tasks.append(id)


## Free finished worker tasks.
func _reap_tasks() -> void:
	for i in range(_tasks.size() - 1, -1, -1):
		if WorkerThreadPool.is_task_completed(_tasks[i]):
			WorkerThreadPool.wait_for_task_completion(_tasks[i])
			_tasks.remove_at(i)


# ---------------------------------------------------------------------------
# Summary and preview
# ---------------------------------------------------------------------------

## Pieces Apply would make: the ranges of every instance that changes.
static func piece_count(p_targets: Array[ClipInstance], p_results: Array) -> int:
	var count := 0
	for i in p_targets.size():
		if i >= p_results.size() or p_results[i] == null:
			continue
		var ranges: Array[Vector2i] = []
		ranges.assign(p_results[i])
		if not ClipSliceActions.is_unchanged(p_targets[i], ranges):
			count += ranges.size()
	return count


## The summary line: piece count, skipped instances, or why Apply is off (REQ-003, REQ-011).
static func summary_text(pieces: int, clips: int, p_skipped: int, ready: bool) -> String:
	var text := ""
	if clips == 0:
		text = "Nothing to slice."
	elif not ready:
		text = "Analysing…"
	elif pieces == 0:
		text = "No cuts with these settings."
	elif pieces > MAX_PIECES:
		text = "%d pieces is too many (at most %d). Use less sensitive settings." % [pieces, MAX_PIECES]
	else:
		text = "%d %s from %d %s." % [pieces, "piece" if pieces == 1 else "pieces",
				clips, "clip" if clips == 1 else "clips"]
	if p_skipped > 0:
		text += " %d skipped (looped or waveform not loaded)." % p_skipped
	return text


## Apply is possible: at least one cut and at most MAX_PIECES pieces.
static func can_apply(pieces: int) -> bool:
	return pieces > 0 and pieces <= MAX_PIECES


func _update_summary() -> void:
	var ready := _loaded and not results.has(null)
	var count := piece_count(targets, results)
	summary.text = summary_text(count, targets.size(), skipped, ready)
	get_ok_button().disabled = not (ready and can_apply(count))


## Point the preview at the first target's played part and place the markers over it.
func _update_preview() -> void:
	if targets.is_empty():
		preview.data = null
		markers.set_markers(PackedFloat32Array(), [] as Array[Vector2])
		return
	var inst := targets[0]
	var info := _infos[0]
	var width := maxf(1.0, preview.size.x)
	var fpt := float(info.frames_per_tick)
	preview.data = inst.clip.audio_source.data
	preview.reverse = inst.reverse_enabled
	preview.start_frame = float(inst.clip_offset) * fpt
	preview.frames_per_pixel = float(inst.duration_ticks) * fpt / width
	var cuts := PackedFloat32Array()
	var dimmed: Array[Vector2] = []
	var ranges = results[0] if not results.is_empty() else null
	if ranges != null:
		var typed: Array[Vector2i] = []
		typed.assign(ranges)
		if not ClipSliceActions.is_unchanged(inst, typed):
			var scale := width / float(maxi(1, inst.duration_ticks))
			var x_of := func(tick: int) -> float: return float(tick - inst.start_ticks) * scale
			var cursor := inst.start_ticks
			for r in typed:
				if not _is_transients() and r.x > cursor:
					dimmed.append(Vector2(x_of.call(cursor), x_of.call(r.x)))
				if r.x > inst.start_ticks:
					cuts.append(x_of.call(r.x))
				if not _is_transients() and r.y < inst.get_end_ticks():
					cuts.append(x_of.call(r.y))
				cursor = r.y
			if not _is_transients() and cursor < inst.get_end_ticks():
				dimmed.append(Vector2(x_of.call(cursor), width))
	markers.set_markers(cuts, dimmed)


# ---------------------------------------------------------------------------
# Apply
# ---------------------------------------------------------------------------

func _on_confirmed() -> void:
	apply()


## Replace every changed target by its pieces as one "Slice Clips" step, remember the settings
## and emit `applied`. Returns the pieces (empty when nothing was applied).
func apply() -> Array[ClipInstance]:
	var made: Array[ClipInstance] = []
	if not _loaded:
		return made
	if not is_ready():
		# A setting changed after the last result: detect now so Apply matches the controls.
		_generation += 1
		_on_detected(_generation, detect_blocks(_envelopes, _infos, current_settings()))
	var settings := current_settings()
	if not can_apply(piece_count(targets, results)):
		return made
	var strip := int(settings.mode) == AudioSlicer.Mode.STRIP_SILENCE
	var cmds: Array[Command] = []
	for i in targets.size():
		if results[i] == null:
			continue
		var inst := targets[i]
		var ranges: Array[Vector2i] = []
		ranges.assign(results[i])
		if ClipSliceActions.is_unchanged(inst, ranges):
			continue
		var edge_ticks := FadeLabel.ticks_of(inst, "in", float(settings.edge_fade_ms) / 1000.0, project)
		var pieces := ClipSliceActions.pieces(inst, ranges, edge_ticks, strip,
				strip and bool(settings.close_gaps))
		cmds.append_array(ClipSliceActions.apply(inst, pieces))
		made.append_array(pieces)
	HistoryUtil.record_many("Slice Clips", cmds)
	Sonara.set_config(CONFIG_KEY, settings)
	Sonara.save_config()
	applied.emit(made)
	return made
