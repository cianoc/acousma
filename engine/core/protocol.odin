package core

import "core:encoding/endian"

// Wire protocol v2 (client <-> engine), carried over the SPSC byte rings.
//
// Everything is little-endian. A message is a packed byte stream, not a
// struct image: fields are NOT aligned (after a string the next i64 sits at
// an odd offset), so every field is read and written with unaligned-safe
// accessors and nothing is ever cast to a struct pointer.
//
// Header (16 bytes): size u32 (whole message, header included), type u16,
// flags u16 (written as 0, ignored on read), request_id u64.
//
// Strings are u16 length + UTF-8 bytes. Decoding never allocates: strings
// are slices into the message bytes, and NEW_NODE parameter pairs stay as a
// raw byte slice read through new_node_param. Decoded values therefore
// borrow the input buffer and are valid only while it is.
//
// Decoding is strict: size must equal len(bytes) exactly, every field must
// fit, and the payload must be consumed exactly. Encoders return 0 when the
// buffer is too small and never write past it.

// v2: LOAD_SYNTHDEF carries the display name to bind to the library's hash.
PROTOCOL_VERSION :: 2
HEADER_SIZE :: 16
NEW_NODE_PARAM_SIZE :: 10 // index u16 + value f64

Msg_Header :: struct {
	size:       u32,
	type:       u16,
	flags:      u16,
	request_id: u64,
}
#assert(size_of(Msg_Header) == HEADER_SIZE)

// Commands (client -> engine).
MSG_HELLO :: 1
MSG_LOAD_SYNTHDEF :: 2
MSG_NEW_NODE :: 3
MSG_SET_PARAM :: 4
MSG_FREE_NODE :: 5
MSG_RENDER :: 6
MSG_QUIT :: 7

// Replies (engine -> client).
MSG_OK :: 100
MSG_HELLO_OK :: 101
MSG_ERROR :: 102
MSG_LATE :: 103

Error_Kind :: enum u16 {
	bad_message      = 1,
	protocol_version = 2,
	load_failed      = 3,
	unknown_synthdef = 4,
	unknown_node     = 5,
	bad_param        = 6,
	not_offline      = 7,
	io_error         = 8,
}

// `time` is speaker time in samples; -1 means "as soon as possible".
Cmd_Hello :: struct {
	protocol_version: u32,
}
// Loads the library at `path` unless its hash is loaded already, then binds
// `display_name` to that hash (the latest LOAD wins). An empty display name
// binds each synthdef in the library to its own descriptor name instead.
Cmd_Load_Synthdef :: struct {
	path:         string,
	display_name: string,
}
Cmd_New_Node :: struct {
	node_id:    u64,
	def_name:   string, // a display name, resolved to the hash currently bound to it
	time:       i64,
	frac:       f64,
	count:      u16,
	params_raw: []u8, // count * NEW_NODE_PARAM_SIZE bytes; read with new_node_param
}
Cmd_Set_Param :: struct {
	node_id: u64,
	time:    i64,
	frac:    f64,
	index:   u16,
	value:   f64,
}
Cmd_Free_Node :: struct {
	node_id: u64,
	time:    i64,
	frac:    f64,
}
Cmd_Render :: struct {
	until:  i64,
	path:   string,
	format: u8, // 0 = f32, 1 = f64
}
Cmd_Quit :: struct {}

Command :: union {
	Cmd_Hello,
	Cmd_Load_Synthdef,
	Cmd_New_Node,
	Cmd_Set_Param,
	Cmd_Free_Node,
	Cmd_Render,
	Cmd_Quit,
}

Reply_Ok :: struct {}
Reply_Hello_Ok :: struct {
	client_id:        u16,
	protocol_version: u32,
	sample_rate:      f64,
	block_size:       u32,
	num_outputs:      u32,
	output_latency:   i64,
}
Reply_Error :: struct {
	kind:    Error_Kind,
	node_id: u64,
	message: string,
}
Reply_Late :: struct { // request_id is always 0
	node_id: u64,
	late_by: i64,
}

Reply :: union {
	Reply_Ok,
	Reply_Hello_Ok,
	Reply_Error,
	Reply_Late,
}

// ---------------------------------------------------------------- readers

@(private = "file")
Reader :: struct {
	b:   []u8,
	pos: int,
	ok:  bool,
}

