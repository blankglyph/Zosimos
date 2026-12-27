#+build !freestanding
package kernel

import "core:testing"
import "os:abi"

// Each test owns a small, sparse configuration space on its runner thread.
@(thread_local)
fixture: struct {
	rows: [140]struct { address: u32, header: PCI_Header },
	count, reads, downstream_reads: int,
}

ROOT :: u32(0x80000000)
PORT :: ROOT+0x1800
TABLET :: ROOT+0x10000

fixture_read :: proc "c" (address: u32) -> u32 {
	fixture.reads += 1
	if address >= TABLET { fixture.downstream_reads += 1 }
	for row in fixture.rows[:fixture.count] {
		if row.address != address&~u32(255) { continue }
		h := row.header
		switch address&255 {
		case 0: return h.id
		case 8: return h.class_revision
		case 12: return u32(h.kind)<<16
		case 52: return 0 // No interrupt capability in this fixture.
		case 16, 20, 24, 28, 32, 36:
			if h.kind == 1 { return h.route }
			return h.bars[(address&255)/4-4]
		}
	}
	return 0xffffffff
}

fixture_add :: proc(address: u32, header: PCI_Header) {
	fixture.rows[fixture.count] = {address, header}
	fixture.count += 1
}

fixture_root :: proc() {
	fixture = {}
	fixture_add(ROOT, {id=0x29c08086, class_revision=0x06000000})
}

fixture_bridge :: proc(address, route: u32) {
	fixture_add(address, {id=0xc1b36, class_revision=0x06040000, kind=1, route=route})
}

fixture_scan :: proc(t: ^testing.T, inv: ^PCI_Inventory) -> PCI_Scan {
	for _ in 0..<PCI_BUS_LIMIT*256 {
		before := fixture.reads
		state := pci_step(inv, fixture_read)
		testing.expect(t, fixture.reads-before <= 11)
		if state != .Pending { return state }
	}
	testing.expect(t, false, "PCI scan exceeded its step bound")
	return .Pending
}

@(test)
pci_walk_publishes_only_complete_paths :: proc(t: ^testing.T) {
	fixture_root()
	fixture_bridge(PORT, 0x030100)
	fixture_bridge(TABLET+0x100, 0x030301)
	twin := PCI_Header{id=0x10521af4, class_revision=0x09800000, bars={4, 123, 0, 0, 0, 0}}
	fixture_add(ROOT+0x5800, twin)
	fixture_add(ROOT+0x30700, twin) // Function 7, with no function zero.
	inv: PCI_Inventory
	testing.expect(t, pci_step(&inv, fixture_read) == .Pending && pci_find(&inv, ROOT) == nil)
	testing.expect(t, fixture_scan(t, &inv) == .Ready && inv.count == 5 && inv.bus_count == 3)
	a, b := pci_find(&inv, ROOT+0x5800), pci_find(&inv, ROOT+0x30700)
	testing.expect(t, a != nil && b != nil && a != b && a.header == b.header)
	testing.expect(t, a.parent == nil && b.parent.parent.address == PORT && pci_current(&inv, b, b.lifetime, fixture_read))
	testing.expect(t, pci_find(&inv, ROOT+0x20000) == nil)
	before := fixture.reads
	testing.expect(t, pci_step(&inv, fixture_read) == .Ready && fixture.reads == before)
}

@(test)
pci_rejects_broken_or_ambiguous_bridge_routes :: proc(t: ^testing.T) {
	for route in ([]u32{0, 0x020101, 0x010200, 0x020000}) {
		fixture_root()
		fixture_bridge(PORT, route)
		inv: PCI_Inventory
		testing.expect(t, fixture_scan(t, &inv) == .Invalid && pci_find(&inv, ROOT) == nil)
	}
	for route in ([]u32{0x020202, 0x040302, 0x030102}) {
		fixture_root()
		fixture_bridge(PORT, 0x030200)
		fixture_bridge(ROOT+0x20000, route)
		inv: PCI_Inventory
		testing.expect(t, fixture_scan(t, &inv) == .Invalid)
	}
	fixture_root()
	fixture_bridge(PORT, 0x030100)
	fixture_bridge(PORT+256, 0x040300)
	inv: PCI_Inventory
	testing.expect(t, fixture_scan(t, &inv) == .Invalid && fixture.downstream_reads == 0)
}

