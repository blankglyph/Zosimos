"""Host replay of ordering and cancellation during paired terminal dispatch. No guest or disk.

Stage the named freestanding declarations verbatim alongside the host package.
Substitute a synchronous test transport at the rt import, with scripted device, READ
and receipt boundaries. One thread owns the fixture and message buffer. Run from the repository root.
"""
from pathlib import Path
import re
import r3_layout as mem
import subprocess
import tempfile


COMPOSITOR = Path("user/compositor").resolve()


def declaration(source, name):
    text = (COMPOSITOR / source).read_text()
    start = re.search(rf"^(\t*){name} :: (proc|struct) ", text, re.M)
    if not start:
        raise ValueError(f"Missing {source} declaration for {name}")
    end = text.index("\n" + start[1] + "}\n", start.end())
    return text[start.start():end + len(start[1]) + 3]


TRANSPORT = r'''package transport
import "os:abi"
import "os:protocol"
import "base:intrinsics"

exit :: proc "contextless" (_: int) -> ! { intrinsics.trap() }
close :: proc "contextless" (_: int) {}
monotonic_ns :: proc "contextless" () -> int { return 1 }
published: bool
wait_until :: proc "contextless" (_: []int, _: int) -> (Events,int) {
    published = changed && !readable
    return {},0
}
collect :: proc "contextless" (_: int, _: bool) -> (abi.Request_Result,int) { return {.Replied,0},0 }
try_reply: proc "contextless" (int) -> int
Events :: struct { changed: bool }
reply: abi.Message
request: proc "contextless" (int,u64,string) -> int
wait_events: proc "contextless" ([]int,int) -> (Events,int)
message :: proc "contextless" () -> ^abi.Message { return &reply }
is_ready :: proc "contextless" (ev: ^Events, h: int) -> bool { return ev.changed && h == 2 }
is_closed :: proc "contextless" (_: ^Events, _: int) -> bool { return false }
changed, readable: bool
set_ready :: proc "contextless" (op: u64, level: bool) -> int {
    route := protocol.input_route(0)
    if op == route.status { changed = level }
    if op == route.read { readable = level }
    return 0
}
'''

