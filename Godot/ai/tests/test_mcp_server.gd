# test_mcp_server.gd
# Headless tests for McpServer (spec 063) without a socket: with `ai/mcp/enabled` forced on it
# still never listens in test mode (REQ-018); the head checks (REQ-003), the status line, URL
# and copied client configuration (REQ-016); a handled request names the active client.
# Run: godot --headless --path Godot -s ai/tests/test_mcp_server.gd -- --test
#
# The scripts reach autoloads, so they are loaded with load() inside run_tests().
extends TestBase

var _settings: Node
var _server_script: GDScript


func suite_name() -> String:
	return "MCP server tests"


func run_tests() -> void:
	_settings = root.get_node("Settings")
	_server_script = load("res://ai/mcp/McpServer.gd")
	await _test_inert_in_test_mode()
	_test_head_checks()
	_test_status_and_config()
	await _test_activity()
	_test_streaming()
	_test_hang_up_cancels()
	await _test_setting_control()
	await _test_panel_indicator()


func _test_inert_in_test_mode() -> void:
	var assistant: Node = root.get_node("Assistant")
	var mcp: Node = assistant.get("mcp")
	_assert(mcp != null and mcp.get_parent() == assistant, "Assistant creates the MCP server as its child")
	_assert(not mcp.is_running() and not mcp.is_processing(), "off by default: not running, not processing")
	var changes := [0]
	mcp.status_changed.connect(func() -> void: changes[0] += 1)
	_settings.set_value("ai/mcp/enabled", true)
	await process_frame
	_assert(_settings.get_value("ai/mcp/enabled") == true, "the setting is forced on")
	_assert(not mcp.is_running(), "REQ-018: enabled in test mode, the server still does not listen")
	_assert(not mcp.is_processing(), "no per-frame polling while not listening")
	_assert(mcp.start() == ERR_UNAVAILABLE, "start() refuses in test mode")
	_assert(not mcp.get_last_error().is_empty(), "the refusal is reported in get_last_error()")
	_assert(changes[0] > 0, "status_changed fires when the setting changes")
	_settings.set_value("ai/mcp/port", 7123)
	_assert(mcp.get_url() == "http://127.0.0.1:7123/mcp", "the URL follows the port setting (got %s)" % mcp.get_url())
	_assert(not mcp.is_running(), "a port change in test mode still does not listen")
	_settings.set_value("ai/mcp/enabled", false)
	_settings.set_value("ai/mcp/port", 7010)
	_assert(mcp.get_last_error().is_empty(), "disabling clears the reason")


func _test_head_checks() -> void:
	var local := {"host": "127.0.0.1:7010"}
	_assert(_server_script.check_head("POST", "/mcp", local).is_empty(), "POST /mcp with a local Host passes")
	_assert(_server_script.check_head("POST", "/mcp", {"host": "localhost:7010", "origin": "http://localhost:6274"}).is_empty(),
		"a local Origin passes")
	_assert(_server_script.check_head("POST", "/mcp", {"host": "127.0.0.1:7010", "origin": "https://evil.example"}).get("status") == 403,
		"a foreign Origin is 403")
	_assert(_server_script.check_head("POST", "/mcp", {"host": "127.0.0.1:7010", "origin": ""}).get("status") == 403,
		"an empty Origin header is 403")
	_assert(_server_script.check_head("POST", "/mcp", {}).get("status") == 403, "a missing Host is 403")
	_assert(_server_script.check_head("POST", "/mcp", {"host": "evil.example"}).get("status") == 403, "a foreign Host is 403")
	_assert(_server_script.check_head("POST", "/other", local).get("status") == 404, "another path is 404")
	_assert(_server_script.check_head("GET", "/other", {"host": "evil.example"}).get("status") == 403,
		"Host is checked before the path")
	var refused: Dictionary = _server_script.check_head("GET", "/mcp", local)
	_assert(refused.get("status") == 405 and refused.get("headers", {}).get("Allow") == "POST", "GET /mcp is 405 with Allow: POST")


func _test_status_and_config() -> void:
	_assert(_server_script.status_text(false, false, "") == "Off", "status: Off")
	_assert(_server_script.status_text(true, true, "") == "Running", "status: Running")
	_assert(_server_script.status_text(true, false, "Port 7010 is in use.") == "Port 7010 is in use.", "status: the failure reason")
	_assert(_server_script.url_for(7010) == "http://127.0.0.1:7010/mcp", "url_for")
	var config = JSON.parse_string(_server_script.client_config("http://127.0.0.1:7010/mcp"))
	_assert(config is Dictionary and config.get("mcpServers", {}).get("sonara", {}) == {"type": "http", "url": "http://127.0.0.1:7010/mcp"},
		"client config is one mcpServers HTTP entry named sonara (got %s)" % [config])


