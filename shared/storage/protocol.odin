package storage

import "os:abi"

// Wire v11 adds provider-issued save receipts and scoped recovery.
VERSION :: 11
SAVE_TOKEN :: u64(1) << 63
QUIESCE :: 0x5346_0016
// Comes back with a power barrier and stays true while someone holds it.
// Each published change raises generation. The same value from the same
// running provider therefore means the same names and contents.
Held :: struct { version, generation, entries: u64 }
INSTALL_REVIEW :: 0x5346_0014
INSTALL_LIFETIME :: 0x5346_0015
REVIEW_ACCESS :: "install-review"
ROOT :: 0x5346_0000
TEMP :: ROOT + 5
STAGE_ROOT :: ROOT + 6
INSTALL_ROOT :: ROOT + 7
REGISTRY_ROOT :: ROOT + 8
LOAD_ROOT :: ROOT + 9
UNINSTALL_ROOT :: ROOT + 10
UNINSTALL_RESOLVE :: 0x5346_0013
UNINSTALL_ACCESS :: "os.uninstall.v1"
LIVE_BUILDS :: 0x5346_0012
INSTALL_RESOLVE :: 0x5346_0011
INSTALL_ACCESS :: "os.install.v1"
STAGE_RESOLVE :: 0x5346_0010
STAGE_ACCESS :: "os.stage.v1"
NAMES := [6]string{"home", "documents", "projects", "downloads", "archive", "temporary"}

CONFLICT :: -20
EXISTS :: -21
NOT_EMPTY :: -22
IO :: -23
WRONG_TYPE :: -24
OFFLINE :: -25
CORRUPT :: -26
UNCERTAIN :: -27
AT_ROOT :: -28
MOVE_UNCERTAIN :: -29
NEWER_APP :: -31
RECORDED_WINDOW :: -32
NO_PREVIOUS :: -33

// A collection always returns a handle. A document, cursor or mutation
// session returns values. Method numbers select sessions, never objects.
Action :: enum u8 {
	Invalid, Open, Directory, Make, List, Manage, Inspect,
	Next, Stat, Read, Begin, Write, Commit, Discard, Remove, Rename, Reopen, Capabilities, View, Scope, Revoker, Withdraw,
	Prepare_Create, Apply_Create, Locate, Ascend, Move_From, Move_To, Move,
	Prepare_Stage, Seal,
	Prepare_Install, Plan, Register, Inventory, Lookup, Prune_Access, Prune, Select_Command, Selected,
	Prepare_Uninstall, Uninstall, Approve, Begin_Save, Recover_Save,
	Select_Previous, Confirm_Registration,
}
Header :: struct {
	version: u8,
	action: Action,
	writable, directory, durable: u8,
	reserved: [3]u8,
	offset, length, revision, id, volume, token: u64,
}
// Capabilities reports feature bits in token and a transport code in id.
FEATURE_STAGED :: 1
FEATURE_REOPEN :: 2
FEATURE_FLUSH :: 4
TRANSPORT := [6]string{"RAM", "virtio", "AHCI", "AHCI-HDD", "AHCI-SSD", "NVMe"}

SIZE :: size_of(Header)
CHUNK :: len(abi.Payload)-SIZE
#assert(SIZE == 56)

encode :: proc "contextless" (m: ^abi.Message, h: Header, bytes: string = "") -> bool {
	if len(bytes) > CHUNK { return false }
	m.length = SIZE + u64(len(bytes))
	raw := transmute([SIZE]u8)h
	copy(m.bytes[:SIZE], raw[:])
	m.bytes[0] = VERSION
	copy(m.bytes[SIZE:], transmute([]u8)bytes)
	return true
}

decode :: proc "contextless" (m: ^abi.Message) -> (Header, string, bool) {
	if m.length < SIZE || m.length > len(m.bytes) || m.bytes[0] != VERSION ||
	   m.bytes[1] == 0 || m.bytes[1] > u8(Action.Confirm_Registration) || m.bytes[2] > 1 ||
	   m.bytes[3] > 1 || m.bytes[4] > 1 { return {}, "", false }
	h: Header
	copy((cast(^[SIZE]u8)&h)[:], m.bytes[:SIZE])
	if h.reserved != {} { return {}, "", false }
	return h, string(m.bytes[SIZE:m.length]), true
}

// Exact UTF-8. Reject overlong encodings, surrogate values and non-scalars.
valid_name :: proc "contextless" (name: string) -> bool {
	if len(name) < 1 || len(name) > 255 || name == "." || name == ".." { return false }
	for i := 0; i < len(name); {
		c := name[i]
		i += 1
		if c == 0 || c == '/' { return false }
		if c < 128 { continue }
		if c < 0xc2 || c > 0xf4 { return false }
		n := 1 if c < 0xe0 else (2 if c < 0xf0 else 3)
		if i+n > len(name) { return false }
		if c == 0xe0 && name[i] < 0xa0 || c == 0xed && name[i] >= 0xa0 ||
		   c == 0xf0 && name[i] < 0x90 || c == 0xf4 && name[i] >= 0x90 { return false }
		for b in transmute([]u8)name[i:i+n] { if b&0xc0 != 0x80 { return false } }
		i += n
	}
	return true
}

error_text :: proc "contextless" (rc: int) -> string {
	switch rc {
	case abi.INVALID: return "invalid name or request"
	case abi.DENIED: return "access denied"
	case abi.CLOSED, OFFLINE: return "provider unavailable"
	case RESTART_LIMIT: return "Provider restart limit reached."
	case abi.BUSY: return "busy"
	case abi.NOT_FOUND: return "not found"
	case abi.NO_SPACE: return "capacity exhausted"
	case CONFLICT: return "revision conflict"
	case EXISTS: return "already exists"
	case NOT_EMPTY: return "directory not empty"
	case WRONG_TYPE: return "wrong object type"
	case CORRUPT: return "damaged volume"
	case NEWER_APP: return "app needs newer software"
	case RECORDED_WINDOW: return "recorded window v1 unavailable"
	case NO_PREVIOUS: return "no previous build kept"
	case AT_ROOT: return "at collection root"
	case MOVE_UNCERTAIN: return "Move uncertain. Check both paths."
	case UNCERTAIN: return "save uncertain, reopen before retry"
	}
	return "storage I/O error"
}

NAMESPACE :: "os.collections"
RESOLVE :: 5
// Init can distinguish a temporary outage from a spent restart budget.
RESTART_LIMIT :: -30

// Trusted picker methods list only in @projects. These methods
// can select one leaf for read, edit or creation. The application receives
// only a document or a pending destination, never the listing method.
PICK_READ :: ROOT+0x17
PICK_EDIT :: ROOT+0x18
PICK_CREATE :: ROOT+0x19
PROJECTS :: 2
