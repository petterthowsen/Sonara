# RemoveTempoChangeTool.gd
# Removes one tempo change or clears the tempo map, as one undo step. TempoChangeToolUtil rewrites
# the hold points, so the removed change's hold point goes and a jump after it holds the tempo of
# the change before the removed one (the song's starting tempo, else the base tempo, when it was first).
class_name RemoveTempoChangeTool extends AiTool


func get_name() -> String:
	return "remove_tempo_change"


func get_description() -> String:
	return "Remove the tempo change at a position, or all tempo changes so the base tempo plays throughout. A jump after the removed change then holds the tempo of the change before it (when the first one goes, the tempo that played before it, else the base tempo; a ramp out of it becomes a jump); a ramp after it glides from that change instead. Undoable."


func get_parameters() -> Dictionary:
	return {
		"type": "object",
		"properties": {
			"at": {"type": "string", "description": "Bar number or bar.beat.tick of the tempo change (see list_tempo_changes)"},
			"all": {"type": "boolean", "description": "true: remove every tempo change"},
		},
	}


func execute(args: Dictionary) -> Dictionary:
	var project = require_project()
	if project is Dictionary:
		return project
	var map: TempoMap = project.tempo_map
	var base := ListTempoChangesTool.fmt_bpm(project.tempo)
	var model := TempoChangeToolUtil.read(map)
	if str(args.get("all", false)).to_lower() == "true":
		if map.is_empty():
			return ok_text("There are no tempo changes; the base tempo %s BPM plays throughout." % base)
		var count: int = model.changes.size()
		var before_all := map.snapshot()
		map.restore([])
		HistoryUtil.record(TempoMapStateCommand.new("Clear Tempo Automation", map, before_all, map.snapshot()))
		return ok_text("Removed all %d tempo change%s; the base tempo %s BPM plays throughout." % [count, "" if count == 1 else "s", base], {"removed": count})
	if not args.has("at"):
		return fail("Pass at (a tempo change position) or all: true")
	var tick_v = resolve_song_position(project, args)
	if tick_v is Dictionary:
		return tick_v
	var tick: int = tick_v
	var pos := ListTempoChangesTool.where(project, tick)
	var index := TempoChangeToolUtil.index_at(model, tick)
	if index < 0:
		if map.is_empty():
			return fail("No tempo change at %s: there are no tempo changes (the base tempo %s BPM plays throughout)" % [pos, base])
		var at: PackedStringArray = []
		for r in ListTempoChangesTool.rows_of(project):
			at.append("%s (%s BPM)" % [r.at, ListTempoChangesTool.fmt_bpm(r.bpm)])
		var hint := ""
		if map.index_at_tick(tick) >= 0:
			hint = " (%s is the hold point of the jump at %s; remove that change or set it to ramp: true)" % [pos, ListTempoChangesTool.where(project, tick + 1)]
		return fail("No tempo change at %s%s. Tempo changes are at: %s" % [pos, hint, ", ".join(at)])
	var before := map.snapshot()
	var bpm := float(model.changes[index].bpm)
	var notes := TempoChangeToolUtil.remove_change(model, index, project.tempo)
	TempoChangeToolUtil.write(map, model)
	HistoryUtil.record(TempoMapStateCommand.new("Delete Tempo Point", map, before, map.snapshot()))
	var text := "Removed tempo change %s %s BPM" % [pos, ListTempoChangesTool.fmt_bpm(bpm)]
	if not notes.is_empty():
		text += " (%s)" % "; ".join(notes)
	text += "."
	if map.is_empty():
		text += " No tempo changes are left; the base tempo %s BPM plays throughout." % base
	else:
		var rows := ListTempoChangesTool.rows_of(project)
		var first: Dictionary = rows[0]
		if index == 0 and str(first.into) == "jump":
			text += " %s BPM now holds from the start until %s." % [ListTempoChangesTool.fmt_bpm(first.from_bpm), first.at]
		text += " Tempo changes now: %s." % ListTempoChangesTool.summary(project)
	return ok_text(text, {"changes": ListTempoChangesTool.rows_of(project)})
