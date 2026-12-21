# SetKeyChangeTool.gd
# Adds or edits one key change (KeyChangeMapStateCommand, like the ruler's Key lane), or sets the
# base key at bar 1 through Editor.set_project_scale (like the lane's start-key chip). One undo step.
class_name SetKeyChangeTool extends AiTool


func get_name() -> String:
	return "set_key_change"


func get_description() -> String:
	return "Set the key from a position onward: adds a key change, or edits the one there. At bar 1 (1.1.000) it sets the project's base key. Existing notes are never moved. Undoable."


func get_parameters() -> Dictionary:
	return {
		"type": "object",
		"properties": {
			"at": {"type": "string", "description": "Bar number or bar.beat.tick, e.g. 17 or 17.1.000; 1 = the base key"},
			"root": {"type": "string", "description": "Tonic note name, e.g. C, F#, Bb. Default: the root in effect there"},
			"scale": {"type": "string", "description": "Scale id or name, e.g. major, natural_minor, dorian, harmonic_minor, minor_pentatonic, blues; none = no scale. Default: the scale in effect there"},
		},
		"required": ["at"],
	}


func execute(args: Dictionary) -> Dictionary:
	var project = require_project()
	if project is Dictionary:
		return project
	var tick_v = resolve_song_position(project, args)
	if tick_v is Dictionary:
		return tick_v
	var tick: int = tick_v
	var root_text := str(args.get("root", "")).strip_edges() if args.get("root") != null else ""
	var scale_text := str(args.get("scale", "")).strip_edges() if args.get("scale") != null else ""
	if root_text.is_empty() and scale_text.is_empty():
		return fail("Pass root, scale, or both")
	var current: MusicalScale = project.get_scale_at_tick(tick)
	var root := current.root
	if not root_text.is_empty():
		root = ListKeyChangesTool.parse_root(root_text)
		if root < 0:
			return fail("Unknown root '%s'. Use a note name C–B with # or b, e.g. F#, Bb" % root_text)
	var type_id := current.type_id
	if not scale_text.is_empty():
		type_id = ListKeyChangesTool.parse_scale(scale_text)
		if type_id.is_empty():
			return ListKeyChangesTool.unknown_scale(scale_text)
	var wanted := MusicalScale.make(root, type_id)
	var pos := ListTempoChangesTool.where(project, tick)

	if tick == 0:
		var old_base: MusicalScale = project.get_scale()
		if ListKeyChangesTool.same_key(old_base, wanted):
			return ok_text("The base key is already %s." % ListKeyChangesTool.key_name(wanted), _data(project))
		Sonara.editor.set_project_scale(wanted.root, wanted.type_id)
		return ok_text("Set the base key (from 1.1.000): %s → %s.%s" % [
			ListKeyChangesTool.key_name(old_base), ListKeyChangesTool.key_name(wanted), _later(project)], _data(project))

	var map: KeyChangeMap = project.key_change_map
	var index := map.index_at_tick(tick)
	var before := map.snapshot()
	if index >= 0:
		var c: Dictionary = map.changes[index]
		var old := MusicalScale.make(int(c.root), str(c.type_id))
		if ListKeyChangesTool.same_key(old, wanted):
			return ok_text("Key change at %s is already %s." % [pos, ListKeyChangesTool.key_name(wanted)], _data(project))
		map.update_change(int(c.id), tick, wanted.root, wanted.type_id)
		HistoryUtil.record(KeyChangeMapStateCommand.new("Change Key", map, before, map.snapshot()))
		return ok_text("Changed key change at %s: %s → %s.%s" % [
			pos, ListKeyChangesTool.key_name(old), ListKeyChangesTool.key_name(wanted), _later(project)], _data(project))

	map.add_change(tick, wanted.root, wanted.type_id)
	HistoryUtil.record(KeyChangeMapStateCommand.new("Add Key Change", map, before, map.snapshot()))
	var text := "Added key change at %s: %s" % [pos, ListKeyChangesTool.key_name(wanted)]
	if ListKeyChangesTool.same_key(current, wanted):
		text += " (the same key was already in effect there, so nothing sounds different yet)"
	else:
		text += " (was %s there)" % ListKeyChangesTool.key_name(current)
	return ok_text(text + "." + _later(project), _data(project))


func _data(project: Project) -> Dictionary:
	return {"base": ListKeyChangesTool.compact_key(project.get_scale()), "changes": ListKeyChangesTool.rows_of(project)}


## ` Keys now: …` summary appended to every result that changed something.
func _later(project: Project) -> String:
	return " Keys now: %s." % ListKeyChangesTool.summary(project)
