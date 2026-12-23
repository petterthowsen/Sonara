# AssetClipDrop.gd
# Audio and MIDI files dropped on one timeline track become clips (TimelineDropTarget picks the
# track). One asset is placed at the drop tick. Several assets (an Array of Asset) are laid out
# back to back from the drop tick in the given order, each at its file's length, as one undo step.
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
		data = [data]
	if not data is Array:
		return assets
	for item in data:
		if not item is Asset or not ((item as Asset).is_audio() or (item as Asset).is_midi()):
			return [] as Array[Asset]
		assets.append(item)
	return assets


## Assets for the audio files among `paths` (a drop from the file manager), others left out.
static func from_files(paths: PackedStringArray) -> Array[Asset]:
	var assets: Array[Asset] = []
	for path in paths:
		if path.get_extension().to_lower() not in FileSystemAssetProvider.AUDIO_EXTENSIONS:
			continue
		var asset := Asset.new()
		asset.type = Asset.TYPE.Audio
		asset.path = path
		asset.name = path.get_file()
		assets.append(asset)
	return assets


## `assets` by file name, the way file managers sort: ignoring case, numbers by value.
static func in_name_order(assets: Array[Asset]) -> Array[Asset]:
	var sorted := assets.duplicate()
	sorted.sort_custom(func(a: Asset, b: Asset) -> bool:
		var by_name := a.path.get_file().filenocasecmp_to(b.path.get_file())
		return by_name < 0 if by_name != 0 else a.path < b.path)
	return sorted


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
	if project == null or not accepts(track, assets):
		return []
	var layout := plan(project, assets, drop_tick)
	if not fits(track, layout):
		return []
	var cmds := create_commands(project, track, layout)
	HistoryUtil.execute_many("Drop Clips", cmds)
	return follow_lengths(project, cmds, layout)


## The commands (not run yet) that create the clips of `layout` (from plan()) on `track`.
static func create_commands(project: Project, track: Track, layout: Array[Dictionary]) -> Array[Command]:
	var cmds: Array[Command] = []
	for entry in layout:
		var asset: Asset = entry.asset
		var clip := project.create_clip_from_asset(asset, track.color, entry.start)
		if asset.is_audio() and entry.known:
			clip.content_length_ticks = entry.length
		# create_clip_from_asset already adds to the pool; only the instance is undoable here
		cmds.append(ClipInstanceCreateCommand.new(track, clip, entry.start, entry.length, project, false))
	return cmds


## Once `cmds` (from create_commands()) ran: let their clips follow the files' lengths as the engine
## reports them. Returns the new instances in order.
static func follow_lengths(project: Project, cmds: Array[Command], layout: Array[Dictionary]) -> Array[ClipInstance]:
	var created: Array[ClipInstance] = []
	for cmd: ClipInstanceCreateCommand in cmds:
		if cmd.instance:
			created.append(cmd.instance)
	if cmds.size() > 1:
		# The decode callbacks re-pack the group at the files' lengths (and fix the redo data)
		project.track_drop_sequence(layout[0].start, cmds)
	else:
		var cmd: ClipInstanceCreateCommand = cmds[0]
		if cmd.clip.type == Clip.ClipType.AUDIO and not layout[0].known:
			# The decode callback will stretch this instance (and the command's redo data) to the file length
			project.track_placeholder_instance(cmd.clip, cmd)
	return created