@(test)
pci_rejects_missing_root_unknown_headers_and_retry :: proc(t: ^testing.T) {
	fixture = {}
	empty: PCI_Inventory
	testing.expect(t, fixture_scan(t, &empty) == .Invalid)
	for h in ([]PCI_Header{{id=0x29c08086}, {id=0x00101b36, class_revision=0x06000000}}) {
		fixture = {}
		fixture_add(ROOT, h)
		inv: PCI_Inventory
		testing.expect(t, fixture_scan(t, &inv) == .Invalid)
	}
	for h in ([]PCI_Header{{id=0}, {id=0xffff0001}, {id=2, kind=2},
	                      {id=2, kind=1}, {id=2, class_revision=0x06040000}}) {
		fixture_root()
		fixture_add(PORT, h)
		inv: PCI_Inventory
		testing.expect(t, fixture_scan(t, &inv) == .Invalid && pci_find(&inv, ROOT) == nil)
	}
}

@(test)
pci_capacity_never_authorizes_a_partial_walk :: proc(t: ^testing.T) {
	for bridges in ([]bool{false, true}) {
		fixture_root()
		inv: PCI_Inventory
		for i: u32 = 1; i <= (PCI_BUS_LIMIT if bridges else len(inv.functions)); i += 1 {
			if bridges { fixture_bridge(ROOT+i*256, i*0x010100) }
			else { fixture_add(ROOT+i*256, {id=0x10521af4}) }
		}
		testing.expect(t, fixture_scan(t, &inv) == .Full)
		testing.expect(t, pci_find(&inv, ROOT) == nil && pci_step(&inv, fixture_read) == .Full)
	}
}

@(test)
pci_changed_parent_blocks_child_access_and_cannot_revive :: proc(t: ^testing.T) {
	fixture_root()
	fixture_bridge(PORT, 0x010100)
	fixture_add(TABLET, {id=0x10521af4})
	inv: PCI_Inventory
	testing.expect(t, fixture_scan(t, &inv) == .Ready)
	child := pci_find(&inv, TABLET)
	before := fixture.downstream_reads
	fixture.rows[1].header.route = 0x020200
	testing.expect(t, !pci_current(&inv, child, child.lifetime, fixture_read))
	fixture.rows[1].header.route = 0x010100
	testing.expect(t, !pci_current(&inv, child, child.lifetime, fixture_read) && fixture.downstream_reads == before)
	testing.expect(t, pci_current(&inv, pci_find(&inv, ROOT), inv.functions[0].lifetime, fixture_read))
}

@(test)
pci_changed_endpoint_cannot_reuse_an_old_reference :: proc(t: ^testing.T) {
	for i in 0..<4 {
		fixture_root()
		fixture_add(PORT, {id=0x10521af4, class_revision=0x09800000})
		inv: PCI_Inventory
		testing.expect(t, fixture_scan(t, &inv) == .Ready)
		f := pci_find(&inv, PORT)
		h := &fixture.rows[1].header
		switch i {
		case 0: h.id = 0xffffffff
		case 1: h.class_revision += 1
		case 2: h.kind = 0x80
		case 3: h.bars[5] += 1
		}
		testing.expect(t, !pci_current(&inv, f, f.lifetime, fixture_read) && pci_find(&inv, PORT) == nil)
		h^ = f.header
		testing.expect(t, !pci_current(&inv, f, f.lifetime, fixture_read) && !pci_current(&inv, nil, f.lifetime, fixture_read))
	}
}

