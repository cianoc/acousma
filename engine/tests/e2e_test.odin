package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:time"
import "engine:core"

// Tests of build/libacousma_client.<ext> through dlopen and its C ABI, the way
// Lisp uses it (run `make engine client fixtures` first; `make test-odin` does).

when ODIN_OS == .Darwin {
	CLIENT_PATH :: "build/libacousma_client.dylib"
} else {
	CLIENT_PATH :: "build/libacousma_client.so"
}

Client_Api :: struct {
	lib:         posix.Symbol_Table,
	attach:      proc "c" (shm_name, socket_path: cstring) -> rawptr,
	detach:      proc "c" (h: rawptr),
	send:        proc "c" (h: rawptr, msg: [^]u8, len: i32) -> i32,
	recv:        proc "c" (h: rawptr, buf: [^]u8, cap: i32, timeout_ms: i32) -> i32,
	timing:      proc "c" (h: rawptr, out: ^core.Timing) -> i32,
	host_now_ns: proc "c" () -> u64,
}

client_open :: proc(t: ^testing.T) -> (api: Client_Api, ok: bool) {
	api.lib = posix.dlopen(CLIENT_PATH, posix.RTLD_LOCAL + {.NOW})
	if !testing.expectf(t, api.lib != nil, "cannot load %s (run `make client`)", CLIENT_PATH) {return}
	sym :: proc(lib: posix.Symbol_Table, name: cstring) -> rawptr {return posix.dlsym(lib, name)}
	api.attach = cast(type_of(api.attach))sym(api.lib, "ac_attach")
	api.detach = cast(type_of(api.detach))sym(api.lib, "ac_detach")
	api.send = cast(type_of(api.send))sym(api.lib, "ac_send")
	api.recv = cast(type_of(api.recv))sym(api.lib, "ac_recv")
	api.timing = cast(type_of(api.timing))sym(api.lib, "ac_timing")
	api.host_now_ns = cast(type_of(api.host_now_ns))sym(api.lib, "ac_host_now_ns")
	if !testing.expect(t, api.attach != nil && api.detach != nil && api.send != nil && api.recv != nil && api.timing != nil && api.host_now_ns != nil, "missing ac_* export") {
		posix.dlclose(api.lib)
		return
	}
	return api, true
}

client_close :: proc(api: ^Client_Api) {
	posix.dlclose(api.lib)
}

// A LOAD_SYNTHDEF binding descriptor `name` of the library at `path` to the same display name.
// Allocated from the temp allocator.
load_one_cmd :: proc(path, name: string) -> core.Cmd_Load_Synthdef {
	c, _ := core.make_load_cmd({{path, name, name}}, context.temp_allocator)
	return c
}

// Sends one command (retrying while the ring is full) and returns its reply,
// skipping replies to other requests (LATE has request id 0).
rpc :: proc(t: ^testing.T, api: ^Client_Api, h: rawptr, rid: u64, c: core.Command, timeout_ms: i32 = 5000, loc := #caller_location) -> (r: core.Reply, ok: bool) {
	buf := make([]u8, 2048, context.temp_allocator) // decoded replies borrow it
	n := core.encode_command(buf, rid, c)
	if !testing.expect(t, n > 0, "encode failed", loc = loc) {return}
	sent: i32
	for tries := 0; tries < 1000; tries += 1 {
		sent = api.send(h, raw_data(buf), i32(n))
		if sent != 0 {break}
		time.sleep(time.Millisecond)
	}
	if !testing.expect_value(t, sent, 1, loc = loc) {return}
	deadline := time.tick_now()
	for time.tick_since(deadline) < time.Duration(timeout_ms) * time.Millisecond {
		got := api.recv(h, raw_data(buf), i32(len(buf)), 100)
		if got < 0 {
			testing.expectf(t, false, "reply too large: %d", got, loc = loc)
			return
		}
		if got == 0 {continue}
		rrid, rep, dok := core.decode_reply(buf[:got])
		if !testing.expect(t, dok, "undecodable reply", loc = loc) {return}
		if rrid != rid {
			testing.expectf(t, rrid == 0, "reply for request %d while waiting for %d", rrid, rid, loc = loc)
			continue
		}
		return rep, true
	}
	testing.expectf(t, false, "no reply to request %d", rid, loc = loc)
	return
}