REPLAY = r'''package compositor
import "base:intrinsics"
import "core:testing"
import "core:fmt"
import "os:abi"
import "os:protocol"
import term "os:terminal"
import rt "transport"

#assert(abi.OFFLINE_KIT)
SCREEN_READ :: protocol.SCREEN_READ
require :: proc "contextless" (ok: bool) { if !ok { intrinsics.trap() } }
unbind_keys :: proc "contextless" (_: ^Session) { intrinsics.trap() }

R3_Trial :: struct {
	order: Event_Order,
	readers: [2]Reader,
	services: [2]Input_Service,
	group: Input_Group,
	areas: [2]Surface,
	scene: Pointer_Scene,
	cursor: Scene_Point,
	clock: int,
	last: [2]u64,
}

r3_start :: proc(t: ^testing.T, f: ^R3_Trial, focus := 0, absolute := true) {
	f^, points = {clock=1}, {}
	rects, ok := grid_areas({true,true},{1920,1080})
	testing.expect(t,ok)
	for &s,i in f.services {
		f.areas[i] = {area=rects[i],visible=true}
		f.readers[i] = {order=&f.order,scroll=true}
		s = {generation=3,reader=&f.readers[i],active=i==focus,focused=i==focus}
	}
	f.group = {targets=f.services[:],desktop=1,scene=2,selected=focus}
	f.scene = {surfaces=f.areas[:],windows={last=12,ids={11,12}},header=64,layouts={11,12}}
	m := abi.Message{op=protocol.POINTER_READ}
	testing.expect(t,accept_points(&points,int(absolute),&m,1,&f.group))
}

r3_accept :: proc(t: ^testing.T, f: ^R3_Trial, changes: ..protocol.Pointer_Change) {
	f.clock += 125_000
	m := abi.Message{op=protocol.POINTER_READ}
	for e,i in changes {
		bytes := transmute([size_of(e)]u8)e
		copy(m.bytes[i*size_of(e):],bytes[:])
		m.length += size_of(e)
	}
	testing.expect(t,accept_points(&points,int(points.absolute),&m,f.clock,&f.group))
}

r3_question :: proc(t: ^testing.T, f: ^R3_Trial) -> Point_Answer {
	q: Point_Question
	a: Point_Answer
	testing.expect(t,ask_scene(&points,&f.group,f.clock,&q))
	testing.expect(t,resolve_points(&f.cursor,{1920,1080},&f.scene,7,&q,&a))
	return a
}

r3_finish :: proc(t: ^testing.T, f: ^R3_Trial, a: ^Point_Answer) {
	testing.expect(t,finish_points(&points,&f.group,a,f.clock+1))
	// The fixture explicitly confirms the cursor after this question.
	f.cursor.shown = f.cursor.last
}

r3_report :: proc(t: ^testing.T, f: ^R3_Trial, changes: ..protocol.Pointer_Change) {
	r3_accept(t,f,..changes)
	a := r3_question(t,f)
	r3_finish(t,f,&a)
}

r3_axis :: proc(axis: u16, pixel: int) -> protocol.Pointer_Change {
	end := 1919 if axis == 0 else 1079
	return {3,axis,u32((pixel*32767+end/2)/end)}
}

r3_aim :: proc(t: ^testing.T, f: ^R3_Trial, x,y: int) {
	r3_report(t,f,r3_axis(0,x),r3_axis(1,y))
	testing.expect(t,f.cursor.shown.pixel == {u32(x),u32(y)})
}

r3_key :: proc(t: ^testing.T, f: ^R3_Trial, code, value: u16) {
	f.clock += 125_000
	s := &f.services[f.group.selected]
	b := protocol.Key_Batch{generation=s.generation}
	b.keys[0] = {code,value}
	m: abi.Message
	testing.expect(t,protocol.encode_keys(&m,&b,1) && input_reports(s,&m,false,f.clock,&points.recovery))
}

points: Point_Stream
source: ^Input_Service
sent, confirmed: int
abandon, defer_ack: bool
delayed: Reader_Receipt
discard: protocol.Key

reset_keys :: proc "contextless" (endpoint: int, snapshot := false) -> int {
    require(endpoint == 9 && snapshot)
    rt.message()^ = {}
    if discard != {} {
        batch := protocol.Key_Batch{generation=source.generation}
        batch.keys[0] = discard
        require(protocol.encode_keys(rt.message(),&batch,1))
    }
    return int(source.generation)+1
}

poll :: proc "contextless" (handles: []int, timeout: int) -> (rt.Events,int) {
    require(len(handles) == 2 && handles[0] == 2 && handles[1] == 1 && timeout == 0)
    return {source.changed},0
}

send :: proc "contextless" (rc: int) -> int {
    require(rc == 0 && rt.message().length == 1)
    if abandon { return abi.ABANDONED }
    sent += 1
    return 0
}

ack :: proc "contextless" (a: Reader_Receipt) -> int {
    token := transmute([size_of(a)]u8)a
    m := rt.message()
    copy(m.bytes[:],token[:])
    return reader_reply(source,m,size_of(a))
}

call :: proc "contextless" (handle: int, op: u64, payload: string) -> int {
    m := rt.message()
    m^ = {}
    if handle == 1 && op == protocol.INPUT_READ {
        if len(payload) == size_of(Reader_Receipt) {
            require(sent > confirmed)
            copy((cast(^[size_of(delayed)]u8)&delayed)[:],transmute([]u8)payload)
            if defer_ack { return abi.DENIED }
            rc := ack(delayed)
            if rc == 0 { confirmed += 1 }
            return rc
        }
        copy(m.bytes[:],transmute([]u8)payload)
        return reader_reply(source,m,u64(len(payload)))
    }
    require(handle == 2 && op == protocol.INPUT_STATUS && payload == READER_STATUS)
    snapshot := Reader_Status{observe_input(source),pointer_status(&source.reader.box)}
    data := transmute([size_of(snapshot)]u8)snapshot
    m.length = u64(copy(m.bytes[:],data[:]))
    return 0
}

setup :: proc(t: ^testing.T, f: ^R3_Trial, s: ^Session) {
    rt.request, rt.wait_events, rt.try_reply = call,poll,send
    r3_start(t,f)
    sent, confirmed, abandon, defer_ack, delayed, discard = 0,0,false,false,{},{}
    s^ = {keys=1,status=2,route=protocol.input_route(0)}
    s.job.stack.count, s.job.stack.jobs[0].phase = 1,.Reading
    s.doc = {rows=8,row=7,history={enabled=true,count=40}}
    sync_input(s)
    testing.expect(t,s.active && s.generation == 3)
}

boundary :: proc(f: ^R3_Trial, signal: int, key := protocol.Key{}) {
    keys, mouse: Device_Input
    if key != {} {
        keys.request, keys.due = 4,10
        batch := protocol.Key_Batch{generation=source.generation}
        batch.keys[0] = key
        require(protocol.encode_keys(rt.message(),&batch,1))
    }
    host_boundary(&f.group,&keys,&mouse,9,signal)
    require(keys.request == 0)
}

@(test)
storage :: proc(t: ^testing.T) {
    #assert(size_of(Reader_Receipt) == 24 && size_of(Reader_Packet) == 320)
    #assert(size_of(term.Queue) == 528 && size_of(Session{}.receipt) == size_of(u64))
    #assert(offset_of(Session,receipt) == offset_of(Session,sequence)+8)
    #assert(offset_of(Session,packet) == offset_of(Session,receipt)+8)
    #assert(offset_of(Session,position) == offset_of(Session,packet)+size_of(Reader_Packet))
    fmt.println("Session bytes",size_of(Session),"alignment",align_of(Session),
                "queue offset",offset_of(Session,input),"receipt",offset_of(Session,receipt),
                "packet",offset_of(Session,packet),"position",offset_of(Session,position),
                "track",offset_of(Session,track),"reader",size_of(Reader),"service",size_of(Input_Service))
}

Stage :: enum { Queued, Copied, Local, Partial, Abandoned, Late, Success, Leave }

@(test)
delivery :: proc(t: ^testing.T) {
    for stage in Stage {
        f: R3_Trial
        s: Session
        source = &f.services[0]
        defer source = nil
        setup(t,&f,&s)
        r := source.reader
        if stage == .Partial { reader_key(source,'a',false,2) }
        reader_key(source,13,false,3)
        seq := r.pending
        token := Reader_Receipt{READER_VERSION,0,3,seq}
        testing.expect(t,seq > 0 && r.copied == 0 && ack(token) == abi.DENIED)
        if stage != .Queued {
            copy_events(&s)
            testing.expect(t,s.input.count == 0 && r.pending == seq && r.copied == seq)
        }
        if stage > .Copied {
            receive_events(&s)
            testing.expect(t,can_deliver(&s) && s.receipt == seq && s.input.bytes[s.input.count-1] == 13)
        }
        if stage >= .Partial && stage != .Leave {
            abandon, defer_ack = stage == .Abandoned,stage == .Late
            rt.message()^ = {op=protocol.READ,length=1}
            hand_off(&s,rt.message())
            if stage == .Partial {
                testing.expect(t,s.input.count == 1 && s.receipt == seq && rt.message().bytes[0] == 'a')
            }
            testing.expect(t,sent == int(stage == .Late || stage == .Success) && confirmed == int(stage == .Success))
            if sent > 0 { testing.expect(t,delayed == token) }
            testing.expect(t,(r.pending == 0 && r.copied == 0) == (stage == .Success))
        }
        if stage == .Leave {
            boundary(&f,protocol.HOST_LEAVE)
            testing.expect(t,source.active && r.pending == seq && source.generation == 3 && can_deliver(&s))
            continue
        }
        boundary(&f,protocol.HOST_BLUR)
        lost := stage != .Success
        testing.expectf(t,source.generation == 4 && source.lost == lost && source.active != lost &&
                        source.changed && (source.action == .Input_Lost) == lost,"stage=%v",stage)
        testing.expect(t,r.pending == 0 && r.copied == 0 && ack(token) == abi.DENIED)
        sync_input(&s)
        receive_events(&s)
        testing.expect(t,!can_deliver(&s) && s.receipt == 0 && s.input.count == 0 && s.active != lost)
        if lost {
            testing.expect(t,next_shortcut(source) == .Input_Lost && bind_input(source,5,true) && !source.active)
            input_key(source,{5,{29,1}},100)
            input_key(source,{5,{27,1}},101)
            testing.expect(t,next_shortcut(source) == .Toggle_Focus && bind_input(source,6,true))
            sync_input(&s)
            input_key(source,{3,{28,1}},102)
            input_key(source,{6,{30,1}},103)
            receive_events(&s)
            testing.expect(t,ack(token) == abi.DENIED && can_deliver(&s) && s.input.count == 1 &&
                             s.input.bytes[0] == 'a' && r.copied > seq && r.pending == r.copied)
        }
    }
}

@(test)
in_flight :: proc(t: ^testing.T) {
    for reset in ([2]bool{false,true}) {
        for key in ([3]protocol.Key{{28,1},{28,2},{42,1}}) {
            f: R3_Trial
            s: Session
            source = &f.services[0]
            defer source = nil
            setup(t,&f,&s)
            rt.published, rt.changed, rt.readable = false,false,false
            if reset { discard = key }
            boundary(&f,protocol.HOST_BLUR,{} if reset else key)
            when #config(R3_ORDERED,false) {
                if !reset { testing.expect(t,rt.published) }
            }
            testing.expect(t,source.lost == (key == protocol.Key{28,1}) && source.generation == 4)
        }
    }
}

@(test)
older_receipt :: proc(t: ^testing.T) {
    f: R3_Trial
    s: Session
    source = &f.services[0]
    defer source = nil
    setup(t,&f,&s)
    reader_key(source,'a',false,2)
    receive_events(&s)
    token := Reader_Receipt{READER_VERSION,0,3,s.receipt}
    reader_key(source,13,false,3)
    newer := source.reader.pending
    testing.expect(t,can_deliver(&s) && newer > token.sequence)
    rt.message()^ = {op=protocol.READ,length=1}
    hand_off(&s,rt.message())
    testing.expect(t,confirmed == 1 && ack(token) == abi.DENIED && source.reader.pending == newer)
    receive_events(&s)
    testing.expect(t,can_deliver(&s) && s.input.bytes[s.input.head] == 13 && ack(token) == abi.DENIED)
    boundary(&f,protocol.HOST_BLUR)
    testing.expect(t,!can_deliver(&s) && source.lost && !s.active && s.receipt == 0)
}

PRESS :: protocol.Pointer_Change{1,protocol.POINTER_LEFT,1}
WHEEL :: protocol.Pointer_Change{2,protocol.POINTER_WHEEL,1}

@(test)
selecting :: proc(t: ^testing.T) {
    for issued in ([2]bool{false,true}) {
        for x in ([2]int{300,1020}) {
            f: R3_Trial
            s: Session
            source = &f.services[0]
            defer source = nil
            setup(t,&f,&s)
            r3_aim(t,&f,x,505)
            r3_accept(t,&f,PRESS)
            a: Point_Answer
            if issued { a = r3_question(t,&f) }
            r3_key(t,&f,28,1)
            r := source.reader
            testing.expectf(t,r.box.queues[.Keys].count == 1 && !reader_pending(r),"premature readiness x=%d issued=%v",x,issued)
            receive_events(&s)
            testing.expectf(t,!can_deliver(&s) && r.copied == 0,"premature foreground Enter x=%d issued=%v",x,issued)
            if !issued { a = r3_question(t,&f) }
            r3_finish(t,&f,&a)
            if x == 1020 {
                testing.expect(t,points.selection == 12 && !source.active && !reader_pending(r) &&
                                 r.pending == 0 && r.copied == 0 && !reader_pending(&f.readers[1]))
            } else {
                testing.expect(t,reader_pending(r) && r.pending > 0)
                receive_events(&s)
                testing.expect(t,can_deliver(&s) && s.input.count == 1 && s.input.bytes[0] == 13)
            }
        }
    }
}

@(test)
delayed_wheel :: proc(t: ^testing.T) {
    f: R3_Trial
    s: Session
    source = &f.services[0]
    defer source = nil
    setup(t,&f,&s)
    r3_aim(t,&f,300,505)
    r3_accept(t,&f,WHEEL)
    a := r3_question(t,&f)
    r3_key(t,&f,30,1)
    r3_key(t,&f,28,1)
    receive_events(&s)
    testing.expect(t,can_deliver(&s) && s.input.count == 1 && s.input.bytes[0] == 'a')
    testing.expect(t,!reader_pending(source.reader) && source.reader.box.queues[.Keys].count == 1)
    r3_finish(t,&f,&a)
    sync_input(&s)
    receive_events(&s)
    testing.expect(t,s.packet.count == 2 && s.packet.events[0].kind == u16(Event_Kind.Wheel) &&
                     s.packet.events[1].code == 13 && s.packet.events[1].sequence > s.packet.events[0].sequence &&
                     s.input.count == 2 && s.doc.history.back == 0 && source.reader.pending == s.receipt)
}

@(test)
interrupted_wait :: proc(t: ^testing.T) {
    f: R3_Trial
    s: Session
    source = &f.services[0]
    defer source = nil
    setup(t,&f,&s)
    r3_aim(t,&f,1020,505)
    r3_accept(t,&f,PRESS)
    r3_key(t,&f,28,1)
    testing.expect(t,!reader_pending(source.reader))
    boundary(&f,protocol.HOST_BLUR)
    testing.expect(t,source.lost && !source.active && source.action == .Input_Lost &&
                     !reader_pending(source.reader) && points.count == 0)
}

@(test)
held_capacity :: proc(t: ^testing.T) {
    f: R3_Trial
    s: Session
    source = &f.services[0]
    defer source = nil
    setup(t,&f,&s)
    r3_aim(t,&f,1020,505)
    for i in 0..<EVENT_FLOOR { reader_wheel(source,11,u64(i+1),1) }
    sync_input(&s)
    r3_accept(t,&f,PRESS)
    r := source.reader
    for i in 0..<R3_KEYS {
        reader_key(source,13,false,50+i)
    }
    testing.expect(t,!source.lost && r.box.queues[.Keys].count == R3_KEYS &&
                     r.box.queues[.Pointer].count == EVENT_FLOOR)
    other := &f.services[1]
    for i in 0..<9 {
        reader_wheel(other,12,u64(500+i),1)
        observe_input(other)
        p := pointer_status(&other.reader.box)
        req := Reader_Request{READER_VERSION,1,3,p.generation,p.layout}
        m: abi.Message
        bytes := transmute([size_of(req)]u8)req
        copy(m.bytes[:],bytes[:])
        packet: Reader_Packet
        testing.expect(t,reader_reply(other,&m,size_of(req)) == 0 && decode_reader(req,0,&m,&packet) &&
                         packet.count == 1 && packet.events[0].mapping == 12)
    }
    testing.expect(t,f.order.last == EVENT_FLOOR+9)
    reader_key(source,13,false,600)
    testing.expect(t,source.lost && !source.active && !reader_pending(r) && r.pending == 0 &&
                     r.copied == 0 && !other.lost && !reader_pending(other.reader))
}

@(test)
retained_prefix :: proc(t: ^testing.T) {
    f: R3_Trial
    s: Session
    source = &f.services[0]
    defer source = nil
    setup(t,&f,&s)
    r3_aim(t,&f,300,505)
    // Prime a full wrap in every circular array, then hold across the wrap.
    for i in 0..<R3_KEYS-2 {
        reader_key(source,'a',false,2+i)
        receive_events(&s)
        testing.expect(t,can_deliver(&s))
        rt.message()^ = {op=protocol.READ,length=1}
        hand_off(&s,rt.message())
    }
    reader_key(source,'b',false,300)
    r3_accept(t,&f,PRESS)
    a := r3_question(t,&f)
    reader_key(source,13,false,400)
    reader_key(source,'z',false,401)
    reader_key(source,'x',true,402)
    receive_events(&s)
    ok := can_deliver(&s) && s.input.count == 1 && s.input.bytes[s.input.head] == 'b'
    testing.expect(t,ok && !reader_pending(source.reader) && source.reader.box.queues[.Keys].count == 2)
    if !ok { return }
    rt.message()^ = {op=protocol.READ,length=1}
    hand_off(&s,rt.message())
    testing.expect(t,confirmed == R3_KEYS-1 && source.reader.copied == 0)
    r3_finish(t,&f,&a)
    receive_events(&s)
    testing.expect(t,can_deliver(&s) && s.input.count == 2 && s.input.bytes[s.input.head] == 13 &&
                     s.input.bytes[s.input.head+1] == 'z' && s.receipt == source.reader.pending &&
                     source.reader.pending == source.reader.copied && s.receipt == R3_KEYS+1)
    boundary(&f,protocol.HOST_BLUR)
    testing.expect(t,!can_deliver(&s) && source.lost)
}

@(test)
delayed_mixes :: proc(t: ^testing.T) {
    for demand in ([6][2]int{{52,44},{44,54},{50,68},{70,22},{58,38},{38,58}}) {
        f: R3_Trial
        s: Session
        source = &f.services[0]
        defer source = nil
        setup(t,&f,&s)
        r3_aim(t,&f,300,505)
        r := source.reader
        k,p := demand[0],demand[1]
        for i in 0..<p { reader_wheel(source,11,u64(i+1),1) }
        sync_input(&s)
        r3_accept(t,&f,PRESS)
        a := r3_question(t,&f)
        for i in 0..<k { reader_key(source,13 if i == 0 else 'a',false,100+i) }
        // The caller may rebind the next wheel after a generation overflows.
        eligible := p%(R3_POINTER+1)
        testing.expect(t,r.box.queues[.Pointer].losses == u64(p/(R3_POINTER+1)))
        lost := k > R3_KEYS || R3_POOL && k+eligible > EVENT_CAPACITY
        if lost { eligible = 0 }
        testing.expect(t,source.lost == lost && r.box.queues[.Pointer].count == eligible &&
                         r.box.queues[.Keys].count == (0 if lost else k))
        for i in 0..<(eligible+5)/6 { receive_events(&s) }
        testing.expect(t,s.doc.history.back == min(40,eligible))
        testing.expect(t,s.input.count == 0 && !reader_pending(r) && r.copied == 0)
        r3_finish(t,&f,&a)
        if !lost {
            sync_input(&s)
            for i in 0..<(k+5)/6 { receive_events(&s) }
            testing.expect(t,s.input.count == k && can_deliver(&s) && s.input.bytes[0] == 13 &&
                             s.receipt != 0 && s.receipt == r.pending && r.copied == r.pending)
        }
        fmt.println("mix",k,p,"retained wheel",eligible,"keyboard bytes",s.input.count,
                    "warning",source.lost,"key losses",r.box.queues[.Keys].losses,
                    "wheel losses",r.box.queues[.Pointer].losses)
    }
}

@(test)
held_after_receipt :: proc(t: ^testing.T) {
    for answered in ([2]bool{false,true}) {
        f: R3_Trial
        s: Session
        source = &f.services[0]
        defer source = nil
        setup(t,&f,&s)
        r3_aim(t,&f,1020,505)
        reader_key(source,'a',false,2)
        receive_events(&s)
        r3_accept(t,&f,PRESS)
        r3_key(t,&f,28,1)
        testing.expect(t,can_deliver(&s))
        rt.message()^ = {op=protocol.READ,length=1}
        hand_off(&s,rt.message())
        r := source.reader
        testing.expect(t,confirmed == 1 && !reader_pending(r) && r.copied == 0 && r.pending == 0)
        if answered {
            a := r3_question(t,&f)
            r3_finish(t,&f,&a)
            testing.expect(t,!source.active && points.selection == 12 && !reader_pending(r))
        }
        boundary(&f,protocol.HOST_BLUR)
        sync_input(&s)
        testing.expect(t,source.lost && !s.active && !can_deliver(&s) && points.selection == 0 &&
                         source.action == .Input_Lost && !reader_pending(&f.readers[1]))
    }
}

@(test)
full_independent_status :: proc(t: ^testing.T) {
    f: R3_Trial
    s: Session
    source = &f.services[0]
    defer source = nil
    setup(t,&f,&s)
    for i in 0..<R3_KEYS { reader_key(source,13,false,i+1) }
    publish_input(&f.group)
    testing.expect(t,rt.readable && !rt.changed)
    input_key(source,{3,{29,1}},300)
    input_key(source,{3,{46,1}},301)
    publish_input(&f.group)
    testing.expect(t,rt.changed && rt.readable && observe_input(source).cancel == 1)
    publish_input(&f.group)
    testing.expect(t,!rt.changed && rt.readable)
    input_key(source,{3,{27,1}},302)
    publish_input(&f.group)
    testing.expect(t,rt.changed && !rt.readable && !source.active && source.reader.pending == 0 &&
                     source.reader.copied == 0 && next_shortcut(source) == .Toggle_Focus)
}
'''


