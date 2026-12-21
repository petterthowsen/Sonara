# PromptTemplate.gd
# Load ~/.config/sonara/aichat/system_prompt.md (kept in step with the shipped default unless
# the user edited it) and expand {variables}.
class_name PromptTemplate extends RefCounted

static var logger := Log.make("PromptTemplate")


const USER_RELATIVE := "aichat/system_prompt.md"
const SHIPPED_PATH := "res://ai/prompt/system_prompt.md"
## Heading that starts the live-state part of the template (see split()).
const PROJECT_HEADING := "# Project"
## Sidecar next to the user's copy (`system_prompt.md.shipped-sha256`): one line holding the
## content_hash() of the shipped text the copy was made from. It names the file it belongs to
## and says what it holds, so a user who opens the folder can tell it is bookkeeping.
const SIDECAR_SUFFIX := ".shipped-sha256"

## content_hash() of every system prompt shipped before the sidecar existed, newest first, so a
## copy made by an older version (with no sidecar) is still recognised as unedited. Produced by
## hashing each `git show <commit>:<path>` of
## `git log --follow --name-only --format=%H -- Godot/ai/prompt/system_prompt.md` (the file was
## Godot/ai/system_prompt.md before 09c5939), normalised as content_hash() does, from 39c24c3 up
## to 41099f4 (the version at fd23981, before the sidecar). Releases that change the shipped
## prompt need no new entry: copies made since then carry their version in the sidecar.
const LEGACY_SHIPPED_HASHES: PackedStringArray = [
	"f564c15b08057f7c329517b0f101fca775e22c76dc1ff34b596a080fba678ae6", # 41099f4
	"a03ad9f534f2df9a976e0e98ece1d7dd509ead840209077e05f42aad79261e04", # b8cd8a0
	"dd0d6e7465e75afbcf856a6e0272970eeaf5acebaecbfbc8e60dde3029ecde37", # e01073e
	"870668c59f3daf9a4072f6c38396058c927e25ab1e05772d15c693e4d006e2c7", # ef17027
	"43fcee8a1d71791f76ad073ede5951f8e7ad73454ed25ef1142b841a8b3302c4", # be64741
	"8736a32acf923e521bf2cd74f0b4b33dfb3cc03897a58467883bd92decc1b997", # 88c65da
	"327017fcc5ec0b4b5637f4cdea9a0aee00616850724c96cdcaaa88040db98f25", # 9385bfb
	"8c8013c75d84deeea9f86c820ec1bf8ffa1cc2ba4437ee7843286f6fe61ebec9", # 6104c9c
	"dca12d55754f13bd88a7368f6cbd1d9a0fa091672e6d13dab60d713162e4a74c", # a7f9d4d
	"8ff24560e7ce5846c3ba20dcc68f0347adac0b0c4897bde0ebfd8ea2517827ac", # 226ea8c
	"d451f8171a09661c5c346c0c9018eb871b90c53d6f63a0a78676450e3fc4e310", # 75e2c1a
	"371afe79ef144ae34f93f8fba35c33849f8a4041030cf58c2eaaa6b21de4cfc0", # 0401a1c
	"f93a752ed01b094344ff37e77f879e2b184f0c14875ccfe7093dbd0cac108d85", # 77256bc
	"f96ad4b780bb112d3306d11767b549b54b9df7830f887c7ae4e396a7b3215b9e", # 09c5939, ace9616
	"dd0b56e66f0bb4bade28901ceaedc5f156a3d16cffd9deb198a5f1a0b0fdde96", # 39c24c3
]

## Paths whose copy was checked against the shipped prompt this run (see load_text_at()).
static var _synced_paths: Dictionary = {}
## How many "your edited copy is behind the default" notices were logged (read by tests).
static var notices_logged := 0


## User-editable prompt path under the Sonara config dir.
static func user_path() -> String:
	return AppPaths.config_dir().path_join(USER_RELATIVE)


## Return the current prompt text, keeping the user's copy in step with the shipped default
## (see sync_user_copy()). In test mode the shipped template is returned and the user's config
## is not touched.
static func load_text() -> String:
	if Utils.is_test_mode():
		return _shipped_text()
	return load_text_at(user_path(), _shipped_file_text())


