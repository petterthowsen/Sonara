# AI tool write_automation, and its round trip with list_automation.
# Run: godot --headless --path Godot -s ai/tests/test_write_automation.gd -- --test
# Scripts are load()ed at runtime: they reference autoloads, which don't resolve at parse time.
extends TestBase

const BAR := 3840  # 4/4 at 960 PPQ
const STEP := AutomationPoint.CurveType.STEP
const LINEAR := AutomationPoint.CurveType.LINEAR

var _sonara: Node
var _write: GDScript
var _list: GDScript
var _set_params: GDScript
var _util: GDScript


func suite_name() -> String:
	return "write_automation tool tests"


func run_tests() -> void:
	_sonara = root.get_node("Sonara")
	_write = load("res://ai/tools/WriteAutomationTool.gd")
	_list = load("res://ai/tools/ListAutomationTool.gd")
	_set_params = load("res://ai/tools/SetDeviceParamsTool.gd")
	_util = load("res://ai/tools/AutomationToolUtil.gd")
	_test_registered()
	_test_fade_on_new_lane()
	_test_replace_range()
	_test_step_and_positions()
	_test_units()
	_test_device_param()
	_test_errors_change_nothing()
	_test_clear()
	_test_time_signature_change()
	_test_round_trip()


func _setup() -> Dictionary:
	var project: Object = load("res://data/Project.gd").new()
	var editor: Object = load("res://editor/Editor.gd").new()
	editor.project = project
	_sonara.editor = editor
	var lead = project.create_instrument_track("Lead").track
	return {"project": project, "lead": lead, "channel": lead.get_linked_channel(), "editor": editor}


## Cutoff (log Hz), Mode (enum), Time (skewed ms) and Freq (0..1 shown through a display curve).
func _add_filter(channel: Object) -> Object:
	var registry: Object = load("res://data/DeviceRegistry.gd").new()
	registry._on_builtin_info_received([
		"test.filter", "Test Filter", "effect", "", 0, 2, 2, 0, "", 0,
		1,
		0, "Cutoff", "Hz", "float", 1, 20.0, 20000.0, 1000.0, 1, 1.0, 0, "", 1, 1,
		0,
		0,
		0,
	])
	var device: Object = registry.get_device("test.filter")
	var mode := DeviceParameter.new(1, "Mode")
	mode.param_type = "enum"
	mode.enum_values.assign(["Low Pass", "Band Pass", "High Pass"])
	var time := DeviceParameter.new(2, "Time", "ms")
	time.max_value = 5000.0
	time.skew = 3.0
	var freq := DeviceParameter.new(3, "Freq", "Hz")
	freq.display_curve = PackedFloat32Array([20.0, 632.0, 20000.0])
	device.parameters.append_array([mode, time, freq])
	var inst: Object = load("res://data/DeviceInstance.gd").new(device, channel.id, 0)
	channel.add_device(inst)
	return inst


func _run(args: Dictionary) -> Dictionary:
	return _write.new().execute(args)


func _ticks(lane: Object) -> Array:
	return lane.points.map(func(p): return p.tick)


func _state(lane: Object) -> Array:
	return lane.points.map(func(p): return [p.tick, snappedf(p.value, 0.0001), p.curve])


func _test_registered() -> void:
	var reg: Object = load("res://ai/tools/ToolRegistry.gd").create_default()
	_assert(reg.get_tools().any(func(t): return t.get_name() == "write_automation"), "registered")


func _test_fade_on_new_lane() -> void:
	var s := _setup()
	var out := _run({"track": "Lead", "param": "Volume", "points": [[1, -60], [5, 0]]})
	_assert(out.ok, "fade written: %s" % out)
	var lane: Object = s.lead.automation_lanes[0]
	var fade := [[0, 0.0, LINEAR], [4 * BAR, snappedf(60.0 / 72.0, 0.0001), LINEAR]]
	_assert(s.lead.automation_lanes.size() == 1 and _state(lane) == fade, "two points at bars 1 and 5: %s" % [_state(lane)])
	_assert(out.text.contains("wrote 2 points 1.1.000 → 5.1.000 (-60.0 dB → 0.0 dB)"), "text: %s" % out.text)
	_assert(s.lead.automation_expanded, "lanes shown")
	s.editor.undo()
	_assert(s.lead.automation_lanes.is_empty(), "one undo removes the lane")
	s.editor.redo()
	_assert(s.lead.automation_lanes.size() == 1 and _state(s.lead.automation_lanes[0]) == fade, "redo restores lane and points")


