package driver

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import "engine:core"

when ODIN_OS == .Darwin {
	FIXTURE_PATH :: "build/fixtures/fixture.dylib"
} else {
	FIXTURE_PATH :: "build/fixtures/fixture.so"
}

// ---------------------------------------------------------------- helpers

// Counts replies that are not OK (the test fails if any arrive).
Reply_Check :: struct {
	bad: int,
}

check_reply :: proc(c: ^core.Control, request_id: u64, reply: core.Reply) {
	if _, ok := reply.(core.Reply_Ok); !ok {(^Reply_Check)(c.user).bad += 1}
}

// A real-time-style Control (offline = false, as a real-time driver creates it)
// with fixture_ramp running from render sample 0. Channel 0 carries the ramp,
// channel 1 silence.
ramp_control :: proc(t: ^testing.T, c: ^core.Control, rc: ^Reply_Check, block_size: int) -> bool {
	core.control_init(c, {engine = {sample_rate = 48000, block_size = block_size, num_outputs = 2}}, check_reply, rc)
	load, _ := core.make_load_cmd({{FIXTURE_PATH, "fixture_ramp", "fixture_ramp"}}, context.temp_allocator)
	core.control_handle_command(c, 1, load)
	core.control_handle_command(c, 2, core.Cmd_New_Node{node_id = 1, def_name = "fixture_ramp", time = 0})
	return testing.expectf(t, rc.bad == 0, "fixture setup failed (run `make fixtures`): %d bad replies", rc.bad)
}

// `frames` frames rendered block by block straight from rt_tick, interleaved f32.
direct_render :: proc(c: ^core.Control, frames: int) -> []f32 {
	ch := c.engine.cfg.num_outputs
	bs := c.engine.cfg.block_size
	out := make([]f32, frames * ch)
	for f := 0; f < frames; f += bs {
		core.rt_tick(c)
		for i in 0 ..< min(bs, frames - f) {
			for k in 0 ..< ch {out[(f + i) * ch + k] = f32(c.engine.outputs[k][i])}
		}
	}
	return out
}

// A synthetic source: frame n of the stream is (n, -n). Counts render calls.
Counter :: struct {
	next:  int,
	calls: int,
	block: [][]f64,
	mem:   []f64,
}

counter_init :: proc(k: ^Counter, block_size: int) {
	k.mem = make([]f64, 2 * block_size)
	k.block = make([][]f64, 2)
	k.block[0] = k.mem[:block_size]
	k.block[1] = k.mem[block_size:]
}

counter_destroy :: proc(k: ^Counter) {
	delete(k.mem)
	delete(k.block)
}

counter_render :: proc "contextless" (user: rawptr, host_ns: u64) -> [][]f64 {
	k := (^Counter)(user)
	k.calls += 1
	for i in 0 ..< len(k.block[0]) {
		k.block[0][i] = f64(k.next + i)
		k.block[1][i] = -f64(k.next + i)
	}
	k.next += len(k.block[0])
	return k.block
}

// ---------------------------------------------------------------- brief tests

@(test)
test_adapter_matches_direct :: proc(t: ^testing.T) {
	TOTAL :: 20_000
	BS :: 64
	sizes := [?]int{100, 37, 512, 64, 1, 333}

	rc_a, rc_d: Reply_Check
	ca, cd: core.Control
	if !ramp_control(t, &ca, &rc_a, BS) {
		core.control_destroy(&ca)
		return
	}
	defer core.control_destroy(&ca)
	if !ramp_control(t, &cd, &rc_d, BS) {
		core.control_destroy(&cd)
		return
	}
	defer core.control_destroy(&cd)

	a: Adapter
	adapter_init(&a, 2, BS, 48000)
	defer adapter_destroy(&a)

	got := make([]f32, TOTAL * 2)
	defer delete(got)
	done := 0
	for i := 0; done < TOTAL; i += 1 {
		n := min(sizes[i % len(sizes)], TOTAL - done)
		adapter_pull(&a, got[done * 2:][:n * 2], n, control_render, &ca)
		done += n
		testing.expectf(t, a.count < BS, "FIFO holds %d frames after a pull", a.count)
	}

	want := direct_render(&cd, TOTAL)
	defer delete(want)
	mismatches := 0
	for i in 0 ..< len(want) {
		if got[i] != want[i] {
			if mismatches < 5 {testing.expectf(t, false, "sample %d (frame %d ch %d): got %v want %v", i, i / 2, i % 2, got[i], want[i])}
			mismatches += 1
		}
	}
	testing.expect_value(t, mismatches, 0)
	testing.expect_value(t, want[2 * 19_999], f32(19_999)) // the ramp really ran
	testing.expect_value(t, adapter_oversized_callbacks(&a), 0)
}

