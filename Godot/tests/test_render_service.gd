# Drives RenderService and ExportAudioDialog against a mocked transport (no engine needed).
extends TestBase

# Scripts are load()ed after the first frame: they reference autoloads, which a -s script can't
# resolve at compile time.
var RS: GDScript
var EAD: GDScript


class MockTransport extends RefCounted:
	var sent: Array = []
	var listeners: Dictionary = {}

	func send(address: String, args: Array = []) -> void:
		sent.append({"address": address, "args": args})

	func listen(address: String, callback: Callable) -> void:
		listeners[address] = callback

	func deliver(address: String, args: Array) -> void:
		listeners[address].call(args)


func suite_name() -> String:
	return "RenderService"


func run_tests() -> void:
	RS = load("res://core/RenderService.gd")
	EAD = load("res://export/ExportAudioDialog.gd")
	_test_start_message()
	_test_validation()
	_test_progress_done()
	_test_failed_and_cancel()
	_test_ignores_other_jobs()
	await _test_dialog_options()
	await _test_stem_order()
	await _test_dialog_cancel()
	_test_start_message_options()
	_test_batch_runs_in_order()
	_test_batch_cancel_keeps_finished()
	_test_batch_failure_reports_file()
	await _test_dialog_clip_mode()
	await _test_menu_export_entry()


func _make() -> Array:
	var mock := MockTransport.new()
	var service = RS.new()
	service.transport = mock
	root.add_child(service)
	return [service, mock]


func _opts() -> Dictionary:
	return {"start_tick": 0, "end_tick": 3840, "tail_seconds": 2.5, "until_silent": true,
			"master_path": "/tmp/mix.wav", "bit_depth": 24,
			"stems": [{"channel_id": 2, "path": "/tmp/mix - Bass.wav"}]}


func _test_start_message() -> void:
	var made = _make()
	var service = made[0]
	var mock = made[1]
	var job_id = service.start(_opts())
	_assert(job_id != "", "start returns a job id")
	_assert(service.is_running, "running after start")
	var msg = mock.sent[0]
	_assert(msg.address == "/render/start", "sends /render/start")
	var a: Array = msg.args
	_assert(a[0] == job_id and a[1] == 0 and a[2] == 3840, "job id and range")
	_assert(is_equal_approx(a[3], 2.5) and a[4] == 1, "tail and until_silent")
	_assert(a[5] == "/tmp/mix.wav" and a[6] == 24 and a[7] == 0 and a[8] == 0, "master, depth, rate, block")
	_assert(a[9] == 2 and a[10] == "/tmp/mix - Bass.wav", "stem pair appended")
	_assert(service.start(_opts()) == "", "second start while running is rejected")
	service.queue_free()


func _test_validation() -> void:
	_assert(RS.validate(_opts()) == "", "valid options pass")
	var o = _opts()
	o.end_tick = 0
	_assert(RS.validate(o) != "", "empty range rejected")
	o = _opts()
	o.master_path = ""
	o.stems = []
	_assert(RS.validate(o) != "", "no outputs rejected")
	o = _opts()
	o.bit_depth = 20
	_assert(RS.validate(o) != "", "bad bit depth rejected")
	o = _opts()
	o.stems = [{"channel_id": 2, "path": ""}]
	_assert(RS.validate(o) != "", "stem without path rejected")
	var made = _make()
	var service = made[0]
	var failures: Array = []
	service.job_failed.connect(func(id, err): failures.append([id, err]))
	_assert(service.start({}) == "" and not service.is_running, "invalid start does not run")
	_assert(failures.size() == 1 and failures[0][0] == "", "invalid start emits job_failed")
	_assert(made[1].sent.is_empty(), "invalid start sends nothing")
	service.queue_free()


func _test_progress_done() -> void:
	var made = _make()
	var service = made[0]
	var mock = made[1]
	var seen := {"progress": -1.0, "paths": PackedStringArray(), "running": []}
	service.progress_changed.connect(func(_id, f): seen.progress = f)
	service.job_finished.connect(func(_id, p): seen.paths = p)
	service.running_changed.connect(func(r): seen.running.append(r))
	var job_id = service.start(_opts())
	mock.deliver("/render/progress", [job_id, 0.4])
	_assert(is_equal_approx(seen.progress, 0.4), "progress forwarded")
	mock.deliver("/render/done", [job_id, "/tmp/mix.wav", "/tmp/mix - Bass.wav"])
	_assert(not service.is_running, "not running after done")
	_assert(seen.paths.size() == 2 and seen.paths[0] == "/tmp/mix.wav", "done paths forwarded in order")
	_assert(seen.running == [true, false], "running_changed true then false")
	_assert(service.start(_opts()) != "", "a new job can start after done")
	service.queue_free()