func _test_replace_range() -> void:
	var s := _setup()
	_run({"track": "Lead", "param": "Volume", "points": [[1, -20], [2, -10], [3, -5], [4, 0], [5, 3]]})
	var lane: Object = s.lead.automation_lanes[0]
	var before := _state(lane)
	var ids: Array = lane.points.map(func(p): return p.id)
	var out := _run({"track": "Lead", "param": "volume", "points": [[2, -30], [4, -40]]})
	_assert(out.ok and out.text.contains("replaced 3"), "replaced three: %s" % out)
	_assert(s.lead.automation_lanes.size() == 1 and _ticks(lane) == [0, BAR, 3 * BAR, 4 * BAR], "points outside kept: %s" % [_ticks(lane)])
	s.editor.undo()
	_assert(_state(lane) == before and lane.points.map(func(p): return p.id) == ids, "undo restores points and ids")


func _test_step_and_positions() -> void:
	var s := _setup()
	var out := _run({"track": "Lead", "param": "Volume", "points": [["2.1.000", 0], [1, 0, "step"], ["1.3", -60, "step"], ["1.3", -50, "step"]]})
	_assert(out.ok, "gate written: %s" % out)
	var lane: Object = s.lead.automation_lanes[0]
	_assert(_ticks(lane) == [0, 1920, BAR], "\"1.3\" is beat 3, a repeated position is kept once: %s" % [_ticks(lane)])
	_assert(lane.points[0].curve == STEP and lane.points[1].curve == STEP and lane.points[2].curve == LINEAR, "step curves")
	_assert(is_equal_approx(lane.points[1].value, AutomationTarget.db_to_normalized(-50)), "the last of a repeated position wins")


func _test_units() -> void:
	var s := _setup()
	var bus = s.project.create_bus_channel("Verb")
	s.channel.add_send(bus.id, -9.0)
	var cases := [
		["Volume", -90, 0.0], ["Volume", 40, 1.0], ["Volume", "-24 dB", 0.5], ["Volume", "-24", 0.5],
		["Send Verb", -24, 0.5],
		["Pan", -1, 0.0], ["Pan", 0.5, 0.75], ["Pan", "0.5", 0.75], ["Pan", "L50", 0.25], ["Pan", "R100", 1.0], ["Pan", "C", 0.5],
		["CC 1", 127, 1.0], ["CC 1", "0", 0.0],
	]
	for c in cases:
		var out := _run({"track": "Lead", "param": c[0], "points": [[1, c[1]]]})
		_assert(out.ok, "%s %s: %s" % [c[0], c[1], out])
		var lane: Object = s.lead.get_automation_lane_for(_util.resolve_target(s.project, s.lead, {"param": c[0]}))
		_assert(is_equal_approx(lane.points[0].value, c[2]), "%s %s is %s, got %s" % [c[0], c[1], c[2], lane.points[0].value])
	for bad in [["Volume", "loud"], ["Volume", true], ["Volume", null], ["Pan", 1.5], ["Pan", -20], ["Pan", "L120"], ["Pan", "left"], ["CC 1", 128], ["CC 1", -1], ["CC 1", "x"]]:
		var out := _run({"track": "Lead", "param": bad[0], "points": [[1, bad[1]]]})
		_assert(not out.ok and out.error.contains("point 1"), "%s %s refused: %s" % [bad[0], bad[1], out])


func _test_device_param() -> void:
	var s := _setup()
	var inst := _add_filter(s.channel)
	for c in [["Cutoff", 432.1], ["Mode", "High Pass"], ["Time", 250]]:
		var set_out: Dictionary = _set_params.new().execute({"path": "Lead/Test Filter", "params": {c[0]: c[1]}})
		_assert(set_out.ok, "set_device_params %s: %s" % [c[0], set_out])
		var out := _run({"track": "Lead", "path": "Lead/Test Filter", "param": c[0], "points": [[1, c[1]]]})
		_assert(out.ok, "%s written: %s" % [c[0], out])
		var lane: Object = s.lead.automation_lanes[-1]
		var want: float = inst.get_parameter_normalized(lane.target.param_id)
		_assert(is_equal_approx(lane.points[0].value, want), "%s matches set_device_params: %s, got %s" % [c[0], want, lane.points[0].value])
	var bad := _run({"track": "Lead", "path": "Lead/Test Filter", "param": "Freq", "points": [[1, "440 Hz"]]})
	_assert(not bad.ok, "display text of a curved parameter refused, not misread: %s" % bad)


func _test_errors_change_nothing() -> void:
	var s := _setup()
	_add_filter(s.channel)
	var out := _run({"track": "Lead", "path": "Lead/Test Filter", "param": "Mode",
		"points": [["1.9", "Low Pass"], [2, "Notch"], [3, "Low Pass"], [1.5, "Low Pass", "ease"], [4]], "clear": {"start": 1}})
	_assert(not out.ok, "invalid points refused")
	for part in ["point 1: beat 9", "point 2: ", "expected one of", "point 4: 1.5 is not a whole bar", "'ease'", "point 5: must be", "clear.end", "Nothing was changed"]:
		_assert(out.error.contains(part), "error names '%s': %s" % [part, out.error])
	_assert(not out.error.contains("point 3"), "valid point not reported")
	_assert(s.lead.automation_lanes.is_empty() and not s.editor.history.can_undo(), "no lane, no history")
	_run({"track": "Lead", "param": "Pan", "points": [[1, 0], [2, 1]]})
	var before := _state(s.lead.automation_lanes[0])
	out = _run({"track": "Lead", "param": "Pan", "points": [[1, 0.5], [2, 3]]})
	_assert(not out.ok and _state(s.lead.automation_lanes[0]) == before, "existing lane untouched")


