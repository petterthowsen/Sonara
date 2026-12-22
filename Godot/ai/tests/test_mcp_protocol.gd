# test_mcp_protocol.gd
# Headless tests for McpProtocol (spec 063): the tool list matches the built-in assistant's
# (REQ-004), read-only marks (REQ-006), call results equal the built-in path's text (REQ-005),
# no project (REQ-013), bad requests change nothing (REQ-014), one undo step per call
# (REQ-009), calls wait for the gate (REQ-010), no API key needed (REQ-012), and both protocol
# eras: legacy initialize and 2026-07-28 (server/discover, header checks, resultType).
# No socket is opened; handle() is called directly.
# Run: godot --headless --path Godot -s ai/tests/test_mcp_protocol.gd -- --test
#
# The scripts reach the Sonara autoload, so — like test_mcp_guide.gd — they are loaded with
# load() inside run_tests() instead of named by class.
extends TestBase

const SHIPPED_PATH := "res://ai/prompt/system_prompt.md"
const USER_TEXT := "Always answer like a pirate."
const MODERN := "2026-07-28"
const CLIENT := "TestClient"
const READ_ONLY := [
	"list_project", "list_markers", "list_tracks", "list_channels", "list_devices", "search_assets",
	"list_assets", "list_automation", "get_device", "list_clips", "read_clip", "read_section",
	"list_tempo_changes", "list_key_changes", "get_project_context",
]

var _sonara: Node
var _protocol_script: GDScript
var _registry_script: GDScript
var _gate_script: GDScript
var _tool_script: GDScript
var _history_util: GDScript
var _context_script: GDScript
var _guide_script: GDScript
var _project_script: GDScript
var _editor_script: GDScript
var _build_info: GDScript

var _registry: Object
var _gate: Object
var _protocol: Object
var _recorded: Array = []
var _handled: Array = []


func suite_name() -> String:
	return "MCP protocol tests"


func run_tests() -> void:
	_sonara = root.get_node("Sonara")
	_protocol_script = load("res://ai/mcp/McpProtocol.gd")
	_registry_script = load("res://ai/tools/ToolRegistry.gd")
	_gate_script = load("res://ai/tools/ToolGate.gd")
	_tool_script = load("res://ai/tools/AiTool.gd")
	_history_util = load("res://history/HistoryUtil.gd")
	_context_script = load("res://ai/prompt/PromptContext.gd")
	_guide_script = load("res://ai/mcp/McpGuide.gd")
	_project_script = load("res://data/Project.gd")
	_editor_script = load("res://editor/Editor.gd")
	_build_info = load("res://core/BuildInfo.gd")
	# REQ-012: nothing below may need an OpenRouter key.
	OS.unset_environment("OPENROUTER_API_KEY")

	var shipped := FileAccess.get_file_as_string(SHIPPED_PATH)
	var ctx: Object = _context_script.new()
	ctx.register("user_instructions", func() -> String: return USER_TEXT)
	_registry = _registry_script.create_default()
	_gate = _gate_script.new()
	_protocol = _protocol_script.new(_registry, _gate, ctx, func() -> String: return _guide_script.instructions(ctx, shipped))
	_protocol.request_handled.connect(func(method, tool_name, ok, msec, client_name) -> void:
		_handled.append({"method": method, "tool": tool_name, "ok": ok, "msec": msec, "client": client_name}))

	await _test_tool_list()
	await _test_read_only_set()
	await _test_call_matches_builtin()
	await _test_no_project()
	await _test_bad_requests()
	await _test_one_undo_step_per_call()
	await _test_waits_for_gate()
	await _test_cancelled_while_waiting()
	await _test_cancel_notification()
	await _test_started_edit_finishes()
	await _test_progress()
	await _test_legacy_handshake()
	await _test_modern_discover()
	await _test_modern_validation()
	await _test_modern_results()
	await _test_header_value_decoding()


# --- helpers ---------------------------------------------------------------

func _legacy(method: String, params: Dictionary = {}, id: Variant = 1) -> Dictionary:
	var msg := {"jsonrpc": "2.0", "method": method, "params": params}
	if id != null:
		msg["id"] = id
	return await _send({}, JSON.stringify(msg))


