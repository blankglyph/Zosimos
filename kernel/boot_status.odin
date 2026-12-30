package kernel

import "os:abi"

paired_status :: proc "contextless" (stage: abi.Boot_Stage) {
	when abi.GPU_GRID {
		if port_in(0xe9) == 0xe9 { port_out(0xe9, u8(stage)) }
	}
}

// QEMU 16550 scratch register. Probe only before delegation, restore
// its contents and leave the receive FIFO and interrupt state untouched.
serial_present :: proc "contextless" () -> bool {
	old := port_in(0x3ff)
	defer port_out(0x3ff, old)
	for value in ([2]u8{0x55, 0xaa}) {
		port_out(0x3ff, value)
		if port_in(0x3ff) != value { return false }
	}
	return true
}

// A second serial port on which only the launcher speaks. It attaches one when
// it protects a disk and can end that. Without it every byte reads as ones.
ANSWER_PORT :: 0x2e8

// Init chooses the drive by its role and its place behind the controller. The address comes from
// the live claim, so a request can only name a function that init may grant.
// c is the slot and, for Keep_Disk, one byte above it that says what to do.
check_release :: proc "contextless" (task: ^Task, cap: Cap, stage, c, d: u64, claim: ^PCI_Claim) -> (address: u32, rc: int) {
	if task != &tasks[0] || cap.kind != .Factory { return 0, abi.DENIED }
	if stage == u64(abi.Boot_Stage.Release_Answer) { return 0, 0 if c|d == 0 else abi.INVALID }
	slot, verb := c&0xff, c>>8
	if slot < PAIRED_DISK || slot >= PAIRED_DISK+PAIRED_DISKS || u32(d) == 0 || verb > 0xff ||
	   (verb != 0) != (stage == u64(abi.Boot_Stage.Keep_Disk)) { return 0, abi.INVALID }
	member := &claim.slots[slot]
	if member.function == nil || member.driver == nil || member.quarantined { return 0, abi.NOT_FOUND }
	return member.function.address, 0
}

launcher_release :: proc "contextless" (task: ^Task, cap: Cap, stage, c, d: u64) -> int {
	address, rc := check_release(task, cap, stage, c, d, &pci_claim)
	if rc != 0 { return rc }
	line := port_in(ANSWER_PORT+5)
	if line == 0xff || port_in(0xe9) != 0xe9 { return abi.NOT_FOUND }
	if stage == u64(abi.Boot_Stage.Release_Answer) {
		return int(port_in(ANSWER_PORT)) if line&1 != 0 else abi.WOULD_BLOCK
	}
	port_out(ANSWER_PORT+2, 7) // Keep a whole answer and drop an older one.
	// A stop can interrupt any OUT. Keep every operand disjoint from
	// control codes, even tokens containing the new fatal codes.
	keep := stage == u64(abi.Boot_Stage.Keep_Disk)
	paired_status(.Keep_Nibbles if keep else .Release_Nibbles)
	words := [4]u32{address, u32(d>>32), u32(d), u32(c>>8)}
	for word in words[:4 if keep else 3] {
		for shift in 0..<uint(8) { port_out(0xe9, u8((word>>(4*shift))&15)) }
	}
	return 0
}

admission_reported, prompt_pending, prompt_confirmed: bool

check_boot_status :: proc "contextless" (task: ^Task, cap: Cap, stage, c, d: u64) -> int {
	if task != &tasks[0] || cap.kind != .Factory { return abi.DENIED }
	if admission_reported {
		if !prompt_pending { return abi.DENIED }
		if c != 0 || d != 0 || stage < u64(abi.Boot_Stage.Interactive) || stage > u64(abi.Boot_Stage.Desktop_Stopped) {
			return abi.INVALID
		}
		return 0
	}
	if stage == u64(abi.Boot_Stage.Admitted) {
		if c == 0 || d == 0 || c == d { return abi.INVALID }
		return 0
	}
	when abi.OFFLINE_KIT {
		if stage == u64(abi.Boot_Stage.Selection_Unavailable) && c == 0 && d == 0 { return 0 }
	}
	if stage == u64(abi.Boot_Stage.Startup_Memory) && c == 0 && d == 0 { return 0 }
	if c != 0 || d != 0 || stage < u64(abi.Boot_Stage.Display) || stage > u64(abi.Boot_Stage.Keyboard) {
		return abi.INVALID
	}
	return 0
}

