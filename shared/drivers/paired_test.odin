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
	                          {6,0x00101b36,0x01080200},{7,0x10421af4,0x01000000}}}
	copy(v.origin.path[:], transmute([]u8)string("\x02\x01\x0c\x00\xd0\x41\x03\x0a\x00\x00\x00\x00\x01\x01\x06\x00\x00\x05\x7f\xff\x04\x00"))
	s := select_boot(&v)
	for role, i in PAIRED_ROLES {
		id := v.devices[i].lifetime
		testing.expect(t, selected(s, 1, role, id))
		testing.expect(t, !selected(s, 2, role, id) && !selected(s, 1, role, id+1))
		wrong := s
		wrong.version += 1
		testing.expect(t, !selected(wrong, 1, role, id))
		wrong = s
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
		case 7: for &d in bad.devices[2:] { d.class_revision = 0x09000000 }
		}
		got := select_boot(&bad)
		testing.expect(t, got.builds == [5]Build{1,2,0,0,0} && got.devices[2] == 0)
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