@(test)
pci_lifetime_does_not_follow_address_or_description :: proc(t: ^testing.T) {
	fixture_root()
	twin := PCI_Header{id=abi.VIRTIO_INPUT, class_revision=0x09800000}
	fixture_add(ROOT+0x5800, twin)
	fixture_add(ROOT+0x6000, twin)
	inv: PCI_Inventory
	testing.expect(t, fixture_scan(t, &inv) == .Ready)
	old, peer := pci_find(&inv, ROOT+0x5800), pci_find(&inv, ROOT+0x6000)
	pci_retire(&inv, old)
	next := pci_append(&inv, old.address, old.header, nil)
	pci_retire(&inv, old) // Late notification for the previous lifetime.
	testing.expect(t, next == pci_find(&inv, old.address) && next.lifetime != old.lifetime)
	before := fixture.reads
	testing.expect(t, !pci_current(&inv, old, old.lifetime, fixture_read))
	for stale in ([]abi.PCI_Lifetime{0, old.lifetime, peer.lifetime}) {
		testing.expect(t, !pci_current(&inv, next, stale, fixture_read))
	}
	testing.expect(t, fixture.reads == before)
	testing.expect(t, pci_current(&inv, next, next.lifetime, fixture_read))
	testing.expect(t, pci_current(&inv, peer, peer.lifetime, fixture_read))
}

@(test)
pci_retirement_follows_the_failed_path :: proc(t: ^testing.T) {
	fixture_root()
	fixture_bridge(PORT, 0x020100)
	fixture_bridge(TABLET, 0x020201)
	fixture_add(ROOT+0x20000, {id=abi.VIRTIO_INPUT})
	fixture_add(TABLET+0x800, {id=abi.VIRTIO_INPUT})
	fixture_add(ROOT+0x5800, {id=abi.VIRTIO_INPUT})
	inv: PCI_Inventory
	testing.expect(t, fixture_scan(t, &inv) == .Ready)
	child := pci_find(&inv, ROOT+0x20000)
	peer := pci_find(&inv, ROOT+0x5800)
	before := fixture.downstream_reads
	fixture.rows[1].header.id = 0xffffffff
	testing.expect(t, !pci_current(&inv, child, child.lifetime, fixture_read))
	testing.expect(t, fixture.downstream_reads == before && child.retired && child.parent.retired)
	testing.expect(t, pci_find(&inv, TABLET+0x800) == nil && pci_find(&inv, PORT) == nil)
	testing.expect(t, pci_current(&inv, peer, peer.lifetime, fixture_read))
	fixture.rows[0].header.id = 0xffffffff
	testing.expect(t, !pci_current(&inv, peer, peer.lifetime, fixture_read))
	for f in inv.functions[:inv.count] { testing.expect(t, f.retired) }
}

@(test)
pci_lifetimes_never_wrap :: proc(t: ^testing.T) {
	inv := PCI_Inventory{last_lifetime=abi.PCI_Lifetime(max(int)-1)}
	last := pci_append(&inv, ROOT, {}, nil)
	testing.expect(t, int(last.lifetime) == max(int))
	pci_retire(&inv, last)
	testing.expect(t, pci_append(&inv, ROOT, {}, nil) == nil && inv.count == 1)
}

