// Test synthdef that is valid except for one nil proc (reset); the loader must refuse it.
package bad_proc

import "engine:abi"

state_size :: proc "c" (sample_rate: f64) -> int {return 0}
shared_size :: proc "c" (sample_rate: f64) -> int {return 0}
load :: proc "c" (shared: rawptr, env: ^abi.Load_Env) {}
prepare :: proc "c" (state: rawptr, shared: rawptr) {}
start :: proc "c" (state: rawptr, shared: rawptr, args: ^abi.Start_Args) {}
process :: proc "c" (state: rawptr, shared: rawptr, ctx: ^abi.Process_Ctx) {}

desc := abi.Synth_Desc {
	struct_size = size_of(abi.Synth_Desc),
	abi_version = abi.SYNTH_ABI_VERSION,
	name        = "bad_proc",
	state_size  = state_size,
	state_align = 64,
	shared_size = shared_size,
	load        = load,
	prepare     = prepare,
	start       = start,
	process     = process,
	// reset left nil
}

descs := [1]^abi.Synth_Desc{&desc}

@(export)
synth_descriptors :: proc "c" (count: ^int) -> [^]^abi.Synth_Desc {
	count^ = len(descs)
	return raw_data(descs[:])
}
