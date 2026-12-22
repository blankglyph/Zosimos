package drivers

import "os:abi"

// Compiled into the offline diagnostic set. The kernel independently
// enforces its fixed grant restrictions. Protocol checks still follow.
keyboard := [1]Rule{{abi.VIRTIO_INPUT, 0x0900, 0, 255}}
pointer := [2]Rule{{abi.VIRTIO_INPUT, 0x0902, 0, 255}, {abi.VIRTIO_INPUT, 0x0980, 0, 255}}
gpu := [1]Rule{{0x10501af4, 0x0380, 0, 255}}
block := [3]Rule{
	{0x10421af4, 0x0100, 0, 255}, // Modern Virtio block
	{0x29228086, 0x0106, 0, 255}, // ICH9 AHCI
	{0x00101b36, 0x0108, 0, 255}, // QEMU NVMe
}

// Recheck the immutable grant before requesting an IRQ or touching MMIO.
accepts :: proc "contextless" (info: ^abi.Device_Info, rules: []Rule) -> bool {
	ok, valid := matches({info.config[0], info.config[2]}, rules)
	return valid && ok
}
