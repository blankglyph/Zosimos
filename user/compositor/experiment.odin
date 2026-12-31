#+build freestanding
package compositor

// Shared by the boot grid and the isolated scene and terminal diagnostics.
// Each role runs in a separate address space.
import "base:intrinsics"
import "os:abi"
import rt "os:native"
import "os:protocol"
import term "os:terminal"

REGISTER :: 10
CONTROL  :: protocol.SESSION_CONTROL
PAINT    :: 12
SCREEN_READ :: protocol.SCREEN_READ
BOOT_GRID :: #config(BOOT_GRID, false)
ROUTING_TEST :: #config(INPUT_ROUTING_TEST, false)
TERMINAL_DEMO :: BOOT_GRID || #config(TERMINAL_DEMO, false)
WIDTH    :: protocol.WINDOW_WIDTH when TERMINAL_DEMO else 144
HEIGHT   :: protocol.WINDOW_HEIGHT when TERMINAL_DEMO else 96
#assert(PAINT+protocol.GRID_WINDOWS <= SOURCE)
SCENE_SLOTS :: FLOATING_LIMIT when abi.OFFLINE_KIT else WINDOWS
WINDOWS  :: protocol.GRID_WINDOWS when BOOT_GRID else 1 when TERMINAL_DEMO else 2

require :: proc "contextless" (ok: bool) {
	if !ok { rt.exit(1) }
}

Peer :: struct { route, completion: int }
Terminal_Grants :: struct {
	snapshot, writer: int,
	layout: protocol.Terminal_Layout,
}

start :: proc "contextless" (name: string, extra: rt.Grant = {}, access: ^Terminal_Grants = nil,
                             layout: protocol.Terminal_Layout = .Grid) -> Peer {
	// One private registration route per launch. Only the compositor
	// receives PRESENT. The clients never get the other client's endpoint.
	ready := rt.mint_endpoint(REGISTER)
	require(ready > 0)
	defer {
		require(rt.revoke(REGISTER) == 0)
		require(rt.close(ready) == 0)
	}
	scene := name == "scene"
	grants := [3]rt.Grant{{"ready", ready}, extra, {}}
	when BOOT_GRID && !ROUTING_TEST {
		if !scene {
			owner := rt.mint_endpoint(protocol.DESKTOP_LIFETIME)
			require(owner > 0)
			grants[2] = {"desktop", owner}
		}
	}
	if scene { grants[1] = {"screen", rt.handle(protocol.DISPLAY)} }
	args := [1]string{"flow"}
	method :: protocol.WINDOW_LAUNCH when BOOT_GRID else protocol.LAUNCH
	n := 3 if grants[2].handle > 0 else 2 if grants[1].handle > 0 else 1
	wait := rt.launch_request(rt.handle(protocol.LAUNCHER), method, grants[:n],
	                          name, args[:1 if layout == .Flow else 0])
	if grants[2].handle > 0 { rt.close(grants[2].handle) }
	when BOOT_GRID {
		// The desktop collects a view that died before registration
		// against the same per-window budget as a fault during redraw.
		if wait <= 0 { return {} }
	}
	require(wait > 0)
	events := rt.wait_any([]int{abi.SELF, wait})
	when BOOT_GRID {
		if rt.ready(events, wait) { return {completion=wait} }
	}
	require(rt.ready(events, abi.SELF))
	m, offers := rt.receive_offers()
	terminal := name == "terminal"
	require(m.op == REGISTER && m.length == 0 && offers == (6 if terminal else 1))
	route := rt.accept_endpoint(CONTROL, abi.REPLY_HANDLE if scene else abi.REPLY_VALUE)
	require(route > 0)
	info: int
	if terminal {
		reader := rt.accept_endpoint(protocol.READ, abi.REPLY_VALUE)
		writer := rt.accept_endpoint(protocol.WRITE, abi.REPLY_VALUE)
		require(access != nil && reader > 0 && writer > 0)
		access.snapshot = rt.accept_endpoint(SCREEN_READ, abi.REPLY_VALUE)
		editor := rt.accept_endpoint(protocol.TERMINAL_EDIT, abi.REPLY_VALUE)
		info = rt.accept_endpoint(protocol.TERMINAL_INFO, abi.REPLY_VALUE)
		require(access.snapshot > 0 && editor > 0 && info > 0)
		launcher := rt.handle(protocol.LAUNCHER)
		grants := []rt.Grant{{"terminal.read", reader}, {protocol.OUTPUT, writer},
		                    {"terminal.launch", launcher}, {"terminal.edit", editor}}
		shell := rt.launch_on(launcher, grants, "interpreter")
		require(shell > 0)
		// Shell restart is tested separately in the ordinary boot image.
		require(rt.close(shell) == 0)
		rt.close(reader)
		rt.close(editor)
		access.writer = writer
		rt.message()^ = {}
	}
	rt.reply(0)
	if terminal {
		reported, rc := rt.terminal_layout(info)
		require(rc == 0 && reported == layout)
		require(rt.request(info, SCREEN_READ, "") == abi.DENIED)
		require(rt.request(info, protocol.WRITE, "bad") == abi.DENIED)
		rt.close(info)
		access.layout = reported
	}
	return {route, wait}
}

