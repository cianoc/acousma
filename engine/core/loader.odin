package core

import "core:fmt"
import "core:mem"
import "core:sys/info"
import "core:sys/posix"
import "engine:abi"

// Control-thread only. Opens synthdef libraries, validates every descriptor and
// instantiates each synthdef's shared data. Never touches the audio thread.

Load_Error :: enum {
	None,
	Open_Failed,
	No_Descriptors,
	Abi_Mismatch,
	Struct_Too_Small,
	Cpu_Features_Missing,
	Missing_Proc,
}

// One per opened library. Every Loaded_Def of that library holds a reference.
// The library is never dlclose'd once loaded; unloading is not part of this plan.
Loaded_Lib :: struct {
	handle:   posix.Symbol_Table,
	refcount: int,
}

// One per synthdef in a library. Allocated with context.allocator, owned by the caller.
Loaded_Def :: struct {
	desc:     ^abi.Synth_Desc,
	lib:      rawptr, // ^Loaded_Lib
	shared:   rawptr, // desc.shared_size(sample_rate) bytes, 64-aligned, zeroed; nil when the size is 0
	refcount: int,
}

SHARED_ALIGN :: 64

// CPU feature bits (abi.CPU_*) this host can run.
host_cpu_features :: proc() -> (features: u64) {
	when ODIN_ARCH == .arm64 {
		return abi.CPU_NEON
	} else when ODIN_ARCH == .amd64 {
		f := info.cpu_features()
		if .sse42 in f {features |= abi.CPU_SSE42}
		if .avx2 in f {features |= abi.CPU_AVX2}
		if .fma in f {features |= abi.CPU_FMA}
		return
	} else {
		return 0
	}
}

// Shared-library extension for this OS, without the dot.
dylib_ext :: proc() -> string {
	when ODIN_OS == .Darwin {
		return "dylib"
	} else {
		return "so"
	}
}

// Describes descriptor `i` for messages. Reads `name` only if the declared struct covers it.
@(private = "file")
desc_label :: proc(d: ^abi.Synth_Desc, i: int) -> string {
	if uintptr(d.struct_size) >= offset_of(abi.Synth_Desc, name) + size_of(cstring) && d.name != nil {
		return fmt.tprintf("'%s'", d.name)
	}
	return fmt.tprintf("<unnamed #%d>", i)
}

// Checks one descriptor, reading only fields its declared struct_size covers.
// Order: abi_version, struct_size, cpu_features, procs. The message is allocated with context.allocator.
@(private = "file")
validate_desc :: proc(path: string, d: ^abi.Synth_Desc, i: int, host: u64) -> (Load_Error, string) {
	if d == nil {
		return .No_Descriptors, fmt.aprintf("%s: descriptor %d is null", path, i)
	}
	size := uintptr(d.struct_size) // offset 0: always readable
	if size < offset_of(abi.Synth_Desc, abi_version) + size_of(u32) {
		return .Struct_Too_Small, fmt.aprintf(
			"%s: synthdef %s: struct_size %d cannot even hold abi_version",
			path, desc_label(d, i), size,
		)
	}
	if d.abi_version != abi.SYNTH_ABI_VERSION {
		return .Abi_Mismatch, fmt.aprintf(
			"%s: synthdef %s: abi_version %d, engine supports %d",
			path, desc_label(d, i), d.abi_version, abi.SYNTH_ABI_VERSION,
		)
	}
	if size < size_of(abi.Synth_Desc) {
		return .Struct_Too_Small, fmt.aprintf(
			"%s: synthdef %s: struct_size %d, need at least %d",
			path, desc_label(d, i), size, size_of(abi.Synth_Desc),
		)
	}
	if missing := d.cpu_features & ~host; missing != 0 {
		return .Cpu_Features_Missing, fmt.aprintf(
			"%s: synthdef %s: needs CPU features 0x%x, host has 0x%x (missing 0x%x)",
			path, desc_label(d, i), d.cpu_features, host, missing,
		)
	}
	missing_proc := ""
	switch {
	case d.state_size == nil:  missing_proc = "state_size"
	case d.shared_size == nil: missing_proc = "shared_size"
	case d.load == nil:        missing_proc = "load"
	case d.prepare == nil:     missing_proc = "prepare"
	case d.start == nil:       missing_proc = "start"
	case d.process == nil:     missing_proc = "process"
	case d.reset == nil:       missing_proc = "reset"
	}
	if missing_proc != "" {
		return .Missing_Proc, fmt.aprintf("%s: synthdef %s: required proc '%s' is nil", path, desc_label(d, i), missing_proc)
	}
	return .None, ""
}

// Open `path`, validate every descriptor, then load each synthdef and append it to `out`.
// All-or-nothing: on any error nothing is appended, no `load` has been called, and the
// library is closed. The returned message names the file (and the synthdef for descriptor
// errors) and is allocated with context.allocator; the caller owns it. On success it is "".
load_library :: proc(path: string, env: ^abi.Load_Env, out: ^[dynamic]^Loaded_Def) -> (Load_Error, string) {
	// Darwin defaults to RTLD_GLOBAL; keep each synthdef library's symbols private.
	handle := posix.dlopen(fmt.ctprintf("%s", path), posix.RTLD_LOCAL + {.NOW})
	if handle == nil {
		return .Open_Failed, fmt.aprintf("%s: cannot open library: %s", path, posix.dlerror())
	}

	sym := posix.dlsym(handle, "synth_descriptors")
	if sym == nil {
		posix.dlclose(handle)
		return .No_Descriptors, fmt.aprintf("%s: no synth_descriptors symbol", path)
	}
	describe := cast(proc "c" (count: ^int) -> [^]^abi.Synth_Desc)sym
	count: int
	descs := describe(&count)
	if descs == nil || count <= 0 {
		posix.dlclose(handle)
		return .No_Descriptors, fmt.aprintf("%s: library exports no synthdefs", path)
	}

	// Validate everything before loading anything.
	host := host_cpu_features()
	for i in 0 ..< count {
		if err, msg := validate_desc(path, descs[i], i, host); err != .None {
			posix.dlclose(handle) // after formatting: names in msg were copied, descriptors live in the library
			return err, msg
		}
	}

	lib := new(Loaded_Lib)
	lib.handle = handle
	for i in 0 ..< count {
		d := descs[i]
		def := new(Loaded_Def)
		def.desc = d
		def.lib = lib
		def.refcount = 1
		if size := d.shared_size(env.sample_rate); size > 0 {
			def.shared, _ = mem.alloc(size, SHARED_ALIGN) // zeroed
		}
		d.load(def.shared, env)
		lib.refcount += 1
		append(out, def)
	}
	return .None, ""
}
