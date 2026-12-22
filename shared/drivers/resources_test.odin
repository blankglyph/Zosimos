#+build !freestanding
package drivers

import "core:testing"
import "os:abi"

@(test)
resource_modes_select_complete_fallbacks :: proc(t: ^testing.T) {
	modes := []Resource_Mode{{4,16384,512,8}, {4,16384,64,1}}
	for cap in ([]Resource_Mode{{4,16384,512,1}, {4,16384,64,8}}) {
		mode, ok := select_mode(modes, cap)
		testing.expect(t, ok && mode == modes[1])
	}
	chosen, ok := select_mode(modes, modes[0])
	testing.expect(t, ok && chosen == modes[0])
	for cap in ([]Resource_Mode{{4,16384,63,8}, {4,16384,512,0}, {3,16384,512,8}, {4,4096,512,8}}) {
		_, fits := select_mode(modes, cap)
		testing.expect(t, !fits)
	}
}

@(test)
resource_modes_validate_the_complete_declaration :: proc(t: ^testing.T) {
	valid := Resource_Mode{4,16384,8,1}
	modes: [MAX_MODES+1]Resource_Mode
	for &mode in modes { mode = valid }
	for count in ([]int{0, len(modes)}) {
		_, ok := select_mode(modes[:count], valid)
		testing.expect(t, !ok)
	}
	for bad in ([]Resource_Mode{{6,4096,1,1}, {4,4097,8,1}, {4,0,8,1}, {4,4096,0,1},
	                            {4,4096,max(u64),1}, {4,4096,8,max(u64)}}) {
		modes[1] = bad
		_, ok := select_mode(modes[:2], valid)
		testing.expect(t, !ok)
	}
}

@(test)
resource_boot_templates_require_exact_approved_grants :: proc(t: ^testing.T) {
	for rule in block {
		info := abi.Device_Info{bar=4,bytes=16384}
		info.config[0] = rule.id
		if rule.id == 0x29228086 { info.bar, info.bytes = 5, 4096 }
		if rule.id == 0x00101b36 { info.bar, info.bytes = 0, 8192 }
		for vectors in ([]u64{0,1}) {
			mode, ok := boot_mode(&info, {abi.PCI_RESOURCE_VERSION,8,vectors})
			testing.expect(t, ok && mode.vectors == vectors)
		}
	}
	info := abi.Device_Info{bar=4,bytes=16384}
	info.config[0] = abi.VIRTIO_INPUT
	for offer in ([]abi.PCI_Offer{{1,8,0}, {1,8,2}, {1,7,1}, {1,9,1}, {0,8,1}}) {
		_, ok := boot_mode(&info, offer)
		testing.expect(t, !ok)
	}
	info.config[0] = gpu[0].id
	_, ok := boot_mode(&info, {abi.PCI_RESOURCE_VERSION,8+abi.GPU_PAGES,u64(abi.GPU_GRID)})
	testing.expect(t, ok)
}
