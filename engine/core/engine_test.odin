package core

import "core:math"
import "core:mem"
import "core:testing"
import "engine:abi"

BS :: 64

Fixture_Defs :: struct {
	all:   [dynamic]^Loaded_Def,
	level: ^Loaded_Def,
	ramp:  ^Loaded_Def,
}

load_fixture_defs :: proc(t: ^testing.T) -> (f: Fixture_Defs, ok: bool) {
	env := test_env()
	err, msg := load_library(fixture_path("fixture"), &env, &f.all)
	defer delete(msg)
	if !testing.expect_value(t, err, Load_Error.None) {return}
	for d in f.all {
		switch string(d.desc.name) {
		case "fixture_level": f.level = d
		case "fixture_ramp":  f.ramp = d
		}
	}
	ok = testing.expect(t, f.level != nil && f.ramp != nil)
	return
}

free_fixture_defs :: proc(f: ^Fixture_Defs) {
	if len(f.all) > 0 {free(f.all[0].lib)} // library is never closed; only the bookkeeping is freed
	for d in f.all {
		free(d.shared)
		free(d)
	}
	delete(f.all)
}

test_engine :: proc(e: ^Engine, max_nodes := 0) {
	engine_init(e, {sample_rate = 48000, block_size = BS, num_outputs = 2, max_nodes = max_nodes})
}

// Runs `blocks` blocks and appends output channel 0 to `out`.
render :: proc(e: ^Engine, out: ^[dynamic]f64, blocks: int) {
	for _ in 0 ..< blocks {
		rt_process_block(e)
		append(out, ..e.outputs[0])
	}
}

in_garbage :: proc(e: ^Engine, n: ^Node) -> bool {
	for g in e.garbage_out[:e.garbage_count] {
		if g == n {return true}
	}
	return false
}

@(test)
test_start_mid_block :: proc(t: ^testing.T) {
	f, ok := load_fixture_defs(t)
	defer free_fixture_defs(&f)
	if !ok {return}
	e: Engine
	test_engine(&e)
	defer engine_destroy(&e)

	n := engine_make_node(&e, f.ramp, 1, nil, time = 100)
	testing.expect(t, rt_post(&e, Rt_Start{node = n}))
	out: [dynamic]f64
	defer delete(out)
	render(&e, &out, 2)
	for i in 0 ..< 128 {
		want := i < 100 ? 0 : f64(i)
		if !testing.expectf(t, out[i] == want, "sample %d: got %v, want %v", i, out[i], want) {break}
	}
	testing.expect_value(t, n.status, Node_Status.Running)
	testing.expect_value(t, e.late_count, 0)
}

@(test)
test_free_mid_block :: proc(t: ^testing.T) {
	f, ok := load_fixture_defs(t)
	defer free_fixture_defs(&f)
	if !ok {return}
	e: Engine
	test_engine(&e)
	defer engine_destroy(&e)

	n := engine_make_node(&e, f.ramp, 7, nil, time = 0)
	rt_post(&e, Rt_Start{node = n})
	rt_post(&e, Rt_Free{node_id = 7, time = 4000})
	out: [dynamic]f64
	defer delete(out)
	render(&e, &out, 62) // samples 0..3967
	testing.expect(t, !in_garbage(&e, n))
	render(&e, &out, 1) // block 62: 3968..4031, contains 4000
	testing.expect(t, in_garbage(&e, n))
	testing.expect_value(t, n.status, Node_Status.Done)
	testing.expect_value(t, n.end_time, 4000)
	render(&e, &out, 2)
	for i in 0 ..< len(out) {
		want := i < 4000 ? f64(i) : 0
		if !testing.expectf(t, out[i] == want, "sample %d: got %v, want %v", i, out[i], want) {break}
	}
}

@(test)
test_set_param_offset :: proc(t: ^testing.T) {
	f, ok := load_fixture_defs(t)
	defer free_fixture_defs(&f)
	if !ok {return}
	e: Engine
	test_engine(&e)
	defer engine_destroy(&e)

	n := engine_make_node(&e, f.level, 1, {{index = 0, values = {0.5}}}, time = 0)
	rt_post(&e, Rt_Start{node = n})
	rt_post(&e, Rt_Set{node_id = 1, time = 1000, index = 0, count = 1, values = {0 = 0.25}})
	out: [dynamic]f64
	defer delete(out)
	render(&e, &out, 15) // 0..959
	render(&e, &out, 1) // block 15: 960..1023
	for i in 960 ..< 1024 {
		want := i < 1000 ? 0.5 : 0.25
		if !testing.expectf(t, out[i] == want, "block 15 sample %d: got %v, want %v", i, out[i], want) {break}
	}
	render(&e, &out, 1) // block 16: 1024..1087
	for i in 0 ..< 1064 {
		want := i < 1000 ? 0.5 : 0.25
		if !testing.expectf(t, out[i] == want, "sample %d: got %v, want %v", i, out[i], want) {break}
	}
}

