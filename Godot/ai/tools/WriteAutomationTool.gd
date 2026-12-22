# WriteAutomationTool.gd
# Write automation points for one parameter over a time range, in real units, as one undo step.
class_name WriteAutomationTool extends AiTool


func get_name() -> String:
	return "write_automation"


func get_description() -> String:
	return "Write automation for one parameter on a track over a time range, replacing whatever was there in that range and keeping the points outside it. Creates the lane if needed. Points ramp linearly to the next one, or hold with \"step\". To only remove a range, pass points: [] with clear. If any point is invalid, nothing changes. Undoable as one step."


func get_parameters() -> Dictionary:
	var props := AutomationToolUtil.target_properties()
	props["points"] = {
		"type": "array",
		"description": "Each point is [position, value] or [position, value, \"step\"]. position: a bar number (5) or a \"bar.beat.tick\" string (\"5.3\", \"5.3.480\"). value: dB for Volume and Send (-60 to 12), -1 to 1 for Pan, 0 to 127 for CC, else the device parameter's real value, bool or enum label (as in set_device_params). \"step\" holds the value until the next point instead of ramping. Values as listed by list_automation also work. Example: [[1, -60], [5, 0]]",
		"items": {"type": "array", "items": {"type": ["number", "string", "boolean"]}},
	}
	props["clear"] = {
		"type": "object",
		"description": "Range to empty before writing (end exclusive). Default: from the first to the last point, both included",
		"properties": {
			"start": {"type": ["number", "string"], "description": "Bar number or \"bar.beat.tick\""},
			"end": {"type": ["number", "string"], "description": "Bar number or \"bar.beat.tick\", exclusive"},
		},
		"required": ["start", "end"],
	}
	return {
		"type": "object",
		"properties": props,
		"required": ["track", "param", "points"],
	}


func execute(args: Dictionary) -> Dictionary:
	var project = require_project()
	if project is Dictionary:
		return project
	var track = resolve_track(project, args)
	if track is Dictionary:
		return track
	var target = AutomationToolUtil.resolve_target(project, track, args)
	if target is Dictionary:
		return target
	var channel: Channel = track.get_linked_channel()
	var raw = args.get("points")
	if not raw is Array:
		return fail("points must be an array of [position, value] items. Nothing was changed.")
	var clear = args.get("clear")
	if raw.is_empty() and clear == null:
		return fail("points is empty. Pass clear {start, end} to remove a range. Nothing was changed.")

	# Every problem at once, so one retry can fix them all.
	var errors: PackedStringArray = []
	var by_tick: Dictionary = {}  # tick -> spec; a repeated position keeps the last one
	for i in raw.size():
		_parse_point(project, target, channel, raw[i], i + 1, by_tick, errors)
	var span := _parse_clear(project, clear, errors)
	if not errors.is_empty():
		return fail("%s. Nothing was changed." % "; ".join(errors))

	var ticks: Array = by_tick.keys()
	ticks.sort()
	var specs: Array = []
	for tick in ticks:
		specs.append(by_tick[tick])
	if span.is_empty():
		span = {"start": ticks[0], "end": ticks[-1] + 1}

	var label: String = target.display_name(channel)
	var lane: AutomationLane = track.get_automation_lane_for(target)
	var is_new := lane == null
	if is_new:
		if specs.is_empty():
			return fail("%s has no %s lane, so there is nothing to clear. Nothing was changed." % [track.name, label])
		lane = AutomationToolUtil.new_lane(track, target)
	var replaced: Array = []
	for p in lane.points:
		# A written point also replaces one on its own tick when it lies outside `clear`.
		if (p.tick >= span.start and p.tick < span.end) or by_tick.has(p.tick):
			replaced.append(p)
	if specs.is_empty() and replaced.is_empty():
		return ok_text("%s %s: no points in that range; nothing changed" % [track.name, label], AutomationToolUtil.describe_lane(track, lane))

	HistoryUtil.execute_many("Write Automation",
		AutomationActions.write_points_commands(track, lane, specs, replaced, is_new, "Write Automation"))
	lane.set_visible(true)
	track.automation_expanded = true
	return ok_text(_summary(project, track, lane, label, specs, replaced.size(), is_new),
		AutomationToolUtil.describe_lane(track, lane))


## Parse one `[position, value, "step"?]` item into `by_tick`, or append its problems to `errors`.
func _parse_point(project: Project, target: AutomationTarget, channel: Channel, item: Variant, number: int,
		by_tick: Dictionary, errors: PackedStringArray) -> void:
	var name := "point %d" % number
	if not item is Array or item.size() < 2 or item.size() > 3:
		errors.append("%s: must be [position, value] or [position, value, \"step\"]" % name)
		return
	var before := errors.size()
	var tick = resolve_song_position(project, {name: item[0]}, name)
	if tick is Dictionary:
		errors.append(str(tick.error))
	var parsed := AutomationToolUtil.to_normalized(target, channel, item[1])
	if parsed.has("error"):
		errors.append("%s: %s" % [name, parsed.error])
	var curve := AutomationPoint.CurveType.LINEAR
	if item.size() == 3:
		if item[2] is String and item[2].strip_edges().to_lower() == "step":
			curve = AutomationPoint.CurveType.STEP
		else:
			errors.append("%s: the third element can only be \"step\" (got '%s')" % [name, str(item[2])])
	if errors.size() == before:
		by_tick[tick] = {"tick": tick, "value": parsed.normalized, "curve": curve, "tension": 0.0}


## `clear` as `{start, end}` ticks (end exclusive); empty when it isn't given or is invalid.
func _parse_clear(project: Project, clear: Variant, errors: PackedStringArray) -> Dictionary:
	if clear == null:
		return {}
	if not clear is Dictionary:
		errors.append("clear must be {start, end}")
		return {}
	var out := {}
	for key in ["start", "end"]:
		var label := "clear.%s" % key
		var tick = resolve_song_position(project, {label: clear.get(key)}, label)
		if tick is Dictionary:
			errors.append(str(tick.error))
		else:
			out[key] = tick
	if out.size() < 2:
		return {}
	if out.end <= out.start:
		errors.append("clear.end must be after clear.start")
		return {}
	return out


## `Lead Volume: wrote 2 points 1.1.000 → 5.1.000 (-60.0 dB → 0.0 dB), replaced 3`
func _summary(project: Project, track: Track, lane: AutomationLane, label: String, specs: Array,
		replaced: int, is_new: bool) -> String:
	var channel := track.get_linked_channel()
	var text := "%s %s: " % [track.name, label]
	if specs.is_empty():
		text += "removed %d point%s" % [replaced, "" if replaced == 1 else "s"]
		if lane.points.is_empty():
			text += "; the lane is now empty and drives nothing"
	else:
		var value := func(spec: Dictionary) -> String:
			return AutomationToolUtil.format_value(lane.target, channel, spec.value)
		var at: String = ScoreSection.where(project, specs[0].tick)
		var values: String = value.call(specs[0])
		if specs.size() > 1:
			at += " → %s" % ScoreSection.where(project, specs[-1].tick)
			values += " → %s" % value.call(specs[-1])
		text += "wrote %d point%s %s (%s)" % [specs.size(), "" if specs.size() == 1 else "s", at, values]
		if is_new:
			text += " on a new lane"
		elif replaced > 0:
			text += ", replaced %d" % replaced
	if lane.bypassed:
		text += ". The lane is bypassed, so it isn't heard"
	return text
