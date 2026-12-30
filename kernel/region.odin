package kernel

import "os:abi"
import "base:intrinsics"

// Only private, eager, writable, non-executable pages. No transfers, DMA,
// grants or kernel buffers may refer to this window. One running thread per
// address space. A kernel continuation excludes that thread until settlement.
GROW_BASE :: u64(4)<<30
GROW_END :: u64(36)<<30
GROW_SPAN :: u64(1)<<30
GROW_LEAF :: u64(2)<<20
GROW_LIMIT :: 16_384 // Ordinary frames per application, including its records.
#assert(GROW_END <= 1<<39 && GROW_BASE >= 1<<32)

Region :: struct {
	id, revision, base, bytes, pages: u64,
}

Growth_Phase :: enum { Idle, Check, Prepare, Remove, Inspect, Drain }
Growth_Work :: struct {
	phase: Growth_Phase,
	region: ^Region,
	ticket, expected, first, next, end: u64,
	cost, held: int,
	changed, committed, readable, writable: u64,
	release: bool,
}

Growth :: struct {
	frame, owner: u64,
	records, directories, leaves, data: int,
	regions: [48]Region,
	work: Growth_Work,
	// Diagnostic samples reuse the scheduler clock reads.
	steps, longest_ns, prepare_ns, remove_ns: int,
}
#assert(size_of(Growth) <= abi.PAGE)

// Only an association lives in the task table. Identities never derive
// from a slot, address, label, handle or launch reservation.
Growth_Owner :: struct {
	account, avoid: u64,
	book: ^Growth,
}
growth_owners: [len(tasks)]Growth_Owner
last_region: u64

valid_extent :: proc "contextless" (q: abi.Region_Request) -> int {
	if q.bytes == 0 || q.bytes%abi.PAGE != 0 || q.offset != 0 || q.id != 0 || q.revision != 0 ||
	   q.alignment < abi.PAGE || q.alignment&(q.alignment-1) != 0 { return abi.INVALID }
	if q.alignment > GROW_SPAN { return abi.REGION_UNSUPPORTED }
	if q.bytes > GROW_SPAN { return abi.REGION_LIMIT }
	return 0
}

// First fit over bounded records. Try another gap or one more alignment
// unit before reusing the last released base. No walk over reserved pages.
place_region :: proc "contextless" (g: ^Growth, bytes, alignment, avoid: u64) -> u64 {
	for pass in 0..<2 {
		at := GROW_BASE
		for at <= GROW_END-bytes {
			if pass == 0 && at == avoid { at += alignment; continue }
			next := at
			if g != nil {
				for r in g.regions {
					if r.id != 0 && r.base < at+bytes && at < r.base+r.bytes {
						next = max(next,(r.base+r.bytes+alignment-1)&~(alignment-1))
					}
				}
			}
			if next == at { return at }
			at = next
		}
		if avoid == 0 { break }
	}
	return 0
}

reserve_region :: proc "contextless" (owner: ^Growth_Owner, q: abi.Region_Request) -> (^Region, int) {
	if rc := valid_extent(q); rc != 0 { return nil,rc }
	g := owner.book
	if last_region == max(u64) || g != nil && g.records == len(g.regions) { return nil,abi.REGION_RECORDS }
	base := place_region(g,q.bytes,q.alignment,owner.avoid)
	if base == 0 { return nil,abi.REGION_GAP }
	if g == nil {
		frame := alloc()
		if frame == 0 { return nil,abi.REGION_BACKING }
		g = cast(^Growth)uintptr(ram_address(frame))
		owner.book = g
		if owner.account == 0 { owner.account = last_region+1 }
		g.frame, g.owner = frame, owner.account
	}
	for &r in g.regions {
		if r.id != 0 { continue }
		last_region += 1
		r = {id=last_region,revision=1,base=base,bytes=q.bytes}
		g.records += 1
		return &r,0
	}
	growth_fault("region record balance")
}

