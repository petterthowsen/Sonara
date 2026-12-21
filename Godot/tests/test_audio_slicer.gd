# test_audio_slicer.gd
# Spec 060: AudioSlicer detection on synthetic per-block level arrays (48 kHz, 64-frame blocks).
# Strip silence (REQ-004) and Split at transients (REQ-005), with the 2 ms accuracy of REQ-007.
# Run: godot --headless --path Godot -s tests/test_audio_slicer.gd -- --test
extends TestBase

const BLOCK_S := 64.0 / 48000.0
const TOLERANCE_S := 0.002


func suite_name() -> String:
	return "AudioSlicer"


func run_tests() -> void:
	_test_three_bursts_three_parts()
	_test_short_click_dropped()
	_test_short_gap_bridged()
	_test_silence_gives_no_cuts()
	_test_four_hits_three_cuts()
	_test_min_spacing_skips_hits()
	_test_sensitivity_never_fewer_cuts()


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

func _blocks(ms: float) -> int:
	return roundi(ms / 1000.0 / BLOCK_S)


func _seconds(block: int) -> float:
	return float(block) * BLOCK_S


## Peak array from segments [ms, amplitude].
func _segments(segments: Array) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	for s in segments:
		var n := _blocks(s[0])
		for i in n:
			out.append(s[1])
	return out


## `count` decaying hits `spacing_ms` apart, the first at block 0, as RMS per block.
func _hits(count: int, spacing_ms: float) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	var per := _blocks(spacing_ms)
	for h in count:
		for i in per:
			out.append(0.5 * exp(-_seconds(i) / 0.04))
	return out


# ---------------------------------------------------------------------------
# Strip silence
# ---------------------------------------------------------------------------

func _test_three_bursts_three_parts() -> void:
	var amp := db_to_linear(-6.0)
	var peak := _segments([[500, 0.0], [200, amp], [500, 0.0], [200, amp], [500, 0.0], [200, amp], [500, 0.0]])
	var parts := AudioSlicer.strip_silence(peak, BLOCK_S, AudioSlicer.default_settings())
	_assert(parts.size() == 3, "three bursts give three parts: %s" % [parts])
	if parts.size() != 3:
		return
	var ok := true
	for i in 3:
		var burst_start := 0.5 + i * 0.7
		var burst_end := burst_start + 0.2
		var start_err := absf(_seconds(parts[i].x) - (burst_start - 0.005))
		var end_err := absf(_seconds(parts[i].y) - (burst_end + 0.050))
		ok = ok and start_err <= TOLERANCE_S and end_err <= TOLERANCE_S
	_assert(ok, "each part starts 5 ms before and ends 50 ms after its burst (within 2 ms): %s" % [parts])


func _test_short_click_dropped() -> void:
	var peak := _segments([[300, 0.0], [10, db_to_linear(-20.0)], [300, 0.0]])
	var parts := AudioSlicer.strip_silence(peak, BLOCK_S, AudioSlicer.default_settings())
	_assert(parts.is_empty(), "a 10 ms click is shorter than Minimum sound and is dropped: %s" % [parts])
	var settings := AudioSlicer.default_settings()
	settings.min_sound_ms = 5.0
	parts = AudioSlicer.strip_silence(peak, BLOCK_S, settings)
	_assert(parts.size() == 1, "with Minimum sound 5 ms it is kept")


func _test_short_gap_bridged() -> void:
	var amp := db_to_linear(-6.0)
	var peak := _segments([[300, 0.0], [200, amp], [50, 0.0], [200, amp], [300, 0.0]])
	var parts := AudioSlicer.strip_silence(peak, BLOCK_S, AudioSlicer.default_settings())
	_assert(parts.size() == 1, "a 50 ms gap is shorter than Minimum silence and bridged: %s" % [parts])
	var settings := AudioSlicer.default_settings()
	settings.min_silence_ms = 40.0
	settings.release_ms = 10.0
	parts = AudioSlicer.strip_silence(peak, BLOCK_S, settings)
	_assert(parts.size() == 2, "with Minimum silence 40 ms the gap separates two parts: %s" % [parts])
	if parts.size() == 2:
		_assert(parts[0].y <= parts[1].x, "parts never overlap")


