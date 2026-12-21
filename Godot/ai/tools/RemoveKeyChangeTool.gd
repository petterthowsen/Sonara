# RemoveKeyChangeTool.gd
# Removes one key change or all of them, as one undo step (KeyChangeMapStateCommand). The base
# key at bar 1 is not a key change and stays.
class_name RemoveKeyChangeTool extends AiTool


func get_name() -> String:
	return "remove_key_change"


func get_description() -> String:
	return "Remove the key change at a position, or all key changes so the base key applies throughout. The base key at bar 1 cannot be removed. Undoable."


func get_parameters() -> Dictionary:
	return {
		"type": "object",
		"properties": {
			"at": {"type": "string", "description": "Bar number or bar.beat.tick of the key change (see list_key_changes)"},
			"all": {"type": "boolean", "description": "true: remove every key change"},
		},
	}


func execute(args: Dictionary) -> Dictionary:
	var project = require_project()
	if project is Dictionary:
		return project
	var map: KeyChangeMap = project.key_change_map
	var base := ListKeyChangesTool.key_name(project.get_scale())
	if str(args.get("all", false)).to_lower() == "true":
		if map.is_empty():
			return ok_text("There are no key changes; the base key %s applies throughout." % base)
		var count := map.changes.size()
		var before_all := map.snapshot()
		map.restore([])
		HistoryUtil.record(KeyChangeMapStateCommand.new("Delete Key Changes", map, before_all, map.snapshot()))
		return ok_text("Removed all %d key changes; the base key %s applies throughout." % [count, base], {"removed": count})
	if not args.has("at"):
		return fail("Pass at (a key change position) or all: true")
	var tick_v = resolve_song_position(project, args)
	if tick_v is Dictionary:
		return tick_v
	var tick: int = tick_v
	if tick == 0:
		return fail("1.1.000 holds the base key (%s), not a key change, so it cannot be removed; change it with set_key_change at 1 (scale none for no key)" % base)
	var pos := ListTempoChangesTool.where(project, tick)
	var index := map.index_at_tick(tick)
	if index < 0:
		if map.is_empty():
			return fail("No key change at %s: there are no key changes (the base key %s applies throughout)" % [pos, base])
		var at: PackedStringArray = []
		for r in ListKeyChangesTool.rows_of(project):
			at.append("%s (%s)" % [r.at, r.key])
		return fail("No key change at %s. Key changes are at: %s" % [pos, ", ".join(at)])
	var before := map.snapshot()
	var c: Dictionary = map.changes[index]
	var removed := MusicalScale.make(int(c.root), str(c.type_id))
	map.remove_change(int(c.id))
	HistoryUtil.record(KeyChangeMapStateCommand.new("Delete Key Change", map, before, map.snapshot()))
	var now: MusicalScale = project.get_scale_at_tick(tick)
	return ok_text("Removed key change at %s (%s); %s now continues there. Keys now: %s." % [
		pos, ListKeyChangesTool.key_name(removed), ListKeyChangesTool.key_name(now), ListKeyChangesTool.summary(project)],
		{"base": ListKeyChangesTool.compact_key(project.get_scale()), "changes": ListKeyChangesTool.rows_of(project)})
