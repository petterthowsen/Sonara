# Settings.gd
# Registry for user-facing settings, layered on top of the Sonara config store.
# Every user preference is declared here exactly once, with its default, type
# and constraints. This is the only place setting defaults live.
#
# Layers (each calls only the one below it):
#   Consumers -> Settings.get_value / set_value
#   Settings  -> Sonara.get_config / set_config / save_config (plain JSON store)
# Only internal, unregistered UI state (dock layout, browser state) may use
# Sonara.get_config / set_config directly.
#
# Usage:
#   Settings.get_value("midi/virtual_keyboard/transpose")   -> 0
#   Settings.set_value("midi/virtual_keyboard/transpose", 12)  -> validates, saves, emits
#   Settings.setting_changed.connect(...)  ->  react to live changes
#
# Registered as an autoload before any consumer autoload in project.godot.
extends Node


## Setting type enum — drives which editor widget the dialog uses.
const MODS_ALT_AUTO := "Alt: length and velocity"
const MODS_CTRL_ALT := "Ctrl: length, Alt: velocity"

enum Type { BOOL, INT, FLOAT, STRING, CHOICE, CHOICE_MULTI, PATH, PATH_ARRAY, SECRET, TEXT, SHORTCUT, COLOR }


## Data class describing one registered setting.
class Setting:
	var key: String
	var label: String
	var type: Type
	var default
	var category: String
	var description: String = ""
	var min_val: float = 0.0
	var max_val: float = 0.0
	var step: float = 1.0
	var options: Array = []
	var sub_category: String = ""
	var control_scene: String = ""
	## Returns false where the setting can't apply (see available_if); empty = always available.
	var available_check: Callable = Callable()
	var unavailable_reason: String = ""

	func _init(p_key: String, p_label: String, p_type: Type, p_default, p_category: String, p_description: String = ""):
		key = p_key
		label = p_label
		type = p_type
		default = p_default
		category = p_category
		description = p_description

	## Set the numeric range and step. Returns self for chaining.
	func range(min_v: float, max_v: float, step_v: float = 1.0) -> Setting:
		min_val = min_v
		max_val = max_v
		step = step_v
		return self

	## Set the allowed choices for CHOICE / CHOICE_MULTI settings. Returns self for chaining.
	func choices(opts: Array) -> Setting:
		options = opts
		return self

	## Assign a sub-category for grouping within the category page. Returns self for chaining.
	func sub(name: String) -> Setting:
		sub_category = name
		return self

	## Use a custom control scene instead of the built-in widget. Returns self for chaining.
	func scene(path: String) -> Setting:
		control_scene = path
		return self

	## Make the setting available only while `check` returns true; otherwise the dialog shows it
	## disabled with `reason`. The stored value is kept either way: consumers combine
	## get_value() with the same check. Returns self for chaining.
	func available_if(check: Callable, reason: String) -> Setting:
		available_check = check
		unavailable_reason = reason
		return self

	func is_available() -> bool:
		return not available_check.is_valid() or bool(available_check.call())


signal setting_changed(key: String, value)


# ---------------------------------------------------------------------------
# REGISTRY
# ---------------------------------------------------------------------------

const CATEGORY_AUDIO = "Audio"
const CATEGORY_ASSETS = "Assets"
const CATEGORY_BEHAVIOR = "Behavior"
const CATEGORY_APPEARANCE = "Appearance"
const CATEGORY_SHORTCUTS = "Shortcuts"
const CATEGORY_AI = "AI"

## Default device presets folder: <Documents>/Sonara/presets (see `AppPaths`).
static func default_presets_path() -> String:
	return AppPaths.presets_dir()

## Pre-#134 default (lowercase). Only used by `migrate_presets_dir`.
const LEGACY_PRESETS_PATH := "~/Documents/sonara/presets"

var _settings: Dictionary = {}


func _init() -> void:
	# Register in _init so the registry is usable as soon as the node exists.
	_register_all_settings()


func _ready() -> void:
	_migrate_renamed_keys()


## Keys that were renamed: old -> new. Old values are copied once if the new key is unset.
const _RENAMED_KEYS := {
	"selection/track_follows_midi_editor_track_list": "selection/track_follows_midi_editor_track",
}


func _migrate_renamed_keys() -> void:
	var migrated := false
	# The presets provider was added later: switch it on once for configs that predate it.
	if Sonara.get_config("migrations/presets_provider") == null:
		var providers = Sonara.get_config("assets/enabled_providers")
		if providers is Array and not "presets" in providers:
			providers = providers.duplicate()
			providers.append("presets")
			Sonara.set_config("assets/enabled_providers", providers)
		Sonara.set_config("migrations/presets_provider", true)
		migrated = true
	if not Utils.is_test_mode() and Sonara.get_config("migrations/presets_dir") == null:
		migrate_presets_dir()
		Sonara.set_config("migrations/presets_dir", true)
		migrated = true
	for old_key in _RENAMED_KEYS:
		var old_val = Sonara.get_config(old_key)
		if old_val != null and Sonara.get_config(_RENAMED_KEYS[old_key]) == null:
			Sonara.set_config(_RENAMED_KEYS[old_key], old_val)
			migrated = true
	if migrated:
		Sonara.save_config()


## One-time move of the old lowercase presets folder (#134). A user who saved `presets/path`
## keeps it (a stored value overrides the default), so only configs on the default are touched.
## If the new folder does not exist yet, the old one is renamed into place (no copy, nothing
## overwritten). If both exist, `presets/path` is pinned to the old folder so nothing is hidden.
## Returns "moved", "pinned" or "" (nothing to do). Paths are parameters for tests.
func migrate_presets_dir(old_path: String = LEGACY_PRESETS_PATH, new_path: String = "") -> String:
	if new_path.is_empty():
		new_path = default_presets_path()
	if Sonara.get_config("presets/path") != null:
		return ""
	var old_dir := Utils.expand_path(old_path)
	var new_dir := Utils.expand_path(new_path)
	if old_dir == new_dir or not DirAccess.dir_exists_absolute(old_dir):
		return ""
	if not DirAccess.dir_exists_absolute(new_dir):
		DirAccess.make_dir_recursive_absolute(new_dir.get_base_dir())
		if DirAccess.rename_absolute(old_dir, new_dir) == OK:
			return "moved"
	# Both exist (or the move failed): keep reading the old folder.
	Sonara.set_config("presets/path", old_path)
	return "pinned"


