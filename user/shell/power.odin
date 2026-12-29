package shell

import "os:abi"
import rt "os:native"
import "os:protocol"
import fs "os:storage"

power_step :: proc "contextless" (control: int, step: u8, menu := false) -> int {
	m := rt.message()
	m^ = {op=protocol.SHUTDOWN_STEP if menu else protocol.POWER_METHOD, length=2}
	m.bytes[0], m.bytes[1] = protocol.POWER_VERSION, step
	return rt.invoke(abi.SYS_CALL, control, 0, abi.REPLY_HANDLE)
}

// The caller keeps the endpoint. A held barrier leaves the provider's facts in the message.
drain_provider :: proc "contextless" (endpoint, deadline: int) -> int {
	m := rt.message()
	m^ = {op=fs.QUIESCE, length=1}
	m.bytes[0] = fs.VERSION
	request := rt.submit(endpoint, abi.REPLY_HANDLE, endpoint)
	if request <= 0 { return request }
	events, rc := rt.wait_until([]int{request}, deadline)
	cancel := rc != 0 || events.expired || !rt.is_ready(&events, request)
	reply, err := rt.collect(request, cancel)
	if err != 0 { rt.close(request); return err }
	if cancel {
		if reply.value > 0 { rt.close(reply.value) }
		return abi.CANCELLED
	}
	return reply.value
}

// One complete check of everything that can still block a power change.
Power_Check :: struct {
	holds: [protocol.POWER_SLOTS]int,
	unused: bool, // a volume had no provider since startup
	// Closes with the @temporary provider that answered, so a replacement never looks the same.
	provider: int,
	temporary: fs.Held,
}

Power_Stop :: enum { Refused, Unreadable, Unasked, Cancelled, Changed }

release_holds :: proc "contextless" (c: ^Power_Check) {
	for &h in c.holds { if h > 0 { rt.close(h) }; h = 0 }
}

end_check :: proc "contextless" (c: ^Power_Check) {
	release_holds(c)
	if c.provider > 0 { rt.close(c.provider) }
	c^ = {}
}

hold_storage :: proc "contextless" (control: int, c: ^Power_Check, menu := false) -> (Power_Stop, int) {
	// Discover the temporary service before taking any holds, so status
	// output cannot block other terminals' storage. Drain in slot order.
	c.provider = power_step(control, protocol.TEMPORARY_SLOT, menu)
	retired := c.provider == protocol.TEMPORARY_RETIRED
	if retired {
		if !menu { print("@temporary unavailable. Checking storage.\r\n") }
	} else {
		if !menu { print("Checking jobs and flushing storage...\r\n") }
		if c.provider <= 0 { return temporary_stop(c.provider), c.provider }
	}
	deadline := rt.monotonic_ns()+8_000_000_000
	for &hold, i in c.holds[:protocol.TEMPORARY_SLOT] {
		endpoint := power_step(control, u8(i), menu)
		if endpoint == protocol.STORAGE_UNUSED { c.unused = true; continue }
		if endpoint == abi.NOT_FOUND { continue }
		if endpoint <= 0 { return .Refused, endpoint }
		hold = drain_provider(endpoint, deadline)
		rt.close(endpoint)
		if hold <= 0 { return .Refused, hold }
	}
	// Last, so that nothing can change these files while the rest is checked.
	// A confirmed final exit has already lost them. There is nothing to compare.
	if !retired {
		hold := &c.holds[protocol.TEMPORARY_SLOT]
		hold^ = drain_provider(c.provider, deadline)
		if hold^ <= 0 { return temporary_stop(hold^), hold^ }
		m := rt.message()
		if m.length != size_of(fs.Held) { return .Unreadable, 0 }
		c.temporary = (cast(^fs.Held)&m.bytes[0])^
		if c.temporary.version != fs.VERSION { return .Unreadable, 0 }
	}
	if rt.monotonic_ns() >= deadline { return .Refused, abi.CANCELLED }
	return .Refused, 0
}

// Do not send anyone to look at a disk because this service gave no answer.
temporary_stop :: proc "contextless" (rc: int) -> Power_Stop {
	return .Unreadable if rc == abi.CLOSED || rc == fs.OFFLINE else .Refused
}

// Removing the last file is a change too. Only a service that init saw end for
// good is exempt: its files are gone whatever anyone answers.
same_work :: proc "contextless" (asked, now: ^Power_Check) -> bool {
	if now.provider == protocol.TEMPORARY_RETIRED { return true }
	return rt.invoke(abi.SYS_ENDPOINT_INFO, asked.provider) == abi.REPLY_HANDLE && asked.temporary == now.temporary
}

