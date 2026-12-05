package driver

import "core:strings"

Device_Match_Result :: enum {
	found, // index names the device
	none, // no name contains the query
	ambiguous, // several names contain it and none equals it
}

// Picks the device for `--device <query>`: a case-insensitive match against
// `names`. A name equal to the query (ignoring case) wins; otherwise the one
// name that contains the query. Several containing names and no equal one is
// ambiguous (the caller lists them), so "BlackHole" with both "BlackHole 2ch"
// and "BlackHole 16ch" present does not silently pick one.
device_match :: proc(names: []string, query: string) -> (index: int, result: Device_Match_Result) {
	q := strings.to_lower(query, context.temp_allocator)
	index = -1
	count := 0
	for name, i in names {
		n := strings.to_lower(name, context.temp_allocator)
		if n == q {return i, .found}
		if strings.contains(n, q) {
			if count == 0 {index = i}
			count += 1
		}
	}
	switch count {
	case 0:
		return -1, .none
	case 1:
		return index, .found
	}
	return -1, .ambiguous
}

// "  name\n" for each name, for the error messages of a failed match.
device_list :: proc(names: []string, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	for n in names {
		strings.write_string(&b, "  ")
		strings.write_string(&b, n)
		strings.write_byte(&b, '\n')
	}
	return strings.to_string(b)
}
