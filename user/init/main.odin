package init

import "os:abi"
import "os:catalog"
import "os:image"
import fs "os:storage"
import "os:protocol"
import rt "os:native"

when abi.BULK || abi.OBJECT_TEST {
	// Each step returns to interruptible user mode through the scheduler.
	build_object :: proc "contextless" (op, owner, pages: int) -> int {
		id := rt.invoke(op, owner, pages)
		if id <= 0 { return id }
		for {
			rc := rt.invoke(op, owner, pages, id)
			if rc == 0 { return id }
			if rc != abi.WOULD_BLOCK { return rc }
		}
	}
}

load :: proc "contextless" (child: int, elf: ^abi.Image) -> int {
	// The staging page belongs to init. SYS_MAP takes a private copy.
	page := cast(^[abi.PAGE]u8)uintptr(abi.BUFFER)
	for i in 0..<elf.count {
		s := elf.segments[i]
		for offset: u64 = 0; offset < s.memory_size; offset += abi.PAGE {
			page^ = {}
			if offset < s.file_size {
				n := min(u64(abi.PAGE), s.file_size-offset)
				src := cast([^]u8)uintptr(s.source+offset)
				copy(page[:n], src[:n])
			}
			rc := rt.invoke(abi.SYS_MAP, child, int(s.address+offset), int(s.flags))
			if rc < 0 { return rc }
		}
	}
	return 0
}

Role :: enum { Display, Virtio_Display, Console, Desktop, Terminal, Keyboard, Pointer, Input, Scene, Shell, App, Storage, Driver, Disk, Input_Probe, Loader, Renderer, Window, Shutdown, Picker }

when #config(COMPOSITOR_TEST, false) { scene_display: int }

// Fixed roles use their original boot observation. The kernel rechecks
// both the lifetime and independent authority before making a grant.
attach_device :: proc "contextless" (child, slot: int, source := 0, page := 0) -> int {
	lifetime := abi.pci_observation(rt.startup(), slot).lifetime
	if lifetime == 0 { return abi.NOT_FOUND }
	when abi.OFFLINE_KIT {
		if source == 0 {
			if rc := prepare_selection(slot,lifetime); rc != 0 { return rc }
		}
	}
	return rt.invoke(abi.SYS_ATTACH, child, slot|page<<abi.EXCHANGE_SHIFT, source, int(lifetime))
}