@(test)
test_adapter_oversize_request :: proc(t: ^testing.T) {
	BS :: 64
	k: Counter
	counter_init(&k, BS)
	defer counter_destroy(&k)
	a: Adapter
	adapter_init(&a, 2, BS, 48000)
	defer adapter_destroy(&a)
	testing.expect_value(t, a.max_callback_frames, DEFAULT_MAX_CALLBACK_FRAMES)

	n := a.max_callback_frames + 1
	out := make([]f32, n * 2)
	defer delete(out)
	for &v in out {v = 7}
	adapter_pull(&a, out, n, counter_render, &k)

	testing.expect_value(t, adapter_oversized_callbacks(&a), 1)
	for i in 0 ..< a.max_callback_frames {
		if out[2 * i] != f32(i) || out[2 * i + 1] != -f32(i) {
			testing.expectf(t, false, "frame %d: got (%v, %v)", i, out[2 * i], out[2 * i + 1])
			break
		}
	}
	testing.expect_value(t, out[2 * (n - 1)], 0)
	testing.expect_value(t, out[2 * (n - 1) + 1], 0)

	// The stream carries on where the audio left off; nothing rendered was lost.
	small: [2 * 10]f32
	adapter_pull(&a, small[:], 10, counter_render, &k)
	testing.expect_value(t, small[0], f32(a.max_callback_frames))
	testing.expect_value(t, small[18], f32(a.max_callback_frames + 9))
	testing.expect_value(t, adapter_oversized_callbacks(&a), 1)
}

// ---------------------------------------------------------------- further tests

// Callback sizes alternating between exact multiples of the block and sizes
// smaller than it: the stream is continuous and the FIFO never holds a block.
@(test)
test_adapter_multiples_and_small :: proc(t: ^testing.T) {
	BS :: 64
	sizes := [?]int{128, 16, 64, 48, 256, 3, 192, 63}
	k: Counter
	counter_init(&k, BS)
	defer counter_destroy(&k)
	a: Adapter
	adapter_init(&a, 2, BS, 48000)
	defer adapter_destroy(&a)

	buf: [2 * 256]f32
	frame := 0
	for round in 0 ..< 50 {
		n := sizes[round % len(sizes)]
		adapter_pull(&a, buf[:2 * n], n, counter_render, &k)
		for i in 0 ..< n {
			if buf[2 * i] != f32(frame + i) || buf[2 * i + 1] != -f32(frame + i) {
				testing.expectf(t, false, "round %d frame %d: got (%v, %v) want %d", round, i, buf[2 * i], buf[2 * i + 1], frame + i)
				return
			}
		}
		frame += n
		testing.expectf(t, a.count >= 0 && a.count < BS, "round %d: FIFO holds %d", round, a.count)
		// Exactly as many blocks as needed: never a block more than the frames handed out.
		testing.expect_value(t, k.calls, (frame + BS - 1) / BS)
	}
	testing.expect_value(t, adapter_oversized_callbacks(&a), 0)
}

@(test)
test_adapter_zero_frames :: proc(t: ^testing.T) {
	k: Counter
	counter_init(&k, 64)
	defer counter_destroy(&k)
	a: Adapter
	adapter_init(&a, 2, 64, 48000)
	defer adapter_destroy(&a)

	out: [8]f32
	for &v in out {v = 7}
	adapter_pull(&a, out[:], 0, counter_render, &k)
	adapter_pull(&a, nil, 0, counter_render, &k)
	testing.expect_value(t, k.calls, 0)
	testing.expect_value(t, a.count, 0)
	testing.expect_value(t, adapter_oversized_callbacks(&a), 0)
	for v in out {testing.expect_value(t, v, 7)}
}