func _test_activity() -> void:
	var registry: Object = load("res://ai/tools/ToolRegistry.gd").create_default()
	var server: Node = _server_script.new(registry, load("res://ai/tools/ToolGate.gd").new())
	_assert(server.get_active_client() == "", "no active client before any request")
	var activity := [0]
	server.activity_changed.connect(func() -> void: activity[0] += 1)
	var body := JSON.stringify({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {
		"protocolVersion": "2025-11-25", "capabilities": {}, "clientInfo": {"name": "claude-code", "version": "1"}}})
	await server.protocol.handle({}, body)
	_assert(server.get_active_client() == "claude-code", "a request names the active client (got '%s')" % server.get_active_client())
	_assert(activity[0] > 0, "activity_changed fires on a request")
	await server.protocol.handle({}, JSON.stringify({"jsonrpc": "2.0", "id": 2, "method": "tools/call",
		"params": {"name": "list_tracks", "arguments": {}}}))
	_assert(server.get_last_tool() == "list_tracks", "the last tool is recorded")
	_assert(server.get_active_client() == "claude-code", "a request without clientInfo keeps the name")
	server.stop()
	_assert(server.get_active_client() == "", "stopping clears the activity")
	server.free()


## A connection in the middle of a tool call. Its peer is not connected, so nothing is sent and
## `out` keeps every byte.
func _handling_connection(server: Node) -> Object:
	var conn: Object = _server_script.Connection.new(StreamPeerTCP.new())
	conn.state = _server_script.ConnState.HANDLING
	conn.tool_call = load("res://ai/tools/ToolCall.gd").new()
	server._connections.append(conn)
	return conn


func _test_streaming() -> void:
	var http: GDScript = load("res://ai/mcp/McpHttp.gd")
	var server: Node = _server_script.new()
	var conn := _handling_connection(server)
	_assert(conn.out.is_empty() and not conn.streaming, "nothing is sent before the first message")
	server._send_message("{\"n\":1}", conn)
	server._send_message("{\"n\":2}", conn)
	var expected: PackedByteArray = http.stream_head()
	expected.append_array(http.sse_event("{\"n\":1}"))
	expected.append_array(http.sse_event("{\"n\":2}"))
	_assert(conn.streaming and conn.out == expected, "one stream head, then the messages in order")
	conn.state = _server_script.ConnState.WRITING
	server._send_message("{\"n\":3}", conn)
	_assert(conn.out == expected, "nothing follows the reply")
	server.free()


func _test_hang_up_cancels() -> void:
	var server: Node = _server_script.new()
	var gone := _handling_connection(server)
	var other := _handling_connection(server)
	server._poll_connection(gone)
	_assert(gone.tool_call.is_cancelled() and gone.dropped and server.get_connection_count() == 1, "a closed connection cancels its call")
	_assert(not other.tool_call.is_cancelled(), "other calls carry on")
	server._send_message("{}", gone)
	_assert(gone.out.is_empty(), "nothing more is written for it")
	server.stop()
	_assert(other.tool_call.is_cancelled() and server.get_connection_count() == 0, "stopping the server cancels the calls in progress")
	server.free()


func _test_setting_control() -> void:
	var row_scene: PackedScene = load("res://settings/SettingRow.tscn")
	var row = row_scene.instantiate()
	root.add_child(row)
	row.bind(_settings.get_setting("ai/mcp/enabled"))
	await process_frame
	var control: Node = row.find_child("McpSettingControl", true, false)
	_assert(control != null, "the ai/mcp/enabled row uses McpSettingControl.tscn")
	if control == null:
		row.free()
		return
	for name in ["Enabled", "Status", "Url", "CopyUrl", "CopyConfig"]:
		_assert(control.get_node_or_null("%" + name) != null, "McpSettingControl has %%%s" % name)
	_assert(control.get_node("%Status").text == "Off", "status reads Off while disabled")
	_assert(control.get_node("%Url").text == "http://127.0.0.1:7010/mcp", "the address is shown")
	_assert(row.get_current_value() == false, "the row reads the value through the control")
	row.free()


func _test_panel_indicator() -> void:
	var panel_scene: PackedScene = load("res://ai/ui/AssistantPanel.tscn")
	var panel: Node = panel_scene.instantiate()
	root.add_child(panel)
	await process_frame
	var status: Label = panel.get_node_or_null("%McpStatus")
	_assert(status != null and status.get_parent().name == "Meta", "the Assistant panel has %McpStatus in its Meta row")
	_assert(status != null and not status.visible, "the indicator is hidden while the server is off")
	var panel_script: GDScript = panel.get_script()
	_assert(panel_script.mcp_indicator_text("") == "MCP", "indicator without an active client")
	_assert(panel_script.mcp_indicator_text("claude-code") == "MCP: claude-code", "indicator names the client")
	panel.free()
