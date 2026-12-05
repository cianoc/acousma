package core

import "core:encoding/endian"
import "core:mem"
import "core:testing"

@(private = "file")
VEC_HELLO := [?]u8{
	0x14, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x01, 0x00, 0x00, 0x00,
}

@(private = "file")
VEC_FREE_NODE := [?]u8{
	0x28, 0x00, 0x00, 0x00, 0x05, 0x00, 0x00, 0x00, 0x07, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0xa0, 0x0f, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
}

@(private = "file")
VEC_NEW_NODE := [?]u8{
	0x3f, 0x00, 0x00, 0x00, 0x03, 0x00, 0x00, 0x00, 0x09, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x09, 0x00, 0x74, 0x65, 0x73, 0x74, 0x2d, 0x74,
	0x6f, 0x6e, 0x65, 0x64, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x00, 0xe0, 0x3f, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80, 0x6b, 0x40,
}

@(test)
test_decode_hello :: proc(t: ^testing.T) {
	rid, c, ok := decode_command(VEC_HELLO[:])
	testing.expect(t, ok)
	testing.expect_value(t, rid, 1)
	h, is_hello := c.(Cmd_Hello)
	testing.expect(t, is_hello)
	testing.expect_value(t, h.protocol_version, 1)
}

@(test)
test_decode_free_node :: proc(t: ^testing.T) {
	rid, c, ok := decode_command(VEC_FREE_NODE[:])
	testing.expect(t, ok)
	testing.expect_value(t, rid, 7)
	f, is_free := c.(Cmd_Free_Node)
	testing.expect(t, is_free)
	testing.expect_value(t, f.node_id, 0x0001000000000002)
	testing.expect_value(t, f.time, 4000)
	testing.expect_value(t, f.frac, 0.0)
}

@(test)
test_decode_new_node :: proc(t: ^testing.T) {
	rid, c, ok := decode_command(VEC_NEW_NODE[:])
	testing.expect(t, ok)
	testing.expect_value(t, rid, 9)
	n, is_new := c.(Cmd_New_Node)
	testing.expect(t, is_new)
	testing.expect_value(t, n.node_id, 0x0001000000000001)
	testing.expect_value(t, n.def_name, "test-tone")
	testing.expect_value(t, n.time, 100)
	testing.expect_value(t, n.frac, 0.5)
	testing.expect_value(t, n.count, 1)
	idx, val := new_node_param(n, 0)
	testing.expect_value(t, idx, 0)
	testing.expect_value(t, val, 220.0)
}

@(test)
test_decode_rejects_truncated :: proc(t: ^testing.T) {
	vecs := [3][]u8{VEC_HELLO[:], VEC_FREE_NODE[:], VEC_NEW_NODE[:]}
	for v in vecs {
		_, _, ok := decode_command(v[:len(v) - 1])
		testing.expect(t, !ok)
		// Every shorter prefix is also rejected.
		for n in 0 ..< len(v) {
			_, _, ok2 := decode_command(v[:n])
			testing.expect(t, !ok2)
		}
	}
}

@(test)
test_decode_rejects_malformed :: proc(t: ^testing.T) {
	// Extra trailing byte with unchanged size field.
	extra: [len(VEC_HELLO) + 1]u8
	copy(extra[:], VEC_HELLO[:])
	_, _, ok := decode_command(extra[:])
	testing.expect(t, !ok)

	// Unknown type.
	bad := VEC_HELLO
	bad[4] = 0x63
	_, _, ok = decode_command(bad[:])
	testing.expect(t, !ok)

	// Reply type is not a command, and vice versa.
	bad[4] = 100
	_, _, ok = decode_command(bad[:])
	testing.expect(t, !ok)

	// NEW_NODE whose count claims more pairs than present.
	nn := VEC_NEW_NODE
	nn[len(VEC_NEW_NODE) - 10 - 2] = 2
	_, _, ok = decode_command(nn[:])
	testing.expect(t, !ok)

	// NEW_NODE string length running off the end.
	nn = VEC_NEW_NODE
	nn[24] = 0xff
	_, _, ok = decode_command(nn[:])
	testing.expect(t, !ok)

	// Size below header size.
	small: [8]u8
	small[0] = 8
	_, _, ok = decode_command(small[:])
	testing.expect(t, !ok)

	// RENDER format must be 0 or 1.
	buf: [64]u8
	n := encode_command(buf[:], 1, Cmd_Render{until = 10, path = "a.wav", format = 1})
	testing.expect(t, n > 0)
	_, _, ok = decode_command(buf[:n])
	testing.expect(t, ok)
	buf[n - 1] = 2
	_, _, ok = decode_command(buf[:n])
	testing.expect(t, !ok)
}

