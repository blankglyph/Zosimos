#+build !freestanding
package kernel

import "core:testing"
import "os:abi"

fixture_claim :: proc(t: ^testing.T, inv: ^PCI_Inventory, claim: ^PCI_Claim, owner: ^Task) {
	fixture_root()
	fixture_add(ROOT+0x2000, {id=0x11111234, class_revision=0x03800000})
	fixture_add(ROOT+0x4800, {id=abi.VIRTIO_INPUT, class_revision=0x09000000})
	fixture_add(ROOT+0x5800, {id=abi.VIRTIO_INPUT, class_revision=0x09800000})
	testing.expect(t, fixture_scan(t, inv) == .Ready)
	testing.expect(t, pci_claim_boot(claim, inv, owner))
}

@(test)
pci_claim_pins_one_owner_and_distinct_direct_drivers :: proc(t: ^testing.T) {
	inv: PCI_Inventory
	claim: PCI_Claim
	owner, other: Task
	keys, pointer := Task{state=.Building}, Task{state=.Building}
	testing.expect(t, !pci_claim_boot(&claim, &inv, &owner) && claim.owner == nil)
	fixture_claim(t, &inv, &claim, &owner)
	testing.expect(t, !pci_claim_boot(&claim, &inv, &other) && claim.owner == &owner)
	k := claim.slots[abi.KEYBOARD_SLOT].function.lifetime
	p := claim.slots[abi.POINTER_SLOT].function.lifetime
	key_member, rc := pci_direct_member(&claim, &owner, &keys, abi.KEYBOARD_SLOT, k)
	testing.expect(t, rc == 0 && key_member.driver == nil)
	key_member.driver = &keys
	for caller in ([]^Task{nil, &other, &keys}) {
		_, denial := pci_direct_member(&claim, caller, &pointer, abi.POINTER_SLOT, p)
		testing.expect(t, denial == abi.DENIED)
	}
	_, combined := pci_direct_member(&claim, &owner, &keys, abi.POINTER_SLOT, p)
	_, duplicate := pci_direct_member(&claim, &owner, &pointer, abi.KEYBOARD_SLOT, k)
	testing.expect(t, combined == abi.DENIED && duplicate == abi.BUSY)
	ptr_member, result := pci_direct_member(&claim, &owner, &pointer, abi.POINTER_SLOT, p)
	testing.expect(t, result == 0 && ptr_member != key_member)
	ptr_member.driver = &pointer
	pci_drop_driver(&claim, &pointer)
	testing.expect(t, ptr_member.driver == nil && ptr_member.quarantined)
	testing.expect(t, key_member.driver == &keys && !key_member.quarantined && claim.owner == &owner)
	_, retry := pci_direct_member(&claim, &owner, &pointer, abi.POINTER_SLOT, p)
	testing.expect(t, retry == abi.BUSY)
}

@(test)
pci_claim_excludes_unapproved_roles_and_later_occupants :: proc(t: ^testing.T) {
	fixture_root()
	tablet := PCI_Header{id=abi.VIRTIO_INPUT, class_revision=0x09800000}
	for slot in ([]u32{3, 4, 5, 8, 9, 10, 11, 12}) { fixture_add(ROOT+slot*0x800, tablet) }
	inv: PCI_Inventory
	claim: PCI_Claim
	owner: Task
	child := Task{state=.Building}
	testing.expect(t, fixture_scan(t, &inv) == .Ready)
	testing.expect(t, !pci_claim_boot(&claim, &inv, nil) && pci_claim_boot(&claim, &inv, &owner))
	for slot in ([]u64{3, 4, 5, 8, 9, 10, 12}) {
		f := pci_find(&inv, ROOT+u32(slot)*0x800)
		member, rc := pci_direct_member(&claim, &owner, &child, slot, f.lifetime)
		testing.expect(t, member == nil && rc < 0)
	}
	f := pci_find(&inv, ROOT+0x5800)
	for stale in ([]abi.PCI_Lifetime{0, f.lifetime-1}) {
		_, rc := pci_direct_member(&claim, &owner, &child, abi.POINTER_SLOT, stale)
		testing.expect(t, rc == abi.NOT_FOUND)
	}
	pci_retire(&inv, f)
	next := pci_append(&inv, f.address, f.header, nil)
	testing.expect(t, pci_find(&inv, f.address) == next && pci_current(&inv, next, next.lifetime, fixture_read))
	for lifetime in ([]abi.PCI_Lifetime{f.lifetime, next.lifetime}) {
		member, rc := pci_direct_member(&claim, &owner, &child, abi.POINTER_SLOT, lifetime)
		testing.expect(t, member == nil && rc == abi.NOT_FOUND)
	}
}

