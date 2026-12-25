package shell

import "os:abi"
import "os:protocol"
import fs "os:storage"
import rt "os:native"

when #config(RECOVERY_TEST, false) {
	// A normal text producer. Absolute deadlines keep the offered load
	// independent of the time spent submitting each line.
	scroll_grid :: proc "contextless" (seconds := 0) {
		// Fill seven numbered lines before the timed stream. Leave a
		// quiet interval for the host to select and verify the sibling.
		warm := 7 if seconds != 0 else 0
		start := rt.monotonic_ns()
		line: [44]u8
		line[42], line[43] = '\r', '\n'
		for i in 0..<warm+60*max(seconds,4) {
			for &c, j in line[:42] { c = 'A'+u8((i+j)%26) }
			if seconds != 0 {
				id := i+1
				for j in 0..<5 { line[4-j] = '0'+u8(id%10); id /= 10 }
				line[5] = ' '
			}
			print(string(line[:]))
			if i+1 < warm { continue }
			if i+1 == warm { start = rt.monotonic_ns()+2_000_000_000 }
			result, rc := rt.wait_until([]int{abi.SELF}, start+(i+1-warm)*1_000_000_000/60)
			if rc != 0 || !result.expired { rt.exit(1) }
		}
	}

	// Measure what an ordinary application receives. Keep rendering out
	// of the timed section. A separate Enter ends each post-release gap.
	measure_repeat :: proc "contextless" () {
		print("hold a and backspace twice\r\n")
		for key in ([4]u8{'a', 8, 'a', 8}) {
			print_hold(measure_hold(key))
		}
	}

	print_hold :: proc "contextless" (sample: [6]int) {
		for n in sample {
			print_number(u64(n))
			print(" ")
		}
		print("\r\n")
	}

	measure_hold :: proc "contextless" (key: u8) -> [6]int {
		first, second, last, count := 0, 0, 0, 0
		shortest, longest := 0, 0
		for {
			c, rc := rt.read_byte(keyboard)
			now := rt.monotonic_ns()
			if rc != 0 || now < 0 { rt.exit(1) }
			if c == 13 {
				// Count followed by times in microseconds. Exclude the
				// first delay from the range of subsequent intervals.
				return {count, (second-first)/1000, (last-first)/1000,
				        (now-last)/1000, shortest/1000, longest/1000}
			}
			if c != key { rt.exit(1) }
			if count == 0 { first = now; second = now }
			if count == 1 { second = now }
			if count >= 2 {
				gap := now-last
				if count == 2 || gap < shortest { shortest = gap }
				longest = max(longest, gap)
			}
			last = now
			count += 1
		}
	}

	load_clients := [?]string{"cpu-a", "cpu-b", "pair-a", "pair-b", "later-a", "later-b", "later-c"}

	start_load :: proc "contextless" (children: []int) -> int {
		gate := rt.mint_endpoint(1)
		if gate <= 0 { rt.exit(1) }
		for _, i in children {
			children[i] = rt.launch_on(launcher, []rt.Grant{{"gate", gate}}, load_clients[i])
			if children[i] <= 0 { rt.exit(1) }
		}
		epoch := rt.monotonic_ns()+250_000_000
		for _ in children {
			if rt.receive().op != 1 { rt.exit(1) }
			rt.reply(epoch)
		}
		return gate
	}

	stop_load :: proc "contextless" (gate: int, children: []int) {
		if rt.set_ready(1, true) != 0 { rt.exit(1) }
		for child in children {
			result, rc := rt.wait(child)
			if rc != 0 || result.kind != .Exited || result.exit_code != 0 { rt.exit(1) }
		}
		if rt.set_ready(1, false) != 0 || rt.close(gate) != 0 { rt.exit(1) }
	}

	measure_contention :: proc "contextless" () {
		print("idle then busy\r\n")
		// Collect all four rows before painting any of them under load.
		samples: [4][6]int
		samples[0] = measure_hold('a')
		children: [len(load_clients)]int
		gate := start_load(children[:])
		samples[1] = measure_hold('a')
		samples[2] = measure_hold(8)
		samples[3] = measure_hold(8) // Held across focus loss and restoration.
		stop_load(gate, children[:])
		for sample in samples { print_hold(sample) }
	}

	// Synthetic service, no storage writes. Hold the provider at explicit
	// protocol boundaries so cancellation never depends on a timed race.
	measure_stall :: proc "contextless" () {
		children: [3]int
		gate := start_load(children[:2])
		children[2] = rt.launch_on(launcher, []rt.Grant{{"gate", gate}}, "paused")
		if children[2] <= 0 { rt.exit(1) }
		m, count := rt.receive_offers()
		if m.op != 1 || count != 1 { rt.exit(1) }
		service := rt.accept_endpoint(2, abi.REPLY_VALUE)
		if service <= 0 { rt.exit(1) }
		m^ = {op=2, length=1}
		m.bytes[0] = 1
		queued := rt.submit(service, abi.REPLY_VALUE)
		if queued <= 0 { rt.exit(1) }
		rejected, rc := rt.collect(queued, true)
		if rc != 0 || rejected != (abi.Request_Result{.Rejected, abi.CANCELLED}) { rt.exit(1) }
		rt.reply(0)

		m^ = {op=2, length=1}
		m.bytes[0] = 2
		request := rt.submit(service, abi.REPLY_VALUE)
		if request <= 0 || !rt.ready(rt.wait_any([]int{service, request}), service) { rt.exit(1) }
		print("Reply paused. X dismisses wait.\r\n")
		key, status := rt.read_byte(keyboard)
		if status != 0 || key != 'x' { rt.exit(1) }
		result, cancelled := rt.collect(request, true)
		if cancelled != 0 || result != (abi.Request_Result{.Unknown, abi.CANCELLED}) { rt.exit(1) }
		print("Outcome unknown. R releases service.\r\n")
		key, status = rt.read_byte(keyboard)
		if status != 0 || key != 'r' { rt.exit(1) }
		stop_load(gate, children[:])
		if rt.close(service) != 0 { rt.exit(1) }
		print("Late reply discarded.\r\n")
	}

	stall_reader :: proc "contextless" (draft: bool) {
		print("reader paused\r\n")
		buf: [5]u8
		n, cursor := 0, 0
		if draft {
			// Leave the caret in the middle of a live edit during the stall.
			for key in ([6]u8{'d','r','f','t',2,2}) {
				if rt.edit_line(line_editor, buf[:], &n, &cursor, key) != 0 { rt.exit(1) }
			}
		}
		result, rc := rt.wait_until([]int{abi.SELF}, rt.monotonic_ns()+6_500_000_000)
		if rc != 0 || !result.expired { rt.exit(1) }
		if draft {
			key, status := rt.read_byte(keyboard)
			if status != 0 || key != 'a' || rt.edit_line(line_editor, buf[:], &n, &cursor, key) != 0 { rt.exit(1) }
			print("\r\n")
		}
	}

	check_shell_grants :: proc "contextless" () {
		input, output := rt.handle(protocol.INPUT), rt.handle(protocol.OUTPUT)
		launcher := rt.handle(protocol.LAUNCHER)
		start, namespace := rt.handle(protocol.SHELL_BINDING), rt.handle(fs.NAMESPACE)
		if output < 0 || launcher < 0 || rt.handle(protocol.LINE_EDITOR) != abi.NOT_FOUND { rt.exit(1) }
		if start > 0 {
			if input != abi.NOT_FOUND || namespace < 0 || rt.handle(protocol.POWER) <= 0 { rt.exit(1) }
		} else if input < 0 { rt.exit(1) }
		for i in abi.SELF+1..<abi.HANDLE_COUNT {
			h := rt.invoke(abi.SYS_STARTUP_HANDLE, i)
			when #config(DESKTOP_TEST, false) {
				if h == rt.handle("desktop_loss") { continue }
			}
			if h == rt.handle(fs.STAGE_ACCESS) || h == rt.handle(fs.INSTALL_ACCESS) ||
			   h == rt.handle(fs.UNINSTALL_ACCESS) || h == rt.handle(protocol.PREPARE_APP) { continue }
			if start < 0 && h == rt.handle("independent") { continue }
			if start > 0 && (h == start || h == namespace || h == rt.handle(protocol.COMMANDS) ||
			                 h == rt.handle(protocol.INSPECTOR) || h == rt.handle(protocol.STOPPER) || h == rt.handle(protocol.POWER) ||
			                 h == rt.handle(protocol.CHOICE) || h == rt.handle(protocol.CHOICE_GRANT)) { continue }
			if h != abi.CLOSED && h != input && h != output && h != launcher { rt.exit(1) }
		}
	}

	// Exercise a partial transfer and a failed interactive launch with
	// copies still live. The replacement reader must get a clean pair.
	check_handoff :: proc "contextless" () {
		old_read, old_line := rt.duplicate(keyboard), rt.duplicate(line_editor)
		if old_read <= 0 || old_line <= 0 { rt.exit(1) }
		defer rt.close(old_read)
		defer rt.close(old_line)
		clear := rt.foreground_grant(foreground, .Clear)
		if clear <= 0 { rt.exit(1) }
		defer rt.close(clear)
		old_clear := rt.duplicate(clear)
		if old_clear <= 0 || rt.terminal_clear(keyboard) != abi.DENIED ||
		   rt.terminal_clear(line_editor) != abi.DENIED { rt.exit(1) }
		defer rt.close(old_clear)
		if rt.foreground_grant(foreground, .Line) != abi.DENIED { rt.exit(1) }
		workspace_job := rt.foreground_grant(foreground, .Workspace)
		if workspace_job <= 0 { rt.exit(1) }
		defer rt.close(workspace_job)
		drop_pair()
		// Knowing the parent's method number cannot retarget the child.
		rt.message()^ = abi.Message{op=protocol.FOREGROUND, length=2}
		rt.message().bytes[0] = protocol.FOREGROUND_VERSION
		rt.message().bytes[1] = u8(protocol.Foreground_Request.Resume)
		if rt.invoke(abi.SYS_CALL, workspace_job, 0, abi.REPLY_HANDLE) != abi.DENIED { rt.exit(1) }
		input, line := rt.foreground_pair(workspace_job)
		if input <= 0 || line <= 0 { rt.exit(1) }
		defer rt.close(input)
		defer rt.close(line)
		if rt.request(input, protocol.READ, "\x00") != abi.WOULD_BLOCK { rt.exit(1) }
		editor := rt.foreground_grant(workspace_job, .Editor)
		if editor <= 0 { rt.exit(1) }
		defer rt.close(editor)
		held := rt.duplicate(editor)
		if held <= 0 { rt.exit(1) }
		defer rt.close(held)
		partial := rt.foreground_grant(editor, .Begin)
		if partial < 0 { rt.exit(1) }
		defer rt.close(partial)
		if rt.foreground_grant(foreground, .Clear) != abi.DENIED ||
		   rt.foreground_grant(workspace_job, .Line) != abi.DENIED ||
		   rt.request(partial, protocol.READ, "\x00") != abi.DENIED { rt.exit(1) }
		// Unwind both jobs from the original controller. Reuse both
		// slots before checking the stale controller and its copy.
		activate(.Resume)
		if rt.request(keyboard, protocol.READ, "\x00") != abi.WOULD_BLOCK { rt.exit(1) }
		check_reused_jobs(workspace_job, editor, held)
		missing := launch_interactive(.Workspace, []rt.Grant{{"foreground", 0},
		                              {protocol.OUTPUT, rt.handle(protocol.OUTPUT)}}, "absent-job")
		if missing.child != abi.NOT_FOUND { rt.exit(1) }
		finish_command(missing, .Workspace)
		if rt.request(keyboard, protocol.READ, "\x00") != abi.WOULD_BLOCK { rt.exit(1) }
		events, rc := rt.wait_events([]int{old_read, old_line, partial, keyboard}, 0)
		if rc != 0 || !rt.is_closed(&events, old_read) || !rt.is_closed(&events, old_line) ||
		   !rt.is_closed(&events, partial) || rt.is_closed(&events, keyboard) ||
		   rt.request(old_read, protocol.READ, "\x00") != abi.CLOSED ||
		   rt.request(old_line, protocol.LINE_EDIT, "") != abi.CLOSED ||
		   rt.terminal_clear(clear) != abi.CLOSED || rt.terminal_clear(old_clear) != abi.CLOSED { rt.exit(1) }
		print("handoff checks passed\r\n")
	}

	check_reused_jobs :: proc "contextless" (old_workspace, old_editor, held: int) {
		child := rt.foreground_grant(foreground, .Workspace)
		if child <= 0 { rt.exit(1) }
		defer rt.close(child)
		drop_pair()
		input, line := rt.foreground_pair(child)
		if input <= 0 || line <= 0 { rt.exit(1) }
		defer rt.close(input)
		defer rt.close(line)
		if rt.request(input, protocol.READ, "\x00") != abi.WOULD_BLOCK { rt.exit(1) }
		editor := rt.foreground_grant(child, .Editor)
		if editor <= 0 { rt.exit(1) }
		defer rt.close(editor)
		reader, edit := rt.foreground_pair(editor)
		if reader <= 0 || edit <= 0 { rt.exit(1) }
		defer rt.close(reader)
		defer rt.close(edit)
		if rt.request(reader, protocol.READ, "\x00") != abi.WOULD_BLOCK ||
		   rt.foreground_grant(editor, .Clear) != abi.DENIED ||
		   rt.foreground_grant(editor, .Workspace) != abi.DENIED ||
		   rt.foreground_grant(old_workspace, .Resume) != abi.CLOSED ||
		   rt.foreground_grant(old_editor, .Begin) != abi.CLOSED ||
		   rt.foreground_grant(held, .Begin) != abi.CLOSED { rt.exit(1) }
		activate(.Resume)
		if rt.request(reader, protocol.READ, "\x00") != abi.CLOSED ||
		   rt.request(edit, protocol.LINE_EDIT, "") != abi.CLOSED ||
		   rt.request(keyboard, protocol.READ, "\x00") != abi.WOULD_BLOCK { rt.exit(1) }
	}

	launch_fault_reader :: proc "contextless" () {
		if begin_operation("probe") != 0 { rt.exit(1) }
		grants := []rt.Grant{{protocol.OUTPUT, rt.handle(protocol.OUTPUT)}}
		child := launch_interactive(.Editor, grants, "probe", nil, "fault-reader")
		finish_command(child, .Editor)
	}

	wait_gate, holder, previous_count: int

	// Keep the wait handles in an independent task. Neither graphical
	// shell should need spare handles from the pool we're testing.
	hold_waits :: proc "contextless" (exited: bool) {
		if holder != 0 { rt.exit(1) }
		wait_gate = rt.mint_endpoint(1)
		if wait_gate <= 0 { rt.exit(1) }
		grants := []rt.Grant{{"gate", wait_gate}, {"launch", launcher}}
		holder = rt.launch_on(launcher, grants, "holder", "exits" if exited else "live")
		if holder <= 0 { rt.exit(1) }
		events := rt.wait_any([]int{abi.SELF, holder}, 3000)
		if !rt.ready(events, abi.SELF) || rt.receive().op != 1 { rt.exit(1) }
		rt.reply(0)
		if rt.launch("done") != abi.NO_SPACE { rt.exit(1) }
		print("exits held\r\n" if exited else "workers held\r\n")
	}

	hold_pool :: proc "contextless" () -> ! {
		gate, launch := rt.handle("gate"), rt.handle("launch")
		local := rt.mint_endpoint(1)
		args: rt.Args
		words := rt.args(&args)
		if gate <= 0 || launch <= 0 || local <= 0 || len(words) != 1 { rt.exit(-1) }
		exited := words[0] == "exits"
		waits: [abi.HANDLE_COUNT]int
		count := 0
		for {
			child := rt.launch_on(launch, []rt.Grant{{"gate", local}}, "park")
			if child == abi.NO_SPACE { break }
			if child <= 0 { rt.exit(-1) }
			waits[count] = child
			count += 1
		}
		spare := rt.duplicate(launch)
		if count == 0 || spare <= 0 || rt.close(spare) != 0 { rt.exit(-1) }
		if exited {
			if rt.set_ready(1, true) != 0 { rt.exit(-1) }
			for w in waits[:count] { if rt.wait_any([]int{w}, 2000) <= 0 { rt.exit(-1) } }
		}
		if rt.request(gate, 1, "") != 0 || rt.wait_any([]int{gate}) <= 0 { rt.exit(-1) }
		if rt.launch_on(launch, nil, "done") != abi.NO_SPACE { rt.exit(-1) }
		for w in waits[:count] {
			state := rt.wait_any([]int{w}, 0)
			if state < 0 || (state > 0) != exited { rt.exit(-1) }
		}
		if !exited && rt.set_ready(1, true) != 0 { rt.exit(-1) }
		for w in waits[:count] {
			c, rc := rt.wait(w)
			if rc != 0 || c.kind != .Exited || c.exit_code != 73 || rt.wait_any([]int{w}, 0) != abi.DENIED { rt.exit(-1) }
		}
		rt.exit(count)
	}

	collect_waits :: proc "contextless" () {
		if holder == 0 || rt.launch("done") != abi.NO_SPACE || rt.set_ready(1, true) != 0 { rt.exit(1) }
		result, status := rt.wait(holder)
		if status != 0 || result.kind != .Exited || result.exit_code <= 0 ||
		   previous_count != 0 && previous_count != int(result.exit_code) { rt.exit(1) }
		if rt.set_ready(1, false) != 0 || rt.close(wait_gate) != 0 { rt.exit(1) }
		previous_count, holder = int(result.exit_code), 0
		child := rt.launch("done")
		if child <= 0 { rt.exit(1) }
		c, rc := rt.wait(child)
		if rc != 0 || c.kind != .Exited || c.exit_code != 0 { rt.exit(1) }
		print("waits reclaimed\r\n")
	}

	fill_slots :: proc "contextless" () {
		// Leave every ordinary task slot occupied while replacing
		// both a shell and the desktop with its two views.
		for i in 0..<32 {
			h := rt.launch("park")
			if h > 0 && (rt.invoke(abi.SYS_INSPECT, h) != abi.DENIED ||
			             rt.invoke(abi.SYS_TERMINATE, h) != abi.DENIED ||
			             rt.invoke(abi.SYS_TASK_ACCESS, h, abi.TERMINATE) != abi.DENIED) { rt.exit(1) }
			if h == abi.NO_SPACE && i > 0 { print("slots full\r\n"); return }
			if h <= 0 || rt.close(h) != 0 { rt.exit(1) }
		}
		rt.exit(1)
	}

	// Leave a writer running across workspace exit. Report its result via
	// a separate filesystem grant so silence alone cannot pass the test.
	late_writer :: proc "contextless" () -> ! {
		owner := rt.handle("owner")
		copy := rt.duplicate(rt.handle(protocol.OUTPUT))
		if copy < 0 { rt.exit(1) }
		print("writer ready\r\n")
		if rt.request(owner, 1, "") != 0 || rt.wait_any([]int{owner}, 2000) != abi.CLOSED { rt.exit(1) }
		if rt.wait_any([]int{abi.SELF}, 1000) != 0 { rt.exit(1) }
		if _, rc := rt.write("!"); rc != abi.CLOSED { rt.exit(1) }
		if _, rc := rt.try_write(copy, "!"); rc != abi.CLOSED { rt.exit(1) }
		if rt.foreground_grant(rt.handle("job"), .Clear) != abi.CLOSED ||
		   rt.request(rt.handle("old-read"), protocol.READ, "\x00") != abi.CLOSED ||
		   rt.request(rt.handle("old-line"), protocol.LINE_EDIT, "") != abi.CLOSED { rt.exit(1) }
		if fs.open(rt.handle("project"), .Make, "closed", true) < 0 { rt.exit(1) }
		rt.exit(0)
	}

	// The worker must start before we die. Leave its wait handle open to
	// exercise owner teardown while a separately scheduled task is live.
	recovery_command :: proc "contextless" (command: string) {
		when #config(DESKTOP_TEST, false) {
			if command == "test-grid-away" {
				h := rt.handle("desktop_loss")
				print("watching desktop\r\n")
				if h <= 0 || !rt.ready(rt.wait_any([]int{h}), h) { rt.exit(1) }
				child := rt.launch_with_output(rt.handle(protocol.OUTPUT), "echo", "while away")
				if child <= 0 { rt.exit(1) }
				result, status := rt.wait(child)
				if status != 0 || result.kind != .Exited || result.exit_code != 0 { rt.exit(1) }
				rt.exit(0)
			}
		}
		if workspace && command == "test-writer" {
			grants := []rt.Grant{{"owner", rt.mint_endpoint(1)}, {"project", rt.handle("project")},
			                    {"job", foreground}, {"old-read", keyboard}, {"old-line", line_editor},
			                    {protocol.OUTPUT, rt.handle(protocol.OUTPUT)}}
			if rt.close(rt.launch_on(launcher, grants, "late")) != 0 { rt.exit(1) }
			if rt.receive().op != 1 { rt.exit(1) }
			rt.reply(0)
			rt.exit(0)
		}
		if command == "test-grid-fault" { rt.startup().version = 0 }
		if command == "test-exit" { rt.exit(0) }
		pressure := command == "test-live" || command == "test-exits"
		if !pressure && command != "test-fault" && command != "test-error" && command != "test-final" { return }
		launcher := rt.handle(protocol.LAUNCHER)
		offers := []rt.Grant{
			{"owner", rt.mint_endpoint(1)}, {"launch", launcher},
			{protocol.OUTPUT, rt.handle("independent")}, {"scoped", rt.handle(protocol.OUTPUT)},
			{"trigger", rt.handle(protocol.INPUT)},
		}
		count := 5 if command == "test-final" else 4
		if pressure {
			if rt.launch_on(launcher, offers[:3], "pressure", command) < 0 { rt.exit(1) }
		} else if rt.launch_on(launcher, offers[:count], "survivor") < 0 { rt.exit(1) }
		if rt.receive().op != 1 { rt.exit(1) }
		rt.reply(0)
		if command == "test-error" { rt.exit(-6) } // Former fault sentinel.
		rt.startup().version = 0 // Read-only page.
		rt.exit(1)
	}

	// Keep every ordinary task slot occupied across the old shell's exit.
	// Two detached clients leave enough room in our own table for replies.
	pressure_worker :: proc "contextless" () -> ! {
		owner, launch := rt.handle("owner"), rt.handle("launch")
		args: rt.Args
		exited := rt.args(&args)[0] == "test-exits"
		for _ in 0..<2 {
			if rt.close(rt.launch_on(launch, nil, "park")) != 0 { rt.exit(1) }
		}
		for _ in 0..<26 {
			child := rt.launch_on(launch, nil, "done" if exited else "park")
			if child < 0 || (exited && !rt.ready(rt.wait_any([]int{child}, 2000), child)) { rt.exit(1) }
		}
		if rt.request(owner, 1, "") != 0 || rt.wait_any([]int{owner}, 2000) != abi.CLOSED { rt.exit(1) }
		rt.close(owner)
		if rt.wait_any([]int{abi.SELF}, 20) != 0 { rt.exit(1) }
		if rt.launch_on(launch, nil, "done") != abi.NO_SPACE { rt.exit(1) }
		print("recovery capacity protected\r\n")
		rt.wait_any([]int{abi.SELF})
		rt.exit(1)
	}

	survivor :: proc "contextless" () -> ! {
		owner := rt.handle("owner")
		if rt.request(owner, 1, "") != 0 || rt.wait_any([]int{owner}, 2000) != abi.CLOSED { rt.exit(1) }
		// On the final fault the host triggers the launch after exhaustion.
		if input := rt.handle("trigger"); input > 0 {
			c, rc := rt.read_byte(input)
			if rc != 0 || c != 'x' { rt.exit(1) }
		} else {
			// Submit during backoff, after the completion wakeup.
			if rt.wait_any([]int{abi.SELF}, 20) != 0 { rt.exit(1) }
		}
		// The shell's own route must have closed, including on the final
		// attempt. Our independent grant still supports direct delegation.
		if _, status := rt.try_write(rt.handle("scoped"), "!"); status != abi.CLOSED { rt.exit(1) }
		grants := []rt.Grant{{protocol.OUTPUT, rt.handle(protocol.OUTPUT)}}
		child := rt.launch_on(rt.handle("launch"), grants, "echo", "worker alive")
		if child < 0 { rt.exit(1) }
		result, rc := rt.wait(child)
		if rc != 0 || result.kind != .Exited || result.exit_code != 0 { rt.exit(1) }
		print("worker done\r\n")
		rt.exit(0)
	}
}
