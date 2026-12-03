package tests

import "core:sys/posix"
import "core:testing"

when ODIN_OS == .Darwin {
	FIXTURE_PATH :: "build/fixtures/fixture.dylib"
} else {
	FIXTURE_PATH :: "build/fixtures/fixture.so"
}

@(test)
test_dylib_loads_with_rtld_now :: proc(t: ^testing.T) {
	lib := posix.dlopen(FIXTURE_PATH, posix.RTLD_LOCAL + {.NOW}) // Darwin defaults to RTLD_GLOBAL, so ask for LOCAL explicitly
	testing.expect(t, lib != nil, "dlopen failed (run `make fixtures` first)")
	if lib == nil {return}
	defer posix.dlclose(lib)

	sym := posix.dlsym(lib, "synth_descriptors")
	testing.expect(t, sym != nil, "synth_descriptors not found")
	if sym == nil {return}

	describe := cast(proc "c" (count: ^int) -> rawptr)sym
	count: int
	describe(&count)
	testing.expect_value(t, count, 1)
}
