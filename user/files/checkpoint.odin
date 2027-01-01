package files

import "os:abi"
import rt "os:native"
import "os:protocol"

// On failure leave the last complete copy in the session. Never display
// a change that the session hasn't acknowledged.
checkpoint :: proc "contextless" (d: ^Draft, h: protocol.Draft_Header, data: []u8 = nil) {
	protocol.draft_packet(rt.message(), protocol.DRAFT_EDIT, h, data)
	if rc := rt.invoke(abi.SYS_CALL, d.checkpoint, 0, abi.REPLY_VALUE); rc != 0 { rt.exit(rc) }
}

seed :: proc "contextless" (d: ^Draft) {
	if d.checkpoint <= 0 || d.synced { return }
	at := 0
	for {
		end := min(d.size, at+protocol.DRAFT_CHUNK)
		checkpoint(d, {action=.Seed, offset=u16(at), count=u16(d.size),
		               caret=u16(d.at), earlier=u8(d.earlier_unknown)}, d.bytes[at:end])
		if end == d.size { break }
		at = end
	}
	d.synced = true
}

release_copy :: proc "contextless" (d: ^Draft) {
	if d.synced {
		checkpoint(d, {action=.Clear})
		d.synced = false
	}
}

tracked_key :: proc "contextless" (d: ^Draft, key: u8) -> string {
	when ODIN_OS == .Freestanding {
		at, size := d.at, d.size
		issue := edit_key(d, key)
		if d.checkpoint <= 0 || at == d.at && size == d.size { return issue }
		if !d.synced {
			if size != d.size { seed(d) }
		} else {
			// All editor edits are one insertion or deletion at either
			// side of the old caret. Navigation moves the caret alone.
			first := min(at, d.at)
			added, removed := max(0, d.size-size), max(0, size-d.size)
			checkpoint(d, {action=.Change, offset=u16(first), count=u16(removed), caret=u16(d.at)}, d.bytes[first:first+added])
		}
		return issue
	} else { return edit_key(d, key) }
}

restore_draft :: proc "contextless" (d: ^Draft, earlier: ^bool) -> bool {
	for {
		checkpoint(d, {action=.Read, offset=u16(d.size)})
		h, data, ok := protocol.draft_body(rt.message())
		if !ok || h.action != .Read || int(h.offset) != d.size || h.count > len(d.bytes) ||
		   h.caret > h.count || d.size+len(data) > int(h.count) { return false }
		d.size += copy(d.bytes[d.size:], data)
		if d.size == int(h.count) { d.at = int(h.caret); earlier^ = h.earlier == 1; break }
		if len(data) == 0 { return false }
	}
	if validate_text(contents(d)) != "" || d.at > 0 && d.bytes[d.at-1] == '\r' { return false }
	for c, i in d.bytes[:d.at] {
		if c == '\n' { d.start = i+1; d.line += 1 }
	}
	d.synced = true
	return true
}
