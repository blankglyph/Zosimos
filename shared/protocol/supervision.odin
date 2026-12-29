package protocol

import "os:abi"

// Private init methods. A service exit is read repeatedly until an exact
// acknowledgement. Console diagnostics have a single consuming reader.
INIT_LOG :: 35
INPUT_EXIT :: 36
SCENE_EXIT :: 37
SECOND_LOG :: 38
DESKTOP_LIFETIME :: 39
TEST_DESKTOP_LOSS :: 40 // Diagnostic images only.
// Only a desktop gets the two instance-checked launch methods. Only a
// compositor can fetch a new focus grant after an input service change.
REPLACE_INPUT :: 41
REPLACE_SCENE :: 42
SCENE_FOCUS :: 43
SCENE_LIFETIME :: 44
PROMPT_READY :: 49 // Current scene only, after display and route acknowledgement.
LOG_LIMIT :: 64

// Only the current desktop may observe stopped shells and request a
// single attempt against an exact, unconsumed stop in that slot.
SHELL_RECOVERY :: 46
SHELL_RECOVERY_VERSION :: 2
Stopped_Shells :: [GRID_WINDOWS]u64
// Only the desktop receives the right to start a fresh session and
// obtain its view grants. Every attempt consumes a distinct offer.
SESSION_RENEW :: 48
SESSION_VERSION :: 1
Recovery_Offers :: struct {
	shells, sessions: Stopped_Shells,
}
Session_Request :: struct #packed {
	version, slot, snapshot: u8,
	attempt: u64,
}

Shell_Retry :: struct #packed {
	version, slot: u8,
	attempt: u64,
}

// A desktop shell can request a barrier for each storage slot, then
// ask init to verify all current providers before a platform transition.
POWER :: "os.power"
POWER_METHOD :: 0x504f_5752
// The floating scene can start only the fixed shutdown helper. Its wait
// reports a refusal. The scene never holds storage or provider grants.
MENU_SHUTDOWN :: 0x504f_574d
SHUTDOWN_STEP :: 0x504f_5753
Shutdown_Error :: enum u8 { Failed, Busy, Draft, Application, Storage, Temporary, Capacity, Timeout }
POWER_VERSION :: 3
POWER_SLOTS :: 4
TEMPORARY_SLOT :: POWER_SLOTS-1
// Only init can return this for the final, collected RAM service.
TEMPORARY_RETIRED :: -55
// Init started no provider for this volume since startup, so it has nothing to flush.
STORAGE_UNUSED :: -60
SHUTDOWN :: POWER_SLOTS
REBOOT :: POWER_SLOTS+1

// Independent readiness and consumption. A log request carries no slot.
session_log :: proc "contextless" (slot: int) -> u64 {
	logs := [?]u64{INIT_LOG, SECOND_LOG}
	#assert(len(logs) == GRID_WINDOWS)
	return logs[slot]
}

Exit_Report :: struct {
	instance: u64,
	result: abi.Completion,
}

exit_request :: proc "contextless" (pending: ^Exit_Report, m: ^abi.Message) -> int {
	n := m.length
	m.length = 0
	if n != 0 && n != size_of(u64) { return abi.INVALID }
	if pending.instance == 0 { return abi.WOULD_BLOCK }
	if n == 0 {
		m.length = size_of(Exit_Report)
		copy(m.bytes[:], (cast(^[size_of(Exit_Report)]u8)pending)[:])
		return 0
	}
	id: u64
	copy((cast(^[8]u8)&id)[:], m.bytes[:8])
	if id != pending.instance { return abi.DENIED }
	pending^ = {}
	return 0
}

// Private emergency controls are derived from device controls held by
// init. The devices have no ordinary client method for these actions.
RECOVERY_VERSION :: 3
KEY_RECOVERY :: 0x4b52_4554
GRID_READY :: 47
// Without ordered host focus notices, Offer_Local and Confirm are
// separately displayed. Ask and Accept belong to the parked keyboard.
Recovery_Action :: enum u8 { Park, Freeze, Offer, Retry, Resume, Disable, Offer_Local, Ask, Confirm, Accept }
Recovery_Packet :: struct #packed {
	version: u8,
	action: Recovery_Action,
	reason: Stopped,
}

recovery_action :: proc "contextless" (m: ^abi.Message, offers: int) -> (Recovery_Packet, bool) {
	p: Recovery_Packet
	if offers != 0 || m.length != size_of(p) || m.bytes[0] != RECOVERY_VERSION ||
	   m.bytes[1] > u8(Recovery_Action.Accept) || m.bytes[2] == 0 || m.bytes[2] > u8(Stopped.Standby) {
		return {}, false
	}
	copy((cast(^[size_of(p)]u8)&p)[:], m.bytes[:m.length])
	if (p.action == .Disable) != (p.reason == .Keyboard) { return {}, false }
	return p, true
}
