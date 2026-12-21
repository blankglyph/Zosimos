package shell

import "os:abi"
import rt "os:native"
import "os:protocol"

parse_id :: protocol.parse_id

process_command :: proc "contextless" (words: []string) {
	listing := words[0] == "ps"
	grant := rt.handle(protocol.INSPECTOR if listing else protocol.STOPPER)
	if grant <= 0 || workspace || foreground <= 0 {
		print("Process control needs a desktop shell.\r\n")
		return
	}
	if listing {
		if len(words) != 1 { show_help(words[:1]); return }
		list_commands(grant)
		return
	}
	id := parse_id(words[1]) if len(words) == 2 else 0
	if id == 0 { print("Use stop ID. Find the ID with ps.\r\n"); return }
	packet := protocol.command_id(id)
	switch rt.request(grant, protocol.STOP_COMMAND, string(packet[:])) {
	case 0: print("Command stopped. Check for changes.\r\n")
	case abi.NOT_FOUND, abi.CLOSED: print("No such command. Check ps again.\r\n")
	case: print("Cannot stop command. Check ps again.\r\n")
	}
}

list_commands :: proc "contextless" (grant: int) {
	version := [1]u8{protocol.PROCESS_VERSION}
	rc := rt.request(grant, protocol.INSPECT_COMMANDS, string(version[:]))
	list: protocol.Process_List
	m := rt.message()
	if rc != 0 || m.length != size_of(list) || m.bytes[0] != protocol.PROCESS_VERSION {
		print("Cannot list commands. Try ps again.\r\n")
		return
	}
	// Printing reuses the IPC buffer. Copy the entire snapshot first.
	copy((cast(^[size_of(list)]u8)&list)[:], m.bytes[:size_of(list)])
	any_live := false
	for &row in list.rows {
		if row.id == 0 { continue }
		if row.size > len(row.name) || (row.state != abi.RUNNABLE && row.state != abi.BLOCKED && row.state != protocol.PREPARING) {
			print("Invalid command record. Try ps again.\r\n")
			return
		}
		if !any_live { print("ID  State    Program\r\n") }
		any_live = true
		print_number(row.id)
		switch row.state {
		case abi.RUNNABLE: print("   running  ")
		case abi.BLOCKED: print("   blocked  ")
		case protocol.PREPARING: print("   preparing  ")
		}
		print(string(row.name[:row.size]))
		print("\r\n")
	}
	if !any_live { print("No running commands.\r\n") }
}
