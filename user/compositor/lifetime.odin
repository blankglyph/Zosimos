package compositor

// Private scene policy. The controller derives owner from the bound
// connection and scene from its own lifetime. A name is never authority.
Window_Key :: struct {
	scene, owner: u64,
	window: Window_Id,
}

Close_Kind :: enum { Document, Detach }
Close_Request :: struct {
	key: Window_Key,
	serial: u64,
	kind: Close_Kind,
}

Window_Lifetime :: struct {
	key: Window_Key,
	kind: Close_Kind,
	phase: enum { Unbound, Visible, Hidden, Retired },
	serial: u64,
	pending: bool,
}

// Start only on a fresh controller binding. Renderer replacement keeps
// this record. Reopening a detached session requires a new window key.
start_lifetime :: proc "contextless" (key: Window_Key, kind: Close_Kind) -> Window_Lifetime {
	if key.scene == 0 || key.owner == 0 || key.window == 0 { return {} }
	return {key=key, kind=kind, phase=.Visible}
}

// Only a fresh request should be sent. A duplicate can raise the existing
// prompt. A missing reply stays pending until the owner is reconciled.
request_close :: proc "contextless" (w: ^Window_Lifetime) -> (request: Close_Request, send: bool) {
	if w.phase != .Visible && w.phase != .Hidden { return {}, false }
	if w.pending { return {w.key,w.serial,w.kind}, false }
	if w.serial == max(u64) { return {}, false }
	w.serial += 1
	w.pending = true
	return {w.key,w.serial,w.kind}, true
}

can_submit :: proc "contextless" (w: ^Window_Lifetime, key: Window_Key) -> bool {
	return w.key == key && w.phase == .Visible
}

// Diagnostic bindings for one lifetime. Keep these local.
// Input and presentation retain their own state and retirement rules.
Window_Bindings :: struct {
	key: Window_Key,
	pointer: Pointer_Boundary,
	inbox: Event_Inbox,
	geometry: Window_Geometry,
	frame: Copy_Frame,
}

// Revoke input and pending activation before removing the target. Leave
// outstanding reads and already submitted pixels for separate retirement.
suspend_window :: proc "contextless" (w: ^Window_Lifetime, b: ^Window_Bindings) -> bool {
	if !can_submit(w,b.key) { return false }
	interrupt_pointer(&b.pointer, &b.inbox, .Unmap)
	cancel_activation(&b.frame)
	if b.frame.phase == .Writing { cancel_frame(&b.frame, b.frame.sequence) }
	cancel_geometry(&b.geometry)
	w.phase = .Hidden
	return true
}

// A confirmed restore re-enables visible work. It never restores a focus
// route, held gesture or capture. Selection needs fresh authorization.
restore_window :: proc "contextless" (w: ^Window_Lifetime, key: Window_Key) -> bool {
	if w.key != key || w.phase != .Hidden { return false }
	w.phase = .Visible
	return true
}

// Also called after confirmed owner loss. A lost renderer, delayed save
// or watchdog timeout alone does not establish that the owner is gone.
retire_window :: proc "contextless" (w: ^Window_Lifetime, b: ^Window_Bindings) -> bool {
	if w.key != b.key { return false }
	if w.phase != .Hidden && !suspend_window(w,b) { return false }
	w.phase, w.pending = .Retired, false
	return true
}

Close_Result :: enum { Keep, Accepted, Detached }

// The caller authenticates the replying endpoint independently of the
// echoed request. A detachable session must commit its own detachment.
resolve_close :: proc "contextless" (w: ^Window_Lifetime, b: ^Window_Bindings, sender: u64,
                                    request: Close_Request, result: Close_Result) -> bool {
	if !w.pending || sender != w.key.owner || b.key != w.key ||
	   request != (Close_Request{w.key,w.serial,w.kind}) { return false }
	if result == .Keep {
		w.pending = false
		return true
	}
	expected := Close_Result.Detached if w.kind == .Detach else Close_Result.Accepted
	if result != expected { return false }
	return retire_window(w,b)
}
