package init

import "os:abi"
import "os:image"
import "os:catalog"
import hw "os:drivers"
import "os:protocol"
import rt "os:native"
import fs "os:storage"

mounts: fs.Mounts
drivers: [fs.VOLUMES]int // the same one for volumes behind one controller, none while a disk is missing
DISK_SLOT :: 5
MASS_STORAGE :: 1 // PCI base class
disk_slots: [fs.VOLUMES]int // where each volume's drive was found
disk_slot: int // the slot now being configured

#assert(protocol.TEMPORARY_SLOT == len(mounts.volumes))

// Control names one exact instance until init collects its exit.
Provider :: struct {
	control, restarts: int,
	role: Role,
	final_exit: bool,
}
providers: [protocol.POWER_SLOTS]Provider
disk_index: int // the volume now being configured
persistent, storage_enabled: bool
storage_short: bool // a refused start ran out of memory
drive_unknown: bool // a driver refused a drive this installation did not record
drive_shared: bool // two attached drives report the recorded identity
controllers: [fs.VOLUMES]int // block drivers that still hold a controller
served: [fs.VOLUMES]bool // the kernel started a provider for this volume, whatever became of it

provider_access :: proc "contextless" (p: Provider) -> int {
	if p.control > 0 { return p.control }
	if p.restarts+1 >= fs.PROVIDER_ATTEMPTS { return fs.RESTART_LIMIT }
	return fs.OFFLINE
}

root_provider :: proc "contextless" (i: int) -> int {
	if i == len(mounts.collections) { return provider_access(providers[protocol.TEMPORARY_SLOT]) }
	if !persistent { return provider_access(providers[0]) }
	for id, j in mounts.volumes {
		if id != 0 && id == mounts.collections[i] { return provider_access(providers[j]) }
	}
	return fs.OFFLINE
}

launch_role :: proc "contextless" (key, label: string, role: Role, reserve := 0, input_slot := 0, access: ^int = nil) -> int {
	launch: abi.Payload
	n, _ := protocol.encode_launch(launch[:], label, nil)
	return spawn({key = key, label = label}, launch[:n], role, input_slot, reserve=reserve, access=access)
}

launch_provider :: proc "contextless" (i: int) {
	disk_index = i
	p := &providers[i]
	p.final_exit = false
	label := "temporary" if i == protocol.TEMPORARY_SLOT else "persistent" if persistent else "filesystem"
	p.role = .Disk if persistent && i != protocol.TEMPORARY_SLOT else .Storage
	child := launch_role("filesystem", label, p.role, PROVIDER_KEY+i)
	// A refused launch never ran a single instruction.
	if child > 0 && persistent && i < len(served) { served[i] = true }
	if child <= 0 {
		if child == abi.NO_SPACE { storage_short = true }
		retire(PROVIDER_KEY+i)
		return
	}
	// Control stays in its reserved slot. It issues collection grants and
	// also reports the exit, so a provider costs init one handle.
	p.control = child
}

start_storage :: proc "contextless" (index: catalog.Index) {
	bundle := rt.startup().bundle_size
	if _, size := image.find(abi.BUNDLE, bundle, transmute([]u8)string("filesystem")); size == 0 { return }
	storage_enabled = true
	config, size := image.find(abi.BUNDLE, bundle, transmute([]u8)string("mounts"))
	persistent = config != 0
	if !persistent {
		launch_provider(0)
	} else if size == size_of(fs.Mounts) {
		record := cast(^fs.Mounts)uintptr(config)
		if record.version == fs.MOUNTS_VERSION { mounts = record^ }
		retire(DRIVER_KEY)
		find_drives(index)
		for driver, i in drivers {
			if driver > 0 { launch_provider(i) }
			else { retire(PROVIDER_KEY+i) }
		}
	} else {
		drive_unknown = true // A record this init cannot read names no drive.
	}
	when !abi.OFFLINE_KIT { launch_provider(protocol.TEMPORARY_SLOT) }
}

recorded :: proc "contextless" (i: int) -> bool {
	return mounts.volumes[i] != 0 && fs.valid_region(mounts.regions[i])
}

// Ask every attached drive which one it is, before any volume lookup.
// Position and discovery order decide nothing. A second match, or a drive
// that cannot answer, means the recorded drive cannot be told apart.
find_drives :: proc "contextless" (index: catalog.Index) {
	controls, stops: [fs.VOLUMES]int
	reports: [fs.VOLUMES]fs.Drive_Report
	refused: u8
	if !recorded(0) && !recorded(1) && !recorded(2) { drive_unknown = true; return }
	for &r, n in reports {
		seen := abi.pci_observation(rt.startup(), DISK_SLOT+n)
		if seen.lifetime == 0 || seen.class_revision>>24 != MASS_STORAGE { continue }
		controls[n], stops[n], r = ask_drives(index, DISK_SLOT+n)
		if r.answered == 0 { refused = 1<<fs.VOLUMES-1; continue }
		refused |= r.refused|r.shared
		if r.shared != 0 { drive_shared = true }
		if r.held|r.refused|r.shared == 0 { drive_unknown = true }
	}
	needed: [fs.VOLUMES]bool
	missing := false
	for &driver, i in drivers {
		bit := u8(1)<<uint(i)
		holder, count := 0, 0
		for r, n in reports { if r.held&bit != 0 { holder = n; count += 1 } }
		if count > 1 { drive_shared = true }
		if count != 1 || refused&bit != 0 || !recorded(i) { missing |= recorded(i); continue }
		driver, disk_slots[i], needed[holder] = controls[holder], DISK_SLOT+holder, true
	}
	for control, n in controls {
		if control <= 0 { continue }
		// An unused driver stays, idle, while a person may still need it. The
		// kernel would not give its controller to another one this boot.
		if !needed[n] && !missing { stop_unadmitted(control, stops[n]); continue }
		rt.close(stops[n])
		controllers[n] = control
	}
}

