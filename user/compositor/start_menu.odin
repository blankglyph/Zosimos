package compositor

import "os:protocol"
import term "os:terminal"

Start_Mode :: enum u8 { Disabled, Closed, Open, Checking, Notice }
START_WIDTH :: 4*term.CELL_W
// The button shares the solid-pixel reservation with the caret and
// resize outline. The popup reuses the guide while the menu is open.
START_OFFSET :: 4096-START_WIDTH*term.CELL_H
#assert(START_OFFSET >= 36+protocol.GRID_MAX[0])

start_button :: proc "contextless" (extent: protocol.Extent) -> protocol.Rect {
	if extent[0] < START_WIDTH || extent[1] < term.CELL_H { return {} }
	return {0,extent[1]-term.CELL_H,START_WIDTH,term.CELL_H}
}

start_popup :: proc "contextless" (extent: protocol.Extent, mode: Start_Mode) -> protocol.Rect {
	if mode == .Disabled || mode == .Closed { return {} }
	width,height := u32(16*term.CELL_W),u32(48)
	if mode != .Open { width,height = 26*term.CELL_W,2*term.CELL_H }
	if extent[0] < width+4 || extent[1] < height+term.CELL_H+4 { return {} }
	return {4,extent[1]-term.CELL_H-height-4,width,height}
}

// Consume the first outside press. Do not interpret an early press on the
// future location of the action as a click on either the menu or a client.
start_hit :: proc "contextless" (menu: Window_Menu, extent: protocol.Extent, pixel: Point, time: u64) -> Window_Command {
	if menu.start == .Disabled { return .None }
	if menu.start == .Closed && !point_in(pixel,start_button(extent)) {
		if menu.start_pending && point_in(pixel,start_popup(extent,.Open)) { return .Block }
		return .None
	}
	if menu.changing || menu.start_pending || time <= menu.start_at { return .Block }
	if menu.start == .Closed { return .Start }
	if menu.start == .Open && point_in(pixel,start_popup(extent,.Open)) { return .Shut_Down }
	return .Dismiss_Start
}

shutdown_notice :: proc "contextless" (reason: protocol.Shutdown_Error) -> (string,string) {
	switch reason {
	case .Busy:        return "A command is running", "Finish it and try again."
	case .Draft:       return "Unsaved draft", "Save or discard it first."
	case .Application: return "An app is open", "Close it and try again."
	case .Storage:     return "Storage check failed", "Check disks and retry."
	case .Temporary:   return "Temporary files at risk", "Run shutdown in a shell."
	case .Capacity:    return "Not enough resources", "Free space and retry."
	case .Timeout:     return "Storage timed out", "Check disks and retry."
	case .Failed:      return "Could not shut down", "Try again in a terminal."
	}
	return "Could not shut down", "Try again in a terminal."
}
