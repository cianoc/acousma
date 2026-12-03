package core

import "core:mem"
import "core:testing"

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

	n := engine_make_node(&e, f.level, 1, {{index = 0, value = 0.5}}, time = 0)
	rt_post(&e, Rt_Start{node = n})
	rt_post(&e, Rt_Set{node_id = 1, time = 1000, index = 0, value = 0.25})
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

	a := engine_make_node(&e, f.level, 1, {{index = 0, value = 0.5}}, time = 0)
	b := engine_make_node(&e, f.level, 2, {{index = 0, value = 0.25}}, time = 0)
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
	rt_post(&e, Rt_Set{node_id = 1, time = 500, index = 0, value = 0.1})
	rt_post(&e, Rt_Set{node_id = 1, time = 500, index = 0, value = 0.2})
	// Interleave many same-time sets at two times so the heap really has to break ties.
	for k in 0 ..< 40 {
		tm := k % 2 == 0 ? i64(700) : i64(300)
		rt_post(&e, Rt_Set{node_id = 1, time = tm, index = 0, value = f64(k) / 100})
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
	rt_post(&e, Rt_Set{node_id = 1, time = 200, index = 0, value = 0.25}) // applies at the start offset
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
			rt_post(&e, Rt_Set{node_id = u64(i + 1), time = i64(100 + i * 13), frac = 0.5, index = 0, value = 0.1})
		}
		rt_post(&e, Rt_Free{node_id = 3, time = 333})
		for _ in 0 ..< 20 {rt_process_block(&e)}
	}
	testing.expect(t, in_garbage(&e, nodes[2]))
	testing.expect_value(t, e.num_nodes, 7)
}
