# MainMenu sets up a main menu with file and edit menus
# It handles signals and actions by itself and calls various Editor.gd methods (open project, undo etc.) 
class_name MainMenu extends MenuBar

var logger : Log = Log.make("MainMenu")

## View menu id for the info panel item; dock panel items use their index (0..n).
const VIEW_TOGGLE_INFO_PANEL := 1000
const VIEW_TOGGLE_LEFT_DOCK := 1001
const VIEW_TOGGLE_RIGHT_DOCK := 1002
const VIEW_TOGGLE_STAGE := 1003
## View menu id of the Track Visibility submenu (spec 065).
const VIEW_TRACK_VISIBILITY := 1004

## Track Visibility items, [label, Editor.run_visibility_action id]; an empty entry is a separator.
const VISIBILITY_ITEMS := [
	["Show All Tracks", "visibility_show_all"],
	["Restore Previous Visibility", "visibility_restore_previous"],
	[],
	["Show Only Tracks With Content", "visibility_show_content"],
	["Show Only Tracks With Content in Selected Range", "visibility_show_content_range"],
	["Show Only Tracks With Content at Playhead", "visibility_show_content_playhead"],
	["Hide Tracks Without Content", "visibility_hide_empty"],
]

enum MENU { File, Edit, View, AI, Help }

enum FILE { New, Open, Open_Recent, Close, Sep1, Save, Save_As, Save_Startup, Clear_Startup, Sep2, Import_DAWproject, Export_DAWproject, Export_Audio, Sep3, Quit}
enum EDIT { Undo, Redo, Sep1, Scan_Plugins, Scan_Assets, Sep2, Preferences }
enum AI_ITEMS { Toggle_Assistant, New_Conversation, Test_Connection }

enum HELP_ITEMS { Perf_Capture, About, Open_Logs }

enum DialogMode { OPEN, SAVE, SAVE_AS, IMPORT_DAWPROJECT, EXPORT_DAWPROJECT, IMPORT_AUDIO_DIR }

@onready var file: PopupMenu = $File
@onready var edit: PopupMenu = $Edit

signal item_pressed(menu_id : int, id : int)

signal _quit_save_as_finished(result: int)

var _awaiting_quit_save_as := false
var _current_dialog_mode: DialogMode
var _pending_import_path: String
var _file_dialog: FileDialog
var _view_menu: PopupMenu
var _visibility_menu: PopupMenu
var _recent_menu: PopupMenu
var _ai_menu: PopupMenu
var _help_menu: PopupMenu
var _ai_client: OpenRouterClient