@(test)
test_engine_process_render :: proc(t: ^testing.T) {
	api, aok := client_open(t)
	if !aok {return}
	defer client_close(&api)

	cwd, cerr := os.get_working_directory(context.temp_allocator)
	if !testing.expect(t, cerr == nil, "no working directory") {return}
	fixture := fmt.tprintf("%s/%s", cwd, FIXTURE_PATH)
	wav := fmt.tprintf("%s/build/e2e.wav", cwd)
	os.remove(wav)
	if !testing.expectf(t, os.exists(fixture), "fixture %s missing (run `make fixtures`)", fixture) {return}

	name := fmt.tprintf("/acm-e2e-%d", posix.getpid())
	core.shm_remove(name) // a stale leftover
	e, ok := engine_start(t, "--shm", name, "--driver", "null")
	if !ok {return}
	sock := ""
	done := false
	defer {
		if !done {
			_ = os.process_kill(e.p)
			_, _ = os.process_wait(e.p)
			os.close(e.stdin_w)
			os.close(e.stdout_r)
			os.close(e.stderr_r)
		}
		// Never leave names behind, whatever failed.
		core.shm_remove(name)
		if sock != "" {os.remove(sock)}
		os.remove(fmt.tprintf("/tmp/acm-%d.sock", e.p.pid))
	}

	fields := strings.fields(read_line(e.stdout_r), context.temp_allocator)
	if !testing.expectf(t, len(fields) == 3 && fields[0] == "READY" && fields[1] == name, "bad READY line %v", fields) {return}
	sock = fields[2]

	h := api.attach(strings.clone_to_cstring(name, context.temp_allocator), strings.clone_to_cstring(sock, context.temp_allocator))
	if !testing.expect(t, h != nil, "ac_attach failed") {return}
	defer api.detach(h)

	rid: u64 = 1
	next :: proc(rid: ^u64) -> u64 {
		rid^ += 1
		return rid^ - 1
	}

	r, rok := rpc(t, &api, h, next(&rid), core.Cmd_Hello{protocol_version = core.PROTOCOL_VERSION})
	if !rok {return}
	hello, is_hello := r.(core.Reply_Hello_Ok)
	if !testing.expectf(t, is_hello, "want HELLO_OK, got %v", r) {return}
	testing.expect_value(t, hello.sample_rate, 48000)
	testing.expect_value(t, hello.block_size, 64)

	r, rok = rpc(t, &api, h, next(&rid), load_one_cmd(fixture, "fixture_ramp"))
	if !rok {return}
	testing.expectf(t, r == core.Reply(core.Reply_Ok{}), "LOAD_SYNTHDEF: %v", r)

	r, rok = rpc(t, &api, h, next(&rid), core.Cmd_New_Node{node_id = 1, def_name = "fixture_ramp", time = 100})
	if !rok {return}
	testing.expectf(t, r == core.Reply(core.Reply_Ok{}), "NEW_NODE: %v", r)

	r, rok = rpc(t, &api, h, next(&rid), core.Cmd_Free_Node{node_id = 1, time = 4000})
	if !rok {return}
	testing.expectf(t, r == core.Reply(core.Reply_Ok{}), "FREE_NODE: %v", r)

	r, rok = rpc(t, &api, h, next(&rid), core.Cmd_Render{until = 4800, path = wav, format = 1}, 10000)
	if !rok {return}
	testing.expectf(t, r == core.Reply(core.Reply_Ok{}), "RENDER: %v", r)

	tm: core.Timing
	testing.expect_value(t, api.timing(h, &tm), 1)
	testing.expect(t, tm.host_ns <= api.host_now_ns(), "timing host_ns is in the future")

	got, sr, wok := core.wav_read(wav)
	defer core.wav_free(got)
	if testing.expect(t, wok, "wav_read failed") {
		testing.expect_value(t, sr, 48000)
		if testing.expect_value(t, len(got), 2) && testing.expect_value(t, len(got[0]), 4800) {
			testing.expect_value(t, got[0][99], 0.0)
			testing.expect_value(t, got[0][100], 100.0)
			testing.expect_value(t, got[0][3999], 3999.0)
			testing.expect_value(t, got[0][4000], 0.0)
		}
	}

	r, rok = rpc(t, &api, h, next(&rid), core.Cmd_Quit{})
	if rok {testing.expectf(t, r == core.Reply(core.Reply_Ok{}), "QUIT: %v", r)}
	state, werr := os.process_wait(e.p, 2 * time.Second)
	if testing.expectf(t, werr == nil, "engine did not exit after QUIT: %v", werr) {
		testing.expectf(t, state.exited && state.exit_code == 0, "engine exit: %v", state)
		done = true
		os.close(e.stdin_w)
		os.close(e.stdout_r)
		os.close(e.stderr_r)
	}
	_, _, still := core.shm_attach(name)
	testing.expect(t, !still, "shm name still exists after QUIT")
	testing.expect(t, !os.exists(sock), "socket file still exists after QUIT")
	os.remove(wav)
}

