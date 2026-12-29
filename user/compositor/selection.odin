package compositor

import "os:abi"
import "os:protocol"

// Private to a live scene. SOURCE authorizes selection for the current
// layout. A name alone confers no rights, even if its value is known.
Window_Id :: distinct u64
Window_Names :: struct($N: int) {
	last: Window_Id,
	ids: [N]Window_Id,
}
Grid_Windows :: Window_Names(FLOATING_LIMIT)

// The first binding creates the name. Repainting, moving and replacing a
// view preserve it. Detach, owner loss and takeover retire it.
bind_window :: proc "contextless" (windows: ^Grid_Windows, slot: int) -> Window_Id {
	if windows.ids[slot] == 0 {
		if windows.last == max(Window_Id) { return 0 }
		windows.last += 1
		windows.ids[slot] = windows.last
	}
	return windows.ids[slot]
}

Point :: [2]u32
SELECTION_VERSION :: 1
Selection :: struct #packed {
	version: u8,
	kind: enum u8 { Clear, Window, Point, Transfer },
	window: Window_Id,
	point: Point,
}

// Validate before disturbing either a current route or a pending frame.
// Only explicit Clear returns zero. A miss never cancels keyboard focus.
selection_target :: proc "contextless" (m: ^abi.Message, windows: ^Grid_Windows, surfaces: []Surface, deliberate: ^bool = nil) -> int {
	request: Selection
	if m.length != size_of(request) { return abi.INVALID }
	copy((cast(^[size_of(request)]u8)&request)[:], m.bytes[:m.length])
	if request.version != SELECTION_VERSION { return abi.INVALID }
	#partial switch request.kind {
	case .Clear:
		if request.window == 0 && request.point == {} { return 0 }
	case .Point:
		if request.window != 0 { return abi.INVALID }
		target := hit_test(surfaces, request.point[0], request.point[1])
		return target if target != 0 else abi.NOT_FOUND
	case .Window, .Transfer:
		if deliberate != nil { deliberate^ = request.kind == .Window }
		if request.point != {} || request.window == 0 { return abi.INVALID }
		for id, i in windows.ids {
			if id == request.window && i < len(surfaces) && surfaces[i].visible { return i+1 }
		}
		return abi.NOT_FOUND
	}
	return abi.INVALID
}