func _modern_headers(method: String, name: String = "") -> Dictionary:
	var h := {"MCP-Protocol-Version": MODERN, "Mcp-Method": method}
	if not name.is_empty():
		h["Mcp-Name"] = name
	return h


func _modern_body(method: String, params: Dictionary = {}, id: Variant = 7, version: String = MODERN) -> String:
	var p := params.duplicate(true)
	p["_meta"] = {
		"io.modelcontextprotocol/protocolVersion": version,
		"io.modelcontextprotocol/clientInfo": {"name": CLIENT, "version": "1.0.0"},
		"io.modelcontextprotocol/clientCapabilities": {},
	}
	var msg := {"jsonrpc": "2.0", "method": method, "params": p}
	if id != null:
		msg["id"] = id
	return JSON.stringify(msg)


func _modern(method: String, params: Dictionary = {}, id: Variant = 7) -> Dictionary:
	return await _send(_modern_headers(method, str(params.get("name", "")) if method == "tools/call" else ""), _modern_body(method, params, id))


## handle() plus the parsed body under `json` (empty when there is none).
func _send(headers: Dictionary, body: String) -> Dictionary:
	var reply: Dictionary = await _protocol.handle(headers, body)
	var parsed = JSON.parse_string(reply.body) if not str(reply.body).is_empty() else {}
	reply["json"] = parsed if parsed is Dictionary else {}
	return reply


func _call_text(reply: Dictionary) -> String:
	var content: Array = reply.json.get("result", {}).get("content", [])
	return str(content[0].get("text", "")) if content.size() == 1 and content[0].get("type") == "text" else "<bad content>"


## Normalise through JSON so ints and floats compare the way they arrive on the wire.
func _wire(value: Variant) -> Variant:
	return JSON.parse_string(JSON.stringify(value))


func _setup_project() -> Dictionary:
	var project: Object = _project_script.new()
	var editor: Object = _editor_script.new()
	editor.project = project
	_sonara.editor = editor
	project.create_instrument_track("Zebra Pad")
	project.create_instrument_track("Lead")
	return {"project": project, "editor": editor}


func _record_start() -> void:
	_recorded.clear()
	_history_util.set("test_recorder", func(cmd) -> void: _recorded.append(cmd))


func _record_stop() -> void:
	_history_util.set("test_recorder", Callable())


# --- legacy era and shared behaviour ---------------------------------------

func _test_tool_list() -> void:
	var reply := await _legacy("tools/list")
	_assert(reply.status == 200, "tools/list answers 200")
	var tools: Array = reply.json.get("result", {}).get("tools", [])
	var builtin: Array = _registry.get_openrouter_tools()
	_assert(tools.size() == builtin.size() + 1, "tool list is the built-in list plus one (%d vs %d)" % [tools.size(), builtin.size()])
	var same := true
	for i in builtin.size():
		var fn: Dictionary = builtin[i].function
		if i >= tools.size() or tools[i].name != fn.name or tools[i].description != fn.description or tools[i].inputSchema != _wire(fn.parameters):
			same = false
			_assert(false, "tool %d matches the built-in tool %s" % [i, fn.name])
			break
	_assert(same, "every built-in tool is listed with the same name, description and schema, in order")
	_assert(tools.size() > 0 and tools[-1].name == "get_project_context", "get_project_context is listed last")
	var write_section: Array = tools.filter(func(t) -> bool: return t.name == "write_section")
	_assert(write_section.size() == 1 and write_section[0].inputSchema.get("properties", {}).has("shared_clips"), "write_section's schema has shared_clips")
	_assert(not reply.json.result.has("resultType") and not reply.json.result.has("ttlMs"), "legacy tools/list carries no modern fields")
	_assert(not reply.json.result.has("nextCursor"), "no pagination")


