/* Reference values for white-noise (lisp/measure/signals.lisp).
 *
 * splitmix64 and xoshiro256** are David Blackman's and Sebastiano Vigna's
 * public-domain (CC0) reference implementations (https://prng.di.unimi.it/),
 * transcribed here. main() seeds the four state words from splitmix64(seed 1),
 * maps each output with (u >> 11) * 2^-53 * 2 - 1, and prints the first three.
 *
 * Regenerate:  cc -O1 -o "$TMPDIR/xoshiro-ref" tools/xoshiro-ref.c && "$TMPDIR/xoshiro-ref"
 */
#include <stdint.h>
#include <stdio.h>

static uint64_t sm_x; /* the state of the generator */

static uint64_t splitmix64_next(void) {
	uint64_t z = (sm_x += 0x9e3779b97f4a7c15);
	z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9;
	z = (z ^ (z >> 27)) * 0x94d049bb133111eb;
	return z ^ (z >> 31);
}

static uint64_t s[4];

static inline uint64_t rotl(const uint64_t x, int k) {
	return (x << k) | (x >> (64 - k));
}

static uint64_t next(void) {
	const uint64_t result = rotl(s[1] * 5, 7) * 9;
	const uint64_t t = s[1] << 17;
	s[2] ^= s[0];
	s[3] ^= s[1];
	s[1] ^= s[2];
	s[0] ^= s[3];
	s[2] ^= t;
	s[3] = rotl(s[3], 45);
	return result;
}

int main(void) {
	sm_x = 1;
	for (int i = 0; i < 4; i++) s[i] = splitmix64_next();
	for (int i = 0; i < 3; i++) {
		uint64_t u = next();
		double v = (double)(u >> 11) * (1.0 / 9007199254740992.0) * 2.0 - 1.0;
		printf("%.17g\n", v);
	}
	return 0;
}
