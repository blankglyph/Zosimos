"""Deterministic paired host-loss and receipt replay without a VM.

Compile the real message consumers, notification boundary, recovery and
foreground reply path. Replace only transport, clock and device observations.
One host test thread owns the globals just as one service owns each binding.
"""
import re
import subprocess
import tempfile
from pathlib import Path

from test_input_dispatch import COMPOSITOR, declaration


TRANSPORT = r'''package transport
import "base:intrinsics"
import "os:abi"
import "os:protocol"

Events :: struct { changed: bool }
State :: struct {
    ready: [256]bool,
    now, deadline, reset_generation, resets, waits: int,
    key_reply, reset_reply, pointer_reply: abi.Message,
    key_result: abi.Request_Result,
    saw_status, late, abandon: bool,
    sent: [32]u8,
    count: int,
    signal, ack, retry_turn: int,
}
state: State
wire: abi.Message
message :: proc "contextless" () -> ^abi.Message { return &wire }
request: proc "contextless" (int,u64,string) -> int
wait_events: proc "contextless" ([]int,int) -> (Events,int)
is_ready :: proc "contextless" (e: ^Events, h: int) -> bool { return h == 2 && e.changed }
is_closed :: proc "contextless" (_: ^Events, _: int) -> bool { return false }
set_ready :: proc "contextless" (op: u64, value: bool) -> int { state.ready[op] = value; return 0 }
monotonic_ns :: proc "contextless" () -> int { return state.now }
exit :: proc "contextless" (_: int) -> ! { intrinsics.trap() }
close :: proc "contextless" (_: int) { intrinsics.trap() }

submit :: proc "contextless" (endpoint, kind: int) -> int {
    if kind != abi.REPLY_VALUE { intrinsics.trap() }
    if endpoint == 7 && wire.op == protocol.KEY_RESET &&
       string(wire.bytes[:wire.length]) == protocol.KEY_SNAPSHOT {
        state.resets += 1
        return 8
    }
    if endpoint == 5 && wire.op == protocol.POINTER_READ { return 6 }
    intrinsics.trap()
}

wait_until :: proc "contextless" (watch: []int, due: int) -> (Events,int) {
    if len(watch) != 1 || (watch[0] != 4 && watch[0] != 8) { intrinsics.trap() }
    if state.waits == 0 { state.saw_status = state.ready[protocol.INPUT_STATUS] }
    if watch[0] == 4 { state.deadline = due }
    state.waits += 1
    return {},0
}

collect :: proc "contextless" (h: int, expired: bool) -> (abi.Request_Result,int) {
    switch h {
    case 4:
        state.late = expired
        wire = state.key_reply
        return state.key_result,0
    case 6:
        wire = state.pointer_reply
        return {.Replied,0},0
    case 8:
        wire = state.reset_reply
        return {.Replied,state.reset_generation},0
    }
    intrinsics.trap()
}

try_reply :: proc "contextless" (status: int) -> int {
    if state.abandon { return abi.ABANDONED }
    if status == 0 {
        state.count += copy(state.sent[state.count:],wire.bytes[:wire.length])
    }
    return 0
}
reply :: proc "contextless" (status: int) { _ = try_reply(status) }

handle :: proc "contextless" (name: string) -> int {
    if name != protocol.HOST_NOTICE { intrinsics.trap() }
    return 17
}
invoke :: proc "contextless" (op, h: int, offset := 0, value := 0) -> int {
    if h == 17 && op == abi.SYS_IN {
        return state.signal if state.retry_turn == 1 else abi.WOULD_BLOCK
    }
    if h == 17 && op == abi.SYS_OUT && offset == 0 && value == state.signal {
        state.ack = value
        return 0
    }
    intrinsics.trap()
}
wait_any :: proc "contextless" (watch: []int) -> int {
    if len(watch) != 2 || watch[0] != 16 || watch[1] != 17 || state.retry_turn > 3 { intrinsics.trap() }
    state.retry_turn += 1
    return 1
}
ready :: proc "contextless" (_: int, _: int) -> bool { return false }
'''