func _test_read_only_set() -> void:
	var reply := await _legacy("tools/list")
	var read_only: Array = []
	var annotated := true
	for t in reply.json.result.tools:
		var ann: Dictionary = t.get("annotations", {})
		if not ann.get("readOnlyHint") is bool or ann.get("openWorldHint") != false:
			annotated = false
		if ann.get("readOnlyHint") == true:
			read_only.append(t.name)
	_assert(annotated, "every tool has readOnlyHint and openWorldHint: false")
	read_only.sort()
	var expected := READ_ONLY.duplicate()
	expected.sort()
	_assert(read_only == expected, "the read-only set is exactly the 15 names: %s" % [read_only])
	for name in ["write_section", "delete", "set_mixer", "analyze"]:
		_assert(name not in read_only, "%s is not read-only" % name)


func _test_call_matches_builtin() -> void:
	_setup_project()
	var ok_reply := await _legacy("tools/call", {"name": "list_tracks", "arguments": {}})
	var ok_expected: String = _tool_script.to_model_content(await _registry.execute("list_tracks", {}))
	_assert(ok_reply.status == 200 and _call_text(ok_reply) == ok_expected, "list_tracks text equals the built-in path's")
	_assert(ok_reply.json.result.isError == false, "a success has isError false")
	_assert(_call_text(ok_reply).contains("Zebra Pad"), "the result lists the project's tracks")
	var args := {"track": "Zeb", "new_name": "Zebra"}
	var fail_reply := await _legacy("tools/call", {"name": "rename_track", "arguments": args})
	var fail_expected: String = _tool_script.to_model_content(await _registry.execute("rename_track", args))
	_assert(_call_text(fail_reply) == fail_expected, "a failed call's text equals the built-in path's: %s" % _call_text(fail_reply))
	_assert(fail_expected.begins_with("Error: No track named 'Zeb'") and fail_expected.contains("Zebra Pad"), "the failure says which track is meant")
	_assert(fail_reply.status == 200 and fail_reply.json.result.isError == true and not fail_reply.json.has("error"), "a tool failure is a tool error, not a protocol error")
	var no_args := await _legacy("tools/call", {"name": "list_tracks"})
	_assert(_call_text(no_args) == ok_expected, "missing arguments count as {}")
	var overview := await _legacy("tools/call", {"name": "get_project_context", "arguments": {}})
	_assert(overview.json.result.isError == false and _call_text(overview).contains("## Selection:"), "get_project_context runs through the protocol")
	_assert(ok_reply.body.contains("\"id\":1,") or ok_reply.body.contains("\"id\":1}"), "an integer id is echoed as an integer")
	var string_id := await _legacy("ping", {}, "abc")
	_assert(string_id.json.get("id") == "abc", "a string id is echoed")


func _test_no_project() -> void:
	_sonara.editor = _editor_script.new() # an editor with no project open
	var reply := await _legacy("tools/call", {"name": "list_tracks", "arguments": {}})
	_assert(reply.status == 200 and reply.json.result.isError == true, "no project gives a tool error")
	_assert(_call_text(reply) == "Error: No project open", "the text is Error: No project open")
	_setup_project()
	var again := await _legacy("tools/call", {"name": "list_tracks", "arguments": {}})
	_assert(again.json.result.isError == false, "the same protocol object works once a project is open")