// The whole RT path (adapter_pull -> control_render -> timing record + rt_tick)
// under allocators that panic on any use.
@(test)
test_adapter_pull_no_allocation :: proc(t: ^testing.T) {
	BS :: 64
	rc: Reply_Check
	c: core.Control
	if !ramp_control(t, &c, &rc, BS) {
		core.control_destroy(&c)
		return
	}
	defer core.control_destroy(&c)
	tm: core.Timing
	c.timing = &tm
	a: Adapter
	adapter_init(&a, 2, BS, 48000)
	defer adapter_destroy(&a)
	out := make([]f32, 2 * (a.max_callback_frames + 10))
	defer delete(out)

	{
		context.allocator = mem.panic_allocator()
		context.temp_allocator = mem.panic_allocator()
		sizes := [?]int{100, 37, 512, 64, 1, 333, 4096, 4106}
		for i in 0 ..< 200 {
			n := sizes[i % len(sizes)]
			adapter_pull(&a, out[:2 * n], n, control_render, &c)
		}
	}
	testing.expect(t, tm.sample_time > 0, "the timing record was not written")
	testing.expect_value(t, tm.sample_time + BS, c.engine.sample_time)
	testing.expect_value(t, adapter_oversized_callbacks(&a), 25) // the 4106-frame requests
}

@(test)
test_device_latency_and_load :: proc(t: ^testing.T) {
	// L = D + FIFO depth (block - 1, the most the FIFO holds between callbacks) + block.
	testing.expect_value(t, device_output_latency(256 * 3, 64), i64(256 * 3 + 63 + 64))
	testing.expect_value(t, device_output_latency(512, 128), i64(512 + 127 + 128))

	blocks, load := worst_case_load(256, 64)
	testing.expect_value(t, blocks, 4)
	testing.expect_value(t, load, 1.0)
	blocks, load = worst_case_load(96, 64) // a 96-frame callback sometimes needs two blocks
	testing.expect_value(t, blocks, 2)
	testing.expect_value(t, load, 128.0 / 96.0)
	blocks, load = worst_case_load(32, 64) // half-block callbacks: every other one renders a block
	testing.expect_value(t, blocks, 1)
	testing.expect_value(t, load, 2.0)
}

// ---------------------------------------------------------------- host_ns stamping

// A fake clock: one distinct, known time per callback. Calling it twice within
// one callback is a bug (the adapter reads the clock once at callback entry).
// A global, so exactly one test may use it (tests run on several threads).
@(private = "file")
Fake_Clock :: struct {
	now:   u64, // what the next read returns
	reads: int, // reads since the test last reset it
}

@(private = "file")
fake_clock: Fake_Clock

@(private = "file")
fake_clock_read :: proc "contextless" () -> u64 {
	fake_clock.reads += 1
	if fake_clock.reads > 1 {
		context = runtime.default_context()
		panic("the adapter read the clock twice in one callback")
	}
	return fake_clock.now
}

// A Counter that records (S, H) for every block it renders.
@(private = "file")
Stamp :: struct {
	s, h: u64,
}

@(private = "file")
Stamp_Recorder :: struct {
	k:      Counter,
	stamps: [64]Stamp,
	n:      int,
}

@(private = "file")
stamp_render :: proc "contextless" (user: rawptr, host_ns: u64) -> [][]f64 {
	r := (^Stamp_Recorder)(user)
	r.stamps[r.n] = {u64(r.k.next), host_ns}
	r.n += 1
	return counter_render(&r.k, host_ns)
}

