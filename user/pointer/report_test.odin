#+build !freestanding
package pointer

import "core:testing"
import "os:abi"
import "os:protocol"
import v "os:virtio"

@(test)
wheel_detents_preserve_order_and_ignore_only_the_redundant_release :: proc(t: ^testing.T) {
	for mode in ([2]Mode{.Absolute,.Relative}) {
		r: Report
		for e in ([]v.Input_Event{{2,8,1},{1,0x151,0},{2,8,0xffffffff},{1,0x150,0}}) {
			testing.expect_value(t,append_event(&r,mode,e),.Pending)
		}
		testing.expect(t,r.count == 2 && r.events[0].value == 1 && i32(r.events[1].value) == -1)
		testing.expect_value(t,append_event(&r,mode,{1,0x151,1}),.Invalid)
		testing.expect_value(t,append_event(&r,mode,{1,0x152,0}),.Invalid)
	}
}

@(test)
relative_press_preserves_aim_during_reversal :: proc(t: ^testing.T) {
	r: Report
	a: Aim
	for e in ([]v.Input_Event{{REL,0,6000}, {REL,1,0xffffffff}, {1,LEFT,1}, {REL,0,0xffffe890}, {1,LEFT,0}}) {
		testing.expect_value(t, append_event(&r, .Relative, e), .Pending)
	}
	testing.expect_value(t, append_event(&r, .Relative, {}), .Complete)
	testing.expect(t, apply_report(&a, .Relative, &r))
	testing.expect(t, a.click == [2]i64{6000,-1} && a.position == [2]i64{0,-1})
	testing.expect(t, a.presses == 1 && !a.down && r.count == 0)
}

@(test)
tablet_keeps_unchanged_axis_and_requires_a_position :: proc(t: ^testing.T) {
	r: Report
	a: Aim
	testing.expect_value(t, append_event(&r, .Absolute, {ABS,0,32767}), .Pending)
	testing.expect_value(t, append_event(&r, .Absolute, {}), .Complete)
	testing.expect(t, apply_report(&a, .Absolute, &r))
	old := a
	testing.expect_value(t, append_event(&r, .Absolute, {1,LEFT,1}), .Pending)
	testing.expect_value(t, append_event(&r, .Absolute, {}), .Complete)
	testing.expect(t, !apply_report(&a, .Absolute, &r) && a == old)
	r = {}
	testing.expect_value(t, append_event(&r, .Absolute, {ABS,1,0}), .Pending)
	testing.expect_value(t, append_event(&r, .Absolute, {1,LEFT,1}), .Pending)
	testing.expect_value(t, append_event(&r, .Absolute, {}), .Complete)
	testing.expect(t, apply_report(&a, .Absolute, &r))
	testing.expect(t, a.click == [2]i64{32767,0} && a.down)
}

@(test)
bad_or_unbounded_packets_fail_closed :: proc(t: ^testing.T) {
	r: Report
	for e in ([]v.Input_Event{{0,3,0}, {1,LEFT,2}, {1,30,1}, {ABS,2,1}, {ABS,1,32768}, {REL,0,1}}) {
		testing.expect_value(t, append_event(&r, .Absolute, e), .Invalid)
	}
	testing.expect_value(t, append_event(&r, .Relative, {ABS,0,1}), .Invalid)
	testing.expect_value(t, append_event(&r, .Relative, {REL,2,1}), .Invalid)
	for _ in 0..<len(r.events) {
		testing.expect_value(t, append_event(&r, .Relative, {REL,0,1}), .Pending)
	}
	testing.expect_value(t, append_event(&r, .Relative, {REL,0,1}), .Invalid)
}

@(test)
invalid_transition_or_overflow_publishes_nothing :: proc(t: ^testing.T) {
	for e in ([]v.Input_Event{{1,LEFT,0}, {REL,0,1}, {REL,1,0xffffffff}}) {
		r: Report
		a := Aim{position={max(i64),min(i64)}}
		old := a
		testing.expect_value(t, append_event(&r, .Relative, {1,LEFT,1}), .Pending)
		testing.expect_value(t, append_event(&r, .Relative, e), .Pending)
		if e.kind == 1 { testing.expect_value(t, append_event(&r, .Relative, e), .Pending) }
		testing.expect_value(t, append_event(&r, .Relative, {}), .Complete)
		testing.expect(t, !apply_report(&a, .Relative, &r) && a == old)
	}
}

@(test)
session_rechecks_driver_reply_before_publication :: proc(t: ^testing.T) {
	a := Aim{position={20,30}}
	old := a
	m := abi.Message{op=protocol.POINTER_READ}
	for n in ([]u64{0, 7, 9, size_of(abi.Payload)+8}) {
		m.length = n
		testing.expect(t, !consume_pointer(&a, .Relative, &m) && a == old)
	}
	pair := [2]v.Input_Event{{REL,0,100}, {ABS,1,8}}
	m.length = size_of(pair)
	copy(m.bytes[:], (cast(^[size_of(pair)]u8)&pair)[:])
	testing.expect(t, !consume_pointer(&a, .Relative, &m) && a == old)
	pair[1] = {1, LEFT, 1}
	copy(m.bytes[:], (cast(^[size_of(pair)]u8)&pair)[:])
	m.op = protocol.KEY_EVENT
	testing.expect(t, !consume_pointer(&a, .Relative, &m) && a == old)
	m.op = protocol.POINTER_READ
	testing.expect(t, consume_pointer(&a, .Relative, &m))
	testing.expect(t, a.down && a.click == [2]i64{120,30} && a.position == a.click)
}

@(test)
new_reader_cannot_reset_a_pause :: proc(t: ^testing.T) {
	stage: Barrier_Stage
	testing.expect(t,barrier_step(&stage,.Flush) && stage == .Available)
	testing.expect(t,barrier_step(&stage,.Start) && !barrier_step(&stage,.Pause))
	lost_report(&stage)
	testing.expect(t,!barrier_step(&stage,.Flush))
	testing.expect(t,!barrier_step(&stage,.Start) && barrier_step(&stage,.Pause))
	testing.expect(t,barrier_step(&stage,.Flush) && stage == .Paused)
	testing.expect(t,!barrier_step(&stage,.Start) && !barrier_step(&stage,.Pause))
	testing.expect(t,barrier_step(&stage,.Resume) && barrier_step(&stage,.Start))
	testing.expect_value(t,stage,.Recovered)
	testing.expect(t,barrier_step(&stage,.Flush) && stage == .Recovered)
	testing.expect(t,!barrier_step(&stage,.Pause) && !barrier_step(&stage,.Resume))
	lost_report(&stage)
	testing.expect(t,!barrier_step(&stage,.Flush))
	testing.expect(t,!barrier_step(&stage,.Start) && !barrier_step(&stage,.Pause))
}