def rings(name,n):
    """Compile exactly the sweep's circular arrays under the real reader API.

    Substitute queue operations, including the reader's chain walk for
    deferred keys. Preserve targeting, translation, receipt and host logic.
    """
    layout = mem.expected(n)
    budget = layout['inbox'].size
    k,p,_,size = mem.split(name,n,budget-layout['header'].size)
    key = 'Key' if size == 32 else 'E'
    fixture = Path('tools/r3_queue.odin').read_text()
    code = fixture[fixture.index('Key :: struct'):fixture.index('// Allocate the entire budget')]
    code += fixture[fixture.index('pack :: proc'):fixture.index('// Explicit common allowance')]
    code = code.replace(':: proc(', ':: proc "contextless" (').replace('assert(', 'require(')
    code = code.replace('previous: Point,', 'previous: gesture.Point,')
    aliases = ('EVENT_FLOOR EVENT_BURST EVENT_CAPACITY EDGE_RESERVE Event_Order Event_Source '
               'Event_Kind Input_Event Event_Limits DEFAULT_EVENT_LIMITS Event_Queue Admission event_source')
    prelude = ('package compositor\nimport q "repo:user/compositor"\nimport "os:gesture"\n'
               'Source :: q.Event_Source\nE :: q.Input_Event\n')
    prelude += 'ORDERED :: '+str(mem.ordered()).lower()+'\n'
    if mem.ordered():
        code += """
keys_ready :: proc "contextless" (k: ^Event_Queue) -> bool {
    return k.count > 0 && k.head+1 != k.waiting
}
"""
    prelude += ''.join(f'{x} :: q.{x}\n' for x in aliases.split())
    return prelude + code + f'''
R3_KEYS :: {k}
R3_POINTER :: {p}
R3_POOL :: false
Body :: Rings({k},{p},{key})
Event_Inbox :: struct {{
    using body: Body,
    unused: [{budget}-size_of(Body)]u8,
}}
#assert(size_of(Event_Inbox) == {budget})
#assert(size_of(Reader)-{budget} == size_of(q.Reader)-size_of(q.Event_Inbox) && align_of(Reader) == align_of(q.Reader))
#assert(size_of(Input_Service) == size_of(q.Input_Service))
#assert(size_of(Point_Stream) == size_of(q.Point_Stream))
cancel_events :: proc "contextless" (b: ^Event_Inbox,s: Event_Source) {{ cancel(&b.body,s) }}
bind_events :: proc "contextless" (b: ^Event_Inbox,s: Event_Source,g: u64,linked := false,mapping: u64 = 0) -> bool {{
    return bind(&b.body,s,g,linked,mapping)
}}
pointer_status :: proc "contextless" (b: ^Event_Inbox) -> gesture.Mapping {{
    p := b.queues[.Pointer]
    if !p.active {{ return {{}} }}
    return {{p.generation,b.mapping}}
}}
event_current :: proc "contextless" (b: ^Event_Inbox, e: E) -> bool {{ return current(&b.body,e) }}
admit_event :: proc "contextless" (o: ^Event_Order,b: ^Event_Inbox,e: E) -> Admission {{
    return admit(&b.body,o,e)
}}
read_events :: proc "contextless" (b: ^Event_Inbox,out: []E) -> int {{ return read(&b.body,out) }}
'''


