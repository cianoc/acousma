package harness

import "core:fmt"
import "core:testing"
import "engine:core"

fixture_path :: proc() -> cstring {
	return fmt.ctprintf("build/fixtures/fixture.%s", core.dylib_ext())
}

// Index of the descriptor named `name`, or -1.
find_def :: proc(lib: rawptr, name: string) -> i32 {
	for i in 0 ..< ah_num_defs(lib) {
		info: Def_Info
		if ah_def_info(lib, i, &info) == 0 && string(info.name) == name {return i}
	}
	return -1
}

@(test)
test_harness_runs_fixture :: proc(t: ^testing.T) {
	lib := ah_open(fixture_path(), 48000, 64)
	testing.expectf(t, lib != nil, "ah_open: %s", ah_last_error())
	if lib == nil {return}
	defer ah_close(lib)
	testing.expect_value(t, ah_num_defs(lib), 2)
	def := find_def(lib, "fixture_level")
	testing.expect(t, def >= 0)
	info: Def_Info
	testing.expect_value(t, ah_def_info(lib, def, &info), 0)
	testing.expect_value(t, info.num_params, 1)
	testing.expect_value(t, info.num_out, 1)
	testing.expect_value(t, string(info.params[0].name), "level")

	inst := ah_new(lib, def)
	testing.expect(t, inst != nil)
	if inst == nil {return}
	defer ah_free(inst)
	testing.expect_value(t, ah_start(inst, 0, 0, 0, nil, nil), 0)

	FRAMES :: 1000
	out := make([]f64, FRAMES)
	defer delete(out)
	outs := [1][^]f64{raw_data(out)}
	pos := [1]i64{300}
	param := [1]u16{0}
	val := [1]f64{0.25}
	frac := [1]f32{0}
	n := ah_run(inst, FRAMES, 64, nil, raw_data(outs[:]), 1, raw_data(pos[:]), raw_data(param[:]), raw_data(val[:]), raw_data(frac[:]))
	testing.expectf(t, n == FRAMES, "ah_run returned %d: %s", n, ah_last_error())
	bad := 0
	for i in 0 ..< FRAMES {
		want := i < 300 ? 0.5 : 0.25
		if out[i] != want {bad += 1}
	}
	testing.expectf(t, bad == 0, "%d samples differ (out[299] = %v, out[300] = %v)", bad, out[299], out[300])
}

@(test)
test_harness_start_offset :: proc(t: ^testing.T) {
	lib := ah_open(fixture_path(), 48000, 64)
	testing.expectf(t, lib != nil, "ah_open: %s", ah_last_error())
	if lib == nil {return}
	defer ah_close(lib)
	inst := ah_new(lib, find_def(lib, "fixture_level"))
	testing.expect(t, inst != nil)
	if inst == nil {return}
	defer ah_free(inst)
	testing.expect_value(t, ah_start(inst, 10, 0, 0, nil, nil), 0)

	FRAMES :: 200
	out := make([]f64, FRAMES)
	defer delete(out)
	for &x in out {x = 99}
	outs := [1][^]f64{raw_data(out)}
	n := ah_run(inst, FRAMES, 64, nil, raw_data(outs[:]), 0, nil, nil, nil, nil)
	testing.expectf(t, n == FRAMES, "ah_run returned %d: %s", n, ah_last_error())
	for i in 0 ..< FRAMES {
		want := i < 10 ? 0.0 : 0.5
		if out[i] != want {
			testing.expectf(t, false, "out[%d] = %v, want %v", i, out[i], want)
			break
		}
	}
}

@(test)
test_harness_errors :: proc(t: ^testing.T) {
	testing.expect(t, ah_open("build/fixtures/does-not-exist.dylib", 48000, 64) == nil)
	testing.expect(t, len(string(ah_last_error())) > 0)
	lib := ah_open(fixture_path(), 48000, 64)
	if lib == nil {return}
	defer ah_close(lib)
	testing.expect(t, ah_new(lib, 5) == nil)
	info: Def_Info
	testing.expect(t, ah_def_info(lib, -1, &info) < 0)
	inst := ah_new(lib, 0)
	defer ah_free(inst)
	// Running before start, or with a block size that is not a power of two, is an error.
	out := make([]f64, 64)
	defer delete(out)
	outs := [1][^]f64{raw_data(out)}
	testing.expect(t, ah_run(inst, 64, 64, nil, raw_data(outs[:]), 0, nil, nil, nil, nil) < 0)
	ah_start(inst, 0, 0, 0, nil, nil)
	testing.expect(t, ah_run(inst, 64, 48, nil, raw_data(outs[:]), 0, nil, nil, nil, nil) < 0)
	// Unsorted events are refused.
	pos := [2]i64{20, 10}
	param := [2]u16{0, 0}
	val := [2]f64{1, 2}
	testing.expect(t, ah_run(inst, 64, 64, nil, raw_data(outs[:]), 2, raw_data(pos[:]), raw_data(param[:]), raw_data(val[:]), nil) < 0)
}

@(test)
test_harness_block_size :: proc(t: ^testing.T) {
	// The block size given to ah_open is the Load_Env.block_size descriptors are loaded with.
	lib := ah_open(fixture_path(), 48000, 128)
	testing.expectf(t, lib != nil, "ah_open: %s", ah_last_error())
	if lib == nil {return}
	defer ah_close(lib)
	testing.expect_value(t, ah_block_size(lib), 128)
	testing.expect_value(t, ah_block_size(nil), 0)
	// It must be a power of two.
	testing.expect(t, ah_open(fixture_path(), 48000, 48) == nil)
	testing.expect(t, ah_open(fixture_path(), 48000, 0) == nil)
	testing.expect(t, ah_open(fixture_path(), 48000, -64) == nil)
}

@(test)
test_harness_fft_and_window :: proc(t: ^testing.T) {
	N :: 16
	x: [N]f64
	x[0] = 1
	re, im: [N / 2 + 1]f64
	testing.expect_value(t, ah_fft_real(N, raw_data(x[:]), raw_data(re[:]), raw_data(im[:])), 0)
	for k in 0 ..= N / 2 {testing.expect_value(t, re[k], 1.0)}
	testing.expect(t, ah_fft_real(12, raw_data(x[:]), raw_data(re[:]), raw_data(im[:])) < 0)
	w: [N]f64
	testing.expect_value(t, ah_window_fill(1, N, raw_data(w[:])), 0)
	testing.expect_value(t, w[0], 0.0)
	testing.expect_value(t, w[N / 2], 1.0)
	testing.expect(t, ah_window_fill(7, N, raw_data(w[:])) < 0)
}