func _test_bad_requests() -> void:
	var s := _setup_project()
	var undo_before: int = s.editor.history.undo_count()
	var tracks_before: int = s.project.tracks.size()
	_record_start()
	var garbage := await _send({}, "{\"jsonrpc\": \"2.0\", \"id\": 1, \"method\": ")
	_assert(garbage.status == 400 and garbage.json.get("error", {}).get("code") == -32700, "unparseable JSON gives 400 and -32700")
	_assert(not garbage.json.has("id"), "the parse error has no id")
	var batch := await _send({}, "[{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}]")
	_assert(batch.status == 400 and batch.json.get("error", {}).get("code") == -32600 and not batch.json.has("id"), "a batch gives 400 and -32600 without id")
	var not_rpc := await _send({}, "{\"id\":1,\"method\":\"ping\"}")
	_assert(not_rpc.status == 400 and not_rpc.json.get("error", {}).get("code") == -32600, "a message without jsonrpc 2.0 gives -32600")
	var unknown_method := await _legacy("tools/destroy")
	_assert(unknown_method.status == 200 and unknown_method.json.get("error", {}).get("code") == -32601 and unknown_method.json.get("id") == 1, "legacy unknown method gives 200 and -32601")
	var unknown_tool := await _legacy("tools/call", {"name": "format_disk", "arguments": {}})
	_assert(unknown_tool.json.get("error", {}).get("code") == -32602 and str(unknown_tool.json.error.message).contains("format_disk"), "unknown tool gives -32602")
	var bad_args := await _legacy("tools/call", {"name": "create_track", "arguments": "name=Evil"})
	_assert(bad_args.json.get("error", {}).get("code") == -32602, "non-object arguments give -32602")
	var array_args := await _legacy("tools/call", {"name": "create_track", "arguments": [1, 2]})
	_assert(array_args.json.get("error", {}).get("code") == -32602, "array arguments give -32602")
	_record_stop()
	_assert(_recorded.is_empty(), "test_recorder saw no command")
	_assert(s.editor.history.undo_count() == undo_before, "the undo history is unchanged")
	_assert(s.project.tracks.size() == tracks_before, "the project is unchanged")
	_assert(not _gate.is_held(), "the gate is free after the bad requests")


func _test_one_undo_step_per_call() -> void:
	var s := _setup_project()
	var before: int = s.editor.history.undo_count()
	var reply := await _legacy("tools/call", {"name": "rename_track", "arguments": {"track": "Lead", "new_name": "Lead Two"}})
	_assert(reply.json.result.isError == false, "rename_track succeeds: %s" % _call_text(reply))
	_assert(s.editor.history.undo_count() == before + 1, "a mutating call adds one undo step")
	_assert(s.editor.history.undo_name() == "Assistant", "the step is labelled Assistant: %s" % s.editor.history.undo_name())
	var read := await _legacy("tools/call", {"name": "list_tracks", "arguments": {}})
	_assert(read.json.result.isError == false and s.editor.history.undo_count() == before + 1, "a read-only call adds no undo step")
	var last: Dictionary = _handled[-1]
	_assert(last.method == "tools/call" and last.tool == "list_tracks" and last.ok == true and last.msec >= 0, "request_handled names the tool and its outcome")


func _test_waits_for_gate() -> void:
	_setup_project()
	await _gate.acquire()
	var state := {"done": false}
	var call := func() -> void:
		await _legacy("tools/call", {"name": "list_tracks", "arguments": {}})
		state.done = true
	call.call()
	for i in 3:
		await process_frame
	_assert(not state.done, "a call waits while someone else holds the gate")
	_gate.release()
	var frames := 0
	while not state.done and frames < 60:
		await process_frame
		frames += 1
	_assert(state.done, "the call runs once the gate is released")
	_assert(not _gate.is_held(), "the call releases the gate")


## Start a legacy tools/call without waiting. Returns `{call, reply, sent}`, filled as it goes.
func _start_call(tool_name: String, args: Dictionary, id: Variant, headers: Dictionary = {}, token: Variant = null, with_send: bool = true) -> Dictionary:
	var s := {"call": load("res://ai/tools/ToolCall.gd").new(), "reply": {}, "sent": []}
	var params := {"name": tool_name, "arguments": args}
	if token != null:
		params["_meta"] = {"progressToken": token}
	var body := JSON.stringify({"jsonrpc": "2.0", "id": id, "method": "tools/call", "params": params})
	var send := func(json: String) -> void: s.sent.append(json)
	var run := func() -> void:
		s.reply = await _protocol.handle(headers, body, s.call, send if with_send else Callable())
	run.call()
	return s


func _finish_calls(calls: Array) -> void:
	for i in 60:
		if calls.all(func(c): return not c.reply.is_empty()):
			return
		await process_frame
	_assert(false, "every call is answered")


func _has_track(project: Object, track_name: String) -> bool:
	return project.tracks.any(func(t) -> bool: return t.name == track_name)


