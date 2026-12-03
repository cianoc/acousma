// Test synthdef claiming a future ABI version; the loader must refuse it.
package bad_abi

import "engine:abi"

desc := abi.Synth_Desc {
	struct_size = size_of(abi.Synth_Desc),
	abi_version = 99,
	name        = "bad_abi",
}

descs := [1]^abi.Synth_Desc{&desc}

@(export)
synth_descriptors :: proc "c" (count: ^int) -> [^]^abi.Synth_Desc {
	count^ = len(descs)
	return raw_data(descs[:])
}