register :: proc "contextless" (scene: bool) {
	ready := rt.handle("ready")
	control := rt.mint_endpoint(CONTROL, scene)
	require(rt.request(ready, REGISTER, "", control) == 0)
	rt.close(control)
	rt.close(ready)
}

connect :: proc "contextless" (layout: ^Layout, extent: protocol.Extent, clients: []Peer, reverse: bool) -> (Peer, int) {
	scene := start("scene")
	views: [2]int
	require(layout.count == len(clients) && layout.count <= len(views))
	for saved, i in layout.windows[:layout.count] {
		window, ok := restore_placement(saved, extent)
		require(ok && window.key <= u64(len(clients)))
		bytes := transmute([size_of(protocol.Rect)]u8)window.area
		views[i] = rt.request(scene.route, CONTROL, string(bytes[:]))
		require(views[i] > 0)
	}
	// The first client to redraw after the restart is the top window.
	// A repaint underneath it must respect the supervisor's saved order.
	for j in 0..<layout.count {
		i := layout.count-1-j if reverse else j
		peer := clients[layout.windows[i].key-1]
		slot := [1]u8{u8(i)}
		input := rt.request(scene.route, CONTROL, string(slot[:]))
		require(input > 0)
		rt.message()^ = abi.Message{op=CONTROL}
		rt.handle_list()[0] = u64(views[i])
		rt.handle_list()[1] = u64(input)
		require(rt.invoke(abi.SYS_CALL, peer.route, 2, abi.REPLY_VALUE) == 0)
		require(rt.close(input) == 0)
		require(rt.close(views[i]) == 0)
	}
	source := rt.request(scene.route, CONTROL, "source")
	require(source > 0)
	return scene, source
}

read_byte :: proc "contextless" () -> u8 {
	b, rc := rt.read_byte(rt.handle(protocol.INPUT))
	require(rc == 0)
	return b
}

screen_extent :: proc "contextless" (screen: int) -> protocol.Extent {
	require(rt.request(screen, protocol.PRESENT, protocol.PRESENT_QUERY) == 0)
	extent: protocol.Extent
	require(rt.message().length == size_of(extent))
	copy((cast(^[size_of(extent)]u8)&extent)[:], rt.message().bytes[:size_of(extent)])
	return extent
}

