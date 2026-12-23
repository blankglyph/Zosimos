#+build !freestanding
package compositor

import "core:testing"
import "os:abi"
import "os:protocol"

@(test)
prompt_requires_current_focused_reader :: proc(t: ^testing.T) {
	targets: [2]Input_Service
	g := Input_Group{targets=targets[:], desktop=1, scene=2}
	route := protocol.Prompt_Route{protocol.FOCUS_VERSION, 1, 7}
	testing.expect(t, select_input(&g, 1, 7) && prompt_active(&g, route))
	testing.expect(t, select_input(&g, 2, 8) && !prompt_active(&g, route))
	testing.expect(t, select_input(&g, 1, 9) && !prompt_active(&g, route))
	route.generation = 9
	testing.expect(t, prompt_active(&g, route))
	pause_target(&targets[0])
	testing.expect(t, !prompt_active(&g, route))
}

@(test)
status_observation_preserves_newer_loss :: proc(t: ^testing.T) {
	s: Input_Service
	testing.expect(t, bind_input(&s, 7, true))
	before := observe_input(&s)
	testing.expect(t, !s.changed && before.active == 1 && before.lost == 0)

	// The old reply can arrive after a new interruption in the same
	// generation. It has no follow-up acknowledgement to consume it.
	queue_input(&s, 13, false)
	for _ in 0..<len(s.bytes) { queue_input(&s, 'a', false) }
	testing.expect(t, s.changed && s.generation == before.generation && s.count == 0)
	after := observe_input(&s)
	testing.expect(t, !s.changed && after.active == 0 && after.lost == 1)
	testing.expect(t, observe_input(&s) == after && s.lost)

	// Several transitions coalesce. Focus alone cannot acknowledge loss.
	testing.expect(t, bind_input(&s, 8, false) && bind_input(&s, 9, true))
	testing.expect(t, s.changed)
	latest := observe_input(&s)
	testing.expect(t, latest.generation == 9 && latest.lost == 1 && latest.active == 0)
	testing.expect(t, !s.changed && s.lost)
	testing.expect_value(t, read_input(&s, latest.generation), abi.DENIED)
}

@(test)
repeat_cadence_survives_device_reports :: proc(t: ^testing.T) {
	for code in ([2]u16{30, 14}) {
		for supplied in ([2]bool{false, true}) {
			s: Input_Service
			testing.expect(t, bind_input(&s, 1, true))
			want := int('a') if code == 30 else 8
			press := 1_234_567
			input_key(&s, {1, {code, 1}}, press)
			testing.expect_value(t, read_input(&s, 1), want)
			// Pin the current defaults independently of the implementation.
			for i in 0..<16 {
				due := press + 450_000_000 + i*40_000_000
				testing.expect_value(t, s.due, due)
				if supplied { input_key(&s, {1, {code, 2}}, due-1) }
				repeat_input(&s, due-1)
				testing.expect_value(t, read_input(&s, 1), abi.WOULD_BLOCK)
				if supplied { input_key(&s, {1, {code, 2}}, due) }
				repeat_input(&s, due)
				repeat_input(&s, due)
				testing.expect_value(t, read_input(&s, 1), want)
				testing.expect_value(t, read_input(&s, 1), abi.WOULD_BLOCK)
			}
			due := s.due
			if supplied {
				input_key(&s, {1, {29, 1}}, due-1)
				input_key(&s, {1, {27, 1}}, due)
				testing.expect(t, s.action == .Toggle_Focus)
				s.action = .None
				input_key(&s, {1, {27, 2}}, due)
			} else {
				input_key(&s, {1, {code, 0}}, due)
			}
			repeat_input(&s, due)
			input_key(&s, {1, {code, 2}}, due+1)
			repeat_input(&s, due+40_000_000)
			testing.expect(t, s.action == .None && s.count == 0 && s.due == 0 && s.repeating == 0)
		}
	}
}

