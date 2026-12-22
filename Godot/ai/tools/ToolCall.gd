# ToolCall.gd
# One running tool call as its caller sees it (spec 064): the caller cancels it, the tool reports
# progress. ToolRegistry.execute() puts it in AiTool.tool_call while the tool runs. Main thread only.
class_name ToolCall extends RefCounted

## The caller gave up. Only tools that wait for something slow and change nothing listen to it; a
## tool that has started editing the project finishes.
signal cancelled()
## `fraction` is 0.0–1.0.
signal progressed(fraction: float, message: String)

var _cancelled := false


## Emits `cancelled` once, however often it is called.
func cancel() -> void:
	if _cancelled:
		return
	_cancelled = true
	cancelled.emit()


func is_cancelled() -> bool:
	return _cancelled


func report_progress(fraction: float, message: String) -> void:
	progressed.emit(clampf(fraction, 0.0, 1.0), message)
