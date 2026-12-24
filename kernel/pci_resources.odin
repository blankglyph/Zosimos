package kernel

import "os:abi"

// The trusted devices have at most one route, from a fixed vector per
// function. Keep the configuration that justified its reservation.
PCI_Route :: struct {
	reg, control, table_desc, pba_desc: u32,
}

pci_route :: proc "contextless" (f: ^PCI_Function, read: PCI_Read) -> (PCI_Route, int) {
	base := f.address
	at := read(base+52)&255
	seen: u64
	for at != 0 {
		if at < 64 || at%4 != 0 { return {}, abi.INVALID }
		bit := u64(1)<<(at/4)
		if seen&bit != 0 { return {}, abi.INVALID }
		seen |= bit
		reg := base+at
		cap := read(reg)
		if cap&255 == 0x11 {
			if at > 244 { return {}, abi.INVALID }
			return {reg,cap,read(reg+4),read(reg+8)}, 0
		}
		if cap&255 == 5 && f.header.id == 0x29228086 {
			if at > 240 { return {}, abi.INVALID }
			return {reg,cap,0,0}, 0
		}
		at = (cap>>8)&255
	}
	return {}, 0
}

// Call after pci_current. A changed capability invalidates the original
// grant even when all the BAR addresses happen to remain the same.
pci_route_current :: proc "contextless" (inv: ^PCI_Inventory, d: ^Device, read: PCI_Read) -> bool {
	f := d.member.function
	if f.retired { return false }
	route, rc := pci_route(f, read)
	if rc == 0 && route == d.route { return true }
	pci_retire(inv, f)
	return false
}

// Only the fixture's common table and pending-array BAR is supported.
// Validate the full regions, including vectors we never program.
msix_regions :: proc "contextless" (route: PCI_Route, size, exposed: u64) -> bool {
	count := u64((route.control>>16)&0x7ff)+1
	t, p := u64(route.table_desc&~7), u64(route.pba_desc&~7)
	te, pe := t+16*count, p+8*((count+63)/64)
	return route.table_desc&7 == route.pba_desc&7 && route.table_desc&7 <= 5 &&
	       t >= exposed && p >= exposed && te <= size && pe <= size &&
	       (te <= p || pe <= t) && t%abi.PAGE <= abi.PAGE-16
}

pci_memory_bar :: proc "contextless" (f: ^PCI_Function, bar: u32) -> (u64, bool) {
	if bar > 5 { return 0, false }
	for i: u32 = 0; i < bar; i += 1 {
		if f.header.bars[i]&7 == 4 {
			i += 1
			if i == bar { return 0, false }
		}
	}
	lo := f.header.bars[bar]
	if lo&7 != 0 && lo&7 != 4 { return 0, false }
	base := u64(lo&0xfffffff0)
	if lo&4 != 0 {
		if bar == 5 { return 0, false }
		base |= u64(f.header.bars[bar+1])<<32
	}
	return base, base >= 1<<20 && base < ADDRESS
}

pci_range_free :: proc "contextless" (base, size: u64, grants: []Device) -> bool {
	if size < abi.PAGE || size > 65536 || size&(size-1) != 0 ||
	   base < 1<<20 || base > ADDRESS-size || base%size != 0 { return false }
	// The fixed platform owns the I/O and local APIC, chipset and
	// firmware window even when a descriptor does not list them.
	if base < 1<<32 && base+size > 0xfec00000 { return false }
	for d in grants {
		if base < d.end && d.base < base+size || base < d.irq_end && d.irq_base < base+size { return false }
	}
	when abi.GPU_TIMING {
		if timing_base != 0 && base < timing_base+2*abi.PAGE && timing_base < base+size { return false }
	}
	return true
}

// No task can interleave between this budget check and the allocations
// on the one active CPU. Held frames are excluded by the caller.
pci_budget :: proc "contextless" (available, cost: int, route: PCI_Route, can_route, required: bool, slot: int) -> (bool, int) {
	if available < cost { return false, abi.NO_SPACE }
	if !can_route || route.reg == 0 {
		if required { return false, abi.NOT_FOUND }
		return false, 0
	}
	if slot <= 0 || route.control&255 == 0x11 && available == cost {
		if required { return false, abi.NO_SPACE }
		return false, 0
	}
	return true, 0
}

irq_slot :: proc "contextless" (child: ^Task) -> int {
	// Leave the low slots available for the named startup grants.
	for i := len(child.caps)-1; i > abi.SELF; i -= 1 {
		if grant_slot_available(child, u64(i)) && child.generations[i] <= MAX_GENERATION { return i }
	}
	return 0
}

resource_offer :: proc "contextless" (d: ^Device) -> ^abi.PCI_Offer {
	return cast(^abi.PCI_Offer)uintptr(ram_address(d.info)+abi.PCI_OFFER_OFFSET)
}

// No requests for addresses, counts above the approved shape or changes
// to the chosen fallback are accepted during activation.
activation_matches :: proc "contextless" (info: ^abi.Device_Info, offer: abi.PCI_Offer, bar, bytes, pages, vectors: u64) -> bool {
	return offer.version == abi.PCI_RESOURCE_VERSION && info.bar == bar && info.bytes == bytes &&
	       offer.dma_pages == pages && offer.vectors == vectors
}