@(test)
test_adapter_stamps_once_per_callback :: proc(t: ^testing.T) {
	BS :: 64
	SR :: 48000
	D :: 500
	sizes := [?]int{100, 37, 256} // none a multiple of the block
	t_cbs := [?]u64{5_000_000_000, 5_002_083_333, 5_002_854_166}

	r: Stamp_Recorder
	counter_init(&r.k, BS)
	defer counter_destroy(&r.k)
	a: Adapter
	adapter_init(&a, 2, BS, SR)
	defer adapter_destroy(&a)
	a.clock = fake_clock_read
	a.device_latency_frames = D

	buf: [2 * 256]f32
	consumed := 0 // C: frames handed to the device before the callback
	for n, i in sizes {
		fake_clock = {now = t_cbs[i]}
		first := r.n
		testing.expect_value(t, a.frames_consumed, i64(consumed))
		adapter_pull(&a, buf[:2 * n], n, stamp_render, &r)
		testing.expect_value(t, fake_clock.reads, 1)
		// C is the render index of the first frame this callback returns.
		testing.expect_value(t, buf[0], f32(consumed))
		for j in first ..< r.n {
			st := r.stamps[j]
			want := f64(t_cbs[i]) + (f64(st.s) - f64(consumed) + D) * 1e9 / SR
			testing.expectf(t, abs(f64(st.h) - want) <= 1, "callback %d block S=%d: H=%d want %.1f", i, st.s, st.h, want)
		}
		consumed += n
	}
	testing.expect_value(t, a.frames_consumed, i64(100 + 37 + 256))
	testing.expect_value(t, r.n, (100 + 37 + 256 + BS - 1) / BS)
}

// control_render writes the stamp it is given (sample_time = block start,
// host_ns = H, output_latency from the config). The stamp maths is covered by
// test_adapter_stamps_once_per_callback, the only user of the fake clock.
@(test)
test_control_render_writes_stamp :: proc(t: ^testing.T) {
	BS :: 64
	KNOWN_H :: u64(1_011_333_333)
	rc: Reply_Check
	c: core.Control
	if !ramp_control(t, &c, &rc, BS) {
		core.control_destroy(&c)
		return
	}
	defer core.control_destroy(&c)
	tm: core.Timing
	c.timing = &tm

	control_render(&c, KNOWN_H)
	got := core.timing_read(&tm)
	testing.expect_value(t, got.sample_time, 0)
	testing.expect_value(t, got.host_ns, KNOWN_H)
	control_render(&c, KNOWN_H + 1)
	got = core.timing_read(&tm)
	testing.expect_value(t, got.sample_time, BS)
	testing.expect_value(t, got.host_ns, KNOWN_H + 1)
	testing.expect_value(t, got.output_latency, c.engine.cfg.output_latency)
}

// ---------------------------------------------------------------- device health estimates

// The health tests drive the adapter with scripted callback times. The clock is
// thread-local (tests run on several threads), unlike the one-read fake above.
@(private = "file")
@(thread_local)
health_now: u64

@(private = "file")
health_clock :: proc "contextless" () -> u64 {return health_now}

@(private = "file")
Health_Rig :: struct {
	a:   Adapter,
	k:   Counter,
	buf: []f32,
}

@(private = "file")
health_rig_init :: proc(r: ^Health_Rig, sr: f64, period, periods: int) {
	BS :: 64
	counter_init(&r.k, BS)
	adapter_init(&r.a, 2, BS, sr, period_frames = period, periods = periods)
	r.a.clock = health_clock
	r.buf = make([]f32, 2 * 4096)
}

@(private = "file")
health_rig_destroy :: proc(r: ^Health_Rig) {
	delete(r.buf)
	adapter_destroy(&r.a)
	counter_destroy(&r.k)
}

// One callback at time `t_ns` asking for `frames` frames.
@(private = "file")
health_cb :: proc(r: ^Health_Rig, t_ns: u64, frames: int) {
	health_now = t_ns
	adapter_pull(&r.a, r.buf[:2 * frames], frames, counter_render, &r.k)
}

@(private = "file")
health_expect :: proc(t: ^testing.T, r: ^Health_Rig, callbacks, late, likely: i64, loc := #caller_location) {
	c := r.a.counters
	testing.expect_value(t, core.device_counter_read(&c.callbacks), callbacks, loc)
	testing.expect_value(t, core.device_counter_read(&c.late_callbacks), late, loc)
	testing.expect_value(t, core.device_counter_read(&c.likely_underruns), likely, loc)
}

