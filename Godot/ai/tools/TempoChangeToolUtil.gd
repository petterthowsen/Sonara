# TempoChangeToolUtil.gd
# Shared by the tempo change tools: reads the tempo map as tempo changes and writes them back.
#
# The map only ramps linearly between points, so a jump at P is stored as two points: a hold point
# one tick before P carrying the tempo of the change before it, then the change at P. Hold points
# are derived data. The tools never edit them directly: they read the map into a model of real
# changes (each a jump or a ramp), edit the model, and write every point back from it, so each
# hold point always carries the tempo of the change it holds.
#
# Model: {changes: [{tick, bpm, ramp}], has_lead, lead}. `ramp` is false for a jump (and for a
# change whose tempo equals the one before, where both read the same). `lead` is the tempo before
# the first change when that one jumps (the lead-in hold point at the start); without a lead the
# first change's tempo plays back to 1.1.000, as the map does.
#
# A point counts as a hold point exactly when the map plays the same either way: it sits one tick
# before the next point, has a different tempo from it, and repeats the tempo of the point before
# it (or is the first point). Those are exactly the points `points_of` writes, so reading any map
# and writing it back gives the same points: an edit only changes the change it edits and the hold
# points that depend on it, never a point drawn by hand in the tempo lane.
class_name TempoChangeToolUtil extends RefCounted


## The map as a model (see above).
static func read(map: TempoMap) -> Dictionary:
	var pts := map.points
	var hold: Array[bool] = []
	hold.resize(pts.size())
	hold.fill(false)
	for i in range(pts.size() - 1):
		var h: Dictionary = pts[i]
		var nx: Dictionary = pts[i + 1]
		if int(nx.tick) - int(h.tick) != 1 or _same(h.bpm, nx.bpm):
			continue
		if i == 0 or (not hold[i - 1] and _same(pts[i - 1].bpm, h.bpm)):
			hold[i] = true
	var model := {"changes": [], "has_lead": not pts.is_empty() and hold[0], "lead": float(pts[0].bpm) if not pts.is_empty() else 0.0}
	for i in pts.size():
		if hold[i]:
			continue
		var p: Dictionary = pts[i]
		var c := {"tick": int(p.tick), "bpm": float(p.bpm), "ramp": false}
		var changes: Array = model.changes
		if not changes.is_empty() and not hold[i - 1]:
			var prev: Dictionary = changes[changes.size() - 1]
			c.ramp = int(p.tick) - int(prev.tick) > 1 and not _same(prev.bpm, p.bpm)
		changes.append(c)
	return model


## The points that play `model`: [[tick, bpm], ...] in order.
static func points_of(model: Dictionary) -> Array:
	var out: Array = []
	var changes: Array = model.changes
	for i in changes.size():
		var c: Dictionary = changes[i]
		var tick := int(c.tick)
		if tick > 0 and not bool(c.ramp):
			var held: Variant = held_before(model, i)
			var after_tick := -1 if i == 0 else int(changes[i - 1].tick)
			if held != null and not _same(held, c.bpm) and tick - 1 > after_tick:
				out.append([tick - 1, held])
		out.append([tick, float(c.bpm)])
	return out


## Write `model` to `map` (one `changed` signal).
static func write(map: TempoMap, model: Dictionary) -> void:
	map.set_points(points_of(model))


## The tempo a jump into change `i` holds before it: the previous change's, the lead for the
## first change, or null when the first change has no lead (its own tempo plays back to the start).
static func held_before(model: Dictionary, i: int) -> Variant:
	if i > 0:
		return float(model.changes[i - 1].bpm)
	return float(model.lead) if bool(model.has_lead) else null


## Index of the change on `tick`, or -1.
static func index_at(model: Dictionary, tick: int) -> int:
	var changes: Array = model.changes
	for i in changes.size():
		if int(changes[i].tick) == tick:
			return i
	return -1


## Add or edit the change at `tick`. mode: "jump", "ramp" or "keep" (an existing change keeps
## its shape; a new one jumps). `start_bpm` is what plays at 1.1.000 now and `before_bpm` what
## plays just before `tick` now; they seed the lead and a ramp's start. Returns notes about points
## added for the edit (a ramp's start point).
static func set_change(model: Dictionary, tick: int, bpm: float, mode: String, start_bpm: float, before_bpm: float) -> PackedStringArray:
	var notes := PackedStringArray()
	var changes: Array = model.changes
	var i := index_at(model, tick)
	if i >= 0:
		var c: Dictionary = changes[i]
		var old := float(c.bpm)
		c.bpm = bpm
		if mode != "keep":
			c.ramp = mode == "ramp"
		# The first change played back to the start: it now jumps, and its old tempo holds before it.
		if i == 0 and tick > 0 and not bool(c.ramp) and not bool(model.has_lead):
			model.has_lead = true
			model.lead = old
	else:
		i = 0
		while i < changes.size() and int(changes[i].tick) < tick:
			i += 1
		changes.insert(i, {"tick": tick, "bpm": bpm, "ramp": mode == "ramp"})
		if i == 0 and not bool(model.has_lead):
			model.has_lead = true
			model.lead = before_bpm
	var edited: Dictionary = changes[i]
	if tick == 0:
		edited.ramp = false
	elif i == 0 and bool(edited.ramp):
		# A ramp needs a tempo to glide from: start it from what plays at 1.1.000 now.
		changes.insert(0, {"tick": 0, "bpm": start_bpm, "ramp": false})
		model.has_lead = false
		notes.append("a point added at 1.1.000")
	return notes


