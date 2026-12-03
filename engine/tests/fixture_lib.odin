package tests

import "core:sys/posix"
import "engine:abi"

when ODIN_OS == .Darwin {
	FIXTURE_PATH :: "build/fixtures/fixture.dylib"
} else {
	FIXTURE_PATH :: "build/fixtures/fixture.so"
}

// Open the fixture library and return its descriptors.
open_fixture :: proc() -> (lib: posix.Symbol_Table, descs: []^abi.Synth_Desc, ok: bool) {
	lib = posix.dlopen(FIXTURE_PATH, posix.RTLD_LOCAL + {.NOW}) // Darwin defaults to RTLD_GLOBAL
	if lib == nil {return}
	sym := posix.dlsym(lib, "synth_descriptors")
	if sym == nil {
		posix.dlclose(lib)
		return
	}
	describe := cast(proc "c" (count: ^int) -> [^]^abi.Synth_Desc)sym
	count: int
	p := describe(&count)
	return lib, p[:count], true
}

find_desc :: proc(descs: []^abi.Synth_Desc, name: string) -> ^abi.Synth_Desc {
	for d in descs {
		if string(d.name) == name {return d}
	}
	return nil
}
