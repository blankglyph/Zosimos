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

object_by_id :: proc "contextless" (store: ^Object_Store, owner: ^Space, id: int) -> ^Memory_Object {
	if owner == nil || id <= 0 { return nil }
	for &o in store.objects {
		if o.id == id && o.owner == owner { return &o }
	}
	return nil
}

// Preflight the full charge with interrupts masked. The object owns the
// leaf tables. Each recipient gets only a directory entry per 2 MiB.
create_object :: proc "contextless" (store: ^Object_Store, owner: ^Space, pages: u64) -> int {
	cost := object_cost(pages)
	if cost < 0 { return cost }
	if owner == nil || owner.user_pd == 0 { return abi.DENIED }
	if available_frames(owner) < cost || store.last_id == max(int) { return abi.NO_SPACE }
	for &o, slot in store.objects {
		if o.owner != nil { continue }
		store.last_id += 1
		o.owner, o.id, o.pages = owner, store.last_id, int(pages)
		o.first_pd = OBJECT_PD+slot*OBJECT_TABLES
		for i in 0..<abi.private_tables(o.pages) {
			pt := private_frame(owner)
			o.leaves[i] = pt
			for &entry in table(pt)[:min(len(Table),o.pages-i*len(Table))] {
				page := private_frame(owner)
				// Keep the supervisor identity alias read-only for the
				// entire lifetime, including between user mappings.
				protect_alias(page, false)
				entry = page|BRANCH|NX
			}
		}
		return o.id
	}
	return abi.NO_SPACE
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
			base := u64(abi.USER_BASE)+(u64(o.first_pd)<<21)
			for j in 0..<o.pages { flush_page(base+u64(j)*abi.PAGE) }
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
	for pt in o.leaves[:abi.private_tables(o.pages)] {
		for entry in table(pt)^ {
			if entry&PRESENT == 0 { continue }
			page := entry&ADDRESS
			protect_alias(page, true)
			release(page)
		}
		release(pt)
	}
	if r := o.owner.reservation; r != nil {
		cost := object_cost(u64(o.pages))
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
