#+build linux
package kernel

import "core:testing"
import "os:abi"

@(test)
region_limits_and_placement :: proc(t: ^testing.T) {
	q := abi.Region_Request{op=abi.REGION_RESERVE,bytes=abi.PAGE,alignment=abi.PAGE}
	testing.expect_value(t,valid_extent(q),0)
	q.bytes = max(u64)
	testing.expect_value(t,valid_extent(q),abi.INVALID)
	q.bytes = GROW_SPAN+abi.PAGE
	testing.expect_value(t,valid_extent(q),abi.REGION_LIMIT)
	q.bytes, q.alignment = abi.PAGE,3*abi.PAGE
	testing.expect_value(t,valid_extent(q),abi.INVALID)
	q.alignment = 2*GROW_SPAN
	testing.expect_value(t,valid_extent(q),abi.REGION_UNSUPPORTED)
	g: Growth
	for i in 0..<32 { g.regions[i] = {id=u64(i+1),base=GROW_BASE+u64(i)*GROW_SPAN,bytes=GROW_SPAN} }
	testing.expect_value(t,place_region(&g,abi.PAGE,abi.PAGE,0),u64(0))
	g.regions[7].bytes -= GROW_LEAF
	at := GROW_BASE+8*GROW_SPAN-GROW_LEAF
	testing.expect_value(t,place_region(&g,GROW_LEAF,GROW_LEAF,at),at)
	testing.expect_value(t,place_region(&g,abi.PAGE,abi.PAGE,at),at+abi.PAGE)
}

