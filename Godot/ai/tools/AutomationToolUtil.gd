# AutomationToolUtil.gd
# Shared by the automation lane tools: resolve a `track` + `param` (+ `path`) to an AutomationTarget,
# build a lane, and describe lanes in real units.
class_name AutomationToolUtil extends RefCounted


## Parameter-argument schema fragment shared by the automation tools.
static func target_properties() -> Dictionary:
	return {
		"track": {"type": "string", "description": "Track name"},
		"param": {
			"type": "string",
			"description": "\"Volume\", \"Pan\", \"Send <bus name>\", \"CC <0-119>\", or a device parameter name (then pass path)",
		},
		"path": {
			"type": "string",
			"description": "Device path (as in get_device), required for a device parameter. The device must be on the track's own channel",
		},
	}


## The track's own mixer channel, or a fail dict (a plain folder has none, so no lanes).
static func linked_channel(track: Track) -> Variant:
	var ch := track.get_linked_channel()
	if ch == null:
		return AiTool.fail("\"%s\" has no mixer channel, so it can't have automation lanes" % track.name)
	return ch


## Resolve `param` (and `path` for a device parameter) on `track` to an `AutomationTarget`, or a
## fail dict (check `is Dictionary`).
static func resolve_target(project: Project, track: Track, args: Dictionary) -> Variant:
	var channel_v = linked_channel(track)
	if channel_v is Dictionary:
		return channel_v
	var channel: Channel = channel_v
	var param_name := str(args.get("param", "")).strip_edges()
	if param_name.is_empty():
		return AiTool.fail("param is required")
	var path := str(args.get("path", "")).strip_edges()
	if path.is_empty():
		return _channel_target(project, channel, param_name)
	return _device_target(project, track, channel, args, param_name)


static func _channel_target(project: Project, channel: Channel, param_name: String) -> Variant:
	var key := NameStyle.key(param_name)
	if key == "volume":
		return AutomationTarget.channel_volume()
	if key == "pan":
		return AutomationTarget.channel_pan()
	if key.begins_with("cc"):
		var num := key.substr(2).strip_edges()
		if num.is_valid_int():
			var n := num.to_int()
			if n < 0 or n > Midi.CC_LANE_MAX:
				return AiTool.fail("CC must be 0-%d (got %d)" % [Midi.CC_LANE_MAX, n])
			return AutomationTarget.midi_cc(n)
	if key.begins_with("send"):
		var want := NameStyle.key(key.substr(4).lstrip(" :").strip_edges())
		if not want.is_empty():
			var names: PackedStringArray = []
			for i in range(channel.send_channels.size()):
				var target_ch := project.get_channel_by_id(channel.send_channels[i].target_channel_id)
				if target_ch == null:
					continue
				names.append(target_ch.name)
				if NameStyle.key(target_ch.name) == want:
					return AutomationTarget.send_amount(i)
			if names.is_empty():
				return AiTool.fail("\"%s\" has no sends. Add one with add_send first" % channel.name)
			return AiTool.fail("\"%s\" has no send to '%s'. Its sends: %s" % [channel.name, key.substr(4).lstrip(" :").strip_edges(), ", ".join(names)])
	return AiTool.fail("Unknown param '%s'. Use Volume, Pan, Send <bus>, CC <0-119>, or pass path for a device parameter" % param_name)


static func _device_target(project: Project, track: Track, channel: Channel, args: Dictionary, param_name: String) -> Variant:
	var inst_v = AiTool.resolve_device(project, {"path": args.path})
	if inst_v is Dictionary:
		return inst_v
	var inst: DeviceInstance = inst_v
	if inst.get_channel() != channel:
		return AiTool.fail("Device \"%s\" is not on %s's own channel (\"%s\"). Lanes drive the track's own channel" % [inst.name, track.name, channel.name])
	var param := DeviceToolUtil.match_param(inst.get_parameters(), param_name)
	if param == null:
		return AiTool.fail("No parameter '%s' on %s. Use get_device to list parameters" % [param_name, inst.name])
	if inst.is_controller_parameter(param):
		return AiTool.fail("\"%s\" is a MIDI controller; use param \"CC %d\" without path" % [param.name, param.id])
	if not param.is_automation_safe:
		return AiTool.fail("\"%s\" on %s can't be automated" % [param.name, inst.name])
	var indices := device_index_path(inst)
	if indices.is_empty():
		return AiTool.fail("Could not locate %s on its channel" % inst.name)
	var target := AutomationTarget.device_param(indices, param.id)
	if target.resolve(channel) != inst:
		return AiTool.fail("Could not address %s for automation" % inst.name)
	return target


## Indices from the channel root down to `inst` (each an index into `channel.devices` or the
## parent's `children`), as `AutomationTarget.device_path` wants. Empty when it can't be found.
static func device_index_path(inst: DeviceInstance) -> Array:
	var out: Array = []
	var current: DeviceInstance = inst
	while current != null:
		var parent := current.get_parent_device()
		var host: Array = parent.children if parent else (current.get_channel().devices if current.get_channel() else [])
		var idx := host.find(current)
		if idx < 0:
			return []
		out.push_front(idx)
		current = parent
	return out


## A lane unique within `track`. Ids are per-track because that is the OSC addressing scope.
static func unique_lane_id(track: Track) -> String:
	var used: Dictionary = {}
	for lane in track.automation_lanes:
		used[lane.id] = true
	var n := track.automation_lanes.size()
	while used.has("lane%d" % n):
		n += 1
	return "lane%d" % n


## A new, unattached lane for `target` with a fresh id and the configured height.
static func new_lane(track: Track, target: AutomationTarget) -> AutomationLane:
	var lane := AutomationLane.new(unique_lane_id(track), target)
	lane.height = track.height if Settings.get_value("arranger/sync_track_and_lane_height") \
		else Settings.get_value("appearance/automation_lane_height")
	return lane


