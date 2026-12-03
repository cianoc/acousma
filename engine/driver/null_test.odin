package driver

import "core:testing"
import "engine:core"

drop_reply :: proc(c: ^core.Control, request_id: u64, reply: core.Reply) {}

@(test)
test_null_run_silence :: proc(t: ^testing.T) {
	c: core.Control
	core.control_init(&c, {engine = {sample_rate = 48000, block_size = 64, num_outputs = 2}, offline = true}, drop_reply)
	defer core.control_destroy(&c)

	_, _, ok := null_run(&c, 1000, "build/test-null-run.wav", .F32)
	if !testing.expect(t, ok) {return}
	got, sr, rok := core.wav_read("build/test-null-run.wav")
	defer core.wav_free(got)
	if !testing.expect(t, rok) {return}
	testing.expect_value(t, sr, 48000)
	if testing.expect_value(t, len(got), 2) {testing.expect_value(t, len(got[0]), 1000)}

	kind, msg, ok2 := null_run(&c, 2000, "build/no-such-dir/x.wav", .F32)
	defer delete(msg)
	testing.expect(t, !ok2)
	testing.expect_value(t, kind, core.Error_Kind.io_error)
}
