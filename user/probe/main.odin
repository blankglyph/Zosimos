package probe

import "os:abi"
import "os:protocol"
import rt "os:native"

// Test-only program. The full launch vector leaves no room for an output offer.
@(export)
user_main :: proc "c" () -> ! {
	output := rt.handle(protocol.OUTPUT)
	storage: rt.Args
	args := rt.args(&storage)
	if rt.program() == "probe" && len(args) == 255 {
		if output != abi.NOT_FOUND { rt.exit(1) }
		for arg, i in args {
			if i < 250 {
				if len(arg) != 1 || arg[0] != u8(i) { rt.exit(1) }
			} else if arg != "" { rt.exit(1) }
		}
		rt.exit(255)
	}
	if len(args) == 1 && args[0] == "fault-reader" {
		input, line := rt.handle("keyboard"), rt.handle("line")
		if input <= 0 || line <= 0 || rt.handle("foreground") != abi.NOT_FOUND ||
		   rt.handle(protocol.SHELL_BINDING) != abi.NOT_FOUND ||
		   rt.request(input, protocol.FOREGROUND, "") != abi.DENIED ||
		   rt.request(line, protocol.INPUT_TARGET, "") != abi.DENIED { rt.exit(1) }
		rt.write("reader ready\r\n")
		c, rc := rt.read_byte(input)
		if rc != 0 || c != 'x' { rt.exit(1) }
		buf: [1]u8
		n, cursor := 0, 0
		if rt.edit_line(line, buf[:], &n, &cursor, c) != 0 { rt.exit(1) }
		rt.startup().version = 0 // Fault with trailing text still in flight.
		rt.exit(1)
	}
	if output < 0 || rt.handle(protocol.INPUT) != abi.NOT_FOUND ||
	   rt.handle(protocol.LAUNCHER) != abi.NOT_FOUND || rt.handle(protocol.SERIAL) != abi.NOT_FOUND ||
	   rt.request(output, protocol.READ, "") != abi.DENIED ||
	   rt.handle(protocol.COMMANDS) != abi.NOT_FOUND || rt.handle(protocol.INSPECTOR) != abi.NOT_FOUND ||
	   rt.handle(protocol.STOPPER) != abi.NOT_FOUND || rt.handle(protocol.POWER) != abi.NOT_FOUND || rt.handle("commands") != abi.NOT_FOUND ||
	   rt.request(output, protocol.STOP_COMMAND, "") != abi.DENIED ||
	   rt.invoke(abi.SYS_TERMINATE, output) != abi.DENIED ||
	   rt.handle(protocol.LINE_EDITOR) != abi.NOT_FOUND || rt.request(output, protocol.LINE_EDIT, "") != abi.DENIED ||
	   rt.terminal_clear(output) != abi.DENIED ||
	   rt.handle(protocol.KEYBOARD) != abi.NOT_FOUND || rt.request(output, protocol.KEY_EVENT, "") != abi.DENIED ||
	   rt.request(output, protocol.KEY_RESET, "") != abi.DENIED ||
	   rt.request(output, protocol.INPUT_FOCUS, "") != abi.DENIED ||
	   rt.request(output, protocol.INPUT_ACTION, "") != abi.DENIED ||
	   rt.request(output, protocol.INPUT_READ, "") != abi.DENIED ||
	   rt.request(output, protocol.INPUT_STATUS, "") != abi.DENIED ||
	   rt.handle(protocol.SHELL_BINDING) != abi.NOT_FOUND || rt.handle("foreground") != abi.NOT_FOUND ||
	   rt.request(output, protocol.SHELL_START, "") != abi.DENIED ||
	   rt.request(output, protocol.FOREGROUND, "") != abi.DENIED ||
	   rt.request(output, protocol.INPUT_TARGET, "") != abi.DENIED ||
	   rt.request(output, protocol.SESSION_INPUT, "") != abi.DENIED ||
	   rt.invoke(abi.SYS_ATTACH, output, abi.KEYBOARD_SLOT) != abi.DENIED ||
	   rt.invoke(abi.SYS_CALL, -1) != abi.DENIED ||
	   rt.invoke(abi.SYS_CREATE, abi.FACTORY) != abi.DENIED ||
	   rt.handle(protocol.DISPLAY) != abi.NOT_FOUND || rt.request(output, protocol.PRESENT, "") != abi.DENIED ||
	   rt.handle(protocol.DISPLAY_SETUP) != abi.NOT_FOUND ||
	   rt.request(output, protocol.DISPLAY_READY, "", output) != abi.DENIED ||
	   rt.invoke(abi.SYS_ATTACH, output, abi.GPU_SLOT) != abi.DENIED ||
	   rt.startup().display != {} || rt.invoke(abi.SYS_ATTACH, output, abi.BOOT_DISPLAY_SLOT) != abi.DENIED ||
	   rt.invoke(abi.SYS_MAKE_WAIT, output) != abi.DENIED ||
	   rt.invoke(abi.SYS_STATS, output) != abi.DENIED ||
	   rt.invoke(abi.SYS_IN, abi.PORT, 0) != abi.DENIED ||
	   rt.invoke(abi.SYS_REPLY) != abi.INVALID ||
	   rt.invoke(999) != abi.INVALID {
		rt.exit(1)
	}
	rt.message()^ = abi.Message{op=protocol.WRITE, length=len(abi.Payload)+1}
	if rt.invoke(abi.SYS_CALL, output) != abi.INVALID { rt.exit(1) }
	// Console policy is narrower than the generic transport.
	rt.message()^ = abi.Message{op=protocol.WRITE, length=protocol.MAX_WRITE+1}
	if rt.invoke(abi.SYS_CALL, output) != abi.INVALID { rt.exit(1) }
	// The host compares every selector byte and the independently built target.
	if len(rt.program()) == 255 {
		start := rt.startup()
		if string(start.label[:start.label_len]) != "shell" || len(args) != 0 { rt.exit(1) }
		when #config(ALTERNATE_PROBE, false) {
			rt.write("second: ")
		} else {
			rt.write("first: ")
		}
		rt.write(rt.program())
		rt.write("\r\n")
		rt.exit(0)
	}
	if rt.program() == "argument probe" {
		if len(args) != 4 || args[0] != "" || args[1] != "a  b" ||
		   args[2] != "say \"hi\"" || args[3] != "" { rt.exit(1) }
		rt.write("arguments preserved\r\n")
		rt.exit(0)
	}
	if len(args) == 1 {
		switch args[0] {
		case "negative": rt.exit(-6)
		case "denied": rt.exit(abi.DENIED)
		case "minimum": rt.exit(min(int))
		case "maximum": rt.exit(max(int))
		}
	}
	if rt.program() != "probe" || len(args) != 0 { rt.exit(1) }
	rt.write("access checks passed\r\n")
	rt.exit(0)
}
