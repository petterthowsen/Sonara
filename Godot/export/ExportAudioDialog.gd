## Export audio dialog: renders the project (or the arranger selection) offline to a WAV, with
## optional stems, or one file per selected clip (spec 061). A native window; the layout lives in
## ExportAudioDialog.tscn.
##
## It only gathers options and shows progress. Jobs run through RenderService; the clip jobs come
## from ClipExportPlan and run as one batch.
class_name ExportAudioDialog extends Window

enum RangeMode { PROJECT, SELECTION }
## What is exported: the mix and stems over a range, or the selected clips.
enum Source { MIX, CLIPS }

const DEFAULT_TAIL_SECONDS := 4.0
const BIT_DEPTHS: Array[int] = [16, 24, 32]
## Clip-mode choices (effects level, folder, prefix) and the per-file options, as internal UI state.
const CONFIG_KEY := "export_audio"
const DEFAULT_NORMALIZE_DB := -1.0

@onready var _range_option: OptionButton = %RangeOption
@onready var _range_info: Label = %RangeInfo
@onready var _tail_spin: SpinBox = %TailSpin
@onready var _until_silent: CheckBox = %UntilSilent
@onready var _bit_depth_option: OptionButton = %BitDepthOption
@onready var _path_edit: LineEdit = %PathEdit
@onready var _browse_button: Button = %BrowseButton
@onready var _master_check: CheckBox = %MasterCheck
@onready var _stem_tree: Tree = %StemTree
@onready var _status_label: Label = %StatusLabel
@onready var _progress_bar: ProgressBar = %ProgressBar
@onready var _export_button: Button = %ExportButton
@onready var _cancel_button: Button = %CancelButton
@onready var _file_dialog: FileDialog = %FileDialog
@onready var _source_option: OptionButton = %SourceOption
@onready var _range_label: Label = %RangeLabel
@onready var _range_row: Control = %RangeRow
@onready var _file_label: Label = %FileLabel
@onready var _stems_label: Label = %StemsLabel
@onready var _clip_section: Control = %ClipSection
@onready var _effects_option: OptionButton = %EffectsOption
@onready var _prefix_edit: LineEdit = %PrefixEdit
@onready var _clip_info: Label = %ClipInfo
@onready var _normalize_check: CheckBox = %NormalizeCheck
@onready var _normalize_spin: SpinBox = %NormalizeSpin
@onready var _mono_check: CheckBox = %MonoCheck
@onready var _trim_check: CheckBox = %TrimCheck
@onready var _confirm_dialog: ConfirmationDialog = %ConfirmDialog

## The job this dialog started (analysis jobs run through the same service and stay silent).
var _export_job_id := ""
var project: Project = null
var service: RenderService = null
## Selection range supplied by the editor when the dialog opens: {"has", "start", "has_end", "end"}.
var _selection: Dictionary = {}
## Clip instances to export in clip mode (the arranger selection when the dialog opened).
var _clip_instances: Array = []
## The path field holds a file in mix mode and a folder in clip mode; each keeps its own text.
var _mix_path := ""
var _clip_folder := ""
var _source: Source = Source.MIX
## A clip batch this dialog started.
var _batch_running := false
## Prompts still to confirm before a clip export starts (possibly silent, then overwrite).
var _pending_prompts: PackedStringArray = []
var _settings_loaded := false


func _ready() -> void:
	close_requested.connect(_on_close_requested)
	_export_button.pressed.connect(_on_export_pressed)
	_cancel_button.pressed.connect(_on_cancel_pressed)
	_browse_button.pressed.connect(_on_browse_pressed)
	_file_dialog.file_selected.connect(_on_file_selected)
	_file_dialog.dir_selected.connect(_on_dir_selected)
	_range_option.item_selected.connect(func(_i): _update_range_info())
	_master_check.toggled.connect(func(_on): _update_buttons())
	_path_edit.text_changed.connect(func(_t): _update_buttons())
	_stem_tree.item_edited.connect(_update_buttons)
	_stem_tree.hide_root = true
	_source_option.item_selected.connect(func(i): _set_source(_source_option.get_item_id(i)))
	_effects_option.item_selected.connect(func(_i): _update_clip_info())
	_prefix_edit.text_changed.connect(func(_t): _update_clip_info())
	_normalize_check.toggled.connect(func(_on): _update_buttons())
	_confirm_dialog.confirmed.connect(_on_confirm_confirmed)
	_confirm_dialog.canceled.connect(_on_confirm_canceled)

	_source_option.clear()
	_source_option.add_item("Mix and stems", Source.MIX)
	_source_option.add_item("Selected clips", Source.CLIPS)
	_effects_option.clear()
	_effects_option.add_item("Clip only", ClipExportPlan.Level.CLIP_ONLY)
	_effects_option.add_item("Track effects", ClipExportPlan.Level.TRACK)
	_effects_option.add_item("Track and master effects", ClipExportPlan.Level.FULL)
	_effects_option.select(ClipExportPlan.Level.FULL)
	_normalize_spin.min_value = RenderService.MIN_NORMALIZE_DB
	_normalize_spin.max_value = RenderService.MAX_NORMALIZE_DB
	_normalize_spin.value = DEFAULT_NORMALIZE_DB

	_range_option.clear()
	_range_option.add_item("Whole project", RangeMode.PROJECT)
	_range_option.add_item("Selection", RangeMode.SELECTION)
	_bit_depth_option.clear()
	_bit_depth_option.add_item("16-bit", 16)
	_bit_depth_option.add_item("24-bit", 24)
	_bit_depth_option.add_item("32-bit float", 32)
	_bit_depth_option.select(1)
	_tail_spin.value = DEFAULT_TAIL_SECONDS
	_until_silent.button_pressed = true