region_result :: proc "contextless" (g: ^Growth, r: ^Region) -> abi.Region_Result {
	if g == nil || r == nil { return {} }
	return {id=r.id, revision=r.revision, base=r.base, bytes=r.bytes, account=g.owner,
	        records=1, directories=u64(g.directories), leaves=u64(g.leaves), data=u64(g.data)}
}

// The ticket (lifetime, captured revision) never leaves this synchronous
// call. No queued or user-supplied continuations exist. The cursor advances
// only in the owner's scheduler turn.
start_region :: proc "contextless" (owner: ^Growth_Owner, q: abi.Region_Request) -> (abi.Region_Result, int) {
	g := owner.book
	if g != nil && g.work.phase != .Idle { return {},abi.BUSY }
	if q.op == abi.REGION_RESERVE {
		r, rc := reserve_region(owner,q)
		return region_result(owner.book,r),rc
	}
	if q.op < abi.REGION_COMMIT || q.op > abi.REGION_QUERY { return {},abi.REGION_UNSUPPORTED }
	if g == nil || q.id == 0 { return {},abi.REGION_STALE }
	for &r in g.regions {
		if r.id != q.id { continue }
		if q.revision != r.revision { return region_result(g,&r),abi.REGION_STALE }
		if q.alignment != 0 { return {},abi.INVALID }
		size := q.bytes
		if q.op == abi.REGION_RELEASE {
			if q.offset != 0 || size != 0 { return {},abi.INVALID }
			size = r.bytes
		}
		if size == 0 || size%abi.PAGE != 0 || q.offset%abi.PAGE != 0 ||
		   size > r.bytes || q.offset > r.bytes-size { return {},abi.INVALID }
		first := r.base+q.offset
		job := Growth_Work{region=&r,ticket=r.id,expected=r.revision,first=first,next=first,end=first+size}
		switch q.op {
		case abi.REGION_COMMIT:
			// Reserve one remaining revision per possible nonempty return.
			if max(u64)-r.revision <= r.pages+size/abi.PAGE { return {},abi.REGION_LIMIT }
			job.phase = .Check
			job.cost = int(size/abi.PAGE)
		case abi.REGION_QUERY: job.phase = .Inspect
		case:
			job.phase = .Remove
			job.release = q.op == abi.REGION_RELEASE
		}
		g.work = job
		return {},0
	}
	return {},abi.REGION_STALE
}

growth_fault :: proc "contextless" (reason: string) -> ! {
	when ODIN_OS == .Freestanding { panic_kernel(reason) }
	else { intrinsics.trap() }
}

next_boundary :: proc "contextless" (at, span, end: u64) -> u64 {
	return min((at &~ (span-1))+span, end)
}

empty_table :: proc "contextless" (entries: ^Table) -> bool {
	for e in entries^ { if e != 0 { return false } }
	return true
}

// Advance over one live entry or one absent leaf. Count an absent directory
// once, even for an unaligned start and a range crossing a GiB boundary.
inspect_growth :: proc "contextless" (directory: ^Table, w: ^Growth_Work) -> bool {
	at := w.next
	pd := directory[at>>30]
	pt: u64
	if pd != 0 { pt = table(pd&ADDRESS)[at>>21&511] }
	if pt == 0 {
		if w.phase == .Check {
			if pd == 0 && (at == w.first || at%GROW_SPAN == 0) { w.cost += 1 }
			w.cost += 1
		}
		w.next = next_boundary(at,GROW_LEAF,w.end)
		return true
	}
	pte := table(pt&ADDRESS)[at>>12&511]
	if pte&PRESENT != 0 {
		if w.phase == .Check { return false }
		w.committed += 1
		rights := pd & pt & pte
		if rights&(PRESENT|USER) == PRESENT|USER {
			w.readable += 1
			if rights&WRITABLE != 0 { w.writable += 1 }
		}
	}
	w.next += abi.PAGE
	return true
}

