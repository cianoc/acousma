// Floating-point environment: flush-to-zero for the calling thread.
//
// arm64:  FPCR.FZ (bit 24) flushes subnormal results and inputs to zero.
// x86-64: MXCSR.FTZ (bit 15) flushes subnormal results, MXCSR.DAZ (bit 6)
//         treats subnormal inputs as zero. (The x86-64 path is compiled by CI
//         from Task 4 on; it has not been run on a machine yet.)
//
// Only these bits change; the rest of the environment (rounding mode, trap
// masks) is kept, so SBCL's masked or unmasked traps are untouched.

#include <stdint.h>

#if defined(__aarch64__)

#define ACOUSMA_FTZ_BITS (UINT64_C(1) << 24)

static inline uint64_t acousma_read_env(void) {
	uint64_t v;
	__asm__ volatile("mrs %0, fpcr" : "=r"(v));
	return v;
}
static inline void acousma_write_env(uint64_t v) {
	__asm__ volatile("msr fpcr, %0\n\tisb" : : "r"(v));
}

#elif defined(__x86_64__) || defined(_M_X64)

#include <xmmintrin.h>

#define ACOUSMA_FTZ_BITS ((UINT64_C(1) << 15) | (UINT64_C(1) << 6))

static inline uint64_t acousma_read_env(void) { return _mm_getcsr(); }
static inline void acousma_write_env(uint64_t v) { _mm_setcsr((unsigned int)v); }

#else
#error "acousma fpenv: unsupported architecture (arm64 and x86-64 only)"
#endif

// Sets flush-to-zero (and denormals-are-zero on x86-64); returns the previous
// mode for acousma_fp_restore.
uint64_t acousma_fp_enable_ftz(void) {
	uint64_t old = acousma_read_env();
	if ((old & ACOUSMA_FTZ_BITS) != ACOUSMA_FTZ_BITS) acousma_write_env(old | ACOUSMA_FTZ_BITS);
	return old;
}

// Clears flush-to-zero (and denormals-are-zero on x86-64); returns the previous
// mode for acousma_fp_restore. Everything else in the environment is kept.
uint64_t acousma_fp_disable_ftz(void) {
	uint64_t old = acousma_read_env();
	if ((old & ACOUSMA_FTZ_BITS) != 0) acousma_write_env(old & ~ACOUSMA_FTZ_BITS);
	return old;
}

// Restores a mode returned by acousma_fp_enable_ftz.
void acousma_fp_restore(uint64_t old) {
	if (acousma_read_env() != old) acousma_write_env(old);
}

// 1 if the calling thread flushes subnormals to zero (all of the mode's bits set).
int acousma_fp_ftz_enabled(void) {
	return (acousma_read_env() & ACOUSMA_FTZ_BITS) == ACOUSMA_FTZ_BITS;
}