@(test)
test_late_event :: proc(t: ^testing.T) {
	f, ok := load_fixture_defs(t)
	defer free_fixture_defs(&f)
	if !ok {return}
	e: Engine
	test_engine(&e)
	defer engine_destroy(&e)

	out: [dynamic]f64
	defer delete(out)
	render(&e, &out, 2)
	n := engine_make_node(&e, f.ramp, 3, nil, time = 10)
	rt_post(&e, Rt_Start{node = n})
	render(&e, &out, 1) // block 2: 128..191
	for i in 0 ..< 192 {
		want := i < 128 ? 0 : f64(i)
		if !testing.expectf(t, out[i] == want, "sample %d: got %v, want %v", i, out[i], want) {break}
	}
	if testing.expect_value(t, e.late_count, 1) {
		testing.expect_value(t, e.late_out[0].node_id, 3)
		testing.expect_value(t, e.late_out[0].late_by, 118)
	}
}

@(test)
test_two_nodes_sum :: proc(t: ^testing.T) {
	f, ok := load_fixture_defs(t)
	defer free_fixture_defs(&f)
	if !ok {return}
	e: Engine
	test_engine(&e)
	defer engine_destroy(&e)

	a := engine_make_node(&e, f.level, 1, {{index = 0, values = {0.5}}}, time = 0)
	b := engine_make_node(&e, f.level, 2, {{index = 0, values = {0.25}}}, time = 0)
	rt_post(&e, Rt_Start{node = a})
	rt_post(&e, Rt_Start{node = b})
	out: [dynamic]f64
	defer delete(out)
	render(&e, &out, 2)
	for i in 0 ..< len(out) {
		if !testing.expectf(t, out[i] == 0.75, "sample %d: got %v", i, out[i]) {break}
	}
	for i in 0 ..< BS { 	// outputs beyond the fixture's bus stay silent
		if !testing.expect_value(t, e.outputs[1][i], 0) {break}
	}
}

@(test)
test_same_time_keeps_order :: proc(t: ^testing.T) {
	f, ok := load_fixture_defs(t)
	defer free_fixture_defs(&f)
	if !ok {return}
	e: Engine
	test_engine(&e)
	defer engine_destroy(&e)

	n := engine_make_node(&e, f.level, 1, nil, time = 0)
	rt_post(&e, Rt_Start{node = n})
	rt_post(&e, Rt_Set{node_id = 1, time = 500, index = 0, count = 1, values = {0 = 0.1}})
	rt_post(&e, Rt_Set{node_id = 1, time = 500, index = 0, count = 1, values = {0 = 0.2}})
	// Interleave many same-time sets at two times so the heap really has to break ties.
	for k in 0 ..< 40 {
		tm := k % 2 == 0 ? i64(700) : i64(300)
		rt_post(&e, Rt_Set{node_id = 1, time = tm, index = 0, count = 1, values = {0 = f64(k) / 100}})
	}
	out: [dynamic]f64
	defer delete(out)
	render(&e, &out, 12) // 0..767
	for i in 0 ..< len(out) {
		want := 0.5
		switch {
		case i >= 700: want = 0.38 // last set at 700 (k = 38)
		case i >= 500: want = 0.2
		case i >= 300: want = 0.39 // last set at 300 (k = 39)
		}
		if !testing.expectf(t, out[i] == want, "sample %d: got %v, want %v", i, out[i], want) {break}
	}
}

@(test)
test_free_before_start :: proc(t: ^testing.T) {
	f, ok := load_fixture_defs(t)
	defer free_fixture_defs(&f)
	if !ok {return}
	e: Engine
	test_engine(&e)
	defer engine_destroy(&e)

	// Free scheduled before the start: never produces output, garbage once its start arrives.
	a := engine_make_node(&e, f.ramp, 1, nil, time = 1000)
	rt_post(&e, Rt_Start{node = a})
	rt_post(&e, Rt_Free{node_id = 1, time = 500})
	// Free at exactly the start time: zero frames, same outcome.
	b := engine_make_node(&e, f.level, 2, nil, time = 1000)
	rt_post(&e, Rt_Start{node = b})
	rt_post(&e, Rt_Free{node_id = 2, time = 1000})

	out: [dynamic]f64
	defer delete(out)
	render(&e, &out, 15) // 0..959
	testing.expect_value(t, a.status, Node_Status.Pending)
	testing.expect(t, !in_garbage(&e, a))
	render(&e, &out, 3) // block 15 holds 1000
	testing.expect_value(t, a.status, Node_Status.Done)
	testing.expect_value(t, b.status, Node_Status.Done)
	testing.expect(t, in_garbage(&e, a))
	testing.expect(t, in_garbage(&e, b))
	testing.expect_value(t, e.num_nodes, 0)
	for i in 0 ..< len(out) {
		if !testing.expectf(t, out[i] == 0, "sample %d: got %v", i, out[i]) {break}
	}
}