supervise :: proc "contextless" () -> ! {
	clients := [2]Peer{start("tile"), start("tile")}
	screen := rt.handle(protocol.DISPLAY)
	rt.write("scene ready\r\n")
	x := u32(read_byte())
	// Launch order differs from stacking order. Each association must
	// follow the saved key even when presentation order changes.
	extent := screen_extent(screen)
	layout: Layout
	require(next_generation(&layout))
	windows := []Placement{
		{2, 1, 7, {400+x,300,WIDTH,HEIGHT}},
		{1, 1, 7, {472+x,348,WIDTH,HEIGHT}},
	}
	require(commit_layout(&layout, layout.generation, 1, extent, windows))
	scene, source := connect(&layout, extent, clients[:], false)
	back := Point{401+x,301}
	overlap := Point{473+x,349}
	require(inject(source, 0, {.Press,'?'}) == abi.DENIED)
	first := select_point(source, back)
	type_key(source, first, clients, 1)
	// Leave a key queued and held across a switch. Neither window may
	// receive it once the new focus interval starts.
	require(inject(source, first, {.Press,'?'}) == 0)
	second := select_point(source, overlap)
	require(inject(source, first, {.Repeat,'?'}) == abi.DENIED)
	require(inject(source, second, {.Release,'?'}) == abi.INVALID)
	check_readers(clients, -1)
	type_key(source, second, clients, 0)
	rt.write("scene live\r\n")
	require(read_byte() == 'x')
	require(inject(source, second, {.Press,'!'}) == 0)
	require(rt.request(scene.route, CONTROL, "") == abi.CLOSED)
	result, rc := rt.wait(scene.completion)
	require(rc == 0 && result.kind == .Faulted)
	require(rt.close(scene.route) == 0)
	require(inject(source, second, {.Press,'?'}) == abi.CLOSED)
	require(rt.close(source) == 0)
	// The failed compositor cannot be trusted to clean up its own output.
	require(rt.revoke_descendants(screen) == 0)
	extent = screen_extent(screen)
	require(submit(screen, protocol.PRESENT, {0,0,extent[0],extent[1]}, {}) == 0)
	require(next_generation(&layout))
	require(!commit_layout(&layout, layout.generation-1, 2, extent, nil))
	rt.write("scene lost\r\n")
	// Pause only to let QMP inspect the blank scanout.
	require(read_byte() == 'r')
	_, fresh := connect(&layout, screen_extent(screen), clients[:], true)
	require(inject(fresh, second, {.Press,'?'}) == abi.DENIED)
	check_readers(clients, -1)
	rt.write("scene restored\r\n")
	type_key(fresh, select_point(fresh, back), clients, 1)
	rt.write("scene updated\r\n")
	type_key(fresh, select_point(fresh, overlap), clients, 0)
	rt.write("scene focused\r\n")
	for { rt.receive() }
}

submit :: proc "contextless" (view: int, op: u64, r: protocol.Rect, color: protocol.RGB) -> int {
	require(protocol.encode_rect(rt.message(), r, []protocol.RGB{color}))
	rt.message().op = op
	when abi.GPU_GRID {
		if op == protocol.PRESENT { return stage_tile(view) }
	}
	return rt.invoke(abi.SYS_CALL, view, 0, abi.REPLY_VALUE)
}

send_frame :: proc "contextless" (view: int, method: u64, command: Frame_Command,
                                 r: protocol.Rect = {}, colors: []protocol.RGB = nil, focus: u64 = 0, caret: Grid_Caret = {}) -> int {
	require(encode_frame(rt.message(), method, command, r, colors, focus, caret))
	return rt.invoke(abi.SYS_CALL, view, 0, abi.REPLY_VALUE)
}

draw_tile :: proc "contextless" (view: int, method: u64, value: u8) {
	require(send_frame(view, method, {.Acquire,0}) == 0)
	sequence: u64
	require(rt.message().length == size_of(sequence))
	copy((cast(^[size_of(sequence)]u8)&sequence)[:], rt.message().bytes[:size_of(sequence)])
	require(send_frame(view, method, {.Acquire,0}) == abi.BUSY)
	require(send_frame(view, method, {.Paint,sequence}, {WIDTH,0,1,1}, []protocol.RGB{{}}) == abi.INVALID)
	require(send_frame(view, method, {.Paint,sequence}, {0,0,WIDTH,HEIGHT}, []protocol.RGB{{value,80,160}}) == 0)
	require(send_frame(view, method, {.Paint,sequence}, {0,0,WIDTH,8}, []protocol.RGB{{32,value,64}}) == 0)
	require(send_frame(view, method, {.Present,sequence}) == 0)
	require(send_frame(view, method, {.Present,sequence}) == abi.INVALID)
}

