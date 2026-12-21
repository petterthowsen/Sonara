# test_clip_slice.gd
# Spec 060: ClipSliceActions. Mapping an instance to the blocks it plays (offset, reverse,
# stretch mode), detection results back to song ticks, pieces with their fades, Close gaps, and
# the one-step replacement with undo (REQ-006, REQ-008 - REQ-010).
#
# Scripts that reference autoloads are loaded at run time rather than named as global classes.
# Run: godot --headless --path Godot -s tests/test_clip_slice.gd -- --test
extends TestBase

const CLIP_AUDIO := 0  # Clip.ClipType.AUDIO
const RAW := 0      # Clip.StretchMode.RAW
const REPITCH := 1  # Clip.StretchMode.REPITCH
const RATE := 48000
const BLOCK := 64

var _project_script: GDScript
var _track_script: GDScript
var _instance_script: GDScript
var _slice: GDScript
var _writer: GDScript
var _recorded: Array = []
var _dir := ""
## Two seconds: burst A at 0.25-0.45 s, burst B at 1.25-1.45 s, silence elsewhere.
var _path := ""
var _data: Object = null


func suite_name() -> String:
	return "Clip slice"


func run_tests() -> void:
	_project_script = load("res://data/Project.gd")
	_track_script = load("res://data/Track.gd")
	_instance_script = load("res://data/ClipInstance.gd")
	_slice = load("res://history/ClipSliceActions.gd")
	_writer = load("res://tests/fixtures/PeakFileWriter.gd")
	var util: GDScript = load("res://history/HistoryUtil.gd")
	util.test_recorder = func(cmd) -> void: _recorded.append(cmd)
	_dir = OS.get_cache_dir().path_join("sonara_test_clip_slice")
	DirAccess.make_dir_recursive_absolute(_dir)
	_path = _dir.path_join("bursts.swp")
	_writer.write(_path, [_writer.blocks_from_amps(_bursts())], RATE)
	_data = load("res://support/waveform/WaveformData.gd").new()
	_assert(_data.load_file(_path), "synthetic peak file loads")

	_test_only_played_part_is_analysed()
	_test_reversed_instance_mirrors()
	_test_stretch_modes_map_ticks()
	_test_cuts_to_ranges()
	_test_pieces_cover_same_source()
	_test_edge_fades_by_mode()
	_test_close_gaps()
	_test_apply_and_undo()

	util.test_recorder = Callable()
	DirAccess.remove_absolute(_path)
	DirAccess.remove_absolute(_dir)


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

func _block_of(seconds: float) -> int:
	return roundi(seconds * RATE / BLOCK)


func _bursts() -> PackedFloat32Array:
	var amps := PackedFloat32Array()
	amps.resize(_block_of(2.0))
	for i in amps.size():
		var t := float(i * BLOCK) / RATE
		var sounding := (t >= 0.25 and t < 0.45) or (t >= 1.25 and t < 1.45)
		amps[i] = 0.5 if sounding else 0.0
	return amps


## A project at 120 BPM with one track holding an instance of the burst file.
## Repitch at 120 BPM and Raw at 120 BPM both play 25 source frames per tick.
func _setup(start: int, offset: int, duration: int, mode: int = REPITCH, bpm: float = 120.0) -> Dictionary:
	var project: Object = _project_script.new()
	project.tempo = 120.0
	var track: Object = _track_script.new(2)
	var clip: Object = project.create_clip("Bursts", CLIP_AUDIO)
	clip.content_length_ticks = 3840
	clip.stretch_mode = mode
	clip.recorded_bpm = bpm
	clip.audio_source.data = _data
	project.add_clip(clip)
	var inst: Object = track.create_clip_instance(clip, start, duration)
	inst.clip_offset = offset
	return {"project": project, "track": track, "inst": inst}


func _settings(extra: Dictionary = {}) -> Dictionary:
	var s := AudioSlicer.default_settings()
	s.merge(extra, true)
	return s


## Strip-silence ranges of `inst` in song ticks.
func _strip_ticks(inst: Object, project: Object, settings: Dictionary) -> Array:
	var info: Dictionary = _slice.played_blocks(inst, project)
	var env: Dictionary = _slice.read_envelope(info)
	var ranges := AudioSlicer.strip_silence(env.peak, info.block_seconds, settings)
	return _slice.ranges_to_ticks(inst, info, ranges)


func _typed_ranges(ranges: Array) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	for r in ranges:
		out.append(r)
	return out


func _sorted(track: Object) -> Array:
	var out: Array = track.clip_instances.duplicate()
	out.sort_custom(func(a, b): return a.start_ticks < b.start_ticks)
	return out


func _near(a: int, b: float, tol: float) -> bool:
	return absf(float(a) - b) <= tol


