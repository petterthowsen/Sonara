# AudioSlicer.gd
# Detection for Slice… (spec 060): pure functions on per-block level arrays from
# WaveformEnvelope (one value per base block, usually 64 frames). Positions are block indices
# into the arrays. Thread-safe: no state, no nodes.
class_name AudioSlicer extends RefCounted

enum Mode { STRIP_SILENCE, TRANSIENTS }

## Level below which a block never counts as an onset, in dBFS.
const ONSET_FLOOR_DB := -60.0
## Rise needed for an onset at 0 % and at 100 % sensitivity, in dB.
const RISE_AT_0 := 24.0
const RISE_AT_100 := 3.0
## Seconds of level before a block that an onset is measured against.
const ONSET_HISTORY_S := 0.020
## Blocks after a block whose level counts toward its rise (onsets that build over a few blocks).
const ONSET_LOOKAHEAD := 2


## Settings and defaults of the slice dialog (REQ-004, REQ-005, REQ-009, REQ-010).
static func default_settings() -> Dictionary:
	return {
		"mode": Mode.STRIP_SILENCE,
		"threshold_db": -48.0,
		"min_silence_ms": 100.0,
		"min_sound_ms": 20.0,
		"pre_roll_ms": 5.0,
		"release_ms": 50.0,
		"close_gaps": false,
		"sensitivity": 50.0,
		"min_spacing_ms": 50.0,
		"edge_fade_ms": 5.0,
	}


## `settings` filled up with the defaults for missing keys.
static func with_defaults(settings: Dictionary) -> Dictionary:
	var out := default_settings()
	for key in out:
		if settings.has(key):
			out[key] = settings[key]
	return out


## Strip silence (REQ-004): the sounding parts of `peak`, as [start, end) block ranges.
## A silent stretch shorter than Minimum silence counts as sound; a sounding part shorter than
## Minimum sound is dropped; each kept part grows by Pre-roll before and Release after, clamped to
## the array and so that a part never starts before the previous one ends.
static func strip_silence(peak: PackedFloat32Array, block_seconds: float, settings: Dictionary) -> Array[Vector2i]:
	var s := with_defaults(settings)
	var out: Array[Vector2i] = []
	var n := peak.size()
	if n == 0 or block_seconds <= 0.0:
		return out
	var threshold := db_to_linear(float(s.threshold_db))
	var min_silence := _blocks(float(s.min_silence_ms), block_seconds)
	var min_sound := _blocks(float(s.min_sound_ms), block_seconds)
	var pre := _blocks(float(s.pre_roll_ms), block_seconds)
	var rel := _blocks(float(s.release_ms), block_seconds)

	# Sounding runs, with silent runs shorter than Minimum silence bridged (edges included).
	var runs: Array[Vector2i] = []
	var b := 0
	while b < n:
		var sounding := peak[b] >= threshold
		var e := b + 1
		while e < n and (peak[e] >= threshold) == sounding:
			e += 1
		if not sounding and e - b < min_silence:
			sounding = true
		if sounding:
			if not runs.is_empty() and runs[-1].y == b:
				runs[-1].y = e
			else:
				runs.append(Vector2i(b, e))
		b = e

	var kept: Array[Vector2i] = []
	for r in runs:
		if r.y - r.x >= min_sound:
			kept.append(r)
	for i in kept.size():
		var start := maxi(0, kept[i].x - pre)
		if not out.is_empty():
			start = maxi(start, out[-1].y)
		var end := mini(n, kept[i].y + rel)
		if i + 1 < kept.size():
			end = mini(end, kept[i + 1].x)
		out.append(Vector2i(start, end))
	return out


## Split at transients (REQ-005): cut positions in blocks, ascending. A block is a candidate when
## the highest level in it and the next ONSET_LOOKAHEAD blocks rises above the mean level of the
## ONSET_HISTORY_S before it by more than lerp(24 dB, 3 dB, sensitivity), and the level two blocks
## on is above ONSET_FLOOR_DB. Candidates are taken left to right, each at least Minimum spacing
## after the last one taken; the first block never cuts. A taken candidate cuts at the first block
## of its look-ahead whose own rise passes the threshold, so the cut sits on the attack.
## More sensitivity only adds candidates, and taking them greedily left to right keeps the most
## that fit the spacing, so it never yields fewer cuts.
static func transients(rms: PackedFloat32Array, block_seconds: float, settings: Dictionary) -> PackedInt32Array:
	var s := with_defaults(settings)
	var cuts := PackedInt32Array()
	var n := rms.size()
	if n < 2 or block_seconds <= 0.0:
		return cuts
	var sensitivity := clampf(float(s.sensitivity) / 100.0, 0.0, 1.0)
	var rise_db := lerpf(RISE_AT_0, RISE_AT_100, sensitivity)
	var spacing := maxi(1, _blocks(float(s.min_spacing_ms), block_seconds))
	var history := maxi(1, _blocks(ONSET_HISTORY_S * 1000.0, block_seconds))

	var level := PackedFloat32Array()
	level.resize(n)
	for i in n:
		level[i] = 20.0 * log(maxf(rms[i], 1e-5)) / log(10.0)

	var sum := 0.0
	var last_cut := -spacing
	for b in range(1, n):
		# Running sum over level[b - history, b).
		sum += level[b - 1]
		if b - 1 - history >= 0:
			sum -= level[b - 1 - history]
		if b - last_cut < spacing:
			continue
		var mean := sum / float(mini(b, history))
		var hi := mini(n - 1, b + ONSET_LOOKAHEAD)
		if level[hi] <= ONSET_FLOOR_DB:
			continue
		var top := level[b]
		for k in range(b + 1, hi + 1):
			top = maxf(top, level[k])
		if top - mean <= rise_db:
			continue
		var at := b
		while level[at] - mean <= rise_db:
			at += 1
		cuts.append(at)
		last_cut = b
	return cuts


## Duration in ms rounded to whole blocks.
static func _blocks(ms: float, block_seconds: float) -> int:
	return maxi(0, roundi(ms / 1000.0 / block_seconds))
