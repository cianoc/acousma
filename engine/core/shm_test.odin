package core

import "core:fmt"
import "core:mem"
import "core:sync"
import "core:sys/posix"
import "core:testing"
import "core:thread"

@(private = "file")
test_shm_name :: proc(tag: string) -> string {
	return fmt.tprintf("/acm-t%s%d", tag, posix.getpid())
}

@(test)
test_shm_create_attach :: proc(t: ^testing.T) {
	name := test_shm_name("a")
	SIZE :: 4096
	p, ok := shm_create(name, SIZE)
	if !testing.expect(t, ok, "shm_create failed") {return}
	defer shm_remove(name)
	defer shm_detach(p, SIZE)

	a := ([^]u8)(p)[:SIZE]
	for i in 0 ..< SIZE {a[i] = u8(i * 7 + 3)}

	q, size, aok := shm_attach(name)
	if !testing.expect(t, aok, "shm_attach failed") {return}
	defer shm_detach(q, size)
	testing.expect(t, size >= SIZE, "attached size too small")
	testing.expect(t, q != p, "second mapping should be a distinct address")
	b := ([^]u8)(q)[:SIZE]
	same := true
	for i in 0 ..< SIZE {if b[i] != u8(i * 7 + 3) {same = false}}
	testing.expect(t, same, "pattern differs in the second mapping")

	// Writes through one mapping show in the other.
	b[100] = 0xEE
	testing.expect_value(t, a[100], 0xEE)

	// The name exists: creating it again fails with EEXIST (never silently reused).
	_, err := shm_create_errno(name, SIZE)
	testing.expect_value(t, err, posix.Errno.EEXIST)
}

@(test)
test_shm_remove_and_attach_missing :: proc(t: ^testing.T) {
	name := test_shm_name("r")
	p, ok := shm_create(name, 4096)
	if !testing.expect(t, ok) {return}
	shm_detach(p, 4096)
	testing.expect(t, shm_remove(name))
	_, _, aok := shm_attach(name)
	testing.expect(t, !aok, "attach after unlink should fail")
}

@(test)
test_shm_name_validation :: proc(t: ^testing.T) {
	ok, _ := shm_name_valid("/acm-123")
	testing.expect(t, ok)
	ok, _ = shm_name_valid("acm-123")
	testing.expect(t, !ok, "leading slash required")
	ok, _ = shm_name_valid("/")
	testing.expect(t, !ok, "empty name after the slash")
	ok, _ = shm_name_valid("/a/b")
	testing.expect(t, !ok, "no slash after the first")
	ok, _ = shm_name_valid("/123456789012345678901234567890") // 31 chars
	testing.expect(t, ok)
	ok, _ = shm_name_valid("/1234567890123456789012345678901") // 32 chars
	testing.expect(t, !ok, "longer than 31 characters")
}

@(test)
test_shm_header_layout :: proc(t: ^testing.T) {
	testing.expect_value(t, offset_of(Shm_Header, magic), 0)
	testing.expect_value(t, offset_of(Shm_Header, protocol_version), 4)
	testing.expect_value(t, offset_of(Shm_Header, sample_rate), 8)
	testing.expect_value(t, offset_of(Shm_Header, block_size), 16)
	testing.expect_value(t, offset_of(Shm_Header, num_outputs), 20)
	testing.expect_value(t, offset_of(Shm_Header, output_latency), 24)
	testing.expect_value(t, offset_of(Shm_Header, cmd_ring_offset), 32)
	testing.expect_value(t, offset_of(Shm_Header, reply_ring_offset), 40)
	testing.expect_value(t, offset_of(Shm_Header, timing_offset), 48)
	testing.expect_value(t, size_of(Shm_Header), 56)
	testing.expect_value(t, size_of(Timing), 32)

	l := shm_layout()
	testing.expect_value(t, l.cmd_ring_offset % 64, 0)
	testing.expect_value(t, l.reply_ring_offset % 64, 0)
	testing.expect_value(t, l.timing_offset % 64, 0)
	testing.expect(t, l.cmd_ring_offset >= size_of(Shm_Header))
	testing.expect(t, l.reply_ring_offset >= l.cmd_ring_offset + ring_bytes_needed(SHM_RING_BYTES))
	testing.expect(t, l.timing_offset >= l.reply_ring_offset + ring_bytes_needed(SHM_RING_BYTES))
	testing.expect(t, l.total_size >= l.timing_offset + size_of(Timing))
}

