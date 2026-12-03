# test_clip_load_event_order.gd
# The engine's /audiofile/decode/ready (and waveform/ready) for a clip load can reach the UI
# before the /clip/{id}/load_state "loading" status that names the request, because they travel
# on different engine threads. Project holds such early results and applies them once the
# load_state arrives, so a dropped clip still takes its file's length.
#
# Run: godot --headless --path Godot -s tests/test_clip_load_event_order.gd -- --test
extends TestBase

const DURATION_S := 1.35  # 2.7 beats at 120 bpm, not the 4-beat placeholder
const SAMPLE_RATE := 48000


func suite_name() -> String:
	return "Clip load event order"


func run_tests() -> void:
	_test_decode_before_loading_resizes_drop()
	_test_normal_order_still_resizes_drop()
	_test_resized_instance_left_alone()
	_test_failed_request_discards_early_result()
	_test_other_requests_not_held()


## A project with one track and an audio clip dropped on it at the placeholder length, tracked
## the way TimelineTrack._drop_data tracks it.
func _drop() -> Dictionary:
	var project = load("res://data/Project.gd").new()
	project.tempo = 120.0
	var track = project.create_instrument_track("A").track
	var asset = load("res://browser/Asset.gd").new()
	asset.name = "step.wav"
	asset.path = "/tmp/step.wav"
	var clip = project.create_clip_from_asset(asset, Color.WHITE, 0)
	var cmd = load("res://history/commands/ClipInstanceCreateCommand.gd").new(
		track, clip, 0, clip.content_length_ticks, project, false)
	cmd.do()
	project.track_placeholder_instance(clip, cmd)
	return {"project": project, "clip": clip, "cmd": cmd, "inst": cmd.instance,
		"req": "clip:%s:123" % clip.id}


func _expected(project) -> int:
	return int(DURATION_S * 120.0 / 60.0 * float(project.ppq))


func _decode_ready(ctx: Dictionary) -> void:
	var frames := int(DURATION_S * SAMPLE_RATE)
	ctx.project._on_audiofile_decode_ready([ctx.req, "key", 1, frames, SAMPLE_RATE, DURATION_S, frames])


func _waveform_ready(ctx: Dictionary) -> void:
	ctx.project._on_audiofile_waveform_ready([ctx.req, "/tmp/no_such_peaks.swp"])


func _load_state(ctx: Dictionary, state: String) -> void:
	var rate := SAMPLE_RATE if state == "ready" else 0
	ctx.project._on_clip_load_state_received(
		[state, ctx.req, "/tmp/step.wav", "key", rate, 1 if rate else 0, "boom" if state == "failed" else ""],
		"/clip/%s/load_state" % ctx.clip.id)


func _test_decode_before_loading_resizes_drop() -> void:
	var ctx := _drop()
	var placeholder: int = ctx.project.ppq * 4
	_decode_ready(ctx)
	_waveform_ready(ctx)
	_assert(ctx.inst.duration_ticks == placeholder, "early decode is held, not applied yet")
	_load_state(ctx, "loading")
	var expected := _expected(ctx.project)
	_assert(ctx.clip.audio_frames == int(DURATION_S * SAMPLE_RATE), "held decode applied once the request is known")
	_assert(ctx.clip.content_length_ticks == expected, "clip at file length (%d vs %d)" % [ctx.clip.content_length_ticks, expected])
	_assert(ctx.inst.duration_ticks == expected, "dropped instance resized to file length (%d)" % ctx.inst.duration_ticks)
	_assert(ctx.cmd.duration_ticks == expected, "redo keeps the file length")
	_assert(ctx.clip.audio_source.peak_path == "/tmp/no_such_peaks.swp", "held waveform applied after the decode")
	_assert(ctx.project._early_clip_events.is_empty(), "held results released")
	_load_state(ctx, "ready")
	_assert(ctx.inst.duration_ticks == expected and ctx.clip.content_length_ticks == expected, "load_state ready keeps the length")


func _test_normal_order_still_resizes_drop() -> void:
	var ctx := _drop()
	_load_state(ctx, "loading")
	_decode_ready(ctx)
	_assert(ctx.inst.duration_ticks == _expected(ctx.project), "loading-then-decode resizes the drop")
	_assert(ctx.project._early_clip_events.is_empty(), "nothing held when the request is known")


func _test_resized_instance_left_alone() -> void:
	var ctx := _drop()
	_decode_ready(ctx)
	ctx.inst.set_duration(1000)  # the user resized it before the engine answered
	_load_state(ctx, "loading")
	_assert(ctx.clip.content_length_ticks == _expected(ctx.project), "clip still learns its length")
	_assert(ctx.inst.duration_ticks == 1000, "a resized instance keeps the user's length")


func _test_failed_request_discards_early_result() -> void:
	var ctx := _drop()
	_decode_ready(ctx)
	_load_state(ctx, "failed")
	_assert(ctx.clip.audio_frames == 0, "a failed request's early result is not applied")
	_assert(ctx.project._early_clip_events.is_empty(), "and not kept")


func _test_other_requests_not_held() -> void:
	var project = load("res://data/Project.gd").new()
	project._on_audiofile_decode_ready(["device:2:0:1", "key", 1, 100, SAMPLE_RATE, 0.1, 100])
	_assert(project._early_clip_events.is_empty(), "non-clip requests are not held")
	for i in project.MAX_EARLY_CLIP_REQUESTS + 5:
		project._on_audiofile_decode_ready(["clip:gone_%d:1" % i, "key", 1, 100, SAMPLE_RATE, 0.1, 100])
	_assert(project._early_clip_events.size() == project.MAX_EARLY_CLIP_REQUESTS,
		"unclaimed early results are capped (%d)" % project._early_clip_events.size())