@(test)
test_set_before_start :: proc(t: ^testing.T) {
	f, ok := load_fixture_defs(t)
	defer free_fixture_defs(&f)
	if !ok {return}
	e: Engine
	test_engine(&e)
	defer engine_destroy(&e)

	n := engine_make_node(&e, f.level, 1, nil, time = 1000)
	rt_post(&e, Rt_Start{node = n})
	rt_post(&e, Rt_Set{node_id = 1, time = 200, index = 0, count = 1, values = {0 = 0.25}}) // applies at the start offset
	out: [dynamic]f64
	defer delete(out)
	render(&e, &out, 17)
	for i in 0 ..< len(out) {
		want := i < 1000 ? 0 : 0.25
		if !testing.expectf(t, out[i] == want, "sample %d: got %v, want %v", i, out[i], want) {break}
	}
}

@(test)
test_garbage_full_retries :: proc(t: ^testing.T) {
	f, ok := load_fixture_defs(t)
	defer free_fixture_defs(&f)
	if !ok {return}
	e: Engine
	test_engine(&e, max_nodes = 1)
	defer engine_destroy(&e)

	a := engine_make_node(&e, f.ramp, 1, nil)
	testing.expect(t, rt_post(&e, Rt_Start{node = a}))
	rt_post(&e, Rt_Free{node_id = 1, time = 10})
	rt_process_block(&e)
	testing.expect_value(t, e.garbage_count, 1)
	testing.expect_value(t, e.num_nodes, 0)

	b := engine_make_node(&e, f.ramp, 2, nil)
	testing.expect(t, rt_post(&e, Rt_Start{node = b}))
	rt_post(&e, Rt_Free{node_id = 2, time = 100})
	rt_process_block(&e)
	rt_process_block(&e) // b done, but garbage_out is full: b stays in the node list
	testing.expect_value(t, b.status, Node_Status.Done)
	testing.expect_value(t, e.num_nodes, 1)
	c := engine_make_node(&e, f.ramp, 3, nil)
	testing.expect(t, !rt_post(&e, Rt_Start{node = c})) // node list full
	testing.expect_value(t, e.posts_dropped, 1)
	engine_free_node(c)

	// Control thread drains garbage; the next block moves b over.
	engine_free_node(e.garbage_out[0])
	e.garbage_count = 0
	rt_process_block(&e)
	testing.expect_value(t, e.num_nodes, 0)
	testing.expect(t, in_garbage(&e, b))
}

@(test)
test_process_block_does_not_allocate :: proc(t: ^testing.T) {
	f, ok := load_fixture_defs(t)
	defer free_fixture_defs(&f)
	if !ok {return}
	e: Engine
	test_engine(&e)
	defer engine_destroy(&e)

	nodes: [8]^Node
	for i in 0 ..< len(nodes) {
		nodes[i] = engine_make_node(&e, i % 2 == 0 ? f.level : f.ramp, u64(i + 1), nil, time = i64(i * 37))
	}
	{
		// RT side only from here: any allocation through context panics.
		context.allocator = mem.panic_allocator()
		context.temp_allocator = mem.panic_allocator()
		for n in nodes {rt_post(&e, Rt_Start{node = n})}
		for i in 0 ..< 8 {
			rt_post(&e, Rt_Set{node_id = u64(i + 1), time = i64(100 + i * 13), frac = 0.5, index = 0, count = 1, values = {0 = 0.1}})
		}
		rt_post(&e, Rt_Free{node_id = 3, time = 333})
		for _ in 0 ..< 20 {rt_process_block(&e)}
	}
	testing.expect(t, in_garbage(&e, nodes[2]))
	testing.expect_value(t, e.num_nodes, 7)
}

// ---------------------------------------------------------------- recording synthdef
// A test-only synthdef whose process records every call (no allocation, contextless).
// The recorder is reached through the instance state, so parallel tests never share it.

REC_MAX_CALLS :: 64
REC_MAX_EVENTS :: 16

Rec_Event :: struct {
	offset: int,
	frac:   f32,
	port:   u16,
	value:  f64, // the first value (0 when count is 0)
	type:   u16,
	node:   u64,
	count:  u32,
	size:   u16, // header.size
	more:   [3]f64, // values 1 to 3, as many as count has
}

