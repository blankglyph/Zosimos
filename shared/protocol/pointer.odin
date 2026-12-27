package protocol

// Internal driver endpoints. Only the session input owner may read.
POINTER :: "os.pointer"
POINTER_READ :: 1
// Private Q35 link. Cancellation echoes the complete byte after invalidation.
// Low bits 00 ask for capacity on one source. Only that reply can carry
// a status. No coordinates or key data cross this link.
HOST_NOTICE :: "os.window"
HOST_LEAVE :: 1
HOST_BLUR :: 2
HOST_RESET :: 3
HOST_UNSENT :: 0x40 // BLUR with pending typing in the window
HOST_POINT :: 4
HOST_BUSY :: 0x20
HOST_OFFLINE :: 0x40
INPUT_ROOM :: "\x01\x00\x01" // versioned, distinct from read, snapshot and barrier
// Worst-case Q35 expansion including SYN. Keep room for cleanup.
WINDOW_KEYS :: 6*2 + 8*2
WINDOW_POINTS :: 12*3 + 5*3

room_request :: proc "contextless" (data: []u8) -> bool {
	return len(data) == len(INPUT_ROOM) && string(data) == INPUT_ROOM
}
// Diagnostic witness for a reply rejected after cancellation.
POINTER_LATE :: 2
// Fault-injection witness shared by both input drivers.
PROBE_READ_HELD :: 0x48454c44

// One complete Q35 SYN_REPORT, with the delimiter removed. The driver
// and the input owner each check the entire packet before publishing it.
Pointer_Change :: struct { kind, code: u16, value: u32 }
POINTER_LEFT :: 0x110
POINTER_WHEEL :: 8
POINTER_HORIZONTAL :: 6

// A separate message on the same private read grant. Pause discards a
// stalled interval. Resume is allowed only after a trusted confirmation.
// Flush acknowledges a change of host ownership without spending or
// renewing the single recovery attempt.
POINT_BARRIER_VERSION :: 4
Point_Barrier :: enum u8 { Pause=1, Resume, Start, Flush }
Point_State :: struct #packed { version: u8, action: Point_Barrier, buttons, absolute, spent: u8 }

note_button :: proc "contextless" (state: ^u8, e: Pointer_Change) {
	if e.kind != 1 || e.code < POINTER_LEFT || e.code > POINTER_LEFT+2 { return }
	mask := u8(1)<<uint(e.code-POINTER_LEFT)
	if e.value == 1 { state^ |= mask }
	else if e.value == 0 { state^ &~= mask }
}

valid_change :: proc "contextless" (absolute: bool, e: Pointer_Change) -> bool {
	switch e.kind {
	case 1: return e.code >= POINTER_LEFT && e.code <= POINTER_LEFT+2 && e.value <= 1
	case 2:
		if e.code == POINTER_WHEEL || e.code == POINTER_HORIZONTAL { return e.value != 0 }
		return !absolute && e.code < 2
	case 3: return absolute && e.code < 2 && e.value <= 32767
	}
	return false
}

// Init alone advertises a successfully matched unused role. Only the
// input owner can request its read grant after a trusted confirmation.
POINT_SPARE :: 0x534713
