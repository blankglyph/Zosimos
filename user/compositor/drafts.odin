package compositor

import "os:abi"
import "os:protocol"

// The first shell is a supervised session identity. Deeper contexts are
// short-lived. Invalidate a departing workspace before reusing its slot.
ORPHAN :: -1
Draft_Store :: struct {
	bytes: [protocol.DRAFT_LIMIT]u8,
	size, caret, owner: int,
	proof: [protocol.DRAFT_CHUNK]u8,
	proof_size: int,
	earlier_unknown: bool,
	// A proposed writer may disappear before the editor receives it.
	offered: [protocol.DRAFT_CHUNK]u8,
	offered_size: int,
}

retire_draft :: proc "contextless" (d: ^Draft_Store, keep: int) {
	d.offered_size = 0
	if d.owner == 0 && d.size > 0 { d^ = {} } // Incomplete seed.
	else if d.owner > 1 && d.owner > keep { d.owner = ORPHAN }
}

draft_access :: proc "contextless" (d: ^Draft_Store, depth: int) -> int {
	if d.owner == 0 { return abi.NOT_FOUND }
	if d.owner == ORPHAN && depth == 1 { return protocol.DRAFT_ORPHAN }
	if d.owner != depth { return abi.DENIED }
	return 0
}

// The terminal holds opaque bytes and a shell-supplied receipt. It has
// neither file handles nor any means of resolving a name. A single writer
// waits for each acknowledgement before presenting the corresponding frame.
draft_request :: proc "contextless" (d: ^Draft_Store, stack: ^Job_Stack, m: ^abi.Message) -> int {
	h, data, ok := protocol.draft_body(m)
	if !ok || stack.count == 0 { return abi.INVALID }
	depth := stack.count
	editing := stack.jobs[depth-1].role == .Editor
	offset, count, caret := int(h.offset), int(h.count), int(h.caret)
	if m.op == protocol.DRAFT_ADMIN {
		if offset != 0 || count != 0 || caret != 0 { return abi.INVALID }
		if editing {
			if h.action != .Proof || d.owner != depth-1 { return abi.DENIED }
			if len(data) == 0 { return abi.INVALID }
			d.offered_size = copy(d.offered[:], data)
			return 0
		}
		rc := draft_access(d, depth)
		if len(data) != 0 { return abi.INVALID }
		if h.action == .Drop && (rc == 0 || rc == protocol.DRAFT_ORPHAN) {
			d^ = {}
			return 0
		}
		if rc != 0 { return rc }
		if h.action != .Query { return abi.DENIED }
		protocol.draft_packet(m, m.op, {action=.Query}, d.proof[:d.proof_size])
		return 0
	}
	if m.op != protocol.DRAFT_EDIT || !editing || depth < 2 { return abi.DENIED }
	if h.action == .Seed {
		if d.owner != 0 || offset != d.size || count > len(d.bytes) || caret > count ||
		   offset+len(data) > count || len(data) == 0 && count != 0 { return abi.INVALID }
		// A fresh seed can follow a confirmed rescue in the same editor.
		// Preserve the warning without retaining a clean draft or receipt.
		d.earlier_unknown = d.earlier_unknown || h.earlier == 1
		d.size += copy(d.bytes[offset:], data)
		if d.size == count { d.caret, d.owner = caret, depth-1 }
		return 0
	}
	if d.owner != depth-1 { return abi.DENIED }
	#partial switch h.action {
	case .Change:
		end := offset+count
		size := d.size-count+len(data)
		if end > d.size || size > len(d.bytes) || caret > size { return abi.INVALID }
		if count != 0 || len(data) != 0 {
			copy(d.bytes[offset+len(data):size], d.bytes[end:d.size])
			copy(d.bytes[offset:], data)
		}
		d.size, d.caret = size, caret
	case .Read:
		if len(data) != 0 || offset > d.size { return abi.INVALID }
		last := min(d.size, offset+protocol.DRAFT_CHUNK)
		protocol.draft_packet(m, m.op, {action=.Read, offset=h.offset, count=u16(d.size),
		                               caret=u16(d.caret), earlier=u8(d.earlier_unknown)}, d.bytes[offset:last])
	case .Clear: d^ = {}
	case .Accept_Proof:
		if len(data) != 0 || offset != 0 || count != 0 || caret != 0 || h.earlier != 0 { return abi.INVALID }
		if d.offered_size == 0 { return abi.DENIED }
		// Only an accepted writer can supersede an unanswered save.
		if d.proof_size != 0 { d.earlier_unknown = true }
		d.proof_size = copy(d.proof[:], d.offered[:d.offered_size])
		d.offered_size = 0
	case .Resolved: d.proof_size, d.offered_size = 0, 0
	case: return abi.DENIED
	}
	return 0
}
