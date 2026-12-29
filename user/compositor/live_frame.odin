#+build freestanding
package compositor

import "os:abi"
import "os:protocol"
import "os:render"
import rt "os:native"

when abi.OFFLINE_KIT {
	// One ordered primary hold. The accepted press was tested against
	// the whole visible stack. Only its own top frame can be adjusted.
	live_drag: struct {
		stream: Frame_Stream,
		workspace: Mode_Workspace,
		scene: Frame_Scene,
		slot: int,
	}

	prime_frame :: proc "contextless" (i: int, g: ^Window_Geometry) {
		live_drag.slot = i
		work := protocol.Rect{0,0,g.extent[0],g.extent[1]}
		metrics := Frame_Metrics{FRAME_EDGE,FRAME_HEADER-FRAME_EDGE,0,32,100}
		ws := &live_drag.workspace
		ws.id,ws.scene,ws.base,ws.output = 1,1,1,g.generation
		ws.work,ws.metrics,ws.applied,ws.visibility = work,metrics,.Floating,.Visible
		ws.count = 1
		ws.members[0] = {window=g.window,minimum=inner_limit(protocol.GRID_MIN),maximum=inner_limit(protocol.GRID_MAX)}
		if i == CLIENT_INDEX {
			ws.members[0].minimum,ws.members[0].maximum = inner_limit({648,protocol.CLIENT_MIN[1]+protocol.CLIENT_FRAME_HEIGHT}),
			                                         inner_limit({968,protocol.CLIENT_MAX[1]+protocol.CLIENT_FRAME_HEIGHT})
		}
		s := &live_drag.scene
		s.extent,s.work,s.workspace,s.metrics = g.extent,work,ws.id,metrics
		s.layout.generation,s.layout.revision,s.layout.count = ws.scene,ws.base,1
		a := outer_grid(g.confirmed)
		s.layout.windows[0] = {key=u64(g.window),area=a,workspace=ws.id}
		s.views[0] = {image={g.confirmed.width,g.confirmed.height},menu={a.x+FRAME_EDGE,a.y+FRAME_EDGE,0,0},
		              content={area=g.confirmed,stride=u16(g.confirmed.width)}}
	}

	pressed_title: Title_Button

	show_title_press :: proc "contextless" (next: Title_Button) {
		if next != pressed_title { pressed_title,floating.dirty = next,true }
	}

	withdraw_grab :: proc "contextless" (lost: ^Point_Question = nil) {
		show_title_press({})
		s := &live_drag.stream
		w := &floating.windows[live_drag.slot]
		g := &w.geometry
		// An in-flight switch still has an exact result coming. Keep
		// its ticket and stop issuing motion beyond that switch. An
		// accepted resize already replaced the old pixels. Show it too.
		lapsed: Adjust_Owner
		if lost != nil { lapsed = lose_frame_prefix(s,lost,g) }
		if (g.pending != {} || w.painting != {}) && adjust_owns(&s.input.drag.adjust,g) {
			g.desired,g.dragging,g.final = g.active.area,false,false
			s.input = {}
		}
		withdraw_frame(s,g)
		s.lapsed = lapsed
	}

	live_frame_samples :: proc "contextless" (q: ^Point_Question, answer: ^Point_Answer, receipt: Point_Receipt) {
		show_title_press(receipt.pressed)
		if receipt.maximize != 0 {
			for w,i in floating.windows {
				if w.geometry.window == receipt.maximize { change_maximum(i); break }
			}
		}
		s := &live_drag.stream
		for i in 0..=int(q.count) {
			frame_boundary(s,q,i,&floating.windows[live_drag.slot].geometry)
			if i == int(q.count) { break }
			event,ok := frame_sample(s,q,answer,receipt,i)
			if !ok { continue }
			if event.kind == .Press {
				hit := answer.results[i]
				slot := int(hit.slot)-1
				if slot < 0 || slot >= len(floating.windows) { continue }
				g := &floating.windows[slot].geometry
				if floating.windows[slot].normal != {} || floating.windows[slot].toggle || g.window != hit.hit.window || g.active != {} || g.desired != g.confirmed { continue }
				prime_frame(slot,g)
				if int(floating.members.order[0]) != slot {
					raise_window(&floating.members.order,slot)
					floating.dirty = true
				}
			}
			g := &floating.windows[live_drag.slot].geometry
			target := Adjust_Target{1,s.interval,g.generation,1,g.window}
			frame_event(&s.input,event,target,&live_drag.workspace,&live_drag.scene,nil,nil,g)
		}
	}

	// Called only when the controller has the packed writer back.
	resize_notice :: proc "contextless" (i: int, notice: Resize_Notice) {
		w := &floating.windows[i]
		if w.notice == notice { return }
		w.notice = notice
		if output_queue.cues[i] == .Serial { output_queue.cues[i] = indicators[i] }
	}

	// Retain a single client offer and coalesce unissued motion.
	offer_geometry :: proc "contextless" (surfaces: []Surface) {
		for &w,i in floating.windows {
			g := &w.geometry
			if g.window == 0 || !surfaces[i].visible { continue }
			defer {
				preview: protocol.Rect
				if g.active.resize && w.painting == {} { preview = outer_grid(g.desired) }
				if w.outline != preview { w.outline,floating.dirty = preview,true }
				if preview != {} && g.final { resize_notice(i,.Waiting) }
				else if w.notice == .Waiting { resize_notice(i,.None) }
			}
			if i == CLIENT_INDEX {
				if scene_app.turn.pending != {} || scene_app.turn.correction { continue }
				if g.revoked && g.pending == {} {
					if g.active.resize { _ = offer_client(scene_app.turn.confirmed.size) }
					w.toggle = false
					_ = reject_geometry(g,g.active)
				}
			} else if g.revoked && g.pending == {} { refuse_resize(&w) }
			change,ok := next_geometry(g,{g.last_offer+1,true,true})
			if !ok { continue }
			resize_notice(i,.None)
			a := outer_grid(change.area)
			if !change.resize {
				// It takes effect when it joins an image. A withdrawal
				// before then leaves the shown placement alone.
				floating.dirty = true
				continue
			}
			if i == CLIENT_INDEX {
				if !fits_client(a,g.extent) || !offer_client(client_extent(a)) {
					w.toggle = false
					_ = reject_geometry(g,change)
					resize_notice(i,.Capacity)
				}
				continue
			}
			req := protocol.Grid_Size{op=.Offer,serial=w.size.serial,extent={a.width,a.height}}
			if grid_size_call(&w,req) != 0 {
				w.toggle = false
				_ = reject_geometry(g,change)
				resize_notice(i,.Capacity)
				continue
			}
		}
	}

	stage_placements :: proc "contextless" (id: protocol.Frame_Id) {
		for &w in floating.windows {
			g := &w.geometry
			if g.active == {} || g.revoked || g.active.resize && w.painting == {} { continue }
			if g.pending != {} {
				// Only an exact worker exit permits a new job to replace the
				// unswitched image. The same placement and pixels are retained.
				require(floating.retried && g.pending.frame.generation < id.generation)
				g.pending = {}
			}
			ticket := render.Output_Ticket{g.generation,id.sequence,id}
			a := g.active.area
			require(stage_geometry(g,g.active,{a.width,a.height},ticket))
		}
	}

	// No sample can postdate an unconfirmed layout. One switch is
	// outstanding and the next membership change must drain it first.
	PLACEMENT_PENDING :: max(u64)

	confirm_placements :: proc "contextless" (surfaces: []Surface) {
		if floating.shown_order != floating.submitted_order {
			retire_order(&scene_point,floating.shown_order,floating.submitted_order,u64(rt.monotonic_ns()))
			floating.shown_order = floating.submitted_order
		}
		for &w,i in floating.windows {
			if scene_point.confirmed_at[i] == PLACEMENT_PENDING {
				scene_point.confirmed_at[i] = u64(rt.monotonic_ns())
			}
			w.shown_outline = w.outline
			g := &w.geometry
			if g.pending == {} { continue }
			require(g.pending.frame == floating.job.id.output)
			before := g.confirmed
			if i == CLIENT_INDEX && w.painting != {} {
				// The user reversed a proposal or escaped a drag while the
				// switch was in flight. The candidate was really shown, but
				// cannot commit a new transform or become a checkpoint.
				if g.final && g.desired != g.active.area { scene_app.turn.withdrawn = true }
				if scene_app.turn.withdrawn {
					require(finish_geometry(g,g.pending,false))
					continue
				}
			}
			require(floating.remaps < max(u64)/2)
			w.mapping = max(u64)-floating.remaps
			floating.remaps += 1
			require(finish_geometry(g,g.pending,true))
			if i == CLIENT_INDEX { w.painting = {} }
			else if w.painting != {} {
				request := w.painting
				request.op = .Apply
				w.painting = {}
				if grid_size_call(&w,request) != 0 {
					// A later write cannot fit. The shown image was real.
					// Withhold disputed presses until the old grid is redrawn.
					g.desired,g.final,g.dragging = before,true,false
					_ = grid_size_call(&w,{op=.Cancel,serial=w.size.serial})
				}
			}
			retire_place(&scene_point,i,outer_grid(before),u64(rt.monotonic_ns()))
		}
	}
}
