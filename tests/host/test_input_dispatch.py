"""Host replay of ordering, cancellation and scrollback during paired terminal dispatch. No guest or disk.

Stage the named freestanding declarations verbatim alongside the host package.
Substitute a synchronous test transport at the rt import, including a controlled
yield between status sampling and resumption. Run from the repository root.
"""
from pathlib import Path
import json
import re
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
import "base:intrinsics"

Events :: struct { changed: bool }
reply: abi.Message
request: proc "contextless" (int,u64,string) -> int
wait_events: proc "contextless" ([]int,int) -> (Events,int)
message :: proc "contextless" () -> ^abi.Message { return &reply }
is_ready :: proc "contextless" (ev: ^Events, h: int) -> bool { return ev.changed && h == 2 }
is_closed :: proc "contextless" (_: ^Events, _: int) -> bool { return false }
ready: [256]bool
set_ready :: proc "contextless" (op: u64, on: bool) -> int { ready[op] = on; return 0 }
monotonic_ns :: proc "contextless" () -> int { return 123 }
collect :: proc "contextless" (h: int, expired: bool) -> (abi.Request_Result,int) {
    if h != 4 || expired { intrinsics.trap() }
    return {.Replied,0},0
}
close :: proc "contextless" (_: int) { intrinsics.trap() }
exit :: proc "contextless" (_: int) -> ! { intrinsics.trap() }
submit :: proc "contextless" (_: int, _: int) -> int { intrinsics.trap() }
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

Schedule :: enum { Normal, Before_Status, After_Status }
schedule: Schedule
polls: int
source: ^Input_Service

poll :: proc "contextless" (handles: []int, timeout: int) -> (rt.Events,int) {
    require(len(handles) == 2 && handles[0] == 2 && handles[1] == 1 && timeout == 0)
    polls += 1
    if polls == 2 {
        // The press was consumed. An independent Ctrl+C makes status ready.
        input_key(source,{3,{29,1}},100)
        input_key(source,{3,{46,1}},101)
        require(source.changed && source.cancel)
        if schedule == .Before_Status { cancel_reader_pointer(source) }
    }
    return {source.changed},0
}

call :: proc "contextless" (handle: int, op: u64, payload: string) -> int {
    m := rt.message()
    m^ = {}
    if handle == 1 && op == protocol.INPUT_READ {
        copy(m.bytes[:],transmute([]u8)payload)
        return reader_reply(source,m,u64(len(payload)))
    }
    require(handle == 2 && op == protocol.INPUT_STATUS && payload == READER_STATUS)
    snapshot := Reader_Status{observe_input(source),pointer_status(&source.reader.box)}
    data := transmute([size_of(snapshot)]u8)snapshot
    m.length = u64(copy(m.bytes[:],data[:]))
    // Producer runs again after forming the reply, before recipient resumes.
    if polls == 2 && schedule == .After_Status { cancel_reader_pointer(source) }
    return 0
}

@(test)
copied_click_requires_fresh_status :: proc(t: ^testing.T) {
    rt.request, rt.wait_events = call,poll
    for timing in Schedule {
        order: Event_Order
        r := Reader{order=&order,scroll=true}
        service := Input_Service{reader=&r,generation=3,focused=true,active=true}
        source, schedule, polls = &service,timing,0
        defer source = nil
        for kind,i in ([2]Event_Kind{.Button_Down,.Button_Up}) {
            route_pointer(&service,{kind=kind,code=protocol.POINTER_LEFT,mapping=11,point={636,100},time_ns=u64(i+1)})
        }
        reader_key(&service,'a',false,3)
        s := Session{keys=1,status=2,route=protocol.input_route(0)}
        s.job.stack.count, s.job.stack.jobs[0].phase = 1,.Reading
        s.doc = {rows=8,row=7,history={enabled=true,count=40}}
        sync_input(&s)
        receive_events(&s)
        // The current consumer yields after observing a status change.
        // Resume a copied suffix on bounded additional turns only.
        for _ in 0..<3 {
            if s.position == s.packet.count { break }
            receive_events(&s)
        }
        testing.expect(t,s.position == s.packet.count)
        testing.expect(t,s.input.count == 1 && s.input.bytes[0] == 'a')
        testing.expect(t,s.track.button.held == {} && (s.pointer != 0) == (timing == .Normal))
        testing.expectf(t,s.doc.history.back == int(timing == .Normal),
                        "schedule=%v rows=%d polls=%d current_pointer=%d",timing,s.doc.history.back,polls,s.pointer)
    }
}
// Before collection, the service has a real pending press, but no target.
// A delayed answer is not required to exhibit this interleaving.
quiet_poll :: proc "contextless" (_: []int, _: int) -> (rt.Events,int) {
    return {source.changed},0
}