REPLAY = r'''package compositor
import "base:intrinsics"
import "core:testing"
import "os:abi"
import "os:protocol"
import term "os:terminal"
import rt "transport"

#assert(abi.OFFLINE_KIT)
SCREEN_READ :: protocol.SCREEN_READ
require :: proc "contextless" (ok: bool) { if !ok { intrinsics.trap() } }
unbind_keys :: proc "contextless" (_: ^Session) { intrinsics.trap() }
points: Point_Stream

// A real input owner and a terminal. These hooks bound interleavings at the
// successful foreground reply and the exact subsequent receipt request.
Trial :: struct {
    f: Route_Trial,
    session: Session,
    keys, pointer: Device_Input,
    receipt: Reader_Receipt,
    receipts, receipt_rc: int,
    signal: int,
    flushing, blur_on_receipt: bool,
    wrong_generation, wrong_sequence: bool,
}
owner: ^Trial
fixture: Trial

interrupt :: proc "contextless" (signal: int) {
    g := &owner.f.group
    host_boundary(g,&owner.keys,&owner.pointer,7,signal)
    publish_input(g)
}

poll_status :: proc "contextless" (_: []int, _: int) -> (rt.Events,int) {
    return {owner.f.services[0].changed},0
}

request :: proc "contextless" (h: int, op: u64, payload: string) -> int {
    s := &owner.f.services[0]
    m := rt.message()
    m^ = {}
    if h == 2 {
        require(op == protocol.INPUT_STATUS && payload == READER_STATUS)
        snap := Reader_Status{observe_input(s),pointer_status(&s.reader.box)}
        bytes := transmute([size_of(snap)]u8)snap
        m.length = u64(copy(m.bytes[:],bytes[:]))
        return 0
    }
    require(h == 1 && op == protocol.INPUT_READ)
    if len(payload) == size_of(Reader_Receipt) {
        // Capture before host_boundary reuses the service message buffer.
        a: Reader_Receipt
        copy((cast(^[size_of(a)]u8)&a)[:],transmute([]u8)payload)
        owner.receipt = a
        owner.receipts += 1
        if owner.blur_on_receipt { interrupt(protocol.HOST_BLUR) }
        if owner.wrong_generation { a.generation -= 1 }
        if owner.wrong_sequence { a.sequence += 1 }
        bytes := transmute([size_of(a)]u8)a
        copy(m.bytes[:],bytes[:])
        owner.receipt_rc = reader_reply(s,m,size_of(a))
        return owner.receipt_rc
    }
    copy(m.bytes[:],transmute([]u8)payload)
    return reader_reply(s,m,u64(len(payload)))
}

start :: proc(t: ^testing.T, x: ^Trial) {
    x^ = {}
    owner = x
    rt.state = {now=123,reset_generation=4,key_result={.Replied,0}}
    rt.request, rt.wait_events = request,poll_status
    route_start(t,&x.f)
    route_aim(t,&x.f,300,505)
    points = x.f.stream
    x.keys, x.pointer = {endpoint=3},{endpoint=5}
    x.session.keys, x.session.status, x.session.route = 1,2,protocol.input_route(0)
    x.session.job.stack.count, x.session.job.stack.jobs[0].phase = 1,.Reading
    x.session.doc = {rows=8,row=7,history={enabled=true,count=40}}
    sync_input(&x.session)
}

// End a real single-byte foreground READ through the unmodified terminal
// reply block spliced below. False means the final status check refused it.
read_one :: proc(x: ^Trial) -> bool {
    if !can_deliver(&x.session) { return false }
    rt.message()^ = {op=protocol.READ,length=1}
    finish_read(&x.session,rt.message())
    return true
}

Cut :: enum { Held, Eligible, Packet, Buffered, Accepted, Settled, Bad_Generation, Bad_Sequence, Abandoned }

@(test)
loss_at_each_delivery_boundary :: proc(t: ^testing.T) {
    x := &fixture
    defer owner = nil
    for cut in Cut {
        start(t,x)
        s := &x.f.services[0]
        r := s.reader
        route_accept(t,&x.f,WHEEL_UP)
        a := route_question(t,&x.f)
        route_key(t,&x.f,28,1)
        // Model the user's Enter by lifecycle, independent of queue labels.
        log := [1]Typing_Entry{{0,3,0,.Held}}
        if cut != .Held {
            route_finish(t,&x.f,&a)
            log[0] = {0,3,2,.Eligible}
            testing.expect(t,r.pending == 2 && r.copied == 0)
            sync_input(&x.session)
        } else {
            testing.expect(t,r.pending == 0 && r.copied == 0 && !reader_pending(r))
        }
        points = x.f.stream
        if cut >= .Packet {
            copy_events(&x.session)
            log[0].phase = .Copied
            testing.expect(t,x.session.packet.count == 2 && r.copied == 2 && x.session.input.count == 0)
        }
        if cut >= .Buffered {
            receive_events(&x.session)
            testing.expect(t,x.session.input.count == 1 && x.session.receipt == 2 && x.receipts == 0)
        }
        if cut >= .Accepted {
            x.blur_on_receipt = cut == .Accepted
            x.wrong_generation, x.wrong_sequence = cut == .Bad_Generation,cut == .Bad_Sequence
            rt.state.abandon = cut == .Abandoned
            testing.expect(t,read_one(x))
            if cut != .Abandoned {
                log[0].phase = .Delivered
                testing.expect(t,x.receipts == 1 && x.receipt == (Reader_Receipt{READER_VERSION,0,3,2}))
                testing.expect(t,x.receipt_rc == (0 if cut == .Settled else abi.DENIED))
            } else { testing.expect(t,x.receipts == 0 && r.pending == 2) }
        }
        if cut == .Settled { testing.expect(t,typing_settle(log[:],0,3,2)) }
        if !x.blur_on_receipt { interrupt(protocol.HOST_BLUR) }
        warn := typing_uncertain(log[:],0,3)
        testing.expectf(t,s.lost == warn && s.active != warn && s.changed && s.generation == 4 &&
                        rt.state.ready[protocol.INPUT_STATUS] && rt.state.ready[protocol.INPUT_ACTION] == warn &&
                        !rt.state.ready[protocol.INPUT_READ] && r.pending == 0 && r.copied == 0,
                        "cut=%v expected_loss=%v actual=%v active=%v",cut,warn,s.lost,s.active)
        testing.expect(t,!finish_points(&points,&x.f.group,&a,x.f.clock+2))
        sync_input(&x.session)
        receive_events(&x.session)
        testing.expect(t,!read_one(x) && !reader_pending(r) && x.session.input.count == 0)
        delivered := log[0].phase >= .Delivered
        testing.expect(t,rt.state.count == int(delivered) && (!delivered || rt.state.sent[0] == 13))
        testing.expect(t,submit_receipt(s,{READER_VERSION,0,3,2}) == abi.DENIED)
        if warn {
            testing.expect(t,next_shortcut(s) == .Input_Lost)
            route_key(t,&x.f,28,1)
            testing.expect(t,!reader_pending(r))
            route_key(t,&x.f,29,1)
            route_key(t,&x.f,27,1)
            testing.expect(t,next_shortcut(s) == .Toggle_Focus && s.reactivate)
            testing.expect(t,select_input(&x.f.group,1,5))
        }
        route_key(t,&x.f,48,1)
        q := route_read(t,&x.f,0)
        testing.expect(t,q.count == 1 && q.events[0].code == 'b' && !reader_pending(&x.f.readers[1]))
    }
}

@(test)
delivered_prefix_does_not_settle_later_typing :: proc(t: ^testing.T) {
    x := &fixture
    defer owner = nil
    for stage in 0..<3 {
        start(t,x)
        s := &x.f.services[0]
        route_key(t,&x.f,30,1)
        receive_events(&x.session)
        route_accept(t,&x.f,WHEEL_UP)
        route_key(t,&x.f,28,1)
        a := route_question(t,&x.f)
        if stage == 2 {
            route_finish(t,&x.f,&a)
            // First wheel published a new mapping. The terminal yields
            // this turn for status, retaining the earlier buffered byte.
            testing.expect(t,!read_one(x) && x.receipts == 0 && x.session.input.count == 1)
        }
        testing.expect(t,read_one(x) && x.receipt.sequence == 1 && x.receipt_rc == 0)
        if stage == 1 { route_finish(t,&x.f,&a) }
        points = x.f.stream
        testing.expect(t,s.reader.pending == (0 if stage == 0 else 3) && s.reader.copied == 0)
        interrupt(protocol.HOST_BLUR)
        testing.expectf(t,s.lost && !s.active && s.action == .Input_Lost && !reader_pending(s.reader),
                        "old receipt hid the suffix, stage=%d",stage)
        testing.expect(t,rt.state.count == 1 && rt.state.sent[0] == 'a')
    }
}

@(test)
interrupted_selection_never_reuses_a_retired_reader :: proc(t: ^testing.T) {
    x := &fixture
    defer owner = nil
    for signal in ([3]int{protocol.HOST_LEAVE,protocol.HOST_BLUR,protocol.HOST_RESET}) {
        for stage in 0..<4 {
            start(t,x)
            s := &x.f.services[0]
            route_key(t,&x.f,30,1)
            receive_events(&x.session)
            if stage != 3 { testing.expect(t,read_one(x)) }
            route_aim(t,&x.f,1020,505)
            route_accept(t,&x.f,LEFT_PRESS)
            a := route_question(t,&x.f)
            if stage == 0 || stage == 2 { route_key(t,&x.f,28,1) }
            if stage != 0 { route_finish(t,&x.f,&a) }
            points = x.f.stream
            interrupt(signal)
            warn := stage != 1
            testing.expectf(t,s.lost == warn && s.active != warn && points.selection == 0 &&
                            s.action == (.Input_Lost if warn else .None),
                            "signal=%d stage=%d lost=%v active=%v",signal,stage,s.lost,s.active)
            testing.expect(t,!finish_points(&points,&x.f.group,&a,x.f.clock+1))
            sync_input(&x.session)
            testing.expect(t,!read_one(x) && !reader_pending(&x.f.readers[1]))
            if !warn {
                route_key(t,&x.f,48,1)
                q := route_read(t,&x.f,0)
                testing.expect(t,q.count == 1 && q.events[0].code == 'b' && q.events[0].generation > 3)
            }
        }
    }
}

@(test)
pointer_leave_preserves_independent_keys_and_pending_read :: proc(t: ^testing.T) {
    x := &fixture
    defer owner = nil
    start(t,x)
    route_key(t,&x.f,42,1)
    route_accept(t,&x.f,WHEEL_UP)
    route_key(t,&x.f,28,1)
    points = x.f.stream
    x.keys = {endpoint=3,request=4,due=478}
    saved := x.keys
    interrupt(protocol.HOST_LEAVE)
    s := &x.f.services[0]
    testing.expect(t,x.keys == saved && rt.state.resets == 0 && s.generation == 3 && s.keys.held[42] && !s.lost)
    route_key(t,&x.f,30,1)
    receive_events(&x.session)
    testing.expect(t,x.session.input.count == 2 && s.reader.pending == 2)
    testing.expect(t,read_one(x) && x.receipts == 0 && s.reader.pending == 2)
    testing.expect(t,read_one(x) && x.receipts == 1 && s.reader.pending == 0)
    testing.expect(t,rt.state.count == 2 && rt.state.sent[0] == 13 && rt.state.sent[1] == 'A')
    rt.state.key_result = {.Replied,abi.WOULD_BLOCK}
    interrupt(protocol.HOST_RESET)
    testing.expect(t,s.active && !s.lost && !s.keys.held[42])
}

// One available sample per copy. Compare each dispatch with the literal
// uncombined path, including edges that arrive after local cancellation.
Margin_State :: enum { Idle, Pressed, Pair_Pressed, Dragging, Clicked }

margin_turn :: proc(t: ^testing.T, x: ^Trial, seq, gen: u64, kind: Event_Kind, y, back: int, state: Margin_State) {
    f, s := &x.f,&x.session
    stamp := u64(f.clock+125_000)
    #partial switch kind {
    case .Button_Down: route_report(t,f,LEFT_PRESS)
    case .Button_Up: route_report(t,f,LEFT_RELEASE)
    case .Absolute: route_report(t,f,route_axis(1,368+y))
    }
    if f.services[0].changed { sync_input(s) }
    receive_events(s)
    want := Input_Event{kind=kind,code=protocol.POINTER_LEFT,point={636,i64(y)},time_ns=stamp,
                        generation=gen,mapping=11,sequence=seq}
    got := route_sample(s.packet.events[0])
    testing.expectf(t,s.packet.count == 1 && s.position == 1 && s.sequence == seq && got == want,
                    "turn=%d count=%d position=%d got=%v want=%v",seq,s.packet.count,s.position,got,want)
    b := s.track.button
    testing.expectf(t,s.doc.history.back == back && b.dragging == (state == .Dragging) &&
                    (b.held != {}) == (state in bit_set[Margin_State]{.Pressed,.Pair_Pressed,.Dragging}) &&
                    (b.previous != {}) == (state in bit_set[Margin_State]{.Clicked,.Pair_Pressed}),
                    "turn=%d expected=%v back=%d got=%v back=%d",seq,state,back,b,s.doc.history.back)
    testing.expect(t,s.active && s.pointer == gen && s.mapping == 11 && f.group.selected == 0 && f.order.last == seq &&
                   !reader_pending(&f.readers[0]) && !reader_pending(&f.readers[1]))
}

@(test)
leave_between_clicks_restarts_the_pair :: proc(t: ^testing.T) {
    x := &fixture
    defer owner = nil
    start(t,x)
    s := &x.session
    s.doc.history.next, s.doc.history.back = 40,20
    route_aim(t,&x.f,906,468)
    margin_turn(t,x,1,1,.Button_Down,100,20,.Pressed)
    margin_turn(t,x,2,1,.Button_Up,100,21,.Clicked)
    points = x.f.stream
    interrupt(protocol.HOST_LEAVE)
    x.f.stream = points
    testing.expect(t,rt.state.ready[s.route.status] && !rt.state.ready[s.route.read])
    sync_input(s)
    testing.expect(t,s.pointer == 0 && s.track == {} && s.doc.history.back == 21)
    route_aim(t,&x.f,906,468)
    // Same pixel, inside the interval. Step once, then reach the limit.
    margin_turn(t,x,3,2,.Button_Down,100,21,.Pressed)
    margin_turn(t,x,4,2,.Button_Up,100,22,.Clicked)
    margin_turn(t,x,5,2,.Button_Down,100,22,.Pair_Pressed)
    margin_turn(t,x,6,2,.Button_Up,100,40,.Idle)
    testing.expect(t,s.doc.revision == 3 && !x.f.readers[0].box.held && x.f.stream.buttons == {})
}

@(test)
line_wrap_during_drag_retires_the_old_range :: proc(t: ^testing.T) {
    x := &fixture
    defer owner = nil
    for wrap in ([2]bool{false,true}) {
        start(t,x)
        s := &x.session
        s.doc = {layout=.Grid,columns=44,rows=8,row=7,history={enabled=true,count=40,next=40,back=20}}
        route_aim(t,&x.f,906,468)
        margin_turn(t,x,1,1,.Button_Down,100,20,.Pressed)
        margin_turn(t,x,2,1,.Absolute,95,21,.Dragging)
        // The 45th column pushes one old row into history. The pinned
        // offset advances once and the old drag loses its local anchor.
        text: [45]u8
        for &c in text { c = 'a' }
        n := 45 if wrap else 44
        testing.expect(t,protocol.encode_line(rt.message(),text[:n],n))
        finish_read(s,rt.message())
        testing.expect(t,s.doc.edit_length == n && s.doc.revision == 2 && s.pointer == 1)
        if wrap {
            testing.expect(t,s.doc.history.count == 41 && term.history_room(&s.doc) == 5 &&
                           s.doc.history.back == 22 && s.track == {})
            margin_turn(t,x,3,1,.Absolute,117,22,.Idle)
        } else {
            testing.expect(t,s.doc.history.count == 40 && term.history_room(&s.doc) == 6 &&
                           s.doc.history.back == 21 && s.track.button.dragging)
            margin_turn(t,x,3,1,.Absolute,117,15,.Dragging)
        }
        back := 22 if wrap else 15
        margin_turn(t,x,4,1,.Button_Up,117,back,.Idle)
        margin_turn(t,x,5,1,.Button_Down,117,back,.Pressed)
        margin_turn(t,x,6,1,.Button_Up,117,back+1,.Clicked)
        testing.expect(t,s.doc.revision == (3 if wrap else 4) &&
                       !x.f.readers[0].box.held && x.f.stream.buttons == {})
    }
}

@(test)
publish_before_wait_and_keep_observation_deadlines :: proc(t: ^testing.T) {
    x := &fixture
    defer owner = nil
    for kind in 0..<6 {
        start(t,x)
        s := &x.f.services[0]
        x.keys = {endpoint=3,request=4,due=100 if kind == 5 else 456}
        x.pointer = {endpoint=5,request=6,due=789}
        early, saved := x.keys,x.pointer
        if kind == 0 {
            route_key(t,&x.f,28,1)
            copy_events(&x.session)
        }
        b := protocol.Key_Batch{generation=3}
        b.keys[0] = {42,1}
        if kind == 1 { b.keys[0] = {28,1} }
        testing.expect(t,protocol.encode_keys(&rt.state.key_reply,&b,1))
        b.keys[0], b.keys[1] = {42,0},{30,2}
        if kind == 2 { b.keys[1] = {28,1} }
        testing.expect(t,protocol.encode_keys(&rt.state.reset_reply,&b,2))
        if kind == 4 { rt.state.key_result = {.Rejected,abi.CANCELLED} }
        if kind == 5 { rt.state.key_result = {.Replied,abi.WOULD_BLOCK} }
        interrupt(protocol.HOST_BLUR)
        testing.expectf(t,rt.state.saw_status && rt.state.deadline == early.due && rt.state.late == (kind == 5) &&
                        x.keys.request == 0 && x.pointer == saved && rt.state.resets == 1,
                        "kind=%d status_at_wait=%v due=%d",kind,rt.state.saw_status,rt.state.deadline)
        testing.expect(t,s.lost == (kind < 3) && s.generation == 4 && !reader_pending(s.reader))
    }
}

edge :: proc(t: ^testing.T, x: ^Trial, key: protocol.Key, generation: u64) {
    b := protocol.Key_Batch{generation=generation}
    b.keys[0] = key
    m: abi.Message
    testing.expect(t,protocol.encode_keys(&m,&b,1) &&
                   input_reports(&x.f.services[0],&m,false,123,&points.recovery))
}

answer_barrier :: proc(x: ^Trial, barrier: protocol.Point_Barrier, spent: u8 = 1) {
    state := protocol.Point_State{protocol.POINT_BARRIER_VERSION,barrier,0,1,spent}
    bytes := transmute([size_of(state)]u8)state
    rt.state.pointer_reply = {op=protocol.POINTER_READ,length=size_of(state)}
    copy(rt.state.pointer_reply.bytes[:],bytes[:])
    point_turn(&x.f.group,&x.pointer,true)
}

@(test)
confirmation_cannot_cross_loss_but_committed_resume_survives :: proc(t: ^testing.T) {
    x := &fixture
    defer owner = nil
    for invitation in ([2]Pointer_Notice{.Resume,.Spare}) {
        start(t,x)
        r := &points.recovery
        if invitation == .Spare { x.pointer = {} }
        r.spent = true
        notice(&points,invitation)
        old := r.cue
        testing.expect(t,acknowledge_invitation(r,old))
        finish_key_check(r)
        edge(t,x,{87,1},3)
        testing.expect(t,r.pressed)
        interrupt(protocol.HOST_BLUR)
        testing.expect(t,r.cue.state == invitation && !r.pressed && !r.confirmed && r.spent &&
                       !acknowledge_invitation(r,old) && x.f.services[0].active)
        if invitation == .Resume {
            testing.expect(t,submit_input(&x.pointer,protocol.POINTER_READ,barrier=.Flush) == 0)
            answer_barrier(x,.Flush)
        }
        testing.expect(t,r.cue.state == invitation && acknowledge_invitation(r,r.cue))
        finish_key_check(r)
        edge(t,x,{87,0},4)
        edge(t,x,{87,1},3)
        edge(t,x,{87,0},3)
        testing.expect(t,!r.confirmed && r.armed)
        edge(t,x,{87,1},4)
        edge(t,x,{87,0},4)
        testing.expect(t,r.confirmed && !r.armed && r.cue.state == invitation)
        if invitation == .Spare { continue }
        testing.expect(t,submit_input(&x.pointer,protocol.POINTER_READ,barrier=.Resume) == 0)
        saved := x.pointer
        rt.state.reset_generation = 5
        interrupt(protocol.HOST_RESET)
        edge(t,x,{30,1},5)
        testing.expect(t,x.pointer == saved && r.confirmed)
        answer_barrier(x,.Resume)
        testing.expect(t,r.cue.state == .Normal && r.spent && !r.confirmed && x.pointer.request == 0)
        q := route_read(t,&x.f,0)
        testing.expect(t,q.count == 1 && q.events[0].code == 'a' && q.events[0].generation == 5)
    }
}

@(test)
notice_answer_follows_old_read_and_flush_in_one_slot :: proc(t: ^testing.T) {
    x := &fixture
    defer owner = nil
    start(t,x)
    route_accept(t,&x.f,WHEEL_UP)
    route_key(t,&x.f,28,1)
    points = x.f.stream
    x.pointer = {endpoint=5,request=6,due=789}
    saved := x.pointer
    rt.state.retry_turn, rt.state.signal = 1,0x80|protocol.HOST_BLUR
    x.signal = rt.invoke(abi.SYS_IN,17)
    interrupt(x.signal)
    advance_notice(x)
    testing.expect(t,x.signal == rt.state.signal && rt.state.ack == 0 && x.pointer == saved &&
                   x.f.services[0].lost && !x.flushing && rt.state.ready[protocol.INPUT_STATUS])
    // Stale ordinary reply is unusable even if collected after the notice.
    point_turn(&x.f.group,&x.pointer,true)
    testing.expect(t,x.pointer.request == 0 && points.count == 0 && rt.state.ack == 0)
    advance_notice(x)
    testing.expect(t,x.flushing && x.pointer.request == 6 && x.pointer.barrier == .Flush &&
                   x.pointer.due == rt.state.now+POINT_LIMIT_NS && rt.state.ack == 0)
    answer_barrier(x,.Flush,0)
    advance_notice(x)
    testing.expect(t,x.signal == 0 && !x.flushing && rt.state.ack == rt.state.signal &&
                   x.pointer.request == 0 && x.f.services[0].lost && !x.f.services[0].active)
}

@(test)
loss_during_invitation_check_requires_fresh_confirmation :: proc(t: ^testing.T) {
    x := &fixture
    defer owner = nil
    for committed_key in ([2]bool{false,true}) {
        start(t,x)
        r := &points.recovery
        notice(&points,.Spare)
        x.pointer = {}
        shown := r.cue
        testing.expect(t,acknowledge_invitation(r,shown))
        if committed_key {
            finish_key_check(r)
            edge(t,x,{87,1},3)
            edge(t,x,{87,0},3)
            testing.expect(t,r.confirmed)
        } else {
            x.keys = {endpoint=3,request=4,due=688,snapshot=true}
            b := protocol.Key_Batch{generation=3}
            b.keys[0], b.keys[1] = {87,1},{87,0}
            testing.expect(t,protocol.encode_keys(&rt.state.key_reply,&b,2))
        }
        interrupt(protocol.HOST_RESET)
        testing.expect(t,x.f.services[0].active && !x.f.services[0].lost && r.cue.state == .Spare &&
                       !r.confirmed && !r.checking_keys && !r.armed && !acknowledge_invitation(r,shown))
        if !committed_key { testing.expect(t,rt.state.deadline == 688 && x.keys.request == 0) }
        testing.expect(t,acknowledge_invitation(r,r.cue))
        finish_key_check(r)
        edge(t,x,{87,1},4)
        edge(t,x,{87,0},4)
        testing.expect(t,r.confirmed)
    }
}

@(test)
host_reports_deliberate_typing_before_guest_admission :: proc(t: ^testing.T) {
    x := &fixture
    defer owner = nil
    start(t,x)
    s := &x.f.services[0]
    testing.expect(t,s.active && !s.lost && s.reader.pending == 0)
    interrupt(0x80|protocol.HOST_UNSENT|protocol.HOST_BLUR)
    testing.expect(t,s.lost && !s.active && s.action == .Input_Lost && s.generation == 4)
}

COUNT :: protocol.KEY_RING
Ring :: struct { drains: int }
// This replay only sends interruption notices. Never silently grant
// capacity if a probe unexpectedly reaches the parked keyboard.
key_room :: proc "contextless" (_: ^Ring) -> bool { intrinsics.trap() }
read_keys :: proc "contextless" (ring: ^Ring, dst: []protocol.Key) -> int {
    if len(dst) == 0 { ring.drains += 1; return 0 }
    dst[0] = {88,1 if rt.state.retry_turn%2 == 0 else 0}
    return 1
}

@(test)
parked_keyboard_acknowledges_exact_notice_before_retry :: proc(t: ^testing.T) {
    for kind in ([3]int{protocol.HOST_LEAVE,protocol.HOST_BLUR,protocol.HOST_RESET}) {
        rt.state = {signal=64|kind}
        ring: Ring
        testing.expect(t,await_retry(&ring,16))
        testing.expect(t,rt.state.ack == 64|kind)
        testing.expect(t,rt.state.retry_turn == (1 if kind == protocol.HOST_LEAVE else 3))
        testing.expect(t,ring.drains == (2 if kind == protocol.HOST_LEAVE else 3))
    }
}
'''


