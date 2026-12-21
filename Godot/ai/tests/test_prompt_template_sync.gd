# test_prompt_template_sync.gd
# Headless tests for keeping the user's copy of the system prompt in step with the shipped
# default (_pt.sync_user_copy / load_text_at): unedited copies follow new defaults,
# edited copies are never touched, a deleted copy comes back.
# Run: godot --headless --path Godot -s ai/tests/test_prompt_template_sync.gd -- --test
#
# Everything runs in a temp dir under the user cache dir; the real ~/.config prompt is never read.
# PromptTemplate reaches the Sonara autoload through PromptContext, so — like test_mcp_guide.gd —
# it is loaded with load() inside run_tests() instead of named by class.
extends TestBase

const SHIPPED_PATH := "res://ai/prompt/system_prompt.md"
## content_hash() of ef17027's shipped prompt: a real user copy of it (plus a trailing blank line)
## must count as unedited.
const EF17027_HASH := "870668c59f3daf9a4072f6c38396058c927e25ab1e05772d15c693e4d006e2c7"
## The first shipped prompt (39c24c3, Godot/ai/system_prompt.md), byte for byte.
const FIRST_SHIPPED := "You are Sonara’s in-project assistant for a Linux DAW.\n\nConventions:\n- Middle C = C3 = MIDI 60\n- Timing is 960 PPQ\n- Channel id 1 is Master (not deletable). Routing to 0 is no output. Hardware outs are 1000+.\n\nPrefer tools over guessing IDs. Call `list_project` when unsure what exists.\nMutating tools are undoable — say what you changed.\nDo not dump raw MIDI bytes. Do not invent file paths.\n\nCurrent project:\n- Name: {project_name}\n- Tempo: {tempo} BPM, {time_signature}, PPQ {ppq}\n- Playhead: {playhead}\n- Date: {date}\n\nTracks:\n{tracks}\n\nMixer:\n{mixer}\n\nSelection:\n{selection}\n\nDevices on focused channel:\n{devices}\n"
const FIRST_SHIPPED_HASH := "dd0b56e66f0bb4bade28901ceaedc5f156a3d16cffd9deb198a5f1a0b0fdde96"

var _pt: GDScript
var _dir: String
var _shipped: String
var _case := 0


func suite_name() -> String:
	return "Prompt template sync tests"


func run_tests() -> void:
	_pt = load("res://ai/prompt/PromptTemplate.gd")
	_dir = OS.get_cache_dir().path_join("sonara_test_prompt_sync_%d" % Time.get_ticks_usec())
	DirAccess.make_dir_recursive_absolute(_dir)
	_shipped = FileAccess.get_file_as_string(SHIPPED_PATH)
	_test_hashes()
	_test_missing_created()
	_test_current_untouched()
	_test_current_without_sidecar()
	_test_legacy_replaced()
	_test_legacy_trailing_blank_line()
	_test_sidecar_version_replaced()
	_test_edited_untouched()
	_test_edited_current_base_no_notice()
	_test_deleted_while_running()
	_test_line_endings()
	_test_bad_sidecar()
	_test_load_text_test_mode()
	_remove_dir(_dir)


## A fresh prompt path in its own subfolder (the folder is created by the code under test).
func _new_path() -> String:
	_case += 1
	return _dir.path_join("case_%d" % _case).path_join("aichat/system_prompt.md")


func _write(path: String, text: String) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(text)
	file.close()


func _read(path: String) -> String:
	return FileAccess.get_file_as_string(path)


func _sidecar(path: String) -> String:
	return _pt.sidecar_path(path)


