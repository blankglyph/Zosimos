#+build freestanding
package compositor

import "os:abi"
import "os:protocol"
import "os:render"
import term "os:terminal"
import rt "os:native"

Client_Command :: enum u8 { Bind, Detach, Close, Poll, Panel, Lost, File_Result, Inquiry, Close_Focused }
Client_Control :: struct #packed {
	action: Client_Command,
	instance, scene: u64,
	requested: u32,
	length: u8,
	name: [255]u8,
	window: Window_Id,
}

when abi.OFFLINE_KIT {
	scene_app: struct {
		turn: Client_Turn,
		lease: protocol.Frame_Lease,
		identity: Client_Control,
		file: protocol.Window_File,
		selections: Selections,
		grant, offered: int,
		preview: protocol.Window_Preview,
		guarded, inspected: bool,
		event: protocol.Window_Event,
		read_started, detailed: bool,
		shown_ns, delivered_proposal, delivered_document: u64,
		hold: Client_Hold,
		input: protocol.Window_Input,
		ready, retry, refused: bool,
		last_close, generation, delivered, resume_revision: u64,
		lost: bool,
		previous: Surface,
		disputed: protocol.Rect,
	}

	notify_client :: proc "contextless" () {
		if scene_app.event.instance == 0 { return }
		scene_app.ready = true
		require(rt.set_ready(protocol.WINDOW_STREAM,true) == 0)
	}

	clear_client_input :: proc "contextless" (interrupted: bool) {
		e := &scene_app.event
		e.count,e.keys,e.click,e.click_at,e.point,e.interrupted = 0,{},0,0,{},u8(interrupted)
		scene_app.generation,scene_app.input = 0,{}
		if interrupted { scene_app.hold = {} }
	}

	client_generation :: proc "contextless" (generation: u64) {
		if scene_app.generation != generation {
			if !scene_app.detailed { clear_client_input(false) }
			else if scene_app.generation != 0 { clear_client_input(true) }
		}
		if scene_app.hold.generation != 0 && scene_app.hold.generation != generation { cancel_client_pointer() }
		scene_app.generation = generation
	}

	// Claim immediately before the synchronous handoff, including after
	// a renewal which did not require a visible focus transition.
	client_receipt :: proc "contextless" (generation: u64, count,click: u8) -> bool {
		q := Client_Receipt{POINT_VERSION,count,click,generation}
		packet := transmute([size_of(q)]u8)q
		return scene_focus > 0 && rt.request(scene_focus,protocol.INPUT_FOCUS,string(packet[:])) == 0
	}

	client_focus :: proc "contextless" (k: ^Keyboard) {
		e := &scene_app.event
		if e.instance == 0 { return }
		// A presentation already in flight when loss was reported cannot
		// acknowledge recovery. Only the next approved selection can.
		active := u8(k.target == CLIENT_INDEX+1 && panel.request.mode == .None &&
		             (!scene_app.lost || scene_app.resume_revision == k.revision))
		if active != e.active {
			if active == 0 { scene_app.delivered = 0; cancel_client_pointer() }
			if active == 0 && (e.count != 0 || e.click != 0) {
				clear_client_input(true)
			}
			if active != 0 && scene_app.lost { scene_app.lost,floating.dirty = false,true }
			e.active = active
			notify_client()
		}
	}

	client_slot :: proc "contextless" (size: protocol.Extent) -> []protocol.RGB {
		return floating.storage[protocol.CLIENT_SLOT:][:(size[0]+protocol.FRAME_WIDTH)*(size[1]+protocol.FRAME_HEIGHT)]
	}

	clear_slot :: proc "contextless" () {
		require(output_queue.request == 0 && rt.invoke(abi.BUFFER_SELF,protocol.CLIENT_SCENE_PAGES) > 0)
		clear_client_tail(cast(^[protocol.CLIENT_SCENE_PAGES*abi.PAGE]u8)raw_data(floating.storage))
	}

	prior_body :: proc "contextless" (restore: bool) {
		size := scene_app.turn.confirmed.size
		previous := (cast(^[protocol.CLIENT_BYTES/3]protocol.RGB)uintptr(abi.PRIVATE_BASE))[:]
		require(render.mirror_rows(client_slot(size),previous,size,0,int(size[1]),restore))
	}

	client_header :: proc "contextless" (s: ^Surface, mode: term.Input_Mode, paper: protocol.RGB) {
		width := int(s.area.width)
		render.compose_row([]render.Bound_Layer{},0,0,s.pixels[:FRAME_HEADER*width],paper)
		columns := int(title_buttons(s.area.width).x)/term.CELL_W
		origin,header_target = s.area,s
		defer header_target = nil
		t := term.Terminal{submit=chrome_tile}
		term.prepare_display(&t,{s.area.width,s.area.height},mode,paper)
		if scene_app.lost {
			text := "Input lost. F5 then Enter"
			if scene_app.event.interrupted != 0 { text = "Input lost. Waiting for app" }
			term.draw_caption(&t,text)
			return
		}
		c := window_controls.cue
		if c.window == scene_app.turn.confirmed.window.id && c.mode != .None {
			text := "Move   Arrows   Enter OK   Esc"
			if c.mode == .Menu { text = "M Move  S Size  N Min  X Max  W Close" }
			if c.mode == .Resize {
				text = "Resize  Tab edge  Arrows  Enter / Esc"
			}
			term.draw_caption(&t,text)
			return
		}
		if floating.windows[CLIENT_INDEX].notice == .Capacity { term.draw_caption(&t,"Size unavailable. Try smaller."); return }
		term.draw_caption(&t,"App")
		n := min(int(scene_app.identity.length),columns-19)
		term.title_text(&t,term.TITLE_X+4*term.CELL_W,term.TITLE_Y,string(scene_app.identity.name[:n]))
		if scene_app.event.close != 0 { term.title_text(&t,(columns-11)*term.CELL_W,term.TITLE_Y,"Closing...") }
	}

	bind_client :: proc "contextless" (cmd: Client_Control, windows: ^Grid_Windows, s: ^Surface) -> int {
		if len(floating.storage) != protocol.CLIENT_PIXELS { return protocol.NO_SURFACE }
		name := cmd.name
		if cmd.instance == 0 || cmd.scene == 0 || !protocol.window_request(cmd.requested) ||
		   !protocol.valid_selector(string(name[:cmd.length])) { return abi.INVALID }
		if scene_app.event.instance != 0 {
			if scene_app.identity == cmd { return int(scene_app.turn.confirmed.window.id) }
			return abi.BUSY
		}
		work := task_extent(floating.extent,strip.guide)
		size := protocol.CLIENT_INITIAL
		a,ok := render.place_client(size,work,552,224)
		saved := strip.recovery.frames[CLIENT_INDEX]
		if saved.id != 0 && fits_client(saved.area,work) { a,size,ok = saved.area,client_extent(saved.area),true }
		if !ok { return protocol.NO_SURFACE }
		h := rt.mint_endpoint(protocol.WINDOW_STREAM)
		if h <= 0 { return protocol.NO_ROUTE }
		id := bind_window(windows,CLIENT_INDEX)
		key := Window_Binding{id,.Application,h}
		g,valid := start_geometry(id,u64(id),work,inner_grid(a))
		if id == 0 || !valid || !attach_window(&floating.members,CLIENT_INDEX,key) {
			windows.ids[CLIENT_INDEX] = 0
			rt.close(h)
			return protocol.NO_INSTANCE
		}
		strip.recovery.frames[CLIENT_INDEX] = {}
		w := &floating.windows[CLIENT_INDEX]
		w^ = {geometry=g,mapping=u64(id),home=a}
		if saved.id != 0 {
			w.parked = strip.recovery.parked & task_bit(CLIENT_INDEX) != 0
			w.normal = saved.normal
		} else { raise_window(&floating.members.order,CLIENT_INDEX) }
		s^ = {a,floating.storage[protocol.CLIENT_SLOT:],false}
		scene_app.identity = cmd
		scene_app.turn.confirmed = {key,cmd.scene,0,size}
		scene_app.turn.wanted = {key,cmd.scene,1,size}
		scene_app.event = {version=protocol.WINDOW_VERSION,instance=cmd.instance,epoch=cmd.scene,proposal=1,size=size}
		notify_client()
		return int(id)
	}

	unbind_client :: proc "contextless" (windows: ^Grid_Windows,s: ^Surface,f: ^Copy_Frame) {
		key := scene_app.turn.confirmed.window
		require(output_queue.request == 0 && key.id != 0)
		if window_controls.slot == CLIENT_INDEX { stop_adjustment() }
		if live_drag.slot == CLIENT_INDEX { withdraw_grab() }
		require(rt.revoke(protocol.WINDOW_STREAM) == 0 && rt.revoke(protocol.WINDOW_DOCUMENT) == 0)
		require(rt.set_ready(protocol.WINDOW_STREAM,false) == 0)
		require(detach_window(&floating.members,CLIENT_INDEX,key))
		drop_creator()
		drop_grant(&scene_app.offered)
		drop_grant(&scene_app.grant)
		rt.close(key.authority)
		erase_parked(CLIENT_INDEX)
		clear_slot()
		for &b in (cast(^[protocol.CLIENT_BYTES]u8)uintptr(abi.PRIVATE_BASE))[:] { b = 0 }
		retire_place(&scene_point,CLIENT_INDEX,s.area,u64(rt.monotonic_ns()))
		scene_point.confirmed_at[CLIENT_INDEX] = PLACEMENT_PENDING
		indicators[CLIENT_INDEX],output_queue.cues[CLIENT_INDEX] = .Serial,.Serial
		if strip.highlight == key.id { strip.highlight = 0 }
		forget_task(&strip.history,CLIENT_INDEX)
		windows.ids[CLIENT_INDEX],floating.windows[CLIENT_INDEX] = 0,{}
		s^,f^,scene_app = {},{},{}
		floating.dirty = true
	}

	submit_client :: proc "contextless" (p: protocol.Window_Submit,s: ^Surface) -> int {
		e,t := &scene_app.event,&scene_app.turn
		if p.call.sequence == 0 || p.call.sequence != e.settled+1 || p.proposal != e.proposal ||
		   p.size != e.size || !owns_window(&floating.members,CLIENT_INDEX,t.confirmed.window) { return abi.CANCELLED }
		img := render.Client_Image{p.size,p.offset,p.stride,p.limit,u32(p.call.version),u32(p.scale),u32(p.flags),.RGB24_sRGB}
		_,ok := render.visible_end(img,e.size,protocol.CLIENT_BYTES)
		if p.format != protocol.RGB24_SRGB || !ok { return abi.INVALID }
		w := &floating.windows[CLIENT_INDEX]
		g := &w.geometry
		if g.active.resize && g.revoked { return abi.CANCELLED }
		if t.pending != {} || t.correction || output_queue.request != 0 || (s.visible && w.parked) || hidden[CLIENT_INDEX] != 0 {
			scene_app.retry = true
			return abi.WOULD_BLOCK
		}
		area := s.area
		if g.active.resize { area = outer_grid(g.active.area) }
		if e.size != client_extent(area) || !fits_client(area,g.extent) { return abi.CANCELLED }
		addr := rt.invoke(abi.BUFFER_READ,protocol.CLIENT_PAGES)
		if addr <= 0 { return addr }
		// The writer is local to this instance and scene. Allocation 2
		// belongs to the worker's separate final output.
		id,valid := protocol.begin_frame_write(&scene_app.lease,e.epoch,1)
		require(valid && protocol.submit_frame(&scene_app.lease,id))
		require(take_submission(t,t.wanted,p.call.sequence,&scene_app.lease,id,addr))
		scene_app.previous = s^
		clear_slot()
		source := (cast([^]u8)uintptr(addr))[:protocol.CLIENT_BYTES]
		require(render.copy_client(client_slot(e.size),e.size,img,source))
		s.visible,s.area = true,area
		if g.active.resize {
			w.painting = {serial=e.proposal,extent=e.size}
			w.outline = {}
			resize_notice(CLIENT_INDEX,.None)
		}
		floating.dirty = true
		return 0
	}

	serve_client :: proc "contextless" (m: ^abi.Message,s: ^Surface) {
		e := &scene_app.event
		if m.op != protocol.WINDOW_STREAM || e.instance == 0 ||
		   m.length != size_of(protocol.Window_Call) && m.length != size_of(protocol.Window_Submit) {
			m^ = {}; rt.reply(abi.DENIED); return
		}
		p: protocol.Window_Submit
		copy((cast(^[size_of(p)]u8)&p)[:],m.bytes[:m.length])
		n := m.length
		m^ = {}
		c := p.call
		read := c.action == .Next || c.action == .Next_Input
		if c.version != protocol.WINDOW_VERSION || c.instance != e.instance ||
		   (c.epoch != e.epoch && !(read && c.epoch == 0)) { rt.reply(abi.DENIED); return }
		if c.action == .Submit && n == size_of(p) {
			rc := submit_client(p,s)
			if rc != 0 { rt.reply(rc); return }
			result := rt.try_reply(0)
			require(result == 0 || result == abi.ABANDONED)
			id := scene_app.lease.id
			require(protocol.finish_frame_read(&scene_app.lease,id,scene_app.lease.readers[0]))
			require(protocol.collect_frame_release(&scene_app.lease,id))
			if result != 0 { scene_app.turn.withdrawn = true }
			return
		}
		if n != size_of(c) { rt.reply(abi.INVALID); return }
		if c.action >= .Choose_Open && c.action <= .Choose_Clear { rt.reply(choose_call(c)); return }
		if c.action == .Preview || c.action == .Decline { rt.reply(inspect_file(c,m)); return }
		if c.action == .Resume {
			valid := e.active != 0 && !scene_app.lost && c.sequence == e.close &&
			         (!scene_app.detailed && e.close == 0 || e.proposal == scene_app.delivered_proposal &&
			          e.document == scene_app.delivered_document) &&
			         scene_app.delivered != 0 && client_receipt(scene_app.delivered,0,0)
			m^ = {}
			rt.reply(0 if valid else abi.CANCELLED)
			return
		}
		if read && c.sequence == 0 {
			detailed := c.action == .Next_Input
			if scene_app.read_started && detailed != scene_app.detailed { rt.reply(abi.INVALID); return }
			if !scene_app.ready { rt.reply(abi.WOULD_BLOCK); return }
			if (e.count != 0 || e.click != 0 || scene_app.input.count != 0) && !client_receipt(scene_app.generation,e.count,e.click) { clear_client_input(true) }
			m^ = {length=size_of(e^)}
			copy(m.bytes[:],(cast(^[size_of(e^)]u8)e)[:])
			if detailed {
				d := &scene_app.input
				d.version = protocol.INPUT_DETAIL_VERSION
				m.length = size_of(protocol.Window_Batch)
				copy(m.bytes[size_of(e^):],(cast(^[size_of(d^)]u8)d)[:])
			}
			rc := rt.try_reply(0)
			if rc == abi.ABANDONED {
				if detailed { clear_client_input(true) }
				return
			}
			scene_app.read_started,scene_app.detailed = true,detailed
			require(rc == 0 && rt.set_ready(protocol.WINDOW_STREAM,false) == 0)
			if scene_app.lost && e.interrupted != 0 { floating.dirty = true }
			// The next staged prefix may belong to a different activation.
			scene_app.delivered = scene_app.generation
			// The original event cannot carry a key view. A client checking
			// Resume before confirming close must still be able to refuse
			// a stale or repeated answer without suppressing Escape.
			if e.close != 0 && e.count != 0 && !protocol.matches_window_view(e,scene_app.input.key_view,e.presented) {
				scene_app.delivered = 0
			}
			scene_app.delivered_proposal,scene_app.delivered_document = e.proposal,e.document
			clear_client_input(false)
			scene_app.ready = false
			return
		}
		if e.close != 0 && e.close == c.sequence && (c.action == .Stay || c.action == .Close) {
			if c.action == .Stay {
				e.close,scene_app.refused,floating.dirty = 0,true,true
				require(rt.set_ready(SOURCE,true) == 0)
				notify_client()
			}
			rt.reply(0)
			return
		}
		rt.reply(abi.INVALID)
	}
}