Rec_Call :: struct {
	start, frames: int,
	start_frac:    f64,
	sample_time:   i64,
	num_events:    int,
	events:        [REC_MAX_EVENTS]Rec_Event,
}

Recording :: struct {
	calls:    [REC_MAX_CALLS]Rec_Call,
	n:        int,
	overflow: bool,
}

Rec_State :: struct #align (64) {
	rec: ^Recording,
}

@(rodata)
rec_params := [3]abi.Param_Desc{
	{name = "a", default_value = 0, max = 1},
	{name = "b", default_value = 0, max = 1},
	{name = "c", kind = abi.PARAM_ARRAY, max_length = 4}, // an array of up to 4 values
}
@(rodata)
rec_out_ports := [1]abi.Port_Desc{{channels = 1, bus_param = -1, bus = 0, mode = abi.PORT_SUM}}

rec_desc := abi.Synth_Desc {
	struct_size   = size_of(abi.Synth_Desc),
	abi_version   = abi.SYNTH_ABI_VERSION,
	name          = "rec",
	state_size    = proc "c" (sr: f64) -> int {return size_of(Rec_State)},
	state_align   = 64,
	num_params    = len(rec_params),
	params        = raw_data(rec_params[:]),
	num_out       = 1,
	num_out_ports = 1,
	out_ports     = raw_data(rec_out_ports[:]),
	shared_size   = proc "c" (sr: f64) -> int {return 0},
	load          = proc "c" (shared: rawptr, env: ^abi.Load_Env) {},
	prepare       = proc "c" (state: rawptr, shared: rawptr) {},
	start         = proc "c" (state: rawptr, shared: rawptr, args: ^abi.Start_Args) {},
	process       = rec_process,
	reset         = proc "c" (state: rawptr, shared: rawptr) {},
}

rec_process :: proc "c" (state: rawptr, shared: rawptr, ctx: ^abi.Process_Ctx) {
	out := ctx.outputs[0]
	for i in ctx.start ..< ctx.start + ctx.frames {out[i] = 1}
	r := (^Rec_State)(state).rec
	if r == nil {return}
	if r.n == REC_MAX_CALLS || ctx.num_events > REC_MAX_EVENTS {
		r.overflow = true
		return
	}
	c := &r.calls[r.n]
	r.n += 1
	c^ = {
		start       = ctx.start,
		frames      = ctx.frames,
		start_frac  = ctx.start_frac,
		sample_time = ctx.sample_time,
		num_events  = ctx.num_events,
	}
	ev := ctx.events
	for i in 0 ..< ctx.num_events {
		h := (^abi.Event_Header)(ev)
		pe := (^abi.Param_Event)(ev)
		vs := abi.param_event_values(pe)
		c.events[i] = {
			offset = int(h.offset),
			frac   = h.frac,
			port   = h.port,
			value  = vs[0] if pe.count > 0 else 0,
			type   = h.type,
			node   = h.node_id,
			count  = pe.count,
			size   = h.size,
		}
		for k in 1 ..< min(int(pe.count), 4) {c.events[i].more[k - 1] = vs[k]}
		ev = ev[h.size:]
	}
}

rec_def :: proc() -> Loaded_Def {
	return {desc = &rec_desc, refcount = 1}
}

make_rec_node :: proc(e: ^Engine, def: ^Loaded_Def, rec: ^Recording, id: u64, time: i64, frac: f64 = 0) -> ^Node {
	n := engine_make_node(e, def, id, nil, time = time, frac = frac)
	(^Rec_State)(n.state).rec = rec
	return n
}

// Spec invariants for every recorded call.
check_invariants :: proc(t: ^testing.T, r: ^Recording, id: u64, loc := #caller_location) {
	testing.expect(t, !r.overflow, "recording overflow", loc = loc)
	bs := BS
	for ci in 0 ..< r.n {
		c := &r.calls[ci]
		testing.expectf(t, c.frames > 0 && c.start >= 0 && c.start + c.frames <= bs, "call %d: start %d frames %d", ci, c.start, c.frames, loc = loc)
		if ci > 0 {
			testing.expectf(t, c.start == 0, "call %d: start %d after the first call", ci, c.start, loc = loc)
			testing.expectf(t, c.start_frac == 0, "call %d: start_frac %v after the first call", ci, c.start_frac, loc = loc)
		}
		prev := -1
		for ei in 0 ..< c.num_events {
			ev := c.events[ei]
			testing.expectf(t, ev.offset >= c.start && ev.offset < c.start + c.frames, "call %d event %d: offset %d outside [%d, %d)", ci, ei, ev.offset, c.start, c.start + c.frames, loc = loc)
			testing.expectf(t, ev.offset >= prev, "call %d event %d: offset %d before %d", ci, ei, ev.offset, prev, loc = loc)
			testing.expectf(t, ev.frac >= 0 && ev.frac < 1, "call %d event %d: frac %v", ci, ei, ev.frac, loc = loc)
			testing.expectf(t, ev.type == abi.EVENT_PARAM && ev.node == id, "call %d event %d: type %d node %d", ci, ei, ev.type, ev.node, loc = loc)
			prev = ev.offset
		}
	}
}