@(test)
test_encode_command_matches_vectors :: proc(t: ^testing.T) {
	buf: [128]u8
	vecs := [3][]u8{VEC_HELLO[:], VEC_FREE_NODE[:], VEC_NEW_NODE[:]}
	for v in vecs {
		rid, c, ok := decode_command(v)
		testing.expect(t, ok)
		n := encode_command(buf[:], rid, c)
		testing.expect_value(t, n, len(v))
		testing.expect(t, string(buf[:n]) == string(v))
	}
}

@(test)
test_encode_error_roundtrip :: proc(t: ^testing.T) {
	buf: [64]u8
	n := encode_reply(buf[:], 5, Reply_Error{kind = .unknown_node, node_id = 3, message = "no such node"})
	testing.expect_value(t, n, 16 + 2 + 8 + 2 + 12)
	testing.expect_value(t, int(buf[0]), n)
	testing.expect_value(t, int(buf[4]), MSG_ERROR)
	rid, r, ok := decode_reply(buf[:n])
	testing.expect(t, ok)
	testing.expect_value(t, rid, 5)
	e, is_err := r.(Reply_Error)
	testing.expect(t, is_err)
	testing.expect_value(t, e.kind, Error_Kind.unknown_node)
	testing.expect_value(t, u16(e.kind), 5)
	testing.expect_value(t, e.node_id, 3)
	testing.expect_value(t, e.message, "no such node")
}

@(test)
test_roundtrip_all :: proc(t: ^testing.T) {
	buf: [256]u8

	params: [20]u8
	put_new_node_param(params[:], 0, 0, 220.0)
	put_new_node_param(params[:], 1, 7, -1.5)

	cmds := [?]Command{
		Cmd_Hello{protocol_version = 1},
		Cmd_Load_Synthdef{count = 1, entries_raw = []u8{0, 0, 0, 0, 0, 0}},
		Cmd_New_Node{node_id = 0x0002000000000005, def_name = "x", time = -1, frac = 0.25, count = 2, params_raw = params[:]},
		Cmd_New_Node{node_id = 1, def_name = "", time = 0, frac = 0, count = 0, params_raw = nil},
		Cmd_Set_Param{node_id = 9, time = 123456789, frac = 0.75, index = 3, value = 1e9},
		Cmd_Free_Node{node_id = 9, time = -1, frac = 0},
		Cmd_Render{until = 48000, path = "out.wav", format = 0},
		Cmd_Render{until = 1, path = "", format = 1},
		Cmd_Quit{},
	}
	for c, i in cmds {
		rid := u64(1000 + i)
		n := encode_command(buf[:], rid, c)
		testing.expect(t, n >= HEADER_SIZE)
		rid2, c2, ok := decode_command(buf[:n])
		testing.expect(t, ok)
		testing.expect_value(t, rid2, rid)
		// Compare by re-encoding (slices differ in address, bytes must match).
		buf2: [256]u8
		n2 := encode_command(buf2[:], rid2, c2)
		testing.expect_value(t, n2, n)
		testing.expect(t, string(buf2[:n2]) == string(buf[:n]))
		testing.expect_value(t, type_of(c) == type_of(c2), true)
	}
	// Spot-check field fidelity on the two-param NEW_NODE.
	{
		n := encode_command(buf[:], 1, cmds[2])
		_, c2, _ := decode_command(buf[:n])
		nn := c2.(Cmd_New_Node)
		testing.expect_value(t, nn.def_name, "x")
		testing.expect_value(t, nn.time, -1)
		i1, v1 := new_node_param(nn, 1)
		testing.expect_value(t, i1, 7)
		testing.expect_value(t, v1, -1.5)
	}

	replies := [?]Reply{
		Reply_Ok{},
		Reply_Hello_Ok{client_id = 3, protocol_version = 1, sample_rate = 48000, block_size = 64, num_outputs = 2, output_latency = 128},
		Reply_Error{kind = .bad_message, node_id = 0, message = ""},
		Reply_Error{kind = .io_error, node_id = 42, message = "disk full"},
		Reply_Error{kind = .invalid_argument, node_id = 0, message = "entry 0"},
		Reply_Late{node_id = 7, late_by = 96},
	}
	for r, i in replies {
		rid := u64(50 + i)
		n := encode_reply(buf[:], rid, r)
		testing.expect(t, n >= HEADER_SIZE)
		rid2, r2, ok := decode_reply(buf[:n])
		testing.expect(t, ok)
		want := rid
		if _, is_late := r.(Reply_Late); is_late {
			want = 0
		}
		testing.expect_value(t, rid2, want)
		testing.expect(t, r == r2 || reply_bytes_equal(r, r2))
	}
}

