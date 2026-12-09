package driver

import "base:intrinsics"
import "core:fmt"
import "engine:core"

// The block adapter: sits between a device callback (any frame count, f32
// interleaved) and the engine (fixed block_size blocks, f64 planar). The engine
// block is independent of the device callback size; this is the edge where the
// two meet and where the sample format is converted.
//
// FIFO: interleaved f32, capacity max_callback_frames + block_size frames,
// allocated by adapter_init. adapter_pull renders blocks only while the FIFO
// holds fewer frames than the request, so after every pull it holds fewer than
// block_size frames, and before the copy-out at most frames + block_size - 1
// (<= capacity for any request up to max_callback_frames). The frames left over
// are moved to the front of the buffer after each pull (fewer than one block).
//
// A request larger than max_callback_frames is served with max_callback_frames
// frames of audio followed by zeros, and counts one oversized callback. No audio is
// dropped: the next pull continues where the audio left off, so the engine's
// sample clock falls behind the device by the zero-filled frames (a glitch the
// oversized-callback count reports).
//
// RT side: adapter_pull and control_render are contextless and never allocate,
// lock, wait or make system calls, beyond one clock read at callback entry.
// adapter_init / adapter_destroy are control side.
//
// Timing (host_ns is physical: when a block reaches the speakers). C is the
// number of frames of audio the adapter has handed to the device before this
// callback (frames_consumed), which is the render index of the first frame this
// callback returns. At callback entry the adapter reads `clock` once (t_cb).
// The device plays that first frame device_latency_frames (D) later, so a block
// starting at render sample S, rendered during this callback, reaches the
// speakers at
//
//     H = t_cb + (S - C + D) * 1e9 / sample_rate
//
// S - C is the FIFO's frame count when the block is rendered (the frames ahead
// of it in this callback), so the adapter needs no absolute sample index. H is
// passed to the render proc, which writes it to the timing record. Zero-filled
// oversized-callback zero frames are not counted in C: they delay the audio, and the next
// callback's first frame is still the next render frame.

DEFAULT_MAX_CALLBACK_FRAMES :: 4096

// Renders one engine block and returns it: num_outputs planar channels of
// block_size frames. Called on the RT thread.
// host_ns is H for that block (see above).
Render_Proc :: #type proc "contextless" (user: rawptr, host_ns: u64) -> [][]f64

// The adapter's clock: monotonic host nanoseconds. Tests replace it.
Clock_Proc :: #type proc "contextless" () -> u64

Adapter :: struct {
	channels:            int,
	block_size:          int,
	max_callback_frames: int,
	fifo:                []f32, // interleaved, capacity frames
	capacity:            int, // frames: max_callback_frames + block_size
	count:               int, // frames held, at the front of fifo (RT side)
	period_frames:       int, // the device's callback period, in frames
	periods:             int, // the device's number of periods (buffer = periods x period_frames)

	// Device health (see adapter_pull). counters points at own_counters unless
	// adapter_init was given another Device_Counters (the engine's, which STATUS
	// reads); the adapter must not be moved after adapter_init.
	counters:     ^core.Device_Counters,
	own_counters: core.Device_Counters,
	// RT-private state of the estimates (plain fields, RT thread only).
	have_prev:        bool,
	prev_t_cb:        u64,
	base_t:           u64, // time and frames_delivered at the start of the current underrun comparison
	base_frames:      i64,
	frames_delivered: i64, // frames the device requested and the adapter filled, oversized requests in full

	// Timing (see above). Set by the driver before the device starts.
	sample_rate:           f64,
	device_latency_frames: int, // D: frames from callback entry until its first frame is heard
	clock:                 Clock_Proc, // core.host_now_ns unless a test fakes it
	frames_consumed:       i64, // C: audio frames handed to the device so far (RT side)
}

