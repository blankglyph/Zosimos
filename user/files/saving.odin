package files

import "os:abi"
import rt "os:native"
import "os:protocol"
import fs "os:storage"

// Keep fast saves from flashing a progress bar. This deadline controls
// feedback only. It never times out storage or delays a completed reply.
SHOW_SAVE_NS :: 100_000_000
QUITTING :: "Saving & quitting... Esc stays open"
#assert(STATUS+len(QUITTING) <= protocol.LINE_MAX)

save_keys :: proc "contextless" (d: ^Draft, keys: []u8, serial: bool, continued: ^bool) -> string {
	status := ""
	for c in keys {
		switch c {
		case protocol.KEY_ESCAPE:
			continued^ = true
			status = "Saving... Staying open."
		case protocol.KEY_CTRL_S, protocol.KEY_SAVE_AS:
			status = "Already saving. Keep editing."
		case protocol.KEY_CTRL_Q, protocol.KEY_CTRL_R:
			status = "Saving... Wait to quit or reload."
		case:
			key := c
			if serial && key == 16 { key = protocol.KEY_UP }
			if serial && key == 14 { key = protocol.KEY_DOWN }
			before := d.size
			status = tracked_key(d, key)
			// Every insertion, deletion, split or join changes the byte
			// count. Remember an edit even if the next key undoes it.
			if before != d.size || status != "" { continued^ = true }
		}
	}
	return status
}

submit_save :: proc "contextless" (picker: int, h: fs.Header) -> int {
	m := rt.message()
	m^ = {op=protocol.SAVE_AS_METHOD}
	fs.encode(m, h)
	return rt.submit(picker, abi.REPLY_HANDLE, picker)
}

collect_save :: proc "contextless" (d: ^Draft, tx: ^fs.Replacement, target: ^int, checking: bool, started: ^bool) {
	result, rc := rt.collect(tx.request)
	if rc != 0 { rt.close(tx.request) }
	tx.request = 0
	if rc == 0 { rc = result.value }
	if rc <= 0 {
		tx.status = fs.UNCERTAIN if checking && rc != protocol.SAVE_UNCHECKABLE else rc
		return
	}
	if !checking {
		// The shell staged the receipt before replying. Activate it only
		// once we have the writer and before any write or empty commit.
		if d.synced { checkpoint(d, {action=.Accept_Proof}) }
		started^ = true
		// The broker staged on our existing session. Write directly.
		rt.close(rc)
		if fs.next_part(tx, {}, 0) { fs.submit_part(tx) }
		return
	}
	info, data, ok := fs.decode(rt.message())
	if !ok || info.action != .Recover_Save || data != "" || info.durable != 1 ||
	   !(info.revision == tx.revision || info.revision == tx.revision+1 && info.length == u64(len(tx.data))) {
		rt.close(rc)
		return
	}
	if target^ > 0 { rt.close(target^) }
	target^ = rc
	tx.info, tx.status = info, 0 if info.revision != tx.revision else protocol.SAVE_ABSENT
}

