package kernel

import "os:abi"

// A bounded store of CPU-only objects. Only the kernel can name a Space.
// The allocating space holds management authority. Mapping a recipient
// grants no right to issue further mappings or to touch device memory.
OBJECT_BASE :: 0x4100_0000
OBJECT_TABLES :: 4
OBJECT_PAGES :: OBJECT_TABLES * len(Table)
OBJECT_BYTES :: OBJECT_PAGES * abi.PAGE
OBJECT_SLOTS :: 12
OBJECT_PD :: (OBJECT_BASE-abi.USER_BASE)>>21
#assert(OBJECT_BASE%(2<<20) == 0 && OBJECT_BASE >= abi.PRIVATE_BASE+abi.PRIVATE_MAX_PAGES*abi.PAGE)
#assert(OBJECT_BASE+OBJECT_SLOTS*OBJECT_BYTES <= abi.DEVICE_BASE)

Object_Mapping :: struct {
	space: ^Space,
	id: int,
	write: bool,
}

Memory_Object :: struct {
	owner: ^Space,
	id, pages, first_pd: int,
	pending: int, // Unprepared data pages. A ticket grants no mapping rights.
	leaves: [OBJECT_TABLES]u64,
	mappings: [len(tasks)]Object_Mapping,
}

// Never recycle a grant or object identity, even across task slot reuse.
Object_Store :: struct {
	last_id: int,
	objects: [OBJECT_SLOTS]Memory_Object,
}

object_cost :: proc "contextless" (pages: u64) -> int {
	if pages == 0 || pages > OBJECT_PAGES { return abi.INVALID }
	return int(pages)+abi.private_tables(int(pages))
}

object_ticket :: proc "contextless" (store: ^Object_Store, owner: ^Space, id: int) -> ^Memory_Object {
	if owner == nil || id <= 0 { return nil }
	for &o in store.objects {
		if o.id == id && o.owner == owner { return &o }
	}
	return nil
}

object_by_id :: proc "contextless" (store: ^Object_Store, owner: ^Space, id: int) -> ^Memory_Object {
	o := object_ticket(store, owner, id)
	if o == nil || o.pending != 0 { return nil }
	return o
}

preparing :: proc "contextless" (store: ^Object_Store, owner: ^Space) -> bool {
	for &o in store.objects { if o.owner == owner && o.pending != 0 { return true } }
	return false
}

// Hold the whole charge before touching memory. Move a reserved child's
// credit to the ticket, or fence off the same number of ordinary frames.
// In both cases only this operation can spend those held frames.
reserve_object :: proc "contextless" (store: ^Object_Store, owner: ^Space, pages: u64, writer: bool) -> int {
	cost := object_cost(pages)
	if cost < 0 { return cost }
	if owner == nil || owner.user_pd == 0 { return abi.DENIED }
	ids := 2 if writer else 1
	if available_frames(owner) < cost || store.last_id > max(int)-ids { return abi.NO_SPACE }
	for &o, slot in store.objects {
		if o.owner != nil { continue }
		first := OBJECT_PD+slot*OBJECT_TABLES
		if writer {
			for entry in table(owner.user_pd)[first:][:abi.private_tables(int(pages))] {
				if entry != 0 { return abi.BUSY }
			}
		}
		hold_pages(&o, owner, int(pages), cost, store.last_id+1, first)
		store.last_id += ids
		return o.id
	}
	return abi.NO_SPACE
}

hold_pages :: proc "contextless" (o: ^Memory_Object, owner: ^Space, pages, cost, id, first: int) {
	if r := owner.reservation; r != nil { r.held -= cost } else { held_frames += cost }
	o^ = {owner=owner, id=id, pages=pages, pending=pages, first_pd=first}
}

// Provisional work limits. The page cap also applies on a coarse clock.
// The caller returns through normal dispatch between steps, so interrupts
// and other tasks can run without a nested trap on the kernel stack.
OBJECT_STEP_PAGES :: 64
OBJECT_STEP_NS :: 50_000

prepare_object :: proc "contextless" (o: ^Memory_Object) -> int {
	start := monotonic_ns()
	for n in 1..=OBJECT_STEP_PAGES {
		index := o.pages-o.pending
		leaf, offset := index/len(Table), index%len(Table)
		if offset == 0 {
			held_frames -= 1
			o.leaves[leaf] = alloc()
		}
		held_frames -= 1
		page := alloc()
		protect_alias(page, false)
		table(o.leaves[leaf])[offset] = page|BRANCH|NX
		o.pending -= 1
		if o.pending == 0 { return 0 }
		if n%8 == 0 && monotonic_ns()-start >= OBJECT_STEP_NS { break }
	}
	return abi.WOULD_BLOCK
}

