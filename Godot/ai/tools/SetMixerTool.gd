# SetMixerTool.gd
# Volume, pan, mute and solo of one mixer channel, or of several as one undo step (`changes`).
class_name SetMixerTool extends AiTool


func get_name() -> String:
	return "set_mixer"


func get_description() -> String:
	return "Set mixer volume_db (-60 to 12), pan mode and pan values, mute, and/or solo on a channel, or on several at once with changes (one undo step; if any entry is invalid, nothing changes). Pan values must fit the mode: pan (balance, combined, mono), pan_width (combined), pan_left/pan_right (dual)."


func get_parameters() -> Dictionary:
	var props := _channel_properties()
	props["changes"] = {
		"type": "array",
		"description": "Several channels in one call, instead of channel and the other fields: one object per channel with the same fields. Example: [{\"channel\": \"Bass\", \"volume_db\": -8}, {\"channel\": \"Lead\", \"volume_db\": -11, \"pan\": 0.2}]",
		"items": {"type": "object", "properties": _channel_properties(), "required": ["channel"]},
	}
	return {"type": "object", "properties": props}


## The fields that change one channel, for the single form and for each entry of `changes`.
static func _channel_properties() -> Dictionary:
	return {
		"channel": {"type": "string", "description": "Mixer channel name"},
		"volume_db": {"type": "number", "description": "Fader level in dB"},
		"pan_mode": {"type": "string", "enum": ["balance", "combined", "dual", "mono"], "description": "Pan mode. Switching keeps the current placement where possible"},
		"pan": {"type": "number", "description": "Pan position -1 (L) to 1 (R). Balance, combined and mono only"},
		"pan_width": {"type": "number", "description": "Stereo width -1 to 1 (negative swaps sides). Combined only"},
		"pan_left": {"type": "number", "description": "Left channel position -1 to 1. Dual only"},
		"pan_right": {"type": "number", "description": "Right channel position -1 to 1. Dual only"},
		"mute": {"type": "boolean"},
		"solo": {"type": "boolean"},
	}


func execute(args: Dictionary) -> Dictionary:
	var project = require_project()
	if project is Dictionary:
		return project
	if args.get("changes") != null:
		return _execute_batch(project, args)
	var plan := _plan_channel(project, args)
	if plan.has("error"):
		return fail(plan.error)
	HistoryUtil.execute_many("Set Mixer", plan.cmds)
	return ok_text(_summary(plan), compact_channel(project, plan.channel))


## Every entry of `changes` as one undo step, or all their errors and no change.
func _execute_batch(project: Project, args: Dictionary) -> Dictionary:
	for key in _channel_properties():
		if args.has(key):
			return fail("Pass either changes or channel with its fields, not both (got changes and %s). Nothing was changed." % key)
	if not args.changes is Array or args.changes.is_empty():
		return fail("changes must be a list of objects, each with a channel and the fields to set. Nothing was changed.")
	var errors: PackedStringArray = []
	var plans: Array[Dictionary] = []
	var seen: Dictionary = {}  # Channel -> entry number
	for i in args.changes.size():
		var entry = args.changes[i]
		var label := "change %d" % (i + 1)
		if entry is Dictionary and entry.has("channel"):
			label += " (%s)" % str(entry.channel)
		var plan := _plan_entry(project, entry)
		if plan.has("error"):
			errors.append("%s: %s" % [label, plan.error])
		if not plan.has("channel"):
			continue
		# Each command stores the value before the call, so two on one channel wouldn't undo right.
		if seen.has(plan.channel):
			errors.append("%s: the same channel as change %d; put its fields in one entry" % [label, seen[plan.channel]])
			continue
		seen[plan.channel] = i + 1
		plans.append(plan)
	if not errors.is_empty():
		return fail("%s. Nothing was changed." % "; ".join(errors))

	var cmds: Array[Command] = []
	for plan in plans:
		cmds.append_array(plan.cmds)
	HistoryUtil.execute_many("Set Mixer", cmds)
	var lines: PackedStringArray = []
	var rows: Array = []
	for plan in plans:
		lines.append(_summary(plan))
		rows.append(compact_channel(project, plan.channel))
	return ok_text("\n".join(lines), {"channels": rows})


