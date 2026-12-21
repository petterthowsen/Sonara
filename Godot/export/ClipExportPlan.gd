## Clip export (spec 061): everything the export dialog needs to turn selected clip instances into
## one render job each, without UI. File names (REQ-008), the jobs per effects level (REQ-005),
## whether Clip only is available, which clips may come out silent (REQ-007) and which target
## files already exist (REQ-009).
##
## Jobs are `RenderService.start` option Dictionaries for `RenderService.start_batch`.
class_name ClipExportPlan extends RefCounted

## How much of the signal chain a clip file includes.
enum Level {
	## The clip as placed (gain, fades, reverse, stretch mode), before any device.
	CLIP_ONLY,
	## Through its track's channel: devices, fader and pan; no sends, buses or master.
	TRACK,
	## As heard in the full mix: channel, sends, buses and the master chain.
	FULL,
}

## Same-named files are numbered with at least this many digits.
const MIN_NUMBER_DIGITS := 2
const EXTENSION := ".wav"


## `instances` sorted into timeline order: by start, then by track order, then by id.
static func timeline_order(instances: Array) -> Array:
	var sorted := instances.duplicate()
	sorted.sort_custom(func(a, b) -> bool:
		if a.start_ticks != b.start_ticks:
			return a.start_ticks < b.start_ticks
		var ao: int = a.track.order if a.track else 0
		var bo: int = b.track.order if b.track else 0
		if ao != bo:
			return ao < bo
		return String(a.id) < String(b.id))
	return sorted


## The file name of each instance, in the order given: `<prefix><clip name>.wav` with characters
## that aren't valid in file names replaced. A name only one clip has is not numbered; clips that
## share a name are all numbered in timeline order, zero-padded to the widest number (at least
## two digits): `Hit 01.wav`, `Hit 02.wav`.
static func file_names(instances: Array, prefix: String) -> PackedStringArray:
	var bases: Dictionary = {}  # instance -> base name
	var groups: Dictionary = {}  # base name -> instances in timeline order
	for inst in timeline_order(instances):
		var base := _base_name(inst, prefix)
		bases[inst] = base
		if not groups.has(base):
			groups[base] = []
		groups[base].append(inst)
	var names := PackedStringArray()
	for inst in instances:
		var base: String = bases[inst]
		var group: Array = groups[base]
		if group.size() == 1:
			names.append(base + EXTENSION)
			continue
		var digits := maxi(MIN_NUMBER_DIGITS, str(group.size()).length())
		var number := str(group.find(inst) + 1).pad_zeros(digits)
		names.append("%s %s%s" % [base, number, EXTENSION])
	return names


static func _base_name(inst, prefix: String) -> String:
	var clip_name := ""
	if inst.clip != null:
		clip_name = String(inst.clip.name).strip_edges()
	if clip_name == "":
		clip_name = "Clip"
	return (prefix + clip_name).validate_filename()


## One render job per instance, in timeline order, writing to `folder`. `form` carries the
## dialog's shared settings: tail_seconds, until_silent, bit_depth, and the per-file options
## normalize_db (absent = off), mono, trim_silence. Clip only renders no tail: nothing after the
## clip's devices exists to ring on.
static func jobs(instances: Array, folder: String, prefix: String, level: Level,
		form: Dictionary) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var ordered := timeline_order(instances)
	var names := file_names(ordered, prefix)
	for i in ordered.size():
		var inst = ordered[i]
		var path := folder.path_join(names[i])
		var channel_id: int = inst.track.default_channel_id if inst.track else -1
		var job := {
			"start_tick": int(inst.start_ticks),
			"end_tick": int(inst.get_end_ticks()),
			"tail_seconds": float(form.get("tail_seconds", 0.0)),
			"until_silent": bool(form.get("until_silent", false)),
			"master_path": "",
			"bit_depth": int(form.get("bit_depth", 24)),
			"stems": [],
			"solo_instance": {"track_id": int(inst.track.id) if inst.track else -1,
					"instance_id": String(inst.id)},
		}
		match level:
			Level.CLIP_ONLY:
				job["pre_stems"] = [{"channel_id": channel_id, "path": path}]
				job["tail_seconds"] = 0.0
				job["until_silent"] = false
			Level.TRACK:
				job["stems"] = [{"channel_id": channel_id, "path": path}]
			_:
				job["master_path"] = path
		for key in ["normalize_db", "mono", "trim_silence"]:
			if form.has(key):
				job[key] = form[key]
		out.append(job)
	return out


## The files `jobs` would write, in the same (timeline) order.
static func paths(instances: Array, folder: String, prefix: String) -> PackedStringArray:
	var out := PackedStringArray()
	for name in file_names(timeline_order(instances), prefix):
		out.append(folder.path_join(name))
	return out


## Clip only reads the clip's audio before the devices, so it needs audio clips only.
static func allows_clip_only(instances: Array) -> bool:
	if instances.is_empty():
		return false
	for inst in instances:
		if inst == null or inst.clip == null or inst.clip.type != Clip.ClipType.AUDIO:
			return false
	return true


## Instances whose file would probably be silent at `level`: their channel is muted, or another
## channel is soloed while theirs is not. Clip only is before the fader, so never. A warning only:
## routing (a soloed bus the channel feeds) can make it wrong, and the engine has the last word.
static func possibly_silent(instances: Array, project, level: Level) -> Array:
	var out: Array = []
	if level == Level.CLIP_ONLY or project == null:
		return out
	var soloed: Array = []
	for channel in project.channels:
		if channel.solo:
			soloed.append(channel)
	for inst in timeline_order(instances):
		var channel = null
		if inst.track:
			channel = project.get_channel_by_id(inst.track.default_channel_id)
		if channel == null:
			continue
		if channel.mute or (not soloed.is_empty() and not channel.solo):
			out.append(inst)
	return out


## The paths among `paths` that already exist.
static func existing(paths: PackedStringArray) -> PackedStringArray:
	var out := PackedStringArray()
	for path in paths:
		if FileAccess.file_exists(path):
			out.append(path)
	return out
