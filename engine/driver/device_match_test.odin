package driver

import "core:testing"

@(test)
test_device_match :: proc(t: ^testing.T) {
	names := []string{"MacBook Pro Speakers", "BlackHole 2ch", "BlackHole 16ch", "External Headphones", "blackhole"}
	check :: proc(t: ^testing.T, names: []string, q: string, want_i: int, want_r: Device_Match_Result, loc := #caller_location) {
		i, r := device_match(names, q)
		testing.expect_value(t, r, want_r, loc = loc)
		testing.expect_value(t, i, want_i, loc = loc)
	}
	check(t, names, "speakers", 0, .found) // unique substring, any case
	check(t, names, "SPEAKERS", 0, .found)
	check(t, names, "2ch", 1, .found)
	check(t, names, "blackhole 16", 2, .found)
	check(t, names, "BlackHole", 4, .found) // an equal name wins over substrings
	check(t, names, "Black", -1, .ambiguous) // three contain it, none equals it
	check(t, names, "Headphones", 3, .found)
	check(t, names, "AirPods", -1, .none)
	check(t, nil, "x", -1, .none)
	check(t, names, "", -1, .ambiguous) // the empty query matches everything

	two := []string{"MacBook Pro Speakers", "BlackHole 2ch"}
	check(t, two, "BlackHole", 1, .found)

	testing.expect_value(t, device_list(two), "  MacBook Pro Speakers\n  BlackHole 2ch\n")
}
