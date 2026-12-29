package shell

import "os:abi"
import "os:protocol"
import rt "os:native"
import fs "os:storage"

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
plan_build :: proc "contextless" (child, guard: int, c: ^fs.Candidate) -> (int, fs.Header) {
	stage := install_session(guard, .Prepare_Install, string(c.command[:c.length]))
	if stage <= 0 { return stage, {} }
	transfer := false
	defer { if !transfer { rt.close(stage) } }
	plan, data, rc := fs.rpc(stage, {action=.Plan}, fs.candidate_bytes(c), guard=guard)
	if rc != 0 { return rc, {} }
	if !fs.valid_plan(plan) { return abi.INVALID, {} }
	if plan.revision != plan.offset && (plan.id != 0 || protocol.window_request(c.requested)) {
		old: fs.Registration
		if plan.id == 0 {
			if data != "" { return abi.INVALID, {} }
		} else if !fs.decode_registration(data, &old) || old.volume != plan.volume || old.id != plan.id ||
		   old.revision != plan.revision || old.build.app_id != c.app_id || old.build == c^ {
			return abi.INVALID, {}
		}
		if status := confirm_update(child, stage, &old, c); status != 0 { return status, {} }
		approval := plan
		approval.action = .Approve
		result, extra, status := fs.rpc(stage, approval, fs.candidate_bytes(c), guard=guard)
		if status != 0 { return status, {} }
		if result != approval || extra != "" { return abi.INVALID, {} }
	} else if data != "" { return abi.INVALID, {} }
	transfer = true
	return stage, plan
}

install_request :: proc "contextless" (child: int, m: ^abi.Message, offers: int, planned: ^bool) -> (int, fs.Header) {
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
	return plan_build(child, guard, &c)
}

serve_install :: proc "contextless" (child: int) {
	planned := false
	for {
		events, rc := rt.wait_events([]int{abi.SELF, child})
		if rc != 0 || rt.is_ready(&events, child) || rt.is_closed(&events, child) { return }
		m, offers := rt.receive_offers(poll=true)
		if m == nil { continue }
		handle, h := install_request(child, m, offers, &planned)
		m^ = {}
		if handle < 0 { rt.reply(handle); continue }
		fs.encode(m, h)
		if status := rt.try_reply(0, handle); status != 0 {
			rt.close(handle)
			if status != abi.ABANDONED { rt.reply(status) }
		}
	}
}
