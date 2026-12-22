# ProjectFileInfo.gd
# Which file the open project lives in and whether it is saved, for the assistant (spec 064,
# REQ-008). One source for the prompt, the MCP overview and list_project.
class_name ProjectFileInfo extends RefCounted


## Never saved to a file.
const KIND_NEW := "new"
## Opened from the startup template. To the user that is a new project: Save never writes the template.
const KIND_STARTUP := "startup_template"
const KIND_FILE := "saved_file"

const EXTENSION := ".sonara"


## `{path, kind, unsaved_changes, text}` for the editor's project. `path` is "" for a new project;
## `text` is one line for the model.
static func describe(editor: Editor) -> Dictionary:
	var path := editor.project_path if editor else ""
	var unsaved := editor.is_modified if editor else false
	var kind := KIND_FILE
	if path.is_empty():
		kind = KIND_NEW
	elif Sonara.is_startup_project_path(path):
		kind = KIND_STARTUP
	var state := "has unsaved changes" if unsaved else "no unsaved changes"
	var text := ""
	match kind:
		KIND_NEW:
			text = "none, a new project that was never saved (%s)" % state
		KIND_STARTUP:
			text = "none yet, a new project opened from the startup template `%s`; edits don't change the template (%s)" % [path, state]
		_:
			text = "`%s` (%s)" % [path, state]
	return {"path": path, "kind": kind, "unsaved_changes": unsaved, "text": text}


## Name to show for the project: the file's base name once it is saved, else the project's own
## name (which stays "Untitled" after a save).
static func display_name(editor: Editor) -> String:
	if editor == null or editor.project == null:
		return "Untitled"
	if describe(editor).kind == KIND_FILE:
		return editor.project_path.get_file().get_basename()
	return editor.project.project_name