## `{param, points, bypassed?, values | range}` for one lane, in real units, as
## `write_automation` takes them. `values` items are `[position, value]`, plus `"step"` for a hold.
static func describe_lane(track: Track, lane: AutomationLane) -> Dictionary:
	var channel := track.get_linked_channel()
	var project := track.get_project_ref()
	var row := {"param": lane.target.display_name(channel), "points": lane.points.size()}
	if lane.bypassed:
		row["bypassed"] = true
	if project == null or lane.points.is_empty():
		return row
	if lane.points.size() <= 16:
		var values: Array = []
		for p in lane.points:
			var item := [ScoreSection.where(project, p.tick), format_value(lane.target, channel, p.value)]
			if p.curve == AutomationPoint.CurveType.STEP:
				item.append("step")
			values.append(item)
		row["values"] = values
	else:
		row["range"] = [ScoreSection.where(project, lane.points[0].tick), ScoreSection.where(project, lane.points[-1].tick)]
	return row



# --- Values -----------------------------------------------------------------------------------

## A listed value reads back to the same point when it lands this close (normalized).
const VALUE_TOLERANCE := 0.00001


## A tool value for `target` as `{normalized}`, or `{error}`. Takes real units (dB clamped to
## -60..12, pan -1..1, CC 0..127, a device parameter as in `set_device_params`) and the text
## `format_value` prints, such as `-6.0 dB`, `L20` or `1.50 s`.
static func to_normalized(target: AutomationTarget, channel: Channel, value: Variant) -> Dictionary:
	var text := str(value).strip_edges()
	var is_number := value is float or value is int or (value is String and text.is_valid_float())
	var number := text.to_float() if value is String else (float(value) if is_number else 0.0)
	match target.kind:
		AutomationTarget.Kind.CHANNEL_VOLUME, AutomationTarget.Kind.SEND_AMOUNT:
			if is_number:
				return {"normalized": AutomationTarget.db_to_normalized(number)}
			var n := target.parse_edit_text(channel, text)
			return {"error": "'%s' is not a dB value" % text} if is_nan(n) else {"normalized": n}
		AutomationTarget.Kind.CHANNEL_PAN:
			if not is_number:
				# `C`, or a side and percent. A bare number is -1..1, not the percent the value editor takes.
				var side := text.to_upper().left(1)
				var percent := text.substr(1).strip_edges()
				if text.to_upper() == "C":
					number = 0.0
				elif side in ["L", "R"] and percent.is_valid_float() and percent.to_float() >= 0.0:
					number = percent.to_float() / (-100.0 if side == "L" else 100.0)
				else:
					return {"error": "'%s' is not a pan position (-1 to 1)" % text}
			if absf(number) > 1.0:
				return {"error": "pan must be -1 to 1 (got %s)" % text}
			return {"normalized": AutomationTarget.pan_to_normalized(number)}
		AutomationTarget.Kind.MIDI_CC:
			if not is_number or number < 0.0 or number > 127.0:
				return {"error": "CC values are 0 to 127 (got %s)" % text}
			return {"normalized": number / 127.0}
		AutomationTarget.Kind.DEVICE_PARAM:
			var param := _device_param(target, channel)
			if param == null:
				return {"error": "the device parameter no longer exists"}
			var parsed := DeviceToolUtil.parse_param_value(param, value)
			if parsed.ok:
				return {"normalized": float(parsed.normalized)}
			# Text with a unit. A `display_curve` maps the value to other numbers than the
			# parameter's own, so its text can't be read back.
			if value is String and param.param_type == "float":
				var real := param.parse_edit_text(text) if param.display_curve.is_empty() else NAN
				if not is_nan(real):
					return {"normalized": param.value_to_normalized(real)}
				return {"error": "'%s' is not a value of %s (%s to %s, as in get_device)" % [text, param.name, param.min_value, param.max_value]}
			return {"error": str(parsed.error)}
	return {"error": "this parameter can't be written"}


## `normalized` in real units as `to_normalized` reads it: the control's own text where that is
## exact enough, else the plain number with the decimals it needs (always for CC, 0..127).
static func format_value(target: AutomationTarget, channel: Channel, normalized: float) -> String:
	var text := target.format_value(channel, normalized)
	var real: float
	var suffix := ""
	match target.kind:
		AutomationTarget.Kind.CHANNEL_VOLUME, AutomationTarget.Kind.SEND_AMOUNT:
			real = AutomationTarget.normalized_to_db(normalized)
			suffix = " dB"
		AutomationTarget.Kind.CHANNEL_PAN:
			real = AutomationTarget.normalized_to_pan(normalized)
		AutomationTarget.Kind.MIDI_CC:
			real = normalized * 127.0
			text = str(roundi(real))
		AutomationTarget.Kind.DEVICE_PARAM:
			var param := _device_param(target, channel)
			if param == null or param.param_type != "float":
				return text
			real = param.normalized_to_value(normalized)
		_:
			return text
	var decimals := 2
	while not _reads_as(target, channel, text, normalized) and decimals <= 8:
		text = String.num(real, decimals) + suffix
		decimals += 1
	return text


static func _reads_as(target: AutomationTarget, channel: Channel, text: String, normalized: float) -> bool:
	var back := to_normalized(target, channel, text)
	return back.has("normalized") and absf(back.normalized - normalized) <= VALUE_TOLERANCE


static func _device_param(target: AutomationTarget, channel: Channel) -> DeviceParameter:
	var inst: DeviceInstance = target.resolve(channel)
	return inst.get_parameter(target.param_id) if inst else null
