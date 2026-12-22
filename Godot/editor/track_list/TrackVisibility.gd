# TrackVisibility.gd
# Spec 047: every rule for showing and hiding tracks as a set, and for the project's visibility
# presets. Static functions over a Project, so hotkeys and the Track List panel share one path.
# Every mutating call is one undo step through HistoryUtil.
#
# Hidden lives on the channel (issue 70), so visibility is set per *target*: the track's linked
# channel, or the track itself when it has none. A target is hidden when any of its tracks is in the
# requested set; each target is set once.
class_name TrackVisibility extends RefCounted


## What `set_hidden` has to be called on for `track`: its linked channel, or the track itself.
static func target_of(_project: Project, track: Track) -> Object:
	var channel := track.get_linked_channel()
	return channel if channel != null else track


## Sorted IDs of the tracks whose own hidden flag is set (not the cascaded state).
static func capture(project: Project) -> Array[int]:
	var ids: Array[int] = []
	for track in project.tracks:
		if track.hidden:
			ids.append(track.id)
	ids.sort()
	return ids


## Command that makes exactly the tracks in `hidden_ids` hidden and every other track visible
## (IDs with no track are ignored), or null when no target changes. Not executed.
static func hidden_changes(project: Project, hidden_ids: Array) -> VisibilityStateCommand:
	var wanted := {}  # target -> bool hidden
	for track in project.tracks:
		var target := target_of(project, track)
		wanted[target] = bool(wanted.get(target, false)) or hidden_ids.has(track.id)
	var old_values := {}
	var new_values := {}
	for target in wanted:
		var hidden: bool = wanted[target]
		if target.hidden != hidden:
			old_values[target] = target.hidden
			new_values[target] = hidden
	if new_values.is_empty():
		return null
	return VisibilityStateCommand.new("Change Track Visibility", project, old_values, new_values)


## Hide exactly `hidden_ids` as one undo step. The active preset is left alone.
## `remember` and `focus` as in `_execute`.
static func apply_hidden_set(project: Project, hidden_ids: Array, label: String = "Change Track Visibility",
		remember: bool = true, focus: bool = false) -> void:
	_execute(project, label, hidden_changes(project, hidden_ids), project.visibility_presets.active_index,
		remember, focus)


## Make every track visible and clear the active preset, as one undo step.
static func show_all(project: Project) -> void:
	_execute(project, "Show All Tracks", hidden_changes(project, []), -1)


## Apply preset `index`: hide exactly the tracks it stores, show every other one, make it active.
## One undo step. Returns false (and does nothing) when no preset has that index.
static func apply_preset(project: Project, index: int) -> bool:
	var presets := project.visibility_presets
	if index < 0 or index >= presets.count():
		return false
	var ids: Array = presets.get_preset(index)["hidden_track_ids"]
	_execute(project, "Apply Visibility Preset", hidden_changes(project, ids), index)
	return true


## Ctrl-held group toggling. `shown` is the caller's list of preset indices currently combined (empty
## when no combination is under way). The first toggle starts a combination with just that preset;
## later ones add or remove it. The visible tracks are those visible in any combined preset; an
## empty combination shows all. Returns false (and does nothing) when no preset has that index.
static func toggle_group(project: Project, index: int, shown: Array[int]) -> bool:
	var presets := project.visibility_presets
	if index < 0 or index >= presets.count():
		return false
	if shown.has(index):
		shown.erase(index)
	else:
		shown.append(index)
	if shown.is_empty():
		show_all(project)
		return true
	if shown.size() == 1:
		return apply_preset(project, shown[0])
	var hidden_ids: Array[int] = []
	for track in project.tracks:
		var visible := false
		for i in shown:
			if not presets.get_preset(i)["hidden_track_ids"].has(track.id):
				visible = true
				break
		if not visible:
			hidden_ids.append(track.id)
	_execute(project, "Toggle Visibility Groups", hidden_changes(project, hidden_ids), -1)
	return true


## Re-apply the active preset, discarding unsaved changes. False when there is none.
static func reset_preset(project: Project) -> bool:
	return apply_preset(project, project.visibility_presets.active_index)


