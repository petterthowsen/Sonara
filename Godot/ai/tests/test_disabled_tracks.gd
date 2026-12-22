# Disabled and hidden tracks in the assistant tools: named instead of listed in the overview, flagged
# in list rows, warned about on writes, and turned on with set_mixer.
# Run: godot --headless --path Godot -s ai/tests/test_disabled_tracks.gd -- --test
extends TestBase

var _sonara: Node
var _editor: Object
var _project: Object
var _util: GDScript


func suite_name() -> String:
	return "AI disabled track tests"


func run_tests() -> void:
	_sonara = root.get_node("Sonara")
	_util = load("res://ai/tools/DisabledToolUtil.gd")
	_test_causes()
	_test_list_rows()
	_test_overview()
	_test_read_section()
	_test_write_warnings()
	_test_enable()
	_test_enable_inside_disabled_folder()
	_test_analyze()
	_test_devices()


## Lead and Spare at the top, Harm inside the channel-less folder Strings.
func _setup() -> void:
	_project = load("res://data/Project.gd").new()
	_editor = load("res://editor/Editor.gd").new()
	_editor.project = _project
	_sonara.editor = _editor
	_project.create_instrument_track("Lead")
	_project.create_instrument_track("Spare")
	var folder: Object = _project.create_folder_track("Strings").track
	var harm: Object = _project.create_instrument_track("Harm").track
	_project.place_track(harm, folder.id, null)


func _run(tool: String, args: Dictionary = {}) -> Dictionary:
	return load("res://ai/tools/%s.gd" % tool).new().execute(args)


func _track(name: String) -> Object:
	return _project.find_by_name(name).track


func _row(rows: Array, name: String) -> Dictionary:
	for r in rows:
		if r.name == name:
			return r
	return {}


func _cause_names(name: String) -> Array:
	return _util.causes(_project, _track(name)).map(func(c): return c.name)


func _test_causes() -> void:
	_setup()
	_assert(_cause_names("Harm") == [], "nothing disabled")
	_track("Strings").set_enabled(false)
	_assert(_util.is_disabled(_project, _track("Harm")) and _cause_names("Harm") == ["Strings"], "the folder is the cause: %s" % [_cause_names("Harm")])
	_track("Harm").set_enabled(false)
	_assert(_cause_names("Harm") == ["Harm", "Strings"], "both have to be enabled: %s" % [_cause_names("Harm")])
	_assert(not _util.is_disabled(_project, _track("Lead")), "others are unaffected")


func _test_list_rows() -> void:
	_setup()
	_track("Spare").set_enabled(false)
	_track("Strings").set_enabled(false)
	_track("Lead").set_hidden(true)
	var data: Dictionary = _run("ListTracksTool").data
	_assert(data.tracks.map(func(r): return r.name) == ["Lead"], "disabled tracks have no rows by default")
	_assert(Array(data.disabled_tracks) == ["Spare", "Strings", "Harm"], "but are named: %s" % [data.disabled_tracks])
	data = _run("ListChannelsTool").data
	_assert(_row(data.channels, "Spare").is_empty() and Array(data.disabled_channels) == ["Spare", "Harm"], "list_channels too")
	data = _run("ListProjectTool").data
	_assert(data.tracks.size() == 1 and data.disabled_tracks.size() == 3 and not data.has("disabled_channels"), "list_project names each once")
	data = _run("ListDevicesTool").data
	_assert(Array(data.disabled_channels) == ["Spare", "Harm"], "list_devices over all channels")
	data = _run("ListTracksTool", {"include_disabled": true}).data
	var tracks: Array = data.tracks
	_assert(tracks.size() == 4 and not data.has("disabled_tracks"), "include_disabled lists every track")
	_assert(_row(tracks, "Spare").get("disabled") == true and not _row(tracks, "Spare").has("disabled_by"), "own switch: %s" % _row(tracks, "Spare"))
	_assert(_row(tracks, "Harm").get("disabled") == true and Array(_row(tracks, "Harm").get("disabled_by", [])) == ["Strings"], "through the folder: %s" % _row(tracks, "Harm"))
	_assert(_row(tracks, "Lead").get("hidden") == true and not _row(tracks, "Lead").has("disabled"), "hidden is not disabled")
	var channels: Array = _run("ListChannelsTool", {"include_disabled": true}).data.channels
	_assert(_row(channels, "Harm").get("disabled") == true and _row(channels, "Lead").get("hidden") == true, "channel rows too")
	_assert(not _row(channels, "Lead").has("disabled"), "no flag when enabled")


func _test_overview() -> void:
	_setup()
	var context: Object = load("res://ai/prompt/PromptContext.gd").new()
	_assert(not context.get_value("tracks").contains("Disabled"), "no line without disabled tracks")
	_track("Spare").set_enabled(false)
	_track("Strings").set_enabled(false)
	var text: String = context.get_value("tracks")
	_assert(text.contains("Disabled (silent): Spare, Strings, Harm (3)"), "tracks named: %s" % text)
	_assert(text.contains("| Lead |") and not text.contains("| Spare |") and not text.contains("| Harm |"), "no rows for them")
	text = context.get_value("channels")
	_assert(text.contains("Disabled (silent): Spare, Harm (2)") and not text.contains("| Spare |"), "channels named: %s" % text)


