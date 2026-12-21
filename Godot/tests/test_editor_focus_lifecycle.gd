# test_editor_focus_lifecycle.gd
# Headless tests for the editor's focused channel and track when what they point at goes away:
# deleting the focused channel (alone or with its track, and undoing that), and closing or
# replacing the project. The focus must never outlive its channel (the device lane and the
# assistant's context read it).
#
# Editor and Project reference autoloads, so they are loaded with load().
# Run: godot --headless --path Godot -s tests/test_editor_focus_lifecycle.gd -- --test
extends TestBase

var _project_script: GDScript
var _editor: Control


func suite_name() -> String:
	return "Editor focus lifecycle tests"


func run_tests() -> void:
	_project_script = load("res://data/Project.gd")
	_editor = load("res://editor/Editor.tscn").instantiate()
	_editor.name = "Editor"  # Sonara.editor resolves /root/Editor
	root.add_child(_editor)
	await process_frame
	await process_frame

	_test_delete_focused_bus()
	_test_delete_focused_track_with_channel()
	await _test_device_lane_follows_delete()
	_test_delete_other_channel_keeps_focus()
	_test_project_replaced()
	_test_project_closed()

	_editor.close_project()
	_editor.queue_free()
	await process_frame


func _open(project: Object) -> void:
	_editor.open_project(project, "", false)


func _test_delete_focused_bus() -> void:
	var project: Object = _project_script.new()
	var bus: Object = project.create_bus_channel("Bus")
	_open(project)
	_editor.focus_channel(bus)
	var emitted: Array = []
	var record := func(ch): emitted.append(ch)
	_editor.channel_focused.connect(record)

	var cmd: Object = load("res://history/commands/ChannelDeleteCommand.gd").new(project, bus)
	cmd.do()
	_assert(project.get_channel_by_id(bus.id) == null, "the bus is gone")
	_assert(_editor.focused_channel == null, "deleting the focused bus clears the focus")
	_assert(emitted == [null], "channel_focused reports the cleared focus: %s" % str(emitted))
	_editor.channel_focused.disconnect(record)

	cmd.undo()
	_assert(project.get_channel_by_id(bus.id) == bus, "undo restores the bus")
	_assert(_editor.focused_channel == null, "undo does not bring back the focus")
	_editor.focus_channel(bus)
	_assert(_editor.focused_channel == bus, "the restored bus can be focused again")


func _test_delete_focused_track_with_channel() -> void:
	var project: Object = _project_script.new()
	var a: Dictionary = project.create_instrument_track("A")
	project.create_instrument_track("B")
	_open(project)
	var track_list: Object = _editor.arranger.track_list
	track_list._select_track(a.track, false, false, false)
	_assert(_editor.focused_track == a.track and _editor.focused_channel == a.channel,
		"selecting track A focuses it and its channel")

	var cmd: Object = load("res://history/commands/TrackDeleteCommand.gd").new(project, a.track)
	cmd.do()
	_assert(project.get_channel_by_id(a.channel.id) == null, "the track's channel is deleted with it")
	_assert(_editor.focused_channel != a.channel, "the deleted channel is no longer focused")
	_assert(_editor.focused_track != a.track, "the deleted track is no longer focused")
	_assert(not _editor.selected_tracks.has(a.track), "the deleted track is no longer selected")

	cmd.undo()
	_assert(project.get_track_by_id(a.track.id) == a.track, "undo restores the track")
	# The track list selects a re-added track, so focus may land on it: it is live again.
	var focused: Object = _editor.focused_channel
	_assert(focused == null or project.get_channel_by_id(focused.id) == focused,
		"after undo the focus is nothing or a channel in the project")


func _test_device_lane_follows_delete() -> void:
	var project: Object = _project_script.new()
	var a: Dictionary = project.create_instrument_track("A")
	_open(project)
	_editor.focus_channel(a.channel)
	_editor.open_device_lane(false)
	await process_frame
	_assert(_editor.device_lane.channel == a.channel, "the open lane shows the focused channel")

	project.remove_channel(a.channel.id)
	_assert(_editor.focused_channel == null, "removing the focused channel clears the focus")
	_assert(_editor.device_lane.channel == null, "the lane no longer shows the removed channel")
	_editor.close_device_lane(false)


func _test_delete_other_channel_keeps_focus() -> void:
	var project: Object = _project_script.new()
	var bus: Object = project.create_bus_channel("Bus")
	var other: Object = project.create_bus_channel("Other")
	_open(project)
	_editor.focus_channel(bus)
	project.remove_channel(other.id)
	_assert(_editor.focused_channel == bus, "removing another channel keeps the focus")


func _test_project_replaced() -> void:
	var first: Object = _project_script.new()
	var drums: Object = first.create_bus_channel("Drums")
	_open(first)
	_editor.focus_channel(drums)
	var emitted: Array = []
	var record := func(ch): emitted.append(ch)
	_editor.channel_focused.connect(record)

	_open(_project_script.new())
	_assert(_editor.focused_channel == null, "opening another project clears the focused channel")
	_assert(_editor.focused_track == null, "opening another project clears the focused track")
	_assert(emitted == [null], "channel_focused reports the cleared focus: %s" % str(emitted))
	_editor.channel_focused.disconnect(record)
	_assert(not first.channel_removed.is_connected(_editor._on_project_channel_removed),
		"the editor stops listening to the closed project")


func _test_project_closed() -> void:
	var project: Object = _project_script.new()
	var bus: Object = project.create_bus_channel("Bus")
	_open(project)
	_editor.focus_channel(bus)
	_editor.close_project()
	_assert(_editor.focused_channel == null, "closing the project clears the focused channel")
	_open(_project_script.new())
