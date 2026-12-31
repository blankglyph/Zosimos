package protocol

import "os:abi"

// Window v1. Fixed little-endian packets. One full top-down sRGB image,
// byte offsets relative to this writer. No control, device or peer data.
Window_Action :: enum u8 { Next, Submit, Stay, Close, Preview, Decline, Resume, Next_Input, Choose_Open, Choose_Save_As, Choose_Result, Choose_Cancel, Choose_Name, Choose_Clear }
Window_Call :: struct #packed {
	version: u8,
	action: Window_Action,
	instance, epoch, sequence: u64,
}
Window_Submit :: struct #packed {
	call: Window_Call,
	proposal: u64,
	size: Extent,
	offset, stride, limit: u64,
	format, scale: u8,
	flags: u16,
}
RGB24_SRGB :: 1
Window_Event :: struct #packed {
	version: u8,
	instance, epoch, proposal: u64,
	size: Extent,
	// A release is returned by collecting Submit. A nonzero settled
	// sequence may have been withdrawn before display confirmation.
	settled, presented, close, document: u64,
	active, interrupted, count, click: u8,
	click_at: u8, // Number of keys preceding the single confirmed click.
	keys: [64]u8,
	point: [2]u32,
}
#assert(size_of(Window_Submit) <= len(abi.Payload) && size_of(Window_Event) <= len(abi.Payload))
#assert(size_of(Window_Call) == 26 && size_of(Window_Submit) == 70)

window_call :: proc "contextless" (action: Window_Action, event: ^Window_Event, sequence: u64) -> Window_Call {
	return {WINDOW_VERSION,action,event.instance,event.epoch,sequence}
}

// Optional first read on a window-v1 stream. The same action is used for
// all later reads on that stream. Neither the package nor its grants change.
INPUT_DETAIL_VERSION :: 1
KEY_SHIFT :: 1
KEY_CONTROL :: 2
KEY_PAGE_UP :: 0x80
KEY_PAGE_DOWN :: 0x81
Window_Motion :: enum u8 { Down, Drag, Up, Wheel }
Window_Point :: struct #packed {
	view, time_ns: u64, // Confirmed submission at receipt, or 0 if uncertain.
	position: [2]u16, // Content pixels, clipped during capture.
	after, modifiers: u8,
	kind: Window_Motion,
	outside: u8, // X low/high = 1/2, Y low/high = 4/8.
	wheel: i32,
}
Window_Input :: struct #packed {
	version, count, cancelled: u8,
	key_view: u64, // 0 if a single displayed layout cannot be established.
	modifiers: [64]u8,
	points: [10]Window_Point,
}
Window_Batch :: struct #packed { event: Window_Event, input: Window_Input }
#assert(size_of(Window_Event) == 142 && size_of(Window_Point) == 28)
#assert(size_of(Window_Batch) == 497 && size_of(Window_Batch) <= len(abi.Payload))

valid_window_input :: proc "contextless" (e: ^Window_Event, d: ^Window_Input) -> bool {
	if d.version != INPUT_DETAIL_VERSION || d.count > len(d.points) || d.cancelled > 1 ||
	   e.click != 0 || e.point != {} || e.count > len(d.modifiers) || d.key_view > e.presented ||
	   (d.cancelled != 0 || e.active == 0 || e.interrupted != 0) && d.count != 0 { return false }
	for flags in d.modifiers[:e.count] { if flags > (KEY_SHIFT|KEY_CONTROL) { return false } }
	after: u8
	time: u64
	for p in d.points[:d.count] {
		if p.after < after || p.after > e.count || p.time_ns == 0 || p.time_ns < time || p.view > e.presented ||
		   p.modifiers > (KEY_SHIFT|KEY_CONTROL) || p.kind > .Wheel || (p.kind == .Wheel) != (p.wheel != 0) ||
		   (p.kind == .Down || p.kind == .Wheel) && (p.outside != 0 || p.view == 0) ||
		   p.outside > 15 || p.outside & 3 == 3 || p.outside & 12 == 12 { return false }
		for value,axis in p.position {
			edge := (p.outside >> uint(2*axis)) & 3
			if u32(value) >= e.size[axis] || edge == 1 && value != 0 || edge == 2 && u32(value)+1 != e.size[axis] { return false }
		}
		after,time = p.after,p.time_ns
	}
	return true
}

// For a client retaining one hit map. A matching view never substitutes
// for checking that the same document, action and control are still live.
matches_window_view :: proc "contextless" (e: ^Window_Event, sampled, retained: u64) -> bool {
	return e.active == 1 && e.interrupted == 0 && sampled != 0 && sampled == retained && sampled == e.presented
}
