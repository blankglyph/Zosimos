package filesystem

import "os:abi"
import rt "os:native"
import fs "os:storage"
import "os:store"

disk: int
sequence: u64

when #config(OPERATION_TEST, false) {
	// Arm only after mount. Alter the private copy of a successful
	// transfer, leaving the exchange page and the disk unchanged.
	once, repeated: u64
	skip_first: bool
}

submit :: proc "contextless" (op, block: u64) -> int {
	if sequence == max(u64) { return fs.IO }
	sequence += 1
	m := rt.message()
	m^=abi.Message{op = fs.BLOCK, length = size_of(fs.Block_Request)}
	(cast(^fs.Block_Request)&m.bytes[0])^={op, block, sequence}
	return rt.invoke(abi.SYS_CALL, disk, 0, abi.REPLY_VALUE)
}
disk_io :: proc "contextless" (_: rawptr, op: store.Operation, block: u64, p: ^store.Page) -> bool {
	buf := cast(^store.Page)uintptr(abi.EXCHANGE)
	if op == .Write { buf^=p^ }
	if submit(u64(op), block) != 0 { return false }
	if !rt.ready(rt.wait_any([]int{disk}, 5000), disk) { return false }
	m := rt.message()
	m^=abi.Message{op = fs.BLOCK, length = size_of(fs.Block_Request)}
	(cast(^fs.Block_Request)&m.bytes[0])^={4, 0, sequence}
	if rt.invoke(abi.SYS_CALL, disk, 0, abi.REPLY_VALUE) != 0 { return false }
	if op == .Read {
		p^ = buf^
		when #config(OPERATION_TEST, false) {
			if block >= store.DATA && block == once {
				p[6] ~= 8
				once = 0
			}
			if block >= store.DATA && block == repeated {
				if skip_first { skip_first = false } else { p[6] ~= 8 }
			}
		}
	}
	return true
}
// Keep mount-time extent maps off the steady-state request stack.
mount_disk :: #force_no_inline proc "contextless" () -> bool {
	disk = rt.handle("disk")
	n := submit(3, 0)
	if n <= 0 { return false }
	reply := (cast(^fs.Block_Request)&rt.message().bytes[0])^
	sequence = reply.id
	id := (cast(^u64)&rt.startup().data[fs.VOLUME_OFFSET])^
	if store.mount(&volume, {io = disk_io, blocks = u64(n), id = id, durable = true, checkpoints = backing.disk_checks[:]}) != 0 { return false }
	volume.attempt = rt.startup().data[fs.PROVIDER_ATTEMPT]
	if volume.attempt >= fs.PROVIDER_ATTEMPTS { return false }
	volume.transport = reply.index
	when #config(OPERATION_TEST, false) {
		for &f in volume.files {
			if f.parent != 1 || f.size < 7 { continue }
			switch store.name(&f) {
			case "retry.note": once = f.first
			case "draft.note": repeated, skip_first = f.first, true
			case "late.bin": if f.size >= 4096+7 { repeated = f.first+1 }
			}
		}
	}
	return true
}