func _test_failed_and_cancel() -> void:
	var made = _make()
	var service = made[0]
	var mock = made[1]
	var errors: Array = []
	service.job_failed.connect(func(_id, err): errors.append(err))
	var job_id = service.start(_opts())
	service.cancel()
	_assert(mock.sent.back().address == "/render/cancel" and mock.sent.back().args == [job_id], "cancel message sent")
	_assert(service.is_running, "still running until the engine confirms")
	mock.deliver("/render/failed", [job_id, "cancelled"])
	_assert(errors == [RS.CANCELLED] and not service.is_running, "cancelled ends the job")
	var sent_before = mock.sent.size()
	service.cancel()
	_assert(mock.sent.size() == sent_before, "cancel when idle sends nothing")
	job_id = service.start(_opts())
	mock.deliver("/render/failed", [job_id, "plugin crashed"])
	_assert(errors.back() == "plugin crashed", "failure message forwarded")
	service.queue_free()


func _test_ignores_other_jobs() -> void:
	var made = _make()
	var service = made[0]
	var mock = made[1]
	var job_id = service.start(_opts())
	mock.deliver("/render/done", ["someone_else", "/x.wav"])
	mock.deliver("/render/failed", ["someone_else", "boom"])
	mock.deliver("/render/progress", ["someone_else", 0.9])
	_assert(service.is_running and service.current_job_id == job_id and service.progress == 0.0, "other job ids ignored")
	service.queue_free()


func _test_dialog_options() -> void:
	var project = load("res://data/Project.gd").new()
	var made = project.create_instrument_track("Bass")
	var channel = made["channel"]
	var dialog = load("res://export/ExportAudioDialog.tscn").instantiate()
	root.add_child(dialog)
	await process_frame
	var svc_made = _make()
	var service = svc_made[0]
	dialog.open_for(project, service, {"has": true, "start": 960, "has_end": true, "end": 1920})
	dialog._path_edit.text = "/tmp/out/My Mix.wav"
	var o = dialog.build_options()
	_assert(o.start_tick == 960 and o.end_tick == 1920, "selection range used by default when present")
	_assert(o.master_path == "/tmp/out/My Mix.wav" and o.bit_depth == 24, "master path and default bit depth")
	_assert(o.stems.is_empty(), "no stems until channels are checked")
	dialog._stem_tree.get_root().get_child(0).set_checked(0, true)
	o = dialog.build_options()
	_assert(o.stems.size() == 1 and o.stems[0].channel_id == channel.id, "checked channel becomes a stem")
	_assert(o.stems[0].path == "/tmp/out/My Mix - Bass.wav", "stem path sits next to the master")
	dialog._master_check.button_pressed = false
	_assert(dialog.build_options().master_path == "", "master unchecked drops the master path")
	dialog._range_option.select(EAD.RangeMode.PROJECT)
	_assert(dialog.selected_range().start == 0, "project range starts at 0")
	_assert(EAD.project_end_ticks(load("res://data/Project.gd").new()) == 0, "empty project has no end")
	service.queue_free()
	dialog.queue_free()


## The stem list is in track order, grouped tracks after their group and buses last, however the channels were created or named.
func _test_stem_order() -> void:
	var project = load("res://data/Project.gd").new()
	project.create_bus_channel("A Reverb")
	var strings = project.create_instrument_track("Strings")
	var group = project.create_group_track("Drums")
	var bass = project.create_instrument_track("Bass")
	var kick = project.create_instrument_track("Kick")
	project.place_track(kick.track, group.track.id, null)
	project.place_track(bass.track, -1, strings.track)
	var dialog = load("res://export/ExportAudioDialog.tscn").instantiate()
	root.add_child(dialog)
	await process_frame
	var service = _make()[0]
	dialog.open_for(project, service, {})
	var names: Array = dialog._stem_tree.get_root().get_children().map(func(item): return item.get_text(0))
	_assert(names == ["Strings", "Bass", "Drums", "Kick", "A Reverb"], "stems in track order: %s" % [names])
	service.queue_free()
	dialog.queue_free()


