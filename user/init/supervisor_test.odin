#+build !freestanding
package init

import "core:testing"
import "os:abi"
import "os:protocol"

@(test)
retry_deadlines_are_independent :: proc(t: ^testing.T) {
	first, second := Retry{attempts=1}, Retry{attempts=2}
	defer_retry(&first, 100)
	after_receive(&first, 101)
	defer_retry(&second, 200)
	for i in 1..=7 {
		after_receive(&first, 200+i)
		after_receive(&second, 200+i)
	}
	testing.expect(t, retry_ready(first, 207))
	testing.expect(t, !retry_ready(second, 207))
	// Traffic arriving at expiry cannot move a due retry back.
	after_receive(&second, 207+RETRY_IDLE_NS)
	testing.expect(t, retry_ready(second, 207+RETRY_IDLE_NS))
}

@(test)
active_and_exhausted_roles_cannot_start_twice :: proc(t: ^testing.T) {
	testing.expect(t, retry_ready({}, 0))
	testing.expect(t, !retry_ready({attempts=1, wait=17}, max(int)))
	testing.expect(t, !retry_ready({attempts=SHELL_RESTARTS+1}, max(int)))
	testing.expect(t, !retry_ready({attempts=DESKTOP_RESTARTS+1}, max(int)))
}

@(test)
only_the_exact_pending_instance_can_be_replaced :: proc(t: ^testing.T) {
	testing.expect_value(t, replacement_status({}, 0, true), 0)
	testing.expect_value(t, replacement_status({}, 0, false), abi.DENIED)
	service := Monitor{instance=2}
	testing.expect_value(t, replacement_status(service, 2, true), abi.DENIED)
	service.pending.instance = 2
	for scene in ([2]bool{false, true}) {
		testing.expect_value(t, replacement_status(service, 1, scene), abi.DENIED)
		testing.expect_value(t, replacement_status(service, 3, scene), abi.DENIED)
		testing.expect_value(t, replacement_status(service, 2, scene), 0)
	}
	service.wait = 17
	testing.expect_value(t, replacement_status(service, 2, true), abi.BUSY)
	service.wait = 0
	service.instance, service.pending.instance = SERVICE_RESTARTS+1, SERVICE_RESTARTS+1
	service.failures = SERVICE_RESTARTS+1
	testing.expect_value(t, replacement_status(service, service.instance, false), abi.NO_SPACE)
}

@(test)
only_a_fitting_ticketed_command_uses_its_terminal_reservation :: proc(t: ^testing.T) {
	elf := abi.Image{count=2}
	elf.segments[0].memory_size = abi.PAGE+1
	elf.segments[1].memory_size = 6*abi.PAGE
	pages := launch_frames(&elf, .App, 0)
	testing.expect_value(t, pages, int(abi.LAUNCH_FRAMES+8))
	for i in 0..<protocol.GRID_WINDOWS {
		route := protocol.EXECUTE_FIRST+u64(i)
		testing.expect_value(t, command_reservation(route, pages), int(COMMAND_KEY+i))
		testing.expect_value(t, command_reservation(route, pages-1), int(COMMAND_KEY+i))
		testing.expect_value(t, command_reservation(route, pages+1), 0)
	}
	for op in ([]u64{protocol.LAUNCH, protocol.WINDOW_LAUNCH, protocol.COMMAND_FIRST,
	                 protocol.EXECUTE_FIRST+protocol.GRID_WINDOWS}) {
		testing.expect_value(t, command_reservation(op, pages), 0)
	}
}

@(test)
shell_retry_consumes_only_the_current_stopped_instance :: proc(t: ^testing.T) {
	r := Retry{attempts=SHELL_RESTARTS+1, manual=true}
	id := u64(r.attempts)
	testing.expect_value(t, shell_offer(r, 0), id)
	for stale in ([3]u64{0, id-1, id+1}) {
		testing.expect_value(t, accept_shell_retry(&r, 0, stale), abi.DENIED)
	}
	testing.expect_value(t, accept_shell_retry(&r, 1, id), abi.DENIED)
	testing.expect(t, !retry_ready(r, max(int)))
	testing.expect_value(t, accept_shell_retry(&r, 0, id), 0)
	testing.expect_value(t, accept_shell_retry(&r, 0, id), abi.DENIED)
	testing.expect(t, retry_ready(r, 1))
	testing.expect_value(t, r.attempts, int(SHELL_RESTARTS+1))
	r = {attempts=r.attempts+1, manual=true}
	testing.expect_value(t, accept_shell_retry(&r, 0, id), abi.DENIED)
	testing.expect_value(t, accept_shell_retry(&r, 0, id+1), 0)
}

