package kernel

import "os:abi"

foreign {
	port_out16 :: proc "c" (port, data: u16) ---
}

// Only the QEMU Q35 fixture uses this S5 encoding. Require its host
// bridge, ICH9 LPC and a PM base matching the firmware timer.
guest_power :: proc "contextless" (action: u64) -> int {
	if action != abi.POWER_OFF && action != abi.POWER_RESET { return abi.INVALID }
	if ticks_per_slice == 0 || pci_read(0x80000000) != 0x29c08086 ||
	   pci_read(0x8000f800) != 0x29188086 { return abi.NOT_FOUND }
	base := pci_read(0x8000f840) & 0xff80
	if base == 0 || base+8 != platform_timer { return abi.NOT_FOUND }
	when abi.OFFLINE_KIT { paired_status(.Restart if action == abi.POWER_RESET else .Shutdown) }
	if action == abi.POWER_RESET { port_out(0xcf9, 0x06) }
	else { port_out16(u16(base+4), 0x2000) }
	// No acknowledgement can be delivered on successful power loss.
	return abi.INVALID
}

platform_timer: u32