## Remove the change at index `i`. When it was the first, the tempo before the new first change is
## the old lead, else `base_bpm`, and a ramp out of the removed change becomes a jump (nothing is
## left to glide from). Returns notes describing that.
static func remove_change(model: Dictionary, i: int, base_bpm: float) -> PackedStringArray:
	var notes := PackedStringArray()
	var changes: Array = model.changes
	changes.remove_at(i)
	if i != 0 or changes.is_empty():
		return notes
	var first: Dictionary = changes[0]
	if not bool(model.has_lead):
		model.has_lead = true
		model.lead = base_bpm
	if bool(first.ramp):
		first.ramp = false
		notes.append("the ramp into %s BPM had nothing left to start from, so it is now a jump" % fmt_bpm(first.bpm))
	return notes


## One row per change: {at, tick, bpm, into, from_bpm?, from?}. `into` says how the tempo gets
## there: `start` (the first change, at 1.1.000 or playing back to it), `jump` (from_bpm holds until
## one tick before), `ramp` (linear glide from from_bpm at `from`) or `steady` (same tempo as before).
static func rows_of(project: Project, model: Dictionary = {}) -> Array:
	if model.is_empty():
		model = read(project.tempo_map)
	var rows: Array = []
	var changes: Array = model.changes
	for i in changes.size():
		var c: Dictionary = changes[i]
		var row := {"at": where(project, int(c.tick)), "tick": int(c.tick), "bpm": snappedf(float(c.bpm), 0.01), "into": "start"}
		if bool(c.ramp) and i > 0:
			row.into = "ramp"
			row["from"] = where(project, int(changes[i - 1].tick))
			row["from_bpm"] = snappedf(float(changes[i - 1].bpm), 0.01)
		elif int(c.tick) > 0:
			var held: Variant = held_before(model, i)
			if held != null:
				row.into = "steady" if _same(held, c.bpm) else "jump"
				row["from_bpm"] = snappedf(float(held), 0.01)
		rows.append(row)
	return rows


## `17.1.000 90 BPM, jump from 120` / `25.1.000 140 BPM, ramp from 90 at 17.1.000`.
static func describe_row(row: Dictionary) -> String:
	var text := "%s %s BPM" % [row.at, fmt_bpm(row.bpm)]
	match str(row.into):
		"jump":
			text += ", jump from %s" % fmt_bpm(row.from_bpm)
		"ramp":
			text += ", ramp from %s at %s" % [fmt_bpm(row.from_bpm), row["from"]]
		"steady":
			text += ", steady"
	return text


## What the edited change does now, for a result message: `120 BPM holds until 16.4.959, then
## jumps`, `ramps from 90 BPM at 17.1.000`, or `plays from 1.1.000`.
static func describe_shape(project: Project, row: Dictionary) -> String:
	match str(row.into):
		"jump":
			return "%s BPM holds until %s, then it jumps" % [fmt_bpm(row.from_bpm), where(project, int(row.tick) - 1)]
		"ramp":
			return "ramps from %s BPM at %s" % [fmt_bpm(row.from_bpm), row["from"]]
		"steady":
			return "the tempo before it is the same"
	if int(row.tick) > 0:
		return "its tempo also plays before it, back to 1.1.000"
	return ""


## Semicolon-joined rows, capped at `cap` entries.
static func summary(project: Project, cap: int = 24) -> String:
	var rows := rows_of(project)
	if rows.is_empty():
		return "none (the base tempo plays throughout)"
	var bits: PackedStringArray = []
	for r in rows:
		if bits.size() >= cap:
			bits.append("+%d more" % (rows.size() - cap))
			break
		bits.append(describe_row(r))
	return "; ".join(bits)


## `bar.beat.tick` of a song tick, bars counted through the time signature map (as the ruler).
static func where(project: Project, tick: int) -> String:
	return ScoreSection.where(project, tick)


## `120` or `92.5`.
static func fmt_bpm(bpm: float) -> String:
	if is_equal_approx(bpm, roundf(bpm)):
		return str(int(roundf(bpm)))
	return str(snappedf(bpm, 0.01))


static func _same(a: Variant, b: Variant) -> bool:
	return is_equal_approx(float(a), float(b))
