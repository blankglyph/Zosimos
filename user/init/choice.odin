package init

import "os:abi"
import "os:protocol"
import rt "os:native"
import fs "os:storage"

#assert(protocol.CHOICE_VOLUMES == fs.VOLUMES)

// One confirmed choice at a time. It belongs to one running command, so a
// terminal that is gone or was interrupted never keeps the other one waiting.
Choice :: struct { controller, drive, volume, terminal: int, command: u64, keep: protocol.Choice_Step }
choice: Choice
unlock: Unlock
unlocked: bool // The launcher made exactly this choice writable.
chosen: [fs.VOLUMES]protocol.Chosen_Disk

drop_choice :: proc "contextless" () { choice, unlock, unlocked = {}, {}, false }

// Only the kernel's record of what this driver declared counts, not the shell's word.
driver_declares :: proc "contextless" (control: int, op: u64) -> bool {
	ready := rt.invoke(abi.SYS_CONTROL_ENDPOINT, control, int(op))
	if ready <= 0 { return false }
	defer rt.close(ready)
	events, rc := rt.wait_events([]int{ready}, 0)
	return rc == 0 && rt.is_ready(&events, ready)
}

choice_active :: proc "contextless" () -> bool {
	if choice.command == 0 { return false }
	record := &commands[choice.terminal]
	refresh_command(record)
	return record.row.id == choice.command
}

// The shell shows the disks, asks the person and waits for drives. Init checks
// each step against its own records and hands out one exact right at a time.
// It never talks to a driver here. Nothing below changes the installation's
// record. Only the launcher can, after this boot.
choice_request :: proc "contextless" (m: ^abi.Message, count: int) -> int {
	r := (cast(^protocol.Choice_Request)&m.bytes[0])^
	facts := m.op < protocol.CHOICE_GRANT_FIRST
	terminal := int(m.op-(protocol.CHOICE_FIRST if facts else protocol.CHOICE_GRANT_FIRST))
	if count != 0 || !persistent || m.length != size_of(r) || r.version != protocol.CHOICE_VERSION ||
	   r.step > max(protocol.Choice_Step) || facts == (r.step == .Survey || r.step == .Check || r.step == .Use) { return abi.INVALID }
	if r.step == .List {
		// Without a recorded size and place nothing could check a drive.
		if !recorded(0) && !recorded(1) && !recorded(2) { return abi.NOT_FOUND }
		list := protocol.Choice_List{version=protocol.CHOICE_VERSION, chosen=chosen}
		for i in 0..<fs.VOLUMES { if recorded(i) && drivers[i] == 0 { list.volumes[i] = mounts.volumes[i] } }
		for control, n in controllers { if control > 0 && driver_active(control, DISK_SLOT+n) { list.controllers |= 1<<uint(n) } }
		m.length = u64(copy(m.bytes[:], (cast(^[size_of(list)]u8)&list)[:]))
		return 0
	}
	n, drive, i := int(r.controller), int(r.drive), int(r.volume)
	if n >= fs.VOLUMES || drive >= fs.OFFERS || i >= fs.VOLUMES { return abi.INVALID }
	control := controllers[n]
	if control <= 0 || !driver_active(control, DISK_SLOT+n) { return fs.OFFLINE }
	if r.step == .Survey { return rt.invoke(abi.SYS_CONTROL_ENDPOINT, control, fs.BLOCK_SURVEY) }
	if r.step >= .Ask { return keep_request(&r, terminal) }
	if !recorded(i) { return abi.DENIED }
	if drivers[i] != 0 { return fs.EXISTS }
	k := u64(drive*fs.VOLUMES+i)
	refresh_command(&commands[terminal])
	this := Choice{n, drive, i, terminal, commands[terminal].row.id, .List}
	if this.command == 0 { return abi.DENIED }
	if r.step == .Check {
		if choice_active() && choice != this { return abi.BUSY }
		drop_choice()
		choice = this
		return rt.invoke(abi.SYS_CONTROL_ENDPOINT, control, int(fs.BLOCK_CHECK+k))
	}
	if choice != this { return abi.DENIED }
	#partial switch r.step {
	case .Release:
		if unlocked { return 0 }
		// Never ask for a drive that no longer is what the person saw.
		if !unlock.asked && !driver_declares(control, fs.block_checked(k, r.place)) { return abi.DENIED }
		rc := ask_launcher(&unlock, DISK_SLOT+n, r.place)
		unlocked = rc == 0
		if rc != 0 && rc != abi.WOULD_BLOCK { drop_choice() }
		return rc
	case .Use:
		if !unlocked { return abi.DENIED }
		return rt.invoke(abi.SYS_CONTROL_ENDPOINT, control, int(fs.BLOCK_ADMIT+k))
	case .Finish:
		if !unlocked || !driver_declares(control, fs.BLOCK_ADMIT+k) { return abi.DENIED }
		place := unlock.place
		drop_choice()
		// Nothing was held back for a disk that startup did not accept.
		when abi.OFFLINE_KIT {
			if rc := reserve_role("filesystem", .Disk, PROVIDER_KEY+i); !reserved(rc) { retire(PROVIDER_KEY+i); return abi.NO_SPACE }
		}
		drivers[i], disk_slots[i] = control, DISK_SLOT+n
		launch_provider(i)
		if providers[i].control > 0 {
			chosen[i] = {used=true, controller=r.controller, drive=r.drive, place=place}
			return 0
		}
		drivers[i], disk_slots[i] = 0, 0 // No provider ever ran, so the person may try again.
		return abi.NO_SPACE
	}
	return abi.INVALID
}

// Pass on what a person wants for a disk in use. This session does not change.
// The launcher records the disk only after Zosimos has ended the VM itself, and
// it alone knows what will happen, so its answer replaces what init remembers.
keep_request :: proc "contextless" (r: ^protocol.Choice_Request, terminal: int) -> int {
	d := &chosen[r.volume]
	if d^ != {true, d.asked, r.controller, r.drive, r.place} { return abi.DENIED }
	refresh_command(&commands[terminal])
	this := Choice{int(r.controller), int(r.drive), int(r.volume), terminal, commands[terminal].row.id, r.step}
	if this.command == 0 { return abi.DENIED }
	if choice != this {
		if choice_active() { return abi.BUSY }
		drop_choice()
		choice = this
	}
	if r.step == .Keep { d.asked = true } // Even a lost answer must not hide the question.
	rc := ask_launcher(&unlock, DISK_SLOT+int(r.controller), r.place, r.step)
	if rc == abi.WOULD_BLOCK { return rc }
	drop_choice()
	if rc >= 0 || rc == protocol.DISK_MOVED { d.asked = b8(rc == 0 && r.step == .Keep || rc == int(protocol.Keep_State.Pending)) }
	return rc
}
