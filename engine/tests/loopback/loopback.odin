package main

import "core:fmt"
import "core:math"
import "core:os"
import "core:sync"
import "core:sys/posix"
import "core:thread"
import "core:time"
import ma "vendor:miniaudio"
import "engine:core"
import "engine:driver"

// loopback-probe: the capture side of the loopback latency test
// (lisp/tests/loopback-tests.lisp, `make test-loopback`; build with
// `make loopback-probe`). macOS only for now (CoreAudio latency query).
//
//   build/loopback-probe --device <substring>
//
// Captures from the input device that --device names (the same matching as
// the engine's --device: case-insensitive, an equal name first, else the one
// name containing it) at 48 kHz and analyses one channel, channel 0. The
// device is opened in its native channel count and channel 0 is read directly:
// asking miniaudio for one channel would average a stereo device's channels,
// halving a click on channel 0 to exactly the 0.5 threshold.
//
// Every rising edge crossing 0.5 prints `ONSET <host_ns>` on stdout, then the
// input is ignored for 100 ms. host_ns is on the engine's clock
// (core.host_now_ns, CLOCK_MONOTONIC): the capture callback reads it once at
// entry (t_cb), and the onset's host time is
//
//     t_cb − (frames from the onset sample to the end of the buffer) × 1e9 / sr − input_latency_ns
//
// where input_latency_ns is the input correction, queried from CoreAudio on
// the input scope: device latency + safety offset + first stream's latency.
// Unlike the engine's output latency it leaves out the buffer frame size: the
// (frames to the end of the buffer) term already accounts for the buffer, and
// counting it twice put onsets one buffer early (measured: −1.32 ms with a
// 64-frame buffer).
//
// Prints `READY` once capturing. Exits 0 on stdin EOF. Diagnostics (the
// device line, warnings, errors) go to stderr.

SAMPLE_RATE :: 48000
THRESHOLD :: f32(0.5)
HOLDOFF_SECONDS :: 0.1
PERIOD_FRAMES :: 64
QUEUE_SIZE :: 1024 // onsets between the callback and the printing thread

// The onset detector: pure and contextless, so the capture callback can run it.
Onset_Detector :: struct {
	threshold:      f32,
	holdoff_frames: int, // frames ignored after an onset
	prev:           f32, // the previous sample (starts at the threshold: no onset on the first sample)
	holdoff:        int, // frames still to ignore
}

onset_detector_init :: proc "contextless" (d: ^Onset_Detector, threshold: f32, holdoff_frames: int) {
	d^ = {threshold = threshold, holdoff_frames = holdoff_frames, prev = threshold}
}

// Scans one capture buffer: `samples` is interleaved with `stride` channels
// and channel 0 is analysed. For each rising edge crossing the threshold (the
// previous sample below it, this one at or above it) outside the hold-off,
// writes the onset's host time to `out` (onsets beyond len(out) are dropped)
// and starts the hold-off. Returns the number written. The onset at frame i of
// an n-frame buffer has host time
//     t_cb − (n − i) × ns_per_frame − latency_ns
// State (previous sample, hold-off) carries over from buffer to buffer.
detect_onsets :: proc "contextless" (d: ^Onset_Detector, samples: []f32, stride: int, t_cb: u64, ns_per_frame, latency_ns: f64, out: []u64) -> int {
	n := len(samples) / stride
	count := 0
	for i in 0 ..< n {
		x := samples[i * stride]
		if d.holdoff > 0 {
			d.holdoff -= 1
		} else if d.prev < d.threshold && x >= d.threshold {
			if count < len(out) {
				back := f64(n - i) * ns_per_frame + latency_ns
				out[count] = t_cb - u64(math.round(back))
				count += 1
			}
			d.holdoff = d.holdoff_frames
		}
		d.prev = x
	}
	return count
}

Probe :: struct {
	ma_context:       driver.Ma_Context_Storage, // Odin reads no miniaudio field: see driver/ma_info.odin
	device:           driver.Ma_Device_Storage,
	detector:         Onset_Detector,
	channels:         int,
	ns_per_frame:     f64,
	input_latency_ns: f64,
	// Single producer (the callback), single consumer (main): `written` counts
	// onsets ever queued; onset k lives at queue[k % QUEUE_SIZE].
	queue:            [QUEUE_SIZE]u64,
	written:          int, // atomic
	callbacks:        int, // atomic
	stdin_closed:     bool, // atomic
}

capture_callback :: proc "c" (dev: ^ma.device, pOutput, pInput: rawptr, frame_count: u32) {
	t_cb := core.host_now_ns() // the one clock read of this callback
	p := (^Probe)(driver.ma_info_device_user_data(dev))
	n := int(frame_count)
	if n == 0 || pInput == nil {return}
	sync.atomic_add_explicit(&p.callbacks, 1, .Relaxed)
	found: [8]u64
	k := detect_onsets(&p.detector, ([^]f32)(pInput)[:n * p.channels], p.channels, t_cb, p.ns_per_frame, p.input_latency_ns, found[:])
	w := sync.atomic_load_explicit(&p.written, .Relaxed)
	for j in 0 ..< k {
		p.queue[(w + j) % QUEUE_SIZE] = found[j]
	}
	sync.atomic_store_explicit(&p.written, w + k, .Release)
}

