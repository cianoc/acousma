/*
 * ma_info.c: the only code that touches the fields of miniaudio's ma_context,
 * ma_device and ma_device_config (engine/driver/ma_info.odin binds it).
 *
 * Why: Odin's vendor:miniaudio declares these structs in Odin, and their
 * layout depends on the platform's pthread types. On linux-arm64 (glibc)
 * Odin's core:sys/posix makes pthread_mutex_t 40 bytes where glibc uses 48,
 * so every Odin offset after the first mutex is wrong and the C library
 * writes past the Odin-sized structs. Compiled against the same miniaudio.h
 * as the library, the code here always sees the real layout. Odin only
 * reserves storage (checked against the sizes reported here) and passes
 * pointers.
 *
 * Built by `make` into build/libacousma_ma_info.a, on every platform.
 */
#include <stdalign.h>
#include <stddef.h>
#include "miniaudio.h"

size_t acousma_ma_context_size(void) { return sizeof(ma_context); }
size_t acousma_ma_context_align(void) { return alignof(ma_context); }
size_t acousma_ma_device_size(void) { return sizeof(ma_device); }
size_t acousma_ma_device_align(void) { return alignof(ma_device); }

ma_backend acousma_ma_context_backend(const ma_context *ctx) { return ctx->backend; }

/*
 * Opens (does not start) a device of `type` (ma_device_type_playback or
 * ma_device_type_capture) with f32 samples, `channels` channels (0: the
 * device's own), `sample_rate`, a period of `period_frames`, and
 * noFixedSizedCallback (the callback gets whatever frame count the backend
 * asks for). Playback also gets noPreSilencedOutputBuffer (the callback
 * writes every frame) and noClip = false (miniaudio clips to [-1, 1]).
 * `id` NULL: the default device.
 */
ma_result acousma_ma_device_init(ma_context *ctx, ma_device_type type, const ma_device_id *id,
                                 ma_uint32 channels, ma_uint32 sample_rate, ma_uint32 period_frames,
                                 ma_device_data_proc callback, void *user_data, ma_device *device) {
    ma_device_config cfg = ma_device_config_init(type);
    if (type == ma_device_type_playback) {
        cfg.playback.pDeviceID = id;
        cfg.playback.format = ma_format_f32;
        cfg.playback.channels = channels;
        cfg.noPreSilencedOutputBuffer = MA_TRUE;
        cfg.noClip = MA_FALSE;
    } else if (type == ma_device_type_capture) {
        cfg.capture.pDeviceID = id;
        cfg.capture.format = ma_format_f32;
        cfg.capture.channels = channels;
    } else {
        return MA_INVALID_ARGS;
    }
    cfg.sampleRate = sample_rate;
    cfg.periodSizeInFrames = period_frames;
    cfg.noFixedSizedCallback = MA_TRUE;
    cfg.dataCallback = callback;
    cfg.pUserData = user_data;
    return ma_device_init(ctx, &cfg, device);
}

/* Read by the data callback (the RT thread): a plain field read. */
void *acousma_ma_device_user_data(const ma_device *device) { return device->pUserData; }
/* For tests that call a data callback without opening a device. */
void acousma_ma_device_set_user_data(ma_device *device, void *user_data) { device->pUserData = user_data; }

/*
 * The opened device's side `type` (playback or capture): its name (a
 * NUL-terminated string inside the device), the client-side channel count
 * (what the callback sees), and the backend's internal sample rate, channel
 * count, period size and number of periods.
 */
typedef struct {
    const char *name;
    ma_uint32 channels;
    ma_uint32 internal_sample_rate;
    ma_uint32 internal_channels;
    ma_uint32 internal_period_frames;
    ma_uint32 internal_periods;
} acousma_ma_device_side;

void acousma_ma_device_get_side(const ma_device *device, ma_device_type type, acousma_ma_device_side *out) {
    acousma_ma_device_side s = {0};
    if (type == ma_device_type_playback) {
        s.name = device->playback.name;
        s.channels = device->playback.channels;
        s.internal_sample_rate = device->playback.internalSampleRate;
        s.internal_channels = device->playback.internalChannels;
        s.internal_period_frames = device->playback.internalPeriodSizeInFrames;
        s.internal_periods = device->playback.internalPeriods;
    } else {
        s.name = device->capture.name;
        s.channels = device->capture.channels;
        s.internal_sample_rate = device->capture.internalSampleRate;
        s.internal_channels = device->capture.internalChannels;
        s.internal_period_frames = device->capture.internalPeriodSizeInFrames;
        s.internal_periods = device->capture.internalPeriods;
    }
    *out = s;
}

/* Element i of a device list from ma_context_get_devices: its name and id. */
const char *acousma_ma_device_info_name(const ma_device_info *infos, ma_uint32 i) { return infos[i].name; }
const ma_device_id *acousma_ma_device_info_id(const ma_device_info *infos, ma_uint32 i) { return &infos[i].id; }