@(private = "file")
rd_take :: proc "contextless" (r: ^Reader, n: int) -> []u8 {
	if !r.ok || n < 0 || n > len(r.b) - r.pos {
		r.ok = false
		return nil
	}
	s := r.b[r.pos:r.pos + n]
	r.pos += n
	return s
}

@(private = "file")
rd_u8 :: proc "contextless" (r: ^Reader) -> u8 {
	s := rd_take(r, 1)
	return s[0] if r.ok else 0
}

@(private = "file")
rd_u16 :: proc "contextless" (r: ^Reader) -> u16 {
	s := rd_take(r, 2)
	if !r.ok {return 0}
	v, _ := endian.get_u16(s, .Little)
	return v
}

@(private = "file")
rd_u32 :: proc "contextless" (r: ^Reader) -> u32 {
	s := rd_take(r, 4)
	if !r.ok {return 0}
	v, _ := endian.get_u32(s, .Little)
	return v
}

@(private = "file")
rd_u64 :: proc "contextless" (r: ^Reader) -> u64 {
	s := rd_take(r, 8)
	if !r.ok {return 0}
	v, _ := endian.get_u64(s, .Little)
	return v
}

@(private = "file")
rd_i64 :: proc "contextless" (r: ^Reader) -> i64 {
	return i64(rd_u64(r))
}

@(private = "file")
rd_f64 :: proc "contextless" (r: ^Reader) -> f64 {
	return transmute(f64)rd_u64(r)
}

@(private = "file")
rd_str :: proc "contextless" (r: ^Reader) -> string {
	n := int(rd_u16(r))
	s := rd_take(r, n)
	if !r.ok || n == 0 {return ""}
	return string(s)
}

// Parses and validates the header. On success `body` is the payload.
@(private = "file")
parse_header :: proc "contextless" (bytes: []u8) -> (type: u16, request_id: u64, body: []u8, ok: bool) {
	if len(bytes) < HEADER_SIZE {return}
	r := Reader{b = bytes, ok = true}
	size := rd_u32(&r)
	type = rd_u16(&r)
	_ = rd_u16(&r) // flags
	request_id = rd_u64(&r)
	if int(size) != len(bytes) {return}
	return type, request_id, bytes[HEADER_SIZE:], true
}

// ---------------------------------------------------------------- writers

@(private = "file")
Writer :: struct {
	b:   []u8,
	pos: int,
	ok:  bool,
}

@(private = "file")
wr_take :: proc "contextless" (w: ^Writer, n: int) -> []u8 {
	if !w.ok || n < 0 || n > len(w.b) - w.pos {
		w.ok = false
		return nil
	}
	s := w.b[w.pos:w.pos + n]
	w.pos += n
	return s
}

@(private = "file")
wr_u8 :: proc "contextless" (w: ^Writer, v: u8) {
	s := wr_take(w, 1)
	if w.ok {s[0] = v}
}

@(private = "file")
wr_u16 :: proc "contextless" (w: ^Writer, v: u16) {
	s := wr_take(w, 2)
	if w.ok {endian.put_u16(s, .Little, v)}
}

@(private = "file")
wr_u32 :: proc "contextless" (w: ^Writer, v: u32) {
	s := wr_take(w, 4)
	if w.ok {endian.put_u32(s, .Little, v)}
}

@(private = "file")
wr_u64 :: proc "contextless" (w: ^Writer, v: u64) {
	s := wr_take(w, 8)
	if w.ok {endian.put_u64(s, .Little, v)}
}

@(private = "file")
wr_i64 :: proc "contextless" (w: ^Writer, v: i64) {
	wr_u64(w, u64(v))
}

@(private = "file")
wr_f64 :: proc "contextless" (w: ^Writer, v: f64) {
	wr_u64(w, transmute(u64)v)
}

@(private = "file")
wr_str :: proc "contextless" (w: ^Writer, s: string) {
	if len(s) > 0xFFFF {
		w.ok = false
		return
	}
	wr_u16(w, u16(len(s)))
	d := wr_take(w, len(s))
	if w.ok {copy(d, transmute([]u8)s)}
}