// 48 kHz, a 480-frame period is exactly 10 ms, buffer 2 periods = 960 frames.
@(private = "file")
P480 :: u64(10_000_000)

@(test)
test_health_steady_callbacks :: proc(t: ^testing.T) {
	r: Health_Rig
	health_rig_init(&r, 48000, 480, 2)
	defer health_rig_destroy(&r)
	for i in 0 ..< 100 {health_cb(&r, 5_000_000_000 + u64(i) * P480, 480)}
	health_expect(t, &r, 100, 0, 0)
	testing.expect_value(t, core.device_counter_read(&r.a.counters.worst_gap_ns), i64(P480))
}

@(test)
test_health_gap_of_two_periods :: proc(t: ^testing.T) {
	r: Health_Rig
	health_rig_init(&r, 48000, 480, 2)
	defer health_rig_destroy(&r)
	now := u64(5_000_000_000)
	for i in 0 ..< 20 {health_cb(&r, now, 480); now += P480}
	now += P480 // one callback missing: a gap of 2 periods
	for i in 0 ..< 20 {health_cb(&r, now, 480); now += P480}
	// Shortfall after the gap stays at 1 period = 480 <= 960: late, not an underrun.
	health_expect(t, &r, 40, 1, 0)
	testing.expect_value(t, core.device_counter_read(&r.a.counters.worst_gap_ns), i64(2 * P480))
}

@(test)
test_health_stall_longer_than_buffer :: proc(t: ^testing.T) {
	r: Health_Rig
	health_rig_init(&r, 48000, 480, 2)
	defer health_rig_destroy(&r)
	now := u64(5_000_000_000)
	for i in 0 ..< 20 {health_cb(&r, now, 480); now += P480}
	now += (2 + 2 - 1) * P480 // stall of periods + 2 = 4 periods between callbacks
	// At the callback after the stall: shortfall 3 periods = 1440 > 960: one underrun, the comparison restarts.
	for i in 0 ..< 101 {health_cb(&r, now, 480); now += P480}
	health_expect(t, &r, 121, 1, 1)
}

@(test)
test_health_gap_under_one_and_a_half_periods :: proc(t: ^testing.T) {
	r: Health_Rig
	health_rig_init(&r, 48000, 480, 2)
	defer health_rig_destroy(&r)
	// 14 ms apart (1.4 periods), 672 frames each: frames keep pace with time.
	for i in 0 ..< 100 {health_cb(&r, 5_000_000_000 + u64(i) * 14_000_000, 672)}
	health_expect(t, &r, 100, 0, 0)
	testing.expect_value(t, core.device_counter_read(&r.a.counters.worst_gap_ns), i64(14_000_000))
}

@(test)
test_health_gap_exactly_one_and_a_half_periods_is_not_late :: proc(t: ^testing.T) {
	r: Health_Rig
	health_rig_init(&r, 48000, 480, 2)
	defer health_rig_destroy(&r)
	health_cb(&r, 5_000_000_000, 480)
	health_cb(&r, 5_015_000_000, 480) // 15 ms = exactly 1.5 periods: not late (strictly greater)
	health_expect(t, &r, 2, 0, 0)
	health_cb(&r, 5_030_000_001, 480) // 15.000001 ms: late
	health_expect(t, &r, 3, 1, 0)
}

