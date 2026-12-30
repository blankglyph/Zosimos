package compositor

import "os:protocol"
import term "os:terminal"

Start_Mode :: enum u8 { Disabled, Closed, Open, Checking, Notice }
START_SIDE :: 32
START_INSET :: (TASK_BAR_HEIGHT-START_SIDE)/2
// The button shares the solid-pixel reservation with the caret and
// resize outline. The popup reuses the guide while the menu is open.
START_OFFSET :: protocol.SCENE_AUX-START_SIDE*START_SIDE
#assert(START_OFFSET >= 36+protocol.GRID_MAX[0])

start_button :: proc "contextless" (extent: protocol.Extent) -> protocol.Rect {
	if extent[0] < START_INSET+START_SIDE || extent[1] < TASK_BAR_HEIGHT { return {} }
	return {START_INSET,extent[1]-TASK_BAR_HEIGHT+START_INSET,START_SIDE,START_SIDE}
}

start_popup :: proc "contextless" (extent: protocol.Extent, mode: Start_Mode) -> protocol.Rect {
	if mode == .Disabled || mode == .Closed { return {} }
	width,height := u32(16*term.CELL_W),u32(48)
	if mode != .Open { width,height = 26*term.CELL_W,2*term.CELL_H }
	if extent[0] < width+START_INSET || extent[1] < height+TASK_BAR_HEIGHT+4 { return {} }
	return {START_INSET,extent[1]-TASK_BAR_HEIGHT-height-4,width,height}
}

// Consume the first outside press. Do not interpret an early press on the
// future location of the action as a click on either the menu or a client.
start_hit :: proc "contextless" (menu: Window_Menu, extent: protocol.Extent, pixel: Point, time: u64) -> Window_Command {
	if menu.start == .Disabled { return .None }
	// Keep the screen corner reachable through the left and bottom rim.
	area := start_button(extent)
	if area != {} { area = {0,area.y,area.x+area.width,extent[1]-area.y} }
	if menu.start == .Closed && !point_in(pixel,area) {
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
