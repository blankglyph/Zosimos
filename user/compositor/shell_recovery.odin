#+build freestanding
package compositor

import "os:abi"
import rt "os:native"
import "os:protocol"

// The desktop alone can consume init's offer. A scene gets only the
// visibility bits. Neither needs any shell, editor or draft grants.
read_shells :: proc "contextless" (d: ^Grid_Desktop) {
	query := [1]u8{protocol.SHELL_RECOVERY_VERSION}
	require(rt.request(d.recovery, protocol.SHELL_RECOVERY, string(query[:])) == 0)
	m := rt.message()
	offers: protocol.Recovery_Offers
	require(m.length == size_of(offers))
	copy((cast(^[size_of(offers)]u8)&offers)[:], m.bytes[:m.length])
	d.offers, d.sessions = offers.shells, offers.sessions
}

publish_shells :: proc "contextless" (d: ^Grid_Desktop) {
	packet := [3]u8{'s', protocol.SHELL_RECOVERY_VERSION, 0}
	for attempt, i in d.offers {
		if attempt != 0 { packet[2] |= 1<<uint(i) }
	}
	rc := rt.request(d.source, SOURCE, string(packet[:]))
	require(rc == 0 || rc == abi.CLOSED)
}

retry_shell :: proc "contextless" (d: ^Grid_Desktop, i: int) {
	if !d.focused || d.selected != i || d.windows[i].state != .Open || d.offers[i] == 0 { return }
	// Close this keyboard interval before the replacement can start.
	clear_selection(d)
	request := protocol.Shell_Retry{protocol.SHELL_RECOVERY_VERSION, u8(i), d.offers[i]}
	d.offers[i] = 0
	publish_shells(d)
	packet := transmute([size_of(request)]u8)request
	rc := rt.request(d.recovery, protocol.SHELL_RECOVERY, string(packet[:]))
	if rc == abi.DENIED { read_shells(d); publish_shells(d); return }
	require(rc == 0 || rc == abi.CLOSED)
}

// Render outside the client's pixels. Refresh the device generation only
// for an affected, already presented target. A later focus presentation
// arms a background or detached slot through the same apply_focus path.
show_stopped_shells :: proc "contextless" (screen: int, keyboard: ^Keyboard, surfaces: []Surface,
                                          frames: []Copy_Frame, mask: u8) -> int {
	refresh := false
	when abi.OFFLINE_KIT { returning: [WINDOWS]bool }
	for &stopped, i in stopped_shells {
		next := mask & (1<<uint(i)) != 0
		if stopped == next { continue }
		when abi.OFFLINE_KIT { returning[i] = !next }
		stopped = next
		active := keyboard.target == i+1
		draw_indicator(screen, i, &surfaces[i], frames[i].caret, .Focused if active else .Inactive)
		if active { refresh = true }
	}
	// Install both indicators even if a simultaneous input failure means
	// the current selection has to be dropped.
	finish_output(screen)
	when abi.OFFLINE_KIT {
		if floating.factory > 0 { drain_output(screen, keyboard, surfaces, frames) }
		for restored, i in returning {
			if restored { scene_point.confirmed_at[i] = u64(rt.monotonic_ns()) }
		}
	}
	if refresh && apply_focus(keyboard.target) != 0 {
		require(change_focus(keyboard, surfaces, 0))
		clear_indicators(screen, surfaces, frames)
		return abi.CLOSED
	}
	return 0
}
