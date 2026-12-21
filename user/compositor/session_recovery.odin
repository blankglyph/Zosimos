#+build freestanding
package compositor

import "os:abi"
import rt "os:native"
import "os:protocol"

// A view may still have an uncollected exit. Revoke it immediately and
// keep its wait separate. Never spend a view retry on a missing owner.
forget_session :: proc "contextless" (w: ^Grid_Window, i: int) {
	if w.state == .Lost { return }
	retire_view(w, i)
	for h in ([3]int{w.session, w.snapshot, w.paint}) {
		if h > 0 { rt.close(h) }
	}
	w^ = Grid_Window{state=.Lost, completion=w.completion}
}

session_losses :: proc "contextless" (d: ^Grid_Desktop, extent: protocol.Extent) {
	for &w, i in d.windows {
		if d.sessions[i] == 0 || w.state == .Lost { continue }
		visible := placed(w.state)
		if !visible || d.selected == i { clear_selection(d) }
		forget_session(&w, i)
		if visible { show_failure(d, i) }
		else { place_windows(d, extent) }
	}
}

arm_sessions :: proc "contextless" (d: ^Grid_Desktop, actions: int) {
	mask: u8
	for w, i in d.windows {
		if w.state == .Lost && w.completion == 0 && d.sessions[i] != 0 { mask |= 1<<uint(i) }
	}
	if mask == d.armed { return }
	packet := [2]u8{protocol.SESSION_VERSION, mask}
	rc := rt.request(actions, protocol.INPUT_ACTION, string(packet[:]))
	if rc == 0 { d.armed = mask }
	else { require(rc == abi.CLOSED) }
}

fresh_session :: proc "contextless" (d: ^Grid_Desktop, actions, i: int) {
	w := &d.windows[i]
	if w.state != .Lost || w.completion != 0 || d.armed & (1<<uint(i)) == 0 { return }
	clear_selection(d)
	attempt := d.sessions[i]
	d.sessions[i] = 0
	arm_sessions(d, actions)
	if d.armed & (1<<uint(i)) != 0 { read_shells(d); return }
	renew := rt.handle("renew")
	grants: [2]int
	for &h, part in grants {
		p := protocol.Session_Request{protocol.SESSION_VERSION, u8(i), u8(part), attempt}
		packet := transmute([size_of(p)]u8)p
		h = rt.request(renew, protocol.SESSION_RENEW, string(packet[:]))
		if h <= 0 {
			if grants[0] > 0 { rt.close(grants[0]) }
			// Construction failed or the new owner already exited.
			// Only a newly published offer permits another attempt.
			read_shells(d)
			return
		}
	}
	w^ = Grid_Window{session=grants[0], snapshot=grants[1], state=.Open}
	d.selected = i
	bind_view(d, i)
}