## load_text() for the copy at `path` and the shipped text `shipped` ("" when it is missing).
## The copy is checked once per run, and again whenever it is found missing; every call still
## reads it, so an edit made while the app runs is used by the next request.
static func load_text_at(path: String, shipped: String) -> String:
	if not FileAccess.file_exists(path):
		_synced_paths.erase(path)
	if not _synced_paths.has(path):
		_synced_paths[path] = true
		sync_user_copy(path, shipped)
	if FileAccess.file_exists(path):
		var text := FileAccess.get_file_as_string(path)
		if not text.is_empty():
			return text
	return shipped if not shipped.is_empty() else _shipped_text()


## Hash used to compare prompt texts: SHA-256 of the text with CRLF and lone CR turned into LF
## and whitespace at the very end removed (an editor adding a final blank line is not an edit).
## Everything else, whitespace inside the text included, counts.
static func content_hash(text: String) -> String:
	var normalized := text.replace("\r\n", "\n").replace("\r", "\n").strip_edges(false, true)
	return normalized.sha256_text()


## Bring the copy at `path` in step with `shipped` and return what happened:
## - "created": the copy was missing and was written from `shipped`, with its sidecar.
## - "current": the copy already matches `shipped` (the sidecar is written if it was not).
## - "replaced": the copy matched an earlier shipped version (the sidecar's, or one in `legacy`)
##   and was never edited, so it was overwritten with `shipped`.
## - "edited": the user changed the copy; it is left alone. When the shipped prompt differs from
##   the version the copy came from (or that version is unknown), one notice is logged.
## - "none": there is no shipped text to compare with.
## A copy counts as unedited only when its content_hash() equals the hash of a text Sonara
## shipped, so replacing it loses nothing. A copy edited and later reverted to that text counts
## as unedited again. A missing or unreadable sidecar falls back to `legacy` alone.
static func sync_user_copy(path: String, shipped: String, legacy: PackedStringArray = LEGACY_SHIPPED_HASHES) -> String:
	if shipped.is_empty():
		return "none"
	var shipped_hash := content_hash(shipped)
	if not FileAccess.file_exists(path):
		DirAccess.make_dir_recursive_absolute(path.get_base_dir())
		if not _atomic_write(path, shipped):
			return "none"
		_atomic_write(sidecar_path(path), shipped_hash + "\n")
		logger.info("Copied default system prompt to %s" % path)
		return "created"
	var copy_hash := content_hash(FileAccess.get_file_as_string(path))
	var recorded := read_recorded_hash(path)
	if copy_hash == shipped_hash:
		if recorded != shipped_hash:
			_atomic_write(sidecar_path(path), shipped_hash + "\n")
		return "current"
	if copy_hash == recorded or legacy.has(copy_hash):
		if not _atomic_write(path, shipped):
			return "edited"
		_atomic_write(sidecar_path(path), shipped_hash + "\n")
		logger.info("Updated the system prompt at %s to the new default (it was an unedited earlier default)" % path)
		return "replaced"
	if recorded != shipped_hash:
		notices_logged += 1
		logger.info(("The default system prompt has changed since your edited copy at %s was made. "
				+ "Your copy is kept as it is: merge the changes from the new default by hand, "
				+ "or delete the file to get the new default.") % path)
	return "edited"


## The sidecar that records which shipped version the copy at `path` came from.
static func sidecar_path(path: String) -> String:
	return path + SIDECAR_SUFFIX


## The shipped hash recorded beside `path`, or "" when the sidecar is missing or not a hash.
static func read_recorded_hash(path: String) -> String:
	var sidecar := sidecar_path(path)
	if not FileAccess.file_exists(sidecar):
		return ""
	var value := FileAccess.get_file_as_string(sidecar).strip_edges().to_lower()
	if value.length() != 64 or not value.is_valid_hex_number(false):
		return ""
	return value