@(test)
repeat_deadline_and_release :: proc(t: ^testing.T) {
	for code in ([2]u16{30, 14}) {
		s: Input_Service
		testing.expect(t, bind_input(&s, 7, true))
		want := int('a') if code == 30 else 8
		input_key(&s, {7, {code, 1}}, 20)
		testing.expect_value(t, read_input(&s, 7), want)
		due := s.due
		testing.expect_value(t, due, 20+REPEAT_DELAY_NS)
		for i in 1..=8 {
			input_key(&s, {7, {code, 2}}, 20+i*10_000_000)
			repeat_input(&s, due-i)
		}
		testing.expect(t, s.due == due && s.count == 0)
		repeat_input(&s, due)
		testing.expect_value(t, read_input(&s, 7), want)
		repeat_input(&s, due+9*REPEAT_PERIOD_NS+10)
		testing.expect(t, s.count == 1 && s.due == due+10*REPEAT_PERIOD_NS)
		testing.expect_value(t, read_input(&s, 7), want)
		due = s.due
		input_key(&s, {7, {code, 0}}, due)
		repeat_input(&s, due)
		testing.expect(t, s.due == 0 && s.count == 0)
		input_key(&s, {7, {code, 1}}, due+1)
		repeat_input(&s, due+2)
		testing.expect(t, s.count == 1 && s.due == due+1+REPEAT_DELAY_NS)
	}
}

@(test)
focus_invalidates_text_and_shortcuts :: proc(t: ^testing.T) {
	s: Input_Service
	testing.expect(t, bind_input(&s, 1, true))
	input_key(&s, {1, {30, 1}}, 0)
	input_key(&s, {1, {29, 1}}, 1)
	input_key(&s, {1, {27, 1}}, 2)
	testing.expect(t, s.action == .Toggle_Focus && !s.active && s.count == 0 && s.due == 0)
	testing.expect(t, bind_input(&s, 2, false) && bind_input(&s, 3, true))
	input_key(&s, {1, {28, 1}}, 3)
	input_key(&s, {3, {30, 2}}, 4)
	repeat_input(&s, REPEAT_DELAY_NS)
	testing.expect_value(t, read_input(&s, 3), abi.WOULD_BLOCK)
	input_key(&s, {3, {28, 1}}, 5)
	testing.expect_value(t, read_input(&s, 1), abi.DENIED)
	testing.expect_value(t, read_input(&s, 3), 13)
	testing.expect(t, s.due == 0 && s.count == 0)
	input_key(&s, {3, {29, 1}}, 6)
	input_key(&s, {3, {20, 1}}, 7)
	testing.expect(t, s.action == .Replace_View && s.due == 0)
	s.action = .None
	input_key(&s, {3, {20, 2}}, 8)
	testing.expect(t, s.action == .None && s.count == 0)
	testing.expect(t, !bind_input(&s, 3, true) && !s.active)
}

@(test)
pressure_preserves_taps_and_cancels_submission :: proc(t: ^testing.T) {
	s: Input_Service
	testing.expect(t, bind_input(&s, 2, true))
	input_key(&s, {2, {30, 1}}, 0)
	for _ in 0..<100 { repeat_input(&s, s.due) }
	input_key(&s, {2, {30, 0}}, s.due)
	testing.expect(t, s.due == 0 && s.count < len(s.bytes))
	n := s.count
	for _ in 0..<2 {
		input_key(&s, {2, {48, 1}}, 1000)
		input_key(&s, {2, {48, 0}}, 1001)
	}
	for _ in 0..<n { testing.expect_value(t, read_input(&s, 2), int('a')) }
	for _ in 0..<2 { testing.expect_value(t, read_input(&s, 2), int('b')) }
	for _ in 0..<len(s.bytes)-1 { queue_input(&s, 'a', false) }
	queue_input(&s, 13, false)
	queue_input(&s, 'b', false)
	testing.expect(t, s.lost && s.action == .Input_Lost && !s.active && s.count == 0)
	testing.expect(t, bind_input(&s, 3, false) && bind_input(&s, 4, true) && s.lost && !s.active)
	input_key(&s, {4, {29, 1}}, 0)
	input_key(&s, {4, {27, 1}}, 1)
	testing.expect(t, s.action == .Toggle_Focus && bind_input(&s, 5, true))
	testing.expect(t, !s.lost && s.active && s.count == 0)
}

