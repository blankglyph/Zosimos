package fault

import "base:intrinsics"
import "os:abi"
import "os:protocol"
import rt "os:native"

// These probes must fault in ring 3. Reaching exit would fail the tests.
@(export)
user_main :: proc "c" () -> ! {
	storage: rt.Args
	args := rt.args(&storage)
	if rt.startup().private_pages != 0 {
		if rt.startup().private_pages != protocol.GRID_PAGES || len(args) != 1 { rt.exit(1) }
		mem := cast(^[protocol.GRID_PAGES*abi.PAGE]u8)uintptr(abi.PRIVATE_BASE)
		for &value, i in mem[:] {
			if value != 0 { rt.exit(1) }
			value = u8(i%255+1)
		}
		for value, i in mem[:] { if value != u8(i%255+1) { rt.exit(1) } }
		switch args[0] {
		case "fill": rt.exit(0)
		case "nx":
			intrinsics.volatile_store(&mem[0], u8(0xc3)) // RET if execution were incorrectly allowed.
			run := cast(proc "c" ())rawptr(mem)
			run()
		case "end":
			intrinsics.volatile_store(cast(^u8)uintptr(abi.PRIVATE_BASE+len(mem)), u8(1))
		}
		rt.exit(1)
	}
	if len(args) == 1 && args[0] == "instruction" { intrinsics.trap() }
	if len(args) == 1 && args[0] == "fill" {
		intrinsics.volatile_store(cast(^u8)uintptr(abi.PRIVATE_BASE), u8(1))
	} else if len(args) == 1 && args[0] == "startup" {
		rt.startup().version = 0
	} else if len(args) == 1 && args[0] == "guard" {
		(cast(^u8)uintptr(abi.IMAGE_LIMIT))^ = 1
	} else if len(args) == 1 && args[0] == "device" {
		intrinsics.volatile_store(cast(^u32)uintptr(abi.DEVICE_BASE), u32(0))
	} else if len(args) == 1 && args[0] == "display" {
		intrinsics.volatile_store(cast(^u32)uintptr(abi.DISPLAY_BASE), u32(0))
	} else {
		(cast(^u8)uintptr(abi.KERNEL_BASE))^ = 1
	}
	rt.exit(1)
}
