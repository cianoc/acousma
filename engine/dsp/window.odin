package dsp

import "core:math"

Window :: enum u8 {
	Rect            = 0,
	Hann            = 1,
	Blackman_Harris = 2,
}

// Fills out with a periodic window of length len(out).
window_fill :: proc "contextless" (w: Window, out: []f64) {
	n := f64(len(out))
	for t in 0 ..< len(out) {
		p := 2 * math.PI * f64(t) / n
		switch w {
		case .Rect:
			out[t] = 1
		case .Hann:
			out[t] = 0.5 - 0.5 * math.cos(p)
		case .Blackman_Harris:
			out[t] = 0.35875 - 0.48829 * math.cos(p) + 0.14128 * math.cos(2 * p) - 0.01168 * math.cos(3 * p)
		}
	}
}