func _ready() -> void:
	# add file menu items
	file.add_item("New Project", FILE.New)
	file.add_item("Open", FILE.Open)
	_recent_menu = PopupMenu.new()
	_recent_menu.name = "OpenRecent"
	file.add_child(_recent_menu)
	_recent_menu.id_pressed.connect(_on_recent_item_pressed)
	file.add_submenu_node_item("Open Recent", _recent_menu, FILE.Open_Recent)
	file.about_to_popup.connect(_rebuild_recent_menu)
	file.about_to_popup.connect(_update_startup_items)
	file.add_item("Close", FILE.Close)
	file.add_separator("", FILE.Sep1)
	file.add_item("Save", FILE.Save)
	file.add_item("Save As", FILE.Save_As)
	file.add_item("Save as Startup Project", FILE.Save_Startup)
	file.add_item("Clear Startup Project", FILE.Clear_Startup)
	file.add_separator("", FILE.Sep2)
	file.add_item("Import DAWproject…", FILE.Import_DAWproject)
	file.add_item("Export DAWproject…", FILE.Export_DAWproject)
	file.add_item("Export Audio…", FILE.Export_Audio)
	file.add_separator("", FILE.Sep3)
	file.add_item("Quit", FILE.Quit)
	
	# add edit menu items
	edit.add_item("Undo", EDIT.Undo)
	edit.add_item("Redo", EDIT.Redo)
	edit.add_separator("", EDIT.Sep1)
	edit.add_item("Scan Plugins", EDIT.Scan_Plugins)
	edit.add_item("Scan Assets", EDIT.Scan_Assets)
	edit.add_separator("", EDIT.Sep2)
	edit.add_item("Preferences", EDIT.Preferences)

	# View menu: one check item per dock panel, rebuilt on open so it tracks
	# visibility changes made elsewhere (shortcuts, AI menu).
	_view_menu = PopupMenu.new()
	_view_menu.name = "View"
	add_child(_view_menu)
	_view_menu.about_to_popup.connect(_rebuild_view_menu)
	_visibility_menu = PopupMenu.new()
	_visibility_menu.name = "TrackVisibility"
	_view_menu.add_child(_visibility_menu)
	_visibility_menu.id_pressed.connect(_on_visibility_item_pressed)

	_ai_menu = PopupMenu.new()
	_ai_menu.name = "AI"
	add_child(_ai_menu)
	_ai_menu.add_item("Toggle Assistant", AI_ITEMS.Toggle_Assistant)
	_ai_menu.add_item("New Conversation", AI_ITEMS.New_Conversation)
	_ai_menu.add_item("Test Connection", AI_ITEMS.Test_Connection)
	
	_help_menu = PopupMenu.new()
	_help_menu.name = "Help"
	add_child(_help_menu)
	_help_menu.add_item("Start Performance Capture", HELP_ITEMS.Perf_Capture)
	_help_menu.add_item("Open Logs Folder", HELP_ITEMS.Open_Logs)
	_help_menu.add_separator()
	_help_menu.add_item("About Sonara", HELP_ITEMS.About)
	_help_menu.about_to_popup.connect(_update_help_menu)

	# disable project-dependent items initially (no project open yet)
	_set_project_dependent_items_enabled(false)
	
	# setup listeners
	file.id_pressed.connect(_on_item_pressed.bind(MENU.File))
	edit.id_pressed.connect(_on_item_pressed.bind(MENU.Edit))
	_view_menu.id_pressed.connect(_on_view_item_pressed)
	_ai_menu.id_pressed.connect(_on_item_pressed.bind(MENU.AI))
	_help_menu.id_pressed.connect(_on_item_pressed.bind(MENU.Help))
	
	# connect to editor signals
	Sonara.editor.project_opened.connect(_on_project_opened)
	Sonara.editor.project_closed.connect(_on_project_closed)
	Sonara.editor.history.history_changed.connect(_update_undo_redo_menu)
	_update_undo_redo_menu()
	
	# get file dialog reference and connect to it
	await Sonara.editor.ready

	_file_dialog = Sonara.editor.file_dialog
	_file_dialog.file_selected.connect(_on_file_dialog_file_selected)
	_file_dialog.dir_selected.connect(_on_file_dialog_dir_selected)
	_file_dialog.canceled.connect(_on_file_dialog_canceled)


func _on_item_pressed(item_id : int, menu_id : int):
	item_pressed.emit(menu_id, item_id)
	
	# Handle file menu actions
	if menu_id == MENU.File:
		match item_id:
			FILE.New:
				_on_new_project()
			FILE.Open:
				_on_open_project()
			FILE.Close:
				_on_close_project()
			FILE.Save:
				_on_save_project()
			FILE.Save_As:
				_on_save_project_as()
			FILE.Save_Startup:
				await Sonara.editor.save_startup_project()
			FILE.Clear_Startup:
				Sonara.clear_startup_project()
			FILE.Import_DAWproject:
				_on_import_dawproject()
			FILE.Export_DAWproject:
				_on_export_dawproject()
			FILE.Export_Audio:
				Sonara.editor.show_export_audio_dialog()
			FILE.Quit:
				_on_quit()
	
	# Handle edit menu actions
	elif menu_id == MENU.Edit:
		match item_id:
			EDIT.Undo:
				_on_undo()
			EDIT.Redo:
				_on_redo()
			EDIT.Scan_Plugins:
				_on_scan_plugins()
			EDIT.Scan_Assets:
				_on_scan_assets()
			EDIT.Preferences:
				_on_preferences()
	elif menu_id == MENU.Help:
		match item_id:
			HELP_ITEMS.Perf_Capture:
				_toggle_perf_capture()
			HELP_ITEMS.About:
				_show_about()
			HELP_ITEMS.Open_Logs:
				_open_logs_folder()
	elif menu_id == MENU.AI:
		match item_id:
			AI_ITEMS.Toggle_Assistant:
				if Sonara.editor:
					Sonara.editor.toggle_assistant()
			AI_ITEMS.New_Conversation:
				var assistant := get_node_or_null("/root/Assistant")
				if assistant:
					assistant.new_conversation()
					if Sonara.editor:
						Sonara.editor.show_assistant()
			AI_ITEMS.Test_Connection:
				_on_test_connection()


