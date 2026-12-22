#+build !freestanding
package kernel

import "core:testing"
import "os:abi"

@(test)
pci_budget_preserves_mandatory_interrupts :: proc(t: ^testing.T) {
	x := PCI_Route{reg=64,control=0x11}
	type_case :: struct { free, slot: int, required, ready, use: bool, rc: int }
	for c in ([]type_case{
		{11,9,true,true,true,0}, {10,9,true,true,false,abi.NO_SPACE},
		{10,9,false,true,false,0}, {9,9,false,true,false,abi.NO_SPACE},
		{11,0,true,true,false,abi.NO_SPACE}, {11,0,false,true,false,0},
		{11,9,true,false,false,abi.NOT_FOUND}, {11,9,false,false,false,0},
	}) {
		use, rc := pci_budget(c.free, 10, x, c.ready, c.required, c.slot)
		testing.expect(t, use == c.use && rc == c.rc)
	}
	use, status := pci_budget(10, 10, {reg=64,control=5}, true, true, 9)
	testing.expect(t, use && status == 0)
	_, status = pci_budget(11, 10, {}, true, true, 9)
	testing.expect(t, status == abi.NOT_FOUND)
}

@(test)
pci_reserved_irq_slot_cannot_be_taken_by_late_grants :: proc(t: ^testing.T) {
	child: Task
	for &cap in child.caps[abi.SELF+1:] { cap.kind = .Port }
	testing.expect(t, irq_slot(&child) == 0)
	child.caps[7] = {}
	child.irq_slot = irq_slot(&child)
	testing.expect(t, child.irq_slot == 7 && empty_slot(&child) == abi.NO_SPACE)
	testing.expect(t, grant(&child, 7, {kind=.Delegate_Port}, 0, false) == abi.INVALID)
	testing.expect(t, child.caps[7] == {})
	child.irq_slot = 0
	testing.expect(t, empty_slot(&child) == 7 && grant_slot_available(&child, 7))
}

@(test)
pci_interrupt_tables_must_fit_and_stay_private :: proc(t: ^testing.T) {
	x := PCI_Route{reg=64,control=0x11|64<<16,table_desc=8192,pba_desc=12288}
	testing.expect(t, msix_regions(x, 16384, 8192))
	testing.expect(t, !msix_regions(x, 12296, 8192)) // 65 bits require two words.
	testing.expect(t, !msix_regions(x, 16384, 12288))
	for pba in ([]u32{4096,8192+1024,12289,16384,0xfffffff8}) {
		x.pba_desc = pba
		testing.expect(t, !msix_regions(x, 16384, 8192))
	}
	x.table_desc, x.pba_desc = 8192+4088, 16384
	testing.expect(t, !msix_regions(x, 32768, 8192))
}

@(test)
pci_register_window_cannot_alias_high_words_or_interrupt_pages :: proc(t: ^testing.T) {
	f := PCI_Function{}
	f.header.bars = {0x80000004,0xf0000000,0x90000000,0,0,0}
	_, valid := pci_memory_bar(&f, 1)
	testing.expect(t, !valid)
	addr, ok := pci_memory_bar(&f, 2)
	testing.expect(t, ok && addr == 0x90000000)
	others := []Device{{base=0x80000000,end=0x80004000,irq_base=addr,irq_end=addr+4096}}
	for base in ([]u64{addr,0x80001000,0x1000,max(u64)-4095}) {
		testing.expect(t, !pci_range_free(base, 4096, others))
	}
	testing.expect(t, pci_range_free(addr+4096, 4096, others))
}

@(thread_local)
configuration: [64]u32

route_fixture :: proc "c" (address: u32) -> u32 { return configuration[(address&255)/4] }

@(test)
pci_interrupt_recheck_covers_the_capability_and_descriptors :: proc(t: ^testing.T) {
	f := PCI_Function{address=ROOT}
	configuration = {}
	configuration[13], configuration[16] = 64, 0x4009
	_, rc := pci_route(&f, route_fixture)
	testing.expect(t, rc == abi.INVALID) // Cycle.
	configuration[16] = 0x5009
	configuration[20], configuration[21], configuration[22] = 0x11, 1, 2049
	baseline, status := pci_route(&f, route_fixture)
	testing.expect(t, status == 0 && baseline.reg == ROOT+80)
	for i in 20..=22 {
		configuration[i] += 1<<16
		next, code := pci_route(&f, route_fixture)
		testing.expect(t, code != 0 || next != baseline)
		configuration[i] -= 1<<16
	}
	inv: PCI_Inventory
	member := PCI_Member{function=&f}
	d := Device{member=&member,route=baseline}
	testing.expect(t, pci_route_current(&inv, &d, route_fixture))
	configuration[22] += 8
	testing.expect(t, !pci_route_current(&inv, &d, route_fixture) && f.retired)
	configuration[22] -= 8
	testing.expect(t, !pci_route_current(&inv, &d, route_fixture))
	configuration[13] = 248
	configuration[62] = 0x11
	_, rc = pci_route(&f, route_fixture)
	testing.expect(t, rc == abi.INVALID)
}

@(test)
pci_activation_requires_the_reserved_mode :: proc(t: ^testing.T) {
	info := abi.Device_Info{bar=4,bytes=16384}
	offer := abi.PCI_Offer{abi.PCI_RESOURCE_VERSION,8,1}
	testing.expect(t, activation_matches(&info, offer, 4,16384,8,1))
	for i in 0..<4 {
		request := [4]u64{4,16384,8,1}
		request[i] += 1
		testing.expect(t, !activation_matches(&info, offer, request[0], request[1], request[2], request[3]))
	}
}