@(test)
pending_click_excludes_old_foreground :: proc(t: ^testing.T) {
    rt.request, rt.wait_events = call,quiet_poll
    for pending in ([2]bool{false,true}) {
        f: Route_Trial
        route_start(t,&f)
        source, polls = &f.services[0],0
        defer source = nil
        s := Session{keys=1,status=2,route=protocol.input_route(0)}
        s.job.stack.count, s.job.stack.jobs[0].phase = 1,.Reading
        sync_input(&s)
        route_aim(t,&f,1020,505)
        if pending { route_accept(t,&f,LEFT_PRESS) }
        route_key(t,&f,28,1)
        // The normal ready path and final foreground READ check.
        if reader_pending(source.reader) { receive_events(&s) }
        m := abi.Message{op=protocol.READ,length=1}
        if can_deliver(&s) {
            rc, _ := term.session_request(&s.doc,&s.input,&m)
            testing.expect(t,rc == 0 && m.length == 1 && m.bytes[0] == 13)
            testing.expectf(t,!pending,"foreground A received byte %d before targeting B",m.bytes[0])
        } else { testing.expect(t,pending) }
        if pending {
            a := route_question(t,&f)
            route_finish(t,&f,&a)
            testing.expect(t,f.stream.selection == 12 && !source.active)
        }
    }
}

// Exercise the actual freestanding branches for revocation, key snapshot
// completion, and readiness. Only the transport and clock are synthetic.
points: Point_Stream

@(test)
stale_snapshot_cannot_arm_the_recovery_invitation :: proc(t: ^testing.T) {
    f: Route_Trial
    route_start(t,&f)
    points = {}
    notice(&points,.Spare)
    r := &points.recovery
    testing.expect(t,acknowledge_invitation(r,r.cue))
    for generation in ([2]u64{2,3}) {
        b := protocol.Key_Batch{generation=generation}
        b.keys[0], b.keys[1] = {87,1},{87,0}
        testing.expect(t,protocol.encode_keys(rt.message(),&b,2))
        keys := Device_Input{endpoint=3,request=4,due=800,snapshot=true}
        pointer := Device_Input{endpoint=5,request=6,due=801}
        saved := pointer
        repeat := key_turn(&f.group,&keys,&pointer,false)
        testing.expect(t,keys.request == 0 && pointer == saved && repeat == (generation == 3))
        testing.expect(t,r.checking_keys == (generation == 2) && r.armed == (generation == 3) && !r.confirmed)
    }
}

@(test)
revocation_never_publishes_an_empty_selection :: proc(t: ^testing.T) {
    f: Route_Trial
    route_start(t,&f)
    route_aim(t,&f,1020,505)
    route_report(t,&f,LEFT_PRESS)
    s := &f.services[0]
    testing.expect(t,s.action == .Point_Window && f.stream.selection == 12 && !s.active)
    points = f.stream
    revoke_points(&f.group)
    publish_input(&f.group)
    testing.expect(t,s.changed && s.lost && s.action == .Input_Lost && points.selection == 0)
    testing.expect(t,rt.ready[protocol.INPUT_ACTION] && rt.ready[protocol.input_route(0).status])
    testing.expect(t,!rt.ready[protocol.input_route(0).read])
}

