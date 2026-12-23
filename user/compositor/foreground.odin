#+build freestanding
package compositor

import "os:abi"
import rt "os:native"
import "os:protocol"
import term "os:terminal"

// The boot grid has one terminal per session process. Method revocation
// therefore reaches exactly this terminal's old reader and editor trees.
Foreground :: struct {
	owner, target, cancel: int,
	cancel_method, command: u64,
	stack: Job_Stack,
	draft: ^Draft_Store,
	recover: bool,
}

set_target :: proc "contextless" (s: ^Session, action: protocol.Input_Target) -> int {
	if s.keys <= 0 || s.status <= 0 { return abi.CLOSED }
	packet := [2]u8{protocol.INPUT_TARGET_VERSION, u8(action)}
	return rt.request(s.job.target, s.route.target, string(packet[:]))
}

disarm :: proc "contextless" (s: ^Session) {
	if s.job.command == 0 { return }
	s.job.command = 0
	require(rt.revoke(protocol.DISARM) == 0)
}

retire_input :: proc "contextless" (s: ^Session) -> int {
	suspend_input(s)
	// A new line grant must never be able to replace the old suffix.
	edit_status, changed := term.finish_edit(&s.doc)
	if changed { require(rt.set_ready(SCREEN_READ, true) == 0) }
	// Revoke queued callers as well as all delegated copies. No other
	// request is accepted until this single-threaded handoff completes.
	require(rt.revoke(protocol.READ) == 0)
	require(rt.revoke(protocol.LINE_EDIT) == 0)
	require(rt.revoke(protocol.TERMINAL_CLEAR) == 0)
	rc := set_target(s, .Pause)
	if rc == abi.CLOSED { unbind_keys(s) }
	else if rc != 0 { return rc }
	return edit_status
}

// A failed workspace can leave a live editor or another workspace.
// Invalidate every controller down to the returning shell, even copies
// delegated outside the waiting process tree.
retire_jobs :: proc "contextless" (s: ^Session, keep: int) -> int {
	stack := &s.job.stack
	rc := retire_input(s)
	// Even if pausing the device or issuing the replacement fails,
	// descendants must never be able to reactivate themselves.
	require(rt.revoke(protocol.DRAFT_ADMIN) == 0)
	if stack.count > keep && stack.jobs[stack.count-1].role == .Editor {
		require(rt.revoke(protocol.DRAFT_EDIT) == 0)
	}
	retire_draft(s.job.draft, keep)
	for i in keep..<stack.count {
		require(rt.revoke(protocol.FOREGROUND + u64(i)) == 0)
		stack.jobs[i] = {}
	}
	stack.count = keep
	pending := s.job.draft.owner != 0 || keep > 0 && stack.jobs[keep-1].role == .Editor
	require(rt.set_ready(protocol.DRAFT_PENDING, pending) == 0)
	if keep > 0 { stack.jobs[keep-1].phase = .Inactive }
	return rc
}

shell_lost :: proc "contextless" (s: ^Session) {
	s.prompt_announced = false
	rt.close(s.job.owner)
	s.job.owner = 0
	s.job.recover = true
	disarm(s)
	retire_jobs(s, 0)
}

// A shell can die after the wait snapshot, including while a new binding
// request is already queued. Check again before honoring interactive work.
check_shell :: proc "contextless" (s: ^Session) {
	if s.job.owner == 0 { return }
	events, rc := rt.wait_events([]int{s.job.owner}, 0)
	if rc != 0 || rt.is_closed(&events, s.job.owner) { shell_lost(s) }
}

