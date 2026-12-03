package tests

import "core:testing"
import "engine:abi"

@(test)
test_event_header_is_24_bytes :: proc(t: ^testing.T) {
	testing.expect_value(t, size_of(abi.Event_Header), 24)
}

@(test)
test_struct_size_first :: proc(t: ^testing.T) {
	testing.expect_value(t, offset_of(abi.Synth_Desc, struct_size), 0)
	testing.expect_value(t, offset_of(abi.Process_Ctx, struct_size), 0)
	testing.expect_value(t, offset_of(abi.Engine_Services, struct_size), 0)
}

@(test)
test_event_header_layout :: proc(t: ^testing.T) {
	testing.expect_value(t, offset_of(abi.Event_Header, size), 0)
	testing.expect_value(t, offset_of(abi.Event_Header, type), 2)
	testing.expect_value(t, offset_of(abi.Event_Header, flags), 4)
	testing.expect_value(t, offset_of(abi.Event_Header, port), 6)
	testing.expect_value(t, offset_of(abi.Event_Header, offset), 8)
	testing.expect_value(t, offset_of(abi.Event_Header, frac), 12)
	testing.expect_value(t, offset_of(abi.Event_Header, node_id), 16)
}
