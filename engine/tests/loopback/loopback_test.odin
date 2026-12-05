package main

import "core:testing"

// The onset detector on synthetic buffers (no device).

@(test)
test_onset_single_click :: proc(t: ^testing.T) {
	d: Onset_Detector
	onset_detector_init(&d, 0.5, 4800)
	buf := make([]f32, 64)
	defer delete(buf)
	buf[10] = 1
	out: [4]u64
	// 48 kHz: 1e9/48000 ns per frame; onset at frame 10 of 64 -> 54 frames back, plus 1 ms of latency.
	npf := 1e9 / 48000.0
	n := detect_onsets(&d, buf, 1, 10_000_000_000, npf, 1_000_000, out[:])
	testing.expect_value(t, n, 1)
	want := u64(10_000_000_000) - u64(54 * npf + 1_000_000 + 0.5)
	testing.expect_value(t, out[0], want)
}

@(test)
test_onset_stride_and_threshold :: proc(t: ^testing.T) {
	d: Onset_Detector
	onset_detector_init(&d, 0.5, 4800)
	// Stereo: only channel 0 counts. Channel 1 has a click that must be ignored;
	// 0.49 on channel 0 is below the threshold, 0.5 is at it (counts).
	buf := []f32{0, 1, 0.49, 0, 0, 0, 0.5, 0, 0, 0}
	out: [4]u64
	n := detect_onsets(&d, buf, 2, 1_000_000, 1000, 0, out[:])
	testing.expect_value(t, n, 1)
	// frame 3 of 5: 2 frames back at 1000 ns per frame.
	testing.expect_value(t, out[0], u64(1_000_000 - 2000))
}

@(test)
test_onset_holdoff_spans_buffers :: proc(t: ^testing.T) {
	d: Onset_Detector
	onset_detector_init(&d, 0.5, 100)
	out: [4]u64
	a := make([]f32, 64)
	defer delete(a)
	b := make([]f32, 64)
	defer delete(b)
	c := make([]f32, 64)
	defer delete(c)
	// Onset at a[60]; the 100-frame hold-off covers a[61..63], all of b and c[0..32].
	a[60] = 1
	b[30] = 1 // inside the hold-off: ignored
	c[20] = 1 // still inside: ignored
	testing.expect_value(t, detect_onsets(&d, a, 1, 1_000_000, 1, 0, out[:]), 1)
	testing.expect_value(t, detect_onsets(&d, b, 1, 2_000_000, 1, 0, out[:]), 0)
	c[40] = 1 // after the hold-off: counts, 24 frames back from the end of c
	testing.expect_value(t, detect_onsets(&d, c, 1, 3_000_000, 1, 0, out[:]), 1)
	testing.expect_value(t, out[0], u64(3_000_000 - 24))
}

@(test)
test_onset_edge_across_buffers :: proc(t: ^testing.T) {
	// A signal that stays high gives one onset, not one per buffer; the first
	// sample of the stream is never an onset (prev starts at the threshold).
	d: Onset_Detector
	onset_detector_init(&d, 0.5, 0)
	out: [4]u64
	hi := []f32{1, 1, 1, 1}
	testing.expect_value(t, detect_onsets(&d, hi, 1, 1000, 1, 0, out[:]), 0)
	lo_hi := []f32{0, 1, 1, 1}
	testing.expect_value(t, detect_onsets(&d, lo_hi, 1, 1000, 1, 0, out[:]), 1)
	testing.expect_value(t, detect_onsets(&d, hi, 1, 1000, 1, 0, out[:]), 0)
	// With no hold-off two separate clicks in one buffer both count; extras
	// beyond len(out) are dropped.
	two := []f32{0, 1, 0, 1, 0, 1}
	small: [2]u64
	testing.expect_value(t, detect_onsets(&d, two, 1, 1000, 1, 0, small[:]), 2)
}