@(test)
changing_reader_clears_the_stream_without_granting_focus :: proc(t: ^testing.T) {
	s: Input_Service
	testing.expect(t, bind_input(&s, 1, true))
	input_key(&s, {1, {30, 1}}, 0)
	due := s.due
	pause_target(&s)
	input_key(&s, {1, {28, 1}}, 1)
	repeat_input(&s, due)
	testing.expect(t, s.paused && !s.active && s.focused && s.count == 0 && s.due == 0)
	testing.expect(t, !start_target(&s, 1, false) && s.paused)
	testing.expect(t, start_target(&s, 2, false) && s.active)
	// Old release, Enter and scheduled repeat must not affect the new
	// press of the same key. Reject an old read without consuming it.
	input_key(&s, {2, {30, 1}}, due)
	input_key(&s, {1, {30, 0}}, due)
	input_key(&s, {1, {28, 1}}, due)
	repeat_input(&s, due)
	testing.expect(t, s.due == due+REPEAT_DELAY_NS)
	testing.expect_value(t, read_input(&s, 1), abi.DENIED)
	testing.expect_value(t, read_input(&s, 2), int('a'))
	testing.expect_value(t, read_input(&s, 2), abi.WOULD_BLOCK)
	input_key(&s, {2, {29, 1}}, due)
	input_key(&s, {2, {20, 1}}, due)
	testing.expect(t, s.action == .Replace_View)
	pause_target(&s)
	testing.expect(t, s.action == .None && bind_input(&s, 3, false))
	testing.expect(t, start_target(&s, 4, false) && !s.active && !s.focused)
	input_key(&s, {4, {28, 1}}, due)
	testing.expect(t, s.count == 0)
}

@(test)
reader_failure_requires_deliberate_reactivation :: proc(t: ^testing.T) {
	s: Input_Service
	testing.expect(t, bind_input(&s, 1, true))
	testing.expect(t, start_target(&s, 2, true))
	testing.expect(t, s.lost && !s.active && s.action == .Input_Lost)
	testing.expect(t, bind_input(&s, 3, false))
	testing.expect(t, start_target(&s, 4, false) && s.lost && !s.active)
	testing.expect(t, bind_input(&s, 5, false))
	input_key(&s, {5, {28, 1}}, 10)
	input_key(&s, {5, {29, 1}}, 11)
	input_key(&s, {5, {27, 1}}, 12)
	testing.expect(t, s.reactivate && s.action == .Toggle_Focus)
	// A delayed refocus for the previous reader cannot clear this loss.
	pause_target(&s)
	testing.expect(t, bind_input(&s, 6, true) && s.lost && !s.active)
	testing.expect(t, start_target(&s, 7, false) && !s.active && s.lost)
	testing.expect(t, bind_input(&s, 8, false))
	input_key(&s, {8, {29, 1}}, 13)
	input_key(&s, {8, {27, 1}}, 14)
	testing.expect(t, bind_input(&s, 9, true) && s.active && !s.lost)
	testing.expect_value(t, read_input(&s, 9), abi.WOULD_BLOCK)
}

