# PeakFileWriter.gd
# Builds synthetic engine peak files (format v2) for the slicing tests (spec 060). Not a test
# itself. Level 0 holds the given blocks; one coarser level follows so the file looks like the
# engine's. Load with load("res://tests/fixtures/PeakFileWriter.gd").
extends RefCounted


## Write `path`. `blocks` holds one PackedVector3Array per channel of (min, max, rms) per level-0
## block. `width` is the texture width in texels.
static func write(path: String, blocks: Array, sample_rate: int = 48000, complete: bool = true,
		width: int = 4096, base_block: int = 64) -> void:
	var channels := blocks.size()
	var n0: int = (blocks[0] as PackedVector3Array).size()
	var n1 := (n0 + 1) / 2
	var rows0 := maxi(1, ceili(float(n0) / width))
	var rows1 := maxi(1, ceili(float(n1) / width))
	var total_rows := rows0 + rows1
	var header := PackedByteArray()
	header.resize(64)
	var magic := "SONAPK02".to_ascii_buffer()
	for i in magic.size():
		header[i] = magic[i]
	header.encode_u16(8, 2)
	header.encode_u16(10, channels)
	header.encode_u32(12, sample_rate)
	header.encode_u64(16, n0 * base_block)
	header.encode_u32(24, base_block)
	header.encode_u16(28, 2)
	header.encode_u16(30, width)
	header[48] = 1 if complete else 0
	var table := PackedByteArray()
	table.resize(32)
	table.encode_u64(0, n0)
	table.encode_u32(8, 0)
	table.encode_u32(12, rows0)
	table.encode_u64(16, n1)
	table.encode_u32(24, rows0)
	table.encode_u32(28, rows1)
	var plane_bytes := total_rows * width * 8
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_buffer(header)
	f.store_buffer(table)
	for ch in channels:
		var src: PackedVector3Array = blocks[ch]
		var plane_a := PackedByteArray()
		plane_a.resize(plane_bytes)
		for b in n0:
			plane_a.encode_half(b * 8, src[b].x)
			plane_a.encode_half(b * 8 + 2, src[b].y)
			plane_a.encode_half(b * 8 + 4, src[b].z)
		var plane_b := PackedByteArray()
		plane_b.resize(plane_bytes)
		f.store_buffer(plane_a)
		f.store_buffer(plane_b)
	f.close()


## One channel of blocks from per-block amplitudes: min -a, max a, rms a * 0.7.
static func blocks_from_amps(amps: PackedFloat32Array) -> PackedVector3Array:
	var out := PackedVector3Array()
	out.resize(amps.size())
	for i in amps.size():
		out[i] = Vector3(-amps[i], amps[i], amps[i] * 0.7)
	return out
