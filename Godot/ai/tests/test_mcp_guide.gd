# test_mcp_guide.gd
# Headless tests for PromptTemplate.split, McpGuide and ProjectContextTool (spec 063,
# REQ-006/REQ-007/REQ-008): the guide part carries the conventions and the user's
# instructions but no project state; the overview carries the project and the selection.
# Run: godot --headless --path Godot -s ai/tests/test_mcp_guide.gd -- --test
#
# The scripts reference the Sonara autoload by bare name, so — like test_names_and_delete.gd —
# they are loaded with load() inside run_tests() instead of named by class. The tests pass
# the shipped template explicitly so they never read the user's ~/.config prompt.
extends TestBase

const SHIPPED_PATH := "res://ai/prompt/system_prompt.md"
const TRACK_NAME := "Zebra Pad"
const USER_TEXT := "Prefer minor keys and short answers."

var _sonara: Node
var _template_script: GDScript
var _context_script: GDScript
var _guide_script: GDScript
var _tool_script: GDScript
var _project_script: GDScript
var _editor_script: GDScript
var _shipped: String


func suite_name() -> String:
	return "MCP guide tests"


func run_tests() -> void:
	_sonara = root.get_node("Sonara")
	_template_script = load("res://ai/prompt/PromptTemplate.gd")
	_context_script = load("res://ai/prompt/PromptContext.gd")
	_guide_script = load("res://ai/mcp/McpGuide.gd")
	_tool_script = load("res://ai/mcp/ProjectContextTool.gd")
	_project_script = load("res://data/Project.gd")
	_editor_script = load("res://editor/Editor.gd")
	_shipped = FileAccess.get_file_as_string(SHIPPED_PATH)
	_test_split_shipped()
	_test_split_without_project_heading()
	_test_instructions()
	_test_project_overview()
	_test_tool()


func _test_split_shipped() -> void:
	var parts: Dictionary = _template_script.split(_shipped)
	var guide: String = parts.guide
	var project: String = parts.project
	_assert(guide + project == _shipped, "split of the shipped template loses nothing")
	_assert(guide.contains("# Instructions") and guide.contains("{user_instructions}"), "guide holds the instructions section")
	_assert(not guide.contains("# Project") and not guide.contains("{tracks}"), "guide holds no project section")
	_assert(project.begins_with("# Project") and project.contains("{tracks}"), "project part starts at # Project")


func _test_split_without_project_heading() -> void:
	var custom := "You are a terse helper.\n\nAlways use {user_instructions}.\n## Project notes\n{tracks}\n"
	var parts: Dictionary = _template_script.split(custom)
	_assert(parts.guide == custom, "without # Project the whole template is the guide")
	var shipped_project: String = _template_script.split(_shipped).project
	_assert(parts.project == shipped_project, "without # Project the shipped template supplies the project part")
	var fenced := "Intro\n```\n# Project\n```\nMore\n"
	_assert(_template_script.split(fenced).guide == fenced, "a # Project line inside a code fence is not the heading")


func _test_instructions() -> void:
	_setup_project()
	var ctx: Object = _context_script.new()
	ctx.register("user_instructions", func() -> String: return USER_TEXT)
	var text: String = _guide_script.instructions(ctx, _shipped)
	_assert(text.begins_with(_guide_script.PREFACE), "instructions start with the MCP preface")
	_assert(text.contains("Composing with sections:") and text.contains("Score text has one line per track"), "instructions contain the score-text section")
	_assert(text.contains(USER_TEXT), "instructions contain the user instructions")
	_assert(_template_script.referenced_names(text).is_empty() and not text.contains("{"), "instructions contain no {variable} token")
	_assert(not text.contains(TRACK_NAME), "instructions contain no track name from the project")
	_assert(not text.contains("# Project"), "instructions contain no project section")
	var custom := "Guide {tracks} {tempo} {user_instructions} {unknown_thing}\n"
	var blanked: String = _guide_script.instructions(ctx, custom)
	_assert(not blanked.contains(TRACK_NAME) and not blanked.contains("{"), "variables other than user_instructions are blanked: %s" % blanked)
	_assert(blanked.contains(USER_TEXT), "user instructions expanded in a custom guide")


func _test_project_overview() -> void:
	var s := _setup_project()
	var ctx: Object = _context_script.new()
	var text: String = _guide_script.project_overview(ctx, s.editor, _shipped)
	_assert(text.begins_with("# Project"), "overview starts at # Project")
	_assert(text.contains(TRACK_NAME), "overview lists the project's tracks")
	_assert(text.contains("Tempo: %d BPM" % int(s.project.tempo)), "overview has the tempo")
	_assert(not text.contains("{tracks}") and not text.contains("Composing with sections"), "overview is rendered and has no guide text")
	_assert(text.contains("## Selection:\n_Nothing selected._"), "overview says when nothing is selected")
	s.editor.selected_tracks.append(s.track)
	text = _guide_script.project_overview(ctx, s.editor, _shipped)
	_assert(text.contains("## Selection:\n- Track: \"%s\"" % TRACK_NAME), "overview lists the selection lines: %s" % text.get_slice("## Selection:", 1))


func _test_tool() -> void:
	var tool: Object = _tool_script.new()
	_assert(tool.get_name() == "get_project_context", "tool name")
	_assert(tool.is_read_only(), "get_project_context is read-only")
	_sonara.editor = _editor_script.new() # an editor with no project open
	var none: Dictionary = tool.execute({})
	_assert(none.get("ok") == false and none.get("error") == "No project open", "no project gives No project open")
	_setup_project()
	var out: Dictionary = tool.execute({})
	_assert(out.get("ok") == true and str(out.get("text", "")).contains("## Selection:"), "tool returns the overview text")


func _setup_project() -> Dictionary:
	var project: Object = _project_script.new()
	var editor: Object = _editor_script.new()
	editor.project = project
	_sonara.editor = editor
	project.create_instrument_track(TRACK_NAME)
	var track: Object = null
	for t in project.tracks:
		if t.name == TRACK_NAME:
			track = t
	return {"project": project, "editor": editor, "track": track}
