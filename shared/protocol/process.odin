package protocol

// A trusted desktop shell can inspect and stop the desktop's two
// ordinary commands. A workspace gets only its own launch route.
COMMANDS :: "os.commands"
INSPECTOR :: "os.inspect"
STOPPER :: "os.stop"
COMMAND_FIRST :: 50 // 50, 51
CANCEL_FIRST :: 52 // 52, 53
INSPECT_COMMANDS :: 54
STOP_COMMAND :: 55
DISARM :: 56
EXECUTE_FIRST :: 57 // 57, 58
// Each detachable terminal retains its own command and cancel methods.
// A larger window budget must not silently overlap these capabilities.
#assert(COMMAND_FIRST+GRID_WINDOWS <= CANCEL_FIRST)
#assert(CANCEL_FIRST+GRID_WINDOWS <= INSPECT_COMMANDS)
PROCESS_VERSION :: 2
PREPARING :: 3

is_execution :: proc "contextless" (op: u64) -> bool {
	return op >= EXECUTE_FIRST && op < EXECUTE_FIRST + GRID_WINDOWS
}

is_command_launch :: proc "contextless" (op: u64) -> bool {
	return op >= COMMAND_FIRST && op < COMMAND_FIRST + GRID_WINDOWS
}

is_cancel :: proc "contextless" (op: u64) -> bool {
	return op >= CANCEL_FIRST && op < CANCEL_FIRST + GRID_WINDOWS
}

// The identifier selects a record only under an appropriate endpoint.
// Never expose arguments, kernel table positions or handles.
Process_Row :: struct #packed {
	id: u64,
	state, size: u8,
	name: [32]u8,
}

Process_List :: struct #packed {
	version: u8,
	rows: [GRID_WINDOWS]Process_Row,
}

command_id :: proc "contextless" (id: u64) -> [9]u8 {
	packet := [9]u8{0=PROCESS_VERSION}
	raw := transmute([8]u8)id
	copy(packet[1:], raw[:])
	return packet
}

// Decimal identifiers in shell commands. Zero is never a valid target.
parse_id :: proc "contextless" (s: string) -> u64 {
	id: u64
	for c in transmute([]u8)s {
		if c < '0' || c > '9' { return 0 }
		d := u64(c-'0')
		if id > (max(u64)-d)/10 { return 0 }
		id = id*10+d
	}
	return id
}