// A driver without a single drive leaves by itself and reports why.
ask_drives :: proc "contextless" (index: catalog.Index, slot: int) -> (control, stop: int, report: fs.Drive_Report) {
	disk_slot = slot
	control = launch_role("block", "block", .Driver, access=&stop)
	if control <= 0 {
		if control == abi.NO_SPACE { storage_short = true }
		return 0, 0, {}
	}
	ready := rt.invoke(abi.SYS_CONTROL_ENDPOINT, control, hw.BLOCK_READY)
	if ready > 0 {
		defer rt.close(ready)
		if probe(index, ready, hw.BLOCK_READY) && rt.message().length == size_of(report) {
			report = (cast(^fs.Drive_Report)&rt.message().bytes[0])^
			if report.answered == fs.DRIVES_ANSWERED && driver_active(control, slot) { return control, stop, report }
		}
	}
	exit := stop_unadmitted(control, stop)
	report = transmute(fs.Drive_Report)u32(exit.exit_code) if exit.kind == .Exited else {}
	if report.answered != fs.DRIVES_ANSWERED || report.held != 0 { report = {} }
	return 0, 0, report
}

when abi.OFFLINE_KIT {
	storage_missing :: proc "contextless" () -> bool {
		found := false
		for id, i in mounts.volumes {
			if id != 0 && providers[i].control == 0 { return true }
			found |= id != 0
		}
		return !found
	}

	// A selected disk belongs to the startup set. Without a selection the
	// desktop still starts and reports why storage is offline.
	reserve_storage :: proc "contextless" () -> int {
		if selection.builds[2] == 0 { return 0 }
		if rc := reserve_role("block", .Driver, DRIVER_KEY); !reserved(rc) { return rc }
		rc := reserve_role("filesystem", .Disk, PROVIDER_KEY)
		return 0 if reserved(rc) else rc
	}
}

// The same boot observation binds both the kernel attachment and the
// issuer's read-only startup packet. Providers get neither authority.
configure_driver :: proc "contextless" (start: ^abi.Startup, child: int) -> int {
	slot := disk_slot
	lifetime := abi.pci_observation(rt.startup(), slot).lifetime
	if lifetime == 0 { return abi.NOT_FOUND }
	when #config(STALE_BLOCK_TEST, false) {
		// Leave the actual attachment intact and present a stale issuer packet.
		lifetime += 1
	}
	start.data_len = size_of(fs.Block_Grant)
	grant := cast(^fs.Block_Grant)&start.data[0]
	grant^ = {version=fs.BLOCK_GRANT_VERSION, lifetime=lifetime}
	for &v, i in grant.volumes {
		if recorded(i) { v = {mounts.regions[i], mounts.drives[i], mounts.layouts[i]} }
	}
	return attach_device(child, slot)
}

configure_disk :: proc "contextless" (start: ^abi.Startup, child: int) -> int {
	driver := drivers[disk_index]
	rc := attach_device(child, disk_slots[disk_index], driver, disk_index)
	if rc != 0 { return rc }
	slot := protocol.add_grant(start, "disk")
	if slot < 0 { return slot }
	id := mounts.volumes[disk_index]
	start.data[fs.PROVIDER_INDEX] = u8(disk_index)
	start.data[fs.PROVIDER_ATTEMPT] = u8(providers[disk_index].restarts)
	copy(start.data[fs.VOLUME_OFFSET:], (cast(^[8]u8)&id)[:])
	if rc := rt.grant_endpoint(child, slot, driver, fs.BLOCK+u64(disk_index)); rc != 0 { return rc }
	if id != mounts.collections[0] { return 0 }
	slot = protocol.add_grant(start, "live")
	if slot < 0 { return slot }
	return rt.grant_endpoint(child, slot, abi.SELF, fs.LIVE_BUILDS)
}

// Only a collected completion can establish permanent exit. Spending the
// last retry on an unsuccessful construction does not supply this proof.
provider_exited :: proc "contextless" (p: ^Provider) -> (retry: bool) {
	p.control = 0
	if p.restarts+1 >= fs.PROVIDER_ATTEMPTS {
		p.final_exit = true
		return false
	}
	p.restarts += 1
	return true
}

recover_storage :: proc "contextless" (events: ^rt.Events) {
	for &p, i in providers {
		// The kernel reports a control ready only once its task has exited.
		if !rt.is_ready(events, p.control) { continue }
		watch := rt.invoke(abi.SYS_MAKE_WAIT, p.control)
		if watch <= 0 { rt.exit(1) }
		completion, rc := rt.wait(watch)
		if rc != 0 || completion.kind == .None { rt.exit(1) }
		when #config(BOOT_PROGRESS_TEST, false) {
			if i != protocol.TEMPORARY_SLOT || completion.kind != .Exited || completion.exit_code != 73 { rt.exit(1) }
		}
		if provider_exited(&p) { launch_provider(i) }
		else { retire(PROVIDER_KEY+i) }
	}
}
