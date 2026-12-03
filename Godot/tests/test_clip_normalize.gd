# test_clip_normalize.gd
# Spec 058 Normalize: the source peak read from the peak file (WaveformData.peak), the normalize
# gain on ClipInstance (margin, clamp, unknown/silent sources) and the clip context-menu action
# (one undo step, hidden for MIDI, disabled without peak data).
#
# Scripts that reference autoloads are loaded at run time rather than named as global classes.
#
# Run: godot --headless --path Godot -s tests/test_clip_normalize.gd -- --test
extends TestBase

const CLIP_AUDIO := 0  # Clip.ClipType.AUDIO
const CLIP_MIDI := 1   # Clip.ClipType.MIDI

var _instance_script: GDScript
var _clip_script: GDScript
var _waveform_script: GDScript
var _recorded: Array = []


func suite_name() -> String:
	return "Clip normalize"


func run_tests() -> void:
	_instance_script = load("res://data/ClipInstance.gd")
	_clip_script = load("res://data/Clip.gd")
	_waveform_script = load("res://support/waveform/WaveformData.gd")
	var util: GDScript = load("res://history/HistoryUtil.gd")
	util.test_recorder = func(cmd) -> void: _recorded.append(cmd)
	_test_peak_from_peak_file()
	_test_normalize_gain()
	await _test_context_menu()
	util.test_recorder = Callable()


## A two-channel peak file with two levels (2 blocks, then 1), 4 texels wide.
## `top` holds per channel [min, max] of the top level; level 0 stays inside those bounds.
func _peak_file(top: Array) -> PackedByteArray:
	var width := 4
	var levels := 2
	var rows := 2
	var channels := top.size()
	var header := 64
	var table := levels * 16
	var plane := rows * width * 8
	var bytes := PackedByteArray()
	bytes.resize(header + table + plane * 2 * channels)
	bytes.fill(0)
	var magic := "SONAPK02".to_ascii_buffer()
	for i in magic.size():
		bytes[i] = magic[i]
	bytes.encode_u16(8, 2)
	bytes.encode_u16(10, channels)
	bytes.encode_u32(12, 48000)
	bytes.encode_u64(16, 128)
	bytes.encode_u32(24, 64)
	bytes.encode_u16(28, levels)
	bytes.encode_u16(30, width)
	bytes[48] = 1
	# Level table: num_blocks, row_offset, rows
	bytes.encode_u64(64, 2)
	bytes.encode_u32(72, 0)
	bytes.encode_u32(76, 1)
	bytes.encode_u64(80, 1)
	bytes.encode_u32(88, 1)
	bytes.encode_u32(92, 1)
	for ch in channels:
		var a := header + table + ch * 2 * plane
		var lo: float = top[ch][0]
		var hi: float = top[ch][1]
		# Level 0, blocks 0 and 1 (row 0)
		bytes.encode_half(a, lo)
		bytes.encode_half(a + 2, hi * 0.5)
		bytes.encode_half(a + 8, lo * 0.5)
		bytes.encode_half(a + 10, hi)
		# Top level, block 0 (row 1)
		var t := a + width * 8
		bytes.encode_half(t, lo)
		bytes.encode_half(t + 2, hi)
	return bytes


func _test_peak_from_peak_file() -> void:
	var parsed: Dictionary = _waveform_script.parse_bytes(_peak_file([[-0.25, 0.4], [-0.5, 0.3]]))
	_assert(not parsed.has("error"), "synthetic peak file parses: %s" % parsed.get("error", ""))
	_assert(absf(float(parsed.get("peak", -1.0)) - 0.5) < 1e-3,
			"peak is the largest |min|/|max| over channels: %s" % parsed.get("peak", -1.0))
	var silent: Dictionary = _waveform_script.parse_bytes(_peak_file([[0.0, 0.0]]))
	_assert(float(silent.get("peak", -1.0)) == 0.0, "a silent file has peak 0")
	var data = _waveform_script.new()
	_assert(data.peak < 0.0, "peak is unknown before loading")


func _audio_with_peak(peak: float) -> RefCounted:
	var clip = _clip_script.new("c")
	clip.type = CLIP_AUDIO
	if peak > -2.0:
		var data = _waveform_script.new()
		data.peak = peak
		clip.audio_source.data = data
	var inst = _instance_script.new()
	inst.clip = clip
	return inst


func _test_normalize_gain() -> void:
	var half = _audio_with_peak(0.5)
	var db: float = half.normalize_gain_db()
	_assert(absf(db - 6.0206) < 0.05, "a 0.5 peak gets +6.02 dB: %.4f" % db)
	_assert(0.5 * db_to_linear(db) <= 1.0, "the normalized peak never exceeds 1.0")
	var quiet = _audio_with_peak(pow(10.0, -40.0 / 20.0))
	_assert(is_equal_approx(quiet.normalize_gain_db(), 24.0), "a -40 dBFS source clamps to +24 dB")
	_assert(is_nan(_audio_with_peak(0.0).normalize_gain_db()), "a silent source gives NAN")
	_assert(is_nan(_audio_with_peak(-1.0).normalize_gain_db()), "an unknown peak gives NAN")
	_assert(is_nan(_audio_with_peak(-3.0).normalize_gain_db()), "no peak data gives NAN")


## `bind_to_instances` wants Array[ClipInstance]; build one without naming the global class.
func _bind(menu: Object, instances: Array) -> void:
	var typed := Array([], TYPE_OBJECT, &"RefCounted", _instance_script)
	for inst in instances:
		typed.append(inst)
	menu.bind_to_instances(typed)


func _test_context_menu() -> void:
	var menu = (load("res://arranger/timeline/ClipContextMenu.tscn") as PackedScene).instantiate()
	root.add_child(menu)
	await process_frame

	var midi = _instance_script.new()
	midi.clip = _clip_script.new("m")
	midi.clip.type = CLIP_MIDI
	_bind(menu, [midi])
	_assert(not menu.normalize.visible, "Normalize is hidden for a MIDI selection")

	var a = _audio_with_peak(db_to_linear(-12.0))
	var b = _audio_with_peak(db_to_linear(-3.0))
	b.gain_offset = -6.0
	_bind(menu, [a, b])
	_assert(menu.normalize.visible and not menu.normalize.disabled, "Normalize shows for an audio selection")

	_bind(menu, [a, midi])
	_assert(not menu.normalize.visible, "Normalize hides when the selection mixes clip types")

	_bind(menu, [_audio_with_peak(-3.0)])
	_assert(menu.normalize.visible and menu.normalize.disabled, "Normalize is disabled without peak data")

	_bind(menu, [a, b])
	_recorded.clear()
	menu.normalize_selected()
	_assert(absf(a.gain_offset - 12.0) < 0.05 and absf(b.gain_offset - 3.0) < 0.05,
			"gains become +12 dB and +3 dB: %.3f / %.3f" % [a.gain_offset, b.gain_offset])
	_assert(_recorded.size() == 1, "one undo step for the selection: %d" % _recorded.size())
	if _recorded.size() == 1:
		_recorded[0].undo()
		_assert(a.gain_offset == 0.0 and b.gain_offset == -6.0, "undo restores both gains")
	menu.queue_free()
	await process_frame