func _test_silence_gives_no_cuts() -> void:
	var silent := _segments([[1000, 0.0]])
	_assert(AudioSlicer.strip_silence(silent, BLOCK_S, {}).is_empty(), "digital silence: no sounding part")
	_assert(AudioSlicer.transients(silent, BLOCK_S, {}).is_empty(), "digital silence: no transient")
	var steady := _segments([[1000, 0.3]])
	var parts := AudioSlicer.strip_silence(steady, BLOCK_S, {})
	_assert(parts.size() == 1 and parts[0] == Vector2i(0, steady.size()),
			"a steady sound is one part covering everything (no cut): %s" % [parts])
	_assert(AudioSlicer.transients(steady, BLOCK_S, {}).is_empty(), "a steady sound has no transient")


# ---------------------------------------------------------------------------
# Transients
# ---------------------------------------------------------------------------

func _test_four_hits_three_cuts() -> void:
	var rms := _hits(4, 250.0)
	var cuts := AudioSlicer.transients(rms, BLOCK_S, AudioSlicer.default_settings())
	_assert(cuts.size() == 3, "four hits 250 ms apart give three cuts (none at the start): %s" % [cuts])
	var ok := cuts.size() == 3
	for i in cuts.size():
		ok = ok and absf(_seconds(cuts[i]) - _seconds(_blocks(250.0) * (i + 1))) <= TOLERANCE_S
	_assert(ok, "each cut is within 2 ms of a hit's start: %s" % [cuts])


func _test_min_spacing_skips_hits() -> void:
	var rms := _hits(4, 250.0)
	var settings := AudioSlicer.default_settings()
	settings.min_spacing_ms = 300.0
	var cuts := AudioSlicer.transients(rms, BLOCK_S, settings)
	_assert(cuts.size() == 2, "Minimum spacing 300 ms skips one hit: %s" % [cuts])
	if cuts.size() == 2:
		var hit := _seconds(_blocks(250.0))
		_assert(absf(_seconds(cuts[0]) - hit) <= TOLERANCE_S and absf(_seconds(cuts[1]) - 3.0 * hit) <= TOLERANCE_S,
				"the cuts are at the 2nd and 4th hit: %s" % [cuts])


func _test_sensitivity_never_fewer_cuts() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 60
	var rms := PackedFloat32Array()
	for i in 6000:
		var level := db_to_linear(rng.randf_range(-70.0, -20.0))
		if rng.randf() < 0.01:
			level = db_to_linear(rng.randf_range(-20.0, 0.0))
		rms.append(level)
	var settings := AudioSlicer.default_settings()
	settings.min_spacing_ms = 20.0
	var counts: Array[int] = []
	for step in 11:
		settings.sensitivity = step * 10.0
		counts.append(AudioSlicer.transients(rms, BLOCK_S, settings).size())
	var ok := true
	for i in range(1, counts.size()):
		ok = ok and counts[i] >= counts[i - 1]
	_assert(ok, "more sensitivity never yields fewer cuts: %s" % [counts])
	_assert(counts[0] <= counts[10] and counts[10] > counts[0], "100 %% finds more than 0 %%: %s" % [counts])

	# Timing for a 10-minute file at 48 kHz (450 000 blocks). Logged, not asserted.
	var big := PackedFloat32Array()
	big.resize(450000)
	for i in big.size():
		big[i] = rms[i % rms.size()]
	var t0 := Time.get_ticks_msec()
	var cuts := AudioSlicer.transients(big, BLOCK_S, AudioSlicer.default_settings())
	var t1 := Time.get_ticks_msec()
	var parts := AudioSlicer.strip_silence(big, BLOCK_S, AudioSlicer.default_settings())
	var t2 := Time.get_ticks_msec()
	print("timing: 450000 blocks: transients %d ms (%d cuts), strip silence %d ms (%d parts)"
			% [t1 - t0, cuts.size(), t2 - t1, parts.size()])