@(test)
pci_boot_observations_are_scoped_and_versioned :: proc(t: ^testing.T) {
	fixture_root()
	fixture_add(PORT, {id=abi.VIRTIO_INPUT}) // Outside the provisioned roles.
	fixture_add(ROOT+0x5800, {id=abi.VIRTIO_INPUT, class_revision=0x09800000})
	inv: PCI_Inventory
	start := abi.Startup{bundle_size=1}
	pci_boot_view(&inv, &start)
	testing.expect(t, abi.pci_observation(&start, abi.POINTER_SLOT) == {})
	testing.expect(t, fixture_scan(t, &inv) == .Ready)
	pci_boot_view(&inv, &start)
	f := pci_find(&inv, ROOT+0x5800)
	expected := abi.PCI_Observation{f.lifetime, f.header.id, f.header.class_revision}
	testing.expect(t, abi.pci_observation(&start, abi.POINTER_SLOT) == expected)
	for slot in ([]int{-1, 0, 3, abi.KEYBOARD_SLOT, abi.POINTER_SLOT+1}) {
		testing.expect(t, abi.pci_observation(&start, slot) == {})
	}
	start.bundle_size = 0
	testing.expect(t, abi.pci_observation(&start, abi.POINTER_SLOT) == {})
	start.bundle_size = 1
	start.data_len -= 1
	testing.expect(t, abi.pci_observation(&start, abi.POINTER_SLOT) == {})
	start.data_len += 1
	(cast(^abi.PCI_View)&start.data[0]).version -= 1
	testing.expect(t, abi.pci_observation(&start, abi.POINTER_SLOT) == {})
	pci_retire(&inv, f)
	pci_boot_view(&inv, &start)
	testing.expect(t, abi.pci_observation(&start, abi.POINTER_SLOT) == {})
}

@(test)
paired_role_excludes_boot_and_offers_every_disk :: proc(t: ^testing.T) {
	fixture_root()
	fixture_add(ROOT+5*2048, {id=BOOT_TRANSPORT, class_revision=0x01000000})
	fixture_add(ROOT+10*2048, {id=0x00101b36, class_revision=0x01080000})
	fixture_add(ROOT+14*2048, {id=0x10501af4, class_revision=0x03800000})
	inv: PCI_Inventory
	claim: PCI_Claim
	testing.expect(t, fixture_scan(t, &inv) == .Ready)
	paired_claim(&inv, &claim, fixture_read)
	testing.expect(t, paired_unique(&inv, 0) == &inv.functions[1])
	testing.expect(t, claim.slots[5].function == &inv.functions[2] && claim.slots[8].function == &inv.functions[3])
	twin := pci_append(&inv, ROOT+11*2048, inv.functions[2].header, nil)
	// Both can be asked who they are. Neither order nor slot prefers one.
	testing.expect(t, paired_disk(&inv, 0) == &inv.functions[2] && paired_disk(&inv, 1) == twin && paired_disk(&inv, 2) == nil)
	h := twin.header
	pci_append(&inv, ROOT+12*2048, h, nil)
	testing.expect(t, paired_disk(&inv, 2) != nil)
	pci_append(&inv, ROOT+13*2048, h, nil)
	for i in 0..<PAIRED_DISKS { testing.expect(t, paired_disk(&inv, i) == nil) }
	inv.count -= 2
	pci_retire(&inv, twin)
	testing.expect(t, paired_disk(&inv, 0) == nil && paired_disk(&inv, 1) == nil && paired_unique(&inv, 8) != nil)
	inv.state = .Pending
	testing.expect(t, paired_unique(&inv, 8) == nil)
}

@(test)
paired_role_takes_only_a_sata_controller_of_its_own :: proc(t: ^testing.T) {
	SATA :: PCI_Header{id=0x29228086, class_revision=0x01060102}
	fixture_root()
	fixture_add(ROOT+2*2048, {id=BOOT_TRANSPORT, class_revision=0x01000000})
	fixture_add(ROOT+5*2048, {id=0x10421af4, class_revision=0x01000000})
	fixture_add(ROOT+6*2048, SATA)
	inv: PCI_Inventory
	testing.expect(t, fixture_scan(t, &inv) == .Ready)
	virtio, own := &inv.functions[2], &inv.functions[3]
	testing.expect(t, own.header.id == SATA.id)
	testing.expect(t, paired_disk(&inv, 0) == virtio && paired_disk(&inv, 1) == own && paired_disk(&inv, 2) == nil)
	// What Q35 has built in, what shares its device, what sits behind a bridge and
	// what speaks another protocol is no candidate. The disk beside it still is.
	shared, other := SATA, SATA
	shared.kind = 0x80
	other.class_revision = 0x01060002
	for f in ([?]PCI_Function{{address=ROOT+31*2048+2*256, header=SATA}, {address=ROOT+6*2048, header=shared},
	                          {address=ROOT+6*2048, header=SATA, parent=virtio}, {address=ROOT+6*2048, header=other}}) {
		own^ = f
		testing.expect(t, paired_disk(&inv, 0) == virtio && paired_disk(&inv, 1) == nil)
	}
	// One that counts is held to the same rule as every other candidate.
	own^ = {address=ROOT+6*2048, header=SATA}
	pci_retire(&inv, own)
	testing.expect(t, paired_disk(&inv, 0) == nil)
}