func _register_all_settings() -> void:
	"""Populate the registry. Called once at init."""

	# --- Behavior: Updates (spec 046) ---
	_register(Setting.new(
		"updates/check_enabled",
		"Check for Updates",
		Type.BOOL,
		true,
		CATEGORY_BEHAVIOR,
		"Check GitHub for a newer Sonara release at startup (at most once a day). "
		+ "Only sends a request for the release list.",
	)).sub("Updates")

	# --- Behavior: MIDI virtual keyboard ---
	_register(Setting.new(
		"midi/virtual_keyboard/enabled",
		"Enable Computer Keyboard",
		Type.BOOL,
		true,
		CATEGORY_BEHAVIOR,
		"Use the computer keyboard as a MIDI input device.\n\n"
		+ "Tip: caps-lock toggles this setting at runtime."
	)).sub("Computer Keyboard")
	_register(Setting.new(
		"midi/virtual_keyboard/transpose",
		"Transpose (semitones)",
		Type.INT,
		0,
		CATEGORY_BEHAVIOR,
		"Transpose the virtual keyboard up or down.",
	)).sub("Computer Keyboard").range(-36, 24, 1)
	_register(Setting.new(
		"midi/virtual_keyboard/velocity",
		"Default Velocity",
		Type.INT,
		100,
		CATEGORY_BEHAVIOR,
		"Default MIDI velocity for virtual keyboard notes.",
	)).sub("Computer Keyboard").range(1, 127, 1)

	# --- Assets ---
	_register(Setting.new(
		"assets/scan_interval_seconds",
		"Asset Scan Interval",
		Type.FLOAT,
		30.0,
		CATEGORY_ASSETS,
		"How often (in seconds) the browser rescans asset directories.",
	)).sub("Browser").range(1.0, 120.0, 1.0)

	_register(Setting.new(
		"assets/enabled_providers",
		"Enabled Asset Providers",
		Type.CHOICE_MULTI,
		["filesystem", "devices", "sfz", "presets"],
		CATEGORY_ASSETS,
		"Which asset providers are active in the browser.",
	)).sub("Browser").choices(["filesystem", "devices", "sfz", "presets"])

	_register(Setting.new(
		"assets/samples/paths",
		"Audio/MIDI Search Paths",
		Type.PATH_ARRAY,
		["~/Music"],
		CATEGORY_ASSETS,
		"Directories to scan for audio and MIDI files.",
	)).sub("Audio & MIDI")

	_register(Setting.new(
		"assets/sfz/paths",
		"SFZ Instrument Search Paths",
		Type.PATH_ARRAY,
		["~/Music/libs/SFZ"],
		CATEGORY_ASSETS,
		"Directories to scan for SFZ instrument files.",
	)).sub("SFZ Instruments")

	_register(Setting.new(
		"presets/path",
		"Device Presets Folder",
		Type.PATH,
		default_presets_path(),
		CATEGORY_ASSETS,
		"Folder holding saved device presets (.sonpreset), one subfolder per device. Created on first save.",
	)).sub("Presets")

	_register(Setting.new(
		"assets/clap/paths",
		"CLAP Plugin Search Paths",
		Type.PATH_ARRAY,
		["~/.clap", "/usr/lib/clap", "/usr/local/lib/clap"],
		CATEGORY_ASSETS,
		"Directories scanned for .clap plugins. Entries in the CLAP_PATH environment variable are also scanned.\n\n"
		+ "Run Edit › Scan Plugins after changing this.",
	)).sub("CLAP Plugins")

	_register(Setting.new(
		"assets/vst3/paths",
		"VST3 Plugin Search Paths",
		Type.PATH_ARRAY,
		["~/.vst3", "/usr/lib/vst3", "/usr/local/lib/vst3"],
		CATEGORY_ASSETS,
		"Directories scanned for .vst3 bundles. Entries in the VST3_PATH environment variable are also scanned.\n\n"
		+ "Run Edit › Scan Plugins after changing this.",
	)).sub("VST3 Plugins")

	_register(Setting.new(
		"arranger/record_arm_follows_active_track",
		"Record Arm Follows Active Track",
		Type.BOOL,
		true,
		CATEGORY_BEHAVIOR,
		"When enabled, changing the active track record-arms that track and disarms the others.",
	)).sub("Arranger")
	_register(Setting.new(
		"arranger/record_arm_follows_midi_editor_track",
		"Record Arm Follows MIDI Editor Track Selection",
		Type.BOOL,
		true,
		CATEGORY_BEHAVIOR,
		"When enabled, selecting a track in the MIDI editor (track list, or clicking another track's notes) record-arms that track and disarms the others.",
	)).sub("Arranger")
	_register(Setting.new(
		"arranger/group_arm_without_targets",
		"Selecting a Group Without Instrument or Audio Tracks",
		Type.CHOICE,
		"Record arm the group",
		CATEGORY_BEHAVIOR,
		"What record arm does when a group with no audio or instrument track inside it (at any depth) becomes the active track. Needs Record Arm Follows Active Track.\n\n"
		+ "Record arm the group: arms the group itself.\n\n"
		+ "Record arm the first valid child: arms the first audio or instrument track inside the group (none exists here, so the group is armed).\n\n"
		+ "Record arm the last armed valid child: arms the child that was armed last (none exists here, so the group is armed).\n\n"
		+ "Record arm the group if it has a note device: arms the group when its own device chain holds an instrument or a note effect such as MIDI Send, otherwise the group is armed too (it has no valid child).",
	)).sub("Arranger").choices(["Record arm the group", "Record arm the first valid child", "Record arm the last armed valid child", "Record arm the group if it has a note device"])
	_register(Setting.new(
		"arranger/group_arm_with_targets",
		"Selecting a Group With Instrument or Audio Tracks",
		Type.CHOICE,
		"Record arm the last armed valid child",
		CATEGORY_BEHAVIOR,
		"What record arm does when a group containing an audio or instrument track (at any depth, nested groups included) becomes the active track. Needs Record Arm Follows Active Track.\n\n"
		+ "Record arm the group: arms the group itself.\n\n"
		+ "Record arm the first valid child: arms the first audio or instrument track inside the group.\n\n"
		+ "Record arm the last armed valid child: arms the child of the group that was armed most recently, or the first valid child if none was armed before.\n\n"
		+ "Record arm the group if it has a note device: arms the group when its own device chain holds an instrument or a note effect such as MIDI Send (a group with only audio effects does not count), otherwise falls back to the last armed valid child.",
	)).sub("Arranger").choices(["Record arm the group", "Record arm the first valid child", "Record arm the last armed valid child", "Record arm the group if it has a note device"])
	_register(Setting.new(
		"mixer/record_arm_follows_channel_selection",
		"Record Arm Follows Mixer Channel Selection",
		Type.BOOL,
		true,
		CATEGORY_BEHAVIOR,
		"When enabled, selecting a channel in the Mixer also record-arms its track and disarms the others. Selecting a group follows the group options under Arranger.",
	)).sub("Mixer")
	_register(Setting.new(
		"arranger/markers/rename_on_create",
		"Rename New Markers",
		Type.BOOL,
		true,
		CATEGORY_BEHAVIOR,
		"When enabled, a newly created marker opens its name for editing (after the mouse is released).",
	)).sub("Arranger")

	_register(Setting.new(
		"arranger/right_drag_erase",
		"Right-Drag Erases Clips",
		Type.BOOL,
		false,
		CATEGORY_BEHAVIOR,
		"When enabled, holding the right mouse button and dragging over clips in the arranger deletes them. "
		+ "A plain right-click still opens the clip menu.",
	)).sub("Arranger")

	_register(Setting.new(
		"arranger/unique_clips_per_track",
		"Unique Clips Per Track",
		Type.BOOL,
		false,
		CATEGORY_BEHAVIOR,
		"When enabled, pasting or moving clips onto another track gives that track its own copy of the clip. "
		+ "Instances on the same track keep sharing it. You can also do this by hand with Make Unique Per Track.",
	)).sub("Arranger")

	# --- Behavior: Devices ---
	_register(Setting.new(
		"devices/window_grouping",
		"Device Windows",
		Type.CHOICE,
		"Per channel",
		CATEGORY_BEHAVIOR,
		"Per channel: a channel's devices share one window, with a tab per device.\n\n"
		+ "Per device: every device opens in its own window. Devices inside a container always get their own window. Applies to windows opened afterwards.",
	)).sub("Devices").choices(["Per channel", "Per device"])

	# --- Behavior: Selection ---
	_register(Setting.new(
		"selection/track_follows_clip_selection",
		"Track Selection Follows Clip Selection",
		Type.BOOL,
		true,
		CATEGORY_BEHAVIOR,
		"When enabled, selecting a clip in the arranger also selects its track.",
	)).sub("Selection")
	_register(Setting.new(
		"selection/track_follows_midi_editor_track",
		"Track Selection Follows MIDI Editor Track Selection",
		Type.BOOL,
		false,
		CATEGORY_BEHAVIOR,
		"When enabled, selecting a track in the MIDI editor (track list, or clicking another track's notes) also selects that track in the arranger and mixer. Useful for quickly adjusting a track's devices via the device lane while in Track Mode.",
	)).sub("Selection")
	_register(Setting.new(
		"selection/range_select_selects_tracks",
		"Range Select Selects Tracks",
		Type.BOOL,
		false,
		CATEGORY_BEHAVIOR,
		"When enabled, a range select (Ctrl/Cmd drag in the arranger timeline or on a ruler) also selects the tracks of the clips it selects. Needs Track Selection Follows Clip Selection.",
	)).sub("Selection")
	_register(Setting.new(
		"selection/ruler_range_select_selects_clips",
		"Ruler Range Select Selects Clips",
		Type.BOOL,
		true,
		CATEGORY_BEHAVIOR,
		"When enabled, a range select made on the ruler (Ctrl/Cmd drag) also selects every clip it overlaps, on all tracks. When disabled, it only sets the time range.",
	)).sub("Selection")
	_register(Setting.new(
		"selection/ruler_range_select_snaps_to_clips",
		"Ruler Range Select Snaps to Clip Boundaries",
		Type.BOOL,
		false,
		CATEGORY_BEHAVIOR,
		"When enabled, a ruler range select grows to cover the start and end of the clips it selects. When disabled, the range stays where you dragged it.\n\n"
		+ "Only applies when Ruler Range Select Selects Clips is on.",
	)).sub("Selection")

	_register(Setting.new(
		"midi_editor/note_placement_sets_range",
		"Note Placement Sets Selection Range",
		Type.BOOL,
		false,
		CATEGORY_BEHAVIOR,
		"When enabled, creating a note (left-click in the MIDI editor) also makes a range selection covering the new note's span. When disabled, placing a note leaves any existing time range alone.",
	)).sub("MIDI Editor")

	_register(Setting.new(
		"arranger/sync_track_and_lane_height",
		"Sync Track and Automation Lane Height",
		Type.BOOL,
		true,
		CATEGORY_BEHAVIOR,
		"When enabled, a track and its automation lanes share one height in the arranger: resizing the track (or zooming vertically) resizes its lanes, and resizing a lane resizes the track and its other lanes. New lanes start at the track's height.",
	)).sub("Arranger")

	_register(Setting.new(
		"behavior/visibility_group_toggle",
		"Toggle Visibility Groups While Modifier Is Held",
		Type.BOOL,
		false,
		CATEGORY_BEHAVIOR,
		"When enabled, the visibility group hotkeys (Ctrl+1 to Ctrl+9) toggle each group individually while the hotkey's modifier (Ctrl by default, or Shift, Alt, Meta if you rebind them) is held: Ctrl+1 shows only group 1, then pressing 2 adds group 2 and pressing 2 again removes it. Releasing the modifier ends the combination. Hotkeys with no modifier always switch to one group. When disabled, each hotkey switches to that group alone.",
	)).sub("Track List")

	_register(Setting.new(
		ContextMenuPopup.AUTO_CLOSE_SETTING,
		"Auto-Close Menus",
		Type.CHOICE,
		"2 s",
		CATEGORY_BEHAVIOR,
		"How long context menus and popup menus stay open before they can close by themselves. After this time a menu closes as soon as the pointer is outside it (an open submenu, a held mouse button or a field you are typing in keeps it open). Never: menus stay open until you click elsewhere or press Escape.",
	)).choices(ContextMenuPopup.GRACE_CHOICES.keys()).sub("Menus")

	_register(Setting.new(
		"behavior/scroll_zoom_sensitivity",
		"Scroll Zoom Sensitivity",
		Type.CHOICE,
		"Normal",
		CATEGORY_BEHAVIOR,
		"Zoom speed of the Ctrl/Cmd + scroll (vertical) and Shift + scroll (horizontal) wheel zoom, shared by the arranger timeline and the MIDI editor.\n\n"
		+ "Slow keeps the previous speed, Normal is about a third faster, Fast is for quick navigation.",
	)).choices(["Slow", "Normal", "Fast"]).sub("Zoom")

	_register(Setting.new(
		"midi_editor/note_drag_modifiers",
		"Note Drag Modifiers",
		Type.CHOICE,
		MODS_ALT_AUTO,
		CATEGORY_BEHAVIOR,
		"Which key changes a note's length while you drag it. Hold the key after grabbing the note. Shift always drags without snapping.\n\n"
		+ "Alt: length and velocity: hold Alt and drag sideways to change length or up and down to change velocity. The first clear movement decides which.\n"
		+ "Ctrl: length, Alt: velocity: Ctrl drag changes length, Alt drag changes velocity.",
	)).choices([MODS_ALT_AUTO, MODS_CTRL_ALT]).sub("MIDI Editor")

	_register(Setting.new(
		"clip_editor/note_value_display",
		"Note Value Display",
		Type.CHOICE,
		"0–127",
		CATEGORY_APPEARANCE,
		"How the clip editor's value lanes and the next-note readout show velocity and release: as MIDI values (0–127) or as a percentage. Values are stored the same either way.",
	)).choices(["0–127", "Percent"]).sub("Clip Editor")

	# --- Appearance ---
	_register(Setting.new(
		"appearance/show_help_bar",
		"Show Help Bar",
		Type.BOOL,
		true,
		CATEGORY_APPEARANCE,
		"Show the hotkeys and mouse gestures for whatever the pointer is over in the bar at the bottom of the window.",
	)).sub("Editor")
	_register(Setting.new(
		"appearance/color_clips_by_track",
		"Color Clips by Track",
		Type.BOOL,
		false,
		CATEGORY_APPEARANCE,
		"Fill each arranger clip with its track color and leave the timeline background neutral, instead of tinting the whole lane.",
	)).sub("Arranger")
	_register(Setting.new(
		"appearance/colored_mixer_strips",
		"Colored Mixer Strips",
		Type.BOOL,
		false,
		CATEGORY_APPEARANCE,
		"Tint each mixer strip's background with a hint of its channel color.",
	)).sub("Mixer")
	_register_meter_settings("mixer/big_meter", "Big Meter", false)
	_register_meter_settings("mixer/compact_meter", "Compact Meter", true)
	_register(Setting.new(
		"appearance/mixer_strip_tint",
		"Mixer Strip Tint",
		Type.FLOAT,
		0.8,
		CATEGORY_APPEARANCE,
		"How strongly Colored Mixer Strips take on the channel color, from 0 (neutral) to 1 (full color saturation).",
	)).sub("Mixer").range(0.0, 1.0, 0.05)
	_register(Setting.new(
		"appearance/ui_scale",
		"UI Scale",
		Type.CHOICE,
		"Auto",
		CATEGORY_APPEARANCE,
		"Size of the whole interface, including floating device windows. Auto uses the scale your desktop reports, which is only available on Wayland; on X11 it is 100%, so pick a size here for a high-resolution display.",
	)).sub("Editor").choices(["Auto", "75%", "100%", "125%", "150%", "175%", "200%"])
	_register_theme_settings()
	_register(Setting.new(
		"appearance/automation_lane_height",
		"Automation Lane Height",
		Type.INT,
		40,
		CATEGORY_APPEARANCE,
		"Row height, in pixels, for a newly created automation lane.",
	)).sub("Arranger").range(20, 200, 1)
	_register(Setting.new(
		"appearance/automation_parameter_list",
		"Automation Parameter List",
		Type.CHOICE,
		"Hierarchical",
		CATEGORY_APPEARANCE,
		"How the automation parameter picker lists device parameters. Hierarchical keeps each top-level device in the list and opens the devices inside a device's slots (a PolySynth's FX, a Layer's slots) as submenus. Flat lists every device, slot devices included, in one list. Search covers both.",
	)).sub("Arranger").choices(["Hierarchical", "Flat"])
	_register(Setting.new(
		"appearance/grid_min_line_spacing",
		"Minimum Grid Line Spacing",
		Type.INT,
		10,
		CATEGORY_APPEARANCE,
		"Smallest gap, in pixels, between grid lines in the arranger. Beats and finer subdivisions appear only once zoomed in far enough to keep this gap. Snapping follows the finest visible line.",
	)).sub("Grid").range(4, 64, 1)
	_register(Setting.new(
		"appearance/midi_editor_min_line_spacing",
		"Minimum Grid Line Spacing (MIDI Editor)",
		Type.INT,
		16,
		CATEGORY_APPEARANCE,
		"Smallest gap, in pixels, between grid lines in the clip editor's MIDI editor, independent of the arranger's. Beats and finer subdivisions appear only once zoomed in far enough to keep this gap. Snapping follows the finest visible line.",
	)).sub("Grid").range(4, 64, 1)
	_register(Setting.new(
		"appearance/waveform_style",
		"Waveform Style",
		Type.CHOICE,
		"Peaks + RMS",
		CATEGORY_APPEARANCE,
		"Peaks: one solid shape from each moment's lowest to highest sample.\n\n"
		+ "Peaks + RMS: the average level (RMS) drawn solid inside a lighter peak shape, so loud, dense passages stand out from short transients.",
	)).sub("Waveforms").choices(["Peaks", "Peaks + RMS"])
	_register(Setting.new(
		"appearance/waveform_color_mode",
		"Waveform Color",
		Type.CHOICE,
		"Clip color",
		CATEGORY_APPEARANCE,
		"Clip color: waveforms use the clip's color.\n\n"
		+ "Spectral: each moment is tinted by its frequency content: red for bass (below 200 Hz), green for mids, blue for highs (above 2 kHz). Kicks look red, hi-hats blue.",
	)).sub("Waveforms").choices(["Clip color", "Spectral (low/mid/high)"])
	_register(Setting.new(
		"appearance/waveform_channels",
		"Waveform Channels",
		Type.CHOICE,
		"Stereo split",
		CATEGORY_APPEARANCE,
		"Stereo split: left channel on top, right channel below.\n\n"
		+ "Mono sum: one waveform combining both channels, drawn twice as tall.",
	)).sub("Waveforms").choices(["Stereo split", "Mono sum"])
	_register(Setting.new(
		"appearance/waveform_scale",
		"Waveform Scale",
		Type.CHOICE,
		"Linear",
		CATEGORY_APPEARANCE,
		"Linear: height follows the sample value, so quiet parts look small.\n\n"
		+ "Logarithmic (dB): height follows loudness from -60 dB to 0 dB, so quiet parts and tails are easy to see.",
	)).sub("Waveforms").choices(["Linear", "Logarithmic (dB)"])

	# --- Audio: output device (engine-stability-plan Phase 7). AudioConfig applies them live. ---
	_register(Setting.new(
		"audio/driver",
		"Driver",
		Type.STRING,
		"pipewire",
		CATEGORY_AUDIO,
		"How the engine talks to the sound system.\n\n"
		+ "PipeWire: the engine plays through PipeWire natively and sets the graph's quantum to the buffer size while it runs (restored on exit).\n\n"
		+ "ALSA: the engine opens an ALSA device: hardware directly, or PipeWire's ALSA bridge. Use it when PipeWire isn't running or to bypass native PipeWire.\n\n"
		+ "Changing the driver resets the output device to the system default.",
	)).sub("Output").scene("res://settings/AudioSettingControl.tscn")
	_register(Setting.new(
		"audio/output_device",
		"Output Device",
		Type.STRING,
		"",
		CATEGORY_AUDIO,
		"The audio device the engine plays through. System default follows the desktop's default output (PipeWire, when it runs).\n\n"
		+ "If the saved device is missing, the engine uses the default and keeps this setting for when the device is back.",
	)).sub("Output").scene("res://settings/AudioSettingControl.tscn")
	_register(Setting.new(
		"audio/sample_rate",
		"Sample Rate",
		Type.INT,
		48000,
		CATEGORY_AUDIO,
		"Engine sample rate in Hz. Changing it prepares every device and plugin for the new rate and reloads audio clips.",
	)).sub("Output").range(8000, 384000, 1).scene("res://settings/AudioSettingControl.tscn")
	_register(Setting.new(
		"audio/buffer_size",
		"Buffer Size",
		Type.INT,
		1024,
		CATEGORY_AUDIO,
		"Frames the engine renders per block. Smaller buffers lower latency but cost more CPU and can crackle.\n\n"
		+ "PipeWire driver: the engine sets PipeWire's quantum to this size while it runs and restores it on exit. If another application forces a different quantum, the engine follows it and says so here.\n\n"
		+ "ALSA driver: if PipeWire's quantum is larger, the engine uses a bigger buffer that holds it and says so here.",
	)).sub("Output").range(32, 2048, 1).scene("res://settings/AudioSettingControl.tscn")

	# --- Audio: performance (spec 042). AudioConfig sends it to the engine live. ---
	var thread_choices: Array = ["Auto"]
	for n in range(1, maxi(1, OS.get_processor_count()) + 1):
		thread_choices.append(str(n))
	_register(Setting.new(
		"audio/processing_threads",
		"Processing Threads",
		Type.CHOICE,
		"Auto",
		CATEGORY_AUDIO,
		"How many threads render audio, including the audio callback thread itself. Channels that are independent of each other are rendered in parallel.\n\n"
		+ "Auto picks a count from the CPU cores. 1 renders everything on the callback thread.\n\n"
		+ "Changes apply right away and do not restart the audio stream. The engine panel shows how many threads run and whether they got realtime priority.",
	)).sub("Performance").choices(thread_choices)

	# --- Audio: plugin hosting (engine-stability-plan Phase 5) ---
	_register(Setting.new(
		"plugins/hosting_mode",
		"Plugin Hosting",
		Type.CHOICE,
		"Individually",
		CATEGORY_AUDIO,
		"How CLAP plugins are grouped into plugin host processes. Plugins in one process crash together; fewer processes use less CPU.\n\n"
		+ "Individually: every plugin instance gets its own process (safest).\n"
		+ "By plug-in: all instances of one plugin share a process.\n"
		+ "By vendor: all plugins from one vendor share a process.\n"
		+ "Together: all plugins share one process.\n\n"
		+ "Individually runs plugins on separate cores; grouped modes run each group on one core.\n\n"
		+ "Changes apply right away: loaded plugins are moved and keep their state. A plugin set to \"Always host individually\" in its device menu ignores this.",
	)).sub("Plugins").choices(["Individually", "By plug-in", "By vendor", "Together"])
	_register(Setting.new(
		"plugins/embed_gui",
		"Embed Plugin Windows (Experimental)",
		Type.BOOL,
		false,
		CATEGORY_AUDIO,
		"Show CLAP plugin GUIs inside Sonara's device windows, and in the main window when a device window is attached, instead of in their own windows.\n\n"
		+ "Experimental, and only on the X11 display server. A plugin that can't be embedded still opens in its own window.",
	)).sub("Plugins").available_if(_is_x11, "Needs the X11 display server (Sonara is running on %s)." % DisplayServer.get_name())

	# --- Metronome (spec 053). Edited in the transport popup; `Metronome` sends them to the engine. ---
	_register(Setting.new(
		"metronome/enabled",
		"Metronome",
		Type.BOOL,
		false,
		CATEGORY_AUDIO,
		"Play a click on the beats while the transport is playing. Heard on the main output only; exports never contain it.",
	)).sub("Metronome")
	_register(Setting.new(
		"metronome/sound",
		"Metronome Sound",
		Type.INT,
		0,
		CATEGORY_AUDIO,
		"0 is Beep, 1 is Wood.",
	)).sub("Metronome").range(0, 1, 1)
	_register(Setting.new(
		"metronome/tune",
		"Metronome Tune (Hz)",
		Type.FLOAT,
		1000.0,
		CATEGORY_AUDIO,
		"Pitch of the strongest click.",
	)).sub("Metronome").range(200.0, 4000.0, 1.0)
	_register(Setting.new(
		"metronome/decay",
		"Metronome Decay (s)",
		Type.FLOAT,
		0.06,
		CATEGORY_AUDIO,
		"Length of each click.",
	)).sub("Metronome").range(0.02, 0.5, 0.005)
	_register(Setting.new(
		"metronome/tone",
		"Metronome Tone",
		Type.FLOAT,
		0.5,
		CATEGORY_AUDIO,
		"Attack brightness: how much click the attack has.",
	)).sub("Metronome").range(0.0, 1.0, 0.01)
	_register(Setting.new(
		"metronome/level",
		"Metronome Level (dB)",
		Type.FLOAT,
		-6.0,
		CATEGORY_AUDIO,
		"Volume of the strongest click.",
	)).sub("Metronome").range(-60.0, 6.0, 0.1)
	_register(Setting.new(
		"metronome/emphasis_volume",
		"Metronome Accent Volume (dB)",
		Type.FLOAT,
		12.0,
		CATEGORY_AUDIO,
		"How much quieter the weakest accent level is than the strongest.",
	)).sub("Metronome").range(0.0, 24.0, 0.5)
	_register(Setting.new(
		"metronome/emphasis_pitch",
		"Metronome Accent Pitch (st)",
		Type.FLOAT,
		7.0,
		CATEGORY_AUDIO,
		"How many semitones lower the weakest accent level sounds than the strongest.",
	)).sub("Metronome").range(0.0, 24.0, 1.0)

	# --- AI / OpenRouter ---
	_register(Setting.new(
		"ai/openrouter/api_key",
		"OpenRouter API Key",
		Type.SECRET,
		"",
		CATEGORY_AI,
		"API key from openrouter.ai. Stored in plaintext in ~/.config/sonara/config.json (mode 0600). The OPENROUTER_API_KEY environment variable takes precedence."
	)).sub("Connection")
	_register(Setting.new(
		"ai/openrouter/base_url",
		"OpenRouter Base URL",
		Type.STRING,
		"https://openrouter.ai/api/v1",
		CATEGORY_AI,
		"Override for proxies. Default is the official OpenRouter Chat Completions API."
	)).sub("Connection")
	_register(Setting.new(
		"ai/openrouter/model",
		"Model",
		Type.STRING,
		"anthropic/claude-sonnet-4.5",
		CATEGORY_AI,
		"OpenRouter model id, e.g. anthropic/claude-sonnet-4.5"
	)).sub("Connection")
	_register(Setting.new(
		"ai/chat/temperature",
		"Temperature",
		Type.FLOAT,
		0.7,
		CATEGORY_AI,
		"Sampling temperature for chat completions."
	)).sub("Chat").range(0.0, 2.0, 0.1)
	_register(Setting.new(
		"ai/chat/max_tokens",
		"Max Output Tokens",
		Type.INT,
		4096,
		CATEGORY_AI,
		"Cap on tokens the model may generate per request (each tool round is a separate request). Thinking tokens count toward it. Does not limit the context sent."
	)).sub("Chat").range(256, 32000, 256)
	_register(Setting.new(
		"ai/chat/max_tool_rounds",
		"Max Tool Rounds",
		Type.INT,
		64,
		CATEGORY_AI,
		"How many tool-call rounds the assistant may run in one turn before it must stop and reply."
	)).sub("Chat").range(8, 256, 8)
	_register(Setting.new(
		"ai/chat/reasoning",
		"Show Thinking",
		Type.BOOL,
		false,
		CATEGORY_AI,
		"Request model reasoning tokens and show them as a collapsible block in chat."
	)).sub("Chat")
	_register(Setting.new(
		"ai/chat/reasoning_effort",
		"Thinking Effort",
		Type.CHOICE,
		"medium",
		CATEGORY_AI,
		"How much reasoning the model should do when Show Thinking is on."
	)).sub("Chat").choices(["low", "medium", "high"])
	_register(Setting.new(
		"ai/chat/user_instructions",
		"Custom Instructions",
		Type.TEXT,
		"",
		CATEGORY_AI,
		"Extra instructions added to the assistant's system prompt via {user_instructions}."
	)).sub("Chat")
	_register(Setting.new(
		"ai/audio/voice",
		"Audio Voice",
		Type.STRING,
		"alloy",
		CATEGORY_AI,
		"Voice id for chat audio output (and later TTS)."
	)).sub("Audio")
	_register(Setting.new(
		"ai/audio/format",
		"Audio Format",
		Type.CHOICE,
		"wav",
		CATEGORY_AI,
		"Audio format for chat audio output. wav plays natively in Godot."
	)).sub("Audio").choices(["wav", "mp3"])
	_register(Setting.new(
		"ai/debug/keep_exchanges",
		"Keep Request Logs",
		Type.INT,
		200,
		CATEGORY_AI,
		"How many raw request/response JSON records to keep per conversation (next to the chat files) for the request viewer. 0 turns logging off. Each record holds the full request, so long chats use several MB."
	)).sub("Debug").range(0, 2000, 50)
	# --- AI / MCP server (spec 063) ---
	_register(Setting.new(
		"ai/mcp/enabled",
		"Enable MCP Server",
		Type.BOOL,
		false,
		CATEGORY_AI,
		"Let MCP clients on this computer (such as Claude Code) use the assistant's tools on the open project over HTTP. Only connections from this machine are accepted. Works without an OpenRouter key."
	)).sub("MCP Server").scene("res://ai/mcp/McpSettingControl.tscn")
	_register(Setting.new(
		"ai/mcp/port",
		"MCP Server Port",
		Type.INT,
		7010,
		CATEGORY_AI,
		"Port the MCP server listens on, at http://127.0.0.1:<port>/mcp."
	)).sub("MCP Server").range(1024, 65535, 1)

	_register_shortcut_settings()