growth_frame :: proc "contextless" (w: ^Growth_Work) -> u64 {
	if w.held <= 0 { growth_fault("growth credit exhausted") }
	w.held -= 1
	held_frames -= 1
	frame := alloc()
	if frame == 0 { growth_fault("growth credit lost") }
	return frame
}

// The single writer and the complete hold make every insertion infallible.
// A killed preparation is drained through the same sparse walk as live data.
growth_directory_entry :: proc "contextless" (directory: ^Table, g: ^Growth) -> ^u64 {
	w := &g.work
	at := w.next
	pd := &directory[at>>30]
	if pd^ == 0 {
		pd^ = growth_frame(w)|BRANCH|NX
		g.directories += 1
	}
	return &table(pd^&ADDRESS)[at>>21&511]
}

growth_leaf_entry :: proc "contextless" (directory: ^Table, g: ^Growth) -> ^u64 {
	w := &g.work
	at := w.next
	pt := growth_directory_entry(directory,g)
	if pt^ == 0 {
		pt^ = growth_frame(w)|BRANCH|NX
		g.leaves += 1
	}
	return &table(pt^&ADDRESS)[at>>12&511]
}

prepare_growth :: proc "contextless" (directory: ^Table, g: ^Growth) {
	w := &g.work
	pte := growth_leaf_entry(directory,g)
	if pte^ != 0 { growth_fault("growth overlap") }
	pte^ = growth_frame(w)|BRANCH|NX
	g.data += 1
	w.changed += 1
	w.next += abi.PAGE
}

// The owner cannot run. CR3 was switched to the kernel root before the
// step, invalidating all private translations on this single CPU. No PCID,
// global user mappings or other holders of these private frames exist.
remove_growth :: proc "contextless" (directory: ^Table, g: ^Growth) {
	w := &g.work
	at := w.next
	pd := &directory[at>>30]
	dir_end := next_boundary(at,GROW_SPAN,w.end)
	if pd^ == 0 { w.next = dir_end; return }
	branch := table(pd^&ADDRESS)
	pt := &branch[at>>21&511]
	leaf_end := next_boundary(at,GROW_LEAF,w.end)
	if pt^ == 0 {
		w.next = leaf_end
	} else {
		leaf := table(pt^&ADDRESS)
		pte := &leaf[at>>12&511]
		if pte^ != 0 {
			frame := pte^&ADDRESS
			pte^ = 0
			release(frame)
			g.data -= 1
			w.changed += 1
		}
		w.next += abi.PAGE
		if w.phase == .Drain {
			// The owner cannot resume. Skip up to 63 more
			// empty entries without crossing a leaf or retiring a second
			// data frame. Keep the ordinary step and clock checks outside.
			for _ in 1..<64 {
				if w.next == leaf_end || leaf[w.next>>12&511] != 0 { break }
				w.next += abi.PAGE
			}
		}
		if w.next == leaf_end {
			full := w.first <= at&~(GROW_LEAF-1) && leaf_end%GROW_LEAF == 0
			if full || empty_table(leaf) {
				frame := pt^&ADDRESS
				pt^ = 0
				release(frame)
				g.leaves -= 1
			}
		}
	}
	if w.next == dir_end {
		full := w.first <= at&~(GROW_SPAN-1) && dir_end%GROW_SPAN == 0
		if full || empty_table(branch) {
			frame := pd^&ADDRESS
			pd^ = 0
			release(frame)
			g.directories -= 1
		}
	}
}

drain_growth :: proc "contextless" (g: ^Growth) {
	held_frames -= g.work.held
	g.work = {phase=.Drain, first=GROW_BASE, next=GROW_BASE, end=GROW_END}
}

drop_growth :: proc "contextless" (owner: ^Growth_Owner) {
	g := owner.book
	if g.directories != 0 || g.leaves != 0 || g.data != 0 || g.work.held != 0 {
		growth_fault("growth ledger imbalance")
	}
	owner.book = nil
	release(g.frame)
}