func _test_cancelled_while_waiting() -> void:
	var s := _setup_project()
	var undo_before: int = s.editor.history.undo_count()
	await _gate.acquire()
	var given_up := _start_call("create_track", {"name": "Ghost", "type": "instrument"}, 1)
	var kept := _start_call("rename_track", {"track": "Lead", "new_name": "Kept"}, 2)
	given_up.call.cancel()
	_gate.release()
	await _finish_calls([given_up, kept])
	_assert(not _has_track(s.project, "Ghost") and str(given_up.reply.body).contains("\"isError\":true"), "a call cancelled in the queue does not run")
	_assert(_has_track(s.project, "Kept"), "the call behind it runs")
	_assert(s.editor.history.undo_count() == undo_before + 1 and s.editor.history._macro_depth == 0, "only the call that ran adds an undo step")
	_assert(not _gate.is_held() and _gate.waiting_count() == 0 and _protocol._in_flight.is_empty(), "the gate is free and nothing is in flight")


func _test_cancel_notification() -> void:
	_setup_project()
	await _gate.acquire()
	var a := _start_call("list_tracks", {}, 1)
	var b := _start_call("list_tracks", {}, "1")
	var c := _start_call("list_tracks", {}, 5)
	var d := _start_call("list_tracks", {}, 5)
	for id in [99, 5, null, {}]:
		var ignored := await _legacy("notifications/cancelled", {"requestId": id}, null)
		_assert(ignored.status == 202 and ignored.body == "", "requestId %s is answered with 202" % str(id))
	await _legacy("notifications/cancelled", {}, null)
	_assert(not [a, b, c, d].any(func(s): return s.call.is_cancelled()), "unknown, ambiguous and missing ids cancel nothing")
	await _legacy("notifications/cancelled", {"requestId": 1, "reason": "timeout"}, null)
	_assert(a.call.is_cancelled() and not b.call.is_cancelled(), "the number 1 is not the string \"1\"")
	await _legacy("notifications/cancelled", {"requestId": "1"}, null)
	_assert(b.call.is_cancelled(), "a string id cancels its call")
	_gate.release()
	await _finish_calls([a, b, c, d])
	_assert(str(c.reply.body).contains("\"isError\":false") and not _gate.is_held(), "the others are answered and the gate is free")
	await _legacy("notifications/cancelled", {"requestId": 1}, null)
	_assert(_protocol._in_flight.is_empty(), "a late cancel is ignored")


## A tool under test control: reports what it is told to and returns on `finish`.
func _probe_tool() -> Object:
	var script := GDScript.new()
	script.source_code = """extends "res://ai/tools/AiTool.gd"
signal finish
var runs := 0
func get_name() -> String: return "probe"
func execute(_args: Dictionary) -> Dictionary:
	runs += 1
	await finish
	return ok_text("done")
"""
	_assert(script.reload() == OK, "the probe tool compiles")
	return script.new()


func _test_started_edit_finishes() -> void:
	_setup_project()
	var probe := _probe_tool()
	_registry.register(probe)
	var s := _start_call("probe", {}, 1)
	s.call.cancel()
	_assert(probe.runs == 1 and s.reply.is_empty() and _gate.is_held(), "a tool that has started is not interrupted")
	probe.finish.emit()
	await _finish_calls([s])
	_assert(str(s.reply.body).contains("done") and not _gate.is_held() and probe.tool_call == null, "it finishes and frees the gate")
	_registry._tools.erase("probe")


## Real time; a SceneTree timer runs ahead of it when headless frames are slow.
func _wait_msec(msec: int) -> void:
	var until := Time.get_ticks_msec() + msec
	while Time.get_ticks_msec() < until:
		await process_frame


