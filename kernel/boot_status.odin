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

admission_reported, prompt_pending: bool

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
			// Advisory reports leave the one-shot admission and first
			// prompt state untouched, including after coordinator loss.
			if stage == u64(abi.Boot_Stage.Storage_Offline) || stage == u64(abi.Boot_Stage.Coordinator_Stopped) ||
			   stage >= u64(abi.Boot_Stage.Disk_Absent) && stage <= u64(abi.Boot_Stage.Storage_Memory) {
				if task != &tasks[0] || cap.kind != .Factory || c != 0 || d != 0 { return abi.DENIED }
				if stage != u64(abi.Boot_Stage.Coordinator_Stopped) { release_pending(PAIRED_DISK) }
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
		paired_status(abi.Boot_Stage(stage))
		if first && !prompt_pending && !serial_present() { return abi.NOT_FOUND }
		return 0
	} else { return abi.INVALID }
}
