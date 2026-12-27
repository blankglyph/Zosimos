#+build !freestanding
package compositor

import "core:testing"
import "os:gesture"

// The same window and output survive. Only the input generation changes.
// No proposal is in flight. The owner drops the old geometry independently.
// Compare finishing pointer cleanup immediately with draining it after the
// same geometry record has been put to work by the keyboard.
check_drag_handoff :: proc(t: ^testing.T, delayed, release: bool) {
    b := drag_bench(t)
    testing.expect(t,drag_press(&b,223,130) && drag_point(&b,243,130))
    testing.expect(t,b.g.dragging && b.g.desired.width == 140 && b.g.active == {} && b.g.pending == {})
    current := b.target
    current.input += 1
    result: gesture.Result
    if release {
        // Recognize the old release before the reset, then delay consumption.
        b.now += 1
        result = gesture.consume(&b.button,{kind=.Release,generation=b.target.input,time_ns=b.now,
                                 point={263,130},button=1,item=1})
        testing.expect(t,result == .Drag_End)
        testing.expect(t,gesture.reconcile(&b.button,current.input,TRACK_SETTINGS) == .None)
    } else {
        result = gesture.reconcile(&b.button,current.input,TRACK_SETTINGS)
        testing.expect(t,result == .Cancel)
    }
    cancel_geometry(&b.g)
    if !delayed {
        testing.expect(t,!drag_frame(&b.d,result,{},current,&b.ws,&b.scene,&b.g))
        testing.expect(t,b.d == {})
    }
    keys: Frame_Adjust
    testing.expect(t,begin_frame_adjust(&keys,current,.Move,&b.ws,&b.scene,&b.g))
    testing.expect(t,adjust_frame(&keys,current,&b.g,.Right))
    before := b.g
    testing.expect(t,before.dragging && before.desired.x == DRAG_START.x+8)
    if delayed {
        testing.expect(t,!drag_frame(&b.d,result,{263,130},current,&b.ws,&b.scene,&b.g))
        testing.expect(t,b.d == {})
    }
    testing.expect(t,b.g == before)
    testing.expect(t,adjust_frame(&keys,current,&b.g,.Commit))
    proposal, offered := next_geometry(&b.g,{1,false,false})
    testing.expect(t,offered && !proposal.resize && proposal.area == before.desired)
}
@(test)
cancel_before_keyboard_move :: proc(t: ^testing.T) {
    check_drag_handoff(t,false,false)
}
@(test)
late_cancel_during_keyboard_move :: proc(t: ^testing.T) {
    check_drag_handoff(t,true,false)
}
@(test)
late_release_during_keyboard_move :: proc(t: ^testing.T) {
    check_drag_handoff(t,true,true)
}

// The converse order uses the same bound window and a new input interval.
// An abandoned keyboard adjustment must not cancel or commit a new drag.
@(test)
late_key_during_mouse_move :: proc(t: ^testing.T) {
    b := drag_bench(t)
    keys: Frame_Adjust
    testing.expect(t,begin_frame_adjust(&keys,b.target,.Move,&b.ws,&b.scene,&b.g))
    testing.expect(t,adjust_frame(&keys,b.target,&b.g,.Right))
    cancel_geometry(&b.g)
    b.target.input += 1
    testing.expect(t,gesture.reconcile(&b.button,b.target.input,TRACK_SETTINGS) == .None)
    testing.expect(t,drag_press(&b,170,87) && drag_point(&b,190,87))
    before := b.g
    testing.expect(t,before.dragging && before.desired.x == DRAG_START.x+20)
    _ = adjust_frame(&keys,b.target,&b.g,.Commit)
    testing.expect(t,b.g == before)
    testing.expect(t,drag_point(&b,200,87,true))
    proposal, offered := next_geometry(&b.g,{1,false,false})
    testing.expect(t,offered && !proposal.resize && proposal.area.x == DRAG_START.x+30)
}
