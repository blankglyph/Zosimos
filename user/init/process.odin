package init

import "os:abi"
import rt "os:native"
import "os:protocol"

// One ID spans preparation and execution. Before launch the retained
// root controls the shell's storage requests and its one launch ticket.
// After launch only the exact-task grant remains.
Command_Record :: struct {
	root, access: int,
	row: protocol.Process_Row,
	loading: ^Construction,
}
commands: [protocol.GRID_WINDOWS]Command_Record
last_command: u64

name_command :: proc "contextless" (row: ^protocol.Process_Row, selector: string) {
	row.name = {}
	row.size = u8(copy(row.name[:], transmute([]u8)selector))
	for &c in row.name[:row.size] {
		if c < 32 || c >= 127 { c = '?' }
	}
}

release_ticket :: proc "contextless" (record: ^Command_Record) {
	if rt.revoke_descendants(record.root) != 0 || rt.close(record.root) != 0 { rt.exit(1) }
	record.root = 0
}

// A sibling's cleanup can collect an exited task before its terminal
// asks for status or itself exits. Retire only the old command display.
installed_task :: proc "contextless" (table: ^Build_Table, record: ^Command_Record) -> ^Build_Use {
	b := build_for(table, record.row.id)
	if b == nil { record^ = {} }
	return b
}

refresh_command :: proc "contextless" (record: ^Command_Record) {
	if record.root > 0 {
		// A built-in, failed launch or departed workspace may have
		// closed its last copy. Never wait on the controller.
		events, rc := rt.wait_events(nil, 0, []int{record.root})
		if rc != 0 { rt.exit(1) }
		if rt.is_ready(&events, record.root) {
			discard_load(record)
			rt.close(record.root)
			record^ = {}
		}
		return
	}
	if record.access == 0 {
		if record.row.id == 0 { return }
		// Installed processes have their own lifetime. Only their shell
		// command reflects the state of that same launch ID.
		b := installed_task(&builds_in_use, record)
		if b == nil { return }
		state := inspect_build(b)
		if state == abi.CLOSED { record^ = {} }
		else if state > 0 { record.row.state = u8(state) }
		return
	}
	state := rt.invoke(abi.SYS_INSPECT, record.access)
	if state == abi.CLOSED {
		rt.close(record.access)
		record^ = {}
	} else if state > 0 { record.row.state = u8(state) }
	else { rt.exit(1) }
}

begin_command :: proc "contextless" (m: ^abi.Message, count: int) -> int {
	if count != 0 || m.length < 2 || m.length > 256 || m.bytes[0] != protocol.PROCESS_VERSION { return abi.INVALID }
	slot := m.op-protocol.COMMAND_FIRST
	for &prior in commands { refresh_command(&prior) }
	record := &commands[slot]
	if record.row.id != 0 { return abi.BUSY }
	if last_command == max(u64) { return abi.NO_SPACE }
	when abi.OFFLINE_KIT {
		if matching.request > 0 && !secure_routes(2) { return abi.NO_SPACE }
	}
	root := rt.mint_endpoint(protocol.EXECUTE_FIRST+slot, true)
	if root < 0 { return root }
	ticket := rt.duplicate(root)
	if ticket < 0 { rt.close(root); return ticket }
	last_command += 1
	record.root, record.row.id, record.row.state = root, last_command, protocol.PREPARING
	name_command(&record.row, string(m.bytes[1:m.length]))
	packet := protocol.command_id(last_command)
	m^ = {}
	m.length = u64(copy(m.bytes[:], packet[:]))
	return ticket
}

stop_command :: proc "contextless" (record: ^Command_Record) -> int {
	if record.root > 0 {
		discard_load(record)
		release_ticket(record)
		record^ = {}
		return 0
	}
	access := record.access
	if access <= 0 {
		b := installed_task(&builds_in_use, record)
		if b == nil || b.access <= 0 { return abi.NOT_FOUND }
		access = b.access
	}
	rc := rt.invoke(abi.SYS_TERMINATE, access)
	refresh_command(record)
	return rc
}

process_request :: proc "contextless" (m: ^abi.Message, offers: int) -> int {
	if offers != 0 || m.length == 0 || m.bytes[0] != protocol.PROCESS_VERSION { return abi.INVALID }
	if m.op == protocol.INSPECT_COMMANDS {
		if m.length != 1 { return abi.INVALID }
		list := protocol.Process_List{version=protocol.PROCESS_VERSION}
		for &record, i in commands {
			refresh_command(&record)
			list.rows[i] = record.row
		}
		m.length = u64(copy(m.bytes[:], (cast(^[size_of(list)]u8)&list)[:]))
		return 0
	}
	if m.length != 9 { return abi.INVALID }
	id: u64
	copy((cast(^[8]u8)&id)[:], m.bytes[1:9])
	if id == 0 { return abi.INVALID }
	for &record, i in commands {
		if m.op != protocol.STOP_COMMAND && m.op != protocol.CANCEL_FIRST+u64(i) { continue }
		refresh_command(&record)
		if record.row.id == id { return stop_command(&record) }
	}
	return abi.NOT_FOUND
}
