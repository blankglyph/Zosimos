#+build freestanding
package compositor

import "os:abi"
import rt "os:native"
import "os:protocol"
import term "os:terminal"

when abi.OFFLINE_KIT {
	size_request :: proc "contextless" (s: ^Session, m: ^abi.Message) -> int {
		request: protocol.Grid_Size
		if m.length != size_of(request) { m^ = {}; return abi.INVALID }
		copy((cast(^[size_of(request)]u8)&request)[:],m.bytes[:m.length])
		rc, dirty := grid_command(&s.sizes,&s.doc,request)
		m^ = {}
		if rc == 0 {
			if request.op == .Apply { s.track = {} }
			request.serial = s.sizes.serial
			request.extent = s.sizes.active
			m.length = u64(copy(m.bytes[:],(cast(^[size_of(request)]u8)&request)[:]))
		}
		if dirty { require(rt.set_ready(SCREEN_READ,true) == 0) }
		return rc
	}

	grid_snapshot :: proc "contextless" (s: ^Session, m: ^abi.Message) -> int {
		stack := &s.job.stack
		editor := stack.count > 0 && stack.jobs[stack.count-1].role == .Editor
		if !freeze_grid(&s.sizes,&s.doc,&s.frozen,editor,m) { m^ = {}; return abi.INVALID }
		require(rt.set_ready(SCREEN_READ,false) == 0)
		return int(prompt_route(s))
	}

	view_size: protocol.Grid_Size
	view_buffer: []protocol.RGB

	start_grid_read :: proc "contextless" (w: ^Window, snapshot: int) -> int {
		rc := rt.request(snapshot,SCREEN_READ,protocol.GRID_SNAPSHOT)
		if rc < 0 { return rc }
		m := rt.message()
		read: Grid_Read
		if m.op != SCREEN_READ || m.length != size_of(read) { return abi.INVALID }
		copy((cast(^[size_of(read)]u8)&read)[:],m.bytes[:m.length])
		h, size := read.header,read.size
		if size.op != .Check || size.serial == 0 || size.snapshot != h.id ||
		   !protocol.grid_fits(size.extent) || h.id <= w.pending.last_id ||
		   !term.valid_screen(h) || h.first != 0 || h.layout != .Grid { return abi.INVALID }
		columns, rows := term.dimensions(size.extent)
		if columns != int(h.columns) || rows != int(h.rows) { return abi.INVALID }
		if size.serial != view_size.serial || size.extent != view_size.extent {
			// The same document revision can appear at two sizes. Never
			// reuse a bitmap or a partial transfer across an offer.
			w.shown.sequence, w.text.revision = 0,0
			w.display.extent, w.display.columns, w.display.rows = size.extent,columns,rows
			w.text.columns, w.text.rows = columns,rows
		}
		if h.revision < w.text.revision { return abi.INVALID }
		w.pending.header = h
		view_size, snapshot_route = size,u64(rc)
		return 0
	}
}