// Each callback arrives 1% of a period late (10.1 ms apart, 480 frames each).
// Callback k (k = 0 is the first) sees elapsed time k x 10.1 ms = k x 484.8
// frames and delivered k x 480, so the shortfall is 4.8 k frames since the base.
// The buffer is 2 x 480 = 960 frames; 4.8 k > 960 first holds at k = 201 (k =
// 200 gives exactly 960, not greater; the arithmetic at that boundary is
// exact in f64: 200 x 10_100_000 ns x 48000 / 1e9 = 96960 exactly, from exactly
// representable numbers; other k give fractional frames, which do not matter). The comparison then restarts at that callback, so
// the next underrun is 201 callbacks later: the count over N callbacks is
// floor((N - 1) / 201). N = 1000: 999 / 201 = 4 (callbacks 201, 402, 603, 804).
// A 1% gap is under 1.5 periods: no late callbacks.
@(test)
test_health_slow_drift :: proc(t: ^testing.T) {
	r: Health_Rig
	health_rig_init(&r, 48000, 480, 2)
	defer health_rig_destroy(&r)
	N :: 1000
	for i in 0 ..< N {
		health_cb(&r, 5_000_000_000 + u64(i) * 10_100_000, 480)
		// The count grows exactly at callbacks 201, 402, ...: 0 after 200, 1 after 201.
		want := i64(i / 201)
		testing.expectf(t, core.device_counter_read(&r.a.counters.likely_underruns) == want, "callback %d: likely underruns %d, want %d", i, core.device_counter_read(&r.a.counters.likely_underruns), want)
	}
	health_expect(t, &r, N, 0, (N - 1) / 201)
	testing.expect_value(t, (N - 1) / 201, 4)
	testing.expect_value(t, core.device_counter_read(&r.a.counters.worst_gap_ns), i64(10_100_000))
}

// 44.1 kHz with a 128-frame period: 2_902_494.33.. ns, not a whole number of
// ns. Callback k is at floor(k x 128e9 / 44100) ns. Steady: no late callbacks,
// no underruns (the shortfall is under 1 frame, the buffer is 256 frames), and
// the worst gap is the period rounded either way. Then one gap of 2 periods
// (callback skipped): 1 late callback and, with a shortfall of 128 frames <=
// 256, no underrun; worst gap 2 periods to within 1 ns.
@(test)
test_health_fractional_period :: proc(t: ^testing.T) {
	r: Health_Rig
	health_rig_init(&r, 44100, 128, 2)
	defer health_rig_destroy(&r)
	at :: proc(k: int) -> u64 {return 5_000_000_000 + u64(k) * 128 * 1_000_000_000 / 44100}
	for k in 0 ..< 200 {health_cb(&r, at(k), 128)}
	health_expect(t, &r, 200, 0, 0)
	w := core.device_counter_read(&r.a.counters.worst_gap_ns)
	testing.expectf(t, w == 2_902_494 || w == 2_902_495, "worst gap %d", w)
	for k in 201 ..< 300 {health_cb(&r, at(k), 128)} // k = 200 skipped
	health_expect(t, &r, 299, 1, 0)
	w = core.device_counter_read(&r.a.counters.worst_gap_ns)
	testing.expectf(t, abs(w - 5_804_988) <= 1, "worst gap %d", w)
}

@(test)
test_health_defaults_and_external_counters :: proc(t: ^testing.T) {
	a: Adapter
	adapter_init(&a, 2, 64, 48000)
	testing.expect_value(t, a.period_frames, 64)
	testing.expect_value(t, a.periods, 2)
	testing.expect(t, a.counters == &a.own_counters)
	adapter_destroy(&a)

	ext: core.Device_Counters
	b: Adapter
	adapter_init(&b, 2, 64, 48000, counters = &ext)
	defer adapter_destroy(&b)
	testing.expect(t, b.counters == &ext)
	k: Counter
	counter_init(&k, 64)
	defer counter_destroy(&k)
	buf: [2 * 100]f32
	b.clock = health_clock
	health_now = 1
	adapter_pull(&b, buf[:], 100, counter_render, &k)
	testing.expect_value(t, core.device_counter_read(&ext.callbacks), 1)
}

