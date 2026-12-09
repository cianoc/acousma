package driver

import "core:fmt"
import "core:math"
import "core:strings"
import "core:sync"
import ma "vendor:miniaudio"
import "engine:core"
import "engine:fpenv"

// The miniaudio driver: real-time playback on the default output device, or on
// the device `--device` names (miniaudio_find_device).
// The device's data callback is the RT thread. It runs adapter_pull with
// control_render (timing record + rt_tick), so the engine renders fixed blocks
// whatever frame count the device asks for, and converts f64 planar to the
// device's f32 interleaved at this boundary.
//
// Device config (set in ma_info.c: Odin touches no miniaudio struct field, see
// ma_info.odin): playback, f32, num_outputs channels, the engine sample rate,
// periodSizeInFrames = 4 × block_size (a period that is a multiple of the block
// size, so every callback renders the same number of blocks).
// - noFixedSizedCallback = true: the callback receives whatever frame count the
//   backend asks for. miniaudio's fixed-size mode would add an intermediary
//   buffer (and a period of latency) in front of our own adapter.
// - noPreSilencedOutputBuffer = true: we write every frame.
// - noClip = false: miniaudio clips the f32 output to [-1, 1] (cheap, and it
//   protects the speakers from a runaway synthdef).
//
// After device_init the device latency D (the adapter's device_latency_frames,
// used to stamp host_ns) is, on macOS, CoreAudio's own figure for the device
// (coreaudio_latency_parts: device latency + safety offset + buffer frame size
// + stream latency); if that query fails, D falls back to the estimate
// period × periods, with a warning. On other platforms (Linux: miniaudio picks
// PulseAudio, ALSA or JACK) there is no query and D is the estimate
// period × periods. Both figures (like the period) are in the device's frames,
// so D is scaled to the engine rate once, when it is chosen
// (device_latency_engine_frames): D, L, HELLO and the printed ms all use
// engine frames. (miniaudio's resampler adds a few frames of its own delay,
// which D does not count.) The startup line prints both figures.
// D and the scaled callback period (adapter.device_latency_frames and
// adapter.period_frames) are what main reports at HELLO; when the device
// reports no period, the block size is reported, with a warning at boot
// (resolve_callback_period). The adapter's health
// counters go to the Device_Counters miniaudio_open is given (the engine's,
// which STATUS reads).
// The output latency L = D + FIFO depth + block (device_output_latency), which main passes to the
// Control (HELLO_OK) and the shared header before READY. A device that runs at another rate (miniaudio then resamples) or with a period
// that is not a multiple of the block size gets a warning on stderr with the
// resulting worst-case load; one informational line names the device and its
// parameters.
//
// RT side: miniaudio_data_callback and everything it calls are contextless and
// never allocate, lock, wait, make system calls or print. Anomalies are counted
// in atomics (Device_Counters.oversized_callbacks: callbacks larger than max_callback_frames),
// reported on stderr by miniaudio_close.
//
// Lifecycle (control thread): miniaudio_open -> (control_init with
// d.output_latency) -> miniaudio_start(d, c) -> ... -> miniaudio_stop (the
// callback is not running once it returns; before control_destroy) ->
// miniaudio_close (before the shared region the timing record lives in is
// unmapped).

Miniaudio_Driver :: struct {
	ma_context:     Ma_Context_Storage, // must not move either
	device:         Ma_Device_Storage, // must not move after miniaudio_open (allocate the driver with new)
	adapter:        Adapter,
	control:        ^core.Control, // set by miniaudio_start, read by the callback
	output_latency: i64,
	context_open:   bool,
	opened:         bool,
	started:        bool,

	// RT side, written only by the callback (atomically, for the control thread).
	callbacks:      int,
	largest:        int, // largest frame count seen
}

