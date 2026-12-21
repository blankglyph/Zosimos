#+build !freestanding
package compositor

import "core:testing"
import "os:abi"
import "os:protocol"

expect_job :: proc(t: ^testing.T, stack: ^Job_Stack, method: u64, action: protocol.Foreground_Request, expected: u64, status := 0) {
	before := stack^
	op, rc := stage_job(stack, method, action)
	testing.expect_value(t, op, expected)
	testing.expect_value(t, rc, status)
	if status != 0 { testing.expect(t, before == stack^) }
}

activate_job :: proc(t: ^testing.T, stack: ^Job_Stack, method: u64, action: protocol.Foreground_Request = .Begin) {
	expect_job(t, stack, method, action, protocol.READ)
	job := &stack.jobs[stack.count-1]
	testing.expect(t, job.phase == .Await_Line && !reading(stack))
	expect_job(t, stack, method, .Line, protocol.LINE_EDIT)
	testing.expect(t, job.phase == .Await_Read && !reading(stack))
	// The production session commits this only on the first valid READ.
	job.phase = .Reading
	testing.expect(t, reading(stack))
}

@(test)
nested_jobs_resume_only_their_own_context :: proc(t: ^testing.T) {
	stack := Job_Stack{count=1}
	root :: protocol.FOREGROUND
	workspace :: root+1
	editor :: root+2
	activate_job(t, &stack, root)
	shell := stack
	expect_job(t, &stack, root, .Workspace, workspace)
	testing.expect(t, !reading(&stack) && stack.jobs[0].phase == .Suspended &&
	                  stack.jobs[1].role == .Workspace && stack.jobs[1].phase == .Inactive)
	activate_job(t, &stack, workspace)
	parent := stack
	expect_job(t, &stack, workspace, .Editor, editor)
	expect_job(t, &stack, editor, .Begin, protocol.READ)
	for op in ([]u64{root, workspace}) {
		for action in ([]protocol.Foreground_Request{.Begin, .Line, .Clear, .Workspace, .Editor}) {
			expect_job(t, &stack, op, action, 0, abi.DENIED)
		}
	}
	expect_job(t, &stack, editor, .Line, protocol.LINE_EDIT)
	testing.expect(t, stack.jobs[2].role == .Editor && stack.jobs[2].phase == .Await_Read)
	stack.jobs[2].phase = .Reading
	expect_job(t, &stack, workspace, .Rotate, 0, abi.DENIED)
	activate_job(t, &stack, editor, .Rotate)
	activate_job(t, &stack, editor, .Rotate)
	for action in protocol.Foreground_Request {
		if action == .Rotate { continue }
		expect_job(t, &stack, editor, action, 0, abi.DENIED)
	}
	activate_job(t, &stack, workspace, .Resume)
	testing.expect(t, stack == parent)
	expect_job(t, &stack, workspace, .Rotate, 0, abi.DENIED)
	expect_job(t, &stack, workspace, .Clear, protocol.TERMINAL_CLEAR)
	activate_job(t, &stack, root, .Resume)
	testing.expect(t, stack == shell)
	expect_job(t, &stack, workspace, .Begin, 0, abi.DENIED)
}

@(test)
bounded_job_stack_and_recovery_from_partial_transfer :: proc(t: ^testing.T) {
	stack := Job_Stack{count=1}
	root :: protocol.FOREGROUND
	activate_job(t, &stack, root)
	start := stack
	for i in 1..<len(stack.jobs) {
		method := root + u64(i)
		expect_job(t, &stack, method-1, .Workspace, method)
		activate_job(t, &stack, method)
	}
	top := root + u64(stack.count-1)
	expect_job(t, &stack, top, .Editor, 0, abi.NO_SPACE)
	expect_job(t, &stack, top+1, .Begin, 0, abi.DENIED)
	expect_job(t, &stack, root-1, .Begin, 0, abi.DENIED)
	testing.expect(t, reading(&stack))
	activate_job(t, &stack, root, .Recover)
	testing.expect(t, stack == start)
	expect_job(t, &stack, root, .Editor, root+1)
	expect_job(t, &stack, root+1, .Begin, protocol.READ)
	expect_job(t, &stack, root+1, .Clear, 0, abi.DENIED)
	activate_job(t, &stack, root, .Resume)
	testing.expect(t, stack == start)
}

@(test)
only_the_launching_shell_tracks_a_command :: proc(t: ^testing.T) {
	stack := Job_Stack{count=1}
	root :: protocol.FOREGROUND
	testing.expect(t, !can_track(&stack, root))
	activate_job(t, &stack, root)
	testing.expect(t, can_track(&stack, root))
	activate_job(t, &stack, root, .Restart)
	expect_job(t, &stack, root, .Workspace, root+1)
	activate_job(t, &stack, root+1)
	testing.expect(t, !can_track(&stack, root) && can_track(&stack, root+1))
	expect_job(t, &stack, root+1, .Editor, root+2)
	testing.expect(t, !can_track(&stack, root+1))
	activate_job(t, &stack, root+2)
	testing.expect(t, !can_track(&stack, root) && !can_track(&stack, root+1) && !can_track(&stack, root+2))
}