// The fixed boot claim pins the original functions. Resolve full control
// handles, then reconcile each live driver with its grant and current route.
// Return the unavailable role without publishing or consuming a report.
check_boot_pair :: proc "contextless" (task: ^Task, display, keyboard: u64, inv: ^PCI_Inventory,
                                        claim: ^PCI_Claim, grants: ^[len(DEVICE_SLOTS)]Device, read: PCI_Read) -> int {
	for handle, i in ([2]u64{display, keyboard}) {
		slot := u64(abi.GPU_SLOT) if i == 0 else u64(abi.KEYBOARD_SLOT)
		failure := abi.Boot_Stage.Display if i == 0 else abi.Boot_Stage.Keyboard
		control := lookup(task, handle)
		driver := control.target
		f := claim.slots[slot].function
		if control.kind != .Control || driver == nil || driver.state == .Free ||
		   driver.state == .Building || driver.state == .Exited || f == nil ||
		   pci_grant_state(inv, claim, grants, task, driver, slot, f.lifetime, read) != int(abi.PCI_Grant_State.Active) {
			return int(failure)
		}
	}
	return 0
}

report_admission :: proc "contextless" (task: ^Task, cap: Cap, stage, c, d: u64) -> int {
	when abi.GPU_GRID {
		when abi.OFFLINE_KIT {
			if stage >= u64(abi.Boot_Stage.Release_Disk) && stage <= u64(abi.Boot_Stage.Keep_Disk) {
				return launcher_release(task, cap, stage, c, d)
			}
			// Advisory reports leave the one-shot admission and first
			// prompt state untouched, including after coordinator loss.
			if stage == u64(abi.Boot_Stage.Storage_Offline) || stage == u64(abi.Boot_Stage.Coordinator_Stopped) ||
			   stage == u64(abi.Boot_Stage.Disk_Unrecognized) ||
			   stage >= u64(abi.Boot_Stage.Disk_Absent) && stage <= u64(abi.Boot_Stage.Storage_Memory) {
				if task != &tasks[0] || cap.kind != .Factory || c != 0 || d != 0 { return abi.DENIED }
				if stage != u64(abi.Boot_Stage.Coordinator_Stopped) {
					for i in 0..<PAIRED_DISKS { release_pending(u64(PAIRED_DISK+i)) }
				}
				paired_status(abi.Boot_Stage(stage))
				return 0
			}
		}
		if rc := check_boot_status(task, cap, stage, c, d); rc != 0 { return rc }
		if stage == u64(abi.Boot_Stage.Admitted) {
			// Single active CPU, no scheduling point between validation
			// and publication. Later driver loss belongs to supervision.
			rc := check_boot_pair(task, c, d, &pci_inventory, &pci_claim, &devices, pci_read)
			if rc != 0 { return rc }
		}
		// Only admission opens a second, final report. COM1 may already
		// have been delegated by the time a later stage arrives.
		when abi.OFFLINE_KIT { release_pending() }
		first := !admission_reported
		admission_reported = true
		prompt_pending = stage == u64(abi.Boot_Stage.Admitted)
		prompt_confirmed = stage == u64(abi.Boot_Stage.Interactive)
		paired_status(abi.Boot_Stage(stage))
		if first && !prompt_pending && !serial_present() { return abi.NOT_FOUND }
		return 0
	} else { return abi.INVALID }
}
