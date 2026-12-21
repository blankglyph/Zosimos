package console

import "os:abi"
import "os:protocol"
import term "os:terminal"
import rt "os:native"

read_register :: proc "contextless" (port, offset: int) -> int {
	return rt.invoke(abi.SYS_IN, port, offset)
}

write_register :: proc "contextless" (port, offset, value: int) {
	if rt.invoke(abi.SYS_OUT, port, offset, value) != 0 { rt.exit(1) }
}

// Both loops are bounded by the queue size, even under continuous traffic.
pump :: proc "contextless" (port: int, input, output: ^term.Queue) {
	for input.count < len(input.bytes) && read_register(port, 5)&1 != 0 {
		term.push(input, u8(read_register(port, 0)))
	}
	for output.count > 0 && read_register(port, 5)&0x20 != 0 {
		write_register(port, 0, int(term.pop(output)))
	}
}

publish :: proc "contextless" (input, output: ^term.Queue) {
	if rt.set_ready(protocol.READ, input.count > 0) != 0 ||
	   rt.set_ready(protocol.WRITE, output.count < len(output.bytes)) != 0 {
		rt.exit(1)
	}
}

terminal: term.Terminal

submit :: proc "contextless" (endpoint: int, msg: ^abi.Message) -> int {
	rt.message()^ = msg^
	rc := rt.invoke(abi.SYS_CALL, endpoint, 0, abi.REPLY_VALUE)
	if rc != 0 || rt.message().length != 0 { return abi.INVALID }
	return 0
}

connect_display :: proc "contextless" (endpoint: int) {
	if endpoint < 0 { return }
	terminal.endpoint, terminal.submit = endpoint, nil
	m := rt.message()
	m^ = abi.Message{op=protocol.PRESENT}
	if rt.invoke(abi.SYS_CALL, endpoint, 0, abi.REPLY_VALUE) != 0 ||
	   m.op != protocol.PRESENT || m.length != size_of(protocol.Extent) { return }
	extent: protocol.Extent
	copy((cast(^[size_of(protocol.Extent)]u8)&extent)[:], m.bytes[:m.length])
	terminal.submit = submit
	term.open_display(&terminal, extent)
}

replace_display :: proc "contextless" (m: ^abi.Message, offers: int) {
	if m.length != 0 || offers != 1 { rt.reply(abi.INVALID); return }
	old := terminal.endpoint
	if old > 0 && rt.invoke(abi.SYS_ENDPOINT_INFO, old) != abi.CLOSED {
		rt.reply(abi.BUSY)
		return
	}
	endpoint := rt.accept_endpoint(protocol.PRESENT, abi.REPLY_VALUE)
	if endpoint < 0 { rt.reply(endpoint); return }
	if old > 0 { rt.close(old) }
	// The replacement is blocked in CALL until our reply. Querying its
	// extent earlier would leave both tasks waiting on each other.
	rt.reply(0)
	connect_display(endpoint)
}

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