@(private = "file")
wr_header :: proc "contextless" (w: ^Writer, type: u16, request_id: u64) {
	wr_u32(w, 0) // size, patched by wr_finish
	wr_u16(w, type)
	wr_u16(w, 0) // flags
	wr_u64(w, request_id)
}

// Patches the size field. Returns bytes written, or 0 if anything didn't fit.
@(private = "file")
wr_finish :: proc "contextless" (w: ^Writer) -> int {
	if !w.ok || w.pos > int(max(u32)) {return 0}
	endian.put_u32(w.b[0:4], .Little, u32(w.pos))
	return w.pos
}

// ---------------------------------------------------------------- params

// Reads parameter pair i (0 <= i < c.count) of a decoded NEW_NODE.
new_node_param :: proc "contextless" (c: Cmd_New_Node, i: int) -> (index: u16, value: f64) {
	off := i * NEW_NODE_PARAM_SIZE
	index, _ = endian.get_u16(c.params_raw[off:off + 2], .Little)
	value, _ = endian.get_f64(c.params_raw[off + 2:off + 10], .Little)
	return
}

// Writes parameter pair i into a raw buffer of at least (i+1) * 10 bytes,
// for building Cmd_New_Node.params_raw.
put_new_node_param :: proc "contextless" (raw: []u8, i: int, index: u16, value: f64) {
	off := i * NEW_NODE_PARAM_SIZE
	endian.put_u16(raw[off:off + 2], .Little, index)
	endian.put_f64(raw[off + 2:off + 10], .Little, value)
}

// ---------------------------------------------------------------- commands

// Returns (request_id, command, ok). ok is false for any malformed message.
decode_command :: proc "contextless" (bytes: []u8) -> (request_id: u64, c: Command, ok: bool) {
	type, rid, body, hok := parse_header(bytes)
	if !hok {return}
	r := Reader{b = body, ok = true}
	switch type {
	case MSG_HELLO:
		c = Cmd_Hello{protocol_version = rd_u32(&r)}
	case MSG_LOAD_SYNTHDEF:
		l: Cmd_Load_Synthdef
		l.path = rd_str(&r)
		l.display_name = rd_str(&r)
		c = l
	case MSG_NEW_NODE:
		n: Cmd_New_Node
		n.node_id = rd_u64(&r)
		n.def_name = rd_str(&r)
		n.time = rd_i64(&r)
		n.frac = rd_f64(&r)
		n.count = rd_u16(&r)
		if !r.ok {return}
		// The pairs must exactly fill the remainder.
		if len(body) - r.pos != int(n.count) * NEW_NODE_PARAM_SIZE {return}
		n.params_raw = rd_take(&r, len(body) - r.pos)
		c = n
	case MSG_SET_PARAM:
		s: Cmd_Set_Param
		s.node_id = rd_u64(&r)
		s.time = rd_i64(&r)
		s.frac = rd_f64(&r)
		s.index = rd_u16(&r)
		s.value = rd_f64(&r)
		c = s
	case MSG_FREE_NODE:
		f: Cmd_Free_Node
		f.node_id = rd_u64(&r)
		f.time = rd_i64(&r)
		f.frac = rd_f64(&r)
		c = f
	case MSG_RENDER:
		rn: Cmd_Render
		rn.until = rd_i64(&r)
		rn.path = rd_str(&r)
		rn.format = rd_u8(&r)
		if rn.format > 1 {return}
		c = rn
	case MSG_QUIT:
		c = Cmd_Quit{}
	case:
		return
	}
	if !r.ok || r.pos != len(body) {
		c = nil
		return
	}
	return rid, c, true
}

// The request id of a message whose header is at least readable (>= 16 bytes),
// whatever else is wrong with it; (0, false) otherwise. Used to address the
// ERROR bad_message reply to a malformed command.
command_request_id :: proc "contextless" (bytes: []u8) -> (request_id: u64, ok: bool) {
	if len(bytes) < HEADER_SIZE {return 0, false}
	request_id, _ = endian.get_u64(bytes[8:16], .Little)
	return request_id, true
}

