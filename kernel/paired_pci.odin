package kernel

import "os:abi"

// In the paired image the old slot numbers index private role records.
// Never use them to compute an address. A single trusted Q35 group still
// owns all of these functions. Neither discovery order nor an ID breaks ties.
PAIRED_DISK :: 5
BOOT_TRANSPORT :: 0x10011af4 // Transitional Virtio, never grantable in this profile.

paired_role :: proc "contextless" (f: ^PCI_Function, role: int) -> bool {
	h := f.header
	if h.kind&0x7f != 0 { return false }
	switch role {
	case abi.GPU_SLOT, abi.KEYBOARD_SLOT: return pci_fixture_role(u64(role), h)
	case PAIRED_DISK:
		return h.id == 0x10421af4 && h.class_revision>>16 == 0x0100 ||
		       h.id == 0x00101b36 && h.class_revision>>16 == 0x0108
	case 0: return h.id == BOOT_TRANSPORT && h.class_revision>>16 == 0x0100
	}
	return false
}

paired_unique :: proc "contextless" (inv: ^PCI_Inventory, role: int) -> ^PCI_Function {
	if inv.state != .Ready || inv.count == 0 || inv.functions[0].header.id != 0x29c08086 { return nil }
	found: ^PCI_Function
	for &f in inv.functions[:inv.count] {
		if !paired_role(&f, role) { continue }
		// Count even retired and unsupported candidates. A changed
		// observation cannot turn an ambiguous inventory into a grant.
		if found != nil || f.retired || f.address&0x700 != 0 || f.header.kind != 0 { return nil }
		if f.parent != nil && (role != abi.KEYBOARD_SLOT || f.parent.parent != nil ||
		   f.parent.header.id != 0x000c1b36 || f.parent.header.forwarding != 2) { return nil }
		found = &f
	}
	return found
}

paired_claim :: proc "contextless" (inv: ^PCI_Inventory, claim: ^PCI_Claim) {
	for role in ([?]int{abi.GPU_SLOT, abi.KEYBOARD_SLOT, PAIRED_DISK}) {
		if role == PAIRED_DISK && paired_unique(inv, 0) == nil { continue }
		claim.slots[role].function = paired_unique(inv, role)
	}
}

paired_origin: ^PCI_Function
paired_ecam: u64

paired_root :: proc "contextless" (ecam: u64, read: PCI_Read) -> bool {
	// PCIEXBAR must be enabled, cover all 256 buses, and match MCFG.
	return ecam != 0 && ecam&0xfffffff == 0 && read(0x80000000) == 0x29c08086 &&
	       read(0x80000060) == u32(ecam)|1 && read(0x80000064) == u32(ecam>>32)
}

// PCI bridge windows are inclusive. Only the static Q35 root port
// and its two ordinary memory apertures are eligible here.
paired_window :: proc "contextless" (bridge: PCI_Header, prefetch: bool, base, size: u64) -> bool {
	w := bridge.windows
	pair := w[1] if prefetch else w[0]
	first := u64(pair&0xfff0)<<16
	last := u64(pair&0xfff00000)|0xfffff
	if prefetch {
		if pair&0x000f000f != 0x00010001 { return false }
		first |= u64(w[2])<<32
		last |= u64(w[3])<<32
	} else if pair&0x000f000f != 0 { return false }
	return size > 0 && base >= first && base <= last && size-1 <= last-base
}

// In addition to active-grant checks, reject BAR starts inside a proposed
// mapping, including those on functions with no assigned driver. A BAR
// start cannot establish the extent of an unknown device. The static QEMU
// profile still depends on firmware allocation and trusted emulated devices.
paired_mapping :: proc "contextless" (inv: ^PCI_Inventory, f: ^PCI_Function, bar: u32, base, size: u64) -> bool {
	if f.parent != nil && !paired_window(f.parent.header, f.header.bars[bar]&8 != 0, base, size) { return false }
	for &other in inv.functions[:inv.count] {
		for i := 0; i < len(other.header.bars); i += 1 {
			lo := other.header.bars[i]
			if lo == 0 || lo&1 != 0 { continue }
			address := u64(lo&0xfffffff0)
			selected := &other == f && i == int(bar)
			if lo&6 == 4 {
				if i == 5 { return false }
				i += 1
				address |= u64(other.header.bars[i])<<32
			}
			if !selected && address >= base && address-base < size { return false }
		}
	}
	return true
}
