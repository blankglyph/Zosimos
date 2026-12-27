#+build freestanding
package compositor

import "os:abi"
import "os:protocol"
import rt "os:native"

when abi.OFFLINE_KIT {
	// SOURCE is revoked on every change of membership. The desktop never
	// accepts a second message from an old controller or a reused binding.
	read_tasks :: proc "contextless" (d: ^Grid_Desktop, extent: protocol.Extent) {
		if rt.request(d.source,SOURCE,"L") != 0 { return }
		m := rt.message()
		if m.length != size_of(Task_Layout) { return }
		t: Task_Layout
		copy((cast(^[size_of(t)]u8)&t)[:],m.bytes[:m.length])
		ids: [2]Window_Id
		for w,i in d.windows {
			if w.state == .Open { ids[i] = w.id }
			else if placed(w.state) { return }
		}
		if valid_tasks(t,ids,extent,d.record.revision) { d.record,d.parked = t,t.parked }
	}

	restore_tasks :: proc "contextless" (d: ^Grid_Desktop, extent: protocol.Extent) {
		t := d.record
		d.record,d.parked = {},0
		if t.revision == 0 { return }
		ids: [2]Window_Id
		for w,i in d.windows { if w.state == .Open { ids[i] = w.id } }
		if !valid_tasks(t,ids,extent,0) { return }
		buf := transmute([size_of(t)]u8)t
		if rt.request(d.source,SOURCE,string(buf[:])) == 0 { d.parked = t.parked }
	}

	task_request :: proc "contextless" (m: ^abi.Message, windows: ^Grid_Windows, k: ^Keyboard,
	                                  surfaces: []Surface, frames: []Copy_Frame) -> int {
		if floating.factory <= 0 { return abi.INVALID }
		if m.length == 1 {
			require(rt.set_ready(SOURCE,false) == 0)
			t := strip.shown
			if !valid_tasks(t,windows.ids,floating.extent,0) { return abi.WOULD_BLOCK }
			m^ = {length=size_of(t)}
			copy(m.bytes[:],(cast(^[size_of(t)]u8)&t)[:])
			return 0
		}
		if k.target != 0 { return abi.BUSY }
		if m.length == size_of(Task_Layout) {
			// This is a seed only, accepted once on the replacement
			// controller before any name or pixel binding is issued.
			if windows.last != 0 || strip.recovery != {} { return abi.DENIED }
			t: Task_Layout
			copy((cast(^[size_of(t)]u8)&t)[:],m.bytes[:m.length])
			ids: [2]Window_Id
			for f,i in t.frames {
				if (surfaces[i].area != {}) != (f.id != 0) { return abi.INVALID }
				ids[i] = f.id
			}
			if !valid_tasks(t,ids,floating.extent,0) { return abi.INVALID }
			strip.recovery,strip.history,strip.guide = t,t.history,t.guide
			floating.front = int(t.front)
			return 0
		}
		id: Window_Id
		copy((cast(^[8]u8)&id)[:],m.bytes[1:9])
		for current,i in windows.ids {
			if id == 0 || current != id || frames[i].published == 0 { continue }
			w := &floating.windows[i]
			if w.geometry.window != id || w.parked { return abi.INVALID }
			w.parked,floating.dirty = true,true
			// A minimize retires no reads. Acknowledge only the desired
			// mask so the desktop can choose a successor. Continue serving
			// motion while the previous switch and the new cue are pending.
			return int(requested_parking())
		}
		return abi.NOT_FOUND
	}

	minimize_task :: proc "contextless" (d: ^Grid_Desktop) {
		m := rt.message()
		if !d.focused || m.length != size_of(Window_Id) { return }
		id: Window_Id
		copy((cast(^[8]u8)&id)[:],m.bytes[:8])
		i := d.selected
		if id == 0 || id != d.windows[i].id || d.windows[i].state != .Open { return }
		clear_selection(d)
		packet: [9]u8
		packet[0] = 'm'
		copy(packet[1:],(cast(^[8]u8)&id)[:])
		mask := rt.request(d.source,SOURCE,string(packet[:]))
		if mask <= 0 || mask > 3 { return }
		d.parked = u8(mask)
		other := 1-i
		if d.parked & task_bit(other) == 0 && d.windows[other].state == .Open && !d.windows[other].control.replace {
			select_window(d,other,transfer=true)
		}
	}
}