growth_step :: proc "contextless" (owner: ^Growth_Owner, directory: ^Table) -> (done: bool, result: abi.Region_Result, rc: int) {
	g := owner.book
	w := &g.work
	r := w.region
	if w.phase != .Drain && (r == nil || r.id != w.ticket || r.revision != w.expected || g.owner != owner.account) {
		growth_fault("invalid growth continuation")
	}
	when ODIN_OS == .Freestanding { start := monotonic_ns() }
	for n in 1..=OBJECT_STEP_PAGES {
		switch w.phase {
		case .Check, .Inspect:
			if !inspect_growth(directory,w) {
				w^ = {}
				return true,{},abi.REGION_OVERLAP
			}
		case .Prepare: prepare_growth(directory,g)
		case .Remove, .Drain: remove_growth(directory,g)
		case .Idle: growth_fault("idle growth step")
		}
		if w.next == w.end { break }
		when ODIN_OS == .Freestanding {
			// Clearing one new frame can cost more than a table lookup.
			if (w.phase == .Prepare || n%8 == 0) && monotonic_ns()-start >= OBJECT_STEP_NS { break }
		}
	}
	if w.next != w.end { return false,{},0 }
	if w.phase == .Check {
		if w.cost > GROW_LIMIT-1-g.data-g.leaves-g.directories {
			w^ = {}
			return true,{},abi.REGION_LIMIT
		}
		if w.cost > free_count-held_frames {
			w^ = {}
			return true,{},abi.REGION_BACKING
		}
		w.held = w.cost
		held_frames += w.held
		w.phase, w.next = .Prepare, w.first
		return false,{},0
	}
	if w.phase == .Drain {
		drop_growth(owner)
		return true,{},0
	}
	if w.held != 0 { growth_fault("growth cost mismatch") }
	if w.changed != 0 {
		r.revision += 1
		if w.phase == .Prepare { r.pages += w.changed } else { r.pages -= w.changed }
	}
	result = region_result(g,r)
	result.changed = w.changed
	result.committed, result.readable, result.writable = w.committed, w.readable, w.writable
	remove := w.release
	w^ = {}
	if remove {
		if r.pages != 0 { growth_fault("region release imbalance") }
		owner.avoid = r.base
		r^ = {}
		g.records -= 1
		if g.records == 0 {
			drop_growth(owner)
			result.records = 0
		}
	}
	return true,result,0
}

// Resolve the complete descriptor before the first scheduling point. The
// fixed, always-backed buffer cannot be part of any growth reservation.
region_call :: proc "contextless" (task: ^Task, a,b,c,d: u64) -> int {
	if task != &tasks[current] { return abi.DENIED }
	if a|b|c|d != 0 { return abi.REGION_UNSUPPORTED }
	data := uintptr(buffer(task))
	request := (cast(^abi.Region_Request)data)^
	result,rc := start_region(&growth_owners[current],request)
	(cast(^abi.Region_Result)data)^ = result
	return rc
}

// An exiting task cannot run again. End launch-independent activity now,
// then drain in its own turns before publishing completion or reusing a slot.
begin_drain :: proc "contextless" (task: ^Task, completion: abi.Completion) -> bool {
	for &peer, i in tasks {
		if &peer != task { continue }
		owner := &growth_owners[i]
		if owner.book == nil { owner^ = {}; return false }
		drain_growth(owner.book)
		// A drain turn is not the return of a parked call or wait.
		// Keep the CPU allowance but retire unfinished latency samples.
		when TRACE_SCHEDULER { trace_request[i], trace_pending[i] = {}, nil }
		task.state, task.completion = .Draining, completion
		task.peer = nil
		for &server in tasks {
			if server.caller == task { server.caller, server.abandoned = nil,true }
		}
		for cap, slot in task.caps {
			if cap.kind == .Request { drop_request(task, u64(slot)) }
		}
		return true
	}
	return false
}