## Prefix of the theme settings; UiTheme rebuilds when one of them changes.
const THEME_PREFIX := "appearance/theme/"


func _register_theme_settings() -> void:
	var d := ThemePalette.DEFAULTS
	var colors := [
		["main_color", "Main Color",
			"The color panels are derived from. Only dark colors are accepted: lighter ones are darkened to the limit, so text stays readable."],
		["accent_primary", "Primary Accent",
			"Highlights active state: pressed toggles, fader and slider fills, knob arcs and the first curve in device views."],
		["accent_secondary", "Secondary Accent",
			"The second highlight, for the second fill or curve in a control or device view."],
		["record_color", "Record Color", "The record-arm button when on."],
		["solo_color", "Solo Color", "The solo button when on."],
		["mute_color", "Mute Color", "The mute button when on."],
	]
	for c in colors:
		_register(Setting.new(THEME_PREFIX + c[0], c[1], Type.COLOR, d[c[0]], CATEGORY_APPEARANCE, c[2])).sub("Theme")
	var radius := ThemePalette.RADIUS_RANGE
	_register(Setting.new(
		THEME_PREFIX + "corner_radius",
		"Corner Radius",
		Type.INT,
		d["corner_radius"],
		CATEGORY_APPEARANCE,
		"Corner radius, in pixels, of panels, buttons and other generated styles.",
	)).sub("Theme").range(radius.x, radius.y, 1)
	var spacing := ThemePalette.SPACING_RANGE
	_register(Setting.new(
		THEME_PREFIX + "spacing",
		"Spacing",
		Type.INT,
		d["spacing"],
		CATEGORY_APPEARANCE,
		"Base spacing unit, in pixels. Sections sit two units apart, cards and wells use one unit of padding.",
	)).sub("Theme").range(spacing.x, spacing.y, 1)


