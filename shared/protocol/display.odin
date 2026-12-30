package protocol

import "os:abi"

// Private boot-console endpoint. A zero-length request queries the visible
// dimensions. An update carries either one fill color or a packed RGB tile.
// The paired grid can also offer a read-only CPU buffer. A client never
// specifies a device address.
DISPLAY :: "os.boot_display"
PRESENT :: 5
// Version 3 adds bounded output batches to the paired grid.
// The legacy display accepts only an empty extent query.
PRESENT_QUERY :: "\x03\x00" when abi.BULK else "\x01\x00" when abi.GPU_GRID else ""
PRESENT_COMMIT :: "\x03\x01" when abi.BULK else "\x01\x01"
// Only a replacement boot display receives this route to the console.
// Empty payload, one value-reply PRESENT offer. Reply before querying it.
DISPLAY_SETUP :: "os.display_setup"
DISPLAY_READY :: 6
// Every desktop window uses this trusted surround, independent of its content.
FRAME_EDGE :: 8
TITLE_HEIGHT :: 40
FRAME_WIDTH :: 2*FRAME_EDGE
FRAME_HEIGHT :: TITLE_HEIGHT+FRAME_EDGE
// Each 30-pixel square has two pixels of hit padding on either side.
TITLE_STEP :: 34
TITLE_CONTROLS :: 3*TITLE_STEP+8
Extent :: [2]u32
Rect :: struct { x, y, width, height: u32 }
RGB :: [3]u8
MAX_PIXELS :: (len(abi.Payload)-size_of(Rect))/size_of(RGB)
#assert(size_of(Rect) == 16 && size_of(Extent) == 8 && size_of(RGB) == 3)

encode_rect :: proc "contextless" (m: ^abi.Message, r: Rect, colors: []RGB) -> bool {
	if len(colors) < 1 || len(colors) > MAX_PIXELS { return false }
	header := transmute([size_of(Rect)]u8)r
	m^ = abi.Message{op=PRESENT, length=u64(size_of(Rect)+size_of(RGB)*len(colors))}
	copy(m.bytes[:], header[:])
	copy(m.bytes[size_of(Rect):], (cast([^]u8)raw_data(colors))[:size_of(RGB)*len(colors)])
	return true
}

decode_rect :: proc "contextless" (m: ^abi.Message, extent: Extent) -> (Rect, []RGB, bool) {
	if m.op != PRESENT || m.length <= size_of(Rect) || m.length > len(m.bytes) { return {}, nil, false }
	r: Rect
	copy((cast(^[size_of(Rect)]u8)&r)[:], m.bytes[:size_of(Rect)])
	if r.width == 0 || r.height == 0 || r.x >= extent[0] || r.y >= extent[1] ||
	   r.width > extent[0]-r.x || r.height > extent[1]-r.y { return {}, nil, false }
	n := int(m.length)-size_of(Rect)
	if n%size_of(RGB) != 0 { return {}, nil, false }
	count := n/size_of(RGB)
	if count != 1 && u64(count) != u64(r.width)*u64(r.height) { return {}, nil, false }
	return r, (cast([^]RGB)&m.bytes[size_of(Rect)])[:count], true
}

// Only init derives this method on the diagnostic boot display. The
// versioned recovery packet never contains text or client pixels.
DISPLAY_STOPPED :: 0x4449_5350
// Keyboard is final for this boot. Standby can offer a retry only
// after a newly admitted keyboard has parked ordinary delivery.
Stopped :: enum u8 { None, Input, Scene, Desktop, Keyboard, Standby }

// Optional advice in a successful timing-build commit reply, entirely
// in guest monotonic nanoseconds. No change to the completion contract.
Refresh_Hint :: struct {
	observed, next, period, uncertainty, delivery, occupied: int,
}

// Diagnostic commit command. Only the timing builds emit or accept it.
TRACE_COMMIT :: 0x0401
Selection_Trace :: struct {
	command, arrived, cutoff, selected, windows, budget: int,
}
#assert((size_of(Selection_Trace)-size_of(Rect))%size_of(RGB) != 0)