// Share the existing high-address RAM fixture and the single-threaded
// kernel suite. All tests below use the actual kernel frame allocator.
when abi.BULK {
	run_region :: proc(t: ^testing.T, o: ^Growth_Owner, dir: ^Table, q: abi.Region_Request, want := 0) -> abi.Region_Result {
		result,rc := start_region(o,q)
		for steps := 0; o.book != nil && o.book.work.phase != .Idle; steps += 1 {
			if !testing.expect(t,steps < 2000) { return {} }
			done: bool
			done,result,rc = growth_step(o,dir)
			if done { break }
		}
		testing.expect_value(t,rc,want)
		return result
	}

	change_region :: proc(r: abi.Region_Result, op: u64, first, pages: int) -> abi.Region_Request {
		return {op=op,id=r.id,revision=r.revision,offset=u64(first)*abi.PAGE,bytes=u64(pages)*abi.PAGE}
	}

	fresh_region :: proc(pages: int) -> abi.Region_Request {
		return {op=abi.REGION_RESERVE,bytes=u64(pages)*abi.PAGE,alignment=abi.PAGE}
	}

	@(test)
	regions_share_tables_reject_reuse_and_return_at_exhaustion :: proc(t: ^testing.T) {
		f := start_reuse(t)
		if f == nil { return }
		old_id := last_region
		defer last_region = old_id
		o, other: Growth_Owner
		dir, second: Table
		a := run_region(t,&o,&dir,fresh_region(3))
		b := run_region(t,&o,&dir,fresh_region(1))
		c := run_region(t,&other,&second,fresh_region(1))
		testing.expect(t,b.base == a.base+3*abi.PAGE && a.account == b.account && c.account != a.account)
		run_region(t,&other,&second,change_region(a,abi.REGION_COMMIT,0,1),abi.REGION_STALE)
		a = run_region(t,&o,&dir,change_region(a,abi.REGION_COMMIT,0,3))
		b = run_region(t,&o,&dir,change_region(b,abi.REGION_COMMIT,0,1))
		testing.expect(t,b.data == 4 && b.directories == 1 && b.leaves == 1)
		leaf := table(table(dir[4]&ADDRESS)[0]&ADDRESS)
		for entry, i in leaf[:4] { table(entry&ADDRESS)[1] = u64(71+i) }
		held_frames = free_count
		base := free_count
		delayed := change_region(a,abi.REGION_DECOMMIT,1,1)
		a = run_region(t,&o,&dir,delayed)
		testing.expect(t,a.changed == 1 && free_count == base+1 && leaf[1] == 0)
		held_frames += 1
		run_region(t,&o,&dir,change_region(a,abi.REGION_COMMIT,1,1),abi.REGION_BACKING)
		run_region(t,&o,&dir,change_region(a,abi.REGION_COMMIT,1,2),abi.REGION_OVERLAP)
		bad := change_region(a,abi.REGION_DECOMMIT,0,1)
		bad.offset = max(u64)-abi.PAGE+1
		run_region(t,&o,&dir,bad,abi.INVALID)
		testing.expect(t,free_count == held_frames && table(leaf[0]&ADDRESS)[1] == 71 && table(leaf[2]&ADDRESS)[1] == 73)
		a = run_region(t,&o,&dir,change_region(a,abi.REGION_DECOMMIT,1,1))
		testing.expect(t,a.changed == 0 && free_count == held_frames)
		held_frames -= 1
		a = run_region(t,&o,&dir,change_region(a,abi.REGION_COMMIT,1,1))
		testing.expect(t,table(leaf[1]&ADDRESS)^ == Table{})
		run_region(t,&o,&dir,delayed,abi.REGION_STALE)
		testing.expect(t,leaf[1] != 0 && free_count == held_frames)
		a = run_region(t,&o,&dir,change_region(a,abi.REGION_DECOMMIT,0,3))
		testing.expect(t,a.data == 1 && a.leaves == 1 && table(leaf[3]&ADDRESS)[1] == 74)
		run_region(t,&o,&dir,change_region(a,abi.REGION_RELEASE,0,0))
		run_region(t,&o,&dir,change_region(b,abi.REGION_RELEASE,0,0))
		testing.expect(t,dir[4] == 0 && o.book == nil && free_count == base+5+2)
		held_frames = free_count
		run_region(t,&o,&dir,fresh_region(1),abi.REGION_BACKING)
		held_frames = 0
		c = run_region(t,&other,&second,change_region(c,abi.REGION_COMMIT,0,1))
		testing.expect(t,table(table(table(second[4]&ADDRESS)[0]&ADDRESS)[0]&ADDRESS)^ == Table{})
		run_region(t,&other,&second,change_region(c,abi.REGION_RELEASE,0,0))
		new := run_region(t,&o,&dir,fresh_region(1))
		testing.expect(t,new.id != a.id && new.account == a.account)
		run_region(t,&o,&dir,change_region(a,abi.REGION_COMMIT,0,1),abi.REGION_STALE)
		run_region(t,&o,&dir,change_region(new,abi.REGION_RELEASE,0,0))
		testing.expect_value(t,free_count,REUSE_POOL)
	}

	@(test)
	growth_drain_at_boundaries_and_first_insertion :: proc(t: ^testing.T) {
		f := start_reuse(t)
		if f == nil { return }
		old_id := last_region
		defer last_region = old_id
		for cut in -2..=22 {
			o: Growth_Owner
			dir: Table
			_ = run_region(t,&o,&dir,fresh_region(int(GROW_SPAN/abi.PAGE)-1))
			r := run_region(t,&o,&dir,fresh_region(600))
			testing.expect_value(t,r.base,GROW_BASE+GROW_SPAN-abi.PAGE)
			q := change_region(r,abi.REGION_COMMIT,0,600)
			_,rc := start_region(&o,q)
			testing.expect_value(t,rc,0)
			_,busy := start_region(&o,q)
			testing.expect_value(t,busy,abi.BUSY)
			done,_,_ := growth_step(&o,&dir)
			testing.expect(t,!done && held_frames == 605)
			if cut == -2 { _ = growth_directory_entry(&dir,o.book) }
			if cut == -1 { _ = growth_leaf_entry(&dir,o.book) }
			for step in 0..<max(0,cut) {
				if o.book.work.phase == .Idle { break }
				d,answer,status := growth_step(&o,&dir)
				testing.expect_value(t,status,0)
				if d && answer.changed == 600 && answer.data == 600 {
					testing.expect(t,answer.directories == 2 && answer.leaves == 3 && held_frames == 0)
					_,status = start_region(&o,change_region(answer,abi.REGION_DECOMMIT,0,600))
					testing.expect_value(t,status,0)
				}
			}
			drain_growth(o.book)
			testing.expect_value(t,held_frames,0)
			// Two directories, three populated leaves, remaining absent spans.
			limit := (2*512+3*511+30+OBJECT_STEP_PAGES-1)/OBJECT_STEP_PAGES
			for i in 0..<limit {
				completed,_,_ := growth_step(&o,&dir)
				if completed { break }
			}
			testing.expectf(t,o.book == nil && dir == Table{} && free_count == REUSE_POOL,"cut %v, free %v",cut,free_count)
		}
	}

	// Return 600 pages in ordinary turns, either for a running program or
	// after it exits. Both follow ADR 047. Slot 2 is the next ordinary peer.
	// Slots 3 to 5 wait on absolute deadlines.
	follow_private_return :: proc(t: ^testing.T, draining: bool) {
		f := start_reuse(t)
		if f == nil { return }
		old_id, old_rate := last_region, ticks_per_slice
		defer last_region, ticks_per_slice = old_id, old_rate
		for rate in ([2]u32{0, 1}) {
			ticks_per_slice = rate // PC turn, then Q35. Times are synthetic.
			turn := turn_ns()
			part := turn/8
			waits: [3]Peer
			source: Task
			peers := [6]Task{{}, {state=.Ready}, {state=.Ready}, setup_peer(&waits[0])^, setup_peer(&waits[1])^, setup_peer(&waits[2])^}
			worker, peer := &peers[1], &peers[2]
			for &p, i in peers[3:] {
				p.caps[2] = {kind=.Endpoint, target=&source}
				testing.expect_value(t, wait_any(&p, 4, part if i < 2 else 2*part, 0, abi.WAIT_ABSOLUTE), 0)
			}
			o: Growth_Owner
			dir: Table
			r := run_region(t,&o,&dir,fresh_region(600))
			r = run_region(t,&o,&dir,change_region(r,abi.REGION_COMMIT,0,600))
			if draining {
				drain_growth(o.book)
				worker.state, worker.completion = .Draining, {kind=.Exited}
			} else {
				_,rc := start_region(&o,change_region(r,abi.REGION_DECOMMIT,0,600))
				testing.expect_value(t,rc,0)
			}
			step :: proc(t: ^testing.T, o: ^Growth_Owner, dir: ^Table) {
				done,_,rc := growth_step(o,dir)
				testing.expect(t,!done && rc == 0)
			}
			begin_turn(worker)
			begin_turn(peer)
			first := 1
			next, due := select_task(peers[:],1,&first,0)
			testing.expect(t,next == 1 && due == part)

			// Two waits expire together. The next ordinary peer runs, not a
			// waiter, and a rescan before it resumes changes nothing.
			step(t,&o,&dir)
			testing.expect(t,!charge(worker,0,part))
			for _ in 0..<2 {
				next, due = select_task(peers[:],1,&first,part)
				testing.expectf(t,next == 2 && first == 2 && due == 2*part,"rate %v, first expiry: selected %v",rate,next)
				testing.expectf(t,worker.budget == Budget{turn-part,true},"rate %v, first expiry: %v",rate,worker.budget)
			}
			testing.expect(t,wait_result(&peers[3]).flags == abi.WAIT_EXPIRED && wait_result(&peers[4]).flags == abi.WAIT_EXPIRED)
			testing.expect(t,peers[5].state == .Watching)
			// Each peer blocks at once, in slot order. Work then resumes on
			// the balance it left, with its opportunity still used.
			for slot in 2..=4 {
				testing.expect_value(t,next,slot)
				peers[slot].state = .Receiving
				first = slot+1
				next, _ = select_task(peers[:],slot,&first,part)
			}
			testing.expect_value(t,next,1)
			testing.expect(t,begin_turn(worker) == turn-part && worker.budget.rotated)

			// A later expiry in this turn wakes its waiter only.
			peer.state = .Ready
			step(t,&o,&dir)
			testing.expect(t,!charge(worker,part,2*part))
			first = 1
			next, due = select_task(peers[:],1,&first,2*part)
			testing.expect(t,next == 1 && first == 1 && due == abi.FOREVER)
			testing.expect(t,peers[5].state == .Ready && wait_result(&peers[5]).flags == abi.WAIT_EXPIRED)
			testing.expect(t,worker.budget == Budget{turn-2*part,true})

			// Exhaustion rotates in the usual order. Only the next turn
			// restores the allowance and the opportunity.
			step(t,&o,&dir)
			testing.expect(t,charge(worker,2*part,turn) && worker.preemptions == 1)
			first = 2
			next, _ = select_task(peers[:],1,&first,turn)
			testing.expect_value(t,next,2)
			first = 3
			next, _ = select_task(peers[:],2,&first,turn)
			testing.expect_value(t,next,5)
			peers[5].state = .Receiving
			first = 6
			next, _ = select_task(peers[:],5,&first,turn)
			testing.expect_value(t,next,1)
			testing.expect(t,begin_turn(worker) == turn && !worker.budget.rotated)
			peers[3].state = .Ready
			testing.expect_value(t,wait_any(&peers[3],4,turn+part,0,abi.WAIT_ABSOLUTE,turn),0)
			step(t,&o,&dir)
			testing.expect(t,!charge(worker,turn,turn+part))
			first = 1
			next, _ = select_task(peers[:],1,&first,turn+part)
			testing.expectf(t,next == 2 && first == 2,"rate %v, new turn: selected %v",rate,next)
			testing.expect(t,worker.budget == Budget{turn-part,true} && peers[3].state == .Ready)

			// Finish as another wait expires. Dispatch already moves past a
			// finished cleanup, so slot 2 must not lose its place. A running
			// program instead resumes with its remaining allowance.
			testing.expect_value(t,wait_any(&peers[3],4,turn+2*part,0,abi.WAIT_ABSOLUTE,turn+part),0)
			testing.expect_value(t,begin_turn(worker),turn-part)
			done := false
			for _ in 0..<64 {
				done,_,_ = growth_step(&o,&dir)
				if done { break }
			}
			testing.expect(t,done && !charge(worker,turn+part,turn+2*part))
			first = 1
			if draining {
				testing.expect(t,o.book == nil && dir == Table{})
				notify_exit(worker,worker.completion,peers[:])
				first = 2
			}
			next, _ = select_task(peers[:],1,&first,turn+2*part)
			testing.expect(t,peers[3].state == .Ready && peer.budget == Budget{turn,false})
			if draining {
				testing.expect(t,next == 2 && first == 2 && worker.state == .Free && worker.budget == Budget{})
			} else {
				testing.expect(t,next == 1 && first == 1 && worker.budget == Budget{turn-2*part,true})
				drain_growth(o.book)
				for _ in 0..<64 {
					done,_,_ = growth_step(&o,&dir)
					if done { break }
				}
			}
			testing.expect(t,o.book == nil && free_count == REUSE_POOL && held_frames == 0)
		}
	}

	@(test)
	deadline_rotates_ordinary_private_return :: proc(t: ^testing.T) { follow_private_return(t,false) }

	@(test)
	deadline_rotates_private_cleanup :: proc(t: ^testing.T) { follow_private_return(t,true) }

	@(test)
	growth_records_and_revisions_do_not_wrap :: proc(t: ^testing.T) {
		f := start_reuse(t)
		if f == nil { return }
		old_id := last_region
		defer last_region = old_id
		o: Growth_Owner
		dir: Table
		for i in 0..<48 { _ = run_region(t,&o,&dir,fresh_region(i+1)) }
		run_region(t,&o,&dir,fresh_region(1),abi.REGION_RECORDS)
		testing.expect_value(t,free_count,REUSE_POOL-1)
		r := region_result(o.book,&o.book.regions[0])
		r = run_region(t,&o,&dir,change_region(r,abi.REGION_COMMIT,0,1))
		o.book.regions[0].revision = max(u64)-1
		r.revision = max(u64)-1
		r = run_region(t,&o,&dir,change_region(r,abi.REGION_DECOMMIT,0,1))
		testing.expect_value(t,r.revision,max(u64))
		run_region(t,&o,&dir,change_region(r,abi.REGION_COMMIT,0,1),abi.REGION_LIMIT)
		run_region(t,&o,&dir,change_region(r,abi.REGION_RELEASE,0,0))
		last_region = max(u64)
		run_region(t,&o,&dir,fresh_region(1),abi.REGION_RECORDS)
		drain_growth(o.book)
		done,_,_ := growth_step(&o,&dir)
		testing.expect(t,done && free_count == REUSE_POOL)
	}
}

