package filesystem

import "os:abi"
import rt "os:native"
import fs "os:storage"
import "os:store"

disk: int
method: u64 // this volume's own, fixed by the grant
// A read-only grant cannot have pending writes, even after a reconnect.
disk_read_only: bool
sequence: u64

when #config(OPERATION_TEST, false) {
	// Arm only after mount. Alter the private copy of a successful
	// transfer, leaving the exchange page and the disk unchanged.
	once, repeated: u64
	skip_first: bool
}

COMMAND_NS :: 7_000_000_000
MOUNT_NS :: 15_000_000_000
mount_deadline: int

command_deadline :: proc "contextless" () -> int {
	due := rt.monotonic_ns()+COMMAND_NS
	return min(due, mount_deadline) if mount_deadline != 0 else due
}

// Wait for the exact response, including a reply that beat withdrawal.
// Readiness on the driver is separate from the reply to either request.
ask_driver :: proc "contextless" (op, block: u64, due: int) -> int {
	if rt.monotonic_ns() >= due { return fs.OFFLINE }
	m := rt.message()
	m^ = {op=method, length=size_of(fs.Block_Request)}
	(cast(^fs.Block_Request)&m.bytes[0])^ = {op, block, sequence}
	request := rt.submit(disk, abi.REPLY_VALUE)
	if request <= 0 { return fs.OFFLINE }
	events, rc := rt.wait_until([]int{request}, due)
	result, err := rt.collect(request, rc != 0 || !rt.is_ready(&events, request))
	if err != 0 { rt.close(request); return fs.OFFLINE }
	if result.kind != .Replied { return fs.OFFLINE }
	return result.value
}

submit :: proc "contextless" (op, block: u64, due: int) -> int {
	if sequence == max(u64) { return fs.OFFLINE }
	sequence += 1
	return ask_driver(op, block, due)
}

disk_io :: proc "contextless" (_: rawptr, op: store.Operation, block: u64, p: ^store.Page) -> bool {
	if volume.offline { return false }
	due := command_deadline()
	buf := cast(^store.Page)uintptr(abi.EXCHANGE)
	if op == .Write { buf^ = p^ }
	status := submit(u64(op), block, due)
	if status != 0 {
		// A definite refusal owns no command. BUSY, loss or a missed
		// acknowledgement cannot establish an empty transport.
		if status != abi.INVALID { volume.offline = true }
		return false
	}
	events, rc := rt.wait_until([]int{disk}, due)
	if rc != 0 || !rt.is_ready(&events, disk) {
		volume.offline = true
		return false
	}
	status = ask_driver(4, 0, due)
	if status != 0 {
		// Only a collected device error permits another transfer.
		// Parity may recover data but cannot release an occupied page.
		if status != fs.IO { volume.offline = true }
		return false
	}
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
	method = fs.BLOCK+u64(rt.startup().data[fs.PROVIDER_INDEX])
	mount_deadline = rt.monotonic_ns()+MOUNT_NS
	defer { mount_deadline = 0 }
	n := submit(3, 0, command_deadline())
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
			if submit(bad.op, bad.index, command_deadline()) != abi.INVALID { return false }
		}
		if disk_read_only {
			// Bypass the normal provider check to exercise the issuer itself.
			if submit(1, u64(n)-1, command_deadline()) != abi.INVALID || submit(2, 0, command_deadline()) != abi.INVALID { return false }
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
	if volume.offline || rt.monotonic_ns() >= mount_deadline { return false }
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
