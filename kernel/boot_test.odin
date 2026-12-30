#+build !freestanding
package kernel

import "core:testing"
import "os:abi"

@(test)
boot_accepts_headless_and_rechecks_optional_display :: proc(t: ^testing.T) {
	boot := abi.Boot{magic=abi.MAGIC, version=abi.BOOT_VERSION}
	testing.expect(t, valid_handoff(&boot))
	boot.version -= 1
	testing.expect(t, !valid_handoff(&boot))
	boot.version = abi.VERSION
	testing.expect(t, !valid_handoff(&boot))
	boot.version = abi.BOOT_VERSION
	boot.display = {base=0x100000004, bytes=8192, width=1024, height=2, stride=1024, format=abi.RGBX}
	testing.expect(t, valid_handoff(&boot))
	boot.display.bytes -= 1
	testing.expect(t, !valid_handoff(&boot))
	boot.display = {width=1}
	testing.expect(t, !valid_handoff(&boot))
}

@(test)
scanout_reserves_only_intersecting_frames :: proc(t: ^testing.T) {
	p := u64(abi.PAGE)
	fb := abi.Framebuffer{base=2*p+4, bytes=p, width=1024, height=1, stride=1024, format=abi.BGRX}
	testing.expect(t, !display_page({}, 2*p))
	testing.expect(t, !display_page(fb, p))
	testing.expect(t, display_page(fb, 2*p))
	testing.expect(t, display_page(fb, 3*p))
	testing.expect(t, !display_page(fb, 4*p))
	fb.base = 2*p
	testing.expect(t, !display_page(fb, p))
	testing.expect(t, !display_page(fb, 3*p))
}

@(test)
display_grant_requires_matching_pixel_bar :: proc(t: ^testing.T) {
	bar :: u32(0x80000008)
	size :: u64(abi.DISPLAY_LIMIT)
	fb := abi.Framebuffer{base=0x80000000, bytes=size, width=1024, height=2, stride=1025, format=abi.BGRX}
	testing.expect(t, display_pages(fb, bar, size) == 3) // Round the pitched extent, not the BAR.
	testing.expect(t, display_pages(fb, bar, size/2) == 0)
	testing.expect(t, display_pages(fb, bar-8, size) == 0)
	testing.expect(t, display_pages(fb, bar+4, size) == 0)
	testing.expect(t, display_pages(fb, bar+0x4000000, size) == 0)
	fb.bytes = size+1
	testing.expect(t, display_pages(fb, bar, size) == 0)
	fb.bytes = 8192
	testing.expect(t, display_pages(fb, bar, size) == 0)
	fb.bytes = size
	fb.base = 0x40000000
	testing.expect(t, display_pages(fb, 0x40000008, size) == 0)
	fb.base = 0xfc000000
	testing.expect(t, display_pages(fb, 0xfc000008, size) == 0)
	fb.base = 0x80001000
	testing.expect(t, display_pages(fb, 0x80001008, size) == 0)
}

@(test)
device_slots_isolate_input_from_disk_and_gpu_grants :: proc(t: ^testing.T) {
	for slot in 5..=7 { testing.expect(t, device_index(u64(slot)) == slot-5) }
	testing.expect(t, device_index(abi.KEYBOARD_SLOT) == 3)
	testing.expect(t, device_index(abi.POINTER_SLOT) == 5 && GPU_INDEX == 4)
	for slot in ([]u64{abi.KEYBOARD_SLOT, abi.POINTER_SLOT}) {
		testing.expect(t, input_class(slot, 0x0900) == (slot == abi.KEYBOARD_SLOT))
		testing.expect(t, input_class(slot, 0x0902) == (slot == abi.POINTER_SLOT))
		testing.expect(t, input_class(slot, 0x0980) == (slot == abi.POINTER_SLOT))
		testing.expect(t, !input_class(slot, 0x0108))
	}
	for slot in ([]u64{0, abi.BOOT_DISPLAY_SLOT, abi.GPU_SLOT, 10, max(u64)}) {
		testing.expect(t, device_index(slot) == -1)
	}
}

@(test)
boot_origin_is_copied_without_authorizing_any_device :: proc(t: ^testing.T) {
	inv: PCI_Inventory
	start := abi.Startup{bundle_size=1}
	o := abi.Boot_Origin{version=abi.ORIGIN_VERSION, status=.Captured, length=4, blocks=99}
	o.path[0] = 1
	pci_boot_view(&inv, &start, &o)
	view := cast(^abi.PCI_View)&start.data[0]
	testing.expect(t, view.origin == o && view.slots == {})
	o.path[0] = 3
	testing.expect(t, view.origin.path[0] == 1)
	o.version += 1
	pci_boot_view(&inv, &start, &o)
	testing.expect(t, view.origin == {} && view.slots == {})
}