## Spec 059 REQ-011: Cancel in the dialog stops the running export.
func _test_dialog_cancel() -> void:
	var project = load("res://data/Project.gd").new()
	var dialog = load("res://export/ExportAudioDialog.tscn").instantiate()
	root.add_child(dialog)
	await process_frame
	var made = _make()
	var service = made[0]
	var mock = made[1]
	dialog.open_for(project, service, {})
	var job_id = service.start(_opts())
	dialog._cancel_button.pressed.emit()
	_assert(mock.sent.back().address == "/render/cancel" and mock.sent.back().args == [job_id],
			"dialog Cancel sends /render/cancel for the running job: %s" % [mock.sent.back()])
	mock.deliver("/render/failed", [job_id, "cancelled"])
	_assert(not service.is_running, "the job ends when the engine confirms")
	service.queue_free()
	dialog.queue_free()


# ---------------------------------------------------------------------------
# Spec 061: clip export
# ---------------------------------------------------------------------------

## Option groups go after the stem pairs, and only when set.
func _test_start_message_options() -> void:
	var made = _make()
	var service = made[0]
	var mock = made[1]
	var o = _opts()
	o.solo_instance = {"track_id": 4, "instance_id": "inst_a"}
	o.pre_stems = [{"channel_id": 3, "path": "/tmp/clip.wav"}]
	o.normalize_db = -1.5
	o.mono = true
	o.trim_silence = true
	var job_id = service.start(o)
	var a: Array = mock.sent[0].args
	_assert(a.slice(9, 11) == [2, "/tmp/mix - Bass.wav"], "stem pair first")
	_assert(a.slice(11) == ["solo_instance", 4, "inst_a", "pre_stem", 3, "/tmp/clip.wav",
			"normalize", -1.5, "mono", 1, "trim_silence", 1], "option groups follow: %s" % [a.slice(11)])
	mock.deliver("/render/failed", [job_id, "x"])
	service.start(_opts())
	_assert(mock.sent.back().args.size() == 11, "no options, no groups (an older engine still parses it)")
	o = _opts()
	o.normalize_db = 3.0
	_assert(RS.validate(o) != "", "normalize above 0 dBFS rejected")
	o = _opts()
	o.master_path = ""
	o.stems = []
	o.pre_stems = [{"channel_id": 2, "path": "/tmp/c.wav"}]
	_assert(RS.validate(o) == "", "a pre-device stem alone is an output")
	service.queue_free()


func _clip_job(name: String) -> Dictionary:
	return {"start_tick": 0, "end_tick": 960, "master_path": "/tmp/%s.wav" % name,
			"solo_instance": {"track_id": 1, "instance_id": name}}


func _record_batch(service) -> Dictionary:
	var seen := {"progress": [], "finished": [], "running": []}
	service.batch_progress.connect(func(i, n, f): seen.progress.append([i, n, f]))
	service.batch_finished.connect(func(p, e, i): seen.finished.append([p, e, i]))
	service.running_changed.connect(func(r): seen.running.append(r))
	return seen


func _test_batch_runs_in_order() -> void:
	var made = _make()
	var service = made[0]
	var mock = made[1]
	var seen := _record_batch(service)
	var plain_done := []
	service.job_finished.connect(func(id, p): plain_done.append(id))
	_assert(service.start_batch([_clip_job("a"), _clip_job("b"), _clip_job("c")]), "batch starts")
	_assert(mock.sent.size() == 1 and mock.sent[0].args[5] == "/tmp/a.wav", "only the first job is sent")
	var first: String = mock.sent[0].args[0]
	mock.deliver("/render/progress", [first, 0.5])
	_assert(seen.progress.back()[0] == 0 and seen.progress.back()[1] == 3
			and is_equal_approx(seen.progress.back()[2], 0.5 / 3.0), "overall progress of file 1")
	mock.deliver("/render/done", [first, "/tmp/a.wav"])
	_assert(service.is_running, "still running between files")
	_assert(mock.sent.size() == 2 and mock.sent[1].args[5] == "/tmp/b.wav", "the next job starts on done")
	var second: String = mock.sent[1].args[0]
	_assert(second != first, "each file is its own job")
	mock.deliver("/render/progress", [second, 0.0])
	_assert(seen.progress.back()[0] == 1 and seen.progress.back()[1] == 3, "file 2 of 3")
	mock.deliver("/render/done", [second, "/tmp/b.wav"])
	mock.deliver("/render/done", [mock.sent[2].args[0], "/tmp/c.wav"])
	_assert(not service.is_running and seen.running == [true, false], "running once for the whole batch")
	_assert(seen.finished.size() == 1 and seen.finished[0][1] == "" and seen.finished[0][2] == -1,
			"batch finished without error")
	_assert(seen.finished[0][0] == PackedStringArray(["/tmp/a.wav", "/tmp/b.wav", "/tmp/c.wav"]), "every file, in order")
	_assert(plain_done.is_empty(), "batch jobs don't emit job_finished")
	var bad = _clip_job("d")
	bad.end_tick = 0
	_assert(not service.start_batch([_clip_job("x"), bad]) and not service.is_running, "an invalid job rejects the batch")
	_assert(mock.sent.size() == 3, "nothing sent for a rejected batch")
	service.queue_free()