## Bind the dialog to a project and service, then show it. `selection` is Editor.get_time_range().
## `clip_instances` (spec 061) are what Selected clips exports; without any, that source is
## disabled. The dialog opens in clip mode when there are clips and `clip_mode` is true.
func open_for(p_project: Project, p_service: RenderService, selection: Dictionary,
		clip_instances: Array = [], clip_mode: bool = true) -> void:
	_disconnect_service()
	project = p_project
	service = p_service
	_selection = selection
	_clip_instances = clip_instances.filter(func(inst): return inst != null)
	service.progress_changed.connect(_on_progress)
	service.job_finished.connect(_on_finished)
	service.job_failed.connect(_on_failed)
	service.batch_progress.connect(_on_batch_progress)
	service.batch_finished.connect(_on_batch_finished)
	if not service.running_changed.is_connected(_on_running_changed):
		service.running_changed.connect(_on_running_changed)
	_load_settings()

	var has_selection: bool = selection.get("has", false) and selection.get("has_end", false) \
			and int(selection.get("end", 0)) > int(selection.get("start", 0))
	_range_option.set_item_disabled(RangeMode.SELECTION, not has_selection)
	_range_option.select(RangeMode.SELECTION if has_selection else RangeMode.PROJECT)
	_populate_stems()
	_store_path_field()
	if _mix_path == "":
		_mix_path = _default_path()
	if _clip_folder == "":
		_clip_folder = _mix_path.get_base_dir()
	_source_option.set_item_disabled(Source.CLIPS, _clip_instances.is_empty())
	_effects_option.set_item_disabled(ClipExportPlan.Level.CLIP_ONLY,
			not ClipExportPlan.allows_clip_only(_clip_instances))
	if _effects_option.get_selected_id() == ClipExportPlan.Level.CLIP_ONLY \
			and not ClipExportPlan.allows_clip_only(_clip_instances):
		_effects_option.select(ClipExportPlan.Level.FULL)
	_path_edit.text = _clip_folder if _source == Source.CLIPS else _mix_path
	if not service.is_running:
		_set_status("", 0.0)
	_set_source(Source.CLIPS if clip_mode and not _clip_instances.is_empty() else Source.MIX)
	if not Utils.is_test_mode():
		popup_centered()


## Switch between mix-and-stems and clip export, swapping the path field between the mix file and
## the clip folder.
func _set_source(source: Source) -> void:
	_store_path_field()
	_source = source
	_source_option.select(source)
	var clips := source == Source.CLIPS
	_path_edit.text = _clip_folder if clips else _mix_path
	_path_edit.placeholder_text = "/path/to/folder" if clips else "/path/to/mix.wav"
	_file_label.text = "Folder" if clips else "File"
	_range_label.visible = not clips
	_range_row.visible = not clips
	_master_check.visible = not clips
	_stems_label.visible = not clips
	_stem_tree.visible = not clips
	_clip_section.visible = clips
	_file_dialog.file_mode = FileDialog.FILE_MODE_OPEN_DIR if clips else FileDialog.FILE_MODE_SAVE_FILE
	_file_dialog.title = "Export clips to" if clips else "Export audio to"
	if clips:
		# A clip's tail (a reverb ringing out) belongs in its file.
		_until_silent.button_pressed = true
	_update_range_info()
	_update_clip_info()
	_update_buttons()