@(test)
cancel_while_expired_input_waits_for_cpu :: proc(t: ^testing.T) {
	// An unrelated client already used the worker's early rotation.
	// By the next dispatch a release or a focus change has intervened.
	for release in ([2]bool{false, true}) {
		s: Input_Service
		testing.expect(t, bind_input(&s, 1, true))
		input_key(&s, {1, {14, 1}}, 0)
		testing.expect_value(t, read_input(&s, 1), 8)
		resume := s.due+7_000_000
		if release {
			input_key(&s, {1, {14, 0}}, resume)
		} else {
			testing.expect(t, bind_input(&s, 2, false))
			testing.expect(t, bind_input(&s, 3, true))
		}
		repeat_input(&s, resume)
		testing.expect(t, s.due == 0 && s.repeating == 0 && s.count == 0)
		testing.expect_value(t, read_input(&s, s.generation), abi.WOULD_BLOCK)
	}
}

@(test)
input_methods_are_scoped_to_bound_targets :: proc(t: ^testing.T) {
	targets: [2]Input_Service
	g := Input_Group{targets=targets[:]}
	for &s, i in targets {
		route := protocol.input_route(i)
		for op, j in ([3]u64{route.read, route.status, route.target}) {
			owner, method := input_method(&g, op)
			expected := protocol.input_route(0)
			methods := [3]u64{expected.read, expected.status, expected.target}
			testing.expect(t, owner == &s && method == methods[j])
			alias, _ := input_method(&g, op | 1<<32)
			testing.expect(t, alias == nil)
		}
	}
	// The normal grid exposes just its registered route.
	g.targets = targets[:1]
	for op in ([3]u64{protocol.input_route(1).read, protocol.INPUT_FOCUS, protocol.KEY_EVENT}) {
		owner, _ := input_method(&g, op)
		testing.expect(t, owner == nil)
	}
	testing.expect(t, !select_input(&g, 2, 1))
}

@(test)
focus_return_rejects_old_input_and_repeat :: proc(t: ^testing.T) {
	targets: [2]Input_Service
	g := Input_Group{targets=targets[:]}
	a, b := &targets[0], &targets[1]
	testing.expect(t, select_input(&g, 1, 2))
	input_key(a, {2, {58, 1}}, 0) // Caps Lock follows the keyboard.
	input_key(a, {2, {42, 1}}, 1) // A held Shift does not.
	input_key(a, {2, {14, 1}}, 2)
	due := a.due
	testing.expect(t, due > 0 && a.count == 1)
	testing.expect(t, !select_input(&g, 3, 3) && a.active && a.due == due)
	testing.expect(t, select_input(&g, 2, 3) && g.selected == 1)
	testing.expect(t, a.count == 0 && a.due == 0 && !a.focused && !a.active)
	testing.expect(t, observe_input(a).active == 0 && b.changed)
	testing.expect(t, observe_input(b).active == 1 && !a.changed)
	repeat_input(a, due)
	input_key(b, {2, {14, 1}}, due)
	testing.expect_value(t, read_input(a, 3), abi.DENIED)
	testing.expect_value(t, read_input(b, 3), abi.WOULD_BLOCK)
	input_key(b, {3, {30, 1}}, due)
	testing.expect_value(t, read_input(b, 3), int('A'))
	testing.expect_value(t, read_input(b, 3), abi.WOULD_BLOCK)
	testing.expect(t, select_input(&g, 1, 4))
	repeat_input(b, due+REPEAT_DELAY_NS)
	input_key(a, {2, {28, 1}}, due)
	testing.expect_value(t, read_input(a, 4), abi.WOULD_BLOCK)
	input_key(a, {4, {28, 1}}, due)
	testing.expect_value(t, read_input(a, 2), abi.DENIED)
	testing.expect_value(t, read_input(a, 4), 13)
	testing.expect_value(t, read_input(a, 4), abi.WOULD_BLOCK)
	// A failed reset leaves neither recipient authorized.
	testing.expect(t, !select_input(&g, 2, 4) && !a.active && !b.active)
}

