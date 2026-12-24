package kernel

import "os:abi"

// One static Q35 owner. The queue prefix and the return stack share the
// free count. A hold for a queue protects its prefix from ordinary pops
// even when the last general frame is used. Charges below include the
// grant page and user page table. The disk's MSI-X page is optional.
PAIR_QUEUE_PAGES :: len(abi.Device_Info{}.dma)
PAIR_KEY_MIN :: PAIR_QUEUE_PAGES+2+1 // mandatory interrupt table
PAIR_DISK_MIN :: PAIR_QUEUE_PAGES+2+1 // exchange page
Paired_Hold :: struct {
	keyboard, disk: int,
	until: int,
}
paired_hold: Paired_Hold

paired_minimum :: proc "contextless" (claim: ^PCI_Claim) -> Paired_Hold {
	h: Paired_Hold
	for slot in ([2]int{abi.KEYBOARD_SLOT, PAIRED_DISK}) {
		m := claim.slots[slot]
		if m.function == nil || m.function.retired || m.quarantined || m.driver != nil { continue }
		if slot == PAIRED_DISK { h.disk = PAIR_DISK_MIN }
		else { h.keyboard = PAIR_KEY_MIN }
	}
	return h
}

pending_dma :: proc "contextless" (h: Paired_Hold) -> int {
	return PAIR_QUEUE_PAGES*(int(h.keyboard != 0)+int(h.disk != 0))
}

hold_pending :: proc "contextless" (h: Paired_Hold, now: int) {
	if h.keyboard+h.disk == 0 { return }
	paired_hold = h
	// Three bounded selection attempts and two driver probes. Never
	// renew a pending hold on supervisor restart.
	paired_hold.until = now+min(max(int)-now,10*SECOND_NS)
	held_frames += h.keyboard+h.disk
}

release_pending :: proc "contextless" (slot: u64 = 0) {
	if slot == 0 || slot == abi.KEYBOARD_SLOT {
		held_frames -= paired_hold.keyboard
		paired_hold.keyboard = 0
	}
	if slot == 0 || slot == PAIRED_DISK {
		held_frames -= paired_hold.disk
		paired_hold.disk = 0
	}
	if paired_hold.keyboard+paired_hold.disk == 0 { paired_hold.until = 0 }
}

pending_deadline :: proc "contextless" (now, due: int) -> int {
	if paired_hold.until == 0 { return due }
	if now < paired_hold.until { return earlier(due, paired_hold.until) }
	release_pending()
	return due
}
