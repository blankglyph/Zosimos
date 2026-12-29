package protocol

import "os:abi"

// Only the input service can read the driver's stream or advance its
// generation. A reset discards the prefetched key and completed backlog.
KEYBOARD :: "os.keyboard"
KEY_EVENT :: 20
KEY_READY :: 21
KEY_RESET :: 22
// Private completion from the current supervised input service. Only
// an accepted request abandoned at its deadline produces this code.
KEY_OVERDUE :: 0x4b4c4154
Key :: struct { code: u16, value: u16 }
Key_Report :: struct #packed { generation: u64, key: Key }

// An empty KEY_EVENT request still reads one Key_Report. The versioned
// expiry request includes the prefetched key and one bounded ring snapshot.
// On KEY_RESET the same request returns the discarded interval's final
// batch (empty payload if none) and the new generation as the result.
KEY_SNAPSHOT :: "\x01"
KEY_RING :: 64
Key_Batch :: struct #packed {
	generation: u64,
	keys: [1+KEY_RING]Key,
}
#assert(size_of(Key_Batch) <= size_of(abi.Payload) && size_of(Key_Report) == 12)

encode_keys :: proc "contextless" (m: ^abi.Message, batch: ^Key_Batch, n: int) -> bool {
	if n <= 0 || n > len(batch.keys) || batch.generation == 0 { return false }
	m.length = u64(size_of(u64) + n*size_of(Key))
	copy(m.bytes[:], (cast(^[size_of(Key_Batch)]u8)batch)[:m.length])
	return true
}

decode_keys :: proc "contextless" (m: ^abi.Message, snapshot: bool, batch: ^Key_Batch) -> int {
	if m.length < size_of(Key_Report) || m.length > size_of(Key_Batch) ||
	   (!snapshot && m.length != size_of(Key_Report)) || (m.length-size_of(u64))%size_of(Key) != 0 { return 0 }
	copy((cast(^[size_of(Key_Batch)]u8)batch)[:], m.bytes[:m.length])
	if batch.generation == 0 { return 0 }
	n := (int(m.length)-size_of(u64))/size_of(Key)
	for key in batch.keys[:n] { if key.value > 2 { return 0 } }
	return n
}

// The scene selects a one-based target (zero clears focus). Each reader
// gets methods for its own slot. No reader message carries a window ID.
INPUT_FOCUS :: 23  // compositor after hit testing
FOCUS_VERSION :: 3
// Only an already presented retry indicator can arm this shortcut.
Focus :: struct #packed { version, target, retry: u8 }

// Read-only query on the scene's existing focus endpoint.
Prompt_Route :: struct #packed { version, target: u8, generation: u64 }

valid_focus :: proc "contextless" (f: Focus) -> bool {
	return f.version == FOCUS_VERSION && int(f.target) <= GRID_WINDOWS+int(abi.OFFLINE_KIT) &&
	       f.retry <= 1 && (f.retry == 0 || f.target != 0 && f.target <= GRID_WINDOWS)
}
INPUT_ACTION :: 24 // desktop commands, never text
INPUT_READ :: 25   // terminal, with the current generation
INPUT_STATUS :: 26 // terminal, including when the text queue is full

Input_Route :: struct { read, status, target: u64 }
input_route :: proc "contextless" (slot: int) -> Input_Route {
	routes := [?]Input_Route{{INPUT_READ, INPUT_STATUS, INPUT_TARGET}, {32, 33, 34}}
	#assert(len(routes) == GRID_WINDOWS)
	return routes[slot]
}

// A separate route to a disconnected terminal. Only an authorized issuer
// can supply a new READ, STATUS, TARGET set. Never a desktop control method.
SESSION_INPUT :: 31
SESSION_INPUT_VERSION :: 1
// A fresh, inactive provider calls from its own startup path. Return the
// reader state in the reply instead of calling back into the issuer.
SESSION_INPUT_FRESH :: 2

Shortcut :: enum int { None, Toggle_Focus, Replace_View, Input_Lost, Open_Terminal, Close_Window, Retry_First, Retry_Second, Fresh_First, Fresh_Second, Point_Window, Minimize, Close_Task, Applications, Choose_File, Revoke_File }
Input_Status :: struct {
	generation: u64,
	active, lost, cancel: u32,
}

// Only the trusted issuer can guarantee common origin. This rejects a
// malformed set even when all three handles are valid individually.
valid_input_route :: proc "contextless" (r: Input_Route) -> bool {
	return r == input_route(0) || r == input_route(1)
}