@(test)
paired_ranges_cover_whole_bar_and_reject_other_claims :: proc(t: ^testing.T) {
	h := PCI_Header{windows={0x80008000, 0x00110001, 0xc0, 0xc0}}
	testing.expect(t, paired_window(h, false, 0x80000000, 4096))
	testing.expect(t, !paired_window(h, false, 0x800ff000, 8192))
	testing.expect(t, paired_window(h, true, 0xc000000000, 16384))
	testing.expect(t, !paired_window(h, true, 0xc000200000, 4096))
	inv: PCI_Inventory
	f := pci_append(&inv, PORT, {id=0x00101b36,class_revision=0x01080000,bars={0x80000004,0,0,0,0,0}}, nil)
	testing.expect(t, paired_mapping(&inv, f, 0, 0x80000000, 16384))
	pci_append(&inv, ROOT+2048, {bars={0x80002004,0,0,0,0,0}}, nil)
	testing.expect(t, !paired_mapping(&inv, f, 0, 0x80000000, 16384))
}

@(test)
paired_whole_regions_include_earlier_unknown_bars :: proc(t: ^testing.T) {
	inv: PCI_Inventory
	f := pci_append(&inv, PORT, {id=abi.VIRTIO_INPUT, class_revision=0x09000000,
	                             bars={0,0x80001000,0,0,0xc,0xc0}}, nil)
	testing.expect(t, paired_mapping(&inv,f,1,0x80001000,4096))
	testing.expect(t, paired_mapping(&inv,f,4,0xc000000000,16384))
	testing.expect(t, !paired_mapping(&inv,f,4,0xc000000000,8192))
	testing.expect(t, !paired_mapping(&inv,f,4,0xc000004000,16384))
	testing.expect(t, !paired_mapping(&inv,f,5,0xc0,32))
	p := pci_append(&inv,ROOT+2048,{bars={0x80000000,0,0,0,0,0}},nil)
	testing.expect(t, !paired_mapping(&inv,f,1,0x80001000,4096))
	p.header.id, p.header.class_revision, p.header.bars = 0x29228086,0x01060000,{0,0,0,0,0,0x80000000}
	testing.expect(t, paired_mapping(&inv,f,1,0x80001000,4096))
	p.header.bars[5] = 0x80000004
	testing.expect(t, !paired_mapping(&inv,f,1,0x80001000,4096))
	testing.expect(t, !pci_range_free(0xfee00000,4096,nil))
	testing.expect(t, !pci_range_free(0xfec00000,4096,nil))
}

@(test)
paired_unclaimed_region_change_invalidates_exclusion :: proc(t: ^testing.T) {
	fixture_root()
	fixture_add(ROOT+2048, {id=0x12345678, bars={0x80000000,0,0,0,0,0}})
	fixture_bridge(PORT,0x010100)
	fixture_add(TABLET,{id=abi.VIRTIO_INPUT, class_revision=0x09000000})
	inv: PCI_Inventory
	testing.expect(t,fixture_scan(t,&inv) == .Ready && paired_regions_current(&inv,fixture_read))
	fixture.rows[1].header.bars[0] += abi.PAGE
	before := fixture.downstream_reads
	testing.expect(t,!paired_regions_current(&inv,fixture_read))
	testing.expect(t,fixture.downstream_reads == before)
	for p in inv.functions[:inv.count] { testing.expect(t,p.retired) }
	fixture.rows[1].header.bars[0] -= abi.PAGE
	testing.expect(t,!paired_regions_current(&inv,fixture_read))
}