static func _is_x11() -> bool:
	return DisplayServer.get_name() == "X11"


## The options a Meter with this `settings_key` reads (Meter.SETTING_*); also in its right-click menu.
func _register_meter_settings(prefix: String, label: String, fader_default: bool) -> void:
	_register(Setting.new(
		prefix + "/centered_ticks",
		label + ": Centered Scale",
		Type.BOOL,
		false,
		CATEGORY_APPEARANCE,
		"Draw the dB scale between the left and right bars instead of beside them. Also in the meter's right-click menu.",
	)).sub("Mixer")
	_register(Setting.new(
		prefix + "/show_fader",
		label + ": Show Fader",
		Type.BOOL,
		fader_default,
		CATEGORY_APPEARANCE,
		"Show a volume fader between the meter bars. Also in the meter's right-click menu.",
	)).sub("Mixer")
	_register(Setting.new(
		prefix + "/fader_handle_on_hover",
		label + ": Show Fader Handle Only on Hover",
		Type.BOOL,
		false,
		CATEGORY_APPEARANCE,
		"Hide the fader handle until the pointer is over the meter. Also in the meter's right-click menu.",
	)).sub("Mixer")


func _register(s: Setting) -> Setting:
	_settings[s.key] = s
	return s


# ---------------------------------------------------------------------------
# ACCESSORS
# ---------------------------------------------------------------------------

