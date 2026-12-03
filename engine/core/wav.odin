package core

import "core:fmt"
import "core:os"

// WAV (RIFF/WAVE) writer and reader for offline rendering.
//
// Format: little-endian IEEE float (format tag 3), 32 or 64 bits, any channel
// count; no WAVE_FORMAT_EXTENSIBLE. Layout of a file we write (56-byte header):
//     0  "RIFF" u32 riff_size "WAVE"
//    12  "fmt " 16  { tag 3, channels, sample_rate, byte_rate, block_align, bits }
//    36  "fact" 4   { frames per channel }   (required by the spec for non-PCM formats)
//    48  "data" u32 data_size, then interleaved samples
//
// The writer streams. wav_writer_open writes the header with zero sizes,
// wav_writer_append writes each block (one write call per block, from a small
// buffer sized to the largest block seen), and wav_writer_close patches
// riff_size, fact and data_size. Nothing is ever buffered whole. A file whose
// RIFF size would exceed u32 (4 GiB; RF64 is a later concern) is refused with
// `too_big` before the offending block is written; closing then still patches
// the header so the frames already written form a valid file.

Wav_Format :: enum u8 {
	F32,
	F64,
}

WAV_HEADER_BYTES :: 56
WAV_FACT_OFFSET :: 44
WAV_DATA_SIZE_OFFSET :: 52
// riff_size = 48 + data bytes must fit in a u32.
WAV_MAX_DATA_BYTES :: u64(max(u32)) - 48

Wav_Writer :: struct {
	file:        ^os.File,
	channels:    int,
	sample_rate: int,
	format:      Wav_Format,
	frames:      u64, // frames per channel written so far
	buf:         [dynamic]byte, // interleave buffer, reused
	os_err:      os.Error, // first I/O error (sticky)
	too_big:     bool, // an append was refused by the 4 GiB limit
}

wav_bytes_per_sample :: proc(f: Wav_Format) -> int {
	return 4 if f == .F32 else 8
}

@(private = "file")
put_u16 :: proc(b: []byte, off: int, v: u16) {
	b[off] = u8(v)
	b[off + 1] = u8(v >> 8)
}

@(private = "file")
put_u32 :: proc(b: []byte, off: int, v: u32) {
	for i in 0 ..< 4 {b[off + i] = u8(v >> uint(8 * i))}
}

// Creates (or truncates) `path` and writes the header. On error nothing stays open or allocated.
wav_writer_open :: proc(w: ^Wav_Writer, path: string, channels: int, sample_rate: int, format: Wav_Format) -> os.Error {
	w^ = {channels = channels, sample_rate = sample_rate, format = format}
	f, err := os.create(path)
	if err != nil {return err}
	w.file = f
	bps := wav_bytes_per_sample(format)
	h: [WAV_HEADER_BYTES]byte
	copy(h[0:], "RIFF")
	copy(h[8:], "WAVEfmt ")
	put_u32(h[:], 16, 16)
	put_u16(h[:], 20, 3)
	put_u16(h[:], 22, u16(channels))
	put_u32(h[:], 24, u32(sample_rate))
	put_u32(h[:], 28, u32(sample_rate * channels * bps))
	put_u16(h[:], 32, u16(channels * bps))
	put_u16(h[:], 34, u16(bps * 8))
	copy(h[36:], "fact")
	put_u32(h[:], 40, 4)
	copy(h[48:], "data")
	// riff_size, fact frames and data_size stay 0 until close.
	if _, err = os.write(f, h[:]); err != nil {
		w.os_err = err
		os.close(f)
		w.file = nil
		return err
	}
	return nil
}

// Appends `frames` frames starting at `offset` of each planar channel (len(planar) must be
// w.channels). False on an I/O error or when the 4 GiB limit would be passed (see w.os_err, w.too_big).
wav_writer_append :: proc(w: ^Wav_Writer, planar: [][]f64, offset, frames: int) -> bool {
	if w.os_err != nil || w.too_big {return false}
	if frames <= 0 {return true}
	bps := wav_bytes_per_sample(w.format)
	nbytes := frames * w.channels * bps
	if (w.frames * u64(w.channels * bps)) + u64(nbytes) > WAV_MAX_DATA_BYTES {
		w.too_big = true
		return false
	}
	if len(w.buf) < nbytes {resize(&w.buf, nbytes)}
	out := w.buf[:nbytes]
	switch w.format {
	case .F32:
		s := ([^]f32)(raw_data(out))
		for i in 0 ..< frames {
			for c in 0 ..< w.channels {
				s[i * w.channels + c] = f32(planar[c][offset + i])
			}
		}
	case .F64:
		s := ([^]f64)(raw_data(out))
		for i in 0 ..< frames {
			for c in 0 ..< w.channels {
				s[i * w.channels + c] = planar[c][offset + i]
			}
		}
	}
	// (Host is little-endian: x86-64 and arm64 are the only targets.)
	if _, err := os.write(w.file, out); err != nil {
		w.os_err = err
		return false
	}
	w.frames += u64(frames)
	return true
}