# ---------------------------------------------------------------------------
# Mapping
# ---------------------------------------------------------------------------

func _test_only_played_part_is_analysed() -> void:
	# The second half of the file: offset 1 s (1920 ticks at 25 frames per tick), length 1 s.
	var s := _setup(3840, 1920, 1920)
	var info: Dictionary = _slice.played_blocks(s.inst, s.project)
	_assert(is_equal_approx(info.frames_per_tick, 25.0), "25 source frames per tick")
	_assert(info.first_block == _block_of(1.0) and info.block_count == _block_of(1.0),
			"the played blocks are the second half: %d + %d" % [info.first_block, info.block_count])
	var ticks := _strip_ticks(s.inst, s.project, _settings({"pre_roll_ms": 0.0, "release_ms": 0.0}))
	_assert(ticks.size() == 1, "only burst B is found, nothing from the first half: %s" % [ticks])
	if ticks.size() == 1:
		# Burst B at 1.25 s plays 0.25 s (480 ticks) after the instance start.
		_assert(_near(ticks[0].x, 3840 + 480, 4) and _near(ticks[0].y, 3840 + 864, 4),
				"burst B at song ticks 4320-4704 (within 2 ms): %s" % [ticks[0]])


func _test_reversed_instance_mirrors() -> void:
	var settings := _settings({"pre_roll_ms": 0.0, "release_ms": 0.0})
	var fwd := _setup(0, 0, 3840)
	var rev := _setup(0, 0, 3840)
	rev.inst.reverse_enabled = true
	var a := _strip_ticks(fwd.inst, fwd.project, settings)
	var b := _strip_ticks(rev.inst, rev.project, settings)
	_assert(a.size() == 2 and b.size() == 2, "two bursts each way: %s / %s" % [a, b])
	if a.size() != 2 or b.size() != 2:
		return
	var ok := true
	for i in 2:
		var m: Vector2i = a[1 - i]
		ok = ok and _near(b[i].x, 3840 - m.y, 4) and _near(b[i].y, 3840 - m.x, 4)
	_assert(ok, "the reversed ranges mirror the forward ones: %s / %s" % [a, b])


func _test_stretch_modes_map_ticks() -> void:
	var settings := _settings({"pre_roll_ms": 0.0, "release_ms": 0.0})
	# Repitch with a 60 BPM clip tempo at 120 BPM: 50 frames per tick, burst B at content tick 1200.
	var slow := _setup(960, 0, 1920, REPITCH, 60.0)
	var info: Dictionary = _slice.played_blocks(slow.inst, slow.project)
	_assert(is_equal_approx(info.frames_per_tick, 50.0), "Repitch at 60 BPM: 50 frames per tick")
	var ticks := _strip_ticks(slow.inst, slow.project, settings)
	_assert(ticks.size() == 2 and _near(ticks[1].x, 960 + 1200, 2),
			"Repitch: burst B at song tick 2160: %s" % [ticks])
	# Raw follows the project tempo: 90 BPM gives 48000 * 60 / (90 * 960) = 33.3 frames per tick.
	var raw := _setup(960, 0, 2880, RAW, 60.0)
	raw.project.tempo = 90.0
	info = _slice.played_blocks(raw.inst, raw.project)
	_assert(absf(info.frames_per_tick - 100.0 / 3.0) < 1e-3, "Raw at 90 BPM: 33.3 frames per tick")
	ticks = _strip_ticks(raw.inst, raw.project, settings)
	_assert(ticks.size() == 2 and _near(ticks[1].x, 960 + 1800, 3),
			"Raw: burst B at song tick 2760: %s" % [ticks])


func _test_cuts_to_ranges() -> void:
	var ranges: Array = _slice.cuts_to_ranges(PackedInt32Array([0, 10, 30, 30, 100]), 50)
	_assert(ranges == [Vector2i(0, 10), Vector2i(10, 30), Vector2i(30, 50)],
			"cuts become contiguous ranges; cuts at the edges or repeated are ignored: %s" % [ranges])
	_assert(_slice.cuts_to_ranges(PackedInt32Array(), 50) == [Vector2i(0, 50)], "no cut: one range")


# ---------------------------------------------------------------------------
# Pieces and commands
# ---------------------------------------------------------------------------