func _test_progress() -> void:
	_setup_project()
	var probe := _probe_tool()
	_registry.register(probe)
	var accept := {"Accept": "application/json, Text/Event-Stream;q=0.9"}
	var s := _start_call("probe", {}, 1, accept, 5)
	s.call.report_progress(0.0, "Rendering, 0%")
	s.call.report_progress(0.2, "too soon")
	_assert(s.sent.size() == 1, "progress is limited to about two a second")
	await _wait_msec(520)
	s.call.report_progress(0.0, "no progress")
	s.call.report_progress(0.4, "Rendering, 40%")
	await _wait_msec(520)
	s.call.report_progress(0.4, "no progress")
	s.call.report_progress(0.3, "backwards")
	_assert(s.sent.size() == 2, "progress only goes up")
	var last = JSON.parse_string(s.sent[-1])
	_assert(last == {"jsonrpc": "2.0", "method": "notifications/progress", "params": {
		"progressToken": 5.0, "progress": 0.4, "total": 1.0, "message": "Rendering, 40%"}}, "the notification: %s" % s.sent[-1])
	_assert(s.sent[-1].contains("\"progressToken\":5,"), "an integer token stays an integer")
	s.call.cancel()
	s.call.report_progress(0.9, "after cancel")
	_assert(s.sent.size() == 2, "nothing is sent after a cancel")
	probe.finish.emit()
	await _finish_calls([s])
	_assert(s.call.progressed.get_connections().is_empty(), "nothing stays connected to the call")

	var text := _start_call("probe", {}, 1, accept, "tok")
	text.call.report_progress(0.0, "x")
	probe.finish.emit()
	await _finish_calls([text])
	_assert(text.sent.size() == 1 and text.sent[0].contains("\"progressToken\":\"tok\""), "a string token is echoed")

	var quiet := {
		"no token": [accept, null, true],
		"a token that is not a string or number": [accept, true, true],
		"no text/event-stream in Accept": [{"Accept": "application/json"}, 5, true],
		"no Accept": [{}, 5, true],
		"no way to send": [accept, 5, false],
	}
	for what in quiet:
		var q: Dictionary = _start_call("probe", {}, 1, quiet[what][0], quiet[what][1], quiet[what][2])
		q.call.report_progress(0.5, "x")
		probe.finish.emit()
		await _finish_calls([q])
		_assert(q.sent.is_empty() and q.reply.status == 200, "%s: no progress" % what)
	_registry._tools.erase("probe")


func _test_legacy_handshake() -> void:
	_handled.clear()
	var init := await _legacy("initialize", {
		"protocolVersion": "2025-06-18",
		"capabilities": {},
		"clientInfo": {"name": "OldClient", "version": "0.1"},
	})
	var result: Dictionary = init.json.get("result", {})
	_assert(init.status == 200 and result.get("protocolVersion") == "2025-06-18", "initialize echoes a supported version")
	_assert(result.get("capabilities", {}).get("tools") is Dictionary, "initialize declares tools")
	_assert(result.get("serverInfo", {}).get("name") == "sonara" and result.serverInfo.get("version") == _build_info.version(), "serverInfo is sonara and the build version")
	_assert(str(result.get("instructions", "")).begins_with(_guide_script.PREFACE) and str(result.instructions).contains(USER_TEXT), "initialize carries the instructions")
	_assert(not result.has("resultType"), "legacy initialize carries no resultType")
	_assert(_handled[-1].client == "OldClient", "the client name comes from initialize's clientInfo")
	var old := await _legacy("initialize", {"protocolVersion": "2024-11-05", "capabilities": {}, "clientInfo": {"name": "Older"}})
	_assert(old.json.result.protocolVersion == "2025-11-25", "an unsupported version falls back to 2025-11-25")
	var future := await _legacy("initialize", {"protocolVersion": MODERN, "capabilities": {}, "clientInfo": {"name": "X"}})
	_assert(future.json.result.protocolVersion == "2025-11-25", "initialize never answers with the stateless revision")
	var note := await _legacy("notifications/initialized", {}, null)
	_assert(note.status == 202 and note.body == "", "a notification gets 202 and no body")
	var ping := await _legacy("ping")
	_assert(ping.status == 200 and ping.json.get("result") == {}, "legacy ping answers {}")
	var with_header := await _send({"MCP-Protocol-Version": "2025-06-18"}, JSON.stringify({"jsonrpc": "2.0", "id": 2, "method": "tools/list"}))
	_assert(with_header.status == 200 and with_header.json.result.has("tools"), "a legacy version header is accepted")
	var no_header := await _send({}, JSON.stringify({"jsonrpc": "2.0", "id": 2, "method": "tools/list"}))
	_assert(no_header.status == 200, "a legacy request without the version header is accepted")
	var bad_header := await _send({"MCP-Protocol-Version": "1999-01-01"}, JSON.stringify({"jsonrpc": "2.0", "id": 2, "method": "tools/list"}))
	_assert(bad_header.status == 400 and bad_header.json.get("error", {}).get("code") == -32022, "an unknown legacy version header gives 400 and -32022")
	var modern_header := await _send({"MCP-Protocol-Version": MODERN}, JSON.stringify({"jsonrpc": "2.0", "id": 2, "method": "tools/list"}))
	_assert(modern_header.status == 400 and modern_header.json.get("error", {}).get("code") == -32020, "a 2026-07-28 header without _meta in the body gives -32020")
	var legacy_discover := await _legacy("server/discover")
	_assert(legacy_discover.json.get("error", {}).get("code") == -32601, "server/discover without _meta is not a legacy method")


