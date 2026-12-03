// Test synthdef declaring a struct_size too small for the engine's descriptor
// (it holds struct_size and abi_version only). The rest of the struct is present in memory.
package bad_size

import "engine:abi"

desc := abi.Synth_Desc {
	struct_size = 16,
	abi_version = abi.SYNTH_ABI_VERSION,
	name        = "bad_size",
}

descs := [1]^abi.Synth_Desc{&desc}

@(export)
synth_descriptors :: proc "c" (count: ^int) -> [^]^abi.Synth_Desc {
	count^ = len(descs)
	return raw_data(descs[:])
}
