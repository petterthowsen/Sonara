# test_project_file_tools.gd
# Headless tests for the project file part of spec 064: a tool call marks the project as having
# unsaved changes (REQ-011), the file and saved state the assistant is told (REQ-008), and
# save_project_as (REQ-009, REQ-010).
# Run: godot --headless --path Godot -s ai/tests/test_project_file_tools.gd -- --test
#
# Uses the real Editor scene, because opening, saving and closing go through it. AppPaths points
# at a temp dir throughout, so the user's projects, config and recent files are never touched.
# Scripts that reach autoloads are loaded with load() inside run_tests().
extends TestBase

var _sonara: Node
var _editor: Control
var _project_script: GDScript
var _registry: Object
var _protocol: Object
var _dir: String


func suite_name() -> String:
	return "Project file tool tests"


func run_tests() -> void:
	_dir = OS.get_cache_dir().path_join("sonara_test_project_file_%d" % Time.get_ticks_usec())
	AppPaths.env_override = {
		"HOME": _dir, "DOCUMENTS": _dir.path_join("docs"), "XDG_CONFIG_HOME": _dir.path_join("config"),
		"XDG_CACHE_HOME": _dir.path_join("cache"), "XDG_STATE_HOME": _dir.path_join("state"),
	}
	DirAccess.make_dir_recursive_absolute(_dir)
	_sonara = root.get_node("Sonara")
	_project_script = load("res://data/Project.gd")
	_registry = load("res://ai/tools/ToolRegistry.gd").create_default()
	_protocol = load("res://ai/mcp/McpProtocol.gd").new(_registry, load("res://ai/tools/ToolGate.gd").new(),
		load("res://ai/prompt/PromptContext.gd").new(), func() -> String: return "")
	_editor = load("res://editor/Editor.tscn").instantiate()
	_editor.name = "Editor"
	root.add_child(_editor)
	await process_frame
	await process_frame
	_sonara.editor = _editor

	await _test_tool_call_marks_modified()
	await _test_flag_inside_a_batch()
	await _test_save_inside_a_batch()
	await _test_lifecycle_stays_clean()
	_test_editor_edits()
	await _test_file_info()
	_test_overview_file_line()
	await _test_save_as()
	await _test_save_as_refusals()
	await _test_save_as_failure()

	_editor.close_project()
	_editor.queue_free()
	await process_frame
	AppPaths.env_override = {}
	_remove_dir(_dir)


# --- helpers ---------------------------------------------------------------

func _remove_dir(path: String) -> void:
	for f in DirAccess.get_files_at(path):
		DirAccess.remove_absolute(path.path_join(f))
	for d in DirAccess.get_directories_at(path):
		_remove_dir(path.path_join(d))
	DirAccess.remove_absolute(path)


## Open a fresh project (with one track, "Lead") as if loaded from `path`.
func _open(path: String = "") -> Object:
	var project: Object = _project_script.new()
	project.create_instrument_track("Lead")
	_editor.open_project(project, path, false)
	return project