client :: proc "contextless" () -> ! {
	require(rt.handle("screen") == abi.NOT_FOUND && rt.handle(protocol.DISPLAY) == abi.NOT_FOUND)
	require(rt.handle(protocol.INPUT) == abi.NOT_FOUND)
	require(rt.startup().display == {})
	register(false)
	view, input: int
	method, keys: u64
	// This byte represents unsaved work. The supervisor sends no content
	// on reconnect, only a fresh, surface-specific capability.
	value: u8
	for {
		m, offers := rt.receive_offers()
		require(m.op == CONTROL && m.length == 0)
		changed := false
		if offers == 0 {
			changed = read_keys(input, keys, &value)
		} else {
			require(offers == 2)
			if view > 0 {
				require(rt.request(view, method, "") == abi.CLOSED)
				require(rt.request(input, keys, "") == abi.CLOSED)
				require(rt.close(input) == 0)
				require(rt.close(view) == 0)
				require(rt.invoke(abi.SYS_ENDPOINT_INFO, view) == abi.DENIED)
			}
			view = rt.accept_endpoint()
			require(rt.invoke(abi.SYS_ENDPOINT_INFO, view) == abi.REPLY_VALUE)
			method = rt.message().op
			require(method == PAINT || method == PAINT+1)
			keys = KEYS + (method-PAINT)
			input = rt.accept_endpoint(keys, abi.REPLY_VALUE)
			require(input > 0)
			require(rt.request(input, keys ~ 1, "") == abi.DENIED)
			require(rt.request(input, SOURCE, "") == abi.DENIED)
			require(rt.request(input, keys, "bad") == abi.INVALID)
			require(rt.request(view, method ~ 1, "") == abi.DENIED)
		}
		if changed || offers > 0 { draw_tile(view, method, value) }
		rt.message()^ = {}
		rt.reply(int(changed))
	}
}

// The standalone serial experiments launch through the ordinary app
// catalog. They have no authority to request private launch memory.
when !BOOT_GRID { diagnostic_pixels: [WINDOWS*2*WIDTH*HEIGHT]protocol.RGB }
BACKGROUND :: protocol.RGB{27,40,57} when TERMINAL_DEMO else protocol.RGB{14,21,32}

// The scene is the only writer. Hold all tiles from one scene operation
// behind the same synchronous acknowledgement, including trusted chrome.
when abi.GPU_GRID { output_pending: bool }

stage_tile :: proc "contextless" (screen: int) -> int {
	rc := rt.invoke(abi.SYS_CALL, screen, 0, abi.REPLY_VALUE)
	when abi.GPU_GRID {
		require(rc == 0)
		output_pending = true
	}
	return rc
}

finish_output :: proc "contextless" (screen: int) {
	when abi.GPU_GRID {
		if !output_pending { return }
		when abi.GPU_TIMING { schedule.hint = {} }
		require(rt.request(screen, protocol.PRESENT, protocol.PRESENT_COMMIT) == 0)
		output_pending = false
	}
}

display_tile :: proc "contextless" (screen: int, area: protocol.Rect, pixels: []protocol.RGB) {
	require(protocol.encode_rect(rt.message(), area, pixels))
	require(stage_tile(screen) == 0)
}