func _test_hashes() -> void:
	_assert(_pt.content_hash(FIRST_SHIPPED) == FIRST_SHIPPED_HASH, "GDScript hash matches the generator for the first shipped prompt")
	_assert(_pt.LEGACY_SHIPPED_HASHES.has(FIRST_SHIPPED_HASH), "first shipped prompt is a legacy version")
	_assert(_pt.LEGACY_SHIPPED_HASHES.has(EF17027_HASH), "ef17027's prompt is a legacy version")
	_assert(_pt.LEGACY_SHIPPED_HASHES.size() == 15, "15 legacy versions")
	_assert(not _pt.LEGACY_SHIPPED_HASHES.has(_pt.content_hash(_shipped)), "the current shipped prompt is not a legacy version")
	_assert(_pt.content_hash("a\nb") != _pt.content_hash("a\n\nb"), "whitespace inside the text counts")
	_assert(_pt.content_hash("a\nb") != _pt.content_hash(" a\nb"), "leading whitespace counts")


func _test_missing_created() -> void:
	var path := _new_path()
	_assert(_pt.sync_user_copy(path, _shipped) == "created", "missing copy is created")
	_assert(_read(path) == _shipped, "created copy holds the shipped text")
	_assert(_pt.read_recorded_hash(path) == _pt.content_hash(_shipped), "sidecar records the shipped hash")
	_assert(not FileAccess.file_exists(path + ".tmp"), "no temp file left behind")


func _test_current_untouched() -> void:
	var path := _new_path()
	_pt.sync_user_copy(path, _shipped)
	var before := FileAccess.get_modified_time(path)
	_assert(_pt.sync_user_copy(path, _shipped) == "current", "current copy is reported current")
	_assert(_read(path) == _shipped and FileAccess.get_modified_time(path) == before, "current copy is untouched")


func _test_current_without_sidecar() -> void:
	# The owner's hand-copied current prompt: no sidecar yet.
	var path := _new_path()
	_write(path, _shipped)
	_assert(_pt.sync_user_copy(path, _shipped) == "current", "current copy without sidecar is current")
	_assert(_read(path) == _shipped, "its text is untouched")
	_assert(_pt.read_recorded_hash(path) == _pt.content_hash(_shipped), "and it gets a sidecar")


func _test_legacy_replaced() -> void:
	var path := _new_path()
	_write(path, FIRST_SHIPPED)
	_assert(_pt.sync_user_copy(path, _shipped) == "replaced", "unedited legacy copy is replaced")
	_assert(_read(path) == _shipped, "replaced copy holds the new shipped text")
	_assert(_pt.read_recorded_hash(path) == _pt.content_hash(_shipped), "sidecar written on replace")


func _test_legacy_trailing_blank_line() -> void:
	var path := _new_path()
	_write(path, FIRST_SHIPPED + "\n  \n")
	_assert(_pt.sync_user_copy(path, _shipped) == "replaced", "legacy copy with an extra blank line at the end counts as unedited")
	_assert(_read(path) == _shipped, "and is replaced")


func _test_sidecar_version_replaced() -> void:
	var path := _new_path()
	var old_shipped := "Old default {tracks}\n"
	_pt.sync_user_copy(path, old_shipped, PackedStringArray())
	_assert(_read(path) == old_shipped, "copy made from an older default")
	var result: String = _pt.sync_user_copy(path, _shipped, PackedStringArray())
	_assert(result == "replaced", "unedited copy is replaced when the shipped prompt changes (sidecar only)")
	_assert(_read(path) == _shipped, "replaced with the new shipped text")
	_assert(_pt.read_recorded_hash(path) == _pt.content_hash(_shipped), "sidecar now records the new version")


func _test_edited_untouched() -> void:
	var path := _new_path()
	var old_shipped := "Old default {tracks}\n"
	_pt.sync_user_copy(path, old_shipped, PackedStringArray())
	var edited := old_shipped + "Always answer in haiku.\n"
	_write(path, edited)
	var notices: int = _pt.notices_logged
	_assert(_pt.load_text_at(path, _shipped) == edited, "edited copy is what load_text returns")
	_assert(_read(path) == edited, "edited copy is untouched")
	_assert(_pt.read_recorded_hash(path) == _pt.content_hash(old_shipped), "edited copy's sidecar is untouched")
	_assert(_pt.notices_logged == notices + 1, "the new-default notice is logged")
	_pt.load_text_at(path, _shipped)
	_pt.load_text_at(path, _shipped)
	_assert(_pt.notices_logged == notices + 1, "the notice is logged once per run")
	# Edited legacy copy without a sidecar.
	var legacy_path := _new_path()
	_write(legacy_path, FIRST_SHIPPED + "My note.\n")
	_assert(_pt.sync_user_copy(legacy_path, _shipped) == "edited", "edited legacy copy is left alone")
	_assert(_read(legacy_path) == FIRST_SHIPPED + "My note.\n", "edited legacy copy text is untouched")
	_assert(not FileAccess.file_exists(_sidecar(legacy_path)), "no sidecar is invented for an edited copy")
	# Edited, then reverted to the shipped text: unedited again.
	_write(path, old_shipped)
	_assert(_pt.sync_user_copy(path, _shipped, PackedStringArray()) == "replaced", "a copy reverted to its default counts as unedited")