func _test_read_section() -> void:
	_setup()
	_run("WriteSectionTool", {"bars": "1", "text": "Lead: C3/1 |\nSpare: E3/1 |"})
	_track("Spare").set_enabled(false)
	var text: String = _run("ReadSectionTool", {"bars": "1"}).text
	_assert(text.contains("Lead:") and not text.contains("Spare:") and text.contains("# Disabled (silent): Spare (1)"), "named, not shown: %s" % text)
	text = _run("ReadSectionTool", {"bars": "1", "tracks": ["Spare"]}).text
	_assert(text.contains("Spare:") and text.contains("E3") and text.contains("# Disabled (silent): Spare (1)"), "shown when asked for: %s" % text)
	var back := _run("WriteSectionTool", {"text": text})
	_assert(back.get("ok", false), "the text writes back: %s" % back.get("error", ""))


func _test_write_warnings() -> void:
	_setup()
	_track("Strings").set_enabled(false)
	var out := _run("WriteSectionTool", {"bars": "1", "text": "Lead: C3/1 |\nHarm: E3/1 |"})
	_assert(out.ok and out.data.added == 2, "notes are written anyway")
	_assert(out.text.contains("silent: Harm.") and out.text.contains("enabled: true on Strings"), "write_section: %s" % out.text)
	out = _run("CreateClipTool", {"name": "Line", "track": "Harm", "start": "5"})
	_assert(out.ok and out.text.contains("silent: Harm."), "create_clip: %s" % out.get("text", out))
	out = _run("PlaceClipTool", {"clip": "Line", "track": "Harm", "start": "7"})
	_assert(out.ok and out.text.contains("silent: Harm."), "place_clip: %s" % out.get("text", out))
	out = _run("WriteClipTool", {"clip": "Line", "text": "add 1.1.000 C3 1/4 v80"})
	_assert(out.ok and str(out.data.get("warning", "")).contains("silent: Harm."), "write_clip: %s" % out)
	_track("Strings").set_enabled(true)
	out = _run("WriteClipTool", {"clip": "Line", "text": "add 1.2.000 C3 1/4 v80"})
	_assert(out.ok and not out.data.has("warning"), "no warning when enabled")


func _test_enable() -> void:
	_setup()
	var out := _run("SetMixerTool", {"channel": "Spare", "enabled": false})
	_assert(out.ok and out.text == "Spare: disabled" and not _track("Spare").enabled, "disabled: %s" % out)
	out = _run("SetMixerTool", {"changes": [{"channel": "Spare", "enabled": true, "volume_db": -9.0}, {"channel": "Lead", "enabled": true}]})
	_assert(out.ok and out.text == "Spare: volume -9.0 dB, enabled\nLead: no change", "batch: %s" % out)
	_assert(_track("Spare").enabled and _editor.history.undo_count() == 2, "one undo step for the batch")
	_editor.undo()
	_assert(not _track("Spare").enabled, "undo disables it again")
	out = _run("SetMixerTool", {"channel": "Master", "enabled": false})
	_assert(not out.ok, "Master is refused")


func _test_enable_inside_disabled_folder() -> void:
	_setup()
	_track("Strings").set_enabled(false)
	var out := _run("SetMixerTool", {"channel": "Harm", "enabled": true})
	_assert(out.ok and out.text == "Harm: no change (still silent: Strings is disabled)", "says why: %s" % out)
	out = _run("SetMixerTool", {"channel": "Strings", "enabled": true, "volume_db": -3.0})
	_assert(not out.ok and out.error.contains("volume_db") and not _track("Strings").enabled, "a folder has no volume: %s" % out)
	out = _run("SetMixerTool", {"channel": "Strings", "enabled": true})
	_assert(out.ok and out.text == "Strings: enabled", "a folder without a channel can be enabled: %s" % out)
	_assert(not _util.is_disabled(_project, _track("Harm")), "and its track plays")


func _test_analyze() -> void:
	_setup()
	_run("WriteSectionTool", {"bars": "1", "text": "Lead: G3/1 |\nSpare: C2/1 |"})
	_track("Spare").set_enabled(false)
	var roots: GDScript = load("res://ai/analysis/AnalysisRoots.gd")
	_assert(roots.compute(_project, [Vector2i(0, 3840)])[0] == "G", "disabled notes don't set the root")
	var silent := {"lufs": -120.0, "bands_db": [-120.0], "clipped": false}
	var loud := {"lufs": -12.0, "bands_db": [-12.0], "clipped": false}
	var lead: int = _track("Lead").get_linked_channel().id
	var spare: int = _track("Spare").get_linked_channel().id
	var harm: int = _track("Harm").get_linked_channel().id
	var result := {
		"header": {"taps": [1, lead, spare, harm], "band_names": ["sub"], "band_edges_hz": [[20, 60]]},
		"bars": [{"bar": 1, "beat": 1, "start_tick": 0, "end_tick": 3840, "taps": [loud, loud, silent, silent]}],
	}
	var text: String = load("res://ai/tools/AnalyzeTool.gd").render_text(_project, result, {1: "Master"})
	_assert(text.contains("Disabled (silent): Spare (1)") and text.contains("(1 silent channel omitted)"), "disabled named, others counted: %s" % text)


func _test_devices() -> void:
	_setup()
	_assert(not _run("ListDevicesTool", {"channel": "Spare"}).data.has("channel_disabled"), "no mark when enabled")
	_run("AddAutomationLaneTool", {"track": "Spare", "param": "Volume"})
	_assert(_run("ListAutomationTool").data.tracks.size() == 1, "its lane is listed")
	_track("Spare").set_enabled(false)
	var lanes: Dictionary = _run("ListAutomationTool").data
	_assert(lanes.tracks.is_empty() and Array(lanes.disabled_tracks) == ["Spare"], "list_automation only names it: %s" % lanes)
	_assert(_run("ListAutomationTool", {"track": "Spare"}).data.tracks.size() == 1, "asked for by name, it is listed")
	_assert(_run("ListDevicesTool", {"channel": "Spare"}).data.get("channel_disabled") == true, "list_devices marks the channel")
