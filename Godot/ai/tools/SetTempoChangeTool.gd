# SetTempoChangeTool.gd
# Adds or edits one tempo change on the tempo map, as one undo step (TempoMapStateCommand, like the
# tempo lane). The map always ramps linearly between points; a jump is a hold point one tick
# before the change carrying the previous change's tempo. TempoChangeToolUtil rewrites every hold
# point from the edited changes, so a change after this one keeps holding the right tempo.
class_name SetTempoChangeTool extends AiTool


func get_name() -> String:
	return "set_tempo_change"


func get_description() -> String:
	return "Add a tempo change at a position, or change the BPM or shape of the one there. By default a new change jumps (the previous change's tempo holds until one tick before); ramp: true glides linearly from the previous change instead, ramp: false turns a ramp into a jump. Changes after it follow: a jump after it holds its new tempo, a ramp after it starts from it. Undoable."


func get_parameters() -> Dictionary:
	return {
		"type": "object",
		"properties": {
			"at": {"type": "string", "description": "Bar number or bar.beat.tick, e.g. 17 or 17.1.000"},
			"bpm": {"type": "number", "description": "Tempo from here on, 20–999"},
			"ramp": {"type": "boolean", "description": "true: glide from the previous tempo change (or the song start) into this one. false: jump here. Default: jump for a new change; an existing change keeps its shape"},
		},
		"required": ["at", "bpm"],
	}


func execute(args: Dictionary) -> Dictionary:
	var project = require_project()
	if project is Dictionary:
		return project
	var tick_v = resolve_song_position(project, args)
	if tick_v is Dictionary:
		return tick_v
	var tick: int = tick_v
	var raw = args.get("bpm")
	if raw == null or not (raw is float or raw is int or str(raw).is_valid_float()):
		return fail("bpm is required (a number, 20–999)")
	var bpm := float(raw)
	if bpm < TempoMap.MIN_BPM or bpm > TempoMap.MAX_BPM:
		return fail("bpm must be between 20 and 999, got %s" % ListTempoChangesTool.fmt_bpm(bpm))
	var mode := "keep"
	var raw_ramp = args.get("ramp")
	if raw_ramp != null:
		var r := str(raw_ramp).strip_edges().to_lower()
		if r not in ["true", "false"]:
			return fail("ramp must be true or false")
		mode = "ramp" if r == "true" else "jump"

	var map: TempoMap = project.tempo_map
	var pos := ListTempoChangesTool.where(project, tick)
	var was_empty := map.is_empty()
	var model := TempoChangeToolUtil.read(map)
	var existing := TempoChangeToolUtil.index_at(model, tick)
	var old_bpm: float = float(model.changes[existing].bpm) if existing >= 0 else 0.0
	var old_into := ""
	if existing >= 0:
		old_into = str(TempoChangeToolUtil.rows_of(project, model)[existing].into)
	var before := map.snapshot()
	var notes := TempoChangeToolUtil.set_change(model, tick, bpm, mode,
		map.get_bpm_at_tick(0.0, project.tempo), map.get_bpm_at_tick(float(tick - 1), project.tempo))
	TempoChangeToolUtil.write(map, model)

	var after := map.snapshot()
	if after == before:
		return ok_text("Tempo change at %s is already %s BPM." % [pos, ListTempoChangesTool.fmt_bpm(bpm)],
			{"changes": ListTempoChangesTool.rows_of(project)})
	var label := "Add Tempo Point" if existing < 0 else "Edit Tempo Point"
	HistoryUtil.record(TempoMapStateCommand.new(label, map, before, after))

	var rows := ListTempoChangesTool.rows_of(project)
	var new_into := ""
	for r in rows:
		if int(r.tick) == tick:
			new_into = str(r.into)
			var shape := TempoChangeToolUtil.describe_shape(project, r)
			if not shape.is_empty():
				notes.insert(0, shape)
	var text: String
	if existing < 0:
		text = "Added tempo change %s %s BPM" % [pos, ListTempoChangesTool.fmt_bpm(bpm)]
	else:
		var what: PackedStringArray = []
		if not is_equal_approx(old_bpm, bpm):
			what.append("%s → %s BPM" % [ListTempoChangesTool.fmt_bpm(old_bpm), ListTempoChangesTool.fmt_bpm(bpm)])
		if new_into != old_into:
			what.append("%s → %s" % [old_into, new_into])
		if what.is_empty():
			what.append("%s BPM" % ListTempoChangesTool.fmt_bpm(bpm))
		text = "Changed tempo change at %s: %s" % [pos, ", ".join(what)]
	if not notes.is_empty():
		text += " (%s)" % "; ".join(notes)
	text += "."
	if was_empty:
		text += " The base tempo %s BPM is not used while tempo changes exist." % ListTempoChangesTool.fmt_bpm(project.tempo)
	text += " Tempo changes now: %s." % ListTempoChangesTool.summary(project)
	return ok_text(text, {"changes": rows})
