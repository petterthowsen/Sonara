## Offline render jobs (docs/analyze-plan.md Phase 2): starts `/render/start`, tracks the job by id
## and reports progress, completion or failure through signals. UI code (the export dialog) talks to
## this and never sends OSC itself.
##
## The engine runs one render at a time and silences live output while it runs, so `is_running`
## also tells the transport to stand down.
##
## `transport` is anything with `send(address, args)` and `listen(address, callback)`; it defaults to
## the AudioEngineOSC autoload and tests swap in a mock.
class_name RenderService extends Node

## The engine replied that the job started (first progress or immediate rejection come after).
signal job_started(job_id: String)
signal progress_changed(job_id: String, fraction: float)
## `paths` are the files written: the master first (when requested), then the stems in request order.
signal job_finished(job_id: String, paths: PackedStringArray)
## `error` is "cancelled" when the user cancelled.
signal job_failed(job_id: String, error: String)
signal running_changed(running: bool)
## A batch (`start_batch`, spec 061) is rendering job `index` (0-based) of `count`; `fraction` is
## the progress of the whole batch.
signal batch_progress(index: int, count: int, fraction: float)
## The batch ended. `paths` are the files of every job that completed, in job order; `error` is ""
## on success and CANCELLED on cancel; `failed_index` is the job that failed or was cancelled (-1
## when all completed).
signal batch_finished(paths: PackedStringArray, error: String, failed_index: int)

const CANCELLED := "cancelled"
const MAX_TAIL_SECONDS := 600.0
## Normalize target range, in dBFS (spec 061 REQ-010).
const MIN_NORMALIZE_DB := -24.0
const MAX_NORMALIZE_DB := 0.0
## An analysis job that reports no progress for this long is abandoned (engine not running, or hung).
const WATCHDOG_SECONDS := 30.0

## Emitted when any job ends, for `analyze()` to await: (job_id, error, paths). `error` is "" on success.
signal _settled(job_id: String, error: String, paths: PackedStringArray)

var logger := Log.make("RenderService")

var transport: Object = null
var is_running := false
var current_job_id := ""
var progress := 0.0
## Why the last `start` / `start_analysis` returned "".
var last_error := ""

var _counter := 0
var _activity := 0
var _last_settled: Array = []
var _listening := false

## The running batch: its jobs, the one rendering now, and the files completed so far.
var _batch_jobs: Array = []
var _batch_index := -1
var _batch_paths := PackedStringArray()
var _batch_cancelled := false


func _ready() -> void:
	_ensure_transport()


## Start a render. Returns the job id, or "" when the request was rejected (the reason is also
## emitted through `job_failed` with an empty id).
##
## `options` keys:
##   start_tick, end_tick (int, required, end exclusive)
##   tail_seconds (float, default 0), until_silent (bool, default false)
##   master_path (String, "" for none), bit_depth (16, 24 or 32; default 24)
##   stems: Array of {"channel_id": int, "path": String}
## Spec 061 (clip export and per-file options):
##   solo_instance: {"track_id": int, "instance_id": String}: only this clip instance plays
##   pre_stems: Array of {"channel_id": int, "path": String}: the channel before its devices
##   normalize_db (float, absent = off), mono (bool), trim_silence (bool): applied to every file
func start(options: Dictionary) -> String:
	var error := validate(options)
	if error == "" and is_running:
		error = "A render is already running"
	if error != "":
		return _reject(error)
	return _send_start(options)


## Send `/render/start` for a validated job and return its id.
func _send_start(options: Dictionary) -> String:
	var job_id := _begin_job()
	transport.send("/render/start", start_args(job_id, options))
	logger.info("Render started: ", job_id)
	job_started.emit(job_id)
	return job_id


## The `/render/start` arguments for `options` (see `start`). Option groups are only sent when
## set, so a job without them still works with an older engine.
static func start_args(job_id: String, options: Dictionary) -> Array:
	var args: Array = [
		job_id,
		int(options.start_tick),
		int(options.end_tick),
		clampf(float(options.get("tail_seconds", 0.0)), 0.0, MAX_TAIL_SECONDS),
		1 if options.get("until_silent", false) else 0,
		String(options.get("master_path", "")),
		int(options.get("bit_depth", 24)),
		0, # engine sample rate
		0, # default block size
	]
	for stem in options.get("stems", []):
		args.append(int(stem.channel_id))
		args.append(String(stem.path))
	var solo: Dictionary = options.get("solo_instance", {})
	if not solo.is_empty():
		args.append_array(["solo_instance", int(solo.track_id), String(solo.instance_id)])
	for stem in options.get("pre_stems", []):
		args.append_array(["pre_stem", int(stem.channel_id), String(stem.path)])
	if options.has("normalize_db"):
		args.append_array(["normalize", float(options.normalize_db)])
	if options.get("mono", false):
		args.append_array(["mono", 1])
	if options.get("trim_silence", false):
		args.append_array(["trim_silence", 1])
	return args