@(test)
paired_status_allows_one_outcome_only_after_admission :: proc(t: ^testing.T) {
	root, other := &tasks[0], &tasks[1]
	factory := Cap{kind=.Factory}
	stage := u64(abi.Boot_Stage.Display)
	testing.expect_value(t, check_boot_status(other, factory, stage, 0, 0), abi.DENIED)
	testing.expect_value(t, check_boot_status(root, Cap{kind=.Control}, stage, 0, 0), abi.DENIED)
	for code in u64(abi.Boot_Stage.Display)..=u64(abi.Boot_Stage.Keyboard) {
		testing.expect_value(t, check_boot_status(root, factory, code, 0, 0), 0)
	}
	for code in ([4]u64{0, stage-1, u64(abi.Boot_Stage.Essential_Exit), stage+256}) {
		testing.expect_value(t, check_boot_status(root, factory, code, 0, 0), abi.INVALID)
	}
	testing.expect_value(t, check_boot_status(root, factory, stage, 1, 0), abi.INVALID)
	testing.expect_value(t, check_boot_status(root, factory, stage, 0, 1), abi.INVALID)
	short := u64(abi.Boot_Stage.Startup_Memory)
	testing.expect_value(t, check_boot_status(root, factory, short, 0, 0), 0)
	testing.expect_value(t, check_boot_status(root, factory, short, 1, 0), abi.INVALID)
	testing.expect_value(t, check_boot_status(root, factory, short, 0, 1), abi.INVALID)
	testing.expect_value(t, check_boot_status(root, factory, short+1, 0, 0), abi.INVALID)
	ready := u64(abi.Boot_Stage.Interactive)
	admit := u64(abi.Boot_Stage.Admitted)
	testing.expect_value(t, check_boot_status(root, factory, admit, 0, 0), abi.INVALID)
	testing.expect_value(t, check_boot_status(root, factory, admit, 5, 5), abi.INVALID)
	testing.expect_value(t, check_boot_status(root, factory, admit, 5, 6), 0)
	testing.expect_value(t, check_boot_status(root, factory, ready, 0, 0), abi.INVALID)
	admission_reported, prompt_pending = true, true
	defer { admission_reported, prompt_pending = false, false }
	for code in ready..=u64(abi.Boot_Stage.Desktop_Stopped) {
		testing.expect_value(t, check_boot_status(root, factory, code, 0, 0), 0)
	}
	testing.expect_value(t, check_boot_status(other, factory, ready, 0, 0), abi.DENIED)
	testing.expect_value(t, check_boot_status(root, factory, ready, 1, 0), abi.INVALID)
	testing.expect_value(t, check_boot_status(root, factory, ready+256, 0, 0), abi.INVALID)
	testing.expect_value(t, check_boot_status(root, factory, admit, 5, 6), abi.INVALID)
	// A shortage can refuse admission. It cannot follow it.
	testing.expect_value(t, check_boot_status(root, factory, short, 0, 0), abi.INVALID)
	prompt_pending = false
	testing.expect_value(t, check_boot_status(root, factory, ready, 0, 0), abi.DENIED)
	testing.expect_value(t, check_boot_status(root, factory, stage, 0, 0), abi.DENIED)
}

@(test)
paired_admission_requires_both_live_grants :: proc(t: ^testing.T) {
	fixture_root()
	fixture_add(ROOT+0x4000, {id=0x10501af4, class_revision=0x03800000})
	fixture_add(ROOT+0x4800, {id=abi.VIRTIO_INPUT, class_revision=0x09000000})
	inv: PCI_Inventory
	claim: PCI_Claim
	owner: Task
	drivers: [2]Task
	grants: [len(DEVICE_SLOTS)]Device
	testing.expect(t, fixture_scan(t, &inv) == .Ready && pci_claim_boot(&claim, &inv, &owner))
	for slot, i in ([2]int{abi.GPU_SLOT, abi.KEYBOARD_SLOT}) {
		driver := &drivers[i]
		driver.state = .Watching
		owner.caps[5+i] = {kind=.Control, target=driver}
		member := &claim.slots[slot]
		member.driver = driver
		index := GPU_INDEX if i == 0 else device_index(abi.KEYBOARD_SLOT)
		grants[index] = {member=member, lifetime=member.function.lifetime, active=true}
	}
	display, keys := int(abi.Boot_Stage.Display), int(abi.Boot_Stage.Keyboard)
	testing.expect_value(t, check_boot_pair(&owner, 5, 6, &inv, &claim, &grants, fixture_read), 0)
	testing.expect_value(t, check_boot_pair(&owner, 6, 5, &inv, &claim, &grants, fixture_read), display)
	owner.generations[6] += 1
	testing.expect_value(t, check_boot_pair(&owner, 5, 6, &inv, &claim, &grants, fixture_read), keys)
	owner.generations[6] -= 1
	for &driver, i in drivers {
		driver.state = .Exited
		testing.expect_value(t, check_boot_pair(&owner, 5, 6, &inv, &claim, &grants, fixture_read), display if i == 0 else keys)
		driver.state = .Watching
	}
	grants[GPU_INDEX].active = false
	testing.expect_value(t, check_boot_pair(&owner, 5, 6, &inv, &claim, &grants, fixture_read), display)
	grants[GPU_INDEX].active = true
	grants[device_index(abi.KEYBOARD_SLOT)].lifetime += 1
	testing.expect_value(t, check_boot_pair(&owner, 5, 6, &inv, &claim, &grants, fixture_read), keys)
}