@(test)
test_client_attach_missing :: proc(t: ^testing.T) {
	api, ok := client_open(t)
	if !ok {return}
	defer client_close(&api)
	name := fmt.ctprintf("/acm-missing-%d", posix.getpid())
	testing.expect(t, api.attach(name, "/tmp/acm-nonexistent.sock") == nil)
	testing.expect(t, api.attach(nil, nil) == nil)
	api.detach(nil) // safe on nil
}

// A region this test owns, with no engine behind it.
Own_Region :: struct {
	name:  string,
	base:  rawptr,
	size:  int,
	cmd:   ^core.Ring,
	reply: ^core.Ring,
	tm:    ^core.Timing,
}

own_region :: proc(t: ^testing.T, suffix: string) -> (r: Own_Region, ok: bool) {
	r.name = fmt.aprintf("/acm-c%s%d", suffix, posix.getpid())
	core.shm_remove(r.name)
	l := core.shm_layout()
	r.size = l.total_size
	b, cok := core.shm_create(r.name, r.size)
	if !testing.expect(t, cok, "shm_create failed") {
		delete(r.name)
		return
	}
	r.base = b
	core.shm_region_init(b, l, 48000, 64, 2, 0)
	cmd, reply, tm, pok := core.shm_region_parts(b, r.size)
	if !testing.expect(t, pok) {
		own_region_destroy(&r)
		return
	}
	r.cmd, r.reply, r.tm = cmd, reply, tm
	return r, true
}

own_region_destroy :: proc(r: ^Own_Region) {
	core.shm_remove(r.name)
	core.shm_detach(r.base, r.size)
	delete(r.name)
}

@(test)
test_client_recv_timeout_and_small_cap :: proc(t: ^testing.T) {
	api, ok := client_open(t)
	if !ok {return}
	defer client_close(&api)
	reg, rok := own_region(t, "r")
	if !rok {return}
	defer own_region_destroy(&reg)
	h := api.attach(strings.clone_to_cstring(reg.name, context.temp_allocator), "/tmp/acm-nonexistent.sock")
	if !testing.expect(t, h != nil, "ac_attach failed") {return}
	defer api.detach(h)

	buf: [64]u8
	start := time.tick_now()
	testing.expect_value(t, api.recv(h, raw_data(buf[:]), i32(len(buf)), 50), 0)
	el := time.tick_since(start)
	testing.expectf(t, el >= 45 * time.Millisecond && el < 400 * time.Millisecond, "timeout took %v", el)
	start = time.tick_now()
	testing.expect_value(t, api.recv(h, raw_data(buf[:]), i32(len(buf)), 0), 0) // check once
	testing.expect(t, time.tick_since(start) < 20 * time.Millisecond)

	msg: [20]u8
	for i in 0 ..< len(msg) {msg[i] = u8(i + 1)}
	testing.expect(t, core.ring_write(reg.reply, msg[:]))
	testing.expect_value(t, api.recv(h, raw_data(buf[:]), 8, 100), -20)
	testing.expect_value(t, api.recv(h, raw_data(buf[:]), 19, 0), -20) // still there
	testing.expect_value(t, api.recv(h, raw_data(buf[:]), 32, 100), 20)
	testing.expect(t, buf[0] == 1 && buf[19] == 20)
	testing.expect_value(t, api.recv(h, raw_data(buf[:]), 32, 0), 0)
}

