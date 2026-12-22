package kernel

import "os:abi"

// Exercise the memory primitives without choosing the graphics service
// protocol. Only the test factory can create and manage CPU mappings.
when abi.OBJECT_TEST {
	#assert(OBJECT_BASE == abi.PROBE_BASE)
	#assert(OBJECT_SLOTS == abi.PROBE_SLOTS && OBJECT_BYTES == abi.PROBE_STRIDE)
	probe_store: Object_Store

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
			return prepare_object(o)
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
			destroy_object(o)
			return 0
		case abi.PROBE_DONE:
			for o in probe_store.objects { if o.owner != nil { return abi.BUSY } }
			log("Zosimos kernel: protected memory objects passed\r\n")
			halt()
		}
		return abi.INVALID
	}
}