@(test)
release_request_names_only_a_granted_disk :: proc(t: ^testing.T) {
	root, other := &tasks[0], &tasks[1]
	factory := Cap{kind=.Factory}
	ask, answer := u64(abi.Boot_Stage.Release_Disk), u64(abi.Boot_Stage.Release_Answer)
	f := PCI_Function{address=0x80002800}
	claim: PCI_Claim
	claim.slots[PAIRED_DISK] = {function=&f, driver=other}
	expect :: proc(t: ^testing.T, claim: ^PCI_Claim, task: ^Task, cap: Cap, stage, c, d: u64, address: u32, rc: int, loc := #caller_location) {
		got, status := check_release(task, cap, stage, c, d, claim)
		testing.expect_value(t, got, address, loc)
		testing.expect_value(t, status, rc, loc)
	}
	expect(t, &claim, root, factory, ask, PAIRED_DISK, 7, f.address, 0)
	expect(t, &claim, root, factory, ask, PAIRED_DISK, 3<<32|7, f.address, 0)
	expect(t, &claim, other, factory, ask, PAIRED_DISK, 7, 0, abi.DENIED)
	expect(t, &claim, root, Cap{kind=.Control}, ask, PAIRED_DISK, 7, 0, abi.DENIED)
	// Without a token an old answer could pass for a new one.
	expect(t, &claim, root, factory, ask, PAIRED_DISK, 3<<32, 0, abi.INVALID)
	for slot in ([3]u64{0, PAIRED_DISK-1, PAIRED_DISK+PAIRED_DISKS}) { expect(t, &claim, root, factory, ask, slot, 7, 0, abi.INVALID) }
	expect(t, &claim, root, factory, ask, PAIRED_DISK+1, 7, 0, abi.NOT_FOUND)
	// Only a request to keep a disk carries a verb, and it always does.
	keep := u64(abi.Boot_Stage.Keep_Disk)
	expect(t, &claim, root, factory, keep, PAIRED_DISK|2<<8, 3<<32|7, f.address, 0)
	expect(t, &claim, other, factory, keep, PAIRED_DISK|2<<8, 7, 0, abi.DENIED)
	expect(t, &claim, root, factory, keep, PAIRED_DISK, 7, 0, abi.INVALID)
	expect(t, &claim, root, factory, keep, PAIRED_DISK|1<<16, 7, 0, abi.INVALID)
	expect(t, &claim, root, factory, ask, PAIRED_DISK|1<<8, 7, 0, abi.INVALID)
	// Only the kernel emits power, retirement, fatal and encoded disk tags.
	for stage in ([]abi.Boot_Stage{.Shutdown, .Restart, .Output_Stopped, .Kernel_Panic, .Kernel_Exception, .Release_Nibbles, .Keep_Nibbles}) {
		testing.expect_value(t, check_boot_status(root, factory, u64(stage), 0, 0), abi.INVALID)
	}
	claim.slots[PAIRED_DISK].quarantined = true
	expect(t, &claim, root, factory, ask, PAIRED_DISK, 7, 0, abi.NOT_FOUND)
	claim.slots[PAIRED_DISK] = {function=&f}
	expect(t, &claim, root, factory, ask, PAIRED_DISK, 7, 0, abi.NOT_FOUND)
	expect(t, &claim, root, factory, answer, 0, 0, 0, 0)
	expect(t, &claim, root, factory, answer, 1, 0, 0, abi.INVALID)
	expect(t, &claim, other, factory, answer, 0, 0, 0, abi.DENIED)
}