func get_categories() -> Array[String]:
	"""Return the ordered list of category names that have at least one registered setting."""
	var all_categories := [CATEGORY_AUDIO, CATEGORY_ASSETS, CATEGORY_BEHAVIOR, CATEGORY_APPEARANCE, CATEGORY_AI, CATEGORY_SHORTCUTS]
	var used: Dictionary = {}
	for s in _settings.values():
		used[s.category] = true
	var result: Array[String] = []
	for c in all_categories:
		if used.has(c):
			result.append(c)
	return result


func get_settings_for_category(category: String) -> Array[Setting]:
	"""All registered settings in *category*, in registration order."""
	var result: Array[Setting] = []
	for s in _settings.values():
		if s.category == category:
			result.append(s)
	return result


func get_sub_categories(category: String) -> Array[String]:
	"""Distinct sub-categories of *category*, in registration order. "" (no sub-category) sorts first, if present."""
	var order: Array[String] = []
	var seen: Dictionary = {}
	var has_unassigned := false
	for s in _settings.values():
		if s.category != category:
			continue
		if s.sub_category == "":
			has_unassigned = true
			continue
		if not seen.has(s.sub_category):
			seen[s.sub_category] = true
			order.append(s.sub_category)
	if has_unassigned:
		order.push_front("")
	return order