@(test)
test_set_at_block_boundary :: proc(t: ^testing.T) {
	def := rec_def()
	rec: Recording
	e: Engine
	test_engine(&e)
	defer engine_destroy(&e)
	n := make_rec_node(&e, &def, &rec, 1, 0)
	rt_post(&e, Rt_Start{node = n})
	rt_post(&e, Rt_Set{node_id = 1, time = 128, index = 1, count = 1, values = {0 = 0.7}}) // exactly block 2's first sample
	for _ in 0 ..< 3 {rt_process_block(&e)}
	check_invariants(t, &rec, 1)
	testing.expect_value(t, e.late_count, 0)
	if testing.expect_value(t, rec.n, 3) {
		testing.expect_value(t, rec.calls[1].num_events, 0)
		c := rec.calls[2]
		testing.expect_value(t, c.sample_time, 128)
		if testing.expect_value(t, c.num_events, 1) {
			testing.expect_value(t, c.events[0].offset, 0)
			testing.expect_value(t, c.events[0].port, 1)
			testing.expect_value(t, c.events[0].value, 0.7)
		}
	}
}

@(test)
test_free_at_block_boundary :: proc(t: ^testing.T) {
	def := rec_def()
	rec: Recording
	e: Engine
	test_engine(&e)
	defer engine_destroy(&e)
	n := make_rec_node(&e, &def, &rec, 1, 0)
	rt_post(&e, Rt_Start{node = n})
	rt_post(&e, Rt_Free{node_id = 1, time = 128})
	rt_process_block(&e)
	rt_process_block(&e)
	testing.expect(t, !in_garbage(&e, n))
	testing.expect_value(t, n.status, Node_Status.Running)
	rt_process_block(&e) // block 2: freed at offset 0, no call
	testing.expect(t, in_garbage(&e, n))
	testing.expect_value(t, n.end_time, 128)
	testing.expect_value(t, rec.n, 2)
	check_invariants(t, &rec, 1)
	for i in 0 ..< BS {
		if !testing.expect_value(t, e.outputs[0][i], 0) {break}
	}
}

@(test)
test_start_and_free_same_block :: proc(t: ^testing.T) {
	def := rec_def()
	rec: Recording
	e: Engine
	test_engine(&e)
	defer engine_destroy(&e)
	n := make_rec_node(&e, &def, &rec, 1, 10, frac = 0.25)
	rt_post(&e, Rt_Start{node = n})
	rt_post(&e, Rt_Free{node_id = 1, time = 40})
	rt_process_block(&e)
	rt_process_block(&e)
	check_invariants(t, &rec, 1)
	if testing.expect_value(t, rec.n, 1) {
		c := rec.calls[0]
		testing.expect_value(t, c.start, 10)
		testing.expect_value(t, c.frames, 30)
		testing.expect_value(t, c.start_frac, 0.25)
	}
	testing.expect(t, in_garbage(&e, n))
}

@(test)
test_start_frac_first_block_only :: proc(t: ^testing.T) {
	def := rec_def()
	rec: Recording
	e: Engine
	test_engine(&e)
	defer engine_destroy(&e)
	n := make_rec_node(&e, &def, &rec, 1, 10, frac = 0.75)
	rt_post(&e, Rt_Start{node = n})
	for _ in 0 ..< 3 {rt_process_block(&e)}
	check_invariants(t, &rec, 1)
	if testing.expect_value(t, rec.n, 3) {
		testing.expect_value(t, rec.calls[0].start, 10)
		testing.expect_value(t, rec.calls[0].start_frac, 0.75)
		testing.expect_value(t, rec.calls[1].start_frac, 0)
		testing.expect_value(t, rec.calls[2].start_frac, 0)
	}
	// start_frac is split like event fracs: floor carried into start_time.
	m := engine_make_node(&e, &def, 2, nil, time = 10, frac = 1.5)
	defer engine_free_node(m)
	testing.expect_value(t, m.start_time, 11)
	testing.expect_value(t, m.start_frac, 0.5)
}