// Replies containing strings compare by value of the string contents,
// which `==` on a union already does; this is a fallback for clarity.
@(private = "file")
reply_bytes_equal :: proc(a, b: Reply) -> bool {
	ea, ok_a := a.(Reply_Error)
	eb, ok_b := b.(Reply_Error)
	if ok_a && ok_b {
		return ea.kind == eb.kind && ea.node_id == eb.node_id && ea.message == eb.message
	}
	return false
}

@(test)
test_encode_too_small :: proc(t: ^testing.T) {
	params: [10]u8
	put_new_node_param(params[:], 0, 0, 220.0)
	cmds := [?]Command{
		Cmd_Hello{protocol_version = 1},
		Cmd_Load_Synthdef{count = 1, entries_raw = []u8{0, 0, 0, 0, 0, 0}},
		Cmd_New_Node{node_id = 1, def_name = "test-tone", time = 1, frac = 0, count = 1, params_raw = params[:]},
		Cmd_Set_Param{node_id = 1, time = 1, frac = 0, index = 0, value = 1},
		Cmd_Free_Node{node_id = 1},
		Cmd_Render{until = 1, path = "p", format = 0},
		Cmd_Quit{},
	}
	replies := [?]Reply{
		Reply_Ok{},
		Reply_Hello_Ok{client_id = 1, protocol_version = 1},
		Reply_Error{kind = .bad_param, node_id = 2, message = "oops"},
		Reply_Late{node_id = 1, late_by = 1},
	}
	SENTINEL :: 0xAA
	for c in cmds {
		full: [128]u8
		need := encode_command(full[:], 1, c)
		testing.expect(t, need > 0)
		for small in 0 ..< need {
			buf: [128]u8
			for &b in buf do b = SENTINEL
			testing.expect_value(t, encode_command(buf[:small], 1, c), 0)
			for b in buf[small:] do testing.expect_value(t, b, SENTINEL)
		}
	}
	for r in replies {
		full: [128]u8
		need := encode_reply(full[:], 1, r)
		testing.expect(t, need > 0)
		for small in 0 ..< need {
			buf: [128]u8
			for &b in buf do b = SENTINEL
			testing.expect_value(t, encode_reply(buf[:small], 1, r), 0)
			for b in buf[small:] do testing.expect_value(t, b, SENTINEL)
		}
	}
}

@(test)
test_command_request_id :: proc(t: ^testing.T) {
	buf: [64]u8
	n := encode_command(buf[:], 0x1122334455667788, Cmd_Hello{protocol_version = 1})
	rid, ok := command_request_id(buf[:n - 1]) // malformed (truncated) but the header is readable
	testing.expect(t, ok)
	testing.expect_value(t, rid, 0x1122334455667788)
	_, ok = command_request_id(buf[:HEADER_SIZE - 1])
	testing.expect(t, !ok)
}

