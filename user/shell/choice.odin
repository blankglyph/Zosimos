package shell

import "os:abi"
import "os:protocol"
import rt "os:native"
import fs "os:storage"

// Choose a disk that startup did not recognize, for this boot only. Facts come
// from the driver, limits from init. This file only asks and explains, so a
// graphical dialog can replace it without touching either.
Found_Disk :: struct {
	controller, drive, volume: u8,
	usable: bool,
	survey: fs.Drive_Survey,
}
LISTED :: 9 // one key names one of them
ROOM :: 5 // rows that stay on screen above the question
SURVEY_NS :: 8_000_000_000
RELEASE_NS :: 5_000_000_000

choice_step :: proc "contextless" (step: protocol.Choice_Step, controller: u8 = 0, drive: u8 = 0, volume: u8 = 0, place: u32 = 0) -> int {
	handle := step == .Survey || step == .Check || step == .Use
	route := rt.handle(protocol.CHOICE_GRANT if handle else protocol.CHOICE)
	if route <= 0 { return abi.DENIED }
	if rc := rt.invoke(abi.SYS_ENDPOINT_INFO, route); rc < 0 { return rc }
	r := protocol.Choice_Request{protocol.CHOICE_VERSION, step, controller, drive, volume, place}
	m := rt.message()
	m^ = {op=m.op, length=size_of(r)}
	(cast(^protocol.Choice_Request)&m.bytes[0])^ = r
	return rt.invoke(abi.SYS_CALL, route, 0, abi.REPLY_HANDLE if handle else abi.REPLY_VALUE)
}

// Wait for one answer from a driver. Ctrl+C or a silent drive ends the wait.
ask_disk :: proc "contextless" (endpoint: int) -> int {
	defer rt.close(endpoint)
	request := rt.submit(endpoint, abi.REPLY_VALUE)
	if request <= 0 { return request }
	watches := [2]int{request, operation.ticket}
	events, rc := rt.wait_until(watches[:2 if operation.ticket > 0 else 1], rt.monotonic_ns()+SURVEY_NS)
	answered := rc == 0 && rt.is_ready(&events, request)
	reply, err := rt.collect(request, !answered)
	if err != 0 { rt.close(request); return err }
	if reply.kind != .Replied { return abi.CANCELLED if rc == 0 && events.expired else abi.CLOSED }
	return reply.value
}

survey_disk :: proc "contextless" (controller, drive, volume: u8) -> (s: fs.Drive_Survey) {
	endpoint := choice_step(.Survey, controller)
	if endpoint <= 0 { return }
	m := rt.message()
	m^ = {op=fs.BLOCK_SURVEY, length=2}
	m.bytes[0], m.bytes[1] = drive, volume
	if ask_disk(endpoint) != 0 || rt.message().length != size_of(s) { return }
	return (cast(^fs.Drive_Survey)&rt.message().bytes[0])^
}

missing_volumes :: proc "contextless" () -> (list: protocol.Choice_List, rc: int) {
	rc = choice_step(.List)
	if rc != 0 { return }
	m := rt.message()
	if m.length != size_of(list) { return {}, abi.INVALID }
	list = (cast(^protocol.Choice_List)&m.bytes[0])^
	return list, 0 if list.version == protocol.CHOICE_VERSION else abi.INVALID
}

choice_hint :: proc "contextless" () {
	if workspace { return }
	list, rc := missing_volumes()
	if rc == abi.NOT_FOUND { print("This system has no complete disk record.\r\n") }
	if rc != 0 { return }
	if list.controllers != 0 && list.volumes != {} { print("Disk not recognized. Try storage use.\r\n") }
	for &d, i in list.chosen { if d.used { keep_hint(&d, u8(i)) } }
}

interrupted :: proc "contextless" () -> bool {
	return operation.ticket > 0 && rt.invoke(abi.SYS_ENDPOINT_INFO, operation.ticket) == abi.CLOSED
}

