package display

import "os:virtio"
import "os:abi"
import "os:drivers"
import "os:protocol"
import rt "os:native"

// Modern PCI, split control queue, one fenced command outstanding. No cursor
// queue, 3D contexts or physical GPU commands in this diagnostic backend.
Gpu_Queue :: struct {
	doorbell: uintptr,
	sequence: u16,
	fence_id: u64,
	irq: int,
}
Gpu_Descriptor :: struct { address: u64, bytes: u32, flags, next: u16 }
Gpu_Header :: struct { kind, flags: u32, fence: u64, context_id, padding: u32 }
#assert(size_of(Gpu_Header) == 24 && size_of(Gpu_Descriptor) == 16)
#assert(32+size_of(abi.GPU_Info{}.ranges) <= abi.PAGE)
Gpu_Mode :: struct { rect: protocol.Rect, enabled, flags: u32 }
Gpu_Modes :: [16]Gpu_Mode
GPU_INFO :: 0x100
CREATE_2D :: 0x101
SET_SCANOUT :: 0x103
FLUSH :: 0x104
TRANSFER_2D :: 0x105
ATTACH_BACKING :: 0x106
OK :: 0x1100
OK_DISPLAY :: 0x1101
RESOURCE :: 1
B8G8R8X8 :: 2
FENCE :: 1
RING :: uintptr(abi.DEVICE_DMA)
REQUEST :: RING+3*abi.PAGE
RESPONSE :: RING+4*abi.PAGE
queue: Gpu_Queue

get :: virtio.get
put :: virtio.put
barrier :: virtio.barrier

registers :: proc "contextless" (device: ^abi.Device_Info) -> (virtio.Registers, bool) {
	return virtio.registers(device, 0x10501af4)
}

start_queue :: proc "contextless" (dev: ^abi.Device_Info) -> bool {
	r, ok := registers(dev)
	if !ok { return false }
	irq := queue.irq
	if irq == 0 {
		irq = drivers.activate(dev)
		if irq < 0 || abi.GPU_GRID && irq == 0 { return false }
	}
	doorbell := virtio.prepare(dev, r, 8, irq > 0, rebuild=queue.irq > 0)
	// Preserve fence identity even across a successful device reset.
	queue = {doorbell=doorbell, irq=irq, fence_id=queue.fence_id}
	return queue.doorbell != 0 && virtio.enable(r)
}

valid_completion :: proc "contextless" (h: Gpu_Header, kind: u32, id: u64, bytes: u32) -> bool {
	expected := u32(size_of(Gpu_Header))
	if kind == GPU_INFO { expected += size_of(Gpu_Modes) }
	return bytes == expected && h.kind == (kind == GPU_INFO ? OK_DISPLAY : OK) &&
	       h.flags&FENCE != 0 && h.fence == id
}

// One pinned grant in virtual mapping order. A physical run can straddle
// the boundary between resources. Never attach the other image's bytes.
backing :: proc "contextless" (ranges, dst: []abi.GPU_Range, resource, images: u32) -> u32 {
	if images < 1 || images > 2 || resource < 1 || resource > images { return 0 }
	lo := (resource-1)*abi.GPU_IMAGE_BYTES
	hi := lo+abi.GPU_IMAGE_BYTES
	limit := images*abi.GPU_IMAGE_BYTES
	pos, count: u32
	for r in ranges {
		if r.reserved != 0 || r.address%abi.PAGE != 0 || r.bytes%abi.PAGE != 0 ||
		   r.bytes == 0 || r.bytes > limit-pos || !abi.dma_reachable(abi.dma_limit(0x10501af4),r.address,u64(r.bytes)) { return 0 }
		a, b := max(pos, lo), min(pos+r.bytes, hi)
		if a < b {
			if int(count) == len(dst) { return 0 }
			dst[count] = {r.address+u64(a-pos), b-a, 0}
			count += 1
		}
		pos += r.bytes
	}
	return count if pos == limit else 0
}

when #config(GPU_FLUSH_TEST, false) { lose_flush: bool }

// An interrupt is a wakeup hint. Inspect the used index again after
// clearing a pending IRQ, including one left over from the last command.
wait_used :: proc "contextless" (index: uintptr, ignore_completion, initial: bool) -> bool {
	when abi.GPU_GRID {
		due := rt.monotonic_ns()+500_000_000
		for {
			seen := get(index, u16)
			when #config(GPU_FLUSH_TEST, false) {
				if ignore_completion { seen = queue.sequence-1 }
			}
			if seen == queue.sequence { return true }
			if seen != queue.sequence-1 { return false }
			events, rc := rt.wait_until([]int{queue.irq}, due)
			if rc != 0 || rt.is_closed(&events, queue.irq) { return false }
			// Only initial setup may recover a missed notification. Take
			// one final sample, then use the ordinary chain and fence checks.
			if events.expired { return initial && get(index, u16) == queue.sequence }
			if !rt.is_ready(&events, queue.irq) ||
			   rt.invoke(abi.SYS_DEVICE_IRQ, queue.irq) != 0 { return false }
		}
	} else {
		for spin in 0..<2000000 {
			if get(index, u16) == queue.sequence { return true }
			if spin%100000 == 99999 { rt.invoke(abi.SYS_SLEEP_TICK) }
		}
		return false
	}
}

