# TransportTool.gd
# transport: play, stop or move the playhead, so the assistant can cue a passage for the user to
# hear (spec 064, REQ-012). Changes no project data, so there is nothing to undo.
class_name TransportTool extends AiTool


func get_name() -> String:
	return "transport"


func get_description() -> String:
	return "Control playback: play (from start, or from the playhead), stop (the playhead stays where it is) or locate (move the playhead to start). Playing makes sound on the user's speakers, so use it when the user wants to listen; you can't hear it yourself (analyze measures the mix). play or locate with a start while already playing jumps there and carries on. Not available while a render runs. Not undoable."


func get_parameters() -> Dictionary:
	return {
		"type": "object",
		"properties": {
			"action": {"type": "string", "enum": ["play", "stop", "locate"]},
			"start": {"type": ["number", "string"], "description": "Bar number (21) or \"bar.beat.tick\" (\"21.3.000\"). Required for locate; for play the default is the playhead; not used with stop"},
		},
		"required": ["action"],
	}


func execute(args: Dictionary) -> Dictionary:
	var project = require_project()
	if project is Dictionary:
		return project
	var action := str(args.get("action", "")).strip_edges().to_lower()
	if action not in ["play", "stop", "locate"]:
		return fail("action must be play, stop or locate, got '%s'" % str(args.get("action", "")))
	var has_start: bool = args.get("start") != null
	if action == "stop" and has_start:
		return fail("stop takes no start; the playhead stays where it is. Use locate to move it")
	var ticks := 0
	if has_start or action == "locate":
		var position = resolve_song_position(project, args, "start")
		if position is Dictionary:
			return position
		ticks = position
	var editor: Editor = Sonara.editor
	# The editor's transport functions return silently during a render.
	if editor.is_rendering():
		return fail("A render is running, and playback isn't available until it finishes; try again then")

	# is_playing follows the engine's answer, which comes later: the texts say what was asked for.
	var was_playing := editor.is_playing
	if has_start:
		editor.set_playhead(ticks)
	var at := ScoreSection.where(project, editor.playhead_ticks)
	var text := ""
	match action:
		"play":
			editor.play()  # does nothing when already playing
			if not was_playing:
				text = "Started playback from %s" % at
			elif has_start:
				text = "Was already playing; jumped to %s and carrying on" % at
			else:
				text = "Already playing, now at %s" % at
		"stop":
			editor.pause()
			text = "Stopped playback; the playhead stays at %s" % at
		"locate":
			text = "Moved the playhead to %s%s" % [at, "; playback carries on from there" if was_playing else ""]
	return ok_text(text, {"playhead_ticks": editor.playhead_ticks})
