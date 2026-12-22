#+build linux
package kernel

import "core:sys/linux"
import "core:testing"
import "core:time"
import "os:abi"

// Run the real preparation, cancellation and allocation paths over a private
// pool of host pages. Page tables are plain host data here, so these tests
// check the entries the kernel writes, never hardware enforcement.
when abi.BULK {
	REUSE_PAGES :: 600
	REUSE_COST :: 602 // Two leaf tables cover 600 data pages.
	REUSE_LIMIT :: 700 // A reserved owner's credit, larger than one buffer.
	REUSE_POOL :: 1024
	REUSE_PATTERN :: u64(0xa5a5a5a5_a5a5a5a5)
	REUSE_SENTINEL :: u64(0x5e47_0000) // Not present, so nothing may follow it.
	REUSE_REGIONS :: 3
	REGION :: 2<<20
	// Stay below the smallest bound of physical memory, direct_entry's single
	// directory and the free list's 32-bit entries.
	REUSE_TOP :: min(abi.RAM_LIMIT, len(Table)*REGION, 1<<32)

	Reuse_Fixture :: struct {
		pd: Table,
		aliases: [REUSE_REGIONS]Table,
		pool: [REUSE_POOL]Page,
		saved_list: [len(free_list)]u32,
		saved_count, saved_held: int,
		saved_pd: u64,
		saved_store: Object_Store,
		child: Task, // bulk_store may point here until the globals are restored.
		child_pd: Table,
		child_credit: Reservation,
	}
	#assert(offset_of(Reuse_Fixture, pool)%abi.PAGE == 0)
	#assert(size_of(Reuse_Fixture) <= REUSE_REGIONS*REGION && REUSE_COST <= REUSE_LIMIT && REUSE_LIMIT < REUSE_POOL)

	Reuse_Stop :: enum { Unprepared, First_Step, Leaf_Full, Leaf_Crossed, Complete }
	Reuse_Role :: enum { Unknown, Untouched, Data, Leaf, Reused }

	// Ask for unused low addresses only. Older kernels ignore the flag and
	// may map elsewhere, so give such a mapping back.
	map_reuse_fixture :: proc() -> ^Reuse_Fixture {
		size := uint(size_of(Reuse_Fixture))
		for base := uintptr(16<<20); base+uintptr(size) <= REUSE_TOP; base += REGION {
			p, err := linux.mmap(base, size, {.READ, .WRITE}, {.PRIVATE, .ANONYMOUS, .FIXED_NOREPLACE})
			if err != .NONE { continue }
			if uintptr(p) == base { return cast(^Reuse_Fixture)p }
			linux.munmap(p, size)
		}
		return nil
	}

	// The runner calls this even after a memory fault in the kernel code. It
	// runs the last cleanup first, so each case restores what it found.
	restore_reuse :: proc(data: rawptr) {
		f := cast(^Reuse_Fixture)data
		free_list = f.saved_list
		free_count, held_frames, kernel_pd = f.saved_count, f.saved_held, f.saved_pd
		bulk_store = f.saved_store
		linux.munmap(f, size_of(Reuse_Fixture))
	}

	// Replace the frame pool and the globals behind it for one case.
	start_reuse :: proc(t: ^testing.T) -> ^Reuse_Fixture {
		testing.set_fail_timeout(t, 5*time.Second) // Only a stall inside the kernel code gets this far.
		f := map_reuse_fixture()
		if !testing.expect(t, f != nil, "No private low host memory for the frame pool. This case did not run.") { return nil }
		f.saved_list = free_list
		f.saved_count, f.saved_held, f.saved_pd = free_count, held_frames, kernel_pd
		f.saved_store = bulk_store
		testing.cleanup(t, restore_reuse, f)

		first := u64(uintptr(f))/REGION
		for &pt, i in f.aliases {
			f.pd[first+u64(i)] = u64(uintptr(&pt))|PRESENT|WRITABLE
			for &entry, j in pt { entry = ((first+u64(i))*REGION+u64(j)*abi.PAGE)|PRESENT|WRITABLE|NX }
		}
		free_count, held_frames, kernel_pd = 0, 0, u64(uintptr(&f.pd))
		for &page in f.pool {
			fill_page(&page, REUSE_PATTERN)
			release(u64(uintptr(&page)))
		}
		return f
	}

	// Every step must prepare something, or its caller would repeat it forever.
	// Stop at the first one that does not.
	check_step :: proc(t: ^testing.T, o: ^Memory_Object, before, rc: int, loc := #caller_location) -> bool {
		if !testing.expectf(t, rc == 0 || rc == abi.WOULD_BLOCK, "unexpected status %v with %v pages pending", rc, before, loc=loc) { return false }
		if !testing.expectf(t, o.pending >= 0 && o.pending < before, "status %v without progress, pending %v -> %v", rc, before, o.pending, loc=loc) { return false }
		return testing.expectf(t, (rc == 0) == (o.pending == 0), "status %v with %v pages pending", rc, o.pending, loc=loc)
	}

	// Validate before any frame becomes a pointer.
	pool_index :: proc(f: ^Reuse_Fixture, frame: u64) -> int {
		base := u64(uintptr(&f.pool))
		if frame < base || frame >= base+size_of(f.pool) || frame%abi.PAGE != 0 { return -1 }
		return int((frame-base)/abi.PAGE)
	}

	page_holds :: proc(page: ^Page, word: u64) -> bool {
		for w in (cast(^Table)page)^ { if w != word { return false } }
		return true
	}

	fill_page :: proc(page: ^Page, word: u64) {
		for &w in (cast(^Table)page)^ { w = word }
	}

	check_reuse :: proc(t: ^testing.T, stop: Reuse_Stop, reserved: bool) {
		f := start_reuse(t)
		if f == nil { return }

		// Reserved credit is held before and after. An ordinary owner holds
		// frames only while its ticket exists.
		credit := REUSE_LIMIT if reserved else 0
		other := credit-REUSE_COST if reserved else 0
		reservation := Reservation{limit=credit, held=credit}
		directory: Table
		owner := Space{user_pd=u64(uintptr(&directory))}
		if reserved { owner.reservation = &reservation }
		held_frames = credit

		store: Object_Store
		id := reserve_object(&store, &owner, REUSE_PAGES, true)
		o := object_ticket(&store, &owner, id)
		if !testing.expectf(t, o != nil, "reservation failed: %v", id) { return }
		testing.expect_value(t, held_frames, other+REUSE_COST)
		testing.expect_value(t, reservation.held, other)
		testing.expect_value(t, free_count, REUSE_POOL)

		goal := [Reuse_Stop]int{
			.Unprepared=0, .First_Step=1, .Leaf_Full=len(Table), .Leaf_Crossed=len(Table)+1, .Complete=REUSE_PAGES,
		}
		for o.pages-o.pending < goal[stop] {
			before := o.pending
			rc := prepare_object(o)
			if !check_step(t, o, before, rc) { return }
		}
		prepared := o.pages-o.pending
		switch stop {
		case .Unprepared, .Leaf_Full, .Complete: testing.expect_value(t, prepared, goal[stop])
		case .First_Step: testing.expect_value(t, prepared, OBJECT_STEP_PAGES)
		case .Leaf_Crossed: testing.expect(t, prepared > len(Table) && prepared < REUSE_PAGES)
		}
		tables := (prepared+len(Table)-1)/len(Table)
		used := prepared+tables
		testing.expect_value(t, held_frames, other+REUSE_COST-used)
		testing.expect_value(t, free_count, REUSE_POOL-used)

		// Name every frame from the leaves, then check that the free list
		// holds exactly the others.
		roles: [REUSE_POOL]Reuse_Role
		for i in 0..<tables {
			at := pool_index(f, o.leaves[i])
			if !testing.expectf(t, at >= 0 && roles[at] == .Unknown, "leaf %v: %x", i, o.leaves[i]) { return }
			roles[at] = .Leaf
			for entry, j in table(o.leaves[i])^ {
				if i*len(Table)+j >= prepared {
					if !testing.expectf(t, entry == 0, "leaf %v entry %v past the prefix: %x", i, j, entry) { return }
					continue
				}
				frame := entry&ADDRESS
				at = pool_index(f, frame)
				if !testing.expectf(t, at >= 0 && roles[at] == .Unknown, "leaf %v entry %v: %x", i, j, entry) { return }
				roles[at] = .Data
				if !testing.expectf(t, entry == frame|BRANCH|NX, "leaf %v entry %v: %x", i, j, entry) { return }
				if !testing.expectf(t, direct_entry(frame)^ == frame|PRESENT|NX, "alias of %x not read-only: %x", frame, direct_entry(frame)^) { return }
				if !testing.expectf(t, page_holds(&f.pool[at], 0), "prepared frame %x not zeroed", frame) { return }
				// Stand in for contents an owner leaves behind.
				fill_page(&f.pool[at], REUSE_PATTERN)
			}
		}
		for entry in free_list[:free_count] {
			at := pool_index(f, u64(entry))
			if !testing.expectf(t, at >= 0 && roles[at] == .Unknown, "free entry during preparation: %x", entry) { return }
			roles[at] = .Untouched
		}

		destroy_object(o)
		testing.expect(t, o^ == {})
		testing.expect_value(t, held_frames, credit)
		testing.expect_value(t, reservation.held, credit)
		if !testing.expect_value(t, free_count, REUSE_POOL) { return }

		// Released frames are the next ones reused. Their order is not checked.
		// Distinct members of the recorded set, as many as it holds, are the set.
		for n in 0..<used {
			frame := private_frame(&owner)
			at := pool_index(f, frame)
			if !testing.expectf(t, at >= 0, "allocation %v returned %x", n, frame) { return }
			role := roles[at]
			if !testing.expectf(t, role == .Data || role == .Leaf, "allocation %v returned %v frame %x", n, role, frame) { return }
			roles[at] = .Reused
			if !testing.expectf(t, page_holds(&f.pool[at], 0), "%v frame %x not zeroed on reuse", role, frame) { return }
			if !testing.expectf(t, direct_entry(frame)^ == frame|PRESENT|WRITABLE|NX, "alias of %v frame %x: %x", role, frame, direct_entry(frame)^) { return }
		}
		testing.expect_value(t, free_count, REUSE_POOL-used)
		testing.expect_value(t, held_frames, credit-used if reserved else 0)
		testing.expect_value(t, reservation.held, credit-used if reserved else 0)

		// The rest of the free list is plain, complete and never written.
		for entry in free_list[:free_count] {
			at := pool_index(f, u64(entry))
			if !testing.expectf(t, at >= 0 && roles[at] == .Untouched, "free entry after reuse: %x", entry) { return }
			roles[at] = .Reused
			if !testing.expectf(t, page_holds(&f.pool[at], REUSE_PATTERN), "untouched frame %x changed", entry) { return }
		}
	}

	// Repeat init's own call until at most `stop` pages are pending or it gives
	// a final answer. Until then the child must not see any of the buffer.
	step_buffer :: proc(t: ^testing.T, control: Cap, o: ^Memory_Object, ticket, stop: int) -> (rc: int, ok: bool) {
		pd := table(control.target.space.user_pd)
		visible := pd^
		for {
			before := o.pending
			rc = init_buffer(&tasks[0], control, REUSE_PAGES, u64(ticket))
			if rc != abi.WOULD_BLOCK {
				ok = testing.expectf(t, before <= OBJECT_STEP_PAGES, "status %v with %v pages pending", rc, before)
				return
			}
			if !check_step(t, o, before, rc) { return }
			if !testing.expectf(t, pd^ == visible && o.mappings == {}, "mapped with %v pages pending", o.pending) { return }
			if o.pending <= stop { return rc, true }
		}
	}

	expect_refund :: proc(t: ^testing.T, r: ^Reservation, loc := #caller_location) {
		testing.expect(t, bulk_store.objects == {}, "a buffer or its writer grant is still active", loc=loc)
		testing.expect_value(t, free_count, REUSE_POOL, loc=loc)
		testing.expect_value(t, held_frames, r.limit, loc=loc)
		testing.expect_value(t, r.held, r.limit, loc=loc)
	}

	// Occupy the second directory entry after the reservation has found both
	// empty. This is fault injection. It does not claim that a client can do it.
	check_refused_publication :: proc(t: ^testing.T, reserved: bool) {
		f := start_reuse(t)
		if f == nil { return }
		credit := REUSE_LIMIT if reserved else 0
		child, directory, reservation := &f.child, &f.child_pd, &f.child_credit
		child.state = .Building
		child.space.user_pd = u64(uintptr(directory))
		reservation^ = {limit=credit, held=credit}
		if reserved { child.space.reservation = reservation }
		held_frames = credit
		bulk_store = {last_id=40}
		control := Cap{kind=.Control, target=child}

		ticket := init_buffer(&tasks[0], control, REUSE_PAGES, 0)
		testing.expect_value(t, ticket, 41)
		o := object_ticket(&bulk_store, &child.space, ticket)
		if !testing.expect(t, o != nil && directory^ == {}, "reservation failed") { return }
		first := o.first_pd
		rc, ok := step_buffer(t, control, o, ticket, REUSE_PAGES-len(Table)-1)
		if !ok || !testing.expect_value(t, rc, abi.WOULD_BLOCK) { return }
		testing.expect(t, o.leaves[1] != 0 && directory^ == {})

		directory[first+1] = REUSE_SENTINEL
		rc, ok = step_buffer(t, control, o, ticket, 0)
		if !ok { return }
		testing.expect_value(t, rc, abi.BUSY)
		testing.expectf(t, directory[first] == 0, "first entry left mapped: %x", directory[first])
		testing.expectf(t, directory[first+1] == REUSE_SENTINEL, "conflicting entry replaced: %x", directory[first+1])
		directory[first+1] = 0
		testing.expect(t, directory^ == {})
		expect_refund(t, reservation)
		testing.expect_value(t, init_buffer(&tasks[0], control, REUSE_PAGES, u64(ticket)), abi.DENIED)
		if testing.failed(t) { return }

		// The refused ticket and its unused grant keep their numbers.
		again := init_buffer(&tasks[0], control, REUSE_PAGES, 0)
		testing.expect_value(t, again, ticket+2)
		o = object_ticket(&bulk_store, &child.space, again)
		if !testing.expect(t, o != nil, "retry was not reserved") { return }
		testing.expect_value(t, init_buffer(&tasks[0], control, REUSE_PAGES, u64(ticket)), abi.DENIED)
		rc, ok = step_buffer(t, control, o, again, 0)
		if !ok || !testing.expect_value(t, rc, 0) { return }

		// Follow the published entries as the child would, down to each page.
		grants: [len(o.mappings)]Object_Mapping
		grants[0] = {&child.space, again+1, true}
		testing.expect(t, o.mappings == grants)
		testing.expect_value(t, free_count, REUSE_POOL-REUSE_COST)
		testing.expect_value(t, held_frames, credit-REUSE_COST if reserved else 0)
		testing.expect_value(t, reservation.held, credit-REUSE_COST if reserved else 0)
		used, returned: [REUSE_POOL]bool
		for entry, i in directory^ {
			if i-first < 0 || i-first >= 2 {
				if !testing.expectf(t, entry == 0, "unrelated directory entry %v: %x", i, entry) { return }
				continue
			}
			at := pool_index(f, entry&ADDRESS)
			if !testing.expectf(t, at >= 0 && !used[at] && entry == entry&ADDRESS|PRESENT|WRITABLE|USER|NX, "directory entry %v: %x", i, entry) { return }
			used[at] = true
			for page, j in table(entry&ADDRESS)^ {
				if (i-first)*len(Table)+j >= REUSE_PAGES {
					if !testing.expectf(t, page == 0, "entry %v past the end: %x", j, page) { return }
					continue
				}
				at = pool_index(f, page&ADDRESS)
				if !testing.expectf(t, at >= 0 && !used[at] && page == page&ADDRESS|PRESENT|WRITABLE|USER|NX, "page entry %v: %x", j, page) { return }
				used[at] = true
				if !testing.expectf(t, page_holds(&f.pool[at], 0), "page %x not zeroed", page) { return }
			}
		}

		detach_objects(&bulk_store, &child.space)
		testing.expect(t, directory^ == {})
		testing.expect_value(t, bulk_store.last_id, again+1)
		expect_refund(t, reservation)

		// Equal counts could hide one lost and one duplicated frame.
		held_frames = 0
		for _ in 0..<REUSE_POOL {
			at := pool_index(f, alloc())
			if !testing.expect(t, at >= 0 && !returned[at], "a frame was lost or freed twice") { return }
			returned[at] = true
		}
	}

	@(test)
	refused_publication_rolls_back_and_retries :: proc(t: ^testing.T) {
		for reserved in ([2]bool{false, true}) { check_refused_publication(t, reserved) }
	}

	@(test)
	cancel_before_preparation_returns_the_charge :: proc(t: ^testing.T) {
		for reserved in ([2]bool{false, true}) { check_reuse(t, .Unprepared, reserved) }
	}

	@(test)
	cancel_after_one_step_reuses_exact_frames :: proc(t: ^testing.T) {
		for reserved in ([2]bool{false, true}) { check_reuse(t, .First_Step, reserved) }
	}

	@(test)
	cancel_at_leaf_boundary_reuses_exact_frames :: proc(t: ^testing.T) {
		for reserved in ([2]bool{false, true}) { check_reuse(t, .Leaf_Full, reserved) }
	}

	@(test)
	cancel_past_leaf_boundary_reuses_exact_frames :: proc(t: ^testing.T) {
		for reserved in ([2]bool{false, true}) { check_reuse(t, .Leaf_Crossed, reserved) }
	}

	@(test)
	completed_object_reuses_exact_frames :: proc(t: ^testing.T) {
		for reserved in ([2]bool{false, true}) { check_reuse(t, .Complete, reserved) }
	}
}
