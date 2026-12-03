// Test synthdef that needs a CPU feature no host has; the loader must refuse it.
package bad_cpu

import "engine:abi"

desc := abi.Synth_Desc {
	struct_size  = size_of(abi.Synth_Desc),
	abi_version  = abi.SYNTH_ABI_VERSION,
	name         = "bad_cpu",
	cpu_features = 1 << 63,
}

descs := [1]^abi.Synth_Desc{&desc}

@(export)
synth_descriptors :: proc "c" (count: ^int) -> [^]^abi.Synth_Desc {
	count^ = len(descs)
	return raw_data(descs[:])
}