@(test)
test_protocol_v3_roundtrip :: proc(t: ^testing.T) {
	testing.expect_value(t, PROTOCOL_VERSION, 3)
	buf: [256]u8

	lc, made := make_load_cmd(
		{{"/cache/0b41c2/synth.dylib", "0b41c2", "test-tone"}, {"/cache/0b41c2/synth.dylib", "7e57b0", "other"}},
		context.temp_allocator,
	)
	testing.expect(t, made)
	n := encode_command(buf[:], 7, lc)
	// header 16 + count 2 + 2 * ((2 + 25) + (2 + 6) + (2 + len(name)))
	testing.expect_value(t, n, HEADER_SIZE + 2 + (27 + 8 + 11) + (27 + 8 + 7))
	rid, c, ok := decode_command(buf[:n])
	testing.expect(t, ok)
	testing.expect_value(t, rid, 7)
	l, is_load := c.(Cmd_Load_Synthdef)
	testing.expect(t, is_load)
	testing.expect_value(t, l.count, 2)
	pos := 0
	e0, ok0 := next_load_entry(l, &pos)
	testing.expect(t, ok0)
	testing.expect_value(t, e0, Load_Entry{"/cache/0b41c2/synth.dylib", "0b41c2", "test-tone"})
	e1, ok1 := next_load_entry(l, &pos)
	testing.expect(t, ok1)
	testing.expect_value(t, e1, Load_Entry{"/cache/0b41c2/synth.dylib", "7e57b0", "other"})
	testing.expect_value(t, pos, len(l.entries_raw))
	_, more := next_load_entry(l, &pos)
	testing.expect(t, !more)
	// A v2 LOAD_SYNTHDEF (path, name, no count) is malformed, and so are a zero
	// count, a count larger than the entries, and trailing bytes.
	{
		bad: [128]u8
		m := encode_command(bad[:], 7, lc)
		endian.put_u16(bad[HEADER_SIZE:HEADER_SIZE + 2], .Little, 0)
		_, _, ok_zero := decode_command(bad[:m])
		testing.expect(t, !ok_zero)
		endian.put_u16(bad[HEADER_SIZE:HEADER_SIZE + 2], .Little, 3)
		_, _, ok_many := decode_command(bad[:m])
		testing.expect(t, !ok_many)
		endian.put_u16(bad[HEADER_SIZE:HEADER_SIZE + 2], .Little, 1) // the second entry is left over
		_, _, ok_left := decode_command(bad[:m])
		testing.expect(t, !ok_left)
		testing.expect_value(t, encode_command(bad[:], 7, Cmd_Load_Synthdef{}), 0)
		_, no_entries := make_load_cmd({})
		testing.expect(t, !no_entries)
	}

	params: [10]u8
	put_new_node_param(params[:], 0, 3, 0.5)
	n = encode_command(buf[:], 8, Cmd_New_Node{node_id = 42, def_name = "test-tone", time = 100, frac = 0.25, count = 1, params_raw = params[:]})
	rid, c, ok = decode_command(buf[:n])
	testing.expect(t, ok)
	testing.expect_value(t, rid, 8)
	nn, is_new := c.(Cmd_New_Node)
	testing.expect(t, is_new)
	testing.expect_value(t, nn.node_id, 42)
	testing.expect_value(t, nn.def_name, "test-tone")
	testing.expect_value(t, nn.time, 100)
	testing.expect_value(t, nn.frac, 0.25)
	i0, v0 := new_node_param(nn, 0)
	testing.expect_value(t, i0, 3)
	testing.expect_value(t, v0, 0.5)
}

@(test)
test_hello_old_versions_refused :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	context.allocator = track_begin(&tr)
	defer track_end(t, &tr)
	h: Harness
	harness_init(&h)
	defer harness_destroy(&h)

	control_handle_command(&h.c, 1, Cmd_Hello{protocol_version = 1})
	expect_error(t, &h, 1, .protocol_version, 0)
	control_handle_command(&h.c, 2, Cmd_Hello{protocol_version = 2})
	expect_error(t, &h, 2, .protocol_version, 0)
	control_handle_command(&h.c, 3, Cmd_Hello{protocol_version = 3})
	r, ok := last_reply(t, &h, 3)
	if ok {
		hello, is_hello := r.(Reply_Hello_Ok)
		testing.expect(t, is_hello)
		testing.expect_value(t, hello.protocol_version, 3)
	}
}
