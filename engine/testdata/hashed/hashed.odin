// A synthdef library as the Lisp compiler emits it: one descriptor whose name
// is its content hash in lowercase hex. Contextless: no allocation, no printing.
package hashed

import "engine:abi"

State :: struct #align(64) {
	level: f64,
}

LEVEL_DEFAULT :: 0.5

@(rodata)
params := [1]abi.Param_Desc{{name = "level", default_value = LEVEL_DEFAULT, min = 0, max = 1}}

@(rodata)
out_ports := [1]abi.Port_Desc{{channels = 1, bus_param = -1, bus = 0, mode = abi.PORT_SUM}}

desc := abi.Synth_Desc {
	struct_size   = size_of(abi.Synth_Desc),
	abi_version   = abi.SYNTH_ABI_VERSION,
	name          = "0b41c20000000000000000000000000000000000000000000000000000000000",
	hash          = {0x0b, 0x41, 0xc2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0},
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

descs := [1]^abi.Synth_Desc{&desc}

@(export)
synth_descriptors :: proc "c" (count: ^int) -> [^]^abi.Synth_Desc {
	count^ = len(descs)
	return raw_data(descs[:])
}

state_size :: proc "c" (sample_rate: f64) -> int {return size_of(State)}
shared_size :: proc "c" (sample_rate: f64) -> int {return 0}
load :: proc "c" (shared: rawptr, env: ^abi.Load_Env) {}

prepare :: proc "c" (state: rawptr, shared: rawptr) {
	(^State)(state).level = LEVEL_DEFAULT
}

start :: proc "c" (state: rawptr, shared: rawptr, args: ^abi.Start_Args) {
	s := (^State)(state)
	s.level = LEVEL_DEFAULT
	if args == nil {return}
	for i in 0 ..< args.count {
		if args.indices[i] == 0 {s.level = args.values[i]}
	}
}

reset :: proc "c" (state: rawptr, shared: rawptr) {
	(^State)(state).level = LEVEL_DEFAULT
}

process :: proc "c" (state: rawptr, shared: rawptr, ctx: ^abi.Process_Ctx) {
	s := (^State)(state)
	out := ctx.outputs[0]
	for i in ctx.start ..< ctx.start + ctx.frames {out[i] = s.level}
}