# --- 2026-07-28 era ---------------------------------------------------------

func _test_modern_discover() -> void:
	_handled.clear()
	var reply := await _modern("server/discover")
	var result: Dictionary = reply.json.get("result", {})
	_assert(reply.status == 200 and reply.json.get("id") == 7, "server/discover answers 200 with the id")
	_assert(result.get("resultType") == "complete", "discover has resultType complete")
	_assert(result.get("supportedVersions") is Array and MODERN in result.supportedVersions, "supportedVersions lists 2026-07-28")
	_assert(result.get("capabilities", {}).get("tools") is Dictionary, "capabilities declares tools")
	_assert(str(result.get("instructions", "")).begins_with(_guide_script.PREFACE), "discover carries the instructions")
	_assert(str(result.instructions).contains("Score text has one line per track") and str(result.instructions).contains(USER_TEXT), "instructions hold the score-text section and the user instructions")
	_assert(not str(result.instructions).contains("Zebra Pad"), "instructions hold no project state")
	_assert(result.get("ttlMs") == 60000 and result.get("cacheScope") == "private", "discover is cacheable: ttlMs 60000, cacheScope private")
	var info: Dictionary = result.get("_meta", {}).get("io.modelcontextprotocol/serverInfo", {})
	_assert(info.get("name") == "sonara" and info.get("version") == _build_info.version(), "_meta carries serverInfo")
	_assert(not result.has("protocolVersion") and not result.has("serverInfo"), "discover has none of initialize's fields")
	_assert(_handled[-1].client == CLIENT and _handled[-1].method == "server/discover", "the client name comes from _meta clientInfo")


func _test_modern_validation() -> void:
	var s := _setup_project()
	var undo_before: int = s.editor.history.undo_count()
	_record_start()
	var call_params := {"name": "rename_track", "arguments": {"track": "Lead", "new_name": "Hacked"}}
	var body := _modern_body("tools/call", call_params)

	var no_version := _modern_headers("tools/call", "rename_track")
	no_version.erase("MCP-Protocol-Version")
	_expect_error(await _send(no_version, body), 400, -32020, "missing MCP-Protocol-Version")
	var other_version := _modern_headers("tools/call", "rename_track")
	other_version["MCP-Protocol-Version"] = "2025-11-25"
	_expect_error(await _send(other_version, body), 400, -32020, "MCP-Protocol-Version different from _meta")
	var no_method := _modern_headers("tools/call", "rename_track")
	no_method.erase("Mcp-Method")
	_expect_error(await _send(no_method, body), 400, -32020, "missing Mcp-Method")
	_expect_error(await _send(_modern_headers("tools/list", "rename_track"), body), 400, -32020, "Mcp-Method different from the body")
	_expect_error(await _send(_modern_headers("tools/call"), body), 400, -32020, "missing Mcp-Name on tools/call")
	_expect_error(await _send(_modern_headers("tools/call", "list_tracks"), body), 400, -32020, "Mcp-Name different from params.name")
	_expect_error(await _send(_modern_headers("tools/call", "rename_track\u0001"), body), 400, -32020, "Mcp-Name with a control character")

	var old_headers := _modern_headers("tools/list")
	old_headers["MCP-Protocol-Version"] = "1900-01-01"
	var unsupported := await _send(old_headers, _modern_body("tools/list", {}, 7, "1900-01-01"))
	_expect_error(unsupported, 400, -32022, "unknown version")
	var data: Dictionary = unsupported.json.get("error", {}).get("data", {})
	_assert(data.get("requested") == "1900-01-01" and data.get("supported") is Array and MODERN in data.supported, "-32022 data has supported and requested: %s" % [data])
	_assert(unsupported.json.get("id") == 7, "the -32022 error carries the request id")

	var unknown := await _modern("tools/destroy")
	_expect_error(unknown, 404, -32601, "modern unknown method")
	_record_stop()
	_assert(_recorded.is_empty() and s.editor.history.undo_count() == undo_before, "rejected modern requests change nothing")
	var lead_kept := false
	for t in s.project.tracks:
		if t.name == "Lead":
			lead_kept = true
	_assert(lead_kept, "the rejected tools/call did not run")

	var lowercase := {"mcp-protocol-version": MODERN, "mcp-method": "tools/call", "mcp-name": "list_tracks"}
	var ok := await _send(lowercase, _modern_body("tools/call", {"name": "list_tracks", "arguments": {}}))
	_assert(ok.status == 200 and ok.json.result.isError == false, "lower-case header names validate too")