func _on_project_opened(_project: Project) -> void:
	_set_project_dependent_items_enabled(true)


func _on_project_closed() -> void:
	_set_project_dependent_items_enabled(false)


func _set_project_dependent_items_enabled(enabled: bool) -> void:
	# File menu items that require an open project
	file.set_item_disabled(file.get_item_index(FILE.Close), not enabled)
	file.set_item_disabled(file.get_item_index(FILE.Save), not enabled)
	file.set_item_disabled(file.get_item_index(FILE.Save_As), not enabled)
	file.set_item_disabled(file.get_item_index(FILE.Save_Startup), not enabled)
	file.set_item_disabled(file.get_item_index(FILE.Export_DAWproject), not enabled)
	file.set_item_disabled(file.get_item_index(FILE.Export_Audio), not enabled)
	
	# Edit menu undo/redo depend on history, not just project open
	_update_undo_redo_menu()


## Save is off while the startup project is open (use Save As); Clear needs a startup project.
func _update_startup_items() -> void:
	var on_startup: bool = Sonara.editor.project != null and Sonara.is_startup_project_path(Sonara.editor.project_path)
	var has_project: bool = Sonara.editor.project != null
	file.set_item_disabled(file.get_item_index(FILE.Save), on_startup or not has_project)
	file.set_item_disabled(file.get_item_index(FILE.Clear_Startup), not Sonara.has_startup_project())


## Refresh Undo/Redo labels and enabled state from CommandHistory.
func _update_undo_redo_menu() -> void:
	var hist: CommandHistory = Sonara.editor.history if Sonara.editor else null
	var can_undo := hist != null and hist.can_undo()
	var can_redo := hist != null and hist.can_redo()
	var undo_idx := edit.get_item_index(EDIT.Undo)
	var redo_idx := edit.get_item_index(EDIT.Redo)
	edit.set_item_disabled(undo_idx, not can_undo)
	edit.set_item_disabled(redo_idx, not can_redo)
	if can_undo:
		edit.set_item_text(undo_idx, "Undo %s" % hist.undo_name())
	else:
		edit.set_item_text(undo_idx, "Undo")
	if can_redo:
		edit.set_item_text(redo_idx, "Redo %s" % hist.redo_name())
	else:
		edit.set_item_text(redo_idx, "Redo")


# ============================================================================
# RECENT PROJECTS
# ============================================================================

## Repopulate Open Recent from the saved list; paths that no longer exist are skipped.
func _rebuild_recent_menu() -> void:
	_recent_menu.clear()
	var paths: Array[String] = []
	for path in Sonara.get_recent_projects():
		if FileAccess.file_exists(path):
			paths.append(path)
	for i in paths.size():
		_recent_menu.add_item("%s  —  %s" % [paths[i].get_file().get_basename(), paths[i].get_base_dir()], i)
		_recent_menu.set_item_metadata(i, paths[i])
	if not paths.is_empty():
		_recent_menu.add_separator()
		_recent_menu.add_item("Clear Recent", paths.size())
	file.set_item_disabled(file.get_item_index(FILE.Open_Recent), paths.is_empty())


var _about_dialog: AboutDialog


func _show_about() -> void:
	if _about_dialog == null:
		_about_dialog = AboutDialog.new()
		add_child(_about_dialog)
	_about_dialog.popup_centered()


## Opens the logs folder itself (not a selection in its parent). Created first so the file
## manager has something to open on a fresh install.
func _open_logs_folder() -> void:
	var dir := AppPaths.log_dir()
	DirAccess.make_dir_recursive_absolute(dir)
	var err := OS.shell_open(dir)
	if err != OK:
		logger.error("Could not open the logs folder %s (error %d)" % [dir, err])
		Sonara.editor.show_error("Open Logs Folder", "Could not open %s." % dir)


func _update_help_menu() -> void:
	var text := "Stop Performance Capture" if PerfRecorder.is_recording() else "Start Performance Capture"
	_help_menu.set_item_text(_help_menu.get_item_index(HELP_ITEMS.Perf_Capture), text)


func _toggle_perf_capture() -> void:
	if not PerfRecorder.is_recording():
		PerfRecorder.start()
		logger.info("Performance capture started")
		return
	var report: String = PerfRecorder.stop()
	logger.info("Performance capture stopped (report copied to clipboard, saved in the UI log folder)")
	Sonara.editor.show_error("Performance capture",
		"Report copied to the clipboard and saved to the logs folder.\n\n" + report)