func _test_pieces_cover_same_source() -> void:
	var s := _setup(1000, 240, 3000)
	s.inst.gain_offset = -4.0
	s.inst.reverse_enabled = true
	s.inst.muted = true
	var ranges := _typed_ranges([Vector2i(1000, 1500), Vector2i(2000, 2600), Vector2i(3500, 4000)])
	var pieces: Array = _slice.pieces(s.inst, ranges, 10, true, false)
	_assert(pieces.size() == 3, "three pieces")
	var ok := true
	for i in pieces.size():
		var p: Object = pieces[i]
		ok = ok and p.start_ticks == ranges[i].x and p.get_end_ticks() == ranges[i].y
		ok = ok and p.start_ticks - p.clip_offset == s.inst.start_ticks - s.inst.clip_offset
		ok = ok and p.clip == s.inst.clip and p.gain_offset == -4.0 and p.reverse_enabled and p.muted
	_assert(ok, "each piece plays the same source frames at the same ticks, with gain, reverse and mute")


func _test_edge_fades_by_mode() -> void:
	var s := _setup(0, 0, 3840)
	s.inst.set_fades(100, 200)
	var ranges := _typed_ranges([Vector2i(0, 1000), Vector2i(1500, 2500), Vector2i(3000, 3840)])
	var strip: Array = _slice.pieces(s.inst, ranges, 12, true, false)
	_assert(strip[0].get_fades() == [100, 12], "strip: first piece keeps fade-in 100, edge fade-out: %s" % [strip[0].get_fades()])
	_assert(strip[1].get_fades() == [12, 12], "strip: inner piece has the edge fade on both sides: %s" % [strip[1].get_fades()])
	_assert(strip[2].get_fades() == [12, 200], "strip: last piece keeps fade-out 200: %s" % [strip[2].get_fades()])
	var cuts := _typed_ranges([Vector2i(0, 1000), Vector2i(1000, 2500), Vector2i(2500, 3840)])
	var tr: Array = _slice.pieces(s.inst, cuts, 12, false, false)
	_assert(tr[0].get_fades() == [100, 12] and tr[1].get_fades() == [0, 12] and tr[2].get_fades() == [0, 200],
			"transients: fade-out before each cut, none after it: %s %s %s"
			% [tr[0].get_fades(), tr[1].get_fades(), tr[2].get_fades()])
	var short := _typed_ranges([Vector2i(0, 1000), Vector2i(1000, 1010), Vector2i(1010, 3840)])
	var limited: Array = _slice.pieces(s.inst, short, 12, true, false)
	_assert(limited[1].get_fades() == [5, 5], "the edge fade is limited to half the piece: %s" % [limited[1].get_fades()])
	var plain := _setup(0, 0, 3840)
	var none: Array = _slice.pieces(plain.inst, ranges, 0, true, false)
	_assert(none[1].get_fades() == [0, 0], "Edge fade 0: no fade")


func _test_close_gaps() -> void:
	# Three 200 ms parts (384 ticks) with 500 ms (960-tick) gaps, the first 100 ticks in.
	var s := _setup(500, 0, 3840)
	var ranges := _typed_ranges([Vector2i(600, 984), Vector2i(1944, 2328), Vector2i(3288, 3672)])
	var pieces: Array = _slice.pieces(s.inst, ranges, 0, true, true)
	_assert(pieces.size() == 3 and pieces[0].start_ticks == 500 and pieces[1].start_ticks == 884
			and pieces[2].start_ticks == 1268, "pieces back to back from the original start: %s"
			% [pieces.map(func(p): return p.start_ticks)])
	_assert(pieces[1].clip_offset == 1444, "a moved piece still plays its own part of the source")


func _test_apply_and_undo() -> void:
	var s := _setup(0, 0, 3840)
	s.inst.set_fades(100, 200)
	var ticks := _strip_ticks(s.inst, s.project, _settings())
	_assert(ticks.size() == 2 and not _slice.is_unchanged(s.inst, _typed_ranges(ticks)), "two parts to keep")
	var pieces: Array = _slice.pieces(s.inst, _typed_ranges(ticks), 10, true, false)
	var typed := Array(pieces, TYPE_OBJECT, &"RefCounted", _instance_script)
	var cmds: Array = _slice.apply(s.inst, typed)
	_recorded.clear()
	load("res://history/HistoryUtil.gd").record_many("Slice Clips", cmds)
	var now := _sorted(s.track)
	_assert(now.size() == 2 and not now.has(s.inst), "the instance is replaced by its two pieces")
	_assert(_recorded.size() == 1, "one undo step")
	_recorded[0].undo()
	_assert(s.track.clip_instances.size() == 1 and s.track.clip_instances[0] == s.inst
			and s.inst.get_fades() == [100, 200], "undo restores the original instance")
	_recorded[0].do()
	_assert(_sorted(s.track).size() == 2, "redo slices again")
	_assert(_slice.is_unchanged(s.inst, _typed_ranges([Vector2i(0, 3840)])), "one range over everything is no change")
	_assert(_slice.is_unchanged(s.inst, _typed_ranges([])), "no range (all silent) leaves the instance alone")
