package application

import "os:abi"
import "os:protocol"
import fs "os:storage"

// One already-selected document. No path, parent, launcher or write grant.
// Each response borrows the IPC buffer until the next call.
Query :: #type proc "contextless" (doc: int, request: fs.Header) -> (fs.Header, string, int)
CHANGED :: "Package changed. Check it again."
INVALID_REPLY :: "Invalid storage reply. Check the volume."

read_issue :: proc "contextless" (rc: int) -> string {
	switch rc {
	case fs.CONFLICT: return CHANGED
	case abi.DENIED: return "Access denied. Choose a readable package."
	case abi.CLOSED, abi.CANCELLED, fs.OFFLINE: return "Package unavailable. Reopen the file."
	case fs.CORRUPT, fs.IO: return "Read failed. Check the source volume."
	}
	return INVALID_REPLY
}

check_document :: proc "contextless" (doc: int, query: Query, selected: ^fs.Header = nil, buf: ^protocol.ABI_Message = nil) -> (Header, [32]u8, string) {
	info, _, rc := query(doc, {action=.Stat})
	if rc != 0 { return {}, {}, read_issue(rc) }
	if info.writable != 0 || info.directory != 0 { return {}, {}, "Select one read-only document." }
	if info.volume == 0 || info.id == 0 || info.revision == 0 || info.action != .Stat { return {}, {}, INVALID_REPLY }
	// Bound work even if the peer claims more than an entire v1 volume.
	if info.length > 64<<20 { return {}, {}, "Package exceeds the v1 volume limit." }
	s := begin(info.length)
	if s.issue != "" { return {}, {}, s.issue }
	for s.hash.bytes < info.length {
		chunk, issue := document_chunk(doc, query, info, s.hash.bytes)
		if issue != "" { return {}, {}, issue }
		if issue := feed(&s, transmute([]u8)chunk); issue != "" { return {}, {}, intake_error(&s,buf) }
	}
	if issue := confirm_document(doc, query, info); issue != "" { return {}, {}, issue }
	h, digest, issue := finish(&s)
	if issue == "" && selected != nil { selected^ = info }
	return h, digest, issue
}

document_chunk :: proc "contextless" (doc: int, query: Query, info: fs.Header, offset: u64) -> (string, string) {
	if offset >= info.length { return "", INVALID_REPLY }
	reply, chunk, status := query(doc, {action=.Read, revision=info.revision, offset=offset})
	if status != 0 { return "", read_issue(status) }
	if reply.action != .Read || reply.offset != offset || reply.revision != info.revision ||
	   len(chunk) == 0 || len(chunk) > fs.CHUNK || u64(len(chunk)) > info.length-offset {
		return "", INVALID_REPLY
	}
	return chunk, ""
}

confirm_document :: proc "contextless" (doc: int, query: Query, info: fs.Header) -> string {
	// A change after the final Read must not be reported as a successful
	// check of the new contents. A rename of this same object is harmless.
	last, _, status := query(doc, {action=.Stat})
	if status != 0 { return read_issue(status) }
	if last.action != .Stat || last.writable != 0 || last.directory != 0 { return INVALID_REPLY }
	if last.id != info.id || last.volume != info.volume || last.durable != info.durable ||
	   last.revision != info.revision || last.length != info.length { return CHANGED }
	return ""
}