@(test)
test_late_set_and_free :: proc(t: ^testing.T) {
	def := rec_def()
	rec: Recording
	e: Engine
	test_engine(&e)
	defer engine_destroy(&e)
	n := make_rec_node(&e, &def, &rec, 1, 0)
	rt_post(&e, Rt_Start{node = n})
	rt_process_block(&e)
	rt_process_block(&e)
	rt_post(&e, Rt_Set{node_id = 1, time = 100, frac = 0.5, index = 0, count = 1, values = {0 = 0.3}})
	rt_process_block(&e) // block 2 (128): late by 28, offset 0, frac 0
	rt_process_block(&e)
	rt_post(&e, Rt_Free{node_id = 1, time = 150})
	rt_process_block(&e) // block 4 (256): late by 106, freed at offset 0, no call
	check_invariants(t, &rec, 1)
	if testing.expect_value(t, rec.n, 4) {
		c := rec.calls[2]
		testing.expect_value(t, c.sample_time, 128)
		if testing.expect_value(t, c.num_events, 1) {
			testing.expect_value(t, c.events[0].offset, 0)
			testing.expect_value(t, c.events[0].frac, 0)
			testing.expect_value(t, c.events[0].value, 0.3)
		}
	}
	if testing.expect_value(t, e.late_count, 2) {
		testing.expect_value(t, e.late_out[0], Late{node_id = 1, late_by = 28})
		testing.expect_value(t, e.late_out[1], Late{node_id = 1, late_by = 106})
	}
	testing.expect(t, in_garbage(&e, n))
	testing.expect_value(t, n.end_time, 256)
}

@(test)
test_free_trims_events :: proc(t: ^testing.T) {
	def := rec_def()
	rec: Recording
	e: Engine
	test_engine(&e)
	defer engine_destroy(&e)
	n := make_rec_node(&e, &def, &rec, 1, 0)
	rt_post(&e, Rt_Start{node = n})
	rt_post(&e, Rt_Set{node_id = 1, time = 30, index = 0, count = 1, values = {0 = 0.1}})
	rt_post(&e, Rt_Set{node_id = 1, time = 40, index = 0, count = 1, values = {0 = 0.2}}) // same time as the free, sent first
	rt_post(&e, Rt_Free{node_id = 1, time = 40})
	rt_post(&e, Rt_Set{node_id = 1, time = 50, index = 0, count = 1, values = {0 = 0.3}}) // after the free: ignored
	rt_process_block(&e)
	check_invariants(t, &rec, 1)
	if testing.expect_value(t, rec.n, 1) {
		c := rec.calls[0]
		testing.expect_value(t, c.frames, 40)
		if testing.expect_value(t, c.num_events, 1) {
			testing.expect_value(t, c.events[0].offset, 30)
			testing.expect_value(t, c.events[0].value, 0.1)
		}
	}
}

@(test)
test_pre_start_set_rewritten :: proc(t: ^testing.T) {
	def := rec_def()
	rec: Recording
	e: Engine
	test_engine(&e)
	defer engine_destroy(&e)
	n := make_rec_node(&e, &def, &rec, 1, 1000, frac = 0.5)
	rt_post(&e, Rt_Start{node = n})
	rt_post(&e, Rt_Set{node_id = 1, time = 200, frac = 0.3, index = 0, count = 1, values = {0 = 0.1}})
	rt_post(&e, Rt_Set{node_id = 1, time = 990, index = 1, count = 1, values = {0 = 0.2}})
	rt_post(&e, Rt_Set{node_id = 1, time = 1010, index = 0, count = 1, values = {0 = 0.4}})
	for _ in 0 ..< 16 {rt_process_block(&e)} // start in block 15 (960), offset 40
	check_invariants(t, &rec, 1)
	if testing.expect_value(t, rec.n, 1) {
		c := rec.calls[0]
		testing.expect_value(t, c.start, 40)
		testing.expect_value(t, c.start_frac, 0.5)
		if testing.expect_value(t, c.num_events, 3) {
			testing.expect_value(t, c.events[0], Rec_Event{offset = 40, frac = 0, port = 0, value = 0.1, type = abi.EVENT_PARAM, node = 1, count = 1, size = 40})
			testing.expect_value(t, c.events[1], Rec_Event{offset = 40, frac = 0, port = 1, value = 0.2, type = abi.EVENT_PARAM, node = 1, count = 1, size = 40})
			testing.expect_value(t, c.events[2].offset, 50)
		}
	}
	testing.expect_value(t, e.late_count, 0)
}

