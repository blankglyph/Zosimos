#+build freestanding
package compositor

import "os:abi"
import "os:protocol"
import "os:render"
import term "os:terminal"
import rt "os:native"

when abi.OFFLINE_KIT {
	Compose_Step :: enum { Idle, Arm, Draw, Switch }
	Resize_Notice :: enum { None, Waiting, Capacity, Text }
	Live_Window :: struct {
		session: int,
		mapping: u64,
		size: protocol.Grid_Size,
		geometry: Window_Geometry,
		home: protocol.Rect, // untouched layout position in this lifetime
		painting: protocol.Grid_Size,
		outline, shown_outline: protocol.Rect,
		notice: Resize_Notice,
		normal, before: protocol.Rect,
		parked, toggle: bool,
	}
	floating: struct {
		factory, worker: int,
		epoch, serial, remaps: u64,
		storage: []protocol.RGB,
		extent: protocol.Extent,
		windows: [FLOATING_LIMIT]Live_Window,
		members: Window_Set,
		submitted_order, shown_order: Window_Order,
		dirty: bool,
		step: Compose_Step,
		job: render.Job,
		cursor: protocol.Cursor_Update,
		retried: bool,
	}

	grid_size_call :: proc "contextless" (window: ^Live_Window, request: protocol.Grid_Size) -> int {
		buf := transmute([size_of(request)]u8)request
		rc := rt.request(window.session,protocol.GRID_SIZE,string(buf[:]))
		if rc != 0 { return rc }
		m := rt.message()
		if m.length != size_of(request) { return abi.INVALID }
		copy((cast(^[size_of(request)]u8)&window.size)[:],m.bytes[:m.length])
		if !protocol.grid_fits(window.size.extent) || window.size.serial == 0 { return abi.INVALID }
		return 0
	}

	// The scene drains output before retirement. Release the size route
	// even when this slot is never used again. No old preview may survive.
	retire_grid_size :: proc "contextless" (i: int) {
		w := &floating.windows[i]
		if window_controls.slot == i { stop_adjustment() }
		if live_drag.slot == i { withdraw_grab() }
		require(w.geometry.pending == {})
		if w.session > 0 {
			if w.geometry.active.resize { refuse_resize(w) }
			if w.geometry.window != 0 {
				require(detach_window(&floating.members,i,{w.geometry.window,.Terminal,w.session}))
			}
			rt.close(w.session)
		}
		erase_parked(i)
		w^ = {}
	}

	bind_grid_size :: proc "contextless" (i: int, id: Window_Id, surfaces: []Surface, same: bool, home: protocol.Rect) -> bool {
		w,s := &floating.windows[i],&surfaces[i]
		slot := [1]u8{u8(i)}
		w.session = rt.request(floating.factory,protocol.RENDER_ROLE,string(slot[:]))
		if w.session <= 0 || grid_size_call(w,{op=.Bind}) != 0 { return false }
		peer := protocol.Rect{} if same else surfaces[1-i].area
		work := task_extent(floating.extent,strip.guide)
		saved := strip.recovery.frames[i]
		if same { saved = strip.shown.frames[i] }
		a,placed := place_paired_frame(work,w.size.extent,i64(s.area.x),i64(s.area.y),peer)
		if saved.id != 0 {
			// A session can change grid before a replacement attaches.
			// Keep the admitted size. A checkpoint cannot authorize a resize.
			a = task_fit({saved.area.x,saved.area.y,w.size.extent[0],w.size.extent[1]},work)
			placed = a != {}
			if saved.normal != {} && task_maximum(saved.normal,work) == a { w.normal = saved.normal }
			parked := strip.shown.parked if same else strip.recovery.parked
			w.parked = parked & task_bit(i) != 0
		}
		strip.recovery.frames[i] = {}
		if !placed { return false }
		w.home = home if same && home != {} else a
		g,ok := start_geometry(id,u64(id),work,inner_grid(a))
		if !ok { return false }
		if !attach_window(&floating.members,i,{id,.Terminal,w.session}) { return false }
		s.area,w.geometry,w.mapping = a,g,u64(id)
		return true
	}

	new_worker :: proc "contextless" () -> bool {
		if floating.worker > 0 { rt.close(floating.worker); floating.worker = 0 }
		lease := rt.mint_endpoint(protocol.RENDER_LIFETIME)
		if lease <= 0 { return false }
		defer rt.close(lease)
		h := rt.request(floating.factory,protocol.RENDER_ROLE,"",lease)
		if h == abi.BUSY {
			// The old controller can die before its last reader. Only
			// init's collection frees the unique renderer reservation.
			if rt.wait_any([]int{floating.factory},5000) <= 0 { return false }
			h = rt.request(floating.factory,protocol.RENDER_ROLE,"",lease)
		}
		if h <= 0 { return false }
		m := rt.message()
		epoch: u64
		if m.length == 8 { copy((cast(^[8]u8)&epoch)[:],m.bytes[:8]) }
		if epoch <= floating.epoch { rt.close(h); return false }
		floating.worker,floating.epoch = h,epoch
		return true
	}

	control_output :: proc "contextless" (screen: int, action: protocol.Final_Action) {
		cmd := protocol.Final_Image{action=action,id=floating.job.id.output}
		if action == .Switch { cmd.cursor = floating.cursor }
		m := rt.message()
		m^ = {op=protocol.PRESENT,length=size_of(cmd)}
		copy(m.bytes[:],(cast(^[size_of(cmd)]u8)&cmd)[:])
		output_queue.request = rt.submit(screen,abi.REPLY_VALUE)
		require(output_queue.request > 0)
		floating.step = .Arm if action == .Arm else .Switch
	}

	arm_worker :: proc "contextless" (screen: int) {
		job := &floating.job
		require(floating.serial != max(u64))
		floating.serial += 1
		job.id = {scene=floating.epoch,revision=floating.serial,output={floating.epoch,2,floating.serial}}
		job.id.reads[0] = floating.serial
		require(render.valid_layout(job,[]int{len(floating.storage)},protocol.FINAL_PIXELS))
		stage_placements(job.id.output)
		arm_client(job.id.output)
		control_output(screen,.Arm)
	}

	begin_composition :: proc "contextless" (screen: int, surfaces: []Surface, frames: []Copy_Frame, cursor: protocol.Cursor_Update) {
		if floating.worker <= 0 { require(new_worker()) }
		before_client_loan(&surfaces[CLIENT_INDEX])
		floating.job = {version=render.VERSION,extent=floating.extent}
		floating.cursor = cursor if cursor != {} else scene_point.shown
		floating.dirty, floating.retried = false,false
		job := &floating.job
		solid :: protocol.GRID_CAPACITY*protocol.GRID_WINDOWS
		floating.submitted_order = floating.members.order
		for &w,i in floating.windows {
			g := &w.geometry
			if g.active != {} && !g.active.resize && !g.revoked { surfaces[i].area = outer_grid(g.active.area) }
		}
		prepare_loan(surfaces)
		for &p in floating.storage[solid:][:36] { p = {91,228,197} }
		for rank := len(floating.members.order)-1; rank >= 0; rank -= 1 {
			i := int(floating.members.order[rank])
			if i >= len(surfaces) { continue }
			s := &surfaces[i]
			if !s.visible || floating.windows[i].parked { continue }
			mode := indicators[i]
			if mode == .Serial { mode = .Inactive }
			paper := term.title_background(mode)
			if i == CLIENT_INDEX { client_header(s,mode,paper) }
			// A failure panel has no actionable title.
			w := &floating.windows[i]
			if w.geometry.window != 0 && (i == CLIENT_INDEX || frames[i].caret.version != 0) {
				pressed := pressed_title.command if pressed_title.window == w.geometry.window else Window_Command.None
				draw_window_frame(s.pixels,s.area,i,paper,term.title_accent(mode),frame_normal(w,s.area) != {},pressed)
			}
			if i == CLIENT_INDEX {
				require(render.append_layer(job,{area=s.area,offset=protocol.CLIENT_SLOT}))
				continue
			}
			require(render.append_layer(job,{area=s.area,offset=u32(i*protocol.GRID_CAPACITY)}))
			if indicators[i] == .Focused && frames[i].caret.version != 0 {
				require(render.append_layer(job,{area=caret_area(s.area,frames[i].caret),offset=solid}))
			}
		}
		// The draft and caret remain at their real size while the client
		// reflows. Four amber strips are proposals, never a client frame.
		for w in floating.windows {
			if w.parked { continue }
			r := w.outline
			if r == {} { continue }
			edges,ok := outline_edges(r,floating.extent)
			require(ok)
			for &p in floating.storage[solid+36:][:max(r.width,r.height)] { p = {255,180,72} }
			for edge in edges {
				require(render.append_layer(job,{area=edge,offset=solid+36}))
			}
		}
		stage_tasks(surfaces)
		arm_worker(screen)
	}

	// Only a confirmed worker exit frees its mappings and the reserved
	// role. Keep the complete input frozen across one fresh construction.
	retry_composition :: proc "contextless" (screen: int) {
		require(!floating.retried && rt.invoke(abi.SYS_ENDPOINT_INFO,floating.worker) == abi.CLOSED)
		floating.retried = true
		require(new_worker())
		arm_worker(screen)
	}

	advance_composition :: proc "contextless" (screen: int, result: abi.Request_Result) -> bool {
		ok := result.kind == .Replied && result.value == 0
		switch floating.step {
		case .Idle: require(false)
		case .Arm:
			require(ok)
			render.encode(rt.message(),&floating.job)
			output_queue.request = rt.invoke(abi.BUFFER_SUBMIT,floating.worker)
			if output_queue.request == abi.CLOSED { retry_composition(screen); return false }
			require(output_queue.request > 0)
			floating.step = .Draw
		case .Draw:
			if !ok { retry_composition(screen); return false }
			require(render.matches(rt.message(),floating.job.id))
			control_output(screen,.Switch)
		case .Switch:
			require(ok)
			floating.step = .Idle
			return true
		}
		return false
	}
}

