#+build !freestanding
package kernel

import "core:testing"
import "os:abi"

@(test)
completion_independent_of_wait_order :: proc(t: ^testing.T) {
	p: Peer
	peers := [2]Task{setup_peer(&p)^, {}}
	owner, child := &peers[0], &peers[1]
	request := abi.Message{op=123, length=1}
	request.bytes[0] = 42
	message(owner)^ = request
	results := []abi.Completion{
		{kind=.Exited, exit_code=-6},
		{kind=.Terminated},
		{kind=.Exited, exit_code=abi.DENIED},
		{kind=.Exited, exit_code=min(int)},
		{kind=.Exited, exit_code=max(int)},
		{kind=.Faulted, fault={vector=abi.PAGE_FAULT, error_code=7, instruction_pointer=0x40001111, address=abi.STARTUP}},
	}
	for expected in results {
		for first in ([2]bool{true, false}) {
			child.state = .Ready
			owner.caps[3] = Cap{kind=.Wait, target=child}
			handle := u64(handle_at(owner, 3))
			if first {
				notify_exit(child, expected, peers[:])
				testing.expect(t, child.state == .Exited && child.completion == expected)
				testing.expect_value(t, wait_any(owner, 1<<3, 0), 0)
				testing.expect_value(t, wait_result(owner).ready, 1<<3)
				testing.expect_value(t, wait_child(owner, handle), 0)
			} else {
				owner.frame.rax = abi.SYS_WAIT
				testing.expect_value(t, wait_child(owner, handle), 0)
				testing.expect(t, owner.state == .Waiting)
				notify_exit(child, expected, peers[:])
				testing.expect(t, owner.state == .Ready && owner.frame.rax == 0)
			}
			testing.expect(t, child.state == .Free && completion_slot(owner)^ == expected)
			testing.expect_value(t, wait_child(owner, handle), abi.DENIED)
			testing.expect(t, completion_slot(owner)^ == abi.Completion{} && message(owner)^ == request)
		}
	}
}
