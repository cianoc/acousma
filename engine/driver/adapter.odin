package driver

import "base:intrinsics"
import "core:sync"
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
// frames of audio followed by zeros, and counts one overrun. No audio is
// dropped: the next pull continues where the audio left off, so the engine's
// sample clock falls behind the device by the zero-filled frames (a glitch the
// overrun count reports).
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
// overrun frames are not counted in C: they delay the audio, and the next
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
	overruns:            int, // atomic: requests larger than max_callback_frames

	// Timing (see above). Set by the driver before the device starts.
	sample_rate:           f64,
	device_latency_frames: int, // D: frames from callback entry until its first frame is heard
	clock:                 Clock_Proc, // core.host_now_ns unless a test fakes it
	frames_consumed:       i64, // C: audio frames handed to the device so far (RT side)
}

adapter_init :: proc(a: ^Adapter, channels, block_size: int, sample_rate: f64, max_callback_frames := DEFAULT_MAX_CALLBACK_FRAMES) {
	assert(channels > 0 && block_size > 0 && max_callback_frames > 0 && sample_rate > 0)
	a^ = {}
	a.channels = channels
	a.block_size = block_size
	a.sample_rate = sample_rate
	a.clock = core.host_now_ns
	a.max_callback_frames = max_callback_frames
	a.capacity = max_callback_frames + block_size
	a.fifo = make([]f32, a.capacity * channels)
}

adapter_destroy :: proc(a: ^Adapter) {
	delete(a.fifo)
	a^ = {}
}

adapter_overruns :: proc "contextless" (a: ^Adapter) -> int {
	return sync.atomic_load_explicit(&a.overruns, .Relaxed)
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
		sync.atomic_add_explicit(&a.overruns, 1, .Relaxed)
	}

	t_cb := a.clock() // the one clock read of this callback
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