@(test)
test_frac_carry :: proc(t: ^testing.T) {
	def := rec_def()
	rec: Recording
	e: Engine
	test_engine(&e)
	defer engine_destroy(&e)
	n := make_rec_node(&e, &def, &rec, 1, 0)
	rt_post(&e, Rt_Start{node = n})
	rt_post(&e, Rt_Set{node_id = 1, time = 100, frac = 0.99999999, index = 0, count = 1, values = {0 = 1}}) // rounds to 1.0 -> 101, 0
	rt_post(&e, Rt_Set{node_id = 1, time = 102, frac = 2.5, index = 0, count = 1, values = {0 = 2}}) // -> 104, 0.5
	rt_post(&e, Rt_Set{node_id = 1, time = 108, frac = -0.25, index = 0, count = 1, values = {0 = 3}}) // -> 107, 0.75
	nan := 0.0
	nan = nan / nan
	rt_post(&e, Rt_Set{node_id = 1, time = 110, frac = nan, index = 0, count = 1, values = {0 = 4}}) // -> 110, 0
	inf := math.inf_f64(1)
	rt_post(&e, Rt_Set{node_id = 1, time = 112, frac = inf, index = 0, count = 1, values = {0 = 5}}) // -> 112, 0
	rt_process_block(&e)
	rt_process_block(&e) // block 1: 64..127
	check_invariants(t, &rec, 1)
	want := [5]Rec_Event {
		{offset = 37, frac = 0, value = 1},
		{offset = 40, frac = 0.5, value = 2},
		{offset = 43, frac = 0.75, value = 3},
		{offset = 46, frac = 0, value = 4},
		{offset = 48, frac = 0, value = 5},
	}
	if testing.expect_value(t, rec.n, 2) && testing.expect_value(t, rec.calls[1].num_events, 5) {
		for w, i in want {
			ev := rec.calls[1].events[i]
			testing.expectf(t, ev.offset == w.offset && ev.frac == w.frac && ev.value == w.value, "event %d: got %v, want %v", i, ev, w)
		}
	}
}

@(test)
test_start_linked_once :: proc(t: ^testing.T) {
	def := rec_def()
	rec: Recording
	e: Engine
	test_engine(&e)
	defer engine_destroy(&e)
	n := make_rec_node(&e, &def, &rec, 1, 0)
	testing.expect(t, rt_post(&e, Rt_Start{node = n}))
	testing.expect(t, !rt_post(&e, Rt_Start{node = n}))
	testing.expect_value(t, e.num_nodes, 1)
	rt_process_block(&e)
	testing.expect_value(t, rec.n, 1)
}

@(test)
test_asap :: proc(t: ^testing.T) {
	def := rec_def()
	rec: Recording
	e: Engine
	test_engine(&e)
	defer engine_destroy(&e)
	rt_process_block(&e)
	n := make_rec_node(&e, &def, &rec, 1, RT_ASAP, frac = 0.5)
	rt_post(&e, Rt_Start{node = n})
	rt_post(&e, Rt_Set{node_id = 1, time = RT_ASAP, frac = 0.5, index = 0, count = 1, values = {0 = 0.9}})
	rt_process_block(&e)
	check_invariants(t, &rec, 1)
	testing.expect_value(t, e.late_count, 0)
	if testing.expect_value(t, rec.n, 1) {
		c := rec.calls[0]
		testing.expect_value(t, c.start, 0)
		testing.expect_value(t, c.start_frac, 0)
		if testing.expect_value(t, c.num_events, 1) {
			testing.expect_value(t, c.events[0].offset, 0)
			testing.expect_value(t, c.events[0].frac, 0)
		}
	}
}

@(test)
test_late_start_drops_frac :: proc(t: ^testing.T) {
	def := rec_def()
	rec: Recording
	e: Engine
	test_engine(&e)
	defer engine_destroy(&e)
	rt_process_block(&e)
	n := make_rec_node(&e, &def, &rec, 1, 20, frac = 0.5) // late by 44 in block 1
	rt_post(&e, Rt_Start{node = n})
	rt_process_block(&e)
	check_invariants(t, &rec, 1)
	if testing.expect_value(t, rec.n, 1) {
		testing.expect_value(t, rec.calls[0].start, 0)
		testing.expect_value(t, rec.calls[0].start_frac, 0)
	}
	if testing.expect_value(t, e.late_count, 1) {
		testing.expect_value(t, e.late_out[0], Late{node_id = 1, late_by = 44})
	}
}