// A sealed paired port is observed only after discovery. The capability
// contains separate link and physical slot fields, independent of the BDF.
@(thread_local)
test_port: struct { number, slot, next: u32 }

input_fixture_read :: proc "c" (address: u32) -> u32 {
	if address&~u32(255) == PORT {
		switch address&255 {
		case 4: return 2
		case 52: return 0x40
		case 0x40: return 0x01420010 | test_port.next<<8
		case 0x4c: return test_port.number<<24
		case 0x54: return test_port.slot<<19
		}
	}
	return fixture_read(address)
}

@(test)
paired_input_designation :: proc(t: ^testing.T) {
	fixture_root()
	fixture_bridge(PORT, 0x010100)
	keys := PCI_Header{id=abi.VIRTIO_INPUT, class_revision=0x09000000}
	fixture_add(ROOT+12*2048, keys)
	fixture_add(TABLET, keys)
	inv: PCI_Inventory
	for pci_step(&inv, input_fixture_read) == .Pending {}
	testing.expect(t, inv.state == .Ready && inv.count == 4)
	for mark in ([?][3]u32{{71,71,0}, {0,3,0}, {70,70,0}, {71,3,0}, {0,71,0}, {71,71,64}}) {
		test_port = {mark[0],mark[1],mark[2]}
		claim: PCI_Claim
		paired_claim(&inv, &claim, input_fixture_read)
		k, s := claim.slots[abi.KEYBOARD_SLOT], claim.slots[abi.SPARE_KEYBOARD]
		if mark == ([3]u32{71,71,0}) {
			testing.expect(t, k.function == &inv.functions[2] && s.function == &inv.functions[3])
			testing.expect(t, k.driver == nil && s.driver == nil)
			testing.expect(t, paired_regions_current(&inv, input_fixture_read))
		} else {
			testing.expect(t, k.function == nil && s.function == nil)
		}
	}
	test_port = {71,71,0}
	claim: PCI_Claim
	paired_claim(&inv, &claim, input_fixture_read)
	test_port.slot = 3
	testing.expect(t, !pci_current(&inv, &inv.functions[3], inv.functions[3].lifetime, input_fixture_read))
	testing.expect(t, inv.functions[1].retired && inv.functions[3].retired)
	testing.expect(t, !paired_regions_current(&inv, input_fixture_read))
}

@(test)
paired_input_complete_set :: proc(t: ^testing.T) {
	inv: PCI_Inventory
	bridge := PCI_Header{id=0xc1b36, kind=1, forwarding=2}
	point := PCI_Header{id=abi.VIRTIO_INPUT, class_revision=0x09800000}
	p := pci_append(&inv, PORT, bridge, nil)
	p.input_port = {.Pointer,70,70}
	s := pci_append(&inv, TABLET, point, p)
	// Never promote a spare when the primary is gone.
	check := proc(t: ^testing.T, inv: ^PCI_Inventory, active, spare: ^PCI_Function) {
		a, b := paired_inputs(inv, abi.POINTER_SLOT)
		testing.expect(t, a == active && b == spare)
	}
	check(t, &inv, nil, nil)
	a := pci_append(&inv, ROOT+18*2048, point, nil)
	check(t, &inv, a, s)
	s.header.class_revision = 0x09020000
	check(t, &inv, nil, nil)
	s.header = point
	s.retired = true
	check(t, &inv, nil, nil)
	s.retired = false
	unexpected := pci_append(&inv, TABLET+2048, {id=0x00101b36}, p)
	check(t, &inv, nil, nil)
	unexpected.parent = nil
	check(t, &inv, a, s)
	port := pci_append(&inv, ROOT+14*2048, bridge, nil)
	port.input_port = p.input_port
	check(t, &inv, nil, nil)
	port.input_port = {.Ordinary,0,3}
	a.parent = port
	check(t, &inv, a, s)
	pci_append(&inv, ROOT+19*2048, point, nil)
	check(t, &inv, nil, nil)
}