// period_frames and periods describe the device (callback period in frames and
// number of periods); 0 means unknown and becomes block_size and 2. counters is
// where the health counters go; nil means the adapter's own.
adapter_init :: proc(
	a: ^Adapter,
	channels, block_size: int,
	sample_rate: f64,
	max_callback_frames := DEFAULT_MAX_CALLBACK_FRAMES,
	period_frames := 0,
	periods := 0,
	counters: ^core.Device_Counters = nil,
) {
	assert(channels > 0 && block_size > 0 && max_callback_frames > 0 && sample_rate > 0)
	a^ = {}
	a.channels = channels
	a.block_size = block_size
	a.sample_rate = sample_rate
	a.clock = core.host_now_ns
	a.max_callback_frames = max_callback_frames
	a.capacity = max_callback_frames + block_size
	a.fifo = make([]f32, a.capacity * channels)
	a.period_frames = period_frames if period_frames > 0 else block_size
	a.periods = periods if periods > 0 else 2
	a.counters = counters if counters != nil else &a.own_counters
}

adapter_destroy :: proc(a: ^Adapter) {
	delete(a.fifo)
	a^ = {}
}

// Requests larger than max_callback_frames so far.
adapter_oversized_callbacks :: proc "contextless" (a: ^Adapter) -> int {
	return int(core.device_counter_read(&a.counters.oversized_callbacks))
}

// Device health estimates (miniaudio reports no xruns), from the callback times
// alone, called once per callback with the frames of earlier callbacks counted.
//
// Late callback: the gap since the previous callback exceeds 1.5 periods
// (1.5 x period_frames x 1e9 / sample_rate ns, strictly).
//
// Likely underrun: since base_t (set at the first callback), the device asked
// for frames_delivered - base_frames frames while wall-clock time says it
// should have asked for expected = (t_cb - base_t) x sample_rate / 1e9. When
// the shortfall exceeds the device buffer (periods x period_frames) the buffer
// has probably run dry: count one and restart the comparison from this callback.
adapter_estimate_health :: proc "contextless" (a: ^Adapter, t_cb: u64) {
	c := a.counters
	core.device_counter_add(&c.callbacks)
	if !a.have_prev {
		a.have_prev = true
		a.base_t = t_cb
		a.base_frames = a.frames_delivered
	} else {
		// The clock is monotonic (core.host_now_ns); if one ever went backwards,
		// treat the gap as 0 and skip the starvation check for this callback.
		backwards := t_cb < a.prev_t_cb
		gap := u64(0) if backwards else t_cb - a.prev_t_cb
		if i64(gap) > core.device_counter_read(&c.worst_gap_ns) {
			core.device_counter_set(&c.worst_gap_ns, i64(gap))
		}
		if f64(gap) > 1.5 * f64(a.period_frames) * 1e9 / a.sample_rate {
			core.device_counter_add(&c.late_callbacks)
		}
		expected := f64(t_cb - a.base_t) * a.sample_rate / 1e9
		shortfall := expected - f64(a.frames_delivered - a.base_frames)
		if !backwards && shortfall > f64(a.periods * a.period_frames) {
			core.device_counter_add(&c.likely_underruns)
			a.base_t = t_cb
			a.base_frames = a.frames_delivered
		}
	}
	a.prev_t_cb = max(t_cb, a.prev_t_cb)
}