stdin_watcher :: proc(p: ^Probe) {
	buf: [256]u8
	for {
		n := posix.read(posix.STDIN_FILENO, &buf[0], len(buf))
		if n > 0 {continue}
		if n < 0 && posix.errno() == .EINTR {continue}
		break
	}
	sync.atomic_store(&p.stdin_closed, true)
}

eprintf :: proc(format: string, args: ..any) {
	fmt.eprintf("loopback-probe: ")
	fmt.eprintf(format, ..args)
	fmt.eprintln()
}

main :: proc() {
	os.exit(run())
}

run :: proc() -> int {
	if len(os.args) != 3 || os.args[1] != "--device" || os.args[2] == "" {
		fmt.eprintln("usage: loopback-probe --device <substring>")
		return 2
	}
	query := os.args[2]
	if !driver.ma_check_storage("loopback-probe") {return 1}
	p := new(Probe) // the device and context must not move
	ctx := driver.ma_context_ptr(&p.ma_context)
	dev := driver.ma_device_ptr(&p.device)
	if r := ma.context_init(nil, 0, nil, ctx); r != .SUCCESS {
		eprintf("cannot initialise the audio context: %s", ma.result_description(r))
		return 1
	}
	defer ma.context_uninit(ctx)
	id, found := driver.miniaudio_find_device(ctx, true, query)
	if !found {return 1}

	// f32, the device's own channel count (0: native, see above), and
	// noFixedSizedCallback: the HAL's buffers as they come, so t_cb is the end
	// of the buffer (ma_info.c sets the config).
	if r := driver.ma_info_device_init(ctx, .capture, id, 0, SAMPLE_RATE, PERIOD_FRAMES, capture_callback, p, dev); r != .SUCCESS {
		eprintf("cannot open the capture device: %s", ma.result_description(r))
		return 1
	}
	defer ma.device_uninit(dev)

	cap: driver.Ma_Device_Side
	driver.ma_info_device_get_side(dev, .capture, &cap)
	name := string(cap.name)
	p.channels = int(cap.channels)
	p.ns_per_frame = 1e9 / f64(SAMPLE_RATE)
	parts, ok := driver.coreaudio_latency_parts(name, true)
	if !ok {
		eprintf("cannot query CoreAudio for the input latency of %q", name)
		return 1
	}
	// Not coreaudio_latency_total: the buffer is already in the (n − i) term (see above).
	latency_frames := parts.device + parts.safety_offset + parts.stream
	device_rate := f64(cap.internal_sample_rate)
	p.input_latency_ns = f64(latency_frames) * 1e9 / device_rate
	onset_detector_init(&p.detector, THRESHOLD, int(HOLDOFF_SECONDS * SAMPLE_RATE))
	eprintf(
		"device %q, %d Hz, %d ch (analysing channel 0), period %d frames x %d periods, input correction %d frames (%.3f ms: latency %d + safety offset %d + stream %d; buffer %d not included)",
		name, cap.internal_sample_rate, p.channels, cap.internal_period_frames, cap.internal_periods,
		latency_frames, p.input_latency_ns / 1e6, parts.device, parts.safety_offset, parts.stream, parts.buffer_frames,
	)
	if cap.internal_sample_rate != SAMPLE_RATE {
		eprintf("warning: the device runs at %d Hz, not %d: miniaudio resamples, and onset times are not sample-accurate", cap.internal_sample_rate, SAMPLE_RATE)
	}

	if r := ma.device_start(dev); r != .SUCCESS {
		eprintf("cannot start the capture device: %s", ma.result_description(r))
		return 1
	}
	if _, err := os.write_string(os.stdout, "READY\n"); err != nil {return 1}
	thread.create_and_start_with_poly_data(p, stdin_watcher, self_cleanup = true)

	read := 0
	for {
		closed := sync.atomic_load(&p.stdin_closed)
		w := sync.atomic_load_explicit(&p.written, .Acquire)
		if w - read > QUEUE_SIZE {
			eprintf("warning: %d onsets lost (the queue overflowed)", w - read - QUEUE_SIZE)
			read = w - QUEUE_SIZE
		}
		for ; read < w; read += 1 {
			os.write_string(os.stdout, fmt.tprintf("ONSET %d\n", p.queue[read % QUEUE_SIZE]))
		}
		free_all(context.temp_allocator)
		if closed {break}
		time.sleep(2 * time.Millisecond)
	}
	ma.device_stop(dev)
	eprintf("stopped after %d callbacks, %d onsets", sync.atomic_load(&p.callbacks), read)
	return 0
}
