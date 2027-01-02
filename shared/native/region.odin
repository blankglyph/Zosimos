package native

import "os:abi"

// Preserve an in-progress message, including when the kernel lacks v1.
// The caller supplies the revision it captured while controlling reuse.
private_memory :: proc "contextless" (request: abi.Region_Request) -> (reply: abi.Region_Result, rc: int) {
	at := cast(^abi.Region_Result)uintptr(abi.BUFFER)
	saved := at^
	(cast(^abi.Region_Request)at)^ = request
	rc = invoke(abi.PRIVATE_REGION)
	if rc == 0 || rc == abi.REGION_STALE { reply = at^ }
	at^ = saved
	return
}