## REQ-014: cancel during file 2 keeps file 1 and drops the rest.
func _test_batch_cancel_keeps_finished() -> void:
	var made = _make()
	var service = made[0]
	var mock = made[1]
	var seen := _record_batch(service)
	service.start_batch([_clip_job("a"), _clip_job("b"), _clip_job("c"), _clip_job("d")])
	mock.deliver("/render/done", [mock.sent[0].args[0], "/tmp/a.wav"])
	var second: String = mock.sent[1].args[0]
	mock.deliver("/render/progress", [second, 0.5])
	_assert(seen.progress.back()[0] == 1 and seen.progress.back()[1] == 4, "file 2 of 4")
	service.cancel()
	_assert(mock.sent.back().address == "/render/cancel" and mock.sent.back().args == [second], "cancels the current job")
	mock.deliver("/render/failed", [second, "cancelled"])
	_assert(seen.finished.size() == 1 and seen.finished[0][1] == RS.CANCELLED and seen.finished[0][2] == 1,
			"batch reports the cancel at file 2")
	_assert(seen.finished[0][0] == PackedStringArray(["/tmp/a.wav"]), "file 1 is kept")
	_assert(not service.is_running and mock.sent.size() == 3, "no further job is sent")

	# A cancel that arrives after the engine finished the file still drops the rest.
	seen.finished.clear()
	service.start_batch([_clip_job("a"), _clip_job("b")])
	var job: String = mock.sent.back().args[0]
	service.cancel()
	var sent: int = mock.sent.size()
	mock.deliver("/render/done", [job, "/tmp/a.wav"])
	_assert(mock.sent.size() == sent, "the next file is not started after a cancel")
	_assert(seen.finished.size() == 1 and seen.finished[0][1] == RS.CANCELLED
			and seen.finished[0][0] == PackedStringArray(["/tmp/a.wav"]), "the finished file is reported")
	service.queue_free()


## REQ-015: a failure on file 2 of 3 names file 2 and lists file 1.
func _test_batch_failure_reports_file() -> void:
	var made = _make()
	var service = made[0]
	var mock = made[1]
	var seen := _record_batch(service)
	service.start_batch([_clip_job("a"), _clip_job("b"), _clip_job("c")])
	mock.deliver("/render/done", [mock.sent[0].args[0], "/tmp/a.wav"])
	mock.deliver("/render/failed", [mock.sent[1].args[0], "disk full"])
	_assert(seen.finished.size() == 1 and seen.finished[0][1] == "disk full" and seen.finished[0][2] == 1,
			"failure names file 2")
	_assert(seen.finished[0][0] == PackedStringArray(["/tmp/a.wav"]), "file 1 is listed")
	_assert(not service.is_running and mock.sent.size() == 2, "the batch stops")
	service.queue_free()


