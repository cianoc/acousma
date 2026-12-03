package driver

import "engine:core"

// The null driver: no audio device, no clock. It renders offline as fast as the
// CPU allows and writes the result to a WAV file (RENDER). The Control it drives
// must have been created with offline = true (Control_Config), which is what
// allows RENDER; a real-time driver leaves it false and RENDER replies
// ERROR not_offline.
//
// The render loop itself lives in core (core.offline_render) because the driver
// package imports core, not the other way round; null_run is the driver-facing
// entry point main uses.
//
// Renders from the engine's current sample_time up to the absolute render sample
// `until` (until - start frames). On failure `msg` is allocated with
// context.allocator and the caller frees it; `kind` is core.Error_Kind (io_error).
null_run :: proc(c: ^core.Control, until: i64, path: string, format: core.Wav_Format) -> (kind: core.Error_Kind, msg: string, ok: bool) {
	return core.offline_render(c, until, path, format)
}