func _on_recent_item_pressed(item_id: int) -> void:
	var index := _recent_menu.get_item_index(item_id)
	var path = _recent_menu.get_item_metadata(index)
	if not path is String:
		Sonara.clear_recent_projects()
		return
	if not Sonara.editor.load_project(path):
		Sonara.remove_recent_project(path)


# ============================================================================
# VIEW MENU
# ============================================================================

## Repopulate View with a check item per dock panel, reflecting current visibility.
func _rebuild_view_menu() -> void:
	_view_menu.clear()
	var dock_host := _get_dock_host()
	if dock_host == null:
		return
	_view_menu.add_check_item("Show Left Dock", VIEW_TOGGLE_LEFT_DOCK)
	_view_menu.set_item_checked(_view_menu.get_item_index(VIEW_TOGGLE_LEFT_DOCK), dock_host.is_dock_shown("left"))
	_view_menu.add_check_item("Show Right Dock", VIEW_TOGGLE_RIGHT_DOCK)
	_view_menu.set_item_checked(_view_menu.get_item_index(VIEW_TOGGLE_RIGHT_DOCK), dock_host.is_dock_shown("right"))
	_view_menu.add_separator()
	var ids := dock_host.get_panel_ids()
	for i in ids.size():
		_view_menu.add_check_item(DockHost.title_for_id(ids[i]), i)
		# Set by position (the dock items above shift it), not by id.
		var index := _view_menu.item_count - 1
		_view_menu.set_item_metadata(index, ids[i])
		_view_menu.set_item_checked(index, dock_host.is_panel_visible(ids[i]))
	_view_menu.add_separator()
	_view_menu.add_check_item("Toggle Info Panel", VIEW_TOGGLE_INFO_PANEL)
	_view_menu.set_item_checked(_view_menu.get_item_index(VIEW_TOGGLE_INFO_PANEL), Sonara.editor.bottom.visible)
	_view_menu.add_separator()
	_view_menu.add_check_item("Stage", VIEW_TOGGLE_STAGE)
	_view_menu.set_item_checked(_view_menu.get_item_index(VIEW_TOGGLE_STAGE), DeviceWindowManager.is_stage_open())
	_view_menu.add_separator()
	_rebuild_visibility_menu()
	_view_menu.add_submenu_node_item("Track Visibility", _visibility_menu, VIEW_TRACK_VISIBILITY)


## Refill the Track Visibility submenu; items that can't do anything right now are greyed out.
func _rebuild_visibility_menu() -> void:
	_visibility_menu.clear()
	var project: Project = Sonara.editor.project
	for i in VISIBILITY_ITEMS.size():
		var item: Array = VISIBILITY_ITEMS[i]
		if item.is_empty():
			_visibility_menu.add_separator()
			continue
		_visibility_menu.add_item(item[0], i)
		var disabled := project == null
		if not disabled and item[1] == "visibility_restore_previous":
			disabled = not TrackVisibility.can_restore_previous(project)
		elif not disabled and item[1] == "visibility_show_content_range":
			disabled = not Sonara.editor.has_loop_selection()
		_visibility_menu.set_item_disabled(_visibility_menu.get_item_index(i), disabled)


func _on_visibility_item_pressed(item_id: int) -> void:
	Sonara.editor.run_visibility_action(VISIBILITY_ITEMS[item_id][1])


## Toggle the dock panel behind the pressed View item.
func _on_view_item_pressed(item_id: int) -> void:
	item_pressed.emit(MENU.View, item_id)
	if item_id == VIEW_TOGGLE_INFO_PANEL:
		Sonara.editor.toggle_info_panel()
		_rebuild_view_menu()
		return
	if item_id == VIEW_TOGGLE_STAGE:
		DeviceWindowManager.toggle_stage()
		_rebuild_view_menu()
		return
	var dock_host := _get_dock_host()
	if dock_host == null:
		return
	if item_id == VIEW_TOGGLE_LEFT_DOCK or item_id == VIEW_TOGGLE_RIGHT_DOCK:
		dock_host.toggle_dock_shown("left" if item_id == VIEW_TOGGLE_LEFT_DOCK else "right")
		_rebuild_view_menu()
		return
	var index := _view_menu.get_item_index(item_id)
	var panel_id := str(_view_menu.get_item_metadata(index))
	dock_host.toggle_panel_visible(panel_id)
	_rebuild_view_menu()