configure :: proc "contextless" (start: ^abi.Startup, child, peer: int, role: Role, names: []string, reserve: int) -> int {
	if role == .Window {
		slot := protocol.add_grant(start,protocol.WINDOW_LINK)
		if slot < 0 { return slot }
		return rt.grant_endpoint(child,slot,abi.SELF,protocol.WINDOW_CONNECT,true)
	}
	if role == .Virtio_Display { return attach_device(child, abi.GPU_SLOT) }
	if role == .Display {
		slot_id :: abi.GPU_SLOT when abi.GPU_GRID else abi.BOOT_DISPLAY_SLOT
		rc := attach_device(child, slot_id)
		if rc != 0 || peer == 0 { return rc }
		slot := protocol.add_grant(start, protocol.DISPLAY_SETUP)
		if slot < 0 { return slot }
		return rt.grant_endpoint(child, slot, peer, protocol.DISPLAY_READY)
	}
	if role == .Console {
		slot := protocol.add_grant(start, protocol.SERIAL)
		rc := rt.invoke(abi.SYS_GRANT, child, slot, abi.PORT, 0)
		if rc != 0 { return rc }
		irq := protocol.add_grant(start, "os.com1_irq")
		if rc = rt.invoke(abi.SYS_GRANT, child, irq, abi.PORT, 4); rc != 0 { return rc }
		if peer > 0 {
			display := protocol.add_grant(start, protocol.DISPLAY)
			if display < 0 { return display }
			rc = rt.grant_endpoint(child, display, peer, protocol.PRESENT)
			// The optional service can exit between START and GRANT.
			if rc != 0 { start.grants[display] = {} }
		}
		log := protocol.add_grant(start, "diagnostics")
		if rc = rt.grant_endpoint(child, log, abi.SELF, protocol.INIT_LOG); rc != 0 { return rc }
		setup := protocol.add_grant(start, protocol.CONSOLE_SETUP)
		return rt.grant_endpoint(child, setup, abi.SELF, protocol.CONSOLE_READY)
	}
	if role == .Keyboard {
		when abi.OFFLINE_KIT {
			if rc := add_notice(start,child,abi.HOST_RETRY); rc != 0 { return rc }
			if peer == abi.SPARE_KEYBOARD { return attach_device(child,peer) }
		}
		return attach_device(child, abi.KEYBOARD_SLOT)
	}
	if role == .Pointer {
		when abi.OFFLINE_KIT { if peer == abi.SPARE_POINTER { return attach_device(child,peer) } }
		when #config(PCI_MATCH_TEST, false) {
			return rt.invoke(abi.SYS_ATTACH, child, abi.POINTER_SLOT, 0, peer)
		}
		return attach_device(child, abi.POINTER_SLOT)
	}
	when #config(POINTER_TEST, false) {
		if role == .Input_Probe { return configure_pointer_probe(start, child, peer) }
	}
	if role == .Driver { return configure_driver(start, child) }
	if role == .Loader { return configure_loader(start, child, peer) }
	if role == .Disk { return configure_disk(start, child) }
	if role == .Storage {
		when #config(BOOT_PROGRESS_TEST, false) {
			if disk_index == protocol.TEMPORARY_SLOT && providers[disk_index].restarts == 0 {
				return rt.grant_endpoint(child, protocol.add_grant(start, protocol.LAUNCHER),
				                         abi.SELF, protocol.LAUNCH, true)
			}
		}
		return 0
	}
	if role == .Desktop || role == .Input || role == .Terminal || role == .Input_Probe {
		return configure_grid(start, child, role, peer)
	}
	when abi.OFFLINE_KIT {
		if role == .Picker { return configure_picker(start,child,peer) }
		if role == .Renderer {
			slot := protocol.add_grant(start,"lifetime")
			if slot < 0 { return slot }
			if rc := rt.grant_copy(child,slot,peer); rc != 0 { return rc }
			label := "pixels-wide" if client_grid else "pixels"
			return grant_grid(start,child,[]Grid_Grant{{label,grid.display,protocol.STAGE_PIXELS}})
		}
		if role == .Shutdown {
			return grant_grid(start,child,[]Grid_Grant{{"shutdown",abi.SELF,protocol.SHUTDOWN_STEP}})
		}
		if role == .Scene && large_grid {
			if rc := grant_grid(start,child,[]Grid_Grant{
				{"renderer",abi.SELF,protocol.RENDER_ROLE},
				{"shutdown",abi.SELF,protocol.MENU_SHUTDOWN},
			}); rc != 0 { return rc }
		}
	}
	if role == .Scene {
		when #config(LIMIT_TEST, false) {
			// Force ABORT after loading the image, with the input service
			// already replaced, on exactly one explicit recovery attempt.
			if restoring && abort_first_scene {
				abort_first_scene = false
				return abi.NO_SPACE
			}
		}
		when abi.BULK {
			if prompt_pending {
				rc := grant_grid(start, child, []Grid_Grant{{"prompt", abi.SELF, protocol.PROMPT_READY}})
				if rc != 0 { return rc }
			}
		}
		return grant_grid(start, child, []Grid_Grant{
			{"screen", grid.display, protocol.PRESENT},
			{"focus_source", abi.SELF, protocol.SCENE_FOCUS},
		})
	}
	if role == .Shell {
		when #config(DESKTOP_TEST, false) || #config(LIMIT_TEST, false) {
			// Only this fixture may observe the desktop's absence.
			if peer == grid.sessions[1] {
				rc := grant_grid(start, child, []Grid_Grant{{"desktop_loss", abi.SELF, protocol.TEST_DESKTOP_LOSS}})
				if rc != 0 { return rc }
			}
		}
		when #config(COMPOSITOR_TEST, false) {
			slot := protocol.add_grant(start, protocol.DISPLAY)
			if slot < 0 { return slot }
			if rc := rt.grant_copy(child, slot, scene_display); rc != 0 { return rc }
		}
		if peer == grid.sessions[0] || peer == grid.sessions[1] {
			if rc := grant_grid(start, child, []Grid_Grant{
				{protocol.COMMANDS, abi.SELF, protocol.COMMAND_FIRST + u64(reserve-SHELL_KEY)},
				{protocol.INSPECTOR, abi.SELF, protocol.INSPECT_COMMANDS},
				{protocol.STOPPER, abi.SELF, protocol.STOP_COMMAND},
				{protocol.POWER, abi.SELF, protocol.POWER_METHOD},
			}); rc != 0 { return rc }
			slot := protocol.add_grant(start, protocol.SHELL_BINDING)
			if slot < 0 { return slot }
			if rc := rt.grant_endpoint(child, slot, peer, protocol.SHELL_START, reply_cap=true); rc != 0 { return rc }
			if persistent {
				prepare := protocol.add_grant(start, protocol.PREPARE_APP)
				if prepare < 0 { return prepare }
				if rc := rt.grant_endpoint(child, prepare, abi.SELF, protocol.PREPARE_INSTALLED, true); rc != 0 { return rc }
				// Only a person at one of the two main terminals can choose a disk.
				terminal := u64(reserve-SHELL_KEY)
				facts := protocol.add_grant(start, protocol.CHOICE)
				if facts < 0 { return facts }
				if rc := rt.grant_endpoint(child, facts, abi.SELF, protocol.CHOICE_FIRST+terminal); rc != 0 { return rc }
				rights := protocol.add_grant(start, protocol.CHOICE_GRANT)
				if rights < 0 { return rights }
				if rc := rt.grant_endpoint(child, rights, abi.SELF, protocol.CHOICE_GRANT_FIRST+terminal, true); rc != 0 { return rc }
			}
		}
		if persistent {
			slot := protocol.add_grant(start, fs.STAGE_ACCESS)
			if slot < 0 { return slot }
			if rc := rt.grant_endpoint(child, slot, abi.SELF, fs.STAGE_RESOLVE, true); rc != 0 { return rc }
			slot = protocol.add_grant(start, fs.INSTALL_ACCESS)
			if slot < 0 { return slot }
			if rc := rt.grant_endpoint(child, slot, abi.SELF, fs.INSTALL_RESOLVE, true); rc != 0 { return rc }
			slot = protocol.add_grant(start, fs.UNINSTALL_ACCESS)
			if slot < 0 { return slot }
			if rc := rt.grant_endpoint(child, slot, abi.SELF, fs.UNINSTALL_RESOLVE, true); rc != 0 { return rc }
		}
		if storage_enabled {
			slot := protocol.add_grant(start, fs.NAMESPACE)
			if slot < 0 { return slot }
			if rc := rt.grant_endpoint(child, slot, abi.SELF, fs.RESOLVE, true); rc != 0 { return rc }
		}
		output := protocol.add_grant(start, protocol.OUTPUT)
		rc := rt.grant_copy(child, output, shell_outputs[reserve-SHELL_KEY])
		when #config(RECOVERY_TEST, false) {
			if rc != 0 { return rc }
			if grid.display > 0 {
				// Abort the first manual retry with its output copy already
				// installed. A second gesture must get the reservation back.
				if shells[reserve-SHELL_KEY].attempts == SHELL_RESTARTS+2 { return abi.NO_SPACE }
			} else {
				// An independent diagnostic sink for surviving serial workers.
				log := protocol.add_grant(start, "independent")
				rc = rt.grant_endpoint(child, log, peer, protocol.WRITE)
			}
		}
		if rc != 0 { return rc }
		launcher := protocol.add_grant(start, protocol.LAUNCHER)
		rc = rt.grant_endpoint(child, launcher, abi.SELF, protocol.LAUNCH, reply_cap=true)
		if rc != 0 { return rc }
		when #config(SCHEDULER_TEST, false) {
			if rc = grant_grid(start, child, []Grid_Grant{
				{"input_exit", abi.SELF, protocol.INPUT_EXIT},
				{"scene_exit", abi.SELF, protocol.SCENE_EXIT},
			}); rc != 0 { return rc }
			stats := protocol.add_grant(start, protocol.STATS)
			return rt.invoke(abi.SYS_GRANT, child, stats, abi.FRAME_STATS, 0)
		} else {
			if peer == grid.sessions[0] || peer == grid.sessions[1] { return 0 }
			input := protocol.add_grant(start, protocol.INPUT)
			return rt.grant_endpoint(child, input, peer, protocol.READ)
		}
	}
	// Keep at most one temporary copy. ABORT rolls back earlier grants if
	// a later offer was revoked while we were loading the executable.
	for name in names {
		label := name
		when #config(COMPOSITOR_TEST, false) {
			// Translate only explicitly delegated, typed routes for the
			// diagnostic copy of the shell. Init supplies no new rights.
			selector, _, ok := protocol.decode_launch(start.data[:start.data_len])
			if ok && selector == "interpreter" {
				if name == "terminal.read" { label = protocol.INPUT }
				if name == "terminal.launch" { label = protocol.LAUNCHER }
				if name == "terminal.edit" { label = protocol.TERMINAL_EDITOR }
			}
		}
		slot := protocol.add_grant(start, label)
		if slot < 0 { return slot }
		source: int
		if label == protocol.OUTPUT {
			source = rt.accept_endpoint(protocol.WRITE, abi.REPLY_VALUE)
		} else if label == protocol.INPUT {
			source = rt.accept_endpoint(protocol.READ, abi.REPLY_VALUE)
		} else if label == protocol.LAUNCHER {
			source = rt.accept_endpoint(protocol.LAUNCH, abi.REPLY_HANDLE)
		} else if label == protocol.TERMINAL_EDITOR {
			source = rt.accept_endpoint(protocol.TERMINAL_EDIT, abi.REPLY_VALUE)
		} else {
			source = rt.accept_endpoint()
		}
		if source < 0 { return source }
		// A document returns values. Never pass a collection in its place.
		if label == protocol.READ_DOCUMENT {
			// ENDPOINT_INFO writes the method over Startup.version.
			kind := rt.invoke(abi.SYS_ENDPOINT_INFO, source)
			start.version = abi.VERSION
			if kind != abi.REPLY_VALUE {
				rt.close(source)
				return abi.DENIED
			}
		}
		rc := rt.grant_copy(child, slot, source)
		rt.close(source)
		if rc != 0 { return rc }
	}
	return 0
}

