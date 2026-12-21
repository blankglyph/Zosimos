package protocol

import "os:abi"

// Reserved offer tags fit outside the 1..31 private label lengths.
READ_DOCUMENT :: "os.document.read.v1"
READ_TAG :: 255
UNSUPPORTED_ACTION :: -40

Grant :: struct {
	name: string,
	handle: int,
}
Grant_Names :: [abi.MAX_OFFERS]string
#assert(abi.MAX_OFFERS * size_of(abi.Grant_Name) <= len(abi.Payload))

valid_label :: proc "contextless" (name: string) -> bool {
	if len(name) == 0 || len(name) > len(abi.Grant_Name{}.bytes) { return false }
	for c in transmute([]u8)name {
		if c == 0 { return false }
	}
	return true
}

find_grant :: proc "contextless" (start: ^abi.Startup, name: string) -> int {
	if !valid_label(name) { return abi.INVALID }
	for &grant, slot in start.grants {
		if grant.length > len(grant.bytes) { return abi.INVALID }
		if string(grant.bytes[:grant.length]) == name {
			if slot <= abi.SELF { return abi.INVALID }
			return slot
		}
	}
	return abi.NOT_FOUND
}

// Init assigns the slot and labels it in the same record it passes to START.
add_grant :: proc "contextless" (start: ^abi.Startup, name: string) -> int {
	if find_grant(start, name) != abi.NOT_FOUND { return abi.INVALID }
	for &grant, slot in start.grants {
		if slot <= abi.SELF || grant.length != 0 { continue }
		grant.length = u8(copy(grant.bytes[:], transmute([]u8)name))
		return slot
	}
	return abi.NO_SPACE
}

valid_offer :: proc "contextless" (name: string, previous: []string) -> bool {
	if !valid_label(name) || (name != OUTPUT && name != READ_DOCUMENT && len(name) >= 3 && name[:3] == "os.") { return false }
	for prior in previous {
		if prior == name { return false }
	}
	return true
}

// Zero selects output, 255 requests the read-document action. Other
// tags count private label bytes. Reserved names never travel as text.
encode_request :: proc "contextless" (m: ^abi.Message, grants: []Grant, name: string, args: []string) -> (abi.Handle_List, bool) {
	if len(grants) > abi.MAX_OFFERS { return {}, false }
	names: Grant_Names
	offers: abi.Handle_List
	at := 0
	for g, i in grants {
		if g.handle <= 0 || abi.slot_of(u64(g.handle)) <= abi.SELF || !valid_offer(g.name, names[:i]) {
			return {}, false
		}
		names[i] = g.name
		offers[i] = u64(g.handle)
		if g.name == OUTPUT || g.name == READ_DOCUMENT {
			m.bytes[at] = 0 if g.name == OUTPUT else READ_TAG
			at += 1
			continue
		}
		m.bytes[at] = u8(len(g.name))
		at += 1 + copy(m.bytes[at+1:], transmute([]u8)g.name)
	}
	size, ok := encode_launch(m.bytes[at:], name, args)
	if !ok { return {}, false }
	m.op, m.length = LAUNCH, u64(at+size)
	return offers, true
}

decode_request :: proc "contextless" (m: ^abi.Message, names: []string) -> (string, []u8, bool) {
	if m.op != LAUNCH || m.length > len(m.bytes) || len(names) > abi.MAX_OFFERS { return "", nil, false }
	data := m.bytes[:m.length]
	for &name, i in names {
		if len(data) == 0 { return "", nil, false }
		end := 1
		if data[0] == 0 || data[0] == READ_TAG {
			name = OUTPUT if data[0] == 0 else READ_DOCUMENT
		} else {
			end += int(data[0])
			if end > len(data) { return "", nil, false }
			name = string(data[1:end])
			if name == OUTPUT || name == READ_DOCUMENT { return "", nil, false }
		}
		if !valid_offer(name, names[:i]) { return "", nil, false }
		data = data[end:]
	}
	// Forward the original counted selector and arguments, excluding grant labels.
	selector, _, ok := decode_launch(data)
	if !ok { return "", nil, false }
	return selector, data, true
}
