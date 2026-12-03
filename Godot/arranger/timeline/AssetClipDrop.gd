# AssetClipDrop.gd
# Browser assets dropped on a timeline track become clips. One asset is placed at the drop tick
# as before. Several assets (the Browser's multi-select drag, an Array of Asset) are laid out back
# to back from the drop tick in Browser order, each at its file's length, as one undo step.
#
# A length that is not known yet (the file was never decoded) starts at the 4-beat placeholder;
# the Project re-packs the dropped group when the engine reports it (`Project.track_drop_sequence`).
# A group drop needs free space: it is refused when its layout would overlap a clip on the track.
class_name AssetClipDrop extends RefCounted


## The assets of a timeline drop payload: one Asset or an Array of them, all audio or MIDI
## files. [] for anything else (devices, presets, mixed payloads), which the timeline refuses.
static func assets_of(data: Variant) -> Array[Asset]:
	var assets: Array[Asset] = []
	if data is Asset:
		assets.append(data)
		return assets
	if not data is Array or (data as Array).is_empty():
		return assets
	for item in data:
		if not item is Asset or not ((item as Asset).is_audio() or (item as Asset).is_midi()):
			return [] as Array[Asset]
		assets.append(item)
	return assets


## True when `track` takes `assets` as clips: it holds clips, and audio only where audio may go.
static func accepts(track: Track, assets: Array[Asset]) -> bool:
	if track == null or not track.has_clips() or assets.is_empty():
		return false
	for asset in assets:
		if asset.is_audio() and not track.accepts_audio_clips():
			return false
	return true


## Length in ticks `asset` gets when it lands at `start_tick`, or 0 when its duration is unknown.
## Audio uses the duration of a pool clip of the same file or the Browser's decoded info, at the
## clip tempo its import would pick there (same formula as `Clip.content_length_for_tempo`).
## MIDI files get the default 4 beats.
static func known_length(project: Project, asset: Asset, start_tick: int) -> int:
	if not asset.is_audio():
		return project.ppq * 4
	var duration_s := known_duration_s(project, asset.path)
	if duration_s <= 0.0:
		return 0
	var project_bpm := project.tempo_map.get_bpm_at_tick(float(start_tick), project.tempo)
	var bpm: float = AudioImportDefaults.for_file(asset.path, project_bpm)["bpm"]
	return int(duration_s * (bpm / 60.0) * float(maxi(1, project.ppq)))


## Duration in seconds of the audio file at `path` if anything already decoded it, else 0.
static func known_duration_s(project: Project, path: String) -> float:
	for clip: Clip in project.clips.values():
		if clip.type != Clip.ClipType.AUDIO or clip.audio_file_path != path:
			continue
		if clip.audio_duration_seconds > 0.0:
			return clip.audio_duration_seconds
		if clip.audio_frames > 0 and clip.audio_sample_rate > 0:
			return float(clip.audio_frames) / float(clip.audio_sample_rate)
	return PreviewPlayer.known_duration_s(path)


## Where each asset lands: [{asset, start, length, known}], back to back from `drop_tick`.
## Unknown lengths take the 4-beat placeholder (`known` false).
static func plan(project: Project, assets: Array[Asset], drop_tick: int) -> Array[Dictionary]:
	var layout: Array[Dictionary] = []
	var pos := drop_tick
	for asset in assets:
		var length := known_length(project, asset, pos)
		var known := length > 0
		if not known:
			length = project.ppq * 4
		layout.append({"asset": asset, "start": pos, "length": length, "known": known})
		pos += length
	return layout


## True when the planned clips overlap no clip on `track`. A single asset always fits: a lone
## drop lands where it is dropped, as it always has.
static func fits(track: Track, layout: Array[Dictionary]) -> bool:
	if layout.size() <= 1:
		return true
	var start: int = layout[0].start
	var end: int = layout[-1].start + layout[-1].length
	return not track.has_clip_overlap(start, end - start)


## Whether dropping `assets` on `track` at `drop_tick` would place clips.
static func can_drop(project: Project, track: Track, assets: Array[Asset], drop_tick: int) -> bool:
	if project == null or not accepts(track, assets):
		return false
	return fits(track, plan(project, assets, drop_tick))


## Create the clips of the drop as one history step ("Create Clip", or "Drop Clips" for a group).
## Returns the new instances in order; [] when the drop is refused.
static func commit(project: Project, track: Track, assets: Array[Asset], drop_tick: int) -> Array[ClipInstance]:
	var created: Array[ClipInstance] = []
	if project == null or not accepts(track, assets):
		return created
	var layout := plan(project, assets, drop_tick)
	if not fits(track, layout):
		return created
	var cmds: Array[Command] = []
	for entry in layout:
		var asset: Asset = entry.asset
		var clip := project.create_clip_from_asset(asset, track.color, entry.start)
		if asset.is_audio() and entry.known:
			clip.content_length_ticks = entry.length
		# create_clip_from_asset already adds to the pool; only the instance is undoable here
		cmds.append(ClipInstanceCreateCommand.new(track, clip, entry.start, entry.length, project, false))
	HistoryUtil.execute_many("Drop Clips", cmds)
	for cmd: ClipInstanceCreateCommand in cmds:
		if cmd.instance:
			created.append(cmd.instance)
	if cmds.size() > 1:
		# The decode callbacks re-pack the group at the files' lengths (and fix the redo data)
		project.track_drop_sequence(drop_tick, cmds)
	else:
		var cmd: ClipInstanceCreateCommand = cmds[0]
		if cmd.clip.type == Clip.ClipType.AUDIO and not layout[0].known:
			# The decode callback will stretch this instance (and the command's redo data) to the file length
			project.track_placeholder_instance(cmd.clip, cmd)
	return created