@(test)
pci_claim_allows_pixel_replacement_only_with_fresh_authorization :: proc(t: ^testing.T) {
	inv: PCI_Inventory
	claim: PCI_Claim
	owner, first, second: Task
	fixture_claim(t, &inv, &claim, &owner)
	id := claim.slots[abi.BOOT_DISPLAY_SLOT].function.lifetime
	first.state = .Building
	pixels, rc := pci_direct_member(&claim, &owner, &first, abi.BOOT_DISPLAY_SLOT, id)
	testing.expect(t, rc == 0)
	pixels.driver = &first
	pci_drop_driver(&claim, &first)
	_, invalid := pci_direct_member(&claim, &owner, &second, abi.BOOT_DISPLAY_SLOT, id)
	testing.expect(t, invalid == abi.DENIED)
	second.state = .Building
	new_grant, result := pci_direct_member(&claim, &owner, &second, abi.BOOT_DISPLAY_SLOT, id)
	testing.expect(t, result == 0 && new_grant == pixels)
	new_grant.driver = &second
	pci_drop_driver(&claim, &first)
	testing.expect(t, pixels.driver == &second)
}

@(test)
pci_claim_drops_late_vectors_without_disturbing_peers :: proc(t: ^testing.T) {
	inv: PCI_Inventory
	claim: PCI_Claim
	owner, keys, pointer: Task
	fixture_claim(t, &inv, &claim, &owner)
	key := Device{member=&claim.slots[abi.KEYBOARD_SLOT], irq_reg=1}
	ptr := Device{member=&claim.slots[abi.POINTER_SLOT]}
	key.member.driver, ptr.member.driver = &keys, &pointer
	key.lifetime, ptr.lifetime = key.member.function.lifetime, ptr.member.function.lifetime
	key.active = true
	before := fixture.reads
	device_signal(&ptr)
	testing.expect(t, !ptr.pending)
	ptr.irq_reg = 2
	device_signal(&ptr)
	testing.expect(t, !ptr.pending)
	ptr.active = true
	ptr.lifetime += 1
	device_signal(&ptr)
	testing.expect(t, !ptr.pending)
	ptr.lifetime -= 1
	ptr.member.quarantined = true
	device_signal(&ptr)
	testing.expect(t, !ptr.pending)
	ptr.member.quarantined = false
	device_signal(&ptr)
	testing.expect(t, ptr.pending && !key.pending)
	ptr.pending = false
	pci_drop_driver(&claim, &pointer)
	device_signal(&ptr)
	device_signal(&key)
	testing.expect(t, !ptr.pending && key.pending)
	key.pending = false
	pci_retire(&inv, key.member.function)
	device_signal(&key)
	testing.expect(t, !key.pending && fixture.reads == before)
}

@(test)
pci_local_recovery_checks_driver_and_live_scope :: proc(t: ^testing.T) {
	fixture_root()
	fixture_add(ROOT+0x2800, {id=0x10421af4, class_revision=0x01000000})
	fixture_add(ROOT+0x3000, {id=0x00101b36, class_revision=0x01080000})
	fixture_add(ROOT+0x4000, {id=0x10501af4, class_revision=0x03800000})
	fixture_add(ROOT+0x4800, {id=abi.VIRTIO_INPUT, class_revision=0x09000000})
	inv: PCI_Inventory
	claim: PCI_Claim
	owner, peer: Task
	workers: [len(DEVICE_SLOTS)]Task
	grants: [len(DEVICE_SLOTS)]Device
	testing.expect(t, fixture_scan(t, &inv) == .Ready && pci_claim_boot(&claim, &inv, &owner))
	for &d, i in grants {
		m := &claim.slots[DEVICE_SLOTS[i]]
		if m.function == nil { continue }
		m.driver = &workers[i]
		d = {member=m, lifetime=m.function.lifetime, active=true}
	}
	before := fixture.reads
	for caller in ([]^Task{nil, &owner, &peer, &workers[1], &workers[3]}) {
		testing.expect(t, pci_check_local_reset(&inv, &claim, &grants, caller, fixture_read) == abi.DENIED)
	}
	testing.expect(t, fixture.reads == before)
	testing.expect(t, pci_check_local_reset(&inv, &claim, &grants, &workers[0], fixture_read) == 0)
	gpu := pci_check_local_reset(&inv, &claim, &grants, &workers[GPU_INDEX], fixture_read)
	testing.expect(t, gpu == (0 if abi.GPU_GRID else abi.DENIED))
	pci_drop_driver(&claim, &workers[0])
	testing.expect(t, pci_check_local_reset(&inv, &claim, &grants, &workers[0], fixture_read) == abi.DENIED)
}

