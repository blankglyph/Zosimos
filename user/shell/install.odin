package shell

import "os:abi"
import "os:protocol"
import rt "os:native"
import fs "os:storage"

Restore :: struct {
	old: fs.Registration,
	running: u64,
}

restore_previous :: proc "contextless" (manager: int, id: u64, key: string) -> int {
	rt.message()^ = {op=fs.INSTALL_RESOLVE}
	root := rt.invoke(abi.SYS_CALL, manager, 0, abi.REPLY_HANDLE)
	if root <= 0 { return root }
	_, _, doc := fs.rpc(root, {action=.Select_Previous, id=id}, key, handle=true, guard=root)
	if doc <= 0 {
		rt.close(root)
		if doc == abi.NOT_FOUND { print("Not installed. Check apps.\r\n"); return 0 }
		return doc
	}
	h, data, ok := fs.decode(rt.message())
	restore: Restore
	old := &restore.old
	valid := ok && h == (fs.Header{version=fs.VERSION, action=.Select_Previous, offset=h.offset}) &&
	         h.offset <= 3 && fs.decode_registration(data, old) && old.rollback != 0 &&
	         (old.id == id if id != 0 else string(old.build.command[:old.build.length]) == key)
	rt.close(root)
	if !valid { rt.close(doc); return abi.INVALID }
	restore.running = h.offset
	return install_document(doc, &restore)
}

// Only the worker receives the read lease. The shell owns the proposal
// and approval reader until a particular plan has passed review.
install_document :: proc "contextless" (doc: int, restore: ^Restore = nil) -> int {
	review := rt.mint_endpoint(fs.INSTALL_REVIEW, true)
	if review < 0 { rt.close(doc); return review }
	grants := [3]rt.Grant{{protocol.OUTPUT, rt.handle(protocol.OUTPUT)}, {"object", doc}, {fs.REVIEW_ACCESS, review}}
	command := rt.launch_command(execution(), grants[:], "appstage")
	rt.close(doc)
	rt.close(review)
	if command.child > 0 { serve_install(command.child, restore) }
	if rt.revoke(fs.INSTALL_REVIEW) != 0 { rt.exit(1) }
	finish_command(command, .Program)
	return 0
}

// Resolve through init so protected boot commands are checked before
// asking for confirmation. The installer never receives this route.
install_session :: proc "contextless" (guard: int, action: fs.Action, selector := "") -> int {
	m := rt.message()
	m^ = {op=fs.INSTALL_RESOLVE, length=u64(len(selector))}
	copy(m.bytes[:], transmute([]u8)selector)
	root := rt.invoke(abi.SYS_CALL, rt.handle(fs.INSTALL_ACCESS), 0, abi.REPLY_HANDLE)
	if root <= 0 { return root }
	defer rt.close(root)
	return fs.open(root, action, guard=guard)
}

// First window publication and every changed installation need approval.
// The proposal is immutable across IPC, which reuses the message page.
plan_build :: proc "contextless" (child, guard: int, c: ^fs.Candidate, restore: ^Restore) -> (int, fs.Header) {
	if restore != nil && (restore.old.build.app_id != c.app_id || restore.old.previous != c.digest) {
		return fs.CORRUPT, {}
	}
	stage := install_session(guard, .Prepare_Install, string(c.command[:c.length]))
	if stage <= 0 { return stage, {} }
	transfer := false
	defer { if !transfer { rt.close(stage) } }
	plan, data, rc := fs.rpc(stage, {action=.Plan}, fs.candidate_bytes(c), guard=guard)
	if rc != 0 { return rc, {} }
	if !fs.valid_plan(plan) { return abi.INVALID, {} }
	// A concurrent remove, reinstall or restore must not turn the request
	// into a new install or a no-op, even when the package bytes match.
	if restore != nil && (plan.volume != restore.old.volume || plan.id != restore.old.id ||
	   plan.revision != restore.old.revision || plan.offset == plan.revision) { return fs.CONFLICT, {} }
	if plan.revision != plan.offset && (plan.id != 0 || protocol.window_request(c.requested)) {
		old: fs.Registration
		if plan.id == 0 {
			if data != "" { return abi.INVALID, {} }
		} else if !fs.decode_registration(data, &old) || old.volume != plan.volume || old.id != plan.id ||
		   old.revision != plan.revision || old.build.app_id != c.app_id || old.build == c^ {
			return abi.INVALID, {}
		}
		if restore != nil && old != restore.old { return fs.CONFLICT, {} }
		if status := confirm_update(child, stage, &old, c, restore); status != 0 { return status, {} }
		approval := plan
		approval.action = .Approve
		result, extra, status := fs.rpc(stage, approval, fs.candidate_bytes(c), guard=guard)
		if status != 0 { return status, {} }
		if result != approval || extra != "" { return abi.INVALID, {} }
	} else if data != "" { return abi.INVALID, {} }
	transfer = true
	return stage, plan
}

install_request :: proc "contextless" (child: int, m: ^abi.Message, offers: int, planned: ^bool, restore: ^Restore) -> (int, fs.Header) {
	h, body, ok := fs.decode(m)
	if m.op != fs.INSTALL_REVIEW || offers != 1 || !ok ||
	   h != (fs.Header{version=fs.VERSION, action=h.action}) { return abi.INVALID, {} }
	guard := rt.accept_endpoint(fs.INSTALL_LIFETIME, abi.REPLY_VALUE)
	if guard < 0 { return guard, {} }
	defer rt.close(guard)
	if planned^ {
		// The provider may have restarted after registering this build.
		if h.action != .Inventory || body != "" { return abi.DENIED, {} }
		return install_session(guard, .Inventory), h
	}
	if h.action != .Plan || len(body) != size_of(fs.Candidate) { return abi.DENIED, {} }
	c: fs.Candidate
	copy((cast(^[size_of(c)]u8)&c)[:], transmute([]u8)body)
	if !fs.valid_candidate(&c) || c.native_abi != abi.VERSION { return abi.INVALID, {} }
	planned^ = true
	return plan_build(child, guard, &c, restore)
}

serve_install :: proc "contextless" (child: int, restore: ^Restore) {
	planned := false
	for {
		events, rc := rt.wait_events([]int{abi.SELF, child})
		if rc != 0 || rt.is_ready(&events, child) || rt.is_closed(&events, child) { return }
		m, offers := rt.receive_offers(poll=true)
		if m == nil { continue }
		handle, h := install_request(child, m, offers, &planned, restore)
		m^ = {}
		if handle < 0 { rt.reply(handle); continue }
		if h.action == .Plan && restore != nil { fs.encode(m, h, fs.registration_bytes(&restore.old)) }
		else { fs.encode(m, h) }
		if status := rt.try_reply(0, handle); status != 0 {
			rt.close(handle)
			if status != abi.ABANDONED { rt.reply(status) }
		}
	}
}
