// Staged with the host routing tests by test_input_reuse_host.py. Drive the
// actual compositor records. The Python fixture supplies syscall observations.
package compositor

import "core:fmt"
import "core:os"
import "core:testing"
import "os:protocol"
import "os:abi"

trace_store :: proc(t: ^testing.T, folder, name: string, data: ^$T, offset := 0, length := 0) {
	root :: #config(REUSE_DIR, "")
	#assert(root != "")
	path := fmt.tprintf("%s/%s/%s",root,folder,name)
	bytes := (cast(^[size_of(T)]u8)data)[:]
	testing.expect(t,os.write_entire_file(path,bytes[offset:][:length if length != 0 else len(bytes)-offset]) == nil)
}

trace_state :: proc(t: ^testing.T, f: ^Route_Trial, folder, name: string) {
	trace_store(t,folder,fmt.tprintf("%s.order",name),&f.order)
	// Monitor the same routing fields as the paired guest fixture.
	start :: int(offset_of(Point_Stream,head))
	trace_store(t,folder,fmt.tprintf("%s.stream",name),&f.stream,start,int(offset_of(Point_Stream,key_cut))-start)
	trace_store(t,folder,fmt.tprintf("%s.reader",name),&f.readers[1])
}

trace_edge :: proc(t: ^testing.T, f: ^Route_Trial, folder, name: string, down: bool, late := false) -> Point_Answer {
	route_accept(t,f,LEFT_PRESS if down else LEFT_RELEASE)
	q: Point_Question
	a: Point_Answer
	testing.expect(t,ask_scene(&f.stream,&f.group,f.clock,&q))
	testing.expect(t,resolve_points(&f.cursor,{1920,1080},&f.scene,7,&q,&a))
	trace_store(t,folder,fmt.tprintf("%s.q",name),&q)
	trace_state(t,f,folder,fmt.tprintf("%s-issued",name))
	trace_store(t,folder,fmt.tprintf("%s.a",name),&a)
	if !late {
		route_finish(t,f,&a)
		trace_state(t,f,folder,fmt.tprintf("%s-done",name))
	}
	return a
}

trace_read :: proc(t: ^testing.T, f: ^Route_Trial, folder, name: string, n: int) {
	packet := route_read(t,f,1)
	testing.expect(t,packet.count == u32(n))
	trace_store(t,folder,name,&packet,0,8+n*size_of(Reader_Event))
	if n == 3 { trace_store(t,folder,"suffix",&packet,0,8+n*size_of(Reader_Event)) }
}