composite :: proc "contextless" () -> ! {
	storage: []protocol.RGB
	when abi.BULK {
		when abi.OFFLINE_KIT {
			floating.members.order,floating.shown_order,floating.submitted_order = initial_stack,initial_stack,initial_stack
			floating.factory = rt.handle("renderer")
			if floating.factory > 0 {
				start_menu.mode = .Closed
				private_pages := rt.startup().private_pages
				require(private_pages == 0 || private_pages == protocol.SCENE_PRIVATE)
				pages,pixels := protocol.scene_span(private_pages != 0)
				addr := rt.invoke(abi.BUFFER_SELF,pages)
				require(addr > 0)
				floating.storage = (cast([^]protocol.RGB)uintptr(addr))[:pixels]
				storage = floating.storage[:protocol.GRID_CAPACITY*protocol.GRID_WINDOWS]
			}
		}
		if storage == nil {
			addr := rt.invoke(abi.BUFFER_SELF, protocol.FRONT_PAGES)
			require(addr > 0)
			storage = (cast(^[protocol.GRID_WINDOWS*protocol.WINDOW_PIXELS]protocol.RGB)uintptr(addr))[:]
		}
	} else when BOOT_GRID {
		require(rt.startup().private_pages == protocol.GRID_PAGES)
		when #config(MEMORY_TEST, false) {
			pages := cast(^[protocol.GRID_PAGES*abi.PAGE]u8)uintptr(abi.PRIVATE_BASE)
			for b in pages[:] { require(b == 0) }
		}
		storage = (cast(^[protocol.GRID_PIXELS]protocol.RGB)uintptr(abi.PRIVATE_BASE))[:]
	} else {
		storage = diagnostic_pixels[:]
	}
	screen := rt.handle("screen")
	extent := screen_extent(screen)
	when abi.OFFLINE_KIT { floating.extent = extent }
	full := protocol.Rect{0,0,extent[0],extent[1]}
	require(submit(screen, protocol.PRESENT, full, BACKGROUND) == 0)
	finish_output(screen)
	when !BOOT_GRID { register(true) }
	surfaces: [SCENE_SLOTS]Surface
	frames: [SCENE_SLOTS]Copy_Frame
	when !abi.BULK { output: Frame_Output }
	keyboard: Keyboard
	windows: Grid_Windows
	when BOOT_GRID { keyboard.revision = 1 }
	// Grid indices are permanent session slots, including empty ones.
	count := len(surfaces) if BOOT_GRID else 0
	for {
		when abi.BULK {
			synchronous_control = false
			m, offers := receive_scene(screen, &keyboard, surfaces[:], frames[:], &windows, extent)
		} else { m, offers := rt.receive_offers() }
		when abi.OFFLINE_KIT {
			if m.op == SOURCE && m.length == size_of(protocol.Selection_Result) {
				rc := deliver_selection(m,offers)
				m^ = {}
				rt.reply(rc)
				continue
			}
			if m.op == SOURCE && (m.length == size_of(protocol.Window_File) || m.length == size_of(protocol.Window_Preview)) {
				rc := change_file(m,offers)
				m^ = {}
				rt.reply(rc)
				continue
			}
			if m.op == protocol.WINDOW_DOCUMENT && offers == 0 { file_pickup(m); continue }
		}
		if offers != 0 { m^ = {}; rt.reply(abi.INVALID); continue }
		when abi.OFFLINE_KIT {
			if m.op == protocol.WINDOW_STREAM || m.op == protocol.WINDOW_DOCUMENT {
				serve_client(m,&surfaces[CLIENT_INDEX])
				continue
			}
			if m.op == SOURCE && m.length == 1 && (m.bytes[0] == 'N' || m.bytes[0] == 'R') {
				rc := protocol.NO_SURFACE
				if floating.factory <= 0 {
					// Fixed terminal layouts leave this margin clear.
					text := "Apps need fewer device connections." if m.bytes[0] == 'R' else "Apps need more desktop memory."
					drain_output(screen,&keyboard,surfaces[:],frames[:])
					synchronous_control = true
					hint_line(screen,{0,0,extent[0],64},0,text,BACKGROUND,{234,234,234})
					finish_output(screen)
					rc = 0
				}
				m^ = {}
				rt.reply(rc)
				continue
			}
			if m.op == SOURCE && (m.length == size_of(Panel_Request) || m.length == 1 && m.bytes[0] == 'A') {
				rc := panel_control(m)
				rt.reply(rc)
				continue
			}
			if m.op == SOURCE && m.length == size_of(Client_Control) {
				cmd: Client_Control
				copy((cast(^[size_of(cmd)]u8)&cmd)[:],m.bytes[:m.length])
				m^ = {}
				rc := client_control(screen,cmd,&keyboard,&windows,surfaces[:],frames[:])
				rt.reply(rc)
				continue
			}
		}
		when SERVICE_TEST {
			if m.op == SOURCE && m.length == 4 && (string(m.bytes[:4]) == "fail" || string(m.bytes[:4]) == "exit") {
				exit_during_paint = m.bytes[0] == 'e'
				fault_during_paint = true
				m^ = {}
				rt.reply(0)
				continue
			}
		}
		when BOOT_GRID {
			if m.op == SOURCE && m.length == 2 && (m.bytes[0] == 'f' || m.bytes[0] == 'x') {
				when abi.BULK {
					drain_output(screen, &keyboard, surfaces[:], frames[:])
					synchronous_control = true
				}
				slot, lost := int(m.bytes[1]), m.bytes[0] == 'x'
				rc := failed_panel(screen, slot, &keyboard, surfaces[:], frames[:], lost)
				if rc == 0 && lost { windows.ids[slot] = 0 }
				when abi.OFFLINE_KIT {
					if rc == 0 && floating.factory > 0 { drain_output(screen, &keyboard, surfaces[:], frames[:]) }
				}
				finish_output(screen)
				m^ = {}
				rt.reply(rc)
				continue
			}
		}
		when BOOT_GRID && !ROUTING_TEST {
			if m.op == SOURCE && m.length == 3 && m.bytes[0] == 's' {
				rc := abi.INVALID
				if m.bytes[1] == protocol.SHELL_RECOVERY_VERSION && m.bytes[2] < 1<<len(stopped_shells) {
					when abi.BULK {
						drain_output(screen, &keyboard, surfaces[:], frames[:])
						synchronous_control = true
					}
					rc = show_stopped_shells(screen, &keyboard, surfaces[:], frames[:], m.bytes[2])
				}
				rt.message()^ = {}
				rt.reply(rc)
				continue
			}
			if m.op == SOURCE && m.length == 2 && (m.bytes[0] == '?' || m.bytes[0] == 'w') {
				i := int(m.bytes[1])
				if i >= len(surfaces) { rt.reply(abi.INVALID); continue }
				if keyboard.target == 0 {
					mode := term.Input_Mode.Interrupted if m.bytes[0] == '?' else term.Input_Mode.Waiting
					draw_indicator(screen, i, &surfaces[i], frames[i].caret, mode)
					finish_output(screen)
				}
				rt.message()^ = {}
				rt.reply(0)
				continue
			}
		}
		when abi.OFFLINE_KIT {
			if m.op == SOURCE && (m.length == 1 && m.bytes[0] == 'L' || m.length == 9 && m.bytes[0] == 'm' ||
			                     m.length == size_of(Task_Layout)) {
				rc := task_request(m,&windows,&keyboard,surfaces[:],frames[:])
				if rc != 0 || m.length != size_of(Task_Layout) { m^ = {} }
				rt.reply(rc)
				continue
			}
		}
		if m.op == SOURCE || (m.op >= KEYS && m.op < KEYS+u64(count)) {
			serve_input(&keyboard, &windows, surfaces[:count], frames[:count], m, screen)
			when abi.OFFLINE_KIT { client_focus(&keyboard) }
			continue
		}
		if m.op == CONTROL {
			when BOOT_GRID {
				// Init can wake an idle scene after the display has withdrawn
				// PRESENT. A desktop with a live screen cannot force this exit.
				if m.length == 1 && m.bytes[0] == 'q' {
					if rt.invoke(abi.SYS_ENDPOINT_INFO, screen) == abi.CLOSED { rt.exit(0) }
					m^ = {}
					rt.reply(abi.DENIED)
					continue
				}
				paint := m.length == 3 && m.bytes[0] == 'r' && m.bytes[1] == SELECTION_VERSION
				eligible: ^Grid_Windows
				when abi.BULK {
					drain := !paint
					when abi.OFFLINE_KIT { drain = drain || floating.factory > 0 }
					if drain {
						when abi.OFFLINE_KIT {
							// A close may arrive while the renderer still reads
							// the pair. Only a survivor retaining focus can
							// accept new hits during that wait.
							peer: Grid_Windows
							if floating.factory > 0 && surfaces[0].area != {} && surfaces[1].area != {} &&
							   m.length >= 2 && m.bytes[0] == 'l' {
								areas, rc := decode_grid(m, extent)
								if rc == 0 && (areas[0] == {}) != (areas[1] == {}) {
									for area, i in areas {
										if area != {} && keyboard.target == i+1 { peer.ids[i] = windows.ids[i] }
									}
									if keyboard.target == CLIENT_INDEX+1 { peer.ids[CLIENT_INDEX] = windows.ids[CLIENT_INDEX] }
									eligible = &peer
								}
							}
						}
						if m.length >= 2 && m.bytes[0] == 't' {
							if _, status := decode_grid(m, extent); status == 0 { cancel_selection(frames[:]) }
						}
						drain_output(screen, &keyboard, surfaces[:], frames[:], eligible)
						synchronous_control = true
					}
				}
				slot := -1
				if paint { slot = int(m.bytes[2]) }
				when abi.OFFLINE_KIT {
					before: [SCENE_SLOTS]protocol.Rect
					for s, i in surfaces { before[i] = s.area }
				}
				h := grid_control(m, &windows, slot, &keyboard, screen, extent, storage, surfaces[:WINDOWS], frames[:WINDOWS])
				finish_output(screen)
				when abi.OFFLINE_KIT {
					// A moving sibling keeps its already published image.
					// Establish the new hit region only after the switch.
					if h > 0 && !paint {
						// The old read loan ended before grid_control. Submit the
						// survivor now, then collect points and control normally
						// while the worker draws. Only its switch confirms hits.
						closing := eligible != nil && floating.dirty
						if closing {
							begin_batch(screen, &keyboard, surfaces[:], frames[:])
						} else if floating.factory > 0 {
							drain_output(screen, &keyboard, surfaces[:], frames[:])
						}
						for s, i in surfaces {
							if s.area == before[i] { continue }
							// Closing a window can uncover a resized sibling
							// without moving it. Keep the old bounds through
							// confirmation even after its frame was retired.
							vacated := floating.factory > 0 && before[i] != {}
							if vacated { retire_place(&scene_point,i,before[i],u64(rt.monotonic_ns())) }
							// The empty hint is actionable on the fixed grid too.
							if vacated || s.area == {} || frames[i].published != 0 {
								scene_point.confirmed_at[i] = PLACEMENT_PENDING if closing else u64(rt.monotonic_ns())
							}
						}
					}
				}
				m^ = {}
				if h > 0 && paint {
					bytes := transmute([size_of(Window_Id)]u8)windows.ids[slot]
					m.length = u64(copy(m.bytes[:], bytes[:]))
				}
				if h > 0 { rt.reply(0, h) } else { rt.reply(h) }
				continue
			}
			if m.length == 0 { intrinsics.trap() }
			if m.length == 1 || m.length == len("source") {
				op := u64(SOURCE)
				if m.length == 1 {
					require(int(m.bytes[0]) < count)
					op = KEYS+u64(m.bytes[0])
				} else {
					require(string(m.bytes[:m.length]) == "source")
				}
				grant := rt.mint_endpoint(op)
				require(grant > 0)
				m^ = {}
				rt.reply(0, grant)
				continue
			}
			r: protocol.Rect
			if m.length != size_of(r) { m^ = {}; rt.reply(abi.INVALID); continue }
			copy((cast(^[size_of(r)]u8)&r)[:], m.bytes[:size_of(r)])
			m^ = {}
			if !fits(r, extent) || r.width != WIDTH || r.height != HEIGHT {
				rt.reply(abi.INVALID)
				continue
			}
			front, staging := window_images(storage, count, WIDTH*HEIGHT)
			if count >= len(surfaces) || front == nil { rt.reply(abi.NO_SPACE); continue }
			view := rt.mint_endpoint(PAINT + u64(count))
			if view < 0 { rt.reply(view); continue }
			surfaces[count] = Surface{r, front, false}
			frames[count].pending = Surface{r, staging, false}
			count += 1
			rt.reply(0, view)
			continue
		}
		// The kernel checks the method on the endpoint. The client can
		// specify a local rectangle, never a window ID or screen position.
		require(m.op >= PAINT && m.op < PAINT + u64(count))
		i := m.op-PAINT
		when abi.BULK {
			accept_paint(int(i), &frames[i], &surfaces[i], m)
		} else {
			when BOOT_GRID && !ROUTING_TEST { previous := frames[i].caret }
			rc, sequence := receive_frame(&output, &frames[i], &surfaces[i], m, BOOT_GRID && !ROUTING_TEST)
			if sequence > 0 {
				when BOOT_GRID && !ROUTING_TEST {
					grid_present(screen, surfaces[:count], int(i), &frames[i], previous)
				} else {
					compose_damage(screen, surfaces[:count], int(i), &frames[i].damage, BACKGROUND, display_tile, frames[i].activation != 0)
				}
				finish_output(screen)
				selection, accepted := acknowledge_display(&output, &frames[i], sequence)
				require(accepted)
				when BOOT_GRID {
					if selection != 0 && selection == keyboard.revision && keyboard.target == 0 {
						require(change_focus(&keyboard, surfaces[:count], int(i)+1))
						rc = apply_focus(keyboard.target)
						when ROUTING_TEST { if rc == 0 { probe_focus_release(&windows, surfaces[:count], &keyboard) } }
						if rc != 0 {
							require(change_focus(&keyboard, surfaces[:count], 0))
							when !ROUTING_TEST { clear_indicators(screen, surfaces[:count], frames[:count]) }
						}
					}
				}
				m^ = {}
			}
			rt.reply(rc)
		}
	}
}