// Opens (does not start) the playback device: the default one when `device`
// is "", else the one miniaudio_find_device picks for it. Prints the device
// line and any warnings to stderr; on failure prints why and returns false.
// counters: where the adapter writes the device health counters (nil = its
// own); must outlive the driver.
miniaudio_open :: proc(
	d: ^Miniaudio_Driver,
	sample_rate: f64,
	block_size, channels: int,
	device := "",
	counters: ^core.Device_Counters = nil,
) -> bool {
	if channels > ma.MAX_CHANNELS {
		eprintf("miniaudio: %d outputs, but miniaudio supports at most %d channels", channels, ma.MAX_CHANNELS)
		return false
	}
	if !ma_check_storage("acousma-engine: miniaudio") {return false}
	rate := u32(math.round(sample_rate))
	if f64(rate) != sample_rate {
		eprintf("warning: miniaudio: sample rate %v is not a whole number; asking the device for %d Hz", sample_rate, rate)
	}
	ctx := ma_context_ptr(&d.ma_context)
	dev := ma_device_ptr(&d.device)
	if r := ma.context_init(nil, 0, nil, ctx); r != .SUCCESS {
		eprintf("miniaudio: cannot initialise the audio context: %s", ma.result_description(r))
		return false
	}
	d.context_open = true
	device_id: ^ma.device_id // nil: the default device
	if device != "" {
		found: bool
		device_id, found = miniaudio_find_device(ctx, false, device)
		if !found {
			miniaudio_close(d)
			return false
		}
	}
	if r := ma_info_device_init(ctx, .playback, device_id, u32(channels), rate, u32(4 * block_size), miniaudio_data_callback, d, dev); r != .SUCCESS {
		eprintf("miniaudio: cannot open the output device: %s", ma.result_description(r))
		miniaudio_close(d)
		return false
	}
	d.opened = true

	pb: Ma_Device_Side
	ma_info_device_get_side(dev, .playback, &pb)
	period := int(pb.internal_period_frames)
	periods := int(pb.internal_periods)
	// internal_period_frames is at the device's internal rate; the adapter counts
	// frames at the engine rate (miniaudio resamples when they differ), so scale
	// the period to the engine rate. A period, period count or internal rate the
	// device does not report (0) leaves 0; resolve_callback_period turns a 0
	// period into block_size (with a warning), adapter_init a 0 count into 2.
	engine_period := 0
	if period > 0 && pb.internal_sample_rate > 0 {
		engine_period = device_to_engine_frames(period, pb.internal_sample_rate, sample_rate)
	}
	engine_period, _ = resolve_callback_period(engine_period, block_size) // warns when it falls back
	adapter_init(&d.adapter, channels, block_size, sample_rate, period_frames = engine_period, periods = periods, counters = counters)
	estimated_device := period * periods // the fallback D, in device frames
	estimated := device_to_engine_frames(estimated_device, pb.internal_sample_rate, sample_rate)
	name := string(pb.name)

	ms :: proc(frames: int, sr: f64) -> f64 {return 1000 * f64(frames) / sr}
	queried, queried_ok := 0, false
	queried_text := "no latency query on this platform"
	when ODIN_OS == .Darwin {
		parts: Coreaudio_Latency
		parts, queried_ok = coreaudio_latency_parts(name, false)
		queried = coreaudio_latency_total(parts)
		queried_text = "CoreAudio unavailable"
		if queried_ok {
			device_rate := f64(pb.internal_sample_rate) if pb.internal_sample_rate > 0 else sample_rate
			queried_text = fmt.tprintf(
				"CoreAudio %d device frames (%.2f ms: latency %d + safety offset %d + buffer %d + stream %d)",
				queried, ms(queried, device_rate), parts.device, parts.safety_offset, parts.buffer_frames, parts.stream,
			)
		}
	}
	d.adapter.device_latency_frames = device_latency_engine_frames(queried_ok, queried, estimated_device, pb.internal_sample_rate, sample_rate)
	d.output_latency = device_output_latency(d.adapter.device_latency_frames, block_size)

	eprintf(
		"miniaudio: device %q (backend %s), %d Hz, %d ch, period %d frames x %d periods, block %d, device latency D %d samples (%.2f ms; %s; estimate period x periods %d samples, %.2f ms), output latency L %d samples (%.2f ms)",
		name, ma.get_backend_name(ma_info_context_backend(ctx)), pb.internal_sample_rate, pb.internal_channels, period, periods, block_size,
		d.adapter.device_latency_frames, ms(d.adapter.device_latency_frames, sample_rate),
		queried_text, estimated, ms(estimated, sample_rate),
		d.output_latency, 1000 * f64(d.output_latency) / sample_rate,
	)
	when ODIN_OS == .Darwin {
		if !queried_ok {
			eprintf("warning: miniaudio: cannot query CoreAudio for the latency of %q; using the estimate period x periods = %d samples", name, estimated)
		}
	}
	if pb.internal_sample_rate != rate {
		eprintf(
			"warning: miniaudio: the device runs at %d Hz, the engine at %d Hz: miniaudio resamples (callback sizes vary; the device latency D and the period are scaled to the engine rate)",
			pb.internal_sample_rate, rate,
		)
	}
	if period <= 0 || period % block_size != 0 {
		blocks, load := worst_case_load(max(period, 1), block_size)
		eprintf(
			"warning: miniaudio: asked for a period of %d frames, the device gave %d, not a multiple of the block size %d: the worst callback renders %d blocks for %d frames, %.0f%% of the average load",
			4 * block_size, period, block_size, blocks, period, 100 * load,
		)
	}
	return true
}

