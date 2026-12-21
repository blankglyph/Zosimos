package native

import "os:abi"

close :: proc "contextless" (handle: int) -> int {
	return invoke(abi.SYS_CLOSE, handle)
}

duplicate :: proc "contextless" (endpoint: int) -> int {
	return invoke(abi.SYS_DUPLICATE, endpoint)
}

mint_endpoint :: proc "contextless" (op: u64, reply_cap := false) -> int {
	return invoke(abi.SYS_MINT_ENDPOINT, abi.SELF, int(op), int(reply_cap))
}

accept_endpoint :: proc "contextless" (op: u64 = 0, expected: int = 0) -> int {
	return invoke(abi.SYS_ACCEPT_ENDPOINT, int(op), expected)
}

accept_local :: proc "contextless" (expected: int) -> (u64, int) {
	rc := invoke(abi.SYS_ACCEPT_LOCAL, expected)
	if rc != 0 { return 0, rc }
	return message().op, 0
}

grant_copy :: proc "contextless" (child, slot, endpoint: int) -> int {
	return invoke(abi.SYS_GRANT_COPY, child, slot, endpoint)
}

revoke :: proc "contextless" (op: u64) -> int {
	return invoke(abi.SYS_REVOKE, abi.SELF, int(op))
}

// Keep this endpoint usable. Invalidate only the branches derived from it.
revoke_descendants :: proc "contextless" (handle: int) -> int {
	return invoke(abi.SYS_REVOKE_DESCENDANTS, handle)
}

try_reply :: proc "contextless" (status: int, transfer: int = 0) -> int {
	return invoke(abi.SYS_REPLY, status, transfer)
}
