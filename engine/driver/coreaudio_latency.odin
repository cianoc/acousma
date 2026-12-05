#+build darwin
package driver

import CF "core:sys/darwin/CoreFoundation"

// CoreAudio's own account of a device's latency, in device frames, for the
// device named `device_name` (CoreAudio's kAudioObjectPropertyName, which is
// the name miniaudio reports). Odin vendors no CoreAudio bindings; the few
// HAL calls and property selectors needed are declared here.
//
// The latency on a scope is the sum of
//   kAudioDevicePropertyLatency          (the device's own latency)
//   kAudioDevicePropertySafetyOffset     (how far ahead of/behind the hardware the HAL works)
//   kAudioDevicePropertyBufferFrameSize  (this process's IO buffer)
//   kAudioStreamPropertyLatency          (of the first stream on that scope)
// queried on the output scope for playback and the input scope for capture.
// The engine's output latency D is the whole sum. The loopback probe's input
// correction is the sum without the buffer frame size, since it counts the
// buffer separately (engine/tests/loopback/loopback.odin).
// Query after the device is opened: the buffer frame size is the one the
// client (miniaudio) set. Control side only (allocates, makes system calls).

@(export, require)
foreign import coreaudio "system:CoreAudio.framework"

Audio_Object_ID :: u32
OS_Status :: i32

Audio_Object_Property_Address :: struct {
	selector: u32,
	scope:    u32,
	element:  u32,
}

@(default_calling_convention = "c")
foreign coreaudio {
	AudioObjectGetPropertyDataSize :: proc(id: Audio_Object_ID, address: ^Audio_Object_Property_Address, qualifier_size: u32, qualifier: rawptr, out_size: ^u32) -> OS_Status ---
	AudioObjectGetPropertyData :: proc(id: Audio_Object_ID, address: ^Audio_Object_Property_Address, qualifier_size: u32, qualifier: rawptr, io_size: ^u32, out_data: rawptr) -> OS_Status ---
}

@(private = "file")
fourcc :: proc "contextless" (s: string) -> u32 {
	return u32(s[0]) << 24 | u32(s[1]) << 16 | u32(s[2]) << 8 | u32(s[3])
}

@(private = "file") SYSTEM_OBJECT :: Audio_Object_ID(1) // kAudioObjectSystemObject
@(private = "file") ELEMENT_MAIN :: u32(0) // kAudioObjectPropertyElementMain

// The four parts of a scope's latency, in frames (see above).
Coreaudio_Latency :: struct {
	device:        int, // kAudioDevicePropertyLatency
	safety_offset: int, // kAudioDevicePropertySafetyOffset
	buffer_frames: int, // kAudioDevicePropertyBufferFrameSize
	stream:        int, // kAudioStreamPropertyLatency of the first stream
}

coreaudio_latency_total :: proc "contextless" (l: Coreaudio_Latency) -> int {
	return l.device + l.safety_offset + l.buffer_frames + l.stream
}

// The parts of the latency on the output (input = false) or input scope of the
// device named `device_name`. ok = false if no device of that name has streams
// on that scope, or a property cannot be read.
coreaudio_latency_parts :: proc(device_name: string, input: bool) -> (parts: Coreaudio_Latency, ok: bool) {
	scope := fourcc("inpt") if input else fourcc("outp") // kAudioObjectPropertyScopeInput/Output
	dev := find_device(device_name, scope) or_return
	parts.device = int(get_u32(dev, fourcc("ltnc"), scope) or_return) // kAudioDevicePropertyLatency
	parts.safety_offset = int(get_u32(dev, fourcc("saft"), scope) or_return) // kAudioDevicePropertySafetyOffset
	parts.buffer_frames = int(get_u32(dev, fourcc("fsiz"), scope) or_return) // kAudioDevicePropertyBufferFrameSize
	streams := get_ids(dev, fourcc("stm#"), scope) // kAudioDevicePropertyStreams
	defer delete(streams)
	if len(streams) == 0 {return}
	// kAudioStreamPropertyLatency ('ltnc') is a property of the stream, on the global scope.
	parts.stream = int(get_u32(streams[0], fourcc("ltnc"), fourcc("glob")) or_return)
	return parts, true
}

// The output latency in frames (the sum above on the output scope).
coreaudio_output_latency_frames :: proc(device_name: string) -> (frames: int, ok: bool) {
	parts := coreaudio_latency_parts(device_name, false) or_return
	return coreaudio_latency_total(parts), true
}

// The first device named `name` that has streams on `scope`.
@(private = "file")
find_device :: proc(name: string, scope: u32) -> (id: Audio_Object_ID, ok: bool) {
	devices := get_ids(SYSTEM_OBJECT, fourcc("dev#"), fourcc("glob")) // kAudioHardwarePropertyDevices
	defer delete(devices)
	for dev in devices {
		dname := device_name_of(dev) or_continue
		match := dname == name
		delete(dname)
		if !match {continue}
		streams := get_ids(dev, fourcc("stm#"), scope)
		n := len(streams)
		delete(streams)
		if n > 0 {return dev, true}
	}
	return 0, false
}

@(private = "file")
device_name_of :: proc(dev: Audio_Object_ID) -> (name: string, ok: bool) {
	addr := Audio_Object_Property_Address{fourcc("lnam"), fourcc("glob"), ELEMENT_MAIN} // kAudioObjectPropertyName
	s: CF.StringRef
	size := u32(size_of(s))
	if AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &s) != 0 || s == nil {return}
	defer CF.Release(CF.TypeRef(s))
	str := CF.StringCopyToOdinString(s)
	return str, true
}

@(private = "file")
get_u32 :: proc(id: Audio_Object_ID, selector, scope: u32) -> (v: u32, ok: bool) {
	addr := Audio_Object_Property_Address{selector, scope, ELEMENT_MAIN}
	size := u32(size_of(v))
	if AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &v) != 0 || size != size_of(v) {return}
	return v, true
}

// An array-valued property of object IDs (devices, streams); empty on failure.
@(private = "file")
get_ids :: proc(id: Audio_Object_ID, selector, scope: u32) -> []Audio_Object_ID {
	addr := Audio_Object_Property_Address{selector, scope, ELEMENT_MAIN}
	size: u32
	if AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) != 0 || size == 0 {return nil}
	ids := make([]Audio_Object_ID, int(size) / size_of(Audio_Object_ID))
	if AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw_data(ids)) != 0 {
		delete(ids)
		return nil
	}
	return ids[:int(size) / size_of(Audio_Object_ID)]
}
