## FadeLabel.gd
## Tooltip text for an audio clip fade handle (spec 058): the fade length as time, in
## milliseconds under one second and seconds from one second ("Fade in 120 ms", "Fade out 1.25 s").
class_name FadeLabel extends RefCounted


## `kind` is "in" or "out"; `seconds` is the fade length through the tempo map.
static func text(kind: String, seconds: float) -> String:
	var ms := roundi(maxf(seconds, 0.0) * 1000.0)
	if ms < 1000:
		return "Fade %s %d ms" % [kind, ms]
	return "Fade %s %.2f s" % [kind, seconds]
