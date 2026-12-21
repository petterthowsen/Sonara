# test_waveform_envelope.gd
# Spec 060: WaveformEnvelope reads level 0, plane A, of a peak file as per-block peak and RMS.
# Run: godot --headless --path Godot -s tests/test_waveform_envelope.gd -- --test
extends TestBase

var _writer: GDScript
var _dir := ""


func suite_name() -> String:
	return "WaveformEnvelope"


func run_tests() -> void:
	_writer = load("res://tests/fixtures/PeakFileWriter.gd")
	_dir = OS.get_cache_dir().path_join("sonara_test_waveform_envelope")
	DirAccess.make_dir_recursive_absolute(_dir)
	_test_reads_block_range()
	_test_takes_loudest_channel()
	_test_rejects_incomplete_file()
	for f in DirAccess.get_files_at(_dir):
		DirAccess.remove_absolute(_dir.path_join(f))
	DirAccess.remove_absolute(_dir)


## Ten blocks over three rows of four texels: block i has max i / 16.
func _test_reads_block_range() -> void:
	var path := _dir.path_join("range.swp")
	var blocks := PackedVector3Array()
	for i in 10:
		blocks.append(Vector3(-i / 32.0, i / 16.0, i / 64.0))
	_writer.write(path, [blocks], 44100, true, 4)
	var env := WaveformEnvelope.read(path, 3, 5)
	_assert(not env.has("error"), "reads a valid file: %s" % env.get("error", ""))
	_assert(env.block_count == 5 and env.first_block == 3, "the requested range")
	var peak: PackedFloat32Array = env.peak
	var rms: PackedFloat32Array = env.rms
	_assert(peak.size() == 5 and rms.size() == 5, "one value per block")
	var ok := true
	for i in 5:
		ok = ok and is_equal_approx(peak[i], (i + 3) / 16.0) and is_equal_approx(rms[i], (i + 3) / 64.0)
	_assert(ok, "values of blocks 3-7, across row boundaries: %s / %s" % [peak, rms])
	_assert(env.base_block == 64 and env.sample_rate == 44100 and env.frames == 640, "header fields")
	var tail := WaveformEnvelope.read(path, 8, 100)
	_assert(tail.block_count == 2, "a range past the end is clamped: %d" % tail.block_count)


func _test_takes_loudest_channel() -> void:
	var path := _dir.path_join("stereo.swp")
	# Values exact in half precision.
	var left := PackedVector3Array([Vector3(-0.5, 0.25, 0.125), Vector3(-0.125, 0.125, 0.0625)])
	var right := PackedVector3Array([Vector3(-0.25, 0.375, 0.25), Vector3(-0.0625, 0.75, 0.5)])
	_writer.write(path, [left, right], 48000, true, 8)
	var env := WaveformEnvelope.read(path, 0, 2)
	var peak: PackedFloat32Array = env.peak
	var rms: PackedFloat32Array = env.rms
	_assert(is_equal_approx(peak[0], 0.5) and is_equal_approx(peak[1], 0.75),
			"peak is the largest |min| or |max| over channels: %s" % peak)
	_assert(is_equal_approx(rms[0], 0.25) and is_equal_approx(rms[1], 0.5),
			"rms is the largest over channels: %s" % rms)


func _test_rejects_incomplete_file() -> void:
	var path := _dir.path_join("incomplete.swp")
	_writer.write(path, [PackedVector3Array([Vector3(0, 0.5, 0.1)])], 48000, false, 4)
	var env := WaveformEnvelope.read(path, 0, 1)
	_assert(env.has("error"), "an incomplete file is rejected")
	_assert(WaveformEnvelope.read(path + ".missing", 0, 1).has("error"), "a missing file is rejected")