// Read grants can coexist. A writer must have exclusive access. The
// directory permissions narrow the leaf permissions for every page.
mapping_slot :: proc "contextless" (o: ^Memory_Object, target: ^Space, rights: u64) -> int {
	if rights != abi.R && rights != (abi.R|abi.W) { return abi.INVALID }
	if target == nil || target.user_pd == 0 { return abi.DENIED }
	slot := -1
	for m, i in o.mappings {
		if m.space == nil {
			if slot < 0 { slot = i }
		} else if m.space == target || m.write || rights&abi.W != 0 {
			return abi.BUSY
		}
	}
	if slot < 0 { return abi.NO_SPACE }
	return slot
}

map_object :: proc "contextless" (store: ^Object_Store, owner: ^Space, id: int, target: ^Space, rights: u64) -> int {
	o := object_by_id(store, owner, id)
	if o == nil { return abi.DENIED }
	slot := mapping_slot(o, target, rights)
	if slot < 0 { return slot }
	if store.last_id == max(int) { return abi.NO_SPACE }
	entries := table(target.user_pd)[o.first_pd:][:abi.private_tables(o.pages)]
	for entry in entries { if entry != 0 { return abi.BUSY } }
	store.last_id += 1
	for &entry, i in entries { entry = o.leaves[i]|USER|page_flags(rights) }
	o.mappings[slot] = {target, store.last_id, rights&abi.W != 0}
	return store.last_id
}

remove_mapping :: proc "contextless" (o: ^Memory_Object, m: ^Object_Mapping) {
	for &entry in table(m.space.user_pd)[o.first_pd:][:abi.private_tables(o.pages)] { entry = 0 }
	// One active CPU, no PCIDs. A different task must reload CR3 before
	// running. A syscall returning to this same task may skip that reload.
	when ODIN_OS == .Freestanding {
		if m.space == &tasks[current].space {
			if o.pages == 1 {
				flush_page(u64(abi.USER_BASE)+(u64(o.first_pd)<<21))
			} else {
				// No global user entries. Invalidate the current context
				// even during exit, when the kernel root may be active.
				flush_context()
			}
		}
	}
	m^ = {}
}

withdraw_mapping :: proc "contextless" (store: ^Object_Store, owner: ^Space, id, grant: int) -> int {
	o := object_by_id(store, owner, id)
	if o == nil { return abi.DENIED }
	for &m in o.mappings {
		if m.space != nil && m.id == grant {
			remove_mapping(o, &m)
			return 0
		}
	}
	return abi.CLOSED
}

// Reclaim once, after every CPU mapping is gone. A subsequent allocation
// zeroes all pages before exposing them, including to another role.
destroy_object :: proc "contextless" (o: ^Memory_Object) {
	for &m in o.mappings { if m.space != nil { remove_mapping(o, &m) } }
	// Partial preparations own a dense prefix. Return each detached
	// table as a unit. Its protected pages are recovered on demand.
	prepared := o.pages-o.pending
	tables := abi.private_tables(prepared)
	for pt, i in o.leaves[:tables] {
		release_leaf(pt, min(len(Table), prepared-i*len(Table)))
	}
	cost := object_cost(u64(o.pages))
	held_frames -= cost-(prepared+tables)
	if r := o.owner.reservation; r != nil {
		r.held += cost
		held_frames += cost
	}
	o^ = {}
}

detach_objects :: proc "contextless" (store: ^Object_Store, s: ^Space) {
	for &o in store.objects {
		if o.owner == nil { continue }
		if o.owner == s {
			destroy_object(&o)
			continue
		}
		for &m in o.mappings { if m.space == s { remove_mapping(&o, &m) } }
	}
}

when abi.BULK || abi.OBJECT_TEST {
	// One independent private region for the single controller profile.
	// No object lookup, reader or sender can name these pages. The ticket
	// lasts until space teardown, even on abort during a partial leaf.
	private_image: Memory_Object
	last_private: int

	stage_private :: proc "contextless" (task: ^Task, cap: Cap, pages, ticket: u64) -> int {
		if task != &tasks[0] || cap.kind != .Control || cap.target.state != .Building { return abi.DENIED }
		s := &cap.target.space
		o := &private_image
		if ticket == 0 {
			if pages == 0 || pages > abi.PRIVATE_MAX_PAGES { return abi.INVALID }
			if o.owner != nil { return abi.BUSY }
			if last_private == max(int) { return abi.NO_SPACE }
			if rc := check_private(table(s.user_pd), pages, available_frames(s)); rc != 0 { return rc }
			last_private += 1
			hold_pages(o, s, int(pages), object_cost(pages), last_private, PRIVATE_PD)
			return o.id
		}
		if o.owner != s || o.pending == 0 || ticket != u64(o.id) || pages != u64(o.pages) { return abi.DENIED }
		if rc := prepare_object(o); rc != 0 { return rc }
		// Only START could otherwise populate this range. It is excluded
		// during construction. The child cannot execute before START.
		for &e, i in table(s.user_pd)[PRIVATE_PD:][:abi.private_tables(o.pages)] {
			e = o.leaves[i]|BRANCH|NX
		}
		return 0
	}
}