// Only trusted launch paths assign these keys. They are private to the
// factory and never decoded from a launch message.
SHELL_KEY :: abi.FIRST_SHELL // plus terminal slot
#assert(protocol.GRID_WINDOWS == abi.SHELL_COUNT)
VIEW_KEY :: SHELL_KEY+protocol.GRID_WINDOWS // plus terminal slot
DISPLAY_KEY :: VIEW_KEY+protocol.GRID_WINDOWS
INPUT_KEY :: DISPLAY_KEY+1
SCENE_KEY :: INPUT_KEY+1
DESKTOP_KEY :: SCENE_KEY+1
PROVIDER_KEY :: DESKTOP_KEY+1 // plus provider index
COMMAND_KEY :: PROVIDER_KEY+len(providers) // plus terminal slot
SESSION_KEY :: COMMAND_KEY+protocol.GRID_WINDOWS

// The grid file tool uses seven code pages and one read-only page. A larger image can still
// use the ordinary pool. Only the ticket's method supplies the slot.
COMMAND_FRAMES :: abi.LAUNCH_FRAMES + 8

// Setup holds for the two drivers that launch after the display. Keep
// the keyboard launch slot across collection when a standby exists.
KEYBOARD_KEY :: SESSION_KEY+protocol.GRID_WINDOWS+1 // after COORD_KEY
DRIVER_KEY :: KEYBOARD_KEY+1

command_reservation :: proc "contextless" (method: u64, pages: int) -> int {
	if !protocol.is_execution(method) || pages > COMMAND_FRAMES { return 0 }
	return COMMAND_KEY + int(method-protocol.EXECUTE_FIRST)
}