when abi.BULK && TRACE_SCHEDULER {
	@(test)
	region_drain_ends_unanswered_call_sample :: proc(t: ^testing.T) {
		f := start_reuse(t)
		if f == nil { return }
		slot := len(tasks)-1
		task, owner := &tasks[slot], &growth_owners[slot]
		old_task, old_owner, old_id := task^, owner^, last_region
		old_request, old_pending := trace_request[slot],trace_pending[slot]
		defer {
			task^, owner^, last_region = old_task,old_owner,old_id
			trace_request[slot],trace_pending[slot] = old_request,old_pending
		}
		task^, owner^ = {state=.Calling,budget={remaining=100}}, {}
		dir: Table
		_ = run_region(t,owner,&dir,fresh_region(1))
		trace_request[slot] = {parked=50}
		testing.expect(t,begin_drain(task,{kind=.Terminated}))
		testing.expect(t,task.state == .Draining && task.budget.remaining == 100)
		testing.expect(t,trace_request[slot].parked == 0 && trace_pending[slot] == nil)
		done,_,_ := growth_step(owner,&dir)
		testing.expect(t,done && free_count == REUSE_POOL)
	}
}

when abi.BULK {
	@(test)
	repeated_stop_during_private_cleanup :: proc(t: ^testing.T) {
		if start_reuse(t) == nil { return }
		slot := len(tasks)-1
		task, owner := &tasks[slot], &growth_owners[slot]
		old, saved, id := task^, owner^, last_region
		defer { task^, owner^, last_region = old, saved, id }
		when TRACE_SCHEDULER {
			req, pending := trace_request[slot], trace_pending[slot]
			defer { trace_request[slot], trace_pending[slot] = req, pending }
		}
		task^, owner^ = {state=.Ready,budget={125_000,true}}, {}
		dir: Table
		r := run_region(t,owner,&dir,fresh_region(130))
		run_region(t,owner,&dir,change_region(r,abi.REGION_COMMIT,0,130))
		peers := [1]Task{{state=.Ready,budget={375_000,false}}}
		caller := &peers[0]
		stop := Cap{kind=.Task_Access,target=task,op=abi.TERMINATE}
		result := abi.Completion{kind=.Terminated}
		testing.expect_value(t, can_terminate(caller,stop), 0)
		testing.expect(t, begin_drain(task,result))
		caller.state, caller.peer = .Stopping, task
		testing.expect(t, !charge(caller,0,75_000))
		done,_,rc := growth_step(owner,&dir)
		if !testing.expect(t, !done && rc == 0) { return }
		work := owner.book.work
		other: Task
		testing.expect_value(t, can_terminate(&other,stop), abi.CLOSED)
		testing.expect_value(t, can_terminate(&other,Cap{kind=.Wait,shell_stop=true,target=task}), abi.CLOSED)
		testing.expect(t, task.state == .Draining && task.completion == result && owner.book.work == work)
		testing.expect(t, task.budget == Budget{125_000,true})
		for _ in 0..<64 {
			done,_,rc = growth_step(owner,&dir)
			if done { break }
		}
		testing.expect(t, done && rc == 0 && owner.book == nil && dir == Table{})
		testing.expect(t, free_count == REUSE_POOL && held_frames == 0)
		caller.caps[2] = Cap{kind=.Wait,target=task}
		notify_exit(task,result,peers[:])
		testing.expect(t, caller.state == .Ready && caller.peer == nil && caller.budget == Budget{300_000,false})
		testing.expect(t, task.state == .Exited && task.budget == Budget{} && task.completion == result)
		testing.expect_value(t, can_terminate(&other,stop), abi.CLOSED)
	}
}

