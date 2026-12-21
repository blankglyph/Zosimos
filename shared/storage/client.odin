package storage

import "os:abi"
import rt "os:native"

// A successful value reply borrows the IPC page until the next call.
rpc :: proc "contextless" (endpoint: int, h: Header, data: string = "", handle := false, guard: int = 0) -> (Header, string, int) {
	if endpoint < 0 { return {}, "", endpoint }
	kind := rt.invoke(abi.SYS_ENDPOINT_INFO, endpoint)
	if kind < 0 { return {}, "", kind }
	if kind != (abi.REPLY_HANDLE if handle else abi.REPLY_VALUE) { return {}, "", abi.DENIED }
	m := rt.message()
	if !encode(m, h, data) { return {}, "", abi.INVALID }
	rc: int
	if guard == 0 {
		rc = rt.invoke(abi.SYS_CALL, endpoint, 0, kind)
	} else {
		result := rt.guarded_call(endpoint, kind, guard)
		rc = result.value
		if result.kind == .Unknown {
			#partial switch h.action {
			case .Make, .Apply_Create, .Commit, .Rename, .Remove, .Seal, .Register, .Prune, .Uninstall: return {}, "", UNCERTAIN
			}
		}
	}
	if rc < 0 || handle { return {}, "", rc }
	reply, bytes, ok := decode(m)
	if !ok || reply.action != h.action || rc != 0 { return {}, "", abi.INVALID }
	return reply, bytes, 0
}
open :: proc "contextless" (parent: int, action: Action, key: string = "", write := false, guard: int = 0) -> int {
	_, _, rc := rpc(parent, Header{action = action, writable = u8(write)}, key, true, guard)
	return rc
}
// Prepare one fixed name. For documents, replace(grant, 0, data) publishes
// the first revision. Only directories use apply_create.
prepare_create :: proc "contextless" (parent: int, key: string, directory: bool, guard := 0) -> int {
	_, _, rc := rpc(parent, {action=.Prepare_Create, writable=1, directory=u8(directory)}, key, true, guard)
	return rc
}

apply_create :: proc "contextless" (grant: int) -> int {
	_, _, rc := rpc(grant, {action=.Apply_Create}, guard=grant)
	return rc
}

// Pair two one-name move grants in a single CALL from the file worker.
// A lost reply can follow publication, so never fall back to copying.
move :: proc "contextless" (source, target: int) -> int {
	if source <= 0 || target <= 0 { return abi.INVALID }
	kind := rt.invoke(abi.SYS_ENDPOINT_INFO, source)
	if kind < 0 { return kind }
	if kind != abi.REPLY_VALUE { return abi.DENIED }
	m := rt.message()
	if !encode(m, {action=.Move}, "") { return abi.INVALID }
	rt.handle_list()[0] = u64(target)
	rc := rt.invoke(abi.SYS_CALL, source, 1, abi.REPLY_VALUE)
	if rc == UNCERTAIN || rc == abi.CLOSED { return MOVE_UNCERTAIN }
	if rc < 0 { return rc }
	reply, data, ok := decode(m)
	if rc != 0 || !ok || reply.action != .Move || data != "" { return MOVE_UNCERTAIN }
	return 0
}

stat :: proc "contextless" (handle: int) -> (Header, int) {
	h, _, rc := rpc(handle, Header{action = .Stat})
	return h, rc
}

// Only a granted parent can reopen a durable document, even after rename.
reopen :: proc "contextless" (parent: int, volume, id: u64, write := false) -> int {
	_, _, rc := rpc(parent, {action = .Reopen, volume = volume, id = id, writable = u8(write)}, "", true)
	return rc
}

capabilities :: proc "contextless" (parent: int, guard: int = 0) -> (Header, int) {
	cursor := open(parent, .List, guard=guard)
	if cursor < 0 { return {}, cursor }
	defer rt.close(cursor)
	h, _, rc := rpc(cursor, {action = .Capabilities}, guard=guard)
	return h, rc
}

// Only the view is for delegation. Keep the value-only withdrawal handle
// private. Losing it does not implicitly withdraw already-issued access.
scoped_view :: proc "contextless" (parent: int, write := false) -> (view, revoker, status: int) {
	controller := open(parent, .Scope, "", write)
	if controller < 0 { return 0, 0, controller }
	defer rt.close(controller)
	control := open(controller, .Revoker)
	if control < 0 { return 0, 0, control }
	access := open(controller, .View, "", write)
	if access < 0 {
		rt.close(control)
		return 0, 0, access
	}
	return access, control, 0
}

withdraw :: proc "contextless" (revoker: int) -> int {
	_, _, rc := rpc(revoker, {action=.Withdraw})
	return rc
}