// Keep the one volume each disk could serve, or the first reason it cannot.
find_disks :: proc "contextless" (found: []Found_Disk) -> (count: int, rc: int) {
	list, status := missing_volumes()
	if status != 0 { return 0, status }
	if list.volumes == {} { return 0, fs.EXISTS }
	for n in 0..<u8(fs.VOLUMES) {
		if list.controllers&(1<<n) == 0 { continue }
		for drive in 0..<u8(fs.OFFERS) {
			disk: Found_Disk
			for id, i in list.volumes {
				if id == 0 || disk.usable { continue }
				s := survey_disk(n, drive, u8(i))
				if interrupted() { return 0, abi.CLOSED }
				usable := s.state == .Ready && s.volume == id
				if disk.survey.state == .None || usable { disk = {n, drive, u8(i), usable, s} }
			}
			if disk.survey.state == .None { break }
			// Never drop a usable one for one that is not.
			at := count
			if count == len(found) {
				at = 0
				for at < count && found[at].usable { at += 1 }
				if !disk.usable || at == count { continue }
			} else { count += 1 }
			found[at] = disk
		}
	}
	return count, 0
}

disk_problem :: proc "contextless" (d: ^Found_Disk) -> string {
	switch d.survey.state {
	case .None, .Busy: return "in use"
	case .Unreadable: return "cannot be read"
	case .Size: return "wrong size"
	case .Layout: return "wrong layout"
	case .Foreign: return "no Zosimos volume"
	case .Older: return "older format"
	case .Later: return "needs newer Zosimos"
	case .Ready: return "another installation"
	}
	return "unknown"
}

print_disk :: proc "contextless" (number: int, d: ^Found_Disk) {
	s := &d.survey
	if number > 0 { print_number(u64(number)); print("  ") }
	print(fs.TRANSPORT[s.transport] if int(s.transport) < len(fs.TRANSPORT) else "drive")
	print(" "); print_number(s.sectors/u64(max(s.per_block, 1))/256); print(" MiB")
}

print_saves :: proc "contextless" (n: u64) { print_number(n); print(" save" if n == 1 else " saves") }

// The end of a serial is the part that differs and the part on a label.
print_serial :: proc "contextless" (d: ^fs.Drive_Identity, label := "") {
	n := len(d.serial)
	for n > 0 && (d.serial[n-1] == ' ' || d.serial[n-1] == 0) { n -= 1 }
	if n == 0 { print("no serial"); return }
	print(label); if n > 8 { print("...") }
	print(string(d.serial[max(0, n-8):n]))
}

choose_disk :: proc "contextless" () -> int {
	found: [LISTED]Found_Disk
	count, rc := find_disks(found[:])
	if rc == fs.EXISTS { print("All recorded disks are already in use.\r\n"); return 0 }
	if rc == abi.NOT_FOUND { print("This system has no complete disk record.\r\nIt cannot check a disk, so none is used.\r\n"); return 0 }
	if rc != 0 { return rc }
	if count == 0 { print("No disk to choose.\r\nCheck connections and restart.\r\n"); return 0 }
	p := Confirmation{stage=operation.ticket}
	defer close_prompt(&p)
	usable, last := 0, 0
	for &d, i in found[:count] { if d.usable { usable += 1; last = i } }
	if usable != 1 || count > 1 {
		brief := count > ROOM && usable > 0
		for &d, i in found[:count] {
			if brief && !d.usable { continue }
			print_disk(i+1, &d)
			print("  ")
			if d.usable { print_saves(d.survey.generation); print("  "); print_serial(&d.survey.drive) }
			else { print(disk_problem(&d)) }
			print("\r\n")
		}
		if brief && usable < count { print_number(u64(count-usable)); print(" more cannot be used.\r\n") }
		same_contents(found[:count])
	}
	if usable == 0 { print("None of these can be used here.\r\n"); return 0 }
	if status := open_prompt(&p); status != 0 { return status }
	if usable > 1 {
		print("Disk number + Enter, or Esc> ")
		if status := prompt_input(&p); status != 0 { return status }
		key, status := prompt_key(&p)
		last = int(key)-'1'
		listed := status == 0 && last >= 0 && last < count && found[last].usable
		if listed {
			// Left over, this Enter would answer the question that follows.
			print(string([]u8{key}))
			key, status = prompt_key(&p)
		}
		print("\r\n")
		if status != 0 { return status }
		if !listed || key != '\r' && key != '\n' { print("Cancelled. No disk was changed.\r\n"); return 0 }
	}
	d := &found[last]
	switch status := confirm_disk(&p, last+1 if count > 1 else 0, d); status {
	case 0:
	case abi.CANCELLED: print("Cancelled. No disk was changed.\r\n"); return 0
	case: return status
	}
	switch status := use_disk(d); status {
	case 0: print("In use for this boot. Check with storage.\r\n")
	case protocol.DISK_PROTECTED: print("The VM did not unlock this disk.\r\nIt was not used or changed.\r\n")
	case protocol.DISK_MOVED: print("Its file changed outside Zosimos. Not used.\r\nShut down and start again to look at it.\r\n")
	case protocol.DISK_UNCERTAIN: print("The VM did not confirm. Disk not used.\r\nShut down before you try again.\r\n")
	case fs.CONFLICT: print("The disk changed. It was not used.\r\nLook again with storage use.\r\n")
	case fs.EXISTS: print("This volume is already in use.\r\n")
	case abi.BUSY: print("Another terminal is choosing a disk.\r\n")
	case abi.NO_SPACE: print("Not enough memory. Close programs, retry.\r\n")
	case abi.CANCELLED: print("The disk did not answer. Not in use.\r\n")
	case: return status
	}
	return 0
}

