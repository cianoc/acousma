package core

import "base:intrinsics"
import "core:sync"

// Single-producer / single-consumer byte ring.
//
// Holds no pointers: the data area follows the header in the same allocation
// and is located from the Ring's own address each time, so the ring works
// when its memory is mapped at different addresses in two processes.
//
// None of the procs allocate, lock, block or touch `context` ("contextless"),
// so they are safe on the real-time thread.
//
// Record format: u32 length, payload, padding so (4 + len) is a multiple of 8.
// Records never wrap. If a record does not fit before the end of the buffer,
// the writer stores RING_WRAP (u32 0xFFFFFFFF) at the current offset and
// continues at offset 0. Every record is 8-aligned and capacity is a power
// of two >= 8, so at least 8 bytes remain before the end whenever any do,
// and the 4-byte marker always fits.
//
// A message whose padded record size exceeds capacity / 2 is refused outright
// (ring_write returns false, always), as is one with length >= 0xFFFFFFFF.
// With that bound, a wrapping write needs at most room + need < capacity
// bytes, so an empty ring can always accept any message ring_write allows:
// a writer retrying on false always progresses once the reader drains.

RING_WRAP :: u32(0xFFFFFFFF)
RING_ALIGN :: 8

Ring :: struct #align (64) {
	head:     u64, // total bytes written (writer-owned, release-stored)
	_pad0:    [56]u8,
	tail:     u64, // total bytes consumed (reader-owned, release-stored)
	_pad1:    [56]u8,
	capacity: u64, // power of two, >= 8; immutable after init
	_pad2:    [56]u8,
	// data area follows
}

#assert(size_of(Ring) == 192)
#assert(offset_of(Ring, tail) == 64)
#assert(offset_of(Ring, capacity) == 128)

ring_bytes_needed :: proc "contextless" (capacity: u64) -> int {
	return size_of(Ring) + int(capacity)
}

// Memory at r must be >= ring_bytes_needed(capacity) bytes and 64-aligned.
ring_init :: proc(r: ^Ring, capacity: u64) {
	assert(capacity >= 8 && capacity & (capacity - 1) == 0, "ring capacity must be a power of two >= 8")
	r.head = 0
	r.tail = 0
	r.capacity = capacity
}

@(private)
ring_data :: #force_inline proc "contextless" (r: ^Ring) -> [^]u8 {
	return ([^]u8)(uintptr(r) + uintptr(size_of(Ring)))
}

@(private)
padded_size :: #force_inline proc "contextless" (len: int) -> u64 {
	return (u64(len) + 4 + 7) &~ 7
}

// The longest message ring_write can ever accept on this ring (when empty).
ring_max_message :: proc "contextless" (r: ^Ring) -> int {
	return int(r.capacity / 2) - 4 // padded_size(n) <= capacity / 2 and capacity / 2 is a multiple of 8 (capacity >= 16)
}

ring_free_space :: proc "contextless" (r: ^Ring) -> u64 {
	head := sync.atomic_load_explicit(&r.head, .Acquire)
	tail := sync.atomic_load_explicit(&r.tail, .Acquire)
	return r.capacity - (head - tail)
}

// Writer side only. All-or-nothing; returns false (writing nothing) if full.
ring_write :: proc "contextless" (r: ^Ring, msg: []u8) -> bool {
	cap := r.capacity
	if u64(len(msg)) >= u64(RING_WRAP) {return false}
	need := padded_size(len(msg))
	if need > cap / 2 {return false}

	head := sync.atomic_load_explicit(&r.head, .Relaxed) // we own head
	tail := sync.atomic_load_explicit(&r.tail, .Acquire)
	free := cap - (head - tail)

	data := ring_data(r)
	off := head & (cap - 1)
	room := cap - off
	required := need
	if need > room {required = room + need}
	if required > free {return false}

	if need > room {
		(^u32)(&data[off])^ = RING_WRAP
		head += room
		off = 0
	}
	(^u32)(&data[off])^ = u32(len(msg))
	if len(msg) > 0 {
		intrinsics.mem_copy_non_overlapping(&data[off + 4], raw_data(msg), len(msg))
	}
	head += need
	sync.atomic_store_explicit(&r.head, head, .Release)
	return true
}

// Reader side only. Empty: (0, false). `out` too small: (needed, false) and
// the message stays queued.
ring_read :: proc "contextless" (r: ^Ring, out: []u8) -> (n: int, ok: bool) {
	cap := r.capacity
	tail := sync.atomic_load_explicit(&r.tail, .Relaxed) // we own tail
	head := sync.atomic_load_explicit(&r.head, .Acquire)
	data := ring_data(r)

	for tail != head {
		off := tail & (cap - 1)
		length := (^u32)(&data[off])^
		if length == RING_WRAP {
			tail += cap - off
			continue
		}
		n = int(length)
		if n > len(out) {
			if tail != sync.atomic_load_explicit(&r.tail, .Relaxed) {
				// Consume wrap markers we skipped; the message stays.
				sync.atomic_store_explicit(&r.tail, tail, .Release)
			}
			return n, false
		}
		if n > 0 {
			intrinsics.mem_copy_non_overlapping(raw_data(out), &data[off + 4], n)
		}
		tail += padded_size(n)
		sync.atomic_store_explicit(&r.tail, tail, .Release)
		return n, true
	}
	if tail != sync.atomic_load_explicit(&r.tail, .Relaxed) {
		sync.atomic_store_explicit(&r.tail, tail, .Release)
	}
	return 0, false
}
