package block

import "base:intrinsics"
import "os:abi"
import "os:drivers"
import rt "os:native"
import fs "os:storage"
import "os:store"

// Each trusted process owns one device, one hardware queue and one shared
// exchange page. DMA only uses its private pinned pages.
info := cast(^abi.Device_Info)uintptr(abi.DEVICE_INFO)
io := uintptr(abi.DEVICE_BASE)
dma := uintptr(abi.DEVICE_DMA)
transfer_page := cast(^store.Page)uintptr(abi.EXCHANGE)
data := cast(^store.Page)uintptr(abi.DEVICE_DMA+7*4096)

get :: proc "contextless" (a: uintptr, $T: typeid) -> T {
	return intrinsics.volatile_load(cast(^T)a)
}
put :: proc "contextless" (a: uintptr, v: $T) {
	intrinsics.volatile_store(cast(^T)a, v)
}
fence :: proc "contextless" () { intrinsics.atomic_thread_fence(.Seq_Cst) }
wait_reg :: proc "contextless" (addr: uintptr, mask, want: u32) -> bool {
	for spin in 0..<20000000 {
		if spin%100000 == 99999 { pause() }
		if get(addr, u32)&mask == want { return true }
	}
	return false
}
Transfer :: #type proc "contextless" (op: store.Operation, index: u64) -> bool
@(export=ODIN_OS == .Freestanding)
user_main :: proc "c" () -> ! {
	if !drivers.accepts(info, drivers.block[:]) { rt.exit(1) }
	irq = drivers.activate(info)
	if irq < 0 { rt.exit(1) }
	xfer: Transfer
	capacity: u64
	switch info.config[0] {
	case 0x10421af4: capacity = virtio_start(); xfer = virtio
	case 0x29228086: capacity = sata_start(); xfer = sata
	case 0x00101b36: capacity = nvme_start(); xfer = nvme
	}
	if capacity <= store.DATA || capacity > store.MAX_BLOCKS { rt.exit(1) }
	transport: u64 = 1
	if info.config[0] == 0x00101b36 { transport = 5 }
	if info.config[0] == 0x29228086 {
		transport = 2
		rpm := (cast(^[256]u16)data)[217]
		if rpm == 1 { transport = 4 }
		if rpm >= 0x401 && rpm < 0xffff { transport = 3 }
	}
	last: u64
	done := false
	completion := 0
	resets := 0
	for {
		m := rt.receive()
		if m.op != fs.BLOCK || m.length != size_of(fs.Block_Request) {
			rt.reply(abi.INVALID)
			continue
		}
		r := (cast(^fs.Block_Request)&m.bytes[0])^
		if r.op == 3 {
			// Exclusive peer reconnect after a provider restart.
			rt.set_ready(fs.BLOCK, false)
			done = false
			(cast(^fs.Block_Request)&m.bytes[0])^ = {3, transport, last}
			rt.reply(int(capacity))
			continue
		}
		if r.op == 4 {
			if !done || r.id != last {
				rt.reply(abi.INVALID)
				continue
			}
			rt.set_ready(fs.BLOCK, false)
			done = false
			rt.reply(completion)
			continue
		}
		if done {
			rt.reply(abi.BUSY)
			continue
		}
		if r.op > 2 || r.index >= capacity || r.id <= last {
			rt.reply(abi.INVALID)
			continue
		}
		last = r.id
		op := store.Operation(r.op)
		if op == .Write { data^=transfer_page^ }
		// Release the caller before touching the queue. One exchange
		// buffer bounds this driver to one uncollected command.
		rt.reply(0)
		success := xfer(op, r.index)
		when #config(POWER_TEST, false) {
			// A clean image can bypass host flush fault injection. Fail
			// the first actual device flush completion deterministically.
			if resets == 0 && op == .Flush { success = false }
		}
		when #config(RESET_TEST, false) {
			// Drop the first read completion and exercise the real reset path.
			if resets == 0 && op == .Read { success = false }
		}
		if !success {
			if transport != 1 || resets >= 2 { rt.exit(2) }
			resets += 1
			if virtio_start(recovering=true) != capacity { rt.exit(2) }
			// A failed write may have landed. Only reads can be retried here.
			if op == .Read { success = xfer(op, r.index) }
		}
		completion = 0 if success else fs.IO
		if success && op == .Read { transfer_page^ = data^ }
		done = true
		if rt.set_ready(fs.BLOCK, true) != 0 { rt.exit(2) }
	}
}

// Give the host time to complete durable flushes. Bound each poll by 200
// scheduler ticks in addition to a fixed amount of spinning.
pause :: proc "contextless" () { rt.invoke(abi.SYS_SLEEP_TICK) }

irq: int
wait_device :: proc "contextless" () {
	if irq > 0 && rt.ready(rt.wait_any([]int{irq}, 10), irq) {
		rt.invoke(abi.SYS_DEVICE_IRQ, irq)
	}
}