## Scores at or below this are not a match.
const SEARCH_MIN_SCORE := 0.5


func search(query: String) -> Array[Setting]:
	"""Settings matching *query*, best first. Empty query returns []."""
	var q := query.strip_edges()
	var result: Array[Setting] = []
	if q.is_empty():
		return result
	var scored: Array = []
	var idx := 0
	for s in _settings.values():
		var score = Utils.fuzzy_match(q, s.label)
		score = maxf(score, 0.9 * Utils.fuzzy_match(q, s.sub_category))
		score = maxf(score, 0.8 * Utils.fuzzy_match(q, s.category))
		score = maxf(score, 0.7 * Utils.fuzzy_match(q, s.description))
		score = maxf(score, 0.6 * Utils.fuzzy_match(q, s.key))
		if s.type == Type.SHORTCUT:
			score = maxf(score, _chord_match_score(q, s))
		if score >= SEARCH_MIN_SCORE:
			scored.append([score, idx, s])
		idx += 1
	scored.sort_custom(func(a, b):
		if a[0] != b[0]:
			return a[0] > b[0]
		return a[1] < b[1]
	)
	for entry in scored:
		result.append(entry[2])
	return result


func get_all_keys() -> Array[String]:
	"""Return all registered setting keys."""
	return _settings.keys()