def run(candidate, n, ordering, mutation=None):
    print('candidate',candidate,'budget',n,'ordering',ordering,'mutation',mutation,flush=True)
    names = ('selecting,delayed_wheel,interrupted_wait,held_capacity,retained_prefix,delayed_mixes,held_after_receipt' if ordering
             else 'storage,delivery,in_flight,older_receipt,full_independent_status')
    if mutation:
        names = 'retained_prefix' if mutation == 'dependency' else 'delivery'
    with tempfile.TemporaryDirectory(prefix="r3-delivery-") as folder:
        root = Path(folder)
        for path in COMPOSITOR.glob("*.odin"):
            if candidate != 'adaptive' and path.name == 'event_queue.odin':
                code = rings(candidate,n)
                if mutation == 'dependency':
                    code = code.replace('k.after_point = e.after_point','k.after_point = 0')
                (root/path.name).write_text(code)
                continue
            if not path.name.endswith('_test.odin'):
                text = path.read_text()
                if path.name == 'event_queue.odin' and n != 96:
                    # Same sensitivity instantiation as test_r3.py. Only the
                    # private queue declaration changes in this host package.
                    pre,marker,body = text.partition('#assert(EVENT_CAPACITY')
                    assert marker and 'EVENT_BURST :: 32' in pre
                    text = pre.replace('EVENT_BURST :: 32',f'EVENT_BURST :: {n-64}')+marker+body
                if path.name == 'reader.odin' and mutation == 'receipt':
                    text = text.replace('s.reader.copied = e.sequence','s.reader.copied = e.sequence; s.reader.pending = 0')
                if candidate != 'adaptive' and mem.ordered() and path.name == 'reader.odin':
                    # The one native reader method with a direct dependency
                    # on the adaptive chain. Keep every caller verbatim.
                    old = declaration(path.name,'release_keys')
                    assert 'box.next[at]' in old and 'r.pending = e.sequence' in old
                    text = text.replace(old,old.split('{')[0] + '{\n'
                        '    return release_ring(&r.box.body,r.order,&r.pending,point)\n}\n')
                (root / path.name).write_text(text)
        if candidate == 'adaptive':
            (root/'limit.odin').write_text('package compositor\nR3_KEYS :: EVENT_CAPACITY-EVENT_FLOOR\nR3_POINTER :: R3_KEYS\nR3_POOL :: true\n')
        (root / "transport").mkdir()
        (root / "transport/mock.odin").write_text(TRANSPORT)
        bodies = [declaration("foreground.odin", "Foreground"),declaration("boot_input.odin", "publish_input")]
        for name in ("Session", "suspend_input", "sync_input", "input_current", "copy_events",
                     "receive_events", "can_deliver"):
            bodies.append(declaration("terminal_session.odin", name))
        for name in ("Device_Input", "forget_read", "collect_input", "lose_points",
                     "revoke_points", "host_boundary"):
            bodies.append(declaration("device_input.odin", name))
        loop = (COMPOSITOR / "terminal_session.odin").read_text()
        start = loop.index("\t\tline_edit := m.op == protocol.LINE_EDIT")
        stop = loop.index("\n\t\trt.reply(status)", start)
        bodies.append('hand_off :: proc "contextless" (s: ^Session, m: ^abi.Message) {\n'
                      '    for _ in 0..<1 {\n' + loop[start:stop] + '\n    }\n}\n')
        (root / "dispatch_test.odin").write_text(REPLAY + "\n".join(bodies))
        # Odin requires a distinct package name for the fixture and the
        # independently imported originals used in storage assertions.
        for path in root.glob("*.odin"):
            path.write_text(path.read_text().replace("package compositor","package r3_staged",1))
        cmd = [
            "odin", "test", str(root), "-collection:os=shared", "-collection:repo=.", "-define:GPU_GRID=true",
            "-define:OFFLINE_KIT=true", "-define:ODIN_TEST_THREADS=1", "-thread-count:1",
            "-define:ODIN_TEST_NAMES=" + names,
            "-define:ODIN_TEST_RANDOM_SEED=7", f"-out:{root / 'dispatch'}",
        ]
        if mem.ordered():
            cmd.append('-define:R3_ORDERED=true')
        if mutation:
            result = subprocess.run(cmd,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True)
            print(result.stdout)
            if result.returncode != 1 or ':'+names+'()' not in result.stdout or 'tests failed' not in result.stdout and 'test failed' not in result.stdout:
                raise AssertionError('Expected a behavioral rejection of '+mutation)
            print('rejected',mutation)
            return 0
        return subprocess.run(cmd).returncode


def main():
    import argparse
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--ordering', action='store_true', help='Require the input correction')
    candidates = ('adaptive','equal','keyboard','pointer','mixed','compact','matched')
    parser.add_argument('--candidate', choices=(*candidates,'all'),default='adaptive')
    parser.add_argument('--budget', choices=('96','80','112','all'),default='96')
    parser.add_argument('--negative',action='store_true',help='Force rejected compact adapters')
    args = parser.parse_args()
    if not __debug__:
        parser.error('Enable Python assertions')
    if args.negative:
        run('compact',96,False,'receipt')
        if mem.ordered():
            run('compact',96,True,'dependency')
        return 0
    failed = []
    for n in (96,80,112) if args.budget == 'all' else (int(args.budget),):
        for name in candidates if args.candidate == 'all' else (args.candidate,):
            if run(name,n,args.ordering):
                failed.append((n,name))
    print('FAILED' if failed else 'PASS',failed or args.candidate,flush=True)
    return int(bool(failed))


if __name__ == "__main__":
    raise SystemExit(main())
