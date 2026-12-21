# test_clip_fades.gd
# Spec 058 audio clip fades: ClipInstance.set_fades clamping, signal and engine sync, undo of the
# unpacked PropertyCommand, save/load and copy, FadeLabel formatting, and (shallow) the
# TimelineClip fade handles and drag clamping.
#
# Scripts that reference autoloads are loaded at run time rather than named as global classes.
#
# Run: godot --headless --path Godot -s tests/test_clip_fades.gd -- --test
extends TestBase

const CLIP_AUDIO := 0  # Clip.ClipType.AUDIO
const CLIP_MIDI := 1   # Clip.ClipType.MIDI
const CLIP_SCENE := "res://arranger/timeline/clip/TimelineClip.tscn"

var _instance_script: GDScript
var _clip_script: GDScript
var _osc: Node


## Stand-in for Timeline: 0.1 px per tick, no grid helper (120 BPM fallback).
class FakeTimeline:
	var grid_helper = null

	func ticks_to_pixels(ticks: int) -> float:
		return float(ticks) * 0.1

	func pixels_to_ticks(pixels: float) -> int:
		return roundi(pixels * 10.0)


func suite_name() -> String:
	return "Clip fades"


func run_tests() -> void:
	_instance_script = load("res://data/ClipInstance.gd")
	_clip_script = load("res://data/Clip.gd")
	_osc = root.get_node_or_null("AudioEngineOSC")
	_test_set_fades_clamps_and_signals()
	_test_undo()
	_test_serialization_and_copy()
	_test_engine_sync()
	_test_fade_label()
	_test_fade_lengths()
	_test_dragged_fades()
	await _test_handles()


func _make_instance(clip_type: int, duration: int = 3840) -> RefCounted:
	var clip = _clip_script.new("c")
	clip.type = clip_type
	var inst = _instance_script.new("i", "c")
	inst.clip = clip
	inst.duration_ticks = duration
	return inst


func _test_set_fades_clamps_and_signals() -> void:
	var inst = _make_instance(CLIP_AUDIO, 1000)
	var seen: Array = []
	inst.fades_changed.connect(func(a: int, b: int) -> void: seen.append([a, b]))
	var modified := [0]
	inst.instance_modified.connect(func() -> void: modified[0] += 1)
	inst.set_fades(200, 300)
	_assert(inst.fade_in_ticks == 200 and inst.fade_out_ticks == 300, "set_fades stores both lengths")
	_assert(seen == [[200, 300]], "fades_changed carries the new lengths: %s" % [seen])
	_assert(modified[0] == 1, "set_fades emits instance_modified")
	inst.set_fades(200, 300)
	_assert(seen.size() == 1, "an unchanged set_fades emits nothing")
	inst.set_fades(-50, 100)
	_assert(inst.fade_in_ticks == 0, "a negative fade clamps to 0")
	inst.set_fades(5000, 0)
	_assert(inst.fade_in_ticks == 1000, "a fade clamps to the instance length")
	inst.set_fades(700, 600)
	_assert(inst.fade_in_ticks == 700 and inst.fade_out_ticks == 300,
			"the sum clamps to the instance length (fade-out gives way): %d/%d" % [inst.fade_in_ticks, inst.fade_out_ticks])


func _test_undo() -> void:
	var inst = _make_instance(CLIP_AUDIO, 1000)
	inst.set_fades(100, 0)
	var old: Array = inst.get_fades()
	inst.set_fades(400, 250)
	var cmd = PropertyCommand.new("Fade In", inst, "set_fades", old, inst.get_fades()).set_unpack_array()
	cmd.undo()
	_assert(inst.get_fades() == [100, 0], "undo restores both fades in one step: %s" % [inst.get_fades()])
	cmd.do()
	_assert(inst.get_fades() == [400, 250], "redo reapplies them")


func _test_serialization_and_copy() -> void:
	var inst = _make_instance(CLIP_AUDIO)
	inst.set_fades(480, 960)
	var restored = _instance_script.from_json(inst.to_json())
	_assert(restored.fade_in_ticks == 480 and restored.fade_out_ticks == 960, "fades survive save/load")
	var copy = _make_instance(CLIP_AUDIO)
	copy.copy_overrides_from(inst)
	_assert(copy.fade_in_ticks == 480 and copy.fade_out_ticks == 960, "copy_overrides_from carries the fades")


