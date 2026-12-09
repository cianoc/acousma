package core

import "core:sync"

// Health counters of a real-time audio device, written by the device callback
// (the RT thread, the only writer) with relaxed atomic stores and read by the
// control thread with relaxed atomic loads. Miniaudio reports no xruns, so
// late_callbacks and likely_underruns are estimates from the callback times
// (see driver.adapter_pull).
Device_Counters :: struct {
	callbacks:           i64, // device callbacks so far
	late_callbacks:      i64, // callbacks arriving more than 1.5 periods after the previous one
	likely_underruns:    i64, // frames delivered fell behind wall-clock time by more than the device buffer
	worst_gap_ns:        i64, // the longest time between two callbacks
	oversized_callbacks: i64, // requests larger than the adapter's max_callback_frames
}

// Adds `n` to a counter. Only the RT thread may call it on a given counter.
device_counter_add :: proc "contextless" (field: ^i64, n: i64 = 1) {
	sync.atomic_store_explicit(field, sync.atomic_load_explicit(field, .Relaxed) + n, .Relaxed)
}

// Sets a counter. Only the RT thread may call it on a given counter.
device_counter_set :: proc "contextless" (field: ^i64, v: i64) {
	sync.atomic_store_explicit(field, v, .Relaxed)
}

// Reads a counter with a relaxed atomic load.
device_counter_read :: proc "contextless" (field: ^i64) -> i64 {
	return sync.atomic_load_explicit(field, .Relaxed)
}