@(test)
test_shm_region_init :: proc(t: ^testing.T) {
	l := shm_layout()
	base, _ := mem.alloc(l.total_size, 64)
	defer free(base)
	shm_region_init(base, l, 44100, 128, 3, 7)

	h := (^Shm_Header)(base)
	testing.expect_value(t, h.magic, SHM_MAGIC)
	testing.expect_value(t, h.protocol_version, u32(PROTOCOL_VERSION))
	testing.expect_value(t, h.sample_rate, 44100)
	testing.expect_value(t, h.block_size, 128)
	testing.expect_value(t, h.num_outputs, 3)
	testing.expect_value(t, h.output_latency, 7)
	testing.expect_value(t, h.cmd_ring_offset, u64(l.cmd_ring_offset))
	testing.expect_value(t, h.reply_ring_offset, u64(l.reply_ring_offset))
	testing.expect_value(t, h.timing_offset, u64(l.timing_offset))

	cmd, reply, timing, ok := shm_region_parts(base, l.total_size)
	if !testing.expect(t, ok) {return}
	testing.expect_value(t, cmd.capacity, SHM_RING_BYTES)
	testing.expect_value(t, reply.capacity, SHM_RING_BYTES)
	testing.expect_value(t, timing.seq, 0)

	msg := [3]u8{1, 2, 3}
	testing.expect(t, ring_write(cmd, msg[:]))
	out: [8]u8
	n, rok := ring_read(cmd, out[:])
	testing.expect(t, rok && n == 3)

	// Too small, or bad magic: refused.
	_, _, _, ok = shm_region_parts(base, l.timing_offset + size_of(Timing) - 1)
	testing.expect(t, !ok)
	h.magic = 0
	_, _, _, ok = shm_region_parts(base, l.total_size)
	testing.expect(t, !ok)
}

// ---------------------------------------------------------------- timing

Seqlock_Test :: struct {
	timing: Timing,
	done:   bool, // atomic
	bad:    int,
	reads:  int,
}

SEQLOCK_WRITES :: 1_000_000

@(private = "file")
seqlock_writer :: proc(s: ^Seqlock_Test) {
	for i in 1 ..= SEQLOCK_WRITES {
		timing_write(&s.timing, i64(i), u64(i), 0)
	}
	sync.atomic_store_explicit(&s.done, true, .Release)
}

@(private = "file")
seqlock_reader :: proc(s: ^Seqlock_Test) {
	last: i64 = 0
	for !sync.atomic_load_explicit(&s.done, .Acquire) {
		r := timing_read(&s.timing)
		if u64(r.sample_time) != r.host_ns || r.sample_time < last || r.seq & 1 != 0 {s.bad += 1}
		last = r.sample_time
		s.reads += 1
	}
}

@(test)
test_timing_seqlock :: proc(t: ^testing.T) {
	s := new(Seqlock_Test)
	defer free(s)
	r := thread.create_and_start_with_poly_data(s, seqlock_reader)
	w := thread.create_and_start_with_poly_data(s, seqlock_writer)
	thread.join(w)
	thread.join(r)
	thread.destroy(w)
	thread.destroy(r)
	testing.expect_value(t, s.bad, 0)
	testing.expect(t, s.reads > 0)
	final := timing_read(&s.timing)
	testing.expect_value(t, final.sample_time, SEQLOCK_WRITES)
	testing.expect_value(t, final.seq, 2 * SEQLOCK_WRITES)
}

@(test)
test_host_now_ns_monotonic :: proc(t: ^testing.T) {
	a := host_now_ns()
	b := host_now_ns()
	testing.expect(t, a > 0)
	testing.expect(t, b >= a)
	// Same clock as clock_gettime(CLOCK_MONOTONIC).
	ts: posix.timespec
	posix.clock_gettime(.MONOTONIC, &ts)
	c := u64(ts.tv_sec) * 1_000_000_000 + u64(ts.tv_nsec)
	d := host_now_ns()
	testing.expect(t, b <= c && c <= d, "host_now_ns is not CLOCK_MONOTONIC")
}