when abi.OFFLINE_KIT {
	arm_client :: proc "contextless" (output: protocol.Frame_Id) {
		t := &scene_app.turn
		if t.pending == {} && !t.correction { return }
		if floating.retried && t.output != {} {
			require(t.output.generation < output.generation)
			t.output = {}
		}
		// Epoch identifies the scene. The output generation belongs to
		// a separately replaceable renderer and must match its real grant.
		if t.correction { require(arm_correction(t,output,floating.epoch)) }
		else { require(arm_submission(t,t.frame,output,floating.epoch)) }
	}

	// A released writer can already be in use again. Rollback therefore
	// uses only the controller's never-lent mirror. A moved window keeps
	// its independent, confirmed placement.
	restore_client :: proc "contextless" (s: ^Surface) {
		t := &scene_app.turn
		w := &floating.windows[CLIENT_INDEX]
		g := &w.geometry
		if w.painting != {} {
			if g.active.resize {
				require(g.pending == {} && reject_geometry(g,g.active))
			}
			w.painting,w.toggle = {},false
			require(offer_client(t.confirmed.size))
		}
		clear_slot()
		s^ = scene_app.previous
		if s.visible {
			s.area = outer_grid(g.confirmed)
			prior_body(true)
		}
		floating.dirty = true
	}

	// No output has been armed, so these bytes cannot have appeared.
	// Never promote a declined loan into a worker job.
	before_client_loan :: proc "contextless" (s: ^Surface) {
		t := &scene_app.turn
		w := &floating.windows[CLIENT_INDEX]
		if t.pending == {} || t.output != {} { return }
		if !t.withdrawn && !w.geometry.revoked && !(w.parked && scene_app.previous.visible) { return }
		scene_app.event.settled = t.revision
		require(settle_submission(t,t.frame,{},false,&scene_app.lease))
		restore_client(s)
		notify_client()
	}

	confirm_client :: proc "contextless" (s: ^Surface,f: ^Copy_Frame) {
		t,e := &scene_app.turn,&scene_app.event
		if t.correction {
			require(settle_correction(t,floating.job.id.output,true))
			retire_place(&scene_point,CLIENT_INDEX,scene_app.disputed,u64(rt.monotonic_ns()))
			scene_app.disputed = {}
			scene_app.shown_ns = u64(rt.monotonic_ns())
			notify_client()
		}
		if t.pending == {} { return }
		e.settled = t.revision
		require(settle_submission(t,t.frame,floating.job.id.output,true,&scene_app.lease))
		if t.correction {
			scene_app.disputed = s.area
			restore_client(s)
			return
		}
		if f.published == 0 {
			scene_point.confirmed_at[CLIENT_INDEX] = u64(rt.monotonic_ns())
			require(rt.set_ready(SOURCE,true) == 0)
		}
		f.published,e.presented = e.settled,e.settled
		scene_app.shown_ns = u64(rt.monotonic_ns())
		// The old mirror survived until successful matching publication.
		// Refresh from the released scene, never the client's writer.
		// A hidden first frame was already saved when it was parked.
		if hidden[CLIENT_INDEX] == 0 { prior_body(false) }
		notify_client()
	}

	client_control :: proc "contextless" (screen: int,cmd: Client_Control,k: ^Keyboard,windows: ^Grid_Windows,
	                                     surfaces: []Surface,frames: []Copy_Frame) -> int {
		s,f := &surfaces[CLIENT_INDEX],&frames[CLIENT_INDEX]
		if cmd.action == .Bind { return bind_client(cmd,windows,s) }
		e := &scene_app.event
		if cmd.instance == 0 || cmd.instance != e.instance { return abi.NOT_FOUND }
		#partial switch cmd.action {
		case .Lost:
			if cmd.scene != e.epoch { return abi.DENIED }
			scene_app.delivered = 0
			clear_client_input(true)
			scene_app.lost,scene_app.resume_revision,floating.dirty = true,0,true
			e.active = 0
			notify_client()
			return 0
		case .Inquiry:
			if cmd.scene != e.epoch { return abi.DENIED }
			if r := active_choice(); r != nil {
				write_result(r)
				r.state = .Picking
				return 0
			}
			return abi.NOT_FOUND
		case .File_Result:
			if cmd.scene != e.epoch { return abi.DENIED }
			if scene_app.offered > 0 { return 0 }
			// New and Save As can retire the last controller-supplied
			// grant without accepting a replacement Open.
			if scene_app.grant <= 0 || scene_app.file.serial == 0 { return 3 }
			return 1 if scene_app.grant > 0 && scene_app.file.serial == e.document else 2
		case .Poll:
			if f.published == 0 { return 0 }
			if scene_app.refused { scene_app.refused = false; return 2 }
			return 1
		case .Detach:
			if k.target == CLIENT_INDEX+1 { return abi.BUSY }
			drain_output(screen,k,surfaces,frames)
			unbind_client(windows,s,f)
			return 0
		case .Close, .Close_Focused:
			if cmd.action == .Close_Focused {
				// The same withdrawal and retained selection as separate
				// requests. Nothing can submit the neutral cue in between.
				// A lost target, busy frame or pending close uses the normal
				// route. Do not affect focus on this refusal.
				if !can_reselect_for_close(k,cmd.window,windows.ids[CLIENT_INDEX],cmd.scene,e,
				                           s.visible,f.published,scene_app.last_close) ||
				   scene_app.lost || panel.request.mode != .None || floating.windows[CLIENT_INDEX].parked ||
				   output_queue.request != 0 || scene_app.turn.pending != {} || scene_app.turn.correction {
					return abi.BUSY
				}
				rc := select_scene(0,false,k,windows,surfaces,frames,screen)
				client_focus(k)
				if rc > 0 {
					rc = select_scene(CLIENT_INDEX+1,true,k,windows,surfaces,frames,screen)
					client_focus(k)
				}
				update_key_readiness(k,surfaces)
				if rc <= 0 { return rc if rc != 0 else abi.CLOSED }
			}
			if e.close != 0 { return abi.BUSY }
			if scene_app.last_close == max(u64) { return abi.NO_SPACE }
			cancel_client_pointer()
			scene_app.last_close += 1
			e.close = scene_app.last_close
			// A close supersedes an in-flight draft image. It cannot
			// change the separate application draft or discard decision.
			if scene_app.turn.pending != {} { scene_app.turn.withdrawn = true }
			notify_client()
			floating.dirty = true
			return 0
		}
		return abi.INVALID
	}
}

