# test_clip_export_plan.gd
# Spec 061: ClipExportPlan file names (REQ-008), jobs per effects level (REQ-005), Clip only
# availability, possibly-silent clips (REQ-007) and existing targets (REQ-009).
#
# Scripts that reference autoloads are loaded at run time rather than named as global classes.
# Run: godot --headless --path Godot -s tests/test_clip_export_plan.gd -- --test
extends TestBase

const CLIP_AUDIO := 0  # Clip.ClipType.AUDIO
const CLIP_MIDI := 1   # Clip.ClipType.MIDI
const CLIP_ONLY := 0   # ClipExportPlan.Level
const TRACK := 1
const FULL := 2

var _project_script: GDScript
var _plan: GDScript


func suite_name() -> String:
	return "Clip export plan"


func run_tests() -> void:
	_project_script = load("res://data/Project.gd")
	_plan = load("res://export/ClipExportPlan.gd")
	_test_file_names()
	_test_jobs_per_level()
	_test_clip_only_needs_audio_clips()
	_test_possibly_silent()
	_test_existing()


## A project with an audio track; returns [project, track, channel].
func _project() -> Array:
	var project: Object = _project_script.new()
	var made: Dictionary = project.create_audio_track("Audio")
	return [project, made.track, made.channel]


func _add(project: Object, track: Object, clip_name: String, start: int, length: int = 960,
		type: int = CLIP_AUDIO) -> Object:
	var clip: Object = project.create_clip(clip_name, type)
	clip.content_length_ticks = length
	return track.create_clip_instance(clip, start, length)


func _test_file_names() -> void:
	var made := _project()
	var project: Object = made[0]
	var track: Object = made[1]
	# Given out of timeline order: numbering still follows the timeline.
	var c := _add(project, track, "Hit/Metal", 1920)
	var a := _add(project, track, "Hit/Metal", 0)
	var door := _add(project, track, "Door", 480)
	var b := _add(project, track, "Hit/Metal", 960)
	var names: PackedStringArray = _plan.file_names([c, a, door, b], "sfx_")
	_assert(names == PackedStringArray(["sfx_Hit_Metal 03.wav", "sfx_Hit_Metal 01.wav",
			"sfx_Door.wav", "sfx_Hit_Metal 02.wav"]),
			"same names numbered in timeline order, a unique name unnumbered: %s" % [names])
	_assert(_plan.file_names([door], "") == PackedStringArray(["Door.wav"]), "no prefix")

	var many: Array = []
	for i in 120:
		many.append(_add(project, track, "Hit", i * 10))
	var numbered: PackedStringArray = _plan.file_names(many, "")
	_assert(numbered[0] == "Hit 001.wav" and numbered[119] == "Hit 120.wav",
			"120 clips are padded to three digits: %s, %s" % [numbered[0], numbered[119]])


func _test_jobs_per_level() -> void:
	var made := _project()
	var project: Object = made[0]
	var track: Object = made[1]
	var channel: Object = made[2]
	var late := _add(project, track, "Late", 3840, 1920)
	var early := _add(project, track, "Early", 0, 960)
	var form := {"tail_seconds": 3.0, "until_silent": true, "bit_depth": 16,
			"normalize_db": -1.0, "mono": true}

	var full: Array = _plan.jobs([late, early], "/tmp/fx", "", FULL, form)
	_assert(full.size() == 2, "one job per clip")
	var job: Dictionary = full[0]
	_assert(job.start_tick == 0 and job.end_tick == 960, "jobs follow the timeline, covering the instance")
	_assert(job.master_path == "/tmp/fx/Early.wav" and job.stems.is_empty()
			and not job.has("pre_stems"), "Track and master effects writes the master")
	_assert(job.solo_instance.track_id == track.id and job.solo_instance.instance_id == early.id,
			"the job plays only its instance")
	_assert(job.tail_seconds == 3.0 and job.until_silent and job.bit_depth == 16, "tail and depth from the form")
	_assert(job.normalize_db == -1.0 and job.mono and not job.has("trim_silence"), "per-file options carried")
	_assert(full[1].start_tick == 3840 and full[1].end_tick == 5760, "second clip's range")

	var stem: Dictionary = _plan.jobs([early], "/tmp/fx", "", TRACK, form)[0]
	_assert(stem.master_path == "" and stem.stems == [{"channel_id": channel.id, "path": "/tmp/fx/Early.wav"}],
			"Track effects writes the channel stem")

	var clip_only: Dictionary = _plan.jobs([early], "/tmp/fx", "", CLIP_ONLY, form)[0]
	_assert(clip_only.master_path == "" and clip_only.stems.is_empty()
			and clip_only.pre_stems == [{"channel_id": channel.id, "path": "/tmp/fx/Early.wav"}],
			"Clip only writes the pre-device stem")
	_assert(clip_only.tail_seconds == 0.0 and not clip_only.until_silent, "Clip only has no tail")

	var svc: GDScript = load("res://core/RenderService.gd")
	for j in full:
		_assert(svc.validate(j) == "", "a plan job is valid: %s" % [svc.validate(j)])
	var paths: PackedStringArray = _plan.paths([late, early], "/tmp/fx", "")
	_assert(paths == PackedStringArray(["/tmp/fx/Early.wav", "/tmp/fx/Late.wav"]), "paths in job order")


func _test_clip_only_needs_audio_clips() -> void:
	var made := _project()
	var project: Object = made[0]
	var track: Object = made[1]
	var audio := _add(project, track, "A", 0)
	var midi := _add(project, track, "M", 960, 960, CLIP_MIDI)
	_assert(_plan.allows_clip_only([audio]), "audio only allows Clip only")
	_assert(not _plan.allows_clip_only([audio, midi]), "a MIDI clip rules it out")
	_assert(not _plan.allows_clip_only([]), "nothing selected rules it out")


func _test_possibly_silent() -> void:
	var made := _project()
	var project: Object = made[0]
	var track: Object = made[1]
	var channel: Object = made[2]
	var other: Dictionary = project.create_audio_track("Other")
	var a := _add(project, track, "A", 0)
	var b := _add(project, other.track, "B", 0)
	_assert(_plan.possibly_silent([a, b], project, FULL).is_empty(), "nothing muted or soloed")
	channel.mute = true
	var silent: Array = _plan.possibly_silent([a, b], project, TRACK)
	_assert(silent.size() == 1 and silent[0] == a, "a clip on a muted channel")
	_assert(_plan.possibly_silent([a, b], project, CLIP_ONLY).is_empty(), "Clip only is before the fader")
	channel.mute = false
	other.channel.solo = true
	silent = _plan.possibly_silent([a, b], project, FULL)
	_assert(silent.size() == 1 and silent[0] == a, "a clip silenced by another channel's solo")


func _test_existing() -> void:
	var dir := OS.get_cache_dir().path_join("sonara_test_clip_export_plan")
	DirAccess.make_dir_recursive_absolute(dir)
	var present := dir.path_join("Hit.wav")
	FileAccess.open(present, FileAccess.WRITE).store_string("x")
	var found: PackedStringArray = _plan.existing(PackedStringArray([present, dir.path_join("Gone.wav")]))
	_assert(found == PackedStringArray([present]), "only the existing target is reported")
	DirAccess.remove_absolute(present)
