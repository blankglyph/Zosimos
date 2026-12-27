package kernel

import "os:abi"

// In the paired image the old slot numbers index private role records.
// Never use them to compute an address. A single trusted Q35 group still
// owns all of these functions. Neither discovery order nor an ID breaks ties.
// Several disks may be attached. Each gets its own record and its own driver,
// which reports the drive's identity. The trusted owner keeps the one match.
PAIRED_DISK :: 5
PAIRED_DISKS :: 3
BOOT_TRANSPORT :: 0x10011af4 // Transitional Virtio, never grantable in this profile.

paired_role :: proc "contextless" (f: ^PCI_Function, role: int) -> bool {
	h := f.header
	if h.kind&0x7f != 0 { return false }
	switch role {
	case abi.GPU_SLOT, abi.KEYBOARD_SLOT, abi.POINTER_SLOT: return pci_fixture_role(u64(role), h)
	case PAIRED_DISK..<PAIRED_DISK+PAIRED_DISKS:
		// Only a SATA controller that is a root-bus device of its own. The one built
		// into Q35 shares its device with other functions. It and any behind a bridge
		// stay out of the count, so their presence never holds up another disk.
		if h.id == 0x29228086 {
			return h.class_revision>>8 == 0x010601 && h.kind == 0 && f.address&0x700 == 0 && f.parent == nil
		}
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

// The nth attached disk in inventory order, or nothing at all if any
// candidate cannot be examined. A match is only unique among all of them.
paired_disk :: proc "contextless" (inv: ^PCI_Inventory, n: int) -> ^PCI_Function {
	if inv.state != .Ready || inv.count == 0 || inv.functions[0].header.id != 0x29c08086 { return nil }
	found: ^PCI_Function
	count := 0
	for &f in inv.functions[:inv.count] {
		if !paired_role(&f, PAIRED_DISK) { continue }
		if f.retired || f.address&0x700 != 0 || f.header.kind != 0 || f.parent != nil || count == PAIRED_DISKS { return nil }
		if count == n { found = &f }
		count += 1
	}
	return found
}

paired_claim :: proc "contextless" (inv: ^PCI_Inventory, claim: ^PCI_Claim, read: PCI_Read) {
	if inv.state != .Ready || inv.count == 0 || inv.functions[0].header.id != 0x29c08086 { return }
	claim.slots[abi.GPU_SLOT].function = paired_unique(inv, abi.GPU_SLOT)
	for &f in inv.functions[:inv.count] {
		if f.header.id == 0x000c1b36 && f.header.kind&0x7f == 1 && f.parent == nil && !f.retired {
			f.input_port = paired_input_port(&f, read)
		}
	}
	for primary in ([?]int{abi.KEYBOARD_SLOT, abi.POINTER_SLOT}) {
		spare := abi.SPARE_KEYBOARD if primary == abi.KEYBOARD_SLOT else abi.SPARE_POINTER
		claim.slots[primary].function, claim.slots[spare].function = paired_inputs(inv, primary)
	}
	if paired_unique(inv, 0) == nil { return }
	for i in 0..<PAIRED_DISKS { claim.slots[PAIRED_DISK+i].function = paired_disk(inv, i) }
}

paired_origin: ^PCI_Function
paired_ecam: u64

paired_root :: proc "contextless" (ecam: u64, read: PCI_Read) -> bool {
	// PCIEXBAR must be enabled, cover all 256 buses, and match MCFG.
	return ecam != 0 && ecam <= abi.MAX_PHYSICAL-(1<<28) && ecam&0xfffffff == 0 && read(0x80000000) == 0x29c08086 &&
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

// Read-only profiles for the closed Q35 fixture. A matching vendor
// and device on another platform cannot establish the size of a BAR.
paired_extent :: proc "contextless" (h: PCI_Header, bar: u32) -> u64 {
	if bar >= len(h.bars) { return 0 }
	flags := h.bars[bar]&15
	class := h.class_revision>>16
	switch h.id {
	case 0x00101b36:
		if class == 0x0108 && bar == 0 && flags == 4 { return 16384 }
	case 0x000c1b36:
		if class == 0x0604 && bar == 0 && flags == 0 { return 4096 }
	case 0x29228086:
		if class == 0x0106 && bar == 5 && flags == 0 { return 4096 }
	case BOOT_TRANSPORT, 0x10421af4, abi.VIRTIO_INPUT, 0x10501af4:
		if h.id == abi.VIRTIO_INPUT {
			if class != 0x0900 && class != 0x0902 && class != 0x0980 { return 0 }
		} else if h.id == 0x10501af4 {
			if class != 0x0380 { return 0 }
		} else if class != 0x0100 { return 0 }
		if bar == 1 && flags == 0 { return 4096 }
		if bar == 4 && flags == 12 { return 16384 }
	}
	return 0
}

// The exclusion proof depends on unclaimed functions too. Recheck
// recorded headers in parent-first order at admission and activation.
// Static topology only. An observed change invalidates the shared proof
// for this boot. Do not walk descendants through a changed bridge.
paired_regions_current :: proc "contextless" (inv: ^PCI_Inventory, read: PCI_Read) -> bool {
	if inv.state != .Ready || inv.count == 0 { return false }
	for &p in inv.functions[:inv.count] {
		if p.retired { return false }
		id := read(p.address)
		if id != p.header.id || pci_header(p.address,id,read) != p.header || !paired_port_current(&p, read) {
			pci_retire(inv,&inv.functions[0])
			return false
		}
	}
	return true
}

paired_mapping :: proc "contextless" (inv: ^PCI_Inventory, f: ^PCI_Function, bar: u32, base, size: u64) -> bool {
	if bar >= len(f.header.bars) || size == 0 || base == 0 || base >= abi.MAX_PHYSICAL ||
	   size > abi.MAX_PHYSICAL-base || base%size != 0 { return false }
	if paired_ecam != 0 && base < paired_ecam+(1<<28) && paired_ecam < base+size { return false }
	if f.parent != nil && !paired_window(f.parent.header, f.header.bars[bar]&8 != 0, base, size) { return false }
	found := false
	for &other in inv.functions[:inv.count] {
		for i := 0; i < len(other.header.bars); i += 1 {
			lo := other.header.bars[i]
			if lo == 0 || lo&1 != 0 { continue }
			address := u64(lo&0xfffffff0)
			selected := &other == f && i == int(bar)
			extent := paired_extent(other.header,u32(i))
			if lo&6 == 4 {
				if i == 5 { return false }
				i += 1
				address |= u64(other.header.bars[i])<<32
			} else if lo&6 != 0 { return false }
			if address == 0 || address >= abi.MAX_PHYSICAL { return false }
			if selected {
				if address != base || extent != size { return false }
				found = true
				continue
			}
			// For an unrecognized competitor, the largest naturally
			// aligned power of two is an exclusion bound only. It
			// can deny a grant and can never establish an entitlement.
			if extent == 0 { extent = address & (~address+1) }
			if address%extent != 0 || extent > abi.MAX_PHYSICAL-address ||
			   address < base+size && base < address+extent { return false }
		}
	}
	return found
}

// The trusted owner loads the exact sealed executable. The kernel checks
// that the proposed role and mode belong to this policy generation and
// that the control still names the selected, live supervisor instance.
// Never consume the control here. Init alone owns its completion.
paired_authority :: proc "contextless" (owner: ^Task, slot: u64, request: abi.Paired_Attachment) -> (u64, int) {
	if request.version != abi.PAIRED_POLICY || request.keyboard_modes&~abi.KEYBOARD_MODES != 0 { return 0, abi.DENIED }
	queue: u64
	switch slot {
	case abi.GPU_SLOT: if request.build != 1 { return 0, abi.DENIED }
	case abi.POINTER_SLOT, abi.SPARE_POINTER: if request.build != 5 { return 0, abi.DENIED }
	case PAIRED_DISK..<PAIRED_DISK+PAIRED_DISKS: if request.build != 3 { return 0, abi.DENIED }
	case abi.KEYBOARD_SLOT, abi.SPARE_KEYBOARD:
		if request.build == 2 && request.keyboard_modes&abi.KEYBOARD_64 != 0 { queue = 64 }
		else if request.build == 4 && request.keyboard_modes == abi.KEYBOARD_32 { queue = 32 }
		else { return 0, abi.DENIED }
	case: return 0, abi.DENIED
	}
	if !standby_allowed(&pci_claim,slot) { return 0,abi.DENIED }
	cap := lookup(owner,request.control)
	coordinator := cap.target
	if cap.kind != .Control || coordinator == nil { return 0, abi.DENIED }
	// The task's space is cleared on exit. Its reserved slot and the
	// exact handle generation survive until the owner collects it.
	for r, i in reservations {
		if r.key != abi.COORDINATOR_KEY || &tasks[i] != coordinator ||
		   r.slot != int(abi.slot_of(request.control)) { continue }
		if coordinator.state == .Exited { return 0, abi.SELECT_AGAIN }
		if coordinator.state == .Building || coordinator.state == .Free { return 0, abi.DENIED }
		return queue, 0
	}
	return 0, abi.DENIED
}
