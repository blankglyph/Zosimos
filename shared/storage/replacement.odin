package storage

import "os:abi"
import rt "os:native"

// The caller owns immutable bytes through completion. Only the next packet
// occupies the kernel's submission slot. Other IPC can reuse the buffer.
Replacement :: struct {
	request: int, // Wait for this handle while positive.
	info: Header,
	status: int,  // Final disposition when request is zero.
	doc: int,
	revision: u64,
	data, part: string,
	packet: Header,
}

replacement :: proc "contextless" (doc: int, revision: u64, data: string, token: u64) -> Replacement {
	return {doc=doc, data=data, revision=revision, packet={action=.Begin, revision=revision, length=u64(len(data)), token=token}}
}

// Both blocking and waitable clients issue exactly the same transaction.
// Discard releases staged blocks on a failed chunk. Preserve the first
// failure even if the grant has also disappeared during cleanup.
next_part :: proc "contextless" (s: ^Replacement, reply: Header, rc: int) -> bool {
	if s.packet.action == .Discard { return false }
	s.status = rc
	if rc != 0 {
		if s.packet.action != .Write { return false }
		s.packet, s.part = {action=.Discard}, ""
		return true
	}
	if s.packet.action == .Commit {
		s.info = reply
		return false
	}
	at := int(s.packet.offset)+len(s.part)
	if at < len(s.data) {
		s.packet = {action=.Write, offset=u64(at)}
		s.part = s.data[at:min(at+CHUNK, len(s.data))]
	} else {
		s.packet, s.part = {action=.Commit}, ""
	}
	return true
}

replace :: proc "contextless" (doc: int, revision: u64, data: string, token: u64 = 0, guard: int = 0) -> (Header, int) {
	s := replacement(doc, revision, data, token)
	for {
		info, _, rc := rpc(doc, s.packet, s.part, guard=guard)
		if !next_part(&s, info, rc) { return s.info, s.status }
	}
}

submit_part :: proc "contextless" (s: ^Replacement) {
	for {
		kind := rt.invoke(abi.SYS_ENDPOINT_INFO, s.doc)
		rc := kind
		if kind >= 0 {
			rc = abi.DENIED
			if kind == abi.REPLY_VALUE && encode(rt.message(), s.packet, s.part) {
				rc = rt.submit(s.doc, kind, s.doc)
				if rc > 0 { s.request = rc; return }
			}
		}
		if !next_part(s, {}, rc) { return }
	}
}

start_replace :: proc "contextless" (doc: int, revision: u64, data: string, token: u64 = 0) -> Replacement {
	s := replacement(doc, revision, data, token)
	submit_part(&s)
	return s
}

// Only an acknowledged, well-formed commit can become the next edit base.
// The provider can have published even when the reply was lost or invalid.
replacement_reply :: proc "contextless" (s: ^Replacement, result: abi.Request_Result, m: ^abi.Message) -> (Header, int) {
	commit := s.packet.action == .Commit
	if result.kind == .Unknown && commit { return {}, UNCERTAIN }
	if result.value < 0 { return {}, result.value }
	h, body, ok := decode(m)
	if result.kind != .Replied || result.value != 0 || !ok || h.action != s.packet.action || body != "" ||
	   commit && (h.directory != 0 || h.id == 0 || h.length != u64(len(s.data)) || h.revision == 0 || h.revision != s.revision+1) {
		return {}, UNCERTAIN if commit else abi.INVALID
	}
	return h, 0
}

// Call after readiness. Process one completion per turn, so a stream of
// ready writes and a stream of keystrokes can both make progress.
advance_replace :: proc "contextless" (s: ^Replacement) {
	if s.request <= 0 { return }
	result, rc := rt.collect(s.request)
	if rc == abi.WOULD_BLOCK { return }
	if rc != 0 {
		rt.close(s.request)
		result = {.Unknown, rc}
	}
	s.request = 0
	info, status := replacement_reply(s, result, rt.message())
	if next_part(s, info, status) { submit_part(s) }
}
