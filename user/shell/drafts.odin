package shell

import "os:abi"
import rt "os:native"
import "os:protocol"

#assert(size_of(Save_Receipt) <= protocol.DRAFT_CHUNK)

draft_admin :: proc "contextless" (control: int, action: protocol.Draft_Action, receipt: ^Save_Receipt = nil) -> int {
	if control <= 0 { return abi.NOT_FOUND }
	grant := rt.foreground_grant(control, .Draft_Admin)
	if grant <= 0 { return grant }
	defer rt.close(grant)
	data: []u8
	if action == .Proof { data = (cast(^[size_of(Save_Receipt)]u8)receipt)[:] }
	protocol.draft_packet(rt.message(), protocol.DRAFT_ADMIN, {action=action}, data)
	return rt.invoke(abi.SYS_CALL, grant, 0, abi.REPLY_VALUE)
}

DRAFT_NOTICE :: "Draft kept. Type edit or edit discard draft\r\n"
ORPHAN_NOTICE :: "Workspace lost. Type edit discard draft.\r\n"

draft_notice :: proc "contextless" () -> bool {
	switch draft_admin(foreground, .Query) {
	case 0: print(DRAFT_NOTICE)
	case protocol.DRAFT_ORPHAN: print(ORPHAN_NOTICE)
	case abi.NOT_FOUND, abi.DENIED: return false
	case: print("Cannot check draft. Try again.\r\n")
	}
	return true
}

draft_command :: proc "contextless" (discard: bool) {
	rc := draft_admin(foreground, .Drop if discard else .Query)
	switch rc {
	case abi.NOT_FOUND, abi.DENIED: print("No draft here. Use edit path.\r\n"); return
	case protocol.DRAFT_ORPHAN: print(ORPHAN_NOTICE); return
	case 0:
	case: print("Draft unavailable. Try again.\r\n"); return
	}
	if discard { print("Draft discarded.\r\n"); return }
	h, data, ok := protocol.draft_body(rt.message())
	prior: Save_Receipt
	check := len(data) != 0
	if !ok || h.action != .Query || check && len(data) != size_of(prior) {
		print("Draft unavailable. Try again.\r\n")
		return
	}
	if check { copy((cast(^[size_of(prior)]u8)&prior)[:], data) }
	if status := begin_operation("edit"); status < 0 { print(launch_message(status, .Editor)); return }
	finish_preparation(run_editor("draft", {}, prior, check))
}

// Recovery deliberately supplies no document or creation grant. The same
// picker still authorizes exactly one fresh destination at a time.
run_editor :: proc "contextless" (source: string, doc: rt.Grant, prior: Save_Receipt = {}, check := false) -> int {
	picker := rt.mint_endpoint(protocol.SAVE_AS_METHOD, true)
	if picker < 0 {
		if doc.handle > 0 { rt.close(doc.handle) }
		return picker
	}
	grants := [3]rt.Grant{{protocol.OUTPUT, rt.handle(protocol.OUTPUT)}, {protocol.SAVE_AS, picker}, doc}
	control: int
	n := 3 if doc.handle > 0 else 2
	mode := "edit" if doc.handle > 0 else "recover"
	command := launch_interactive(.Editor, grants[:n], "files", &control, mode, "check" if check else "")
	rt.close(picker)
	if command.child > 0 { serve_picker(command.child, control, source, doc.handle, prior, check) }
	else if doc.handle > 0 { rt.close(doc.handle) }
	if rt.revoke(protocol.SAVE_AS_METHOD) != 0 { rt.exit(1) }
	if control > 0 { rt.close(control) }
	finish_command(command, .Editor)
	return 0
}