## Write `text` to `path` through a temporary file and a rename, so a crash never leaves a
## half-written file. Returns false when the file could not be written.
static func _atomic_write(path: String, text: String) -> bool:
	var tmp := path + ".tmp"
	var file := FileAccess.open(tmp, FileAccess.WRITE)
	if file == null:
		push_warning("[PromptTemplate] Could not write %s" % tmp)
		return false
	file.store_string(text)
	file.close()
	if DirAccess.rename_absolute(tmp, path) != OK:
		DirAccess.remove_absolute(tmp)
		push_warning("[PromptTemplate] Could not write %s" % path)
		return false
	return true


## The shipped template's text, or "" when the file is missing.
static func _shipped_file_text() -> String:
	if FileAccess.file_exists(SHIPPED_PATH):
		return FileAccess.get_file_as_string(SHIPPED_PATH)
	return ""


## The shipped default template, or a one-line fallback if it is missing.
static func _shipped_text() -> String:
	if FileAccess.file_exists(SHIPPED_PATH):
		return FileAccess.get_file_as_string(SHIPPED_PATH)
	return "You are Sonara’s in-project assistant."


## Expand `{name}` from `values`. Unknown tokens stay as-is. `{{` / `}}` → `{` / `}`.
static func expand(template: String, values: Dictionary) -> String:
	var out := ""
	var i := 0
	var n := template.length()
	while i < n:
		var ch := template.unicode_at(i)
		if ch == 123: # {
			if i + 1 < n and template.unicode_at(i + 1) == 123:
				out += "{"
				i += 2
				continue
			var close := template.find("}", i + 1)
			if close < 0:
				out += template.substr(i)
				break
			var inner := template.substr(i + 1, close - i - 1)
			if inner.find("{") >= 0 or inner.find("\n") >= 0 or inner.is_empty():
				out += template.substr(i, close - i + 1)
				i = close + 1
				continue
			if values.has(inner):
				out += str(values[inner])
			else:
				out += "{" + inner + "}"
			i = close + 1
		elif ch == 125: # }
			if i + 1 < n and template.unicode_at(i + 1) == 125:
				out += "}"
				i += 2
			else:
				out += "}"
				i += 1
		else:
			out += char(ch)
			i += 1
	return out


## Names referenced as `{name}` in the template (not escaped braces).
static func referenced_names(template: String) -> PackedStringArray:
	var names: PackedStringArray = []
	var i := 0
	var n := template.length()
	while i < n:
		if template.unicode_at(i) == 123:
			if i + 1 < n and template.unicode_at(i + 1) == 123:
				i += 2
				continue
			var close := template.find("}", i + 1)
			if close < 0:
				break
			var inner := template.substr(i + 1, close - i - 1)
			if not inner.is_empty() and inner.find("{") < 0 and inner.find("\n") < 0:
				if not names.has(inner):
					names.append(inner)
			i = close + 1
		else:
			i += 1
	return names


## Split a template at its first `# Project` heading line (outside code fences):
## `{guide, project}`, where `guide + project` is the template. Without that heading the whole
## template is the guide and the project part comes from the shipped template.
static func split(template: String) -> Dictionary:
	var at := _project_heading_at(template)
	if at >= 0:
		return {"guide": template.substr(0, at), "project": template.substr(at)}
	var shipped := _shipped_text()
	var shipped_at := _project_heading_at(shipped)
	return {"guide": template, "project": shipped.substr(shipped_at) if shipped_at >= 0 else ""}


## Character offset of the first `# Project` heading line outside a ``` fence, or -1.
static func _project_heading_at(text: String) -> int:
	var offset := 0
	var in_fence := false
	for line in text.split("\n"):
		var trimmed := line.strip_edges()
		if trimmed.begins_with("```"):
			in_fence = not in_fence
		elif not in_fence and trimmed == PROJECT_HEADING:
			return offset
		offset += line.length() + 1
	return -1


## Render the user (or shipped) system prompt with the given context.
static func render(context: PromptContext) -> String:
	var template := load_text()
	var values := {}
	for name in referenced_names(template):
		if context.has_variable(name):
			values[name] = context.get_value(name)
	return expand(template, values)
