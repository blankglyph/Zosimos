// Test-only external command. The fixture supplies a build name in a
// second source file and keeps the same application UUID across rebuilds.
package probe

import "base:intrinsics"
import "os:abi"
import rt "os:native"
import "os:protocol"

initial: [5013]u8 = {0=25, 4095=41, 4096=62, 5012=73}
scratch: [12403]u8

@(export)
user_main :: proc "c" () -> ! {
	output := rt.handle(protocol.OUTPUT)
	if output <= 0 || rt.program() != "probe" || rt.startup().version != abi.VERSION ||
	   rt.startup().private_pages != 0 || rt.startup().bundle_size != 0 { rt.exit(1) }
	for slot in abi.SELF+1..<abi.HANDLE_COUNT {
		grant := rt.invoke(abi.SYS_STARTUP_HANDLE, slot)
		if grant != abi.CLOSED && grant != output { rt.exit(2) }
	}
	if rt.invoke(abi.SYS_ENDPOINT_INFO, output) != abi.REPLY_VALUE ||
	   rt.message().op != protocol.WRITE { rt.exit(3) }
	for b, i in initial {
		expected: u8
		switch i {
		case 0: expected = 25
		case 4095: expected = 41
		case 4096: expected = 62
		case 5012: expected = 73
		}
		if b != expected { rt.exit(4) }
	}
	for &b, i in scratch {
		if b != 0 { rt.exit(5) }
		b = u8(i)
	}
	args: rt.Args
	words := rt.args(&args)
	if len(words) == 1 && words[0] == "crash" {
		rt.write("running "+BUILD_NAME+"\r\n")
		intrinsics.trap()
	}
	if len(words) == 1 && words[0] == "hold" {
		rt.write("holding "+BUILD_NAME+"\r\n")
		rt.wait_any([]int{abi.SELF})
		rt.exit(6)
	}
	if len(words) == 1 && words[0] == "status" { rt.exit(17) }
	if len(words) != 3 || words[0] != "two words" || words[1] != "" || words[2] != "last" { rt.exit(7) }
	rt.write("checked "+BUILD_NAME+"\r\n")
	rt.exit(0)
}
