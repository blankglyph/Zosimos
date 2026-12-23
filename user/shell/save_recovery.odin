package shell

import "os:abi"
import "os:protocol"
import rt "os:native"
import fs "os:storage"

// Only this editor's shell sees the recovery coordinates. The editor can
// choose a live slot and request a check, never supply a path or receipt.
Save_Receipt :: struct {
	header: fs.Header,
	slot, size: int,
	leaf: [255]u8,
}

keep_selected :: proc "contextless" (p: ^Picker, slot, grant: int) -> int {
	if p.docs[slot] > 0 { rt.close(p.docs[slot]) }
	p.docs[slot] = rt.duplicate(grant)
	if p.docs[slot] < 0 { rt.close(grant); return p.docs[slot] }
	return grant
}

// A slow provider must not strand the shell after the editor is stopped.
save_call :: proc "contextless" (child, grant, kind: int, deadline: int = 0) -> int {
	request := rt.submit(grant, kind, grant)
	if request < 0 { return request }
	watches := [2]int{child, request}
	events: rt.Events
	rc: int
	if deadline == 0 { events, rc = rt.wait_events(watches[:]) }
	else { events, rc = rt.wait_until(watches[:], deadline) }
	stop := rc != 0 || !rt.is_ready(&events, request) || rt.is_ready(&events, child)
	result, err := rt.collect(request, stop)
	if err != 0 { rt.close(request); return err }
	if stop {
		if kind == abi.REPLY_HANDLE && result.value > 0 { rt.close(result.value) }
		return abi.CANCELLED
	}
	return result.value
}

start_save :: proc "contextless" (p: ^Picker, h: fs.Header) -> int {
	if h.offset >= len(p.docs) ||
	   h != (fs.Header{version=fs.VERSION, action=.Begin_Save, revision=h.revision, length=h.length, offset=h.offset}) {
		return abi.INVALID
	}
	slot := int(h.offset)
	grant := p.docs[slot]
	if grant <= 0 { return abi.DENIED }
	offer := rt.duplicate(grant)
	if offer < 0 { return offer }
	m := rt.message()
	rc := rt.invoke(abi.SYS_ENDPOINT_INFO, grant)
	if rc != abi.REPLY_VALUE { rt.close(offer); return abi.DENIED if rc > 0 else rc }
	fs.encode(m, {action=.Begin_Save, revision=h.revision, length=h.length})
	rc = save_call(p.child, grant, abi.REPLY_VALUE)
	if rc != 0 { rt.close(offer); return rc }
	r, leaf, ok := fs.decode(m)
	if !ok || r.action != .Begin_Save || r.revision != h.revision || r.length != h.length ||
	   (r.revision == 0 && !fs.valid_name(leaf)) || (r.revision != 0 && leaf != "") {
		rt.close(offer)
		return abi.INVALID
	}
	proof: Save_Receipt
	if r.durable == 1 && r.token & fs.SAVE_TOKEN != 0 {
		proof.header, proof.slot = r, slot
		proof.size = copy(proof.leaf[:], transmute([]u8)leaf)
	}
	// Do not release a writer until its recovery evidence is outside
	// both processes. A volatile target leaves an unknown result.
	if p.control > 0 {
		if status := draft_admin(p.control, .Proof, &proof); status != 0 {
			rt.close(offer)
			fs.encode(m, {action=.Discard})
			save_call(p.child, grant, abi.REPLY_VALUE)
			return status
		}
	}
	p.save, p.recovering = proof, false
	m^ = {}
	return offer
}