## Keep the path field's text as the current source's path.
func _store_path_field() -> void:
	if _source == Source.MIX:
		_mix_path = _path_edit.text
	else:
		_clip_folder = _path_edit.text


## The export source currently chosen.
func source() -> Source:
	return _source


## Tick range for the chosen option: {"start": int, "end": int}. End is 0 when the project is empty.
func selected_range() -> Dictionary:
	if _range_option.get_selected_id() == RangeMode.SELECTION and _selection.get("has_end", false):
		return {"start": int(_selection.start), "end": int(_selection.end)}
	return {"start": 0, "end": project_end_ticks(project)}


## The last tick any clip instance covers.
static func project_end_ticks(p_project: Project) -> int:
	var end := 0
	if p_project == null:
		return end
	for track in p_project.tracks:
		for instance in track.clip_instances:
			end = maxi(end, instance.get_end_ticks())
	return end


## The options RenderService.start() takes, from the current form state (mix and stems).
func build_options() -> Dictionary:
	var range := selected_range()
	var master_path := _path_edit.text.strip_edges() if _master_check.button_pressed else ""
	var base_path := _path_edit.text.strip_edges()
	var stems: Array = []
	if base_path != "":
		for channel in _checked_channels():
			stems.append({"channel_id": channel.id, "path": stem_path(base_path, channel)})
	var options := _form()
	options.merge({
		"start_tick": range.start,
		"end_tick": range.end,
		"master_path": master_path,
		"stems": stems,
	})
	return options


## The settings every export shares: tail, bit depth and the per-file options (only those on).
func _form() -> Dictionary:
	var form := {
		"tail_seconds": _tail_spin.value,
		"until_silent": _until_silent.button_pressed,
		"bit_depth": _bit_depth_option.get_selected_id(),
	}
	if _normalize_check.button_pressed:
		form["normalize_db"] = _normalize_spin.value
	if _mono_check.button_pressed:
		form["mono"] = true
	if _trim_check.button_pressed:
		form["trim_silence"] = true
	return form


## The chosen effects level for clip mode.
func effects_level() -> ClipExportPlan.Level:
	return _effects_option.get_selected_id() as ClipExportPlan.Level


## The render jobs of a clip export, one per selected instance in timeline order.
func build_clip_jobs() -> Array[Dictionary]:
	return ClipExportPlan.jobs(_clip_instances, _path_edit.text.strip_edges(),
			_prefix_edit.text, effects_level(), _form())


## The files a clip export would write, in job order.
func clip_paths() -> PackedStringArray:
	return ClipExportPlan.paths(_clip_instances, _path_edit.text.strip_edges(), _prefix_edit.text)


## `<dir>/<base> - <channel name>.wav` next to the master file.
static func stem_path(master_path: String, channel: Channel) -> String:
	var safe := channel.name.validate_filename()
	if safe == "":
		safe = "channel %d" % channel.id
	return "%s/%s - %s.wav" % [master_path.get_base_dir(), master_path.get_file().get_basename(), safe]


func _checked_channels() -> Array[Channel]:
	var result: Array[Channel] = []
	var root := _stem_tree.get_root()
	if root == null:
		return result
	for item in root.get_children():
		if item.is_checked(0):
			result.append(item.get_metadata(0))
	return result


func _populate_stems() -> void:
	_stem_tree.clear()
	var root := _stem_tree.create_item()
	if project == null:
		return
	# In track order, buses last. The master isn't listed: it is the main mix.
	for channel in project.get_channels_in_track_order():
		var item := _stem_tree.create_item(root)
		item.set_cell_mode(0, TreeItem.CELL_MODE_CHECK)
		item.set_editable(0, true)
		item.set_text(0, channel.name)
		item.set_metadata(0, channel)
		item.set_checked(0, false)


func _default_path() -> String:
	var dir := OS.get_system_dir(OS.SYSTEM_DIR_MUSIC)
	if dir == "":
		dir = OS.get_environment("HOME")
	var name := project.project_name.validate_filename() if project else "mix"
	return "%s/%s.wav" % [dir, name if name != "" else "mix"]


## REQ-002: say how many files clip mode writes, and name the first ones.
func _update_clip_info() -> void:
	if _clip_info == null:
		return
	var count := _clip_instances.size()
	if count == 0:
		_clip_info.text = "No clips selected"
		return
	var names := ClipExportPlan.file_names(ClipExportPlan.timeline_order(_clip_instances), _prefix_edit.text)
	var shown := names.slice(0, 3)
	var more := "" if count <= 3 else ", … (%d more)" % (count - 3)
	_clip_info.text = "%d file%s: %s%s" % [count, "" if count == 1 else "s", ", ".join(shown), more]
	_update_buttons()


