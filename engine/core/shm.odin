package core

import "base:intrinsics"
import "core:c"
import "core:strings"
import "core:sync"
import "core:sys/posix"

// The shared region between the engine process and its client (POSIX shared
// memory, mapped at different addresses in each process: no pointers inside).
//
// Layout (cross-process ABI, read by the C client library and Lisp):
//
//   offset 0                 Shm_Header (56 bytes, padded to 64)
//   cmd_ring_offset   (64)   command ring, client -> engine: Ring header (192) + 1 MiB data
//   reply_ring_offset        reply ring, engine -> client: Ring header (192) + 1 MiB data
//   timing_offset            Timing record (32 bytes, padded to 64)
//
// Every part is 64-byte aligned. The engine fills the rings and the timing
// record first and writes the header last, with `magic` stored (release) after
// every other field: a client that sees SHM_MAGIC (acquire) sees a complete
// region. Offsets are stored in the header so a client never computes them.
//
// Names: "/acm-<pid>" by default. macOS limits POSIX shm names to 31
// characters (PSHMNAMLEN), leading slash included; shm_name_valid enforces
// that and a single leading slash on every platform.

SHM_MAGIC :: u32(0x314D4341) // "ACM1" little-endian
SHM_RING_BYTES :: u64(1 << 20) // data bytes per ring
SHM_NAME_MAX :: 31
SHM_ALIGN :: 64

Shm_Header :: struct {
	magic:             u32,
	protocol_version:  u32,
	sample_rate:       f64,
	block_size:        u32,
	num_outputs:       u32,
	output_latency:    i64,
	cmd_ring_offset:   u64,
	reply_ring_offset: u64,
	timing_offset:     u64,
}
#assert(offset_of(Shm_Header, magic) == 0)
#assert(offset_of(Shm_Header, protocol_version) == 4)
#assert(offset_of(Shm_Header, sample_rate) == 8)
#assert(offset_of(Shm_Header, block_size) == 16)
#assert(offset_of(Shm_Header, num_outputs) == 20)
#assert(offset_of(Shm_Header, output_latency) == 24)
#assert(offset_of(Shm_Header, cmd_ring_offset) == 32)
#assert(offset_of(Shm_Header, reply_ring_offset) == 40)
#assert(offset_of(Shm_Header, timing_offset) == 48)
#assert(size_of(Shm_Header) == 56)

// The engine's clock position, written once per block by the thread that runs
// rt_tick (seqlock: seq is odd while a write is in progress). All fields are
// accessed atomically; read it with timing_read.
// - sample_time S is the render sample at the start of a block.
// - host_ns H is physical: the monotonic host time at which render sample S
//   reaches the speakers, as well as the engine can measure it. It is 0 when
//   there is no wall clock (null driver).
// - output_latency L, in samples, is for scheduling only. It is the constant
//   offset the engine applies to scheduled times: an event at speaker time T is
//   rendered at sample T − L. L = device latency + FIFO depth + block.
Timing :: struct {
	seq:            u64,
	sample_time:    i64,
	host_ns:        u64,
	output_latency: i64,
}
#assert(size_of(Timing) == 32)
#assert(offset_of(Timing, seq) == 0)
#assert(offset_of(Timing, sample_time) == 8)
#assert(offset_of(Timing, host_ns) == 16)
#assert(offset_of(Timing, output_latency) == 24)

Shm_Layout :: struct {
	cmd_ring_offset:   int,
	reply_ring_offset: int,
	timing_offset:     int,
	total_size:        int,
}

@(private = "file")
align_up :: #force_inline proc "contextless" (n: int) -> int {
	return (n + SHM_ALIGN - 1) &~ (SHM_ALIGN - 1)
}

shm_layout :: proc "contextless" () -> Shm_Layout {
	l: Shm_Layout
	l.cmd_ring_offset = align_up(size_of(Shm_Header))
	l.reply_ring_offset = align_up(l.cmd_ring_offset + ring_bytes_needed(SHM_RING_BYTES))
	l.timing_offset = align_up(l.reply_ring_offset + ring_bytes_needed(SHM_RING_BYTES))
	l.total_size = align_up(l.timing_offset + size_of(Timing))
	return l
}