@(test)
no_shell_retry_without_a_safe_stop :: proc(t: ^testing.T) {
	for r in ([]Retry{
		{attempts=SHELL_RESTARTS, manual=true},
		{attempts=SHELL_RESTARTS+1}, // no wait after START does not prove exit
		{attempts=SHELL_RESTARTS+1, manual=true, wait=10},
		{attempts=SHELL_RESTARTS+1, manual=true, due=20},
		{attempts=max(int), manual=true},
	}) {
		testing.expect_value(t, shell_offer(r, 0), u64(0))
	}
}

@(test)
emergency_rebuild_keeps_service_budgets_separate_from_identities :: proc(t: ^testing.T) {
	s := Monitor{instance=9, pending={instance=9}, failures=1}
	testing.expect_value(t, replacement_status(s, 9, false), 0)
	s.failures = SERVICE_RESTARTS+1
	testing.expect_value(t, replacement_status(s, 9, false), abi.NO_SPACE)
	testing.expect_value(t, replacement_status(s, 8, false, true), abi.DENIED)
	testing.expect_value(t, replacement_status(s, 9, false, true), 0)
	s.wait = 42
	testing.expect_value(t, replacement_status(s, 9, false, true), abi.BUSY)
	s.wait = 0
	s.instance, s.pending.instance = max(u64), max(u64)
	testing.expect_value(t, replacement_status(s, max(u64), true, true), abi.NO_SPACE)
}

@(test)
fresh_session_requires_a_matching_stop_and_a_separate_snapshot :: proc(t: ^testing.T) {
	request := protocol.Session_Request{protocol.SESSION_VERSION, 1, 0, 4}
	testing.expect(t, valid_renewal(request, 4, false))
	testing.expect(t, !valid_renewal(request, 4, true))
	testing.expect(t, !valid_renewal(request, 5, false))
	request.snapshot = 1
	testing.expect(t, valid_renewal(request, 4, true))
	testing.expect(t, !valid_renewal(request, 4, false))
	request.attempt = 0
	testing.expect(t, !valid_renewal(request, 0, true))
	request.attempt, request.slot = 4, protocol.GRID_WINDOWS
	testing.expect(t, !valid_renewal(request, 4, true))
	request.slot, request.version = 0, 0
	testing.expect(t, !valid_renewal(request, 4, true))
}

@(test)
temporary_routes_preserve_return_and_recovery :: proc(t: ^testing.T) {
	testing.expect(t, can_pause_match(abi.SPARE_POINTER, 42))
	testing.expect(t, !can_pause_match(abi.SPARE_KEYBOARD, 42))
	testing.expect(t, !can_pause_match(abi.SPARE_POINTER, 0))
	// At 28 resident positions a two-handle request fits alone. Losing
	// pointer releases its control before the consultation spends two.
	free := abi.HANDLE_COUNT-2-28
	testing.expect_value(t, free, 2)
	testing.expect(t, free+1-2 < 2 && free+1 >= 2)
	for jobs in 0..=2 {
		for writers in 0..=2 {
			for scene in ([]bool{false,true}) {
				for point in ([]bool{false,true}) {
					need := construction_routes(writers,jobs,scene,point)
					after := need-1-(2-jobs)-(2-writers)-int(!scene)-int(point)
					testing.expect_value(t, after, 2)
					testing.expect(t, need <= GRID_ROUTES+2)
				}
			}
		}
	}
}

@(test)
retry_only_an_unanswered_pointer_consultation :: proc(t: ^testing.T) {
	for kind in ([]abi.Request_Kind{.Unknown,.Rejected,.Replied,.None}) {
		result := abi.Request_Result{kind,abi.CANCELLED}
		testing.expect(t,retry_consultation(abi.SPARE_POINTER,true,false,result) == (kind == .Unknown || kind == .Rejected))
		testing.expect(t,!retry_consultation(abi.SPARE_KEYBOARD,true,false,result))
		testing.expect(t,!retry_consultation(abi.SPARE_POINTER,false,false,result))
		testing.expect(t,!retry_consultation(abi.SPARE_POINTER,true,true,result))
		result.value = 0
		testing.expect(t,!retry_consultation(abi.SPARE_POINTER,true,false,result))
	}
}
