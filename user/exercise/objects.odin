package exercise

import "os:abi"
import rt "os:native"

// Test fixture only. Each object holds one byte. A session's method selects
// both the object and its rights, including for copies in other tasks.
Object_Session :: struct {
	method: u64,
	root: int,
	object: u8,
	writable: bool,
}

Object_Service :: struct {
	values: [2]u8,
	sessions: [3]Object_Session,
	last_method: u64,
}

open_session :: proc "contextless" (service: ^Object_Service, object: u8, writable: bool) -> ^Object_Session {
	if (object != 'A' && object != 'B') || service.last_method == max(u64) { rt.exit(1) }
	for &session in service.sessions {
		if session.root != 0 { continue }
		service.last_method += 1
		root := rt.mint_endpoint(service.last_method)
		if root < 0 { rt.exit(1) }
		session = {method=service.last_method, root=root, object=object, writable=writable}
		return &session
	}
	rt.exit(1)
}

// Only called between requests, after replying to all accepted work.
// Keep the binding as long as any delegated copy survives.
retire_session :: proc "contextless" (session: ^Object_Session) -> bool {
	root := session.root
	events := rt.wait_any(nil, 0, []int{root})
	if events == 0 { return false }
	if !rt.ready(events, root) || rt.close(root) != 0 { rt.exit(1) }
	session^ = {}
	return true
}

// "rA" reads one byte as a value reply. "wAx" replaces it with x.
// The target byte is a claim to check, never an index supplied by the client.
object_request :: proc "contextless" (service: ^Object_Service, m: ^abi.Message) -> int {
	for session in service.sessions {
		if session.root == 0 || session.method != m.op { continue }
		if m.length < 2 || m.length > 3 { return abi.INVALID }
		if m.bytes[1] != session.object { return abi.DENIED }
		value := &service.values[session.object-'A']
		switch m.bytes[0] {
		case 'r':
			if m.length != 2 { return abi.INVALID }
			return int(value^)
		case 'w':
			if m.length != 3 { return abi.INVALID }
			if !session.writable { return abi.DENIED }
			value^ = m.bytes[2]
			return 0
		}
		return abi.INVALID
	}
	return abi.DENIED
}
