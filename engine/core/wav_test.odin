package core

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"

// Tests for the WAV writer/reader and for RENDER. Outputs go under build/.

make_channels :: proc(nch, frames: int) -> [][]f64 {
	ch := make([][]f64, nch)
	for c in 0 ..< nch {
		ch[c] = make([]f64, frames)
		for i in 0 ..< frames {ch[c][i] = f64(c + 1) * 0.001234567890123 * f64(i) - 0.5}
	}
	return ch
}

free_channels :: proc(ch: [][]f64) {
	for c in ch {delete(c)}
	delete(ch)
}

@(test)
test_wav_roundtrip_f64 :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	context.allocator = track_begin(&tr)
	defer track_end(t, &tr)

	src := make_channels(2, 1000)
	defer free_channels(src)
	path := "build/test-wav-f64.wav"
	if !testing.expect(t, wav_write(path, src, 48000, .F64), "wav_write failed") {return}
	got, sr, ok := wav_read(path)
	defer wav_free(got)
	if !testing.expect(t, ok, "wav_read failed") {return}
	testing.expect_value(t, sr, 48000)
	if !testing.expect_value(t, len(got), 2) {return}
	for c in 0 ..< 2 {
		if !testing.expect_value(t, len(got[c]), 1000) {return}
		for i in 0 ..< 1000 {
			if got[c][i] != src[c][i] {testing.expectf(t, false, "ch %d frame %d: %v != %v", c, i, got[c][i], src[c][i]); return}
		}
	}
}

@(test)
test_wav_roundtrip_f32 :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	context.allocator = track_begin(&tr)
	defer track_end(t, &tr)

	src := make_channels(2, 1000)
	defer free_channels(src)
	path := "build/test-wav-f32.wav"
	if !testing.expect(t, wav_write(path, src, 44100, .F32), "wav_write failed") {return}
	got, sr, ok := wav_read(path)
	defer wav_free(got)
	if !testing.expect(t, ok, "wav_read failed") {return}
	testing.expect_value(t, sr, 44100)
	if !testing.expect_value(t, len(got), 2) {return}
	for c in 0 ..< 2 {
		if !testing.expect_value(t, len(got[c]), 1000) {return}
		for i in 0 ..< 1000 {
			d := got[c][i] - src[c][i]
			if d > 1e-7 || d < -1e-7 {testing.expectf(t, false, "ch %d frame %d: %v vs %v", c, i, got[c][i], src[c][i]); return}
		}
	}
}

read_u32le :: proc(b: []byte, off: int) -> u32 {
	return u32(b[off]) | u32(b[off + 1]) << 8 | u32(b[off + 2]) << 16 | u32(b[off + 3]) << 24
}

// The bytes of a written file must be a well-formed RIFF with the sizes patched.
@(test)
test_wav_header_sizes :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	context.allocator = track_begin(&tr)
	defer track_end(t, &tr)

	src := make_channels(2, 1000)
	defer free_channels(src)
	for format in Wav_Format {
		bps := 4 if format == .F32 else 8
		path := "build/test-wav-header.wav"
		if !testing.expect(t, wav_write(path, src, 48000, format)) {return}
		b, err := os.read_entire_file(path, context.allocator)
		if !testing.expect(t, err == nil) {return}
		defer delete(b)
		data_bytes := 2 * 1000 * bps
		testing.expect_value(t, len(b), 56 + data_bytes)
		testing.expect_value(t, string(b[0:4]), "RIFF")
		testing.expect_value(t, read_u32le(b, 4), u32(len(b) - 8))
		testing.expect_value(t, string(b[8:16]), "WAVEfmt ")
		testing.expect_value(t, read_u32le(b, 16), 16)
		testing.expect_value(t, u16(b[20]) | u16(b[21]) << 8, 3) // IEEE float
		testing.expect_value(t, u16(b[22]) | u16(b[23]) << 8, 2) // channels
		testing.expect_value(t, read_u32le(b, 24), 48000)
		testing.expect_value(t, read_u32le(b, 28), u32(48000 * 2 * bps)) // byte rate
		testing.expect_value(t, u16(b[32]) | u16(b[33]) << 8, u16(2 * bps)) // block align
		testing.expect_value(t, u16(b[34]) | u16(b[35]) << 8, u16(bps * 8))
		testing.expect_value(t, string(b[36:40]), "fact")
		testing.expect_value(t, read_u32le(b, 44), 1000)
		testing.expect_value(t, string(b[48:52]), "data")
		testing.expect_value(t, read_u32le(b, 52), u32(data_bytes))
	}
}

