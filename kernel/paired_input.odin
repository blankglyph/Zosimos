package kernel

import "os:abi"

// The trusted launcher sets both fields. A single field (including a
// physical slot number) never assigns a role. Preserve the ordinary
// bridge observation too, so it cannot silently become a standby port.
Input_Port :: struct {
	role: enum u8 { None, Ordinary, Keyboard, Pointer, Invalid },
	number: u8,
	slot: u16,
}
POINTER_PORT :: 70
KEYBOARD_PORT :: 71

// The spare is a different inventory entry behind a verified port.
// Neither failed discovery nor a timeout can satisfy this prerequisite.
standby_allowed :: proc "contextless" (claim: ^PCI_Claim, slot: u64) -> bool {
	if slot != abi.SPARE_KEYBOARD && slot != abi.SPARE_POINTER { return true }
	keyboard := slot == abi.SPARE_KEYBOARD
	original := abi.KEYBOARD_SLOT if keyboard else abi.POINTER_SLOT
	old, fresh := claim.slots[original],claim.slots[slot]
	a, b := old.function,fresh.function
	if a == nil || b == nil || a == b || a.retired || b.retired ||
	   !old.quarantined || old.driver != nil || fresh.driver != nil || fresh.quarantined ||
	   a.lifetime == 0 || b.lifetime == 0 || a.lifetime == b.lifetime ||
	   b.parent == nil || b.parent.retired || b.parent == a.parent ||
	   !paired_role(a,original) || !paired_role(b,original) ||
	   a.header.class_revision>>16 != b.header.class_revision>>16 { return false }
	return b.parent.input_port.role == .Keyboard if keyboard else b.parent.input_port.role == .Pointer
}

// Read only the supported Q35 root port after the bounded inventory
// scan has finished. Capabilities are confined to this function's 256
// bytes of conventional configuration space. Never change forwarding.
paired_input_port :: proc "contextless" (p: ^PCI_Function, read: PCI_Read) -> Input_Port {
	bad := Input_Port{role=.Invalid}
	if p.header.kind != 1 || p.header.class_revision>>8 != 0x060400 || p.address&0x700 != 0 { return bad }
	at := read(p.address+52)&255
	seen: u64
	result: Input_Port
	for at != 0 {
		if at < 64 || at%4 != 0 { return bad }
		bit := u64(1)<<(at/4)
		if seen&bit != 0 { return bad }
		seen |= bit
		reg := p.address+at
		cap := read(reg)
		if cap&255 == 0x10 {
			// PCI Express root port with a slot. Link capabilities
			// contain the port number, slot capabilities its label.
			if result.role != .None || at > 232 || (cap>>16)&0x1f0 != 0x140 { return bad }
			number, slot := u8(read(reg+12)>>24), u16(read(reg+20)>>19)
			result = {.Ordinary, number, slot}
			if number == KEYBOARD_PORT || slot == KEYBOARD_PORT {
				if number != KEYBOARD_PORT || slot != KEYBOARD_PORT { return bad }
				result.role = .Keyboard
			} else if number == POINTER_PORT || slot == POINTER_PORT {
				if number != POINTER_PORT || slot != POINTER_PORT { return bad }
				result.role = .Pointer
			}
		}
		at = (cap>>8)&255
	}
	if result.role == .None { return bad }
	return result
}

paired_port_current :: proc "contextless" (p: ^PCI_Function, read: PCI_Read) -> bool {
	return p.input_port.role == .None || paired_input_port(p, read) == p.input_port
}

// Examine even retired candidates. Losing a function cannot resolve
// ambiguity. An empty reserve port conveys no device observation.
paired_inputs :: proc "contextless" (inv: ^PCI_Inventory, primary: int) -> (^PCI_Function, ^PCI_Function) {
	keys := primary == abi.KEYBOARD_SLOT
	port, active, spare: ^PCI_Function
	for &p in inv.functions[:inv.count] {
		if !(keys && p.input_port.role == .Keyboard || !keys && p.input_port.role == .Pointer) { continue }
		if port != nil || p.retired || p.header.forwarding != 2 { return nil, nil }
		port = &p
	}
	for &f in inv.functions[:inv.count] {
		standby := port != nil && f.parent == port
		if !paired_role(&f, primary) {
			if standby { return nil, nil }
			continue
		}
		if f.retired || f.header.kind != 0 || f.address&0x700 != 0 { return nil, nil }
		if standby {
			if spare != nil { return nil, nil }
			spare = &f
		} else {
			if active != nil { return nil, nil }
			if p := f.parent; p != nil {
				if p.retired || p.parent != nil || p.input_port.role != .Ordinary ||
				   p.header.forwarding != 2 { return nil, nil }
			}
			active = &f
		}
	}
	if active == nil || spare != nil && spare.header.class_revision>>16 != active.header.class_revision>>16 {
		return nil, nil
	}
	return active, spare
}
