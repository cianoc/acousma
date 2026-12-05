package dsp

import "core:math"
import "core:testing"

// Deterministic xorshift input in [-1, 1).
fill_random :: proc(x: []f64, seed: u64) {
	s := seed
	for i in 0 ..< len(x) {
		s ~= s << 13
		s ~= s >> 7
		s ~= s << 17
		x[i] = f64(s >> 11) / f64(u64(1) << 52) - 1
	}
}

@(test)
test_fft_matches_dft :: proc(t: ^testing.T) {
	for n in ([]int{2, 8, 64, 1024}) {
		x := make([]f64, n)
		re := make([]f64, n / 2 + 1)
		im := make([]f64, n / 2 + 1)
		work := make([]f64, 2 * n)
		defer delete(x)
		defer delete(re)
		defer delete(im)
		defer delete(work)
		fill_random(x, 12345 + u64(n))
		testing.expect(t, fft_real(n, x, re, im, work), "fft_real returned false")
		for k in 0 ..= n / 2 {
			sr, si: f64
			for j in 0 ..< n {
				a := -2 * math.PI * f64(k) * f64(j) / f64(n)
				sr += x[j] * math.cos(a)
				si += x[j] * math.sin(a)
			}
			tol := 1e-9 * f64(n)
			testing.expectf(t, abs(re[k] - sr) < tol && abs(im[k] - si) < tol, "n=%d bin %d: got (%v,%v) want (%v,%v)", n, k, re[k], im[k], sr, si)
		}
	}
}

@(test)
test_fft_roundtrip :: proc(t: ^testing.T) {
	n :: 4096
	x := make([]f64, n)
	y := make([]f64, n)
	re := make([]f64, n / 2 + 1)
	im := make([]f64, n / 2 + 1)
	work := make([]f64, 2 * n)
	defer delete(x)
	defer delete(y)
	defer delete(re)
	defer delete(im)
	defer delete(work)
	fill_random(x, 99)
	testing.expect(t, fft_real(n, x, re, im, work))
	testing.expect(t, ifft_real(n, re, im, y, work))
	for i in 0 ..< n {
		testing.expectf(t, abs(x[i] - y[i]) < 1e-12, "sample %d: %v vs %v", i, x[i], y[i])
	}
}

@(test)
test_bin_sine :: proc(t: ^testing.T) {
	n :: 1024
	x := make([]f64, n)
	re := make([]f64, n / 2 + 1)
	im := make([]f64, n / 2 + 1)
	work := make([]f64, 2 * n)
	defer delete(x)
	defer delete(re)
	defer delete(im)
	defer delete(work)
	for i in 0 ..< n {
		x[i] = math.sin(2 * math.PI * 10 * f64(i) / n)
	}
	testing.expect(t, fft_real(n, x, re, im, work))
	for k in 0 ..= n / 2 {
		m := math.sqrt(re[k] * re[k] + im[k] * im[k])
		if k == 10 {
			testing.expectf(t, abs(m - 512) < 1e-9, "bin 10 magnitude %v", m)
		} else {
			testing.expectf(t, m < 1e-9, "bin %d magnitude %v", k, m)
		}
	}
}

@(test)
test_windows :: proc(t: ^testing.T) {
	n :: 256
	w := make([]f64, n)
	defer delete(w)
	window_fill(.Hann, w)
	sum: f64
	for v in w {sum += v}
	testing.expectf(t, abs(sum - n / 2) < 1e-9, "hann sum %v", sum)
	window_fill(.Blackman_Harris, w)
	testing.expectf(t, abs(w[0] - (0.35875 - 0.48829 + 0.14128 - 0.01168)) < 1e-15, "bh[0] %v", w[0])
	window_fill(.Rect, w)
	testing.expect(t, w[0] == 1 && w[n - 1] == 1)

	// Bad n is rejected.
	a := make([]f64, 16)
	b := make([]f64, 16)
	c := make([]f64, 16)
	d := make([]f64, 48)
	defer delete(a)
	defer delete(b)
	defer delete(c)
	defer delete(d)
	testing.expect(t, !fft_real(6, a, b, c, d), "n=6 accepted")
	testing.expect(t, !fft_real(1, a, b, c, d), "n=1 accepted")
	testing.expect(t, !fft_real(0, a, b, c, d), "n=0 accepted")
	testing.expect(t, !fft_real(1 << 25, a, b, c, d), "n=2^25 accepted")
	testing.expect(t, !fft_real(16, a[:8], b, c, d), "short x accepted")
	testing.expect(t, !fft_real(16, a, b[:8], c, d), "short re accepted")
	testing.expect(t, !fft_real(16, a, b, c, d[:31]), "short work accepted")
	testing.expect(t, !ifft_real(6, b, c, a, d), "ifft n=6 accepted")
}
