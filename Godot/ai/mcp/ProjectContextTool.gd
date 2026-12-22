# ProjectContextTool.gd
# get_project_context: the project overview the built-in assistant gets with every request,
# plus the current selection (spec 063, REQ-008). Registered with the MCP server only; the
# built-in assistant already has this text in its system prompt.
class_name ProjectContextTool extends AiTool


var _context: PromptContext


## `context` supplies the `{variable}` values; a fresh PromptContext when omitted.
func _init(context: PromptContext = null) -> void:
	_context = context if context else PromptContext.new()


func get_name() -> String:
	return "get_project_context"


func get_description() -> String:
	return (
		"Overview of the project open in Sonara: name, file and whether it has unsaved changes, tempo, time signature, markers, playhead, selected range, "
		+ "tracks, clips, mixer, devices on the focused channel, and what the user has selected (tracks, range, clips, "
		+ "channels). Call it at the start of a task and when the user says \"this\" or \"the selection\"."
	)


func is_read_only() -> bool:
	return true


func execute(_args: Dictionary) -> Dictionary:
	var project = require_project()
	if project is Dictionary:
		return project
	return ok_text(McpGuide.project_overview(_context, Sonara.editor))
