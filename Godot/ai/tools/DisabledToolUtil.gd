# DisabledToolUtil.gd
# How the assistant tools report disabled and hidden tracks and channels (issue 70). Disabled ones
# are silent, but their devices stay loaded; hidden ones still play. An item can be disabled through
# a parent, so the tools also name what has to be enabled.
class_name DisabledToolUtil extends RefCounted


## True when `item` (Track or Channel) is silent because it, or something it sits in, is disabled.
## A track with a mixer channel follows the channel: that is what the engine switches off.
static func is_disabled(project: Project, item: Object) -> bool:
	if project == null or item == null:
		return false
	var target := _target(item)
	if target is Channel:
		return ItemVisibility.channel_disabled(project, target)
	return ItemVisibility.track_disabled(project, target)


## The items whose own switch is off and that keep `item` silent: itself, mixer parents, and the
## folders or groups around its tracks. Empty when it isn't disabled.
static func causes(project: Project, item: Object) -> Array[Object]:
	var out: Array[Object] = []
	if not is_disabled(project, item):
		return out
	var target := _target(item)
	if target is Track:
		_add_track_causes(project, target, out)
		return out
	var c: Channel = target
	var seen := 0
	while c != null and seen < 64:
		if not c.enabled and not out.has(c):
			out.append(c)
		c = project.get_channel_by_id(c.parent_channel_id) if c.parent_channel_id >= 0 else null
		seen += 1
	# Tracks only matter when all of the channel's tracks are disabled (see ItemVisibility).
	var tracks: Array = target.routed_tracks
	if tracks.all(func(t: Track) -> bool: return ItemVisibility.track_disabled(project, t)):
		for t in tracks:
			_add_track_causes(project, t, out)
	return out


## Fields for a list row: `disabled`, `disabled_by` (parents that are off) and `hidden`, when set.
static func row_fields(project: Project, item: Object) -> Dictionary:
	var row := {}
	if project == null:
		return row
	if is_disabled(project, item):
		row["disabled"] = true
		var parents := _parent_names(project, item)
		if not parents.is_empty():
			row["disabled_by"] = parents
	var is_hidden: bool = ItemVisibility.track_hidden(project, item) if item is Track else ItemVisibility.channel_hidden(project, item)
	if is_hidden:
		row["hidden"] = true
	return row


## `include_disabled` parameter of the list tools.
const INCLUDE_PARAM := {"type": "boolean", "description": "List disabled ones in full too, instead of only their names (default false)"}


## What a list tool shows of `items` (tracks or channels): `{listed, names}`. Disabled ones go to
## `names` instead of `listed`, unless `args` has include_disabled.
static func split(project: Project, items: Array, args: Dictionary) -> Dictionary:
	var listed: Array = []
	var names := PackedStringArray()
	var include: bool = args.get("include_disabled") == true
	for item in items:
		if not include and is_disabled(project, item):
			names.append(item.name)
		else:
			listed.append(item)
	return {"listed": listed, "names": names}


## `Disabled (silent): A, B (2)`, or "" for no names.
static func names_line(names: PackedStringArray) -> String:
	return "" if names.is_empty() else "Disabled (silent): %s (%d)" % [", ".join(names), names.size()]


## A warning naming those of `tracks` that are disabled and what to enable, or "" when none are.
static func notes_warning(project: Project, tracks: Array) -> String:
	var silent := PackedStringArray()
	var to_enable := PackedStringArray()
	for t in tracks:
		if not is_disabled(project, t) or silent.has(t.name):
			continue
		silent.append(t.name)
		for cause in causes(project, t):
			if not to_enable.has(cause.name):
				to_enable.append(cause.name)
	if silent.is_empty():
		return ""
	return "Disabled, so its clips are silent: %s. To hear it, use set_mixer with enabled: true on %s." % [", ".join(silent), ", ".join(to_enable)] \
			if silent.size() == 1 else \
			"Disabled, so their clips are silent: %s. To hear them, use set_mixer with enabled: true on %s." % [", ".join(silent), ", ".join(to_enable)]


## ` (still silent: Strings is disabled)` when parents keep `item` silent, else "".
static func still_silent_note(project: Project, item: Object) -> String:
	var parents := _parent_names(project, item)
	if parents.is_empty():
		return ""
	return " (still silent: %s %s disabled)" % [", ".join(parents), "is" if parents.size() == 1 else "are"]


static func _parent_names(project: Project, item: Object) -> PackedStringArray:
	var out := PackedStringArray()
	for cause in causes(project, item):
		if cause != _target(item):
			out.append(cause.name)
	return out


## The object holding the enabled switch: a track's mixer channel, or the item itself.
static func _target(item: Object) -> Object:
	if item is Track:
		var ch: Channel = item.get_linked_channel()
		if ch:
			return ch
	return item


static func _add_track_causes(project: Project, track: Track, out: Array[Object]) -> void:
	var t := track
	var seen := 0
	while t != null and seen < 64:
		var target := _target(t)
		if not t.enabled and not out.has(target):
			out.append(target)
		t = project.get_track_by_id(t.parent_track_id) if t.parent_track_id >= 0 else null
		seen += 1