@(test)
test_client_send_full_and_oversize :: proc(t: ^testing.T) {
	api, ok := client_open(t)
	if !ok {return}
	defer client_close(&api)
	reg, rok := own_region(t, "s")
	if !rok {return}
	defer own_region_destroy(&reg)
	// No engine behind the socket path: the wake send fails and is ignored.
	h := api.attach(strings.clone_to_cstring(reg.name, context.temp_allocator), "/tmp/acm-nonexistent.sock")
	if !testing.expect(t, h != nil, "ac_attach failed") {return}
	defer api.detach(h)

	msg := make([]u8, 1000, context.temp_allocator)
	for &b, i in msg {b = u8(i)}
	sent := 0
	for sent < 10000 {
		r := api.send(h, raw_data(msg), i32(len(msg)))
		if r == 0 {break}
		if !testing.expect_value(t, r, 1) {return}
		sent += 1
	}
	testing.expect(t, sent > 100 && sent < 10000, "ring never filled")
	testing.expect_value(t, api.send(h, raw_data(msg), i32(len(msg))), 0)
	// What went in comes out intact once the engine side drains.
	out: [1000]u8
	n, rd := core.ring_read(reg.cmd, out[:])
	testing.expect(t, rd && n == 1000 && out[999] == u8(999 % 256))
	testing.expect_value(t, api.send(h, raw_data(msg), i32(len(msg))), 1) // room again

	big := make([]u8, int(core.SHM_RING_BYTES), context.temp_allocator)
	testing.expect_value(t, api.send(h, raw_data(big), i32(len(big))), -1) // can never fit
	testing.expect_value(t, api.send(h, raw_data(big), i32(core.SHM_RING_BYTES / 2)), -1)
	testing.expect_value(t, api.send(h, raw_data(msg), 0), -1)
	testing.expect_value(t, api.send(h, raw_data(msg), -5), -1)
	testing.expect_value(t, api.send(nil, raw_data(msg), 10), -1)
	// The largest message the ring accepts is accepted when it is empty.
	for { // drain
		_, rd = core.ring_read(reg.cmd, out[:])
		if !rd {break}
	}
	max_len := int(core.SHM_RING_BYTES / 2) - 4
	testing.expect_value(t, api.send(h, raw_data(big), i32(max_len)), 1)
	testing.expect_value(t, api.send(h, raw_data(big), i32(max_len + 1)), -1)
}

@(test)
test_client_timing :: proc(t: ^testing.T) {
	api, ok := client_open(t)
	if !ok {return}
	defer client_close(&api)
	reg, rok := own_region(t, "t")
	if !rok {return}
	defer own_region_destroy(&reg)
	h := api.attach(strings.clone_to_cstring(reg.name, context.temp_allocator), "/tmp/acm-nonexistent.sock")
	if !testing.expect(t, h != nil, "ac_attach failed") {return}
	defer api.detach(h)

	core.timing_write(reg.tm, 12345, 777, 64)
	tm: core.Timing
	testing.expect_value(t, api.timing(h, &tm), 1)
	testing.expect_value(t, tm, core.Timing{seq = 2, sample_time = 12345, host_ns = 777, output_latency = 64})
	testing.expect_value(t, api.timing(h, nil), 0)
	testing.expect_value(t, api.timing(nil, &tm), 0)

	a := api.host_now_ns()
	time.sleep(2 * time.Millisecond)
	b := api.host_now_ns()
	testing.expect(t, b > a && b - a < u64(time.Second))
}