def notice_step():
    # Reuse the live owner's exact flush / SYS_OUT sequence. Run a single
    # iteration between completions without entering the endless service loop.
    source = declaration("device_input.odin", "live_input")
    first = source.index("\t\t\tif signal > 0 && pointer.request == 0 {")
    end = source.index("\t\t\tif signal == 0 && spare > 0", first)
    return ('advance_notice :: proc "contextless" (x: ^Trial) {\n'
            '    g, window := &x.f.group,17\n'
            '    pointer, signal, flushing := x.pointer,x.signal,x.flushing\n'
            + source[first:end] +
            '    x.pointer, x.signal, x.flushing = pointer,signal,flushing\n}\n')


def foreground_reply():
    source = (COMPOSITOR / "terminal_session.odin").read_text()
    first = source.index("\t\tline_edit := m.op == protocol.LINE_EDIT")
    last = "\n\t\trt.reply(status)\n"
    end = source.index(last, first) + len(last)
    return ('finish_read :: proc "contextless" (s: ^Session, m: ^abi.Message) {\n'
            '\tfor once := true; once; once = false {\n' + source[first:end] + '\t}\n}\n')


def main():
    with tempfile.TemporaryDirectory(prefix="input-interrupt-") as folder:
        root = Path(folder)
        for path in COMPOSITOR.glob("*.odin"):
            (root / path.name).symlink_to(path)
        (root / "transport").mkdir()
        (root / "transport/mock.odin").write_text(TRANSPORT)
        bodies = [declaration("foreground.odin", "Foreground")]
        for name in ("Session", "suspend_input", "sync_input", "input_current", "copy_events", "receive_events", "can_deliver"):
            bodies.append(declaration("terminal_session.odin", name))
        for name in ("Device_Input", "forget_read", "revoke_points", "host_boundary",
                     "lose_points", "submit_input", "collect_input", "start_points", "point_turn"):
            bodies.append(declaration("device_input.odin", name))
        for name in ("reset_keys", "publish_input"):
            bodies.append(declaration("boot_input.odin", name))
        for name in ("retry_edge", "await_retry"):
            bodies.append(declaration("../keyboard/main.odin", name))
        bodies.extend((foreground_reply(), notice_step()))
        (root / "interrupt_test.odin").write_text(REPLAY + "\n".join(bodies))
        names = re.findall(r"@\(test\)\s+(\w+) ::", REPLAY)
        assert len(names) == 12
        return subprocess.run([
            "odin", "test", str(root), "-collection:os=shared", "-define:GPU_GRID=true",
            "-define:OFFLINE_KIT=true", "-define:ODIN_TEST_THREADS=1",
            "-define:ODIN_TEST_NAMES=" + ",".join(names),
            "-define:ODIN_TEST_RANDOM_SEED=7", f"-out:{root / 'interrupt'}",
        ]).returncode


if __name__ == "__main__":
    raise SystemExit(main())