## Step through "All" and then the presets in order, wrapping at either end. `direction` is +1
## (next) or -1 (previous). With no active preset the current position is "All".
static func step_preset(project: Project, direction: int) -> void:
	var presets := project.visibility_presets
	var slots := presets.count() + 1  # slot 0 = All, slot n = preset n - 1
	var next := posmod(presets.active_index + 1 + direction, slots)
	if next == 0:
		show_all(project)
	else:
		apply_preset(project, next - 1)


## Spec 065: true when a clip on `track` overlaps `[start, end)`. Muted clips count; automation
## does not. A position is the range `[tick, tick + 1)`.
static func has_clip_in(track: Track, start: int, end: int) -> bool:
	for instance in track.clip_instances:
		if instance.start_ticks < end and instance.get_end_ticks() > start:
			return true
	return false


## Show only the tracks that have clips anywhere (plus the folders and groups around them). One undo
## step. Returns false, and changes nothing, when that would leave the arranger with no track.
static func show_only_with_content(project: Project) -> bool:
	return _apply_content_hidden(project, "Show Only Tracks With Content",
		_ids_without_content(project, func(t: Track) -> bool: return not t.clip_instances.is_empty()))


## `show_only_with_content`, counting only clips that overlap `[start, end)`.
static func show_only_with_content_in(project: Project, start: int, end: int) -> bool:
	return _apply_content_hidden(project, "Show Only Tracks With Content",
		_ids_without_content(project, func(t: Track) -> bool: return has_clip_in(t, start, end)))


## `show_only_with_content`, counting only clips at `tick`.
static func show_only_with_content_at(project: Project, tick: int) -> bool:
	return show_only_with_content_in(project, tick, tick + 1)


## Hide the tracks without clips and leave every other track as it is. Same return as above.
static func hide_without_content(project: Project) -> bool:
	var ids := _ids_without_content(project,
		func(t: Track) -> bool: return not t.clip_instances.is_empty())
	ids.append_array(capture(project))
	return _apply_content_hidden(project, "Hide Tracks Without Content", ids)


## True when there is a remembered state that differs from the current one.
static func can_restore_previous(project: Project) -> bool:
	var previous := project.previous_visibility
	if previous.is_empty():
		return false
	return hidden_changes(project, previous["hidden"]) != null \
		or _previous_preset_index(project) != project.visibility_presets.active_index


## Go back to the hidden tracks and active preset from before the last set-wide change, and
## remember the replaced state, so running it again switches back. One undo step. Returns false
## when there is nothing to restore.
static func restore_previous(project: Project) -> bool:
	if not can_restore_previous(project):
		return false
	var current := _visibility_state(project)
	_execute(project, "Restore Previous Visibility",
		hidden_changes(project, project.previous_visibility["hidden"]), _previous_preset_index(project), false)
	project.previous_visibility = current
	return true


## Shift-click on a track's toggle: show `track` with its ancestors and descendants and hide every
## other track. When that is already the visible state, show all tracks instead. One undo step; the
## active preset is left alone.
static func show_only(project: Project, track: Track) -> void:
	if is_only_visible_branch(project, track):
		apply_hidden_set(project, [], "Show All Tracks")
		return
	var visible_targets := _branch_targets(project, track, true)
	var hidden_ids: Array[int] = []
	for other in project.tracks:
		if not visible_targets.has(target_of(project, other)):
			hidden_ids.append(other.id)
	apply_hidden_set(project, hidden_ids, "Show Only Track", true, true)


## True when `track`'s branch (the track, its ancestors, its descendants) is the only visible part
## of the project.
static func is_only_visible_branch(project: Project, track: Track) -> bool:
	var visible_targets := _branch_targets(project, track, true)
	for other in project.tracks:
		var should_hide := not visible_targets.has(target_of(project, other))
		if other.hidden != should_hide:
			return false
	return true


## Make `track` and all its descendants visible and leave every other track as it is. One undo step.
static func show_branch(project: Project, track: Track) -> void:
	var shown_targets := _branch_targets(project, track, false)
	var hidden_ids: Array[int] = []
	for other in project.tracks:
		if other.hidden and not shown_targets.has(target_of(project, other)):
			hidden_ids.append(other.id)
	apply_hidden_set(project, hidden_ids, "Show Branch", false)