func _expect_error(reply: Dictionary, status: int, code: int, what: String) -> void:
	var got_code = reply.json.get("error", {}).get("code")
	_assert(reply.status == status and got_code == code, "%s gives %d and %d (got %d, %s)" % [what, status, code, reply.status, str(got_code)])


func _test_modern_results() -> void:
	_setup_project()
	var list := await _modern("tools/list")
	var result: Dictionary = list.json.get("result", {})
	_assert(list.status == 200 and result.get("resultType") == "complete", "modern tools/list has resultType complete")
	_assert(result.get("ttlMs") == 60000 and result.get("cacheScope") == "private", "modern tools/list has ttlMs and cacheScope")
	_assert(result.get("tools", []).size() == _registry.get_tools().size() + 1, "modern tools/list has the same tools")
	var call := await _modern("tools/call", {"name": "list_tracks", "arguments": {}})
	var call_result: Dictionary = call.json.get("result", {})
	_assert(call.status == 200 and call_result.get("resultType") == "complete", "a modern tools/call carries resultType complete")
	_assert(call_result.get("isError") == false and _call_text(call).contains("Zebra Pad"), "a modern tools/call returns the tool text")
	_assert(not call_result.has("ttlMs"), "tools/call is not cacheable")
	var ping := await _modern("ping")
	_assert(ping.status == 200 and ping.json.get("result") == {"resultType": "complete"}, "modern ping answers resultType complete")
	var note := await _send(_modern_headers("notifications/cancelled"), _modern_body("notifications/cancelled", {"requestId": 3}, null))
	_assert(note.status == 202 and note.body == "", "a modern notification gets 202")
	var initialize := await _modern("initialize", {"protocolVersion": MODERN, "capabilities": {}, "clientInfo": {"name": "X"}})
	_expect_error(initialize, 404, -32601, "initialize under 2026-07-28")


func _test_header_value_decoding() -> void:
	var p: GDScript = _protocol_script
	_assert(p.decode_header_value("list_tracks") == "list_tracks", "a plain name decodes to itself")
	_assert(p.decode_header_value("=?base64?SGVsbG8sIOS4lueVjA==?=") == "Hello, 世界", "the Base64 sentinel decodes as UTF-8")
	_assert(p.decode_header_value("=?base64?PT9iYXNlNjQ/bGl0ZXJhbD89?=") == "=?base64?literal?=", "an encoded sentinel-looking value decodes")
	_assert(p.decode_header_value("bad\nvalue") == null, "a control character is invalid")
	var encoded := "=?base64?%s?=" % Marshalls.utf8_to_base64("list_tracks")
	var reply := await _send(_modern_headers("tools/call", encoded), _modern_body("tools/call", {"name": "list_tracks", "arguments": {}}))
	_assert(reply.status == 200 and reply.json.get("result", {}).get("isError") == false, "a Base64-encoded Mcp-Name matching params.name is accepted")
