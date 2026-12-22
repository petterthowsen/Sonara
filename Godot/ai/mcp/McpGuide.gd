# McpGuide.gd
# Text the MCP server gives clients (spec 063, REQ-007/REQ-008), built from the user's prompt
# template split at its `# Project` heading: the guide part becomes the connection
# instructions (no project state), the project part the `get_project_context` overview.
class_name McpGuide extends RefCounted


## Put in front of the guide part of the template.
const PREFACE := (
	"You are connected to Sonara, a Linux DAW, through its MCP server. The tools act on the project open in Sonara right now, and mutating calls are undoable in Sonara (one undo step per call).\n"
	+ "Call `get_project_context` for the current project (tempo, tracks, clips, mixer) and what the user has selected; the guidance below is what Sonara's built-in assistant follows."
)
## Variable the guide keeps; every other `{variable}` in it is blanked.
const KEPT_VARIABLE := "user_instructions"
## Variable and line the overview always has: a user's own template may predate them (spec 064).
const FILE_VARIABLE := "project_file"
const FILE_LINE := "- File: {project_file}"


## Connection instructions: the preface, then the template's guide part with
## `{user_instructions}` expanded and every other variable blanked. `template` defaults to
## the user's prompt template (PromptTemplate.load_text()).
static func instructions(context: PromptContext, template: String = "") -> String:
	var text := template if not template.is_empty() else PromptTemplate.load_text()
	var guide: String = PromptTemplate.split(text).guide
	var values := {}
	for name in PromptTemplate.referenced_names(guide):
		values[name] = context.get_value(name) if name == KEPT_VARIABLE and context else ""
	var body := _tidy(PromptTemplate.expand(guide, values))
	return PREFACE + "\n\n" + body + "\n"


## Project overview: the template's project part rendered like the built-in assistant's
## system prompt (with the file line added when the template lacks it), then a `## Selection:`
## list with the chat composer's selection lines.
static func project_overview(context: PromptContext, editor: Editor, template: String = "") -> String:
	var text := template if not template.is_empty() else PromptTemplate.load_text()
	var project_part: String = PromptTemplate.split(text).project
	if not PromptTemplate.referenced_names(project_part).has(FILE_VARIABLE):
		# Right under the `# Project` heading, the one line split() guarantees.
		var heading_end := project_part.find("\n")
		if heading_end < 0:
			heading_end = project_part.length()
		project_part = project_part.insert(heading_end, "\n\n" + FILE_LINE)
	var values := {}
	for name in PromptTemplate.referenced_names(project_part):
		if context and context.has_variable(name):
			values[name] = context.get_value(name)
	var out := _tidy(PromptTemplate.expand(project_part, values))
	return out + "\n\n## Selection:\n" + selection_text(editor) + "\n"


## One `- ` line per SelectionContext item, or `_Nothing selected._`.
static func selection_text(editor: Editor) -> String:
	var lines: PackedStringArray = []
	for item in SelectionContext.collect(editor):
		if item is Dictionary and not str(item.get("text", "")).is_empty():
			lines.append("- " + str(item.text))
	return "\n".join(lines) if not lines.is_empty() else "_Nothing selected._"


## Collapse runs of blank lines left by blanked variables and trim the ends.
static func _tidy(text: String) -> String:
	var out := text
	while out.contains("\n\n\n"):
		out = out.replace("\n\n\n", "\n\n")
	return out.strip_edges()