## Render `jobs` (each a `start` options Dictionary) one after another, as one batch: `is_running`
## stays true until the last ends, `batch_progress` reports the whole batch and `batch_finished`
## its end. `job_finished` / `job_failed` / `progress_changed` are not emitted for batch jobs.
## Returns false (and emits `job_failed` with an empty id) when a job is invalid or a render is
## running; nothing is sent then.
func start_batch(jobs: Array) -> bool:
	var error := "Nothing to export" if jobs.is_empty() else ""
	for i in jobs.size():
		if error != "":
			break
		error = validate(jobs[i])
		if error != "" and jobs.size() > 1:
			error = "File %d: %s" % [i + 1, error]
	if error == "" and is_running:
		error = "A render is already running"
	if error != "":
		_reject(error)
		return false
	_batch_jobs = jobs.duplicate()
	_batch_index = 0
	_batch_paths = PackedStringArray()
	_batch_cancelled = false
	_send_start(_batch_jobs[0])
	batch_progress.emit(0, _batch_jobs.size(), 0.0)
	return true


## True while a batch runs.
func is_batch() -> bool:
	return _batch_index >= 0


## Index (0-based) and size of the running batch: [index, count], or [-1, 0].
func batch_position() -> Array:
	return [_batch_index, _batch_jobs.size()]


## Start an offline analysis of a range (`/render/analyze`). Returns the job id, or "" when rejected.
## The result is a JSON file at `result_path`; `job_finished` reports it as its only path.
##
## `options` keys:
##   start_tick, end_tick (int, required, end exclusive)
##   result_path (String, required)
##   resolution ("bar" or "beat", default "bar")
##   pre_roll_ticks (int, default -1 = render from the project start)
##   all_channels (bool) or channel_ids (Array of int); the master is always analyzed
func start_analysis(options: Dictionary) -> String:
	var error := validate_analysis(options)
	if error == "" and is_running:
		error = "A render is already running"
	if error != "":
		return _reject(error)
	var job_id := _begin_job()
	var args: Array = [
		job_id,
		int(options.start_tick),
		int(options.end_tick),
		String(options.get("resolution", "bar")),
		int(options.get("pre_roll_ticks", -1)),
		String(options.result_path),
		1 if options.get("all_channels", false) else 0,
	]
	for id in options.get("channel_ids", []):
		args.append(int(id))
	transport.send("/render/analyze", args)
	logger.info("Analysis started: ", job_id)
	job_started.emit(job_id)
	_watchdog(job_id)
	return job_id


## Run an analysis and wait for it. Returns `{ok: true, path}` or `{ok: false, error}`.
func analyze(options: Dictionary) -> Dictionary:
	var job_id := start_analysis(options)
	if job_id == "":
		return {"ok": false, "error": last_error}
	# A transport that answers inline has settled the job already.
	var settled: Array = _last_settled
	while settled.is_empty() or settled[0] != job_id:
		settled = await _settled
	if settled[1] != "":
		return {"ok": false, "error": settled[1]}
	var paths: PackedStringArray = settled[2]
	return {"ok": true, "path": paths[0] if not paths.is_empty() else String(options.result_path)}


## Returns "" when `options` describe a valid analysis, else a message.
static func validate_analysis(options: Dictionary) -> String:
	if not options.has("start_tick") or not options.has("end_tick"):
		return "No range to analyze"
	if int(options.end_tick) <= int(options.start_tick):
		return "The range is empty"
	if String(options.get("result_path", "")) == "":
		return "No result path"
	if not String(options.get("resolution", "bar")) in ["bar", "beat"]:
		return "Resolution must be bar or beat"
	return ""


func _reject(error: String) -> String:
	last_error = error
	logger.warn("Render rejected: ", error)
	job_failed.emit("", error)
	return ""


func _begin_job() -> String:
	_ensure_transport()
	_counter += 1
	var job_id := "render_%d_%d" % [Time.get_ticks_msec(), _counter]
	last_error = ""
	current_job_id = job_id
	progress = 0.0
	_activity = 0
	_set_running(true)
	return job_id


## Give up on a job the engine never reports on. Only runs inside the tree (no timers otherwise).
func _watchdog(job_id: String) -> void:
	if not is_inside_tree():
		return
	var seen := -1
	while is_running and current_job_id == job_id:
		if _activity == seen:
			transport.send("/render/cancel", [job_id])
			_finish_failed(job_id, "The engine did not respond")
			return
		seen = _activity
		await get_tree().create_timer(WATCHDOG_SECONDS).timeout