// Writes `frames` interleaved frames to `out` (which must hold frames *
// channels samples; a shorter `out` limits the frames written). frames <= 0 is
// a no-op.
adapter_pull :: proc "contextless" (a: ^Adapter, out: []f32, frames: int, render: Render_Proc, user: rawptr) {
	ch := a.channels
	frames := min(frames, len(out) / ch)
	if frames <= 0 {return}

	audio := frames
	if frames > a.max_callback_frames {
		audio = a.max_callback_frames
		core.device_counter_add(&a.counters.oversized_callbacks)
	}

	t_cb := a.clock() // the one clock read of this callback
	adapter_estimate_health(a, t_cb)
	a.frames_delivered += i64(frames)
	ns_per_frame := 1e9 / a.sample_rate

	// Render until the request can be served (stays within capacity: see above).
	for a.count < audio {
		// S - C = a.count: the frames of this callback ahead of this block.
		host_ns := t_cb + u64(f64(a.count + a.device_latency_frames) * ns_per_frame + 0.5)
		block := render(user, host_ns)
		dst := a.fifo[a.count * ch:][:a.block_size * ch]
		nch := min(ch, len(block))
		for k in 0 ..< nch {
			src := block[k][:a.block_size]
			for i in 0 ..< a.block_size {dst[i * ch + k] = f32(src[i])}
		}
		for k in nch ..< ch {
			for i in 0 ..< a.block_size {dst[i * ch + k] = 0}
		}
		a.count += a.block_size
	}

	n := audio * ch
	copy(out[:n], a.fifo[:n])
	a.count -= audio
	a.frames_consumed += i64(audio)
	if a.count > 0 {
		// Overlapping move (fewer than block_size frames): copy handles overlap.
		copy(a.fifo[:a.count * ch], a.fifo[n:][:a.count * ch])
	}
	if frames > audio {
		intrinsics.mem_zero(&out[n], (frames - audio) * ch * size_of(f32))
	}
}

// The render proc of the real-time drivers: one engine block, as the null
// driver's offline_render does it. Writes the timing record (sample_time =
// block start, host_ns = H from the adapter, output_latency from the config) if
// the Control has one, runs rt_tick and returns the engine's planar output.
// user = ^core.Control.
control_render :: proc "contextless" (user: rawptr, host_ns: u64) -> [][]f64 {
	c := (^core.Control)(user)
	e := &c.engine
	if c.timing != nil {core.timing_write(c.timing, e.sample_time, host_ns, e.cfg.output_latency)}
	core.rt_tick(c)
	return e.outputs
}

// The output latency L a real-time driver reports, in samples, for scheduling:
// the device latency D plus the FIFO depth (block_size - 1, the most frames the
// FIFO holds between callbacks) plus one block.
device_output_latency :: proc "contextless" (device_latency_frames, block_size: int) -> i64 {
	return i64(device_latency_frames + (block_size - 1) + block_size)
}

// The heaviest callback of `period` frames renders `blocks` engine blocks;
// `load` is that work relative to the average (blocks × block_size / period).
// 1.0 when the period is a multiple of the block size.
worst_case_load :: proc "contextless" (period, block_size: int) -> (blocks: int, load: f64) {
	blocks = (period + block_size - 1) / block_size
	return blocks, f64(blocks * block_size) / f64(period)
}

// The reported period in engine frames from the device's (internal) period
// and rate, and why there is none: `cause` is "" when there is a period, else
// says whether the device reports no period or no rate to scale it with.
// Pure; miniaudio passes both to resolve_callback_period.
engine_callback_period :: proc "contextless" (
	device_period: int,
	device_rate: u32,
	engine_rate: f64,
) -> (
	engine_period: int,
	cause: string,
) {
	if device_period <= 0 {return 0, "the device reports no callback period"}
	if device_rate == 0 {
		return 0, "the device reports no callback period at the engine rate (it reports no sample rate to scale it with)"
	}
	return device_to_engine_frames(device_period, device_rate, engine_rate), ""
}

// The callback period to report and to give the adapter, in engine frames:
// `period` when the device reports one (> 0), else block_size. This is where
// the reported period's fallback is decided, for miniaudio and for the null
// driver's --report-period none; adapter_init applies the same default (block
// size) to a 0 period from callers that pass the adapter one directly (tests).
// A fallback prints a warning on stderr naming `cause`: the required lead (D
// plus one period) may be understated. Control side, at boot.
resolve_callback_period :: proc(
	period, block_size: int,
	cause: string = "the device reports no callback period",
) -> (
	reported: int,
	fell_back: bool,
) {
	if period > 0 {return period, false}
	fmt.eprintf(
		"acousma-engine: warning: %s; reporting the block size %d instead, so the required lead (D plus one period) may be understated\n",
		cause,
		block_size,
	)
	return block_size, true
}