func _update_range_info() -> void:
	var range := selected_range()
	if range.end <= range.start or project == null:
		_range_info.text = "Nothing to render"
		return
	var seconds: float = project.tempo_map.seconds_at_tick(range.end, project.tempo, project.ppq) \
			- project.tempo_map.seconds_at_tick(range.start, project.tempo, project.ppq)
	_range_info.text = "%d:%05.2f long" % [int(seconds) / 60, fmod(seconds, 60.0)]
	_update_buttons()


func _update_buttons() -> void:
	var running := service != null and service.is_running
	var range := selected_range() if project else {"start": 0, "end": 0}
	var has_output := _path_edit.text.strip_edges() != "" \
			and (_master_check.button_pressed or not _checked_channels().is_empty())
	if _source == Source.CLIPS:
		_export_button.disabled = running or _clip_instances.is_empty() \
				or _path_edit.text.strip_edges() == ""
	else:
		_export_button.disabled = running or range.end <= range.start or not has_output
	_source_option.disabled = running
	_effects_option.disabled = running
	_prefix_edit.editable = not running
	_normalize_check.disabled = running
	_normalize_spin.editable = not running and _normalize_check.button_pressed
	_mono_check.disabled = running
	_trim_check.disabled = running
	_cancel_button.text = "Cancel render" if running else "Close"
	_range_option.disabled = running or _range_option.item_count == 0
	_tail_spin.editable = not running
	_until_silent.disabled = running
	_bit_depth_option.disabled = running
	_path_edit.editable = not running
	_browse_button.disabled = running
	_master_check.disabled = running
	_stem_tree.mouse_filter = Control.MOUSE_FILTER_IGNORE if running else Control.MOUSE_FILTER_STOP


func _set_status(text: String, fraction: float) -> void:
	_status_label.text = text
	_progress_bar.value = fraction * 100.0
	_progress_bar.visible = text != ""


func _on_export_pressed() -> void:
	if service == null:
		return
	if _source == Source.CLIPS:
		_prepare_clip_export()
		return
	_save_settings()
	var job_id := service.start(build_options())
	if job_id != "":
		_export_job_id = job_id
		_set_status("Rendering…", 0.0)
	_update_buttons()


## Ask about clips that may come out silent (REQ-007) and files that would be replaced (REQ-009),
## one prompt after the other, then start the batch.
func _prepare_clip_export() -> void:
	_pending_prompts = PackedStringArray()
	var silent := ClipExportPlan.possibly_silent(_clip_instances, project, effects_level())
	if not silent.is_empty():
		var names := PackedStringArray()
		for inst in silent:
			names.append(inst.clip.name if inst.clip else "Clip")
		_pending_prompts.append("%s may be silent: %s muted, or silenced by another channel's solo.\n\n%s" % [
			"This clip" if silent.size() == 1 else "%d clips" % silent.size(),
			"its channel is" if silent.size() == 1 else "their channels are",
			", ".join(names)])
	var existing := ClipExportPlan.existing(clip_paths())
	if not existing.is_empty():
		_pending_prompts.append("%d file%s already exist%s in the folder and will be replaced." % [
			existing.size(), "" if existing.size() == 1 else "s", "s" if existing.size() == 1 else ""])
	_next_prompt()


## The prompt waiting for an answer, or "" when none is.
func pending_prompt() -> String:
	return _pending_prompts[0] if not _pending_prompts.is_empty() else ""


func _next_prompt() -> void:
	if _pending_prompts.is_empty():
		_start_clip_export()
		return
	_confirm_dialog.dialog_text = _pending_prompts[0]
	if not Utils.is_test_mode():
		_confirm_dialog.popup_centered()


func _on_confirm_confirmed() -> void:
	if not _pending_prompts.is_empty():
		_pending_prompts.remove_at(0)
	_next_prompt()


## Go back: nothing is written.
func _on_confirm_canceled() -> void:
	_pending_prompts = PackedStringArray()


func _start_clip_export() -> void:
	_save_settings()
	if service.start_batch(build_clip_jobs()):
		_batch_running = true
		_set_status("Rendering 1 of %d…" % _clip_instances.size(), 0.0)
	_update_buttons()


func _on_cancel_pressed() -> void:
	if service != null and service.is_running:
		_cancel_button.disabled = true
		_set_status("Cancelling…", service.progress)
		# The engine removes the partial file and answers /render/failed, which resets the dialog.
		service.cancel()
	else:
		hide()


func _on_close_requested() -> void:
	# A running render keeps going; closing only hides the window.
	hide()