retire :: proc "contextless" (key: int) {
	rc := rt.invoke(abi.SYS_RETIRE_RESERVATION, abi.FACTORY, key)
	if rc != 0 && rc != abi.NOT_FOUND { rt.exit(1) }
}

launch_frames :: proc "contextless" (elf: ^abi.Image, role: Role, private_pages: int) -> int {
	pages := int(abi.LAUNCH_FRAMES)
	for segment in elf.segments[:elf.count] {
		pages += int((segment.memory_size+abi.PAGE-1)/abi.PAGE)
	}
	if role == .Renderer {
		n := protocol.LARGE_SCENE_PAGES
		when abi.OFFLINE_KIT { n,_ = protocol.scene_span(client_grid) }
		pages += n + abi.private_tables(n)
	}
	when abi.OFFLINE_KIT {
		if role == .Scene && client_grid {
			pages += protocol.SCENE_PRIVATE + abi.private_tables(protocol.SCENE_PRIVATE)
		}
	}
	if role == .Disk { pages += 1 } // exchange mapping
	if role == .Display {
		// One outstanding staging read can retain the entire scene across
		// its replacement. Reserve that overlap before admitting the grid.
		// The GPU's pinned backing and page tables are charged at attach.
		when abi.BULK { pages += protocol.FRONT_PAGES + abi.private_tables(protocol.FRONT_PAGES) }
		else { pages += abi.DISPLAY_LIMIT/(2<<20) }
	}
	return pages + private_pages + abi.private_tables(private_pages)
}

// Only a desktop's instance-checked service request selects Scene. Public
// selectors, arguments and offers cannot request a page count.
role_pages :: proc "contextless" (role: Role, reserve: int) -> int {
	when abi.BULK {
		when abi.OFFLINE_KIT {
			if large_grid {
				if role == .Renderer { return protocol.FINAL_PAGES }
				if role == .Scene {
					pages,_ := protocol.scene_span(client_grid)
					return pages
				}
				if role == .App && reserve >= VIEW_KEY && reserve < DISPLAY_KEY { return protocol.LARGE_VIEW_PAGES }
			}
		}
		if role == .Scene { return protocol.FRONT_PAGES }
		if role == .App && reserve >= VIEW_KEY && reserve < DISPLAY_KEY { return protocol.VIEW_PAGES }
	} else {
		if role == .Scene { return protocol.GRID_PAGES }
	}
	return 0
}

role_frames :: proc "contextless" (key: string, role: Role) -> int {
	elf: abi.Image
	if find_image(key, &elf) != 0 { return 0 }
	return launch_frames(&elf, role, 0)
}

create :: proc "contextless" (elf: ^abi.Image, role: Role, private_pages, reserve: int, execution: u64 = 0) -> int {
	if reserve == 0 && execution == 0 { return rt.invoke(abi.SYS_CREATE, abi.FACTORY) }
	pages := launch_frames(elf, role, private_pages)
	when abi.OFFLINE_KIT {
		if reserve == KEYBOARD_KEY {
			pages = max(role_frames("keyboard",.Keyboard),role_frames("keyboard32",.Keyboard))
		}
	}
	if execution != 0 {
		key := command_reservation(execution, pages)
		if key == 0 { return rt.invoke(abi.SYS_CREATE, abi.FACTORY) }
		return rt.invoke(abi.SYS_CREATE_RESERVED, abi.FACTORY, key, COMMAND_FRAMES)
	}
	return rt.invoke(abi.SYS_CREATE_RESERVED, abi.FACTORY, reserve, pages)
}

spawn :: proc "contextless" (entry: catalog.Entry, launch: []u8, role: Role, peer: int, names: []string = nil, reserve := 0, access: ^int = nil, execution: u64 = 0) -> int {
	for {
		candidate := entry
		when abi.OFFLINE_KIT {
			if role == .Keyboard { candidate.key = keyboard_key() }
		}
		rc := try_spawn(candidate,launch,role,peer,names,reserve,access,execution)
		when abi.OFFLINE_KIT {
			if rc == abi.SELECT_AGAIN && (role == .Keyboard || role == .Driver || role == .Display || role == .Pointer) {
				if rematch() { continue }
				if role != .Pointer { match_failed = true }
				return abi.DENIED
			}
		}
		return rc
	}
}

find_image :: proc "contextless" (key: string, elf: ^abi.Image) -> int {
	base, size := image.find(abi.BUNDLE, rt.startup().bundle_size, transmute([]u8)key)
	if size == 0 { return abi.NOT_FOUND }
	if !image.parse(base, size, abi.USER_BASE, abi.IMAGE_LIMIT, elf) { return abi.BAD_IMAGE }
	return 0
}

try_spawn :: proc "contextless" (entry: catalog.Entry, launch: []u8, role: Role, peer: int, names: []string = nil, reserve := 0, access: ^int = nil, execution: u64 = 0) -> int {
	elf: abi.Image
	if rc := find_image(entry.key, &elf); rc != 0 { return rc }
	private_pages := role_pages(role, reserve)
	child := create(&elf, role, private_pages, reserve, execution)
	if child < 0 { return child }
	if rc := load(child, &elf); rc != 0 { rt.invoke(abi.SYS_ABORT, child); return rc }
	when abi.BULK {
		if private_pages > 0 {
			rc := build_object(abi.BUFFER_INIT, child, private_pages)
			if rc <= 0 { rt.invoke(abi.SYS_ABORT, child); return rc }
			private_pages = 0 // Already charged to this child's reservation.
		}
		when abi.OFFLINE_KIT {
			if role == .Scene && client_grid {
				rc := build_object(abi.PRIVATE_INIT,child,protocol.SCENE_PRIVATE)
				if rc <= 0 { rt.invoke(abi.SYS_ABORT,child); return rc }
			}
		}
	}
	return start_image(child, elf.entry, entry.label, launch, role, peer, names, reserve, access, private_pages)
}