// With a disk missing, @temporary can hold the only copy of someone's work.
// Ask between two complete checks and hold nothing while the person decides.
// A yes counts only for the files it was given for. The second check keeps
// them still until init, which checks everything again, changes the power.
change_power :: proc "contextless" (control: int, name: string, menu := false) -> (Power_Stop, int) {
	restart := name == "reboot"
	asked, now: Power_Check
	defer end_check(&asked)
	defer end_check(&now)
	if stop, rc := hold_storage(control, &now, menu); stop != .Refused || rc != 0 { return stop, rc }
	if now.unused && now.temporary.entries != 0 {
		// A menu click never answers a separate temporary-file question.
		if menu { return .Unasked, 0 }
		release_holds(&now)
		if stop, rc := confirm_loss(name, restart); stop != .Refused || rc != 0 { return stop, rc }
		asked, now = now, {}
		if stop, rc := hold_storage(control, &now, menu); stop != .Refused || rc != 0 { return stop, rc }
		if !same_work(&asked, &now) { return .Changed, 0 }
	}
	return .Refused, power_step(control, protocol.REBOOT if restart else protocol.SHUTDOWN, menu)
}

// The question is a command of its own, so Ctrl+C and a stop from the other
// terminal end it. It has to finish before the next check looks for jobs.
confirm_loss :: proc "contextless" (name: string, restart: bool) -> (Power_Stop, int) {
	if rc := begin_operation(name); rc < 0 { return .Unasked, rc }
	p := Confirmation{stage=operation.ticket}
	rc := open_prompt(&p)
	opened := rc == 0
	if opened {
		print("A disk is offline. Files in @temporary\r\nwill be lost.\r\n")
		print("Restart anyway? yes + Enter or Esc> " if restart else "Shut down anyway? yes + Enter or Esc> ")
		rc = prompt_yes(&p)
	}
	close_prompt(&p)
	asked := foreground > 0 && keyboard == 0
	cancelled := end_operation()
	if asked { activate(.Resume) } else if cancelled { activate(.Restart) }
	if cancelled || opened && rc != 0 { return .Cancelled, 0 }
	return .Unasked if rc != 0 else .Refused, rc
}

power_command :: proc "contextless" (words: []string) {
	control := rt.handle(protocol.POWER)
	if workspace || control <= 0 { print("Use a main graphical terminal.\r\n"); return }
	if len(words) != 1 { show_help(words[:1]); return }
	stop, rc := change_power(control, words[0])
	switch stop {
	case .Unreadable: print("Could not check @temporary. Try again.\r\n"); return
	case .Unasked: print("Could not ask. System still on.\r\n"); return
	case .Cancelled: print("Cancelled. System still on.\r\n"); return
	case .Changed: print("Files in @temporary have changed.\r\nSystem still on. Try again.\r\n"); return
	case .Refused:
	}
	switch rc {
	case protocol.WINDOW_BUSY: print("Close the app first. F5 for status.\r\n")
	case protocol.DRAFT_BLOCKED: print("Recover or discard the draft first.\r\n")
	case abi.BUSY: print("Busy. Finish other commands first.\r\n")
	case fs.RESTART_LIMIT: print("Storage restart limit. System still on.\r\n")
	case fs.IO: print("Flush failed. Check storage and retry.\r\n")
	case abi.CANCELLED: print("Storage timed out. Check before retry.\r\n")
	case abi.CLOSED, fs.OFFLINE: print("Storage unavailable. Check and retry.\r\n")
	case abi.NO_SPACE: print("Free resources and try again.\r\n")
	case: print("Power request failed. System still on.\r\n")
	}
}

when abi.OFFLINE_KIT {
	// No terminal, reader or namespace is needed. Every return path has
	// already released its holds before the scene receives the refusal.
	menu_shutdown :: proc "contextless" (control: int) -> protocol.Shutdown_Error {
		stop, rc := change_power(control, "shutdown", menu=true)
		if stop == .Unasked { return .Temporary }
		if stop == .Unreadable { return .Storage }
		switch rc {
		case protocol.WINDOW_BUSY: return .Application
		case protocol.DRAFT_BLOCKED: return .Draft
		case abi.BUSY: return .Busy
		case fs.RESTART_LIMIT, fs.IO, abi.CLOSED, fs.OFFLINE: return .Storage
		case abi.CANCELLED: return .Timeout
		case abi.NO_SPACE: return .Capacity
		}
		return .Failed
	}
}
