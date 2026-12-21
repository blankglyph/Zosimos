#+build !freestanding
package compositor

import "core:testing"
import "os:abi"

@(test)
hit_test_uses_published_stacking_order :: proc(t: ^testing.T) {
	stack := []Surface{
		{area={5,5,10,10},visible=true},
		{area={10,10,10,10},visible=true},
		{area={10,10,1,1}},
	}
	testing.expect(t, hit_test(stack, 4, 5) == 0 && hit_test(stack, 5, 5) == 1)
	testing.expect(t, hit_test(stack, 10, 10) == 2)
	testing.expect(t, hit_test(stack, 19, 19) == 2 && hit_test(stack, 20, 19) == 0)
	testing.expect(t, hit_test(stack, max(u32), 0) == 0)
	stack[1].visible = false
	testing.expect(t, hit_test(stack, 10, 10) == 1)
	k: Keyboard
	testing.expect(t, !change_focus(&k, stack, 2) && !change_focus(&k, stack, 4))
	testing.expect(t, k.target == 0 && enqueue_key(&k, 0, {.Press,1}) == abi.DENIED)
}

@(test)
focus_change_cancels_held_and_queued_input :: proc(t: ^testing.T) {
	stack := []Surface{{visible=true},{visible=true}}
	k: Keyboard
	testing.expect(t, change_focus(&k, stack, 1))
	first := k.revision
	testing.expect(t, enqueue_key(&k, first, {.Press,7}) == 0)
	_, blocked := take_key(&k, 2)
	testing.expect(t, blocked == abi.WOULD_BLOCK)
	press, ok := take_key(&k, 1)
	testing.expect(t, ok == 0 && press == {.Press,7})
	testing.expect(t, enqueue_key(&k, first, {.Repeat,7}) == 0)
	testing.expect(t, change_focus(&k, stack, 2))
	testing.expect(t, !input_ready(&k, 2) && input_ready(&k, 1))
	testing.expect(t, enqueue_key(&k, first, {.Press,8}) == abi.DENIED)
	testing.expect(t, enqueue_key(&k, k.revision, {.Release,7}) == abi.INVALID)
	testing.expect(t, change_focus(&k, stack, 1))
	testing.expect(t, enqueue_key(&k, first, {.Press,7}) == abi.DENIED)
	testing.expect(t, enqueue_key(&k, k.revision, {.Repeat,7}) == abi.INVALID)
	testing.expect(t, enqueue_key(&k, k.revision, {.Press,8}) == 0)
	cancel, _ := take_key(&k, 1)
	new_key, _ := take_key(&k, 1)
	testing.expect(t, cancel == {kind=.Cancel} && new_key == {.Press,8})
	testing.expect(t, !input_ready(&k, 1) && !input_ready(&k, 0))
	testing.expect(t, change_focus(&k, stack, 0))
	testing.expect(t, enqueue_key(&k, k.revision, {.Press,8}) == abi.DENIED)
}

@(test)
keyboard_backpressure_keeps_key_state_consistent :: proc(t: ^testing.T) {
	stack := []Surface{{visible=true}}
	k: Keyboard
	testing.expect(t, change_focus(&k, stack, 1))
	rev := k.revision
	testing.expect(t, enqueue_key(&k, rev, {.Cancel,4}) == abi.INVALID)
	testing.expect(t, enqueue_key(&k, rev, {.Press,4}) == 0)
	testing.expect(t, enqueue_key(&k, rev, {.Press,4}) == abi.INVALID)
	for _ in 1..<len(k.events) { testing.expect(t, enqueue_key(&k, rev, {.Repeat,4}) == 0) }
	testing.expect(t, enqueue_key(&k, rev, {.Release,4}) == abi.WOULD_BLOCK && k.held[4])
	take_key(&k, 1)
	testing.expect(t, enqueue_key(&k, rev, {.Release,4}) == 0 && !k.held[4])
	for _ in 1..<len(k.events) {
		event, status := take_key(&k, 1)
		testing.expect(t, status == 0 && event == {.Repeat,4})
	}
	last, _ := take_key(&k, 1)
	testing.expect(t, last == {.Release,4} && !input_ready(&k, 1))
	k.revision = max(u64)
	testing.expect(t, !change_focus(&k, stack, 0) && k.target == 0)
	testing.expect(t, !change_focus(&k, stack, 1) && k.revision == max(u64))
}