func _get_dock_host() -> DockHost:
	return Sonara.editor.dock_host if Sonara.editor else null


# ============================================================================
# FILE MENU HANDLERS
# ============================================================================

func _on_new_project() -> void:
	"""Create a new project."""
	# TODO: Prompt to save if current project is modified
	var new_project = Project.new()
	new_project.project_name = "Untitled"
	new_project.created_date = Time.get_unix_time_from_system()
	Sonara.editor.open_project(new_project)
	logger.info("[MainMenu] New project created")


func _on_open_project() -> void:
	"""Show file dialog to open a project."""
	if not _file_dialog:
		push_error("[MainMenu] FileDialog not available")
		return
	
	_current_dialog_mode = DialogMode.OPEN
	_file_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	_file_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_file_dialog.filters = ["*.sonara ; Sonara Project Files"]
	_file_dialog.title = "Open Project"
	_file_dialog.current_dir = Sonara.get_projects_dir()
	_file_dialog.popup_centered_ratio(0.6)


func _on_close_project() -> void:
	"""Close current project."""
	# TODO: Prompt to save if modified
	Sonara.editor.close_project()


func _on_save_project() -> void:
	"""Save current project. Show save dialog if no path."""
	if Sonara.editor.project_path.is_empty() or Sonara.is_startup_project_path(Sonara.editor.project_path):
		_on_save_project_as()
	else:
		await Sonara.editor.save_project()


func _on_save_project_as() -> void:
	"""Show file dialog to save project as."""
	if not _file_dialog:
		push_error("[MainMenu] FileDialog not available")	
		return
	
	_current_dialog_mode = DialogMode.SAVE_AS
	_file_dialog.file_mode = FileDialog.FILE_MODE_SAVE_FILE
	_file_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_file_dialog.filters = ["*.sonara ; Sonara Project Files"]
	_file_dialog.title = "Save Project As"
	_file_dialog.current_dir = Sonara.get_projects_dir()
	
	# Set current file name if project has a name
	if Sonara.editor.project:
		var filename = Sonara.editor.project.project_name
		if not filename.ends_with(".sonara"):
			filename += ".sonara"
		_file_dialog.current_file = filename
	
	_file_dialog.popup_centered_ratio(0.6)


## Save As for the quit prompt: opens the dialog and waits. Returns a QuitGuard.SaveAsResult.
func save_as_for_quit() -> int:
	if not _file_dialog or Utils.is_test_mode():
		return QuitGuard.SaveAsResult.CANCELLED
	_awaiting_quit_save_as = true
	_on_save_project_as()
	var result: int = await _quit_save_as_finished
	_awaiting_quit_save_as = false
	return result


func _on_file_dialog_canceled() -> void:
	if _awaiting_quit_save_as:
		_quit_save_as_finished.emit(QuitGuard.SaveAsResult.CANCELLED)


func _on_import_dawproject() -> void:
	"""Show file dialog to pick a .dawproject to import."""
	if not _file_dialog:
		push_error("[MainMenu] FileDialog not available")
		return
	_current_dialog_mode = DialogMode.IMPORT_DAWPROJECT
	_file_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	_file_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_file_dialog.filters = ["*.dawproject ; DAWproject Files"]
	_file_dialog.title = "Import DAWproject"
	_file_dialog.popup_centered_ratio(0.6)


func _on_export_dawproject() -> void:
	"""Show file dialog to export the open project as .dawproject."""
	if not _file_dialog:
		push_error("[MainMenu] FileDialog not available")
		return
	_current_dialog_mode = DialogMode.EXPORT_DAWPROJECT
	_file_dialog.file_mode = FileDialog.FILE_MODE_SAVE_FILE
	_file_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_file_dialog.filters = ["*.dawproject ; DAWproject Files"]
	_file_dialog.title = "Export DAWproject"
	_file_dialog.current_dir = Sonara.get_projects_dir()
	if Sonara.editor.project:
		_file_dialog.current_file = Sonara.editor.project.project_name + ".dawproject"
	_file_dialog.popup_centered_ratio(0.6)