// `base` is a fresh mapping of at least l.total_size bytes, 64-aligned (mmap is
// page-aligned). Initialises both rings and the timing record, then the header,
// magic last.
shm_region_init :: proc(base: rawptr, l: Shm_Layout, sample_rate: f64, block_size, num_outputs: u32, output_latency: i64) {
	b := uintptr(base)
	ring_init((^Ring)(b + uintptr(l.cmd_ring_offset)), SHM_RING_BYTES)
	ring_init((^Ring)(b + uintptr(l.reply_ring_offset)), SHM_RING_BYTES)
	(^Timing)(b + uintptr(l.timing_offset))^ = {output_latency = output_latency}

	h := (^Shm_Header)(base)
	h.protocol_version = PROTOCOL_VERSION
	h.sample_rate = sample_rate
	h.block_size = block_size
	h.num_outputs = num_outputs
	h.output_latency = output_latency
	h.cmd_ring_offset = u64(l.cmd_ring_offset)
	h.reply_ring_offset = u64(l.reply_ring_offset)
	h.timing_offset = u64(l.timing_offset)
	sync.atomic_thread_fence(.Release)
	sync.atomic_store_explicit(&h.magic, SHM_MAGIC, .Release)
}

// Locates the parts of a region of `size` bytes from its header. False if the
// magic or version is wrong or an offset does not fit.
shm_region_parts :: proc "contextless" (base: rawptr, size: int) -> (cmd, reply: ^Ring, timing: ^Timing, ok: bool) {
	if size < size_of(Shm_Header) {return}
	h := (^Shm_Header)(base)
	if sync.atomic_load_explicit(&h.magic, .Acquire) != SHM_MAGIC {return}
	if h.protocol_version != PROTOCOL_VERSION {return}
	sz := u64(size)
	fits :: proc "contextless" (off, need, size: u64) -> bool {
		return off % SHM_ALIGN == 0 && off <= size && need <= size - off
	}
	need_ring := u64(ring_bytes_needed(SHM_RING_BYTES))
	if !fits(h.cmd_ring_offset, need_ring, sz) || !fits(h.reply_ring_offset, need_ring, sz) || !fits(h.timing_offset, size_of(Timing), sz) {
		return
	}
	b := uintptr(base)
	cmd = (^Ring)(b + uintptr(h.cmd_ring_offset))
	reply = (^Ring)(b + uintptr(h.reply_ring_offset))
	timing = (^Timing)(b + uintptr(h.timing_offset))
	if cmd.capacity != SHM_RING_BYTES || reply.capacity != SHM_RING_BYTES {return}
	return cmd, reply, timing, true
}

// ---------------------------------------------------------------- timing

// Monotonic host time in nanoseconds: clock_gettime(CLOCK_MONOTONIC), the
// clock the client library compares Timing.host_ns against. On macOS and
// Linux this is served from user space (commpage / vDSO), not a system call.
host_now_ns :: proc "contextless" () -> u64 {
	ts: posix.timespec
	posix.clock_gettime(.MONOTONIC, &ts)
	return u64(ts.tv_sec) * 1_000_000_000 + u64(ts.tv_nsec)
}

// Single writer only (the thread running rt_tick). Never blocks.
timing_write :: proc "contextless" (t: ^Timing, sample_time: i64, host_ns: u64, output_latency: i64) {
	seq := sync.atomic_load_explicit(&t.seq, .Relaxed) // we own seq
	sync.atomic_store_explicit(&t.seq, seq + 1, .Relaxed) // odd: writing
	sync.atomic_thread_fence(.Release) // the odd seq is visible before any data store
	sync.atomic_store_explicit(&t.sample_time, sample_time, .Relaxed)
	sync.atomic_store_explicit(&t.host_ns, host_ns, .Relaxed)
	sync.atomic_store_explicit(&t.output_latency, output_latency, .Relaxed)
	sync.atomic_store_explicit(&t.seq, seq + 2, .Release) // even: data published
}