## Returns "" when `options` describe a valid job, else a message for the user.
static func validate(options: Dictionary) -> String:
	if not options.has("start_tick") or not options.has("end_tick"):
		return "No range to render"
	if int(options.end_tick) <= int(options.start_tick):
		return "The range is empty"
	var master_path := String(options.get("master_path", ""))
	var stems: Array = options.get("stems", [])
	var pre_stems: Array = options.get("pre_stems", [])
	if master_path == "" and stems.is_empty() and pre_stems.is_empty():
		return "Nothing to export: pick the master or at least one channel"
	if not int(options.get("bit_depth", 24)) in [16, 24, 32]:
		return "Bit depth must be 16, 24 or 32"
	for stem in stems + pre_stems:
		if String(stem.path) == "":
			return "A stem has no file path"
	if options.has("normalize_db"):
		var db := float(options.normalize_db)
		if is_nan(db) or db < MIN_NORMALIZE_DB or db > MAX_NORMALIZE_DB:
			return "Normalize target must be between %d and %d dBFS" % [MIN_NORMALIZE_DB, MAX_NORMALIZE_DB]
	var solo: Dictionary = options.get("solo_instance", {})
	if not solo.is_empty() and String(solo.get("instance_id", "")) == "":
		return "The clip to export has no id"
	return ""


## Ask the engine to stop the running render; it answers with `job_failed("cancelled")`. In a
## batch the rest of the jobs are dropped and `batch_finished` reports CANCELLED with the files
## completed so far.
func cancel() -> void:
	if not is_running:
		return
	_batch_cancelled = is_batch()
	transport.send("/render/cancel", [current_job_id])
	logger.info("Render cancel requested: ", current_job_id)


func _ensure_transport() -> void:
	if transport == null:
		transport = AudioEngineOSC
	if _listening or transport == null:
		return
	transport.listen("/render/progress", _on_progress)
	transport.listen("/render/done", _on_done)
	transport.listen("/render/failed", _on_failed)
	_listening = true


func _on_progress(args: Array) -> void:
	if args.size() < 2 or str(args[0]) != current_job_id or not is_running:
		return
	var fraction := clampf(float(args[1]), 0.0, 1.0)
	_activity += 1
	if is_batch():
		progress = (float(_batch_index) + fraction) / float(_batch_jobs.size())
		batch_progress.emit(_batch_index, _batch_jobs.size(), progress)
		return
	progress = fraction
	progress_changed.emit(current_job_id, progress)


func _on_done(args: Array) -> void:
	if args.is_empty() or str(args[0]) != current_job_id or not is_running:
		return
	var job_id := current_job_id
	var paths := PackedStringArray()
	for i in range(1, args.size()):
		paths.append(str(args[i]))
	if is_batch():
		_batch_job_done(paths)
		return
	progress = 1.0
	_set_running(false)
	logger.info("Render finished: ", job_id, " files=", paths.size())
	job_finished.emit(job_id, paths)
	_last_settled = [job_id, "", paths]
	_settled.emit(job_id, "", paths)


func _on_failed(args: Array) -> void:
	if args.is_empty():
		return
	var job_id := str(args[0])
	# A rejected request is answered with the id we sent, so it matches the current job too.
	if job_id != current_job_id or not is_running:
		return
	var error := str(args[1]) if args.size() > 1 else "Render failed"
	if is_batch():
		_end_batch(error, _batch_index)
		return
	_finish_failed(job_id, error)


func _finish_failed(job_id: String, error: String) -> void:
	_set_running(false)
	logger.warn("Render failed: ", job_id, " ", error)
	job_failed.emit(job_id, error)
	_last_settled = [job_id, error, PackedStringArray()]
	_settled.emit(job_id, error, PackedStringArray())


## A batch job completed: keep its files and start the next one, or end the batch.
func _batch_job_done(paths: PackedStringArray) -> void:
	_batch_paths.append_array(paths)
	var next := _batch_index + 1
	if _batch_cancelled and next < _batch_jobs.size():
		# Cancel came too late for this job; the rest are dropped.
		_end_batch(CANCELLED, next)
		return
	if next >= _batch_jobs.size():
		_end_batch("", -1)
		return
	_batch_index = next
	logger.info("Batch file %d of %d" % [next + 1, _batch_jobs.size()])
	# The engine accepts a start sent in reply to /render/done (spec 061 T-006).
	_send_start(_batch_jobs[next])
	progress = float(next) / float(_batch_jobs.size())
	batch_progress.emit(next, _batch_jobs.size(), progress)


func _end_batch(error: String, failed_index: int) -> void:
	var paths := _batch_paths
	_batch_jobs = []
	_batch_index = -1
	_batch_paths = PackedStringArray()
	_batch_cancelled = false
	progress = 1.0 if error == "" else progress
	_set_running(false)
	if error == "":
		logger.info("Batch finished: files=", paths.size())
	else:
		logger.warn("Batch ended at file %d: %s" % [failed_index + 1, error])
	batch_finished.emit(paths, error, failed_index)


func _set_running(value: bool) -> void:
	if is_running == value:
		return
	is_running = value
	if not value:
		current_job_id = ""
	running_changed.emit(value)
