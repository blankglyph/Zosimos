package greet

import "os:abi"
import rt "os:native"
import "os:protocol"

@(export)
user_main :: proc "c" () -> ! {
	// Fail visibly in the acceptance test if a launcher supplies extra rights.
	if rt.startup().version != abi.VERSION { rt.exit(1) }
	for &grant in rt.startup().grants {
		if grant.length > 0 && string(grant.bytes[:grant.length]) != protocol.OUTPUT { rt.exit(2) }
	}
	// The release exercise can deliberately block this same installed
	// build. It has no input grant and must be stopped by the user.
	storage: rt.Args
	args := rt.args(&storage)
	if len(args) == 1 && args[0] == "--wait" {
		if _, status := rt.write("Waiting. Press Ctrl+C to stop.\r\n"); status != 0 { rt.exit(3) }
		rt.wait_any([]int{abi.SELF})
		rt.exit(4)
	}
	if _, status := rt.write("Hello from a local application!\r\n"); status != 0 { rt.exit(3) }
	rt.exit(0)
}
