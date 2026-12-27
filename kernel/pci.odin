package kernel

import "os:abi"

// Single segment, single root, conventional configuration space on the
// static PC and Q35 fixtures. The kernel retains every record
// for the boot. Observations name records by lifetime, never by pointer.
PCI_Read :: proc "c" (address: u32) -> u32
PCI_Header :: struct {
	id, class_revision: u32,
	kind: u8,
	bars: [6]u32,
	route: u32,
	windows: [4]u32,
	forwarding: u32,
}
PCI_Function :: struct {
	lifetime: abi.PCI_Lifetime,
	address: u32,
	header: PCI_Header,
	parent: ^PCI_Function,
	retired: bool,
	input_port: Input_Port, // Sealed Q35 claim only, after discovery.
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
	last_lifetime: abi.PCI_Lifetime,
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
		h.bars[0], h.bars[1] = read(address+16), read(address+20)
		h.forwarding = read(address+4)&2
		for &window, i in h.windows { window = read(address+32+u32(i)*4) }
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

// Allocate from a single boot-wide sequence. Never reset it on loss or
// reissue an old value. The matcher returns a positive machine word.
pci_append :: proc "contextless" (inv: ^PCI_Inventory, address: u32, header: PCI_Header, parent: ^PCI_Function) -> ^PCI_Function {
	if inv.count == len(inv.functions) || inv.last_lifetime >= abi.PCI_Lifetime(max(int)) { return nil }
	inv.last_lifetime += 1
	f := &inv.functions[inv.count]
	f^ = {lifetime=inv.last_lifetime, address=address, header=header, parent=parent}
	inv.count += 1
	return f
}

// Parents precede descendants. Retire a whole dependent path in one
// bounded pass, including every function on loss of the single host root.
// Revoking existing mappings and draining DMA are separate operations.
pci_retire :: proc "contextless" (inv: ^PCI_Inventory, f: ^PCI_Function) {
	if f == nil || f.retired { return }
	f.retired = true
	for &child in inv.functions[:inv.count] {
		if inv.functions[0].retired || child.parent != nil && child.parent.retired {
			child.retired = true
		}
	}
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
	header := pci_header(address, id, read)
	kind, class := header.kind&0x7f, header.class_revision>>16
	if root && class != 0x0600 { return .Invalid }
	if kind > 1 || (kind == 1) != (class == 0x0604) { return .Invalid }
	f := pci_append(inv, address, header, inv.buses[inv.bus].parent)
	if f == nil { return .Full }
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

when #config(TRACE_PCI, false) {
	// Inject a known lifetime boundary on an unclaimed test function
	// between selection and grant. The emulated hardware stays put.
	pci_simulate_replacement :: proc "contextless" () {
		slot :: #config(PCI_CHANGE_SLOT, 0)
		when slot == abi.POINTER_SLOT || slot == 12 {
			inv := &pci_inventory
			old := pci_find(inv, 0x80000000 | slot<<11)
			if old == nil || old.parent != nil || old.header.kind&0x7f != 0 { return }
			for dev in devices { if dev.member != nil && dev.member.function == old { return } }
			pci_retire(inv, old)
			if pci_append(inv, old.address, old.header, nil) != nil { log("PCI lifetime changed\r\n") }
		}
	}
}

// Check ancestors before touching a downstream address. A mismatch sticks
// even if the old values reappear. Matching fields cannot detect an
// unobserved, identical replacement. Live hotplug is outside this profile.
pci_current :: proc "contextless" (inv: ^PCI_Inventory, f: ^PCI_Function, expected: abi.PCI_Lifetime, read: PCI_Read) -> bool {
	if inv.state != .Ready || f == nil || expected == 0 || f.lifetime != expected { return false }
	path: [PCI_BUS_LIMIT+1]^PCI_Function
	n := 0
	for p := f; p != nil; p = p.parent {
		if p.retired || n == PCI_BUS_LIMIT { return false }
		path[n] = p
		n += 1
	}
	root := &inv.functions[0]
	if root.retired { return false }
	when abi.OFFLINE_KIT {
		if !paired_root(paired_ecam, read) { pci_retire(inv, root); return false }
	}
	if f != root {
		path[n] = root
		n += 1
	}
	for n > 0 {
		n -= 1
		p := path[n]
		id := read(p.address)
		if id != p.header.id || pci_header(p.address, id, read) != p.header ||
		   !paired_port_current(p, read) {
			pci_retire(inv, p)
			return false
		}
	}
	return true
}

// Project only the fixed roles into init's read-only startup page. No
// configuration writes or live device access are needed for publication.
pci_boot_view :: proc "contextless" (inv: ^PCI_Inventory, start: ^abi.Startup, origin: ^abi.Boot_Origin = nil) {
	view := cast(^abi.PCI_View)&start.data[0]
	view^ = {version=abi.PCI_VIEW_VERSION}
	start.data_len = size_of(abi.PCI_View)
	// The kernel only relays bounded observations to the initial task.
	// No device claim or PCI exclusion is derived from firmware bytes.
	if origin != nil && origin.version == abi.ORIGIN_VERSION { view.origin = origin^ }
	when abi.OFFLINE_KIT {
		view.keyboard_modes = abi.KEYBOARD_MODES
		if inv.state == .Ready {
			for &f in inv.functions[:inv.count] {
				if paired_role(&f,PAIRED_DISK) { view.data_candidates += 1 }
			}
		} else { view.data_candidates = max(u32) }
		for member, role in pci_claim.slots {
			if f := member.function; f != nil { view.slots[role] = {f.lifetime, f.header.id, f.header.class_revision} }
		}
		if f := paired_origin; f != nil {
			view.slots[0] = {f.lifetime, f.header.id, f.header.class_revision}
			view.boot_address = f.address
		}
		return
	}
	for &observation, slot in view.slots {
		if slot != abi.BOOT_DISPLAY_SLOT && slot != abi.GPU_SLOT && device_index(u64(slot)) < 0 { continue }
		f := pci_find(inv, 0x80000000 | u32(slot)<<11)
		if f == nil || f.header.kind&0x7f != 0 { continue }
		observation = {f.lifetime, f.header.id, f.header.class_revision}
	}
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