@(test)
expiry_checks_entire_generation_before_repeat :: proc(t: ^testing.T) {
	for code in ([2]u16{14, 30}) {
		s: Input_Service
		testing.expect(t, bind_input(&s, 9, true))
		input_key(&s, {9, {code, 1}}, 1)
		read_input(&s, 9)
		due := s.due
		m: abi.Message
		b := protocol.Key_Batch{generation=8}
		for &k in b.keys { k = {code, 2} }
		b.keys[0], b.keys[protocol.KEY_RING] = {42, 0}, {code, 0}
		testing.expect(t, protocol.encode_keys(&m, &b, len(b.keys)))
		testing.expect(t, input_reports(&s, &m, true, due) && s.due == due)
		b.generation = 9
		testing.expect(t, protocol.encode_keys(&m, &b, len(b.keys)))
		testing.expect(t, m.length == 268 && !input_reports(&s, &m, false, due))
		testing.expect(t, input_reports(&s, &m, true, due))
		repeat_input(&s, due)
		testing.expect(t, s.count == 0 && s.due == 0 && !s.keys.held[code])
	}
}

@(test)
snapshot_rejects_malformed_tail_before_applying_press :: proc(t: ^testing.T) {
	s: Input_Service
	b := protocol.Key_Batch{generation=1}
	m: abi.Message
	testing.expect(t, bind_input(&s, 1, true))
	b.keys[0], b.keys[1] = {30, 1}, {30, 3}
	testing.expect(t, !protocol.encode_keys(&m, &b, 0) && !protocol.encode_keys(&m, &b, 66))
	testing.expect(t, protocol.encode_keys(&m, &b, 2) && !input_reports(&s, &m, true, 1))
	for length in ([5]u64{0, 8, 13, 269, max(u64)}) {
		m.length = length
		testing.expect(t, !input_reports(&s, &m, true, 1))
	}
	testing.expect(t, s.count == 0 && s.due == 0 && !s.keys.held[30])
	testing.expect(t, protocol.encode_keys(&m, &b, 1) && input_reports(&s, &m, false, 1))
	testing.expect_value(t, read_input(&s, 1), int('a'))
}

@(test)
queued_controls_cancel_repeat_under_pressure :: proc(t: ^testing.T) {
	for shortcut in ([2]bool{true, false}) {
		s: Input_Service
		testing.expect(t, bind_input(&s, 1, true))
		input_key(&s, {1, {14, 1}}, 0)
		for s.count < len(s.bytes) { queue_input(&s, 13, false) }
		due := s.due
		m: abi.Message
		b := protocol.Key_Batch{generation=1}
		b.keys[0], b.keys[1] = {14, 2}, {14, 0}
		if shortcut { b.keys[2], b.keys[3] = {29, 1}, {27, 1} }
		else { b.keys[2], b.keys[3] = {30, 1}, {30, 0} }
		testing.expect(t, protocol.encode_keys(&m, &b, 4) && input_reports(&s, &m, true, due))
		repeat_input(&s, due)
		testing.expect(t, !s.active && s.count == 0 && s.due == 0 && s.changed)
		testing.expect(t, s.action == (.Toggle_Focus if shortcut else .Input_Lost))
	}
}

@(test)
navigation_survives_exhaustion_and_background_recovery :: proc(t: ^testing.T) {
	targets: [2]Input_Service
	g := Input_Group{targets=targets[:]}
	a, b := &targets[0], &targets[1]
	testing.expect(t, select_input(&g, 1, 2))
	pause_target(a)
	input_key(a, {2, {30, 1}}, 0)
	input_key(a, {2, {29, 1}}, 0)
	input_key(a, {2, {28, 1}}, 0)
	testing.expect(t, a.action == .Open_Terminal && a.count == 0 && a.due == 0)
	// A background shell has recovered since the last switch.
	b.lost = true
	testing.expect(t, select_input(&g, 2, 3))
	testing.expect(t, b.action == .Input_Lost && !b.active && !a.active)
	testing.expect(t, select_input(&g, 0, 4))
	input_key(b, {4, {29, 1}}, 0)
	input_key(b, {4, {27, 1}}, 0)
	testing.expect(t, select_input(&g, 2, 5) && b.active && !b.lost)
}