// Any number of readers, any process. Retries until it reads a consistent
// snapshot (even seq, unchanged across the data loads). The writer never
// waits on readers, and each write takes a few nanoseconds.
timing_read :: proc "contextless" (t: ^Timing) -> Timing {
	for {
		s1 := sync.atomic_load_explicit(&t.seq, .Acquire)
		if s1 & 1 != 0 {
			intrinsics.cpu_relax()
			continue
		}
		r := Timing {
			seq            = s1,
			sample_time    = sync.atomic_load_explicit(&t.sample_time, .Relaxed),
			host_ns        = sync.atomic_load_explicit(&t.host_ns, .Relaxed),
			output_latency = sync.atomic_load_explicit(&t.output_latency, .Relaxed),
		}
		sync.atomic_thread_fence(.Acquire) // data loads complete before the re-check
		if sync.atomic_load_explicit(&t.seq, .Relaxed) == s1 {return r}
		intrinsics.cpu_relax()
	}
}

// ---------------------------------------------------------------- shm objects

// Checks a POSIX shm name: one leading slash, no other slash, 2..31 characters.
shm_name_valid :: proc(name: string) -> (ok: bool, reason: string) {
	if len(name) < 2 || name[0] != '/' {return false, "must start with '/' followed by at least one character"}
	if len(name) > SHM_NAME_MAX {return false, "is longer than 31 characters (the macOS limit)"}
	if strings.index_byte(name[1:], '/') >= 0 {return false, "must not contain '/' after the first character"}
	if strings.index_byte(name, 0) >= 0 {return false, "must not contain NUL"}
	return true, ""
}

@(private = "file")
open_shm :: proc(name: string, flags: posix.O_Flags) -> posix.FD {
	cname := strings.clone_to_cstring(name, context.temp_allocator)
	when ODIN_OS == .Darwin {
		return posix.shm_open(cname, flags, c.uint(0o600)) // variadic: pass the mode as a promoted int
	} else {
		return posix.shm_open(cname, flags, posix.mode_t{.IRUSR, .IWUSR})
	}
}

@(private = "file")
map_fd :: proc(fd: posix.FD, size: int) -> rawptr {
	p := posix.mmap(nil, c.size_t(size), {.READ, .WRITE}, {.SHARED}, fd, 0)
	return nil if p == posix.MAP_FAILED else p
}

// Creates a new shm object `name` of `size` bytes (zero-filled) and maps it.
// Fails with EEXIST if the name exists: an existing object is never reused.
// On any failure nothing is left behind. Returns the failing call's errno.
shm_create_errno :: proc(name: string, size: int) -> (p: rawptr, err: posix.Errno) {
	if ok, _ := shm_name_valid(name); !ok {return nil, .EINVAL}
	fd := open_shm(name, {.CREAT, .EXCL, .RDWR})
	if fd < 0 {return nil, posix.errno()}
	defer posix.close(fd)
	if posix.ftruncate(fd, posix.off_t(size)) != .OK {
		err = posix.errno()
		shm_remove(name)
		return nil, err
	}
	p = map_fd(fd, size)
	if p == nil {
		err = posix.errno()
		shm_remove(name)
		return nil, err
	}
	return p, .NONE
}

shm_create :: proc(name: string, size: int) -> (rawptr, bool) {
	p, err := shm_create_errno(name, size)
	return p, err == .NONE
}

// Maps an existing shm object read-write; size is the object's size (fstat).
shm_attach :: proc(name: string) -> (p: rawptr, size: int, ok: bool) {
	if vok, _ := shm_name_valid(name); !vok {return}
	fd := open_shm(name, {.RDWR})
	if fd < 0 {return}
	defer posix.close(fd)
	st: posix.stat_t
	if posix.fstat(fd, &st) != .OK || st.st_size <= 0 {return}
	size = int(st.st_size)
	p = map_fd(fd, size)
	if p == nil {return nil, 0, false}
	return p, size, true
}

shm_detach :: proc(p: rawptr, size: int) {
	if p != nil {posix.munmap(p, c.size_t(size))}
}

// Unlinks the name; existing mappings stay valid. False if it did not exist.
shm_remove :: proc(name: string) -> bool {
	cname := strings.clone_to_cstring(name, context.temp_allocator)
	return posix.shm_unlink(cname) == .OK
}
