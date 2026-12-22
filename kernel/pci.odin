package kernel

// Single segment, single root, conventional configuration space on the
// static PC and Q35 fixtures. Only boot may populate this table. References
// never escape the kernel and no entry (including a retired one) is reused.
PCI_Read :: proc "c" (address: u32) -> u32
PCI_Header :: struct {
	id, class_revision: u32,
	kind: u8,
	bars: [6]u32,
	route: u32,
}
PCI_Function :: struct {
	address: u32,
	header: PCI_Header,
	parent: ^PCI_Function,
	retired: bool,
}
PCI_Bus :: struct {
	number, limit: u8,
	parent: ^PCI_Function,
}
PCI_Scan :: enum { Pending, Ready, Invalid, Full }
PCI_BUS_LIMIT :: 32
PCI_Inventory :: struct {
	functions: [128]PCI_Function,
	buses: [PCI_BUS_LIMIT]PCI_Bus,
	count, bus_count, bus, devfn: int,
	state: PCI_Scan,
}
pci_inventory: PCI_Inventory

// Read only stable fields. Never size a BAR, change decoding, follow a
// capability list or start a device as part of discovery.
pci_header :: proc "contextless" (address, id: u32, read: PCI_Read) -> PCI_Header {
	h := PCI_Header{id=id, class_revision=read(address+8), kind=u8(read(address+12)>>16)}
	switch h.kind&0x7f {
	case 0:
		for &bar, i in h.bars { bar = read(address+16+u32(i)*4) }
	case 1:
		h.route = read(address+24)&0xffffff
	}
	return h
}

pci_add_bridge :: proc "contextless" (inv: ^PCI_Inventory, bridge: ^PCI_Function) -> PCI_Scan {
	bus := inv.buses[inv.bus]
	route := bridge.header.route
	first, last := u8(route>>8), u8(route>>16)
	if u8(route) != bus.number || first <= bus.number || first > last || last > bus.limit {
		return .Invalid
	}
	// A child must stay inside its parent's interval. Disjoint siblings
	// and increasing bus numbers then give each visited bus a single path.
	for other in inv.buses[1:inv.bus_count] {
		if other.parent.parent != bus.parent { continue } // Different upstream bus.
		if first <= other.limit && last >= other.number {
			return .Invalid
		}
	}
	if inv.bus_count == len(inv.buses) { return .Full }
	inv.buses[inv.bus_count] = {first, last, bridge}
	inv.bus_count += 1
	return .Pending
}

// These two diagnostic root complexes use configuration mechanism #1.
// A matching ID is only a fixture check. General roots need firmware
// validation, including segment and address window coverage.
pci_record :: proc "contextless" (inv: ^PCI_Inventory, address: u32, read: PCI_Read) -> PCI_Scan {
	id := read(address)
	root := address == 0x80000000
	if root && id != 0x29c08086 && id != 0x12378086 { return .Invalid }
	if u16(id) == 0xffff { return .Pending }
	if u16(id) == 0 || id == 0xffff0001 { return .Invalid } // Invalid vendor or configuration retry.
	if inv.count == len(inv.functions) { return .Full }

	f := &inv.functions[inv.count]
	f^ = {address=address, header=pci_header(address, id, read), parent=inv.buses[inv.bus].parent}
	kind, class := f.header.kind&0x7f, f.header.class_revision>>16
	if root && class != 0x0600 { return .Invalid }
	if kind > 1 || (kind == 1) != (class == 0x0604) { return .Invalid }
	inv.count += 1
	if kind == 1 { return pci_add_bridge(inv, f) }
	return .Pending
}

// One function per step. Check all eight functions even when function
// zero is absent or lacks the multifunction bit. Never publish a prefix.
pci_step :: proc "contextless" (inv: ^PCI_Inventory, read: PCI_Read) -> PCI_Scan {
	if inv.state != .Pending { return inv.state }
	if inv.bus_count == 0 {
		inv.buses[0] = {0, 255, nil}
		inv.bus_count = 1
	}
	bus := inv.buses[inv.bus]
	address := u32(0x80000000) | u32(bus.number)<<16 | u32(inv.devfn)<<8
	inv.state = pci_record(inv, address, read)
	if inv.state != .Pending { return inv.state }
	inv.devfn += 1
	if inv.devfn == 256 {
		inv.devfn = 0
		inv.bus += 1
		if inv.bus == inv.bus_count { inv.state = .Ready }
	}
	return inv.state
}

pci_find :: proc "contextless" (inv: ^PCI_Inventory, address: u32) -> ^PCI_Function {
	if inv.state != .Ready { return nil }
	for &f in inv.functions[:inv.count] {
		if f.address == address && !f.retired { return &f }
	}
	return nil
}

// Check ancestors before touching a downstream address. A mismatch sticks
// even if the old values reappear. Matching fields cannot detect an
// unobserved, identical replacement. Live hotplug is outside this profile.
pci_current :: proc "contextless" (f: ^PCI_Function, read: PCI_Read) -> bool {
	if f == nil { return false }
	path: [PCI_BUS_LIMIT]^PCI_Function
	n := 0
	for p := f; p != nil; p = p.parent {
		if p.retired || n == len(path) { return false }
		path[n] = p
		n += 1
	}
	for n > 0 {
		n -= 1
		p := path[n]
		id := read(p.address)
		if id != p.header.id || pci_header(p.address, id, read) != p.header {
			p.retired = true
			return false
		}
	}
	return true
}

// Existing ATTACH roles authorize only function zero of specific root
// slots. Finding a compatible function elsewhere adds no authority.
pci_root_function :: proc "contextless" (slot: u64) -> ^PCI_Function {
	if slot >= 32 { return nil }
	f := pci_find(&pci_inventory, 0x80000000 | u32(slot)<<11)
	if f == nil || f.header.kind&0x7f != 0 || !pci_current(f, pci_read) { return nil }
	return f
}

discover_pci :: proc "contextless" () {
	// Once before timers and scheduling. Do not run this loop at runtime.
	inv := &pci_inventory
	for pci_step(inv, pci_read) == .Pending {}
	if inv.state != .Ready {
		if inv.state == .Full { log("Zosimos kernel: PCI inventory full, grants disabled\r\n") }
		else { log("Zosimos kernel: invalid PCI topology, grants disabled\r\n") }
		return
	}
	when #config(TRACE_PCI, false) {
		for f in inv.functions[:inv.count] {
			log("PCI ")
			log_number(f.address)
			log(" ")
			log_number(f.parent.address if f.parent != nil else 0)
			log(" ")
			log_number(f.header.id)
			log(" ")
			log_number(f.header.class_revision>>16)
			log("\r\n")
		}
		log("PCI complete\r\n")
	}
}