@(test)
close_shortcut_cancels_queued_enter_and_repeat :: proc(t: ^testing.T) {
	s: Input_Service
	testing.expect(t, bind_input(&s, 1, true))
	input_key(&s, {1,{28,1}}, 0)
	input_key(&s, {1,{14,1}}, 1)
	testing.expect(t, s.count == 2 && s.due > 0)
	input_key(&s, {1,{29,1}}, 2)
	input_key(&s, {1,{17,1}}, 3)
	testing.expect(t, s.action == .Close_Window && !s.active && s.count == 0 && s.due == 0)
	testing.expect(t, bind_input(&s, 2, true))
	input_key(&s, {1,{28,1}}, 4)
	input_key(&s, {2,{17,2}}, 5)
	repeat_input(&s, 1_000_000_000)
	testing.expect(t, s.action == .None && read_input(&s, 2) == abi.WOULD_BLOCK)
}

@(test)
tab_is_delivered_once_per_press :: proc(t: ^testing.T) {
	s: Input_Service
	testing.expect(t, bind_input(&s, 1, true))
	input_key(&s, {1, {15, 1}}, 0)
	input_key(&s, {1, {15, 2}}, 1)
	repeat_input(&s, REPEAT_DELAY_NS)
	testing.expect_value(t, read_input(&s, 1), protocol.KEY_TAB)
	testing.expect_value(t, read_input(&s, 1), abi.WOULD_BLOCK)
	testing.expect(t, s.due == 0 && s.repeating == 0)
	input_key(&s, {1, {15, 0}}, 2)
	input_key(&s, {1, {42, 1}}, 3)
	input_key(&s, {1, {15, 1}}, 4)
	testing.expect_value(t, read_input(&s, 1), abi.WOULD_BLOCK)
}

@(test)
editor_shortcuts_require_a_new_press :: proc(t: ^testing.T) {
	for code, i in ([]u16{16, 19, 31}) {
		s: Input_Service
		testing.expect(t, bind_input(&s, 1, true))
		input_key(&s, {1, {29, 1}}, 0)
		input_key(&s, {1, {code, 1}}, 1)
		input_key(&s, {1, {code, 2}}, 2)
		input_key(&s, {1, {29, 0}}, 3) // Holding the letter must not start text repeat.
		repeat_input(&s, REPEAT_DELAY_NS+5)
		testing.expect_value(t, read_input(&s, 1), 0x11+i)
		testing.expect_value(t, read_input(&s, 1), abi.WOULD_BLOCK)
		testing.expect(t, s.due == 0 && s.repeating == 0)
	}
}

@(test)
ctrl_c_uses_status_even_at_capacity :: proc(t: ^testing.T) {
	s: Input_Service
	testing.expect(t, bind_input(&s, 7, true))
	observe_input(&s)
	for _ in 0..<len(s.bytes) { queue_input(&s, 'a', false) }
	s.due, s.repeating = 700, 30
	input_key(&s, {7, {29,1}}, 100)
	input_key(&s, {7, {46,1}}, 110)
	testing.expect(t, s.changed && s.count == len(s.bytes) && !s.lost && s.due == 0)
	testing.expect_value(t, observe_input(&s).cancel, 1)
	input_key(&s, {7, {46,2}}, 120)
	testing.expect(t, !s.changed && observe_input(&s).cancel == 0)
	input_key(&s, {7, {46,0}}, 130)
	input_key(&s, {7, {46,1}}, 140)
	testing.expect(t, s.cancel)
	pause_target(&s)
	testing.expect(t, start_target(&s, 8, false))
	input_key(&s, {7, {46,1}}, 150)
	testing.expect(t, observe_input(&s).cancel == 0 && s.count == 0)
}

