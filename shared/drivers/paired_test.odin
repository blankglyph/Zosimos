#+build !freestanding
package drivers

import "core:testing"
import "os:abi"

@(test)
paired_selection_is_scoped_and_storage_requires_origin :: proc(t: ^testing.T) {
	v := Paired_View{version=PAIRED_POLICY, session=1, keyboard_modes=abi.KEYBOARD_MODES, boot_address=0x80002800,
	                 boot={2,0x10011af4,0x01000000},
	                 origin={version=abi.ORIGIN_VERSION, status=.Captured, length=22, unit=512, blocks=131072},
	                 devices={{3,0x10501af4,0x03800000},{4,abi.VIRTIO_INPUT,0x09000000},{5,0x10421af4,0x01000000},
	                          {6,0x00101b36,0x01080200},{7,0x10421af4,0x01000000},
	                          {8,abi.VIRTIO_INPUT,0x09800000},{9,abi.VIRTIO_INPUT,0x09000000},
	                          {10,abi.VIRTIO_INPUT,0x09800000}}}
	copy(v.origin.path[:], transmute([]u8)string("\x02\x01\x0c\x00\xd0\x41\x03\x0a\x00\x00\x00\x00\x01\x01\x06\x00\x00\x05\x7f\xff\x04\x00"))
	initial := select_boot(&v)
	testing.expect_value(t, initial.builds, [ROLE_COUNT]Build{1,2,3,3,3,POINTING,0,0})
	replacing := v
	replacing.grants[1], replacing.grants[5] = u8(abi.PCI_Grant_State.Quarantined), u8(abi.PCI_Grant_State.Quarantined)
	s := select_boot(&replacing)
	testing.expect_value(t, s.builds, [ROLE_COUNT]Build{1,0,3,3,3,0,2,POINTING})
	for role, i in PAIRED_ROLES {
		id := v.devices[i].lifetime
		chosen := s if role == abi.SPARE_KEYBOARD || role == abi.SPARE_POINTER else initial
		testing.expect(t, selected(chosen, 1, role, id))
		testing.expect(t, !selected(chosen, 2, role, id) && !selected(chosen, 1, role, id+1))
		wrong := chosen
		wrong.version += 1
		testing.expect(t, !selected(wrong, 1, role, id))
		wrong = chosen
		wrong.builds[i] += 1
		testing.expect(t, !selected(wrong, 1, role, id))
	}
	for i in 0..<8 {
		bad := v
		switch i {
		case 0: bad.origin.status = .Missing
		case 1: bad.origin.path[17] += 1
		case 2: bad.origin.length -= 1
		case 3: bad.origin.partition = 1
		case 4: bad.origin.blocks += 1
		case 5: bad.origin.unit = 4096
		case 6: bad.boot.lifetime = 5; bad.devices[3], bad.devices[4] = {}, {}
		case 7: for &d in bad.devices[2:5] { d.class_revision = 0x09000000 }
		}
		got := select_boot(&bad)
		testing.expect(t, got.builds == [ROLE_COUNT]Build{1,2,0,0,0,POINTING,0,0} && got.devices[2] == 0)
	}
}

@(test)
keyboard_selection_obeys_current_approvals :: proc(t: ^testing.T) {
	device := Device{abi.VIRTIO_INPUT,0x09000000}
	testing.expect_value(t, select_keyboard(device,abi.KEYBOARD_MODES).build,FULL_KEYS)
	testing.expect_value(t, select_keyboard(device,abi.KEYBOARD_32).build,SHORT_KEYS)
	testing.expect_value(t, select_keyboard(device,abi.KEYBOARD_64).build,FULL_KEYS)
	testing.expect_value(t, select_keyboard(device,0).build,Build(0))
	testing.expect_value(t, select_keyboard(device,7).build,Build(0))
	device.class_revision = 0x09800000
	testing.expect_value(t, select_keyboard(device,abi.KEYBOARD_MODES).build,Build(0))
}

@(test)
fresh_match_is_limited_to_one_standby :: proc(t: ^testing.T) {
	v := Paired_View{version=PAIRED_POLICY,session=3,keyboard_modes=abi.KEYBOARD_32}
	v.devices[1],v.devices[5] = {3,abi.VIRTIO_INPUT,0x09000000},{4,abi.VIRTIO_INPUT,0x09800000}
	v.devices[6],v.devices[7] = {5,abi.VIRTIO_INPUT,0x09000000},{6,abi.VIRTIO_INPUT,0x09800000}
	for slot,i in ([2]int{abi.SPARE_KEYBOARD,abi.SPARE_POINTER}) {
		check := Standby_Check{PAIRED_POLICY,3,u32(slot),abi.KEYBOARD_32,abi.PCI_Lifetime(3+i),abi.PCI_Lifetime(5+i)}
		s := choose_standby(&v,check)
		testing.expect(t,selected(s,3,slot,check.fresh))
		for n, at in s.builds { testing.expect(t,(n != 0) == (at == 6+i)) }
		for j in 0..<8 {
			bad, current := check,v
			switch j {
			case 0: bad.session -= 1
			case 1: bad.role = 9
			case 2: bad.version += 1
			case 3: bad.previous += 1
			case 4: bad.fresh = bad.previous
			case 5: bad.modes = abi.KEYBOARD_MODES
			case 6: current.grants[6+i] = u8(abi.PCI_Grant_State.Active)
			case 7: current.devices[6+i].class_revision = 0x09020000
			}
			testing.expect(t,choose_standby(&current,bad) == {})
		}
	}
}