@(test)
test_wav_read_rejects_garbage :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	context.allocator = track_begin(&tr)
	defer track_end(t, &tr)

	_, _, ok := wav_read("build/does-not-exist.wav")
	testing.expect(t, !ok)
	f, _ := os.create("build/test-garbage.wav")
	os.write_string(f, "RIFF....WAVEjunk")
	os.close(f)
	_, _, ok2 := wav_read("build/test-garbage.wav")
	testing.expect(t, !ok2)
}

// ---------------------------------------------------------------- RENDER

render_cmd :: proc(h: ^Harness, rid: u64, until: i64, path: string, format: u8 = 1) {
	control_handle_command(&h.c, rid, Cmd_Render{until = until, path = path, format = format})
}

offline_harness :: proc(h: ^Harness) {
	harness_init(h, {engine = {sample_rate = 48000, block_size = BS, num_outputs = 2}, offline = true})
}

@(test)
test_render_ramp :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	context.allocator = track_begin(&tr)
	defer track_end(t, &tr)
	h: Harness
	offline_harness(&h)
	defer harness_destroy(&h)
	if !load_fixture(t, &h) {return}

	new_node(&h, 2, 1, "fixture_ramp", time = 100)
	expect_ok(t, &h, 2)
	control_handle_command(&h.c, 3, Cmd_Free_Node{node_id = 1, time = 4000})
	expect_ok(t, &h, 3)
	render_cmd(&h, 4, 4800, "build/test-render.wav")
	expect_ok(t, &h, 4)

	got, sr, ok := wav_read("build/test-render.wav")
	defer wav_free(got)
	if !testing.expect(t, ok, "wav_read failed") {return}
	testing.expect_value(t, sr, 48000)
	if !testing.expect_value(t, len(got), 2) {return}
	if !testing.expect_value(t, len(got[0]), 4800) {return}
	testing.expect_value(t, got[0][100], 100.0)
	testing.expect_value(t, got[0][3999], 3999.0)
	testing.expect_value(t, got[0][4000], 0.0)
	testing.expect_value(t, got[0][99], 0.0)
	testing.expect_value(t, h.c.engine.sample_time, i64(4800))
	// Garbage was reclaimed during the render.
	testing.expect_value(t, len(h.c.nodes), 0)
}

@(test)
test_render_not_offline :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	context.allocator = track_begin(&tr)
	defer track_end(t, &tr)
	h: Harness
	harness_init(&h)
	defer harness_destroy(&h)

	render_cmd(&h, 7, 1000, "build/test-not-offline.wav")
	expect_error(t, &h, 7, .not_offline, 0)
	testing.expect_value(t, h.c.engine.sample_time, i64(0))
}

@(test)
test_render_two_stage :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	context.allocator = track_begin(&tr)
	defer track_end(t, &tr)
	h: Harness
	offline_harness(&h)
	defer harness_destroy(&h)
	if !load_fixture(t, &h) {return}

	new_node(&h, 2, 1, "fixture_ramp", time = 0)
	expect_ok(t, &h, 2)
	render_cmd(&h, 3, 1024, "build/test-render-a.wav")
	expect_ok(t, &h, 3)
	render_cmd(&h, 4, 2048, "build/test-render-b.wav")
	expect_ok(t, &h, 4)

	a, _, oka := wav_read("build/test-render-a.wav")
	defer wav_free(a)
	b, _, okb := wav_read("build/test-render-b.wav")
	defer wav_free(b)
	if !testing.expect(t, oka && okb) {return}
	if !testing.expect_value(t, len(a[0]), 1024) {return}
	if !testing.expect_value(t, len(b[0]), 1024) {return}
	testing.expect_value(t, a[0][0], 0.0)
	testing.expect_value(t, a[0][1023], 1023.0)
	testing.expect_value(t, b[0][0], 1024.0)
	testing.expect_value(t, b[0][1023], 2047.0)
}