// Returns bytes written, or 0 if buf is too small (or the command is invalid).
encode_command :: proc "contextless" (buf: []u8, request_id: u64, c: Command) -> int {
	w := Writer{b = buf, ok = true}
	switch v in c {
	case Cmd_Hello:
		wr_header(&w, MSG_HELLO, request_id)
		wr_u32(&w, v.protocol_version)
	case Cmd_Load_Synthdef:
		wr_header(&w, MSG_LOAD_SYNTHDEF, request_id)
		wr_str(&w, v.path)
		wr_str(&w, v.display_name)
	case Cmd_New_Node:
		if len(v.params_raw) != int(v.count) * NEW_NODE_PARAM_SIZE {return 0}
		wr_header(&w, MSG_NEW_NODE, request_id)
		wr_u64(&w, v.node_id)
		wr_str(&w, v.def_name)
		wr_i64(&w, v.time)
		wr_f64(&w, v.frac)
		wr_u16(&w, v.count)
		d := wr_take(&w, len(v.params_raw))
		if w.ok {copy(d, v.params_raw)}
	case Cmd_Set_Param:
		wr_header(&w, MSG_SET_PARAM, request_id)
		wr_u64(&w, v.node_id)
		wr_i64(&w, v.time)
		wr_f64(&w, v.frac)
		wr_u16(&w, v.index)
		wr_f64(&w, v.value)
	case Cmd_Free_Node:
		wr_header(&w, MSG_FREE_NODE, request_id)
		wr_u64(&w, v.node_id)
		wr_i64(&w, v.time)
		wr_f64(&w, v.frac)
	case Cmd_Render:
		if v.format > 1 {return 0}
		wr_header(&w, MSG_RENDER, request_id)
		wr_i64(&w, v.until)
		wr_str(&w, v.path)
		wr_u8(&w, v.format)
	case Cmd_Quit:
		wr_header(&w, MSG_QUIT, request_id)
	case:
		return 0
	}
	return wr_finish(&w)
}

// ---------------------------------------------------------------- replies

// Returns bytes written, or 0 if buf is too small (or the reply is invalid).
// Reply_Late always carries request_id 0.
encode_reply :: proc "contextless" (buf: []u8, request_id: u64, rep: Reply) -> int {
	w := Writer{b = buf, ok = true}
	switch v in rep {
	case Reply_Ok:
		wr_header(&w, MSG_OK, request_id)
	case Reply_Hello_Ok:
		wr_header(&w, MSG_HELLO_OK, request_id)
		wr_u16(&w, v.client_id)
		wr_u32(&w, v.protocol_version)
		wr_f64(&w, v.sample_rate)
		wr_u32(&w, v.block_size)
		wr_u32(&w, v.num_outputs)
		wr_i64(&w, v.output_latency)
	case Reply_Error:
		wr_header(&w, MSG_ERROR, request_id)
		wr_u16(&w, u16(v.kind))
		wr_u64(&w, v.node_id)
		wr_str(&w, v.message)
	case Reply_Late:
		wr_header(&w, MSG_LATE, 0)
		wr_u64(&w, v.node_id)
		wr_i64(&w, v.late_by)
	case:
		return 0
	}
	return wr_finish(&w)
}

// Returns (request_id, reply, ok). ok is false for any malformed message.
decode_reply :: proc "contextless" (bytes: []u8) -> (request_id: u64, rep: Reply, ok: bool) {
	type, rid, body, hok := parse_header(bytes)
	if !hok {return}
	r := Reader{b = body, ok = true}
	switch type {
	case MSG_OK:
		rep = Reply_Ok{}
	case MSG_HELLO_OK:
		h: Reply_Hello_Ok
		h.client_id = rd_u16(&r)
		h.protocol_version = rd_u32(&r)
		h.sample_rate = rd_f64(&r)
		h.block_size = rd_u32(&r)
		h.num_outputs = rd_u32(&r)
		h.output_latency = rd_i64(&r)
		rep = h
	case MSG_ERROR:
		e: Reply_Error
		kind := rd_u16(&r)
		if kind < u16(Error_Kind.bad_message) || kind > u16(Error_Kind.io_error) {return}
		e.kind = Error_Kind(kind)
		e.node_id = rd_u64(&r)
		e.message = rd_str(&r)
		rep = e
	case MSG_LATE:
		l: Reply_Late
		l.node_id = rd_u64(&r)
		l.late_by = rd_i64(&r)
		rep = l
	case:
		return
	}
	if !r.ok || r.pos != len(body) {
		rep = nil
		return
	}
	return rid, rep, true
}
