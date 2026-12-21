package native

import "os:abi"

// SUBMIT snapshots the message. Applications can reuse the staging page
// and wait for the returned local handle alongside their other events.
submit :: proc "contextless" (endpoint, contract: int, guard: int = 0) -> int {
	return invoke(abi.SYS_SUBMIT, endpoint, contract, guard)
}

// A completed reply wins a race with cancellation. Rejected means the
// service never received this request. Unknown requires reconciliation.
collect :: proc "contextless" (request: int, cancel := false) -> (abi.Request_Result, int) {
	rc := invoke(abi.SYS_COLLECT, request, int(cancel))
	if rc != 0 { return {}, rc }
	return (cast(^abi.Request_Result)uintptr(abi.BUFFER + abi.REQUEST_RESULT_OFFSET))^, 0
}

// The guard is an explicit endpoint. Its withdrawal cancels the pending
// request in the kernel, even before this task gets another CPU turn.
guarded_call :: proc "contextless" (endpoint, contract, guard: int) -> abi.Request_Result {
	request := submit(endpoint, contract, guard)
	if request < 0 { return {.Rejected, request} }
	_, wait_rc := wait_events([]int{request})
	result, rc := collect(request, wait_rc != 0)
	if rc != 0 { close(request); return {.Unknown, rc} }
	if wait_rc != 0 && result.kind == .Rejected { result.value = wait_rc }
	return result
}
