package compositor

import "os:abi"
import "os:protocol"

// The MVP runs synchronous nested commands. A suspended shell keeps
// its controller. Only the youngest job may own an input activation.
Job_Phase :: enum u8 { Inactive, Await_Line, Await_Read, Reading, Suspended }
Job_Context :: struct {
	role: enum u8 { Shell, Workspace, Editor },
	phase: Job_Phase,
}

Job_Stack :: struct {
	jobs: [protocol.MAX_JOBS]Job_Context,
	count: int,
}

reading :: proc "contextless" (stack: ^Job_Stack) -> bool {
	return stack.count > 0 && stack.jobs[stack.count-1].phase == .Reading
}

// Bind before any storage request or editor handoff. Suspended
// ancestors and newly activated editors cannot replace the binding.
can_track :: proc "contextless" (stack: ^Job_Stack, method: u64) -> bool {
	if !protocol.is_foreground(method) { return false }
	i := int(method - protocol.FOREGROUND)
	return i+1 == stack.count && stack.jobs[i].role != .Editor && stack.jobs[i].phase == .Reading
}

// Stage on a private copy. The kernel checked the method against the
// caller's endpoint. No job identity comes from the request payload.
stage_job :: proc "contextless" (stack: ^Job_Stack, method: u64, action: protocol.Foreground_Request) -> (op: u64, status: int) {
	if !protocol.is_foreground(method) { return 0, abi.DENIED }
	slot := int(method - protocol.FOREGROUND)
	if slot >= stack.count { return 0, abi.DENIED }
	job := &stack.jobs[slot]
	if slot != stack.count-1 && action != .Resume && action != .Recover { return 0, abi.DENIED }
	switch action {
	case .Resume, .Recover:
		if job.phase != .Suspended { return 0, abi.DENIED }
		for &child in stack.jobs[slot+1:stack.count] { child = {} }
		stack.count = slot+1
		job.phase = .Await_Line
		return protocol.READ, 0
	case .Draft, .Draft_Admin, .Restore: return 0, abi.DENIED // Checked against the session's draft.
	case .Track:
		return 0, abi.DENIED // Separate cancellation binding, no stack change.
	case .Rotate:
		// The launching shell retains this controller. A picker can take
		// and return the keyboard without replacing the tracked command.
		if job.role != .Editor || job.phase != .Reading { return 0, abi.DENIED }
		job.phase = .Await_Line
		return protocol.READ, 0
	case .Begin, .Restart:
		if action == .Begin {
			if job.phase != .Inactive { return 0, abi.DENIED }
		} else if job.phase != .Reading || job.role == .Editor { return 0, abi.DENIED }
		job.phase = .Await_Line
		return protocol.READ, 0
	case .Line:
		if job.phase != .Await_Line { return 0, abi.DENIED }
		job.phase = .Await_Read
		return protocol.LINE_EDIT, 0
	case .Workspace, .Editor, .Clear:
		if job.phase != .Reading || job.role == .Editor { return 0, abi.DENIED }
		if action == .Clear { return protocol.TERMINAL_CLEAR, 0 }
		if stack.count == len(stack.jobs) { return 0, abi.NO_SPACE }
		job.phase = .Suspended
		stack.jobs[stack.count] = Job_Context{role=.Editor if action == .Editor else .Workspace}
		stack.count += 1
		return method+1, 0
	}
	return 0, abi.INVALID
}
