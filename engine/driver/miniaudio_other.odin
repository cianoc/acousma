#+build !darwin
package driver

import "core:fmt"
import "engine:core"

// The miniaudio driver is built on macOS only for now. vendor:miniaudio ships
// a prebuilt library for macOS (and Windows) but not for Linux, and importing
// it without its library is a compile-time #panic, which would break
// `odin check` of the whole engine on Linux. Here the same API exists and
// miniaudio_open fails with a message. To enable it on Linux, build
// vendor/miniaudio/lib/miniaudio.a (its src/build_miniaudio.sh) and widen the
// build tag of miniaudio.odin.

Miniaudio_Driver :: struct {
	adapter:        Adapter,
	control:        ^core.Control,
	output_latency: i64,
}

miniaudio_open :: proc(d: ^Miniaudio_Driver, sample_rate: f64, block_size, channels: int, device := "") -> bool {
	fmt.eprintln("acousma-engine: driver miniaudio is not built for this platform (vendor:miniaudio has no library here)")
	return false
}

miniaudio_start :: proc(d: ^Miniaudio_Driver, c: ^core.Control) -> bool {return false}
miniaudio_stop :: proc(d: ^Miniaudio_Driver) {}
miniaudio_close :: proc(d: ^Miniaudio_Driver) {}
