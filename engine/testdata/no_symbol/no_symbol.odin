// Test library that exports no synth_descriptors; the loader must refuse it.
package no_symbol

@(export)
unrelated :: proc "c" () -> int {
	return 42
}