foreground_request :: proc "contextless" (s: ^Session, m: ^abi.Message, offers: int) -> int {
	if m.length == 0 || m.bytes[0] != protocol.FOREGROUND_VERSION { return abi.INVALID }
	if m.op == protocol.SHELL_START {
		if m.length != 1 || offers != 1 { return abi.INVALID }
		if s.job.owner != 0 { return abi.BUSY }
		owner := rt.accept_endpoint(protocol.SHELL_LIFETIME, abi.REPLY_VALUE)
		if owner < 0 { return owner }
		control := rt.mint_endpoint(protocol.FOREGROUND, true)
		if control < 0 { rt.close(owner); return control }
		s.job.owner = owner
		s.job.stack = Job_Stack{count=1}
		return control
	}
	if s.job.owner <= 0 { return abi.CLOSED }
	if offers != 0 || m.length < 2 || m.bytes[1] > u8(protocol.Foreground_Request.Restore) {
		return abi.INVALID
	}
	action := protocol.Foreground_Request(m.bytes[1])
	if action == .Track {
		if m.length != 10 { return abi.INVALID }
		if !can_track(&s.job.stack, m.op) { return abi.DENIED }
		if s.job.command != 0 { return abi.BUSY }
		id: u64
		copy((cast(^[8]u8)&id)[:], m.bytes[2:10])
		if id == 0 { return abi.INVALID }
		// Consume old status before binding the new ID. A late request
		// to init can only name this launch, never its successor.
		if s.status > 0 { sync_input(s) }
		h := rt.mint_endpoint(protocol.DISARM)
		if h > 0 { s.job.command = id }
		return h
	}
	if m.length != 2 { return abi.INVALID }
	next := s.job.stack
	if action == .Draft || action == .Draft_Admin {
		if next.count == 0 || m.op != protocol.FOREGROUND+u64(next.count-1) { return abi.DENIED }
		if action == .Draft_Admin { return rt.mint_endpoint(protocol.DRAFT_ADMIN) }
		if next.jobs[next.count-1].role != .Editor { return abi.DENIED }
		return rt.mint_endpoint(protocol.DRAFT_EDIT)
	}
	if action == .Restore {
		if !can_track(&next, m.op) || draft_access(s.job.draft, next.count) != 0 { return abi.DENIED }
		action = .Editor
	} else if action == .Editor && s.job.draft.owner != 0 { return protocol.DRAFT_BLOCKED }
	op, status := stage_job(&next, m.op, action)
	if status != 0 { return status }
	// The caller's reply slot is already reserved. Stop delivery before
	// issuing a child controller or restoring any suspended ancestor.
	if action == .Recover { s.job.recover = true }
	if next.count != s.job.stack.count || action == .Restart || action == .Rotate || action == .Begin && next.count == 1 {
		// The same command remains cancellable while its editor is
		// starting, before the first application READ activates text.
		if action != .Editor && action != .Rotate { disarm(s) }
		if rc := retire_jobs(s, min(next.count, s.job.stack.count)); rc != 0 { return rc }
	}
	h := rt.mint_endpoint(op, protocol.is_foreground(op))
	if h < 0 { return h }
	// Cover the interval between launch and retirement, even if init
	// has already observed the child's death before the shell resumes.
	if action == .Editor { require(rt.set_ready(protocol.DRAFT_PENDING, true) == 0) }
	s.job.stack = next
	return h
}

start_reader :: proc "contextless" (s: ^Session) -> int {
	if s.job.stack.count == 0 { return abi.DENIED }
	job := &s.job.stack.jobs[s.job.stack.count-1]
	if job.phase != .Await_Read { return abi.DENIED }
	if rc := refresh_reader(s, .Recover if s.job.recover else .Start); rc != 0 { return rc }
	job.phase, s.job.recover = .Reading, false
	return 0
}

// A continuing editor keeps its grants, tracked command and visible line.
refresh_reader :: proc "contextless" (s: ^Session, action: protocol.Input_Target) -> int {
	suspend_input(s)
	// A first read during replacement still belongs to this job. It
	// blocks on the existing READ grant until a fresh status permits it.
	rc := set_target(s, action)
	if rc == abi.CLOSED { unbind_keys(s) }
	else if rc != 0 { return rc }
	else { sync_input(s) }
	return 0
}
