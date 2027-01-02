package protocol

import "os:abi"

// Paired terminal roles only. The regular view still has just SCREEN_READ
// and PAINT. Size offers require a separate grant from the supervisor.
GRID_SIZE :: 0x534721
GRID_SNAPSHOT :: "grid-v1"
GRID_DEFAULT :: Extent{WINDOW_WIDTH,WINDOW_HEIGHT}
GRID_MIN :: Extent{652,316}
GRID_MAX :: Extent{1152,768}
GRID_CAPACITY :: 1024*768
LARGE_VIEW_PAGES :: (GRID_CAPACITY*size_of(RGB)+abi.PAGE-1)/abi.PAGE
LARGE_SCENE_PAGES :: (SCENE_PIXELS*size_of(RGB)+abi.PAGE-1)/abi.PAGE

grid_fits :: proc "contextless" (size: Extent) -> bool {
	return size[0] >= GRID_MIN[0] && size[1] >= GRID_MIN[1] &&
	       size[0] <= GRID_MAX[0] && size[1] <= GRID_MAX[1] &&
	       size[0]*size[1] <= GRID_CAPACITY
}

Grid_Operation :: enum u64 { Bind=1, Offer, Check, Apply, Cancel }
Grid_Size :: struct {
	op: Grid_Operation,
	serial, snapshot: u64,
	extent: Extent,
}

Grid_Frame :: struct {
	size: Grid_Size,
	body: Bulk_Frame,
}
#assert(size_of(Grid_Frame) <= len(abi.Payload))

// An input job lends only complete retained snapshots. Reserve a small
// strip at the end for solid caret and outline layers, task buttons and
// the optional keyboard guide. Charged only on large-grid admission.
// Pack the caret, longest outline and Start before the strip. The smaller
// prefix leaves room for the full application frame in the same page budget.
SCENE_AUX :: 2560
TASK_SLOT :: GRID_WINDOWS*GRID_CAPACITY+SCENE_AUX
SCENE_PIXELS :: GRID_WINDOWS*GRID_CAPACITY+4096+49152
RENDER_ROLE :: 0x534722
RENDER_LIFETIME :: 0x534723
STAGE_PIXELS :: 0x534724
FINAL_PIXELS :: 1920*1080
FINAL_PAGES :: (FINAL_PIXELS*size_of(RGB)+abi.PAGE-1)/abi.PAGE

// No layer or client identity crosses the display boundary. Only the
// controller has PRESENT. The worker can fill the armed hidden image once.
Final_Action :: enum u64 { Arm=0x46524101, Switch }
Final_Image :: struct {
	action: Final_Action,
	id: Frame_Id,
	cursor: Cursor_Update,
}
#assert(size_of(Final_Image) != size_of(Output_Batch) && size_of(Final_Image) != size_of(Bulk_Output))
#assert((size_of(Final_Image)-size_of(Rect))%size_of(RGB) != 0)

// The payload describes a complete frame, with a conservative changed
// span against the preceding output of the same isolated worker.
Staged_Pixels :: struct {
	id, base: Frame_Id,
	damage: Rect,
}
