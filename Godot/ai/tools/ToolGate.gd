# ToolGate.gd
# First-come-first-served async lock around tool execution (spec 063, REQ-010). The built-in
# assistant holds it for each tool batch and the MCP server for each call, so two callers never
# run tools at the same time or share an undo macro. Main thread only.
class_name ToolGate extends RefCounted

static var logger := Log.make("ToolGate")

## A holder still holding after this many seconds gets a warning in the log.
const WARN_AFTER_SEC := 120.0

## Hands the gate to the waiter whose ticket is passed.
signal _handed_off(ticket: int)

var _held: bool = false
var _waiting: Array[int] = []
var _next_ticket: int = 0
## Bumped on each hand-over so a stale watchdog timer stays quiet.
var _generation: int = 0


## Wait until the gate is free, then hold it. Waiters get it in arrival order. Always `await`
## this, and call `release()` exactly once afterwards.
func acquire() -> void:
	if not _held and _waiting.is_empty():
		_take()
		return
	var ticket := _next_ticket
	_next_ticket += 1
	_waiting.append(ticket)
	while true:
		var handed: int = await _handed_off
		if handed == ticket:
			return


## Give the gate to the next waiter, or free it. The next holder resumes on the next idle
## step, after the releasing function has carried on.
func release() -> void:
	if not _held:
		push_warning("[ToolGate] release() without a holder")
		return
	if _waiting.is_empty():
		_held = false
		_generation += 1
		return
	var ticket: int = _waiting.pop_front()
	_take()
	call_deferred("_hand_off", ticket)


## True while someone holds the gate.
func is_held() -> bool:
	return _held


## Number of callers waiting for the gate.
func waiting_count() -> int:
	return _waiting.size()


## Wake the waiter holding `ticket` (deferred from `release()`).
func _hand_off(ticket: int) -> void:
	_handed_off.emit(ticket)


## Mark the gate held by a new holder and arm the long-hold warning.
func _take() -> void:
	_held = true
	_generation += 1
	var generation := _generation
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return
	tree.create_timer(WARN_AFTER_SEC).timeout.connect(func() -> void:
		if _held and _generation == generation:
			logger.warn("Tool gate held for over %d s; a tool may never have returned" % int(WARN_AFTER_SEC))
	)
