## FadeLabel.gd
## Fade lengths of audio clips as time (spec 058, 059): the handle tooltip text ("Fade in 120 ms",
## "Fade out 1.25 s"), the inspector field text ("120 ms", "1.25 s"), parsing typed lengths, and
## converting between a fade's ticks and seconds through the tempo map.
class_name FadeLabel extends RefCounted

## Segments per drawn fade curve.
const CURVE_POINTS := 24


## The points of one quarter-sine fade from x0 to x1 as the engine plays it (rising: silence to
## full, else full to silence), between `top` (full) and `bottom` (silence). One shape for the
## arranger's clips and the clip editor's audio view (spec 062). `t0` / `t1` (0..1) sample only
## part of the fade, for a curve that is mostly off screen at deep zoom.
static func curve_points(x0: float, x1: float, rising: bool, top: float, bottom: float,
		t0: float = 0.0, t1: float = 1.0) -> PackedVector2Array:
	var curve := PackedVector2Array()
	for i in CURVE_POINTS + 1:
		var t := lerpf(t0, t1, float(i) / CURVE_POINTS)
		var g := sin(t * PI * 0.5) if rising else cos(t * PI * 0.5)
		curve.append(Vector2(lerpf(x0, x1, t), bottom - g * (bottom - top)))
	return curve


## `kind` is "in" or "out"; `seconds` is the fade length through the tempo map.
static func text(kind: String, seconds: float) -> String:
	return "Fade %s %s" % [kind, length_text(seconds)]


## A fade length as time: whole milliseconds under one second, seconds with two decimals from
## one second up ("250 ms", "1.50 s").
static func length_text(seconds: float) -> String:
	var ms := roundi(maxf(seconds, 0.0) * 1000.0)
	if ms < 1000:
		return "%d ms" % ms
	return "%.2f s" % maxf(seconds, 0.0)


## Parse a typed fade length to seconds: a number with an optional `ms` or `s` unit; a bare
## number is milliseconds ("100" -> 0.1, "0.5 s" -> 0.5, "250ms" -> 0.25). NAN when the text is
## not a number or is negative.
static func parse_seconds(text: String) -> float:
	var t := text.strip_edges().to_lower()
	var scale := 0.001
	if t.ends_with("ms"):
		t = t.trim_suffix("ms")
	elif t.ends_with("s"):
		t = t.trim_suffix("s")
		scale = 1.0
	t = t.strip_edges()
	if not t.is_valid_float():
		return NAN
	var v := t.to_float()
	if v < 0.0 or is_nan(v) or is_inf(v):
		return NAN
	return v * scale


## Length in seconds of fade `kind` ("in" / "out") of `inst`: a fade-in measured from the start,
## a fade-out back from the end, through `project`'s tempo map (120 BPM at 960 PPQ without one).
static func seconds_of(inst: ClipInstance, kind: String, project: Project) -> float:
	var ticks := inst.fade_in_ticks if kind == "in" else inst.fade_out_ticks
	var from := inst.start_ticks if kind == "in" else inst.get_end_ticks() - ticks
	return _seconds_at(from + ticks, project) - _seconds_at(from, project)


## Ticks for a fade `kind` of `seconds` on `inst` (inverse of `seconds_of`), not limited to the
## clip length.
static func ticks_of(inst: ClipInstance, kind: String, seconds: float, project: Project) -> int:
	if kind == "in":
		var start := inst.start_ticks
		return maxi(0, roundi(_tick_at(_seconds_at(start, project) + seconds, project)) - start)
	var end := inst.get_end_ticks()
	return maxi(0, end - roundi(_tick_at(_seconds_at(end, project) - seconds, project)))


static func _seconds_at(tick: float, project: Project) -> float:
	if project == null or project.tempo_map == null:
		return tick / 960.0 * 0.5
	return project.tempo_map.seconds_at_tick(tick, project.tempo, project.ppq)


static func _tick_at(seconds: float, project: Project) -> float:
	if project == null or project.tempo_map == null:
		return seconds / 0.5 * 960.0
	return project.tempo_map.tick_at_seconds(seconds, project.tempo, project.ppq)
