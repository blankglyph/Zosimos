package compositor

// Internal policy for one primary button and one reader. Only the trusted
// adapter may attest to an uninterrupted grab. No host coordinates cross
// this boundary. Neither shipping frontend supplies such an attestation yet.
Pointer_Binding :: struct {
	route: Pointer_Route,
	mapping: u64,
}

Drag_Continuity :: struct {
	binding: Pointer_Binding,
	press: u64,
}

Pointer_Boundary :: struct {
	phase: enum { Suspended, Inside, Outside_Drag, Captured },
	binding: Pointer_Binding,
	button: Primary_Button,
	relative: bool, // Separate aiming configuration. Never armed by entry alone.
	press: u64, // Monotonic press serial within the binding. Zero on entry.
}

Pointer_Loss :: enum { Leave, Grab, Mapping, Focus, Unmap, Disconnect, Service }

// Revoke before frontend cleanup. A physical button-up used for cleanup
// must never reach a client as a successful release. Keyboard loss also
// stops pointer streams independent of modifiers when the host is gone.
interrupt_pointer :: proc "contextless" (p: ^Pointer_Boundary, box: ^Event_Inbox, loss: Pointer_Loss) {
	cancel_events(box, .Pointer)
	switch loss {
	case .Focus, .Unmap, .Disconnect, .Service: cancel_events(box, .Keys)
	case .Leave, .Grab, .Mapping:
	}
	p^ = {}
}

// Call only after independent confirmation of the visible mapping, current
// permission and fresh button state. Host focus alone cannot select a window.
// A button already down on arrival is suppressed until its real release.
arm_pointer :: proc "contextless" (p: ^Pointer_Boundary, box: ^Event_Inbox, binding: Pointer_Binding,
                                   held, uses_keys: bool, relative := false) -> bool {
	if p.phase != .Suspended || binding.mapping == 0 || binding.route.window == 0 { return false }
	if !bind_events(box, .Pointer, binding.route.generation, uses_keys, binding.mapping) { return false }
	p^ = {phase=.Inside, binding=binding, button={down=held}, relative=relative}
	return true
}

pointer_live :: proc "contextless" (p: ^Pointer_Boundary, box: ^Event_Inbox, binding: Pointer_Binding) -> bool {
	if p.phase == .Suspended || p.binding != binding { return false }
	q := &box.queues[.Pointer]
	if q.active && q.generation == binding.route.generation && box.mapping == binding.mapping { return true }
	// Overflow or an independent revocation already ended this binding.
	p^ = {}
	return false
}

// Only for confirmed content reflow with the same coordinate system,
// owner and live grant. Viewport loss still goes through interrupt_pointer.
// A repaint has no new layout. Captured aim bypasses content layout.
confirm_reflow :: proc "contextless" (p: ^Pointer_Boundary, box: ^Event_Inbox,
                                     binding: Pointer_Binding, layout: u64) -> bool {
	if !pointer_live(p, box, binding) || p.phase != .Inside || p.relative ||
	   layout <= binding.mapping { return false }
	p.binding.mapping, box.mapping = layout, layout
	box.have_point, box.direction = false, {}
	return true
}

// Capture requires a separate, already authorized user action on focused
// content. Consume that entire action. Later relative presses ignore hover.
boundary_press :: proc "contextless" (p: ^Pointer_Boundary, box: ^Event_Inbox, binding: Pointer_Binding,
                                      serial: u64, hit: Pointer_Hit, focused: Window_Id,
                                      acquire_capture := false) -> Press_Action {
	if !pointer_live(p, box, binding) || p.phase == .Outside_Drag ||
	   p.button.down || serial <= p.press { return .Ignore }
	p.press = serial
	if p.phase == .Inside && hit.window == binding.route.window && !hit.frame && hit.mapping != binding.mapping {
		p.button.down = true
		return .Ignore
	}
	if acquire_capture {
		p.button.down = true
		if p.relative && p.phase == .Inside && focused == binding.route.window && hit.window == focused && !hit.frame {
			p.phase = .Captured
		}
		return .Ignore
	}
	if p.phase == .Captured {
		if focused != binding.route.window {
			interrupt_pointer(p, box, .Grab)
			return .Ignore
		}
		p.button = {down=true, delivered=binding.route}
		return .Deliver
	}
	if p.relative && focused == binding.route.window && hit.window == focused && !hit.frame {
		// A returning game cannot receive fire through the desktop path.
		p.button.down = true
		return .Ignore
	}
	return primary_press(&p.button, hit, focused, binding.route)
}

relative_motion_allowed :: proc "contextless" (p: ^Pointer_Boundary, box: ^Event_Inbox,
                                               binding: Pointer_Binding, focused: Window_Id) -> bool {
	if !pointer_live(p, box, binding) || p.phase != .Captured { return false }
	if focused == binding.route.window { return true }
	interrupt_pointer(p, box, .Grab)
	return false
}

// Use the same check on exit and re-entry. An empty proof is the default.
// Outside, no new presses, hover targets or host positions are admitted.
cross_viewport :: proc "contextless" (p: ^Pointer_Boundary, box: ^Event_Inbox, entering: bool,
                                      proof := Drag_Continuity{}) -> bool {
	expected := p.phase == .Outside_Drag if entering else p.phase == .Inside
	if !expected || !box.held || !box.crossed || !p.button.down || p.button.delivered != p.binding.route ||
	   proof.press == 0 || proof.press != p.press || !pointer_live(p, box, proof.binding) {
		interrupt_pointer(p, box, .Leave)
		return false
	}
	p.phase = .Inside if entering else .Outside_Drag
	return true
}

// Ordinary held movement is expressed only in guest window coordinates.
// Outside the viewport, retain ownership without forwarding host positions.
boundary_motion :: proc "contextless" (p: ^Pointer_Boundary, box: ^Event_Inbox, binding: Pointer_Binding,
                                       confirmed, pending: ^Pointer_Scene, pixel: Point) -> ([2]i64, bool) {
	if !pointer_live(p, box, binding) || p.phase != .Inside || p.button.delivered != binding.route {
		return {}, false
	}
	point, valid := held_point(&p.button, binding.route, confirmed, pending, pixel, binding.mapping)
	if !valid { interrupt_pointer(p, box, .Mapping) }
	return point, valid
}

boundary_release :: proc "contextless" (p: ^Pointer_Boundary, box: ^Event_Inbox,
                                        binding: Pointer_Binding, serial: u64,
                                        confirmed, pending: ^Pointer_Scene) -> bool {
	if !pointer_live(p, box, binding) || serial != p.press { return false }
	if p.phase == .Outside_Drag {
		interrupt_pointer(p, box, .Leave)
		return false
	}
	if p.phase == .Inside && p.button.delivered == binding.route {
		_, valid := held_mapping(confirmed, pending, binding.route.window, binding.mapping)
		if !valid {
			interrupt_pointer(p, box, .Mapping)
			return false
		}
	}
	return primary_release(&p.button, binding.route)
}