func _fade_sends() -> Array:
	return _osc._pending_sends.filter(func(item) -> bool: return str(item.address).ends_with("/set_fades"))


func _test_engine_sync() -> void:
	_assert(_osc != null, "setup: AudioEngineOSC autoload present")
	if _osc == null:
		return
	var track = load("res://data/Track.gd").new(5)
	var inst = _make_instance(CLIP_AUDIO)
	inst.track = track
	_osc._pending_sends.clear()
	inst.set_fades(10, 20)
	_assert(_fade_sends().is_empty(), "nothing is sent while the track is disconnected")

	track._is_connected = true
	inst.set_fades(240, 480)
	var sent := _fade_sends()
	_assert(sent.size() == 1 and sent[0].address == "/track/5/instance/i/set_fades" \
			and sent[0].args == [240, 480], "set_fades sends /track/5/instance/i/set_fades [240, 480]: %s" % [sent])

	_osc._pending_sends.clear()
	track._sync_clip_instance_to_engine(inst)
	sent = _fade_sends()
	_assert(sent.size() == 1 and sent[0].args == [240, 480], "the instance sync sends its fades")

	var plain = _make_instance(CLIP_AUDIO)
	plain.id = "p"
	plain.track = track
	_osc._pending_sends.clear()
	track._sync_clip_instance_to_engine(plain)
	_assert(_fade_sends().is_empty(), "an unfaded instance syncs no set_fades")
	track._is_connected = false
	_osc._pending_sends.clear()


func _test_fade_label() -> void:
	var label: GDScript = load("res://arranger/timeline/clip/FadeLabel.gd")
	_assert(label.text("in", 0.0) == "Fade in 0 ms", "0 ms: %s" % label.text("in", 0.0))
	_assert(label.text("in", 0.12) == "Fade in 120 ms", "120 ms: %s" % label.text("in", 0.12))
	_assert(label.text("out", 0.999) == "Fade out 999 ms", "999 ms: %s" % label.text("out", 0.999))
	_assert(label.text("out", 1.0) == "Fade out 1.00 s", "1.00 s: %s" % label.text("out", 1.0))
	_assert(label.text("out", 1.25) == "Fade out 1.25 s", "1.25 s: %s" % label.text("out", 1.25))
	_assert(label.text("in", 12.5) == "Fade in 12.50 s", "12.5 s: %s" % label.text("in", 12.5))
	# Spec 062: the curve shape shared by the arranger and the audio view.
	var rising: PackedVector2Array = label.curve_points(10.0, 110.0, true, 0.0, 50.0)
	_assert(rising.size() == label.CURVE_POINTS + 1, "a curve has CURVE_POINTS segments")
	_assert(rising[0] == Vector2(10.0, 50.0) and rising[-1].is_equal_approx(Vector2(110.0, 0.0)),
			"a fade-in rises from silence (bottom) at x0 to full (top) at x1")
	var falling: PackedVector2Array = label.curve_points(0.0, 100.0, false, 0.0, 50.0)
	_assert(falling[0] == Vector2(0.0, 0.0) and falling[-1].is_equal_approx(Vector2(100.0, 50.0)),
			"a fade-out falls from full to silence")
	_assert(rising[12].y < 25.0, "the quarter sine is above the straight line at the midpoint")


