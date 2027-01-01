#+build freestanding
package compositor

import "os:abi"
import "os:gesture"
import rt "os:native"
import "os:protocol"
import "os:render"
import term "os:terminal"

// Two full-size windows exercise separate front and staging images. Neither
// client sees the other view, the desktop's actions or the device stream.
when ROUTING_TEST {
	// In the scene process, hold a synthetic primary press through the
	// real tagged presentation. This fixture has no pointer device grant.
	probe_button: Primary_Button
	probe_pixel: Point
	probe_window: Window_Id

	probe_focus_press :: proc "contextless" (m: ^abi.Message, windows: ^Grid_Windows, surfaces: []Surface, target: int) {
		request: Selection
		copy((cast(^[size_of(request)]u8)&request)[:], m.bytes[:size_of(request)])
		if request.kind == .Window {
			require(request.window == windows.ids[target-1] && !probe_button.down)
			probe_window = request.window
			return
		}
		require(request.kind == .Point)
		scene := Pointer_Scene{surfaces=surfaces,windows=windows^,header=FRAME_HEADER,layouts={1,1,{}}}
		probe_pixel = request.point
		hit := pointer_hit(&scene, nil, probe_pixel)
		probe_window = windows.ids[target-1]
		require(hit.window == probe_window)
		require(primary_press(&probe_button, hit, 0, {}) == .Select)
	}

	probe_focus_release :: proc "contextless" (windows: ^Grid_Windows, surfaces: []Surface, k: ^Keyboard) {
		// Simulate a newly authorized pointer route using the acknowledged
		// focus revision. Never hand a client this diagnostic route.
		route := Pointer_Route{windows.ids[k.target-1], k.revision}
		require(probe_window == route.window)
		if !probe_button.down { return } // Keyboard selection has no pointer release.
		require(!primary_release(&probe_button, route))
		scene := Pointer_Scene{surfaces=surfaces,windows=windows^,header=FRAME_HEADER,layouts={1,1,{}}}
		hit := pointer_hit(&scene, nil, probe_pixel)
		other := surfaces[2-k.target].area
		across := Point{other.x+1, other.y+80}
		require(pointer_hit(&scene, nil, across).window != route.window)
		probe_gestures(&scene, hit, route, across)
		require(probe_reflow(route))
		require(probe_close(route))
		require(probe_placement(route.window))
		require(probe_resize_feedback(route.window))
		require(probe_layout_mode(windows.ids[0],windows.ids[1]))
		require(probe_divider(windows.ids[0],windows.ids[1]))
		require(probe_switch_scope(windows.ids[0],windows.ids[1]))
		require(probe_maximize(windows.ids[0],windows.ids[1]))
		require(probe_minimize(windows.ids[0],windows.ids[1]))
		require(probe_keyboard_adjust(windows.ids[0],windows.ids[1]))
		require(probe_layout_recovery(windows.ids[0],windows.ids[1]))
		probe_resize(&scene, k.target-1)
	}

	// Exercise a delayed size change on a copy of the real scene. A
	// preview never grants input. Suppress a disputed edge during a switch.
	probe_resize :: proc "contextless" (scene: ^Pointer_Scene, slot: int) {
		original := scene.surfaces[slot].area
		g, ok := start_geometry(scene.windows.ids[slot], 1, {1920,1080}, original)
		edge := Point{original.x+original.width-1, original.y+80}
		smaller := original
		smaller.width -= 16
		require(ok && preview_geometry(&g, smaller, false))
		first, offered := next_geometry(&g, {1,true,true})
		smaller.width -= 16
		require(offered && preview_geometry(&g, smaller, true))
		require(pointer_hit(scene, nil, edge).window == g.window)
		ticket := render.Output_Ticket{1,1,{1,2,1}}
		require(!stage_geometry(&g, first, {first.area.width,first.area.height}, ticket))
		require(reject_geometry(&g, first))
		final, ready := next_geometry(&g, {2,true,false})
		require(ready && stage_geometry(&g, final, {smaller.width,smaller.height}, ticket))

		surfaces: [protocol.GRID_WINDOWS]Surface
		copy(surfaces[:], scene.surfaces)
		surfaces[slot].area = final.area
		pending := Pointer_Scene{surfaces=surfaces[:],windows=scene.windows,header=scene.header,layouts=scene.layouts}
		require(pointer_hit(scene, &pending, edge).window == 0)
		require(pointer_hit(scene, &pending, {original.x+1,edge[1]}).window == g.window)
		// Same pixel, different content interpretation. Until the switch
		// resolves, neither the press nor its release can perform an action.
		pending.layouts[slot] += 1
		ambiguous := pointer_hit(scene, &pending, {original.x+1,edge[1]})
		button: Primary_Button
		route := Pointer_Route{g.window,1}
		require(ambiguous == {} && primary_press(&button, ambiguous, g.window, route) == .Ignore)
		require(!primary_release(&button, route))
		require(finish_geometry(&g, ticket, true) && g.confirmed == smaller)
		require(pointer_hit(&pending, nil, edge).window == 0)

		// Widen continuously. A compatible in-flight layout remains
		// useful, but Escape during its switch requests the drag origin.
		wider := smaller
		wider.width += 8
		require(preview_geometry(&g, wider, false))
		live, sent := next_geometry(&g, {3,true,true})
		require(sent && preview_geometry(&g, original, false))
		ticket.sequence += 1
		require(stage_geometry(&g, live, {wider.width,wider.height}, ticket))
		require(escape_geometry(&g) && g.desired == smaller)
		require(finish_geometry(&g, ticket, true) && g.confirmed == wider)
		restore, retry := next_geometry(&g, {4,true,false})
		ticket.sequence += 1
		require(retry && stage_geometry(&g, restore, {smaller.width,smaller.height}, ticket))
		require(finish_geometry(&g, ticket, true) && g.confirmed == smaller)
	}

	// Stand in for a single client control. Time and distances are test
	// inputs. No application receives the other window's identity.
	probe_gestures :: proc "contextless" (scene: ^Pointer_Scene, hit: Pointer_Hit, route: Pointer_Route, across: Point) {
		r: gesture.Recognizer
		g := route.generation
		gesture.reconcile(&r, g, {4,3,100})
		start := gesture.Point{i64(hit.local[0]), i64(hit.local[1])}
		require(primary_press(&probe_button, hit, route.window, route) == .Deliver)
		require(gesture.consume(&r, {.Press,g,1,start,1,1}) == .Press)
		require(primary_release(&probe_button, route))
		require(gesture.consume(&r, {.Release,g,2,start,1,1}) == .Click)

		// Hold a simulated reader until both devices have contributed.
		// The complete drag must survive a return to the starting pixel.
		order: Event_Order
		box := Event_Inbox{drag_distance=r.settings.drag_distance}
		host: Pointer_Boundary
		binding := Pointer_Binding{route, 1}
		require(bind_events(&box, .Keys, g) && arm_pointer(&host, &box, binding, false, true))
		for cancel in ([2]bool{false, true}) {
			t: u64 = 10 if cancel else 3
			require(boundary_press(&host, &box, binding, t, hit, route.window) == .Deliver)
			outside, valid := boundary_motion(&host, &box, binding, scene, nil, across)
			require(valid && (outside[0] < 0 || outside[0] >= WIDTH))
			for e in ([3]Input_Event{
				{kind=.Key_Down, code=42, generation=g, time_ns=t, modifiers=1},
				{kind=.Button_Down, generation=g, mapping=binding.mapping, time_ns=t+1, modifiers=1, point=start},
				{kind=.Absolute, generation=g, mapping=binding.mapping, time_ns=t+2, modifiers=1, point=outside, combine=true},
			}) { require(admit_event(&order, &box, e) == .Queued) }
			// Simulate a frontend with verified continuity on both crossings.
			// The unverified case below must invalidate already copied input.
			proof := Drag_Continuity{binding, t}
			require(cross_viewport(&host, &box, false, proof))
			_, forwarded := boundary_motion(&host, &box, binding, scene, nil, across)
			require(!forwarded && cross_viewport(&host, &box, true, proof))
			back, live := boundary_motion(&host, &box, binding, scene, nil, probe_pixel)
			require(live && back == start)
			for e in ([2]Input_Event{
				{kind=.Absolute, generation=g, mapping=binding.mapping, time_ns=t+3, modifiers=1, point=back, combine=true},
				{kind=.Key_Up, code=42, generation=g, time_ns=t+4},
			}) { require(admit_event(&order, &box, e) == .Queued) }
			batch: [4]Input_Event
			require(read_events(&box, batch[:]) == 4)
			require(batch[0].kind == .Key_Down && batch[1].kind == .Button_Down)
			require(batch[2].kind == .Absolute && batch[3].kind == .Absolute)
			require(gesture.consume(&r, {.Press,g,batch[1].time_ns,batch[1].point,1,1}) == .Press)
			require(gesture.consume(&r, {.Move,g,batch[2].time_ns,batch[2].point,1,0}) == .Drag_Start)
			if cancel {
				require(!cross_viewport(&host, &box, false))
				require(!event_current(&box, batch[3]))
				require(gesture.reconcile(&r, 0, {}) == .Cancel)
				require(!boundary_release(&host, &box, binding, t, scene, nil))
				require(gesture.consume(&r, {.Release,g,t+5,start,1,1}) == .None)
				require(read_events(&box, batch[:]) == 1 && batch[0].kind == .Key_Up)
				continue
			}
			require(batch[3].modifiers == 1 && event_current(&box, batch[3]))
			require(gesture.consume(&r, {.Move,g,batch[3].time_ns,batch[3].point,1,1}) == .Drag)
			require(boundary_release(&host, &box, binding, t, scene, nil))
			require(admit_event(&order, &box, {kind=.Button_Up,generation=g, mapping=binding.mapping,time_ns=t+5,point=back}) == .Queued)
			require(read_events(&box, batch[:]) == 2 && batch[0].kind == .Key_Up)
			require(batch[1].kind == .Button_Up && batch[1].modifiers == 0)
			require(gesture.consume(&r, {.Release,g,batch[1].time_ns,batch[1].point,1,1}) == .Drag_End)
		}

		// Reauthorize after the interruption. Both sources borrow from
		// this reader's reserve. Revoke only the pointer while full.
		require(bind_events(&box,.Pointer,g+1,true,1))
		for i in 0..<48 {
			require(admit_event(&order,&box,{kind=.Key_Down,code=u16(i),generation=g}) == .Queued)
			require(admit_event(&order,&box,{kind=.Wheel,generation=g+1,mapping=1}) == .Queued)
		}
		require(admit_event(&order,&box,{kind=.Wheel,generation=g+1,mapping=1}) == .Lost)
		require(box.queues[.Keys].active && !box.queues[.Pointer].active)
		one: [1]Input_Event
		for i in 0..<48 {
			require(read_events(&box,one[:]) == 1 && one[0].kind == .Key_Down && one[0].code == u16(i))
		}
		require(read_events(&box,one[:]) == 0)
	}

	routing_desktop :: proc "contextless" () -> ! {
		clients := [2]int{rt.handle("left"), rt.handle("right")}
		actions := rt.handle("actions")
		require(rt.handle(protocol.KEYBOARD) == abi.NOT_FOUND && rt.handle("keys") == abi.NOT_FOUND)
		attach_actions(actions)
		scene := replace_service(rt.handle("scene_exit"), true)
		// Take ownership before attaching clients, just as on the boot grid.
		areas := Grid_Areas{{270,368,WIDTH,HEIGHT}, {990,368,WIDTH,HEIGHT}}
		source := send_layout(scene, areas[:], true)
		require(source > 0)
		// Retire the left window, then reopen its slot. Neither a stale
		// endpoint nor an old name on a current endpoint may select it.
		old: Window_Id
		paint := paint_grant(scene, 0, &old)
		require(paint > 0)
		detached := areas
		detached[0] = {}
		temporary := send_layout(scene, detached[:])
		require(temporary > 0)
		clear := Selection{version=SELECTION_VERSION, kind=.Clear}
		require(request_selection(source, clear) == abi.CLOSED)
		require(rt.request(paint, PAINT, "") == abi.CLOSED)
		rt.close(source)
		rt.close(paint)
		source = send_layout(scene, areas[:])
		require(source > 0)
		rt.close(temporary)
		points: [2]Point
		ids: [2]Window_Id
		for client, i in clients {
			area := areas[i]
			points[i] = {area.x+1, area.y+80}
			view := paint_grant(scene, i, &ids[i])
			require(view > 0 && ids[i] != old)
			if i == 0 {
				first := ids[i]
				rt.close(view)
				view = paint_grant(scene, i, &ids[i])
				require(view > 0 && first == ids[i])
			}
			require(request_selection(view, clear) == abi.DENIED)
			require(rt.request(client, CONTROL, "", view) == 0)
			rt.close(view)
		}
		selected := 0
		// Start with a point selection. Subsequent keyboard switches use
		// exact live identities on this same source grant.
		request := Selection{version=SELECTION_VERSION,kind=.Point,point=points[0]}
		members := [2]Mode_Member{{window=ids[0]},{window=ids[1]}}
		workspaces := [1]Switch_Workspace{{scene=1,id=1,display=1,members=members[:]}}
		history: Frame_History
		buffer: Switch_Buffer
		gesture: Window_Switch
		for {
			clear_focus(source)
			revision := select_target(source,request)
			// Reject both malformed and stale requests without cancelling
			// the pending presentation or turning a miss into a clear.
			require(request_selection(source, {version=SELECTION_VERSION, kind=.Window, window=old}) == abi.NOT_FOUND)
			require(request_selection(source, {version=SELECTION_VERSION, kind=.Point}) == abi.NOT_FOUND)
			require(rt.request(source, SOURCE, "12345678") == abi.INVALID)
			// Even the desktop's authorized hit-test route cannot inject.
			require(inject(source, revision, {.Press,'x'}) == abi.DENIED)
			require(focus_view(clients[selected], revision) == 0)
			desktop := Switch_Desktop{1,revision,ids[selected],1,workspaces[:]}
			require(remember_desktop(&history,desktop,ids[selected]))
			for {
				events := rt.wait_any([]int{actions, clients[0], clients[1]})
				require(events > 0 && !rt.ready(events, clients[1-selected]))
				if rt.ready(events, actions) {
					require(rt.request(actions, protocol.INPUT_ACTION, "") == int(protocol.Shortcut.Toggle_Focus))
					require(rt.request(actions, protocol.INPUT_ACTION, "") == abi.WOULD_BLOCK)
					// Try to exceed the budget while the editors have live drafts.
					extra := [3]protocol.Rect{areas[0], areas[1], {0, 0, WIDTH, HEIGHT}}
					require(send_layout(scene, extra[:]) == abi.NO_SPACE)
					// Wait for the old focus indicator to disappear before
					// asking the scene to activate the next window.
					require(rt.request(clients[selected], CONTROL, "-") == 0)
					view, eligible := switch_view(&buffer,desktop)
					require(eligible && step_switch(&gesture,view,&history,.Forward))
					choice := finish_switch(&gesture,view,.Commit)
					next, valid := switch_selection(&gesture,choice,view)
					require(valid && next.window == ids[1-selected])
					request, selected = next,1-selected
					break
				}
				// Leave the byte queued while the other process tries to
				// steal it, even giving it the current generation for the test.
				owner := clients[selected]
				generation := rt.request(owner, CONTROL, "?")
				require(generation > 0)
				token := transmute([8]u8)u64(generation)
				require(rt.request(clients[1-selected], CONTROL, string(token[:])) == 0)
				require(rt.request(owner, CONTROL, "+") == 0)
			}
		}
	}

	check_isolation :: proc "contextless" (slot, keys, status, target, view: int, generation: u64) {
		token := transmute([8]u8)generation
		own, other := protocol.input_route(slot), protocol.input_route(1-slot)
		require(rt.wait_any([]int{keys, status}, 0) == 0)
		require(rt.request(keys, other.read, string(token[:])) == abi.DENIED)
		require(rt.request(keys, own.read, string(token[:])) == abi.DENIED)
		require(rt.request(status, other.status, "") == abi.DENIED)
		require(rt.request(status, other.read, string(token[:])) == abi.DENIED)
		pause := [2]u8{protocol.INPUT_TARGET_VERSION, u8(protocol.Input_Target.Pause)}
		require(rt.request(target, other.target, string(pause[:])) == abi.DENIED)
		focus := [1]u8{u8(slot+1)}
		require(rt.request(target, protocol.INPUT_FOCUS, string(focus[:])) == abi.DENIED)
		require(rt.request(target, own.target, "x") == abi.INVALID)
		require(rt.request(keys, protocol.INPUT_ACTION, "") == abi.DENIED)
		require(rt.request(keys, protocol.KEY_EVENT, "") == abi.DENIED)
		require(rt.request(keys, protocol.KEY_RESET, "") == abi.DENIED)
		require(rt.request(keys, own.read, "x") == abi.INVALID)
		require(inject(view, generation, {.Press,'x'}) == abi.DENIED)
		// Rearming this reader must leave the other window's queued
		// byte and driver generation intact.
		arm := [2]u8{protocol.INPUT_TARGET_VERSION, u8(protocol.Input_Target.Start)}
		require(rt.request(target, own.target, string(arm[:])) == 0)
	}

	routing_client :: proc "contextless" (slot: int) -> ! {
		keys, status, target := rt.handle("keys"), rt.handle("status"), rt.handle("target")
		route := startup_route(keys, status, target)
		require(route == protocol.input_route(slot))
		for label in ([5]string{protocol.KEYBOARD, protocol.DISPLAY, "reset", "focus", "actions"}) {
			require(rt.handle(label) == abi.NOT_FOUND)
		}
		m, offers := rt.receive_offers()
		require(m.op == CONTROL && offers == 1 && m.length == 0)
		method := PAINT+u64(slot)
		view := rt.accept_endpoint(method, abi.REPLY_VALUE)
		require(view > 0)
		t := term.Terminal{row=1}
		copy(t.lines[0][:], transmute([]u8)string("Window A   00 events"))
		t.lines[0][7] += u8(slot)
		require(repaint(&t, view, .Inactive, method) == 0)
		arm := [2]u8{protocol.INPUT_TARGET_VERSION, u8(protocol.Input_Target.Start)}
		require(rt.request(target, route.target, string(arm[:])) == 0)
		m^ = {}
		rt.reply(0)

		current: protocol.Input_Status
		last_active: u64
		pending := false
		size, count: int
		for {
			watches := [3]int{abi.SELF, status, keys}
			events := rt.wait_any(watches[:2 if pending else 3])
			require(events > 0)
			if rt.ready(events, status) {
				before := current
				require(rt.request(status, route.status, "") == 0 && rt.message().length == size_of(current))
				copy((cast(^[size_of(current)]u8)&current)[:], rt.message().bytes[:size_of(current)])
				require(current.lost == 0 && current.generation > 0)
				pending = false
				require(rt.set_ready(CONTROL, false) == 0)
				if current.active != before.active {
					if before.active == 1 { last_active = before.generation }
					if current.active == 1 { require(current.generation > last_active) }
					if current.active == 0 { require(repaint(&t, view, .Inactive, method) == 0) }
				}
				continue
			}
			if rt.ready(events, keys) {
				require(current.active == 1)
				pending = true
				require(rt.set_ready(CONTROL, true) == 0)
				continue
			}
			m = rt.receive()
			require(m.op == CONTROL)
			result := 0
			if focus := focus_id(m); focus != 0 {
				require(current.active == 0 && !pending)
				require(repaint(&t, view, .Focused, method, focus=focus) == 0)
			} else if m.length == 1 && m.bytes[0] == '-' {
				require(current.active == 0 && !pending)
			} else if m.length == 8 {
				require(current.active == 0 && !pending)
				token: [8]u8
				copy(token[:], m.bytes[:8])
				check_isolation(slot, keys, status, target, view, transmute(u64)token)
			} else {
				ready := rt.wait_any([]int{keys, status}, 0)
				require(pending && m.length == 1 && rt.ready(ready, keys) && !rt.ready(ready, status))
				if m.bytes[0] == '?' {
					result = int(current.generation)
				} else {
					require(m.bytes[0] == '+')
					if last_active != 0 {
						stale := transmute([8]u8)last_active
						require(rt.request(keys, route.read, string(stale[:])) == abi.DENIED)
					}
					token := transmute([8]u8)current.generation
					key := rt.request(keys, route.read, string(token[:]))
					require(key > 0 && key < 128)
					pending = false
					require(rt.set_ready(CONTROL, false) == 0)
					count += 1
					t.lines[0][11], t.lines[0][12] = '0'+u8(count/10), '0'+u8(count%10)
					if key == 13 {
						t.row += 1
						require(t.row < t.rows)
						t.column, size = 0, 0
					} else {
						line := t.lines[t.row][:]
						require(protocol.edit_key(line[:t.columns-1], &size, &t.column, u8(key)) == 0)
						line[size] = 0
					}
					require(repaint(&t, view, .Focused, method) == 0)
				}
			}
			m^ = {}
			rt.reply(result)
		}
	}
}