same_contents :: proc "contextless" (found: []Found_Disk) {
	for &a, i in found {
		for &b in found[:i] {
			if a.usable && b.usable && a.survey.generation == b.survey.generation && a.survey.contents == b.survey.contents {
				print("Some of these hold the same files.\r\n")
				return
			}
		}
	}
}

confirm_disk :: proc "contextless" (p: ^Confirmation, number: int, d: ^Found_Disk) -> int {
	s := &d.survey
	print("Startup could not confirm this disk.\r\n")
	print_disk(number, d); print(", "); print_serial(&s.drive, "serial "); print("\r\n")
	print_saves(s.generation); print(", ")
	if s.counted {
		print_number(u64(s.documents)); print(" file, " if s.documents == 1 else " files, ")
		print_number(u64(s.apps)); print(" app" if s.apps == 1 else " apps")
	} else { print("list of files is damaged") }
	print("\r\nIt may be an older or different copy.\r\n")
	print("Saves change this disk. There is no undo.\r\n")
	print("Use for this boot? yes + Enter or Esc> ")
	return prompt_yes(p)
}

// The driver compares the disk with what was shown, before the launcher makes it
// writable and again before anything may use it.
compare_disk :: proc "contextless" (step: protocol.Choice_Step, method: u64, d: ^Found_Disk) -> int {
	endpoint := choice_step(step, d.controller, d.drive, d.volume)
	if endpoint <= 0 { return endpoint }
	m := rt.message()
	m^ = {op=method+u64(d.drive)*fs.VOLUMES+u64(d.volume), length=size_of(u64)}
	(cast(^u64)&m.bytes[0])^ = d.survey.seal
	return ask_disk(endpoint)
}

// Init never waits for the VM launcher, so repeat the step until it has the answer.
await_launcher :: proc "contextless" (step: protocol.Choice_Step, controller, drive, volume: u8, place: u32) -> int {
	deadline := rt.monotonic_ns()+RELEASE_NS
	for {
		rc := choice_step(step, controller, drive, volume, place)
		if rc != abi.WOULD_BLOCK { return rc }
		if interrupted() { return abi.CLOSED }
		if rt.monotonic_ns() >= deadline { return protocol.DISK_UNCERTAIN }
		rt.invoke(abi.SYS_SLEEP_TICK)
	}
}

use_disk :: proc "contextless" (d: ^Found_Disk) -> int {
	if rc := compare_disk(.Check, fs.BLOCK_CHECK, d); rc != 0 { return rc }
	if rc := await_launcher(.Release, d.controller, d.drive, d.volume, d.survey.place); rc != 0 { return rc }
	if rc := compare_disk(.Use, fs.BLOCK_ADMIT, d); rc != 0 { return rc }
	return choice_step(.Finish, d.controller, d.drive, d.volume)
}