func _on_browse_pressed() -> void:
	if _source == Source.CLIPS:
		_file_dialog.current_dir = _path_edit.text
	else:
		_file_dialog.current_path = _path_edit.text
	_file_dialog.popup_centered_ratio(0.6)


func _on_dir_selected(dir: String) -> void:
	_path_edit.text = dir
	_update_clip_info()
	_update_buttons()


func _on_file_selected(path: String) -> void:
	if not path.to_lower().ends_with(".wav"):
		path += ".wav"
	_path_edit.text = path
	_update_buttons()


func _on_progress(_job_id: String, fraction: float) -> void:
	_set_status("Rendering… %d%%" % int(fraction * 100.0), fraction)


func _on_finished(job_id: String, paths: PackedStringArray) -> void:
	_set_status("Done: %d file%s written" % [paths.size(), "" if paths.size() == 1 else "s"], 1.0)
	if job_id != "" and job_id == _export_job_id:
		_export_job_id = ""
		Notifier.notify("Export finished", "%d file%s written" % [paths.size(), "" if paths.size() == 1 else "s"])
	_cancel_button.disabled = false
	_update_buttons()


func _on_failed(job_id: String, error: String) -> void:
	_set_status("Cancelled" if error == RenderService.CANCELLED else "Failed: " + error, 0.0)
	if job_id != "" and job_id == _export_job_id:
		_export_job_id = ""
		if error != RenderService.CANCELLED:
			Notifier.notify("Export failed", error)
	_cancel_button.disabled = false
	_update_buttons()


## REQ-014: which file of how many, and the progress of the whole batch.
func _on_batch_progress(index: int, count: int, fraction: float) -> void:
	_set_status("Rendering %d of %d…" % [index + 1, count], fraction)


## REQ-014 / REQ-015: report what was written, and which file failed.
func _on_batch_finished(paths: PackedStringArray, error: String, failed_index: int) -> void:
	var written := "%d file%s written" % [paths.size(), "" if paths.size() == 1 else "s"]
	if error == "":
		_set_status("Done: " + written, 1.0)
	elif error == RenderService.CANCELLED:
		_set_status("Cancelled: " + written, 0.0)
	else:
		_set_status("File %d failed: %s. %s" % [failed_index + 1, error, written], 0.0)
	if _batch_running:
		_batch_running = false
		if error == "":
			Notifier.notify("Export finished", written)
		elif error != RenderService.CANCELLED:
			Notifier.notify("Export failed", "File %d: %s (%s)" % [failed_index + 1, error, written])
	_cancel_button.disabled = false
	_update_buttons()


func _on_running_changed(_running: bool) -> void:
	_update_buttons()


## Restore the clip-mode choices and per-file options saved by the last export.
func _load_settings() -> void:
	if _settings_loaded:
		return
	_settings_loaded = true
	var saved = Sonara.get_config(CONFIG_KEY, {})
	if not saved is Dictionary:
		return
	var level := int(saved.get("effects", ClipExportPlan.Level.FULL))
	if level in [ClipExportPlan.Level.CLIP_ONLY, ClipExportPlan.Level.TRACK, ClipExportPlan.Level.FULL]:
		_effects_option.select(level)
	_clip_folder = String(saved.get("folder", _clip_folder))
	_prefix_edit.text = String(saved.get("prefix", ""))
	_normalize_check.button_pressed = bool(saved.get("normalize", false))
	_normalize_spin.value = float(saved.get("normalize_db", DEFAULT_NORMALIZE_DB))
	_mono_check.button_pressed = bool(saved.get("mono", false))
	_trim_check.button_pressed = bool(saved.get("trim_silence", false))


func _save_settings() -> void:
	var folder := _path_edit.text.strip_edges() if _source == Source.CLIPS else _clip_folder
	Sonara.set_config(CONFIG_KEY, {
		"effects": int(effects_level()),
		"folder": folder,
		"prefix": _prefix_edit.text,
		"normalize": _normalize_check.button_pressed,
		"normalize_db": _normalize_spin.value,
		"mono": _mono_check.button_pressed,
		"trim_silence": _trim_check.button_pressed,
	})
	Sonara.save_config()


func _disconnect_service() -> void:
	if service == null or not is_instance_valid(service):
		return
	for pair in [[service.progress_changed, _on_progress], [service.job_finished, _on_finished],
			[service.job_failed, _on_failed], [service.batch_progress, _on_batch_progress],
			[service.batch_finished, _on_batch_finished]]:
		if pair[0].is_connected(pair[1]):
			pair[0].disconnect(pair[1])
