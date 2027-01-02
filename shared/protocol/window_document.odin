package protocol

// Only the trusted desktop can ask for a provider selection. A name is
// resolved once. A separate, versioned notice enables exact pickup.
WINDOW_PICK :: 0x5749_0011
Window_Choice :: struct #packed {
	version, edit, create: u8,
	instance, scene: u64,
	digest: [32]u8,
}
Window_File :: struct #packed {
	version, edit: u8,
	instance, epoch, serial, volume, object, revision: u64,
}
#assert(size_of(Window_File) == 50)
window_access :: proc "contextless" (requested: u32,edit: u8) -> bool {
	return edit <= 1 && (requested == WINDOW_EDIT || requested == WINDOW_READ && edit == 0)
}
// Optional window-v1 extension. Preview(0) negotiates before first use.
// Preview(serial) returns a value only. A matching document pickup is
// acceptance. Decline(serial) disposes of this offer without replacement.
PREVIEW_VERSION :: 1
// Optional one-byte Preview(0) reply. Pickup checks the live selection
// before retiring the previous grant. Older scenes return no payload.
CHECKED_PICKUP :: 1
Window_Preview :: struct #packed {
	file: Window_File,
	version: u8,
	length: u64, // If larger than bytes, only the length is supplied.
	bytes: [256]u8,
}
#assert(size_of(Window_Preview) == 315)