## True while `track` itself is visible but at least one of its descendants is hidden.
static func is_mixed(project: Project, track: Track) -> bool:
	if track.hidden:
		return false
	for descendant in _descendants(project, track):
		if descendant.hidden:
			return true
	return false


## True when the active preset's stored state differs from the current hidden tracks. Never true
## with no active preset.
static func is_dirty(project: Project) -> bool:
	var presets := project.visibility_presets
	if presets.active_index < 0 or presets.active_index >= presets.count():
		return false
	var existing := _track_id_set(project)
	var stored: Array[int] = []
	for id in presets.get_preset(presets.active_index)["hidden_track_ids"]:
		if existing.has(id):
			stored.append(id)
	stored.sort()
	return stored != capture(project)


## Text for the preset selector: the active preset ("1: Orchestra", plus " *" when it has unsaved
## changes), else "Custom" while something is hidden, else "All".
static func selector_label(project: Project) -> String:
	var presets := project.visibility_presets
	if presets.active_index >= 0 and presets.active_index < presets.count():
		var label := presets.display_name(presets.active_index)
		return label + " *" if is_dirty(project) else label
	return "Custom" if not capture(project).is_empty() else "All"


## Append a preset holding the current hidden state, named "Vis Group N" (N = its position), and
## make it active. One undo step. Returns its index.
static func add_preset(project: Project) -> int:
	var presets := project.visibility_presets
	var before := presets.snapshot()
	var index := presets.add("Vis Group %d" % (presets.count() + 1), capture(project))
	presets.set_active(index)
	_record_presets(project, "Add Visibility Preset", before)
	return index


static func rename_preset(project: Project, index: int, new_name: String) -> void:
	var presets := project.visibility_presets
	new_name = new_name.strip_edges()
	if new_name.is_empty() or index < 0 or index >= presets.count():
		return
	var before := presets.snapshot()
	presets.rename(index, new_name)
	_record_presets(project, "Rename Visibility Preset", before)


static func delete_preset(project: Project, index: int) -> void:
	var presets := project.visibility_presets
	if index < 0 or index >= presets.count():
		return
	var before := presets.snapshot()
	presets.remove(index)
	_record_presets(project, "Delete Visibility Preset", before)


## Move preset `index` to position `to` (ignored when out of range). The active preset follows.
static func move_preset(project: Project, index: int, to: int) -> void:
	var presets := project.visibility_presets
	if index < 0 or index >= presets.count() or to < 0 or to >= presets.count() or index == to:
		return
	var before := presets.snapshot()
	presets.move(index, to)
	_record_presets(project, "Move Visibility Preset", before)


## Store the current hidden state in the active preset. One undo step.
static func save_preset(project: Project) -> void:
	var presets := project.visibility_presets
	if presets.active_index < 0 or presets.active_index >= presets.count():
		return
	var before := presets.snapshot()
	presets.set_hidden_ids(presets.active_index, capture(project))
	_record_presets(project, "Save Visibility Preset", before)


## Execute `visibility` (may be null) together with a switch of the active preset to
## `active_index` (when it differs) as one history entry. With `remember`, a change of hidden tracks
## records the replaced state for Restore Previous Visibility; `focus` marks a focus action.
static func _execute(project: Project, label: String, visibility: VisibilityStateCommand, active_index: int,
		remember: bool = true, focus: bool = false) -> void:
	var remembering := remember and visibility != null
	if remembering:
		_remember(project)
	var cmds: Array[Command] = []
	if visibility != null:
		visibility.name = label
		cmds.append(visibility)
	var presets := project.visibility_presets
	if presets.active_index != active_index:
		var before := presets.snapshot()
		var after := presets.snapshot()
		after["active"] = active_index
		cmds.append(VisibilityPresetsStateCommand.new(label, presets, before, after))
	HistoryUtil.execute_many(label, cmds)
	if remembering:
		project.focus_visibility = capture(project) if focus else null