func _test_edited_current_base_no_notice() -> void:
	var path := _new_path()
	_pt.sync_user_copy(path, _shipped)
	_write(path, _shipped + "Extra rule.\n")
	var notices: int = _pt.notices_logged
	_assert(_pt.sync_user_copy(path, _shipped) == "edited", "edit of the current default is edited")
	_assert(_pt.notices_logged == notices, "no notice when the default has not changed since the copy")


func _test_deleted_while_running() -> void:
	var path := _new_path()
	_assert(_pt.load_text_at(path, _shipped) == _shipped, "first load creates the copy")
	_write(path, "My own prompt {tracks}\n")
	_assert(_pt.load_text_at(path, _shipped) == "My own prompt {tracks}\n", "an edit made while running is read on the next load")
	DirAccess.remove_absolute(path)
	DirAccess.remove_absolute(_sidecar(path))
	_assert(_pt.load_text_at(path, _shipped) == _shipped, "deleted copy: load returns the shipped text")
	_assert(FileAccess.file_exists(path) and _read(path) == _shipped, "deleted copy is re-created")
	_assert(_pt.read_recorded_hash(path) == _pt.content_hash(_shipped), "re-created copy gets a sidecar")


func _test_line_endings() -> void:
	# Line endings are normalised: a CRLF copy of a default is unedited.
	var path := _new_path()
	_write(path, FIRST_SHIPPED.replace("\n", "\r\n"))
	_assert(_pt.sync_user_copy(path, _shipped) == "replaced", "CRLF copy of a legacy default is unedited and replaced")
	var current := _new_path()
	_write(current, _shipped.replace("\n", "\r\n"))
	_assert(_pt.sync_user_copy(current, _shipped) == "current", "CRLF copy of the current default is current")
	_assert(_read(current) == _shipped.replace("\n", "\r\n"), "and is left as it is")


func _test_bad_sidecar() -> void:
	# A corrupt sidecar falls back to the legacy list.
	var path := _new_path()
	_write(path, FIRST_SHIPPED)
	_write(_sidecar(path), "not a hash\n")
	_assert(_pt.read_recorded_hash(path) == "", "corrupt sidecar reads as no record")
	_assert(_pt.sync_user_copy(path, _shipped) == "replaced", "legacy copy with corrupt sidecar is replaced")
	_assert(_pt.read_recorded_hash(path) == _pt.content_hash(_shipped), "corrupt sidecar is rewritten")
	# Without a sidecar or a legacy match the copy is edited.
	var unknown := _new_path()
	_write(unknown, "Old default {tracks}\n")
	_write(_sidecar(unknown), "")
	_assert(_pt.sync_user_copy(unknown, _shipped) == "edited", "unknown copy with empty sidecar is treated as edited")
	_assert(_read(unknown) == "Old default {tracks}\n", "and left alone")


func _test_load_text_test_mode() -> void:
	_assert(_pt.load_text() == _shipped, "in test mode load_text returns the shipped text")


func _remove_dir(path: String) -> void:
	if not DirAccess.dir_exists_absolute(path):
		return
	for name in DirAccess.get_files_at(path):
		DirAccess.remove_absolute(path.path_join(name))
	for name in DirAccess.get_directories_at(path):
		_remove_dir(path.path_join(name))
	DirAccess.remove_absolute(path)