when abi.OFFLINE_KIT {
	large_paint :: proc "contextless" (out: ^Frame_Output, f: ^Copy_Frame, s: ^Surface, m: ^abi.Message) -> (int,u64) {
		p: protocol.Grid_Frame
		if m.length != size_of(p) { return abi.INVALID,0 }
		copy((cast(^[size_of(p)]u8)&p)[:],m.bytes[:m.length])
		i := int(m.op-PAINT)
		w := &floating.windows[i]
		if !owns_window(&floating.members,i,{w.geometry.window,.Terminal,w.session}) { return abi.DENIED,0 }
		if p.size.serial != w.size.serial || p.size.snapshot == 0 || p.size.op != .Check {
			return abi.CANCELLED,0
		}
		g := &w.geometry
		resize := g.active.resize && g.pending == {}
		candidate := s^
		if resize {
			candidate.area = outer_grid(g.active.area)
			if g.revoked || p.size.extent != {candidate.area.width,candidate.area.height} {
				if !g.revoked { resize_notice(i,.Text) }
				refuse_resize(w)
				return abi.CANCELLED,0
			}
			if p.body.base != 0 { return abi.INVALID,0 }
		}
		if p.size.extent != {candidate.area.width,candidate.area.height} { return abi.CANCELLED,0 }
		if rc := check_bulk(out,f,&candidate,&p.body,true); rc != 0 { return rc,0 }
		if resize {
			rc := grid_size_call(w,p.size)
			if rc != 0 {
				if rc != abi.CANCELLED { refuse_resize(w) }
				return abi.CANCELLED,0
			}
		}
		addr := rt.invoke(abi.BUFFER_READ,protocol.LARGE_VIEW_PAGES)
		if addr <= 0 { return abi.DENIED,0 }
		src := (cast(^[protocol.GRID_CAPACITY]protocol.RGB)uintptr(addr))[:]
		if resize {
			w.painting = p.size
			old := s.area.width*s.area.height
			s.area = candidate.area
			count := s.area.width*s.area.height
			if count < old { for &px in s.pixels[count:old] { px = {} } }
		}
		n := 0
		for r in p.body.damage.rects[:p.body.damage.count] {
			if body,ok := grid_content(r); ok { p.body.damage.rects[n] = body; n += 1 }
		}
		p.body.damage.count = n
		output_queue.confirm[i] = p.body.base == 0 || p.body.selection != 0
		output_queue.prompt_route[i] = p.body.prompt_route
		unpack_parked(i,s)
		retain_bulk(out,f,s,&p.body,src)
		if resize { output_queue.cues[i] = indicators[i] }
		return 0,f.sequence
	}

	refuse_resize :: proc "contextless" (w: ^Live_Window) {
		g := &w.geometry
		if g.active.resize {
			_ = grid_size_call(w,{op=.Cancel,serial=w.size.serial})
		}
		w.toggle = false
		_ = reject_geometry(g,g.active)
		w.painting = {}
	}
}
