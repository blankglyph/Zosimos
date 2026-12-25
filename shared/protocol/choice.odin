package protocol

// A top-level shell may offer its user a disk that startup did not recognize.
// Init answers without waiting for a drive or the VM launcher. The first route
// returns facts, the second one narrow right to one driver. Neither can write or
// pair anything. After the question the steps only work in the order shown.
CHOICE :: "os.disk_choice"
CHOICE_GRANT :: "os.disk_grant"
CHOICE_FIRST :: 0x4348_0010 // one method per shell
CHOICE_GRANT_FIRST :: 0x4348_0020
CHOICE_VERSION :: 1
CHOICE_VOLUMES :: POWER_SLOTS-1
Choice_Step :: enum u8 {
	List, // which volumes are missing and which controllers to ask
	Survey, // right to read about the drives of one controller
	Check, // the person confirmed: right to have one drive compared again
	Release, // it is still the same: ask the VM launcher to make it writable, then poll
	Use, // the launcher confirmed: right to admit that drive for that volume
	Finish, // the driver compared once more and admitted it: start the provider
	// For a disk that Finish put in use. Each asks the VM launcher, then poll.
	Ask, // what keeping it would mean, as a Keep_State
	Keep, // the person confirmed: open it by itself after a clean shutdown or reboot
	Undo, // forget that wish. The disk stays in use for this boot.
}
Choice_Request :: struct {
	version: u8, step: Choice_Step, controller, drive, volume: u8,
	place: u32, // for Release and later, where the driver saw the drive the person chose
}
// A disk that a person put in use for this boot.
Chosen_Disk :: struct {
	used, asked: b8, // asked: someone wanted to keep it. Only the launcher knows whether it will.
	controller, drive: u8,
	place: u32,
}
Choice_List :: struct {
	version, controllers: u32, // one bit per controller
	volumes: [CHOICE_VOLUMES]u64, // zero unless recorded and never started
	chosen: [CHOICE_VOLUMES]Chosen_Disk,
}
// What the launcher knows about a disk in use, with its numbers on the answer
// line. Nothing here is a promise. The record changes only after the VM ended.
Keep_State :: enum int {
	Unclosed = 5, // it is the recorded disk, and its last session did not end normally
	Changed, // it is the recorded disk, but it changed while Zosimos was off or its record cannot confirm it
	Other, // it would replace the recorded disk
	First, // no disk is recorded yet
	Pending, // it will be recorded after a clean shutdown or reboot
	Unrecorded, // the launcher cannot record it
}
// Why the launcher gave no permission. In every case the disk stays unused.
DISK_PROTECTED :: -57 // It cannot release this disk, or it is not there.
DISK_MOVED :: -58 // The file behind it changed since the VM started.
DISK_UNCERTAIN :: -59 // It started and cannot say how that ended.
