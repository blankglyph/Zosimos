package native

import "os:abi"
import "os:protocol"

foreign {
	invoke :: proc "c" (number: int, a: int = 0, b: int = 0, c: int = 0, d: int = 0) -> int ---
}

startup :: proc "contextless" () -> ^abi.Startup {
	return cast(^abi.Startup)uintptr(abi.STARTUP)
}

message :: proc "contextless" () -> ^abi.Message {
	return cast(^abi.Message)uintptr(abi.BUFFER)
}

handle_list :: proc "contextless" () -> ^abi.Handle_List {
	return cast(^abi.Handle_List)uintptr(abi.BUFFER + abi.HANDLES_OFFSET)
}

Args :: protocol.Arguments

// Init alone starts without a launch message. Its identity is fixed at boot.
launch_data :: proc "contextless" (storage: ^Args = nil) -> (string, int) {
	start := startup()
	if start.bundle_size != 0 { return "init", 0 }
	selector, args, ok := protocol.decode_launch(start.data[:start.data_len], storage)
	if !ok { exit(1) }
	return selector, int(args[0])
}

program :: proc "contextless" () -> string {
	selector, _ := launch_data()
	return selector
}

args :: proc "contextless" (storage: ^Args) -> []string {
	_, count := launch_data(storage)
	return storage[:count]
}

exit :: proc "contextless" (code: int) -> ! {
	invoke(abi.SYS_EXIT, code)
	for {}
}

receive_offers :: proc "contextless" (poll := false) -> (^abi.Message, int) {
	count := invoke(abi.SYS_RECEIVE, abi.SELF, abi.RECEIVE_POLL if poll else 0)
	if poll && count == abi.WOULD_BLOCK { return nil, 0 }
	if count < 0 || count > abi.MAX_OFFERS { exit(1) }
	return message(), count
}

receive :: proc "contextless" () -> ^abi.Message {
	m, _ := receive_offers()
	return m
}

reply :: proc "contextless" (status: int, transfer: int = 0) {
	rc := try_reply(status, transfer)
	// An accepted client may have been terminated. Nothing moved.
	if rc == abi.ABANDONED && transfer > 0 { close(transfer) }
	if rc != 0 && rc != abi.ABANDONED { exit(1) }
}

request :: proc "contextless" (handle: int, op: u64, text: string, offer: int = 0) -> int {
	m := message()
	if offer < 0 || len(text) > len(m.bytes) { return abi.INVALID }
	m^ = abi.Message{op=op, length=u64(len(text))}
	copy(m.bytes[:], transmute([]u8)text)
	if offer == 0 { return invoke(abi.SYS_CALL, handle) }
	handle_list()[0] = u64(offer)
	return invoke(abi.SYS_CALL, handle, 1)
}

handle :: proc "contextless" (name: string) -> int {
	slot := protocol.find_grant(startup(), name)
	if slot < 0 { return slot }
	return invoke(abi.SYS_STARTUP_HANDLE, slot)
}

Grant :: protocol.Grant

launch :: proc "contextless" (name: string, arguments: ..string) -> int {
	return launch_on(handle(protocol.LAUNCHER), nil, name, ..arguments)
}

// Delegate exactly the supplied endpoint. Plain launch offers nothing.
launch_with_output :: proc "contextless" (output: int, name: string, arguments: ..string) -> int {
	if output < 0 { return output }
	return launch_on(handle(protocol.LAUNCHER), []Grant{{protocol.OUTPUT, output}}, name, ..arguments)
}

launch_on :: proc "contextless" (launcher: int, grants: []Grant, name: string, arguments: ..string) -> int {
	return launch_request(launcher, protocol.LAUNCH, grants, name, arguments)
}

launch_request :: proc "contextless" (launcher: int, method: u64, grants: []Grant, name: string, arguments: []string) -> int {
	if launcher < 0 { return launcher }
	request: abi.Message
	offers, ok := protocol.encode_request(&request, grants, name, arguments)
	if !ok { return abi.INVALID }
	request.op = method
	message()^ = request
	handle_list()^ = offers
	return invoke(abi.SYS_CALL, launcher, len(grants), abi.REPLY_HANDLE)
}

// Copy the result before the next WAIT or use of the staging page.
wait :: proc "contextless" (handle: int) -> (abi.Completion, int) {
	rc := invoke(abi.SYS_WAIT, handle)
	if rc != 0 { return {}, rc }
	result := cast(^abi.Completion)uintptr(abi.BUFFER + abi.COMPLETION_OFFSET)
	return result^, 0
}

// Syscall arguments are signed words. Preserve the complete method bit pattern.
grant_endpoint :: proc "contextless" (child, slot, source: int, op: u64, reply_cap := false) -> int {
	number := abi.SYS_GRANT
	if reply_cap { number = abi.SYS_GRANT_WITH_REPLY_CAP }
	return invoke(number, child, slot, source, int(op))
}