## Run one tool the way an MCP client does. Returns the `tools/call` result.
func _mcp(tool_name: String, args: Dictionary = {}) -> Dictionary:
	var body := {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": tool_name, "arguments": args}}
	var reply: Dictionary = await _protocol.handle({}, JSON.stringify(body))
	return JSON.parse_string(reply.body).result


# --- unsaved flag (REQ-011) -------------------------------------------------

func _test_tool_call_marks_modified() -> void:
	_open(_dir.path_join("song.sonara"))
	_assert(not _editor.is_modified, "a freshly opened project is clean")
	var result := await _mcp("list_tracks")
	_assert(not result.isError and not _editor.is_modified, "a read-only call leaves it clean")
	result = await _mcp("rename_track", {"track": "Nobody", "name": "X"})
	_assert(result.isError and not _editor.is_modified, "a failed call leaves it clean")
	var emitted: Array = []
	var on_modified := func(): emitted.append(true)
	_editor.project_modified.connect(on_modified)
	result = await _mcp("set_mixer", {"channel": "Lead", "volume_db": -10.0})
	_assert(not result.isError and _editor.history.undo_count() == 1, "one edit, one undo step: %d, %s" % [_editor.history.undo_count(), result])
	_assert(_editor.is_modified, "one tool edit on a clean project gives it unsaved changes")
	_assert(emitted.size() == 1, "project_modified is emitted once: %d" % emitted.size())
	_editor.project_modified.disconnect(on_modified)
	_assert(QuitGuard.needs_prompt(_editor.project != null, _editor.is_modified), "quitting would ask")
	_editor.undo()
	_assert(not _editor.is_modified, "undoing back to the saved state is clean again")
	_editor.redo()
	_assert(_editor.is_modified, "redo is a change again")


## While a batch is still open (a slow tool may follow the edit) quitting must already ask.
func _test_flag_inside_a_batch() -> void:
	_open(_dir.path_join("song.sonara"))
	_editor.history.begin_macro("Assistant")
	_editor.history.mark_save_point()
	_assert(not _editor.is_modified, "an empty batch is no change")
	await _registry.execute("set_mixer", {"channel": "Lead", "volume_db": -10.0})
	_assert(_editor.is_modified, "an edit counts before its batch is finished")
	await _registry.execute("set_tempo", {"time_signature": "3/4"})
	_assert(_editor.is_modified, "a time signature change keeps the flag")
	_editor.history.end_macro()
	_assert(_editor.is_modified and _editor.history.undo_count() == 1, "still changed when the batch lands")


## The file then holds the edits of a batch that is one undo step later on, so neither having
## nor undoing that step matches the file.
func _test_save_inside_a_batch() -> void:
	_open()
	var path := _dir.path_join("batch.sonara")
	_editor.history.begin_macro("Assistant")
	await _registry.execute("set_mixer", {"channel": "Lead", "volume_db": -10.0})
	_assert(await _editor.save_project(path), "saved inside the batch")
	_editor.history.end_macro()
	_assert(_editor.is_modified, "a batch that lands after the save shows as unsaved")
	_editor.undo()
	_assert(_editor.is_modified, "undoing that batch differs from the file")
	_assert(await _editor.save_project() and not _editor.is_modified, "the next save is clean")


func _test_lifecycle_stays_clean() -> void:
	var project := _open()
	var path := _dir.path_join("life.sonara")
	await _mcp("set_mixer", {"channel": "Lead", "volume_db": -10.0})
	_assert(await _editor.save_project(path), "saved")
	_assert(not _editor.is_modified, "clean after saving")
	await _mcp("set_mixer", {"channel": "Lead", "volume_db": -11.0})
	_assert(_editor.is_modified, "changed after an edit that follows a save")
	_assert(_editor.load_project(path) and _editor.project != project, "opened another project")
	_assert(not _editor.is_modified and not _editor.history.can_undo(), "clean after opening over a changed project")
	await process_frame
	_assert(not _editor.is_modified, "and a frame later")
	await _mcp("set_mixer", {"channel": "Lead", "volume_db": -12.0})
	_editor.close_project()
	_assert(not _editor.is_modified, "clean after closing")


## Edits made by the user, including the ones that mark the project themselves.
func _test_editor_edits() -> void:
	for edit in [
		["tempo", func(): _editor.set_tempo(97.0)],
		["time signature", func(): _editor.set_time_signature(7, 8)],
		["scale", func(): _editor.set_project_scale(2, "dorian")],
	]:
		_open(_dir.path_join("song.sonara"))
		edit[1].call()
		_assert(_editor.is_modified, "%s: changed" % edit[0])
		_editor.undo()
		_assert(not _editor.is_modified, "%s: undo is clean" % edit[0])


# --- file and saved state (REQ-008) -----------------------------------------

func _list_project() -> Dictionary:
	return (await _registry.execute("list_project", {})).data


func _test_file_info() -> void:
	var info: GDScript = load("res://ai/tools/ProjectFileInfo.gd")
	_open()
	var d: Dictionary = info.describe(_editor)
	_assert(d.kind == "new" and d.path == "" and not d.unsaved_changes and d.text.contains("never saved"), "new project: %s" % d.text)
	_assert(info.display_name(_editor) == _editor.project.project_name, "a new project shows its own name")

	var startup: String = _sonara.get_startup_project_path()
	_assert(startup.begins_with(_dir), "the startup path is in the temp dir")
	_open(startup)
	d = info.describe(_editor)
	_assert(d.kind == "startup_template" and d.path == startup and d.text.contains(startup)
		and d.text.contains("new project") and d.text.contains("don't change the template"), "startup template: %s" % d.text)
	_assert(info.display_name(_editor) == _editor.project.project_name, "nor is the template's file name shown as the name")

	var path := _dir.path_join("Night Drive.sonara")
	_open(path)
	var listed := await _list_project()
	_assert(listed.name == "Night Drive" and listed.file_path == path and listed.file_kind == "saved_file" and listed.unsaved_changes == false,
		"list_project on a saved file: %s" % listed.file)
	_editor.set_tempo(97.0)
	listed = await _list_project()
	_assert(listed.unsaved_changes == true and listed.file.contains(path) and listed.file.contains("has unsaved changes"), "after an edit: %s" % listed.file)
	_assert(_editor.project.project_name != "Night Drive", "the stored name is unchanged")


func _test_overview_file_line() -> void:
	var guide: GDScript = load("res://ai/mcp/McpGuide.gd")
	var ctx: Object = load("res://ai/prompt/PromptContext.gd").new()
	var path := _dir.path_join("Night Drive.sonara")
	_open(path)
	var line := "- File: `%s` (no unsaved changes)" % path
	var shipped := FileAccess.get_file_as_string("res://ai/prompt/system_prompt.md")
	_assert(shipped.count("{project_file}") == 1, "the shipped template has the variable once")
	var cases := [
		["shipped template", shipped],
		["edited copy without the variable", shipped.replace("- File: {project_file}\n", "")],
		["variable only in the guide part", "File {project_file}\n\n# Project\n- Name: {project_name}\n"],
		["own layout using the variable", "Hi\n\n# Project\nOpen now - File: {project_file}\n"],
		["heading only", "Hi\n\n# Project"],
		["no project part", "Hi\n"],
	]
	for c in cases:
		var text: String = guide.project_overview(ctx, _editor, c[1])
		_assert(text.begins_with("# Project\n") and text.count(line) == 1 and text.count(path) == 1, "%s: file line exactly once" % c[0])
	_assert(guide.project_overview(ctx, _editor, shipped).contains("- Name: Night Drive\n"), "the overview shows the file's name")


# --- save_project_as (REQ-009, REQ-010) -------------------------------------

func _test_save_as() -> void:
	var projects: String = _sonara.get_projects_dir()
	_assert(projects.begins_with(_dir) and not DirAccess.dir_exists_absolute(projects), "no projects folder yet, and it would be in the temp dir")
	_open()
	var result := await _mcp("save_project_as", {"name": "Song A"})
	var first := projects.path_join("Song A.sonara")
	_assert(not result.isError and str(result.content[0].text).contains(first), "reports the full path: %s" % result.content[0].text)
	_assert(FileAccess.file_exists(first) and _editor.project_path == first, "the file exists and Sonara continues in it")
	_assert(not _editor.is_modified and _editor.history.undo_count() == 0, "saved: clean, and no undo step")
	_assert(_sonara.get_recent_projects().has(first), "it is a recent project")

	var before := FileAccess.get_file_as_string(first)
	await _mcp("set_mixer", {"channel": "Lead", "volume_db": -10.0})
	result = await _mcp("save_project_as", {"name": "Song B.sonara"})
	var second := projects.path_join("Song B.sonara")
	_assert(not result.isError and _editor.project_path == second and not _editor.is_modified, "a trailing .sonara is dropped: %s" % _editor.project_path)
	_assert(FileAccess.get_file_as_string(first) == before, "the previous file keeps its last saved content")
	_assert(_editor.load_project(second), "the new file opens")
	var lead: Array = _editor.project.channels.filter(func(c): return c.name == "Lead")
	_assert(lead.size() == 1 and is_equal_approx(lead[0].volume, -10.0), "with the edit in it")

	var startup: String = _sonara.get_startup_project_path()
	_open(startup)
	result = await _mcp("save_project_as", {"name": "From Template"})
	_assert(not result.isError and _editor.project_path == projects.path_join("From Template.sonara"), "a startup template project can be saved")
	_assert(not FileAccess.file_exists(startup), "the template is not written")


func _test_save_as_refusals() -> void:
	var projects: String = _sonara.get_projects_dir()
	var taken := projects.path_join("Song A.sonara")
	var before := FileAccess.get_file_as_string(taken)
	DirAccess.make_dir_absolute(projects.path_join("Folder.sonara"))
	var path := _dir.path_join("open.sonara")
	_open(path)
	_editor.set_tempo(97.0)
	var files := DirAccess.get_files_at(projects)
	var result := await _mcp("save_project_as", {"name": "Song A"})
	_assert(result.isError and str(result.content[0].text).contains("\"Song A 2\""), "a taken name is refused with a free one: %s" % result.content[0].text)
	_assert(FileAccess.get_file_as_string(taken) == before, "the existing file is untouched")
	for name in ["", "  ", ".sonara", ".hidden", "..", "../escape", "sub/song", "/tmp/song", "a\\b", "a:b", "what?", "50%", "two\nlines", "x".repeat(300), "Folder"]:
		result = await _mcp("save_project_as", {"name": name})
		_assert(result.isError, "refused: \"%s\" %s" % [name.left(20).c_escape(), str(result.content[0].text).left(60)])
	result = await _mcp("save_project_as")
	_assert(result.isError, "refused without a name")
	_assert(DirAccess.get_files_at(projects) == files, "nothing was written")
	_assert(_editor.project_path == path and _editor.is_modified, "the project stays in its file, still unsaved")


func _test_save_as_failure() -> void:
	var blocker := _dir.path_join("blocker")
	FileAccess.open(blocker, FileAccess.WRITE).close()
	var tool: Object = _registry.get_tool("save_project_as")
	tool.projects_dir_override = blocker.path_join("projects")
	_open()
	var out: Dictionary = await _registry.execute("save_project_as", {"name": "Song"})
	_assert(out.ok == false and _editor.project_path.is_empty(), "a folder that can't be made is an error: %s" % out.get("error", ""))
	tool.projects_dir_override = ""
	_editor.close_project()
	out = await _registry.execute("save_project_as", {"name": "Song"})
	_assert(out.ok == false and out.error == "No project open", "no project open")
