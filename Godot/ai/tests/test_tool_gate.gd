# test_tool_gate.gd
# Headless tests for ToolGate (spec 063, REQ-010): holders run one after the other, in the
# order they asked for the gate.
# Run: godot --headless --path Godot -s ai/tests/test_tool_gate.gd -- --test
#
# ToolGate uses Log, which loads with the autoloads; like test_tool_results.gd the script is
# loaded with load() after TestBase's first-frame wait instead of named by class.
extends TestBase

var _gate_script: GDScript
var _order: Array = []


func suite_name() -> String:
	return "Tool gate tests"


func run_tests() -> void:
	_gate_script = load("res://ai/tools/ToolGate.gd")
	await _test_free_gate_is_immediate()
	await _test_overlapping_holders_in_arrival_order()


func _test_free_gate_is_immediate() -> void:
	var gate: Object = _gate_script.new()
	_assert(not gate.is_held(), "a new gate is free")
	await gate.acquire()
	_assert(gate.is_held(), "acquire on a free gate holds it at once")
	gate.release()
	_assert(not gate.is_held(), "release with no waiter frees the gate")


func _test_overlapping_holders_in_arrival_order() -> void:
	var gate: Object = _gate_script.new()
	_order.clear()
	# A holds for 5 frames; B (2 frames) and C (0 frames) arrive while A holds. Shorter
	# holds must not overtake.
	_holder(gate, "A", 5)
	_holder(gate, "B", 2)
	_holder(gate, "C", 0)
	_assert(gate.waiting_count() == 2, "B and C wait while A holds")
	var frames := 0
	while _order.size() < 6 and frames < 120:
		await process_frame
		frames += 1
	var expected := ["A+", "A-", "B+", "B-", "C+", "C-"]
	_assert(_order == expected, "holders run one after the other in arrival order: %s" % [_order])
	_assert(not gate.is_held(), "gate is free after the last holder")
	_assert(gate.waiting_count() == 0, "no one is left waiting")


## Hold the gate for `frames` frames, recording start (`+`) and end (`-`).
func _holder(gate: Object, holder_name: String, frames: int) -> void:
	await gate.acquire()
	_order.append(holder_name + "+")
	for i in range(frames):
		await process_frame
	_order.append(holder_name + "-")
	gate.release()