// A clock that goes backwards counts neither a late callback nor an underrun.
@(test)
test_health_clock_backwards :: proc(t: ^testing.T) {
	r: Health_Rig
	health_rig_init(&r, 48000, 480, 2)
	defer health_rig_destroy(&r)
	health_cb(&r, 5_000_000_000, 480)
	health_cb(&r, 5_010_000_000, 480)
	health_cb(&r, 4_000_000_000, 480)
	health_expect(t, &r, 3, 0, 0)
	testing.expect_value(t, core.device_counter_read(&r.a.counters.worst_gap_ns), i64(P480))
	// The next callback's gap is measured from the latest time seen (5.01 s),
	// not from the backwards reading: one period, not late.
	health_cb(&r, 5_020_000_000, 480)
	health_expect(t, &r, 4, 0, 0)
	testing.expect_value(t, core.device_counter_read(&r.a.counters.worst_gap_ns), i64(P480))
}

// Device frames scaled to the engine rate: round(frames x engine / device).
// A device rate of 0 (not reported) leaves the frames as they are.
@(test)
test_device_to_engine_frames :: proc(t: ^testing.T) {
	testing.expect_value(t, device_to_engine_frames(960, 44100, 48000), 1045) // 1044.9
	testing.expect_value(t, device_to_engine_frames(1024, 48000, 48000), 1024)
	testing.expect_value(t, device_to_engine_frames(441, 44100, 48000), 480)
	testing.expect_value(t, device_to_engine_frames(1000, 96000, 48000), 500)
	testing.expect_value(t, device_to_engine_frames(960, 0, 48000), 960)
	testing.expect_value(t, device_to_engine_frames(0, 44100, 48000), 0)
}

// D in engine frames: the CoreAudio figure when the query worked, else the
// estimate period x periods; both are device frames, scaled to the engine rate.
@(test)
test_device_latency_engine_frames :: proc(t: ^testing.T) {
	// 44.1 kHz device, 48 kHz engine: 559 x 48000 / 44100 = 608.43 -> 608.
	testing.expect_value(t, device_latency_engine_frames(true, 559, 1024, 44100, 48000), 608)
	// Fallback: 1024 x 48000 / 44100 = 1114.56 -> 1115.
	testing.expect_value(t, device_latency_engine_frames(false, 559, 1024, 44100, 48000), 1115)
	// 96 kHz device, 48 kHz engine: halved (561 -> 280.5 rounds away from zero to 281).
	testing.expect_value(t, device_latency_engine_frames(true, 561, 2048, 96000, 48000), 281)
	testing.expect_value(t, device_latency_engine_frames(false, 561, 2048, 96000, 48000), 1024)
	// Equal rates: unchanged.
	testing.expect_value(t, device_latency_engine_frames(true, 559, 1024, 48000, 48000), 559)
	testing.expect_value(t, device_latency_engine_frames(false, 559, 1024, 48000, 48000), 1024)
	// A device rate the device does not report (0): unchanged.
	testing.expect_value(t, device_latency_engine_frames(true, 559, 1024, 0, 48000), 559)
}

// A missing period becomes the block size (miniaudio and the null driver's
// --report-period none).
@(test)
test_resolve_callback_period :: proc(t: ^testing.T) {
	p, fell_back := resolve_callback_period(480, 64)
	testing.expect_value(t, p, 480)
	testing.expect(t, !fell_back)
	p, fell_back = resolve_callback_period(0, 64)
	testing.expect_value(t, p, 64)
	testing.expect(t, fell_back)
	p, fell_back = resolve_callback_period(-1, 128)
	testing.expect_value(t, p, 128)
	testing.expect(t, fell_back)
}

// The cause the boot warning names: no period, or a period with no rate to
// scale it with. Both keep the substring the engine-exe test checks.
@(test)
test_engine_callback_period_cause :: proc(t: ^testing.T) {
	p, cause := engine_callback_period(441, 44100, 48000)
	testing.expect_value(t, p, 480)
	testing.expect_value(t, cause, "")
	p, cause = engine_callback_period(0, 44100, 48000)
	testing.expect_value(t, p, 0)
	testing.expect(t, strings.contains(cause, "reports no callback period"))
	testing.expect(t, !strings.contains(cause, "sample rate"))
	p, cause = engine_callback_period(480, 0, 48000)
	testing.expect_value(t, p, 0)
	testing.expect(t, strings.contains(cause, "reports no callback period"))
	testing.expect(t, strings.contains(cause, "no sample rate"))
}