@(test)
pci_local_recovery_loses_permission_during_reset :: proc(t: ^testing.T) {
	fixture_root()
	fixture_add(ROOT+0x2800, {id=0x10421af4, class_revision=0x01000000})
	inv: PCI_Inventory
	claim: PCI_Claim
	owner, driver: Task
	grants: [len(DEVICE_SLOTS)]Device
	testing.expect(t, fixture_scan(t, &inv) == .Ready && pci_claim_boot(&claim, &inv, &owner))
	member := &claim.slots[5]
	member.driver = &driver
	grants[0] = {member=member, lifetime=member.function.lifetime}
	testing.expect(t, pci_check_local_reset(&inv, &claim, &grants, &driver, fixture_read) == abi.DENIED)
	grants[0].active = true
	testing.expect(t, pci_check_local_reset(&inv, &claim, &grants, &driver, fixture_read) == 0)
	fixture.rows[1].header.bars[4] += 0x4000
	testing.expect(t, pci_check_local_reset(&inv, &claim, &grants, &driver, fixture_read) == abi.NOT_FOUND)
	fixture.rows[1].header.bars[4] -= 0x4000
	testing.expect(t, pci_check_local_reset(&inv, &claim, &grants, &driver, fixture_read) == abi.NOT_FOUND)
	testing.expect(t, member.function.retired)
}

@(test)
pci_owner_reconciles_only_its_exact_live_grant :: proc(t: ^testing.T) {
	inv: PCI_Inventory
	claim: PCI_Claim
	owner, driver, other: Task
	fixture_claim(t, &inv, &claim, &owner)
	slot :: abi.POINTER_SLOT
	member := &claim.slots[slot]
	id := member.function.lifetime
	dev: [len(DEVICE_SLOTS)]Device
	d := &dev[device_index(slot)]
	d^ = {member=member, lifetime=id}
	testing.expect(t, pci_grant_state(&inv,&claim,&dev,&owner,nil,slot,id,fixture_read) == abi.NOT_FOUND)
	member.driver = &driver
	for caller in ([]^Task{nil, &driver, &other}) {
		testing.expect(t, pci_grant_state(&inv,&claim,&dev,caller,&driver,slot,id,fixture_read) == abi.DENIED)
	}
	for target in ([]^Task{nil, &other}) {
		testing.expect(t, pci_grant_state(&inv,&claim,&dev,&owner,target,slot,id,fixture_read) == abi.DENIED)
	}
	testing.expect(t, pci_grant_state(&inv,&claim,&dev,&owner,&driver,slot,id+1,fixture_read) == abi.NOT_FOUND)
	testing.expect(t, pci_grant_state(&inv,&claim,&dev,&owner,&driver,slot,id,fixture_read) == int(abi.PCI_Grant_State.Prepared))
	d.active = true
	testing.expect(t, pci_grant_state(&inv,&claim,&dev,&owner,&driver,slot,id,fixture_read) == int(abi.PCI_Grant_State.Active))
	pci_drop_driver(&claim, &driver)
	testing.expect(t, pci_grant_state(&inv,&claim,&dev,&owner,&driver,slot,id,fixture_read) == abi.DENIED)
	testing.expect(t, pci_grant_state(&inv,&claim,&dev,&owner,nil,slot,id,nil) == int(abi.PCI_Grant_State.Quarantined))
	pci_retire(&inv, member.function)
	testing.expect(t, pci_grant_state(&inv,&claim,&dev,&owner,nil,slot,id,nil) == abi.NOT_FOUND)
}