// late_events counts every late event, including those dropped because
// late_out was full (counted in late_dropped). Without rt_tick nothing drains
// late_out, so its capacity (max_pending, 2 here) fills.
@(test)
test_late_events_counted_when_dropped :: proc(t: ^testing.T) {
	e: Engine
	engine_init(&e, {sample_rate = 48000, block_size = BS, num_outputs = 2, max_pending = 2})
	defer engine_destroy(&e)
	rt_process_block(&e)
	rt_process_block(&e) // render time 128
	for _ in 0 ..< 2 {
		// Two late Sets per block for an unknown node (ignored, but still late).
		testing.expect(t, rt_post(&e, Rt_Set{node_id = 99, time = 0}))
		testing.expect(t, rt_post(&e, Rt_Set{node_id = 99, time = 1}))
		rt_process_block(&e)
	}
	testing.expect_value(t, e.late_count, 2)
	testing.expect_value(t, e.late_dropped, 2)
	testing.expect_value(t, e.late_events, 4)
}

@(test)
test_array_set_event :: proc(t: ^testing.T) {
	def := rec_def()
	rec: Recording
	e: Engine
	test_engine(&e)
	defer engine_destroy(&e)
	n := make_rec_node(&e, &def, &rec, 1, 0)
	testing.expect_value(t, max_event_size(def.desc), param_event_size(4))
	rt_post(&e, Rt_Start{node = n})
	// All four values in one event at offset 100 - 64 = 36 of block 2; then a
	// scalar at the same offset; then an empty array.
	rt_post(&e, Rt_Set{node_id = 1, time = 100, frac = 0.5, index = 2, count = 4, values = {0 = 5, 1 = 6, 2 = 7, 3 = 8}})
	rt_post(&e, Rt_Set{node_id = 1, time = 100, index = 0, count = 1, values = {0 = 0.5}})
	rt_post(&e, Rt_Set{node_id = 1, time = 120, index = 2, count = 0})
	for _ in 0 ..< 2 {rt_process_block(&e)}
	check_invariants(t, &rec, 1)
	if testing.expect_value(t, rec.n, 2) {
		c := rec.calls[1]
		if testing.expect_value(t, c.num_events, 3) {
			testing.expect_value(t, c.events[0], Rec_Event{
				offset = 36, frac = 0.5, port = 2, value = 5, type = abi.EVENT_PARAM, node = 1,
				count = 4, size = 64, more = {6, 7, 8},
			})
			testing.expect_value(t, c.events[1], Rec_Event{
				offset = 36, frac = 0, port = 0, value = 0.5, type = abi.EVENT_PARAM, node = 1, count = 1, size = 40,
			})
			testing.expect_value(t, c.events[2], Rec_Event{
				offset = 56, frac = 0, port = 2, value = 0, type = abi.EVENT_PARAM, node = 1, count = 0, size = 32,
			})
		}
	}
}

@(test)
test_array_events_fill_capacity :: proc(t: ^testing.T) {
	// NODE_EVENT_CAPACITY events of the largest size fit in a node's buffer;
	// one more is dropped and counted, as for scalars.
	def := rec_def()
	rec: Recording
	e: Engine
	test_engine(&e)
	defer engine_destroy(&e)
	n := make_rec_node(&e, &def, &rec, 1, 0)
	rt_post(&e, Rt_Start{node = n})
	rt_process_block(&e)
	for i in 0 ..< NODE_EVENT_CAPACITY + 1 {
		rt_post(&e, Rt_Set{node_id = 1, time = 64 + i64(i % 64), index = 2, count = 4, values = {0 = f64(i), 3 = -1}})
	}
	rt_process_block(&e)
	testing.expect_value(t, n.events_dropped, 1)
	testing.expect_value(t, e.events_dropped, 1)
	// The recorder keeps REC_MAX_EVENTS events per call; it marks larger calls as overflow.
	testing.expect(t, rec.overflow)
}

@(test)
test_free_drops_array_events_after_it :: proc(t: ^testing.T) {
	def := rec_def()
	rec: Recording
	e: Engine
	test_engine(&e)
	defer engine_destroy(&e)
	n := make_rec_node(&e, &def, &rec, 1, 0)
	rt_post(&e, Rt_Start{node = n})
	rt_post(&e, Rt_Set{node_id = 1, time = 10, index = 2, count = 3, values = {0 = 1, 1 = 2, 2 = 3}})
	rt_post(&e, Rt_Set{node_id = 1, time = 30, index = 2, count = 2, values = {0 = 4, 1 = 5}})
	rt_post(&e, Rt_Free{node_id = 1, time = 20})
	rt_process_block(&e)
	if testing.expect_value(t, rec.n, 1) {
		c := rec.calls[0]
		testing.expect_value(t, c.frames, 20)
		if testing.expect_value(t, c.num_events, 1) {
			testing.expect_value(t, c.events[0].count, 3)
			testing.expect_value(t, c.events[0].more, [3]f64{2, 3, 0})
		}
	}
}