@(test)
older_wheel_cannot_undo_dispatched_return_to_live :: proc(t: ^testing.T) {
    rt.request, rt.wait_events = call,quiet_poll
    for enter in ([2]bool{false,true}) {
        for delayed in ([2]bool{false,true}) {
            f: Route_Trial
            route_start(t,&f)
            source, polls = &f.services[0],0
            defer source = nil
            s := Session{keys=1,status=2,route=protocol.input_route(0)}
            s.job.stack.count, s.job.stack.jobs[0].phase = 1,.Reading
            s.doc = {rows=8,row=7,history={enabled=true,count=40}}
            sync_input(&s)
            route_aim(t,&f,300,505)
            if !enter { route_key(t,&f,42,1) }
            route_accept(t,&f,WHEEL_UP)
            a := route_question(t,&f)
            if !delayed { route_finish(t,&f,&a) }
            route_key(t,&f,28 if enter else 109,1)
            if delayed {
                points = f.stream
                publish_input(&f.group)
                testing.expect(t,!rt.ready[protocol.input_route(0).read])
                route_finish(t,&f,&a)
            }
            sync_input(&s)
            receive_events(&s)
            testing.expectf(t,s.doc.history.back == 0 && s.input.count == int(enter) &&
                            s.sequence == 2 && s.packet.count == s.position,
                            "enter=%v delayed=%v back=%d last=%d",enter,delayed,s.doc.history.back,s.sequence)
            if enter { testing.expect(t,can_deliver(&s) && s.input.bytes[0] == 13) }
        }
    }
}
@(test)
split_turns_keep_wheel_before_enter :: proc(t: ^testing.T) {
    // The encoded limits stay fixed even when an internal turn is shorter.
    #assert(POINT_TURN == 6 && READER_TURN == 6)
    scene :: #config(INPUT_SCENE_LIMIT, 6)
    reader :: #config(INPUT_READER_LIMIT, 6)
    rt.request, rt.wait_events = call,quiet_poll
    f: Route_Trial
    route_start(t,&f)
    source, polls = &f.services[0],0
    defer source = nil
    s := Session{keys=1,status=2,route=protocol.input_route(0)}
    s.job.stack.count, s.job.stack.jobs[0].phase = 1,.Reading
    s.doc = {rows=8,row=7,history={enabled=true,count=40}}
    sync_input(&s)

    // Confirm both axes before the report, independently of the turn limit.
    route_report(t,&f,route_axis(0,300))
    route_report(t,&f,route_axis(1,505))
    testing.expect(t,f.cursor.shown.pixel == {300,505})
    route_accept(t,&f,route_axis(0,300),route_axis(1,505),WHEEL_UP)
    due := point_due(&f.stream)
    route_key(t,&f,28,1)
    route_key(t,&f,30,1)
    read := protocol.input_route(0).read
    // Every prefix before the wheel keeps both dependent keys ineligible.
    for left := 3; left > 0; {
        points = f.stream
        publish_input(&f.group)
        testing.expect(t,rt.ready[protocol.INPUT_FOCUS] && !rt.ready[read])
        testing.expect(t,point_due(&f.stream) == due)
        a := route_question(t,&f)
        if !testing.expect(t,int(a.count) == min(left,scene)) { return }
        testing.expect(t,!point_ready(&f.stream) && !reader_pending(source.reader))
        route_finish(t,&f,&a)
        left -= min(left,scene)
        testing.expect(t,f.stream.count == left)
    }
    points = f.stream
    publish_input(&f.group)
    testing.expect(t,!rt.ready[protocol.INPUT_FOCUS] && rt.ready[read])
    sync_input(&s)
    // A one-record read first scrolls back. Enter returns to live.
    for left := 3; left > 0; {
        receive_events(&s)
        if !testing.expect(t,int(s.packet.count) == min(left,reader) && s.packet.count == s.position) { return }
        left -= min(left,reader)
        publish_input(&f.group)
        testing.expect(t,rt.ready[read] == (left > 0) && int(s.sequence) == 3-left)
        testing.expect(t,s.doc.history.back == int(left == 2) && s.input.count == 2-left)
    }
    testing.expect(t,can_deliver(&s) && s.input.bytes[0] == 13 && s.input.bytes[1] == 'a')
    testing.expect(t,!reader_pending(&f.readers[1]) && !source.lost)
}
'''


def main():
    with tempfile.TemporaryDirectory(prefix="input-dispatch-") as folder:
        root = Path(folder)
        for path in COMPOSITOR.glob("*.odin"):
            (root / path.name).symlink_to(path)
        (root / "transport").mkdir()
        (root / "transport/mock.odin").write_text(TRANSPORT)
        bodies = [declaration("foreground.odin", "Foreground")]
        for name in ("Session", "suspend_input", "sync_input", "input_current", "copy_events", "receive_events", "can_deliver"):
            bodies.append(declaration("terminal_session.odin", name))
        for name in ("Device_Input", "forget_read", "revoke_points", "lose_points", "submit_input", "collect_input", "key_turn"):
            bodies.append(declaration("device_input.odin", name))
        bodies.append(declaration("boot_input.odin", "publish_input"))
        (root / "dispatch_test.odin").write_text(REPLAY + "\n".join(bodies))
        (root / "scrollback_test.odin").symlink_to(Path("tests/fixtures/compositor/scrollback_test.odin").resolve())
        report = root / "dispatch.json"
        base = [
            "odin", "test", str(root), "-collection:os=shared", "-define:GPU_GRID=true",
            "-define:OFFLINE_KIT=true", "-define:ODIN_TEST_THREADS=1",
            f"-define:ODIN_TEST_JSON_REPORT={report}",
            "-define:ODIN_TEST_RANDOM_SEED=7", f"-out:{root / 'dispatch'}",
        ]
        split = "split_turns_keep_wheel_before_enter"
        defaults = (
            "copied_click_requires_fresh_status,pending_click_excludes_old_foreground,"
            "stale_snapshot_cannot_arm_the_recovery_invitation,revocation_never_publishes_an_empty_selection,"
            "older_wheel_cannot_undo_dispatched_return_to_live,"
            "scroll_wrapped_draft,scroll_full_draft,scroll_new_output,scroll_while_editing_sibling"
        )
        for names, limits in ((defaults + "," + split, []),
                              (split, ["-define:INPUT_SCENE_LIMIT=1", "-define:INPUT_READER_LIMIT=2"]),
                              (split, ["-define:INPUT_SCENE_LIMIT=2", "-define:INPUT_READER_LIMIT=1"])):
            # Odin can warn about missing names and still exit successfully.
            report.unlink(missing_ok=True)
            result = subprocess.run([*base, f"-define:ODIN_TEST_NAMES={names}", *limits])
            if result.returncode:
                return result.returncode
            cases = json.loads(report.read_text())["packages"].get("compositor", [])
            passed = {case["name"] for case in cases if case["success"]}
            missing = set(names.split(",")) - passed
            if missing:
                raise RuntimeError("Dispatch tests did not pass: " + ", ".join(sorted(missing)))
        return 0


if __name__ == "__main__":
    raise SystemExit(main())
