package kernel

import "os:abi"

// Exercise the memory primitives without choosing the graphics service
// protocol. Only the test factory can create and manage CPU mappings.
when abi.OBJECT_TEST {
	#assert(OBJECT_BASE == abi.PROBE_BASE)
	#assert(OBJECT_SLOTS == abi.PROBE_SLOTS && OBJECT_BYTES == abi.PROBE_STRIDE)
	probe_store: Object_Store

	// The ring-3 test dirties 513 pages and checks every byte of the
	// immediate replacement. Confirm that both the tables and data really
	// came from above 4 GiB and the next allocation reused those frames.
	PROOF_PAGES :: abi.LEAF_PAGES+1
	proof_frames: [PROOF_PAGES+2]u64
	proof_high, proof_reused: bool
	proof_objects: int

	probe_pages :: proc "contextless" (o: ^Memory_Object) {
		if proof_objects == 0 { proof_high = true }
		proof_objects += 1
		for pt, i in o.leaves[:abi.private_tables(o.pages)] {
			if pt < 1<<32 { proof_high = false }
			for e in table(pt)[:min(abi.LEAF_PAGES, o.pages-i*abi.LEAF_PAGES)] {
				if e&ADDRESS < 1<<32 { proof_high = false }
			}
		}
	}

	probe_return :: proc "contextless" (o: ^Memory_Object) {
		if o.pages != PROOF_PAGES { return }
		// Record table and data pages in allocator pop order. Data and
		// table roles may change on the very next allocation.
		same := proof_frames[0] != 0
		at := 0
		for i in 0..<2 {
			if o.leaves[i] != proof_frames[at] { same = false }
			at += 1
			for e in table(o.leaves[i])[:min(abi.LEAF_PAGES, o.pages-i*abi.LEAF_PAGES)] {
				if e&ADDRESS != proof_frames[at] { same = false }
				at += 1
			}
		}
		proof_reused = same
		at = 0
		for i := 1; i >= 0; i -= 1 {
			for j := min(abi.LEAF_PAGES, o.pages-i*abi.LEAF_PAGES)-1; j >= 0; j -= 1 {
				proof_frames[at] = table(o.leaves[i])[j]&ADDRESS
				at += 1
			}
			proof_frames[at] = o.leaves[i]
			at += 1
		}
	}

	object_probe :: proc "contextless" (task: ^Task, cap: Cap, op, b, c: u64) -> int {
		if task != &tasks[0] { return abi.DENIED }
		owner := &task.space
		target := owner
		if cap.kind == .Control {
			if cap.target.state != .Building { return abi.DENIED }
			target = &cap.target.space
		} else if cap.kind != .Factory { return abi.DENIED }
		switch op {
		case abi.PROBE_CREATE:
			if c == 0 { return reserve_object(&probe_store, target, b, false) }
			o := object_ticket(&probe_store, target, int(c))
			if o == nil || o.pending == 0 || u64(o.pages) != b { return abi.DENIED }
			rc := prepare_object(o)
			if rc == 0 { probe_pages(o) }
			return rc
		case abi.PROBE_CANCEL:
			o := object_ticket(&probe_store, target, int(b))
			if o == nil || o.pending == 0 { return abi.DENIED }
			destroy_object(o)
			return 0
		case abi.PROBE_MAP:
			return map_object(&probe_store, owner, int(b), target, c)
		case abi.PROBE_WITHDRAW:
			return withdraw_mapping(&probe_store, owner, int(b), int(c))
		case abi.PROBE_DESTROY:
			o := object_by_id(&probe_store, owner, int(b))
			if o == nil { return abi.DENIED }
			probe_return(o)
			destroy_object(o)
			return 0
		case abi.PROBE_DONE:
			for o in probe_store.objects { if o.owner != nil { return abi.BUSY } }
			if !proof_reused { panic_kernel("object reassignment not observed") }
			if proof_high { log("Zosimos kernel: high object tables, data and reassignment verified\r\n") }
			log("Zosimos kernel: protected memory objects passed\r\n")
			halt()
		}
		return abi.INVALID
	}
}
