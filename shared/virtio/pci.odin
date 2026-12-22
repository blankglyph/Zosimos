package virtio

import "base:intrinsics"
import "os:abi"
import rt "os:native"

get :: proc "contextless" (at: uintptr, $T: typeid) -> T {
	return intrinsics.volatile_load(cast(^T)at)
}

put :: proc "contextless" (at: uintptr, v: $T) {
	intrinsics.volatile_store(cast(^T)at, v)
}

barrier :: proc "contextless" () { intrinsics.atomic_thread_fence(.Seq_Cst) }

Registers :: struct {
	common, notify, config: uintptr,
	length, multiplier: u32,
}

registers :: proc "contextless" (device: ^abi.Device_Info, id: u32) -> (Registers, bool) {
	cfg := cast(^[256]u8)&device.config
	if device.config[0] != id || device.bar != 4 || device.bytes != 0x4000 { return {}, false }
	at := int(cfg[52])
	r: Registers
	for _ in 0..<48 {
		if at == 0 { break }
		if at < 64 || at > 252 || at%4 != 0 { return {}, false }
		if cfg[at] == 9 && (cfg[at+3] == 1 || cfg[at+3] == 2 || (id == abi.VIRTIO_INPUT && cfg[at+3] == 4)) {
			n := int(cfg[at+2])
			if n < 16 || at+n > 256 || cfg[at+4] != u8(device.bar) { return {}, false }
			offset := device.config[at/4+2]
			length := device.config[at/4+3]
			if u64(offset)+u64(length) > device.bytes || offset%4 != 0 { return {}, false }
			if cfg[at+3] == 1 {
				if length < 56 || r.common != 0 { return {}, false }
				r.common = abi.DEVICE_BASE+uintptr(offset)
			} else if cfg[at+3] == 4 {
				if length < 136 || r.config != 0 { return {}, false }
				r.config = abi.DEVICE_BASE+uintptr(offset)
			} else {
				if length < 2 || n < 20 || r.notify != 0 { return {}, false }
				r.notify = abi.DEVICE_BASE+uintptr(offset)
				r.length, r.multiplier = length, device.config[at/4+4]
			}
		}
		at = int(cfg[at+1])
	}
	return r, at == 0 && r.common != 0 && r.notify != 0
}

// Only local device status, never a bus or platform reset. Do not touch
// a previously live queue until both the device and the grant check out.
reset_device :: proc "contextless" (common: uintptr, ticks: int, recovering: bool) -> bool {
	if recovering && rt.invoke(abi.PCI_CHECK_LOCAL_RESET) != 0 { return false }
	start := rt.monotonic_ns()
	if start < 0 { return false }
	put(common+20, u8(0))
	for i in 0..=ticks {
		ack := get(common+20, u8) == 0
		when #config(RESET_ACK_STALL, false) {
			if recovering { ack = false }
		}
		now := rt.monotonic_ns()
		if now < start || now-start >= ticks*10_000_000 { return false }
		if ack {
			if recovering && rt.invoke(abi.PCI_CHECK_LOCAL_RESET) != 0 { return false }
			barrier()
			return true
		}
		if i == ticks || rt.invoke(abi.SYS_SLEEP_TICK) != 0 { return false }
	}
	return false
}

// Modern PCI queue zero on the diagnostic GPU and keyboard. Drivers
// populate their descriptors before enabling the device with DRIVER_OK.
prepare :: proc "contextless" (dev: ^abi.Device_Info, r: Registers, count: u16, irq: bool, rebuild := false) -> uintptr {
	c := r.common
	if !reset_device(c, 100, rebuild) { return 0 }
	// Only reset completion permits reinitializing a previously live ring.
	// The kernel zeroes these pages on the first launch.
	if rebuild {
		(cast(^[3*abi.PAGE]u8)uintptr(abi.DEVICE_DMA))^ = {}
	}
	put(c+20, u8(1))
	put(c+20, u8(3))
	put(c, u32(1))
	if get(c+4, u32)&1 == 0 { return 0 } // VIRTIO_F_VERSION_1
	put(c+8, u32(0)); put(c+12, u32(0))
	put(c+8, u32(1)); put(c+12, u32(1))
	put(c+20, u8(11))
	if get(c+20, u8) != 11 { return 0 }
	put(c+22, u16(0))
	if get(c+24, u16) < count || get(c+28, u16) != 0 { return 0 }
	offset := u64(get(c+30, u16))*u64(r.multiplier)
	if offset%2 != 0 || offset+2 > u64(r.length) { return 0 }
	put(c+24, count)
	for i in 0..<3 {
		put(c+32+uintptr(i*8), u32(dev.dma[i]))
		put(c+36+uintptr(i*8), u32(dev.dma[i]>>32))
	}
	if irq {
		put(c+26, u16(0))
		if get(c+26, u16) != 0 { return 0 }
	} else {
		put(uintptr(abi.DEVICE_DMA+abi.PAGE), u16(1))
	}
	barrier()
	put(c+28, u16(1))
	return r.notify+uintptr(offset)
}

enable :: proc "contextless" (r: Registers) -> bool {
	barrier()
	put(r.common+20, u8(15))
	return get(r.common+20, u8) == 15
}
