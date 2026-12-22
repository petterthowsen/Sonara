# ReadSectionTool.gd
# read_section: score text for a span of bars across tracks (spec 025).
class_name ReadSectionTool extends AiTool

## Bars read per call.
const MAX_BARS := 16


func get_name() -> String:
	return "read_section"


func get_description() -> String:
	return (
		"Read bars of the song as score text, all tracks lined up on the same barlines. One line per track, "
		+ "`|` between bars: notes `D1/8` (pitch/value, dotted /8. , triplet /8t), chords `[D2 A2]/8`, rests `r/8`, ties `A3/4~`, "
		+ "velocity `@90` when it changes, keyswitches `ks:Name`; a token without a value repeats the previous one on that line. "
		+ "Drum tracks are an indented grid. Disabled tracks are only named, unless you ask for them in tracks. Bars follow the signature map (7/8 bars are 3360 ticks). "
		+ "The header gives the tempo and key in effect, with any change inside the bars; notes are spelled in that key (Bb, not A#, in flat keys). "
		+ "Up to %d bars per call. Edit with write_section." % MAX_BARS
	)


func get_parameters() -> Dictionary:
	return {
		"type": "object",
		"properties": {
			"bars": {"type": "string", "description": "Bars to read, e.g. \"5-8\" or \"3\". Default: the selected range"},
			"tracks": {"type": "array", "items": {"type": "string"}, "description": "Track names. Default: every enabled instrument track with notes in the bars"},
			"key": {"type": "string", "description": "Spell notes in this key instead of the project's key at these bars, e.g. Bbmin, Ebmaj, F# dorian"},
		},
	}


func is_read_only() -> bool:
	return true


func execute(args: Dictionary) -> Dictionary:
	var project_v = require_project()
	if project_v is Dictionary:
		return project_v
	var project: Project = project_v
	var range_v := _bar_range(project, args)
	if range_v.has("error"):
		return fail(str(range_v.error))
	var first := int(range_v.first)
	var last := int(range_v.last)
	var requested := last - first + 1
	var notes := PackedStringArray()
	if requested > MAX_BARS:
		last = first + MAX_BARS - 1
		notes.append("# showing bars %d-%d of the %d requested (limit %d bars per call)" % [first, last, requested, MAX_BARS])

	var named := _names(args)
	var tracks: Array[Track] = []
	var skipped := PackedStringArray()
	if named.is_empty():
		for t in project.tracks:
			_sort_track(t, tracks, skipped)
	else:
		for n in named:
			var t = resolve_track(project, {"track": n})
			if t is Dictionary:
				return t
			_sort_track(t, tracks, skipped)

	var disabled := PackedStringArray()
	for t in tracks.duplicate():
		if DisabledToolUtil.is_disabled(project, t):
			disabled.append(t.name)
			if named.is_empty():
				tracks.erase(t)

	var span := ScoreSection.bar_plan(project, first, last)
	var plan: Array = span.plan
	var key_label := str(args.get("key", "")).strip_edges()
	var ctx := {"ppq": project.ppq, "tempo": project.tempo, "tempo_text": tempo_phrase(project, span.start, span.end)}
	if not key_label.is_empty():
		var parsed := ClipTextKey.parse_key(key_label)
		if parsed.is_empty():
			return fail("Unknown key '%s'; use a root and a scale, e.g. Bbmin, Ebmaj or F# dorian" % key_label)
		ctx.key = parsed
		ctx.key_label = key_label
	else:
		var segs := key_segments(project, span.start, span.end)
		ctx.key = segs[0].key
		ctx.key_at = segs.slice(1)
		ctx.key_text = key_phrase(project, span.start, span.end)
	var rows: Array = []
	var empty := PackedStringArray()
	var shown := 0
	for t in tracks:
		var r := ScoreSection.read_track(project, t, span.start, span.end, plan, ctx)
		if not r.has_notes and named.is_empty():
			empty.append(t.name)
			continue
		rows.append_array(r.rows)
		shown += 1
	var text := ScoreText.layout(rows, plan, ctx)
	for n in notes:
		text += "\n" + n
	if not empty.is_empty():
		text += "\n# empty: %s" % ", ".join(empty)
	if not disabled.is_empty():
		text += "\n# " + DisabledToolUtil.names_line(disabled)
	if not skipped.is_empty():
		text += "\n# skipped (audio): %s" % ", ".join(skipped)
	return ok_text(text, {"first_bar": first, "last_bar": last, "tracks": shown})


## Instrument tracks go to `tracks`; audio tracks are listed as skipped. Folders and groups hold
## no notes and are ignored.
func _sort_track(t: Track, tracks: Array[Track], skipped: PackedStringArray) -> void:
	match t.type:
		Track.TrackType.INSTRUMENT:
			if not tracks.has(t):
				tracks.append(t)
		Track.TrackType.AUDIO:
			skipped.append(t.name)


