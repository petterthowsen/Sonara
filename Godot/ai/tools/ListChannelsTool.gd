# ListChannelsTool.gd
class_name ListChannelsTool extends AiTool


func get_name() -> String:
	return "list_channels"


func get_description() -> String:
	return "List mixer channels: name, type, volume_db, pan, mute, solo, output, sends, device names. Route targets are Master, None, Hardware Out [N], or a channel name. Disabled (silent) ones are only named, in disabled_channels; include_disabled lists them in full, with disabled_by naming the parents that are off. hidden marks rows that are out of view but still play."


func get_parameters() -> Dictionary:
	return {"type": "object", "properties": {"include_disabled": DisabledToolUtil.INCLUDE_PARAM}}


func is_read_only() -> bool:
	return true


func execute(args: Dictionary) -> Dictionary:
	var project = require_project()
	if project is Dictionary:
		return project
	var channels: Array = []
	var shown := DisabledToolUtil.split(project, project.channels, args)
	for c in shown.listed:
		channels.append(compact_channel(project, c))
	var data := {"channels": channels}
	if not shown.names.is_empty():
		data["disabled_channels"] = shown.names
	return ok(data)
