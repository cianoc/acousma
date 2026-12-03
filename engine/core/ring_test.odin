package core

import "core:mem"
import "core:testing"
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
			for i in 0 ..< u64(COUNT) {
				v := i
				b := (^[8]u8)(&v)^
				for !ring_write(d.r, b[:]) {}
			}
		})
	out: [16]u8
	expected: u64 = 0
	for expected < COUNT {
		n, ok := ring_read(r, out[:])
		if !ok {continue}
		if n != 8 {
			testing.fail_now(t, "bad length")
		}
		got := (^u64)(&out[0])^
		if got != expected {
			testing.fail_now(t, "sequence mismatch")
		}
		expected += 1
	}
	thread.join(th)
	thread.destroy(th)
	testing.expect_value(t, expected, u64(COUNT))
}
