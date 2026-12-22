# ListProjectTool.gd
class_name ListProjectTool extends AiTool


func get_name() -> String:
	return "list_project"


func get_description() -> String:
	return "List the open project: name, file and whether it has unsaved changes, tempo, time signature, PPQ, markers, tracks, and mixer channels (compact). Disabled (silent) ones are only named, in disabled_tracks and disabled_channels (those not already named as tracks); include_disabled lists them in full, with disabled_by naming the parents that are off. hidden marks rows that are out of view but still play."


func get_parameters() -> Dictionary:
	return {"type": "object", "properties": {"include_disabled": DisabledToolUtil.INCLUDE_PARAM}}


func is_read_only() -> bool:
	return true


func execute(args: Dictionary) -> Dictionary:
	var project = require_project()
	if project is Dictionary:
		return project
	var tracks: Array = []
	var shown_tracks := DisabledToolUtil.split(project, project.tracks, args)
	for t in shown_tracks.listed:
		tracks.append(compact_track(t))
	var channels: Array = []
	var shown_channels := DisabledToolUtil.split(project, project.channels, args)
	for c in shown_channels.listed:
		channels.append(compact_channel(project, c))
	var markers: Array = []
	for m in ListMarkersTool.sorted_markers(project):
		markers.append(ListMarkersTool.describe_marker(project, m))
	var file := ProjectFileInfo.describe(Sonara.editor)
	var data := {
		"name": ProjectFileInfo.display_name(Sonara.editor),
		"file": file.text,
		"file_path": file.path,
		"file_kind": file.kind,
		"unsaved_changes": file.unsaved_changes,
		"tempo": project.tempo,
		"time_signature": "%d/%d" % [project.time_numerator, project.time_denominator],
		"ppq": project.ppq,
		"markers": markers,
		"tracks": tracks,
		"channels": channels,
	}
	if not shown_tracks.names.is_empty():
		data["disabled_tracks"] = shown_tracks.names
	var other_channels := Array(shown_channels.names).filter(func(n): return not shown_tracks.names.has(n))
	if not other_channels.is_empty():
		data["disabled_channels"] = other_channels
	return ok(data)
