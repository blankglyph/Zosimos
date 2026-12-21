package native

import "os:abi"
import "os:protocol"

// A ticket is tied to this preparation and its launch. A stop revokes
// all copies, including those guarding asynchronous storage submissions.
begin_command :: proc "contextless" (launcher: int, name: string) -> (ticket: int, id: u64) {
	if len(name) == 0 || len(name) > 255 { return abi.INVALID, 0 }
	kind := invoke(abi.SYS_ENDPOINT_INFO, launcher)
	if kind < 0 { return kind, 0 }
	m := message()
	if kind != abi.REPLY_HANDLE || !protocol.is_command_launch(m.op) { return abi.DENIED, 0 }
	m.bytes[0] = protocol.PROCESS_VERSION
	m.length = 1 + u64(copy(m.bytes[1:], transmute([]u8)name))
	ticket = invoke(abi.SYS_CALL, launcher, 0, abi.REPLY_HANDLE)
	if ticket < 0 { return ticket, 0 }
	if m.length != 9 || m.bytes[0] != protocol.PROCESS_VERSION { exit(1) }
	copy((cast(^[8]u8)&id)[:], m.bytes[1:9])
	if id == 0 { exit(1) }
	return
}

// The caller owns both handles until wait_command. The child receives
// only a descendant of output, so closing its own copy cannot free a
// helper from the caller's revocation tree.
Command :: struct {
	child, output: int,
}

launch_command :: proc "contextless" (launcher: int, grants: []Grant, name: string, arguments: ..string) -> Command {
	if launcher < 0 { return {child=launcher} }
	kind := invoke(abi.SYS_ENDPOINT_INFO, launcher)
	if kind < 0 { return {child=kind} }
	method := message().op
	if kind != abi.REPLY_HANDLE || (!protocol.is_execution(method) && method != protocol.LAUNCH) { return {child=abi.DENIED} }
	offers: [abi.MAX_OFFERS]Grant
	if len(grants) > len(offers) { return {child=abi.INVALID} }
	copy(offers[:], grants)
	for g, i in grants {
		if g.name != protocol.OUTPUT { continue }
		if g.handle < 0 { return {child=g.handle} }
		root := duplicate(g.handle)
		if root < 0 { return {child=root} }
		offers[i].handle = root
		child := launch_request(launcher, method, offers[:len(grants)], name, arguments)
		if child < 0 {
			retire_output(root)
			return {child=child}
		}
		return {child, root}
	}
	return {child=abi.INVALID}
}

// Never return to the prompt with a potentially live writer. A closed
// upstream endpoint already invalidated the entire branch.
@(private)
retire_output :: proc "contextless" (root: int) {
	rc := revoke_descendants(root)
	if rc != 0 && rc != abi.CLOSED { exit(1) }
	if close(root) != 0 { exit(1) }
}

wait_command :: proc "contextless" (command: Command) -> (abi.Completion, int) {
	if command.child < 0 { return {}, command.child }
	result, rc := wait(command.child)
	retire_output(command.output)
	if rc != 0 { close(command.child) }
	return result, rc
}

// The caller obtains a read-only document from its provider. The launcher
// matches the action to the selected image without interpreting any paths.
read_document_command :: proc "contextless" (launcher, output, document: int, app: string) -> Command {
	return launch_command(launcher, []Grant{{protocol.OUTPUT, output}, {protocol.READ_DOCUMENT, document}}, app)
}

read_document :: proc "contextless" () -> int {
	return handle(protocol.READ_DOCUMENT)
}
