package display

import "base:intrinsics"
import "os:abi"
import "os:protocol"
import term "os:terminal"

// A last-resort notice cannot rely on a live compositor, supervisor or
// font service. Restrict text to fixed strings that fit the smallest grid.
stopped_notice :: proc "contextless" (screen: ^Scanout, reason: u8, action := protocol.Recovery_Action.Offer) -> bool {
	title: string
	detail := "Press and release F12 to retry the desktop."
	if action == .Freeze { detail = "Stopping desktop services..." }
	if action == .Resume { detail = "Restoring the desktop..." }
	switch reason {
	case u8(protocol.Stopped.Input):   title = "Keyboard service stopped"
	case u8(protocol.Stopped.Scene):   title = "Compositor stopped"
	case u8(protocol.Stopped.Desktop): title = "Desktop supervisor stopped"
	case u8(protocol.Stopped.Keyboard):
		title, detail = "Keyboard driver stopped", "Input is disabled for this boot."
	case: return false
	}
	d := screen.layout
	if d.width < protocol.WINDOW_WIDTH || d.height < protocol.WINDOW_HEIGHT ||
	   !valid_layout(d, len(screen.pixels)) { return false }
	background := protocol.RGB{14,21,32}
	base := pixel(d.format, background)
	for y in 0..<int(d.height) {
		row := y*int(d.stride)
		for &p in screen.pixels[row:row+int(d.width)] { intrinsics.volatile_store(&p, base) }
	}
	lines := [?]string{title, detail,
	                  "Resetting the VM can lose unsaved changes."}
	font := transmute([]u8)term.FONT
	for line, i in lines {
		x := (int(d.width)-len(line)*term.CELL_W)/2
		y := (int(d.height)-term.CELL_H)/2+(i-1)*48
		for j in 0..<len(line) {
			start := int(line[j]-' ')*term.CELL_W*term.CELL_H
			for alpha, k in font[start:start+term.CELL_W*term.CELL_H] {
				color := background
				for &value in color { value += u8((234-int(value))*int(alpha)/255) }
				at := (y+k/term.CELL_W)*int(d.stride)+x+j*term.CELL_W+k%term.CELL_W
				intrinsics.volatile_store(&screen.pixels[at], pixel(d.format, color))
			}
		}
	}
	return true
}

Display_Gate :: struct {
	reason: protocol.Stopped,
	offered: bool,
}

advance_display :: proc "contextless" (gate: ^Display_Gate, p: protocol.Recovery_Packet) -> bool {
	if gate.reason == .Keyboard { return false }
	switch p.action {
	case .Freeze, .Disable:
		if gate.reason != .None && p.action != .Disable { return false }
		gate^ = {reason=p.reason}
	case .Offer:
		if gate.reason != p.reason || gate.offered { return false }
		gate.offered = true
	case .Resume:
		if gate.reason != p.reason || !gate.offered { return false }
		gate^ = {}
	case .Retry, .Park: return false
	}
	return true
}
