package client

// C-ABI client library for the Acousma engine process (build/libacousma_client.<ext>),
// loaded by Common Lisp through CFFI. It maps the engine's shared region
// (engine/core/shm.odin) and moves protocol messages (engine/core/protocol.odin)
// through the command and reply rings. Message bytes are opaque here.
//
// Exports (all `proc "c"`, fixed-width types):
//
//   ac_attach(shm_name, socket_path: cstring) -> rawptr   handle, nil on any failure
//   ac_detach(h)                                          safe on nil
//   ac_send(h, msg, len: i32) -> i32                      1 sent, 0 ring full (retry), -1 error
//   ac_recv(h, buf, cap, timeout_ms: i32) -> i32          bytes, 0 timeout, -needed if cap too small
//   ac_timing(h, out: ^Timing) -> i32                     1 ok, 0 error
//   ac_host_now_ns() -> u64                               CLOCK_MONOTONIC, same clock as Timing.host_ns
//
// Timing layout (4 x 8 bytes, little-endian, offsets 0/8/16/24):
//   seq u64, sample_time i64, host_ns u64, output_latency i64
// ac_timing returns a consistent snapshot (seqlock read).
//
// Threading: the library itself is not thread-safe per direction. At most one
// thread may call ac_send at a time (the caller serialises senders, e.g. with
// a lock) and at most one thread may call ac_recv at a time. One sender and
// one receiver may run concurrently. ac_timing is safe from any thread.
// ac_attach and ac_detach must not race with other calls on the same handle.
//
// Draining contract: while the engine's reply ring is full it retries the
// reply and does not drain commands. A client must therefore keep draining
// replies (ac_recv) independently of sending commands; a client that only
// sends and never receives can deadlock itself once the reply ring fills.
//
// ac_send writes the message to the command ring and then sends one wake byte
// to the engine's Unix datagram socket. The socket is non-blocking and a
// failed wake send (for example a full socket buffer) is ignored: the engine
// also polls the ring every 10 ms, so the message is delivered regardless.
//
// ac_recv waits by polling the reply ring every 0.5 ms; timeout_ms 0 checks
// once, a negative timeout is treated as 0. If `cap` is too small the message
// stays in the ring and -needed is returned. Invalid arguments (nil handle or
// buf, cap < 0) return I32_MIN, which cannot be a valid -needed.

import "base:runtime"
import "core:sys/posix"
import "core:time"
import "engine:core"

Handle :: struct {
	base:   rawptr,
	size:   int,
	cmd:    ^core.Ring,
	reply:  ^core.Ring,
	timing: ^core.Timing,
	sock:   posix.FD,
	addr:   posix.sockaddr_un,
}

RECV_POLL :: 500 * time.Microsecond

@(export)
ac_attach :: proc "c" (shm_name: cstring, socket_path: cstring) -> rawptr {
	context = runtime.default_context()
	if shm_name == nil || socket_path == nil {return nil}
	h := new(Handle)
	h.sock = -1
	base, size, ok := core.shm_attach(string(shm_name))
	if !ok {
		free(h)
		return nil
	}
	h.base, h.size = base, size
	cmd, reply, timing, pok := core.shm_region_parts(base, size)
	if !pok {
		core.shm_detach(base, size)
		free(h)
		return nil
	}
	h.cmd, h.reply, h.timing = cmd, reply, timing

	path := string(socket_path)
	if len(path) == 0 || len(path) >= len(h.addr.sun_path) {
		core.shm_detach(base, size)
		free(h)
		return nil
	}
	h.addr.sun_family = .UNIX
	copy(h.addr.sun_path[:], path)
	h.sock = posix.socket(.UNIX, .DGRAM)
	if h.sock < 0 {
		core.shm_detach(base, size)
		free(h)
		return nil
	}
	flags := posix.fcntl(h.sock, .GETFL)
	if flags < 0 || posix.fcntl(h.sock, .SETFL, flags | posix.O_NONBLOCK) < 0 {
		posix.close(h.sock)
		core.shm_detach(base, size)
		free(h)
		return nil
	}
	return h
}

@(export)
ac_detach :: proc "c" (h: rawptr) {
	context = runtime.default_context()
	if h == nil {return}
	c := (^Handle)(h)
	if c.sock >= 0 {posix.close(c.sock)}
	core.shm_detach(c.base, c.size)
	free(c)
}

@(export)
ac_send :: proc "c" (h: rawptr, msg: [^]u8, len: i32) -> i32 {
	if h == nil || msg == nil || len <= 0 {return -1}
	c := (^Handle)(h)
	// A message the ring can never hold is an error, not "full".
	if core.ring_max_message(c.cmd) < int(len) {return -1}
	if !core.ring_write(c.cmd, msg[:len]) {return 0}
	wake := [1]u8{1}
	// Best effort: non-blocking, failure ignored (the engine polls every 10 ms).
	posix.sendto(c.sock, &wake, 1, {}, (^posix.sockaddr)(&c.addr), posix.socklen_t(size_of(c.addr)))
	return 1
}

@(export)
ac_recv :: proc "c" (h: rawptr, buf: [^]u8, cap: i32, timeout_ms: i32) -> i32 {
	context = runtime.default_context()
	if h == nil || buf == nil || cap < 0 {return min(i32)}
	c := (^Handle)(h)
	start := time.tick_now()
	timeout := time.Duration(max(timeout_ms, 0)) * time.Millisecond
	for {
		n, ok := core.ring_read(c.reply, buf[:cap])
		if ok {return i32(n)}
		if n > 0 {return -i32(n)}
		if time.tick_since(start) >= timeout {return 0}
		time.sleep(RECV_POLL)
	}
}

@(export)
ac_timing :: proc "c" (h: rawptr, out: ^core.Timing) -> i32 {
	if h == nil || out == nil {return 0}
	out^ = core.timing_read((^Handle)(h).timing)
	return 1
}

@(export)
ac_host_now_ns :: proc "c" () -> u64 {
	return core.host_now_ns()
}