recover_once :: proc "contextless" (p: ^Picker, r: ^Save_Receipt, deadline: int) -> int {
	m := rt.message()
	h := r.header
	root_name := fs.NAMES[h.offset-1]
	m^ = {op=fs.RESOLVE, length=u64(len(root_name))}
	copy(m.bytes[:], transmute([]u8)root_name)
	root := save_call(p.child, namespace, abi.REPLY_HANDLE, deadline)
	if root <= 0 { return root }
	defer rt.close(root)
	if rt.invoke(abi.SYS_ENDPOINT_INFO, root) != abi.REPLY_HANDLE { return abi.CLOSED }
	fs.encode(m, h, string(r.leaf[:r.size]))
	grant := save_call(p.child, root, abi.REPLY_HANDLE, deadline)
	if grant <= 0 { return grant }
	info, body, ok := fs.decode(m)
	if !ok || body != "" || info.action != .Recover_Save || info.volume != h.volume ||
	   info.durable != 1 || info.writable != 1 || info.directory != 0 ||
	   h.revision != 0 && info.id != h.id ||
	   !(info.revision == h.revision && (h.revision != 0 || info.id == 0) ||
	     info.revision == h.revision+1 && info.id != 0 && info.token == h.token && info.length == h.length) {
		rt.close(grant)
		return abi.DENIED
	}
	if p.recovering {
		m^ = {}
		if info.revision == h.revision { rt.close(grant); return protocol.SAVE_ABSENT }
		// Return only evidence, never access to the previous document.
		rt.close(grant)
		return protocol.SAVE_CONFIRMED
	}
	return keep_selected(p, r.slot, grant)
}

recover_save :: proc "contextless" (p: ^Picker, h: fs.Header) -> int {
	if h != (fs.Header{version=fs.VERSION, action=.Recover_Save}) { return abi.INVALID }
	r := p.save
	// A late mount can outlast this check. Keep the same receipt until
	// resolution or a new writer. A restored receipt stays verdict-only.
	// A scoped workspace has no independent right to reacquire a root.
	if workspace || namespace <= 0 || r.header.offset == 0 || r.header.offset > 5 ||
	   r.size < 0 || r.size > len(r.leaf) || r.slot < 0 || r.slot >= len(p.docs) { return protocol.SAVE_UNCHECKABLE }
	r.header.action = .Recover_Save
	deadline := rt.monotonic_ns()+3_000_000_000
	for rt.monotonic_ns() < deadline {
		result := recover_once(p, &r, deadline)
		if result != fs.OFFLINE && result != abi.CLOSED { return result }
		events, rc := rt.wait_events([]int{p.child}, 20)
		if rc != 0 || !events.expired { break }
	}
	return fs.OFFLINE
}

when #config(RECOVERY_TEST, false) { lost_delivery: bool }

// Keep the previous receipt until the kernel actually delivers the
// answer. A copied grant can close between duplication and REPLY.
reply_save :: proc "contextless" (p: ^Picker, m: ^abi.Message) {
	h, data, valid := fs.decode(m)
	if !valid || data != "" { rt.reply(abi.INVALID); return }
	begin := h.action == .Begin_Save
	previous, restored := p.save, p.recovering
	result := start_save(p, h) if begin else recover_save(p, h)
	if result <= 0 {
		if result == protocol.SAVE_CONFIRMED || result == protocol.SAVE_ABSENT {
			if rt.try_reply(result) == 0 { p.save = {} }
		} else { rt.reply(result) }
		return
	}
	status := 0
	when #config(RECOVERY_TEST, false) {
		if begin && (p.source == "lost-begin" || p.source == "lost-rescue" && lost_delivery) {
			status = abi.CLOSED
		}
		if !begin && (p.source == "lost-delivery" || p.source == "lost-rescue") && !lost_delivery {
			lost_delivery, status = true, abi.CLOSED
		}
	}
	if status == 0 { status = rt.try_reply(0, result) }
	if status == 0 {
		if !begin { p.save = {} }
		return
	}
	rt.close(result)
	// The terminal still has the old proof. Only the editor can
	// activate the offered replacement after receiving the handle.
	if begin { p.save, p.recovering = previous, restored }
	if status != abi.ABANDONED { rt.reply(status) }
}