func get_setting(key: String) -> Setting:
	"""Look up a Setting definition by key. Returns null if unknown."""
	return _settings.get(key)


func is_available(key: String) -> bool:
	"""False when *key* is registered with available_if() and its check fails here."""
	var s = _settings.get(key)
	return s != null and s.is_available()


func get_value(key: String):
	"""Read a value from config, falling back to the registered default."""
	var s = _settings.get(key)
	if s == null:
		push_warning("Settings: no registration for key '%s'" % key)
		return null
	return Sonara.get_config(key, s.default)


func set_value(key: String, value) -> void:
	"""Validate a value, write it to config, save, and emit the change signal."""
	var s = _settings.get(key)
	if s == null:
		push_warning("Settings: no registration for key '%s'" % key)
		return
	value = _coerce(s, value)
	var current = Sonara.get_config(key, s.default)
	if current == value:
		return
	Sonara.set_config(key, value)
	Sonara.save_config()
	setting_changed.emit(key, value)


func save() -> void:
	"""Persist all config values to disk. set_value already saves; kept for batch callers."""
	Sonara.save_config()


func _coerce(s: Setting, value):
	"""Convert *value* to the setting's type and clamp it to its range."""
	match s.type:
		Type.BOOL:
			return bool(value)
		Type.INT:
			var i := int(value)
			if s.max_val > s.min_val:
				i = clampi(i, int(s.min_val), int(s.max_val))
			return i
		Type.FLOAT:
			var f := float(value)
			if s.max_val > s.min_val:
				f = clampf(f, s.min_val, s.max_val)
			return f
		Type.STRING, Type.PATH, Type.SECRET, Type.TEXT:
			return str(value)
		Type.CHOICE:
			if not s.options.is_empty() and value not in s.options:
				push_warning("Settings: invalid choice '%s' for '%s'" % [value, s.key])
				return s.default
			return value
		Type.CHOICE_MULTI, Type.PATH_ARRAY:
			return (value as Array).duplicate() if value is Array else s.default.duplicate()
		Type.SHORTCUT:
			return _coerce_shortcut(s, value)
		Type.COLOR:
			return _coerce_color(s, value)
	return value