@(test)
paused_text_keeps_cancel_only_for_the_focused_route :: proc(t: ^testing.T) {
	s: Input_Service
	testing.expect(t, bind_input(&s, 3, true))
	pause_target(&s)
	input_key(&s, {3, {30,1}}, 10)
	input_key(&s, {3, {29,1}}, 11)
	input_key(&s, {3, {46,1}}, 12)
	first := observe_input(&s)
	testing.expect(t, first.cancel == 1 && first.active == 0 && s.count == 0 && s.due == 0)
	testing.expect(t, bind_input(&s, 4, false))
	input_key(&s, {4, {29,1}}, 20)
	input_key(&s, {4, {46,1}}, 21)
	testing.expect(t, observe_input(&s).cancel == 0)
	testing.expect(t, bind_input(&s, 5, true))
	testing.expect(t, start_target(&s, 6, true))
	input_key(&s, {6, {29,1}}, 30)
	input_key(&s, {6, {46,1}}, 31)
	testing.expect(t, observe_input(&s).cancel == 0)
}

@(test)
continuing_reader_refreshes_only_text :: proc(t: ^testing.T) {
	s: Input_Service
	testing.expect(t, bind_input(&s, 4, true))
	input_key(&s, {4, {30, 1}}, 1)
	testing.expect(t, s.count == 1 && s.due > 0)
	testing.expect(t, !refresh_target(&s, 4))
	s.cancel = true
	testing.expect(t, refresh_target(&s, 5))
	input_key(&s, {4, {28, 1}}, 2)
	testing.expect(t, s.count == 0 && s.due == 0 && s.changed && s.active && s.focused)
	testing.expect_value(t, observe_input(&s).cancel, 1)
	input_key(&s, {5, {30, 1}}, 3)
	testing.expect_value(t, read_input(&s, 5), int('a'))
	input_key(&s, {5, {29, 1}}, 4)
	input_key(&s, {5, {27, 1}}, 5)
	testing.expect(t, !refresh_target(&s, 6) && !s.active && s.action == .Toggle_Focus)
}

@(test)
only_a_fresh_focused_chord_retries_the_stopped_shell :: proc(t: ^testing.T) {
	targets: [2]Input_Service
	g := Input_Group{targets=targets[:]}
	testing.expect(t, !select_input(&g, 0, 1, true))
	for &s, i in targets {
		generation := u64(i*4+2)
		testing.expect(t, select_input(&g, i+1, generation, true))
		input_key(&s, {generation-1, {29,1}}, 0)
		input_key(&s, {generation, {19,1}}, 0)
		input_key(&s, {generation, {19,0}}, 0)
		input_key(&s, {generation, {29,1}}, 1)
		input_key(&s, {generation, {19,2}}, 1)
		testing.expect(t, s.action == .None && !s.active && s.due == 0 && s.count == 0)
		input_key(&s, {generation, {19,1}}, 2)
		want := protocol.Shortcut.Retry_First if i == 0 else protocol.Shortcut.Retry_Second
		testing.expect_value(t, s.action, want)
		s.action = .None
		input_key(&s, {generation, {19,2}}, 3)
		input_key(&s, {generation, {29,1}}, 3)
		input_key(&s, {generation, {19,1}}, 4)
		testing.expect(t, s.action == .None && s.retry == .None && s.count == 0)
		testing.expect(t, select_input(&g, i+1, generation+1, true))
		testing.expect(t, select_input(&g, 0, generation+2))
		input_key(&s, {generation+2, {29,1}}, 5)
		input_key(&s, {generation+2, {19,1}}, 5)
		testing.expect(t, s.action == .None && s.retry == .None)
		testing.expect(t, select_input(&g, i+1, generation+3))
		input_key(&s, {generation+3, {29,1}}, 6)
		input_key(&s, {generation+3, {19,1}}, 6)
		testing.expect_value(t, read_input(&s, generation+3), int(protocol.KEY_CTRL_R))
	}
}

