package protocol

import "os:abi"

// Private methods on one terminal. Only the parent controller can
// authorize recovery. Neither the display nor a line grant can read it.
DRAFT_EDIT :: 0x4452_0001
DRAFT_ADMIN :: 0x4452_0002
DRAFT_PENDING :: 0x4452_0003
DRAFT_HANDLE :: "draft"
DRAFT_VERSION :: 2
DRAFT_LIMIT :: 4096
DRAFT_BLOCKED :: -51
DRAFT_ORPHAN :: -52
SAVE_ABSENT :: -53
SAVE_CONFIRMED :: -54
SAVE_UNCHECKABLE :: -56 // This picker cannot reacquire the target.

Draft_Action :: enum u8 { Seed, Change, Read, Clear, Resolved, Proof, Query, Drop, Accept_Proof }
Draft_Header :: struct {
	version: u8,
	action: Draft_Action,
	offset, count, caret: u16,
	earlier, reserved: u8,
}
DRAFT_CHUNK :: len(abi.Payload)-size_of(Draft_Header)

draft_packet :: proc "contextless" (m: ^abi.Message, method: u64, h: Draft_Header, data: []u8 = nil) {
	header := h
	header.version = DRAFT_VERSION
	m^ = {op=method, length=u64(size_of(header)+len(data))}
	copy(m.bytes[:], (cast(^[size_of(header)]u8)&header)[:])
	copy(m.bytes[size_of(header):], data)
}

draft_body :: proc "contextless" (m: ^abi.Message) -> (h: Draft_Header, data: []u8, ok: bool) {
	if m.length < size_of(h) || m.length > len(m.bytes) || m.bytes[0] != DRAFT_VERSION ||
	   m.bytes[1] > u8(Draft_Action.Accept_Proof) || m.bytes[8] > 1 || m.bytes[9] != 0 { return }
	copy((cast(^[size_of(h)]u8)&h)[:], m.bytes[:size_of(h)])
	return h, m.bytes[size_of(h):m.length], true
}
