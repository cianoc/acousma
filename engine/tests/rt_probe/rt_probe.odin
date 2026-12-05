package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:time"
import "engine:core"

// rt-probe: a manual check of a running engine's real-time clock (not part of
// `make test-odin`; build with `make rt-probe`).
//
//   build/rt-probe <shm-name> <socket-path>
//
// Takes the two names from the engine's READY line, attaches through the
// client library (build/libacousma_client.<ext>, as Lisp does), sends HELLO,
// then reads the timing record twice, one second apart, and prints the
// sample_time advance next to the expected (≈ sample rate) and the output
// latency. With the miniaudio driver sample_time advances by about the sample
// rate per second; with the null driver it stays put while idle.

when ODIN_OS == .Darwin {
	CLIENT_PATH :: "build/libacousma_client.dylib"
} else {
	CLIENT_PATH :: "build/libacousma_client.so"
}

main :: proc() {
	os.exit(run())
}

run :: proc() -> int {
	if len(os.args) != 3 {
		fmt.eprintln("usage: rt-probe <shm-name> <socket-path>   (both from the engine's READY line)")
		return 2
	}
	lib := posix.dlopen(CLIENT_PATH, posix.RTLD_LOCAL + {.NOW})
	if lib == nil {
		fmt.eprintfln("rt-probe: cannot load %s (run `make client` from the repository root): %s", CLIENT_PATH, posix.dlerror())
		return 1
	}
	defer posix.dlclose(lib)
	attach := cast(proc "c" (shm_name, socket_path: cstring) -> rawptr)posix.dlsym(lib, "ac_attach")
	detach := cast(proc "c" (h: rawptr))posix.dlsym(lib, "ac_detach")
	send := cast(proc "c" (h: rawptr, msg: [^]u8, len: i32) -> i32)posix.dlsym(lib, "ac_send")
	recv := cast(proc "c" (h: rawptr, buf: [^]u8, cap: i32, timeout_ms: i32) -> i32)posix.dlsym(lib, "ac_recv")
	timing := cast(proc "c" (h: rawptr, out: ^core.Timing) -> i32)posix.dlsym(lib, "ac_timing")
	host_now := cast(proc "c" () -> u64)posix.dlsym(lib, "ac_host_now_ns")
	if attach == nil || detach == nil || send == nil || recv == nil || timing == nil || host_now == nil {
		fmt.eprintln("rt-probe: the client library lacks an ac_* export")
		return 1
	}

	h := attach(strings.clone_to_cstring(os.args[1]), strings.clone_to_cstring(os.args[2]))
	if h == nil {
		fmt.eprintfln("rt-probe: cannot attach to %s / %s", os.args[1], os.args[2])
		return 1
	}
	defer detach(h)

	// HELLO -> HELLO_OK (other replies, e.g. LATE, are skipped).
	buf: [2048]u8
	n := core.encode_command(buf[:], 1, core.Cmd_Hello{protocol_version = core.PROTOCOL_VERSION})
	if n == 0 || send(h, &buf[0], i32(n)) != 1 {
		fmt.eprintln("rt-probe: cannot send HELLO")
		return 1
	}
	hello: core.Reply_Hello_Ok
	got_hello := false
	deadline := time.tick_now()
	for !got_hello && time.tick_since(deadline) < 5 * time.Second {
		m := recv(h, &buf[0], i32(len(buf)), 100)
		if m <= 0 {continue}
		rid, rep, ok := core.decode_reply(buf[:m])
		if !ok || rid != 1 {continue}
		hl, is_hello := rep.(core.Reply_Hello_Ok)
		if !is_hello {
			fmt.eprintfln("rt-probe: HELLO answered with %v", rep)
			return 1
		}
		hello, got_hello = hl, true
	}
	if !got_hello {
		fmt.eprintln("rt-probe: no HELLO_OK within 5 s")
		return 1
	}
	fmt.printfln("HELLO_OK: sample rate %v, block %d, outputs %d, output latency %d samples (%.2f ms)",
		hello.sample_rate, hello.block_size, hello.num_outputs, hello.output_latency,
		1000 * f64(hello.output_latency) / hello.sample_rate)

	a, b: core.Timing
	if timing(h, &a) != 1 {
		fmt.eprintln("rt-probe: cannot read the timing record")
		return 1
	}
	time.sleep(time.Second)
	if timing(h, &b) != 1 {
		fmt.eprintln("rt-probe: cannot read the timing record")
		return 1
	}
	dt_ns := i64(b.host_ns) - i64(a.host_ns)
	fmt.printfln("timing: sample_time %d -> %d, delta %d samples over 1 s (expected about %v while playing)",
		a.sample_time, b.sample_time, b.sample_time - a.sample_time, hello.sample_rate)
	if dt_ns > 0 {
		fmt.printfln("        host_ns delta %.3f s: %.1f samples/s by the engine's own stamps",
			f64(dt_ns) / 1e9, f64(b.sample_time - a.sample_time) * 1e9 / f64(dt_ns))
	} else {
		fmt.printfln("        host_ns did not advance (no block rendered between the reads, or the null driver: host_ns is 0 offline)")
	}
	if b.host_ns == 0 {
		fmt.printfln("        output latency in the timing record: %d samples; host_ns 0 (no block rendered yet, or no wall clock)", b.output_latency)
	} else {
		// host_ns is when the last block reaches the speakers: usually in the future.
		fmt.printfln("        output latency in the timing record: %d samples; the last block reaches the speakers in %.1f ms",
			b.output_latency, f64(i64(b.host_ns) - i64(host_now())) / 1e6)
	}
	return 0
}
