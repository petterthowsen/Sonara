# SaveProjectAsTool.gd
# save_project_as: Save As into a new file in the projects folder (spec 064, REQ-009, REQ-010).
# Never overwrites. Not undoable.
class_name SaveProjectAsTool extends AiTool


## File name limit of common Linux file systems, in bytes.
const MAX_FILE_NAME_BYTES := 255

## Tests: save here instead of in the user's projects folder.
var projects_dir_override: String = ""


func get_name() -> String:
	return "save_project_as"


func get_description() -> String:
	return (
		"Save the open project as a new file in the user's projects folder. Sonara continues in the new file; "
		+ "the previous file keeps its last saved content. Refuses a name that is already taken, so it never "
		+ "overwrites. Not undoable. Use it when the user asks to save, or to keep the current file as it is."
	)


func get_parameters() -> Dictionary:
	return {
		"type": "object",
		"properties": {
			"name": {"type": "string", "description": "New file name without a folder, e.g. \"Night Drive\""},
		},
		"required": ["name"],
	}


func execute(args: Dictionary) -> Dictionary:
	var project = require_project()
	if project is Dictionary:
		return project
	var name := _base_name(str(args.get("name", "")))
	var error := _name_error(name)
	if not error.is_empty():
		return fail(error)
	var dir := projects_dir_override if not projects_dir_override.is_empty() else Sonara.get_projects_dir()
	if not DirAccess.dir_exists_absolute(dir) and DirAccess.make_dir_recursive_absolute(dir) != OK:
		return fail("Couldn't create the projects folder %s; nothing was saved" % dir)
	var path := dir.path_join(name + ProjectFileInfo.EXTENSION)
	if _exists(path):
		return fail("%s already exists and is not overwritten; nothing was saved. Use another name, e.g. \"%s\"" % [path, _free_name(dir, name)])
	var editor: Editor = Sonara.editor
	var previous := editor.project_path
	if not await editor.save_project(path):
		return fail("Couldn't save the project to %s" % path)
	var text := "Saved as %s. Sonara continues in this file." % path
	if not previous.is_empty():
		text += " %s keeps its last saved content." % previous
	return ok_text(text, {"path": path, "previous_path": previous})


## `raw` trimmed and without a trailing `.sonara`.
static func _base_name(raw: String) -> String:
	var name := raw.strip_edges()
	if name.to_lower().ends_with(ProjectFileInfo.EXTENSION):
		name = name.left(-ProjectFileInfo.EXTENSION.length())
	return name


## Why `name` can't be a file name, or "".
static func _name_error(name: String) -> String:
	if name.is_empty():
		return "name is empty; nothing was saved"
	var plain := name == name.validate_filename() and not name.begins_with(".")
	for i in name.length():
		plain = plain and name.unicode_at(i) >= 32
	if not plain:
		return "\"%s\" is not a plain file name; nothing was saved. Leave out folders, a leading dot and : / \\ ? * \" | %% < >" % name
	if (name + ProjectFileInfo.EXTENSION).to_utf8_buffer().size() > MAX_FILE_NAME_BYTES:
		return "name is too long for a file name; nothing was saved"
	return ""


static func _exists(path: String) -> bool:
	return FileAccess.file_exists(path) or DirAccess.dir_exists_absolute(path)


## First of "<name> 2", "<name> 3", … that is not taken in `dir`.
static func _free_name(dir: String, name: String) -> String:
	var i := 2
	while _exists(dir.path_join("%s %d%s" % [name, i, ProjectFileInfo.EXTENSION])):
		i += 1
	return "%s %d" % [name, i]
