#+build freestanding
package compositor

import "os:abi"
import rt "os:native"
import "os:protocol"

when abi.OFFLINE_KIT {
	// Private per process. Only the input owner holds the device endpoint.
	// Only the scene owns a cursor and the visible geometry.
	points: Point_Stream
	scene_point: Scene_Point
	scene_cue, flight_cue: Pointer_Cue

	point_exchange :: proc "contextless" (g: ^Input_Group, m: ^abi.Message) -> int {
		if g.scene <= 0 || g.desktop <= 0 { return abi.CLOSED }
		a: Point_Answer
		copy((cast(^[size_of(a)]u8)&a)[:],m.bytes[:size_of(a)])
		m^ = {}
		now := rt.monotonic_ns()
		if a.version != POINT_VERSION { return abi.INVALID }
		if a.ticket != 0 {
			receipt: Point_Receipt
			if !finish_points(&points,g,&a,now,&receipt) { return abi.CANCELLED }
			m.length = size_of(receipt)
			copy(m.bytes[:],(cast(^[size_of(receipt)]u8)&receipt)[:])
			return 0
		}
		if a.shown.serial != 0 {
			if a != (Point_Answer{version=POINT_VERSION,shown=a.shown}) { return abi.INVALID }
			return 0 if acknowledge_invitation(&points.recovery,a.shown) else abi.CANCELLED
		}
		s := &g.targets[g.selected]
		if a.revision != 0 {
			if a != (Point_Answer{version=POINT_VERSION,revision=a.revision}) { return abi.INVALID }
			return 0 if take_window_turn(s,a.revision) else abi.CANCELLED
		}
		if a.count > PANEL_ROOM || a != (Point_Answer{version=POINT_VERSION,count=a.count}) { return abi.INVALID }
		if g.selected == CLIENT_INDEX && s.active && s.count != 0 && !points.reset &&
		   a.count != 0 && s.staged < CLIENT_ROOM {
			room := a.count
			if room != PANEL_ROOM { room = min(room,u32(keys_before_point(&points,s))) }
			if room > 0 { return collect_keys(s,m,room) }
		}
		if s.adjust.turn.count != 0 && !points.reset {
			if points.ticket == max(u64) { return abi.NO_SPACE }
			points.ticket += 1
			turn := offer_window_turn(s,g.selected,points.ticket)
			buf := transmute([size_of(turn)]u8)turn
			m.length = u64(copy(m.bytes[:],buf[:]))
			return 0
		}
		q: Point_Question
		if !ask_scene(&points,g,now,&q) { return abi.WOULD_BLOCK }
		m.length = size_of(q)
		copy(m.bytes[:],(cast(^[size_of(q)]u8)&q)[:])
		return 0
	}

	// No client call is involved in this exchange. A stalled input owner
	// must not pin the scene behind a question or an unacknowledged answer.
	point_call :: proc "contextless" (answer: ^Point_Answer) -> int {
		m := rt.message()
		m^ = {op=protocol.INPUT_FOCUS,length=size_of(answer^)}
		copy(m.bytes[:],(cast(^[size_of(answer^)]u8)answer)[:])
		h := rt.submit(scene_focus,abi.REPLY_VALUE)
		if h <= 0 { return h }
		ev, rc := rt.wait_until([]int{h},rt.monotonic_ns()+POINT_LIMIT_NS)
		result, err := rt.collect(h,rc != 0 || ev.expired)
		if err != 0 { rt.close(h); return err }
		if result.kind != .Replied { return abi.CANCELLED }
		return result.value
	}

	published_scene :: proc "contextless" (windows: ^Grid_Windows, surfaces: []Surface, frames: []Copy_Frame) -> Pointer_Scene {
		scene := Pointer_Scene{surfaces=surfaces, windows=windows^, header=FRAME_HEADER}
		scene.floating,scene.order = floating.factory > 0,floating.shown_order
		if scene.floating { scene.popup = start_popup(floating.extent,start_menu.shown) }
		scene.next = floating.submitted_order if floating.step != .Idle else floating.members.order
		scene.later = floating.members.order
		scene.reordering = scene.floating && (scene.order != scene.next || scene.next != scene.later)
		for &id, i in scene.windows.ids {
			scene.owners[i] = .Terminal
			if i == CLIENT_INDEX {
				scene.owners[i] = .Application
				if scene_app.turn.correction || scene_app.turn.withdrawn {
					scene.disputed[4*i+2],scene.disputed[4*i+3] = surfaces[i].area,scene_app.previous.area
					if scene_app.turn.correction { scene.disputed[4*i+3] = scene_app.disputed }
				}
			}
			if frames[i].published == 0 || output_queue.revoked[i] || stopped_shells[i] {
				id = 0
			} else if scene.floating {
				w := &floating.windows[i]
				parked := strip.shown.parked & task_bit(i) != 0
				if parked { scene.parked |= task_bit(i) }
				if w.parked || parked { id = 0 }
				// A reveal also disputes the previously exposed peer.
				if w.parked != parked { scene.disputed[4*i] = surfaces[i].area }
				scene.layouts[i] = w.mapping
				g := &w.geometry
				if g.active != {} {
					scene.disputed[4*i],scene.disputed[4*i+1] = outer_grid(g.confirmed),outer_grid(g.active.area)
				}
				if i != CLIENT_INDEX || !(scene_app.turn.correction || scene_app.turn.withdrawn) {
					scene.disputed[4*i+2],scene.disputed[4*i+3] = w.outline,w.shown_outline
				}
			} else { scene.layouts[i] = u64(id) }
		}
		return scene
	}

	scene_points :: proc "contextless" (k: ^Keyboard, windows: ^Grid_Windows, extent: protocol.Extent,
	                                   surfaces: []Surface, frames: []Copy_Frame, closing: bool) {
		answer := Point_Answer{version=POINT_VERSION}
		if panel.armed { answer.count = PANEL_ROOM }
		else if scene_app.event.active != 0 { answer.count = CLIENT_ROOM-u32(scene_app.event.count) }
		if point_call(&answer) != 0 { return }
		answer.count = 0
		m := rt.message()
		if m.length == PLAIN_KEYS || m.length == size_of(Client_Keys) {
			if (m.length == size_of(Client_Keys)) == (!panel.armed && scene_app.detailed) { deliver_keys(k,m) }
			return
		}
		if m.length == size_of(Window_Turn) {
			turn: Window_Turn
			copy((cast(^[size_of(turn)]u8)&turn)[:],m.bytes[:m.length])
			answer.revision = turn.ticket
			if point_call(&answer) == 0 { apply_window_turn(k,windows,&turn) }
			else { stop_adjustment() }
			return
		}
		q: Point_Question
		if m.length != size_of(q) { return }
		copy((cast(^[size_of(q)]u8)&q)[:],m.bytes[:size_of(q)])
		scene := published_scene(windows,surfaces,frames)
		if q.reset != 0 && scene.floating {
			cancel_client_pointer()
			frame_boundary(&live_drag.stream,&q,0,&floating.windows[live_drag.slot].geometry)
			withdraw_grab()
		}
		c := &window_controls
		menu := Window_Menu{focus=int(k.target),shown=c.shown.mode,changed_at=c.changed_at,
		                    unsettled=c.shown != c.cue || c.flight != c.shown}
		if scene.floating {
			menu.tasks,menu.tasks_at = active_tasks(),strip.changed_at
			menu.start,menu.start_at = start_menu.shown,start_menu.changed_at
			menu.start_pending = start_menu.shown != start_menu.mode || start_menu.shown != start_menu.flight
			if panel.request.mode != .None || panel.shown != 0 {
				menu.start = .Disabled
				if layout,ok := strip_plan(extent,FLOATING_LIMIT); ok { menu.panel = layout.guide }
			}
			menu.changing = closing || scene_app.turn.correction || scene_app.turn.withdrawn || requested_parking() != strip.shown.parked || menu.tasks != strip.sent || menu.focus != strip.shown_focus ||
			                floating.step != .Idle && (strip.flight_focus != strip.shown_focus ||
			                strip.flight.frames != strip.shown.frames ||
			                strip.flight.parked != strip.shown.parked)
		}
		if surfaces[0].area == {} && surfaces[1].area == {} && surfaces[CLIENT_INDEX].area == {} {
			menu.empty = true
			menu.changed_at = max(menu.changed_at,scene_point.confirmed_at[0],scene_point.confirmed_at[1])
		}
		if !resolve_points(&scene_point,extent,&scene,k.revision,&q,&answer,menu) { return }
		if point_call(&answer) != 0 {
			if scene.floating { withdraw_grab(&q); cancel_client_pointer() }
			return
		}
		if scene.floating {
			receipt: Point_Receipt
			if m.length != size_of(receipt) { withdraw_grab(&q); cancel_client_pointer(); return }
			copy((cast(^[size_of(receipt)]u8)&receipt)[:],m.bytes[:m.length])
			if receipt.ticket != q.ticket { withdraw_grab(&q); cancel_client_pointer(); return }
			panel_points(menu.panel,&q,&answer,receipt)
			live_frame_samples(&q,&answer,receipt)
			client_samples(k,&q,&answer,receipt)
		}
		if q.cue != scene_cue {
			scene_cue = q.cue
			for s, i in surfaces {
				if s.visible && output_queue.cues[i] == .Serial { output_queue.cues[i] = indicators[i] }
			}
		}
	}

	// Sample all ready work, including an output already in flight.
	// At most one question turn before checking receiver and output again.
	wait_scene :: proc "contextless" (screen: int, k: ^Keyboard, windows: ^Grid_Windows, extent: protocol.Extent,
	                                 surfaces: []Surface, frames: []Copy_Frame, due := 0, closing := false) -> rt.Events {
		watch := [5]int{abi.SELF,screen,0,0,0}
		// During close we already hold CONTROL. Do not poll for another call.
		first := int(closing)
		n := 2
		if output_queue.request > 0 { watch[n] = output_queue.request; n += 1 }
		if scene_focus > 0 { watch[n] = scene_focus; n += 1 }
		if start_menu.wait > 0 { watch[n] = start_menu.wait; n += 1 }
		ev: rt.Events
		rc: int
		if due > 0 { ev, rc = rt.wait_until(watch[first:n],due) }
		else { ev, rc = rt.wait_events(watch[first:n]) }
		require(rc == 0 && !rt.is_closed(&ev,screen))
		if start_menu.wait > 0 && rt.is_ready(&ev,start_menu.wait) { finish_shutdown() }
		if rt.is_closed(&ev,scene_focus) {
			cancel_client_pointer()
			dismiss_start()
			stop_adjustment()
			if floating.factory > 0 { withdraw_grab() }
			rt.close(scene_focus)
			scene_focus = 0
			strip.sent,strip.highlight = {},0
			dismiss_panel()
			flight_cue = {}
			scene_cue = {state=.Unavailable}
			for s, i in surfaces {
				if s.visible && output_queue.cues[i] == .Serial { output_queue.cues[i] = indicators[i] }
			}
			scene_point = {confirmed_at=scene_point.confirmed_at,vacated=scene_point.vacated,earlier=scene_point.earlier,pending={shape=protocol.CURSOR_HIDE},
			               flight=scene_point.flight,shown=scene_point.shown}
		} else if rt.is_ready(&ev,scene_focus) {
			scene_points(k,windows,extent,surfaces,frames,closing)
		}
		return ev
	}
}
