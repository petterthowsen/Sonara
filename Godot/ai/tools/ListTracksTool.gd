# ListTracksTool.gd
class_name ListTracksTool extends AiTool


func get_name() -> String:
	return "list_tracks"


func get_description() -> String:
	return "List arrangement tracks: name, type, parent (when nested; rows are in arranger tree order), channel (only if it differs from the track name), clip_count, color."


func is_read_only() -> bool:
	return true


func execute(_args: Dictionary) -> Dictionary:
	var project = require_project()
	if project is Dictionary:
		return project
	var tracks: Array = []
	for t in project.get_visual_track_list():
		tracks.append(compact_track(t))
	return ok({"tracks": tracks})
