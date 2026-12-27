package drivers

import "os:abi"

// Private to one sealed Q35 kit. Build keys refer to exactly one ELF
// and compiled declaration each in that generation. No runtime updates.
PAIRED_POLICY :: abi.PAIRED_POLICY
FULL_KEYS :: Build(2)
SHORT_KEYS :: Build(4)
SELECT_BOOT :: 0x534710
BLOCK_READY :: 0x534711
SELECT_STANDBY :: 0x534712
POINTING :: Build(5)
ROLE_COUNT :: 8
PAIRED_ROLES := [ROLE_COUNT]int{abi.GPU_SLOT, abi.KEYBOARD_SLOT, 5, 6, 7, abi.POINTER_SLOT,
                                 abi.SPARE_KEYBOARD, abi.SPARE_POINTER}
Paired_View :: struct {
	version, session: u64,
	boot_address, keyboard_modes: u32,
	boot: abi.PCI_Observation,
	origin: abi.Boot_Origin,
	devices: [ROLE_COUNT]abi.PCI_Observation,
	grants: [ROLE_COUNT]u8, // PCI_Grant_State, packed to fit the private launch payload.
}
Selection :: struct {
	version, session: u64,
	builds: [ROLE_COUNT]Build,
	keyboard_modes: u32,
	devices: [ROLE_COUNT]abi.PCI_Lifetime,
}
#assert(size_of(Paired_View) <= size_of(abi.Payload))

Standby_Check :: struct {
	version, session: u64,
	role, modes: u32,
	previous, fresh: abi.PCI_Lifetime,
}

// Init submits this only after collecting the exact exit and observing
// quarantine. Reconstruct only the requested pair in the original sealed
// inventory. A standby choice contains no requests for unrelated roles.
choose_standby :: proc "contextless" (v: ^Paired_View, check: Standby_Check) -> Selection {
	if check.version != PAIRED_POLICY || check.session == 0 || check.session != v.session ||
	   check.previous == 0 || check.fresh == 0 || check.previous == check.fresh ||
	   check.modes != v.keyboard_modes { return {} }
	old, next := 1,6
	if check.role == abi.SPARE_POINTER { old,next = 5,7 }
	else if check.role != abi.SPARE_KEYBOARD { return {} }
	a,b := v.devices[old],v.devices[next]
	if a.lifetime != check.previous || b.lifetime != check.fresh || v.grants[next] != 0 ||
	   a.id != abi.VIRTIO_INPUT || a.id != b.id || a.class_revision>>16 != b.class_revision>>16 { return {} }
	current := v^
	current.grants[old] = u8(abi.PCI_Grant_State.Quarantined)
	for &device, i in current.devices { if i != next { device = {} } }
	return select_boot(&current)
}

// The paired FAT image occupies a whole, read-only, transitional Virtio
// drive. Reject partitions, indirect paths, missing or conflicting geometry.
// This checks exclusion only. Pairing remains a separate launcher guarantee.
paired_source :: proc "contextless" (v: ^Paired_View) -> bool {
	o := &v.origin
	p := o.path[:]
	return v.boot.lifetime != 0 && v.boot.id == 0x10011af4 && v.boot.class_revision>>16 == 0x0100 &&
	       o.version == abi.ORIGIN_VERSION && o.status == .Captured && o.partition == 0 &&
	       o.length == 22 && o.unit == 512 && o.blocks == 131072 && o.parent_bytes == 0 &&
	       o.parent_unit == 0 && o.parent_blocks == 0 && o.parent_media == 0 &&
	       string(p[:6]) == "\x02\x01\x0c\x00\xd0\x41" && (p[6] == 3 || p[6] == 8) &&
	       string(p[7:17]) == "\x0a\x00\x00\x00\x00\x01\x01\x06\x00\x00" &&
	       p[17] < 32 && v.boot_address == (0x80000000 | u32(p[17])<<11) &&
	       string(p[18:22]) == "\x7f\xff\x04\x00"
}

keyboard_mode :: proc "contextless" (build: Build) -> u32 {
	if build == FULL_KEYS { return abi.KEYBOARD_64 }
	if build == SHORT_KEYS { return abi.KEYBOARD_32 }
	return 0
}

// Exact keys are scoped to one sealed catalogue. The default is
// independent of catalogue order. A withdrawal can only narrow the set.
select_keyboard :: proc "contextless" (device: Device, modes: u32) -> Decision {
	if modes&~abi.KEYBOARD_MODES != 0 { return {reason=.Invalid} }
	candidates := [2]Candidate{{SHORT_KEYS, keyboard[:]}, {FULL_KEYS, keyboard[:]}}
	allowed: [2]Build
	n := 0
	for c in candidates {
		if modes&keyboard_mode(c.build) == 0 { continue }
		allowed[n] = c.build
		n += 1
	}
	return choose(device, candidates[:], {allowed=allowed[:n], default_build=FULL_KEYS})
}

fixed_driver :: proc "contextless" (role: int) -> (Build, []Rule) {
	switch role {
	case abi.GPU_SLOT: return 1, gpu[:]
	case 5, 6, 7: return 3, block[:]
	case abi.POINTER_SLOT, abi.SPARE_POINTER: return POINTING, pointer[:]
	}
	return 0, nil
}

select_boot :: proc "contextless" (v: ^Paired_View) -> Selection {
	if v.version != PAIRED_POLICY || v.session == 0 { return {} }
	s := Selection{version=v.version, session=v.session}
	for device, i in v.devices {
		if device.lifetime == 0 || device.lifetime == v.boot.lifetime { continue }
		if v.grants[i] >= u8(abi.PCI_Grant_State.Quarantined) { continue }
		role := PAIRED_ROLES[i]
		// A spare is dormant at startup. A fresh selection requires a
		// quarantined primary, never just a failed or missing match.
		if role == abi.SPARE_KEYBOARD && v.grants[1] != u8(abi.PCI_Grant_State.Quarantined) { continue }
		if role == abi.SPARE_POINTER && v.grants[5] != u8(abi.PCI_Grant_State.Quarantined) { continue }
		if role == abi.KEYBOARD_SLOT || role == abi.SPARE_KEYBOARD {
			s.keyboard_modes = v.keyboard_modes
			d := select_keyboard({device.id, device.class_revision}, v.keyboard_modes)
			if d.build != 0 { s.builds[i], s.devices[i] = d.build, device.lifetime }
			continue
		}
		build, rules := fixed_driver(role)
		if build == 0 || build == 3 && !paired_source(v) { continue }
		candidates := [1]Candidate{{build, rules}}
		allowed := [1]Build{build}
		d := choose({device.id, device.class_revision}, candidates[:], {allowed=allowed[:], default_build=build})
		if d.build == build { s.builds[i], s.devices[i] = build, device.lifetime }
	}
	return s
}

selected :: proc "contextless" (s: Selection, session: u64, role: int, id: abi.PCI_Lifetime) -> bool {
	if session == 0 || s.session != session || s.version != PAIRED_POLICY || id == 0 { return false }
	for slot, i in PAIRED_ROLES {
		if slot != role || s.devices[i] != id { continue }
		if slot == abi.KEYBOARD_SLOT || slot == abi.SPARE_KEYBOARD {
			return s.keyboard_modes&~abi.KEYBOARD_MODES == 0 && s.keyboard_modes&keyboard_mode(s.builds[i]) != 0
		}
		build, _ := fixed_driver(slot)
		return build != 0 && s.builds[i] == build
	}
	return false
}