## Spec 059: field text, parsing and tick/second conversion for the inspector fade fields.
func _test_fade_lengths() -> void:
	var label: GDScript = load("res://arranger/timeline/clip/FadeLabel.gd")
	_assert(label.length_text(0.25) == "250 ms", "250 ms: %s" % label.length_text(0.25))
	_assert(label.length_text(1.5) == "1.50 s", "1.50 s: %s" % label.length_text(1.5))
	_assert(label.length_text(0.9996) == "1.00 s", "rounding up to a second switches to seconds")
	_assert(is_equal_approx(label.parse_seconds("100"), 0.1), "a bare number is milliseconds")
	_assert(is_equal_approx(label.parse_seconds("0.5 s"), 0.5), "'0.5 s' is half a second")
	_assert(is_equal_approx(label.parse_seconds("250ms"), 0.25), "'250ms' is 0.25 s")
	_assert(is_equal_approx(label.parse_seconds(" 2S "), 2.0), "unit is case-insensitive")
	_assert(is_equal_approx(label.parse_seconds("0"), 0.0), "zero is valid")
	for bad in ["", "abc", "-5", "ms", "1.2.3 s"]:
		_assert(is_nan(label.parse_seconds(bad)), "'%s' is rejected" % bad)

	var project = load("res://data/Project.gd").new()
	project.tempo = 120.0
	var inst = _make_instance(CLIP_AUDIO, 7680)
	inst.start_ticks = 960
	inst.set_fades(480, 1920)
	_assert(is_equal_approx(label.seconds_of(inst, "in", project), 0.25), "480 ticks at 120 BPM is 0.25 s")
	_assert(is_equal_approx(label.seconds_of(inst, "out", project), 1.0), "1920 ticks at 120 BPM is 1 s")
	_assert(label.ticks_of(inst, "in", 0.25, project) == 480, "0.25 s back to 480 ticks")
	_assert(label.ticks_of(inst, "out", 1.0, project) == 1920, "1 s back to 1920 ticks")

	# A tempo change at tick 3840 (bar 2) to 60 BPM: the fade-out at the end runs at 60 BPM.
	project.tempo_map.add_point(0, 120.0)
	project.tempo_map.add_point(3840, 60.0)
	var out_s: float = label.seconds_of(inst, "out", project)
	_assert(is_equal_approx(out_s, 2.0), "the fade-out measured at 60 BPM: %s s" % out_s)
	_assert(label.ticks_of(inst, "out", out_s, project) == 1920, "round trip across the tempo change")
	_assert(label.ticks_of(inst, "in", label.seconds_of(inst, "in", project), project) == 480,
			"fade-in round trip at 120 BPM")


func _test_dragged_fades() -> void:
	var tc: GDScript = load("res://arranger/timeline/clip/TimelineClip.gd")
	_assert(tc.dragged_fades("in", [100, 300], 200, 1000) == Vector2i(300, 300), "drag lengthens the fade-in")
	_assert(tc.dragged_fades("in", [100, 300], 5000, 1000) == Vector2i(700, 300),
			"a fade-in dragged past the fade-out stops at it")
	_assert(tc.dragged_fades("in", [100, 300], -500, 1000) == Vector2i(0, 300), "a fade stops at zero")
	_assert(tc.dragged_fades("out", [100, 300], -200, 1000) == Vector2i(100, 500),
			"dragging the fade-out handle left lengthens it")
	_assert(tc.dragged_fades("out", [100, 300], -5000, 1000) == Vector2i(100, 900),
			"a fade-out dragged past the fade-in stops at it")


func _test_handles() -> void:
	var audio = _make_instance(CLIP_AUDIO)  # 3840 ticks = 384 px
	var ui: Control = (load(CLIP_SCENE) as PackedScene).instantiate()
	root.add_child(ui)
	ui.bind_to_clip_instance(audio, FakeTimeline.new())
	ui.size = Vector2(384, 80)
	await process_frame
	_assert(ui.get_node_or_null("%FadeOverlay") != null, "the clip scene has a FadeOverlay")

	_assert(ui.fade_handle_rects().is_empty(), "no handles on an unhovered clip without fades")
	ui.set_hovered(true)
	var rects: Dictionary = ui.fade_handle_rects()
	_assert(rects.has("in") and rects.has("out"), "both handles show on hover")
	var below := Vector2(2.0, 70.0)
	_assert(ui._fade_handle_at(below) == "" and ui._get_edge_at_position(below) == "left",
			"a press on the edge below the handle is a resize, not a fade drag")
	_assert(ui._fade_handle_at((rects["in"] as Rect2).get_center()) == "in", "a press on the handle grabs the fade-in")
	_assert(ui._fade_handle_at((rects["out"] as Rect2).get_center()) == "out", "a press on the right handle grabs the fade-out")
	ui.set_hovered(false)

	audio.set_fades(960, 0)
	rects = ui.fade_handle_rects()
	_assert(rects.has("in") and not rects.has("out"), "a set fade shows its handle without hover")
	_assert(absf((rects["in"] as Rect2).get_center().x - 96.0) < 0.5, "the handle sits at the fade's end")
	_assert(ui.fade_tooltip_text("in") == "Fade in 500 ms", "tooltip at 120 BPM: %s" % ui.fade_tooltip_text("in"))

	var midi = _make_instance(CLIP_MIDI)
	midi.fade_in_ticks = 960
	ui.bind_to_clip_instance(midi, FakeTimeline.new())
	ui.set_hovered(true)
	_assert(ui.fade_handle_rects().is_empty(), "MIDI clips show no fade handles")
	ui.queue_free()
	await process_frame
