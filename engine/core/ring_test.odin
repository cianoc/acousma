package core

import "core:mem"
import "core:testing"
import "core:time"
import "core:thread"

@(private = "file")
make_ring :: proc(capacity: u64) -> ^Ring {
	p, _ := mem.alloc(ring_bytes_needed(capacity), 64)
	r := (^Ring)(p)
	ring_init(r, capacity)
	return r
}

@(test)
test_ring_roundtrip :: proc(t: ^testing.T) {
	r := make_ring(256)
	defer free(r)
	msg := []u8{'a', 'b', 'c'}
	testing.expect(t, ring_write(r, msg))
	out: [16]u8
	n, ok := ring_read(r, out[:])
	testing.expect(t, ok)
	testing.expect_value(t, n, 3)
	testing.expect_value(t, string(out[:n]), "abc")
	n, ok = ring_read(r, out[:])
	testing.expect(t, !ok)
	testing.expect_value(t, n, 0)
}

@(test)
test_ring_full_returns_false :: proc(t: ^testing.T) {
	r := make_ring(64)
	defer free(r)
	msg: [24]u8
	count := 0
	for ring_write(r, msg[:]) {
		count += 1
		if count > 10 {break}
	}
	testing.expect_value(t, count, 2)
	out: [32]u8
	_, ok := ring_read(r, out[:])
	testing.expect(t, ok)
	testing.expect(t, ring_write(r, msg[:]))
	testing.expect(t, !ring_write(r, msg[:]))
}

@(test)
test_ring_too_small_out_and_oversize :: proc(t: ^testing.T) {
	r := make_ring(64)
	defer free(r)
	msg: [10]u8
	testing.expect(t, ring_write(r, msg[:]))
	small: [4]u8
	n, ok := ring_read(r, small[:])
	testing.expect(t, !ok)
	testing.expect_value(t, n, 10)
	big: [16]u8
	n, ok = ring_read(r, big[:])
	testing.expect(t, ok)
	testing.expect_value(t, n, 10)
	huge: [60]u8
	testing.expect(t, !ring_write(r, huge[:]))
}

@(test)
test_ring_wraps :: proc(t: ^testing.T) {
	r := make_ring(128)
	defer free(r)
	buf: [64]u8
	out: [64]u8
	for i in 0 ..< 1000 {
		l := i % 60 + 1
		for j in 0 ..< l {buf[j] = u8(i + j)}
		if !testing.expect(t, ring_write(r, buf[:l])) {return}
		n, ok := ring_read(r, out[:])
		if !testing.expect(t, ok) {return}
		if !testing.expect_value(t, n, l) {return}
		for j in 0 ..< l {
			if out[j] != u8(i + j) {
				testing.fail_now(t, "payload mismatch")
			}
		}
	}
	testing.expect_value(t, ring_free_space(r), 128)
}

@(test)
test_ring_size_bound_regression :: proc(t: ^testing.T) {
	r := make_ring(64)
	defer free(r)
	out: [64]u8
	m10: [10]u8
	testing.expect(t, ring_write(r, m10[:]))
	_, ok := ring_read(r, out[:])
	testing.expect(t, ok) // head = tail = 16
	m52: [52]u8 // need 56 > 32: refused outright, even though ring is empty
	testing.expect(t, !ring_write(r, m52[:]))
	testing.expect_value(t, ring_free_space(r), 64)
	m28: [28]u8 // need 32 == capacity/2: accepted
	for i in 0 ..< 28 {m28[i] = u8(i + 1)}
	testing.expect(t, ring_write(r, m28[:])) // off 16, room 48: fits, head = 48
	n: int
	n, ok = ring_read(r, out[:])
	testing.expect(t, ok && n == 28) // tail = 48, room 16
	testing.expect(t, ring_write(r, m28[:])) // wraps: marker at 48, record at 0
	n, ok = ring_read(r, out[:])
	testing.expect(t, ok && n == 28)
	for i in 0 ..< 28 {
		testing.expect_value(t, out[i], u8(i + 1))
	}
	testing.expect_value(t, ring_free_space(r), 64)
}

@(test)
test_ring_wrap_blocked_by_unread :: proc(t: ^testing.T) {
	r := make_ring(64)
	defer free(r)
	out: [64]u8
	a, b, c: [20]u8 // each need 24
	for i in 0 ..< 20 {a[i] = 1; b[i] = 2; c[i] = u8(100 + i)}
	testing.expect(t, ring_write(r, a[:])) // [0,24)
	testing.expect(t, ring_write(r, b[:])) // [24,48), head 48, room 16
	// c needs wrap: 16 + 24 = 40 > free 16
	testing.expect(t, !ring_write(r, c[:]))
	n, ok := ring_read(r, out[:]) // frees [0,24): free = 40
	testing.expect(t, ok && n == 20 && out[0] == 1)
	testing.expect_value(t, ring_free_space(r), 40)
	testing.expect(t, ring_write(r, c[:])) // exactly fits: marker 16 + 24
	testing.expect_value(t, ring_free_space(r), 0)
	n, ok = ring_read(r, out[:])
	testing.expect(t, ok && n == 20 && out[0] == 2)
	n, ok = ring_read(r, out[:]) // skips marker, reads record at offset 0
	testing.expect(t, ok && n == 20)
	for i in 0 ..< 20 {
		testing.expect_value(t, out[i], u8(100 + i))
	}
	_, ok = ring_read(r, out[:])
	testing.expect(t, !ok)
}

@(private = "file")
Writer_Data :: struct {
	r: ^Ring,
}

@(test)
test_ring_two_threads :: proc(t: ^testing.T) {
	COUNT :: 1_000_000
	r := make_ring(4096)
	defer free(r)
	th := thread.create_and_start_with_poly_data(Writer_Data{r}, proc(d: Writer_Data) {
			buf: [32]u8
			for i in 0 ..< u64(COUNT) {
				l := 8 + int(i % 23)
				(^u64)(&buf[0])^ = i
				for j in 8 ..< l {buf[j] = u8(i) + u8(j)}
				for !ring_write(d.r, buf[:l]) {}
			}
		})
	out: [64]u8
	expected: u64 = 0
	deadline := time.time_add(time.now(), 30 * time.Second)
	spins := 0
	for expected < COUNT {
		n, ok := ring_read(r, out[:])
		if !ok {
			spins += 1
			if spins & 0xFFFF == 0 && time.diff(time.now(), deadline) < 0 {
				break
			}
			continue
		}
		l := 8 + int(expected % 23)
		if n != l {
			testing.fail_now(t, "bad length")
		}
		if (^u64)(&out[0])^ != expected {
			testing.fail_now(t, "sequence mismatch")
		}
		for j in 8 ..< l {
			if out[j] != u8(expected) + u8(j) {
				testing.fail_now(t, "payload mismatch")
			}
		}
		expected += 1
	}
	if expected < COUNT {
		// Writer may be stuck on a full ring: drain so join cannot hang.
		testing.fail_now(t, "timed out waiting for writer")
	}
	thread.join(th)
	thread.destroy(th)
	testing.expect_value(t, expected, u64(COUNT))
}
