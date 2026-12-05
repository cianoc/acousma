package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:time"
import "engine:abi"
import "engine:core"
import "engine:fpenv"

SMALLEST_NORMAL :: 2.2250738585072014e-308

// The smallest normal double times 0.25, read through a pointer so the
// multiply happens at run time.
@(private = "file")
quarter_of :: proc "contextless" (p: ^f64) -> f64 {return p^ * 0.25}

@(test)
test_ftz_flushes :: proc(t: ^testing.T) {
	x := f64(SMALLEST_NORMAL)
	testing.expect(t, !fpenv.ftz_enabled(), "FTZ is off on a fresh test thread")
	before := quarter_of(&x)
	testing.expect_value(t, transmute(u64)before, u64(1) << 50) // 2^-1024, subnormal

	old := fpenv.enable_ftz()
	testing.expect(t, fpenv.ftz_enabled())
	flushed := quarter_of(&x)
	testing.expect_value(t, transmute(u64)flushed, u64(0)) // +0 exactly
	fpenv.restore(old)

	testing.expect(t, !fpenv.ftz_enabled(), "restore returns to the previous mode")
	after := quarter_of(&x)
	testing.expect_value(t, transmute(u64)after, u64(1) << 50)
}

@(test)
test_engine_threads_ftz :: proc(t: ^testing.T) {
	cwd, cerr := os.get_working_directory(context.temp_allocator)
	if !testing.expect(t, cerr == nil, "no working directory") {return}
	when ODIN_OS == .Darwin {
		probe_path := fmt.tprintf("%s/build/fixtures/fp_probe.dylib", cwd)
	} else {
		probe_path := fmt.tprintf("%s/build/fixtures/fp_probe.so", cwd)
	}
	if !testing.expectf(t, os.exists(probe_path), "fixture %s missing (run `make fixtures`)", probe_path) {return}
	wav := fmt.tprintf("%s/build/fp_probe.wav", cwd)
	os.remove(wav)

	// Without FTZ, in this thread: the subnormal.
	{
		lib := posix.dlopen(strings.clone_to_cstring(probe_path, context.temp_allocator), posix.RTLD_LOCAL + {.NOW})
		if !testing.expect(t, lib != nil, "dlopen fp_probe failed") {return}
		defer posix.dlclose(lib)
		sym := posix.dlsym(lib, "synth_descriptors")
		if !testing.expect(t, sym != nil) {return}
		count: int
		descs := (cast(proc "c" (count: ^int) -> [^]^abi.Synth_Desc)sym)(&count)
		d := descs[0]
		state: struct #align(64) {
			x: [8]f64,
		}
		d.prepare(&state, nil)
		out: [8]f64
		outs := [1][^]f64{raw_data(out[:])}
		ctx := abi.Process_Ctx{struct_size = size_of(abi.Process_Ctx), frames = 8, outputs = raw_data(outs[:])}
		testing.expect(t, !fpenv.ftz_enabled())
		d.process(&state, nil, &ctx)
		for v in out {testing.expect_value(t, transmute(u64)v, u64(1) << 50)}
	}

	// Through the engine executable's offline render: +0 on every sample.
	api, aok := client_open(t)
	if !aok {return}
	defer client_close(&api)

	name := fmt.tprintf("/acm-ftz-%d", posix.getpid())
	core.shm_remove(name)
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
		core.shm_remove(name)
		if sock != "" {os.remove(sock)}
		os.remove(fmt.tprintf("/tmp/acm-%d.sock", e.p.pid))
		os.remove(wav)
	}
	fields := strings.fields(read_line(e.stdout_r), context.temp_allocator)
	if !testing.expectf(t, len(fields) == 3 && fields[0] == "READY", "bad READY line %v", fields) {return}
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
	r, rok = rpc(t, &api, h, next(&rid), core.Cmd_Load_Synthdef{path = probe_path})
	if !rok {return}
	testing.expectf(t, r == core.Reply(core.Reply_Ok{}), "LOAD_SYNTHDEF: %v", r)
	r, rok = rpc(t, &api, h, next(&rid), core.Cmd_New_Node{node_id = 1, def_name = "fp_probe", time = 0})
	if !rok {return}
	testing.expectf(t, r == core.Reply(core.Reply_Ok{}), "NEW_NODE: %v", r)
	r, rok = rpc(t, &api, h, next(&rid), core.Cmd_Render{until = 640, path = wav, format = 1}, 10000)
	if !rok {return}
	testing.expectf(t, r == core.Reply(core.Reply_Ok{}), "RENDER: %v", r)

	got, _, wok := core.wav_read(wav)
	defer core.wav_free(got)
	if testing.expect(t, wok, "wav_read failed") && testing.expect(t, len(got) >= 1 && len(got[0]) == 640) {
		bad := 0
		for v, i in got[0] {
			if transmute(u64)v != 0 {
				if bad == 0 {testing.expectf(t, false, "sample %d is %v (bits %x), want +0", i, v, transmute(u64)v)}
				bad += 1
			}
		}
		testing.expectf(t, bad == 0, "%d of 640 samples are not +0", bad)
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
}
