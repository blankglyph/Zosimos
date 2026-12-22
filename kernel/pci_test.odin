#+build !freestanding
package kernel

import "core:testing"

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
		testing.expect(t, fixture.reads-before <= 9)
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
	testing.expect(t, a.parent == nil && b.parent.parent.address == PORT && pci_current(b, fixture_read))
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
	testing.expect(t, !pci_current(child, fixture_read))
	fixture.rows[1].header.route = 0x010100
	testing.expect(t, !pci_current(child, fixture_read) && fixture.downstream_reads == before)
	testing.expect(t, pci_current(pci_find(&inv, ROOT), fixture_read))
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
		testing.expect(t, !pci_current(f, fixture_read) && pci_find(&inv, PORT) == nil)
		h^ = f.header
		testing.expect(t, !pci_current(f, fixture_read) && !pci_current(nil, fixture_read))
	}
}