## A COLOR value is stored as an "#rrggbb" string (the config is JSON). Accepts a Color or a
## string Color can parse; anything else warns and gives the default.
func _coerce_color(s: Setting, value) -> String:
	if value is Color:
		return "#" + (value as Color).to_html(false)
	if value is String and Color.html_is_valid(value):
		return "#" + Color.html(value).to_html(false)
	push_warning("Settings: invalid colour '%s' for '%s'" % [value, s.key])
	return s.default


## 0.95 when *q* is part of one of the setting's bound chords ("ctrl+d" finds Duplicate).
func _chord_match_score(q: String, s: Setting) -> float:
	var physical: bool = HotkeyActions.get_action(s.key.trim_prefix(SHORTCUT_PREFIX)).get("physical", false)
	var ql := q.to_lower()
	var value = get_value(s.key)
	if value is Array:
		for chord in value:
			if str(chord).to_lower().contains(ql) or KeyChord.display(str(chord), physical).to_lower().contains(ql):
				return 0.95
	return 0.0


func reset_to_defaults() -> void:
	"""Reset every registered setting to its default, then save."""
	for key in _settings.keys():
		var s = _settings[key]
		var def = s.default.duplicate() if s.default is Array else s.default
		Sonara.set_config(key, def)
		setting_changed.emit(key, def)
	Sonara.save_config()


# ---------------------------------------------------------------------------
# SHORTCUTS (one setting per HotkeyActions entry; Hotkeys applies them to InputMap)
# ---------------------------------------------------------------------------

## Reset only the "shortcuts/" settings to their defaults.
func reset_shortcuts() -> void:
	for key in _settings.keys():
		var s = _settings[key]
		if s.type == Type.SHORTCUT:
			set_value(key, s.default.duplicate())


## Reset only the "appearance/theme/" settings to their defaults.
func reset_theme() -> void:
	for key in _settings.keys():
		if key.begins_with(THEME_PREFIX):
			set_value(key, _settings[key].default)


const SHORTCUT_PREFIX := "shortcuts/"
const SHORTCUT_CONTROL_SCENE := "res://settings/ShortcutControl.tscn"
## Most chords one action can have (primary + secondary).
const MAX_CHORDS := 2


func _register_shortcut_settings() -> void:
	for a in HotkeyActions.ACTIONS:
		if a.has("double_tap_of"):
			continue  # follows its parent's chord, nothing to store
		var desc: String = HotkeyActions.CONTEXT_LABELS.get(a.context, a.context)
		if a.has("description"):
			desc += ": " + a.description
		var s := Setting.new(SHORTCUT_PREFIX + a.id, a.label, Type.SHORTCUT, a.defaults.duplicate(),
				CATEGORY_SHORTCUTS, desc).sub(a.group)
		if ResourceLoader.exists(SHORTCUT_CONTROL_SCENE):
			s.scene(SHORTCUT_CONTROL_SCENE)
		_register(s)


## A SHORTCUT value is an Array of at most MAX_CHORDS distinct chord strings KeyChord can
## parse. [] (unbound) is valid and different from the default.
func _coerce_shortcut(s: Setting, value) -> Array:
	var result: Array = []
	if not value is Array:
		push_warning("Settings: '%s' expects an array of chords" % s.key)
		return s.default.duplicate()
	var physical: bool = HotkeyActions.get_action(s.key.trim_prefix(SHORTCUT_PREFIX)).get("physical", false)
	for c in value:
		var chord := str(c)
		if KeyChord.parse(chord, physical) == null:
			push_warning("Settings: dropping invalid chord '%s' for '%s'" % [chord, s.key])
		elif chord not in result and result.size() < MAX_CHORDS:
			result.append(chord)
	return result
