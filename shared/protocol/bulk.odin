package protocol

import "os:abi"

// Packed RGB. Only the bounded damage list and metadata travel by value.
// A view offers one image. The scene retains one front per slot in its
// own object. The display is already authorized to see the whole output.
WINDOW_PIXELS :: WINDOW_WIDTH*WINDOW_HEIGHT
VIEW_PAGES :: (WINDOW_PIXELS*size_of(RGB)+abi.PAGE-1)/abi.PAGE
FRONT_PAGES :: (GRID_WINDOWS*WINDOW_PIXELS*size_of(RGB)+abi.PAGE-1)/abi.PAGE
// Version 3 carries the active shell route at snapshot start. Zero
// means the frame cannot confirm an interactive prompt.
BULK_VERSION :: 3
Regions :: struct {
	rects: [16]Rect,
	count: int,
}
Bulk_Frame :: struct {
	version: u32,
	column, row: u16,
	base, selection, prompt_route: u64,
	damage: Regions,
}
Bulk_Output :: struct {
	version, slot: u32,
	area: Rect,
	damage: Regions,
}
#assert(size_of(Bulk_Frame) <= len(abi.Payload) && size_of(Bulk_Output) <= len(abi.Payload))
// A valid tile has 16 + 3*n bytes.
#assert((size_of(Bulk_Output)-size_of(Rect))%size_of(RGB) != 0)

// Slot and image offsets are implicit. Local coordinates fit within a
// window. Keep both windows in one IPC payload, including trusted cues.
OUTPUT_VERSION :: 5
// The fixed grid has a single output. A zero update keeps its current
// cursor. No client-supplied image or address crosses this boundary.
Cursor_Update :: struct {
	shape: u64,
	pixel: [2]u32,
}
CURSOR_HIDE :: 1
CURSOR_ARROW :: 2
CURSOR_TEXT :: 3
CURSOR_EW :: 4
CURSOR_NS :: 5
CURSOR_NW_SE :: 6
CURSOR_NE_SW :: 7
Output_Window :: struct {
	area, caret: Rect,
	count, header: u32,
	body: [len(Regions{}.rects)][4]u16,
}
Output_Batch :: struct {
	version: u64,
	windows: [GRID_WINDOWS]Output_Window,
	cursor: Cursor_Update,
}
#assert(WINDOW_WIDTH <= max(u16) && WINDOW_HEIGHT <= max(u16))
#assert(size_of(Output_Batch) <= len(abi.Payload) && size_of(Output_Batch) != size_of(Bulk_Output))
#assert((size_of(Output_Batch)-size_of(Rect))%size_of(RGB) != 0)

valid_regions :: proc "contextless" (damage: ^Regions, full: bool) -> bool {
	if damage.count < 0 || damage.count > len(damage.rects) { return false }
	if full { return damage.count == 1 && damage.rects[0] == {0,0,WINDOW_WIDTH,WINDOW_HEIGHT} }
	for r in damage.rects[:damage.count] {
		if r.width == 0 || r.height == 0 || r.x >= WINDOW_WIDTH || r.y >= WINDOW_HEIGHT ||
		   r.width > WINDOW_WIDTH-r.x || r.height > WINDOW_HEIGHT-r.y { return false }
	}
	return true
}
