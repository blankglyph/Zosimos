package filesystem

import "os:abi"
import rt "os:native"
import fs "os:storage"
import "os:store"

disk: int
// A read-only grant cannot have pending writes, even after a reconnect.
disk_read_only: bool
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
	reply := (cast(^fs.Block_Info)&rt.message().bytes[0])^
	if reply.rights != fs.BLOCK_READ && reply.rights != fs.BLOCK_READ|fs.BLOCK_WRITE { return false }
	disk_read_only = reply.rights&fs.BLOCK_WRITE == 0
	sequence = reply.last
	when #config(BLOCK_RANGE_TEST, false) {
		// Only the disposable test volume has an unused last block.
		// Invalid requests must fail immediately, leaving the queue usable.
		for bad in ([]fs.Block_Request{{1,u64(n),0}, {1,max(u64),0}, {0,u64(n),0},
		                                {2,1,0}, {3,1,0}, {4,1,0}, {5,0,0}, {max(u64),0,0}}) {
			if submit(bad.op, bad.index) != abi.INVALID { return false }
		}
		if disk_read_only {
			// Bypass the normal provider check to exercise the issuer itself.
			if submit(1, u64(n)-1) != abi.INVALID || submit(2, 0) != abi.INVALID { return false }
		} else {
			page: store.Page
			page[0], page[len(page)-1] = 0xab, 0xcd
			if !disk_io(nil, .Write, u64(n)-1, &page) || !disk_io(nil, .Flush, 0, nil) { return false }
			page = {}
			if !disk_io(nil, .Read, u64(n)-1, &page) || page[0] != 0xab || page[len(page)-1] != 0xcd { return false }
		}
	}
	id := (cast(^u64)&rt.startup().data[fs.VOLUME_OFFSET])^
	if store.mount(&volume, {io = disk_io, blocks = u64(n), id = id, durable = true, checkpoints = backing.disk_checks[:]}) != 0 { return false }
	volume.attempt = rt.startup().data[fs.PROVIDER_ATTEMPT]
	if volume.attempt >= fs.PROVIDER_ATTEMPTS { return false }
	volume.transport = reply.transport
	if disk_read_only { volume.read_only = true }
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