## REQ-002, REQ-005, REQ-007, REQ-009, REQ-014: the dialog in clip mode (shallow).
func _test_dialog_clip_mode() -> void:
	get_root().get_node("Sonara").set_config(EAD.CONFIG_KEY, {})
	var project = load("res://data/Project.gd").new()
	var made: Dictionary = project.create_audio_track("Audio")
	var instances: Array = []
	for i in 3:
		var clip = project.create_clip("Hit", 0)
		clip.content_length_ticks = 960
		instances.append(made.track.create_clip_instance(clip, i * 960, 960))
	var dialog = load("res://export/ExportAudioDialog.tscn").instantiate()
	root.add_child(dialog)
	await process_frame
	var svc_made = _make()
	var service = svc_made[0]
	var mock = svc_made[1]

	dialog.open_for(project, service, {})
	_assert(dialog.source() == EAD.Source.MIX and dialog._source_option.is_item_disabled(EAD.Source.CLIPS),
			"without clips, Selected clips is disabled")

	var dir := OS.get_cache_dir().path_join("sonara_test_clip_export_dialog")
	DirAccess.make_dir_recursive_absolute(dir)
	dialog.open_for(project, service, {}, instances)
	dialog._path_edit.text = dir
	_assert(dialog.source() == EAD.Source.CLIPS, "opens in clip mode for the given clips")
	_assert(dialog._clip_section.visible and not dialog._stem_tree.visible and not dialog._range_row.visible,
			"clip mode shows the clip section instead of range and stems")
	_assert(dialog._clip_info.text.begins_with("3 files"), "states the file count: %s" % dialog._clip_info.text)
	_assert(dialog.effects_level() == 2, "Track and master effects by default")
	_assert(not dialog._effects_option.is_item_disabled(0), "Clip only is available for audio clips")
	_assert(dialog._until_silent.button_pressed, "until silent is on in clip mode")
	dialog._prefix_edit.text = "sfx_"
	dialog._mono_check.button_pressed = true
	var jobs: Array = dialog.build_clip_jobs()
	_assert(jobs.size() == 3 and jobs[0].master_path == dir.path_join("sfx_Hit 01.wav") and jobs[0].mono,
			"one job per clip with the prefix and options: %s" % [jobs[0].master_path])

	# A clip on a muted channel, and one existing target: two prompts, in that order.
	made.channel.mute = true
	FileAccess.open(dir.path_join("sfx_Hit 02.wav"), FileAccess.WRITE).store_string("x")
	dialog._export_button.pressed.emit()
	_assert(dialog.pending_prompt().contains("may be silent") and dialog.pending_prompt().contains("Hit"),
			"possibly-silent warning names the clips: %s" % dialog.pending_prompt())
	_assert(mock.sent.is_empty(), "nothing starts before the answer")
	dialog._on_confirm_confirmed()
	_assert(dialog.pending_prompt().begins_with("1 file already exists"), "overwrite prompt names the count: %s" % dialog.pending_prompt())
	dialog._on_confirm_canceled()
	_assert(mock.sent.is_empty() and not service.is_running, "going back writes nothing")

	made.channel.mute = false
	dialog._export_button.pressed.emit()
	dialog._on_confirm_confirmed()
	_assert(service.is_running and mock.sent.size() == 1, "confirming starts the batch")
	mock.deliver("/render/done", [mock.sent[0].args[0], dir.path_join("sfx_Hit 01.wav")])
	mock.deliver("/render/progress", [mock.sent[1].args[0], 0.5])
	_assert(dialog._status_label.text == "Rendering 2 of 3…", "batch progress text: %s" % dialog._status_label.text)
	dialog._cancel_button.pressed.emit()
	mock.deliver("/render/failed", [mock.sent[1].args[0], "cancelled"])
	_assert(dialog._status_label.text.begins_with("Cancelled: 1 file"), "cancel keeps the count: %s" % dialog._status_label.text)
	var saved: Dictionary = get_root().get_node("Sonara").get_config(EAD.CONFIG_KEY, {})
	_assert(saved.get("prefix") == "sfx_" and saved.get("mono") == true and saved.get("folder") == dir,
			"clip settings saved: %s" % [saved])

	# A MIDI clip rules out Clip only.
	var midi_clip = project.create_clip("Notes", 1)
	var midi = made.track.create_clip_instance(midi_clip, 9600, 960)
	dialog.open_for(project, service, {}, instances + [midi])
	_assert(dialog._effects_option.is_item_disabled(0), "Clip only is disabled with a MIDI clip")
	DirAccess.remove_absolute(dir.path_join("sfx_Hit 02.wav"))
	get_root().get_node("Sonara").set_config(EAD.CONFIG_KEY, {})
	service.queue_free()
	dialog.queue_free()


## REQ-001: Export clips… exists for audio, MIDI and mixed selections and emits the selection.
func _test_menu_export_entry() -> void:
	var menu = load("res://arranger/timeline/ClipContextMenu.tscn").instantiate()
	root.add_child(menu)
	await process_frame
	var project = load("res://data/Project.gd").new()
	var made: Dictionary = project.create_audio_track("Audio")
	var audio = made.track.create_clip_instance(project.create_clip("A", 0), 0, 960)
	var midi = made.track.create_clip_instance(project.create_clip("M", 1), 960, 960)
	var instance_script: GDScript = load("res://data/ClipInstance.gd")
	var got: Array = []
	menu.export_requested.connect(func(instances): got.append(instances))
	for selection in [[audio], [midi], [audio, midi]]:
		menu.bind_to_instances(Array(selection, TYPE_OBJECT, &"RefCounted", instance_script))
		_assert(menu.export_clips.visible and not menu.export_clips.disabled,
				"Export clips… is offered for %d clip(s)" % selection.size())
	menu._on_export_clips_pressed()
	_assert(got.size() == 1 and got[0].size() == 2, "Export clips… requests the dialog for the selection")
	menu.queue_free()
	await process_frame
