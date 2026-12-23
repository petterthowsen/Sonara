# TimelineDropTarget.gd
# Where audio/MIDI files dropped on the arranger timeline land: as clips on the hovered track, or
# on new tracks. The timeline's drop handlers, its drop preview and file-manager drops all resolve
# through here, so the preview shows exactly what the drop does. Nothing changes before commit().
#
# - One file on a track goes on that track.
# - Several files get a new track each, below the hovered track. Sequential (Shift held) lays them
#   back to back on the hovered track instead.
# - Over the empty area below the tracks the new tracks go last: one per file, or a single one
#   holding all of them when sequential.
# Several files are taken in file name order.
class_name TimelineDropTarget extends RefCounted

enum Kind { NONE, ONTO_TRACK, NEW_TRACKS }

## Height of a new track's row in the preview (a new Track's default height).
const NEW_ROW_HEIGHT := 48.0

var kind: Kind = Kind.NONE

## Snapped tick of the (first) clip.
var tick: int = 0

## The track the clips go on (ONTO_TRACK).
var track: Track = null

## Files per track: one entry for ONTO_TRACK, one per new track for NEW_TRACKS.
var lanes: Array = []

## Parent track id and sibling the first new track goes after (null = last at the root).
var parent_id: int = -1
var after_sibling: Track = null

## Preview: [{row: Rect2, name: String, clips: [{rect: Rect2, name: String}]}] in global
## coordinates. `row` has no area on an existing track; `name` is a new track's.
var preview_lanes: Array[Dictionary] = []

## Preview: global insert line between two tracks; no area when there is none.
var insert_line: Rect2 = Rect2()

var _project: Project = null


## True when a drop here would create clips.
func is_valid() -> bool:
	return kind != Kind.NONE


## Whether Shift asks for the files back to back on one track.
static func sequential_held() -> bool:
	return Input.is_key_pressed(KEY_SHIFT)


## Resolve dropping `data` (an Asset, or an Array of them) at global `mouse` on `timeline`.
static func resolve(timeline: Timeline, data: Variant, mouse: Vector2, sequential: bool) -> TimelineDropTarget:
	var target := TimelineDropTarget.new()
	var assets := AssetClipDrop.in_name_order(AssetClipDrop.assets_of(data))
	if timeline == null or timeline.project == null or assets.is_empty():
		return target
	target._project = timeline.project
	target._resolve(timeline, assets, mouse, sequential)
	return target


## Create the clips, and tracks where needed, as one history step. Returns the new instances in
## order; [] when there was nothing to do.
func commit() -> Array[ClipInstance]:
	var created: Array[ClipInstance] = []
	match kind:
		Kind.ONTO_TRACK:
			created = AssetClipDrop.commit(_project, track, _assets(0), tick)
		Kind.NEW_TRACKS:
			created = _commit_new_tracks()
	return created


func _commit_new_tracks() -> Array[ClipInstance]:
	var created: Array[ClipInstance] = []
	var new_tracks: Array[Track] = []
	var cmds: Array[Command] = []
	var after := after_sibling
	for i in lanes.size():
		var assets := _assets(i)
		var create := TrackCreateCommand.new(_project, _track_kind(assets), assets[0].get_display_name())
		create.do()
		if create.track == null:
			push_error("[TimelineDropTarget] Failed to create a track for %s" % assets[0].path)
			continue
		cmds.append(create)
		new_tracks.append(create.track)
		if after:
			var before := TrackReorderCommand.capture_layout(_project)
			if _project.place_track(create.track, parent_id, after):
				cmds.append(TrackReorderCommand.new(_project, before, TrackReorderCommand.capture_layout(_project)))
			after = create.track
		var layout := AssetClipDrop.plan(_project, assets, tick)
		var clip_cmds := AssetClipDrop.create_commands(_project, create.track, layout)
		for cmd in clip_cmds:
			cmd.do()
		cmds.append_array(clip_cmds)
		created.append_array(AssetClipDrop.follow_lengths(_project, clip_cmds, layout))
	HistoryUtil.record_many("Drop Files", cmds)
	if not new_tracks.is_empty() and Sonara and Sonara.editor:
		Sonara.editor.select_tracks(new_tracks, new_tracks.back())
	return created