// `frames` of a device running at `device_rate` Hz, in frames of the engine
// rate: round(frames × engine_rate / device_rate). A device_rate of 0 (not
// reported) leaves frames as they are.
device_to_engine_frames :: proc "contextless" (frames: int, device_rate: u32, engine_rate: f64) -> int {
	if device_rate == 0 {return frames}
	return int(math.round(f64(frames) * engine_rate / f64(device_rate)))
}

// The device latency D in engine frames: `queried` (CoreAudio's figure) when
// queried_ok, else `estimated` (period × periods); both are device frames at
// device_rate, scaled with device_to_engine_frames.
device_latency_engine_frames :: proc "contextless" (
	queried_ok: bool,
	queried, estimated: int,
	device_rate: u32,
	engine_rate: f64,
) -> int {
	return device_to_engine_frames(queried if queried_ok else estimated, device_rate, engine_rate)
}

// Starts the callback (the RT thread) driving `c`, which must have been
// created with offline = false and d.output_latency, and must outlive
// miniaudio_stop.
miniaudio_start :: proc(d: ^Miniaudio_Driver, c: ^core.Control) -> bool {
	assert(d.opened && !d.started)
	d.control = c
	if r := ma.device_start(ma_device_ptr(&d.device)); r != .SUCCESS {
		eprintf("miniaudio: cannot start the output device: %s", ma.result_description(r))
		return false
	}
	d.started = true
	return true
}

// Stops the device; once it returns the callback is not running and will not
// run again. Safe to call when not started.
miniaudio_stop :: proc(d: ^Miniaudio_Driver) {
	if !d.started {return}
	ma.device_stop(ma_device_ptr(&d.device))
	d.started = false
}

// Stops (if needed) and closes the device, then reports what the callback saw.
// Also releases the context (after a failed open too).
miniaudio_close :: proc(d: ^Miniaudio_Driver) {
	defer if d.context_open {
		ma.context_uninit(ma_context_ptr(&d.ma_context))
		d.context_open = false
	}
	if !d.opened {return}
	miniaudio_stop(d)
	ma.device_uninit(ma_device_ptr(&d.device))
	d.opened = false
	cn := d.adapter.counters
	eprintf(
		"miniaudio: %d non-empty callbacks, %d late callbacks (gap over 1.5 periods), %d likely underruns, worst gap %.2f ms (estimates: miniaudio reports no xruns); %d oversized callbacks (larger than %d frames; the excess was played as silence)",
		core.device_counter_read(&cn.callbacks), core.device_counter_read(&cn.late_callbacks), core.device_counter_read(&cn.likely_underruns),
		f64(core.device_counter_read(&cn.worst_gap_ns)) / 1e6, adapter_oversized_callbacks(&d.adapter), d.adapter.max_callback_frames,
	)
	eprintf("miniaudio: closed after %d callbacks (largest %d frames)", miniaudio_callbacks(d), miniaudio_largest_callback(d))
	adapter_destroy(&d.adapter)
}