## Called before a set-wide change. While the current state is the untouched result of a focus
## action, the state from before that action stays the remembered one.
static func _remember(project: Project) -> void:
	if project.focus_visibility != null and project.focus_visibility == capture(project):
		return
	project.previous_visibility = _visibility_state(project)


static func _visibility_state(project: Project) -> Dictionary:
	var presets := project.visibility_presets
	var index := presets.active_index
	var active := index >= 0 and index < presets.count()
	return {
		"hidden": capture(project),
		"preset_index": index if active else -1,
		"preset_name": str(presets.get_preset(index)["name"]) if active else "",
	}


## The remembered preset's index, or -1 when it was deleted, moved or renamed since.
static func _previous_preset_index(project: Project) -> int:
	var presets := project.visibility_presets
	var index: int = project.previous_visibility["preset_index"]
	if index < 0 or index >= presets.count():
		return -1
	return index if str(presets.get_preset(index)["name"]) == project.previous_visibility["preset_name"] else -1


## Record an edit of the preset list that was already applied, if it changed anything.
static func _record_presets(project: Project, label: String, before: Dictionary) -> void:
	var after := project.visibility_presets.snapshot()
	if after == before:
		return
	var cmd := VisibilityPresetsStateCommand.new(label, project.visibility_presets, before, after)
	HistoryUtil.record(cmd)


## IDs of the tracks that are not kept: neither their target nor that of anything inside them
## belongs to a track for which `matches` is true. By target, so a shared channel stays visible.
static func _ids_without_content(project: Project, matches: Callable) -> Array[int]:
	var kept := {}
	for track in project.tracks:
		if not matches.call(track):
			continue
		var t: Track = track
		var seen := 0
		while t != null and seen < 64:
			kept[target_of(project, t)] = true
			t = project.get_track_by_id(t.parent_track_id) if t.parent_track_id >= 0 else null
			seen += 1
	var ids: Array[int] = []
	for track in project.tracks:
		if not kept.has(target_of(project, track)):
			ids.append(track.id)
	return ids


## Hide exactly `hidden_ids`, unless the arranger would then list no track.
static func _apply_content_hidden(project: Project, label: String, hidden_ids: Array[int]) -> bool:
	if not _any_listed_with(project, hidden_ids):
		return false
	apply_hidden_set(project, hidden_ids, label, true, true)
	return true


## Whether the arranger would list any track with `hidden_ids` hidden. Show Hidden Tracks is not
## taken into account; Show Disabled Tracks is.
static func _any_listed_with(project: Project, hidden_ids: Array[int]) -> bool:
	var show_disabled := bool(project.arranger_view.get("show_disabled", false))
	for track in project.tracks:
		if not show_disabled and ItemVisibility.track_disabled(project, track):
			continue
		var t: Track = track
		var seen := 0
		while t != null and seen < 64 and not hidden_ids.has(t.id):
			t = project.get_track_by_id(t.parent_track_id) if t.parent_track_id >= 0 else null
			seen += 1
		if t == null:
			return true
	return false


## Set of visibility targets for `track`, its descendants and (with `with_ancestors`) its ancestors.
static func _branch_targets(project: Project, track: Track, with_ancestors: bool) -> Dictionary:
	var targets := {}
	targets[target_of(project, track)] = true
	for descendant in _descendants(project, track):
		targets[target_of(project, descendant)] = true
	if with_ancestors:
		var parent: Track = project.get_track_by_id(track.parent_track_id) if track.parent_track_id >= 0 else null
		var seen := 0
		while parent != null and seen < 64:
			targets[target_of(project, parent)] = true
			parent = project.get_track_by_id(parent.parent_track_id) if parent.parent_track_id >= 0 else null
			seen += 1
	return targets


static func _descendants(project: Project, track: Track) -> Array[Track]:
	var out: Array[Track] = []
	for child in project.get_track_children(track):
		out.append(child)
		out.append_array(_descendants(project, child))
	return out


static func _track_id_set(project: Project) -> Dictionary:
	var ids := {}
	for track in project.tracks:
		ids[track.id] = true
	return ids
