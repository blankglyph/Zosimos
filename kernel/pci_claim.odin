package kernel

import "os:abi"

// PC and Q35 have no remapping here. The entire trusted fixture has one
// security owner, pinned to critical init for the boot. These are the
// functions it may assign, not a hardware-derived IOMMU group.
PCI_Claim :: struct {
	owner: ^Task,
	slots: [abi.POINTER_SLOT+1]PCI_Member,
	timing: ^PCI_Function, // Internal GPU companion, never an ATTACH role.
}
PCI_Member :: struct {
	function: ^PCI_Function, // Inventory entries are never reused.
	driver: ^Task,
	quarantined: bool,
}
pci_claim: PCI_Claim

// Keep inventory visibility separate from eligibility for direct access.
pci_fixture_role :: proc "contextless" (slot: u64, h: PCI_Header) -> bool {
	if h.kind&0x7f != 0 { return false }
	switch slot {
	case abi.BOOT_DISPLAY_SLOT: return h.id == 0x11111234 && h.class_revision>>16 == 0x0380
	case abi.GPU_SLOT: return h.id == 0x10501af4 && h.class_revision>>16 == 0x0380
	case abi.KEYBOARD_SLOT, abi.POINTER_SLOT:
		return h.id == abi.VIRTIO_INPUT && input_class(slot, h.class_revision>>16)
	case 5, 6, 7: return h.id == 0x10421af4 || h.id == 0x29228086 || h.id == 0x00101b36
	}
	return false
}

pci_claim_boot :: proc "contextless" (claim: ^PCI_Claim, inv: ^PCI_Inventory, owner: ^Task) -> bool {
	if claim.owner != nil || owner == nil || inv.state != .Ready { return false }
	when abi.OFFLINE_KIT {
		if !paired_root(paired_ecam, pci_read) { return false }
		paired_claim(inv, claim, pci_read)
		claim.owner = owner
		return true
	}
	for &member, slot in claim.slots {
		f := pci_find(inv, 0x80000000 | u32(slot)<<11)
		if f != nil && pci_fixture_role(u64(slot), f.header) { member.function = f }
	}
	when abi.GPU_TIMING { claim.timing = pci_find(inv, 0x80000000 | 10<<11) }
	claim.owner = owner
	return true
}

// Check the original set and the building child before any hardware probe.
// Commit the driver only after its grant succeeds on the one active CPU.
pci_direct_member :: proc "contextless" (claim: ^PCI_Claim, caller, child: ^Task, slot: u64, expected: abi.PCI_Lifetime) -> (^PCI_Member, int) {
	if caller == nil || caller != claim.owner || child == nil || child == caller || child.state != .Building {
		return nil, abi.DENIED
	}
	if slot >= len(claim.slots) { return nil, abi.INVALID }
	member := &claim.slots[slot]
	f := member.function
	if f == nil || f.retired || expected == 0 || expected != f.lifetime { return nil, abi.NOT_FOUND }
	if member.driver != nil || member.quarantined { return nil, abi.BUSY }
	// No combined driver is provisioned in the diagnostic boot set.
	for other in claim.slots { if other.driver == child { return nil, abi.DENIED } }
	return member, 0
}

// The function remains in the claim after its driver exits. No reset or
// transfer is implied. Only the pixel-only display can be handed out again.
pci_drop_driver :: proc "contextless" (claim: ^PCI_Claim, task: ^Task) {
	if task == nil { return }
	for &member, slot in claim.slots {
		if member.driver != task { continue }
		member.driver = nil
		member.quarantined = slot != abi.BOOT_DISPLAY_SLOT
	}
}

// Only the trusted, single-function Virtio block and paired GPU fixtures
// have in-service protocol recovery. No caller-supplied target or scope.
// This rechecks a grant. It cannot police a driver's existing MMIO writes.
pci_check_local_reset :: proc "contextless" (inv: ^PCI_Inventory, claim: ^PCI_Claim, grants: ^[len(DEVICE_SLOTS)]Device, task: ^Task, read: PCI_Read) -> int {
	if task == nil || claim.owner == nil || task == claim.owner { return abi.DENIED }
	for &dev, i in grants^ {
		member := &claim.slots[DEVICE_SLOTS[i]]
		if member.driver != task { continue }
		f := member.function
		if !dev.active || dev.member != member || member.quarantined || f == nil { return abi.DENIED }
		block := DEVICE_SLOTS[i] >= 5 && DEVICE_SLOTS[i] <= 7 && f.header.id == 0x10421af4
		gpu := abi.GPU_GRID && i == GPU_INDEX && f.header.id == 0x10501af4
		if !block && !gpu { return abi.DENIED }
		if !pci_current(inv, f, dev.lifetime, read) || !pci_route_current(inv, &dev, read) { return abi.NOT_FOUND }
		return 0
	}
	return abi.DENIED
}

// Reconcile the owner's retained control with this exact DMA grant. An
// exited child has no live control target. In that case only a quarantined
// member may be observed and no hardware access is necessary.
pci_grant_state :: proc "contextless" (inv: ^PCI_Inventory, claim: ^PCI_Claim, grants: ^[len(DEVICE_SLOTS)]Device,
                                     caller, driver: ^Task, slot: u64, expected: abi.PCI_Lifetime, read: PCI_Read) -> int {
	if caller == nil || caller != claim.owner { return abi.DENIED }
	if slot >= len(claim.slots) || expected == 0 { return abi.INVALID }
	member := &claim.slots[slot]
	f := member.function
	if f == nil || f.retired || f.lifetime != expected { return abi.NOT_FOUND }
	if member.driver != driver { return abi.DENIED }
	if driver == nil {
		if member.quarantined { return int(abi.PCI_Grant_State.Quarantined) }
		return abi.NOT_FOUND
	}
	if member.quarantined { return abi.DENIED }
	for &d, i in grants^ {
		if DEVICE_SLOTS[i] != slot { continue }
		if d.member != member || d.lifetime != expected ||
		   !pci_current(inv, f, expected, read) || !pci_route_current(inv, &d, read) { return abi.NOT_FOUND }
		return int(abi.PCI_Grant_State.Active if d.active else abi.PCI_Grant_State.Prepared)
	}
	return abi.NOT_FOUND
}
