# The launcher and serial console

Init chooses the terminal before starting the supervised shell. On the paired Q35 guest, only the [display service](../manual/11-graphics-and-display.md#112-the-display-service) gets the GPU grant. The Bochs development image can also mirror the serial console to the boot display.

## Normal grid startup

[Init](../../user/init/desktop.odin) checks for the private grid roles, a display large enough for the 660 × 344 window (paired Virtio-GPU in the kit, Bochs in the development image) and a working keyboard at PCI slot 9. It waits for KEY_READY before choosing the grid. If a prerequisite is missing, init tries the serial console. The release VM has COM1 disconnected and needs the graphical devices for interaction. On the grid path it starts the [configured storage providers](storage.md#access-and-lifetime) and the dedicated input service, creates two terminal sessions and starts the desktop supervisor. Init holds each session’s control handle and gives it a separate diagnostic reader. The [supervision loop](#supervise) starts both shells. Ctrl+Enter opens the second view on the supported display.

- The [keyboard driver](../../user/keyboard/main.odin) receives a bounded BAR mapping, pinned DMA pages and a waitable MSI-X interrupt on vector 51. It polls a 64-entry split event queue on wakeup. It checks the key capability bits and validates each completion before unpacking the eight-byte event. See [Virtio 1.3 section 5.8](https://docs.oasis-open.org/virtio/virtio/v1.3/virtio-v1.3.html) and the [input event codes](https://github.com/torvalds/linux/blob/master/include/uapi/linux/input-event-codes.h). The VM trusts device DMA. The kernel disables bus mastering on exit and quarantines the pages until reboot.
- The [input service](../../user/compositor/boot_input.odin) alone receives the driver’s event and reset grants. The [desktop](../../user/compositor/desktop.odin) gets named actions. The compositor authorizes window focus. The [terminal](../../user/compositor/foreground.odin) authorizes the active reader through a separate [foreground protocol](abi.md#graphical-terminal-io). Its [stack](../../user/compositor/jobs.odin) keeps suspended contexts through nested launches and view replacement. The first READ resets the driver stream and rejects typing queued for an earlier reader.
- On [normal boot](../manual/12-terminal-and-input.md#122-wiring-on-the-normal-graphical-boot) and in the [two-window diagnostic](../../tools/test_grid.py#L2892) init gives each reader a distinct [set of input methods](../../shared/protocol/keyboard.odin). The [service](../../user/compositor/input_service.odin) maps each method to one queue and status record. It passes device reports and repeat expiry only to the selected target. The desktop coordinates the access checks through test-only control calls.
- If a [repeat deadline](../design/decisions.md#044--schedule-key-repeat-in-the-input-service) expires, the service reads one bounded snapshot including queued releases and processes a pending client request before checking the current hold. An ignored device repeat no longer suppresses a scheduled repeat. A release or focus change can cancel it. The [timing test](../../tools/test_grid.py#L418) observes delivery through the same READ endpoint used by applications.
- On [input or status closure](../../tools/test_grid.py#L460) the terminal discards pending input and continues serving the view. A separate [SESSION_INPUT grant](abi.md#graphical-terminal-io) permits an authorized issuer to reconnect it. On the grid, init gives the replacement provider a binding grant to each terminal. The provider uses [the same issuer routine](../../shared/native/foreground.odin) as startup, then closes those grants. Only the scene may request a fresh focus endpoint.
- The desktop’s private WINDOW_LAUNCH endpoint admits `reader` and `reader2`. It uses [instance-checked service requests](abi.md#graphical-terminal-io) for the scene and input service. Both readers run `grid-view` with separate PAINT methods. Each [grid view](../../user/compositor/grid_view.odin) pulls its binding and actions from the desktop. The compositor draws the status and caret so switching away from a stalled view needs no reply from it. The desktop holds a direct wait for each view and an exit report grant for the scene. It has no command launcher or filesystem authority.
- [Ctrl+W](../manual/12-terminal-and-input.md#keymap-and-shortcuts) detaches the focused view. The session records the close. The desktop retires the view’s control and snapshot grants and the compositor revokes the surface grant and clears its storage. The desktop selects the remaining live window and collects the departing reader on exit. A pending Ctrl+Enter can then attach a new view to the same session. The application keeps its terminal handles and requires no window protocol.
- On unexpected view exit the desktop retires the affected snapshot branch and asks the compositor to revoke that surface’s paint grants and cancel incomplete staging. The replacement starts inactive. Each view has three fault replacements. Clean exits leave that budget intact. See [desktop replacement under pressure](../../tools/test_grid.py#L633).

## [user/init/main.odin](../../user/init/main.odin)

### [`init.user_main`](../../user/init/main.odin#L627)

After checking the ABI and running any scheduler fixture, init validates the read-only [application index](../guides/boot-and-memory.md#boot-application-index). Its entries borrow bytes from the bundle throughout init's lifetime. [The boot probes](../../user/init/probe.odin) wait on the submitted request, the receive endpoint and the storage monitors. A failed display query excludes that endpoint from serial fallback. The console signals setup with CONSOLE_READY and no offers in the normal receive loop. It drains diagnostics through a separate INIT_LOG grant.

```odin
display: int
_, gpu_size := image.find(abi.BUNDLE, rt.startup().bundle_size, transmute([]u8)string("virtio-display"))
if gpu_size > 0 {
	display = launch_role("virtio-display", "virtio-display", .Virtio_Display)
} else {
	display = boot_service(.Display, 0)
	if display <= 0 { retire(DISPLAY_KEY) }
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
start_storage()
console_display := display
if display > 0 && gpu_size == 0 {
	available, responsive := supports_grid(index, display)
	if !responsive { console_display = 0 }
	if available {
		grid.keyboard = start_keyboard(index)
		if grid.keyboard > 0 { start_grid(index, display) }
	}
}
when #config(BOOT_PROGRESS_TEST, false) { if !probe_verified { rt.exit(1) } }
when abi.GPU_GRID {
	// Serial fallback cannot drive the scene's batched display protocol.
	console_display = 0
	if display > 0 { rt.close(display); display = 0 }
}
console := boot_service(.Console, console_display)
if display > 0 {
	// Virtio DMA pages stay quarantined after device loss.
	if gpu_size > 0 { rt.close(display) } else { monitor_display(display) }
}
if console < 0 { rt.exit(1) }
```

A successful [`start_grid`](../../user/init/desktop.odin#L28) never returns to this path. On the serial path init instead [supervises one shell](../../user/init/main.odin#L782) on the console.

### [`serve_launch`](../../user/init/main.odin#L419)

Handle at most one caller. A revoked call can disappear after WAIT_ANY, so poll before using the message. Save the request before `spawn` reuses the staging page. Decode the offers and launch vector, resolve the exact selector and return either a negative status or a fresh wait handle. Public launches use `.App`. A [read-document action](abi.md#opening-a-document) must match the selected boot entry, two exact offers and zero arguments. The private window method uses `window_role` for its two view selectors.

[Service requests](../../user/init/reports.odin), diagnostic pulls, exit reports and collection resolution have separate methods. For the scene, init derives the control endpoint before converting control to a wait. It keeps the root for future desktops. For input, init watches the control directly and issues fresh action, focus and session grants on demand. [A service exit stays pending](../manual/12-terminal-and-input.md#128-recovery) until its replacement is monitored. An occupied role rejects another launch. A stale instance cannot clear a newer exit.

### [`boot_service`](../../user/init/main.odin#L404)

Only trusted startup code chooses a boot role. For the console, shell and framebuffer service, init builds a zero-argument launch vector and uses the fixed service name for both the archive key and diagnostic label.

```odin
boot_service :: proc "contextless" (role: Role, peer: int, slot := 0) -> int {
	key := "shell"
	if role == .Console { key = "console" }
	if role == .Display { key = "display" }
	launch: abi.Payload
	n, ok := protocol.encode_launch(launch[:], key, nil)
	if !ok { return abi.INVALID }
	reserve := SHELL_KEY+slot if role == .Shell else DISPLAY_KEY if role == .Display else 0
	access: ^int
	if role == .Shell && grid.sessions[slot] > 0 { access = &shell_access[slot] }
	return spawn({key=key, label=key}, launch[:n], role, peer, reserve=reserve, access=access)
}
```

### [`spawn`](../../user/init/main.odin#L331)

The resolved key selects the ELF. In paired builds [`build_object`](../../user/init/main.odin#L12) advances a reserved CPU object through separate system calls before the sender can start. Init validates its segments before reserving a task. Only trusted roles supply a nonzero reservation key. [Factory admission](abi.md#factory-reservations) includes the image, address space, private startup and extra mapping tables. [The loader loop](#load) copies pages and reuses the temporary buffer.

[`create`](../../user/init/main.odin#L320) charges the full cost of a protected role, including additional leaf tables. The [desktop setup](../../user/init/desktop.odin) uses a reserved CREATE followed by ABORT to hold the scene, both view budgets, on the paired grid [every other startup role](../manual/09-init-and-supervision.md#paired-startup-capacity), and [two command reservations](../design/decisions.md#066--protect-one-foreground-command-per-terminal) before any ordinary launch. The command budget is fixed at 30 frames. Round each validated segment separately and use ordinary capacity when the sum plus launch overhead exceeds the budget. Only the execution ticket selects the terminal. A helper with LAUNCH cannot claim the reservation by choosing a command name.

```odin
spawn :: proc "contextless" (entry: catalog.Entry, launch: []u8, role: Role, peer: int, names: []string = nil, reserve := 0, access: ^int = nil, execution: u64 = 0) -> int {
	base, size := image.find(abi.BUNDLE, rt.startup().bundle_size, transmute([]u8)entry.key)
	if size == 0 { return abi.NOT_FOUND }
	elf: abi.Image
	if !image.parse(base, size, abi.USER_BASE, abi.IMAGE_LIMIT, &elf) { return abi.BAD_IMAGE }
	// Only a desktop's instance-checked service request selects Scene. Public
	// selectors, arguments and offers cannot request a page count.
	private_pages := 0
	if role == .Scene { private_pages = protocol.GRID_PAGES }
	when abi.BULK {
		if role == .Scene { private_pages = protocol.FRONT_PAGES }
		if role == .App && reserve >= VIEW_KEY && reserve < DISPLAY_KEY { private_pages = protocol.VIEW_PAGES }
	}
	child := create(&elf, role, private_pages, reserve, execution)
	if child < 0 { return child }
	if rc := load(child, &elf); rc != 0 { rt.invoke(abi.SYS_ABORT, child); return rc }
	when abi.BULK {
		if private_pages > 0 {
			rc := build_object(abi.BUFFER_INIT, child, private_pages)
			if rc <= 0 { rt.invoke(abi.SYS_ABORT, child); return rc }
			private_pages = 0 // Already charged to this child's reservation.
		}
	}
	return start_image(child, elf.entry, entry.label, launch, role, peer, names, reserve, access, private_pages)
}

// Boot and installed commands use identical argument, grant, control and
// wait semantics. A prepared image remains inert until this point.
start_image :: proc "contextless" (child: int, entry: u64, label: string, launch: []u8, role: Role, peer: int,
                                   names: []string, reserve: int, access: ^int, private_pages: int) -> int {
	start := cast(^abi.Startup)uintptr(abi.BUFFER)
	start^ = abi.Startup{version=abi.VERSION, label_len=u64(len(label)), data_len=u64(len(launch))}
	copy(start.label[:], transmute([]u8)label)
	copy(start.data[:], launch)
	rc := configure(start, child, peer, role, names, reserve)
	if rc == 0 && access != nil {
		h := rt.invoke(abi.SYS_TASK_ACCESS, child, abi.INSPECT | abi.TERMINATE)
		if h < 0 { rc = h } else { access^ = h }
	}
	if rc == 0 {
		critical := 0
		if role == .Console { critical = 1 }
		rc = rt.invoke(abi.SYS_START, child, int(entry), critical, private_pages)
	}
	if rc < 0 {
		rt.invoke(abi.SYS_ABORT, child)
		return rc
	}
	return child
}
```

### [`load`](../../user/init/main.odin#L23)

Copies the segments of a validated ELF image into a suspended child. The source points into `init`'s read-only archive. `abi.BUFFER` is a writable scratch page belonging to `init`.

**[Lines 25–34](../../user/init/main.odin#L25-L34)** iterate to `memory_size`, clearing the whole scratch page every time. Only the available file bytes are copied. If a segment has 5,000 bytes in the file and 8,192 bytes in memory, the second page gets 904 file bytes followed by 3,192 zeros. Entirely uninitialized pages stay zero.

```odin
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
```

**[Lines 35–38](../../user/init/main.odin#L35-L38)** pass the child handle, destination virtual address and ELF permissions to MAP. The kernel takes a private copy of all 4 KiB before the next iteration reuses the scratch space.

```odin
		rc := rt.invoke(abi.SYS_MAP, child, int(s.address+offset), int(s.flags))
		if rc < 0 { return rc }
	}
}
```

Returns zero after all pages, or the first negative MAP result. `spawn` owns cleanup in the failure case.

### [`configure`](../../user/init/main.odin#L54)

Selects a child's starting handles from its role. In each GRANT call the arguments are the child control handle, the destination slot, the parent's source handle and the permitted operation.

[`attach_device`](../../user/init/main.odin#L48) supplies the original boot lifetime for each fixed role. It refuses a missing observation before making the system call.

**[Lines 54–81](../../user/init/main.odin#L54-L81)** select the display device and set up the serial console. The paired grid uses the GPU slot for `.Display`. The Bochs image uses the boot display slot and can give a replacement display service a [registration endpoint](../manual/11-graphics-and-display.md#113-console-mirroring-and-display-recovery). The separate `.Virtio_Display` role is for the diagnostic driver.

```odin
configure :: proc "contextless" (start: ^abi.Startup, child, peer: int, role: Role, names: []string, reserve: int) -> int {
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
```

The console gets COM1 port and interrupt grants, a diagnostic reader and a temporary `os.console_setup` endpoint. Failure to grant the optional display leaves the serial console usable.

The [other service roles](../../user/init/main.odin#L82-L120) include the keyboard, storage drivers, desktop, input service, terminal and scene. The loader receives a private mapping endpoint and the home provider’s [command lookup route](storage.md#installed-command-selection). It never receives the launch ticket.

**[Lines 134–149](../../user/init/main.odin#L134-L149)** give the two main graphical shells their command, inspection, stop and power grants. The session supplies a foreground controller through SHELL_START. Only a persistent grid also offers installed program preparation.

```odin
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
	}
}
```

The [rest of the shell branch](../../user/init/main.odin#L150-L196) adds the configured storage routes, a copy of the output endpoint and a handle-returning LAUNCH endpoint. The serial shell also gets READ. The scheduler test substitutes a statistics capability and two exit grants for READ.

**[Lines 211–238](../../user/init/main.odin#L211-L238)** install one offered endpoint at a time for an application. Output requires WRITE and a value reply. A document must also return values. Since ENDPOINT_INFO overwrites the first word of the startup record, init restores the ABI version after inspecting the endpoint.

```odin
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
```

Init closes each temporary copy immediately after the grant attempt. If configuration fails, [`start_image`](../../user/init/main.odin#L375-L400) aborts the partial child, including earlier grants. The kernel installs each task's own receive handle during `prepare`.

### Launch policy

```odin
Role :: enum { Display, Virtio_Display, Console, Desktop, Terminal, Keyboard, Input, Scene, Shell, App, Storage, Driver, Disk, Input_Probe, Loader }
```

| Symbol | Meaning |
| --- | --- |
| [`Role`](../../user/init/main.odin#L42) | Policy selected by the launcher for a child. It controls which capabilities are installed and whether the kernel treats the task as essential. Incoming name and arguments can request only an ordinary application. |
| [`Role.Console`](../../user/init/main.odin#L42) | Essential serial service. Receives COM1 access and starts before the shell so its control handle can supply console endpoints. |
| [`Role.Shell`](../../user/init/main.odin#L42) | Noncritical command interpreter supervised by init. Receives terminal I/O and launch access to `init`. The grid adds [line editing](abi.md#graphical-terminal-io). |
| [`Role.App`](../../user/init/main.odin#L42) | Ordinary nonessential child. Receives only endpoints offered by the caller. Bundled apps can omit output. Personal commands require exactly one output offer. The caller can collect its status through a one-use wait handle. |

## [user/init/supervisor.odin](../../user/init/supervisor.odin)

### [`supervise`](../../user/init/supervisor.odin#L165)

The serial path supplies one console. The graphical path supplies two persistent sessions. Each shell’s [start](../../user/init/supervisor.odin#L84) uses its own role reservation and converts control to an exclusive wait. An unmonitored reader must never cause a second launch on the same terminal. The desktop has a separate budget.

The loop waits on init’s receive handle, both shells, desktop, input, scene, optional display and storage monitors. It collects every ready completion before processing one incoming request. An exit in one session never stops the other monitors. See [two supervised shells](../manual/12-terminal-and-input.md#122-wiring-on-the-normal-graphical-boot).

### [Loss of a terminal session](../../user/init/sessions.odin)

The [kernel](../../kernel/events.odin) reports exit readiness on the factory’s retained control. Init collects the exact completion, revokes slot methods and retires the old command and shell. The [desktop](../../user/compositor/session_recovery.odin) withdraws the old renderer and shows a trusted warning. Only the matching numbered gesture consumes the current offer. [ADR 083](../design/decisions.md#083--contain-session-loss-to-one-terminal) covers interrupted recovery and the limits of draft retention.

### Retry deadlines

Each [retry record](../../user/init/supervisor.odin#L33) holds a wait, attempt count, receive count, absolute deadline and manual retry state. Init waits until the earliest deadline. A receive wakeup extends a pending idle delay to 100 ms unless the deadline has arrived or this is the eighth wakeup. There is no nested sleep loop. After the fourth attempt the role stops restarting automatically. Only the current desktop can request [one more shell launch](../design/decisions.md#081--allow-one-user-requested-shell-retry-in-the-original-terminal) for a stopped graphical slot. [Host checks](../../user/init/supervisor_test.odin) exercise independent deadlines and exhaustion.

### [Emergency desktop retry](../../user/init/stopped.odin)

Init watches at most one pending recovery request alongside the existing waits. It withdraws the desktop’s methods, parks input, freezes the display and wakes an idle scene through SESSION_CONTROL. The scene exits on this request only after its PRESENT grant has closed. Only collected completions allow the F12 offer. [Service monitors](../../user/init/reports.odin) track automatic failures separately from instance numbers so withdrawing healthy services preserves their budgets. [ADR 082](../design/decisions.md#082--retry-a-stopped-desktop-through-the-boot-devices) describes the redraw and reactivation boundary.

### [`report`](../../user/init/reports.odin)

The first terminal or serial console owns INIT_LOG (35). The second terminal owns SECOND_LOG (38). Each queue holds one literal per automatic attempt and a final notice. Consuming the last notice on a stopped graphical slot enables a manual retry. Each such attempt uses the same bounded queue. Reads consume only the authorized queue. Service exits use separately acknowledged records.

## [user/console/main.odin](../../user/console/main.odin)

### [`console.user_main`](../../user/console/main.odin#L72)

Initialize the 16550 UART for 115200 baud, eight data bits, no parity and one stop bit. The console disables UART interrupts while rearming IRQ4 and pumping its queues. It enables input interrupts when space is available and output interrupts when bytes remain. It watches for requests and interrupts, adding INIT_LOG when a complete diagnostic fits. Each iteration services at most one caller. A DISPLAY_READY request takes a separate path through [replace_display](../../user/console/main.odin#L55). The console replies before querying the replacement to avoid a cycle of blocked calls.

```odin
@(export=ODIN_OS == .Freestanding)
user_main :: proc "c" () -> ! {
	port := rt.handle(protocol.SERIAL)
	if port < 0 { rt.exit(1) }
	// 16550 UART, 115200 baud, 8 data bits, no parity, one stop bit.
	write_register(port, 1, 0)
	write_register(port, 3, 0x80)
	write_register(port, 0, 1)
	write_register(port, 1, 0)
	write_register(port, 3, 3)
	write_register(port, 2, 7)
	write_register(port, 4, 3)
	connect_display(rt.handle(protocol.DISPLAY))
	// Init publishes diagnostics without waiting for a console reply.
	setup := rt.handle(protocol.CONSOLE_SETUP)
	log := rt.handle("diagnostics")
	if setup < 0 || log < 0 || rt.request(setup, protocol.CONSOLE_READY, "") != 0 || rt.close(setup) != 0 { rt.exit(1) }

	irq := rt.handle("os.com1_irq")
	input, output: term.Queue
	for {
		write_register(port, 1, 0)
		if rt.invoke(abi.SYS_REARM_SERIAL, irq) != 0 { rt.exit(1) }
		pump(port, &input, &output)
		ier := int(input.count < len(input.bytes)) | (int(output.count > 0)<<1)
		write_register(port, 1, ier)
		publish(&input, &output)
		watches := [3]int{abi.SELF, irq, log}
		space := !#config(IGNORE_DIAGNOSTICS, false) && len(output.bytes)-output.count >= protocol.LOG_LIMIT
		events := rt.wait_any(watches[:3 if space else 2])
		if events < 0 { rt.exit(1) }
		if rt.ready(events, log) {
			if rt.request(log, protocol.INIT_LOG, "") != 0 { rt.exit(1) }
			m := rt.message()
			m.op = protocol.WRITE
			size := int(m.length)
			if term.serve(&input, &output, m) != size { rt.exit(1) }
			if terminal.rows > 0 {
				line := m^
				term.draw_text(&terminal, line.bytes[:size])
			}
			continue
		}
		if !rt.ready(events, abi.SELF) { continue }
		m, offers := rt.receive_offers(poll=true)
		if m == nil { continue }
		if m.op == protocol.DISPLAY_READY {
			replace_display(m, offers)
			continue
		}
		status := term.serve(&input, &output, m)
		if m.op == protocol.WRITE && status > 0 && terminal.rows > 0 {
			// A nested display call reuses the IPC page. Preserve both the
			// accepted bytes and the caller's original zero-length reply.
			reply := m^
			term.draw_text(&terminal, reply.bytes[:status])
			m^ = reply
		}
		publish(&input, &output)
		rt.reply(status)
	}
}
```

### [`pump`](../../user/console/main.odin#L17)

Status bit 0 indicates input and bit 5 indicates transmit space. Stop when a queue or the device cannot progress. Each loop handles at most 512 bytes.

```odin
pump :: proc "contextless" (port: int, input, output: ^term.Queue) {
	for input.count < len(input.bytes) && read_register(port, 5)&1 != 0 {
		term.push(input, u8(read_register(port, 0)))
	}
	for output.count > 0 && read_register(port, 5)&0x20 != 0 {
		write_register(port, 0, int(term.pop(output)))
	}
}
```

### [`publish`](../../user/console/main.odin#L26)

Publish input readiness while bytes remain and output readiness while at least one byte fits. Refresh both after serving a request, before replying.

```odin
publish :: proc "contextless" (input, output: ^term.Queue) {
	if rt.set_ready(protocol.READ, input.count > 0) != 0 ||
	   rt.set_ready(protocol.WRITE, output.count < len(output.bytes)) != 0 {
		rt.exit(1)
	}
}
```

### [`serve`](../../shared/terminal/queue.odin#L39)

The serial console uses [push and pop](../../shared/terminal/queue.odin#L11) on independent circular buffers. A short write returns the number of bytes queued. On WOULD_BLOCK neither queue changes. Both the console and the [graphical session](../../shared/terminal/session.odin) use [`serve_read`](../../shared/terminal/queue.odin#L23) for input. Only the console queues raw output for COM1.

```odin
serve_read :: proc "contextless" (input: ^Queue, m: ^abi.Message) -> int {
	if m.length == len(protocol.FRESH_INPUT) && string(m.bytes[:m.length]) == protocol.FRESH_INPUT {
		input^ = {}
		m.length = 0
		return 0
	}
	size := m.length
	m.length = 0
	if size != 1 { return abi.INVALID }
	if input.count == 0 { return abi.WOULD_BLOCK }
	n := min(int(m.bytes[0])+1, input.count)
	for &c in m.bytes[:n] { c = pop(input) }
	m.length = u64(n)
	return 0
}

serve :: proc "contextless" (input, output: ^Queue, m: ^abi.Message) -> int {
	if m.op == protocol.READ { return serve_read(input, m) }
	size := m.length
	m.length = 0
	if m.op != protocol.WRITE || size > protocol.MAX_WRITE { return abi.INVALID }
	n := min(int(size), len(output.bytes)-output.count)
	if n == 0 && size != 0 { return abi.WOULD_BLOCK }
	for c in m.bytes[:n] { push(output, c) }
	return n
}
```

### [`read_register`](../../user/console/main.odin#L8)

Reads a byte from a COM1 register through `SYS_IN`. The offset is relative to `0x3f8` and the kernel checks both the port capability and the range 0 through 7. The wrapper returns the raw integer result unchanged. The polling loop expects a valid port grant and tests status bits at offset 5.

```odin
read_register :: proc "contextless" (port, offset: int) -> int {
	return rt.invoke(abi.SYS_IN, port, offset)
}
```

### [`write_register`](../../user/console/main.odin#L12)

Asks the kernel to write the low byte of `value` to the selected COM1 offset using the console's `os.serial` handle. A nonzero syscall result calls `rt.exit(1)`. The console is essential, so a failed port write stops the session.

```odin
write_register :: proc "contextless" (port, offset, value: int) {
	if rt.invoke(abi.SYS_OUT, port, offset, value) != 0 { rt.exit(1) }
}
```

[Back to the function index](README.md)
