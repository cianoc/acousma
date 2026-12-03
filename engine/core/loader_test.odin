package core

import "core:fmt"
import "core:strings"
import "core:testing"
import "engine:abi"

fixture_path :: proc(name: string) -> string {
	return fmt.tprintf("build/fixtures/%s.%s", name, dylib_ext())
}

test_env :: proc() -> abi.Load_Env {
	return {struct_size = size_of(abi.Load_Env), sample_rate = 48000, block_size = 64}
}

@(test)
test_load_fixture :: proc(t: ^testing.T) {
	env := test_env()
	out: [dynamic]^Loaded_Def
	defer delete(out)
	err, msg := load_library(fixture_path("fixture"), &env, &out)
	defer delete(msg)
	testing.expect_value(t, err, Load_Error.None)
	testing.expect_value(t, msg, "")
	testing.expect_value(t, len(out), 2)
	if len(out) == 2 {
		testing.expect_value(t, string(out[0].desc.name), "fixture_level")
		testing.expect_value(t, string(out[1].desc.name), "fixture_ramp")
		testing.expect(t, out[0].lib == out[1].lib)
		testing.expect(t, out[0].lib != nil)
	}
	if len(out) > 0 {free(out[0].lib)} // library is never closed; only the bookkeeping is freed
	for d in out {
		free(d.shared)
		free(d)
	}
}

@(test)
test_load_missing_file :: proc(t: ^testing.T) {
	env := test_env()
	out: [dynamic]^Loaded_Def
	defer delete(out)
	path := fixture_path("does_not_exist")
	err, msg := load_library(path, &env, &out)
	defer delete(msg)
	testing.expect_value(t, err, Load_Error.Open_Failed)
	testing.expect(t, strings.contains(msg, path))
	testing.expect_value(t, len(out), 0)
}

@(test)
test_load_bad_abi :: proc(t: ^testing.T) {
	env := test_env()
	out: [dynamic]^Loaded_Def
	defer delete(out)
	path := fixture_path("bad_abi")
	err, msg := load_library(path, &env, &out)
	defer delete(msg)
	testing.expect_value(t, err, Load_Error.Abi_Mismatch)
	testing.expect(t, strings.contains(msg, "99"))
	testing.expect(t, strings.contains(msg, path))
	testing.expect(t, strings.contains(msg, "bad_abi"))
	testing.expect_value(t, len(out), 0)
}

@(test)
test_load_missing_symbol :: proc(t: ^testing.T) {
	env := test_env()
	out: [dynamic]^Loaded_Def
	defer delete(out)
	path := fixture_path("no_symbol")
	err, msg := load_library(path, &env, &out)
	defer delete(msg)
	testing.expect_value(t, err, Load_Error.No_Descriptors)
	testing.expect(t, strings.contains(msg, path))
	testing.expect_value(t, len(out), 0)
}

@(test)
test_load_cpu_features :: proc(t: ^testing.T) {
	env := test_env()
	out: [dynamic]^Loaded_Def
	defer delete(out)
	path := fixture_path("bad_cpu")
	err, msg := load_library(path, &env, &out)
	defer delete(msg)
	testing.expect_value(t, err, Load_Error.Cpu_Features_Missing)
	testing.expect(t, strings.contains(msg, path))
	testing.expect(t, strings.contains(msg, "bad_cpu"))
	testing.expect_value(t, len(out), 0)
}

@(test)
test_load_struct_too_small :: proc(t: ^testing.T) {
	env := test_env()
	out: [dynamic]^Loaded_Def
	defer delete(out)
	path := fixture_path("bad_size")
	err, msg := load_library(path, &env, &out)
	defer delete(msg)
	testing.expect_value(t, err, Load_Error.Struct_Too_Small)
	testing.expect(t, strings.contains(msg, path))
	testing.expect_value(t, len(out), 0)
}

@(test)
test_load_missing_proc :: proc(t: ^testing.T) {
	env := test_env()
	out: [dynamic]^Loaded_Def
	defer delete(out)
	path := fixture_path("bad_proc")
	err, msg := load_library(path, &env, &out)
	defer delete(msg)
	testing.expect_value(t, err, Load_Error.Missing_Proc)
	testing.expect(t, strings.contains(msg, path))
	testing.expect(t, strings.contains(msg, "bad_proc"))
	testing.expect(t, strings.contains(msg, "reset"))
	testing.expect_value(t, len(out), 0)
}