// Boot and installed commands use identical argument, grant, control and
// wait semantics. A prepared image remains inert until this point.
start_image :: proc "contextless" (child: int, entry: u64, label: string, launch: []u8, role: Role, peer: int,
                                   names: []string, reserve: int, access: ^int, private_pages: int) -> int {
	// Both loader and installed window convert this exact control into a
	// wait in place. Refuse the last generation while still inert.
	if (role == .Loader || role == .Window || role == .Shutdown || role == .Picker) && child/abi.HANDLE_COUNT == max(int)/abi.HANDLE_COUNT {
		if rt.invoke(abi.SYS_ABORT,child) != 0 { rt.exit(1) }
		return protocol.NO_ROUTE if role == .Window else abi.NO_SPACE
	}
	start := cast(^abi.Startup)uintptr(abi.BUFFER)
	start^ = abi.Startup{version=abi.VERSION, label_len=u64(len(label)), data_len=u64(len(launch))}
	copy(start.label[:], transmute([]u8)label)
	copy(start.data[:], launch)
	rc := configure(start, child, peer, role, names, reserve)
	if rc == 0 && role == .Shell && grid.sessions[reserve-SHELL_KEY] > 0 {
		rc = rt.invoke(abi.SYS_TASK_ACCESS, child, abi.RETAIN_SHELL_STOP)
	}
	right: int
	if rc == 0 && access != nil {
		rights := abi.INSPECT | abi.TERMINATE
		if role == .Display || role == .Keyboard || role == .Driver || role == .Pointer { rights = abi.TERMINATE }
		right = rt.invoke(abi.SYS_TASK_ACCESS, child, rights)
		if right < 0 { rc = right }
	}
	if rc == 0 {
		critical := 0
		if role == .Console { critical = 1 }
		rc = rt.invoke(abi.SYS_START, child, int(entry), critical, private_pages)
	}
	if rc < 0 {
		if rt.invoke(abi.SYS_ABORT, child) != 0 { rt.exit(1) }
		if right > 0 { rt.close(right) }
		return rc
	}
	if access != nil { access^ = right }
	return child
}

// Boot roles use fixed archive keys and never consult public selectors.
boot_service :: proc "contextless" (role: Role, peer: int, slot := 0, access: ^int = nil) -> int {
	key := "shell"
	if role == .Console { key = "console" }
	if role == .Display { key = "display" }
	launch: abi.Payload
	n, ok := protocol.encode_launch(launch[:], key, nil)
	if !ok { return abi.INVALID }
	reserve := SHELL_KEY+slot if role == .Shell else DISPLAY_KEY if role == .Display else 0
	return spawn({key=key, label=key}, launch[:n], role, peer, reserve=reserve, access=access)
}

console_ready: bool

