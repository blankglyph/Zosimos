package kernel

import "base:intrinsics"
import "os:abi"

// One static Q35 owner. The queue prefix and the return stack share the
// free count. A hold for a queue protects its prefix from ordinary pops
// even when the last general frame is used. Charges below include the
// grant page and user page table. The disk's MSI-X page is optional.
PAIR_QUEUE_PAGES :: len(abi.Device_Info{}.dma)
PAIR_KEY_MIN :: PAIR_QUEUE_PAGES+2+1 // mandatory interrupt table
PAIR_DISK_MIN :: PAIR_QUEUE_PAGES+2+1 // exchange page
Paired_Hold :: struct {
	keyboard, disk: int, // disk totals every attached candidate
	until: int,
	disks: [PAIRED_DISKS]bool,
}
paired_hold: Paired_Hold

// Separate from the short boot holds. The task and launch pages remain
// on the original keyboard reservation. This protects the spare device
// budget until the only attempt or an explicit withdrawal by its owner.
key_hold: abi.PCI_Lifetime

release_keyboard_hold :: proc "contextless" () {
	if key_hold == 0 { return }
	held_frames -= PAIR_KEY_MIN
	key_hold = 0
}

keyboard_room :: proc "contextless" (pages: []u64, available: int) -> bool {
	return available >= PAIR_KEY_MIN && dma_candidate(pages,PAIR_QUEUE_PAGES,abi.dma_limit(abi.VIRTIO_INPUT))
}

hold_keyboard :: proc "contextless" (task: ^Task, factory: Cap, control, lifetime, version: u64) -> int {
	if task != pci_claim.owner || factory.kind != .Factory || version != abi.PAIRED_POLICY { return abi.DENIED }
	if control == 0 && lifetime == 0 { release_keyboard_hold(); return 0 }
	if lifetime == 0 || key_hold == 0 && !prompt_pending { return abi.INVALID }
	source := lookup(task,control)
	primary, spare := pci_claim.slots[abi.KEYBOARD_SLOT],pci_claim.slots[abi.SPARE_KEYBOARD]
	a,b := primary.function,spare.function
	if source.kind != .Control || primary.driver == nil || primary.driver != source.target ||
	   primary.driver.space.reservation == nil || spare.driver != nil || spare.quarantined ||
	   a == nil || b == nil || a.lifetime == b.lifetime || b.lifetime != abi.PCI_Lifetime(lifetime) ||
	   b.parent == nil || b.parent.input_port.role != .Keyboard || !paired_role(b,abi.KEYBOARD_SLOT) ||
	   !pci_current(&pci_inventory,b,b.lifetime,pci_read) || !paired_regions_current(&pci_inventory,pci_read) ||
	   pci_grant_state(&pci_inventory,&pci_claim,&devices,task,source.target,abi.KEYBOARD_SLOT,a.lifetime,pci_read) !=
	   int(abi.PCI_Grant_State.Active) { return abi.DENIED }
	if key_hold != 0 { return 0 if key_hold == b.lifetime else abi.DENIED }
	if !keyboard_room(free_list[:unissued],free_count-held_frames) { return abi.NO_SPACE }
	key_hold = b.lifetime
	held_frames += PAIR_KEY_MIN
	return 0
}

paired_minimum :: proc "contextless" (claim: ^PCI_Claim) -> Paired_Hold {
	h: Paired_Hold
	pending := proc "contextless" (m: ^PCI_Member) -> bool {
		return m.function != nil && !m.function.retired && !m.quarantined && m.driver == nil
	}
	if pending(&claim.slots[abi.KEYBOARD_SLOT]) { h.keyboard = PAIR_KEY_MIN }
	for &held, i in h.disks {
		held = pending(&claim.slots[PAIRED_DISK+i])
		if held { h.disk += PAIR_DISK_MIN }
	}
	return h
}

pending_dma :: proc "contextless" (h: Paired_Hold) -> int {
	return PAIR_QUEUE_PAGES*(int(h.keyboard != 0)+h.disk/PAIR_DISK_MIN)
}

hold_pending :: proc "contextless" (h: Paired_Hold, now: int) {
	if h.keyboard+h.disk == 0 { return }
	paired_hold = h
	// Three bounded selection attempts and one probe per driver. Never
	// renew a pending hold on supervisor restart.
	// The volatile write keeps the record whole for the debugger tests.
	intrinsics.volatile_store(&paired_hold.until, now+min(max(int)-now,10*SECOND_NS))
	held_frames += h.keyboard+h.disk
}

release_pending :: proc "contextless" (slot: u64 = 0) {
	if slot == 0 || slot == abi.KEYBOARD_SLOT {
		held_frames -= paired_hold.keyboard
		paired_hold.keyboard = 0
	}
	for &held, i in paired_hold.disks {
		if !held || slot != 0 && slot != u64(PAIRED_DISK+i) { continue }
		held = false
		held_frames -= PAIR_DISK_MIN
		paired_hold.disk -= PAIR_DISK_MIN
	}
	if paired_hold.keyboard+paired_hold.disk == 0 { paired_hold.until = 0 }
}

pending_deadline :: proc "contextless" (now, due: int) -> int {
	if paired_hold.until == 0 { return due }
	if now < paired_hold.until { return earlier(due, paired_hold.until) }
	release_pending()
	return due
}