// Finds the playback (capture = false) or capture device for `query` among
// the context's devices (device_match: case-insensitive, an equal name first,
// else the one name containing it) and returns its id, which points into the
// context's device list: valid until the next ma.context_get_devices on `ctx`
// (pass it straight to ma_info_device_init). On no match or an ambiguous one
// prints an error listing the device names and returns ok = false.
miniaudio_find_device :: proc(ctx: ^ma.context_type, capture: bool, query: string) -> (id: ^ma.device_id, ok: bool) {
	kind := "capture" if capture else "playback"
	playback_infos, capture_infos: [^]ma.device_info
	playback_count, capture_count: u32
	if r := ma.context_get_devices(ctx, &playback_infos, &playback_count, &capture_infos, &capture_count); r != .SUCCESS {
		eprintf("miniaudio: cannot list the audio devices: %s", ma.result_description(r))
		return nil, false
	}
	infos := capture_infos if capture else playback_infos
	count := capture_count if capture else playback_count
	names := make([]string, count, context.temp_allocator)
	for i in 0 ..< count {names[i] = string(ma_info_device_info_name(infos, i))}
	i, result := device_match(names, query)
	switch result {
	case .found:
		return ma_info_device_info_id(infos, u32(i)), true
	case .none:
		eprintf("miniaudio: no %s device matches --device %q; the %s devices are:\n%s", kind, query, kind, device_list(names))
	case .ambiguous:
		matching := make([dynamic]string, context.temp_allocator)
		for n in names {
			if strings.contains(strings.to_lower(n, context.temp_allocator), strings.to_lower(query, context.temp_allocator)) {append(&matching, n)}
		}
		eprintf("miniaudio: --device %q matches several %s devices; give more of the name:\n%s", query, kind, device_list(matching[:]))
	}
	return nil, false
}

miniaudio_callbacks :: proc "contextless" (d: ^Miniaudio_Driver) -> int {
	return sync.atomic_load_explicit(&d.callbacks, .Relaxed)
}

miniaudio_largest_callback :: proc "contextless" (d: ^Miniaudio_Driver) -> int {
	return sync.atomic_load_explicit(&d.largest, .Relaxed)
}

// The RT thread. pOutput holds frame_count interleaved f32 frames of
// adapter.channels channels.
miniaudio_data_callback :: proc "c" (dev: ^ma.device, pOutput, pInput: rawptr, frame_count: u32) {
	// Flush-to-zero on the RT thread: a register read, and a write only if the mode differs (miniaudio owns the thread).
	fpenv.enable_ftz()
	d := (^Miniaudio_Driver)(ma_info_device_user_data(dev))
	n := int(frame_count)
	if n == 0 || pOutput == nil {return}
	// Single writer: plain load/store pairs are enough.
	sync.atomic_store_explicit(&d.callbacks, sync.atomic_load_explicit(&d.callbacks, .Relaxed) + 1, .Relaxed)
	if n > sync.atomic_load_explicit(&d.largest, .Relaxed) {sync.atomic_store_explicit(&d.largest, n, .Relaxed)}
	out := ([^]f32)(pOutput)[:n * d.adapter.channels]
	adapter_pull(&d.adapter, out, n, control_render, d.control)
}

@(private = "file")
eprintf :: proc(format: string, args: ..any) {
	fmt.eprintf("acousma-engine: ")
	fmt.eprintf(format, ..args)
	fmt.eprintln()
}
