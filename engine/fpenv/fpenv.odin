// Flush-to-zero for the calling thread (engine/fpenv/fpenv.c): arm64 FPCR.FZ,
// x86-64 MXCSR FTZ and DAZ. Floating-point mode is per thread, so every
// engine thread that runs synthdef code and every harness call enables it.
// Synthdefs never import this package.
package fpenv

foreign import fpenv "../../build/libacousma_fpenv.a"

@(default_calling_convention = "c")
foreign fpenv {
	// Enables flush-to-zero and returns the previous mode for `restore`.
	@(link_name = "acousma_fp_enable_ftz")
	enable_ftz :: proc() -> u64 ---

	// Clears flush-to-zero and returns the previous mode for `restore`.
	@(link_name = "acousma_fp_disable_ftz")
	disable_ftz :: proc() -> u64 ---

	// Restores a mode returned by `enable_ftz`.
	@(link_name = "acousma_fp_restore")
	restore :: proc(old: u64) ---

	@(link_name = "acousma_fp_ftz_enabled")
	_ftz_enabled :: proc() -> i32 ---
}

// Whether the calling thread flushes subnormals to zero.
ftz_enabled :: proc "c" () -> bool {
	return _ftz_enabled() != 0
}
