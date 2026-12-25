package shell

import "os:abi"
import rt "os:native"
import "os:protocol"
import fs "os:storage"

// Make a disk that a person chose with storage use this system's own disk. The
// choice only counts once Zosimos has shut down or restarted by itself, so until
// then this file says what will happen and never that it has. A graphical dialog
// or a physical installation can ask the same three questions.
KEEP_CANCEL :: "--cancel"

ask_keep :: proc "contextless" (step: protocol.Choice_Step, d: ^protocol.Chosen_Disk, volume: u8) -> int {
	return await_launcher(step, d.controller, d.drive, volume, d.place)
}

keep_hint :: proc "contextless" (d: ^protocol.Chosen_Disk, volume: u8) {
	// What someone asked earlier may no longer hold, so ask the launcher again.
	rc := ask_keep(.Ask, d, volume) if d.asked else 0
	if rc == int(protocol.Keep_State.Pending) { print("Disk to become permanent. See storage keep.\r\n") }
	else if rc < 0 { keep_problem(rc) }
	else { print("Disk is for this boot. See storage keep.\r\n") }
}

keep_command :: proc "contextless" (cancel: bool) -> int {
	list, rc := missing_volumes()
	if rc != 0 && rc != abi.NOT_FOUND { return rc }
	found := false
	for &d, i in list.chosen {
		if !d.used { continue }
		found = true
		status := undo_keep(&d, u8(i)) if cancel else keep_disk(&d, u8(i))
		if status == abi.CLOSED { return status }
		if status < 0 || status == int(protocol.Keep_State.Unrecorded) { keep_problem(status) }
	}
	if found { return 0 }
	if rc == 0 && list.volumes != {} { print("Choose a disk first with storage use.\r\n") }
	else { print("No disk was chosen for this boot.\r\n") }
	return 0
}

undo_keep :: proc "contextless" (d: ^protocol.Chosen_Disk, volume: u8) -> int {
	rc := ask_keep(.Undo, d, volume)
	switch rc {
	case 0: print("This disk will not be kept. It stays in use\r\nfor this boot. Your saves are not changed.\r\n")
	case protocol.DISK_UNCERTAIN: print("The VM did not answer. This disk may still\r\nbe kept. Check with storage keep.\r\n"); return 0
	}
	return rc
}

keep_disk :: proc "contextless" (d: ^protocol.Chosen_Disk, volume: u8) -> int {
	state := ask_keep(.Ask, d, volume)
	if state < 0 || state == int(protocol.Keep_State.Unrecorded) { return state }
	if state == int(protocol.Keep_State.Pending) { print_pending(); return 0 }
	s := survey_disk(d.controller, d.drive, volume)
	if interrupted() { return abi.CLOSED }
	if s.state != .Busy { return fs.OFFLINE }
	p := Confirmation{stage=operation.ticket}
	defer close_prompt(&p)
	if rc := open_prompt(&p); rc != 0 { return rc }
	switch rc := confirm_keep(&p, &s, protocol.Keep_State(state)); rc {
	case 0:
	case abi.CANCELLED: print("Cancelled. For this boot only.\r\n"); return 0
	case: return rc
	}
	rc := ask_keep(.Keep, d, volume)
	if rc == 0 { print_pending() }
	return rc
}

// The question and everything that it settles fit on one screen of a tile.
confirm_keep :: proc "contextless" (p: ^Confirmation, s: ^fs.Drive_Survey, state: protocol.Keep_State) -> int {
	disk := Found_Disk{survey=s^}
	print_disk(0, &disk); print(", "); print_serial(&s.drive, "serial "); print("\r\n")
	#partial switch state {
	case .Unclosed: print("This system already used this disk. Its last\r\nsession did not end normally.\r\n")
	case .Changed: print("This system already used this disk. It may\r\nhave been changed or restored since then.\r\n")
	case .Other: print("It replaces the disk recorded before. That\r\none stays as it is but no longer opens.\r\n")
	case .First: print("No disk is recorded for this system yet.\r\n")
	}
	print("After a shutdown or reboot this disk opens\r\nat every start with its own files and apps.\r\n")
	print("Nothing is copied, merged or deleted.\r\n")
	print("To undo before then: storage keep --cancel\r\n")
	print("Keep it? yes + Enter or Esc> ")
	return prompt_yes(p)
}

print_pending :: proc "contextless" () {
	print("This disk will become your permanent disk\r\nafter a successful shutdown or reboot.\r\nTo undo that: storage keep --cancel\r\n")
}

keep_problem :: proc "contextless" (status: int) {
	switch status {
	case int(protocol.Keep_State.Unrecorded), protocol.DISK_PROTECTED: print("The VM cannot keep this disk.\r\nIt stays in use for this boot only.\r\n")
	case protocol.DISK_MOVED: print("Its file was moved or replaced meanwhile.\r\nThis disk will not be kept.\r\n")
	case protocol.DISK_UNCERTAIN: print("The VM did not answer. This disk may not be\r\nkept. Check with storage keep.\r\n")
	case fs.OFFLINE, abi.CANCELLED: print("This disk stopped. It will not be kept.\r\n")
	case abi.BUSY: print("Another terminal is asking about a disk.\r\n")
	case: print("The disk was not kept. Try again.\r\n")
	}
}