@(test)
reuse_trace :: proc(t: ^testing.T) {
	testing.expect(t,protocol.input_route(1) == (protocol.Input_Route{32,33,34}))
	for scenario in ([4]string{"held","copied","late","renew"}) {
		f: Route_Trial
		route_start(t,&f,1)
		old := fmt.tprintf("%s/old",scenario)
		s := &f.services[1]
		route_key(t,&f,42,1)
		route_key(t,&f,30,1)
		route_key(t,&f,30,0)
		testing.expect(t,route_read(t,&f,1).events[0].code == 'A')
		late := scenario == "late"
		route_aim(t,&f,906 if late else 1626,476)
		answer := trace_edge(t,&f,old,"old",true,late)
		if scenario == "copied" {
			_ = trace_edge(t,&f,old,"early",false)
			route_key(t,&f,28,1)
			route_key(t,&f,28,0)
			trace_read(t,&f,old,"packet",3)
			route_key(t,&f,45,1)
			route_key(t,&f,45,0)
			trace_state(t,&f,old,"buffered")
		} else if !late {
			trace_read(t,&f,old,"packet",1)
		}
		if scenario == "renew" {
			cancel_input(s)
		} else {
			route_key(t,&f,29,1)
			route_key(t,&f,17,1)
			action := next_shortcut(s)
			testing.expect(t,action == .Close_Window)
			trace_store(t,old,"action",&action)
		}
		trace_state(t,&f,old,"cancel")
		if late {
			f.clock = point_due(&f.stream)
			for &target in f.services { cancel_reader_pointer(&target) }
			withdraw_points(&f.stream)
			testing.expect(t,!finish_points(&f.stream,&f.group,&answer,f.clock+1))
			trace_state(t,&f,old,"expired")
		}
		f.scene.windows.ids[1], f.scene.layouts[1] = 0,0
		testing.expect(t,select_input(&f.group,1,4))
		route_key(t,&f,45,1)
		testing.expect(t,route_read(t,&f,0).events[0].code == 'x')
		f.scene.layouts[1] = u64(bind_window(&f.scene.windows,1))
		testing.expect(t,select_input(&f.group,0,5) && select_input(&f.group,2,6))
		if scenario == "renew" {
			// Rebuild scrollback in the newly authorized reader.
			for c in "echo one\recho two\recho three\recho four\recho five\recho fresh" {
				f.clock += 125_000
				reader_key(s,u16(c),false,f.clock)
				testing.expect(t,route_read(t,&f,1).events[0].code == u16(c))
			}
		}
		route_key(t,&f,44,1)
		testing.expect(t,route_read(t,&f,1).events[0].code == 'z')
		route_aim(t,&f,1626,476)
		if scenario != "copied" {
			_ = trace_edge(t,&f,fmt.tprintf("%s/orphan",scenario),"orphan",false)
			testing.expect(t,route_read(t,&f,1).count == 0)
		}
		new := fmt.tprintf("%s/fresh",scenario)
		_ = trace_edge(t,&f,new,"fresh",true)
		trace_read(t,&f,new,"down",1)
		_ = trace_edge(t,&f,new,"up",false)
		trace_read(t,&f,new,"up-read",1)
		testing.expect(t,route_read(t,&f,0).count == 0 && route_read(t,&f,1).count == 0)
	}

	// Stronger host-only permutation. The live scene serializes answers
	// and rebinding. Here the destination itself retires while an actual
	// selection answer and a dependent Enter are still outstanding.
	f: Route_Trial
	route_start(t,&f)
	route_aim(t,&f,1626,476)
	route_accept(t,&f,LEFT_PRESS)
	stale := route_question(t,&f)
	testing.expect(t,stale.results[0].hit.window == 12)
	route_key(t,&f,28,1)
	testing.expect(t,f.readers[0].wait.guarded != 0)
	pause_target(&f.services[1])
	f.scene.windows.ids[1] = 0
	f.scene.layouts[1] = u64(bind_window(&f.scene.windows,1))
	testing.expect(t,start_target(&f.services[1],4,false))
	// A delayed name must also fail when checked directly against the
	// new window table, even though the visible rectangles are identical.
	m: abi.Message
	request := Selection{version=SELECTION_VERSION,kind=.Window,window=stale.results[0].hit.window}
	bytes := transmute([size_of(request)]u8)request
	m.length = u64(copy(m.bytes[:],bytes[:]))
	testing.expect(t,selection_target(&m,&f.scene.windows,f.areas[:]) == abi.NOT_FOUND)
	request.window = f.scene.windows.ids[1]
	bytes = transmute([size_of(request)]u8)request
	m.length = u64(copy(m.bytes[:],bytes[:]))
	testing.expect(t,selection_target(&m,&f.scene.windows,f.areas[:]) == 2)
	route_finish(t,&f,&stale)
	route_report(t,&f,LEFT_RELEASE)
	testing.expect(t,f.stream.selection == 0 && f.services[0].lost && f.order.last == 0)
	for slot in 0..<2 { testing.expect(t,route_read(t,&f,slot).count == 0) }
	testing.expect(t,next_shortcut(&f.services[0]) == .Input_Lost)
	testing.expect(t,select_input(&f.group,2,5))
	route_report(t,&f,LEFT_PRESS,LEFT_RELEASE)
	fresh := route_read(t,&f,1)
	testing.expect(t,fresh.count == 2 && fresh.events[0].mapping == 13 && fresh.events[1].mapping == 13)
}