@(export)
user_main :: proc "c" () -> ! {
	when BOOT_GRID {
		if rt.program() != "scene" { require(rt.startup().private_pages == 0) }
	}
	when #config(TERMINAL_READER, false) {
		when abi.OFFLINE_KIT {
			if rt.program() == "terminal" || rt.program() == "fresh-terminal" { terminal_session() }
		}
		require(rt.program() == "reader" || rt.program() == "reader2")
		terminal_view()
	} else when ROUTING_TEST {
		switch rt.program() {
		case "input": boot_input()
		case "desktop": routing_desktop()
		case "scene": composite()
		case "left": routing_client(0)
		case "right": routing_client(1)
		}
	} else when BOOT_GRID {
		when abi.OFFLINE_KIT {
			if rt.program() == "renderer" { render_worker() }
			if rt.program() == "picker" { picker_service() }
		}
		when INPUT_STATUS_TEST {
			if rt.program() == "reconnect" { check_reconnection() }
		}
		switch rt.program() {
		case "input": boot_input()
		case "desktop", "desktop-restart": boot_desktop()
		case "scene": composite()
		case "terminal", "fresh-terminal": when !abi.OFFLINE_KIT { terminal_session() }
		}
	} else when TERMINAL_DEMO {
		switch rt.program() {
		case "shell": terminal_supervisor()
		case "scene": composite()
		case "terminal": terminal_session()
		}
	} else {
		switch rt.program() {
		case "shell": supervise()
		case "scene": composite()
		case "tile":  client()
		}
	}
	rt.exit(1)
}
