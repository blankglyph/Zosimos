package protocol

import "os:abi"

// Window v1. Fixed little-endian packets. One full top-down sRGB image,
// byte offsets relative to this writer. No control, device or peer data.
Window_Action :: enum u8 { Next, Submit, Stay, Close, Preview, Decline, Resume }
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
