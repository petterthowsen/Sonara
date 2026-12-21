# ClipSplitActions.gd
# Splitting clip instances at a song tick (spec 059). Shared by the clip context menu's Split and
# the Split at Playhead hotkey, so both build the same commands.
class_name ClipSplitActions extends RefCounted


## True when `tick` lies strictly inside `inst` (not on an edge).
static func contains(inst: ClipInstance, tick: int) -> bool:
	return inst != null and inst.track != null and tick > inst.start_ticks and tick < inst.get_end_ticks()


## The instances a split at `tick` acts on: the `selected` instances the tick is strictly inside;
## when none qualifies, every instance on `tracks` the tick is strictly inside; else none.
static func targets(selected: Array[ClipInstance], tracks: Array[Track], tick: int) -> Array[ClipInstance]:
	var out: Array[ClipInstance] = []
	for inst in selected:
		if contains(inst, tick) and not out.has(inst):
			out.append(inst)
	if not out.is_empty():
		return out
	for track in tracks:
		if track == null:
			continue
		for inst in track.clip_instances:
			if contains(inst, tick) and not out.has(inst):
				out.append(inst)
	return out


## Split every instance of `instances` that `tick` lies strictly inside into a head ending at
## `tick` and a tail starting there. The cut edges get no fade. Applies the commands and returns
## `{cmds: Array[Command], pieces: Array[ClipInstance]}` (head then tail per split instance); the
## caller records `cmds` as one step.
static func split(instances: Array[ClipInstance], tick: int) -> Dictionary:
	var cmds: Array[Command] = []
	var pieces: Array[ClipInstance] = []
	for inst in instances:
		if not contains(inst, tick):
			continue
		var tail := ClipRangeActions.piece(inst, tick, inst.get_end_ticks())
		if inst.loop_enabled:
			tail.clip_offset = inst.wrap_content_tick(tail.clip_offset)
		var create := ClipInstanceCreateCommand.new(inst.track, inst.clip, tail.start_ticks, tail.duration_ticks, null, false, tail)
		create.do()
		cmds.append(create)
		cmds.append_array(ClipRangeActions.trim_end(inst, tick, "Split Clip"))
		pieces.append(inst)
		pieces.append(tail)
	return {"cmds": cmds, "pieces": pieces}
