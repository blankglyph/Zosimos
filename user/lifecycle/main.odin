// Diagnostic boot roles for the two distinct missing-reply cases.
package lifecycle

import "os:abi"
import "os:protocol"
import rt "os:native"

@(export)
user_main :: proc "c" () -> ! {
	switch rt.program() {
	case "display", "filesystem": // Never accept.
	case "keyboard":
		if rt.receive().op != protocol.KEY_READY { rt.exit(1) }
	case "temporary":
		launcher := rt.handle(protocol.LAUNCHER)
		if launcher > 0 {
			if rt.wait_any([]int{launcher}) <= 0 { rt.exit(1) }
			child := rt.launch("fault", "instruction")
			if child <= 0 { rt.exit(1) }
			result, rc := rt.wait(child)
			if rc != 0 || result.kind != .Faulted { rt.exit(1) }
			rt.exit(73)
		}
	case: rt.exit(1)
	}
	for { rt.invoke(abi.SYS_SLEEP_TICK) }
}