@(test)
retry_focus_requires_one_visible_target :: proc(t: ^testing.T) {
	for f in ([]protocol.Focus{
		{protocol.FOCUS_VERSION-1, 1, 1}, {protocol.FOCUS_VERSION, 0, 1},
		{protocol.FOCUS_VERSION, 3, 1}, {protocol.FOCUS_VERSION, 1, 2},
	}) {
		testing.expect(t, !protocol.valid_focus(f))
	}
	testing.expect(t, protocol.valid_focus({protocol.FOCUS_VERSION, 0, 0}))
	testing.expect(t, protocol.valid_focus({protocol.FOCUS_VERSION, 2, 1}))
}

@(test)
only_an_armed_loss_panel_can_request_its_fresh_session :: proc(t: ^testing.T) {
	for want, i in ([2]protocol.Shortcut{.Fresh_First, .Fresh_Second}) {
		s := Input_Service{generation=4, active=true, focused=true}
		input_key(&s, {4, {29,1}}, 0)
		input_key(&s, {4, {u16(2+i),1}}, 0)
		testing.expect(t, s.action == .None && s.count == 0)
		s.fresh = 1<<uint(i)
		input_key(&s, {4, {u16(2+i),2}}, 0)
		input_key(&s, {4, {u16(3-i),1}}, 0)
		testing.expect(t, s.action == .None && s.count == 0)
		input_key(&s, {4, {u16(2+i),0}}, 0)
		input_key(&s, {3, {u16(2+i),1}}, 0)
		testing.expect(t, s.action == .None)
		input_key(&s, {4, {u16(2+i),1}}, 0)
		testing.expect(t, s.action == want && !s.active && s.count == 0)
	}
}

@(test)
held_ctrl_follows_focus_only_for_new_bracket_presses :: proc(t: ^testing.T) {
	for ctrl in ([2]u16{29, 97}) {
		targets: [2]Input_Service
		g := Input_Group{targets=targets[:]}
		a, b := &targets[0], &targets[1]
		testing.expect(t, select_input(&g, 1, 1))
		input_key(a, {1, {ctrl, 1}}, 0)
		input_key(a, {1, {27, 1}}, 0)
		testing.expect_value(t, next_shortcut(a), .Toggle_Focus)
		// A release and a second tap are already waiting when the
		// compositor clears focus. Neither Enter can reach a reader.
		batch := protocol.Key_Batch{generation=1}
		batch.keys[0], batch.keys[1], batch.keys[2] = {27, 0}, {28, 1}, {27, 1}
		m: abi.Message
		testing.expect(t, protocol.encode_keys(&m, &batch, 3))
		testing.expect(t, finish_focus_reset(&g, 0, 2, false, &m))
		testing.expect(t, finish_focus_reset(&g, 2, 3, false, &abi.Message{}))
		testing.expect(t, !b.active && a.cycle == {} && b.count == 0)
		testing.expect_value(t, next_shortcut(b), .Toggle_Focus)
		testing.expect(t, finish_focus_reset(&g, 1, 4, false, &abi.Message{}))
		for key in ([]protocol.Key{{27, 2}, {27, 1}, {28, 1}, {46, 1}, {27, 0}}) {
			input_key(a, {4, key}, 0)
		}
		testing.expect(t, a.active && !a.cancel && a.count == 0 && a.due == 0)
		testing.expect_value(t, next_shortcut(a), .None)
		input_key(a, {4, {27, 1}}, 0)
		testing.expect_value(t, next_shortcut(a), .Toggle_Focus)
		batch.generation = 4
		batch.keys[0], batch.keys[1], batch.keys[2] = {27, 0}, {ctrl, 0}, {27, 1}
		testing.expect(t, protocol.encode_keys(&m, &batch, 3))
		testing.expect(t, finish_focus_reset(&g, 2, 5, false, &m))
		testing.expect(t, b.active && b.count == 0 && next_shortcut(b) == .None)
		input_key(b, {5, {27, 1}}, 0)
		testing.expect_value(t, read_input(b, 5), int(']'))
	}
}
