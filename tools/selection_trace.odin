// Staged beside the host compositor by test_input_selection_host.py.
// The Python checker must understand actual Odin bytes, including padding.
package compositor

import "core:fmt"
import "core:os"
import "core:testing"
import "os:protocol"

@(test)
selection_trace :: proc(t: ^testing.T) {
	root :: #config(SELECTION_DIR, "")
	#assert(root != "")
	testing.expect(t,protocol.input_route(1).status == 33)
	for scenario in ([4]string{"same", "other", "expiry", "escape"}) {
		f: Route_Trial
		route_start(t,&f)
		f.order.last = 47
		route_aim(t,&f,300 if scenario == "same" else 1020,505)
		route_accept(t,&f,LEFT_PRESS)
		q: Point_Question
		a: Point_Answer
		testing.expect(t,ask_scene(&f.stream,&f.group,f.clock,&q))
		testing.expect(t,resolve_points(&f.cursor,{1920,1080},&f.scene,7,&q,&a))

		store :: proc(t: ^testing.T, scenario,name: string, data: ^$T) {
			path := fmt.tprintf("%s/%s/%s",root,scenario,name)
			bytes := (cast(^[size_of(T)]u8)data)[:]
			// Match the guest observation in test_input_selection.py exactly.
			when T == Point_Stream {
				bytes = bytes[offset_of(Point_Stream,head):offset_of(Point_Stream,key_cut)]
			}
			testing.expect(t,os.write_entire_file(path,bytes) == nil)
		}
		store(t,scenario,"question",&q)
		store(t,scenario,"answer",&a)
		store(t,scenario,"prior.order",&f.order)
		s := &f.services[0]
		key := protocol.Key_Report{s.generation,{28,1}}
		route_key(t,&f,key.key.code,key.key.value)
		store(t,scenario,"key",&key)
		store(t,scenario,"held.reader",s.reader)
		store(t,scenario,"held.stream",&f.stream)
		store(t,scenario,"held.order",&f.order)
		if scenario == "escape" {
			esc := protocol.Key_Report{s.generation,{1,1}}
			route_key(t,&f,esc.key.code,esc.key.value)
			testing.expect(t,s.lost && !s.active && f.stream.issued == 1)
			store(t,scenario,"escape",&esc)
			store(t,scenario,"cancel.reader",s.reader)
			store(t,scenario,"cancel.stream",&f.stream)
			store(t,scenario,"cancel.order",&f.order)
		}
		if scenario == "expiry" {
			testing.expect(t,!finish_points(&f.stream,&f.group,&a,point_due(&f.stream)))
			for &target in f.services { cancel_reader_pointer(&target) }
			withdraw_points(&f.stream)
		} else {
			route_finish(t,&f,&a)
		}
		store(t,scenario,"result.stream",&f.stream)
		store(t,scenario,"result.reader",s.reader)
		store(t,scenario,"result.order",&f.order)
		ready := u64(reader_pending(s.reader))
		store(t,scenario,"ready",&ready)
		if scenario != "same" {
			action := next_shortcut(s)
			pickup := [2]u64{8 if action == .Point_Window else 0,u64(f.stream.selection)}
			store(t,scenario,"action",&action)
			store(t,scenario,"pickup",&pickup)
		}
	}
}