command :: proc "contextless" (kind: u32, words: []u32 = nil, initial := false) -> bool {
	info := cast(^abi.GPU_Info)uintptr(abi.DEVICE_INFO)
	if len(words) > 8 || queue.fence_id == max(u64) { return false }
	queue.fence_id += 1
	(cast(^Gpu_Header)REQUEST)^ = {kind=kind, flags=FENCE, fence=queue.fence_id}
	body := cast(^[8]u32)(REQUEST+size_of(Gpu_Header))
	copy(body[:], words)
	bytes := u32(size_of(Gpu_Header)+4*len(words))
	if kind == ATTACH_BACKING {
		if len(words) != 2 || info.count == 0 || info.count > len(info.ranges) { return false }
		dst := cast(^[128]abi.GPU_Range)(REQUEST+32)
		body[1] = backing(info.ranges[:info.count], dst[:], words[0], abi.GPU_BYTES/abi.GPU_IMAGE_BYTES)
		if body[1] == 0 { return false }
		bytes += body[1]*size_of(abi.GPU_Range)
	}
	descs := cast(^[8]Gpu_Descriptor)RING
	descs[0] = {info.device.dma[3], bytes, 1, 1}
	descs[1] = {info.device.dma[4], abi.PAGE, 2, 0}
	avail, used := RING+abi.PAGE, RING+2*abi.PAGE
	slot := uintptr(queue.sequence%8)
	put(avail+4+slot*2, u16(0))
	queue.sequence += 1
	notify := true
	when #config(GPU_RECOVERY_TEST, false) {
		// Leave a fully transferred image hidden. Withhold publication
		// of this command and exercise the real IRQ deadline.
		if kind == SET_SCANOUT && drop_switch {
			drop_switch = false
			notify = false
		}
	}
	if notify {
		barrier()
		put(avail+2, queue.sequence)
		barrier()
		put(queue.doorbell, u16(0))
	}
	// The test allows the real transfer, switch and flush to reach the
	// device. Hide only the flush completion until the real IRQ deadline.
	ignore := false
	when #config(GPU_FLUSH_TEST, false) {
		if kind == FLUSH && lose_flush { ignore, lose_flush = true, false }
	}
	if !wait_used(used+2, ignore, initial) { return false }
	barrier()
	if get(used+4+slot*8, u32) != 0 { return false }
	return valid_completion((cast(^Gpu_Header)RESPONSE)^, kind, queue.fence_id, get(used+8+slot*8, u32))
}

gpu_mode :: proc "contextless" (m: Gpu_Mode, paired: bool) -> (abi.Display_Layout, bool) {
	w, h := m.rect.width, m.rect.height
	if m.enabled == 0 || w < 640 || h < 480 { return {}, false }
	// GET_DISPLAY_INFO reports a preference. QEMU can replace it with
	// the host window size across reboot or device reset. Keep the Q35
	// paired scanout fixed and validate the actual resource allocation.
	if paired { w, h = 1920, 1080 }
	d := abi.Display_Layout{w, h, w, abi.BGRX}
	return d, valid_layout(d, abi.GPU_IMAGE_BYTES/4)
}

start_gpu :: proc "contextless" (initial := false) -> (abi.Display_Layout, bool) {
	info := cast(^abi.GPU_Info)uintptr(abi.DEVICE_INFO)
	if !drivers.accepts(&info.device, drivers.gpu[:]) { return {}, false }
	valid := info.version == abi.GPU_GRANT_VERSION
	when abi.GPU_TIMING {
		timing_enabled = info.version == abi.GPU_TIMING_VERSION
		valid = valid || timing_enabled
		if timing_enabled {
			// A plain shared-memory function alone does not identify our protocol.
			host :: uintptr(abi.DEVICE_BASE+abi.GPU_TIMING_PAGE*abi.PAGE)
			timing_enabled = get(host+56, u64) == transmute(u64)[8]u8{'Z','O','S','C','L','K','0','1'}
			clock_window = {}
			refresh = {}
		}
	}
	if !valid || !start_queue(&info.device) || !command(GPU_INFO, initial=initial) { return {}, false }
	// Only output zero on the single-head Q35 fixture.
	modes := cast(^Gpu_Modes)(RESPONSE+size_of(Gpu_Header))
	d, ok := gpu_mode(modes[0], abi.GPU_GRID)
	if !ok { return {}, false }
	for id: u32 = 1; id <= abi.GPU_BYTES/abi.GPU_IMAGE_BYTES; id += 1 {
		if !command(CREATE_2D, {id, B8G8R8X8, d.width, d.height}, initial) ||
		   !command(ATTACH_BACKING, {id, 0}, initial) { return {}, false }
	}
	when !abi.GPU_GRID {
		if !command(SET_SCANOUT, {0, 0, d.width, d.height, 0, RESOURCE}) { return {}, false }
	}
	return d, true
}

// The caller has already validated the changed rectangle against the mode.
transfer :: proc "contextless" (r: protocol.Rect, stride, id: u32) -> bool {
	offset := (u64(r.y)*u64(stride)+u64(r.x))*4
	return command(TRANSFER_2D, {r.x,r.y,r.width,r.height,u32(offset),u32(offset>>32),id,0})
}
