package exercise

import "os:abi"
import "os:protocol"
import rt "os:native"

exited :: proc "contextless" (handle: int, code: int = 0) -> bool {
	result, rc := rt.wait(handle)
	return rc == 0 && result == abi.Completion{kind=.Exited, exit_code=code}
}

wait_denied :: proc "contextless" (handle: int) -> bool {
	result, rc := rt.wait(handle)
	return rc == abi.DENIED && result == abi.Completion{}
}

page_faulted :: proc "contextless" (handle: int, address: u64) -> bool {
	result, rc := rt.wait(handle)
	f := result.fault
	// The guard and ungranted launch memory are absent.
	error := u64(6) if address == abi.IMAGE_LIMIT || address == abi.PRIVATE_BASE else u64(7)
	return rc == 0 && result.kind == .Faulted && result.exit_code == 0 &&
	       f.vector == abi.PAGE_FAULT && f.address == address && f.error_code == error &&
	       f.instruction_pointer >= abi.USER_BASE && f.instruction_pointer < abi.IMAGE_LIMIT
}

exercise_completion :: proc "contextless" () {
	output := rt.handle(protocol.OUTPUT)
	// Both numbers used to collide with kernel results. Observe before reaping.
	for code, i in ([2]int{-6, abi.DENIED}) {
		mode := "negative" if i == 0 else "denied"
		child := rt.launch_with_output(output, "probe", mode)
		if child < 0 || !rt.ready(rt.wait_any([]int{child}), child) ||
		   !exited(child, code) || !wait_denied(child) { rt.exit(1) }
	}
	if !exited(rt.launch_with_output(output, "probe", "minimum"), min(int)) ||
	   !exited(rt.launch_with_output(output, "probe", "maximum"), max(int)) ||
	   !page_faulted(rt.launch("fault", "startup"), abi.STARTUP) ||
	   !page_faulted(rt.launch("fault", "guard"), abi.IMAGE_LIMIT) { rt.exit(1) }

	// An invalid instruction must not leak the previous page fault's CR2.
	result, rc := rt.wait(rt.launch("fault", "instruction"))
	f := result.fault
	if rc != 0 || result.kind != .Faulted || f.vector != 6 || f.error_code != 0 ||
	   f.address != 0 || f.instruction_pointer < abi.USER_BASE ||
	   f.instruction_pointer >= abi.IMAGE_LIMIT { rt.exit(1) }
	rt.write("structured completion passed\r\n")
}