serve_launch :: proc "contextless" (index: catalog.Index, desktop_wait := 0) {
	// Keep a copy on our own stack. Loading ELF overwrites the IPC page.
	m, count := rt.receive_offers(poll=true)
	if m == nil { return }
	when abi.OFFLINE_KIT {
		if m.op == protocol.WINDOW_PICK || m.op == protocol.WINDOW_FACTORY || m.op == protocol.WINDOW_CONNECT || m.op == protocol.LOAD_WINDOW {
			serve_window(index,m,count)
			return
		}
		if m.op == protocol.POINT_SPARE {
			h := replace_point(m,count)
			m^ = {}
			if h > 0 { rt.reply(0,h) } else { rt.reply(h) }
			return
		}
	}
	if m.op == protocol.CONSOLE_READY {
		if m.length != 0 || count != 0 || console_ready { rt.reply(abi.INVALID); return }
		console_ready = true
		rt.reply(0)
		return
	}
	when abi.BULK {
		if m.op == protocol.PROMPT_READY {
			rc := accept_prompt(m, count, desktop_wait)
			m^ = {}
			rt.reply(rc)
			return
		}
	}
	when abi.OFFLINE_KIT {
		if m.op == protocol.MENU_SHUTDOWN {
			wait := menu_shutdown(m,count)
			rt.message()^ = {}
			if wait > 0 { rt.reply(0,wait) } else { rt.reply(wait) }
			return
		}
		if m.op == protocol.RENDER_ROLE {
			h := render_request(m,count)
			if count != 1 || h <= 0 { rt.message()^ = {} }
			if h > 0 { rt.reply(0,h) } else { rt.reply(h) }
			return
		}
	}
	if m.op == protocol.REPLACE_SCENE || m.op == protocol.REPLACE_INPUT || m.op == protocol.SCENE_FOCUS {
		h := service_request(m, count)
		m^ = {}
		if h > 0 { rt.reply(0, h) } else { rt.reply(h) }
		return
	}
	if m.op == protocol.INIT_LOG || m.op == protocol.SECOND_LOG || m.op == protocol.INPUT_EXIT || m.op == protocol.SCENE_EXIT {
		read_report(m, count)
		return
	}
	if m.op == protocol.SESSION_RENEW {
		h := renew_session(m, count)
		rt.message()^ = {}
		if h > 0 { rt.reply(0, h) } else { rt.reply(h) }
		return
	}
	if m.op == protocol.GRID_READY {
		valid := count == 0 && m.length == 1 && m.bytes[0] == protocol.RECOVERY_VERSION
		if !valid || !restoring || input_service.wait == 0 || scene_service.wait == 0 {
			rt.reply(abi.DENIED)
			return
		}
		restoring = false
		rt.reply(0)
		return
	}
	if m.op == protocol.SHELL_RECOVERY {
		rc := shell_recovery(m, count)
		rt.reply(rc)
		return
	}
	if m.op == protocol.POWER_METHOD || m.op == protocol.SHUTDOWN_STEP {
		h := power_request(m, count)
		m^ = {}
		if h > 0 { rt.reply(0, h) } else { rt.reply(h) }
		return
	}
	if m.op >= protocol.CHOICE_FIRST && m.op < protocol.CHOICE_FIRST+len(commands) ||
	   m.op >= protocol.CHOICE_GRANT_FIRST && m.op < protocol.CHOICE_GRANT_FIRST+len(commands) {
		rc := choice_request(m, count)
		if m.op < protocol.CHOICE_GRANT_FIRST { rt.reply(rc) }
		else if rc > 0 { m^ = {}; rt.reply(0, rc) }
		else { m^ = {}; rt.reply(rc if rc < 0 else abi.INVALID) }
		return
	}
	if m.op == fs.LIVE_BUILDS { live_builds(m, count); return }
	if m.op == protocol.PREPARE_INSTALLED {
		wait := prepare_installed(index, m, count)
		rt.message()^ = {}
		if wait > 0 { rt.reply(0, wait) } else { rt.reply(wait) }
		return
	}
	if m.op >= protocol.LOAD_FIRST && m.op < protocol.LOAD_FIRST+len(commands) {
		slot := m.op-protocol.LOAD_FIRST // SYS_MAP reuses the entire buffer
		rc := map_installed(&commands[slot],m, count)
		// One failed fragment retires this worker's entire mapping route.
		if rc != 0 { discard_load(&commands[slot]) }
		rt.message()^ = {}
		rt.reply(rc)
		return
	}
	// Only a top-level shell has this route. A collection name, alias
	// or workspace cannot supply the authority to stage a build.
	if m.op == fs.STAGE_RESOLVE || m.op == fs.INSTALL_RESOLVE || m.op == fs.UNINSTALL_RESOLVE {
		if count != 0 || !persistent || m.length > 255 { rt.reply(abi.DENIED); return }
		method := int(fs.UNINSTALL_ROOT if m.op == fs.UNINSTALL_RESOLVE else fs.STAGE_ROOT)
		if m.op == fs.INSTALL_RESOLVE {
			method = fs.REGISTRY_ROOT
			if m.length != 0 {
				// Check only the immutable boot index. Installed commands
				// and the package itself stay outside init.
				selector := string(m.bytes[:m.length])
				if !protocol.valid_selector(selector) { rt.reply(abi.INVALID); return }
				if _, found := catalog.lookup(index, selector); found { rt.reply(fs.EXISTS); return }
				method = fs.INSTALL_ROOT
			}
		} else if m.length != 0 { rt.reply(abi.DENIED); return }
		provider := root_provider(0)
		if provider <= 0 { rt.reply(provider); return }
		root := rt.invoke(abi.SYS_CONTROL_ENDPOINT, provider, method, 1)
		m^ = {}
		if root > 0 { rt.reply(0, root) } else { rt.reply(fs.OFFLINE) }
		return
	}
	if m.op == fs.RESOLVE {
		if count != 0 || m.length > 31 {
			rt.reply(abi.INVALID)
			return
		}
		for key, i in fs.NAMES {
			if key != string(m.bytes[:m.length]) { continue }
			provider := root_provider(i)
			if provider <= 0 {
				rt.reply(provider)
				return
			}
			root := rt.invoke(abi.SYS_CONTROL_ENDPOINT, provider, fs.ROOT+i, 1)
			if root < 0 {
				rt.reply(fs.OFFLINE if root == abi.INVALID else root)
				return
			}
			m^={}
			rt.reply(0, root)
			return
		}
		rt.reply(abi.NOT_FOUND)
		return
	}
	if m.op == protocol.INSPECT_COMMANDS || m.op == protocol.STOP_COMMAND || protocol.is_cancel(m.op) {
		rc := process_request(m, count)
		if rc != 0 || m.op != protocol.INSPECT_COMMANDS { m^ = {} }
		rt.reply(rc)
		return
	}
	if protocol.is_command_launch(m.op) {
		ticket := begin_command(m, count)
		if ticket > 0 { rt.reply(0, ticket) } else { m^ = {}; rt.reply(ticket) }
		return
	}
	managed := protocol.is_execution(m.op)
	route := m.op
	private := m.op == protocol.WINDOW_LAUNCH
	request := m^
	if private || managed { request.op = protocol.LAUNCH }
	names: protocol.Grant_Names
	selector, launch, ok := protocol.decode_request(&request, names[:count])
	if !ok {
		rt.reply(abi.INVALID)
		return
	}
	entry: catalog.Entry
	found: bool
	if private {
		entry, found = window_role(selector)
	} else {
		entry, found = catalog.lookup(index, selector)
	}
	record: ^Command_Record
	if managed {
		record = &commands[route-protocol.EXECUTE_FIRST]
		if record.root <= 0 { rt.reply(abi.CLOSED); return }
	}
	installed := managed && record.loading != nil
	use: ^Build_Use
	if installed {
		use = build_for(&builds_in_use,record.row.id)
		if use == nil || use.seal == 0 || use.access != 0 { rt.reply(abi.DENIED); return }
		c := record.loading
		if !c.ready || found || !protocol.executable_request(c.requested) || protocol.window_request(c.requested) ||
		   string(c.selector[:c.length]) != selector ||
		   count != 1 || names[0] != protocol.OUTPUT { rt.reply(abi.DENIED); return }
		entry.label = selector if len(selector) <= len(abi.Task_Label) else "app"
	} else if !found {
		rt.reply(abi.NOT_FOUND)
		return
	}
	// Match the action and load the exact same immutable catalog entry.
	if !catalog.accepts(entry, names[:count], len(launch) == len(selector)+2) {
		rt.reply(protocol.UNSUPPORTED_ACTION)
		return
	}
	reserve := 0
	if private { reserve = VIEW_KEY + (1 if selector == "reader2" else 0) }
	if managed {
		// Accept the launch once. Release the root before obtaining the
		// exact task grant so both phases share the monitor slot.
		release_ticket(record)
	}
	access: int
	child: int
	if installed {
		c := record.loading
		if rt.revoke(protocol.LOAD_FIRST+u64(c.slot)) != 0 { rt.exit(1) }
		record.loading = nil
		child = start_image(c.child, c.layout.entry, entry.label, launch, .App, 0, names[:count], 0, &access, 0)
	} else {
		child = spawn(entry, launch, .App, 0, names[:count], reserve, &access if managed else nil, route if managed else 0)
	}
	rt.message()^ = {}
	if child < 0 {
		if installed { abort_build(&builds_in_use,record.row.id) }
		if managed { record^ = {} }
		if access > 0 { rt.close(access) }
		rt.reply(child)
		return
	}
	// A started application owns the task grant even if conversion
	// to the shell wait fails. Termination alone cannot refund a pin.
	if installed { use.access = access }
	wait := rt.invoke(abi.SYS_MAKE_WAIT, child)
	if wait < 0 {
		if access > 0 { rt.invoke(abi.SYS_TERMINATE, access) }
		if installed { refresh_command(record) }
		else {
			if managed { record^ = {} }
			if access > 0 { rt.close(access) }
		}
		rt.close(child)
		rt.reply(wait)
		return
	}
	if managed {
		// Stop requests queued during construction now target this task.
		if !installed { record.access = access }
		name_command(&record.row, selector)
	}
	rt.reply(0, wait)
}

