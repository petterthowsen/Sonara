# ListTracksTool.gd
class_name ListTracksTool extends AiTool


func get_name() -> String:
	return "list_tracks"


func get_description() -> String:
	return "List arrangement tracks: name, type, parent (when nested; rows are in arranger tree order), channel (only if it differs from the track name), clip_count, color. Disabled (silent) ones are only named, in disabled_tracks; include_disabled lists them in full, with disabled_by naming the parents that are off. hidden marks rows that are out of view but still play."


func get_parameters() -> Dictionary:
	return {"type": "object", "properties": {"include_disabled": DisabledToolUtil.INCLUDE_PARAM}}


func is_read_only() -> bool:
	return true


func execute(args: Dictionary) -> Dictionary:
	var project = require_project()
	if project is Dictionary:
		return project
	var tracks: Array = []
	var shown := DisabledToolUtil.split(project, project.get_visual_track_list(), args)
	for t in shown.listed:
		tracks.append(compact_track(t))
	var data := {"tracks": tracks}
	if not shown.names.is_empty():
		data["disabled_tracks"] = shown.names
	return ok(data)
