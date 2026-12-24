package init

import "os:abi"
import "os:image"
import "os:catalog"
import hw "os:drivers"
import "os:protocol"
import rt "os:native"
import fs "os:storage"

mounts: fs.Mounts
drivers: [3]int

#assert(protocol.TEMPORARY_SLOT == len(mounts.volumes))

// Before exit, watch is the provider lifetime endpoint. Once control
// has been consumed, watch is the wait for that exact instance.
Provider :: struct {
	control, watch, restarts: int,
	role: Role,
	final_exit: bool,
}
providers: [protocol.POWER_SLOTS]Provider
disk_index: int
persistent, storage_enabled: bool
storage_short: bool // a refused start ran out of memory

provider_access :: proc "contextless" (p: Provider) -> int {
	if p.control > 0 { return p.control }
	if p.watch == 0 && p.restarts+1 >= fs.PROVIDER_ATTEMPTS { return fs.RESTART_LIMIT }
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
	if child <= 0 {
		if child == abi.NO_SPACE { storage_short = true }
		retire(PROVIDER_KEY+i)
		return
	}
	// Keep control in its reserved slot for issuing collection grants.
	// A private endpoint closes on exit. If the provider has already
	// exited, convert directly to a wait for the retained completion.
	lifetime := rt.invoke(abi.SYS_CONTROL_ENDPOINT, child, 0)
	if lifetime > 0 {
		p.control, p.watch = child, lifetime
	} else {
		p.watch = provider_wait(child)
	}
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
		for id, i in mounts.volumes {
			if id != 0 && fs.valid_region(mounts.regions[i]) && start_driver(index, i) { launch_provider(i) }
			else { retire(PROVIDER_KEY+i) }
		}
	}
	when !abi.OFFLINE_KIT { launch_provider(protocol.TEMPORARY_SLOT) }
}

start_driver :: proc "contextless" (index: catalog.Index, i: int) -> bool {
	disk_index = i
	stop: int
	drivers[i] = launch_role("block", "block", .Driver, access=&stop if abi.OFFLINE_KIT else nil)
	if drivers[i] <= 0 {
		if drivers[i] == abi.NO_SPACE { storage_short = true }
		return false
	}
	when abi.OFFLINE_KIT {
		ready := rt.invoke(abi.SYS_CONTROL_ENDPOINT, drivers[i], hw.BLOCK_READY)
		ok := ready > 0 && probe(index, ready, hw.BLOCK_READY)
		if ready > 0 { rt.close(ready) }
		if !ok || !driver_active(drivers[i], 5+i) {
			stop_unadmitted(drivers[i], stop)
			drivers[i] = 0
			return false
		}
		rt.close(stop)
	}
	return true
}

when abi.OFFLINE_KIT {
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
	slot := 5+disk_index
	lifetime := abi.pci_observation(rt.startup(), slot).lifetime
	if lifetime == 0 { return abi.NOT_FOUND }
	when #config(STALE_BLOCK_TEST, false) {
		// Leave the actual attachment intact and present a stale issuer packet.
		lifetime += 1
	}
	start.data_len = size_of(fs.Block_Grant)
	(cast(^fs.Block_Grant)&start.data[0])^ = {fs.BLOCK_GRANT_VERSION, lifetime, mounts.regions[disk_index]}
	return attach_device(child, slot)
}

configure_disk :: proc "contextless" (start: ^abi.Startup, child: int) -> int {
	driver := drivers[disk_index]
	rc := attach_device(child, 5+disk_index, driver)
	if rc != 0 { return rc }
	slot := protocol.add_grant(start, "disk")
	if slot < 0 { return slot }
	id := mounts.volumes[disk_index]
	start.data[fs.PROVIDER_ATTEMPT] = u8(providers[disk_index].restarts)
	copy(start.data[fs.VOLUME_OFFSET:], (cast(^[8]u8)&id)[:])
	if rc := rt.grant_endpoint(child, slot, driver, fs.BLOCK); rc != 0 { return rc }
	if id != mounts.collections[0] { return 0 }
	slot = protocol.add_grant(start, "live")
	if slot < 0 { return slot }
	return rt.grant_endpoint(child, slot, abi.SELF, fs.LIVE_BUILDS)
}

provider_wait :: proc "contextless" (control: int) -> int {
	watch := rt.invoke(abi.SYS_MAKE_WAIT, control)
	if watch <= 0 { rt.exit(1) }
	return watch
}

// Only a collected completion can establish permanent exit. Spending the
// last retry on an unsuccessful construction does not supply this proof.
provider_exited :: proc "contextless" (p: ^Provider) -> (retry: bool) {
	p.watch = 0
	if p.restarts+1 >= fs.PROVIDER_ATTEMPTS {
		p.final_exit = true
		return false
	}
	p.restarts += 1
	return true
}

recover_storage :: proc "contextless" (events: ^rt.Events) {
	for &p, i in providers {
		if !rt.is_ready(events, p.watch) && !rt.is_closed(events, p.watch) { continue }
		if p.control > 0 {
			// Closure or unexpected readiness alone cannot authorize a
			// restart. Only collect after the kernel reports actual exit.
			rt.close(p.watch)
			p.watch = provider_wait(p.control)
			p.control = 0
			continue
		}
		completion, rc := rt.wait(p.watch)
		if rc != 0 || completion.kind == .None { rt.exit(1) }
		when #config(BOOT_PROGRESS_TEST, false) {
			if i != protocol.TEMPORARY_SLOT || completion.kind != .Exited || completion.exit_code != 73 { rt.exit(1) }
		}
		if provider_exited(&p) { launch_provider(i) }
		else { retire(PROVIDER_KEY+i) }
	}
}