## _plan_channel() for an entry of `changes`, refusing fields and values it can't use: one that was
## silently skipped would be hard to notice among several channels.
static func _plan_entry(project: Project, entry: Variant) -> Dictionary:
	if not entry is Dictionary:
		return {"error": "must be an object with a channel and the fields to set"}
	var props := _channel_properties()
	for key in entry:
		if not props.has(key):
			return {"error": "unknown field %s; use %s" % [key, ", ".join(props.keys())]}
		var value = entry[key]
		match props[key].type:
			"number":
				if not (value is float or value is int or (value is String and value.is_valid_float())):
					return {"error": "%s must be a number, got '%s'" % [key, str(value)]}
			"boolean":
				if not value is bool:
					return {"error": "%s must be true or false, got '%s'" % [key, str(value)]}
	return _plan_channel(project, entry)


## What `args` asks of one channel, with nothing applied yet: `{channel, cmds, changes}`, where
## `changes` describes each command. A refusal has `error` (and `channel` when it was found).
static func _plan_channel(project: Project, args: Dictionary) -> Dictionary:
	var channel = resolve_channel(project, args)
	if channel is Dictionary:
		return {"error": channel.error}
	var cmds: Array[Command] = []
	var changes: Array[String] = []
	if args.has("volume_db"):
		var vol := clampf(float(args.volume_db), -60.0, 12.0)
		if vol != channel.volume:
			cmds.append(PropertyCommand.new("Set Volume", channel, "set_volume", channel.volume, vol))
			changes.append("volume %s dB" % str(snappedf(vol, 0.01)))
	var pan_result := _pan_command(channel, args)
	if pan_result.has("error"):
		return {"channel": channel, "error": pan_result.error}
	if pan_result.has("cmd"):
		cmds.append(pan_result.cmd)
		changes.append(pan_result.change)
	if args.has("mute"):
		var mute := bool(args.mute)
		if mute != channel.mute:
			cmds.append(PropertyCommand.new("Set Mute", channel, "set_mute", channel.mute, mute))
			changes.append("mute" if mute else "unmute")
	if args.has("solo"):
		var solo := bool(args.solo)
		if solo != channel.solo:
			cmds.append(PropertyCommand.new("Set Solo", channel, "set_solo", channel.solo, solo))
			changes.append("solo" if solo else "unsolo")
	return {"channel": channel, "cmds": cmds, "changes": changes}


## `Lead: volume -12 dB, mute`, or `Lead: no change`.
static func _summary(plan: Dictionary) -> String:
	return "%s: %s" % [plan.channel.name, ", ".join(plan.changes) if not plan.changes.is_empty() else "no change"]


## Validates the pan arguments against the target mode and builds one `set_pan_state` command.
## Returns {} (nothing to do), {error} (refused, nothing changed) or {cmd, change}.
static func _pan_command(channel: Channel, args: Dictionary) -> Dictionary:
	var mode: int = channel.pan_mode
	if args.has("pan_mode"):
		var key := "STEREO_" + str(args.pan_mode).to_upper() if str(args.pan_mode).to_lower() != "mono" else "MONO"
		if not Channel.PanMode.has(key):
			return {"error": "Unknown pan_mode \"%s\". Use balance, combined, dual or mono." % args.pan_mode}
		mode = Channel.PanMode[key]
	var uses_position := mode != Channel.PanMode.STEREO_DUAL
	var mode_name: String = Channel.PanMode.keys()[mode].trim_prefix("STEREO_").to_lower()
	for key in ["pan", "pan_width", "pan_left", "pan_right"]:
		if not args.has(key):
			continue
		var fits: bool
		match key:
			"pan": fits = uses_position
			"pan_width": fits = mode == Channel.PanMode.STEREO_COMBINED
			_: fits = mode == Channel.PanMode.STEREO_DUAL
		if not fits:
			return {"error": "%s does not apply in %s pan mode; pass pan_mode to switch first." % [key, mode_name]}
	var before := channel.get_pan_state()
	var state := before.duplicate()
	if mode != channel.pan_mode:
		state = Channel.convert_pan_state(before, mode as Channel.PanMode)
	if args.has("pan"):
		state["pan"] = clampf(float(args.pan), -1.0, 1.0)
	if args.has("pan_width"):
		state["width"] = clampf(float(args.pan_width), -1.0, 1.0)
	if args.has("pan_left"):
		state["left"] = clampf(float(args.pan_left), -1.0, 1.0)
	if args.has("pan_right"):
		state["right"] = clampf(float(args.pan_right), -1.0, 1.0)
	if state == before:
		return {}
	var cmd := PropertyCommand.new("Set Pan", channel, "set_pan_state", before, state)
	var probe := Channel.new(0)
	probe.set_pan_state(state)
	return {"cmd": cmd, "change": "pan " + AiTool.describe_pan(probe)}
