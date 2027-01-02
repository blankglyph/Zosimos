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
	// Built from the reservation, this buffer leaves exactly its own cost
	// outside the owner's credit. A loan has to hold all of it.
	LOAN_PAGES :: 323
	LOAN_COST :: 324 // One leaf table covers 323 data pages.
	LOAN_CREDIT :: 376 // What stays with the owner.
	LOAN_FREE :: 700
	#assert(LOAN_COST+LOAN_CREDIT == REUSE_LIMIT && LOAN_COST+LOAN_FREE == REUSE_POOL && LOAN_FREE-LOAN_CREDIT == LOAN_COST)
	// The same loan from an owner that also pays for its own address space.
	SPACE_COST :: 5 // Four tables and the page that holds its message.
	SPACE_CREDIT :: 371 // What stays with that owner.
	SPACE_FREE :: 695
	#assert(SPACE_COST+SPACE_CREDIT == LOAN_CREDIT && SPACE_COST+SPACE_FREE == LOAN_FREE)
	REUSE_PATTERN :: u64(0xa5a5a5a5_a5a5a5a5)
	READ_PATTERN :: u64(0x0ead_0000) // Plus the page index, so that no two pages of a buffer match.
	TAKEN_PATTERN :: u64(0x7a7a7a7a_7a7a7a7a)
	REUSE_SENTINEL :: u64(0x5e47_0000) // Not present, so nothing may follow it.
	REUSE_REGIONS :: 3
	REGION :: 2<<20
	// Put every pool page above 4 GiB. Truncation must fail this fixture.
	REUSE_TOP :: (1<<32)+(256<<20)

	Reuse_Fixture :: struct {
		root, directory, pd: Table,
		aliases: [REUSE_REGIONS]Table,
		pool: [REUSE_POOL]Page,
		saved_list: [len(free_list)]u64,
		saved_count, saved_held, saved_unissued: int,
		saved_pd, saved_root: u64,
		saved_store: Object_Store,
		saved_loans: type_of(loans),
		child: Task, // bulk_store may point here until the globals are restored.
		child_pd: Table,
		child_credit: Reservation,
		peers: [2]Task, // An owner and its reader. Loans may point here too.
		peer_pages: [2]Peer,
		peer_pds: [2]Table,
	}
	#assert(offset_of(Reuse_Fixture, pool)%abi.PAGE == 0)
	#assert(size_of(Reuse_Fixture) <= REUSE_REGIONS*REGION && REUSE_COST <= REUSE_LIMIT && REUSE_LIMIT < REUSE_POOL)

	Reuse_Stop :: enum { Unprepared, First_Step, Leaf_Full, Leaf_Crossed, Complete }
	Reuse_Role :: enum { Unknown, Untouched, Taken, Space, Data, Leaf, Reused }

	// Ask for unused high addresses only. Older kernels ignore the flag and
	// may map elsewhere, so give such a mapping back.
	map_reuse_fixture :: proc() -> ^Reuse_Fixture {
		size := uint(size_of(Reuse_Fixture))
		for base := uintptr((1<<32)+(16<<20)); base+uintptr(size) <= REUSE_TOP; base += REGION {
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
		unissued, kernel_root = f.saved_unissued, f.saved_root
		free_count, held_frames, kernel_pd = f.saved_count, f.saved_held, f.saved_pd
		bulk_store, loans = f.saved_store, f.saved_loans
		linux.munmap(f, size_of(Reuse_Fixture))
	}

	// Replace the frame pool and the globals behind it for one case.
	start_reuse :: proc(t: ^testing.T) -> ^Reuse_Fixture {
		testing.set_fail_timeout(t, 5*time.Second) // Only a stall inside the kernel code gets this far.
		f := map_reuse_fixture()
		if !testing.expect(t, f != nil, "No private high host memory for the frame pool. This case did not run.") { return nil }
		f.saved_list = free_list
		f.saved_unissued, f.saved_root = unissued, kernel_root
		f.saved_count, f.saved_held, f.saved_pd = free_count, held_frames, kernel_pd
		f.saved_store, f.saved_loans = bulk_store, loans
		testing.cleanup(t, restore_reuse, f)

		first := u64(uintptr(f))/REGION
		unissued, kernel_root = 0, u64(uintptr(&f.root))
		f.root[DIRECT_SLOT] = u64(uintptr(&f.directory))|PRESENT|WRITABLE
		f.directory[kernel_root>>30] = u64(uintptr(&f.pd))|PRESENT|WRITABLE
		for &pt, i in f.aliases {
			f.pd[(first+u64(i))&511] = u64(uintptr(&pt))|PRESENT|WRITABLE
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

	// Released frames are the next ones reused. Their order is not checked.
	// Distinct members of the recorded set, as many as it holds, are the set.
	check_reused_frames :: proc(t: ^testing.T, f: ^Reuse_Fixture, owner: ^Space, roles: ^[REUSE_POOL]Reuse_Role, count: int, loc := #caller_location) -> bool {
		for n in 0..<count {
			frame := private_frame(owner)
			at := pool_index(f, frame)
			if !testing.expectf(t, at >= 0, "allocation %v returned %x", n, frame, loc=loc) { return false }
			role := roles[at]
			if !testing.expectf(t, role == .Data || role == .Leaf, "allocation %v returned %v frame %x", n, role, frame, loc=loc) { return false }
			roles[at] = .Reused
			if !testing.expectf(t, page_holds(&f.pool[at], 0), "%v frame %x not zeroed on reuse", role, frame, loc=loc) { return false }
			if !testing.expectf(t, direct_entry(frame)^ == frame|PRESENT|WRITABLE|NX, "alias of %v frame %x: %x", role, frame, direct_entry(frame)^, loc=loc) { return false }
		}
		return true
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

		if !check_reused_frames(t, f, &owner, &roles, used) { return }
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
	step_buffer :: proc(t: ^testing.T, control: Cap, o: ^Memory_Object, ticket, stop: int, pages: u64 = REUSE_PAGES) -> (rc: int, ok: bool) {
		pd := table(control.target.space.user_pd)
		visible := pd^
		for {
			before := o.pending
			rc = init_buffer(&tasks[0], control, pages, u64(ticket))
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

	// Record every frame through the owner's mapping and write its pages.
	record_buffer :: proc(t: ^testing.T, f: ^Reuse_Fixture, owner_pd: ^Table, first: int, leaves, pages: []u64, roles: ^[REUSE_POOL]Reuse_Role, loc := #caller_location) -> bool {
		for &frame, i in leaves {
			entry := owner_pd[first+i]
			frame = entry&ADDRESS
			at := pool_index(f, frame)
			if !testing.expectf(t, at >= 0 && roles[at] == .Unknown && entry == frame|BRANCH|NX, "owner directory entry %v: %x", first+i, entry, loc=loc) { return false }
			roles[at] = .Leaf
		}
		for &frame, i in pages {
			entry := table(leaves[i/len(Table)])[i%len(Table)]
			frame = entry&ADDRESS
			at := pool_index(f, frame)
			if !testing.expectf(t, at >= 0 && roles[at] == .Unknown && entry == frame|BRANCH|NX, "page entry %v: %x", i, entry, loc=loc) { return false }
			roles[at] = .Data
			fill_page(&f.pool[at], READ_PATTERN+u64(i))
		}
		return true
	}

	// The buffer still consists of the recorded frames and the owner's bytes.
	check_buffer_pages :: proc(t: ^testing.T, leaves, pages: []u64, loc := #caller_location) -> bool {
		for i in 0..<len(leaves)*len(Table) {
			entry := table(leaves[i/len(Table)])[i%len(Table)]
			if i >= len(pages) {
				if !testing.expectf(t, entry == 0, "page entry %v past the end: %x", i, entry, loc=loc) { return false }
				continue
			}
			frame := pages[i]
			if !testing.expectf(t, entry == frame|BRANCH|NX, "page entry %v: %x, expected frame %x", i, entry, frame, loc=loc) { return false }
			if !testing.expectf(t, direct_entry(frame)^ == frame|PRESENT|NX, "alias of page %v not read-only: %x", i, direct_entry(frame)^, loc=loc) { return false }
			if !testing.expectf(t, page_holds(cast(^Page)table(frame), READ_PATTERN+u64(i)), "page %v at %x changed during the read", i, frame, loc=loc) { return false }
		}
		return true
	}

	// The reader must keep the recorded frames, read-only, with the bytes that
	// the owner wrote. Compare every entry with an address checked on recording.
	check_live_read :: proc(t: ^testing.T, f: ^Reuse_Fixture, first: int, leaves, pages: []u64, loc := #caller_location) -> bool {
		for entry, i in f.peer_pds[1] {
			mapped := i >= first && i-first < len(leaves)
			want := leaves[i-first]|PRESENT|USER|NX if mapped else 0
			if !testing.expectf(t, entry == want, "reader directory entry %v: %x, expected %x", i, entry, want, loc=loc) { return false }
		}
		return check_buffer_pages(t, leaves, pages, loc)
	}

	// The reader's mapping and the loan are gone. The buffer's frames, and no
	// others, are free again.
	expect_read_retired :: proc(t: ^testing.T, f: ^Reuse_Fixture, count := REUSE_COST, loc := #caller_location) -> bool {
		testing.expect(t, f.peer_pds[1] == {}, "the reader still has a mapping", loc=loc)
		testing.expect(t, loans == {}, "a loan is still active", loc=loc)
		testing.expect(t, bulk_store.objects == {}, "the buffer or a grant is still active", loc=loc)
		testing.expect_value(t, held_frames, 0, loc=loc)
		testing.expect_value(t, free_count, count, loc=loc)
		return !testing.failed(t)
	}

	// End an owner while its reader holds the buffer, then take every other
	// frame. The reader's pages must survive until it replies late or exits.
	check_orphaned_read :: proc(t: ^testing.T, replies: bool) {
		f := start_reuse(t)
		if f == nil { return }
		bulk_store, loans = {}, {}
		owner, reader := request_pair(f.peers[:], &f.peer_pages[0], &f.peer_pages[1])
		owner_pd := &f.peer_pds[0]
		owner.space.user_pd, reader.space.user_pd = u64(uintptr(owner_pd)), u64(uintptr(&f.peer_pds[1]))

		// Init provisions the buffer while its owner is still being built.
		owner.state = .Building
		control := Cap{kind=.Control, target=owner}
		ticket := init_buffer(&tasks[0], control, REUSE_PAGES, 0)
		o := object_ticket(&bulk_store, &owner.space, ticket)
		if !testing.expectf(t, o != nil, "reservation failed: %v", ticket) { return }
		rc, ok := step_buffer(t, control, o, ticket, 0)
		if !ok || !testing.expect_value(t, rc, 0) { return }
		owner.state = .Ready

		first := o.first_pd
		leaves: [REUSE_COST-REUSE_PAGES]u64
		pages: [REUSE_PAGES]u64
		roles: [REUSE_POOL]Reuse_Role
		if !record_buffer(t, f, owner_pd, first, leaves[:], pages[:], &roles) { return }
		testing.expect_value(t, free_count, REUSE_POOL-REUSE_COST)

		// The waiting reader accepts at once and maps the buffer.
		reader.state = .Receiving
		h := submit_buffer(owner, 4)
		if !testing.expectf(t, h > 0 && reader.caller == owner, "submission was not accepted: %v", h) { return }
		if !testing.expect_value(t, read_buffer(reader, REUSE_PAGES), buffer_address(o)) { return }
		loan := &loans[buffer_slot(o)]
		testing.expect(t, loan.request == &owner.request && loan.reader == reader && loan.writer.write)
		testing.expect(t, owner_pd^ == {}, "the owner can still write during the read")
		if !check_live_read(t, f, first, leaves[:], pages[:]) { return }

		// Lose the owner in retire_task's order. Only the read remains.
		detach_loans(owner)
		detach_objects(&bulk_store, &owner.space)
		drop_request(owner, abi.slot_of(u64(h)))
		notify_exit(owner, {kind=.Faulted}, f.peers[:])
		grants: [len(o.mappings)]Object_Mapping
		grants[0] = {&reader.space, ticket+2, false}
		testing.expect(t, reader.abandoned && reader.caller == nil)
		testing.expect(t, o.owner == &loan.orphan && loan^ == Buffer_Loan{reader=reader}, "the loan still names its old owner")
		testing.expect(t, o.mappings == grants && owner_pd^ == {}, "a writer survived its owner")
		testing.expect_value(t, read_buffer(reader, REUSE_PAGES), abi.DENIED)
		testing.expect_value(t, held_frames, 0)
		testing.expect_value(t, free_count, REUSE_POOL-REUSE_COST)
		if testing.failed(t) || !check_live_read(t, f, first, leaves[:], pages[:]) { return }

		// Take and overwrite frames until the allocator refuses. Any frame of
		// the buffer in the free list would come up here.
		taken := 0
		for _ in 0..=REUSE_POOL {
			frame := alloc()
			if frame == 0 { break }
			at := pool_index(f, frame)
			if !testing.expectf(t, at >= 0, "allocation %v returned %x", taken, frame) { return }
			if !testing.expectf(t, roles[at] == .Unknown, "allocation %v took %v frame %x", taken, roles[at], frame) { return }
			roles[at] = .Taken
			fill_page(&f.pool[at], TAKEN_PATTERN)
			taken += 1
		}
		testing.expect_value(t, taken, REUSE_POOL-REUSE_COST)
		testing.expect_value(t, alloc(), 0)
		testing.expect_value(t, free_count, 0)
		if testing.failed(t) || !check_live_read(t, f, first, leaves[:], pages[:]) { return }

		// Finish the read with every other frame still taken. A reader that has
		// replied exits later, which must not refund the buffer again.
		if replies {
			testing.expect_value(t, reply(reader, 0, 0), abi.ABANDONED)
			testing.expect_value(t, reply(reader, 0, 0), abi.INVALID)
			if !expect_read_retired(t, f) { return }
		}
		detach_loans(reader)
		detach_objects(&bulk_store, &reader.space)
		notify_exit(reader, {kind=.Faulted}, f.peers[:])
		if !expect_read_retired(t, f) { return }

		ordinary: Space
		if !check_reused_frames(t, f, &ordinary, &roles, REUSE_COST) { return }
		testing.expect_value(t, alloc(), 0)
		testing.expect_value(t, free_count, 0)
		testing.expect_value(t, held_frames, 0)
		for role, at in roles {
			if role != .Taken { continue }
			if !testing.expectf(t, page_holds(&f.pool[at], TAKEN_PATTERN), "taken frame %v changed", at) { return }
		}
	}

	expect_frames :: proc(t: ^testing.T, credit: ^Reservation, free, held, own: int, loc := #caller_location) -> bool {
		ok := testing.expect_value(t, free_count, free, loc=loc)
		ok &= testing.expect_value(t, held_frames, held, loc=loc)
		return testing.expect_value(t, credit.held, own, loc=loc) && ok
	}

	// Lend a reserved owner's buffer with one frame too few, then with exactly
	// enough outside its credit. The owner stays alive and must regain write
	// access. The expected counts are independent of the kernel's accounting.
	check_exact_loan :: proc(t: ^testing.T, replies: bool) {
		f := start_reuse(t)
		if f == nil { return }
		bulk_store, loans = {}, {}
		owner, reader := request_pair(f.peers[:], &f.peer_pages[0], &f.peer_pages[1])
		owner_pd, reader_pd, credit := &f.peer_pds[0], &f.peer_pds[1], &f.child_credit
		owner.space.user_pd, reader.space.user_pd = u64(uintptr(owner_pd)), u64(uintptr(reader_pd))
		credit^ = {limit=REUSE_LIMIT, held=REUSE_LIMIT}
		owner.space.reservation = credit
		held_frames = REUSE_LIMIT

		owner.state = .Building
		control := Cap{kind=.Control, target=owner}
		ticket := init_buffer(&tasks[0], control, LOAN_PAGES, 0)
		o := object_ticket(&bulk_store, &owner.space, ticket)
		if !testing.expectf(t, o != nil, "reservation failed: %v", ticket) { return }
		rc, ok := step_buffer(t, control, o, ticket, 0, LOAN_PAGES)
		if !ok || !testing.expect_value(t, rc, 0) { return }
		owner.state = .Ready
		if !expect_frames(t, credit, LOAN_FREE, LOAN_CREDIT, LOAN_CREDIT) { return }

		first, address, writable := o.first_pd, buffer_address(o), owner_pd^
		leaves: [LOAN_COST-LOAN_PAGES]u64
		pages: [LOAN_PAGES]u64
		roles: [REUSE_POOL]Reuse_Role
		if !record_buffer(t, f, owner_pd, first, leaves[:], pages[:], &roles) { return }
		writer, reading: [len(o.mappings)]Object_Mapping
		writer[0] = {&owner.space, ticket+1, true}
		reading[0] = {&reader.space, ticket+2, false}
		if !testing.expect(t, o.mappings == writer) { return }

		reader.state = .Receiving
		h := submit_buffer(owner, 4)
		if !testing.expectf(t, h > 0 && reader.caller == owner, "submission was not accepted: %v", h) { return }
		loan := &loans[buffer_slot(o)]
		waiting := Buffer_Loan{writer=writer[0], request=&owner.request}
		testing.expect(t, loan^ == waiting && owner_pd^ == {} && o.mappings == {}, "the submission did not freeze the writer")

		// One competing frame leaves 323 for a hold of 324. The refusal must
		// change nothing, and the accepted request must stay usable.
		rival := alloc()
		at := pool_index(f, rival)
		if !testing.expectf(t, at >= 0 && roles[at] == .Unknown, "competing allocation returned %x", rival) { return }
		if !expect_frames(t, credit, LOAN_FREE-1, LOAN_CREDIT, LOAN_CREDIT) { return }
		testing.expect_value(t, read_buffer(reader, LOAN_PAGES), abi.NO_SPACE)
		testing.expect(t, loan^ == waiting, "a refused read changed the loan")
		testing.expect(t, reader_pd^ == {} && owner_pd^ == {} && o.mappings == {}, "a refused read changed a mapping")
		expect_frames(t, credit, LOAN_FREE-1, LOAN_CREDIT, LOAN_CREDIT)
		testing.expect(t, reader.caller == owner && !reader.abandoned)
		testing.expect_value(t, collect_request(owner, u64(h), 0), abi.WOULD_BLOCK)
		if testing.failed(t) || !check_buffer_pages(t, leaves[:], pages[:]) { return }
		release(rival)
		if !expect_frames(t, credit, LOAN_FREE, LOAN_CREDIT, LOAN_CREDIT) { return }

		// Now the hold takes the last frame outside the owner's credit. A
		// repeated read must not pay for it again.
		ordinary: Space
		lent := waiting
		lent.reader, lent.reserve = reader, LOAN_COST
		for want in ([2]int{address, abi.BUSY}) {
			testing.expect_value(t, read_buffer(reader, LOAN_PAGES), want)
			testing.expect(t, loan^ == lent, "unexpected loan record")
			testing.expect(t, o.owner == &owner.space, "the buffer changed owners during the read")
			testing.expect(t, o.mappings == reading, "expected only the reader's read-only grant")
			testing.expect(t, owner_pd^ == {}, "the owner can still write during the read")
			expect_frames(t, credit, LOAN_FREE, LOAN_FREE, LOAN_CREDIT)
			testing.expect_value(t, private_frame(&ordinary), 0)
			if testing.failed(t) || !check_live_read(t, f, first, leaves[:], pages[:]) { return }
		}

		// End the read by a reply or by losing the reader. A reader that has
		// replied exits later, which must not return the hold again.
		for exits in ([2]bool{false, true}) {
			if exits {
				detach_loans(reader)
				detach_objects(&bulk_store, &reader.space)
				notify_exit(reader, {kind=.Faulted}, f.peers[:])
			} else if replies {
				testing.expect_value(t, reply(reader, 0, 0), 0)
				testing.expect_value(t, reply(reader, 0, 0), abi.INVALID)
			} else { continue }
			testing.expect(t, reader_pd^ == {}, "the reader still has a mapping")
			testing.expect(t, loans == {}, "a loan is still active")
			testing.expect(t, o.owner == &owner.space && o.mappings == writer && owner_pd^ == writable, "the writer was not restored")
			expect_frames(t, credit, LOAN_FREE, LOAN_CREDIT, LOAN_CREDIT)
			if testing.failed(t) || !check_buffer_pages(t, leaves[:], pages[:]) { return }
		}
		testing.expect_value(t, collect_request(owner, u64(h), 0), 0)
		outcome := abi.Request_Result{.Replied, 0} if replies else abi.Request_Result{.Unknown, abi.CLOSED}
		testing.expect_value(t, request_result(owner)^, outcome)

		// An ordinary task can use the returned hold, all of it and no more.
		taken: [LOAN_COST]u64
		for &frame, n in taken {
			frame = private_frame(&ordinary)
			at = pool_index(f, frame)
			if !testing.expectf(t, at >= 0 && roles[at] == .Unknown, "allocation %v returned %x", n, frame) { return }
			roles[at] = .Taken
			fill_page(&f.pool[at], TAKEN_PATTERN)
		}
		testing.expect_value(t, private_frame(&ordinary), 0)
		expect_frames(t, credit, LOAN_CREDIT, LOAN_CREDIT, LOAN_CREDIT)
		if testing.failed(t) || !check_buffer_pages(t, leaves[:], pages[:]) { return }
		for frame in taken { release(frame) }

		detach_objects(&bulk_store, &owner.space)
		testing.expect(t, owner_pd^ == {} && loans == {}, "the owner still has a mapping or a loan")
		expect_refund(t, credit)
		if testing.failed(t) || !check_reused_frames(t, f, &owner.space, &roles, LOAN_COST) { return }
		expect_frames(t, credit, LOAN_FREE, LOAN_CREDIT, LOAN_CREDIT)
	}

	// End a reserved owner, address space included, while its reader holds the
	// buffer. Its whole credit must serve a replacement at once, without the
	// frames still being read. The expected counts are literals.
	check_reserved_orphan :: proc(t: ^testing.T, replies: bool) {
		f := start_reuse(t)
		if f == nil { return }
		bulk_store, loans = {}, {}
		owner, reader := request_pair(f.peers[:], &f.peer_pages[0], &f.peer_pages[1])
		credit := &f.child_credit
		reader.space.user_pd = u64(uintptr(&f.peer_pds[1]))
		credit^ = {limit=REUSE_LIMIT, held=REUSE_LIMIT}
		held_frames = REUSE_LIMIT

		// Give the owner real tables and a real message page from the pool. They
		// replace the fixture's, which destroy_space must never release.
		request := message(owner)^
		owner.space = {reservation=credit}
		if !testing.expect(t, new_space(&owner.space, false), "no address space for the owner") { return }
		roles: [REUSE_POOL]Reuse_Role
		tables := [4]u64{owner.space.root, owner.space.directory, owner.space.user_pd, owner.space.leaves}
		for frame in tables {
			at := pool_index(f, frame)
			if !testing.expectf(t, at >= 0 && roles[at] == .Unknown, "owner table at %x", frame) { return }
			roles[at] = .Space
		}
		if !testing.expect(t, map_page(&owner.space, abi.BUFFER, abi.R|abi.W, 0, 0), "no message page for the owner") { return }
		at := pool_index(f, buffer(owner))
		if !testing.expectf(t, at >= 0 && roles[at] == .Unknown, "owner message page at %x", buffer(owner)) { return }
		roles[at] = .Space
		entry := table(owner.space.leaves)[(abi.BUFFER-abi.USER_BASE)>>12]
		testing.expectf(t, entry == buffer(owner)|BRANCH|NX, "owner message entry: %x", entry)
		message(owner)^ = request
		if !expect_frames(t, credit, REUSE_POOL-SPACE_COST, REUSE_LIMIT-SPACE_COST, REUSE_LIMIT-SPACE_COST) { return }

		owner.state = .Building
		control := Cap{kind=.Control, target=owner}
		ticket := init_buffer(&tasks[0], control, LOAN_PAGES, 0)
		o := object_ticket(&bulk_store, &owner.space, ticket)
		if !testing.expectf(t, o != nil, "reservation failed: %v", ticket) { return }
		rc, ok := step_buffer(t, control, o, ticket, 0, LOAN_PAGES)
		if !ok || !testing.expect_value(t, rc, 0) { return }
		owner.state = .Ready
		if !expect_frames(t, credit, SPACE_FREE, SPACE_CREDIT, SPACE_CREDIT) { return }

		first, owner_pd := o.first_pd, table(owner.space.user_pd)
		leaves: [LOAN_COST-LOAN_PAGES]u64
		pages: [LOAN_PAGES]u64
		if !record_buffer(t, f, owner_pd, first, leaves[:], pages[:], &roles) { return }
		writer, reading: [len(o.mappings)]Object_Mapping
		writer[0] = {&owner.space, ticket+1, true}
		reading[0] = {&reader.space, ticket+2, false}
		if !testing.expect(t, o.mappings == writer) { return }

		// The read holds the last 324 frames outside the owner's credit.
		reader.state = .Receiving
		h := submit_buffer(owner, 4)
		if !testing.expectf(t, h > 0 && reader.caller == owner, "submission was not accepted: %v", h) { return }
		testing.expect(t, message(reader)^ == request, "the reader received another message")
		testing.expect_value(t, read_buffer(reader, LOAN_PAGES), buffer_address(o))
		loan := &loans[buffer_slot(o)]
		testing.expect(t, loan^ == Buffer_Loan{writer=writer[0], request=&owner.request, reader=reader, reserve=LOAN_COST}, "unexpected loan record")
		testing.expect(t, o.owner == &owner.space && o.mappings == reading, "expected only the reader's read-only grant")
		for pd, i in owner_pd^ {
			want := owner.space.leaves|BRANCH if i == 0 else 0
			if !testing.expectf(t, pd == want, "owner directory entry %v during the read: %x", i, pd) { return }
		}
		expect_frames(t, credit, SPACE_FREE, SPACE_FREE, SPACE_CREDIT)
		ordinary: Space
		testing.expect_value(t, private_frame(&ordinary), 0)
		if testing.failed(t) || !check_live_read(t, f, first, leaves[:], pages[:]) { return }

		// The overlap covers the buffer as soon as the owner detaches.
		// Only the five live address-space frames await destroy_space.
		orphaned :: proc(o: ^Memory_Object, loan: ^Buffer_Loan, reader: ^Task, reading: [len(o.mappings)]Object_Mapping) -> bool {
			return o.owner == &loan.orphan && o.mappings == reading && loan^ == Buffer_Loan{reader=reader}
		}
		detach_loans(owner)
		testing.expect(t, orphaned(o, loan, reader, reading), "the loan still names its old owner")
		if !expect_frames(t, credit, SPACE_FREE, SPACE_FREE, SPACE_FREE) { return }
		destroy_space(&owner.space)
		testing.expect(t, owner.space == {}, "the owner kept its address space")
		if !expect_frames(t, credit, REUSE_LIMIT, REUSE_LIMIT, REUSE_LIMIT) { return }
		drop_request(owner, abi.slot_of(u64(h)))
		notify_exit(owner, {kind=.Faulted}, f.peers[:])
		testing.expect(t, owner.state == .Free && owner.request == {}, "the owner's request survived it")
		testing.expect(t, reader.abandoned && reader.caller == nil)
		testing.expect(t, orphaned(o, loan, reader, reading), "a writer or request survived its owner")
		testing.expect_value(t, read_buffer(reader, LOAN_PAGES), abi.DENIED)
		testing.expect_value(t, private_frame(&ordinary), 0)
		expect_frames(t, credit, REUSE_LIMIT, REUSE_LIMIT, REUSE_LIMIT)
		if testing.failed(t) || !check_live_read(t, f, first, leaves[:], pages[:]) { return }

		// A replacement with the same reservation can spend all of it now. That
		// takes every frame except the buffer's, the old owner's five included.
		replacement := Space{reservation=credit}
		for n in 0..<REUSE_LIMIT {
			frame := private_frame(&replacement)
			at = pool_index(f, frame)
			if !testing.expectf(t, at >= 0, "replacement allocation %v returned %x", n, frame) { return }
			role := roles[at]
			if !testing.expectf(t, role == .Unknown || role == .Space, "replacement allocation %v took %v frame %x", n, role, frame) { return }
			if !testing.expectf(t, page_holds(&f.pool[at], 0), "%v frame %x not zeroed for the replacement", role, frame) { return }
			if !testing.expectf(t, direct_entry(frame)^ == frame|PRESENT|WRITABLE|NX, "alias of %v frame %x: %x", role, frame, direct_entry(frame)^) { return }
			roles[at] = .Taken
			fill_page(&f.pool[at], TAKEN_PATTERN)
		}
		testing.expect_value(t, private_frame(&replacement), 0)
		testing.expect_value(t, private_frame(&ordinary), 0)
		expect_frames(t, credit, 0, 0, 0)
		testing.expect(t, orphaned(o, loan, reader, reading), "the replacement changed the read")
		if testing.failed(t) || !check_live_read(t, f, first, leaves[:], pages[:]) { return }

		// Finish the read with the replacement still using its whole credit. A
		// reader that has replied exits later, which must refund nothing more.
		for exits in ([2]bool{false, true}) {
			if exits {
				detach_loans(reader)
				detach_objects(&bulk_store, &reader.space)
				notify_exit(reader, {kind=.Faulted}, f.peers[:])
				testing.expect(t, reader.state == .Free)
			} else if replies {
				testing.expect_value(t, reply(reader, 0, 0), abi.ABANDONED)
				testing.expect_value(t, reply(reader, 0, 0), abi.INVALID)
			} else { continue }
			testing.expect_value(t, credit.held, 0)
			if !expect_read_retired(t, f, LOAN_COST) { return }
		}

		// Exactly the buffer's frames came back, for anyone. None of them
		// belongs to the replacement, whose own frames nobody has touched.
		testing.expect_value(t, private_frame(&replacement), 0)
		if !check_reused_frames(t, f, &ordinary, &roles, LOAN_COST) { return }
		testing.expect_value(t, private_frame(&ordinary), 0)
		expect_frames(t, credit, 0, 0, 0)
		for role, i in roles {
			if role != .Taken { continue }
			if !testing.expectf(t, page_holds(&f.pool[i], TAKEN_PATTERN), "replacement frame %v changed", i) { return }
		}
	}

	@(test)
	late_reply_returns_a_reserved_orphan :: proc(t: ^testing.T) { check_reserved_orphan(t, true) }

	@(test)
	reader_exit_returns_a_reserved_orphan :: proc(t: ^testing.T) { check_reserved_orphan(t, false) }

	@(test)
	reply_returns_an_exact_loan_hold :: proc(t: ^testing.T) { check_exact_loan(t, true) }

	@(test)
	reader_exit_returns_an_exact_loan_hold :: proc(t: ^testing.T) { check_exact_loan(t, false) }

	@(test)
	late_reply_returns_an_orphaned_buffer :: proc(t: ^testing.T) { check_orphaned_read(t, true) }

	@(test)
	reader_exit_returns_an_orphaned_buffer :: proc(t: ^testing.T) { check_orphaned_read(t, false) }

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

	// A reserved producer may need several turns to retire while a reader
	// still holds its buffer. Keep the replacement funded on every turn.
	check_loan_during_drain :: proc(t: ^testing.T, prepaid, early, populated: bool) {
		f := start_reuse(t)
		if f == nil { return }
		old_id := last_region
		defer last_region = old_id
		bulk_store, loans = {}, {}
		owner, reader := request_pair(f.peers[:], &f.peer_pages[0], &f.peer_pages[1])
		// Leave room in the test pool for the producer's private pages.
		LIMIT :: 600
		credit := &f.child_credit
		credit^ = {limit=LIMIT, held=LIMIT}
		held_frames = LIMIT
		reader.space.user_pd = u64(uintptr(&f.peer_pds[1]))
		reader_credit := Reservation{limit=LOAN_COST, held=LOAN_COST}
		if prepaid {
			reader.space.reservation = &reader_credit
			held_frames += LOAN_COST
		}
		request := message(owner)^
		owner.space = {reservation=credit}
		if !testing.expect(t, new_space(&owner.space, false)) { return }
		if !testing.expect(t, map_page(&owner.space, abi.BUFFER, abi.R|abi.W, 0, 0)) { return }
		message(owner)^ = request
		owner.state = .Building
		control := Cap{kind=.Control, target=owner}
		ticket := init_buffer(&tasks[0], control, LOAN_PAGES, 0)
		o := object_ticket(&bulk_store, &owner.space, ticket)
		if !testing.expect(t, o != nil) { return }
		rc, ok := step_buffer(t, control, o, ticket, 0, LOAN_PAGES)
		if !ok || !testing.expect_value(t, rc, 0) { return }
		owner.state = .Ready
		acct: Growth_Owner
		dir := table(owner.space.directory)
		r := run_region(t, &acct, dir, fresh_region(65))
		growth := 1 // An empty reservation still needs a ledger.
		if populated {
			r = run_region(t, &acct, dir, change_region(r, abi.REGION_COMMIT, 0, 65))
			growth += 65+2 // Data, directory and leaf.
		}
		reader.state = .Receiving
		handle := submit_buffer(owner, 4)
		if !testing.expect(t, handle > 0) { return }
		if !testing.expect_value(t, read_buffer(reader, LOAN_PAGES), buffer_address(o)) { return }
		loan := &loans[buffer_slot(o)]
		testing.expect_value(t, loan.reader_credit, LOAN_COST if prepaid else 0)
		testing.expect_value(t, loan.reserve, 0 if prepaid else LOAN_COST)
		for alloc() != 0 {}
		held := LIMIT-SPACE_COST
		testing.expect(t, free_count == held && held_frames == held)

		// Follow retirement order using the memory and request operations
		// directly. The hosted fixture has no device or interrupt handles.
		detach_loans(owner)
		drain_growth(acct.book)
		drop_request(owner, abi.slot_of(u64(handle)))
		testing.expect(t, reader.abandoned && reader.caller == nil && loan.reader == reader)
		testing.expect(t, credit.held == held && held_frames == held && free_count == held)
		// Even the first frame of a competing reservation must be refused.
		rival: Growth_Owner
		_, status := reserve_region(&rival, fresh_region(1))
		if !testing.expect_value(t, status, abi.REGION_BACKING) { return }
		if early {
			testing.expect_value(t, reply(reader, 0, 0), abi.ABANDONED)
			if prepaid { held += LOAN_COST }
		}
		testing.expect_value(t, free_count, LIMIT-SPACE_COST+(LOAN_COST if early else 0))
		testing.expect_value(t, held_frames, held)
		testing.expect_value(t, credit.held, LIMIT-SPACE_COST)
		if prepaid { testing.expect_value(t, reader_credit.held, LOAN_COST if early else 0) }
		// Each missing directory costs one iteration. In the populated
		// case one directory and one leaf each expand to 512 entries.
		units := int((GROW_END-GROW_BASE)/GROW_SPAN)
		if populated { units += 2*(len(Table)-1) }
		max_steps := (units+OBJECT_STEP_PAGES-1)/OBJECT_STEP_PAGES
		steps := 0
		for acct.book != nil {
			steps += 1
			if !testing.expect(t, steps <= max_steps) { return }
			done, _, result := growth_step(&acct, dir)
			testing.expect(t, result == 0 && done == (acct.book == nil))
			remaining := 0
			if g := acct.book; g != nil { remaining = 1+g.data+g.leaves+g.directories }
			testing.expect_value(t, free_count, LIMIT-SPACE_COST+growth-remaining+(LOAN_COST if early else 0))
			testing.expect(t, held_frames == held && held_frames <= free_count)
			testing.expect_value(t, credit.held, LIMIT-SPACE_COST)
			testing.expect(t, (loan.reader == reader) == !early)
		}
		if populated { testing.expect(t, steps > 1) }
		destroy_space(&owner.space)
		notify_exit(owner, {kind=.Faulted}, f.peers[:])
		testing.expect(t, owner.state == .Free && credit.held == LIMIT)
		testing.expect_value(t, held_frames, held+SPACE_COST)
		testing.expect_value(t, free_count, LIMIT+growth+(LOAN_COST if early else 0))

		// Spend the full replacement reservation before a late reader replies.
		replacement := Space{reservation=credit}
		for _ in 0..<LIMIT {
			if !testing.expect(t, private_frame(&replacement) != 0) { return }
		}
		if !early { testing.expect_value(t, reply(reader, 0, 0), abi.ABANDONED) }
		testing.expect_value(t, reply(reader, 0, 0), abi.INVALID)
		testing.expect(t, loans == {} && credit.held == 0)
		testing.expect_value(t, held_frames, LOAN_COST if prepaid else 0)
		if prepaid { testing.expect_value(t, reader_credit.held, LOAN_COST) }
		testing.expect_value(t, free_count, growth+LOAN_COST)
	}

	@(test)
	reserved_restart_survives_private_drain :: proc(t: ^testing.T) {
		for prepaid in ([2]bool{false, true}) {
			for early in ([2]bool{false, true}) {
				for populated in ([2]bool{false, true}) {
					check_loan_during_drain(t, prepaid, early, populated)
				}
			}
		}
	}
}