func _resolve(timeline: Timeline, assets: Array[Asset], mouse: Vector2, sequential: bool) -> void:
	if not DragDrop.is_point_visible(timeline, mouse):
		return
	var local := timeline.make_canvas_position_local(mouse)
	tick = maxi(0, int(timeline.pixels_to_ticks(local.x)))
	if timeline.grid_helper:
		tick = maxi(0, timeline.grid_helper.snap_ticks(tick))

	var hovered: TimelineTrack = null
	var rows_end := 0.0
	for child in timeline.get_children():
		if not (child is TimelineTrack or child is AutomationLaneRow) or not child.visible:
			continue
		var rect := (child as Control).get_rect()
		rows_end = maxf(rows_end, rect.end.y)
		if child is TimelineTrack and local.y >= rect.position.y and local.y < rect.end.y:
			hovered = child
	if hovered == null and local.y < rows_end:
		return  # An automation lane takes no clips.

	if hovered and (assets.size() == 1 or sequential):
		_resolve_onto(timeline, hovered, assets)
		return

	kind = Kind.NEW_TRACKS
	if sequential:
		lanes = [assets]
	else:
		lanes = assets.map(func(asset: Asset) -> Array: return [asset])
	if hovered:
		parent_id = hovered.track.parent_track_id
		after_sibling = hovered.track
		_preview_insert(timeline, hovered.track)
	else:
		_preview_new_rows(timeline, rows_end)


func _resolve_onto(timeline: Timeline, row: TimelineTrack, assets: Array[Asset]) -> void:
	if not AssetClipDrop.can_drop(_project, row.track, assets, tick):
		return
	kind = Kind.ONTO_TRACK
	track = row.track
	lanes = [assets]
	preview_lanes = [{"row": Rect2(), "name": "", "clips": _clip_rects(timeline, assets, row.get_global_rect())}]


## A line below `below` and everything shown inside it.
func _preview_insert(timeline: Timeline, below: Track) -> void:
	var bottom := 0.0
	for child in timeline.get_children():
		if (child is TimelineTrack or child is AutomationLaneRow) and child.visible \
				and _project.track_is_in_subtree(child.track.id, below):
			bottom = maxf(bottom, (child as Control).get_global_rect().end.y)
	var clip := DragDrop.visible_rect(timeline)
	var half := DropIndicator.LINE_WIDTH * 0.5
	insert_line = DropIndicator.line_rect(clampf(bottom, clip.position.y + half, clip.end.y - half), clip, false)


## Rows under the last track, where the new tracks will appear.
func _preview_new_rows(timeline: Timeline, rows_end: float) -> void:
	var area := timeline.get_global_rect()
	for i in lanes.size():
		var row := Rect2(area.position.x, area.position.y + rows_end + i * NEW_ROW_HEIGHT, area.size.x, NEW_ROW_HEIGHT)
		var assets := _assets(i)
		preview_lanes.append({
			"row": row,
			"name": assets[0].get_display_name(),
			"clips": _clip_rects(timeline, assets, row),
		})


func _clip_rects(timeline: Timeline, assets: Array[Asset], row: Rect2) -> Array[Dictionary]:
	var clips: Array[Dictionary] = []
	for entry in AssetClipDrop.plan(_project, assets, tick):
		var x := timeline.ticks_to_pixels(entry.start)
		var width := timeline.ticks_to_pixels(entry.start + entry.length) - x
		clips.append({
			"rect": Rect2(timeline.global_position.x + x, row.position.y, width, row.size.y),
			"name": (entry.asset as Asset).get_display_name(),
		})
	return clips


func _assets(lane: int) -> Array[Asset]:
	var assets: Array[Asset] = []
	assets.assign(lanes[lane])
	return assets


## An audio track, or an instrument track once a MIDI file goes on it.
static func _track_kind(assets: Array[Asset]) -> String:
	return "instrument" if assets.any(func(asset: Asset) -> bool: return asset.is_midi()) else "audio"