func _names(args: Dictionary) -> PackedStringArray:
	var out := PackedStringArray()
	var raw = args.get("tracks", [])
	if raw is String:
		raw = Array(raw.split(",", false))
	if raw is Array:
		for n in raw:
			var s := str(n).strip_edges()
			if not s.is_empty():
				out.append(s)
	return out


## {first, last} from `bars`, else the selected range, or {error}.
func _bar_range(project: Project, args: Dictionary) -> Dictionary:
	if args.has("bars") and not str(args.bars).strip_edges().is_empty():
		var r := ScoreSection.parse_bar_range(args.bars)
		if r.is_empty():
			return {"error": "bars must look like \"5-8\" or \"3\" (bar numbers start at 1)"}
		return r
	var time_range: Dictionary = Sonara.editor.get_time_range() if Sonara and Sonara.editor else {}
	if time_range.get("has", false) and time_range.get("has_end", false):
		var map := project.time_signature_map
		var num := project.time_numerator
		var den := project.time_denominator
		return {
			"first": map.bar_at_tick(int(time_range.start), num, den, project.ppq),
			"last": map.bar_at_tick(maxi(int(time_range.start), int(time_range.end) - 1), num, den, project.ppq),
		}
	return {"error": "bars is required (no range is selected), e.g. \"1-8\""}


## The tempo over song ticks [s, e) as one short phrase: `130`, `130, 140 from bar 5`,
## `140 ramping to 90 by bar 9` (a ramp that ends after the section included), or a range with a
## count when more than three changes fall inside.
static func tempo_phrase(project: Project, s: int, e: int) -> String:
	var map := project.tempo_map
	if map.is_empty():
		return TempoChangeToolUtil.fmt_bpm(project.tempo)
	var start := snappedf(map.get_bpm_at_tick(float(s), project.tempo), 0.1)
	var text := TempoChangeToolUtil.fmt_bpm(start)
	var lo := start
	var hi := start
	var events := 0
	for r in TempoChangeToolUtil.rows_of(project):
		var tick := int(r.tick)
		if tick <= s or (tick >= e and str(r.into) != "ramp"):
			if tick >= e:
				break
			continue
		if str(r.into) == "steady":
			continue
		if str(r.into) == "ramp":
			text += " ramping to %s by %s" % [TempoChangeToolUtil.fmt_bpm(r.bpm), _pos(project, tick)]
		else:
			text += ", %s from %s" % [TempoChangeToolUtil.fmt_bpm(r.bpm), _pos(project, tick)]
		events += 1
		lo = minf(lo, float(r.bpm))
		hi = maxf(hi, float(r.bpm))
		if tick >= e:
			break
	if events > 3:
		return "%s to %s, %d changes (list_tempo_changes)" % [TempoChangeToolUtil.fmt_bpm(lo), TempoChangeToolUtil.fmt_bpm(hi), events]
	return text


## The key over song ticks [s, e): `Bb Dorian`, `Bb Dorian, F Major from bar 9`, or "" when no
## scale is set there.
static func key_phrase(project: Project, s: int, e: int) -> String:
	var start := project.get_scale_at_tick(s)
	var bits: PackedStringArray = [_key_text(start)]
	var prev := start
	var count := 0
	for c in project.key_change_map.changes:
		var tick := int(c.tick)
		if tick <= s or tick >= e:
			continue
		var scale := MusicalScale.make(int(c.root), str(c.type_id))
		if ListKeyChangesTool.same_key(scale, prev):
			continue
		count += 1
		bits.append("%s from %s" % [_key_text(scale), _pos(project, tick)])
		prev = scale
	if count == 0 and start.is_none():
		return ""
	if count > 3:
		return "%s, then %d key changes (list_key_changes)" % [bits[0], count]
	return ", ".join(bits)


## Spelling keys over song ticks [s, e): [{at (section-local tick), key}], the first at 0.
static func key_segments(project: Project, s: int, e: int) -> Array:
	var start := project.get_scale_at_tick(s)
	var out: Array = [{"at": 0, "key": ClipTextKey.make(start.root, start.type_id)}]
	for c in project.key_change_map.changes:
		var tick := int(c.tick)
		if tick > s and tick < e:
			out.append({"at": tick - s, "key": ClipTextKey.make(int(c.root), str(c.type_id))})
	return out


static func _key_text(scale: MusicalScale) -> String:
	return "none" if scale.is_none() else scale.display_name()


## `bar 5` on a barline, else `5.2.480`.
static func _pos(project: Project, tick: int) -> String:
	var w := TempoChangeToolUtil.where(project, tick)
	return "bar %s" % w.get_slice(".", 0) if w.ends_with(".1.000") else w