when abi.OFFLINE_KIT {
	client_view :: proc "contextless" (time: u64) -> u64 {
		t := &scene_app.turn
		return input_view(scene_app.event.presented,scene_app.shown_ns,time,
		                  t.pending != {} || t.withdrawn || t.correction || t.confirmed.size != scene_app.event.size)
	}

	cancel_client_pointer :: proc "contextless" () {
		if cancel_points(&scene_app.input,&scene_app.hold) {
			scene_app.delivered = 0
			notify_client()
		}
	}

	detailed_samples :: proc "contextless" (q: ^Point_Question, a: ^Point_Answer, r: Point_Receipt) {
		e := &scene_app.event
		if e.interrupted != 0 { return }
		if r.cancelled {
			cancel_client_pointer()
			scene_app.input.cancelled = 1
			notify_client()
			return
		}
		if r.changes != 0 { client_generation(r.generation) }
		if e.interrupted != 0 { notify_client(); return }
		id := CLIENT_INDEX
		if a.windows[id] != scene_app.turn.confirmed.window.id || a.mappings[id] != floating.windows[id].mapping ||
		   scene_app.turn.confirmed.size != e.size { cancel_client_pointer(); return }
		route := Client_Hold{r.generation,a.mappings[id],a.origins[id]}
		for result,i in a.results[:a.count] {
			if q.escapes & (u32(1)<<uint(i)) != 0 { cancel_client_pointer() }
			admitted := r.changes & (u32(1)<<uint(i)) != 0
			if !admitted { route.generation = scene_app.hold.generation }
			else { route.generation = r.generation }
			key,ok := bound_hit(&floating.members,result,a)
			content := ok && key == scene_app.turn.confirmed.window && !result.hit.frame
			sample := q.samples[i]
			if client_point(&scene_app.input,&scene_app.hold,sample,result,admitted,content,
			                route,e.size,client_view(sample.time_ns),e.count,r.modifiers[i]) { notify_client() }
		}
		if q.escapes & (u32(1)<<uint(a.count)) != 0 { cancel_client_pointer() }
	}

	client_samples :: proc "contextless" (k: ^Keyboard, q: ^Point_Question,answer: ^Point_Answer,receipt: Point_Receipt) {
		e := &scene_app.event
		if e.active == 0 || k.target != CLIENT_INDEX+1 { return }
		if scene_app.detailed { detailed_samples(q,answer,receipt); return }
		if receipt.clicks == 0 { return }
		for result,i in answer.results[:answer.count] {
			if receipt.clicks & (u32(1)<<uint(i)) == 0 { continue }
			key,ok := bound_hit(&floating.members,result,answer)
			if !ok || key != scene_app.turn.confirmed.window || result.hit.frame ||
			   result.hit.mapping != floating.windows[CLIENT_INDEX].mapping { continue }
			local := result.hit.local
			if local[0] < FRAME_EDGE || local[1] < FRAME_HEADER { continue }
			client_generation(receipt.generation)
			e.point,e.click,e.click_at = {local[0]-FRAME_EDGE,local[1]-FRAME_HEADER},1,e.count
			notify_client()
		}
	}
}

when abi.OFFLINE_KIT {
	offer_client :: proc "contextless" (size: protocol.Extent) -> bool {
		t,e := &scene_app.turn,&scene_app.event
		if t.wanted.proposal == max(u64) { return false }
		next := Client_Offer{t.confirmed.window,t.confirmed.epoch,t.wanted.proposal+1,size}
		if !request_size(t,next) { return false }
		cancel_client_pointer()
		e.size,e.proposal = next.size,next.proposal
		notify_client()
		return true
	}
}