func _test_clear() -> void:
	var s := _setup()
	var no_lane := _run({"track": "Lead", "param": "Volume", "points": [], "clear": {"start": 1, "end": 2}})
	_assert(not no_lane.ok and s.lead.automation_lanes.is_empty(), "clearing a missing lane refused")
	_run({"track": "Lead", "param": "Volume", "points": [[1, 0], [2, 1], [3, 2], [4, 3]]})
	var lane: Object = s.lead.automation_lanes[0]
	_assert(not _run({"track": "Lead", "param": "Volume", "points": []}).ok, "empty points without clear refused")
	_assert(not _run({"track": "Lead", "param": "Volume", "points": [], "clear": {"start": 3, "end": 3}}).ok, "empty clear range refused")
	var out := _run({"track": "Lead", "param": "Volume", "points": [], "clear": {"start": 2, "end": 4}})
	_assert(out.ok and _ticks(lane) == [0, 3 * BAR], "end is exclusive: %s %s" % [out, _ticks(lane)])
	s.editor.undo()
	_assert(lane.points.size() == 4, "clear undone")
	# A point on the exclusive end still replaces the one there.
	out = _run({"track": "Lead", "param": "Volume", "points": [["2.3", 0], [4, -6]], "clear": {"start": 1, "end": 4}})
	_assert(out.ok and _ticks(lane) == [BAR + 1920, 3 * BAR], "clear wider than the points: %s" % [_ticks(lane)])


func _test_time_signature_change() -> void:
	var s := _setup()
	s.project.time_signature_map.add_change(3, 3, 4)  # bars 3+ are 3/4 (2880 ticks)
	var out := _run({"track": "Lead", "param": "Volume", "points": [[3, -12], ["5.2.100", 0]]})
	_assert(out.ok, "written: %s" % out)
	var lane: Object = s.lead.automation_lanes[0]
	_assert(_ticks(lane) == [2 * BAR, 2 * BAR + 2 * 2880 + 960 + 100], "bars follow the map: %s" % [_ticks(lane)])
	var values: Array = _list.new().execute({}).data.tracks[0].lanes[0].values
	_assert(values == [["3.1.000", "-12.0 dB"], ["5.2.100", "0.0 dB"]], "listed on the same bars: %s" % [values])
	_assert(not _run({"track": "Lead", "param": "Volume", "points": [["3.4", 0]]}).ok, "beat 4 of a 3/4 bar refused")


## Whatever a lane holds, writing back what list_automation shows gives the same points.
func _test_round_trip() -> void:
	var s := _setup()
	s.project.time_signature_map.add_change(2, 7, 8)
	_add_filter(s.channel)
	var bus = s.project.create_bus_channel("Verb")
	s.channel.add_send(bus.id, 0.0)
	for t in [
		{"param": "Volume"}, {"param": "Send Verb"}, {"param": "Pan"}, {"param": "CC 74"},
		{"param": "Cutoff", "path": "Lead/Test Filter"}, {"param": "Time", "path": "Lead/Test Filter"},
		{"param": "Freq", "path": "Lead/Test Filter"},
	]:
		var args: Dictionary = t.duplicate()
		args["track"] = "Lead"
		var lane: Object = _util.new_lane(s.lead, _util.resolve_target(s.project, s.lead, args))
		s.lead.add_automation_lane(lane)
		var values := [0.0, 0.00321, 0.25, 0.5, 0.61803, 0.75, 0.99, 1.0]
		for i in values.size():
			lane.add_point(i * 1717, values[i], STEP if i % 3 == 1 else LINEAR)
		var before: Array = lane.points.duplicate()
		var listed: Array = _util.describe_lane(s.lead, lane).values
		args["points"] = listed
		var out := _run(args)
		_assert(out.ok and lane.points.size() == before.size(), "%s written back: %s" % [t.param, out])
		for i in mini(before.size(), lane.points.size()):
			var a: Object = before[i]
			var b: Object = lane.points[i]
			_assert(a.tick == b.tick and a.curve == b.curve and absf(a.value - b.value) < 0.0001,
				"%s %s: %s became %s" % [t.param, listed[i], [a.tick, a.value, a.curve], [b.tick, b.value, b.curve]])
	var volume: Array = _util.describe_lane(s.lead, s.lead.automation_lanes[0]).values
	_assert(volume[0][1] == "-60.0 dB", "volume floor: %s" % [volume[0]])
