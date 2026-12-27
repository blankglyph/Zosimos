package compositor

import "os:gesture"
import "os:protocol"
import term "os:terminal"

// One stationary hit region in the paired grid's right margin. Its item
// identity never depends on the position of the moving thumb.
TRACK_LEFT :: protocol.WINDOW_WIDTH-40
TRACK_TOP :: 92
TRACK_BOTTOM :: protocol.WINDOW_HEIGHT-28
TRACK_BUTTON :: 32
TRACK_BEGIN :: TRACK_TOP+TRACK_BUTTON
TRACK_END :: TRACK_BOTTOM-TRACK_BUTTON
TRACK_THUMB :: 24
TRACK_TRAVEL :: TRACK_END-TRACK_BEGIN-TRACK_THUMB
TRACK_SETTINGS :: gesture.Settings{drag_distance=4,double_distance=6,double_ns=400_000_000}

local_pixel :: proc "contextless" (pixel, origin: Point) -> gesture.Point {
	return {i64(pixel[0])-i64(origin[0]),i64(pixel[1])-i64(origin[1])}
}

track_item :: proc "contextless" (p: gesture.Point, extent := protocol.GRID_DEFAULT) -> u64 {
	size := protocol.GRID_DEFAULT if extent == {} else extent
	left,bottom := i64(size[0])-40,i64(size[1])-28
	if p[0] < left || p[0] >= left+32 || p[1] < TRACK_TOP || p[1] >= bottom { return 0 }
	if p[1] < TRACK_BEGIN { return 1 }
	if p[1] >= bottom-TRACK_BUTTON { return 2 }
	return 3
}

draw_track :: proc "contextless" (s: ^Surface, d: ^Damage, state: term.Scroll_Position) {
	// Repaint from the background every time. A disappearing control
	// must erase the old thumb as well as the arrows.
	width,bottom := int(s.area.width),int(s.area.height)-28
	travel := bottom-TRACK_BUTTON-TRACK_BEGIN-TRACK_THUMB
	rect := protocol.Rect{u32(width-40),TRACK_TOP,32,u32(bottom-TRACK_TOP)}
	back := protocol.RGB{14,21,32}
	track := protocol.RGB{35,49,67}
	ink := protocol.RGB{183,203,220}
	thumb := protocol.RGB{111,149,176}
	top := TRACK_BEGIN
	if state.count > 0 { top += (int(state.count-state.back)*travel+int(state.count)/2)/int(state.count) }
	for y in TRACK_TOP..<bottom {
		for x in 0..<32 {
			color := back
			if state.count > 0 {
				dx := abs(x-16)
				if dx <= 2 { color = track }
				if y < TRACK_BEGIN || y >= bottom-TRACK_BUTTON {
					dy := y-TRACK_TOP if y < TRACK_BEGIN else bottom-1-y
					color = back
					if dx <= 6 && dy >= 12+dx && dy < 15+dx { color = ink }
				} else if y >= top && y < top+TRACK_THUMB && dx <= 6 {
					color = thumb
				}
			}
			s.pixels[y*width+width-40+x] = color
		}
	}
	record_damage(d,s.area,rect)
}

Track_Gesture :: struct {
	button: gesture.Recognizer,
	start: int,
}

// A wheel step, keyboard page or return to live supersedes the local
// press even at a limit. The input service still owns the release.
navigate_history :: proc "contextless" (t: ^Track_Gesture, doc: ^term.Text_Buffer, delta: int) -> bool {
	t^ = {}
	return term.scroll_rows(doc,delta)
}

track_event :: proc "contextless" (t: ^Track_Gesture, doc: ^term.Text_Buffer, e: Reader_Event, extent := protocol.GRID_DEFAULT) -> bool {
	size := protocol.GRID_DEFAULT if extent == {} else extent
	travel := int(size[1])-28-TRACK_BUTTON-TRACK_BEGIN-TRACK_THUMB
	state := term.scroll_position(doc)
	if state.count == 0 {
		t^ = {}
		return false
	}
	_ = gesture.reconcile(&t.button,e.generation,TRACK_SETTINGS)
	point := gesture.Point{e.x,e.y}
	ev := gesture.Event{generation=e.generation,time_ns=e.time_ns,button=e.code,point=point,item=track_item(point,size)}
	switch e.kind {
	case READER_NEW_PRESS:
		t.button.previous = {}
		ev.kind = .Press
	case u16(Event_Kind.Button_Down): ev.kind = .Press
	case u16(Event_Kind.Button_Up): ev.kind = .Release
	case u16(Event_Kind.Absolute): ev.kind = .Move
	case: return false
	}
	result := gesture.consume(&t.button,ev)
	delta := 0
	#partial switch result {
	case .Press:
		t.start = int(state.back)
	case .Click,.Double_Click:
		step := int(state.count) if result == .Double_Click else 1
		switch ev.item {
		case 1: delta = step
		case 2: delta = -step
		case 3:
			at := clamp(int(e.y)-TRACK_BEGIN-TRACK_THUMB/2,0,travel)
			delta = (int(state.count)*(travel-at)+travel/2)/travel-int(state.back)
		}
	case .Drag_Start,.Drag:
		// A vertical drag has immediate, reversible effects. Releasing
		// outside ends the hold without interpreting a second action.
		dy := clamp(int(t.button.held.point[1]-e.y),-travel,travel)
		delta = t.start+(dy*int(state.count))/travel-int(state.back)
	}
	return delta != 0 && term.scroll_rows(doc,delta)
}
