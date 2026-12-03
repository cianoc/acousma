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
// lock, wait or make system calls. adapter_init / adapter_destroy are control side.

DEFAULT_MAX_CALLBACK_FRAMES :: 4096

// Renders one engine block and returns it: num_outputs planar channels of
// block_size frames. Called on the RT thread.
Render_Proc :: #type proc "contextless" (user: rawptr) -> [][]f64

Adapter :: struct {
	channels:            int,
	block_size:          int,
	max_callback_frames: int,
	fifo:                []f32, // interleaved, capacity frames
	capacity:            int, // frames: max_callback_frames + block_size
	count:               int, // frames held, at the front of fifo (RT side)
	overruns:            int, // atomic: requests larger than max_callback_frames
}

adapter_init :: proc(a: ^Adapter, channels, block_size: int, max_callback_frames := DEFAULT_MAX_CALLBACK_FRAMES) {
	assert(channels > 0 && block_size > 0 && max_callback_frames > 0)
	a^ = {}
	a.channels = channels
	a.block_size = block_size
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

	// Render until the request can be served (stays within capacity: see above).
	for a.count < audio {
		block := render(user)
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
// block start, host_ns = now, output_latency from the config) if the Control
// has one, runs rt_tick and returns the engine's planar output. user = ^core.Control.
control_render :: proc "contextless" (user: rawptr) -> [][]f64 {
	c := (^core.Control)(user)
	e := &c.engine
	if c.timing != nil {core.timing_write(c.timing, e.sample_time, core.host_now_ns(), e.cfg.output_latency)}
	core.rt_tick(c)
	return e.outputs
}

// The output latency a real-time driver reports, in samples: the device's
// buffer (internal period × periods) plus the adapter's worst case (up to one
// block rendered ahead and held in the FIFO).
device_output_latency :: proc "contextless" (period_frames, periods, block_size: int) -> i64 {
	return i64(period_frames * periods + block_size)
}

// The heaviest callback of `period` frames renders `blocks` engine blocks;
// `load` is that work relative to the average (blocks × block_size / period).
// 1.0 when the period is a multiple of the block size.
worst_case_load :: proc "contextless" (period, block_size: int) -> (blocks: int, load: f64) {
	blocks = (period + block_size - 1) / block_size
	return blocks, f64(blocks * block_size) / f64(period)
}
