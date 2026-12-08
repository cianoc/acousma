// Floating-point environment probe. Contextless: no allocation, nothing touching `context`.
// fp_probe outputs its parameter times 0.25 every sample. The default is the smallest
// normal double, so the product is subnormal unless the thread flushes to zero.
package fp_probe

import "base:intrinsics"
import "engine:abi"

Probe_State :: struct #align(64) {
	x: f64, // read back from memory each block, so the multiply is never folded
}

PROBE_DEFAULT :: 2.2250738585072014e-308 // the smallest normal double

@(rodata)
params := [1]abi.Param_Desc{{name = "x", default_value = PROBE_DEFAULT, min = 0, max = 1}}

@(rodata)
out_ports := [1]abi.Port_Desc{{channels = 1, bus_param = -1, bus = 0, mode = abi.PORT_SUM}}

probe_desc := abi.Synth_Desc {
	struct_size   = size_of(abi.Synth_Desc),
	abi_version   = abi.SYNTH_ABI_VERSION,
	name          = "fp_probe",
	state_size    = state_size,
	state_align   = 64,
	num_params    = 1,
	params        = raw_data(params[:]),
	num_out       = 1,
	num_out_ports = 1,
	out_ports     = raw_data(out_ports[:]),
	shared_size   = shared_size,
	load          = load,
	prepare       = prepare,
	start         = start,
	process       = process,
	reset         = reset,
}

// A replacing port: the mix step copies the sample without arithmetic, so a
// subnormal computed in `load` or `prepare` reaches the output unflushed.
@(rodata)
replace_ports := [1]abi.Port_Desc{{channels = 1, bus_param = -1, bus = 0, mode = abi.PORT_REPLACE}}

// fp_probe_load and fp_probe_prepare compute the subnormal 2^-1024 in `load`
// (into shared memory) and in `prepare` (into state), and output it: +0 when
// those calls run with flush-to-zero, the subnormal when they do not.
load_desc := probe_desc
prepare_desc := probe_desc

descs := [3]^abi.Synth_Desc{&probe_desc, &load_desc, &prepare_desc}

@(init)
init_descs :: proc "contextless" () {
	load_desc.name = "fp_probe_load"
	load_desc.num_params = 0
	load_desc.out_ports = raw_data(replace_ports[:])
	load_desc.shared_size = load_shared_size
	load_desc.load = load_underflow
	load_desc.prepare = noop_prepare
	load_desc.start = noop_start
	load_desc.process = load_process
	prepare_desc.name = "fp_probe_prepare"
	prepare_desc.num_params = 0
	prepare_desc.out_ports = raw_data(replace_ports[:])
	prepare_desc.prepare = prepare_underflow
	prepare_desc.start = noop_start
	prepare_desc.process = prepare_process
}

// The seed is read with a volatile load, so the product is computed at run time.
seed := f64(PROBE_DEFAULT)

load_shared_size :: proc "c" (sample_rate: f64) -> int {return size_of(f64)}
load_underflow :: proc "c" (shared: rawptr, env: ^abi.Load_Env) {
	(^f64)(shared)^ = intrinsics.volatile_load(&seed) * 0.25
}
load_process :: proc "c" (state: rawptr, shared: rawptr, ctx: ^abi.Process_Ctx) {
	for i in ctx.start ..< ctx.start + ctx.frames {ctx.outputs[0][i] = (^f64)(shared)^}
}
prepare_underflow :: proc "c" (state: rawptr, shared: rawptr) {
	(^Probe_State)(state).x = intrinsics.volatile_load(&seed) * 0.25
}
prepare_process :: proc "c" (state: rawptr, shared: rawptr, ctx: ^abi.Process_Ctx) {
	for i in ctx.start ..< ctx.start + ctx.frames {ctx.outputs[0][i] = (^Probe_State)(state).x}
}
noop_prepare :: proc "c" (state: rawptr, shared: rawptr) {}
noop_start :: proc "c" (state: rawptr, shared: rawptr, args: ^abi.Start_Args) {}

@(export)
synth_descriptors :: proc "c" (count: ^int) -> [^]^abi.Synth_Desc {
	count^ = len(descs)
	return raw_data(descs[:])
}

state_size :: proc "c" (sample_rate: f64) -> int {return size_of(Probe_State)}
shared_size :: proc "c" (sample_rate: f64) -> int {return 0}
load :: proc "c" (shared: rawptr, env: ^abi.Load_Env) {}

prepare :: proc "c" (state: rawptr, shared: rawptr) {
	(^Probe_State)(state).x = PROBE_DEFAULT
}

start :: proc "c" (state: rawptr, shared: rawptr, args: ^abi.Start_Args) {
	s := (^Probe_State)(state)
	s.x = PROBE_DEFAULT
	if args == nil {return}
	for i in 0 ..< args.count {
		if args.indices[i] == 0 {s.x = args.values[i]}
	}
}

reset :: proc "c" (state: rawptr, shared: rawptr) {
	(^Probe_State)(state).x = PROBE_DEFAULT
}

process :: proc "c" (state: rawptr, shared: rawptr, ctx: ^abi.Process_Ctx) {
	x := (^Probe_State)(state).x
	out := ctx.outputs[0]
	for i in ctx.start ..< ctx.start + ctx.frames {
		out[i] = x * 0.25
	}
}