when abi.BULK {
	@(test)
	sparse_drain_skips_holes_without_skipping_frames :: proc(t: ^testing.T) {
		f := start_reuse(t)
		if f == nil { return }
		old := last_region
		defer last_region = old
		o: Growth_Owner
		dir: Table
		r := run_region(t,&o,&dir,fresh_region(64*512))
		// Force the first and last entry, adjacent runs, and all positions
		// near a scan boundary. Each live entry must be retired exactly once.
		for i in 0..<64 {
			for j in ([4]int{0,63+i,127+i,511}) {
				r = run_region(t,&o,&dir,change_region(r,abi.REGION_COMMIT,i*512+j,1))
			}
		}
		testing.expect(t,r.data==256 && r.leaves==64 && r.directories==1)
		drain_growth(o.book)
		steps := 0
		for o.book != nil && steps < 600 {
			live := o.book.data
			done,_,rc := growth_step(&o,&dir)
			left := o.book.data if !done else 0
			testing.expect(t,rc==0 && live>=left && live-left<=OBJECT_STEP_PAGES)
			steps += 1
		}
		// Hosted steps have a work cap and no clock. A per-hole dispatch
		// loop takes over 500 steps on this same reservation.
		testing.expectf(t,steps<=32,"unexpected sparse drain step count %v",steps)
		testing.expect(t,o.book==nil && dir==Table{} && free_count==REUSE_POOL)
	}
}
