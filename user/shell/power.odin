package shell

import "os:abi"
import rt "os:native"
import "os:protocol"
import fs "os:storage"

power_step :: proc "contextless" (control: int, step: u8) -> int {
	m := rt.message()
	m^ = {op=protocol.POWER_METHOD, length=2}
	m.bytes[0], m.bytes[1] = protocol.POWER_VERSION, step
	return rt.invoke(abi.SYS_CALL, control, 0, abi.REPLY_HANDLE)
}

drain_provider :: proc "contextless" (endpoint, deadline: int) -> int {
	defer rt.close(endpoint)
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

prepare_power :: proc "contextless" (control: int, restart: bool) -> int {
	holds: [protocol.POWER_SLOTS]int
	defer { for h in holds { if h > 0 { rt.close(h) } } }
	// Discover the temporary service before taking any holds, so status
	// output cannot block other terminals' storage. Drain in slot order.
	temporary := power_step(control, protocol.TEMPORARY_SLOT)
	defer { if temporary > 0 { rt.close(temporary) } }
	if temporary == protocol.TEMPORARY_RETIRED {
		print("@temporary unavailable. Checking storage.\r\n")
	} else {
		print("Checking jobs and flushing storage...\r\n")
		if temporary <= 0 { return temporary }
	}
	deadline := rt.monotonic_ns()+8_000_000_000
	for &hold, i in holds {
		endpoint: int
		if i == protocol.TEMPORARY_SLOT {
			if temporary == protocol.TEMPORARY_RETIRED { continue }
			endpoint, temporary = temporary, 0
		} else { endpoint = power_step(control, u8(i)) }
		if endpoint == abi.NOT_FOUND { continue }
		if endpoint <= 0 { return endpoint }
		hold = drain_provider(endpoint, deadline)
		if hold <= 0 { return hold }
	}
	if rt.monotonic_ns() >= deadline { return abi.CANCELLED }
	return power_step(control, protocol.REBOOT if restart else protocol.SHUTDOWN)
}

power_command :: proc "contextless" (words: []string) {
	control := rt.handle(protocol.POWER)
	if workspace || control <= 0 { print("Use a main graphical terminal.\r\n"); return }
	if len(words) != 1 { show_help(words[:1]); return }
	rc := prepare_power(control, words[0] == "reboot")
	switch rc {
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