@(test)
test_render_partial_block :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	context.allocator = track_begin(&tr)
	defer track_end(t, &tr)
	h: Harness
	offline_harness(&h)
	defer harness_destroy(&h)
	if !load_fixture(t, &h) {return}

	new_node(&h, 2, 1, "fixture_ramp", time = 0)
	expect_ok(t, &h, 2)
	render_cmd(&h, 3, 1000, "build/test-render-1000.wav", 0) // f32
	expect_ok(t, &h, 3)
	got, _, ok := wav_read("build/test-render-1000.wav")
	defer wav_free(got)
	if !testing.expect(t, ok) {return}
	if !testing.expect_value(t, len(got[0]), 1000) {return}
	testing.expect_value(t, got[0][999], 999.0)
	// The engine finished the partial block: 1000 is not a multiple of BS (64).
	testing.expect_value(t, h.c.engine.sample_time, i64(1024))
	// A follow-on render until 1100 starts at 1024 and writes 76 frames.
	render_cmd(&h, 4, 1100, "build/test-render-1100.wav", 0)
	expect_ok(t, &h, 4)
	g2, _, ok2 := wav_read("build/test-render-1100.wav")
	defer wav_free(g2)
	if !testing.expect(t, ok2) {return}
	if !testing.expect_value(t, len(g2[0]), 76) {return}
	testing.expect_value(t, g2[0][0], 1024.0)
}

@(test)
test_render_until_before_start :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	context.allocator = track_begin(&tr)
	defer track_end(t, &tr)
	h: Harness
	offline_harness(&h)
	defer harness_destroy(&h)

	render_cmd(&h, 3, 0, "build/test-render-empty.wav")
	expect_ok(t, &h, 3)
	got, sr, ok := wav_read("build/test-render-empty.wav")
	defer wav_free(got)
	if !testing.expect(t, ok) {return}
	testing.expect_value(t, sr, 48000)
	if testing.expect_value(t, len(got), 2) {testing.expect_value(t, len(got[0]), 0)}
	testing.expect_value(t, h.c.engine.sample_time, i64(0))
}

@(test)
test_render_unwritable_path :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	context.allocator = track_begin(&tr)
	defer track_end(t, &tr)
	h: Harness
	offline_harness(&h)
	defer harness_destroy(&h)

	path := "build/no-such-dir/out.wav"
	render_cmd(&h, 5, 1000, path)
	msg, ok := expect_error(t, &h, 5, .io_error, 0)
	if ok {testing.expectf(t, strings.contains(msg, path), "message %q does not name the path", msg)}
	testing.expect_value(t, h.c.engine.sample_time, i64(0)) // nothing rendered
}

// Memory stays bounded: the writer streams block by block (a tracking allocator
// would show a leak or the peak; this checks the peak against the render size).
@(test)
test_render_streams :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	context.allocator = track_begin(&tr)
	defer track_end(t, &tr)
	h: Harness
	offline_harness(&h)
	defer harness_destroy(&h)

	render_cmd(&h, 3, 4_000_000, "build/test-render-long.wav") // 4M frames x 2 ch x 8 B = 64 MB of audio
	expect_ok(t, &h, 3)
	testing.expectf(t, tr.peak_memory_allocated < 4 << 20, "peak %d bytes: render is not streaming", tr.peak_memory_allocated)
	b, err := os.read_entire_file("build/test-render-long.wav", context.allocator)
	if !testing.expect(t, err == nil) {return}
	defer delete(b)
	testing.expect_value(t, len(b), 56 + 4_000_000 * 16)
	testing.expect_value(t, read_u32le(b, 52), u32(4_000_000 * 16))
	testing.expect_value(t, read_u32le(b, 4), u32(len(b) - 8))
}