## Runs the import; when the audio folder can't be written, asks for another one and retries.
func _import_dawproject(path: String, audio_dir: String = "") -> void:
	var result: Dictionary = await Sonara.editor.import_dawproject(path, audio_dir)
	if not result.ok and result.audio_dir_failed:
		_pending_import_path = path
		_current_dialog_mode = DialogMode.IMPORT_AUDIO_DIR
		_file_dialog.file_mode = FileDialog.FILE_MODE_OPEN_DIR
		_file_dialog.access = FileDialog.ACCESS_FILESYSTEM
		_file_dialog.title = "Choose a folder for the project's audio files"
		_file_dialog.popup_centered_ratio(0.6)


func _on_quit() -> void:
	"""Quit application."""
	# Editor asks about unsaved changes first
	Sonara.editor.request_quit()


# ============================================================================
# EDIT MENU HANDLERS
# ============================================================================

func _on_undo() -> void:
	"""Undo last action."""
	if Sonara.editor:
		Sonara.editor.undo()


func _on_redo() -> void:
	"""Redo last undone action."""
	if Sonara.editor:
		Sonara.editor.redo()


func _on_scan_plugins() -> void:
	"""Trigger plugin scan via AssetService."""
	logger.info("[MainMenu] Scanning plugins...")
	AssetService.scan_plugins()


func _on_scan_assets() -> void:
	"""Trigger asset rescan (audio, MIDI, SFZ, etc.) via AssetService."""
	logger.info("[MainMenu] Scanning assets...")
	AssetService.scan()


func _on_preferences() -> void:
	"""Show settings dialog."""
	if Sonara.editor.settings_dialog:
		Sonara.editor.settings_dialog.popup_centered_size(Vector2(900, 600))
	else:
		push_error("[MainMenu] SettingsDialog not found on Editor")


## Send a one-shot "pong" chat to verify the OpenRouter key and model.
func _on_test_connection() -> void:
	_ensure_ai_client()
	_ai_client.configure_from_settings()
	if not _ai_client.has_api_key():
		logger.error("[AI] Test Connection failed: OpenRouter API key is not set. Add it in Settings → AI.")
		return
	logger.info("[AI] Test Connection: sending ping…")
	_ai_client.test_connection()


## Create the debug OpenRouter client once and wire result logs.
func _ensure_ai_client() -> void:
	if _ai_client != null:
		return
	_ai_client = OpenRouterClient.new()
	add_child(_ai_client)
	_ai_client.text_delta.connect(_on_ai_test_delta)
	_ai_client.message_finished.connect(_on_ai_test_finished)
	_ai_client.request_failed.connect(_on_ai_test_failed)
	_ai_client.request_cancelled.connect(func(): logger.info("[AI] Test Connection cancelled"))


## Streamed assistant text for the connection smoke test.
func _on_ai_test_delta(text: String) -> void:
	logger.info("[AI] Test Connection delta: ", text)


## Completed assistant message from Test Connection.
func _on_ai_test_finished(message: ChatTypes.ORChatMessage) -> void:
	logger.info("[AI] Test Connection: ", message.get_text())


## Failed Test Connection (401, network, missing key).
func _on_ai_test_failed(error: ChatTypes.ORChatError) -> void:
	logger.error("[AI] Test Connection failed: ", error.message)


# ============================================================================
# FILE DIALOG CALLBACKS
# ============================================================================

func _on_file_dialog_file_selected(path: String) -> void:
	"""Handle file selection from dialog."""
	match _current_dialog_mode:
		DialogMode.OPEN:
			Sonara.editor.load_project(path)
		DialogMode.SAVE_AS:
			# Ensure .sonara extension
			if not path.ends_with(".sonara"):
				path += ".sonara"
			var saved: bool = await Sonara.editor.save_project(path)
			if _awaiting_quit_save_as:
				_quit_save_as_finished.emit(QuitGuard.SaveAsResult.OK if saved else QuitGuard.SaveAsResult.FAILED)
		DialogMode.IMPORT_DAWPROJECT:
			await _import_dawproject(path)
		DialogMode.EXPORT_DAWPROJECT:
			if not path.ends_with(".dawproject"):
				path += ".dawproject"
			await Sonara.editor.export_dawproject(path)


func _on_file_dialog_dir_selected(dir: String) -> void:
	if _current_dialog_mode == DialogMode.IMPORT_AUDIO_DIR:
		await _import_dawproject(_pending_import_path, dir)
