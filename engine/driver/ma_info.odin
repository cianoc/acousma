package driver

import "core:c"
import "core:fmt"
import ma "vendor:miniaudio"

// Odin never reads or writes a field of miniaudio's ma_context, ma_device or
// ma_device_config: their Odin declarations (vendor:miniaudio) can disagree
// with the C library. On linux-arm64 Odin's core:sys/posix makes
// pthread_mutex_t 40 bytes where glibc uses 48, so the Odin ma_context is 1024
// bytes against C's 1056 and ma_device 3776 against 3832, with every field
// after the first mutex misplaced. Instead:
// - the context and device live in Ma_Context_Storage / Ma_Device_Storage,
//   which ma_check_storage checks against the real C sizes and alignments
//   before anything is opened;
// - every field access goes through engine/driver/ma_info.c, compiled against
//   the same miniaudio.h as the library (build/libacousma_ma_info.a, built by
//   `make`).
// The other miniaudio types Odin names (ma_device_id, ma_device_info) contain
// no pthread types and have the same sizes in Odin and C on macOS arm64 and
// Linux arm64; Odin only passes pointers to them, and indexes device lists
// in C (ma_info_device_info_name/_id).

MA_CONTEXT_STORAGE_BYTES :: 4096 // C: 688 on macOS arm64, 1056 on Linux arm64
MA_DEVICE_STORAGE_BYTES :: 8192 // C: 3944 on macOS arm64, 3832 on Linux arm64
MA_STORAGE_ALIGN :: 16

Ma_Context_Storage :: struct #align(MA_STORAGE_ALIGN) {
	bytes: [MA_CONTEXT_STORAGE_BYTES]u8,
}

Ma_Device_Storage :: struct #align(MA_STORAGE_ALIGN) {
	bytes: [MA_DEVICE_STORAGE_BYTES]u8,
}

// One side (playback or capture) of an opened device, read by ma_info.c.
Ma_Device_Side :: struct {
	name:                   cstring, // points into the device
	channels:               u32, // client side: what the callback sees
	internal_sample_rate:   u32,
	internal_channels:      u32,
	internal_period_frames: u32,
	internal_periods:       u32,
}

foreign import ma_info "../../build/libacousma_ma_info.a"

@(default_calling_convention = "c")
foreign ma_info {
	@(link_name = "acousma_ma_context_size")
	ma_info_context_size :: proc() -> c.size_t ---
	@(link_name = "acousma_ma_context_align")
	ma_info_context_align :: proc() -> c.size_t ---
	@(link_name = "acousma_ma_device_size")
	ma_info_device_size :: proc() -> c.size_t ---
	@(link_name = "acousma_ma_device_align")
	ma_info_device_align :: proc() -> c.size_t ---
	@(link_name = "acousma_ma_context_backend")
	ma_info_context_backend :: proc(ctx: ^ma.context_type) -> ma.backend ---
	// Opens (does not start) a device: f32, `channels` (0: the device's own),
	// noFixedSizedCallback; playback also noPreSilencedOutputBuffer and
	// clipping to [-1, 1]. id nil: the default device. See ma_info.c.
	@(link_name = "acousma_ma_device_init")
	ma_info_device_init :: proc(ctx: ^ma.context_type, type: ma.device_type, id: ^ma.device_id, channels, sample_rate, period_frames: u32, callback: ma.device_data_proc, user_data: rawptr, device: ^ma.device) -> ma.result ---
	// A plain field read: safe on the RT thread.
	@(link_name = "acousma_ma_device_user_data")
	ma_info_device_user_data :: proc(device: ^ma.device) -> rawptr ---
	@(link_name = "acousma_ma_device_set_user_data")
	ma_info_device_set_user_data :: proc(device: ^ma.device, user_data: rawptr) ---
	@(link_name = "acousma_ma_device_get_side")
	ma_info_device_get_side :: proc(device: ^ma.device, type: ma.device_type, out: ^Ma_Device_Side) ---
	@(link_name = "acousma_ma_device_info_name")
	ma_info_device_info_name :: proc(infos: [^]ma.device_info, i: u32) -> cstring ---
	@(link_name = "acousma_ma_device_info_id")
	ma_info_device_info_id :: proc(infos: [^]ma.device_info, i: u32) -> ^ma.device_id ---
}

ma_context_ptr :: proc "contextless" (s: ^Ma_Context_Storage) -> ^ma.context_type {
	return (^ma.context_type)(s)
}

ma_device_ptr :: proc "contextless" (s: ^Ma_Device_Storage) -> ^ma.device {
	return (^ma.device)(s)
}

// Whether the C ma_context and ma_device fit the storage reserved for them.
// If not, prints an error naming both sizes (prefixed with `who`) and returns
// false; nothing may be opened then.
ma_check_storage :: proc(who: string) -> bool {
	ok := true
	check :: proc(who, what: string, c_size, c_align, size, align: int) -> bool {
		if c_size <= size && c_align <= align && align % c_align == 0 {return true}
		fmt.eprintf(
			"%s: the C %s is %d bytes (alignment %d) but the engine reserves %d bytes (alignment %d) for it; not opening the audio device (raise MA_%s_STORAGE_BYTES in engine/driver/ma_info.odin)\n",
			who, what, c_size, c_align, size, align, "CONTEXT" if what == "ma_context" else "DEVICE",
		)
		return false
	}
	ok &= check(who, "ma_context", int(ma_info_context_size()), int(ma_info_context_align()), size_of(Ma_Context_Storage), align_of(Ma_Context_Storage))
	ok &= check(who, "ma_device", int(ma_info_device_size()), int(ma_info_device_align()), size_of(Ma_Device_Storage), align_of(Ma_Device_Storage))
	return ok
}