// Patches the sizes into the header and closes the file. Returns the first error seen
// (including an earlier append error). Always releases the file and the buffer.
wav_writer_close :: proc(w: ^Wav_Writer) -> os.Error {
	err := w.os_err
	if w.file != nil {
		data := w.frames * u64(w.channels * wav_bytes_per_sample(w.format))
		tmp: [4]byte
		put_u32(tmp[:], 0, u32(48 + data))
		if _, e := os.write_at(w.file, tmp[:], 4); e != nil && err == nil {err = e}
		put_u32(tmp[:], 0, u32(w.frames))
		if _, e := os.write_at(w.file, tmp[:], WAV_FACT_OFFSET); e != nil && err == nil {err = e}
		put_u32(tmp[:], 0, u32(data))
		if _, e := os.write_at(w.file, tmp[:], WAV_DATA_SIZE_OFFSET); e != nil && err == nil {err = e}
		if e := os.close(w.file); e != nil && err == nil {err = e}
		w.file = nil
	}
	delete(w.buf)
	w.buf = nil
	return err
}

// Describes a writer failure for messages ("" if none). Allocated with context.allocator.
wav_writer_error_string :: proc(w: ^Wav_Writer) -> string {
	if w.too_big {return fmt.aprintf("exceeds WAV 4 GiB limit; RF64 later")}
	if w.os_err != nil {return fmt.aprintf("%s", os.error_string(w.os_err))}
	return ""
}

// Writes a whole planar buffer (all channels the same length) in one go, streaming in chunks.
wav_write :: proc(path: string, channels: [][]f64, sample_rate: int, format: Wav_Format) -> bool {
	if len(channels) == 0 {return false}
	n := len(channels[0])
	for c in channels {if len(c) != n {return false}}
	w: Wav_Writer
	if wav_writer_open(&w, path, len(channels), sample_rate, format) != nil {return false}
	CHUNK :: 4096
	for off := 0; off < n; off += CHUNK {
		if !wav_writer_append(&w, channels, off, min(CHUNK, n - off)) {break}
	}
	return wav_writer_close(&w) == nil
}

@(private = "file")
get_u16 :: proc(b: []byte, off: int) -> int {
	return int(b[off]) | int(b[off + 1]) << 8
}

@(private = "file")
get_u32 :: proc(b: []byte, off: int) -> u64 {
	return u64(b[off]) | u64(b[off + 1]) << 8 | u64(b[off + 2]) << 16 | u64(b[off + 3]) << 24
}

// Reads a float WAV (format tag 3, 32 or 64 bit) into planar f64 channels. Unknown chunks
// are skipped. For tests: it reads the whole file and allocates with context.allocator.
// The caller frees the result with wav_free. On failure returns nil, 0, false and allocates nothing.
wav_read :: proc(path: string) -> (channels: [][]f64, sample_rate: int, ok: bool) {
	b, err := os.read_entire_file(path, context.allocator)
	if err != nil {return}
	defer delete(b)
	if len(b) < 12 || string(b[0:4]) != "RIFF" || string(b[8:12]) != "WAVE" {return}
	nch, bits, sr: int
	have_fmt := false
	pos := 12
	for pos + 8 <= len(b) {
		id := string(b[pos:][:4])
		size := get_u32(b, pos + 4)
		body := pos + 8
		if u64(body) + size > u64(len(b)) {return} // truncated chunk
		switch id {
		case "fmt ":
			if size < 16 {return}
			if get_u16(b, body) != 3 {return}
			nch = get_u16(b, body + 2)
			sr = int(get_u32(b, body + 4))
			bits = get_u16(b, body + 14)
			have_fmt = true
		case "data":
			if !have_fmt || nch < 1 || (bits != 32 && bits != 64) {return}
			bps := bits / 8
			frames := int(size) / (nch * bps)
			channels = make([][]f64, nch)
			for c in 0 ..< nch {channels[c] = make([]f64, frames)}
			d := b[body:]
			for i in 0 ..< frames {
				for c in 0 ..< nch {
					o := (i * nch + c) * bps
					if bps == 4 {
						v := u32(get_u32(d, o))
						channels[c][i] = f64(transmute(f32)v)
					} else {
						v := get_u32(d, o) | get_u32(d, o + 4) << 32
						channels[c][i] = transmute(f64)v
					}
				}
			}
			return channels, sr, true
		}
		pos = body + int(size) + int(size & 1) // chunks are word-aligned
	}
	return
}

wav_free :: proc(channels: [][]f64) {
	for c in channels {delete(c)}
	delete(channels)
}
