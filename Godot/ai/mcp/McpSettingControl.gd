# McpSettingControl.gd
# Settings control for "ai/mcp/enabled" (spec 063, REQ-015/REQ-016): the on/off checkbox, a
# status line (Off / Running / why it could not start), the server address and buttons that
# copy the address or a ready-to-paste client configuration. Layout lives in the scene.
# Implements the custom control interface documented in SettingRow.gd.
extends VBoxContainer

signal value_edited(value)

## How long a copy button says "Copied".
const COPIED_SECONDS := 1.5

var _setting
var _value := false

@onready var _enabled: CheckBox = %Enabled
@onready var _status: Label = %Status
@onready var _url: Label = %Url
@onready var _copy_url: Button = %CopyUrl
@onready var _copy_config: Button = %CopyConfig


func setup(setting, value) -> void:
	_setting = setting
	_value = bool(value)
	var server := _server()
	if server and not server.status_changed.is_connected(_refresh):
		server.status_changed.connect(_refresh)
	var settings := get_node_or_null("/root/Settings")
	if settings and not settings.setting_changed.is_connected(_on_setting_changed):
		settings.setting_changed.connect(_on_setting_changed)
	_refresh()


func set_value(value) -> void:
	_value = bool(value)
	_refresh()


func get_value():
	return _value


func _exit_tree() -> void:
	var server := _server()
	if server and server.status_changed.is_connected(_refresh):
		server.status_changed.disconnect(_refresh)
	var settings := get_node_or_null("/root/Settings")
	if settings and settings.setting_changed.is_connected(_on_setting_changed):
		settings.setting_changed.disconnect(_on_setting_changed)


## The Assistant's McpServer, or null.
func _server() -> McpServer:
	var assistant := get_node_or_null("/root/Assistant")
	return assistant.get("mcp") as McpServer if assistant else null


func _on_enabled_toggled(pressed: bool) -> void:
	if pressed == _value:
		return
	_value = pressed
	value_edited.emit(_value)
	_refresh()


func _on_setting_changed(key: String, _new_value) -> void:
	if key == McpServer.PORT_KEY:
		_refresh()


func _on_copy_url() -> void:
	DisplayServer.clipboard_set(_current_url())
	_flash(_copy_url)


func _on_copy_config() -> void:
	DisplayServer.clipboard_set(McpServer.client_config(_current_url()))
	_flash(_copy_config)


func _current_url() -> String:
	var server := _server()
	return server.get_url() if server else McpServer.url_for(McpServer.DEFAULT_PORT)


## Paint the checkbox, status line and address from the setting value and the server.
func _refresh() -> void:
	if not is_node_ready():
		return
	_enabled.set_pressed_no_signal(_value)
	var server := _server()
	var running := server != null and server.is_running()
	var error := server.get_last_error() if server and _value else ""
	_status.text = McpServer.status_text(_value, running, error)
	if not running and not error.is_empty():
		_status.add_theme_color_override(&"font_color", UiColors.role(&"meter_warn"))
	else:
		_status.remove_theme_color_override(&"font_color")
	_url.text = _current_url()
	_url.tooltip_text = "Give this address to an MCP client (HTTP transport)."


## Show "Copied" on `button` for a moment.
func _flash(button: Button) -> void:
	var label := button.text
	if label == "Copied":
		return
	button.text = "Copied"
	await get_tree().create_timer(COPIED_SECONDS).timeout
	if is_instance_valid(button):
		button.text = label
