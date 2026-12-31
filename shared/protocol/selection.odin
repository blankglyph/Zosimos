package protocol

// Optional selection v1. New window calls have distinct action numbers.
// A ticket is unique for this window and scene and never comes from a draw.
SELECTION_API :: 1
Selection_Kind :: enum u8 { None, Open, Save_As }
Selection_State :: enum u8 { Idle, Requested, Picking, Ready, Failed }
Selection_Result :: struct #packed {
	version: u8,
	kind: Selection_Kind,
	state: Selection_State,
	ticket: u64,
	status: i32,
	file: Window_File,
	length: u8,
	name: [255]u8,
}
#assert(size_of(Selection_Result) == 321)

// Internal trusted routes. Only init can launch the service bound to a
// build and mode. Only the controller receives the return channel.
PICKER_LIFE :: 0x5749_0012
PICKER_STEP :: 0x5749_0013
PICKER_REVIEW :: -121
PICKER_ROW :: -122
Picker_Operation :: enum u8 { Resolve, Browse, Select, Authorize }
Picker_Command :: struct #packed {
	action: Picker_Operation,
	row: u16,
	length: u8,
	name: [255]u8,
}

Destination_Call :: struct #packed {
	instance,epoch,ticket,published: u64, // Zero for first pickup. Otherwise the new object from the receipt.
}
