package filesystem

import "os:abi"
import rt "os:native"
import fs "os:storage"
import "os:store"

// The provider is serialized. All earlier requests have finished before
// this point. Hold the barrier exactly while the requester keeps its copy.
barrier: int
when #config(OPERATION_TEST, false) { delayed_barrier: bool }

quiesce :: proc "contextless" (m: ^abi.Message) -> (int, int) {
	if m.length != 1 || m.bytes[0] != fs.VERSION { return abi.INVALID, 0 }
	if volume.offline { return fs.OFFLINE, 0 }
	when #config(OPERATION_TEST, false) {
		if temporary && !delayed_barrier {
			delayed_barrier = true
			end := rt.monotonic_ns()+9_000_000_000
			for rt.monotonic_ns() < end { rt.invoke(abi.SYS_SLEEP_TICK) }
		}
	}
	for &b in bindings {
		if b.root != 0 && b.session.staging { return abi.BUSY, 0 }
	}
	root := rt.mint_endpoint(fs.QUIESCE+1)
	if root <= 0 { return root, 0 }
	offer := rt.duplicate(root)
	if offer <= 0 { rt.close(root); return offer, 0 }
	// A writable grant still needs a flush after a volume enters recovery.
	if volume.device.durable && !disk_read_only && !store.transfer(&volume, .Flush, 0, nil) {
		rt.close(offer)
		rt.close(root)
		return fs.IO, 0
	}
	if rt.set_ready(fs.QUIESCE, true) != 0 { rt.exit(2) }
	barrier = root
	m^ = {}
	return 0, offer
}