// The busy editor still owns its interactive pair. Work on at most one
// batch of keys and one storage reply per turn. Capture the reply and
// handle fresh input before deciding whether to return to the shell.
save_snapshot :: proc "contextless" (d: ^Draft, snapshot: string, target: ^int, slot: int, revision: u64, input, line: int, copy_to_new: bool, first: []u8, recheck := false, quit := false) -> (info: fs.Header, code: int, stay, started: bool) {
	stay = !quit
	progress := "Saving copy... You can keep editing." if copy_to_new else "Saving... You can keep editing."
	due := rt.monotonic_ns()+SHOW_SAVE_NS
	picker := rt.handle(protocol.SAVE_AS)
	tx := fs.replacement(target^, revision, snapshot, 0)
	beginning, checking := picker > 0, false
	detached := target^ == 0 && !recheck
	if detached || recheck {
		beginning, checking = false, true
		// A restored draft checks only the shell's prior receipt. There
		// is no writer to advance or rebind, even on a proven success.
		progress = "Checking save... Keep editing."
		if draw_editor(d, line, progress) != 0 { rt.exit(1) }
		due = 0
		tx.status = fs.UNCERTAIN
		tx.request = submit_save(picker, {action=.Recover_Save})
	} else if beginning {
		tx.request = submit_save(picker, {action=.Begin_Save, offset=u64(slot), revision=revision, length=u64(len(snapshot))})
		if tx.request < 0 { return {}, tx.request, true, false }
	} else { started = true; fs.submit_part(&tx) }
	if len(first) > 0 { save_keys(d, first, line <= 0, &stay) }
	if !stay && tx.request > 0 {
		if draw_editor(d, line, QUITTING) != 0 { rt.exit(1) }
		due = 0
	}
	for tx.request > 0 {
		watches := [2]int{input, tx.request}
		events: rt.Events
		rc: int
		if due != 0 { events, rc = rt.wait_until(watches[:], due) }
		else { events, rc = rt.wait_events(watches[:]) }
		if rc != 0 || events.result.closed != 0 { rt.exit(1) }
		redraw := events.expired
		status := ""
		if rt.is_ready(&events, tx.request) {
			if detached {
				result, err := rt.collect(tx.request)
				if err != 0 { rt.close(tx.request) }
				else if result.value > 0 { rt.close(result.value) }
				else { tx.status = result.value }
				tx.request = 0
			} else if beginning || checking {
				collect_save(d, &tx, target, checking, &started)
				beginning = false
			} else {
				fs.advance_replace(&tx)
				if tx.request == 0 && tx.status == fs.UNCERTAIN && picker > 0 {
					// A check can resolve the write, never authorize exit.
					checking, stay = true, true
					tx.request = submit_save(picker, {action=.Recover_Save})
					progress = "Checking save... Keep editing."
					redraw = due == 0
				}
			}
		}
		// Check the reader once more at the close boundary, including a
		// key arriving just after a completion-only wait snapshot.
		if rt.is_ready(&events, input) || tx.request == 0 && tx.status == 0 && !stay {
			keys: [protocol.MAX_READ]u8
			n, err := rt.try_read(input, keys[:])
			if err != 0 && err != abi.WOULD_BLOCK { rt.exit(1) }
			if n > 0 {
				status = save_keys(d, keys[:n], line <= 0, &stay)
				// A full read can leave more input at the exit boundary.
				// Keep this bounded even under continuous key traffic.
				if n == len(keys) { stay = true }
				redraw = true
			}
		}
		if redraw && tx.request > 0 {
			if !stay { status = QUITTING }
			else if status == "" { status = progress }
			if draw_editor(d, line, status) != 0 { rt.exit(1) }
			due = 0
		}
	}
	if picker <= 0 && tx.status == fs.UNCERTAIN { tx.status = protocol.SAVE_UNCHECKABLE }
	return tx.info, tx.status, stay, started
}

saved_status :: proc "contextless" (buf: ^[protocol.LINE_MAX-STATUS]u8, result: fs.Header, copy_to_new, dirty: bool) -> string {
	number_buf: [20]u8
	revision := digits(result.revision, &number_buf)
	label := "Copy r" if copy_to_new else "Saved r"
	kind := " durable" if result.durable == 1 else " volatile"
	suffix := ". Unsaved edits." if dirty else "."
	if len(label)+len(revision)+len(kind)+len(suffix) > len(buf) {
		label, suffix = "r", " dirty" if dirty else ""
	}
	#assert(len("r18446744073709551615 volatile dirty") <= protocol.LINE_MAX-STATUS)
	n := copy(buf[:], transmute([]u8)label)
	n += copy(buf[n:], transmute([]u8)revision)
	n += copy(buf[n:], transmute([]u8)kind)
	n += copy(buf[n:], transmute([]u8)suffix)
	return string(buf[:n])
}