@(export=ODIN_OS == .Freestanding)
user_main :: proc "c" () -> ! {
	if rt.invoke(abi.SYS_VERSION) != abi.VERSION { rt.exit(1) }
	when #config(POINTER_TEST, false) { exercise_pointer() }
	when abi.OBJECT_TEST { exercise_memory_objects() }
	when #config(SCHEDULER_TEST, false) {
		// Only init can exercise closing an unfinished address space.
		baseline := rt.invoke(abi.SYS_STATS, abi.FRAME_STATS)
		// Aborting a partially mapped reserved child must restore the
		// whole budget and invalidate the old control handle.
		// Hold every otherwise free frame across two independent roles.
		other := rt.invoke(abi.SYS_CREATE_RESERVED, abi.FACTORY, 98, baseline-abi.LAUNCH_FRAMES-1)
		if other <= 0 { rt.exit(1) }
		old := 0
		for _ in 0..<2 {
			child := rt.invoke(abi.SYS_CREATE_RESERVED, abi.FACTORY, 99, abi.LAUNCH_FRAMES+1)
			if child <= 0 || child == old ||
			   rt.invoke(abi.SYS_CREATE, abi.FACTORY) != abi.NO_SPACE ||
			   rt.invoke(abi.SYS_CREATE_RESERVED, abi.FACTORY, 99, abi.LAUNCH_FRAMES+1) != abi.BUSY ||
			   rt.invoke(abi.SYS_RETIRE_RESERVATION, abi.FACTORY, 99) != abi.BUSY ||
			   rt.invoke(abi.SYS_MAP, child, abi.USER_BASE, abi.R) != 0 ||
			   rt.invoke(abi.SYS_ABORT, child) != 0 ||
			   rt.invoke(abi.SYS_STATS, abi.FRAME_STATS) != baseline-abi.SPACE_TABLES { rt.exit(1) }
			old = child
		}
		if rt.invoke(abi.SYS_ABORT, other) != 0 ||
		   rt.invoke(abi.SYS_CREATE, abi.FACTORY) != abi.NO_SPACE ||
		   rt.invoke(abi.SYS_RETIRE_RESERVATION, abi.FACTORY, 99) != 0 ||
		   rt.invoke(abi.SYS_RETIRE_RESERVATION, abi.FACTORY, 98) != 0 { rt.exit(1) }
		for i in 0..<20 {
			child := rt.invoke(abi.SYS_CREATE, abi.FACTORY)
			if child < 0 || rt.invoke(abi.SYS_MAP, child, abi.USER_BASE, abi.R) != 0 ||
			   rt.close(child) != 0 || rt.invoke(abi.SYS_STATS, abi.FRAME_STATS) != baseline {
				rt.exit(1)
			}
		}
	}
	base, size := image.find(abi.BUNDLE, rt.startup().bundle_size, transmute([]u8)string("apps"))
	if size == 0 { rt.exit(1) }
	index, valid := catalog.parse((cast([^]u8)uintptr(base))[:size])
	if !valid { rt.exit(1) }
	when #config(SCHEDULER_TEST, false) { exercise_private_launch(index) }
	when abi.OFFLINE_KIT {
		launch_provider(protocol.TEMPORARY_SLOT)
		boot_index = index
		select_hardware(index)
	}
	// No supported scanout or no display program leaves a serial-only boot.
	display, display_stop: int
	short: bool // the startup set does not fit in memory
	_, gpu_size := image.find(abi.BUNDLE, rt.startup().bundle_size, transmute([]u8)string("virtio-display"))
	if gpu_size > 0 {
		display = launch_role("virtio-display", "virtio-display", .Virtio_Display)
	} else {
		when abi.GPU_GRID { short = reserve_desktop() == abi.NO_SPACE }
		if !short {
			display = boot_service(.Display, 0, access=&display_stop if abi.GPU_GRID else nil)
			if display <= 0 { retire(DISPLAY_KEY) }
			short = display == abi.NO_SPACE
		}
		// Storage can still serve a verified serial console. Return the
		// desktop's share before it starts.
		when abi.GPU_GRID { if short { release_desktop() } }
	}
	when #config(COMPOSITOR_TEST, false) {
		// The test supervisor delegates presentation to one compositor at
		// a time. Keep the diagnostic console exclusively on COM1.
		if display <= 0 { rt.exit(1) }
		scene_display = rt.invoke(abi.SYS_CONTROL_ENDPOINT, display, protocol.PRESENT)
		if scene_display < 0 { rt.exit(1) }
		rt.close(display)
		display = 0
	}
	when abi.OFFLINE_KIT { pending_display = display }
	start_storage(index)
	when abi.OFFLINE_KIT {
		if storage_missing() { rt.invoke(abi.BOOT_STATUS, abi.FACTORY, int(storage_notice())) }
	}
	console_display := display
	refusal := abi.Boot_Stage.Display
	if display > 0 && gpu_size == 0 {
		expired: bool
		available, responsive := supports_grid(index, display, &expired)
		if expired { refusal = .Display_Deadline }
		if !responsive { console_display = 0 }
		if available {
			refusal = .Keyboard
			keyboard_stop: int
			grid.keyboard = start_keyboard(index, &keyboard_stop)
			if grid.keyboard > 0 {
				when abi.GPU_GRID {
					// No graphical clients yet. Preserve serial and both stop
					// rights through the kernel's single admission decision.
					rc := rt.invoke(abi.BOOT_STATUS, abi.FACTORY, int(abi.Boot_Stage.Admitted), display, grid.keyboard)
					if rc == 0 {
						prompt_pending = true
						rt.close(display_stop)
						when abi.OFFLINE_KIT {
							// Only after the essential grants commit and the
							// complete desktop has protected launch capacity.
							start_pointing()
							if protect_keyboard() { keyboard_right = keyboard_stop }
							else { rt.close(keyboard_stop) }
							finish_selection()
						} else { rt.close(keyboard_stop) }
						start_grid(index, display)
					}
					if rc != int(abi.Boot_Stage.Display) && rc != int(abi.Boot_Stage.Keyboard) { rt.exit(1) }
					refusal = abi.Boot_Stage(rc)
					stop_unadmitted(grid.keyboard, keyboard_stop)
					grid.keyboard = 0
				} else { start_grid(index, display) }
			} else {
				short = grid.keyboard == abi.NO_SPACE
				grid.keyboard = 0
			}
		}
	}
	when #config(BOOT_PROGRESS_TEST, false) { if !probe_verified { rt.exit(1) } }
	when abi.GPU_GRID {
		when abi.OFFLINE_KIT {
			if match_failed { refusal = .Selection_Unavailable }
			finish_selection()
		}
		if short { refusal = .Startup_Memory }
		// Serial fallback cannot drive the scene's batched display protocol.
		console_display = 0
		if display > 0 && gpu_size == 0 {
			stop_unadmitted(display, display_stop)
			display = 0
		}
		release_desktop()
		// Only a verified UART can carry a fallback console. With no
		// console, retain storage supervision without a blind input route.
		if rt.invoke(abi.BOOT_STATUS, abi.FACTORY, int(refusal)) != 0 {
			rt.close(abi.PORT)
			rt.close(abi.FRAME_STATS)
			supervise(index, nil)
		}
	}
	console := boot_service(.Console, console_display)
	if display > 0 {
		// Virtio DMA pages stay quarantined after device loss.
		if gpu_size > 0 { rt.close(display) } else { monitor_display(display) }
	}
	if console < 0 { rt.exit(1) }
	when #config(ORIGIN_TEST, false) { report(0, origin_probe()) }
	// The console announces readiness through the normal receive loop.
	// Its clients can queue work without blocking the factory.
	when #config(SCHEDULER_TEST, false) {
		// The diagnostic console deliberately never reads this route.
		// Exercise the real queue at its bound before either monitored exit.
		for _ in 0..<len(logs[0].messages) { report(0, "unread\r\n") }
		// Exercise the real monitors with two short-lived stand-ins.
		probe, found := catalog.lookup(index, "fault")
		if !found { rt.exit(1) }
		for service in ([2]^Monitor{&input_service, &scene_service}) {
			child := launch_role(probe.key, probe.label, .App)
			if child <= 0 { rt.exit(1) }
			monitor(service, rt.invoke(abi.SYS_MAKE_WAIT, child))
		}
	}
	supervise(index, []int{console})
}
